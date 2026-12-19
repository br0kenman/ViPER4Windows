#include "ArbEqWrapper.h"
#include "../utils/DoubleFft.h"

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstdlib>
#include <cstring>

namespace {
constexpr uint32_t kFilterLen = 8192u;
constexpr uint32_t kFftSize = kFilterLen * 2u; // 16384
constexpr double kPi = 3.1415926535897932384626433832795;

struct GraphicEqNode {
    double freq;
    double gainDb;
};

std::vector<GraphicEqNode> ParseGraphicEqNodes(const std::string &eqString) {
    const char *start = eqString.c_str();
    const char *colon = std::strchr(start, ':');
    const char *p = colon ? (colon + 1) : start;

    // Parse pair-by-pair separated by ';' or newlines so a malformed/ERANGE
    // entry only drops its own pair and never shifts subsequent (freq, gain) pairs.
    std::vector<GraphicEqNode> nodes;
    nodes.reserve(128);
    while (*p != '\0') {
        const char *segStart = p;
        while (*p != '\0' && *p != ';' && *p != '\r' && *p != '\n') {
            ++p;
        }
        const char *segEnd = p;
        if (*p != '\0') ++p;

        double vals[2] = {0.0, 0.0};
        int found = 0;
        bool badToken = false;
        const char *q = segStart;
        while (q < segEnd && found < 2) {
            while (q < segEnd && (*q == ' ' || *q == '\t' || *q == ',')) ++q;
            if (q >= segEnd) break;
            char *endPtr = nullptr;
            errno = 0;
            const double val = std::strtod(q, &endPtr);
            if (endPtr == q || endPtr > segEnd) {
                badToken = true;
                break;
            }
            if (errno == ERANGE || !std::isfinite(val)) {
                badToken = true;
                break;
            }
            vals[found++] = val;
            q = endPtr;
        }
        if (!badToken && found == 2 && vals[0] >= 0.0) {
            nodes.push_back({vals[0], std::clamp(vals[1], -100.0, 48.0)});
        }
    }

    // Stable sort ascending by frequency; keep last value on duplicate frequency
    std::stable_sort(
        nodes.begin(),
        nodes.end(),
        [](const GraphicEqNode &a, const GraphicEqNode &b) { return a.freq < b.freq; }
    );
    if (nodes.size() > 1u) {
        std::vector<GraphicEqNode> dedup;
        dedup.reserve(nodes.size());
        for (const auto &n : nodes) {
            if (!dedup.empty() && std::fabs(dedup.back().freq - n.freq) < 1e-9) {
                dedup.back().gainDb = n.gainDb;
            } else {
                dedup.push_back(n);
            }
        }
        nodes.swap(dedup);
    }
    return nodes;
}

double EvalGainDbLogGrid(const std::vector<GraphicEqNode> &nodes, double freq) {
    if (nodes.empty()) return 0.0;
    if (nodes.size() == 1u) return nodes[0].gainDb;
    if (freq <= nodes.front().freq) return nodes.front().gainDb;
    if (freq >= nodes.back().freq) return nodes.back().gainDb;

    auto it = std::lower_bound(
        nodes.begin(),
        nodes.end(),
        freq,
        [](const GraphicEqNode &n, double f) { return n.freq < f; }
    );
    if (it == nodes.begin()) return nodes.front().gainDb;
    if (it == nodes.end()) return nodes.back().gainDb;

    const GraphicEqNode &right = *it;
    const GraphicEqNode &left = *(it - 1);
    if (left.gainDb == right.gainDb) return left.gainDb;

    // Monotonic frequency-grid interpolation: linear when interval starts at
    // DC (left.freq <= 0), pure log-frequency otherwise (no 2 Hz discontinuity).
    double t = 0.0;
    if (left.freq <= 0.0) {
        const double denom = right.freq - left.freq;
        if (denom <= 1e-12) return right.gainDb;
        t = std::clamp((freq - left.freq) / denom, 0.0, 1.0);
    } else {
        const double logLeft = std::log(left.freq);
        const double logRight = std::log(right.freq);
        const double denom = logRight - logLeft;
        if (denom <= 1e-12) return right.gainDb;
        t = std::clamp((std::log(freq) - logLeft) / denom, 0.0, 1.0);
    }
    return left.gainDb + t * (right.gainDb - left.gainDb);
}
} // namespace

