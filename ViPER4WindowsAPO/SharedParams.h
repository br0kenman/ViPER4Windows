#ifndef VIPER4WINDOWS_SHARED_PARAMS_H
#define VIPER4WINDOWS_SHARED_PARAMS_H

#include <cstddef>
#include <cstdint>

#define VIPER_SHM_NAME L"Global\\ViPER4Windows_Params"
#define VIPER_EVENT_NAME L"Global\\ViPER4Windows_ParamsChanged"

#pragma pack(push, 1)
struct ViPERSharedParams {
    uint32_t version;
    uint32_t sequenceNumber;

    uint32_t masterEnabled;
    uint32_t fxType;

    uint32_t outputVolume;
    int32_t channelPan;
    uint32_t limiterThreshold;

    uint32_t agcEnabled;
    uint32_t agcStrength;
    uint32_t agcMaxGain;
    uint32_t agcThreshold;

    uint32_t fetCompressorEnabled;
    int32_t fetCompressorThreshold;
    int32_t fetCompressorRatio;
    uint32_t fetCompressorAutoKnee;
    int32_t fetCompressorKnee;
    int32_t fetCompressorKneeMulti;
    uint32_t fetCompressorAutoGain;
    int32_t fetCompressorGain;
    uint32_t fetCompressorAutoAttack;
    int32_t fetCompressorAttack;
    int32_t fetCompressorMaxAttack;
    uint32_t fetCompressorAutoRelease;
    int32_t fetCompressorRelease;
    int32_t fetCompressorMaxRelease;
    int32_t fetCompressorCrest;
    int32_t fetCompressorAdapt;
    uint32_t fetCompressorNoClip;

    uint32_t ddcEnabled;

    uint32_t spectrumExtensionEnabled;
    uint32_t spectrumExtensionBark;
    int32_t spectrumExtensionExciter;

    uint32_t peqEnabled;
    uint32_t peqBandCount;
    float peqFreqs[10];
    float peqQs[10];
    float peqGains[10];
    uint32_t peqTypes[10];

    uint32_t convolutionEnabled;
    int32_t convolutionCrossChannel;

    uint32_t fieldSurroundEnabled;
    uint32_t fieldSurroundWidening;
    int32_t fieldSurroundMidImage;
    int32_t fieldSurroundDepth;

    uint32_t diffSurroundEnabled;
    uint32_t diffSurroundDelay;
    uint32_t diffSurroundReverse;
    int32_t diffSurroundWetDryMix;
    int32_t diffSurroundLpCutoff;

    uint32_t vheEnabled;
    uint32_t vheQuality;

    uint32_t reverberationEnabled;
    int32_t reverberationRoomSize;
    int32_t reverberationRoomWidth;
    int32_t reverberationRoomDampening;
    int32_t reverberationWetSignal;
    int32_t reverberationDrySignal;

    uint32_t dynamicSystemEnabled;
    int32_t dynamicSystemXLow;
    int32_t dynamicSystemXHigh;
    int32_t dynamicSystemYLow;
    int32_t dynamicSystemYHigh;
    int32_t dynamicSystemSideGainLow;
    int32_t dynamicSystemSideGainHigh;
    int32_t dynamicSystemStrength;

    uint32_t tubeSimulatorEnabled;

    uint32_t viperBassEnabled;
    uint32_t viperBassMode;
    uint32_t viperBassFrequency;
    uint32_t viperBassGain;
    uint32_t viperBassAntiPop;

    uint32_t viperBassMonoEnabled;
    uint32_t viperBassMonoMode;
    uint32_t viperBassMonoFrequency;
    uint32_t viperBassMonoGain;
    uint32_t viperBassMonoAntiPop;

    uint32_t viperClarityEnabled;
    uint32_t viperClarityMode;
    uint32_t viperClarityGain;

    uint32_t cureEnabled;
    uint32_t cureCrossfeedStrength;

    uint32_t analogXEnabled;
    uint32_t analogXMode;

    uint32_t speakerCorrectionEnabled;

    uint32_t mbcEnabled;
    uint32_t mbcBandCount;
    int32_t mbcThresholds[5];
    int32_t mbcRatios[5];
    int32_t mbcKnees[5];
    uint32_t mbcAutoKnees[5];
    int32_t mbcGains[5];
    uint32_t mbcAutoGains[5];
    int32_t mbcAttacks[5];
    uint32_t mbcAutoAttacks[5];
    int32_t mbcReleases[5];
    uint32_t mbcAutoReleases[5];
    int32_t mbcKneeMultis[5];
    int32_t mbcMaxAttacks[5];
    int32_t mbcMaxReleases[5];
    int32_t mbcCrests[5];
    int32_t mbcAdapts[5];
    uint32_t mbcNoClips[5];
    uint32_t mbcBandEnables[5];
    int32_t mbcCrossovers[4];

