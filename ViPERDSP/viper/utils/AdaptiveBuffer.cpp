#include "AdaptiveBuffer.h"
#include "simd/SimdDouble.h"
#include <cstring>

AdaptiveBuffer::AdaptiveBuffer(uint32_t channels, uint32_t length) {
    this->channels = channels;
    this->length = length;
    this->buffer = std::vector<double>(static_cast<size_t>(channels) * length, 0.0);
    this->offset = 0;
}

void AdaptiveBuffer::ReserveFrames(uint32_t maxFrames) {
    if (maxFrames > this->length) {
        this->buffer.resize(static_cast<size_t>(maxFrames) * this->channels, 0.0);
        this->length = maxFrames;
    }
}

void AdaptiveBuffer::FlushBuffer() {
    this->offset = 0;
    SimdDouble::ZeroDouble(this->buffer.data(), this->buffer.size());
}

uint32_t AdaptiveBuffer::GetBufferLength() const {
    return this->length;
}

uint32_t AdaptiveBuffer::GetBufferOffset() const {
    return this->offset;
}

double *AdaptiveBuffer::GetBuffer() {
    return this->buffer.data();
}

uint32_t AdaptiveBuffer::GetChannels() const {
    return this->channels;
}

void AdaptiveBuffer::PanFrames(double left, double right) {
    if (this->channels == 2u && this->offset > 0u) {
        SimdDouble::PanStereoDouble(this->buffer.data(), this->offset, left, right);
    }
}

int AdaptiveBuffer::PopFrames(double *frames, uint32_t length) {
    if (this->offset < length) {
        return 0;
    }

    if (length != 0u) {
        memcpy(
            frames,
            this->buffer.data(),
            static_cast<size_t>(length) * this->channels * sizeof(double)
        );
        this->offset = this->offset - length;
        if (this->offset != 0u) {
            memmove(
                this->buffer.data(),
                this->buffer.data() + static_cast<size_t>(length) * this->channels,
                static_cast<size_t>(this->offset) * this->channels * sizeof(double)
            );
        }
    }

    return 1;
}

int AdaptiveBuffer::PushFrames(const double *frames, uint32_t length) {
    if (length != 0u) {
        if (this->offset + length > this->length) {
            this->buffer.resize(static_cast<size_t>(this->offset + length) * this->channels);
            this->length = this->offset + length;
        }

        memcpy(
            this->buffer.data() + static_cast<size_t>(this->offset) * this->channels,
            frames,
            static_cast<size_t>(length) * this->channels * sizeof(double)
        );
        this->offset = this->offset + length;
    }

    return 1;
}

int AdaptiveBuffer::PushZero(uint32_t length) {
    if (this->offset + length > this->length) {
        this->buffer.resize(static_cast<size_t>(this->offset + length) * this->channels);
        this->length = this->offset + length;
    }

    SimdDouble::ZeroDouble(
        this->buffer.data() + static_cast<size_t>(this->offset) * this->channels,
        static_cast<size_t>(length) * this->channels
    );
    this->offset = this->offset + length;

    return 1;
}

void AdaptiveBuffer::ScaleFrames(double scale) {
    if (this->offset > 0u) {
        SimdDouble::ScaleDouble(
            this->buffer.data(),
            static_cast<size_t>(this->offset) * this->channels,
            scale
        );
    }
}

void AdaptiveBuffer::SetBufferOffset(uint32_t offset) {
    this->offset = offset;
}
