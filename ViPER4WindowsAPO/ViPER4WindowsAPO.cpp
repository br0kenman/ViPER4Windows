
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include "ViPER4WindowsAPO.h"
#include "ViPERLog.h"

#include <array>
#include <avrt.h>
#include <chrono>
#include <cstddef>
#include <cstring>
#include <ksmedia.h>
#if defined(_M_ARM64) || defined(_M_ARM64EC)
#include <arm64intr.h>
#include <intrin.h>
#elif defined(_M_X64) || defined(__x86_64__)
#include <immintrin.h>
#endif
#include <sddl.h>
#include <string>

#include "include/ViPERParams.h"
#include "include/Win32IpcSecurity.h"
#include "include/log.h"
#include "viper/ViPER.h"
#include "viper/utils/LanczosResampler.h"
#include "viper/utils/simd/SimdDouble.h"

namespace {

// Off-RT process-wide mutex protecting multi-instance writers to
// Global\ViPER4Windows_LiveprogConsole (never acquired on APOProcess RT thread).
std::mutex g_liveprogConsoleMutex;

// Scoped FTZ/DAZ guard (x64 MXCSR / ARM64 FPCR): prevents subnormal stalls
// inside our DSP chain while restoring the audiodg.exe thread's original FP
// control state before returning to Windows or sibling APOs.
struct ScopedFtzDazGuard {
#if defined(_M_ARM64) || defined(_M_ARM64EC)
    __int64 prevFpcr;
    ScopedFtzDazGuard() noexcept : prevFpcr(_ReadStatusReg(ARM64_FPCR)) {
        _WriteStatusReg(ARM64_FPCR, prevFpcr | (1ll << 24));
    }
    ~ScopedFtzDazGuard() noexcept {
        _WriteStatusReg(ARM64_FPCR, prevFpcr);
    }
#elif defined(__aarch64__)
    uint64_t prevFpcr;
    ScopedFtzDazGuard() noexcept {
        __asm__ __volatile__("mrs %0, fpcr" : "=r"(prevFpcr));
        const uint64_t next = prevFpcr | (1ull << 24);
        __asm__ __volatile__("msr fpcr, %0" : : "r"(next));
    }
    ~ScopedFtzDazGuard() noexcept {
        __asm__ __volatile__("msr fpcr, %0" : : "r"(prevFpcr));
    }
#elif defined(_M_X64) || defined(__x86_64__)
    unsigned int prevMxcsr;
    ScopedFtzDazGuard() noexcept : prevMxcsr(_mm_getcsr()) {
        _mm_setcsr(prevMxcsr | 0x8040u);
    }
    ~ScopedFtzDazGuard() noexcept {
        _mm_setcsr(prevMxcsr);
    }
#else
    ScopedFtzDazGuard() noexcept = default;
    ~ScopedFtzDazGuard() noexcept = default;
#endif
    ScopedFtzDazGuard(const ScopedFtzDazGuard &) = delete;
    ScopedFtzDazGuard &operator=(const ScopedFtzDazGuard &) = delete;
};

constexpr std::array<uint32_t, 256> MakeCrc32Table() noexcept {
    std::array<uint32_t, 256> table{};
    for (uint32_t i = 0; i < 256; ++i) {
        uint32_t c = i;
        for (int k = 0; k < 8; ++k) {
            c = (c & 1u) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1);
        }
        table[i] = c;
    }
    return table;
}

constexpr std::array<uint32_t, 256> kBulkCrc32Table = MakeCrc32Table();

uint32_t CalcBulkCrc32(const uint8_t *data, size_t length) noexcept {
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < length; ++i) {
        crc = kBulkCrc32Table[(crc ^ data[i]) & 0xFFu] ^ (crc >> 8);
    }
    return ~crc;
}

void ApoDspLogSink(const char *level, const char *msg) {
    ViPERLogLevel(level ? level : "INFO", "DSP", "%s", msg ? msg : "");
}

} // namespace

#ifndef VERSION_NAME
#define VERSION_NAME "2.1.5"
#endif
#ifndef VERSION_CODE
#define VERSION_CODE 261230
#endif

#define VIPER_STRINGIFY2(x) #x
#define VIPER_STRINGIFY(x) VIPER_STRINGIFY2(x)

#if defined(__aarch64__) || defined(_M_ARM64)
static constexpr char kArch[] = "ARM64";
#elif defined(__arm__) || defined(_M_ARM)
static constexpr char kArch[] = "ARM";
#elif defined(__x86_64__) || defined(_M_X64) || defined(_M_AMD64)
static constexpr char kArch[] = "x86_64";
#elif defined(__i386__) || defined(_M_IX86)
static constexpr char kArch[] = "x86";
#else
static constexpr char kArch[] = "unknown";
#endif

#define PARAM_FX_TYPE_SWITCH 0x10003

#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "avrt.lib")

const CRegAPOProperties<1> CViPER4WindowsMFX::RegProperties(
    CLSID_ViPER4WindowsMFX,
    L"ViPER4Windows MFX",
    L"Copyright ViPER520",
    1,
    0,
    __uuidof(IAudioProcessingObject),
    static_cast<APO_FLAG>(
        APO_FLAG_SAMPLESPERFRAME_MUST_MATCH | APO_FLAG_FRAMESPERSECOND_MUST_MATCH
        | APO_FLAG_BITSPERSAMPLE_MUST_MATCH | APO_FLAG_INPLACE
    )
);

CViPER4WindowsMFX::CViPER4WindowsMFX() :
    CBaseAudioProcessingObject(RegProperties) {
#ifdef _DEBUG
    ViPERLog("[ViPER] Constructor called (this=%p)\n", this);
#endif
}

CViPER4WindowsMFX::~CViPER4WindowsMFX() {
#ifdef _DEBUG
    ViPERLog("[ViPER] Destructor called (this=%p)\n", this);
#endif
    StopParamWatch();
    CloseSharedMemory();
    ResetChild();
}

HRESULT CViPER4WindowsMFX::FinalConstruct() {
    ViPERSetDspLogSink(ApoDspLogSink);
    // Defer ViPER engine creation, SHM connection, and ParamWatchThread until
    // LockForProcess()! Windows spawns 5-6 short-lived probe APO instances just
    // to query IsInputFormatSupported() and destroys them within 2ms — starting
    // the engine/watcher here wasted CPU resampling IRs at default 48 kHz and
    // clobbered mSharedParams->apoSampleRate (causing 192k <-> 48k ping-pong!).
#ifdef _DEBUG
    ViPERLogLevel("INFO", "APO", "FinalConstruct called (this=%p, deferred until LockForProcess)", this);
#endif
    return S_OK;
}

void CViPER4WindowsMFX::EnsureEngineInitialized() {
    if (mEngine) return;

    mEngine = std::make_unique<ViPER>();

    // Open existing LiveprogConsole SHM first with RW+READ_CONTROL access so concurrent APO
    // instances running as LOCAL SERVICE never hit ERROR_ACCESS_DENIED when
    // CreateFileMappingW demands SECTION_ALL_ACCESS against the tightened GRGW DACL.
    mConsoleMapFile = OpenFileMappingW(
        FILE_MAP_READ | FILE_MAP_WRITE | READ_CONTROL, FALSE, VIPER_LIVEPROG_CONSOLE_SHM_NAME
    );
    if (!mConsoleMapFile) {
        SECURITY_ATTRIBUTES sa{};
        sa.nLength = sizeof(sa);
        sa.bInheritHandle = FALSE;
        // Fail closed if SDDL conversion fails (never fall back to default permissive DACL).
        if (ConvertStringSecurityDescriptorToSecurityDescriptorA(
                viper_ipc_sec::kConsoleSectionSddl,
                SDDL_REVISION_1,
                &sa.lpSecurityDescriptor,
                nullptr
            )) {
            mConsoleMapFile = CreateFileMappingW(
                INVALID_HANDLE_VALUE,
                &sa,
                PAGE_READWRITE,
                0,
                sizeof(ViPERLiveprogConsole),
                VIPER_LIVEPROG_CONSOLE_SHM_NAME
            );
            LocalFree(sa.lpSecurityDescriptor);
            if (!mConsoleMapFile) {
                mConsoleMapFile = OpenFileMappingW(
                    FILE_MAP_READ | FILE_MAP_WRITE | READ_CONTROL,
                    FALSE,
                    VIPER_LIVEPROG_CONSOLE_SHM_NAME
                );
            }
            if (!mConsoleMapFile) {
                ViPERLogLevel(
                    "ERROR",
                    "SHM",
                    "Failed to open/create LiveprogConsole SHM (err=%lu)",
                    GetLastError()
                );
            }
        } else {
            ViPERLogLevel(
                "ERROR",
                "SHM",
                "SDDL conversion failed for LiveprogConsole (err=%lu)",
                GetLastError()
            );
        }
    }
    if (mConsoleMapFile) {
        auto *view = static_cast<ViPERLiveprogConsole *>(MapViewOfFile(
            mConsoleMapFile, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, sizeof(ViPERLiveprogConsole)
        ));
        if (!view) {
            ViPERLogLevel(
                "ERROR", "SHM", "MapViewOfFile(LiveprogConsole) failed (err=%lu)", GetLastError()
            );
            CloseHandle(mConsoleMapFile);
            mConsoleMapFile = nullptr;
        } else if (!viper_ipc_sec::VerifyKernelSectionSecurity(
                       mConsoleMapFile, view, sizeof(ViPERLiveprogConsole)
                   )) {
            ViPERLogLevel(
                "ERROR",
                "SHM",
                "Rejected LiveprogConsole SHM: untrusted owner/DACL/backing or undersized view"
            );
            UnmapViewOfFile(view);
            CloseHandle(mConsoleMapFile);
            mConsoleMapFile = nullptr;
        } else {
            mLiveprogConsole = view;
            std::lock_guard<std::mutex> lock(g_liveprogConsoleMutex);
            // Pagefile-backed sections are already kernel-zeroed on initial creation;
            // never memset an existing live section while sibling APOs may write to it.
            if (mLiveprogConsole->magic != VIPER_LIVEPROG_CONSOLE_MAGIC) {
                mLiveprogConsole->version = 1;
                MemoryBarrier();
                mLiveprogConsole->magic = VIPER_LIVEPROG_CONSOLE_MAGIC;
            }
        }
    }

    TryOpenSharedMemory();
    ViPERLogLevel(
        "INFO",
        "APO",
        "Active APO engine ready (rate=%u engine=%p shm=%p bulk=%p console=%p)",
        mSampleRate,
        mEngine.get(),
        mSharedParams,
        mBulkData,
        mLiveprogConsole
    );
}

STDMETHODIMP CViPER4WindowsMFX::Reset() {
    ViPERLogLevel("INFO", "APO", "IAudioProcessingObject::Reset called (this=%p)", this);
    if (mChildAPO) {
        mChildAPO->Reset();
    }
    if (mEngine) {
        std::lock_guard<std::mutex> g(mEngineLock);
        mEngine->resetAllEffects();
        mHaveLastApplied = false;
    }
    return S_OK;
}

void CViPER4WindowsMFX::ResetChild() {
    if (mChildCfg) {
        mChildCfg->Release();
        mChildCfg = nullptr;
    }
    if (mChildRT) {
        mChildRT->Release();
        mChildRT = nullptr;
    }
    if (mChildAPO) {
        mChildAPO->Release();
        mChildAPO = nullptr;
    }
}

STDMETHODIMP CViPER4WindowsMFX::GetLatency(HNSTIME *pTime) {
    if (!pTime) return E_POINTER;
    *pTime = 0;
    return S_OK;
}

