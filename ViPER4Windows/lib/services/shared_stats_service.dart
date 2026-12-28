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

const _fileMapReadWrite = 0x0006; // FILE_MAP_READ | FILE_MAP_WRITE

class SharedStats {
  final double inputPeakL;
  final double inputPeakR;
  final double outputPeakL;
  final double outputPeakR;
  final int cpuMicroseconds;
  final int vizCpuMicroseconds;
  final int rtLockSkipCount;
  final int blockFrames;

  // Continuous audio-rate metering (computed in C++)
  final double outputRmsL;
  final double outputRmsR;
  final double outputVuL;
  final double outputVuR;
  final double lufsMomentary;
  final double lufsShortTerm;
  final double corrOverall;
  final double corrLow;
  final double corrMid;
  final double corrHigh;
  final double energyLow;
  final double energyMid;
  final double energyHigh;

  final List<double> visualizerBandsL;
  final List<double> visualizerBandsR;
  final List<double> visualizerBandsMid;
  final List<double> visualizerBandsSide;
  final List<double> visualizerPeaksL;
  final List<double> visualizerPeaksR;
  final List<double> waveformL;
  final List<double> waveformR;

  // Continuous untriggered stereo samples for Stereometer (256 samples)
  final List<double> stereoL;
  final List<double> stereoR;

  // True 3-band Linkwitz-Riley split stereo points (128 samples each)
  final List<double> stereoLowL;
  final List<double> stereoLowR;
  final List<double> stereoMidL;
  final List<double> stereoMidR;
  final List<double> stereoHighL;
  final List<double> stereoHighR;

  // Live Wired Stream & Pipeline Telemetry [9308..9348)
  final int apoPid;
  final int apoAudioTid;
  final int streamSampleRate;
  final int streamChannels;
  final int streamMaxFrames;
  final int streamFlags;
  final double measuredFramesPerSec;
  final double deltaMeanMid;
  final double deltaMeanSide;
  final int apoRegFlags;

  // SharedStats v4 Studio Pro Telemetry [9348..9916)
  final List<double> preFxBands;
  final double truePeakDbL;
  final double truePeakDbR;
  final double truePeakGrDb;
  final double loudnessMatchGainDb;
  final double preFxLufsMomentary;
  final double signalGenCurrentHz;
  final List<double> stagePeakDb;

  bool get isStreamActive => (streamFlags & 0x01) != 0;
  bool get isInPlace => (streamFlags & 0x02) != 0;
  bool get isFloat32Mix => (streamFlags & 0x04) != 0;
  bool get isDeepBuffer => (streamFlags & 0x08) != 0;
  bool get isLowLatency => (streamFlags & 0x10) != 0;
  bool get isMasterBypass => (streamFlags & 0x20) != 0;
  bool get isStdBuffer => (streamFlags & 0x40) != 0;
  bool get isDouble64Dsp => (streamFlags & 0x80) != 0;
  bool get isSimdAvx2 => (streamFlags & 0x100) != 0;
  bool get isSimdAvx512 => (streamFlags & 0x200) != 0;
  bool get isSimdNeon => (streamFlags & 0x400) != 0;

  String get internalDspLabel {
    if (streamFlags == 0) return 'Idle';
    if (!isDouble64Dsp) return '32-bit Float';
    if (isSimdNeon) return '64-bit Double (ARM64 NEON)';
    if (isSimdAvx512) return '64-bit Double (AVX-512)';
    if (isSimdAvx2) return '64-bit Double (AVX2+FMA)';
    return '64-bit Double (SSE2)';
  }

  List<double>? _cachedBands;
  List<double>? _cachedPeaks;
  List<double>? _cachedWaveform;

