#include "Stereo3DSurround.h"

Stereo3DSurround::Stereo3DSurround() {
    this->middleImage = 1.0;
    this->stereoWiden = 0.0;
    this->coeffLeft = 0.5;
    this->coeffRight = 0.5;
}

void Stereo3DSurround::Process(double *samples, uint32_t size) {
    if (size == 0) return;

    const uint32_t pairs = size / 2;
    const uint32_t remainder = size % 2;

    if (pairs > 0) {
        for (uint32_t i = 0; i < pairs; i++) {
            const double a = this->coeffLeft * (samples[4 * i] + samples[4 * i + 1]);
            const double b = this->coeffRight * (samples[4 * i + 1] - samples[4 * i]);
            const double c = this->coeffLeft * (samples[4 * i + 2] + samples[4 * i + 3]);
            const double d = this->coeffRight * (samples[4 * i + 3] - samples[4 * i + 2]);

            samples[4 * i] = a - b;
            samples[4 * i + 1] = a + b;
            samples[4 * i + 2] = c - d;
            samples[4 * i + 3] = c + d;
        }
    }

    if (remainder > 0) {
        for (uint32_t i = 4 * pairs; i < 2 * size; i += 2) {
            const double a = samples[i];
            const double b = samples[i + 1];
            const double c = this->coeffLeft * (a + b);
            const double d = this->coeffRight * (b - a);

            samples[i] = c - d;
            samples[i + 1] = c + d;
        }
    }
}

inline void Stereo3DSurround::ConfigureVariables() {
    const double tmp = this->stereoWiden + 1.0;
    const double x = tmp + 1.0;
    const double y = (x < 2.0) ? 0.5 : (1.0 / x);

    this->coeffLeft = this->middleImage * y;
    this->coeffRight = tmp * y;
}

void Stereo3DSurround::SetMiddleImage(float middleImage) {
    this->middleImage = static_cast<double>(middleImage);
    this->ConfigureVariables();
}

void Stereo3DSurround::SetStereoWiden(float stereoWiden) {
    this->stereoWiden = static_cast<double>(stereoWiden);
    this->ConfigureVariables();
}
