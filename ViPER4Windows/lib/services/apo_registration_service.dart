import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:win32/win32.dart';

class ApoEndpointInfo {
  final String id;
  final String name;
  final bool registered;
  final bool needsRepair;
  final bool enhancementsDisabled;
  final bool isBluetooth;
  final bool isHandsFree;
  final String? repairReason;

  const ApoEndpointInfo({
    required this.id,
    required this.name,
    required this.registered,
    this.needsRepair = false,
    this.enhancementsDisabled = false,
    this.isBluetooth = false,
    this.isHandsFree = false,
    this.repairReason,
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
  static const String modeDefault = '{C18E2F7E-933D-4965-B7D1-1EEF228D2AF3}';
  static const String modeMedia = '{4780004E-7133-41D8-8C74-660DADD2C0EE}';
  static const String modeMovie = '{B26FEB0D-EC94-477C-9494-D1AB8E753F6E}';
  static const String modeCommunications =
      '{98951333-B9CD-48B1-A0A3-FF40682D73F7}';
  static const String modeNotification =
      '{9CF2A70B-F377-403B-BD6B-360863E0355C}';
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
        if (rc1 != ERROR_SUCCESS || sizePtr.value == 0 || sizePtr.value > 65536) {
          return null;
        }
        if (typePtr.value != REG_SZ && typePtr.value != REG_EXPAND_SZ) return null;
        final allocBytes = sizePtr.value + 4;
        final buf = calloc<Uint8>(allocBytes);
        try {
          sizePtr.value = allocBytes - 2; // preserve guaranteed trailing UTF-16 NUL
          final rc2 = RegQueryValueEx(hKey, valNamePtr, nullptr, typePtr, buf, sizePtr);
          if (rc2 != ERROR_SUCCESS) return null;
          if (typePtr.value != REG_SZ && typePtr.value != REG_EXPAND_SZ) return null;
          final units = buf.cast<Uint16>();
          final maxUnits = sizePtr.value ~/ 2;
          int len = 0;
          while (len < maxUnits && units[len] != 0) {
            len++;
          }
          return buf.cast<Utf16>().toDartString(length: len);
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
        if (rc1 != ERROR_SUCCESS || sizePtr.value == 0 || sizePtr.value > 65536) {
          return const [];
        }
        if (typePtr.value != REG_SZ &&
            typePtr.value != REG_EXPAND_SZ &&
            typePtr.value != REG_MULTI_SZ) {
          return const [];
        }
        final allocBytes = sizePtr.value + 4;
        final buf = calloc<Uint8>(allocBytes);
        try {
          sizePtr.value = allocBytes - 2; // preserve guaranteed trailing UTF-16 NUL
          final rc2 = RegQueryValueEx(hKey, valNamePtr, nullptr, typePtr, buf, sizePtr);
          if (rc2 != ERROR_SUCCESS) return const [];
          final units = buf.cast<Uint16>();
          final maxUnits = sizePtr.value ~/ 2;
          if (typePtr.value == REG_SZ || typePtr.value == REG_EXPAND_SZ) {
            int len = 0;
            while (len < maxUnits && units[len] != 0) {
              len++;
            }
            if (len == 0) return const [];
            final s = buf.cast<Utf16>().toDartString(length: len);
            return s.isEmpty ? const [] : [s];
          }
          if (typePtr.value == REG_MULTI_SZ) {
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

  static const String _guidNull = '{00000000-0000-0000-0000-000000000000}';
  static final RegExp _bracedGuidRe = RegExp(
    r'^\{[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\}$',
  );
  static final RegExp _handsFreeNameRe = RegExp(
    r'hands-free|\bag audio\b|\bhfp\b',
    caseSensitive: false,
  );

  /// Whether the most recent `Audiosrv` restart succeeded (inspected by UI to
  /// warn the user when registry changes succeeded but a manual reboot is needed).
  bool lastAudioRestartSucceeded = true;

  Future<bool> ensureProtectedAudioDGDisabled() async {
    try {
      const audioKey = r'SOFTWARE\Microsoft\Windows\CurrentVersion\Audio';
      final cur = _readDword(HKEY_LOCAL_MACHINE, audioKey, 'DisableProtectedAudioDG');
      if (cur == 1) return true;
      if (_writeDword(HKEY_LOCAL_MACHINE, audioKey, 'DisableProtectedAudioDG', 1)) {
        _log.info('DisableProtectedAudioDG was reset, re-applied via Win32');
        return true;
      }
      _log.warning('Failed to write DisableProtectedAudioDG via Win32');
      return false;
    } catch (e) {
      _log.warning('ensureProtectedAudioDGDisabled failed: $e');
      return false;
    }
  }

  /// Evaluates Windows `FxProperties` health for an active audio render
  /// endpoint without touching the live registry (deterministic for unit tests).
  @visibleForTesting
  static ApoEndpointInfo evaluateEndpointHealth({
    required String id,
    required String name,
    String? enumerator,
    String? hardwareInstance,
    List<String> clsidLfx = const [],
    List<String> clsidGfx = const [],
    List<String> clsidSfx = const [],
    List<String> clsidMfx = const [],
    List<String> clsidCompositeSfx = const [],
    List<String> clsidCompositeMfx = const [],
    List<String> modesSfx = const [],
    List<String> modesMfx = const [],
    List<String> modesEfx = const [],
    String? fxAssociation,
    int? disableSysFx,
  }) {
    final targetLower = viperClsid.toLowerCase();
    final nullLower = _guidNull.toLowerCase();
    bool hasViper(List<String> list) =>
        list.any((v) => v.trim().toLowerCase() == targetLower);
    bool hasNullGuid(List<String> list) =>
        list.any((v) => v.trim().toLowerCase() == nullLower);
    bool hasNonEmpty(List<String> list) =>
        list.any((v) => v.trim().isNotEmpty);

    final enumUpper = (enumerator ?? '').toUpperCase();
    final hwUpper = (hardwareInstance ?? '').toUpperCase();
    final nameLower = name.toLowerCase();

    final isHandsFree = _handsFreeNameRe.hasMatch(name) ||
        enumUpper.contains('BTHHFENUM') ||
        hwUpper.contains('BTHHFENUM');
    final isBluetooth = isHandsFree ||
        enumUpper.startsWith('BTH') ||
        enumUpper.contains('BLUETOOTH') ||
        hwUpper.contains('BTHENUM') ||
        hwUpper.contains('BTHLE') ||
        hwUpper.contains('BLUETOOTH') ||
        nameLower.contains('bluetooth') ||
        nameLower.contains('a2dp');

    final hasMfxSingle = hasViper(clsidMfx);
    final hasMfxComp = hasViper(clsidCompositeMfx);
    final hasSfx = hasViper(clsidSfx) || hasViper(clsidCompositeSfx);
    final hasLegacy = hasViper(clsidLfx) || hasViper(clsidGfx);
    final hasCorruptedModeSlot =
        hasViper(modesSfx) || hasViper(modesMfx) || hasViper(modesEfx);

    final registered =
        hasMfxSingle || hasMfxComp || hasSfx || hasLegacy || hasCorruptedModeSlot;
    final enhancementsDisabled = disableSysFx != null && disableSysFx != 0;

    final issues = <String>[];
    if (registered) {
      if (hasCorruptedModeSlot) {
        issues.add('Corrupted processing mode slot');
      }
      if (!(hasMfxSingle || hasMfxComp)) {
        issues.add('Missing MFX slot');
      } else if (hasNonEmpty(clsidMfx) && hasNonEmpty(clsidCompositeMfx)) {
        issues.add('Conflicting single and composite MFX slots');
      }
      if (hasNullGuid(clsidCompositeMfx) || hasNullGuid(clsidMfx)) {
        issues.add('Invalid null CLSID in MFX chain');
      }
      if (hasSfx || hasLegacy) {
        issues.add('Legacy duplicate SFX/MFX slots');
      }
      final modeSet = {
        for (final m in modesMfx) m.trim().toLowerCase(),
      };
      final hasDefaultMode = modeSet.contains(modeDefault.toLowerCase());
      final hasMediaMode = modeSet.contains(modeMedia.toLowerCase());
      if (!hasDefaultMode || !hasMediaMode) {
        issues.add('Missing streaming processing modes');
      }
      final trimmedAssoc = (fxAssociation ?? '').trim();
      if (!_bracedGuidRe.hasMatch(trimmedAssoc)) {
        issues.add('Missing FX association');
      }
      if (enhancementsDisabled) {
        issues.add('Windows Audio Enhancements OFF');
      }
    }

    return ApoEndpointInfo(
      id: id,
      name: name,
      registered: registered,
      needsRepair: issues.isNotEmpty,
      enhancementsDisabled: enhancementsDisabled,
      isBluetooth: isBluetooth,
      isHandsFree: isHandsFree,
      repairReason: issues.isEmpty ? null : issues.join('; '),
    );
  }

  Future<List<ApoEndpointInfo>> listRenderEndpoints() async {
    try {
      final guids = _enumSubKeys(HKEY_LOCAL_MACHINE, _renderSubKey);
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
        final enumerator = _readString(
          HKEY_LOCAL_MACHINE,
          propKey,
          '{a45c254e-df1c-4efd-8020-67d146a850e0},24',
        );
        final hardwareInstance = _readString(
          HKEY_LOCAL_MACHINE,
          propKey,
          '{b3f8fa53-0004-438e-9003-51a46e139bfc},2',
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
        out.add(
          evaluateEndpointHealth(
            id: guid,
            name: displayName,
            enumerator: enumerator,
            hardwareInstance: hardwareInstance,
            clsidLfx: _readStringOrMultiSz(
              HKEY_LOCAL_MACHINE,
              fxKey,
              '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},1',
            ),
            clsidGfx: _readStringOrMultiSz(
              HKEY_LOCAL_MACHINE,
              fxKey,
              '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},2',
            ),
            clsidSfx: _readStringOrMultiSz(
              HKEY_LOCAL_MACHINE,
              fxKey,
              '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},5',
            ),
            clsidMfx: _readStringOrMultiSz(
              HKEY_LOCAL_MACHINE,
              fxKey,
              '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},6',
            ),
            clsidCompositeSfx: _readStringOrMultiSz(
              HKEY_LOCAL_MACHINE,
              fxKey,
              '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},13',
            ),
            clsidCompositeMfx: _readStringOrMultiSz(
              HKEY_LOCAL_MACHINE,
              fxKey,
              '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},14',
            ),
            modesSfx: _readStringOrMultiSz(
              HKEY_LOCAL_MACHINE,
              fxKey,
              '{d3993a3f-99c2-4402-b5ec-a92a0367664b},5',
            ),
            modesMfx: _readStringOrMultiSz(
              HKEY_LOCAL_MACHINE,
              fxKey,
              '{d3993a3f-99c2-4402-b5ec-a92a0367664b},6',
            ),
            modesEfx: _readStringOrMultiSz(
              HKEY_LOCAL_MACHINE,
              fxKey,
              '{d3993a3f-99c2-4402-b5ec-a92a0367664b},7',
            ),
            fxAssociation: _readString(
              HKEY_LOCAL_MACHINE,
              fxKey,
              '{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0',
            ),
            disableSysFx: _readDword(
              HKEY_LOCAL_MACHINE,
              fxKey,
              '{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5',
            ),
          ),
        );
      }
      return out;
    } catch (e) {
      _log.error('listRenderEndpoints failed: $e');
      return const [];
    }
  }

  Future<bool> _ensureApoMetadataRegistered() async {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final adjacentDll = '$exeDir\\ViPER4WindowsAPO.dll';
    const clsidKey = r'SOFTWARE\Classes\CLSID\' + viperClsid;

    String? resolvedDllPath;
    if (File(adjacentDll).existsSync()) {
      resolvedDllPath = adjacentDll;
    } else {
      // Preserve an existing valid InprocServer32 DLL path instead of
      // overwriting it with a missing path beside a dev/custom executable.
      final existing = _readString(
        HKEY_LOCAL_MACHINE,
        '$clsidKey\\InprocServer32',
        '',
      );
      if (existing != null &&
          existing.trim().isNotEmpty &&
          File(existing.trim()).existsSync()) {
        resolvedDllPath = existing.trim();
      }
    }
    if (resolvedDllPath == null) {
      _log.error('ViPER4WindowsAPO.dll not found beside executable or in CLSID registry');
      return false;
    }

    final installDir = File(resolvedDllPath).parent.path;
    const aeKey = r'SOFTWARE\Classes\AudioEngine\AudioProcessingObjects\' + viperClsid;
    const sysApoKey =
        r'SOFTWARE\Microsoft\Windows\CurrentVersion\Audio\AudioProcessingObjects\' +
            viperClsid;

    final writesOk =
        _writeString(HKEY_LOCAL_MACHINE, r'SOFTWARE\ViPER4Windows', 'InstallDir', installDir) &&
        _writeString(HKEY_LOCAL_MACHINE, aeKey, 'FriendlyName', 'ViPER4Windows Audio Effect') &&
        _writeString(HKEY_LOCAL_MACHINE, aeKey, 'Copyright', 'ViPER4Windows') &&
        _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MajorVersion', 1) &&
        _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MinorVersion', 0) &&
        _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'Flags', 15) &&
        _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MinInputConnections', 1) &&
        _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MaxInputConnections', 1) &&
        _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MinOutputConnections', 1) &&
        _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MaxOutputConnections', 1) &&
        _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'MaxInstances', 0xFFFFFFFF) &&
        _writeDword(HKEY_LOCAL_MACHINE, aeKey, 'NumAPOInterfaces', 1) &&
        _writeString(HKEY_LOCAL_MACHINE, aeKey, 'APOInterface0', _apoInterface0) &&
        _writeDword(HKEY_LOCAL_MACHINE, sysApoKey, 'Flags', 15) &&
        _writeString(HKEY_LOCAL_MACHINE, clsidKey, '', 'ViPER4Windows MFX') &&
        _writeString(HKEY_LOCAL_MACHINE, '$clsidKey\\InprocServer32', '', resolvedDllPath) &&
        _writeString(HKEY_LOCAL_MACHINE, '$clsidKey\\InprocServer32', 'ThreadingModel', 'Both');

    if (!writesOk) {
      _log.error('Failed to write APO COM / AudioEngine metadata to HKLM (elevation required)');
      return false;
    }
    return await ensureProtectedAudioDGDisabled();
  }

  Future<bool> registerOnAllEndpoints() async {
    _log.info('Registering APO metadata & all active endpoints via Win32');
    lastAudioRestartSucceeded = true;
    if (!await _ensureApoMetadataRegistered()) {
      return false;
    }

    final endpoints = await listRenderEndpoints();
    var count = 0;
    for (final ep in endpoints) {
      if (await registerOnEndpoint(
        ep.id,
        restartService: false,
        ensureMetadata: false,
      )) {
        count++;
      }
    }
    if (count > 0) {
      lastAudioRestartSucceeded = await restartAudioService();
    }
    return count > 0;
  }

  Future<bool> registerOnEndpoint(
    String endpointId, {
    bool restartService = true,
    bool ensureMetadata = true,
  }) async {
    _log.info('Registering endpoint: $endpointId');
    lastAudioRestartSucceeded = true;
    try {
      if (ensureMetadata && !await _ensureApoMetadataRegistered()) {
        return false;
      }
      final ok = await _nativeChannel.invokeMethod<bool>('registerEndpoint', {
        'endpointId': endpointId,
      });
      if (ok == true) {
        if (restartService) {
          lastAudioRestartSucceeded = await restartAudioService();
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
    lastAudioRestartSucceeded = true;
    try {
      final ok = await _nativeChannel.invokeMethod<bool>('unregisterEndpoint', {
        'endpointId': endpointId,
      });
      if (ok == true) {
        lastAudioRestartSucceeded = await restartAudioService();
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
