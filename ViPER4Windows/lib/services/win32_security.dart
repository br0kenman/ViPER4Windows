import 'dart:ffi';
import 'dart:io';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

typedef _ConvertStringSdToSdW =
    Int32 Function(
      Pointer<Utf16> sddl,
      Uint32 revision,
      Pointer<Pointer> ppSD,
      Pointer<Uint32> pSize,
    );
typedef _ConvertStringSdToSdWDart =
    int Function(
      Pointer<Utf16> sddl,
      int revision,
      Pointer<Pointer> ppSD,
      Pointer<Uint32> pSize,
    );

typedef _LocalFree = Pointer Function(Pointer hMem);
typedef _LocalFreeDart = Pointer Function(Pointer hMem);

typedef _GetFileAttributesW = Uint32 Function(Pointer<Utf16> lpFileName);
typedef _GetFileAttributesWDart = int Function(Pointer<Utf16> lpFileName);

typedef _MoveFileExW =
    Int32 Function(
      Pointer<Utf16> lpExistingFileName,
      Pointer<Utf16> lpNewFileName,
      Uint32 dwFlags,
    );
typedef _MoveFileExWDart =
    int Function(
      Pointer<Utf16> lpExistingFileName,
      Pointer<Utf16> lpNewFileName,
      int dwFlags,
    );

final class SecurityAttributes extends Struct {
  @Uint32()
  external int nLength;
  external Pointer lpSecurityDescriptor;
  @Int32()
  external int bInheritHandle;
}

// Restrict Global\ IPC sections to SYSTEM (full), Built-in Administrators, and
// LocalService/audiodg — excludes Everyone (WD) and Low-IL sandboxes.
const securitySddl = 'D:P(A;;GA;;;SY)(A;;GRGW;;;BA)(A;;GRGW;;;LS)';
const paramsSectionSddl = securitySddl;
const bulkSectionSddl = 'D:P(A;;GA;;;SY)(A;;GRGW;;;BA)(A;;GR;;;LS)';

// Windows NT Event GENERIC_MAPPING maps SYNCHRONIZE (0x00100000) to GX, not
// GR/GW. Explicitly grant SYNCHRONIZE | READ_CONTROL | EVENT_QUERY_STATE |
// EVENT_MODIFY_STATE (0x00120003) to BA and SYNCHRONIZE | READ_CONTROL |
// EVENT_QUERY_STATE (0x00120001) to LS.
const eventSddl = 'D:P(A;;GA;;;SY)(A;;0x00120003;;;BA)(A;;0x00120001;;;LS)';

// Single-instance mutex: SYSTEM + Built-in Administrators only.
const mutexSddl = 'D:P(A;;GA;;;SY)(A;;GA;;;BA)';

const int _invalidFileAttributes = 0xFFFFFFFF;
const int _fileAttributeReparsePoint = 0x0400;
const int _moveFileReplaceExisting = 0x1;
const int _moveFileWriteThrough = 0x8;

final Random _secureRand = Random.secure();

final _advapi32 = Platform.isWindows
    ? DynamicLibrary.open('advapi32.dll')
    : null;
final _kernel32 = Platform.isWindows
    ? DynamicLibrary.open('kernel32.dll')
    : null;

final _convertSddl = _advapi32
    ?.lookupFunction<_ConvertStringSdToSdW, _ConvertStringSdToSdWDart>(
      'ConvertStringSecurityDescriptorToSecurityDescriptorW',
    );

final _localFree = _kernel32?.lookupFunction<_LocalFree, _LocalFreeDart>(
  'LocalFree',
);

final _getFileAttributesW = _kernel32
    ?.lookupFunction<_GetFileAttributesW, _GetFileAttributesWDart>(
      'GetFileAttributesW',
    );

final _moveFileExW = _kernel32?.lookupFunction<_MoveFileExW, _MoveFileExWDart>(
  'MoveFileExW',
);

(Pointer<SecurityAttributes>?, Pointer?) buildSecurityAttributes({
  String sddl = securitySddl,
}) {
  final convert = _convertSddl;
  if (convert == null) return (null, null);
  final sddlPtr = sddl.toNativeUtf16();
  final ppSD = calloc<Pointer>();
  final ok = convert(sddlPtr, 1, ppSD, nullptr);
  calloc.free(sddlPtr);
  if (ok == 0) {
    calloc.free(ppSD);
    return (null, null);
  }
  final pSD = ppSD.value;
  calloc.free(ppSD);

  final sa = calloc<SecurityAttributes>();
  sa.ref.nLength = sizeOf<SecurityAttributes>();
  sa.ref.lpSecurityDescriptor = pSD;
  sa.ref.bInheritHandle = 0;
  return (sa, pSD);
}

void freeSecurityAttributes(Pointer<SecurityAttributes>? sa, Pointer? pSD) {
  if (sa != null) {
    calloc.free(sa);
  }
  if (pSD != null && _localFree != null) {
    _localFree!(pSD);
  }
}

/// Returns true if [targetPath] exists and is an NTFS junction, directory
/// symlink, or file reparse point.
bool isReparsePointPath(String targetPath) {
  if (targetPath.isEmpty) return false;
  final getAttrs = _getFileAttributesW;
  if (getAttrs != null) {
    final ptr = targetPath.toNativeUtf16();
    try {
      final attrs = getAttrs(ptr);
      if (attrs == _invalidFileAttributes) return false;
      return (attrs & _fileAttributeReparsePoint) != 0;
    } finally {
      calloc.free(ptr);
    }
  }
  return FileSystemEntity.isLinkSync(targetPath);
}

/// Walks every existing path component from [stopAtRoot] (or drive root) down
/// to [targetPath] and returns true if ANY component is a symlink or NTFS
/// junction (reparse point).
bool hasReparsePointInPath(String targetPath, {String? stopAtRoot}) {
  final normTarget = p.normalize(targetPath);
  final normRoot = stopAtRoot != null ? p.normalize(stopAtRoot) : null;
  var cur = normTarget;
  final visited = <String>{};
  while (cur.isNotEmpty && visited.add(cur)) {
    if (isReparsePointPath(cur)) return true;
    if (normRoot != null && p.equals(cur, normRoot)) break;
    final parent = p.dirname(cur);
    if (parent == cur) break;
    cur = parent;
  }
  return false;
}

/// Generates a 128-bit cryptographically random hex token for temp filenames.
String randomHexToken() {
  final buf = StringBuffer();
  for (int i = 0; i < 4; i++) {
    buf.write(_secureRand.nextInt(1 << 32).toRadixString(16).padLeft(8, '0'));
  }
  return buf.toString();
}

/// Atomically replaces [dstPath] with [srcPath] via Win32 `MoveFileExW`
/// (`MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH`), eliminating the
/// delete-before-rename data-loss window on Windows.
bool moveFileReplaceAtomic(String srcPath, String dstPath) {
  final moveFn = _moveFileExW;
  if (moveFn != null) {
    final srcPtr = srcPath.toNativeUtf16();
    final dstPtr = dstPath.toNativeUtf16();
    try {
      return moveFn(
            srcPtr,
            dstPtr,
            _moveFileReplaceExisting | _moveFileWriteThrough,
          ) !=
          0;
    } finally {
      calloc.free(srcPtr);
      calloc.free(dstPtr);
    }
  }
  File(srcPath).renameSync(dstPath);
  return true;
}
