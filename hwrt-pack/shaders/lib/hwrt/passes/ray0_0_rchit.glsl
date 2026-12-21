#ifndef HWRT_PASS_RAY0_0_RCHIT_GLSL
#define HWRT_PASS_RAY0_0_RCHIT_GLSL

#define HWRT_STAGE_RT

#include "../hwrt_settings.glsl"
#include "../hwrt_bindings.glsl"
#include "../hwrt_common.glsl"

layout(location = 0) rayPayloadInEXT HwrtSurfacePayload payload;
hitAttributeEXT vec2 hitBary;

void main() {
    payload.hitT = gl_HitTEXT;
    payload.geometryKey = hwrtGeometryKey(uint(gl_InstanceCustomIndexEXT), uint(gl_GeometryIndexEXT));
    payload.primitiveId = uint(gl_PrimitiveID);
    payload.barycentrics = hitBary;
    payload.flags = 1u;
}

#endif // HWRT_PASS_RAY0_0_RCHIT_GLSL
