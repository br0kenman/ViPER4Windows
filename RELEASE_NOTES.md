# ViPER4Windows v2.1.5 (Build 261230) Release Notes

**Release Date:** 2026-12-29
**Version:** `v2.1.5` (`Build 261230`)
**Targets:** Windows 10/11 `x64` Universal (Runtime AVX-512 / AVX2+FMA3 / SSE2) & Native `ARM64` (NEON `float64x2_t` + FMA)

---

## Highlights

### 1. Native Bluetooth A2DP Speaker & Headphone APO Support (Fixes Bluetooth "Registered but Idle" Bug)
- **Root Cause Fixed (`ViPER4Windows/windows/runner/apo_registry.cpp`):**
  - Previously, `RegisterEndpoint` opened `MMDevices\Audio\Render\{GUID}\FxProperties` with `KEY_SET_VALUE` only (without `KEY_QUERY_VALUE`). Every `RegQueryValueExW` call returned `ERROR_ACCESS_DENIED (5)` instead of `ERROR_FILE_NOT_FOUND (2)`, so **`PKEY_MFX_ProcessingModes_Supported_For_Streaming` (`{d3993a3f-99c2-4402-b5ec-a92a0367664b},6`) was never written**. Wired/Realtek drivers pre-populate streaming modes in their INF, whereas Windows Bluetooth A2DP (`BthA2dp.sys`, e.g. Sony SRS-XB43, WH-1000XM4/5, JBL, Bose, AirPods, Qudelix-5K) does not — leaving ViPER showing "Registered" while `audiodg.exe` stayed 100% idle.
  - **All 5 Windows 10/11 Render Processing Modes (`ksmedia.h`):** Now writes and merges `Default`, `Media`, `Movie`, `Communications`, and `Notification` (intentionally excluding `RAW` so explicit raw-bypass streams stay uncolored) into `PKEY_MFX_ProcessingModes_Supported_For_Streaming`.
  - **Fresh Bluetooth Endpoint Parent-Key ACL Fallback:** Opens the existing parent `Render\{GUID}` key first (preventing phantom subkey creation) and rewrites its TrustedInstaller ACL fail-closed (preserving `LOCAL SERVICE` / `Users` read ACEs) when `FxProperties` does not yet exist.
  - **Clean MFX-Only Registration (Single vs `CompositeFX`):** Never mixes `PKEY_FX_ModeEffectClsid` (`,6`) and `PKEY_CompositeFX_ModeEffectClsid` (`,14`) simultaneously, strips stale `v2.1.4` duplicate SFX/legacy entries, filters out `CLSID_NULL` placeholders before chaining OEM APOs, sets `PKEY_FX_Association` (`GUID_NULL`), `PKEY_ItemNameDisplay` (`ViPER4Windows`), and `PKEY_AudioEndpoint_Disable_SysFx = 0` (`ENDPOINT_SYSFX_ENABLED`), cleans stale legacy child-APO wrapper keys from `HKLM\SOFTWARE\ViPER4Windows`, and serializes all writes on a dedicated worker thread joined cleanly on shutdown (`ShutdownApoRegistryChannel`).

### 2. Windows 10/11 `IAudioSystemEffects2::GetEffectsList` & `APOInitSystemEffects3` (`ViPER4WindowsAPO.dll`)
- Upgraded `CViPER4WindowsMFX` (`ViPER4WindowsAPO.h` / `.cpp`) to inherit and expose **`IAudioSystemEffects2`** in its ATL COM map, returning standard `AUDIO_EFFECT_TYPE_EQUALIZER` (`ksmedia.h`) via `CoTaskMemAlloc` so Windows 10/11 Audio Engine and endpoints without an OEM child APO (including inbox `BthA2dp.sys` and third-party A2DP drivers) recognize ViPER4Windows as an active system effect during discovery and streaming.
- Added compile-time `static_assert` offset verification and exact struct-size dispatch for `APOInitSystemEffects3` (`80 B`), `APOInitSystemEffects2` (`88 B`), and `APOInitSystemEffects`, with `pBase->cbSize == cbDataSize` validation.
- Removed the legacy cross-endpoint global child-APO fallback (`OriginalCompMFX` / `OriginalSFX`) so an unrelated wired OEM APO is never injected into a Bluetooth A2DP audio graph.

### 3. Driver Status Bluetooth Health Diagnostics, 1-Click `Repair` & Uninstall Safety
- **Automatic Endpoint Health Diagnostics (`apo_registration_service.dart` & `driver_page.dart`):**
  - Detects endpoints registered by `v2.1.4` or broken by Windows Updates (missing `Default`/`Media` streaming modes, Windows Audio Enhancements OFF, conflicting single + composite MFX, `CLSID_NULL` poisoning, legacy duplicate SFX/MFX, corrupted mode slots) and surfaces a 1-click **`Repair`** action.
  - Tags **`BLUETOOTH`** Stereo endpoints vs **`BT HANDS-FREE`** call profiles distinctly (guiding users to register the Stereo endpoint for music rather than narrow-band HFP voice profiles) with responsive narrow-width / 150% DPI layout and full WCAG 2.2 AA (`>= 4.5:1`) contrast across all 16 dark & pastel themes.
  - Ensures COM CLSID, `AudioEngine\AudioProcessingObjects`, and `DisableProtectedAudioDG = 1` on single-device clicks (fixing Portable builds and Windows Update resets) without clobbering existing valid `InprocServer32` paths, and warns if `Audiosrv` fails to restart automatically.
