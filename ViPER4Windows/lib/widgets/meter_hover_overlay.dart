import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/widgets/visualizer_painters.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

enum MeterHoverKind { waveform, spectrum, spectrogram }

/// Interactive zero-`setState` hover crosshair overlay for Waveform (`dB` & `s`),
/// Spectrum (`dB | Hz | Note + Cents`), and Spectrogram (`Hz | Note | s`).
///
/// Wraps [child] in a [Stack] with [child] FIRST and the crosshair [CustomPaint]
/// SECOND inside [IgnorePointer], preserving existing painter tree invariants
/// and repainting ONLY the lightweight overlay layer on pointer movement.
class MeterHoverOverlay extends StatefulWidget {
  final Widget child;
  final MeterHoverKind kind;
  final bool enabled;

  // Waveform metadata
  final List<WaveSlice> waveHistory;
  final int maxWaveSlices;
  final double waveSpeed;
  final bool leftToRight;
  final bool dualLaneWave;
  final bool compact;

  // Spectrum / Spectrogram metadata
  final String fftScale;
  final double sampleRate;
  final int fftSize;
  final double spectrumMinDb;
  final double spectrumMaxDb;
  final double? spectrumPlotTop;
  final String spectrogramOrientation;
  final double spectrogramSpeed;
  final int spectrogramMaxRows;
  final bool spectrogramShowFreqOverlay;
  final bool spectrogramShowPianoOverlay;
  final double avgFrameDtSec;

  const MeterHoverOverlay({
    super.key,
    required this.child,
    required this.kind,
    this.enabled = true,
    this.waveHistory = const [],
    this.maxWaveSlices = 360,
    this.waveSpeed = 1.0,
    this.leftToRight = false,
    this.dualLaneWave = false,
    this.compact = false,
    this.fftScale = 'Logarithmic',
    this.sampleRate = 48000.0,
    this.fftSize = 4096,
    this.spectrumMinDb = -66.0,
    this.spectrumMaxDb = 6.0,
    this.spectrumPlotTop,
    this.spectrogramOrientation = 'Horizontal',
    this.spectrogramSpeed = 1.0,
    this.spectrogramMaxRows = 256,
    this.spectrogramShowFreqOverlay = false,
    this.spectrogramShowPianoOverlay = false,
    this.avgFrameDtSec = 0.0167,
  });

  @override
  State<MeterHoverOverlay> createState() => _MeterHoverOverlayState();
}

class _MeterHoverOverlayState extends State<MeterHoverOverlay> {
  final ValueNotifier<Offset?> _cursor = ValueNotifier<Offset?>(null);

