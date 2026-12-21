#ifndef HWRT_PASS_RAY0_RGEN_GLSL
#define HWRT_PASS_RAY0_RGEN_GLSL

#define HWRT_STAGE_RT
#define HWRT_STAGE_RGEN
#define HWRT_USE_LIGHT_BVH

#include "../hwrt_settings.glsl"
#include "../hwrt_bindings.glsl"
#include "../hwrt_common.glsl"
#include "../hwrt_light_bvh.glsl"
#include "../hwrt_restir.glsl"

layout(location = 0) rayPayloadEXT HwrtSurfacePayload surfacePayload;
layout(location = 1) rayPayloadEXT HwrtShadowPayload  shadowPayload;

// Trace a surface hit ray (Hit Group 0, Miss 0).
HwrtSurfacePayload hwrtTraceSurface(vec3 origin, vec3 dir, float tMin, float tMax) {
    surfacePayload.hitT = -1.0;
    surfacePayload.geometryKey = 0u;
    surfacePayload.primitiveId = 0u;
    surfacePayload.barycentrics = vec2(0.0);
    surfacePayload.flags = 0u;
    traceRayEXT(acc, gl_RayFlagsNoneEXT, 0xFFu, 0u, 0u, 0u,
                origin, tMin, dir, tMax, 0);
    return surfacePayload;
}

// Trace a visibility / shadow ray (Hit Group 1, Miss 1) with cutout + stained-glass tint.
bool hwrtTraceShadow(vec3 origin, vec3 dir, float tMin, float tMax,
                     uint skipGeom, uint skipQuad, uint shadowFlags,
                     out vec3 transmittance) {
    shadowPayload.transmittance = vec3(1.0);
    shadowPayload.flags = shadowFlags & ~HWRT_SHADOW_FLAG_MISSED;
    shadowPayload.skipGeom = skipGeom;
    shadowPayload.skipQuad = skipQuad;

    const uint rayFlags = gl_RayFlagsTerminateOnFirstHitEXT | gl_RayFlagsSkipClosestHitShaderEXT;
    traceRayEXT(acc, rayFlags, 0xFFu, 1u, 0u, 1u,
                origin, tMin, dir, tMax, 1);

    if ((shadowPayload.flags & HWRT_SHADOW_FLAG_MISSED) != 0u) {
        transmittance = hwrtSanitize(shadowPayload.transmittance);
        return any(greaterThan(transmittance, vec3(1e-4)));
    }
    transmittance = vec3(0.0);
    return false;
}

