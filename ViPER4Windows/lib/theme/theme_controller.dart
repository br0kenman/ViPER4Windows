import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/settings_service.dart';

final _log = AppLogger('Theme');

/// Curated Pro-Audio Studio Console and pure-black (#000000) OLED themes with
/// calibrated surface hierarchy and WCAG 2.1 AA text legibility (>= 4.5:1)
/// across every elevation layer.
class ViperTheme {
  final String id;
  final String name;
  final String accentHex;
  final bool isStudio;

  final Color background;
  final Color recessedSurface;
  final Color meterWell;
  final Color panelBackground;
  final Color cardBackground;
  final Color surfaceElevated;
  final Color cardBorder;
  final Color divider;
  final Color buttonNormal;
  final Color buttonActive;
  final Color accent;
  final Color accentSoft;
  final Color rtaBar;
  final Color enabledText;
  final Color subtitleText;
  final Color disabledText;
  final Color knobBody;
  final Color knobBezel;
  final Color crtBg;
  final Color crtGrid;

  bool get isOled => !isStudio;

  const ViperTheme({
    required this.id,
    required this.name,
    required this.accentHex,
    required this.isStudio,
    required this.background,
    required this.recessedSurface,
    required this.meterWell,
    required this.panelBackground,
    required this.cardBackground,
    required this.surfaceElevated,
    required this.cardBorder,
    required this.divider,
    required this.buttonNormal,
    required this.buttonActive,
    required this.accent,
    required this.accentSoft,
    required this.rtaBar,
    required this.enabledText,
    required this.subtitleText,
    required this.disabledText,
    this.knobBody = const Color(0xFF23262F),
    this.knobBezel = const Color(0xFF565E70),
    this.crtBg = const Color(0xFF080A0E),
    this.crtGrid = const Color(0xFF252D3B),
  });

  const ViperTheme.studio({
    required this.id,
    required this.name,
    required this.accentHex,
    required this.accent,
    required this.accentSoft,
    this.background = const Color(0xFF16171B),
    this.recessedSurface = const Color(0xFF0B0C0F),
    this.meterWell = const Color(0xFF000000),
    this.panelBackground = const Color(0xFF1D1F25),
    this.cardBackground = const Color(0xFF22252D),
    this.surfaceElevated = const Color(0xFF2B2F3A),
    this.cardBorder = const Color(0xFF4A5162),
    this.divider = const Color(0xFF343946),
    this.buttonNormal = const Color(0xFF262A33),
    this.buttonActive = const Color(0xFF333845),
    this.rtaBar = const Color(0xFFE2E8F0),
    this.enabledText = const Color(0xFFF3F4F6),
    this.subtitleText = const Color(0xFFB7BECD),
    this.disabledText = const Color(0xFF9CA4B8),
    this.knobBody = const Color(0xFF23262F),
    this.knobBezel = const Color(0xFF5A6275),
    this.crtBg = const Color(0xFF080A0E),
    this.crtGrid = const Color(0xFF252D3B),
  }) : isStudio = true;

  const ViperTheme.oled({
    required this.id,
    required this.name,
    required this.accentHex,
    required this.accent,
    required this.accentSoft,
    this.background = const Color(0xFF000000),
    this.recessedSurface = const Color(0xFF000000),
    this.meterWell = const Color(0xFF000000),
    this.panelBackground = const Color(0xFF050505),
    this.cardBackground = const Color(0xFF0A0A0A),
    this.surfaceElevated = const Color(0xFF131317),
    this.cardBorder = const Color(0xFF3A3A44),
    this.divider = const Color(0xFF26262E),
    this.buttonNormal = const Color(0xFF121215),
    this.buttonActive = const Color(0xFF1F1F26),
    this.rtaBar = const Color(0xFFFFFFFF),
    this.enabledText = const Color(0xFFFAFAFA),
    this.subtitleText = const Color(0xFFC0C0CA),
    this.disabledText = const Color(0xFF9494A3),
    this.knobBody = const Color(0xFF16161B),
    this.knobBezel = const Color(0xFF444452),
    this.crtBg = const Color(0xFF000000),
    this.crtGrid = const Color(0xFF22222C),
  }) : isStudio = false;

