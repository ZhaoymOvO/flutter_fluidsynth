import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import '../i18n/i18n_service.dart';
import '../services/audio_export_service.dart';
import '../services/fluidsynth_service.dart';

/// Modal dialog for selecting an audio export format (FLAC / OGG) and
/// rendering a MIDI file offline via FluidSynth.
class ExportAudioDialog extends StatefulWidget {
  final FluidSynthService fluidService;
  final String midiPath;

  const ExportAudioDialog({
    super.key,
    required this.fluidService,
    required this.midiPath,
  });

  /// Opens the export dialog after verifying FluidSynth and SoundFont readiness.
  static Future<void> show(
    BuildContext context,
    FluidSynthService fluidService, {
    required String midiPath,
  }) async {
    if (!fluidService.isLibraryLoaded ||
        fluidService.loadedLibraryPath == null) {
      _showSnack(context, context.tr('home_lib_not_loaded'));
      return;
    }

    if (!fluidService.supportsFileRenderer) {
      _showSnack(context, context.tr('export_not_supported'));
      return;
    }

    if (!fluidService.hasLoadedSoundFont ||
        fluidService.effectiveSoundFontPath == null) {
      _showSnack(context, context.tr('export_no_soundfont'));
      return;
    }

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) =>
          ExportAudioDialog(fluidService: fluidService, midiPath: midiPath),
    );
  }

  static void _showSnack(BuildContext context, String message) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(content: Text(message), behavior: SnackBarBehavior.floating),
    );
  }

  @override
  State<ExportAudioDialog> createState() => _ExportAudioDialogState();
}

class _ExportAudioDialogState extends State<ExportAudioDialog> {
  AudioExportFormat _format = AudioExportFormat.flac;
  bool _isExporting = false;
  bool _isSaving = false;
  double _progress = 0.0;
  String? _errorMessage;
  AudioExportCancelToken? _cancelToken;

  @override
  void dispose() {
    _cancelToken?.cancel();
    super.dispose();
  }

  Future<void> _startExport() async {
    final libraryPath = widget.fluidService.loadedLibraryPath;
    final soundFontPath = widget.fluidService.effectiveSoundFontPath;
    if (libraryPath == null || soundFontPath == null) {
      setState(() {
        _errorMessage = context.tr('export_no_soundfont');
      });
      return;
    }

    final dialogTitle = context.tr('export_dialog_title');
    final exportFailedText = context.tr('export_failed');
    final exportSuccessText = context.tr('export_success');
    final baseName = p.basenameWithoutExtension(widget.midiPath);
    final defaultFileName = '$baseName.${_format.extension}';

    final cancelToken = AudioExportCancelToken();
    setState(() {
      _isExporting = true;
      _isSaving = false;
      _progress = 0.0;
      _errorMessage = null;
      _cancelToken = cancelToken;
    });

    final result = await AudioExportService.renderToTempFile(
      libraryPath: libraryPath,
      soundFontPath: soundFontPath,
      midiPath: widget.midiPath,
      format: _format,
      gain: widget.fluidService.currentGain,
      cancelToken: cancelToken,
      onProgress: (progress) {
        if (!mounted) return;
        setState(() {
          _progress = progress;
        });
      },
    );

    if (!mounted) {
      if (result.tempFilePath != null) {
        _deleteQuietly(result.tempFilePath!);
      }
      return;
    }

    if (result.isCancelled) {
      setState(() {
        _isExporting = false;
        _isSaving = false;
        _cancelToken = null;
      });
      return;
    }

    if (!result.isSuccess || result.tempFilePath == null) {
      setState(() {
        _isExporting = false;
        _isSaving = false;
        _cancelToken = null;
        _errorMessage = result.errorMessage ?? exportFailedText;
      });
      return;
    }

    final tempPath = result.tempFilePath!;
    setState(() {
      _isSaving = true;
      _progress = 1.0;
    });

    try {
      final bytes = await File(tempPath).readAsBytes();
      final savedUri = await FilePicker.saveFile(
        dialogTitle: dialogTitle,
        fileName: defaultFileName,
        bytes: bytes,
      );

      if (!mounted) return;
      if (savedUri != null) {
        final successMsg = '$exportSuccessText: $defaultFileName';
        Navigator.of(context).pop();
        ExportAudioDialog._showSnack(context, successMsg);
      } else {
        setState(() {
          _isExporting = false;
          _isSaving = false;
          _cancelToken = null;
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isExporting = false;
        _isSaving = false;
        _cancelToken = null;
        _errorMessage = '$exportFailedText: $e';
      });
    } finally {
      _deleteQuietly(tempPath);
    }
  }

  void _cancelExport() {
    _cancelToken?.cancel();
  }

  void _deleteQuietly(String path) {
    try {
      final f = File(path);
      if (f.existsSync()) {
        f.deleteSync();
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final midiName = p.basename(widget.midiPath);
    final sfName =
        widget.fluidService.loadedSfName ?? context.tr('player_no_soundfont');

    return PopScope(
      canPop: !_isExporting,
      child: AlertDialog(
        title: Row(
          children: [
            Icon(Icons.audio_file_rounded, color: theme.colorScheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                context.tr('export_dialog_title'),
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 400),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Track and SoundFont summary
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest.withValues(
                    alpha: 0.5,
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.music_note_rounded,
                          size: 16,
                          color: theme.colorScheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            midiName,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(
                          Icons.album_outlined,
                          size: 15,
                          color: theme.colorScheme.secondary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            sfName,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.secondary,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Format selector
              Text(
                context.tr('export_format_label'),
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: SegmentedButton<AudioExportFormat>(
                  segments: const [
                    ButtonSegment<AudioExportFormat>(
                      value: AudioExportFormat.flac,
                      label: Text('FLAC'),
                      icon: Icon(Icons.high_quality_rounded, size: 18),
                    ),
                    ButtonSegment<AudioExportFormat>(
                      value: AudioExportFormat.ogg,
                      label: Text('OGG'),
                      icon: Icon(Icons.compress_rounded, size: 18),
                    ),
                  ],
                  selected: {_format},
                  onSelectionChanged: _isExporting
                      ? null
                      : (selection) {
                          setState(() {
                            _format = selection.first;
                            _errorMessage = null;
                          });
                        },
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _format == AudioExportFormat.flac
                    ? context.tr('export_format_flac_desc')
                    : context.tr('export_format_ogg_desc'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),

              if (_isExporting) ...[
                const SizedBox(height: 16),
                LinearProgressIndicator(
                  value: _isSaving ? null : _progress,
                  borderRadius: BorderRadius.circular(4),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _isSaving
                          ? context.tr('export_progress_saving')
                          : context.tr('export_progress_rendering'),
                      style: theme.textTheme.bodySmall,
                    ),
                    if (!_isSaving)
                      Text(
                        '${(_progress * 100).round()}%',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                  ],
                ),
              ],

              if (_errorMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  _errorMessage!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _isExporting
                ? (_isSaving ? null : _cancelExport)
                : () => Navigator.of(context).pop(),
            child: Text(context.tr('common_cancel')),
          ),
          if (!_isExporting)
            FilledButton.icon(
              onPressed: _startExport,
              icon: const Icon(Icons.save_alt_rounded, size: 18),
              label: Text(context.tr('export_btn_start')),
            ),
        ],
      ),
    );
  }
}
