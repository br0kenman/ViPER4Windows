#include "DoubleFft.h"
#include "simd/SimdDouble.h"

#include <cmath>
#include <utility>

namespace {
constexpr double kTwoPi = 6.283185307179586476925286766559;

bool IsPowerOfTwo(uint32_t x) noexcept {
    return x != 0u && (x & (x - 1u)) == 0u;
}
} // namespace

DoubleFft::~DoubleFft() {
    Release();
}

DoubleFft::DoubleFft(DoubleFft &&other) noexcept
    : nReal_(other.nReal_),
      nHalf_(other.nHalf_),
      bitRev_(std::move(other.bitRev_)),
      stageWRe_(std::move(other.stageWRe_)),
      stageWIm_(std::move(other.stageWIm_)),
      stageOffset_(std::move(other.stageOffset_)),
      realCos_(std::move(other.realCos_)),
      realSin_(std::move(other.realSin_)),
      workRe_(other.workRe_),
      workIm_(other.workIm_) {
    other.nReal_ = 0;
    other.nHalf_ = 0;
    other.workRe_ = nullptr;
    other.workIm_ = nullptr;
}

DoubleFft &DoubleFft::operator=(DoubleFft &&other) noexcept {
    if (this != &other) {
        Release();
        nReal_ = other.nReal_;
        nHalf_ = other.nHalf_;
        bitRev_ = std::move(other.bitRev_);
        stageWRe_ = std::move(other.stageWRe_);
        stageWIm_ = std::move(other.stageWIm_);
        stageOffset_ = std::move(other.stageOffset_);
        realCos_ = std::move(other.realCos_);
        realSin_ = std::move(other.realSin_);
        workRe_ = other.workRe_;
        workIm_ = other.workIm_;
        other.nReal_ = 0;
        other.nHalf_ = 0;
        other.workRe_ = nullptr;
        other.workIm_ = nullptr;
    }
    return *this;
}

void DoubleFft::Release() {
    SimdDouble::AlignedFreeDouble(workRe_);
    SimdDouble::AlignedFreeDouble(workIm_);
    workRe_ = nullptr;
    workIm_ = nullptr;
    bitRev_.clear();
    stageWRe_.clear();
    stageWIm_.clear();
    stageOffset_.clear();
    realCos_.clear();
    realSin_.clear();
    nReal_ = 0;
    nHalf_ = 0;
}

bool DoubleFft::Init(uint32_t realSize) {
    Release();
    if (realSize < 32u || realSize > 131072u || !IsPowerOfTwo(realSize)) {
        return false;
    }

    const uint32_t m = realSize >> 1;
    workRe_ = SimdDouble::AlignedAllocDouble(m);
    workIm_ = SimdDouble::AlignedAllocDouble(m);
    if (!workRe_ || !workIm_) {
        Release();
        return false;
    }

    nReal_ = realSize;
    nHalf_ = m;

    // Bit-reversal table for M-point complex FFT
    uint32_t logM = 0;
    for (uint32_t t = m; t > 1u; t >>= 1) {
        ++logM;
    }
    bitRev_.resize(m);
    for (uint32_t i = 0; i < m; ++i) {
        uint32_t x = i;
        uint32_t r = 0;
        for (uint32_t b = 0; b < logM; ++b) {
            r = (r << 1) | (x & 1u);
            x >>= 1;
        }
        bitRev_[i] = r;
    }

    // Contiguous per-stage forward twiddles for len = 8, 16, ..., M
    // (len = 2 and len = 4 are handled with multiply-free specialized passes).
    stageWRe_.clear();
    stageWIm_.clear();
    stageOffset_.clear();
    for (uint32_t len = 8u; len <= m; len <<= 1) {
        const uint32_t halfStep = len >> 1;
        stageOffset_.push_back(stageWRe_.size());
        const double angStep = -kTwoPi / static_cast<double>(len);
        for (uint32_t j = 0; j < halfStep; ++j) {
            const double ang = angStep * static_cast<double>(j);
            stageWRe_.push_back(std::cos(ang));
            stageWIm_.push_back(std::sin(ang));
        }
    }

    // Real unpack/pack twiddles for k = 0..M/2
    const uint32_t q = m >> 1;
    realCos_.resize(q + 1u);
    realSin_.resize(q + 1u);
    const double angN = kTwoPi / static_cast<double>(realSize);
    for (uint32_t k = 0; k <= q; ++k) {
        const double ang = angN * static_cast<double>(k);
        realCos_[k] = std::cos(ang);
        realSin_[k] = std::sin(ang);
    }

    return true;
}

