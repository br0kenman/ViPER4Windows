#pragma once

#include <cstdint>
#if defined(_M_ARM64) || defined(_M_ARM64EC) || defined(__aarch64__)
#if defined(_MSC_VER)
#include <arm64_neon.h>
#else
#include <arm_neon.h>
#endif
#elif defined(_M_X64) || defined(__x86_64__)
#include <emmintrin.h>
#endif

class MultiBiquad {
public:
    enum FilterType {
        LOW_PASS,
        HIGH_PASS,
        BAND_PASS,
        BAND_STOP,
        ALL_PASS,
        PEAK,
        LOW_SHELF,
        HIGH_SHELF,
        LOW_PASS_6DB,
        HIGH_PASS_6DB
    };

    MultiBiquad();

    void Reset();
    void ClearState();
    void SanitizeState();
    double ProcessSample(double sample);

    // Inline SSE2 / ARM64 NEON 2-channel 64-bit stereo biquad step for paired L/R
    // filters sharing identical coefficients (zero indirect dispatch overhead).
    static inline void ProcessStereoPair(
        MultiBiquad &l, MultiBiquad &r, double &sL, double &sR
    ) noexcept {
#if defined(_M_ARM64) || defined(_M_ARM64EC) || defined(__aarch64__)
        alignas(16) const double xArr[2] = {sL, sR};
        alignas(16) const double x1Arr[2] = {l.x1, r.x1};
        alignas(16) const double x2Arr[2] = {l.x2, r.x2};
        alignas(16) const double y1Arr[2] = {l.y1, r.y1};
        alignas(16) const double y2Arr[2] = {l.y2, r.y2};

        float64x2_t out = vmulq_f64(vld1q_f64(xArr), vdupq_n_f64(l.b0));
        out = vfmaq_f64(out, vld1q_f64(x1Arr), vdupq_n_f64(l.b1));
        out = vfmaq_f64(out, vld1q_f64(x2Arr), vdupq_n_f64(l.b2));
        out = vfmaq_f64(out, vld1q_f64(y1Arr), vdupq_n_f64(l.a1));
        out = vfmaq_f64(out, vld1q_f64(y2Arr), vdupq_n_f64(l.a2));

        l.x2 = l.x1;
        l.x1 = sL;
        r.x2 = r.x1;
        r.x1 = sR;

        alignas(16) double res[2];
        vst1q_f64(res, out);
        l.y2 = l.y1;
        l.y1 = res[0];
        r.y2 = r.y1;
        r.y1 = res[1];
        sL = res[0];
        sR = res[1];
#elif defined(_M_X64) || defined(__x86_64__)
        const __m128d x = _mm_set_pd(sR, sL);
        const __m128d x1v = _mm_set_pd(r.x1, l.x1);
        const __m128d x2v = _mm_set_pd(r.x2, l.x2);
        const __m128d y1v = _mm_set_pd(r.y1, l.y1);
        const __m128d y2v = _mm_set_pd(r.y2, l.y2);

        const __m128d out = _mm_add_pd(
            _mm_add_pd(
                _mm_add_pd(
                    _mm_add_pd(
                        _mm_mul_pd(x, _mm_set1_pd(l.b0)),
                        _mm_mul_pd(x1v, _mm_set1_pd(l.b1))
                    ),
                    _mm_mul_pd(x2v, _mm_set1_pd(l.b2))
                ),
                _mm_mul_pd(y1v, _mm_set1_pd(l.a1))
            ),
            _mm_mul_pd(y2v, _mm_set1_pd(l.a2))
        );

        l.x2 = l.x1;
        l.x1 = sL;
        r.x2 = r.x1;
        r.x1 = sR;

        alignas(16) double res[2];
        _mm_store_pd(res, out);
        l.y2 = l.y1;
        l.y1 = res[0];
        r.y2 = r.y1;
        r.y1 = res[1];
        sL = res[0];
        sR = res[1];
#else
        sL = l.ProcessSample(sL);
        sR = r.ProcessSample(sR);
#endif
    }

    void RefreshFilter(
        FilterType type,
        double gainAmp,
        double frequency,
        uint32_t samplingRate,
        double qFactor,
        bool param_7
    );

private:
    double x1;
    double x2;
    double y1;
    double y2;
    double a1;
    double a2;
    double b0;
    double b1;
    double b2;
};
