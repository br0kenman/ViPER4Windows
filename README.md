# ViPER4Windows v2.1.5 (Studio Console Edition)

<p align="center">
  <strong>System-Wide 64-bit Windows Audio Processing Object (APO) & 64-bit Double-Precision Pro-Audio Mastering DSP Console</strong><br>
  <em>An open-source modification unifying ViPER4Windows / ViPERDSP, JDSP4Linux (JamesDSP), DDCToolbox, EEL_VM, libMultivariateOpt, Open-DSP-Toolbox, AutoEq / AutoEq.app, and 64-bit IEEE-754 double-precision SIMD DSP design inspired by equalizerAPO64 inside a self-contained 64-bit Windows MFX APO (`ViPER4WindowsAPO.dll`, zero external runtime DLLs, x64 Universal + Native ARM64) paired with a DAW-grade Flutter desktop console (`ViPER4Windows.exe`).</em>
</p>

<p align="center">
  <img alt="Platform" src="https://img.shields.io/badge/Platform-Windows%2010%2F11%20x64%20%2B%20ARM64-0078D4?style=flat-square&logo=windows">
  <img alt="DSP Engine" src="https://img.shields.io/badge/DSP-64--bit%20Float64%20C%2B%2B20%20SIMD-1E293B?style=flat-square&logo=cplusplus">
  <img alt="Desktop UI" src="https://img.shields.io/badge/GUI-Flutter%20Windows-02569B?style=flat-square&logo=flutter">
  <img alt="Version" src="https://img.shields.io/badge/Release-v2.1.5%20(Build%20261230)-22C55E?style=flat-square">
  <img alt="Hi-Res DAC" src="https://img.shields.io/badge/Hi--Res%20DAC-32--bit%20%2F%20768%20kHz-FF0000?style=flat-square">
</p>

---

## Upstream & Open-Source Attribution (Full Credits)

> **Important Transparency Notice:** This repository is **not** written from scratch as a solo original project. It is an extensive open-source modification, integration, and modernization built upon and combining DSP engines, numerical/math libraries, audio codecs, databases, EEL2 scripts, impulse responses, fonts, and Flutter packages from the upstream authors and communities below. See **[CREDITS.md](CREDITS.md)** for the complete attribution manifest. Full credit belongs to every original author and contributor.

### 1. Core Upstream Repositories

