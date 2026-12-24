import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/utils/wav_analyzer.dart';

final _log = AppLogger('MeterNative');

/// Result of a completed WASAPI loopback recording session.
class AudioRecordingResult {
  final bool ok;
  final String path;
  final double durationSec;
  final int bytes;
  final int sampleRate;
  final int channels;
  final String error;

  const AudioRecordingResult({
    required this.ok,
    required this.path,
    required this.durationSec,
    required this.bytes,
    required this.sampleRate,
    required this.channels,
    this.error = '',
  });
}

/// Optional test seam intercepting native Win32 channel calls.
typedef NativeMeterChannelHandler = Future<dynamic> Function(
  String channel,
  String method,
  dynamic args,
);

/// Shared singleton state and native Win32 bridge for:
/// - Native WASAPI Loopback 24-bit PCM WAV Recorder (`v4w/recorder`)
/// - Native WAV / MP3 / FLAC Target Curve Decoder (`v4w/target_curve`)
/// - Shared Meter Pause state across `VisualizerBar`, `CompactMeterDockShell`,
///   and `StudioStripDockShell`.
class StudioMeterNativeService extends ChangeNotifier {
  StudioMeterNativeService._();
  static final StudioMeterNativeService instance = StudioMeterNativeService._();

  static const MethodChannel _recorderChannel = MethodChannel('v4w/recorder');
  static const MethodChannel _targetCurveChannel =
      MethodChannel('v4w/target_curve');

  bool _initialized = false;
  NativeMeterChannelHandler? _testHandler;

  bool _isRecording = false;
  bool _recordingBusy = false;
  DateTime? _recordingStartedAt;
  String _activeRecordingPath = '';
  String _lastSavedPath = '';
  String _toastMessage = '';
  bool _toastIsError = false;
  bool _toastHasFolderAction = false;
  Timer? _toastTimer;
  Timer? _elapsedUiTimer;
  bool _uiTickActive = false;

  bool _metersPaused = false;

  List<double>? _targetCurve;
  String _targetCurveName = '';
  bool _analyzingTargetCurve = false;

  bool get isRecording => _isRecording;
  bool get recordingBusy => _recordingBusy;
  String get activeRecordingPath => _activeRecordingPath;
  String get lastSavedPath => _lastSavedPath;
  String get toastMessage => _toastMessage;
  bool get toastIsError => _toastIsError;
  bool get toastHasFolderAction => _toastHasFolderAction && _lastSavedPath.isNotEmpty;
  bool get hasToast => _toastMessage.isNotEmpty;

  bool get metersPaused => _metersPaused;

  List<double>? get targetCurve => _targetCurve;
  String get targetCurveName => _targetCurveName;
  bool get analyzingTargetCurve => _analyzingTargetCurve;

  /// Elapsed wall-clock duration of the active recording (zero timer drift).
  Duration get recordingElapsed {
    if (!_isRecording || _recordingStartedAt == null) return Duration.zero;
    final diff = DateTime.now().difference(_recordingStartedAt!);
    return diff.isNegative ? Duration.zero : diff;
  }

