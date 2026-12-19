#pragma once

#include <cstdint>

class CCombFilter {
public:
    CCombFilter();

    double GetDamp();
    double GetFeedback();
    void Mute();
    double Process(double sample);
    void SetBuffer(double *buffer, uint32_t size);
    void SetDamp(double damp);
    void SetFeedback(double feedback);

private:
    double feedback;
    double filterStore;
    double damp;
    double damp2;
    double *buffer;
    uint32_t bufferSize;
    uint32_t bufferIndex;
};
