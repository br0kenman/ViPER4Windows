import 'dart:async';
import 'dart:io';
import 'dart:math' show max, min;

import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:fluent_ui/fluent_ui.dart';
import 'package:material_ui/material_ui.dart' show GlobalMaterialLocalizations;
import 'package:path/path.dart' as p;
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:provider/provider.dart';
import 'package:system_tray/system_tray.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/system_volume_service.dart';
import 'package:viper4windows/pages/devices_page.dart';
import 'package:viper4windows/pages/driver_page.dart';
import 'package:viper4windows/pages/dynamics_page.dart';
import 'package:viper4windows/pages/equalizer_page.dart';
import 'package:viper4windows/pages/liveprog_page.dart';
import 'package:viper4windows/pages/output_page.dart';
import 'package:viper4windows/pages/preset_page.dart';
import 'package:viper4windows/pages/spatial_page.dart';
import 'package:viper4windows/pages/tone_page.dart';
import 'package:viper4windows/screens/autoeq_screen.dart';
import 'package:viper4windows/screens/convolver_studio_screen.dart';
import 'package:viper4windows/screens/ddc_toolbox_screen.dart';
import 'package:viper4windows/screens/signal_chain_screen.dart';
import 'package:viper4windows/screens/signal_generator_screen.dart';
import 'package:viper4windows/services/apo_registration_service.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/studio_automation_service.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/services/win32_monitor_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/popout_dock_shell.dart';
import 'package:viper4windows/widgets/studio_header.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_sidebar.dart';
import 'package:viper4windows/widgets/master_meter_bridge.dart';
import 'package:viper4windows/widgets/visualizer_bar.dart';
import 'package:window_manager/window_manager.dart';

final _log = AppLogger('App');

class ViperApp extends StatelessWidget {
  const ViperApp({super.key});

  @override
  Widget build(BuildContext context) {
    // Rebuild the root whenever the curated theme changes so FluentThemeData
    // (accent) and every AppColors token are re-resolved.
    return ListenableBuilder(
      listenable: ThemeController.instance,
      builder: (context, _) {
        return FluentApp(
          title: 'ViPER4Windows',
          debugShowCheckedModeBanner: false,
          localizationsDelegates: const [
            S.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            FluentLocalizations.delegate,
          ],
          supportedLocales: S.supportedLocales,
          themeMode: ThemeMode.dark,
          darkTheme: FluentThemeData(
            brightness: Brightness.dark,
            accentColor: AppColors.accent.toAccentColor(),
            scaffoldBackgroundColor: AppColors.background,
            navigationPaneTheme: NavigationPaneThemeData(
              backgroundColor: AppColors.background,
              highlightColor: AppColors.accent.toAccentColor(),
            ),
            fontFamily: 'Inter',
          ),
          home: ViperThemeScope(
            controller: ThemeController.instance,
            child: const _Shell(),
          ),
        );
      },
    );
  }
}

class _Shell extends StatefulWidget {
  const _Shell();

  @override
  State<_Shell> createState() => _ShellState();
}

class _ShellState extends State<_Shell> with WindowListener {
  final SystemTray _systemTray = SystemTray();
  final SystemVolumeService _volumeService = SystemVolumeService();
  double _systemVolume = 0.5;
  double _preMuteVolume = 0.5;
  String _volumeDeviceId = '';
  late final ViperState _viper;
  bool _trayInitStarted = false;
  bool _trayReady = false;
  bool _trayBusy = false;
  bool _trayUpdatePending = false;
  bool? _lastTrayMasterEnabled;
  String? _lastTrayLocale;
  PopOutDockMode?
  _activeDockMode; // Always-on-Top Pop-Out Dock (Compact Meter or Studio Strip)
  bool _dockBusy = false;
  bool _dockDrawerOpen = false;
  bool _wasMaximizedBeforeDock = false;
  Rect? _preDockBounds;
  Rect? _preDrawerDockBounds;
  // Lifted StudioWorkstationView state so entering/exiting Pop-Out Dock preserves route & layout.
  StudioNavItem _selectedNav = StudioNavItem.equalizer;
  bool? _userSidebarOverride;
  bool? _userMeterBridgeOverride;

  @override
  void initState() {
    super.initState();
    windowManager.addListener(this);
    windowManager.setPreventClose(true);
    // Re-sync the volume slider when the default endpoint changes (the
    // SystemVolumeService resolves the endpoint per call, so reads always
    // target the current device).
    _viper = context.read<ViperState>();
    _volumeDeviceId = _viper.currentDeviceId;
    _viper.addListener(_onViperStateChanged);
    // Repaint the shell chrome (header/tabs) on theme switch.
    ThemeController.instance.addListener(_onThemeChanged);
    StudioMeterNativeService.instance.init();
    StudioMeterNativeService.instance.setUiClockVisible(true);
    StudioMeterNativeService.instance.addListener(_onMeterNativeChanged);
    _initVolume();
    _log.info('Shell initialized');
  }

  bool _lastTrayRecording = false;
  void _onMeterNativeChanged() {
    final rec = StudioMeterNativeService.instance.isRecording;
    if (_trayReady && rec != _lastTrayRecording) {
      _lastTrayRecording = rec;
      unawaited(_updateTrayMenu());
    }
  }

