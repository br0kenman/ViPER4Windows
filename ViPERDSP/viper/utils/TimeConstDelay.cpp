#include "TimeConstDelay.h"
#include <algorithm>
#include <cmath>

TimeConstDelay::TimeConstDelay() {
    this->offset = 0;
    this->sampleCount = 0;
}

double TimeConstDelay::ProcessSample(double sample) {
    if (this->sampleCount == 0 || this->samples.empty()) {
        return sample;
    }
    const double val = this->samples[this->offset];
    this->samples[this->offset] = sample;
    this->offset++;
    if (this->offset >= this->sampleCount) {
        this->offset = 0;
    }
    return val;
}

void TimeConstDelay::SetParameters(uint32_t samplingRate, float delay) {
    const double raw = static_cast<double>(samplingRate) * static_cast<double>(delay);
    this->sampleCount = (raw > 0.0) ? std::max<uint32_t>(1u, static_cast<uint32_t>(raw)) : 0u;
    this->samples.assign(this->sampleCount, 0.0);
    this->offset = 0;
}
