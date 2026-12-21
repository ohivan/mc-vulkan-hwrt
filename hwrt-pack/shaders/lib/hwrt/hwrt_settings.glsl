#ifndef HWRT_SETTINGS_GLSL
#define HWRT_SETTINGS_GLSL

// ============================================================================
// Native-Vulkan HWRT User Settings (Iris Option-Menu Compatible)
// ============================================================================

#ifndef HWRT_LIGHTING
    #define HWRT_LIGHTING 1 // [0 1]
#endif

#ifndef HWRT_HALF_RES
    #define HWRT_HALF_RES 1 // [0 1]
#endif

#ifndef HWRT_ENTITY_RT
    #define HWRT_ENTITY_RT 0 // [0 1]
#endif

#ifndef HWRT_RESTIR_CANDIDATES
    #define HWRT_RESTIR_CANDIDATES 4 // [2 4 8 16]
#endif

#ifndef HWRT_RESTIR_SPATIAL_SAMPLES
    #define HWRT_RESTIR_SPATIAL_SAMPLES 3 // [0 2 3 4 6]
#endif

#ifndef HWRT_RESTIR_SPATIAL_RADIUS
    #define HWRT_RESTIR_SPATIAL_RADIUS 12.0 // [4.0 8.0 12.0 16.0 24.0]
#endif

#ifndef HWRT_BLOCKLIGHT_INTENSITY
    #define HWRT_BLOCKLIGHT_INTENSITY 1.35 // [0.5 0.75 1.0 1.25 1.35 1.5 2.0]
#endif

#ifndef HWRT_HANDHELD_LIGHT
    #define HWRT_HANDHELD_LIGHT 1 // [0 1]
#endif

#ifndef HWRT_HANDHELD_INTENSITY
    #define HWRT_HANDHELD_INTENSITY 1.25 // [0.5 0.75 1.0 1.25 1.5 2.0]
#endif

#ifndef HWRT_GI_ENABLE
    #define HWRT_GI_ENABLE 1 // [0 1]
#endif

#ifndef HWRT_GI_INTENSITY
    #define HWRT_GI_INTENSITY 1.0 // [0.25 0.5 0.75 1.0 1.25 1.5 2.0]
#endif

#ifndef HWRT_SUN_SHADOWS
    #define HWRT_SUN_SHADOWS 0 // [0 1]
#endif

#ifndef HWRT_REFLECTIONS
    #define HWRT_REFLECTIONS 0 // [0 1]
#endif

#ifndef HWRT_DENOISER_PASSES
    #define HWRT_DENOISER_PASSES 2 // [0 1 2 3]
#endif

#ifndef HWRT_VANILLA_FALLBACK
    #define HWRT_VANILLA_FALLBACK 12 // [0 5 10 12 20 35 50]
#endif

#ifndef HWRT_MAX_DISTANCE
    #define HWRT_MAX_DISTANCE 160.0 // [64.0 96.0 128.0 160.0 224.0 320.0]
#endif

#ifndef HWRT_TAA_JITTER
    #define HWRT_TAA_JITTER 1 // [0 1 2 3]
#endif

// Active gate: enabled in RT/compute compilation and whenever Iris defines VULKANITE.
#if (defined(VULKANITE) || defined(HWRT_STAGE_RT) || defined(HWRT_STAGE_IRIS_COMP)) && HWRT_LIGHTING == 1
    #define HWRT_ACTIVE 1
#else
    #define HWRT_ACTIVE 0
#endif

#endif // HWRT_SETTINGS_GLSL
