// Isolated AVX-512 (F+DQ+CD+BW+VL) leaf translation unit.
// Compiled individually with /arch:AVX512 and /GL- (WholeProgramOptimization=false)
// and strictly ZERO STL / template includes so MSVC LTCG / COMDAT folding can
// NEVER leak EVEX instructions into base SSE2 or AVX2 translation units.

#include <cstddef>
#include <cstdint>
#include <immintrin.h>

extern "C" {

void v4w_simd_f32_to_f64_avx512(double *dst, const float *src, size_t count) noexcept {
    size_t i = 0;
    for (; i + 16u <= count; i += 16u) {
        const __m512 f16 = _mm512_loadu_ps(src + i);
        const __m512d lo = _mm512_cvtps_pd(_mm512_castps512_ps256(f16));
        const __m512d hi = _mm512_cvtps_pd(_mm512_extractf32x8_ps(f16, 1));
        _mm512_storeu_pd(dst + i, lo);
        _mm512_storeu_pd(dst + i + 8u, hi);
    }
    for (; i + 8u <= count; i += 8u) {
        const __m256 f8 = _mm256_loadu_ps(src + i);
        _mm512_storeu_pd(dst + i, _mm512_cvtps_pd(f8));
    }
    for (; i + 4u <= count; i += 4u) {
        const __m128 f4 = _mm_loadu_ps(src + i);
        _mm256_storeu_pd(dst + i, _mm256_cvtps_pd(f4));
    }
    for (; i < count; ++i) {
        dst[i] = static_cast<double>(src[i]);
    }
}

void v4w_simd_f64_to_f32_avx512(float *dst, const double *src, size_t count) noexcept {
    size_t i = 0;
    for (; i + 16u <= count; i += 16u) {
        const __m256 lo = _mm512_cvtpd_ps(_mm512_loadu_pd(src + i));
        const __m256 hi = _mm512_cvtpd_ps(_mm512_loadu_pd(src + i + 8u));
        const __m512 f16 = _mm512_insertf32x8(_mm512_castps256_ps512(lo), hi, 1);
        _mm512_storeu_ps(dst + i, f16);
    }
    for (; i + 8u <= count; i += 8u) {
        const __m256 f8 = _mm512_cvtpd_ps(_mm512_loadu_pd(src + i));
        _mm256_storeu_ps(dst + i, f8);
    }
    for (; i + 4u <= count; i += 4u) {
        const __m128 f4 = _mm256_cvtpd_ps(_mm256_loadu_pd(src + i));
        _mm_storeu_ps(dst + i, f4);
    }
    for (; i < count; ++i) {
        dst[i] = static_cast<float>(src[i]);
    }
}

void v4w_simd_scale_f64_avx512(double *buf, size_t count, double gain) noexcept {
    size_t i = 0;
    const __m512d g8 = _mm512_set1_pd(gain);
    for (; i + 8u <= count; i += 8u) {
        _mm512_storeu_pd(buf + i, _mm512_mul_pd(_mm512_loadu_pd(buf + i), g8));
    }
    if (i + 4u <= count) {
        const __m256d g4 = _mm256_set1_pd(gain);
        _mm256_storeu_pd(buf + i, _mm256_mul_pd(_mm256_loadu_pd(buf + i), g4));
        i += 4u;
    }
    for (; i < count; ++i) {
        buf[i] *= gain;
    }
}

void v4w_simd_pan_stereo_f64_avx512(double *interleaved, size_t frames, double gainL, double gainR) noexcept {
    size_t f = 0;
    const __m512d g8 = _mm512_set_pd(gainR, gainL, gainR, gainL, gainR, gainL, gainR, gainL);
    for (; f + 4u <= frames; f += 4u) {
        double *p = interleaved + (f << 1);
        _mm512_storeu_pd(p, _mm512_mul_pd(_mm512_loadu_pd(p), g8));
    }
    if (f + 2u <= frames) {
        const __m256d g4 = _mm256_set_pd(gainR, gainL, gainR, gainL);
        double *p = interleaved + (f << 1);
        _mm256_storeu_pd(p, _mm256_mul_pd(_mm256_loadu_pd(p), g4));
        f += 2u;
    }
    for (; f < frames; ++f) {
        interleaved[f * 2u] *= gainL;
        interleaved[f * 2u + 1u] *= gainR;
    }
}

void v4w_simd_zero_f64_avx512(double *dst, size_t count) noexcept {
    size_t i = 0;
    const __m512d z8 = _mm512_setzero_pd();
    for (; i + 8u <= count; i += 8u) {
        _mm512_storeu_pd(dst + i, z8);
    }
    if (i + 4u <= count) {
        _mm256_storeu_pd(dst + i, _mm256_setzero_pd());
        i += 4u;
    }
    for (; i < count; ++i) {
        dst[i] = 0.0;
    }
}

void v4w_simd_add_f64_avx512(double *dst, const double *src, size_t count) noexcept {
    size_t i = 0;
    for (; i + 8u <= count; i += 8u) {
        _mm512_storeu_pd(dst + i, _mm512_add_pd(_mm512_loadu_pd(dst + i), _mm512_loadu_pd(src + i)));
    }
    if (i + 4u <= count) {
        _mm256_storeu_pd(dst + i, _mm256_add_pd(_mm256_loadu_pd(dst + i), _mm256_loadu_pd(src + i)));
        i += 4u;
    }
    for (; i < count; ++i) {
        dst[i] += src[i];
    }
}

void v4w_simd_complex_mac_planar_f64_avx512(
    double *yRe, double *yIm,
    const double *xRe, const double *xIm,
    const double *hRe, const double *hIm,
    size_t count
) noexcept {
    size_t i = 0;
    for (; i + 8u <= count; i += 8u) {
        const __m512d xr = _mm512_loadu_pd(xRe + i);
        const __m512d xi = _mm512_loadu_pd(xIm + i);
        const __m512d hr = _mm512_loadu_pd(hRe + i);
        const __m512d hi = _mm512_loadu_pd(hIm + i);

        __m512d yr = _mm512_loadu_pd(yRe + i);
        __m512d yi = _mm512_loadu_pd(yIm + i);

        yr = _mm512_fmadd_pd(xr, hr, yr);
        yr = _mm512_fnmadd_pd(xi, hi, yr);
        yi = _mm512_fmadd_pd(xr, hi, yi);
        yi = _mm512_fmadd_pd(xi, hr, yi);

        _mm512_storeu_pd(yRe + i, yr);
        _mm512_storeu_pd(yIm + i, yi);
    }
    for (; i + 4u <= count; i += 4u) {
        const __m256d xr = _mm256_loadu_pd(xRe + i);
        const __m256d xi = _mm256_loadu_pd(xIm + i);
        const __m256d hr = _mm256_loadu_pd(hRe + i);
        const __m256d hi = _mm256_loadu_pd(hIm + i);

        __m256d yr = _mm256_loadu_pd(yRe + i);
        __m256d yi = _mm256_loadu_pd(yIm + i);

        yr = _mm256_fmadd_pd(xr, hr, yr);
        yr = _mm256_fnmadd_pd(xi, hi, yr);
        yi = _mm256_fmadd_pd(xr, hi, yi);
        yi = _mm256_fmadd_pd(xi, hr, yi);

        _mm256_storeu_pd(yRe + i, yr);
        _mm256_storeu_pd(yIm + i, yi);
    }
    for (; i < count; ++i) {
        yRe[i] += xRe[i] * hRe[i] - xIm[i] * hIm[i];
        yIm[i] += xRe[i] * hIm[i] + xIm[i] * hRe[i];
    }
}

void v4w_simd_fft_butterfly_f64_avx512(
    double *uRe, double *uIm,
    double *vRe, double *vIm,
    const double *wRe, const double *wIm,
    size_t halfStep
) noexcept {
    size_t j = 0;
    for (; j + 8u <= halfStep; j += 8u) {
        const __m512d ur = _mm512_loadu_pd(uRe + j);
        const __m512d ui = _mm512_loadu_pd(uIm + j);
        const __m512d vr = _mm512_loadu_pd(vRe + j);
        const __m512d vi = _mm512_loadu_pd(vIm + j);
        const __m512d wr = _mm512_loadu_pd(wRe + j);
        const __m512d wi = _mm512_loadu_pd(wIm + j);

        const __m512d tr = _mm512_fmsub_pd(vr, wr, _mm512_mul_pd(vi, wi));
        const __m512d ti = _mm512_fmadd_pd(vr, wi, _mm512_mul_pd(vi, wr));

        _mm512_storeu_pd(uRe + j, _mm512_add_pd(ur, tr));
        _mm512_storeu_pd(uIm + j, _mm512_add_pd(ui, ti));
        _mm512_storeu_pd(vRe + j, _mm512_sub_pd(ur, tr));
        _mm512_storeu_pd(vIm + j, _mm512_sub_pd(ui, ti));
    }
    for (; j + 4u <= halfStep; j += 4u) {
        const __m256d ur = _mm256_loadu_pd(uRe + j);
        const __m256d ui = _mm256_loadu_pd(uIm + j);
        const __m256d vr = _mm256_loadu_pd(vRe + j);
        const __m256d vi = _mm256_loadu_pd(vIm + j);
        const __m256d wr = _mm256_loadu_pd(wRe + j);
        const __m256d wi = _mm256_loadu_pd(wIm + j);

        const __m256d tr = _mm256_fmsub_pd(vr, wr, _mm256_mul_pd(vi, wi));
        const __m256d ti = _mm256_fmadd_pd(vr, wi, _mm256_mul_pd(vi, wr));

        _mm256_storeu_pd(uRe + j, _mm256_add_pd(ur, tr));
        _mm256_storeu_pd(uIm + j, _mm256_add_pd(ui, ti));
        _mm256_storeu_pd(vRe + j, _mm256_sub_pd(ur, tr));
        _mm256_storeu_pd(vIm + j, _mm256_sub_pd(ui, ti));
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

} // extern "C"
