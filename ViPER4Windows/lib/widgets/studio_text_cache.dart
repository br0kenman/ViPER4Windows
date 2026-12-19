import 'dart:collection';
import 'package:fluent_ui/fluent_ui.dart';

/// Bounded, color-keyed [TextPainter] cache for 60 fps real-time studio meters
/// and EQ canvases.
///
/// Prevents native Skia `Paragraph` allocation churn and memory leaks when
/// painting static ruler ticks (`0`, `-6`, `-12`, `1k`, `C4`, etc.) while
/// deterministically calling `TextPainter.dispose()` on eviction or clear.
abstract final class StudioTextCache {
  static const int maxEntries = 192;

  static final LinkedHashMap<String, TextPainter> _cache =
      LinkedHashMap<String, TextPainter>();

  static int get length => _cache.length;

  static TextPainter get(
    String text,
    TextStyle style, {
    TextAlign textAlign = TextAlign.left,
  }) {
    final colorArgb = style.color?.toARGB32() ?? 0;
    final sizeTenths = ((style.fontSize ?? 10.0) * 10.0).round();
    final weightVal = style.fontWeight?.value ?? FontWeight.normal.value;
    final family = style.fontFamily ?? '';
    final key = '$text|$colorArgb|$sizeTenths|$weightVal|$family|${textAlign.index}';

    final existing = _cache.remove(key);
    if (existing != null) {
      // Refresh LRU order.
      _cache[key] = existing;
      return existing;
    }

    while (_cache.length >= maxEntries) {
      final oldestKey = _cache.keys.first;
      final removed = _cache.remove(oldestKey);
      removed?.dispose();
    }

    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textAlign: textAlign,
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    _cache[key] = tp;
    return tp;
  }

  static void clear() {
    for (final tp in _cache.values) {
      tp.dispose();
    }
    _cache.clear();
  }
}