  /// Curated 8-theme studio palette (4 Hardware Console + 4 Pure OLED).
  static const List<ViperTheme> themes = [
    ViperTheme.studio(
      id: 'studioConsole',
      name: 'Studio Console',
      accentHex: '#F5A623',
      accent: Color(0xFFF5A623),
      accentSoft: Color(0xFFFBBF49),
    ),
    ViperTheme.studio(
      id: 'consoleSteel',
      name: 'Console Brushed Steel',
      accentHex: '#F5B027',
      accent: Color(0xFFF5B027),
      accentSoft: Color(0xFFFCD36B),
      background: Color(0xFF151C22),
      recessedSurface: Color(0xFF0A1015),
      meterWell: Color(0xFF000000),
      panelBackground: Color(0xFF1E2830),
      cardBackground: Color(0xFF25313B),
      surfaceElevated: Color(0xFF2F3E4B),
      cardBorder: Color(0xFF52687B),
      divider: Color(0xFF384A58),
      buttonNormal: Color(0xFF283540),
      buttonActive: Color(0xFF354654),
      enabledText: Color(0xFFF1F5F9),
      subtitleText: Color(0xFFBAC9D6),
      disabledText: Color(0xFFA0B3C2),
      knobBody: Color(0xFF293641),
      knobBezel: Color(0xFF667F94),
      crtBg: Color(0xFF07151C),
      crtGrid: Color(0xFF1B3F4F),
    ),
    ViperTheme.studio(
      id: 'studioAmberGraphite',
      name: 'Studio Amber Graphite',
      accentHex: '#FFAE00',
      accent: Color(0xFFFFAE00),
      accentSoft: Color(0xFFFFCB57),
      background: Color(0xFF1C1C1C),
      recessedSurface: Color(0xFF101010),
      meterWell: Color(0xFF000000),
      panelBackground: Color(0xFF242424),
      cardBackground: Color(0xFF2B2B2B),
      surfaceElevated: Color(0xFF353535),
      cardBorder: Color(0xFF585858),
      divider: Color(0xFF3E3E3E),
      buttonNormal: Color(0xFF303030),
      buttonActive: Color(0xFF404040),
      enabledText: Color(0xFFF5F5F5),
      subtitleText: Color(0xFFC2C2C2),
      disabledText: Color(0xFFAEAEAE),
      knobBody: Color(0xFF2B2B2B),
      knobBezel: Color(0xFF686868),
      crtBg: Color(0xFF101010),
      crtGrid: Color(0xFF303030),
    ),
    ViperTheme.studio(
      id: 'studioWarmTitanium',
      name: 'Studio Warm Titanium',
      accentHex: '#E8C56A',
      accent: Color(0xFFE8C56A),
      accentSoft: Color(0xFFF5DD9B),
      background: Color(0xFF181613),
      recessedSurface: Color(0xFF0D0C0A),
      meterWell: Color(0xFF000000),
      panelBackground: Color(0xFF221F1B),
      cardBackground: Color(0xFF292520),
      surfaceElevated: Color(0xFF342F28),
      cardBorder: Color(0xFF5A5144),
      divider: Color(0xFF403930),
      buttonNormal: Color(0xFF2E2923),
      buttonActive: Color(0xFF3D372E),
      enabledText: Color(0xFFF6F3ED),
      subtitleText: Color(0xFFC8C0B2),
      disabledText: Color(0xFFA89F92),
      knobBody: Color(0xFF2D2923),
      knobBezel: Color(0xFF6E6455),
      crtBg: Color(0xFF0C0A08),
      crtGrid: Color(0xFF332C22),
    ),
    ViperTheme.oled(
      id: 'bloodRed',
      name: 'Blood Red',
      accentHex: '#FF0000',
      accent: Color(0xFFFF0000),
      accentSoft: Color(0xFFFF6666),
      panelBackground: Color(0xFF050202),
      cardBackground: Color(0xFF0A0505),
      surfaceElevated: Color(0xFF160B0B),
      cardBorder: Color(0xFF4D2424),
      divider: Color(0xFF331818),
      buttonNormal: Color(0xFF140909),
      buttonActive: Color(0xFF261212),
      subtitleText: Color(0xFFC9B8B8),
      disabledText: Color(0xFFA89292),
    ),
    ViperTheme.oled(
      id: 'oledWhite',
      name: 'Pure OLED White',
      accentHex: '#FFFFFF',
      accent: Color(0xFFFFFFFF),
      accentSoft: Color(0xFFE4E4E7),
      cardBorder: Color(0xFF404046),
      buttonNormal: Color(0xFF111111),
      buttonActive: Color(0xFF1F1F22),
    ),
    ViperTheme.oled(
      id: 'electricCyan',
      name: 'Electric Cyan',
      accentHex: '#00E5FF',
      accent: Color(0xFF00E5FF),
      accentSoft: Color(0xFF67F3FF),
      cardBorder: Color(0xFF1E4952),
    ),
    ViperTheme.oled(
      id: 'solarAmber',
      name: 'Solar Amber',
      accentHex: '#FF9500',
      accent: Color(0xFFFF9500),
      accentSoft: Color(0xFFFFB74D),
      cardBorder: Color(0xFF523914),
    ),
  ];

