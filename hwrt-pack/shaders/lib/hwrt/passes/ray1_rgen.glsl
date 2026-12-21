#ifndef HWRT_PASS_RAY1_RGEN_GLSL
#define HWRT_PASS_RAY1_RGEN_GLSL

#define HWRT_STAGE_RT
#define HWRT_STAGE_RGEN
#define HWRT_USE_LIGHT_BVH

#include "../hwrt_settings.glsl"
#include "../hwrt_bindings.glsl"
#include "../hwrt_common.glsl"
#include "../hwrt_light_bvh.glsl"
#include "../hwrt_restir.glsl"

layout(location = 0) rayPayloadEXT HwrtShadowPayload shadowPayload;

// Trace bias-free visibility ray via Hit Group 0 / Miss 0 of ray1.
bool hwrtRay1TraceShadow(vec3 origin, vec3 dir, float tMin, float tMax,
                         uint skipGeom, uint skipQuad, out vec3 transmittance) {
    shadowPayload.transmittance = vec3(1.0);
    shadowPayload.flags = HWRT_SHADOW_FLAG_ALLOW_TRANSLUCENT;
    shadowPayload.skipGeom = skipGeom;
    shadowPayload.skipQuad = skipQuad;

    const uint rayFlags = gl_RayFlagsTerminateOnFirstHitEXT | gl_RayFlagsSkipClosestHitShaderEXT;
    traceRayEXT(acc, rayFlags, 0xFFu, 0u, 0u, 0u,
                origin, tMin, dir, tMax, 0);

    if ((shadowPayload.flags & HWRT_SHADOW_FLAG_MISSED) != 0u) {
        transmittance = hwrtSanitize(shadowPayload.transmittance);
        return any(greaterThan(transmittance, vec3(1e-4)));
    }
    transmittance = vec3(0.0);
    return false;
}

