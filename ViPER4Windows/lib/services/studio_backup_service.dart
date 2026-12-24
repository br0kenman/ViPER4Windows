import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:viper4windows/services/profile_file_manager.dart';
import 'package:viper4windows/services/win32_security.dart';

class StudioBackupResult {
  final String outputPath;
  final int presetCount;
  final int deviceCount;
  final int skippedCount;
  final bool includedSettings;
  final bool includedAutoEqProfiles;
  final int archiveBytes;

  const StudioBackupResult({
    required this.outputPath,
    required this.presetCount,
    required this.deviceCount,
    this.skippedCount = 0,
    required this.includedSettings,
    required this.includedAutoEqProfiles,
    required this.archiveBytes,
  });
}

class StudioRestoreResult {
  final int presetCount;
  final int deviceCount;
  final bool restoredSettings;
  final bool restoredAutoEqProfiles;
  final String? sourceAppVersion;

  const StudioRestoreResult({
    required this.presetCount,
    required this.deviceCount,
    required this.restoredSettings,
    required this.restoredAutoEqProfiles,
    this.sourceAppVersion,
  });
}

/// Zero-dependency, Zip-Slip, Zip-Bomb, NTFS-junction, and schema-hardened
/// Studio Backup / Restore service producing standard PKZIP (`.zip`) archives:
/// - `manifest.json`
/// - `settings.json`
/// - `presets/<name>.json`
/// - `devices/<id>.json`
/// - `autoeq_sound_profiles.json`
class StudioBackupService {
  static const String formatId = 'viper4windows-studio-backup';
  static const int formatVersion = 1;
  static const String appVersion = '2.1.3';

  static const int maxEntries = 4096;
  static const int maxSingleEntryBytes = 4 * 1024 * 1024; // 4 MB per JSON file
  static const int maxTotalUncompressedBytes = 64 * 1024 * 1024; // 64 MB cap
  static const int maxJsonDepth = 32;

