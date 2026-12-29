import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/pages/driver_page.dart';
import 'package:viper4windows/services/apo_registration_service.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';

double _contrastRatio(Color fg, Color bg) {
  final l1 = fg.computeLuminance();
  final l2 = bg.computeLuminance();
  final hi = l1 > l2 ? l1 : l2;
  final lo = l1 > l2 ? l2 : l1;
  return (hi + 0.05) / (lo + 0.05);
}

Color _alphaBlendOver(Color fg, double alpha, Color bg) {
  final r = (fg.r * alpha + bg.r * (1.0 - alpha)).clamp(0.0, 1.0);
  final g = (fg.g * alpha + bg.g * (1.0 - alpha)).clamp(0.0, 1.0);
  final b = (fg.b * alpha + bg.b * (1.0 - alpha)).clamp(0.0, 1.0);
  return Color.from(alpha: 1.0, red: r, green: g, blue: b);
}

class _FakeApoRegistrationService extends ApoRegistrationService {
  List<ApoEndpointInfo> endpoints;
  bool nextRegisterResult;
  bool nextRestartResult;
  final List<String> registeredIds = [];
  final List<String> unregisteredIds = [];

  _FakeApoRegistrationService(
    this.endpoints, {
    this.nextRegisterResult = true,
    this.nextRestartResult = true,
  });

  @override
  Future<List<ApoEndpointInfo>> listRenderEndpoints() async =>
      List<ApoEndpointInfo>.from(endpoints);

  @override
  Future<bool> registerOnEndpoint(
    String endpointId, {
    bool restartService = true,
    bool ensureMetadata = true,
  }) async {
    registeredIds.add(endpointId);
    lastAudioRestartSucceeded = nextRestartResult;
    if (!nextRegisterResult) return false;
    endpoints = [
      for (final ep in endpoints)
        if (ep.id == endpointId)
          ApoEndpointInfo(
            id: ep.id,
            name: ep.name,
            registered: true,
            needsRepair: false,
            enhancementsDisabled: false,
            isBluetooth: ep.isBluetooth,
            isHandsFree: ep.isHandsFree,
          )
        else
          ep,
    ];
    return true;
  }

  @override
  Future<bool> unregisterEndpoint(String endpointId) async {
    unregisteredIds.add(endpointId);
    lastAudioRestartSucceeded = nextRestartResult;
    endpoints = [
      for (final ep in endpoints)
        if (ep.id == endpointId)
          ApoEndpointInfo(
            id: ep.id,
            name: ep.name,
            registered: false,
            needsRepair: false,
            enhancementsDisabled: ep.enhancementsDisabled,
            isBluetooth: ep.isBluetooth,
            isHandsFree: ep.isHandsFree,
          )
        else
          ep,
    ];
    return true;
  }

  @override
  Future<bool> registerOnAllEndpoints() async {
    for (final ep in List<ApoEndpointInfo>.from(endpoints)) {
      await registerOnEndpoint(ep.id, restartService: false);
    }
    return endpoints.isNotEmpty && nextRegisterResult;
  }
}

