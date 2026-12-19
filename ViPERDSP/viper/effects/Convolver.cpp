#include "Convolver.h"
#include "../../include/log.h"
#include "../constants.h"
#include "../utils/WaveReader.h"
#include "../utils/simd/SimdDouble.h"
#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstring>
#include <vector>

namespace {
constexpr double kPi = 3.1415926535897932384626433832795;
constexpr uint32_t kMaxConvolverFrames = 4u * 1024u * 1024u;

uint32_t calculate_crc32(const uint8_t *data, size_t length) noexcept {
    static const uint32_t crc_table[256] = {
        0x00000000, 0x77073096, 0xEE0E612C, 0x990951BA, 0x076DC419, 0x706AF48F,
        0xE963A535, 0x9E6495A3, 0x0EDB8832, 0x79DCB8A4, 0xE0D5E91E, 0x97D2D988,
        0x09B64C2B, 0x7EB17CBD, 0xE7B82D07, 0x90BF1D91, 0x1DB71064, 0x6AB020F2,
        0xF3B97148, 0x84BE41DE, 0x1ADAD47D, 0x6DDDE4EB, 0xF4D4B551, 0x83D385C7,
        0x136C9856, 0x646BA8C0, 0xFD62F97A, 0x8A65C9EC, 0x14015C4F, 0x63066CD9,
        0xFA0F3D63, 0x8D080DF5, 0x3B6E20C8, 0x4C69105E, 0xD56041E4, 0xA2677172,
        0x3C03E4D1, 0x4B04D447, 0xD20D85FD, 0xA50AB56B, 0x35B5A8FA, 0x42B2986C,
        0xDBBBC9D6, 0xACBCF940, 0x32D86CE3, 0x45DF5C75, 0xDCD60DCF, 0xABD13D59,
        0x26D930AC, 0x51DE003A, 0xC8D75180, 0xBFD06116, 0x21B4F4B5, 0x56B3C423,
        0xCFBA9599, 0xB8BDA50F, 0x2802B89E, 0x5F058808, 0xC60CD9B2, 0xB10BE924,
        0x2F6F7C87, 0x58684C11, 0xC1611DAB, 0xB6662D3D, 0x76DC4190, 0x01DB7106,
        0x98D220BC, 0xEFD5102A, 0x71B18589, 0x06B6B51F, 0x9FBFE4A5, 0xE8B8D433,
        0x7807C9A2, 0x0F00F934, 0x9609A88E, 0xE10E9818, 0x7F6A0DBB, 0x086D3D2D,
        0x91646C97, 0xE6635C01, 0x6B6B51F4, 0x1C6C6162, 0x856530D8, 0xF262004E,
        0x6C0695ED, 0x1B01A57B, 0x8208F4C1, 0xF50FC457, 0x65B0D9C6, 0x12B7E950,
        0x8BBEB8EA, 0xFCB9887C, 0x62DD1DDF, 0x15DA2D49, 0x8CD37CF3, 0xFBD44C65,
        0x4DB26158, 0x3AB551CE, 0xA3BC0074, 0xD4BB30E2, 0x4ADFA541, 0x3DD895D7,
        0xA4D1C46D, 0xD3D6F4FB, 0x4369E96A, 0x346ED9FC, 0xAD678846, 0xDA60B8D0,
        0x44042D73, 0x33031DE5, 0xAA0A4C5F, 0xDD0D7CC9, 0x5005713C, 0x270241AA,
        0xBE0B1010, 0xC90C2086, 0x5768B525, 0x206F85B3, 0xB966D409, 0xCE61E49F,
        0x5EDEF90E, 0x29D9C998, 0xB0D09822, 0xC7D7A8B4, 0x59B33D17, 0x2EB40D81,
        0xB7BD5C3B, 0xC0BA6CAD, 0xEDB88320, 0x9ABFB3B6, 0x03B6E20C, 0x74B1D29A,
        0xEAD54739, 0x9DD277AF, 0x04DB2615, 0x73DC1683, 0xE3630B12, 0x94643B84,
        0x0D6D6A3E, 0x7A6A5AA8, 0xE40ECF0B, 0x9309FF9D, 0x0A00AE27, 0x7D079EB1,
        0xF00F9344, 0x8708A3D2, 0x1E01F268, 0x6906C2FE, 0xF762575D, 0x806567CB,
        0x196C3671, 0x6E6B06E7, 0xFED41B76, 0x89D32BE0, 0x10DA7A5A, 0x67DD4ACC,
        0xF9B9DF6F, 0x8EBEEFF9, 0x17B7BE43, 0x60B08ED5, 0xD6D6A3E8, 0xA1D1937E,
        0x38D8C2C4, 0x4FDFF252, 0xD1BB67F1, 0xA6BC5767, 0x3FB506DD, 0x48B2364B,
        0xD80D2BDA, 0xAF0A1B4C, 0x36034AF6, 0x41047A60, 0xDF60EFC3, 0xA867DF55,
        0x316E8EEF, 0x4669BE79, 0xCB61B38C, 0xBC66831A, 0x256FD2A0, 0x5268E236,
        0xCC0C7795, 0xBB0B4703, 0x220216B9, 0x5505262F, 0xC5BA3BBE, 0xB2BD0B28,
        0x2BB45A92, 0x5CB36A04, 0xC2D7FFA7, 0xB5D0CF31, 0x2CD99E8B, 0x5BDEAE1D,
        0x9B64C2B0, 0xEC63F226, 0x756AA39C, 0x026D930A, 0x9C0906A9, 0xEB0E363F,
        0x72076785, 0x05005713, 0x95BF4A82, 0xE2B87A14, 0x7BB12BAE, 0x0CB61B38,
        0x92D28E9B, 0xE5D5BE0D, 0x7CDCEFB7, 0x0BDBDF21, 0x86D3D2D4, 0xF1D4E242,
        0x68DDB3F8, 0x1FDA836E, 0x81BE16CD, 0xF6B9265B, 0x6FB077E1, 0x18B74777,
        0x88085AE6, 0xFF0F6A70, 0x66063BCA, 0x11010B5C, 0x8F659EFF, 0xF862AE69,
        0x616BFFD3, 0x166CCF45, 0xA00AE278, 0xD70DD2EE, 0x4E048354, 0x3903B3C2,
        0xA7672661, 0xD06016F7, 0x4969474D, 0x3E6E77DB, 0xAED16A4A, 0xD9D65ADC,
        0x40DF0B66, 0x37D83BF0, 0xA9BCAE53, 0xDEBB9EC5, 0x47B2CF7F, 0x30B5FFE9,
        0xBDBDF21C, 0xCABAC28A, 0x53B39330, 0x24B4A3A6, 0xBAD03605, 0xCDD70693,
        0x54DE5729, 0x23D967BF, 0xB3667A2E, 0xC4614AB8, 0x5D681B02, 0x2A6F2B94,
        0xB40BBE37, 0xC30C8EA1, 0x5A05DF1B, 0x2D02EF8D
    };

    uint32_t crc = 0xffffffffu;
    for (size_t i = 0; i < length; ++i) {
        crc = crc_table[(crc ^ data[i]) & 0xffu] ^ (crc >> 8);
    }
    return ~crc;
}

inline void *UnloadSentinelRaw() noexcept {
    return reinterpret_cast<void *>(static_cast<uintptr_t>(1u));
}
} // namespace