// 2x2 bilinear reprojected history lookup in RT-grid space (strictly READ-ONLY on hwrtHistory & hwrtMeta).
bool hwrtFetchTemporalHistory(HwrtGBufferSample gb, ivec2 rtDim,
                              out vec3 prevDirect, out vec3 prevGi, out vec3 prevRefl,
                              out float prevSun, out float prevLen, out float prevVar,
                              out ivec2 bestPrevPx) {
    prevDirect = vec3(0.0);
    prevGi = vec3(0.0);
    prevRefl = vec3(0.0);
    prevSun = 1.0;
    prevLen = 0.0;
    prevVar = 0.35;
    bestPrevPx = ivec2(-1);

    if (cam.frameId == 0u || gb.isHand) return false;

    vec2 prevUv;
    if (!hwrtReprojectPrevUV(gb.worldPos, gb.isJittered, prevUv)) return false;

    vec2 prevPosF = prevUv * vec2(rtDim) - 0.5;
    ivec2 basePx = ivec2(floor(prevPosF));
    vec2 f = clamp(prevPosF - vec2(basePx), vec2(0.0), vec2(1.0));

    // Compare in previous-camera-relative space to preserve precision at huge world coords.
    vec3 currRelPrevCam = (gb.worldPos - cam.cameraPos.xyz) + (cam.cameraPos.xyz - cam.prevCameraPos.xyz);
    float posThresh = max(0.09 * gb.viewDist, 0.16);

    float wSum = 0.0;
    float bestTapW = -1.0;

    for (int dy = 0; dy <= 1; dy++) {
        for (int dx = 0; dx <= 1; dx++) {
            ivec2 tapPx = basePx + ivec2(dx, dy);
            if (tapPx.x < 0 || tapPx.y < 0 || tapPx.x >= rtDim.x || tapPx.y >= rtDim.y) {
                continue;
            }
            uint tapIdx = hwrtPixelIndex(tapPx, rtDim);
            HwrtHistoryItem h = hwrtHistory.items[tapIdx];
            float tapLen = hwrtSanitizeNonNeg(h.directHistAndLen.a);
            if (tapLen <= 0.0) continue;

            float tapDist = hwrtSanitizeNonNeg(h.prevRelPosAndDepth.w);
            vec4 meta = hwrtMeta.prevNormalAndSun[tapIdx];
            vec3 tapNorm = hwrtSafeNormalize(meta.xyz, vec3(0.0));
            if (dot(tapNorm, gb.worldNormal) < 0.85) continue;

            vec3 posDelta = currRelPrevCam - hwrtSanitizeSigned(h.prevRelPosAndDepth.xyz);
            if (length(posDelta) > posThresh) continue;
            if (abs(tapDist - gb.viewDist) > max(0.07 * gb.viewDist, 0.12)) continue;

            float bw = ((dx == 0) ? (1.0 - f.x) : f.x) * ((dy == 0) ? (1.0 - f.y) : f.y);
            bw = max(bw, 1e-4);

            prevDirect += hwrtSanitize(h.directHistAndLen.rgb) * bw;
            prevGi     += hwrtSanitize(h.giHistAndVar.rgb) * bw;
            prevRefl   += hwrtSanitize(h.reflHistAndM2.rgb) * bw;
            prevSun    += clamp(hwrtSanitizeFloat(meta.w), 0.0, 1.0) * bw;
            prevLen    += tapLen * bw;
            prevVar    += hwrtSanitizeNonNeg(h.giHistAndVar.a) * bw;
            wSum += bw;

            if (bw > bestTapW) {
                bestTapW = bw;
                bestPrevPx = tapPx;
            }
        }
    }

    if (wSum <= 1e-4) return false;
    float invW = 1.0 / wSum;
    prevDirect *= invW;
    prevGi     *= invW;
    prevRefl   *= invW;
    prevSun    *= invW;
    prevLen    *= invW;
    prevVar    *= invW;
    return true;
}

// Handheld dynamic shadowed light (main hand + off hand).
vec3 hwrtEvaluateHandheldLight(HwrtGBufferSample gb, inout uint rng) {
#if HWRT_HANDHELD_LIGHT == 1
    if (gb.isHand) return vec3(0.0);

    vec3 total = vec3(0.0);
    vec3 camRight = hwrtSafeNormalize(cam.viewInverse[0].xyz, vec3(1.0, 0.0, 0.0));
    vec3 camUp    = hwrtSafeNormalize(cam.viewInverse[1].xyz, vec3(0.0, 1.0, 0.0));
    vec3 camFwd   = hwrtSafeNormalize(-cam.viewInverse[2].xyz, vec3(0.0, 0.0, -1.0));

    for (int handIdx = 0; handIdx < 2; handIdx++) {
        vec4 held = (handIdx == 0) ? cam.heldLightMain : cam.heldLightOff;
        float strength = clamp(hwrtSanitizeNonNeg(held.a), 0.0, 2.0);
        if (strength <= 0.001) continue;

        vec3 heldColor = hwrtSanitize(held.rgb);
        if (hwrtLuminance(heldColor) <= 1e-4) {
            heldColor = vec3(1.0, 0.62, 0.30);
        }

        float sideSign = (handIdx == 0) ? 1.0 : -1.0;
        vec3 jitter = (hwrtRand3(rng) - 0.5) * 0.14;
        vec3 lightPos = cam.cameraPos.xyz
                      + camRight * (0.28 * sideSign)
                      + camUp * (-0.22)
                      + camFwd * 0.35
                      + jitter;

        vec3 toLight = lightPos - gb.rayOrigin;
        float distSq = dot(toLight, toLight);
        float dist = sqrt(max(distSq, 1e-6));
        if (dist > 28.0) continue;

        vec3 wi = toLight / dist;
        float wrapNdotL = clamp(dot(gb.worldNormal, wi) * 0.85 + 0.15, 0.0, 1.0);
        if (wrapNdotL <= 0.01) continue;

        float rangeFade = 1.0 - smoothstep(14.0, 28.0, dist);
        float atten = rangeFade / (distSq + 0.42);
        vec3 unshadowed = heldColor * (strength * wrapNdotL * atten * 2.6);
        if (hwrtLuminance(unshadowed) <= 1e-4) continue;

        vec3 trans;
        float tMax = max(dist - 0.14, 0.002);
        uint sFlags = HWRT_SHADOW_FLAG_SKIP_NEAR_ENTITY | HWRT_SHADOW_FLAG_ALLOW_TRANSLUCENT;
        if (hwrtTraceShadow(gb.rayOrigin, wi, 0.002, tMax, 0xffffffffu, 0xffffffffu, sFlags, trans)) {
            total += unshadowed * trans;
        }
    }
    return hwrtSanitize(total * HWRT_HANDHELD_INTENSITY);
#else
    return vec3(0.0);
#endif
}

