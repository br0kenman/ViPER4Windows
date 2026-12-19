#ifndef RUNNER_STUDIO_NATIVE_H_
#define RUNNER_STUDIO_NATIVE_H_

#include <windows.h>
#include <flutter/binary_messenger.h>

// Registers native Windows channels for ViPER4Windows:
// - "v4w/hotkeys": system-wide Win32 RegisterHotKey / WM_HOTKEY dispatcher
// - "v4w/audio_sessions": WASAPI IAudioSessionManager2 active app detector
// - "v4w/recorder": native WASAPI loopback 24-bit PCM WAV recorder
// - "v4w/target_curve": dr_libs WAV/MP3/FLAC spectrum reference curve analyzer
void RegisterStudioNativeChannels(flutter::BinaryMessenger* messenger, HWND hwnd);

// Message hooks called from FlutterWindow::MessageHandler:
void HandleStudioHotkeyMessage(WPARAM hotkeyId);
void DrainStudioNativeUiQueue();

void UnregisterAllStudioHotkeys(HWND hwnd);
// Idempotent cleanup: stops and joins recorder/decoder threads,
// unregisters hotkeys, and releases all MethodChannels safely on the UI thread.
void ShutdownStudioNativeChannels(HWND hwnd);

#endif  // RUNNER_STUDIO_NATIVE_H_