  SharedStats({
    this.inputPeakL = 0,
    this.inputPeakR = 0,
    this.outputPeakL = 0,
    this.outputPeakR = 0,
    this.cpuMicroseconds = 0,
    this.vizCpuMicroseconds = 0,
    this.rtLockSkipCount = 0,
    this.blockFrames = 0,
    this.outputRmsL = 0,
    this.outputRmsR = 0,
    this.outputVuL = 0,
    this.outputVuR = 0,
    this.lufsMomentary = -70.0,
    this.lufsShortTerm = -70.0,
    this.corrOverall = 0.0,
    this.corrLow = 0.0,
    this.corrMid = 0.0,
    this.corrHigh = 0.0,
    this.energyLow = 0.0,
    this.energyMid = 0.0,
    this.energyHigh = 0.0,
    this.visualizerBandsL = const [],
    this.visualizerBandsR = const [],
    this.visualizerBandsMid = const [],
    this.visualizerBandsSide = const [],
    this.visualizerPeaksL = const [],
    this.visualizerPeaksR = const [],
    this.waveformL = const [],
    this.waveformR = const [],
    this.stereoL = const [],
    this.stereoR = const [],
    this.stereoLowL = const [],
    this.stereoLowR = const [],
    this.stereoMidL = const [],
    this.stereoMidR = const [],
    this.stereoHighL = const [],
    this.stereoHighR = const [],
    this.apoPid = 0,
    this.apoAudioTid = 0,
    this.streamSampleRate = 0,
    this.streamChannels = 0,
    this.streamMaxFrames = 0,
    this.streamFlags = 0,
    this.measuredFramesPerSec = 0.0,
    this.deltaMeanMid = 0.0,
    this.deltaMeanSide = 0.0,
    this.apoRegFlags = 0,
    this.preFxBands = const [],
    this.truePeakDbL = -96.0,
    this.truePeakDbR = -96.0,
    this.truePeakGrDb = 0.0,
    this.loudnessMatchGainDb = 0.0,
    this.preFxLufsMomentary = -70.0,
    this.signalGenCurrentHz = 0.0,
    this.stagePeakDb = const [],
  });

  List<double> get visualizerBands {
    var cached = _cachedBands;
    if (cached != null) return cached;
    final out = Float32List(128);
    final n = visualizerBandsL.length < visualizerBandsR.length
        ? visualizerBandsL.length
        : visualizerBandsR.length;
    final limit = n < 128 ? n : 128;
    for (int i = 0; i < limit; i++) {
      out[i] = (visualizerBandsL[i] + visualizerBandsR[i]) * 0.5;
    }
    return _cachedBands = out;
  }

  List<double> get visualizerPeaks {
    var cached = _cachedPeaks;
    if (cached != null) return cached;
    final out = Float32List(128);
    final n = visualizerPeaksL.length < visualizerPeaksR.length
        ? visualizerPeaksL.length
        : visualizerPeaksR.length;
    final limit = n < 128 ? n : 128;
    for (int i = 0; i < limit; i++) {
      out[i] = (visualizerPeaksL[i] + visualizerPeaksR[i]) * 0.5;
    }
    return _cachedPeaks = out;
  }

  List<double> get waveform {
    var cached = _cachedWaveform;
    if (cached != null) return cached;
    final out = Float32List(128);
    final n = waveformL.length < waveformR.length
        ? waveformL.length
        : waveformR.length;
    final limit = n < 128 ? n : 128;
    for (int i = 0; i < limit; i++) {
      out[i] = (waveformL[i] + waveformR[i]) * 0.5;
    }
    return _cachedWaveform = out;
  }
}

class SharedStatsService {
  int _handle = 0;
  Pointer<Uint8>? _rawPtr;
  SharedStats _lastGood = SharedStats();

  // Must match C++ struct ViPERSharedStats in SharedStats.h byte-for-byte!
  static const String _mapName = r'Global\ViPER4Windows_Stats_v4';
  static const int _mapSize = 9916;

  static const int _offGuiHeartbeat = 3092;
  static const int _offStatsWriteSeq = 3096;
  static const int _offBlockFrames = 3100;
  static const int _offMeteringBase = 3104; // 13 floats
  static const int _offVizCpuUs = 3156;
  static const int _offRtLockSkip = 3160;
  static const int _offBandsMid = 3164; // 128 floats
  static const int _offBandsSide = 3676; // 128 floats
  static const int _offStereoL = 4188; // 256 floats
  static const int _offStereoR = 5212; // 256 floats
  static const int _offStereoLowL = 6236; // 128 floats
  static const int _offStereoLowR = 6748;
  static const int _offStereoMidL = 7260;
  static const int _offStereoMidR = 7772;
  static const int _offStereoHighL = 8284;
  static const int _offStereoHighR = 8796;
  static const int _offApoPid = 9308;
  static const int _offApoAudioTid = 9312;
  static const int _offStreamSampleRate = 9316;
  static const int _offStreamChannels = 9320;
  static const int _offStreamMaxFrames = 9324;
  static const int _offStreamFlags = 9328;
  static const int _offMeasuredFps = 9332;
  static const int _offDeltaMeanMid = 9336;
  static const int _offDeltaMeanSide = 9340;
  static const int _offApoRegFlags = 9344;
  static const int _offPreFxBands = 9348; // 128 floats (512 bytes -> 9860)
  static const int _offTruePeakDbL = 9860;
  static const int _offTruePeakDbR = 9864;
  static const int _offTruePeakGrDb = 9868;
  static const int _offLoudnessMatchGainDb = 9872;
  static const int _offPreFxLufs = 9876;
  static const int _offSignalGenHz = 9880;
  static const int _offStagePeakDb = 9884; // 8 floats (32 bytes -> 9916)

