#pragma once

#include <cstdint>

class SoftwareLimiter {
public:
    enum DitherMode : uint32_t {
        DITHER_OFF = 0,
        DITHER_TPDF_24 = 1,
        DITHER_TPDF_16 = 2,
        DITHER_SHAPED_16 = 3,
    };

    SoftwareLimiter();

    float Process(float sample);
    // Stereo-linked lookahead limiter with optional 4x True-Peak ISP detection
    // and studio TPDF / E-weighted noise-shaped dither.
    void ProcessStereo(float &left, float &right);
    void Reset();
    void SetGate(float gate);
    void SetSamplingRate(uint32_t samplingRate);
    void SetTruePeakMode(bool enabled);
    void SetDitherMode(uint32_t mode);

    float GetTruePeakLinearL() const { return lastTruePeakL; }
    float GetTruePeakLinearR() const { return lastTruePeakR; }
    float GetGainReductionDb() const { return lastGrDb; }

private:
    float Detect4xTruePeak(float x, float (&hist)[4]);
    float ApplyDither(float sample, int ch);
    float NextUniformNoise();

    float gate;
    float targetGain;
    float gainEnvelope;
    float smoothedGain;
    float releaseCoeff;
    float arr256[256];
    float arr256R[256];
    float arr512[512];
    uint32_t writeIndex;
    uint32_t samplingRate;
    bool ready;

    // 4x True-Peak ISP detector state
    bool truePeakEnabled;
    float tpHistL[4];
    float tpHistR[4];
    float lastTruePeakL;
    float lastTruePeakR;
    float lastGrDb;

    // TPDF & 3rd-order E-weighted Noise Shaping Dither state
    uint32_t ditherMode;
    uint64_t rngState;
    float errHist[2][3];
};
