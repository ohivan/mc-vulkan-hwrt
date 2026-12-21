#ifndef HWRT_PASS_RAY1_0_RAHIT_GLSL
#define HWRT_PASS_RAY1_0_RAHIT_GLSL

#define HWRT_STAGE_RT

#include "../hwrt_settings.glsl"
#include "../hwrt_bindings.glsl"
#include "../hwrt_common.glsl"

layout(location = 0) rayPayloadInEXT HwrtShadowPayload shadowPayload;
hitAttributeEXT vec2 hitBary;

void main() {
    uint geomKey = hwrtGeometryKey(uint(gl_InstanceCustomIndexEXT), uint(gl_GeometryIndexEXT));
    uint slot = hwrtGeometrySlot(geomKey);
    uint primId = uint(gl_PrimitiveID);
    uint quadIdx = primId >> 1u;

    // Skip target emitter quad so thin/grazing emitters never self-occlude.
    if (slot == shadowPayload.skipGeom && quadIdx == shadowPayload.skipQuad) {
        ignoreIntersectionEXT;
        return;
    }

    uint firstCorner = 1u + (primId & 1u);
    vec3 vtxColor;
    int entityTexIdx;
    vec4 texel = hwrtSampleHitTexel(slot, quadIdx, firstCorner, hitBary, vtxColor, entityTexIdx);

    // Alpha cutout rejection.
    if (texel.a < 0.10) {
        ignoreIntersectionEXT;
        return;
    }

    // Translucent stained glass / water / ice / portal colored transmittance.
    if ((shadowPayload.flags & HWRT_SHADOW_FLAG_ALLOW_TRANSLUCENT) != 0u && texel.a < 0.94) {
        vec3 linTint = pow(clamp(texel.rgb * vtxColor, vec3(0.02), vec3(1.0)), vec3(1.8));
        vec3 filterCol = mix(vec3(1.0), linTint, clamp(texel.a * 1.15, 0.15, 0.85));
        shadowPayload.transmittance *= filterCol;
        if (any(greaterThan(shadowPayload.transmittance, vec3(0.015)))) {
            ignoreIntersectionEXT;
            return;
        }
    }
}

#endif // HWRT_PASS_RAY1_0_RAHIT_GLSL
