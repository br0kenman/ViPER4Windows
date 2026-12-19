import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:viper4windows/services/file_logger.dart';

// GUIDs
final _clsidMMDeviceEnumerator = _GUID.allocate(0xBCDE0395, 0xE52F, 0x467C, [
  0x8E,
  0x3D,
  0xC4,
  0x57,
  0x92,
  0x91,
  0x69,
  0x2E,
]);
final _iidIMMDeviceEnumerator = _GUID.allocate(0xA95664D2, 0x9614, 0x4F35, [
  0xA7,
  0x46,
  0xDE,
  0x8D,
  0xB6,
  0x36,
  0x17,
  0xE6,
]);

// PKEY_AudioEndpoint_FormFactor: {1da5d803-d492-4edd-8c23-e0c0ffee7f0e} pid=0
final _pkeyFormFactorFmtId = _GUID.allocate(0x1DA5D803, 0xD492, 0x4EDD, [
  0x8C,
  0x23,
  0xE0,
  0xC0,
  0xFF,
  0xEE,
  0x7F,
  0x0E,
]);
const _pkeyFormFactorPid = 0;

// PKEY_AudioEndpoint_GUID: {1da5d803-d492-4edd-8c23-e0c0ffee7f0e} pid=4
final _pkeyEndpointGuidFmtId = _GUID.allocate(0x1DA5D803, 0xD492, 0x4EDD, [
  0x8C,
  0x23,
  0xE0,
  0xC0,
  0xFF,
  0xEE,
  0x7F,
  0x0E,
]);
const _pkeyEndpointGuidPid = 4;

// PKEY_Device_FriendlyName: {a45c254e-df1c-4efd-8020-67d146a850e0} pid=14
final _pkeyFriendlyNameFmtId = _GUID.allocate(0xA45C254E, 0xDF1C, 0x4EFD, [
  0x80,
  0x20,
  0x67,
  0xD1,
  0x46,
  0xA8,
  0x50,
  0xE0,
]);
const _pkeyFriendlyNamePid = 14;
const _pkeyEnumeratorNamePid = 24;

// PKEY_DeviceInterface_FriendlyName: {026e516e-b814-414b-83cd-856d6fef4822} pid=2
final _pkeyInterfaceFriendlyFmtId = _GUID.allocate(0x026E516E, 0xB814, 0x414B, [
  0x83,
  0xCD,
  0x85,
  0x6D,
  0x6F,
  0xEF,
  0x48,
  0x22,
]);
const _pkeyInterfaceFriendlyPid = 2;

// PKEY_Device_DriverInfPath: {a8b865dd-2e3d-4094-ad97-e593a70c75d6} pid=5
final _pkeyDriverInfFmtId = _GUID.allocate(0xA8B865DD, 0x2E3D, 0x4094, [
  0xAD,
  0x97,
  0xE5,
  0x93,
  0xA7,
  0x0C,
  0x75,
  0xD6,
]);
const _pkeyDriverInfPid = 5;

// MMDevice Parent Hardware Instance: {b3f8fa53-0004-438e-9003-51a46e139bfc} pid=2
final _pkeyDeviceInstanceFmtId = _GUID.allocate(0xB3F8FA53, 0x0004, 0x438E, [
  0x90,
  0x03,
  0x51,
  0xA4,
  0x6E,
  0x13,
  0x9B,
  0xFC,
]);
const _pkeyDeviceInstancePid = 2;

// PKEY_AudioEngine_DeviceFormat: {f19f064d-082c-4e27-bc73-6882a1bb8e4c} pid=0
final _pkeyDeviceFormatFmtId = _GUID.allocate(0xF19F064D, 0x082C, 0x4E27, [
  0xBC,
  0x73,
  0x68,
  0x82,
  0xA1,
  0xBB,
  0x8E,
  0x4C,
]);
const _pkeyDeviceFormatPid = 0;

const _vtLpwstr = 31;
const _vtBlob = 65;

const _clsctxAll = 0x17;
const _eRender = 0;
const _eConsole = 0;
const _stgmRead = 0x00000000;

// EndpointFormFactor values
const _formFactorHeadphones = 3;
const _formFactorHeadset = 5;

// COM function types
typedef _CoInitializeExNative =
    Int32 Function(Pointer pvReserved, Uint32 dwCoInit);
typedef _CoInitializeExDart = int Function(Pointer pvReserved, int dwCoInit);

