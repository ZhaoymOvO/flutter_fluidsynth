import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import '../ffi/fluidsynth_bindings.dart';
import '../ffi/fluidsynth_loader.dart';
import 'app_messenger.dart';
import 'midi_parser.dart';

enum FluidPlaybackState { stopped, playing, paused }

enum LoopMode {
  none, // 不循環 (播完清單或單曲後停止)
  playlist, // 列表循環 (播完最後一首回到第一首)
  single, // 單曲循環 (單曲無限重複)
}

class FluidSynthService extends ChangeNotifier {
  static const String _prefAudioDriverKey = 'fluidsynth_audio_driver';
  static const String _prefVolumeKey = 'fluidsynth_volume';

  /// Maximum synth gain factor corresponding to 100% volume.
  /// FluidSynth default gain is 0.2. A max gain of 0.5 provides clear output
  /// while preventing clipping (破音) even with high-polyphony MIDI playback.
  static const double maxGainFactor = 0.5;

  FluidSynthBindings? _bindings;
  Pointer<FluidSettings>? _settings;
  Pointer<FluidSynth>? _synth;
  Pointer<FluidAudioDriver>? _audioDriver;
  Pointer<FluidPlayer>? _player;

  bool _isLibraryLoaded = false;
  String? _loadedLibraryPath;
  String? _libraryVersion;
  String? _loadError;

  int? _loadedSfId;
  String? _loadedSfPath;

  String? _currentMidiPath;
  String? _currentMidiTitle;
  FluidPlaybackState _playbackState = FluidPlaybackState.stopped;

  List<String> _playlist = [];
  int _playlistIndex = -1;
  LoopMode _loopMode = LoopMode.playlist;
  bool _isShuffle = false;
  final List<int> _shuffleHistory = [];
  final math.Random _random = math.Random();

  int _currentTick = 0;
  int _totalTicks = 0;
  int _bpm = 120;
  int _division = 480;
  MidiFileInfo? _midiInfo;
  double _volume = 0.7;
  String _audioDriverName = 'auto';

  Timer? _progressTimer;
  bool _isAutoAdvancing = false;
  int _playRequestId = 0;
  String? _tempSoundFontPath;

  Future<void> Function(String path, String reason)? onSoundFontInaccessible;
  void Function(String? errorMessage)? onLibraryLoadFailed;

  // Getters
  bool get isLibraryLoaded => _isLibraryLoaded;
  String? get loadedLibraryPath => _loadedLibraryPath;
  String? get libraryVersion => _libraryVersion;
  String? get loadError => _loadError;

  int? get loadedSfId => _loadedSfId;
  String? get loadedSfPath => _loadedSfPath;
  String? get effectiveSoundFontPath => _tempSoundFontPath ?? _loadedSfPath;
  String? get loadedSfName =>
      _loadedSfPath != null ? p.basename(_loadedSfPath!) : null;
  bool get hasLoadedSoundFont => _loadedSfId != null && _loadedSfId! >= 0;
  bool get supportsFileRenderer =>
      _isLibraryLoaded && (_bindings?.supportsFileRenderer ?? false);

  String? get currentMidiPath => _currentMidiPath;
  String? get currentMidiTitle => _currentMidiTitle;
  FluidPlaybackState get playbackState => _playbackState;
  bool get isPlaying => _playbackState == FluidPlaybackState.playing;
  bool get isPaused => _playbackState == FluidPlaybackState.paused;

  List<String> get playlist => List.unmodifiable(_playlist);
  int get playlistIndex => _playlistIndex;
  LoopMode get loopMode => _loopMode;
  bool get isShuffle => _isShuffle;
  bool get isLooping => _loopMode != LoopMode.none;

  bool get hasNext {
    if (_playlist.isEmpty) return false;
    if (_isShuffle) return _playlist.length > 1;
    if (_loopMode == LoopMode.playlist) return true;
    return _playlistIndex < _playlist.length - 1;
  }

  bool get hasPrevious {
    if (_playlist.isEmpty) return false;
    if (_isShuffle) return _shuffleHistory.isNotEmpty || _playlist.length > 1;
    if (_loopMode == LoopMode.playlist) return true;
    return _playlistIndex > 0;
  }

  /// Dedicated ValueNotifier for playback progress tick to avoid rebuilding
  /// unrelated UI (e.g. file lists, system media controls) on every 100ms timer tick.
  final ValueNotifier<int> progressNotifier = ValueNotifier<int>(0);

  int get currentTick => _currentTick;
  int get totalTicks => _totalTicks;
  int get bpm => _bpm;
  int get division => _division;
  double get volume => _volume;

  /// Current master gain applied to FluidSynth (default ~0.35, max 0.5 to prevent clipping)
  double get currentGain => (_volume * maxGainFactor).clamp(0.0, maxGainFactor);

  String get audioDriverName => _audioDriverName;
  bool get isAudioDriverActive =>
      _audioDriver != null && _audioDriver != nullptr;

