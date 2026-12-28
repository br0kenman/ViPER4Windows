import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show PointMode;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/services/studio_meter_native_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

/// Compact 4-pane live visualizer strip (`Oscilloscope`, `Spectrogram`,
/// `Spectrum`, `VU`, `Waveform`, or `Stereometer`) rendered inside the pop-out
/// Compact Meter Dock.
///
/// Uses bounded fixed-size buffers and avoids `TextPainter` allocations inside
/// `CustomPainter.paint()`. Clicking any pane cycles its scope type.
class MiniAnalyzer extends StatefulWidget {
  final double height;
  final bool expandPanes;

  const MiniAnalyzer({
    super.key,
    this.height = 36.0,
    this.expandPanes = false,
  });

  @override
  State<MiniAnalyzer> createState() => _MiniAnalyzerState();
}

class _MiniAnalyzerState extends State<MiniAnalyzer> {
  static const int _specCols = 80;
  static const int _specBins = 20;
  static const int _waveCols = 96;

  final VisualizerPrefs _prefs = VisualizerPrefs.instance;

  // Bounded circular spectrogram ring: _specCols columns of _specBins floats.
  final List<Float32List> _specRing = List.generate(
    _specCols,
    (_) => Float32List(_specBins),
  );
  int _specHead = 0;
  double _specAccumSec = 0.0;

  // Bounded circular mini-waveform ring
  final Float32List _waveL = Float32List(_waveCols);
  final Float32List _waveR = Float32List(_waveCols);
  int _waveHead = 0;

  // Flicker-free instant-attack / 130 dB/sec release stereo spectrum bands
  final Float32List _smoothSpec = Float32List(128);
  final Stopwatch _clock = Stopwatch()..start();
  int _lastIngestMs = 0;

  // Time-based (dt) aggressive VU peak-hold trackers (consistent at 60/120/180 Hz)
  double _holdL = 0.0;
  double _holdR = 0.0;
  double _holdRemainSecL = 0.0;
  double _holdRemainSecR = 0.0;

  SharedStats? _lastIngested;
  bool _lastActive = false;

  static double _safePos(double v) => (v.isFinite && v > 0.0) ? v : 0.0;

  @override
  void initState() {
    super.initState();
    _prefs.addListener(_onPrefsChanged);
  }

  @override
  void dispose() {
    _prefs.removeListener(_onPrefsChanged);
    super.dispose();
  }

  void _onPrefsChanged() {
    if (mounted) setState(() {});
  }

