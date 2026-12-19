import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/app.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/studio_strip_dock.dart';
import 'package:viper4windows/widgets/mini_analyzer.dart';
import 'package:viper4windows/widgets/popout_dock_shell.dart';
import 'package:viper4windows/widgets/studio_sidebar.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

SharedStats _makeLiveStats({bool nan = false}) {
  final bands = List<double>.generate(
    128,
    (i) => nan ? double.nan : (0.18 + 0.45 * math.sin(i * 0.11).abs()),
  );
  final wave = List<double>.generate(
    256,
    (i) => nan ? double.nan : 0.45 * math.sin(i * 0.18),
  );
  return SharedStats(
    inputPeakL: nan ? double.nan : 0.62,
    inputPeakR: nan ? double.nan : 0.58,
    outputPeakL: nan ? double.nan : 0.55,
    outputPeakR: nan ? double.nan : 0.51,
    outputRmsL: nan ? double.nan : 0.28,
    outputRmsR: nan ? double.nan : 0.26,
    cpuMicroseconds: 320,
    blockFrames: 480,
    visualizerBandsL: bands,
    visualizerBandsR: bands,
    visualizerBandsMid: bands,
    visualizerBandsSide: bands.map((v) => v * 0.35).toList(),
    preFxBands: bands.map((v) => v * 0.85).toList(),
    waveformL: wave,
    waveformR: wave,
    stereoL: wave,
    stereoR: wave.map((v) => v * 0.75).toList(),
    stereoLowL: wave,
    stereoLowR: wave,
    stereoMidL: wave,
    stereoMidR: wave,
    stereoHighL: wave,
    stereoHighR: wave,
    energyLow: nan ? double.nan : 0.42,
    energyMid: nan ? double.nan : 0.31,
    energyHigh: nan ? double.nan : 0.24,
    corrOverall: nan ? double.nan : 0.72,
    corrLow: nan ? double.nan : 0.91,
    corrMid: nan ? double.nan : 0.74,
    corrHigh: nan ? double.nan : 0.55,
    lufsMomentary: nan ? double.nan : -14.2,
    lufsShortTerm: nan ? double.nan : -14.6,
    truePeakDbL: nan ? double.nan : -1.2,
    truePeakDbR: nan ? double.nan : -1.4,
    truePeakGrDb: nan ? double.nan : -0.8,
  );
}

Future<ViperState> _pumpAppWidget(
  WidgetTester tester,
  Widget child, {
  required Size size,
  double textScale = 1.0,
  ViperState? state,
}) async {
  final viper = state ?? ViperState.forTest();
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    ChangeNotifierProvider<ViperState>.value(
      value: viper,
      child: FluentApp(
        themeMode: ThemeMode.dark,
        darkTheme: FluentThemeData(brightness: Brightness.dark),
        builder: (context, w) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: w!,
        ),
        home: ViperThemeScope(
          controller: ThemeController.instance,
          child: child,
        ),
      ),
    ),
  );
  await tester.pump();
  return viper;
}

class _MockWindowManager {
  static const MethodChannel _channel = MethodChannel('window_manager');
  static const MethodChannel _screenChannel = MethodChannel('screen_retriever');
  static const MethodChannel _screenChannelV2 = MethodChannel(
    'dev.leanflutter.plugins/screen_retriever',
  );
  final List<MethodCall> calls = [];
  Rect bounds;
  bool visible;
  bool minimized;
  bool maximized;
  bool alwaysOnTop = false;
  bool preventClose = true;

  _MockWindowManager({
    this.bounds = const Rect.fromLTWH(120, 80, 1180, 740),
    this.visible = true,
    this.minimized = false,
    this.maximized = false,
  });

