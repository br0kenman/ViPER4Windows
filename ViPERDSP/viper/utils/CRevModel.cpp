#include "CRevModel.h"
#include <algorithm>
#include <cmath>

namespace {
constexpr uint32_t kBaseCombL[8] = {1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617};
constexpr uint32_t kBaseAllpassL[4] = {556, 441, 341, 225};
constexpr uint32_t kBaseStereoSpread = 23;
constexpr double kRefSampleRate = 44100.0;
} // namespace

CRevModel::CRevModel() :
    samplingRate(44100u),
    gain(0.015f),
    roomSize(0.84f),
    internalRoomSize(0.84f),
    damp(0.2f),
    internalDamp(0.2f),
    wet(0.501f),
    wet1(0.501f),
    wet2(0.0f),
    dry(0.5f),
    width(1.0f),
    mode(0.0f) {
    for (int i = 0; i < 24; i++) {
        buffers[i] = nullptr;
    }

    RebuildBuffers();

    for (int i = 0; i < 4; i++) {
        allpassL[i].SetFeedback(0.5f);
        allpassR[i].SetFeedback(0.5f);
    }

    SetWet(0.167f);
    SetRoomSize(0.5f);
    SetDry(0.25f);
    SetDamp(0.5f);
    SetWidth(1.0f);
    SetMode(0.0f);

    Reset();
}

CRevModel::~CRevModel() = default;

void CRevModel::RebuildBuffers() {
    const double scale = static_cast<double>(this->samplingRate) / kRefSampleRate;
    const uint32_t spread = (this->samplingRate == 44100u)
        ? kBaseStereoSpread
        : std::max<uint32_t>(1u, static_cast<uint32_t>(std::llround(kBaseStereoSpread * scale)));

    uint32_t sizes[24];
    for (int i = 0; i < 8; i++) {
        const uint32_t lenL = (this->samplingRate == 44100u)
            ? kBaseCombL[i]
            : std::max<uint32_t>(16u, static_cast<uint32_t>(std::llround(kBaseCombL[i] * scale)));
        sizes[i * 2] = lenL;
        sizes[i * 2 + 1] = lenL + spread;
    }
    for (int i = 0; i < 4; i++) {
        const uint32_t lenL = (this->samplingRate == 44100u)
            ? kBaseAllpassL[i]
            : std::max<uint32_t>(8u, static_cast<uint32_t>(std::llround(kBaseAllpassL[i] * scale)));
        sizes[16 + i * 2] = lenL;
        sizes[16 + i * 2 + 1] = lenL + spread;
    }

    uint32_t total = 0;
    for (int i = 0; i < 24; i++) {
        total += sizes[i];
    }

    this->bufferPool.assign(total, 0.0f);
    uint32_t offset = 0;
    for (int i = 0; i < 24; i++) {
        this->buffers[i] = this->bufferPool.data() + offset;
        offset += sizes[i];
    }

    for (int i = 0; i < 8; i++) {
        combL[i].SetBuffer(buffers[i * 2], sizes[i * 2]);
        combR[i].SetBuffer(buffers[i * 2 + 1], sizes[i * 2 + 1]);
    }
    for (int i = 0; i < 4; i++) {
        allpassL[i].SetBuffer(buffers[16 + i * 2], sizes[16 + i * 2]);
        allpassR[i].SetBuffer(buffers[16 + i * 2 + 1], sizes[16 + i * 2 + 1]);
    }
}

void CRevModel::SetSamplingRate(uint32_t sr) {
    const uint32_t clamped = std::clamp<uint32_t>(sr, 8000u, 768000u);
    if (this->samplingRate != clamped) {
        this->samplingRate = clamped;
        RebuildBuffers();
        UpdateCoeffs();
        Reset();
    }
}

float CRevModel::GetDamp() {
    return damp / 0.4f;
}

float CRevModel::GetDry() {
    return dry / 2.0f;
}