  void _initVolume() {
    final vol = _volumeService.getVolume();
    if (vol != null) {
      _systemVolume = vol;
      final pct = (vol * 100).round();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _viper.updateSystemVolumePct(pct);
      });
    } else {
      _log.warning('Failed to read system volume on init');
    }
  }

  void _onThemeChanged() {
    if (mounted) setState(() {});
  }

  void _onViperStateChanged() {
    final id = _viper.currentDeviceId;
    if (id != _volumeDeviceId) {
      _volumeDeviceId = id;
      _syncSystemVolume();
    }
    if (_trayReady && _lastTrayMasterEnabled != _viper.masterEnabled) {
      _lastTrayMasterEnabled = _viper.masterEnabled;
      unawaited(_updateTrayMenu());
    }
  }

  void _syncSystemVolume() {
    final vol = _volumeService.getVolume();
    if (vol == null) {
      _log.warning('Failed to read system volume');
      return;
    }
    _viper.updateSystemVolumePct((vol * 100).round());
    if (mounted && (vol - _systemVolume).abs() > 0.001) {
      setState(() => _systemVolume = vol);
    }
  }

  @override
  void onWindowFocus() {
    _viper.setUiVisible(true);
    StudioMeterNativeService.instance.setUiClockVisible(true);
    // Volume may have been changed externally while unfocused.
    _syncSystemVolume();
  }

  @override
  void onWindowBlur() {
    // Release momentary HOLD DRY if window focus is lost mid-press.
    if (_viper.tempBypass) {
      _viper.setTempBypass(false);
    }
  }

  @override
  void onWindowMinimize() {
    _viper.setUiVisible(false);
    StudioMeterNativeService.instance.setUiClockVisible(false);
  }

  @override
  void onWindowRestore() {
    _viper.setUiVisible(true);
    StudioMeterNativeService.instance.setUiClockVisible(true);
    _syncSystemVolume();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final localeTag = Localizations.maybeLocaleOf(context)?.toLanguageTag();
    if (!_trayInitStarted) {
      _trayInitStarted = true;
      _lastTrayLocale = localeTag;
      _initTray();
    } else if (_trayReady && localeTag != _lastTrayLocale) {
      _lastTrayLocale = localeTag;
      _updateTrayMenu();
    }
  }

  @override
  void dispose() {
    StudioMeterNativeService.instance.removeListener(_onMeterNativeChanged);
    StudioMeterNativeService.instance.setUiClockVisible(false);
    ThemeController.instance.removeListener(_onThemeChanged);
    _viper.removeListener(_onViperStateChanged);
    windowManager.removeListener(this);
    if (_trayReady) {
      _systemTray.destroy();
    }
    super.dispose();
  }

  Rect? _lastBounds;

  @override
  void onWindowClose() async {
    // Grab the state before the async gap: context is unsafe after await,
    // and the final save must still run even if this State unmounts.
    final viper = context.read<ViperState>();
    final isPreventClose = await windowManager.isPreventClose();
    if (!isPreventClose) return;
    if (!_trayReady) {
      _log.warning('Tray unavailable; closing window cleanly');
      await StudioMeterNativeService.instance.stopRecordingIfActive();
      FileLogger.shared.flush();
      viper.saveSettingsSync();
      await windowManager.setPreventClose(false);
      await windowManager.destroy();
      return;
    }
    _log.info('Window close -> minimize to tray');
    if (_activeDockMode == null) {
      final b = await windowManager.getBounds();
      if (_isValidStudioBounds(b)) {
        _lastBounds = b;
      }
    }
    if (_viper.tempBypass) {
      _viper.setTempBypass(false);
    }
    viper.saveSettingsSync();
    viper.setUiVisible(false);
    StudioMeterNativeService.instance.setUiClockVisible(false);
    await windowManager.hide();
  }

  static bool _isValidStudioBounds(Rect b) =>
      b.left.isFinite &&
      b.top.isFinite &&
      b.width.isFinite &&
      b.height.isFinite &&
      b.width >= 600 &&
      b.height >= 400 &&
      b.left > -30000 &&
      b.top > -30000;

  Future<void> _hideDockToTray() async {
    if (_viper.tempBypass) {
      _viper.setTempBypass(false);
    }
    _viper.saveSettingsSync();
    _viper.setUiVisible(false);
    StudioMeterNativeService.instance.setUiClockVisible(false);
    if (_trayReady) {
      await windowManager.hide();
      unawaited(_updateTrayMenu());
    } else {
      await windowManager.minimize();
    }
  }

  Future<void> _restoreWindow() async {
    _viper.setUiVisible(true);
    StudioMeterNativeService.instance.setUiClockVisible(true);
    if (_activeDockMode != null) {
      await _exitDock();
      return;
    }
    if (await windowManager.isMinimized()) {
      await windowManager.restore();
    }
    if (_lastBounds != null && _isValidStudioBounds(_lastBounds!)) {
      await windowManager.setBounds(_lastBounds);
    } else {
      await windowManager.setSize(const Size(1100, 720));
      await windowManager.center();
    }
    await windowManager.setMinimumSize(const Size(800, 600));
    await windowManager.show();
    await windowManager.focus();
  }

  /// Enter Always-on-Top Frameless Pop-Out Dock Mode (or switch between
  /// Compact Meter Dock and Studio Strip Dock without overwriting `_preDockBounds`).
  Future<void> _enterDock(PopOutDockMode mode) async {
    if (_dockBusy) return;
    if (_activeDockMode == mode) {
      if (!await windowManager.isVisible()) {
        _viper.setUiVisible(true);
        await windowManager.show();
        await windowManager.focus();
      }
      return;
    }
    _dockBusy = true;
    final prevMode = _activeDockMode;
    final prevDrawerOpen = _dockDrawerOpen;
    final prevPreDrawerBounds = _preDrawerDockBounds;
    final enteringFromStudio = prevMode == null;
    try {
      final wasVisible = await windowManager.isVisible();
      final wasMinimized = await windowManager.isMinimized();
      final wasMaximized = await windowManager.isMaximized();
      var b = await windowManager.getBounds();
      final offScreen = b.left <= -30000 || b.top <= -30000 || !wasVisible;

      if (enteringFromStudio) {
        _wasMaximizedBeforeDock = wasMaximized;
        if (wasMinimized) {
          _preDockBounds =
              (_lastBounds != null && _isValidStudioBounds(_lastBounds!))
              ? _lastBounds
              : null;
          await windowManager.restore();
        } else if (_isValidStudioBounds(b)) {
          _preDockBounds = b;
        } else {
          _preDockBounds =
              (_lastBounds != null && _isValidStudioBounds(_lastBounds!))
              ? _lastBounds
              : null;
        }
        if (wasMaximized) {
          await windowManager.unmaximize();
          b = await windowManager.getBounds();
        }
      } else {
        if (wasMinimized) {
          await windowManager.restore();
        }
        if (wasMaximized) {
          await windowManager.unmaximize();
        }
        b = await windowManager.getBounds();
      }

      // Switch Flutter subtree to the compact dock BEFORE shrinking the Win32
      // HWND to 148px height so StudioWorkstationView never receives a transient
      // RenderFlex overflow frame.
      if (mounted) {
        setState(() {
          _dockDrawerOpen = false;
          _preDrawerDockBounds = null;
          _activeDockMode = mode;
        });
        await WidgetsBinding.instance.endOfFrame;
      }

      if (enteringFromStudio) {
        await windowManager.setTitleBarStyle(TitleBarStyle.hidden);
        await windowManager.setAlwaysOnTop(true);
      }
      await windowManager.setMinimumSize(mode.minSize);

      if (offScreen) {
        await windowManager.setSize(mode.defaultSize);
        await windowManager.center();
      } else {
        final dpr = mounted ? View.of(context).devicePixelRatio : 1.0;
        final curBounds = enteringFromStudio
            ? b
            : (prevDrawerOpen && prevPreDrawerBounds != null
                ? Rect.fromLTWH(
                    b.left,
                    prevPreDrawerBounds.top,
                    mode.defaultSize.width,
                    mode.defaultSize.height,
                  )
                : await windowManager.getBounds());
        final workArea = Win32MonitorService.workAreaForWindow(
          curBounds,
          fallbackDpr: dpr,
        );
        if (workArea != null) {
          final targetW = min(mode.defaultSize.width, max(320.0, workArea.width));
          final targetH = min(mode.defaultSize.height, max(118.0, workArea.height));
          final clampedLeft = curBounds.left
              .clamp(workArea.left, max(workArea.left, workArea.right - targetW))
              .toDouble();
          final clampedTop = curBounds.top
              .clamp(workArea.top, max(workArea.top, workArea.bottom - targetH))
              .toDouble();
          await windowManager.setBounds(
            Rect.fromLTWH(clampedLeft, clampedTop, targetW, targetH),
          );
        } else {
          await windowManager.setSize(mode.defaultSize);
        }
      }

      _viper.setUiVisible(true);
      StudioMeterNativeService.instance.setUiClockVisible(true);
      await windowManager.show();
      unawaited(_updateTrayMenu());
    } catch (e) {
      _log.warning('Failed to enter ${mode.label} mode: $e');
      if (mounted) {
        setState(() {
          _activeDockMode = prevMode;
          _dockDrawerOpen = prevDrawerOpen;
          _preDrawerDockBounds = prevPreDrawerBounds;
        });
      }
      if (enteringFromStudio) {
        _wasMaximizedBeforeDock = false;
        try {
          await windowManager.setAlwaysOnTop(false);
          await windowManager.setTitleBarStyle(TitleBarStyle.normal);
          await windowManager.setMinimumSize(const Size(800, 600));
        } catch (_) {}
      }
    } finally {
      _dockBusy = false;
    }
  }

  /// Restore full studio window from either Pop-Out Dock Mode.
  Future<void> _exitDock() async {
    if (_dockBusy || _activeDockMode == null) return;
    _dockBusy = true;
    final prevMode = _activeDockMode;
    try {
      if (_dockDrawerOpen && mounted) {
        setState(() {
          _dockDrawerOpen = false;
          _preDrawerDockBounds = null;
        });
        await WidgetsBinding.instance.endOfFrame;
      } else {
        _dockDrawerOpen = false;
        _preDrawerDockBounds = null;
      }
      if (_viper.tempBypass) {
        _viper.setTempBypass(false);
      }
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      }
      await windowManager.setAlwaysOnTop(false);
      await windowManager.setTitleBarStyle(TitleBarStyle.normal);
      await windowManager.setMinimumSize(const Size(800, 600));
      if (_preDockBounds != null && _isValidStudioBounds(_preDockBounds!)) {
        await windowManager.setBounds(_preDockBounds);
      } else {
        await windowManager.setSize(const Size(1100, 720));
        await windowManager.center();
      }
      if (_wasMaximizedBeforeDock) {
        _wasMaximizedBeforeDock = false;
        await windowManager.maximize();
      }
      await windowManager.show();
      _viper.setUiVisible(true);
      StudioMeterNativeService.instance.setUiClockVisible(true);
      await windowManager.focus();
      if (mounted) {
        setState(() => _activeDockMode = null);
      }
      unawaited(_updateTrayMenu());
    } catch (e) {
      _log.warning('Failed to exit Pop-Out Dock mode: $e');
      if (mounted && _activeDockMode == null && prevMode != null) {
        setState(() => _activeDockMode = prevMode);
      }
    } finally {
      _dockBusy = false;
    }
  }

  Future<void> _toggleDock(PopOutDockMode mode) async {
    if (_activeDockMode == mode) {
      if (!await windowManager.isVisible()) {
        _viper.setUiVisible(true);
        await windowManager.show();
        await windowManager.focus();
        return;
      }
      await _exitDock();
    } else {
      await _enterDock(mode);
    }
  }

  /// Auto-expands/restores the Pop-Out Dock Win32 HWND when opening or closing
  /// the unified Settings Drawer (shifting upward if anchored near the taskbar).
  Future<void> _setDockSettingsDrawerOpen(bool open) async {
    if (_dockBusy || _activeDockMode == null || _dockDrawerOpen == open) return;
    _dockBusy = true;
    final prevOpen = _dockDrawerOpen;
    final prevPreBounds = _preDrawerDockBounds;
    try {
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      }
      final dpr = mounted ? View.of(context).devicePixelRatio : 1.0;
      if (open) {
        final cur = await windowManager.getBounds();
        if (cur.left <= -30000 || cur.top <= -30000) return;
        final workArea = Win32MonitorService.workAreaForWindow(
              cur,
              fallbackDpr: dpr,
            ) ??
            const Rect.fromLTWH(0, 0, 1920, 1040);
        final bool modular =
            _activeDockMode == PopOutDockMode.compactMeters &&
            VisualizerPrefs.instance.vizCompactDockTab == 9;
        final target = Win32MonitorService.computeDrawerExpandedBounds(
          currentBounds: cur,
          workArea: workArea,
          drawerExtraHeight: modular ? 290.0 : 210.0,
        );
        await windowManager.setBounds(target);
        _preDrawerDockBounds = cur;
        await WidgetsBinding.instance.endOfFrame;
        if (mounted) {
          setState(() => _dockDrawerOpen = true);
        }
      } else {
        final curExpanded = await windowManager.getBounds();
        if (mounted) {
          setState(() => _dockDrawerOpen = false);
          await WidgetsBinding.instance.endOfFrame;
        }
        final restore = _preDrawerDockBounds;
        _preDrawerDockBounds = null;
        if (restore != null) {
          // Preserve any user drag position made while Settings Drawer was open,
          // restoring compact width/height anchored cleanly inside the work area.
          final workArea = Win32MonitorService.workAreaForWindow(
                curExpanded,
                fallbackDpr: dpr,
              ) ??
              const Rect.fromLTWH(0, 0, 1920, 1040);
          final bool anchoredBottom =
              (curExpanded.bottom - workArea.bottom).abs() < 32.0;
          final double targetW =
              min(restore.width, max(320.0, workArea.width));
          final double targetH =
              min(restore.height, max(118.0, workArea.height));
          final double left = curExpanded.left
              .clamp(workArea.left, max(workArea.left, workArea.right - targetW))
              .toDouble();
          final double rawTop = anchoredBottom
              ? (curExpanded.bottom - targetH)
              : curExpanded.top;
          final double top = rawTop
              .clamp(workArea.top, max(workArea.top, workArea.bottom - targetH))
              .toDouble();
          await windowManager.setBounds(
            Rect.fromLTWH(left, top, targetW, targetH),
          );
        }
      }
    } catch (e) {
      _log.warning('Failed to toggle dock settings drawer: $e');
      _preDrawerDockBounds = prevPreBounds;
      if (mounted && _dockDrawerOpen != prevOpen) {
        setState(() => _dockDrawerOpen = prevOpen);
      }
    } finally {
      _dockBusy = false;
    }
  }

  /// Anchors the active Pop-Out Dock to the Top or Bottom edge of its current
  /// monitor work area (`rcWork`), or moves it cleanly onto another display
  /// using physical virtual-desktop coordinates (safe on mixed-DPI displays).
  Future<void> _repositionDock({
    bool? toBottom,
    DisplayMonitorInfo? targetMonitor,
  }) async {
    if (_dockBusy || _activeDockMode == null) return;
    _dockBusy = true;
    try {
      if (await windowManager.isMinimized()) {
        await windowManager.restore();
      }
      if (await windowManager.isMaximized()) {
        await windowManager.unmaximize();
      }
      final dpr = mounted ? View.of(context).devicePixelRatio : 1.0;
      final cur = await windowManager.getBounds();
      if (cur.left <= -30000 || cur.top <= -30000) return;

      final Rect targetWorkPhys = targetMonitor?.workAreaPhysical ??
          Win32MonitorService.workAreaPhysicalForWindow(
            cur,
            windowDpr: dpr,
          ) ??
          const Rect.fromLTWH(0, 0, 1920, 1040);
      final double targetDpr = targetMonitor?.dpiScale ?? dpr;
      final double curCenterYPhys = cur.center.dy * dpr;
      final bool anchorBottom = toBottom ??
          ((curCenterYPhys - targetWorkPhys.top) > targetWorkPhys.height * 0.5);

      final nextBounds =
          Win32MonitorService.computeCrossMonitorEdgeBoundsLogical(
        targetWorkAreaPhysical: targetWorkPhys,
        targetMonitorDpr: targetDpr,
        desiredLogicalSize: cur.size,
        currentWindowDpr: dpr,
        bottomEdge: anchorBottom,
        currentPhysicalLeft: targetMonitor == null ? (cur.left * dpr) : null,
      );
      await windowManager.setBounds(nextBounds);
      if (_preDrawerDockBounds != null) {
        _preDrawerDockBounds =
            Win32MonitorService.computeCrossMonitorEdgeBoundsLogical(
          targetWorkAreaPhysical: targetWorkPhys,
          targetMonitorDpr: targetDpr,
          desiredLogicalSize: _preDrawerDockBounds!.size,
          currentWindowDpr: dpr,
          bottomEdge: anchorBottom,
          currentPhysicalLeft: nextBounds.left * dpr,
        );
      }
    } catch (e) {
      _log.warning('Failed to reposition dock: $e');
    } finally {
      _dockBusy = false;
    }
  }

  Future<void> _initTray() async {
    try {
      final iconPath = p.join(
        p.dirname(Platform.resolvedExecutable),
        'data',
        'flutter_assets',
        'assets',
        'app_icon.ico',
      );
      if (!File(iconPath).existsSync()) {
        _log.warning('Tray icon missing at $iconPath; disabling system tray');
        return;
      }
      final ok = await _systemTray.initSystemTray(
        iconPath: iconPath,
        toolTip: 'ViPER4Windows',
      );
      if (!ok) {
        _log.warning('initSystemTray returned false');
        return;
      }

      _systemTray.registerSystemTrayEventHandler((eventName) async {
        if (eventName == kSystemTrayEventClick ||
            eventName == kSystemTrayEventDoubleClick) {
          await _restoreWindow();
        } else if (eventName == kSystemTrayEventRightClick) {
          await _systemTray.popUpContextMenu();
        }
      });

      _trayReady = true;
      await _updateTrayMenu();
    } catch (e, stack) {
      _log.warning('Failed to initialize system tray: $e\n$stack');
    }
  }

  Future<void> _updateTrayMenu() async {
    if (!_trayReady || !mounted) return;
    if (_trayBusy) {
      _trayUpdatePending = true;
      return;
    }
    final l = S.of(context);
    if (l == null) return;
    _trayBusy = true;
    try {
      // Capture now (sync, context valid): the quit closure below runs
      // asynchronously from a tray event, where context may be stale.
      final viper = context.read<ViperState>();
      _lastTrayMasterEnabled = viper.masterEnabled;
      final menu = Menu();
      await menu.buildFrom([
        MenuItemLabel(
          label: l.trayShow,
          onClicked: (_) async {
            await _restoreWindow();
          },
        ),
        MenuItemLabel(
          label: _activeDockMode == PopOutDockMode.compactMeters
              ? 'Exit Compact Meter Dock'
              : (_activeDockMode == PopOutDockMode.studioStrip
                    ? 'Switch to Compact Meter Dock'
                    : 'Pop-Out Compact Meter Dock'),
          onClicked: (_) async {
            await _toggleDock(PopOutDockMode.compactMeters);
          },
        ),
        MenuItemLabel(
          label: _activeDockMode == PopOutDockMode.studioStrip
              ? 'Exit Studio Strip Dock'
              : (_activeDockMode == PopOutDockMode.compactMeters
                    ? 'Switch to Studio Strip Dock'
                    : 'Pop-Out Studio Strip Dock'),
          onClicked: (_) async {
            await _toggleDock(PopOutDockMode.studioStrip);
          },
        ),
        MenuItemLabel(
          label:
              'Master DSP: ${viper.masterEnabled ? "ON (Click to Bypass)" : "OFF (Click to Enable)"}',
          onClicked: (_) async {
            viper.masterEnabled = !viper.masterEnabled;
            await _updateTrayMenu();
          },
        ),
        if (StudioMeterNativeService.instance.isRecording)
          MenuItemLabel(
            label:
                'Stop Audio Recording (${StudioMeterNativeService.instance.formattedRecordingClock})',
            onClicked: (_) async {
              await StudioMeterNativeService.instance.stopRecordingIfActive();
              await _updateTrayMenu();
            },
          ),
        MenuSeparator(),
        MenuItemLabel(
          label: l.trayQuit,
          onClicked: (_) async {
            _log.info('Quit requested');
            await StudioMeterNativeService.instance.stopRecordingIfActive();
            await StudioAutomationService.instance.setHotkeysEnabled(false);
            viper.saveSettingsSync();
            FileLogger.shared.flush();
            try {
              await _systemTray.destroy();
            } catch (_) {}
            _trayReady = false;
            await windowManager.setPreventClose(false);
            await windowManager.destroy();
          },
        ),
      ]);
      await _systemTray.setContextMenu(menu);
    } catch (e) {
      _log.warning('Failed to update tray menu: $e');
    } finally {
      _trayBusy = false;
      if (_trayUpdatePending && mounted) {
        _trayUpdatePending = false;
        unawaited(_updateTrayMenu());
      }
    }
  }

  void _handleSystemVolumeChanged(double v) {
    final clamped = v.clamp(0.0, 1.0);
    setState(() => _systemVolume = clamped);
    _viper.updateSystemVolumePct((clamped * 100).round());
    if (!_volumeService.setVolume(clamped)) {
      _log.warning(
        'Failed to set system volume to ${(clamped * 100).round()}%',
      );
    }
  }

  void _handleToggleMute() {
    final isMuted = _systemVolume <= 0.001;
    final next = isMuted ? (_preMuteVolume > 0.05 ? _preMuteVolume : 0.5) : 0.0;
    if (!isMuted && _systemVolume > 0.05) {
      _preMuteVolume = _systemVolume;
    }
    setState(() => _systemVolume = next);
    _viper.updateSystemVolumePct((next * 100).round());
    _volumeService.setVolume(next);
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    if (_activeDockMode == PopOutDockMode.compactMeters) {
      return CompactMeterDockShell(
        onExpandStudio: _exitDock,
        onSwitchToStrip: () => _enterDock(PopOutDockMode.studioStrip),
        onMinimizeToTray: _hideDockToTray,
        settingsDrawerOpen: _dockDrawerOpen,
        onToggleSettingsDrawer: _setDockSettingsDrawerOpen,
        onRepositionTop: () => _repositionDock(toBottom: false),
        onRepositionBottom: () => _repositionDock(toBottom: true),
        onMoveToDisplay: (mon) => _repositionDock(targetMonitor: mon),
      );
    }
    if (_activeDockMode == PopOutDockMode.studioStrip) {
      return StudioStripDockShell(
        onExpandStudio: _exitDock,
        onSwitchToCompact: () => _enterDock(PopOutDockMode.compactMeters),
        onMinimizeToTray: _hideDockToTray,
        settingsDrawerOpen: _dockDrawerOpen,
        onToggleSettingsDrawer: _setDockSettingsDrawerOpen,
        onRepositionTop: () => _repositionDock(toBottom: false),
        onRepositionBottom: () => _repositionDock(toBottom: true),
        onMoveToDisplay: (mon) => _repositionDock(targetMonitor: mon),
      );
    }

    return StudioWorkstationView(
      systemVolume: _systemVolume,
      onSystemVolumeChanged: _handleSystemVolumeChanged,
      onToggleMute: _handleToggleMute,
      onPopOutDock: () => _enterDock(PopOutDockMode.compactMeters),
      onPopOutStripDock: () => _enterDock(PopOutDockMode.studioStrip),
      initialNav: _selectedNav,
      onSelectNav: (nav) => setState(() => _selectedNav = nav),
      userSidebarOverride: _userSidebarOverride,
      onSidebarOverrideChanged: (v) => setState(() => _userSidebarOverride = v),
      userMeterBridgeOverride: _userMeterBridgeOverride,
      onMeterBridgeOverrideChanged: (v) =>
          setState(() => _userMeterBridgeOverride = v),
    );
  }
}