Convolver::Convolver() :
    quadBufL1{},
    quadBufL2{},
    quadBufR1{},
    quadBufR2{},
    fadeInputCopy{},
    fadeOldOut{},
    pendingState(nullptr),
    hasUsableKernelFlag(false),
    lastPublishedCrc(0),
    lastPublishedChannels(0),
    lastPublishedFrames(0),
    fadePos(0),
    fadeLen(0),
    kernelId(0),
    kernelBuffer(nullptr),
    expectedSize(0),
    currentSize(0),
    channelCount(0),
    currentKernelBufferCrc(0),
    crossChannel(0.0),
    isValidCrossChannel(false),
    outputGain(1.0),
    smoothedGain(1.0),
    samplingRate(VIPER_DEFAULT_SAMPLING_RATE),
    enable(false) {
    retiredSlots[0].store(nullptr, std::memory_order_relaxed);
    retiredSlots[1].store(nullptr, std::memory_order_relaxed);
    memset(this->kernelFilePath, 0, sizeof(this->kernelFilePath));
}

Convolver::~Convolver() {
    KernelState *pending = pendingState.exchange(nullptr, std::memory_order_acq_rel);
    if (pending != nullptr && pending != reinterpret_cast<KernelState *>(UnloadSentinelRaw())) {
        delete pending;
    }
    DrainRetiredOffRt();
    activeState.reset();
    fadingOutState.reset();
    delete[] this->kernelBuffer;
}

