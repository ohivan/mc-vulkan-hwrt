#ifndef HWRT_RESTIR_GLSL
#define HWRT_RESTIR_GLSL

#include "hwrt_common.glsl"

// ============================================================================
// ReSTIR DI (Reservoir Sampling, Temporal Reuse, Spatial Reuse)
// ============================================================================

const float HWRT_RESTIR_MAX_M = 20.0;

HwrtReservoir hwrtReservoirEmpty() {
    HwrtReservoir r;
    r.sampleInfo = uvec4(0xffffffffu, 0xffffffffu, 0u, 0u);
    r.state = vec4(0.0);
    return r;
}

bool hwrtIsValidReservoir(HwrtReservoir r) {
    return r.sampleInfo.x != 0xffffffffu
        && r.sampleInfo.y != 0xffffffffu
        && hwrtIsFinite(r.state.x) && r.state.x >= 0.0
        && hwrtIsFinite(r.state.y) && r.state.y > 0.0
        && hwrtIsFinite(r.state.z) && r.state.z >= 0.0
        && hwrtIsFinite(r.state.w) && r.state.w >= 0.0;
}

// Unshadowed area-integrated direct irradiance contribution from an emitter quad.
// Paired with discretePdf (dimensionless quad selection probability) so the Monte
// Carlo estimator is unbiased and free of solid-angle grazing singularities.
vec3 hwrtEvaluateLightContribution(vec3 receiverPos, vec3 receiverNormal,
                                   vec3 lightPos, vec3 lightNormal,
                                   vec3 lightRadiance, float quadArea) {
    vec3 toLight = lightPos - receiverPos;
    float distSq = dot(toLight, toLight);
    if (!(distSq > 1e-6) || !hwrtIsFinite(distSq)) return vec3(0.0);

    float dist = sqrt(distSq);
    if (dist > HWRT_MAX_DISTANCE) return vec3(0.0);

    vec3 wi = toLight / dist;
    float ndotl = max(dot(receiverNormal, wi), 0.0);
    if (ndotl <= 1e-4) return vec3(0.0);

    // Gentle omnidirectional emitter falloff for thin blocks (torches, lanterns, candles).
    float lightCos = mix(0.38, 1.0, abs(dot(lightNormal, -wi)));
    float atten = 1.0 / (distSq + 0.18);
    float rangeFade = 1.0 - smoothstep(HWRT_MAX_DISTANCE * 0.80, HWRT_MAX_DISTANCE, dist);

    vec3 contrib = lightRadiance * (ndotl * lightCos * atten * rangeFade * max(quadArea, 0.01) * HWRT_INV_PI);
    return hwrtSanitize(contrib);
}

// Stream a single initial candidate into a reservoir (Weighted Reservoir Sampling).
bool hwrtReservoirUpdate(inout HwrtReservoir r,
                         uint geomSlot, uint quadIdx, vec2 quadUV,
                         float sourcePdf, float emitterPower,
                         float targetPdf, float risWeight, float randVal) {
    r.state.y += 1.0;
    if (!(risWeight > 0.0) || !hwrtIsFinite(risWeight)) return false;

    float newSum = r.state.x + risWeight;
    if (!hwrtIsFinite(newSum) || !(newSum > 0.0)) return false;

    r.state.x = newSum;
    if (randVal * newSum < risWeight) {
        r.sampleInfo.x = geomSlot;
        r.sampleInfo.y = quadIdx;
        r.sampleInfo.z = packUnorm2x16(clamp(quadUV, vec2(0.0), vec2(1.0)));
        r.sampleInfo.w = packHalf2x16(vec2(
            clamp(sourcePdf, 0.0, 65000.0),
            clamp(emitterPower, 0.0, 65000.0)
        ));
        r.state.w = max(targetPdf, 0.0);
        return true;
    }
    return false;
}

// Compute final unbiased contribution weight W = wSum / (M * targetPdf).
void hwrtReservoirFinalize(inout HwrtReservoir r) {
    float denom = r.state.y * r.state.w;
    if (denom > 1e-7 && hwrtIsFinite(r.state.x) && r.state.x > 0.0) {
        float w = r.state.x / denom;
        // Soft firefly safety cap preventing single-sample spikes on frame 1.
        float maxW = 24.0 / max(r.state.w, 0.04);
        r.state.z = hwrtIsFinite(w) ? clamp(w, 0.0, maxW) : 0.0;
        // Resync wSum with clamped W so subsequent merges never inherit an unclamped firefly sum.
        r.state.x = r.state.z * denom;
    } else {
        r.state.z = 0.0;
        r.state.x = 0.0;
    }
}

// Merge a temporal or spatial neighbor reservoir into dst using newTargetPdf at dst's surface.
bool hwrtReservoirMerge(inout HwrtReservoir dst, HwrtReservoir src,
                        float newTargetPdf, float randVal) {
    if (!hwrtIsValidReservoir(src)) return false;

    float srcM = clamp(src.state.y, 0.0, HWRT_RESTIR_MAX_M);
    if (srcM <= 0.0) return false;

    dst.state.y += srcM;
    if (!(newTargetPdf > 1e-6) || !(src.state.z > 0.0)) return false;

    float weight = newTargetPdf * src.state.z * srcM;
    if (!hwrtIsFinite(weight) || !(weight > 0.0)) return false;

    float newSum = dst.state.x + weight;
    if (!hwrtIsFinite(newSum) || !(newSum > 0.0)) return false;

    dst.state.x = newSum;
    if (randVal * newSum < weight) {
        dst.sampleInfo = src.sampleInfo;
        dst.state.w = newTargetPdf;
        return true;
    }
    return false;
}

// Strict geometric edge-stopping test for temporal & spatial neighbor reuse.
bool hwrtIsNeighborCompatible(float distA, vec3 normalA, float distB, vec3 normalB) {
    if (!hwrtIsFinite(distA) || !hwrtIsFinite(distB)) return false;
    float relDepth = abs(distA - distB) / max(distA, 0.001);
    return (relDepth < 0.06) && (dot(normalA, normalB) > 0.85);
}

#endif // HWRT_RESTIR_GLSL
