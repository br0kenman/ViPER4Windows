import 'dart:math' as math;

/// Formats a signed decibel value so zero is strictly neutral (`0.0 dB`),
/// eliminating both `+0.0 dB` and `-0.0 dB` across all gain/level readouts.
String formatSignedDb(
  double db, {
  int decimals = 1,
  String suffix = ' dB',
  double? floorInfinityDb,
}) {
  if (db == double.infinity) return '+∞$suffix';
  if (!db.isFinite) return '-∞$suffix';
  if (floorInfinityDb != null && db <= floorInfinityDb) {
    return '-∞$suffix';
  }
  final eps = 0.5 * math.pow(10.0, -decimals);
  if (db.abs() < eps) {
    return '${0.0.toStringAsFixed(decimals)}$suffix';
  }
  final prefix = db > 0.0 ? '+' : '';
  return '$prefix${db.toStringAsFixed(decimals)}$suffix';
}
