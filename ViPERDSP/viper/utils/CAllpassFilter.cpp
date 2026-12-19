#include "CAllpassFilter.h"
#include <cstring>

CAllpassFilter::CAllpassFilter() {
    this->buffer = nullptr;
    this->feedback = 0.0;
    this->bufferIndex = 0;
    this->bufferSize = 0;
}

double CAllpassFilter::GetFeedback() {
    return this->feedback;
}

void CAllpassFilter::Mute() {
    if (this->buffer && this->bufferSize > 0) {
        memset(this->buffer, 0, this->bufferSize * sizeof(double));
    }
}

double CAllpassFilter::Process(double sample) {
    const double outSample = this->buffer[this->bufferIndex];
    this->buffer[this->bufferIndex] = sample + outSample * this->feedback;
    this->bufferIndex++;
    if (this->bufferIndex >= this->bufferSize) {
        this->bufferIndex = 0;
    }
    return outSample - sample;
}

void CAllpassFilter::SetBuffer(double *buffer, uint32_t size) {
    this->buffer = buffer;
    this->bufferSize = size;
    this->bufferIndex = 0;
}

void CAllpassFilter::SetFeedback(double feedback) {
    this->feedback = feedback;
}
