#ifndef _USE_MATH_DEFINES
#define _USE_MATH_DEFINES
#endif
#include "MultiBiquad.h"
#include <algorithm>
#include <cmath>

#ifndef M_PI
#define M_PI 3.14159265358979323846
#endif

MultiBiquad::MultiBiquad() {
    Reset();
}

void MultiBiquad::Reset() {
    this->a1 = 0.0;
    this->a2 = 0.0;
    this->b0 = 0.0;
    this->b1 = 0.0;
    this->b2 = 0.0;
    this->x1 = 0.0;
    this->x2 = 0.0;
    this->y1 = 0.0;
    this->y2 = 0.0;
}

void MultiBiquad::ClearState() {
    this->x1 = 0.0;
    this->x2 = 0.0;
    this->y1 = 0.0;
    this->y2 = 0.0;
}

void MultiBiquad::SanitizeState() {
    // NaN/Inf in the feedback state self-perpetuates through ProcessSample.
    // Clear the delay line if it has become non-finite so a coefficient
    // refresh can actually recover the filter.
    if (!std::isfinite(this->x1 + this->x2 + this->y1 + this->y2)) {
        this->x1 = 0.0;
        this->x2 = 0.0;
        this->y1 = 0.0;
        this->y2 = 0.0;
    }
}

double MultiBiquad::ProcessSample(double sample) {
    double out = sample * this->b0 + this->x1 * this->b1 + this->x2 * this->b2
                 + this->y1 * this->a1 + this->y2 * this->a2;

    this->x2 = this->x1;
    this->x1 = sample;
    this->y2 = this->y1;
    this->y1 = out;

    return out;
}

void MultiBiquad::RefreshFilter(
    FilterType type,
    double gainAmp,
    double frequency,
    uint32_t samplingRate,
    double qFactor,
    bool param_7
) {
    const uint32_t sr = (samplingRate >= 8000u) ? samplingRate : 48000u;
    const double safeFreq = std::clamp(
        std::isfinite(frequency) ? frequency : 1000.0,
        1.0,
        static_cast<double>(sr) * 0.495
    );
    const double safeQ = std::clamp(std::isfinite(qFactor) ? qFactor : 0.7071067811865476, 0.05, 40.0);
    const double safeGainAmp = std::clamp(std::isfinite(gainAmp) ? gainAmp : 0.0, -60.0, 60.0);

    double gain;

    if (type == FilterType::PEAK || type == FilterType::LOW_SHELF || type == HIGH_SHELF) {
        gain = pow(10.0, safeGainAmp / 40.0);
    } else {
        gain = pow(10.0, safeGainAmp / 20.0);
    }

    double omega = (2.0 * M_PI * safeFreq) / static_cast<double>(sr);
    double sinOmega = sin(omega);
    double cosOmega = cos(omega);

    double y;
    double z;

    if (type == FilterType::LOW_SHELF || type == FilterType::HIGH_SHELF) {
        // RBJ Q-based alpha: valid for all Q > 0 and matches the Q semantics
        // exposed by the GUI. The previous slope-S formula produced sqrt() of
        // a negative number (NaN coefficients) for reachable Q/gain settings.
        y = sinOmega / (2.0 * safeQ);
        z = sqrt(gain) * 2.0 * y;
    } else if (param_7) {
        y = sinh((safeQ * log(2.0) * omega / 2.0) / sinOmega) * sinOmega;
        z = -1.0; // Unused in this case
    } else {
        y = sinOmega / (safeQ + safeQ);
        z = -1.0; // Unused in this case
    }

    double a0;
    double a1;
    double a2;
    double b0;
    double b1;
    double b2;

    switch (type) {
        case LOW_PASS: {
            a0 = 1.0 + y;
            a1 = -2.0 * cosOmega;
            a2 = 1.0 - y;
            b0 = (1.0 - cosOmega) / 2.0;
            b1 = 1.0 - cosOmega;
            b2 = (1.0 - cosOmega) / 2.0;
            break;
        }
        case HIGH_PASS: {
            a0 = 1.0 + y;
            a1 = -2.0 * cosOmega;
            a2 = 1.0 - y;
            b0 = (1.0 + cosOmega) / 2.0;
            b1 = -(1.0 + cosOmega);
            b2 = (1.0 + cosOmega) / 2.0;
            break;
        }
        case BAND_PASS: {
            a0 = 1.0 + y;
            a1 = -2.0 * cosOmega;
            a2 = 1.0 - y;
            b0 = y;
            b1 = 0.0;
            b2 = -y;
            break;
        }
        case BAND_STOP: {
            a0 = 1.0 + y;
            a1 = -2.0 * cosOmega;
            a2 = 1.0 - y;
            b0 = 1.0;
            b1 = -2.0 * cosOmega;
            b2 = 1.0;
            break;
        }
        case ALL_PASS: {
            a0 = 1.0 + y;
            a1 = -2.0 * cosOmega;
            a2 = 1.0 - y;
            b0 = 1.0 - y;
            b1 = -2.0 * cosOmega;
            b2 = 1.0 + y;
            break;
        }
        case PEAK: {
            a0 = 1.0 + y / gain;
            a1 = -2.0 * cosOmega;
            a2 = 1.0 - y / gain;
            b0 = 1.0 + y * gain;
            b1 = -2.0 * cosOmega;
            b2 = 1.0 - y * gain;
            break;
        }
        case LOW_SHELF: {
            double tmp1 = (gain + 1.0) - (gain - 1.0) * cosOmega;
            double tmp2 = (gain + 1.0) + (gain - 1.0) * cosOmega;
            a1 = ((gain - 1.0) + (gain + 1.0) * cosOmega) * -2.0;
            a2 = tmp2 - z;
            b1 = (gain * 2.0) * ((gain - 1.0) - (gain + 1.0) * cosOmega);
            a0 = tmp2 + z;
            b0 = (tmp1 + z) * gain;
            b2 = (tmp1 - z) * gain;
            break;
        }
        case HIGH_SHELF: {
            double tmp1 = (gain + 1.0) + (gain - 1.0) * cosOmega;
            double tmp2 = (gain + 1.0) - (gain - 1.0) * cosOmega;
            a2 = tmp2 - z;
            a0 = tmp2 + z;
            a1 = ((gain - 1.0) - (gain + 1.0) * cosOmega) * 2.0;
            b1 = gain * -2.0 * ((gain - 1.0) + (gain + 1.0) * cosOmega);
            b0 = (tmp1 + z) * gain;
            b2 = (tmp1 - z) * gain;
            break;
        }
        case LOW_PASS_6DB: {
            const double k = tan(omega * 0.5);
            a0 = k + 1.0;
            a1 = k - 1.0;
            a2 = 0.0;
            b0 = k;
            b1 = k;
            b2 = 0.0;
            break;
        }
        case HIGH_PASS_6DB: {
            const double k = tan(omega * 0.5);
            a0 = k + 1.0;
            a1 = k - 1.0;
            a2 = 0.0;
            b0 = 1.0;
            b1 = -1.0;
            b2 = 0.0;
            break;
        }
    }

    this->a1 = -(a1 / a0);
    this->a2 = -(a2 / a0);
    this->b0 = b0 / a0;
    this->b1 = b1 / a0;
    this->b2 = b2 / a0;
}
