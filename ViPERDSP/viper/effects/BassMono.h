#pragma once

#include "../utils/MultiBiquad.h"
#include <cstdint>

/// Feature #5b: Studio Utility "Bass Mono < X Hz" Phase-Coherent LR4 Crossover.
/// Sums all sub-bass below `cutoffHz` (40..300 Hz) cleanly to pure mono while
/// preserving full stereo width above `cutoffHz` with 0.00 dB flat magnitude sum.
class BassMono {
public:
    BassMono();

    void Process(double *samples, uint32_t size);
    void Reset();
    void SetEnable(bool enable);
    void SetSamplingRate(uint32_t samplingRate);
    void SetCutoffHz(uint32_t cutoffHz);

private:
    void RefreshFilters();

    bool enable;
    uint32_t samplingRate;
    uint32_t cutoffHz;

    // 4th-order Linkwitz-Riley (two cascaded 2nd-order Butterworth Q=0.7071)
    MultiBiquad lp1L, lp2L, lp1R, lp2R;
    MultiBiquad hp1L, hp2L, hp1R, hp2R;
};
