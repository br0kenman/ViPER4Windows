#ifndef VIPER4WINDOWS_LOG_H
#define VIPER4WINDOWS_LOG_H

#include <cstdarg>
#include <cstdio>
#include <strsafe.h>
#include <windows.h>

namespace viper_log_detail {

constexpr DWORD kMaxLogBytes = 2u * 1024u * 1024u; // 2 MB auto-rotation
constexpr const wchar_t *kLogDir = L"C:\\ProgramData\\ViPER4Windows";
constexpr const wchar_t *kLogPath = L"C:\\ProgramData\\ViPER4Windows\\viper_apo.log";
constexpr const wchar_t *kLogOldPath = L"C:\\ProgramData\\ViPER4Windows\\viper_apo.old.log";

inline CRITICAL_SECTION &GetLogCS() {
    static CRITICAL_SECTION cs;
    static INIT_ONCE once = INIT_ONCE_STATIC_INIT;
    InitOnceExecuteOnce(
        &once,
        [](PINIT_ONCE, PVOID param, PVOID *) -> BOOL {
            InitializeCriticalSection(static_cast<CRITICAL_SECTION *>(param));
            return TRUE;
        },
        &cs,
        nullptr
    );
    return cs;
}

inline void EnsureDirAndRotateLocked() {
    static bool dirCreated = false;
    if (!dirCreated) {
        CreateDirectoryW(kLogDir, nullptr);
        dirCreated = true;
    }

    WIN32_FILE_ATTRIBUTE_DATA attr{};
    if (GetFileAttributesExW(kLogPath, GetFileExInfoStandard, &attr)) {
        const ULONGLONG size =
            (static_cast<ULONGLONG>(attr.nFileSizeHigh) << 32) | attr.nFileSizeLow;
        if (size >= kMaxLogBytes) {
            MoveFileExW(kLogPath, kLogOldPath, MOVEFILE_REPLACE_EXISTING);
        }
    }
}

inline void WriteLine(const char *level, const char *module, const char *message) {
    SYSTEMTIME st{};
    GetLocalTime(&st);

    char line[1400];
    StringCchPrintfA(
        line,
        _countof(line),
        "%04u-%02u-%02u %02u:%02u:%02u.%03u [%s] [APO:%lu/%lu] [%s] %s",
        st.wYear,
        st.wMonth,
        st.wDay,
        st.wHour,
        st.wMinute,
        st.wSecond,
        st.wMilliseconds,
        level,
        GetCurrentProcessId(),
        GetCurrentThreadId(),
        module,
        message
    );

    // Ensure exactly one trailing newline.
    size_t len = 0;
    if (SUCCEEDED(StringCchLengthA(line, _countof(line), &len))) {
        if (len == 0 || line[len - 1] != '\n') {
            if (len + 1 < _countof(line)) {
                line[len] = '\n';
                line[len + 1] = '\0';
            }
        }
    }

    OutputDebugStringA(line);

    CRITICAL_SECTION &cs = GetLogCS();
    EnterCriticalSection(&cs);
    EnsureDirAndRotateLocked();
    FILE *f = nullptr;
    if (_wfopen_s(&f, kLogPath, L"a") == 0 && f != nullptr) {
        fputs(line, f);
        fflush(f);
        fclose(f);
    }
    LeaveCriticalSection(&cs);
}

} // namespace viper_log_detail

inline void ViPERLogLevel(const char *level, const char *module, const char *fmt, ...) {
    char msg[1024];
    va_list args;
    va_start(args, fmt);
    StringCchVPrintfA(msg, _countof(msg), fmt, args);
    va_end(args);
    viper_log_detail::WriteLine(level, module, msg);
}

inline void ViPERLog(const char *fmt, ...) {
    char msg[1024];
    va_list args;
    va_start(args, fmt);
    StringCchVPrintfA(msg, _countof(msg), fmt, args);
    va_end(args);
    viper_log_detail::WriteLine("INFO", "APO", msg);
}

#endif