  /// Current playback position in seconds (calculated accurately using tempo map)
  double get currentTimeInSeconds {
    if (_midiInfo != null) {
      return _midiInfo!.tickToSeconds(_currentTick);
    }
    if (_division > 0 && _bpm > 0) {
      return (_currentTick * 60.0) / (_bpm * _division);
    }
    return 0.0;
  }

  /// Total duration of track in seconds (calculated accurately using tempo map)
  double get totalTimeInSeconds {
    if (_midiInfo != null) {
      return _midiInfo!.tickToSeconds(_totalTicks);
    }
    if (_division > 0 && _bpm > 0) {
      return (_totalTicks * 60.0) / (_bpm * _division);
    }
    return 0.0;
  }

  String get formattedCurrentTime => formatDuration(currentTimeInSeconds);
  String get formattedTotalTime => formatDuration(totalTimeInSeconds);

  static String formatDuration(double seconds) {
    if (seconds.isNaN || seconds.isInfinite || seconds <= 0) return '0:00';
    final total = seconds.floor();
    final m = total ~/ 60;
    final s = total % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  /// Available audio drivers per platform
  List<String> get availableAudioDrivers {
    if (Platform.isMacOS || Platform.isIOS) {
      return ['auto', 'coreaudio', 'portaudio', 'file'];
    } else if (Platform.isWindows) {
      return ['auto', 'wasapi', 'dsound', 'waveout', 'portaudio', 'file'];
    } else if (Platform.isLinux) {
      return ['auto', 'pulseaudio', 'alsa', 'jack', 'portaudio', 'file'];
    } else if (Platform.isAndroid) {
      return ['auto', 'oboe', 'opensles', 'file'];
    }
    return ['auto', 'file'];
  }

  /// Initialize FluidSynth subsystem
  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    _audioDriverName = prefs.getString(_prefAudioDriverKey) ?? 'auto';
    _volume = (prefs.getDouble(_prefVolumeKey) ?? 0.7).clamp(0.0, 1.0);

    await _loadLibraryAndInitEngine();
  }

  /// Sideload a user-provided dynamic library file
  Future<bool> sideloadLibrary(String filePath) async {
    await _teardownEngine();

    final result = await FluidSynthLoader.load(customPath: filePath);
    if (!result.isSuccess) {
      _isLibraryLoaded = false;
      _loadError = result.errorMessage;
      notifyListeners();
      showErrorToast(result.errorMessage ?? 'FluidSynth load failed');
      onLibraryLoadFailed?.call(_loadError);
      return false;
    }

    _bindings = result.bindings;
    _loadedLibraryPath = result.loadedPath;
    _libraryVersion = result.version;
    _loadError = null;

    final initOk = _initEngine();
    if (initOk) {
      _isLibraryLoaded = true;
      await FluidSynthLoader.saveSideloadedPath(filePath);
    } else {
      _isLibraryLoaded = false;
      onLibraryLoadFailed?.call(_loadError);
    }
    notifyListeners();
    return initOk;
  }

  /// Reset to bundled/default library
  Future<void> resetToDefaultLibrary() async {
    await _teardownEngine();
    await FluidSynthLoader.clearSideloadedPath();
    await _loadLibraryAndInitEngine();
  }

  /// Reset in-memory engine settings to defaults and reinitialize
  Future<void> resetAllSettings() async {
    _audioDriverName = 'auto';
    _volume = 0.7;
    await _teardownEngine();
    await _loadLibraryAndInitEngine();
    notifyListeners();
  }

  /// Change audio driver
  Future<void> setAudioDriver(String driverName) async {
    if (_audioDriverName == driverName) return;
    _audioDriverName = driverName;
    await runPrefWrite(
      (prefs) => prefs.setString(_prefAudioDriverKey, driverName),
      'audioDriver',
    );

    if (_isLibraryLoaded) {
      // Re-init audio driver and synth with new driver setting
      final currentSf = _loadedSfPath;
      await _teardownEngine();
      _initEngine();
      if (currentSf != null) {
        await loadSoundFont(currentSf);
      }
      notifyListeners();
    }
  }

  Future<void> _loadLibraryAndInitEngine() async {
    final result = await FluidSynthLoader.load();
    if (!result.isSuccess) {
      _isLibraryLoaded = false;
      _loadError = result.errorMessage;
      notifyListeners();
      showErrorToast(result.errorMessage ?? 'FluidSynth load failed');
      onLibraryLoadFailed?.call(_loadError);
      return;
    }

    _bindings = result.bindings;
    _loadedLibraryPath = result.loadedPath;
    _libraryVersion = result.version;
    _loadError = null;

    final initOk = _initEngine();
    _isLibraryLoaded = initOk;
    notifyListeners();
    if (!initOk) {
      onLibraryLoadFailed?.call(_loadError);
    }
  }