STDMETHODIMP CViPER4WindowsMFX::GetEffectsList(
    LPGUID *ppEffectsIds,
    UINT *pcEffects,
    HANDLE Event
) {
    if (!ppEffectsIds || !pcEffects) return E_POINTER;
    *ppEffectsIds = nullptr;
    *pcEffects = 0;

    // Report standard Windows Equalizer effect type (ksmedia.h) so Windows 10/11
    // Audio Engine and Bluetooth A2DP endpoints without an OEM child APO recognize
    // ViPER4Windows as an active system effect during discovery and streaming.
    const GUID kViperEffectType = AUDIO_EFFECT_TYPE_EQUALIZER;

    if (mChildAPO) {
        IAudioSystemEffects2 *pChildFx2 = nullptr;
        if (SUCCEEDED(mChildAPO->QueryInterface(
                __uuidof(IAudioSystemEffects2), reinterpret_cast<void **>(&pChildFx2)
            ))
            && pChildFx2) {
            LPGUID childList = nullptr;
            UINT childCount = 0;
            HRESULT hrChild = pChildFx2->GetEffectsList(&childList, &childCount, Event);
            pChildFx2->Release();
            if (SUCCEEDED(hrChild) && childList && childCount > 0) {
                if (childCount >= 64u) {
                    *ppEffectsIds = childList;
                    *pcEffects = childCount;
                    return S_OK;
                }
                bool alreadyListed = false;
                for (UINT i = 0; i < childCount; ++i) {
                    if (IsEqualGUID(childList[i], kViperEffectType)) {
                        alreadyListed = true;
                        break;
                    }
                }
                if (alreadyListed) {
                    *ppEffectsIds = childList;
                    *pcEffects = childCount;
                    return S_OK;
                }
                auto *merged = static_cast<LPGUID>(
                    CoTaskMemAlloc(static_cast<size_t>(childCount + 1u) * sizeof(GUID))
                );
                if (merged) {
                    memcpy(merged, childList, static_cast<size_t>(childCount) * sizeof(GUID));
                    merged[childCount] = kViperEffectType;
                    CoTaskMemFree(childList);
                    *ppEffectsIds = merged;
                    *pcEffects = childCount + 1u;
                    return S_OK;
                }
                *ppEffectsIds = childList;
                *pcEffects = childCount;
                return S_OK;
            }
            if (childList) {
                CoTaskMemFree(childList);
            }
        }
    }

    auto *effects = static_cast<LPGUID>(CoTaskMemAlloc(sizeof(GUID)));
    if (!effects) return E_OUTOFMEMORY;
    effects[0] = kViperEffectType;
    *ppEffectsIds = effects;
    *pcEffects = 1;
    return S_OK;
}

STDMETHODIMP CViPER4WindowsMFX::Initialize(UINT32 cbDataSize, BYTE *pbyData) {
    static_assert(
        offsetof(APOInitSystemEffects, APOInit) == 0
            && offsetof(APOInitSystemEffects2, APOInit) == 0,
        "APOInitBaseStruct must reside at offset 0"
    );
    static_assert(
        offsetof(APOInitSystemEffects, pAPOEndpointProperties)
            == offsetof(APOInitSystemEffects2, pAPOEndpointProperties),
        "pAPOEndpointProperties offset mismatch between APOInitSystemEffects and v2"
    );
#ifdef VIPER_HAS_APO_INIT_SYSTEM_EFFECTS3
    static_assert(
        offsetof(APOInitSystemEffects3, APOInit) == 0
            && offsetof(APOInitSystemEffects3, pAPOEndpointProperties)
                == offsetof(APOInitSystemEffects, pAPOEndpointProperties),
        "APOInitSystemEffects3 layout mismatch"
    );
#endif
#ifdef _DEBUG
    ViPERLog("[ViPER] Initialize called (this=%p), cbDataSize=%u\n", this, cbDataSize);
    ViPERLog(
        "[ViPER] sizeof APOInitBaseStruct=%u, APOInitSystemEffects=%u, "
        "APOInitSystemEffects2=%u\n",
        (UINT32) sizeof(APOInitBaseStruct),
        (UINT32) sizeof(APOInitSystemEffects),
        (UINT32) sizeof(APOInitSystemEffects2)
    );
#endif

    if (cbDataSize == 0 && pbyData == nullptr) {
        HRESULT hr = CBaseAudioProcessingObject::Initialize(cbDataSize, pbyData);
        if (FAILED(hr)) {
            ViPERLog("[ViPER] Initialize(null): base returned hr=0x%08X\n", hr);
        }
        return hr;
    }

    if (pbyData == nullptr) {
        ViPERLog("[ViPER] Initialize: pbyData is null but cbDataSize=%u\n", cbDataSize);
        return E_POINTER;
    }

    IPropertyStore *pEndpointProps = nullptr;
    if (cbDataSize >= sizeof(APOInitBaseStruct)) {
        auto *pBase = reinterpret_cast<APOInitBaseStruct *>(pbyData);
        if (pBase->cbSize != cbDataSize) {
            ViPERLog(
                "[ViPER] Initialize: cbSize mismatch (header=%u arg=%u)\n",
                pBase->cbSize,
                cbDataSize
            );
            return E_INVALIDARG;
        }
        HRESULT hr = CBaseAudioProcessingObject::Initialize(
            sizeof(APOInitBaseStruct), reinterpret_cast<BYTE *>(pBase)
        );
        if (FAILED(hr)) {
            ViPERLog("[ViPER] Initialize: base init FAILED hr=0x%08X\n", hr);
            return hr;
        }
#ifdef VIPER_HAS_APO_INIT_SYSTEM_EFFECTS3
        if (cbDataSize == sizeof(APOInitSystemEffects3)) {
            pEndpointProps =
                reinterpret_cast<APOInitSystemEffects3 *>(pbyData)->pAPOEndpointProperties;
        } else
#endif
        if (cbDataSize == sizeof(APOInitSystemEffects2)) {
            pEndpointProps =
                reinterpret_cast<APOInitSystemEffects2 *>(pbyData)->pAPOEndpointProperties;
        } else if (cbDataSize >= sizeof(APOInitSystemEffects)) {
            pEndpointProps =
                reinterpret_cast<APOInitSystemEffects *>(pbyData)->pAPOEndpointProperties;
        }
    } else {
        ViPERLog(
            "[ViPER] Initialize: unknown cbDataSize=%u, trying base anyway\n", cbDataSize
        );
        HRESULT hr = CBaseAudioProcessingObject::Initialize(cbDataSize, pbyData);
        if (FAILED(hr)) {
            ViPERLog("[ViPER] Initialize: base init FAILED hr=0x%08X\n", hr);
            return hr;
        }
    }

    ResetChild();
    mEndpointId[0] = L'\0';

    if (pEndpointProps) {
        PROPVARIANT var;
        PropVariantInit(&var);
        PROPERTYKEY pkGuid = {
            {0x1da5d803,
             0xd492,
             0x4edd,
             {0x8c, 0x23, 0xe0, 0xc0, 0xff, 0xee, 0x7f, 0x0e}},
            4
        };
        if (SUCCEEDED(pEndpointProps->GetValue(pkGuid, &var))
            && var.vt == VT_LPWSTR && var.pwszVal) {
            wcsncpy_s(mEndpointId, var.pwszVal, _TRUNCATE);
#ifdef _DEBUG
            ViPERLog("[ViPER] Endpoint ID: %ls\n", mEndpointId);
#endif
        }
        PropVariantClear(&var);
    }

    HKEY hKey = nullptr;
    wchar_t childClsidStr[128] = {};
    auto queryChildClsid = [&](const wchar_t *valueName) -> bool {
        DWORD dwType = 0;
        DWORD cbData = sizeof(childClsidStr) - sizeof(wchar_t);
        memset(childClsidStr, 0, sizeof(childClsidStr));
        LONG r = RegQueryValueExW(
            hKey,
            valueName,
            nullptr,
            &dwType,
            reinterpret_cast<BYTE *>(childClsidStr),
            &cbData
        );
        childClsidStr[_countof(childClsidStr) - 1] = L'\0';
        return (r == ERROR_SUCCESS && dwType == REG_SZ && childClsidStr[0] != L'\0');
    };

    bool foundChildClsid = false;
    LONG res =
        RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\ViPER4Windows", 0, KEY_READ, &hKey);
    if (res == ERROR_SUCCESS) {
        // Strictly scope legacy child-APO chaining to the matching endpoint ID so
        // a wired OEM APO is never injected onto an unrelated Bluetooth A2DP endpoint.
        if (mEndpointId[0] != L'\0') {
            wchar_t keyName[128];
            swprintf_s(keyName, L"OrigCompMFX_%ls", mEndpointId);
            foundChildClsid = queryChildClsid(keyName);
            if (!foundChildClsid) {
                swprintf_s(keyName, L"OrigSFX_%ls", mEndpointId);
                foundChildClsid = queryChildClsid(keyName);
            }
        }
        RegCloseKey(hKey);
    }

    thread_local int sChildInitDepth = 0;
    if (foundChildClsid && sChildInitDepth == 0) {
        ViPERLog("[ViPER] Child APO CLSID from registry: %ls\n", childClsidStr);
        GUID childGuid{};
        HRESULT hrChild = CLSIDFromString(childClsidStr, &childGuid);
        if (SUCCEEDED(hrChild) && !IsEqualCLSID(childGuid, CLSID_ViPER4WindowsMFX)) {
            ++sChildInitDepth;
            hrChild = CoCreateInstance(
                childGuid,
                nullptr,
                CLSCTX_INPROC_SERVER,
                __uuidof(IAudioProcessingObject),
                reinterpret_cast<void **>(&mChildAPO)
            );
            if (SUCCEEDED(hrChild)) {
                hrChild = mChildAPO->QueryInterface(
                    __uuidof(IAudioProcessingObjectRT),
                    reinterpret_cast<void **>(&mChildRT)
                );
                if (FAILED(hrChild)) {
                    ViPERLog("[ViPER] Child QI for RT failed hr=0x%08X\n", hrChild);
                    ResetChild();
                }
            }
            if (mChildAPO) {
                hrChild = mChildAPO->QueryInterface(
                    __uuidof(IAudioProcessingObjectConfiguration),
                    reinterpret_cast<void **>(&mChildCfg)
                );
                if (FAILED(hrChild)) {
                    ViPERLog("[ViPER] Child QI for Config failed hr=0x%08X\n", hrChild);
                    ResetChild();
                }
            }
            if (mChildAPO) {
                hrChild = mChildAPO->Initialize(cbDataSize, pbyData);
                if (FAILED(hrChild)) {
                    ViPERLog("[ViPER] Child Initialize failed hr=0x%08X\n", hrChild);
                    ResetChild();
                } else {
                    ViPERLog("[ViPER] Child APO created and initialized OK\n");
                }
            }
            --sChildInitDepth;
        } else if (SUCCEEDED(hrChild)) {
            ViPERLog("[ViPER] Rejected self-recursive child APO CLSID\n");
        } else {
            ViPERLog("[ViPER] CLSIDFromString failed for child hr=0x%08X\n", hrChild);
        }
    } else {
#ifdef _DEBUG
        ViPERLog("[ViPER] No child APO CLSID found in registry (res=%ld)\n", res);
#endif
    }

#ifdef _DEBUG
    ViPERLog("[ViPER] Initialize: SUCCESS (child=%p)\n", mChildAPO);
#endif
    return S_OK;
}

