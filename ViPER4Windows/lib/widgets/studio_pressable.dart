import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:viper4windows/theme/app_colors.dart';

/// Keyboard-accessible, semantic pressable primitive for machined console
/// controls.
///
/// Replaces mouse-only `GestureDetector` widgets with full Tab focus traversal,
/// `Enter` / `Space` activation, visible high-contrast focus ring, distinct
/// hover/pressed states, pointer cursor (`SystemMouseCursors.click` when
/// enabled, `SystemMouseCursors.forbidden` when disabled), and accessibility
/// `Semantics`, while keeping border thickness constant (`0.0px` layout shift).
class StudioPressable extends StatefulWidget {
  final VoidCallback? onPressed;
  final VoidCallback? onSecondaryTap;
  final String? tooltip;
  final String? semanticLabel;
  final bool? semanticSelected;
  final bool? selected;
  final bool? semanticToggled;
  final bool canRequestFocus;
  final bool focusable;
  final BorderRadiusGeometry focusBorderRadius;
  final BorderRadiusGeometry? borderRadius;
  final MouseCursor? cursor;
  final Widget Function(
    BuildContext context,
    bool hovered,
    bool pressed,
    bool focused,
  ) builder;

  const StudioPressable({
    super.key,
    required this.onPressed,
    this.onSecondaryTap,
    this.tooltip,
    this.semanticLabel,
    this.semanticSelected,
    this.selected,
    this.semanticToggled,
    this.canRequestFocus = true,
    this.focusable = true,
    this.focusBorderRadius = const BorderRadius.all(Radius.circular(2.5)),
    this.borderRadius,
    this.cursor,
    required this.builder,
  });

  @override
  State<StudioPressable> createState() => _StudioPressableState();
}

class _StudioPressableState extends State<StudioPressable> {
  bool _hovered = false;
  bool _pressed = false;
  bool _focused = false;

  bool get _enabled => widget.onPressed != null || widget.onSecondaryTap != null;

  void _trigger() {
    widget.onPressed?.call();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _enabled;
    final allowFocus = enabled && widget.focusable && widget.canRequestFocus;

    Widget core = FocusableActionDetector(
      enabled: allowFocus,
      mouseCursor: enabled
          ? (widget.cursor ?? SystemMouseCursors.click)
          : SystemMouseCursors.forbidden,
      onShowHoverHighlight: (v) {
        if (mounted && _hovered != v) setState(() => _hovered = v);
      },
      onShowFocusHighlight: (v) {
        if (mounted && _focused != v) setState(() => _focused = v);
      },
      shortcuts: allowFocus
          ? const <ShortcutActivator, Intent>{
              SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
              SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
            }
          : null,
      actions: allowFocus
          ? <Type, Action<Intent>>{
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  _trigger();
                  return null;
                },
              ),
            }
          : null,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: enabled ? widget.onPressed : null,
        onSecondaryTap: enabled ? widget.onSecondaryTap : null,
        onTapDown: enabled
            ? (_) {
                if (!_pressed) setState(() => _pressed = true);
              }
            : null,
        onTapUp: enabled
            ? (_) {
                if (_pressed) setState(() => _pressed = false);
              }
            : null,
        onTapCancel: enabled
            ? () {
                if (_pressed) setState(() => _pressed = false);
              }
            : null,
        child: DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: BoxDecoration(
            borderRadius: widget.borderRadius ?? widget.focusBorderRadius,
            border: Border.all(
              color: _focused ? AppColors.accentText : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: widget.builder(context, _hovered, _pressed, _focused),
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      core = Tooltip(message: widget.tooltip!, child: core);
    }

    return Semantics(
      button: true,
      enabled: enabled,
      selected: widget.semanticSelected ?? widget.selected,
      toggled: widget.semanticToggled,
      label: widget.semanticLabel ?? widget.tooltip,
      child: core,
    );
  }
}

/// Momentary press-and-hold console button (such as `HOLD DRY`) that works via
/// both pointer press/release and keyboard (`Space`/`Enter` press/release).
class StudioHoldButton extends StatefulWidget {
  final ValueChanged<bool> onHoldChanged;
  final String? tooltip;
  final String? semanticLabel;
  final bool active;
  final BorderRadiusGeometry focusBorderRadius;
  final Widget Function(
    BuildContext context,
    bool hovered,
    bool focused,
  ) builder;

  const StudioHoldButton({
    super.key,
    required this.onHoldChanged,
    required this.active,
    this.tooltip,
    this.semanticLabel,
    this.focusBorderRadius = const BorderRadius.all(Radius.circular(2.5)),
    required this.builder,
  });

  @override
  State<StudioHoldButton> createState() => _StudioHoldButtonState();
}

class _StudioHoldButtonState extends State<StudioHoldButton> {
  bool _hovered = false;
  bool _focused = false;
  bool _keyHeld = false;
  bool _pointerHeld = false;

  bool get _isHeld => _keyHeld || _pointerHeld;

  void _setHeld({bool? keyHeld, bool? pointerHeld}) {
    final wasHeld = _isHeld;
    if (keyHeld != null) _keyHeld = keyHeld;
    if (pointerHeld != null) _pointerHeld = pointerHeld;
    final nowHeld = _isHeld;
    if (wasHeld != nowHeld) {
      widget.onHoldChanged(nowHeld);
    }
  }

  @override
  void dispose() {
    if (_isHeld) {
      _keyHeld = false;
      _pointerHeld = false;
      final cb = widget.onHoldChanged;
      WidgetsBinding.instance.addPostFrameCallback((_) => cb(false));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    Widget core = Focus(
      onFocusChange: (hasFocus) {
        if (mounted && _focused != hasFocus) setState(() => _focused = hasFocus);
        if (!hasFocus) _setHeld(keyHeld: false);
      },
      onKeyEvent: (_, event) {
        final isTriggerKey =
            event.logicalKey == LogicalKeyboardKey.space ||
            event.logicalKey == LogicalKeyboardKey.enter;
        if (!isTriggerKey) return KeyEventResult.ignored;
        if (event is KeyDownEvent) {
          _setHeld(keyHeld: true);
          return KeyEventResult.handled;
        }
        if (event is KeyUpEvent) {
          _setHeld(keyHeld: false);
          return KeyEventResult.handled;
        }
        return KeyEventResult.handled;
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Listener(
          onPointerDown: (_) => _setHeld(pointerHeld: true),
          onPointerUp: (_) => _setHeld(pointerHeld: false),
          onPointerCancel: (_) => _setHeld(pointerHeld: false),
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: widget.focusBorderRadius,
              border: Border.all(
                color: _focused ? AppColors.accentText : Colors.transparent,
                width: 1.5,
              ),
            ),
            child: widget.builder(context, _hovered, _focused),
          ),
        ),
      ),
    );

    if (widget.tooltip != null && widget.tooltip!.isNotEmpty) {
      core = Tooltip(message: widget.tooltip!, child: core);
    }

    return Semantics(
      button: true,
      toggled: widget.active,
      label: widget.semanticLabel ?? widget.tooltip,
      child: core,
    );
  }
}
