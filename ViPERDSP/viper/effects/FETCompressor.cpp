#include "FETCompressor.h"
#include "../constants.h"
#include <cmath>

static const float DEFAULT_FETCOMP_PARAMETERS[] = {
    1.000000f,
    0.000000f,
    0.000000f,
    0.000000f,
    1.000000f,
    0.000000f,
    1.000000f,
    0.514679f,
    1.000000f,
    0.384311f,
    1.000000f,
    0.500000f,
    0.879450f,
    0.884311f,
    0.615689f,
    0.660964f,
    1.000000f
};

static double calculate_exp_something(double param_1, double param_2) {
    return 1.0 - exp(-1.0 / (param_2 * param_1));
}

static double calculate_time_coeff(
    double samplingRate, double value, double scale, double offset
) {
    double time = exp(value * scale + offset);
    return time <= 0.0 ? 1.0 : calculate_exp_something(samplingRate, time);
}

FETCompressor::FETCompressor() {
    this->samplingRate = VIPER_DEFAULT_SAMPLING_RATE;

    for (uint32_t i = 0; i < 17; i++) {
        SetParameter(
            (FETCompressor::Parameter) i,
            GetParameterDefault((FETCompressor::Parameter) i)
        );
    }

    Reset();
}

float FETCompressor::GetMeter(int param_1) {
    if (param_1 != 0) {
        return 0.0;
    }

    if (this->enable) {
        double tmp = (6.907755 - this->attackSmoothGR) / 6.907755;
        if (tmp < 1.0) {
            if (tmp < 0.0) {
                tmp = 0.0;
            }
            return static_cast<float>(tmp);
        }
    }

    return 1.0;
}

float FETCompressor::GetParameter(FETCompressor::Parameter parameter) {
    return this->parameters[parameter];
}

float FETCompressor::GetParameterDefault(FETCompressor::Parameter parameter) {
    if (parameter < 17) {
        return DEFAULT_FETCOMP_PARAMETERS[parameter];
    }
    return 0.0;
}

void FETCompressor::Process(double *samples, uint32_t size) {
    if (!this->enable || size == 0) return;

    for (uint32_t i = 0; i < size * 2; i += 2) {
        const double inL = std::fabs(samples[i]);
        const double inR = std::fabs(samples[i + 1]);
        const double in = std::fmax(inL, inR);

        const double out = ProcessSidechain(in);
        if (this->enable) {
            samples[i] *= out;
            samples[i + 1] *= out;
        }

        this->smoothedThreshold =
            this->smoothedThreshold
            + (this->threshold - this->smoothedThreshold) * this->smoothingCoeff;
        this->smoothedGain =
            this->smoothedGain + this->smoothingCoeff * (this->gain - this->smoothedGain);
    }
}

double FETCompressor::ProcessSidechain(double in) {
    double in2 = in * in;
    if (in2 < 1e-12) {
        in2 = 1e-12;
    }

    double attackCoeff = this->attack2;
    double releaseCoeff = this->release2;
    double adaptiveAttackTime = this->attack1;

    const double runningPeak =
        this->runningPeak + this->crest2 * (in2 - this->runningPeak);
    const double runningRMS =
        this->runningRMS + this->crest2 * (in2 - this->runningRMS);

    if (in2 < runningPeak) {
        in2 = runningPeak;
    }

    this->runningRMS = runningRMS;
    this->runningPeak = in2;

    const double crestRatio = in2 / runningRMS;

    if (this->autoAttack) {
        adaptiveAttackTime = 2.0 * this->maxAttack / crestRatio;
        if (adaptiveAttackTime <= 0.0) {
            attackCoeff = 1.0;
        } else {
            attackCoeff = calculate_exp_something(this->samplingRate, adaptiveAttackTime);
        }
    }

    if (this->autoRelease) {
        const double adaptiveReleaseTime =
            2.0 * this->maxRelease / crestRatio - adaptiveAttackTime;
        if (adaptiveReleaseTime <= 0.0) {
            releaseCoeff = 1.0;
        } else {
            releaseCoeff = calculate_exp_something(this->samplingRate, adaptiveReleaseTime);
        }
    }

    const double logInput = std::log(in >= 1e-6 ? in : 1e-6);

    const double diff = logInput - this->smoothedThreshold;
    double ratioMul;
    double halfThreshGR;
    double halfKnee;
    double kneeWidth;

    if (!this->autoKnee) {
        const double negRatio = -this->ratio;
        kneeWidth = this->knee;
        halfThreshGR = this->smoothedThreshold * negRatio * 0.5;
        halfKnee = kneeWidth * 0.5;
        ratioMul = negRatio;
    } else {
        halfThreshGR = this->smoothedThreshold * 0.5;
        const double kneeBase = this->adaptiveGainState + halfThreshGR;
        kneeWidth = -(kneeBase * this->kneeMulti);
        if (kneeWidth <= 0.0) {
            ratioMul = 1.0;
            halfKnee = 0.0;
            kneeWidth = 0.0;
        } else {
            ratioMul = 1.0;
            halfKnee = kneeWidth * 0.5;
        }
    }

    double gainReduction;
    if (diff >= halfKnee) {
        gainReduction = diff;
    } else if (diff <= -(kneeWidth * 0.5)) {
        gainReduction = 0.0;
    } else {
        const double doubled = kneeWidth * 2.0;
        const double shifted = diff + halfKnee;
        gainReduction = (shifted * shifted) / doubled;
    }

    gainReduction *= ratioMul;

    const double relSmoothed =
        this->releaseSmoothGR + (gainReduction - this->releaseSmoothGR) * releaseCoeff;
    if (gainReduction <= relSmoothed) {
        gainReduction = relSmoothed;
    }

    const double atkDiff = gainReduction - this->attackSmoothGR;
    this->releaseSmoothGR = gainReduction;
    const double smoothedGR = this->attackSmoothGR + atkDiff * attackCoeff;

    const double negSmoothedGR = -smoothedGR;
    const double adaptTarget = negSmoothedGR - halfThreshGR - this->adaptiveGainState;
    this->attackSmoothGR = smoothedGR;

    this->adaptiveGainState = this->adaptiveGainState + adaptTarget * this->adapt2;

    if (this->autoGain) {
        if (!this->noClip) {
            const double makeupGain = this->adaptiveGainState + halfThreshGR;
            return std::exp(negSmoothedGR - makeupGain);
        } else {
            double outputLevel = logInput - smoothedGR;
            double makeupGain = halfThreshGR + this->adaptiveGainState;
            const double check = outputLevel - makeupGain;
            if (check > 0.0011512704) {
                outputLevel = outputLevel - halfThreshGR;
                outputLevel = outputLevel + 0.0011512704;
                makeupGain = outputLevel + halfThreshGR;
                this->adaptiveGainState = outputLevel;
            }
            return std::exp(negSmoothedGR - makeupGain);
        }
    }

    return std::exp(this->smoothedGain - smoothedGR);
}

