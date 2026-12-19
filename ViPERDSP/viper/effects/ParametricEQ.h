#pragma once

#include "../utils/DoubleFft.h"
#include "../utils/MultiBiquad.h"
#include <array>
#include <cstdint>
#include <vector>

class ParametricEQ {
public:
    static constexpr uint32_t MAX_BANDS = 10;
    static constexpr uint32_t MAX_STAGES = 4; // Up to 48 dB/oct (8th-order cascade)

    static constexpr uint32_t TYPE_TILT_SHELF = 8;

    enum ChannelMode : uint32_t {
        CH_STEREO = 0,
        CH_MID = 1,
        CH_SIDE = 2,
        CH_LEFT = 3,
        CH_RIGHT = 4,
    };

    enum PhaseMode : uint32_t {
        PHASE_ZERO_LATENCY = 0, // Classic Minimum-Phase IIR (0 latency)
        PHASE_NATURAL_2X = 1,   // 2x Oversampled Natural-Phase (zero Nyquist cramping!)
        PHASE_LINEAR_FIR = 2,   // Zero-Phase Symmetric 64-bit Linear-Phase FIR (1024-tap OLA)
    };

    enum SlopeMode : uint8_t {
        SLOPE_12DB = 0, // 2nd-order (1 biquad) — default
        SLOPE_6DB  = 1, // 1st-order gentle 6 dB/oct
        SLOPE_24DB = 2, // 4th-order Butterworth/LR4 (2 cascaded biquads)
        SLOPE_36DB = 3, // 6th-order Butterworth (3 cascaded biquads)
        SLOPE_48DB = 4, // 8th-order brickwall (4 cascaded biquads)
    };

    struct BandConfig {
        MultiBiquad::FilterType type;
        uint32_t typeCode; // 0..7 MultiBiquad, 8 = Baxandall Tilt Shelf
        float frequency;
        float q;
        float gain;
        ChannelMode channelMode;
        bool enabled;
        uint8_t slope;     // SlopeMode (0..4)
        uint8_t stageCount;
    };

    ParametricEQ();
    ~ParametricEQ();

    void Process(double *samples, uint32_t size);
    void Reset();
    void SetEnable(bool enable);
    void SetSamplingRate(uint32_t samplingRate);
    void SetBandCount(uint32_t count);
    void SetBand(uint32_t band, MultiBiquad::FilterType type, float frequency, float q, float gain);
    void SetBandTypeCode(uint32_t band, uint32_t typeCode, float frequency, float q, float gain);
    void SetBandChannelMode(uint32_t band, uint32_t mode);
    void SetBandEnabled(uint32_t band, bool enabled);
    void SetBandSlope(uint32_t band, uint8_t slope);
    void SetPhaseMode(uint32_t mode);
    void SetProMasteringOptions(int32_t gainScalePct, bool autoGainEnabled, bool invertCurve);
    void BeginBatchUpdate();
    void EndBatchUpdate();

    bool GetBandConfig(uint32_t band, BandConfig &outConfig) const;
    uint32_t GetBandCount() const { return bandCount; }
    PhaseMode GetPhaseMode() const { return phaseMode; }
    float GetAutoGainDb() const { return static_cast<float>(autoGainDb); }

private:
    void RefreshBand(uint32_t band);
    void RefreshAllBands();
    void RecomputeAutoGain();
    void ProcessMinimumPhase(double *samples, uint32_t size);
    void ProcessNaturalPhase2x(double *samples, uint32_t size);
    void ProcessLinearPhaseFir(double *samples, uint32_t size);
    void MarkFirDirtyAndRebuildIfActive();
    void RebuildLinearPhaseKernels();

    bool enable;
    uint32_t samplingRate;
    uint32_t bandCount;
    PhaseMode phaseMode;
    int32_t gainScalePct;
    bool autoGainEnabled;
    bool invertCurve;
    double autoGainDb;
    double autoGainTargetLinear;
    double autoGainCurrentLinear;

    std::array<BandConfig, MAX_BANDS> configs;
    std::array<std::array<MultiBiquad, MAX_STAGES>, MAX_BANDS> biquadsL;
    std::array<std::array<MultiBiquad, MAX_STAGES>, MAX_BANDS> biquadsR;
    // 2x oversampled biquad bank for Natural-Phase mode (eliminates Nyquist cramping!)
    std::array<std::array<MultiBiquad, MAX_STAGES>, MAX_BANDS> biquads2xL;
    std::array<std::array<MultiBiquad, MAX_STAGES>, MAX_BANDS> biquads2xR;
    // Half-band 2x upsample/downsample anti-imaging/anti-aliasing filter states
    std::array<double, 15> upHistL{}, upHistR{};
    std::array<double, 15> dnHistL{}, dnHistR{};

    // 64-bit Linear-Phase FIR (1024-tap symmetric zero-phase, 2048-pt DoubleFft OLA)
    // Uses a fused 2x2 frequency-domain matrix [H_LL, H_LR; H_RL, H_RR] so Mid/Side
    // linear-phase bands run with exact overlap-add, half the FFTs, and zero RT allocs.
    static constexpr uint32_t kFirTaps = 1024u;
    static constexpr uint32_t kFftSize = 2048u;
    static constexpr uint32_t kFreqBins = (kFftSize >> 1) + 1u; // 1025
    static constexpr uint32_t kOutQueueSize = 2048u;

    bool firDirty;
    bool batchUpdating = false;
    bool firHasCrossTerms;
    DoubleFft firFft;

    // Preallocated planar 64-bit spectra for the 2x2 linear-phase kernel matrix
    std::array<double, kFreqBins> firSpecLLRe{}, firSpecLLIm{};
    std::array<double, kFreqBins> firSpecLRRe{}, firSpecLRIm{};
    std::array<double, kFreqBins> firSpecRLRe{}, firSpecRLIm{};
    std::array<double, kFreqBins> firSpecRRRe{}, firSpecRRIm{};

    // Preallocated RT scratch & OLA buffers (zero malloc in ProcessLinearPhaseFir)
    std::array<double, kFftSize> firTimeScratch{};
    std::array<double, kFftSize> firOutLScratch{};
    std::array<double, kFftSize> firOutRScratch{};
    std::array<double, kFreqBins> firInSpecLRe{}, firInSpecLIm{};
    std::array<double, kFreqBins> firInSpecRRe{}, firInSpecRIm{};
    std::array<double, kFreqBins> firAccLRe{}, firAccLIm{};
    std::array<double, kFreqBins> firAccRRe{}, firAccRIm{};

    std::array<double, kFirTaps> firInRingL{}, firInRingR{};
    std::array<double, kFirTaps> firOverlapL{}, firOverlapR{};
    std::array<double, kOutQueueSize> firOutQueueL{}, firOutQueueR{};
    uint32_t firInPos;
    uint32_t firOutReadPos;
    uint32_t firOutCount;
};
