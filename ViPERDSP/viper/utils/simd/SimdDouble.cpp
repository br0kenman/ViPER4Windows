#include "SimdDouble.h"

#include <cstdlib>
#include <cstring>

#if defined(_MSC_VER)
#include <intrin.h>
#include <malloc.h>
#elif defined(__x86_64__)
#include <cpuid.h>
#include <immintrin.h>
#endif

#if defined(_M_ARM64) || defined(_M_ARM64EC) || defined(__aarch64__)
#if defined(_MSC_VER)
#include <arm64_neon.h>
#else
#include <arm_neon.h>
#endif
#elif defined(_M_X64) || defined(__x86_64__)
#include <emmintrin.h>
#endif

namespace SimdDouble {

namespace {

CpuIdBits QueryHostCpuId() noexcept {
    CpuIdBits bits{};
#if defined(_MSC_VER) && defined(_M_X64)
    int regs[4] = {};
    __cpuid(regs, 0);
    bits.maxLeaf = static_cast<uint32_t>(regs[0]);
    if (bits.maxLeaf >= 1u) {
        __cpuid(regs, 1);
        bits.leaf1Ecx = static_cast<uint32_t>(regs[2]);
        // Only execute XGETBV when CPUID reports OSXSAVE (leaf 1 ECX bit 27)
        if ((bits.leaf1Ecx & (1u << 27)) != 0u) {
            bits.xcr0 = _xgetbv(0);
        }
    }
    if (bits.maxLeaf >= 7u) {
        __cpuidex(regs, 7, 0);
        bits.leaf7Ebx = static_cast<uint32_t>(regs[1]);
    }
#elif defined(__x86_64__) && (defined(__GNUC__) || defined(__clang__))
    unsigned int eax = 0, ebx = 0, ecx = 0, edx = 0;
    if (__get_cpuid(0, &eax, &ebx, &ecx, &edx)) {
        bits.maxLeaf = eax;
        if (bits.maxLeaf >= 1u && __get_cpuid(1, &eax, &ebx, &ecx, &edx)) {
            bits.leaf1Ecx = ecx;
            if ((bits.leaf1Ecx & (1u << 27)) != 0u) {
                unsigned int lo = 0, hi = 0;
                __asm__ __volatile__("xgetbv" : "=a"(lo), "=d"(hi) : "c"(0));
                bits.xcr0 = (static_cast<uint64_t>(hi) << 32) | lo;
            }
        }
        if (bits.maxLeaf >= 7u && __get_cpuid_count(7, 0, &eax, &ebx, &ecx, &edx)) {
            bits.leaf7Ebx = ebx;
        }
    }
#endif
    return bits;
}

} // namespace

SimdTier SelectSimdTier(const CpuIdBits &bits) noexcept {
    constexpr uint32_t kLeaf1Avx2Req =
        (1u << 12) | // FMA3
        (1u << 27) | // OSXSAVE
        (1u << 28) | // AVX
        (1u << 29);  // F16C
    constexpr uint32_t kLeaf7Avx2Req =
        (1u << 3) |  // BMI1
        (1u << 5) |  // AVX2
        (1u << 8);   // BMI2
    constexpr uint64_t kXcr0AvxReq = 0x06ull; // XMM (bit 1) + YMM (bit 2)

    if (bits.maxLeaf < 7u) return SimdTier::Sse2;
    if ((bits.leaf1Ecx & kLeaf1Avx2Req) != kLeaf1Avx2Req) return SimdTier::Sse2;
    if ((bits.xcr0 & kXcr0AvxReq) != kXcr0AvxReq) return SimdTier::Sse2;
    if ((bits.leaf7Ebx & kLeaf7Avx2Req) != kLeaf7Avx2Req) return SimdTier::Sse2;

    // MSVC /arch:AVX512 emits AVX512F + DQ + CD + BW + VL and uses opmask/ZMM state.
    constexpr uint32_t kLeaf7Avx512Req =
        (1u << 16) | // AVX512F
        (1u << 17) | // AVX512DQ
        (1u << 28) | // AVX512CD
        (1u << 30) | // AVX512BW
        (1u << 31);  // AVX512VL
    constexpr uint64_t kXcr0Avx512Req = 0xE6ull; // XMM + YMM + opmask(5) + ZMM_Hi256(6) + Hi16_ZMM(7)

    if ((bits.xcr0 & kXcr0Avx512Req) == kXcr0Avx512Req
        && (bits.leaf7Ebx & kLeaf7Avx512Req) == kLeaf7Avx512Req) {
        return SimdTier::Avx512;
    }
    return SimdTier::Avx2;
}

SimdTier DetectSimdTier() noexcept {
#if defined(_M_ARM64) || defined(__aarch64__)
    return SimdTier::Neon;
#else
    static const SimdTier cached = SelectSimdTier(QueryHostCpuId());
    return cached;
#endif
}

const char *SimdTierName(SimdTier tier) noexcept {
    switch (tier) {
        case SimdTier::Neon: return "ARM64 NEON";
        case SimdTier::Avx512: return "AVX-512";
        case SimdTier::Avx2: return "AVX2+FMA";
        case SimdTier::Sse2:
        default: return "SSE2";
    }
}

double *AlignedAllocDouble(size_t count) noexcept {
    if (count == 0u) return nullptr;
    if (count > (static_cast<size_t>(-1) / sizeof(double))) return nullptr;
    const size_t bytes = count * sizeof(double);
#if defined(_MSC_VER) || defined(_WIN32)
    return static_cast<double *>(_aligned_malloc(bytes, 64u));
#else
    void *ptr = nullptr;
    if (posix_memalign(&ptr, 64u, bytes) != 0) return nullptr;
    return static_cast<double *>(ptr);
#endif
}

void AlignedFreeDouble(void *ptr) noexcept {
    if (!ptr) return;
#if defined(_MSC_VER) || defined(_WIN32)
    _aligned_free(ptr);
#else
    free(ptr);
#endif
}

void ConvertFloatToDouble(double *dst, const float *src, size_t count) noexcept {
    if (!dst || !src || count == 0u) return;
#if defined(_M_X64) || defined(__x86_64__)
    switch (DetectSimdTier()) {
        case SimdTier::Avx512:
            v4w_simd_f32_to_f64_avx512(dst, src, count);
            return;
        case SimdTier::Avx2:
            v4w_simd_f32_to_f64_avx2(dst, src, count);
            return;
        case SimdTier::Sse2:
        default:
            v4w_simd_f32_to_f64_sse2(dst, src, count);
            return;
    }
#elif defined(_M_ARM64) || defined(__aarch64__)
    v4w_simd_f32_to_f64_neon(dst, src, count);
#else
    v4w_simd_f32_to_f64_sse2(dst, src, count);
#endif
}

void ConvertDoubleToFloat(float *dst, const double *src, size_t count) noexcept {
    if (!dst || !src || count == 0u) return;
#if defined(_M_X64) || defined(__x86_64__)
    switch (DetectSimdTier()) {
        case SimdTier::Avx512:
            v4w_simd_f64_to_f32_avx512(dst, src, count);
            return;
        case SimdTier::Avx2:
            v4w_simd_f64_to_f32_avx2(dst, src, count);
            return;
        case SimdTier::Sse2:
        default:
            v4w_simd_f64_to_f32_sse2(dst, src, count);
            return;
    }
#elif defined(_M_ARM64) || defined(__aarch64__)
    v4w_simd_f64_to_f32_neon(dst, src, count);
#else
    v4w_simd_f64_to_f32_sse2(dst, src, count);
#endif
}

void ScaleDouble(double *buf, size_t count, double gain) noexcept {
    if (!buf || count == 0u) return;
#if defined(_M_X64) || defined(__x86_64__)
    switch (DetectSimdTier()) {
        case SimdTier::Avx512:
            v4w_simd_scale_f64_avx512(buf, count, gain);
            return;
        case SimdTier::Avx2:
            v4w_simd_scale_f64_avx2(buf, count, gain);
            return;
        case SimdTier::Sse2:
        default:
            v4w_simd_scale_f64_sse2(buf, count, gain);
            return;
    }
#elif defined(_M_ARM64) || defined(__aarch64__)
    v4w_simd_scale_f64_neon(buf, count, gain);
#else
    v4w_simd_scale_f64_sse2(buf, count, gain);
#endif
}

void PanStereoDouble(double *interleaved, size_t frames, double gainL, double gainR) noexcept {
    if (!interleaved || frames == 0u || frames > (static_cast<size_t>(-1) / 2u)) return;
#if defined(_M_X64) || defined(__x86_64__)
    switch (DetectSimdTier()) {
        case SimdTier::Avx512:
            v4w_simd_pan_stereo_f64_avx512(interleaved, frames, gainL, gainR);
            return;
        case SimdTier::Avx2:
            v4w_simd_pan_stereo_f64_avx2(interleaved, frames, gainL, gainR);
            return;
        case SimdTier::Sse2:
        default:
            v4w_simd_pan_stereo_f64_sse2(interleaved, frames, gainL, gainR);
            return;
    }
#elif defined(_M_ARM64) || defined(__aarch64__)
    v4w_simd_pan_stereo_f64_neon(interleaved, frames, gainL, gainR);
#else
    v4w_simd_pan_stereo_f64_sse2(interleaved, frames, gainL, gainR);
#endif
}

void ZeroDouble(double *dst, size_t count) noexcept {
    if (!dst || count == 0u) return;
#if defined(_M_X64) || defined(__x86_64__)
    switch (DetectSimdTier()) {
        case SimdTier::Avx512:
            v4w_simd_zero_f64_avx512(dst, count);
            return;
        case SimdTier::Avx2:
            v4w_simd_zero_f64_avx2(dst, count);
            return;
        case SimdTier::Sse2:
        default:
            v4w_simd_zero_f64_sse2(dst, count);
            return;
    }
#elif defined(_M_ARM64) || defined(__aarch64__)
    v4w_simd_zero_f64_neon(dst, count);
#else
    v4w_simd_zero_f64_sse2(dst, count);
#endif
}

void AddDouble(double *dst, const double *src, size_t count) noexcept {
    if (!dst || !src || count == 0u) return;
#if defined(_M_X64) || defined(__x86_64__)
    switch (DetectSimdTier()) {
        case SimdTier::Avx512:
            v4w_simd_add_f64_avx512(dst, src, count);
            return;
        case SimdTier::Avx2:
            v4w_simd_add_f64_avx2(dst, src, count);
            return;
        case SimdTier::Sse2:
        default:
            v4w_simd_add_f64_sse2(dst, src, count);
            return;
    }
#elif defined(_M_ARM64) || defined(__aarch64__)
    v4w_simd_add_f64_neon(dst, src, count);
#else
    v4w_simd_add_f64_sse2(dst, src, count);
#endif
}

void ComplexMacPlanarDouble(
    double *yRe,
    double *yIm,
    const double *xRe,
    const double *xIm,
    const double *hRe,
    const double *hIm,
    size_t count
) noexcept {
    if (!yRe || !yIm || !xRe || !xIm || !hRe || !hIm || count == 0u) return;
#if defined(_M_X64) || defined(__x86_64__)
    switch (DetectSimdTier()) {
        case SimdTier::Avx512:
            v4w_simd_complex_mac_planar_f64_avx512(yRe, yIm, xRe, xIm, hRe, hIm, count);
            return;
        case SimdTier::Avx2:
            v4w_simd_complex_mac_planar_f64_avx2(yRe, yIm, xRe, xIm, hRe, hIm, count);
            return;
        case SimdTier::Sse2:
        default:
            v4w_simd_complex_mac_planar_f64_sse2(yRe, yIm, xRe, xIm, hRe, hIm, count);
            return;
    }
#elif defined(_M_ARM64) || defined(__aarch64__)
    v4w_simd_complex_mac_planar_f64_neon(yRe, yIm, xRe, xIm, hRe, hIm, count);
#else
    v4w_simd_complex_mac_planar_f64_sse2(yRe, yIm, xRe, xIm, hRe, hIm, count);
#endif
}

void FftButterflyPlanarDouble(
    double *uRe,
    double *uIm,
    double *vRe,
    double *vIm,
    const double *wRe,
    const double *wIm,
    size_t halfStep
) noexcept {
    if (!uRe || !uIm || !vRe || !vIm || !wRe || !wIm || halfStep == 0u) return;
#if defined(_M_X64) || defined(__x86_64__)
    switch (DetectSimdTier()) {
        case SimdTier::Avx512:
            v4w_simd_fft_butterfly_f64_avx512(uRe, uIm, vRe, vIm, wRe, wIm, halfStep);
            return;
        case SimdTier::Avx2:
            v4w_simd_fft_butterfly_f64_avx2(uRe, uIm, vRe, vIm, wRe, wIm, halfStep);
            return;
        case SimdTier::Sse2:
        default:
            v4w_simd_fft_butterfly_f64_sse2(uRe, uIm, vRe, vIm, wRe, wIm, halfStep);
            return;
    }
#elif defined(_M_ARM64) || defined(__aarch64__)
    v4w_simd_fft_butterfly_f64_neon(uRe, uIm, vRe, vIm, wRe, wIm, halfStep);
#else
    v4w_simd_fft_butterfly_f64_sse2(uRe, uIm, vRe, vIm, wRe, wIm, halfStep);
#endif
}

} // namespace SimdDouble

