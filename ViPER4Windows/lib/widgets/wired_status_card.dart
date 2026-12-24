import 'dart:math' as math;

import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/device_detection_service.dart';
import 'package:viper4windows/services/shared_stats_service.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/db_format.dart';
import 'package:viper4windows/widgets/glass_card.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';

/// Deterministic, factual Windows WASAPI / APO audio pipeline telemetry for any
/// active render endpoint (wired DAC, analog, HDMI/Optical, or Bluetooth).
class AudioPipelineSnapshot {
  final bool active;
  final int effectiveSampleRate;
  final int validBits;
  final int containerBits;
  final int channels;
  final double nominalPcmKbps;
  final double quantumMs;
  final double dspMs;

  const AudioPipelineSnapshot({
    required this.active,
    required this.effectiveSampleRate,
    required this.validBits,
    required this.containerBits,
    required this.channels,
    required this.nominalPcmKbps,
    required this.quantumMs,
    required this.dspMs,
  });

  static AudioPipelineSnapshot compute(
    WiredDeviceInfo info,
    SharedStats stats,
    int apoSampleRate,
  ) {
    final sr = stats.streamSampleRate > 0
        ? stats.streamSampleRate
        : (apoSampleRate > 0 ? apoSampleRate : info.sampleRate);
    final validBits = info.validBits > 0 ? info.validBits : 32;
    final containerBits =
        info.containerBits > 0 ? info.containerBits : validBits;
    final ch = info.channels > 0
        ? info.channels
        : (stats.streamChannels > 0 ? stats.streamChannels : 2);
    final active = stats.isStreamActive && sr > 0;
    final nominalPcmKbps = sr > 0 ? (sr * validBits * ch / 1000.0) : 0.0;
    final qFrames = stats.blockFrames > 0
        ? stats.blockFrames
        : stats.streamMaxFrames;
    final quantumMs = (sr > 0 && qFrames > 0) ? (qFrames * 1000.0 / sr) : 0.0;
    final dspMs = (stats.cpuMicroseconds / 1000.0).clamp(0.0, 999.0);

    return AudioPipelineSnapshot(
      active: active,
      effectiveSampleRate: sr,
      validBits: validBits,
      containerBits: containerBits,
      channels: ch,
      nominalPcmKbps: nominalPcmKbps,
      quantumMs: quantumMs,
      dspMs: dspMs,
    );
  }
}

String formatKbps(double kbps, {bool decimals = false}) {
  if (!kbps.isFinite || kbps <= 0.05) return '0 kbps';
  final rounded = decimals ? kbps.toStringAsFixed(1) : kbps.round().toString();
  final parts = rounded.split('.');
  final intPart = parts[0];
  final buf = StringBuffer();
  for (int i = 0; i < intPart.length; i++) {
    final posFromRight = intPart.length - i;
    if (i > 0 && posFromRight % 3 == 0) buf.write(',');
    buf.write(intPart[i]);
  }
  if (parts.length > 1) {
    buf.write('.');
    buf.write(parts[1]);
  }
  return '$buf kbps';
}

String formatSampleRateKhz(int hz) {
  if (hz <= 0) return '--';
  final khz = hz / 1000.0;
  if (hz % 1000 == 0) return '${khz.toInt()} kHz';
  return '${khz.toStringAsFixed(1)} kHz';
}

String formatPipelineFlags(SharedStats stats, double quantumMs) {
  final flags = <String>[];
  if (stats.isStreamActive) flags.add('ACTIVE');
  if (stats.isInPlace) flags.add('INPLACE');
  if (stats.isFloat32Mix) flags.add('FLOAT32_MIX');
  if (stats.isDouble64Dsp) {
    flags.add('FLOAT64_DSP');
    if (stats.isSimdNeon) {
      flags.add('NEON');
    } else if (stats.isSimdAvx512) {
      flags.add('AVX512');
    } else if (stats.isSimdAvx2) {
      flags.add('AVX2+FMA');
    } else {
      flags.add('SSE2');
    }
  }
  if (stats.isDeepBuffer) {
    flags.add('DEEP_BUFFER');
  } else if (stats.isLowLatency) {
    flags.add('LOW_LATENCY');
  } else if (stats.isStdBuffer || (stats.streamFlags != 0 && quantumMs > 0)) {
    flags.add('STD_BUFFER');
  }
  if (stats.isMasterBypass) flags.add('BYPASS');
  if (flags.isEmpty) flags.add('IDLE');
  return flags.join(' | ');
}