void DoubleFft::ForwardComplexInPlace(double *re, double *im) const noexcept {
    const uint32_t m = nHalf_;

    // Stage 1: len = 2 (halfStep = 1, w = (1, 0), multiply-free)
    for (uint32_t k = 0; k < m; k += 2u) {
        const double ur = re[k];
        const double ui = im[k];
        const double vr = re[k + 1u];
        const double vi = im[k + 1u];
        re[k] = ur + vr;
        im[k] = ui + vi;
        re[k + 1u] = ur - vr;
        im[k + 1u] = ui - vi;
    }

    // Stage 2: len = 4 (halfStep = 2, w[0]=(1,0), w[1]=(0,-1), multiply-free)
    for (uint32_t k = 0; k < m; k += 4u) {
        const double u0r = re[k];
        const double u0i = im[k];
        const double v0r = re[k + 2u];
        const double v0i = im[k + 2u];
        re[k] = u0r + v0r;
        im[k] = u0i + v0i;
        re[k + 2u] = u0r - v0r;
        im[k + 2u] = u0i - v0i;

        const double u1r = re[k + 1u];
        const double u1i = im[k + 1u];
        const double v1r = re[k + 3u];
        const double v1i = im[k + 3u];
        // v1 * (-i) = (v1i, -v1r)
        re[k + 1u] = u1r + v1i;
        im[k + 1u] = u1i - v1r;
        re[k + 3u] = u1r - v1i;
        im[k + 3u] = u1i + v1r;
    }

    // Stages 3..log2(M): len = 8, 16, ..., M (SIMD planar butterflies)
    size_t stageIdx = 0;
    for (uint32_t len = 8u; len <= m; len <<= 1, ++stageIdx) {
        const uint32_t halfStep = len >> 1;
        const size_t off = stageOffset_[stageIdx];
        const double *wRe = stageWRe_.data() + off;
        const double *wIm = stageWIm_.data() + off;
        for (uint32_t k = 0; k < m; k += len) {
            SimdDouble::FftButterflyPlanarDouble(
                re + k,
                im + k,
                re + k + halfStep,
                im + k + halfStep,
                wRe,
                wIm,
                halfStep
            );
        }
    }
}

