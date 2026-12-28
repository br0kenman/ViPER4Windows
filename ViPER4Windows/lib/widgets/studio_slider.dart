import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:viper4windows/theme/app_colors.dart';

/// Precision-centered mastering studio slider.
///
/// Replaces Fluent UI's default [Slider] whose inner thumb dot visibly drifts
/// off-center from its outer ring and track. Draws a mathematically concentric
/// machined ring + inner accent core at exact `Offset(thumbX, cy)`, with
/// smooth drag, click-to-seek, optional center detent tick, and mousewheel
/// fine-adjustment when hovered.
class StudioSlider extends StatefulWidget {
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;
  final bool showCenterTick;
  final double height;
  final Color? activeColor;
  final Color? inactiveColor;
  final Color? thumbRingColor;
  final Color? thumbCoreColor;
  final double thumbRadius;
  final double? defaultValue;
  final String? semanticLabel;

  const StudioSlider({
    super.key,
    required this.value,
    this.min = 0.0,
    this.max = 1.0,
    this.divisions,
    this.onChanged,
    this.onChangeEnd,
    this.showCenterTick = false,
    this.defaultValue,
    this.height = 24.0,
    this.activeColor,
    this.inactiveColor,
    this.thumbRingColor,
    this.thumbCoreColor,
    this.thumbRadius = 7.0,
    this.semanticLabel,
  });

  @override
  State<StudioSlider> createState() => _StudioSliderState();
}

class _StudioSliderState extends State<StudioSlider> {
  final FocusNode _focusNode = FocusNode();
  bool _hovered = false;
  bool _dragging = false;
  bool _focused = false;
  double? _lastDragValue;
  double? _lastTapValue;
  int _lastTapDownMs = 0;
  double _lastTapDownX = 0.0;

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  bool get _enabled => widget.onChanged != null && widget.max > widget.min;

  bool get _isShiftPressed =>
      HardwareKeyboard.instance.logicalKeysPressed.contains(
        LogicalKeyboardKey.shiftLeft,
      ) ||
      HardwareKeyboard.instance.logicalKeysPressed.contains(
        LogicalKeyboardKey.shiftRight,
      );

  double _stepAmount({bool fine = false, bool coarse = false}) {
    final span = widget.max - widget.min;
    final divs = widget.divisions;
    if (divs != null && divs > 0) {
      final unit = span / divs;
      if (coarse) return math.max(unit, span / 10.0);
      if (fine) return unit;
      // Keep single-unit stepping when divisions is small/moderate (e.g. 200
      // on OUT Gain 0..200) so keyboard arrows always hit exact 100 (0.0 dB).
      return divs <= 250 ? unit : math.max(unit, span / 50.0);
    }
    if (coarse) return span / 10.0;
    return fine ? (span / 200.0) : (span / 50.0);
  }

  void _stepBy(double delta) {
    if (!_enabled) return;
    final next = _snap(widget.value + delta);
    widget.onChanged?.call(next);
    widget.onChangeEnd?.call(next);
  }

