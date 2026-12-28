import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/number_input_dialog.dart';

/// Machined hardware rotary encoder for studio mastering controls.
///
/// Features:
/// - `270°` calibrated sweep (`135° -> 405°`), unipolar or center-zero bipolar arc
/// - Logarithmic (frequency/Q) or linear mapping with `min <= 0` & `min == max` guards
/// - Incremental vertical drag (`150px` throw; hold `Shift` for `5×` fine precision)
/// - Mousewheel fine-step that claims the pointer signal so parent scrollables stay still
/// - Double-click reset to [defaultValue], clickable tabular readout for exact numeric entry
/// - `RepaintBoundary` + zero `TextPainter` allocations inside `CustomPainter`
class StudioKnob extends StatefulWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final double? defaultValue;
  final bool logarithmic;
  final bool bipolar;
  final double size;
  final int decimals;
  final String unit;
  final double Function(double raw)? toDisplay;
  final double Function(double display)? fromDisplay;
  final String Function(double)? valueFormatter;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final Color? accentColor;
  final bool editable;

  const StudioKnob({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    this.defaultValue,
    this.logarithmic = false,
    this.bipolar = false,
    this.size = 46.0,
    this.decimals = 1,
    this.unit = '',
    this.toDisplay,
    this.fromDisplay,
    this.valueFormatter,
    required this.onChanged,
    this.onChangeEnd,
    this.accentColor,
    this.editable = true,
  });

  /// Maps raw [value] in `[min, max]` to normalized `[0.0, 1.0]`.
  /// Falls back safely to linear when `logarithmic` is requested with `min <= 0`,
  /// and returns `0.0` when `max <= min` (never returns `NaN` or `Infinity`).
  static double valueToNorm(
    double value,
    double min,
    double max, {
    bool logarithmic = false,
  }) {
    if (!value.isFinite || !min.isFinite || !max.isFinite || max <= min) {
      return 0.0;
    }
    final clamped = value.clamp(min, max).toDouble();
    if (logarithmic && min > 0.0) {
      final logMin = math.log(min);
      final logMax = math.log(max);
      final span = logMax - logMin;
      if (span <= 1e-12) return 0.0;
      return ((math.log(clamped) - logMin) / span).clamp(0.0, 1.0);
    }
    return ((clamped - min) / (max - min)).clamp(0.0, 1.0);
  }

  /// Maps normalized [norm] in `[0.0, 1.0]` back to `[min, max]`.
  static double normToValue(
    double norm,
    double min,
    double max, {
    bool logarithmic = false,
  }) {
    if (!min.isFinite || !max.isFinite || max <= min) {
      return min.isFinite ? min : 0.0;
    }
    final t = norm.isFinite ? norm.clamp(0.0, 1.0).toDouble() : 0.0;
    if (logarithmic && min > 0.0) {
      final logMin = math.log(min);
      final logMax = math.log(max);
      return math.exp(logMin + t * (logMax - logMin)).clamp(min, max).toDouble();
    }
    return (min + t * (max - min)).clamp(min, max).toDouble();
  }

  @override
  State<StudioKnob> createState() => _StudioKnobState();
}

class _StudioKnobState extends State<StudioKnob> {
  final FocusNode _focusNode = FocusNode();
  bool _hovered = false;
  bool _dragging = false;
  bool _focused = false;
  double _dragNorm = 0.0;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  bool get _enabled => widget.onChanged != null && widget.max > widget.min;

  double get _currentNorm => StudioKnob.valueToNorm(
        widget.value,
        widget.min,
        widget.max,
        logarithmic: widget.logarithmic,
      );

  bool get _isShiftPressed =>
      HardwareKeyboard.instance.logicalKeysPressed.contains(
        LogicalKeyboardKey.shiftLeft,
      ) ||
      HardwareKeyboard.instance.logicalKeysPressed.contains(
        LogicalKeyboardKey.shiftRight,
      );

  void _emitNorm(double nextNorm, {bool end = false}) {
    final clampedNorm = nextNorm.clamp(0.0, 1.0);
    final nextVal = StudioKnob.normToValue(
      clampedNorm,
      widget.min,
      widget.max,
      logarithmic: widget.logarithmic,
    );
    widget.onChanged?.call(nextVal);
    if (end) {
      widget.onChangeEnd?.call(nextVal);
    }
  }

  void _handleReset() {
    if (!_enabled) return;
    final def = widget.defaultValue;
    if (def == null) return;
    final clamped = def.clamp(widget.min, widget.max).toDouble();
    widget.onChanged?.call(clamped);
    widget.onChangeEnd?.call(clamped);
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (!_enabled || event is! PointerScrollEvent) return;
    if (event.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (ev) {
      if (!mounted || !_enabled) return;
      final scroll = ev as PointerScrollEvent;
      final dir = scroll.scrollDelta.dy < 0 ? 1.0 : -1.0;
      final step = _isShiftPressed ? 0.004 : 0.02;
      _emitNorm(_currentNorm + dir * step, end: true);
    });
  }

