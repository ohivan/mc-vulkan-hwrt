#ifndef HWRT_COMPOSITE_REFL_GLSL
#define HWRT_COMPOSITE_REFL_GLSL

#define HWRT_STAGE_IRIS_FRAG

#include "hwrt_settings.glsl"
#include "hwrt_bindings.glsl"
#include "hwrt_common.glsl"

#if HWRT_ACTIVE == 1 && HWRT_REFLECTIONS == 1
// Crisp 2x2 depth + world geometric-normal bilateral upsampler for half-res HWRT reflections.
vec4 hwrtBilateralSampleRefl(ivec2 texelCoord, float z1) {
    ivec2 rtDim = max(textureSize(hwrt_refl_sampler, 0), ivec2(1));
    ivec2 gbDim = max(textureSize(depthtex0, 0), ivec2(1));

    if (rtDim.x == gbDim.x && rtDim.y == gbDim.y) {
        return texelFetch(hwrt_refl_sampler, clamp(texelCoord, ivec2(0), rtDim - ivec2(1)), 0);
    }

    vec2 fRt = (vec2(texelCoord) + 0.5) * (vec2(rtDim) / vec2(gbDim)) - 0.5;
    ivec2 baseRt = ivec2(floor(fRt));
    vec2 frac = clamp(fRt - vec2(baseRt), vec2(0.0), vec2(1.0));

    float revZCenter = max(1.0 - z1, 1e-6);
    vec3 gCenter = hwrtSafeNormalize(texelFetch(colortex20, clamp(texelCoord, ivec2(0), gbDim - ivec2(1)), 0).rgb, vec3(0.0, 1.0, 0.0));

    vec4 reflSum = vec4(0.0);
    float wSum = 0.0;
    vec4 bestRefl = vec4(0.0);
    float bestScore = -1.0;

    for (int dy = 0; dy <= 1; dy++) {
        for (int dx = 0; dx <= 1; dx++) {
            ivec2 tapRt = clamp(baseRt + ivec2(dx, dy), ivec2(0), rtDim - ivec2(1));
            ivec2 tapGb = hwrtRtToGbPixel(tapRt, rtDim, gbDim);

            float zTap = texelFetch(depthtex0, tapGb, 0).r;
            if (zTap >= 0.999999 || zTap < 0.56 || !hwrtIsFinite(zTap)) continue;

            float revZTap = max(1.0 - zTap, 1e-6);
            float relDepth = abs(revZCenter - revZTap) / max(revZCenter, 1e-4);
            float wDepth = exp(-relDepth * 28.0);

            vec3 gTap = hwrtSafeNormalize(texelFetch(colortex20, tapGb, 0).rgb, gCenter);
            float ndotg = max(dot(gCenter, gTap), 0.0);
            float wNorm = pow(ndotg, 16.0) * smoothstep(0.55, 0.92, ndotg);

            float bw = ((dx == 0) ? (1.0 - frac.x) : frac.x) * ((dy == 0) ? (1.0 - frac.y) : frac.y);
            float w = max(bw, 1e-3) * wDepth * wNorm;

            vec4 tapRefl = texelFetch(hwrt_refl_sampler, tapRt, 0);
            reflSum += tapRefl * w;
            wSum += w;

            float fallbackScore = wDepth * (0.25 + 0.75 * ndotg) * max(bw, 1e-3);
            if (fallbackScore > bestScore) {
                bestScore = fallbackScore;
                bestRefl = tapRefl;
            }
        }
    }

    if (wSum > 1e-5) return reflSum / wSum;
    if (bestScore > 0.0) return bestRefl;
    ivec2 nearestRt = clamp(ivec2(floor(fRt + 0.5)), ivec2(0), rtDim - ivec2(1));
    return texelFetch(hwrt_refl_sampler, nearestRt, 0);
}
#endif

// Blends denoised HWRT GGX reflections into Complementary's composite.glsl
// reflection output wherever SSR misses or surface roughness benefits from HWRT.
// Returns true when HWRT supplied a strong temporally-denoised solid hit (> 0.25)
// so composite.glsl can skip duplicate far-plane colortex7 temporal reprojection.
// Note: composite.glsl runs prior to composite1.glsl, so reflection.rgb is in
// gamma 2.2 space (matching SSR samples from colortex0).
bool ApplyHwrtReflections(
    inout vec4 reflection,
    float smoothnessD,
    float z1,
    ivec2 texelCoord
) {
#if HWRT_ACTIVE == 1 && HWRT_REFLECTIONS == 1
    if (z1 >= 1.0 || z1 < 0.56 || smoothnessD <= 0.22) return false;

    vec4 hwrtSample = hwrtBilateralSampleRefl(texelCoord, z1);
    float conf = clamp(hwrtSanitizeFloat(hwrtSample.a), 0.0, 1.0);
    if (conf <= 0.01) return false;

    vec3 linRefl = hwrtSoftKnee(hwrtSanitize(hwrtSample.rgb), 2.4, 9.5);
    vec3 hwrtGamma = pow(max(linRefl, vec3(0.0)), vec3(1.0 / 2.2));

    float ssrAlpha = clamp(hwrtSanitizeFloat(reflection.a), 0.0, 1.0);
    // Positive conf strictly denotes a real TLAS geometry hit (misses leave conf = 0).
    float roughPref = smoothstep(0.88, 0.25, smoothnessD) * 0.65;
    float hwrtWeight = clamp(max(1.0 - ssrAlpha, roughPref) * conf, 0.0, 1.0);

    reflection.rgb = mix(reflection.rgb, hwrtGamma, hwrtWeight);
    reflection.a = max(ssrAlpha, hwrtWeight);
    return hwrtWeight > 0.25;
#else
    return false;
#endif
}

#endif // HWRT_COMPOSITE_REFL_GLSL
