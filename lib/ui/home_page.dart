import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import '../i18n/i18n_service.dart';
import '../services/file_service.dart';
import '../services/fluidsynth_service.dart';
import '../services/soundfont_service.dart';
import 'export_audio_dialog.dart';
import 'player_widget.dart';
import 'settings_page.dart';

class MainNavigationPage extends StatefulWidget {
  final FileService fileService;
  final FluidSynthService fluidService;
  final SoundFontService soundFontService;
  final I18nService i18nService;

  const MainNavigationPage({
    super.key,
    required this.fileService,
    required this.fluidService,
    required this.soundFontService,
    required this.i18nService,
  });

  @override
  State<MainNavigationPage> createState() => _MainNavigationPageState();
}

class _MainNavigationPageState extends State<MainNavigationPage>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.fluidService.stop();
    super.dispose();
  }

  /// Terminates playback whenever Flutter triggers a hot reload
  @override
  void reassemble() {
    super.reassemble();
    widget.fluidService.stop();
  }

  /// Terminates playback when application requests exit (e.g. desktop window close or Alt+F4 / Cmd+Q)
  @override
  Future<AppExitResponse> didRequestAppExit() async {
    widget.fluidService.stop();
    return AppExitResponse.exit;
  }

  /// Terminates playback when app lifecycle transitions to detached (app is killed/destroyed).
  /// Note: paused state is NOT stopped so background playback continues on mobile and desktop.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      widget.fluidService.stop();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.fileService,
      builder: (context, _) {
        return PopScope(
          canPop: !widget.fileService.canNavigateUp,
          onPopInvokedWithResult: (didPop, result) {
            if (didPop) return;
            if (widget.fileService.canNavigateUp) {
              widget.fileService.navigateUp();
            }
          },
          child: Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              if (event is KeyDownEvent) {
                final isBrowserBack =
                    event.logicalKey == LogicalKeyboardKey.browserBack ||
                    event.logicalKey == LogicalKeyboardKey.goBack;
                final isAltUp =
                    HardwareKeyboard.instance.isAltPressed &&
                    event.logicalKey == LogicalKeyboardKey.arrowUp;
                final isCmdUp =
                    HardwareKeyboard.instance.isMetaPressed &&
                    event.logicalKey == LogicalKeyboardKey.arrowUp;

                if (isBrowserBack || isAltUp || isCmdUp) {
                  if (widget.fileService.canNavigateUp) {
                    widget.fileService.navigateUp();
                    return KeyEventResult.handled;
                  }
                }
              }
              return KeyEventResult.ignored;
            },
            child: Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (event) {
                if ((event.buttons & kBackMouseButton) != 0) {
                  if (widget.fileService.canNavigateUp) {
                    widget.fileService.navigateUp();
                  }
                }
              },
              child: FileBrowserView(
                fileService: widget.fileService,
                fluidService: widget.fluidService,
                soundFontService: widget.soundFontService,
                i18nService: widget.i18nService,
              ),
            ),
          ),
        );
      },
    );
  }
}

class FileBrowserView extends StatefulWidget {
  final FileService fileService;
  final FluidSynthService fluidService;
  final SoundFontService soundFontService;
  final I18nService i18nService;

  const FileBrowserView({
    super.key,
    required this.fileService,
    required this.fluidService,
    required this.soundFontService,
    required this.i18nService,
  });

  @override
  State<FileBrowserView> createState() => _FileBrowserViewState();
}

class _FileBrowserViewState extends State<FileBrowserView> {
  final TextEditingController _filterController = TextEditingController();
  final FocusNode _filterFocusNode = FocusNode();
  String _filterQuery = '';
  String? _lastDirectoryPath;
  bool _wasLoading = false;
  List<String> _lastFilePaths = const [];

  @override
  void initState() {
    super.initState();
    _lastDirectoryPath = widget.fileService.currentDirectoryPath;
    _wasLoading = widget.fileService.isLoading;
    _lastFilePaths = widget.fileService.currentFiles
        .map((item) => item.path)
        .toList();
    widget.fileService.addListener(_onFileServiceChanged);
  }