  void _resetToDefault() {
    if (!_enabled) return;
    final def = widget.defaultValue ??
        (widget.showCenterTick ? (widget.min + widget.max) * 0.5 : null);
    if (def == null) return;
    final next = _snap(def);
    widget.onChanged?.call(next);
    widget.onChangeEnd?.call(next);
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (!_enabled || (event is! KeyDownEvent && event is! KeyRepeatEvent)) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final step = _stepAmount(fine: _isShiftPressed);
    if (key == LogicalKeyboardKey.arrowRight ||
        key == LogicalKeyboardKey.arrowUp) {
      _stepBy(step);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowDown) {
      _stepBy(-step);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageUp) {
      _stepBy(_stepAmount(coarse: true));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.pageDown) {
      _stepBy(-_stepAmount(coarse: true));
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.home) {
      final next = _snap(widget.min);
      widget.onChanged?.call(next);
      widget.onChangeEnd?.call(next);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.end) {
      final next = _snap(widget.max);
      widget.onChanged?.call(next);
      widget.onChangeEnd?.call(next);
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
        (widget.defaultValue != null || widget.showCenterTick)) {
      _resetToDefault();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  double _snap(double raw) {
    final clamped = raw.clamp(widget.min, widget.max).toDouble();
    final divs = widget.divisions;
    if (divs != null && divs > 0) {
      final t = (clamped - widget.min) / (widget.max - widget.min);
      final snappedT = (t * divs).round() / divs;
      final out = (widget.min + snappedT * (widget.max - widget.min))
          .clamp(widget.min, widget.max)
          .toDouble();
      return out == 0.0 ? 0.0 : out;
    }
    return clamped == 0.0 ? 0.0 : clamped;
  }

  double? _updateFromLocalX(double localX, double width) {
    if (!_enabled) return null;
    final pad = widget.thumbRadius + 2.0;
    final usable = math.max(1.0, width - pad * 2.0);
    var t = ((localX - pad) / usable).clamp(0.0, 1.0);
    // Gentle magnetic center detent when dragging/clicking near midpoint
    // (bypassed with Shift for surgical sub-detent positioning).
    if (widget.showCenterTick && !_isShiftPressed && (t - 0.5).abs() <= 0.015) {
      t = 0.5;
    }
    final next = _snap(widget.min + t * (widget.max - widget.min));
    widget.onChanged?.call(next);
    return next;
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (!_enabled || event is! PointerScrollEvent) return;
    if (event.scrollDelta.dy == 0) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (resolved) {
      if (!mounted || !_enabled) return;
      final scroll = resolved as PointerScrollEvent;
      final step = _stepAmount(fine: _isShiftPressed);
      final dir = scroll.scrollDelta.dy < 0 ? 1.0 : -1.0;
      final next = _snap(widget.value + dir * step);
      widget.onChanged?.call(next);
      widget.onChangeEnd?.call(next);
    });
  }

  @override
  Widget build(BuildContext context) {
    final span = widget.max - widget.min;
    final t = span > 0
        ? ((widget.value - widget.min) / span).clamp(0.0, 1.0)
        : 0.0;

    final active = widget.activeColor ?? AppColors.accent;
    final inactive =
        widget.inactiveColor ?? Colors.white.withValues(alpha: 0.14);
    final ring = widget.thumbRingColor ?? const Color(0xFF424652);
    final core = widget.thumbCoreColor ?? active;

    final step = _enabled ? _stepAmount() : 0.0;
    final incValue = _enabled ? _snap(widget.value + step) : widget.value;
    final decValue = _enabled ? _snap(widget.value - step) : widget.value;

    return Semantics(
      slider: true,
      enabled: _enabled,
      label: widget.semanticLabel,
      value: widget.value.toStringAsFixed(1),
      increasedValue: _enabled ? incValue.toStringAsFixed(1) : null,
      decreasedValue: _enabled ? decValue.toStringAsFixed(1) : null,
      onIncrease: _enabled ? () => _stepBy(_stepAmount()) : null,
      onDecrease: _enabled ? () => _stepBy(-_stepAmount()) : null,
      child: Focus(
        focusNode: _focusNode,
        canRequestFocus: _enabled,
        onFocusChange: (f) {
          if (mounted && _focused != f) setState(() => _focused = f);
        },
        onKeyEvent: _handleKeyEvent,
        child: Listener(
          onPointerSignal: _handlePointerSignal,
          child: MouseRegion(
            cursor: _enabled
                ? SystemMouseCursors.click
                : SystemMouseCursors.forbidden,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final width = constraints.maxWidth.isFinite
                    ? constraints.maxWidth
                    : 120.0;
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapDown: _enabled
                      ? (d) {
                          _focusNode.requestFocus();
                          final nowMs = DateTime.now().millisecondsSinceEpoch;
                          final canReset =
                              widget.defaultValue != null ||
                              widget.showCenterTick;
                          if (canReset &&
                              (nowMs - _lastTapDownMs) <= 320 &&
                              (d.localPosition.dx - _lastTapDownX).abs() <=
                                  14.0) {
                            _lastTapDownMs = 0;
                            _lastTapValue = null;
                            _resetToDefault();
                            return;
                          }
                          _lastTapDownMs = nowMs;
                          _lastTapDownX = d.localPosition.dx;
                          _lastTapValue = _updateFromLocalX(
                            d.localPosition.dx,
                            width,
                          );
                        }
                      : null,
                  onTapUp: _enabled
                      ? (_) {
                          final endVal = _lastTapValue;
                          _lastTapValue = null;
                          if (endVal != null) {
                            widget.onChangeEnd?.call(endVal);
                          }
                        }
                      : null,
                  onTapCancel: _enabled
                      ? () {
                          _lastTapValue = null;
                        }
                      : null,
                  onHorizontalDragStart: _enabled
                      ? (d) {
                          _focusNode.requestFocus();
                          _lastTapValue = null;
                          setState(() => _dragging = true);
                          _lastDragValue = _updateFromLocalX(
                            d.localPosition.dx,
                            width,
                          );
                        }
                      : null,
                  onHorizontalDragUpdate: _enabled
                      ? (d) {
                          _lastDragValue = _updateFromLocalX(
                            d.localPosition.dx,
                            width,
                          );
                        }
                      : null,
                  onHorizontalDragEnd: _enabled
                      ? (_) {
                          final endVal = _lastDragValue ?? _snap(widget.value);
                          _lastDragValue = null;
                          setState(() => _dragging = false);
                          widget.onChangeEnd?.call(endVal);
                        }
                      : null,
                  onHorizontalDragCancel: _enabled
                      ? () {
                          final endVal = _lastDragValue;
                          _lastDragValue = null;
                          setState(() => _dragging = false);
                          if (endVal != null) {
                            widget.onChangeEnd?.call(endVal);
                          }
                        }
                      : null,
                  child: DecoratedBox(
                    position: DecorationPosition.foreground,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(2.5),
                      border: Border.all(
                        color: _focused
                            ? AppColors.accentText
                            : Colors.transparent,
                        width: 1.5,
                      ),
                    ),
                    child: SizedBox(
                      width: width,
                      height: widget.height,
                      child: CustomPaint(
                        painter: _StudioSliderPainter(
                          fraction: t,
                          enabled: _enabled,
                          hovered: _hovered,
                          dragging: _dragging,
                          showCenterTick: widget.showCenterTick,
                          divisions:
                              (widget.divisions != null &&
                                  widget.divisions! <= 20)
                              ? widget.divisions
                              : null,
                          activeColor: active,
                          inactiveColor: inactive,
                          thumbRingColor: ring,
                          thumbCoreColor: core,
                          thumbRadius: widget.thumbRadius,
                          flatTheme: AppColors.noGradients,
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _StudioSliderPainter extends CustomPainter {
  final double fraction;
  final bool enabled;
  final bool hovered;
  final bool dragging;
  final bool showCenterTick;
  final int? divisions;
  final Color activeColor;
  final Color inactiveColor;
  final Color thumbRingColor;
  final Color thumbCoreColor;
  final double thumbRadius;
  final bool flatTheme;

  const _StudioSliderPainter({
    required this.fraction,
    required this.enabled,
    required this.hovered,
    required this.dragging,
    required this.showCenterTick,
    required this.divisions,
    required this.activeColor,
    required this.inactiveColor,
    required this.thumbRingColor,
    required this.thumbCoreColor,
    required this.thumbRadius,
    this.flatTheme = false,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final cy = size.height * 0.5;
    final pad = thumbRadius + 2.0;
    final trackLeft = pad;
    final trackRight = math.max(pad + 1.0, size.width - pad);
    final trackW = trackRight - trackLeft;
    final thumbX = trackLeft + fraction.clamp(0.0, 1.0) * trackW;

    // Optional center detent tick (exact geometric center of track!)
    if (showCenterTick) {
      final centerX = trackLeft + trackW * 0.5;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(
            center: Offset(centerX, cy),
            width: 1.5,
            height: 13.0,
          ),
          const Radius.circular(0.75),
        ),
        Paint()..color = Colors.white.withValues(alpha: enabled ? 0.28 : 0.12),
      );
    }

    // Optional discrete division ticks (when divisions <= 20)
    if (divisions != null && divisions! > 1 && divisions! <= 20) {
      final tickPaint = Paint()
        ..color = Colors.white.withValues(alpha: enabled ? 0.18 : 0.08)
        ..strokeWidth = 1.0;
      for (int i = 0; i <= divisions!; i++) {
        final tx = trackLeft + (i / divisions!) * trackW;
        canvas.drawLine(
          Offset(tx, cy + 5.5),
          Offset(tx, cy + 8.5),
          tickPaint,
        );
      }
    }

    // Recessed hardware fader track groove
    const double grooveH = 4.0;
    final grooveRect = Rect.fromLTRB(
      trackLeft,
      cy - grooveH * 0.5,
      trackRight,
      cy + grooveH * 0.5,
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(grooveRect, const Radius.circular(1.5)),
      Paint()..color = const Color(0xFF090B0E),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(grooveRect, const Radius.circular(1.5)),
      Paint()
        ..color = enabled ? inactiveColor : inactiveColor.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8,
    );

    // Active illuminated track fill
    if (thumbX > trackLeft + 0.5) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(trackLeft + 0.5, cy - 1.4, thumbX, cy + 1.4),
          const Radius.circular(1.0),
        ),
        Paint()
          ..color = enabled
              ? activeColor
              : activeColor.withValues(alpha: 0.35),
      );
    }

    // Machined hardware mixing-desk fader cap
    final double capW = math.max(9.0, thumbRadius * 1.45);
    final double capH = math.min(size.height - 2.0, math.max(12.0, thumbRadius * 2.05));
    final capRect = Rect.fromCenter(
      center: Offset(thumbX, cy),
      width: capW,
      height: capH,
    );
    // Drop shadow under fader cap
    canvas.drawRRect(
      RRect.fromRectAndRadius(capRect.shift(const Offset(0, 1.0)), const Radius.circular(2.0)),
      Paint()..color = Colors.black.withValues(alpha: 0.55),
    );
    if (flatTheme) {
      // Strictly flat solid fader cap (zero gradients for Blood Red OLED)
      canvas.drawRRect(
        RRect.fromRectAndRadius(capRect, const Radius.circular(2.0)),
        Paint()
          ..color = enabled
              ? (dragging || hovered ? const Color(0xFF1A1A1A) : const Color(0xFF0A0A0A))
              : const Color(0xFF0A0A0A),
      );
    } else {
      // Brushed metallic fader body gradient
      final capGrad = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: enabled
            ? [
                dragging || hovered ? const Color(0xFF6B7280) : const Color(0xFF4F5563),
                const Color(0xFF2F333C),
                const Color(0xFF1F2229),
              ]
            : const [Color(0xFF2A2D34), Color(0xFF1D1F25)],
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(capRect, const Radius.circular(2.0)),
        Paint()..shader = capGrad.createShader(capRect),
      );
    }
    // Crisp metallic bevel outline
    canvas.drawRRect(
      RRect.fromRectAndRadius(capRect, const Radius.circular(2.0)),
      Paint()
        ..color = enabled
            ? (dragging
                ? activeColor
                : (hovered ? const Color(0xFFD4D8E2) : thumbRingColor))
            : const Color(0xFF333640)
        ..style = PaintingStyle.stroke
        ..strokeWidth = dragging ? 1.2 : 0.9,
    );
    // Engraved center indicator line (accent glow on hardware cap)
    canvas.drawLine(
      Offset(thumbX, capRect.top + 2.5),
      Offset(thumbX, capRect.bottom - 2.5),
      Paint()
        ..color = enabled
            ? thumbCoreColor
            : thumbCoreColor.withValues(alpha: 0.35)
        ..strokeWidth = 1.8
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(covariant _StudioSliderPainter old) =>
      old.fraction != fraction ||
      old.divisions != divisions ||
      old.enabled != enabled ||
      old.hovered != hovered ||
      old.dragging != dragging ||
      old.showCenterTick != showCenterTick ||
      old.activeColor != activeColor ||
      old.inactiveColor != inactiveColor ||
      old.thumbRingColor != thumbRingColor ||
      old.thumbCoreColor != thumbCoreColor ||
      old.thumbRadius != thumbRadius ||
      old.flatTheme != flatTheme;
}