// Evaluate 1-bounce colored GI (emissive + sunlit bounce + Light BVH bounce + sky bounce).
vec3 hwrtTraceOneBounceGI(HwrtGBufferSample gb, inout uint rng) {
#if HWRT_GI_ENABLE == 1
    if (gb.isHand) {
        return vec3(0.0);
    }

    vec3 giDir = hwrtSampleCosineHemisphere(gb.worldNormal, hwrtRand2(rng));
    if (dot(giDir, gb.geoNormal) < 0.02) {
        giDir = hwrtSafeNormalize(giDir - 2.0 * dot(giDir, gb.geoNormal) * gb.geoNormal, gb.geoNormal);
    }

    float maxGiDist = min(HWRT_MAX_DISTANCE, 96.0);
    HwrtSurfacePayload hit = hwrtTraceSurface(gb.rayOrigin, giDir, 0.002, maxGiDist);

    if (hit.hitT < 0.0) {
        return hwrtSanitize(hwrtEvaluateSkyMiss(giDir, false) * (0.48 * HWRT_GI_INTENSITY));
    }

    uint hitSlot = hwrtGeometrySlot(hit.geometryKey);
    uint hitQuad = hit.primitiveId >> 1u;
    float hitQuadArea = 1.0;
    float bvhPow = hwrtIsEntityGeom(hit.geometryKey) ? 0.0 : hwrtLookupEmitterPower(hitSlot, hitQuad, hitQuadArea);

    HwrtHitSurface surf = hwrtDecodeHitSurface(hit.geometryKey, hit.primitiveId, hit.barycentrics, bvhPow, hitQuadArea);
    vec3 hitPos = gb.rayOrigin + giDir * hit.hitT;
    if (dot(surf.normal, -giDir) < 0.0) {
        surf.normal = -surf.normal;
    }
    vec3 hitOrigin = hitPos + surf.normal * max(0.014, 0.0006 * hit.hitT);

    // Subtle capped emissive bounce (ReSTIR DI handles direct emitter energy cleanly).
    vec3 bounceRad = min(surf.emission, vec3(1.6)) * 0.22;

    // 1) Hardware sun/End directional bounce shadow ray -> true colored sunlight bounce!
    // Skip shadow ray on deep-cave hits where skyLight <= 0.02 (Overworld).
    bool hasSky = (cam.flags & 4u) != 0u;
    bool allowDirectional = (hasSky || cam.world_type == 2u) && (cam.world_type != 1u)
                         && (surf.skyLight > 0.02 || cam.world_type == 2u);
    if (allowDirectional) {
        vec3 sDir = hwrtSafeNormalize(cam.sunDir.xyz, vec3(0.0, 1.0, 0.0));
        float hitNdotS = max(dot(surf.normal, sDir), 0.0);
        if (hitNdotS > 0.01) {
            vec3 sunRad = hwrtEvaluateSunRadiance();
            if (hwrtLuminance(sunRad) > 1e-4) {
                vec3 trans;
                if (hwrtTraceShadow(hitOrigin, sDir, 0.002, HWRT_MAX_DISTANCE,
                                    0xffffffffu, 0xffffffffu, HWRT_SHADOW_FLAG_ALLOW_TRANSLUCENT, trans)) {
                    bounceRad += surf.linearAlbedo * sunRad * trans * (hitNdotS * HWRT_INV_PI);
                }
            }
        }
    }

    // 2) Light BVH bounce sample -> skip BVH walk + shadow ray on outdoor hits far from blocklights!
    if (hwrtLightBvhCount() > 0u && (surf.blockLight > 0.04 || cam.world_type == 1u)) {
        HwrtLightSample bLight;
        if (hwrtSampleLightBvh(hitOrigin, surf.normal, hwrtRand3(rng), bLight)) {
            vec3 contrib = hwrtEvaluateLightContribution(hitOrigin, surf.normal,
                                                         bLight.position, bLight.normal,
                                                         bLight.radiance, bLight.area);
            if (hwrtLuminance(contrib) > 1e-4 && bLight.discretePdf > 1e-6) {
                vec3 toL = bLight.position - hitOrigin;
                float lDist = length(toL);
                if (lDist > 0.02) {
                    vec3 wi = toL / lDist;
                    float pullback = hwrtEmitterShadowPullback(bLight.normal, wi);
                    vec3 trans;
                    if (hwrtTraceShadow(hitOrigin, wi, 0.002, max(lDist - pullback, 0.02),
                                        bLight.geomSlot, bLight.quadIdx, HWRT_SHADOW_FLAG_ALLOW_TRANSLUCENT, trans)) {
                        vec3 est = min(contrib / max(bLight.discretePdf, 1e-4), vec3(6.5));
                        bounceRad += surf.linearAlbedo * est * trans * (HWRT_BLOCKLIGHT_INTENSITY * HWRT_INV_PI);
                    }
                }
            }
        }
    }

    // 3) Soft ambient sky / dimension bounce on shaded surfaces (caves stay skyLight == 0).
    if (cam.world_type == 0u && hasSky && surf.skyLight > 0.01) {
        bounceRad += surf.linearAlbedo * hwrtSanitize(cam.skyColor.rgb) * (surf.skyLight * 0.24);
    } else if (cam.world_type == 1u) {
        bounceRad += surf.linearAlbedo * max(hwrtSanitize(cam.fogColor.rgb), vec3(0.12, 0.035, 0.02)) * 0.22;
    } else if (cam.world_type == 2u) {
        bounceRad += surf.linearAlbedo * max(hwrtSanitize(cam.skyColor.rgb), vec3(0.055, 0.032, 0.095)) * 0.28;
    }

    return hwrtSanitize(min(bounceRad, vec3(8.0)) * HWRT_GI_INTENSITY);
#else
    return vec3(0.0);
#endif
}