  /// Formatted `MM:SS` recording clock (`00:00` .. `99:59`).
  String get formattedRecordingClock {
    final totalSec = recordingElapsed.inSeconds;
    final mins = (totalSec ~/ 60).clamp(0, 99);
    final secs = totalSec % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  bool get _canCallNative =>
      _testHandler != null ||
      (Platform.isWindows && Platform.environment['FLUTTER_TEST'] != 'true');

  Future<dynamic> _invoke(
    MethodChannel channel,
    String method, [
    dynamic args,
  ]) async {
    final mock = _testHandler;
    if (mock != null) {
      return mock(channel.name, method, args);
    }
    if (!Platform.isWindows || Platform.environment['FLUTTER_TEST'] == 'true') {
      return null;
    }
    return channel.invokeMethod<dynamic>(method, args);
  }

  void init() {
    if (_initialized) return;
    _initialized = true;
    if (!Platform.isWindows || Platform.environment['FLUTTER_TEST'] == 'true') {
      return;
    }
    _recorderChannel.setMethodCallHandler((call) async {
      if (call.method == 'onRecordingStopped') {
        final map = call.arguments is Map ? call.arguments as Map : const {};
        final path = (map['path'] ?? '').toString();
        final err = (map['error'] ?? '').toString();
        final dur = (map['durationSec'] is num)
            ? (map['durationSec'] as num).toDouble()
            : 0.0;
        final bytes = (map['bytes'] is num) ? (map['bytes'] as num).toInt() : 0;
        _isRecording = false;
        _recordingBusy = false;
        _recordingStartedAt = null;
        _stopElapsedTimer();
        if (path.isNotEmpty && bytes > 0) {
          _lastSavedPath = path;
        }
        final bool savedFile = path.isNotEmpty && bytes > 0;
        _showToast(
          err.isNotEmpty
              ? '$err${savedFile && dur > 0.2 ? ' (${dur.toStringAsFixed(1)}s saved)' : ''}'
              : 'Saved ${p.basename(path)} (${dur.toStringAsFixed(1)}s)',
          isError: err.isNotEmpty && !savedFile,
          hasFolderAction: savedFile,
        );
        notifyListeners();
      }
      return null;
    });
  }

  /// Enables/disables the 1-second UI clock ticker so minimizing to tray
  /// preserves zero-wakeup idle sleep while recording continues in C++.
  void setUiClockVisible(bool visible) {
    _uiTickActive = visible;
    if (visible && _isRecording) {
      _startElapsedTimer();
    } else {
      _stopElapsedTimer();
    }
  }

  void _startElapsedTimer() {
    if (_elapsedUiTimer != null) return;
    _elapsedUiTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_isRecording) {
        _stopElapsedTimer();
        return;
      }
      notifyListeners();
    });
  }

  void _stopElapsedTimer() {
    _elapsedUiTimer?.cancel();
    _elapsedUiTimer = null;
  }

  void _showToast(
    String message, {
    bool isError = false,
    bool hasFolderAction = false,
  }) {
    _toastTimer?.cancel();
    _toastMessage = message;
    _toastIsError = isError;
    _toastHasFolderAction = hasFolderAction;
    _toastTimer = Timer(const Duration(seconds: 6), () {
      _toastMessage = '';
      _toastIsError = false;
      _toastHasFolderAction = false;
      notifyListeners();
    });
  }

  void dismissToast() {
    _toastTimer?.cancel();
    _toastTimer = null;
    if (_toastMessage.isNotEmpty) {
      _toastMessage = '';
      _toastIsError = false;
      _toastHasFolderAction = false;
      notifyListeners();
    }
  }

  /// Validates a local Windows recording directory path before passing it to
  /// native Win32 APIs (blocks UNC shares, device namespaces, NTFS ADS, `..`,
  /// control/wildcard characters, and protected OS root directories).
  static bool isSafeRecordingFolderPath(String path) {
    final trimmed = path.trim();
    if (trimmed.length < 3 || trimmed.length > 240) return false;
    // Must start with explicit drive letter root: "X:\..." or "X:/..."
    final c0 = trimmed.codeUnitAt(0);
    final isDriveLetter =
        (c0 >= 65 && c0 <= 90) || (c0 >= 97 && c0 <= 122);
    if (!isDriveLetter || trimmed[1] != ':') return false;
    if (trimmed[2] != '\\' && trimmed[2] != '/') return false;
    // Reject UNC / device paths, wildcards, control chars, NTFS ADS colons.
    if (trimmed.startsWith(r'\\') || trimmed.startsWith('//')) return false;
    for (int i = 0; i < trimmed.length; i++) {
      final code = trimmed.codeUnitAt(i);
      if (code < 0x20 ||
          code == 0x22 || // "
          code == 0x2A || // *
          code == 0x3C || // <
          code == 0x3E || // >
          code == 0x3F || // ?
          code == 0x7C) {
        return false;
      }
      if (code == 0x3A && i != 1) return false; // ':' outside drive spec
    }
    final normalized = trimmed.replaceAll('/', '\\');
    final segments = normalized.split('\\');
    for (final seg in segments) {
      if (seg == '..') return false;
    }
    // Reject protected Windows OS directories (prevents High-IL writes into OS trees).
    final lowerNorm = normalized
        .replaceAll(RegExp(r'\\+'), r'\')
        .replaceAll(RegExp(r'\\+$'), '')
        .toLowerCase();
    const envKeys = <String>[
      'SystemRoot',
      'WINDIR',
      'ProgramFiles',
      'ProgramFiles(x86)',
      'ProgramW6432',
      'ProgramData',
    ];
    for (final key in envKeys) {
      final rawRoot = Platform.environment[key];
      if (rawRoot == null || rawRoot.trim().length < 3) continue;
      final root = rawRoot
          .trim()
          .replaceAll('/', '\\')
          .replaceAll(RegExp(r'\\+'), r'\')
          .replaceAll(RegExp(r'\\+$'), '')
          .toLowerCase();
      if (lowerNorm == root || lowerNorm.startsWith('$root\\')) {
        return false;
      }
    }
    return true;
  }

  Future<String> resolveRecordingsFolder({String? customFolder}) async {
    if (customFolder != null && customFolder.trim().isNotEmpty) {
      final trimmed = customFolder.trim();
      if (isSafeRecordingFolderPath(trimmed)) {
        return trimmed;
      }
      _log.warning('Ignoring unsafe custom recording folder: $trimmed');
    }
    if (_canCallNative) {
      try {
        final nativeDir =
            await _invoke(_recorderChannel, 'getDefaultRecordingsFolder');
        if (nativeDir is String &&
            nativeDir.trim().isNotEmpty &&
            isSafeRecordingFolderPath(nativeDir.trim())) {
          return nativeDir.trim();
        }
      } catch (e) {
        _log.warning('getDefaultRecordingsFolder failed: $e');
      }
    }
    final appData = Platform.environment['APPDATA'];
    if (appData != null && appData.isNotEmpty) {
      return p.join(appData, 'ViPER4Windows', 'Recordings');
    }
    return p.join(Directory.systemTemp.path, 'ViPER4Windows Recordings');
  }

  String _buildUniqueWavPath(String folder) {
    final now = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp =
        '${now.year}${two(now.month)}${two(now.day)}_${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final baseName = 'ViPER4Windows_REC_$stamp';
    String candidate = p.join(folder, '$baseName.wav');
    if (_testHandler != null) return candidate;
    for (int i = 1; i <= 99; i++) {
      if (!File(candidate).existsSync()) return candidate;
      candidate = p.join(folder, '${baseName}_${two(i)}.wav');
    }
    return p.join(folder, '${baseName}_${now.millisecondsSinceEpoch}.wav');
  }

  Future<bool> startRecording({String? customFolder}) async {
    if (_recordingBusy || _isRecording) return false;
    _recordingBusy = true;
    notifyListeners();
    try {
      final folder = await resolveRecordingsFolder(customFolder: customFolder);
      if (!isSafeRecordingFolderPath(folder)) {
        _showToast('Invalid recording folder path', isError: true);
        return false;
      }
      // Do NOT call Directory(folder).create(recursive: true) from Dart: the
      // native Win32 channel validates reparse points and OS roots before mkdir.
      final wavPath = _buildUniqueWavPath(folder);
      final res = await _invoke(_recorderChannel, 'startRecording', {
        'outputPath': wavPath,
      });
      final ok = (res is Map && res['ok'] == true) || res == true;
      if (ok) {
        _isRecording = true;
        _recordingStartedAt = DateTime.now();
        _activeRecordingPath = wavPath;
        dismissToast();
        if (_uiTickActive) {
          _startElapsedTimer();
        }
        return true;
      }
      final errMsg = (res is Map && res['error'] != null)
          ? res['error'].toString()
          : '';
      _showToast(
        errMsg.isNotEmpty ? errMsg : 'Could not start audio capture',
        isError: true,
      );
      return false;
    } catch (e) {
      _log.warning('startRecording failed: $e');
      _showToast('Audio capture failed: $e', isError: true);
      return false;
    } finally {
      _recordingBusy = false;
      notifyListeners();
    }
  }

  Future<AudioRecordingResult?> stopRecording() async {
    if (!_isRecording || _recordingBusy) return null;
    _recordingBusy = true;
    notifyListeners();
    try {
      final res = await _invoke(_recorderChannel, 'stopRecording');
      _isRecording = false;
      _recordingStartedAt = null;
      _stopElapsedTimer();
      final map = res is Map ? res : const {};
      final path = (map['path'] ?? _activeRecordingPath).toString();
      final dur = (map['durationSec'] is num)
          ? (map['durationSec'] as num).toDouble()
          : 0.0;
      final bytes = (map['bytes'] is num) ? (map['bytes'] as num).toInt() : 0;
      final sr =
          (map['sampleRate'] is num) ? (map['sampleRate'] as num).toInt() : 0;
      final ch =
          (map['channels'] is num) ? (map['channels'] as num).toInt() : 0;
      final err = (map['error'] ?? '').toString();
      final ok = map['ok'] == true || (err.isEmpty && path.isNotEmpty);

      if (path.isNotEmpty && bytes > 0) {
        _lastSavedPath = path;
      }
      if (ok && bytes > 0) {
        final kb = bytes / 1024.0;
        final sizeStr = kb >= 1024.0
            ? '${(kb / 1024.0).toStringAsFixed(1)} MB'
            : '${math.max(1, kb.round())} KB';
        _showToast(
          'Saved ${p.basename(path)} ($sizeStr)',
          hasFolderAction: true,
        );
      } else if (err.isNotEmpty) {
        _showToast(err, isError: true);
      }
      return AudioRecordingResult(
        ok: ok,
        path: path,
        durationSec: dur,
        bytes: bytes,
        sampleRate: sr,
        channels: ch,
        error: err,
      );
    } catch (e) {
      _isRecording = false;
      _recordingStartedAt = null;
      _stopElapsedTimer();
      _log.warning('stopRecording failed: $e');
      _showToast('Stop capture error: $e', isError: true);
      return null;
    } finally {
      _recordingBusy = false;
      notifyListeners();
    }
  }

  Future<void> toggleRecording({String? customFolder}) async {
    if (_isRecording) {
      await stopRecording();
    } else {
      await startRecording(customFolder: customFolder);
    }
  }

  Future<void> stopRecordingIfActive() async {
    if (_isRecording) {
      await stopRecording();
    }
  }

  Future<bool> openLastRecordingFolder({String? customFolder}) async {
    final target = _lastSavedPath.isNotEmpty
        ? _lastSavedPath
        : await resolveRecordingsFolder(customFolder: customFolder);
    final selectFile = _lastSavedPath.isNotEmpty;
    if (!_canCallNative) return false;
    try {
      final res = await _invoke(_recorderChannel, 'openFolder', {
        'path': target,
        'selectFile': selectFile,
      });
      return res == true;
    } catch (e) {
      _log.warning('openFolder failed: $e');
      return false;
    }
  }

  void toggleMetersPaused() {
    _metersPaused = !_metersPaused;
    notifyListeners();
  }

  void setMetersPaused(bool paused) {
    if (_metersPaused == paused) return;
    _metersPaused = paused;
    notifyListeners();
  }

  static bool isSupportedTargetAudioPath(String path) {
    final ext = p.extension(path).toLowerCase();
    return ext == '.wav' || ext == '.mp3' || ext == '.flac';
  }

  Future<bool> loadTargetCurveFromPath(String filePath) async {
    if (!isSupportedTargetAudioPath(filePath)) {
      _showToast('Unsupported file (use WAV, MP3, or FLAC)', isError: true);
      notifyListeners();
      return false;
    }
    _analyzingTargetCurve = true;
    notifyListeners();
    try {
      List<double>? curve;
      if (_canCallNative) {
        try {
          final raw = await _invoke(_targetCurveChannel, 'analyzeTargetCurve', {
            'filePath': filePath,
          });
          if (raw is List && raw.length == 128) {
            curve = List<double>.generate(
              128,
              (i) => (raw[i] is num && (raw[i] as num).isFinite)
                  ? (raw[i] as num).toDouble().clamp(0.0, 4.0)
                  : 0.0,
              growable: false,
            );
          }
        } catch (e) {
          _log.warning('Native target curve decode fallback: $e');
        }
      }
      // Pure-Dart Isolate fallback for local .wav files (or unit tests)
      if (curve == null && p.extension(filePath).toLowerCase() == '.wav') {
        curve = await WavAnalyzer.analyze(filePath);
      }
      if (curve != null && curve.length == 128) {
        _targetCurve = curve;
        _targetCurveName = p.basename(filePath);
        _showToast('Target curve loaded: $_targetCurveName');
        return true;
      }
      _showToast('Failed to analyze ${p.basename(filePath)}', isError: true);
      return false;
    } finally {
      _analyzingTargetCurve = false;
      notifyListeners();
    }
  }

  void clearTargetCurve() {
    if (_targetCurve == null && _targetCurveName.isEmpty) return;
    _targetCurve = null;
    _targetCurveName = '';
    notifyListeners();
  }

  @visibleForTesting
  void setTargetCurveForTest(List<double>? curve, {String name = 'test.wav'}) {
    _targetCurve = curve;
    _targetCurveName = curve == null ? '' : name;
    notifyListeners();
  }

  @visibleForTesting
  void resetForTest({NativeMeterChannelHandler? handler}) {
    _toastTimer?.cancel();
    _toastTimer = null;
    _elapsedUiTimer?.cancel();
    _elapsedUiTimer = null;
    _uiTickActive = false;
    _testHandler = handler;
    _initialized = false;
    _isRecording = false;
    _recordingBusy = false;
    _recordingStartedAt = null;
    _activeRecordingPath = '';
    _lastSavedPath = '';
    _toastMessage = '';
    _toastIsError = false;
    _toastHasFolderAction = false;
    _metersPaused = false;
    _targetCurve = null;
    _targetCurveName = '';
    _analyzingTargetCurve = false;
    notifyListeners();
  }
}
