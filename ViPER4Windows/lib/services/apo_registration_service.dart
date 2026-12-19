import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:win32/win32.dart';

class ApoEndpointInfo {
  final String id;
  final String name;
  final bool registered;

  ApoEndpointInfo({
    required this.id,
    required this.name,
    required this.registered,
  });
}

final _log = AppLogger('ApoReg');

/// Pure native Win32 Registry & Service Control Manager APO registration service.
///
/// Uses documented `advapi32.dll` APIs via `package:win32` (and native C++
/// `v4w/apo_registry` for TrustedInstaller-protected `FxProperties`) with ZERO
/// PowerShell subprocesses, ZERO temp `.ps1` droppers, ZERO `reg.exe`, and ZERO
/// `sc.exe` child launches.
class ApoRegistrationService {
  static const _nativeChannel = MethodChannel('v4w/apo_registry');
  static const String viperClsid = '{B5A2C3D4-E6F7-4A8B-9C0D-1E2F3A4B5C6D}';
  static const String _apoInterface0 = '{FD7F2B29-24D0-4B5C-B177-592C39F9CA10}';
  static const String _renderSubKey =
      r'SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render';
  static const String _runSubKey =
      r'Software\Microsoft\Windows\CurrentVersion\Run';
  static const String _runValueName = 'ViPER4Windows';

  // --- Pure Win32 Registry Helpers (x64-safe via package:win32 signed HKEYs) ---

  static int? _readDword(int rootKey, String subKey, String valueName, {int wowFlags = KEY_WOW64_64KEY}) {
    final phk = calloc<HANDLE>();
    final subKeyPtr = subKey.toNativeUtf16();
    final valNamePtr = valueName.toNativeUtf16();
    final typePtr = calloc<DWORD>();
    final dataPtr = calloc<DWORD>();
    final sizePtr = calloc<DWORD>()..value = sizeOf<DWORD>();
    try {
      if (RegOpenKeyEx(rootKey, subKeyPtr, 0, KEY_READ | wowFlags, phk) != ERROR_SUCCESS) {
        return null;
      }
      final hKey = phk.value;
      try {
        final rc = RegQueryValueEx(
          hKey,
          valNamePtr,
          nullptr,
          typePtr,
          dataPtr.cast<Uint8>(),
          sizePtr,
        );
        if (rc == ERROR_SUCCESS && typePtr.value == REG_DWORD) {
          return dataPtr.value;
        }
        return null;
      } finally {
        RegCloseKey(hKey);
      }
    } finally {
      calloc.free(phk);
      calloc.free(subKeyPtr);
      calloc.free(valNamePtr);
      calloc.free(typePtr);
      calloc.free(dataPtr);
      calloc.free(sizePtr);
    }
  }

  static String? _readString(int rootKey, String subKey, String valueName, {int wowFlags = KEY_WOW64_64KEY}) {
    final phk = calloc<HANDLE>();
    final subKeyPtr = subKey.toNativeUtf16();
    final valNamePtr = valueName.isEmpty ? nullptr : valueName.toNativeUtf16();
    final typePtr = calloc<DWORD>();
    final sizePtr = calloc<DWORD>()..value = 0;
    try {
      if (RegOpenKeyEx(rootKey, subKeyPtr, 0, KEY_READ | wowFlags, phk) != ERROR_SUCCESS) {
        return null;
      }
      final hKey = phk.value;
      try {
        final rc1 = RegQueryValueEx(hKey, valNamePtr, nullptr, typePtr, nullptr, sizePtr);
        if (rc1 != ERROR_SUCCESS || sizePtr.value == 0) return null;
        if (typePtr.value != REG_SZ && typePtr.value != REG_EXPAND_SZ) return null;
        final allocBytes = sizePtr.value + 4;
        final buf = calloc<Uint8>(allocBytes);
        try {
          sizePtr.value = allocBytes;
          final rc2 = RegQueryValueEx(hKey, valNamePtr, nullptr, typePtr, buf, sizePtr);
          if (rc2 != ERROR_SUCCESS) return null;
          return buf.cast<Utf16>().toDartString();
        } finally {
          calloc.free(buf);
        }
      } finally {
        RegCloseKey(hKey);
      }
    } finally {
      calloc.free(phk);
      calloc.free(subKeyPtr);
      if (valNamePtr != nullptr) calloc.free(valNamePtr);
      calloc.free(typePtr);
      calloc.free(sizePtr);
    }
  }

