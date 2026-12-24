#include "studio_native.h"

#include <audioclient.h>
#include <audiopolicy.h>
#include <avrt.h>
#include <knownfolders.h>
#include <ks.h>
#include <ksmedia.h>
#include <mmdeviceapi.h>
#include <shellapi.h>
#include <shlobj.h>

#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <cwctype>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>
#include <unordered_set>
#include <vector>

#include "target_curve_decoder.h"

namespace {

constexpr UINT kMsgNativeUiDrain = WM_APP + 0x43;

// Safe RIFF limit (~3.99 GB) preventing uint32_t overflow at high sample rates.
constexpr uint64_t kMaxWavDataBytes = 0xFFFFFF00ULL - 128ULL;

// Local constexpr GUIDs avoiding ksguid.lib linkage coupling across SDK versions.
constexpr GUID kGuidSubformatPcm = {
    0x00000001, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};
constexpr GUID kGuidSubformatIeeeFloat = {
    0x00000003, 0x0000, 0x0010, {0x80, 0x00, 0x00, 0xaa, 0x00, 0x38, 0x9b, 0x71}};

HWND g_mainHwnd = nullptr;
std::atomic<bool> g_shuttingDown{false};

std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_hotkeyChannel;
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_sessionChannel;
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_recorderChannel;
std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> g_targetCurveChannel;

std::unordered_set<int> g_registeredHotkeyIds;

std::mutex g_uiQueueMutex;
std::deque<std::function<void()>> g_uiQueue;

void PostToUiThread(std::function<void()> fn, bool allowDuringShutdown = false) {
  if (!allowDuringShutdown && g_shuttingDown.load(std::memory_order_acquire)) return;
  HWND target = g_mainHwnd;
  if (!target && !allowDuringShutdown) return;
  {
    std::lock_guard<std::mutex> lock(g_uiQueueMutex);
    if (!allowDuringShutdown && g_shuttingDown.load(std::memory_order_acquire)) return;
    g_uiQueue.push_back(std::move(fn));
  }
  if (target && !g_shuttingDown.load(std::memory_order_acquire)) {
    PostMessageW(target, kMsgNativeUiDrain, 0, 0);
  }
}

std::string WideToUtf8(const std::wstring& w) {
  if (w.empty()) return {};
  const int len = WideCharToMultiByte(
      CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr, nullptr);
  if (len <= 0) return {};
  std::string out(static_cast<size_t>(len), '\0');
  WideCharToMultiByte(
      CP_UTF8, 0, w.data(), static_cast<int>(w.size()), out.data(), len, nullptr, nullptr);
  return out;
}

std::wstring Utf8ToWide(const std::string& s) {
  if (s.empty()) return {};
  const int len = MultiByteToWideChar(
      CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  if (len <= 0) return {};
  std::wstring out(static_cast<size_t>(len), L'\0');
  MultiByteToWideChar(
      CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), len);
  return out;
}

std::string ExeNameFromPid(DWORD pid) {
  if (pid == 0) return "System Sounds";
  HANDLE hProc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!hProc) return "";
  wchar_t pathBuf[MAX_PATH * 2] = {};
  DWORD size = static_cast<DWORD>(std::size(pathBuf));
  std::string result;
  if (QueryFullProcessImageNameW(hProc, 0, pathBuf, &size) && size > 0) {
    std::wstring full(pathBuf, size);
    const size_t slash = full.find_last_of(L"\\/");
    std::wstring base = (slash != std::wstring::npos) ? full.substr(slash + 1) : full;
    result = WideToUtf8(base);
  }
  CloseHandle(hProc);
  return result;
}

flutter::EncodableList QueryActiveAudioApps() {
  flutter::EncodableList list;
  HRESULT hrInit = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  const bool needUninit = SUCCEEDED(hrInit);

  IMMDeviceEnumerator* enumerator = nullptr;
  HRESULT hr = CoCreateInstance(
      __uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
      __uuidof(IMMDeviceEnumerator), reinterpret_cast<void**>(&enumerator));
  if (SUCCEEDED(hr) && enumerator) {
    IMMDevice* device = nullptr;
    if (SUCCEEDED(enumerator->GetDefaultAudioEndpoint(eRender, eMultimedia, &device)) && device) {
      IAudioSessionManager2* mgr = nullptr;
      if (SUCCEEDED(device->Activate(
              __uuidof(IAudioSessionManager2), CLSCTX_ALL, nullptr,
              reinterpret_cast<void**>(&mgr))) && mgr) {
        IAudioSessionEnumerator* sessEnum = nullptr;
        if (SUCCEEDED(mgr->GetSessionEnumerator(&sessEnum)) && sessEnum) {
          int count = 0;
          sessEnum->GetCount(&count);
          std::unordered_set<std::string> seen;
          for (int i = 0; i < count; ++i) {
            IAudioSessionControl* ctrl = nullptr;
            if (FAILED(sessEnum->GetSession(i, &ctrl)) || !ctrl) continue;
            AudioSessionState state = AudioSessionStateInactive;
            ctrl->GetState(&state);
            IAudioSessionControl2* ctrl2 = nullptr;
            if (SUCCEEDED(ctrl->QueryInterface(
                    __uuidof(IAudioSessionControl2),
                    reinterpret_cast<void**>(&ctrl2))) && ctrl2) {
              DWORD pid = 0;
              if (SUCCEEDED(ctrl2->GetProcessId(&pid)) && pid != 0) {
                std::string exe = ExeNameFromPid(pid);
                if (!exe.empty()) {
                  std::string key = exe + (state == AudioSessionStateActive ? "|1" : "|0");
                  if (seen.insert(key).second) {
                    flutter::EncodableMap entry;
                    entry[flutter::EncodableValue("exe")] = flutter::EncodableValue(exe);
                    entry[flutter::EncodableValue("pid")] =
                        flutter::EncodableValue(static_cast<int>(pid));
                    entry[flutter::EncodableValue("active")] =
                        flutter::EncodableValue(state == AudioSessionStateActive);
                    list.push_back(flutter::EncodableValue(entry));
                  }
                }
              }
              ctrl2->Release();
            }
            ctrl->Release();
          }
          sessEnum->Release();
        }
        mgr->Release();
      }
      device->Release();
    }
    enumerator->Release();
  }

  if (needUninit) {
    CoUninitialize();
  }
  return list;
}

