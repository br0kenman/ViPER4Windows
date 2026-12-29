#include "apo_registry.h"

#include <flutter/method_channel.h>
#include <flutter/method_result_functions.h>
#include <flutter/standard_method_codec.h>

#include <windows.h>
#include <aclapi.h>
#include <sddl.h>

#include <atomic>
#include <condition_variable>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

namespace
{

  constexpr wchar_t kRenderRoot[] =
      L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\MMDevices\\Audio\\Render";

  constexpr wchar_t kViperClsid[] =
      L"{B5A2C3D4-E6F7-4A8B-9C0D-1E2F3A4B5C6D}";

  constexpr wchar_t kGuidNull[] =
      L"{00000000-0000-0000-0000-000000000000}";

  constexpr wchar_t kViperFxTitle[] = L"ViPER4Windows";

  // Standard Windows 10/11 render signal processing modes from ksmedia.h
  // (AUDIO_SIGNALPROCESSINGMODE_RAW is intentionally excluded so explicit
  // RAW-bypass streams remain uncolored).
  constexpr const wchar_t *kRenderModes[] = {
      L"{C18E2F7E-933D-4965-B7D1-1EEF228D2AF3}", // Default
      L"{4780004E-7133-41D8-8C74-660DADD2C0EE}", // Media
      L"{B26FEB0D-EC94-477C-9494-D1AB8E753F6E}", // Movie
      L"{98951333-B9CD-48B1-A0A3-FF40682D73F7}", // Communications
      L"{9CF2A70B-F377-403B-BD6B-360863E0355C}", // Notification
  };