void Convolver::DrainRetiredOffRt() noexcept {
    for (auto &slot : retiredSlots) {
        KernelState *old = slot.exchange(nullptr, std::memory_order_acq_rel);
        delete old;
    }
}

void Convolver::RetireOnRt(std::unique_ptr<KernelState> &state) noexcept {
    if (!state) return;
    KernelState *raw = state.get();
    for (auto &slot : retiredSlots) {
        KernelState *expected = nullptr;
        if (slot.compare_exchange_strong(
                expected, raw, std::memory_order_acq_rel, std::memory_order_relaxed)) {
            state.release();
            return;
        }
    }
    // Both retired slots still awaiting off-RT drain: keep owned without
    // freeing on the RT thread; next off-RT swap drains both slots first.
    state->ResetState();
}

void Convolver::ApplyPendingSwapOnRt() noexcept {
    KernelState *incoming = pendingState.exchange(nullptr, std::memory_order_acq_rel);
    if (!incoming) return;

    if (incoming == reinterpret_cast<KernelState *>(UnloadSentinelRaw())) {
        this->fadePos = 0u;
        this->fadeLen = 0u;
        RetireOnRt(fadingOutState);
        RetireOnRt(activeState);
        return;
    }

    if (activeState && activeState->usable && this->enable.load(std::memory_order_relaxed)) {
        // Retire any interrupted fade-out before replacing fadingOutState (zero RT free)
        RetireOnRt(fadingOutState);
        fadingOutState = std::move(activeState);
        this->fadePos = 0u;
        const uint32_t sr = this->samplingRate.load(std::memory_order_relaxed);
        this->fadeLen = std::clamp<uint32_t>(sr / 100u, 64u, 4096u);
    } else {
        RetireOnRt(fadingOutState);
        RetireOnRt(activeState);
        this->fadePos = 0u;
        this->fadeLen = 0u;
    }
    activeState.reset(incoming);
}

void Convolver::ClearKernelBuffer() {
    delete[] this->kernelBuffer;
    this->kernelBuffer = nullptr;
    this->expectedSize = 0;
    this->currentSize = 0;
    this->channelCount = 0;
}

