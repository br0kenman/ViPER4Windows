import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:math' as math;

import 'package:ffi/ffi.dart'
    show StringUtf16Pointer, StringUtf8Pointer, Utf8, calloc;
import 'package:fluent_ui/fluent_ui.dart';
import 'package:win32/win32.dart'
    show
        GetMonitorInfo,
        GetProcAddress,
        LOAD_LIBRARY_SEARCH_SYSTEM32,
        LoadLibraryEx,
        MONITORINFO,
        MONITORINFOF_PRIMARY,
        MONITOR_DEFAULTTONEAREST,
        MonitorFromPoint,
        POINT,
        RECT;

/// Descriptor for one active Windows display monitor.
///
/// [workAreaPhysical] holds raw Win32 virtual-desktop physical pixels (`rcWork`).
/// [workAreaLogical] is normalized by this monitor's own [dpiScale] for UI display.
/// Cross-monitor `window_manager.setBounds()` calls MUST compute coordinates in
/// physical space and divide by the *current window's* DPR via
/// [physicalRectToWindowManagerLogical].
class DisplayMonitorInfo {
  final int index;
  final String label;
  final Rect workAreaPhysical;
  final Rect workAreaLogical;
  final double dpiScale;
  final bool isPrimary;

  const DisplayMonitorInfo({
    required this.index,
    required this.label,
    required this.workAreaPhysical,
    required this.workAreaLogical,
    this.dpiScale = 1.0,
    required this.isPrimary,
  });
}

typedef _MonitorEnumProcNative = ffi.Int32 Function(
  ffi.IntPtr hMonitor,
  ffi.IntPtr hdcMonitor,
  ffi.Pointer<RECT> lprcMonitor,
  ffi.IntPtr dwData,
);

typedef _EnumDisplayMonitorsNative = ffi.Int32 Function(
  ffi.IntPtr hdc,
  ffi.Pointer<RECT> lprcClip,
  ffi.Pointer<ffi.NativeFunction<_MonitorEnumProcNative>> lpfnEnum,
  ffi.IntPtr dwData,
);
typedef _EnumDisplayMonitorsDart = int Function(
  int hdc,
  ffi.Pointer<RECT> lprcClip,
  ffi.Pointer<ffi.NativeFunction<_MonitorEnumProcNative>> lpfnEnum,
  int dwData,
);

typedef _GetDpiForMonitorNative = ffi.Int32 Function(
  ffi.IntPtr hMonitor,
  ffi.Int32 dpiType,
  ffi.Pointer<ffi.Uint32> dpiX,
  ffi.Pointer<ffi.Uint32> dpiY,
);
typedef _GetDpiForMonitorDart = int Function(
  int hMonitor,
  int dpiType,
  ffi.Pointer<ffi.Uint32> dpiX,
  ffi.Pointer<ffi.Uint32> dpiY,
);

/// Pure Win32 multi-monitor work-area enumeration and dock repositioning math
/// (mixed-DPI aware via `GetDpiForMonitor` and `LoadLibraryExW` with
/// `LOAD_LIBRARY_SEARCH_SYSTEM32`, anchored strictly to `rcWork` so the
/// Windows taskbar is never covered).
class Win32MonitorService {
  static const int _maxEnumeratedMonitors = 64;

  static _EnumDisplayMonitorsDart? _enumDisplayMonitors;
  static bool _user32Loaded = false;
  static _GetDpiForMonitorDart? _getDpiForMonitor;
  static bool _shcoreLoaded = false;

  /// Re-entrant monitor callback storing handles into the per-call buffer
  /// passed via [dwData]: `buf[0]` is count, `buf[1..64]` are `HMONITOR`s.
  static int _enumProc(
    int hMonitor,
    int hdcMonitor,
    ffi.Pointer<RECT> lprcMonitor,
    int dwData,
  ) {
    if (hMonitor != 0 && dwData != 0) {
      final buf = ffi.Pointer<ffi.IntPtr>.fromAddress(dwData);
      final count = buf[0];
      if (count >= 0 && count < _maxEnumeratedMonitors) {
        buf[count + 1] = hMonitor;
        buf[0] = count + 1;
      }
    }
    return 1; // TRUE -> continue enumeration
  }

