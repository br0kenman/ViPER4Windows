import 'package:fluent_ui/fluent_ui.dart';
import 'package:provider/provider.dart';
import 'package:viper4windows/l10n/app_localizations.dart';
import 'package:viper4windows/models/device_settings.dart';
import 'package:viper4windows/models/viper_state.dart';
import 'package:viper4windows/theme/app_colors.dart';
import 'package:viper4windows/theme/theme_controller.dart';
import 'package:viper4windows/widgets/glass_card.dart';
import 'package:viper4windows/widgets/locked_text_width.dart';
import 'package:viper4windows/widgets/rack_grid.dart';
import 'package:viper4windows/widgets/studio_pressable.dart';

class DevicesPage extends StatefulWidget {
  const DevicesPage({super.key});

  @override
  State<DevicesPage> createState() => _DevicesPageState();
}

class _DevicesPageState extends State<DevicesPage> {
  String _formatTimeAgo(int? timestamp) {
    if (timestamp == null || timestamp == 0) return '-';
    final now = DateTime.now().millisecondsSinceEpoch;
    final diff = now - timestamp;
    if (diff < 60000) return '${(diff / 1000).floor()}s ago';
    if (diff < 3600000) return '${(diff / 60000).floor()} min ago';
    if (diff < 86400000) return '${(diff / 3600000).floor()}h ago';
    return '${(diff / 86400000).floor()} days ago';
  }