STDMETHODIMP CViPER4WindowsMFX::IsInputFormatSupported(
    IAudioMediaType *pOppositeFormat,
    IAudioMediaType *pRequestedInputFormat,
    IAudioMediaType **ppSupportedInputFormat
) {
    if (!pRequestedInputFormat || !ppSupportedInputFormat) return E_POINTER;

#ifdef _DEBUG
    UNCOMPRESSEDAUDIOFORMAT format;
    HRESULT hrDbg = pRequestedInputFormat->GetUncompressedAudioFormat(&format);
    if (SUCCEEDED(hrDbg)) {
        ViPERLog(
            "[ViPER] IsInputFormatSupported (this=%p): type=%08X channels=%u bps=%u "
            "container=%u rate=%.0f\n",
            this,
            format.guidFormatType.Data1,
            format.dwSamplesPerFrame,
            format.dwValidBitsPerSample,
            format.dwBytesPerSampleContainer,
            format.fFramesPerSecond
        );
    }
#endif

    HRESULT hr = S_OK;
    if (mChildAPO) {
        hr = mChildAPO->IsInputFormatSupported(
            pOppositeFormat, pRequestedInputFormat, ppSupportedInputFormat
        );
#ifdef _DEBUG
        ViPERLog("[ViPER] IsInputFormatSupported: child returned hr=0x%08X\n", hr);
#endif
        if (SUCCEEDED(hr)) return hr;
    }

    hr = CBaseAudioProcessingObject::IsInputFormatSupported(
        pOppositeFormat, pRequestedInputFormat, ppSupportedInputFormat
    );
#ifdef _DEBUG
    ViPERLog(
        "[ViPER] IsInputFormatSupported (this=%p): base returned hr=0x%08X\n", this, hr
    );
#endif
    return hr;
}

STDMETHODIMP CViPER4WindowsMFX::LockForProcess(
    UINT32 u32NumInputConnections,
    APO_CONNECTION_DESCRIPTOR **ppInputConnections,
    UINT32 u32NumOutputConnections,
    APO_CONNECTION_DESCRIPTOR **ppOutputConnections
) {
    ViPERLog(
        "[ViPER] LockForProcess called (this=%p), inputs=%u outputs=%u\n",
        this,
        u32NumInputConnections,
        u32NumOutputConnections
    );

    if (mChildCfg) {
        HRESULT hrChild = mChildCfg->LockForProcess(
            u32NumInputConnections,
            ppInputConnections,
            u32NumOutputConnections,
            ppOutputConnections
        );
        ViPERLog("[ViPER] Child LockForProcess hr=0x%08X\n", hrChild);
    }

    HRESULT hr = CBaseAudioProcessingObject::LockForProcess(
        u32NumInputConnections,
        ppInputConnections,
        u32NumOutputConnections,
        ppOutputConnections
    );
    if (FAILED(hr)) {
        ViPERLog("[ViPER] LockForProcess: base FAILED hr=0x%08X\n", hr);
        return hr;
    }

    UNCOMPRESSEDAUDIOFORMAT format;
    hr = ppInputConnections[0]->pFormat->GetUncompressedAudioFormat(&format);
    if (SUCCEEDED(hr)) {
        mChannelCount = format.dwSamplesPerFrame;
        mSampleRate = static_cast<UINT32>(format.fFramesPerSecond);
    }
    if (mChannelCount == 0) mChannelCount = 2;
    mMaxFrames = ppInputConnections[0]->u32MaxFrameCount;
    if (mMaxFrames > 65536u) {
        mMaxFrames = 65536u;
    }
    mActiveSampleRate.store(mSampleRate, std::memory_order_release);
    mLockedOnce = true;

    // Lazily create ViPER engine, open SHM with true locked sample rate, and
    // start ParamWatchThread only for real locked APO instances!
    EnsureEngineInitialized();

    if (mEngine) {
        try {
            // Serialize with the param-watch thread, which may be dispatching
            // commands to the engine concurrently. Not the RT path, so blocking
            // here is fine.
            std::lock_guard<std::mutex> g(mEngineLock);
            mEngine->SetSamplingRate(mSampleRate);
            mEngine->resetAllEffects();
            // resetAllEffects cleared engine state, so the diff-apply baseline no
            // longer matches it: force BOTH a full param re-dispatch AND rate-dependent
            // BulkData slot rebuild (ArbEq FIR & headless Convolver IR resampling)!
            mHaveLastApplied = false;
            mLastSequence.store(0, std::memory_order_release);
            mLastBulkSlotSeq[VIPER_BULK_SLOT_ARB_EQ].store(0, std::memory_order_release);
            mLastBulkSlotSeq[VIPER_BULK_SLOT_CONVOLVER].store(0, std::memory_order_release);
            // Preallocate all DSP scratch & 64-bit stereo bus buffers off-RT
            // (guaranteed >= 4096 frames so APOProcess never allocates on the RT thread).
            const uint32_t preallocFrames = (mMaxFrames > 4096u) ? mMaxFrames : 4096u;
            mEngine->PrepareForMaxFrames(preallocFrames);
            mProcessBuffer.resize(static_cast<size_t>(preallocFrames) * 2u, 0.0);
            ViPERLog(
                "[ViPER] Engine configured: rate=%u 64-bit buffer=%zu simd=%s\n",
                mSampleRate,
                mProcessBuffer.size(),
                SimdDouble::SimdTierName(SimdDouble::DetectSimdTier())
            );
        } catch (const std::bad_alloc &) {
            ViPERLog("[ViPER] LockForProcess: out of memory preallocating DSP buffers\n");
            return E_OUTOFMEMORY;
        }
    }

    if (mSharedParams) {
        mSharedParams->apoSampleRate = mSampleRate;
    }

    // Start ParamWatchThread ONLY after mEngine is configured with the real
    // locked sample rate so the very first BulkData poll loads Convolver/ArbEq/
    // Liveprog directly at mSampleRate with zero 48k -> 192k race!
    StartParamWatch();

    ViPERLog(
        "[ViPER] LockForProcess (this=%p): SUCCESS ch=%u rate=%u maxFrames=%u\n",
        this,
        mChannelCount,
        mSampleRate,
        mMaxFrames
    );
    return S_OK;
}

STDMETHODIMP CViPER4WindowsMFX::UnlockForProcess() {
    ViPERLog("[ViPER] UnlockForProcess called (this=%p)\n", this);
    if (mChildCfg) {
        mChildCfg->UnlockForProcess();
    }
    return CBaseAudioProcessingObject::UnlockForProcess();
}

#pragma AVRT_CODE_BEGIN
STDMETHODIMP_(void) CViPER4WindowsMFX::APOProcess(
    UINT32 u32NumInputConnections,
    APO_CONNECTION_PROPERTY** ppInputConnections,
    UINT32 u32NumOutputConnections,
    APO_CONNECTION_PROPERTY** ppOutputConnections)
{
    if (u32NumInputConnections == 0 || u32NumOutputConnections == 0
        || ppInputConnections == nullptr || ppOutputConnections == nullptr
        || ppInputConnections[0] == nullptr || ppOutputConnections[0] == nullptr) {
        return;
    }

    const uint32_t apoProcessCount = mProcessCount++;
#ifdef _DEBUG
    // ViPERLog does file I/O — never allowed on the RT thread in release.
    if (apoProcessCount < 10) {
        float *pIn = reinterpret_cast<float *>(ppInputConnections[0]->pBuffer);
        float *pOut = reinterpret_cast<float *>(ppOutputConnections[0]->pBuffer);
        ViPERLog(
            "[ViPER] APOProcess #%u: flags=%u frames=%u inplace=%s child=%p in[0]=%.6f\n",
            apoProcessCount,
            ppInputConnections[0]->u32BufferFlags,
            ppInputConnections[0]->u32ValidFrameCount,
            (pIn == pOut) ? "YES" : "NO",
            mChildRT,
            (ppInputConnections[0]->u32ValidFrameCount > 0 && pIn) ? pIn[0] : 0.0f
        );
    }
#endif

    if (mSharedParams && (apoProcessCount & 0x0F) == 0) {
        auto now = std::chrono::system_clock::now();
        auto ms =
            std::chrono::duration_cast<std::chrono::milliseconds>(now.time_since_epoch())
                .count();
        mSharedParams->apoProcessTimeMs = static_cast<uint64_t>(ms);
        if (!mEngine || mEngine->IsCurrentStatsOwner()) {
            mSharedParams->apoSampleRate = mSampleRate;
        }
    }

    if (mChildRT) {
        mChildRT->APOProcess(
            u32NumInputConnections,
            ppInputConnections,
            u32NumOutputConnections,
            ppOutputConnections
        );
    }

    switch (ppInputConnections[0]->u32BufferFlags) {
        case BUFFER_VALID:
        case BUFFER_SILENT: {
            float *pInput = reinterpret_cast<float *>(ppInputConnections[0]->pBuffer);
            float *pOutput = reinterpret_cast<float *>(ppOutputConnections[0]->pBuffer);
            UINT32 frameCount = ppInputConnections[0]->u32ValidFrameCount;
            if (!pOutput) {
                ppOutputConnections[0]->u32ValidFrameCount = 0;
                break;
            }

            const size_t totalBytes =
                static_cast<size_t>(frameCount) * static_cast<size_t>(mChannelCount) * sizeof(float);
            if (ppInputConnections[0]->u32BufferFlags == BUFFER_SILENT) {
                memset(pOutput, 0, totalBytes);
            } else if (!mChildRT && pInput && pOutput != pInput) {
                memcpy(pOutput, pInput, totalBytes);
            }

            bool masterOn = mMasterEnabled.load(std::memory_order_relaxed);
            {
                // Scoped MXCSR FTZ/DAZ strictly around our 64-bit DSP + telemetry
                // (after mChildRT->APOProcess, restored cleanly before return).
                ScopedFtzDazGuard mxcsrGuard;

                // Hold mEngineLock across BOTH chunked DSP processing and the deferred
                // UpdateStreamTelemetry seqlock commit so ParamWatchThread/Reset cannot
                // mutate engine metering buffers concurrently with WriteProcessStatsFieldsLocked.
                std::unique_lock<std::mutex> engineGuard(mEngineLock, std::defer_lock);
                if (mEngine && frameCount > 0 && masterOn) {
                    // Never block the RT thread on mEngineLock: if busy, skip
                    // DSP for this block (pOutput already carries dry signal).
                    if (!engineGuard.try_lock()) {
                        mEngine->RecordRtLockSkip();
                    } else if (mProcessBuffer.size() >= 2u) {
                        // Process in preallocated chunks so APOProcess NEVER
                        // calls mProcessBuffer.resize() on the RT thread.
                        const UINT32 chunkCap = static_cast<UINT32>(mProcessBuffer.size() / 2u);
                        UINT32 doneFrames = 0;
                        while (doneFrames < frameCount) {
                            const UINT32 chunk = (frameCount - doneFrames < chunkCap)
                                ? (frameCount - doneFrames)
                                : chunkCap;
                            float *chunkOut = pOutput + static_cast<size_t>(doneFrames) * mChannelCount;

                            if (mChannelCount == 2) {
                                const size_t totalSamples = static_cast<size_t>(chunk) * 2u;
                                SimdDouble::ConvertFloatToDouble(
                                    mProcessBuffer.data(), chunkOut, totalSamples
                                );
                                mEngine->process(mProcessBuffer, chunk, true);
                                SimdDouble::ConvertDoubleToFloat(
                                    chunkOut, mProcessBuffer.data(), totalSamples
                                );
                            } else if (mChannelCount == 1) {
                                for (size_t i = 0; i < static_cast<size_t>(chunk); i++) {
                                    const double s = static_cast<double>(chunkOut[i]);
                                    mProcessBuffer[i * 2u] = s;
                                    mProcessBuffer[i * 2u + 1u] = s;
                                }
                                mEngine->process(mProcessBuffer, chunk, true);
                                for (size_t i = 0; i < static_cast<size_t>(chunk); i++) {
                                    chunkOut[i] = static_cast<float>(mProcessBuffer[i * 2u]);
                                }
                            } else {
                                const size_t chStride = static_cast<size_t>(mChannelCount);
                                for (size_t i = 0; i < static_cast<size_t>(chunk); i++) {
                                    mProcessBuffer[i * 2u] =
                                        static_cast<double>(chunkOut[i * chStride]);
                                    mProcessBuffer[i * 2u + 1u] =
                                        static_cast<double>(chunkOut[i * chStride + 1u]);
                                }
                                mEngine->process(mProcessBuffer, chunk, true);
                                for (size_t i = 0; i < static_cast<size_t>(chunk); i++) {
                                    chunkOut[i * chStride] =
                                        static_cast<float>(mProcessBuffer[i * 2u]);
                                    chunkOut[i * chStride + 1u] =
                                        static_cast<float>(mProcessBuffer[i * 2u + 1u]);
                                }
                            }
                            doneFrames += chunk;
                        }
                    }
                }

                // Update live stream & 64-bit SIMD pipeline telemetry on EVERY packet
                // (active playback, Master-OFF passthrough, or BUFFER_SILENT).
                // When masterOn is true, inspect actual post-DSP pOutput so Signal
                // Generator and decaying Convolver/Reverb tails remain ACTIVE even when
                // WASAPI tagged the dry input BUFFER_SILENT.
                if (mEngine) {
                    const bool isSilentBuf =
                        (ppInputConnections[0]->u32BufferFlags == BUFFER_SILENT) && !masterOn;
                    const bool inPlaceBuf = (pInput == pOutput);
                    constexpr uint32_t kApoFlags = static_cast<uint32_t>(
                        APO_FLAG_SAMPLESPERFRAME_MUST_MATCH | APO_FLAG_FRAMESPERSECOND_MUST_MATCH
                        | APO_FLAG_BITSPERSAMPLE_MUST_MATCH | APO_FLAG_INPLACE
                    );
                    mEngine->UpdateStreamTelemetry(
                        pOutput,
                        frameCount,
                        mChannelCount,
                        mSampleRate,
                        mMaxFrames,
                        isSilentBuf,
                        inPlaceBuf,
                        masterOn,
                        kApoFlags,
                        engineGuard.owns_lock()
                    );
                }
            }

            ppOutputConnections[0]->u32ValidFrameCount = frameCount;
            ppOutputConnections[0]->u32BufferFlags = BUFFER_VALID;
            break;
        }
        default:
            break;
    }
}
#pragma AVRT_CODE_END

