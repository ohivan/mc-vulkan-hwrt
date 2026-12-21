#ifndef HWRT_PASS_DEFERRED_ATROUS_GLSL
#define HWRT_PASS_DEFERRED_ATROUS_GLSL

// Fast 3x3 Fused Joint Direct+GI & Reflection Edge-Stopping A-Trous Spatial Denoiser.
// Wrapper .csh shaders define:
//   HWRT_ATROUS_PASS      : 0..5 (runs 3x3 variance pre-blur only when PASS == 0)
//   HWRT_ATROUS_TARGET    : 0 = Direct, 1 = GI, 2 = Refl, 3 = JOINT (Direct + GI)
//   HWRT_ATROUS_DIR       : 0 = home -> aux/aux2, 1 = aux/aux2 -> home
//   HWRT_ATROUS_STEP      : 1, 2, 4, 8
//   HWRT_ATROUS_MIN_LEVEL : minimum HWRT_DENOISER_PASSES level to execute

#define HWRT_STAGE_IRIS_COMP

#include "../hwrt_settings.glsl"
#include "../hwrt_bindings.glsl"
#include "../hwrt_common.glsl"

#ifndef HWRT_ATROUS_PASS
    #define HWRT_ATROUS_PASS 0
#endif
#ifndef HWRT_ATROUS_TARGET
    #define HWRT_ATROUS_TARGET 3
#endif
#ifndef HWRT_ATROUS_DIR
    #define HWRT_ATROUS_DIR 0
#endif
#ifndef HWRT_ATROUS_STEP
    #define HWRT_ATROUS_STEP 1
#endif
#ifndef HWRT_ATROUS_MIN_LEVEL
    #define HWRT_ATROUS_MIN_LEVEL 1
#endif

layout(local_size_x = 8, local_size_y = 8, local_size_z = 1) in;
#if HWRT_HALF_RES == 1
    const vec2 workGroupsRender = vec2(0.5, 0.5);
#else
    const vec2 workGroupsRender = vec2(1.0, 1.0);
#endif

vec4 hwrtAtrousLoadDirect(ivec2 px) {
#if HWRT_ATROUS_DIR == 0
    return imageLoad(hwrt_direct_img, px);
#else
    return imageLoad(hwrt_aux_img, px);
#endif
}

void hwrtAtrousStoreDirect(ivec2 px, vec4 val) {
#if HWRT_ATROUS_DIR == 0
    imageStore(hwrt_aux_img, px, val);
#else
    imageStore(hwrt_direct_img, px, val);
#endif
}

vec4 hwrtAtrousLoadGi(ivec2 px) {
#if HWRT_ATROUS_DIR == 0
    return imageLoad(hwrt_gi_img, px);
#else
    return imageLoad(hwrt_aux2_img, px);
#endif
}

void hwrtAtrousStoreGi(ivec2 px, vec4 val) {
#if HWRT_ATROUS_DIR == 0
    imageStore(hwrt_aux2_img, px, val);
#else
    imageStore(hwrt_gi_img, px, val);
#endif
}

vec4 hwrtAtrousLoadRefl(ivec2 px) {
#if HWRT_ATROUS_DIR == 0
    return imageLoad(hwrt_refl_img, px);
#else
    return imageLoad(hwrt_aux_img, px);
#endif
}

void hwrtAtrousStoreRefl(ivec2 px, vec4 val) {
#if HWRT_ATROUS_DIR == 0
    imageStore(hwrt_aux_img, px, val);
#else
    imageStore(hwrt_refl_img, px, val);
#endif
}

void hwrtAtrousLoadNormals(ivec2 gbPx, out vec3 mappedN, out vec3 geoN) {
    vec3 rawGeo = texelFetch(colortex20, gbPx, 0).rgb;
    vec3 rawMap = texelFetch(colortex4, gbPx, 0).rgb;
    bool hasGeo = dot(rawGeo, rawGeo) > 0.04;
    bool hasMap = dot(rawMap, rawMap) > 0.04;

    geoN = hasGeo ? hwrtSafeNormalize(rawGeo, vec3(0.0, 1.0, 0.0))
                  : (hasMap ? hwrtSafeNormalize(rawMap, vec3(0.0, 1.0, 0.0)) : vec3(0.0, 1.0, 0.0));
    mappedN = hasMap ? hwrtSafeNormalize(rawMap, geoN) : geoN;
}

