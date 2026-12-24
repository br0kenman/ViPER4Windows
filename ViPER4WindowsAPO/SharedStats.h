#ifndef VIPER4WINDOWS_SHARED_STATS_H
#define VIPER4WINDOWS_SHARED_STATS_H

#include <cstddef>
#include <cstdint>

#define VIPER_STATS_SHM_NAME L"Global\\ViPER4Windows_Stats_v4"

// Bit flags for ViPERSharedStats::streamFlags
constexpr uint32_t VIPER_STREAM_FLAG_ACTIVE        = 1u << 0; // 0x01: Valid non-silent audio flowing
constexpr uint32_t VIPER_STREAM_FLAG_INPLACE       = 1u << 1; // 0x02: APO processing in-place (pIn == pOut)
constexpr uint32_t VIPER_STREAM_FLAG_FLOAT32_MIX   = 1u << 2; // 0x04: WASAPI 32-bit IEEE Float mix path
constexpr uint32_t VIPER_STREAM_FLAG_DEEP_BUFFER   = 1u << 3; // 0x08: Quantum > 12.0 ms (DEEP_BUFFER)
constexpr uint32_t VIPER_STREAM_FLAG_LOW_LATENCY   = 1u << 4; // 0x10: Quantum <= 5.5 ms (LOW_LATENCY)
constexpr uint32_t VIPER_STREAM_FLAG_MASTER_BYPASS = 1u << 5; // 0x20: Master FX OFF (passthrough)
constexpr uint32_t VIPER_STREAM_FLAG_STD_BUFFER    = 1u << 6; // 0x40: Quantum 5.5..12.0 ms (STD_BUFFER)
constexpr uint32_t VIPER_STREAM_FLAG_DOUBLE64_DSP  = 1u << 7; // 0x80: 64-bit IEEE-754 double internal DSP bus
constexpr uint32_t VIPER_STREAM_FLAG_SIMD_AVX2     = 1u << 8; // 0x100: Runtime AVX2+FMA3 SIMD tier active
constexpr uint32_t VIPER_STREAM_FLAG_SIMD_AVX512   = 1u << 9; // 0x200: Runtime AVX-512 SIMD tier active
constexpr uint32_t VIPER_STREAM_FLAG_SIMD_NEON     = 1u << 10; // 0x400: Native ARM64 NEON SIMD tier active

#pragma pack(push, 1)
struct ViPERSharedStats {
    // [0..20) Peak meters & DSP timing
    float inputPeakL;
    float inputPeakR;
    float outputPeakL;
    float outputPeakR;
    uint32_t cpuMicroseconds;

    // [20..3092) Core FFT & Oscilloscope buffers (6 * 128 * 4 = 3072 bytes)
    float visualizerBandsL[128];
    float visualizerBandsR[128];
    float visualizerPeaksL[128];
    float visualizerPeaksR[128];
    float waveformL[128]; // L zero-crossing triggered (Oscilloscope)
    float waveformR[128]; // Time-aligned R with same L trigger

    // [3092..3104) Heartbeat, seqlock, quantum
    uint32_t guiHeartbeat;
    uint32_t statsWriteSeq; // Seqlock: odd=writing, even=stable
    uint32_t blockFrames;

    // [3104..3156) Continuous audio-rate metering (52 bytes)
    float outputRmsL;       // 50ms continuous RMS L (linear)
    float outputRmsR;       // 50ms continuous RMS R (linear)
    float outputVuL;        // 300ms IEC 60268-17 VU L (linear)
    float outputVuR;        // 300ms IEC 60268-17 VU R (linear)
    float lufsMomentary;    // ITU-R BS.1770-4 400ms K-weighted LUFS
    float lufsShortTerm;    // ITU-R BS.1770-4 3.0s K-weighted LUFS
    float corrOverall;      // Overall stereo phase correlation [-1..+1]
    float corrLow;          // Low-band (<250 Hz) correlation [-1..+1]
    float corrMid;          // Mid-band (250..2500 Hz) correlation [-1..+1]
    float corrHigh;         // High-band (>2500 Hz) correlation [-1..+1]
    float energyLow;        // Smooth Low-band RMS energy (RGB & DJ waveform)
    float energyMid;        // Smooth Mid-band RMS energy
    float energyHigh;       // Smooth High-band RMS energy

