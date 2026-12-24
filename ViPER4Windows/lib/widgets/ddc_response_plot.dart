import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/utils/db_format.dart';
import 'package:viper4windows/widgets/studio_text_cache.dart';

enum ResponsePlotMode { magnitude, phase, groupDelay }

/// Reusable Pro-Audio Studio log-frequency (20 Hz – 20 kHz) graph plotting
/// Magnitude Response (dB), Phase Response (deg), and Shpak Group Delay (ms),
/// with optional target/overlay curves and live mouse-hover cursor readout.
class DdcResponsePlot extends StatefulWidget {
  final List<double> freqsHz;
  final List<double> magnitudeDb;
  final List<double> phaseDeg;
  final List<double> groupDelayMs;
  final ResponsePlotMode mode;
  final double height;
  final List<({double freqHz, double db})>? overlayTarget;
  final Color? curveColor;
  final String? overlayLabel;

  const DdcResponsePlot({
    super.key,
    required this.freqsHz,
    required this.magnitudeDb,
    required this.phaseDeg,
    required this.groupDelayMs,
    this.mode = ResponsePlotMode.magnitude,
    this.height = 160.0,
    this.overlayTarget,
    this.curveColor,
    this.overlayLabel,
  });

  @override
  State<DdcResponsePlot> createState() => _DdcResponsePlotState();
}

class _DdcResponsePlotState extends State<DdcResponsePlot> {
  Offset? _hover;

  @override
  Widget build(BuildContext context) {
    final activeCol = widget.curveColor ??
        switch (widget.mode) {
          ResponsePlotMode.magnitude => AppColors.accent,
          ResponsePlotMode.phase => const Color(0xFF38BDF8),
          ResponsePlotMode.groupDelay => const Color(0xFFF59E0B),
        };

    return Container(
      height: widget.height,
      decoration: BoxDecoration(
        color: AppColors.meterWell,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.hairline),
      ),
      child: MouseRegion(
        onHover: (e) => setState(() => _hover = e.localPosition),
        onExit: (_) => setState(() => _hover = null),
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _DdcResponsePainter(
              freqsHz: widget.freqsHz,
              magnitudeDb: widget.magnitudeDb,
              phaseDeg: widget.phaseDeg,
              groupDelayMs: widget.groupDelayMs,
              mode: widget.mode,
              curveColor: activeCol,
              overlayTarget: widget.overlayTarget,
              overlayLabel: widget.overlayLabel,
              hover: _hover,
            ),
            size: Size.infinite,
          ),
        ),
      ),
    );
  }
}

class _DdcResponsePainter extends CustomPainter {
  final List<double> freqsHz;
  final List<double> magnitudeDb;
  final List<double> phaseDeg;
  final List<double> groupDelayMs;
  final ResponsePlotMode mode;
  final Color curveColor;
  final List<({double freqHz, double db})>? overlayTarget;
  final String? overlayLabel;
  final Offset? hover;

  const _DdcResponsePainter({
    required this.freqsHz,
    required this.magnitudeDb,
    required this.phaseDeg,
    required this.groupDelayMs,
    required this.mode,
    required this.curveColor,
    this.overlayTarget,
    this.overlayLabel,
    this.hover,
  });

  static void _drawCachedText(
    Canvas canvas,
    String text,
    TextStyle style,
    Offset Function(TextPainter tp) pos,
  ) {
    final tp = StudioTextCache.get(text, style);
    tp.paint(canvas, pos(tp));
  }

