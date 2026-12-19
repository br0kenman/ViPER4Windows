#pragma once

#include <cstdint>

typedef struct {
    double lower_angle;
    double upper_angle;

    double in[3];
    double x[4];
    double y[4];
} channel;

class PolesFilter {
public:
    PolesFilter();

    void Reset();

    void UpdateCoeff();

    void DoFilterLeft(double sample, double *out1, double *out2, double *out3);

    void DoFilterRight(double sample, double *out1, double *out2, double *out3);

    void SetPassFilter(uint32_t lower_freq, uint32_t upper_freq);

    void SetSamplingRate(uint32_t samplingRate);

    channel channels[2];
    uint32_t lower_freq;
    uint32_t upper_freq;
    uint32_t samplingRate;
};