typedef _CoCreateInstanceNative =
    Int32 Function(
      Pointer rclsid,
      Pointer pUnkOuter,
      Uint32 dwClsContext,
      Pointer riid,
      Pointer<Pointer> ppv,
    );
typedef _CoCreateInstanceDart =
    int Function(
      Pointer rclsid,
      Pointer pUnkOuter,
      int dwClsContext,
      Pointer riid,
      Pointer<Pointer> ppv,
    );

typedef _CoUninitializeNative = Void Function();
typedef _CoUninitializeDart = void Function();

// IUnknown vtable: QueryInterface, AddRef, Release
// IMMDeviceEnumerator vtable: [3]=EnumAudioEndpoints, [4]=GetDefaultAudioEndpoint, ...
// GetDefaultAudioEndpoint(this, dataFlow, role, ppEndpoint) -> HRESULT
typedef _GetDefaultAudioEndpointNative =
    Int32 Function(
      Pointer self,
      Int32 dataFlow,
      Int32 role,
      Pointer<Pointer> ppEndpoint,
    );
typedef _GetDefaultAudioEndpointDart =
    int Function(
      Pointer self,
      int dataFlow,
      int role,
      Pointer<Pointer> ppEndpoint,
    );

// IMMDevice vtable: [3]=Activate, [4]=OpenPropertyStore, ...
// OpenPropertyStore(this, stgmAccess, ppProperties) -> HRESULT
typedef _OpenPropertyStoreNative =
    Int32 Function(
      Pointer self,
      Uint32 stgmAccess,
      Pointer<Pointer> ppProperties,
    );
typedef _OpenPropertyStoreDart =
    int Function(Pointer self, int stgmAccess, Pointer<Pointer> ppProperties);

// IPropertyStore vtable: [3]=GetCount, [4]=GetAt, [5]=GetValue, ...
// GetValue(this, pkey, pv) -> HRESULT
typedef _GetValueNative =
    Int32 Function(Pointer self, Pointer pkey, Pointer pv);
typedef _GetValueDart = int Function(Pointer self, Pointer pkey, Pointer pv);

// PropVariantClear
typedef _PropVariantClearNative = Int32 Function(Pointer pvar);
typedef _PropVariantClearDart = int Function(Pointer pvar);

// IUnknown::Release
typedef _ReleaseNative = Uint32 Function(Pointer self);
typedef _ReleaseDart = int Function(Pointer self);

// GUID struct: 16 bytes
final class _GUID extends Struct {
  @Uint32()
  external int data1;
  @Uint16()
  external int data2;
  @Uint16()
  external int data3;
  @Uint8()
  external int data4_0;
  @Uint8()
  external int data4_1;
  @Uint8()
  external int data4_2;
  @Uint8()
  external int data4_3;
  @Uint8()
  external int data4_4;
  @Uint8()
  external int data4_5;
  @Uint8()
  external int data4_6;
  @Uint8()
  external int data4_7;

  static Pointer<_GUID> allocate(int d1, int d2, int d3, List<int> d4) {
    final p = calloc<_GUID>();
    p.ref.data1 = d1;
    p.ref.data2 = d2;
    p.ref.data3 = d3;
    p.ref.data4_0 = d4[0];
    p.ref.data4_1 = d4[1];
    p.ref.data4_2 = d4[2];
    p.ref.data4_3 = d4[3];
    p.ref.data4_4 = d4[4];
    p.ref.data4_5 = d4[5];
    p.ref.data4_6 = d4[6];
    p.ref.data4_7 = d4[7];
    return p;
  }
}

final class _PROPERTYKEY extends Struct {
  @Uint32()
  external int fmtidData1;
  @Uint16()
  external int fmtidData2;
  @Uint16()
  external int fmtidData3;
  @Uint8()
  external int fmtidData40;
  @Uint8()
  external int fmtidData41;
  @Uint8()
  external int fmtidData42;
  @Uint8()
  external int fmtidData43;
  @Uint8()
  external int fmtidData44;
  @Uint8()
  external int fmtidData45;
  @Uint8()
  external int fmtidData46;
  @Uint8()
  external int fmtidData47;
  @Uint32()
  external int pid;
}

enum OutputDeviceType { headphone, speaker }