struct LoopbackRecorder {
  std::mutex apiMutex;
  std::mutex stateMutex;
  std::thread thread;
  HANDLE stopEvent = nullptr;
  std::atomic<bool> starting{false};
  std::atomic<bool> recording{false};
  std::atomic<int64_t> startTickMs{0};
  std::atomic<uint64_t> dataBytesWritten{0};
  std::atomic<int> sampleRate{0};
  std::atomic<int> channels{0};
  std::string activePath;
  std::string lastError;
  double lastDurationSec = 0.0;
};

LoopbackRecorder g_recorder;

std::wstring GetDefaultRecordingsDirWide() {
  PWSTR musicPath = nullptr;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_Music, 0, nullptr, &musicPath)) && musicPath) {
    std::wstring res = std::wstring(musicPath) + L"\\ViPER4Windows Recordings";
    CoTaskMemFree(musicPath);
    return res;
  }
  wchar_t appData[MAX_PATH] = {};
  if (SUCCEEDED(SHGetFolderPathW(nullptr, CSIDL_APPDATA, nullptr, 0, appData))) {
    return std::wstring(appData) + L"\\ViPER4Windows\\Recordings";
  }
  return L"C:\\ViPER4Windows Recordings";
}

bool IsSafeLocalPath(const std::wstring& path) {
  if (path.size() < 3 || path.size() > 32000) return false;
  // Require explicit drive root ("X:\...") — reject UNC ("\\server"), device paths ("\\.\"), relative paths.
  const wchar_t drive = path[0];
  if (!((drive >= L'A' && drive <= L'Z') || (drive >= L'a' && drive <= L'z'))) return false;
  if (path[1] != L':' || (path[2] != L'\\' && path[2] != L'/')) return false;
  for (size_t i = 0; i < path.size(); ++i) {
    const wchar_t ch = path[i];
    if (ch == L'"' || ch < 0x20 || ch == L'|' || ch == L'<' || ch == L'>' || ch == L'*' || ch == L'?') {
      return false;
    }
    // Reject NTFS Alternate Data Streams (any colon after drive letter).
    if (ch == L':' && i != 1) {
      return false;
    }
  }
  // Reject ".." path traversal segments.
  size_t pos = 0;
  while (pos < path.size()) {
    size_t next = path.find_first_of(L"\\/", pos);
    const size_t segLen = (next == std::wstring::npos) ? (path.size() - pos) : (next - pos);
    if (segLen == 2 && path[pos] == L'.' && path[pos + 1] == L'.') return false;
    if (next == std::wstring::npos) break;
    pos = next + 1;
  }
  return true;
}

std::wstring NormalizePathForCompare(const std::wstring& path) {
  std::wstring norm;
  norm.reserve(path.size());
  for (wchar_t ch : path) {
    wchar_t c = (ch == L'/') ? L'\\' : static_cast<wchar_t>(std::towlower(ch));
    if (c == L'\\' && !norm.empty() && norm.back() == L'\\') continue;
    norm.push_back(c);
  }
  while (norm.size() > 3 && norm.back() == L'\\') {
    norm.pop_back();
  }
  return norm;
}

bool IsProtectedSystemPath(const std::wstring& path) {
  const std::wstring norm = NormalizePathForCompare(path);
  static const wchar_t* const kEnvRoots[] = {
      L"SystemRoot", L"WINDIR", L"ProgramFiles", L"ProgramFiles(x86)",
      L"ProgramW6432", L"ProgramData",
  };
  for (const wchar_t* varName : kEnvRoots) {
    wchar_t buf[MAX_PATH * 2] = {};
    const DWORD len = GetEnvironmentVariableW(varName, buf, static_cast<DWORD>(std::size(buf)));
    if (len == 0 || len >= std::size(buf)) continue;
    const std::wstring root = NormalizePathForCompare(std::wstring(buf, len));
    if (root.size() < 3) continue;
    if (norm == root) return true;
    if (norm.size() > root.size() &&
        norm.compare(0, root.size(), root) == 0 &&
        norm[root.size()] == L'\\') {
      return true;
    }
  }
  return false;
}