void DoubleFft::ForwardReal(const double *timeIn, double *outRe, double *outIm) const noexcept {
    if (!IsReady() || !timeIn || !outRe || !outIm) return;

    const uint32_t m = nHalf_;
    double *wr = workRe_;
    double *wi = workIm_;
    const uint32_t *br = bitRev_.data();

    // Fused even/odd pack + bit-reversal permutation in one pass
    for (uint32_t k = 0; k < m; ++k) {
        const uint32_t dst = br[k];
        wr[dst] = timeIn[k * 2u];
        wi[dst] = timeIn[k * 2u + 1u];
    }

    ForwardComplexInPlace(wr, wi);

    // Unpack M-point complex spectrum into (M+1)-bin real spectrum
    const double z0r = wr[0];
    const double z0i = wi[0];
    outRe[0] = z0r + z0i;
    outIm[0] = 0.0;
    outRe[m] = z0r - z0i;
    outIm[m] = 0.0;

    const uint32_t q = m >> 1;
    const double *rc = realCos_.data();
    const double *rs = realSin_.data();

    for (uint32_t k = 1u; k < q; ++k) {
        const uint32_t j = m - k;
        const double zkr = wr[k];
        const double zki = wi[k];
        const double zjr = wr[j];
        const double zji = wi[j];

        const double er = 0.5 * (zkr + zjr);
        const double ei = 0.5 * (zki - zji);
        const double or_ = 0.5 * (zki + zji);
        const double oi = -0.5 * (zkr - zjr);

        const double c = rc[k];
        const double s = rs[k];
        // W_k = c - i*s => W_k * Z_o = (c*or + s*oi) + i*(c*oi - s*or)
        const double tr = c * or_ + s * oi;
        const double ti = c * oi - s * or_;

        outRe[k] = er + tr;
        outIm[k] = ei + ti;
        outRe[j] = er - tr;
        outIm[j] = ti - ei;
    }

    // Center bin k = M/2 (c = 0, s = 1): X[M/2] = conj(Z[M/2])
    outRe[q] = wr[q];
    outIm[q] = -wi[q];
}

void DoubleFft::InverseReal(const double *inRe, const double *inIm, double *timeOut) const noexcept {
    InverseRealScaled(inRe, inIm, timeOut, 1.0);
}

void DoubleFft::InverseRealScaled(
    const double *inRe,
    const double *inIm,
    double *timeOut,
    double userScale
) const noexcept {
    if (!IsReady() || !inRe || !inIm || !timeOut) return;

    const uint32_t m = nHalf_;
    double *wr = workRe_;
    double *wi = workIm_;
    const uint32_t *br = bitRev_.data();
    const uint32_t q = m >> 1;
    const double *rc = realCos_.data();
    const double *rs = realSin_.data();

    // Pack (M+1)-bin real spectrum directly into bit-reversed CONJUGATED M-point
    // complex buffer so ForwardComplexInPlace computes the inverse transform.
    const double x0 = inRe[0];
    const double xm = inRe[m];
    wr[0] = 0.5 * (x0 + xm);
    wi[0] = -0.5 * (x0 - xm); // conjugated

    for (uint32_t k = 1u; k < q; ++k) {
        const uint32_t j = m - k;
        const double xkr = inRe[k];
        const double xki = inIm[k];
        const double xjr = inRe[j];
        const double xji = inIm[j];

        const double er = 0.5 * (xkr + xjr);
        const double ei = 0.5 * (xki - xji);
        const double dr = 0.5 * (xkr - xjr);
        const double di = 0.5 * (xki + xji);

        const double c = rc[k];
        const double s = rs[k];
        // T = i * conj(W_k) * D = (-s + i*c) * (dr + i*di)
        const double tr = -s * dr - c * di;
        const double ti = c * dr - s * di;

        const uint32_t dstK = br[k];
        const uint32_t dstJ = br[j];
        // Z[k] = (er + tr) + i*(ei + ti) -> conjugate: im = -(ei + ti)
        wr[dstK] = er + tr;
        wi[dstK] = -(ei + ti);
        // Z[j] = (er - tr) + i*(ti - ei) -> conjugate: im = ei - ti
        wr[dstJ] = er - tr;
        wi[dstJ] = ei - ti;
    }

    // Center bin k = M/2: Z[q] = conj(X[q]) -> conjugate for IFFT = X[q]
    const uint32_t dstQ = br[q];
    wr[dstQ] = inRe[q];
    wi[dstQ] = inIm[q];

    ForwardComplexInPlace(wr, wi);

    // De-interleave + undo conjugation + fuse 1/M normalization and userScale
    const double scale = userScale / static_cast<double>(m);
    for (uint32_t k = 0; k < m; ++k) {
        timeOut[k * 2u] = wr[k] * scale;
        timeOut[k * 2u + 1u] = -wi[k] * scale;
    }
}