  /// Resolves a Win32 export strictly from `System32` via `LoadLibraryExW`
  /// (`LOAD_LIBRARY_SEARCH_SYSTEM32`), avoiding search-order DLL hijacking.
  static int _loadSystem32ProcAddress(String dllName, String procName) {
    final wDll = dllName.toNativeUtf16();
    final aProc = procName.toNativeUtf8();
    try {
      final hMod = LoadLibraryEx(wDll, 0, LOAD_LIBRARY_SEARCH_SYSTEM32);
      if (hMod == 0) return 0;
      final addr = GetProcAddress(hMod, aProc.cast<Utf8>());
      return addr.address;
    } catch (_) {
      return 0;
    } finally {
      calloc.free(wDll);
      calloc.free(aProc);
    }
  }

  static double _dpiScaleForMonitor(int hMonitor, double fallbackDpr) {
    if (!_shcoreLoaded) {
      _shcoreLoaded = true;
      final addr = _loadSystem32ProcAddress('shcore.dll', 'GetDpiForMonitor');
      if (addr != 0) {
        _getDpiForMonitor =
            ffi.Pointer<ffi.NativeFunction<_GetDpiForMonitorNative>>.fromAddress(
          addr,
        ).asFunction<_GetDpiForMonitorDart>();
      }
    }
    final fn = _getDpiForMonitor;
    if (fn == null || hMonitor == 0) return fallbackDpr;
    final dpiX = calloc<ffi.Uint32>();
    final dpiY = calloc<ffi.Uint32>();
    try {
      // MDT_EFFECTIVE_DPI = 0
      final hr = fn(hMonitor, 0, dpiX, dpiY);
      if (hr == 0 && dpiX.value >= 72 && dpiX.value <= 480) {
        return dpiX.value / 96.0;
      }
      return fallbackDpr;
    } catch (_) {
      return fallbackDpr;
    } finally {
      calloc.free(dpiX);
      calloc.free(dpiY);
    }
  }

  static double _sanitizeDpr(double dpr) =>
      (dpr.isFinite && dpr >= 0.5 && dpr <= 6.0) ? dpr : 1.0;

  /// Enumerates all active Windows display monitors with both raw physical
  /// `rcWork` rects and per-monitor logical rects.
  static List<DisplayMonitorInfo> enumerateMonitors({
    double fallbackDpr = 1.0,
  }) {
    final safeFallback = _sanitizeDpr(fallbackDpr);
    if (!Platform.isWindows || Platform.environment['FLUTTER_TEST'] == 'true') {
      return const [
        DisplayMonitorInfo(
          index: 1,
          label: 'Display 1 (Primary)',
          workAreaPhysical: Rect.fromLTWH(0, 0, 1920, 1040),
          workAreaLogical: Rect.fromLTWH(0, 0, 1920, 1040),
          dpiScale: 1.0,
          isPrimary: true,
        ),
      ];
    }

    if (!_user32Loaded) {
      _user32Loaded = true;
      final addr =
          _loadSystem32ProcAddress('user32.dll', 'EnumDisplayMonitors');
      if (addr != 0) {
        _enumDisplayMonitors =
            ffi.Pointer<ffi.NativeFunction<_EnumDisplayMonitorsNative>>
                .fromAddress(addr)
                .asFunction<_EnumDisplayMonitorsDart>();
      }
    }

    final handlesBuf = calloc<ffi.IntPtr>(_maxEnumeratedMonitors + 1);
    final mi = calloc<MONITORINFO>();
    final monitors = <DisplayMonitorInfo>[];
    try {
      handlesBuf[0] = 0;
      final enumFn = _enumDisplayMonitors;
      if (enumFn != null) {
        final cb =
            ffi.Pointer.fromFunction<_MonitorEnumProcNative>(_enumProc, 0);
        try {
          enumFn(0, ffi.nullptr, cb, handlesBuf.address);
        } catch (_) {
          handlesBuf[0] = 0;
        }
      }

      final count = handlesBuf[0].clamp(0, _maxEnumeratedMonitors);
      for (int i = 0; i < count; i++) {
        final hMon = handlesBuf[i + 1];
        if (hMon == 0) continue;
        mi.ref.cbSize = ffi.sizeOf<MONITORINFO>();
        if (GetMonitorInfo(hMon, mi) == 0) continue;
        final dpr = _sanitizeDpr(_dpiScaleForMonitor(hMon, safeFallback));
        final rc = mi.ref.rcWork;
        final isPrimary = (mi.ref.dwFlags & MONITORINFOF_PRIMARY) != 0;
        final physRect = Rect.fromLTRB(
          rc.left.toDouble(),
          rc.top.toDouble(),
          rc.right.toDouble(),
          rc.bottom.toDouble(),
        );
        if (physRect.width <= 0 || physRect.height <= 0) continue;
        final logRect = Rect.fromLTRB(
          physRect.left / dpr,
          physRect.top / dpr,
          physRect.right / dpr,
          physRect.bottom / dpr,
        );
        final idx = monitors.length + 1;
        monitors.add(
          DisplayMonitorInfo(
            index: idx,
            label: isPrimary
                ? 'Display $idx (Primary)'
                : 'Display $idx (${logRect.width.round()}x${logRect.height.round()})',
            workAreaPhysical: physRect,
            workAreaLogical: logRect,
            dpiScale: dpr,
            isPrimary: isPrimary,
          ),
        );
      }
    } finally {
      calloc.free(mi);
      calloc.free(handlesBuf);
    }
    return monitors;
  }

