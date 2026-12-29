import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/theme/theme_controller.dart';

abstract final class AppColors {
  static ViperTheme get _theme => ThemeController.instance.current;

  static bool get isStudio => _theme.isStudio;
  static bool get isOled => _theme.isOled;
  static bool get noGradients => _theme.noGradients;

  static Color get background => _theme.background;
  static Color get panelBackground => _theme.panelBackground;
  static Color get buttonNormal => _theme.buttonNormal;
  static Color get buttonActive => _theme.buttonActive;
  static Color get accent => _theme.accent;
  static Color get accentSoft => _theme.accentSoft;
  static Color get rtaBar => _theme.rtaBar;
  static Color get cardBackground => _theme.cardBackground;
  static Color get surfaceElevated => _theme.surfaceElevated;
  static Color get cardBorder => _theme.cardBorder;
  static Color get divider => _theme.divider;
  static Color get subtitleText => _theme.subtitleText;
  static Color get disabledText => _theme.disabledText;
  static Color get enabledText => _theme.enabledText;

  static Color get hairline => _theme.noGradients
      ? _theme.cardBorder
      : (_theme.isStudio
            ? _theme.cardBorder
            : Color.lerp(_theme.cardBorder, Colors.white, 0.14)!);
  static Color get hairlineHover => _theme.noGradients
      ? _theme.accent
      : (_theme.isStudio
            ? Color.lerp(_theme.cardBorder, Colors.white, 0.24)!
            : Color.lerp(_theme.cardBorder, Colors.white, 0.34)!);
  static Color get recessedSurface => _theme.recessedSurface;
  static Color get surfaceHover => _theme.noGradients
      ? _theme.buttonActive
      : Color.lerp(
          _theme.recessedSurface,
          Colors.white,
          _theme.isStudio ? 0.08 : 0.10,
        )!;
  static Color get meterWell => _theme.meterWell;

  static Color get knobBody => _theme.knobBody;
  static Color get knobBezel => _theme.knobBezel;
  static Color get knobTrack => Colors.white.withValues(alpha: 0.18);
  static Color get crtBg => _theme.crtBg;
  static Color get crtGrid => _theme.crtGrid;
  static Color get bevelTop => _theme.noGradients
      ? Colors.transparent
      : Colors.white.withValues(alpha: _theme.isStudio ? 0.08 : 0.05);
  static Color get vuCream => const Color(0xFFE8DEC6);
  static Color get vuAmber => const Color(0xFFFF8C00);

  /// Exact WCAG 2.1 luminance crossover (`sqrt(1.05 * 0.05) - 0.05 ~= 0.1791`),
  /// guaranteeing >= 4.58:1 contrast on every accent fill.
  static Color get onAccent =>
      _theme.accent.computeLuminance() > 0.1791 ? Colors.black : Colors.white;

  /// High-legibility accent color for text and numeric readouts on dark surfaces.
  static Color get accentText =>
      _theme.accentTextOverride ??
      (_theme.accent.computeLuminance() < 0.28
          ? Color.lerp(_theme.accent, Colors.white, 0.42)!
          : _theme.accent);

  /// WCAG AA (>= 4.5:1) semantic text and status colors adapting to both
  /// dark console and light/pastel surfaces.
  static bool get _isLightSurface =>
      _theme.cardBackground.computeLuminance() > 0.35;
  static Color get success =>
      _isLightSurface ? const Color(0xFF146C34) : const Color(0xFF4ADE80);
  static Color get warning =>
      _isLightSurface ? const Color(0xFF9A4307) : const Color(0xFFFBBF24);
  static Color get danger =>
      _isLightSurface ? const Color(0xFFB91C1C) : const Color(0xFFFF9999);

  /// Saturated LED meter bar colors (non-text indicators).
  static Color get meterGreen => const Color(0xFF22C55E);
  static Color get meterAmber => const Color(0xFFF59E0B);
  static Color get meterRed => const Color(0xFFEF4444);

  /// Formats any opaque [Color] as uppercase `#RRGGBB` for dynamic UI labels.
  static String toHexRgb(Color c) {
    final rgb = c.toARGB32() & 0xFFFFFF;
    return '#${rgb.toRadixString(16).toUpperCase().padLeft(6, '0')}';
  }
}
