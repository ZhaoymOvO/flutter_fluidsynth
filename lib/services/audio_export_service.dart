import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;
import '../ffi/fluidsynth_bindings.dart';
import '../ffi/fluidsynth_loader.dart';
import 'midi_parser.dart';

/// Supported offline audio export formats backed by FluidSynth + libsndfile.
enum AudioExportFormat {
  flac(extension: 'flac', fluidFileType: 'flac', label: 'FLAC'),
  ogg(extension: 'ogg', fluidFileType: 'oga', label: 'OGG');

  final String extension;
  final String fluidFileType;
  final String label;

  const AudioExportFormat({
    required this.extension,
    required this.fluidFileType,
    required this.label,
  });
}

/// Token used to cancel an in-progress audio export isolate.
class AudioExportCancelToken {
  bool _isCancelled = false;
  SendPort? _isolateControlPort;

  bool get isCancelled => _isCancelled;

  void _attachControlPort(SendPort port) {
    _isolateControlPort = port;
    if (_isCancelled) {
      port.send('cancel');
    }
  }

  /// Requests cancellation of the active export job.
  void cancel() {
    if (_isCancelled) return;
    _isCancelled = true;
    _isolateControlPort?.send('cancel');
  }
}

/// Result of rendering a MIDI file to a temporary audio file.
class AudioRenderResult {
  final bool isSuccess;
  final bool isCancelled;
  final String? tempFilePath;
  final String? errorMessage;

  const AudioRenderResult.success(this.tempFilePath)
    : isSuccess = true,
      isCancelled = false,
      errorMessage = null;

  const AudioRenderResult.cancelled()
    : isSuccess = false,
      isCancelled = true,
      tempFilePath = null,
      errorMessage = null;

  const AudioRenderResult.failure(this.errorMessage)
    : isSuccess = false,
      isCancelled = false,
      tempFilePath = null;
}

class _ExportIsolateParams {
  final SendPort mainPort;
  final String libraryPath;
  final String soundFontPath;
  final Uint8List midiBytes;
  final String tempOutputPath;
  final String fluidFileType;
  final double encodingQuality;
  final double gain;

  const _ExportIsolateParams({
    required this.mainPort,
    required this.libraryPath,
    required this.soundFontPath,
    required this.midiBytes,
    required this.tempOutputPath,
    required this.fluidFileType,
    required this.encodingQuality,
    required this.gain,
  });
}

/// Offline MIDI-to-audio renderer running FluidSynth in a background isolate.
class AudioExportService {
  /// Renders [midiPath] using [soundFontPath] into a temporary audio file
  /// in the requested [format], reporting progress in `0.0..1.0`.
  ///
  /// The caller is responsible for moving or deleting the returned temporary
  /// file once saved.
  static Future<AudioRenderResult> renderToTempFile({
    required String libraryPath,
    required String soundFontPath,
    required String midiPath,
    required AudioExportFormat format,
    required double gain,
    void Function(double progress)? onProgress,
    AudioExportCancelToken? cancelToken,
  }) async {
    final midiFile = File(p.normalize(midiPath));
    if (!await midiFile.exists()) {
      return const AudioRenderResult.failure('MIDI file does not exist.');
    }

    final Uint8List midiBytes;
    try {
      midiBytes = await midiFile.readAsBytes();
    } catch (e) {
      return AudioRenderResult.failure('Failed to read MIDI file: $e');
    }

    if (midiBytes.isEmpty) {
      return const AudioRenderResult.failure('MIDI file is empty.');
    }

    if (cancelToken?.isCancelled ?? false) {
      return const AudioRenderResult.cancelled();
    }

    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final tempOutputPath = p.join(
      Directory.systemTemp.path,
      'synthbox_export_$timestamp.${format.extension}',
    );

    final receivePort = ReceivePort();
    final completer = Completer<AudioRenderResult>();

    final subscription = receivePort.listen((message) {
      if (message is SendPort) {
        cancelToken?._attachControlPort(message);
      } else if (message is double) {
        onProgress?.call(message.clamp(0.0, 1.0));
      } else if (message is Map<String, Object?>) {
        final status = message['status'] as String?;
        if (!completer.isCompleted) {
          if (status == 'success') {
            completer.complete(
              AudioRenderResult.success(message['path'] as String),
            );
          } else if (status == 'cancelled') {
            completer.complete(const AudioRenderResult.cancelled());
          } else {
            completer.complete(
              AudioRenderResult.failure(
                (message['error'] as String?) ?? 'Unknown export error.',
              ),
            );
          }
        }
      }
    });

    try {
      await Isolate.spawn(
        _renderIsolateEntry,
        _ExportIsolateParams(
          mainPort: receivePort.sendPort,
          libraryPath: libraryPath,
          soundFontPath: soundFontPath,
          midiBytes: midiBytes,
          tempOutputPath: tempOutputPath,
          fluidFileType: format.fluidFileType,
          encodingQuality: format == AudioExportFormat.ogg ? 0.8 : 0.5,
          gain: gain.clamp(0.05, 1.0),
        ),
        errorsAreFatal: true,
        onError: receivePort.sendPort,
      );

      return await completer.future;
    } catch (e) {
      _deleteQuietly(tempOutputPath);
      return AudioRenderResult.failure('Failed to start export isolate: $e');
    } finally {
      await subscription.cancel();
      receivePort.close();
    }
  }

