#include "HiFi.h"
#include "../constants.h"

HiFi::HiFi() {
    this->gain = 1.0;
    this->samplingRate = VIPER_DEFAULT_SAMPLING_RATE;
    for (int i = 0; i < 2; i++) {
        this->buffers[i] = new WaveBuffer(2, 0x1000);
        this->filters[i].lowpass = new IIR_NOrder_BW_LH(1);
        this->filters[i].highpass = new IIR_NOrder_BW_LH(3);
        this->filters[i].bandpass = new IIR_NOrder_BW_BP(3);
    }
    Reset();
}

HiFi::~HiFi() {
    for (int i = 0; i < 2; i++) {
        delete this->buffers[i];
        delete this->filters[i].lowpass;
        delete this->filters[i].highpass;
        delete this->filters[i].bandpass;
    }
}

void HiFi::Process(double *samples, uint32_t size) {
    if (size > 0u) {
        double *bpBuf = this->buffers[0]->PushZerosGetBuffer(size);
        double *lpBuf = this->buffers[1]->PushZerosGetBuffer(size);
        if (bpBuf == nullptr || lpBuf == nullptr) {
            Reset();
            return;
        }

        for (uint32_t i = 0; i < size * 2u; i++) {
            const int index = static_cast<int>(i & 1u);
            const double out1 = do_filter_lh(this->filters[index].lowpass, samples[i]);
            const double out2 = do_filter_lh(this->filters[index].highpass, samples[i]);
            const double out3 = do_filter_bp(this->filters[index].bandpass, samples[i]);
            samples[i] = out2;
            lpBuf[i] = out1;
            bpBuf[i] = out3;
        }
        double *bpOut = this->buffers[0]->GetBuffer();
        double *lpOut = this->buffers[1]->GetBuffer();
        for (uint32_t i = 0; i < size * 2u; i++) {
            const double hp = samples[i] * this->gain * 1.2;
            const double bp = bpOut[i] * this->gain;
            samples[i] = hp + bp + lpOut[i];
        }
        this->buffers[0]->PopSamples(size, false);
        this->buffers[1]->PopSamples(size, false);
    }
}

void HiFi::Reset() {
    for (uint32_t i = 0; i < 2; i++) {
        this->filters[i].lowpass->setLPF(120.0f, this->samplingRate);
        this->filters[i].lowpass->Mute();
        this->filters[i].highpass->setHPF(1200.0f, this->samplingRate);
        this->filters[i].highpass->Mute();
        this->filters[i].bandpass->setBPF(120.0f, 1200.0f, this->samplingRate);
        this->filters[i].bandpass->Mute();
    }
    this->buffers[0]->Reset();
    this->buffers[0]->PushZeros(this->samplingRate / 400);
    this->buffers[1]->Reset();
    this->buffers[1]->PushZeros(this->samplingRate / 200);
}

void HiFi::SetClarity(float value) {
    this->gain = static_cast<double>(value);
}

void HiFi::SetSamplingRate(uint32_t samplingRate) {
    this->samplingRate = samplingRate;
    Reset();
}
