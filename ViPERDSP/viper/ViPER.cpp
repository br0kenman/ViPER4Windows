#include "ViPER.h"
#include "../include/Win32IpcSecurity.h"
#include "../include/log.h"
#include "constants.h"
#include "effects/ArbEqWrapper.h"
#include "utils/KWeighting.h"
#include "utils/simd/SimdDouble.h"
#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdarg>
#include <cstdio>
#include <cstring>
#if defined(_MSC_VER)
#pragma comment(lib, "advapi32.lib")
#endif
#include <sddl.h>

namespace {
std::atomic<ViPERDspLogSink> g_dspLogSink{nullptr};

// Lock-free multi-instance SharedStats publisher arbitrator.
// Windows audiodg.exe routinely runs 2+ locked MFX APO instances simultaneously
// on the same endpoint (e.g., active playback graph + idle BUFFER_SILENT graph).
// Without ownership arbitration and a single-writer seqlock guard, the silent
// instance overwrites Global\ViPER4Windows_Stats_v3 with zeros every 10 ms and
// races on statsWriteSeq, causing severe spectrum/VU/bitrate strobing.
std::atomic<uint32_t> g_nextStatsInstanceId{1};
std::atomic<uint32_t> g_statsOwnerId{0};
std::atomic<uint64_t> g_statsOwnerSeenTickMs{0};
std::atomic<uint64_t> g_statsOwnerAudioTickMs{0};
std::atomic<uint32_t> g_statsOwnerPeakBits{0};
std::atomic_flag g_statsWriteBusy = ATOMIC_FLAG_INIT;

inline uint32_t floatToBits(float v) {
    uint32_t bits = 0;
    memcpy(&bits, &v, sizeof(bits));
    return bits;
}

inline float bitsToFloat(uint32_t bits) {
    float v = 0.0f;
    memcpy(&v, &bits, sizeof(v));
    return v;
}

struct StatsWriteTryGuard {
    bool locked;
    StatsWriteTryGuard() : locked(!g_statsWriteBusy.test_and_set(std::memory_order_acquire)) {}
    ~StatsWriteTryGuard() {
        if (locked) {
            g_statsWriteBusy.clear(std::memory_order_release);
        }
    }
    StatsWriteTryGuard(const StatsWriteTryGuard &) = delete;
    StatsWriteTryGuard &operator=(const StatsWriteTryGuard &) = delete;
};
} // namespace

void ViPERSetDspLogSink(ViPERDspLogSink sink) {
    g_dspLogSink.store(sink, std::memory_order_release);
}

void ViPEREmitDspLog(const char *level, const char *fmt, ...) {
    char buf[1024];
    va_list args;
    va_start(args, fmt);
    vsnprintf(buf, sizeof(buf), fmt, args);
    va_end(args);

    ViPERDspLogSink sink = g_dspLogSink.load(std::memory_order_acquire);
    if (sink) {
        sink(level, buf);
    } else {
        fprintf(stderr, "[ViPER][%s] %s\n", level, buf);
    }
}

ViPER::ViPER() :
    processFrameCount(0),
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE),
    visualizerL(true),
    visualizerR(true),
    preVisualizer(false),
    statsMapHandle(NULL),
    sharedStats(nullptr),
    lastGuiHeartbeat(0),
    guiStaleSamples(0xFFFFFFFF),  // start stale: no visualizer work until the GUI heartbeats
    statsInstanceId(g_nextStatsInstanceId.fetch_add(1, std::memory_order_relaxed)),
    adaptiveBuffer(AdaptiveBuffer(2, 4096)),
    waveBuffer(WaveBuffer(2, 4096)),
    parametricEQ() {
    VIPER_LOGI("Welcome to ViPER FX");
    VIPER_LOGI("Current version is %s (%d)", VERSION_NAME, VERSION_CODE);
    // Stagger Pre-FX long-tier (32K/64K) FFT onto the opposite hop phase from L+R
    // so audiodg.exe never runs 3x 64K FFTs in one 10 ms audio callback.
    preVisualizer.setLongTierPhaseOffset(2);

    // Open existing Stats_v4 SHM first with RW+READ_CONTROL access so concurrent APO instances
    // running as LOCAL SERVICE never fail with ERROR_ACCESS_DENIED when
    // CreateFileMappingW checks SECTION_ALL_ACCESS against the tightened GRGW DACL.
    statsMapHandle = OpenFileMappingW(
        FILE_MAP_READ | FILE_MAP_WRITE | READ_CONTROL, FALSE, VIPER_STATS_SHM_NAME
    );
    if (!statsMapHandle) {
        SECURITY_ATTRIBUTES sa{};
        sa.nLength = sizeof(sa);
        sa.bInheritHandle = FALSE;
        // Fail closed if SDDL conversion fails (never fall back to default permissive DACL).
        if (ConvertStringSecurityDescriptorToSecurityDescriptorA(
                viper_ipc_sec::kStatsSectionSddl, SDDL_REVISION_1, &sa.lpSecurityDescriptor, NULL
            )) {
            statsMapHandle = CreateFileMappingW(
                INVALID_HANDLE_VALUE, &sa, PAGE_READWRITE, 0, sizeof(ViPERSharedStats), VIPER_STATS_SHM_NAME
            );
            LocalFree(sa.lpSecurityDescriptor);
            if (!statsMapHandle) {
                statsMapHandle = OpenFileMappingW(
                    FILE_MAP_READ | FILE_MAP_WRITE | READ_CONTROL, FALSE, VIPER_STATS_SHM_NAME
                );
            }
            if (!statsMapHandle) {
                VIPER_LOGE("Failed to open/create Stats_v4 SHM (err=%lu)", GetLastError());
            }
        } else {
            VIPER_LOGE("SDDL conversion failed for Stats_v4 (err=%lu)", GetLastError());
        }
    }

    if (statsMapHandle) {
        auto *view = static_cast<ViPERSharedStats *>(
            MapViewOfFile(statsMapHandle, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, sizeof(ViPERSharedStats))
        );
        if (!view) {
            VIPER_LOGE("MapViewOfFile(Stats_v4) failed (err=%lu)", GetLastError());
            CloseHandle(statsMapHandle);
            statsMapHandle = NULL;
        } else if (!viper_ipc_sec::VerifyKernelSectionSecurity(
                       statsMapHandle, view, sizeof(ViPERSharedStats)
                   )) {
            VIPER_LOGE("Rejected Stats_v4 SHM: untrusted owner/DACL/backing or undersized view");
            UnmapViewOfFile(view);
            CloseHandle(statsMapHandle);
            statsMapHandle = NULL;
        } else {
            sharedStats = view;
        }
    }

    QueryPerformanceFrequency(&this->perfFreq);
    ConfigureMeterFilters();
    ResetMeterState();

    this->convolver.SetEnable(false);
    this->convolver.SetSamplingRate(this->samplingRate);
    this->convolver.Reset();

    this->arbEqConvolver.SetEnable(false);
    this->arbEqConvolver.SetSamplingRate(this->samplingRate);
    this->arbEqConvolver.Reset();

    this->vhe.SetEnable(false);
    this->vhe.SetSamplingRate(this->samplingRate);
    this->vhe.Reset();

    this->viperDdc.SetEnable(false);
    this->viperDdc.SetSamplingRate(this->samplingRate);
    this->viperDdc.Reset();

    this->spectrumExtend.SetEnable(false);
    this->spectrumExtend.SetSamplingRate(this->samplingRate);
    this->spectrumExtend.SetReferenceFrequency(7600);
    this->spectrumExtend.SetExciter(0);
    this->spectrumExtend.Reset();

    this->parametricEQ.SetEnable(false);
    this->parametricEQ.SetSamplingRate(this->samplingRate);
    this->parametricEQ.Reset();

    this->dynamicEQ.SetEnable(false);
    this->dynamicEQ.SetSamplingRate(this->samplingRate);
    this->dynamicEQ.Reset();

    this->colorfulMusic.SetEnable(false);
    this->colorfulMusic.SetSamplingRate(this->samplingRate);
    this->colorfulMusic.Reset();

    this->stereoImager.SetEnable(false);
    this->stereoImager.SetSamplingRate(this->samplingRate);
    this->stereoImager.Reset();

    this->reverberation.SetEnable(false);
    this->reverberation.SetSamplingRate(this->samplingRate);
    this->reverberation.Reset();

    this->playbackGain.SetEnable(false);
    this->playbackGain.SetSamplingRate(this->samplingRate);
    this->playbackGain.Reset();

    this->lufsTargeting.SetEnable(false);
    this->lufsTargeting.SetSamplingRate(this->samplingRate);
    this->lufsTargeting.Reset();

    this->fetCompressor.SetParameter(FETCompressor::ENABLE, 0.0);
    this->fetCompressor.SetSamplingRate(this->samplingRate);
    this->fetCompressor.Reset();

    this->multibandCompressor.SetEnable(false);
    this->multibandCompressor.SetSamplingRate(this->samplingRate);
    this->multibandCompressor.Reset();

    this->dynamicSystem.SetEnable(false);
    this->dynamicSystem.SetSamplingRate(this->samplingRate);
    this->dynamicSystem.Reset();

    this->viperBass.SetSamplingRate(this->samplingRate);
    this->viperBass.Reset();

    this->viperBassMono.SetSamplingRate(this->samplingRate);
    this->viperBassMono.Reset();

    this->psychoacousticBass.SetEnable(false);
    this->psychoacousticBass.SetSamplingRate(this->samplingRate);
    this->psychoacousticBass.Reset();

    this->viperClarity.SetSamplingRate(this->samplingRate);
    this->viperClarity.Reset();

    this->diffSurround.SetEnable(false);
    this->diffSurround.SetSamplingRate(this->samplingRate);
    this->diffSurround.Reset();

    this->cure.SetEnable(false);
    this->cure.SetSamplingRate(this->samplingRate);
    this->cure.Reset();

    this->bs2b.SetEnable(false);
    this->bs2b.SetSamplingRate(this->samplingRate);
    this->bs2b.Reset();

    this->bassMono.SetEnable(false);
    this->bassMono.SetSamplingRate(this->samplingRate);
    this->bassMono.Reset();

    this->fletcherMunson.SetEnable(false);
    this->fletcherMunson.SetSamplingRate(this->samplingRate);
    this->fletcherMunson.Reset();

    this->signalGenerator.SetSamplingRate(this->samplingRate);
    this->signalGenerator.Reset();

    this->tubeSimulator.SetEnable(false);
    this->tubeSimulator.SetSamplingRate(this->samplingRate);
    this->tubeSimulator.Reset();

    this->analogX.SetEnable(false);
    this->analogX.SetSamplingRate(this->samplingRate);
    this->analogX.SetProcessingModel(0);
    this->analogX.Reset();

    this->speakerCorrection.SetEnable(false);
    this->speakerCorrection.SetSamplingRate(this->samplingRate);
    this->speakerCorrection.Reset();

    for (auto &softwareLimiter : this->softwareLimiters) {
        softwareLimiter.SetSamplingRate(this->samplingRate);
        softwareLimiter.Reset();
    }

    this->frameScale = 1.0;
    this->leftPan = 1.0;
    this->rightPan = 1.0;
    this->processFrameCount = 0;
    PrepareForMaxFrames(4096u);
}

void ViPER::PrepareForMaxFrames(uint32_t maxFrames) {
    const uint32_t frames = std::max<uint32_t>(maxFrames, 4096u);
    const size_t stereoSamples = static_cast<size_t>(frames) * 2u;
    if (this->drySnapshotBuf.size() < stereoSamples) {
        this->drySnapshotBuf.resize(stereoSamples, 0.0);
    }
    if (this->vizScratchBuf.size() < stereoSamples) {
        this->vizScratchBuf.resize(stereoSamples, 0.0f);
    }
    this->adaptiveBuffer.ReserveFrames(frames);
    this->waveBuffer.ReserveFrames(frames);
    this->multibandCompressor.ReserveFrames(frames);
    this->stereoImager.ReserveFrames(frames);
}

ViPER::~ViPER() {
    uint32_t expected = this->statsInstanceId;
    g_statsOwnerId.compare_exchange_strong(expected, 0u, std::memory_order_acq_rel);
    if (sharedStats) {
        UnmapViewOfFile(sharedStats);
    }
    if (statsMapHandle) {
        CloseHandle(statsMapHandle);
    }
}

bool ViPER::IsCurrentStatsOwner() const {
    const uint32_t cur = g_statsOwnerId.load(std::memory_order_acquire);
    return cur == 0u || cur == this->statsInstanceId;
}

