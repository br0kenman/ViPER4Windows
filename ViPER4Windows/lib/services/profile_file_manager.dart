import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:path/path.dart' as p;
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/win32_security.dart';

enum ProfileFileType { ddc, kernel, preset, eqPreset, dsPreset, liveprog }

final _log = AppLogger('FileManager');

class ProfileFileManager {
  late final String _baseDir;
  late final String _ddcDir;
  late final String _kernelDir;
  late final String _presetDir;
  late final String _eqPresetDir;
  late final String _dsPresetDir;
  late final String _liveprogDir;
  final bool _inMemory;

  ProfileFileManager({String? customBaseDir}) : _inMemory = false {
    final appData = Platform.environment['APPDATA'] ?? '';
    final baseDir = customBaseDir ?? '$appData\\ViPER4Windows';
    _baseDir = baseDir;
    _ddcDir = '$baseDir\\DDC';
    _kernelDir = '$baseDir\\Kernel';
    _presetDir = '$baseDir\\Preset';
    _eqPresetDir = '$baseDir\\EQPreset';
    _dsPresetDir = '$baseDir\\DynSysPreset';
    _liveprogDir = '$baseDir\\Liveprog';
    Directory(_ddcDir).createSync(recursive: true);
    Directory(_kernelDir).createSync(recursive: true);
    Directory(_presetDir).createSync(recursive: true);
    Directory(_eqPresetDir).createSync(recursive: true);
    Directory(_dsPresetDir).createSync(recursive: true);
    Directory(_liveprogDir).createSync(recursive: true);
  }

  /// No-op in-memory profile manager for isolated unit/widget tests (zero `%APPDATA%` I/O).
  ProfileFileManager.inMemory()
    : _inMemory = true,
      _baseDir = '',
      _ddcDir = '',
      _kernelDir = '',
      _presetDir = '',
      _eqPresetDir = '',
      _dsPresetDir = '',
      _liveprogDir = '';

  bool get isInMemory => _inMemory;

  String get baseDirectoryPath => _baseDir;

  String directoryPath(ProfileFileType type) => _dir(type);

  String _dir(ProfileFileType type) {
    switch (type) {
      case ProfileFileType.ddc:
        return _ddcDir;
      case ProfileFileType.kernel:
        return _kernelDir;
      case ProfileFileType.preset:
        return _presetDir;
      case ProfileFileType.eqPreset:
        return _eqPresetDir;
      case ProfileFileType.dsPreset:
        return _dsPresetDir;
      case ProfileFileType.liveprog:
        return _liveprogDir;
    }
  }

  Set<String> _extensions(ProfileFileType type) {
    switch (type) {
      case ProfileFileType.ddc:
        return {'vdc'};
      case ProfileFileType.kernel:
        return {'wav', 'irs'};
      case ProfileFileType.preset:
        return {'json'};
      case ProfileFileType.eqPreset:
        return {'json'};
      case ProfileFileType.dsPreset:
        return {'json'};
      case ProfileFileType.liveprog:
        return {'eel', 'eel2', 'txt'};
    }
  }

