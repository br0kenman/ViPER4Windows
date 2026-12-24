#include "PConvDouble.h"
#include "simd/SimdDouble.h"

#include <algorithm>
#include <cmath>
#include <cstring>

#if defined(_M_X64) || defined(__x86_64__)
#include <xmmintrin.h>
#elif defined(_M_ARM64)
#include <intrin.h>
#endif

PConvDouble::PConvDouble() = default;

PConvDouble::~PConvDouble() {
    ReleaseResources();
}

int PConvDouble::ChooseOptimalSegmentSize(int kernelSize) noexcept {
    if (kernelSize <= 512) return 512;
    if (kernelSize <= 4096) return 1024;
    if (kernelSize <= 65536) return 2048;
    return 4096;
}

void PConvDouble::ReleaseResources() {
    instanceUsable_ = false;
    for (double *p : filterRe_) SimdDouble::AlignedFreeDouble(p);
    for (double *p : filterIm_) SimdDouble::AlignedFreeDouble(p);
    for (double *p : historyRe_) SimdDouble::AlignedFreeDouble(p);
    for (double *p : historyIm_) SimdDouble::AlignedFreeDouble(p);
    filterRe_.clear();
    filterIm_.clear();
    historyRe_.clear();
    historyIm_.clear();

    SimdDouble::AlignedFreeDouble(overlapBuf_);
    SimdDouble::AlignedFreeDouble(monoBuf_);
    SimdDouble::AlignedFreeDouble(fftTimeBuf_);
    SimdDouble::AlignedFreeDouble(accumRe_);
    SimdDouble::AlignedFreeDouble(accumIm_);
    SimdDouble::AlignedFreeDouble(tailAccumRe_);
    SimdDouble::AlignedFreeDouble(tailAccumIm_);
    SimdDouble::AlignedFreeDouble(nextTailAccumRe_);
    SimdDouble::AlignedFreeDouble(nextTailAccumIm_);

    overlapBuf_ = nullptr;
    monoBuf_ = nullptr;
    fftTimeBuf_ = nullptr;
    accumRe_ = nullptr;
    accumIm_ = nullptr;
    tailAccumRe_ = nullptr;
    tailAccumIm_ = nullptr;
    nextTailAccumRe_ = nullptr;
    nextTailAccumIm_ = nullptr;

    fft_.Release();
    segmentCount_ = 0;
    segmentSize_ = 0;
    fftSize_ = 0;
    freqBins_ = 0;
    delayLineIndex_ = 0;
    nextTailK_ = 2;
    inputFill_ = 0;
}

void PConvDouble::UnloadKernel() {
    ReleaseResources();
}

void PConvDouble::Reset() noexcept {
    if (!instanceUsable_) return;
    const size_t seg = static_cast<size_t>(segmentSize_);
    const size_t bins = static_cast<size_t>(freqBins_);
    SimdDouble::ZeroDouble(overlapBuf_, seg);
    SimdDouble::ZeroDouble(monoBuf_, seg);
    SimdDouble::ZeroDouble(tailAccumRe_, bins);
    SimdDouble::ZeroDouble(tailAccumIm_, bins);
    SimdDouble::ZeroDouble(nextTailAccumRe_, bins);
    SimdDouble::ZeroDouble(nextTailAccumIm_, bins);
    for (int i = 0; i < segmentCount_; ++i) {
        SimdDouble::ZeroDouble(historyRe_[i], bins);
        SimdDouble::ZeroDouble(historyIm_[i], bins);
    }
    delayLineIndex_ = 0;
    nextTailK_ = 2;
    inputFill_ = 0;
}

int PConvDouble::LoadKernel(const double *kernel, int kernelSize, int segmentSize) {
    return LoadKernel(kernel, 1.0, kernelSize, segmentSize);
}

int PConvDouble::LoadKernel(const float *kernel, int kernelSize, int segmentSize) {
    return LoadKernel(kernel, 1.0, kernelSize, segmentSize);
}

int PConvDouble::LoadKernel(const float *kernel, double gain, int kernelSize, int segmentSize) {
    if (!kernel || kernelSize < 2) return 0;
    std::vector<double> promoted(static_cast<size_t>(kernelSize));
    SimdDouble::ConvertFloatToDouble(promoted.data(), kernel, static_cast<size_t>(kernelSize));
    return LoadKernel(promoted.data(), gain, kernelSize, segmentSize);
}

