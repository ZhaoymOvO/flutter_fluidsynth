import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ffs/ffi/fluidsynth_loader.dart';
import 'package:ffs/i18n/i18n_service.dart';
import 'package:ffs/services/audio_export_service.dart';
import 'package:ffs/services/fluidsynth_service.dart';
import 'package:ffs/services/midi_parser.dart';
import 'package:ffs/ui/export_audio_dialog.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('FluidSynthLoader exposes file renderer bindings on macOS/Linux/Win', () async {
    final res = await FluidSynthLoader.load();
    if (!res.isSuccess || res.bindings == null) {
      return;
    }
    expect(res.bindings!.supportsFileRenderer, isTrue);
  });

  test('I18n contains all audio export localization keys', () async {
    final i18n = I18nService();
    await i18n.initialize();

    const requiredKeys = [
      'home_btn_export_audio',
      'player_btn_export',
      'export_dialog_title',
      'export_format_label',
      'export_format_flac_desc',
      'export_format_ogg_desc',
      'export_btn_start',
      'export_progress_rendering',
      'export_progress_saving',
      'export_success',
      'export_failed',
      'export_no_soundfont',
      'export_not_supported',
    ];

    for (final lang in ['zh_TW', 'zh_CN', 'en', 'ja']) {
      await i18n.setLanguage(lang);
      for (final key in requiredKeys) {
        final translated = i18n.t(key);
        expect(
          translated,
          isNot(equals(key)),
          reason: 'Missing translation for $key in $lang',
        );
      }
    }
  });

  test('AudioExportFormat maps flac and ogg to expected FluidSynth file types', () {
    expect(AudioExportFormat.flac.extension, 'flac');
    expect(AudioExportFormat.flac.fluidFileType, 'flac');
    expect(AudioExportFormat.ogg.extension, 'ogg');
    expect(AudioExportFormat.ogg.fluidFileType, 'oga');
  });

  test('MidiFileInfo trims trailing End-of-Track silence after lastNoteTick', () {
    // Format 0, 1 track, division 480 (120 BPM = 960 ticks/sec)
    // Note On at tick 0, Note Off at tick 960 (1.0s), End of Track at tick 3840 (4.0s)
    // VLQ for 2880 (0x0B40): (0x16 << 7) | 0x40 => 0x96, 0x40
    final bytes = Uint8List.fromList([
      0x4D, 0x54, 0x68, 0x64, 0x00, 0x00, 0x00, 0x06,
      0x00, 0x00, 0x00, 0x01, 0x01, 0xE0,
      0x4D, 0x54, 0x72, 0x6B, 0x00, 0x00, 0x00, 0x10,
      0x00, 0x90, 0x3C, 0x64, // delta 0, Note On
      0x87, 0x40, 0x80, 0x3C, 0x00, // delta 960, Note Off
      0x96, 0x40, 0xFF, 0x2F, 0x00, // delta 2880, End of Track at 3840
    ]);

    final info = MidiFileInfo.parseBytes(bytes);
    expect(info.lastNoteTick, 960);
    // 1.0s + 0.8s tail = 1.8s = 1728 ticks (< 3840)
    final effective = info.effectiveEndTick(3840);
    expect(effective, 1728);
    expect(info.tickToSeconds(effective), closeTo(1.8, 0.01));
  });

  testWidgets('ExportAudioDialog renders cleanly on narrow mobile width (320px)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final i18n = I18nService();
    await tester.runAsync(() => i18n.initialize());
    final fluidService = FluidSynthService();

    await tester.pumpWidget(
      I18nScope(
        service: i18n,
        child: MaterialApp(
          home: Scaffold(
            body: ExportAudioDialog(
              fluidService: fluidService,
              midiPath: '${Directory.systemTemp.path}/demo_song.mid',
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('FLAC'), findsOneWidget);
    expect(find.text('OGG'), findsOneWidget);

    await tester.tap(find.text('OGG'));
    await tester.pumpAndSettle();

    expect(find.text(i18n.t('export_format_ogg_desc')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
