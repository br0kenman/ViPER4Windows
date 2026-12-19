#pragma once

#include "../utils/Biquad.h"
#include "../utils/Polyphase.h"
#include "../utils/Subwoofer.h"
#include "../utils/WaveBuffer.h"
#include <cstdint>

// Iscle: Verified with the latest version at 13/12/2022
// Updated with Referensi/ViPERDSP fixes: stereo Pure Bass+ offset (#7),
// bass factor smoothing, DC blocker, and soft clipping.

class ViPERBass {
public:
    enum ProcessMode {
        NATURAL_BASS = 0,
        PURE_BASS_PLUS = 1,
        SUBWOOFER = 2,
    };

    ViPERBass();

    void Process(double *samples, uint32_t size);
    void Reset();
    void SetBassFactor(float bassFactor);
    void SetEnable(bool enable);
    void SetProcessMode(ProcessMode processMode);
    void SetSamplingRate(uint32_t samplingRate);
    void SetSpeaker(uint32_t speaker);
    void SetAntiPop(bool enabled);

private:
    Polyphase polyphase;
    Biquad biquad[2];
    Subwoofer subwoofer;
    WaveBuffer waveBuffer;
    bool enable;
    ProcessMode processMode;
    uint32_t samplingRate;
    double samplingRatePeriod;
    double antiPop;
    uint32_t speaker;
    double bassFactor;
    double bassFactorSmoothed;
    double smoothingCoeff;
    double dcBlockCoeff;
    double dcX1[2];
    double dcY1[2];
};
