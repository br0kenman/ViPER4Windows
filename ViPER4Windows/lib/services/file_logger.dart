import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';

class LogEntry {
  final DateTime time;
  final String level;
  final String category;
  final String message;

  const LogEntry({
    required this.time,
    required this.level,
    required this.category,
    required this.message,
  });

  static String _pad2(int n) => n.toString().padLeft(2, '0');
  static String _pad3(int n) => n.toString().padLeft(3, '0');

  String get formattedTimestamp =>
      '${time.year}-${_pad2(time.month)}-${_pad2(time.day)} '
      '${_pad2(time.hour)}:${_pad2(time.minute)}:${_pad2(time.second)}.${_pad3(time.millisecond)}';

  String get formattedLine => '$formattedTimestamp [$level] [$category] $message';
}

/// Asynchronous buffered logger with auto-rotation (2 MB) and an in-memory
/// ring buffer for the in-app Diagnostics & Log Viewer. Never blocks the UI
/// isolate on disk I/O during slider drags or effect toggles.
class FileLogger extends ChangeNotifier {
  static final FileLogger shared = FileLogger._();

  static const int _maxFileSize = 2 * 1024 * 1024;
  static const int _maxMemoryEntries = 600;
  static const String apoLogPath = r'C:\ProgramData\ViPER4Windows\viper_apo.log';

  late final String _logDir;
  late final String _logPath;
  late final String _oldLogPath;

  final ListQueue<LogEntry> _recentEntries = ListQueue<LogEntry>();
  final StringBuffer _pendingDiskBuffer = StringBuffer();
  Timer? _flushTimer;
  bool _flushing = false;
  bool _dirty = false;
  @visibleForTesting
  bool suppressDiskFlush = false;

  FileLogger._() {
    final appData = Platform.environment['APPDATA'] ?? '';
    final logDir = Directory('$appData\\ViPER4Windows');
    if (!logDir.existsSync()) {
      logDir.createSync(recursive: true);
    }
    _logDir = logDir.path;
    _logPath = '${logDir.path}\\viper.log';
    _oldLogPath = '${logDir.path}\\viper.old.log';
  }

  String get logDirectory => _logDir;
  String get guiLogPath => _logPath;
  List<LogEntry> get recentEntries => List.unmodifiable(_recentEntries);

  void log(String level, String category, String message) {
    final entry = LogEntry(
      time: DateTime.now(),
      level: level,
      category: category,
      message: message,
    );
    _record(entry);
  }

  void logBatch(String level, String category, List<String> messages) {
    if (messages.isEmpty) return;
    final now = DateTime.now();
    for (final msg in messages) {
      _record(LogEntry(time: now, level: level, category: category, message: msg));
    }
  }

  void _record(LogEntry entry) {
    _recentEntries.addLast(entry);
    while (_recentEntries.length > _maxMemoryEntries) {
      _recentEntries.removeFirst();
    }
    if (suppressDiskFlush) {
      notifyListeners();
      return;
    }
    _pendingDiskBuffer.writeln(entry.formattedLine);
    _dirty = true;
    _scheduleFlush();
    notifyListeners();
  }

  void _scheduleFlush() {
    if (suppressDiskFlush) return;
    _flushTimer ??= Timer(const Duration(milliseconds: 250), () {
      _flushTimer = null;
      unawaited(_flushAsync());
    });
  }

  Future<void> _flushAsync() async {
    if (_flushing || !_dirty) return;
    _flushing = true;
    final payload = _pendingDiskBuffer.toString();
    _pendingDiskBuffer.clear();
    _dirty = false;
    try {
      final file = File(_logPath);
      if (await file.exists()) {
        final len = await file.length();
        if (len > _maxFileSize) {
          final oldFile = File(_oldLogPath);
          if (await oldFile.exists()) await oldFile.delete();
          await file.rename(_oldLogPath);
        }
      }
      await file.writeAsString(payload, mode: FileMode.append, flush: false);
    } catch (_) {
      // Never crash the app due to a transient log file lock.
    } finally {
      _flushing = false;
      if (_dirty) _scheduleFlush();
    }
  }

  void flush() {
    _flushTimer?.cancel();
    _flushTimer = null;
    if (suppressDiskFlush) {
      _pendingDiskBuffer.clear();
      _dirty = false;
      return;
    }
    if (_pendingDiskBuffer.isEmpty) return;
    final payload = _pendingDiskBuffer.toString();
    _pendingDiskBuffer.clear();
    _dirty = false;
    try {
      final file = File(_logPath);
      if (file.existsSync() && file.lengthSync() > _maxFileSize) {
        final oldFile = File(_oldLogPath);
        if (oldFile.existsSync()) oldFile.deleteSync();
        file.renameSync(_oldLogPath);
      }
      file.writeAsStringSync(payload, mode: FileMode.append);
    } catch (_) {}
  }

  void close() => flush();

  void clearMemory() {
    _recentEntries.clear();
    notifyListeners();
  }

  /// Reads the tail of the APO driver log (`viper_apo.log`) cleanly without
  /// holding any exclusive lock against `audiodg.exe`.
  Future<List<String>> readApoLogTail({int maxLines = 250}) async {
    try {
      final file = File(apoLogPath);
      if (!await file.exists()) {
        return ['[INFO] APO log not found yet ($apoLogPath). Play audio after installing the driver.'];
      }
      final len = await file.length();
      final start = len > 65536 ? len - 65536 : 0;
      final raf = await file.open(mode: FileMode.read);
      try {
        await raf.setPosition(start);
        final bytes = await raf.read(len - start);
        final text = String.fromCharCodes(bytes);
        final lines = text
            .split(RegExp(r'\r?\n'))
            .where((l) => l.trim().isNotEmpty)
            .toList();
        if (lines.length <= maxLines) return lines;
        return lines.sublist(lines.length - maxLines);
      } finally {
        await raf.close();
      }
    } catch (e) {
      return ['[ERROR] Could not read APO log: $e'];
    }
  }
}

class AppLogger {
  final String category;

  const AppLogger(this.category);

  void debug(String message) => FileLogger.shared.log('DEBUG', category, message);

  void debugBatch(List<String> messages) =>
      FileLogger.shared.logBatch('DEBUG', category, messages);

  void info(String message) => FileLogger.shared.log('INFO', category, message);

  void warning(String message) =>
      FileLogger.shared.log('WARN', category, message);

  void error(String message) => FileLogger.shared.log('ERROR', category, message);
}
