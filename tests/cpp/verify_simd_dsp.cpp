#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <new>
#include <vector>

#include "ViPER4WindowsAPO/SharedStats.h"
#include "ViPERDSP/include/ViPERParams.h"
#include "ViPERDSP/viper/ViPER.h"
#include "ViPERDSP/viper/constants.h"
#include "ViPERDSP/viper/effects/LiveprogWrapper.h"
#include "ViPERDSP/viper/effects/ParametricEQ.h"
#include "ViPERDSP/viper/effects/ViPERDDC.h"
#include "ViPERDSP/viper/effects/Visualizer.h"
#include "ViPERDSP/viper/utils/DoubleFft.h"
#include "ViPERDSP/viper/utils/MultiBiquad.h"
#include "ViPERDSP/viper/utils/PConvDouble.h"
#include "ViPERDSP/viper/utils/simd/SimdDouble.h"

namespace {

std::atomic<bool> g_trackAllocs{false};
std::atomic<uint64_t> g_allocCount{0};

} // namespace

void *operator new(std::size_t sz) {
    if (g_trackAllocs.load(std::memory_order_relaxed)) {
        g_allocCount.fetch_add(1, std::memory_order_relaxed);
    }
    if (sz == 0) sz = 1;
    void *p = std::malloc(sz);
    if (!p) throw std::bad_alloc();
    return p;
}

void *operator new(std::size_t sz, std::align_val_t al) {
    if (g_trackAllocs.load(std::memory_order_relaxed)) {
        g_allocCount.fetch_add(1, std::memory_order_relaxed);
    }
    if (sz == 0) sz = 1;
#if defined(_MSC_VER) || defined(_WIN32)
    void *p = _aligned_malloc(sz, static_cast<std::size_t>(al));
#else
    void *p = nullptr;
    if (posix_memalign(&p, std::max<std::size_t>(sizeof(void *), static_cast<std::size_t>(al)), sz) != 0) {
        p = nullptr;
    }
#endif
    if (!p) throw std::bad_alloc();
    return p;
}

void operator delete(void *p) noexcept {
    std::free(p);
}

void operator delete(void *p, std::size_t) noexcept {
    std::free(p);
}

void operator delete(void *p, std::align_val_t) noexcept {
#if defined(_MSC_VER) || defined(_WIN32)
    _aligned_free(p);
#else
    std::free(p);
#endif
}

void operator delete(void *p, std::size_t, std::align_val_t al) noexcept {
    operator delete(p, al);
}

