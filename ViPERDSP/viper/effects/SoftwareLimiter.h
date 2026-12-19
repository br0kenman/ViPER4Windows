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

    double Process(double sample);
    // 64-bit double stereo-linked lookahead limiter with 4x True-Peak ISP
    // detection and studio TPDF / E-weighted noise-shaped dither.
    void ProcessStereo(double &left, double &right);
    void Reset();
    void SetGate(float gate);
    void SetSamplingRate(uint32_t samplingRate);
    void SetTruePeakMode(bool enabled);
    void SetDitherMode(uint32_t mode);

    float GetTruePeakLinearL() const { return static_cast<float>(lastTruePeakL); }
    float GetTruePeakLinearR() const { return static_cast<float>(lastTruePeakR); }
    float GetGainReductionDb() const { return static_cast<float>(lastGrDb); }

private:
    double Detect4xTruePeak(double x, double (&hist)[4]);
    double ApplyDither(double sample, int ch);
    double NextUniformNoise();

    double gate;
    double targetGain;
    double gainEnvelope;
    double smoothedGain;
    double releaseCoeff;
    double arr256[256];
    double arr256R[256];
    double arr512[512];
    uint32_t writeIndex;
    uint32_t samplingRate;
    bool ready;

    // 4x True-Peak ISP detector state (pre-lookahead + post-limiter output meter)
    bool truePeakEnabled;
    double tpHistL[4];
    double tpHistR[4];
    double postTpHistL[4];
    double postTpHistR[4];
    double tpMeterDecay;
    double lastTruePeakL;
    double lastTruePeakR;
    double lastGrDb;

    // TPDF & 3rd-order E-weighted Noise Shaping Dither state
    uint32_t ditherMode;
    uint64_t rngState;
    double errHist[2][3];
};