int PConvDouble::LoadKernel(const double *kernel, double gain, int kernelSize, int segmentSize) {
    if (!kernel || kernelSize < 2 || kernelSize > 16 * 1024 * 1024) return 0;
    if (segmentSize <= 0) {
        segmentSize = ChooseOptimalSegmentSize(kernelSize);
    }
    if (segmentSize < 16 || segmentSize > 65536 || (segmentSize & (segmentSize - 1)) != 0) {
        return 0;
    }

    ReleaseResources();

    const int fftSz = segmentSize * 2;
    if (!fft_.Init(static_cast<uint32_t>(fftSz))) {
        ReleaseResources();
        return 0;
    }

    const int bins = static_cast<int>(fft_.FreqBins());
    const int segCount = (kernelSize - 1) / segmentSize + 1;

    segmentSize_ = segmentSize;
    fftSize_ = fftSz;
    freqBins_ = bins;
    segmentCount_ = segCount;

    overlapBuf_ = SimdDouble::AlignedAllocDouble(static_cast<size_t>(segmentSize_));
    monoBuf_ = SimdDouble::AlignedAllocDouble(static_cast<size_t>(segmentSize_));
    fftTimeBuf_ = SimdDouble::AlignedAllocDouble(static_cast<size_t>(fftSize_));
    accumRe_ = SimdDouble::AlignedAllocDouble(static_cast<size_t>(freqBins_));
    accumIm_ = SimdDouble::AlignedAllocDouble(static_cast<size_t>(freqBins_));
    tailAccumRe_ = SimdDouble::AlignedAllocDouble(static_cast<size_t>(freqBins_));
    tailAccumIm_ = SimdDouble::AlignedAllocDouble(static_cast<size_t>(freqBins_));
    nextTailAccumRe_ = SimdDouble::AlignedAllocDouble(static_cast<size_t>(freqBins_));
    nextTailAccumIm_ = SimdDouble::AlignedAllocDouble(static_cast<size_t>(freqBins_));

    if (!overlapBuf_ || !monoBuf_ || !fftTimeBuf_ || !accumRe_ || !accumIm_
        || !tailAccumRe_ || !tailAccumIm_ || !nextTailAccumRe_ || !nextTailAccumIm_) {
        ReleaseResources();
        return 0;
    }

    filterRe_.resize(static_cast<size_t>(segCount), nullptr);
    filterIm_.resize(static_cast<size_t>(segCount), nullptr);
    historyRe_.resize(static_cast<size_t>(segCount), nullptr);
    historyIm_.resize(static_cast<size_t>(segCount), nullptr);

    for (int i = 0; i < segCount; ++i) {
        filterRe_[i] = SimdDouble::AlignedAllocDouble(static_cast<size_t>(freqBins_));
        filterIm_[i] = SimdDouble::AlignedAllocDouble(static_cast<size_t>(freqBins_));
        historyRe_[i] = SimdDouble::AlignedAllocDouble(static_cast<size_t>(freqBins_));
        historyIm_[i] = SimdDouble::AlignedAllocDouble(static_cast<size_t>(freqBins_));
        if (!filterRe_[i] || !filterIm_[i] || !historyRe_[i] || !historyIm_[i]) {
            ReleaseResources();
            return 0;
        }
        SimdDouble::ZeroDouble(historyRe_[i], static_cast<size_t>(freqBins_));
        SimdDouble::ZeroDouble(historyIm_[i], static_cast<size_t>(freqBins_));
    }

    const double safeGain = std::isfinite(gain) ? gain : 1.0;

    // Partition kernel into zero-padded segments and pre-FFT into planar spectra
    for (int s = 0; s < segCount; ++s) {
        SimdDouble::ZeroDouble(fftTimeBuf_, static_cast<size_t>(fftSize_));
        const int offset = s * segmentSize_;
        const int count = std::min(segmentSize_, kernelSize - offset);
        for (int i = 0; i < count; ++i) {
            const double v = kernel[offset + i] * safeGain;
            fftTimeBuf_[i] = std::isfinite(v) ? v : 0.0;
        }
        fft_.ForwardReal(fftTimeBuf_, filterRe_[s], filterIm_[s]);
    }

    SimdDouble::ZeroDouble(overlapBuf_, static_cast<size_t>(segmentSize_));
    SimdDouble::ZeroDouble(monoBuf_, static_cast<size_t>(segmentSize_));
    SimdDouble::ZeroDouble(tailAccumRe_, static_cast<size_t>(freqBins_));
    SimdDouble::ZeroDouble(tailAccumIm_, static_cast<size_t>(freqBins_));
    SimdDouble::ZeroDouble(nextTailAccumRe_, static_cast<size_t>(freqBins_));
    SimdDouble::ZeroDouble(nextTailAccumIm_, static_cast<size_t>(freqBins_));
    delayLineIndex_ = 0;
    nextTailK_ = 2;
    inputFill_ = 0;
    instanceUsable_ = true;
    return segCount;
}

