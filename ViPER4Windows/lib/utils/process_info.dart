import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

/// PROCESS_MEMORY_COUNTERS_EX2 (96 bytes on x64 Windows 11 22H2+).
/// Exposes `PrivateWorkingSetSize`: the exact metric Windows Task Manager
/// displays in the "Memory" column!
final class ProcessMemoryCountersEx2 extends Struct {
  @Uint32()
  external int cb;

  @Uint32()
  external int pageFaultCount;

  @Uint64()
  external int peakWorkingSetSize;

  @Uint64()
  external int workingSetSize;

  @Uint64()
  external int quotaPeakPagedPoolUsage;

  @Uint64()
  external int quotaPagedPoolUsage;

  @Uint64()
  external int quotaPeakNonPagedPoolUsage;

  @Uint64()
  external int quotaNonPagedPoolUsage;

  @Uint64()
  external int pagefileUsage;

  @Uint64()
  external int peakPagefileUsage;

  @Uint64()
  external int privateUsage;

  @Uint64()
  external int privateWorkingSetSize;

  @Uint64()
  external int sharedCommitUsage;
}

final class _FileTime extends Struct {
  @Uint32()
  external int dwLowDateTime;

  @Uint32()
  external int dwHighDateTime;

  int get ticks100ns => (dwHighDateTime << 32) | dwLowDateTime;
}

typedef _GetProcessMemoryInfoNative =
    Int32 Function(
      IntPtr hProcess,
      Pointer<ProcessMemoryCountersEx2> ppsmemCounters,
      Uint32 cb,
    );
typedef _GetProcessMemoryInfoDart =
    int Function(
      int hProcess,
      Pointer<ProcessMemoryCountersEx2> ppsmemCounters,
      int cb,
    );

typedef _GetProcessTimesNative =
    Int32 Function(
      IntPtr hProcess,
      Pointer<_FileTime> lpCreationTime,
      Pointer<_FileTime> lpExitTime,
      Pointer<_FileTime> lpKernelTime,
      Pointer<_FileTime> lpUserTime,
    );
typedef _GetProcessTimesDart =
    int Function(
      int hProcess,
      Pointer<_FileTime> lpCreationTime,
      Pointer<_FileTime> lpExitTime,
      Pointer<_FileTime> lpKernelTime,
      Pointer<_FileTime> lpUserTime,
    );

typedef _GetSystemTimeAsFileTimeNative =
    Void Function(Pointer<_FileTime> lpSystemTimeAsFileTime);
typedef _GetSystemTimeAsFileTimeDart =
    void Function(Pointer<_FileTime> lpSystemTimeAsFileTime);

/// Reads real-time Windows process telemetry matching Windows Task Manager:
/// - Memory: `PrivateWorkingSetSize` (Win11 EX2, fallback to `PrivateUsage`).
/// - CPU %: `(deltaKernel + deltaUser) / (deltaWall * logicalCores) * 100`.
/// Caches DLL symbols statically to eliminate repeated `DynamicLibrary.open`.
class ProcessInfo {
  static bool _initialized = false;
  static _GetProcessMemoryInfoDart? _getProcessMemoryInfo;
  static _GetProcessTimesDart? _getProcessTimes;
  static _GetSystemTimeAsFileTimeDart? _getSystemTimeAsFileTime;
  static int _logicalProcessors = 1;

  static int _prevWall100ns = 0;
  static int _prevCpu100ns = 0;
  static double _lastCpuPercent = 0.0;

  // Pseudo-handle for GetCurrentProcess() on x64 Windows.
  static const int _currentProcess = -1;

  static void _ensureInit() {
    if (_initialized) return;
    _initialized = true;
    _logicalProcessors = Platform.numberOfProcessors.clamp(1, 256);

    try {
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      _getProcessTimes = kernel32
          .lookupFunction<_GetProcessTimesNative, _GetProcessTimesDart>(
            'GetProcessTimes',
          );
      _getSystemTimeAsFileTime = kernel32
          .lookupFunction<
            _GetSystemTimeAsFileTimeNative,
            _GetSystemTimeAsFileTimeDart
          >('GetSystemTimeAsFileTime');
      // K32GetProcessMemoryInfo is built into kernel32.dll on Win7+
      try {
        _getProcessMemoryInfo = kernel32
            .lookupFunction<
              _GetProcessMemoryInfoNative,
              _GetProcessMemoryInfoDart
            >('K32GetProcessMemoryInfo');
      } catch (_) {
        final psapi = DynamicLibrary.open('psapi.dll');
        _getProcessMemoryInfo = psapi
            .lookupFunction<
              _GetProcessMemoryInfoNative,
              _GetProcessMemoryInfoDart
            >('GetProcessMemoryInfo');
      }
    } catch (_) {}
  }

  /// Returns active Private Working Set in MB (matching Task Manager's Memory column).
  static double getProcessMemoryMb() {
    _ensureInit();
    final fn = _getProcessMemoryInfo;
    if (fn == null) return 0.0;

    final pmc = calloc<ProcessMemoryCountersEx2>();
    try {
      // Try EX2 (96 bytes) first for exact Task Manager PrivateWorkingSetSize.
      pmc.ref.cb = sizeOf<ProcessMemoryCountersEx2>();
      if (fn(_currentProcess, pmc, pmc.ref.cb) != 0 &&
          pmc.ref.privateWorkingSetSize > 0) {
        return pmc.ref.privateWorkingSetSize / (1024.0 * 1024.0);
      }
      // Fallback on older Windows 10 builds: EX struct (80 bytes).
      pmc.ref.cb = 80;
      if (fn(_currentProcess, pmc, 80) != 0) {
        final bytes = pmc.ref.privateUsage > 0
            ? pmc.ref.privateUsage
            : pmc.ref.workingSetSize;
        return bytes / (1024.0 * 1024.0);
      }
    } catch (_) {
    } finally {
      calloc.free(pmc);
    }
    return 0.0;
  }

  /// Returns real-time process CPU % normalized by logical core count -
  /// matching Windows Task Manager's CPU column for `ViPER4Windows.exe`.
  static double getProcessCpuPercent() {
    _ensureInit();
    final getTimes = _getProcessTimes;
    final getSysTime = _getSystemTimeAsFileTime;
    if (getTimes == null || getSysTime == null) return 0.0;

    final creation = calloc<_FileTime>();
    final exit = calloc<_FileTime>();
    final kernel = calloc<_FileTime>();
    final user = calloc<_FileTime>();
    final wall = calloc<_FileTime>();
    try {
      getSysTime(wall);
      if (getTimes(_currentProcess, creation, exit, kernel, user) != 0) {
        final wallNow = wall.ref.ticks100ns;
        final cpuNow = kernel.ref.ticks100ns + user.ref.ticks100ns;

        if (_prevWall100ns != 0) {
          final dWall = wallNow - _prevWall100ns;
          final dCpu = cpuNow - _prevCpu100ns;
          if (dWall >= 1000000) {
            // Only update when >= 100ms elapsed to avoid jitter
            final pct =
                (dCpu / (dWall * _logicalProcessors.toDouble())) * 100.0;
            _lastCpuPercent = pct.clamp(0.0, 100.0);
            _prevWall100ns = wallNow;
            _prevCpu100ns = cpuNow;
          }
        } else {
          _prevWall100ns = wallNow;
          _prevCpu100ns = cpuNow;
        }
      }
    } catch (_) {
    } finally {
      calloc.free(creation);
      calloc.free(exit);
      calloc.free(kernel);
      calloc.free(user);
      calloc.free(wall);
    }
    return _lastCpuPercent;
  }
}
