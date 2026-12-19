#pragma once

#include "../utils/CRevModel.h"
#include <cstdint>

class Reverberation {
public:
    Reverberation();

    void Process(double *buffer, uint32_t size);
    void Reset();
    void SetDamp(float value);
    void SetDry(float value);
    void SetEnable(bool enable);
    void SetRoomSize(float value);
    void SetSamplingRate(uint32_t samplingRate);
    void SetWet(float value);
    void SetWidth(float value);

private:
    CRevModel model;
    bool enable;
};