bool ViPER::TryClaimStatsOwnership(float blockPeak, uint64_t nowMs) {
    constexpr float kAudioFloor = 1e-5f;
    constexpr uint64_t kOwnerStaleMs = 300u;
    constexpr uint64_t kOwnerSilentTakeoverMs = 150u;
    constexpr uint32_t kLoudTakeoverBlocks = 6u;

    const bool hasAudio = (blockPeak > kAudioFloor);
    uint32_t curOwner = g_statsOwnerId.load(std::memory_order_acquire);

    // Case 1: Already the active stats owner — stay authoritative (including clean silence decay).
    if (curOwner == this->statsInstanceId) {
        this->statsTakeoverStreak = 0;
        g_statsOwnerSeenTickMs.store(nowMs, std::memory_order_relaxed);
        const float prevPeak = bitsToFloat(g_statsOwnerPeakBits.load(std::memory_order_relaxed));
        const float nextPeak = hasAudio
            ? std::max(blockPeak, prevPeak * 0.85f)
            : prevPeak * 0.80f;
        g_statsOwnerPeakBits.store(floatToBits(nextPeak), std::memory_order_relaxed);
        if (hasAudio) {
            g_statsOwnerAudioTickMs.store(nowMs, std::memory_order_relaxed);
        }
        return true;
    }

    // Case 2: No owner yet or previous owner stopped processing (> 300 ms).
    const uint64_t lastSeen = g_statsOwnerSeenTickMs.load(std::memory_order_relaxed);
    if (curOwner == 0u || (nowMs > lastSeen && (nowMs - lastSeen) > kOwnerStaleMs)) {
        if (g_statsOwnerId.compare_exchange_strong(
                curOwner, this->statsInstanceId, std::memory_order_acq_rel)) {
            this->statsTakeoverStreak = 0;
            g_statsOwnerSeenTickMs.store(nowMs, std::memory_order_relaxed);
            g_statsOwnerPeakBits.store(floatToBits(blockPeak), std::memory_order_relaxed);
            if (hasAudio) {
                g_statsOwnerAudioTickMs.store(nowMs, std::memory_order_relaxed);
            }
            return true;
        }
    }

    // Case 3: Another instance owns stats.
    // A silent background stream MUST NEVER hijack or overwrite active audio stats!
    if (!hasAudio) {
        this->statsTakeoverStreak = 0;
        return false;
    }

    const uint64_t lastAudio = g_statsOwnerAudioTickMs.load(std::memory_order_relaxed);
    const bool ownerIsSilent = (lastAudio == 0u) ||
                               (nowMs > lastAudio && (nowMs - lastAudio) > kOwnerSilentTakeoverMs);
    if (ownerIsSilent) {
        if (g_statsOwnerId.compare_exchange_strong(
                curOwner, this->statsInstanceId, std::memory_order_acq_rel)) {
            this->statsTakeoverStreak = 0;
            g_statsOwnerSeenTickMs.store(nowMs, std::memory_order_relaxed);
            g_statsOwnerAudioTickMs.store(nowMs, std::memory_order_relaxed);
            g_statsOwnerPeakBits.store(floatToBits(blockPeak), std::memory_order_relaxed);
            return true;
        }
        return false;
    }

    // Both streams have active audio simultaneously: require sustained louder signal
    // (~60 ms hysteresis) before switching owner so two concurrent apps never ping-pong.
    const float ownerPeak = bitsToFloat(g_statsOwnerPeakBits.load(std::memory_order_relaxed));
    if (blockPeak > ownerPeak * 1.5f + 1e-4f) {
        if (++this->statsTakeoverStreak >= kLoudTakeoverBlocks) {
            if (g_statsOwnerId.compare_exchange_strong(
                    curOwner, this->statsInstanceId, std::memory_order_acq_rel)) {
                this->statsTakeoverStreak = 0;
                g_statsOwnerSeenTickMs.store(nowMs, std::memory_order_relaxed);
                g_statsOwnerAudioTickMs.store(nowMs, std::memory_order_relaxed);
                g_statsOwnerPeakBits.store(floatToBits(blockPeak), std::memory_order_relaxed);
                return true;
            }
        }
    } else {
        this->statsTakeoverStreak = 0;
    }
    return false;
}