  String _formatDate(int? timestamp) {
    if (timestamp == null || timestamp == 0) return '-';
    final dt = DateTime.fromMillisecondsSinceEpoch(timestamp);
    return '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')} '
        '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
  }

  void _showRenameDialog(
    ViperState state,
    String deviceId,
    String currentName,
  ) {
    final controller = TextEditingController(text: currentName);
    final l = S.of(context)!;
    void submitRename(BuildContext ctx) {
      final newName = controller.text.trim();
      if (newName.isNotEmpty) {
        state.renameDevice(deviceId, newName);
      }
      Navigator.pop(ctx);
    }

    showDialog(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => ContentDialog(
        constraints: const BoxConstraints(maxWidth: 360, maxHeight: 200),
        title: Text(l.deviceRenameTitle),
        content: TextBox(
          controller: controller,
          placeholder: l.deviceRenameHint,
          autofocus: true,
          onSubmitted: (_) => submitRename(ctx),
        ),
        actions: [
          Button(child: Text(l.cancel), onPressed: () => Navigator.pop(ctx)),
          FilledButton(
            onPressed: () => submitRename(ctx),
            child: Text(l.save),
          ),
        ],
      ),
    ).whenComplete(controller.dispose);
  }

  @override
  Widget build(BuildContext context) {
    ViperThemeScope.of(context);
    final state = context.read<ViperState>();
    final autoRemember = context.select<ViperState, bool>(
      (s) => s.autoRememberEndpointProfile,
    );
    final currentDeviceId = context.select<ViperState, String>(
      (s) => s.currentDeviceId,
    );
    final devices = context.select<ViperState, List<Map<String, dynamic>>>(
      (s) => s.deviceList,
    );
    final l = S.of(context)!;

    return ScaffoldPage.scrollable(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: [
        StudioPageHeader(
          title: l.devicesTitle,
          subtitle:
              'Per-endpoint audio profiles automatically switched when changing DACs or outputs',
        ),
        GlassCard(
          key: const ValueKey('auto_remember_endpoint_card'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Auto-Remember Profile per Audio Endpoint',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: AppColors.enabledText,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Automatically saves and restores your Headphone/Speaker mode, active preset, and DSP settings when switching between USB DAC, Bluetooth, or HDMI outputs.',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppColors.subtitleText,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              LockedTextWidth(
                sizerSamples: const ['ON', 'OFF'],
                alignment: Alignment.centerRight,
                style: const TextStyle(
                  fontFamily: 'Consolas',
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                ),
                child: Text(
                  autoRemember ? 'ON' : 'OFF',
                  style: TextStyle(
                    fontFamily: 'Consolas',
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: autoRemember
                        ? AppColors.accentText
                        : AppColors.subtitleText,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              ToggleSwitch(
                key: const ValueKey('auto_remember_endpoint_toggle'),
                checked: autoRemember,
                onChanged: state.setAutoRememberEndpointProfile,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        if (devices.isEmpty)
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.cardBackground,
              borderRadius: BorderRadius.circular(2.5),
              border: Border.all(color: AppColors.hairline),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  l.deviceNoDevices,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: AppColors.enabledText,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Profiles are saved automatically whenever Windows switches to a connected DAC, headset, or speaker endpoint.',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: AppColors.subtitleText,
                  ),
                ),
              ],
            ),
          )
        else
          for (final device in devices)
            _buildDeviceRow(state, device, l, currentDeviceId),
      ],
    );
  }

  Widget _buildDeviceRow(
    ViperState state,
    Map<String, dynamic> device,
    S l,
    String currentDeviceId,
  ) {
    final deviceId = device['deviceId'] as String? ?? '';
    final deviceName = device['deviceName'] as String? ?? deviceId;
    final rawFx = device['fxType'];
    final savedFx = rawFx is num ? rawFx.toInt() : null;
    final isHeadphone = savedFx != null
        ? (savedFx == 0)
        : (device['isHeadphone'] as bool? ?? true);
    final savedPreset = (device['activePresetName'] as String?) ?? '';
    final rawLast = device['lastConnected'];
    final lastConnected = rawLast is num ? rawLast.toInt() : null;
    final isActive = deviceId == currentDeviceId;
    final isBuiltIn =
        deviceId == DeviceInfo.defaultSpeaker ||
        deviceId == DeviceInfo.defaultWired;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: FluentTheme(
        data: FluentTheme.of(context).copyWith(
          cardColor: AppColors.cardBackground,
        ),
        child: Expander(
          initiallyExpanded: false,
          headerShape: (_) => RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(2.5),
            side: BorderSide(color: AppColors.hairline),
          ),
          contentShape: (_) => RoundedRectangleBorder(
            borderRadius: const BorderRadius.vertical(
              bottom: Radius.circular(2.5),
            ),
            side: BorderSide(color: AppColors.hairline),
          ),
          header: Row(
            children: [
              if (isActive)
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: AppColors.meterGreen,
                  ),
                )
              else
                const SizedBox(width: 8),
              const SizedBox(width: 10),
              Icon(
                isHeadphone ? FluentIcons.headset : FluentIcons.volume2,
                size: 16,
                color: AppColors.subtitleText,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      deviceName,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: AppColors.enabledText,
                      ),
                    ),
                    if (!isActive)
                      Text(
                        _formatTimeAgo(lastConnected),
                        style: TextStyle(
                          fontSize: 11,
                          color: AppColors.subtitleText,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          content: Padding(
            padding: const EdgeInsets.only(left: 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _infoRow(
                  l.deviceLabelType,
                  isHeadphone ? l.headphone : l.speaker,
                ),
                if (savedPreset.isNotEmpty)
                  _infoRow('Preset', savedPreset),
                _infoRow(l.deviceLabelId, deviceId),
                _infoRow(
                  l.deviceLabelLastUsed,
                  isActive ? '-' : _formatDate(lastConnected),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 14,
                  runSpacing: 6,
                  children: [
                    _actionButton(
                      icon: FluentIcons.download,
                      label: l.load,
                      onPressed: () {
                        state.loadDevicePreset(deviceId);
                        displayInfoBar(
                          context,
                          builder: (ctx, close) => InfoBar(
                            title: Text('${l.load}: $deviceName'),
                            severity: InfoBarSeverity.success,
                            action: IconButton(
                              icon: const Icon(FluentIcons.clear),
                              onPressed: close,
                            ),
                          ),
                        );
                      },
                    ),
                    _actionButton(
                      icon: FluentIcons.sync,
                      label: l.update,
                      onPressed: () {
                        state.saveDevicePreset(deviceId);
                        displayInfoBar(
                          context,
                          builder: (ctx, close) => InfoBar(
                            title: Text('${l.update}: $deviceName'),
                            severity: InfoBarSeverity.success,
                            action: IconButton(
                              icon: const Icon(FluentIcons.clear),
                              onPressed: close,
                            ),
                          ),
                        );
                      },
                    ),
                    _actionButton(
                      icon: FluentIcons.edit,
                      label: l.deviceRenameTitle,
                      onPressed: () =>
                          _showRenameDialog(state, deviceId, deviceName),
                    ),
                    _actionButton(
                      icon: FluentIcons.delete,
                      label: l.delete,
                      onPressed: (isActive || isBuiltIn)
                          ? null
                          : () {
                              state.deleteDevice(deviceId);
                            },
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _actionButton({
    required IconData icon,
    required String label,
    VoidCallback? onPressed,
  }) {
    final enabled = onPressed != null;
    return StudioPressable(
      onPressed: onPressed,
      semanticLabel: label,
      focusBorderRadius: BorderRadius.circular(2.5),
      builder: (_, hovered, _, _) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        decoration: BoxDecoration(
          color: enabled && hovered
              ? AppColors.surfaceElevated
              : Colors.transparent,
          borderRadius: BorderRadius.circular(2.5),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 13,
              color: icon == FluentIcons.delete
                  ? (enabled ? AppColors.danger : AppColors.disabledText)
                  : (enabled ? AppColors.accentText : AppColors.disabledText),
            ),
            const SizedBox(width: 5),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                color: enabled ? AppColors.enabledText : AppColors.disabledText,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 80,
            child: Text(
              label,
              style: TextStyle(fontSize: 11, color: AppColors.subtitleText),
            ),
          ),
          Flexible(
            child: Text(
              value,
              style: TextStyle(fontSize: 11, color: AppColors.enabledText),
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}
