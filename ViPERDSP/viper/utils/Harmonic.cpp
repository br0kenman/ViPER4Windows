#include "Harmonic.h"
#include <cmath>
#include <cstring>

static const float HARMONIC_DEFAULT[] = {
    1.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
    0.0f,
};

Harmonic::Harmonic() {
    UpdateCoeffs(HARMONIC_DEFAULT);
    Reset();
}

double Harmonic::Process(double sample) {
    double prevLast = this->lastProcessed;

    this->lastProcessed =
        (this->coeffs[0]
         + sample
               * (this->coeffs[1]
                  + sample
                        * (this->coeffs[2]
                           + sample
                                 * (this->coeffs[3]
                                    + sample
                                          * (this->coeffs[4]
                                             + sample
                                                   * (this->coeffs[5]
                                                      + sample
                                                            * (this->coeffs[6]
                                                               + sample
                                                                     * (this->coeffs[7]
                                                                        + sample
                                                                              * (this->coeffs
                                                                                     [8]
                                                                                 + sample
                                                                                       * (this->coeffs
                                                                                              [9]
                                                                                          + sample
                                                                                                * (this->coeffs
                                                                                                       [10])))))))))));

    this->prevOut = (this->lastProcessed + this->prevOut * 0.999) - prevLast;

    if (this->sampleCounter < this->biggestCoeff) {
        this->sampleCounter++;
        return 0.0;
    }

    return this->prevOut;
}

void Harmonic::Reset() {
    this->lastProcessed = 0.0;
    this->sampleCounter = 0;
    this->prevOut = 0.0;
}

void Harmonic::SetHarmonics(const float *coefficients) {
    UpdateCoeffs(coefficients);
    Reset();
}

void Harmonic::UpdateCoeffs(const float *coefficients) {
    double unkarr1[11];
    double unkarr2[11];

    memset(unkarr1, 0, sizeof(unkarr1));

    double biggestCoeffVal = 0.0;
    double absCoeffSum = 0.0;
    for (uint32_t i = 0; i < 10; i++) {
        double absCoeffVal = std::fabs(static_cast<double>(coefficients[i]));
        absCoeffSum += absCoeffVal;
        if (absCoeffVal > biggestCoeffVal) {
            biggestCoeffVal = absCoeffVal;
        }
        unkarr1[i + 1] = static_cast<double>(coefficients[i]);
    }
    this->biggestCoeff = static_cast<uint32_t>(biggestCoeffVal * 10000.0);

    double normFactor = 1.0;
    if (absCoeffSum > 1.0) {
        normFactor = 1.0 / absCoeffSum;
    }
    for (uint32_t i = 1; i < 11; i++) {
        unkarr1[i] *= normFactor;
    }

    memset(this->coeffs, 0, sizeof(this->coeffs));
    memset(unkarr2, 0, sizeof(unkarr2));

    this->coeffs[10] = unkarr1[10];

    for (uint32_t i = 2; i < 11; i++) {
        for (uint32_t j = 0; j < i; j++) {
            double tmp = unkarr2[i - j];
            unkarr2[i - j] = this->coeffs[i - j];
            this->coeffs[i - j] = this->coeffs[i - j - 1] * 2.0 - tmp;
        }
        double tmp = unkarr1[10 - i + 1] - unkarr2[0];
        unkarr2[0] = this->coeffs[0];
        this->coeffs[0] = tmp;
    }

    for (uint32_t i = 1; i < 11; i++) {
        this->coeffs[10 - i + 1] = this->coeffs[10 - i] - unkarr2[10 - i + 1];
    }

    this->coeffs[0] = unkarr1[0] / 2.0 - unkarr2[0];
}