    uint32_t dynEqEnabled;
    uint32_t dynEqBandCount;
    int32_t dynEqFreqs[8];
    int32_t dynEqQs[8];
    int32_t dynEqGains[8];
    int32_t dynEqThresholds[8];
    int32_t dynEqAttacks[8];
    int32_t dynEqReleases[8];
    int32_t dynEqFilterTypes[8];

    uint32_t stereoImagerEnabled;
    int32_t stereoImagerLowWidth;
    int32_t stereoImagerMidWidth;
    int32_t stereoImagerHighWidth;
    int32_t stereoImagerLowCrossover;
    int32_t stereoImagerHighCrossover;

    uint32_t lufsEnabled;
    int32_t lufsTarget;
    int32_t lufsMaxGain;
    int32_t lufsSpeed;

    uint32_t psychoBassEnabled;
    int32_t psychoBassCutoff;
    int32_t psychoBassIntensity;
    int32_t psychoBassHarmonicOrder;
    int32_t psychoBassOriginalLevel;

    uint32_t arbEqEnabled;
    uint32_t liveprogEnabled;

    // APO-owned status region [1144..1204) — read-only to GUI!
    uint32_t apoSampleRate;
    uint64_t apoProcessTimeMs;
    char apoVersionString[32];
    char apoArchString[16];

    // BS2B crossfeed [1204..1216) — Ported concept from JDSP4Linux (bs2b.c).
    uint32_t bs2bEnabled;
    uint32_t bs2bFcut;   // lowpass cut frequency, 300..2000 Hz
    uint32_t bs2bFeed;   // feed level x10: 10..150 = 1.0..15.0 dB

    // QuadricTube controls [1216..1228)
    uint32_t tubeSimulatorModel; // 0=12AX7, 1=12AU7, 2=6N1P
    uint32_t tubeSimulatorDrive; // 0..100 -> 0.0..1.0
    uint32_t tubeSimulatorMix;   // 0..100 -> 0.0..1.0

    // Convolver output gain [1228..1232): dB x 100 (-2400..+1200 -> -24.0..+12.0 dB)
    int32_t convolverGainDb100;

    // Visualizer real-time PFFFT resolution [1232..1236): 1024..65536 (0 = keep default 4096)
    uint32_t spectrumFftSize;

    // Studio Monitor Preview Mode [1236..1240) — Control Room Utility & 3-Band Solo:
    // 0=Stereo, 1=Mono, 2=Side, 3=Swap, 4=Left, 5=Right, 6=InvertR, 7=Dim(-12dB),
    // 8=LowSolo(<250Hz), 9=MidSolo(250-2.5kHz), 10=HighSolo(>2.5kHz)
    uint32_t monitorMode;

    // --- Studio Pro Mastering Suite (Build 261223, [1240..1360)) ---
    // #1: True-Peak 4x Oversampled ISP Limiter + TPDF/Shaped Dither
    uint32_t truePeakLimiterMode;    // 1240: 0=Classic, 1=4x True-Peak ISP
    uint32_t outputDitherMode;       // 1244: 0=Off, 1=TPDF24, 2=TPDF16, 3=Shaped16

    // #2: Per-Band Mid/Side Parametric EQ channel mode (0=ST, 1=MID, 2=SIDE, 3=L, 4=R)
    uint32_t peqChannelModes[10];    // 1248..1288

    // #3: True LUFS Loudness-Matched Dry/Wet Bypass
    uint32_t loudnessMatchBypass;    // 1288: 0=Off, 1=Match Dry to Wet LUFS
    uint32_t dryBypassActive;        // 1292: 0=Wet(DSP), 1=Dry Audition (matched if enabled)

    // #4: Fletcher-Munson ISO 226 Adaptive Equal-Loudness Contour
    uint32_t fletcherMunsonEnabled;  // 1296: 0=Off, 1=On
    uint32_t fletcherMunsonVolumePct;// 1300: 0..100 Windows System Volume %
    uint32_t fletcherMunsonStrength; // 1304: 0..100 % contour compensation

    // #5: Parametric EQ Phase Mode + Studio Utility Bass Mono < X Hz
    uint32_t peqPhaseMode;           // 1308: 0=Zero-Lat, 1=Natural 2x OS, 2=Linear FIR
    uint32_t bassMonoEnabled;        // 1312: 0=Off, 1=On
    uint32_t bassMonoCutoffHz;       // 1316: 40..300 Hz LR4 crossover

