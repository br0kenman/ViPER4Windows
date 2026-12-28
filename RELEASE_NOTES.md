# ViPER4Windows v2.1.4 (Build 261229) Release Notes

**Release Date:** 2026-12-29
**Version:** `v2.1.4` (`Build 261229`)
**Targets:** Windows 10/11 `x64` Universal (Runtime AVX-512 / AVX2+FMA3 / SSE2) & Native `ARM64` (NEON `float64x2_t` + FMA)

---

## Highlights

### 1. Rate-Adaptive Hybrid Multi-Resolution FFT (Solves 48 kHz vs 192 kHz Lag Automatically)
- **Root Cause Fixed:** Previously, selecting `65536` FFT used a fixed sample count regardless of Windows output sample rate. At `192 kHz`, `65536` samples spanned `341 ms` (`46.9 FPS`), whereas at `48 kHz` the exact same setting spanned `1,365 ms` (`11.7 FPS`), causing severe visual lag on fast EDM bass kicks and vocals for users on standard `48 kHz` audio endpoints.
- **New 3-Tier Asymmetric-Hann Engine (`ViPERDSP/viper/effects/Visualizer.cpp`):**
  - Scales automatically across all sample rates (`44.1 kHz` to `768 kHz`) with zero user tuning required.
  - Uses a right-skewed asymmetric Hann window (`75%` rising / `25%` falling, `0.00 dB` calibrated) for `2x` lower group delay and clean sidelobe rejection.
  - Smooth log-frequency tier blending: **Long** (`20-38 Hz` sub-bass precision) -> **Mid** (`55-220 Hz` punchy EDM kicks) -> **Fast** (`>= 320 Hz` fast vocal/hi-hat transients).
  - Maintains a steady `>= 60 Hz` hop rate with `>= 50%` overlap (`hopSize = clamp(sr/60, 256, fastSize/2)`), rate-normalized peak hold (`0.55 s`) and decay (`16 dB/s`), phase-locked `(L+R)` M/S analysis, staggered Pre-FX evaluation, and **0 real-time heap allocations** inside `audiodg.exe`.
  - Consolidates `ViPER::process()` and `UpdateStreamTelemetry()` into a **single atomic `statsWriteSeq` seqlock commit** per APO callback, triggers `waveformL/R` directly from continuous rate-normalized `stereoRingL/R`, and sharpens 3-band energy (`25 ms`) and correlation (`120 ms`) response.

### 2. VSync-Locked Zero-Rebuild Flutter Rendering & EDM Ballistics
- **VSync Frame Pacing (`viper_state.dart`):** Replaced drifting `16 ms` `Timer.periodic` polling with `SchedulerBinding.scheduleFrameCallback` paced at `12.5 ms` (`0` wakeups when hidden/minimized to tray; tear-free alignment on 60-240 Hz monitors).
- **Single Bulk-Copy Zero-Boxing IPC (`shared_stats_service.dart`):** Replaced 19 per-frame allocations and 2,440 individual `ByteData.getFloat32` reads with one 9.9 KB bulk snapshot copy, in-place finite sanitization, and zero-copy `Float32List.sublistView` views.
- **3-Layer Zero-Rebuild EQ Canvas (`graphic_eq_curve.dart`):** Separated `GraphicEqCurve` into three independent `RepaintBoundary` layers (`_EqSpectrumOverlayPainter` driven by `RepaintSignal` at 60+ Hz, static precompiled-SOS `_StudioEqPainter`, and `_EqHoverHudPainter` driven by `ValueNotifier<Offset?>` with zero `setState` on mouse hover/drag).
- **Zero-Rebuild Metering & Snappy EDM Decay:**
  - `MasterMeterBridge` (`68 dB/s` peak fall, `18 dB/s` hold fall, `34 dB/s` GR fall, cached shaders/slits, ~12 Hz readout throttling with instant idle-to-active flush).
  - `ModularMeterBar` GPU spectrogram upload driven via `RepaintSignal` (zero 60 Hz `setState`).
  - `MeterIngestController` / `VisualizerBar` / `MiniAnalyzer` / `PopOutDockShell`: `132 dB/s` spectrum release at `Smoothing = 0%`, monotonic `Stopwatch` `dt` clamping, `35 ms` Tonal Balance attack (`110 ms` release), and a shared unconditionally stable sub-stepped `VuBallisticsSolver` (`Aggressive`, `Fast PPM`, `Classic VU` selectable in `VU -> General`).

### 3. Broadcast Stereometer, Bounded Flat VU & Studio UI Overhaul
- **Stereometer (`Lissajous` Mode Fixed):** Corrected `Lissajous` to a true 45-degree-rotated broadcast Audio Goniometer (`M` vertical, `S` horizontal, `x = (R-L)/sqrt(2), y = (L+R)/sqrt(2)`) so mono signals stand strictly vertical instead of slanting diagonally at 45 degrees.
- **Flat Architectural VU Needle Bounds:** Fixed needle geometry so the pointer stays strictly below the `20..3` scale numerals and never slashes through bottom `%` markers across all aspect ratios.
- **Bottom Visualizer Tab Order:** Reordered cleanly with **`Meter Bar`**, **`Studio Strip`**, and **`Spectrum`** first.
- **16 WCAG 2.1 AA Themes & Flat Blood Red:**
  - Rebuilt **`Blood Red`** as strictly flat pure Black (`#000000` / `#080808` / `#101010`), pure Red (`#DC0000` / `#FF2424`), and pure White (`#FFFFFF`) text with **zero gradients anywhere** (`noGradients: true`).
  - Expanded to **16 curated themes** across 4 families (`Pro-Audio Console`, `Pure OLED Black`, `Pastel Studio`, `Mastering & Rack Lab`), all verified `>= 4.5:1` WCAG 2.1 AA contrast.
