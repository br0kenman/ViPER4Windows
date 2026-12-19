import 'dart:convert';
import 'dart:io';

import 'package:viper4windows/services/file_logger.dart';

final _log = AppLogger('Settings');

class SettingsService {
  late final String _settingsPath;
  final bool _inMemory;
  Map<String, dynamic>? _memoryStore;
  Future<void>? _writeQueue;

  SettingsService({String? customPath, bool inMemory = false})
    : _inMemory = inMemory {
    if (_inMemory) {
      _settingsPath = '';
      return;
    }
    if (customPath != null && customPath.isNotEmpty) {
      final file = File(customPath);
      if (!file.parent.existsSync()) {
        file.parent.createSync(recursive: true);
      }
      _settingsPath = customPath;
      return;
    }
    final appData = Platform.environment['APPDATA'] ?? '';
    final dir = Directory('$appData\\ViPER4Windows');
    if (!dir.existsSync()) {
      dir.createSync(recursive: true);
    }
    _settingsPath = '${dir.path}\\settings.json';
  }

  SettingsService.inMemory([Map<String, dynamic>? initial])
    : _inMemory = true,
      _settingsPath = '',
      _memoryStore = initial != null
          ? jsonDecode(jsonEncode(initial)) as Map<String, dynamic>
          : null;

  bool get isInMemory => _inMemory;

  /// Optional hook overridden by `ThemeAwareSettingsService` to replace
  /// cached auxiliary keys with migrated canonical values and purge legacy keys.
  void syncCanonicalAuxKeys(Map<String, dynamic> canonical) {}

  Future<void> save(Map<String, dynamic> data) async {
    if (_inMemory) {
      _memoryStore = jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
      return;
    }
    try {
      final json = const JsonEncoder.withIndent('  ').convert(data);
      await File(_settingsPath).writeAsString(json);
    } catch (e) {
      _log.error('Save failed: $e');
    }
  }

  void saveSync(Map<String, dynamic> data) {
    if (_inMemory) {
      _memoryStore = jsonDecode(jsonEncode(data)) as Map<String, dynamic>;
      return;
    }
    try {
      final json = const JsonEncoder.withIndent('  ').convert(data);
      File(_settingsPath).writeAsStringSync(json);
    } catch (e) {
      _log.error('SaveSync failed: $e');
    }
  }

  Future<Map<String, dynamic>?> load() async {
    if (_inMemory) {
      if (_memoryStore == null) return null;
      return jsonDecode(jsonEncode(_memoryStore)) as Map<String, dynamic>;
    }
    try {
      final file = File(_settingsPath);
      if (!await file.exists()) return null;
      final json = await file.readAsString();
      return jsonDecode(json) as Map<String, dynamic>;
    } catch (e) {
      _log.error('Load failed: $e');
      return null;
    }
  }

  /// Atomically merges [updates] into existing settings (serialized via an
  /// async queue on disk so concurrent writers like ThemeController and
  /// VisualizerPrefs never clobber each other).
  Future<void> patch(Map<String, dynamic> updates) async {
    if (_inMemory) {
      patchSync(updates);
      return;
    }
    final prev = _writeQueue;
    late final Future<void> op;
    op = (prev ?? Future<void>.value()).then((_) async {
      final merged = await load() ?? <String, dynamic>{};
      merged.addAll(updates);
      await save(merged);
    });
    _writeQueue = op.catchError((_) {}).whenComplete(() {
      if (identical(_writeQueue, op)) {
        _writeQueue = null;
      }
    });
    return op;
  }

  /// Synchronously merges [updates] into existing settings without wiping
  /// unrelated top-level keys (such as `masterEnabled` or `themeId`).
  void patchSync(Map<String, dynamic> updates) {
    if (_inMemory) {
      final merged = _memoryStore != null
          ? jsonDecode(jsonEncode(_memoryStore)) as Map<String, dynamic>
          : <String, dynamic>{};
      merged.addAll(updates);
      saveSync(merged);
      return;
    }
    try {
      final file = File(_settingsPath);
      final merged = file.existsSync()
          ? (jsonDecode(file.readAsStringSync()) as Map<String, dynamic>)
          : <String, dynamic>{};
      merged.addAll(updates);
      saveSync(merged);
    } catch (e) {
      _log.error('PatchSync failed: $e');
    }
  }
}