/// Complete Windows MMDevice hardware descriptor for the active render endpoint,
/// strictly classifying Wired (USB DAC, 3.5mm HD Audio, S/PDIF, HDMI/DP, PCIe)
/// vs Wireless/Bluetooth endpoints.
class WiredDeviceInfo {
  final String id;
  final String name;
  final String adapterName;
  final String enumerator;
  final String driverInf;
  final String hardwareInstance;
  final int formFactor;
  final bool isHeadphone;

  // Parsed from PKEY_AudioEngine_DeviceFormat (WAVEFORMATEX / WAVEFORMATEXTENSIBLE)
  final int formatTag; // 0x0001 PCM, 0x0003 IEEE_FLOAT, 0xFFFE EXTENSIBLE
  final bool isFloat;
  final int channels;
  final int sampleRate;
  final int containerBits; // wBitsPerSample (e.g. 16, 24, 32)
  final int validBits; // wValidBitsPerSample (e.g. 24 inside 32-bit container)
  final int channelMask;
  final int avgBytesPerSec;

  const WiredDeviceInfo({
    this.id = '',
    this.name = '',
    this.adapterName = '',
    this.enumerator = '',
    this.driverInf = '',
    this.hardwareInstance = '',
    this.formFactor = -1,
    this.isHeadphone = false,
    this.formatTag = 0,
    this.isFloat = false,
    this.channels = 2,
    this.sampleRate = 0,
    this.containerBits = 0,
    this.validBits = 0,
    this.channelMask = 0x3,
    this.avgBytesPerSec = 0,
  });

  bool get hasHardwareFormat => sampleRate > 0 && validBits > 0 && channels > 0;

  /// Strictly excludes Bluetooth / A2DP / HFP / Remote Network wireless devices.
  bool get isWired {
    if (id.isEmpty && name.isEmpty) return false;
    if (formFactor == 0) return false; // RemoteNetworkDevice
    final e = enumerator.toUpperCase();
    final inf = driverInf.toLowerCase();
    final hw = hardwareInstance.toUpperCase();
    final n = '${name.toLowerCase()} ${adapterName.toLowerCase()}';

    if (e.startsWith('BTH') || e.contains('BLUETOOTH')) return false;
    if (hw.contains('BTHENUM') ||
        hw.contains('BTHHFENUM') ||
        hw.contains('BTHLE') ||
        hw.contains('BLUETOOTH')) {
      return false;
    }
    if (inf.contains('bth') || inf.contains('a2dp')) return false;
    if (n.contains('bluetooth') ||
        n.contains('hands-free') ||
        n.contains('a2dp') ||
        n.contains('ag audio')) {
      return false;
    }
    return true;
  }

  String get busLabel {
    if (!isWired) return 'Bluetooth / Wireless';
    if (formFactor == 8) return 'S/PDIF Optical';
    if (formFactor == 9) return 'HDMI / DisplayPort';
    final e = enumerator.toUpperCase();
    final inf = driverInf.toLowerCase();
    if (e == 'USB' || hardwareInstance.toUpperCase().contains('USB\\')) {
      if (inf.contains('usbaudio2')) return 'USB Audio 2.0';
      if (inf.contains('usbaudio')) return 'USB Audio 1.0';
      return 'USB DAC';
    }
    if (e == 'HDAUDIO' || e == 'INTELAUDIO') {
      return isHeadphone ? 'HD Audio · 3.5mm' : 'HD Audio · Analog';
    }
    if (e == 'PCI') return 'PCIe Audio';
    if (e == 'ROOT' || e == 'SWD') return 'Virtual Wired Bus';
    return e.isNotEmpty ? 'Wired ($e)' : 'Wired Audio';
  }

  /// Android AudioFlinger / WASAPI style exact format symbol.
  String get audioFormatEnum {
    if (!hasHardwareFormat) return 'AUDIO_FORMAT_PCM_FLOAT';
    if (isFloat) return 'AUDIO_FORMAT_PCM_FLOAT';
    if (validBits == 24 && containerBits == 32) {
      return 'AUDIO_FORMAT_PCM_8_24_BIT';
    }
    if (validBits == 24 && containerBits == 24) {
      return 'AUDIO_FORMAT_PCM_24_BIT_PACKED';
    }
    if (validBits == 32) return 'AUDIO_FORMAT_PCM_32_BIT';
    if (validBits == 16) return 'AUDIO_FORMAT_PCM_16_BIT';
    return 'AUDIO_FORMAT_PCM_${validBits}_BIT';
  }