// ============================================================================
// Pure SSE2 baseline kernels (guaranteed available on all x86-64 CPUs, zero FMA)
// ============================================================================
extern "C" {

void v4w_simd_f32_to_f64_sse2(double *dst, const float *src, size_t count) noexcept {
    size_t i = 0;
#if defined(_M_X64) || defined(__x86_64__)
    for (; i + 4u <= count; i += 4u) {
        const __m128 f4 = _mm_loadu_ps(src + i);
        const __m128d lo = _mm_cvtps_pd(f4);
        const __m128d hi = _mm_cvtps_pd(_mm_movehl_ps(f4, f4));
        _mm_storeu_pd(dst + i, lo);
        _mm_storeu_pd(dst + i + 2u, hi);
    }
#endif
    for (; i < count; ++i) {
        dst[i] = static_cast<double>(src[i]);
    }
}

void v4w_simd_f64_to_f32_sse2(float *dst, const double *src, size_t count) noexcept {
    size_t i = 0;
#if defined(_M_X64) || defined(__x86_64__)
    for (; i + 4u <= count; i += 4u) {
        const __m128 lo = _mm_cvtpd_ps(_mm_loadu_pd(src + i));
        const __m128 hi = _mm_cvtpd_ps(_mm_loadu_pd(src + i + 2u));
        const __m128 f4 = _mm_movelh_ps(lo, hi);
        _mm_storeu_ps(dst + i, f4);
    }
#endif
    for (; i < count; ++i) {
        dst[i] = static_cast<float>(src[i]);
    }
}

void v4w_simd_scale_f64_sse2(double *buf, size_t count, double gain) noexcept {
    size_t i = 0;
#if defined(_M_X64) || defined(__x86_64__)
    const __m128d g = _mm_set1_pd(gain);
    for (; i + 2u <= count; i += 2u) {
        _mm_storeu_pd(buf + i, _mm_mul_pd(_mm_loadu_pd(buf + i), g));
    }
#endif
    for (; i < count; ++i) {
        buf[i] *= gain;
    }
}

void v4w_simd_pan_stereo_f64_sse2(double *interleaved, size_t frames, double gainL, double gainR) noexcept {
    size_t f = 0;
#if defined(_M_X64) || defined(__x86_64__)
    const __m128d g = _mm_set_pd(gainR, gainL);
    for (; f < frames; ++f) {
        double *p = interleaved + (f << 1);
        _mm_storeu_pd(p, _mm_mul_pd(_mm_loadu_pd(p), g));
    }
#else
    for (; f < frames; ++f) {
        interleaved[f * 2u] *= gainL;
        interleaved[f * 2u + 1u] *= gainR;
    }
#endif
}

void v4w_simd_zero_f64_sse2(double *dst, size_t count) noexcept {
    size_t i = 0;
#if defined(_M_X64) || defined(__x86_64__)
    const __m128d z = _mm_setzero_pd();
    for (; i + 2u <= count; i += 2u) {
        _mm_storeu_pd(dst + i, z);
    }
#endif
    for (; i < count; ++i) {
        dst[i] = 0.0;
    }
}

void v4w_simd_add_f64_sse2(double *dst, const double *src, size_t count) noexcept {
    size_t i = 0;
#if defined(_M_X64) || defined(__x86_64__)
    for (; i + 2u <= count; i += 2u) {
        _mm_storeu_pd(dst + i, _mm_add_pd(_mm_loadu_pd(dst + i), _mm_loadu_pd(src + i)));
    }
#endif
    for (; i < count; ++i) {
        dst[i] += src[i];
    }
}

void v4w_simd_complex_mac_planar_f64_sse2(
    double *yRe, double *yIm,
    const double *xRe, const double *xIm,
    const double *hRe, const double *hIm,
    size_t count
) noexcept {
    size_t i = 0;
#if defined(_M_X64) || defined(__x86_64__)
    for (; i + 2u <= count; i += 2u) {
        const __m128d xr = _mm_loadu_pd(xRe + i);
        const __m128d xi = _mm_loadu_pd(xIm + i);
        const __m128d hr = _mm_loadu_pd(hRe + i);
        const __m128d hi = _mm_loadu_pd(hIm + i);
        const __m128d yr = _mm_loadu_pd(yRe + i);
        const __m128d yi = _mm_loadu_pd(yIm + i);

        const __m128d reProd = _mm_sub_pd(_mm_mul_pd(xr, hr), _mm_mul_pd(xi, hi));
        const __m128d imProd = _mm_add_pd(_mm_mul_pd(xr, hi), _mm_mul_pd(xi, hr));

        _mm_storeu_pd(yRe + i, _mm_add_pd(yr, reProd));
        _mm_storeu_pd(yIm + i, _mm_add_pd(yi, imProd));
    }
#endif
    for (; i < count; ++i) {
        yRe[i] += xRe[i] * hRe[i] - xIm[i] * hIm[i];
        yIm[i] += xRe[i] * hIm[i] + xIm[i] * hRe[i];
    }
}

void v4w_simd_fft_butterfly_f64_sse2(
    double *uRe, double *uIm,
    double *vRe, double *vIm,
    const double *wRe, const double *wIm,
    size_t halfStep
) noexcept {
    size_t j = 0;
#if defined(_M_X64) || defined(__x86_64__)
    for (; j + 2u <= halfStep; j += 2u) {
        const __m128d ur = _mm_loadu_pd(uRe + j);
        const __m128d ui = _mm_loadu_pd(uIm + j);
        const __m128d vr = _mm_loadu_pd(vRe + j);
        const __m128d vi = _mm_loadu_pd(vIm + j);
        const __m128d wr = _mm_loadu_pd(wRe + j);
        const __m128d wi = _mm_loadu_pd(wIm + j);

        const __m128d tr = _mm_sub_pd(_mm_mul_pd(vr, wr), _mm_mul_pd(vi, wi));
        const __m128d ti = _mm_add_pd(_mm_mul_pd(vr, wi), _mm_mul_pd(vi, wr));

        _mm_storeu_pd(uRe + j, _mm_add_pd(ur, tr));
        _mm_storeu_pd(uIm + j, _mm_add_pd(ui, ti));
        _mm_storeu_pd(vRe + j, _mm_sub_pd(ur, tr));
        _mm_storeu_pd(vIm + j, _mm_sub_pd(ui, ti));
    }
#endif
    for (; j < halfStep; ++j) {
        const double ur = uRe[j];
        const double ui = uIm[j];
        const double vr = vRe[j];
        const double vi = vIm[j];
        const double wr = wRe[j];
        const double wi = wIm[j];
        const double tr = vr * wr - vi * wi;
        const double ti = vr * wi + vi * wr;
        uRe[j] = ur + tr;
        uIm[j] = ui + ti;
        vRe[j] = ur - tr;
        vIm[j] = ui - ti;
    }
}

#if defined(_M_ARM64) || defined(__aarch64__)
// ============================================================================
// Native ARM64 NEON 64-bit IEEE-754 double + FMA kernels (AArch64 ASIMD)
// ============================================================================

void v4w_simd_f32_to_f64_neon(double *dst, const float *src, size_t count) noexcept {
    size_t i = 0;
    for (; i + 4u <= count; i += 4u) {
        const float32x2_t f0 = vld1_f32(src + i);
        const float32x2_t f1 = vld1_f32(src + i + 2u);
        vst1q_f64(dst + i, vcvt_f64_f32(f0));
        vst1q_f64(dst + i + 2u, vcvt_f64_f32(f1));
    }
    for (; i + 2u <= count; i += 2u) {
        vst1q_f64(dst + i, vcvt_f64_f32(vld1_f32(src + i)));
    }
    for (; i < count; ++i) {
        dst[i] = static_cast<double>(src[i]);
    }
}

void v4w_simd_f64_to_f32_neon(float *dst, const double *src, size_t count) noexcept {
    size_t i = 0;
    for (; i + 4u <= count; i += 4u) {
        const float64x2_t d0 = vld1q_f64(src + i);
        const float64x2_t d1 = vld1q_f64(src + i + 2u);
        vst1_f32(dst + i, vcvt_f32_f64(d0));
        vst1_f32(dst + i + 2u, vcvt_f32_f64(d1));
    }
    for (; i + 2u <= count; i += 2u) {
        vst1_f32(dst + i, vcvt_f32_f64(vld1q_f64(src + i)));
    }
    for (; i < count; ++i) {
        dst[i] = static_cast<float>(src[i]);
    }
}

void v4w_simd_scale_f64_neon(double *buf, size_t count, double gain) noexcept {
    size_t i = 0;
    const float64x2_t g = vdupq_n_f64(gain);
    for (; i + 4u <= count; i += 4u) {
        vst1q_f64(buf + i, vmulq_f64(vld1q_f64(buf + i), g));
        vst1q_f64(buf + i + 2u, vmulq_f64(vld1q_f64(buf + i + 2u), g));
    }
    for (; i + 2u <= count; i += 2u) {
        vst1q_f64(buf + i, vmulq_f64(vld1q_f64(buf + i), g));
    }
    for (; i < count; ++i) {
        buf[i] *= gain;
    }
}

void v4w_simd_pan_stereo_f64_neon(double *interleaved, size_t frames, double gainL, double gainR) noexcept {
    alignas(16) const double gains[2] = {gainL, gainR};
    const float64x2_t g = vld1q_f64(gains);
    for (size_t f = 0; f < frames; ++f) {
        double *p = interleaved + (f << 1);
        vst1q_f64(p, vmulq_f64(vld1q_f64(p), g));
    }
}

void v4w_simd_zero_f64_neon(double *dst, size_t count) noexcept {
    size_t i = 0;
    const float64x2_t z = vdupq_n_f64(0.0);
    for (; i + 4u <= count; i += 4u) {
        vst1q_f64(dst + i, z);
        vst1q_f64(dst + i + 2u, z);
    }
    for (; i + 2u <= count; i += 2u) {
        vst1q_f64(dst + i, z);
    }
    for (; i < count; ++i) {
        dst[i] = 0.0;
    }
}

void v4w_simd_add_f64_neon(double *dst, const double *src, size_t count) noexcept {
    size_t i = 0;
    for (; i + 4u <= count; i += 4u) {
        vst1q_f64(dst + i, vaddq_f64(vld1q_f64(dst + i), vld1q_f64(src + i)));
        vst1q_f64(dst + i + 2u, vaddq_f64(vld1q_f64(dst + i + 2u), vld1q_f64(src + i + 2u)));
    }
    for (; i + 2u <= count; i += 2u) {
        vst1q_f64(dst + i, vaddq_f64(vld1q_f64(dst + i), vld1q_f64(src + i)));
    }
    for (; i < count; ++i) {
        dst[i] += src[i];
    }
}

void v4w_simd_complex_mac_planar_f64_neon(
    double *yRe, double *yIm,
    const double *xRe, const double *xIm,
    const double *hRe, const double *hIm,
    size_t count
) noexcept {
    size_t i = 0;
    for (; i + 2u <= count; i += 2u) {
        const float64x2_t xr = vld1q_f64(xRe + i);
        const float64x2_t xi = vld1q_f64(xIm + i);
        const float64x2_t hr = vld1q_f64(hRe + i);
        const float64x2_t hi = vld1q_f64(hIm + i);
        const float64x2_t yr = vld1q_f64(yRe + i);
        const float64x2_t yi = vld1q_f64(yIm + i);

        const float64x2_t outRe = vfmsq_f64(vfmaq_f64(yr, xr, hr), xi, hi);
        const float64x2_t outIm = vfmaq_f64(vfmaq_f64(yi, xr, hi), xi, hr);
        vst1q_f64(yRe + i, outRe);
        vst1q_f64(yIm + i, outIm);
    }
    for (; i < count; ++i) {
        yRe[i] += xRe[i] * hRe[i] - xIm[i] * hIm[i];
        yIm[i] += xRe[i] * hIm[i] + xIm[i] * hRe[i];
    }
}

void v4w_simd_fft_butterfly_f64_neon(
    double *uRe, double *uIm,
    double *vRe, double *vIm,
    const double *wRe, const double *wIm,
    size_t halfStep
) noexcept {
    size_t j = 0;
    for (; j + 2u <= halfStep; j += 2u) {
        const float64x2_t ur = vld1q_f64(uRe + j);
        const float64x2_t ui = vld1q_f64(uIm + j);
        const float64x2_t vr = vld1q_f64(vRe + j);
        const float64x2_t vi = vld1q_f64(vIm + j);
        const float64x2_t wr = vld1q_f64(wRe + j);
        const float64x2_t wi = vld1q_f64(wIm + j);

        const float64x2_t tr = vfmsq_f64(vmulq_f64(vr, wr), vi, wi);
        const float64x2_t ti = vfmaq_f64(vmulq_f64(vr, wi), vi, wr);

        vst1q_f64(uRe + j, vaddq_f64(ur, tr));
        vst1q_f64(uIm + j, vaddq_f64(ui, ti));
        vst1q_f64(vRe + j, vsubq_f64(ur, tr));
        vst1q_f64(vIm + j, vsubq_f64(ui, ti));
    }
    for (; j < halfStep; ++j) {
        const double ur = uRe[j];
        const double ui = uIm[j];
        const double vr = vRe[j];
        const double vi = vIm[j];
        const double wr = wRe[j];
        const double wi = wIm[j];
        const double tr = vr * wr - vi * wi;
        const double ti = vr * wi + vi * wr;
        uRe[j] = ur + tr;
        uIm[j] = ui + ti;
        vRe[j] = ur - tr;
        vIm[j] = ui - ti;
    }
}
#endif

} // extern "C"