  void install() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, _handle);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_screenChannel, _handleScreen);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_screenChannelV2, _handleScreen);
  }

  void uninstall() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_screenChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_screenChannelV2, null);
  }

  Future<dynamic> _handleScreen(MethodCall call) async {
    calls.add(call);
    const primary = {
      'id': '0',
      'name': 'Primary',
      'size': {'width': 1920.0, 'height': 1080.0},
      'visiblePosition': {'dx': 0.0, 'dy': 0.0},
      'visibleSize': {'width': 1920.0, 'height': 1040.0},
      'scaleFactor': 1.0,
    };
    switch (call.method) {
      case 'getPrimaryDisplay':
        return primary;
      case 'getAllDisplays':
        return {'displays': [primary]};
      case 'getCursorScreenPoint':
        return {'dx': 500.0, 'dy': 500.0};
      default:
        return null;
    }
  }

  Future<dynamic> _handle(MethodCall call) async {
    calls.add(call);
    switch (call.method) {
      case 'getBounds':
        return {
          'x': bounds.left,
          'y': bounds.top,
          'width': bounds.width,
          'height': bounds.height,
        };
      case 'setBounds':
        final args = Map<String, dynamic>.from(call.arguments as Map);
        bounds = Rect.fromLTWH(
          (args['x'] as num?)?.toDouble() ?? bounds.left,
          (args['y'] as num?)?.toDouble() ?? bounds.top,
          (args['width'] as num?)?.toDouble() ?? bounds.width,
          (args['height'] as num?)?.toDouble() ?? bounds.height,
        );
        return true;
      case 'setSize':
        final args = Map<String, dynamic>.from(call.arguments as Map);
        bounds = Rect.fromLTWH(
          bounds.left,
          bounds.top,
          (args['width'] as num).toDouble(),
          (args['height'] as num).toDouble(),
        );
        return true;
      case 'center':
      case 'setAlignment':
        bounds = Rect.fromLTWH(200, 200, bounds.width, bounds.height);
        return true;
      case 'isFullScreen':
        return false;
      case 'isVisible':
        return visible;
      case 'isMinimized':
        return minimized;
      case 'isMaximized':
        return maximized;
      case 'isPreventClose':
        return preventClose;
      case 'setPreventClose':
        preventClose = (call.arguments as Map)['isPreventClose'] == true;
        return true;
      case 'setAlwaysOnTop':
        alwaysOnTop = (call.arguments as Map)['isAlwaysOnTop'] == true;
        return true;
      case 'restore':
        minimized = false;
        return true;
      case 'unmaximize':
        maximized = false;
        return true;
      case 'maximize':
        maximized = true;
        return true;
      case 'show':
        visible = true;
        return true;
      case 'hide':
        visible = false;
        return true;
      case 'minimize':
        minimized = true;
        return true;
      case 'focus':
      case 'setMinimumSize':
      case 'setTitleBarStyle':
      case 'startDragging':
      case 'destroy':
        return true;
      default:
        return null;
    }
  }
}

