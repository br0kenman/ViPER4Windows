#pragma once

#ifndef NOMINMAX
#define NOMINMAX
#endif

#include "../include/ViPERParams.h"
#include "effects/AnalogX.h"
#include "effects/BS2B.h"
#include "effects/BassMono.h"
#include "effects/ColorfulMusic.h"
#include "effects/Convolver.h"
#include "effects/Cure.h"
#include "effects/DiffSurround.h"
#include "effects/DynamicEQ.h"
#include "effects/DynamicSystem.h"
#include "effects/FETCompressor.h"
#include "effects/FletcherMunson.h"
#include "effects/LUFSTargeting.h"
#include "effects/LiveprogWrapper.h"
#include "effects/MultibandCompressor.h"
#include "effects/ParametricEQ.h"
#include "effects/PlaybackGain.h"
#include "effects/PsychoacousticBass.h"
#include "effects/Reverberation.h"
#include "effects/SignalGenerator.h"
#include "effects/SoftwareLimiter.h"
#include "effects/SpeakerCorrection.h"
#include "effects/SpectrumExtend.h"
#include "effects/StereoImager.h"
#include "effects/TubeSimulator.h"
#include "effects/VHE.h"
#include "effects/ViPERBass.h"
#include "effects/ViPERBassMono.h"
#include "effects/ViPERClarity.h"
#include "effects/ViPERDDC.h"
#include "effects/Visualizer.h"
#include "utils/AdaptiveBuffer.h"
#include "utils/Biquad.h"
#include "utils/MultiBiquad.h"
#include "utils/WaveBuffer.h"
#include "../../ViPER4WindowsAPO/SharedStats.h"
#include <array>
#include <atomic>
#include <string>
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>

class ViPER {
public:
    friend class CViPER4WindowsMFX;
    ViPER();
    ~ViPER();

    void PrepareForMaxFrames(uint32_t maxFrames);
    void process(std::vector<double> &buffer, uint32_t size, bool deferStatsPublish = false);
    void DispatchCommand(
        int param,
        int val1,
        int val2,
        int val3,
        int val4,
        uint32_t arrSize,
        signed char *arr
    );
    void requestEffectsReset();
    void resetAllEffects();

    // Lock-minimized BulkData v2 direct loaders (safe to call OFF mEngineLock
    // for Convolver, ArbEq, and Liveprog because each manages its own off-RT
    // preparation and microsecond swap).
    bool LoadConvolverKernelDirect(
        const float *samples, uint32_t frameCount, uint32_t channels, uint32_t crc
    );
    bool LoadConvolverKernelDirectDouble(
        const double *samples, uint32_t frameCount, uint32_t channels, uint32_t crc
    );
    void UnloadConvolverKernel();
    void SetConvolverGainDb(float gainDb);
    bool LoadArbEqConfig(const std::string &eqStr, bool linearPhase);
    bool LoadLiveprogScript(const std::string &script, LiveprogCompileReport *outReport);
    void LoadDdcCoeffs(uint32_t floatCountPerSR, const float *c441, const float *c48);
    void SetVisualizerFftSize(uint32_t fftSize);
    void SetMonitorMode(uint32_t mode);
    uint32_t GetMonitorMode() const { return monitorMode.load(std::memory_order_relaxed); }

    // Studio Pro Mastering Suite (Build 261223 — Features #1..#11)
    void SetTruePeakLimiterMode(bool enabled);
    void SetOutputDitherMode(uint32_t mode);
    void SetLoudnessMatchBypass(bool enabled, bool dryActive);
    void SetFletcherMunson(bool enabled, uint32_t volumePct, uint32_t strengthPct);
    void SetBassMono(bool enabled, uint32_t cutoffHz);
    void SetDspChainOrder(const uint8_t order[8]);
    void SetEqSoloBandIndex(int32_t bandIndex);
    void SetSignalGenerator(uint32_t mode, float freqHz, float levelDb, bool replaceAudio);
    float GetLoudnessMatchGainDb() const { return loudnessMatchGainDb; }
    float GetTruePeakGrDb() const { return softwareLimiters[0].GetGainReductionDb(); }

    void RecordRtLockSkip() {
        rtLockSkipCount.fetch_add(1, std::memory_order_relaxed);
    }

