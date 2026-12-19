#pragma once

#include "CAllpassFilter.h"
#include "CCombFilter.h"
#include <cstdint>
#include <vector>

class CRevModel {
public:
    CRevModel();
    ~CRevModel();

    void Mute();
    void ProcessReplace(double *bufL, double *bufR, uint32_t size);
    void UpdateCoeffs();
    void Reset();
    void SetSamplingRate(uint32_t samplingRate);
    uint32_t GetSamplingRate() const { return samplingRate; }
    void SetRoomSize(float roomSize);
    void SetDamp(float damp);
    void SetWet(float wet);
    void SetDry(float dry);
    void SetWidth(float width);
    void SetMode(float mode);
    float GetRoomSize();
    float GetDamp();
    float GetWet();
    float GetDry();
    float GetWidth();
    float GetMode();

private:
    void RebuildBuffers();

    uint32_t samplingRate;
    double gain;
    double roomSize;
    double internalRoomSize;
    double damp;
    double internalDamp;
    double wet;
    double wet1;
    double wet2;
    double dry;
    double width;
    double mode;

    CCombFilter combL[8];
    CCombFilter combR[8];

    CAllpassFilter allpassL[4];
    CAllpassFilter allpassR[4];

    std::vector<double> bufferPool;
    double *buffers[24];
};