/// Core 3-column Precision Mastering Workstation shell (Left Sidebar + Hero Center
/// Workspace + Bottom Collapsible Analyzer Dock + Right Master Meter Bridge).
///
/// Decoupled from Win32 `windowManager`/`SystemTray` so desktop runtime and
/// deterministic widget tests execute the exact same layout and state tree.
final _apoSemVerPattern = RegExp(r'^\s*(\d+)\.(\d+)(?:\.(\d+))?');

/// Returns true when the connected APO driver reports a version older than
/// [minMajor].[minMinor].[minPatch] (or an unparseable non-empty string).
/// Returns false when [apoVersion] is blank (driver not yet connected).
bool isApoDriverOutdated(
  String apoVersion, {
  int minMajor = 2,
  int minMinor = 1,
  int minPatch = 0,
}) {
  final trimmed = apoVersion.trim();
  if (trimmed.isEmpty) return false;
  final match = _apoSemVerPattern.firstMatch(trimmed);
  if (match == null) return true;
  final major = int.tryParse(match.group(1)!) ?? 0;
  final minor = int.tryParse(match.group(2)!) ?? 0;
  final patch = int.tryParse(match.group(3) ?? '0') ?? 0;
  if (major != minMajor) return major < minMajor;
  if (minor != minMinor) return minor < minMinor;
  return patch < minPatch;
}