// Compute 3x3 filtered variance estimate (only invoked on PASS == 0).
float hwrtAtrousFilteredVariance(ivec2 rtPx, ivec2 rtDim) {
    float sum = 0.0;
    float wSum = 0.0;
    const float k[3] = float[3](0.5, 1.0, 0.5);
    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            ivec2 q = clamp(rtPx + ivec2(dx, dy), ivec2(0), rtDim - ivec2(1));
            float w = k[dx + 1] * k[dy + 1];
            float v = hwrtSanitizeNonNeg(imageLoad(hwrt_gi_img, q).a);
            sum += v * w;
            wSum += w;
        }
    }
    return sum / max(wSum, 1e-5);
}

void main() {
#if HWRT_ACTIVE == 0 || HWRT_DENOISER_PASSES < HWRT_ATROUS_MIN_LEVEL
    return;
#endif
#if HWRT_ATROUS_TARGET == 2 && HWRT_REFLECTIONS == 0
    return;
#endif

    ivec2 rtPx = ivec2(gl_GlobalInvocationID.xy);
    ivec2 rtDim = imageSize(hwrt_aux_img);
    if (rtPx.x >= rtDim.x || rtPx.y >= rtDim.y) return;

    ivec2 gbDim = max(textureSize(depthtex0, 0), ivec2(1));
    ivec2 gbCenter = hwrtRtToGbPixel(rtPx, rtDim, gbDim);

#if HWRT_ATROUS_TARGET == 3
    vec4 dirCenterData = hwrtAtrousLoadDirect(rtPx);
    vec4 giCenterData  = hwrtAtrousLoadGi(rtPx);
#elif HWRT_ATROUS_TARGET == 2
    vec4 reflCenterData = hwrtAtrousLoadRefl(rtPx);
#elif HWRT_ATROUS_TARGET == 1
    vec4 giCenterData = hwrtAtrousLoadGi(rtPx);
#else
    vec4 dirCenterData = hwrtAtrousLoadDirect(rtPx);
#endif

    // Iris DepthTransformer automatically maps depthtex0 to [0..1] where 1.0 is sky.
    // Pass through sky and first-person hand pixels cleanly without bleeding across edges.
    float zCenter = texelFetch(depthtex0, gbCenter, 0).r;
    if (zCenter >= 0.999999 || zCenter < 0.56 || !hwrtIsFinite(zCenter)) {
#if HWRT_ATROUS_TARGET == 3
        hwrtAtrousStoreDirect(rtPx, hwrtSanitize4(dirCenterData));
        hwrtAtrousStoreGi(rtPx, hwrtSanitize4(giCenterData));
#elif HWRT_ATROUS_TARGET == 2
        hwrtAtrousStoreRefl(rtPx, hwrtSanitize4(reflCenterData));
#elif HWRT_ATROUS_TARGET == 1
        hwrtAtrousStoreGi(rtPx, hwrtSanitize4(giCenterData));
#else
        hwrtAtrousStoreDirect(rtPx, hwrtSanitize4(dirCenterData));
#endif
        return;
    }

#if HWRT_ATROUS_TARGET == 2
    // Early-out low-smoothness or mirror-smooth surfaces on reflection passes.
    float smoothness = clamp(texelFetch(colortex6, gbCenter, 0).r, 0.0, 1.0);
    float roughness = clamp(1.0 - smoothness, 0.02, 0.92);
    if (smoothness <= 0.22 || roughness < 0.06) {
        hwrtAtrousStoreRefl(rtPx, vec4(hwrtSanitize(reflCenterData.rgb), clamp(hwrtSanitizeNonNeg(reflCenterData.a), 0.0, 1.0)));
        return;
    }
#endif

    float revZCenter = max(1.0 - zCenter, 1e-6);

    // Robust min-abs 1-RT-pixel finite-difference depth gradient in screen-linear inverse-Z space.
    ivec2 gbR = hwrtRtToGbPixel(min(rtPx + ivec2(1, 0), rtDim - ivec2(1)), rtDim, gbDim);
    ivec2 gbL = hwrtRtToGbPixel(max(rtPx - ivec2(1, 0), ivec2(0)),         rtDim, gbDim);
    ivec2 gbU = hwrtRtToGbPixel(min(rtPx + ivec2(0, 1), rtDim - ivec2(1)), rtDim, gbDim);
    ivec2 gbD = hwrtRtToGbPixel(max(rtPx - ivec2(0, 1), ivec2(0)),         rtDim, gbDim);

    float zR = texelFetch(depthtex0, gbR, 0).r;
    float zL = texelFetch(depthtex0, gbL, 0).r;
    float zU = texelFetch(depthtex0, gbU, 0).r;
    float zD = texelFetch(depthtex0, gbD, 0).r;

    bool validR = (zR < 0.999999 && zR >= 0.56 && hwrtIsFinite(zR));
    bool validL = (zL < 0.999999 && zL >= 0.56 && hwrtIsFinite(zL));
    bool validU = (zU < 0.999999 && zU >= 0.56 && hwrtIsFinite(zU));
    bool validD = (zD < 0.999999 && zD >= 0.56 && hwrtIsFinite(zD));

    float dRight = validR ? (max(1.0 - zR, 1e-6) - revZCenter) : 0.0;
    float dLeft  = validL ? (revZCenter - max(1.0 - zL, 1e-6)) : 0.0;
    float gradX  = (validR && validL) ? ((abs(dRight) < abs(dLeft)) ? dRight : dLeft)
                                      : (validR ? dRight : (validL ? dLeft : 0.0));

    float dUp    = validU ? (max(1.0 - zU, 1e-6) - revZCenter) : 0.0;
    float dDown  = validD ? (revZCenter - max(1.0 - zD, 1e-6)) : 0.0;
    float gradY  = (validU && validD) ? ((abs(dUp) < abs(dDown)) ? dUp : dDown)
                                      : (validU ? dUp : (validD ? dDown : 0.0));
    vec2 gradDepth = vec2(gradX, gradY);

    vec3 nCenter, gCenter;
    hwrtAtrousLoadNormals(gbCenter, nCenter, gCenter);

    // 3x3 variance blur ONLY on Pass 0; subsequent passes reuse propagated center variance directly.
#if HWRT_ATROUS_PASS == 0
    float filtVar = hwrtAtrousFilteredVariance(rtPx, rtDim);
#elif HWRT_ATROUS_TARGET == 3 || HWRT_ATROUS_TARGET == 1
    float filtVar = hwrtSanitizeNonNeg(giCenterData.a);
#else
    float filtVar = hwrtSanitizeNonNeg(imageLoad(hwrt_gi_img, rtPx).a);
#endif
    float stdDev = sqrt(max(filtVar, 0.0));

    // Fast 3x3 Gaussian-weighted A-Trous kernel (9 taps: center 1.0, cardinal 0.5, diagonal 0.25).
    const float kWeights[3] = float[3](0.5, 1.0, 0.5);
    const int stepSize = HWRT_ATROUS_STEP;

#if HWRT_ATROUS_TARGET == 3
    // JOINT Direct + GI filtering: loads G-buffer depth & normals ONCE per 3x3 tap.
    vec3 dirCenter = hwrtSanitize(dirCenterData.rgb);
    float sunCenter = clamp(hwrtSanitizeFloat(dirCenterData.a), 0.0, 1.0);
    float lDirCenter = hwrtLuminance(dirCenter);

    vec3 giCenter = hwrtSanitize(giCenterData.rgb);
    float varCenter = hwrtSanitizeNonNeg(giCenterData.a);
    float lGiCenter = hwrtLuminance(giCenter);

    float lumaSigmaDir = max(2.6 * stdDev + 0.035, 0.035);
    float lumaSigmaGi  = max(5.2 * stdDev + 0.060, 0.060);

    vec3  dirSum  = dirCenter;
    float dirWSum = 1.0;
    float sunSum  = sunCenter;
    float sunWSum = 1.0;

    vec3  giSum   = giCenter;
    float giWSum  = 1.0;
    float varSum  = varCenter;

    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) continue;

            ivec2 qRt = rtPx + ivec2(dx, dy) * stepSize;
            if (qRt.x < 0 || qRt.y < 0 || qRt.x >= rtDim.x || qRt.y >= rtDim.y) continue;

            ivec2 qGb = hwrtRtToGbPixel(qRt, rtDim, gbDim);
            float zSample = texelFetch(depthtex0, qGb, 0).r;
            if (zSample >= 0.999999 || zSample < 0.56 || !hwrtIsFinite(zSample)) continue;

            float revZSample = max(1.0 - zSample, 1e-6);
            vec2 tapOffset = vec2(float(dx), float(dy)) * float(stepSize);
            float planeResidual = abs(revZSample - (revZCenter + dot(gradDepth, tapOffset)));
            float depthScale = max(revZCenter, 1e-4)
                             + (abs(gradDepth.x) + abs(gradDepth.y)) * (0.35 * float(stepSize))
                             + 2e-5;
            float relDepth = planeResidual / depthScale;
            float wDepthGi = exp(-relDepth * 14.0);
            if (wDepthGi < 1e-4) continue;
            float wDepthDir = exp(-relDepth * 20.0);

            vec3 nSample, gSample;
            hwrtAtrousLoadNormals(qGb, nSample, gSample);

            float wGeo = smoothstep(0.55, 0.94, dot(gCenter, gSample));
            if (wGeo < 1e-4) continue;

            float ndotn = max(dot(nCenter, nSample), 0.0);
            float wNormGi  = pow(ndotn, 24.0);
            float wNormDir = wNormGi * wNormGi;

            float kernelW = kWeights[dx + 1] * kWeights[dy + 1];

            // Direct blocklight + handheld + optional RT sun shadow.
            float wGeomDir = wDepthDir * wGeo * wNormDir;
            if (wGeomDir >= 1e-5) {
                vec4 dData = hwrtAtrousLoadDirect(qRt);
                vec3 cDir = hwrtSanitize(dData.rgb);
                float wLumaDir = exp(-abs(lDirCenter - hwrtLuminance(cDir)) / lumaSigmaDir);
                float wDir = kernelW * wGeomDir * wLumaDir;
                dirSum  += cDir * wDir;
                dirWSum += wDir;

                float wSun = kernelW * wGeomDir;
                sunSum  += clamp(hwrtSanitizeFloat(dData.a), 0.0, 1.0) * wSun;
                sunWSum += wSun;
            }

            // 1-bounce Colored GI + SVGF variance propagation.
            float wGeomGi = wDepthGi * wGeo * wNormGi;
            if (wGeomGi >= 1e-5) {
                vec4 gData = hwrtAtrousLoadGi(qRt);
                vec3 cGi = hwrtSanitize(gData.rgb);
                float wLumaGi = exp(-abs(lGiCenter - hwrtLuminance(cGi)) / lumaSigmaGi);
                float wGi = kernelW * wGeomGi * wLumaGi;
                giSum  += cGi * wGi;
                giWSum += wGi;
                varSum += hwrtSanitizeNonNeg(gData.a) * (wGi * wGi);
            }
        }
    }

    float invDirW = 1.0 / max(dirWSum, 1e-5);
    float invGiW  = 1.0 / max(giWSum, 1e-5);

    hwrtAtrousStoreDirect(rtPx, vec4(hwrtSanitize(dirSum * invDirW), clamp(sunSum / max(sunWSum, 1e-5), 0.0, 1.0)));
    hwrtAtrousStoreGi(rtPx, vec4(hwrtSanitize(giSum * invGiW), clamp(hwrtSanitizeNonNeg(varSum * (invGiW * invGiW)), 0.0, 32.0)));

