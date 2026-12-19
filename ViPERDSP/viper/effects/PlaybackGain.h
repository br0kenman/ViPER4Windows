#pragma once

#include "../utils/Biquad.h"
#include <cstdint>

class PlaybackGain {
public:
    PlaybackGain();

    double AnalyseWave(double *samples, uint32_t size);
    void Process(double *samples, uint32_t size);
    void Reset();
    void SetEnable(bool enable);
    void SetMaxGainFactor(float maxGainFactor);
    void SetRatio(float ratio);
    void SetSamplingRate(uint32_t samplingRate);
    void SetVolume(float volume);

private:
    float ratio2;
    float logCoeff;
    uint32_t rampProgress;
    uint32_t rampFrames;
    float ratio1;
    float volume;
    float maxGainFactor;
    double currentGainL;
    double currentGainR;
    Biquad biquad1;
    Biquad biquad2;
    uint32_t samplingRate;
    bool enable;
};
