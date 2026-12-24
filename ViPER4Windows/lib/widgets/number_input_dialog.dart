import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/theme/app_colors.dart';

class NumberInputDialog extends StatefulWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final int decimals;
  final String unit;
  final ValueChanged<double> onCommit;

  const NumberInputDialog({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.decimals,
    required this.unit,
    required this.onCommit,
  });

  static Future<void> show(
    BuildContext context, {
    required String label,
    required double value,
    required double min,
    required double max,
    int decimals = 0,
    String unit = '',
    required ValueChanged<double> onCommit,
  }) {
    return showDialog(
      context: context,
      barrierDismissible: true,
      builder: (_) => NumberInputDialog(
        label: label,
        value: value,
        min: min,
        max: max,
        decimals: decimals,
        unit: unit,
        onCommit: onCommit,
      ),
    );
  }

  @override
  State<NumberInputDialog> createState() => _NumberInputDialogState();
}

class _NumberInputDialogState extends State<NumberInputDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    final eps = 0.5 * math.pow(10.0, -widget.decimals);
    final normInit = widget.value.abs() < eps ? 0.0 : widget.value;
    _controller = TextEditingController(
      text: normInit.toStringAsFixed(widget.decimals),
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _commit() {
    final parsed = double.tryParse(_controller.text.trim().replaceAll(',', '.'));
    if (parsed != null && parsed.isFinite) {
      final clamped = parsed.clamp(widget.min, widget.max);
      final rawRounded = double.parse(clamped.toStringAsFixed(widget.decimals));
      final rounded = rawRounded == 0.0 ? 0.0 : rawRounded;
      widget.onCommit(rounded);
    }
    Navigator.pop(context);
  }

  void _nudge(int dir, {bool coarse = false}) {
    final baseStep = math.pow(10.0, -widget.decimals).toDouble();
    final step = coarse ? baseStep * 10.0 : baseStep;
    final parsed =
        double.tryParse(_controller.text.trim().replaceAll(',', '.')) ??
            widget.value;
    final next = (parsed + dir * step).clamp(widget.min, widget.max).toDouble();
    final eps = 0.5 * baseStep;
    final normalized = next.abs() < eps ? 0.0 : next;
    final formatted = normalized.toStringAsFixed(widget.decimals);
    _controller.value = TextEditingValue(
      text: formatted,
      selection: TextSelection.collapsed(offset: formatted.length),
    );
  }

  KeyEventResult _handleArrowKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final shift = HardwareKeyboard.instance.logicalKeysPressed.contains(
          LogicalKeyboardKey.shiftLeft,
        ) ||
        HardwareKeyboard.instance.logicalKeysPressed.contains(
          LogicalKeyboardKey.shiftRight,
        );
    if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _nudge(1, coarse: shift);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _nudge(-1, coarse: shift);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.pageUp) {
      _nudge(1, coarse: true);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.pageDown) {
      _nudge(-1, coarse: true);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final l = S.of(context)!;
    final suffix = widget.unit.isEmpty ? '' : ' (${widget.unit})';
    final minStr = widget.min.toStringAsFixed(widget.decimals);
    final maxStr = widget.max.toStringAsFixed(widget.decimals);
    final rangeHint = widget.unit.isEmpty
        ? 'Range: $minStr \u2013 $maxStr'
        : 'Range: $minStr \u2013 $maxStr ${widget.unit}';
    return ContentDialog(
      constraints: const BoxConstraints(maxWidth: 300, maxHeight: 280),
      title: Text('${widget.label}$suffix'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _handleArrowKey,
            child: TextBox(
              controller: _controller,
              autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
              placeholder: '$minStr .. $maxStr',
              onSubmitted: (_) => _commit(),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            rangeHint,
            style: TextStyle(fontSize: 12, color: AppColors.subtitleText),
          ),
        ],
      ),
      actions: [
        Button(onPressed: () => Navigator.pop(context), child: Text(l.cancel)),
        FilledButton(onPressed: _commit, child: Text(l.save)),
      ],
    );
  }
}