  bool _initEngine() {
    if (_bindings == null) return false;

    try {
      final b = _bindings!;
      _settings = b.newFluidSettings();
      if (_settings == null || _settings == nullptr) {
        _loadError =
            'Failed to allocate fluid_settings (new_fluid_settings returned null; out of memory or invalid library $_loadedLibraryPath).';
        showErrorToast(_loadError!);
        return false;
      }

      // Configure audio driver if not 'auto'
      if (_audioDriverName != 'auto') {
        final driverKey = 'audio.driver'.toNativeUtf8();
        final driverVal = _audioDriverName.toNativeUtf8();
        final rc = b.fluidSettingsSetStr(_settings!, driverKey, driverVal);
        calloc.free(driverKey);
        calloc.free(driverVal);
        if (rc != 0) {
          showErrorToast(
            'FluidSynth setting failed: audio.driver="$_audioDriverName" returned code $rc. '
            'This driver may not be compiled into or supported by $_loadedLibraryPath.',
          );
        }
      }

      // Configure sample rate & polyphony
      final srKey = 'synth.sample-rate'.toNativeUtf8();
      final srRc = b.fluidSettingsSetNum(_settings!, srKey, 44100.0);
      calloc.free(srKey);
      if (srRc != 0) {
        showErrorToast(
          'FluidSynth setting failed: synth.sample-rate=44100.0 returned code $srRc '
          '(library=$_loadedLibraryPath).',
        );
      }

      final polyKey = 'synth.polyphony'.toNativeUtf8();
      final polyRc = b.fluidSettingsSetInt(_settings!, polyKey, 256);
      calloc.free(polyKey);
      if (polyRc != 0) {
        showErrorToast(
          'FluidSynth setting failed: synth.polyphony=256 returned code $polyRc '
          '(library=$_loadedLibraryPath).',
        );
      }

      // Create synth
      _synth = b.newFluidSynth(_settings!);
      if (_synth == null || _synth == nullptr) {
        _loadError =
            'Failed to create fluid_synth (new_fluid_synth returned null with audioDriver=$_audioDriverName, library=$_loadedLibraryPath).';
        showErrorToast(_loadError!);
        return false;
      }

      // Set initial gain (scaled to prevent clipping/distortion)
      b.fluidSynthSetGain(_synth!, currentGain);

      // Audio driver is created on-demand when playback starts,
      // avoiding idle occupation of the audio output pipeline and silent audio battery drain.
      return true;
    } catch (e) {
      _loadError = 'Exception initializing FluidSynth engine: $e';
      debugPrint(_loadError);
      showErrorToast(_loadError!);
      return false;
    }
  }

  /// Ensure audio driver is running and occupying audio pipeline
  bool _startAudioDriver() {
    if (_bindings == null || _settings == null || _synth == null) return false;
    if (_settings == nullptr || _synth == nullptr) return false;
    if (_audioDriver != null && _audioDriver != nullptr) {
      return true; // Already started
    }

    try {
      _audioDriver = _bindings!.newFluidAudioDriver(_settings!, _synth!);
      if (_audioDriver == null || _audioDriver == nullptr) {
        debugPrint(
          'Warning: new_fluid_audio_driver returned null. Driver may be unavailable.',
        );
        return false;
      }
      return true;
    } catch (e) {
      debugPrint('Exception starting audio driver: $e');
      return false;
    }
  }

  /// Release audio driver and end audio pipeline occupation
  void _stopAudioDriver() {
    if (_bindings == null) return;
    if (_audioDriver != null && _audioDriver != nullptr) {
      try {
        _bindings!.deleteFluidAudioDriver(_audioDriver!);
      } catch (e) {
        debugPrint('Exception deleting audio driver: $e');
      }
      _audioDriver = null;
    }
  }

  Future<void> _teardownEngine() async {
    _stopProgressTimer();
    _isAutoAdvancing = false;
    _playRequestId++;
    _playbackState = FluidPlaybackState.stopped;

    final b = _bindings;
    if (b != null) {
      if (_player != null && _player != nullptr) {
        try {
          b.fluidPlayerStop(_player!);
          b.deleteFluidPlayer(_player!);
        } catch (_) {}
        _player = null;
      }

      if (_loadedSfId != null &&
          _loadedSfId! >= 0 &&
          _synth != null &&
          _synth != nullptr) {
        try {
          b.fluidSynthSfUnload(_synth!, _loadedSfId!, 1);
        } catch (_) {}
        _loadedSfId = null;
        _loadedSfPath = null;
      }
      _cleanupTempSoundFont();

      _stopAudioDriver();

      if (_synth != null && _synth != nullptr) {
        try {
          b.deleteFluidSynth(_synth!);
        } catch (_) {}
        _synth = null;
      }

      if (_settings != null && _settings != nullptr) {
        try {
          b.deleteFluidSettings(_settings!);
        } catch (_) {}
        _settings = null;
      }
    }
  }

