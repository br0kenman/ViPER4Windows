#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <shlobj.h>
#include <stdio.h>
#include <time.h>
#include <atomic>

#include "apo_registry.h"
#include "flutter_window.h"
#include "studio_native.h"
#include "utils.h"

static std::atomic<bool> g_crashHandled{false};

static void LogAddressWithModule(FILE* f, const char* label, void* addr) {
    HMODULE mod = nullptr;
    if (GetModuleHandleExA(
            GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS |
                GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
            static_cast<LPCSTR>(addr), &mod) &&
        mod != nullptr) {
        char modPath[MAX_PATH] = {};
        GetModuleFileNameA(mod, modPath, MAX_PATH);
        const char* base = strrchr(modPath, '\\');
        const char* name = base ? (base + 1) : modPath;
        uintptr_t rva = reinterpret_cast<uintptr_t>(addr) -
                        reinterpret_cast<uintptr_t>(mod);
        fprintf(f, "%s: 0x%p (%s + 0x%llX)\n", label, addr, name,
                static_cast<unsigned long long>(rva));
    } else {
        fprintf(f, "%s: 0x%p (<no module / heap / JIT>)\n", label, addr);
    }
}

LONG WINAPI CrashHandler(EXCEPTION_POINTERS* ep) {
    // Prevent re-entrant crash loops while MessageBoxA runs its modal loop.
    if (g_crashHandled.exchange(true)) {
        TerminateProcess(GetCurrentProcess(),
                         ep ? ep->ExceptionRecord->ExceptionCode : 1);
        return EXCEPTION_EXECUTE_HANDLER;
    }
    char path[MAX_PATH];
    if (SUCCEEDED(SHGetFolderPathA(NULL, CSIDL_APPDATA, NULL, 0, path))) {
        strcat_s(path, "\\ViPER4Windows\\crash_dump.txt");
        FILE* f;
        if (fopen_s(&f, path, "a") == 0) {
            time_t now = time(NULL);
            char timebuf[64];
            ctime_s(timebuf, sizeof(timebuf), &now);
            fprintf(f, "\n--- CRASH DUMP ---\n");
            fprintf(f, "Time: %s", timebuf);
            fprintf(f, "Exception Code: 0x%08X\n", ep->ExceptionRecord->ExceptionCode);
            LogAddressWithModule(f, "Exception Address",
                                 ep->ExceptionRecord->ExceptionAddress);
            if (ep->ExceptionRecord->ExceptionCode == EXCEPTION_ACCESS_VIOLATION &&
                ep->ExceptionRecord->NumberParameters >= 2) {
                const ULONG_PTR op = ep->ExceptionRecord->ExceptionInformation[0];
                const ULONG_PTR target = ep->ExceptionRecord->ExceptionInformation[1];
                const char* opStr = (op == 0) ? "READ" : (op == 1) ? "WRITE" : (op == 8) ? "DEP_EXEC" : "OTHER";
                fprintf(f, "Access Violation: %s at 0x%016llX\n", opStr,
                        static_cast<unsigned long long>(target));
            }
            void* frames[20] = {};
            USHORT count = CaptureStackBackTrace(0, 20, frames, nullptr);
            fprintf(f, "Stack (%u frames):\n", count);
            for (USHORT i = 0; i < count; ++i) {
                char lbl[24];
                snprintf(lbl, sizeof(lbl), "  #%02u", i);
                LogAddressWithModule(f, lbl, frames[i]);
            }
            fclose(f);
        }
    }
    MessageBoxA(NULL, "ViPER4Windows encountered a fatal error and must close. A crash dump has been saved to %APPDATA%\\ViPER4Windows\\crash_dump.txt", "Fatal Error", MB_ICONERROR | MB_OK);
    TerminateProcess(GetCurrentProcess(),
                     ep ? ep->ExceptionRecord->ExceptionCode : 1);
    return EXCEPTION_EXECUTE_HANDLER;
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  SetUnhandledExceptionFilter(CrashHandler);
  // Restrict runtime DLL search to the app directory and System32 so
  // LoadLibrary / Flutter FFI calls cannot resolve DLLs from CWD or PATH.
  ::SetDefaultDllDirectories(LOAD_LIBRARY_SEARCH_APPLICATION_DIR |
                             LOAD_LIBRARY_SEARCH_SYSTEM32);

  wchar_t exePath[MAX_PATH];
  if (::GetModuleFileNameW(nullptr, exePath, MAX_PATH)) {
    wchar_t* lastSlash = wcsrchr(exePath, L'\\');
    if (lastSlash) {
      *lastSlash = L'\0';
      ::SetCurrentDirectoryW(exePath);
    }
  }

  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  std::vector<std::string> command_line_arguments = GetCommandLineArguments();

  bool autostart = false;
  for (const auto& arg : command_line_arguments) {
    if (arg == "--autostart") {
      autostart = true;
      break;
    }
  }

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(autostart ? -32000 : 10, autostart ? -32000 : 10);
  Win32Window::Size size(autostart ? 1 : 1280, autostart ? 1 : 720);
  if (!window.Create(L"viper4windows", origin, size)) {
    return EXIT_FAILURE;
  }

  // WM_CLOSE is intercepted by window_manager (preventClose=true -> hide to tray),
  // so WM_DESTROY only occurs on explicit Quit and must post WM_QUIT cleanly.
  window.SetQuitOnClose(true);
  if (autostart) {
    ::ShowWindow(window.GetHandle(), SW_HIDE);
  } else {
    window.Show();
  }

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  // windowManager.destroy() exits via PostQuitMessage(0) without WM_DESTROY;
  // stop/join APO registry, WASAPI recorder, and target-curve workers cleanly.
  ShutdownApoRegistryChannel();
  ShutdownStudioNativeChannels(window.GetHandle());

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
