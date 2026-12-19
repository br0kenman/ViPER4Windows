import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/widgets/eq_filter_icons.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/studio_knob.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

/// Docked selected-band console for Parametric EQ.
///
/// Zero scrolling required: houses 3 machined rotary encoders (`FREQ`, `GAIN`,
/// `Q`), vector filter shape selector (`EqFilterShape.peqOrder`), slope pills
/// (`6..48 dB/oct`), M/S channel routing (`ST/M/S/L/R`), and surgical band
/// actions (`Bypass`, `Solo`, `Invert`, `Snap to Musical Note`).
class EqBandInspector extends StatelessWidget {
  final int bandIndex;
  final PeqBand band;
  final bool enabled;
  final bool isSoloed;
  final ValueChanged<double> onFreqChanged;
  final ValueChanged<double> onGainChanged;
  final ValueChanged<double> onQChanged;
  final ValueChanged<EqFilterShape> onShapeChanged;
  final ValueChanged<int> onSlopeChanged;
  final ValueChanged<int> onChannelModeChanged;
  final VoidCallback onToggleBandEnabled;
  final VoidCallback onToggleSolo;
  final VoidCallback onInvertBand;
  final VoidCallback onSnapToNote;

  const EqBandInspector({
    super.key,
    required this.bandIndex,
    required this.band,
    required this.enabled,
    required this.isSoloed,
    required this.onFreqChanged,
    required this.onGainChanged,
    required this.onQChanged,
    required this.onShapeChanged,
    required this.onSlopeChanged,
    required this.onChannelModeChanged,
    required this.onToggleBandEnabled,
    required this.onToggleSolo,
    required this.onInvertBand,
    required this.onSnapToNote,
  });

  static const List<(int, String, Color)> _channelModes = [
    (0, 'ST', Color(0xFFE2E8F0)),
    (1, 'M', Color(0xFF22C55E)),
    (2, 'S', Color(0xFF38BDF8)),
    (3, 'L', Color(0xFFF59E0B)),
    (4, 'R', Color(0xFFF97316)),
  ];

  static const List<(int, String)> _slopes = [
    (1, '6dB'),
    (0, '12dB'),
    (2, '24dB'),
    (3, '36dB'),
    (4, '48dB'),
  ];

