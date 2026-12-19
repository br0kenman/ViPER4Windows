#pragma once

#include "FIR.h"
#include "WaveBuffer.h"
#include <cstdint>

class Polyphase {
public:
    Polyphase(int param_1);

    uint32_t GetLatency();
    uint32_t Process(double *samples, uint32_t size);
    void Reset();
    void SetSamplingRate(uint32_t samplingRate);

private:
    FIR fir1;
    FIR fir2;
    WaveBuffer waveBuffer1;
    WaveBuffer waveBuffer2;
    double buffer[0x7e0];
    uint32_t samplingRate;
};