  static bool _containsNonAscii(String path) =>
      path.codeUnits.any((c) => c > 0x7F);

  void _cleanupTempSoundFont() {
    final tempPath = _tempSoundFontPath;
    _tempSoundFontPath = null;
    if (tempPath == null) return;
    try {
      final file = File(tempPath);
      if (file.existsSync()) {
        file.deleteSync();
      }
    } catch (e) {
      debugPrint('Failed to clean up temp SoundFont ($tempPath): $e');
    }
  }

  /// Creates an ASCII-safe temp file for Windows SoundFont loading when 8.3
  /// short names are unavailable (e.g. exFAT or NTFS with 8dot3name disabled).
  Future<String?> _prepareAsciiFallbackSoundFont(String filePath) async {
    if (!Platform.isWindows) return null;
    final ext = p.extension(filePath);
    final tempPath = p.join(
      Directory.systemTemp.path,
      'synthbox_sf_${filePath.hashCode.toUnsigned(32)}_${DateTime.now().microsecondsSinceEpoch}$ext',
    );

    // Prefer a zero-copy NTFS hard link first.
    try {
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      final createHardLink = kernel32
          .lookupFunction<
            Int32 Function(Pointer<Utf16>, Pointer<Utf16>, Pointer<Void>),
            int Function(Pointer<Utf16>, Pointer<Utf16>, Pointer<Void>)
          >('CreateHardLinkW');
      final linkPtr = tempPath.toNativeUtf16();
      final existingPtr = filePath.toNativeUtf16();
      try {
        if (createHardLink(linkPtr, existingPtr, nullptr) != 0) {
          return tempPath;
        }
      } finally {
        calloc.free(linkPtr);
        calloc.free(existingPtr);
      }
    } catch (e) {
      debugPrint('CreateHardLinkW fallback: $e');
    }

    // Cross-volume or non-NTFS fallback: copy to system temp.
    try {
      await File(filePath).copy(tempPath);
      return tempPath;
    } catch (e) {
      debugPrint('SoundFont temp copy fallback failed: $e');
      return null;
    }
  }

  /// Converts a path to an 8.3 short path on Windows if needed, ensuring C standard library
  /// `fopen(path, "rb")` succeeds when paths contain non-ASCII characters (e.g. CJK/Japanese).
  static String _toNativePath(String path) {
    if (!Platform.isWindows) return path;
    try {
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      final getShortPathName = kernel32
          .lookupFunction<
            Uint32 Function(Pointer<Utf16>, Pointer<Utf16>, Uint32),
            int Function(Pointer<Utf16>, Pointer<Utf16>, int)
          >('GetShortPathNameW');
      final pathPtr = path.toNativeUtf16();
      final buf = calloc<Uint16>(1024).cast<Utf16>();
      try {
        final len = getShortPathName(pathPtr, buf, 1024);
        if (len > 0) {
          return buf.toDartString();
        }
      } finally {
        calloc.free(pathPtr);
        calloc.free(buf);
      }
    } catch (e) {
      debugPrint('GetShortPathNameW fallback: $e');
    }
    return path;
  }

  /// Loads a SoundFont file into the active synthesizer
  Future<bool> loadSoundFont(String rawFilePath) async {
    if (_bindings == null || _synth == null || _synth == nullptr) {
      return false;
    }

    final filePath = p.normalize(rawFilePath);
    final file = File(filePath);
    String? accessError;
    try {
      if (!await file.exists()) {
        accessError = 'File does not exist at path: $filePath';
      } else {
        final raf = await file.open(mode: FileMode.read);
        await raf.close();
      }
    } catch (e) {
      accessError = 'Failed to open file for reading ($filePath): ${e.runtimeType}: $e';
    }
    if (accessError != null) {
      showErrorToast(
        'Cannot access SoundFont "${p.basename(filePath)}", removed from list.\nReason: $accessError',
      );
      await onSoundFontInaccessible?.call(filePath, accessError);
      return false;
    }

    final b = _bindings!;

    // Unload previous SoundFont if one was loaded
    if (_loadedSfId != null && _loadedSfId! >= 0) {
      try {
        b.fluidSynthSfUnload(_synth!, _loadedSfId!, 1);
      } catch (e) {
        debugPrint('Error unloading previous SoundFont: $e');
      }
      _loadedSfId = null;
      _loadedSfPath = null;
    }
    _cleanupTempSoundFont();

    final nativePath = _toNativePath(filePath);
    final pathPtr = nativePath.toNativeUtf8();
    int sfId = b.fluidSynthSfLoad(_synth!, pathPtr, 1);
    calloc.free(pathPtr);

    if (sfId < 0 && Platform.isWindows && _containsNonAscii(nativePath)) {
      final fallbackPath = await _prepareAsciiFallbackSoundFont(filePath);
      if (fallbackPath != null) {
        final fallbackPtr = fallbackPath.toNativeUtf8();
        sfId = b.fluidSynthSfLoad(_synth!, fallbackPtr, 1);
        calloc.free(fallbackPtr);
        if (sfId >= 0) {
          _tempSoundFontPath = fallbackPath;
        } else {
          try {
            File(fallbackPath).deleteSync();
          } catch (_) {}
        }
      }
    }

    if (sfId < 0) {
      debugPrint('fluid_synth_sfload failed for $filePath with code $sfId');
      return false;
    }

    _loadedSfId = sfId;
    _loadedSfPath = filePath;

    // If a MIDI track is currently playing, silence active notes and seek to current tick so new soundfont presets take effect cleanly
    if (_player != null &&
        _player != nullptr &&
        _playbackState == FluidPlaybackState.playing) {
      b.fluidSynthAllSoundsOff(_synth!, -1);
      final tick = b.fluidPlayerGetCurrentTick(_player!);
      b.fluidPlayerSeek(_player!, tick);
    }

    notifyListeners();
    return true;
  }