void PConvDouble::AdvanceNextTailAccum(int targetK) noexcept {
    if (segmentCount_ <= 2) return;
    if (targetK > segmentCount_) targetK = segmentCount_;
    if (nextTailK_ >= targetK) return;

    const size_t bins = static_cast<size_t>(freqBins_);
    const int nextDelayIdx = (delayLineIndex_ + 1) % segmentCount_;
    const int prefetchDist = (segmentCount_ > 4) ? 2 : 1;

    // For k = 2..M-1, (nextDelayIdx - k) mod M NEVER equals delayLineIndex_,
    // so every referenced history slot is frozen across all partial chunks of
    // the current segment. Amortizing k=2..M-1 across callbacks eliminates
    // rollover CPU spikes on low-latency (128-frame) audio quantums.
    for (int k = nextTailK_; k < targetK; ++k) {
        int idx = nextDelayIdx - k;
        if (idx < 0) idx += segmentCount_;

#if defined(_M_X64) || defined(__x86_64__)
        if (k + prefetchDist < targetK) {
            _mm_prefetch(reinterpret_cast<const char *>(filterRe_[k + prefetchDist]), _MM_HINT_T0);
            _mm_prefetch(reinterpret_cast<const char *>(filterIm_[k + prefetchDist]), _MM_HINT_T0);
        }
#elif defined(_M_ARM64)
        if (k + prefetchDist < targetK) {
            __prefetch(filterRe_[k + prefetchDist]);
            __prefetch(filterIm_[k + prefetchDist]);
        }
#elif defined(__aarch64__)
        if (k + prefetchDist < targetK) {
            __builtin_prefetch(filterRe_[k + prefetchDist], 0, 3);
            __builtin_prefetch(filterIm_[k + prefetchDist], 0, 3);
        }
#endif
        SimdDouble::ComplexMacPlanarDouble(
            nextTailAccumRe_,
            nextTailAccumIm_,
            historyRe_[idx],
            historyIm_[idx],
            filterRe_[k],
            filterIm_[k],
            bins
        );
    }
    nextTailK_ = targetK;
}

void PConvDouble::Convolve(double *buffer, uint32_t n) noexcept {
    ConvSegment(buffer, false, 0, n);
}

void PConvDouble::ConvolveInterleaved(double *buffer, int channel, uint32_t n) noexcept {
    ConvSegment(buffer, true, channel, n);
}

void PConvDouble::ConvSegment(
    double *buffer, bool interleaved, int channel, uint32_t n
) noexcept {
    if (!instanceUsable_ || !buffer || n == 0u || segmentSize_ <= 0) return;
    if (interleaved && (channel < 0 || channel > 1)) return;

    const uint32_t stride = interleaved ? 2u : 1u;
    const uint32_t segSize = static_cast<uint32_t>(segmentSize_);
    uint32_t done = 0;
    while (done < n) {
        const uint32_t room = segSize - inputFill_;
        const uint32_t chunk = (n - done < room) ? (n - done) : room;
        ConvChunk(buffer + static_cast<size_t>(done) * stride, interleaved, channel, chunk);
        done += chunk;
    }
}