  @override
  void didUpdateWidget(FileBrowserView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.fileService != widget.fileService) {
      oldWidget.fileService.removeListener(_onFileServiceChanged);
      widget.fileService.addListener(_onFileServiceChanged);
      _lastDirectoryPath = widget.fileService.currentDirectoryPath;
      _wasLoading = widget.fileService.isLoading;
      _lastFilePaths = widget.fileService.currentFiles
          .map((item) => item.path)
          .toList();
    }
  }

  bool get _shouldAutoFocusFilter =>
      defaultTargetPlatform != TargetPlatform.android &&
      defaultTargetPlatform != TargetPlatform.iOS;

  void _requestFilterFocus() {
    if (!_shouldAutoFocusFilter) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (ModalRoute.of(context)?.isCurrent ?? true) {
        _filterFocusNode.requestFocus();
      }
    });
  }

  void _onFileServiceChanged() {
    final currentPath = widget.fileService.currentDirectoryPath;
    final isLoading = widget.fileService.isLoading;
    final currentFilePaths = widget.fileService.currentFiles
        .map((item) => item.path)
        .toList();

    final pathChanged = currentPath != _lastDirectoryPath;
    final finishedLoading = _wasLoading && !isLoading;
    final filesChanged = !listEquals(currentFilePaths, _lastFilePaths);

    _lastDirectoryPath = currentPath;
    _wasLoading = isLoading;
    _lastFilePaths = currentFilePaths;

    if (pathChanged &&
        (_filterController.text.isNotEmpty || _filterQuery.isNotEmpty)) {
      _filterController.clear();
      if (mounted) {
        setState(() => _filterQuery = '');
      } else {
        _filterQuery = '';
      }
    }

    if (!isLoading && (pathChanged || finishedLoading || filesChanged)) {
      _requestFilterFocus();
    }
  }

  @override
  void dispose() {
    widget.fileService.removeListener(_onFileServiceChanged);
    _filterFocusNode.dispose();
    _filterController.dispose();
    super.dispose();
  }

  Future<void> _handleFileClick(
    BuildContext context,
    DiscoveredFileItem item, {
    bool singleOnly = false,
  }) async {
    if (item.isDirectory) {
      await widget.fileService.navigateTo(item.path);
      return;
    }

    if (item.isMidi) {
      // If tapping the currently active MIDI track and not single-only override, toggle pause/play
      if (!singleOnly &&
          widget.fluidService.currentMidiPath != null &&
          p.equals(widget.fluidService.currentMidiPath!, item.path)) {
        if (widget.fluidService.isPlaying) {
          widget.fluidService.pause();
          return;
        } else if (widget.fluidService.isPaused) {
          widget.fluidService.resume();
          return;
        }
      }

      // Check if FluidSynth library is loaded!
      if (!widget.fluidService.isLibraryLoaded) {
        _showNoFluidSynthDialog(context);
        return;
      }

      // Check if SoundFont is loaded or available
      if (!widget.fluidService.hasLoadedSoundFont) {
        // Try auto-loading active SoundFont from service if exists
        final activeSf = widget.soundFontService.activeSoundFontPath;
        if (activeSf != null &&
            await widget.soundFontService.ensureAccessibleOrRemove(activeSf)) {
          final loaded = await widget.fluidService.loadSoundFont(activeSf);
          if (!loaded) {
            if (context.mounted) {
              _showNoSoundFontDialog(context);
            }
            return;
          }
        } else {
          if (context.mounted) {
            _showNoSoundFontDialog(context);
          }
          return;
        }
      }

      // Populate playlist: singleOnly or all MIDI files in current folder
      if (singleOnly) {
        widget.fluidService.setPlaylist([item.path], initialIndex: 0);
      } else {
        final allMidi = widget.fileService.currentFiles
            .where((f) => f.isMidi)
            .map((f) => f.path)
            .toList();
        final idx = allMidi.indexWhere((fPath) => p.equals(fPath, item.path));
        widget.fluidService.setPlaylist(allMidi, initialIndex: idx >= 0 ? idx : 0);
      }

      // Play MIDI file
      final success = await widget.fluidService.playMidi(item.path);
      if (!success && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(context.tr('common_error')),
            backgroundColor: Colors.red,
          ),
        );
      }
    } else if (item.isSoundFont) {
      // Save SoundFont to known list and activate it!
      final added = await widget.soundFontService.addAndActivateSoundFont(
        item.path,
      );
      if (added) {
        if (widget.fluidService.isLibraryLoaded) {
          final loaded = await widget.fluidService.loadSoundFont(item.path);
          if (context.mounted) {
            if (loaded) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    '${context.tr('sf_toast_added')}: ${item.name}',
                  ),
                  duration: const Duration(seconds: 2),
                ),
              );
            } else {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(context.tr('sf_load_error')),
                  backgroundColor: Colors.red,
                ),
              );
            }
          }
        } else {
          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(context.tr('sf_toast_lib_missing')),
                backgroundColor: Colors.orange.shade800,
                duration: const Duration(seconds: 4),
                action: SnackBarAction(
                  label: context.tr('home_btn_goto_settings'),
                  textColor: Colors.white,
                  onPressed: () {
                    Navigator.of(context).push(
                      MaterialPageRoute(
                        builder: (_) => SettingsPage(
                          fluidService: widget.fluidService,
                          soundFontService: widget.soundFontService,
                          i18nService: widget.i18nService,
                        ),
                      ),
                    );
                  },
                ),
              ),
            );
          }
        }
      } else {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(context.tr('sf_load_error')),
              backgroundColor: Colors.red,
            ),
          );
        }
      }
    }
  }

  void _showNoFluidSynthDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded),
        title: Text(context.tr('common_warning')),
        content: Text(context.tr('home_prompt_lib_not_loaded')),
        actions: [
          TextButton(
            child: Text(context.tr('common_cancel')),
            onPressed: () => Navigator.of(ctx).pop(),
          ),
          FilledButton(
            child: Text(context.tr('home_btn_goto_settings')),
            onPressed: () {
              Navigator.of(ctx).pop();
              Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => SettingsPage(
                    fluidService: widget.fluidService,
                    soundFontService: widget.soundFontService,
                    i18nService: widget.i18nService,
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  void _showNoSoundFontDialog(BuildContext context) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.warning_amber_rounded),
        title: Text(context.tr('common_warning')),
        content: Text(context.tr('home_prompt_select_soundfont')),
        actions: [
          TextButton(
            child: Text(context.tr('common_ok')),
            onPressed: () => Navigator.of(ctx).pop(),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isWide =
        MediaQuery.sizeOf(context).width >= PlayerWidget.wideBreakpoint;
    final playerBottomPadding =
        (isWide ? 144.0 : 196.0) + MediaQuery.paddingOf(context).bottom;

    return ListenableBuilder(
      listenable: Listenable.merge([
        widget.fileService,
        widget.fluidService,
        widget.soundFontService,
      ]),
      builder: (ctx, _) {
        final trimmedQuery = _filterQuery.trim().toLowerCase();
        final filteredFiles = trimmedQuery.isEmpty
            ? widget.fileService.currentFiles
            : widget.fileService.currentFiles
                  .where(
                    (item) => item.name.toLowerCase().contains(trimmedQuery),
                  )
                  .toList();

        return Scaffold(
          extendBody: true,
          appBar: AppBar(
            toolbarHeight: 52,
            titleSpacing: 4,
            elevation: 0,
            scrolledUnderElevation: 0,
            backgroundColor: theme.colorScheme.surfaceContainerHighest,
            title: Row(
              children: [
                IconButton(
                  icon: const Icon(Icons.home, size: 20),
                  tooltip: context.tr('home_btn_home'),
                  onPressed: () => widget.fileService.navigateToHome(),
                ),
                if (defaultTargetPlatform != TargetPlatform.android &&
                    defaultTargetPlatform != TargetPlatform.iOS)
                  IconButton(
                    icon: const Icon(Icons.storage_rounded, size: 20),
                    tooltip: context.tr('home_btn_volumes'),
                    onPressed: () => widget.fileService.navigateToVolumes(),
                  ),
                IconButton(
                  icon: const Icon(Icons.arrow_upward, size: 20),
                  tooltip: context.tr('home_btn_parent_dir'),
                  onPressed: widget.fileService.canNavigateUp
                      ? () => widget.fileService.navigateUp()
                      : null,
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    widget.fileService.isDrivesView
                        ? context.tr('home_this_pc')
                        : (widget.fileService.currentDirectoryPath ?? ''),
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            actions: [
              IconButton(
                tooltip: context.tr('home_tab_settings'),
                icon: const Icon(Icons.settings, size: 20),
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => SettingsPage(
                        fluidService: widget.fluidService,
                        soundFontService: widget.soundFontService,
                        i18nService: widget.i18nService,
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(width: 4),
            ],
          ),
          body: Column(
            children: [
              // FluidSynth dynamic library not loaded warning banner
              if (!widget.fluidService.isLibraryLoaded)
                Container(
                  color: theme.colorScheme.errorContainer,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.error_outline,
                        color: theme.colorScheme.onErrorContainer,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          context.tr('home_lib_not_loaded'),
                          style: TextStyle(
                            color: theme.colorScheme.onErrorContainer,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => SettingsPage(
                                fluidService: widget.fluidService,
                                soundFontService: widget.soundFontService,
                                i18nService: widget.i18nService,
                              ),
                            ),
                          );
                        },
                        child: Text(context.tr('home_btn_goto_settings')),
                      ),
                    ],
                  ),
                ),

              // Permission check warning if needed
              if (!widget.fileService.permissionGranted)
                Container(
                  color: theme.colorScheme.tertiaryContainer,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.warning_amber_rounded,
                        color: theme.colorScheme.onTertiaryContainer,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          context.tr('home_permission_denied'),
                          style: TextStyle(
                            color: theme.colorScheme.onTertiaryContainer,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () =>
                            widget.fileService.requestStoragePermissions(),
                        child: Text(context.tr('home_btn_request_permission')),
                      ),
                    ],
                  ),
                ),

              // File filter input bar
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                child: TextField(
                  controller: _filterController,
                  focusNode: _filterFocusNode,
                  onChanged: (value) => setState(() => _filterQuery = value),
                  decoration: InputDecoration(
                    hintText: context.tr('home_filter_hint'),
                    prefixIcon: const Icon(Icons.search_rounded, size: 20),
                    suffixIcon: _filterQuery.isNotEmpty
                        ? IconButton(
                            tooltip: context.tr('home_filter_clear'),
                            icon: const Icon(Icons.clear_rounded, size: 20),
                            onPressed: () {
                              _filterController.clear();
                              setState(() => _filterQuery = '');
                            },
                          )
                        : null,
                    isDense: true,
                    filled: true,
                    fillColor: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.5),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: BorderSide.none,
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                  ),
                ),
              ),

              // Loading indicator or file list with pull-to-refresh
              Expanded(
                child: Listener(
                  behavior: HitTestBehavior.translucent,
                  onPointerUp: (_) => _requestFilterFocus(),
                  child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(context).copyWith(
                      dragDevices: {
                        PointerDeviceKind.touch,
                        PointerDeviceKind.mouse,
                        PointerDeviceKind.trackpad,
                        PointerDeviceKind.stylus,
                      },
                    ),
                    child: RefreshIndicator(
                      onRefresh: () =>
                          widget.fileService.scanCurrentDirectory(),
                      child: widget.fileService.isLoading
                          ? Center(
                              child: Padding(
                                padding: EdgeInsets.only(
                                  bottom: playerBottomPadding,
                                ),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const CircularProgressIndicator(),
                                    const SizedBox(height: 12),
                                    Text(context.tr('common_loading')),
                                  ],
                                ),
                              ),
                            )
                          : filteredFiles.isEmpty
                          ? LayoutBuilder(
                              builder: (context, constraints) =>
                                  SingleChildScrollView(
                                    physics:
                                        const AlwaysScrollableScrollPhysics(),
                                    padding: EdgeInsets.only(
                                      bottom: playerBottomPadding,
                                    ),
                                    child: ConstrainedBox(
                                      constraints: BoxConstraints(
                                        minHeight: constraints.maxHeight -
                                            playerBottomPadding,
                                      ),
                                      child: Center(
                                        child: Padding(
                                          padding: const EdgeInsets.all(32),
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                widget
                                                        .fileService
                                                        .currentFiles
                                                        .isEmpty
                                                    ? Icons.folder_open
                                                    : Icons.search_off_rounded,
                                                size: 64,
                                                color: theme.disabledColor,
                                              ),
                                              const SizedBox(height: 16),
                                              Text(
                                                widget
                                                        .fileService
                                                        .currentFiles
                                                        .isEmpty
                                                    ? context.tr(
                                                        'home_no_files_found',
                                                      )
                                                    : context.tr(
                                                        'home_filter_no_matches',
                                                      ),
                                                textAlign: TextAlign.center,
                                                style: theme
                                                    .textTheme
                                                    .bodyMedium
                                                    ?.copyWith(
                                                      color: theme
                                                          .colorScheme
                                                          .onSurfaceVariant,
                                                    ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                            )
                          : ListView.separated(
                              physics: const AlwaysScrollableScrollPhysics(),
                              padding: EdgeInsets.only(
                                bottom: playerBottomPadding,
                              ),
                              itemCount: filteredFiles.length,
                              separatorBuilder: (context, index) =>
                                  const Divider(height: 1),
                              itemBuilder: (ctx, index) {
                                final item = filteredFiles[index];
                                return _buildFileTile(context, item);
                              },
                            ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          bottomNavigationBar: ListenableBuilder(
            listenable: Listenable.merge([
              widget.fluidService,
              widget.soundFontService,
            ]),
            builder: (ctx, _) {
              return PlayerWidget(
                fluidService: widget.fluidService,
                soundFontService: widget.soundFontService,
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildFileTile(BuildContext context, DiscoveredFileItem item) {
    final theme = Theme.of(context);

    if (item.isDirectory) {
      return ListTile(
        leading: CircleAvatar(
          backgroundColor: theme.colorScheme.secondaryContainer,
          child: Icon(
            item.isDrive ? Icons.storage_rounded : Icons.folder_rounded,
            color: theme.colorScheme.onSecondaryContainer,
            size: 20,
          ),
        ),
        title: Text(
          item.name,
          style: theme.textTheme.bodyLarge?.copyWith(
            fontWeight: FontWeight.w500,
          ),
        ),
        subtitle: Text(
          item.isDrive
              ? context.tr('home_item_badge_drive')
              : context.tr('home_item_badge_directory'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        trailing: Icon(
          Icons.chevron_right_rounded,
          size: 20,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        onTap: () => _handleFileClick(context, item),
      );
    }

    if (item.isMidi) {
      final isCurrentTrack =
          widget.fluidService.currentMidiPath != null &&
          p.equals(widget.fluidService.currentMidiPath!, item.path);
      final isCurrentPlaying = isCurrentTrack && widget.fluidService.isPlaying;

      return ListTile(
        leading: CircleAvatar(
          backgroundColor: isCurrentPlaying
              ? theme.colorScheme.primary
              : isCurrentTrack
              ? theme.colorScheme.primaryContainer
              : theme.colorScheme.surfaceContainerHighest,
          child: Icon(
            isCurrentPlaying
                ? Icons.equalizer_rounded
                : isCurrentTrack
                ? Icons.play_arrow_rounded
                : Icons.music_note_rounded,
            color: isCurrentPlaying
                ? theme.colorScheme.onPrimary
                : isCurrentTrack
                ? theme.colorScheme.onPrimaryContainer
                : theme.colorScheme.onSurfaceVariant,
            size: 20,
          ),
        ),
        title: Text(
          item.name,
          style: theme.textTheme.bodyLarge?.copyWith(
            fontWeight: isCurrentTrack ? FontWeight.bold : FontWeight.w500,
            color: isCurrentTrack ? theme.colorScheme.primary : null,
          ),
        ),
        subtitle: Text(
          '${context.tr('home_item_badge_midi')} • ${item.formattedSize}',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        trailing: PopupMenuButton<String>(
          icon: const Icon(Icons.more_vert_rounded),
          style: IconButton.styleFrom(
            visualDensity: VisualDensity.compact,
            padding: const EdgeInsets.all(6),
          ),
          onSelected: (value) {
            if (value == 'add_next') {
              widget.fluidService.addToPlaylistNext(item.path);
              ScaffoldMessenger.of(context).hideCurrentSnackBar();
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    '${context.tr('home_toast_added_next')}: ${item.name}',
                  ),
                  duration: const Duration(seconds: 2),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            } else if (value == 'export') {
              ExportAudioDialog.show(
                context,
                widget.fluidService,
                midiPath: item.path,
              );
            }
          },
          itemBuilder: (context) => [
            PopupMenuItem<String>(
              value: 'add_next',
              child: Row(
                children: [
                  const Icon(Icons.playlist_add_rounded, size: 20),
                  const SizedBox(width: 12),
                  Text(context.tr('home_btn_add_next')),
                ],
              ),
            ),
            PopupMenuItem<String>(
              value: 'export',
              child: Row(
                children: [
                  const Icon(Icons.save_alt_rounded, size: 20),
                  const SizedBox(width: 12),
                  Text(context.tr('home_btn_export_audio')),
                ],
              ),
            ),
          ],
        ),
        onTap: () => _handleFileClick(context, item),
      );
    }

    // SoundFont (.sf2 / .sf3 / .dls)
    final isCurrentSf =
        (widget.soundFontService.activeSoundFontPath != null &&
            p.equals(widget.soundFontService.activeSoundFontPath!, item.path)) ||
        (widget.fluidService.loadedSfPath != null &&
            p.equals(widget.fluidService.loadedSfPath!, item.path));

    return ListTile(
      leading: CircleAvatar(
        backgroundColor: isCurrentSf
            ? theme.colorScheme.tertiary
            : theme.colorScheme.tertiaryContainer,
        child: Icon(
          Icons.piano_rounded,
          color: isCurrentSf
              ? theme.colorScheme.onTertiary
              : theme.colorScheme.onTertiaryContainer,
          size: 20,
        ),
      ),
      title: Text(
        item.name,
        style: theme.textTheme.bodyLarge?.copyWith(
          fontWeight: isCurrentSf ? FontWeight.bold : FontWeight.w500,
          color: isCurrentSf ? theme.colorScheme.tertiary : null,
        ),
      ),
      subtitle: Text(
        '${context.tr('home_item_badge_soundfont')} • ${item.formattedSize}',
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: IconButton(
        tooltip: isCurrentSf
            ? context.tr('sf_status_active')
            : context.tr('sf_btn_set_active'),
        icon: Icon(
          isCurrentSf
              ? Icons.check_box
              : Icons.check_box_outline_blank,
          color: isCurrentSf
              ? theme.colorScheme.tertiary
              : theme.colorScheme.onSurfaceVariant,
        ),
        onPressed: isCurrentSf ? null : () => _handleFileClick(context, item),
      ),
      onTap: () => _handleFileClick(context, item),
    );
  }
}
