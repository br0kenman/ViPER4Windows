import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:file_picker/file_picker.dart';
import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/eq_presets.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/db_format.dart';
import 'package:viper4windows/utils/ddc_math.dart';
import 'package:viper4windows/widgets/ddc_response_plot.dart';
import 'package:viper4windows/widgets/eq_band_inspector.dart';
import 'package:viper4windows/widgets/eq_filter_icons.dart';
import 'package:viper4windows/widgets/graphic_eq_curve.dart';
import 'package:viper4windows/widgets/labeled_slider.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/number_input_dialog.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

/// Hero Mastering Equalizer Workspace.
///
/// Opens directly into a full-bleed interactive EQ canvas (`GraphicEqCurve`)
/// with inline power-LED sub-engine tabs (`Parametric EQ`, `Dynamic EQ`,
/// `Arbitrary FIR`), zero-scroll docked rotary-encoder band inspection
/// (`EqBandInspector` / `DynEqBandInspector`), and responsive scroll fallback
/// below `440px` stage height.
class EqualizerPage extends StatefulWidget {
  const EqualizerPage({super.key});

  @override
  State<EqualizerPage> createState() => _EqualizerPageState();
}

class _EqualizerPageState extends State<EqualizerPage> {
  int _activeTab = 0; // 0 = Parametric EQ, 1 = Dynamic EQ, 2 = Arbitrary FIR
  bool _peqMatrixView = false; // false = Hardware Knob Console, true = 10-Band Parameter Matrix
  int _peqSelectedBand = 0;
  int? _peqPresetIndex;
  int _dynEqSelectedBand = 0;
  double _peqRangeDb = 18.0; // ±6, ±12, ±18, ±30 dB
  final TextEditingController _arbEqController = TextEditingController();
  final FlyoutController _nodeContextFlyout = FlyoutController();
  final FlyoutController _toolsFlyout = FlyoutController();
  final FlyoutController _presetFlyout = FlyoutController();
  String? _lastSyncedArbEqKernel;

  @override
  void dispose() {
    _arbEqController.dispose();
    _nodeContextFlyout.dispose();
    _toolsFlyout.dispose();
    _presetFlyout.dispose();
    super.dispose();
  }

  static const _presetFreqs = [
    31.0,
    62.0,
    125.0,
    250.0,
    500.0,
    1000.0,
    2000.0,
    4000.0,
    8000.0,
    16000.0,
  ];

  void _resetBands(ViperState state) {
    state.setEqSoloBand(-1);
    state.update((s) {
      s.eq.gainScalePct = 100;
      s.eq.invertCurve = false;
      s.eq.peqBands = [
        PeqBand(frequency: 60.0, gain: 0.0, q: 0.707, typeIndex: 6),
        PeqBand(frequency: 1000.0, gain: 0.0, q: 1.0, typeIndex: 5),
        PeqBand(frequency: 8000.0, gain: 0.0, q: 0.707, typeIndex: 7),
      ];
    });
    setState(() {
      _peqSelectedBand = 0;
      _peqPresetIndex = null;
    });
  }

  void _applyBuiltinPreset(ViperState state, int index) {
    final gains = EqPresets.builtins[index].bands10;
    state.setEqSoloBand(-1);
    state.update((s) {
      s.eq.enabled = true;
      s.eq.peqBands = [
        for (var i = 0; i < _presetFreqs.length; i++)
          PeqBand(
            frequency: _presetFreqs[i],
            gain: gains[i],
            q: 1.41,
            typeIndex: 5,
          ),
      ];
    });
    setState(() {
      _peqPresetIndex = index;
      _peqSelectedBand = 0;
    });
  }