  // PKEY_FX (d04e05a6) effect CLSID slots:
  //   ,0 PKEY_FX_Association                    REG_SZ
  //   ,1 PKEY_FX_PreMixEffectClsid  (legacy LFX) REG_SZ
  //   ,2 PKEY_FX_PostMixEffectClsid (legacy GFX) REG_SZ
  //   ,5 PKEY_FX_StreamEffectClsid              REG_SZ
  //   ,6 PKEY_FX_ModeEffectClsid                REG_SZ
  //   ,7 PKEY_FX_EndpointEffectClsid            REG_SZ
  //   ,13 PKEY_CompositeFX_StreamEffectClsid    REG_MULTI_SZ (effect chain)
  //   ,14 PKEY_CompositeFX_ModeEffectClsid      REG_MULTI_SZ
  //   ,15 PKEY_CompositeFX_EndpointEffectClsid  REG_MULTI_SZ
  // PKEY_FX_PROCESSINGMODES (d3993a3f) modes slots hold REG_MULTI_SZ mode-id
  // GUIDs, not CLSIDs.
  constexpr wchar_t kFxAssociation[] =
      L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},0";
  constexpr wchar_t kFxTitle[] =
      L"{b725f130-47ef-101a-a5f1-02608c9eebac},10";
  constexpr wchar_t kClsidLfx[] =
      L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},1";
  constexpr wchar_t kClsidGfx[] =
      L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},2";
  constexpr wchar_t kClsidSfx[] =
      L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},5";
  constexpr wchar_t kClsidMfx[] =
      L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},6";
  constexpr wchar_t kClsidCompositeSfx[] =
      L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},13";
  constexpr wchar_t kClsidCompositeMfx[] =
      L"{d04e05a6-594b-4fb6-a80d-01af5eed7d1d},14";
  constexpr wchar_t kModesSfx[] =
      L"{d3993a3f-99c2-4402-b5ec-a92a0367664b},5";
  constexpr wchar_t kModesMfx[] =
      L"{d3993a3f-99c2-4402-b5ec-a92a0367664b},6";
  constexpr wchar_t kModesEfx[] =
      L"{d3993a3f-99c2-4402-b5ec-a92a0367664b},7";
  // PKEY_AudioEndpoint_Disable_SysFx (0 = ENDPOINT_SYSFX_ENABLED, 1 = DISABLED)
  constexpr wchar_t kDisableSysFx[] =
      L"{1da5d803-d492-4edd-8c23-e0c0ffee7f0e},5";

  std::wstring FormatHr(LSTATUS rc)
  {
    wchar_t buf[256];
    DWORD n = FormatMessageW(FORMAT_MESSAGE_FROM_SYSTEM, nullptr,
                             static_cast<DWORD>(rc), 0, buf,
                             sizeof(buf) / sizeof(buf[0]), nullptr);
    std::wstring text;
    if (n > 0)
    {
      text.assign(buf, n);
      while (!text.empty() &&
             (text.back() == L'\r' || text.back() == L'\n'))
      {
        text.pop_back();
      }
    }
    std::wostringstream os;
    os << L"0x" << std::hex << static_cast<unsigned long>(rc);
    if (!text.empty())
      os << L" (" << text << L")";
    return os.str();
  }

  std::string Narrow(const std::wstring &w)
  {
    if (w.empty())
      return {};
    int sz = WideCharToMultiByte(CP_UTF8, 0, w.data(),
                                 static_cast<int>(w.size()), nullptr, 0,
                                 nullptr, nullptr);
    std::string out(static_cast<size_t>(sz), '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()),
                        out.data(), sz, nullptr, nullptr);
    return out;
  }

  std::wstring Widen(const std::string &s)
  {
    if (s.empty())
      return {};
    int sz = MultiByteToWideChar(CP_UTF8, 0, s.data(),
                                 static_cast<int>(s.size()), nullptr, 0);
    std::wstring out(static_cast<size_t>(sz), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()),
                        out.data(), sz);
    return out;
  }

  // Enable SeTakeOwnershipPrivilege on the current process token (sufficient
  // to assign Administrators group ownership on TrustedInstaller-owned keys).
  bool EnableTakeOwnershipPrivileges(std::wstring *err)
  {
    HANDLE token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(),
                          TOKEN_ADJUST_PRIVILEGES | TOKEN_QUERY, &token))
    {
      if (err)
        *err = L"OpenProcessToken: " + FormatHr(GetLastError());
      return false;
    }
    TOKEN_PRIVILEGES tp{};
    tp.PrivilegeCount = 1;
    if (!LookupPrivilegeValueW(nullptr, SE_TAKE_OWNERSHIP_NAME,
                               &tp.Privileges[0].Luid))
    {
      if (err)
        *err = L"LookupPrivilegeValue: " + FormatHr(GetLastError());
      CloseHandle(token);
      return false;
    }
    tp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
    AdjustTokenPrivileges(token, FALSE, &tp, sizeof(tp), nullptr, nullptr);
    DWORD rc = GetLastError();
    CloseHandle(token);
    if (rc == ERROR_NOT_ALL_ASSIGNED)
    {
      if (err)
        *err = L"AdjustTokenPrivileges: ERROR_NOT_ALL_ASSIGNED "
               L"(SeTakeOwnershipPrivilege missing from process token)";
      return false;
    }
    if (rc != ERROR_SUCCESS)
    {
      if (err)
        *err = L"AdjustTokenPrivileges: " + FormatHr(rc);
      return false;
    }
    return true;
  }

  std::wstring TrimWhitespace(const std::wstring &s)
  {
    size_t start = 0;
    while (start < s.size() &&
           (s[start] == L' ' || s[start] == L'\t' || s[start] == L'\r' ||
            s[start] == L'\n'))
    {
      ++start;
    }
    size_t end = s.size();
    while (end > start &&
           (s[end - 1] == L' ' || s[end - 1] == L'\t' ||
            s[end - 1] == L'\r' || s[end - 1] == L'\n'))
    {
      --end;
    }
    return s.substr(start, end - start);
  }

  bool IsValidGuidBraced(const std::wstring &s)
  {
    // Exact format: {XXXXXXXX-XXXX-XXXX-XXXX-XXXXXXXXXXXX} (38 chars)
    if (s.size() != 38 || s.front() != L'{' || s.back() != L'}')
      return false;
    for (size_t i = 1; i < 37; ++i)
    {
      const wchar_t c = s[i];
      if (i == 9 || i == 14 || i == 19 || i == 24)
      {
        if (c != L'-')
          return false;
      }
      else if (!((c >= L'0' && c <= L'9') || (c >= L'a' && c <= L'f') ||
                 (c >= L'A' && c <= L'F')))
      {
        return false;
      }
    }
    return true;
  }

  bool IsValidEndpointId(const std::wstring &id)
  {
    // Accept strictly a braced GUID "{...}" (the Render subkey name) with zero path separators.
    return IsValidGuidBraced(id);
  }

  // Take ownership and merge Admin+SYSTEM FullControl into a registry key DACL
  // without stripping existing LocalService / Users read ACEs.
  LSTATUS RewriteKeyAcl(const std::wstring &regPath,
                        std::wstring *diag)
  {
    HKEY key = nullptr;
    LSTATUS rc =
        RegOpenKeyExW(HKEY_LOCAL_MACHINE, regPath.c_str(), 0,
                      WRITE_OWNER | KEY_WOW64_64KEY, &key);
    if (rc != ERROR_SUCCESS)
    {
      if (diag)
        *diag = L"open WRITE_OWNER: " + FormatHr(rc);
      return rc;
    }
    PSID adminSid = nullptr;
    if (!ConvertStringSidToSidW(L"S-1-5-32-544", &adminSid) || !adminSid)
    {
      rc = static_cast<LSTATUS>(GetLastError());
      if (diag)
        *diag = L"ConvertStringSidToSid(Admins): " + FormatHr(rc);
      RegCloseKey(key);
      return rc ? rc : ERROR_INVALID_SID;
    }
    rc = SetSecurityInfo(key, SE_REGISTRY_KEY, OWNER_SECURITY_INFORMATION,
                         adminSid, nullptr, nullptr, nullptr);
    RegCloseKey(key);
    if (rc != ERROR_SUCCESS)
    {
      if (diag)
        *diag = L"SetSecurityInfo OWNER: " + FormatHr(rc);
      LocalFree(adminSid);
      return rc;
    }

    rc = RegOpenKeyExW(HKEY_LOCAL_MACHINE, regPath.c_str(), 0,
                       READ_CONTROL | WRITE_DAC | KEY_WOW64_64KEY, &key);
    if (rc != ERROR_SUCCESS)
    {
      if (diag)
        *diag = L"open WRITE_DAC: " + FormatHr(rc);
      LocalFree(adminSid);
      return rc;
    }
    PACL oldDacl = nullptr;
    PSECURITY_DESCRIPTOR pSd = nullptr;
    LSTATUS gsiRc = GetSecurityInfo(key, SE_REGISTRY_KEY,
                                    DACL_SECURITY_INFORMATION, nullptr, nullptr,
                                    &oldDacl, nullptr, &pSd);
    if (gsiRc != ERROR_SUCCESS)
    {
      // Fail closed: never overwrite the DACL without reading oldDacl first,
      // or LOCAL SERVICE (audiodg.exe / Audiosrv) read ACEs would be stripped.
      if (diag)
        *diag = L"GetSecurityInfo DACL: " + FormatHr(gsiRc);
      RegCloseKey(key);
      LocalFree(adminSid);
      return gsiRc;
    }

    PSID systemSid = nullptr;
    if (!ConvertStringSidToSidW(L"S-1-5-18", &systemSid) || !systemSid)
    {
      rc = static_cast<LSTATUS>(GetLastError());
      if (diag)
        *diag = L"ConvertStringSidToSid(SYSTEM): " + FormatHr(rc);
      if (pSd)
        LocalFree(pSd);
      RegCloseKey(key);
      LocalFree(adminSid);
      return rc ? rc : ERROR_INVALID_SID;
    }
    EXPLICIT_ACCESS_W ea[2] = {};
    ea[0].grfAccessPermissions = KEY_ALL_ACCESS;
    ea[0].grfAccessMode = GRANT_ACCESS;
    ea[0].grfInheritance = SUB_CONTAINERS_AND_OBJECTS_INHERIT;
    ea[0].Trustee.TrusteeForm = TRUSTEE_IS_SID;
    ea[0].Trustee.TrusteeType = TRUSTEE_IS_GROUP;
    ea[0].Trustee.ptstrName = static_cast<LPWCH>(adminSid);
    ea[1] = ea[0];
    ea[1].Trustee.ptstrName = static_cast<LPWCH>(systemSid);
    ea[1].Trustee.TrusteeType = TRUSTEE_IS_USER;
    PACL acl = nullptr;
    rc = SetEntriesInAclW(2, ea, oldDacl, &acl);
    if (rc != ERROR_SUCCESS)
    {
      if (diag)
        *diag = L"SetEntriesInAcl: " + FormatHr(rc);
    }
    else
    {
      rc = SetSecurityInfo(
          key, SE_REGISTRY_KEY,
          DACL_SECURITY_INFORMATION,
          nullptr, nullptr, acl, nullptr);
      if (rc != ERROR_SUCCESS && diag)
      {
        *diag = L"SetSecurityInfo DACL: " + FormatHr(rc);
      }
    }
    if (acl)
      LocalFree(acl);
    if (pSd)
      LocalFree(pSd);
    RegCloseKey(key);
    LocalFree(adminSid);
    LocalFree(systemSid);
    return rc;
  }

  LSTATUS WriteSz(HKEY key, const wchar_t *name, const wchar_t *value)
  {
    return RegSetValueExW(key, name, 0, REG_SZ,
                          reinterpret_cast<const BYTE *>(value),
                          static_cast<DWORD>((wcslen(value) + 1) *
                                             sizeof(wchar_t)));
  }

  LSTATUS WriteDword(HKEY key, const wchar_t *name, DWORD value)
  {
    return RegSetValueExW(key, name, 0, REG_DWORD,
                          reinterpret_cast<const BYTE *>(&value),
                          sizeof(DWORD));
  }

  LSTATUS WriteMultiSz(HKEY key, const wchar_t *name,
                       const std::vector<std::wstring> &values)
  {
    if (values.empty())
    {
      LSTATUS rc = RegDeleteValueW(key, name);
      return (rc == ERROR_FILE_NOT_FOUND) ? ERROR_SUCCESS : rc;
    }
    size_t totalChars = 1; // trailing double-null terminator
    for (const auto &v : values)
    {
      if (!v.empty())
        totalChars += v.size() + 1;
    }
    if (totalChars == 1)
    {
      LSTATUS rc = RegDeleteValueW(key, name);
      return (rc == ERROR_FILE_NOT_FOUND) ? ERROR_SUCCESS : rc;
    }
    std::vector<wchar_t> buf;
    buf.reserve(totalChars);
    for (const auto &v : values)
    {
      if (v.empty())
        continue;
      buf.insert(buf.end(), v.begin(), v.end());
      buf.push_back(L'\0');
    }
    buf.push_back(L'\0');
    return RegSetValueExW(key, name, 0, REG_MULTI_SZ,
                          reinterpret_cast<const BYTE *>(buf.data()),
                          static_cast<DWORD>(buf.size() * sizeof(wchar_t)));
  }

  std::vector<std::wstring> ReadRegStrings(HKEY key, const wchar_t *name,
                                           DWORD *outType = nullptr)
  {
    if (outType)
      *outType = REG_NONE;
    DWORD type = 0;
    DWORD bsz = 0;
    if (RegQueryValueExW(key, name, nullptr, &type, nullptr, &bsz) !=
            ERROR_SUCCESS ||
        bsz == 0 || bsz > 65536u)
    {
      return {};
    }
    if (type != REG_SZ && type != REG_EXPAND_SZ && type != REG_MULTI_SZ)
    {
      if (outType)
        *outType = type;
      return {};
    }
    std::vector<wchar_t> buf((bsz / sizeof(wchar_t)) + 2, L'\0');
    DWORD readBytes = static_cast<DWORD>((buf.size() - 1) * sizeof(wchar_t));
    if (RegQueryValueExW(key, name, nullptr, &type,
                         reinterpret_cast<BYTE *>(buf.data()),
                         &readBytes) != ERROR_SUCCESS)
    {
      return {};
    }
    if (outType)
      *outType = type;
    if (type != REG_SZ && type != REG_EXPAND_SZ && type != REG_MULTI_SZ)
    {
      return {};
    }
    const size_t maxChars = readBytes / sizeof(wchar_t);
    std::vector<std::wstring> out;
    if (type == REG_SZ || type == REG_EXPAND_SZ)
    {
      std::wstring s = TrimWhitespace(
          std::wstring(buf.data(), wcsnlen(buf.data(), maxChars)));
      if (!s.empty())
        out.push_back(std::move(s));
      return out;
    }
    size_t pos = 0;
    while (pos < maxChars)
    {
      size_t len = wcsnlen(buf.data() + pos, maxChars - pos);
      if (len == 0)
        break;
      std::wstring s = TrimWhitespace(std::wstring(buf.data() + pos, len));
      if (!s.empty())
        out.push_back(std::move(s));
      pos += len + 1;
    }
    return out;
  }

  bool ContainsIgnoreCase(const std::vector<std::wstring> &items,
                          const wchar_t *target)
  {
    for (const auto &item : items)
    {
      if (_wcsicmp(item.c_str(), target) == 0)
        return true;
    }
    return false;
  }

  std::vector<std::wstring> StripIgnoreCase(
      const std::vector<std::wstring> &items, const wchar_t *target)
  {
    std::vector<std::wstring> out;
    out.reserve(items.size());
    for (const auto &item : items)
    {
      if (_wcsicmp(item.c_str(), target) != 0)
        out.push_back(item);
    }
    return out;
  }

  // Filters an existing FX CLSID list to unique valid non-null, non-ViPER
  // braced GUIDs so CLSID_NULL placeholders can never poison CompositeFX chains.
  void AppendValidOemClsids(const std::vector<std::wstring> &raw,
                            std::vector<std::wstring> *dest)
  {
    for (const auto &entry : raw)
    {
      std::wstring t = TrimWhitespace(entry);
      if (!IsValidGuidBraced(t))
        continue;
      if (_wcsicmp(t.c_str(), kGuidNull) == 0 ||
          _wcsicmp(t.c_str(), kViperClsid) == 0)
      {
        continue;
      }
      if (!ContainsIgnoreCase(*dest, t.c_str()))
        dest->push_back(std::move(t));
    }
  }

  // Deletes legacy v2.1.4 child-APO wrapper keys from HKLM\SOFTWARE\ViPER4Windows
  // so native v2.1.5 CompositeFX chaining never double-instantiates an OEM APO
  // or leaks a wired OEM APO onto a Bluetooth A2DP endpoint.
  void ClearLegacyChildApoKeys(const std::wstring &endpointId)
  {
    HKEY viperKey = nullptr;
    if (RegOpenKeyExW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\ViPER4Windows", 0,
                      KEY_SET_VALUE | KEY_WOW64_64KEY, &viperKey) !=
        ERROR_SUCCESS)
    {
      return;
    }
    const std::wstring perEndpointNames[] = {
        L"OrigCompMFX_" + endpointId,
        L"OrigSFX_" + endpointId,
        L"OrigMFX_" + endpointId,
        L"OrigSFXNew_" + endpointId,
        L"OrigMFXNew_" + endpointId,
    };
    for (const auto &name : perEndpointNames)
    {
      RegDeleteValueW(viperKey, name.c_str());
    }
    RegDeleteValueW(viperKey, L"OriginalCompMFX");
    RegDeleteValueW(viperKey, L"OriginalSFX");
    RegCloseKey(viperKey);
  }

  LSTATUS DeleteValueIfPresent(HKEY key, const wchar_t *name)
  {
    LSTATUS rc = RegDeleteValueW(key, name);
    return (rc == ERROR_FILE_NOT_FOUND) ? ERROR_SUCCESS : rc;
  }

  LSTATUS StripViperFromProp(HKEY key, const wchar_t *name)
  {
    DWORD type = REG_NONE;
    auto vals = ReadRegStrings(key, name, &type);
    if (vals.empty() || !ContainsIgnoreCase(vals, kViperClsid))
      return ERROR_SUCCESS;

    auto remaining = StripIgnoreCase(vals, kViperClsid);
    if (remaining.empty())
      return DeleteValueIfPresent(key, name);
    if (type == REG_MULTI_SZ)
      return WriteMultiSz(key, name, remaining);
    return WriteSz(key, name, remaining.front().c_str());
  }

  LSTATUS OpenOrCreateFxKeyWithAcl(const std::wstring &endpointPath,
                                   const std::wstring &fxPath, REGSAM access,
                                   HKEY *outKey, std::wstring *diag)
  {
    LSTATUS rc = RegOpenKeyExW(HKEY_LOCAL_MACHINE, fxPath.c_str(), 0,
                               access | KEY_WOW64_64KEY, outKey);
    if (rc == ERROR_ACCESS_DENIED)
    {
      std::wstring aclDiag;
      LSTATUS aclRc = RewriteKeyAcl(fxPath, &aclDiag);
      if (aclRc != ERROR_SUCCESS)
      {
        if (diag)
          *diag = L"FxProperties ACL rewrite failed: " + aclDiag;
        return aclRc;
      }
      rc = RegOpenKeyExW(HKEY_LOCAL_MACHINE, fxPath.c_str(), 0,
                         access | KEY_WOW64_64KEY, outKey);
      if (rc != ERROR_SUCCESS && diag)
        *diag = L"reopen FxProperties after ACL: " + FormatHr(rc);
      return rc;
    }
    if (rc == ERROR_FILE_NOT_FOUND)
    {
      // Open the existing parent Render\{GUID} key first so nonexistent or
      // unplugged endpoint IDs never create phantom MMDevices subkeys.
      HKEY parentKey = nullptr;
      LSTATUS parentRc = RegOpenKeyExW(
          HKEY_LOCAL_MACHINE, endpointPath.c_str(), 0,
          KEY_CREATE_SUB_KEY | KEY_WOW64_64KEY, &parentKey);
      if (parentRc == ERROR_ACCESS_DENIED)
      {
        // Fresh Bluetooth A2DP endpoints often lack FxProperties and have a
        // TrustedInstaller-owned parent Render\{GUID} key.
        std::wstring aclDiag;
        LSTATUS aclRc = RewriteKeyAcl(endpointPath, &aclDiag);
        if (aclRc != ERROR_SUCCESS)
        {
          if (diag)
            *diag = L"Parent endpoint ACL rewrite failed: " + aclDiag;
          return aclRc;
        }
        parentRc = RegOpenKeyExW(
            HKEY_LOCAL_MACHINE, endpointPath.c_str(), 0,
            KEY_CREATE_SUB_KEY | KEY_WOW64_64KEY, &parentKey);
      }
      if (parentRc != ERROR_SUCCESS)
      {
        if (diag)
          *diag = L"open parent Render endpoint: " + FormatHr(parentRc);
        return parentRc;
      }
      DWORD dispo = 0;
      rc = RegCreateKeyExW(parentKey, L"FxProperties", 0, nullptr,
                           REG_OPTION_NON_VOLATILE,
                           access | KEY_WOW64_64KEY, nullptr, outKey, &dispo);
      RegCloseKey(parentKey);
    }
    if (rc != ERROR_SUCCESS && diag)
      *diag = L"open/create FxProperties: " + FormatHr(rc);
    return rc;
  }

  bool RegisterEndpoint(const std::wstring &endpointId, std::wstring *err)
  {
    std::wstring endpointPath =
        std::wstring(kRenderRoot) + L"\\" + endpointId;
    std::wstring fxPath = endpointPath + L"\\FxProperties";

    HKEY key = nullptr;
    std::wstring openDiag;
    // KEY_QUERY_VALUE is mandatory alongside KEY_SET_VALUE so existing OEM
    // CompositeFX chains and ProcessingModes can be inspected and merged.
    LSTATUS rc = OpenOrCreateFxKeyWithAcl(
        endpointPath, fxPath, KEY_SET_VALUE | KEY_QUERY_VALUE, &key, &openDiag);
    if (rc != ERROR_SUCCESS)
    {
      if (err)
        *err = openDiag.empty() ? (L"open FxProperties: " + FormatHr(rc))
                                : openDiag;
      return false;
    }

    auto failWrite = [&](const wchar_t *propLabel, LSTATUS status) -> bool
    {
      RegCloseKey(key);
      if (err)
        *err = std::wstring(L"write ") + propLabel + L": " + FormatHr(status);
      return false;
    };

    // 1. Clean any legacy or v2.1.4 duplicate ViPER entries from mode slots,
    //    legacy LFX/GFX slots, and SFX slots while preserving OEM APOs.
    const wchar_t *cleanupProps[] = {
        kModesSfx,
        kModesMfx,
        kModesEfx,
        kClsidLfx,
        kClsidGfx,
        kClsidSfx,
        kClsidCompositeSfx,
    };
    for (const wchar_t *prop : cleanupProps)
    {
      rc = StripViperFromProp(key, prop);
      if (rc != ERROR_SUCCESS)
        return failWrite(prop, rc);
    }

    // 2. Register ViPER cleanly in MFX-only mode without ever mixing single
    //    PKEY_FX_ModeEffectClsid (,6) and PKEY_CompositeFX_ModeEffectClsid (,14)
    //    and filtering out CLSID_NULL placeholders before chaining.
    std::vector<std::wstring> oemMfxChain;
    AppendValidOemClsids(ReadRegStrings(key, kClsidCompositeMfx), &oemMfxChain);
    AppendValidOemClsids(ReadRegStrings(key, kClsidMfx), &oemMfxChain);

    if (!oemMfxChain.empty())
    {
      oemMfxChain.push_back(kViperClsid);
      rc = WriteMultiSz(key, kClsidCompositeMfx, oemMfxChain);
      if (rc != ERROR_SUCCESS)
        return failWrite(L"CompositeFX MFX (,14)", rc);
      rc = DeleteValueIfPresent(key, kClsidMfx);
      if (rc != ERROR_SUCCESS)
        return failWrite(L"clear conflicting FX MFX (,6)", rc);
    }
    else
    {
      rc = WriteSz(key, kClsidMfx, kViperClsid);
      if (rc != ERROR_SUCCESS)
        return failWrite(L"FX MFX (,6)", rc);
      rc = DeleteValueIfPresent(key, kClsidCompositeMfx);
      if (rc != ERROR_SUCCESS)
        return failWrite(L"clear conflicting CompositeFX MFX (,14)", rc);
    }

    // 3. Ensure all 5 standard render processing modes (Default, Media, Movie,
    //    Communications, Notification) are declared for MFX streaming.
    //    Bluetooth A2DP (BthA2dp.sys) endpoints have no modes by default and
    //    stay 100% idle in audiodg.exe until this property is populated.
    std::vector<std::wstring> mergedModes;
    for (const auto &existing : ReadRegStrings(key, kModesMfx))
    {
      if (IsValidGuidBraced(existing) &&
          _wcsicmp(existing.c_str(), kViperClsid) != 0 &&
          !ContainsIgnoreCase(mergedModes, existing.c_str()))
      {
        mergedModes.push_back(existing);
      }
    }
    for (const wchar_t *mode : kRenderModes)
    {
      if (!ContainsIgnoreCase(mergedModes, mode))
        mergedModes.emplace_back(mode);
    }
    rc = WriteMultiSz(key, kModesMfx, mergedModes);
    if (rc != ERROR_SUCCESS)
      return failWrite(L"MFX ProcessingModes (,6)", rc);

    // 4. Ensure FX association (,0) is a valid braced GUID and display name (,10)
    //    exists on fresh Bluetooth / generic USB endpoints so AudioEndpointBuilder
    //    binds FxProperties cleanly.
    auto assocVals = ReadRegStrings(key, kFxAssociation);
    if (assocVals.empty() || !IsValidGuidBraced(assocVals.front()))
    {
      rc = WriteSz(key, kFxAssociation, kGuidNull);
      if (rc != ERROR_SUCCESS)
        return failWrite(L"FX Association (,0)", rc);
    }
    if (ReadRegStrings(key, kFxTitle).empty())
    {
      rc = WriteSz(key, kFxTitle, kViperFxTitle);
      if (rc != ERROR_SUCCESS)
        return failWrite(L"FX Display Name (,10)", rc);
    }

    // 5. Explicitly enable Windows Audio Enhancements (ENDPOINT_SYSFX_ENABLED = 0).
    rc = WriteDword(key, kDisableSysFx, 0);
    if (rc != ERROR_SUCCESS)
      return failWrite(L"Disable_SysFx", rc);

    RegCloseKey(key);
    ClearLegacyChildApoKeys(endpointId);
    return true;
  }

  bool UnregisterEndpoint(const std::wstring &endpointId, std::wstring *err)
  {
    std::wstring fxPath =
        std::wstring(kRenderRoot) + L"\\" + endpointId + L"\\FxProperties";

    HKEY key = nullptr;
    LSTATUS rc =
        RegOpenKeyExW(HKEY_LOCAL_MACHINE, fxPath.c_str(), 0,
                      KEY_SET_VALUE | KEY_QUERY_VALUE | KEY_WOW64_64KEY, &key);
    if (rc == ERROR_FILE_NOT_FOUND)
    {
      ClearLegacyChildApoKeys(endpointId);
      return true;
    }
    if (rc == ERROR_ACCESS_DENIED)
    {
      std::wstring aclDiag;
      LSTATUS aclRc = RewriteKeyAcl(fxPath, &aclDiag);
      if (aclRc != ERROR_SUCCESS)
      {
        if (err)
          *err = L"ACL rewrite failed: " + aclDiag;
        return false;
      }
      rc = RegOpenKeyExW(
          HKEY_LOCAL_MACHINE, fxPath.c_str(), 0,
          KEY_SET_VALUE | KEY_QUERY_VALUE | KEY_WOW64_64KEY, &key);
    }
    if (rc != ERROR_SUCCESS)
    {
      if (err)
        *err = L"open FxProperties: " + FormatHr(rc);
      return false;
    }

    const wchar_t *propsToClean[] = {
        kClsidLfx,
        kClsidGfx,
        kClsidSfx,
        kClsidMfx,
        kClsidCompositeSfx,
        kClsidCompositeMfx,
        kModesSfx,
        kModesMfx,
        kModesEfx,
    };
    LSTATUS firstErr = ERROR_SUCCESS;
    for (const wchar_t *prop : propsToClean)
    {
      LSTATUS prc = StripViperFromProp(key, prop);
      if (prc != ERROR_SUCCESS && firstErr == ERROR_SUCCESS)
        firstErr = prc;
    }

    auto titles = ReadRegStrings(key, kFxTitle);
    if (titles.size() == 1 && _wcsicmp(titles[0].c_str(), kViperFxTitle) == 0)
    {
      DeleteValueIfPresent(key, kFxTitle);
    }

    RegCloseKey(key);
    ClearLegacyChildApoKeys(endpointId);
    if (firstErr != ERROR_SUCCESS)
    {
      if (err)
        *err = L"remove ViPER CLSID: " + FormatHr(firstErr);
      return false;
    }
    return true;
  }

  // Serialized single worker queue for registry/ACL mutations so overlapping
  // MethodChannel calls never race on DACLs or FxProperties and shutdown joins
  // cleanly before Flutter engine destruction.
  struct ApoRegistryWorker
  {
    std::mutex mu;
    std::condition_variable cv;
    std::deque<std::function<void()>> tasks;
    std::thread thread;
    bool stopping = false;
    bool started = false;

    void StartLocked()
    {
      if (started)
        return;
      stopping = false;
      started = true;
      thread = std::thread([this]()
                           { RunLoop(); });
    }

    void RunLoop()
    {
      for (;;)
      {
        std::function<void()> task;
        {
          std::unique_lock<std::mutex> lock(mu);
          cv.wait(lock, [this]()
                  { return stopping || !tasks.empty(); });
          if (stopping && tasks.empty())
            return;
          task = std::move(tasks.front());
          tasks.pop_front();
        }
        try
        {
          task();
        }
        catch (...)
        {
        }
      }
    }

    bool Enqueue(std::function<void()> task)
    {
      std::lock_guard<std::mutex> lock(mu);
      if (stopping)
        return false;
      StartLocked();
      tasks.push_back(std::move(task));
      cv.notify_one();
      return true;
    }

    void Shutdown()
    {
      std::thread workerToJoin;
      {
        std::lock_guard<std::mutex> lock(mu);
        if (!started)
          return;
        stopping = true;
        cv.notify_all();
        workerToJoin = std::move(thread);
        started = false;
      }
      if (workerToJoin.joinable())
        workerToJoin.join();
    }
  };

  ApoRegistryWorker g_worker;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_channel;
  std::atomic<bool> g_shuttingDown{false};

  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue> &call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result)
  {
    const auto &method = call.method_name();
    const auto *args = std::get_if<flutter::EncodableMap>(call.arguments());

    std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> shared(
        std::move(result));

    if (g_shuttingDown.load(std::memory_order_acquire))
    {
      shared->Error("ShutdownError", "APO registry channel is shutting down");
      return;
    }

    if (method == "enablePrivileges")
    {
      const bool queued = g_worker.Enqueue([shared]()
                                           {
        try
        {
          std::wstring err;
          bool ok = EnableTakeOwnershipPrivileges(&err);
          if (ok)
            shared->Success(flutter::EncodableValue(true));
          else
            shared->Error("PrivilegeError", Narrow(err));
        }
        catch (...)
        {
          shared->Error("InternalError",
                        "Unexpected exception enabling privileges");
        }
      });
      if (!queued)
        shared->Error("ShutdownError", "APO registry channel is shutting down");
      return;
    }

    if (method == "registerEndpoint" || method == "unregisterEndpoint")
    {
      if (!args)
      {
        shared->Error("ArgError", "expected map arguments");
        return;
      }
      auto it = args->find(flutter::EncodableValue("endpointId"));
      if (it == args->end() ||
          !std::holds_alternative<std::string>(it->second))
      {
        shared->Error("ArgError", "missing endpointId");
        return;
      }
      std::string endpointIdNarrow = std::get<std::string>(it->second);
      std::wstring endpointId = Widen(endpointIdNarrow);
      if (!IsValidEndpointId(endpointId))
      {
        shared->Error("ArgError", "invalid endpointId format");
        return;
      }
      bool isRegister = (method == "registerEndpoint");
      const bool queued = g_worker.Enqueue([shared, endpointId, isRegister]()
                                           {
        try
        {
          std::wstring privErr;
          if (!EnableTakeOwnershipPrivileges(&privErr))
          {
            shared->Error("PrivilegeError", Narrow(privErr));
            return;
          }
          std::wstring err;
          bool ok = isRegister ? RegisterEndpoint(endpointId, &err)
                               : UnregisterEndpoint(endpointId, &err);
          if (ok)
            shared->Success(flutter::EncodableValue(true));
          else
            shared->Error("RegError", Narrow(err));
        }
        catch (...)
        {
          shared->Error("InternalError",
                        "Unexpected exception updating FxProperties");
        }
      });
      if (!queued)
        shared->Error("ShutdownError", "APO registry channel is shutting down");
      return;
    }

    shared->NotImplemented();
  }

}

void RegisterApoRegistryChannel(flutter::BinaryMessenger *messenger)
{
  g_shuttingDown.store(false, std::memory_order_release);
  {
    std::lock_guard<std::mutex> lock(g_worker.mu);
    g_worker.stopping = false;
  }
  g_channel = std::make_unique<
      flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "v4w/apo_registry",
      &flutter::StandardMethodCodec::GetInstance());
  g_channel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue> &call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
             result)
      {
        HandleMethodCall(call, std::move(result));
      });
}

void ShutdownApoRegistryChannel()
{
  g_shuttingDown.store(true, std::memory_order_release);
  if (g_channel)
  {
    g_channel->SetMethodCallHandler(nullptr);
  }
  g_worker.Shutdown();
  g_channel.reset();
}