/// Compact header badge showing the real Windows PCM format alongside live
/// APO DSP compute time (ms/blk) and real-time stereo output level (dBFS).
/// Zero fake VBR kbps; pauses automatically when offstage / minimized to tray.
class AudioPipelineHeaderBadge extends StatelessWidget {
  final VoidCallback onTap;
  final bool showLivePeak;

  const AudioPipelineHeaderBadge({
    super.key,
    required this.onTap,
    this.showLivePeak = true,
  });

  static String formatLiveDspMs(SharedStats stats, bool active) {
    if (!active || stats.cpuMicroseconds <= 0) return '-- ms';
    final ms = (stats.cpuMicroseconds / 1000.0).clamp(0.0, 999.9);
    return '${ms.toStringAsFixed(2)} ms';
  }

  static String formatLivePeakDbfs(SharedStats stats, bool active) {
    if (!active) return '-∞ dBFS';
    final pL = stats.outputPeakL.isFinite ? stats.outputPeakL.abs() : 0.0;
    final pR = stats.outputPeakR.isFinite ? stats.outputPeakR.abs() : 0.0;
    final peak = math.max(pL, pR);
    if (peak <= 1e-4) return '-∞ dBFS';
    final db = (20.0 * math.log(peak) / math.ln10).clamp(-80.0, 12.0);
    return formatSignedDb(db, decimals: 1, suffix: ' dBFS');
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final info = context.select<ViperState, WiredDeviceInfo>(
      (s) => s.wiredDeviceInfo,
    );
    final apoSr = context.select<ViperState, int>((s) => s.apoSampleRate);
    final active = context.select<ViperState, bool>(
      (s) => s.apoConnected && s.apoProcessing,
    );
    final statsNotifier = context.read<ViperState>().statsNotifier;
    final tickerActive = TickerMode.valuesOf(context).enabled;

    final sr = apoSr > 0 ? apoSr : info.sampleRate;
    if (sr <= 0 && info.name.isEmpty) return const SizedBox.shrink();

    final bits = info.validBits > 0 ? info.validBits : 32;
    final ch = info.channels > 0 ? info.channels : 2;
    final kbps = sr > 0 ? (sr * bits * ch / 1000.0) : 0.0;
    final srShort = sr >= 1000
        ? '${(sr / 1000.0).toStringAsFixed(sr % 1000 == 0 ? 0 : 1)}k'
        : '--';
    final pcmText = kbps > 0
        ? '${bits}b/$srShort · ${formatKbps(kbps)}'
        : '${bits}b/$srShort';

    Widget buildBadge(SharedStats stats) {
      final dspStr = formatLiveDspMs(stats, active);
      final peakStr = formatLivePeakDbfs(stats, active);
      final fullTip = info.name.isNotEmpty
          ? '${info.name} (${info.busLabel})\nPCM: $pcmText (constant WASAPI rate)\nLive APO DSP: $dspStr / block  ·  Output: $peakStr\nClick for Driver & Pipeline Status'
          : 'Audio Pipeline: $pcmText · DSP $dspStr · $peakStr\nClick for Driver & Pipeline Status';

      return StudioPressable(
        key: const ValueKey('header_pipeline_badge'),
        onPressed: onTap,
        tooltip: fullTip,
        semanticLabel: 'Audio Pipeline $pcmText, DSP $dspStr, Output $peakStr',
        focusBorderRadius: BorderRadius.circular(2.5),
        builder: (_, hovered, pressed, _) => Container(
          height: 28,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: pressed || hovered
                ? AppColors.surfaceElevated
                : AppColors.recessedSurface,
            borderRadius: BorderRadius.circular(2.5),
            border: Border.all(
              color: hovered ? AppColors.hairlineHover : AppColors.hairline,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              LockedTextWidth(
                sizerSamples: const ['32b/192.0k · 18,432 kbps'],
                style: const TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 9.8,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
                child: Text(
                  pcmText,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 9.8,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: AppColors.enabledText,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Container(width: 1, height: 12, color: AppColors.hairline),
              const SizedBox(width: 6),
              LockedTextWidth(
                key: const ValueKey('header_pipeline_dsp_ms'),
                sizerSamples: const ['999.99 ms', '-- ms'],
                alignment: Alignment.centerRight,
                style: const TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
                child: Text(
                  dspStr,
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                    color: active ? AppColors.accentText : AppColors.subtitleText,
                  ),
                ),
              ),
              if (showLivePeak) ...[
                const SizedBox(width: 5),
                LockedTextWidth(
                  key: const ValueKey('header_pipeline_peak_dbfs'),
                  sizerSamples: const ['-80.0 dBFS', '-∞ dBFS'],
                  alignment: Alignment.centerRight,
                  style: const TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                  child: Text(
                    peakStr,
                    maxLines: 1,
                    softWrap: false,
                    style: TextStyle(
                      fontFamily: 'Consolas',
                      fontSize: 9.5,
                      fontWeight: FontWeight.w600,
                      fontFeatures: const [FontFeature.tabularFigures()],
                      color: AppColors.subtitleText,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    return tickerActive
        ? ValueListenableBuilder<SharedStats>(
            valueListenable: statsNotifier,
            builder: (_, stats, _) => buildBadge(stats),
          )
        : buildBadge(statsNotifier.value);
  }
}

/// Factual Active Audio Pipeline card displayed on Driver Status.
/// Supports every active Windows render endpoint (Wired USB/Analog/HDMI/Optical
/// and Wireless/Bluetooth) with real WASAPI format and APO DSP telemetry.
class AudioPipelineCard extends StatelessWidget {
  final WiredDeviceInfo? deviceInfoOverride;

  const AudioPipelineCard({super.key, this.deviceInfoOverride});

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final info =
        deviceInfoOverride ??
        context.select<ViperState, WiredDeviceInfo>((s) => s.wiredDeviceInfo);
    final apoSampleRate = context.select<ViperState, int>((s) => s.apoSampleRate);
    final apoConnected = context.select<ViperState, bool>((s) => s.apoConnected);
    final currentDeviceName = context.select<ViperState, String>(
      (s) => s.currentDeviceName,
    );
    final statsNotifier = context.read<ViperState>().statsNotifier;
    final tickerActive = TickerMode.valuesOf(context).enabled;

    final deviceLabel = info.name.isNotEmpty
        ? info.name
        : (currentDeviceName.isNotEmpty
              ? currentDeviceName
              : 'Default Render Endpoint');
    final transportLabel = (info.id.isNotEmpty || info.name.isNotEmpty)
        ? info.busLabel
        : 'WASAPI Shared Mix';

    Widget buildLiveBody(SharedStats stats) {
      final snap = AudioPipelineSnapshot.compute(info, stats, apoSampleRate);
      final formatLabel = info.isFloat
          ? '${snap.validBits}-bit IEEE Float'
          : (snap.containerBits > snap.validBits
                ? '${snap.validBits}-bit PCM (${snap.containerBits}-bit container)'
                : '${snap.validBits}-bit PCM');
      final chLabel = switch (snap.channels) {
        1 => 'Mono (1 ch)',
        2 => 'Stereo (2 ch)',
        6 => '5.1 Surround (6 ch)',
        8 => '7.1 Surround (8 ch)',
        _ => '${snap.channels} Channels',
      };
      final quantumText = snap.quantumMs > 0
          ? '${snap.quantumMs.toStringAsFixed(1)} ms (${stats.blockFrames > 0 ? stats.blockFrames : stats.streamMaxFrames} frames)'
          : 'Idle';
      final dspText = snap.active
          ? '${snap.dspMs.toStringAsFixed(2)} ms / block'
          : 'Idle';
      final livePeakText = AudioPipelineHeaderBadge.formatLivePeakDbfs(
        stats,
        snap.active,
      );
      final qFrames = stats.blockFrames > 0
          ? stats.blockFrames
          : stats.streamMaxFrames;
      final String callbackRateText;
      if (!snap.active) {
        callbackRateText = 'Idle';
      } else if (stats.measuredFramesPerSec.isFinite &&
          stats.measuredFramesPerSec > 1.0) {
        final fpsKhz = (stats.measuredFramesPerSec / 1000.0).toStringAsFixed(1);
        if (qFrames > 0) {
          final cbHz = (stats.measuredFramesPerSec / qFrames)
              .clamp(0.0, 99999.0);
          callbackRateText = '${cbHz.toStringAsFixed(1)} Hz (${fpsKhz}k fr/s)';
        } else {
          callbackRateText = '${fpsKhz}k fr/s';
        }
      } else {
        callbackRateText = 'Measuring...';
      }
      final flagsText = formatPipelineFlags(stats, snap.quantumMs);

      final statusStyle = TextStyle(
        fontFamily: 'Consolas',
        fontSize: 10,
        fontWeight: FontWeight.w700,
        color: snap.active ? AppColors.success : AppColors.subtitleText,
      );

      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: snap.active
                      ? AppColors.meterGreen
                      : (apoConnected
                            ? AppColors.meterAmber
                            : AppColors.meterRed),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Active Audio Pipeline',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.enabledText,
                  ),
                ),
              ),
              LockedTextWidth(
                sizerSamples: const ['STREAMING', 'IDLE'],
                style: statusStyle,
                alignment: Alignment.centerRight,
                child: Text(
                  snap.active ? 'STREAMING' : 'IDLE',
                  maxLines: 1,
                  softWrap: false,
                  style: statusStyle,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '$deviceLabel ($transportLabel)',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: AppColors.accentText,
            ),
          ),
          const SizedBox(height: 10),
          Container(height: 1, color: AppColors.divider),
          const SizedBox(height: 10),
          Wrap(
            spacing: 24,
            runSpacing: 10,
            children: [
              _metricCell(
                'Sample Rate',
                formatSampleRateKhz(snap.effectiveSampleRate),
                valueKey: const ValueKey('pipeline_sample_rate_value'),
                lockSamples: const ['768.0 kHz', '192.0 kHz', '44.1 kHz', '--'],
              ),
              _metricCell('Format', formatLabel),
              _metricCell(
                'Internal DSP',
                stats.internalDspLabel,
                valueKey: const ValueKey('pipeline_internal_dsp_value'),
                lockSamples: const [
                  '64-bit Double (ARM64 NEON)',
                  '64-bit Double (AVX2+FMA)',
                  '64-bit Double (AVX-512)',
                  '64-bit Double (SSE2)',
                  '32-bit Float',
                  'Idle',
                ],
              ),
              _metricCell('Channels', chLabel),
              _metricCell(
                'Nominal PCM Rate',
                formatKbps(snap.nominalPcmKbps),
                valueKey: const ValueKey('pipeline_pcm_rate_value'),
                lockSamples: const ['49,152 kbps', '18,432 kbps', '0 kbps'],
              ),
              _metricCell(
                'Buffer Quantum',
                quantumText,
                valueKey: const ValueKey('pipeline_quantum_value'),
                lockSamples: const ['21.3 ms (16384 frames)', '10.0 ms (1920 frames)', 'Idle'],
              ),
              _metricCell(
                'APO DSP Time',
                dspText,
                valueKey: const ValueKey('pipeline_dsp_time_value'),
                lockSamples: const ['999.99 ms / block', '10.00 ms / block', 'Idle'],
              ),
              _metricCell(
                'Live Output Peak',
                livePeakText,
                valueKey: const ValueKey('pipeline_live_peak_value'),
                lockSamples: const ['-80.0 dBFS', '+12.0 dBFS', '-∞ dBFS'],
              ),
              _metricCell(
                'APO Callback Rate',
                callbackRateText,
                valueKey: const ValueKey('pipeline_callback_rate_value'),
                lockSamples: const [
                  '3000.0 Hz (768.0k fr/s)',
                  '100.0 Hz (192.0k fr/s)',
                  'Measuring...',
                  'Idle',
                ],
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: AppColors.recessedSurface,
              borderRadius: BorderRadius.circular(2.5),
              border: Border.all(color: AppColors.hairline),
            ),
            child: Text(
              'PIPELINE FLAGS: $flagsText',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontFamily: 'Consolas',
                fontSize: 10,
                color: AppColors.subtitleText,
              ),
            ),
          ),
        ],
      );
    }

    return GlassCard(
      key: const ValueKey('audio_pipeline_card'),
      padding: const EdgeInsets.all(14),
      child: tickerActive
          ? ValueListenableBuilder<SharedStats>(
              valueListenable: statsNotifier,
              builder: (_, stats, _) => buildLiveBody(stats),
            )
          : buildLiveBody(statsNotifier.value),
    );
  }

  Widget _metricCell(
    String label,
    String value, {
    Key? valueKey,
    List<String>? lockSamples,
  }) {
    final valueStyle = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 12,
      fontWeight: FontWeight.w700,
      fontFeatures: const [FontFeature.tabularFigures()],
      color: AppColors.enabledText,
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minWidth: 140),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 10.5,
              fontWeight: FontWeight.w600,
              color: AppColors.subtitleText,
            ),
          ),
          const SizedBox(height: 2),
          if (lockSamples != null)
            LockedTextWidth(
              sizerSamples: lockSamples,
              style: valueStyle,
              alignment: Alignment.centerLeft,
              child: Text(
                value,
                key: valueKey,
                maxLines: 1,
                softWrap: false,
                style: valueStyle,
              ),
            )
          else
            Text(value, key: valueKey, style: valueStyle),
        ],
      ),
    );
  }
}
