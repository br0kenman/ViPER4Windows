#include "ArbEqWrapper.h"
#include "jdsp/ArbFIRGen.h"
#include <memory>
extern float *ArbitraryEqMinimumPhase(ArbitraryEq *arbEq, float fs);
extern float *ArbitraryEqLinearPhase(ArbitraryEq *arbEq, float fs);

std::vector<float> ArbEqWrapper::GenerateIR(const std::string& eqString, float sampleRate, bool linearPhase) {
    if (eqString.empty() || sampleRate < 8000.0f) return {};

    // Allocate ArbitraryEq (~320 KB) zero-initialized on the heap instead of
    // uninitialized on the audiodg.exe stack (prevents stack overflow AND
    // eliminates uninitialized arbEq->nodes free() crash!).
    auto arbEq = std::make_unique<ArbitraryEq>();
    unsigned int filterLen = InitArbitraryEq(arbEq.get(), linearPhase ? 1 : 0);

    // Convert std::string to char* since ArbitraryEqString2SortedNodes mutates it
    std::string copy = eqString;
    ArbitraryEqString2SortedNodes(arbEq.get(), &copy[0]);

    std::vector<float> result;
    if (arbEq->nodesCount > 0) {
        float *ir = linearPhase
            ? ArbitraryEqLinearPhase(arbEq.get(), sampleRate)
            : ArbitraryEqMinimumPhase(arbEq.get(), sampleRate);
        if (ir != nullptr) {
            result.assign(ir, ir + filterLen);
        }
    }

    EqNodesFree(arbEq.get());
    return result;
}