  String get codecLabel {
    if (!hasHardwareFormat) return 'IEEE Float 32-bit';
    if (isFloat) return 'IEEE Float $validBits-bit';
    if (validBits != containerBits && containerBits > 0) {
      return 'PCM $validBits-in-$containerBits';
    }
    return 'PCM $validBits-bit';
  }

  String get channelModeLabel {
    switch (channels) {
      case 1:
        return 'Mono (1.0)';
      case 2:
        return 'Stereo · Dual Channel (2.0)';
      case 4:
        return 'Quadraphonic (4.0)';
      case 6:
        return '5.1 Surround (6ch)';
      case 8:
        return '7.1 Surround (8ch)';
      default:
        return '$channels-Channel';
    }
  }

  String get channelMaskLabel {
    if (channelMask == 0) return channels == 2 ? 'FL / FR' : '${channels}ch';
    final tags = <String>[];
    if ((channelMask & 0x01) != 0) tags.add('FL');
    if ((channelMask & 0x02) != 0) tags.add('FR');
    if ((channelMask & 0x04) != 0) tags.add('FC');
    if ((channelMask & 0x08) != 0) tags.add('LFE');
    if ((channelMask & 0x10) != 0) tags.add('BL');
    if ((channelMask & 0x20) != 0) tags.add('BR');
    if ((channelMask & 0x200) != 0) tags.add('SL');
    if ((channelMask & 0x400) != 0) tags.add('SR');
    return tags.isNotEmpty ? tags.join(' / ') : '0x${channelMask.toRadixString(16).toUpperCase()}';
  }

  String qualityTier(int effectiveRate) {
    final sr = effectiveRate > 0 ? effectiveRate : sampleRate;
    final bits = validBits > 0 ? validBits : 32;
    if (isFloat && sr >= 192000) return 'Mastering Float · Ultra Hi-Res';
    if (isFloat) return '32-bit Float · Studio';
    if (sr >= 192000 && bits >= 24) return 'Ultra Hi-Res · $bits-bit';
    if ((sr >= 96000 || bits >= 24)) return 'Hi-Res Studio · $bits-bit';
    return 'CD Lossless · $bits-bit';
  }

  String get shortHardwareId {
    if (hardwareInstance.isEmpty) return enumerator;
    final clean = hardwareInstance.replaceFirst(RegExp(r'^\{\d+\}\.'), '');
    final parts = clean.split('\\');
    if (parts.length >= 2) {
      return '${parts[0]}\\${parts[1]}';
    }
    return clean;
  }

  String get formFactorHex =>
      formFactor >= 0 ? '0x${formFactor.toRadixString(16).toUpperCase()}' : '0x0';

  String get formatTagHex =>
      formatTag > 0 ? '0x${formatTag.toRadixString(16).toUpperCase().padLeft(4, '0')}' : '0x0003';

  double nominalWireKbps(int effectiveRate) {
    final sr = effectiveRate > 0 ? effectiveRate : sampleRate;
    final bits = validBits > 0 ? validBits : 32;
    final ch = channels > 0 ? channels : 2;
    if (sr <= 0) return 0.0;
    return sr * bits * ch / 1000.0;
  }

  double containerBusKbps(int effectiveRate) {
    final sr = effectiveRate > 0 ? effectiveRate : sampleRate;
    final bits = containerBits > 0 ? containerBits : (validBits > 0 ? validBits : 32);
    final ch = channels > 0 ? channels : 2;
    if (sr <= 0) return 0.0;
    return sr * bits * ch / 1000.0;
  }

  bool sameHardwareSpecAs(WiredDeviceInfo other) =>
      id == other.id &&
      name == other.name &&
      enumerator == other.enumerator &&
      driverInf == other.driverInf &&
      formFactor == other.formFactor &&
      formatTag == other.formatTag &&
      isFloat == other.isFloat &&
      channels == other.channels &&
      sampleRate == other.sampleRate &&
      containerBits == other.containerBits &&
      validBits == other.validBits &&
      channelMask == other.channelMask;
}

final _log = AppLogger('DeviceDetect');

class DeviceDetectionService {
  late final _CoInitializeExDart _coInitializeEx;
  late final _CoCreateInstanceDart _coCreateInstance;
  late final _CoUninitializeDart _coUninitialize;
  late final _PropVariantClearDart _propVariantClear;
  bool _comInitialized = false;
  bool _ownsComInit = false;