void CViPER4WindowsMFX::TryOpenSharedMemory() {
    if (mSharedParams && mParamEvent && mBulkData && mBulkEvent) {
        return;
    }

    ULONGLONG now = GetTickCount64();
    if (mLastShmAttempt != 0 && (now - mLastShmAttempt) < 500) return;
    mLastShmAttempt = now;

    // Build hardened SDDLs (fail closed on SDDL error — never pass nullptr DACL).
    SECURITY_ATTRIBUTES saParams{};
    saParams.nLength = sizeof(saParams);
    const BOOL hasParamsSd = ConvertStringSecurityDescriptorToSecurityDescriptorA(
        viper_ipc_sec::kParamsSectionSddl, SDDL_REVISION_1, &saParams.lpSecurityDescriptor, nullptr
    );
    SECURITY_ATTRIBUTES saBulk{};
    saBulk.nLength = sizeof(saBulk);
    const BOOL hasBulkSd = ConvertStringSecurityDescriptorToSecurityDescriptorA(
        viper_ipc_sec::kBulkSectionSddl, SDDL_REVISION_1, &saBulk.lpSecurityDescriptor, nullptr
    );
    SECURITY_ATTRIBUTES saEvent{};
    saEvent.nLength = sizeof(saEvent);
    const BOOL hasEventSd = ConvertStringSecurityDescriptorToSecurityDescriptorA(
        viper_ipc_sec::kEventSddl, SDDL_REVISION_1, &saEvent.lpSecurityDescriptor, nullptr
    );
    if (!hasParamsSd || !hasBulkSd || !hasEventSd) {
        if (!mLoggedShmWaiting) {
            mLoggedShmWaiting = true;
            ViPERLogLevel(
                "ERROR", "SHM", "SDDL conversion failed in TryOpenSharedMemory (err=%lu)", GetLastError()
            );
        }
    }

    if (!mSharedParams) {
        mMapFile = OpenFileMappingW(
            FILE_MAP_READ | FILE_MAP_WRITE | READ_CONTROL, FALSE, VIPER_SHM_NAME
        );
        if (!mMapFile && hasParamsSd) {
            mMapFile = CreateFileMappingW(
                INVALID_HANDLE_VALUE, &saParams, PAGE_READWRITE, 0, 4096, VIPER_SHM_NAME
            );
            if (!mMapFile) {
                mMapFile = OpenFileMappingW(
                    FILE_MAP_READ | FILE_MAP_WRITE | READ_CONTROL, FALSE, VIPER_SHM_NAME
                );
            }
        }
        DWORD openErr = GetLastError();
        if (mMapFile) {
            auto *view = static_cast<ViPERSharedParams *>(MapViewOfFile(
                mMapFile, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, sizeof(ViPERSharedParams)
            ));
            if (view && viper_ipc_sec::VerifyKernelSectionSecurity(
                            mMapFile, view, sizeof(ViPERSharedParams)
                        )) {
                mSharedParams = view;
                if (mLockedOnce) {
                    mSharedParams->apoSampleRate = mSampleRate;
                }
                snprintf(
                    mSharedParams->apoVersionString,
                    sizeof(mSharedParams->apoVersionString),
                    "%s(%s)",
                    VERSION_NAME,
                    VIPER_STRINGIFY(VERSION_CODE)
                );
                strncpy_s(
                    mSharedParams->apoArchString,
                    sizeof(mSharedParams->apoArchString),
                    kArch,
                    _TRUNCATE
                );
                mLastSequence.store(UINT32_MAX, std::memory_order_relaxed);
                mLoggedShmWaiting = false;
                ViPERLogLevel(
                    "INFO", "SHM", "Connected to ViPER4Windows Params SHM (%p, ver=%s)",
                    mSharedParams, mSharedParams->apoVersionString
                );
            } else {
                if (view) {
                    ViPERLogLevel(
                        "ERROR",
                        "SHM",
                        "Rejected Params SHM: untrusted owner/DACL/backing or undersized view"
                    );
                    UnmapViewOfFile(view);
                } else {
                    ViPERLogLevel(
                        "ERROR", "SHM", "MapViewOfFile(Params) failed: err=%lu", GetLastError()
                    );
                }
                CloseHandle(mMapFile);
                mMapFile = nullptr;
            }
        } else if (!mLoggedShmWaiting) {
            mLoggedShmWaiting = true;
            ViPERLogLevel(
                "WARN",
                "SHM",
                "Could not open or create %ls (err=%lu)",
                VIPER_SHM_NAME,
                openErr
            );
        }
    }

    if (!mParamEvent) {
        mParamEvent = OpenEventW(SYNCHRONIZE, FALSE, VIPER_EVENT_NAME);
        if (!mParamEvent && hasEventSd) {
            mParamEvent = CreateEventW(&saEvent, FALSE, FALSE, VIPER_EVENT_NAME);
            if (!mParamEvent) {
                mParamEvent = OpenEventW(SYNCHRONIZE, FALSE, VIPER_EVENT_NAME);
            }
        }
        if (!mParamEvent && !mLoggedShmWaiting) {
            mLoggedShmWaiting = true;
            ViPERLogLevel(
                "WARN",
                "SHM",
                "Could not open or create %ls (err=%lu)",
                VIPER_EVENT_NAME,
                GetLastError()
            );
        }
    }
    if (!mBulkData) {
        if (!mBulkMapFile) {
            mBulkMapFile = OpenFileMappingW(
                FILE_MAP_READ | READ_CONTROL, FALSE, VIPER_BULK_SHM_NAME
            );
            if (!mBulkMapFile && hasBulkSd) {
                mBulkMapFile = CreateFileMappingW(
                    INVALID_HANDLE_VALUE,
                    &saBulk,
                    PAGE_READWRITE,
                    0,
                    VIPER_BULK_SHM_SIZE,
                    VIPER_BULK_SHM_NAME
                );
                if (!mBulkMapFile) {
                    mBulkMapFile = OpenFileMappingW(
                        FILE_MAP_READ | READ_CONTROL, FALSE, VIPER_BULK_SHM_NAME
                    );
                }
            }
        }
        if (mBulkMapFile) {
            const auto *view = static_cast<const uint8_t *>(
                MapViewOfFile(mBulkMapFile, FILE_MAP_READ, 0, 0, VIPER_BULK_SHM_SIZE)
            );
            if (view && viper_ipc_sec::VerifyKernelSectionSecurity(
                            mBulkMapFile, view, VIPER_BULK_SHM_SIZE
                        )) {
                mBulkData = view;
                // Force fresh load of all 4 persistent slots for this APO instance!
                for (uint32_t i = 0; i < VIPER_BULK_SLOT_COUNT; ++i) {
                    mLastBulkSlotSeq[i].store(0, std::memory_order_release);
                }
                ViPERLogLevel(
                    "INFO", "BulkData", "Connected to BulkData v2 persistent 8MB mapping (%p)", mBulkData
                );
            } else {
                if (view) {
                    ViPERLogLevel(
                        "ERROR",
                        "BulkData",
                        "Rejected BulkData_v2 SHM: untrusted owner/DACL/backing or undersized view"
                    );
                    UnmapViewOfFile(view);
                } else {
                    ViPERLogLevel(
                        "ERROR", "BulkData", "MapViewOfFile(BulkData_v2) failed: err=%lu", GetLastError()
                    );
                }
                CloseHandle(mBulkMapFile);
                mBulkMapFile = nullptr;
            }
        }
    }
    if (!mBulkEvent) {
        mBulkEvent = OpenEventW(SYNCHRONIZE, FALSE, VIPER_BULK_EVENT_NAME);
        if (!mBulkEvent && hasEventSd) {
            mBulkEvent = CreateEventW(&saEvent, FALSE, FALSE, VIPER_BULK_EVENT_NAME);
            if (!mBulkEvent) {
                mBulkEvent = OpenEventW(SYNCHRONIZE, FALSE, VIPER_BULK_EVENT_NAME);
            }
        }
        if (!mBulkEvent && !mLoggedShmWaiting) {
            mLoggedShmWaiting = true;
            ViPERLogLevel(
                "WARN",
                "BulkData",
                "Could not open or create %ls (err=%lu)",
                VIPER_BULK_EVENT_NAME,
                GetLastError()
            );
        }
    }

    if (hasParamsSd && saParams.lpSecurityDescriptor) LocalFree(saParams.lpSecurityDescriptor);
    if (hasBulkSd && saBulk.lpSecurityDescriptor) LocalFree(saBulk.lpSecurityDescriptor);
    if (hasEventSd && saEvent.lpSecurityDescriptor) LocalFree(saEvent.lpSecurityDescriptor);
}

void CViPER4WindowsMFX::CloseSharedMemory() {
    if (mSharedParams) {
        UnmapViewOfFile(mSharedParams);
        mSharedParams = nullptr;
    }
    if (mMapFile) {
        CloseHandle(mMapFile);
        mMapFile = nullptr;
    }
    if (mParamEvent) {
        CloseHandle(mParamEvent);
        mParamEvent = nullptr;
    }
    if (mBulkData) {
        UnmapViewOfFile(mBulkData);
        mBulkData = nullptr;
    }
    if (mBulkMapFile) {
        CloseHandle(mBulkMapFile);
        mBulkMapFile = nullptr;
    }
    if (mBulkEvent) {
        CloseHandle(mBulkEvent);
        mBulkEvent = nullptr;
    }
    if (mLiveprogConsole) {
        UnmapViewOfFile(mLiveprogConsole);
        mLiveprogConsole = nullptr;
    }
    if (mConsoleMapFile) {
        CloseHandle(mConsoleMapFile);
        mConsoleMapFile = nullptr;
    }
}