    // Real-time lock-free wired stream & pipeline telemetry (called from APOProcess
    // on every packet, including Master-OFF passthrough and BUFFER_SILENT).
    void UpdateStreamTelemetry(
        const float *samples,
        uint32_t frames,
        uint32_t channels,
        uint32_t sampleRate,
        uint32_t maxFrames,
        bool isSilent,
        bool inPlace,
        bool masterEnabled,
        uint32_t apoRegFlags,
        bool commitProcessStats = false
    );

    void SetSamplingRate(uint32_t rate);
    uint32_t GetSamplingRate() const { return samplingRate.load(std::memory_order_acquire); }
    uint64_t GetProcessedFrames() const { return processFrameCount; }
    uint32_t GetConvolverKernelID() { return convolver.GetKernelID(); }
    bool IsCurrentStatsOwner() const;

private:
    bool TryClaimStatsOwnership(float blockPeak, uint64_t nowMs);
    void ConfigureMeterFilters();
    void ResetMeterState();
    void WriteProcessStatsFieldsLocked(uint32_t blockSize, uint32_t dspCpuUs, uint32_t vizCpuUs, bool guiActive);

    uint64_t processFrameCount;
    std::atomic<uint32_t> samplingRate;
    Visualizer visualizerL;
    Visualizer visualizerR;
    Visualizer preVisualizer; // Mono-summed dry input FFT for #7 Pre/Post EQ & #11 Delta curve

    // Stats mapping (SharedStats v2)
    HANDLE statsMapHandle;
    ViPERSharedStats *sharedStats;
    LARGE_INTEGER perfFreq;
    uint32_t lastGuiHeartbeat;
    uint32_t guiStaleSamples;
    uint32_t statsInstanceId;
    uint32_t statsTakeoverStreak = 0;
    std::atomic<uint32_t> rtLockSkipCount{0};

    // Continuous audio-rate metering state
    float peakEnvInL = 0.0f;
    float peakEnvInR = 0.0f;
    float peakEnvOutL = 0.0f;
    float peakEnvOutR = 0.0f;
    double rmsSqL = 0.0;
    double rmsSqR = 0.0;
    double vuSqL = 0.0;
    double vuSqR = 0.0;
    double lufsMomPower = 1e-12;
    double lufsShortPower = 1e-12;
    double preLufsMomPower = 1e-12;
    float loudnessMatchGainDb = 0.0f;
    Biquad meterK1L, meterK1R;
    Biquad meterK2L, meterK2R;
    Biquad preMeterK1L, preMeterK1R;
    Biquad preMeterK2L, preMeterK2R;

    // 3-band Linkwitz-Riley 4th-order crossover (250 Hz / 2500 Hz) for
    // Multi-Band Stereometer & Multi-Band Correlation Meter
    MultiBiquad xoverLoLp1L, xoverLoLp2L, xoverLoLp1R, xoverLoLp2R;
    MultiBiquad xoverLoHp1L, xoverLoHp2L, xoverLoHp1R, xoverLoHp2R;
    MultiBiquad xoverHiLp1L, xoverHiLp2L, xoverHiLp1R, xoverHiLp2R;
    MultiBiquad xoverHiHp1L, xoverHiHp2L, xoverHiHp1R, xoverHiHp2R;

    // Smoothed correlation & energy accumulators (0=overall, 1=low, 2=mid, 3=high)
    double corrDot[4] = {};
    double corrSqL[4] = {};
    double corrSqR[4] = {};
    double bandEnergy[3] = {};

    // Deferred process() snapshot fields so APOProcess -> UpdateStreamTelemetry
    // performs a single atomic seqlock commit per audio block while holding mEngineLock.
    bool pendingProcessStatsReady = false;
    bool pendingStatsOwner = false;
    uint32_t pendingBlockFrames = 0;
    uint32_t pendingDspCpuUs = 0;
    uint32_t pendingVizCpuUs = 0;
    bool pendingGuiActive = false;

    // Continuous untriggered stereo ring buffers
    std::array<float, 256> stereoRingL{};
    std::array<float, 256> stereoRingR{};
    uint32_t stereoRingPos = 0;
    std::array<float, 128> stereoLowRingL{};
    std::array<float, 128> stereoLowRingR{};
    std::array<float, 128> stereoMidRingL{};
    std::array<float, 128> stereoMidRingR{};
    std::array<float, 128> stereoHighRingL{};
    std::array<float, 128> stereoHighRingR{};
    uint32_t stereoBandRingPos = 0;
    uint32_t stereoDecimCounter = 0;
    std::array<float, 128> cachedMidBands{};
    std::array<float, 128> cachedSideBands{};