std::unique_ptr<Convolver::KernelState> Convolver::BuildKernelStateDouble(
    const double *interleavedSamples,
    uint32_t frameCount,
    uint32_t channels,
    uint32_t crc
) {
    if (!interleavedSamples || frameCount < 16u || frameCount > kMaxConvolverFrames) {
        VIPER_LOGW("Convolver: invalid kernel (samples=%p frames=%u)", interleavedSamples, frameCount);
        return nullptr;
    }
    if (channels != 1u && channels != 2u && channels != 4u) {
        VIPER_LOGW("Convolver: unsupported channel count %u (expected 1, 2, or 4)", channels);
        return nullptr;
    }

    auto state = std::make_unique<KernelState>();
    state->crc = crc;
    state->channels = channels;
    state->frames = frameCount;

    const int segSize = PConvDouble::ChooseOptimalSegmentSize(static_cast<int>(frameCount));
    bool loadOk = false;

    if (channels == 1u) {
        std::vector<double> ch1(frameCount);
        for (size_t i = 0; i < frameCount; ++i) {
            const double s = interleavedSamples[i];
            ch1[i] = std::isfinite(s) ? s : 0.0;
        }
        const int r1 = state->ch1.LoadKernel(ch1.data(), static_cast<int>(frameCount), segSize);
        const int r2 = state->ch2.LoadKernel(ch1.data(), static_cast<int>(frameCount), segSize);
        loadOk = (r1 != 0 && r2 != 0);
        state->isQuad = false;
    } else if (channels == 2u) {
        std::vector<double> ch1(frameCount);
        std::vector<double> ch2(frameCount);
        for (size_t i = 0; i < frameCount; ++i) {
            const double l = interleavedSamples[i * 2u];
            const double r = interleavedSamples[i * 2u + 1u];
            ch1[i] = std::isfinite(l) ? l : 0.0;
            ch2[i] = std::isfinite(r) ? r : 0.0;
        }
        const int r1 = state->ch1.LoadKernel(ch1.data(), static_cast<int>(frameCount), segSize);
        const int r2 = state->ch2.LoadKernel(ch2.data(), static_cast<int>(frameCount), segSize);
        loadOk = (r1 != 0 && r2 != 0);
        state->isQuad = false;
    } else if (channels == 4u) {
        // 4-channel True-Stereo IRS layout: ch0=L->L, ch1=L->R, ch2=R->L, ch3=R->R.
        std::vector<double> ch1(frameCount);
        std::vector<double> ch2(frameCount);
        std::vector<double> ch3(frameCount);
        std::vector<double> ch4(frameCount);
        for (size_t i = 0; i < frameCount; ++i) {
            const double s0 = interleavedSamples[i * 4u];
            const double s1 = interleavedSamples[i * 4u + 1u];
            const double s2 = interleavedSamples[i * 4u + 2u];
            const double s3 = interleavedSamples[i * 4u + 3u];
            ch1[i] = std::isfinite(s0) ? s0 : 0.0;
            ch2[i] = std::isfinite(s1) ? s1 : 0.0;
            ch3[i] = std::isfinite(s2) ? s2 : 0.0;
            ch4[i] = std::isfinite(s3) ? s3 : 0.0;
        }
        const int r1 = state->ch1.LoadKernel(ch1.data(), static_cast<int>(frameCount), segSize);
        const int r2 = state->ch2.LoadKernel(ch2.data(), static_cast<int>(frameCount), segSize);
        const int r3 = state->ch3.LoadKernel(ch3.data(), static_cast<int>(frameCount), segSize);
        const int r4 = state->ch4.LoadKernel(ch4.data(), static_cast<int>(frameCount), segSize);
        loadOk = (r1 != 0 && r2 != 0 && r3 != 0 && r4 != 0);
        state->isQuad = loadOk;
    }

    if (!loadOk) {
        VIPER_LOGE("Convolver: PConvDouble::LoadKernel failed (ch=%u frames=%u)", channels, frameCount);
        return nullptr;
    }

    state->ResetState();
    state->usable = true;
    return state;
}