  double _safeRaw(double v) =>
      v.isFinite ? v : (widget.defaultValue ?? widget.min);

  String _formatValue(double rawVal) {
    final safe = _safeRaw(rawVal);
    if (widget.valueFormatter != null) {
      return widget.valueFormatter!(safe);
    }
    final disp = widget.toDisplay != null
        ? widget.toDisplay!(safe)
        : safe;
    final eps = 0.5 * math.pow(10.0, -widget.decimals);
    final normDisp = disp.abs() < eps ? 0.0 : disp;
    final numStr = normDisp.toStringAsFixed(widget.decimals);
    final prefix = (widget.bipolar && normDisp > 0.0) ? '+' : '';
    return widget.unit.isEmpty ? '$prefix$numStr' : '$prefix$numStr ${widget.unit}';
  }

  String _formatReadout() {
    final safe = _safeRaw(widget.value);
    final clamped = widget.max > widget.min
        ? safe.clamp(widget.min, widget.max).toDouble()
        : safe;
    return _formatValue(clamped);
  }

  void _openEditDialog() {
    if (!_enabled || !widget.editable) return;
    final toDisp = widget.toDisplay ?? (v) => v;
    final fromDisp = widget.fromDisplay ?? (v) => v;
    final a = toDisp(widget.min);
    final b = toDisp(widget.max);
    final safeVal = _safeRaw(widget.value).clamp(widget.min, widget.max).toDouble();
    NumberInputDialog.show(
      context,
      label: widget.label,
      value: toDisp(safeVal),
      min: a < b ? a : b,
      max: a < b ? b : a,
      decimals: widget.decimals,
      unit: widget.unit,
      onCommit: (displayVal) {
        final raw = fromDisp(displayVal).clamp(widget.min, widget.max).toDouble();
        widget.onChanged?.call(raw);
        widget.onChangeEnd?.call(raw);
      },
    );
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (!_enabled || (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final step = _isShiftPressed ? 0.005 : 0.025;
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowRight) {
      _emitNorm(_currentNorm + step, end: true);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowLeft) {
      _emitNorm(_currentNorm - step, end: true);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp) {
      _emitNorm(_currentNorm + 0.10, end: true);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown) {
      _emitNorm(_currentNorm - 0.10, end: true);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.home) {
      _emitNorm(0.0, end: true);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.end) {
      _emitNorm(1.0, end: true);
      return KeyEventResult.handled;
    }
    final pressed = HardwareKeyboard.instance.logicalKeysPressed;
    final hasNonShiftMod =
        pressed.contains(LogicalKeyboardKey.controlLeft) ||
        pressed.contains(LogicalKeyboardKey.controlRight) ||
        pressed.contains(LogicalKeyboardKey.altLeft) ||
        pressed.contains(LogicalKeyboardKey.altRight) ||
        pressed.contains(LogicalKeyboardKey.metaLeft) ||
        pressed.contains(LogicalKeyboardKey.metaRight);
    if ((key == LogicalKeyboardKey.digit0 ||
            key == LogicalKeyboardKey.numpad0 ||
            key == LogicalKeyboardKey.backspace ||
            key == LogicalKeyboardKey.delete) &&
        !hasNonShiftMod &&
        event is KeyDownEvent &&
        widget.defaultValue != null) {
      _handleReset();
      return KeyEventResult.handled;
    }
    if ((key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.space) &&
        widget.editable &&
        event is KeyDownEvent) {
      _openEditDialog();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final norm = _currentNorm;
    final accent = widget.accentColor ?? AppColors.accent;
    final readout = _formatReadout();

    final incVal = StudioKnob.normToValue(
      (norm + 0.05).clamp(0.0, 1.0),
      widget.min,
      widget.max,
      logarithmic: widget.logarithmic,
    );
    final decVal = StudioKnob.normToValue(
      (norm - 0.05).clamp(0.0, 1.0),
      widget.min,
      widget.max,
      logarithmic: widget.logarithmic,
    );

    return Semantics(
      label: widget.label,
      value: readout,
      increasedValue: _enabled ? _formatValue(incVal) : null,
      decreasedValue: _enabled ? _formatValue(decVal) : null,
      slider: true,
      enabled: _enabled,
      onIncrease: _enabled ? () => _emitNorm(_currentNorm + 0.05, end: true) : null,
      onDecrease: _enabled ? () => _emitNorm(_currentNorm - 0.05, end: true) : null,
      child: Focus(
        focusNode: _focusNode,
        canRequestFocus: _enabled,
        onFocusChange: (f) {
          if (mounted && _focused != f) setState(() => _focused = f);
        },
        onKeyEvent: _handleKeyEvent,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(3),
            border: Border.all(
              color: _focused ? AppColors.accentText : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                widget.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.4,
                  color: _enabled
                      ? AppColors.subtitleText
                      : AppColors.disabledText,
                ),
              ),
              const SizedBox(height: 3),
              Listener(
                onPointerDown: _enabled ? (_) => _focusNode.requestFocus() : null,
                onPointerSignal: _handlePointerSignal,
                child: MouseRegion(
                  cursor: _enabled
                      ? (_dragging
                            ? SystemMouseCursors.grabbing
                            : SystemMouseCursors.resizeUpDown)
                      : SystemMouseCursors.forbidden,
                  onEnter: (_) => setState(() => _hovered = true),
                  onExit: (_) => setState(() => _hovered = false),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onDoubleTap: _handleReset,
                    onVerticalDragStart: _enabled
                        ? (_) {
                            _focusNode.requestFocus();
                            setState(() {
                              _dragging = true;
                              _dragNorm = _currentNorm;
                            });
                          }
                        : null,
                    onVerticalDragUpdate: _enabled
                        ? (d) {
                            // Incremental delta accumulation prevents value jumps
                            // when pressing or releasing Shift mid-drag.
                            final sensitivity = _isShiftPressed ? 750.0 : 150.0;
                            final delta =
                                -(d.primaryDelta ?? d.delta.dy) / sensitivity;
                            _dragNorm = (_dragNorm + delta).clamp(0.0, 1.0);
                            _emitNorm(_dragNorm);
                          }
                        : null,
                    onVerticalDragEnd: _enabled
                        ? (_) {
                            if (!_dragging) return;
                            setState(() => _dragging = false);
                            _emitNorm(_dragNorm, end: true);
                          }
                        : null,
                    onVerticalDragCancel: _enabled
                        ? () {
                            if (!_dragging) return;
                            setState(() => _dragging = false);
                            _emitNorm(_dragNorm, end: true);
                          }
                        : null,
                    child: RepaintBoundary(
                      child: SizedBox(
                        width: widget.size,
                        height: widget.size,
                        child: CustomPaint(
                          painter: _StudioKnobPainter(
                            norm: norm,
                            bipolar: widget.bipolar,
                            enabled: _enabled,
                            hovered: _hovered,
                            dragging: _dragging,
                            accent: accent,
                            bodyColor: AppColors.knobBody,
                            bezelColor: AppColors.knobBezel,
                            trackColor: AppColors.knobTrack,
                            flatTheme: AppColors.noGradients,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 2),
              GestureDetector(
                onTap: _openEditDialog,
                child: MouseRegion(
                  cursor: (_enabled && widget.editable)
                      ? SystemMouseCursors.click
                      : MouseCursor.defer,
                  child: Container(
                    constraints: BoxConstraints(minWidth: widget.size + 12),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1.5,
                    ),
                    decoration: BoxDecoration(
                      color: _hovered && _enabled
                          ? AppColors.surfaceElevated
                          : AppColors.recessedSurface,
                      borderRadius: BorderRadius.circular(2),
                      border: Border.all(
                        color: _dragging
                            ? accent.withValues(alpha: 0.85)
                            : AppColors.hairline,
                        width: 0.9,
                      ),
                    ),
                    child: LockedTextWidth(
                      sizerSamples: [
                        _formatValue(widget.min),
                        _formatValue(widget.max),
                        _formatValue(
                          widget.min + (widget.max - widget.min) * 0.137,
                        ),
                        _formatValue(
                          widget.min + (widget.max - widget.min) * 0.873,
                        ),
                      ],
                      style: const TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 10.0,
                        fontWeight: FontWeight.w600,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                      child: Text(
                        readout,
                        textAlign: TextAlign.center,
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 10.0,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: _enabled
                              ? AppColors.enabledText
                              : AppColors.disabledText,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _StudioKnobPainter extends CustomPainter {
  final double norm;
  final bool bipolar;
  final bool enabled;
  final bool hovered;
  final bool dragging;
  final Color accent;
  final Color bodyColor;
  final Color bezelColor;
  final Color trackColor;
  final bool flatTheme;

  static const double _startAngle = 135.0 * math.pi / 180.0; // 7:30 o'clock
  static const double _sweepAngle = 270.0 * math.pi / 180.0; // -> 4:30 o'clock

  const _StudioKnobPainter({
    required this.norm,
    required this.bipolar,
    required this.enabled,
    required this.hovered,
    required this.dragging,
    required this.accent,
    required this.bodyColor,
    required this.bezelColor,
    required this.trackColor,
    required this.flatTheme,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width * 0.5, size.height * 0.5);
    final r = math.min(size.width, size.height) * 0.5;
    // Strictly inside bounds even at size = 40.0 with 11 outer radial ticks!
    final tickOuterR = r - 0.8;
    final tickInnerR = r - 3.0;
    final arcR = r - 4.4;
    final capR = math.max(6.0, r - 7.8);

    // 0. Engraved outer radial calibration tick marks (11 ticks)
    final tickPaint = Paint()
      ..color = Colors.white.withValues(alpha: enabled ? 0.28 : 0.10)
      ..strokeWidth = 0.9
      ..strokeCap = StrokeCap.round;
    for (int i = 0; i <= 10; i++) {
      final a = _startAngle + (i / 10.0) * _sweepAngle;
      final isMajor = i == 0 || i == 5 || i == 10;
      final rIn = isMajor ? tickInnerR - 0.8 : tickInnerR;
      canvas.drawLine(
        Offset(c.dx + math.cos(a) * rIn, c.dy + math.sin(a) * rIn),
        Offset(c.dx + math.cos(a) * tickOuterR, c.dy + math.sin(a) * tickOuterR),
        tickPaint..strokeWidth = isMajor ? 1.2 : 0.85,
      );
    }

    // 1. Background sweep track (270 deg)
    final arcRect = Rect.fromCircle(center: c, radius: arcR);
    canvas.drawArc(
      arcRect,
      _startAngle,
      _sweepAngle,
      false,
      Paint()
        ..color = enabled ? trackColor : trackColor.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.3
        ..strokeCap = StrokeCap.butt,
    );

    // 2. Active arc (unipolar from min, or bipolar from 12 o'clock center)
    final t = norm.clamp(0.0, 1.0);
    final activePaint = Paint()
      ..color = enabled ? accent : accent.withValues(alpha: 0.35)
      ..style = PaintingStyle.stroke
      ..strokeWidth = dragging ? 2.8 : 2.4
      ..strokeCap = StrokeCap.butt;

    if (bipolar) {
      const centerAngle = _startAngle + _sweepAngle * 0.5;
      final delta = (t - 0.5) * _sweepAngle;
      if (delta.abs() > 0.01) {
        canvas.drawArc(arcRect, centerAngle, delta, false, activePaint);
      }
    } else if (t > 0.005) {
      canvas.drawArc(arcRect, _startAngle, t * _sweepAngle, false, activePaint);
    }

    // 3. Recessed shadow well + 3D brushed machined metallic dial cap
    canvas.drawCircle(
      Offset(c.dx, c.dy + 1.0),
      capR + 0.8,
      Paint()..color = Colors.black.withValues(alpha: 0.55),
    );
    if (flatTheme) {
      canvas.drawCircle(
        c,
        capR,
        Paint()..color = bodyColor,
      );
    } else {
      final capRect = Rect.fromCircle(center: c, radius: capR);
      final capGradient = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          Color.lerp(bodyColor, Colors.white, hovered || dragging ? 0.22 : 0.14)!,
          bodyColor,
          Color.lerp(bodyColor, Colors.black, 0.36)!,
        ],
      );
      canvas.drawCircle(
        c,
        capR,
        Paint()..shader = capGradient.createShader(capRect),
      );
    }

    // Inner milled crown highlight ring (hardware tactile cap)
    canvas.drawCircle(
      c,
      capR * 0.72,
      Paint()
        ..color = Colors.white.withValues(alpha: enabled ? 0.08 : 0.03)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );

    // Crisp outer milled bezel ring
    canvas.drawCircle(
      c,
      capR,
      Paint()
        ..color = dragging
            ? accent.withValues(alpha: 0.92)
            : (hovered ? Colors.white.withValues(alpha: 0.42) : bezelColor)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.15,
    );

    // 4. High-contrast engraved position pointer notch
    final angle = _startAngle + t * _sweepAngle;
    final pInner = Offset(
      c.dx + math.cos(angle) * (capR * 0.22),
      c.dy + math.sin(angle) * (capR * 0.22),
    );
    final pOuter = Offset(
      c.dx + math.cos(angle) * (capR - 1.5),
      c.dy + math.sin(angle) * (capR - 1.5),
    );
    canvas.drawLine(
      pInner,
      pOuter,
      Paint()
        ..color = enabled
            ? (dragging || hovered ? Colors.white : accent)
            : Colors.white.withValues(alpha: 0.28)
        ..strokeWidth = 2.1
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _StudioKnobPainter old) =>
      old.norm != norm ||
      old.bipolar != bipolar ||
      old.enabled != enabled ||
      old.hovered != hovered ||
      old.dragging != dragging ||
      old.accent != accent ||
      old.bodyColor != bodyColor ||
      old.bezelColor != bezelColor ||
      old.trackColor != trackColor ||
      old.flatTheme != flatTheme;
}