  DeviceDetectionService() {
    final ole32 = DynamicLibrary.open('ole32.dll');
    _coInitializeEx = ole32
        .lookupFunction<_CoInitializeExNative, _CoInitializeExDart>(
          'CoInitializeEx',
        );
    _coCreateInstance = ole32
        .lookupFunction<_CoCreateInstanceNative, _CoCreateInstanceDart>(
          'CoCreateInstance',
        );
    _coUninitialize = ole32
        .lookupFunction<_CoUninitializeNative, _CoUninitializeDart>(
          'CoUninitialize',
        );
    _propVariantClear = ole32
        .lookupFunction<_PropVariantClearNative, _PropVariantClearDart>(
          'PropVariantClear',
        );
  }

  ({String id, String name, bool isHeadphone}) detectActiveDevice() {
    final info = detectActiveDeviceDetailed();
    return (id: info.id, name: info.name, isHeadphone: info.isHeadphone);
  }

  WiredDeviceInfo detectActiveDeviceDetailed() {
    try {
      return _detectActiveDeviceDetailedImpl();
    } catch (e) {
      _log.error('detectActiveDeviceDetailed failed: $e');
      return const WiredDeviceInfo();
    }
  }

  WiredDeviceInfo _detectActiveDeviceDetailedImpl() {
    const fallback = WiredDeviceInfo();
    if (!_ensureCom()) return fallback;

    final ppEnumerator = calloc<Pointer>();
    var hr = _coCreateInstance(
      _clsidMMDeviceEnumerator,
      nullptr,
      _clsctxAll,
      _iidIMMDeviceEnumerator,
      ppEnumerator,
    );
    if (hr < 0) {
      calloc.free(ppEnumerator);
      return fallback;
    }

    final pEnumerator = ppEnumerator.value;
    calloc.free(ppEnumerator);
    if (pEnumerator == nullptr) return fallback;

    final ppDevice = calloc<Pointer>();
    final vtable = pEnumerator.cast<Pointer<Pointer>>().value;
    if (vtable == nullptr) {
      calloc.free(ppDevice);
      _release(pEnumerator);
      return fallback;
    }
    final getDefaultEndpoint = vtable[4]
        .cast<NativeFunction<_GetDefaultAudioEndpointNative>>()
        .asFunction<_GetDefaultAudioEndpointDart>();

    hr = getDefaultEndpoint(pEnumerator, _eRender, _eConsole, ppDevice);
    _release(pEnumerator);
    if (hr < 0 || ppDevice.value == nullptr) {
      calloc.free(ppDevice);
      return fallback;
    }

    final pDevice = ppDevice.value;
    calloc.free(ppDevice);

    final ppPropertyStore = calloc<Pointer>();
    final devVtable = pDevice.cast<Pointer<Pointer>>().value;
    if (devVtable == nullptr) {
      calloc.free(ppPropertyStore);
      _release(pDevice);
      return fallback;
    }
    final openPropertyStore = devVtable[4]
        .cast<NativeFunction<_OpenPropertyStoreNative>>()
        .asFunction<_OpenPropertyStoreDart>();

    hr = openPropertyStore(pDevice, _stgmRead, ppPropertyStore);
    _release(pDevice);
    if (hr < 0 || ppPropertyStore.value == nullptr) {
      calloc.free(ppPropertyStore);
      return fallback;
    }

    final pPropertyStore = ppPropertyStore.value;
    calloc.free(ppPropertyStore);

    final formFactor = _readFormFactorProperty(pPropertyStore);
    final guid = _readStringProperty(
      pPropertyStore,
      _pkeyEndpointGuidFmtId,
      _pkeyEndpointGuidPid,
    );
    final name = _readStringProperty(
      pPropertyStore,
      _pkeyFriendlyNameFmtId,
      _pkeyFriendlyNamePid,
    );
    final enumerator = _readStringProperty(
      pPropertyStore,
      _pkeyFriendlyNameFmtId,
      _pkeyEnumeratorNamePid,
    );
    final adapterName = _readStringProperty(
      pPropertyStore,
      _pkeyInterfaceFriendlyFmtId,
      _pkeyInterfaceFriendlyPid,
    );
    final driverInf = _readStringProperty(
      pPropertyStore,
      _pkeyDriverInfFmtId,
      _pkeyDriverInfPid,
    );
    final hardwareInstance = _readStringProperty(
      pPropertyStore,
      _pkeyDeviceInstanceFmtId,
      _pkeyDeviceInstancePid,
    );
    final fmt = _readDeviceFormatProperty(pPropertyStore);
    _release(pPropertyStore);

    final isHp =
        formFactor == _formFactorHeadphones || formFactor == _formFactorHeadset;
    return WiredDeviceInfo(
      id: guid,
      name: name,
      adapterName: adapterName,
      enumerator: enumerator,
      driverInf: driverInf,
      hardwareInstance: hardwareInstance,
      formFactor: formFactor,
      isHeadphone: isHp,
      formatTag: fmt.formatTag,
      isFloat: fmt.isFloat,
      channels: fmt.channels,
      sampleRate: fmt.sampleRate,
      containerBits: fmt.containerBits,
      validBits: fmt.validBits,
      channelMask: fmt.channelMask,
      avgBytesPerSec: fmt.avgBytesPerSec,
    );
  }