bool Convolver::LoadKernelDirectDouble(
    const double *interleavedSamples,
    uint32_t frameCount,
    uint32_t channels,
    uint32_t crc
) {
    if (!interleavedSamples || frameCount == 0u || channels == 0u) {
        UnloadKernel();
        return true;
    }
    if (frameCount < 16u || frameCount > kMaxConvolverFrames
        || (channels != 1u && channels != 2u && channels != 4u)) {
        return false;
    }

    if (crc == 0u) {
        const size_t byteLen =
            static_cast<size_t>(frameCount) * static_cast<size_t>(channels) * sizeof(double);
        crc = calculate_crc32(reinterpret_cast<const uint8_t *>(interleavedSamples), byteLen);
    }

    {
        std::lock_guard<std::mutex> g(writerMutex);
        DrainRetiredOffRt();
        if (hasUsableKernelFlag.load(std::memory_order_acquire)
            && lastPublishedCrc == crc
            && lastPublishedChannels == channels
            && lastPublishedFrames == frameCount) {
            return true;
        }
    }

    // Build all PConvDouble 64-bit FFT plans OFF any lock so audio never stalls!
    auto built = BuildKernelStateDouble(interleavedSamples, frameCount, channels, crc);
    if (!built) {
        return false;
    }

    KernelState *unclaimed = nullptr;
    {
        std::lock_guard<std::mutex> g(writerMutex);
        DrainRetiredOffRt();
        unclaimed = pendingState.exchange(built.release(), std::memory_order_acq_rel);
        lastPublishedCrc = crc;
        lastPublishedChannels = channels;
        lastPublishedFrames = frameCount;
        currentKernelBufferCrc = crc;
        memset(kernelFilePath, 0, sizeof(kernelFilePath));
        kernelId.store(crc, std::memory_order_release);
        hasUsableKernelFlag.store(true, std::memory_order_release);
    }
    if (unclaimed != nullptr && unclaimed != reinterpret_cast<KernelState *>(UnloadSentinelRaw())) {
        delete unclaimed;
    }
    return true;
}

bool Convolver::LoadKernelDirect(
    const float *interleavedSamples,
    uint32_t frameCount,
    uint32_t channels,
    uint32_t crc
) {
    if (!interleavedSamples || frameCount == 0u || channels == 0u) {
        UnloadKernel();
        return true;
    }
    if (frameCount < 16u || frameCount > kMaxConvolverFrames
        || (channels != 1u && channels != 2u && channels != 4u)) {
        return false;
    }

    const size_t total = static_cast<size_t>(frameCount) * static_cast<size_t>(channels);
    if (crc == 0u) {
        crc = calculate_crc32(
            reinterpret_cast<const uint8_t *>(interleavedSamples),
            total * sizeof(float)
        );
    }

    std::vector<double> promoted(total);
    SimdDouble::ConvertFloatToDouble(promoted.data(), interleavedSamples, total);
    return LoadKernelDirectDouble(promoted.data(), frameCount, channels, crc);
}

void Convolver::UnloadKernel() {
    KernelState *unclaimed = nullptr;
    {
        std::lock_guard<std::mutex> g(writerMutex);
        DrainRetiredOffRt();
        unclaimed = pendingState.exchange(
            reinterpret_cast<KernelState *>(UnloadSentinelRaw()),
            std::memory_order_acq_rel
        );
        lastPublishedCrc = 0;
        lastPublishedChannels = 0;
        lastPublishedFrames = 0;
        currentKernelBufferCrc = 0;
        kernelId.store(0u, std::memory_order_release);
        hasUsableKernelFlag.store(false, std::memory_order_release);
        memset(kernelFilePath, 0, sizeof(kernelFilePath));
    }
    if (unclaimed != nullptr && unclaimed != reinterpret_cast<KernelState *>(UnloadSentinelRaw())) {
        delete unclaimed;
    }
    ClearKernelBuffer();
}