  @override
  void dispose() {
    _cursor.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.enabled) return widget.child;
    return MouseRegion(
      opaque: false,
      onHover: (e) => _cursor.value = e.localPosition,
      onExit: (_) => _cursor.value = null,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          widget.child,
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: CustomPaint(
                  key: ValueKey('meter_hover_paint_${widget.kind.name}'),
                  painter: MeterHoverCrosshairPainter(
                    cursor: _cursor,
                    kind: widget.kind,
                    waveHistory: widget.waveHistory,
                    maxWaveSlices: widget.maxWaveSlices,
                    waveSpeed: widget.waveSpeed,
                    leftToRight: widget.leftToRight,
                    dualLaneWave: widget.dualLaneWave,
                    compact: widget.compact,
                    fftScale: widget.fftScale,
                    sampleRate: widget.sampleRate,
                    fftSize: widget.fftSize,
                    spectrumMinDb: widget.spectrumMinDb,
                    spectrumMaxDb: widget.spectrumMaxDb,
                    spectrumPlotTop: widget.spectrumPlotTop,
                    spectrogramOrientation: widget.spectrogramOrientation,
                    spectrogramSpeed: widget.spectrogramSpeed,
                    spectrogramMaxRows: widget.spectrogramMaxRows,
                    spectrogramShowFreqOverlay:
                        widget.spectrogramShowFreqOverlay,
                    spectrogramShowPianoOverlay:
                        widget.spectrogramShowPianoOverlay,
                    avgFrameDtSec: widget.avgFrameDtSec,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class MeterHoverCrosshairPainter extends CustomPainter {
  final ValueNotifier<Offset?> cursor;
  final MeterHoverKind kind;
  final List<WaveSlice> waveHistory;
  final int maxWaveSlices;
  final double waveSpeed;
  final bool leftToRight;
  final bool dualLaneWave;
  final bool compact;
  final String fftScale;
  final double sampleRate;
  final int fftSize;
  final double spectrumMinDb;
  final double spectrumMaxDb;
  final double? spectrumPlotTop;
  final String spectrogramOrientation;
  final double spectrogramSpeed;
  final int spectrogramMaxRows;
  final bool spectrogramShowFreqOverlay;
  final bool spectrogramShowPianoOverlay;
  final double avgFrameDtSec;

  MeterHoverCrosshairPainter({
    required this.cursor,
    required this.kind,
    required this.waveHistory,
    required this.maxWaveSlices,
    required this.waveSpeed,
    required this.leftToRight,
    required this.dualLaneWave,
    required this.compact,
    required this.fftScale,
    required this.sampleRate,
    required this.fftSize,
    required this.spectrumMinDb,
    required this.spectrumMaxDb,
    this.spectrumPlotTop,
    required this.spectrogramOrientation,
    required this.spectrogramSpeed,
    this.spectrogramMaxRows = 256,
    this.spectrogramShowFreqOverlay = false,
    this.spectrogramShowPianoOverlay = false,
    required this.avgFrameDtSec,
  }) : super(repaint: cursor);

  /// Pure computation helper for Waveform hover readout (`dB` and elapsed `sec`).
  static ({double db, double elapsedSec, double symTopY, double symBotY})
      computeWaveformReadout({
    required Offset pos,
    required Size size,
    required List<WaveSlice> history,
    required int maxSlices,
    required double speed,
    required bool leftToRight,
    required bool dualLane,
    required bool compact,
    double avgFrameDtSec = 0.0167,
  }) {
    final double w = math.max(1.0, size.width);
    final double h = math.max(1.0, size.height);
    final double topPad = compact ? 2.0 : 6.0;
    final double botPad = compact ? 2.0 : 6.0;
    final double drawH = math.max(12.0, h - topPad - botPad);

    double laneCy;
    double laneHalfH;
    if (dualLane) {
      final double topLaneH = drawH * 0.5;
      if (pos.dy < topPad + topLaneH) {
        laneCy = topPad + topLaneH * 0.5;
        laneHalfH = math.max(6.0, topLaneH * 0.46);
      } else {
        laneCy = topPad + topLaneH + topLaneH * 0.5;
        laneHalfH = math.max(6.0, topLaneH * 0.46);
      }
    } else {
      laneCy = topPad + drawH * 0.5;
      laneHalfH = math.max(6.0, drawH * (compact ? 0.49 : 0.46));
    }

    final double distPx = (pos.dy - laneCy).abs().clamp(0.0, laneHalfH);
    final double normAmp = (distPx / laneHalfH).clamp(0.0, 1.0);
    final double db = VizMath.ampToDb(normAmp, floorDb: -96.0);

    final int visibleSlices =
        WaveformPainter.visibleSlicesForSpeed(maxSlices, speed);
    final double normX = (pos.dx / w).clamp(0.0, 1.0);
    final double fracFromNewest = leftToRight ? normX : (1.0 - normX);

    double elapsedSec;
    if (history.length >= 2 &&
        history.last.timestampMs > history.first.timestampMs) {
      final int startIdx = math.max(0, history.length - visibleSlices);
      final int visCount = history.length - startIdx;
      final double newestMs = history.last.timestampMs.toDouble();
      final double oldestMs = history[startIdx].timestampMs.toDouble();
      final double actualSpanSec =
          ((newestMs - oldestMs) / 1000.0).clamp(0.01, 60.0);
      final double fullWindowSec = visCount > 1
          ? actualSpanSec * (visibleSlices / visCount)
          : visibleSlices * avgFrameDtSec;
      elapsedSec = (fracFromNewest * fullWindowSec).clamp(0.0, 60.0);
    } else {
      elapsedSec = (fracFromNewest * visibleSlices * avgFrameDtSec).clamp(0.0, 60.0);
    }

    return (
      db: db,
      elapsedSec: elapsedSec,
      symTopY: (laneCy - distPx).clamp(0.0, h),
      symBotY: (laneCy + distPx).clamp(0.0, h),
    );
  }

  /// Pure computation helper for Spectrum hover readout (`dB`, `Hz`, `Note`).
  static ({double db, double freqHz, String label}) computeSpectrumReadout({
    required Offset pos,
    required Size size,
    required bool compact,
    required String fftScale,
    required double sampleRate,
    required int fftSize,
    required double minDb,
    required double maxDb,
    double? plotTopOverride,
  }) {
    final double plotLeft = compact ? 0.0 : 36.0;
    final double plotRightPad = compact ? 0.0 : 8.0;
    final double plotTop =
        plotTopOverride ?? (compact ? 0.0 : 26.0);
    final double plotBotPad = compact ? 0.0 : 16.0;
    final double plotW = math.max(24.0, size.width - plotLeft - plotRightPad);
    final double plotH = math.max(20.0, size.height - plotTop - plotBotPad);
    final double sr = sampleRate >= 8000 ? sampleRate : 48000.0;
    final double nyquist = math.min(20000.0, sr * 0.5);

    final double normX = ((pos.dx - plotLeft) / plotW).clamp(0.0, 1.0);
    final double normY = ((pos.dy - plotTop) / plotH).clamp(0.0, 1.0);
    final double freq = SpectrumPainter.normXToFreq(normX, fftScale, nyquist);
    final double db = maxDb - normY * (maxDb - minDb);
    final double binW = sr / math.max(1024, fftSize);
    final String hzStr = VizMath.formatAdaptiveFreq(freq, binWidthHz: binW);
    final String noteStr = VizMath.freqToNote(freq, verboseCents: true);
    return (
      db: db,
      freqHz: freq,
      label: '${db.toStringAsFixed(2)}dB | $hzStr | $noteStr',
    );
  }

  @override
  void paint(Canvas canvas, Size size) {
    final pos = cursor.value;
    if (pos == null || size.width < 36.0 || size.height < 24.0) return;
    if (pos.dx < 0 || pos.dy < 0 || pos.dx > size.width || pos.dy > size.height) {
      return;
    }

    final guidePaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.42)
      ..strokeWidth = 0.9;
    final accentGuidePaint = Paint()
      ..color = const Color(0xFF93C5FD).withValues(alpha: 0.52)
      ..strokeWidth = 0.9;

    switch (kind) {
      case MeterHoverKind.waveform:
        final r = computeWaveformReadout(
          pos: pos,
          size: size,
          history: waveHistory,
          maxSlices: maxWaveSlices,
          speed: waveSpeed,
          leftToRight: leftToRight,
          dualLane: dualLaneWave,
          compact: compact,
          avgFrameDtSec: avgFrameDtSec,
        );
        // Vertical time line + two symmetric horizontal +/- amplitude lines
        canvas.drawLine(
          Offset(pos.dx, 0),
          Offset(pos.dx, size.height),
          guidePaint,
        );
        canvas.drawLine(
          Offset(0, r.symTopY),
          Offset(size.width, r.symTopY),
          accentGuidePaint,
        );
        if ((r.symBotY - r.symTopY).abs() > 1.5) {
          canvas.drawLine(
            Offset(0, r.symBotY),
            Offset(size.width, r.symBotY),
            accentGuidePaint,
          );
        }
        final dbStr = r.db <= -95.5 ? '-∞ dB' : '${r.db.toStringAsFixed(2)}dB';
        final secStr = '${r.elapsedSec.toStringAsFixed(2)}s';
        _drawReadoutBox(canvas, size, pos, '$dbStr\n$secStr');

      case MeterHoverKind.spectrum:
        final r = computeSpectrumReadout(
          pos: pos,
          size: size,
          compact: compact,
          fftScale: fftScale,
          sampleRate: sampleRate,
          fftSize: fftSize,
          minDb: spectrumMinDb,
          maxDb: spectrumMaxDb,
          plotTopOverride: spectrumPlotTop,
        );
        canvas.drawLine(
          Offset(pos.dx, 0),
          Offset(pos.dx, size.height),
          guidePaint,
        );
        canvas.drawLine(
          Offset(0, pos.dy),
          Offset(size.width, pos.dy),
          guidePaint,
        );
        _drawReadoutBox(canvas, size, pos, r.label);

      case MeterHoverKind.spectrogram:
        final double sr = sampleRate >= 8000 ? sampleRate : 48000.0;
        final double nyquist = math.min(20000.0, sr * 0.5);
        final bool horiz = spectrogramOrientation == 'Horizontal';
        // Mirror SpectrogramPainter plot insets so Hz/Note align pixel-for-pixel
        final bool allowOverlays =
            !compact || (size.width >= 110.0 && size.height >= 56.0);
        final bool drawPiano = allowOverlays && spectrogramShowPianoOverlay;
        final bool drawFreq = allowOverlays && spectrogramShowFreqOverlay;
        final double leftPad =
            horiz ? ((drawPiano ? 18.0 : 0.0) + (drawFreq ? 24.0 : 0.0)) : 0.0;
        final double bottomPad = (!horiz && (drawPiano || drawFreq))
            ? ((drawPiano ? 16.0 : 0.0) + (drawFreq ? 12.0 : 0.0))
            : 0.0;
        final double topPad = compact ? 0.0 : 4.0;
        final double plotW = math.max(24.0, size.width - leftPad);
        final double plotH = math.max(20.0, size.height - topPad - bottomPad);

        final double relX = ((pos.dx - leftPad) / plotW).clamp(0.0, 1.0);
        final double relY = ((pos.dy - topPad) / plotH).clamp(0.0, 1.0);
        final double freqNorm = horiz ? (1.0 - relY) : relX;
        final double timeNorm =
            horiz ? (leftToRight ? relX : (1.0 - relX)) : (1.0 - relY);

        final double freq =
            SpectrumPainter.normXToFreq(freqNorm, fftScale, nyquist);
        final double visRows = SpectrogramPainter.visibleRowsForSpeed(
          spectrogramMaxRows,
          spectrogramSpeed,
        ).toDouble();
        final double sec = (timeNorm * visRows * avgFrameDtSec).clamp(0.0, 60.0);
        final double binW = sr / math.max(1024, fftSize);
        final String hzStr = VizMath.formatAdaptiveFreq(freq, binWidthHz: binW);
        final String noteStr = VizMath.freqToNote(freq, verboseCents: true);

        canvas.drawLine(
          Offset(pos.dx, 0),
          Offset(pos.dx, size.height),
          guidePaint,
        );
        canvas.drawLine(
          Offset(0, pos.dy),
          Offset(size.width, pos.dy),
          guidePaint,
        );
        _drawReadoutBox(
          canvas,
          size,
          pos,
          '$hzStr | $noteStr | ${sec.toStringAsFixed(2)}s',
        );
    }
  }

  void _drawReadoutBox(Canvas canvas, Size size, Offset pos, String text) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: const TextStyle(
          fontFamily: 'Consolas',
          fontSize: 9.2,
          height: 1.25,
          fontWeight: FontWeight.w700,
          color: Color(0xFFF1F5F9),
          fontFeatures: [FontFeature.tabularFigures()],
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    try {
      final double boxW = tp.width + 10.0;
      final double boxH = tp.height + 6.0;
      if (boxW > size.width - 4.0 || boxH > size.height - 4.0) return;

      double left = pos.dx + 8.0;
      if (left + boxW > size.width - 4.0) {
        left = pos.dx - boxW - 8.0;
      }
      left = left.clamp(3.0, math.max(3.0, size.width - boxW - 3.0));

      double top = pos.dy - boxH - 6.0;
      if (top < 3.0) {
        top = pos.dy + 8.0;
      }
      top = top.clamp(3.0, math.max(3.0, size.height - boxH - 3.0));

      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(left, top, boxW, boxH),
        const Radius.circular(2.5),
      );
      canvas.drawRRect(rect, Paint()..color = const Color(0xDC080A0F));
      canvas.drawRRect(
        rect,
        Paint()
          ..color = Colors.white.withValues(alpha: 0.24)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 0.8,
      );
      tp.paint(canvas, Offset(left + 5.0, top + 3.0));
    } finally {
      tp.dispose();
    }
  }

  @override
  bool shouldRepaint(covariant MeterHoverCrosshairPainter old) {
    return old.kind != kind ||
        old.maxWaveSlices != maxWaveSlices ||
        old.avgFrameDtSec != avgFrameDtSec ||
        old.fftScale != fftScale ||
        old.sampleRate != sampleRate ||
        old.fftSize != fftSize ||
        old.spectrumMinDb != spectrumMinDb ||
        old.spectrumMaxDb != spectrumMaxDb ||
        old.spectrumPlotTop != spectrumPlotTop ||
        old.waveSpeed != waveSpeed ||
        old.leftToRight != leftToRight ||
        old.dualLaneWave != dualLaneWave ||
        old.spectrogramOrientation != spectrogramOrientation ||
        old.spectrogramSpeed != spectrogramSpeed ||
        old.spectrogramMaxRows != spectrogramMaxRows ||
        old.spectrogramShowFreqOverlay != spectrogramShowFreqOverlay ||
        old.spectrogramShowPianoOverlay != spectrogramShowPianoOverlay ||
        old.compact != compact;
  }
}