  /// Reads either a `REG_SZ` or a full `\0`-delimited `REG_MULTI_SZ` value into
  /// a list of strings (never stops early at the first null in `REG_MULTI_SZ`).
  static List<String> _readStringOrMultiSz(int rootKey, String subKey, String valueName) {
    final phk = calloc<HANDLE>();
    final subKeyPtr = subKey.toNativeUtf16();
    final valNamePtr = valueName.toNativeUtf16();
    final typePtr = calloc<DWORD>();
    final sizePtr = calloc<DWORD>()..value = 0;
    try {
      if (RegOpenKeyEx(rootKey, subKeyPtr, 0, KEY_READ | KEY_WOW64_64KEY, phk) != ERROR_SUCCESS) {
        return const [];
      }
      final hKey = phk.value;
      try {
        final rc1 = RegQueryValueEx(hKey, valNamePtr, nullptr, typePtr, nullptr, sizePtr);
        if (rc1 != ERROR_SUCCESS || sizePtr.value == 0) return const [];
        final allocBytes = sizePtr.value + 4;
        final buf = calloc<Uint8>(allocBytes);
        try {
          sizePtr.value = allocBytes;
          final rc2 = RegQueryValueEx(hKey, valNamePtr, nullptr, typePtr, buf, sizePtr);
          if (rc2 != ERROR_SUCCESS) return const [];
          if (typePtr.value == REG_SZ || typePtr.value == REG_EXPAND_SZ) {
            final s = buf.cast<Utf16>().toDartString();
            return s.isEmpty ? const [] : [s];
          }
          if (typePtr.value == REG_MULTI_SZ) {
            final units = buf.cast<Uint16>();
            final maxUnits = sizePtr.value ~/ 2;
            final out = <String>[];
            int start = 0;
            for (int i = 0; i < maxUnits; i++) {
              if (units[i] == 0) {
                if (i == start) break; // double-null terminator
                out.add(String.fromCharCodes([
                  for (int j = start; j < i; j++) units[j],
                ]));
                start = i + 1;
              }
            }
            if (start < maxUnits && units[start] != 0) {
              out.add(String.fromCharCodes([
                for (int j = start; j < maxUnits && units[j] != 0; j++) units[j],
              ]));
            }
            return out;
          }
          return const [];
        } finally {
          calloc.free(buf);
        }
      } finally {
        RegCloseKey(hKey);
      }
    } finally {
      calloc.free(phk);
      calloc.free(subKeyPtr);
      calloc.free(valNamePtr);
      calloc.free(typePtr);
      calloc.free(sizePtr);
    }
  }

  static bool _writeDword(int rootKey, String subKey, String valueName, int value) {
    final phk = calloc<HANDLE>();
    final subKeyPtr = subKey.toNativeUtf16();
    final valNamePtr = valueName.toNativeUtf16();
    final dataPtr = calloc<DWORD>()..value = value;
    try {
      final rcCreate = RegCreateKeyEx(
        rootKey,
        subKeyPtr,
        0,
        nullptr,
        REG_OPTION_NON_VOLATILE,
        KEY_WRITE | KEY_WOW64_64KEY,
        nullptr,
        phk,
        nullptr,
      );
      if (rcCreate != ERROR_SUCCESS) return false;
      final hKey = phk.value;
      try {
        return RegSetValueEx(
              hKey,
              valNamePtr,
              0,
              REG_DWORD,
              dataPtr.cast<Uint8>(),
              sizeOf<DWORD>(),
            ) ==
            ERROR_SUCCESS;
      } finally {
        RegCloseKey(hKey);
      }
    } finally {
      calloc.free(phk);
      calloc.free(subKeyPtr);
      calloc.free(valNamePtr);
      calloc.free(dataPtr);
    }
  }

  static bool _writeString(int rootKey, String subKey, String valueName, String value) {
    final phk = calloc<HANDLE>();
    final subKeyPtr = subKey.toNativeUtf16();
    final valNamePtr = valueName.isEmpty ? nullptr : valueName.toNativeUtf16();
    final valPtr = value.toNativeUtf16();
    try {
      final rcCreate = RegCreateKeyEx(
        rootKey,
        subKeyPtr,
        0,
        nullptr,
        REG_OPTION_NON_VOLATILE,
        KEY_WRITE | KEY_WOW64_64KEY,
        nullptr,
        phk,
        nullptr,
      );
      if (rcCreate != ERROR_SUCCESS) return false;
      final hKey = phk.value;
      try {
        final cbData = (value.length + 1) * 2;
        return RegSetValueEx(
              hKey,
              valNamePtr,
              0,
              REG_SZ,
              valPtr.cast<Uint8>(),
              cbData,
            ) ==
            ERROR_SUCCESS;
      } finally {
        RegCloseKey(hKey);
      }
    } finally {
      calloc.free(phk);
      calloc.free(subKeyPtr);
      if (valNamePtr != nullptr) calloc.free(valNamePtr);
      calloc.free(valPtr);
    }
  }