    // [3156..3164) Telemetry diagnostics
    uint32_t vizCpuMicroseconds;
    uint32_t rtLockSkipCount;

    // [3164..4188) True Mid/Side FFT spectra (2 * 128 * 4 = 1024 bytes)
    float visualizerBandsMid[128];
    float visualizerBandsSide[128];

    // [4188..6236) Untriggered continuous stereo buffer for Stereometer (2 * 256 * 4 = 2048 bytes)
    float stereoL[256];
    float stereoR[256];

    // [6236..9308) 3-band Linkwitz-Riley split stereo points for Multi-Band Stereometer (3072 bytes)
    float stereoLowL[128];
    float stereoLowR[128];
    float stereoMidL[128];
    float stereoMidR[128];
    float stereoHighL[128];
    float stereoHighR[128];

    // [9308..9348) Live Wired Stream & Pipeline Telemetry (40 bytes)
    uint32_t apoPid;               // 9308: audiodg.exe process ID
    uint32_t apoAudioTid;          // 9312: real-time APOProcess thread ID
    uint32_t streamSampleRate;     // 9316: locked WASAPI sample rate (Hz)
    uint32_t streamChannels;       // 9320: locked WASAPI channel count
    uint32_t streamMaxFrames;      // 9324: locked max quantum frames
    uint32_t streamFlags;          // 9328: VIPER_STREAM_FLAG_* bitmask
    float measuredFramesPerSec;    // 9332: QPC-measured live valid frames/sec (0 when silent)
    float deltaMeanMid;            // 9336: smoothed E[|dM|] 1st-order LPC Mid residual
    float deltaMeanSide;           // 9340: smoothed E[|dS|] 1st-order LPC Side residual
    uint32_t apoRegFlags;          // 9344: APO_FLAG bitmask from RegProperties

    // [9348..9916) Studio Pro Mastering & Transfer-Function Telemetry (568 bytes)
    float preFxBands[128];         // 9348..9860: Pre-DSP dry input 128-band FFT (#7 & #11)
    float truePeakDbL;             // 9860: 4x Oversampled True-Peak dBTP Left (#1)
    float truePeakDbR;             // 9864: 4x Oversampled True-Peak dBTP Right (#1)
    float truePeakGrDb;            // 9868: Limiter Gain Reduction dB (#1)
    float loudnessMatchGainDb;     // 9872: Live LUFS dry/wet match gain dB (#3)
    float preFxLufsMomentary;      // 9876: Pre-DSP dry Momentary LUFS (#3)
    float signalGenCurrentHz;      // 9880: Live Signal Generator frequency Hz (#10)
    float stagePeakDb[8];          // 9884..9916: Live per-stage peak meter dBFS (#6)
};
#pragma pack(pop)

static_assert(offsetof(ViPERSharedStats, guiHeartbeat) == 3092, "guiHeartbeat offset mismatch");
static_assert(offsetof(ViPERSharedStats, outputRmsL) == 3104, "outputRmsL offset mismatch");
static_assert(offsetof(ViPERSharedStats, visualizerBandsMid) == 3164, "visualizerBandsMid offset mismatch");
static_assert(offsetof(ViPERSharedStats, stereoL) == 4188, "stereoL offset mismatch");
static_assert(offsetof(ViPERSharedStats, stereoLowL) == 6236, "stereoLowL offset mismatch");
static_assert(offsetof(ViPERSharedStats, apoPid) == 9308, "apoPid offset mismatch");
static_assert(offsetof(ViPERSharedStats, apoRegFlags) == 9344, "apoRegFlags offset mismatch");
static_assert(offsetof(ViPERSharedStats, preFxBands) == 9348, "preFxBands offset mismatch");
static_assert(offsetof(ViPERSharedStats, truePeakDbL) == 9860, "truePeakDbL offset mismatch");
static_assert(offsetof(ViPERSharedStats, stagePeakDb) == 9884, "stagePeakDb offset mismatch");
static_assert(sizeof(ViPERSharedStats) == 9916, "SharedStats v4 size mismatch");

#endif // VIPER4WINDOWS_SHARED_STATS_H
