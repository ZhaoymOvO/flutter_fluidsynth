import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

final GlobalKey<ScaffoldMessengerState> appScaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();
final GlobalKey<NavigatorState> appNavigatorKey = GlobalKey<NavigatorState>();

final List<List<String>> _activeDebugPrintBuffers = [];
DebugPrintCallback? _originalDebugPrint;

void _pushDebugPrintBuffer(List<String> buffer) {
  if (_activeDebugPrintBuffers.isEmpty) {
    _originalDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null && message.isNotEmpty) {
        for (final buf in _activeDebugPrintBuffers) {
          buf.add(message);
        }
      }
      _originalDebugPrint?.call(message, wrapWidth: wrapWidth);
    };
  }
  _activeDebugPrintBuffers.add(buffer);
}

void _popDebugPrintBuffer(List<String> buffer) {
  _activeDebugPrintBuffers.remove(buffer);
  if (_activeDebugPrintBuffers.isEmpty && _originalDebugPrint != null) {
    debugPrint = _originalDebugPrint!;
    _originalDebugPrint = null;
  }
}

void _showSnackBar(SnackBar snackBar) {
  final messenger = appScaffoldMessengerKey.currentState;
  if (messenger != null) {
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(snackBar);
    return;
  }
  WidgetsBinding.instance.addPostFrameCallback((_) {
    final deferredMessenger = appScaffoldMessengerKey.currentState;
    if (deferredMessenger != null) {
      deferredMessenger.hideCurrentSnackBar();
      deferredMessenger.showSnackBar(snackBar);
    }
  });
}

void showErrorToast(String message) {
  _showSnackBar(
    SnackBar(
      content: SelectableText(
        message,
        style: const TextStyle(color: Colors.white),
      ),
      backgroundColor: Colors.red,
      duration: const Duration(seconds: 8),
      showCloseIcon: true,
      closeIconColor: Colors.white,
    ),
  );
}

void showInfoToast(String message, {Color? backgroundColor}) {
  _showSnackBar(
    SnackBar(
      content: Text(message),
      backgroundColor: backgroundColor,
    ),
  );
}

Future<String> _diagnosePrefStorage() async {
  if (Platform.isWindows || Platform.isLinux) {
    try {
      final dir = await getApplicationSupportDirectory();
      final prefFile = File(p.join(dir.path, 'shared_preferences.json'));
      final dirExists = await dir.exists();
      final fileExists = await prefFile.exists();
      String probeResult;
      try {
        if (fileExists) {
          final raf = await prefFile.open(mode: FileMode.append);
          await raf.close();
          probeResult = 'open(append)=ok';
        } else if (dirExists) {
          final probeFile = File(
            p.join(
              dir.path,
              '.write_probe_${DateTime.now().microsecondsSinceEpoch}.tmp',
            ),
          );
          await probeFile.writeAsString('');
          await probeFile.delete();
          probeResult = 'tempWrite=ok';
        } else {
          probeResult = 'support directory does not exist';
        }
      } catch (e) {
        probeResult = 'writeProbeFailed=$e';
      }
      return 'platform=${Platform.operatingSystem}, path=${prefFile.path}, '
          'dirExists=$dirExists, fileExists=$fileExists, $probeResult';
    } catch (e) {
      return 'platform=${Platform.operatingSystem}, failed to inspect support dir: $e';
    }
  }
  return 'platform=${Platform.operatingSystem}, SharedPreferences returned false '
      '(storage unavailable, disk full, or permission denied)';
}

Future<bool> runPrefWrite(
  Future<bool> Function(SharedPreferences prefs) action,
  String settingName,
) async {
  final capturedLogs = <String>[];
  _pushDebugPrintBuffer(capturedLogs);
  try {
    final prefs = await SharedPreferences.getInstance();
    final ok = await action(prefs);
    _popDebugPrintBuffer(capturedLogs);
    if (!ok) {
      final diag = await _diagnosePrefStorage();
      final logDetails = capturedLogs.isNotEmpty
          ? '\nPlugin log: ${capturedLogs.join(' | ')}'
          : '';
      showErrorToast(
        'Failed to save setting "$settingName" (SharedPreferences returned false).'
        '$logDetails\nDiagnostics: $diag',
      );
      return false;
    }
    return true;
  } catch (e) {
    _popDebugPrintBuffer(capturedLogs);
    final logDetails = capturedLogs.isNotEmpty
        ? '\nPlugin log: ${capturedLogs.join(' | ')}'
        : '';
    showErrorToast(
      'Failed to save setting "$settingName": ${e.runtimeType}: $e$logDetails',
    );
    return false;
  }
}
