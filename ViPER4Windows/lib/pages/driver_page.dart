import 'dart:io';

import 'package:fluent_ui/fluent_ui.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/services/apo_registration_service.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/utils/folder_launcher.dart';
import 'package:viper4windows/widgets/glass_card.dart';
import 'package:viper4windows/widgets/rack_grid.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';
import 'package:viper4windows/widgets/wired_status_card.dart';

final _log = AppLogger('DriverPage');

class DriverPage extends StatefulWidget {
  final ApoRegistrationService? registrationService;

  const DriverPage({super.key, this.registrationService});

  @override
  State<DriverPage> createState() => _DriverPageState();
}

class _DriverPageState extends State<DriverPage> {
  late final ApoRegistrationService _registration;
  List<ApoEndpointInfo> _endpoints = [];
  String? _endpointsError;
  bool _loading = false;
  bool _startAtBoot = false;

  int _logSourceTab = 0; // 0 = GUI log, 1 = APO Driver log
  String _logLevelFilter = 'ALL'; // ALL | ERROR | WARN | INFO
  List<String> _apoLogLines = const [];
  bool _loadingApoLog = false;

  @override
  void initState() {
    super.initState();
    _registration = widget.registrationService ?? ApoRegistrationService();
    FileLogger.shared.addListener(_onGuiLogChanged);
    if (widget.registrationService != null ||
        !context.read<ViperState>().isHeadlessTestMode) {
      _refreshEndpoints();
    }
    if (!context.read<ViperState>().isHeadlessTestMode) {
      _checkStartAtBoot();
      _refreshApoLog();
    }
  }

  @override
  void dispose() {
    FileLogger.shared.removeListener(_onGuiLogChanged);
    super.dispose();
  }

  void _onGuiLogChanged() {
    if (mounted && _logSourceTab == 0) {
      setState(() {});
    }
  }

  Future<void> _refreshApoLog() async {
    if (_loadingApoLog) return;
    setState(() => _loadingApoLog = true);
    final lines = await FileLogger.shared.readApoLogTail(maxLines: 300);
    if (!mounted) return;
    setState(() {
      _apoLogLines = lines;
      _loadingApoLog = false;
    });
  }

  String get _legacyStartupVbsPath {
    final appdata = Platform.environment['APPDATA'] ?? '';
    return '$appdata\\Microsoft\\Windows\\Start Menu\\Programs\\Startup\\ViPER4Windows.vbs';
  }

  Future<void> _checkStartAtBoot() async {
    final regOn = ApoRegistrationService.isAutostartEnabledSync();
    final legacyOn = await File(_legacyStartupVbsPath).exists();
    if (!mounted) return;
    setState(() {
      _startAtBoot = regOn || legacyOn;
    });
  }

  Future<void> _setStartAtBoot(bool enabled) async {
    final exe = Platform.resolvedExecutable;
    // Use native HKCU\...\Run registry entry and remove any legacy Startup script cleanly.
    final ok = ApoRegistrationService.setAutostartEnabledSync(enabled, exe);
    if (ok || !enabled) {
      try {
        final legacyFile = File(_legacyStartupVbsPath);
        if (legacyFile.existsSync()) {
          legacyFile.deleteSync();
        }
      } catch (_) {}
    }
    final actual = ApoRegistrationService.isAutostartEnabledSync();
    if (mounted) {
      setState(() => _startAtBoot = actual);
      if (!ok) {
        displayInfoBar(
          context,
          builder: (_, close) => InfoBar(
            title: const Text('Could not update Windows autostart registry entry'),
            severity: InfoBarSeverity.warning,
            action: IconButton(
              icon: const Icon(FluentIcons.clear),
              onPressed: close,
            ),
          ),
        );
      }
    }
  }

  Future<void> _refreshEndpoints() async {
    setState(() {
      _loading = true;
      _endpointsError = null;
    });
    try {
      final endpoints = await _registration.listRenderEndpoints();
      if (!mounted) return;
      _endpoints = endpoints;
    } catch (e) {
      _log.error('Endpoint refresh failed: $e');
      _endpoints = [];
      _endpointsError = 'Failed to enumerate Windows audio endpoints: $e';
    }
    if (!mounted) return;
    setState(() => _loading = false);
  }

