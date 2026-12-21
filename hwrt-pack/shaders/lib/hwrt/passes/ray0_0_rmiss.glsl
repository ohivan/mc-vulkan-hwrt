#ifndef HWRT_PASS_RAY0_0_RMISS_GLSL
#define HWRT_PASS_RAY0_0_RMISS_GLSL

#define HWRT_STAGE_RT

#include "../hwrt_settings.glsl"
#include "../hwrt_bindings.glsl"

layout(location = 0) rayPayloadInEXT HwrtSurfacePayload payload;

void main() {
    payload.hitT = -1.0;
    payload.flags = 0u;
}

#endif // HWRT_PASS_RAY0_0_RMISS_GLSL