  static Future<void> _renderIsolateEntry(_ExportIsolateParams params) async {
    final controlPort = ReceivePort();
    bool cancelled = false;
    final sub = controlPort.listen((msg) {
      if (msg == 'cancel') {
        cancelled = true;
      }
    });
    params.mainPort.send(controlPort.sendPort);

    Pointer<FluidSettings>? settings;
    Pointer<FluidSynth>? synth;
    Pointer<FluidPlayer>? player;
    Pointer<FluidFileRenderer>? renderer;
    FluidSynthBindings? b;

    try {
      final lib = FluidSynthLoader.openLibraryForIsolate(params.libraryPath);
      b = FluidSynthBindings(lib);

      if (!b.supportsFileRenderer) {
        params.mainPort.send({
          'status': 'error',
          'error': 'FluidSynth library does not support file rendering.',
        });
        return;
      }

      settings = b.newFluidSettings();
      if (settings == nullptr) {
        params.mainPort.send({
          'status': 'error',
          'error': 'Failed to create FluidSynth settings.',
        });
        return;
      }

      _setStr(b, settings, 'audio.file.name', params.tempOutputPath);
      _setStr(b, settings, 'audio.file.type', params.fluidFileType);
      _setStr(b, settings, 'audio.file.format', 's16');
      _setStr(b, settings, 'audio.file.endian', 'auto');
      _setStr(b, settings, 'player.timing-source', 'sample');
      _setNum(b, settings, 'synth.sample-rate', 44100.0);
      _setNum(b, settings, 'synth.gain', params.gain);

      synth = b.newFluidSynth(settings);
      if (synth == nullptr) {
        params.mainPort.send({
          'status': 'error',
          'error': 'Failed to initialize FluidSynth synthesizer.',
        });
        return;
      }

      final sfPtr = params.soundFontPath.toNativeUtf8();
      int sfId;
      try {
        sfId = b.fluidSynthSfLoad(synth, sfPtr, 1);
      } finally {
        calloc.free(sfPtr);
      }

      if (sfId < 0) {
        params.mainPort.send({
          'status': 'error',
          'error': 'Failed to load SoundFont for export.',
        });
        return;
      }

      player = b.newFluidPlayer(synth);
      if (player == nullptr) {
        params.mainPort.send({
          'status': 'error',
          'error': 'Failed to create FluidSynth MIDI player.',
        });
        return;
      }

      int addRes;
      if (b.fluidPlayerAddMem != null) {
        final memPtr = calloc<Uint8>(params.midiBytes.length);
        try {
          memPtr.asTypedList(params.midiBytes.length).setAll(0, params.midiBytes);
          addRes = b.fluidPlayerAddMem!(
            player,
            memPtr,
            params.midiBytes.length,
          );
        } finally {
          calloc.free(memPtr);
        }
      } else {
        params.mainPort.send({
          'status': 'error',
          'error': 'fluid_player_add_mem is unavailable.',
        });
        return;
      }

      if (addRes != 0) {
        params.mainPort.send({
          'status': 'error',
          'error': 'Failed to load MIDI data into player.',
        });
        return;
      }

      b.fluidPlayerSetLoop(player, 0);
      if (b.fluidPlayerPlay(player) != 0) {
        params.mainPort.send({
          'status': 'error',
          'error': 'Failed to start MIDI player for rendering.',
        });
        return;
      }

      renderer = b.newFluidFileRenderer!(synth);
      if (renderer == nullptr) {
        params.mainPort.send({
          'status': 'error',
          'error':
              'Failed to create file renderer. Ensure FluidSynth was built with libsndfile support for ${params.fluidFileType}.',
        });
        return;
      }

      b.fluidFileSetEncodingQuality?.call(renderer, params.encodingQuality);

      final midiInfo = MidiFileInfo.parseBytes(params.midiBytes);
      final rawTotalTicks = b.fluidPlayerGetTotalTicks(player);
      final effectiveTotalTicks = midiInfo.effectiveEndTick(rawTotalTicks);

      int blockCount = 0;
      double lastReportedProgress = -1.0;

      while (!cancelled &&
          b.fluidPlayerGetStatus(player) == FluidPlayerStatus.playing) {
        final currentTick = b.fluidPlayerGetCurrentTick(player);
        if (effectiveTotalTicks > 0 && currentTick >= effectiveTotalTicks) {
          break;
        }

        final res = b.fluidFileRendererProcessBlock!(renderer);
        if (res != 0) {
          params.mainPort.send({
            'status': 'error',
            'error': 'Audio rendering failed (code $res).',
          });
          _deleteQuietly(params.tempOutputPath);
          return;
        }

        blockCount++;
        if (blockCount % 64 == 0) {
          if (effectiveTotalTicks > 0) {
            final updatedTick = b.fluidPlayerGetCurrentTick(player);
            final progress = (updatedTick / effectiveTotalTicks).clamp(
              0.0,
              1.0,
            );
            if ((progress - lastReportedProgress).abs() >= 0.01) {
              lastReportedProgress = progress;
              params.mainPort.send(progress);
            }
          }
          // Yield to event loop so cancel messages can be processed promptly.
          await Future<void>.delayed(Duration.zero);
        }
      }

      if (cancelled) {
        _deleteQuietly(params.tempOutputPath);
        params.mainPort.send({'status': 'cancelled'});
        return;
      }

      // Close renderer before reporting success so headers and buffers are flushed.
      b.deleteFluidFileRenderer!(renderer);
      renderer = null;

      params.mainPort.send(1.0);
      params.mainPort.send({
        'status': 'success',
        'path': params.tempOutputPath,
      });
    } catch (e) {
      _deleteQuietly(params.tempOutputPath);
      params.mainPort.send({'status': 'error', 'error': e.toString()});
    } finally {
      if (b != null) {
        if (renderer != null && renderer != nullptr) {
          b.deleteFluidFileRenderer?.call(renderer);
        }
        if (player != null && player != nullptr) {
          b.fluidPlayerStop(player);
          b.deleteFluidPlayer(player);
        }
        if (synth != null && synth != nullptr) {
          b.deleteFluidSynth(synth);
        }
        if (settings != null && settings != nullptr) {
          b.deleteFluidSettings(settings);
        }
      }
      await sub.cancel();
      controlPort.close();
    }
  }

  static void _setStr(
    FluidSynthBindings b,
    Pointer<FluidSettings> settings,
    String key,
    String value,
  ) {
    final kPtr = key.toNativeUtf8();
    final vPtr = value.toNativeUtf8();
    try {
      b.fluidSettingsSetStr(settings, kPtr, vPtr);
    } finally {
      calloc.free(kPtr);
      calloc.free(vPtr);
    }
  }

  static void _setNum(
    FluidSynthBindings b,
    Pointer<FluidSettings> settings,
    String key,
    double value,
  ) {
    final kPtr = key.toNativeUtf8();
    try {
      b.fluidSettingsSetNum(settings, kPtr, value);
    } finally {
      calloc.free(kPtr);
    }
  }

  static void _deleteQuietly(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) {
        f.deleteSync();
      }
    } catch (_) {}
  }
}