| Upstream Project | Authors / Maintainers | Repository / Link | License / Terms | What Is Used / Adapted in This Fork |
| :--- | :--- | :--- | :--- | :--- |
| **ViPER4Windows** *(upstream base)* & **ViPERDSP** / **ViPERFX_RE** | **Zhuhang**, **ViPER520 (`viper.WYF`)**, **Martmists**, **Iscle**, **llsl (`likelikeslike`)** | [likelikeslike/ViPER4Windows](https://github.com/likelikeslike/ViPER4Windows) · [likelikeslike/ViPERDSP](https://github.com/likelikeslike/ViPERDSP) · [AndroidAudioMods/ViPERFX_RE](https://github.com/AndroidAudioMods/ViPERFX_RE) | **No License / All Rights Reserved** *(personal, non-commercial use only; original DSP IP by Zhuhang & ViPER520)* | Core ViPERDSP signal chain, 64-bit Windows MFX COM APO architecture, preset metadata (`createdAt`/`updatedAt`), and base Flutter GUI foundation. |
| **JDSP4Linux (JamesDSP for Linux)** | **Tim Schneeberger (`@thepbone` / `@timschneeb`)**, **James Fung (`@james34602`)**, **Alberto Salvia Novella** *(PR #302)*, and JDSP4Linux contributors | [Audio4Linux/JDSP4Linux](https://github.com/Audio4Linux/JDSP4Linux) | **GPL-3.0** | Arbitrary Magnitude FIR EQ, Partitioned Convolver integration, Liveprog EEL2 workflow, `DDCData.json` headphone database, 44 upstream `.eel` Liveprog scripts (47 bundled total), BS2B crossfeed port, and 4 bundled 256-frame True-Stereo 4-ch HRTF WAV IRs (`CorredHRTF_Crossfeed.wav`, `CorredHRTF_Surround1.wav`, `CorredHRTF_Surround2.wav`, plus `CorredHRTF_Surround2_Wet64.wav` by Alberto Salvia Novella). |
| **JamesDSPManager** | **James Fung (`@james34602`)**, based on **Antti S. Lankila**'s `DSPManager` *(upstream credits: Joseph Young, Christopher Blomeyer, [ahrion](https://github.com/therealahrion), [Zackptg5](https://github.com/Zackptg5))* | [james34602/JamesDSPManager](https://github.com/james34602/JamesDSPManager) | **GPL-2.0** *(tutorials Apache-2.0)* | Core JamesDSP audio DSP algorithms (`libjamesdsp`) and ViPER-DDC (`.vdc`) cascaded SOS specification. |
| **DDCToolbox** | **Tim Schneeberger (`@timschneeb` / `@thepbone`)** & **James Fung (`@james34602`)** | [timschneeb/DDCToolbox](https://github.com/timschneeb/DDCToolbox) | **GPL-3.0** | RBJ biquad coefficient formulas, Shpak analytic SOS group delay, `.vdc` / `.vdcprj` codec, 40-step Undo/Redo history stack, BW ↔ Q Calculator, Frequency Response CSV export, Shift Frequency transform, and dual-rate quadratic pole stability report. |
| **AutoEq & AutoEq.app** | **Jaakko Pasanen (`@jaakkopasanen`)** | [jaakkopasanen/AutoEq](https://github.com/jaakkopasanen/AutoEq) · [autoeq.app](https://autoeq.app/) | **MIT** | Online headphone measurement database (`INDEX.md` + measured FR CSVs), 12 official AutoEq.app target curves (`targets.json` + `oratory1990 Optimum HiFi`), target shaping pipeline (RBJ bass/treble shelves, log tilt, dual-region smoothing, bi-directional max-slope limiter, preamp offset, Harman preference rating), Custom Parametric EQ builder, Convolution Eq export options (Min/Linear Phase, 16-bit PCM / 32-bit Float, 4096–32768 taps), and 22 equalizer app presets & exporters. |
| **EEL_VM** | **James Fung (`@james34602`)**, **Cockos Incorporated** *(WDL / EEL2)*, **Nullsoft, Inc.** *(NS-EEL)* | [james34602/EEL_VM](https://github.com/james34602/EEL_VM) | **GPL-2.0** *(Cockos WDL zlib-like notice on `fft.c`)* | Real-time EEL2 virtual machine synced through commit `e914b46` (`SVF*`, `IIRSOS*`, `SineS*`, `LatticeBurgLPC*`, `importBinaryDoubleFromStr`, `importFLTFromStr`) with strict `NSEEL_RAM_ITEMSPERBLOCK` bounds hardening, `ValidateApoEelFunction` file-I/O sandbox, and x64 SEH crash containment inside `ViPER4WindowsAPO.dll` *(offline CLI scripts in `EEL_VM/scripts/` are replaced by 3 real-time `@init`/`@sample` Liveprog scripts: `svfFilter.eel`, `freqShifterLive.eel`, `sosFilterLive.eel`)*. |
| **libMultivariateOpt** | **James Fung (`@james34602`)** | [james34602/libMultivariateOpt](https://github.com/james34602/libMultivariateOpt) | **MIT** | Trig-free peaking IIR magnitude optimization methodology (`PracticalExamples/PeakingFit/IIROptimizer.c`) inspiring the built-in DDCToolbox & AutoEq curve fitters. |
| **Open-DSP-Toolbox** | **James Fung (`@james34602`)** | [james34602/Open-DSP-Toolbox](https://github.com/james34602/Open-DSP-Toolbox) | **GPL-3.0** | Reference biquad pole-radius stability verification and Q / octave-bandwidth math. |
| **equalizerAPO64** & **equalizer-apo-64** | **TheFireKahuna**, **evoeram**, **chebum**, **Jonas Thedering** *(EqualizerAPO 1.4.2)*, **Christian Borss** *(libHybridConv)* | [TheFireKahuna/equalizerAPO64](https://github.com/TheFireKahuna/equalizerAPO64) · [evoeram/equalizerAPO64](https://github.com/evoeram/equalizerAPO64) · [chebum/equalizer-apo-64](https://github.com/chebum/equalizer-apo-64) · [EqualizerAPO](https://sourceforge.net/projects/equalizerapo/) | **GPL-2.0-or-later** *(libHybridConv: **LGPL-2.0-or-later**)* | Architectural blueprint for end-to-end 64-bit IEEE-754 `double` internal APO DSP processing (WASAPI 32-bit float boundary conversion -> 64-bit double bus -> 32-bit float output), `/fp:precise` numerical accuracy, runtime-dispatched x64 SSE2 / AVX2+FMA / AVX-512 & native ARM64 NEON (`float64x2_t` + FMA) SIMD kernels, partitioned 64-bit planar FMA convolution with invariant tail-MAC caching, defensive BiQuad shelf-slope `(0, 12]` / negative-Q validation (`e3d0eaf`), and ParametricEQ `.txt` + numbered vertical rack compatibility *(implemented cleanly from scratch with zero external `libfftw3`/`libsndfile`/`muparserx` DLL dependencies)*. |
| **SpleeterRT** *(research reference only)* | **James Fung (`@james34602`)** | [james34602/SpleeterRT](https://github.com/james34602/SpleeterRT) | **GPL-3.0** | **Not integrated into `ViPER4WindowsAPO.dll`**: Intel MKL + 4 heavy U-Net neural stem models (>100 MB) and high STFT latency are unsuitable for Windows' real-time `audiodg.exe` APO host. |

### 2. Embedded C / C++ DSP, Math & Codec Sub-Libraries (`ViPERDSP/`)

| Component | Authors / Copyright Holders | Source / Link | License | Role in `ViPER4WindowsAPO.dll` |
| :--- | :--- | :--- | :--- | :--- |
| **pffft** & **FFTPACKv5** | **Julien Pommier** (2013) · **Dr. Paul Swarztrauber / UCAR-NCAR** (1985 / 2004) | [jpommier/pffft](https://bitbucket.org/jpommier/pffft) | **FFTPACKv5 BSD-like** | SIMD Fast Fourier Transform engine used for real-time 60 fps GUI spectrum metering (`Visualizer.cpp`), alongside the self-contained 64-bit `DoubleFft` + `PConvDouble` SIMD engine for audio-path Linear-Phase EQ, ArbFIR synthesis, Convolver, and VHE. |
| **BS2B** *(Bauer Stereophonic-to-Binaural DSP)* | **Boris Mikhaylov** *(ported via JDSP4Linux `bs2b.c`)* | [bs2b.sourceforge.net](http://bs2b.sourceforge.net/) | **MIT** | Headphone crossfeed processor (`ViPERDSP/viper/effects/BS2B.*`). |
| **Freeverb** (`CRevModel`) | **Jezar at Dreampoint** | Classic Freeverb reference | **Public Domain** | Schroeder comb/allpass room reverberation architecture (`ViPERDSP/viper/utils/CRevModel.*`). |
| **WDL / NS-EEL / `djbfft`** | **Cockos Incorporated** (2004–2013) · **Nullsoft, Inc.** (1999–2003) · **D. J. Bernstein** (1999) | [REAPER / WDL](https://www.cockos.com/wdl/) | **zlib-like / GPL-2.0** | Core EEL2 compiler, runtime VM (`nseel-compiler.c`, `nseel-ram.c`), and `fft.c` FFT routines. |
| **libsamplerate** | **Erik de Castro Lopo** (2002–2021) · **James Fung** (2023) | [libsndfile/libsamplerate](https://github.com/libsndfile/libsamplerate) | **BSD-2-Clause** | High-quality sinc & linear sample-rate conversion inside EEL `numericSys` (`src_sinc.c`, `src_linear.c`, `samplerate.c`). |
| **HPA (High Precision Arithmetic) Library** | **Daniel A. Atkinson** (2000) · **Ivano Primi** (2004) | `ViPERDSP/viper/effects/eel/numericSys/HPFloat/` | **LGPL-2.1+** | Extended-precision floating-point & complex arithmetic for EEL filter synthesis. |
| **SOLVOPT v1.2** | **Alexei Kuntsevich & Franz Kappel** (1997, University of Graz) | `ViPERDSP/viper/effects/eel/numericSys/solvopt.c` | **Academic / Free** | Modified Shor's r-algorithm nonlinear solver used by EEL filter design routines. |
| **dr_libs** (`dr_wav`, `dr_flac`, `dr_mp3`) & **minimp3** | **David Reid (`@mackron`)** · **lieff** *(minimp3)* | [mackron/dr_libs](https://github.com/mackron/dr_libs) · [lieff/minimp3](https://github.com/lieff/minimp3) | **Public Domain / MIT-0** | Single-header WAV/FLAC/MP3 decoders embedded in `EEL_VM` and in the native Target Curve analyzer (`windows/runner/target_curve_decoder.cpp`, zero `mfplat.dll` dependency). |
| **stb_sprintf** | **Jeff Roberts / RAD Game Tools** *(stb)* | [nothings/stb](https://github.com/nothings/stb) | **Public Domain / MIT** | Allocation-free formatting inside EEL2 runtime (`stb_sprintf.h`). |
| **dirent for Windows** | **Toni Ronkko (`@tronkko`)** (1998–2019) | [tronkko/dirent](https://github.com/tronkko/dirent) | **MIT** | POSIX `dirent.h` compatibility header for MSVC builds. |
| **Numeric Utilities** | **Jenkins & Traub** (`cpoly.c` complex root finder) · **Makoto Matsumoto & Takuji Nishimura** (`MersenneTwister.c` MT19937) | `ViPERDSP/viper/effects/eel/numericSys/` | **Public / Classic Algorithms** | Polynomial root-finding & PRNG primitives inside `EEL_VM`. |

### 3. Bundled Liveprog EEL2 Script Authors (`ViPER4Windows/assets/liveprog/`, 47 Scripts)

All 44 upstream `.eel` scripts bundled from **JDSP4Linux / JamesDSP** retain their original author headers, accompanied by 3 new real-time `EEL_VM` `e914b46` scripts (`svfFilter.eel`, `freqShifterLive.eel`, `sosFilterLive.eel`):
- **James Fung (`@james34602`)**: Core FFT convolution, STFT filter/CentreCut/Denoiser, polyphase filterbank, Butterworth/FIRLS, Hadamard reverb, fractional delay, and EEL2 example scripts.
- **Tim Schneeberger (`@thepbone`)**: `depthsurround.eel`, `dynamicbass.eel` *(with VipersAudio)*, `viper_dynamicbass.eel` *(with VipersAudio)*, `lowpass.eel`, `metallic-reverb.eel`, `phaseshifter.eel`.
- **Cockos Incorporated** *(GPL)*: `dc_remove.eel` *(based on **Steve Harris**'s [plugin.org.uk](http://plugin.org.uk/) DC filter algorithm)*, `delayChorus.eel`, `pitchDownshift.eel`.
- **Daniel Arena (`remaincalm.org`)** *(GPL)*: `audioGlitchGenerator.eel` (Avocado Ducking Glitch Generator), `lofiDistortionMangler.eel` (Paranoia Mangler).
- **Scott Stillwell (`SStillwell`) & Till**: `autoWideness.eel` *(RBJ cookbook filter)*.
- **Philip S. Considine (`IXix`)** *(GPL-3.0)*: `stereoPhaseInvert.eel` (Channel Polarity Control).
- **LOSER (Michael Gruhn)**: `stereoFieldManipulator.eel`.
- **`@aliasing`**: `harmonicbass.eel` (Harmonic Bass Enhancer).
- **`djneba`**: `highpass200Hz.eel` *(adapted from `@thepbone`'s `lowpass.eel`)*.
- **MusicDSP.org Community**: Reference waveguide delay, 6-stage phaser, and stereo-width transformation matrix implementations (`metallic-reverb.eel`, `phaseshifter.eel`, `stereowide.eel`).

### 4. Acoustic Research, Standards & Measurement Communities
- **Robert Bristow-Johnson (RBJ)**: Audio EQ Cookbook digital biquad & Q-shelf filter design equations.
- **Dale J. Shpak**: Analytic second-order-section (SOS) group-delay evaluation.
- **ITU-R BS.1770-4 / EBU R128**: K-weighting loudness integration (`KWeighting.h`) and 4× oversampled True-Peak ISP metering.
- **ISO 226:2003**: Fletcher-Munson equal-loudness contour modeling (`FletcherMunson.h`).
- **Sean Olive & Harman International**: Harman Over-Ear & In-Ear target research and Preference Rating model.
- **Headphone / IEM Measurement & Target Communities** *(referenced via AutoEq & Hangout.Audio)*: **Jaakko Pasanen** ([AutoEq](https://github.com/jaakkopasanen/AutoEq) / [autoeq.app](https://autoeq.app/)), **Crinacle** ([Hangout.Audio](https://graph.hangout.audio/) / [eq.hangout.audio](https://eq.hangout.audio/)), **oratory1990** ([r/oratory1990](https://www.reddit.com/r/oratory1990/wiki/index/list_of_presets/)), **Headphones.com / Listener** (`JM-1` / `PopAvg-DF`), **Innerfidelity (Tyll Hertsens)**, **RTINGS**, **SoundGuys**, **Reference Audio Analyzer**, **Headphone.com**, **Etymotic**, and **LMG**.

### 5. Flutter Desktop Packages, Fonts & Packaging Tooling

| Package / Tool | Author / Maintainer | Link | License |
| :--- | :--- | :--- | :--- |
| **Flutter & Dart SDK** | Google & Flutter Contributors | [flutter/flutter](https://github.com/flutter/flutter) | **BSD-3-Clause** |
| **fluent_ui** & **system_theme** | Bruno D'Luka (`@bdlukaa`) | [bdlukaa/fluent_ui](https://github.com/bdlukaa/fluent_ui) · [bdlukaa/system_theme](https://github.com/bdlukaa/system_theme) | **BSD-3-Clause** |
| **window_manager** | LeanFlutter | [leanflutter/window_manager](https://github.com/leanflutter/window_manager) | **MIT** |
| **system_tray** | antler119 | [antler119/system_tray](https://github.com/antler119/system_tray) | **MIT** |
| **provider** | Remi Rousselet | [rrousselGit/provider](https://github.com/rrousselGit/provider) | **MIT** |
| **file_picker** | Miguel Ruivo | [miguelpruivo/flutter_file_picker](https://github.com/miguelpruivo/flutter_file_picker) | **MIT** |
| **win32** | Tim Sneath & Halil Durmus | [halildurmus/win32](https://github.com/halildurmus/win32) | **BSD-3-Clause** |
| **flutter_volume_controller** | yosemiteyss | [yosemiteyss/flutter_volume_controller](https://github.com/yosemiteyss/flutter_volume_controller) | **MIT** |
| **http**, **ffi**, **path**, **path_provider**, **intl**, **flutter_lints** | Dart & Flutter Teams | [pub.dev](https://pub.dev/) | **BSD-3-Clause** |
| **Inter Font** (`assets/fonts/Inter.ttf`) | The Inter Project Authors / **Rasmus Andersson** | [rsms/inter](https://github.com/rsms/inter) | **SIL OFL 1.1** |
| **Inno Setup 6** | **Jordan Russell & Martijn Laan** | [jrsoftware.org](https://jrsoftware.org/isinfo.php) | **Inno Setup License** |

### 6. Open-Source Format Compatibility & UI Workflow
- **[Hangout.Audio](https://graph.hangout.audio/) / [eq.hangout.audio](https://eq.hangout.audio/)**: Bidirectional Share PEQ URL format compatibility, 4-rig measurement workflow (`EQ Tool`, `B&K 5128`, `IEC 711`, `GRAS 43AG-7`), and DF-compensated plot ergonomics.
- **EqualizerAPO** *(Jonas Thedering, **GPL-2.0-or-later**)*, **equalizer-apo-64** *(chebum, **GPL-2.0-or-later**)*, **equalizerAPO64** *(TheFireKahuna & evoeram, **GPL-2.0-or-later**)*, & **libHybridConv** *(Christian Borss, **LGPL-2.0-or-later**)*: ParametricEQ `.txt` import/export compatibility, numbered vertical rack signal-chain workflow, and the 64-bit IEEE-754 `double` + AVX2/AVX-512 & ARM64 NEON SIMD internal APO DSP design.

> **Licensing Reminder:** Because the upstream ViPER4Windows / ViPERFX_RE DSP base carries no permissive open-source redistribution license (personal, non-commercial use only) while integrated JamesDSP/DDCToolbox/EEL_VM/EqualizerAPO-inspired components are GPL-2.0-or-later/GPL-3.0, HPA/libHybridConv concepts are LGPL-2.0-or-later/LGPL-2.1+, and AutoEq/libMultivariateOpt/BS2B/Flutter packages are MIT/BSD-3-Clause/SIL OFL, treat this modified build strictly for **personal, non-commercial study and desktop audio use**, and retain all upstream attribution and license notices.

---

## Architecture at a Glance

```text
┌──────────────────────────────────────────────────────────────────────────────────┐
│  ViPER4Windows.exe (Flutter Windows Studio Console + Pure Win32 FFI Automation)  │
│  • 16 Calibrated Studio, Pure OLED Black, Pastel & Mastering Lab Themes (AA)     │
│  • 12 Visualizer Modes + 5-Preset Modular Meter Bar + 6-Panel Studio Strip      │
│  • VSync 12.5 ms Frame-Paced Telemetry & Zero-Rebuild 3-Layer EQ Canvas         │
│  • Native WASAPI Loopback 24-bit WAV Recorder & dr_libs Target Curve Picker     │
│  • Zero-Wakeup Tray/--autostart Sleep & Offstage TickerMode 60 fps Isolation     │
│  • Isolate-Backed 10,000+ File Engine + Continuous Virtualized Scrolling         │
│  • Interactive Mastering EQ Canvas (Live Pre/Post FFT, Piano Roll, Peak Finder)  │
│  • Dual-Workflow AutoEQ Studio: Hangout.Audio 4-Rig Suite + Official AutoEq.app  │
│  • DDCToolbox (Undo/Redo + BW↔Q Calc + CSV FR + Shift Hz + Dual-Rate Stability)  │
│  • Convolver IR Studio (EQ→IR Synth + Editor + 4 Bundled 4-Ch True-Stereo HRTFs) │
│  • Liveprog EEL2 IDE (47 Bundled Scripts, EEL_VM e914b46) + V4A Auto-Converter   │
│  • Pure Win32 FFI System Integration (Zero PowerShell/VBS, AV-Clean)             │
└─────────────┬────────────────────────────────────┬───────────────────────────────┘
              │ Lock-Free Seqlock SHM (IPC)        │ BulkData v2 (8 MB 4-Slot SHM)
              │ • ViPER4Windows_Params (1392 B)    │ • Slot 0: ViPER-DDC (512 KB)
              │ • ViPER4Windows_Stats_v4           │ • Slot 1: Convolver (6 MB)
              │   (9916 B, Single-Commit 60+ fps   │ • Slot 2: ArbEq FIR (512 KB)
              │    + Hybrid Multi-Res FFT)         │ • Slot 3: Liveprog (1 MB)
              │ • ViPER4Windows_LiveprogConsole    │
              ▼                                    ▼
┌──────────────────────────────────────────────────────────────────────────────────┐
│  ViPER4WindowsAPO.dll (64-bit Windows MFX COM APO inside audiodg.exe)            │
│  • End-to-End 64-bit IEEE-754 Double Internal DSP Bus (44.1 kHz – 768 kHz)       │
│  • Runtime-Dispatched SIMD Kernels: SSE2 / AVX2+FMA3 / AVX-512 / ARM64 NEON     │
│  • Self-Contained DoubleFft + PConvDouble (Tail-MAC Cache + 10ms Cosine Swap)    │
│  • Zero External Runtime DLLs • /fp:precise • /guard:cf • Scoped FTZ/DAZ Guard   │
│  • MMCSS "Audio" Priority Watcher • Deferred Probe Init • Zero RT Heap Allocs    │
│  • x64 SEH + File-I/O Sandbox for EEL2 Liveprog Scripts (32-bit Float EEL_VM)    │
│  • 4× True-Peak ISP Limiter + 53-bit Shaped Dither • 8-Stage Signal Chain        │
└──────────────────────────────────────────────────────────────────────────────────┘
```

---

## Key Features

### 0. Native Bluetooth A2DP Stereo Support, Windows 11 `IAudioSystemEffects2` & Clean MFX Registration (`v2.1.5`)
- **Full Bluetooth A2DP Speaker & Headphone APO Support (`BthA2dp.sys` & Third-Party A2DP Drivers)**:
  - **Root Cause Fixed (Bluetooth Idle Bug)**: Previous versions opened `FxProperties` with `KEY_SET_VALUE` only (without `KEY_QUERY_VALUE`), causing `RegQueryValueExW` to fail with `ERROR_ACCESS_DENIED` so `PKEY_MFX_ProcessingModes_Supported_For_Streaming` was never populated on Bluetooth A2DP endpoints (`BthA2dp.sys`, e.g., Sony SRS-XB43, WH-1000XM4/5, JBL, Bose, AirPods, Qudelix-5K). Endpoints appeared "Registered" in the UI while Windows `audiodg.exe` stayed 100% idle.
  - **5 Standard Windows 10/11 Render Processing Modes (`ksmedia.h`)**: Populates `Default`, `Media`, `Movie`, `Communications`, and `Notification` (intentionally excluding `RAW` so explicit raw-bypass streams remain uncolored) on every registered endpoint, plus `PKEY_FX_Association` (`GUID_NULL`), `PKEY_ItemNameDisplay` (`ViPER4Windows`), and `PKEY_AudioEndpoint_Disable_SysFx = 0` (`ENDPOINT_SYSFX_ENABLED`).
  - **TrustedInstaller Parent-Key ACL Fallback & Clean MFX-Only Registration**: Safely creates `FxProperties` on fresh Bluetooth endpoints whose parent `Render\{GUID}` key is TrustedInstaller-owned (fail-closed DACL merge preserving `LOCAL SERVICE` / `Users` ACEs), registers cleanly in MFX-only single (`,6`) or OEM-preserving `CompositeFX` (`,14`) mode without ever mixing `,6` and `,14` simultaneously, filters out `CLSID_NULL` placeholders, cleans legacy duplicate SFX/child-APO entries, and synchronizes all registry writes through a dedicated worker thread with clean shutdown teardown.
  - **`IAudioSystemEffects2::GetEffectsList` & `APOInitSystemEffects3` (`ViPER4WindowsAPO.dll`)**: Upgrades `CViPER4WindowsMFX` to expose `IAudioSystemEffects2` reporting `AUDIO_EFFECT_TYPE_EQUALIZER` (`ksmedia.h`) with exact `APOInitSystemEffects3` / `v2` / `v1` size dispatch so Windows 10/11 endpoints without an OEM child APO (including inbox `BthA2dp.sys`) recognize and activate ViPER4Windows during discovery and streaming.
  - **Driver Status Bluetooth Diagnostics & 1-Click `Repair`**: Flags endpoints registered by older versions that are missing streaming processing modes, have Windows Audio Enhancements turned OFF, or carry legacy duplicate/conflicting slots, tags `BLUETOOTH` Stereo vs `BT HANDS-FREE` call profiles distinctly, ensures APO COM metadata and `DisableProtectedAudioDG` on single-device clicks (fixing Portable builds & post-Windows-Update resets), and preserves OEM `CompositeFX` chains cleanly on uninstall.
  - *Note on Bluetooth Codec Selection*: ViPER4Windows processes audio in user-mode WASAPI 32-bit float -> 64-bit double DSP directly above the active Bluetooth A2DP driver (works with both Windows inbox `BthA2dp.sys` and third-party WHQL-signed A2DP drivers such as Alternative A2DP Driver; ViPER4Windows does not replace Windows' Ring-0 kernel Bluetooth codec driver).

### 1. Rate-Adaptive Hybrid Multi-Res FFT, Zero-Rebuild 60+ FPS Visualizers, 16-Theme Suite & 64-bit Float64 SIMD DSP (`v2.1.4`)
- **Rate-Adaptive Hybrid Multi-Resolution FFT (`v2.1.4`)**: Fixes the 48 kHz vs 192 kHz visualizer latency gap automatically across all Windows sample rates (`44.1..768 kHz`) even when `65536` FFT is selected. Runs a 3-tier asymmetric Hann window (`75%` rising / `25%` falling, `0.00 dB` calibrated) at a steady `>= 60 Hz` hop with `>= 50%` overlap (`Long` 20–38 Hz sub-bass, `Mid` 55–220 Hz EDM kick, `Fast` ≥320 Hz vocals & transients), phase-locked `(L+R)` M/S computation, staggered Pre-FX evaluation, rate-normalized `stereoRing`-triggered waveforms, single atomic `statsWriteSeq` commit per APO callback, and **zero real-time heap allocations**.
- **VSync-Paced Zero-Rebuild Rendering & EDM Ballistics (`v2.1.4`)**: Replaces drifting `16 ms` timers with VSync-locked `SchedulerBinding.scheduleFrameCallback` (`12.5 ms` pacing, zero idle/tray wakeups), single bulk-copy zero-boxing `Float32List.sublistView` IPC, 3-layer `RepaintBoundary` EQ Canvas (precompiled SOS stages, zero `setState` on hover/FFT), `132 dB/s` EDM transient spectrum release, shared sub-stepped `VuBallisticsSolver` (`Aggressive` / `Fast PPM` / `Classic VU`), `35 ms` Tonal Balance attack, and `RepaintSignal`-driven GPU spectrogram uploads.
- **Broadcast Stereometer, Bounded Flat VU & Studio Polish (`v2.1.4`)**:
  - **Stereometer (`Lissajous` mode)**: 45°-rotated broadcast Audio Goniometer (`M` vertical, `S` horizontal) so mono signals sit strictly vertical instead of tilted 45° diagonally.
  - **Flat Architectural VU**: Needle strictly bounded below `20..3` numerals and above bottom `%` markers across every aspect ratio.
  - **16 WCAG 2.1 AA Themes & Flat Blood Red**: 4 curated families (`Pro-Audio Console`, `Pure OLED Black`, `Pastel Studio`, `Mastering & Rack Lab`) with a strictly flat gradient-free `#000000` / `#DC0000` / `#FFFFFF` `Blood Red` skin.
  - **Studio Ergonomics**: Clean bottom visualizer tab order (`Meter Bar`, `Studio Strip`, `Spectrum` first), exact `1%` System Volume arrow-key steps (`divisions: 100`), full `Headphone` / `Speaker` labels everywhere (no `HP`/`SPK` abbreviations), informative `4× TRUE PEAK` DSP tooltip, retired Global Win32 Hotkeys, and defensive EqualizerAPO `.txt` shelf-slope/negative-Q parser validation (`evoeram/equalizerAPO64` `e3d0eaf`).
- **Full 64-bit `double` Internal Audio Pipeline**: WASAPI 32-bit `float` frames are widened to 64-bit IEEE-754 `double` at APO entry via SIMD, processed across all 30 DSP modules & utilities (Parametric EQ, ViPER-DDC, DynamicEQ, ArbEQ, Convolver, VHE, FET Compressor, 5-Band MBC, Reverberation, Tube/AnalogX, Bass/Clarity, Limiter, etc.) with `-300+ dB` internal quantization headroom (verified `< -160 dBFS` noise floor across extreme `-30 dB -> 10-band high-Q PEQ @ 192 kHz -> +30 dB` gain staging), and narrowed back to 32-bit `float` at WASAPI output.
- **Universal x64 Runtime SIMD Dispatch + Native ARM64 NEON**:
  - **x64 Universal build** (`ViPER4Windows_Setup_x64.exe` / `ViPER4Windows_Portable_x64.zip`): single binary with full CPUID + OS `XCR0` runtime detection and isolated per-file `/arch:AVX2` + `/GL-` and `/arch:AVX512` + `/GL-` translation units (zero VEX/EVEX instruction leakage into SSE2 code paths). Automatically selects the fastest safe ISA on every CPU with zero risk of choosing the wrong installer.
  - **Native ARM64 build** (`ViPER4Windows_Setup_ARM64.exe` / `ViPER4Windows_Portable_ARM64.zip`): compiled natively for Windows on ARM (`audiodg.exe` ARM64) with hand-tuned 64-bit `float64x2_t` AArch64 NEON + FMA (`vfmaq_f64`/`vfmsq_f64`) kernels across audio bus conversion, FFT butterflies, complex planar MAC, `MultiBiquad`, and `ViPERDDC`.

| Build Package | Active SIMD Tier | Supported CPUs |
| :--- | :--- | :--- |
| **`x64` Universal** *(auto-dispatched)* | **AVX-512** | Intel 9th–11th Gen (Rocket/Tiger/Ice Lake & Xeon/HEDT with AVX-512; disabled on Intel 12th Gen+ consumer CPUs), AMD Ryzen 7000+ (Zen 4 / Zen 5+) |
| **`x64` Universal** *(auto-dispatched)* | **AVX2 + FMA3** | Intel 4th Gen Haswell (2013) onwards (including 12th–15th Gen / Core Ultra), AMD Excavator (2015) & Ryzen 1000–5000+ |
| **`x64` Universal** *(auto-dispatched)* | **SSE2** *(automatic fallback)* | Pre-2013 Intel x64 CPUs, AMD Piledriver / Bulldozer, or VMs without full AVX2+BMI2+FMA3/XCR0 |
| **`ARM64` Native** | **ARM64 NEON (`float64x2_t` + FMA)** | Windows 11 on ARM (Qualcomm Snapdragon X Elite / X Plus / 8cx, Apple Silicon VMs, ARM64 laptops) |

- **Self-Contained 64-bit `DoubleFft` & `PConvDouble`**: Pure C++20 64-bit real FFT and zero-latency partitioned overlap-save convolver with planar FMA complex MAC, invariant `tailAccum` partition caching, adaptive partition sizing (`512..4096`), 64-bit Lanczos-3 IR resampling, and a 10 ms zero-RT-free cosine crossfade swap on live IR switching, with **zero external runtime DLLs** (`libfftw3`, `libsndfile`, `muparserx` not needed).
- **2×2 Mid/Side Linear-Phase FIR EQ**: Zero-RT-allocation 64-bit overlap-add Linear-Phase Parametric EQ with fused `[H_LL, H_LR; H_RL, H_RR]` M/S matrix convolution and off-RT kernel rebuild.
- **Live Pipeline Telemetry & Honest EEL_VM Scope**: The top header badge (zero duplicate `192k` or status LEDs) and `Driver Status -> Active Audio Pipeline` display real WASAPI PCM rate alongside live `APO DSP Time (ms)`, `Live Output Peak (dBFS)`, and measured `APO Callback Rate (Hz / fr/s)` (zero fake VBR kbps, `0.0px` layout stability, offstage-paused), plus active 64-bit SIMD tier (`FLOAT64_DSP | AVX512` / `AVX2+FMA` / `SSE2` / `NEON`). Note: `Liveprog` user `.eel` scripts continue executing inside the 32-bit float `EEL_VM` (`NSEEL_VM_regvar`) SEH sandbox with clean `double <-> float` boundary conversion and finite-value clamping.
- **Unified Modular Metering & Per-Visualizer Settings (`v2.1.3`)**: 1–7 simultaneous active meter modules (`Spectrogram`, `Waveform`, `Loudness` with **AES-17 `RMS +3: Fast/Slow`**, `Stereometer` with 5 Unipolar/Bipolar/Lissajous modes + noise-gated `Normalize` + `Guides`, `VU` `Style 1` Flat / `Style 2` Curved Arc + `LRmax`, `Oscilloscope`, `Spectrum` with `FFT`/`Color Bars`/`Both` + real `Tilt` + dynamic `Range`/`Center` + optional `Threshold`/`Thresh Follows Slope` + Target Curve `Offset`/`±Spread`), **14 scientific Color Maps** (zero commercial trademarks), draggable resize dividers, `< ▲ >` reorder/solo pills, interactive zero-`setState` hover crosshairs (`Waveform` `-dB`/`s`, `Spectrum` `dB | Hz | Note ± Cents`, `Spectrogram` `Hz | Note | s`), unified `VisualizerSettingsDrawer` synchronized across Studio, Compact Meter Dock (with upward auto-expand), and Studio Strip Dock, plus Win32 multi-monitor `Reposition ▾` (`Top` / `Bottom` / `Move To Display`).
- **Studio Ergonomics & Backup (`v2.1.2`)**: Neutral `0.0 dB` gain formatting (no `+0.0 dB`), magnetic center detents & double-click/`0` reset, full keyboard-arrow stepping (`Arrow`, `Shift+Arrow`, `PageUp/PageDown`, `Home/End`) across sliders, knobs, and numeric input dialogs, Hi-Res `32K` FFT tooltip guidance, 100 ms preset-stepping BulkData debounce, non-intrusive missing IR/DDC warnings, **1-Click Full Studio Backup/Restore (`.zip`)**, and **Auto-Remember Profile per Audio Endpoint** (Headphone/Speaker mode + preset + DSP settings).

### 2. Mastering Equalizer Suite (Zero-Latency / Natural 2× OS / Linear FIR)
- **3 Selectable Phase Engines**: Classic Minimum-Phase (`0 ms`), **Natural-Phase 2× Oversampled**, and **Linear-Phase 1024-tap Symmetric FIR**.
- **Per-Band Mid/Side Routing**: Independent `Stereo | Mid | Side | Left | Right` per band with `M/S/L/R` node indicators.
- **Variable Filter Slopes (`6 / 12 / 24 / 36 / 48 dB/oct`)**, **Baxandall Tilt Shelf**, **Per-Band Bypass (`Ctrl+Click`)**, **Master EQ Gain Scale (`-200%..+200%`)**, **Invert Curve**, and **Pink-Weighted EQ Auto-Gain**.
- **Interactive Studio Canvas**: Live Pre/Post Dual FFT + Thermal Heatmap, **Alt+Drag Band Solo**, **Interactive Piano Roll (`C0..G10`)**, Spectrum Freeze, Smart Resonance Peak Finder, 10-Band Parameter Matrix view, and EqualizerAPO `.txt` Import/Export.
- **Clean Single Power Toggle Rule**: Every DSP module and EQ sub-engine (`Parametric EQ`, `Dynamic EQ`, `Arbitrary FIR`) exposes exactly one clear `ToggleSwitch` + `ON`/`OFF` indicator.

### 3. Dual-Workflow AutoEQ Studio (`Hangout.Audio` + `AutoEq.app`)
- **Hangout.Audio 4-Tool Suite**:
  - `EQ Tool` (Easy EQ + Flatten + Sub-Band Acoustic Guide), `IEM (5128)`, `IEM (711)`, and `Headphones (43AG-7)` with **46 built-in offline calibrated headphone/IEM profiles** and **33 Hangout/studio target curves**.
  - Bidirectional Hangout.Audio & Squig.link Share URL importer/exporter, DF-compensated plotting, preference tolerance envelope, and live 8,855+ online AutoEq GitHub database lookup.
- **Official `AutoEq.app` Studio Mode**:
  - **12 official without-bass AutoEq.app targets** (`AutoEq in-ear`, `Harman in-ear 2019`, `Harman over-ear 2018`, `JM-1 with Harman filters`, `Diffuse Field 5128 (-1 dB/oct)`, `LMG 5128 0.6 without bass`, `HMS II.3 AutoEq in-ear`, `HMS II.3 Harman in-ear 2019`, `HMS II.3 Harman over-ear 2018`, `crinacle EARS + 711 Harman over-ear 2018`, `oratory1990 Optimum HiFi over-ear`, `Flat`) with automatic target-specific bass shelf defaults (preventing double bass boost).
  - Full AutoEq.app processing pipeline: RBJ Low/High Shelf shaping (`Gain / Fc / Q`), log tilt (`632.46 Hz` pivot), dual-region octave smoothing (`windowSize` + `trebleWindowSize` across `trebleFLower..trebleFUpper`), `min_mean_error` (`100 Hz..10 kHz`), `trebleGainK`, bi-directional positive-slope `maxSlope` limiter, positive `maxGain` cap, custom Sound Signature CSV (+ `Use Current Error`), reusable Sound Profiles (`autoeq_sound_profiles.json`), and **Sean Olive / Harman Preference Rating** (Raw vs Equalized).
  - **22 Equalizer App Presets & Exporters**: EqualizerAPO Parametric & Graphic, Wavelet 127-band (`-0.2 dB` headroom), Peace, EasyEffects, 10-band & 31-band fixed-band Graphic EQ, Spotify 6-band, SoundSource (`LS`/`PK`/`HS`), Qudelix-5K, Poweramp, AUNBandEq (`fs=192 kHz`, Width in octaves), Rockbox (`.cfg`, 1-based `peak filter 1..8`), Voicemeeter (`.xml`, 6 cells across channels 1..8), Ears Chrome Extension (`.json`), Moondrop Free DSP, Neutron, USB Audio Player PRO, MiniDSP 2x4HD, **Custom Parametric Eq Builder** (add/remove `LS`/`PK`/`HS` slots & edit `Fc`/`Q`/`Gain` bounds), **Convolution Eq WAV** (`Minimum-Phase` / `Linear-Phase`, `32-bit Float` / `16-bit PCM`, `4096–32768 taps`), and ViPER-DDC (`.vdc`), plus a direct **Preamp Offset (`-12..+6 dB`)** control.
- **One-Click Live Apply**: Send directly to **Parametric EQ** (with explicit `>10`-band truncation guard), **8192-tap ArbEQ**, **ViPER-DDC (`.vdc`)**, or **Convolver IR (`.wav` Min-Phase / Linear-Phase)**.

### 4. DDCToolbox & Convolver IR Studio
- **DDCToolbox**: Unlimited cascaded biquads (13 filter types), live Magnitude / Phase / **Shpak Group Delay (ms)** plots, **40-step Undo/Redo**, **BW ↔ Q Calculator**, **Frequency Response CSV Export**, `Duplicate`, `Sort Hz`, **Shift Frequency (`Offset Hz` / `Scale ×`)**, **Dual-Rate (`44.1 kHz` + `48 kHz`) + Float32 APO Pole Stability Report**, `.vdc` / `.vdcprj` (with custom SOS preservation) / `ParametricEQ.txt` codec, and bounded IIR Curve Auto-Fitter.
- **Convolver IR Studio**: Minimum-Phase (real-cepstrum Hilbert) & Linear-Phase WAV IR synthesizer (`44.1..192 kHz`, `2048..32768 taps`, 32-bit Float & 16-bit PCM), IR silence trimmer/normalizer/editor, Schroeder RT60 acoustic analyzer, and **4 bundled JDSP4Linux True-Stereo 4-Channel HRTF WAVs** (`CorredHRTF_Crossfeed.wav`, `CorredHRTF_Surround1.wav`, `CorredHRTF_Surround2.wav`, `CorredHRTF_Surround2_Wet64.wav`) with 4-channel ITD protection.

### 5. Calibrated 6-Panel Studio Strip, Compact Meter Dock & 10,000-File Runtime Stability
- **Calibrated 6-Panel Pure-Black Studio Strip**:
  1. **dB-Domain Monochrome Spectrogram** (`-64..0 dBFS` + `+2.5 dB/oct` perceptual tilt, 256-entry LUT, zero per-cell allocations).
  2. **Mid + Side RGB Waveform** (exact `stereoL/R` + `(pL±pR)/2` peak floor with pink-weighted spectral RGB).
  3. **Short-Term Zero-Crossing Oscilloscope** (rate-normalized `2.67 ms` window across `48..384 kHz` + automatic Side fallback on anti-phase / `SIDE` solo).
  4. **4-Band Tonal Balance** (dB + pink-noise slope calibrated against 6 genre corridors: `EDM`, `Pop`, `Rock`, `Hip-Hop`, `Classical`, `Studio`).
  5. **LUFS / PEAK / RMS Card** (True-Peak with genuine sample-peak fallback, momentary LUFS warmup fallback, snap-out-of-silence, 150% DPI-safe).
  6. **Clipped M/S XY Goniometer + Phase Correlation (`+1..-1`) + `L/R` Balance Bar**.
- **12 Visualizer Modes, 5-Preset Modular Meter Bar & Master Meter Bridge**:
  - **Modular Meter Bar** (`5 Studio Presets`: `Slate Mastering`, `Cobalt Dual`, `Midnight Quad`, `Sunset Studio`, `Crimson Ocean` + right-click per-slot panel swap & GPU texture waterfall spectrogram).
  - **Upgraded 7-Module Metering Suite**:
    - **VU**: `Flat Architectural VU` (Style 1) & `Cream Analog VU` (Style 2), `Stereo / Left / Right / Mid / Side`, Cal dB trim, configurable Yellow **Peak** & Red **Clip** LED indicators.
    - **Waveform**: 6 channel views (`Left / Right`, `Mid / Side`, `Left`, `Right`, `Mid`, `Side`), 3 Color Modes (`Multi-Band`, `Color Map`, `Static`), `Peak History`, variable `Speed`, and `Scrolling` / `Static` loop sweep.
    - **Spectrogram**: `FFT Size` (`1024..8192`), `Mel / Logarithmic / Linear` scales, `Horizontal / Vertical` orientation, perceptual `Tilt`, `Classic / Sharp / Sharper` ridge contrast, frequency-accurate **88-Key Piano Overlay (`A0..C8`)**, Frequency Ruler, and `Scrolling / Static` loop.
    - **Spectrum**: `FFT / Color Bars / Both` (incl. `Ultraviolet Magma` gradient), smoothing, `Left / Right` & `Mid / Side` dual trace, `dB | Hz | Note + Cents` pitch HUD, `1024..65536` FFT scale (`Mel / Logarithmic / Linear`), and native file-picker **WAV / MP3 / FLAC Target Curve** powered by bundled `dr_libs` (zero `mfplat.dll` dependency).
    - **Stereometer**: `Scaled` fan, `Linear` 45° diamond, and broadcast 45°-rotated `Lissajous` Audio Goniometer (vertical Mono `M`, horizontal Side `S`); `Static / RGB / Multi-Band` 2-pass glow; `Single-Band` & glowing 3-band `Multi-Band` Correlation Meter.
    - **Loudness**: Vertical `Compact Peak + Badge` (calibrated `0/6/12/24/36/50` scale, twin `L|R` Peak bars, tracking LUFS/RMS badge) + `History Graph` across `LUFS: Momentary (0.4s)`, `LUFS: Short-Term (3.0s)`, and true power-domain `RMS: Fast (0.3s)` / `RMS: Slow (1.0s)`.
    - **Oscilloscope**: Pitch-tracked zero-crossing trigger (`Follow Pitch`) with `Multi` & YIN-CMNDF `Single` cycle lock.
  - **WASAPI Loopback 24-bit PCM WAV Recorder**: One-click `● REC` capture of live Windows playback output straight from the Visualizer Bar or either Pop-Out Dock, with live elapsed clock, device-invalidation auto-finalize, and clickable `Open Folder` toast.
  - Dedicated vertical Stereo Peak/RMS + real-time **Gain Reduction (`GR`)** Master Meter Bridge (with exact `1%` System Volume arrow steps), strictly separated Pop-Out **Compact Meter Dock** (`780×148`, default `Meter Bar` + 10 individual/4-pane scopes) & **Studio Strip Dock** (`960×156`, pure-black 6-panel mastering strip), Audio Pipeline WASAPI/APO Telemetry (Wired + Bluetooth/Wireless), Per-App Auto-Profile Switching, and Universal ViPER4Android Preset Auto-Converter.
- **10,000+ File Async Engine & Zero-Wakeup Idle Architecture**:
  - Background `Isolate.run` directory scanning, V4A deduplication/conversion, and pre-clamped 192 kHz Lanczos-3 IR resampling (zero UI freezes across thousands of Presets, Kernels, DDCs, and Liveprog scripts).
  - **Continuous Virtualized Scrolling** (`ListView.builder` with fixed `itemExtent`, instant search, `Locate #N`, viewport-windowed metadata prefetching, and `0.0px` scroll stability on Next/Prev) across Preset Library, ViPER-DDC, Convolver, DDCToolbox, Convolver Studio, and Liveprog.
  - True **zero-wakeup tray & `--autostart` sleep** (cancels VSync stats frame callbacks & APO FFT heartbeat when hidden/minimized), zero-copy `Float32List.sublistView` telemetry snapshots, and full offstage `TickerMode` unsubscription across all pages.

### 6. Hybrid ViPER + JamesDSP Mastering Pipeline
- 4× True-Peak ISP Limiter + Shaped Dither, True ITU-R BS.1770-4 LUFS Loudness-Matched A/B (`HOLD DRY`), ISO 226 Equal-Loudness Contour, EqualizerAPO / Horizontal 8-Stage Signal-Chain Router, LR4 Bass Mono, 11-Mode Control Room Monitor Strip, Reference Signal Generator, DynamicEQ (8-band), ArbEQ, Convolver, ViPER-DDC, BS2B Crossfeed, Liveprog EEL2 IDE (`EEL_VM` `e914b46` SVF/IIRSOS/SineS/LatticeBurgLPC + SEH containment + file-I/O sandbox + **47 bundled scripts**), ViPER Bass/Clarity, VSE, VHE, Freeverb, FET Compressor, 5-Band MBC, AGC, Quadric Tube Simulator (`12AX7`/`12AU7`/`6N1P`), AnalogX, Cure+, Speaker Opt, and Preset Library with `createdAt`/`updatedAt` timestamps.

---

## Installation (End Users)

### Option A: Windows Installer (Recommended)
1. Download **`ViPER4Windows_Setup_x64.exe`** (for Intel/AMD 64-bit PCs — automatically dispatches AVX-512 / AVX2+FMA / SSE2) or **`ViPER4Windows_Setup_ARM64.exe`** (for Windows 11 on ARM64 devices) from Releases.
2. Run as **Administrator**: the installer cleanly stops `Audiosrv`, waits for `audiodg.exe` exit, installs `ViPER4WindowsAPO.dll`, registers the COM MFX APO, and restarts `Audiosrv`.
3. Launch **ViPER4Windows**, open **Driver Status**, and register your playback endpoints (Wired Headphones / Speakers or **Bluetooth Stereo** endpoints — avoid registering Hands-Free AG Audio call profiles for music). If upgrading from `v2.1.4` or earlier, click **Repair** on any flagged endpoint.

### Option B: Portable ZIP
1. Extract **`ViPER4Windows_Portable_x64.zip`** (or **`ViPER4Windows_Portable_ARM64.zip`** on Windows on ARM) to any folder.
2. Run **`ViPER4Windows.exe`** as Administrator once to register `ViPER4WindowsAPO.dll` via native Win32 FFI (`Driver Status` / `Devices`).

---

## Building from Source

### Prerequisites
- **Windows 10 (1809+) / Windows 11 (x64 or ARM64)**
- **Visual Studio 2022 or newer** (*Desktop development with C++*, MSVC v143+ & Windows SDK)
- **Flutter SDK** (`3.41+` / Dart `3.11+` with Windows desktop enabled)
- **Inno Setup 6** (`ISCC.exe`) for building the Windows installer

### Build Commands (PowerShell)

```powershell
# 1. Build 64-bit C++20 APO Driver DLL (Release|x64 or Release|ARM64)
$msbuild = & "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe" `
  -latest -requires Microsoft.Component.MSBuild -find MSBuild\**\Bin\MSBuild.exe | Select-Object -First 1
& $msbuild "ViPER4WindowsAPO\ViPER4WindowsAPO.vcxproj" `
  /p:Configuration=Release /p:Platform=x64 `
  /p:ViperVersionCode=261230 /p:ViperVersionName=2.1.5 /m /v:minimal
# For native Windows on ARM64 APO DLL, use /p:Platform=ARM64 and /DMyArch=arm64 below.

# 2. Analyze, Test (288+ unit & widget tests) & Build Flutter Windows Desktop Release
Set-Location ViPER4Windows
flutter pub get
flutter analyze
flutter test
flutter build windows --release
Set-Location ..

# 3. Compile Windows Installer (.exe)
& "$env:LOCALAPPDATA\Programs\Inno\ISCC.exe" /DMyArch=x64 /DMyAppVersion=2.1.5 "Installer\ViPER4Windows.iss"
# Output: build\installer\ViPER4Windows_Setup_x64.exe
```

---

## Repository Layout

| Directory | Description |
| :--- | :--- |
| `ViPERDSP/` | Core C++20 64-bit `double` DSP static library (runtime-dispatched x64 SSE2/AVX2+FMA/AVX-512 & native ARM64 NEON SIMD kernels, self-contained `DoubleFft` & `PConvDouble`, ViPERDSP + JamesDSP effects, `pffft` for GUI visualizer, EEL2 VM `e914b46` w/ SEH containment & file-I/O sandbox, `libsamplerate`, HPA, SOLVOPT, `dr_libs`, BS2B, Freeverb, Convolver w/ 10ms cosine crossfade, DDC, 64-bit Mastering PEQ w/ 2×2 M/S Linear FIR, DynamicEQ, 4× True-Peak ISP Limiter + 53-bit shaped dither, ISO 226, LR4 Bass Mono, Signal Generator, BS.1770-4 metering) |
| `ViPER4WindowsAPO/` | 64-bit Windows MFX COM Audio Processing Object DLL (`ViPER4WindowsAPO.dll`), `SharedParams` (1392 B), `SharedStats v4` (9916 B), `BulkData v2` (8 MB), `LiveprogConsole`, MMCSS watcher, rotated logger |
| `ViPER4Windows/` | Flutter Windows desktop console, native Win32 FFI automation (`studio_native.cpp`, `target_curve_decoder.cpp` w/ WASAPI Loopback 24-bit WAV Recorder & `dr_libs` WAV/MP3/FLAC Target Curve), bundled `DDCData.json`, `VDCIndex.txt`, Inter font (`SIL OFL 1.1`), 47 `.eel` scripts, 4 bundled True-Stereo 4-ch HRTF WAV IRs, AutoEq.app & Hangout.Audio engines, DDCToolbox, Convolver Studio, 5-preset Modular Meter Bar, calibrated 6-panel Studio Strip & Compact Meter pop-out docks, and 200+ unit/widget regression tests |
| `Installer/` | Inno Setup 6 script (`ViPER4Windows.iss`) with safe `Audiosrv` stop/restart, COM APO registration, and full uninstaller restore |

---

## Diagnostics & Data Paths
- **User Presets / DDC / Convolver IR / Liveprog**: `%APPDATA%\ViPER4Windows\` (`Preset\`, `DDC\`, `Kernel\`, `Liveprog\`)
- **AutoEq.app Sound Profiles**: `%APPDATA%\ViPER4Windows Project\ViPER4Windows\autoeq_sound_profiles.json` *(stored separately from `settings.json`)*
- **GUI Log (2 MB rotated)**: `%APPDATA%\ViPER4Windows\viper.log`
- **APO Driver Log (2 MB rotated)**: `C:\ProgramData\ViPER4Windows\viper_apo.log`