bool HasReparsePointInExistingPath(const std::wstring& path) {
  DWORD attrs = GetFileAttributesW(path.c_str());
  if (attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
    return true;
  }
  size_t pos = 3;
  while (pos < path.size()) {
    size_t sep = path.find_first_of(L"\\/", pos);
    std::wstring prefix = (sep == std::wstring::npos) ? path : path.substr(0, sep);
    DWORD pAttrs = GetFileAttributesW(prefix.c_str());
    if (pAttrs != INVALID_FILE_ATTRIBUTES && (pAttrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
      return true;
    }
    if (sep == std::wstring::npos) break;
    pos = sep + 1;
  }
  return false;
}

bool EnsureDirectoryTree(const std::wstring& dir) {
  if (dir.empty() || !IsSafeLocalPath(dir) || IsProtectedSystemPath(dir) ||
      HasReparsePointInExistingPath(dir)) {
    return false;
  }
  const int res = SHCreateDirectoryExW(nullptr, dir.c_str(), nullptr);
  return res == ERROR_SUCCESS || res == ERROR_ALREADY_EXISTS || res == ERROR_FILE_EXISTS;
}

bool WriteAll(HANDLE hFile, const void* data, DWORD size) {
  const uint8_t* ptr = static_cast<const uint8_t*>(data);
  DWORD remaining = size;
  while (remaining > 0) {
    DWORD written = 0;
    if (!WriteFile(hFile, ptr, remaining, &written, nullptr) || written == 0) {
      return false;
    }
    ptr += written;
    remaining -= written;
  }
  return true;
}

// Writes 24-bit PCM WAV header (WAVE_FORMAT_PCM for 1-2 ch, WAVE_FORMAT_EXTENSIBLE for >2 ch)
// and outputs the exact byte offset of the `data` chunk size field.
bool WriteWavHeader24(HANDLE hFile,
                      uint32_t sampleRate,
                      uint16_t channels,
                      uint32_t channelMask,
                      uint64_t& outDataSizeOffset,
                      uint64_t& outHeaderBytes) {
  constexpr uint16_t kBitsPerSample = 24;
  constexpr uint16_t kBytesPerSample = 3;
  const uint16_t blockAlign = static_cast<uint16_t>(channels * kBytesPerSample);
  const uint32_t byteRate = sampleRate * static_cast<uint32_t>(blockAlign);

  std::vector<uint8_t> hdr;
  hdr.reserve(80);
  auto pushU16 = [&](uint16_t v) {
    hdr.push_back(static_cast<uint8_t>(v & 0xFF));
    hdr.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
  };
  auto pushU32 = [&](uint32_t v) {
    hdr.push_back(static_cast<uint8_t>(v & 0xFF));
    hdr.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
    hdr.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
    hdr.push_back(static_cast<uint8_t>((v >> 24) & 0xFF));
  };
  auto pushFourCC = [&](const char cc[4]) {
    for (int i = 0; i < 4; ++i) hdr.push_back(static_cast<uint8_t>(cc[i]));
  };

  pushFourCC("RIFF");
  pushU32(0);  // Placeholder RIFF size (offset 4)
  pushFourCC("WAVE");

  if (channels <= 2) {
    pushFourCC("fmt ");
    pushU32(16);
    pushU16(WAVE_FORMAT_PCM);
    pushU16(channels);
    pushU32(sampleRate);
    pushU32(byteRate);
    pushU16(blockAlign);
    pushU16(kBitsPerSample);
  } else {
    pushFourCC("fmt ");
    pushU32(40);
    pushU16(WAVE_FORMAT_EXTENSIBLE);
    pushU16(channels);
    pushU32(sampleRate);
    pushU32(byteRate);
    pushU16(blockAlign);
    pushU16(kBitsPerSample);
    pushU16(22);  // cbSize
    pushU16(kBitsPerSample);  // wValidBitsPerSample
    pushU32(channelMask);
    const uint8_t* guidBytes = reinterpret_cast<const uint8_t*>(&kGuidSubformatPcm);
    hdr.insert(hdr.end(), guidBytes, guidBytes + sizeof(GUID));
  }

  pushFourCC("data");
  outDataSizeOffset = hdr.size();
  pushU32(0);  // Placeholder data size
  outHeaderBytes = hdr.size();

  return WriteAll(hFile, hdr.data(), static_cast<DWORD>(hdr.size()));
}

void FinalizeWavHeader(HANDLE hFile,
                       uint64_t dataSizeOffset,
                       uint64_t headerBytes,
                       uint64_t dataBytes) {
  if (hFile == INVALID_HANDLE_VALUE) return;
  const uint32_t clampedData =
      static_cast<uint32_t>(std::min<uint64_t>(dataBytes, kMaxWavDataBytes));
  const uint32_t riffSize =
      static_cast<uint32_t>(std::min<uint64_t>((headerBytes - 8ULL) + clampedData, 0xFFFFFFFFULL));

  LARGE_INTEGER pos{};
  pos.QuadPart = 4;
  if (SetFilePointerEx(hFile, pos, nullptr, FILE_BEGIN)) {
    WriteAll(hFile, &riffSize, sizeof(riffSize));
  }
  pos.QuadPart = static_cast<LONGLONG>(dataSizeOffset);
  if (SetFilePointerEx(hFile, pos, nullptr, FILE_BEGIN)) {
    WriteAll(hFile, &clampedData, sizeof(clampedData));
  }
  FlushFileBuffers(hFile);
}

inline void AppendPcm24FromFloat(std::vector<uint8_t>& dst, float s) {
  if (!std::isfinite(s)) s = 0.0f;
  const float clamped = std::clamp(s, -1.0f, 1.0f);
  int32_t v = static_cast<int32_t>(std::lrintf(clamped * 8388607.0f));
  v = std::clamp<int32_t>(v, -8388608, 8388607);
  dst.push_back(static_cast<uint8_t>(v & 0xFF));
  dst.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
  dst.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
}

void RunLoopbackCaptureThread(
    std::wstring outputPathW,
    std::string outputPathUtf8,
    HANDLE stopEvent,
    std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>> startResult) {
  HRESULT hrInit = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
  const bool needUninit = SUCCEEDED(hrInit);
  DWORD avrtIdx = 0;
  HANDLE hAvrt = AvSetMmThreadCharacteristicsW(L"Audio", &avrtIdx);

  IMMDeviceEnumerator* enumerator = nullptr;
  IMMDevice* device = nullptr;
  IAudioClient* captureClientAudio = nullptr;
  IAudioCaptureClient* captureClient = nullptr;
  IAudioClient* silenceRenderClientAudio = nullptr;
  IAudioRenderClient* silenceRenderClient = nullptr;
  WAVEFORMATEX* pwfx = nullptr;
  HANDLE hFile = INVALID_HANDLE_VALUE;

  uint64_t dataSizeOffset = 40;
  uint64_t headerBytes = 44;
  uint64_t totalDataBytes = 0;
  uint32_t sr = 48000;
  uint16_t ch = 2;
  std::string stopReason;
  bool started = false;
  bool unexpectedStop = false;
  bool writeFailed = false;

  do {
    HRESULT hr = CoCreateInstance(
        __uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
        __uuidof(IMMDeviceEnumerator), reinterpret_cast<void**>(&enumerator));
    if (FAILED(hr) || !enumerator) {
      stopReason = "Failed to initialize MMDeviceEnumerator";
      unexpectedStop = true;
      break;
    }

    hr = enumerator->GetDefaultAudioEndpoint(eRender, eMultimedia, &device);
    if (FAILED(hr) || !device) {
      stopReason = "No default audio playback endpoint found";
      unexpectedStop = true;
      break;
    }

    hr = device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                          reinterpret_cast<void**>(&captureClientAudio));
    if (FAILED(hr) || !captureClientAudio) {
      stopReason = "Failed to activate WASAPI loopback client";
      unexpectedStop = true;
      break;
    }

    hr = captureClientAudio->GetMixFormat(&pwfx);
    if (FAILED(hr) || !pwfx || pwfx->nChannels == 0 || pwfx->nSamplesPerSec == 0) {
      stopReason = "Failed to query endpoint mix format";
      unexpectedStop = true;
      break;
    }

    sr = pwfx->nSamplesPerSec;
    ch = pwfx->nChannels;
    uint32_t channelMask = 0;
    bool isFloat = (pwfx->wFormatTag == WAVE_FORMAT_IEEE_FLOAT);
    bool isPcm16 = (pwfx->wFormatTag == WAVE_FORMAT_PCM && pwfx->wBitsPerSample == 16);
    bool isPcm24 = (pwfx->wFormatTag == WAVE_FORMAT_PCM && pwfx->wBitsPerSample == 24);
    bool isPcm32 = (pwfx->wFormatTag == WAVE_FORMAT_PCM && pwfx->wBitsPerSample == 32);
    if (pwfx->wFormatTag == WAVE_FORMAT_EXTENSIBLE && pwfx->cbSize >= 22) {
      const auto* ext = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(pwfx);
      channelMask = ext->dwChannelMask;
      isFloat = IsEqualGUID(ext->SubFormat, kGuidSubformatIeeeFloat) != 0;
      const bool isPcm = IsEqualGUID(ext->SubFormat, kGuidSubformatPcm) != 0;
      isPcm16 = isPcm && pwfx->wBitsPerSample == 16;
      isPcm24 = isPcm && pwfx->wBitsPerSample == 24;
      isPcm32 = isPcm && pwfx->wBitsPerSample == 32;
    }
    if (!isFloat && !isPcm16 && !isPcm24 && !isPcm32) {
      stopReason = "Unsupported WASAPI mix format";
      unexpectedStop = true;
      break;
    }

    // Companion silent shared-mode render client keeps the WASAPI loopback
    // clock ticking smoothly even during digital silence (OBS/Chromium pattern).
    if (SUCCEEDED(device->Activate(__uuidof(IAudioClient), CLSCTX_ALL, nullptr,
                                   reinterpret_cast<void**>(&silenceRenderClientAudio))) &&
        silenceRenderClientAudio) {
      const REFERENCE_TIME renderDur = 1000000;  // 100 ms
      if (SUCCEEDED(silenceRenderClientAudio->Initialize(
              AUDCLNT_SHAREMODE_SHARED, 0, renderDur, 0, pwfx, nullptr))) {
        UINT32 renderFrames = 0;
        if (SUCCEEDED(silenceRenderClientAudio->GetBufferSize(&renderFrames)) &&
            SUCCEEDED(silenceRenderClientAudio->GetService(
                __uuidof(IAudioRenderClient),
                reinterpret_cast<void**>(&silenceRenderClient))) &&
            silenceRenderClient && renderFrames > 0) {
          BYTE* pSilent = nullptr;
          if (SUCCEEDED(silenceRenderClient->GetBuffer(renderFrames, &pSilent))) {
            silenceRenderClient->ReleaseBuffer(renderFrames, AUDCLNT_BUFFERFLAGS_SILENT);
          }
          silenceRenderClientAudio->Start();
        }
      }
    }

    const REFERENCE_TIME captureDur = 2000000;  // 200 ms safety buffer
    hr = captureClientAudio->Initialize(
        AUDCLNT_SHAREMODE_SHARED, AUDCLNT_STREAMFLAGS_LOOPBACK,
        captureDur, 0, pwfx, nullptr);
    if (FAILED(hr)) {
      stopReason = "WASAPI loopback Initialize failed";
      unexpectedStop = true;
      break;
    }

    hr = captureClientAudio->GetService(
        __uuidof(IAudioCaptureClient), reinterpret_cast<void**>(&captureClient));
    if (FAILED(hr) || !captureClient) {
      stopReason = "Failed to acquire IAudioCaptureClient";
      unexpectedStop = true;
      break;
    }

    hFile = CreateFileW(outputPathW.c_str(), GENERIC_WRITE, FILE_SHARE_READ,
                        nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (hFile == INVALID_HANDLE_VALUE) {
      stopReason = "Unable to open output WAV file for writing";
      unexpectedStop = true;
      break;
    }

    if (!WriteWavHeader24(hFile, sr, ch, channelMask, dataSizeOffset, headerBytes)) {
      stopReason = "Failed to write WAV header";
      unexpectedStop = true;
      break;
    }

    hr = captureClientAudio->Start();
    if (FAILED(hr)) {
      stopReason = "Failed to start WASAPI loopback stream";
      unexpectedStop = true;
      break;
    }

    g_recorder.sampleRate.store(static_cast<int>(sr), std::memory_order_relaxed);
    g_recorder.channels.store(static_cast<int>(ch), std::memory_order_relaxed);
    g_recorder.recording.store(true, std::memory_order_release);
    g_recorder.starting.store(false, std::memory_order_release);
    started = true;

    if (startResult) {
      auto resPtr = std::move(startResult);
      PostToUiThread(
          [resPtr, outputPathUtf8, sr, ch]() {
            flutter::EncodableMap okMap;
            okMap[flutter::EncodableValue("ok")] = flutter::EncodableValue(true);
            okMap[flutter::EncodableValue("path")] = flutter::EncodableValue(outputPathUtf8);
            okMap[flutter::EncodableValue("sampleRate")] =
                flutter::EncodableValue(static_cast<int>(sr));
            okMap[flutter::EncodableValue("channels")] =
                flutter::EncodableValue(static_cast<int>(ch));
            resPtr->Success(flutter::EncodableValue(okMap));
          },
          /*allowDuringShutdown=*/true);
    }

    constexpr size_t kFlushThreshold = 65536;
    std::vector<uint8_t> stageBuf;
    stageBuf.reserve(kFlushThreshold * 2);

    while (WaitForSingleObject(stopEvent, 10) == WAIT_TIMEOUT) {
      UINT32 packetFrames = 0;
      hr = captureClient->GetNextPacketSize(&packetFrames);
      if (FAILED(hr)) {
        stopReason = (hr == AUDCLNT_E_DEVICE_INVALIDATED ||
                      hr == AUDCLNT_E_SERVICE_NOT_RUNNING)
                         ? "Audio endpoint changed or restarted"
                         : "WASAPI capture stream interrupted";
        unexpectedStop = true;
        break;
      }

      while (packetFrames > 0) {
        BYTE* pData = nullptr;
        UINT32 numFrames = 0;
        DWORD flags = 0;
        hr = captureClient->GetBuffer(&pData, &numFrames, &flags, nullptr, nullptr);
        if (FAILED(hr)) {
          stopReason = "Audio capture buffer error";
          unexpectedStop = true;
          break;
        }

        const uint64_t packetOutBytes =
            static_cast<uint64_t>(numFrames) * static_cast<uint64_t>(ch) * 3ULL;
        if (totalDataBytes + stageBuf.size() + packetOutBytes > kMaxWavDataBytes) {
          captureClient->ReleaseBuffer(numFrames);
          stopReason = "Reached 4 GB WAV limit (auto-saved cleanly)";
          unexpectedStop = true;
          break;
        }

        const bool silent = (flags & AUDCLNT_BUFFERFLAGS_SILENT) != 0 || pData == nullptr;
        if (silent) {
          stageBuf.insert(stageBuf.end(), static_cast<size_t>(packetOutBytes), 0);
        } else if (isFloat) {
          const float* samples = reinterpret_cast<const float*>(pData);
          const size_t totalSamples =
              static_cast<size_t>(numFrames) * static_cast<size_t>(ch);
          for (size_t i = 0; i < totalSamples; ++i) {
            AppendPcm24FromFloat(stageBuf, samples[i]);
          }
        } else if (isPcm16) {
          const int16_t* samples = reinterpret_cast<const int16_t*>(pData);
          const size_t totalSamples =
              static_cast<size_t>(numFrames) * static_cast<size_t>(ch);
          for (size_t i = 0; i < totalSamples; ++i) {
            const uint32_t v =
                static_cast<uint32_t>(static_cast<int32_t>(samples[i])) << 8;
            stageBuf.push_back(static_cast<uint8_t>(v & 0xFF));
            stageBuf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
            stageBuf.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
          }
        } else if (isPcm24) {
          const uint8_t* raw = reinterpret_cast<const uint8_t*>(pData);
          stageBuf.insert(stageBuf.end(), raw, raw + static_cast<size_t>(packetOutBytes));
        } else if (isPcm32) {
          const int32_t* samples = reinterpret_cast<const int32_t*>(pData);
          const size_t totalSamples =
              static_cast<size_t>(numFrames) * static_cast<size_t>(ch);
          for (size_t i = 0; i < totalSamples; ++i) {
            const int32_t v = samples[i] >> 8;
            stageBuf.push_back(static_cast<uint8_t>(v & 0xFF));
            stageBuf.push_back(static_cast<uint8_t>((v >> 8) & 0xFF));
            stageBuf.push_back(static_cast<uint8_t>((v >> 16) & 0xFF));
          }
        }

        captureClient->ReleaseBuffer(numFrames);

        if (stageBuf.size() >= kFlushThreshold) {
          if (!WriteAll(hFile, stageBuf.data(), static_cast<DWORD>(stageBuf.size()))) {
            stopReason = "Disk write failed (out of space)";
            writeFailed = true;
            unexpectedStop = true;
            break;
          }
          totalDataBytes += stageBuf.size();
          stageBuf.clear();
          g_recorder.dataBytesWritten.store(totalDataBytes, std::memory_order_relaxed);
        }

        hr = captureClient->GetNextPacketSize(&packetFrames);
        if (FAILED(hr)) {
          stopReason = "Audio endpoint invalidated";
          unexpectedStop = true;
          break;
        }
      }
      if (unexpectedStop) break;
    }

    if (!writeFailed && !stageBuf.empty() && hFile != INVALID_HANDLE_VALUE) {
      if (WriteAll(hFile, stageBuf.data(), static_cast<DWORD>(stageBuf.size()))) {
        totalDataBytes += stageBuf.size();
        g_recorder.dataBytesWritten.store(totalDataBytes, std::memory_order_relaxed);
      }
      stageBuf.clear();
    }
  } while (false);

  if (captureClientAudio) captureClientAudio->Stop();
  if (silenceRenderClientAudio) silenceRenderClientAudio->Stop();
  if (hFile != INVALID_HANDLE_VALUE) {
    FinalizeWavHeader(hFile, dataSizeOffset, headerBytes, totalDataBytes);
    CloseHandle(hFile);
  }
  if (pwfx) CoTaskMemFree(pwfx);
  if (captureClient) captureClient->Release();
  if (captureClientAudio) captureClientAudio->Release();
  if (silenceRenderClient) silenceRenderClient->Release();
  if (silenceRenderClientAudio) silenceRenderClientAudio->Release();
  if (device) device->Release();
  if (enumerator) enumerator->Release();
  if (hAvrt) AvRevertMmThreadCharacteristics(hAvrt);
  if (needUninit) CoUninitialize();

  const double bytesPerSec =
      static_cast<double>(sr) * static_cast<double>(ch) * 3.0;
  const double durSec =
      bytesPerSec > 0.0 ? static_cast<double>(totalDataBytes) / bytesPerSec : 0.0;
  {
    std::lock_guard<std::mutex> stLock(g_recorder.stateMutex);
    g_recorder.lastDurationSec = durSec;
    if (!stopReason.empty()) {
      g_recorder.lastError = stopReason;
    }
  }
  g_recorder.dataBytesWritten.store(totalDataBytes, std::memory_order_relaxed);
  g_recorder.starting.store(false, std::memory_order_release);
  g_recorder.recording.store(false, std::memory_order_release);

  if (!started && startResult) {
    auto resPtr = std::move(startResult);
    PostToUiThread(
        [resPtr, stopReason]() {
          flutter::EncodableMap errMap;
          errMap[flutter::EncodableValue("ok")] = flutter::EncodableValue(false);
          errMap[flutter::EncodableValue("error")] =
              flutter::EncodableValue(stopReason.empty() ? "Audio capture failed to start" : stopReason);
          resPtr->Success(flutter::EncodableValue(errMap));
        },
        /*allowDuringShutdown=*/true);
    return;
  }

  const bool userRequestedStop =
      (stopEvent != nullptr && WaitForSingleObject(stopEvent, 0) == WAIT_OBJECT_0);
  if (started && unexpectedStop && !userRequestedStop) {
    PostToUiThread([outputPathUtf8, durSec, totalDataBytes, sr, ch, stopReason]() {
      if (!g_recorderChannel || g_shuttingDown.load(std::memory_order_acquire)) return;
      flutter::EncodableMap payload;
      payload[flutter::EncodableValue("path")] = flutter::EncodableValue(outputPathUtf8);
      payload[flutter::EncodableValue("durationSec")] = flutter::EncodableValue(durSec);
      payload[flutter::EncodableValue("bytes")] =
          flutter::EncodableValue(static_cast<int64_t>(totalDataBytes));
      payload[flutter::EncodableValue("sampleRate")] =
          flutter::EncodableValue(static_cast<int>(sr));
      payload[flutter::EncodableValue("channels")] =
          flutter::EncodableValue(static_cast<int>(ch));
      payload[flutter::EncodableValue("error")] = flutter::EncodableValue(stopReason);
      g_recorderChannel->InvokeMethod(
          "onRecordingStopped",
          std::make_unique<flutter::EncodableValue>(payload));
    });
  }
}

void StopRecorderInternal() {
  std::lock_guard<std::mutex> lock(g_recorder.apiMutex);
  if (g_recorder.stopEvent) {
    SetEvent(g_recorder.stopEvent);
  }
  if (g_recorder.thread.joinable()) {
    g_recorder.thread.join();
  }
  if (g_recorder.stopEvent) {
    CloseHandle(g_recorder.stopEvent);
    g_recorder.stopEvent = nullptr;
  }
  g_recorder.recording.store(false, std::memory_order_release);
}

std::mutex g_decodeMutex;
std::thread g_decodeThread;
std::atomic<bool> g_decodeCancel{false};

void JoinDecodeThread() {
  g_decodeCancel.store(true, std::memory_order_release);
  std::thread toJoin;
  {
    std::lock_guard<std::mutex> lock(g_decodeMutex);
    if (g_decodeThread.joinable()) {
      toJoin = std::move(g_decodeThread);
    }
  }
  if (toJoin.joinable()) {
    toJoin.join();
  }
  g_decodeCancel.store(false, std::memory_order_release);
}

}  // namespace