void CViPER4WindowsMFX::StartParamWatch() {
    if (mWatchThread) return;
    mShutdownEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    mWatchThread = CreateThread(nullptr, 0, ParamWatchThread, this, 0, nullptr);
}

void CViPER4WindowsMFX::StopParamWatch() {
    if (mShutdownEvent) {
        SetEvent(mShutdownEvent);
    }
    if (mWatchThread) {
        WaitForSingleObject(mWatchThread, INFINITE);
        CloseHandle(mWatchThread);
        mWatchThread = nullptr;
    }
    if (mShutdownEvent) {
        CloseHandle(mShutdownEvent);
        mShutdownEvent = nullptr;
    }
}

unsigned long __stdcall CViPER4WindowsMFX::ParamWatchThread(void *parameter) {
    auto *self = static_cast<CViPER4WindowsMFX *>(parameter);

    DWORD taskIndex = 0;
    HANDLE mmcssHandle = AvSetMmThreadCharacteristicsW(L"Audio", &taskIndex);

    while (true) {
        self->TryOpenSharedMemory();

        // Always sync BulkData slots BEFORE params so newly spawned APO
        // instances have Convolver/DDC/ArbEq/Liveprog loaded immediately when
        // their enable flags turn ON!
        self->CheckBulkSlots();
        self->CheckAndApplyParams();

        HANDLE handles[3] = {self->mShutdownEvent, nullptr, nullptr};
        DWORD handleCount = 1;
        if (self->mBulkEvent) {
            handles[handleCount++] = self->mBulkEvent;
        }
        if (self->mParamEvent) {
            handles[handleCount++] = self->mParamEvent;
        }

        // Responsive 25ms poll when connected guarantees EVERY concurrent APO
        // instance catches updates within <=25ms even if another instance
        // consumes the auto-reset event wakeup!
        DWORD timeout = (self->mSharedParams != nullptr) ? 25 : 500;
        DWORD result = WaitForMultipleObjects(handleCount, handles, FALSE, timeout);
        if (result == WAIT_OBJECT_0) break;

        self->CheckBulkSlots();
        self->CheckAndApplyParams();
    }

    if (mmcssHandle) {
        AvRevertMmThreadCharacteristics(mmcssHandle);
    }
    return 0;
}

void CViPER4WindowsMFX::CheckAndApplyParams() {
    if (!mSharedParams) return;

    const auto *volSeq = reinterpret_cast<const volatile uint32_t *>(&mSharedParams->sequenceNumber);
    const uint32_t seq = *volSeq;
    if (seq == 0) return;
    if (seq != mLastSequence.load(std::memory_order_relaxed)) {
        MemoryBarrier();
        ViPERSharedParams newParams;
        memcpy(&newParams, mSharedParams, sizeof(ViPERSharedParams));
        MemoryBarrier();
        if (*volSeq != seq) return;
        mLastSequence.store(seq, std::memory_order_relaxed);

        {
            std::lock_guard<std::mutex> g(mEngineLock);
            ApplyParamsToEngine(newParams);
        }
    }
}

void CViPER4WindowsMFX::PublishLiveprogConsole(const LiveprogCompileReport &report) {
    if (!mLiveprogConsole) return;

    std::lock_guard<std::mutex> lock(g_liveprogConsoleMutex);

    InterlockedIncrement(reinterpret_cast<volatile LONG *>(&mLiveprogConsole->writeSeq));
    MemoryBarrier();

    mLiveprogConsole->magic = VIPER_LIVEPROG_CONSOLE_MAGIC;
    mLiveprogConsole->version = 1;
    InterlockedIncrement(reinterpret_cast<volatile LONG *>(&mLiveprogConsole->compileSeq));
    mLiveprogConsole->statusCode = report.statusCode;
    mLiveprogConsole->initTimeUs = report.initTimeUs;
    mLiveprogConsole->compileTimeUs = report.compileTimeUs;

    memset(mLiveprogConsole->errorMsg, 0, sizeof(mLiveprogConsole->errorMsg));
    if (!report.errorMsg.empty()) {
        strncpy_s(
            mLiveprogConsole->errorMsg,
            sizeof(mLiveprogConsole->errorMsg),
            report.errorMsg.c_str(),
            _TRUNCATE
        );
    }

    const size_t maxConsole = sizeof(mLiveprogConsole->consoleText) - 1;
    const size_t copyLen =
        (report.consoleOutput.size() < maxConsole) ? report.consoleOutput.size() : maxConsole;
    if (copyLen > 0) {
        memcpy(mLiveprogConsole->consoleText, report.consoleOutput.data(), copyLen);
    }
    mLiveprogConsole->consoleText[copyLen] = '\0';
    mLiveprogConsole->consoleBytes = static_cast<uint32_t>(copyLen);

    MemoryBarrier();
    InterlockedIncrement(reinterpret_cast<volatile LONG *>(&mLiveprogConsole->writeSeq));
}

void CViPER4WindowsMFX::CheckBulkSlots() {
    if (!mBulkData || !mEngine) return;
    ProcessBulkSlot(VIPER_BULK_SLOT_DDC, VIPER_BULK_DDC_OFFSET, VIPER_BULK_DDC_CAPACITY);
    ProcessBulkSlot(VIPER_BULK_SLOT_CONVOLVER, VIPER_BULK_CONV_OFFSET, VIPER_BULK_CONV_CAPACITY);
    ProcessBulkSlot(VIPER_BULK_SLOT_ARB_EQ, VIPER_BULK_ARBEQ_OFFSET, VIPER_BULK_ARBEQ_CAPACITY);
    ProcessBulkSlot(VIPER_BULK_SLOT_LIVEPROG, VIPER_BULK_LIVEPROG_OFFSET, VIPER_BULK_LIVEPROG_CAPACITY);
}

void CViPER4WindowsMFX::ProcessBulkSlot(
    uint32_t slotIndex, uint32_t slotOffset, uint32_t slotCapacity
) {
    const uint8_t *slotPtr = mBulkData + slotOffset;
    const auto *volHdr = reinterpret_cast<const volatile ViPERBulkSlotHeader *>(slotPtr);

    const uint32_t seq1 = volHdr->writeSeq;
    // Seqlock: 0 = never written, odd = writer active, same = already applied.
    if (seq1 == 0 || (seq1 & 1u) != 0
        || seq1 == mLastBulkSlotSeq[slotIndex].load(std::memory_order_acquire)) {
        return;
    }

    MemoryBarrier();
    ViPERBulkSlotHeader hdr{};
    memcpy(&hdr, slotPtr, sizeof(ViPERBulkSlotHeader));

    const uint32_t maxPayload = slotCapacity - sizeof(ViPERBulkSlotHeader);
    if (hdr.magic != VIPER_BULK_MAGIC || hdr.version != VIPER_BULK_VERSION
        || hdr.dataSize > maxPayload) {
        return;
    }

    std::vector<uint8_t> localPayload(hdr.dataSize);
    if (hdr.dataSize > 0) {
        memcpy(localPayload.data(), slotPtr + sizeof(ViPERBulkSlotHeader), hdr.dataSize);
    }

    MemoryBarrier();
    if (volHdr->writeSeq != seq1) {
        // Writer modified the slot mid-copy — retry cleanly on next poll!
        return;
    }

    if (hdr.dataSize > 0) {
        const uint32_t actualCrc = CalcBulkCrc32(localPayload.data(), hdr.dataSize);
        if (actualCrc != hdr.crc32) {
            ViPERLogLevel(
                "ERROR",
                "BulkData",
                "Slot %u CRC mismatch (calc=0x%08X exp=0x%08X size=%u) — ignoring corrupt payload",
                slotIndex,
                actualCrc,
                hdr.crc32,
                hdr.dataSize
            );
            mLastBulkSlotSeq[slotIndex].store(seq1, std::memory_order_release);
            return;
        }
    }

    // Advance sequence now that snapshot is verified (prevents infinite retry on bad data).
    mLastBulkSlotSeq[slotIndex].store(seq1, std::memory_order_release);

    switch (hdr.command) {
        case VIPER_BULK_CMD_DDC: {
            if (hdr.dataSize == 0 || hdr.arg1 == 0) {
                std::lock_guard<std::mutex> g(mEngineLock);
                mEngine->LoadDdcCoeffs(0, nullptr, nullptr);
                ViPERLogLevel("INFO", "DDC", "Cleared DDC coefficients (seq=%u)", seq1);
                break;
            }
            const uint32_t floatCount = hdr.arg1; // float count per SR (44.1k + 48k)
            if (static_cast<uint64_t>(floatCount) * 2 * sizeof(float) > hdr.dataSize) {
                ViPERLogLevel(
                    "ERROR",
                    "DDC",
                    "Invalid DDC payload size (%u bytes for %u floats/SR)",
                    hdr.dataSize,
                    floatCount
                );
                break;
            }
            const float *c441 = reinterpret_cast<const float *>(localPayload.data());
            const float *c48 = c441 + floatCount;
            {
                std::lock_guard<std::mutex> g(mEngineLock);
                mEngine->LoadDdcCoeffs(floatCount, c441, c48);
            }
            ViPERLogLevel(
                "INFO",
                "DDC",
                "Loaded DDC profile: %u biquad sections (%u floats/SR, seq=%u)",
                floatCount / 5,
                floatCount,
                seq1
            );
            break;
        }

        case VIPER_BULK_CMD_CONVOLVER: {
            if (hdr.dataSize == 0 || hdr.arg1 == 0 || hdr.arg2 == 0) {
                // Off mEngineLock — Convolver handles microsecond swap internally!
                mEngine->UnloadConvolverKernel();
                ViPERLogLevel("INFO", "Convolver", "Unloaded IR kernel (seq=%u)", seq1);
                break;
            }
            const uint32_t channels = hdr.arg1;
            const uint32_t frames = hdr.arg2;
            if ((channels != 1u && channels != 2u && channels != 4u)
                || frames < 16u || frames > 4u * 1024u * 1024u) {
                ViPERLogLevel(
                    "ERROR",
                    "Convolver",
                    "Invalid IR geometry (%u ch x %u frames, seq=%u)",
                    channels,
                    frames,
                    seq1
                );
                break;
            }
            const uint64_t expectedBytes =
                static_cast<uint64_t>(channels) * frames * sizeof(float);
            if (expectedBytes > hdr.dataSize) {
                ViPERLogLevel(
                    "ERROR",
                    "Convolver",
                    "Truncated IR payload (%u bytes < expected %llu for %uch x %u frames)",
                    hdr.dataSize,
                    expectedBytes,
                    channels,
                    frames
                );
                break;
            }
            const float *samples = reinterpret_cast<const float *>(localPayload.data());
            uint32_t effectiveFrames = frames;
            uint32_t effectiveCrc = hdr.crc32;
            std::vector<double> resampledDoubleBuf;
            const uint32_t irRate = hdr.arg3;
            const uint32_t hostRate = mActiveSampleRate.load(std::memory_order_acquire);

            // Headless Hi-Res safeguard: resample directly in 64-bit double off-lock
            // so Convolver stays pitch-exact and 0 dB gain-exact with zero float32 loss!
            bool ok = false;
            if (irRate >= 8000u && irRate <= 768000u
                && hostRate >= 8000u && hostRate <= 768000u
                && irRate != hostRate) {
                resampledDoubleBuf = LanczosResampler::ResampleImpulseInterleavedDouble(
                    samples, frames, channels, irRate, hostRate, 1500000u
                );
                if (resampledDoubleBuf.size() >= static_cast<size_t>(channels) * 16u) {
                    effectiveFrames = static_cast<uint32_t>(resampledDoubleBuf.size() / channels);
                    ViPERLogLevel(
                        "INFO",
                        "Convolver",
                        "Headless 64-bit Lanczos-3 IR resample %u -> %u Hz (%u -> %u frames)",
                        irRate,
                        hostRate,
                        frames,
                        effectiveFrames
                    );
                    ok = mEngine->LoadConvolverKernelDirectDouble(
                        resampledDoubleBuf.data(), effectiveFrames, channels, 0
                    );
                } else {
                    ok = mEngine->LoadConvolverKernelDirect(
                        samples, effectiveFrames, channels, effectiveCrc
                    );
                }
            } else {
                ok = mEngine->LoadConvolverKernelDirect(
                    samples, effectiveFrames, channels, effectiveCrc
                );
            }
            if (ok) {
                ViPERLogLevel(
                    "INFO",
                    "Convolver",
                    "Loaded IR kernel OK: %u ch, %u frames (%.1f ms @ %u Hz, seq=%u)",
                    channels,
                    effectiveFrames,
                    (hostRate > 0) ? (effectiveFrames * 1000.0 / hostRate) : 0.0,
                    hostRate,
                    seq1
                );
            } else {
                ViPERLogLevel(
                    "ERROR",
                    "Convolver",
                    "Failed to build FFT kernel (%u ch, %u frames, seq=%u)",
                    channels,
                    frames,
                    seq1
                );
            }
            break;
        }

        case VIPER_BULK_CMD_ARB_EQ: {
            const bool linearPhase = (hdr.arg1 != 0);
            std::string eqStr(
                reinterpret_cast<const char *>(localPayload.data()), localPayload.size()
            );
            // Builds FIR kernel OFF mEngineLock — zero RT audio dropout!
            const bool ok = mEngine->LoadArbEqConfig(eqStr, linearPhase);
            ViPERLogLevel(
                ok ? "INFO" : "WARN",
                "ArbEQ",
                "Loaded Arbitrary EQ (%u bytes, linearPhase=%d, ok=%d, seq=%u)",
                hdr.dataSize,
                linearPhase ? 1 : 0,
                ok ? 1 : 0,
                seq1
            );
            break;
        }

        case VIPER_BULK_CMD_LIVEPROG: {
            std::string script(
                reinterpret_cast<const char *>(localPayload.data()), localPayload.size()
            );
            LiveprogCompileReport report{};
            // Compiles EEL2 VM & executes @init OFF mEngineLock — zero RT dropout!
            const bool ok = mEngine->LoadLiveprogScript(script, &report);
            PublishLiveprogConsole(report);
            if (ok) {
                ViPERLogLevel(
                    "INFO",
                    "Liveprog",
                    "Compiled EEL2 script OK (%u bytes, compile=%.2fms, init=%.3fms, seq=%u)",
                    hdr.dataSize,
                    report.compileTimeUs / 1000.0,
                    report.initTimeUs / 1000.0,
                    seq1
                );
            } else {
                ViPERLogLevel(
                    "ERROR",
                    "Liveprog",
                    "EEL2 script error (code=%d): %s",
                    report.statusCode,
                    report.errorMsg.c_str()
                );
            }
            break;
        }

        default:
            ViPERLogLevel("WARN", "BulkData", "Unknown bulk command %u in slot %u", hdr.command, slotIndex);
            break;
    }
}

