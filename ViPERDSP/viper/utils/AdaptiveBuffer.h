#pragma once

#include <cstdint>
#include <vector>

class AdaptiveBuffer {
public:
    AdaptiveBuffer(uint32_t channels, uint32_t length);

    void ReserveFrames(uint32_t maxFrames);
    void FlushBuffer();
    uint32_t GetBufferLength() const;
    uint32_t GetBufferOffset() const;
    double *GetBuffer();
    uint32_t GetChannels() const;
    void PanFrames(double left, double right);
    int PopFrames(double *frames, uint32_t length);
    int PushFrames(const double *frames, uint32_t length);
    int PushZero(uint32_t length);
    void ScaleFrames(double scale);
    void SetBufferOffset(uint32_t offset);

private:
    std::vector<double> buffer;
    uint32_t length;
    uint32_t offset;
    uint32_t channels;
};