void RegisterStudioNativeChannels(flutter::BinaryMessenger* messenger, HWND hwnd) {
  g_shuttingDown.store(false, std::memory_order_release);
  g_mainHwnd = hwnd;

  g_hotkeyChannel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "v4w/hotkeys", &flutter::StandardMethodCodec::GetInstance());
  g_hotkeyChannel->SetMethodCallHandler(
      [hwnd](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "register") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (!args) {
            result->Error("BAD_ARGS", "Expected map");
            return;
          }
          auto getInt = [&](const char* key) -> int {
            auto it = args->find(flutter::EncodableValue(key));
            if (it == args->end()) return 0;
            if (const auto* p = std::get_if<int>(&it->second)) return *p;
            if (const auto* p64 = std::get_if<int64_t>(&it->second)) return static_cast<int>(*p64);
            return 0;
          };
          const int id = getInt("id");
          const UINT mods = static_cast<UINT>(getInt("modifiers")) | MOD_NOREPEAT;
          const UINT vk = static_cast<UINT>(getInt("vk"));
          UnregisterHotKey(hwnd, id);
          const BOOL ok = RegisterHotKey(hwnd, id, mods, vk);
          if (ok) {
            g_registeredHotkeyIds.insert(id);
          }
          result->Success(flutter::EncodableValue(ok != FALSE));
        } else if (call.method_name() == "unregisterAll") {
          UnregisterAllStudioHotkeys(hwnd);
          result->Success(flutter::EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });

  g_sessionChannel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "v4w/audio_sessions", &flutter::StandardMethodCodec::GetInstance());
  g_sessionChannel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "listSessions") {
          result->Success(flutter::EncodableValue(QueryActiveAudioApps()));
        } else {
          result->NotImplemented();
        }
      });

  g_recorderChannel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "v4w/recorder", &flutter::StandardMethodCodec::GetInstance());
  g_recorderChannel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "getDefaultRecordingsFolder") {
          result->Success(flutter::EncodableValue(WideToUtf8(GetDefaultRecordingsDirWide())));
        } else if (call.method_name() == "openFolder") {
          const auto* args = std::get_if<flutter::EncodableMap>(call.arguments());
          if (!args) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          std::string pathStr;
          bool selectFile = false;
          auto pIt = args->find(flutter::EncodableValue("path"));
          if (pIt != args->end()) {
            if (const auto* s = std::get_if<std::string>(&pIt->second)) pathStr = *s;
          }
          auto sIt = args->find(flutter::EncodableValue("selectFile"));
          if (sIt != args->end()) {
            if (const auto* b = std::get_if<bool>(&sIt->second)) selectFile = *b;
          }
          if (pathStr.empty()) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          const std::wstring wPath = Utf8ToWide(pathStr);
          if (!IsSafeLocalPath(wPath) || HasReparsePointInExistingPath(wPath)) {
            result->Success(flutter::EncodableValue(false));
            return;
          }
          bool opened = false;
          if (selectFile) {
            // Use native Shell PIDL API instead of building an explorer.exe command line.
            PIDLIST_ABSOLUTE pidl = nullptr;
            if (SUCCEEDED(SHParseDisplayName(wPath.c_str(), nullptr, &pidl, 0, nullptr)) && pidl) {
              opened = SUCCEEDED(SHOpenFolderAndSelectItems(pidl, 0, nullptr, 0));
              CoTaskMemFree(pidl);
            }
          } else {
            if (!EnsureDirectoryTree(wPath)) {
              result->Success(flutter::EncodableValue(false));
              return;
            }
            const DWORD attrs = GetFileAttributesW(wPath.c_str());
            if (attrs == INVALID_FILE_ATTRIBUTES || (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0 ||
                (attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
              result->Success(flutter::EncodableValue(false));
              return;
            }
            HINSTANCE rc = ShellExecuteW(nullptr, L"explore", wPath.c_str(), nullptr, nullptr, SW_SHOWNORMAL);
            opened = reinterpret_cast<INT_PTR>(rc) > 32;
          }
          result->Success(flutter::EncodableValue(opened));
        } else if (call.method_name() == "startRecording") {
          std::lock_guard<std::mutex> lock(g_recorder.apiMutex);
          if (g_recorder.starting.load(std::memory_order_acquire) ||
              g_recorder.recording.load(std::memory_order_acquire)) {
            result->Error("ALREADY_RECORDING", "Recording is already in progress");
            return;
          }
          // Cleanly join any previously finished thread handle
          if (g_recorder.thread.joinable()) {
            g_recorder.thread.join();
          }
          if (g_recorder.stopEvent) {
            CloseHandle(g_recorder.stopEvent);
            g_recorder.stopEvent = nullptr;
          }

          std::string outPathUtf8;
          if (const auto* args = std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = args->find(flutter::EncodableValue("outputPath"));
            if (it != args->end()) {
              if (const auto* s = std::get_if<std::string>(&it->second)) outPathUtf8 = *s;
            }
          }
          if (outPathUtf8.empty()) {
            result->Error("BAD_ARGS", "Missing outputPath");
            return;
          }
          const std::wstring outPathW = Utf8ToWide(outPathUtf8);
          auto endsWithWav = [](const std::wstring& s) {
            if (s.size() < 5) return false;
            std::wstring tail = s.substr(s.size() - 4);
            for (wchar_t& c : tail) c = static_cast<wchar_t>(std::towlower(c));
            return tail == L".wav";
          };
          if (!IsSafeLocalPath(outPathW) || !endsWithWav(outPathW) ||
              IsProtectedSystemPath(outPathW) ||
              HasReparsePointInExistingPath(outPathW)) {
            result->Error("BAD_ARGS", "Invalid or unsafe WAV outputPath");
            return;
          }
          const size_t slash = outPathW.find_last_of(L"\\/");
          if (slash != std::wstring::npos && !EnsureDirectoryTree(outPathW.substr(0, slash))) {
            result->Error("OS_ERROR", "Failed to create output directory");
            return;
          }

          g_recorder.stopEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
          if (!g_recorder.stopEvent) {
            result->Error("OS_ERROR", "Failed to create recorder stop event");
            return;
          }

          const auto nowMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                                 std::chrono::steady_clock::now().time_since_epoch())
                                 .count();
          {
            std::lock_guard<std::mutex> stLock(g_recorder.stateMutex);
            g_recorder.activePath = outPathUtf8;
            g_recorder.lastError.clear();
            g_recorder.lastDurationSec = 0.0;
          }
          g_recorder.dataBytesWritten.store(0, std::memory_order_relaxed);
          g_recorder.startTickMs.store(nowMs, std::memory_order_relaxed);
          g_recorder.starting.store(true, std::memory_order_release);

          auto sharedStartResult =
              std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(result.release());
          g_recorder.thread = std::thread(
              RunLoopbackCaptureThread, outPathW, outPathUtf8,
              g_recorder.stopEvent, std::move(sharedStartResult));
        } else if (call.method_name() == "stopRecording") {
          StopRecorderInternal();
          std::string pathCopy;
          std::string errCopy;
          double durCopy = 0.0;
          {
            std::lock_guard<std::mutex> stLock(g_recorder.stateMutex);
            pathCopy = g_recorder.activePath;
            errCopy = g_recorder.lastError;
            durCopy = g_recorder.lastDurationSec;
          }
          flutter::EncodableMap res;
          res[flutter::EncodableValue("ok")] = flutter::EncodableValue(errCopy.empty());
          res[flutter::EncodableValue("path")] = flutter::EncodableValue(pathCopy);
          res[flutter::EncodableValue("durationSec")] = flutter::EncodableValue(durCopy);
          res[flutter::EncodableValue("bytes")] = flutter::EncodableValue(
              static_cast<int64_t>(g_recorder.dataBytesWritten.load(std::memory_order_relaxed)));
          res[flutter::EncodableValue("sampleRate")] = flutter::EncodableValue(
              g_recorder.sampleRate.load(std::memory_order_relaxed));
          res[flutter::EncodableValue("channels")] = flutter::EncodableValue(
              g_recorder.channels.load(std::memory_order_relaxed));
          res[flutter::EncodableValue("error")] = flutter::EncodableValue(errCopy);
          result->Success(flutter::EncodableValue(res));
        } else if (call.method_name() == "getStatus") {
          const bool rec = g_recorder.recording.load(std::memory_order_acquire);
          int64_t elapsedMs = 0;
          if (rec) {
            const auto nowMs = std::chrono::duration_cast<std::chrono::milliseconds>(
                                   std::chrono::steady_clock::now().time_since_epoch())
                                   .count();
            elapsedMs = std::max<int64_t>(
                0, nowMs - g_recorder.startTickMs.load(std::memory_order_relaxed));
          }
          std::string pathCopy;
          std::string errCopy;
          {
            std::lock_guard<std::mutex> stLock(g_recorder.stateMutex);
            pathCopy = g_recorder.activePath;
            errCopy = g_recorder.lastError;
          }
          flutter::EncodableMap st;
          st[flutter::EncodableValue("recording")] = flutter::EncodableValue(rec);
          st[flutter::EncodableValue("elapsedMs")] = flutter::EncodableValue(elapsedMs);
          st[flutter::EncodableValue("bytes")] = flutter::EncodableValue(
              static_cast<int64_t>(g_recorder.dataBytesWritten.load(std::memory_order_relaxed)));
          st[flutter::EncodableValue("path")] = flutter::EncodableValue(pathCopy);
          st[flutter::EncodableValue("sampleRate")] = flutter::EncodableValue(
              g_recorder.sampleRate.load(std::memory_order_relaxed));
          st[flutter::EncodableValue("channels")] = flutter::EncodableValue(
              g_recorder.channels.load(std::memory_order_relaxed));
          st[flutter::EncodableValue("error")] = flutter::EncodableValue(errCopy);
          result->Success(flutter::EncodableValue(st));
        } else {
          result->NotImplemented();
        }
      });

  g_targetCurveChannel = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      messenger, "v4w/target_curve", &flutter::StandardMethodCodec::GetInstance());
  g_targetCurveChannel->SetMethodCallHandler(
      [](const flutter::MethodCall<flutter::EncodableValue>& call,
         std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "analyzeTargetCurve") {
          std::string pathUtf8;
          if (const auto* args = std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = args->find(flutter::EncodableValue("filePath"));
            if (it != args->end()) {
              if (const auto* s = std::get_if<std::string>(&it->second)) pathUtf8 = *s;
            }
          }
          if (pathUtf8.empty()) {
            result->Error("BAD_ARGS", "Missing filePath");
            return;
          }
          const std::wstring wPath = Utf8ToWide(pathUtf8);
          if (!IsSafeLocalPath(wPath) || HasReparsePointInExistingPath(wPath)) {
            result->Error("BAD_ARGS", "Invalid or unsafe audio filePath");
            return;
          }
          const DWORD fAttrs = GetFileAttributesW(wPath.c_str());
          if (fAttrs == INVALID_FILE_ATTRIBUTES ||
              (fAttrs & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) != 0) {
            result->Error("BAD_ARGS", "Target audio path must be a regular local file");
            return;
          }
          JoinDecodeThread();
          auto sharedResult =
              std::shared_ptr<flutter::MethodResult<flutter::EncodableValue>>(result.release());

          std::lock_guard<std::mutex> lock(g_decodeMutex);
          g_decodeThread = std::thread([wPath, sharedResult]() {
            std::vector<double> bands;
            std::string err;
            const bool ok = AnalyzeAudioTargetCurve(wPath, bands, err, g_decodeCancel);
            PostToUiThread(
                [ok, bands = std::move(bands), err = std::move(err), sharedResult]() {
                  if (ok && bands.size() == 128) {
                    flutter::EncodableList list;
                    list.reserve(128);
                    for (double v : bands) {
                      list.push_back(flutter::EncodableValue(v));
                    }
                    sharedResult->Success(flutter::EncodableValue(list));
                  } else {
                    sharedResult->Error("DECODE_FAILED", err.empty() ? "Failed to decode audio" : err);
                  }
                },
                /*allowDuringShutdown=*/true);
          });
        } else {
          result->NotImplemented();
        }
      });
}