- **Exact `1%` System Volume Arrow Steps:** Added `divisions: 100` to the `MasterMeterBridge` System Volume slider so Left/Right arrow keys step sequentially by exact `1%` (`49% -> 50% -> 51%`).
- **Full `Headphone` & `Speaker` Labels:** Removed all `HP` and `SPK` abbreviations across headers, pages, and tooltips (preserving `HP` strictly where it denotes a High Pass EQ filter).
- **Real `4x TRUE PEAK` Limiter Tooltip:** Verified `SoftwareLimiter.cpp` performs real 4-point Catmull-Rom 4x sub-sample inter-sample peak detection feeding the 256-sample lookahead segment-tree limiter, and added a clear tooltip explaining its DSP function.
- **Retired Global Studio Hotkeys:** Removed the Global Studio Hotkeys card from `Output & Themes` and disabled startup Win32 `RegisterHotKey` registration.

### 4. Upstream `evoeram/equalizerAPO64` Audit & Parser Hardening
- Audited `evoeram/equalizerAPO64` against `TheFireKahuna/equalizerAPO64` (14 commits ahead through `e3d0eaf`).
- Ported defensive EqualizerAPO `.txt` parser validation (`e3d0eaf` shelf slope `(0, 12]` dB clamping and negative-Q handling) plus input size/range hardening into `ViPER4Windows/lib/utils/ddc_math.dart`.

---

## Security & Stability Verification

- **Dual Independent Pre-Release Audits:** Completed full `security-auditor` and `code-reviewer` reviews across C++ APO, Win32 IPC/seqlock, PE hardening, and Flutter UI prior to tagging; all BLOCKER, HIGH, and MEDIUM findings resolved and covered by regression tests.
- **C++ DSP & Real-Time Unit Tests (`verify_simd_dsp.exe`, x64 AVX-512):**
  - `64K @ 48 kHz` refresh rate: `60 updates/sec` (up from `11/sec`).
  - `35 ms 60 Hz` kick burst amplitude: `0.5191` (up from `0.0000`).
  - `25 ms 2 kHz` vocal burst amplitude: `0.5148` (up from `0.0000`).
  - `0 dBFS` steady tone calibration across `35 Hz / 100 Hz / 1 kHz / 10 kHz`: `0.85..0.97`; Mono `30 Hz` `Mid = 0.9989`, `Side = 0.000000` (both 10 ms standard and 3200-frame deep-buffer multi-hop).
  - Real-time heap allocations inside `Visualizer` (64K + M/S) and `ViPER::process`: **`0`**.
- **Flutter Static Analysis & Regression Suite:** `flutter analyze` `0` issues; **`272/272` `flutter test` PASS** (`100%` green, including `v214_audit_and_responsiveness_test.dart`, `antislop_audit_test.dart`, `layout_stability_test.dart`, `scroll_stability_test.dart`).
- **GitHub Actions Multi-Arch CI (`#52394415316`, commit `840342b`):** **2/2 GREEN** (`windows-2025` x64 Universal + `windows-11-arm` Native ARM64 NEON), including elevated live `--autostart` smoke launch with all 6 Flutter/plugin DLLs verified live.
- **PE & Binary Hygiene:**
  - `ViPER4WindowsAPO.dll`: Machine `8664` (x64) & `AA64` (ARM64 NEON, `1,442,816` B), CFG, CET (x64), `/DEPENDENTLOADFLAG:0x800`, System32-only DLL imports (`AVRT.dll`, `ole32.dll`, `KERNEL32.dll`, `ADVAPI32.dll`), zero VEX/EVEX leakage in baseline SSE2 object.
  - `ViPER4Windows.exe`: Machine `8664`, CFG, CET (x64), `/DEPENDENTLOADFLAG:0xA00`, all 6 side-by-side Flutter/plugin DLLs verified, zero unused `dartjni.dll`.
  - Binary scan: `BIN_TM_HITS=0`, `BIN_HYG_HITS=0`, Windows Defender `MpCmdRun.exe` `6/6 EXIT=0` (x64 + ARM64).

---

## Release Assets & SHA-256 Checksums (x64 Universal + Native ARM64)

| Artifact | Arch | Size (Bytes) | SHA-256 |
| :--- | :--- | ---: | :--- |
| `ViPER4Windows_Setup_x64.exe` | x64 Universal (AVX-512 / AVX2+FMA / SSE2) | `16,801,969` | `dfadc92cda3f60f6dc144b9bf0092644ac8232540e91e4b4019db3cb492cc7c0` |
| `ViPER4Windows_Portable_x64.zip` | x64 Universal (APO `PE 8664`) | `15,539,568` | `81160e3ec127c4b726762e1340a1025a9b0549149d71e510bc80a98061d72e17` |
| `ViPER4Windows_Setup_ARM64.exe` | Native ARM64 (NEON `float64x2_t` + FMA) | `16,954,122` | `9dbc41f78df0ca375dd57596e97ac1447a474c16bb65a148a37e3cfc087e9015` |
| `ViPER4Windows_Portable_ARM64.zip` | Native ARM64 (APO `PE AA64`) | `15,769,482` | `95038f2fd8f57284522df1d329e72d4b9b5286e06f50d64497dffd5ae5b5c9f2` |
| `ViPER4WindowsAPO.dll` *(x64)* | x64 Universal | `1,806,336` | `37226f88063fbd0a23a59d908b3eaba5fc5883da1bfcfe9e4e3db5f9b8951b8a` |
| `ViPER4Windows.exe` *(x64)* | x64 Release | `507,904` | `5d39d141c3b9d530fd07decf1f511a3c06dbac935c27b7e9ab4997dba8b0afc1` |