  bool _ensureCom() {
    if (!_comInitialized) {
      final hr = _coInitializeEx(nullptr, 0x2);
      // S_OK (0) or S_FALSE (1) both mean COM is initialized on this thread;
      // RPC_E_CHANGED_MODE (0x80010106 == -2147417850) means already initialized
      // in another mode (we must NOT call CoUninitialize in that case).
      if (hr < 0 && hr != -2147417850) {
        _log.warning('COM init failed: 0x${hr.toRadixString(16)}');
        return false;
      }
      _ownsComInit = hr == 0 || hr == 1;
      _comInitialized = true;
    }
    return true;
  }

  String _readStringProperty(
    Pointer pPropertyStore,
    Pointer<_GUID> fmtId,
    int pid,
  ) {
    final pkey = calloc<_PROPERTYKEY>();
    pkey.ref.fmtidData1 = fmtId.ref.data1;
    pkey.ref.fmtidData2 = fmtId.ref.data2;
    pkey.ref.fmtidData3 = fmtId.ref.data3;
    pkey.ref.fmtidData40 = fmtId.ref.data4_0;
    pkey.ref.fmtidData41 = fmtId.ref.data4_1;
    pkey.ref.fmtidData42 = fmtId.ref.data4_2;
    pkey.ref.fmtidData43 = fmtId.ref.data4_3;
    pkey.ref.fmtidData44 = fmtId.ref.data4_4;
    pkey.ref.fmtidData45 = fmtId.ref.data4_5;
    pkey.ref.fmtidData46 = fmtId.ref.data4_6;
    pkey.ref.fmtidData47 = fmtId.ref.data4_7;
    pkey.ref.pid = pid;

    final propVariant = calloc<Uint8>(24);
    final vtable = pPropertyStore.cast<Pointer<Pointer>>().value;
    final getValue = vtable[5]
        .cast<NativeFunction<_GetValueNative>>()
        .asFunction<_GetValueDart>();

    final hr = getValue(pPropertyStore, pkey.cast(), propVariant.cast());
    calloc.free(pkey);

    if (hr < 0) {
      calloc.free(propVariant);
      return '';
    }

    final vt = propVariant.cast<Uint16>().value;
    String result = '';
    if (vt == _vtLpwstr) {
      final pStr = Pointer<Pointer<Utf16>>.fromAddress(
        propVariant.address + 8,
      ).value;
      if (pStr != nullptr) {
        result = pStr.toDartString();
      }
    }

    _propVariantClear(propVariant.cast());
    calloc.free(propVariant);
    return result;
  }

