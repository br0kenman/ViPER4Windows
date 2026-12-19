#pragma once

#include "../utils/MultiBiquad.h"
#include <cstdint>

/// Feature #4: ISO 226:2003 Fletcher-Munson Adaptive Equal-Loudness Contour.
/// Automatically compensates psychoacoustic low-bass and high-air hearing loss
/// as Windows System Volume drops below reference listening level (80%).
class FletcherMunson {
public:
    FletcherMunson();

    void Process(double *samples, uint32_t size);
    void Reset();
    void SetEnable(bool enable);
    void SetSamplingRate(uint32_t samplingRate);
    void SetVolumePercent(uint32_t volumePct); // 0..100
    void SetStrength(uint32_t strengthPct);    // 0..100

    float GetCurrentBassBoostDb() const { return currentBassDb; }
    float GetCurrentTrebleBoostDb() const { return currentTrebleDb; }

private:
    void RefreshFilters();

    bool enable;
    uint32_t samplingRate;
    uint32_t volumePct;
    uint32_t strengthPct;
    float currentBassDb;
    float currentTrebleDb;
    float currentMidDipDb;

    MultiBiquad lowShelfL, lowShelfR;
    MultiBiquad highShelfL, highShelfR;
    MultiBiquad midDipL, midDipR;
};