float CRevModel::GetMode() {
    if (this->mode >= 0.5) {
        return 1.0;
    }
    return this->mode;
}

float CRevModel::GetRoomSize() {
    return (this->roomSize - 0.7f) / 0.28f;
}

float CRevModel::GetWet() {
    return wet / 3.0f;
}

float CRevModel::GetWidth() {
    return width;
}

void CRevModel::Mute() {
    if (GetMode() >= 0.5) return;

    for (int i = 0; i < 8; i++) {
        combL[i].Mute();
        combR[i].Mute();
    }

    for (int i = 0; i < 4; i++) {
        allpassL[i].Mute();
        allpassR[i].Mute();
    }
}

void CRevModel::ProcessReplace(float *bufL, float *bufR, uint32_t size) {
    for (uint32_t idx = 0; idx < size * 2; idx += 2) {
        float outL = 0.0;
        float outR = 0.0;
        float input = (bufL[idx] + bufR[idx]) * this->gain;

        for (uint32_t i = 0; i < 8; i++) {
            outL += this->combL[i].Process(input);
            outR += this->combR[i].Process(input);
        }

        for (uint32_t i = 0; i < 4; i++) {
            outL = this->allpassL[i].Process(outL);
            outR = this->allpassR[i].Process(outR);
        }

        bufL[idx] = outL * this->wet1 + outR * this->wet2 + bufL[idx] * this->dry;
        bufR[idx] = outR * this->wet1 + outL * this->wet2 + bufR[idx] * this->dry;
    }
}

void CRevModel::Reset() {
    if (GetMode() >= 0.5) return;

    for (int i = 0; i < 8; i++) {
        combL[i].Mute();
        combR[i].Mute();
    }

    for (int i = 0; i < 4; i++) {
        allpassL[i].Mute();
        allpassR[i].Mute();
    }
}

void CRevModel::SetDamp(float damp) {
    this->damp = damp * 0.4f;
    UpdateCoeffs();
}

void CRevModel::SetDry(float dry) {
    this->dry = dry * 2.0f;
}

void CRevModel::SetMode(float mode) {
    this->mode = mode;
    UpdateCoeffs();
}

void CRevModel::SetRoomSize(float roomSize) {
    this->roomSize = (roomSize * 0.28f) + 0.7f;
    UpdateCoeffs();
}

void CRevModel::SetWet(float wet) {
    this->wet = wet * 3.0f;
    UpdateCoeffs();
}

void CRevModel::SetWidth(float width) {
    this->width = width;
    UpdateCoeffs();
}

void CRevModel::UpdateCoeffs() {
    this->wet1 = this->wet * (this->width / 2.0f + 0.5f);
    this->wet2 = this->wet * (1.0f - this->width) / 2.0f;

    if (this->mode >= 0.5f) {
        this->internalRoomSize = 1.0f;
        this->internalDamp = 0.0f;
        this->gain = 0.0f;
    } else {
        this->internalRoomSize = this->roomSize;
        this->internalDamp = this->damp;
        this->gain = 0.015f;
    }

    // Scale the 1-pole comb damping pole to preserve the exact same HF damping
    // cutoff frequency (Hz) across 8..384+ kHz: p(Fs) = p(44100)^(44100 / Fs).
    float effectiveDamp = this->internalDamp;
    if (this->samplingRate != 44100u && effectiveDamp > 0.0f && effectiveDamp < 1.0f) {
        effectiveDamp = static_cast<float>(std::pow(
            static_cast<double>(effectiveDamp),
            kRefSampleRate / static_cast<double>(this->samplingRate)
        ));
    }

    for (int i = 0; i < 8; i++) {
        this->combL[i].SetFeedback(this->internalRoomSize);
        this->combL[i].SetDamp(effectiveDamp);
        this->combR[i].SetFeedback(this->internalRoomSize);
        this->combR[i].SetDamp(effectiveDamp);
    }
}
