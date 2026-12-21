#ifndef HWRT_PASS_RAY1_0_RCHIT_GLSL
#define HWRT_PASS_RAY1_0_RCHIT_GLSL

#define HWRT_STAGE_RT

#include "../hwrt_settings.glsl"
#include "../hwrt_bindings.glsl"

layout(location = 0) rayPayloadInEXT HwrtShadowPayload shadowPayload;

void main() {
    shadowPayload.transmittance = vec3(0.0);
    shadowPayload.flags &= ~HWRT_SHADOW_FLAG_MISSED;
}

#endif // HWRT_PASS_RAY1_0_RCHIT_GLSL
