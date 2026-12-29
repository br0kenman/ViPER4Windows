# Architecture: ViPER4Windows v2.1.5 (Studio Console Edition)

High-level technical architecture of the 64-bit Windows Audio Processing Object (APO) driver, lock-free shared-memory IPC layer, native Win32/WASAPI desktop bridge, and Flutter Studio Console. For full upstream open-source attribution, see [`../CREDITS.md`](../CREDITS.md).

---

## 1. High-Level Components

```text
┌──────────────────────────────────────────────────────────────────────────────┐
│                  ViPER4Windows.exe (Flutter Windows Desktop)                 │
│  ┌──────────────────┐   ┌───────────────────────┐   ┌─────────────────────┐  │
│  │    ViperState    │   │  Studio Console UI    │   │  Native Win32 Layer │  │
│  │ (ChangeNotifier) │◄──┤  Fluent UI + 12-Mode  │   │  studio_native.cpp  │  │
│  │  HP / SPK State  │   │  Visualizer + 2 Docks │   │  target_curve_*.cpp │  │
│  └────────┬─────────┘   └───────────────────────┘   │  SHM / Bulk / Stats │  │
│           │                                         │  WASAPI Loopback    │  │
└───────────┼─────────────────────────────────────────┴──────────┬──────────┘  │
            │ writeParams() + event                              │ read stats  │
            ▼                                                    ▲             │
┌───────────────────────────┐                      ┌─────────────────────────┐ │
│ SharedMemory Params       │                      │ SharedMemory Stats v4   │ │
│ Global\.._Params (1392 B) │                      │ Global\.._Stats_v4      │ │
│ + Event .._ParamsChanged  │                      │ (9916 B, 60 fps SHM)    │ │
└─────────────┬─────────────┘                      └────────────▲────────────┘ │
              │ read / event trigger                            │ write        │
              ▼                                                 │              │
┌──────────────────────────────────────────────────────────────────────────────┐
│            ViPER4WindowsAPO.dll (64-bit COM MFX APO in audiodg.exe)          │
│  • IAudioSystemEffects2::GetEffectsList + APOInitSystemEffects3 (BT A2DP OK) │
│  • WASAPI 32-bit Float boundary <-> End-to-End 64-bit Double Internal Bus    │
│  • Runtime-Dispatched SIMD: SSE2 / AVX2+FMA3 / AVX-512 / ARM64 NEON          │
│  • Self-Contained DoubleFft + PConvDouble (Zero External DLLs, 10ms Swap)    │
│  • MMCSS "Audio" Watcher • /guard:cf • Scoped FTZ/DAZ Guard • /fp:precise    │
│  • ViPERDSP static library: 64-bit 3-Phase Mastering PEQ (2×2 M/S Linear     │
│    FIR), DynamicEQ, ArbEQ, Convolver, ViPER-DDC, Liveprog (32-bit float      │
│    EEL2 VM w/ SEH + File-I/O Sandbox), BS2B, QuadricTube, ISO 226, LR4 Bass  │
│    Mono, 4× True-Peak ISP Limiter + 53-bit Shaped Dither                     │
└──────────────────────────────────────────────────────────────────────────────┘
              ▲                                                 ▲
              │ BulkData v2 (8 MB 4-slot lock-free seqlock)     │
              │ DDC (512 KB) • Convolver (6 MB) • ArbEQ (512 KB) • Liveprog (1 MB)
              └─────────────────────────────────────────────────┘
```

---

## 2. IPC Channels (GUI ↔ APO)

### 2.1 Shared Memory Params (GUI → APO)
- **Mapping**: `Global\ViPER4Windows_Params` + signal event `Global\ViPER4Windows_ParamsChanged`
- **Layout**: **1392 bytes** (`SharedParamsLayout.totalSize == sizeof(ViPERSharedParams)`) inside a 4096-byte mapping.
  - Seqlock at offset `0` (`sequenceNumber`), sentinel `seq=0` + live re-read in C++ prevents torn snapshots.
  - APO-owned read-only status block is never overwritten by GUI `writeParams()`.
  - Supports independent Headphone and Speaker profiles (`fxType` swap + `pushParams()`).