  static ViperTheme? _exactById(String id) {
    for (final theme in themes) {
      if (theme.id == id) return theme;
    }
    return null;
  }

  /// Maps retired theme IDs cleanly onto the closest curated theme so saved
  /// `settings.json` profiles never break across upgrades.
  static const Map<String, String> _retiredThemeToCanonicalId = {
    'studioGraphite': 'studioConsole',
    'studioCobalt': 'consoleSteel',
    'studioTitanium': 'studioWarmTitanium',
    'obsidianViolet': 'oledWhite',
    'crimsonEmber': 'bloodRed',
    'frostIce': 'electricCyan',
    'matrixEmerald': 'electricCyan',
    'acidLime': 'solarAmber',
    'studioGold': 'solarAmber',
    'cyberMagenta': 'bloodRed',
    'ultraviolet': 'oledWhite',
    'cobaltPulse': 'electricCyan',
    'dspClassic': 'electricCyan',
    'mintTeal': 'electricCyan',
    'infernoOrange': 'solarAmber',
    'roseNeon': 'bloodRed',
    'scarletNoir': 'bloodRed',
    'silverTitanium': 'oledWhite',
    'graphiteMono': 'oledWhite',
  };

  /// Exact 32-bit FNV-1a hash of earlier renamed legacy theme IDs.
  static const Map<int, String> _legacyThemeHashToCanonicalId = {
    0x55D3FF04: 'consoleSteel',
    0xC897C5C9: 'studioWarmTitanium',
    0x55D2D2BA: 'studioAmberGraphite',
    0xB8A818FF: 'electricCyan',
    0xA494AB26: 'studioConsole',
    0x0DC34DE1: 'consoleSteel',
    0x2E1C5119: 'studioWarmTitanium',
  };

  static int _fnv1a32(String s) {
    int h = 0x811C9DC5;
    for (int i = 0; i < s.length; i++) {
      h ^= s.codeUnitAt(i);
      h = (h * 0x01000193) & 0xFFFFFFFF;
    }
    return h;
  }

  static ViperTheme? byId(String id) {
    final direct = _exactById(id);
    if (direct != null) return direct;
    final retired = _retiredThemeToCanonicalId[id];
    if (retired != null) return _exactById(retired);
    final migratedId = _legacyThemeHashToCanonicalId[_fnv1a32(id)];
    if (migratedId != null) return _exactById(migratedId);
    return null;
  }
}

class ThemeController extends ChangeNotifier {
  ThemeController._();

  static final ThemeController instance = ThemeController._();

  static const String settingsKey = 'themeId';

  SettingsService? _settings;
  ViperTheme _current = ViperTheme.themes.first;

  ViperTheme get current => _current;

  Future<void> init(SettingsService settings) async {
    _settings = settings;
    try {
      final data = await settings.load();
      final id = data?[settingsKey];
      if (id is String) {
        final theme = ViperTheme.byId(id);
        if (theme != null) {
          final changed = !identical(theme, _current);
          _current = theme;
          if (theme.id != id) {
            settings.syncCanonicalAuxKeys({settingsKey: theme.id});
          }
          if (changed) notifyListeners();
          _log.info('Theme loaded: ${theme.name}');
        } else {
          _log.warning('Unknown themeId "$id", using default');
        }
      }
    } catch (e) {
      _log.error('Theme load failed: $e');
    }
  }

  Future<void> setTheme(String id) async {
    final theme = ViperTheme.byId(id);
    if (theme == null || identical(theme, _current)) return;
    _current = theme;
    _log.info('Theme changed: ${theme.name}');
    notifyListeners();
    await _persist(theme.id);
  }

  Future<void> _persist(String id) async {
    final settings = _settings;
    if (settings == null) return;
    await settings.patch({settingsKey: id});
  }

  @visibleForTesting
  void resetForTest({SettingsService? settings, String? themeId}) {
    _settings = settings ?? ThemeAwareSettingsService.inMemory();
    _current = (themeId != null ? ViperTheme.byId(themeId) : null) ??
        ViperTheme.themes.first;
    notifyListeners();
  }
}

/// Propagates [ThemeController] updates down the widget tree without keying or
/// unmounting stateful workspaces (prevents form/editor state loss on switch).
class ViperThemeScope extends InheritedNotifier<ThemeController> {
  const ViperThemeScope({
    super.key,
    required ThemeController controller,
    required super.child,
  }) : super(notifier: controller);