void main() {
  setUpAll(() {
    FileLogger.shared.suppressDiskFlush = true;
  });

  setUp(() {
    VisualizerPrefs.instance.resetForTest();
    ThemeController.instance.resetForTest(
      settings: ThemeAwareSettingsService.inMemory(),
      themeId: 'studioConsole',
    );
  });

  group('PopOutDockMode geometry, persistence & Sidebar separation', () {
    test(
      'PopOutDockMode defines distinct window geometry & VisualizerPrefs round-trips dock tabs',
      () async {
        expect(
          PopOutDockMode.compactMeters.defaultSize,
          equals(const Size(780, 148)),
        );
        expect(PopOutDockMode.compactMeters.minSize, equals(const Size(480, 118)));
        // Studio Strip must open wide enough (>= 820px) to display all 6 panels immediately
        expect(
          PopOutDockMode.studioStrip.defaultSize.width,
          greaterThanOrEqualTo(820.0),
        );
        expect(PopOutDockMode.studioStrip.minSize, equals(const Size(520, 118)));

        // Persistence round-trip + ThemeAwareSettingsService aux-key preservation
        final settings = ThemeAwareSettingsService.inMemory();
        VisualizerPrefs.instance.resetForTest(settings: settings);
        VisualizerPrefs.instance.update(() {
          VisualizerPrefs.instance.vizCompactDockTab = 4;
          VisualizerPrefs.instance.vizStripDockTab = 2;
        });
        final savedMap = VisualizerPrefs.instance.toPrefsMap();
        expect(savedMap['vizCompactDockTab'], equals(4));
        expect(savedMap['vizStripDockTab'], equals(2));

        // Simulate DSP save rewriting settings.json — viz* aux keys must survive!
        settings.saveSync({'masterEnabled': true});
        final reloaded = await settings.load();
        expect(reloaded?['vizCompactDockTab'], equals(4));
        expect(reloaded?['vizStripDockTab'], equals(2));

        VisualizerPrefs.instance.resetForTest(settings: settings);
        VisualizerPrefs.instance.applyPrefsMap(reloaded!);
        expect(VisualizerPrefs.instance.vizCompactDockTab, equals(4));
        expect(VisualizerPrefs.instance.vizStripDockTab, equals(2));
      },
    );

    testWidgets(
      'StudioSidebar exposes separate Compact Meter Dock and Studio Strip Dock triggers at 100% and 150% DPI',
      (tester) async {
        int compactClicks = 0;
        int stripClicks = 0;

        for (final scale in const [1.0, 1.5]) {
          for (final collapsed in const [false, true]) {
            await _pumpAppWidget(
              tester,
              Row(
                children: [
                  StudioSidebar(
                    selected: StudioNavItem.equalizer,
                    collapsed: collapsed,
                    onSelect: (_) {},
                    onPopOutDock: () => compactClicks++,
                    onPopOutStripDock: () => stripClicks++,
                    onOpenAllThemes: () {},
                  ),
                  const Expanded(child: SizedBox.shrink()),
                ],
              ),
              size: const Size(520, 418),
              textScale: scale,
            );
            expect(
              tester.takeException(),
              isNull,
              reason: 'Sidebar overflow collapsed=$collapsed scale=$scale',
            );
            expect(
              find.byKey(const ValueKey('sidebar_compact_dock')),
              findsOneWidget,
            );
            expect(
              find.byKey(const ValueKey('sidebar_strip_dock')),
              findsOneWidget,
            );
          }
        }

        await _pumpAppWidget(
          tester,
          Row(
            children: [
              StudioSidebar(
                selected: StudioNavItem.equalizer,
                collapsed: false,
                onSelect: (_) {},
                onPopOutDock: () => compactClicks++,
                onPopOutStripDock: () => stripClicks++,
                onOpenAllThemes: () {},
              ),
              const Expanded(child: SizedBox.shrink()),
            ],
          ),
          size: const Size(640, 620),
        );
        expect(find.text('Compact Meter Dock'), findsOneWidget);
        expect(find.text('Studio Strip Dock'), findsOneWidget);

        await tester.tap(find.byKey(const ValueKey('sidebar_compact_dock')));
        await tester.pump();
        expect(compactClicks, equals(1));
        expect(stripClicks, equals(0));

        await tester.tap(find.byKey(const ValueKey('sidebar_strip_dock')));
        await tester.pump();
        expect(compactClicks, equals(1));
        expect(stripClicks, equals(1));
      },
    );
  });

  group('CompactMeterDockShell (Pure Modular Scopes — ZERO Studio Strip)', () {
    testWidgets(
      'Opens purely in modular meter style, never mounts StudioStripMeterDock, handles NaN across ALL 9 tabs & Static spec',
      (tester) async {
        int expandCount = 0;
        int switchCount = 0;
        final viper = ViperState.forTest();
        viper.masterEnabled = true;
        viper.statsNotifier.value = _makeLiveStats();

        await _pumpAppWidget(
          tester,
          CompactMeterDockShell(
            onExpandStudio: () async => expandCount++,
            onSwitchToStrip: () async => switchCount++,
            onMinimizeToTray: () async {},
          ),
          size: const Size(780, 148),
          state: viper,
        );
        expect(tester.takeException(), isNull);
        expect(find.byType(StudioStripMeterDock), findsNothing);
        expect(find.text('STUDIO STRIP'), findsNothing);
        expect(find.text('COMPACT METERS'), findsOneWidget);

        // Cycle every Compact Meter tab with BOTH live and NaN stats
        VisualizerPrefs.instance.vizSpectrogramLoopMode = 'Static';
        for (int i = 0; i < CompactMeterDockShell.tabs.length; i++) {
          final label = CompactMeterDockShell.tabs[i];
          await tester.ensureVisible(find.text(label));
          await tester.pump();
          await tester.tap(find.text(label));
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'CompactMeterDockShell overflow on tab $label (live)',
          );
          expect(
            find.byType(StudioStripMeterDock),
            findsNothing,
            reason: 'CompactMeterDockShell must never mount StudioStripMeterDock on $label',
          );
          expect(VisualizerPrefs.instance.vizCompactDockTab, equals(i));

          viper.statsNotifier.value = _makeLiveStats(nan: true);
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'CompactMeterDockShell NaN crash on tab $label',
          );
          viper.statsNotifier.value = _makeLiveStats();
          await tester.pump();
        }

        // 4-Pane tab: cycle pane 0 through Waveform & feed NaN + bypass without crash
        await tester.ensureVisible(find.text('4-Pane'));
        await tester.pump();
        await tester.tap(find.text('4-Pane'));
        await tester.pump();
        expect(find.byType(MiniAnalyzer), findsOneWidget);
        VisualizerPrefs.instance.setMiniPaneContent(0, 'Waveform');
        await tester.pump();
        viper.statsNotifier.value = _makeLiveStats(nan: true);
        await tester.pump();
        expect(tester.takeException(), isNull);
        final beforeContent = VisualizerPrefs.instance.miniPaneContent[0];
        await tester.tap(find.byKey(const ValueKey('mini_pane_0')));
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          VisualizerPrefs.instance.miniPaneContent[0],
          isNot(equals(beforeContent)),
        );

        // Switch & Expand callbacks
        await tester.tap(find.byKey(const ValueKey('dock_switch_to_strip')));
        await tester.pump();
        expect(switchCount, equals(1));

        await tester.tap(find.text('EXPAND'));
        await tester.pump(const Duration(milliseconds: 350));
        expect(expandCount, equals(1));
      },
    );

    testWidgets(
      'CompactMeterDockShell has 0.0px shift at 100% & 150% DPI (HOLD/DRY, A/B, LUFS) & zero overflow at Win32 client bounds',
      (tester) async {
        final viper = ViperState.forTest();
        viper.masterEnabled = true;

        for (final cfg in const [
          (Size(464, 110), 1.0), // Win32 TitleBarStyle.hidden client rect for 480x118
          (Size(480, 118), 1.0),
          (Size(780, 148), 1.5),
          (Size(464, 110), 1.5),
        ]) {
          // Test both Spectrum & VU (Peak + RMS badge clipping guard)
          for (final tabIdx in const [0, 1, 6]) {
            VisualizerPrefs.instance.vizCompactDockTab = tabIdx;
            await _pumpAppWidget(
              tester,
              CompactMeterDockShell(
                onExpandStudio: () async {},
                onSwitchToStrip: () async {},
                onMinimizeToTray: () async {},
              ),
              size: cfg.$1,
              textScale: cfg.$2,
              state: viper,
            );
            expect(
              tester.takeException(),
              isNull,
              reason:
                  'CompactMeterDockShell overflow at ${cfg.$1} scale=${cfg.$2} tab=$tabIdx',
            );
          }
        }

        // Verify 0.0px shift at 150% DPI across HOLD/DRY, A/B, and -∞ <-> -14.2 LUFS
        VisualizerPrefs.instance.vizCompactDockTab = 0;
        await _pumpAppWidget(
          tester,
          CompactMeterDockShell(
            onExpandStudio: () async {},
            onSwitchToStrip: () async {},
            onMinimizeToTray: () async {},
          ),
          size: const Size(920, 156),
          textScale: 1.5,
          state: viper,
        );
        final expandBefore = tester.getRect(find.text('EXPAND'));
        final mBefore = tester.getRect(find.text('M'));
        viper.setTempBypass(true);
        viper.switchAbSlot(1);
        viper.statsNotifier.value = _makeLiveStats();
        await tester.pump();
        expect(find.text('DRY'), findsOneWidget);
        expect(tester.getRect(find.text('M')), equals(mBefore));
        expect(tester.getRect(find.text('EXPAND')), equals(expandBefore));
      },
    );
  });

  group('StudioStripDockShell (Dedicated Pure-Black Studio Strip Dock)', () {
    testWidgets(
      'Opens directly in full 6-panel StudioStripMeterDock, maps every tab singlePanel & suppresses duplicate genre chip',
      (tester) async {
        int expandCount = 0;
        int switchCount = 0;
        final viper = ViperState.forTest();
        viper.masterEnabled = true;
        viper.statsNotifier.value = _makeLiveStats();

        await _pumpAppWidget(
          tester,
          StudioStripDockShell(
            onExpandStudio: () async => expandCount++,
            onSwitchToCompact: () async => switchCount++,
            onMinimizeToTray: () async {},
          ),
          size: const Size(960, 156),
          state: viper,
        );
        expect(tester.takeException(), isNull);
        expect(find.text('STUDIO STRIP'), findsOneWidget);
        expect(find.byType(StudioStripMeterDock), findsOneWidget);
        // Header shows genre button -> in-panel duplicate must be hidden!
        expect(find.byKey(const ValueKey('strip_dock_genre_btn')), findsOneWidget);
        expect(find.byKey(const ValueKey('strip_tonal_genre_btn')), findsNothing);

        const expectedPanels = <StudioStripPanel?>[
          null,
          StudioStripPanel.midSideWave,
          StudioStripPanel.tonalBalance,
          StudioStripPanel.spectrogram,
          StudioStripPanel.shortTermWave,
          StudioStripPanel.imager,
        ];

        for (int i = 0; i < StudioStripDockShell.tabs.length; i++) {
          final label = StudioStripDockShell.tabs[i];
          await tester.tap(find.text(label));
          await tester.pump();
          expect(
            tester.takeException(),
            isNull,
            reason: 'StudioStripDockShell overflow on tab $label',
          );
          final dockWidget = tester.widget<StudioStripMeterDock>(
            find.byType(StudioStripMeterDock),
          );
          expect(dockWidget.singlePanel, equals(expectedPanels[i]));
          expect(VisualizerPrefs.instance.vizStripDockTab, equals(i));
        }

        // Empty header space between 'Imager' and genre chip MUST hit dock_drag_handle
        // (startDragging on drag & onExpandStudio on double-tap, NOT maximize!)
        final mockWm = _MockWindowManager()..install();
        addTearDown(mockWm.uninstall);
        final imagerRight = tester.getRect(find.text('Imager')).right;
        final genreLeft = tester
            .getRect(find.byKey(const ValueKey('strip_dock_genre_btn')))
            .left;
        expect(
          genreLeft - imagerRight,
          greaterThan(6.0),
          reason: 'Expected draggable empty header space between tabs and trailing controls',
        );
        final dragPoint = Offset((imagerRight + genreLeft) * 0.5, 14.0);
        await tester.dragFrom(dragPoint, const Offset(24, 0));
        await tester.pump();
        expect(
          mockWm.calls.any((c) => c.method == 'startDragging'),
          isTrue,
          reason: 'Dragging empty dock header space must invoke startDragging',
        );
        expect(
          mockWm.calls.any((c) => c.method == 'maximize'),
          isFalse,
          reason: 'Dock header must never maximize the topmost strip',
        );

        // Cycling genre in Studio Strip Dock header keeps EXPAND 0.0px stable
        final expandBefore = tester.getRect(find.text('EXPAND'));
        final beforeGenre = VisualizerPrefs.instance.vizStripGenre;
        await tester.tap(find.byKey(const ValueKey('strip_dock_genre_btn')));
        await tester.pump();
        expect(
          VisualizerPrefs.instance.vizStripGenre,
          isNot(equals(beforeGenre)),
        );
        expect(tester.getRect(find.text('EXPAND')), equals(expandBefore));

        // Switch & Expand callbacks
        await tester.tap(
          find.byKey(const ValueKey('dock_switch_to_compact')),
        );
        await tester.pump();
        expect(switchCount, equals(1));

        await tester.tap(find.text('EXPAND'));
        await tester.pump(const Duration(milliseconds: 350));
        expect(expandCount, equals(1));
      },
    );

    testWidgets(
      'StudioStripDockShell handles narrow Win32 client bounds (504x110), 150% DPI & falls back to in-panel genre chip when header is tight',
      (tester) async {
        final viper = ViperState.forTest();
        viper.masterEnabled = true;
        viper.statsNotifier.value = _makeLiveStats();

        for (final cfg in const [
          (Size(504, 110), 1.0), // Win32 TitleBarStyle.hidden client rect for 520x118
          (Size(520, 118), 1.0),
          (Size(960, 156), 1.5),
          (Size(504, 110), 1.5),
        ]) {
          await _pumpAppWidget(
            tester,
            StudioStripDockShell(
              onExpandStudio: () async {},
              onSwitchToCompact: () async {},
              onMinimizeToTray: () async {},
            ),
            size: cfg.$1,
            textScale: cfg.$2,
            state: viper,
          );
          expect(
            tester.takeException(),
            isNull,
            reason: 'StudioStripDockShell overflow at ${cfg.$1} scale=${cfg.$2}',
          );
        }

        // At narrow 520px width, header hides genre chip -> in-panel chip appears cleanly
        await _pumpAppWidget(
          tester,
          StudioStripDockShell(
            onExpandStudio: () async {},
            onSwitchToCompact: () async {},
            onMinimizeToTray: () async {},
          ),
          size: const Size(520, 118),
          state: viper,
        );
        expect(find.byKey(const ValueKey('strip_dock_genre_btn')), findsNothing);
        expect(find.byKey(const ValueKey('strip_tonal_genre_btn')), findsOneWidget);
      },
    );
  });

  group('Win32 _Shell Pop-Out Dock Lifecycle (Mocked window_manager)', () {
    testWidgets(
      'Studio -> Compact Meters -> Studio Strip -> Expand preserves _preDockBounds & selected nav with zero transient overflow',
      (tester) async {
        final mockWm = _MockWindowManager(
          bounds: const Rect.fromLTWH(140, 90, 1200, 740),
        )..install();
        addTearDown(mockWm.uninstall);

        final viper = ViperState.forTest();
        tester.view.physicalSize = const Size(1200, 740);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ChangeNotifierProvider<ViperState>.value(
            value: viper,
            child: const ViperApp(),
          ),
        );
        await tester.pump();

        // Navigate away from default Equalizer to Dynamics & IR so we verify route preservation
        await tester.tap(find.text('Dynamics & IR'));
        await tester.pump();
        expect(find.text('Dynamics & IR'), findsWidgets);

        // 1) Click Compact Meter Dock -> enters CompactMeterDockShell (NEVER StudioStripMeterDock)
        await tester.tap(find.byKey(const ValueKey('sidebar_compact_dock')));
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(CompactMeterDockShell), findsOneWidget);
        expect(find.byType(StudioStripMeterDock), findsNothing);
        expect(mockWm.alwaysOnTop, isTrue);
        expect(mockWm.bounds.size, equals(const Size(780, 148)));

        // 2) Switch directly to Studio Strip Dock -> widens to 960x156, preserves Studio _preDockBounds
        await tester.tap(find.byKey(const ValueKey('dock_switch_to_strip')));
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(
          find.byType(StudioStripDockShell),
          findsOneWidget,
          reason:
              'logs=${FileLogger.shared.recentEntries.map((e) => e.message).toList()} calls=${mockWm.calls.map((c) => '${c.method}(${c.arguments})').toList()}',
        );
        expect(find.byType(StudioStripMeterDock), findsOneWidget);
        expect(mockWm.bounds.size, equals(const Size(960, 156)));

        // 3) Expand back to Studio -> restores original (140, 90, 1200, 740) & Dynamics route!
        await tester.tap(find.text('EXPAND'));
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.byType(StudioWorkstationView), findsOneWidget);
        expect(mockWm.alwaysOnTop, isFalse);
        expect(mockWm.bounds, equals(const Rect.fromLTWH(140, 90, 1200, 740)));
        final ws = tester.widget<StudioWorkstationView>(
          find.byType(StudioWorkstationView),
        );
        expect(ws.initialNav, equals(StudioNavItem.dynamics));
        await tester.pump(const Duration(milliseconds: 300));
      },
    );

    testWidgets(
      'Off-screen --autostart (-32000,-32000) centers Pop-Out Dock on screen & maximized Studio restores cleanly',
      (tester) async {
        final mockWm = _MockWindowManager(
          bounds: const Rect.fromLTWH(-32000, -32000, 1, 1),
          visible: false,
          minimized: true,
          maximized: true,
        )..install();
        addTearDown(mockWm.uninstall);

        final viper = ViperState.forTest();
        tester.view.physicalSize = const Size(1100, 720);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          ChangeNotifierProvider<ViperState>.value(
            value: viper,
            child: const ViperApp(),
          ),
        );
        await tester.pump();

        // Enter Studio Strip Dock from off-screen maximized/hidden state
        await tester.tap(find.byKey(const ValueKey('sidebar_strip_dock')));
        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(tester.takeException(), isNull);
        expect(
          find.byType(StudioStripDockShell),
          findsOneWidget,
          reason:
              'logs=${FileLogger.shared.recentEntries.map((e) => e.message).toList()} calls=${mockWm.calls.map((c) => '${c.method}(${c.arguments})').toList()}',
        );
        expect(
          mockWm.calls.any((c) => c.method == 'restore'),
          isTrue,
          reason: 'Must restore iconic minimized HWND before sizing dock',
        );
        expect(
          mockWm.calls.any((c) => c.method == 'unmaximize'),
          isTrue,
          reason: 'Must unmaximize before entering frameless dock',
        );
        expect(
          mockWm.bounds.left,
          greaterThanOrEqualTo(0.0),
          reason:
              'Off-screen --autostart HWND must be centered on screen; bounds=${mockWm.bounds} calls=${mockWm.calls.map((c) => c.method).toList()}',
        );
        expect(mockWm.bounds.top, greaterThanOrEqualTo(0.0));
        expect(mockWm.bounds.size, equals(const Size(960, 156)));

        // Expand back -> re-maximizes Studio cleanly
        await tester.tap(find.text('EXPAND'));
        for (int i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(tester.takeException(), isNull);
        expect(find.byType(StudioWorkstationView), findsOneWidget);
        expect(mockWm.maximized, isTrue);
        await tester.pump(const Duration(milliseconds: 350));
      },
    );
  });
}
