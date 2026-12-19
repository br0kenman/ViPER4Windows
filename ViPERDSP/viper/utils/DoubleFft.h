#pragma once

#include <cstddef>
#include <cstdint>
#include <vector>

// Self-contained 64-bit IEEE-754 double-precision Real & Complex FFT engine
// with runtime-dispatched SSE2 / AVX2+FMA / AVX-512 planar butterflies.
// Zero external DLL dependencies, zero heap allocations during transform calls.
class DoubleFft {
public:
    DoubleFft() = default;
    ~DoubleFft();

    DoubleFft(const DoubleFft &) = delete;
    DoubleFft &operator=(const DoubleFft &) = delete;
    DoubleFft(DoubleFft &&other) noexcept;
    DoubleFft &operator=(DoubleFft &&other) noexcept;

    // Initialize for a real FFT of length N (power of 2, 32 <= N <= 131072).
    // Planar spectrum has (N / 2 + 1) bins: outRe[0..N/2], outIm[0..N/2].
    bool Init(uint32_t realSize);
    void Release();

    bool IsReady() const noexcept { return nReal_ != 0u; }
    uint32_t RealSize() const noexcept { return nReal_; }
    uint32_t FreqBins() const noexcept { return (nReal_ >> 1) + 1u; }

    // Forward real FFT: timeIn[0..N-1] -> planar outRe[0..N/2], outIm[0..N/2]
    // Unnormalized DFT: X[k] = sum_{n=0}^{N-1} x[n] * exp(-i * 2*pi*k*n / N).
    void ForwardReal(const double *timeIn, double *outRe, double *outIm) const noexcept;

    // Inverse real FFT (UNITY NORMALIZED):
    // planar inRe[0..N/2], inIm[0..N/2] -> timeOut[0..N-1]
    // Satisfies InverseReal(ForwardReal(x)) == x (to ~1e-14 machine precision).
    void InverseReal(const double *inRe, const double *inIm, double *timeOut) const noexcept;

    // Inverse real FFT with additional user scale factor fused into output pass.
    void InverseRealScaled(
        const double *inRe,
        const double *inIm,
        double *timeOut,
        double userScale
    ) const noexcept;

private:
    void ForwardComplexInPlace(double *re, double *im) const noexcept;

    uint32_t nReal_ = 0;
    uint32_t nHalf_ = 0; // M = N / 2

    std::vector<uint32_t> bitRev_;
    // Flattened contiguous twiddle arrays for complex stages (len >= 8)
    std::vector<double> stageWRe_;
    std::vector<double> stageWIm_;
    std::vector<size_t> stageOffset_;
    // Real unpack/pack twiddles for k = 0..M/2: cos(2*pi*k/N), sin(2*pi*k/N)
    std::vector<double> realCos_;
    std::vector<double> realSin_;

    // Preallocated 64-byte aligned scratch buffers (sized to nHalf_)
    mutable double *workRe_ = nullptr;
    mutable double *workIm_ = nullptr;
};
