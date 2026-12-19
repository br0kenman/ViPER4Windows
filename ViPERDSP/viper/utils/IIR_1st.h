#pragma once

#include <cstdint>

class IIR_1st {
public:
    IIR_1st();

    void Mute();
    void SetCoefficients(double b0, double b1, double a1);
    void setHPF_A(float frequency, uint32_t samplingRate);
    void setHPF_BW(float frequency, uint32_t samplingRate);
    void setHPF_C(float frequency, uint32_t samplingRate);
    void setHPFwLPS_A(float frequency, uint32_t samplingRate);
    void setHSF_A(float f1, float f2, uint32_t samplingRate);
    void setLPF_A(float frequency, uint32_t samplingRate);
    void setLPF_BW(float frequency, uint32_t samplingRate);
    void setLPF_C(float frequency, uint32_t samplingRate);
    void setLSF_A(float f1, float f2, uint32_t samplingRate);
    void setPole(double a1);
    void setPoleHPF(float frequency, uint32_t samplingRate);
    void setPoleLPF(float frequency, uint32_t samplingRate);
    void setZero(double b1);
    void setZeroHPF(float frequency, uint32_t samplingRate);
    void setZeroLPF(float frequency, uint32_t samplingRate);

    double b0, b1, a1;
    double prevSample;
};

inline double do_filter(IIR_1st *filter, double sample) {
    const double hist = sample * filter->b1;
    sample = filter->prevSample + sample * filter->b0;
    filter->prevSample = sample * filter->a1 + hist;
    return sample;
}
