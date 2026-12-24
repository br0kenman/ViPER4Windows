import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/db_format.dart';
import 'package:viper4windows/utils/monitor_mode_labels.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/number_input_dialog.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/studio_slider.dart';
import 'package:viper4windows/widgets/studio_text_cache.dart';
import 'package:viper4windows/widgets/visualizer_prefs.dart';

/// Persistent Right Master Output & Control Room Meter Bridge.
///
/// Houses:
/// - Isolated 60 fps `RepaintBoundary` vertical Stereo True-Peak + RMS LED
///   ladder (`-60..0 dBFS`) with peak-hold hairlines, clip LEDs, and adjacent
///   downward Gain Reduction (`truePeakGrDb`) bar
/// - Tabular `LUFS`, `dBTP`, and `GR` readouts (strictly NaN/Inf-safe)
/// - Quick Output Trim, Limiter Ceiling, `4× TP` toggle, and System Volume
/// - Control Room Monitor Matrix (`MONO`, `SIDE`, `DIM`, `ØR`) + `MON ▾` Flyout
///   covering all 11 C++ APO `monitorMode` routes
class MasterMeterBridge extends StatefulWidget {
  final double systemVolume;
  final ValueChanged<double> onSystemVolumeChanged;
  final VoidCallback onToggleMute;
  final double width;

  const MasterMeterBridge({
    super.key,
    required this.systemVolume,
    required this.onSystemVolumeChanged,
    required this.onToggleMute,
    this.width = 120.0,
  });

  /// Maps a decibel value (`floorDb..0 dB`) safely to `[0.0, 1.0]`.
  /// Strictly guards `NaN`, `-Infinity`, and `+Infinity`.
  static double dbToMeterFrac(double db, {double floorDb = -60.0}) {
    if (db.isNaN) return 0.0;
    if (db == double.infinity) return 1.0;
    if (db == double.negativeInfinity || db <= floorDb) return 0.0;
    if (db >= 0.0) return 1.0;
    final span = -floorDb;
    if (span <= 1e-6) return 0.0;
    return ((db - floorDb) / span).clamp(0.0, 1.0);
  }

  @override
  State<MasterMeterBridge> createState() => _MasterMeterBridgeState();
}

class _MasterMeterBridgeState extends State<MasterMeterBridge> {
  final FlyoutController _monitorFlyout = FlyoutController();

  double _holdPeakL = 0.0;
  double _holdPeakR = 0.0;
  double _smoothPeakL = 0.0;
  double _smoothPeakR = 0.0;
  double _smoothRmsL = 0.0;
  double _smoothRmsR = 0.0;
  double _smoothGrDb = 0.0;
  int _lastTickMs = 0;
  SharedStats? _lastStats;

  static const List<(int, String, String)> _allMonitorModes = [
    (0, 'ST', 'Stereo (Normal Output)'),
    (1, 'MONO', 'Mono Sum (L+R)/2'),
    (2, 'SIDE', 'Side Solo (L−R)/2'),
    (3, 'SWAP', 'Swap Left / Right'),
    (4, 'L', 'Left Channel Solo'),
    (5, 'R', 'Right Channel Solo'),
    (6, 'ØR', 'Invert Right Polarity'),
    (7, 'DIM', 'Control Room DIM (−12 dB)'),
    (8, 'LOW', 'Low Band Solo (< 250 Hz)'),
    (9, 'MID', 'Mid Band Solo (250 Hz–2.5 kHz)'),
    (10, 'HIGH', 'High Band Solo (> 2.5 kHz)'),
  ];

  @override
  void dispose() {
    _monitorFlyout.dispose();
    super.dispose();
  }

  static double _sanitizeAmp(double raw) {
    if (raw.isNaN || raw <= 0.0) return 0.0;
    if (raw == double.infinity) return 2.0;
    return raw.clamp(0.0, 4.0);
  }

  static double _sanitizeDb(double raw, {double fallback = -96.0}) {
    if (raw.isNaN || raw == double.negativeInfinity) return fallback;
    if (raw == double.infinity) return 6.0;
    return raw.clamp(-96.0, 24.0);
  }

  static double _sanitizeGr(double raw) {
    if (!raw.isFinite) return 0.0;
    // C++ SoftwareLimiter reports negative dB reduction (-12.0..0.0 dB);
    // display positive magnitude in [0..36] dB so GR ladder & readout work live.
    return raw.abs().clamp(0.0, 36.0);
  }