  static ThemeController of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<ViperThemeScope>();
    return scope?.notifier ?? ThemeController.instance;
  }
}

/// SettingsService that preserves auxiliary top-level keys (`themeId`, `viz*`,
/// `miniPane*`, `stereo*`, `spectrum*`, `vu*`, `wave*`) across full-map saves
/// from `ViperState.saveSettings()`.
class ThemeAwareSettingsService extends SettingsService {
  ThemeAwareSettingsService({super.customPath, super.inMemory});

  ThemeAwareSettingsService.inMemory([Map<String, dynamic>? initial])
      : super.inMemory(initial) {
    if (initial != null) {
      rememberAuxKeys(initial);
    }
  }

  final Map<String, dynamic> _preservedAuxKeys = {};
  int _pendingPatches = 0;

  static bool _isAuxKey(String key) =>
      key == ThemeController.settingsKey ||
      key.startsWith('viz') ||
      key.startsWith('miniPane') ||
      key.startsWith('stereo') ||
      key.startsWith('spectrum') ||
      key.startsWith('vu') ||
      key.startsWith('wave');

  static bool _isLegacyDeprecatedAuxKey(String key) =>
      key == 'vizMiniDockTab' ||
      key == 'vizStickEdge' ||
      key == 'vizStickHeight' ||
      key == 'waveShowTimeCode' ||
      (key.startsWith('viz') &&
          ((key.endsWith('DockTab') &&
                  key != 'vizCompactDockTab' &&
                  key != 'vizStripDockTab') ||
              (key.endsWith('Genre') && key != 'vizStripGenre')));

  static dynamic _normalizeAuxValue(String key, dynamic value) {
    if (key == ThemeController.settingsKey && value is String) {
      return ViperTheme.byId(value)?.id ?? value;
    }
    return value;
  }

  @override
  Future<Map<String, dynamic>?> load() async {
    final data = await super.load();
    if (data != null) {
      for (final entry in data.entries) {
        if (_isAuxKey(entry.key) && !_isLegacyDeprecatedAuxKey(entry.key)) {
          final normalized = _normalizeAuxValue(entry.key, entry.value);
          if (_pendingPatches > 0) {
            _preservedAuxKeys.putIfAbsent(entry.key, () => normalized);
          } else {
            _preservedAuxKeys[entry.key] = normalized;
          }
        }
      }
    }
    return data;
  }

  @override
  void syncCanonicalAuxKeys(Map<String, dynamic> canonical) {
    _preservedAuxKeys.removeWhere((k, _) => _isLegacyDeprecatedAuxKey(k));
    rememberAuxKeys(canonical);
  }

  @override
  Future<void> patch(Map<String, dynamic> updates) {
    rememberAuxKeys(updates);
    _pendingPatches++;
    return super.patch(updates).whenComplete(() => _pendingPatches--);
  }

  @override
  void patchSync(Map<String, dynamic> updates) {
    rememberAuxKeys(updates);
    super.patchSync(updates);
  }

  void rememberAuxKeys(Map<String, dynamic> updates) {
    for (final entry in updates.entries) {
      if (_isAuxKey(entry.key) && !_isLegacyDeprecatedAuxKey(entry.key)) {
        _preservedAuxKeys[entry.key] = _normalizeAuxValue(
          entry.key,
          entry.value,
        );
      }
    }
  }

  @override
  Future<void> save(Map<String, dynamic> data) async {
    final merged = _mergeAux(data);
    return super.save(merged);
  }

  @override
  void saveSync(Map<String, dynamic> data) {
    final merged = _mergeAux(data);
    super.saveSync(merged);
  }

  Map<String, dynamic> _mergeAux(Map<String, dynamic> data) {
    final out = <String, dynamic>{..._preservedAuxKeys, ...data};
    out.removeWhere((k, _) => _isLegacyDeprecatedAuxKey(k));
    final rawThemeId =
        data[ThemeController.settingsKey] ??
        _preservedAuxKeys[ThemeController.settingsKey] ??
        ThemeController.instance.current.id;
    out[ThemeController.settingsKey] = _normalizeAuxValue(
      ThemeController.settingsKey,
      rawThemeId,
    );
    for (final entry in out.entries) {
      if (_isAuxKey(entry.key) && !_isLegacyDeprecatedAuxKey(entry.key)) {
        _preservedAuxKeys[entry.key] = entry.value;
      }
    }
    return out;
  }
}
