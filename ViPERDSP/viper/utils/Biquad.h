#pragma once

#include <cstdint>

// Iscle: Verified with the latest version at 13/12/2022

class Biquad {
public:
    Biquad();

    double ProcessSample(double sample);
    void Reset();
    void SetBandPassParameter(double frequency, uint32_t samplingRate, double qFactor);
    void SetCoeffs(double a0, double a1, double a2, double b0, double b1, double b2);
    void SetHighPassParameter(
        double frequency,
        uint32_t samplingRate,
        double dbGain,
        double qFactor,
        double param_6
    );
    void SetLowPassParameter(double frequency, uint32_t samplingRate, double qFactor);

private:
    double x1;
    double x2;
    double y1;
    double y2;
    double a1;
    double a2;
    double b0;
    double b1;
    double b2;
};