    // #6: Configurable DSP Signal-Chain Router (permutation of 0..7 in bytes [0..7])
    uint8_t dspChainOrder[16];       // 1320..1336

    // #7: Real-Time EQ Band Solo Audition (-1=Off, 0..9=Solo Band Index)
    int32_t eqSoloBandIndex;         // 1336..1340

    // #10: Built-in Reference Signal & Acoustic Test Generator
    uint32_t signalGenMode;          // 1340: 0=Off, 1=Pink, 2=White, 3=Sine, 4=Sweep, 5=PolLR, 6=SubRes
    float signalGenFreqHz;           // 1344: 20..20000 Hz
    float signalGenLevelDb;          // 1348: -48..-3 dBFS safety-clamped
    uint32_t signalGenReplaceAudio;  // 1352: 0=Mix, 1=Replace

    // --- High-Grade Mastering EQ Suite (Build 261224, [1356..1392)) ---
    uint32_t peqProFlags;            // 1356: bit0=proActive, bit1=autoGain, bit2=invertCurve
    uint32_t peqBandEnabledMask;     // 1360: 10-bit per-band enable mask (0x3FF = all ON)
    int32_t peqGainScalePct;         // 1364: -200..+200 master EQ scale % (default 100)
    uint8_t peqBandSlopes[16];       // 1368..1384: per-band slope [0..9] (0=12dB,1=6dB,2=24dB,3=36dB,4=48dB)
    uint64_t reservedPro;            // 1384..1392: 16-byte alignment padding
};
#pragma pack(pop)

static_assert(sizeof(ViPERSharedParams) <= 4096, "SharedParams must fit in a page");
static_assert(offsetof(ViPERSharedParams, apoSampleRate) == 1144, "apoSampleRate offset mismatch");
static_assert(offsetof(ViPERSharedParams, bs2bEnabled) == 1204, "bs2bEnabled offset mismatch");
static_assert(offsetof(ViPERSharedParams, tubeSimulatorModel) == 1216, "tubeSimulatorModel offset mismatch");
static_assert(offsetof(ViPERSharedParams, convolverGainDb100) == 1228, "convolverGainDb100 offset mismatch");
static_assert(offsetof(ViPERSharedParams, spectrumFftSize) == 1232, "spectrumFftSize offset mismatch");
static_assert(offsetof(ViPERSharedParams, monitorMode) == 1236, "monitorMode offset mismatch");
static_assert(offsetof(ViPERSharedParams, truePeakLimiterMode) == 1240, "truePeakLimiterMode offset mismatch");
static_assert(offsetof(ViPERSharedParams, peqChannelModes) == 1248, "peqChannelModes offset mismatch");
static_assert(offsetof(ViPERSharedParams, loudnessMatchBypass) == 1288, "loudnessMatchBypass offset mismatch");
static_assert(offsetof(ViPERSharedParams, fletcherMunsonEnabled) == 1296, "fletcherMunsonEnabled offset mismatch");
static_assert(offsetof(ViPERSharedParams, peqPhaseMode) == 1308, "peqPhaseMode offset mismatch");
static_assert(offsetof(ViPERSharedParams, dspChainOrder) == 1320, "dspChainOrder offset mismatch");
static_assert(offsetof(ViPERSharedParams, eqSoloBandIndex) == 1336, "eqSoloBandIndex offset mismatch");
static_assert(offsetof(ViPERSharedParams, signalGenMode) == 1340, "signalGenMode offset mismatch");
static_assert(offsetof(ViPERSharedParams, peqProFlags) == 1356, "peqProFlags offset mismatch");
static_assert(offsetof(ViPERSharedParams, peqBandEnabledMask) == 1360, "peqBandEnabledMask offset mismatch");
static_assert(offsetof(ViPERSharedParams, peqGainScalePct) == 1364, "peqGainScalePct offset mismatch");
static_assert(offsetof(ViPERSharedParams, peqBandSlopes) == 1368, "peqBandSlopes offset mismatch");
static_assert(sizeof(ViPERSharedParams) == 1392, "ViPERSharedParams totalSize mismatch");