void Convolver::CommitKernelBuffer(
    uint32_t param_1, uint32_t param_2, uint32_t newKernelId
) {
    if (this->kernelBuffer == nullptr || this->expectedSize != param_1
        || this->currentSize == 0) {
        VIPER_LOGW(
            "Convolver::CommitKernelBuffer rejected: buf=%p expected=%u param1=%u current=%u",
            this->kernelBuffer,
            this->expectedSize,
            param_1,
            this->currentSize
        );
        ClearKernelBuffer();
        return;
    }

    const bool validChannels =
        (this->channelCount == 1 || this->channelCount == 2 || this->channelCount == 4);
    const uint32_t calculatedCrc = calculate_crc32(
        reinterpret_cast<const uint8_t *>(this->kernelBuffer),
        static_cast<size_t>(this->currentSize) * sizeof(float)
    );
    if (!validChannels || calculatedCrc != param_2) {
        VIPER_LOGE(
            "Convolver::CommitKernelBuffer CRC/channel mismatch (ch=%u calc=0x%08X exp=0x%08X)",
            this->channelCount,
            calculatedCrc,
            param_2
        );
        ClearKernelBuffer();
        return;
    }

    const uint32_t framesPerChannel = this->currentSize / this->channelCount;
    const bool ok =
        LoadKernelDirect(this->kernelBuffer, framesPerChannel, this->channelCount, calculatedCrc);
    if (ok) {
        this->kernelId.store(newKernelId, std::memory_order_release);
    } else {
        UnloadKernel();
    }
    ClearKernelBuffer();
}

bool Convolver::GetEnabled() {
    return this->enable.load(std::memory_order_acquire);
}

bool Convolver::HasUsableKernel() {
    return this->hasUsableKernelFlag.load(std::memory_order_acquire);
}

uint32_t Convolver::GetKernelID() {
    return this->kernelId.load(std::memory_order_acquire);
}

void Convolver::PrepareKernelBuffer(uint32_t param_1, uint32_t param_2, int32_t param_3) {
    if (param_3 == 0) {
        if ((param_2 == 1 || param_2 == 2 || param_2 == 4) && param_1 > 0
            && param_1 <= kMaxConvolverFrames) {
            delete[] this->kernelBuffer;
            this->kernelBuffer = new float[param_1];
            this->expectedSize = param_1;
            this->currentSize = 0;
            this->channelCount = param_2;
        }
    } else {
        UnloadKernel();
    }
}

void Convolver::ProcessKernelChunk(
    KernelState &state, const double *srcPtr, double *dstPtr, uint32_t n
) noexcept {
    const bool quadActive =
        state.isQuad && state.ch3.InstanceUsable() && state.ch4.InstanceUsable();
    if (quadActive) {
        for (uint32_t i = 0; i < n; i++) {
            const double inL = srcPtr[static_cast<size_t>(i) * 2u];
            const double inR = srcPtr[static_cast<size_t>(i) * 2u + 1u];
            this->quadBufL1[i] = inL;
            this->quadBufL2[i] = inL;
            this->quadBufR1[i] = inR;
            this->quadBufR2[i] = inR;
        }
        state.ch1.Convolve(this->quadBufL1.data(), n); // L -> L
        state.ch2.Convolve(this->quadBufL2.data(), n); // L -> R
        state.ch3.Convolve(this->quadBufR1.data(), n); // R -> L
        state.ch4.Convolve(this->quadBufR2.data(), n); // R -> R
        for (uint32_t i = 0; i < n; i++) {
            dstPtr[static_cast<size_t>(i) * 2u] = this->quadBufL1[i] + this->quadBufR1[i];
            dstPtr[static_cast<size_t>(i) * 2u + 1u] = this->quadBufL2[i] + this->quadBufR2[i];
        }
    } else {
        if (srcPtr != dstPtr) {
            memcpy(dstPtr, srcPtr, static_cast<size_t>(n) * 2u * sizeof(double));
        }
        state.ch1.ConvolveInterleaved(dstPtr, 0, n);
        state.ch2.ConvolveInterleaved(dstPtr, 1, n);
    }
}

