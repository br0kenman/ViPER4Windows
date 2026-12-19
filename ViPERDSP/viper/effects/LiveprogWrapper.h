#ifndef VIPER_LIVEPROG_WRAPPER_H
#define VIPER_LIVEPROG_WRAPPER_H

#include <cstdint>
#include <mutex>
#include <string>

typedef void *NSEEL_VMCTX;
typedef void *NSEEL_CODEHANDLE;

struct LiveprogCompileReport {
    int32_t statusCode = 0; // 0=OK, -1=compile error, -2=missing @sample, -3=VM alloc fail
    uint32_t compileTimeUs = 0;
    uint32_t initTimeUs = 0;
    std::string errorMsg;
    std::string consoleOutput;
};

class LiveprogWrapper {
public:
    LiveprogWrapper();
    ~LiveprogWrapper();

    bool loadScript(const std::string &scriptData, int initialSampleRate = 48000, LiveprogCompileReport *outReport = nullptr);
    // Converts 64-bit double bus <-> 32-bit float EEL_VM registers cleanly
    // (JamesDSP EEL_VM operates internally in 32-bit float).
    void process(double *samples, int numSamples, int channels, int sampleRate);
    void reset();
    LiveprogCompileReport getLastReport() const;

private:
    void unload();

    NSEEL_VMCTX m_vm;
    NSEEL_CODEHANDLE m_initCode;
    NSEEL_CODEHANDLE m_blockCode;
    NSEEL_CODEHANDLE m_sampleCode;

    float *m_varSpl0;
    float *m_varSpl1;
    float *m_varSrate;
    float *m_varSamplesBlock;
    int m_loadedSampleRate;

    mutable std::mutex m_mutex;
    bool m_ready;
    LiveprogCompileReport m_lastReport;
};

#endif
