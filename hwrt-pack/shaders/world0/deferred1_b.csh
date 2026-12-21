#version 460 core
#extension GL_GOOGLE_include_directive : enable

#define HWRT_ATROUS_PASS      5
#define HWRT_ATROUS_TARGET    2
#define HWRT_ATROUS_DIR       1
#define HWRT_ATROUS_STEP      2
#define HWRT_ATROUS_MIN_LEVEL 1

#define HWRT_DIM_OVERWORLD
#include "../lib/hwrt/passes/deferred_atrous.glsl"