  /// Returns raw physical `rcWork` (virtual-desktop pixels) for the monitor
  /// containing [windowBoundsLogical] (interpreted using [windowDpr]).
  static Rect? workAreaPhysicalForWindow(
    Rect windowBoundsLogical, {
    double windowDpr = 1.0,
  }) {
    final safeDpr = _sanitizeDpr(windowDpr);
    if (!Platform.isWindows || Platform.environment['FLUTTER_TEST'] == 'true') {
      return null;
    }
    if (!windowBoundsLogical.left.isFinite ||
        !windowBoundsLogical.top.isFinite ||
        !windowBoundsLogical.width.isFinite ||
        !windowBoundsLogical.height.isFinite) {
      return null;
    }
    final pt = calloc<POINT>();
    final mi = calloc<MONITORINFO>();
    try {
      pt.ref.x = (windowBoundsLogical.center.dx * safeDpr).round();
      pt.ref.y = (windowBoundsLogical.center.dy * safeDpr).round();
      final hMon = MonitorFromPoint(pt.ref, MONITOR_DEFAULTTONEAREST);
      if (hMon == 0) return null;
      mi.ref.cbSize = ffi.sizeOf<MONITORINFO>();
      if (GetMonitorInfo(hMon, mi) == 0) return null;
      final rc = mi.ref.rcWork;
      final phys = Rect.fromLTRB(
        rc.left.toDouble(),
        rc.top.toDouble(),
        rc.right.toDouble(),
        rc.bottom.toDouble(),
      );
      return (phys.width > 0 && phys.height > 0) ? phys : null;
    } catch (_) {
      return null;
    } finally {
      calloc.free(pt);
      calloc.free(mi);
    }
  }

  /// Returns the monitor `rcWork` converted into `window_manager`'s logical
  /// coordinate space (divided strictly by [fallbackDpr], the *current window's*
  /// DPR, so `windowManager.setBounds()` round-trips without mixed-DPI drift).
  static Rect? workAreaForWindow(
    Rect windowBounds, {
    double fallbackDpr = 1.0,
  }) {
    final safeDpr = _sanitizeDpr(fallbackDpr);
    final phys = workAreaPhysicalForWindow(windowBounds, windowDpr: safeDpr);
    if (phys == null) return null;
    return physicalRectToWindowManagerLogical(phys, currentWindowDpr: safeDpr);
  }

  /// Converts a raw physical Win32 virtual-desktop [physicalRect] into the
  /// logical coordinates expected by `window_manager.setBounds()`, which scales
  /// all four fields by [currentWindowDpr] (`GetDpiForWindow(hwnd) / 96.0`).
  static Rect physicalRectToWindowManagerLogical(
    Rect physicalRect, {
    required double currentWindowDpr,
  }) {
    final dpr = _sanitizeDpr(currentWindowDpr);
    return Rect.fromLTRB(
      physicalRect.left / dpr,
      physicalRect.top / dpr,
      physicalRect.right / dpr,
      physicalRect.bottom / dpr,
    );
  }