  /// Unload current SoundFont
  Future<void> unloadSoundFont() async {
    if (_bindings != null &&
        _synth != null &&
        _synth != nullptr &&
        _loadedSfId != null &&
        _loadedSfId! >= 0) {
      try {
        _bindings!.fluidSynthSfUnload(_synth!, _loadedSfId!, 1);
      } catch (e) {
        debugPrint('Error unloading SoundFont: $e');
      }
      _loadedSfId = null;
      _loadedSfPath = null;
      _cleanupTempSoundFont();
      notifyListeners();
    }
  }

  /// Start playing a MIDI file
  Future<bool> playMidi(String rawMidiPath) async {
    final requestId = ++_playRequestId;
    if (_bindings == null || _synth == null || _synth == nullptr) {
      return false;
    }

    final midiPath = p.normalize(rawMidiPath);
    final file = File(midiPath);
    if (!await file.exists()) {
      return false;
    }
    if (requestId != _playRequestId) return false;

    final Uint8List midiBytes;
    try {
      midiBytes = await file.readAsBytes();
    } catch (e) {
      debugPrint('Error reading MIDI file ($midiPath): $e');
      return false;
    }
    if (requestId != _playRequestId) return false;
    if (_bindings == null || _synth == null || _synth == nullptr) {
      return false;
    }

    final parsedMidiInfo = MidiFileInfo.parseBytes(midiBytes);
    final b = _bindings!;

    // Stop and delete previous player if exists
    if (_player != null && _player != nullptr) {
      b.fluidPlayerStop(_player!);
      b.fluidPlayerJoin(_player!);
      b.deleteFluidPlayer(_player!);
      _player = null;
    }

    // Completely cut off all voices, release tails, and lingering notes from previous song
    b.fluidSynthAllSoundsOff(_synth!, -1);
    b.fluidSynthAllNotesOff(_synth!, -1);
    b.fluidSynthSystemReset(_synth!);
    b.fluidSynthSetGain(_synth!, currentGain);

    // Ensure audio driver is active to output audio
    _startAudioDriver();

    _player = b.newFluidPlayer(_synth!);
    if (_player == null || _player == nullptr) {
      debugPrint('Failed to create new_fluid_player');
      _player = null;
      _stopAudioDriver();
      return false;
    }

    int addRes;
    if (b.fluidPlayerAddMem != null && midiBytes.isNotEmpty) {
      final memPtr = calloc<Uint8>(midiBytes.length);
      try {
        memPtr.asTypedList(midiBytes.length).setAll(0, midiBytes);
        addRes = b.fluidPlayerAddMem!(_player!, memPtr, midiBytes.length);
      } finally {
        calloc.free(memPtr);
      }
    } else {
      final nativePath = _toNativePath(midiPath);
      final pathPtr = nativePath.toNativeUtf8();
      try {
        addRes = b.fluidPlayerAdd(_player!, pathPtr);
      } finally {
        calloc.free(pathPtr);
      }
    }

    if (addRes != 0) {
      debugPrint('fluid_player_add returned $addRes');
      b.deleteFluidPlayer(_player!);
      _player = null;
      _stopAudioDriver();
      return false;
    }

    // Configure loop: -1 for infinite loop, 1 for single play
    b.fluidPlayerSetLoop(_player!, _loopMode == LoopMode.single ? -1 : 1);

    final playRes = b.fluidPlayerPlay(_player!);
    if (playRes != 0) {
      debugPrint('fluid_player_play returned $playRes');
      b.fluidPlayerStop(_player!);
      b.deleteFluidPlayer(_player!);
      _player = null;
      _stopAudioDriver();
      return false;
    }

    _currentMidiPath = midiPath;
    _currentMidiTitle = p.basename(midiPath);
    _playbackState = FluidPlaybackState.playing;

    final existingIdx = _playlist.indexWhere(
      (pItem) => p.equals(pItem, midiPath),
    );
    if (existingIdx >= 0) {
      _playlistIndex = existingIdx;
    } else {
      _playlist = [midiPath];
      _playlistIndex = 0;
      _shuffleHistory.clear();
      _shuffleHistory.add(0);
    }

    _midiInfo = parsedMidiInfo;
    _division = parsedMidiInfo.division;
    try {
      final div = b.fluidPlayerGetDivision(_player!);
      if (div > 0) _division = div;
    } catch (_) {}

    final rawTotalTicks = b.fluidPlayerGetTotalTicks(_player!);
    _totalTicks = _midiInfo != null
        ? _midiInfo!.effectiveEndTick(rawTotalTicks)
        : rawTotalTicks;
    _bpm = b.fluidPlayerGetBpm(_player!);
    _currentTick = 0;

    _startProgressTimer();
    notifyListeners();
    return true;
  }