  static bool _deleteValue(int rootKey, String subKey, String valueName) {
    final phk = calloc<HANDLE>();
    final subKeyPtr = subKey.toNativeUtf16();
    final valNamePtr = valueName.toNativeUtf16();
    try {
      if (RegOpenKeyEx(rootKey, subKeyPtr, 0, KEY_WRITE | KEY_WOW64_64KEY, phk) != ERROR_SUCCESS) {
        return false;
      }
      final hKey = phk.value;
      try {
        final rc = RegDeleteValue(hKey, valNamePtr);
        return rc == ERROR_SUCCESS || rc == ERROR_FILE_NOT_FOUND;
      } finally {
        RegCloseKey(hKey);
      }
    } finally {
      calloc.free(phk);
      calloc.free(subKeyPtr);
      calloc.free(valNamePtr);
    }
  }

  static List<String> _enumSubKeys(int rootKey, String subKey) {
    final phk = calloc<HANDLE>();
    final subKeyPtr = subKey.toNativeUtf16();
    try {
      if (RegOpenKeyEx(rootKey, subKeyPtr, 0, KEY_READ | KEY_WOW64_64KEY, phk) != ERROR_SUCCESS) {
        return const [];
      }
      final hKey = phk.value;
      const bufChars = 256;
      final nameBuf = calloc<Uint16>(bufChars);
      final nameLen = calloc<DWORD>();
      final out = <String>[];
      try {
        for (int idx = 0; ; idx++) {
          nameLen.value = bufChars; // MUST reset before every RegEnumKeyEx call!
          final rc = RegEnumKeyEx(
            hKey,
            idx,
            nameBuf.cast<Utf16>(),
            nameLen,
            nullptr,
            nullptr,
            nullptr,
            nullptr,
          );
          if (rc == ERROR_SUCCESS) {
            out.add(nameBuf.cast<Utf16>().toDartString(length: nameLen.value));
          } else if (rc == ERROR_MORE_DATA) {
            continue;
          } else {
            break;
          }
        }
        return out;
      } finally {
        calloc.free(nameBuf);
        calloc.free(nameLen);
        RegCloseKey(hKey);
      }
    } finally {
      calloc.free(phk);
      calloc.free(subKeyPtr);
    }
  }

  // --- Public Native Win32 APO & Autostart Methods ---

  /// Checks whether ViPER4WindowsAPO.dll is registered and exists on disk
  /// using pure Win32 Registry API (replaces periodic `reg.exe` subprocesses).
  static bool isDriverRegisteredSync() {
    try {
      const clsidPath = r'SOFTWARE\Classes\CLSID\' + viperClsid + r'\InprocServer32';
      final p64 = _readString(HKEY_LOCAL_MACHINE, clsidPath, '', wowFlags: KEY_WOW64_64KEY);
      if (p64 != null && p64.isNotEmpty && File(p64).existsSync()) return true;
      final p32 = _readString(HKEY_LOCAL_MACHINE, clsidPath, '', wowFlags: KEY_WOW64_32KEY);
      if (p32 != null && p32.isNotEmpty && File(p32).existsSync()) return true;
      return false;
    } catch (_) {
      return false;
    }
  }