  ({
    int formatTag,
    bool isFloat,
    int channels,
    int sampleRate,
    int containerBits,
    int validBits,
    int channelMask,
    int avgBytesPerSec,
  }) _readDeviceFormatProperty(Pointer pPropertyStore) {
    const empty = (
      formatTag: 0,
      isFloat: false,
      channels: 2,
      sampleRate: 0,
      containerBits: 0,
      validBits: 0,
      channelMask: 0x3,
      avgBytesPerSec: 0,
    );

    final pkey = calloc<_PROPERTYKEY>();
    pkey.ref.fmtidData1 = _pkeyDeviceFormatFmtId.ref.data1;
    pkey.ref.fmtidData2 = _pkeyDeviceFormatFmtId.ref.data2;
    pkey.ref.fmtidData3 = _pkeyDeviceFormatFmtId.ref.data3;
    pkey.ref.fmtidData40 = _pkeyDeviceFormatFmtId.ref.data4_0;
    pkey.ref.fmtidData41 = _pkeyDeviceFormatFmtId.ref.data4_1;
    pkey.ref.fmtidData42 = _pkeyDeviceFormatFmtId.ref.data4_2;
    pkey.ref.fmtidData43 = _pkeyDeviceFormatFmtId.ref.data4_3;
    pkey.ref.fmtidData44 = _pkeyDeviceFormatFmtId.ref.data4_4;
    pkey.ref.fmtidData45 = _pkeyDeviceFormatFmtId.ref.data4_5;
    pkey.ref.fmtidData46 = _pkeyDeviceFormatFmtId.ref.data4_6;
    pkey.ref.fmtidData47 = _pkeyDeviceFormatFmtId.ref.data4_7;
    pkey.ref.pid = _pkeyDeviceFormatPid;

    final propVariant = calloc<Uint8>(24);
    final vtable = pPropertyStore.cast<Pointer<Pointer>>().value;
    final getValue = vtable[5]
        .cast<NativeFunction<_GetValueNative>>()
        .asFunction<_GetValueDart>();

    final hr = getValue(pPropertyStore, pkey.cast(), propVariant.cast());
    calloc.free(pkey);

    if (hr < 0) {
      calloc.free(propVariant);
      return empty;
    }

    var res = empty;
    final vt = propVariant.cast<Uint16>().value;
    if (vt == _vtBlob) {
      // x64 PROPVARIANT BLOB layout: cbSize (Uint32) @ +8, pBlobData (ptr) @ +16
      final cbSize = Pointer<Uint32>.fromAddress(propVariant.address + 8).value;
      final pData = Pointer<Pointer<Uint8>>.fromAddress(
        propVariant.address + 16,
      ).value;
      if (pData != nullptr && cbSize >= 18) {
        final bytes = pData.asTypedList(cbSize);
        final bd = bytes.buffer.asByteData(bytes.offsetInBytes, cbSize);
        final formatTag = bd.getUint16(0, Endian.little);
        final channels = bd.getUint16(2, Endian.little);
        final sampleRate = bd.getUint32(4, Endian.little);
        final avgBytesPerSec = bd.getUint32(8, Endian.little);
        final containerBits = bd.getUint16(14, Endian.little);
        final extraSize = bd.getUint16(16, Endian.little);

        int validBits = containerBits;
        int channelMask = channels == 1 ? 0x4 : 0x3;
        bool isFloat = formatTag == 0x0003;

        if (formatTag == 0xFFFE && cbSize >= 40 && extraSize >= 22) {
          final vb = bd.getUint16(18, Endian.little);
          if (vb > 0 && vb <= containerBits) validBits = vb;
          channelMask = bd.getUint32(20, Endian.little);
          final subFormatData1 = bd.getUint32(24, Endian.little);
          isFloat = subFormatData1 == 0x00000003; // KSDATAFORMAT_SUBTYPE_IEEE_FLOAT
        }

        res = (
          formatTag: formatTag,
          isFloat: isFloat,
          channels: channels,
          sampleRate: sampleRate,
          containerBits: containerBits,
          validBits: validBits,
          channelMask: channelMask,
          avgBytesPerSec: avgBytesPerSec,
        );
      }
    }

    _propVariantClear(propVariant.cast());
    calloc.free(propVariant);
    return res;
  }

  OutputDeviceType detectOutputType() {
    if (!_ensureCom()) return OutputDeviceType.speaker;

    final ppEnumerator = calloc<Pointer>();
    var hr = _coCreateInstance(
      _clsidMMDeviceEnumerator,
      nullptr,
      _clsctxAll,
      _iidIMMDeviceEnumerator,
      ppEnumerator,
    );
    if (hr < 0) {
      calloc.free(ppEnumerator);
      return OutputDeviceType.speaker;
    }

    final pEnumerator = ppEnumerator.value;
    calloc.free(ppEnumerator);

    final formFactor = _getDefaultEndpointFormFactor(pEnumerator);
    _release(pEnumerator);

    if (formFactor == _formFactorHeadphones ||
        formFactor == _formFactorHeadset) {
      return OutputDeviceType.headphone;
    }
    return OutputDeviceType.speaker;
  }