  static void _drawText(
    Canvas canvas,
    String text,
    TextStyle style,
    Offset Function(TextPainter tp) pos,
  ) {
    final tp = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
    )..layout();
    try {
      tp.paint(canvas, pos(tp));
    } finally {
      tp.dispose();
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    const double leftPad = 42.0;
    const double rightPad = 10.0;
    const double topPad = 12.0;
    const double bottomPad = 20.0;

    final double plotL = leftPad;
    final double plotR = math.max(plotL + 40.0, size.width - rightPad);
    final double plotT = topPad;
    final double plotB = math.max(plotT + 30.0, size.height - bottomPad);
    final double plotW = plotR - plotL;
    final double plotH = plotB - plotT;

    const double fMin = 20.0;
    const double fMax = 20000.0;
    final double logRatio = math.log(fMax / fMin);

    double freqToX(double f) {
      final t = (math.log(f.clamp(fMin, fMax) / fMin) / logRatio).clamp(0.0, 1.0);
      return plotL + t * plotW;
    }

    double xToFreq(double x) {
      final t = ((x - plotL) / plotW).clamp(0.0, 1.0);
      return fMin * math.exp(t * logRatio);
    }

    final List<double> values = switch (mode) {
      ResponsePlotMode.magnitude => magnitudeDb,
      ResponsePlotMode.phase => phaseDeg,
      ResponsePlotMode.groupDelay => groupDelayMs,
    };

    // Auto-scale Y bounds cleanly with nice studio round steps
    double yMin;
    double yMax;
    String unit;
    if (mode == ResponsePlotMode.magnitude) {
      double peakAbs = 12.0;
      for (final v in values) {
        if (v.isFinite && v.abs() > peakAbs) peakAbs = v.abs();
      }
      if (overlayTarget != null) {
        for (final pt in overlayTarget!) {
          if (pt.db.isFinite && pt.db.abs() > peakAbs) peakAbs = pt.db.abs();
        }
      }
      final span = peakAbs <= 12.0
          ? 12.0
          : (peakAbs <= 18.0 ? 18.0 : (peakAbs <= 24.0 ? 24.0 : 36.0));
      yMin = -span;
      yMax = span;
      unit = 'dB';
    } else if (mode == ResponsePlotMode.phase) {
      double maxAbs = 90.0;
      for (final v in values) {
        if (v.isFinite && v.abs() > maxAbs) maxAbs = v.abs();
      }
      final span = maxAbs <= 90.0
          ? 90.0
          : (maxAbs <= 180.0 ? 180.0 : ((maxAbs / 90.0).ceil() * 90.0));
      yMin = -span;
      yMax = span;
      unit = '°';
    } else {
      double lo = -1.0;
      double hi = 2.0;
      for (final v in values) {
        if (!v.isFinite) continue;
        if (v < lo) lo = v;
        if (v > hi) hi = v;
      }
      final pad = math.max(0.5, (hi - lo) * 0.15);
      yMin = (lo - pad).floorToDouble();
      yMax = (hi + pad).ceilToDouble();
      if (yMax - yMin < 2.0) {
        yMin = -1.0;
        yMax = 2.0;
      }
      unit = 'ms';
    }

    double valToY(double v) {
      final safe = v.isFinite ? v : 0.0;
      final norm = ((safe.clamp(yMin, yMax) - yMin) / math.max(1e-6, yMax - yMin));
      return plotB - norm * plotH;
    }

    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.07)
      ..strokeWidth = 0.7;
    final zeroPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.22)
      ..strokeWidth = 0.9;

    // Horizontal Y grid & labels (5 steps)
    const int ySteps = 4;
    for (int i = 0; i <= ySteps; i++) {
      final v = yMin + (yMax - yMin) * (i / ySteps);
      final y = valToY(v);
      final isZero = v.abs() < 1e-4;
      canvas.drawLine(Offset(plotL, y), Offset(plotR, y), isZero ? zeroPaint : gridPaint);
      final lbl = mode == ResponsePlotMode.groupDelay
          ? v.toStringAsFixed(1)
          : (v == 0 ? '0' : '${v > 0 ? "+" : ""}${v.round()}');
      _drawCachedText(
        canvas,
        lbl,
        TextStyle(
          fontFamily: 'Consolas',
          fontSize: 8.5,
          color: isZero
              ? Colors.white.withValues(alpha: 0.72)
              : Colors.white.withValues(alpha: 0.45),
        ),
        (tp) => Offset(plotL - tp.width - 5.0, y - tp.height * 0.5),
      );
    }
    // Always draw 0 reference line if inside [yMin, yMax]
    if (yMin < 0 && yMax > 0) {
      final zy = valToY(0.0);
      canvas.drawLine(Offset(plotL, zy), Offset(plotR, zy), zeroPaint);
    }

    // Vertical log frequency grid
    const gridFreqs = [20.0, 50.0, 100.0, 200.0, 500.0, 1000.0, 2000.0, 5000.0, 10000.0, 20000.0];
    double? lastLx;
    for (final hz in gridFreqs) {
      final x = freqToX(hz);
      canvas.drawLine(Offset(x, plotT), Offset(x, plotB), gridPaint);
      if (lastLx == null || (x - lastLx).abs() >= 28.0) {
        lastLx = x;
        final lbl = hz >= 1000 ? '${(hz / 1000).round()}k' : '${hz.round()}';
        _drawCachedText(
          canvas,
          lbl,
          TextStyle(
            fontFamily: 'Consolas',
            fontSize: 8.0,
            color: Colors.white.withValues(alpha: 0.45),
          ),
          (tp) => Offset((x - tp.width * 0.5).clamp(plotL, plotR - tp.width), plotB + 4.0),
        );
      }
    }

    canvas.save();
    canvas.clipRect(Rect.fromLTRB(plotL, plotT, plotR, plotB));

    // Optional target overlay curve (dashed cyan/gold in Magnitude mode)
    if (mode == ResponsePlotMode.magnitude &&
        overlayTarget != null &&
        overlayTarget!.length >= 2) {
      final tpPath = Path();
      bool started = false;
      for (final pt in overlayTarget!) {
        final x = freqToX(pt.freqHz);
        final y = valToY(pt.db);
        if (!started) {
          tpPath.moveTo(x, y);
          started = true;
        } else {
          tpPath.lineTo(x, y);
        }
      }
      canvas.drawPath(
        tpPath,
        Paint()
          ..color = const Color(0xFF94A3B8).withValues(alpha: 0.72)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.25,
      );
    }

    // Main transfer function curve
    if (freqsHz.length >= 2 && values.length == freqsHz.length) {
      final linePath = Path();
      final fillPath = Path();
      final baseY = (yMin <= 0 && yMax >= 0) ? valToY(0.0) : plotB;

      for (int i = 0; i < freqsHz.length; i++) {
        final x = freqToX(freqsHz[i]);
        final y = valToY(values[i]);
        if (i == 0) {
          linePath.moveTo(x, y);
          fillPath.moveTo(x, baseY);
          fillPath.lineTo(x, y);
        } else {
          linePath.lineTo(x, y);
          fillPath.lineTo(x, y);
        }
      }
      fillPath.lineTo(freqToX(freqsHz.last), baseY);
      fillPath.close();

      canvas.drawPath(
        fillPath,
        Paint()..color = curveColor.withValues(alpha: 0.16),
      );
      canvas.drawPath(
        linePath,
        Paint()
          ..color = curveColor.withValues(alpha: 0.28)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4.0
          ..strokeJoin = StrokeJoin.round,
      );
      canvas.drawPath(
        linePath,
        Paint()
          ..color = curveColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.75
          ..strokeJoin = StrokeJoin.round,
      );
    }

    canvas.restore();

    // Unit badge top-left
    _drawCachedText(
      canvas,
      unit,
      TextStyle(
        fontFamily: 'Consolas',
        fontSize: 8.5,
        fontWeight: FontWeight.w700,
        color: curveColor.withValues(alpha: 0.85),
      ),
      (tp) => Offset(6.0, plotT - 2.0),
    );

    // Interactive hover readout across Magnitude / Phase / Group Delay simultaneously
    if (hover != null &&
        hover!.dx >= plotL &&
        hover!.dx <= plotR &&
        hover!.dy >= plotT &&
        hover!.dy <= plotB &&
        freqsHz.length >= 2 &&
        values.length == freqsHz.length) {
      final hx = hover!.dx;
      final hz = xToFreq(hx);
      // Binary search nearest frequency index (handles any IR sample rate / grid span)
      int lo = 0, hi = freqsHz.length - 1;
      while (hi - lo > 1) {
        final mid = (lo + hi) >> 1;
        if (freqsHz[mid] <= hz) {
          lo = mid;
        } else {
          hi = mid;
        }
      }
      final idx = ((hz - freqsHz[lo]).abs() <= (freqsHz[hi] - hz).abs()) ? lo : hi;
      final val = values[idx];
      final vy = valToY(val);

      canvas.drawLine(
        Offset(hx, plotT),
        Offset(hx, plotB),
        Paint()
          ..color = Colors.white.withValues(alpha: 0.28)
          ..strokeWidth = 0.8,
      );
      canvas.drawCircle(Offset(hx, vy), 3.4, Paint()..color = curveColor);
      canvas.drawCircle(
        Offset(hx, vy),
        3.4,
        Paint()
          ..color = Colors.white
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.0,
      );

      final hzStr = hz >= 1000
          ? '${(hz / 1000).toStringAsFixed(2)} kHz'
          : '${hz.toStringAsFixed(0)} Hz';
      final magStr = idx < magnitudeDb.length
          ? formatSignedDb(magnitudeDb[idx])
          : '';
      final phStr = idx < phaseDeg.length
          ? '${phaseDeg[idx].toStringAsFixed(1)}°'
          : '';
      final gdStr = idx < groupDelayMs.length
          ? '${groupDelayMs[idx].toStringAsFixed(2)} ms'
          : '';
      final readout = '$hzStr  •  $magStr  •  $phStr  •  GD $gdStr';

      _drawText(
        canvas,
        readout,
        const TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.0,
          fontWeight: FontWeight.w600,
          color: Color(0xFFF8FAFC),
        ),
        (tp) {
          final bx = (hx + 10.0 + tp.width + 12.0 > plotR)
              ? (hx - tp.width - 18.0).clamp(plotL + 4.0, plotR - tp.width - 8.0)
              : (hx + 10.0);
          final by = (plotT + 4.0);
          final rr = RRect.fromRectAndRadius(
            Rect.fromLTWH(bx - 5.0, by - 2.0, tp.width + 10.0, tp.height + 5.0),
            const Radius.circular(4),
          );
          canvas.drawRRect(rr, Paint()..color = const Color(0xEE080A0F));
          canvas.drawRRect(
            rr,
            Paint()
              ..color = curveColor.withValues(alpha: 0.55)
              ..style = PaintingStyle.stroke
              ..strokeWidth = 0.8,
          );
          return Offset(bx, by);
        },
      );
    }
  }

  @override
  bool shouldRepaint(covariant _DdcResponsePainter old) =>
      old.freqsHz != freqsHz ||
      old.magnitudeDb != magnitudeDb ||
      old.phaseDeg != phaseDeg ||
      old.groupDelayMs != groupDelayMs ||
      old.mode != mode ||
      old.curveColor != curveColor ||
      old.overlayTarget != overlayTarget ||
      old.hover != hover;
}