#elif HWRT_ATROUS_TARGET == 2
    // Roughness-adaptive 3x3 reflection filter.
    vec3 cCenter = hwrtSanitize(reflCenterData.rgb);
    float aCenter = clamp(hwrtSanitizeNonNeg(reflCenterData.a), 0.0, 1.0);
    float lCenter = hwrtLuminance(cCenter);

    float depthPhi = 28.0;
    float normalPower = mix(96.0, 24.0, roughness);
    float lumaSigma = max(mix(0.35, 3.6, roughness) * (stdDev + 0.15), 0.025);

    vec3 colorSum = cCenter;
    float confSum = aCenter;
    float weightSum = 1.0;

    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) continue;

            ivec2 qRt = rtPx + ivec2(dx, dy) * stepSize;
            if (qRt.x < 0 || qRt.y < 0 || qRt.x >= rtDim.x || qRt.y >= rtDim.y) continue;

            ivec2 qGb = hwrtRtToGbPixel(qRt, rtDim, gbDim);
            float zSample = texelFetch(depthtex0, qGb, 0).r;
            if (zSample >= 0.999999 || zSample < 0.56 || !hwrtIsFinite(zSample)) continue;

            float revZSample = max(1.0 - zSample, 1e-6);
            vec2 tapOffset = vec2(float(dx), float(dy)) * float(stepSize);
            float planeResidual = abs(revZSample - (revZCenter + dot(gradDepth, tapOffset)));
            float depthScale = max(revZCenter, 1e-4)
                             + (abs(gradDepth.x) + abs(gradDepth.y)) * (0.35 * float(stepSize))
                             + 2e-5;
            float wDepth = exp(-(planeResidual / depthScale) * depthPhi);
            if (wDepth < 1e-4) continue;

            vec3 nSample, gSample;
            hwrtAtrousLoadNormals(qGb, nSample, gSample);
            float wGeo = smoothstep(0.55, 0.94, dot(gCenter, gSample));
            if (wGeo < 1e-4) continue;

            float wNorm = pow(max(dot(nCenter, nSample), 0.0), normalPower);
            float wGeom = wDepth * wGeo * wNorm;
            if (wGeom < 1e-5) continue;

            vec4 sData = hwrtAtrousLoadRefl(qRt);
            vec3 cSample = hwrtSanitize(sData.rgb);
            float wLuma = exp(-abs(lCenter - hwrtLuminance(cSample)) / lumaSigma);

            float w = kWeights[dx + 1] * kWeights[dy + 1] * wGeom * wLuma;
            colorSum += cSample * w;
            confSum  += clamp(hwrtSanitizeFloat(sData.a), 0.0, 1.0) * w;
            weightSum += w;
        }
    }

    float invW = 1.0 / max(weightSum, 1e-5);
    hwrtAtrousStoreRefl(rtPx, vec4(hwrtSanitize(colorSum * invW), clamp(confSum * invW, 0.0, 1.0)));

