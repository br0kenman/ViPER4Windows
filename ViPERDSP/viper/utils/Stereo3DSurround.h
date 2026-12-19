#pragma once

#include <cstdint>

class Stereo3DSurround {
public:
    Stereo3DSurround();

    void Process(double *samples, uint32_t size);
    void SetMiddleImage(float middleImage);
    void SetStereoWiden(float stereoWiden);

private:
    void ConfigureVariables();

    double stereoWiden;
    double middleImage;
    double coeffLeft;
    double coeffRight;
};