### 2.2 Shared Memory Stats v4 (APO → GUI)
- **Mapping**: `Global\ViPER4Windows_Stats_v4`
- **Layout**: **9916 bytes** (`static_assert` verified in `ViPER4WindowsAPO/SharedStats.h`), single atomic `statsWriteSeq` commit per `APOProcess` block (combining `ViPER::process` telemetry & `UpdateStreamTelemetry`), 5-attempt lock-free seqlock read in `SharedStatsService.read()` performing one 9.9 KB bulk snapshot copy + in-place finite sanitization + zero-copy `Float32List.sublistView` slices.
- **Telemetry**:
  - Peak/RMS/VU (L/R), ITU-R BS.1770-4 Momentary & Short-Term LUFS, 4× True-Peak L/R + Limiter Gain Reduction (`truePeakGrDb`), active multi-APO owner arbitration, and `streamFlags` bits 7–10 reporting 64-bit internal DSP (`FLOAT64_DSP`) + active runtime SIMD tier (`SSE2` / `AVX2+FMA` / `AVX512` / `NEON`).
  - **Rate-Adaptive Hybrid Multi-Resolution FFT (`Visualizer.cpp`)**: 3-tier asymmetric-Hann (75% rising / 25% falling) FFT engine scaling automatically across `44.1..768 kHz` (`Long` 20–38 Hz sub-bass, `Mid` 55–220 Hz EDM kick, `Fast` ≥320 Hz vocals/transients) at a steady `>= 60 Hz` hop with `>= 50%` overlap, phase-locked `(L+R)` M/S computation, staggered Pre-FX evaluation, and zero real-time heap allocations.
  - 128 log-spaced frequency bands for L, R, Mid, Side, Peaks L/R, and Pre-FX (`preFxBands`), plus rate-normalized `stereoRingL/R`-triggered `waveformL/R`, 3-band Linkwitz-Riley stereo clouds (`stereoLow/Mid/High`), 3-band + overall phase correlation (`120 ms` TC), and 3-band energy (`25 ms` TC).
- **VSync Pacing & Zero-Wakeup Sleep**: `ViperState` drives UI telemetry via VSync-locked `SchedulerBinding.scheduleFrameCallback` paced at `12.5 ms` (replacing drifting `16 ms` timers), with zero wakeups when minimized to tray or launched with `--autostart` (`setUiVisible(false)`).

### 2.3 BulkData v2 & LiveprogConsole (GUI ↔ APO)
- **BulkData v2**: `Global\ViPER4Windows_BulkData_v2` (**8 MB persistent 4-slot lock-free seqlock SHM** + `Global\ViPER4Windows_BulkDataReady_v2`).
  - Slot 0: ViPER-DDC (512 KB), Slot 1: Convolver (6 MB), Slot 2: ArbEQ (512 KB), Slot 3: Liveprog (1 MB).
  - Heavy DSP objects (`Convolver`, `ArbEq`, `Liveprog`) compile/build **outside `mEngineLock`** and hot-swap atomically in microseconds.
- **LiveprogConsole**: `Global\ViPER4Windows_LiveprogConsole` (**16,928 bytes**, seqlock) streams `printf()` output, `NSEEL_code_getcodeerror()`, compile status, and `@init` timings back to the EEL2 IDE.

---

## 3. Native Win32 Desktop Layer (`ViPER4Windows/windows/runner/`)

