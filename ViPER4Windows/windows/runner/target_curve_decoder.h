#ifndef RUNNER_TARGET_CURVE_DECODER_H_
#define RUNNER_TARGET_CURVE_DECODER_H_

#include <atomic>
#include <string>
#include <vector>

// Decodes a local WAV, FLAC, or MP3 file using the repo's bundled dr_libs
// single-header decoders (zero OS Media Foundation DLL dependency; works on
// Windows 10/11 Home/Pro/LTSC/N/KN) and computes a 128-band logarithmic average
// RMS frequency spectrum (20 Hz .. min(20 kHz, sr/2)) calibrated identically to
// ViPERDSP's Visualizer.cpp (4.0 / N Hann coherent-gain normalization +
// peak-preserving band mapping).
bool AnalyzeAudioTargetCurve(const std::wstring& filePath,
                             std::vector<double>& outBands128,
                             std::string& outError,
                             const std::atomic<bool>& cancelFlag);

#endif  // RUNNER_TARGET_CURVE_DECODER_H_
