#include "WaveBuffer.h"
#include "simd/SimdDouble.h"
#include <cstring>

WaveBuffer::WaveBuffer(uint32_t channels, uint32_t length) {
    this->channels = channels;
    this->index = 0;
    this->buffer = std::vector<double>(static_cast<size_t>(length) * channels, 0.0);
}

void WaveBuffer::ReserveFrames(uint32_t maxFrames) {
    const size_t required = static_cast<size_t>(maxFrames) * this->channels;
    if (required > this->buffer.size()) {
        this->buffer.resize(required, 0.0);
    }
}

uint32_t WaveBuffer::GetBufferOffset() {
    return this->index / this->channels;
}

uint32_t WaveBuffer::GetBufferSize() {
    return static_cast<uint32_t>(this->buffer.size() / this->channels);
}

double *WaveBuffer::GetBuffer() {
    return this->buffer.data();
}

uint32_t WaveBuffer::PopSamples(uint32_t size, bool resetIndex) {
    if (this->buffer.empty()) {
        return 0;
    }

    const uint32_t sampleCount = this->channels * size;
    if (sampleCount <= this->index) {
        this->index -= sampleCount;
        if (this->index > 0u) {
            memmove(
                this->buffer.data(),
                this->buffer.data() + sampleCount,
                static_cast<size_t>(this->index) * sizeof(double)
            );
        }
        return size;
    }

    if (resetIndex) {
        uint32_t ret = this->index / this->channels;
        this->index = 0;
        return ret;
    }

    return 0;
}

uint32_t WaveBuffer::PopSamples(double *dest, uint32_t size, bool resetIndex) {
    if (this->buffer.empty() || dest == nullptr) {
        return 0;
    }

    const uint32_t sampleCount = this->channels * size;
    if (sampleCount <= this->index) {
        memcpy(dest, this->buffer.data(), static_cast<size_t>(sampleCount) * sizeof(double));
        this->index -= sampleCount;
        if (this->index > 0u) {
            memmove(
                this->buffer.data(),
                this->buffer.data() + sampleCount,
                static_cast<size_t>(this->index) * sizeof(double)
            );
        }
        return size;
    }

    if (resetIndex) {
        uint32_t ret = this->index / this->channels;
        if (this->index > 0u) {
            memcpy(dest, this->buffer.data(), static_cast<size_t>(this->index) * sizeof(double));
        }
        this->index = 0;
        return ret;
    }

    return 0;
}

int WaveBuffer::PushSamples(const double *source, uint32_t size) {
    if (size > 0u) {
        const size_t requiredSize = static_cast<size_t>(this->channels) * size + this->index;
        if (requiredSize > this->buffer.size()) {
            this->buffer.resize(requiredSize);
        }
        memcpy(
            this->buffer.data() + this->index,
            source,
            static_cast<size_t>(this->channels) * size * sizeof(double)
        );
        this->index += this->channels * size;
    }

    return 1;
}

int WaveBuffer::PushZeros(uint32_t size) {
    if (size > 0u) {
        const size_t requiredSize = static_cast<size_t>(this->channels) * size + this->index;
        if (requiredSize > this->buffer.size()) {
            this->buffer.resize(requiredSize);
        }
        SimdDouble::ZeroDouble(
            this->buffer.data() + this->index,
            static_cast<size_t>(this->channels) * size
        );
        this->index += this->channels * size;
    }

    return 1;
}

double *WaveBuffer::PushZerosGetBuffer(uint32_t size) {
    const uint32_t oldIndex = this->index;

    if (size > 0u) {
        const size_t requiredSize = static_cast<size_t>(this->channels) * size + this->index;
        if (requiredSize > this->buffer.size()) {
            this->buffer.resize(requiredSize);
        }
        SimdDouble::ZeroDouble(
            this->buffer.data() + this->index,
            static_cast<size_t>(this->channels) * size
        );
        this->index += this->channels * size;
    }

    return this->buffer.data() + oldIndex;
}

void WaveBuffer::Reset() {
    this->index = 0;
}

void WaveBuffer::SetBufferOffset(uint32_t offset) {
    this->index = offset * this->channels;
}