  /// Checks HKCU Run autostart entry natively (replaces legacy VBS Startup dropper).
  static bool isAutostartEnabledSync() {
    try {
      final val = _readString(HKEY_CURRENT_USER, _runSubKey, _runValueName);
      return val != null && val.trim().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// Configures native Windows HKCU Run autostart directly via Win32 Registry API.
  static bool setAutostartEnabledSync(bool enabled, String exePath) {
    try {
      if (enabled) {
        return _writeString(
          HKEY_CURRENT_USER,
          _runSubKey,
          _runValueName,
          '"$exePath" --autostart',
        );
      }
      return _deleteValue(HKEY_CURRENT_USER, _runSubKey, _runValueName);
    } catch (e) {
      _log.error('Autostart registry update failed: $e');
      return false;
    }
  }

  Future<void> ensureProtectedAudioDGDisabled() async {
    try {
      const audioKey = r'SOFTWARE\Microsoft\Windows\CurrentVersion\Audio';
      final cur = _readDword(HKEY_LOCAL_MACHINE, audioKey, 'DisableProtectedAudioDG');
      if (cur != 1) {
        if (_writeDword(HKEY_LOCAL_MACHINE, audioKey, 'DisableProtectedAudioDG', 1)) {
          _log.info('DisableProtectedAudioDG was reset, re-applied via Win32');
        }
      }
    } catch (e) {
      _log.warning('ensureProtectedAudioDGDisabled skipped: $e');
    }
  }

  Future<List<ApoEndpointInfo>> listRenderEndpoints() async {
    try {
      final guids = _enumSubKeys(HKEY_LOCAL_MACHINE, _renderSubKey);
      final targetLower = viperClsid.toLowerCase();
      final out = <ApoEndpointInfo>[];

      for (final guid in guids) {
        final epKey = '$_renderSubKey\\$guid';
        final state = _readDword(HKEY_LOCAL_MACHINE, epKey, 'DeviceState');
        if (state != 1) continue;

        final propKey = '$epKey\\Properties';
        final epName = _readString(
          HKEY_LOCAL_MACHINE,
          propKey,
          '{a45c254e-df1c-4efd-8020-67d146a850e0},2',
        );
        final ifaceName = _readString(
          HKEY_LOCAL_MACHINE,
          propKey,
          '{b3f8fa53-0004-438e-9003-51a46e139bfc},6',
        );
        final String displayName;
        if (epName != null && epName.isNotEmpty && ifaceName != null && ifaceName.isNotEmpty) {
          displayName = '$epName ($ifaceName)';
        } else if (epName != null && epName.isNotEmpty) {
          displayName = epName;
        } else if (ifaceName != null && ifaceName.isNotEmpty) {
          displayName = ifaceName;
        } else {
          displayName = 'Unknown';
        }

        final fxKey = '$epKey\\FxProperties';
        bool registered = false;
        const propNames = [
          '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},5',
          '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},6',
          '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},13',
          '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},14',
          '{d3993a3f-99c2-4402-b5ec-a92a0367664b},6',
          '{d3993a3f-99c2-4402-b5ec-a92a0367664b},7',
        ];
        for (final pn in propNames) {
          final vals = _readStringOrMultiSz(HKEY_LOCAL_MACHINE, fxKey, pn);
          if (vals.any((v) => v.trim().toLowerCase() == targetLower)) {
            registered = true;
            break;
          }
        }
        out.add(ApoEndpointInfo(id: guid, name: displayName, registered: registered));
      }
      return out;
    } catch (e) {
      _log.error('listRenderEndpoints failed: $e');
      return const [];
    }
  }

  Future<bool> registerOnAllEndpoints() async {
    _log.info('Registering APO metadata & all active endpoints via Win32');
    final dllPath = '${File(Platform.resolvedExecutable).parent.path}\\ViPER4WindowsAPO.dll';

    // Write APO COM & AudioEngine metadata natively (includes Audio\AudioProcessingObjects for Portable builds)
    _writeString(HKEY_LOCAL_MACHINE, r'SOFTWARE\ViPER4Windows', 'InstallDir', File(Platform.resolvedExecutable).parent.path);

    const aeKey = r'SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\' + viperClsid;
    _writeString(HKEY_LOCAL_MACHINE, aeKey, 'FriendlyName', 'ViPER4Windows Audio Effect');
    _writeString(HKEY_LOCAL_MACHINE, aeKey, 'Copyright', 'ViPER4Windows');
    _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MajorVersion', 1);
    _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MinorVersion', 0);
    _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'Flags', 15);
    _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MinInputConnections', 1);
    _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MaxInputConnections', 1);
    _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MinOutputConnections', 1);
    _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MaxOutputConnections', 1);
    _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MaxInstances', 0xFFFFFFFF);
    _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'NumAPOInterfaces', 1);
    _writeString(HKEY_LOCAL_MACHINE, aeKey, 'APOInterface0', _apoInterface0);

    const sysApoKey = r'SOFTWARE\Microsoft\Windows\CurrentVersion\Audio\AudioProcessingObjects\' + viperClsid;
    _writeDword(HKEY_LOCAL_MACHINE, sysApoKey, 'Flags', 15);
    await ensureProtectedAudioDGDisabled();

    const clsidKey = r'SOFTWARE\Classes\CLSID\' + viperClsid;
    _writeString(HKEY_LOCAL_MACHINE, clsidKey, '', 'ViPER4Windows MFX');
    _writeString(HKEY_LOCAL_MACHINE, '$clsidKey\\InprocServer32', '', dllPath);
    _writeString(HKEY_LOCAL_MACHINE, '$clsidKey\\InprocServer32', 'ThreadingModel', 'Both');

    final endpoints = await listRenderEndpoints();
    var count = 0;
    for (final ep in endpoints) {
      if (await registerOnEndpoint(ep.id, restartService: false)) {
        count++;
      }
    }
    if (count > 0) {
      await restartAudioService();
    }
    return count > 0;
  }