  /// Pause current playback
  void pause() {
    if (_bindings == null || _player == null || _player == nullptr) return;
    if (_playbackState != FluidPlaybackState.playing) return;

    final b = _bindings!;
    _currentTick = b.fluidPlayerGetCurrentTick(_player!);
    b.fluidPlayerStop(_player!);
    b.fluidPlayerJoin(_player!);
    if (_synth != null && _synth != nullptr) {
      b.fluidSynthAllSoundsOff(_synth!, -1);
      b.fluidSynthAllNotesOff(_synth!, -1);
    }
    // Release audio pipeline occupation immediately on pause
    _stopAudioDriver();

    _playbackState = FluidPlaybackState.paused;
    _stopProgressTimer();
    notifyListeners();
  }

  /// Resume playback from paused position
  void resume() {
    if (_bindings == null || _player == null || _player == nullptr) return;
    if (_playbackState != FluidPlaybackState.paused) return;

    // Restart audio driver before resuming playback
    _startAudioDriver();

    final b = _bindings!;
    b.fluidPlayerSeek(_player!, _currentTick);
    b.fluidPlayerPlay(_player!);
    _playbackState = FluidPlaybackState.playing;
    _startProgressTimer();
    notifyListeners();
  }

  /// Stop playback
  void stop() {
    _stopProgressTimer();
    _isAutoAdvancing = false;
    _playRequestId++;
    if (_bindings != null) {
      final b = _bindings!;
      if (_player != null && _player != nullptr) {
        b.fluidPlayerStop(_player!);
        b.fluidPlayerJoin(_player!);
        b.deleteFluidPlayer(_player!);
        _player = null;
      }
      if (_synth != null && _synth != nullptr) {
        b.fluidSynthAllSoundsOff(_synth!, -1);
        b.fluidSynthAllNotesOff(_synth!, -1);
        b.fluidSynthSystemReset(_synth!);
        b.fluidSynthSetGain(_synth!, currentGain);
      }
      // Release audio pipeline occupation immediately on stop
      _stopAudioDriver();
    }
    _playbackState = FluidPlaybackState.stopped;
    _currentTick = 0;
    progressNotifier.value = 0;
    notifyListeners();
  }

  /// Seek to a tick position
  void seek(int tick) {
    if (_bindings == null || _player == null || _player == nullptr) return;
    final b = _bindings!;
    final target = tick.clamp(0, _totalTicks);
    b.fluidPlayerSeek(_player!, target);
    _currentTick = target;
    progressNotifier.value = target;
    notifyListeners();
  }

  /// Seek to a time position in seconds
  void seekSeconds(double seconds) {
    if (seconds.isNaN || seconds.isInfinite) return;
    if (_midiInfo != null) {
      seek(_midiInfo!.secondsToTick(seconds));
    } else if (_division > 0 && _bpm > 0) {
      final tick = (seconds * _bpm * _division / 60.0).round();
      seek(tick);
    }
  }

  /// Set playlist of MIDI files
  void setPlaylist(List<String> paths, {int initialIndex = 0}) {
    _playlist = List<String>.from(paths);
    _playlistIndex = _playlist.isEmpty
        ? -1
        : initialIndex.clamp(0, _playlist.length - 1);
    _shuffleHistory.clear();
    if (_playlistIndex >= 0) {
      _shuffleHistory.add(_playlistIndex);
    }
    notifyListeners();
  }

  /// Cycle through loop modes: none -> playlist -> single -> none
  void cycleLoopMode() {
    switch (_loopMode) {
      case LoopMode.none:
        _loopMode = LoopMode.playlist;
        break;
      case LoopMode.playlist:
        _loopMode = LoopMode.single;
        break;
      case LoopMode.single:
        _loopMode = LoopMode.none;
        break;
    }
    if (_bindings != null && _player != null && _player != nullptr) {
      _bindings!.fluidPlayerSetLoop(
        _player!,
        _loopMode == LoopMode.single ? -1 : 1,
      );
    }
    notifyListeners();
  }