class StudioWorkstationView extends StatefulWidget {
  final double systemVolume;
  final ValueChanged<double> onSystemVolumeChanged;
  final VoidCallback onToggleMute;
  final VoidCallback onPopOutDock;
  final VoidCallback? onPopOutStripDock;
  final StudioNavItem initialNav;
  final ValueChanged<StudioNavItem>? onSelectNav;
  final bool? userSidebarOverride;
  final ValueChanged<bool?>? onSidebarOverrideChanged;
  final bool? userMeterBridgeOverride;
  final ValueChanged<bool?>? onMeterBridgeOverrideChanged;

  const StudioWorkstationView({
    super.key,
    required this.systemVolume,
    required this.onSystemVolumeChanged,
    required this.onToggleMute,
    required this.onPopOutDock,
    this.onPopOutStripDock,
    this.initialNav = StudioNavItem.equalizer,
    this.onSelectNav,
    this.userSidebarOverride,
    this.onSidebarOverrideChanged,
    this.userMeterBridgeOverride,
    this.onMeterBridgeOverrideChanged,
  });

  @override
  State<StudioWorkstationView> createState() => _StudioWorkstationViewState();
}

class _StudioWorkstationViewState extends State<StudioWorkstationView> {
  late StudioNavItem _selectedNav;
  bool? _userSidebarOverride;
  bool? _userMeterBridgeOverride;
  bool _restartingAudio = false;
  final Map<StudioNavItem, Widget> _pageCache = {};
  ViperState? _missingAssetState;
  ({int id, String title, String detail})? _activeMissingNotice;
  Timer? _missingNoticeTimer;

