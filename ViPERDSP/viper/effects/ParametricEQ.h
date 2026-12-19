#pragma once

#include "../utils/MultiBiquad.h"
#include "../utils/pffft.h"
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
        PHASE_LINEAR_FIR = 2,   // Zero-Phase Symmetric Linear-Phase FIR (1024-tap OLA)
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

    void Process(float *samples, uint32_t size);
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

    bool GetBandConfig(uint32_t band, BandConfig &outConfig) const;
    uint32_t GetBandCount() const { return bandCount; }
    PhaseMode GetPhaseMode() const { return phaseMode; }
    float GetAutoGainDb() const { return autoGainDb; }

private:
    void RefreshBand(uint32_t band);
    void RefreshAllBands();
    void RecomputeAutoGain();
    void ProcessMinimumPhase(float *samples, uint32_t size);
    void ProcessNaturalPhase2x(float *samples, uint32_t size);
    void ProcessLinearPhaseFir(float *samples, uint32_t size);
    void RebuildLinearPhaseKernels();

    bool enable;
    uint32_t samplingRate;
    uint32_t bandCount;
    PhaseMode phaseMode;
    int32_t gainScalePct;
    bool autoGainEnabled;
    bool invertCurve;
    float autoGainDb;
    float autoGainTargetLinear;
    float autoGainCurrentLinear;

    std::array<BandConfig, MAX_BANDS> configs;
    std::array<std::array<MultiBiquad, MAX_STAGES>, MAX_BANDS> biquadsL;
    std::array<std::array<MultiBiquad, MAX_STAGES>, MAX_BANDS> biquadsR;
    // 2x oversampled biquad bank for Natural-Phase mode (eliminates Nyquist cramping!)
    std::array<std::array<MultiBiquad, MAX_STAGES>, MAX_BANDS> biquads2xL;
    std::array<std::array<MultiBiquad, MAX_STAGES>, MAX_BANDS> biquads2xR;
    // Half-band 2x upsample/downsample anti-imaging/anti-aliasing filter states
    std::array<double, 15> upHistL{}, upHistR{};
    std::array<double, 15> dnHistL{}, dnHistR{};

    // Linear-Phase FIR (1024-tap symmetric zero-phase kernel, 2048-pt FFT overlap-add)
    static constexpr uint32_t kFirTaps = 1024;
    static constexpr uint32_t kFftSize = 2048;
    bool firDirty;
    PFFFT_Setup *firFftSetup;
    float *firBufA;
    float *firBufB;
    float *firWork;
    std::vector<float> firKernelSpecL;
    std::vector<float> firKernelSpecR;
    std::vector<float> firKernelSpecMid;
    std::vector<float> firKernelSpecSide;
    bool firHasMidSide;
    std::vector<float> firInRingL, firInRingR;
    std::vector<float> firOverlapL, firOverlapR;
    std::vector<float> firOutQueueL, firOutQueueR;
    uint32_t firInPos;
    uint32_t firOutReadPos;
    uint32_t firOutCount;
};