void ViPER::process(std::vector<double> &buffer, uint32_t size, bool deferStatsPublish) {
    LARGE_INTEGER startTime, endTime;
    QueryPerformanceCounter(&startTime);

    const size_t stereoSamples = static_cast<size_t>(size) * 2u;
    // Sanitize any upstream non-finite (NaN/Inf) samples from apps or sibling APOs
    // before they can latch stateful IIR effects or metering integrators.
    if (size > 0u && buffer.size() >= stereoSamples) {
        for (size_t i = 0; i < stereoSamples; ++i) {
            if (!std::isfinite(buffer[i])) {
                buffer[i] = 0.0;
            }
        }
    }

    // #10 Built-in Reference Signal & Acoustic Test Generator (runs at DSP input so
    // sweeps/pink noise pass through the entire ViPER chain & Delta analyzer!)
    if (this->signalGenerator.IsActive() && size > 0u) {
        this->signalGenerator.Process(buffer.data(), size);
    }

    // Snapshot dry input for #3 LUFS-Matched Dry Bypass, #7 Pre/Post EQ, & #11 Delta Curve
    if (this->drySnapshotBuf.size() < stereoSamples) {
        this->drySnapshotBuf.resize(stereoSamples, 0.0);
    }
    if (size > 0u) {
        memcpy(this->drySnapshotBuf.data(), buffer.data(), stereoSamples * sizeof(double));
    }

    double inPeakL = 0.0, inPeakR = 0.0;
    const uint32_t srNow = this->samplingRate.load(std::memory_order_relaxed);
    const double srPre = (srNow >= 8000u) ? static_cast<double>(srNow) : 48000.0;
    const double aPreMom = 1.0 - exp(-1.0 / (0.400 * srPre));
    for (uint32_t i = 0; i < size; ++i) {
        const double l = buffer[i * 2];
        const double r = buffer[i * 2 + 1];
        const double al = std::fabs(l);
        const double ar = std::fabs(r);
        if (al > inPeakL) inPeakL = al;
        if (ar > inPeakR) inPeakR = ar;
        const double kL = this->preMeterK2L.ProcessSample(this->preMeterK1L.ProcessSample(l));
        const double kR = this->preMeterK2R.ProcessSample(this->preMeterK1R.ProcessSample(r));
        const double kPow = kL * kL + kR * kR;
        this->preLufsMomPower += aPreMom * (kPow - this->preLufsMomPower);
    }

    try {
        if (this->pendingEffectsReset.exchange(false, std::memory_order_acquire)) {
            this->resetAllEffects();
        }
        this->processFrameCount += size;

    uint32_t ret;
    double *tmpBuf;
    uint32_t tmpBufSize;

    const bool convolverPathActive = this->convolver.GetEnabled() || this->vhe.GetEnabled()
                                     || this->arbEqConvolver.GetEnabled();
    if (convolverPathActive != this->prevConvolverPathActive) {
        this->waveBuffer.Reset();
        this->adaptiveBuffer.FlushBuffer();
        this->prevConvolverPathActive = convolverPathActive;
    }

    if (convolverPathActive) {
        if (!this->waveBuffer.PushSamples(buffer.data(), size)) {
            this->waveBuffer.Reset();
            SimdDouble::ZeroDouble(buffer.data(), stereoSamples);
            return;
        }

        double *ptr = this->waveBuffer.GetBuffer();
        ret = this->convolver.Process(ptr, ptr, size);
        ret = this->vhe.Process(ptr, ptr, ret);
        this->waveBuffer.SetBufferOffset(ret);

        if (!this->adaptiveBuffer.PushZero(ret)) {
            this->waveBuffer.Reset();
            this->adaptiveBuffer.FlushBuffer();
            SimdDouble::ZeroDouble(buffer.data(), stereoSamples);
            return;
        }

        ptr = this->adaptiveBuffer.GetBuffer();
        ret = this->waveBuffer.PopSamples(ptr, ret, true);
        this->adaptiveBuffer.SetBufferOffset(ret);

        tmpBuf = ptr;
        tmpBufSize = ret;
    } else {
        if (this->adaptiveBuffer.PushFrames(buffer.data(), size)) {
            this->adaptiveBuffer.SetBufferOffset(size);

            tmpBuf = this->adaptiveBuffer.GetBuffer();
            tmpBufSize = size;
        } else {
            this->adaptiveBuffer.FlushBuffer();
            SimdDouble::ZeroDouble(buffer.data(), stereoSamples);
            return;
        }
    }

    if (tmpBufSize != 0) {
        auto measureStagePeakDb = [](const double *buf, uint32_t frames) -> float {
            double pk = 0.0;
            for (uint32_t k = 0; k < frames * 2u; ++k) {
                const double a = std::fabs(buf[k]);
                if (a > pk) pk = a;
            }
            return (pk > 1e-5) ? static_cast<float>(20.0 * std::log10(pk)) : -96.0f;
        };

        // #6 Configurable 8-Stage DSP Signal-Chain Router (drag-and-drop stage order!)
        for (int sIdx = 0; sIdx < 8; ++sIdx) {
            const uint8_t stage = this->dspChainOrder[sIdx];
            switch (stage) {
                case 0: // EQ & Correction Stage (DDC, VSE, PEQ, ArbEQ, DynamicEQ)
                    this->viperDdc.Process(tmpBuf, tmpBufSize);
                    this->spectrumExtend.Process(tmpBuf, tmpBufSize);
                    this->parametricEQ.Process(tmpBuf, tmpBufSize);
                    tmpBufSize = this->arbEqConvolver.Process(tmpBuf, tmpBuf, tmpBufSize);
                    this->dynamicEQ.Process(tmpBuf, tmpBufSize);
                    break;
                case 1: // Spatial & Stereo Stage (Field, Imager, BassMono, DiffSurround, Cure, BS2B)
                    this->colorfulMusic.Process(tmpBuf, tmpBufSize);
                    this->stereoImager.Process(tmpBuf, tmpBufSize);
                    this->bassMono.Process(tmpBuf, tmpBufSize);
                    this->diffSurround.Process(tmpBuf, tmpBufSize);
                    this->cure.Process(tmpBuf, tmpBufSize);
                    this->bs2b.Process(tmpBuf, tmpBufSize);
                    break;
                case 2: // Dynamics Stage (PlaybackGain/AGC, Multiband Comp, FET Comp)
                    this->playbackGain.Process(tmpBuf, tmpBufSize);
                    this->multibandCompressor.Process(tmpBuf, tmpBufSize);
                    this->fetCompressor.Process(tmpBuf, tmpBufSize);
                    break;
                case 3: // Tone & Harmonics Stage (DynSys, Tube, PsychoBass, Bass, BassMono, Clarity, AnalogX)
                    this->dynamicSystem.Process(tmpBuf, tmpBufSize);
                    this->tubeSimulator.TubeProcess(tmpBuf, tmpBufSize);
                    this->psychoacousticBass.Process(tmpBuf, tmpBufSize);
                    this->viperBass.Process(tmpBuf, tmpBufSize);
                    this->viperBassMono.Process(tmpBuf, tmpBufSize);
                    this->viperClarity.Process(tmpBuf, tmpBufSize);
                    this->analogX.Process(tmpBuf, tmpBufSize);
                    break;
                case 4: // Reverb & Speaker Stage
                    this->reverberation.Process(tmpBuf, tmpBufSize);
                    this->speakerCorrection.Process(tmpBuf, tmpBufSize);
                    break;
                case 5: // Loudness & Contour Stage (LUFS Targeting + ISO 226 Fletcher-Munson)
                    this->lufsTargeting.Process(tmpBuf, tmpBufSize);
                    this->fletcherMunson.Process(tmpBuf, tmpBufSize);
                    break;
                case 6: // Liveprog EEL2 Script VM Stage
                    if (this->liveprogEnabled) {
                        this->liveprog.process(tmpBuf, tmpBufSize, 2, this->samplingRate);
                    }
                    break;
                case 7: // Output Gain & Channel Pan Stage
                    if (this->frameScale != 1.0) {
                        this->adaptiveBuffer.ScaleFrames(this->frameScale);
                    }
                    if (this->leftPan < 1.0 || this->rightPan < 1.0) {
                        this->adaptiveBuffer.PanFrames(this->leftPan, this->rightPan);
                    }
                    break;
                default:
                    break;
            }
            if (stage < 8u && tmpBufSize > 0u) {
                const float pkDb = measureStagePeakDb(tmpBuf, tmpBufSize);
                this->stagePeakDb[stage] = (pkDb >= this->stagePeakDb[stage])
                    ? pkDb
                    : (this->stagePeakDb[stage] * 0.85f + pkDb * 0.15f);
            }
        }

        // #1 Stereo-linked lookahead limiter with optional 4x True-Peak ISP & TPDF/Shaped Dither
        for (uint32_t i = 0; i < tmpBufSize * 2; i += 2) {
            this->softwareLimiters[0].ProcessStereo(tmpBuf[i], tmpBuf[i + 1]);
        }

        if (!this->adaptiveBuffer.PopFrames(buffer.data(), tmpBufSize)) {
            this->adaptiveBuffer.FlushBuffer();
            SimdDouble::ZeroDouble(buffer.data(), stereoSamples);
            return;
        }

        if (size <= tmpBufSize) {
            goto calc_stats;
        }
    }

    memmove(
        buffer.data() + static_cast<size_t>(size - tmpBufSize) * 2u,
        buffer.data(),
        static_cast<size_t>(tmpBufSize) * 2u * sizeof(double)
    );
    SimdDouble::ZeroDouble(buffer.data(), static_cast<size_t>(size - tmpBufSize) * 2u);

calc_stats:
    {
        // #3 True LUFS Loudness-Matched Dry/Wet Bypass Audition
        const bool isDryBypass = this->dryBypassActive.load(std::memory_order_relaxed);
        const bool isLufsMatch = this->loudnessMatchEnabled.load(std::memory_order_relaxed);
        if (!isDryBypass && size > 0u) {
            const double srLufs = (this->samplingRate >= 8000u) ? static_cast<double>(this->samplingRate) : 48000.0;
            const double aMomW = 1.0 - exp(-1.0 / (0.400 * srLufs));
            const double aShortW = 1.0 - exp(-1.0 / (3.000 * srLufs));
            for (uint32_t i = 0; i < size; ++i) {
                const double kL = this->meterK2L.ProcessSample(this->meterK1L.ProcessSample(buffer[i * 2]));
                const double kR = this->meterK2R.ProcessSample(this->meterK1R.ProcessSample(buffer[i * 2 + 1]));
                const double kPow = kL * kL + kR * kR;
                this->lufsMomPower += aMomW * (kPow - this->lufsMomPower);
                this->lufsShortPower += aShortW * (kPow - this->lufsShortPower);
            }
            const double preLufs = -0.691 + 10.0 * log10(std::max(1e-12, this->preLufsMomPower));
            const double wetLufs = -0.691 + 10.0 * log10(std::max(1e-12, this->lufsMomPower));
            if (preLufs > -55.0 && wetLufs > -55.0) {
                const float targetMatch = std::clamp(static_cast<float>(wetLufs - preLufs), -18.0f, 18.0f);
                this->loudnessMatchGainDb = this->loudnessMatchGainDb * 0.90f + targetMatch * 0.10f;
            }
        } else if (isDryBypass && size > 0u) {
            const double gainLin = isLufsMatch
                ? std::pow(10.0, std::clamp(static_cast<double>(this->loudnessMatchGainDb), -18.0, 18.0) / 20.0)
                : 1.0;
            for (uint32_t i = 0; i < size * 2u; ++i) {
                buffer[i] = std::clamp(this->drySnapshotBuf[i] * gainLin, -0.995, 0.995);
            }
        }

        // #7 Real-Time EQ Band Solo Audition (solo cue)
        const int32_t soloIdx = this->eqSoloBandIndex.load(std::memory_order_relaxed);
        if (soloIdx >= 0 && size > 0u) {
            ParametricEQ::BandConfig bCfg{};
            if (this->parametricEQ.GetBandConfig(static_cast<uint32_t>(soloIdx), bCfg)) {
                if (soloIdx != this->lastEqSoloBand ||
                    bCfg.frequency != this->lastEqSoloFreq ||
                    bCfg.q != this->lastEqSoloQ ||
                    bCfg.type != this->lastEqSoloType) {
                    const uint32_t curSr = this->samplingRate.load(std::memory_order_relaxed);
                    const uint32_t sr = (curSr >= 8000u) ? curSr : 48000u;
                    MultiBiquad::FilterType auditionType = MultiBiquad::BAND_PASS;
                    if (bCfg.type == MultiBiquad::LOW_PASS || bCfg.type == MultiBiquad::LOW_SHELF) {
                        auditionType = MultiBiquad::LOW_PASS;
                    } else if (bCfg.type == MultiBiquad::HIGH_PASS || bCfg.type == MultiBiquad::HIGH_SHELF) {
                        auditionType = MultiBiquad::HIGH_PASS;
                    }
                    const float qAud = std::clamp(bCfg.q, 0.5f, 12.0f);
                    this->eqSoloFilterL.RefreshFilter(auditionType, 0.0f, bCfg.frequency, sr, qAud, false);
                    this->eqSoloFilterR.RefreshFilter(auditionType, 0.0f, bCfg.frequency, sr, qAud, false);
                    if (soloIdx != this->lastEqSoloBand) {
                        this->eqSoloFilterL.ClearState();
                        this->eqSoloFilterR.ClearState();
                    }
                    this->lastEqSoloBand = soloIdx;
                    this->lastEqSoloFreq = bCfg.frequency;
                    this->lastEqSoloQ = bCfg.q;
                    this->lastEqSoloType = bCfg.type;
                }
                for (uint32_t i = 0; i < size * 2u; i += 2u) {
                    buffer[i] = this->eqSoloFilterL.ProcessSample(buffer[i]);
                    buffer[i + 1] = this->eqSoloFilterR.ProcessSample(buffer[i + 1]);
                }
            }
        } else {
            this->lastEqSoloBand = -1;
        }

        // Studio Monitor Preview (Control Room Utility + 3-Band Solo + Dim)
        const uint32_t mon = this->monitorMode.load(std::memory_order_relaxed);
        if (mon != this->lastMonitorMode) {
            this->lastMonitorMode = mon;
            if (mon >= 8u && mon <= 10u) {
                this->monLoLp1L.ClearState(); this->monLoLp2L.ClearState();
                this->monLoLp1R.ClearState(); this->monLoLp2R.ClearState();
                this->monLoHp1L.ClearState(); this->monLoHp2L.ClearState();
                this->monLoHp1R.ClearState(); this->monLoHp2R.ClearState();
                this->monHiLp1L.ClearState(); this->monHiLp2L.ClearState();
                this->monHiLp1R.ClearState(); this->monHiLp2R.ClearState();
                this->monHiHp1L.ClearState(); this->monHiHp2L.ClearState();
                this->monHiHp1R.ClearState(); this->monHiHp2R.ClearState();
            }
        }
        if (mon != 0u && size > 0u) {
            switch (mon) {
                case 1u: // Mono Sum (L+R)*0.5
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        const double m = 0.5 * (buffer[i] + buffer[i + 1]);
                        buffer[i] = m;
                        buffer[i + 1] = m;
                    }
                    break;
                case 2u: // Side Solo (+S, -S)
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        const double s = 0.5 * (buffer[i] - buffer[i + 1]);
                        buffer[i] = s;
                        buffer[i + 1] = -s;
                    }
                    break;
                case 3u: // Swap L/R
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        std::swap(buffer[i], buffer[i + 1]);
                    }
                    break;
                case 4u: // Left Solo
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        buffer[i + 1] = buffer[i];
                    }
                    break;
                case 5u: // Right Solo
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        buffer[i] = buffer[i + 1];
                    }
                    break;
                case 6u: // Phase Invert Right
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        buffer[i + 1] = -buffer[i + 1];
                    }
                    break;
                case 7u: { // Control Room DIM (-12 dB)
                    constexpr double kDimGain = 0.2511886431509580;
                    SimdDouble::ScaleDouble(buffer.data(), static_cast<size_t>(size) * 2u, kDimGain);
                    break;
                }
                case 8u: // Low Band Solo (< 250 Hz LR4)
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        buffer[i] = this->monLoLp2L.ProcessSample(this->monLoLp1L.ProcessSample(buffer[i]));
                        buffer[i + 1] = this->monLoLp2R.ProcessSample(this->monLoLp1R.ProcessSample(buffer[i + 1]));
                    }
                    break;
                case 9u: // Mid Band Solo (250 Hz - 2.5 kHz LR4)
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        const double hpL = this->monLoHp2L.ProcessSample(this->monLoHp1L.ProcessSample(buffer[i]));
                        const double hpR = this->monLoHp2R.ProcessSample(this->monLoHp1R.ProcessSample(buffer[i + 1]));
                        buffer[i] = this->monHiLp2L.ProcessSample(this->monHiLp1L.ProcessSample(hpL));
                        buffer[i + 1] = this->monHiLp2R.ProcessSample(this->monHiLp1R.ProcessSample(hpR));
                    }
                    break;
                case 10u: // High Band Solo (> 2.5 kHz LR4)
                    for (uint32_t i = 0; i < size * 2; i += 2) {
                        buffer[i] = this->monHiHp2L.ProcessSample(this->monHiHp1L.ProcessSample(buffer[i]));
                        buffer[i + 1] = this->monHiHp2R.ProcessSample(this->monHiHp1R.ProcessSample(buffer[i + 1]));
                    }
                    break;
                default:
                    break;
            }
        }

        double outPeakL = 0.0, outPeakR = 0.0;
        for (uint32_t i = 0; i < size * 2; i += 2) {
            const double l = std::fabs(buffer[i]);
            const double r = std::fabs(buffer[i + 1]);
            if (l > outPeakL) outPeakL = l;
            if (r > outPeakR) outPeakR = r;
        }

        QueryPerformanceCounter(&endTime);
        const double dspCpuUs =
            (double)(endTime.QuadPart - startTime.QuadPart) * 1000000.0 / this->perfFreq.QuadPart;

        const float srF = (this->samplingRate >= 8000u) ? (float)this->samplingRate : 48000.0f;
        const float blockDecay = expf(-(float)size / (srF * 0.028f));
        this->peakEnvInL = std::max(static_cast<float>(inPeakL), this->peakEnvInL * blockDecay);
        this->peakEnvInR = std::max(static_cast<float>(inPeakR), this->peakEnvInR * blockDecay);
        this->peakEnvOutL = std::max(static_cast<float>(outPeakL), this->peakEnvOutL * blockDecay);
        this->peakEnvOutR = std::max(static_cast<float>(outPeakR), this->peakEnvOutR * blockDecay);

        const float blockMaxPeak = static_cast<float>(std::max(
            std::max(outPeakL, outPeakR),
            std::max(inPeakL, inPeakR)
        ));
        const bool isStatsOwner =
            this->sharedStats != nullptr &&
            this->TryClaimStatsOwnership(blockMaxPeak, GetTickCount64());

        if (isStatsOwner) {
            // GUI liveness gate: read heartbeat before doing heavy FFT/3-band work.
            uint32_t hb = this->sharedStats->guiHeartbeat;
            if (hb != this->lastGuiHeartbeat) {
                this->lastGuiHeartbeat = hb;
                this->guiStaleSamples = 0;
            } else if (this->guiStaleSamples < 0xFFFFFFFFu - size) {
                this->guiStaleSamples += size;
            }
            const bool guiActive = (this->guiStaleSamples <= this->samplingRate * 3);

            LARGE_INTEGER vizStart{}, vizEnd{};
            uint32_t vizCpuUs = 0;

            if (guiActive && size > 0) {
                QueryPerformanceCounter(&vizStart);

                // Continuous audio-rate RMS (50ms), VU (300ms), ITU-R BS.1770 K-weighted
                // LUFS (400ms Momentary & 3.0s Short-Term), and 3-band Linkwitz-Riley
                // stereo correlation + Multi-Band Stereometer points.
                const double sr = (this->samplingRate >= 8000u) ? (double)this->samplingRate : 48000.0;
                const double aRms = 1.0 - exp(-1.0 / (0.050 * sr));
                const double aVu = 1.0 - exp(-1.0 / (0.300 * sr));
                const double aCorr = 1.0 - exp(-1.0 / (0.120 * sr));
                const double aEng = 1.0 - exp(-1.0 / (0.025 * sr));
                // Keep ~5.3 ms stereometer/oscilloscope visual time window across
                // 44.1 / 48 / 96 / 128 / 192 / 384 kHz (1:1 at <=48 kHz, 4:1 @ 192 kHz, 8:1 @ 384 kHz).
                const uint32_t stereoDecim = (this->samplingRate > 48000u)
                    ? std::max<uint32_t>(1u, (this->samplingRate + 24000u) / 48000u)
                    : 1u;
                const uint32_t bandDecim = stereoDecim * 2u;

                for (uint32_t i = 0; i < size; ++i) {
                    const double sL = buffer[i * 2];
                    const double sR = buffer[i * 2 + 1];
                    const float sLf = static_cast<float>(sL);
                    const float sRf = static_cast<float>(sR);

                    // RMS & VU
                    const double sqL = sL * sL;
                    const double sqR = sR * sR;
                    this->rmsSqL += aRms * (sqL - this->rmsSqL);
                    this->rmsSqR += aRms * (sqR - this->rmsSqR);
                    this->vuSqL += aVu * (sqL - this->vuSqL);
                    this->vuSqR += aVu * (sqR - this->vuSqR);

                    // K-weighted LUFS power already updated unconditionally above for #3 LUFS Match!

                    // 3-Band Linkwitz-Riley 4th-order crossover (250 Hz / 2500 Hz)
                    const double lowL = this->xoverLoLp2L.ProcessSample(this->xoverLoLp1L.ProcessSample(sL));
                    const double lowR = this->xoverLoLp2R.ProcessSample(this->xoverLoLp1R.ProcessSample(sR));
                    const double restL = this->xoverLoHp2L.ProcessSample(this->xoverLoHp1L.ProcessSample(sL));
                    const double restR = this->xoverLoHp2R.ProcessSample(this->xoverLoHp1R.ProcessSample(sR));
                    const double midL = this->xoverHiLp2L.ProcessSample(this->xoverHiLp1L.ProcessSample(restL));
                    const double midR = this->xoverHiLp2R.ProcessSample(this->xoverHiLp1R.ProcessSample(restR));
                    const double hiL = this->xoverHiHp2L.ProcessSample(this->xoverHiHp1L.ProcessSample(restL));
                    const double hiR = this->xoverHiHp2R.ProcessSample(this->xoverHiHp1R.ProcessSample(restR));

                    // Smoothed 4-channel phase correlation (overall, low, mid, high)
                    const double chL[4] = {sL, lowL, midL, hiL};
                    const double chR[4] = {sR, lowR, midR, hiR};
                    for (int b = 0; b < 4; ++b) {
                        this->corrDot[b] += aCorr * (chL[b] * chR[b] - this->corrDot[b]);
                        this->corrSqL[b] += aCorr * (chL[b] * chL[b] - this->corrSqL[b]);
                        this->corrSqR[b] += aCorr * (chR[b] * chR[b] - this->corrSqR[b]);
                    }
                    // 3-band energy (for RGB Stereometer & 3-band DJ Waveform)
                    this->bandEnergy[0] += aEng * (0.5 * (lowL * lowL + lowR * lowR) - this->bandEnergy[0]);
                    this->bandEnergy[1] += aEng * (0.5 * (midL * midL + midR * midR) - this->bandEnergy[1]);
                    this->bandEnergy[2] += aEng * (0.5 * (hiL * hiL + hiR * hiR) - this->bandEnergy[2]);

                    // Continuous untriggered stereo ring buffers (rate-normalized time span)
                    const uint32_t decimIdx = this->stereoDecimCounter++;
                    if (decimIdx % stereoDecim == 0u) {
                        this->stereoRingL[this->stereoRingPos] = sLf;
                        this->stereoRingR[this->stereoRingPos] = sRf;
                        this->stereoRingPos = (this->stereoRingPos + 1u) & 255u;
                    }

                    // Downsample 2:1 relative to stereoRing into 128-point band stereo rings
                    if (decimIdx % bandDecim == 0u) {
                        const uint32_t bp = this->stereoBandRingPos;
                        this->stereoLowRingL[bp] = (float)lowL;
                        this->stereoLowRingR[bp] = (float)lowR;
                        this->stereoMidRingL[bp] = (float)midL;
                        this->stereoMidRingR[bp] = (float)midR;
                        this->stereoHighRingL[bp] = (float)hiL;
                        this->stereoHighRingR[bp] = (float)hiR;
                        this->stereoBandRingPos = (bp + 1u) & 127u;
                    }
                }

                // Convert 64-bit output & dry snapshot into single preallocated float32
                // scratch sequentially for UI Visualizer pffft (zero RT heap allocations).
                if (this->vizScratchBuf.size() >= stereoSamples) {
                    SimdDouble::ConvertDoubleToFloat(this->vizScratchBuf.data(), buffer.data(), stereoSamples);
                    const bool fftL = this->visualizerL.process(this->vizScratchBuf.data(), size, 2, 0, this->samplingRate);
                    const bool fftR = this->visualizerR.process(this->vizScratchBuf.data(), size, 2, 1, this->samplingRate);
                    SimdDouble::ConvertDoubleToFloat(this->vizScratchBuf.data(), this->drySnapshotBuf.data(), stereoSamples);
                    const bool fftPre = this->preVisualizer.process(
                        this->vizScratchBuf.data(), size, 2, -1, this->samplingRate
                    );
                    if (fftPre) {
                        float dummyPeaks[128];
                        this->preVisualizer.getBandsAndPeaks(this->cachedPreFxBands.data(), dummyPeaks);
                    }
                    if (fftL || fftR) {
                        Visualizer::computeMidSideBands(
                            this->visualizerL,
                            this->visualizerR,
                            this->cachedMidBands.data(),
                            this->cachedSideBands.data(),
                            (int)this->samplingRate
                        );
                    }
                }

                QueryPerformanceCounter(&vizEnd);
                vizCpuUs = (uint32_t)(
                    (double)(vizEnd.QuadPart - vizStart.QuadPart) * 1000000.0 / this->perfFreq.QuadPart
                );
            }

            if (deferStatsPublish) {
                if (this->pendingProcessStatsReady) {
                    this->pendingBlockFrames += size;
                    this->pendingDspCpuUs += static_cast<uint32_t>(dspCpuUs);
                    this->pendingVizCpuUs += vizCpuUs;
                    this->pendingGuiActive = this->pendingGuiActive || guiActive;
                } else {
                    this->pendingProcessStatsReady = true;
                    this->pendingBlockFrames = size;
                    this->pendingDspCpuUs = static_cast<uint32_t>(dspCpuUs);
                    this->pendingVizCpuUs = vizCpuUs;
                    this->pendingGuiActive = guiActive;
                }
                this->pendingStatsOwner = true;
            } else {
                // Single-writer try-lock guarantees statsWriteSeq is NEVER corrupted
                // by two concurrent APO threads (non-blocking on RT thread).
                StatsWriteTryGuard writeGuard;
                if (writeGuard.locked) {
                    // True atomic seqlock begin (odd = writing in progress).
                    InterlockedIncrement(reinterpret_cast<volatile LONG *>(&this->sharedStats->statsWriteSeq));
                    MemoryBarrier();

                    this->WriteProcessStatsFieldsLocked(
                        size, static_cast<uint32_t>(dspCpuUs), vizCpuUs, guiActive
                    );

                    // Atomic seqlock end (even = committed stable snapshot).
                    MemoryBarrier();
                    InterlockedIncrement(reinterpret_cast<volatile LONG *>(&this->sharedStats->statsWriteSeq));
                }
            }
        }
    }

    } catch (...) {
        VIPER_LOGE("Exception caught in ViPER::process! Bypassing block.");
        SimdDouble::ZeroDouble(buffer.data(), stereoSamples);
    }
}