  @override
  Widget build(BuildContext context) {
    final shape = EqFilterShape.fromPeqType(band.typeIndex);
    final noteName = VizMath.freqToNote(band.frequency).split(' ').first;
    final bandColor = _channelModes[band.channelMode.clamp(0, 4)].$3;
    final activeAccent = band.channelMode == 0 ? AppColors.accent : bandColor;

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: AppColors.panelBackground,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: band.enabled ? AppColors.hairline : AppColors.danger.withValues(alpha: 0.35),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 680;
          final knobs = Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              StudioKnob(
                label: 'FREQ',
                value: band.frequency.clamp(20.0, 20000.0),
                min: 20.0,
                max: 20000.0,
                defaultValue: 1000.0,
                logarithmic: true,
                size: narrow ? 40.0 : 44.0,
                decimals: 0,
                unit: 'Hz',
                accentColor: activeAccent,
                valueFormatter: (v) => VizMath.formatFreq(v),
                onChanged: enabled ? onFreqChanged : null,
              ),
              SizedBox(width: narrow ? 8 : 12),
              StudioKnob(
                label: 'GAIN',
                value: band.gain.clamp(-24.0, 24.0),
                min: -24.0,
                max: 24.0,
                defaultValue: 0.0,
                bipolar: true,
                size: narrow ? 40.0 : 44.0,
                decimals: 1,
                unit: 'dB',
                accentColor: activeAccent,
                valueFormatter: (v) => '${v >= 0 ? "+" : ""}${v.toStringAsFixed(1)} dB',
                onChanged: enabled ? onGainChanged : null,
              ),
              SizedBox(width: narrow ? 8 : 12),
              StudioKnob(
                label: 'Q',
                value: band.q.clamp(0.1, 10.0),
                min: 0.1,
                max: 10.0,
                defaultValue: 1.0,
                logarithmic: true,
                size: narrow ? 40.0 : 44.0,
                decimals: 2,
                accentColor: activeAccent,
                valueFormatter: (v) => v.toStringAsFixed(2),
                onChanged: enabled ? onQChanged : null,
              ),
            ],
          );

          final controls = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Row 1: Vector Filter Shapes + Band Quick Actions
              Wrap(
                spacing: 4,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  for (final s in EqFilterShape.peqOrder)
                    Tooltip(
                      message: s.label,
                      child: StudioPressable(
                        semanticLabel: 'Filter shape ${s.label}',
                        selected: shape == s,
                        borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                        onPressed: enabled ? () => onShapeChanged(s) : null,
                        builder: (context, hovered, pressed, focused) {
                          return AnimatedContainer(
                            duration: const Duration(milliseconds: 100),
                            width: 28,
                            height: 24,
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: shape == s
                                  ? AppColors.accent
                                  : (hovered && enabled
                                        ? AppColors.surfaceHover
                                        : AppColors.recessedSurface),
                              borderRadius: BorderRadius.circular(2.5),
                              border: Border.all(
                                color: focused || shape == s
                                    ? AppColors.accent
                                    : (hovered && enabled
                                          ? AppColors.hairlineHover
                                          : AppColors.hairline),
                                width: 0.8,
                              ),
                            ),
                            child: EqFilterShapeIcon(
                              shape: s,
                              selected: shape == s,
                              size: 16,
                            ),
                          );
                        },
                      ),
                    ),
                  const SizedBox(width: 4),
                  _actionPill(
                    key: const ValueKey('peq_band_power_toggle'),
                    label: band.enabled
                        ? '⏻ B${bandIndex + 1} ON'
                        : '⏻ B${bandIndex + 1} OFF',
                    sizerSamples: const ['⏻ B10 OFF', '⏻ B10 ON'],
                    active: band.enabled,
                    color: band.enabled ? AppColors.success : AppColors.danger,
                    tooltip: band.enabled
                        ? 'Turn Band ${bandIndex + 1} OFF (Ctrl+Click node)'
                        : 'Turn Band ${bandIndex + 1} ON (Ctrl+Click node)',
                    onTap: onToggleBandEnabled,
                  ),
                  _actionPill(
                    label: isSoloed ? 'SOLOING' : 'SOLO',
                    sizerSamples: const ['SOLOING', 'SOLO'],
                    active: isSoloed,
                    color: const Color(0xFFFACC15),
                    tooltip: 'Audition Band ${bandIndex + 1} solo (or Alt+Drag node)',
                    onTap: onToggleSolo,
                  ),
                  _actionPill(
                    label: '×−1',
                    active: false,
                    color: AppColors.warning,
                    tooltip: 'Invert Band ${bandIndex + 1} gain',
                    onTap: onInvertBand,
                  ),
                  _actionPill(
                    label: noteName,
                    sizerSamples: const ['C#10'],
                    active: false,
                    color: const Color(0xFF38BDF8),
                    tooltip: 'Snap frequency to nearest musical pitch ($noteName)',
                    onTap: onSnapToNote,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              // Row 2: Slope (6..48 dB/oct) + M/S Channel Routing
              Wrap(
                spacing: 4,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    'SLOPE',
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      color: AppColors.subtitleText,
                    ),
                  ),
                  for (final sl in _slopes)
                    _actionPill(
                      label: sl.$2,
                      active: band.slope == sl.$1,
                      color: AppColors.accent,
                      tooltip: 'Filter slope ${sl.$2}/oct',
                      onTap: () => onSlopeChanged(sl.$1),
                    ),
                  const SizedBox(width: 6),
                  Text(
                    'CH',
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 9,
                      fontWeight: FontWeight.w700,
                      color: AppColors.subtitleText,
                    ),
                  ),
                  for (final ch in _channelModes)
                    _actionPill(
                      label: ch.$2,
                      active: band.channelMode == ch.$1,
                      color: ch.$3,
                      tooltip: 'Band routing: ${ch.$2}',
                      onTap: () => onChannelModeChanged(ch.$1),
                    ),
                ],
              ),
            ],
          );

          if (narrow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(child: knobs),
                const SizedBox(height: 8),
                controls,
              ],
            );
          }

          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              knobs,
              const SizedBox(width: 14),
              Container(width: 1, height: 64, color: AppColors.divider),
              const SizedBox(width: 14),
              Expanded(child: controls),
            ],
          );
        },
      ),
    );
  }

  Widget _actionPill({
    Key? key,
    required String label,
    List<String>? sizerSamples,
    required bool active,
    required Color color,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    final textStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 9.5,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
      color: active ? AppColors.enabledText : AppColors.subtitleText,
    );
    return StudioPressable(
      key: key,
      onPressed: enabled ? onTap : null,
      tooltip: tooltip,
      semanticLabel: tooltip,
      semanticSelected: active,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _, _) => Container(
        height: 22,
        padding: const EdgeInsets.symmetric(horizontal: 7),
        decoration: BoxDecoration(
          color: active
              ? color.withValues(alpha: 0.22)
              : (enabled && hovered
                    ? AppColors.surfaceElevated
                    : AppColors.recessedSurface),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: active
                ? color
                : (enabled && hovered
                      ? AppColors.hairlineHover
                      : AppColors.hairline),
            width: 0.8,
          ),
        ),
        child: Center(
          widthFactor: 1.0,
          child: sizerSamples == null
              ? Text(label, style: textStyle)
              : LockedTextWidth(
                  sizerSamples: sizerSamples,
                  style: textStyle,
                  child: Text(
                    label,
                    maxLines: 1,
                    softWrap: false,
                    style: textStyle,
                  ),
                ),
        ),
      ),
    );
  }
}

