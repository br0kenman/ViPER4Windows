#pragma once

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <new>

struct WavData {
    float *samples;
    uint32_t frameCount;
    uint32_t channels;
    uint32_t sampleRate;
};

static bool ReadWavFile(const char *path, WavData *out) {
    if (path == nullptr || out == nullptr) return false;

    FILE *fp = nullptr;
#ifdef _MSC_VER
    if (fopen_s(&fp, path, "rb") != 0 || fp == nullptr) {
        return false;
    }
#else
    fp = fopen(path, "rb");
    if (fp == nullptr) {
        return false;
    }
#endif

    out->samples = nullptr;
    out->frameCount = 0;
    out->channels = 0;
    out->sampleRate = 0;

    auto seekAbs = [&](int64_t offset) -> bool {
        if (offset < 0) return false;
#ifdef _MSC_VER
        return _fseeki64(fp, offset, SEEK_SET) == 0;
#else
        return fseeko(fp, static_cast<off_t>(offset), SEEK_SET) == 0;
#endif
    };
    auto tellAbs = [&]() -> int64_t {
#ifdef _MSC_VER
        return _ftelli64(fp);
#else
        return static_cast<int64_t>(ftello(fp));
#endif
    };

#ifdef _MSC_VER
    if (_fseeki64(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return false;
    }
#else
    if (fseeko(fp, 0, SEEK_END) != 0) {
        fclose(fp);
        return false;
    }
#endif
    const int64_t fileSize = tellAbs();
    if (fileSize < 44 || !seekAbs(0)) {
        fclose(fp);
        return false;
    }

    uint8_t riffHeader[12];
    if (fread(riffHeader, 1, 12, fp) != 12) {
        fclose(fp);
        return false;
    }
    if (memcmp(riffHeader, "RIFF", 4) != 0 || memcmp(riffHeader + 8, "WAVE", 4) != 0) {
        fclose(fp);
        return false;
    }

    // Walk RIFF chunks strictly forward using 64-bit offsets bounded by fileSize
    // (immune to negative 32-bit fseek loops & odd-sized chunk padding drift).
    bool foundFmt = false;
    bool foundData = false;
    uint16_t audioFormat = 0;
    uint16_t numChannels = 0;
    uint32_t sampleRate = 0;
    uint16_t bitsPerSample = 0;
    int64_t dataOffset = 0;
    uint32_t dataSize = 0;

    int64_t cursor = 12;
    while (cursor + 8 <= fileSize) {
        if (!seekAbs(cursor)) {
            fclose(fp);
            return false;
        }
        uint8_t chunkHeader[8];
        if (fread(chunkHeader, 1, 8, fp) != 8) {
            break;
        }
        uint32_t chunkSize = 0;
        memcpy(&chunkSize, chunkHeader + 4, 4);

        const int64_t payloadStart = cursor + 8;
        const int64_t paddedSize = static_cast<int64_t>(chunkSize) + static_cast<int64_t>(chunkSize & 1u);
        const int64_t nextCursor = payloadStart + paddedSize;
        if (nextCursor <= cursor || payloadStart + static_cast<int64_t>(chunkSize) > fileSize) {
            fclose(fp);
            return false;
        }

        if (memcmp(chunkHeader, "fmt ", 4) == 0) {
            if (chunkSize < 16u || chunkSize > 65536u) {
                fclose(fp);
                return false;
            }
            uint8_t fmtBuf[16];
            if (fread(fmtBuf, 1, 16, fp) != 16) {
                fclose(fp);
                return false;
            }
            memcpy(&audioFormat, fmtBuf + 0, 2);
            memcpy(&numChannels, fmtBuf + 2, 2);
            memcpy(&sampleRate, fmtBuf + 4, 4);
            memcpy(&bitsPerSample, fmtBuf + 14, 2);
            foundFmt = true;
        } else if (memcmp(chunkHeader, "data", 4) == 0) {
            dataOffset = payloadStart;
            dataSize = chunkSize;
            foundData = true;
            if (foundFmt) break;
        }

        cursor = nextCursor;
    }

    if (!foundFmt || !foundData || dataSize == 0u || dataSize > 256u * 1024u * 1024u) {
        fclose(fp);
        return false;
    }

    const bool isFloat = (audioFormat == 3);
    const bool validFmt =
        (isFloat && bitsPerSample == 32)
        || (audioFormat == 1 && (bitsPerSample == 16 || bitsPerSample == 24 || bitsPerSample == 32));
    if (!validFmt || numChannels == 0 || numChannels > 4 || sampleRate < 8000u || sampleRate > 768000u) {
        fclose(fp);
        return false;
    }

    const uint32_t bytesPerSample = bitsPerSample / 8u;
    const uint32_t totalSamples = dataSize / bytesPerSample;
    const uint32_t frameCount = totalSamples / numChannels;
    if (frameCount == 0u || totalSamples == 0u || !seekAbs(dataOffset)) {
        fclose(fp);
        return false;
    }

    float *samples = new (std::nothrow) float[totalSamples];
    if (samples == nullptr) {
        fclose(fp);
        return false;
    }

    if (isFloat && bitsPerSample == 32) {
        if (fread(samples, sizeof(float), totalSamples, fp) != totalSamples) {
            delete[] samples;
            fclose(fp);
            return false;
        }
    } else if (!isFloat && bitsPerSample == 16) {
        int16_t *tmp = new (std::nothrow) int16_t[totalSamples];
        if (tmp == nullptr) {
            delete[] samples;
            fclose(fp);
            return false;
        }
        if (fread(tmp, sizeof(int16_t), totalSamples, fp) != totalSamples) {
            delete[] tmp;
            delete[] samples;
            fclose(fp);
            return false;
        }
        for (uint32_t i = 0; i < totalSamples; i++) {
            samples[i] = static_cast<float>(tmp[i]) / 32768.0f;
        }
        delete[] tmp;
    } else if (!isFloat && bitsPerSample == 24) {
        uint8_t *tmp = new (std::nothrow) uint8_t[static_cast<size_t>(totalSamples) * 3u];
        if (tmp == nullptr) {
            delete[] samples;
            fclose(fp);
            return false;
        }
        if (fread(tmp, 3, totalSamples, fp) != totalSamples) {
            delete[] tmp;
            delete[] samples;
            fclose(fp);
            return false;
        }
        for (uint32_t i = 0; i < totalSamples; i++) {
            const size_t base = static_cast<size_t>(i) * 3u;
            int32_t val =
                (static_cast<int32_t>(tmp[base]) << 8)
                | (static_cast<int32_t>(tmp[base + 1]) << 16)
                | (static_cast<int32_t>(tmp[base + 2]) << 24);
            val >>= 8;
            samples[i] = static_cast<float>(val) / 8388608.0f;
        }
        delete[] tmp;
    } else if (!isFloat && bitsPerSample == 32) {
        int32_t *tmp = new (std::nothrow) int32_t[totalSamples];
        if (tmp == nullptr) {
            delete[] samples;
            fclose(fp);
            return false;
        }
        if (fread(tmp, sizeof(int32_t), totalSamples, fp) != totalSamples) {
            delete[] tmp;
            delete[] samples;
            fclose(fp);
            return false;
        }
        for (uint32_t i = 0; i < totalSamples; i++) {
            samples[i] = static_cast<float>(tmp[i]) / 2147483648.0f;
        }
        delete[] tmp;
    }

    fclose(fp);

    out->samples = samples;
    out->frameCount = frameCount;
    out->channels = numChannels;
    out->sampleRate = sampleRate;
    return true;
}
