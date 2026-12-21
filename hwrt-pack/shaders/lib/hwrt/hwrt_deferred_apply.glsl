#ifndef HWRT_DEFERRED_APPLY_GLSL
#define HWRT_DEFERRED_APPLY_GLSL

#define HWRT_STAGE_IRIS_FRAG

#include "hwrt_settings.glsl"
#include "hwrt_bindings.glsl"
#include "hwrt_common.glsl"

// Returns the fraction of vanilla blocklight to retain for distant/unloaded chunks.
float GetHwrtVanillaFallbackScale() {
#if HWRT_ACTIVE == 1
    return clamp(float(HWRT_VANILLA_FALLBACK) * 0.01, 0.0, 1.0);
#else
    return 1.0;
#endif
}

#if HWRT_ACTIVE == 1
// Crisp 2x2 depth + world geometric-normal bilateral upsampler when HWRT runs at half-res.
// Falls straight through to a single texelFetch when rtDim == gbDim (full-res mode).
void hwrtBilateralSampleDeferred(ivec2 texelCoord, float z0, out vec4 outDirect, out vec4 outGi) {
    ivec2 rtDim = max(textureSize(hwrt_direct_sampler, 0), ivec2(1));
    ivec2 gbDim = max(textureSize(depthtex0, 0), ivec2(1));

    if (rtDim.x == gbDim.x && rtDim.y == gbDim.y) {
        ivec2 px = clamp(texelCoord, ivec2(0), rtDim - ivec2(1));
        outDirect = texelFetch(hwrt_direct_sampler, px, 0);
        outGi     = texelFetch(hwrt_gi_sampler, px, 0);
        return;
    }

    vec2 fRt = (vec2(texelCoord) + 0.5) * (vec2(rtDim) / vec2(gbDim)) - 0.5;
    ivec2 baseRt = ivec2(floor(fRt));
    vec2 frac = clamp(fRt - vec2(baseRt), vec2(0.0), vec2(1.0));

    float revZCenter = max(1.0 - z0, 1e-6);
    vec3 rawGeoCenter = texelFetch(colortex20, clamp(texelCoord, ivec2(0), gbDim - ivec2(1)), 0).rgb;
    vec3 gCenter = hwrtSafeNormalize(rawGeoCenter, vec3(0.0, 1.0, 0.0));

    vec4 dirSum = vec4(0.0);
    vec4 giSum  = vec4(0.0);
    float wSum  = 0.0;

    vec4 bestDir = vec4(0.0, 0.0, 0.0, 1.0);
    vec4 bestGi  = vec4(0.0);
    float bestScore = -1.0;

    for (int dy = 0; dy <= 1; dy++) {
        for (int dx = 0; dx <= 1; dx++) {
            ivec2 tapRt = clamp(baseRt + ivec2(dx, dy), ivec2(0), rtDim - ivec2(1));
            ivec2 tapGb = hwrtRtToGbPixel(tapRt, rtDim, gbDim);

            float zTap = texelFetch(depthtex0, tapGb, 0).r;
            if (zTap >= 0.999999 || zTap < 0.56 || !hwrtIsFinite(zTap)) continue;

            float revZTap = max(1.0 - zTap, 1e-6);
            float relDepth = abs(revZCenter - revZTap) / max(revZCenter, 1e-4);
            float wDepth = exp(-relDepth * 26.0);

            vec3 rawGeoTap = texelFetch(colortex20, tapGb, 0).rgb;
            vec3 gTap = hwrtSafeNormalize(rawGeoTap, gCenter);
            float ndotg = max(dot(gCenter, gTap), 0.0);
            float wNorm = pow(ndotg, 16.0) * smoothstep(0.55, 0.92, ndotg);

            float bw = ((dx == 0) ? (1.0 - frac.x) : frac.x) * ((dy == 0) ? (1.0 - frac.y) : frac.y);
            float w = max(bw, 1e-3) * wDepth * wNorm;

            vec4 tapDir = texelFetch(hwrt_direct_sampler, tapRt, 0);
            vec4 tapGi  = texelFetch(hwrt_gi_sampler, tapRt, 0);

            dirSum += tapDir * w;
            giSum  += tapGi * w;
            wSum   += w;

            float fallbackScore = wDepth * (0.25 + 0.75 * ndotg) * max(bw, 1e-3);
            if (fallbackScore > bestScore) {
                bestScore = fallbackScore;
                bestDir = tapDir;
                bestGi  = tapGi;
            }
        }
    }

    if (wSum > 1e-5) {
        float invW = 1.0 / wSum;
        outDirect = dirSum * invW;
        outGi     = giSum * invW;
    } else if (bestScore > 0.0) {
        outDirect = bestDir;
        outGi     = bestGi;
    } else {
        ivec2 nearestRt = clamp(ivec2(floor(fRt + 0.5)), ivec2(0), rtDim - ivec2(1));
        outDirect = texelFetch(hwrt_direct_sampler, nearestRt, 0);
        outGi     = texelFetch(hwrt_gi_sampler, nearestRt, 0);
    }
}
#endif

