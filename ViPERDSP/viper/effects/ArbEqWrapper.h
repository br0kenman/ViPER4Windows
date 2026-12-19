#pragma once
#include <string>
#include <vector>

class ArbEqWrapper {
public:
    static std::vector<float> GenerateIR(const std::string& eqString, float sampleRate, bool linearPhase);
};
