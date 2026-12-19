#pragma once

#include <cstdint>

class FETCompressor {
public:
    enum Parameter {
        ENABLE = 0,
        THRESHOLD,
        RATIO,
        KNEE,
        AUTO_KNEE,
        GAIN,
        AUTO_GAIN,
        ATTACK,
        AUTO_ATTACK,
        RELEASE,
        AUTO_RELEASE,
        KNEE_MULTI,
        MAX_ATTACK,
        MAX_RELEASE,
        CREST,
        ADAPT,
        NO_CLIP
    };

    FETCompressor();

    float GetMeter(int param_1);
    float GetParameter(FETCompressor::Parameter parameter);
    float GetParameterDefault(FETCompressor::Parameter parameter);
    void Process(double *samples, uint32_t size);
    double ProcessSidechain(double in);
    void Reset();
    void SetParameter(FETCompressor::Parameter parameter, float value);
    void SetSamplingRate(uint32_t samplingRate);

private:
    uint32_t samplingRate;
    float parameters[17];
    double smoothingCoeff;
    bool enable;
    bool autoKnee;
    bool autoGain;
    bool autoAttack;
    bool autoRelease;
    double releaseSmoothGR;
    double attackSmoothGR;
    double adaptiveGainState;
    double smoothedThreshold;
    double threshold;
    double knee;
    double smoothedGain;
    double gain;
    double ratio;
    double runningPeak;
    double runningRMS;
    double attack1;
    double attack2;
    double release1;
    double release2;
    double kneeMulti;
    double maxAttack;
    double maxRelease;
    double crest1;
    double crest2;
    double adapt1;
    double adapt2;
    bool noClip;
};