void ViPER::WriteProcessStatsFieldsLocked(
    uint32_t blockSize, uint32_t dspCpuUs, uint32_t vizCpuUs, bool guiActive
) {
    if (!this->sharedStats) return;

    this->sharedStats->inputPeakL = this->peakEnvInL;
    this->sharedStats->inputPeakR = this->peakEnvInR;
    this->sharedStats->outputPeakL = this->peakEnvOutL;
    this->sharedStats->outputPeakR = this->peakEnvOutR;
    this->sharedStats->cpuMicroseconds = dspCpuUs;
    this->sharedStats->blockFrames = blockSize;
    this->sharedStats->vizCpuMicroseconds = vizCpuUs;
    this->sharedStats->rtLockSkipCount =
        this->rtLockSkipCount.load(std::memory_order_relaxed);

    if (!guiActive) return;

    this->sharedStats->outputRmsL = (float)sqrt(std::max(0.0, this->rmsSqL));
    this->sharedStats->outputRmsR = (float)sqrt(std::max(0.0, this->rmsSqR));
    this->sharedStats->outputVuL = (float)sqrt(std::max(0.0, this->vuSqL));
    this->sharedStats->outputVuR = (float)sqrt(std::max(0.0, this->vuSqR));

    const double momP = std::max(1e-12, this->lufsMomPower);
    const double shP = std::max(1e-12, this->lufsShortPower);
    this->sharedStats->lufsMomentary = (float)(-0.691 + 10.0 * log10(momP));
    this->sharedStats->lufsShortTerm = (float)(-0.691 + 10.0 * log10(shP));

    auto calcCorr = [this](int idx) -> float {
        const double denom = sqrt(std::max(0.0, this->corrSqL[idx] * this->corrSqR[idx]));
        if (denom < 1e-10) return 0.0f;
        const double r = this->corrDot[idx] / denom;
        return (float)std::clamp(r, -1.0, 1.0);
    };
    this->sharedStats->corrOverall = calcCorr(0);
    this->sharedStats->corrLow = calcCorr(1);
    this->sharedStats->corrMid = calcCorr(2);
    this->sharedStats->corrHigh = calcCorr(3);

    this->sharedStats->energyLow = (float)sqrt(std::max(0.0, this->bandEnergy[0]));
    this->sharedStats->energyMid = (float)sqrt(std::max(0.0, this->bandEnergy[1]));
    this->sharedStats->energyHigh = (float)sqrt(std::max(0.0, this->bandEnergy[2]));

    this->visualizerL.getBandsAndPeaks(
        this->sharedStats->visualizerBandsL,
        this->sharedStats->visualizerPeaksL
    );
    this->visualizerR.getBandsAndPeaks(
        this->sharedStats->visualizerBandsR,
        this->sharedStats->visualizerPeaksR
    );
    memcpy(
        this->sharedStats->visualizerBandsMid,
        this->cachedMidBands.data(),
        sizeof(this->sharedStats->visualizerBandsMid)
    );
    memcpy(
        this->sharedStats->visualizerBandsSide,
        this->cachedSideBands.data(),
        sizeof(this->sharedStats->visualizerBandsSide)
    );

    // Unwrap continuous, rate-normalized stereo ring buffers oldest -> newest (~5.3 ms)
    for (uint32_t i = 0; i < 256; ++i) {
        const uint32_t idx = (this->stereoRingPos + i) & 255u;
        this->sharedStats->stereoL[i] = this->stereoRingL[idx];
        this->sharedStats->stereoR[i] = this->stereoRingR[idx];
    }
    for (uint32_t i = 0; i < 128; ++i) {
        const uint32_t idx = (this->stereoBandRingPos + i) & 127u;
        this->sharedStats->stereoLowL[i] = this->stereoLowRingL[idx];
        this->sharedStats->stereoLowR[i] = this->stereoLowRingR[idx];
        this->sharedStats->stereoMidL[i] = this->stereoMidRingL[idx];
        this->sharedStats->stereoMidR[i] = this->stereoMidRingR[idx];
        this->sharedStats->stereoHighL[i] = this->stereoHighRingL[idx];
        this->sharedStats->stereoHighR[i] = this->stereoHighRingR[idx];
    }

    // Rising-edge zero-crossing triggered waveform from continuous rate-normalized
    // stereoL/R[256] (guarantees 256 valid samples even at 2.5 ms @ 192 kHz!).
    int triggerIdxL = -1;
    constexpr float triggerThreshold = 0.005f;
    for (int i = 0; i <= 127; ++i) {
        const float current = this->sharedStats->stereoL[i];
        const float next = this->sharedStats->stereoL[i + 1];
        if (current < 0.0f && next >= 0.0f && (next - current) > triggerThreshold) {
            triggerIdxL = i;
            break;
        }
    }
    if (triggerIdxL == -1) {
        for (int i = 0; i <= 127; ++i) {
            const float current = this->sharedStats->stereoL[i];
            const float next = this->sharedStats->stereoL[i + 1];
            if (current < 0.0f && next >= 0.0f) {
                triggerIdxL = i;
                break;
            }
        }
    }
    if (triggerIdxL == -1) triggerIdxL = 0;

    for (int i = 0; i < 128; ++i) {
        this->sharedStats->waveformL[i] = this->sharedStats->stereoL[triggerIdxL + i];
        this->sharedStats->waveformR[i] = this->sharedStats->stereoR[triggerIdxL + i];
    }

    // SharedStats v4 Pro Telemetry (#1, #3, #6, #7, #10, #11)
    memcpy(
        this->sharedStats->preFxBands,
        this->cachedPreFxBands.data(),
        sizeof(this->sharedStats->preFxBands)
    );
    const float tpLinL = this->softwareLimiters[0].GetTruePeakLinearL();
    const float tpLinR = this->softwareLimiters[0].GetTruePeakLinearR();
    this->sharedStats->truePeakDbL = (tpLinL > 1e-5f) ? (20.0f * std::log10(tpLinL)) : -96.0f;
    this->sharedStats->truePeakDbR = (tpLinR > 1e-5f) ? (20.0f * std::log10(tpLinR)) : -96.0f;
    this->sharedStats->truePeakGrDb = this->softwareLimiters[0].GetGainReductionDb();
    this->sharedStats->loudnessMatchGainDb = this->loudnessMatchGainDb;
    this->sharedStats->preFxLufsMomentary = static_cast<float>(
        -0.691 + 10.0 * log10(std::max(1e-12, this->preLufsMomPower))
    );
    this->sharedStats->signalGenCurrentHz = this->signalGenerator.GetCurrentFreqHz();
    memcpy(
        this->sharedStats->stagePeakDb,
        this->stagePeakDb.data(),
        sizeof(this->sharedStats->stagePeakDb)
    );
}