void PConvDouble::ConvChunk(
    double *buffer, bool interleaved, int channel, uint32_t n
) noexcept {
    const uint32_t segSize = static_cast<uint32_t>(segmentSize_);
    const size_t bins = static_cast<size_t>(freqBins_);

    if (interleaved) {
        for (uint32_t i = 0; i < n; ++i) {
            monoBuf_[inputFill_ + i] = buffer[static_cast<size_t>(i) * 2u + static_cast<size_t>(channel)];
        }
    } else {
        memcpy(monoBuf_ + inputFill_, buffer, static_cast<size_t>(n) * sizeof(double));
    }

    // Overlap-save input assembly: [previous segment, current partial segment, zeros]
    memcpy(fftTimeBuf_, overlapBuf_, static_cast<size_t>(segSize) * sizeof(double));
    const uint32_t filled = inputFill_ + n;
    memcpy(fftTimeBuf_ + segSize, monoBuf_, static_cast<size_t>(filled) * sizeof(double));
    if (filled < segSize) {
        SimdDouble::ZeroDouble(fftTimeBuf_ + segSize + filled, static_cast<size_t>(segSize - filled));
    }

    // Forward 64-bit FFT into current delay-line slot
    double *curRe = historyRe_[delayLineIndex_];
    double *curIm = historyIm_[delayLineIndex_];
    fft_.ForwardReal(fftTimeBuf_, curRe, curIm);

    // Seed accumulator from cached invariant tail sum (k = 1..M-1) and add ONLY k = 0!
    if (segmentCount_ > 1) {
        memcpy(accumRe_, tailAccumRe_, bins * sizeof(double));
        memcpy(accumIm_, tailAccumIm_, bins * sizeof(double));
    } else {
        SimdDouble::ZeroDouble(accumRe_, bins);
        SimdDouble::ZeroDouble(accumIm_, bins);
    }

    SimdDouble::ComplexMacPlanarDouble(
        accumRe_,
        accumIm_,
        curRe,
        curIm,
        filterRe_[0],
        filterIm_[0],
        bins
    );

    // Normalized inverse 64-bit FFT -> emit n newly valid overlap-save samples
    fft_.InverseReal(accumRe_, accumIm_, fftTimeBuf_);

    const double *output = fftTimeBuf_ + segSize + inputFill_;
    if (interleaved) {
        for (uint32_t i = 0; i < n; ++i) {
            buffer[static_cast<size_t>(i) * 2u + static_cast<size_t>(channel)] = output[i];
        }
    } else {
        memcpy(buffer, output, static_cast<size_t>(n) * sizeof(double));
    }

    inputFill_ = filled;

    // Incrementally pre-accumulate k = 2..M-1 for the NEXT segment so the
    // segment rollover callback only has to fold in the single k = 1 term.
    if (segmentCount_ > 2) {
        const int targetK = 2 + static_cast<int>(
            (static_cast<uint64_t>(inputFill_) * static_cast<uint64_t>(segmentCount_ - 2))
            / static_cast<uint64_t>(segSize)
        );
        AdvanceNextTailAccum(targetK);
    }

    // Segment complete: commit overlap, fold in k = 1 (current completed spectrum),
    // pointer-swap tailAccum <-> nextTailAccum, and advance delay line.
    if (inputFill_ == segSize) {
        memcpy(overlapBuf_, monoBuf_, static_cast<size_t>(segSize) * sizeof(double));
        if (segmentCount_ > 1) {
            if (segmentCount_ > 2) {
                AdvanceNextTailAccum(segmentCount_);
            }
            SimdDouble::ComplexMacPlanarDouble(
                nextTailAccumRe_,
                nextTailAccumIm_,
                curRe,
                curIm,
                filterRe_[1],
                filterIm_[1],
                bins
            );
            std::swap(tailAccumRe_, nextTailAccumRe_);
            std::swap(tailAccumIm_, nextTailAccumIm_);
            SimdDouble::ZeroDouble(nextTailAccumRe_, bins);
            SimdDouble::ZeroDouble(nextTailAccumIm_, bins);
            nextTailK_ = 2;
        }
        delayLineIndex_ = (delayLineIndex_ + 1) % segmentCount_;
        inputFill_ = 0;
    }
}
