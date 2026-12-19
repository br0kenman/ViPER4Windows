#pragma once

#include <cstdint>

class MultiBiquad {
public:
    enum FilterType {
        LOW_PASS,
        HIGH_PASS,
        BAND_PASS,
        BAND_STOP,
        ALL_PASS,
        PEAK,
        LOW_SHELF,
        HIGH_SHELF,
        LOW_PASS_6DB,
        HIGH_PASS_6DB
    };

    MultiBiquad();

    void Reset();
    void ClearState();
    void SanitizeState();
    double ProcessSample(double sample);
    void RefreshFilter(
        FilterType type,
        float gainAmp,
        float frequency,
        uint32_t samplingRate,
        float qFactor,
        bool param_7
    );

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