  /// Explicitly set loop mode
  void setLoopMode(LoopMode mode) {
    _loopMode = mode;
    if (_bindings != null && _player != null && _player != nullptr) {
      _bindings!.fluidPlayerSetLoop(
        _player!,
        _loopMode == LoopMode.single ? -1 : 1,
      );
    }
    notifyListeners();
  }

  /// Backward-compatible setLoop
  void setLoop(bool loop) {
    setLoopMode(loop ? LoopMode.playlist : LoopMode.none);
  }

  /// Toggle shuffle mode
  void toggleShuffle() {
    _isShuffle = !_isShuffle;
    _shuffleHistory.clear();
    if (_playlistIndex >= 0 && _playlistIndex < _playlist.length) {
      _shuffleHistory.add(_playlistIndex);
    }
    notifyListeners();
  }

  /// Play next track in playlist
  Future<bool> playNext({bool autoAdvance = false}) async {
    if (_playlist.isEmpty) {
      if (autoAdvance) stop();
      return false;
    }

    if (_isShuffle) {
      if (_playlist.length == 1) {
        if (_loopMode == LoopMode.none && autoAdvance) {
          stop();
          return false;
        }
        return playMidi(_playlist[0]);
      }

      if (_loopMode == LoopMode.none && autoAdvance) {
        final playedIndices = _shuffleHistory.toSet();
        if (playedIndices.length >= _playlist.length) {
          stop();
          return false;
        }
        final unplayed = <int>[];
        for (int i = 0; i < _playlist.length; i++) {
          if (!playedIndices.contains(i)) {
            unplayed.add(i);
          }
        }
        if (unplayed.isEmpty) {
          stop();
          return false;
        }
        final nextIdx = unplayed[_random.nextInt(unplayed.length)];
        _playlistIndex = nextIdx;
        _shuffleHistory.add(nextIdx);
        return playMidi(_playlist[_playlistIndex]);
      }

      int nextIdx;
      do {
        nextIdx = _random.nextInt(_playlist.length);
      } while (nextIdx == _playlistIndex && _playlist.length > 1);

      _playlistIndex = nextIdx;
      _shuffleHistory.add(nextIdx);
      return playMidi(_playlist[_playlistIndex]);
    }

    // Sequential next
    if (_playlistIndex < _playlist.length - 1) {
      _playlistIndex++;
      return playMidi(_playlist[_playlistIndex]);
    } else {
      // Reached the end of playlist
      if (_loopMode == LoopMode.playlist) {
        _playlistIndex = 0;
        return playMidi(_playlist[0]);
      } else {
        if (autoAdvance) {
          stop();
        }
        return false;
      }
    }
  }

  /// Play previous track in playlist
  Future<bool> playPrevious() async {
    if (_playlist.isEmpty) return false;

    // If more than 3 seconds into current track, restart current track from beginning
    if (currentTimeInSeconds > 3.0) {
      seek(0);
      return true;
    }

    if (_isShuffle) {
      if (_shuffleHistory.length > 1) {
        _shuffleHistory.removeLast(); // pop current
        _playlistIndex = _shuffleHistory.last;
        return playMidi(_playlist[_playlistIndex]);
      } else {
        return playMidi(_playlist[_playlistIndex]);
      }
    }

    // Sequential previous
    if (_playlistIndex > 0) {
      _playlistIndex--;
      return playMidi(_playlist[_playlistIndex]);
    } else {
      if (_loopMode == LoopMode.playlist) {
        _playlistIndex = _playlist.length - 1;
        return playMidi(_playlist[_playlistIndex]);
      } else {
        seek(0);
        return true;
      }
    }
  }

  /// Add a track to playlist to be played next (immediately after current index)
  void addToPlaylistNext(String path) {
    final existingIdx = _playlist.indexWhere((item) => p.equals(item, path));
    if (existingIdx == _playlistIndex && existingIdx >= 0) {
      // Currently playing this track already
      return;
    }
    var targetPath = path;
    if (existingIdx >= 0) {
      targetPath = _playlist.removeAt(existingIdx);
      if (existingIdx < _playlistIndex) {
        _playlistIndex--;
      }
    }
    if (_playlist.isEmpty) {
      _playlist.add(targetPath);
      _playlistIndex = 0;
    } else if (_playlistIndex >= 0 && _playlistIndex < _playlist.length) {
      _playlist.insert(_playlistIndex + 1, targetPath);
    } else {
      _playlist.add(targetPath);
      _playlistIndex = 0;
    }
    notifyListeners();
  }

  /// Remove a track from playlist at index
  void removeFromPlaylist(int index) {
    if (index < 0 || index >= _playlist.length) return;
    final isRemovingCurrent = (index == _playlistIndex);
    _playlist.removeAt(index);
    if (_playlist.isEmpty) {
      _playlistIndex = -1;
      _shuffleHistory.clear();
      if (isRemovingCurrent) {
        stop();
      }
    } else if (index < _playlistIndex) {
      _playlistIndex--;
    } else if (_playlistIndex >= _playlist.length) {
      _playlistIndex = _playlist.length - 1;
    }
    notifyListeners();
  }