#elif HWRT_ATROUS_TARGET == 1
    // Standalone GI 3x3 fallback mode.
    vec3 giCenter = hwrtSanitize(giCenterData.rgb);
    float varCenter = hwrtSanitizeNonNeg(giCenterData.a);
    float lGiCenter = hwrtLuminance(giCenter);
    float lumaSigmaGi = max(5.2 * stdDev + 0.060, 0.060);

    vec3 giSum = giCenter;
    float giWSum = 1.0;
    float varSum = varCenter;

    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) continue;
            ivec2 qRt = rtPx + ivec2(dx, dy) * stepSize;
            if (qRt.x < 0 || qRt.y < 0 || qRt.x >= rtDim.x || qRt.y >= rtDim.y) continue;
            ivec2 qGb = hwrtRtToGbPixel(qRt, rtDim, gbDim);
            float zSample = texelFetch(depthtex0, qGb, 0).r;
            if (zSample >= 0.999999 || zSample < 0.56 || !hwrtIsFinite(zSample)) continue;

            float revZSample = max(1.0 - zSample, 1e-6);
            vec2 tapOffset = vec2(float(dx), float(dy)) * float(stepSize);
            float planeResidual = abs(revZSample - (revZCenter + dot(gradDepth, tapOffset)));
            float depthScale = max(revZCenter, 1e-4)
                             + (abs(gradDepth.x) + abs(gradDepth.y)) * (0.35 * float(stepSize))
                             + 2e-5;
            float wDepth = exp(-(planeResidual / depthScale) * 14.0);
            if (wDepth < 1e-4) continue;

            vec3 nSample, gSample;
            hwrtAtrousLoadNormals(qGb, nSample, gSample);
            float wGeo = smoothstep(0.55, 0.94, dot(gCenter, gSample));
            if (wGeo < 1e-4) continue;
            float wGeom = wDepth * wGeo * pow(max(dot(nCenter, nSample), 0.0), 24.0);
            if (wGeom < 1e-5) continue;

            vec4 gData = hwrtAtrousLoadGi(qRt);
            vec3 cGi = hwrtSanitize(gData.rgb);
            float w = kWeights[dx + 1] * kWeights[dy + 1] * wGeom * exp(-abs(lGiCenter - hwrtLuminance(cGi)) / lumaSigmaGi);
            giSum  += cGi * w;
            giWSum += w;
            varSum += hwrtSanitizeNonNeg(gData.a) * (w * w);
        }
    }

    float invGiW = 1.0 / max(giWSum, 1e-5);
    hwrtAtrousStoreGi(rtPx, vec4(hwrtSanitize(giSum * invGiW), clamp(hwrtSanitizeNonNeg(varSum * (invGiW * invGiW)), 0.0, 32.0)));