- **`apo_registry.cpp` / `.h`**:
  - `v4w/apo_registry`: Serialized worker-queue native HKLM `MMDevices\Audio\Render\{GUID}\FxProperties` manager with fail-closed TrustedInstaller ACL merge (including parent `Render\{GUID}` fallback for fresh Bluetooth A2DP endpoints), clean MFX-only single (`,6`) vs OEM-preserving `CompositeFX` (`,14`) chaining, 5 `ksmedia.h` render processing modes (`Default`, `Media`, `Movie`, `Communications`, `Notification`), `PKEY_FX_Association`, `PKEY_ItemNameDisplay`, `Disable_SysFx = 0`, legacy child-APO cleanup, and `ShutdownApoRegistryChannel()` engine-teardown join.
- **`studio_native.cpp` / `.h`**:
  - `v4w/recorder`: Native **WASAPI Loopback 24-bit PCM WAV Recorder** (`AUDCLNT_STREAMFLAGS_LOOPBACK` + silent render companion clock for drift-free silence, `WAVE_FORMAT_PCM` / `WAVE_FORMAT_EXTENSIBLE`, MMCSS `"Audio"` priority, 4 GB RIFF cap, `AUDCLNT_E_DEVICE_INVALIDATED` auto-finalize).
  - `v4w/target_curve`: Native file-picker Target Curve decoder bridge dispatching `dr_libs` analysis on a managed background worker thread and posting results strictly back onto the Win32 UI thread.
  - Pure Win32 FFI automation for COM APO registration and per-app foreground watcher (zero PowerShell/VBS invocations; Global Win32 Hotkeys retired in v2.1.4).
- **`target_curve_decoder.cpp` / `.h`**:
  - Streaming WAV / FLAC / MP3 Target Curve analyzer built directly on bundled `dr_wav.h`, `dr_flac.h`, and `dr_mp3.h` (zero `mfplat.dll` dependency; works on Windows N/KN editions), calibrated identically to `Visualizer.cpp` (`4.0 / 4096` Hann FFT + RMS power average + peak-preserving 128-band log mapping).

---

## 4. Desktop UI Shell, Visualizer & Pop-Out Docks

- **1-Column DSP Rack Pages**: Equalizer (3-phase Mastering PEQ with 3-layer `RepaintBoundary` zero-rebuild canvas + DynamicEQ + ArbEQ), Dynamics & IR, Tone & Bass, Spatial, Liveprog EEL2 IDE (47 bundled scripts), Output & Themes (**16 WCAG 2.1 AA themes** across 4 families including flat gradient-free `Blood Red`), AutoEQ Studio (Hangout.Audio 4-rig + official AutoEq.app), DDCToolbox, Convolver IR Studio, Signal Chain, Signal Gen, Devices, Driver Status (with unified Wired + Wireless Audio Pipeline telemetry).
- **12 Visualizer Modes (`widgets/visualizer_bar.dart`, `visualizer_painters.dart`, `modular_meter_bar.dart`, `visualizer_prefs.dart`)**:
  - **Bottom Tab Order**: `Meter Bar`, `Studio Strip`, `Spectrum` first, followed by `Delta Δ`, `Freq Analysis`, `Limiter Scope`, `Stereometer`, `VU`, `Waveform`, `Spectrogram`, `Loudness`, `Oscilloscope`.
  - **Modular Meter Bar (`vizMode = 13`)**: 5 horizontal multi-panel studio presets (`Slate Mastering`, `Cobalt Dual`, `Midnight Quad`, `Sunset Studio`, `Crimson Ocean`), right-click per-slot panel swapping, shared zero-alloc `MeterIngestController` + unconditionally stable sub-stepped `VuBallisticsSolver`, and 1-draw-call GPU `SpectrogramTextureController` driven via `RepaintSignal` (zero 60 Hz `setState`).
  - **Studio Strip (`vizMode = 10/11/12`)**: 6-Panel pure-black `#000000` mastering strip with inline sub-mode selector (`6-Panel` / `Tonal` / `M+S`) and asymmetric `35 ms` attack / `110 ms` release tonal balance.
  - **7-Module Metering Suite**: VU (`Flat Architectural VU` with strictly bounded needle below `20..3` numerals & `Cream Analog VU` + Peak/Clip LEDs + `Aggressive`/`Fast PPM`/`Classic VU` ballistics), Waveform (6 channel views, 3 color modes, Static/Scrolling loop), Spectrogram (`1024..8192` FFT, `Mel/Log/Linear`, `Classic/Sharp/Sharper`, 88-key `A0..C8` Piano Overlay + Frequency Ruler), Spectrum (`FFT / Color Bars / Both`, dual L/R & M/S trace, `132 dB/s` EDM transient release, `dB | Hz | Note + Cents` HUD, WAV/MP3/FLAC Target Curve picker), Stereometer (`Scaled / Linear / Lissajous` broadcast 45°-rotated Audio Goniometer where mono is strictly vertical + 3-band Correlation Meter), Loudness (`Compact Peak + Badge` & `History Graph` across Momentary/Short-Term LUFS & power-domain Fast/Slow RMS), and Oscilloscope (YIN-CMNDF single-cycle pitch lock).