  void _ingest(SharedStats stats, bool active) {
    if (identical(stats, _lastIngested) && active == _lastActive) return;
    _lastIngested = stats;
    _lastActive = active;

    if (!active) {
      _holdL = 0.0;
      _holdR = 0.0;
      _holdRemainSecL = 0.0;
      _holdRemainSecR = 0.0;
      _specAccumSec = 0.0;
      _waveL.fillRange(0, _waveCols, 0.0);
      _waveR.fillRange(0, _waveCols, 0.0);
      _smoothSpec.fillRange(0, 128, 0.0);
      for (final col in _specRing) {
        col.fillRange(0, _specBins, 0.0);
      }
      return;
    }
    if (StudioMeterNativeService.instance.metersPaused) return;

    final nowMs = _clock.elapsedMilliseconds;
    final dt = _lastIngestMs == 0
        ? 0.016
        : ((nowMs - _lastIngestMs) / 1000.0).clamp(0.004, 0.10);
    _lastIngestMs = nowMs;

    final pkL = _safePos(stats.outputPeakL);
    final pkR = _safePos(stats.outputPeakR);
    final double holdFall = math.pow(10.0, -(20.0 * dt) / 20.0).toDouble();

    if (pkL >= _holdL) {
      _holdL = pkL;
      _holdRemainSecL = 0.55;
    } else if (_holdRemainSecL > 0.0) {
      _holdRemainSecL = math.max(0.0, _holdRemainSecL - dt);
    } else {
      _holdL *= holdFall;
      if (_holdL < 1e-4) _holdL = 0.0;
    }

    if (pkR >= _holdR) {
      _holdR = pkR;
      _holdRemainSecR = 0.55;
    } else if (_holdRemainSecR > 0.0) {
      _holdRemainSecR = math.max(0.0, _holdRemainSecR - dt);
    } else {
      _holdR *= holdFall;
      if (_holdR < 1e-4) _holdR = 0.0;
    }

    // Mini waveform ring (1 column per frame)
    _waveL[_waveHead] = pkL.clamp(0.0, 1.0);
    _waveR[_waveHead] = pkR.clamp(0.0, 1.0);
    _waveHead = (_waveHead + 1) % _waveCols;

    final relFactor = math.pow(10.0, -(130.0 * dt) / 20.0).toDouble();

    // Update flicker-free instant-attack / dB-release spectrum buffer
    final bandsL = stats.visualizerBandsL;
    final bandsR = stats.visualizerBandsR;
    final hasBands = active && bandsL.length >= 128 && bandsR.length >= 128;
    for (int i = 0; i < 128; i++) {
      final raw = hasBands
          ? (_safePos(bandsL[i]) + _safePos(bandsR[i])) * 0.5
          : 0.0;
      final cur = _smoothSpec[i];
      if (raw >= cur) {
        _smoothSpec[i] = raw;
      } else {
        final dec = cur * relFactor;
        _smoothSpec[i] = raw > dec ? raw : dec;
      }
      if (_smoothSpec[i] < 1e-5) _smoothSpec[i] = 0.0;
    }

    // Time-paced spectrogram ring (~30 Hz column scroll regardless of monitor Hz)
    _specAccumSec += dt;
    if (_specAccumSec >= 0.032) {
      _specAccumSec = _specAccumSec % 0.032;
      final col = _specRing[_specHead];
      if (hasBands) {
        for (int b = 0; b < _specBins; b++) {
          final start = (b * 128) ~/ _specBins;
          final end = math.max(start + 1, ((b + 1) * 128) ~/ _specBins);
          double mx = 0.0;
          for (int k = start; k < end; k++) {
            final v = _smoothSpec[k];
            if (v > mx) mx = v;
          }
          final db = VizMath.ampToDb(mx, floorDb: -60.0);
          col[b] = ((db + 60.0) / 60.0).clamp(0.0, 1.0);
        }
      } else {
        col.fillRange(0, _specBins, 0.0);
      }
      _specHead = (_specHead + 1) % _specCols;
    }
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final active = context.select<ViperState, bool>(
      (v) => v.effectiveMasterEnabled && v.apoProcessing,
    );
    final statsNotifier = context.read<ViperState>().statsNotifier;
    final enabledIndices = <int>[];
    for (int i = 0; i < 4; i++) {
      if (_prefs.miniPaneEnabled[i]) enabledIndices.add(i);
    }
    if (enabledIndices.isEmpty) enabledIndices.add(3);

    return LayoutBuilder(
      builder: (context, constraints) {
        final count = enabledIndices.length;
        const gap = 5.0;
        final double paneW;
        if (!widget.expandPanes) {
          if (constraints.hasBoundedWidth && constraints.maxWidth.isFinite) {
            paneW = ((constraints.maxWidth - gap * (count - 1)) / count)
                .clamp(68.0, 220.0);
          } else {
            paneW = 148.0;
          }
        } else {
          paneW = 0.0; // Expanded children size cleanly to exact flex slots
        }
        final double paneH =
            (widget.expandPanes &&
                constraints.hasBoundedHeight &&
                constraints.maxHeight.isFinite &&
                constraints.maxHeight > 20.0)
            ? constraints.maxHeight
            : widget.height;

        Widget buildRow(SharedStats stats) {
          _ingest(stats, active);

          return Row(
            mainAxisSize: widget.expandPanes ? MainAxisSize.max : MainAxisSize.min,
            children: [
              for (int k = 0; k < count; k++) ...[
                if (k > 0) const SizedBox(width: gap),
                if (widget.expandPanes)
                  Expanded(
                    child: LayoutBuilder(
                      builder: (ctx, c) => _buildPane(
                        paneIdx: enabledIndices[k],
                        width: c.maxWidth.isFinite ? c.maxWidth : 120.0,
                        height: paneH,
                        stats: stats,
                        active: active,
                      ),
                    ),
                  )
                else
                  _buildPane(
                    paneIdx: enabledIndices[k],
                    width: paneW,
                    height: paneH,
                    stats: stats,
                    active: active,
                  ),
              ],
            ],
          );
        }

        if (!TickerMode.valuesOf(context).enabled) {
          return buildRow(statsNotifier.value);
        }
        return ValueListenableBuilder<SharedStats>(
          valueListenable: statsNotifier,
          builder: (context, stats, _) => buildRow(stats),
        );
      },
    );
  }