/// Docked rotary-encoder console for 8-band Dynamic EQ (`FREQ`, `GAIN`, `Q`,
/// `THRESH`, `ATK`, `REL` + typed [EqFilterShape.dynEqOrder] selector).
class DynEqBandInspector extends StatelessWidget {
  final int bandIndex;
  final int freqHz;
  final int minFreqHz;
  final int maxFreqHz;
  final int gainTenths;
  final int qHundredths;
  final int thresholdTenths;
  final int attackMs;
  final int releaseMs;
  final int filterType;
  final bool enabled;
  final ValueChanged<int> onFreqChanged;
  final ValueChanged<int> onGainTenthsChanged;
  final ValueChanged<int> onQHundredthsChanged;
  final ValueChanged<int> onThresholdTenthsChanged;
  final ValueChanged<int> onAttackMsChanged;
  final ValueChanged<int> onReleaseMsChanged;
  final ValueChanged<EqFilterShape> onShapeChanged;

  const DynEqBandInspector({
    super.key,
    required this.bandIndex,
    required this.freqHz,
    required this.minFreqHz,
    required this.maxFreqHz,
    required this.gainTenths,
    required this.qHundredths,
    required this.thresholdTenths,
    required this.attackMs,
    required this.releaseMs,
    required this.filterType,
    required this.enabled,
    required this.onFreqChanged,
    required this.onGainTenthsChanged,
    required this.onQHundredthsChanged,
    required this.onThresholdTenthsChanged,
    required this.onAttackMsChanged,
    required this.onReleaseMsChanged,
    required this.onShapeChanged,
  });

