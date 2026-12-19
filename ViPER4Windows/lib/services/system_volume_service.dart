import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

/// IAudioEndpointVolume: used to read/write the default render endpoint
/// master scalar so the header slider matches Windows 11's volume flyout.
const iidAudioEndpointVolume = '{5CDF2C82-841E-4546-9722-0CF74078229A}';

typedef _SetMasterVolumeLevelScalarNative =
    Int32 Function(Pointer obj, Float fLevel, Pointer pguidEventContext);
typedef _SetMasterVolumeLevelScalarDart =
    int Function(Pointer obj, double fLevel, Pointer pguidEventContext);

typedef _GetMasterVolumeLevelScalarNative =
    Int32 Function(Pointer obj, Pointer<Float> pfLevel);
typedef _GetMasterVolumeLevelScalarDart =
    int Function(Pointer obj, Pointer<Float> pfLevel);

class IAudioEndpointVolume extends IUnknown {
  IAudioEndpointVolume(super.ptr);

  /// vtable[7] = SetMasterVolumeLevelScalar
  int setMasterVolumeLevelScalar(double fLevel, Pointer pguidEventContext) {
    final fn = (ptr.ref.vtable + 7)
        .cast<Pointer<NativeFunction<_SetMasterVolumeLevelScalarNative>>>()
        .value
        .asFunction<_SetMasterVolumeLevelScalarDart>();
    return fn(ptr.ref.lpVtbl, fLevel, pguidEventContext);
  }

  /// vtable[9] = GetMasterVolumeLevelScalar
  int getMasterVolumeLevelScalar(Pointer<Float> pfLevel) {
    final fn = (ptr.ref.vtable + 9)
        .cast<Pointer<NativeFunction<_GetMasterVolumeLevelScalarNative>>>()
        .value
        .asFunction<_GetMasterVolumeLevelScalarDart>();
    return fn(ptr.ref.lpVtbl, pfLevel);
  }
}

/// Safely release a package:win32 COM wrapper immediately without double-free.
/// package:win32's IUnknown attaches a Dart Finalizer that calls Release()+free()
/// on GC; calling release() without detach() causes a use-after-free 0xC0000005
/// crash as soon as Dart GC collects the wrapper.
void _releaseCom(IUnknown obj) {
  obj.detach();
  if (!obj.ptr.ref.isNull) {
    obj.release();
  }
  free(obj.ptr);
}

/// Synchronous WASAPI wrapper around the default render endpoint.
class SystemVolumeService {
  static bool _comChecked = false;

  static void _ensureCom() {
    if (_comChecked) return;
    // main.cpp already calls CoInitializeEx(COINIT_APARTMENTTHREADED); calling
    // it once defensively handles standalone/test runs without leaking refcount.
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    _comChecked = true;
  }

  T? _withEndpointVolume<T>(T? Function(IAudioEndpointVolume volume) fn) {
    _ensureCom();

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
      return null;
    }
    final enumerator = IMMDeviceEnumerator(enumeratorPtr)..detach();

    final devicePtr = calloc<COMObject>();
    hr = enumerator.getDefaultAudioEndpoint(
      eRender,
      eMultimedia,
      devicePtr.cast(),
    );
    if (FAILED(hr) || devicePtr.ref.isNull) {
      free(devicePtr);
      _releaseCom(enumerator);
      return null;
    }
    final device = IMMDevice(devicePtr)..detach();

    final volumePtr = calloc<COMObject>();
    final iid = calloc<GUID>();
    final iidString = iidAudioEndpointVolume.toNativeUtf16();
    try {
      IIDFromString(iidString, iid);
      hr = device.activate(iid, CLSCTX_ALL, nullptr, volumePtr.cast());
    } finally {
      free(iidString);
      free(iid);
    }
    if (FAILED(hr) || volumePtr.ref.isNull) {
      free(volumePtr);
      _releaseCom(device);
      _releaseCom(enumerator);
      return null;
    }
    final volume = IAudioEndpointVolume(volumePtr)..detach();

    try {
      return fn(volume);
    } finally {
      _releaseCom(volume);
      _releaseCom(device);
      _releaseCom(enumerator);
    }
  }

  /// Master scalar of the current default render device, 0.0–1.0.
  double? getVolume() {
    return _withEndpointVolume((volume) {
      final level = calloc<Float>();
      try {
        final hr = volume.getMasterVolumeLevelScalar(level);
        if (FAILED(hr)) return null;
        return level.value.clamp(0.0, 1.0);
      } finally {
        free(level);
      }
    });
  }

  /// Set the default render device master scalar. Returns false on COM failure.
  bool setVolume(double value) {
    final clamped = value.clamp(0.0, 1.0);
    final ok = _withEndpointVolume((volume) {
      final hr = volume.setMasterVolumeLevelScalar(clamped, nullptr);
      return SUCCEEDED(hr);
    });
    return ok == true;
  }
}
