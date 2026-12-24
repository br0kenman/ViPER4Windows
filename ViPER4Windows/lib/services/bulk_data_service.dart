import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:viper4windows/services/file_logger.dart';
import 'package:viper4windows/services/win32_security.dart';

typedef _CreateFileMappingW =
    IntPtr Function(
      IntPtr hFile,
      Pointer lpAttributes,
      Uint32 flProtect,
      Uint32 dwMaxSizeHigh,
      Uint32 dwMaxSizeLow,
      Pointer<Utf16> lpName,
    );
typedef _CreateFileMappingWDart =
    int Function(
      int hFile,
      Pointer lpAttributes,
      int flProtect,
      int dwMaxSizeHigh,
      int dwMaxSizeLow,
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

typedef _CreateEventW =
    IntPtr Function(
      Pointer lpAttributes,
      Int32 bManualReset,
      Int32 bInitialState,
      Pointer<Utf16> lpName,
    );
typedef _CreateEventWDart =
    int Function(
      Pointer lpAttributes,
      int bManualReset,
      int bInitialState,
      Pointer<Utf16> lpName,
    );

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

typedef _OpenEventW =
    IntPtr Function(
      Uint32 dwDesiredAccess,
      Int32 bInheritHandle,
      Pointer<Utf16> lpName,
    );
typedef _OpenEventWDart =
    int Function(
      int dwDesiredAccess,
      int bInheritHandle,
      Pointer<Utf16> lpName,
    );

typedef _SetEvent = Int32 Function(IntPtr hEvent);
typedef _SetEventDart = int Function(int hEvent);

const _invalidHandle = -1;
const _pageReadWrite = 0x04;
const _fileMapReadWrite = 0x0006; // FILE_MAP_READ | FILE_MAP_WRITE
const _eventModifyState = 0x0002; // EVENT_MODIFY_STATE

// Must match SharedParams.h BulkData v2 constants byte-for-byte!
const _bulkMagic = 0x56345742; // 'V4WB'
const _bulkVersion = 2;
const _slotHeaderSize = 64;

const _slotDdc = 0;
const _slotConvolver = 1;
const _slotArbEq = 2;
const _slotLiveprog = 3;

const _ddcOffset = 0x000000;
const _ddcCapacity = 524288; // 512 KB
const _convOffset = 0x080000;
const _convCapacity = 6291456; // 6 MB
const _arbEqOffset = 0x680000;
const _arbEqCapacity = 524288; // 512 KB
const _liveprogOffset = 0x700000;
const _liveprogCapacity = 1048576; // 1 MB
const _bulkShmSize = 8388608; // 8 MB total

const bulkCmdDdc = 1;
const bulkCmdConvolver = 2;
const bulkCmdArbEq = 3;
const bulkCmdLiveprog = 4;

final _log = AppLogger('BulkData');

/// Metadata returned when decoding and loading a convolver IR.
class ConvolverKernelMeta {
  final int channels;
  final int frames;
  final int sampleRate;
  final double durationMs;
  final bool resampled;

  const ConvolverKernelMeta({
    required this.channels,
    required this.frames,
    required this.sampleRate,
    required this.durationMs,
    required this.resampled,
  });
}

/// Pure, isolate-transferable Convolver IR payload prepared completely off the
/// UI isolate (decode, trim, normalize, Lanczos-3 resample, NaN sanitize) with
/// ZERO logger side effects inside background isolates.
class PreparedConvolverPayload {
  final Float32List? samples;
  final int channels;
  final int frames;
  final int sampleRate;
  final int srcSampleRate;
  final bool resampled;
  final List<String> warnings;
  final String? error;

  const PreparedConvolverPayload({
    required this.samples,
    required this.channels,
    required this.frames,
    required this.sampleRate,
    required this.srcSampleRate,
    required this.resampled,
    this.warnings = const [],
    this.error,
  });

  bool get isValid => samples != null && error == null && frames >= 16;
}

/// BulkData v2: Persistent 4-Slot Lock-Free Seqlock Shared Memory (8 MB).
///
/// Each payload (DDC, Convolver, ArbEq, Liveprog) owns a dedicated persistent
/// region. Writes are single-shot, non-blocking (zero ACK timeouts!), and
/// automatically visible to all concurrent and newly created APO instances!
class BulkDataService {
  static const _shmName = r'Global\ViPER4Windows_BulkData_v2';
  static const _eventName = r'Global\ViPER4Windows_BulkDataReady_v2';

  late final DynamicLibrary _kernel32;
  late final _CreateFileMappingWDart _createFileMapping;
  late final _OpenFileMappingWDart _openFileMapping;
  late final _MapViewOfFileDart _mapViewOfFile;
  late final _UnmapViewOfFileDart _unmapViewOfFile;
  late final _CloseHandleDart _closeHandle;
  late final _CreateEventWDart _createEvent;
  late final _OpenEventWDart _openEvent;
  late final _SetEventDart _setEvent;

  int _hMap = 0;
  Pointer? _pView;
  int _hBulkEvent = 0;
  bool _loggedOpenFail = false;

  final List<int> _slotSeq = [0, 0, 0, 0];
  ConvolverKernelMeta? lastKernelMeta;
  String? lastDdcError;
  String? lastConvolverError;

  static final Uint32List _crcTable = _buildCrcTable();

  BulkDataService() {
    _kernel32 = DynamicLibrary.open('kernel32.dll');
    _createFileMapping = _kernel32
        .lookupFunction<_CreateFileMappingW, _CreateFileMappingWDart>(
          'CreateFileMappingW',
        );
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
    _createEvent = _kernel32.lookupFunction<_CreateEventW, _CreateEventWDart>(
      'CreateEventW',
    );
    _openEvent = _kernel32.lookupFunction<_OpenEventW, _OpenEventWDart>(
      'OpenEventW',
    );
    _setEvent = _kernel32.lookupFunction<_SetEvent, _SetEventDart>('SetEvent');
  }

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

  static int _crc32(Uint8List data) {
    int crc = 0xFFFFFFFF;
    for (int i = 0; i < data.length; i++) {
      crc = _crcTable[(crc ^ data[i]) & 0xFF] ^ (crc >>> 8);
    }
    return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
  }

  void open() {
    if (_pView != null && _pView != nullptr) return;

    final (saBulk, pSdBulk) = buildSecurityAttributes(sddl: bulkSectionSddl);
    final (saEvent, pSdEvent) = buildSecurityAttributes(sddl: eventSddl);

    final shmNamePtr = _shmName.toNativeUtf16();
    // Try opening existing Global\ mapping created by audiodg.exe first so
    // standard non-admin users connect seamlessly without SeCreateGlobalPrivilege.
    _hMap = _openFileMapping(_fileMapReadWrite, 0, shmNamePtr);
    if (_hMap == 0 && saBulk != null) {
      _hMap = _createFileMapping(
        _invalidHandle,
        saBulk.cast<Never>(),
        _pageReadWrite,
        0,
        _bulkShmSize,
        shmNamePtr,
      );
      if (_hMap == 0) {
        _hMap = _openFileMapping(_fileMapReadWrite, 0, shmNamePtr);
      }
    }
    calloc.free(shmNamePtr);

    if (_hMap == 0) {
      if (!_loggedOpenFail) {
        _loggedOpenFail = true;
        _log.warning(
          'Waiting for APO to create $_shmName (standard user cannot create Global\\ mapping before audio starts)',
        );
      }
      freeSecurityAttributes(saBulk, pSdBulk);
      freeSecurityAttributes(saEvent, pSdEvent);
      return;
    }

    _pView = _mapViewOfFile(_hMap, _fileMapReadWrite, 0, 0, _bulkShmSize);
    if (_pView == null || _pView == nullptr) {
      _log.error('MapViewOfFile failed for $_shmName');
      _closeHandle(_hMap);
      _hMap = 0;
      freeSecurityAttributes(saBulk, pSdBulk);
      freeSecurityAttributes(saEvent, pSdEvent);
      return;
    }

    final eventNamePtr = _eventName.toNativeUtf16();
    _hBulkEvent = _openEvent(_eventModifyState, 0, eventNamePtr);
    if (_hBulkEvent == 0 && saEvent != null) {
      _hBulkEvent = _createEvent(saEvent.cast<Never>(), 0, 0, eventNamePtr);
      if (_hBulkEvent == 0) {
        _hBulkEvent = _openEvent(_eventModifyState, 0, eventNamePtr);
      }
    }
    calloc.free(eventNamePtr);
    if (_hBulkEvent == 0) {
      _log.warning('Could not open or create $_eventName (bulk event wakeups degraded)');
    }

    freeSecurityAttributes(saBulk, pSdBulk);
    freeSecurityAttributes(saEvent, pSdEvent);
    _loggedOpenFail = false;
    _log.info('Opened BulkData v2 persistent 8 MB SHM: $_shmName');
  }

  bool _writeSlot({
    required int slotIndex,
    required int slotOffset,
    required int slotCapacity,
    required int command,
    required Uint8List payload,
    int arg1 = 0,
    int arg2 = 0,
    int arg3 = 0,
  }) {
    if (_pView == null || _pView == nullptr) {
      open();
      if (_pView == null || _pView == nullptr) return false;
    }
    final maxPayload = slotCapacity - _slotHeaderSize;
    if (payload.length > maxPayload) {
      _log.error(
        'BulkData slot $slotIndex payload too large (${payload.length} > $maxPayload bytes)',
      );
      return false;
    }

    final basePtr = _pView!.cast<Uint8>() + slotOffset;
    final seqPtr = (basePtr + 8).cast<Uint32>();
    final shmBytes = basePtr.asTypedList(slotCapacity);

    // Seqlock begin: bump to ODD sequence so readers wait/retry.
    int nextOdd = (_slotSeq[slotIndex] + 1) & 0xFFFFFFFF;
    if ((nextOdd & 1) == 0) nextOdd = (nextOdd + 1) & 0xFFFFFFFF;
    if (nextOdd == 0) nextOdd = 1;
    final nextEven = (nextOdd + 1) & 0xFFFFFFFF;
    _slotSeq[slotIndex] = nextEven;

    seqPtr.value = nextOdd;

    final crc = payload.isNotEmpty ? _crc32(payload) : 0;

    // Copy payload first using fast native typed-list block copy.
    if (payload.isNotEmpty) {
      shmBytes.setRange(
        _slotHeaderSize,
        _slotHeaderSize + payload.length,
        payload,
      );
    }

    // Write header fields (skipping writeSeq at offset 8 until final publish).
    final hdr = ByteData(_slotHeaderSize);
    hdr.setUint32(0, _bulkMagic, Endian.little);
    hdr.setUint32(4, _bulkVersion, Endian.little);
    hdr.setUint32(8, nextOdd, Endian.little);
    hdr.setUint32(12, command, Endian.little);
    hdr.setUint32(16, payload.length, Endian.little);
    hdr.setUint32(20, arg1, Endian.little);
    hdr.setUint32(24, arg2, Endian.little);
    hdr.setUint32(28, arg3, Endian.little);
    hdr.setUint32(32, crc, Endian.little);

    final hdrBytes = hdr.buffer.asUint8List();
    shmBytes.setRange(0, _slotHeaderSize, hdrBytes);

    // Seqlock commit: publish EVEN sequence last!
    seqPtr.value = nextEven;

    if (_hBulkEvent != 0) {
      _setEvent(_hBulkEvent);
    }
    return true;
  }

  // Slot 0: ViPER-DDC (.vdc file OR built-in DDCData.json string)

  /// Parses `.vdc` text and writes coefficients into persistent Slot 0.
  /// Handles UTF-8 BOM, case-insensitive `SR_<rate>:` headers (44100/48000 or
  /// any arbitrary rate like 96000), raw comma-separated biquad fallback,
  /// single-SR duplication, and corrupt NaN/`-1.#IND00` section skipping!
  bool loadDdcText(String text, {String label = 'DDC'}) {
    lastDdcError = null;
    final cleanText = text.startsWith('\uFEFF') ? text.substring(1) : text;
    if (cleanText.trim().isEmpty) {
      lastDdcError = 'DDC file "$label" is empty (0 bytes)';
      _log.warning(lastDdcError!);
      return false;
    }

    final lines = cleanText.split(RegExp(r'\r?\n'));
    final srHeaderRe = RegExp(r'^SR_(\d+)\s*:(.*)$', caseSensitive: false);
    List<double>? coeffs44100;
    List<double>? coeffs48000;
    List<double>? fallbackSrCoeffs;
    List<double>? rawFallbackCoeffs;

    for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) {
        continue;
      }
      final match = srHeaderRe.firstMatch(line);
      if (match != null) {
        final rate = int.tryParse(match.group(1)!) ?? 0;
        final parsed = _parseDdcFloatList(match.group(2)!);
        if (parsed.length >= 5) {
          if (rate == 44100) {
            coeffs44100 = parsed;
          } else if (rate == 48000) {
            coeffs48000 = parsed;
          } else {
            fallbackSrCoeffs ??= parsed;
          }
        }
      } else if (line.contains(',')) {
        final parsed = _parseDdcFloatList(line);
        final finiteCount = parsed.where((v) => v.isFinite).length;
        if (parsed.length >= 5 && finiteCount >= 5) {
          rawFallbackCoeffs ??= parsed;
        }
      }
    }

    // Fallbacks: duplicate single SR, or use alternate SR_<rate> / raw biquad line.
    if ((coeffs44100 == null || coeffs44100.isEmpty) &&
        coeffs48000 != null &&
        coeffs48000.isNotEmpty) {
      coeffs44100 = List<double>.from(coeffs48000);
    } else if ((coeffs48000 == null || coeffs48000.isEmpty) &&
        coeffs44100 != null &&
        coeffs44100.isNotEmpty) {
      coeffs48000 = List<double>.from(coeffs44100);
    } else if ((coeffs44100 == null || coeffs44100.isEmpty) &&
        (coeffs48000 == null || coeffs48000.isEmpty)) {
      final anyValid = fallbackSrCoeffs ?? rawFallbackCoeffs;
      if (anyValid != null && anyValid.isNotEmpty) {
        coeffs44100 = List<double>.from(anyValid);
        coeffs48000 = List<double>.from(anyValid);
      }
    }

    if (coeffs44100 == null ||
        coeffs48000 == null ||
        coeffs44100.isEmpty ||
        coeffs48000.isEmpty) {
      lastDdcError =
          'DDC file "$label" contains no valid SR_ biquad coefficients';
      _log.warning('DDC parse failed ($label): no valid SR_ biquad coefficients found');
      return false;
    }

    // Align section counts (5 floats per SOS section) and drop corrupt NaN sections.
    final secCount = math.min(coeffs44100.length, coeffs48000.length) ~/ 5;
    final clean44 = <double>[];
    final clean48 = <double>[];
    int skipped = 0;

    for (int s = 0; s < secCount; s++) {
      final base = s * 5;
      bool valid44 = true;
      bool valid48 = true;
      for (int k = 0; k < 5; k++) {
        if (!coeffs44100[base + k].isFinite) valid44 = false;
        if (!coeffs48000[base + k].isFinite) valid48 = false;
      }
      if (!valid44 && !valid48) {
        skipped++;
        continue;
      }
      final src44 = valid44 ? coeffs44100 : coeffs48000;
      final src48 = valid48 ? coeffs48000 : coeffs44100;
      for (int k = 0; k < 5; k++) {
        clean44.add(src44[base + k]);
        clean48.add(src48[base + k]);
      }
    }

    if (clean44.isEmpty) {
      lastDdcError = 'DDC file "$label" has only corrupt/NaN filter sections';
      _log.warning('DDC parse failed ($label): all biquad sections were corrupt/NaN');
      return false;
    }
    if (skipped > 0) {
      _log.warning('DDC ($label): skipped $skipped corrupt NaN biquad section(s)');
    }

    final floatCount = clean44.length;
    final payload = Uint8List(floatCount * 2 * 4);
    final bd = ByteData.sublistView(payload);
    var offset = 0;
    for (final f in clean44) {
      bd.setFloat32(offset, f, Endian.little);
      offset += 4;
    }
    for (final f in clean48) {
      bd.setFloat32(offset, f, Endian.little);
      offset += 4;
    }

    final ok = _writeSlot(
      slotIndex: _slotDdc,
      slotOffset: _ddcOffset,
      slotCapacity: _ddcCapacity,
      command: bulkCmdDdc,
      payload: payload,
      arg1: floatCount,
    );
    if (ok) {
      _log.info(
        'DDC written to persistent Slot 0: $label (${floatCount ~/ 5} sections)',
      );
    } else {
      lastDdcError = 'Waiting for APO driver connection to stage "$label"';
    }
    return ok;
  }

  bool loadDdcFile(Uint8List fileContent, {String label = 'DDC'}) {
    if (fileContent.isEmpty) {
      lastDdcError = 'DDC file "$label" is empty (0 bytes)';
      _log.warning(lastDdcError!);
      return false;
    }
    return loadDdcText(latin1.decode(fileContent, allowInvalid: true), label: label);
  }

  bool clearDdc() {
    final ok = _writeSlot(
      slotIndex: _slotDdc,
      slotOffset: _ddcOffset,
      slotCapacity: _ddcCapacity,
      command: bulkCmdDdc,
      payload: Uint8List(0),
      arg1: 0,
    );
    _log.info('DDC slot cleared (${ok ? "ok" : "failed"})');
    return ok;
  }

  List<double> _parseDdcFloatList(String str) {
    final parts = str.split(',');
    final result = <double>[];
    for (final raw in parts) {
      final token = raw.trim();
      if (token.isEmpty) continue;
      final v = double.tryParse(token);
      result.add(v ?? double.nan);
    }
    return result;
  }

  // Slot 1: Convolver (1/2/4-ch WAV/IRS + Lanczos-3 Resample + IR Trim/Norm)

  bool unloadConvolverKernel() {
    lastKernelMeta = null;
    final ok = _writeSlot(
      slotIndex: _slotConvolver,
      slotOffset: _convOffset,
      slotCapacity: _convCapacity,
      command: bulkCmdConvolver,
      payload: Uint8List(0),
      arg1: 0,
      arg2: 0,
    );
    _log.info('Convolver slot unloaded (${ok ? "ok" : "failed"})');
    return ok;
  }

  static const int _maxIrFileBytes = 64 * 1024 * 1024; // 64 MB safety cap

  /// Pure, logger-free Convolver IR preparation from raw bytes. Safe to run
  /// inside `Isolate.run` without touching `FileLogger.shared` or Win32 SHM.
  static PreparedConvolverPayload prepareConvolverPayload(
    Uint8List rawData,
    String fileName, {
    int targetSampleRate = 48000,
    int irOptMode = 0, // 0=Original, 1=Auto-Trim Silence, 2=Trim + Normalize Peak
  }) {
    final warnings = <String>[];
    final effectiveRate = targetSampleRate >= 8000 ? targetSampleRate : 48000;
    final decoded = _decodeImpulseToFloatStatic(
      rawData,
      fileName,
      effectiveRate,
      warnings,
    );
    if (decoded == null) {
      return PreparedConvolverPayload(
        samples: null,
        channels: 0,
        frames: 0,
        sampleRate: effectiveRate,
        srcSampleRate: 0,
        resampled: false,
        warnings: warnings,
        error: 'Convolver decode failed for "$fileName" (${rawData.length} bytes)',
      );
    }

    var (floats, channelCount, srcRate) = decoded;
    if (floats.isEmpty) {
      warnings.add('Convolver IR "$fileName" contains 0 frames');
      return PreparedConvolverPayload(
        samples: null,
        channels: channelCount,
        frames: 0,
        sampleRate: effectiveRate,
        srcSampleRate: srcRate,
        resampled: false,
        warnings: warnings,
        error: 'Convolver IR "$fileName" contains 0 frames',
      );
    }

    // Apply trim and peak normalization at native IR sample rate BEFORE
    // resampling so impulse-density gain compensation (srcRate / dstRate) is
    // never undone by post-resample peak scaling at 96/192/384 kHz!
    if (irOptMode == 1 || irOptMode == 2) {
      floats = _trimSilenceStatic(floats, channelCount);
    }
    if (irOptMode == 2) {
      floats = _normalizePeakStatic(floats);
    }

    // Enforce 6 MB slot capacity BEFORE Lanczos-3 resampling so 192/384 kHz
    // upsampling of ultra-long IRs never explodes memory or CPU!
    const maxFloats = (_convCapacity - _slotHeaderSize) ~/ 4;
    final maxDstFrames = maxFloats ~/ channelCount;

    bool wasResampled = false;
    if (srcRate > 0 && srcRate != effectiveRate) {
      final srcFrames = floats.length ~/ channelCount;
      final ratio = srcRate / effectiveRate;
      final scale = ratio > 1.0 ? 1.0 / ratio : 1.0;
      final preShiftSrc = (3 / scale).ceil().toDouble();
      final estDstFrames = ((srcFrames + 2.0 * preShiftSrc) / ratio).round();
      if (estDstFrames > maxDstFrames) {
        warnings.add(
          'Convolver IR "$fileName" exceeds 6 MB slot at $effectiveRate Hz '
          '($estDstFrames frames); clamping to $maxDstFrames frames before resampling',
        );
      }
      floats = _resampleLanczos3(
        floats,
        channelCount,
        srcRate,
        effectiveRate,
        maxDstFrames: maxDstFrames,
      );
      wasResampled = true;
    }

    if (floats.length > maxFloats) {
      final maxAligned = (maxFloats ~/ channelCount) * channelCount;
      warnings.add(
        'Convolver IR "$fileName" exceeds 6 MB slot (${floats.length} floats); clamping to $maxAligned floats',
      );
      floats = Float32List.sublistView(floats, 0, maxAligned);
    }

    final frameCount = floats.length ~/ channelCount;
    if (frameCount < 16) {
      warnings.add('Convolver IR "$fileName" too short ($frameCount frames < 16)');
      return PreparedConvolverPayload(
        samples: null,
        channels: channelCount,
        frames: frameCount,
        sampleRate: effectiveRate,
        srcSampleRate: srcRate,
        resampled: wasResampled,
        warnings: warnings,
        error: 'Convolver IR "$fileName" too short ($frameCount frames < 16)',
      );
    }

    // Repack oversized backing buffer views (e.g. 24 MB IR trimmed/clamped to 6 MB)
    // so Isolate.exit handover never pins huge unused backing memory.
    if (floats.buffer.lengthInBytes > floats.lengthInBytes * 2) {
      floats = Float32List.fromList(floats);
    }

    // Sanitize NaN/Inf in-place
    for (int i = 0; i < floats.length; i++) {
      if (!floats[i].isFinite) floats[i] = 0.0;
    }

    return PreparedConvolverPayload(
      samples: floats,
      channels: channelCount,
      frames: frameCount,
      sampleRate: effectiveRate,
      srcSampleRate: srcRate,
      resampled: wasResampled,
      warnings: warnings,
    );
  }

  /// Pure, logger-free file-reading + preparation entry point for `Isolate.run`.
  /// Reads directly inside the background isolate (zero cross-isolate byte copy!).
  static PreparedConvolverPayload prepareConvolverPayloadFromFile(
    String filePath,
    String fileName, {
    int targetSampleRate = 48000,
    int irOptMode = 0,
  }) {
    try {
      final file = File(filePath);
      if (!file.existsSync()) {
        return PreparedConvolverPayload(
          samples: null,
          channels: 0,
          frames: 0,
          sampleRate: targetSampleRate,
          srcSampleRate: 0,
          resampled: false,
          error: 'IR file not found: $fileName',
        );
      }
      final len = file.lengthSync();
      if (len <= 0) {
        return PreparedConvolverPayload(
          samples: null,
          channels: 0,
          frames: 0,
          sampleRate: targetSampleRate,
          srcSampleRate: 0,
          resampled: false,
          error: 'IR file "$fileName" is empty (0 bytes)',
        );
      }
      if (len > _maxIrFileBytes) {
        return PreparedConvolverPayload(
          samples: null,
          channels: 0,
          frames: 0,
          sampleRate: targetSampleRate,
          srcSampleRate: 0,
          resampled: false,
          error: 'IR file "$fileName" exceeds 64 MB safety limit ($len bytes)',
        );
      }
      final bytes = file.readAsBytesSync();
      return prepareConvolverPayload(
        bytes,
        fileName,
        targetSampleRate: targetSampleRate,
        irOptMode: irOptMode,
      );
    } catch (e) {
      return PreparedConvolverPayload(
        samples: null,
        channels: 0,
        frames: 0,
        sampleRate: targetSampleRate,
        srcSampleRate: 0,
        resampled: false,
        error: 'Convolver read exception ($fileName): $e',
      );
    }
  }

  /// Writes an already-prepared [PreparedConvolverPayload] to BulkData v2 Slot 1
  /// on the main isolate (fast <0.3 ms SHM write + centralized main-isolate logging).
  bool writePreparedConvolverKernel(
    PreparedConvolverPayload prepared,
    String fileName,
  ) {
    lastConvolverError = null;
    for (final w in prepared.warnings) {
      _log.warning(w);
    }
    if (!prepared.isValid || prepared.samples == null) {
      lastConvolverError =
          prepared.error ?? 'Could not decode IR "$fileName" (needs 1/2/4-ch WAV or IRS)';
      if (prepared.error != null) {
        _log.error(prepared.error!);
      }
      return false;
    }

    final floats = prepared.samples!;
    final payload = floats.buffer.asUint8List(
      floats.offsetInBytes,
      floats.lengthInBytes,
    );

    final ok = _writeSlot(
      slotIndex: _slotConvolver,
      slotOffset: _convOffset,
      slotCapacity: _convCapacity,
      command: bulkCmdConvolver,
      payload: payload,
      arg1: prepared.channels,
      arg2: prepared.frames,
      arg3: prepared.sampleRate,
    );

    if (ok) {
      lastKernelMeta = ConvolverKernelMeta(
        channels: prepared.channels,
        frames: prepared.frames,
        sampleRate: prepared.sampleRate,
        durationMs: prepared.frames * 1000.0 / prepared.sampleRate,
        resampled: prepared.resampled,
      );
      _log.info(
        'Convolver written to persistent Slot 1: "$fileName" '
        '(${prepared.channels} ch, ${prepared.frames} frames, '
        '${(prepared.frames * 1000.0 / prepared.sampleRate).toStringAsFixed(1)} ms @ ${prepared.sampleRate} Hz'
        '${prepared.resampled ? ", resampled from ${prepared.srcSampleRate} Hz" : ""})',
      );
    } else {
      lastConvolverError =
          'Waiting for APO driver connection to stage "$fileName"';
    }
    return ok;
  }

  /// Decodes WAV/IRS impulse response, optionally trims silence (`irOptMode==1`)
  /// or peak-normalizes (`irOptMode==2`), resamples via Lanczos-3 sinc to the
  /// actual APO sample rate, and writes in ONE lock-free pass to Slot 1.
  bool loadConvolverKernel(
    Uint8List rawData,
    String fileName, {
    int targetSampleRate = 48000,
    int irOptMode = 0, // 0=Original, 1=Auto-Trim Silence, 2=Trim + Normalize Peak
  }) {
    final prepared = prepareConvolverPayload(
      rawData,
      fileName,
      targetSampleRate: targetSampleRate,
      irOptMode: irOptMode,
    );
    return writePreparedConvolverKernel(prepared, fileName);
  }

  /// Auto-trim leading/trailing silence below -80 dB / -100 dB (inspired by
  /// JDSP4Linux JdspImpResToolbox checkStartEnd).
  static Float32List _trimSilenceStatic(Float32List samples, int ch) {
    final frames = samples.length ~/ ch;
    if (frames <= 64) return samples;
    const startThresh = 1e-4; // -80 dB
    const endThresh = 1e-5; // -100 dB

    int start = 0;
    while (start < frames - 16) {
      double peak = 0.0;
      for (int c = 0; c < ch; c++) {
        final a = samples[start * ch + c].abs();
        if (a > peak) peak = a;
      }
      if (peak >= startThresh) break;
      start++;
    }

    int end = frames - 1;
    while (end > start + 16) {
      double peak = 0.0;
      for (int c = 0; c < ch; c++) {
        final a = samples[end * ch + c].abs();
        if (a > peak) peak = a;
      }
      if (peak >= endThresh) break;
      end--;
    }

    if (start == 0 && end == frames - 1) return samples;
    return Float32List.sublistView(samples, start * ch, (end + 1) * ch);
  }

  static Float32List _normalizePeakStatic(Float32List samples) {
    double maxAbs = 0.0;
    for (int i = 0; i < samples.length; i++) {
      final a = samples[i].abs();
      if (a > maxAbs) maxAbs = a;
    }
    if (maxAbs < 1e-6) return samples;
    final scale = 0.95 / maxAbs;
    for (int i = 0; i < samples.length; i++) {
      samples[i] = samples[i] * scale;
    }
    return samples;
  }

  static (Float32List, int, int)? _decodeImpulseToFloatStatic(
    Uint8List data,
    String fileName,
    int targetSampleRate,
    List<String> warnings,
  ) {
    if (data.length < 16) return null;
    final isRiff =
        data[0] == 0x52 && data[1] == 0x49 && data[2] == 0x46 && data[3] == 0x46;
    final isRf64 =
        data[0] == 0x52 && data[1] == 0x46 && data[2] == 0x36 && data[3] == 0x34;
    if (isRiff || isRf64) {
      return _decodeWavToFloatStatic(data, fileName, warnings);
    }
    return _decodeRawIrsStatic(data, fileName, targetSampleRate, warnings);
  }

  /// Detects non-PCM files disguised as `.irs` (HTML downloads, plain text,
  /// MP3 with ID3 header, FLAC/OGG/ZIP/EXE) so they are cleanly rejected
  /// instead of playing white noise through the convolver!
  static bool _looksLikeNonPcmAssetStatic(Uint8List data) {
    if (data.length < 16) return true;
    // Known compressed/container magic headers: ID3, OggS, fLaC, PK.., MZ
    if ((data[0] == 0x49 && data[1] == 0x44 && data[2] == 0x33) || // ID3 (MP3)
        (data[0] == 0x4F && data[1] == 0x67 && data[2] == 0x67 && data[3] == 0x53) || // OggS
        (data[0] == 0x66 && data[1] == 0x4C && data[2] == 0x61 && data[3] == 0x43) || // fLaC
        (data[0] == 0x50 && data[1] == 0x4B && data[2] == 0x03 && data[3] == 0x04) || // ZIP
        (data[0] == 0x4D && data[1] == 0x5A)) { // MZ
      return true;
    }
    // Check if the first 128 bytes are overwhelmingly printable ASCII text/HTML
    final probeLen = math.min(128, data.length);
    int printable = 0;
    for (int i = 0; i < probeLen; i++) {
      final b = data[i];
      if ((b >= 0x20 && b <= 0x7E) || b == 0x09 || b == 0x0A || b == 0x0D) {
        printable++;
      }
    }
    return (printable * 100) ~/ probeLen >= 85;
  }

  static (Float32List, int, int)? _decodeRawIrsStatic(
    Uint8List data,
    String fileName,
    int targetSampleRate,
    List<String> warnings,
  ) {
    if (_looksLikeNonPcmAssetStatic(data)) {
      warnings.add(
        'Rejected non-WAV/non-PCM file "$fileName" (looks like HTML, text, or MP3/compressed audio)',
      );
      return null;
    }

    final bd = ByteData.sublistView(data);
    if (data.length % 8 == 0 && data.length >= 64) {
      final n = data.length ~/ 4;
      final result = Float32List(n);
      bool allReasonable = true;
      double peak = 0.0;
      for (var i = 0; i < n; i++) {
        final v = bd.getFloat32(i * 4, Endian.little);
        if (!v.isFinite || v.abs() > 16.0) {
          allReasonable = false;
          break;
        }
        if (v.abs() > peak) peak = v.abs();
        result[i] = v;
      }
      if (allReasonable && peak > 1e-6) {
        return (result, 2, targetSampleRate);
      }
    }
    if (data.length % 4 == 0 && data.length >= 64) {
      final n = data.length ~/ 4;
      final result = Float32List(n);
      bool allReasonable = true;
      double peak = 0.0;
      for (var i = 0; i < n; i++) {
        final v = bd.getFloat32(i * 4, Endian.little);
        if (!v.isFinite || v.abs() > 16.0) {
          allReasonable = false;
          break;
        }
        if (v.abs() > peak) peak = v.abs();
        result[i] = v;
      }
      if (allReasonable && peak > 1e-6) {
        return (result, 1, targetSampleRate);
      }
    }
    // Reject closed-source encrypted legacy V4A .irs blobs or all-zero files
    warnings.add(
      'Unsupported non-RIFF IR "$fileName" (${data.length} bytes; must be standard WAV/IRS PCM or float32)',
    );
    return null;
  }

  static (Float32List, int, int)? _decodeWavToFloatStatic(
    Uint8List wav,
    String fileName,
    List<String> warnings,
  ) {
    if (wav.length < 44) return null;
    final bd = ByteData.sublistView(wav);
    var audioFormat = bd.getUint16(20, Endian.little);
    var channelCount = bd.getInt16(22, Endian.little);
    var sampleRate = bd.getUint32(24, Endian.little);
    var bitsPerSample = bd.getInt16(34, Endian.little);

    var dataOffset = 12;
    while (dataOffset + 8 <= wav.length) {
      final chunkId = String.fromCharCodes(
        wav.sublist(dataOffset, dataOffset + 4),
      );
      final chunkSize = bd.getUint32(dataOffset + 4, Endian.little);
      if (chunkId == 'fmt ' && dataOffset + 8 + 16 <= wav.length) {
        audioFormat = bd.getUint16(dataOffset + 8, Endian.little);
        channelCount = bd.getInt16(dataOffset + 8 + 2, Endian.little);
        sampleRate = bd.getUint32(dataOffset + 8 + 4, Endian.little);
        bitsPerSample = bd.getInt16(dataOffset + 8 + 14, Endian.little);
        if (audioFormat == 0xFFFE &&
            chunkSize >= 40 &&
            dataOffset + 8 + 26 <= wav.length) {
          audioFormat = bd.getUint16(dataOffset + 8 + 24, Endian.little);
        }
      }
      if (chunkId == 'data') {
        if (channelCount != 1 && channelCount != 2 && channelCount != 4) {
          warnings.add(
            'Convolver needs 1/2/4-ch WAV/IRS: $fileName ($channelCount ch)',
          );
          return null;
        }
        if (bitsPerSample != 16 &&
            bitsPerSample != 24 &&
            bitsPerSample != 32) {
          warnings.add(
            'Convolver unsupported bit depth: $fileName ($bitsPerSample-bit)',
          );
          return null;
        }
        dataOffset += 8;
        final bytesPerSample = bitsPerSample ~/ 8;
        final availableBytes = wav.length - dataOffset;
        final effectiveBytes =
            chunkSize < availableBytes ? chunkSize : availableBytes;
        final sampleCount = effectiveBytes ~/ bytesPerSample;
        final result = Float32List(sampleCount);

        if (bitsPerSample == 16) {
          for (var i = 0; i < sampleCount && dataOffset + 2 <= wav.length; i++) {
            result[i] = bd.getInt16(dataOffset, Endian.little) / 32768.0;
            dataOffset += 2;
          }
        } else if (bitsPerSample == 24) {
          for (var i = 0; i < sampleCount && dataOffset + 3 <= wav.length; i++) {
            var val =
                wav[dataOffset] |
                (wav[dataOffset + 1] << 8) |
                (wav[dataOffset + 2] << 16);
            if ((val & 0x800000) != 0) val |= 0xFF000000;
            result[i] = val.toSigned(32) / 8388608.0;
            dataOffset += 3;
          }
        } else if (bitsPerSample == 32) {
          final isIeeeFloat = audioFormat == 3;
          for (var i = 0; i < sampleCount && dataOffset + 4 <= wav.length; i++) {
            result[i] = isIeeeFloat
                ? bd.getFloat32(dataOffset, Endian.little)
                : bd.getInt32(dataOffset, Endian.little) / 2147483648.0;
            dataOffset += 4;
          }
        }

        return (result, channelCount, sampleRate);
      }
      dataOffset += 8 + chunkSize;
      if (chunkSize % 2 != 0) dataOffset++;
    }
    return null;
  }

  /// Band-limited Lanczos-3 FIR impulse-response resampler: preserves exact
  /// continuous-time convolution passband gain (0 dB match across 44.1..768 kHz)
  /// with analytical impulse-density scaling min(srcRate, dstRate) / dstRate.
  static Float32List _resampleLanczos3(
    Float32List input,
    int ch,
    int srcRate,
    int dstRate, {
    int? maxDstFrames,
  }) {
    if (ch <= 0 || srcRate <= 0 || dstRate <= 0) return input;
    final srcFrames = input.length ~/ ch;
    if (srcFrames < 4) return input;
    const a = 3;
    final ratio = srcRate / dstRate;
    final scale = ratio > 1.0 ? 1.0 / ratio : 1.0; // anti-alias when downsampling
    // Analytical impulse-density normalization: min(srcRate, dstRate) / dstRate
    final norm = scale * ratio;
    final support = (a / scale).ceil();
    // Causal half-width shift (3 source samples = ~0.06 ms @ 48 kHz) so minimum-phase
    // IR peaks right at sample 0 preserve 100% of their Lanczos-3 lobe energy!
    final preShiftSrc = support.toDouble();
    final rawDstFrames = ((srcFrames + 2.0 * preShiftSrc) / ratio).round();
    final dstFrames = maxDstFrames != null && rawDstFrames > maxDstFrames
        ? maxDstFrames
        : rawDstFrames;
    if (dstFrames < 1) return input;
    final output = Float32List(dstFrames * ch);

    double sinc(double x) {
      if (x.abs() < 1e-9) return 1.0;
      final px = math.pi * x;
      return math.sin(px) / px;
    }

    for (int i = 0; i < dstFrames; i++) {
      final center = i * ratio - preShiftSrc;
      final left = (center - support).floor();
      final right = (center + support).ceil();

      final baseDst = i * ch;
      for (int j = left; j <= right; j++) {
        if (j < 0 || j >= srcFrames) continue;
        final dx = (center - j) * scale;
        if (dx.abs() >= a) continue;
        final w = sinc(dx) * sinc(dx / a);
        final baseSrc = j * ch;
        for (int c = 0; c < ch; c++) {
          output[baseDst + c] += input[baseSrc + c] * w;
        }
      }
      for (int c = 0; c < ch; c++) {
        output[baseDst + c] *= norm;
      }
    }
    return output;
  }

  // Slot 2: Arbitrary Magnitude / Graphic EQ (ArbEq)

  bool loadArbEqConfig(String configString, {bool linearPhase = false}) {
    final data = configString.isEmpty
        ? Uint8List(0)
        : Uint8List.fromList(utf8.encode(configString));

    final ok = _writeSlot(
      slotIndex: _slotArbEq,
      slotOffset: _arbEqOffset,
      slotCapacity: _arbEqCapacity,
      command: bulkCmdArbEq,
      payload: data,
      arg1: linearPhase ? 1 : 0,
    );
    if (ok) {
      _log.info(
        'ArbEq written to persistent Slot 2: ${data.length} bytes (linearPhase=$linearPhase)',
      );
    }
    return ok;
  }

  // Slot 3: Liveprog EEL2 Script

  bool loadLiveprogScript(String script) {
    final data = script.isEmpty
        ? Uint8List(0)
        : Uint8List.fromList(utf8.encode(script));

    final ok = _writeSlot(
      slotIndex: _slotLiveprog,
      slotOffset: _liveprogOffset,
      slotCapacity: _liveprogCapacity,
      command: bulkCmdLiveprog,
      payload: data,
    );
    if (ok) {
      _log.info('Liveprog script written to persistent Slot 3: ${data.length} bytes');
    }
    return ok;
  }

  void close() {
    if (_pView != null && _pView != nullptr) {
      _unmapViewOfFile(_pView!);
      _pView = null;
    }
    if (_hMap != 0) {
      _closeHandle(_hMap);
      _hMap = 0;
    }
    if (_hBulkEvent != 0) {
      _closeHandle(_hBulkEvent);
      _hBulkEvent = 0;
    }
    _log.info('Closed BulkData v2');
  }
}