std::vector<double> ArbEqWrapper::GenerateIRDouble(
    const std::string &eqString, double sampleRate, bool linearPhase
) {
    if (eqString.empty() || !std::isfinite(sampleRate) || sampleRate < 8000.0) {
        return {};
    }

    const std::vector<GraphicEqNode> nodes = ParseGraphicEqNodes(eqString);
    if (nodes.empty()) {
        return {};
    }

    DoubleFft fft;
    if (!fft.Init(kFftSize)) {
        return {};
    }

    const uint32_t bins = fft.FreqBins(); // kFilterLen + 1 = 8193
    std::vector<double> freqRe(bins, 0.0);
    std::vector<double> freqIm(bins, 0.0);
    std::vector<double> timeBuf(kFftSize, 0.0);

    if (linearPhase) {
        for (uint32_t i = 0; i < bins; ++i) {
            const double f = static_cast<double>(i) * sampleRate / static_cast<double>(kFftSize);
            const double db = EvalGainDbLogGrid(nodes, f);
            freqRe[i] = std::pow(10.0, db / 20.0);
            freqIm[i] = 0.0;
        }
        fft.InverseReal(freqRe.data(), freqIm.data(), timeBuf.data());

        // Symmetric zero-phase FIR (2 * kFilterLen - 1 = 16383 taps) with
        // smooth Hann edge taper (eliminates spectral Gibbs truncation ripple).
        std::vector<double> ir(kFilterLen * 2u - 1u, 0.0);
        const uint32_t center = kFilterLen - 1u;
        ir[center] = timeBuf[0];
        for (uint32_t i = 1u; i < kFilterLen; ++i) {
            const double win = 0.5 * (1.0 + std::cos(kPi * static_cast<double>(i) / static_cast<double>(kFilterLen)));
            const double v = timeBuf[i] * win;
            ir[center - i] = v;
            ir[center + i] = v;
        }
        return ir;
    }

    // 64-bit Minimum-Phase FIR synthesis via Real-Cepstrum Hilbert Transform
    // (double-precision formulation matching EqualizerAPO64's GraphicEQFilter::mps).
    const double threshold = std::pow(10.0, -100.0 / 20.0);
    const double logThreshold = std::log(threshold);

    for (uint32_t i = 0; i < bins; ++i) {
        const double f = static_cast<double>(i) * sampleRate / static_cast<double>(kFftSize);
        const double db = EvalGainDbLogGrid(nodes, f);
        const double mag = std::pow(10.0, db / 20.0);
        freqRe[i] = (mag < threshold) ? logThreshold : std::log(mag);
        freqIm[i] = 0.0;
    }

    // Step 1: Real cepstrum c[n] = IFFT(log |H(w)|)
    fft.InverseReal(freqRe.data(), freqIm.data(), timeBuf.data());

    // Step 2: Causal minimum-phase folding (double positive quefrencies, zero negative)
    for (uint32_t n = 1u; n < kFilterLen; ++n) {
        timeBuf[n] *= 2.0;
        timeBuf[kFftSize - n] = 0.0;
    }
    // n = 0 and n = kFilterLen remain unscaled

    // Step 3: Forward FFT of causal cepstrum -> log|H| + i*phi_min
    fft.ForwardReal(timeBuf.data(), freqRe.data(), freqIm.data());

    // Step 4: Complex exponential H_mp(w) = exp(re) * (cos(im) + i*sin(im))
    for (uint32_t i = 0; i < bins; ++i) {
        const double mag = std::exp(freqRe[i]);
        const double ph = (i == 0u || i == kFilterLen) ? 0.0 : freqIm[i];
        freqRe[i] = mag * std::cos(ph);
        freqIm[i] = mag * std::sin(ph);
    }

    // Step 5: Inverse FFT -> causal minimum-phase impulse response + half-Hann taper
    fft.InverseReal(freqRe.data(), freqIm.data(), timeBuf.data());

    std::vector<double> ir(kFilterLen, 0.0);
    for (uint32_t i = 0; i < kFilterLen; ++i) {
        const double win = 0.5 * (1.0 + std::cos(kPi * static_cast<double>(i) / static_cast<double>(kFilterLen)));
        ir[i] = timeBuf[i] * win;
    }
    return ir;
}

std::vector<float> ArbEqWrapper::GenerateIR(
    const std::string &eqString, float sampleRate, bool linearPhase
) {
    const std::vector<double> ir = GenerateIRDouble(
        eqString, static_cast<double>(sampleRate), linearPhase
    );
    std::vector<float> out(ir.size());
    for (size_t i = 0; i < ir.size(); ++i) {
        out[i] = static_cast<float>(ir[i]);
    }
    return out;
}