void ViPER::UpdateStreamTelemetry(
    const float *samples,
    uint32_t frames,
    uint32_t channels,
    uint32_t sampleRate,
    uint32_t maxFrames,
    bool isSilent,
    bool inPlace,
    bool masterEnabled,
    uint32_t apoRegFlags,
    bool commitProcessStats
) {
    // Always consume deferred flags unconditionally so early returns never leak stale state.
    const bool hadDeferred = this->pendingProcessStatsReady;
    const bool deferredOwner = this->pendingStatsOwner;
    this->pendingProcessStatsReady = false;
    this->pendingStatsOwner = false;
    const bool shouldCommitProcess = commitProcessStats && masterEnabled && hadDeferred;

    if (!this->sharedStats || sampleRate < 8000u) return;

    const uint32_t effCh = (channels > 0u) ? channels : 2u;
    const uint32_t pid = static_cast<uint32_t>(GetCurrentProcessId());
    const uint32_t tid = static_cast<uint32_t>(GetCurrentThreadId());

    LARGE_INTEGER nowQpc{};
    QueryPerformanceCounter(&nowQpc);
    if (this->telemetryLastSampleRate != sampleRate) {
        this->telemetryLastSampleRate = sampleRate;
        this->telemetryWindowAnchored = false;
        this->telemetryValidFramesAccum = 0;
        this->telemetryMeasuredFps = isSilent ? 0.0f : static_cast<float>(sampleRate);
    }

    double sumAbsDM = 0.0;
    double sumAbsDS = 0.0;
    float blockPeak = 0.0f;

    if (!isSilent && samples != nullptr && frames > 0u) {
        if (!this->telemetryWindowAnchored) {
            // Anchor t0 on the first valid packet boundary WITHOUT counting its
            // frames into the elapsed interval (fixes N+1 vs N fencepost drift!).
            this->telemetryWindowStart = nowQpc;
            this->telemetryValidFramesAccum = 0;
            this->telemetryWindowAnchored = true;
            if (this->telemetryMeasuredFps <= 0.0f) {
                this->telemetryMeasuredFps = static_cast<float>(sampleRate);
            }
        } else {
            this->telemetryValidFramesAccum += frames;
        }

        // Exact 1st-order adjacent-sample Mid/Side differences for Shannon/FLAC VBR estimate
        float prevL = std::isfinite(this->telemetryPrevL) ? this->telemetryPrevL : 0.0f;
        float prevR = std::isfinite(this->telemetryPrevR) ? this->telemetryPrevR : 0.0f;
        for (uint32_t i = 0; i < frames; ++i) {
            float sL = samples[i * effCh];
            float sR = (effCh >= 2u) ? samples[i * effCh + 1u] : sL;
            if (!std::isfinite(sL)) sL = 0.0f;
            if (!std::isfinite(sR)) sR = 0.0f;
            const float aL = fabsf(sL);
            const float aR = fabsf(sR);
            if (aL > blockPeak) blockPeak = aL;
            if (aR > blockPeak) blockPeak = aR;

            const float dL = sL - prevL;
            const float dR = sR - prevR;
            prevL = sL;
            prevR = sR;

            const float dM = 0.5f * (dL + dR);
            const float dS = 0.5f * (dL - dR);
            sumAbsDM += static_cast<double>(fabsf(dM));
            sumAbsDS += static_cast<double>(fabsf(dS));
        }
        this->telemetryPrevL = prevL;
        this->telemetryPrevR = prevR;
        sumAbsDM /= static_cast<double>(frames);
        sumAbsDS /= static_cast<double>(frames);
    } else {
        this->telemetryPrevL = 0.0f;
        this->telemetryPrevR = 0.0f;
        this->telemetryWindowAnchored = false;
        this->telemetryValidFramesAccum = 0;
    }

    const bool hasAudibleSignal = (!isSilent && blockPeak >= 1e-6f);
    if (hasAudibleSignal) {
        this->telemetrySilentSamples = 0;
    } else {
        this->telemetrySilentSamples += frames;
    }
    const bool streamActive = hasAudibleSignal || (this->telemetrySilentSamples < (sampleRate / 4u));

    // Smooth Mid/Side 1st-order LPC delta residuals (~100 ms time constant)
    const double alpha = 1.0 - exp(-static_cast<double>(frames) / (0.100 * static_cast<double>(sampleRate)));
    if (hasAudibleSignal) {
        this->telemetryDeltaMid += alpha * (sumAbsDM - this->telemetryDeltaMid);
        this->telemetryDeltaSide += alpha * (sumAbsDS - this->telemetryDeltaSide);
    } else {
        const double decay = 1.0 - exp(-static_cast<double>(frames) / (0.080 * static_cast<double>(sampleRate)));
        this->telemetryDeltaMid *= (1.0 - decay);
        this->telemetryDeltaSide *= (1.0 - decay);
        if (this->telemetryDeltaMid < 1e-9) this->telemetryDeltaMid = 0.0;
        if (this->telemetryDeltaSide < 1e-9) this->telemetryDeltaSide = 0.0;
    }
    if (!std::isfinite(this->telemetryDeltaMid)) this->telemetryDeltaMid = 0.0;
    if (!std::isfinite(this->telemetryDeltaSide)) this->telemetryDeltaSide = 0.0;

    // 1.0-second boundary-aligned QPC window + gentle EMA -> true DAC crystal accuracy (~±2 Hz)
    if (this->telemetryWindowAnchored && this->perfFreq.QuadPart > 0) {
        const double elapsedSec =
            static_cast<double>(nowQpc.QuadPart - this->telemetryWindowStart.QuadPart)
            / static_cast<double>(this->perfFreq.QuadPart);
        if (elapsedSec >= 1.0) {
            if (this->telemetryValidFramesAccum > 0u) {
                double fps = static_cast<double>(this->telemetryValidFramesAccum) / elapsedSec;
                // Reject OS sleep/suspend outliers (> +/- 2% from nominal DAC clock)
                const double lo = static_cast<double>(sampleRate) * 0.98;
                const double hi = static_cast<double>(sampleRate) * 1.02;
                if (fps >= lo && fps <= hi) {
                    const double prev = (this->telemetryMeasuredFps > 0.0f)
                        ? static_cast<double>(this->telemetryMeasuredFps)
                        : static_cast<double>(sampleRate);
                    this->telemetryMeasuredFps = static_cast<float>(prev * 0.65 + fps * 0.35);
                }
            }
            this->telemetryWindowStart = nowQpc;
            this->telemetryValidFramesAccum = 0;
        }
    }

    // Build AudioFlinger/WASAPI-style pipeline flags (1:1 match between hex & text)
    const uint32_t quantumFrames = (frames > 0u) ? frames : maxFrames;
    const double quantumMs =
        (sampleRate > 0u) ? (static_cast<double>(quantumFrames) * 1000.0 / static_cast<double>(sampleRate)) : 10.0;
    uint32_t flags = VIPER_STREAM_FLAG_FLOAT32_MIX | VIPER_STREAM_FLAG_DOUBLE64_DSP;
    switch (SimdDouble::DetectSimdTier()) {
        case SimdDouble::SimdTier::Neon:
            flags |= VIPER_STREAM_FLAG_SIMD_NEON;
            break;
        case SimdDouble::SimdTier::Avx512:
            flags |= VIPER_STREAM_FLAG_SIMD_AVX512;
            break;
        case SimdDouble::SimdTier::Avx2:
            flags |= VIPER_STREAM_FLAG_SIMD_AVX2;
            break;
        case SimdDouble::SimdTier::Sse2:
        default:
            break;
    }
    if (streamActive) flags |= VIPER_STREAM_FLAG_ACTIVE;
    if (inPlace) flags |= VIPER_STREAM_FLAG_INPLACE;
    if (quantumMs > 12.0) {
        flags |= VIPER_STREAM_FLAG_DEEP_BUFFER;
    } else if (quantumMs <= 5.5) {
        flags |= VIPER_STREAM_FLAG_LOW_LATENCY;
    } else {
        flags |= VIPER_STREAM_FLAG_STD_BUFFER;
    }
    if (!masterEnabled) flags |= VIPER_STREAM_FLAG_MASTER_BYPASS;

    this->telemetryApoPid = pid;
    this->telemetryApoTid = tid;
    this->telemetryStreamChannels = effCh;
    this->telemetryStreamMaxFrames = (maxFrames > 0u) ? maxFrames : frames;
    this->telemetryStreamFlags = flags;
    this->telemetryApoRegFlags = apoRegFlags;

    // Arbitrate stats ownership once per block: reuse process()'s ownership verdict
    // when deferred commit is active so multi-APO takeover hysteresis never double-ticks.
    const bool isOwner = (shouldCommitProcess && deferredOwner)
        ? true
        : this->TryClaimStatsOwnership(isSilent ? 0.0f : blockPeak, GetTickCount64());
    if (!isOwner) {
        return;
    }

    // Single-writer try-lock keeps statsWriteSeq strictly valid across threads.
    StatsWriteTryGuard writeGuard;
    if (!writeGuard.locked) return;

    // Publish atomically via ONE single SharedStats seqlock transaction
    // (commits both deferred process() visualizer/meter fields and stream telemetry
    // while APOProcess still holds mEngineLock).
    InterlockedIncrement(reinterpret_cast<volatile LONG *>(&this->sharedStats->statsWriteSeq));
    MemoryBarrier();

    if (shouldCommitProcess) {
        this->WriteProcessStatsFieldsLocked(
            this->pendingBlockFrames,
            this->pendingDspCpuUs,
            this->pendingVizCpuUs,
            this->pendingGuiActive
        );
    }

    this->sharedStats->apoPid = pid;
    this->sharedStats->apoAudioTid = tid;
    this->sharedStats->streamSampleRate = sampleRate;
    this->sharedStats->streamChannels = effCh;
    this->sharedStats->streamMaxFrames = this->telemetryStreamMaxFrames;
    this->sharedStats->streamFlags = flags;
    this->sharedStats->measuredFramesPerSec = streamActive ? this->telemetryMeasuredFps : 0.0f;
    this->sharedStats->deltaMeanMid = static_cast<float>(this->telemetryDeltaMid);
    this->sharedStats->deltaMeanSide = static_cast<float>(this->telemetryDeltaSide);
    this->sharedStats->apoRegFlags = apoRegFlags;
    if (!masterEnabled) {
        this->sharedStats->blockFrames = frames;
    }

    MemoryBarrier();
    InterlockedIncrement(reinterpret_cast<volatile LONG *>(&this->sharedStats->statsWriteSeq));
}

