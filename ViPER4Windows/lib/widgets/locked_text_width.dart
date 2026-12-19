import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';

/// Reserves at least the exact maximum rendered width across [sizerSamples]
/// using [TextPainter] (honoring the active [TextScaler], OS Bold Text
/// accessibility, [Locale], and font metrics: including Consolas, Inter, and
/// Flutter test Ahem) without inserting duplicate `Text` widgets into the
/// widget or semantics tree.
///
/// Guarantees `0.0px` horizontal layout shift for every rendered value whose
/// width is `<= max(sizerSamples)`, while gracefully expanding instead of
/// silently clipping if an unexpected/localized string exceeds [sizerSamples]
/// (unless [lockMaxWidth] is explicitly set to `true`).
class LockedTextWidth extends StatelessWidget {
  final List<String> sizerSamples;
  final TextStyle style;
  final AlignmentGeometry alignment;
  final double minWidth;
  final bool lockMaxWidth;
  final Widget child;

  const LockedTextWidth({
    super.key,
    required this.sizerSamples,
    required this.style,
    required this.child,
    this.alignment = Alignment.center,
    this.minWidth = 0.0,
    this.lockMaxWidth = false,
  });

  static final Map<String, double> _widthCache = <String, double>{};
  static const int _maxCacheEntries = 256;

  @visibleForTesting
  static int get debugCacheSize => _widthCache.length;

  @visibleForTesting
  static void debugClearCache() => _widthCache.clear();

  static double measureMaxWidth(
    BuildContext context,
    List<String> samples,
    TextStyle style,
  ) {
    final boldText = MediaQuery.boldTextOf(context);
    TextStyle effectiveStyle = DefaultTextStyle.of(context).style.merge(style);
    if (boldText) {
      effectiveStyle = effectiveStyle.merge(
        const TextStyle(fontWeight: FontWeight.bold),
      );
    }
    final textScaler = MediaQuery.textScalerOf(context);
    final dir = Directionality.of(context);
    final locale = Localizations.maybeLocaleOf(context);
    final baseFontSize = effectiveStyle.fontSize ?? 14.0;
    final scaledSize = textScaler.scale(baseFontSize);
    final featuresKey = effectiveStyle.fontFeatures
            ?.map((f) => '${f.feature}:${f.value}')
            .join(',') ??
        '';
    final variationsKey = effectiveStyle.fontVariations
            ?.map((v) => '${v.axis}:${v.value}')
            .join(',') ??
        '';
    final fallbackKey = effectiveStyle.fontFamilyFallback?.join(',') ?? '';

    final key =
        '${samples.join('\x00')}|${effectiveStyle.fontFamily}|$fallbackKey|$baseFontSize|$scaledSize|${effectiveStyle.fontWeight?.value}|$boldText|${effectiveStyle.letterSpacing}|${effectiveStyle.wordSpacing}|${effectiveStyle.fontStyle?.name}|$featuresKey|$variationsKey|${locale?.toLanguageTag()}|${dir.name}';
    final cached = _widthCache[key];
    if (cached != null) return cached;

    double maxW = 0.0;
    for (final sample in samples) {
      final tp = TextPainter(
        text: TextSpan(text: sample, style: effectiveStyle),
        maxLines: 1,
        textDirection: dir,
        textScaler: textScaler,
        locale: locale,
      )..layout();
      if (tp.width > maxW) maxW = tp.width;
      tp.dispose();
    }
    final result = maxW.ceilToDouble();
    if (_widthCache.length >= _maxCacheEntries) {
      _widthCache.clear();
    }
    _widthCache[key] = result;
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final w = math.max(
      minWidth,
      measureMaxWidth(context, sizerSamples, style),
    );
    if (lockMaxWidth) {
      return SizedBox(
        width: w,
        child: Align(
          alignment: alignment,
          widthFactor: null,
          heightFactor: 1.0,
          child: child,
        ),
      );
    }
    return ConstrainedBox(
      constraints: BoxConstraints(minWidth: w),
      child: Align(
        alignment: alignment,
        widthFactor: 1.0,
        heightFactor: 1.0,
        child: child,
      ),
    );
  }
}
