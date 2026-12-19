import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _OpenFileMappingW =
    IntPtr Function(
      Uint32 dwDesiredAccess,
      Int32 bInheritHandle,
      Pointer<Utf16> lpName,
    );
typedef _OpenFileMappingWDart =
    int Function(
      int dwDesiredAccess,
      int bInheritHandle,
      Pointer<Utf16> lpName,
    );

typedef _MapViewOfFile =
    Pointer Function(
      IntPtr hMap,
      Uint32 dwAccess,
      Uint32 dwOffsetHigh,
      Uint32 dwOffsetLow,
      IntPtr dwNumberOfBytes,
    );
typedef _MapViewOfFileDart =
    Pointer Function(
      int hMap,
      int dwAccess,
      int dwOffsetHigh,
      int dwOffsetLow,
      int dwNumberOfBytes,
    );

typedef _UnmapViewOfFile = Int32 Function(Pointer lpBaseAddress);
typedef _UnmapViewOfFileDart = int Function(Pointer lpBaseAddress);

typedef _CloseHandle = Int32 Function(IntPtr hObject);
typedef _CloseHandleDart = int Function(int hObject);

const _fileMapRead = 0x0004;

class LiveprogConsoleSnapshot {
  final int compileSeq;
  final int statusCode;
  final int initTimeUs;
  final int compileTimeUs;
  final String errorMsg;
  final String consoleText;

  const LiveprogConsoleSnapshot({
    required this.compileSeq,
    required this.statusCode,
    required this.initTimeUs,
    required this.compileTimeUs,
    required this.errorMsg,
    required this.consoleText,
  });

  bool get isOk => statusCode == 0;
}

/// Reads real EEL2 compiler status, `@init` timing (microseconds), error
/// messages, and `printf()` stdout directly from APO shared memory
/// (`Global\ViPER4Windows_LiveprogConsole`).
class LiveprogConsoleService {
  static const _mapName = r'Global\ViPER4Windows_LiveprogConsole';
  static const _magic = 0x56344C50; // 'V4LP'
  static const _mapSize = 32 + 512 + 16384; // 16928 bytes

  late final DynamicLibrary _kernel32;
  late final _OpenFileMappingWDart _openFileMapping;
  late final _MapViewOfFileDart _mapViewOfFile;
  late final _UnmapViewOfFileDart _unmapViewOfFile;
  late final _CloseHandleDart _closeHandle;

  int _hMap = 0;
  Pointer<Uint8>? _ptr;
  final Uint8List _buf = Uint8List(_mapSize);

  LiveprogConsoleService() {
    _kernel32 = DynamicLibrary.open('kernel32.dll');
    _openFileMapping = _kernel32
        .lookupFunction<_OpenFileMappingW, _OpenFileMappingWDart>(
          'OpenFileMappingW',
        );
    _mapViewOfFile = _kernel32
        .lookupFunction<_MapViewOfFile, _MapViewOfFileDart>('MapViewOfFile');
    _unmapViewOfFile = _kernel32
        .lookupFunction<_UnmapViewOfFile, _UnmapViewOfFileDart>(
          'UnmapViewOfFile',
        );
    _closeHandle = _kernel32.lookupFunction<_CloseHandle, _CloseHandleDart>(
      'CloseHandle',
    );
  }

  bool _tryOpen() {
    if (_ptr != null) return true;
    final namePtr = _mapName.toNativeUtf16();
    _hMap = _openFileMapping(_fileMapRead, 0, namePtr);
    malloc.free(namePtr);
    if (_hMap != 0) {
      final view = _mapViewOfFile(_hMap, _fileMapRead, 0, 0, _mapSize);
      if (view != nullptr) {
        _ptr = view.cast<Uint8>();
        return true;
      }
      _closeHandle(_hMap);
      _hMap = 0;
    }
    return false;
  }

  LiveprogConsoleSnapshot? read() {
    if (_ptr == null && !_tryOpen()) return null;
    try {
      final seqPtr = (_ptr! + 8).cast<Uint32>();
      final shmBytes = _ptr!.asTypedList(_mapSize);

      bool consistent = false;
      for (int attempt = 0; attempt < 3; attempt++) {
        final s1 = seqPtr.value;
        if ((s1 & 1) != 0) continue;
        _buf.setRange(0, _mapSize, shmBytes);
        final s2 = seqPtr.value;
        if (s1 == s2) {
          consistent = true;
          break;
        }
      }
      if (!consistent) return null;

      final bd = ByteData.sublistView(_buf);
      if (bd.getUint32(0, Endian.little) != _magic) return null;

      final compileSeq = bd.getUint32(12, Endian.little);
      if (compileSeq == 0) return null;

      final statusCode = bd.getInt32(16, Endian.little);
      final initTimeUs = bd.getUint32(20, Endian.little);
      final compileTimeUs = bd.getUint32(24, Endian.little);
      final consoleBytes = bd.getUint32(28, Endian.little).clamp(0, 16383);

      // Extract NUL-terminated errorMsg [32..544)
      int errEnd = 32;
      while (errEnd < 544 && _buf[errEnd] != 0) {
        errEnd++;
      }
      final errorMsg = utf8.decode(_buf.sublist(32, errEnd), allowMalformed: true);
      final consoleText = utf8.decode(
        _buf.sublist(544, 544 + consoleBytes),
        allowMalformed: true,
      );

      return LiveprogConsoleSnapshot(
        compileSeq: compileSeq,
        statusCode: statusCode,
        initTimeUs: initTimeUs,
        compileTimeUs: compileTimeUs,
        errorMsg: errorMsg,
        consoleText: consoleText,
      );
    } catch (_) {
      close();
      return null;
    }
  }

  void close() {
    if (_ptr != null) {
      _unmapViewOfFile(_ptr!);
      _ptr = null;
    }
    if (_hMap != 0) {
      _closeHandle(_hMap);
      _hMap = 0;
    }
  }
}