// Optional HWRT GGX reflections (smoothnessD > 0.22).
// Returns conf == 0.0 on TLAS miss so Complementary's clouds/stars/aurora/sky own misses cleanly.
vec4 hwrtTraceReflection(HwrtGBufferSample gb, inout uint rng) {
#if HWRT_REFLECTIONS == 1
    if (gb.isHand || gb.smoothness <= 0.22) {
        return vec4(0.0);
    }

    float roughness = clamp(1.0 - gb.smoothness, 0.02, 0.78);
    vec3 halfVec = hwrtSampleGgxNormal(gb.worldNormal, roughness, hwrtRand2(rng));
    vec3 reflDir = reflect(-gb.viewDir, halfVec);
    if (dot(reflDir, gb.geoNormal) <= 0.01) {
        reflDir = reflect(-gb.viewDir, gb.geoNormal);
    }
    reflDir = hwrtSafeNormalize(reflDir, gb.geoNormal);

    HwrtSurfacePayload hit = hwrtTraceSurface(gb.rayOrigin, reflDir, 0.003, HWRT_MAX_DISTANCE);
    if (hit.hitT < 0.0) {
        return vec4(0.0);
    }

    uint hitSlot = hwrtGeometrySlot(hit.geometryKey);
    uint hitQuad = hit.primitiveId >> 1u;
    float hitQuadArea = 1.0;
    float bvhPow = hwrtIsEntityGeom(hit.geometryKey) ? 0.0 : hwrtLookupEmitterPower(hitSlot, hitQuad, hitQuadArea);

    HwrtHitSurface surf = hwrtDecodeHitSurface(hit.geometryKey, hit.primitiveId, hit.barycentrics, bvhPow, hitQuadArea);
    vec3 hitPos = gb.rayOrigin + reflDir * hit.hitT;
    if (dot(surf.normal, -reflDir) < 0.0) {
        surf.normal = -surf.normal;
    }
    vec3 hitOrigin = hitPos + surf.normal * max(0.014, 0.0006 * hit.hitT);

    // Full emitter glow in reflections (torches, lava, lanterns, portals).
    vec3 radiance = surf.emission * 1.35;

    // Direct sunlight / End directional light on reflected surface (gated on skyLight).
    bool hasSky = (cam.flags & 4u) != 0u;
    bool allowDirectional = (hasSky || cam.world_type == 2u) && (cam.world_type != 1u)
                         && (surf.skyLight > 0.02 || cam.world_type == 2u);
    if (allowDirectional) {
        vec3 sDir = hwrtSafeNormalize(cam.sunDir.xyz, vec3(0.0, 1.0, 0.0));
        float hitNdotS = max(dot(surf.normal, sDir), 0.0);
        if (hitNdotS > 0.01) {
            vec3 sunRad = hwrtEvaluateSunRadiance();
            if (hwrtLuminance(sunRad) > 1e-4) {
                vec3 trans;
                if (hwrtTraceShadow(hitOrigin, sDir, 0.002, HWRT_MAX_DISTANCE,
                                    0xffffffffu, 0xffffffffu, HWRT_SHADOW_FLAG_ALLOW_TRANSLUCENT, trans)) {
                    radiance += surf.linearAlbedo * sunRad * trans * (hitNdotS * 0.72);
                }
            }
        }
    }

    // Colored blocklight on reflected surface (gated on blockLight to skip BVH on sunlit terrain).
    vec3 reflBlock = vec3(0.0);
    if (hwrtLightBvhCount() > 0u && (surf.blockLight > 0.04 || cam.world_type == 1u)) {
        HwrtLightSample rLight;
        if (hwrtSampleLightBvh(hitOrigin, surf.normal, hwrtRand3(rng), rLight)) {
            vec3 contrib = hwrtEvaluateLightContribution(hitOrigin, surf.normal,
                                                         rLight.position, rLight.normal,
                                                         rLight.radiance, rLight.area);
            if (hwrtLuminance(contrib) > 1e-4 && rLight.discretePdf > 1e-6) {
                vec3 toL = rLight.position - hitOrigin;
                float lDist = length(toL);
                if (lDist > 0.02) {
                    vec3 wi = toL / lDist;
                    float pullback = hwrtEmitterShadowPullback(rLight.normal, wi);
                    vec3 trans;
                    if (hwrtTraceShadow(hitOrigin, wi, 0.002, max(lDist - pullback, 0.02),
                                        rLight.geomSlot, rLight.quadIdx, HWRT_SHADOW_FLAG_ALLOW_TRANSLUCENT, trans)) {
                        reflBlock = min(contrib / max(rLight.discretePdf, 1e-4), vec3(8.0)) * trans;
                    }
                }
            }
        }
    }
    vec3 fallbackWarm = vec3(1.0, 0.66, 0.34) * (surf.blockLight * surf.blockLight * 0.45);
    radiance += surf.linearAlbedo * max(reflBlock * HWRT_BLOCKLIGHT_INTENSITY, fallbackWarm);

    // Ambient sky / dimension fill on reflected surface (no false sky glow in deep caves).
    if (cam.world_type == 0u && hasSky) {
        radiance += surf.linearAlbedo * hwrtSanitize(cam.skyColor.rgb) * (0.02 + 0.48 * surf.skyLight);
    } else if (cam.world_type == 1u) {
        radiance += surf.linearAlbedo * max(hwrtSanitize(cam.fogColor.rgb), vec3(0.14, 0.04, 0.025)) * 0.55;
    } else if (cam.world_type == 2u) {
        radiance += surf.linearAlbedo * max(hwrtSanitize(cam.skyColor.rgb), vec3(0.055, 0.032, 0.095)) * 0.45;
    }

    float hitConf = clamp(1.0 - hit.hitT / HWRT_MAX_DISTANCE, 0.15, 1.0);
    return vec4(hwrtSanitize(radiance), hitConf);
#else
    return vec4(0.0);
#endif
}

