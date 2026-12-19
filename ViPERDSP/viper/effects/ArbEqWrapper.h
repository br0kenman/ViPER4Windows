#pragma once

#include <string>
#include <vector>

// 64-bit double-precision Arbitrary Magnitude FIR EQ synthesizer (GraphicEQ).
// Computes 8192-tap Minimum-Phase (real-cepstrum Hilbert transform, matching
// EqualizerAPO64's 64-bit MPS pipeline) or 16383-tap Symmetric Linear-Phase
// impulse responses via self-contained 64-bit DoubleFft.
class ArbEqWrapper {
public:
    static std::vector<double> GenerateIRDouble(
        const std::string &eqString, double sampleRate, bool linearPhase
    );
    static std::vector<float> GenerateIR(
        const std::string &eqString, float sampleRate, bool linearPhase
    );
};
