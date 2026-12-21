#version 460 core
#extension GL_GOOGLE_include_directive : enable
#extension GL_EXT_ray_tracing : require
#extension GL_EXT_nonuniform_qualifier : require

#define HWRT_DIM_OVERWORLD
#include "../lib/hwrt/passes/ray0_0_rmiss.glsl"