- **OEM-Safe Uninstaller (`Installer/ViPER4Windows.iss`):** Token-filters `REG_MULTI_SZ` `CompositeFX` chains on uninstall to remove only ViPER4Windows' CLSID while preserving all OEM APOs and avoiding stale backup re-injection.
- *Scope Note on Bluetooth Codecs:* ViPER4Windows runs as a user-mode WASAPI/APO DSP directly above Windows' active Bluetooth A2DP driver (compatible with both Windows inbox `BthA2dp.sys` and third-party WHQL-signed A2DP drivers such as Alternative A2DP Driver). Replacing the Ring-0 kernel A2DP codec encoder (LDAC/aptX) requires a WHQL-signed kernel `.sys` driver and is outside user-mode APO scope.

---

## Security & Stability Verification

- **Dual Independent Pre-Release Audits:** Full `security-auditor` and `code-reviewer` audits completed across `apo_registry.cpp`, `ViPER4WindowsAPO`, `apo_registration_service.dart`, `driver_page.dart`, and `ViPER4Windows.iss`; **0 BLOCKER**, all HIGH/MEDIUM/LOW findings resolved and verified by regression tests.
- **C++ DSP & Real-Time Unit Tests (`verify_simd_dsp.exe`, x64 AVX-512):** `ALL C++ SIMD/DSP/SECURITY/RT TESTS PASSED` (`0` RT allocations in `APOProcess` and `Visualizer`, `0.000e+00` SIMD biquad error, `Current version is 2.1.5 (261230)`).
- **Flutter Static Analysis & Regression Suite:** `flutter analyze` `0` issues; **`288/288` `flutter test` PASS** (`100%` green, including `v215_bluetooth_apo_test.dart` covering Sony SRS-XB43 idle detection, Alternative A2DP Driver metadata, CompositeFX OEM chains, WCAG 2.2 AA contrast across all 16 themes, and narrow `500px` 150% DPI zero-overflow).
- **GitHub Actions Multi-Arch CI (`#52414753426`, commit `1855218`):** **2/2 GREEN** (`windows-2025` x64 Universal + `windows-11-arm` Native ARM64 NEON, including elevated `--autostart` smoke launch).
- **PE & Binary Hygiene (`x64` Verified Local + `ARM64` CI):**
  - `ViPER4WindowsAPO.dll`: `PE 8664` (`x64`) & `PE AA64` (`ARM64` NEON), CFG, CET (x64), `/DEPENDENTLOADFLAG:0x800`, strictly 4 System32 DLL imports (`ADVAPI32.DLL`, `AVRT.DLL`, `KERNEL32.DLL`, `OLE32.DLL`), `0` VEX/EVEX leakage in baseline SSE2 object.
  - `ViPER4Windows.exe`: `PE 8664`, CFG, CET, `/DEPENDENTLOADFLAG:0xA00`, `6/6` side-by-side Flutter/plugin DLLs, `0` `dartjni.dll`.
  - Binary scan: `BIN_TM_HITS=0`, `BIN_HYG_HITS=0`, Windows Defender `MpCmdRun.exe` `EXIT=0` across all artifacts.

---

## Release Assets & SHA-256 Checksums (x64 Universal + Native ARM64)

| Artifact | Arch | Size (Bytes) | SHA-256 |
| :--- | :--- | ---: | :--- |
| `ViPER4Windows_Setup_x64.exe` | x64 Universal (AVX-512 / AVX2+FMA / SSE2) | `16,819,765` | `a3624c5c955596b5f0ae9d68d632379096826a13f337aff264c289428295e697` |
| `ViPER4Windows_Portable_x64.zip` | x64 Universal (APO `PE 8664`) | `15,445,419` | `29a0e6846fac293a9ffa810d635e42def03c9914438adb00eaf638b4c6ffb72c` |
| `ViPER4Windows_Setup_ARM64.exe` | Native ARM64 (NEON `float64x2_t` + FMA) | `16,971,781` | `734a6f2f325b073887670c14383364be9060f122446213eaac5932ed654f6f26` |
| `ViPER4Windows_Portable_ARM64.zip` | Native ARM64 (APO `PE AA64`) | `15,785,728` | `5fb1f5f68b79894563e17eb43dc17ba16800f22d9c90bbff8c8335c70703389b` |
| `ViPER4WindowsAPO.dll` *(x64)* | x64 Universal | `1,807,360` | `c23fba36f4b89fb91f7f0397cab34af22d76e4730a29c0654c50be2bf6fdda03` |
| `ViPER4Windows.exe` *(x64)* | x64 Release | `532,480` | `3df8ea50d93c1582037bc33a76d2a9a593399aa90c0c3e1dec926de2206b9f90` |
