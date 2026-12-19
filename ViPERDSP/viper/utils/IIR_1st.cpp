#include "IIR_1st.h"
#include <cmath>

// Seems to be taken from https://github.com/michaelwillis/dragonfly-reverb/blob/master/common/freeverb/efilter.cpp
// Or similar sources (upgraded to 64-bit IEEE-754 double precision)

namespace {
constexpr double kPi = 3.1415926535897932384626433832795;

inline double CalcAngle(double freq, uint32_t samplingRate) {
    return std::exp(-kPi * freq / (static_cast<double>(samplingRate) * 0.5));
}
} // namespace

IIR_1st::IIR_1st() {
    this->b0 = 0.0;
    this->b1 = 0.0;
    this->a1 = 0.0;
    Mute();
}

void IIR_1st::Mute() {
    this->prevSample = 0.0;
}

void IIR_1st::SetCoefficients(double b0, double b1, double a1) {
    this->b0 = b0;
    this->b1 = b1;
    this->a1 = a1;
}

void IIR_1st::setHPF_A(float frequency, uint32_t samplingRate) {
    this->a1 = CalcAngle(frequency, samplingRate);
    const double norm = (1.0 + this->a1) * 0.5;
    this->b0 = norm;
    this->b1 = -norm;
}

void IIR_1st::setHPF_BW(float frequency, uint32_t samplingRate) {
    const double w2 = kPi * static_cast<double>(frequency) / static_cast<double>(samplingRate);
    const double tanW2 = std::tan(w2);
    this->b0 = 1.0 / (1.0 + tanW2);
    this->b1 = -this->b0;
    this->a1 = (1.0 - tanW2) / (1.0 + tanW2);
}

void IIR_1st::setHPF_C(float frequency, uint32_t samplingRate) {
    const double sr = static_cast<double>(samplingRate);
    const double f = static_cast<double>(frequency);
    this->b0 = sr / (sr + f);
    this->b1 = -this->b0;
    this->a1 = (sr - f) / (sr + f);
}

void IIR_1st::setHPFwLPS_A(float frequency, uint32_t samplingRate) {
    this->a1 = -0.12;
    this->b0 = -1.0;
    this->b1 = CalcAngle(frequency, samplingRate);
    const double norm = (1.0 - this->a1) / std::fabs(this->b0 + this->b1);
    this->b0 *= norm;
    this->b1 *= norm;
}

void IIR_1st::setHSF_A(float f1, float f2, uint32_t samplingRate) {
    this->a1 = CalcAngle(f1, samplingRate);
    this->b0 = -1.0;
    this->b1 = CalcAngle(f2, samplingRate);
    const double norm = (1.0 - this->a1) / (this->b0 + this->b1);
    this->b0 *= norm;
    this->b1 *= norm;
}

void IIR_1st::setLPF_A(float frequency, uint32_t samplingRate) {
    this->a1 = CalcAngle(frequency, samplingRate);
    this->b0 = 1.0;
    this->b1 = 0.12;
    const double norm = (1.0 + this->a1) / (this->b0 + this->b1);
    this->b0 *= norm;
    this->b1 *= norm;
}

void IIR_1st::setLPF_BW(float frequency, uint32_t samplingRate) {
    const double w2 = kPi * static_cast<double>(frequency) / static_cast<double>(samplingRate);
    const double tanW2 = std::tan(w2);
    this->a1 = (1.0 - tanW2) / (1.0 + tanW2);
    this->b0 = tanW2 / (1.0 + tanW2);
    this->b1 = this->b0;
}

void IIR_1st::setLPF_C(float frequency, uint32_t samplingRate) {
    const double sr = static_cast<double>(samplingRate);
    const double f = static_cast<double>(frequency);
    this->b0 = f / (sr + f);
    this->b1 = this->b0;
    this->a1 = (sr - f) / (sr + f);
}

void IIR_1st::setLSF_A(float f1, float f2, uint32_t samplingRate) {
    this->a1 = CalcAngle(f1, samplingRate);
    this->b0 = -1.0;
    this->b1 = CalcAngle(f2, samplingRate);
}

void IIR_1st::setPole(double a1) {
    this->a1 = a1;
    this->b0 = 1.0 - std::fabs(a1);
    this->b1 = 0.0;
}

void IIR_1st::setPoleHPF(float frequency, uint32_t samplingRate) {
    const double w = 2.0 * kPi * static_cast<double>(frequency) / static_cast<double>(samplingRate);
    const double cosW = std::cos(w);
    const double tmp = 2.0 + cosW;
    const double coeff = tmp - std::sqrt(tmp * tmp - 1.0);
    this->a1 = -coeff;
    this->b0 = 1.0 - coeff;
    this->b1 = 0.0;
}

void IIR_1st::setPoleLPF(float frequency, uint32_t samplingRate) {
    const double w = 2.0 * kPi * static_cast<double>(frequency) / static_cast<double>(samplingRate);
    const double cosW = std::cos(w);
    const double tmp = 2.0 - cosW;
    const double coeff = tmp - std::sqrt(tmp * tmp - 1.0);
    this->a1 = coeff;
    this->b0 = 1.0 - coeff;
    this->b1 = 0.0;
}

void IIR_1st::setZero(double b1) {
    this->a1 = 0.0;
    this->b0 = -1.0;
    this->b1 = b1;
    const double norm = std::fabs(this->b0) + std::fabs(this->b1);
    this->b0 *= norm;
    this->b1 *= norm;
}

void IIR_1st::setZeroHPF(float frequency, uint32_t samplingRate) {
    const double w = 2.0 * kPi * static_cast<double>(frequency) / static_cast<double>(samplingRate);
    const double cosW = std::cos(w);
    const double tmp = 1.0 - 2.0 * cosW;
    const double coeff = tmp - std::sqrt(tmp * tmp - 1.0);
    this->a1 = 0.0;
    this->b0 = 1.0 / (1.0 + coeff);
    this->b1 = -coeff / (1.0 + coeff);
}

void IIR_1st::setZeroLPF(float frequency, uint32_t samplingRate) {
    const double w = 2.0 * kPi * static_cast<double>(frequency) / static_cast<double>(samplingRate);
    const double cosW = std::cos(w);
    const double tmp = 1.0 + 2.0 * cosW;
    const double coeff = tmp - std::sqrt(tmp * tmp - 1.0);
    this->a1 = 0.0;
    this->b0 = 1.0 / (1.0 + coeff);
    this->b1 = coeff / (1.0 + coeff);
}