  Widget _buildPane({
    required int paneIdx,
    required double width,
    required double height,
    required SharedStats stats,
    required bool active,
  }) {
    final content = _prefs.miniPaneContent[paneIdx];
    final style = _prefs.validMiniPaneStyle(paneIdx);

    void handleTap() {
      final opts = VisualizerPrefs.paneContentOptions;
      final cur = opts.indexOf(content);
      final next = opts[(cur + 1) % opts.length];
      _prefs.setMiniPaneContent(paneIdx, next);
    }

    return Tooltip(
      message: '$content ($style), click to cycle pane visualizer',
      child: StudioPressable(
        key: ValueKey('mini_pane_$paneIdx'),
        semanticLabel: 'Cycle meter pane ${paneIdx + 1}: $content',
        borderRadius: const BorderRadius.all(Radius.circular(2.5)),
        onPressed: handleTap,
        onSecondaryTap: handleTap,
        builder: (context, hovered, pressed, focused) {
          return Container(
            width: width,
            height: height,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(2.5),
              border: Border.all(
                color: focused
                    ? AppColors.accent
                    : (hovered ? AppColors.hairlineHover : AppColors.hairline),
              ),
            ),
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _MiniPanePainter(
                  content: content,
                  style: style,
                  active: active,
                  stats: stats,
                  smoothSpec: _smoothSpec,
                  specRing: _specRing,
                  specHead: _specHead,
                  waveL: _waveL,
                  waveR: _waveR,
                  waveHead: _waveHead,
                  holdL: _holdL,
                  holdR: _holdR,
                  accent: AppColors.accent,
                  spectrumColor: _prefs.spectrumColor,
                ),
                size: Size(width, height),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _MiniPanePainter extends CustomPainter {
  final String content;
  final String style;
  final bool active;
  final SharedStats stats;
  final Float32List smoothSpec;
  final List<Float32List> specRing;
  final int specHead;
  final Float32List waveL;
  final Float32List waveR;
  final int waveHead;
  final double holdL;
  final double holdR;
  final Color accent;
  final Color spectrumColor;

  const _MiniPanePainter({
    required this.content,
    required this.style,
    required this.active,
    required this.stats,
    required this.smoothSpec,
    required this.specRing,
    required this.specHead,
    required this.waveL,
    required this.waveR,
    required this.waveHead,
    required this.holdL,
    required this.holdR,
    required this.accent,
    required this.spectrumColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    switch (content) {
      case 'Oscilloscope':
        _paintOsc(canvas, size);
        break;
      case 'Spectrogram':
        _paintSpectrogram(canvas, size);
        break;
      case 'Spectrum':
      case 'Bars':
        _paintSpectrum(canvas, size);
        break;
      case 'Waveform':
        _paintWaveform(canvas, size);
        break;
      case 'Stereometer':
        _paintStereometer(canvas, size);
        break;
      case 'VU':
      default:
        _paintVu(canvas, size);
        break;
    }
  }

  void _paintOsc(Canvas canvas, Size size) {
    final cy = size.height * 0.5;
    canvas.drawLine(
      Offset(0, cy),
      Offset(size.width, cy),
      Paint()..color = Colors.white.withValues(alpha: 0.08),
    );
    final wL = active ? stats.waveformL : const <double>[];
    final wR = active ? stats.waveformR : const <double>[];
    if (wL.length < 4) {
      canvas.drawLine(
        Offset(2, cy),
        Offset(size.width - 2, cy),
        Paint()
          ..color = const Color(0xFF38BDF8).withValues(alpha: 0.45)
          ..strokeWidth = 1.2,
      );
      return;
    }

    final int pts = math.min(wL.length, (size.width * 0.85).round().clamp(48, 128));
    final stepSrc = wL.length / pts;
    final stepX = size.width / (pts - 1);
    final path = Path();
    final fillPath = Path()..moveTo(0, cy);
    for (int i = 0; i < pts; i++) {
      final idx = (i * stepSrc).floor().clamp(0, wL.length - 1);
      final rawL = wL[idx].isFinite ? wL[idx] : 0.0;
      final rawR = (idx < wR.length && wR[idx].isFinite) ? wR[idx] : rawL;
      final s = idx < wR.length ? (rawL + rawR) * 0.5 : rawL;
      final x = i * stepX;
      final y = cy - s.clamp(-1.0, 1.0) * (size.height * 0.44);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
      fillPath.lineTo(x, y);
    }
    fillPath.lineTo(size.width, cy);
    fillPath.close();

    final col = style == 'Classic Studio' ? accent : const Color(0xFF38BDF8);
    if (style == 'Filled Ribbon') {
      canvas.drawPath(fillPath, Paint()..color = col.withValues(alpha: 0.25));
    } else if (style == 'Neon Glow') {
      canvas.drawPath(
        path,
        Paint()
          ..color = col.withValues(alpha: 0.28)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3.2,
      );
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = col
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.35,
    );
  }

  Color _specColor(double norm) {
    final t = norm.clamp(0.0, 1.0);
    if (t < 0.03) return Colors.transparent;
    final lut = VizMath.spectrogramColorLut(style);
    return lut[(t * 255.0).round().clamp(0, 255)];
  }

  void _paintSpectrogram(Canvas canvas, Size size) {
    final cols = specRing.length;
    final bins = specRing.first.length;
    final cw = size.width / cols;
    final bh = size.height / bins;
    final paint = Paint();

    for (int c = 0; c < cols; c++) {
      final ringIdx = (specHead + c) % cols;
      final col = specRing[ringIdx];
      final x = c * cw;
      for (int b = 0; b < bins; b++) {
        final v = col[b];
        if (v < 0.04) continue;
        paint.color = _specColor(v);
        final y = size.height - (b + 1) * bh;
        canvas.drawRect(Rect.fromLTWH(x, y, cw + 0.4, bh + 0.3), paint);
      }
    }
  }

  void _paintSpectrum(Canvas canvas, Size size) {
    if (!active && smoothSpec.every((v) => v <= 1e-5)) return;

    final int bars = (size.width / 3.2).round().clamp(24, 56);
    final double step = size.width / bars;
    final double barW = math.max(1.6, step - 1.1);
    final paint = Paint();

    if (style == 'Precision Fill') {
      final path = Path()..moveTo(0, size.height);
      final stroke = Path();
      for (int i = 0; i < bars; i++) {
        final start = (i * 128) ~/ bars;
        final end = math.max(start + 1, ((i + 1) * 128) ~/ bars);
        double mx = 0.0;
        for (int k = start; k < end; k++) {
          final v = smoothSpec[k];
          if (v > mx) mx = v;
        }
        final norm = ((VizMath.ampToDb(mx, floorDb: -60.0) + 60.0) / 60.0).clamp(0.0, 1.0);
        final x = (i + 0.5) * step;
        final y = size.height - norm * (size.height - 3.0);
        path.lineTo(x, y);
        if (i == 0) {
          stroke.moveTo(x, y);
        } else {
          stroke.lineTo(x, y);
        }
      }
      path.lineTo(size.width, size.height);
      path.close();
      canvas.drawPath(path, Paint()..color = accent.withValues(alpha: 0.30));
      canvas.drawPath(
        stroke,
        Paint()
          ..color = spectrumColor
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.25,
      );
      return;
    }

    for (int i = 0; i < bars; i++) {
      final start = (i * 128) ~/ bars;
      final end = math.max(start + 1, ((i + 1) * 128) ~/ bars);
      double mx = 0.0;
      for (int k = start; k < end; k++) {
        final v = smoothSpec[k];
        if (v > mx) mx = v;
      }
      final norm = ((VizMath.ampToDb(mx, floorDb: -60.0) + 60.0) / 60.0).clamp(0.0, 1.0);
      final h = norm * (size.height - 3.0);
      if (h < 1.0) continue;

      final Color col = style == 'Rainbow'
          ? HSVColor.fromAHSV(1.0, (i / (bars - 1)) * 280.0, 0.88, 0.96).toColor()
          : spectrumColor;

      if (style == 'LED Bars') {
        const segs = 8;
        final segH = (size.height - 3.0) / segs;
        final lit = (norm * segs).ceil().clamp(0, segs);
        paint.color = col;
        for (int s = 0; s < lit; s++) {
          final sy = size.height - (s + 1) * segH;
          canvas.drawRect(Rect.fromLTWH(i * step + 0.5, sy, barW, segH - 1.2), paint);
        }
      } else {
        paint.color = col;
        canvas.drawRect(
          Rect.fromLTWH(i * step + 0.5, size.height - h, barW, h),
          paint,
        );
      }
    }
  }

  static double _safePos(double v) => (v.isFinite && v > 0.0) ? v : 0.0;

  void _paintVu(Canvas canvas, Size size) {
    final pkL = active ? _safePos(stats.outputPeakL) : 0.0;
    final pkR = active ? _safePos(stats.outputPeakR) : 0.0;
    final rmsL = active ? _safePos(stats.outputRmsL) : 0.0;
    final rmsR = active ? _safePos(stats.outputRmsR) : 0.0;

    double normDb(double amp) =>
        ((VizMath.ampToDb(amp, floorDb: -60.0) + 60.0) / 60.0).clamp(0.0, 1.0);

    const padX = 5.0;
    final barW = size.width - padX * 2 - 5.0; // leave 5px clip LED right
    final maxBarH = size.height > 56.0 ? 20.0 : 11.0;
    final barH = ((size.height - 12.0) * 0.5).clamp(7.0, maxBarH);
    final yL = size.height * 0.5 - barH - 2.0;
    final yR = size.height * 0.5 + 2.0;

    // Subtle dB tick notches (-36, -24, -12, -6, -3 dB) between L and R tracks
    final tickPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.16)
      ..strokeWidth = 1.0;
    for (final dbTick in const [-36.0, -24.0, -12.0, -6.0, -3.0]) {
      final tx = padX + barW * ((dbTick + 60.0) / 60.0);
      canvas.drawLine(Offset(tx, yL - 1.5), Offset(tx, yR + barH + 1.5), tickPaint);
    }

    void drawRow(double y, double pk, double rms, double hold) {
      final pkN = normDb(pk);
      final rmsN = normDb(rms);
      final holdN = normDb(hold);

      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(padX, y, barW, barH),
          const Radius.circular(1.5),
        ),
        Paint()..color = Colors.white.withValues(alpha: 0.08),
      );

      if (style == 'Studio LED') {
        const segs = 16;
        final step = barW / segs;
        final lit = (pkN * segs).round().clamp(0, segs);
        for (int i = 0; i < lit; i++) {
          final frac = i / (segs - 1);
          final col = frac >= 0.90
              ? const Color(0xFFEF4444)
              : (frac >= 0.72 ? const Color(0xFFFACC15) : const Color(0xFF22C55E));
          canvas.drawRect(
            Rect.fromLTWH(padX + i * step, y, math.max(1.5, step - 1.1), barH),
            Paint()..color = col,
          );
        }
      } else {
        if (pkN > 0.005) {
          final Paint fillPaint;
          if (AppColors.noGradients) {
            final Color flatCol = pkN >= 0.90
                ? const Color(0xFFEF4444)
                : (pkN >= 0.72
                    ? const Color(0xFFFACC15)
                    : AppColors.accent);
            fillPaint = Paint()..color = flatCol;
          } else {
            final grad = const LinearGradient(
              colors: [
                Color(0xFF16A34A),
                Color(0xFF22C55E),
                Color(0xFFFACC15),
                Color(0xFFEF4444),
              ],
              stops: [0.0, 0.70, 0.88, 1.0],
            ).createShader(Rect.fromLTWH(padX, y, barW, barH));
            fillPaint = Paint()..shader = grad;
          }
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(padX, y, barW * pkN, barH),
              const Radius.circular(1.5),
            ),
            fillPaint,
          );
        }
        if (style == 'Peak + RMS' && rmsN > 0.005) {
          canvas.drawRect(
            Rect.fromLTWH(padX, y + 1.5, barW * rmsN, barH - 3.0),
            Paint()..color = Colors.white.withValues(alpha: 0.30),
          );
        }
      }

      if (holdN > 0.01) {
        final hx = padX + (barW * holdN - 1.5).clamp(0.0, barW - 1.5);
        canvas.drawRect(
          Rect.fromLTWH(hx, y, 1.5, barH),
          Paint()..color = holdN >= 0.95 ? const Color(0xFFFF3B5C) : const Color(0xFFFDE047),
        );
      }

      // Clip LED at far right
      final clipped = pk >= 0.97;
      canvas.drawRect(
        Rect.fromLTWH(padX + barW + 1.5, y, 2.5, barH),
        Paint()..color = clipped ? const Color(0xFFFF1744) : Colors.white.withValues(alpha: 0.09),
      );
    }

    drawRow(yL, pkL, rmsL, holdL);
    drawRow(yR, pkR, rmsR, holdR);
  }

  void _paintWaveform(Canvas canvas, Size size) {
    final cy = size.height * 0.5;
    final cols = waveL.length;
    final step = size.width / cols;
    final paint = Paint()..strokeWidth = math.max(1.2, step - 0.4);
    for (int i = 0; i < cols; i++) {
      final idx = (waveHead + i) % cols;
      final wl = waveL[idx];
      final wr = waveR[idx];
      final a = math.max(
        (wl.isFinite && wl > 0.0) ? wl : 0.0,
        (wr.isFinite && wr > 0.0) ? wr : 0.0,
      ).clamp(0.0, 1.0);
      if (a < 0.005) continue;
      final h = a * (size.height * 0.46);
      paint.color = style == 'Static HEX'
          ? spectrumColor
          : Color.lerp(const Color(0xFF22C55E), const Color(0xFFFDE047), a)!;
      final x = (i + 0.5) * step;
      canvas.drawLine(Offset(x, cy - h), Offset(x, cy + h), paint);
    }
  }

  void _paintStereometer(Canvas canvas, Size size) {
    final cx = size.width * 0.5;
    final cy = size.height * 0.5;
    final r = math.min(cx, cy) - 2.0;
    final sL = active ? stats.stereoL : const <double>[];
    final sR = active ? stats.stereoR : const <double>[];
    if (sL.isEmpty || sR.isEmpty) return;

    final n = math.min(sL.length, sR.length);
    final stride = math.max(1, n ~/ 64);
    final pts = <Offset>[];
    for (int i = 0; i < n; i += stride) {
      final l = sL[i].isFinite ? sL[i].clamp(-1.0, 1.0) : 0.0;
      final rt = sR[i].isFinite ? sR[i].clamp(-1.0, 1.0) : 0.0;
      final x = cx + (rt - l) * 0.5 * r;
      final y = cy - (l + rt) * 0.5 * r;
      pts.add(Offset(x, y));
    }
    canvas.drawPoints(
      PointMode.points,
      pts,
      Paint()
        ..color = accent.withValues(alpha: 0.85)
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _MiniPanePainter old) => true;
}
