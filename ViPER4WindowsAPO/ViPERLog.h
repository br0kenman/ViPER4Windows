#ifndef VIPER4WINDOWS_LOG_H
#define VIPER4WINDOWS_LOG_H

#include <cstdarg>
#include <cstdio>
#include <cstring>
#include <strsafe.h>
#include <windows.h>
#include "../ViPERDSP/include/Win32IpcSecurity.h"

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

inline bool IsReparsePointPath(const wchar_t *path) {
    const DWORD attrs = GetFileAttributesW(path);
    return (attrs != INVALID_FILE_ATTRIBUTES) && ((attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0);
}

inline bool RotateLogHandleSafe(HANDLE hLog) {
    // Handle-based atomic rename eliminates path-based TOCTOU between reparse check & MoveFileExW.
    const size_t pathChars = wcslen(kLogOldPath);
    const size_t infoBytes = sizeof(FILE_RENAME_INFO) + (pathChars + 1) * sizeof(wchar_t);
    alignas(FILE_RENAME_INFO) BYTE buf[sizeof(FILE_RENAME_INFO) + 260 * sizeof(wchar_t)]{};
    if (infoBytes > sizeof(buf)) return false;
    auto *ri = reinterpret_cast<FILE_RENAME_INFO *>(buf);
    ri->ReplaceIfExists = TRUE;
    ri->RootDirectory = nullptr;
    ri->FileNameLength = static_cast<DWORD>(pathChars * sizeof(wchar_t));
    memcpy(ri->FileName, kLogOldPath, (pathChars + 1) * sizeof(wchar_t));
    return SetFileInformationByHandle(hLog, FileRenameInfo, ri, static_cast<DWORD>(infoBytes)) != FALSE;
}

inline bool EnsureDirAndRotateLocked() {
    static bool dirChecked = false;
    static bool dirSafe = false;
    if (!dirChecked) {
        SECURITY_ATTRIBUTES sa{};
        sa.nLength = sizeof(sa);
        if (ConvertStringSecurityDescriptorToSecurityDescriptorA(
                viper_ipc_sec::kLogDirSddl, SDDL_REVISION_1, &sa.lpSecurityDescriptor, nullptr
            )) {
            CreateDirectoryW(kLogDir, &sa);
            LocalFree(sa.lpSecurityDescriptor);
        }
        HANDLE hDir = CreateFileW(
            kLogDir,
            READ_CONTROL,
            FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
            nullptr,
            OPEN_EXISTING,
            FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT,
            nullptr
        );
        if (hDir != INVALID_HANDLE_VALUE) {
            BY_HANDLE_FILE_INFORMATION dinfo{};
            dirSafe = GetFileInformationByHandle(hDir, &dinfo)
                && (dinfo.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0
                && (dinfo.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0
                && viper_ipc_sec::VerifyLogDirectorySecurity(hDir);
            CloseHandle(hDir);
        }
        dirChecked = true;
    }
    if (!dirSafe || IsReparsePointPath(kLogDir) || IsReparsePointPath(kLogPath) || IsReparsePointPath(kLogOldPath)) {
        return false;
    }

    HANDLE hExisting = CreateFileW(
        kLogPath,
        DELETE | FILE_READ_ATTRIBUTES,
        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
        nullptr,
        OPEN_EXISTING,
        FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT,
        nullptr
    );
    if (hExisting != INVALID_HANDLE_VALUE) {
        BY_HANDLE_FILE_INFORMATION info{};
        const bool ok = GetFileInformationByHandle(hExisting, &info)
            && (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0;
        if (ok) {
            const ULONGLONG size =
                (static_cast<ULONGLONG>(info.nFileSizeHigh) << 32) | info.nFileSizeLow;
            if (size >= kMaxLogBytes) {
                RotateLogHandleSafe(hExisting);
            }
        }
        CloseHandle(hExisting);
        if (!ok) return false;
    }
    return true;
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
                ++len;
            }
        }
    }

    OutputDebugStringA(line);

    CRITICAL_SECTION &cs = GetLogCS();
    EnterCriticalSection(&cs);
    if (EnsureDirAndRotateLocked() && len > 0) {
        HANDLE hFile = CreateFileW(
            kLogPath,
            FILE_APPEND_DATA,
            FILE_SHARE_READ | FILE_SHARE_WRITE,
            nullptr,
            OPEN_ALWAYS,
            FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT,
            nullptr
        );
        if (hFile != INVALID_HANDLE_VALUE) {
            BY_HANDLE_FILE_INFORMATION info{};
            if (GetFileInformationByHandle(hFile, &info)
                && (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0) {
                DWORD written = 0;
                WriteFile(hFile, line, static_cast<DWORD>(len), &written, nullptr);
            }
            CloseHandle(hFile);
        }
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