void CViPER4WindowsMFX::ApplyParamsToEngine(const ViPERSharedParams &p) {
    static std::atomic<unsigned> applyCount{0};
    const unsigned count = applyCount.fetch_add(1, std::memory_order_relaxed);
    if (count < 20) {
        ViPERLog(
            "[ViPER] ApplyParamsToEngine #%u: master=%u fxType=%u vol=%u bass=%u "
            "clarity=%u seq=%u\n",
            count,
            p.masterEnabled,
            p.fxType,
            p.outputVolume,
            p.viperBassEnabled,
            p.viperClarityEnabled,
            p.sequenceNumber
        );
    }

    auto cmd = [this](int param, int v1, int v2 = 0, int v3 = 0, int v4 = 0) {
        mEngine->DispatchCommand(param, v1, v2, v3, v4, 0, nullptr);
    };

    mMasterEnabled.store(p.masterEnabled != 0, std::memory_order_relaxed);
    if (!p.masterEnabled) {
        mEngine->resetAllEffects();
        // resetAllEffects cleared engine state, so the diff baseline below is
        // stale: force a full re-dispatch on the next master-ON apply.
        mHaveLastApplied = false;
        return;
    }

    bool isSpk = (p.fxType == 1);
    // PARAM_FX_TYPE_SWITCH has no handler in ViPER::DispatchCommand; HP/SPK
    // mode is carried entirely by the per-param IDs below, so nothing is sent.

    // Diff-apply: only dispatch groups whose source fields changed since the
    // last applied snapshot. A full re-apply is ~230 dispatches under
    // mEngineLock (the RT thread bypasses the engine while it is held); a
    // single toggle now costs a handful of commands instead. Force everything
    // when there is no valid baseline or when fxType flipped (every param ID
    // switches between the HP and SPK banks).
    const ViPERSharedParams &prev = mLastApplied;
    const bool force = !mHaveLastApplied || p.fxType != prev.fxType;
// Byte-compare the packed field range [firstField, lastField] between the
// incoming snapshot and the applied baseline. Each group's fields are
// contiguous and in declaration order in ViPERSharedParams.
#define VIPER_CHANGED(firstField, lastField) \
    (force || memcmp(&p.firstField, &prev.firstField, \
                  offsetof(ViPERSharedParams, lastField) + sizeof(p.lastField) \
                      - offsetof(ViPERSharedParams, firstField)) != 0)

    if (VIPER_CHANGED(outputVolume, limiterThreshold)) {
        cmd(isSpk ? PARAM_SPK_OUTPUT_VOLUME : PARAM_HP_OUTPUT_VOLUME, p.outputVolume);
        cmd(isSpk ? PARAM_SPK_CHANNEL_PAN : PARAM_HP_CHANNEL_PAN, p.channelPan);
        cmd(isSpk ? PARAM_SPK_LIMITER : PARAM_HP_LIMITER, p.limiterThreshold);
    }

    if (VIPER_CHANGED(agcEnabled, agcThreshold)) {
        cmd(isSpk ? PARAM_SPK_AGC_ENABLE : PARAM_HP_AGC_ENABLE, p.agcEnabled);
        cmd(isSpk ? PARAM_SPK_AGC_RATIO : PARAM_HP_AGC_RATIO, p.agcStrength);
        cmd(isSpk ? PARAM_SPK_AGC_VOLUME : PARAM_HP_AGC_VOLUME, p.agcThreshold);
        cmd(isSpk ? PARAM_SPK_AGC_MAX_SCALER : PARAM_HP_AGC_MAX_SCALER, p.agcMaxGain);
    }

    if (VIPER_CHANGED(ddcEnabled, ddcEnabled)) {
        cmd(isSpk ? PARAM_SPK_DDC_ENABLE : PARAM_HP_DDC_ENABLE, p.ddcEnabled);
    }

    if (VIPER_CHANGED(fetCompressorEnabled, fetCompressorNoClip)) {
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_ENABLE : PARAM_HP_FET_COMPRESSOR_ENABLE,
            p.fetCompressorEnabled);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_THRESHOLD
                  : PARAM_HP_FET_COMPRESSOR_THRESHOLD,
            p.fetCompressorThreshold);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_RATIO : PARAM_HP_FET_COMPRESSOR_RATIO,
            p.fetCompressorRatio);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_KNEE : PARAM_HP_FET_COMPRESSOR_KNEE,
            p.fetCompressorKnee);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_AUTO_KNEE
                  : PARAM_HP_FET_COMPRESSOR_AUTO_KNEE,
            p.fetCompressorAutoKnee);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_GAIN : PARAM_HP_FET_COMPRESSOR_GAIN,
            p.fetCompressorGain);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_AUTO_GAIN
                  : PARAM_HP_FET_COMPRESSOR_AUTO_GAIN,
            p.fetCompressorAutoGain);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_ATTACK : PARAM_HP_FET_COMPRESSOR_ATTACK,
            p.fetCompressorAttack);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_AUTO_ATTACK
                  : PARAM_HP_FET_COMPRESSOR_AUTO_ATTACK,
            p.fetCompressorAutoAttack);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_RELEASE : PARAM_HP_FET_COMPRESSOR_RELEASE,
            p.fetCompressorRelease);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_AUTO_RELEASE
                  : PARAM_HP_FET_COMPRESSOR_AUTO_RELEASE,
            p.fetCompressorAutoRelease);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_KNEE_MULTI
                  : PARAM_HP_FET_COMPRESSOR_KNEE_MULTI,
            p.fetCompressorKneeMulti);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_MAX_ATTACK
                  : PARAM_HP_FET_COMPRESSOR_MAX_ATTACK,
            p.fetCompressorMaxAttack);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_MAX_RELEASE
                  : PARAM_HP_FET_COMPRESSOR_MAX_RELEASE,
            p.fetCompressorMaxRelease);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_CREST : PARAM_HP_FET_COMPRESSOR_CREST,
            p.fetCompressorCrest);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_ADAPT : PARAM_HP_FET_COMPRESSOR_ADAPT,
            p.fetCompressorAdapt);
        cmd(isSpk ? PARAM_SPK_FET_COMPRESSOR_NO_CLIP : PARAM_HP_FET_COMPRESSOR_NO_CLIP,
            p.fetCompressorNoClip);
    }

    if (VIPER_CHANGED(spectrumExtensionEnabled, spectrumExtensionExciter)) {
        cmd(isSpk ? PARAM_SPK_SPECTRUM_EXTENSION_ENABLE
                  : PARAM_HP_SPECTRUM_EXTENSION_ENABLE,
            p.spectrumExtensionEnabled);
        cmd(isSpk ? PARAM_SPK_SPECTRUM_EXTENSION_BARK : PARAM_HP_SPECTRUM_EXTENSION_BARK,
            p.spectrumExtensionBark);
        cmd(isSpk ? PARAM_SPK_SPECTRUM_EXTENSION_BARK_RECONSTRUCT
                  : PARAM_HP_SPECTRUM_EXTENSION_BARK_RECONSTRUCT,
            p.spectrumExtensionExciter);
    }

    // Batch all ParametricEQ mutations across this snapshot so Linear-Phase
    // FIR mode rebuilds its 2x2 FFT kernel matrix at most ONCE per ApplyParams!
    mEngine->parametricEQ.BeginBatchUpdate();

    if (VIPER_CHANGED(peqEnabled, peqTypes)) {
        mEngine->parametricEQ.SetEnable(p.peqEnabled != 0);
        mEngine->parametricEQ.SetBandCount(p.peqBandCount);
        for (uint32_t i = 0; i < p.peqBandCount && i < 10; i++) {
            mEngine->parametricEQ.SetBandTypeCode(i, p.peqTypes[i], p.peqFreqs[i], p.peqQs[i], p.peqGains[i]);
        }
    }

    if (VIPER_CHANGED(convolutionEnabled, convolutionCrossChannel)) {
        cmd(isSpk ? PARAM_SPK_CONVOLVER_ENABLE : PARAM_HP_CONVOLVER_ENABLE,
            p.convolutionEnabled);
        cmd(isSpk ? PARAM_SPK_CONVOLVER_CROSS_CHANNEL : PARAM_HP_CONVOLVER_CROSS_CHANNEL,
            p.convolutionCrossChannel);
    }

    if (VIPER_CHANGED(convolverGainDb100, convolverGainDb100)) {
        mEngine->SetConvolverGainDb(static_cast<float>(p.convolverGainDb100) / 100.0f);
    }

    if (VIPER_CHANGED(spectrumFftSize, spectrumFftSize) && p.spectrumFftSize >= 1024) {
        mEngine->SetVisualizerFftSize(p.spectrumFftSize);
    }

    if (VIPER_CHANGED(monitorMode, monitorMode)) {
        mEngine->SetMonitorMode(p.monitorMode);
    }

    if (VIPER_CHANGED(truePeakLimiterMode, outputDitherMode)) {
        mEngine->SetTruePeakLimiterMode(p.truePeakLimiterMode != 0);
        mEngine->SetOutputDitherMode(p.outputDitherMode);
    }

    if (VIPER_CHANGED(peqChannelModes, peqChannelModes)) {
        for (uint32_t i = 0; i < 10; ++i) {
            mEngine->parametricEQ.SetBandChannelMode(i, p.peqChannelModes[i]);
        }
    }

    if (VIPER_CHANGED(loudnessMatchBypass, dryBypassActive)) {
        mEngine->SetLoudnessMatchBypass(p.loudnessMatchBypass != 0, p.dryBypassActive != 0);
    }

    if (VIPER_CHANGED(fletcherMunsonEnabled, fletcherMunsonStrength)) {
        mEngine->SetFletcherMunson(
            p.fletcherMunsonEnabled != 0,
            p.fletcherMunsonVolumePct,
            p.fletcherMunsonStrength
        );
    }

    if (VIPER_CHANGED(peqPhaseMode, peqPhaseMode)) {
        mEngine->parametricEQ.SetPhaseMode(p.peqPhaseMode);
    }

    if (VIPER_CHANGED(bassMonoEnabled, bassMonoCutoffHz)) {
        mEngine->SetBassMono(p.bassMonoEnabled != 0, p.bassMonoCutoffHz);
    }

    if (VIPER_CHANGED(dspChainOrder, dspChainOrder)) {
        mEngine->SetDspChainOrder(p.dspChainOrder);
    }

    if (VIPER_CHANGED(eqSoloBandIndex, eqSoloBandIndex)) {
        mEngine->SetEqSoloBandIndex(p.eqSoloBandIndex);
    }

    if (VIPER_CHANGED(signalGenMode, signalGenReplaceAudio)) {
        mEngine->SetSignalGenerator(
            p.signalGenMode,
            p.signalGenFreqHz,
            p.signalGenLevelDb,
            p.signalGenReplaceAudio != 0
        );
    }

    if (VIPER_CHANGED(peqProFlags, peqBandSlopes)) {
        const bool proActive = (p.peqProFlags & 1u) != 0;
        const bool autoGain = proActive && ((p.peqProFlags & 2u) != 0);
        const bool invertCurve = proActive && ((p.peqProFlags & 4u) != 0);
        const int32_t scalePct = proActive ? p.peqGainScalePct : 100;
        const uint32_t enMask = proActive ? p.peqBandEnabledMask : 0x3FFu;
        mEngine->parametricEQ.SetProMasteringOptions(scalePct, autoGain, invertCurve);
        for (uint32_t i = 0; i < 10; ++i) {
            mEngine->parametricEQ.SetBandEnabled(i, (enMask & (1u << i)) != 0);
            mEngine->parametricEQ.SetBandSlope(i, proActive ? p.peqBandSlopes[i] : 0u);
        }
    }

    mEngine->parametricEQ.EndBatchUpdate();

    if (VIPER_CHANGED(arbEqEnabled, liveprogEnabled)) {
        cmd(PARAM_HP_ARB_EQ_ENABLE, p.arbEqEnabled);
        cmd(PARAM_HP_LIVEPROG_ENABLE, p.liveprogEnabled);
    }

    if (VIPER_CHANGED(fieldSurroundEnabled, fieldSurroundDepth)) {
        cmd(isSpk ? PARAM_SPK_FIELD_SURROUND_ENABLE : PARAM_HP_FIELD_SURROUND_ENABLE,
            p.fieldSurroundEnabled);
        cmd(isSpk ? PARAM_SPK_FIELD_SURROUND_WIDENING : PARAM_HP_FIELD_SURROUND_WIDENING,
            p.fieldSurroundWidening);
        cmd(isSpk ? PARAM_SPK_FIELD_SURROUND_MID_IMAGE
                  : PARAM_HP_FIELD_SURROUND_MID_IMAGE,
            p.fieldSurroundMidImage);
        cmd(isSpk ? PARAM_SPK_FIELD_SURROUND_DEPTH : PARAM_HP_FIELD_SURROUND_DEPTH,
            p.fieldSurroundDepth);
    }

    if (VIPER_CHANGED(diffSurroundEnabled, diffSurroundLpCutoff)) {
        cmd(isSpk ? PARAM_SPK_DIFF_SURROUND_ENABLE : PARAM_HP_DIFF_SURROUND_ENABLE,
            p.diffSurroundEnabled);
        cmd(isSpk ? PARAM_SPK_DIFF_SURROUND_DELAY : PARAM_HP_DIFF_SURROUND_DELAY,
            p.diffSurroundDelay);
        cmd(isSpk ? PARAM_SPK_DIFF_SURROUND_REVERSE : PARAM_HP_DIFF_SURROUND_REVERSE,
            p.diffSurroundReverse);
        cmd(isSpk ? PARAM_SPK_DIFF_SURROUND_WET_DRY_MIX
                  : PARAM_HP_DIFF_SURROUND_WET_DRY_MIX,
            p.diffSurroundWetDryMix);
        cmd(isSpk ? PARAM_SPK_DIFF_SURROUND_LP_CUTOFF : PARAM_HP_DIFF_SURROUND_LP_CUTOFF,
            p.diffSurroundLpCutoff);
    }

    if (VIPER_CHANGED(vheEnabled, vheQuality)) {
        cmd(isSpk ? PARAM_SPK_HEADPHONE_SURROUND_ENABLE
                  : PARAM_HP_HEADPHONE_SURROUND_ENABLE,
            p.vheEnabled);
        cmd(isSpk ? PARAM_SPK_HEADPHONE_SURROUND_STRENGTH
                  : PARAM_HP_HEADPHONE_SURROUND_STRENGTH,
            p.vheQuality);
    }

    if (VIPER_CHANGED(reverberationEnabled, reverberationDrySignal)) {
        cmd(isSpk ? PARAM_SPK_REVERB_ENABLE : PARAM_HP_REVERB_ENABLE,
            p.reverberationEnabled);
        cmd(isSpk ? PARAM_SPK_REVERB_ROOM_SIZE : PARAM_HP_REVERB_ROOM_SIZE,
            p.reverberationRoomSize);
        cmd(isSpk ? PARAM_SPK_REVERB_ROOM_WIDTH : PARAM_HP_REVERB_ROOM_WIDTH,
            p.reverberationRoomWidth);
        cmd(isSpk ? PARAM_SPK_REVERB_ROOM_DAMPENING : PARAM_HP_REVERB_ROOM_DAMPENING,
            p.reverberationRoomDampening);
        cmd(isSpk ? PARAM_SPK_REVERB_ROOM_WET_SIGNAL : PARAM_HP_REVERB_ROOM_WET_SIGNAL,
            p.reverberationWetSignal);
        cmd(isSpk ? PARAM_SPK_REVERB_ROOM_DRY_SIGNAL : PARAM_HP_REVERB_ROOM_DRY_SIGNAL,
            p.reverberationDrySignal);
    }

    if (VIPER_CHANGED(dynamicSystemEnabled, dynamicSystemStrength)) {
        cmd(isSpk ? PARAM_SPK_DYNAMIC_SYSTEM_ENABLE : PARAM_HP_DYNAMIC_SYSTEM_ENABLE,
            p.dynamicSystemEnabled);
        cmd(isSpk ? PARAM_SPK_DYNAMIC_SYSTEM_X_COEFFICIENTS
                  : PARAM_HP_DYNAMIC_SYSTEM_X_COEFFICIENTS,
            p.dynamicSystemXLow,
            p.dynamicSystemXHigh);
        cmd(isSpk ? PARAM_SPK_DYNAMIC_SYSTEM_Y_COEFFICIENTS
                  : PARAM_HP_DYNAMIC_SYSTEM_Y_COEFFICIENTS,
            p.dynamicSystemYLow,
            p.dynamicSystemYHigh);
        cmd(isSpk ? PARAM_SPK_DYNAMIC_SYSTEM_SIDE_GAIN
                  : PARAM_HP_DYNAMIC_SYSTEM_SIDE_GAIN,
            p.dynamicSystemSideGainLow,
            p.dynamicSystemSideGainHigh);
        cmd(isSpk ? PARAM_SPK_DYNAMIC_SYSTEM_STRENGTH : PARAM_HP_DYNAMIC_SYSTEM_STRENGTH,
            p.dynamicSystemStrength);
    }

    if (VIPER_CHANGED(tubeSimulatorEnabled, tubeSimulatorEnabled)) {
        cmd(isSpk ? PARAM_SPK_TUBE_SIMULATOR_ENABLE : PARAM_HP_TUBE_SIMULATOR_ENABLE,
            p.tubeSimulatorEnabled);
    }

    if (VIPER_CHANGED(tubeSimulatorModel, tubeSimulatorMix)) {
        cmd(isSpk ? PARAM_SPK_TUBE_SIMULATOR_TYPE : PARAM_HP_TUBE_SIMULATOR_TYPE,
            p.tubeSimulatorModel);
        cmd(isSpk ? PARAM_SPK_TUBE_SIMULATOR_DRIVE : PARAM_HP_TUBE_SIMULATOR_DRIVE,
            p.tubeSimulatorDrive);
        cmd(isSpk ? PARAM_SPK_TUBE_SIMULATOR_MIX : PARAM_HP_TUBE_SIMULATOR_MIX,
            p.tubeSimulatorMix);
    }

    if (VIPER_CHANGED(viperBassEnabled, viperBassAntiPop)) {
        cmd(isSpk ? PARAM_SPK_BASS_ENABLE : PARAM_HP_BASS_ENABLE, p.viperBassEnabled);
        cmd(isSpk ? PARAM_SPK_BASS_MODE : PARAM_HP_BASS_MODE, p.viperBassMode);
        cmd(isSpk ? PARAM_SPK_BASS_FREQUENCY : PARAM_HP_BASS_FREQUENCY,
            p.viperBassFrequency);
        cmd(isSpk ? PARAM_SPK_BASS_GAIN : PARAM_HP_BASS_GAIN, p.viperBassGain);
        cmd(isSpk ? PARAM_SPK_BASS_ANTI_POP : PARAM_HP_BASS_ANTI_POP, p.viperBassAntiPop);
    }

    if (VIPER_CHANGED(viperBassMonoEnabled, viperBassMonoAntiPop)) {
        cmd(isSpk ? PARAM_SPK_BASS_MONO_ENABLE : PARAM_HP_BASS_MONO_ENABLE,
            p.viperBassMonoEnabled);
        cmd(isSpk ? PARAM_SPK_BASS_MONO_MODE : PARAM_HP_BASS_MONO_MODE,
            p.viperBassMonoMode);
        cmd(isSpk ? PARAM_SPK_BASS_MONO_FREQUENCY : PARAM_HP_BASS_MONO_FREQUENCY,
            p.viperBassMonoFrequency);
        cmd(isSpk ? PARAM_SPK_BASS_MONO_GAIN : PARAM_HP_BASS_MONO_GAIN,
            p.viperBassMonoGain);
        cmd(isSpk ? PARAM_SPK_BASS_MONO_ANTI_POP : PARAM_HP_BASS_MONO_ANTI_POP,
            p.viperBassMonoAntiPop);
    }

    if (VIPER_CHANGED(viperClarityEnabled, viperClarityGain)) {
        cmd(isSpk ? PARAM_SPK_CLARITY_ENABLE : PARAM_HP_CLARITY_ENABLE,
            p.viperClarityEnabled);
        cmd(isSpk ? PARAM_SPK_CLARITY_MODE : PARAM_HP_CLARITY_MODE, p.viperClarityMode);
        cmd(isSpk ? PARAM_SPK_CLARITY_GAIN : PARAM_HP_CLARITY_GAIN, p.viperClarityGain);
    }

    if (VIPER_CHANGED(cureEnabled, cureCrossfeedStrength)) {
        cmd(isSpk ? PARAM_SPK_CURE_ENABLE : PARAM_HP_CURE_ENABLE, p.cureEnabled);
        cmd(isSpk ? PARAM_SPK_CURE_STRENGTH : PARAM_HP_CURE_STRENGTH,
            p.cureCrossfeedStrength);
    }

    if (VIPER_CHANGED(bs2bEnabled, bs2bFeed)) {
        cmd(isSpk ? PARAM_SPK_BS2B_ENABLE : PARAM_HP_BS2B_ENABLE, p.bs2bEnabled);
        cmd(isSpk ? PARAM_SPK_BS2B_FCUT : PARAM_HP_BS2B_FCUT, p.bs2bFcut);
        cmd(isSpk ? PARAM_SPK_BS2B_FEED : PARAM_HP_BS2B_FEED, p.bs2bFeed);
    }

    if (VIPER_CHANGED(analogXEnabled, analogXMode)) {
        cmd(isSpk ? PARAM_SPK_ANALOGX_ENABLE : PARAM_HP_ANALOGX_ENABLE, p.analogXEnabled);
        cmd(isSpk ? PARAM_SPK_ANALOGX_MODE : PARAM_HP_ANALOGX_MODE, p.analogXMode);
    }

    if (VIPER_CHANGED(speakerCorrectionEnabled, speakerCorrectionEnabled)) {
        cmd(PARAM_SPK_SPEAKER_CORRECTION_ENABLE, p.speakerCorrectionEnabled);
    }

    if (VIPER_CHANGED(mbcEnabled, mbcCrossovers)) {
        cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_ENABLE : PARAM_HP_MULTIBAND_COMP_ENABLE,
            p.mbcEnabled);
        // BAND_COUNT must go first: SetBandParameter drops bands >= bandCount
        // and SetBandCount resets crossoverFreqs to defaults, so sending it
        // last would discard bands 3-4 and custom crossovers on the first
        // apply after start.
        cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_COUNT
                  : PARAM_HP_MULTIBAND_COMP_BAND_COUNT,
            p.mbcBandCount);
        for (int i = 0; i < 5; i++) {
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_ENABLE
                      : PARAM_HP_MULTIBAND_COMP_BAND_ENABLE,
                i,
                p.mbcBandEnables[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_THRESHOLD
                      : PARAM_HP_MULTIBAND_COMP_BAND_THRESHOLD,
                i,
                p.mbcThresholds[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_RATIO
                      : PARAM_HP_MULTIBAND_COMP_BAND_RATIO,
                i,
                p.mbcRatios[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_KNEE
                      : PARAM_HP_MULTIBAND_COMP_BAND_KNEE,
                i,
                p.mbcKnees[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_AUTO_GAIN
                      : PARAM_HP_MULTIBAND_COMP_BAND_AUTO_GAIN,
                i,
                p.mbcAutoGains[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_GAIN
                      : PARAM_HP_MULTIBAND_COMP_BAND_GAIN,
                i,
                p.mbcGains[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_AUTO_ATTACK
                      : PARAM_HP_MULTIBAND_COMP_BAND_AUTO_ATTACK,
                i,
                p.mbcAutoAttacks[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_ATTACK
                      : PARAM_HP_MULTIBAND_COMP_BAND_ATTACK,
                i,
                p.mbcAttacks[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_AUTO_RELEASE
                      : PARAM_HP_MULTIBAND_COMP_BAND_AUTO_RELEASE,
                i,
                p.mbcAutoReleases[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_RELEASE
                      : PARAM_HP_MULTIBAND_COMP_BAND_RELEASE,
                i,
                p.mbcReleases[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_AUTO_KNEE
                      : PARAM_HP_MULTIBAND_COMP_BAND_AUTO_KNEE,
                i,
                p.mbcAutoKnees[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_KNEE_MULTI
                      : PARAM_HP_MULTIBAND_COMP_BAND_KNEE_MULTI,
                i,
                p.mbcKneeMultis[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_MAX_ATTACK
                      : PARAM_HP_MULTIBAND_COMP_BAND_MAX_ATTACK,
                i,
                p.mbcMaxAttacks[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_MAX_RELEASE
                      : PARAM_HP_MULTIBAND_COMP_BAND_MAX_RELEASE,
                i,
                p.mbcMaxReleases[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_CREST
                      : PARAM_HP_MULTIBAND_COMP_BAND_CREST,
                i,
                p.mbcCrests[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_ADAPT
                      : PARAM_HP_MULTIBAND_COMP_BAND_ADAPT,
                i,
                p.mbcAdapts[i]);
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_BAND_NO_CLIP
                      : PARAM_HP_MULTIBAND_COMP_BAND_NO_CLIP,
                i,
                p.mbcNoClips[i]);
        }
        for (int i = 0; i < 4; i++) {
            cmd(isSpk ? PARAM_SPK_MULTIBAND_COMP_CROSSOVER_FREQ
                      : PARAM_HP_MULTIBAND_COMP_CROSSOVER_FREQ,
                i,
                p.mbcCrossovers[i]);
        }
    }

    if (VIPER_CHANGED(dynEqEnabled, dynEqFilterTypes)) {
        cmd(isSpk ? PARAM_SPK_DYNAMIC_EQ_ENABLE : PARAM_HP_DYNAMIC_EQ_ENABLE,
            p.dynEqEnabled);
        // BAND_COUNT MUST be dispatched BEFORE per-band params so SetBandCount
        // never wipes newly applied band settings.
        cmd(isSpk ? PARAM_SPK_DYNAMIC_EQ_BAND_COUNT : PARAM_HP_DYNAMIC_EQ_BAND_COUNT,
            p.dynEqBandCount);
        for (uint32_t i = 0; i < p.dynEqBandCount && i < 8; i++) {
            cmd(isSpk ? PARAM_SPK_DYNAMIC_EQ_BAND_FREQ : PARAM_HP_DYNAMIC_EQ_BAND_FREQ,
                i,
                p.dynEqFreqs[i]);
            cmd(isSpk ? PARAM_SPK_DYNAMIC_EQ_BAND_Q : PARAM_HP_DYNAMIC_EQ_BAND_Q,
                i,
                p.dynEqQs[i]);
            cmd(isSpk ? PARAM_SPK_DYNAMIC_EQ_BAND_GAIN : PARAM_HP_DYNAMIC_EQ_BAND_GAIN,
                i,
                p.dynEqGains[i]);
            cmd(isSpk ? PARAM_SPK_DYNAMIC_EQ_BAND_THRESHOLD
                      : PARAM_HP_DYNAMIC_EQ_BAND_THRESHOLD,
                i,
                p.dynEqThresholds[i]);
            cmd(isSpk ? PARAM_SPK_DYNAMIC_EQ_BAND_ATTACK
                      : PARAM_HP_DYNAMIC_EQ_BAND_ATTACK,
                i,
                p.dynEqAttacks[i]);
            cmd(isSpk ? PARAM_SPK_DYNAMIC_EQ_BAND_RELEASE
                      : PARAM_HP_DYNAMIC_EQ_BAND_RELEASE,
                i,
                p.dynEqReleases[i]);
            cmd(isSpk ? PARAM_SPK_DYNAMIC_EQ_BAND_FILTER_TYPE
                      : PARAM_HP_DYNAMIC_EQ_BAND_FILTER_TYPE,
                i,
                p.dynEqFilterTypes[i]);
        }
    }

    if (VIPER_CHANGED(stereoImagerEnabled, stereoImagerHighCrossover)) {
        cmd(isSpk ? PARAM_SPK_STEREO_IMAGER_ENABLE : PARAM_HP_STEREO_IMAGER_ENABLE,
            p.stereoImagerEnabled);
        cmd(isSpk ? PARAM_SPK_STEREO_IMAGER_LOW_WIDTH : PARAM_HP_STEREO_IMAGER_LOW_WIDTH,
            p.stereoImagerLowWidth);
        cmd(isSpk ? PARAM_SPK_STEREO_IMAGER_MID_WIDTH : PARAM_HP_STEREO_IMAGER_MID_WIDTH,
            p.stereoImagerMidWidth);
        cmd(isSpk ? PARAM_SPK_STEREO_IMAGER_HIGH_WIDTH
                  : PARAM_HP_STEREO_IMAGER_HIGH_WIDTH,
            p.stereoImagerHighWidth);
        cmd(isSpk ? PARAM_SPK_STEREO_IMAGER_LOW_CROSSOVER
                  : PARAM_HP_STEREO_IMAGER_LOW_CROSSOVER,
            p.stereoImagerLowCrossover);
        cmd(isSpk ? PARAM_SPK_STEREO_IMAGER_HIGH_CROSSOVER
                  : PARAM_HP_STEREO_IMAGER_HIGH_CROSSOVER,
            p.stereoImagerHighCrossover);
    }

    if (VIPER_CHANGED(lufsEnabled, lufsSpeed)) {
        cmd(isSpk ? PARAM_SPK_LUFS_ENABLE : PARAM_HP_LUFS_ENABLE, p.lufsEnabled);
        cmd(isSpk ? PARAM_SPK_LUFS_TARGET : PARAM_HP_LUFS_TARGET, p.lufsTarget);
        cmd(isSpk ? PARAM_SPK_LUFS_MAX_GAIN : PARAM_HP_LUFS_MAX_GAIN, p.lufsMaxGain);
        cmd(isSpk ? PARAM_SPK_LUFS_SPEED : PARAM_HP_LUFS_SPEED, p.lufsSpeed);
    }

    if (VIPER_CHANGED(psychoBassEnabled, psychoBassOriginalLevel)) {
        cmd(isSpk ? PARAM_SPK_PSYCHO_BASS_ENABLE : PARAM_HP_PSYCHO_BASS_ENABLE,
            p.psychoBassEnabled);
        cmd(isSpk ? PARAM_SPK_PSYCHO_BASS_CUTOFF : PARAM_HP_PSYCHO_BASS_CUTOFF,
            p.psychoBassCutoff);
        cmd(isSpk ? PARAM_SPK_PSYCHO_BASS_INTENSITY : PARAM_HP_PSYCHO_BASS_INTENSITY,
            p.psychoBassIntensity);
        cmd(isSpk ? PARAM_SPK_PSYCHO_BASS_HARMONIC_ORDER
                  : PARAM_HP_PSYCHO_BASS_HARMONIC_ORDER,
            p.psychoBassHarmonicOrder);
        cmd(isSpk ? PARAM_SPK_PSYCHO_BASS_ORIGINAL_LEVEL
                  : PARAM_HP_PSYCHO_BASS_ORIGINAL_LEVEL,
            p.psychoBassOriginalLevel);
    }

#undef VIPER_CHANGED

    // Commit the diff baseline only after every changed group was dispatched.
    mLastApplied = p;
    mHaveLastApplied = true;
}
