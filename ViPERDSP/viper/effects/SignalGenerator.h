#pragma once

#include <cstdint>

/// Feature #10: Built-in Reference Signal & Acoustic Test Generator (64-bit double).
/// Injects calibrated Pink/White Noise, Sine, Log Sweep (20Hz-20kHz),
/// Polarity/L-R Check, or Sub-Bass Resonance Sweep into the ViPER DSP input.
class SignalGenerator {
public:
    enum Mode : uint32_t {
        MODE_OFF = 0,
        MODE_PINK_NOISE = 1,
        MODE_WHITE_NOISE = 2,
        MODE_SINE = 3,
        MODE_LOG_SWEEP = 4,      // 20 Hz -> 20 kHz continuous 6.0s log sweep
        MODE_POLARITY_LR = 5,    // L -> R -> In-Phase -> Out-of-Phase 4s cycle
        MODE_SUB_RESONANCE = 6,  // 20 Hz -> 160 Hz slow 8.0s sub-bass sweep
    };

    SignalGenerator();

    void Process(double *samples, uint32_t size);
    void Reset();
    void SetSamplingRate(uint32_t sr);
    void SetConfig(uint32_t mode, float freqHz, float levelDb, bool replaceAudio);

    bool IsActive() const { return mode != MODE_OFF || fadeEnv > 1e-6; }
    float GetCurrentFreqHz() const { return currentFreqHz; }

private:
    double NextWhite();
    double NextPink();

    uint32_t samplingRate;
    uint32_t mode;
    uint32_t activeMode;
    float targetFreqHz;
    float currentFreqHz;
    double targetGain;
    double fadeEnv;
    bool replaceAudio;

    double phase;
    double sweepTimeSec;
    uint64_t rngState;
    // Paul Kellet 7-stage -3 dB/oct studio Pink Noise filter state (64-bit double)
    double pkB0, pkB1, pkB2, pkB3, pkB4, pkB5, pkB6;
};
