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
    gain(0.015),
    roomSize(0.84),
    internalRoomSize(0.84),
    damp(0.2),
    internalDamp(0.2),
    wet(0.501),
    wet1(0.501),
    wet2(0.0),
    dry(0.5),
    width(1.0),
    mode(0.0) {
    for (int i = 0; i < 24; i++) {
        buffers[i] = nullptr;
    }

    RebuildBuffers();

    for (int i = 0; i < 4; i++) {
        allpassL[i].SetFeedback(0.5);
        allpassR[i].SetFeedback(0.5);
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

    this->bufferPool.assign(total, 0.0);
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
    return static_cast<float>(damp / 0.4);
}

float CRevModel::GetDry() {
    return static_cast<float>(dry / 2.0);
}

float CRevModel::GetMode() {
    if (this->mode >= 0.5) {
        return 1.0f;
    }
    return static_cast<float>(this->mode);
}

float CRevModel::GetRoomSize() {
    return static_cast<float>((this->roomSize - 0.7) / 0.28);
}

float CRevModel::GetWet() {
    return static_cast<float>(wet / 3.0);
}

float CRevModel::GetWidth() {
    return static_cast<float>(width);
}

void CRevModel::Mute() {
    if (GetMode() >= 0.5f) return;

    for (int i = 0; i < 8; i++) {
        combL[i].Mute();
        combR[i].Mute();
    }

    for (int i = 0; i < 4; i++) {
        allpassL[i].Mute();
        allpassR[i].Mute();
    }
}

void CRevModel::ProcessReplace(double *bufL, double *bufR, uint32_t size) {
    for (uint32_t idx = 0; idx < size * 2; idx += 2) {
        double outL = 0.0;
        double outR = 0.0;
        const double input = (bufL[idx] + bufR[idx]) * this->gain;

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
    if (GetMode() >= 0.5f) return;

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
    this->damp = static_cast<double>(damp) * 0.4;
    UpdateCoeffs();
}

void CRevModel::SetDry(float dry) {
    this->dry = static_cast<double>(dry) * 2.0;
}

void CRevModel::SetMode(float mode) {
    this->mode = static_cast<double>(mode);
    UpdateCoeffs();
}

void CRevModel::SetRoomSize(float roomSize) {
    this->roomSize = (static_cast<double>(roomSize) * 0.28) + 0.7;
    UpdateCoeffs();
}

void CRevModel::SetWet(float wet) {
    this->wet = static_cast<double>(wet) * 3.0;
    UpdateCoeffs();
}

void CRevModel::SetWidth(float width) {
    this->width = static_cast<double>(width);
    UpdateCoeffs();
}

void CRevModel::UpdateCoeffs() {
    this->wet1 = this->wet * (this->width * 0.5 + 0.5);
    this->wet2 = this->wet * (1.0 - this->width) * 0.5;

    if (this->mode >= 0.5) {
        this->internalRoomSize = 1.0;
        this->internalDamp = 0.0;
        this->gain = 0.0;
    } else {
        this->internalRoomSize = this->roomSize;
        this->internalDamp = this->damp;
        this->gain = 0.015;
    }

    double effectiveDamp = this->internalDamp;
    if (this->samplingRate != 44100u && effectiveDamp > 0.0 && effectiveDamp < 1.0) {
        effectiveDamp = std::pow(
            effectiveDamp,
            kRefSampleRate / static_cast<double>(this->samplingRate)
        );
    }

    for (int i = 0; i < 8; i++) {
        this->combL[i].SetFeedback(this->internalRoomSize);
        this->combL[i].SetDamp(effectiveDamp);
        this->combR[i].SetFeedback(this->internalRoomSize);
        this->combR[i].SetDamp(effectiveDamp);
    }
}