  @override
  void initState() {
    super.initState();
    _selectedNav = widget.initialNav;
    _userSidebarOverride = widget.userSidebarOverride;
    _userMeterBridgeOverride = widget.userMeterBridgeOverride;
    _pageCache[_selectedNav] = _createPage(_selectedNav);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final state = Provider.of<ViperState>(context, listen: false);
    if (!identical(_missingAssetState, state)) {
      _missingAssetState?.missingAssetNotifier.removeListener(
        _onMissingAssetChanged,
      );
      _missingAssetState = state;
      state.missingAssetNotifier.addListener(_onMissingAssetChanged);
      final existing = state.missingAssetNotifier.value;
      if (existing != null && existing.id != state.lastShownMissingAssetId) {
        state.lastShownMissingAssetId = existing.id;
        _activeMissingNotice = existing;
        _armMissingNoticeTimer();
      }
    }
  }

  @override
  void dispose() {
    _missingNoticeTimer?.cancel();
    _missingAssetState?.missingAssetNotifier.removeListener(
      _onMissingAssetChanged,
    );
    super.dispose();
  }

  void _armMissingNoticeTimer() {
    _missingNoticeTimer?.cancel();
    _missingNoticeTimer = Timer(const Duration(seconds: 6), () {
      if (!mounted) return;
      setState(() => _activeMissingNotice = null);
    });
  }

