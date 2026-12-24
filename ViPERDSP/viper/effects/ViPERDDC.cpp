#include "ViPERDDC.h"
#include "../../include/log.h"
#include "../constants.h"
#include <algorithm>
#include <cmath>
#include <cstring>
#if defined(_M_ARM64) || defined(_M_ARM64EC) || defined(__aarch64__)
#if defined(_MSC_VER)
#include <arm64_neon.h>
#else
#include <arm_neon.h>
#endif
#elif defined(_M_X64) || defined(__x86_64__)
#include <emmintrin.h>
#endif

ViPERDDC::ViPERDDC() :
    enable(false),
    setCoeffsOk(false),
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE),
    arrSize(0),
    wetMix(0.0) {}

bool ViPERDDC::IsValidSection(const SosSection &s) {
    if (!std::isfinite(s.b0) || !std::isfinite(s.b1) || !std::isfinite(s.b2)
        || !std::isfinite(s.a1) || !std::isfinite(s.a2)) {
        return false;
    }
    // Strict Jury stability check for 1 - a1*z^-1 - a2*z^-2 (d1 = -a1, d2 = -a2):
    // In 64-bit double precision, all stable poles satisfy |d2| < 1 and |d1| < 1 + d2.
    const double d1 = -s.a1;
    const double d2 = -s.a2;
    if (std::fabs(d2) >= 1.0) return false;
    if (std::fabs(d1) >= 1.0 + d2) return false;
    return true;
}

ViPERDDC::SosSection ViPERDDC::WarpBiquad(
    const SosSection &src, double inFs, double outFs
) {
    // Exact bilinear allpass frequency warping z1^-1 = (z2^-1 + a) / (1 + a*z2^-1)
    // where a = (inFs - outFs) / (inFs + outFs). Preserves DC gain, Nyquist gain,
    // filter topology (peaking, shelf, LP, HP, notch), and pole stability.
    const double a = (inFs - outFs) / (inFs + outFs);
    const double a2 = a * a;
    const double d1 = -src.a1;
    const double d2 = -src.a2;

    const double nb0 = src.b0 + src.b1 * a + src.b2 * a2;
    const double nb1 = 2.0 * src.b0 * a + src.b1 * (1.0 + a2) + 2.0 * src.b2 * a;
    const double nb2 = src.b0 * a2 + src.b1 * a + src.b2;

    const double nd0 = 1.0 + d1 * a + d2 * a2;
    const double nd1 = 2.0 * a + d1 * (1.0 + a2) + 2.0 * d2 * a;
    const double nd2 = a2 + d1 * a + d2;

    if (std::fabs(nd0) < 1e-12) {
        return {1.0, 0.0, 0.0, 0.0, 0.0};
    }

    SosSection dst;
    dst.b0 = nb0 / nd0;
    dst.b1 = nb1 / nd0;
    dst.b2 = nb2 / nd0;
    dst.a1 = -(nd1 / nd0);
    dst.a2 = -(nd2 / nd0);
    return IsValidSection(dst) ? dst : SosSection{1.0, 0.0, 0.0, 0.0, 0.0};
}

void ViPERDDC::RebuildActiveCoeffs() {
    if (!this->setCoeffsOk || this->arrSize == 0) {
        this->activeCoeffs.clear();
        return;
    }

    this->activeCoeffs.resize(this->arrSize);
    if (this->samplingRate == 44100 && !this->coeffsArr44100.empty()) {
        this->activeCoeffs = this->coeffsArr44100;
    } else if (this->samplingRate == 48000 && !this->coeffsArr48000.empty()) {
        this->activeCoeffs = this->coeffsArr48000;
    } else {
        // Bilinear-warp from 48 kHz (or 44.1 kHz if 48 kHz unavailable) to host rate
        // so 88.2 / 96 / 176.4 / 192 kHz endpoints keep exact headphone EQ curves!
        const bool use48 = !this->coeffsArr48000.empty();
        const auto &base = use48 ? this->coeffsArr48000 : this->coeffsArr44100;
        const double baseFs = use48 ? 48000.0 : 44100.0;
        const double targetFs =
            (this->samplingRate >= 8000) ? static_cast<double>(this->samplingRate) : 48000.0;
        for (uint32_t i = 0; i < this->arrSize; ++i) {
            this->activeCoeffs[i] = WarpBiquad(base[i], baseFs, targetFs);
        }
    }
}