void ViPER::DispatchCommand(
    int param, int val1, int val2, int val3, int val4, uint32_t arrSize, signed char *arr
) {
    switch (param) {

        // System
        case PARAM_SET_RESET_STATUS: {
            VIPER_LOGI("ResetAllEffects");
            this->resetAllEffects();
            break;
        }

        // Convolver (HP and SPK share the same object)
        case PARAM_HP_CONVOLVER_ENABLE:
        case PARAM_SPK_CONVOLVER_ENABLE: {
            VIPER_LOGI(
                "Convolver[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->convolver.SetEnable(val1 != 0);
            break;
        }

        case PARAM_HP_ARB_EQ_ENABLE: {
            VIPER_LOGI("ArbEq: %s", val1 ? "ON" : "OFF");
            this->arbEqConvolver.SetEnable(val1 != 0);
            break;
        }

        case PARAM_HP_ARB_EQ_SET: {
            if (arrSize > 0 && arr != nullptr) {
                std::string eqStr(reinterpret_cast<char*>(arr), arrSize);
                VIPER_LOGI("ArbEq: Setting config length %d", arrSize);
                
                std::vector<float> ir = ArbEqWrapper::GenerateIR(eqStr, static_cast<float>(this->samplingRate), false);
                if (!ir.empty()) {
                    const bool wasEnabled = this->arbEqConvolver.GetEnabled();
                    this->arbEqConvolver.SetEnable(false); // temporary disable while loading
                    this->arbEqConvolver.PrepareKernelBuffer(1, 1, 1);
                    this->arbEqConvolver.SetKernelStereo(ir.data(), ir.data(), static_cast<uint32_t>(ir.size()));
                    // Preserve user's enable state instead of forcing ArbEq ON
                    this->arbEqConvolver.SetEnable(wasEnabled);
                }
            }
            break;
        }

        case PARAM_HP_LIVEPROG_ENABLE: {
            VIPER_LOGI("Liveprog: %s", val1 ? "ON" : "OFF");
            this->liveprogEnabled = (val1 != 0);
            // Keep the compiled EEL VM resident across disable/enable.
            // process() already no-ops when liveprogEnabled is false.
            // Unloading here forced a full bulk reload on the next enable,
            // which often missed the ACK and left Liveprog silent.
            break;
        }

        case PARAM_HP_LIVEPROG_SET: {
            if (arrSize > 0 && arr != nullptr) {
                std::string script(reinterpret_cast<char*>(arr), arrSize);
                VIPER_LOGI("Liveprog: Loading script length %d", arrSize);
                if (!this->liveprog.loadScript(script)) {
                    VIPER_LOGE("Liveprog: Failed to compile script!");
                } else {
                    VIPER_LOGI("Liveprog: Script loaded successfully!");
                }
            }
            break;
        }
        case PARAM_HP_CONVOLVER_SET_KERNEL:
        case PARAM_SPK_CONVOLVER_SET_KERNEL: {
            if (arrSize > 0 && arr != nullptr) {
                char path[256];
                memset(path, 0, sizeof(path));
                memcpy(path, arr, arrSize < 255 ? arrSize : 255);
                VIPER_LOGI(
                    "Convolver[%s]: SetKernel path=%s",
                    param < 0x10300 ? "HP" : "SPK",
                    path
                );
                this->convolver.SetKernel(path);
            }
            break;
        }
        case PARAM_HP_CONVOLVER_PREPARE_BUFFER:
        case PARAM_SPK_CONVOLVER_PREPARE_BUFFER: {
            VIPER_LOGI(
                "Convolver[%s]: PrepareBuffer channels=%d frames=%d sr=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2,
                val3
            );
            this->convolver.PrepareKernelBuffer(val1, val2, val3);
            break;
        }
        case PARAM_HP_CONVOLVER_SET_BUFFER:
        case PARAM_SPK_CONVOLVER_SET_BUFFER: {
            VIPER_LOGI(
                "Convolver[%s]: SetBuffer offset=%d size=%u",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                arrSize
            );
            this->convolver.SetKernelBuffer(val1, (float *) arr, arrSize);
            break;
        }
        case PARAM_HP_CONVOLVER_COMMIT_BUFFER:
        case PARAM_SPK_CONVOLVER_COMMIT_BUFFER: {
            VIPER_LOGI(
                "Convolver[%s]: CommitBuffer channels=%d frames=%d sr=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2,
                val3
            );
            this->convolver.CommitKernelBuffer(val1, val2, val3);
            break;
        }
        case PARAM_HP_CONVOLVER_CROSS_CHANNEL:
        case PARAM_SPK_CONVOLVER_CROSS_CHANNEL: {
            VIPER_LOGI(
                "Convolver[%s]: CrossChannel=%d%%", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->convolver.SetCrossChannel((float) val1 / 100.0f);
            break;
        }

        // DDC
        case PARAM_HP_DDC_ENABLE:
        case PARAM_SPK_DDC_ENABLE: {
            VIPER_LOGI(
                "DDC[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->viperDdc.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_DDC_COEFFICIENTS:
        case PARAM_SPK_DDC_COEFFICIENTS: {
            VIPER_LOGI(
                "DDC[%s]: SetCoeffs arrSize=%u", param < 0x10300 ? "HP" : "SPK", arrSize
            );
            this->viperDdc.SetCoeffs(
                arrSize, (float *) arr, (float *) (arr + arrSize * sizeof(float))
            );
            break;
        }

        // EQ (Parametric EQ — replaces legacy IIR GEQ)
        // Note: PEQ params are applied directly via parametricEQ.SetBand() from
        // ApplyParamsToEngine in ViPER4WindowsAPO.cpp. These legacy GEQ dispatch
        // commands are kept as no-ops for backward compatibility.
        case PARAM_HP_EQ_ENABLE:
        case PARAM_SPK_EQ_ENABLE: {
            VIPER_LOGI("PEQ[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF");
            this->parametricEQ.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_EQ_BAND_LEVEL:
        case PARAM_SPK_EQ_BAND_LEVEL: {
            // Legacy GEQ band level — ignored for PEQ (use SetBand directly)
            VIPER_LOGI(
                "EQ[%s]: legacy band=%d level=%d (ignored)", param < 0x10300 ? "HP" : "SPK", val1, val2
            );
            break;
        }
        case PARAM_HP_EQ_BAND_COUNT:
        case PARAM_SPK_EQ_BAND_COUNT: {
            VIPER_LOGI("PEQ[%s]: bandCount=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->parametricEQ.SetBandCount((uint32_t) val1);
            break;
        }

        // Reverb
        case PARAM_HP_REVERB_ENABLE:
        case PARAM_SPK_REVERB_ENABLE: {
            VIPER_LOGI(
                "Reverb[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->reverberation.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_REVERB_ROOM_SIZE:
        case PARAM_SPK_REVERB_ROOM_SIZE: {
            VIPER_LOGI("Reverb[%s]: roomSize=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->reverberation.SetRoomSize((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_REVERB_ROOM_WIDTH:
        case PARAM_SPK_REVERB_ROOM_WIDTH: {
            VIPER_LOGI("Reverb[%s]: roomWidth=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->reverberation.SetWidth((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_REVERB_ROOM_DAMPENING:
        case PARAM_SPK_REVERB_ROOM_DAMPENING: {
            VIPER_LOGI("Reverb[%s]: dampening=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->reverberation.SetDamp((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_REVERB_ROOM_WET_SIGNAL:
        case PARAM_SPK_REVERB_ROOM_WET_SIGNAL: {
            VIPER_LOGI("Reverb[%s]: wet=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->reverberation.SetWet((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_REVERB_ROOM_DRY_SIGNAL:
        case PARAM_SPK_REVERB_ROOM_DRY_SIGNAL: {
            VIPER_LOGI("Reverb[%s]: dry=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->reverberation.SetDry((float) val1 / 100.0f);
            break;
        }

        // AGC (Automatic Gain Control / Playback Gain)
        case PARAM_HP_AGC_ENABLE:
        case PARAM_SPK_AGC_ENABLE: {
            VIPER_LOGI(
                "AGC[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->playbackGain.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_AGC_RATIO:
        case PARAM_SPK_AGC_RATIO: {
            VIPER_LOGI("AGC[%s]: ratio=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->playbackGain.SetRatio((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_AGC_VOLUME:
        case PARAM_SPK_AGC_VOLUME: {
            VIPER_LOGI("AGC[%s]: volume=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->playbackGain.SetVolume((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_AGC_MAX_SCALER:
        case PARAM_SPK_AGC_MAX_SCALER: {
            VIPER_LOGI("AGC[%s]: maxScaler=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->playbackGain.SetMaxGainFactor((float) val1 / 100.0f);
            break;
        }

        // Dynamic System
        case PARAM_HP_DYNAMIC_SYSTEM_ENABLE:
        case PARAM_SPK_DYNAMIC_SYSTEM_ENABLE: {
            VIPER_LOGI(
                "DynSys[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->dynamicSystem.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_DYNAMIC_SYSTEM_X_COEFFICIENTS:
        case PARAM_SPK_DYNAMIC_SYSTEM_X_COEFFICIENTS: {
            VIPER_LOGI(
                "DynSys[%s]: xCoeffs=%d,%d", param < 0x10300 ? "HP" : "SPK", val1, val2
            );
            this->dynamicSystem.SetXCoeffs(val1, val2);
            break;
        }
        case PARAM_HP_DYNAMIC_SYSTEM_Y_COEFFICIENTS:
        case PARAM_SPK_DYNAMIC_SYSTEM_Y_COEFFICIENTS: {
            VIPER_LOGI(
                "DynSys[%s]: yCoeffs=%d,%d", param < 0x10300 ? "HP" : "SPK", val1, val2
            );
            this->dynamicSystem.SetYCoeffs(val1, val2);
            break;
        }
        case PARAM_HP_DYNAMIC_SYSTEM_SIDE_GAIN:
        case PARAM_SPK_DYNAMIC_SYSTEM_SIDE_GAIN: {
            VIPER_LOGI(
                "DynSys[%s]: sideGain=%d,%d", param < 0x10300 ? "HP" : "SPK", val1, val2
            );
            this->dynamicSystem.SetSideGain((float) val1 / 100.0f, (float) val2 / 100.0f);
            break;
        }
        case PARAM_HP_DYNAMIC_SYSTEM_STRENGTH:
        case PARAM_SPK_DYNAMIC_SYSTEM_STRENGTH: {
            VIPER_LOGI("DynSys[%s]: strength=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->dynamicSystem.SetBassGain((float) val1 / 100.0f);
            break;
        }

        // Bass
        case PARAM_HP_BASS_ENABLE:
        case PARAM_SPK_BASS_ENABLE: {
            VIPER_LOGI(
                "Bass[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->viperBass.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_BASS_MODE:
        case PARAM_SPK_BASS_MODE: {
            VIPER_LOGI("Bass[%s]: mode=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->viperBass.SetProcessMode((ViPERBass::ProcessMode) val1);
            break;
        }
        case PARAM_HP_BASS_FREQUENCY:
        case PARAM_SPK_BASS_FREQUENCY: {
            VIPER_LOGI("Bass[%s]: freq=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->viperBass.SetSpeaker((uint32_t) val1);
            break;
        }
        case PARAM_HP_BASS_GAIN:
        case PARAM_SPK_BASS_GAIN: {
            VIPER_LOGI("Bass[%s]: gain=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->viperBass.SetBassFactor((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_BASS_ANTI_POP:
        case PARAM_SPK_BASS_ANTI_POP: {
            VIPER_LOGI(
                "Bass[%s]: antiPop=%s",
                param < 0x10300 ? "HP" : "SPK",
                val1 ? "ON" : "OFF"
            );
            this->viperBass.SetAntiPop(val1 != 0);
            break;
        }

        // Bass Mono (v0.5.0 algorithm)
        case PARAM_HP_BASS_MONO_ENABLE:
        case PARAM_SPK_BASS_MONO_ENABLE: {
            VIPER_LOGI(
                "BassMono[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->viperBassMono.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_BASS_MONO_MODE:
        case PARAM_SPK_BASS_MONO_MODE: {
            VIPER_LOGI("BassMono[%s]: mode=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->viperBassMono.SetProcessMode((ViPERBassMono::ProcessMode) val1);
            break;
        }
        case PARAM_HP_BASS_MONO_FREQUENCY:
        case PARAM_SPK_BASS_MONO_FREQUENCY: {
            VIPER_LOGI("BassMono[%s]: freq=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->viperBassMono.SetSpeaker((uint32_t) val1);
            break;
        }
        case PARAM_HP_BASS_MONO_GAIN:
        case PARAM_SPK_BASS_MONO_GAIN: {
            VIPER_LOGI("BassMono[%s]: gain=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->viperBassMono.SetBassFactor((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_BASS_MONO_ANTI_POP:
        case PARAM_SPK_BASS_MONO_ANTI_POP: {
            VIPER_LOGI(
                "BassMono[%s]: antiPop=%s",
                param < 0x10300 ? "HP" : "SPK",
                val1 ? "ON" : "OFF"
            );
            this->viperBassMono.SetAntiPop(val1 != 0);
            break;
        }

        // Clarity
        case PARAM_HP_CLARITY_ENABLE:
        case PARAM_SPK_CLARITY_ENABLE: {
            VIPER_LOGI(
                "Clarity[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->viperClarity.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_CLARITY_MODE:
        case PARAM_SPK_CLARITY_MODE: {
            VIPER_LOGI("Clarity[%s]: mode=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->viperClarity.SetProcessMode((ViPERClarity::ClarityMode) val1);
            break;
        }
        case PARAM_HP_CLARITY_GAIN:
        case PARAM_SPK_CLARITY_GAIN: {
            VIPER_LOGI("Clarity[%s]: gain=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->viperClarity.SetClarity((float) val1 / 100.0f);
            break;
        }

        // Headphone Surround (VHE)
        case PARAM_HP_HEADPHONE_SURROUND_ENABLE:
        case PARAM_SPK_HEADPHONE_SURROUND_ENABLE: {
            VIPER_LOGI(
                "VHE[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->vhe.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_HEADPHONE_SURROUND_STRENGTH:
        case PARAM_SPK_HEADPHONE_SURROUND_STRENGTH: {
            VIPER_LOGI("VHE[%s]: strength=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->vhe.SetEffectLevel(val1);
            break;
        }

        // Spectrum Extension
        case PARAM_HP_SPECTRUM_EXTENSION_ENABLE:
        case PARAM_SPK_SPECTRUM_EXTENSION_ENABLE: {
            VIPER_LOGI(
                "SpecExt[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->spectrumExtend.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_SPECTRUM_EXTENSION_BARK:
        case PARAM_SPK_SPECTRUM_EXTENSION_BARK: {
            VIPER_LOGI("SpecExt[%s]: bark=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->spectrumExtend.SetReferenceFrequency(val1);
            break;
        }
        case PARAM_HP_SPECTRUM_EXTENSION_BARK_RECONSTRUCT:
        case PARAM_SPK_SPECTRUM_EXTENSION_BARK_RECONSTRUCT: {
            VIPER_LOGI(
                "SpecExt[%s]: reconstruct=%d", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->spectrumExtend.SetExciter((float) val1 / 100.0f);
            break;
        }

        // Field Surround (Colorful Music)
        case PARAM_HP_FIELD_SURROUND_ENABLE:
        case PARAM_SPK_FIELD_SURROUND_ENABLE: {
            VIPER_LOGI(
                "FieldSurr[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->colorfulMusic.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_FIELD_SURROUND_WIDENING:
        case PARAM_SPK_FIELD_SURROUND_WIDENING: {
            VIPER_LOGI("FieldSurr[%s]: widen=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->colorfulMusic.SetWidenValue((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_FIELD_SURROUND_MID_IMAGE:
        case PARAM_SPK_FIELD_SURROUND_MID_IMAGE: {
            VIPER_LOGI(
                "FieldSurr[%s]: midImage=%d", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->colorfulMusic.SetMidImageValue((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_FIELD_SURROUND_DEPTH:
        case PARAM_SPK_FIELD_SURROUND_DEPTH: {
            VIPER_LOGI("FieldSurr[%s]: depth=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->colorfulMusic.SetDepthValue((short) val1);
            break;
        }

        // Differential Surround
        case PARAM_HP_DIFF_SURROUND_ENABLE:
        case PARAM_SPK_DIFF_SURROUND_ENABLE: {
            VIPER_LOGI(
                "DiffSurr[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->diffSurround.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_DIFF_SURROUND_DELAY:
        case PARAM_SPK_DIFF_SURROUND_DELAY: {
            VIPER_LOGI("DiffSurr[%s]: delay=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->diffSurround.SetDelayTime((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_DIFF_SURROUND_REVERSE:
        case PARAM_SPK_DIFF_SURROUND_REVERSE: {
            VIPER_LOGI(
                "DiffSurr[%s]: reverse=%s",
                param < 0x10300 ? "HP" : "SPK",
                val1 ? "ON" : "OFF"
            );
            this->diffSurround.SetReverse(val1 != 0);
            break;
        }
        case PARAM_HP_DIFF_SURROUND_WET_DRY_MIX:
        case PARAM_SPK_DIFF_SURROUND_WET_DRY_MIX: {
            VIPER_LOGI(
                "DiffSurr[%s]: wetDryMix=%d", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->diffSurround.SetWetDryMix((float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_DIFF_SURROUND_LP_CUTOFF:
        case PARAM_SPK_DIFF_SURROUND_LP_CUTOFF: {
            VIPER_LOGI("DiffSurr[%s]: lpCutoff=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->diffSurround.SetLPCutoff((float) val1);
            break;
        }

        // Cure (Crossfeed)
        case PARAM_HP_CURE_ENABLE:
        case PARAM_SPK_CURE_ENABLE: {
            VIPER_LOGI(
                "Cure[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->cure.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_CURE_STRENGTH:
        case PARAM_SPK_CURE_STRENGTH: {
            VIPER_LOGI("Cure[%s]: strength=%d", param < 0x10300 ? "HP" : "SPK", val1);
            switch (val1) {
                case 0: {
                    struct Crossfeed::Preset preset = {.cutoff = 650, .feedback = 95};
                    this->cure.SetPreset(preset);
                    break;
                }
                case 1: {
                    struct Crossfeed::Preset preset = {.cutoff = 700, .feedback = 60};
                    this->cure.SetPreset(preset);
                    break;
                }
                case 2: {
                    struct Crossfeed::Preset preset = {.cutoff = 700, .feedback = 45};
                    this->cure.SetPreset(preset);
                    break;
                }
            }
            break;
        }

        // Tube Simulator (QuadricTube)
        case PARAM_HP_TUBE_SIMULATOR_ENABLE:
        case PARAM_SPK_TUBE_SIMULATOR_ENABLE: {
            VIPER_LOGI(
                "TubeSim[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->tubeSimulator.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_TUBE_SIMULATOR_TYPE:
        case PARAM_SPK_TUBE_SIMULATOR_TYPE: {
            VIPER_LOGI("TubeSim[%s]: type=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->tubeSimulator.SetTubeType(val1);
            break;
        }
        case PARAM_HP_TUBE_SIMULATOR_DRIVE:
        case PARAM_SPK_TUBE_SIMULATOR_DRIVE: {
            VIPER_LOGI("TubeSim[%s]: drive=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->tubeSimulator.SetDrive(static_cast<float>(val1) / 100.0f);
            break;
        }
        case PARAM_HP_TUBE_SIMULATOR_MIX:
        case PARAM_SPK_TUBE_SIMULATOR_MIX: {
            VIPER_LOGI("TubeSim[%s]: mix=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->tubeSimulator.SetMix(static_cast<float>(val1) / 100.0f);
            break;
        }

        // AnalogX
        case PARAM_HP_ANALOGX_ENABLE:
        case PARAM_SPK_ANALOGX_ENABLE: {
            VIPER_LOGI(
                "AnalogX[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->analogX.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_ANALOGX_MODE:
        case PARAM_SPK_ANALOGX_MODE: {
            VIPER_LOGI("AnalogX[%s]: mode=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->analogX.SetProcessingModel(val1);
            break;
        }

        // BS2B (Bauer-to-Stereophonic Binaural crossfeed)
        case PARAM_HP_BS2B_ENABLE:
        case PARAM_SPK_BS2B_ENABLE: {
            VIPER_LOGI(
                "BS2B[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->bs2b.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_BS2B_FCUT:
        case PARAM_SPK_BS2B_FCUT: {
            VIPER_LOGI("BS2B[%s]: fcut=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->bs2b.SetFcut((uint32_t) val1);
            break;
        }
        case PARAM_HP_BS2B_FEED:
        case PARAM_SPK_BS2B_FEED: {
            VIPER_LOGI("BS2B[%s]: feed=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->bs2b.SetFeedLevel((uint32_t) val1);
            break;
        }

        // Output / Limiter / Pan
        case PARAM_HP_OUTPUT_VOLUME:
        case PARAM_SPK_OUTPUT_VOLUME: {
            VIPER_LOGI("OutputVol[%s]: %d", param < 0x10300 ? "HP" : "SPK", val1);
            this->frameScale = (float) val1 / 100.0f;
            break;
        }
        case PARAM_HP_CHANNEL_PAN:
        case PARAM_SPK_CHANNEL_PAN: {
            float tmp = (float) val1 / 100.0f;
            VIPER_LOGI("Pan[%s]: %d", param < 0x10300 ? "HP" : "SPK", val1);
            if (tmp < 0.0f) {
                this->leftPan = 1.0f;
                this->rightPan = 1.0f + tmp;
            } else {
                this->leftPan = 1.0f - tmp;
                this->rightPan = 1.0f;
            }
            break;
        }
        case PARAM_HP_LIMITER:
        case PARAM_SPK_LIMITER: {
            VIPER_LOGI("Limiter[%s]: %d", param < 0x10300 ? "HP" : "SPK", val1);
            this->softwareLimiters[0].SetGate((float) val1 / 100.0f);
            this->softwareLimiters[1].SetGate((float) val1 / 100.0f);
            break;
        }

        // FET Compressor
        case PARAM_HP_FET_COMPRESSOR_ENABLE:
        case PARAM_SPK_FET_COMPRESSOR_ENABLE: {
            VIPER_LOGI(
                "FET[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->fetCompressor.SetParameter(
                FETCompressor::ENABLE, (float) val1 / 100.0f
            );
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_THRESHOLD:
        case PARAM_SPK_FET_COMPRESSOR_THRESHOLD: {
            VIPER_LOGI("FET[%s]: threshold=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(
                FETCompressor::THRESHOLD, (float) val1 / 100.0f
            );
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_RATIO:
        case PARAM_SPK_FET_COMPRESSOR_RATIO: {
            VIPER_LOGI("FET[%s]: ratio=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(FETCompressor::RATIO, (float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_KNEE:
        case PARAM_SPK_FET_COMPRESSOR_KNEE: {
            VIPER_LOGI("FET[%s]: knee=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(FETCompressor::KNEE, (float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_AUTO_KNEE:
        case PARAM_SPK_FET_COMPRESSOR_AUTO_KNEE: {
            VIPER_LOGI("FET[%s]: autoKnee=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(
                FETCompressor::AUTO_KNEE, (float) val1 / 100.0f
            );
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_GAIN:
        case PARAM_SPK_FET_COMPRESSOR_GAIN: {
            VIPER_LOGI("FET[%s]: gain=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(FETCompressor::GAIN, (float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_AUTO_GAIN:
        case PARAM_SPK_FET_COMPRESSOR_AUTO_GAIN: {
            VIPER_LOGI("FET[%s]: autoGain=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(
                FETCompressor::AUTO_GAIN, (float) val1 / 100.0f
            );
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_ATTACK:
        case PARAM_SPK_FET_COMPRESSOR_ATTACK: {
            VIPER_LOGI("FET[%s]: attack=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(
                FETCompressor::ATTACK, (float) val1 / 100.0f
            );
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_AUTO_ATTACK:
        case PARAM_SPK_FET_COMPRESSOR_AUTO_ATTACK: {
            VIPER_LOGI("FET[%s]: autoAttack=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(
                FETCompressor::AUTO_ATTACK, (float) val1 / 100.0f
            );
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_RELEASE:
        case PARAM_SPK_FET_COMPRESSOR_RELEASE: {
            VIPER_LOGI("FET[%s]: release=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(
                FETCompressor::RELEASE, (float) val1 / 100.0f
            );
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_AUTO_RELEASE:
        case PARAM_SPK_FET_COMPRESSOR_AUTO_RELEASE: {
            VIPER_LOGI("FET[%s]: autoRelease=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(
                FETCompressor::AUTO_RELEASE, (float) val1 / 100.0f
            );
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_KNEE_MULTI:
        case PARAM_SPK_FET_COMPRESSOR_KNEE_MULTI: {
            VIPER_LOGI("FET[%s]: kneeMulti=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(
                FETCompressor::KNEE_MULTI, (float) val1 / 100.0f
            );
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_MAX_ATTACK:
        case PARAM_SPK_FET_COMPRESSOR_MAX_ATTACK: {
            VIPER_LOGI("FET[%s]: maxAttack=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(
                FETCompressor::MAX_ATTACK, (float) val1 / 100.0f
            );
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_MAX_RELEASE:
        case PARAM_SPK_FET_COMPRESSOR_MAX_RELEASE: {
            VIPER_LOGI("FET[%s]: maxRelease=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(
                FETCompressor::MAX_RELEASE, (float) val1 / 100.0f
            );
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_CREST:
        case PARAM_SPK_FET_COMPRESSOR_CREST: {
            VIPER_LOGI("FET[%s]: crest=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(FETCompressor::CREST, (float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_ADAPT:
        case PARAM_SPK_FET_COMPRESSOR_ADAPT: {
            VIPER_LOGI("FET[%s]: adapt=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(FETCompressor::ADAPT, (float) val1 / 100.0f);
            break;
        }
        case PARAM_HP_FET_COMPRESSOR_NO_CLIP:
        case PARAM_SPK_FET_COMPRESSOR_NO_CLIP: {
            VIPER_LOGI("FET[%s]: noClip=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->fetCompressor.SetParameter(
                FETCompressor::NO_CLIP, (float) val1 / 100.0f
            );
            break;
        }

        // Multiband Compressor
        case PARAM_HP_MULTIBAND_COMP_ENABLE:
        case PARAM_SPK_MULTIBAND_COMP_ENABLE: {
            VIPER_LOGI(
                "MBComp[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->multibandCompressor.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_COUNT:
        case PARAM_SPK_MULTIBAND_COMP_BAND_COUNT: {
            VIPER_LOGI("MBComp[%s]: bandCount=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->multibandCompressor.SetBandCount(val1);
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_CROSSOVER_FREQ:
        case PARAM_SPK_MULTIBAND_COMP_CROSSOVER_FREQ: {
            VIPER_LOGI(
                "MBComp[%s]: xover[%d]=%d", param < 0x10300 ? "HP" : "SPK", val1, val2
            );
            this->multibandCompressor.SetCrossoverFrequency(val1, (float) val2);
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_THRESHOLD:
        case PARAM_SPK_MULTIBAND_COMP_BAND_THRESHOLD: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] threshold=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::THRESHOLD, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_RATIO:
        case PARAM_SPK_MULTIBAND_COMP_BAND_RATIO: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] ratio=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::RATIO, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_KNEE:
        case PARAM_SPK_MULTIBAND_COMP_BAND_KNEE: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] knee=%d", param < 0x10300 ? "HP" : "SPK", val1, val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::KNEE, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_AUTO_KNEE:
        case PARAM_SPK_MULTIBAND_COMP_BAND_AUTO_KNEE: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] autoKnee=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::AUTO_KNEE, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_GAIN:
        case PARAM_SPK_MULTIBAND_COMP_BAND_GAIN: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] gain=%d", param < 0x10300 ? "HP" : "SPK", val1, val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::GAIN, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_AUTO_GAIN:
        case PARAM_SPK_MULTIBAND_COMP_BAND_AUTO_GAIN: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] autoGain=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::AUTO_GAIN, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_ATTACK:
        case PARAM_SPK_MULTIBAND_COMP_BAND_ATTACK: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] attack=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::ATTACK, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_AUTO_ATTACK:
        case PARAM_SPK_MULTIBAND_COMP_BAND_AUTO_ATTACK: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] autoAttack=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::AUTO_ATTACK, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_RELEASE:
        case PARAM_SPK_MULTIBAND_COMP_BAND_RELEASE: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] release=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::RELEASE, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_AUTO_RELEASE:
        case PARAM_SPK_MULTIBAND_COMP_BAND_AUTO_RELEASE: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] autoRelease=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::AUTO_RELEASE, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_KNEE_MULTI:
        case PARAM_SPK_MULTIBAND_COMP_BAND_KNEE_MULTI: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] kneeMulti=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::KNEE_MULTI, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_MAX_ATTACK:
        case PARAM_SPK_MULTIBAND_COMP_BAND_MAX_ATTACK: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] maxAttack=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::MAX_ATTACK, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_MAX_RELEASE:
        case PARAM_SPK_MULTIBAND_COMP_BAND_MAX_RELEASE: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] maxRelease=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::MAX_RELEASE, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_CREST:
        case PARAM_SPK_MULTIBAND_COMP_BAND_CREST: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] crest=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::CREST, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_ADAPT:
        case PARAM_SPK_MULTIBAND_COMP_BAND_ADAPT: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] adapt=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::ADAPT, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_NO_CLIP:
        case PARAM_SPK_MULTIBAND_COMP_BAND_NO_CLIP: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] noClip=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::NO_CLIP, (float) val2 / 100.0f
            );
            break;
        }
        case PARAM_HP_MULTIBAND_COMP_BAND_ENABLE:
        case PARAM_SPK_MULTIBAND_COMP_BAND_ENABLE: {
            VIPER_LOGI(
                "MBComp[%s]: band[%d] enable=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->multibandCompressor.SetBandParameter(
                val1, FETCompressor::ENABLE, (float) val2 / 100.0f
            );
            break;
        }

        // Stereo Imager
        case PARAM_HP_STEREO_IMAGER_ENABLE:
        case PARAM_SPK_STEREO_IMAGER_ENABLE: {
            VIPER_LOGI(
                "StereoImg[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->stereoImager.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_STEREO_IMAGER_LOW_WIDTH:
        case PARAM_SPK_STEREO_IMAGER_LOW_WIDTH: {
            VIPER_LOGI(
                "StereoImg[%s]: lowWidth=%d", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->stereoImager.SetLowWidth((float) val1);
            break;
        }
        case PARAM_HP_STEREO_IMAGER_MID_WIDTH:
        case PARAM_SPK_STEREO_IMAGER_MID_WIDTH: {
            VIPER_LOGI(
                "StereoImg[%s]: midWidth=%d", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->stereoImager.SetMidWidth((float) val1);
            break;
        }
        case PARAM_HP_STEREO_IMAGER_HIGH_WIDTH:
        case PARAM_SPK_STEREO_IMAGER_HIGH_WIDTH: {
            VIPER_LOGI(
                "StereoImg[%s]: highWidth=%d", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->stereoImager.SetHighWidth((float) val1);
            break;
        }
        case PARAM_HP_STEREO_IMAGER_LOW_CROSSOVER:
        case PARAM_SPK_STEREO_IMAGER_LOW_CROSSOVER: {
            VIPER_LOGI(
                "StereoImg[%s]: lowXover=%d", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->stereoImager.SetLowCrossover((float) val1);
            break;
        }
        case PARAM_HP_STEREO_IMAGER_HIGH_CROSSOVER:
        case PARAM_SPK_STEREO_IMAGER_HIGH_CROSSOVER: {
            VIPER_LOGI(
                "StereoImg[%s]: highXover=%d", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->stereoImager.SetHighCrossover((float) val1);
            break;
        }

        // Dynamic EQ
        case PARAM_HP_DYNAMIC_EQ_ENABLE:
        case PARAM_SPK_DYNAMIC_EQ_ENABLE: {
            VIPER_LOGI(
                "DynEQ[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->dynamicEQ.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_DYNAMIC_EQ_BAND_COUNT:
        case PARAM_SPK_DYNAMIC_EQ_BAND_COUNT: {
            VIPER_LOGI("DynEQ[%s]: bandCount=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->dynamicEQ.SetBandCount(val1);
            break;
        }
        case PARAM_HP_DYNAMIC_EQ_BAND_FREQ:
        case PARAM_SPK_DYNAMIC_EQ_BAND_FREQ: {
            VIPER_LOGI(
                "DynEQ[%s]: band[%d] freq=%d", param < 0x10300 ? "HP" : "SPK", val1, val2
            );
            this->dynamicEQ.SetBandParam(val1, DynamicEQ::FREQ, (float) val2);
            break;
        }
        case PARAM_HP_DYNAMIC_EQ_BAND_Q:
        case PARAM_SPK_DYNAMIC_EQ_BAND_Q: {
            VIPER_LOGI(
                "DynEQ[%s]: band[%d] Q=%d", param < 0x10300 ? "HP" : "SPK", val1, val2
            );
            this->dynamicEQ.SetBandParam(val1, DynamicEQ::Q, (float) val2 / 100.0f);
            break;
        }
        case PARAM_HP_DYNAMIC_EQ_BAND_GAIN:
        case PARAM_SPK_DYNAMIC_EQ_BAND_GAIN: {
            VIPER_LOGI(
                "DynEQ[%s]: band[%d] gain=%d", param < 0x10300 ? "HP" : "SPK", val1, val2
            );
            this->dynamicEQ.SetBandParam(val1, DynamicEQ::GAIN, (float) val2 / 10.0f);
            break;
        }
        case PARAM_HP_DYNAMIC_EQ_BAND_THRESHOLD:
        case PARAM_SPK_DYNAMIC_EQ_BAND_THRESHOLD: {
            VIPER_LOGI(
                "DynEQ[%s]: band[%d] threshold=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->dynamicEQ.SetBandParam(
                val1, DynamicEQ::THRESHOLD, (float) val2 / 10.0f
            );
            break;
        }
        case PARAM_HP_DYNAMIC_EQ_BAND_ATTACK:
        case PARAM_SPK_DYNAMIC_EQ_BAND_ATTACK: {
            VIPER_LOGI(
                "DynEQ[%s]: band[%d] attack=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->dynamicEQ.SetBandParam(val1, DynamicEQ::ATTACK, (float) val2);
            break;
        }
        case PARAM_HP_DYNAMIC_EQ_BAND_RELEASE:
        case PARAM_SPK_DYNAMIC_EQ_BAND_RELEASE: {
            VIPER_LOGI(
                "DynEQ[%s]: band[%d] release=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->dynamicEQ.SetBandParam(val1, DynamicEQ::RELEASE, (float) val2);
            break;
        }
        case PARAM_HP_DYNAMIC_EQ_BAND_FILTER_TYPE:
        case PARAM_SPK_DYNAMIC_EQ_BAND_FILTER_TYPE: {
            VIPER_LOGI(
                "DynEQ[%s]: band[%d] filterType=%d",
                param < 0x10300 ? "HP" : "SPK",
                val1,
                val2
            );
            this->dynamicEQ.SetBandParam(val1, DynamicEQ::FILTER_TYPE, (float) val2);
            break;
        }

        // LUFS Targeting
        case PARAM_HP_LUFS_ENABLE:
        case PARAM_SPK_LUFS_ENABLE: {
            VIPER_LOGI(
                "LUFS[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->lufsTargeting.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_LUFS_TARGET:
        case PARAM_SPK_LUFS_TARGET: {
            VIPER_LOGI("LUFS[%s]: target=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->lufsTargeting.SetTargetLUFS((float) val1 / -10.0f);
            break;
        }
        case PARAM_HP_LUFS_MAX_GAIN:
        case PARAM_SPK_LUFS_MAX_GAIN: {
            VIPER_LOGI("LUFS[%s]: maxGain=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->lufsTargeting.SetMaxGain((float) val1 / 10.0f);
            break;
        }
        case PARAM_HP_LUFS_SPEED:
        case PARAM_SPK_LUFS_SPEED: {
            VIPER_LOGI("LUFS[%s]: speed=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->lufsTargeting.SetSpeed(val1);
            break;
        }

        // Psychoacoustic Bass
        case PARAM_HP_PSYCHO_BASS_ENABLE:
        case PARAM_SPK_PSYCHO_BASS_ENABLE: {
            VIPER_LOGI(
                "PsychoBass[%s]: %s", param < 0x10300 ? "HP" : "SPK", val1 ? "ON" : "OFF"
            );
            this->psychoacousticBass.SetEnable(val1 != 0);
            break;
        }
        case PARAM_HP_PSYCHO_BASS_CUTOFF:
        case PARAM_SPK_PSYCHO_BASS_CUTOFF: {
            VIPER_LOGI("PsychoBass[%s]: cutoff=%d", param < 0x10300 ? "HP" : "SPK", val1);
            this->psychoacousticBass.SetCutoff((uint32_t) val1);
            break;
        }
        case PARAM_HP_PSYCHO_BASS_INTENSITY:
        case PARAM_SPK_PSYCHO_BASS_INTENSITY: {
            VIPER_LOGI(
                "PsychoBass[%s]: intensity=%d", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->psychoacousticBass.SetIntensity((uint32_t) val1);
            break;
        }
        case PARAM_HP_PSYCHO_BASS_HARMONIC_ORDER:
        case PARAM_SPK_PSYCHO_BASS_HARMONIC_ORDER: {
            VIPER_LOGI(
                "PsychoBass[%s]: harmonicOrder=%d", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->psychoacousticBass.SetHarmonicOrder((uint32_t) val1);
            break;
        }
        case PARAM_HP_PSYCHO_BASS_ORIGINAL_LEVEL:
        case PARAM_SPK_PSYCHO_BASS_ORIGINAL_LEVEL: {
            VIPER_LOGI(
                "PsychoBass[%s]: originalLevel=%d", param < 0x10300 ? "HP" : "SPK", val1
            );
            this->psychoacousticBass.SetOriginalBassLevel((uint32_t) val1);
            break;
        }

        // Speaker Correction
        case PARAM_SPK_SPEAKER_CORRECTION_ENABLE: {
            VIPER_LOGI("SpkCorr: %s", val1 ? "ON" : "OFF");
            this->speakerCorrection.SetEnable(val1 != 0);
            break;
        }

        default: {
            VIPER_LOGI("Unknown param: 0x%X val1=%d val2=%d", param, val1, val2);
            break;
        }
    }
}

void ViPER::requestEffectsReset() {
    this->pendingEffectsReset.store(true, std::memory_order_release);
}

void ViPER::resetAllEffects() {
    this->adaptiveBuffer.FlushBuffer();

    this->waveBuffer.Reset();

    this->convolver.SetSamplingRate(this->samplingRate);
    this->convolver.Reset();

    this->arbEqConvolver.SetSamplingRate(this->samplingRate);
    this->arbEqConvolver.Reset();

    this->vhe.SetSamplingRate(this->samplingRate);
    this->vhe.Reset();

    this->viperDdc.SetSamplingRate(this->samplingRate);
    this->viperDdc.Reset();

    this->spectrumExtend.SetSamplingRate(this->samplingRate);
    this->spectrumExtend.Reset();

    this->parametricEQ.SetSamplingRate(this->samplingRate);
    this->parametricEQ.Reset();

    this->dynamicEQ.SetSamplingRate(this->samplingRate);
    this->dynamicEQ.Reset();

    this->colorfulMusic.SetSamplingRate(this->samplingRate);
    this->colorfulMusic.Reset();

    this->stereoImager.SetSamplingRate(this->samplingRate);
    this->stereoImager.Reset();

    this->reverberation.SetSamplingRate(this->samplingRate);
    this->reverberation.Reset();

    this->playbackGain.SetSamplingRate(this->samplingRate);
    this->playbackGain.Reset();

    this->lufsTargeting.SetSamplingRate(this->samplingRate);
    this->lufsTargeting.Reset();

    this->fetCompressor.SetSamplingRate(this->samplingRate);
    this->fetCompressor.Reset();

    this->multibandCompressor.SetSamplingRate(this->samplingRate);
    this->multibandCompressor.Reset();

    this->dynamicSystem.SetSamplingRate(this->samplingRate);
    this->dynamicSystem.Reset();

    this->viperBass.SetSamplingRate(this->samplingRate);
    this->viperBass.Reset();

    this->viperBassMono.SetSamplingRate(this->samplingRate);
    this->viperBassMono.Reset();

    this->psychoacousticBass.SetSamplingRate(this->samplingRate);
    this->psychoacousticBass.Reset();

    this->viperClarity.SetSamplingRate(this->samplingRate);
    this->viperClarity.Reset();

    this->diffSurround.SetSamplingRate(this->samplingRate);
    this->diffSurround.Reset();

    this->cure.SetSamplingRate(this->samplingRate);
    this->cure.Reset();

    this->bs2b.SetSamplingRate(this->samplingRate);
    this->bs2b.Reset();

    this->bassMono.SetSamplingRate(this->samplingRate);
    this->bassMono.Reset();

    this->fletcherMunson.SetSamplingRate(this->samplingRate);
    this->fletcherMunson.Reset();

    this->signalGenerator.SetSamplingRate(this->samplingRate);
    this->signalGenerator.Reset();

    this->tubeSimulator.SetSamplingRate(this->samplingRate);
    this->tubeSimulator.Reset();

    this->analogX.SetSamplingRate(this->samplingRate);
    this->analogX.Reset();

    this->speakerCorrection.SetSamplingRate(this->samplingRate);
    this->speakerCorrection.Reset();

    for (auto &softwareLimiter : softwareLimiters) {
        softwareLimiter.SetSamplingRate(this->samplingRate);
        softwareLimiter.Reset();
    }

    ConfigureMeterFilters();
    ResetMeterState();
}

void ViPER::SetSamplingRate(uint32_t rate) {
    if (rate >= 8000u && this->samplingRate.load(std::memory_order_acquire) != rate) {
        this->samplingRate.store(rate, std::memory_order_release);
        ConfigureMeterFilters();
        ResetMeterState();
    }
}

bool ViPER::LoadConvolverKernelDirect(
    const float *samples, uint32_t frameCount, uint32_t channels, uint32_t crc
) {
    return this->convolver.LoadKernelDirect(samples, frameCount, channels, crc);
}

bool ViPER::LoadConvolverKernelDirectDouble(
    const double *samples, uint32_t frameCount, uint32_t channels, uint32_t crc
) {
    return this->convolver.LoadKernelDirectDouble(samples, frameCount, channels, crc);
}

void ViPER::UnloadConvolverKernel() {
    this->convolver.UnloadKernel();
}

void ViPER::SetConvolverGainDb(float gainDb) {
    this->convolver.SetGainDb(gainDb);
}

bool ViPER::LoadArbEqConfig(const std::string &eqStr, bool linearPhase) {
    if (eqStr.empty()) {
        this->arbEqConvolver.UnloadKernel();
        return true;
    }
    const uint32_t sr = this->samplingRate.load(std::memory_order_acquire);
    std::vector<double> ir =
        ArbEqWrapper::GenerateIRDouble(eqStr, static_cast<double>(sr), linearPhase);
    if (ir.empty()) {
        VIPER_LOGW("ArbEq: GenerateIRDouble produced empty kernel");
        return false;
    }
    return this->arbEqConvolver.LoadKernelDirectDouble(
        ir.data(), static_cast<uint32_t>(ir.size()), 1, 0
    );
}

bool ViPER::LoadLiveprogScript(const std::string &script, LiveprogCompileReport *outReport) {
    if (script.empty()) {
        this->liveprog.reset();
        if (outReport) {
            *outReport = LiveprogCompileReport{};
            outReport->consoleOutput = "Liveprog script unloaded.";
        }
        return true;
    }
    const uint32_t sr = this->samplingRate.load(std::memory_order_acquire);
    return this->liveprog.loadScript(script, static_cast<int>(sr), outReport);
}

void ViPER::LoadDdcCoeffs(uint32_t floatCountPerSR, const float *c441, const float *c48) {
    this->viperDdc.SetCoeffs(
        floatCountPerSR, const_cast<float *>(c441), const_cast<float *>(c48)
    );
}

void ViPER::ConfigureMeterFilters() {
    const uint32_t curSr = this->samplingRate.load(std::memory_order_acquire);
    const uint32_t sr = (curSr >= 8000u) ? curSr : 48000u;

    // Exact bilinear ITU-R BS.1770-4 K-weighting for arbitrary Fs (8..768 kHz)
    KWeighting::Configure(
        sr, this->meterK1L, this->meterK1R, this->meterK2L, this->meterK2R
    );
    KWeighting::Configure(
        sr, this->preMeterK1L, this->preMeterK1R, this->preMeterK2L, this->preMeterK2R
    );

    // 3-band Linkwitz-Riley 4th-order crossover (250 Hz & 2500 Hz, Q = 0.7071)
    constexpr float kQ = 0.70710678f;
    this->xoverLoLp1L.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->xoverLoLp2L.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->xoverLoLp1R.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->xoverLoLp2R.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 250.0f, sr, kQ, false);

    this->xoverLoHp1L.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->xoverLoHp2L.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->xoverLoHp1R.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->xoverLoHp2R.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 250.0f, sr, kQ, false);

    this->xoverHiLp1L.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->xoverHiLp2L.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->xoverHiLp1R.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->xoverHiLp2R.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 2500.0f, sr, kQ, false);

    this->xoverHiHp1L.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->xoverHiHp2L.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->xoverHiHp1R.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->xoverHiHp2R.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 2500.0f, sr, kQ, false);

    // Dedicated LR4 studio band-solo monitor filters (250 Hz / 2500 Hz)
    this->monLoLp1L.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->monLoLp2L.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->monLoLp1R.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->monLoLp2R.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 250.0f, sr, kQ, false);

    this->monLoHp1L.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->monLoHp2L.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->monLoHp1R.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 250.0f, sr, kQ, false);
    this->monLoHp2R.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 250.0f, sr, kQ, false);

    this->monHiLp1L.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->monHiLp2L.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->monHiLp1R.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->monHiLp2R.RefreshFilter(MultiBiquad::LOW_PASS, 0.0f, 2500.0f, sr, kQ, false);

    this->monHiHp1L.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->monHiHp2L.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->monHiHp1R.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 2500.0f, sr, kQ, false);
    this->monHiHp2R.RefreshFilter(MultiBiquad::HIGH_PASS, 0.0f, 2500.0f, sr, kQ, false);
}

void ViPER::ResetMeterState() {
    this->peakEnvInL = this->peakEnvInR = 0.0f;
    this->peakEnvOutL = this->peakEnvOutR = 0.0f;
    this->rmsSqL = this->rmsSqR = 0.0;
    this->vuSqL = this->vuSqR = 0.0;
    this->lufsMomPower = this->lufsShortPower = 1e-12;
    this->preLufsMomPower = 1e-12;
    this->loudnessMatchGainDb = 0.0f;
    this->cachedPreFxBands.fill(0.0f);
    this->stagePeakDb.fill(-96.0f);
    this->preVisualizer.reset();
    for (int i = 0; i < 4; ++i) {
        this->corrDot[i] = this->corrSqL[i] = this->corrSqR[i] = 0.0;
    }
    for (int i = 0; i < 3; ++i) {
        this->bandEnergy[i] = 0.0;
    }
    this->stereoRingL.fill(0.0f);
    this->stereoRingR.fill(0.0f);
    this->stereoRingPos = 0;
    this->stereoLowRingL.fill(0.0f);
    this->stereoLowRingR.fill(0.0f);
    this->stereoMidRingL.fill(0.0f);
    this->stereoMidRingR.fill(0.0f);
    this->stereoHighRingL.fill(0.0f);
    this->stereoHighRingR.fill(0.0f);
    this->stereoBandRingPos = 0;
    this->stereoDecimCounter = 0;
    this->cachedMidBands.fill(0.0f);
    this->cachedSideBands.fill(0.0f);
    this->cachedPreFxBands.fill(0.0f);
    this->pendingProcessStatsReady = false;
    this->pendingStatsOwner = false;
    this->pendingBlockFrames = 0;
    this->pendingDspCpuUs = 0;
    this->pendingVizCpuUs = 0;
    this->pendingGuiActive = false;
    this->visualizerL.reset();
    this->visualizerR.reset();
    this->preVisualizer.reset();
}

void ViPER::SetVisualizerFftSize(uint32_t fftSize) {
    if (fftSize < 1024 || fftSize > 65536) return;
    this->visualizerL.setFftSize(static_cast<int>(fftSize));
    this->visualizerR.setFftSize(static_cast<int>(fftSize));
    this->preVisualizer.setFftSize(static_cast<int>(fftSize));
}

void ViPER::SetMonitorMode(uint32_t mode) {
    this->monitorMode.store(mode <= 10u ? mode : 0u, std::memory_order_relaxed);
}

void ViPER::SetTruePeakLimiterMode(bool enabled) {
    this->softwareLimiters[0].SetTruePeakMode(enabled);
}

void ViPER::SetOutputDitherMode(uint32_t mode) {
    this->softwareLimiters[0].SetDitherMode(mode);
}

void ViPER::SetLoudnessMatchBypass(bool enabled, bool dryActive) {
    this->loudnessMatchEnabled.store(enabled, std::memory_order_relaxed);
    this->dryBypassActive.store(dryActive, std::memory_order_relaxed);
}

void ViPER::SetFletcherMunson(bool enabled, uint32_t volumePct, uint32_t strengthPct) {
    this->fletcherMunson.SetEnable(enabled);
    this->fletcherMunson.SetVolumePercent(volumePct);
    this->fletcherMunson.SetStrength(strengthPct);
}

void ViPER::SetBassMono(bool enabled, uint32_t cutoffHz) {
    this->bassMono.SetEnable(enabled);
    this->bassMono.SetCutoffHz(cutoffHz);
}

void ViPER::SetDspChainOrder(const uint8_t order[8]) {
    // Validate permutation of 0..7 so no DSP stage is ever dropped or run twice!
    bool seen[8] = {};
    for (int i = 0; i < 8; ++i) {
        if (order[i] >= 8u || seen[order[i]]) {
            this->dspChainOrder = {0, 1, 2, 3, 4, 5, 6, 7};
            return;
        }
        seen[order[i]] = true;
    }
    for (int i = 0; i < 8; ++i) {
        this->dspChainOrder[i] = order[i];
    }
}

void ViPER::SetEqSoloBandIndex(int32_t bandIndex) {
    this->eqSoloBandIndex.store((bandIndex >= 0 && bandIndex < 10) ? bandIndex : -1, std::memory_order_relaxed);
}

void ViPER::SetSignalGenerator(uint32_t mode, float freqHz, float levelDb, bool replaceAudio) {
    this->signalGenerator.SetConfig(mode, freqHz, levelDb, replaceAudio);
}
