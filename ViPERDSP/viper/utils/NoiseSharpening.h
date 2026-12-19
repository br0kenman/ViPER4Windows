#pragma once

#include "IIR_1st.h"

class NoiseSharpening {
public:
    NoiseSharpening();

    void Process(double *buffer, uint32_t size);
    void Reset();
    void SetGain(float gain);
    void SetSamplingRate(uint32_t samplingRate);

    IIR_1st filters[2];
    double in[2];
    uint32_t samplingRate;
    double gain;
};
