import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../i18n/i18n_service.dart';
import '../services/app_messenger.dart';
import '../services/fluidsynth_service.dart';

bool _isDialogShowing = false;

Future<void> showFluidSynthLoadFailedDialog({
  required FluidSynthService fluidService,
  required I18nService i18nService,
}) async {
  if (_isDialogShowing) return;

  final context = appNavigatorKey.currentContext;
  if (context == null) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      showFluidSynthLoadFailedDialog(
        fluidService: fluidService,
        i18nService: i18nService,
      );
    });
    return;
  }

  _isDialogShowing = true;
  try {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        icon: const Icon(Icons.error_outline, color: Colors.red),
        title: Text(i18nService.t('lib_load_failed_dialog_title')),
        content: Text(i18nService.t('lib_load_failed_dialog_msg')),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.of(ctx).pop();
              _isDialogShowing = false;
              await fluidService.resetToDefaultLibrary();
            },
            child: Text(i18nService.t('lib_load_failed_btn_default')),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(ctx).pop();
              _isDialogShowing = false;
              final file = await FilePicker.pickFile(
                type: FileType.custom,
                allowedExtensions: ['dylib', 'dll', 'so'],
                dialogTitle: i18nService.t('settings_lib_sideload_btn'),
              );
              final path = file?.path;
              if (path != null) {
                await fluidService.sideloadLibrary(path);
              }
            },
            child: Text(i18nService.t('lib_load_failed_btn_manual')),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () {
              fluidService.stop();
              if (Platform.isAndroid || Platform.isIOS) {
                SystemNavigator.pop();
              } else {
                exit(0);
              }
            },
            child: Text(i18nService.t('lib_load_failed_btn_exit')),
          ),
        ],
      ),
    );
  } finally {
    _isDialogShowing = false;
  }
}
