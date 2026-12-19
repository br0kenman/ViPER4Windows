#pragma once

#if defined(__ANDROID__)
#include <android/log.h>
#define TAG "ViPER4Android"
#define VIPER_LOGD(...) __android_log_print(ANDROID_LOG_DEBUG, TAG, __VA_ARGS__)
#define VIPER_LOGI(...) __android_log_print(ANDROID_LOG_INFO, TAG, __VA_ARGS__)
#define VIPER_LOGW(...) __android_log_print(ANDROID_LOG_WARN, TAG, __VA_ARGS__)
#define VIPER_LOGE(...) __android_log_print(ANDROID_LOG_ERROR, TAG, __VA_ARGS__)
#else
#include <cstdarg>
#include <cstdio>

// Optional sink registered by the Windows APO host so DSP WARN/ERROR messages
// reach C:\ProgramData\ViPER4Windows\viper_apo.log instead of vanishing into
// audiodg.exe's headless stderr.
using ViPERDspLogSink = void (*)(const char *level, const char *msg);
void ViPERSetDspLogSink(ViPERDspLogSink sink);
void ViPEREmitDspLog(const char *level, const char *fmt, ...);

#ifdef NDEBUG
#define VIPER_LOGD(fmt, ...) ((void) 0)
#define VIPER_LOGI(fmt, ...) ((void) 0)
#else
#define VIPER_LOGD(fmt, ...) ViPEREmitDspLog("DEBUG", fmt, ##__VA_ARGS__)
#define VIPER_LOGI(fmt, ...) ViPEREmitDspLog("INFO", fmt, ##__VA_ARGS__)
#endif
#define VIPER_LOGW(fmt, ...) ViPEREmitDspLog("WARN", fmt, ##__VA_ARGS__)
#define VIPER_LOGE(fmt, ...) ViPEREmitDspLog("ERROR", fmt, ##__VA_ARGS__)
#endif
