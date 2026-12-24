#include "LiveprogWrapper.h"
#include "eel/ns-eel.h"
#ifdef min
#undef min
#endif
#ifdef max
#undef max
#endif
#include "../../include/log.h"
#include <chrono>
#include <cmath>
#include <cstdio>
#include <stdlib.h>
#include <string.h>
#include <utility>
#include <vector>
#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#endif

namespace {
std::mutex g_eelLifecycleMutex;
int g_eelInstanceCount = 0;

// Zero-overhead x64 Windows SEH containment so a buggy user .eel script
// (e.g. overlapping RAM pointers corrupting STFT/matrix tables) can NEVER
// crash audiodg.exe with 0xC0000005!
bool ExecuteEelCodeSafe(NSEEL_CODEHANDLE code, unsigned long *outExcCode) {
    if (!code) return true;
#ifdef _WIN32
    __try {
        NSEEL_code_execute(code);
        return true;
    } __except (EXCEPTION_EXECUTE_HANDLER) {
        if (outExcCode) *outExcCode = GetExceptionCode();
        return false;
    }
#else
    if (outExcCode) *outExcCode = 0;
    NSEEL_code_execute(code);
    return true;
#endif
}

// Thread-local stdout capture sink active during EEL compile / @init so
// printf() calls from EEL scripts are forwarded directly to the IDE console!
thread_local std::string *g_activeStdoutSink = nullptr;
constexpr size_t kMaxStdoutBytes = 15800;

struct ScopedStdoutSink {
    std::string *prev;
    explicit ScopedStdoutSink(std::string *target) : prev(g_activeStdoutSink) {
        g_activeStdoutSink = target;
    }
    ~ScopedStdoutSink() { g_activeStdoutSink = prev; }
};

// Block unsafe OS, filesystem, concurrency, dynamic-eval, and raw-pointer-in-RAM
// built-ins inside audiodg.exe real-time APO scripts.
const char *ValidateApoEelFunction(const char *fnName, void *) {
    if (!fnName) return nullptr;
#ifdef _WIN32
    auto eqi = [](const char *a, const char *b) { return _stricmp(a, b) == 0; };
#else
    auto eqi = [](const char *a, const char *b) { return strcasecmp(a, b) == 0; };
#endif
    static constexpr const char *kBlockedBuiltins[] = {
        // Direct file I/O (UNC/SMB credential leak, arbitrary read/write, RT stalls)
        "importFLTFromFile",
        "importBinaryDoubleFromFile",
        "decodeFLACFromFile",
        "decodeWavFromFile",
        "writeWavToFile",
        "evalFile",
        "base64_encodeF2F",
        "base64_decodeF2F",
        // OS / process mutation / blocking / dynamic code execution
        "ls",
        "cd",
        "sleep",
        "eval",
        // Unguarded OS thread spawning outside SEH containment
        "ThreadInit",
        "ThreadCreate",
        "ThreadJoin",
        "ThreadMutexLock",
        "ThreadMutexUnlock",
        // Raw C pointers / function pointers stored in script-writable EEL RAM or unchecked slots
        "movingMinMaxInit",
        "movingMinMaxProcess",
        "movingMedianInit",
        "movingMedianProcess",
        "DeleteSlot",
    };
    for (const char *blocked : kBlockedBuiltins) {
        if (eqi(fnName, blocked)) {
            return "Function is disabled inside the real-time APO Liveprog sandbox.";
        }
    }
    return nullptr;
}
} // namespace

extern "C" void writeCircularStringBuf(char *cmdCur) {
    if (!cmdCur) return;
    if (g_activeStdoutSink && g_activeStdoutSink->size() < kMaxStdoutBytes) {
        const size_t avail = kMaxStdoutBytes - g_activeStdoutSink->size();
        const size_t len = strnlen(cmdCur, avail);
        g_activeStdoutSink->append(cmdCur, len);
    }
}

LiveprogWrapper::LiveprogWrapper() :
    m_vm(nullptr),
    m_initCode(nullptr),
    m_blockCode(nullptr),
    m_sampleCode(nullptr),
    m_varSpl0(nullptr),
    m_varSpl1(nullptr),
    m_varSrate(nullptr),
    m_varSamplesBlock(nullptr),
    m_loadedSampleRate(0),
    m_ready(false) {
    std::lock_guard<std::mutex> lock(g_eelLifecycleMutex);
    if (g_eelInstanceCount == 0) {
        NSEEL_start();
    }
    ++g_eelInstanceCount;
}