  Future<bool> registerOnEndpoint(
    String endpointId, {
    bool restartService = true,
  }) async {
    _log.info('Registering endpoint: $endpointId');
    try {
      final ok = await _nativeChannel.invokeMethod<bool>('registerEndpoint', {
        'endpointId': endpointId,
      });
      if (ok == true) {
        if (restartService) {
          await restartAudioService();
        }
        return true;
      }
      return false;
    } on PlatformException catch (e) {
      _log.error('registerEndpoint native failed: ${e.code} ${e.message}');
      return false;
    }
  }

  Future<bool> unregisterEndpoint(String endpointId) async {
    _log.info('Unregistering endpoint: $endpointId');
    try {
      final ok = await _nativeChannel.invokeMethod<bool>('unregisterEndpoint', {
        'endpointId': endpointId,
      });
      if (ok == true) {
        await restartAudioService();
        return true;
      }
      return false;
    } on PlatformException catch (e) {
      _log.error('unregisterEndpoint native failed: ${e.code} ${e.message}');
      return false;
    }
  }

  /// Restarts Windows Audio (`Audiosrv`) cleanly via official Win32 SCM API
  /// (`advapi32.dll`) using non-blocking async polling (zero `sc.exe`, zero `powershell`).
  Future<bool> restartAudioService() async {
    final dbName = 'ServicesActive'.toNativeUtf16();
    final svcName = 'Audiosrv'.toNativeUtf16();
    final status = calloc<SERVICE_STATUS>();
    int hScm = 0;
    int hSvc = 0;
    try {
      hScm = OpenSCManager(nullptr, dbName, SC_MANAGER_CONNECT);
      if (hScm == 0) {
        _log.warning('OpenSCManager failed (elevation required)');
        return false;
      }
      hSvc = OpenService(
        hScm,
        svcName,
        SERVICE_STOP | SERVICE_START | SERVICE_QUERY_STATUS,
      );
      if (hSvc == 0) {
        _log.warning('OpenService(Audiosrv) failed');
        return false;
      }

      // Request graceful stop and confirm SERVICE_STOPPED
      bool stopped = QueryServiceStatus(hSvc, status) != 0 &&
          status.ref.dwCurrentState == SERVICE_STOPPED;
      if (!stopped) {
        final stopOk = ControlService(hSvc, SERVICE_CONTROL_STOP, status) != 0;
        if (!stopOk) {
          stopped = QueryServiceStatus(hSvc, status) != 0 &&
              status.ref.dwCurrentState == SERVICE_STOPPED;
          if (!stopped) {
            _log.warning('ControlService(STOP Audiosrv) failed while service is still active');
            return false;
          }
        }
      }
      for (int i = 0; !stopped && i < 16; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (QueryServiceStatus(hSvc, status) != 0 &&
            status.ref.dwCurrentState == SERVICE_STOPPED) {
          stopped = true;
          break;
        }
      }
      if (!stopped) {
        _log.warning('Audiosrv did not reach SERVICE_STOPPED within timeout');
        return false;
      }
      // Give audiodg.exe a brief moment to release APO DLL handles
      await Future<void>.delayed(const Duration(milliseconds: 500));

      // Start Windows Audio service cleanly and confirm SERVICE_RUNNING
      final started = StartService(hSvc, 0, nullptr);
      if (started == 0) {
        final okState = QueryServiceStatus(hSvc, status) != 0 &&
            (status.ref.dwCurrentState == SERVICE_RUNNING ||
                status.ref.dwCurrentState == SERVICE_START_PENDING);
        if (!okState) {
          _log.warning('StartService(Audiosrv) failed');
          return false;
        }
      }
      for (int i = 0; i < 16; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 250));
        if (QueryServiceStatus(hSvc, status) != 0 &&
            status.ref.dwCurrentState == SERVICE_RUNNING) {
          return true;
        }
      }
      _log.warning('Audiosrv did not reach SERVICE_RUNNING within timeout');
      return false;
    } catch (e) {
      _log.error('restartAudioService failed: $e');
      return false;
    } finally {
      if (hSvc != 0) CloseServiceHandle(hSvc);
      if (hScm != 0) CloseServiceHandle(hScm);
      calloc.free(status);
      calloc.free(dbName);
      calloc.free(svcName);
    }
  }
}