void ViPERDDC::Process(double *samples, uint32_t size) {
    if (!this->setCoeffsOk || this->arrSize == 0 || this->activeCoeffs.empty()) return;
    if (!this->enable && this->wetMix <= 1e-6) return;

    const double targetMix = this->enable ? 1.0 : 0.0;
    const double rampStep =
        1.0 / std::max(1.0, static_cast<double>(this->samplingRate) * 0.010); // 10ms fade
    const uint32_t count = this->arrSize;

    for (uint32_t i = 0; i < size * 2; i += 2) {
        const double dryL = samples[i];
        const double dryR = samples[i + 1];
        double sampleL = dryL;
        double sampleR = dryR;

        // 64-bit double Direct Form II Transposed stereo pair (ARM64 NEON / SSE2):
        // immune to float32 pole quantization at a2 ~= 0.99999999999995.
#if defined(_M_ARM64) || defined(_M_ARM64EC) || defined(__aarch64__)
        alignas(16) const double initS[2] = {dryL, dryR};
        float64x2_t s = vld1q_f64(initS);
        for (uint32_t j = 0; j < count; ++j) {
            const SosSection &c = this->activeCoeffs[j];
            alignas(16) const double z1Arr[2] = {z1L[j], z1R[j]};
            alignas(16) const double z2Arr[2] = {z2L[j], z2R[j]};
            const float64x2_t out = vfmaq_f64(vld1q_f64(z1Arr), vdupq_n_f64(c.b0), s);
            const float64x2_t nz1 = vfmaq_f64(
                vfmaq_f64(vld1q_f64(z2Arr), vdupq_n_f64(c.b1), s),
                vdupq_n_f64(c.a1),
                out
            );
            const float64x2_t nz2 = vfmaq_f64(
                vmulq_f64(vdupq_n_f64(c.b2), s),
                vdupq_n_f64(c.a2),
                out
            );
            alignas(16) double tmp1[2], tmp2[2];
            vst1q_f64(tmp1, nz1);
            vst1q_f64(tmp2, nz2);
            z1L[j] = tmp1[0];
            z1R[j] = tmp1[1];
            z2L[j] = tmp2[0];
            z2R[j] = tmp2[1];
            s = out;
        }
        alignas(16) double res[2];
        vst1q_f64(res, s);
        sampleL = res[0];
        sampleR = res[1];
#elif defined(_M_X64) || defined(__x86_64__)
        __m128d s = _mm_set_pd(dryR, dryL);
        for (uint32_t j = 0; j < count; ++j) {
            const SosSection &c = this->activeCoeffs[j];
            const __m128d z1 = _mm_set_pd(z1R[j], z1L[j]);
            const __m128d z2 = _mm_set_pd(z2R[j], z2L[j]);
            const __m128d out = _mm_add_pd(_mm_mul_pd(_mm_set1_pd(c.b0), s), z1);
            const __m128d nz1 = _mm_add_pd(
                _mm_add_pd(_mm_mul_pd(_mm_set1_pd(c.b1), s), _mm_mul_pd(_mm_set1_pd(c.a1), out)),
                z2
            );
            const __m128d nz2 = _mm_add_pd(
                _mm_mul_pd(_mm_set1_pd(c.b2), s),
                _mm_mul_pd(_mm_set1_pd(c.a2), out)
            );
            alignas(16) double tmp1[2], tmp2[2];
            _mm_store_pd(tmp1, nz1);
            _mm_store_pd(tmp2, nz2);
            z1L[j] = tmp1[0];
            z1R[j] = tmp1[1];
            z2L[j] = tmp2[0];
            z2R[j] = tmp2[1];
            s = out;
        }
        alignas(16) double res[2];
        _mm_store_pd(res, s);
        sampleL = res[0];
        sampleR = res[1];
#else
        for (uint32_t j = 0; j < count; ++j) {
            const SosSection &c = this->activeCoeffs[j];

            const double outL = c.b0 * sampleL + z1L[j];
            z1L[j] = c.b1 * sampleL + c.a1 * outL + z2L[j];
            z2L[j] = c.b2 * sampleL + c.a2 * outL;
            sampleL = outL;

            const double outR = c.b0 * sampleR + z1R[j];
            z1R[j] = c.b1 * sampleR + c.a1 * outR + z2R[j];
            z2R[j] = c.b2 * sampleR + c.a2 * outR;
            sampleR = outR;
        }
#endif

        if (!std::isfinite(sampleL) || !std::isfinite(sampleR)) {
            Reset();
            sampleL = dryL;
            sampleR = dryR;
        }

        if (this->wetMix < targetMix) {
            this->wetMix = std::min(targetMix, this->wetMix + rampStep);
        } else if (this->wetMix > targetMix) {
            this->wetMix = std::max(targetMix, this->wetMix - rampStep);
        }

        const double w = this->wetMix;
        samples[i] = dryL + w * (sampleL - dryL);
        samples[i + 1] = dryR + w * (sampleR - dryR);
    }
}