  /// Pure geometry helper: anchors [windowSize] to top or bottom edge of
  /// [workArea] (works in either logical or physical coordinates consistently).
  static Rect computeEdgePosition({
    required Rect workArea,
    required Size windowSize,
    required bool bottomEdge,
    double? currentLeft,
    double minWidth = 320.0,
    double minHeight = 118.0,
  }) {
    final safeW = windowSize.width.isFinite ? windowSize.width : minWidth;
    final safeH = windowSize.height.isFinite ? windowSize.height : minHeight;
    final double w = math.min(
      math.max(minWidth, safeW),
      math.max(minWidth, workArea.width),
    );
    final double h = math.min(
      math.max(minHeight, safeH),
      math.max(minHeight, workArea.height),
    );
    final double maxLeft = math.max(workArea.left, workArea.right - w);
    final double left = (currentLeft != null && currentLeft.isFinite)
        ? currentLeft.clamp(workArea.left, maxLeft).toDouble()
        : (workArea.left + (workArea.width - w) * 0.5)
            .clamp(workArea.left, maxLeft)
            .toDouble();
    final double top = bottomEdge
        ? math.max(workArea.top, workArea.bottom - h)
        : workArea.top;
    return Rect.fromLTWH(left, top, w, h);
  }

  /// Computes target bounds in **physical virtual-desktop pixels** on
  /// [targetMonitor] (or current [workAreaPhysical]), then converts into
  /// `window_manager.setBounds()` logical units using [currentWindowDpr].
  ///
  /// Safe across mixed-DPI monitors (e.g., 4K@150% + 1080p@100%) and negative
  /// left/top secondary display coordinates.
  static Rect computeCrossMonitorEdgeBoundsLogical({
    required Rect targetWorkAreaPhysical,
    required double targetMonitorDpr,
    required Size desiredLogicalSize,
    required double currentWindowDpr,
    required bool bottomEdge,
    double? currentPhysicalLeft,
  }) {
    final tDpr = _sanitizeDpr(targetMonitorDpr);
    final cDpr = _sanitizeDpr(currentWindowDpr);
    final physSize = Size(
      (desiredLogicalSize.width.isFinite ? desiredLogicalSize.width : 640.0) *
          tDpr,
      (desiredLogicalSize.height.isFinite ? desiredLogicalSize.height : 148.0) *
          tDpr,
    );
    final physTarget = computeEdgePosition(
      workArea: targetWorkAreaPhysical,
      windowSize: physSize,
      bottomEdge: bottomEdge,
      currentLeft: currentPhysicalLeft,
      minWidth: 320.0 * tDpr,
      minHeight: 118.0 * tDpr,
    );
    return physicalRectToWindowManagerLogical(
      physTarget,
      currentWindowDpr: cDpr,
    );
  }

  /// Pure geometry helper: expands a compact Pop-Out Dock vertically to host the
  /// Settings Drawer. When anchored near the bottom of [workArea], shifts `top`
  /// UPWARD so the expanded dock never clips beneath the taskbar.
  static Rect computeDrawerExpandedBounds({
    required Rect currentBounds,
    required Rect workArea,
    required double drawerExtraHeight,
  }) {
    final double safeW =
        currentBounds.width.isFinite ? currentBounds.width : 640.0;
    final double safeH =
        currentBounds.height.isFinite ? currentBounds.height : 148.0;
    final double safeLeft =
        currentBounds.left.isFinite ? currentBounds.left : workArea.left;
    final double safeTop =
        currentBounds.top.isFinite ? currentBounds.top : workArea.top;
    final double safeExtra =
        (drawerExtraHeight.isFinite && drawerExtraHeight > 0)
            ? drawerExtraHeight
            : 210.0;

    final double maxH = math.max(180.0, workArea.height - 16.0);
    final double minH = math.min(math.max(118.0, safeH), maxH);
    final double targetH = (safeH + safeExtra).clamp(minH, maxH).toDouble();
    final double maxW = math.max(320.0, workArea.width);
    final double targetW = math.min(math.max(safeW, 640.0), maxW);
    final double maxLeft = math.max(workArea.left, workArea.right - targetW);
    final double left = safeLeft.clamp(workArea.left, maxLeft).toDouble();

    double top = safeTop;
    if (top + targetH > workArea.bottom) {
      top = math.max(workArea.top, workArea.bottom - targetH);
    } else if (top < workArea.top) {
      top = workArea.top;
    }
    return Rect.fromLTWH(left, top, targetW, targetH);
  }
}
