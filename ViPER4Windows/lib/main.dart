import 'dart:ffi' hide Size;
import 'dart:io';
import 'dart:async';
import 'dart:ui';

import 'package:ffi/ffi.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/app.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/apo_registration_service.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/shared_memory_service.dart';
import 'package:viper4windows/services/win32_security.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';
import 'package:window_manager/window_manager.dart';

void _writeCrashLog(String error, StackTrace? stack) {
  try {
    final appData = Platform.environment['APPDATA'];
    if (appData != null) {
      final logFile = File('$appData\\ViPER4Windows\\flutter_crash.txt');
      logFile.parent.createSync(recursive: true);
      logFile.writeAsStringSync('${DateTime.now()}\n$error\n$stack\n\n', mode: FileMode.append);
    }
  } catch (e) {
    // Ignore
  }
}

typedef _CreateMutexW =
    IntPtr Function(
      Pointer lpAttributes,
      Int32 bInitialOwner,
      Pointer<Utf16> lpName,
    );
typedef _CreateMutexWDart =
    int Function(
      Pointer lpAttributes,
      int bInitialOwner,
      Pointer<Utf16> lpName,
    );
typedef _GetLastError = Uint32 Function();
typedef _GetLastErrorDart = int Function();
typedef _CloseHandle = Int32 Function(IntPtr hObject);
typedef _CloseHandleDart = int Function(int hObject);

const _errorAlreadyExists = 183;

bool _acquireSingleInstanceLock() {
  final kernel32 = DynamicLibrary.open('kernel32.dll');
  final createMutex = kernel32.lookupFunction<_CreateMutexW, _CreateMutexWDart>(
    'CreateMutexW',
  );
  final getLastError = kernel32
      .lookupFunction<_GetLastError, _GetLastErrorDart>('GetLastError');
  final closeHandle = kernel32
      .lookupFunction<_CloseHandle, _CloseHandleDart>('CloseHandle');
  final (sa, pSD) = buildSecurityAttributes(sddl: mutexSddl);
  final name = 'Global\\ViPER4Windows_SingleInstance'.toNativeUtf16();
  final handle = createMutex(
    sa != null ? sa.cast<Never>() : nullptr,
    1,
    name,
  );
  final error = getLastError();
  calloc.free(name);
  freeSecurityAttributes(sa, pSD);
  if (handle == 0) return true;
  if (error == _errorAlreadyExists) {
    closeHandle(handle);
    return false;
  }
  return true;
}

final _log = AppLogger('Main');

late final bool isAutoStart;

void main(List<String> args) {
  FlutterError.onError = (details) {
    _writeCrashLog(details.exceptionAsString(), details.stack);
    FlutterError.presentError(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    _writeCrashLog(error.toString(), stack);
    return true;
  };

  runZonedGuarded(() async {
    try {
      WidgetsFlutterBinding.ensureInitialized();
      isAutoStart = args.contains('--autostart');
      _log.info('App starting, args=$args, autostart=$isAutoStart');

      if (!_acquireSingleInstanceLock()) {
        _log.warning('Another instance running, exiting');
        exit(0);
      }

      await windowManager.ensureInitialized();
      const windowOptions = WindowOptions(
        size: Size(1100, 720),
        minimumSize: Size(800, 600),
        center: true,
        title: 'ViPER4Windows',
        backgroundColor: Colors.transparent,
      );
      if (!isAutoStart) {
        windowManager.waitUntilReadyToShow(windowOptions, () async {
          await windowManager.show();
          await windowManager.focus();
        });
      }

      final shm = SharedMemoryService();
      // Theme-aware settings: re-stamps 'themeId' into every full-map save so
      // ViperState.saveSettings() cannot drop the persisted theme choice.
      final settings = ThemeAwareSettingsService();
      await ThemeController.instance.init(settings);
      VisualizerPrefs.instance.bindSettingsService(settings);
      final viperState = ViperState(
        shm: shm,
        settings: settings,
        initialUiVisible: !isAutoStart,
      );

      await viperState.init();
      await viperState.loadSettings();
      _log.info('Settings loaded, launching UI');

      ApoRegistrationService().ensureProtectedAudioDGDisabled();

      runApp(
        ChangeNotifierProvider<ViperState>(
          create: (_) => viperState,
          child: const ViperApp(),
        ),
      );
    } catch (e, stack) {
      _log.error('Synchronous crash in main: $e\n$stack');
    }
  }, (error, stack) {
    _log.error('Asynchronous crash (runZonedGuarded): $error\n$stack');
  });
}