void FETCompressor::Reset() {
    this->smoothingCoeff = calculate_exp_something(this->samplingRate, 0.05);
    this->smoothedThreshold = this->threshold;
    this->smoothedGain = this->gain;
    this->runningPeak = 0.000001;
    this->runningRMS = 0.000001;
    this->releaseSmoothGR = 0.0;
    this->attackSmoothGR = 0.0;
    this->adaptiveGainState = 0.0;
}

void FETCompressor::SetParameter(FETCompressor::Parameter parameter, float value) {
    this->parameters[parameter] = value;

    switch (parameter) {
        case ENABLE: {
            bool newEnable = value >= 0.5;
            if (this->enable != newEnable) {
                // Reset on any transition so gain/level detector state does
                // not carry the old gain reduction into the dry signal.
                Reset();
            }
            this->enable = newEnable;
            break;
        }
        case THRESHOLD: {
            this->threshold = log(pow(10.0, (value * -60.0) / 20.0));
            break;
        }
        case RATIO: {
            this->ratio = -value;
            break;
        }
        case KNEE: {
            this->knee = log(pow(10.0, (value * 60.0) / 20));
            break;
        }
        case AUTO_KNEE: {
            this->autoKnee = value >= 0.5;
            break;
        }
        case GAIN: {
            this->gain = log(pow(10.0, (value * 60.0) / 20.0));
            break;
        }
        case AUTO_GAIN: {
            this->autoGain = value >= 0.5;
            break;
        }
        case ATTACK: {
            this->attack1 = exp(value * 7.600903 - 9.21034);
            this->attack2 =
                calculate_time_coeff(this->samplingRate, value, 7.600903, -9.21034);
            break;
        }
        case AUTO_ATTACK: {
            this->autoAttack = value >= 0.5;
            break;
        }
        case RELEASE: {
            this->release1 = exp(value * 5.991465 - 5.298317);
            this->release2 =
                calculate_time_coeff(this->samplingRate, value, 5.991465, -5.298317);
            break;
        }
        case AUTO_RELEASE: {
            this->autoRelease = value >= 0.5;
            break;
        }
        case KNEE_MULTI: {
            this->kneeMulti = value * 4.0;
            break;
        }
        case MAX_ATTACK: {
            this->maxAttack = exp(value * 7.600903 - 9.21034);
            break;
        }
        case MAX_RELEASE: {
            this->maxRelease = exp(value * 5.991465 - 5.298317);
            break;
        }
        case CREST: {
            this->crest1 = exp(value * 5.991465 - 5.298317);
            this->crest2 =
                calculate_time_coeff(this->samplingRate, value, 5.991465, -5.298317);
            break;
        }
        case ADAPT: {
            this->adapt1 = exp(value * 1.386294);
            this->adapt2 = calculate_time_coeff(this->samplingRate, value, 1.386294, 0.0);
            break;
        }
        case NO_CLIP: {
            this->noClip = value >= 0.5;
            break;
        }
    }
}

void FETCompressor::SetSamplingRate(uint32_t samplingRate) {
    this->samplingRate = samplingRate;

    for (uint32_t i = 0; i < 17; i++) {
        SetParameter(
            (FETCompressor::Parameter) i, GetParameter((FETCompressor::Parameter) i)
        );
    }

    Reset();
}
