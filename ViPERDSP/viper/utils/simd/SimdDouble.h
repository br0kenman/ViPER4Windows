#pragma once

#include <cstddef>
#include <cstdint>

namespace SimdDouble {

enum class SimdTier : uint32_t {
    Sse2 = 0,
    Avx2 = 1,
    Avx512 = 2,
    Neon = 3,
};

struct CpuIdBits {
    uint32_t maxLeaf = 0;
    uint32_t leaf1Ecx = 0;
    uint32_t leaf7Ebx = 0;
    uint64_t xcr0 = 0;
};

// Pure deterministic ISA selector (exposed for unit tests with mocked masks).
// Enforces the FULL MSVC /arch:AVX2 (AVX+FMA+F16C+AVX2+BMI1+BMI2+XCR0[2:1])
// and /arch:AVX512 (+AVX512F+DQ+CD+BW+VL+XCR0[7:5]) feature sets so isolated
// per-TU /arch objects can never trigger STATUS_ILLEGAL_INSTRUCTION.
SimdTier SelectSimdTier(const CpuIdBits &bits) noexcept;

// Cached runtime CPUID + OSXSAVE (_xgetbv) detection.
SimdTier DetectSimdTier() noexcept;
const char *SimdTierName(SimdTier tier) noexcept;

// 64-byte aligned heap allocation helpers (AVX-512 / cache-line friendly).
double *AlignedAllocDouble(size_t count) noexcept;
void AlignedFreeDouble(void *ptr) noexcept;

// High-level runtime-dispatched 64-bit double audio & FFT kernels
// (adapted in spirit from TheFireKahuna/equalizerAPO64 with safe runtime dispatch).
void ConvertFloatToDouble(double *dst, const float *src, size_t count) noexcept;
void ConvertDoubleToFloat(float *dst, const double *src, size_t count) noexcept;
void ScaleDouble(double *buf, size_t count, double gain) noexcept;
void PanStereoDouble(double *interleaved, size_t frames, double gainL, double gainR) noexcept;
void ZeroDouble(double *dst, size_t count) noexcept;
void AddDouble(double *dst, const double *src, size_t count) noexcept;

// Planar complex multiply-accumulate:
//   yRe[i] += xRe[i] * hRe[i] - xIm[i] * hIm[i]
//   yIm[i] += xRe[i] * hIm[i] + xIm[i] * hRe[i]
void ComplexMacPlanarDouble(
    double *yRe,
    double *yIm,
    const double *xRe,
    const double *xIm,
    const double *hRe,
    const double *hIm,
    size_t count
) noexcept;

// Contiguous radix-2 planar FFT butterfly inner loop (j = 0..halfStep-1):
//   tRe = vRe * wRe - vIm * wIm
//   tIm = vRe * wIm + vIm * wRe
//   u' = u + t, v' = u - t
void FftButterflyPlanarDouble(
    double *uRe,
    double *uIm,
    double *vRe,
    double *vIm,
    const double *wRe,
    const double *wIm,
    size_t halfStep
) noexcept;

} // namespace SimdDouble

// Explicit per-ISA C ABI kernels (zero-STL, /GL- isolated TUs on MSVC)
// exposed directly for forced-ISA equivalence tests.
extern "C" {
void v4w_simd_f32_to_f64_sse2(double *dst, const float *src, size_t count) noexcept;
void v4w_simd_f64_to_f32_sse2(float *dst, const double *src, size_t count) noexcept;
void v4w_simd_scale_f64_sse2(double *buf, size_t count, double gain) noexcept;
void v4w_simd_pan_stereo_f64_sse2(double *interleaved, size_t frames, double gainL, double gainR) noexcept;
void v4w_simd_zero_f64_sse2(double *dst, size_t count) noexcept;
void v4w_simd_add_f64_sse2(double *dst, const double *src, size_t count) noexcept;
void v4w_simd_complex_mac_planar_f64_sse2(
    double *yRe, double *yIm,
    const double *xRe, const double *xIm,
    const double *hRe, const double *hIm,
    size_t count
) noexcept;
void v4w_simd_fft_butterfly_f64_sse2(
    double *uRe, double *uIm,
    double *vRe, double *vIm,
    const double *wRe, const double *wIm,
    size_t halfStep
) noexcept;

#if defined(_M_X64) || defined(__x86_64__)
void v4w_simd_f32_to_f64_avx2(double *dst, const float *src, size_t count) noexcept;
void v4w_simd_f64_to_f32_avx2(float *dst, const double *src, size_t count) noexcept;
void v4w_simd_scale_f64_avx2(double *buf, size_t count, double gain) noexcept;
void v4w_simd_pan_stereo_f64_avx2(double *interleaved, size_t frames, double gainL, double gainR) noexcept;
void v4w_simd_zero_f64_avx2(double *dst, size_t count) noexcept;
void v4w_simd_add_f64_avx2(double *dst, const double *src, size_t count) noexcept;
void v4w_simd_complex_mac_planar_f64_avx2(
    double *yRe, double *yIm,
    const double *xRe, const double *xIm,
    const double *hRe, const double *hIm,
    size_t count
) noexcept;
void v4w_simd_fft_butterfly_f64_avx2(
    double *uRe, double *uIm,
    double *vRe, double *vIm,
    const double *wRe, const double *wIm,
    size_t halfStep
) noexcept;

void v4w_simd_f32_to_f64_avx512(double *dst, const float *src, size_t count) noexcept;
void v4w_simd_f64_to_f32_avx512(float *dst, const double *src, size_t count) noexcept;
void v4w_simd_scale_f64_avx512(double *buf, size_t count, double gain) noexcept;
void v4w_simd_pan_stereo_f64_avx512(double *interleaved, size_t frames, double gainL, double gainR) noexcept;
void v4w_simd_zero_f64_avx512(double *dst, size_t count) noexcept;
void v4w_simd_add_f64_avx512(double *dst, const double *src, size_t count) noexcept;
void v4w_simd_complex_mac_planar_f64_avx512(
    double *yRe, double *yIm,
    const double *xRe, const double *xIm,
    const double *hRe, const double *hIm,
    size_t count
) noexcept;
void v4w_simd_fft_butterfly_f64_avx512(
    double *uRe, double *uIm,
    double *vRe, double *vIm,
    const double *wRe, const double *wIm,
    size_t halfStep
) noexcept;
#endif

#if defined(_M_ARM64) || defined(__aarch64__)
void v4w_simd_f32_to_f64_neon(double *dst, const float *src, size_t count) noexcept;
void v4w_simd_f64_to_f32_neon(float *dst, const double *src, size_t count) noexcept;
void v4w_simd_scale_f64_neon(double *buf, size_t count, double gain) noexcept;
void v4w_simd_pan_stereo_f64_neon(double *interleaved, size_t frames, double gainL, double gainR) noexcept;
void v4w_simd_zero_f64_neon(double *dst, size_t count) noexcept;
void v4w_simd_add_f64_neon(double *dst, const double *src, size_t count) noexcept;
void v4w_simd_complex_mac_planar_f64_neon(
    double *yRe, double *yIm,
    const double *xRe, const double *xIm,
    const double *hRe, const double *hIm,
    size_t count
) noexcept;
void v4w_simd_fft_butterfly_f64_neon(
    double *uRe, double *uIm,
    double *vRe, double *vIm,
    const double *wRe, const double *wIm,
    size_t halfStep
) noexcept;
#endif
}