  @override
  Widget build(BuildContext context) {
    final shape = EqFilterShape.fromDynEqType(filterType);
    // Preserve monotonic neighbor bounds safely even if min >= max.
    final safeMin = minFreqHz.clamp(20, 20000).toDouble();
    final safeMax = math.max(safeMin, maxFreqHz.clamp(20, 20000).toDouble());
    final safeFreq = freqHz.toDouble().clamp(safeMin, safeMax);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      decoration: BoxDecoration(
        color: AppColors.panelBackground,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              StudioKnob(
                label: 'FREQ',
                value: safeFreq,
                min: safeMin,
                max: safeMax,
                logarithmic: safeMax > safeMin,
                size: 40,
                decimals: 0,
                unit: 'Hz',
                valueFormatter: (v) => VizMath.formatFreq(v),
                onChanged: (enabled && safeMax > safeMin)
                    ? (v) => onFreqChanged(v.round().clamp(minFreqHz, maxFreqHz))
                    : null,
              ),
              StudioKnob(
                label: 'GAIN',
                value: gainTenths.toDouble().clamp(-120.0, 120.0),
                min: -120.0,
                max: 120.0,
                defaultValue: 0.0,
                bipolar: true,
                size: 40,
                decimals: 1,
                unit: 'dB',
                toDisplay: (r) => r / 10.0,
                fromDisplay: (d) => d * 10.0,
                valueFormatter: (v) => '${v >= 0 ? "+" : ""}${(v / 10).toStringAsFixed(1)} dB',
                onChanged: enabled ? (v) => onGainTenthsChanged(v.round()) : null,
              ),
              StudioKnob(
                label: 'Q',
                value: qHundredths.toDouble().clamp(50.0, 800.0),
                min: 50.0,
                max: 800.0,
                defaultValue: 150.0,
                logarithmic: true,
                size: 40,
                decimals: 2,
                toDisplay: (r) => r / 100.0,
                fromDisplay: (d) => d * 100.0,
                valueFormatter: (v) => (v / 100).toStringAsFixed(2),
                onChanged: enabled ? (v) => onQHundredthsChanged(v.round()) : null,
              ),
              StudioKnob(
                label: 'THRESH',
                value: thresholdTenths.toDouble().clamp(-600.0, 0.0),
                min: -600.0,
                max: 0.0,
                defaultValue: -250.0,
                size: 40,
                decimals: 1,
                unit: 'dB',
                accentColor: const Color(0xFF38BDF8),
                toDisplay: (r) => r / 10.0,
                fromDisplay: (d) => d * 10.0,
                valueFormatter: (v) => '${(v / 10).toStringAsFixed(1)} dB',
                onChanged: enabled ? (v) => onThresholdTenthsChanged(v.round()) : null,
              ),
              StudioKnob(
                label: 'ATK',
                value: attackMs.toDouble().clamp(1.0, 100.0),
                min: 1.0,
                max: 100.0,
                defaultValue: 10.0,
                logarithmic: true,
                size: 40,
                decimals: 0,
                unit: 'ms',
                valueFormatter: (v) => '${v.round()} ms',
                onChanged: enabled ? (v) => onAttackMsChanged(v.round()) : null,
              ),
              StudioKnob(
                label: 'REL',
                value: releaseMs.toDouble().clamp(10.0, 500.0),
                min: 10.0,
                max: 500.0,
                defaultValue: 100.0,
                logarithmic: true,
                size: 40,
                decimals: 0,
                unit: 'ms',
                valueFormatter: (v) => '${v.round()} ms',
                onChanged: enabled ? (v) => onReleaseMsChanged(v.round()) : null,
              ),
              // Typed Dynamic EQ filter shapes (uses EqFilterShape.fromDynEqType!)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'FILTER SHAPE',
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 8.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.disabledText,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 4,
                    runSpacing: 4,
                    children: [
                      for (final s in EqFilterShape.dynEqOrder)
                        Tooltip(
                          message: s.label,
                          child: StudioPressable(
                            semanticLabel: 'Dynamic filter shape ${s.label}',
                            selected: shape == s,
                            borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                            onPressed: enabled ? () => onShapeChanged(s) : null,
                            builder: (context, hovered, pressed, focused) {
                              return AnimatedContainer(
                                duration: const Duration(milliseconds: 100),
                                width: 28,
                                height: 24,
                                alignment: Alignment.center,
                                decoration: BoxDecoration(
                                  color: shape == s
                                      ? AppColors.accent
                                      : (hovered && enabled
                                            ? AppColors.surfaceHover
                                            : AppColors.recessedSurface),
                                  borderRadius: BorderRadius.circular(2.5),
                                  border: Border.all(
                                    color: focused || shape == s
                                        ? AppColors.accent
                                        : (hovered && enabled
                                              ? AppColors.hairlineHover
                                              : AppColors.hairline),
                                    width: 0.8,
                                  ),
                                ),
                                child: EqFilterShapeIcon(
                                  shape: s,
                                  selected: shape == s,
                                  size: 16,
                                ),
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}