  static final RegExp _localDriveRootRe = RegExp(r'^[A-Za-z]:\\');
  static final RegExp _reservedDosStemRe = RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)',
    caseSensitive: false,
  );

  bool _hasLiveprogExt(String path) {
    final ext = p.extension(path).toLowerCase();
    if (ext.length <= 1) return false;
    return _extensions(ProfileFileType.liveprog).contains(ext.substring(1));
  }

  static bool isSafeLeafFilename(String name) {
    if (name.isEmpty || name.length > 240) return false;
    if (name == '.' ||
        name == '..' ||
        name.contains('..') ||
        name.contains('/') ||
        name.contains('\\') ||
        name.contains(':') ||
        name.contains('\u0000')) {
      return false;
    }
    if (name != name.trim() || name.endsWith('.')) return false;
    for (final cu in name.codeUnits) {
      if (cu < 0x20 || cu == 0x7F) return false;
    }
    if (_reservedDosStemRe.hasMatch(name)) return false;
    return true;
  }

  /// Resolves a saved Liveprog script path strictly inside `Liveprog\`.
  ///
  /// Refuses external drive paths outside `Liveprog\`, URI schemes, UNC/device
  /// paths, relative traversal (`..\`), symlinks/junctions, non-script
  /// extensions, reserved DOS names, and missing files.
  String? resolveLiveprogPath(String savedPath) {
    if (_inMemory || _liveprogDir.isEmpty) return null;
    final trimmed = savedPath.trim();
    if (trimmed.isEmpty ||
        trimmed == '.' ||
        trimmed == '..' ||
        trimmed.contains('\u0000') ||
        trimmed.contains('://') ||
        trimmed.startsWith(r'\\') ||
        trimmed.startsWith('//') ||
        trimmed.contains('..')) {
      return null;
    }

    final normalizedLiveprogDir = p.normalize(_liveprogDir);
    if (hasReparsePointInPath(normalizedLiveprogDir)) return null;

    String candidate;
    final normalized = p.normalize(trimmed);
    if (_localDriveRootRe.hasMatch(normalized)) {
      if (!p.isWithin(normalizedLiveprogDir, normalized)) return null;
      candidate = normalized;
    } else {
      if (!isSafeLeafFilename(trimmed)) return null;
      candidate = p.normalize(p.join(normalizedLiveprogDir, trimmed));
      if (!p.isWithin(normalizedLiveprogDir, candidate)) return null;
    }

    final leaf = p.basename(candidate);
    if (!isSafeLeafFilename(leaf) || !_hasLiveprogExt(leaf)) return null;
    if (hasReparsePointInPath(candidate, stopAtRoot: normalizedLiveprogDir)) {
      return null;
    }
    if (FileSystemEntity.typeSync(candidate, followLinks: false) ==
        FileSystemEntityType.file) {
      return candidate;
    }
    return null;
  }

  String? importFile(String sourcePath, ProfileFileType type) {
    if (_inMemory) return null;
    try {
      final source = File(sourcePath);
      if (!source.existsSync()) return null;
      if (source.lengthSync() <= 0) {
        _log.warning('Skipped importing empty (0-byte) file: $sourcePath');
        return null;
      }
      final name = _basenameFast(sourcePath);
      if (name.isEmpty || name == '.' || name == '..') return null;
      final dest = '${_dir(type)}\\$name';
      // Guard against self-copy truncation even when sourcePath is relative!
      if (p.equals(p.absolute(sourcePath), p.absolute(dest))) {
        return name;
      }
      source.copySync(dest);
      return name;
    } catch (e) {
      _log.error('Import failed: $e');
    }
    return null;
  }

  static final RegExp _modePresentRe = RegExp(r'"mode"\s*:');
  static final RegExp _modeSpeakerRe = RegExp(r'"mode"\s*:\s*1\b');
  static final RegExp _createdAtRe = RegExp(r'"createdAt"\s*:\s*"([^"]+)"');
  static final RegExp _updatedAtRe = RegExp(r'"updatedAt"\s*:\s*"([^"]+)"');

  static String _basenameFast(String path) {
    final slash = path.lastIndexOf('\\');
    final fslash = path.lastIndexOf('/');
    final idx = slash > fslash ? slash : fslash;
    return idx >= 0 ? path.substring(idx + 1) : path;
  }

  /// Deterministic case-insensitive filename comparator with ASCII tie-breaker.
  static int compareNamesCaseInsensitive(String a, String b) {
    final cmp = a.toLowerCase().compareTo(b.toLowerCase());
    return cmp != 0 ? cmp : a.compareTo(b);
  }

  /// Pure, logger-free directory lister safe to execute inside `Isolate.run`.
  static List<String> listFilesInDirectory(
    String dirPath,
    Set<String> exts, {
    int minBytes = 1,
    bool caseInsensitiveSort = false,
  }) {
    if (dirPath.isEmpty) return const [];
    final dir = Directory(dirPath);
    if (!dir.existsSync()) return const [];
    final files = <String>[];
    for (final entity in dir.listSync(followLinks: false)) {
      if (entity is! File) continue;
      final name = _basenameFast(entity.path);
      final dot = name.lastIndexOf('.');
      if (dot <= 0 || dot >= name.length - 1) continue;
      final ext = name.substring(dot + 1).toLowerCase();
      if (!exts.contains(ext)) continue;
      try {
        final len = entity.lengthSync();
        if (len < minBytes) continue;
        files.add(name);
      } catch (_) {}
    }
    if (caseInsensitiveSort) {
      files.sort(compareNamesCaseInsensitive);
    } else {
      files.sort();
    }
    return files;
  }

  /// Pure, logger-free batch metadata prober safe to execute inside `Isolate.run`.
  /// Probes ONLY the requested visible page of preset names (typically 25–100).
  static Map<String, ({bool isHeadphone, int? createdMs, int? updatedMs})>
      probePresetInfoBatch(String presetDir, List<String> names) {
    final out = <String, ({bool isHeadphone, int? createdMs, int? updatedMs})>{};
    if (presetDir.isEmpty || names.isEmpty) return out;
    for (final name in names) {
      try {
        final f = File('$presetDir\\$name.json');
        if (!f.existsSync()) continue;
        String head = '';
        final raf = f.openSync(mode: FileMode.read);
        try {
          final bytes = raf.readSync(256);
          head = utf8.decode(bytes, allowMalformed: true);
        } finally {
          raf.closeSync();
        }
        if (!_modePresentRe.hasMatch(head)) {
          final fullBytes = f.readAsBytesSync();
          final slice = fullBytes.length > 65536
              ? fullBytes.sublist(0, 65536)
              : fullBytes;
          head = utf8.decode(slice, allowMalformed: true);
        }
        final isHp = !_modeSpeakerRe.hasMatch(head);
        final createdM = _createdAtRe.firstMatch(head);
        final updatedM = _updatedAtRe.firstMatch(head);
        DateTime? created =
            createdM != null ? DateTime.tryParse(createdM.group(1)!) : null;
        DateTime? updated =
            updatedM != null ? DateTime.tryParse(updatedM.group(1)!) : null;
        if (created == null && updated == null) {
          final mtime = f.lastModifiedSync();
          created = mtime;
          updated = mtime;
        } else {
          created ??= updated;
          updated ??= created;
        }
        out[name] = (
          isHeadphone: isHp,
          createdMs: created?.millisecondsSinceEpoch,
          updatedMs: updated?.millisecondsSinceEpoch,
        );
      } catch (_) {}
    }
    return out;
  }

  // Non-async static isolate trampolines guarantee zero `this` / closure context capture!
  static Future<List<String>> _runListFilesIsolate(
    String dirPath,
    Set<String> exts,
    int minBytes,
    bool caseInsensitiveSort,
  ) {
    return Isolate.run(
      () => listFilesInDirectory(
        dirPath,
        exts,
        minBytes: minBytes,
        caseInsensitiveSort: caseInsensitiveSort,
      ),
    );
  }

  static Future<Map<int, List<String>>> _runListAllFilesIsolate(
    Map<
      int,
      ({String dir, Set<String> exts, int minBytes, bool caseInsensitiveSort})
    >
    specs,
  ) {
    return Isolate.run(() {
      final result = <int, List<String>>{};
      for (final e in specs.entries) {
        result[e.key] = listFilesInDirectory(
          e.value.dir,
          e.value.exts,
          minBytes: e.value.minBytes,
          caseInsensitiveSort: e.value.caseInsensitiveSort,
        );
      }
      return result;
    });
  }

  static Future<
    Map<String, ({bool isHeadphone, int? createdMs, int? updatedMs})>
  >
  _runProbePresetInfoIsolate(String presetDir, List<String> names) {
    return Isolate.run(() => probePresetInfoBatch(presetDir, names));
  }

  List<String> listFiles(ProfileFileType type) {
    if (_inMemory) return [];
    try {
      return listFilesInDirectory(
        _dir(type),
        _extensions(type),
        minBytes: type == ProfileFileType.ddc ? 32 : 1,
        caseInsensitiveSort: type == ProfileFileType.liveprog,
      );
    } catch (e) {
      _log.error('List files failed: $e');
      return [];
    }
  }

  /// Lists a single profile directory completely off the UI isolate.
  Future<List<String>> listFilesAsync(ProfileFileType type) async {
    if (_inMemory) return const [];
    final dirPath = _dir(type);
    final exts = Set<String>.from(_extensions(type));
    final minBytes = type == ProfileFileType.ddc ? 32 : 1;
    final ciSort = type == ProfileFileType.liveprog;
    try {
      return await _runListFilesIsolate(dirPath, exts, minBytes, ciSort);
    } catch (e) {
      _log.error('Async list files failed ($type): $e');
      return const [];
    }
  }

  /// Scans all profile directories in ONE single background isolate call
  /// so cold startup with 10,000+ files never freezes the Flutter UI thread.
  Future<Map<ProfileFileType, List<String>>> listAllFilesAsync() async {
    if (_inMemory) {
      return {for (final t in ProfileFileType.values) t: const []};
    }
    final specs =
        <
          int,
          ({
            String dir,
            Set<String> exts,
            int minBytes,
            bool caseInsensitiveSort,
          })
        >{
          for (final t in ProfileFileType.values)
            t.index: (
              dir: _dir(t),
              exts: Set<String>.from(_extensions(t)),
              minBytes: t == ProfileFileType.ddc ? 32 : 1,
              caseInsensitiveSort: t == ProfileFileType.liveprog,
            ),
        };
    try {
      final raw = await _runListAllFilesIsolate(specs);
      return {
        for (final t in ProfileFileType.values) t: raw[t.index] ?? const [],
      };
    } catch (e) {
      _log.error('Async listAllFiles failed: $e');
      return {for (final t in ProfileFileType.values) t: const []};
    }
  }

  /// Probes metadata for a single visible page of presets off the UI isolate.
  Future<Map<String, ({bool isHeadphone, int? createdMs, int? updatedMs})>>
      probePresetInfoBatchAsync(List<String> names) async {
    if (_inMemory || names.isEmpty) return const {};
    final dirPath = _presetDir;
    final copyNames = List<String>.from(names);
    try {
      return await _runProbePresetInfoIsolate(dirPath, copyNames);
    } catch (_) {
      return const {};
    }
  }

  String filePath(String name, ProfileFileType type) {
    final baseDir = p.normalize(_dir(type));
    if (!isSafeLeafFilename(name)) {
      throw ArgumentError.value(name, 'name', 'Unsafe profile filename');
    }
    final candidate = p.normalize(p.join(baseDir, name));
    if (!p.isWithin(baseDir, candidate)) {
      throw ArgumentError.value(name, 'name', 'Path escapes profile directory');
    }
    return candidate;
  }

  void renameFile(String oldName, String newName, ProfileFileType type) {
    if (_inMemory) return;
    try {
      File(filePath(oldName, type)).renameSync(filePath(newName, type));
    } catch (e) {
      _log.error('Rename failed: $e');
    }
  }

  void deleteFile(String name, ProfileFileType type) {
    if (_inMemory) return;
    try {
      File(filePath(name, type)).deleteSync();
    } catch (e) {
      _log.error('Delete failed: $e');
    }
  }
}
