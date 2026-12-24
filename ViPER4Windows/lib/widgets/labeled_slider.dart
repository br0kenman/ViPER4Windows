import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/widgets/number_input_dialog.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_slider.dart';

class LabeledSlider extends StatelessWidget {
  final String label;
  final double value;
  final double min;
  final double max;
  final int? divisions;
  final String Function(double)? valueFormatter;
  final ValueChanged<double> onChanged;
  final ValueChanged<double>? onChangeEnd;
  final bool enabled;
  final double labelWidth;
  final double valueWidth;
  final int decimals;
  final String unit;
  final double Function(double raw)? toDisplay;
  final double Function(double display)? fromDisplay;
  final bool editable;
  final bool showCenterTick;
  final double? defaultValue;

  const LabeledSlider({
    super.key,
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    this.divisions,
    this.valueFormatter,
    required this.onChanged,
    this.onChangeEnd,
    this.enabled = true,
    this.labelWidth = 104,
    this.valueWidth = 78,
    this.decimals = 0,
    this.unit = '',
    this.toDisplay,
    this.fromDisplay,
    this.editable = true,
    this.showCenterTick = false,
    this.defaultValue,
  });

  @override
  Widget build(BuildContext context) {
    final displayValue =
        valueFormatter?.call(value) ?? value.toStringAsFixed(0);
    final canEdit = enabled && editable;

    final textScale = (MediaQuery.textScalerOf(context).scale(14.0) / 14.0)
        .clamp(1.0, 1.45);
    final effectiveValueWidth = (valueWidth * textScale).ceilToDouble();

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: labelWidth,
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              maxLines: 2,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w500,
                color: enabled ? AppColors.subtitleText : AppColors.disabledText,
              ),
            ),
          ),
          Expanded(
            child: StudioSlider(
              value: value.clamp(min, max).toDouble(),
              min: min,
              max: max,
              divisions: divisions,
              showCenterTick: showCenterTick,
              defaultValue: defaultValue,
              semanticLabel: label,
              onChanged: enabled ? onChanged : null,
              onChangeEnd: enabled ? onChangeEnd : null,
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: effectiveValueWidth,
            child: StudioPressable(
              onPressed: canEdit ? () => _showEditDialog(context) : null,
              semanticLabel: 'Edit $label ($displayValue)',
              focusBorderRadius: BorderRadius.circular(2.5),
              builder: (_, hovered, pressed, _) => Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 3,
                ),
                decoration: BoxDecoration(
                  color: canEdit
                      ? (pressed || hovered
                            ? AppColors.surfaceElevated
                            : AppColors.recessedSurface.withValues(alpha: 0.7))
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(2.5),
                  border: Border.all(
                    color: canEdit
                        ? (hovered
                              ? AppColors.hairlineHover
                              : AppColors.hairline)
                        : Colors.transparent,
                  ),
                ),
                child: Text(
                  displayValue,
                  textAlign: TextAlign.right,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 11.0,
                    fontWeight: FontWeight.w600,
                    fontFamily: 'Consolas',
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: canEdit
                        ? AppColors.enabledText
                        : enabled
                        ? AppColors.subtitleText
                        : AppColors.disabledText,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _showEditDialog(BuildContext context) {
    final double Function(double) toDisp = toDisplay ?? (v) => v;
    final double Function(double) fromDisp = fromDisplay ?? (v) => v;
    final a = toDisp(min);
    final b = toDisp(max);
    NumberInputDialog.show(
      context,
      label: label,
      value: toDisp(value.clamp(min, max).toDouble()),
      min: a < b ? a : b,
      max: a < b ? b : a,
      decimals: decimals,
      unit: unit,
      onCommit: (display) {
        final raw = fromDisp(display).clamp(min, max).toDouble();
        onChanged(raw);
        onChangeEnd?.call(raw);
      },
    );
  }
}