    // Real-time QPC stream rate & LPC delta entropy telemetry state
    LARGE_INTEGER telemetryWindowStart{};
    uint64_t telemetryValidFramesAccum = 0;
    uint64_t telemetrySilentSamples = 0;
    uint32_t telemetryLastSampleRate = 0;
    bool telemetryWindowAnchored = false;
    float telemetryMeasuredFps = 0.0f;
    float telemetryPrevL = 0.0f;
    float telemetryPrevR = 0.0f;
    double telemetryDeltaMid = 0.0;
    double telemetryDeltaSide = 0.0;
    uint32_t telemetryApoPid = 0;
    uint32_t telemetryApoTid = 0;
    uint32_t telemetryStreamChannels = 2;
    uint32_t telemetryStreamMaxFrames = 0;
    uint32_t telemetryStreamFlags = 0;
    uint32_t telemetryApoRegFlags = 0;

    // Effects
    AdaptiveBuffer adaptiveBuffer;
    WaveBuffer waveBuffer;
    Convolver convolver;
    Convolver arbEqConvolver;
    VHE vhe;
    ViPERDDC viperDdc;
    SpectrumExtend spectrumExtend;
    StereoImager stereoImager;
    ParametricEQ parametricEQ;
    DynamicEQ dynamicEQ;
    ColorfulMusic colorfulMusic;
    Reverberation reverberation;
    PlaybackGain playbackGain;
    LUFSTargeting lufsTargeting;
    FETCompressor fetCompressor;
    MultibandCompressor multibandCompressor;
    DynamicSystem dynamicSystem;
    ViPERBass viperBass;
    ViPERBassMono viperBassMono;
    PsychoacousticBass psychoacousticBass;
    ViPERClarity viperClarity;
    DiffSurround diffSurround;
    Cure cure;
    BS2B bs2b;
    BassMono bassMono;
    FletcherMunson fletcherMunson;
    SignalGenerator signalGenerator;
    TubeSimulator tubeSimulator;
    LiveprogWrapper liveprog;
    AnalogX analogX;
    SpeakerCorrection speakerCorrection;
    std::array<SoftwareLimiter, 2> softwareLimiters;

    std::atomic<bool> pendingEffectsReset{false};
    std::atomic<uint32_t> monitorMode{0};
    uint32_t lastMonitorMode{0};
    // #3 Loudness-Matched Dry/Wet Bypass
    std::atomic<bool> loudnessMatchEnabled{false};
    std::atomic<bool> dryBypassActive{false};
    std::vector<double> drySnapshotBuf;
    // Preallocated float32 scratch reused sequentially by Visualizer (wet & dry FFT)
    std::vector<float> vizScratchBuf;
    // #6 Configurable 8-Stage DSP Signal-Chain Router
    std::array<uint8_t, 8> dspChainOrder{0, 1, 2, 3, 4, 5, 6, 7};
    std::array<float, 8> stagePeakDb{-96.f, -96.f, -96.f, -96.f, -96.f, -96.f, -96.f, -96.f};
    // #7 Real-Time EQ Band Solo Audition
    std::atomic<int32_t> eqSoloBandIndex{-1};
    int32_t lastEqSoloBand{-1};
    float lastEqSoloFreq{0.0f};
    float lastEqSoloQ{0.0f};
    MultiBiquad::FilterType lastEqSoloType{MultiBiquad::PEAK};
    MultiBiquad eqSoloFilterL, eqSoloFilterR;
    std::array<float, 128> cachedPreFxBands{};
    // Dedicated LR4 3-band audition crossover (250 Hz / 2500 Hz) for 3-Band Solo
    MultiBiquad monLoLp1L, monLoLp2L, monLoLp1R, monLoLp2R;
    MultiBiquad monLoHp1L, monLoHp2L, monLoHp1R, monLoHp2R;
    MultiBiquad monHiLp1L, monHiLp2L, monHiLp1R, monHiLp2R;
    MultiBiquad monHiHp1L, monHiHp2L, monHiHp1R, monHiHp2R;
    bool liveprogEnabled{false};
    bool prevConvolverPathActive{false};

    double frameScale;
    double leftPan;
    double rightPan;
};