- **Strictly Separated Always-on-Top Pop-Out Docks (`widgets/popout_dock_shell.dart`)**:
  - **Compact Meter Dock (`780×148`)**: Pure modular scopes (`Meter Bar` default + 10 focused/4-pane scopes), Quick Settings popover, Record and Pause controls.
  - **Studio Strip Dock (`960×156`)**: Dedicated pure-black `#000000` 6-panel horizontal mastering strip with calibrated tonal balance corridors and live Record control.

---

## 5. DSP Effect Lifecycle & 64-bit Double Precision (`ViPERDSP/viper/`)

- **64-bit Internal Audio Bus & Runtime SIMD (`utils/simd/SimdDouble.*`)**: `CViPER4WindowsMFX::APOProcess` converts WASAPI 32-bit `float` frames into a preallocated `std::vector<double>` chunk buffer (`SimdDouble::ConvertFloatToDouble`), runs the full 64-bit `ViPER::process` chain inside a `ScopedFtzDazGuard` RAII MXCSR guard (strictly after `mChildRT` returns), and converts back to 32-bit `float` (`SimdDouble::ConvertDoubleToFloat`) with zero real-time heap allocations. `SimdDoubleAvx2.cpp` (`/arch:AVX2`, `/GL-`) and `SimdDoubleAvx512.cpp` (`/arch:AVX512`, `/GL-`) export zero-STL `extern "C"` leaf kernels dispatched after full CPUID + OS `XCR0` validation so SSE2-only CPUs never execute VEX/EVEX instructions.
- Every effect class calls `Reset()` on both enable and disable transitions so stale delay lines and filter states flush immediately within one audio callback (~10 ms).
- Zero-latency partitioned overlap-save `Convolver` & `VHE` (`PConvDouble` + `DoubleFft`) support 1-ch, 2-ch stereo, and 4-ch true-stereo (`LL/LR/RL/RR`) IRs with invariant `tailAccum` partition caching, 64-bit Lanczos-3 resampling, 3-slot lock-minimized 10 ms cosine crossfade swapping (`activeState` / `fadingOutState` / `retiredState`), CRC deduplication, and zero real-time heap allocations or frees.
- `ParametricEQ` Linear-Phase mode builds a 1024-tap symmetric 64-bit `double` FIR kernel off-RT and processes stereo blocks via fused 2×2 frequency-domain Mid/Side matrix convolution (`[H_LL, H_LR; H_RL, H_RR]`) using `DoubleFft` with zero RT allocations.
- `LiveprogWrapper` runs `EEL_VM` (`e914b46`) internally in 32-bit `float` (`NSEEL_VM_regvar` ABI) with clean `double <-> float` conversion and finite-value clamping, `NSEEL_RAM_ITEMSPERBLOCK` bounds checks, `ValidateApoEelFunction` file-I/O sandboxing, and x64 SEH crash containment inside `audiodg.exe`.