  int _heartbeatCounter = 0;
  int _lastCommittedSeq = 0;
  final Uint8List _snapshotBuf = Uint8List(_mapSize);

  late final DynamicLibrary _kernel32;
  late final _OpenFileMappingWDart _openFileMapping;
  late final _MapViewOfFileDart _mapViewOfFile;
  late final _UnmapViewOfFileDart _unmapViewOfFile;
  late final _CloseHandleDart _closeHandle;

  SharedStatsService() {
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

  void init() {
    _tryOpen();
  }

  bool _tryOpen() {
    if (_rawPtr != null) return true;

    final namePtr = _mapName.toNativeUtf16();
    _handle = _openFileMapping(_fileMapReadWrite, 0, namePtr);
    malloc.free(namePtr);

    if (_handle != 0) {
      final ptr = _mapViewOfFile(_handle, _fileMapReadWrite, 0, 0, _mapSize);
      if (ptr != nullptr) {
        _rawPtr = ptr.cast<Uint8>();
        return true;
      } else {
        _closeHandle(_handle);
        _handle = 0;
      }
    }
    return false;
  }

  void writeHeartbeat() {
    if (_rawPtr == null) return;
    _heartbeatCounter++;
    if (_heartbeatCounter > 0x7FFFFFFF) _heartbeatCounter = 1;
    (_rawPtr! + _offGuiHeartbeat).cast<Uint32>().value =
        _heartbeatCounter;
  }

  /// Zero-copy slice over a fresh per-frame owned [Uint8List] snapshot buffer,
  /// sanitizing any non-finite floats in-place (1 bulk 9.9 KB copy per frame
  /// instead of 19 separate Float32List allocations + 2,440 ByteData loops,
  /// while keeping every returned [SharedStats] snapshot 100% immutable for
  /// phosphor trails and `identical()` checks).
  static Float32List _sliceSanitizedFloatList(
    Uint8List frameBytes,
    int byteOffset,
    int count,
  ) {
    final view = Float32List.sublistView(
      frameBytes,
      byteOffset,
      byteOffset + count * 4,
    );
    for (int i = 0; i < count; i++) {
      if (!view[i].isFinite) {
        view[i] = 0.0;
      }
    }
    return view;
  }

  SharedStats read() {
    if (_rawPtr == null) {
      if (!_tryOpen()) return SharedStats();
    }

    try {
      final seqPtr = (_rawPtr! + _offStatsWriteSeq).cast<Uint32>();
      final shmView = _rawPtr!.asTypedList(_mapSize);

      // Seqlock verification (up to 5 retries) so torn frames are never drawn.
      bool consistent = false;
      int committedSeq = 0;
      for (int attempt = 0; attempt < 5; attempt++) {
        final seq1 = seqPtr.value;
        if (seq1 == 0) return _lastGood; // Kernel-zeroed SHM before first APO commit
        if ((seq1 & 1) != 0) continue; // APO mid-write
        if (seq1 == _lastCommittedSeq) {
          return _lastGood;
        }
        _snapshotBuf.setRange(0, _mapSize, shmView);
        final seq2 = seqPtr.value;
        if (seq1 == seq2) {
          consistent = true;
          committedSeq = seq1;
          break;
        }
      }
      if (!consistent) return _lastGood;
      _lastCommittedSeq = committedSeq;

      final frameBytes = Uint8List.fromList(_snapshotBuf);
      final bd = ByteData.sublistView(frameBytes);
      double f32(int off, [double fallback = 0.0]) {
        final v = bd.getFloat32(off, Endian.little);
        return v.isFinite ? v : fallback;
      }

      final stats = SharedStats(
        inputPeakL: f32(0),
        inputPeakR: f32(4),
        outputPeakL: f32(8),
        outputPeakR: f32(12),
        cpuMicroseconds: bd.getUint32(16, Endian.little),
        visualizerBandsL: _sliceSanitizedFloatList(frameBytes, 20, 128),
        visualizerBandsR: _sliceSanitizedFloatList(frameBytes, 20 + 512, 128),
        visualizerPeaksL: _sliceSanitizedFloatList(frameBytes, 20 + 1024, 128),
        visualizerPeaksR: _sliceSanitizedFloatList(frameBytes, 20 + 1536, 128),
        waveformL: _sliceSanitizedFloatList(frameBytes, 20 + 2048, 128),
        waveformR: _sliceSanitizedFloatList(frameBytes, 20 + 2560, 128),
        blockFrames: bd.getUint32(_offBlockFrames, Endian.little),
        outputRmsL: f32(_offMeteringBase),
        outputRmsR: f32(_offMeteringBase + 4),
        outputVuL: f32(_offMeteringBase + 8),
        outputVuR: f32(_offMeteringBase + 12),
        lufsMomentary: f32(_offMeteringBase + 16, -70.0),
        lufsShortTerm: f32(_offMeteringBase + 20, -70.0),
        corrOverall: f32(_offMeteringBase + 24),
        corrLow: f32(_offMeteringBase + 28),
        corrMid: f32(_offMeteringBase + 32),
        corrHigh: f32(_offMeteringBase + 36),
        energyLow: f32(_offMeteringBase + 40),
        energyMid: f32(_offMeteringBase + 44),
        energyHigh: f32(_offMeteringBase + 48),
        vizCpuMicroseconds: bd.getUint32(_offVizCpuUs, Endian.little),
        rtLockSkipCount: bd.getUint32(_offRtLockSkip, Endian.little),
        visualizerBandsMid: _sliceSanitizedFloatList(frameBytes, _offBandsMid, 128),
        visualizerBandsSide: _sliceSanitizedFloatList(frameBytes, _offBandsSide, 128),
        stereoL: _sliceSanitizedFloatList(frameBytes, _offStereoL, 256),
        stereoR: _sliceSanitizedFloatList(frameBytes, _offStereoR, 256),
        stereoLowL: _sliceSanitizedFloatList(frameBytes, _offStereoLowL, 128),
        stereoLowR: _sliceSanitizedFloatList(frameBytes, _offStereoLowR, 128),
        stereoMidL: _sliceSanitizedFloatList(frameBytes, _offStereoMidL, 128),
        stereoMidR: _sliceSanitizedFloatList(frameBytes, _offStereoMidR, 128),
        stereoHighL: _sliceSanitizedFloatList(frameBytes, _offStereoHighL, 128),
        stereoHighR: _sliceSanitizedFloatList(frameBytes, _offStereoHighR, 128),
        apoPid: bd.getUint32(_offApoPid, Endian.little),
        apoAudioTid: bd.getUint32(_offApoAudioTid, Endian.little),
        streamSampleRate: bd.getUint32(_offStreamSampleRate, Endian.little),
        streamChannels: bd.getUint32(_offStreamChannels, Endian.little),
        streamMaxFrames: bd.getUint32(_offStreamMaxFrames, Endian.little),
        streamFlags: bd.getUint32(_offStreamFlags, Endian.little),
        measuredFramesPerSec: f32(_offMeasuredFps),
        deltaMeanMid: f32(_offDeltaMeanMid),
        deltaMeanSide: f32(_offDeltaMeanSide),
        apoRegFlags: bd.getUint32(_offApoRegFlags, Endian.little),
        preFxBands: _sliceSanitizedFloatList(frameBytes, _offPreFxBands, 128),
        truePeakDbL: f32(_offTruePeakDbL, -96.0),
        truePeakDbR: f32(_offTruePeakDbR, -96.0),
        truePeakGrDb: f32(_offTruePeakGrDb, 0.0),
        loudnessMatchGainDb: f32(_offLoudnessMatchGainDb, 0.0),
        preFxLufsMomentary: f32(_offPreFxLufs, -70.0),
        signalGenCurrentHz: f32(_offSignalGenHz, 0.0),
        stagePeakDb: _sliceSanitizedFloatList(frameBytes, _offStagePeakDb, 8),
      );
      _lastGood = stats;
      return stats;
    } catch (_) {
      if (_rawPtr != null) {
        _unmapViewOfFile(_rawPtr!);
        _rawPtr = null;
      }
      if (_handle != 0) {
        _closeHandle(_handle);
        _handle = 0;
      }
      _lastCommittedSeq = 0;
      _lastGood = SharedStats();
      return _lastGood;
    }
  }

  void dispose() {
    if (_rawPtr != null) {
      _unmapViewOfFile(_rawPtr!);
      _rawPtr = null;
    }
    if (_handle != 0) {
      _closeHandle(_handle);
      _handle = 0;
    }
  }
}
