import 'dart:async';

import 'package:flutter/services.dart';
import 'package:viper4windows/services/file_logger.dart';

final _log = AppLogger('StudioAuto');

/// Active WASAPI audio session reported by native `IAudioSessionManager2`.
class ActiveAudioSession {
  final String exe;
  final int pid;
  final bool active;

  const ActiveAudioSession({
    required this.exe,
    required this.pid,
    required this.active,
  });
}

/// Studio Global Hotkey descriptor (Win32 VK + modifier bitmask).
class StudioHotkeyDef {
  final int id;
  final String action;
  final String shortcutLabel;
  final int modifiers; // Win32: ALT=0x1, CTRL=0x2, SHIFT=0x4
  final int vk;

  const StudioHotkeyDef({
    required this.id,
    required this.action,
    required this.shortcutLabel,
    required this.modifiers,
    required this.vk,
  });
}

/// Features #8 & #9: System-Wide Global Hotkeys (`v4w/hotkeys`) +
/// WASAPI Per-App Audio Session Auto-Profile Watcher (`v4w/audio_sessions`).
class StudioAutomationService {
  StudioAutomationService._();
  static final StudioAutomationService instance = StudioAutomationService._();

  static const _hotkeyChannel = MethodChannel('v4w/hotkeys');
  static const _sessionChannel = MethodChannel('v4w/audio_sessions');

  // Win32 modifiers: MOD_ALT = 0x0001, MOD_CONTROL = 0x0002
  static const int _ctrlAlt = 0x0001 | 0x0002;

  static const List<StudioHotkeyDef> defaultHotkeys = [
    StudioHotkeyDef(
      id: 1,
      action: 'Toggle Master DSP Bypass',
      shortcutLabel: 'Ctrl + Alt + V',
      modifiers: _ctrlAlt,
      vk: 0x56, // 'V'
    ),
    StudioHotkeyDef(
      id: 2,
      action: 'Switch A / B Compare Slot',
      shortcutLabel: 'Ctrl + Alt + B',
      modifiers: _ctrlAlt,
      vk: 0x42, // 'B'
    ),
    StudioHotkeyDef(
      id: 3,
      action: 'Toggle Mono Check',
      shortcutLabel: 'Ctrl + Alt + M',
      modifiers: _ctrlAlt,
      vk: 0x4D, // 'M'
    ),
    StudioHotkeyDef(
      id: 4,
      action: 'Toggle Side Solo',
      shortcutLabel: 'Ctrl + Alt + S',
      modifiers: _ctrlAlt,
      vk: 0x53, // 'S'
    ),
    StudioHotkeyDef(
      id: 5,
      action: 'Toggle Control Room DIM (-12 dB)',
      shortcutLabel: 'Ctrl + Alt + D',
      modifiers: _ctrlAlt,
      vk: 0x44, // 'D'
    ),
    StudioHotkeyDef(
      id: 6,
      action: 'Load Quick Preset #1',
      shortcutLabel: 'Ctrl + Alt + 1',
      modifiers: _ctrlAlt,
      vk: 0x31, // '1'
    ),
    StudioHotkeyDef(
      id: 7,
      action: 'Load Quick Preset #2',
      shortcutLabel: 'Ctrl + Alt + 2',
      modifiers: _ctrlAlt,
      vk: 0x32, // '2'
    ),
    StudioHotkeyDef(
      id: 8,
      action: 'Load Quick Preset #3',
      shortcutLabel: 'Ctrl + Alt + 3',
      modifiers: _ctrlAlt,
      vk: 0x33, // '3'
    ),
    StudioHotkeyDef(
      id: 9,
      action: 'Load Quick Preset #4',
      shortcutLabel: 'Ctrl + Alt + 4',
      modifiers: _ctrlAlt,
      vk: 0x34, // '4'
    ),
  ];

  void Function(int hotkeyId)? onHotkeyTriggered;
  bool _initialized = false;
  bool _hotkeysActive = false;

  void init(void Function(int hotkeyId) onTriggered) {
    onHotkeyTriggered = onTriggered;
    if (_initialized) return;
    _initialized = true;
    _hotkeyChannel.setMethodCallHandler((call) async {
      if (call.method == 'onHotkey' && call.arguments is int) {
        onHotkeyTriggered?.call(call.arguments as int);
      }
    });
  }

  bool get hotkeysActive => _hotkeysActive;

  bool _updatingHotkeys = false;

  Future<int> setHotkeysEnabled(bool enabled) async {
    if (_updatingHotkeys) return _hotkeysActive ? defaultHotkeys.length : 0;
    if (enabled == _hotkeysActive && _initialized) {
      return _hotkeysActive ? defaultHotkeys.length : 0;
    }
    _updatingHotkeys = true;
    try {
      await _hotkeyChannel.invokeMethod('unregisterAll');
      _hotkeysActive = false;
      if (!enabled) return 0;
      int registered = 0;
      for (final hk in defaultHotkeys) {
        final ok = await _hotkeyChannel.invokeMethod<bool>('register', {
          'id': hk.id,
          'modifiers': hk.modifiers,
          'vk': hk.vk,
        });
        if (ok == true) registered++;
      }
      _hotkeysActive = registered > 0;
      _log.info('Registered $registered/${defaultHotkeys.length} global studio hotkeys');
      return registered;
    } catch (e) {
      // Safe fallback in headless unit tests where runner channel isn't mounted
      _log.debug('Global hotkeys skipped: $e');
      return 0;
    } finally {
      _updatingHotkeys = false;
    }
  }

  /// Queries real Windows WASAPI `IAudioSessionManager2` for all audio apps.
  Future<List<ActiveAudioSession>> listAudioSessions() async {
    try {
      final raw = await _sessionChannel.invokeMethod<List<dynamic>>('listSessions');
      if (raw == null) return const [];
      final out = <ActiveAudioSession>[];
      for (final item in raw) {
        if (item is Map) {
          out.add(
            ActiveAudioSession(
              exe: (item['exe'] ?? '').toString(),
              pid: (item['pid'] is num) ? (item['pid'] as num).toInt() : 0,
              active: item['active'] == true,
            ),
          );
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }
}
