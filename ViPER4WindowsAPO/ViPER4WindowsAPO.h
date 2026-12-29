#pragma once

#include <BaseAudioProcessingObject.h>
#include <atlbase.h>
#include <atlcom.h>
#include <atomic>
#include <audioenginebaseapo.h>
#if __has_include(<audioengineextensionapo.h>)
#include <audioengineextensionapo.h>
#define VIPER_HAS_APO_INIT_SYSTEM_EFFECTS3 1
#endif
#include <memory>
#include <mmdeviceapi.h>
#include <mutex>
#include <vector>

#include "SharedParams.h"

// {B5A2C3D4-E6F7-4A8B-9C0D-1E2F3A4B5C6D}
DEFINE_GUID(
    CLSID_ViPER4WindowsMFX,
    0xb5a2c3d4,
    0xe6f7,
    0x4a8b,
    0x9c,
    0x0d,
    0x1e,
    0x2f,
    0x3a,
    0x4b,
    0x5c,
    0x6d
);

class ViPER;
struct LiveprogCompileReport;

class __declspec(uuid("B5A2C3D4-E6F7-4A8B-9C0D-1E2F3A4B5C6D")) CViPER4WindowsMFX
    : public CComObjectRootEx<CComMultiThreadModel>,
      public CComCoClass<CViPER4WindowsMFX, &CLSID_ViPER4WindowsMFX>,
      public CBaseAudioProcessingObject,
      public IAudioSystemEffects2 {
public:
    CViPER4WindowsMFX();
    ~CViPER4WindowsMFX();

    DECLARE_POLY_AGGREGATABLE(CViPER4WindowsMFX)

    static HRESULT WINAPI ChildQueryInterface(void *pv, REFIID riid, LPVOID *ppv, DWORD_PTR dw) {
#ifdef __IAudioSystemEffects3_INTERFACE_DEFINED__
        if (IsEqualIID(riid, __uuidof(IAudioSystemEffects3))) {
            return E_NOINTERFACE;
        }
#endif
        CViPER4WindowsMFX *pThis = static_cast<CViPER4WindowsMFX *>(pv);
        if (pThis->mChildAPO) {
            return pThis->mChildAPO->QueryInterface(riid, ppv);
        }
        return E_NOINTERFACE;
    }

    BEGIN_COM_MAP(CViPER4WindowsMFX)
    COM_INTERFACE_ENTRY(IAudioSystemEffects2)
    COM_INTERFACE_ENTRY(IAudioSystemEffects)
    COM_INTERFACE_ENTRY(IAudioProcessingObjectRT)
    COM_INTERFACE_ENTRY(IAudioProcessingObject)
    COM_INTERFACE_ENTRY(IAudioProcessingObjectConfiguration)
    COM_INTERFACE_ENTRY_FUNC_BLIND(0, ChildQueryInterface)
    END_COM_MAP()

    DECLARE_PROTECT_FINAL_CONSTRUCT()
    DECLARE_NO_REGISTRY()

    HRESULT FinalConstruct();

    // IAudioSystemEffects2
    STDMETHOD(GetEffectsList)(
        _Outptr_result_buffer_maybenull_(*pcEffects) LPGUID *ppEffectsIds,
        _Out_ UINT *pcEffects,
        _In_ HANDLE Event
    );

    // IAudioProcessingObject
    STDMETHOD(Reset)();
    STDMETHOD(GetLatency)(HNSTIME *pTime);
    STDMETHOD(Initialize)(UINT32 cbDataSize, BYTE *pbyData);
    STDMETHOD(IsInputFormatSupported)(
        IAudioMediaType *pOppositeFormat,
        IAudioMediaType *pRequestedInputFormat,
        IAudioMediaType **ppSupportedInputFormat
    );

    // IAudioProcessingObjectConfiguration
    STDMETHOD(LockForProcess)(
        UINT32 u32NumInputConnections,
        APO_CONNECTION_DESCRIPTOR **ppInputConnections,
        UINT32 u32NumOutputConnections,
        APO_CONNECTION_DESCRIPTOR **ppOutputConnections
    );
    STDMETHOD(UnlockForProcess)();

    // IAudioProcessingObjectRT
    STDMETHOD_(void, APOProcess)(
        UINT32 u32NumInputConnections,
        APO_CONNECTION_PROPERTY **ppInputConnections,
        UINT32 u32NumOutputConnections,
        APO_CONNECTION_PROPERTY **ppOutputConnections
    );

    static const CRegAPOProperties<1> RegProperties;

private:
    void EnsureEngineInitialized();
    void TryOpenSharedMemory();
    void CloseSharedMemory();
    void ApplyParamsToEngine(const ViPERSharedParams &params);
    void CheckBulkSlots();
    void ProcessBulkSlot(uint32_t slotIndex, uint32_t slotOffset, uint32_t slotCapacity);
    void PublishLiveprogConsole(const LiveprogCompileReport &report);
    void CheckAndApplyParams();

    static unsigned long __stdcall ParamWatchThread(void *parameter);
    void StartParamWatch();
    void StopParamWatch();
    void ResetChild();

    std::unique_ptr<ViPER> mEngine;
    std::mutex mEngineLock;
    std::vector<double> mProcessBuffer;

    HANDLE mMapFile = nullptr;
    ViPERSharedParams *mSharedParams = nullptr;
    std::atomic<uint32_t> mLastSequence{0};
    std::atomic<bool> mMasterEnabled{true};
    ULONGLONG mLastShmAttempt = 0;
    bool mLoggedShmWaiting = false;

    ViPERSharedParams mLastApplied{};
    bool mHaveLastApplied = false;

    // Persistent 4-slot 8 MB BulkData v2 mapping (read-only by APO)
    HANDLE mBulkMapFile = nullptr;
    const uint8_t *mBulkData = nullptr;
    HANDLE mBulkEvent = nullptr;
    std::atomic<uint32_t> mLastBulkSlotSeq[VIPER_BULK_SLOT_COUNT]{};

    // Liveprog EEL2 Console & Diagnostics SHM (written by APO, read by GUI IDE)
    HANDLE mConsoleMapFile = nullptr;
    ViPERLiveprogConsole *mLiveprogConsole = nullptr;

    HANDLE mParamEvent = nullptr;
    HANDLE mShutdownEvent = nullptr;
    HANDLE mWatchThread = nullptr;

    UINT32 mChannelCount = 2;
    UINT32 mSampleRate = 48000;
    std::atomic<uint32_t> mActiveSampleRate{48000};
    bool mLockedOnce = false;
    UINT32 mMaxFrames = 0;
    uint32_t mProcessCount = 0;

    IAudioProcessingObject *mChildAPO = nullptr;
    IAudioProcessingObjectRT *mChildRT = nullptr;
    IAudioProcessingObjectConfiguration *mChildCfg = nullptr;

    wchar_t mEndpointId[64] = {};
};