void HandleStudioHotkeyMessage(WPARAM hotkeyId) {
  if (!g_hotkeyChannel || g_shuttingDown.load(std::memory_order_acquire)) return;
  g_hotkeyChannel->InvokeMethod(
      "onHotkey",
      std::make_unique<flutter::EncodableValue>(static_cast<int>(hotkeyId)));
}

void DrainStudioNativeUiQueue() {
  if (g_shuttingDown.load(std::memory_order_acquire)) return;
  std::deque<std::function<void()>> batch;
  {
    std::lock_guard<std::mutex> lock(g_uiQueueMutex);
    batch.swap(g_uiQueue);
  }
  for (auto& fn : batch) {
    if (g_shuttingDown.load(std::memory_order_acquire)) break;
    if (fn) fn();
  }
}

void UnregisterAllStudioHotkeys(HWND hwnd) {
  if (hwnd != nullptr) {
    for (int id : g_registeredHotkeyIds) {
      UnregisterHotKey(hwnd, id);
    }
  }
  g_registeredHotkeyIds.clear();
}

void ShutdownStudioNativeChannels(HWND hwnd) {
  g_shuttingDown.store(true, std::memory_order_release);

  StopRecorderInternal();
  JoinDecodeThread();

  // Drain pending UI callbacks on the UI thread so open MethodResults reply cleanly.
  std::deque<std::function<void()>> remaining;
  {
    std::lock_guard<std::mutex> lock(g_uiQueueMutex);
    remaining.swap(g_uiQueue);
  }
  for (auto& fn : remaining) {
    if (fn) fn();
  }

  UnregisterAllStudioHotkeys(hwnd ? hwnd : g_mainHwnd);

  auto resetChannel =
      [](std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>>& ch) {
        if (ch) {
          ch->SetMethodCallHandler(nullptr);
          ch.reset();
        }
      };
  resetChannel(g_hotkeyChannel);
  resetChannel(g_sessionChannel);
  resetChannel(g_recorderChannel);
  resetChannel(g_targetCurveChannel);
  g_mainHwnd = nullptr;
}