namespace {

int g_failures = 0;

void Check(bool cond, const char *msg) {
    if (!cond) {
        std::fprintf(stderr, "[FAIL] %s\n", msg);
        ++g_failures;
    }
}

void TestSimdDispatchAndEquivalence() {
    using namespace SimdDouble;

    {
        CpuIdBits sse2Only{};
        sse2Only.maxLeaf = 7u;
        Check(SelectSimdTier(sse2Only) == SimdTier::Sse2, "CPUID SSE2-only fallback");

        CpuIdBits avx2NoBmi2{};
        avx2NoBmi2.maxLeaf = 7u;
        avx2NoBmi2.leaf1Ecx = (1u << 12) | (1u << 27) | (1u << 28) | (1u << 29);
        avx2NoBmi2.leaf7Ebx = (1u << 3) | (1u << 5); // missing BMI2 (bit 8)
        avx2NoBmi2.xcr0 = 0x06ull;
        Check(SelectSimdTier(avx2NoBmi2) == SimdTier::Sse2, "CPUID missing BMI2 falls back to SSE2");

        CpuIdBits avx2Full = avx2NoBmi2;
        avx2Full.leaf7Ebx |= (1u << 8);
        Check(SelectSimdTier(avx2Full) == SimdTier::Avx2, "CPUID full AVX2+FMA+BMI1+BMI2");

        CpuIdBits avx512NoXcr0 = avx2Full;
        avx512NoXcr0.leaf7Ebx |= (1u << 16) | (1u << 17) | (1u << 28) | (1u << 30) | (1u << 31);
        Check(SelectSimdTier(avx512NoXcr0) == SimdTier::Avx2, "CPUID AVX512 without ZMM XCR0 falls back to AVX2");

        CpuIdBits avx512Full = avx512NoXcr0;
        avx512Full.xcr0 = 0xE6ull;
        Check(SelectSimdTier(avx512Full) == SimdTier::Avx512, "CPUID full AVX512 + XCR0");
    }

    const SimdTier hostTier = DetectSimdTier();
    std::printf("[INFO] Host arch=%s detected SIMD tier=%s\n", VIPER_ARCHITECTURE, SimdTierName(hostTier));

#if defined(_M_ARM64) || defined(__aarch64__)
    Check(hostTier == SimdTier::Neon, "ARM64 host must detect SimdTier::Neon");
    Check(std::strcmp(VIPER_ARCHITECTURE, "ARM64") == 0, "VIPER_ARCHITECTURE == ARM64");
#endif

    const size_t lengths[] = {0, 1, 2, 3, 5, 7, 8, 9, 15, 16, 17, 63, 129, 1025};
    for (size_t n : lengths) {
        std::vector<float> srcF(n);
        std::vector<double> refD(n), simdD(n);
        std::vector<float> refF(n), simdF(n);
        for (size_t i = 0; i < n; ++i) {
            srcF[i] = static_cast<float>(std::sin(static_cast<double>(i) * 0.173) * 0.9);
        }

        v4w_simd_f32_to_f64_sse2(refD.data(), srcF.data(), n);
        ConvertFloatToDouble(simdD.data(), srcF.data(), n);
        double maxErr = 0.0;
        for (size_t i = 0; i < n; ++i) maxErr = std::max(maxErr, std::fabs(refD[i] - simdD[i]));
        Check(maxErr == 0.0, "ConvertFloatToDouble exact parity");

        v4w_simd_f64_to_f32_sse2(refF.data(), refD.data(), n);
        ConvertDoubleToFloat(simdF.data(), simdD.data(), n);
        double maxErrF = 0.0;
        for (size_t i = 0; i < n; ++i) maxErrF = std::max(maxErrF, std::fabs(double(refF[i]) - double(simdF[i])));
        Check(maxErrF == 0.0, "ConvertDoubleToFloat exact parity");

        std::vector<double> aRef = refD, aSimd = simdD;
        v4w_simd_scale_f64_sse2(aRef.data(), n, 0.73125);
        ScaleDouble(aSimd.data(), n, 0.73125);
        maxErr = 0.0;
        for (size_t i = 0; i < n; ++i) maxErr = std::max(maxErr, std::fabs(aRef[i] - aSimd[i]));
        Check(maxErr < 1e-14, "ScaleDouble parity");

        v4w_simd_add_f64_sse2(aRef.data(), refD.data(), n);
        AddDouble(aSimd.data(), simdD.data(), n);
        maxErr = 0.0;
        for (size_t i = 0; i < n; ++i) maxErr = std::max(maxErr, std::fabs(aRef[i] - aSimd[i]));
        Check(maxErr < 1e-14, "AddDouble parity");

        ZeroDouble(aSimd.data(), n);
        for (size_t i = 0; i < n; ++i) Check(aSimd[i] == 0.0, "ZeroDouble zeroes all elements");

        std::vector<double> panRef(n * 2u), panSimd(n * 2u);
        for (size_t i = 0; i < n * 2u; ++i) {
            panRef[i] = panSimd[i] = std::cos(static_cast<double>(i) * 0.23);
        }
        v4w_simd_pan_stereo_f64_sse2(panRef.data(), n, 0.65, 1.15);
        PanStereoDouble(panSimd.data(), n, 0.65, 1.15);
        maxErr = 0.0;
        for (size_t i = 0; i < n * 2u; ++i) maxErr = std::max(maxErr, std::fabs(panRef[i] - panSimd[i]));
        Check(maxErr < 1e-14, "PanStereoDouble parity");

        std::vector<double> xRe(n), xIm(n), hRe(n), hIm(n);
        std::vector<double> yReRef(n), yImRef(n), yReSimd(n), yImSimd(n);
        for (size_t i = 0; i < n; ++i) {
            const double t = static_cast<double>(i) * 0.11;
            xRe[i] = std::sin(t);
            xIm[i] = std::cos(t * 1.3);
            hRe[i] = std::cos(t * 0.7);
            hIm[i] = -std::sin(t * 0.9);
            yReRef[i] = yReSimd[i] = 0.25 * std::sin(t * 2.1);
            yImRef[i] = yImSimd[i] = -0.15 * std::cos(t * 1.7);
        }
        v4w_simd_complex_mac_planar_f64_sse2(
            yReRef.data(), yImRef.data(), xRe.data(), xIm.data(), hRe.data(), hIm.data(), n
        );
        ComplexMacPlanarDouble(
            yReSimd.data(), yImSimd.data(), xRe.data(), xIm.data(), hRe.data(), hIm.data(), n
        );
        maxErr = 0.0;
        for (size_t i = 0; i < n; ++i) {
            maxErr = std::max(maxErr, std::fabs(yReRef[i] - yReSimd[i]));
            maxErr = std::max(maxErr, std::fabs(yImRef[i] - yImSimd[i]));
        }
        Check(maxErr < 1e-13, "ComplexMacPlanarDouble parity");

        std::vector<double> uReR = yReRef, uImR = yImRef, vReR = xRe, vImR = xIm;
        std::vector<double> uReS = yReRef, uImS = yImRef, vReS = xRe, vImS = xIm;
        v4w_simd_fft_butterfly_f64_sse2(
            uReR.data(), uImR.data(), vReR.data(), vImR.data(), hRe.data(), hIm.data(), n
        );
        FftButterflyPlanarDouble(
            uReS.data(), uImS.data(), vReS.data(), vImS.data(), hRe.data(), hIm.data(), n
        );
        maxErr = 0.0;
        for (size_t i = 0; i < n; ++i) {
            maxErr = std::max(maxErr, std::fabs(uReR[i] - uReS[i]));
            maxErr = std::max(maxErr, std::fabs(uImR[i] - uImS[i]));
            maxErr = std::max(maxErr, std::fabs(vReR[i] - vReS[i]));
            maxErr = std::max(maxErr, std::fabs(vImR[i] - vImS[i]));
        }
        Check(maxErr < 1e-13, "FftButterflyPlanarDouble parity");
    }
}

void TestBiquadAndDdcStereoSimd() {
    MultiBiquad simdL, simdR, refL, refR;
    simdL.RefreshFilter(MultiBiquad::PEAK, 6.0, 120.0, 192000, 4.5, false);
    simdR.RefreshFilter(MultiBiquad::PEAK, 6.0, 120.0, 192000, 4.5, false);
    refL.RefreshFilter(MultiBiquad::PEAK, 6.0, 120.0, 192000, 4.5, false);
    refR.RefreshFilter(MultiBiquad::PEAK, 6.0, 120.0, 192000, 4.5, false);

    double maxErr = 0.0;
    for (int i = 0; i < 2048; ++i) {
        double sL = std::sin(2.0 * 3.14159265358979323846 * 120.0 * i / 192000.0);
        double sR = std::cos(2.0 * 3.14159265358979323846 * 315.0 * i / 192000.0);
        double rL = refL.ProcessSample(sL);
        double rR = refR.ProcessSample(sR);
        MultiBiquad::ProcessStereoPair(simdL, simdR, sL, sR);
        maxErr = std::max(maxErr, std::fabs(sL - rL));
        maxErr = std::max(maxErr, std::fabs(sR - rR));
    }
    std::printf("[INFO] MultiBiquad::ProcessStereoPair maxErr=%.3e\n", maxErr);
    Check(maxErr < 1e-11, "MultiBiquad::ProcessStereoPair parity");

    ViPERDDC ddc;
    ddc.SetSamplingRate(192000);
    float coeffs[5] = {1.02f, -1.96f, 0.942f, 1.96f, -0.962f};
    ddc.SetCoeffs(5, coeffs, coeffs);
    ddc.SetEnable(true);
    std::vector<double> buf(512 * 2, 0.0);
    for (size_t i = 0; i < 512; ++i) {
        buf[i * 2] = std::sin(0.05 * static_cast<double>(i));
        buf[i * 2 + 1] = std::cos(0.07 * static_cast<double>(i));
    }
    ddc.Process(buf.data(), 512);
    for (double v : buf) {
        Check(std::isfinite(v) && std::fabs(v) < 10.0, "ViPERDDC output finite and bounded");
    }
}

void TestDoubleFftAndPConv() {
    DoubleFft fft;
    Check(fft.Init(2048), "DoubleFft Init(2048)");
    std::vector<double> in(2048), out(2048);
    std::vector<double> re(fft.FreqBins()), im(fft.FreqBins());
    for (size_t i = 0; i < 2048; ++i) {
        in[i] = std::sin(2.0 * 3.14159265358979323846 * 17.0 * i / 2048.0)
              + 0.35 * std::cos(2.0 * 3.14159265358979323846 * 113.0 * i / 2048.0);
    }
    fft.ForwardReal(in.data(), re.data(), im.data());
    fft.InverseReal(re.data(), im.data(), out.data());
    double maxErr = 0.0;
    for (size_t i = 0; i < 2048; ++i) maxErr = std::max(maxErr, std::fabs(in[i] - out[i]));
    Check(maxErr < 1e-13, "DoubleFft round-trip error < 1e-13");

    constexpr int kIrLen = 2500;
    constexpr int kSigLen = 4096;
    std::vector<double> ir(kIrLen, 0.0);
    ir[0] = 0.6;
    ir[37] = -0.25;
    ir[600] = 0.15;
    ir[1999] = -0.1;

    std::vector<double> sig(kSigLen), convOut(kSigLen), refOut(kSigLen, 0.0);
    for (int i = 0; i < kSigLen; ++i) {
        sig[i] = std::sin(0.091 * i) * 0.5 + std::cos(0.317 * i) * 0.25;
        convOut[i] = sig[i];
        for (int k = 0; k < kIrLen && k <= i; ++k) {
            refOut[i] += sig[i - k] * ir[k];
        }
    }

    PConvDouble conv;
    Check(conv.LoadKernel(ir.data(), kIrLen, 512) > 1, "PConvDouble LoadKernel multi-segment");
    for (int off = 0; off < kSigLen; off += 128) {
        conv.Convolve(convOut.data() + off, 128);
    }
    double pconvErr = 0.0;
    for (int i = 0; i < kSigLen; ++i) {
        pconvErr = std::max(pconvErr, std::fabs(convOut[i] - refOut[i]));
    }
    Check(pconvErr < 1e-12, "PConvDouble multi-segment exact parity < 1e-12");
}

void TestLiveprogSandboxAndHardening() {
    auto lp = std::make_unique<LiveprogWrapper>();

    const char *blockedScripts[] = {
        "@init\nbase64_encodeF2F(\"a\", \"b\");\n@sample\nspl0 = spl0;\n",
        "@init\nls();\n@sample\nspl0 = spl0;\n",
        "@init\nsleep(1000);\n@sample\nspl0 = spl0;\n",
        "@init\nThreadCreate(0);\n@sample\nspl0 = spl0;\n",
        "@init\nmovingMinMaxInit(0, 16);\n@sample\nspl0 = spl0;\n",
    };
    for (const char *src : blockedScripts) {
        LiveprogCompileReport rep{};
        const bool ok = lp->loadScript(src, 48000, &rep);
        Check(!ok, "Liveprog sandbox must reject blocked built-in");
    }

    // Verify hardened iirHilbertInit + iirHilbertProcess still works and survives RAM pointer overwrite!
    const char *hilbertAttack =
        "@init\n"
        "sz = iirHilbertInit(0, 8, 0.05);\n"
        "0[2] = 99999999;\n"
        "0[3] = 99999999;\n"
        "0[4] = 99999999;\n"
        "0[5] = 99999999;\n"
        "@sample\n"
        "iirHilbertProcess(0, spl0, 500);\n"
        "spl0 = 500[0];\n"
        "spl1 = 500[1];\n";
    LiveprogCompileReport rep{};
    Check(lp->loadScript(hilbertAttack, 48000, &rep), "Hardened iirHilbert script compiles cleanly");
    double stereo[64 * 2] = {};
    for (int i = 0; i < 64; ++i) {
        stereo[i * 2] = std::sin(0.1 * i);
        stereo[i * 2 + 1] = std::cos(0.1 * i);
    }
    lp->process(stereo, 64, 2, 48000);
    for (double v : stereo) {
        Check(std::isfinite(v), "Hardened iirHilbert survives RAM pointer overwrite cleanly");
    }
}

void TestViper64BitPrecisionAndRtZeroAlloc() {
    auto viper = std::make_unique<ViPER>();
    viper->SetSamplingRate(192000);
    viper->PrepareForMaxFrames(4096);
    viper->DispatchCommand(PARAM_HP_EQ_ENABLE, 1, 0, 0, 0, 0, nullptr);
    viper->DispatchCommand(PARAM_HP_BASS_ENABLE, 1, 0, 0, 0, 0, nullptr);
    viper->DispatchCommand(PARAM_HP_CLARITY_ENABLE, 1, 0, 0, 0, 0, nullptr);
    viper->SetTruePeakLimiterMode(true);

    auto peq = std::make_unique<ParametricEQ>();
    peq->SetSamplingRate(192000);
    peq->SetBandCount(10);
    peq->SetEnable(true);
    for (uint32_t b = 0; b < 10; ++b) {
        const float fc = 28.0f + static_cast<float>(b) * 22.0f;
        peq->SetBand(b, MultiBiquad::PEAK, fc, 12.0f, (b % 2 == 0) ? 12.0f : -12.0f);
    }
    std::vector<double> stereo(2048 * 2, 0.0);
    const double atten = std::pow(10.0, -30.0 / 20.0);
    const double boost = std::pow(10.0, 30.0 / 20.0);
    for (size_t i = 0; i < 2048; ++i) {
        const double s = std::sin(2.0 * 3.14159265358979323846 * 1000.0 * i / 192000.0) * atten;
        stereo[i * 2] = s;
        stereo[i * 2 + 1] = s;
    }
    peq->Process(stereo.data(), 2048);
    SimdDouble::ScaleDouble(stereo.data(), stereo.size(), boost);
    bool allFinite = true;
    for (double v : stereo) {
        if (!std::isfinite(v)) { allFinite = false; break; }
    }
    Check(allFinite, "High-Q 192kHz 64-bit PEQ stays strictly finite");

    // Verify active DSP chain executes with ZERO RT heap allocations
    std::vector<double> block(256 * 2, 0.0);
    for (size_t i = 0; i < 256; ++i) {
        block[i * 2] = 0.25 * std::sin(0.04 * static_cast<double>(i));
        block[i * 2 + 1] = 0.25 * std::cos(0.04 * static_cast<double>(i));
    }
    viper->process(block, 256);
    g_allocCount.store(0, std::memory_order_relaxed);
    g_trackAllocs.store(true, std::memory_order_release);
    for (int iter = 0; iter < 16; ++iter) {
        viper->process(block, 256);
    }
    g_trackAllocs.store(false, std::memory_order_release);
    const uint64_t rtAllocs = g_allocCount.load(std::memory_order_relaxed);
    std::printf("[INFO] ViPER::process active-DSP RT allocations across 16 blocks = %llu\n",
                static_cast<unsigned long long>(rtAllocs));
    Check(rtAllocs == 0, "ViPER::process active-DSP must execute with ZERO RT heap allocations");

    // Exercise live UpdateStreamTelemetry and verify SharedStats v4 struct + SIMD bitmask when elevated
    std::vector<float> fBuf(256 * 2, 0.1f);
    viper->UpdateStreamTelemetry(fBuf.data(), 256, 2, 192000, 1920, false, true, true, 15u);
    HANDLE hMap = OpenFileMappingW(FILE_MAP_READ, FALSE, VIPER_STATS_SHM_NAME);
    if (hMap) {
        const auto *st = static_cast<const ViPERSharedStats *>(
            MapViewOfFile(hMap, FILE_MAP_READ, 0, 0, sizeof(ViPERSharedStats))
        );
        if (st) {
            const uint32_t sf = st->streamFlags;
            std::printf("[INFO] SharedStats streamFlags=0x%X\n", sf);
            Check((sf & VIPER_STREAM_FLAG_DOUBLE64_DSP) != 0u, "SharedStats sets DOUBLE64_DSP flag");
#if defined(_M_ARM64) || defined(__aarch64__)
            Check((sf & VIPER_STREAM_FLAG_SIMD_NEON) != 0u, "SharedStats sets SIMD_NEON flag on ARM64");
#endif
            UnmapViewOfFile(st);
        }
        CloseHandle(hMap);
    }

    Check(sizeof(ViPERSharedStats) == 9916, "sizeof(ViPERSharedStats) == 9916");
    Check(VIPER_STREAM_FLAG_SIMD_NEON == 0x400u, "VIPER_STREAM_FLAG_SIMD_NEON == 0x400");

    // Multi-instance regression test: verify a second concurrent ViPER instance
    // attaches cleanly to the same Stats_v4 SHM via OpenFileMappingW-first and
    // publishes telemetry cleanly after the first instance releases ownership.
    HANDLE hMap1 = OpenFileMappingW(FILE_MAP_READ, FALSE, VIPER_STATS_SHM_NAME);
    const bool hadStatsShm = (hMap1 != nullptr);
    if (hMap1) CloseHandle(hMap1);

    auto viper2 = std::make_unique<ViPER>();
    viper.reset(); // Hand off Stats_v4 ownership to viper2 while SHM remains mapped
    viper2->SetSamplingRate(96000);
    viper2->PrepareForMaxFrames(4096);
    viper2->UpdateStreamTelemetry(fBuf.data(), 256, 2, 96000, 960, false, true, true, 15u);
    if (hadStatsShm) {
        HANDLE hMap2 = OpenFileMappingW(FILE_MAP_READ, FALSE, VIPER_STATS_SHM_NAME);
        Check(hMap2 != nullptr, "Second concurrent ViPER instance kept Stats_v4 SHM alive after handoff");
        if (hMap2) {
            auto *st2 = static_cast<ViPERSharedStats *>(
                MapViewOfFile(hMap2, FILE_MAP_READ, 0, 0, sizeof(ViPERSharedStats))
            );
            Check(st2 != nullptr, "Mapped Stats_v4 view after concurrent handoff");
            if (st2) {
                Check(st2->streamSampleRate == 96000, "Second concurrent ViPER instance published 96000 Hz telemetry");
                UnmapViewOfFile(st2);
            }
            CloseHandle(hMap2);
        }
    } else {
        std::printf("[INFO] Non-elevated host skipped Global\\ Stats_v4 creation (expected without SeCreateGlobalPrivilege)\n");
    }
}

void TestVisualizerHybridMultiResAndRtZeroAlloc() {
    auto visL = std::make_unique<Visualizer>();
    auto visR = std::make_unique<Visualizer>();
    visL->setFftSize(65536);
    visR->setFftSize(65536);

    constexpr int kSr = 48000;
    constexpr int kBlock = 480; // 10 ms WASAPI block
    std::vector<float> stereo(kBlock * 2, 0.0f);

    // 1. Steady >= 55 Hz hop update rate even when 64K FFT is selected at 48 kHz
    int updates = 0;
    for (int blk = 0; blk < 100; ++blk) {
        const bool uL = visL->process(stereo.data(), kBlock, 2, 0, kSr);
        visR->process(stereo.data(), kBlock, 2, 1, kSr);
        if (uL) ++updates;
    }
    std::printf("[INFO] Visualizer 64K@48kHz updates/sec = %d\n", updates);
    Check(updates >= 55, "Visualizer 64K@48kHz must refresh >= 55 Hz (no 11.7 Hz stall)");

    auto freqToBand = [](float hz, int sr) -> int {
        const float fMin = 20.0f;
        const float fMax = std::min(20000.0f, sr * 0.5f);
        const float norm = std::log(hz / fMin) / std::log(fMax / fMin);
        return std::clamp(static_cast<int>(std::floor(norm * Visualizer::NUM_BANDS)), 0, Visualizer::NUM_BANDS - 1);
    };

    float bands[Visualizer::NUM_BANDS] = {};
    float peaks[Visualizer::NUM_BANDS] = {};

    // 2. Fast EDM 60 Hz kick burst detection (< 35 ms) under 64K @ 48 kHz
    visL->reset();
    for (int blk = 0; blk < 20; ++blk) {
        std::fill(stereo.begin(), stereo.end(), 0.0f);
        visL->process(stereo.data(), kBlock, 2, 0, kSr);
    }
    int sampleCursor = 0;
    for (int blk = 0; blk < 4; ++blk) { // 40 ms burst (check after 35ms / 3.5 blocks)
        const int n = (blk == 3) ? 240 : kBlock; // total = 1680 samples = 35.0 ms
        for (int i = 0; i < n; ++i, ++sampleCursor) {
            const float s = std::sin(2.0f * 3.14159265358979323846f * 60.0f * sampleCursor / kSr);
            stereo[i * 2] = s;
            stereo[i * 2 + 1] = s;
        }
        visL->process(stereo.data(), n, 2, 0, kSr);
    }
    visL->getBandsAndPeaks(bands, peaks);
    const int b60 = freqToBand(60.0f, kSr);
    float peak60 = 0.0f;
    for (int i = std::max(0, b60 - 2); i <= std::min(127, b60 + 2); ++i) peak60 = std::max(peak60, bands[i]);
    std::printf("[INFO] 64K@48kHz 35ms 60Hz kick amplitude = %.4f\n", peak60);
    Check(peak60 >= 0.20f, "64K@48kHz must detect 60 Hz EDM kick within 35 ms (>= -14 dBFS)");

    // 3. Fast EDM 2 kHz vocal/lead burst detection (< 25 ms) under 64K @ 48 kHz
    visL->reset();
    for (int blk = 0; blk < 20; ++blk) {
        std::fill(stereo.begin(), stereo.end(), 0.0f);
        visL->process(stereo.data(), kBlock, 2, 0, kSr);
    }
    sampleCursor = 0;
    for (int blk = 0; blk < 3; ++blk) {
        const int n = (blk == 2) ? 240 : kBlock; // 1200 samples = 25.0 ms
        for (int i = 0; i < n; ++i, ++sampleCursor) {
            const float s = std::sin(2.0f * 3.14159265358979323846f * 2000.0f * sampleCursor / kSr);
            stereo[i * 2] = s;
            stereo[i * 2 + 1] = s;
        }
        visL->process(stereo.data(), n, 2, 0, kSr);
    }
    visL->getBandsAndPeaks(bands, peaks);
    const int b2k = freqToBand(2000.0f, kSr);
    float peak2k = 0.0f;
    for (int i = std::max(0, b2k - 2); i <= std::min(127, b2k + 2); ++i) peak2k = std::max(peak2k, bands[i]);
    std::printf("[INFO] 64K@48kHz 25ms 2kHz vocal amplitude = %.4f\n", peak2k);
    Check(peak2k >= 0.35f, "64K@48kHz must detect 2 kHz vocal transient within 25 ms (>= -9 dBFS)");

    // 4. 0 dBFS calibration across all 3 frequency tiers (35 Hz, 100 Hz, 1 kHz, 10 kHz)
    for (float testHz : {35.0f, 100.0f, 1000.0f, 10000.0f}) {
        visL->reset();
        sampleCursor = 0;
        for (int blk = 0; blk < 160; ++blk) { // 1.6 s steady tone
            for (int i = 0; i < kBlock; ++i, ++sampleCursor) {
                const float s = std::sin(2.0f * 3.14159265358979323846f * testHz * sampleCursor / kSr);
                stereo[i * 2] = s;
                stereo[i * 2 + 1] = s;
            }
            visL->process(stereo.data(), kBlock, 2, 0, kSr);
        }
        visL->getBandsAndPeaks(bands, peaks);
        const int bi = freqToBand(testHz, kSr);
        float pk = 0.0f;
        for (int i = std::max(0, bi - 2); i <= std::min(127, bi + 2); ++i) pk = std::max(pk, bands[i]);
        std::printf("[INFO] 64K@48kHz steady 0dBFS %.0f Hz -> %.4f\n", testHz, pk);
        Check(pk >= 0.85f && pk <= 1.15f, "Hybrid Multi-Res FFT 0 dBFS sine calibration within +/-1.4 dB");
    }

    // 5. Phase-coherent Mid/Side separation on mono 30 Hz sub & out-of-phase 1 kHz + ZERO RT heap allocs
    visL->reset();
    visR->reset();
    float midBands[Visualizer::NUM_BANDS] = {};
    float sideBands[Visualizer::NUM_BANDS] = {};
    sampleCursor = 0;
    for (int blk = 0; blk < 160; ++blk) {
        for (int i = 0; i < kBlock; ++i, ++sampleCursor) {
            const float s = std::sin(2.0f * 3.14159265358979323846f * 30.0f * sampleCursor / kSr);
            stereo[i * 2] = s;
            stereo[i * 2 + 1] = s;
        }
        const bool uL = visL->process(stereo.data(), kBlock, 2, 0, kSr);
        const bool uR = visR->process(stereo.data(), kBlock, 2, 1, kSr);
        if (uL || uR) {
            Visualizer::computeMidSideBands(*visL, *visR, midBands, sideBands, kSr);
        }
    }
    const int b30 = freqToBand(30.0f, kSr);
    float m30 = 0.0f, s30 = 0.0f;
    for (int i = std::max(0, b30 - 2); i <= std::min(127, b30 + 2); ++i) {
        m30 = std::max(m30, midBands[i]);
        s30 = std::max(s30, sideBands[i]);
    }
    std::printf("[INFO] 64K@48kHz mono 30Hz Mid=%.4f Side=%.6f\n", m30, s30);
    Check(m30 >= 0.80f && s30 < 0.01f, "Hybrid Multi-Res Mid/Side preserves exact 30 Hz mono phase coherence");

    // Zero RT heap allocations during active Visualizer + M/S processing
    g_allocCount.store(0, std::memory_order_relaxed);
    g_trackAllocs.store(true, std::memory_order_release);
    for (int blk = 0; blk < 20; ++blk) {
        const bool uL = visL->process(stereo.data(), kBlock, 2, 0, kSr);
        const bool uR = visR->process(stereo.data(), kBlock, 2, 1, kSr);
        if (uL || uR) {
            Visualizer::computeMidSideBands(*visL, *visR, midBands, sideBands, kSr);
        }
    }
    g_trackAllocs.store(false, std::memory_order_release);
    const uint64_t vizAllocs = g_allocCount.load(std::memory_order_relaxed);
    std::printf("[INFO] Visualizer 64K + M/S RT allocations across 20 blocks = %llu\n",
                static_cast<unsigned long long>(vizAllocs));
    Check(vizAllocs == 0, "Active Visualizer + computeMidSideBands must execute with ZERO RT heap allocations");

    // 6. Deep-buffer multi-hop (3200 frames = 4 hops/call @ 48kHz, 64K) must NOT starve Long-tier M/S!
    visL->reset();
    visR->reset();
    std::vector<float> deepStereo(3200 * 2, 0.0f);
    sampleCursor = 0;
    for (int blk = 0; blk < 28; ++blk) { // 1.87 s of 30 Hz mono in 3200-frame deep buffers
        for (int i = 0; i < 3200; ++i, ++sampleCursor) {
            const float s = std::sin(2.0f * 3.14159265358979323846f * 30.0f * sampleCursor / kSr);
            deepStereo[i * 2] = s;
            deepStereo[i * 2 + 1] = s;
        }
        const bool uL = visL->process(deepStereo.data(), 3200, 2, 0, kSr);
        const bool uR = visR->process(deepStereo.data(), 3200, 2, 1, kSr);
        if (uL || uR) {
            Visualizer::computeMidSideBands(*visL, *visR, midBands, sideBands, kSr);
        }
    }
    float deepM30 = 0.0f, deepS30 = 0.0f;
    for (int i = std::max(0, b30 - 2); i <= std::min(127, b30 + 2); ++i) {
        deepM30 = std::max(deepM30, midBands[i]);
        deepS30 = std::max(deepS30, sideBands[i]);
    }
    std::printf("[INFO] Deep-buffer 3200f 64K@48kHz mono 30Hz Mid=%.4f Side=%.6f\n", deepM30, deepS30);
    Check(deepM30 >= 0.80f && deepS30 < 0.01f, "Deep-buffer multi-hop M/S must never starve Long-tier sub-bass");

    // 7. 768 kHz tier cap & NaN/Inf resilience inside Visualizer::process
    int f768 = 0, m768 = 0, l768 = 0;
    Visualizer::resolveTierSizes(65536, 768000, f768, m768, l768);
    Check(f768 <= 16384 && m768 <= 32768 && l768 == 65536,
          "768 kHz must cap midSize <= 32768 so 64K remains interleaved");
    std::vector<float> nanBlock(1024 * 2, std::numeric_limits<float>::quiet_NaN());
    visL->process(nanBlock.data(), 1024, 2, 0, kSr);
    visL->getBandsAndPeaks(bands, peaks);
    bool allFinite = true;
    for (int i = 0; i < Visualizer::NUM_BANDS; ++i) {
        if (!std::isfinite(bands[i]) || !std::isfinite(peaks[i])) allFinite = false;
    }
    Check(allFinite, "Visualizer must sanitize NaN/Inf inputs without poisoning bands");
}

} // namespace

int main() {
    TestSimdDispatchAndEquivalence();
    TestBiquadAndDdcStereoSimd();
    TestDoubleFftAndPConv();
    TestLiveprogSandboxAndHardening();
    TestViper64BitPrecisionAndRtZeroAlloc();
    TestVisualizerHybridMultiResAndRtZeroAlloc();

    if (g_failures > 0) {
        std::fprintf(stderr, "FAILED with %d errors\n", g_failures);
        return 1;
    }
    std::printf("ALL C++ SIMD/DSP/SECURITY/RT TESTS PASSED (%s / %s)\n",
                VIPER_ARCHITECTURE, SimdDouble::SimdTierName(SimdDouble::DetectSimdTier()));
    return 0;
}