  bool _lastActive = false;

  void _ingest(SharedStats stats, bool active) {
    if (identical(stats, _lastStats) && active == _lastActive) return;
    _lastStats = stats;
    _lastActive = active;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final dt = _lastTickMs == 0
        ? 0.016
        : ((nowMs - _lastTickMs) / 1000.0).clamp(0.008, 0.12);
    _lastTickMs = nowMs;

    if (!active) {
      // Snap cleanly to zero when bypassed or APO stops abruptly so IIR
      // ballistics never freeze LEDs mid-air after _statsIdle halts ticks!
      _smoothPeakL = 0.0;
      _smoothPeakR = 0.0;
      _smoothRmsL = 0.0;
      _smoothRmsR = 0.0;
      _holdPeakL = 0.0;
      _holdPeakR = 0.0;
      _smoothGrDb = 0.0;
      return;
    }

    final pL = _sanitizeAmp(stats.outputPeakL);
    final pR = _sanitizeAmp(stats.outputPeakR);
    final rL = _sanitizeAmp(stats.outputRmsL);
    final rR = _sanitizeAmp(stats.outputRmsR);
    final gr = _sanitizeGr(stats.truePeakGrDb);

    final fastFall = math.pow(10.0, -(42.0 * dt) / 20.0).toDouble();
    final holdFall = math.pow(10.0, -(10.0 * dt) / 20.0).toDouble();

    _smoothPeakL = pL >= _smoothPeakL ? pL : math.max(pL, _smoothPeakL * fastFall);
    _smoothPeakR = pR >= _smoothPeakR ? pR : math.max(pR, _smoothPeakR * fastFall);
    _smoothRmsL = rL >= _smoothRmsL ? rL : math.max(rL, _smoothRmsL * fastFall);
    _smoothRmsR = rR >= _smoothRmsR ? rR : math.max(rR, _smoothRmsR * fastFall);
    _holdPeakL = pL >= _holdPeakL ? pL : math.max(pL, _holdPeakL * holdFall);
    _holdPeakR = pR >= _holdPeakR ? pR : math.max(pR, _holdPeakR * holdFall);
    _smoothGrDb = gr >= _smoothGrDb ? gr : math.max(0.0, _smoothGrDb - 24.0 * dt);
  }

  void _toggleMonitorMode(ViperState state, int mode) {
    state.setMonitorMode(state.monitorMode == mode ? 0 : mode);
  }