  void _dismissMissingNotice() {
    _missingNoticeTimer?.cancel();
    _missingAssetState?.clearMissingAssetNotice();
    if (mounted && _activeMissingNotice != null) {
      setState(() => _activeMissingNotice = null);
    }
  }

  void _onMissingAssetChanged() {
    if (!mounted) return;
    final state = _missingAssetState;
    final notice = state?.missingAssetNotifier.value;
    if (state == null) return;
    if (notice == null) {
      _missingNoticeTimer?.cancel();
      if (_activeMissingNotice != null) {
        setState(() => _activeMissingNotice = null);
      }
      return;
    }
    if (notice.id == state.lastShownMissingAssetId) return;
    state.lastShownMissingAssetId = notice.id;
    setState(() => _activeMissingNotice = notice);
    _armMissingNoticeTimer();
  }

  void _selectNav(StudioNavItem item) {
    if (_selectedNav == item) return;
    setState(() {
      _selectedNav = item;
      _pageCache.putIfAbsent(item, () => _createPage(item));
    });
    widget.onSelectNav?.call(item);
  }

  Widget _createPage(StudioNavItem item) {
    return switch (item) {
      StudioNavItem.equalizer => const EqualizerPage(),
      StudioNavItem.dynamics => DynamicsPage(
        onOpenDdcToolbox: () => _selectNav(StudioNavItem.ddcToolbox),
        onOpenConvolverStudio: () => _selectNav(StudioNavItem.convolverStudio),
      ),
      StudioNavItem.tone => const TonePage(),
      StudioNavItem.spatial => const SpatialPage(),
      StudioNavItem.liveprog => const LiveprogPage(),
      StudioNavItem.output => const OutputPage(),
      StudioNavItem.presets => const PresetPage(),
      StudioNavItem.autoEq => const AutoEqScreen(),
      StudioNavItem.ddcToolbox => const DdcToolboxScreen(),
      StudioNavItem.convolverStudio => const ConvolverStudioScreen(),
      StudioNavItem.signalChain => const SignalChainScreen(),
      StudioNavItem.signalGen => const SignalGeneratorScreen(),
      StudioNavItem.devices => const DevicesPage(),
      StudioNavItem.driver => const DriverPage(),
    };
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final apoVersion = context.select<ViperState, String>((s) => s.apoVersion);

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final isToolView = _selectedNav.isStudioTool;
        final sidebarCollapsed = _userSidebarOverride ?? (width < 1120);
        final showMeterBridge =
            !isToolView && (_userMeterBridgeOverride ?? (width >= 1040));
        final showVisualizerDock = !isToolView;

        return Container(
          color: AppColors.background,
          child: Column(
            children: [
              // 1) 46px Precision Workstation Top Command Bar
              StudioHeader(
                sidebarCollapsed: sidebarCollapsed,
                onToggleSidebar: () {
                  final next = !sidebarCollapsed;
                  setState(() => _userSidebarOverride = next);
                  widget.onSidebarOverrideChanged?.call(next);
                },
                meterBridgeVisible: showMeterBridge,
                onToggleMeterBridge: () {
                  final next = !showMeterBridge;
                  setState(() => _userMeterBridgeOverride = next);
                  widget.onMeterBridgeOverrideChanged?.call(next);
                },
                onOpenPresets: () => _selectNav(StudioNavItem.presets),
                onOpenDriver: () => _selectNav(StudioNavItem.driver),
              ),

              // 2) Driver Version Mismatch Guard Banner (requires >= 2.1.0 64-bit DSP APO)
              if (isApoDriverOutdated(apoVersion))
                _buildDriverMismatchBanner(apoVersion),

              // 3) 3-Column Mastering Workstation Body
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Left: Persistent Studio Rack Navigation Rail
                    StudioSidebar(
                      selected: _selectedNav,
                      collapsed: sidebarCollapsed,
                      onSelect: _selectNav,
                      onPopOutDock: widget.onPopOutDock,
                      onPopOutStripDock: widget.onPopOutStripDock,
                      onOpenAllThemes: () => _selectNav(StudioNavItem.output),
                    ),

                    // Center: Active Workspace (or Full-Canvas Studio Tool) + Bottom Collapsible Analyzer
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (isToolView) _buildToolHeaderBar(_selectedNav),
                          Expanded(
                            child: Container(
                              color: AppColors.background,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  for (final entry in _pageCache.entries)
                                    Offstage(
                                      offstage: entry.key != _selectedNav,
                                      child: TickerMode(
                                        enabled: entry.key == _selectedNav,
                                        child: KeyedSubtree(
                                          key: ValueKey(entry.key),
                                          child: entry.value,
                                        ),
                                      ),
                                    ),
                                  if (_activeMissingNotice != null)
                                    Positioned(
                                      right: 14,
                                      bottom: 14,
                                      child: ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          maxWidth: 440,
                                        ),
                                        child: InfoBar(
                                          key: const ValueKey(
                                            'missing_asset_infobar',
                                          ),
                                          title: Text(
                                            _activeMissingNotice!.title,
                                          ),
                                          content: Text(
                                            _activeMissingNotice!.detail,
                                          ),
                                          severity: InfoBarSeverity.warning,
                                          onClose: _dismissMissingNotice,
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          if (showVisualizerDock) const VisualizerBar(),
                        ],
                      ),
                    ),

                    // Right: Persistent 120px Master Output & Control Room Meter Bridge
                    if (showMeterBridge)
                      MasterMeterBridge(
                        systemVolume: widget.systemVolume,
                        onSystemVolumeChanged: widget.onSystemVolumeChanged,
                        onToggleMute: widget.onToggleMute,
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildToolHeaderBar(StudioNavItem item) {
    return Container(
      height: 36,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: AppColors.panelBackground,
        border: Border(bottom: BorderSide(color: AppColors.hairline)),
      ),
      child: Row(
        children: [
          Icon(item.icon, size: 13, color: AppColors.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              item.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                color: AppColors.enabledText,
              ),
            ),
          ),
          StudioPressable(
            key: const ValueKey('tool_back_to_eq'),
            semanticLabel: 'Return to Equalizer',
            borderRadius: const BorderRadius.all(Radius.circular(2.5)),
            onPressed: () => _selectNav(StudioNavItem.equalizer),
            builder: (context, hovered, pressed, focused) {
              return Container(
                height: 24,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: hovered
                      ? AppColors.surfaceHover
                      : AppColors.recessedSurface,
                  borderRadius: BorderRadius.circular(2.5),
                  border: Border.all(
                    color: focused
                        ? AppColors.accent
                        : (hovered
                              ? AppColors.hairlineHover
                              : AppColors.hairline),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      FluentIcons.back,
                      size: 10,
                      color: AppColors.subtitleText,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      'Equalizer',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.subtitleText,
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildDriverMismatchBanner(String apoVersion) {
    return Container(
      key: const ValueKey('driver_mismatch_banner'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.danger.withValues(alpha: 0.16),
        border: Border(
          bottom: BorderSide(color: AppColors.danger.withValues(alpha: 0.5)),
        ),
      ),
      child: Row(
        children: [
          Icon(FluentIcons.warning, size: 14, color: AppColors.warning),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Active APO driver is outdated ($apoVersion, requires 2.1.0+). Restart Windows Audio or reboot to load the updated 64-bit DSP driver.',
              style: TextStyle(fontSize: 11.5, color: AppColors.enabledText),
            ),
          ),
          const SizedBox(width: 10),
          FilledButton(
            onPressed: _restartingAudio ? null : _restartAudioServiceFromBanner,
            child: LockedTextWidth(
              sizerSamples: const ['Restart Audio Service', 'Restarting...'],
              style: const TextStyle(fontSize: 11),
              child: Text(
                _restartingAudio ? 'Restarting...' : 'Restart Audio Service',
                maxLines: 1,
                softWrap: false,
                style: const TextStyle(fontSize: 11),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _restartAudioServiceFromBanner() async {
    if (_restartingAudio) return;
    setState(() => _restartingAudio = true);
    bool ok = false;
    try {
      ok = await ApoRegistrationService().restartAudioService();
    } catch (_) {
      ok = false;
    }
    if (!mounted) return;
    setState(() => _restartingAudio = false);
    if (!ok) {
      unawaited(
        displayInfoBar(
          context,
          builder: (_, close) => InfoBar(
            title: const Text('Could not restart Windows Audio service'),
            content: const Text(
              'Run ViPER4Windows as Administrator or reboot Windows to load the updated APO driver.',
            ),
            severity: InfoBarSeverity.warning,
            action: IconButton(
              icon: const Icon(FluentIcons.clear),
              onPressed: close,
            ),
          ),
        ),
      );
    }
  }
}