  static final RegExp _windowsInvalidLeafCharsRe = RegExp(r'[<>:"/\\|?*]');
  static final RegExp _reservedDosStemRe = RegExp(
    r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9])(\.|$)',
    caseSensitive: false,
  );

  static final Uint32List _crcTable = _buildCrcTable();

  static Uint32List _buildCrcTable() {
    final table = Uint32List(256);
    for (int i = 0; i < 256; i++) {
      int c = i;
      for (int k = 0; k < 8; k++) {
        c = ((c & 1) != 0) ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
      }
      table[i] = c;
    }
    return table;
  }

  static int crc32(Uint8List data) {
    int c = 0xFFFFFFFF;
    for (int i = 0; i < data.length; i++) {
      c = _crcTable[(c ^ data[i]) & 0xFF] ^ (c >>> 8);
    }
    return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  static String _defaultAppDataDir() {
    final appData = Platform.environment['APPDATA'] ?? '';
    return p.normalize(p.join(appData, 'ViPER4Windows'));
  }

  static Future<String?> _defaultSupportDir() async {
    try {
      final dir = await getApplicationSupportDirectory();
      return p.normalize(dir.path);
    } catch (_) {
      return null;
    }
  }

  static bool _isSafeJsonLeaf(String leaf) {
    if (leaf.isEmpty || leaf.length > 220) return false;
    if (!leaf.toLowerCase().endsWith('.json')) return false;
    final stem = leaf.substring(0, leaf.length - 5);
    if (stem.isEmpty ||
        stem == '.' ||
        stem == '..' ||
        stem != stem.trim() ||
        stem.endsWith('.') ||
        stem.startsWith('.')) {
      return false;
    }
    if (leaf.contains('..') ||
        leaf.contains('/') ||
        leaf.contains('\\') ||
        _windowsInvalidLeafCharsRe.hasMatch(leaf)) {
      return false;
    }
    for (final cu in leaf.codeUnits) {
      if (cu < 0x20 || cu == 0x7F) return false;
    }
    if (_reservedDosStemRe.hasMatch(stem)) return false;
    return true;
  }

  /// Validates that [entryName] is strictly inside the backup allowlist with
  /// zero path traversal, drive prefixes, reserved DOS names, control chars,
  /// or nested subdirectories.
  static bool isAllowedBackupEntry(String entryName) {
    if (entryName.isEmpty || entryName.length > 260) return false;
    if (entryName.contains('..') ||
        entryName.contains('\\') ||
        entryName.contains(':') ||
        entryName.startsWith('/')) {
      return false;
    }
    for (final cu in entryName.codeUnits) {
      if (cu < 0x20 || cu == 0x7F) return false;
    }
    if (entryName == 'manifest.json' ||
        entryName == 'settings.json' ||
        entryName == 'autoeq_sound_profiles.json') {
      return true;
    }
    if (entryName.startsWith('presets/')) {
      return _isSafeJsonLeaf(entryName.substring('presets/'.length));
    }
    if (entryName.startsWith('devices/')) {
      return _isSafeJsonLeaf(entryName.substring('devices/'.length));
    }
    return false;
  }

  static bool _isAllowedDirectoryMarker(String entryName) =>
      entryName == 'presets/' || entryName == 'devices/';

  // Dedicated non-async static trampolines so Isolate.run never captures
  // outer closure state.
  static Future<Uint8List> _encodeZipInIsolate(Map<String, Uint8List> entries) {
    return Isolate.run(() => encodeZip(entries));
  }

  static Future<Map<String, Uint8List>> _decodeZipInIsolate(Uint8List bytes) {
    return Isolate.run(() => decodeZip(bytes));
  }

  static void _assertNoReparsePoint(String targetPath, {String? stopAtRoot}) {
    if (hasReparsePointInPath(targetPath, stopAtRoot: stopAtRoot)) {
      throw const FormatException(
        'Refusing to traverse symlink or NTFS junction.',
      );
    }
  }

  static void _assertWithinRoot(String root, String candidate) {
    final normRoot = p.normalize(root);
    final normCand = p.normalize(candidate);
    if (!p.isWithin(normRoot, normCand)) {
      throw const FormatException('Resolved path escapes target directory.');
    }
  }

  static void _checkJsonNestingDepth(String rawJson) {
    int depth = 0;
    bool inString = false;
    bool escaped = false;
    for (int i = 0; i < rawJson.length; i++) {
      final ch = rawJson.codeUnitAt(i);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == 0x5C) {
          escaped = true;
        } else if (ch == 0x22) {
          inString = false;
        }
        continue;
      }
      if (ch == 0x22) {
        inString = true;
      } else if (ch == 0x7B || ch == 0x5B) {
        depth++;
        if (depth > maxJsonDepth) {
          throw const FormatException(
            'JSON payload exceeds maximum safe nesting depth.',
          );
        }
      } else if (ch == 0x7D || ch == 0x5D) {
        if (depth > 0) depth--;
      }
    }
  }

  static String _sanitizeRelativeAssetField(dynamic raw) {
    if (raw is! String) return '';
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (!ProfileFileManager.isSafeLeafFilename(trimmed)) return '';
    return trimmed;
  }

  static String _sanitizeLiveprogField(dynamic raw) {
    if (raw is! String) return '';
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.contains('..') ||
        trimmed.contains('://') ||
        trimmed.startsWith(r'\\') ||
        trimmed.startsWith('//') ||
        trimmed.contains('\u0000')) {
      return '';
    }
    // Strip any external directory prefix down to its leaf filename; only
    // safe `.eel`/`.eel2`/`.txt` filenames inside Liveprog\ are allowed.
    final base = p.basename(trimmed);
    if (!ProfileFileManager.isSafeLeafFilename(base)) return '';
    final ext = p.extension(base).toLowerCase();
    if (ext != '.eel' && ext != '.eel2' && ext != '.txt') return '';
    return base;
  }

  static String _sanitizePresetNameField(dynamic raw) {
    if (raw is! String) return '';
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (!ProfileFileManager.isSafeLeafFilename('$trimmed.json')) return '';
    return trimmed;
  }

  /// Strips path-traversal or external-path fields from restored DSP maps so a
  /// malicious backup cannot trick the elevated GUI into reading arbitrary
  /// local files as Administrator on reload.
  static void _sanitizeModePayload(Map<String, dynamic> map) {
    if (map.containsKey('ddcFilePath')) {
      map['ddcFilePath'] = _sanitizeRelativeAssetField(map['ddcFilePath']);
    }
    if (map['ddcSlots'] is List) {
      map['ddcSlots'] = (map['ddcSlots'] as List)
          .take(4)
          .map(_sanitizeRelativeAssetField)
          .toList();
    }
    if (map.containsKey('convolutionKernelPath')) {
      map['convolutionKernelPath'] = _sanitizeRelativeAssetField(
        map['convolutionKernelPath'],
      );
    }
    if (map.containsKey('selectedScriptPath')) {
      map['selectedScriptPath'] = _sanitizeLiveprogField(
        map['selectedScriptPath'],
      );
    }
  }

  static Uint8List _validateAndSanitizeEntry(String key, Uint8List rawBytes) {
    final text = utf8.decode(rawBytes);
    _checkJsonNestingDepth(text);
    final decoded = jsonDecode(text);

    if (key == 'autoeq_sound_profiles.json') {
      if (decoded is! List) {
        throw FormatException('Invalid JSON root type in $key (expected List)');
      }
      return rawBytes;
    }

    if (decoded is! Map<String, dynamic>) {
      throw FormatException('Invalid JSON root type in $key (expected Object)');
    }

    if (key == 'settings.json') {
      if (decoded['headphonePreset'] is Map<String, dynamic>) {
        _sanitizeModePayload(decoded['headphonePreset'] as Map<String, dynamic>);
      }
      if (decoded['speakerPreset'] is Map<String, dynamic>) {
        _sanitizeModePayload(decoded['speakerPreset'] as Map<String, dynamic>);
      }
      if (decoded['quickPresetSlots'] is List) {
        final slots = (decoded['quickPresetSlots'] as List)
            .take(4)
            .map(_sanitizePresetNameField)
            .toList();
        while (slots.length < 4) {
          slots.add('');
        }
        decoded['quickPresetSlots'] = slots;
      }
      if (decoded['appProfileRules'] is Map) {
        final cleanRules = <String, String>{};
        for (final e in (decoded['appProfileRules'] as Map).entries) {
          final exe = e.key.toString().trim().toLowerCase();
          final preset = _sanitizePresetNameField(e.value);
          if (exe.isNotEmpty &&
              exe.length <= 128 &&
              !exe.contains('\\') &&
              !exe.contains('/') &&
              preset.isNotEmpty) {
            cleanRules[exe] = preset;
          }
        }
        decoded['appProfileRules'] = cleanRules;
      }
      if (decoded.containsKey('vizRecordingFolder')) {
        decoded.remove('vizRecordingFolder');
      }
      return Uint8List.fromList(utf8.encode(jsonEncode(decoded)));
    }

    if (key.startsWith('presets/')) {
      _sanitizeModePayload(decoded);
      return Uint8List.fromList(utf8.encode(jsonEncode(decoded)));
    }

    if (key.startsWith('devices/')) {
      if (decoded.containsKey('activePresetName')) {
        decoded['activePresetName'] = _sanitizePresetNameField(
          decoded['activePresetName'],
        );
      }
      if (decoded['settings'] is Map<String, dynamic>) {
        _sanitizeModePayload(decoded['settings'] as Map<String, dynamic>);
      }
      return Uint8List.fromList(utf8.encode(jsonEncode(decoded)));
    }

    return rawBytes;
  }

  static Future<StudioBackupResult> exportBackup(
    String outputZipPath, {
    String? appDataDirOverride,
    String? supportDirOverride,
  }) async {
    final appDir = p.normalize(appDataDirOverride ?? _defaultAppDataDir());
    final supportDir = supportDirOverride != null
        ? p.normalize(supportDirOverride)
        : await _defaultSupportDir();
    final outFile = File(p.normalize(outputZipPath));

    _assertNoReparsePoint(appDir, stopAtRoot: p.dirname(appDir));
    if (supportDir != null && supportDir.isNotEmpty) {
      _assertNoReparsePoint(supportDir, stopAtRoot: p.dirname(supportDir));
    }
    _assertNoReparsePoint(outFile.path, stopAtRoot: outFile.parent.path);

    final entries = <String, Uint8List>{};
    int totalBytes = 0;
    int skippedCount = 0;

    bool tryAdd(String key, Uint8List bytes) {
      if (bytes.length > maxSingleEntryBytes) {
        skippedCount++;
        return false;
      }
      // Reserve 64 KB for manifest.json so exported archive always passes restore.
      if (totalBytes + bytes.length > maxTotalUncompressedBytes - 65536) {
        skippedCount++;
        return false;
      }
      entries[key] = bytes;
      totalBytes += bytes.length;
      return true;
    }

    bool includedSettings = false;
    final settingsFile = File(p.join(appDir, 'settings.json'));
    if (FileSystemEntity.typeSync(settingsFile.path, followLinks: false) ==
        FileSystemEntityType.file) {
      final len = await settingsFile.length();
      if (len <= maxSingleEntryBytes) {
        includedSettings = tryAdd(
          'settings.json',
          await settingsFile.readAsBytes(),
        );
      } else {
        skippedCount++;
      }
    }

    int presetCount = 0;
    final presetDir = Directory(p.join(appDir, 'Preset'));
    if (FileSystemEntity.typeSync(presetDir.path, followLinks: false) ==
        FileSystemEntityType.directory) {
      final files = await presetDir.list(followLinks: false).toList();
      files.sort((a, b) => a.path.compareTo(b.path));
      for (final entity in files) {
        if (entries.length >= maxEntries - 2) {
          skippedCount++;
          continue;
        }
        if (entity is! File || isReparsePointPath(entity.path)) continue;
        final leaf = p.basename(entity.path);
        final entryName = 'presets/$leaf';
        if (!isAllowedBackupEntry(entryName)) {
          skippedCount++;
          continue;
        }
        final len = await entity.length();
        if (len > maxSingleEntryBytes) {
          skippedCount++;
          continue;
        }
        if (tryAdd(entryName, await entity.readAsBytes())) {
          presetCount++;
        }
      }
    }

    int deviceCount = 0;
    final devicesDir = Directory(p.join(appDir, 'devices'));
    if (FileSystemEntity.typeSync(devicesDir.path, followLinks: false) ==
        FileSystemEntityType.directory) {
      final files = await devicesDir.list(followLinks: false).toList();
      files.sort((a, b) => a.path.compareTo(b.path));
      for (final entity in files) {
        if (entries.length >= maxEntries - 2) {
          skippedCount++;
          continue;
        }
        if (entity is! File || isReparsePointPath(entity.path)) continue;
        final leaf = p.basename(entity.path);
        final entryName = 'devices/$leaf';
        if (!isAllowedBackupEntry(entryName)) {
          skippedCount++;
          continue;
        }
        final len = await entity.length();
        if (len > maxSingleEntryBytes) {
          skippedCount++;
          continue;
        }
        if (tryAdd(entryName, await entity.readAsBytes())) {
          deviceCount++;
        }
      }
    }

    bool includedAutoEq = false;
    if (supportDir != null && supportDir.isNotEmpty) {
      final autoEqFile = File(p.join(supportDir, 'autoeq_sound_profiles.json'));
      if (FileSystemEntity.typeSync(autoEqFile.path, followLinks: false) ==
          FileSystemEntityType.file) {
        final len = await autoEqFile.length();
        if (len <= maxSingleEntryBytes) {
          includedAutoEq = tryAdd(
            'autoeq_sound_profiles.json',
            await autoEqFile.readAsBytes(),
          );
        } else {
          skippedCount++;
        }
      }
    }

    final manifest = <String, dynamic>{
      'format': formatId,
      'version': formatVersion,
      'appVersion': appVersion,
      'createdAt': DateTime.now().toUtc().toIso8601String(),
      'includedSettings': includedSettings,
      'includedAutoEqProfiles': includedAutoEq,
      'presetCount': presetCount,
      'deviceCount': deviceCount,
      'skippedCount': skippedCount,
    };
    entries['manifest.json'] = Uint8List.fromList(
      utf8.encode(const JsonEncoder.withIndent('  ').convert(manifest)),
    );

    final zipBytes = await _encodeZipInIsolate(entries);
    if (!await outFile.parent.exists()) {
      await outFile.parent.create(recursive: true);
    }
    _assertNoReparsePoint(outFile.path, stopAtRoot: outFile.parent.path);
    await _writeBytesAtomic(outFile, zipBytes, stopAtRoot: outFile.parent.path);

    return StudioBackupResult(
      outputPath: outFile.path,
      presetCount: presetCount,
      deviceCount: deviceCount,
      skippedCount: skippedCount,
      includedSettings: includedSettings,
      includedAutoEqProfiles: includedAutoEq,
      archiveBytes: zipBytes.length,
    );
  }

  static Future<StudioRestoreResult> restoreBackup(
    String inputZipPath, {
    String? appDataDirOverride,
    String? supportDirOverride,
  }) async {
    final normInput = p.normalize(inputZipPath);
    if (FileSystemEntity.typeSync(normInput, followLinks: false) !=
        FileSystemEntityType.file) {
      throw const FormatException('Backup file does not exist or is a link.');
    }
    final inFile = File(normInput);
    final fileSize = await inFile.length();
    if (fileSize <= 0 || fileSize > maxTotalUncompressedBytes) {
      throw const FormatException('Backup archive exceeds safe size limit.');
    }

    final zipBytes = await inFile.readAsBytes();
    final entries = await _decodeZipInIsolate(zipBytes);

    // Validate manifest and sanitize EVERY JSON entry BEFORE touching disk.
    final manifestBytes = entries['manifest.json'];
    if (manifestBytes == null) {
      throw const FormatException(
        'Invalid Studio Backup: missing manifest.json.',
      );
    }
    final manifestText = utf8.decode(manifestBytes);
    _checkJsonNestingDepth(manifestText);
    final manifestDecoded = jsonDecode(manifestText);
    if (manifestDecoded is! Map<String, dynamic> ||
        manifestDecoded['format'] != formatId) {
      throw const FormatException(
        'Invalid Studio Backup: unrecognized archive format.',
      );
    }
    final versionRaw = manifestDecoded['version'];
    final version = versionRaw is num ? versionRaw.toInt() : -1;
    if (version < 1 || version > formatVersion) {
      throw FormatException(
        'Unsupported Studio Backup version: $version (max $formatVersion).',
      );
    }
    final sourceAppVersion = manifestDecoded['appVersion']?.toString();

    final sanitizedEntries = <String, Uint8List>{};
    for (final entry in entries.entries) {
      if (!isAllowedBackupEntry(entry.key)) {
        throw FormatException('Blocked disallowed backup path: ${entry.key}');
      }
      if (entry.key == 'manifest.json') continue;
      sanitizedEntries[entry.key] = _validateAndSanitizeEntry(
        entry.key,
        entry.value,
      );
    }

    final appDir = p.normalize(appDataDirOverride ?? _defaultAppDataDir());
    final supportDir = supportDirOverride != null
        ? p.normalize(supportDirOverride)
        : await _defaultSupportDir();

    // Verify all destination directories are free of NTFS junctions/symlinks.
    _assertNoReparsePoint(appDir, stopAtRoot: p.dirname(appDir));
    await Directory(appDir).create(recursive: true);
    _assertNoReparsePoint(appDir, stopAtRoot: p.dirname(appDir));

    final presetDir = Directory(p.join(appDir, 'Preset'));
    final devicesDir = Directory(p.join(appDir, 'devices'));
    _assertNoReparsePoint(presetDir.path, stopAtRoot: appDir);
    _assertNoReparsePoint(devicesDir.path, stopAtRoot: appDir);
    if (supportDir != null && supportDir.isNotEmpty) {
      _assertNoReparsePoint(supportDir, stopAtRoot: p.dirname(supportDir));
    }

    // Build explicit write plan & snapshot existing targets for full rollback.
    final writes = <({File target, String root, Uint8List bytes})>[];
    bool restoredSettings = false;
    bool restoredAutoEq = false;
    int presetCount = 0;
    int deviceCount = 0;

    final settingsBytes = sanitizedEntries['settings.json'];
    if (settingsBytes != null) {
      final target = File(p.join(appDir, 'settings.json'));
      _assertWithinRoot(appDir, target.path);
      writes.add((target: target, root: appDir, bytes: settingsBytes));
      restoredSettings = true;
    }

    for (final entry in sanitizedEntries.entries) {
      if (entry.key.startsWith('presets/')) {
        if (!await presetDir.exists()) {
          await presetDir.create(recursive: true);
        }
        _assertNoReparsePoint(presetDir.path, stopAtRoot: appDir);
        final leaf = entry.key.substring('presets/'.length);
        final target = File(p.join(presetDir.path, leaf));
        _assertWithinRoot(presetDir.path, target.path);
        writes.add((target: target, root: presetDir.path, bytes: entry.value));
        presetCount++;
      } else if (entry.key.startsWith('devices/')) {
        if (!await devicesDir.exists()) {
          await devicesDir.create(recursive: true);
        }
        _assertNoReparsePoint(devicesDir.path, stopAtRoot: appDir);
        final leaf = entry.key.substring('devices/'.length);
        final target = File(p.join(devicesDir.path, leaf));
        _assertWithinRoot(devicesDir.path, target.path);
        writes.add((target: target, root: devicesDir.path, bytes: entry.value));
        deviceCount++;
      }
    }

    final autoEqBytes = sanitizedEntries['autoeq_sound_profiles.json'];
    if (autoEqBytes != null && supportDir != null && supportDir.isNotEmpty) {
      await Directory(supportDir).create(recursive: true);
      _assertNoReparsePoint(supportDir, stopAtRoot: p.dirname(supportDir));
      final target = File(p.join(supportDir, 'autoeq_sound_profiles.json'));
      _assertWithinRoot(supportDir, target.path);
      writes.add((target: target, root: supportDir, bytes: autoEqBytes));
      restoredAutoEq = true;
    }

    // Transactional write with rollback if any file write fails mid-restore.
    final rollbackSnapshots = <({File target, String root, Uint8List? prev})>[];
    try {
      for (final op in writes) {
        _assertNoReparsePoint(op.target.path, stopAtRoot: op.root);
        Uint8List? prevBytes;
        if (FileSystemEntity.typeSync(op.target.path, followLinks: false) ==
            FileSystemEntityType.file) {
          prevBytes = await op.target.readAsBytes();
        }
        rollbackSnapshots.add((
          target: op.target,
          root: op.root,
          prev: prevBytes,
        ));
        await _writeBytesAtomic(op.target, op.bytes, stopAtRoot: op.root);
      }
    } catch (e) {
      // Best-effort rollback of already-written files in reverse order.
      for (int i = rollbackSnapshots.length - 1; i >= 0; i--) {
        final snap = rollbackSnapshots[i];
        try {
          if (snap.prev != null) {
            await _writeBytesAtomic(
              snap.target,
              snap.prev!,
              stopAtRoot: snap.root,
            );
          } else if (FileSystemEntity.typeSync(
                snap.target.path,
                followLinks: false,
              ) ==
              FileSystemEntityType.file) {
            await snap.target.delete();
          }
        } catch (_) {}
      }
      rethrow;
    }

    return StudioRestoreResult(
      presetCount: presetCount,
      deviceCount: deviceCount,
      restoredSettings: restoredSettings,
      restoredAutoEqProfiles: restoredAutoEq,
      sourceAppVersion: sourceAppVersion,
    );
  }

  static Future<void> _writeBytesAtomic(
    File target,
    Uint8List bytes, {
    required String stopAtRoot,
  }) async {
    _assertNoReparsePoint(target.path, stopAtRoot: stopAtRoot);
    final tmpPath = p.join(
      target.parent.path,
      '.${p.basename(target.path)}.${randomHexToken()}.v4wtmp',
    );
    if (isReparsePointPath(tmpPath)) {
      throw const FormatException('Temporary staging path is a reparse point.');
    }
    final tmp = File(tmpPath);
    final raf = await tmp.open(mode: FileMode.writeOnly);
    try {
      await raf.writeFrom(bytes);
      await raf.flush();
    } finally {
      await raf.close();
    }
    try {
      _assertNoReparsePoint(target.path, stopAtRoot: stopAtRoot);
      if (!moveFileReplaceAtomic(tmp.path, target.path)) {
        throw FileSystemException('Atomic replace failed', target.path);
      }
    } catch (_) {
      try {
        if (await tmp.exists()) await tmp.delete();
      } catch (_) {}
      rethrow;
    }
  }

  /// Encodes a map of UTF-8 entry names -> uncompressed bytes into a standard
  /// PKZIP archive (DEFLATE raw RFC 1951 with CRC-32 & UTF-8 flag bit 11).
  static Uint8List encodeZip(Map<String, Uint8List> entries) {
    final out = BytesBuilder(copy: false);
    final centralDir = BytesBuilder(copy: false);
    final rawDeflate = ZLibCodec(raw: true, level: 6);
    int entryCount = 0;

    final sortedKeys = entries.keys.toList()..sort();
    for (final name in sortedKeys) {
      final raw = entries[name]!;
      final nameBytes = Uint8List.fromList(utf8.encode(name));
      final compressed = Uint8List.fromList(rawDeflate.encode(raw));
      final useDeflate = compressed.length < raw.length;
      final payload = useDeflate ? compressed : raw;
      final method = useDeflate ? 8 : 0;
      final crc = crc32(raw);
      final localOffset = out.length;

      // Local File Header (30 bytes + filename)
      final lfh = ByteData(30);
      lfh.setUint32(0, 0x04034B50, Endian.little);
      lfh.setUint16(4, 20, Endian.little); // version needed 2.0
      lfh.setUint16(6, 0x0800, Endian.little); // UTF-8 filename flag
      lfh.setUint16(8, method, Endian.little);
      lfh.setUint16(10, 0, Endian.little); // mod time
      lfh.setUint16(12, 0x5821, Endian.little); // mod date
      lfh.setUint32(14, crc, Endian.little);
      lfh.setUint32(18, payload.length, Endian.little);
      lfh.setUint32(22, raw.length, Endian.little);
      lfh.setUint16(26, nameBytes.length, Endian.little);
      lfh.setUint16(28, 0, Endian.little); // extra len
      out.add(lfh.buffer.asUint8List());
      out.add(nameBytes);
      out.add(payload);

      // Central Directory Header (46 bytes + filename)
      final cdh = ByteData(46);
      cdh.setUint32(0, 0x02014B50, Endian.little);
      cdh.setUint16(4, 20, Endian.little); // version made by
      cdh.setUint16(6, 20, Endian.little); // version needed
      cdh.setUint16(8, 0x0800, Endian.little); // UTF-8
      cdh.setUint16(10, method, Endian.little);
      cdh.setUint16(12, 0, Endian.little);
      cdh.setUint16(14, 0x5821, Endian.little);
      cdh.setUint32(16, crc, Endian.little);
      cdh.setUint32(20, payload.length, Endian.little);
      cdh.setUint32(24, raw.length, Endian.little);
      cdh.setUint16(28, nameBytes.length, Endian.little);
      cdh.setUint16(30, 0, Endian.little); // extra
      cdh.setUint16(32, 0, Endian.little); // comment
      cdh.setUint16(34, 0, Endian.little); // disk start
      cdh.setUint16(36, 0, Endian.little); // internal attrs
      cdh.setUint32(38, 0, Endian.little); // external attrs
      cdh.setUint32(42, localOffset, Endian.little);
      centralDir.add(cdh.buffer.asUint8List());
      centralDir.add(nameBytes);
      entryCount++;
    }

    final cdOffset = out.length;
    final cdBytes = centralDir.toBytes();
    out.add(cdBytes);

    // End of Central Directory (22 bytes)
    final eocd = ByteData(22);
    eocd.setUint32(0, 0x06054B50, Endian.little);
    eocd.setUint16(4, 0, Endian.little);
    eocd.setUint16(6, 0, Endian.little);
    eocd.setUint16(8, entryCount, Endian.little);
    eocd.setUint16(10, entryCount, Endian.little);
    eocd.setUint32(12, cdBytes.length, Endian.little);
    eocd.setUint32(16, cdOffset, Endian.little);
    eocd.setUint16(20, 0, Endian.little);
    out.add(eocd.buffer.asUint8List());

    return out.toBytes();
  }

  /// Decodes and strictly validates a PKZIP archive with Zip-Slip, Zip-Bomb,
  /// overlapping-entry, LFH/CD differential, case-collision, and CRC-32 checks.
  static Map<String, Uint8List> decodeZip(Uint8List bytes) {
    if (bytes.length < 22) {
      throw const FormatException('Archive too small to be a valid ZIP.');
    }
    final bd = ByteData.sublistView(bytes);
    int eocdOff = -1;
    final minEocd = bytes.length > 65557 ? bytes.length - 65557 : 0;
    for (int i = bytes.length - 22; i >= minEocd; i--) {
      if (bd.getUint32(i, Endian.little) == 0x06054B50) {
        final commentLen = bd.getUint16(i + 20, Endian.little);
        if (i + 22 + commentLen == bytes.length) {
          eocdOff = i;
          break;
        }
      }
    }
    if (eocdOff < 0) {
      throw const FormatException('Invalid ZIP: EOCD record not found.');
    }

    final diskNum = bd.getUint16(eocdOff + 4, Endian.little);
    final cdStartDisk = bd.getUint16(eocdOff + 6, Endian.little);
    final diskEntries = bd.getUint16(eocdOff + 8, Endian.little);
    final totalEntries = bd.getUint16(eocdOff + 10, Endian.little);
    final cdSize = bd.getUint32(eocdOff + 12, Endian.little);
    final cdOff = bd.getUint32(eocdOff + 16, Endian.little);

    if (diskNum != 0 || cdStartDisk != 0 || diskEntries != totalEntries) {
      throw const FormatException('Multi-disk ZIP archives are not supported.');
    }
    if (totalEntries > maxEntries) {
      throw FormatException('Backup exceeds max entries ($maxEntries).');
    }
    if (cdOff > eocdOff || cdSize > eocdOff - cdOff) {
      throw const FormatException('Corrupt ZIP central directory bounds.');
    }

    final result = <String, Uint8List>{};
    final seenLower = <String>{};
    final occupiedSpans = <({int start, int end})>[];
    int pos = cdOff;
    int actualTotalUncompressed = 0;

    for (int idx = 0; idx < totalEntries; idx++) {
      if (pos + 46 > cdOff + cdSize) {
        throw const FormatException('Truncated ZIP central directory header.');
      }
      if (bd.getUint32(pos, Endian.little) != 0x02014B50) {
        throw const FormatException('Invalid ZIP central directory signature.');
      }
      final gpbf = bd.getUint16(pos + 8, Endian.little);
      final method = bd.getUint16(pos + 10, Endian.little);
      final expectedCrc = bd.getUint32(pos + 16, Endian.little);
      final compSize = bd.getUint32(pos + 20, Endian.little);
      final uncompSize = bd.getUint32(pos + 24, Endian.little);
      final nameLen = bd.getUint16(pos + 28, Endian.little);
      final extraLen = bd.getUint16(pos + 30, Endian.little);
      final commentLen = bd.getUint16(pos + 32, Endian.little);
      final localOff = bd.getUint32(pos + 42, Endian.little);

      if ((gpbf & 0x0001) != 0) {
        throw const FormatException('Encrypted ZIP archives are not supported.');
      }
      if (pos + 46 + nameLen + extraLen + commentLen > cdOff + cdSize) {
        throw const FormatException('Truncated ZIP central directory entry.');
      }
      final nameBytes = Uint8List.sublistView(bytes, pos + 46, pos + 46 + nameLen);
      final name = utf8.decode(nameBytes);
      pos += 46 + nameLen + extraLen + commentLen;

      // Allow harmless zero-byte directory markers produced by Explorer / 7-Zip.
      if (_isAllowedDirectoryMarker(name)) {
        if (uncompSize != 0 || compSize != 0) {
          throw FormatException('Non-empty directory entry in backup ZIP: $name');
        }
        continue;
      }

      if (!isAllowedBackupEntry(name)) {
        throw FormatException('Disallowed path inside backup ZIP: $name');
      }
      if (!seenLower.add(name.toLowerCase())) {
        throw FormatException('Duplicate entry inside backup ZIP: $name');
      }
      if (uncompSize > maxSingleEntryBytes || compSize > maxSingleEntryBytes) {
        throw FormatException('Entry exceeds size limit: $name');
      }
      if (actualTotalUncompressed + uncompSize > maxTotalUncompressedBytes) {
        throw const FormatException('Backup exceeds maximum restored size.');
      }

      if (localOff + 30 > cdOff ||
          bd.getUint32(localOff, Endian.little) != 0x04034B50) {
        throw FormatException('Invalid local file header for $name');
      }
      final lfhGpbf = bd.getUint16(localOff + 6, Endian.little);
      final lfhMethod = bd.getUint16(localOff + 8, Endian.little);
      final lfhCrc = bd.getUint32(localOff + 14, Endian.little);
      final lfhCompSize = bd.getUint32(localOff + 18, Endian.little);
      final lfhUncompSize = bd.getUint32(localOff + 22, Endian.little);
      final lfhNameLen = bd.getUint16(localOff + 26, Endian.little);
      final lfhExtraLen = bd.getUint16(localOff + 28, Endian.little);

      if ((lfhGpbf & 0x0001) != 0 || lfhMethod != method) {
        throw FormatException('Header mismatch in local file header for $name');
      }
      if ((lfhGpbf & 0x0008) == 0 &&
          (lfhCrc != expectedCrc ||
              lfhCompSize != compSize ||
              lfhUncompSize != uncompSize)) {
        throw FormatException('LFH/CD metadata mismatch for $name');
      }
      final dataStart = localOff + 30 + lfhNameLen + lfhExtraLen;
      final dataEnd = dataStart + compSize;
      if (dataStart > cdOff || dataEnd > cdOff) {
        throw FormatException('Truncated or overlapping payload for $name');
      }
      if (lfhNameLen != nameLen) {
        throw FormatException('LFH filename length mismatch for $name');
      }
      for (int k = 0; k < nameLen; k++) {
        if (bytes[localOff + 30 + k] != nameBytes[k]) {
          throw FormatException('LFH filename mismatch for $name');
        }
      }
      occupiedSpans.add((start: localOff, end: dataEnd));

      final remainingBudget = maxTotalUncompressedBytes - actualTotalUncompressed;
      final entryBudget = math.min(maxSingleEntryBytes, remainingBudget);
      final compSlice = Uint8List.sublistView(bytes, dataStart, dataEnd);
      late final Uint8List raw;
      if (method == 0) {
        if (compSlice.length > entryBudget) {
          throw FormatException('Entry exceeds size limit: $name');
        }
        raw = Uint8List.fromList(compSlice);
      } else if (method == 8) {
        raw = _inflateBounded(compSlice, entryBudget);
      } else {
        throw FormatException('Unsupported ZIP compression method $method');
      }

      if (raw.length != uncompSize) {
        throw FormatException('Decompressed size mismatch for $name');
      }
      if (crc32(raw) != expectedCrc) {
        throw FormatException('CRC-32 checksum mismatch for $name');
      }
      actualTotalUncompressed += raw.length;
      result[name] = raw;
    }

    if (pos != cdOff + cdSize) {
      throw const FormatException('Trailing bytes in ZIP central directory.');
    }

    // Verify all entry spans are pairwise disjoint (blocks overlapping-entry ZIP bombs).
    occupiedSpans.sort((a, b) => a.start.compareTo(b.start));
    for (int i = 1; i < occupiedSpans.length; i++) {
      if (occupiedSpans[i].start < occupiedSpans[i - 1].end) {
        throw const FormatException(
          'Overlapping local file entries detected in ZIP archive.',
        );
      }
    }

    return result;
  }

  /// Inflates raw DEFLATE bytes with an explicit upper output cap and strict
  /// end-of-stream verification so a crafted ZIP bomb cannot exhaust RAM.
  static Uint8List _inflateBounded(Uint8List compressed, int maxOutputBytes) {
    final filter = RawZLibFilter.inflateFilter(raw: true);
    final out = BytesBuilder(copy: false);
    filter.process(compressed, 0, compressed.length);
    while (true) {
      final chunk = filter.processed(flush: false);
      if (chunk == null || chunk.isEmpty) break;
      if (out.length + chunk.length > maxOutputBytes) {
        throw const FormatException(
          'Archive entry exceeded maximum safe decompressed size.',
        );
      }
      out.add(chunk);
    }
    while (true) {
      final tail = filter.processed(end: true);
      if (tail == null || tail.isEmpty) break;
      if (out.length + tail.length > maxOutputBytes) {
        throw const FormatException(
          'Archive entry exceeded maximum safe decompressed size.',
        );
      }
      out.add(tail);
    }
    return out.toBytes();
  }
}