LiveprogWrapper::~LiveprogWrapper() {
    unload();
    std::lock_guard<std::mutex> lock(g_eelLifecycleMutex);
    if (--g_eelInstanceCount == 0) {
        NSEEL_quit();
    }
}

void LiveprogWrapper::unload() {
    std::lock_guard<std::mutex> lock(m_mutex);
    m_ready = false;

    if (m_sampleCode) {
        NSEEL_code_free(m_sampleCode);
        m_sampleCode = nullptr;
    }
    if (m_blockCode) {
        NSEEL_code_free(m_blockCode);
        m_blockCode = nullptr;
    }
    if (m_initCode) {
        NSEEL_code_free(m_initCode);
        m_initCode = nullptr;
    }
    if (m_vm) {
        NSEEL_VM_free(m_vm);
        m_vm = nullptr;
    }
    m_varSpl0 = nullptr;
    m_varSpl1 = nullptr;
    m_varSrate = nullptr;
    m_varSamplesBlock = nullptr;
}

void LiveprogWrapper::reset() {
    unload();
}

LiveprogCompileReport LiveprogWrapper::getLastReport() const {
    std::lock_guard<std::mutex> lock(m_mutex);
    return m_lastReport;
}

bool LiveprogWrapper::loadScript(
    const std::string &scriptData, int initialSampleRate, LiveprogCompileReport *outReport
) {
    LiveprogCompileReport report{};
    if (initialSampleRate <= 0) initialSampleRate = 48000;

    // Parse sections outside lock.
    // Supports trailing comments on directives (`@init //---`, `@sample //---`),
    // pre-registers JSFX `sliderN:def<min,max>` and JDSP `var:def<min,max>`
    // header defaults directly into the EEL2 VM via NSEEL_VM_regvar (matching
    // official JDSP4Linux — zero syntax/line-offset interference!), and allows
    // `@init`-only console scripts!
    std::vector<std::pair<std::string, float>> headerDefaults;
    std::string initBlock;
    std::string blockBlock;
    std::string sampleBlock;
    std::string topLevelFallback;
    int initLineOffset = 1;
    int blockLineOffset = 1;
    int sampleLineOffset = 1;
    bool hasAnyDirective = false;

    auto extractDirective = [](const std::string &trimmed) -> std::string {
        if (trimmed.empty() || trimmed[0] != '@') return {};
        size_t end = 1;
        while (end < trimmed.size() &&
               ((trimmed[end] >= 'a' && trimmed[end] <= 'z') ||
                (trimmed[end] >= 'A' && trimmed[end] <= 'Z') ||
                (trimmed[end] >= '0' && trimmed[end] <= '9') ||
                trimmed[end] == '_')) {
            ++end;
        }
        return trimmed.substr(0, end);
    };

    auto tryExtractHeaderDefault = [](const std::string &trimmed,
                                      std::vector<std::pair<std::string, float>> &outDefaults) {
        // Support both bare JSFX/JDSP headers (`var:def<min,max>`) and
        // `//`-commented JDSP4Linux headers (`//var:def<min,max>`, `//var:{v1,v2,...}`).
        std::string candidate = trimmed;
        if (candidate.size() >= 2 && candidate[0] == '/' && candidate[1] == '/') {
            size_t afterSlash = candidate.find_first_not_of(" \t", 2);
            if (afterSlash == std::string::npos) return;
            candidate.erase(0, afterSlash);
        }

        size_t colon = candidate.find(':');
        if (colon == std::string::npos || colon == 0) return;
        std::string key = candidate.substr(0, colon);
        while (!key.empty() && (key.back() == ' ' || key.back() == '\t')) key.pop_back();
        if (key.empty() || key == "desc" || key == "author" || key == "tags" ||
            key == "in_pin" || key == "out_pin" || key == "options" || key == "import") {
            return;
        }
        for (size_t i = 0; i < key.size(); ++i) {
            char c = key[i];
            bool ok = (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' ||
                      (i > 0 && c >= '0' && c <= '9');
            if (!ok) return;
        }

        size_t lt = candidate.find('<', colon + 1);
        size_t lb = candidate.find('{', colon + 1);
        size_t delimPos = std::string::npos;
        char openCh = '\0';
        char closeCh = '\0';
        if (lt != std::string::npos && (lb == std::string::npos || lt < lb)) {
            delimPos = lt;
            openCh = '<';
            closeCh = '>';
        } else if (lb != std::string::npos) {
            delimPos = lb;
            openCh = '{';
            closeCh = '}';
        } else {
            return;
        }

        // Guard against ordinary prose comments (`// Note: 1 < 2`) by requiring
        // matching closing delimiter and at least one comma inside `<...>` or `{...}`.
        size_t closePos = candidate.find(closeCh, delimPos + 1);
        if (closePos == std::string::npos) return;
        size_t commaPos = candidate.find(',', delimPos + 1);
        if (commaPos == std::string::npos || commaPos >= closePos) return;

        std::string defStr = candidate.substr(colon + 1, delimPos - (colon + 1));
        size_t f = defStr.find_first_not_of(" \t");
        if (f == std::string::npos) {
            defStr.clear();
        } else {
            defStr.erase(0, f);
            defStr.erase(defStr.find_last_not_of(" \t") + 1);
        }

        // For `{64,128,256,...}` lists without an explicit default before `{`,
        // fall back to the first numeric value inside `{...}`.
        if (defStr.empty() && openCh == '{') {
            defStr = candidate.substr(delimPos + 1, commaPos - (delimPos + 1));
            size_t nf = defStr.find_first_not_of(" \t");
            if (nf == std::string::npos) {
                defStr.clear();
            } else {
                defStr.erase(0, nf);
                defStr.erase(defStr.find_last_not_of(" \t") + 1);
            }
        }
        if (defStr.empty()) return;

        char *endPtr = nullptr;
        double val = strtod(defStr.c_str(), &endPtr);
        if (endPtr == defStr.c_str() || *endPtr != '\0' || !std::isfinite(val)) return;
        outDefaults.emplace_back(std::move(key), static_cast<float>(val));
    };

    size_t pos = 0;
    int lineNum = 1;
    int currentSection = 0; // 0=header/ignore, 1=init/slider, 2=sample, 3=block

    while (pos < scriptData.length()) {
        size_t nextNewline = scriptData.find('\n', pos);
        if (nextNewline == std::string::npos) nextNewline = scriptData.length();

        std::string line = scriptData.substr(pos, nextNewline - pos);
        pos = nextNewline + 1;

        std::string trimmed = line;
        size_t first = trimmed.find_first_not_of(" \t\r");
        if (first == std::string::npos) {
            trimmed.clear();
        } else {
            trimmed.erase(0, first);
            trimmed.erase(trimmed.find_last_not_of(" \t\r") + 1);
        }

        if (!trimmed.empty() && trimmed[0] == '@') {
            hasAnyDirective = true;
            std::string dir = extractDirective(trimmed);
            if (dir == "@init" || dir == "@slider") {
                if (initBlock.empty()) initLineOffset = lineNum + 1;
                currentSection = 1;
            } else if (dir == "@block") {
                if (blockBlock.empty()) blockLineOffset = lineNum + 1;
                currentSection = 3;
            } else if (dir == "@sample") {
                if (sampleBlock.empty()) sampleLineOffset = lineNum + 1;
                currentSection = 2;
            } else {
                currentSection = 0;
            }
            lineNum++;
            continue;
        }

        if (currentSection == 0) {
            tryExtractHeaderDefault(trimmed, headerDefaults);
            if (!hasAnyDirective) {
                topLevelFallback += line + "\n";
            }
        } else if (currentSection == 1) {
            initBlock += line + "\n";
        } else if (currentSection == 2) {
            sampleBlock += line + "\n";
        } else if (currentSection == 3) {
            blockBlock += line + "\n";
        }
        lineNum++;
    }

    // Support top-level-only EEL2 console/math scripts (e.g. hpfloat.eel) that
    // omit @init/@sample sections: run them once as an @init-only console script
    // while passing audio through cleanly instead of returning error -2.
    if (sampleBlock.empty() && initBlock.empty() && !hasAnyDirective) {
        bool hasExecutable = false;
        size_t tp = 0;
        while (tp < topLevelFallback.size()) {
            size_t nl = topLevelFallback.find('\n', tp);
            if (nl == std::string::npos) nl = topLevelFallback.size();
            std::string l = topLevelFallback.substr(tp, nl - tp);
            tp = nl + 1;
            size_t f = l.find_first_not_of(" \t\r");
            if (f == std::string::npos) continue;
            if (l.compare(f, 2, "//") == 0) continue;
            hasExecutable = true;
            break;
        }
        if (hasExecutable) {
            initBlock = topLevelFallback;
            initLineOffset = 1;
        }
    }

    if (sampleBlock.empty() && initBlock.empty()) {
        report.statusCode = -2;
        report.errorMsg = "Script has neither @init nor @sample section.";
        if (outReport) *outReport = report;
        std::lock_guard<std::mutex> lock(m_mutex);
        m_lastReport = report;
        return false;
    }

    // Build and compile the ENTIRE new VM OFF m_mutex so the real-time audio
    // thread keeps executing the previous script with ZERO dropout!
    auto tCompileStart = std::chrono::steady_clock::now();
    ScopedStdoutSink stdoutCapture(&report.consoleOutput);

    NSEEL_VMCTX newVm = NSEEL_VM_alloc();
    if (!newVm) {
        report.statusCode = -3;
        report.errorMsg = "Failed to allocate EEL2 VM context.";
        if (outReport) *outReport = report;
        std::lock_guard<std::mutex> lock(m_mutex);
        m_lastReport = report;
        return false;
    }
    NSEEL_VM_SetFunctionValidator(newVm, ValidateApoEelFunction, nullptr);

    float *newSpl0 = NSEEL_VM_regvar(newVm, "spl0");
    float *newSpl1 = NSEEL_VM_regvar(newVm, "spl1");
    float *newSrate = NSEEL_VM_regvar(newVm, "srate");
    float *newSamplesBlock = NSEEL_VM_regvar(newVm, "samplesblock");

    NSEEL_CODEHANDLE newInit = nullptr;
    NSEEL_CODEHANDLE newBlock = nullptr;
    NSEEL_CODEHANDLE newSample = nullptr;

    // CRITICAL FIX (ported from JDSP4Linux liveprogWrapper.c):
    // Compile @init with NSEEL_CODE_COMPILE_FLAG_COMMONFUNCS (1) | RESET (2) so
    // user-defined `function Foo(...)` in @init are exported and callable from
    // @block and @sample!
    constexpr int kCommonFuncsFlags = 1 | 2;
    bool compileFailed = false;

    if (!initBlock.empty()) {
        newInit = NSEEL_code_compile_ex(newVm, initBlock.c_str(), initLineOffset, kCommonFuncsFlags);
        if (!newInit) {
            const char *err = NSEEL_code_getcodeerror(newVm);
            report.statusCode = -1;
            report.errorMsg = err ? std::string("@init: ") + err : "@init compilation failed";
            compileFailed = true;
        }
    }

    if (!compileFailed && !blockBlock.empty()) {
        newBlock = NSEEL_code_compile_ex(newVm, blockBlock.c_str(), blockLineOffset, 1);
        if (!newBlock) {
            const char *err = NSEEL_code_getcodeerror(newVm);
            report.statusCode = -1;
            report.errorMsg = err ? std::string("@block: ") + err : "@block compilation failed";
            compileFailed = true;
        }
    }

    if (!compileFailed && !sampleBlock.empty()) {
        newSample = NSEEL_code_compile_ex(newVm, sampleBlock.c_str(), sampleLineOffset, 0);
        if (!newSample) {
            const char *err = NSEEL_code_getcodeerror(newVm);
            report.statusCode = -1;
            report.errorMsg = err ? std::string("@sample: ") + err : "@sample compilation failed";
            compileFailed = true;
        }
    }

    auto tCompileEnd = std::chrono::steady_clock::now();
    report.compileTimeUs = static_cast<uint32_t>(
        std::chrono::duration_cast<std::chrono::microseconds>(tCompileEnd - tCompileStart).count()
    );

    if (compileFailed) {
        if (newSample) NSEEL_code_free(newSample);
        if (newBlock) NSEEL_code_free(newBlock);
        if (newInit) NSEEL_code_free(newInit);
        NSEEL_VM_free(newVm);
        VIPER_LOGE("Liveprog compile error: %s", report.errorMsg.c_str());
        if (outReport) *outReport = report;
        std::lock_guard<std::mutex> lock(m_mutex);
        m_lastReport = report;
        return false;
    }

    // Run @init off-lock and measure exact initialization duration in microseconds.
    auto tInitStart = std::chrono::steady_clock::now();
    if (newSrate) *newSrate = static_cast<float>(initialSampleRate);
    if (newSamplesBlock) *newSamplesBlock = 480.0f;
    // Pre-populate header slider/parameter defaults directly into VM registers
    // before @init executes (so JSFX `sliderN:` scripts work without altering syntax).
    for (const auto &kv : headerDefaults) {
        if (float *vp = NSEEL_VM_regvar(newVm, kv.first.c_str())) {
            *vp = kv.second;
        }
    }
    if (newInit) {
        unsigned long excCode = 0;
        if (!ExecuteEelCodeSafe(newInit, &excCode)) {
            char msg[160];
            snprintf(
                msg,
                sizeof(msg),
                "@init runtime fault (0x%08lX) — script blocked to protect Windows Audio",
                excCode
            );
            report.statusCode = -4;
            report.errorMsg = msg;
            if (newSample) NSEEL_code_free(newSample);
            if (newBlock) NSEEL_code_free(newBlock);
            NSEEL_code_free(newInit);
            NSEEL_VM_free(newVm);
            VIPER_LOGE("Liveprog: %s", msg);
            if (outReport) *outReport = report;
            std::lock_guard<std::mutex> lock(m_mutex);
            m_lastReport = report;
            return false;
        }
    }
    auto tInitEnd = std::chrono::steady_clock::now();
    report.initTimeUs = static_cast<uint32_t>(
        std::chrono::duration_cast<std::chrono::microseconds>(tInitEnd - tInitStart).count()
    );
    report.statusCode = 0;

    // Microsecond swap of old vs new VM under m_mutex.
    NSEEL_VMCTX oldVm = nullptr;
    NSEEL_CODEHANDLE oldInit = nullptr;
    NSEEL_CODEHANDLE oldBlock = nullptr;
    NSEEL_CODEHANDLE oldSample = nullptr;
    {
        std::lock_guard<std::mutex> lock(m_mutex);
        oldVm = m_vm;
        oldInit = m_initCode;
        oldBlock = m_blockCode;
        oldSample = m_sampleCode;

        m_vm = newVm;
        m_initCode = newInit;
        m_blockCode = newBlock;
        m_sampleCode = newSample;
        m_varSpl0 = newSpl0;
        m_varSpl1 = newSpl1;
        m_varSrate = newSrate;
        m_varSamplesBlock = newSamplesBlock;
        m_loadedSampleRate = initialSampleRate;
        m_ready = true;
        m_lastReport = report;
    }

    // Free old VM outside m_mutex (sample/block MUST be freed before init/vm).
    if (oldSample) NSEEL_code_free(oldSample);
    if (oldBlock) NSEEL_code_free(oldBlock);
    if (oldInit) NSEEL_code_free(oldInit);
    if (oldVm) NSEEL_VM_free(oldVm);

    if (outReport) *outReport = report;
    return true;
}

void LiveprogWrapper::process(double *samples, int numSamples, int channels, int sampleRate) {
    if (!samples || numSamples <= 0 || channels <= 0) return;
    std::unique_lock<std::mutex> lock(m_mutex, std::try_to_lock);
    if (!lock.owns_lock()) return;
    if (!m_ready || !m_sampleCode || !m_vm) return;

    if (m_varSamplesBlock) {
        *m_varSamplesBlock = static_cast<float>(numSamples);
    }

    unsigned long excCode = 0;
    if (m_varSrate && sampleRate != m_loadedSampleRate) {
        *m_varSrate = static_cast<float>(sampleRate);
        m_loadedSampleRate = sampleRate;
        if (m_initCode && !ExecuteEelCodeSafe(m_initCode, &excCode)) {
            m_ready = false;
            VIPER_LOGE(
                "Liveprog: @init runtime fault (0x%08lX) after rate switch to %d Hz — script auto-disabled",
                excCode,
                sampleRate
            );
            return;
        }
    }

    if (m_blockCode && !ExecuteEelCodeSafe(m_blockCode, &excCode)) {
        m_ready = false;
        VIPER_LOGE(
            "Liveprog: @block runtime fault (0x%08lX) — script auto-disabled to protect Windows Audio",
            excCode
        );
        return;
    }

    for (int i = 0; i < numSamples; ++i) {
        if (m_varSpl0) *m_varSpl0 = static_cast<float>(samples[i * channels]);
        if (m_varSpl1 && channels > 1) *m_varSpl1 = static_cast<float>(samples[i * channels + 1]);

        if (!ExecuteEelCodeSafe(m_sampleCode, &excCode)) {
            m_ready = false;
            VIPER_LOGE(
                "Liveprog: @sample runtime fault (0x%08lX) — script auto-disabled to protect Windows Audio",
                excCode
            );
            return;
        }

        if (m_varSpl0) {
            const float out0 = *m_varSpl0;
            samples[i * channels] = std::isfinite(out0) ? static_cast<double>(out0) : 0.0;
        }
        if (m_varSpl1 && channels > 1) {
            const float out1 = *m_varSpl1;
            samples[i * channels + 1] = std::isfinite(out1) ? static_cast<double>(out1) : 0.0;
        }
    }
}
