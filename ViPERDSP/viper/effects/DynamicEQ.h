#pragma once

#include "../utils/MultiBiquad.h"
#include <array>
#include <cstdint>

class DynamicEQ {
public:
    static constexpr uint32_t MAX_BANDS = 8;

    enum ParamType {
        FREQ,
        Q,
        GAIN,
        THRESHOLD,
        ATTACK,
        RELEASE,
        FILTER_TYPE
    };

    // Dynamic filter modes exposed to the GUI (0/1/2 backward-compatible):
    // 0: Peak (Bell)         - dynamic gain modulation
    // 1: Low Shelf           - dynamic low-shelf gain modulation
    // 2: High Shelf          - dynamic high-shelf gain modulation
    // 3: Low Pass            - dynamic wet/dry HF damping above threshold
    // 4: High Pass           - dynamic wet/dry sub-bass tightening above threshold
    // 5: Band Pass           - dynamic band emphasis/isolation
    // 6: Notch (Band Stop)   - dynamic resonance suppressor / de-esser
    // 7: Tilt Shelf          - dynamic warm/bright dual-shelf spectral tilt
    enum DynFilterType {
        DYN_PEAK = 0,
        DYN_LOW_SHELF = 1,
        DYN_HIGH_SHELF = 2,
        DYN_LOW_PASS = 3,
        DYN_HIGH_PASS = 4,
        DYN_BAND_PASS = 5,
        DYN_NOTCH = 6,
        DYN_TILT_SHELF = 7,
        DYN_FILTER_COUNT = 8
    };

    DynamicEQ();

    void Process(double *samples, uint32_t size);
    void Reset();
    void SetEnable(bool enable);
    void SetSamplingRate(uint32_t samplingRate);
    void SetBandCount(uint32_t count);
    void SetBandParam(uint32_t band, int paramType, float value);

private:
    struct BandParam {
        float frequency;
        float q;
        float targetGainDb;
        float thresholdDb;
        float attackMs;
        float releaseMs;
        DynFilterType filterType;
    };

    struct BandState {
        double envelopeL;
        double envelopeR;
        double smoothedGainDb;
        double smoothedRatio;
        float lastAppliedGainDb;
        double attackCoeff;
        double releaseCoeff;
    };

    void RecalcAttackRelease(uint32_t band);
    void ConfigureSidechainFilter(uint32_t band);
    void ConfigureApplicationFilter(uint32_t band, float gainDb);

    bool enable;
    uint32_t samplingRate;
    uint32_t bandCount;

    std::array<BandParam, MAX_BANDS> params;
    std::array<BandState, MAX_BANDS> state;

    // Per-band sidechain detector filters so bass energy doesn't falsely trigger
    // high-frequency dynamic bands.
    std::array<MultiBiquad, MAX_BANDS> sidechainL;
    std::array<MultiBiquad, MAX_BANDS> sidechainR;

    // Primary audio application filters + secondary high-shelf for Tilt Shelf.
    std::array<MultiBiquad, MAX_BANDS> applyL;
    std::array<MultiBiquad, MAX_BANDS> applyR;
    std::array<MultiBiquad, MAX_BANDS> tiltHiL;
    std::array<MultiBiquad, MAX_BANDS> tiltHiR;
};
