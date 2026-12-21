#ifndef HWRT_PASS_RAY0_0_RAHIT_GLSL
#define HWRT_PASS_RAY0_0_RAHIT_GLSL

#define HWRT_STAGE_RT

#include "../hwrt_settings.glsl"
#include "../hwrt_bindings.glsl"
#include "../hwrt_common.glsl"

layout(location = 0) rayPayloadInEXT HwrtSurfacePayload payload;
hitAttributeEXT vec2 hitBary;

void main() {
    uint geomKey = hwrtGeometryKey(uint(gl_InstanceCustomIndexEXT), uint(gl_GeometryIndexEXT));
    uint slot = hwrtGeometrySlot(geomKey);
    uint primId = uint(gl_PrimitiveID);
    uint quadIdx = primId >> 1u;
    uint firstCorner = 1u + (primId & 1u);

    vec3 vtxColor;
    int entityTexIdx;
    vec4 texel = hwrtSampleHitTexel(slot, quadIdx, firstCorner, hitBary, vtxColor, entityTexIdx);

    // Reject transparent cutout pixels (foliage, iron bars, torch cutouts, vines).
    if (texel.a < 0.12) {
        ignoreIntersectionEXT;
    }
}

#endif // HWRT_PASS_RAY0_0_RAHIT_GLSL
