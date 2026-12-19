#pragma once

#include <cstdint>

class CAllpassFilter {
public:
    CAllpassFilter();

    double GetFeedback();
    void Mute();
    double Process(double sample);
    void SetBuffer(double *buffer, uint32_t size);
    void SetFeedback(double feedback);

private:
    double feedback;
    double *buffer;
    uint32_t bufferSize;
    uint32_t bufferIndex;
};