void main() {
    ivec2 rtPx = ivec2(gl_LaunchIDEXT.xy);
    ivec2 rtDim = ivec2(gl_LaunchSizeEXT.xy);
    ivec2 imgDim = imageSize(hwrt_direct_img);
    if (rtPx.x >= rtDim.x || rtPx.y >= rtDim.y || rtPx.x >= imgDim.x || rtPx.y >= imgDim.y) return;

    uint idx = hwrtPixelIndex(rtPx, rtDim);

#if HWRT_ACTIVE == 0
    hwrtStoreCurrReservoir(idx, hwrtReservoirEmpty());
    imageStore(hwrt_direct_img, rtPx, vec4(0.0, 0.0, 0.0, 1.0));
    imageStore(hwrt_gi_img, rtPx, vec4(0.0));
    imageStore(hwrt_refl_img, rtPx, vec4(0.0));
    imageStore(hwrt_aux_img, rtPx, vec4(0.0));
    return;
#endif

    HwrtGBufferSample gb = hwrtUnpackGBuffer(rtPx, rtDim);

    // Early-out sky & first-person hand pixels cleanly (ray1 clears hwrtHistory/hwrtMeta race-free).
    if (gb.isSky || gb.isHand) {
        hwrtStoreCurrReservoir(idx, hwrtReservoirEmpty());
        imageStore(hwrt_direct_img, rtPx, vec4(0.0, 0.0, 0.0, 1.0));
        imageStore(hwrt_gi_img, rtPx, vec4(0.0));
        imageStore(hwrt_refl_img, rtPx, vec4(0.0));
        imageStore(hwrt_aux_img, rtPx, vec4(0.0));
        return;
    }

    uint rng = hwrtInitRng(uvec2(rtPx), cam.frameId, 0x13579bdfu);

    // 1) Read-only 2x2 bilinear reprojected history lookup in RT-grid space (zero data race with ray1!).
    vec3 prevDirect, prevGi, prevRefl;
    float prevSun, prevLen, prevVar;
    ivec2 bestPrevPx;
    bool hasHistory = hwrtFetchTemporalHistory(gb, rtDim,
                                               prevDirect, prevGi, prevRefl,
                                               prevSun, prevLen, prevVar, bestPrevPx);

    // 2) ReSTIR DI: Initial Light BVH candidate sampling + visibility + temporal reuse.
    HwrtReservoir res = hwrtReservoirEmpty();
    if (hwrtLightBvhCount() > 0u) {
        vec3 selPos = vec3(0.0);
        vec3 selNorm = vec3(0.0, 1.0, 0.0);
        uint selGeom = 0xffffffffu;
        uint selQuad = 0xffffffffu;

        for (int c = 0; c < HWRT_RESTIR_CANDIDATES; c++) {
            HwrtLightSample cand;
            if (!hwrtSampleLightBvh(gb.rayOrigin, gb.worldNormal, hwrtRand3(rng), cand)) {
                res.state.y += 1.0;
                continue;
            }
            vec3 contrib = hwrtEvaluateLightContribution(gb.rayOrigin, gb.worldNormal,
                                                         cand.position, cand.normal,
                                                         cand.radiance, cand.area);
            float targetPdf = hwrtLuminance(contrib);
            float risWeight = (targetPdf > 1e-6 && cand.discretePdf > 1e-7)
                ? (targetPdf / cand.discretePdf) : 0.0;

            if (hwrtReservoirUpdate(res, cand.geomSlot, cand.quadIdx, cand.quadUV,
                                    cand.discretePdf, cand.power, targetPdf, risWeight, hwrtRand(rng))) {
                selPos = cand.position;
                selNorm = cand.normal;
                selGeom = cand.geomSlot;
                selQuad = cand.quadIdx;
            }
        }
        hwrtReservoirFinalize(res);

        // Verify visibility of winning initial candidate before temporal reuse.
        if (res.state.z > 0.0 && selGeom != 0xffffffffu) {
            vec3 toLight = selPos - gb.rayOrigin;
            float lDist = length(toLight);
            if (lDist > 0.01) {
                vec3 wi = toLight / lDist;
                float pullback = hwrtEmitterShadowPullback(selNorm, wi);
                vec3 trans;
                bool vis = hwrtTraceShadow(gb.rayOrigin, wi, 0.002, max(lDist - pullback, 0.02),
                                           selGeom, selQuad, HWRT_SHADOW_FLAG_ALLOW_TRANSLUCENT, trans);
                if (!vis) {
                    res.state.x = 0.0;
                    res.state.z = 0.0;
                }
            }
        }

        // Temporal reservoir reuse from previous frame's validated RT pixel.
        if (hasHistory && bestPrevPx.x >= 0) {
            uint prevIdx = hwrtPixelIndex(bestPrevPx, rtDim);
            HwrtReservoir prevRes = hwrtLoadPrevReservoir(prevIdx);
            bool prevWon = false;
            vec3 winPos = vec3(0.0);
            vec3 winNorm = vec3(0.0, 1.0, 0.0);
            uint winGeom = 0xffffffffu;
            uint winQuad = 0xffffffffu;

            if (hwrtIsValidReservoir(prevRes) && prevRes.state.z > 0.0) {
                prevRes.state.y = min(prevRes.state.y, HWRT_RESTIR_MAX_M);
                vec3 lPos, lNorm, lRad;
                float lArea, lPow;
                vec2 prevQuadUv = unpackUnorm2x16(prevRes.sampleInfo.z);
                if (hwrtReconstructLightSample(prevRes.sampleInfo.x, prevRes.sampleInfo.y, prevQuadUv,
                                               lPos, lNorm, lRad, lArea, lPow)) {
                    vec3 newContrib = hwrtEvaluateLightContribution(gb.rayOrigin, gb.worldNormal,
                                                                    lPos, lNorm, lRad, lArea);
                    float newTarget = hwrtLuminance(newContrib);
                    if (hwrtReservoirMerge(res, prevRes, newTarget, hwrtRand(rng))) {
                        prevWon = true;
                        winPos = lPos;
                        winNorm = lNorm;
                        winGeom = prevRes.sampleInfo.x;
                        winQuad = prevRes.sampleInfo.y;
                    }
                }
            }
            hwrtReservoirFinalize(res);

            // Validate visibility if temporal candidate won so occluded lights never poison history.
            if (prevWon && res.state.z > 0.0 && winGeom != 0xffffffffu) {
                vec3 toLight = winPos - gb.rayOrigin;
                float lDist = length(toLight);
                if (lDist > 0.01) {
                    vec3 wi = toLight / lDist;
                    float pullback = hwrtEmitterShadowPullback(winNorm, wi);
                    vec3 trans;
                    bool vis = hwrtTraceShadow(gb.rayOrigin, wi, 0.002, max(lDist - pullback, 0.02),
                                               winGeom, winQuad, HWRT_SHADOW_FLAG_ALLOW_TRANSLUCENT, trans);
                    if (!vis) {
                        res.state.x = 0.0;
                        res.state.z = 0.0;
                        res.state.y = min(res.state.y, 1.0);
                    }
                }
            }
        }

        // Prevent dead/occluded reservoirs from carrying huge M into future frames.
        if (res.state.z <= 0.0) {
            res.state.x = 0.0;
            res.state.z = 0.0;
            res.state.y = min(res.state.y, 1.0);
        }
    }
    hwrtStoreCurrReservoir(idx, res);

    // 3) Handheld dynamic shadowed light.
    vec3 handheldIrrad = hwrtEvaluateHandheldLight(gb, rng);

    // 4) Optional HWRT contact-hardening sun shadows (0.5-deg soft penumbra cone).
    float currSunVis = 1.0;
#if HWRT_SUN_SHADOWS == 1
    bool hasSkyFlag = (cam.flags & 4u) != 0u;
    if ((hasSkyFlag || cam.world_type == 2u) && cam.world_type != 1u) {
        vec3 sDir = hwrtSafeNormalize(cam.sunDir.xyz, vec3(0.0, 1.0, 0.0));
        if (dot(gb.geoNormal, sDir) > 0.01) {
            // cos(0.5 deg) = 0.999961923
            vec3 jitterDir = hwrtSampleCone(sDir, 0.99996192, hwrtRand2(rng));
            vec3 trans;
            bool sunLit = hwrtTraceShadow(gb.rayOrigin, jitterDir, 0.003, HWRT_MAX_DISTANCE,
                                          0xffffffffu, 0xffffffffu, HWRT_SHADOW_FLAG_ALLOW_TRANSLUCENT, trans);
            currSunVis = sunLit ? clamp(hwrtLuminance(trans), 0.0, 1.0) : 0.0;
        } else {
            currSunVis = 0.0;
        }
    }
#endif

    // 5) 1-Bounce Colored GI.
    vec3 currGi = hwrtTraceOneBounceGI(gb, rng);

    // 6) Optional HWRT GGX Reflections.
    vec4 currReflAndConf = hwrtTraceReflection(gb, rng);

    // Temporal accumulation of GI, Reflections, and Sun Shadow right here in ray0
    // (ray1 completes Direct temporal accumulation + writes hwrtHistory/hwrtMeta).
    float newHistLen = hasHistory ? min(prevLen + 1.0, 24.0) : 1.0;
    float alphaGi    = hasHistory ? max(1.0 / newHistLen, 0.05) : 1.0;
    float alphaSun   = hasHistory ? max(1.0 / newHistLen, 0.12) : 1.0;
    float alphaRefl  = hasHistory ? max(1.0 / newHistLen, mix(0.08, 0.28, gb.smoothness)) : 1.0;

    vec3 accGi   = hasHistory ? mix(prevGi, currGi, alphaGi) : currGi;
    float accSun = hasHistory ? mix(prevSun, currSunVis, alphaSun) : currSunVis;
    vec3 accRefl = (hasHistory && currReflAndConf.a > 0.01 && hwrtLuminance(prevRefl) > 1e-4)
        ? mix(prevRefl, currReflAndConf.rgb, alphaRefl)
        : currReflAndConf.rgb;

    // Handoff to ray1 (Group 1) across automatic Vulkanite RT memory barrier:
    //   hwrt_direct_img: (handheldIrrad.rgb, accSun)
    //   hwrt_gi_img:     (accGi.rgb, prevVar)
    //   hwrt_refl_img:   (accRefl.rgb, reflConf)
    //   hwrt_aux_img:    (prevDirect.rgb, hasHistory ? prevLen : 0.0)
    imageStore(hwrt_direct_img, rtPx, vec4(hwrtSanitize(handheldIrrad), clamp(accSun, 0.0, 1.0)));
    imageStore(hwrt_gi_img,     rtPx, vec4(hwrtSanitize(accGi), hasHistory ? hwrtSanitizeNonNeg(prevVar) : 0.5));
    imageStore(hwrt_refl_img,   rtPx, vec4(hwrtSanitize(accRefl), clamp(currReflAndConf.a, 0.0, 1.0)));
    imageStore(hwrt_aux_img,    rtPx, vec4(hwrtSanitize(prevDirect), hasHistory ? prevLen : 0.0));
}

#endif // HWRT_PASS_RAY0_RGEN_GLSL
