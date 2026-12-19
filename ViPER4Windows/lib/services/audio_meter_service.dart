import 'dart:ffi';
import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';
import 'package:viper4windows/services/file_logger.dart';

const _iidAudioMeterInformation = '{C02216F6-8C67-4B5B-9D00-D008E73E0064}';

typedef _GetPeakValueNative =
    Int32 Function(Pointer obj, Pointer<Float> pfPeak);
typedef _GetPeakValueDart = int Function(Pointer obj, Pointer<Float> pfPeak);

class IAudioMeterInformation extends IUnknown {
  IAudioMeterInformation(super.ptr);

  int getPeakValue(Pointer<Float> pfPeak) {
    final fnPtr = (ptr.ref.vtable + 3)
        .cast<Pointer<NativeFunction<_GetPeakValueNative>>>()
        .value;
    final fn = fnPtr.asFunction<_GetPeakValueDart>();
    return fn(ptr.ref.lpVtbl, pfPeak);
  }
}

void _releaseCom(IUnknown obj) {
  obj.detach();
  if (!obj.ptr.ref.isNull) {
    obj.release();
  }
  free(obj.ptr);
}

final _log = AppLogger('AudioMeter');

class AudioMeterService {
  IMMDeviceEnumerator? _enumerator;
  IMMDevice? _device;
  IAudioMeterInformation? _meter;
  bool _initialized = false;
  Pointer<Float>? _peakPtr;

  void init() {
    try {
      CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

      final clsidEnum = convertToCLSID(CLSID_MMDeviceEnumerator);
      final iidEnum = convertToIID(IID_IMMDeviceEnumerator);
      final enumeratorPtr = calloc<COMObject>();
      int hr;
      try {
        hr = CoCreateInstance(
          clsidEnum,
          nullptr,
          CLSCTX_ALL,
          iidEnum,
          enumeratorPtr.cast(),
        );
      } finally {
        free(clsidEnum);
        free(iidEnum);
      }

      if (FAILED(hr) || enumeratorPtr.ref.isNull) {
        free(enumeratorPtr);
        return;
      }

      _enumerator = IMMDeviceEnumerator(enumeratorPtr)..detach();
      final devicePtr = calloc<COMObject>();

      hr = _enumerator!.getDefaultAudioEndpoint(
        eRender,
        eConsole,
        devicePtr.cast(),
      );

      if (FAILED(hr) || devicePtr.ref.isNull) {
        free(devicePtr);
        return;
      }

      _device = IMMDevice(devicePtr)..detach();
      final meterPtr = calloc<COMObject>();

      final iid = calloc<GUID>();
      final iidString = _iidAudioMeterInformation.toNativeUtf16();
      try {
        IIDFromString(iidString, iid);
        hr = _device!.activate(iid, CLSCTX_ALL, nullptr, meterPtr.cast());
      } finally {
        free(iidString);
        free(iid);
      }

      if (FAILED(hr) || meterPtr.ref.isNull) {
        free(meterPtr);
        return;
      }

      _meter = IAudioMeterInformation(meterPtr)..detach();
      _peakPtr = calloc<Float>();
      _initialized = true;
    } catch (e) {
      _log.warning('Audio meter init error: $e');
    }
  }

  double getPeakVolume() {
    if (!_initialized || _meter == null || _peakPtr == null) return 0.0;
    try {
      final hr = _meter!.getPeakValue(_peakPtr!);
      if (SUCCEEDED(hr)) {
        return _peakPtr!.value;
      }
    } catch (e) {
      _log.warning('getPeakValue exception: $e');
    }
    return 0.0;
  }

  void dispose() {
    _initialized = false;
    if (_peakPtr != null) {
      free(_peakPtr!);
      _peakPtr = null;
    }
    if (_meter != null) {
      _releaseCom(_meter!);
      _meter = null;
    }
    if (_device != null) {
      _releaseCom(_device!);
      _device = null;
    }
    if (_enumerator != null) {
      _releaseCom(_enumerator!);
      _enumerator = null;
    }
  }
}
