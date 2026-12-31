import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:ffs/ffi/fluidsynth_loader.dart';
import 'package:ffs/i18n/i18n_service.dart';
import 'package:ffs/services/audio_export_service.dart';
import 'package:ffs/services/fluidsynth_service.dart';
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