Future<void> _pumpDriverPage(
  WidgetTester tester, {
  required ViperState state,
  required ApoRegistrationService registration,
  Size size = const Size(1280, 760),
  double textScale = 1.0,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    ChangeNotifierProvider<ViperState>.value(
      value: state,
      child: ViperThemeScope(
        controller: ThemeController.instance,
        child: FluentApp(
          themeMode: ThemeMode.dark,
          darkTheme: FluentThemeData(brightness: Brightness.dark),
          localizationsDelegates: S.localizationsDelegates,
          supportedLocales: S.supportedLocales,
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(
              textScaler: TextScaler.linear(textScale),
            ),
            child: child!,
          ),
          home: DriverPage(registrationService: registration),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  setUpAll(() {
    FileLogger.shared.suppressDiskFlush = true;
  });

  setUp(() {
    final mem = ThemeAwareSettingsService.inMemory();
    ThemeController.instance.resetForTest(
      settings: mem,
      themeId: 'studioConsole',
    );
  });

  group('v2.1.5 Bluetooth A2DP Endpoint Health Evaluator', () {
    const viper = ApoRegistrationService.viperClsid;
    const allFiveModes = [
      ApoRegistrationService.modeDefault,
      ApoRegistrationService.modeMedia,
      ApoRegistrationService.modeMovie,
      ApoRegistrationService.modeCommunications,
      ApoRegistrationService.modeNotification,
    ];

    test('fresh Sony SRS-XB43 Bluetooth Stereo endpoint is classified as Bluetooth unregistered', () {
      final info = ApoRegistrationService.evaluateEndpointHealth(
        id: '{11111111-2222-3333-4444-555555555555}',
        name: 'Headphones (SRS-XB43 Stereo)',
        enumerator: 'BTHENUM',
        hardwareInstance: r'{2}.BTHENUM\{0000110b-0000-1000-8000-00805f9b34fb}',
      );
      expect(info.isBluetooth, isTrue);
      expect(info.isHandsFree, isFalse);
      expect(info.registered, isFalse);
      expect(info.needsRepair, isFalse);
      expect(info.repairReason, isNull);
    });

    test('Alternative A2DP Driver Bluetooth endpoint is classified as Bluetooth Stereo', () {
      final info = ApoRegistrationService.evaluateEndpointHealth(
        id: '{55555555-6666-7777-8888-999999999999}',
        name: 'Headphones (Qudelix-5K - Alternative A2DP Driver)',
        enumerator: 'BTHENUM',
        clsidMfx: const [viper],
        modesMfx: allFiveModes,
        fxAssociation: '{00000000-0000-0000-0000-000000000000}',
        disableSysFx: 0,
      );
      expect(info.isBluetooth, isTrue);
      expect(info.isHandsFree, isFalse);
      expect(info.registered, isTrue);
      expect(info.needsRepair, isFalse);
    });

    test('detects exact v2.1.4 Sony SRS-XB43 idle bug (missing ProcessingModes + duplicate SFX/MFX)', () {
      final info = ApoRegistrationService.evaluateEndpointHealth(
        id: '{11111111-2222-3333-4444-555555555555}',
        name: 'Headphones (SRS-XB43 Stereo)',
        enumerator: 'BTHENUM',
        clsidSfx: const [viper],
        clsidMfx: const [viper],
        clsidCompositeSfx: const [viper],
        clsidCompositeMfx: const [viper],
        modesMfx: const [],
        fxAssociation: null,
      );
      expect(info.isBluetooth, isTrue);
      expect(info.registered, isTrue);
      expect(info.needsRepair, isTrue);
      expect(info.repairReason, contains('Missing streaming processing modes'));
      expect(
        info.repairReason,
        contains('Conflicting single and composite MFX slots'),
      );
      expect(info.repairReason, contains('Legacy duplicate SFX/MFX slots'));
      expect(info.repairReason, contains('Missing FX association'));
    });

    test('detects single-vs-composite MFX conflict when OEM owns ,14 and ViPER owns ,6', () {
      final info = ApoRegistrationService.evaluateEndpointHealth(
        id: '{66666666-7777-8888-9999-aaaaaaaaaaaa}',
        name: 'Speakers (USB Audio)',
        enumerator: 'USB',
        clsidMfx: const [viper],
        clsidCompositeMfx: const ['{13AB3EBD-137E-4903-9D89-60BE8277FD17}'],
        modesMfx: allFiveModes,
        fxAssociation: '{00000000-0000-0000-0000-000000000000}',
        disableSysFx: 0,
      );
      expect(info.registered, isTrue);
      expect(info.needsRepair, isTrue);
      expect(
        info.repairReason,
        contains('Conflicting single and composite MFX slots'),
      );
    });

    test('detects CLSID_NULL poisoning inside CompositeFX MFX chain', () {
      final info = ApoRegistrationService.evaluateEndpointHealth(
        id: '{77777777-8888-9999-aaaa-bbbbbbbbbbbb}',
        name: 'Headphones (SRS-XB43 Stereo)',
        enumerator: 'BTHENUM',
        clsidCompositeMfx: const [
          '{00000000-0000-0000-0000-000000000000}',
          viper,
        ],
        modesMfx: allFiveModes,
        fxAssociation: '{00000000-0000-0000-0000-000000000000}',
        disableSysFx: 0,
      );
      expect(info.registered, isTrue);
      expect(info.needsRepair, isTrue);
      expect(info.repairReason, contains('Invalid null CLSID in MFX chain'));
    });

    test('healthy v2.1.5 Bluetooth Stereo endpoint passes with zero repair flags', () {
      final info = ApoRegistrationService.evaluateEndpointHealth(
        id: '{11111111-2222-3333-4444-555555555555}',
        name: 'Headphones (SRS-XB43 Stereo)',
        enumerator: 'BTHENUM',
        clsidMfx: const [viper],
        modesMfx: allFiveModes,
        fxAssociation: '{00000000-0000-0000-0000-000000000000}',
        disableSysFx: 0,
      );
      expect(info.isBluetooth, isTrue);
      expect(info.isHandsFree, isFalse);
      expect(info.registered, isTrue);
      expect(info.needsRepair, isFalse);
      expect(info.enhancementsDisabled, isFalse);
      expect(info.repairReason, isNull);
    });

    test('healthy CompositeFX OEM chain with appended ViPER passes with zero repair flags', () {
      final info = ApoRegistrationService.evaluateEndpointHealth(
        id: '{22222222-3333-4444-5555-666666666666}',
        name: 'Speakers (Realtek(R) Audio)',
        enumerator: 'INTELAUDIO',
        clsidCompositeSfx: const ['{07531B73-E4CA-4B94-9D0E-D3C9A7825FE5}'],
        clsidCompositeMfx: const [
          '{FCDD3010-BB3F-4B24-8074-A18FC7D558F7}',
          viper,
        ],
        modesMfx: allFiveModes,
        fxAssociation: '{00000000-0000-0000-0000-000000000000}',
        disableSysFx: 0,
      );
      expect(info.isBluetooth, isFalse);
      expect(info.registered, isTrue);
      expect(info.needsRepair, isFalse);
      expect(info.repairReason, isNull);
    });

    test('detects Windows Audio Enhancements OFF (Disable_SysFx == 1)', () {
      final info = ApoRegistrationService.evaluateEndpointHealth(
        id: '{11111111-2222-3333-4444-555555555555}',
        name: 'Headphones (WH-1000XM5 Stereo)',
        enumerator: 'BTHENUM',
        clsidMfx: const [viper],
        modesMfx: allFiveModes,
        fxAssociation: '{00000000-0000-0000-0000-000000000000}',
        disableSysFx: 1,
      );
      expect(info.enhancementsDisabled, isTrue);
      expect(info.needsRepair, isTrue);
      expect(info.repairReason, contains('Windows Audio Enhancements OFF'));
    });

    test('detects Bluetooth Hands-Free AG Audio without false-positiving on MAG Audio', () {
      final hf = ApoRegistrationService.evaluateEndpointHealth(
        id: '{33333333-4444-5555-6666-777777777777}',
        name: 'Headset (SRS-XB43 Hands-Free AG Audio)',
        enumerator: 'BTHHFENUM',
        hardwareInstance: r'{2}.BTHHFENUM\BthHFPAudio',
      );
      expect(hf.isBluetooth, isTrue);
      expect(hf.isHandsFree, isTrue);

      final mag = ApoRegistrationService.evaluateEndpointHealth(
        id: '{88888888-9999-aaaa-bbbb-cccccccccccc}',
        name: 'Speakers (MAG Audio)',
        enumerator: 'HDAUDIO',
      );
      expect(mag.isBluetooth, isFalse);
      expect(mag.isHandsFree, isFalse);
    });

    test('detects legacy corrupted CLSID in modesSfx or modesMfx slots', () {
      final mfxCorrupt = ApoRegistrationService.evaluateEndpointHealth(
        id: '{44444444-5555-6666-7777-888888888888}',
        name: 'Speakers (USB Audio)',
        enumerator: 'USB',
        modesMfx: const [viper],
      );
      expect(mfxCorrupt.registered, isTrue);
      expect(mfxCorrupt.needsRepair, isTrue);
      expect(mfxCorrupt.repairReason, contains('Corrupted processing mode slot'));

      final sfxCorrupt = ApoRegistrationService.evaluateEndpointHealth(
        id: '{44444444-5555-6666-7777-888888888888}',
        name: 'Speakers (USB Audio)',
        enumerator: 'USB',
        clsidMfx: const [viper],
        modesSfx: const [viper],
        modesMfx: allFiveModes,
        fxAssociation: '{00000000-0000-0000-0000-000000000000}',
        disableSysFx: 0,
      );
      expect(sfxCorrupt.needsRepair, isTrue);
      expect(sfxCorrupt.repairReason, contains('Corrupted processing mode slot'));
    });
  });

  group('v2.1.5 Semantic Status & Badge WCAG 2.2 AA Contrast Across All 16 Themes', () {
    test('success, warning, danger, and alpha-blended Bluetooth badges meet >= 4.5:1 across all 16 themes', () {
      for (final theme in ViperTheme.themes) {
        final mem = ThemeAwareSettingsService.inMemory();
        ThemeController.instance.resetForTest(
          settings: mem,
          themeId: theme.id,
        );
        final cardBg = AppColors.cardBackground;
        final logBg = AppColors.background;

        expect(
          _contrastRatio(AppColors.success, cardBg),
          greaterThanOrEqualTo(4.5),
          reason: 'success failed WCAG AA on cardBackground (${theme.id})',
        );
        expect(
          _contrastRatio(AppColors.warning, cardBg),
          greaterThanOrEqualTo(4.5),
          reason: 'warning failed WCAG AA on cardBackground (${theme.id})',
        );
        expect(
          _contrastRatio(AppColors.danger, cardBg),
          greaterThanOrEqualTo(4.5),
          reason: 'danger failed WCAG AA on cardBackground (${theme.id})',
        );
        expect(
          _contrastRatio(AppColors.warning, logBg),
          greaterThanOrEqualTo(4.5),
          reason: 'warning failed WCAG AA on log background (${theme.id})',
        );
        expect(
          _contrastRatio(AppColors.danger, logBg),
          greaterThanOrEqualTo(4.5),
          reason: 'danger failed WCAG AA on log background (${theme.id})',
        );

        final btBadgeBg = _alphaBlendOver(AppColors.accentText, 0.14, cardBg);
        expect(
          _contrastRatio(AppColors.accentText, btBadgeBg),
          greaterThanOrEqualTo(4.5),
          reason: 'BLUETOOTH badge failed WCAG AA (${theme.id})',
        );

        final hfBadgeBg = _alphaBlendOver(AppColors.warning, 0.14, cardBg);
        expect(
          _contrastRatio(AppColors.warning, hfBadgeBg),
          greaterThanOrEqualTo(4.5),
          reason: 'BT HANDS-FREE badge failed WCAG AA (${theme.id})',
        );
      }
    });
  });

  group('v2.1.5 DriverPage Bluetooth Repair UX, Narrow Width & 150% DPI Stability', () {
    testWidgets('shows Repair action for broken Bluetooth endpoint and repairs on click', (
      tester,
    ) async {
      final state = ViperState.forTest();
      final fakeReg = _FakeApoRegistrationService([
        const ApoEndpointInfo(
          id: '{11111111-2222-3333-4444-555555555555}',
          name: 'Headphones (SRS-XB43 Stereo)',
          registered: true,
          needsRepair: true,
          isBluetooth: true,
          repairReason: 'Missing streaming processing modes',
        ),
        const ApoEndpointInfo(
          id: '{33333333-4444-5555-6666-777777777777}',
          name: 'Headset (SRS-XB43 Hands-Free AG Audio)',
          registered: false,
          isBluetooth: true,
          isHandsFree: true,
        ),
        const ApoEndpointInfo(
          id: '{22222222-3333-4444-5555-666666666666}',
          name: 'Speakers (USB Audio DAC)',
          registered: false,
          enhancementsDisabled: true,
        ),
      ]);

      await _pumpDriverPage(
        tester,
        state: state,
        registration: fakeReg,
        size: const Size(1000, 820),
        textScale: 1.5,
      );

      expect(tester.takeException(), isNull);
      expect(find.text('BLUETOOTH'), findsOneWidget);
      expect(find.text('BT HANDS-FREE'), findsOneWidget);
      expect(find.text('Repair'), findsOneWidget);
      expect(
        find.textContaining('Needs repair: Missing streaming processing modes'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Windows Audio Enhancements OFF; Register enables it'),
        findsOneWidget,
      );

      // Antislop R-02: zero em dashes in visible UI copy.
      for (final w in tester.widgetList<Text>(find.byType(Text))) {
        expect(w.data ?? '', isNot(contains('—')));
      }

      await tester.scrollUntilVisible(
        find.text('Repair'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Repair'));
      await tester.pumpAndSettle();

      expect(
        fakeReg.registeredIds,
        contains('{11111111-2222-3333-4444-555555555555}'),
      );
      expect(find.text('Repair'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
    });

    testWidgets('narrow 500px pane at 150% DPI renders zero overflow and warns if Audiosrv restart fails', (
      tester,
    ) async {
      final state = ViperState.forTest();
      final fakeReg = _FakeApoRegistrationService(
        [
          const ApoEndpointInfo(
            id: '{11111111-2222-3333-4444-555555555555}',
            name: 'Headphones (Sony SRS-XB43 Extra Bass Wireless Stereo)',
            registered: true,
            needsRepair: true,
            isBluetooth: true,
            repairReason:
                'Missing streaming processing modes; Windows Audio Enhancements OFF',
          ),
        ],
        nextRegisterResult: true,
        nextRestartResult: false,
      );

      await _pumpDriverPage(
        tester,
        state: state,
        registration: fakeReg,
        size: const Size(500, 640),
        textScale: 1.5,
      );
      expect(tester.takeException(), isNull);

      await tester.scrollUntilVisible(
        find.text('Repair'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Repair'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();

      expect(
        fakeReg.registeredIds,
        contains('{11111111-2222-3333-4444-555555555555}'),
      );
      expect(find.byType(InfoBar), findsOneWidget);
      final infoBar = tester.widget<InfoBar>(find.byType(InfoBar));
      expect(infoBar.severity, equals(InfoBarSeverity.warning));
      expect(
        (infoBar.title as Text).data,
        contains('Windows Audio service could not restart automatically'),
      );
      expect(tester.takeException(), isNull);

      await tester.pump(const Duration(seconds: 4));
      await tester.pumpAndSettle();
    });
  });

  group('v2.1.5 Native C++ & Installer Source Contracts', () {
    test('apo_registry.cpp enforces KEY_QUERY_VALUE, 5 modes, fail-closed ACL, and clean shutdown', () {
      final src = File('windows/runner/apo_registry.cpp').readAsStringSync();
      expect(src, contains('KEY_SET_VALUE | KEY_QUERY_VALUE'));
      expect(src, contains('{C18E2F7E-933D-4965-B7D1-1EEF228D2AF3}'));
      expect(src, contains('{4780004E-7133-41D8-8C74-660DADD2C0EE}'));
      expect(src, contains('{B26FEB0D-EC94-477C-9494-D1AB8E753F6E}'));
      expect(src, contains('{98951333-B9CD-48B1-A0A3-FF40682D73F7}'));
      expect(src, contains('{9CF2A70B-F377-403B-BD6B-360863E0355C}'));
      expect(src, contains('RewriteKeyAcl(endpointPath'));
      expect(src, contains('AppendValidOemClsids'));
      expect(src, contains('ClearLegacyChildApoKeys'));
      expect(src, contains('ShutdownApoRegistryChannel'));
    });

    test('ViPER4WindowsAPO implements IAudioSystemEffects2::GetEffectsList without global child fallback', () {
      final hdr =
          File('../ViPER4WindowsAPO/ViPER4WindowsAPO.h').readAsStringSync();
      final cpp =
          File('../ViPER4WindowsAPO/ViPER4WindowsAPO.cpp').readAsStringSync();
      expect(hdr, contains('public IAudioSystemEffects2'));
      expect(hdr, contains('COM_INTERFACE_ENTRY(IAudioSystemEffects2)'));
      expect(hdr, contains('STDMETHOD(GetEffectsList)'));
      expect(cpp, contains('CViPER4WindowsMFX::GetEffectsList'));
      expect(cpp, contains('AUDIO_EFFECT_TYPE_EQUALIZER'));
      expect(cpp, contains('cbDataSize == sizeof(APOInitSystemEffects3)'));
      expect(cpp, isNot(contains('queryChildClsid(L"OriginalCompMFX")')));
      expect(cpp, isNot(contains('queryChildClsid(L"OriginalSFX")')));
    });

    test('Installer version is 2.1.5 and token-filters multi-sz values on uninstall', () {
      final iss = File('../Installer/ViPER4Windows.iss').readAsStringSync();
      expect(iss, contains('#define MyAppVersion "2.1.5"'));
      expect(iss, contains('function FilterTokensExcludingViper'));
      expect(iss, isNot(contains("StringChangeEx(OrigVal, '|', #0, True)")));
    });
  });
}