// Photonics-style deferred integration helper for Complementary deferred1.glsl.
// Note: Complementary's colortex0 (color) and colortex10 (oldAlbedo) are in
// gamma ~2.2 space prior to composite1.glsl, so HWRT linear radiance is blended
// in linear space and converted cleanly back to Complementary's working curve.
void ApplyHwrtDeferredLighting(
    inout vec3 color,
    vec3 oldAlbedo,
    vec3 playerPos,
    float z0,
    ivec2 texelCoord,
    out float hwrtLightMask
) {
    hwrtLightMask = 0.0;

#if HWRT_ACTIVE == 1
    if (z0 >= 1.0) return;
    // First-person hand keeps 100% Complementary vanilla lighting (no double-lighting).
    if (z0 < 0.56) return;

    float dist = length(playerPos);
    float distFade = 1.0 - smoothstep(HWRT_MAX_DISTANCE * 0.80, HWRT_MAX_DISTANCE, dist);
    if (distFade <= 1e-4) return;

    vec4 directSample = vec4(0.0, 0.0, 0.0, 1.0);
    vec4 giSample     = vec4(0.0);
    hwrtBilateralSampleDeferred(texelCoord, z0, directSample, giSample);

    vec3 directIrrad = max(directSample.rgb, vec3(0.0));
    directIrrad      = hwrtSoftKnee(hwrtSanitize(directIrrad), 1.6, 6.5);
    vec3 giIrrad     = hwrtSoftKnee(hwrtSanitize(giSample.rgb), 1.2, 4.5);

    vec3 linColor  = pow(max(hwrtSanitizeSigned(color), vec3(0.0)), vec3(2.2));
    vec3 linAlbedo = pow(clamp(hwrtSanitizeSigned(oldAlbedo), vec3(0.0), vec3(1.0)), vec3(2.2));

    // Optional contact-hardening HWRT sun shadow refinement (outdoor non-emissive surfaces only).
    #if HWRT_SUN_SHADOWS == 1
        float skyLightFactor = clamp(hwrtSanitizeNonNeg(texelFetch(colortex6, texelCoord, 0).b), 0.0, 1.0);
        #ifdef IRIS_FEATURE_FADE_VARIABLE
            skyLightFactor = (skyLightFactor > 0.50001) ? 1.0 : (skyLightFactor * 1.9999);
        #endif
        float rtSunVis = clamp(hwrtSanitizeFloat(directSample.a), 0.0, 1.0);
        float outdoorMask = smoothstep(0.05, 0.30, skyLightFactor);
        float nonEmissiveMask = 1.0 - smoothstep(0.9, 2.2, max(linColor.r, max(linColor.g, linColor.b)));
        float shadowMask = distFade * outdoorMask * nonEmissiveMask * 0.45;
        linColor *= mix(1.0, mix(0.60, 1.0, rtSunVis), shadowMask);
    #endif

    vec3 totalIrrad = (directIrrad + giIrrad) * distFade;
    // Physically grounded albedo-tinted micro-sheen so dark blocks stay crisp and deep.
    vec3 directGlow = directIrrad * mix(linAlbedo, vec3(0.03), 0.15) * (0.015 * distFade);

    linColor += totalIrrad * linAlbedo + directGlow;
    linColor = max(hwrtSanitizeSigned(linColor), vec3(0.0));

    color = pow(linColor, vec3(1.0 / 2.2));
    hwrtLightMask = clamp(hwrtLuminance(totalIrrad) * 1.45, 0.0, 1.0);
#endif
}

#endif // HWRT_DEFERRED_APPLY_GLSL
