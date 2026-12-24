#ifndef VIPER4WINDOWS_WIN32_IPC_SECURITY_H
#define VIPER4WINDOWS_WIN32_IPC_SECURITY_H

#ifdef _WIN32
#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <aclapi.h>
#include <sddl.h>
#include <cstddef>
#include <cstdint>

namespace viper_ipc_sec {

// Least-privilege section SDDLs:
// - Params & Stats_v4: bidirectional (BA writes params/heartbeat, LS writes rate/version/stats).
// - BulkData_v2: GUI (BA) writes kernels/DDC/Liveprog, APO (LS) reads only.
// - LiveprogConsole: APO (LS) writes diagnostics, GUI (BA) reads only.
constexpr const char *kParamsSectionSddl = "D:P(A;;GA;;;SY)(A;;GRGW;;;BA)(A;;GRGW;;;LS)";
constexpr const char *kStatsSectionSddl = "D:P(A;;GA;;;SY)(A;;GRGW;;;BA)(A;;GRGW;;;LS)";
constexpr const char *kBulkSectionSddl = "D:P(A;;GA;;;SY)(A;;GRGW;;;BA)(A;;GR;;;LS)";
constexpr const char *kConsoleSectionSddl = "D:P(A;;GA;;;SY)(A;;GR;;;BA)(A;;GRGW;;;LS)";

// Event SDDL: Windows NT ExpEventMapping does NOT map SYNCHRONIZE (0x00100000) to GR/GW.
// Explicitly grant:
// - SY: GENERIC_ALL
// - BA: SYNCHRONIZE | READ_CONTROL | EVENT_QUERY_STATE | EVENT_MODIFY_STATE (0x00120003)
// - LS: SYNCHRONIZE | READ_CONTROL | EVENT_QUERY_STATE (0x00120001)
constexpr const char *kEventSddl = "D:P(A;;GA;;;SY)(A;;0x00120003;;;BA)(A;;0x00120001;;;LS)";

// Log directory SDDL for Portable installs creating C:\ProgramData\ViPER4Windows.
constexpr const char *kLogDirSddl =
    "D:P(A;OICI;GA;;;SY)(A;OICI;GA;;;BA)(A;OICI;GA;;;LS)(A;OICI;GRGX;;;BU)";

inline bool IsTrustedIpcSid(PSID sid) {
    if (!sid || !IsValidSid(sid)) return false;
    return IsWellKnownSid(sid, WinLocalSystemSid) != FALSE
        || IsWellKnownSid(sid, WinBuiltinAdministratorsSid) != FALSE
        || IsWellKnownSid(sid, WinLocalServiceSid) != FALSE;
}

inline bool DaclAllowsOnlyTrustedIpcSids(PACL dacl) {
    if (!dacl) return false; // Reject NULL DACL (grants Everyone full access)
    ACL_SIZE_INFORMATION info{};
    if (!GetAclInformation(dacl, &info, sizeof(info), AclSizeInformation)) {
        return false;
    }
    for (DWORD i = 0; i < info.AceCount; ++i) {
        LPVOID rawAce = nullptr;
        if (!GetAce(dacl, i, &rawAce) || !rawAce) return false;
        const auto *hdr = static_cast<const ACE_HEADER *>(rawAce);
        if (hdr->AceType == ACCESS_ALLOWED_ACE_TYPE) {
            const auto *allow = static_cast<const ACCESS_ALLOWED_ACE *>(rawAce);
            const PSID aceSid = reinterpret_cast<PSID>(
                const_cast<DWORD *>(&allow->SidStart)
            );
            if (!IsTrustedIpcSid(aceSid)) {
                return false;
            }
        }
    }
    return true;
}

inline bool IsPagefileBackedView(const void *view) {
    using K32GetMappedFileNameWFn = DWORD(WINAPI *)(HANDLE, LPVOID, LPWSTR, DWORD);
    static const auto fn = reinterpret_cast<K32GetMappedFileNameWFn>(
        GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "K32GetMappedFileNameW")
    );
    if (!fn) {
        // K32GetMappedFileNameW exists on Windows 7+; fail closed if missing.
        return false;
    }
    wchar_t buf[32]{};
    const DWORD len = fn(GetCurrentProcess(), const_cast<void *>(view), buf, _countof(buf));
    return len == 0;
}