  int _getDefaultEndpointFormFactor(Pointer pEnumerator) {
    final ppDevice = calloc<Pointer>();

    // vtable[4] = GetDefaultAudioEndpoint
    final vtable = pEnumerator.cast<Pointer<Pointer>>().value;
    final getDefaultEndpoint = vtable[4]
        .cast<NativeFunction<_GetDefaultAudioEndpointNative>>()
        .asFunction<_GetDefaultAudioEndpointDart>();

    final hr = getDefaultEndpoint(pEnumerator, _eRender, _eConsole, ppDevice);
    if (hr < 0) {
      calloc.free(ppDevice);
      return -1;
    }

    final pDevice = ppDevice.value;
    calloc.free(ppDevice);

    final result = _getFormFactor(pDevice);
    _release(pDevice);
    return result;
  }

  int _getFormFactor(Pointer pDevice) {
    final ppPropertyStore = calloc<Pointer>();

    // IMMDevice vtable[4] = OpenPropertyStore
    final vtable = pDevice.cast<Pointer<Pointer>>().value;
    final openPropertyStore = vtable[4]
        .cast<NativeFunction<_OpenPropertyStoreNative>>()
        .asFunction<_OpenPropertyStoreDart>();

    final hr = openPropertyStore(pDevice, _stgmRead, ppPropertyStore);
    if (hr < 0) {
      calloc.free(ppPropertyStore);
      return -1;
    }

    final pPropertyStore = ppPropertyStore.value;
    calloc.free(ppPropertyStore);

    final result = _readFormFactorProperty(pPropertyStore);
    _release(pPropertyStore);
    return result;
  }

  int _readFormFactorProperty(Pointer pPropertyStore) {
    final pkey = calloc<_PROPERTYKEY>();
    pkey.ref.fmtidData1 = _pkeyFormFactorFmtId.ref.data1;
    pkey.ref.fmtidData2 = _pkeyFormFactorFmtId.ref.data2;
    pkey.ref.fmtidData3 = _pkeyFormFactorFmtId.ref.data3;
    pkey.ref.fmtidData40 = _pkeyFormFactorFmtId.ref.data4_0;
    pkey.ref.fmtidData41 = _pkeyFormFactorFmtId.ref.data4_1;
    pkey.ref.fmtidData42 = _pkeyFormFactorFmtId.ref.data4_2;
    pkey.ref.fmtidData43 = _pkeyFormFactorFmtId.ref.data4_3;
    pkey.ref.fmtidData44 = _pkeyFormFactorFmtId.ref.data4_4;
    pkey.ref.fmtidData45 = _pkeyFormFactorFmtId.ref.data4_5;
    pkey.ref.fmtidData46 = _pkeyFormFactorFmtId.ref.data4_6;
    pkey.ref.fmtidData47 = _pkeyFormFactorFmtId.ref.data4_7;
    pkey.ref.pid = _pkeyFormFactorPid;

    // PROPVARIANT is 24 bytes on x64 (16-byte vt + 8-byte pad/data)
    final propVariant = calloc<Uint8>(24);

    // IPropertyStore vtable[5] = GetValue
    final vtable = pPropertyStore.cast<Pointer<Pointer>>().value;
    final getValue = vtable[5]
        .cast<NativeFunction<_GetValueNative>>()
        .asFunction<_GetValueDart>();

    final hr = getValue(pPropertyStore, pkey.cast(), propVariant.cast());
    calloc.free(pkey);

    if (hr < 0) {
      calloc.free(propVariant);
      return -1;
    }

    final bd = propVariant.cast<Uint32>();
    final formFactor = bd[2];

    _propVariantClear(propVariant.cast());
    calloc.free(propVariant);

    return formFactor;
  }

  void _release(Pointer pUnknown) {
    if (pUnknown == nullptr) return;
    final vtable = pUnknown.cast<Pointer<Pointer>>().value;
    if (vtable == nullptr) return;
    final release = vtable[2]
        .cast<NativeFunction<_ReleaseNative>>()
        .asFunction<_ReleaseDart>();
    release(pUnknown);
  }

  void dispose() {
    if (_ownsComInit) {
      _coUninitialize();
      _ownsComInit = false;
    }
    _comInitialized = false;
    calloc.free(_clsidMMDeviceEnumerator);
    calloc.free(_iidIMMDeviceEnumerator);
    calloc.free(_pkeyFormFactorFmtId);
    calloc.free(_pkeyEndpointGuidFmtId);
    calloc.free(_pkeyFriendlyNameFmtId);
    calloc.free(_pkeyInterfaceFriendlyFmtId);
    calloc.free(_pkeyDriverInfFmtId);
    calloc.free(_pkeyDeviceInstanceFmtId);
    calloc.free(_pkeyDeviceFormatFmtId);
  }
}