uint32_t Convolver::Process(double *source, double *dest, uint32_t frameSize) {
    // 100% wait-free RT handoff: claim any pending kernel swap immediately so
    // Process() never contends on a mutex and never drops a block to dry audio.
    ApplyPendingSwapOnRt();

    if (this->enable.load(std::memory_order_acquire) && frameSize > 0u) {
        if (activeState && activeState->usable
            && activeState->ch1.InstanceUsable() && activeState->ch2.InstanceUsable()) {
            const double targetGain = this->outputGain.load(std::memory_order_relaxed);
            const bool applyGain = (std::fabs(targetGain - 1.0) > 1e-6)
                                   || (std::fabs(this->smoothedGain - 1.0) > 1e-6);
            constexpr double gainSmoothCoeff = 0.005;

            for (uint32_t off = 0; off < frameSize; off += kConvChunkFrames) {
                const uint32_t n = (frameSize - off < kConvChunkFrames)
                                       ? (frameSize - off)
                                       : kConvChunkFrames;
                const double *srcPtr = source + static_cast<size_t>(off) * 2u;
                double *bufPtr = dest + static_cast<size_t>(off) * 2u;

                const bool crossfading =
                    (fadingOutState && fadingOutState->usable
                     && fadingOutState->ch1.InstanceUsable()
                     && fadingOutState->ch2.InstanceUsable()
                     && this->fadeLen > 0u && this->fadePos < this->fadeLen);

                if (crossfading) {
                    // Preserve input before in-place overwrite so both states see exact dry audio
                    memcpy(
                        this->fadeInputCopy.data(),
                        srcPtr,
                        static_cast<size_t>(n) * 2u * sizeof(double)
                    );
                    ProcessKernelChunk(*activeState, this->fadeInputCopy.data(), bufPtr, n);
                    ProcessKernelChunk(
                        *fadingOutState, this->fadeInputCopy.data(), this->fadeOldOut.data(), n
                    );

                    const double invLen = kPi / static_cast<double>(this->fadeLen);
                    for (uint32_t i = 0; i < n; ++i) {
                        const double alpha = (this->fadePos < this->fadeLen)
                            ? (0.5 * (1.0 - std::cos(static_cast<double>(this->fadePos) * invLen)))
                            : 1.0;
                        const double inv = 1.0 - alpha;
                        bufPtr[static_cast<size_t>(i) * 2u] =
                            this->fadeOldOut[static_cast<size_t>(i) * 2u] * inv
                            + bufPtr[static_cast<size_t>(i) * 2u] * alpha;
                        bufPtr[static_cast<size_t>(i) * 2u + 1u] =
                            this->fadeOldOut[static_cast<size_t>(i) * 2u + 1u] * inv
                            + bufPtr[static_cast<size_t>(i) * 2u + 1u] * alpha;
                        if (this->fadePos < this->fadeLen) {
                            ++this->fadePos;
                        }
                    }

                    // Park finished fade-out state in atomic retired slot (zero RT free!)
                    if (this->fadePos >= this->fadeLen) {
                        RetireOnRt(fadingOutState);
                    }
                } else {
                    ProcessKernelChunk(*activeState, srcPtr, bufPtr, n);
                }

                if (this->isValidCrossChannel.load(std::memory_order_relaxed)) {
                    const double cc = this->crossChannel.load(std::memory_order_relaxed);
                    for (uint32_t i = 0; i < n; i++) {
                        const double L = bufPtr[static_cast<size_t>(i) * 2u];
                        const double R = bufPtr[static_cast<size_t>(i) * 2u + 1u];
                        bufPtr[static_cast<size_t>(i) * 2u] = L + cc * (R - L);
                        bufPtr[static_cast<size_t>(i) * 2u + 1u] = R + cc * (L - R);
                    }
                }

                if (applyGain) {
                    for (uint32_t i = 0; i < n; i++) {
                        this->smoothedGain += gainSmoothCoeff * (targetGain - this->smoothedGain);
                        bufPtr[static_cast<size_t>(i) * 2u] *= this->smoothedGain;
                        bufPtr[static_cast<size_t>(i) * 2u + 1u] *= this->smoothedGain;
                    }
                }
            }

            return frameSize;
        }
    }

    if (source != dest && frameSize > 0u) {
        memcpy(dest, source, static_cast<size_t>(frameSize) * 2u * sizeof(double));
    }
    return frameSize;
}