// ============================================================================
// BulkData v2 — Persistent 4-Slot Lock-Free Seqlock Shared Memory (8 MB)
// ============================================================================
// Eliminates multi-APO auto-reset chunk races, ACK timeouts, and lost state on
// audiodg.exe APO instance recreation. Each slot holds its complete latest
// payload permanently so any existing or newly spawned APO instance reads the
// exact state independently without blocking the GUI.
#define VIPER_BULK_SHM_NAME L"Global\\ViPER4Windows_BulkData_v2"
#define VIPER_BULK_EVENT_NAME L"Global\\ViPER4Windows_BulkDataReady_v2"
#define VIPER_BULK_MAGIC 0x56345742u // 'V4WB'
#define VIPER_BULK_VERSION 2u

constexpr uint32_t VIPER_BULK_SLOT_DDC       = 0;
constexpr uint32_t VIPER_BULK_SLOT_CONVOLVER = 1;
constexpr uint32_t VIPER_BULK_SLOT_ARB_EQ    = 2;
constexpr uint32_t VIPER_BULK_SLOT_LIVEPROG  = 3;
constexpr uint32_t VIPER_BULK_SLOT_COUNT     = 4;

constexpr uint32_t VIPER_BULK_DDC_OFFSET       = 0x000000u;
constexpr uint32_t VIPER_BULK_DDC_CAPACITY     = 524288u;   // 512 KB
constexpr uint32_t VIPER_BULK_CONV_OFFSET      = 0x080000u;
constexpr uint32_t VIPER_BULK_CONV_CAPACITY    = 6291456u;  // 6 MB
constexpr uint32_t VIPER_BULK_ARBEQ_OFFSET     = 0x680000u;
constexpr uint32_t VIPER_BULK_ARBEQ_CAPACITY   = 524288u;   // 512 KB
constexpr uint32_t VIPER_BULK_LIVEPROG_OFFSET  = 0x700000u;
constexpr uint32_t VIPER_BULK_LIVEPROG_CAPACITY = 1048576u; // 1 MB
constexpr uint32_t VIPER_BULK_SHM_SIZE         = 8388608u;  // 8 MB total

#define VIPER_BULK_CMD_DDC       1u
#define VIPER_BULK_CMD_CONVOLVER 2u
#define VIPER_BULK_CMD_ARB_EQ    3u
#define VIPER_BULK_CMD_LIVEPROG  4u

#pragma pack(push, 1)
struct ViPERBulkSlotHeader {
    uint32_t magic;       // VIPER_BULK_MAGIC
    uint32_t version;     // VIPER_BULK_VERSION
    uint32_t writeSeq;    // Seqlock: odd = writing, even > 0 = committed
    uint32_t command;     // VIPER_BULK_CMD_*
    uint32_t dataSize;    // Payload byte count (0 = unload/clear)
    uint32_t arg1;        // DDC: floatCountPerSR; Conv: channels (1/2/4); ArbEq: linearPhase; Liveprog: scriptId
    uint32_t arg2;        // Conv: frameCount
    uint32_t arg3;        // Conv: sampleRate
    uint32_t crc32;       // IEEE CRC32 of payload[0..dataSize)
    uint32_t reserved[7];
};
#pragma pack(pop)

static_assert(sizeof(ViPERBulkSlotHeader) == 64, "ViPERBulkSlotHeader must be 64 bytes");
static_assert(
    VIPER_BULK_LIVEPROG_OFFSET + VIPER_BULK_LIVEPROG_CAPACITY == VIPER_BULK_SHM_SIZE,
    "BulkData v2 layout mismatch"
);

// ============================================================================
// Liveprog EEL2 Console & Diagnostics Shared Memory (APO -> GUI)
// ============================================================================
#define VIPER_LIVEPROG_CONSOLE_SHM_NAME L"Global\\ViPER4Windows_LiveprogConsole"
#define VIPER_LIVEPROG_CONSOLE_MAGIC 0x56344C50u // 'V4LP'

#pragma pack(push, 1)
struct ViPERLiveprogConsole {
    uint32_t magic;
    uint32_t version;
    uint32_t writeSeq;      // Seqlock: odd = writing, even = stable
    uint32_t compileSeq;    // Increments on every script compile/load
    int32_t statusCode;     // 0=OK, -1=compile error, -2=missing @sample, -3=VM alloc fail
    uint32_t initTimeUs;    // @init execution duration in microseconds
    uint32_t compileTimeUs; // compilation duration in microseconds
    uint32_t consoleBytes;  // valid bytes in consoleText
    char errorMsg[512];     // EEL compiler error text (NUL-terminated)
    char consoleText[16384];// Captured EEL printf() stdout output
};
#pragma pack(pop)

static_assert(sizeof(ViPERLiveprogConsole) == 32 + 512 + 16384, "LiveprogConsole size mismatch");

#endif
