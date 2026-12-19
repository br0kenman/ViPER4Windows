#include "CCombFilter.h"
#include <cstring>

CCombFilter::CCombFilter() {
    this->feedback = 0.0;
    this->buffer = nullptr;
    this->bufferSize = 0;
    this->bufferIndex = 0;
    this->filterStore = 0.0;
    this->damp = 0.0;
    this->damp2 = 0.0;
}

double CCombFilter::GetDamp() {
    return this->damp;
}

double CCombFilter::GetFeedback() {
    return this->feedback;
}

void CCombFilter::Mute() {
    if (this->buffer && this->bufferSize > 0) {
        memset(this->buffer, 0, this->bufferSize * sizeof(double));
    }
    this->filterStore = 0.0;
}

double CCombFilter::Process(double sample) {
    const double output = this->buffer[this->bufferIndex];
    this->filterStore = output * this->damp2 + this->filterStore * this->damp;
    this->buffer[this->bufferIndex] = sample + this->filterStore * this->feedback;
    this->bufferIndex = (this->bufferIndex + 1) % this->bufferSize;
    return output;
}

void CCombFilter::SetBuffer(double *buffer, uint32_t size) {
    this->buffer = buffer;
    this->bufferSize = size;
    this->bufferIndex = 0;
    this->filterStore = 0.0;
}

void CCombFilter::SetDamp(double damp) {
    this->damp = damp;
    this->damp2 = 1.0 - damp;
}

void CCombFilter::SetFeedback(double feedback) {
    this->feedback = feedback;
}