void Convolver::Reset() {
    ApplyPendingSwapOnRt();
    if (activeState) {
        activeState->ResetState();
    }
    this->fadePos = this->fadeLen;
    RetireOnRt(fadingOutState);
    this->smoothedGain = this->outputGain.load(std::memory_order_relaxed);
}

void Convolver::SetCrossChannel(float cc) {
    if (!std::isfinite(cc) || cc <= 0.0f) {
        this->isValidCrossChannel.store(false, std::memory_order_relaxed);
        this->crossChannel.store(0.0, std::memory_order_relaxed);
        return;
    }
    if (cc > 1.0f) {
        cc = 1.0f;
    }
    this->crossChannel.store(static_cast<double>(cc), std::memory_order_relaxed);
    this->isValidCrossChannel.store(true, std::memory_order_relaxed);
}

void Convolver::SetGainDb(float gainDb) {
    if (!std::isfinite(gainDb)) gainDb = 0.0f;
    if (gainDb < -24.0f) gainDb = -24.0f;
    if (gainDb > 12.0f) gainDb = 12.0f;
    this->outputGain.store(std::pow(10.0, static_cast<double>(gainDb) / 20.0), std::memory_order_relaxed);
}

void Convolver::SetEnable(bool enabled) {
    const bool prev = this->enable.exchange(enabled, std::memory_order_acq_rel);
    if (prev != enabled) {
        Reset();
    }
}

void Convolver::SetKernel(const char *path) {
    if (path == nullptr || strlen(path) == 0) return;
    {
        std::lock_guard<std::mutex> g(writerMutex);
        if (strcmp(path, this->kernelFilePath) == 0) return;
    }

    WavData wav;
    if (!ReadWavFile(path, &wav)) {
        UnloadKernel();
        return;
    }

    const bool ok = LoadKernelDirect(wav.samples, wav.frameCount, wav.channels, 0);
    delete[] wav.samples;

    if (ok) {
        std::lock_guard<std::mutex> g(writerMutex);
        const size_t pathLen = strlen(path);
        const size_t copyLen =
            (pathLen < sizeof(this->kernelFilePath) - 1) ? pathLen : (sizeof(this->kernelFilePath) - 1);
        memcpy(this->kernelFilePath, path, copyLen);
        this->kernelFilePath[copyLen] = '\0';
        this->kernelId.store(0u, std::memory_order_release);
    } else {
        UnloadKernel();
    }
}

void Convolver::SetKernel(float *buf, uint32_t len) {
    if (buf == nullptr || len < 16u) return;
    LoadKernelDirect(buf, len, 1u, 0u);
}

void Convolver::SetKernelBuffer(uint32_t /*param_1*/, float *buf, uint32_t len) {
    if (buf == nullptr || len == 0 || this->expectedSize == 0 || this->kernelBuffer == nullptr) {
        return;
    }
    const uint32_t remaining =
        (this->currentSize < this->expectedSize) ? (this->expectedSize - this->currentSize) : 0;
    const uint32_t toCopy = std::min(len, remaining);
    if (toCopy == 0) return;
    memcpy(this->kernelBuffer + this->currentSize, buf, static_cast<size_t>(toCopy) * sizeof(float));
    this->currentSize += toCopy;
}

void Convolver::SetKernelStereo(float *left, float *right, uint32_t len) {
    if (left == nullptr || right == nullptr || len < 16u || len > kMaxConvolverFrames) return;
    std::vector<double> interleaved(static_cast<size_t>(len) * 2u);
    for (size_t i = 0; i < len; ++i) {
        interleaved[i * 2u] = static_cast<double>(left[i]);
        interleaved[i * 2u + 1u] = static_cast<double>(right[i]);
    }
    LoadKernelDirectDouble(interleaved.data(), len, 2u, 0u);
}

void Convolver::SetSamplingRate(uint32_t sr) {
    if (sr >= 8000u && sr <= 768000u) {
        this->samplingRate.store(sr, std::memory_order_release);
    }
}