/// Validates an opened/created kernel section against SHM squatting, DACL
/// weakening, undersized mappings, and file-backed paging faults.
inline bool VerifyKernelSectionSecurity(HANDLE hMap, const void *view, size_t minBytes) {
    if (!hMap || !view) return false;

    PSID owner = nullptr;
    PACL dacl = nullptr;
    PSECURITY_DESCRIPTOR sd = nullptr;
    const DWORD secRes = GetSecurityInfo(
        hMap,
        SE_KERNEL_OBJECT,
        OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
        &owner,
        nullptr,
        &dacl,
        nullptr,
        &sd
    );
    if (secRes != ERROR_SUCCESS) {
        return false;
    }
    const bool aclOk = IsTrustedIpcSid(owner) && DaclAllowsOnlyTrustedIpcSids(dacl);
    LocalFree(sd);
    if (!aclOk) return false;

    MEMORY_BASIC_INFORMATION mbi{};
    if (VirtualQuery(view, &mbi, sizeof(mbi)) == 0) {
        return false;
    }
    if (mbi.Type != MEM_MAPPED || mbi.RegionSize < minBytes) {
        return false;
    }
    return IsPagefileBackedView(view);
}

/// Validates that a log directory is owned by SY/BA/LS and grants no write or
/// delete permissions to untrusted principals.
inline bool VerifyLogDirectorySecurity(HANDLE hDir) {
    if (!hDir || hDir == INVALID_HANDLE_VALUE) return false;
    PSID owner = nullptr;
    PACL dacl = nullptr;
    PSECURITY_DESCRIPTOR sd = nullptr;
    const DWORD secRes = GetSecurityInfo(
        hDir,
        SE_FILE_OBJECT,
        OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
        &owner,
        nullptr,
        &dacl,
        nullptr,
        &sd
    );
    if (secRes != ERROR_SUCCESS) return false;
    bool ok = IsTrustedIpcSid(owner) && (dacl != nullptr);
    if (ok) {
        constexpr ACCESS_MASK kUnsafeMask =
            FILE_WRITE_DATA | FILE_APPEND_DATA | FILE_WRITE_EA | FILE_WRITE_ATTRIBUTES
            | FILE_ADD_SUBDIRECTORY | FILE_DELETE_CHILD | DELETE | WRITE_DAC | WRITE_OWNER
            | GENERIC_WRITE | GENERIC_ALL;
        ACL_SIZE_INFORMATION info{};
        if (!GetAclInformation(dacl, &info, sizeof(info), AclSizeInformation)) {
            ok = false;
        } else {
            for (DWORD i = 0; i < info.AceCount; ++i) {
                LPVOID rawAce = nullptr;
                if (!GetAce(dacl, i, &rawAce) || !rawAce) {
                    ok = false;
                    break;
                }
                const auto *hdr = static_cast<const ACE_HEADER *>(rawAce);
                if (hdr->AceType == ACCESS_ALLOWED_ACE_TYPE) {
                    const auto *allow = static_cast<const ACCESS_ALLOWED_ACE *>(rawAce);
                    const PSID aceSid = reinterpret_cast<PSID>(
                        const_cast<DWORD *>(&allow->SidStart)
                    );
                    if (!IsTrustedIpcSid(aceSid) && (allow->Mask & kUnsafeMask) != 0) {
                        ok = false;
                        break;
                    }
                }
            }
        }
    }
    LocalFree(sd);
    return ok;
}

} // namespace viper_ipc_sec
#endif // _WIN32

#endif // VIPER4WINDOWS_WIN32_IPC_SECURITY_H
