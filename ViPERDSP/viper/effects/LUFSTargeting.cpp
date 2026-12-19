#include "LUFSTargeting.h"
#include "../constants.h"
#include "../utils/KWeighting.h"
#include <algorithm>
#include <cmath>
#include <cstring>

LUFSTargeting::LUFSTargeting() {
    this->enable = false;
    this->samplingRate = VIPER_DEFAULT_SAMPLING_RATE;
    this->targetLUFS = -14.0f;
    this->maxGainDB = 6.0f;
    this->speed = 1;
    this->smoothedGainDB = 0.0;
    this->sampleCounter = 0;
    this->windowAccumulator = 0.0;
    this->windowSampleCount = 0;
    this->windowWriteIdx = 0;
    this->windowCount = 0;
    memset(this->windowPower, 0, sizeof(this->windowPower));
    this->measuredLUFS = -70.0;
    this->gainLinear = 1.0;
    this->appliedGainDB = 0.0;
    ConfigureFilters();
    UpdateSmoothingCoeffs();
    UpdateDesiredGain();
    this->windowSize = std::max<uint32_t>(4u, (uint32_t) (this->samplingRate * 0.4));
    this->stepSize = std::max<uint32_t>(1u, this->windowSize / 4);
}

void LUFSTargeting::Process(float *samples, uint32_t size) {
    if (!this->enable) return;
    if (size == 0) return;

    double gateThreshold = pow(10.0, (ABSOLUTE_GATE_LUFS + 0.691) / 10.0);

    for (uint32_t i = 0; i < size; i++) {
        double left = (double) samples[i * 2];
        double right = (double) samples[i * 2 + 1];

        double kLeft = this->kWeightStage1L.ProcessSample(left);
        kLeft = this->kWeightStage2L.ProcessSample(kLeft);

        double kRight = this->kWeightStage1R.ProcessSample(right);
        kRight = this->kWeightStage2R.ProcessSample(kRight);

        this->windowAccumulator += kLeft * kLeft + kRight * kRight;
        this->windowSampleCount++;
        this->sampleCounter++;

        if (this->sampleCounter >= this->stepSize) {
            this->sampleCounter = 0;

            if (this->windowSampleCount >= this->windowSize) {
                double meanSquare =
                    this->windowAccumulator / (double) this->windowSampleCount;

                if (meanSquare > gateThreshold) {
                    this->windowPower[this->windowWriteIdx] = meanSquare;
                    this->windowWriteIdx = (this->windowWriteIdx + 1) % MAX_WINDOWS;
                    if (this->windowCount < MAX_WINDOWS) {
                        this->windowCount++;
                    }
                }

                uint32_t shiftSamples = this->windowSize - this->stepSize;
                double ratio = (double) shiftSamples / (double) this->windowSampleCount;
                this->windowAccumulator *= ratio;
                this->windowSampleCount = shiftSamples;
            }

            // Control rate: the gated windows only change inside this step
            // branch, so the gated mean / measured LUFS / desired gain are
            // recomputed here instead of on every sample.
            this->measuredLUFS = -70.0;
            if (this->windowCount > 0) {
                double sum = 0.0;
                for (uint32_t w = 0; w < this->windowCount; w++) {
                    sum += this->windowPower[w];
                }
                double gatedMean = sum / (double) this->windowCount;
                if (gatedMean > 1e-20) {
                    this->measuredLUFS = -0.691 + 10.0 * log10(gatedMean);
                }
            }
            UpdateDesiredGain();
        }

        double coeff;
        if (this->desiredGainDB > this->smoothedGainDB) {
            coeff = this->attackCoeff;
        } else {
            coeff = this->releaseCoeff;
        }
        this->smoothedGainDB += coeff * (this->desiredGainDB - this->smoothedGainDB);

        // Only re-evaluate pow() when the smoothed gain actually moved.
        if (fabs(this->smoothedGainDB - this->appliedGainDB) > 0.01) {
            this->gainLinear = pow(10.0, this->smoothedGainDB / 20.0);
            this->appliedGainDB = this->smoothedGainDB;
        }

        samples[i * 2] *= (float) this->gainLinear;
        samples[i * 2 + 1] *= (float) this->gainLinear;
    }
}

void LUFSTargeting::Reset() {
    this->kWeightStage1L.Reset();
    this->kWeightStage1R.Reset();
    this->kWeightStage2L.Reset();
    this->kWeightStage2R.Reset();
    ConfigureFilters();
    UpdateSmoothingCoeffs();
    this->smoothedGainDB = 0.0;
    this->sampleCounter = 0;
    this->windowAccumulator = 0.0;
    this->windowSampleCount = 0;
    this->windowWriteIdx = 0;
    this->windowCount = 0;
    memset(this->windowPower, 0, sizeof(this->windowPower));
    this->measuredLUFS = -70.0;
    this->gainLinear = 1.0;
    this->appliedGainDB = 0.0;
    UpdateDesiredGain();
    this->windowSize = std::max<uint32_t>(4u, (uint32_t) (this->samplingRate * 0.4));
    this->stepSize = std::max<uint32_t>(1u, this->windowSize / 4);
}

void LUFSTargeting::SetEnable(bool enable) {
    if (this->enable != enable) {
        // Always reset on any enable/disable transition so the integrated
        // loudness/gain state does not carry the old gain into the dry signal.
        Reset();
        this->enable = enable;
    }
}

void LUFSTargeting::SetMaxGain(float maxGainDB) {
    this->maxGainDB = maxGainDB;
    UpdateDesiredGain();
}

void LUFSTargeting::SetSamplingRate(uint32_t samplingRate) {
    if (this->samplingRate != samplingRate) {
        this->samplingRate = samplingRate;
        Reset();
    }
}

void LUFSTargeting::SetSpeed(int speed) {
    if (speed < 0) speed = 0;
    if (speed > 2) speed = 2;
    this->speed = speed;
    UpdateSmoothingCoeffs();
}

void LUFSTargeting::SetTargetLUFS(float targetLUFS) {
    this->targetLUFS = targetLUFS;
    UpdateDesiredGain();
}

void LUFSTargeting::UpdateDesiredGain() {
    double desired = (double) this->targetLUFS - this->measuredLUFS;

    if (desired > this->maxGainDB) {
        desired = this->maxGainDB;
    } else if (desired < -this->maxGainDB) {
        desired = -this->maxGainDB;
    }

    this->desiredGainDB = desired;
}

void LUFSTargeting::ConfigureFilters() {
    KWeighting::Configure(
        this->samplingRate,
        this->kWeightStage1L,
        this->kWeightStage1R,
        this->kWeightStage2L,
        this->kWeightStage2R
    );
}

void LUFSTargeting::UpdateSmoothingCoeffs() {
    double attackMs, releaseMs;

    switch (this->speed) {
        case 0:
            attackMs = 200.0;
            releaseMs = 1000.0;
            break;
        case 2:
            attackMs = 50.0;
            releaseMs = 200.0;
            break;
        default:
            attackMs = 100.0;
            releaseMs = 500.0;
            break;
    }

    double attackSamples = (double) this->samplingRate * attackMs / 1000.0;
    double releaseSamples = (double) this->samplingRate * releaseMs / 1000.0;

    this->attackCoeff = 1.0 - exp(-1.0 / attackSamples);
    this->releaseCoeff = 1.0 - exp(-1.0 / releaseSamples);
}