void main() {
    ivec2 rtPx = ivec2(gl_LaunchIDEXT.xy);
    ivec2 rtDim = ivec2(gl_LaunchSizeEXT.xy);
    ivec2 imgDim = imageSize(hwrt_direct_img);
    if (rtPx.x >= rtDim.x || rtPx.y >= rtDim.y || rtPx.x >= imgDim.x || rtPx.y >= imgDim.y) return;

    ivec2 gbDim = max(ivec2(cam.screenSize.xy + 0.5), ivec2(1));
    uint idx = hwrtPixelIndex(rtPx, rtDim);

#if HWRT_ACTIVE == 0
    return;
#endif

    HwrtGBufferSample gb = hwrtUnpackGBuffer(rtPx, rtDim);

    // Sky & first-person hand pixels: invalidate temporal history (WRITE-ONLY on [idx]).
    if (gb.isSky || gb.isHand) {
        HwrtHistoryItem emptyHist;
        emptyHist.directHistAndLen = vec4(0.0);
        emptyHist.giHistAndVar = vec4(0.0);
        emptyHist.reflHistAndM2 = vec4(0.0);
        emptyHist.prevRelPosAndDepth = vec4(0.0);
        hwrtHistory.items[idx] = emptyHist;
        hwrtMeta.prevNormalAndSun[idx] = vec4(0.0, 1.0, 0.0, 1.0);
        return;
    }

    // Load ray0 handoff data for this RT pixel.
    vec4 rawDirectAndSun  = imageLoad(hwrt_direct_img, rtPx);
    vec4 accGiAndPrevVar  = imageLoad(hwrt_gi_img, rtPx);
    vec4 accReflAndConf   = imageLoad(hwrt_refl_img, rtPx);
    vec4 prevDirectAndLen = imageLoad(hwrt_aux_img, rtPx);

    vec3 handheldIrrad = hwrtSanitize(rawDirectAndSun.rgb);
    float accSun       = clamp(hwrtSanitizeFloat(rawDirectAndSun.a), 0.0, 1.0);
    vec3 accGi         = hwrtSanitize(accGiAndPrevVar.rgb);
    float prevVar      = hwrtSanitizeNonNeg(accGiAndPrevVar.a);
    vec3 accRefl       = hwrtSanitize(accReflAndConf.rgb);
    vec3 prevDirect    = hwrtSanitize(prevDirectAndLen.rgb);
    float prevLen      = hwrtSanitizeNonNeg(prevDirectAndLen.a);

    // 1) ReSTIR DI Spatial Reuse in RT-grid space (strictly READ-ONLY on current reservoir buffer).
    HwrtReservoir merged = hwrtLoadCurrReservoir(idx);
    if (!hwrtIsValidReservoir(merged)) {
        merged = hwrtReservoirEmpty();
    }

    uint rng = hwrtInitRng(uvec2(rtPx), cam.frameId, 0x2468ace1u);

    if (HWRT_RESTIR_SPATIAL_SAMPLES > 0 && hwrtLightBvhCount() > 0u) {
        // Initialize from center pixel's reservoir; cap dead center M <= 1 to prevent halo darkening.
        HwrtReservoir spatialRes = hwrtReservoirEmpty();
        if (hwrtIsValidReservoir(merged)) {
            if (merged.state.z > 0.0) {
                hwrtReservoirMerge(spatialRes, merged, merged.state.w, 0.0);
            } else {
                spatialRes.state.y += min(merged.state.y, 1.0);
            }
        }

        // Scale screen-space reuse radius proportionally to RT dispatch scale (e.g. 0.5x in half-res).
        float rtScale = float(rtDim.x) / max(float(gbDim.x), 1.0);
        float spatialRadius = max(HWRT_RESTIR_SPATIAL_RADIUS * rtScale, 2.0);
        float baseAngle = hwrtRand(rng) * HWRT_TWO_PI;
        const float goldenAngle = 2.39996323;

        for (int s = 0; s < HWRT_RESTIR_SPATIAL_SAMPLES; s++) {
            float frac = (float(s) + hwrtRand(rng)) / float(HWRT_RESTIR_SPATIAL_SAMPLES);
            float radius = sqrt(frac) * spatialRadius;
            float angle = baseAngle + float(s) * goldenAngle;
            ivec2 offset = ivec2(round(vec2(cos(angle), sin(angle)) * radius));
            if (offset.x == 0 && offset.y == 0) continue;

            ivec2 nPx = clamp(rtPx + offset, ivec2(0), rtDim - ivec2(1));
            float nDist;
            vec3 nNorm;
            if (!hwrtFetchDepthAndNormal(nPx, rtDim, nDist, nNorm)) continue;
            if (!hwrtIsNeighborCompatible(gb.viewDist, gb.worldNormal, nDist, nNorm)) continue;

            uint nIdx = hwrtPixelIndex(nPx, rtDim);
            HwrtReservoir nRes = hwrtLoadCurrReservoir(nIdx);
            // Skip occluded/zeroed neighbor reservoirs so shadowed neighbors never darken lit edges.
            if (!hwrtIsValidReservoir(nRes) || !(nRes.state.z > 0.0)) continue;

            nRes.state.y = min(nRes.state.y, HWRT_RESTIR_MAX_M);
            vec2 nQuadUv = unpackUnorm2x16(nRes.sampleInfo.z);
            vec3 lPos, lNorm, lRad;
            float lArea, lPow;
            if (!hwrtReconstructLightSample(nRes.sampleInfo.x, nRes.sampleInfo.y, nQuadUv,
                                            lPos, lNorm, lRad, lArea, lPow)) {
                continue;
            }

            vec3 contribAtCenter = hwrtEvaluateLightContribution(gb.rayOrigin, gb.worldNormal,
                                                                 lPos, lNorm, lRad, lArea);
            float newTargetPdf = hwrtLuminance(contribAtCenter);
            if (!(newTargetPdf > 1e-6)) continue;
            hwrtReservoirMerge(spatialRes, nRes, newTargetPdf, hwrtRand(rng));
        }

        hwrtReservoirFinalize(spatialRes);
        merged = spatialRes;
    }

    // 2) Evaluate final ReSTIR DI colored blocklight with bias-free visibility check.
    vec3 directBlocklight = vec3(0.0);
    if (hwrtIsValidReservoir(merged) && merged.state.z > 0.0) {
        vec2 selQuadUv = unpackUnorm2x16(merged.sampleInfo.z);
        vec3 lPos, lNorm, lRad;
        float lArea, lPow;
        if (hwrtReconstructLightSample(merged.sampleInfo.x, merged.sampleInfo.y, selQuadUv,
                                       lPos, lNorm, lRad, lArea, lPow)) {
            vec3 contrib = hwrtEvaluateLightContribution(gb.rayOrigin, gb.worldNormal,
                                                         lPos, lNorm, lRad, lArea);
            if (hwrtLuminance(contrib) > 1e-5) {
                vec3 toLight = lPos - gb.rayOrigin;
                float lDist = length(toLight);
                if (lDist > 0.01) {
                    vec3 wi = toLight / lDist;
                    float pullback = hwrtEmitterShadowPullback(lNorm, wi);
                    vec3 trans;
                    if (hwrtRay1TraceShadow(gb.rayOrigin, wi, 0.002,
                                            max(lDist - pullback, 0.02),
                                            merged.sampleInfo.x, merged.sampleInfo.y, trans)) {
                        directBlocklight = contrib * (merged.state.z * HWRT_BLOCKLIGHT_INTENSITY) * trans;
                        directBlocklight = min(hwrtSanitize(directBlocklight), vec3(18.0));
                    }
                }
            }
        }
    }

    // Combine shadowed colored blocklight + handheld dynamic shadowed light.
    vec3 currDirect = hwrtSanitize(directBlocklight + handheldIrrad);

    // 3) SVGF Temporal Accumulation & Variance Moments.
    bool hasHistory = (prevLen > 0.001) && !gb.isHand;
    float histLen = hasHistory ? min(prevLen + 1.0, 24.0) : 1.0;
    float alphaDirect = hasHistory ? max(1.0 / histLen, 0.08) : 1.0;

    float lPrev = hwrtLuminance(prevDirect);
    float lCurr = hwrtLuminance(currDirect);
    if (hasHistory) {
        // React quickly to dynamic light placement, removal, or shadow transitions.
        float relChange = abs(lCurr - lPrev) / max(max(lCurr, lPrev), 0.18);
        alphaDirect = mix(alphaDirect, min(alphaDirect * 2.6, 0.36), smoothstep(0.60, 1.75, relChange));
    }

    vec3 accDirect = hasHistory ? mix(prevDirect, currDirect, alphaDirect) : currDirect;

    float giLuma = hwrtLuminance(accGi);
    float prevMean = lPrev + giLuma;
    float currMean = lCurr + giLuma;
    float newMean = hwrtLuminance(accDirect) + giLuma;
    float instVar = max((currMean - prevMean) * (currMean - newMean), 0.0);
    float newVar = hasHistory ? mix(prevVar, instVar, alphaDirect) : max(instVar, 0.45);
    newVar = clamp(hwrtSanitizeNonNeg(newVar), 0.0, 32.0);

    // Elevate variance briefly after disocclusion so A-Trous smooths freshly revealed surfaces.
    float outVar = (histLen < 4.0) ? max(newVar, 0.32 / max(histLen, 1.0)) : newVar;
    float newM2 = hwrtSanitizeNonNeg(newMean * newMean + newVar);

    // 4) Write temporally accumulated images for A-Trous spatial denoiser.
    imageStore(hwrt_direct_img, rtPx, vec4(hwrtSanitize(accDirect), accSun));
    imageStore(hwrt_gi_img,     rtPx, vec4(hwrtSanitize(accGi), hwrtSanitizeNonNeg(outVar)));

    // 5) Write updated temporal history & surface metadata (WRITE-ONLY on [idx]).
    HwrtHistoryItem nextHist;
    nextHist.directHistAndLen   = vec4(hwrtSanitize(accDirect), histLen);
    nextHist.giHistAndVar       = vec4(hwrtSanitize(accGi), newVar);
    nextHist.reflHistAndM2      = vec4(hwrtSanitize(accRefl), newM2);
    nextHist.prevRelPosAndDepth = vec4(hwrtSanitizeSigned(gb.worldPos - cam.cameraPos.xyz), gb.viewDist);
    hwrtHistory.items[idx] = nextHist;
    hwrtMeta.prevNormalAndSun[idx] = vec4(gb.worldNormal, accSun);
}

#endif // HWRT_PASS_RAY1_RGEN_GLSL