  Future<void> _runRegistrationAction(
    Future<bool> Function() action,
    String successMessage,
    String failureMessage,
  ) async {
    setState(() => _loading = true);
    try {
      final ok = await action();
      final restartOk = _registration.lastAudioRestartSucceeded;
      await _refreshEndpoints();
      if (mounted) {
        final String barTitle;
        final InfoBarSeverity severity;
        if (!ok) {
          barTitle = failureMessage;
          severity = InfoBarSeverity.error;
        } else if (!restartOk) {
          barTitle =
              'Registration saved, but Windows Audio service could not restart automatically. Reboot or restart Windows Audio to apply.';
          severity = InfoBarSeverity.warning;
        } else {
          barTitle = successMessage;
          severity = InfoBarSeverity.success;
        }
        displayInfoBar(
          context,
          builder: (ctx, close) {
            return InfoBar(
              title: Text(barTitle),
              severity: severity,
              action: IconButton(
                icon: const Icon(FluentIcons.clear),
                onPressed: close,
              ),
            );
          },
        );
      }
    } catch (e) {
      _log.error('Registration action failed: $e');
      if (mounted) {
        displayInfoBar(
          context,
          builder: (ctx, close) {
            return InfoBar(
              title: Text(S.of(context)!.errorGeneric(e.toString())),
              severity: InfoBarSeverity.error,
              action: IconButton(
                icon: const Icon(FluentIcons.clear),
                onPressed: close,
              ),
            );
          },
        );
      }
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _registerAll() {
    final l = S.of(context)!;
    return _runRegistrationAction(
      _registration.registerOnAllEndpoints,
      l.registerAllSuccess,
      l.registrationFailed,
    );
  }

  Future<void> _registerSingle(String endpointId) {
    final l = S.of(context)!;
    return _runRegistrationAction(
      () => _registration.registerOnEndpoint(endpointId),
      l.registerSingleSuccess,
      l.registrationFailed,
    );
  }

  Future<void> _unregisterSingle(String endpointId) {
    final l = S.of(context)!;
    return _runRegistrationAction(
      () => _registration.unregisterEndpoint(endpointId),
      l.unregisterSuccess,
      l.unregistrationFailed,
    );
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.watch<ViperState>();
    final l = S.of(context)!;

    return ScaffoldPage.scrollable(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        StudioPageHeader(
          title: l.pageDriverStatus,
          subtitle:
              'WASAPI MFX APO registration, active audio pipeline, and live driver logs',
        ),
        const AudioPipelineCard(),
        const SizedBox(height: 12),
        _buildStatusCard(state, l),
        const SizedBox(height: 12),
        _buildEndpointsCard(l),
        const SizedBox(height: 12),
        _buildInfoCard(l, state),
        const SizedBox(height: 12),
        _buildStartAtBootCard(l),
        const SizedBox(height: 12),
        _buildLogsCard(context),
      ],
    );
  }

  Widget _buildStatusCard(ViperState state, S l) {
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l.apoStatus,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: AppColors.enabledText,
            ),
          ),
          const SizedBox(height: 12),
          _statusRow(
            l.driver,
            state.apoConnected ? l.installed : l.notFound,
            dotColor: state.apoConnected
                ? AppColors.meterGreen
                : AppColors.meterRed,
          ),
          const Divider(),
          _statusRow(
            l.streaming,
            state.apoProcessing ? l.active : l.inactive,
            dotColor: state.apoProcessing
                ? AppColors.meterGreen
                : AppColors.meterAmber,
          ),
          const Divider(),
          _statusRow(
            l.samplingRate,
            state.apoSampleRate > 0 ? '${state.apoSampleRate} Hz' : l.unknown,
          ),
          const Divider(),
          _statusRow(
            l.masterEnable,
            state.masterEnabled ? l.on : l.off,
            dotColor: state.masterEnabled
                ? AppColors.meterGreen
                : AppColors.disabledText,
          ),
          const Divider(),
          _statusRow(
            l.fxMode,
            state.activeDeviceType == 0 ? l.headphone : l.speaker,
          ),
        ],
      ),
    );
  }

  Widget _buildEndpointsCard(S l) {
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  l.audioEndpoints,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: AppColors.enabledText,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 16,
                height: 16,
                child: _loading ? const ProgressRing(strokeWidth: 2) : null,
              ),
              const SizedBox(width: 8),
              IconButton(
                icon: const Icon(FluentIcons.refresh, size: 14),
                onPressed: _loading ? null : _refreshEndpoints,
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _loading ? null : _registerAll,
                child: Text(l.registerAll),
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (_loading && _endpoints.isEmpty)
            Text(
              'Scanning active Windows audio endpoints...',
              style: TextStyle(
                fontSize: 12,
                color: AppColors.subtitleText,
              ),
            )
          else if (_endpointsError != null && !_loading)
            Row(
              children: [
                Icon(FluentIcons.error_badge, size: 14, color: AppColors.danger),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _endpointsError!,
                    style: TextStyle(fontSize: 12, color: AppColors.danger),
                  ),
                ),
                const SizedBox(width: 8),
                Button(
                  onPressed: _refreshEndpoints,
                  child: const Text('Retry'),
                ),
              ],
            )
          else if (_endpoints.isEmpty && !_loading)
            Text(
              '${l.noEndpointsFound} Connect an output device (wired or Bluetooth Stereo) and click Refresh.',
              style: TextStyle(
                fontSize: 12,
                color: AppColors.subtitleText,
              ),
            ),
          ..._endpoints.map((ep) => _buildEndpointRow(ep, l)),
        ],
      ),
    );
  }

  Widget _buildEndpointRow(ApoEndpointInfo ep, S l) {
    final Color dotColor = ep.needsRepair
        ? AppColors.meterAmber
        : (ep.registered ? AppColors.meterGreen : AppColors.meterRed);

    final String statusText;
    final Color statusColor;
    if (ep.needsRepair) {
      statusText =
          'Needs repair: ${ep.repairReason ?? 'Incomplete APO registration'}';
      statusColor = AppColors.warning;
    } else if (ep.registered) {
      statusText = ep.isHandsFree
          ? '${l.viperRegistered} (Hands-Free voice profile: register Stereo for music)'
          : l.viperRegistered;
      statusColor = ep.isHandsFree ? AppColors.warning : AppColors.success;
    } else if (ep.isHandsFree) {
      statusText =
          '${l.notRegistered} (Hands-Free call profile: use Stereo endpoint for music)';
      statusColor = AppColors.subtitleText;
    } else if (ep.enhancementsDisabled) {
      statusText =
          '${l.notRegistered} (Windows Audio Enhancements OFF; Register enables it)';
      statusColor = AppColors.subtitleText;
    } else {
      statusText = l.notRegistered;
      statusColor = AppColors.subtitleText;
    }

    Widget buildActions() {
      if (ep.needsRepair) {
        return Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            FilledButton(
              onPressed: _loading ? null : () => _registerSingle(ep.id),
              child: const Text('Repair'),
            ),
            Button(
              onPressed: _loading ? null : () => _unregisterSingle(ep.id),
              child: Text(l.unregister),
            ),
          ],
        );
      }
      return Button(
        onPressed: _loading
            ? null
            : () => ep.registered
                  ? _unregisterSingle(ep.id)
                  : _registerSingle(ep.id),
        child: Text(ep.registered ? l.unregister : l.register),
      );
    }

    final statusWidget = Text(
      statusText,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 11,
        color: statusColor,
      ),
    );

    final infoColumn = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 3,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              ep.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: AppColors.enabledText,
              ),
            ),
            if (ep.isBluetooth)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 6,
                  vertical: 1.5,
                ),
                decoration: BoxDecoration(
                  color: (ep.isHandsFree
                          ? AppColors.warning
                          : AppColors.accentText)
                      .withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(2.5),
                  border: Border.all(
                    color: (ep.isHandsFree
                            ? AppColors.warning
                            : AppColors.accentText)
                        .withValues(alpha: 0.45),
                  ),
                ),
                child: Text(
                  ep.isHandsFree ? 'BT HANDS-FREE' : 'BLUETOOTH',
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w700,
                    color: ep.isHandsFree
                        ? AppColors.warning
                        : AppColors.accentText,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 1.5),
        if (ep.needsRepair)
          Tooltip(message: statusText, child: statusWidget)
        else
          statusWidget,
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 560;
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 5),
          child: compact
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: dotColor,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(child: infoColumn),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Padding(
                      padding: const EdgeInsets.only(left: 18),
                      child: buildActions(),
                    ),
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Container(
                      width: 8,
                      height: 8,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: dotColor,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(child: infoColumn),
                    const SizedBox(width: 8),
                    buildActions(),
                  ],
                ),
        );
      },
    );
  }

  Widget _buildInfoCard(S l, ViperState state) {
    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l.driverInformation,
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: AppColors.enabledText,
            ),
          ),
          const SizedBox(height: 12),
          _infoRow(
            l.version,
            state.apoVersion.isEmpty ? '-' : state.apoVersion,
          ),
          const Divider(),
          _infoRow(l.architecture, state.apoArch.isEmpty ? '-' : state.apoArch),
          const Divider(),
          _infoRow(l.apoType, l.mfxComponent),
          const Divider(),
          _infoRow(l.ipc, l.sharedMemory),
        ],
      ),
    );
  }

  Widget _buildStartAtBootCard(S l) {
    return GlassCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        children: [
          Text(
            l.startAtBoot,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: AppColors.enabledText,
            ),
          ),
          const Spacer(),
          ToggleSwitch(
            checked: _startAtBoot,
            onChanged: (v) => _setStartAtBoot(v),
          ),
        ],
      ),
    );
  }

  bool _matchesLevel(String line) {
    if (_logLevelFilter == 'ALL') return true;
    final upper = line.toUpperCase();
    if (_logLevelFilter == 'ERROR') {
      return upper.contains('[ERROR]') ||
          upper.contains('[FATAL]') ||
          upper.contains('FAILED') ||
          upper.contains('EXCEPTION');
    }
    if (_logLevelFilter == 'WARN') {
      return upper.contains('[WARN]') ||
          upper.contains('[WARNING]') ||
          upper.contains('[ERROR]');
    }
    if (_logLevelFilter == 'INFO') {
      return upper.contains('[INFO]');
    }
    return true;
  }

  Color _lineColor(String line) {
    final upper = line.toUpperCase();
    if (upper.contains('[ERROR]') ||
        upper.contains('[FATAL]') ||
        upper.contains('FAILED')) {
      return AppColors.danger;
    }
    if (upper.contains('[WARN]') || upper.contains('[WARNING]')) {
      return AppColors.warning;
    }
    if (upper.contains('[DEBUG]')) {
      return AppColors.disabledText;
    }
    return AppColors.enabledText.withValues(alpha: 0.9);
  }

  Widget _buildLogsCard(BuildContext context) {
    final rawLines = _logSourceTab == 0
        ? FileLogger.shared.recentEntries
            .map((e) => e.formattedLine)
            .toList()
        : _apoLogLines;
    final filtered = rawLines.where(_matchesLevel).toList();
    final errCount = rawLines.where((l) {
      final u = l.toUpperCase();
      return u.contains('[ERROR]') || u.contains('[FATAL]');
    }).length;
    final warnCount = rawLines.where((l) {
      final u = l.toUpperCase();
      return u.contains('[WARN]') || u.contains('[WARNING]');
    }).length;

    return GlassCard(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        'Diagnostics & Live Logs',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: AppColors.enabledText,
                        ),
                      ),
                    ),
                    if (errCount > 0) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.danger.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(2.5),
                          border: Border.all(
                            color: AppColors.danger.withValues(alpha: 0.45),
                          ),
                        ),
                        child: Text(
                          '$errCount ERR',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppColors.danger,
                          ),
                        ),
                      ),
                    ],
                    if (warnCount > 0) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding:
                            const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.warning.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(2.5),
                          border: Border.all(
                            color: AppColors.warning.withValues(alpha: 0.4),
                          ),
                        ),
                        child: Text(
                          '$warnCount WARN',
                          maxLines: 1,
                          softWrap: false,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: AppColors.warning,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Tooltip(
                message: 'Copy filtered logs to clipboard',
                child: IconButton(
                  icon: const Icon(FluentIcons.copy, size: 13),
                  onPressed: filtered.isEmpty
                      ? null
                      : () {
                          Clipboard.setData(
                            ClipboardData(text: filtered.join('\n')),
                          );
                          displayInfoBar(
                            context,
                            builder: (ctx, close) => InfoBar(
                              title: Text(
                                'Copied ${filtered.length} log lines',
                              ),
                              severity: InfoBarSeverity.success,
                              action: IconButton(
                                icon: const Icon(FluentIcons.clear),
                                onPressed: close,
                              ),
                            ),
                          );
                        },
                ),
              ),
              Tooltip(
                message: 'Open log folder in Explorer',
                child: IconButton(
                  icon: const Icon(FluentIcons.fabric_open_folder_horizontal,
                      size: 13),
                  onPressed: () {
                    final dir = _logSourceTab == 0
                        ? FileLogger.shared.logDirectory
                        : r'C:\ProgramData\ViPER4Windows';
                    final opened = FolderLauncher.openDirectory(
                      dir,
                      createIfMissing: _logSourceTab == 0,
                    );
                    if (!opened && mounted) {
                      displayInfoBar(
                        context,
                        builder: (ctx, close) => InfoBar(
                          title: Text('Log folder unavailable: $dir'),
                          severity: InfoBarSeverity.warning,
                          action: IconButton(
                            icon: const Icon(FluentIcons.clear),
                            onPressed: close,
                          ),
                        ),
                      );
                    }
                  },
                ),
              ),
              if (_logSourceTab == 0)
                Tooltip(
                  message: 'Clear in-memory log view',
                  child: IconButton(
                    icon: const Icon(FluentIcons.delete, size: 13),
                    onPressed: () => FileLogger.shared.clearMemory(),
                  ),
                )
              else
                Tooltip(
                  message: 'Reload APO driver log',
                  child: IconButton(
                    icon: const Icon(FluentIcons.refresh, size: 13),
                    onPressed: _loadingApoLog ? null : _refreshApoLog,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  _logTabPill('GUI Log (viper.log)', 0),
                  _logTabPill('APO Driver (viper_apo.log)', 1),
                ],
              ),
              Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  for (final lvl in const ['ALL', 'ERROR', 'WARN', 'INFO'])
                    _levelChip(lvl),
                ],
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            height: 220,
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(2.5),
              border: Border.all(color: AppColors.hairline),
            ),
            child: _logSourceTab == 1 && _loadingApoLog
                ? const Center(child: ProgressRing(strokeWidth: 2))
                : filtered.isEmpty
                    ? Center(
                        child: Text(
                          rawLines.isEmpty
                              ? (_logSourceTab == 0
                                    ? 'No GUI log entries captured yet.'
                                    : 'APO driver log is empty or not written yet.')
                              : 'No $_logLevelFilter entries across ${rawLines.length} log lines.',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppColors.subtitleText,
                          ),
                        ),
                      )
                    : ListView.builder(
                        reverse: true,
                        itemCount: filtered.length,
                        itemBuilder: (context, idx) {
                          final line = filtered[filtered.length - 1 - idx];
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 1.5),
                            child: SelectableText(
                              line,
                              style: TextStyle(
                                fontFamily: 'Consolas',
                                fontSize: 11,
                                height: 1.3,
                                color: _lineColor(line),
                              ),
                            ),
                          );
                        },
                      ),
          ),
        ],
      ),
    );
  }

  Widget _logTabPill(String label, int tab) {
    final active = _logSourceTab == tab;
    return StudioPressable(
      onPressed: () {
        setState(() => _logSourceTab = tab);
        if (tab == 1) _refreshApoLog();
      },
      semanticLabel: label,
      semanticSelected: active,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _, _) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: active
              ? AppColors.accent.withValues(alpha: 0.16)
              : (hovered
                    ? AppColors.surfaceElevated
                    : AppColors.recessedSurface),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: active
                ? AppColors.accent.withValues(alpha: 0.55)
                : (hovered ? AppColors.hairlineHover : AppColors.hairline),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: active ? AppColors.enabledText : AppColors.subtitleText,
          ),
        ),
      ),
    );
  }

  Widget _levelChip(String level) {
    final active = _logLevelFilter == level;
    return StudioPressable(
      onPressed: () => setState(() => _logLevelFilter = level),
      semanticLabel: 'Filter logs $level',
      semanticSelected: active,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _, _) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: active
              ? AppColors.buttonActive
              : (hovered ? AppColors.surfaceElevated : Colors.transparent),
          borderRadius: BorderRadius.circular(2.5),
          border: Border.all(
            color: active || hovered
                ? AppColors.hairlineHover
                : AppColors.hairline,
          ),
        ),
        child: Text(
          level,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: active ? AppColors.enabledText : AppColors.subtitleText,
          ),
        ),
      ),
    );
  }

  Widget _statusRow(String label, String value, {Color? dotColor}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: AppColors.subtitleText,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (dotColor != null) ...[
                  Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: dotColor,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                Flexible(
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: AppColors.enabledText,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                color: AppColors.subtitleText,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w500,
                color: AppColors.enabledText,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