  /// Reorder items in playlist using post-removal target index.
  void reorderPlaylist(int oldIndex, int newIndex) {
    if (oldIndex < 0 || oldIndex >= _playlist.length) return;
    if (newIndex < 0 || newIndex >= _playlist.length) return;
    if (oldIndex == newIndex) return;

    final item = _playlist.removeAt(oldIndex);
    _playlist.insert(newIndex, item);

    if (_playlistIndex == oldIndex) {
      _playlistIndex = newIndex;
    } else if (oldIndex < _playlistIndex && newIndex >= _playlistIndex) {
      _playlistIndex--;
    } else if (oldIndex > _playlistIndex && newIndex <= _playlistIndex) {
      _playlistIndex++;
    }
    notifyListeners();
  }

  /// Clear the playlist
  void clearPlaylist() {
    _playlist.clear();
    _playlistIndex = -1;
    _shuffleHistory.clear();
    notifyListeners();
  }

  /// Play a specific item in the playlist by index
  Future<bool> playPlaylistItem(int index) async {
    if (index < 0 || index >= _playlist.length) return false;
    _playlistIndex = index;
    if (_isShuffle) {
      _shuffleHistory.add(index);
    }
    return playMidi(_playlist[index]);
  }

  /// Set volume / master gain (0.0 to 1.0)
  void setVolume(double vol) {
    _volume = vol.clamp(0.0, 1.0);
    if (_bindings != null && _synth != null && _synth != nullptr) {
      _bindings!.fluidSynthSetGain(_synth!, currentGain);
    }
    notifyListeners();
    runPrefWrite(
      (prefs) => prefs.setDouble(_prefVolumeKey, _volume),
      'volume',
    );
  }

  /// Test sound: Plays a middle C (60) note with velocity 100 for 400ms
  Future<bool> testNote() async {
    if (_bindings == null || _synth == null || _synth == nullptr) {
      return false;
    }
    final b = _bindings!;
    final wasDriverActive = (_audioDriver != null && _audioDriver != nullptr);
    if (!wasDriverActive) {
      _startAudioDriver();
    }
    try {
      b.fluidSynthNoteOn(_synth!, 0, 60, 100);
      Future.delayed(const Duration(milliseconds: 400), () {
        if (_synth != null && _synth != nullptr) {
          b.fluidSynthNoteOff(_synth!, 0, 60);
        }
        // If playback is not active, release audio pipeline after note and reverberation fade
        if (!wasDriverActive) {
          Future.delayed(const Duration(milliseconds: 600), () {
            if (_playbackState != FluidPlaybackState.playing) {
              _stopAudioDriver();
            }
          });
        }
      });
      return true;
    } catch (e) {
      debugPrint('testNote error: $e');
      if (!wasDriverActive) {
        _stopAudioDriver();
      }
      return false;
    }
  }

  void _startProgressTimer() {
    _stopProgressTimer();
    _progressTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (_bindings != null && _player != null && _player != nullptr) {
        final b = _bindings!;
        final status = b.fluidPlayerGetStatus(_player!);
        _currentTick = b.fluidPlayerGetCurrentTick(_player!);
        final rawTotalTicks = b.fluidPlayerGetTotalTicks(_player!);
        _totalTicks = _midiInfo != null
            ? _midiInfo!.effectiveEndTick(rawTotalTicks)
            : rawTotalTicks;
        _bpm = b.fluidPlayerGetBpm(_player!);
        try {
          final div = b.fluidPlayerGetDivision(_player!);
          if (div > 0) _division = div;
        } catch (_) {}

        if (status == FluidPlayerStatus.done ||
            (_totalTicks > 0 && _currentTick >= _totalTicks)) {
          if (_isAutoAdvancing) return;
          _isAutoAdvancing = true;
          _stopProgressTimer();
          unawaited(_handleTrackCompleted());
        }
        progressNotifier.value = _currentTick;
      }
    });
  }

  Future<void> _handleTrackCompleted() async {
    try {
      if (_loopMode == LoopMode.single) {
        if (_currentMidiPath != null) {
          await playMidi(_currentMidiPath!);
        } else {
          stop();
        }
      } else {
        final hasMore = await playNext(autoAdvance: true);
        if (!hasMore && _playbackState != FluidPlaybackState.playing) {
          stop();
        }
      }
    } finally {
      _isAutoAdvancing = false;
    }
  }

  void _stopProgressTimer() {
    _progressTimer?.cancel();
    _progressTimer = null;
  }

  @override
  void dispose() {
    _stopProgressTimer();
    progressNotifier.dispose();
    _teardownEngine();
    super.dispose();
  }
}
