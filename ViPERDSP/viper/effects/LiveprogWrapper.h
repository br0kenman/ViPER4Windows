#ifndef VIPER_LIVEPROG_WRAPPER_H
#define VIPER_LIVEPROG_WRAPPER_H

#include <cstdint>
#include <mutex>
#include <string>

// Forward declare the EEL2 C API
extern "C" {
    typedef void *NSEEL_VMCTX;
    typedef void *NSEEL_CODEHANDLE;
    void NSEEL_start();
    void NSEEL_quit();
    NSEEL_VMCTX NSEEL_VM_alloc();
    void NSEEL_VM_SetFunctionValidator(NSEEL_VMCTX ctx, const char *(*validateFunc)(const char *fn_name, void *user), void *user);
    void NSEEL_VM_free(NSEEL_VMCTX ctx);
    float *NSEEL_VM_regvar(NSEEL_VMCTX ctx, const char *name);
    NSEEL_CODEHANDLE NSEEL_code_compile(NSEEL_VMCTX ctx, const char *code, int lineoffs);
    NSEEL_CODEHANDLE NSEEL_code_compile_ex(NSEEL_VMCTX ctx, const char *code, int lineoffs, int flags);
    char *NSEEL_code_getcodeerror(NSEEL_VMCTX ctx);
    void NSEEL_code_execute(NSEEL_CODEHANDLE code);
    void NSEEL_code_free(NSEEL_CODEHANDLE code);
}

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
    void process(float *samples, int numSamples, int channels, int sampleRate);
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