#else
    // Standalone Direct 3x3 fallback mode.
    vec3 dirCenter = hwrtSanitize(dirCenterData.rgb);
    float sunCenter = clamp(hwrtSanitizeFloat(dirCenterData.a), 0.0, 1.0);
    float lDirCenter = hwrtLuminance(dirCenter);
    float lumaSigmaDir = max(2.6 * stdDev + 0.035, 0.035);

    vec3 dirSum = dirCenter;
    float dirWSum = 1.0;
    float sunSum = sunCenter;
    float sunWSum = 1.0;

    for (int dy = -1; dy <= 1; dy++) {
        for (int dx = -1; dx <= 1; dx++) {
            if (dx == 0 && dy == 0) continue;
            ivec2 qRt = rtPx + ivec2(dx, dy) * stepSize;
            if (qRt.x < 0 || qRt.y < 0 || qRt.x >= rtDim.x || qRt.y >= rtDim.y) continue;
            ivec2 qGb = hwrtRtToGbPixel(qRt, rtDim, gbDim);
            float zSample = texelFetch(depthtex0, qGb, 0).r;
            if (zSample >= 0.999999 || zSample < 0.56 || !hwrtIsFinite(zSample)) continue;

            float revZSample = max(1.0 - zSample, 1e-6);
            vec2 tapOffset = vec2(float(dx), float(dy)) * float(stepSize);
            float planeResidual = abs(revZSample - (revZCenter + dot(gradDepth, tapOffset)));
            float depthScale = max(revZCenter, 1e-4)
                             + (abs(gradDepth.x) + abs(gradDepth.y)) * (0.35 * float(stepSize))
                             + 2e-5;
            float wDepth = exp(-(planeResidual / depthScale) * 20.0);
            if (wDepth < 1e-4) continue;

            vec3 nSample, gSample;
            hwrtAtrousLoadNormals(qGb, nSample, gSample);
            float wGeo = smoothstep(0.55, 0.94, dot(gCenter, gSample));
            if (wGeo < 1e-4) continue;
            float wGeom = wDepth * wGeo * pow(max(dot(nCenter, nSample), 0.0), 48.0);
            if (wGeom < 1e-5) continue;

            vec4 dData = hwrtAtrousLoadDirect(qRt);
            vec3 cDir = hwrtSanitize(dData.rgb);
            float kernelW = kWeights[dx + 1] * kWeights[dy + 1];
            float wDir = kernelW * wGeom * exp(-abs(lDirCenter - hwrtLuminance(cDir)) / lumaSigmaDir);
            dirSum  += cDir * wDir;
            dirWSum += wDir;

            float wSun = kernelW * wGeom;
            sunSum  += clamp(hwrtSanitizeFloat(dData.a), 0.0, 1.0) * wSun;
            sunWSum += wSun;
        }
    }

    float invDirW = 1.0 / max(dirWSum, 1e-5);
    hwrtAtrousStoreDirect(rtPx, vec4(hwrtSanitize(dirSum * invDirW), clamp(sunSum / max(sunWSum, 1e-5), 0.0, 1.0)));
#endif
}

#endif // HWRT_PASS_DEFERRED_ATROUS_GLSL