  Future<void> _importEqualizerApoTxt(ViperState state) async {
    try {
      final res = await FilePicker.pickFiles(
        dialogTitle: 'Import EqualizerAPO / REW Parametric EQ (.txt)',
        type: FileType.custom,
        allowedExtensions: ['txt'],
      );
      if (!mounted || res == null || res.files.single.path == null) return;
      final bytes = await File(res.files.single.path!).readAsBytes();
      if (!mounted) return;
      final text = utf8.decode(bytes, allowMalformed: true);
      final parsed = <PeqBand>[];
      // Support Tilt Shelf lines + delegate all standard EqualizerAPO / Oratory / Hangout lines
      // (numbered or unnumbered Filter:, reordered Gain/Fc/Q, comma decimals, TSV tables) to DdcCodec!
      final tiltRx = RegExp(
        r'Filter(?:\s+\d+)?\s*:\s*(ON|OFF)\s+TILT\s+(.*)$',
        caseSensitive: false,
      );
      final fcRx = RegExp(r'\bFc\s+([0-9]+(?:[.,][0-9]+)?)', caseSensitive: false);
      final gainRx = RegExp(r'\bGain\s+([+-]?[0-9]+(?:[.,][0-9]+)?)', caseSensitive: false);
      final qRx = RegExp(r'\bQ\s+([0-9]+(?:[.,][0-9]+)?)', caseSensitive: false);
      String norm(String s) => s.replaceAll(',', '.');

      for (final rawLine in text.split(RegExp(r'\r?\n'))) {
        if (parsed.length >= 10) break;
        final line = rawLine.trim();
        if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) continue;
        final tm = tiltRx.firstMatch(line);
        if (tm != null) {
          final on = (tm.group(1) ?? 'ON').toUpperCase() == 'ON';
          final rest = tm.group(2) ?? '';
          final fcRaw = double.tryParse(norm(fcRx.firstMatch(rest)?.group(1) ?? ''));
          final gainRaw = double.tryParse(norm(gainRx.firstMatch(rest)?.group(1) ?? ''));
          final qRaw = double.tryParse(norm(qRx.firstMatch(rest)?.group(1) ?? ''));
          if (fcRaw != null && fcRaw.isFinite) {
            parsed.add(PeqBand(
              frequency: fcRaw.clamp(20.0, 20000.0),
              gain: ((gainRaw != null && gainRaw.isFinite) ? gainRaw : 0.0).clamp(-24.0, 24.0),
              q: ((qRaw != null && qRaw.isFinite) ? qRaw : 0.707).clamp(0.1, 10.0),
              typeIndex: 8,
              enabled: on,
            ));
          }
          continue;
        }
        final single = DdcCodec.parseParametricEqText(line);
        for (final pt in single.points) {
          if (parsed.length >= 10) break;
          final typeIdx = switch (pt.type) {
            DdcFilterType.lowPass => 0,
            DdcFilterType.highPass => 1,
            DdcFilterType.bandPass1 || DdcFilterType.bandPass2 => 2,
            DdcFilterType.notch => 3,
            DdcFilterType.allPass => 4,
            DdcFilterType.lowShelf => 6,
            DdcFilterType.highShelf => 7,
            _ => 5,
          };
          parsed.add(PeqBand(
            frequency: pt.freqHz.clamp(20.0, 20000.0),
            gain: pt.gainDb.clamp(-24.0, 24.0),
            q: pt.qFactor.clamp(0.1, 10.0),
            typeIndex: typeIdx,
            enabled: pt.enabled,
          ));
        }
      }
      if (parsed.isEmpty || !mounted) return;
      state.setEqSoloBand(-1);
      state.update((s) {
        s.eq.enabled = true;
        s.eq.peqBands = parsed;
      });
      setState(() {
        _peqSelectedBand = 0;
        _peqPresetIndex = null;
      });
      displayInfoBar(
        context,
        builder: (_, close) => InfoBar(
          title: Text('Imported ${parsed.length} EqualizerAPO bands'),
          severity: InfoBarSeverity.success,
          action: IconButton(icon: const Icon(FluentIcons.clear), onPressed: close),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      displayInfoBar(
        context,
        builder: (_, close) => InfoBar(
          title: Text('Import failed: $e'),
          severity: InfoBarSeverity.error,
          action: IconButton(icon: const Icon(FluentIcons.clear), onPressed: close),
        ),
      );
    }
  }

  Future<void> _exportEqualizerApoTxt(ViperState state) async {
    try {
      final outPath = await FilePicker.saveFile(
        dialogTitle: 'Export EqualizerAPO Parametric EQ (.txt)',
        fileName: 'ViPER4Windows_PEQ.txt',
        allowedExtensions: ['txt'],
        type: FileType.custom,
      );
      if (!mounted || outPath == null) return;
      final sb = StringBuffer()
        ..writeln('# Exported from ViPER4Windows Pro Audio Mastering EQ')
        ..writeln('Preamp: 0.0 dB');
      const codeMap = ['LP', 'HP', 'BP', 'NO', 'AP', 'PK', 'LSQ', 'HSQ', 'TILT'];
      final scale = (state.active.eq.gainScalePct / 100.0) *
          (state.active.eq.invertCurve ? -1.0 : 1.0);
      for (int i = 0; i < state.active.eq.peqBands.length; i++) {
        final b = state.active.eq.peqBands[i];
        final code = codeMap[b.typeIndex.clamp(0, 8)];
        final g = (b.gain * scale).clamp(-24.0, 24.0);
        sb.writeln(
          'Filter ${i + 1}: ${b.enabled ? "ON" : "OFF"} $code Fc ${b.frequency.toStringAsFixed(1)} Hz Gain ${g.toStringAsFixed(2)} dB Q ${b.q.toStringAsFixed(3)}',
        );
      }
      await File(outPath).writeAsString(sb.toString());
      if (!mounted) return;
      displayInfoBar(
        context,
        builder: (_, close) => InfoBar(
          title: const Text('Exported EqualizerAPO .txt'),
          severity: InfoBarSeverity.success,
          action: IconButton(icon: const Icon(FluentIcons.clear), onPressed: close),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      displayInfoBar(
        context,
        builder: (_, close) => InfoBar(
          title: Text('Export failed: $e'),
          severity: InfoBarSeverity.error,
          action: IconButton(icon: const Icon(FluentIcons.clear), onPressed: close),
        ),
      );
    }
  }

  void _showNodeContextMenu(ViperState state, int idx, Offset globalPos) {
    if (idx < 0 || idx >= state.active.eq.peqBands.length) return;
    final b = state.active.eq.peqBands[idx];
    _nodeContextFlyout.showFlyout<void>(
      position: globalPos,
      barrierColor: Colors.transparent,
      builder: (ctx) => MenuFlyout(
        items: [
          MenuFlyoutItem(
            leading: Icon(b.enabled ? FluentIcons.hide3 : FluentIcons.view, size: 12),
            text: Text(b.enabled ? 'Mute / Bypass Band ${idx + 1}' : 'Unmute Band ${idx + 1}'),
            onPressed: () => state.update((s) => s.eq.peqBands[idx].enabled = !b.enabled),
          ),
          MenuFlyoutItem(
            leading: const Icon(FluentIcons.headset, size: 12),
            text: Text(state.eqSoloBandIndex == idx ? 'Stop Solo Band ${idx + 1}' : 'Solo Band ${idx + 1}'),
            onPressed: () => state.setEqSoloBand(state.eqSoloBandIndex == idx ? -1 : idx),
          ),
          MenuFlyoutItem(
            leading: const Icon(FluentIcons.switch_widget, size: 12),
            text: const Text('Invert Band Gain (× −1)'),
            onPressed: () => state.update((s) => s.eq.peqBands[idx].gain = -b.gain),
          ),
          MenuFlyoutItem(
            leading: const Icon(FluentIcons.music_note, size: 12),
            text: Text('Snap to Note (${VizMath.freqToNote(b.frequency).split(" ").first})'),
            onPressed: () => state.update(
              (s) => s.eq.peqBands[idx].frequency =
                  GraphicEqCurve.snapToNearestMusicalFreq(b.frequency),
            ),
          ),
          const MenuFlyoutSeparator(),
          MenuFlyoutSubItem(
            text: const Text('Channel Routing (M/S)'),
            items: (_) => [
              for (final ch in const [(0, 'Stereo'), (1, 'Mid Only'), (2, 'Side Only'), (3, 'Left Only'), (4, 'Right Only')])
                MenuFlyoutItem(
                  text: Text('${b.channelMode == ch.$1 ? "✓ " : ""}${ch.$2}'),
                  onPressed: () => state.update((s) => s.eq.peqBands[idx].channelMode = ch.$1),
                ),
            ],
          ),
          MenuFlyoutSubItem(
            text: const Text('Filter Slope'),
            items: (_) => [
              for (final sl in const [(1, '6 dB/oct'), (0, '12 dB/oct'), (2, '24 dB/oct'), (3, '36 dB/oct'), (4, '48 dB/oct')])
                MenuFlyoutItem(
                  text: Text('${b.slope == sl.$1 ? "✓ " : ""}${sl.$2}'),
                  onPressed: () => state.update((s) => s.eq.peqBands[idx].slope = sl.$1),
                ),
            ],
          ),
          if (state.active.eq.peqBands.length > 1) ...[
            const MenuFlyoutSeparator(),
            MenuFlyoutItem(
              leading: const Icon(FluentIcons.delete, size: 12, color: Color(0xFFEF4444)),
              text: Text('Delete Band ${idx + 1}'),
              onPressed: () => _deletePeqBand(state, idx),
            ),
          ],
        ],
      ),
    );
  }

  void _openToolsFlyout(ViperState state, S l) {
    _toolsFlyout.showFlyout<void>(
      barrierColor: Colors.transparent,
      placementMode: FlyoutPlacementMode.bottomRight,
      builder: (ctx) => FlyoutContent(
        constraints: const BoxConstraints(maxWidth: 270),
        padding: const EdgeInsets.all(10),
        color: AppColors.panelBackground,
        child: StatefulBuilder(
          builder: (ctx, setPanelState) {
            final eq = state.active.eq;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'MASTERING EQ UTILITIES',
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.5,
                    color: AppColors.disabledText,
                  ),
                ),
                const SizedBox(height: 8),
                LabeledSlider(
                  label: 'EQ Scale',
                  labelWidth: 64,
                  valueWidth: 52,
                  value: eq.gainScalePct.toDouble().clamp(-200.0, 200.0),
                  min: -200,
                  max: 200,
                  unit: '%',
                  showCenterTick: true,
                  valueFormatter: (v) => '${v.round()}%',
                  onChanged: (v) {
                    state.update((s) => s.eq.gainScalePct = v.round());
                    setPanelState(() {});
                  },
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _toolAction(
                      label: 'Invert Curve ×−1',
                      active: eq.invertCurve,
                      color: AppColors.warning,
                      onTap: () {
                        state.update((s) => s.eq.invertCurve = !s.eq.invertCurve);
                        setPanelState(() {});
                      },
                    ),
                    if (eq.gainScalePct != 100)
                      _toolAction(
                        label: 'Scale 100%',
                        active: false,
                        color: AppColors.accent,
                        onTap: () {
                          state.update((s) => s.eq.gainScalePct = 100);
                          setPanelState(() {});
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Container(height: 1, color: AppColors.divider),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    _toolAction(
                      label: 'Import APO .txt',
                      active: false,
                      color: AppColors.accent,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _importEqualizerApoTxt(state);
                      },
                    ),
                    _toolAction(
                      label: 'Export APO .txt',
                      active: false,
                      color: AppColors.accent,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _exportEqualizerApoTxt(state);
                      },
                    ),
                    _toolAction(
                      label: l.resetToFlat,
                      active: false,
                      color: AppColors.danger,
                      onTap: () {
                        Navigator.of(ctx).pop();
                        _resetBands(state);
                      },
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  void _openPresetFlyout(ViperState state, S l) {
    _presetFlyout.showFlyout<void>(
      barrierColor: Colors.transparent,
      placementMode: FlyoutPlacementMode.bottomLeft,
      builder: (ctx) => MenuFlyout(
        items: [
          for (var i = 0; i < EqPresets.builtins.length; i++)
            MenuFlyoutItem(
              text: Text(
                '${_peqPresetIndex == i ? "✓ " : "   "}${EqPresets.builtins[i].nameOf(l)}',
                style: const TextStyle(fontSize: 11.5),
              ),
              onPressed: () => _applyBuiltinPreset(state, i),
            ),
        ],
      ),
    );
  }

  String _peqFreqLabel(double f) {
    if (f >= 1000) {
      final k = f / 1000;
      return k == k.roundToDouble() ? '${k.round()}k' : '${k.toStringAsFixed(1)}k';
    }
    return '${f.round()}';
  }

  String _dynEqFreqLabel(int freq) => '$freq Hz';

  void _deletePeqBand(ViperState state, int idx) {
    state.removePeqBandAt(idx);
    setState(() {
      _peqPresetIndex = null;
      final remaining = state.active.eq.peqBands.length;
      if (remaining == 0) {
        _peqSelectedBand = 0;
      } else if (idx < _peqSelectedBand) {
        _peqSelectedBand = (_peqSelectedBand - 1).clamp(0, remaining - 1);
      } else if (_peqSelectedBand >= remaining) {
        _peqSelectedBand = remaining - 1;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final l = S.of(context)!;

    return Container(
      color: AppColors.background,
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildTopToolbar(state, l),
          const SizedBox(height: 8),
          Expanded(
            child: switch (_activeTab) {
              1 => _buildDynEqWorkspace(state, l),
              2 => _buildArbEqWorkspace(state, l),
              _ => _buildPeqWorkspace(state, l),
            },
          ),
        ],
      ),
    );
  }

  Widget _buildTopToolbar(ViperState state, S l) {
    final eq = state.active.eq;
    final dynEq = state.active.dynamicEq;
    final arbEq = state.active.arbEq;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.panelBackground,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: AppColors.hairline),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _engineTab(
              label: 'Parametric EQ',
              selected: _activeTab == 0,
              activeLed: eq.enabled && state.masterEnabled,
              onSelect: () => setState(() => _activeTab = 0),
            ),
            const SizedBox(width: 6),
            _engineTab(
              label: 'Dynamic EQ',
              selected: _activeTab == 1,
              activeLed: dynEq.enabled && state.masterEnabled,
              onSelect: () => setState(() => _activeTab = 1),
            ),
            const SizedBox(width: 6),
            _engineTab(
              label: 'Arbitrary FIR',
              selected: _activeTab == 2,
              activeLed: arbEq.enabled && state.masterEnabled,
              onSelect: () => setState(() => _activeTab = 2),
            ),
          ],
        ),
      ),
    );
  }

  /// View-selector tab with passive status LED only (single interactive
  /// ON/OFF ToggleSwitch lives inside the active engine's status bar below).
  Widget _engineTab({
    required String label,
    required bool selected,
    required bool activeLed,
    required VoidCallback onSelect,
  }) {
    return StudioPressable(
      onPressed: onSelect,
      semanticLabel: label,
      selected: selected,
      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
      builder: (context, hovered, pressed, focused) {
        return AnimatedContainer(
          duration: const Duration(milliseconds: 110),
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 11),
          decoration: BoxDecoration(
            color: selected
                ? AppColors.surfaceElevated
                : (hovered ? AppColors.surfaceHover : AppColors.recessedSurface),
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(
              color: focused
                  ? AppColors.accent
                  : (selected
                        ? AppColors.accent.withValues(alpha: 0.78)
                        : (hovered ? AppColors.hairlineHover : AppColors.hairline)),
              width: 1.0,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: activeLed
                      ? AppColors.meterGreen
                      : AppColors.disabledText.withValues(alpha: 0.45),
                ),
              ),
              const SizedBox(width: 7),
              Text(
                label,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? AppColors.enabledText
                      : AppColors.subtitleText,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildEngineStatusBar({
    required Key switchKey,
    required String engineName,
    required bool enabled,
    required bool masterEnabled,
    required ValueChanged<bool> onChanged,
    Widget? trailing,
  }) {
    final active = enabled && masterEnabled;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: AppColors.panelBackground,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(
          color: active
              ? AppColors.accent.withValues(alpha: 0.42)
              : AppColors.hairline,
        ),
      ),
      child: Row(
        children: [
          ToggleSwitch(
            key: switchKey,
            checked: enabled,
            leadingContent: true,
            content: LockedTextWidth(
              sizerSamples: ['$engineName  ON', '$engineName  OFF'],
              alignment: Alignment.centerLeft,
              style: const TextStyle(
                fontFamily: 'Consolas',
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
              ),
              child: Text(
                '$engineName  ${enabled ? "ON" : "OFF"}',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: active ? AppColors.accentText : AppColors.subtitleText,
                ),
              ),
            ),
            onChanged: masterEnabled ? onChanged : null,
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            Container(width: 1, height: 16, color: AppColors.divider),
            const SizedBox(width: 8),
            Expanded(
              child: Align(
                alignment: Alignment.centerRight,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: trailing,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _barPill({
    Key? key,
    required String label,
    List<String>? sizerSamples,
    required bool active,
    required Color color,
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
      onPressed: onTap,
      semanticLabel: label,
      selected: active,
      borderRadius: const BorderRadius.all(Radius.circular(2.0)),
      builder: (context, hovered, pressed, focused) {
        return AnimatedContainer(
          duration: const Duration(milliseconds: 100),
          height: 22,
          padding: const EdgeInsets.symmetric(horizontal: 7),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? color.withValues(alpha: pressed ? 0.30 : 0.20)
                : (hovered ? AppColors.surfaceHover : AppColors.recessedSurface),
            borderRadius: BorderRadius.circular(2.0),
            border: Border.all(
              color: focused
                  ? AppColors.accent
                  : (active
                        ? color
                        : (hovered ? AppColors.hairlineHover : AppColors.hairline)),
              width: 0.8,
            ),
          ),
          child: sizerSamples == null
              ? Text(label, style: textStyle)
              : LockedTextWidth(
                  sizerSamples: sizerSamples,
                  style: textStyle,
                  child: Text(label, maxLines: 1, softWrap: false, style: textStyle),
                ),
        );
      },
    );
  }

  Widget _toolAction({
    required String label,
    required bool active,
    required Color color,
    required VoidCallback onTap,
  }) =>
      _barPill(label: label, active: active, color: color, onTap: onTap);

  // Parametric EQ workspace
  Widget _buildPeqWorkspace(ViperState state, S l) {
    final eq = state.active.eq;
    final bands = eq.peqBands;
    final bandCount = bands.length;
    final int safeBand = bandCount == 0 ? 0 : _peqSelectedBand.clamp(0, bandCount - 1);
    if (bandCount > 0 && safeBand != _peqSelectedBand) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _peqSelectedBand = safeBand);
      });
    }

    final fs = state.apoSampleRate >= 8000
        ? state.apoSampleRate.toDouble()
        : 48000.0;
    final nodes = [
      for (final b in bands)
        StudioEqNode(
          frequency: b.frequency,
          gain: b.gain.clamp(-24.0, 24.0),
          q: b.q,
          filterType: StudioEqNode.fromPeqTypeIndex(b.typeIndex),
          channelMode: b.channelMode,
          enabled: b.enabled,
          slope: b.slope,
          isTilt: b.typeIndex == 8,
        ),
    ];
    final agDb = GraphicEqCurve.computeAutoGainDb(
      nodes,
      fs,
      gainScale: eq.gainScalePct / 100.0,
      invertCurve: eq.invertCurve,
    );

    final peqPowerBar = LayoutBuilder(
      builder: (context, c) {
        final compact = c.maxWidth < 740;
        return _buildEngineStatusBar(
          switchKey: const ValueKey('peq_enable_switch'),
          engineName: compact ? 'PEQ' : 'Parametric EQ',
          enabled: eq.enabled,
          masterEnabled: state.masterEnabled,
          onChanged: (v) => state.update((s) => s.eq.enabled = v),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
                // 1-Click Hardware Console vs 10-Band Parameter Matrix
                Tooltip(
                  message: 'Hardware Rotary Knobs Console',
                  child: _barPill(
                    key: const ValueKey('eq_view_knobs'),
                    label: 'Knobs',
                    active: !_peqMatrixView,
                    color: AppColors.accent,
                    onTap: () => setState(() => _peqMatrixView = false),
                  ),
                ),
                const SizedBox(width: 2),
                Tooltip(
                  message: '10-Band Parameter Matrix Console',
                  child: _barPill(
                    key: const ValueKey('eq_view_matrix'),
                    label: compact ? 'Matrix' : '10-Band Matrix',
                    active: _peqMatrixView,
                    color: AppColors.accent,
                    onTap: () => setState(() => _peqMatrixView = true),
                  ),
                ),
                const SizedBox(width: 6),
                for (final opt in const [
                  (0, 'Zero', 'Minimum-phase IIR (0 ms)'),
                  (1, 'Nat 2×', 'Natural-Phase 2× OS'),
                  (2, 'Linear', '1024-tap Linear-Phase FIR'),
                ]) ...[
                  Tooltip(
                    message: opt.$3,
                    child: _barPill(
                      label: opt.$2,
                      active: eq.phaseMode == opt.$1,
                      color: AppColors.accent,
                      onTap: () => state.update((s) => s.eq.phaseMode = opt.$1),
                    ),
                  ),
                  const SizedBox(width: 3),
                ],
                const SizedBox(width: 4),
                Tooltip(
                  message: 'Click to cycle vertical EQ scale (±6 / ±12 / ±18 / ±30 dB)',
                  child: _barPill(
                    label: '±${_peqRangeDb.round()}dB',
                    sizerSamples: const ['±30dB'],
                    active: true,
                    color: const Color(0xFF38BDF8),
                    onTap: () {
                      const ranges = [6.0, 12.0, 18.0, 30.0];
                      final next = ranges[(ranges.indexOf(_peqRangeDb) + 1) % ranges.length];
                      setState(() => _peqRangeDb = next);
                    },
                  ),
                ),
                const SizedBox(width: 4),
                Tooltip(
                  message: 'Perceptual pink-weighted Auto-Gain loudness compensation',
                  child: _barPill(
                    label: eq.autoGain
                        ? (compact ? 'AG ${formatSignedDb(agDb, suffix: "")}' : 'Auto ${formatSignedDb(agDb, suffix: "dB")}')
                        : (compact ? 'AG' : 'Auto-Gain'),
                    sizerSamples: compact
                        ? const ['AG -12.0', 'AG']
                        : const ['Auto -12.0dB', 'Auto-Gain'],
                    active: eq.autoGain,
                    color: AppColors.success,
                    onTap: () => state.update((s) => s.eq.autoGain = !s.eq.autoGain),
                  ),
                ),
                const SizedBox(width: 4),
                FlyoutTarget(
                  controller: _presetFlyout,
                  child: Tooltip(
                    message: 'Load built-in EQ curve preset',
                    child: _barPill(
                      label: compact ? 'Curves' : 'Curves ▾',
                      active: _peqPresetIndex != null,
                      color: AppColors.accent,
                      onTap: () => _openPresetFlyout(state, l),
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                FlyoutTarget(
                  controller: _toolsFlyout,
                  child: Tooltip(
                    message: 'EQ Scale, Invert ×−1, EqualizerAPO Import/Export & Reset',
                    child: _barPill(
                      label: (eq.gainScalePct != 100 || eq.invertCurve)
                          ? '⋯ ${eq.gainScalePct}%'
                          : '⋯ Tools',
                      sizerSamples: const ['⋯ -200%', '⋯ Tools'],
                      active: eq.gainScalePct != 100 || eq.invertCurve,
                      color: AppColors.warning,
                    onTap: () => _openToolsFlyout(state, l),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );

    final peqActive = eq.enabled && state.masterEnabled;
    final canvasWidget = AnimatedOpacity(
      opacity: peqActive ? 1.0 : 0.65,
      duration: const Duration(milliseconds: 140),
      child: FlyoutTarget(
        controller: _nodeContextFlyout,
        child: GraphicEqCurve(
          bands: [
            for (final b in bands) b.gain.clamp(-_peqRangeDb, _peqRangeDb).toDouble(),
          ],
          labels: [for (final b in bands) _peqFreqLabel(b.frequency)],
          nodes: nodes,
          minDb: -_peqRangeDb,
          maxDb: _peqRangeDb,
          gainScale: eq.gainScalePct / 100.0,
          invertCurve: eq.invertCurve,
          sampleRate: fs,
          selectedBand: bandCount > 0 ? safeBand : -1,
          soloBandIndex: state.eqSoloBandIndex,
          onSoloBandChanged: state.setEqSoloBand,
          onBandSelected: (i) => setState(() => _peqSelectedBand = i),
          onNodeChanged: (i, freq, gain) {
            if (_peqPresetIndex != null) setState(() => _peqPresetIndex = null);
            state.update((s) {
              if (i < s.eq.peqBands.length) {
                s.eq.peqBands[i].frequency = freq.roundToDouble().clamp(20.0, 20000.0);
                s.eq.peqBands[i].gain = (gain * 10.0).round() / 10.0;
              }
            });
          },
          onNodeQChanged: (i, q) {
            if (_peqPresetIndex != null) setState(() => _peqPresetIndex = null);
            state.update((s) {
              if (i < s.eq.peqBands.length) {
                s.eq.peqBands[i].q = ((q * 100.0).round() / 100.0).clamp(0.1, 10.0);
              }
            });
          },
          onAddBandAt: (freq, gain) {
            if (state.active.eq.peqBands.length >= 10) return;
            state.update(
              (s) => s.eq.peqBands.add(
                PeqBand(
                  frequency: freq.roundToDouble().clamp(20.0, 20000.0),
                  gain: ((gain * 10.0).round() / 10.0).clamp(-24.0, 24.0),
                  q: gain < -2.5 ? 4.0 : 1.41,
                  typeIndex: 5,
                ),
              ),
            );
            setState(() {
              _peqSelectedBand = state.active.eq.peqBands.length - 1;
              _peqPresetIndex = null;
            });
          },
          onToggleBandEnabled: (i) => state.update((s) {
            if (i < s.eq.peqBands.length) {
              s.eq.peqBands[i].enabled = !s.eq.peqBands[i].enabled;
            }
          }),
          onNodeContextMenu: (i, pos) => _showNodeContextMenu(state, i, pos),
          onPianoKeyFreqSelected: (snappedHz) {
            if (bandCount <= 0) return;
            state.update((s) {
              if (safeBand < s.eq.peqBands.length) {
                s.eq.peqBands[safeBand].frequency = snappedHz;
              }
            });
          },
        ),
      ),
    );

    final bandStrip = _buildPeqBandStrip(state, safeBand);
    final inspector = _peqMatrixView
        ? _buildPeqBandMatrix(state, safeBand)
        : (bandCount > 0
            ? EqBandInspector(
                bandIndex: safeBand,
                band: bands[safeBand],
                enabled: state.masterEnabled,
                isSoloed: state.eqSoloBandIndex == safeBand,
                onFreqChanged: (v) {
                  if (_peqPresetIndex != null) setState(() => _peqPresetIndex = null);
                  state.update((s) => s.eq.peqBands[safeBand].frequency = v.roundToDouble());
                },
                onGainChanged: (v) {
                  if (_peqPresetIndex != null) setState(() => _peqPresetIndex = null);
                  state.update((s) => s.eq.peqBands[safeBand].gain = (v * 10).round() / 10.0);
                },
                onQChanged: (v) {
                  if (_peqPresetIndex != null) setState(() => _peqPresetIndex = null);
                  state.update((s) => s.eq.peqBands[safeBand].q = (v * 100).round() / 100.0);
                },
                onShapeChanged: (shape) {
                  if (_peqPresetIndex != null) setState(() => _peqPresetIndex = null);
                  state.update((s) => s.eq.peqBands[safeBand].typeIndex = shape.toPeqType());
                },
                onSlopeChanged: (slope) =>
                    state.update((s) => s.eq.peqBands[safeBand].slope = slope),
                onChannelModeChanged: (cm) =>
                    state.update((s) => s.eq.peqBands[safeBand].channelMode = cm),
                onToggleBandEnabled: () => state.update(
                  (s) => s.eq.peqBands[safeBand].enabled = !s.eq.peqBands[safeBand].enabled,
                ),
                onToggleSolo: () => state.setEqSoloBand(
                  state.eqSoloBandIndex == safeBand ? -1 : safeBand,
                ),
                onInvertBand: () => state.update(
                  (s) => s.eq.peqBands[safeBand].gain = -s.eq.peqBands[safeBand].gain,
                ),
                onSnapToNote: () => state.update(
                  (s) => s.eq.peqBands[safeBand].frequency =
                      GraphicEqCurve.snapToNearestMusicalFreq(
                        s.eq.peqBands[safeBand].frequency,
                      ),
                ),
              )
            : _buildEmptyBandBanner(
                'No Parametric EQ bands active. Click + Add Band or double-click anywhere on the EQ graph.',
                onAdd: () {
                  state.update(
                    (s) => s.eq.peqBands.add(
                      PeqBand(frequency: 1000.0, gain: 0.0, q: 1.0, typeIndex: 5),
                    ),
                  );
                  setState(() => _peqSelectedBand = 0);
                },
              ));

    return LayoutBuilder(
      builder: (context, constraints) {
        final compactHeight = constraints.maxHeight < 450.0;
        if (compactHeight) {
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                peqPowerBar,
                const SizedBox(height: 6),
                SizedBox(height: 210, child: canvasWidget),
                const SizedBox(height: 6),
                bandStrip,
                const SizedBox(height: 6),
                inspector,
              ],
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            peqPowerBar,
            const SizedBox(height: 6),
            Expanded(child: canvasWidget),
            const SizedBox(height: 6),
            bandStrip,
            const SizedBox(height: 6),
            inspector,
          ],
        );
      },
    );
  }

  Widget _buildPeqBandMatrix(ViperState state, int selectedBand) {
    final bands = state.active.eq.peqBands;
    const rowLabels = ['ON/OFF', 'TYPE', 'GAIN', 'FREQ', 'Q'];

    Widget lcdBox(
      String text, {
      required String semanticLabel,
      Color? textColor,
      required VoidCallback? onTap,
    }) {
      return StudioPressable(
        onPressed: onTap,
        semanticLabel: semanticLabel,
        borderRadius: const BorderRadius.all(Radius.circular(1.5)),
        builder: (context, hovered, pressed, focused) {
          return Container(
            height: 21,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: hovered && onTap != null
                  ? AppColors.surfaceHover
                  : AppColors.recessedSurface,
              borderRadius: BorderRadius.circular(1.5),
              border: Border.all(
                color: focused
                    ? AppColors.accent
                    : (hovered && onTap != null
                          ? AppColors.hairlineHover
                          : AppColors.hairline),
                width: 0.8,
              ),
            ),
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: textColor ?? AppColors.enabledText,
              ),
            ),
          );
        },
      );
    }

    return Container(
      key: const ValueKey('peq_10band_matrix'),
      height: 130,
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: AppColors.panelBackground,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Left Matrix Row Labels (console silkscreen column)
          SizedBox(
            width: 44,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final lbl in rowLabels)
                  SizedBox(
                    height: 21,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        lbl,
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 8.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.subtitleText,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 4),
          // 10 Band Columns (active bands + click-to-add ghost slots up to 10)
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (int i = 0; i < 10; i++) ...[
                    if (i < bands.length)
                      Builder(
                        builder: (_) {
                          final b = bands[i];
                          final isSel = i == selectedBand;
                          final shape = EqFilterShape.fromPeqType(b.typeIndex);
                          return Container(
                            width: 68,
                            margin: const EdgeInsets.only(right: 4),
                            padding: const EdgeInsets.all(2),
                            decoration: BoxDecoration(
                              color: isSel
                                  ? AppColors.surfaceElevated
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(2),
                              border: Border.all(
                                color: isSel
                                    ? AppColors.accent.withValues(alpha: 0.78)
                                    : Colors.transparent,
                                width: 0.8,
                              ),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                // Illuminated numbered band square button (not ToggleSwitch)
                                StudioPressable(
                                  key: ValueKey('matrix_band_toggle_$i'),
                                  semanticLabel: 'Toggle Band ${i + 1}',
                                  selected: b.enabled,
                                  borderRadius: const BorderRadius.all(Radius.circular(1.5)),
                                  onPressed: () {
                                    setState(() {
                                      _peqSelectedBand = i;
                                      _peqPresetIndex = null;
                                    });
                                    if (state.masterEnabled) {
                                      state.update((s) {
                                        if (i < s.eq.peqBands.length) {
                                          s.eq.peqBands[i].enabled = !s.eq.peqBands[i].enabled;
                                        }
                                      });
                                    }
                                  },
                                  builder: (context, hovered, pressed, focused) {
                                    return Container(
                                      height: 20,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: b.enabled
                                            ? (isSel ? AppColors.accent : AppColors.accent.withValues(alpha: 0.22))
                                            : (hovered ? AppColors.surfaceHover : AppColors.recessedSurface),
                                        borderRadius: BorderRadius.circular(1.5),
                                        border: Border.all(
                                          color: focused
                                              ? AppColors.accent
                                              : (b.enabled
                                                    ? AppColors.accent
                                                    : (hovered ? AppColors.hairlineHover : AppColors.hairline)),
                                        ),
                                      ),
                                      child: Text(
                                        '${i + 1}',
                                        style: TextStyle(
                                          fontFamily: 'Consolas',
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w800,
                                          color: b.enabled
                                              ? (isSel ? AppColors.onAccent : AppColors.accentText)
                                              : AppColors.disabledText,
                                        ),
                                      ),
                                    );
                                  },
                                ),
                                // Filter shape icon selector
                                StudioPressable(
                                  semanticLabel: 'Cycle Band ${i + 1} Filter Shape',
                                  borderRadius: const BorderRadius.all(Radius.circular(1.5)),
                                  onPressed: state.masterEnabled
                                      ? () {
                                          setState(() {
                                            _peqSelectedBand = i;
                                            _peqPresetIndex = null;
                                          });
                                          final order = EqFilterShape.peqOrder;
                                          final cur = order.indexOf(shape);
                                          final next = order[(cur + 1) % order.length];
                                          state.update((s) {
                                            if (i < s.eq.peqBands.length) {
                                              s.eq.peqBands[i].typeIndex = next.toPeqType();
                                            }
                                          });
                                        }
                                      : null,
                                  builder: (context, hovered, pressed, focused) {
                                    return Container(
                                      height: 20,
                                      alignment: Alignment.center,
                                      decoration: BoxDecoration(
                                        color: hovered && state.masterEnabled
                                            ? AppColors.surfaceHover
                                            : AppColors.recessedSurface,
                                        borderRadius: BorderRadius.circular(1.5),
                                        border: Border.all(
                                          color: focused
                                              ? AppColors.accent
                                              : (hovered ? AppColors.hairlineHover : AppColors.hairline),
                                          width: 0.8,
                                        ),
                                      ),
                                      child: EqFilterShapeIcon(
                                        shape: shape,
                                        selected: b.enabled,
                                        size: 14,
                                      ),
                                    );
                                  },
                                ),
                                // Gain LCD
                                lcdBox(
                                  formatSignedDb(b.gain, suffix: ''),
                                  semanticLabel: 'Band ${i + 1} Gain ${b.gain.toStringAsFixed(1)} dB',
                                  textColor: b.enabled
                                      ? (b.gain.abs() > 0.05 ? AppColors.accentText : AppColors.enabledText)
                                      : AppColors.disabledText,
                                  onTap: state.masterEnabled
                                      ? () {
                                          setState(() => _peqSelectedBand = i);
                                          NumberInputDialog.show(
                                            context,
                                            label: 'Band ${i + 1} Gain',
                                            value: b.gain,
                                            min: -24.0,
                                            max: 24.0,
                                            decimals: 1,
                                            unit: 'dB',
                                            onCommit: (v) {
                                              if (mounted) setState(() => _peqPresetIndex = null);
                                              state.update((s) {
                                                if (i < s.eq.peqBands.length) {
                                                  s.eq.peqBands[i].gain = (v * 10).round() / 10.0;
                                                }
                                              });
                                            },
                                          );
                                        }
                                      : null,
                                ),
                                // Freq LCD
                                lcdBox(
                                  '${b.frequency.round()}',
                                  semanticLabel: 'Band ${i + 1} Frequency ${b.frequency.round()} Hz',
                                  textColor: b.enabled
                                      ? AppColors.enabledText
                                      : AppColors.disabledText,
                                  onTap: state.masterEnabled
                                      ? () {
                                          setState(() => _peqSelectedBand = i);
                                          NumberInputDialog.show(
                                            context,
                                            label: 'Band ${i + 1} Frequency',
                                            value: b.frequency,
                                            min: 20.0,
                                            max: 20000.0,
                                            decimals: 0,
                                            unit: 'Hz',
                                            onCommit: (v) {
                                              if (mounted) setState(() => _peqPresetIndex = null);
                                              state.update((s) {
                                                if (i < s.eq.peqBands.length) {
                                                  s.eq.peqBands[i].frequency = v.roundToDouble();
                                                }
                                              });
                                            },
                                          );
                                        }
                                      : null,
                                ),
                                // Q LCD
                                lcdBox(
                                  b.q.toStringAsFixed(2),
                                  semanticLabel: 'Band ${i + 1} Q Factor ${b.q.toStringAsFixed(2)}',
                                  textColor: b.enabled
                                      ? AppColors.subtitleText
                                      : AppColors.disabledText,
                                  onTap: state.masterEnabled
                                      ? () {
                                          setState(() => _peqSelectedBand = i);
                                          NumberInputDialog.show(
                                            context,
                                            label: 'Band ${i + 1} Q Factor',
                                            value: b.q,
                                            min: 0.1,
                                            max: 10.0,
                                            decimals: 2,
                                            onCommit: (v) {
                                              if (mounted) setState(() => _peqPresetIndex = null);
                                              state.update((s) {
                                                if (i < s.eq.peqBands.length) {
                                                  s.eq.peqBands[i].q = (v * 100).round() / 100.0;
                                                }
                                              });
                                            },
                                          );
                                        }
                                      : null,
                                ),
                              ],
                            ),
                          );
                        },
                      )
                    else
                      StudioPressable(
                        semanticLabel: 'Add Parametric EQ Band ${i + 1}',
                        borderRadius: const BorderRadius.all(Radius.circular(2.0)),
                        onPressed: state.masterEnabled && bands.length < 10
                            ? () {
                                final freq = _presetFreqs[i % _presetFreqs.length];
                                state.update((s) {
                                  if (s.eq.peqBands.length < 10) {
                                    s.eq.peqBands.add(
                                      PeqBand(frequency: freq, gain: 0.0, q: 1.41, typeIndex: 5),
                                    );
                                  }
                                });
                                setState(() {
                                  _peqSelectedBand = state.active.eq.peqBands.length - 1;
                                  _peqPresetIndex = null;
                                });
                              }
                            : null,
                        builder: (context, hovered, pressed, focused) {
                          return Container(
                            width: 42,
                            margin: const EdgeInsets.only(right: 4),
                            alignment: Alignment.center,
                            decoration: BoxDecoration(
                              color: hovered
                                  ? AppColors.surfaceHover
                                  : AppColors.recessedSurface.withValues(alpha: 0.55),
                              borderRadius: BorderRadius.circular(2),
                              border: Border.all(
                                color: focused
                                    ? AppColors.accent
                                    : (hovered
                                          ? AppColors.hairlineHover
                                          : AppColors.hairline.withValues(alpha: 0.7)),
                                width: 0.7,
                              ),
                            ),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(FluentIcons.add, size: 10, color: AppColors.subtitleText),
                                const SizedBox(height: 2),
                                Text(
                                  '${i + 1}',
                                  style: TextStyle(
                                    fontFamily: 'Consolas',
                                    fontSize: 9,
                                    color: AppColors.subtitleText,
                                  ),
                                ),
                              ],
                            ),
                          );
                        },
                      ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPeqBandStrip(ViperState state, int selectedBand) {
    final bands = state.active.eq.peqBands;
    const chTags = ['', ' M', ' S', ' L', ' R'];
    return SizedBox(
      height: 26,
      child: Row(
        children: [
          Expanded(
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: bands.length + (bands.length < 10 ? 1 : 0),
              separatorBuilder: (_, _) => const SizedBox(width: 4),
              itemBuilder: (ctx, i) {
                if (i == bands.length) {
                  return Tooltip(
                    message: 'Add Parametric EQ Band (max 10)',
                    child: StudioPressable(
                      semanticLabel: 'Add Parametric EQ Band',
                      borderRadius: const BorderRadius.all(Radius.circular(2.5)),
                      onPressed: () {
                        state.update(
                          (s) => s.eq.peqBands.add(
                            PeqBand(
                              frequency: 1000.0,
                              gain: 0.0,
                              q: 1.0,
                              typeIndex: 5,
                            ),
                          ),
                        );
                        setState(() {
                          _peqSelectedBand = state.active.eq.peqBands.length - 1;
                          _peqPresetIndex = null;
                        });
                      },
                      builder: (context, hovered, pressed, focused) {
                        return Container(
                          width: 26,
                          height: 26,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: hovered ? AppColors.surfaceHover : AppColors.recessedSurface,
                            borderRadius: BorderRadius.circular(2.5),
                            border: Border.all(
                              color: focused
                                  ? AppColors.accent
                                  : (hovered ? AppColors.hairlineHover : AppColors.hairline),
                            ),
                          ),
                          child: Icon(
                            FluentIcons.add,
                            size: 10,
                            color: AppColors.subtitleText,
                          ),
                        );
                      },
                    ),
                  );
                }
                final b = bands[i];
                final sel = i == selectedBand;
                return AnimatedContainer(
                  duration: const Duration(milliseconds: 100),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: sel ? AppColors.accent : AppColors.panelBackground,
                    borderRadius: BorderRadius.circular(2.5),
                    border: Border.all(
                      color: sel
                          ? AppColors.accent
                          : (!b.enabled
                                ? AppColors.danger.withValues(alpha: 0.45)
                                : AppColors.hairline),
                      width: 0.8,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      StudioPressable(
                        semanticLabel: 'Select Band ${i + 1} ${_peqFreqLabel(b.frequency)}',
                        selected: sel,
                        borderRadius: const BorderRadius.all(Radius.circular(2)),
                        onPressed: () => setState(() => _peqSelectedBand = i),
                        builder: (context, hovered, pressed, focused) {
                          return Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                            child: LockedTextWidth(
                              sizerSamples: const ['B10 19.9k M'],
                              alignment: Alignment.centerLeft,
                              style: const TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 10,
                                fontWeight: FontWeight.w600,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                              child: Text(
                                'B${i + 1} ${_peqFreqLabel(b.frequency)}${chTags[b.channelMode.clamp(0, 4)]}',
                                maxLines: 1,
                                softWrap: false,
                                style: TextStyle(
                                  fontFamily: 'Consolas',
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                  decoration: b.enabled
                                      ? null
                                      : TextDecoration.lineThrough,
                                  color: sel
                                      ? AppColors.onAccent
                                      : (b.enabled
                                            ? (hovered ? AppColors.enabledText : AppColors.subtitleText)
                                            : AppColors.disabledText),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
                      if (bands.length > 1) ...[
                        const SizedBox(width: 4),
                        StudioPressable(
                          key: ValueKey('peq_delete_band_$i'),
                          semanticLabel: 'Delete Band ${i + 1}',
                          onPressed: () => _deletePeqBand(state, i),
                          builder: (context, h, p, f) => Padding(
                            padding: const EdgeInsets.all(2),
                            child: Icon(
                              FluentIcons.chrome_close,
                              size: 8.5,
                              color: sel
                                  ? AppColors.onAccent.withValues(alpha: h ? 1.0 : 0.85)
                                  : (h ? AppColors.enabledText : AppColors.subtitleText),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  // Dynamic EQ workspace
  Widget _buildDynEqWorkspace(ViperState state, S l) {
    final dyn = state.active.dynamicEq;
    final bandCount = dyn.bandCount;
    final int safeBand = bandCount == 0 ? 0 : _dynEqSelectedBand.clamp(0, bandCount - 1);
    if (bandCount > 0 && safeBand != _dynEqSelectedBand) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _dynEqSelectedBand = safeBand);
      });
    }

    final dynActive = dyn.enabled && state.masterEnabled;
    final dynPowerBar = _buildEngineStatusBar(
      switchKey: const ValueKey('dyneq_enable_switch'),
      engineName: 'Dynamic EQ',
      enabled: dyn.enabled,
      masterEnabled: state.masterEnabled,
      onChanged: (v) => state.update((s) => s.dynamicEq.enabled = v),
      trailing: Text(
        '$bandCount / 8 Bands',
        style: TextStyle(
          fontFamily: 'Consolas',
          fontSize: 10,
          fontWeight: FontWeight.w600,
          color: AppColors.subtitleText,
        ),
      ),
    );

    final canvasWidget = AnimatedOpacity(
      opacity: dynActive ? 1.0 : 0.65,
      duration: const Duration(milliseconds: 140),
      child: GraphicEqCurve(
        bands: [for (int i = 0; i < bandCount; i++) dyn.gains[i] / 10.0],
        labels: [for (int i = 0; i < bandCount; i++) _dynEqFreqLabel(dyn.freqs[i])],
        nodes: [
          for (int i = 0; i < bandCount; i++)
            () {
              final lo = min(20000, i > 0 ? dyn.freqs[i - 1] + 5 : 20);
              final hi = max(lo, i < bandCount - 1 ? dyn.freqs[i + 1] - 5 : 20000);
              return StudioEqNode(
                frequency: dyn.freqs[i].toDouble(),
                gain: dyn.gains[i] / 10.0,
                q: (dyn.qs[i] / 100.0).clamp(0.5, 8.0),
                filterType: StudioEqNode.fromDynEqTypeIndex(dyn.filterTypes[i]),
                minFreq: lo.toDouble(),
                maxFreq: hi.toDouble(),
                thresholdDb: dyn.thresholds[i] / 10.0,
                isTilt: dyn.filterTypes[i] == 7,
              );
            }(),
        ],
        minDb: -12.0,
        maxDb: 12.0,
        sampleRate: state.apoSampleRate >= 8000
            ? state.apoSampleRate.toDouble()
            : 48000.0,
        selectedBand: bandCount > 0 ? safeBand : -1,
        onBandSelected: (i) => setState(() => _dynEqSelectedBand = i),
        onNodeChanged: (i, freq, gain) {
          state.update((s) {
            final lo = min(20000, i > 0 ? s.dynamicEq.freqs[i - 1] + 5 : 20);
            final hi = max(
              lo,
              i < s.dynamicEq.bandCount - 1 ? s.dynamicEq.freqs[i + 1] - 5 : 20000,
            );
            s.dynamicEq.freqs[i] = freq.round().clamp(lo, hi);
            s.dynamicEq.gains[i] = (gain * 10.0).round().clamp(-120, 120);
          });
        },
        onNodeQChanged: (i, q) {
          state.update((s) {
            s.dynamicEq.qs[i] = (q * 100.0).round().clamp(50, 800);
          });
        },
      ),
    );

    final bandStrip = SizedBox(
      height: 26,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: bandCount +
            (bandCount < 8 && (bandCount == 0 || dyn.freqs[bandCount - 1] < 19995) ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(width: 4),
        itemBuilder: (ctx, i) {
          if (i == bandCount) {
            return StudioPressable(
              semanticLabel: 'Add Dynamic EQ Band',
              borderRadius: const BorderRadius.all(Radius.circular(2.5)),
              onPressed: () {
                state.addDynEqBand();
                setState(() => _dynEqSelectedBand = state.active.dynamicEq.bandCount - 1);
              },
              builder: (context, hovered, pressed, focused) {
                return Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: hovered ? AppColors.surfaceHover : AppColors.recessedSurface,
                    borderRadius: BorderRadius.circular(2.5),
                    border: Border.all(
                      color: focused
                          ? AppColors.accent
                          : (hovered ? AppColors.hairlineHover : AppColors.hairline),
                    ),
                  ),
                  child: Icon(FluentIcons.add, size: 10, color: AppColors.subtitleText),
                );
              },
            );
          }
          final sel = i == safeBand;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: sel ? AppColors.accent : AppColors.panelBackground,
              borderRadius: BorderRadius.circular(2.5),
              border: Border.all(
                color: sel ? AppColors.accent : AppColors.hairline,
                width: 0.8,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                StudioPressable(
                  semanticLabel: 'Select Dynamic Band ${i + 1} ${_dynEqFreqLabel(dyn.freqs[i])}',
                  selected: sel,
                  borderRadius: const BorderRadius.all(Radius.circular(2)),
                  onPressed: () => setState(() => _dynEqSelectedBand = i),
                  builder: (context, hovered, pressed, focused) {
                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
                      child: LockedTextWidth(
                        sizerSamples: const ['D8 20000 Hz'],
                        alignment: Alignment.centerLeft,
                        style: const TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                        child: Text(
                          'D${i + 1} ${_dynEqFreqLabel(dyn.freqs[i])}',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            fontFeatures: const [FontFeature.tabularFigures()],
                            color: sel
                                ? AppColors.onAccent
                                : (hovered ? AppColors.enabledText : AppColors.subtitleText),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                if (bandCount > 1) ...[
                  const SizedBox(width: 4),
                  StudioPressable(
                    semanticLabel: 'Delete Dynamic Band ${i + 1}',
                    onPressed: () => _showDeleteBandDialog(context, state, l, i),
                    builder: (context, h, p, f) => Padding(
                      padding: const EdgeInsets.all(2),
                      child: Icon(
                        FluentIcons.chrome_close,
                        size: 8.5,
                        color: sel
                            ? AppColors.onAccent.withValues(alpha: h ? 1.0 : 0.85)
                            : (h ? AppColors.enabledText : AppColors.subtitleText),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );

    final inspector = bandCount > 0
        ? DynEqBandInspector(
            bandIndex: safeBand,
            freqHz: dyn.freqs[safeBand],
            minFreqHz: safeBand > 0 ? dyn.freqs[safeBand - 1] + 5 : 20,
            maxFreqHz: safeBand < bandCount - 1 ? dyn.freqs[safeBand + 1] - 5 : 20000,
            gainTenths: dyn.gains[safeBand],
            qHundredths: dyn.qs[safeBand],
            thresholdTenths: dyn.thresholds[safeBand],
            attackMs: dyn.attacks[safeBand],
            releaseMs: dyn.releases[safeBand],
            filterType: dyn.filterTypes[safeBand].clamp(0, 7),
            enabled: state.masterEnabled,
            onFreqChanged: (hz) => state.update((s) => s.dynamicEq.freqs[safeBand] = hz),
            onGainTenthsChanged: (g) => state.update((s) => s.dynamicEq.gains[safeBand] = g),
            onQHundredthsChanged: (q) => state.update((s) => s.dynamicEq.qs[safeBand] = q),
            onThresholdTenthsChanged: (th) =>
                state.update((s) => s.dynamicEq.thresholds[safeBand] = th),
            onAttackMsChanged: (a) => state.update((s) => s.dynamicEq.attacks[safeBand] = a),
            onReleaseMsChanged: (r) => state.update((s) => s.dynamicEq.releases[safeBand] = r),
            onShapeChanged: (shape) =>
                state.update((s) => s.dynamicEq.filterTypes[safeBand] = shape.toDynEqType()),
          )
        : _buildEmptyBandBanner(
            'No Dynamic EQ bands configured.',
            onAdd: () {
              state.addDynEqBand();
              setState(() => _dynEqSelectedBand = 0);
            },
          );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxHeight < 450.0) {
          return SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                dynPowerBar,
                const SizedBox(height: 6),
                SizedBox(height: 200, child: canvasWidget),
                const SizedBox(height: 6),
                bandStrip,
                const SizedBox(height: 6),
                inspector,
              ],
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            dynPowerBar,
            const SizedBox(height: 6),
            Expanded(child: canvasWidget),
            const SizedBox(height: 6),
            bandStrip,
            const SizedBox(height: 6),
            inspector,
          ],
        );
      },
    );
  }

  void _showDeleteBandDialog(
    BuildContext context,
    ViperState state,
    S l,
    int band,
  ) {
    showDialog(
      context: context,
      builder: (ctx) {
        return ContentDialog(
          constraints: const BoxConstraints(maxWidth: 300, maxHeight: 180),
          title: Text(l.deleteBandTitle),
          content: Text(l.deleteBandContent(band + 1)),
          actions: [
            Button(child: Text(l.cancel), onPressed: () => Navigator.pop(ctx)),
            FilledButton(
              child: Text(l.delete),
              onPressed: () {
                state.removeDynEqBand(band);
                setState(() {
                  if (_dynEqSelectedBand >= state.active.dynamicEq.bandCount) {
                    _dynEqSelectedBand = max(0, state.active.dynamicEq.bandCount - 1);
                  }
                });
                Navigator.pop(ctx);
              },
            ),
          ],
        );
      },
    );
  }

  // Arbitrary Magnitude FIR EQ workspace
  Widget _buildArbEqWorkspace(ViperState state, S l) {
    if (_lastSyncedArbEqKernel != state.active.arbEq.kernel) {
      _lastSyncedArbEqKernel = state.active.arbEq.kernel;
      _arbEqController.text = state.active.arbEq.kernel;
    }

    final pts = DdcCodec.parseFrequencyResponseCsv(_arbEqController.text);
    List<double>? gridF;
    List<double>? mags;
    if (pts.length >= 2) {
      gridF = DdcAnalysisResult.logFreqGrid(points: 180);
      mags = gridF.map((f) {
        if (f <= pts.first.freqHz) return pts.first.db;
        if (f >= pts.last.freqHz) return pts.last.db;
        int lo = 0, hi = pts.length - 1;
        while (hi - lo > 1) {
          final mid = (lo + hi) >> 1;
          if (pts[mid].freqHz <= f) {
            lo = mid;
          } else {
            hi = mid;
          }
        }
        final t = (log(f) - log(pts[lo].freqHz)) /
            max(1e-9, log(pts[hi].freqHz) - log(pts[lo].freqHz));
        return pts[lo].db + t * (pts[hi].db - pts[lo].db);
      }).toList();
    }

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildEngineStatusBar(
            switchKey: const ValueKey('arbeq_enable_switch'),
            engineName: 'Arbitrary FIR',
            enabled: state.active.arbEq.enabled,
            masterEnabled: state.masterEnabled,
            onChanged: (v) => state.setArbEqEnabled(v),
            trailing: _barPill(
              label: state.active.arbEq.linearPhase
                  ? 'LINEAR PHASE ON'
                  : 'MINIMUM PHASE',
              sizerSamples: const ['LINEAR PHASE ON', 'MINIMUM PHASE'],
              active: state.active.arbEq.linearPhase,
              color: AppColors.accent,
              onTap: () => state.setArbEqLinearPhase(!state.active.arbEq.linearPhase),
            ),
          ),
          const SizedBox(height: 8),
          AnimatedOpacity(
            opacity: (state.active.arbEq.enabled && state.masterEnabled)
                ? 1.0
                : 0.72,
            duration: const Duration(milliseconds: 140),
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: AppColors.panelBackground,
                borderRadius: BorderRadius.circular(2.5),
                border: Border.all(color: AppColors.hairline),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Arbitrary Magnitude FIR EQ (8192-Tap JDSP GraphicEQ)',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: AppColors.enabledText,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    'Format: GraphicEQ: 25 -1.2; 50 0.5; 1000 -2.0; 10000 1.8',
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 10.5,
                      color: AppColors.subtitleText,
                    ),
                  ),
                  const SizedBox(height: 12),
                  if (gridF != null && mags != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: DdcResponsePlot(
                        freqsHz: gridF,
                        magnitudeDb: mags,
                        phaseDeg: List.filled(gridF.length, 0.0),
                        groupDelayMs: List.filled(gridF.length, 0.0),
                        mode: ResponsePlotMode.magnitude,
                        height: 190,
                        curveColor: AppColors.accent,
                      ),
                    )
                  else
                    Container(
                      height: 140,
                      margin: const EdgeInsets.only(bottom: 12),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppColors.meterWell,
                        borderRadius: BorderRadius.circular(2.5),
                        border: Border.all(color: AppColors.hairline),
                      ),
                      child: Text(
                        'Paste an EqualizerAPO / AutoEQ GraphicEQ string below to preview and compile the 8192-tap FIR response.',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: AppColors.subtitleText,
                        ),
                      ),
                    ),
                  Row(
                    children: [
                      Expanded(
                        child: TextBox(
                          controller: _arbEqController,
                          placeholder: 'Paste GraphicEQ config string here...',
                          maxLines: 3,
                          onChanged: (_) => setState(() {}),
                          onSubmitted: (value) => state.setArbEqKernel(value),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        child: const Text('Apply'),
                        onPressed: () =>
                            state.setArbEqKernel(_arbEqController.text),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyBandBanner(String msg, {required VoidCallback onAdd}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: AppColors.panelBackground,
        borderRadius: BorderRadius.circular(2.5),
        border: Border.all(color: AppColors.hairline),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              msg,
              style: TextStyle(fontSize: 11.5, color: AppColors.subtitleText),
            ),
          ),
          const SizedBox(width: 10),
          FilledButton(onPressed: onAdd, child: const Text('+ Add Band')),
        ],
      ),
    );
  }
}
