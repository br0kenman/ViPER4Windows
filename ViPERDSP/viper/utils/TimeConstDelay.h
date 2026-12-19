#pragma once

#include <cstdint>
#include <vector>

class TimeConstDelay {
public:
    TimeConstDelay();

    double ProcessSample(double sample);
    void SetParameters(uint32_t samplingRate, float delay);

private:
    std::vector<double> samples;
    uint32_t offset;
    uint32_t sampleCount;
};
