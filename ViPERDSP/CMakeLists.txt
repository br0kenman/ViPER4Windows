cmake_minimum_required(VERSION 3.16)
project(ViPERDSP LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

file(GLOB VIPERDSP_EEL_SOURCES
    "${CMAKE_CURRENT_SOURCE_DIR}/viper/effects/eel/*.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/viper/effects/eel/numericSys/*.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/viper/effects/eel/numericSys/HPFloat/*.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/viper/effects/eel/numericSys/FilterDesign/*.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/viper/effects/eel/numericSys/libsamplerate/*.c"
    "${CMAKE_CURRENT_SOURCE_DIR}/viper/effects/eel/numericSys/SolveLinearSystem/*.c"
)

set(VIPERDSP_SOURCES
    # FFT (pffft used for UI Visualizer metering only)
    viper/utils/pffft.c

    # Engine
    viper/ViPER.cpp

    # EEL VM
    ${VIPERDSP_EEL_SOURCES}

    # Effects
    viper/effects/AnalogX.cpp
    viper/effects/ArbEqWrapper.cpp
    viper/effects/BassMono.cpp
    viper/effects/BS2B.cpp
    viper/effects/ColorfulMusic.cpp
    viper/effects/Convolver.cpp
    viper/effects/Cure.cpp
    viper/effects/DiffSurround.cpp
    viper/effects/DynamicEQ.cpp
    viper/effects/DynamicSystem.cpp
    viper/effects/FETCompressor.cpp
    viper/effects/FletcherMunson.cpp
    viper/effects/IIRFilter.cpp
    viper/effects/LiveprogWrapper.cpp
    viper/effects/LUFSTargeting.cpp
    viper/effects/MultibandCompressor.cpp
    viper/effects/ParametricEQ.cpp
    viper/effects/PlaybackGain.cpp
    viper/effects/PsychoacousticBass.cpp
    viper/effects/Reverberation.cpp
    viper/effects/SignalGenerator.cpp
    viper/effects/SoftwareLimiter.cpp
    viper/effects/SpeakerCorrection.cpp
    viper/effects/SpectrumExtend.cpp
    viper/effects/StereoImager.cpp
    viper/effects/TubeSimulator.cpp
    viper/effects/VHE.cpp
    viper/effects/ViPERBass.cpp
    viper/effects/ViPERBassMono.cpp
    viper/effects/ViPERClarity.cpp
    viper/effects/ViPERDDC.cpp
    viper/effects/Visualizer.cpp

    # Utils (64-bit IEEE-754 double precision + runtime-dispatched SIMD)
    viper/utils/AdaptiveBuffer.cpp
    viper/utils/Biquad.cpp
    viper/utils/CAllpassFilter.cpp
    viper/utils/CCombFilter.cpp
    viper/utils/CRevModel.cpp
    viper/utils/Crossfeed.cpp
    viper/utils/DepthSurround.cpp
    viper/utils/DoubleFft.cpp
    viper/utils/DynamicBass.cpp
    viper/utils/FIR.cpp
    viper/utils/Harmonic.cpp
    viper/utils/HiFi.cpp
    viper/utils/HighShelf.cpp
    viper/utils/IIR_1st.cpp
    viper/utils/IIR_NOrder_BW_BP.cpp
    viper/utils/IIR_NOrder_BW_LH.cpp
    viper/utils/MinPhaseIIRCoeffs.cpp
    viper/utils/MultiBiquad.cpp
    viper/utils/NoiseSharpening.cpp
    viper/utils/PassFilter.cpp
    viper/utils/PConvDouble.cpp
    viper/utils/PolesFilter.cpp
    viper/utils/Polyphase.cpp
    viper/utils/QuadricTube.cpp
    viper/utils/Stereo3DSurround.cpp
    viper/utils/Subwoofer.cpp
    viper/utils/TimeConstDelay.cpp
    viper/utils/WaveBuffer.cpp
    viper/utils/simd/SimdDouble.cpp
)

if(CMAKE_GENERATOR_PLATFORM)
    string(TOLOWER "${CMAKE_GENERATOR_PLATFORM}" VIPERDSP_TARGET_ARCH)
else()
    string(TOLOWER "${CMAKE_SYSTEM_PROCESSOR}" VIPERDSP_TARGET_ARCH)
endif()
if(VIPERDSP_TARGET_ARCH MATCHES "^(amd64|x86_64|x64)$")
    set(VIPERDSP_IS_X64 TRUE)
    list(APPEND VIPERDSP_SOURCES
        viper/utils/simd/SimdDoubleAvx2.cpp
        viper/utils/simd/SimdDoubleAvx512.cpp
    )
else()
    set(VIPERDSP_IS_X64 FALSE)
endif()

add_library(ViPERDSP STATIC ${VIPERDSP_SOURCES})

target_include_directories(ViPERDSP PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/include
    ${CMAKE_CURRENT_SOURCE_DIR}
)

if(MSVC)
    target_compile_definitions(ViPERDSP PRIVATE NOMINMAX _USE_MATH_DEFINES)
    target_compile_options(ViPERDSP PRIVATE /fp:precise $<$<NOT:$<CONFIG:Debug>>:/O2 /Oi /Ot>)
    if(VIPERDSP_IS_X64)
        set_source_files_properties(
            viper/utils/simd/SimdDoubleAvx2.cpp
            PROPERTIES COMPILE_OPTIONS "/arch:AVX2;/GL-"
        )
        set_source_files_properties(
            viper/utils/simd/SimdDoubleAvx512.cpp
            PROPERTIES COMPILE_OPTIONS "/arch:AVX512;/GL-"
        )
    endif()
else()
    target_compile_options(ViPERDSP PRIVATE $<$<NOT:$<CONFIG:Debug>>:-O3 -flto>)
    if(VIPERDSP_IS_X64)
        set_source_files_properties(
            viper/utils/simd/SimdDoubleAvx2.cpp
            PROPERTIES COMPILE_OPTIONS "-mavx2;-mfma;-mbmi;-mbmi2;-mf16c;-fno-lto"
        )
        set_source_files_properties(
            viper/utils/simd/SimdDoubleAvx512.cpp
            PROPERTIES COMPILE_OPTIONS "-mavx512f;-mavx512dq;-mavx512cd;-mavx512bw;-mavx512vl;-mfma;-fno-lto"
        )
    endif()
endif()

if(ANDROID)
    target_link_libraries(ViPERDSP log)
endif()
