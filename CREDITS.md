# Credits & Open-Source Attribution

> **Transparency Notice:** **ViPER4Windows v2.1.4 (Studio Console Edition)** is a community modification and modernization built by unifying, extending, and integrating DSP engines, numerical/math libraries, audio decoders, headphone measurement databases, Liveprog EEL2 scripts, impulse responses, fonts, and Flutter desktop packages authored by the upstream developers and open-source communities listed below. Full credit belongs to every original author and contributor.

---

## 1. Core Upstream Repositories

| Upstream Project | Authors / Maintainers | Repository / Link | License / Terms | What Is Used / Adapted in This Modification |
| :--- | :--- | :--- | :--- | :--- |
| **ViPER4Windows** *(upstream base)*, **ViPERDSP** & **ViPERFX_RE** | **Zhuhang**, **ViPER520 (`viper.WYF`)**, **Martmists**, **Iscle**, **llsl (`likelikeslike`)** | [likelikeslike/ViPER4Windows](https://github.com/likelikeslike/ViPER4Windows) · [likelikeslike/ViPERDSP](https://github.com/likelikeslike/ViPERDSP) · [AndroidAudioMods/ViPERFX_RE](https://github.com/AndroidAudioMods/ViPERFX_RE) | **No License / All Rights Reserved** *(personal, non-commercial use only; original DSP IP by Zhuhang & ViPER520)* | Core ViPERDSP signal chain, 64-bit Windows MFX COM APO foundation, preset metadata (`createdAt`/`updatedAt`), and base Flutter GUI architecture. |
| **JDSP4Linux (JamesDSP for Linux)** | **Tim Schneeberger (`@thepbone` / `@timschneeb`)**, **James Fung (`@james34602`)**, **Alberto Salvia Novella** *(PR #302)*, and JDSP4Linux contributors | [Audio4Linux/JDSP4Linux](https://github.com/Audio4Linux/JDSP4Linux) | **GPL-3.0** | Arbitrary Magnitude FIR EQ, Partitioned Convolver integration, Liveprog EEL2 workflow, `DDCData.json` headphone database, 44 upstream `.eel` Liveprog scripts (47 bundled total), BS2B crossfeed port, and 4 bundled 256-frame True-Stereo 4-ch HRTF WAV IRs (`CorredHRTF_Crossfeed.wav`, `CorredHRTF_Surround1.wav`, `CorredHRTF_Surround2.wav`, plus `CorredHRTF_Surround2_Wet64.wav` by Alberto Salvia Novella). |
| **JamesDSPManager** | **James Fung (`@james34602`)**, based on **Antti S. Lankila**'s `DSPManager` *(upstream credits: Joseph Young, Christopher Blomeyer, [ahrion](https://github.com/therealahrion), [Zackptg5](https://github.com/Zackptg5))* | [james34602/JamesDSPManager](https://github.com/james34602/JamesDSPManager) | **GPL-2.0** *(tutorials Apache-2.0)* | Core JamesDSP audio DSP algorithms (`libjamesdsp`) and ViPER-DDC (`.vdc`) cascaded SOS specification. |
| **DDCToolbox** | **Tim Schneeberger (`@timschneeb` / `@thepbone`)** & **James Fung (`@james34602`)** | [timschneeb/DDCToolbox](https://github.com/timschneeb/DDCToolbox) | **GPL-3.0** | RBJ biquad coefficient formulas, Shpak analytic SOS group delay, `.vdc` / `.vdcprj` codec, 40-step Undo/Redo history stack, BW ↔ Q Calculator, Frequency Response CSV export, Shift Frequency transform, and dual-rate quadratic pole stability report. |
| **AutoEq & AutoEq.app** | **Jaakko Pasanen (`@jaakkopasanen`)** | [jaakkopasanen/AutoEq](https://github.com/jaakkopasanen/AutoEq) · [autoeq.app](https://autoeq.app/) | **MIT** | Online headphone measurement database (`INDEX.md` + measured FR CSVs), 12 official AutoEq.app target curves (`targets.json` + `oratory1990 Optimum HiFi`), target shaping pipeline (RBJ shelves, log tilt, dual-region smoothing, bi-directional max-slope limiter, preamp offset, Harman preference rating), Custom Parametric EQ builder, Convolution Eq export options, and 22 equalizer app presets & exporters. |
| **EEL_VM** | **James Fung (`@james34602`)**, **Cockos Incorporated** *(WDL / EEL2)*, **Nullsoft, Inc.** *(NS-EEL)* | [james34602/EEL_VM](https://github.com/james34602/EEL_VM) | **GPL-2.0** *(Cockos WDL zlib-like notice on `fft.c`)* | Real-time EEL2 virtual machine synced through commit `e914b46` (`SVF*`, `IIRSOS*`, `SineS*`, `LatticeBurgLPC*`, `importBinaryDoubleFromStr`, `importFLTFromStr`) with strict `NSEEL_RAM_ITEMSPERBLOCK` bounds hardening, `ValidateApoEelFunction` file-I/O sandbox, and x64 SEH crash containment inside `ViPER4WindowsAPO.dll`. |
| **libMultivariateOpt** | **James Fung (`@james34602`)** | [james34602/libMultivariateOpt](https://github.com/james34602/libMultivariateOpt) | **MIT** | Trig-free peaking IIR magnitude optimization methodology (`PracticalExamples/PeakingFit/IIROptimizer.c`) informing the built-in DDCToolbox & AutoEq curve fitters. |
| **Open-DSP-Toolbox** | **James Fung (`@james34602`)** | [james34602/Open-DSP-Toolbox](https://github.com/james34602/Open-DSP-Toolbox) | **GPL-3.0** | Reference biquad pole-radius stability verification and Q / octave-bandwidth math. |
| **equalizerAPO64** | **TheFireKahuna** & **evoeram** | [TheFireKahuna/equalizerAPO64](https://github.com/TheFireKahuna/equalizerAPO64) · [evoeram/equalizerAPO64](https://github.com/evoeram/equalizerAPO64) | **GPL-2.0-or-later** | Architectural blueprint for 64-bit IEEE-754 `double` internal Windows APO processing, Universal x64 runtime-dispatched SSE2/AVX2+FMA/AVX-512 & native ARM64 NEON (`float64x2_t` + FMA) SIMD acceleration strategy, `/fp:precise` numerical accuracy, GitHub Actions multi-arch CI, partitioned double-precision convolution design, and defensive EqualizerAPO BiQuad shelf-slope `(0, 12]` / negative-Q validation (`e3d0eaf`) *(re-implemented cleanly as self-contained C++20 SIMD/FFT/PConvDouble kernels with zero external DLL dependencies)*. |
| **equalizer-apo-64** | **chebum** | [chebum/equalizer-apo-64](https://github.com/chebum/equalizer-apo-64) | **GPL-2.0-or-later** | Upstream 64-bit `double`-precision EqualizerAPO fork upon which `equalizerAPO64` builds. |
| **EqualizerAPO** | **Jonas Thedering** | [EqualizerAPO](https://sourceforge.net/projects/equalizerapo/) | **GPL-2.0-or-later** | Original Windows APO architecture, ParametricEQ `.txt` import/export format compatibility, and numbered vertical rack signal-chain workflow. |
| **libHybridConv** | **Christian Borss** | Bundled upstream in EqualizerAPO / `equalizerAPO64` | **LGPL-2.0-or-later** | Partitioned overlap-save real-time convolution concepts and planar complex frequency-domain MAC architecture informing our self-contained 64-bit `PConvDouble` implementation *(no `libfftw3` dependency)*. |

---

## 2. Embedded C / C++ DSP, Math & Audio Codec Libraries (`ViPERDSP/` & `windows/runner/`)

| Component | Authors / Copyright Holders | Source / Link | License | Role in This Modification |
| :--- | :--- | :--- | :--- | :--- |
| **pffft** & **FFTPACKv5** | **Julien Pommier** (2013) · **Dr. Paul Swarztrauber / UCAR-NCAR** (1985 / 2004) | [jpommier/pffft](https://bitbucket.org/jpommier/pffft) | **FFTPACKv5 BSD-like** | SIMD Fast Fourier Transform engine used for real-time 60 fps GUI spectrum metering (`Visualizer.cpp`), paired with our self-contained 64-bit `DoubleFft` + `PConvDouble` engine for audio-path Linear-Phase EQ, ArbFIR synthesis, Convolver, and VHE. |
| **dr_libs** (`dr_wav`, `dr_flac`, `dr_mp3`) & **minimp3** | **David Reid (`@mackron`)** · **lieff** *(minimp3)* | [mackron/dr_libs](https://github.com/mackron/dr_libs) · [lieff/minimp3](https://github.com/lieff/minimp3) | **Public Domain / MIT-0** | Single-header WAV/FLAC/MP3 decoders embedded in `EEL_VM` and in `windows/runner/target_curve_decoder.cpp` for zero-dependency Spectrum Target Curve analysis (including Windows N/KN editions). |
| **BS2B** *(Bauer Stereophonic-to-Binaural DSP)* | **Boris Mikhaylov** *(ported via JDSP4Linux `bs2b.c`)* | [bs2b.sourceforge.net](http://bs2b.sourceforge.net/) | **MIT** | Headphone crossfeed processor (`ViPERDSP/viper/effects/BS2B.*`). |
| **Freeverb** (`CRevModel`) | **Jezar at Dreampoint** | Classic Freeverb reference | **Public Domain** | Schroeder comb/allpass room reverberation architecture (`ViPERDSP/viper/utils/CRevModel.*`). |
| **WDL / NS-EEL / `djbfft`** | **Cockos Incorporated** (2004–2013) · **Nullsoft, Inc.** (1999–2003) · **D. J. Bernstein** (1999) | [REAPER / WDL](https://www.cockos.com/wdl/) | **zlib-like / GPL-2.0** | Core EEL2 compiler, runtime VM (`nseel-compiler.c`, `nseel-ram.c`), and `fft.c` FFT routines. |
| **libsamplerate** | **Erik de Castro Lopo** (2002–2021) · **James Fung** (2023) | [libsndfile/libsamplerate](https://github.com/libsndfile/libsamplerate) | **BSD-2-Clause** | High-quality sinc & linear sample-rate conversion inside EEL `numericSys` (`src_sinc.c`, `src_linear.c`, `samplerate.c`). |
| **HPA (High Precision Arithmetic) Library** | **Daniel A. Atkinson** (2000) · **Ivano Primi** (2004) | `ViPERDSP/viper/effects/eel/numericSys/HPFloat/` | **LGPL-2.1+** | Extended-precision floating-point & complex arithmetic for EEL filter synthesis. |
| **SOLVOPT v1.2** | **Alexei Kuntsevich & Franz Kappel** (1997, University of Graz) | `ViPERDSP/viper/effects/eel/numericSys/solvopt.c` | **Academic / Free** | Modified Shor's r-algorithm nonlinear solver used by EEL filter design routines. |
| **stb_sprintf** | **Jeff Roberts / RAD Game Tools** *(stb)* | [nothings/stb](https://github.com/nothings/stb) | **Public Domain / MIT** | Allocation-free formatting inside EEL2 runtime (`stb_sprintf.h`). |
| **dirent for Windows** | **Toni Ronkko (`@tronkko`)** (1998–2019) | [tronkko/dirent](https://github.com/tronkko/dirent) | **MIT** | POSIX `dirent.h` compatibility header for MSVC builds. |
| **Numeric Utilities** | **Jenkins & Traub** (`cpoly.c` complex root finder) · **Makoto Matsumoto & Takuji Nishimura** (`MersenneTwister.c` MT19937) | `ViPERDSP/viper/effects/eel/numericSys/` | **Public / Classic Algorithms** | Polynomial root-finding & PRNG primitives inside `EEL_VM`. |

---

## 3. Bundled Liveprog EEL2 Script Authors (`ViPER4Windows/assets/liveprog/`, 47 Scripts)

All 44 upstream `.eel` scripts bundled from **JDSP4Linux / JamesDSP** retain their original author headers, accompanied by 3 real-time `EEL_VM` `e914b46` scripts (`svfFilter.eel`, `freqShifterLive.eel`, `sosFilterLive.eel`):

- **James Fung (`@james34602`)**: Core FFT convolution, STFT filter / CentreCut / Denoiser, polyphase filterbank, Butterworth / FIRLS, Hadamard reverb, fractional delay, and EEL2 example scripts.
- **Tim Schneeberger (`@thepbone`)**: `depthsurround.eel`, `dynamicbass.eel` *(with VipersAudio)*, `viper_dynamicbass.eel` *(with VipersAudio)*, `lowpass.eel`, `metallic-reverb.eel`, `phaseshifter.eel`.
- **Cockos Incorporated** *(GPL)*: `dc_remove.eel` *(based on **Steve Harris**'s [plugin.org.uk](http://plugin.org.uk/) DC filter algorithm)*, `delayChorus.eel`, `pitchDownshift.eel`.
- **Daniel Arena (`remaincalm.org`)** *(GPL)*: `audioGlitchGenerator.eel` (Avocado Ducking Glitch Generator), `lofiDistortionMangler.eel` (Paranoia Mangler).
- **Scott Stillwell (`SStillwell`) & Till**: `autoWideness.eel` *(RBJ cookbook filter)*.
- **Philip S. Considine (`IXix`)** *(GPL-3.0)*: `stereoPhaseInvert.eel` (Channel Polarity Control).
- **LOSER (Michael Gruhn)**: `stereoFieldManipulator.eel`.
- **`@aliasing`**: `harmonicbass.eel` (Harmonic Bass Enhancer).
- **`djneba`**: `highpass200Hz.eel` *(adapted from `@thepbone`'s `lowpass.eel`)*.
- **MusicDSP.org Community**: Reference waveguide delay, 6-stage phaser, and stereo-width transformation matrix implementations (`metallic-reverb.eel`, `phaseshifter.eel`, `stereowide.eel`).

---

## 4. Acoustic Research, Signal Processing Standards & Measurement Communities

- **Robert Bristow-Johnson (RBJ)**: Audio EQ Cookbook digital biquad & Q-shelf filter design equations.
- **Dale J. Shpak**: Analytic second-order-section (SOS) group-delay evaluation.
- **Siegfried Linkwitz & Russ Riley (LR4)**: 4th-order Linkwitz-Riley phase-coherent multi-band crossover & correlation splitting.
- **Alain de Cheveigne & Hideki Kawahara (YIN CMNDF)**: Cumulative mean normalized difference period estimation used for single-cycle oscilloscope pitch locking.
- **ITU-R BS.1770-4 / EBU R128**: K-weighting loudness integration (`KWeighting.h`) and 4× oversampled True-Peak ISP metering.
- **IEC 60268-17**: Standard VU meter ballistics and scale law.
- **ISO 226:2003**: Fletcher-Munson equal-loudness contour modeling (`FletcherMunson.h`).
- **Sean Olive & Harman International**: Harman Over-Ear & In-Ear target research and Preference Rating model.
- **Headphone / IEM Measurement & Target Communities** *(referenced via AutoEq & Hangout.Audio)*: **Jaakko Pasanen** ([AutoEq](https://github.com/jaakkopasanen/AutoEq) / [autoeq.app](https://autoeq.app/)), **Crinacle** ([Hangout.Audio](https://graph.hangout.audio/) / [eq.hangout.audio](https://eq.hangout.audio/)), **oratory1990** ([r/oratory1990](https://www.reddit.com/r/oratory1990/wiki/index/list_of_presets/)), **Headphones.com / Listener** (`JM-1` / `PopAvg-DF`), **Innerfidelity (Tyll Hertsens)**, **RTINGS**, **SoundGuys**, **Reference Audio Analyzer**, **Headphone.com**, **Etymotic**, and **LMG**.

---

## 5. Flutter Desktop Packages, Fonts & Windows Tooling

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
| **Microsoft Windows SDK** *(WASAPI, MMCSS, DWM)* | Microsoft Corporation | Windows 10/11 Native Platform APIs | System Platform APIs |

---

## 6. Licensing Reminder

Because the upstream **ViPER4Windows / ViPERFX_RE** DSP base carries no permissive open-source redistribution license (personal, non-commercial use only) while integrated **JamesDSP / DDCToolbox / EEL_VM / EqualizerAPO-inspired (`equalizerAPO64` / `equalizer-apo-64`)** components are **GPL-2.0-or-later / GPL-3.0**, **HPA / `libHybridConv` concepts** are **LGPL-2.0-or-later / LGPL-2.1+**, and **AutoEq / libMultivariateOpt / BS2B / dr_libs / Flutter packages** are **MIT / MIT-0 / BSD-3-Clause / SIL OFL 1.1**, treat this modified repository strictly for **personal, non-commercial study and desktop audio use**, and preserve all upstream attribution and license notices.