void ViPERDDC::ReleaseResources() {
    this->setCoeffsOk = false;
    this->arrSize = 0;

    this->coeffsArr44100.clear();
    this->coeffsArr48000.clear();
    this->activeCoeffs.clear();

    this->z1L.clear();
    this->z2L.clear();
    this->z1R.clear();
    this->z2R.clear();
}

void ViPERDDC::Reset() {
    if (this->arrSize == 0) return;
    std::fill(this->z1L.begin(), this->z1L.end(), 0.0);
    std::fill(this->z2L.begin(), this->z2L.end(), 0.0);
    std::fill(this->z1R.begin(), this->z1R.end(), 0.0);
    std::fill(this->z2R.begin(), this->z2R.end(), 0.0);
}

void ViPERDDC::SetCoeffs(
    uint32_t newCoeffsSize, float *newCoeffs44100, float *newCoeffs48000
) {
    ReleaseResources();

    if (newCoeffsSize < 5 || (newCoeffsSize % 5) != 0
        || newCoeffs44100 == nullptr || newCoeffs48000 == nullptr) {
        if (newCoeffsSize != 0) {
            VIPER_LOGW("ViPERDDC::SetCoeffs rejected invalid count=%u", newCoeffsSize);
        }
        return;
    }

    const uint32_t rawCount = newCoeffsSize / 5;
    this->coeffsArr44100.reserve(rawCount);
    this->coeffsArr48000.reserve(rawCount);

    for (uint32_t i = 0; i < rawCount; ++i) {
        SosSection s44{
            static_cast<double>(newCoeffs44100[i * 5 + 0]),
            static_cast<double>(newCoeffs44100[i * 5 + 1]),
            static_cast<double>(newCoeffs44100[i * 5 + 2]),
            static_cast<double>(newCoeffs44100[i * 5 + 3]),
            static_cast<double>(newCoeffs44100[i * 5 + 4])
        };
        SosSection s48{
            static_cast<double>(newCoeffs48000[i * 5 + 0]),
            static_cast<double>(newCoeffs48000[i * 5 + 1]),
            static_cast<double>(newCoeffs48000[i * 5 + 2]),
            static_cast<double>(newCoeffs48000[i * 5 + 3]),
            static_cast<double>(newCoeffs48000[i * 5 + 4])
        };
        const bool ok44 = IsValidSection(s44);
        const bool ok48 = IsValidSection(s48);
        if (!ok44 && !ok48) {
            VIPER_LOGW("ViPERDDC: skipped corrupt/unstable biquad section #%u", i);
            continue;
        }
        if (!ok44) s44 = WarpBiquad(s48, 48000.0, 44100.0);
        if (!ok48) s48 = WarpBiquad(s44, 44100.0, 48000.0);
        this->coeffsArr44100.push_back(s44);
        this->coeffsArr48000.push_back(s48);
    }

    if (this->coeffsArr44100.empty()) {
        VIPER_LOGE("ViPERDDC: no valid biquad sections found");
        return;
    }

    this->arrSize = static_cast<uint32_t>(this->coeffsArr44100.size());
    this->z1L.assign(this->arrSize, 0.0);
    this->z2L.assign(this->arrSize, 0.0);
    this->z1R.assign(this->arrSize, 0.0);
    this->z2R.assign(this->arrSize, 0.0);

    this->setCoeffsOk = true;
    RebuildActiveCoeffs();
    this->wetMix = this->enable ? 1.0 : 0.0;
}

void ViPERDDC::SetEnable(bool en) {
    if (this->enable != en) {
        if (en) {
            Reset();
            this->wetMix = 0.0;
        }
        this->enable = en;
    }
}

void ViPERDDC::SetSamplingRate(uint32_t sr) {
    if (this->samplingRate != sr) {
        this->samplingRate = sr;
        RebuildActiveCoeffs();
        Reset();
    }
}