  void _openMonitorFlyout(ViperState state) {
    _monitorFlyout.showFlyout<void>(
      barrierColor: Colors.transparent,
      placementMode: FlyoutPlacementMode.topRight,
      builder: (ctx) => MenuFlyout(
        items: [
          for (final opt in _allMonitorModes)
            MenuFlyoutItem(
              text: Text(
                '${state.monitorMode == opt.$1 ? "* " : "  "}${opt.$2}: ${opt.$3}',
                style: const TextStyle(fontSize: 11.5),
              ),
              onPressed: () => state.setMonitorMode(opt.$1),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final tickerActive = TickerMode.valuesOf(context).enabled;

    return Container(
      width: widget.width,
      decoration: BoxDecoration(
        color: AppColors.panelBackground,
        border: Border(left: BorderSide(color: AppColors.divider)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final maxH = constraints.maxHeight.isFinite
              ? constraints.maxHeight
              : 600.0;
          final compact = maxH < 450.0;
          final meterSection = _buildMeterAndReadoutSection(
            state,
            tickerActive: tickerActive,
          );
          final lowerControls = _buildLowerControls(state, compact: compact);

          if (compact) {
            final meterH = (maxH * 0.40).clamp(96.0, 156.0);
            return Column(
              children: [
                _buildHeader(),
                SizedBox(height: meterH, child: meterSection),
                Container(height: 1, color: AppColors.divider),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
                    child: lowerControls,
                  ),
                ),
              ],
            );
          }

          return Column(
            children: [
              _buildHeader(),
              Expanded(child: meterSection),
              Container(height: 1, color: AppColors.divider),
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 7, 8, 8),
                child: lowerControls,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildHeader() {
    return Container(
      height: 26,
      padding: const EdgeInsets.symmetric(horizontal: 7),
      decoration: BoxDecoration(
        color: AppColors.surfaceElevated,
        border: Border(bottom: BorderSide(color: AppColors.divider)),
      ),
      child: Row(
        children: [
          Flexible(
            child: Text(
              'MASTER',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 9.0,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.5,
                color: AppColors.subtitleText,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMeterAndReadoutSection(
    ViperState state, {
    bool tickerActive = true,
  }) {
    Widget buildBody(SharedStats stats) {
      final active = state.effectiveMasterEnabled && state.apoProcessing;
      _ingest(stats, active);

      final tpL = active ? _sanitizeDb(stats.truePeakDbL) : -96.0;
      final tpR = active ? _sanitizeDb(stats.truePeakDbR) : -96.0;
      final rawTpMax = math.max(tpL, tpR);
      final samplePeakDb = active
          ? VizMath.ampToDb(math.max(_smoothPeakL, _smoothPeakR), floorDb: -96.0)
          : -96.0;
      final tpMax = rawTpMax > -95.0 ? rawTpMax : samplePeakDb;
      final lufs = active
          ? _sanitizeDb(stats.lufsMomentary, fallback: -70.0)
          : -70.0;
      final gr = _smoothGrDb;

      final tpText = formatSignedDb(
        tpMax,
        decimals: 1,
        suffix: '',
        floorInfinityDb: -69.5,
      );
      final lufsText = lufs <= -69.5 ? '-∞' : lufs.toStringAsFixed(1);
      final grText = gr < 0.05 ? '0.0' : '-${gr.toStringAsFixed(1)}';
      final tpHot = tpMax > -0.3;

      return Padding(
        padding: const EdgeInsets.fromLTRB(7, 6, 7, 6),
        child: Column(
          children: [
            // Calibrated vertical Stereo True-Peak/RMS LED Ladder + GR bar
            Expanded(
              child: Container(
                decoration: BoxDecoration(
                  color: AppColors.meterWell,
                  borderRadius: BorderRadius.circular(2.5),
                  border: Border.all(color: AppColors.hairline, width: 0.9),
                ),
                padding: const EdgeInsets.fromLTRB(5, 6, 5, 5),
                child: CustomPaint(
                  size: Size.infinite,
                  painter: _VerticalMasterMeterPainter(
                    peakFracL: MasterMeterBridge.dbToMeterFrac(
                      VizMath.ampToDb(_smoothPeakL, floorDb: -60.0),
                    ),
                    peakFracR: MasterMeterBridge.dbToMeterFrac(
                      VizMath.ampToDb(_smoothPeakR, floorDb: -60.0),
                    ),
                    rmsFracL: MasterMeterBridge.dbToMeterFrac(
                      VizMath.ampToDb(_smoothRmsL, floorDb: -60.0),
                    ),
                    rmsFracR: MasterMeterBridge.dbToMeterFrac(
                      VizMath.ampToDb(_smoothRmsR, floorDb: -60.0),
                    ),
                    holdFracL: MasterMeterBridge.dbToMeterFrac(
                      VizMath.ampToDb(_holdPeakL, floorDb: -60.0),
                    ),
                    holdFracR: MasterMeterBridge.dbToMeterFrac(
                      VizMath.ampToDb(_holdPeakR, floorDb: -60.0),
                    ),
                    clipL: _smoothPeakL >= 0.995 || tpL > -0.1,
                    clipR: _smoothPeakR >= 0.995 || tpR > -0.1,
                    grFrac: (gr / 18.0).clamp(0.0, 1.0),
                    tickColor: AppColors.disabledText,
                    wellColor: AppColors.recessedSurface,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 5),
            // Compact tabular telemetry strip
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              decoration: BoxDecoration(
                color: AppColors.recessedSurface,
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: AppColors.hairline, width: 0.8),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _readoutRow('LUFS', lufsText, AppColors.enabledText),
                  const SizedBox(height: 2),
                  _readoutRow(
                    'dBTP',
                    tpText,
                    tpHot ? AppColors.danger : AppColors.subtitleText,
                  ),
                  const SizedBox(height: 2),
                  _readoutRow(
                    'GR',
                    grText,
                    gr > 0.1 ? AppColors.warning : AppColors.subtitleText,
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return RepaintBoundary(
      child: tickerActive
          ? ValueListenableBuilder<SharedStats>(
              valueListenable: state.statsNotifier,
              builder: (context, stats, _) => buildBody(stats),
            )
          : buildBody(state.statsNotifier.value),
    );
  }

  Widget _readoutRow(String label, String val, Color valueColor) {
    return Row(
      children: [
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontFamily: 'Consolas',
              fontSize: 8.5,
              fontWeight: FontWeight.w700,
              color: AppColors.subtitleText,
            ),
          ),
        ),
        const SizedBox(width: 4),
        Flexible(
          child: Align(
            alignment: Alignment.centerRight,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                val,
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 9.5,
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: valueColor,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildLowerControls(ViperState state, {required bool compact}) {
    final outVol = state.active.out.volume.clamp(0, 200);
    final outDb = outVol == 0 ? -60.0 : 20.0 * math.log(outVol / 100.0) / math.ln10;
    final outStr = outVol == 0
        ? '-∞'
        : formatSignedDb(outDb, decimals: 1, suffix: '');

    final lim = state.active.out.limiter.clamp(30, 100);
    final limDb = 20.0 * math.log(lim / 100.0) / math.ln10;
    final limStr = formatSignedDb(limDb, decimals: 1, suffix: '');

    final isMuted = widget.systemVolume <= 0.001;
    final monName = monitorModeName(state.monitorMode);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Output Gain Trim (0..200 -> 100 == exact neutral 0.0 dB)
        _miniTrimRow(
          label: 'OUT',
          valueStr: '${outStr}dB',
          value: outVol.toDouble(),
          min: 0,
          max: 200,
          divisions: 200,
          defaultValue: 100.0,
          showCenterTick: true,
          onChanged: state.masterEnabled
              ? (v) => state.update((s) => s.out.volume = v.round())
              : null,
          onEditValue: state.masterEnabled
              ? () => NumberInputDialog.show(
                    context,
                    label: 'Output Gain',
                    value: outVol == 0 ? -60.0 : outDb,
                    min: -60.0,
                    max: 6.0,
                    decimals: 1,
                    unit: 'dB',
                    onCommit: (db) {
                      final pct = db <= -59.9
                          ? 0
                          : (100.0 * math.pow(10.0, db / 20.0))
                              .round()
                              .clamp(0, 200);
                      state.update((s) => s.out.volume = pct);
                    },
                  )
              : null,
        ),
        const SizedBox(height: 3),
        // Limiter Ceiling Trim
        _miniTrimRow(
          label: 'CEIL',
          valueStr: '${limStr}dB',
          value: lim.toDouble(),
          min: 30,
          max: 100,
          divisions: 70,
          defaultValue: 100.0,
          onChanged: state.masterEnabled
              ? (v) => state.update((s) => s.out.limiter = v.round())
              : null,
          onEditValue: state.masterEnabled
              ? () => NumberInputDialog.show(
                    context,
                    label: 'Limiter Ceiling',
                    value: limDb,
                    min: -10.5,
                    max: 0.0,
                    decimals: 1,
                    unit: 'dB',
                    onCommit: (db) {
                      final pct = (100.0 * math.pow(10.0, db / 20.0))
                          .round()
                          .clamp(30, 100);
                      state.update((s) => s.out.limiter = pct);
                    },
                  )
              : null,
        ),
        const SizedBox(height: 5),
        StudioPressable(
          onPressed: state.masterEnabled
              ? () => state.update(
                  (s) => s.out.truePeakLimiter = !s.out.truePeakLimiter,
                )
              : null,
          semanticLabel: '4x True-Peak ISP Limiter',
          semanticToggled: state.active.out.truePeakLimiter,
          focusBorderRadius: BorderRadius.circular(2.5),
          builder: (_, hovered, _, _) => Container(
            height: 20,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: state.active.out.truePeakLimiter
                  ? AppColors.accent.withValues(alpha: hovered ? 0.24 : 0.18)
                  : (hovered
                        ? AppColors.surfaceElevated
                        : AppColors.recessedSurface),
              borderRadius: BorderRadius.circular(2.5),
              border: Border.all(
                color: state.active.out.truePeakLimiter
                    ? AppColors.accent
                    : (hovered ? AppColors.hairlineHover : AppColors.hairline),
                width: 0.8,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: state.active.out.truePeakLimiter
                        ? AppColors.accent
                        : AppColors.disabledText,
                  ),
                ),
                const SizedBox(width: 5),
                Expanded(
                  child: Text(
                    '4× TRUE PEAK',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 8.5,
                      fontWeight: FontWeight.w700,
                      color: state.active.out.truePeakLimiter
                          ? AppColors.enabledText
                          : AppColors.subtitleText,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            StudioPressable(
              onPressed: widget.onToggleMute,
              tooltip: isMuted ? 'Unmute System Audio' : 'Mute System Audio',
              semanticLabel: isMuted ? 'Unmute System Audio' : 'Mute System Audio',
              focusBorderRadius: BorderRadius.circular(2),
              builder: (_, hovered, _, _) => Padding(
                padding: const EdgeInsets.all(2),
                child: Icon(
                  isMuted ? FluentIcons.volume_disabled : FluentIcons.volume2,
                  size: 11.5,
                  color: isMuted
                      ? AppColors.danger
                      : (hovered
                            ? AppColors.enabledText
                            : AppColors.subtitleText),
                ),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: StudioSlider(
                value: widget.systemVolume.clamp(0.0, 1.0),
                min: 0.0,
                max: 1.0,
                height: 16,
                thumbRadius: 4.8,
                semanticLabel: 'System Volume',
                onChanged: widget.onSystemVolumeChanged,
              ),
            ),
            const SizedBox(width: 3),
            LockedTextWidth(
              sizerSamples: const ['100%'],
              alignment: Alignment.centerRight,
              style: const TextStyle(
                fontFamily: 'Consolas',
                fontSize: 8.5,
                fontWeight: FontWeight.w600,
                fontFeatures: [FontFeature.tabularFigures()],
              ),
              child: Text(
                '${(widget.systemVolume.clamp(0.0, 1.0) * 100).round()}%',
                maxLines: 1,
                softWrap: false,
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 8.5,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                  color: AppColors.subtitleText,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Container(height: 1, color: AppColors.divider),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: _monBtn(
                label: 'MONO',
                active: state.monitorMode == 1,
                activeColor: AppColors.warning,
                onTap: () => _toggleMonitorMode(state, 1),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: _monBtn(
                label: 'SIDE',
                active: state.monitorMode == 2,
                activeColor: AppColors.accent,
                onTap: () => _toggleMonitorMode(state, 2),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Row(
          children: [
            Expanded(
              child: _monBtn(
                label: 'DIM',
                active: state.monitorMode == 7,
                activeColor: AppColors.accent,
                onTap: () => _toggleMonitorMode(state, 7),
              ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: _monBtn(
                label: 'ØR',
                active: state.monitorMode == 6,
                activeColor: AppColors.danger,
                onTap: () => _toggleMonitorMode(state, 6),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        FlyoutTarget(
          controller: _monitorFlyout,
          child: StudioPressable(
            onPressed: () => _openMonitorFlyout(state),
            tooltip: 'Control Room Monitor Routing (11 modes incl. Band Solo)',
            semanticLabel: 'Monitor Routing $monName',
            focusBorderRadius: BorderRadius.circular(2.5),
            builder: (_, hovered, _, _) => Container(
              height: 20,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                color: state.monitorMode != 0
                    ? AppColors.warning.withValues(alpha: 0.16)
                    : (hovered
                          ? AppColors.surfaceElevated
                          : AppColors.recessedSurface),
                borderRadius: BorderRadius.circular(2.5),
                border: Border.all(
                  color: state.monitorMode != 0
                      ? AppColors.warning.withValues(alpha: 0.65)
                      : (hovered ? AppColors.hairlineHover : AppColors.hairline),
                  width: 0.8,
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'MON: $monName',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 8.5,
                        fontWeight: FontWeight.w700,
                        color: state.monitorMode != 0
                            ? AppColors.enabledText
                            : AppColors.subtitleText,
                      ),
                    ),
                  ),
                  Icon(
                    FluentIcons.chevron_down,
                    size: 8.5,
                    color: AppColors.subtitleText,
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _miniTrimRow({
    required String label,
    required String valueStr,
    required double value,
    required double min,
    required double max,
    int? divisions,
    double? defaultValue,
    bool showCenterTick = false,
    required ValueChanged<double>? onChanged,
    VoidCallback? onEditValue,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 8.5,
                  fontWeight: FontWeight.w700,
                  color: AppColors.subtitleText,
                ),
              ),
            ),
            const SizedBox(width: 4),
            Flexible(
              child: Align(
                alignment: Alignment.centerRight,
                child: StudioPressable(
                  onPressed: onEditValue,
                  tooltip: onEditValue != null
                      ? 'Click to type exact $label value (or double-click slider / press 0 to reset)'
                      : null,
                  semanticLabel: 'Edit $label ($valueStr)',
                  focusBorderRadius: BorderRadius.circular(2),
                  builder: (_, hovered, _, _) => FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerRight,
                    child: Text(
                      valueStr,
                      maxLines: 1,
                      softWrap: false,
                      style: TextStyle(
                        fontFamily: 'Consolas',
                        fontSize: 8.5,
                        fontWeight: FontWeight.w600,
                        fontFeatures: const [FontFeature.tabularFigures()],
                        color: hovered && onEditValue != null
                            ? AppColors.accentText
                            : AppColors.enabledText,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
        StudioSlider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          defaultValue: defaultValue,
          height: 15,
          thumbRadius: 4.6,
          showCenterTick: showCenterTick,
          semanticLabel: label,
          onChanged: onChanged,
        ),
      ],
    );
  }

  Widget _monBtn({
    required String label,
    required bool active,
    required Color activeColor,
    required VoidCallback onTap,
  }) {
    return StudioPressable(
      onPressed: onTap,
      semanticLabel: 'Monitor $label',
      semanticToggled: active,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _, _) => Container(
        height: 20,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: active
              ? activeColor.withValues(alpha: 0.24)
              : (hovered
                    ? AppColors.surfaceElevated
                    : AppColors.recessedSurface),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: active
                ? activeColor
                : (hovered ? AppColors.hairlineHover : AppColors.hairline),
            width: 0.8,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontFamily: 'Consolas',
            fontSize: 8.8,
            fontWeight: FontWeight.w700,
            color: active ? AppColors.enabledText : AppColors.subtitleText,
          ),
        ),
      ),
    );
  }
}

class _VerticalMasterMeterPainter extends CustomPainter {
  final double peakFracL;
  final double peakFracR;
  final double rmsFracL;
  final double rmsFracR;
  final double holdFracL;
  final double holdFracR;
  final bool clipL;
  final bool clipR;
  final double grFrac;
  final Color tickColor;
  final Color wellColor;

  static const List<int> _dbTicks = [0, -6, -12, -24, -36, -48];

  const _VerticalMasterMeterPainter({
    required this.peakFracL,
    required this.peakFracR,
    required this.rmsFracL,
    required this.rmsFracR,
    required this.holdFracL,
    required this.holdFracR,
    required this.clipL,
    required this.clipR,
    required this.grFrac,
    required this.tickColor,
    required this.wellColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width < 20 || size.height < 24) return;

    const double clipH = 5.0;
    const double footerH = 12.0;
    final double meterTop = clipH + 3.0;
    final double meterBot = math.max(meterTop + 10.0, size.height - footerH);
    final double meterH = meterBot - meterTop;

    // Horizontal layout: [Ruler 22px] [L bar] [gap] [R bar] [gap] [GR bar 6px]
    const double rulerW = 22.0;
    const double grW = 6.0;
    const double gap = 3.0;
    final double stereoAvail = math.max(12.0, size.width - rulerW - grW - gap * 3);
    final double chW = math.max(6.0, stereoAvail * 0.5);
    final double xL = rulerW + gap;
    final double xR = xL + chW + gap;
    final double xGr = xR + chW + gap;

    // 1. Calibrated dB ruler ticks using bounded StudioTextCache (zero leak!)
    final tickStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 7.8,
      fontWeight: FontWeight.w500,
      color: tickColor,
    );
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.07)
      ..strokeWidth = 0.7;

    double lastLabelY = -999.0;
    for (final db in _dbTicks) {
      final frac = MasterMeterBridge.dbToMeterFrac(db.toDouble());
      final y = meterBot - frac * meterH;
      canvas.drawLine(Offset(xL, y), Offset(xR + chW, y), gridPaint);
      if ((y - lastLabelY).abs() >= 12.0) {
        final tp = StudioTextCache.get('$db', tickStyle);
        tp.paint(
          canvas,
          Offset(rulerW - tp.width - 2.0, (y - tp.height * 0.5).clamp(meterTop - 2, meterBot - tp.height)),
        );
        lastLabelY = y;
      }
    }

    // 2. Stereo L & R channels
    _paintChannel(canvas, xL, chW, meterTop, meterBot, clipH, peakFracL, rmsFracL, holdFracL, clipL);
    _paintChannel(canvas, xR, chW, meterTop, meterBot, clipH, peakFracR, rmsFracR, holdFracR, clipR);

    // 3. Adjacent Gain Reduction bar (drops downward from 0 dB top)
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTRB(xGr, meterTop, xGr + grW, meterBot),
        const Radius.circular(1.5),
      ),
      Paint()..color = wellColor,
    );
    if (grFrac > 0.004) {
      final grH = (grFrac.clamp(0.0, 1.0) * meterH).clamp(1.5, meterH);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(xGr, meterTop, xGr + grW, meterTop + grH),
          const Radius.circular(1.5),
        ),
        Paint()..color = const Color(0xFFF59E0B),
      );
    }

    // 4. Channel footer letters (L / R / G)
    final chStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 7.5,
      fontWeight: FontWeight.w700,
      color: tickColor,
    );
    for (final item in [
      ('L', xL + chW * 0.5),
      ('R', xR + chW * 0.5),
      ('G', xGr + grW * 0.5),
    ]) {
      final tp = StudioTextCache.get(item.$1, chStyle);
      tp.paint(canvas, Offset(item.$2 - tp.width * 0.5, meterBot + 2.0));
    }
  }

  void _paintChannel(
    Canvas canvas,
    double x,
    double w,
    double top,
    double bot,
    double clipH,
    double peakFrac,
    double rmsFrac,
    double holdFrac,
    bool clip,
  ) {
    final h = bot - top;

    // Clip LED block at very top
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(x, 0.0, w, clipH),
        const Radius.circular(1.2),
      ),
      Paint()
        ..color = clip
            ? const Color(0xFFEF4444)
            : Colors.white.withValues(alpha: 0.08),
    );

    // Meter cavity well
    final wellRect = Rect.fromLTRB(x, top, x + w, bot);
    canvas.drawRRect(
      RRect.fromRectAndRadius(wellRect, const Radius.circular(1.5)),
      Paint()..color = wellColor,
    );

    // Warm amber-orange LED bar gradient (orange -> gold -> red clip)
    const meterGrad = LinearGradient(
      begin: Alignment.bottomCenter,
      end: Alignment.topCenter,
      colors: [
        Color(0xFFC25E00),
        Color(0xFFF5820D),
        Color(0xFFFFA81C),
        Color(0xFFEF4444),
      ],
      stops: [0.0, 0.58, 0.88, 0.97],
    );

    // Peak envelope bar (soft alpha)
    final pFrac = peakFrac.clamp(0.0, 1.0);
    if (pFrac > 0.004) {
      final py = bot - pFrac * h;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(x, py, x + w, bot),
          const Radius.circular(1.0),
        ),
        Paint()
          ..shader = meterGrad.createShader(wellRect)
          ..colorFilter = const ColorFilter.mode(
            Color(0xA8FFFFFF),
            BlendMode.modulate,
          ),
      );
    }

    // RMS solid core bar
    final rFrac = rmsFrac.clamp(0.0, 1.0);
    if (rFrac > 0.004) {
      final ry = bot - rFrac * h;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(x + 1.0, ry, x + w - 1.0, bot),
          const Radius.circular(0.8),
        ),
        Paint()..shader = meterGrad.createShader(wellRect),
      );
    }

    // Crisp hardware LED segmentation slits
    final slitPaint = Paint()
      ..color = Colors.black.withValues(alpha: 0.42)
      ..strokeWidth = 1.0;
    for (double sy = bot - 4.0; sy > top + 2.0; sy -= 4.0) {
      canvas.drawLine(Offset(x, sy), Offset(x + w, sy), slitPaint);
    }

    // Floating Peak-Hold hairline
    final hFrac = holdFrac.clamp(0.0, 1.0);
    if (hFrac > 0.01) {
      final hy = bot - hFrac * h;
      canvas.drawLine(
        Offset(x, hy),
        Offset(x + w, hy),
        Paint()
          ..color = hFrac > 0.94
              ? const Color(0xFFEF4444)
              : const Color(0xFFFFFBEB)
          ..strokeWidth = 1.6,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _VerticalMasterMeterPainter old) =>
      old.peakFracL != peakFracL ||
      old.peakFracR != peakFracR ||
      old.rmsFracL != rmsFracL ||
      old.rmsFracR != rmsFracR ||
      old.holdFracL != holdFracL ||
      old.holdFracR != holdFracR ||
      old.clipL != clipL ||
      old.clipR != clipR ||
      old.grFrac != grFrac ||
      old.tickColor != tickColor ||
      old.wellColor != wellColor;
}
