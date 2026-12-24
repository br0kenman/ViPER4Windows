import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:viper4windows/services/win32_security.dart';

class DeviceInfo {
  final String id;
  final String name;
  final bool isHeadphone;

  DeviceInfo({required this.id, required this.name, required this.isHeadphone});

  static const defaultSpeaker = 'speaker';
  static const defaultWired = 'wired';
}

class DeviceSettingsManager {
  /// Optional test-only override so unit tests stay isolated from `%APPDATA%`.
  @visibleForTesting
  static String? testDirectoryOverride;

  /// Public check used by runtime services to know whether a custom directory
  /// override is active without referencing the `@visibleForTesting` setter.
  static bool get hasDirectoryOverride =>
      testDirectoryOverride != null && testDirectoryOverride!.isNotEmpty;

  static final RegExp _canonicalBracedGuidRe = RegExp(
    r'^\{[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\}$',
  );
  static final RegExp _reservedDosStemRe = RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)',
    caseSensitive: false,
  );

  static String get _devicesDir {
    final override = testDirectoryOverride;
    if (override != null && override.isNotEmpty) return p.normalize(override);
    final appData = Platform.environment['APPDATA'] ?? '';
    return p.normalize(p.join(appData, 'ViPER4Windows', 'devices'));
  }

  static bool _isSafeDevicesDir() {
    final dir = _devicesDir;
    if (dir.isEmpty) return false;
    final stopRoot = hasDirectoryOverride ? dir : p.dirname(dir);
    return !hasReparsePointInPath(dir, stopAtRoot: stopRoot);
  }

  static bool ensureDir() {
    try {
      if (!_isSafeDevicesDir()) return false;
      final dir = Directory(_devicesDir);
      if (!dir.existsSync()) {
        dir.createSync(recursive: true);
      }
      return _isSafeDevicesDir();
    } catch (_) {
      return false;
    }
  }

  /// 64-bit UTF-8 dual-lane FNV-1a digest (16 lowercase hex chars) avoiding
  /// UTF-16 high-byte truncation and JS-precision issues.
  static String _hashUtf8Hex(String input) {
    final bytes = utf8.encode(input);
    int h1 = 0x811C9DC5;
    int h2 = 0x9E3779B1;
    for (final b in bytes) {
      h1 ^= b;
      h1 = (h1 * 0x01000193) & 0xFFFFFFFF;
      h2 ^= (b ^ 0xA5);
      h2 = (h2 * 0x85EBCA6B) & 0xFFFFFFFF;
    }
    return '${h1.toRadixString(16).padLeft(8, '0')}'
        '${h2.toRadixString(16).padLeft(8, '0')}';
  }

  static String sanitizeDeviceId(String deviceId) {
    // Built-in canonical IDs and canonical braced Windows MMDevice GUIDs map
    // deterministically without collision with crafted variants like "{speaker}".
    if (deviceId == DeviceInfo.defaultSpeaker ||
        deviceId == DeviceInfo.defaultWired) {
      return deviceId;
    }
    if (_canonicalBracedGuidRe.hasMatch(deviceId)) {
      return deviceId.substring(1, deviceId.length - 1).toLowerCase();
    }

    final hash = _hashUtf8Hex(deviceId);
    final stripped = deviceId.replaceAll(RegExp(r'[{}]'), '').trim();
    var cleaned = stripped.replaceAll(RegExp(r'[^A-Za-z0-9._\-]'), '_');
    cleaned = cleaned.replaceAll(RegExp(r'\.{2,}'), '_');
    cleaned = cleaned.replaceAll(RegExp(r'^[\.\s_]+|[\.\s_]+$'), '');
    if (cleaned.length > 72) {
      cleaned = cleaned.substring(0, 72).replaceAll(RegExp(r'[\.\s]+$'), '');
    }
    if (cleaned.isEmpty ||
        cleaned == '.' ||
        cleaned == '..' ||
        _reservedDosStemRe.hasMatch(cleaned) ||
        cleaned.toLowerCase() == DeviceInfo.defaultSpeaker ||
        cleaned.toLowerCase() == DeviceInfo.defaultWired) {
      return 'ep_$hash';
    }
    return '${cleaned}_$hash';
  }

  static File? _fileFor(String deviceId) {
    final baseDir = _devicesDir;
    if (baseDir.isEmpty || !_isSafeDevicesDir()) return null;
    final safe = sanitizeDeviceId(deviceId);
    final candidate = p.normalize(p.join(baseDir, '$safe.json'));
    if (!p.isWithin(baseDir, candidate)) return null;
    if (hasReparsePointInPath(candidate, stopAtRoot: baseDir)) return null;
    return File(candidate);
  }

  static void _writeAtomicJson(File target, String content) {
    final baseDir = _devicesDir;
    if (!_isSafeDevicesDir()) return;
    if (hasReparsePointInPath(target.path, stopAtRoot: baseDir)) return;
    final tmpPath = p.join(
      target.parent.path,
      '.${p.basename(target.path)}.${randomHexToken()}.v4wtmp',
    );
    if (isReparsePointPath(tmpPath)) return;
    final tmp = File(tmpPath);
    final raf = tmp.openSync(mode: FileMode.writeOnly);
    try {
      raf.writeStringSync(content);
      raf.flushSync();
    } finally {
      raf.closeSync();
    }
    try {
      if (hasReparsePointInPath(target.path, stopAtRoot: baseDir)) {
        throw const FileSystemException('Target became a reparse point');
      }
      if (!moveFileReplaceAtomic(tmp.path, target.path)) {
        throw FileSystemException('Atomic replace failed', target.path);
      }
    } catch (_) {
      try {
        if (tmp.existsSync()) tmp.deleteSync();
      } catch (_) {}
      rethrow;
    }
  }

  static Map<String, dynamic>? loadDevice(String deviceId) {
    if (deviceId.isEmpty) return null;
    try {
      final f = _fileFor(deviceId);
      if (f == null ||
          FileSystemEntity.typeSync(f.path, followLinks: false) !=
              FileSystemEntityType.file) {
        return null;
      }
      final decoded = jsonDecode(f.readAsStringSync());
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }

  static void saveDevice(
    String deviceId,
    String deviceName,
    bool isHeadphone,
    Map<String, dynamic> settings, {
    int? fxType,
    String? activePresetName,
  }) {
    if (deviceId.isEmpty) return;
    try {
      if (!ensureDir()) return;
      final f = _fileFor(deviceId);
      if (f == null) return;
      final existing = loadDevice(deviceId);
      final rawExistingFx = existing?['fxType'];
      final existingFx = rawExistingFx is num ? rawExistingFx.toInt() : null;
      final resolvedFxType = fxType ?? existingFx ?? (isHeadphone ? 0 : 1);
      final resolvedPreset = activePresetName ??
          (existing?['activePresetName'] is String
              ? existing!['activePresetName'] as String
              : '');
      final data = {
        'deviceId': deviceId,
        'deviceName': deviceName,
        'isHeadphone': isHeadphone,
        'fxType': resolvedFxType,
        'activePresetName': resolvedPreset,
        'lastConnected': DateTime.now().millisecondsSinceEpoch,
        'settings': settings,
      };
      _writeAtomicJson(f, jsonEncode(data));
    } catch (_) {
      // Transient AV lock or disk error must never crash audio/UI paths.
    }
  }

  static List<Map<String, dynamic>> listDevices() {
    try {
      if (!ensureDir()) return const [];
      final baseDir = _devicesDir;
      final dir = Directory(baseDir);
      final result = <Map<String, dynamic>>[];
      for (final entity in dir.listSync(followLinks: false)) {
        if (entity is! File) continue;
        if (!entity.path.toLowerCase().endsWith('.json')) continue;
        if (isReparsePointPath(entity.path)) continue;
        try {
          final decoded = jsonDecode(entity.readAsStringSync());
          if (decoded is Map<String, dynamic>) {
            result.add(decoded);
          }
        } catch (_) {}
      }
      int tsOf(Map<String, dynamic> m) =>
          m['lastConnected'] is num ? (m['lastConnected'] as num).toInt() : 0;
      result.sort((a, b) => tsOf(b).compareTo(tsOf(a)));
      return result;
    } catch (_) {
      return const [];
    }
  }

  static void deleteDevice(String deviceId) {
    if (deviceId.isEmpty) return;
    try {
      final f = _fileFor(deviceId);
      if (f != null &&
          FileSystemEntity.typeSync(f.path, followLinks: false) ==
              FileSystemEntityType.file) {
        f.deleteSync();
      }
    } catch (_) {}
  }

  static void renameDevice(String deviceId, String newName) {
    try {
      final data = loadDevice(deviceId);
      if (data == null) return;
      final f = _fileFor(deviceId);
      if (f == null) return;
      data['deviceName'] = newName;
      _writeAtomicJson(f, jsonEncode(data));
    } catch (_) {}
  }
}
