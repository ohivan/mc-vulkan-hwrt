#ifndef HWRT_COMMON_GLSL
#define HWRT_COMMON_GLSL

#include "hwrt_bindings.glsl"

// ============================================================================
// Constants & Safe Math / Sanitization (Zero NaN / Inf Guarantee)
// ============================================================================

const float HWRT_PI      = 3.14159265359;
const float HWRT_TWO_PI  = 6.28318530718;
const float HWRT_INV_PI  = 0.31830988618;
const uint  HWRT_ENTITY_INSTANCE_FLAG = 0x800000u;
const float HWRT_MAX_RADIANCE = 48.0;

bool hwrtIsFinite(float x) {
    return !isnan(x) && !isinf(x);
}

float hwrtSanitizeFloat(float x) {
    return hwrtIsFinite(x) ? x : 0.0;
}

float hwrtSanitizeNonNeg(float x) {
    return hwrtIsFinite(x) ? max(x, 0.0) : 0.0;
}

vec3 hwrtSanitizeSigned(vec3 v) {
    return vec3(
        hwrtSanitizeFloat(v.x),
        hwrtSanitizeFloat(v.y),
        hwrtSanitizeFloat(v.z)
    );
}

vec3 hwrtSanitize(vec3 v) {
    return clamp(
        vec3(
            hwrtSanitizeNonNeg(v.x),
            hwrtSanitizeNonNeg(v.y),
            hwrtSanitizeNonNeg(v.z)
        ),
        vec3(0.0),
        vec3(HWRT_MAX_RADIANCE)
    );
}

vec4 hwrtSanitize4(vec4 v) {
    return vec4(hwrtSanitize(v.rgb), hwrtSanitizeNonNeg(v.a));
}

vec3 hwrtSafeNormalize(vec3 v, vec3 fallback) {
    vec3 sv = hwrtSanitizeSigned(v);
    float lenSq = dot(sv, sv);
    return (lenSq > 1e-10) ? (sv * inversesqrt(lenSq)) : fallback;
}

float hwrtLuminance(vec3 c) {
    return dot(max(hwrtSanitizeSigned(c), vec3(0.0)), vec3(0.2126, 0.7152, 0.0722));
}

// Soft-knee hue-preserving HDR compressor suited to Complementary's curve.
vec3 hwrtSoftKnee(vec3 color, float knee, float ceiling) {
    vec3 c = max(hwrtSanitizeSigned(color), vec3(0.0));
    float luma = hwrtLuminance(c);
    if (luma <= knee || luma <= 1e-6) return c;
    float excess = luma - knee;
    float range = max(ceiling - knee, 0.25);
    float mappedLuma = knee + range * (excess / (excess + range));
    return c * (mappedLuma / luma);
}

// Boost chroma mildly while preserving perceived luminance (keeps whites neutral).
vec3 hwrtBoostChroma(vec3 linearColor, float satAmount) {
    vec3 c = max(linearColor, vec3(0.0));
    float luma = hwrtLuminance(c);
    if (luma <= 1e-5) return vec3(0.0);
    vec3 boosted = mix(vec3(luma), c, satAmount);
    boosted = max(boosted, vec3(0.0));
    float newLuma = hwrtLuminance(boosted);
    return (newLuma > 1e-5) ? (boosted * (luma / newLuma)) : c;
}

// Map an RT/denoiser pixel coordinate onto its corresponding full-res G-buffer texel.
// OOB-safe on odd screen resolutions and exact identity when rtDim == gbDim.
ivec2 hwrtRtToGbPixel(ivec2 rtPx, ivec2 rtDim, ivec2 gbDim) {
    ivec2 safeGb = max(gbDim, ivec2(1));
    if (rtDim.x == safeGb.x && rtDim.y == safeGb.y) {
        return clamp(rtPx, ivec2(0), safeGb - ivec2(1));
    }
    vec2 scale = vec2(safeGb) / vec2(max(rtDim, ivec2(1)));
    return clamp(ivec2((vec2(rtPx) + 0.5) * scale), ivec2(0), safeGb - ivec2(1));
}

// ============================================================================
// PCG32 + Spatio-Temporal Weyl Sequence RNG
// ============================================================================

uint hwrtHashU32(uint x) {
    x ^= x >> 16u;
    x *= 0x7feb352du;
    x ^= x >> 15u;
    x *= 0x846ca68bu;
    return x ^ (x >> 16u);
}

uint hwrtInitRng(uvec2 pixel, uint frameId, uint salt) {
    uint s = pixel.x * 1973u + pixel.y * 9277u + (frameId * 26699u) ^ salt;
    s = hwrtHashU32(s ^ (pixel.y * 0x9e3779b9u));
    return s | 1u;
}

uint hwrtPcgNext(inout uint state) {
    state = state * 747796405u + 2891336453u;
    uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
    return (word >> 22u) ^ word;
}

float hwrtRand(inout uint state) {
    return float(hwrtPcgNext(state) >> 8u) * (1.0 / 16777216.0);
}

vec2 hwrtRand2(inout uint state) {
    return vec2(hwrtRand(state), hwrtRand(state));
}

vec3 hwrtRand3(inout uint state) {
    return vec3(hwrtRand(state), hwrtRand(state), hwrtRand(state));
}

// Low-discrepancy R2 spatio-temporal sequence in [0, 1)^2.
vec2 hwrtR2Jitter(uvec2 pixel, uint frameId) {
    const vec2 g = vec2(0.7548776662466927, 0.5698402909980532);
    vec2 base = vec2(hwrtHashU32(pixel.x ^ (pixel.y * 0x85ebca6bu)) >> 8u,
                     hwrtHashU32(pixel.y ^ (pixel.x * 0xc2b2ae35u)) >> 8u) * (1.0 / 16777216.0);
    return fract(base + g * float(frameId & 1023u));
}

// ============================================================================
// Orthonormal Basis & Hemisphere / Microfacet Sampling
// ============================================================================

// Branchless orthonormal basis (Duff et al. 2017).
void hwrtBuildBasis(vec3 n, out vec3 tangent, out vec3 bitangent) {
    float s = (n.z >= 0.0) ? 1.0 : -1.0;
    float a = -1.0 / (s + n.z);
    float b = n.x * n.y * a;
    tangent = vec3(1.0 + s * n.x * n.x * a, s * b, -s * n.x);
    bitangent = vec3(b, s + n.y * n.y * a, -n.y);
}

vec3 hwrtSampleCosineHemisphere(vec3 n, vec2 xi) {
    float r = sqrt(clamp(xi.x, 0.0, 1.0));
    float phi = HWRT_TWO_PI * xi.y;
    float x = r * cos(phi);
    float y = r * sin(phi);
    float z = sqrt(max(1.0 - xi.x, 0.0));
    vec3 t, b;
    hwrtBuildBasis(n, t, b);
    return hwrtSafeNormalize(t * x + b * y + n * z, n);
}

vec3 hwrtSampleCone(vec3 axis, float cosHalfAngle, vec2 xi) {
    float cosTheta = mix(cosHalfAngle, 1.0, clamp(xi.x, 0.0, 1.0));
    float sinTheta = sqrt(max(1.0 - cosTheta * cosTheta, 0.0));
    float phi = HWRT_TWO_PI * xi.y;
    vec3 t, b;
    hwrtBuildBasis(axis, t, b);
    return hwrtSafeNormalize(
        t * (sinTheta * cos(phi)) + b * (sinTheta * sin(phi)) + axis * cosTheta,
        axis
    );
}

// GGX microfacet half-vector sampling around normal n.
vec3 hwrtSampleGgxNormal(vec3 n, float perceptualRoughness, vec2 xi) {
    float alpha = clamp(perceptualRoughness * perceptualRoughness, 0.002, 0.98);
    float a2 = alpha * alpha;
    float u = clamp(xi.x, 0.0, 0.9999);
    float cosTheta = sqrt(max((1.0 - u) / max(1.0 + (a2 - 1.0) * u, 1e-6), 0.0));
    float sinTheta = sqrt(max(1.0 - cosTheta * cosTheta, 0.0));
    float phi = HWRT_TWO_PI * xi.y;
    vec3 t, b;
    hwrtBuildBasis(n, t, b);
    return hwrtSafeNormalize(
        t * (sinTheta * cos(phi)) + b * (sinTheta * sin(phi)) + n * cosTheta,
        n
    );
}

// ============================================================================
// Ray-Tracing Geometry & Surface Decoding (40-byte Vulkanite Vertex ABI)
// ============================================================================
#ifdef HWRT_STAGE_RT

#define HWRT_QUAD_VTX(slot, quadIdx, corner) geometryBuffers[nonuniformEXT(slot)].quads[quadIdx].vertices[corner]

uint hwrtGeometryKey(uint instanceCustomIndex, uint geometryIndex) {
    return (instanceCustomIndex & HWRT_ENTITY_INSTANCE_FLAG)
         | ((instanceCustomIndex & ~HWRT_ENTITY_INSTANCE_FLAG) + geometryIndex);
}

uint hwrtGeometrySlot(uint geomKey) {
    return geomKey & ~HWRT_ENTITY_INSTANCE_FLAG;
}

bool hwrtIsEntityGeom(uint geomKey) {
    return (geomKey & HWRT_ENTITY_INSTANCE_FLAG) != 0u;
}

int hwrtDecodeBlockId(uint blockTag) {
    return bitfieldExtract(int(blockTag), 0, 16);
}

int hwrtDecodeEntityTexIdx(uint blockTag) {
    return (hwrtDecodeBlockId(blockTag) == -2) ? (bitfieldExtract(int(blockTag), 16, 16) - 1) : -1;
}

vec2 hwrtDecodeUV(uint uvWord) {
    return vec2(uvWord & 0xffffu, uvWord >> 16u) * (1.0 / 65536.0);
}

vec3 hwrtDecodeDir8(uint word) {
    return vec3(
        float(bitfieldExtract(int(word), 0, 8)),
        float(bitfieldExtract(int(word), 8, 8)),
        float(bitfieldExtract(int(word), 16, 8))
    );
}

// Sample raw albedo texel + alpha coverage at a triangle intersection (for .rahit).
vec4 hwrtSampleHitTexel(uint slot, uint quadIdx, uint firstCorner, vec2 bary,
                        out vec3 vtxColor, out int entityTexIdx) {
    vec3 w = vec3(1.0 - bary.x - bary.y, bary.x, bary.y);
    HwrtVertex v0 = HWRT_QUAD_VTX(slot, quadIdx, 0u);
    HwrtVertex v1 = HWRT_QUAD_VTX(slot, quadIdx, firstCorner);
    HwrtVertex v2 = HWRT_QUAD_VTX(slot, quadIdx, firstCorner + 1u);

    uint blockTag = v0.blockAndMidBlock.x;
    entityTexIdx = hwrtDecodeEntityTexIdx(blockTag);

    vec2 uv = hwrtDecodeUV(v0.colorAndUV.y) * w.x
            + hwrtDecodeUV(v1.colorAndUV.y) * w.y
            + hwrtDecodeUV(v2.colorAndUV.y) * w.z;

    vec3 c0 = unpackUnorm4x8(v0.colorAndUV.x).rgb;
    vec3 c1 = unpackUnorm4x8(v1.colorAndUV.x).rgb;
    vec3 c2 = unpackUnorm4x8(v2.colorAndUV.x).rgb;
    vtxColor = clamp(c0 * w.x + c1 * w.y + c2 * w.z, 0.0, 1.0);

    if (entityTexIdx >= 0 && entityTexIdx < 256) {
        return textureLod(entityTextures[nonuniformEXT(entityTexIdx)], uv, 0.0);
    }
    return textureLod(blockTex, uv, 0.0);
}

// Fetch LabPBR emission strength from blockTexSpecular mip 0 (exact semantic texel).
float hwrtFetchLabPbrEmission(vec2 uv) {
    ivec2 specSize = textureSize(blockTexSpecular, 0);
    if (specSize.x <= 1 && specSize.y <= 1) return 0.0;
    ivec2 texel = clamp(ivec2(floor(uv * vec2(specSize))), ivec2(0), specSize - ivec2(1));
    float alpha = texelFetch(blockTexSpecular, texel, 0).a;
    uint code = uint(round(clamp(alpha, 0.0, 1.0) * 255.0));
    if (code == 0u || code >= 255u) return 0.0;
    return float(code) / 254.0;
}

// Fast 1-2 tap emitter radiance evaluator for Light BVH candidates & hit surfaces.
// - Light BVH path (bvhPower > 0): skips blockTexSpecular completely, uses 2 blockTex
//   taps (center + top flame) and picks the brighter/more vivid sample -> 3.5x fewer fetches!
// - GI/reflection hit path (bvhPower <= 0): checks 1 specular tap / midBlock byte first and
//   early-outs with 0 blockTex fetches on non-emissive blocks!
vec3 hwrtEvaluateEmitterRadiance(uint slot, uint quadIdx, vec2 sampleUv,
                                 float bvhPower, float quadArea) {
    HwrtVertex v0 = HWRT_QUAD_VTX(slot, quadIdx, 0u);
    uint blockTag = v0.blockAndMidBlock.x;
    if (hwrtDecodeEntityTexIdx(blockTag) >= 0) return vec3(0.0);

    float safeArea = max(quadArea, 0.04);
    float emitWeight = 0.0;
    if (bvhPower > 0.0) {
        emitWeight = (bvhPower / safeArea) * 2.0;
    } else {
        float labEmit = hwrtFetchLabPbrEmission(sampleUv);
        if (labEmit > 0.0) {
            emitWeight = labEmit * 2.2;
        } else {
            uint blockEmitLevel = (v0.blockAndMidBlock.y >> 24u) & 0xffu;
            if (blockEmitLevel > 0u && blockEmitLevel <= 15u) {
                emitWeight = (float(blockEmitLevel) / 15.0) * 1.6;
            }
        }
        if (emitWeight <= 0.0) return vec3(0.0);
    }

    vec3 avgTint = clamp(unpackUnorm4x8(v0.colorAndUV.x).rgb, vec3(0.05), vec3(1.0));

    // Primary tap at sample UV.
    vec4 tap0 = textureLod(blockTex, sampleUv, 0.0);
    vec3 lin0 = pow(max(tap0.rgb * avgTint, vec3(0.0)), vec3(2.2));
    float luma0 = hwrtLuminance(lin0);
    vec3 coreColor = lin0;

    if (bvhPower > 0.0) {
        // One secondary probe near the top of the sprite (0.50, 0.10) to catch
        // torch/candle/soul-torch flames cleanly without sampling the wooden stick.
        HwrtVertex v1 = HWRT_QUAD_VTX(slot, quadIdx, 1u);
        HwrtVertex v2 = HWRT_QUAD_VTX(slot, quadIdx, 2u);
        HwrtVertex v3 = HWRT_QUAD_VTX(slot, quadIdx, 3u);
        vec2 uv0 = hwrtDecodeUV(v0.colorAndUV.y);
        vec2 uv1 = hwrtDecodeUV(v1.colorAndUV.y);
        vec2 uv2 = hwrtDecodeUV(v2.colorAndUV.y);
        vec2 uv3 = hwrtDecodeUV(v3.colorAndUV.y);
        vec2 uvMin = min(min(uv0, uv1), min(uv2, uv3));
        vec2 uvMax = max(max(uv0, uv1), max(uv2, uv3));
        vec2 uvSpan = max(uvMax - uvMin, vec2(1e-5));

        vec2 uvTop = clamp(uvMin + vec2(0.50, 0.10) * uvSpan, uvMin, uvMax);
        vec4 tap1 = textureLod(blockTex, uvTop, 0.0);
        if (tap1.a > 0.15) {
            vec3 lin1 = pow(max(tap1.rgb * avgTint, vec3(0.0)), vec3(2.2));
            float luma1 = hwrtLuminance(lin1);
            float sat0 = max(lin0.r, max(lin0.g, lin0.b)) - min(lin0.r, min(lin0.g, lin0.b));
            float sat1 = max(lin1.r, max(lin1.g, lin1.b)) - min(lin1.r, min(lin1.g, lin1.b));
            float score0 = (tap0.a > 0.15) ? (luma0 + sat0 * 0.6) : -1.0;
            float score1 = luma1 + sat1 * 0.6;
            if (score1 > score0) {
                coreColor = lin1;
            }
        }
    }

    // Normalize brightness floor while keeping natural hue & vivid saturation.
    float coreLuma = hwrtLuminance(coreColor);
    vec3 chromaHue = (coreLuma > 1e-4) ? (coreColor / max(coreLuma, 0.15)) : vec3(1.0, 0.66, 0.36);
    chromaHue = hwrtBoostChroma(clamp(chromaHue, vec3(0.0), vec3(2.2)), 1.32);

    // Area-flux compensation: tiny torches/candles/lanterns deliver rich light
    // comparable to full-face emitters (glowstone/lava/sea lantern) without fireflies.
    float fluxBoost = mix(1.0, 0.38 / safeArea, 0.74);
    vec3 radiance = chromaHue * (emitWeight * fluxBoost * 2.4);
    return hwrtSanitize(radiance);
}

// Angle-adaptive pullback to avoid FP16 BLAS grazing self-occlusion on flush emitters.
float hwrtEmitterShadowPullback(vec3 lightNormal, vec3 wi) {
    return clamp(0.03 / max(abs(dot(lightNormal, -wi)), 0.15), 0.03, 0.22);
}

// Decoded surface information for GI & reflection ray hits.
struct HwrtHitSurface {
    vec3 normal;
    vec3 linearAlbedo;
    vec3 emission;
    float skyLight;
    float blockLight;
    float alpha;
    int blockId;
    int entityTexIdx;
};

HwrtHitSurface hwrtDecodeHitSurface(uint geomKey, uint primId, vec2 bary,
                                    float bvhEmissionPower, float quadArea) {
    HwrtHitSurface surf;
    uint slot = hwrtGeometrySlot(geomKey);
    uint quadIdx = primId >> 1u;
    uint firstCorner = 1u + (primId & 1u);
    vec3 w = vec3(1.0 - bary.x - bary.y, bary.x, bary.y);

    HwrtVertex v0 = HWRT_QUAD_VTX(slot, quadIdx, 0u);
    HwrtVertex v1 = HWRT_QUAD_VTX(slot, quadIdx, firstCorner);
    HwrtVertex v2 = HWRT_QUAD_VTX(slot, quadIdx, firstCorner + 1u);

    uint blockTag = v0.blockAndMidBlock.x;
    surf.blockId = hwrtDecodeBlockId(blockTag);
    surf.entityTexIdx = hwrtDecodeEntityTexIdx(blockTag);

    vec2 uv = hwrtDecodeUV(v0.colorAndUV.y) * w.x
            + hwrtDecodeUV(v1.colorAndUV.y) * w.y
            + hwrtDecodeUV(v2.colorAndUV.y) * w.z;

    vec3 c0 = unpackUnorm4x8(v0.colorAndUV.x).rgb;
    vec3 c1 = unpackUnorm4x8(v1.colorAndUV.x).rgb;
    vec3 c2 = unpackUnorm4x8(v2.colorAndUV.x).rgb;
    vec3 vtxColor = clamp(c0 * w.x + c1 * w.y + c2 * w.z, 0.0, 1.0);

    vec3 n0 = hwrtDecodeDir8(v0.tangentAndNormal.y);
    vec3 n1 = hwrtDecodeDir8(v1.tangentAndNormal.y);
    vec3 n2 = hwrtDecodeDir8(v2.tangentAndNormal.y);
    surf.normal = hwrtSafeNormalize(n0 * w.x + n1 * w.y + n2 * w.z, vec3(0.0, 1.0, 0.0));

    // Terrain (Sodium RGBA8_UINT a_LightAndData): bits 0..7 = blockLight, 8..15 = skyLight (both 0..240).
    // Entity geometry: bits 0..15 = blockLight, 16..31 = skyLight (both 0..240).
    if (hwrtIsEntityGeom(geomKey)) {
        float sky0 = float(v0.lightAndMidUV.x >> 16u);
        float sky1 = float(v1.lightAndMidUV.x >> 16u);
        float sky2 = float(v2.lightAndMidUV.x >> 16u);
        surf.skyLight = clamp((sky0 * w.x + sky1 * w.y + sky2 * w.z) * (1.0 / 240.0), 0.0, 1.0);

        float blk0 = float(v0.lightAndMidUV.x & 0xffffu);
        float blk1 = float(v1.lightAndMidUV.x & 0xffffu);
        float blk2 = float(v2.lightAndMidUV.x & 0xffffu);
        surf.blockLight = clamp((blk0 * w.x + blk1 * w.y + blk2 * w.z) * (1.0 / 240.0), 0.0, 1.0);
    } else {
        float sky0 = float((v0.lightAndMidUV.x >> 8u) & 0xffu);
        float sky1 = float((v1.lightAndMidUV.x >> 8u) & 0xffu);
        float sky2 = float((v2.lightAndMidUV.x >> 8u) & 0xffu);
        surf.skyLight = clamp((sky0 * w.x + sky1 * w.y + sky2 * w.z) * (1.0 / 240.0), 0.0, 1.0);

        float blk0 = float(v0.lightAndMidUV.x & 0xffu);
        float blk1 = float(v1.lightAndMidUV.x & 0xffu);
        float blk2 = float(v2.lightAndMidUV.x & 0xffu);
        surf.blockLight = clamp((blk0 * w.x + blk1 * w.y + blk2 * w.z) * (1.0 / 240.0), 0.0, 1.0);
    }

    vec4 texel;
    if (surf.entityTexIdx >= 0 && surf.entityTexIdx < 256) {
        texel = textureLod(entityTextures[nonuniformEXT(surf.entityTexIdx)], uv, 0.0);
    } else {
        texel = textureLod(blockTex, uv, 0.0);
    }

    surf.alpha = clamp(texel.a, 0.0, 1.0);
    surf.linearAlbedo = pow(clamp(texel.rgb * vtxColor, 0.0, 1.0), vec3(2.2));

    if (surf.entityTexIdx < 0) {
        surf.emission = hwrtEvaluateEmitterRadiance(slot, quadIdx, uv, bvhEmissionPower, quadArea);
    } else {
        surf.emission = vec3(0.0);
    }
    return surf;
}

#endif // HWRT_STAGE_RT

// ============================================================================
// Ray-Gen G-Buffer Unpacking, Reprojection & Sky Evaluation
// ============================================================================
#ifdef HWRT_STAGE_RGEN

struct HwrtGBufferSample {
    bool isSky;
    bool isHand;
    bool isJittered;
    float rawDepth;
    float irisDepth;
    float viewDist;
    vec3 worldPos;
    vec3 rayOrigin;
    vec3 viewDir;
    vec3 worldNormal;
    vec3 geoNormal;
    vec3 linearAlbedo;
    float smoothness;
    float materialMask;
    float skyLightFactor;
};

// Standard 8-sample Complementary / Chocapic13 TAA subpixel jitter sequence.
vec2 hwrtTaaJitterOffset(float mod8) {
#if HWRT_TAA_JITTER == 0
    return vec2(0.0);
#else
    const vec2 offsets[8] = vec2[8](
        vec2( 0.125, -0.375),
        vec2(-0.125,  0.375),
        vec2( 0.625,  0.125),
        vec2( 0.375, -0.625),
        vec2(-0.625,  0.625),
        vec2(-0.875, -0.125),
        vec2( 0.375, -0.875),
        vec2( 0.875,  0.875)
    );
    #if HWRT_TAA_JITTER == 1
        const float jitterScale = 0.125;
    #elif HWRT_TAA_JITTER == 2
        const float jitterScale = 0.33;
    #else
        const float jitterScale = 1.0;
    #endif
    int idx = int(floor(hwrtSanitizeNonNeg(mod8) + 0.5)) & 7;
    return offsets[idx] * jitterScale;
#endif
}

// Non-entity world geometry (including leaves 253, excluding entities/hand 254).
bool hwrtIsTaaJitteredPixel(float materialMask) {
    int matMaskInt = int(floor(clamp(materialMask, 0.0, 1.0) * 255.1));
    return (matMaskInt < 100 || matMaskInt == 253);
}

// Lightweight depth + normal fetch for spatial neighbor validation (skips sky & hand).
bool hwrtFetchDepthAndNormal(ivec2 rtPx, ivec2 rtDim, out float viewDist, out vec3 worldNormal) {
    ivec2 gbDim = max(ivec2(cam.screenSize.xy + 0.5), ivec2(1));
    ivec2 gbPx = hwrtRtToGbPixel(rtPx, rtDim, gbDim);
    float rawDepth = texelFetch(depthtex0, gbPx, 0).r;
    if (!(rawDepth > 0.0) || !hwrtIsFinite(rawDepth)) {
        viewDist = 1e6;
        worldNormal = vec3(0.0, 1.0, 0.0);
        return false;
    }
    float irisDepth = 1.0 - rawDepth;
    if (irisDepth < 0.56) {
        viewDist = 1e6;
        worldNormal = vec3(0.0, 1.0, 0.0);
        return false;
    }
    vec2 uv = (vec2(gbPx) + 0.5) * cam.screenSize.zw;
    float matMask = texelFetch(colortex6, gbPx, 0).g;
    if (hwrtIsTaaJitteredPixel(matMask)) {
        uv -= 0.5 * hwrtTaaJitterOffset(cam.extraParams.x) * cam.screenSize.zw;
    }
    vec4 ndc = vec4(uv * 2.0 - 1.0, irisDepth * 2.0 - 1.0, 1.0);
    vec4 viewPos = cam.projectionInverse * ndc;
    float invW = (abs(viewPos.w) > 1e-6) ? (1.0 / viewPos.w) : 1.0;
    viewPos.xyz *= invW;
    viewDist = length(viewPos.xyz);

    vec3 nMapped = texelFetch(colortex4, gbPx, 0).rgb;
    vec3 nGeo = texelFetch(colortex20, gbPx, 0).rgb;
    vec3 nBest = (dot(nMapped, nMapped) > 0.04) ? nMapped : nGeo;
    worldNormal = hwrtSafeNormalize(nBest, vec3(0.0, 1.0, 0.0));
    return hwrtIsFinite(viewDist);
}

// Full post-gbuffers G-buffer unpack with hardware reverse-Z reconstruction & TAA un-jitter.
// Maps rtPx (half-res or full-res) cleanly to its exact full-res G-buffer texel center.
HwrtGBufferSample hwrtUnpackGBuffer(ivec2 rtPx, ivec2 rtDim) {
    HwrtGBufferSample gb;
    ivec2 gbDim = max(ivec2(cam.screenSize.xy + 0.5), ivec2(1));
    ivec2 gbPx = hwrtRtToGbPixel(rtPx, rtDim, gbDim);

    gb.rawDepth = texelFetch(depthtex0, gbPx, 0).r;
    gb.isSky = !(gb.rawDepth > 0.0) || !hwrtIsFinite(gb.rawDepth);
    gb.irisDepth = clamp(1.0 - gb.rawDepth, 0.0, 1.0);
    gb.isHand = (!gb.isSky) && (gb.irisDepth < 0.56);
    gb.isJittered = false;

    if (gb.isSky || gb.isHand) {
        gb.viewDist = 1e6;
        gb.worldPos = cam.cameraPos.xyz;
        gb.rayOrigin = cam.cameraPos.xyz;
        gb.viewDir = vec3(0.0, 1.0, 0.0);
        gb.worldNormal = vec3(0.0, 1.0, 0.0);
        gb.geoNormal = vec3(0.0, 1.0, 0.0);
        gb.linearAlbedo = vec3(0.0);
        gb.smoothness = 0.0;
        gb.materialMask = 0.0;
        gb.skyLightFactor = 1.0;
        return gb;
    }

    vec3 tex6 = texelFetch(colortex6, gbPx, 0).rgb;
    gb.smoothness = clamp(hwrtSanitizeNonNeg(tex6.r), 0.0, 1.0);
    gb.materialMask = clamp(hwrtSanitizeNonNeg(tex6.g), 0.0, 1.0);
    gb.skyLightFactor = clamp(hwrtSanitizeNonNeg(tex6.b), 0.0, 1.0);
    gb.isJittered = hwrtIsTaaJitteredPixel(gb.materialMask);

    vec2 uv = (vec2(gbPx) + 0.5) * cam.screenSize.zw;
    if (gb.isJittered) {
        uv -= 0.5 * hwrtTaaJitterOffset(cam.extraParams.x) * cam.screenSize.zw;
    }
    vec4 ndc = vec4(uv * 2.0 - 1.0, gb.irisDepth * 2.0 - 1.0, 1.0);
    vec4 viewPos = cam.projectionInverse * ndc;
    float invW = (abs(viewPos.w) > 1e-6) ? (1.0 / viewPos.w) : 1.0;
    viewPos.xyz *= invW;

    gb.viewDist = max(hwrtSanitizeNonNeg(length(viewPos.xyz)), 0.01);
    gb.worldPos = (cam.viewInverse * vec4(viewPos.xyz, 1.0)).xyz;
    gb.viewDir = hwrtSafeNormalize(cam.cameraPos.xyz - gb.worldPos, vec3(0.0, 1.0, 0.0));

    // colortex20: world geometric normal (RGBA16F); colortex4: world normalM (RGBA8_SNORM).
    vec3 rawGeo = texelFetch(colortex20, gbPx, 0).rgb;
    vec3 rawMapped = texelFetch(colortex4, gbPx, 0).rgb;

    bool hasGeo = dot(rawGeo, rawGeo) > 0.04;
    bool hasMapped = dot(rawMapped, rawMapped) > 0.04;

    if (hasGeo) {
        gb.geoNormal = hwrtSafeNormalize(rawGeo, gb.viewDir);
    } else if (hasMapped) {
        gb.geoNormal = hwrtSafeNormalize(rawMapped, gb.viewDir);
    } else {
        gb.geoNormal = gb.viewDir;
    }

    // Ensure geometric normal faces camera on thin/double-sided foliage.
    if (dot(gb.geoNormal, gb.viewDir) < -0.05) {
        gb.geoNormal = -gb.geoNormal;
    }

    if (hasMapped) {
        gb.worldNormal = hwrtSafeNormalize(rawMapped, gb.geoNormal);
        if (dot(gb.worldNormal, gb.geoNormal) < 0.08) {
            gb.worldNormal = hwrtSafeNormalize(mix(gb.geoNormal, gb.worldNormal, 0.35), gb.geoNormal);
        }
    } else {
        gb.worldNormal = gb.geoNormal;
    }

    // Safe geometric-normal offset to eliminate self-intersection acne.
    float surfaceOffset = max(0.008, 0.0005 * gb.viewDist);
    gb.rayOrigin = gb.worldPos + gb.geoNormal * surfaceOffset;

    vec3 rawAlbedo = texelFetch(colortex10, gbPx, 0).rgb;
    gb.linearAlbedo = (dot(rawAlbedo, rawAlbedo) > 1e-6)
        ? pow(clamp(rawAlbedo, 0.0, 1.0), vec3(2.2))
        : vec3(0.5);
    return gb;
}

// Camera-relative reprojection via cam.prevViewProj with previous-frame TAA jitter alignment.
bool hwrtReprojectPrevUV(vec3 worldPos, bool isJittered, out vec2 prevUv) {
    vec3 relPos = worldPos - cam.cameraPos.xyz;
    vec4 clipPrev = cam.prevViewProj * vec4(relPos, 1.0);
    if (!(clipPrev.w > 1e-5) || !hwrtIsFinite(clipPrev.w)) {
        prevUv = vec2(-1.0);
        return false;
    }
    prevUv = (clipPrev.xy / clipPrev.w) * 0.5 + 0.5;
    if (isJittered) {
        prevUv += 0.5 * hwrtTaaJitterOffset(cam.extraParams.y) * cam.screenSize.zw;
    }
    if (!hwrtIsFinite(prevUv.x) || !hwrtIsFinite(prevUv.y)) {
        prevUv = vec2(-1.0);
        return false;
    }
    return all(greaterThanEqual(prevUv, vec2(0.0))) && all(lessThan(prevUv, vec2(1.0)));
}

// Direct sunlight/moonlight/End bounce radiance for 1-bounce GI and reflections.
vec3 hwrtEvaluateSunRadiance() {
    if (cam.world_type == 1u) return vec3(0.0);
    if (cam.world_type == 2u) {
        return vec3(0.32, 0.22, 0.48);
    }

    bool hasSky = (cam.flags & 4u) != 0u;
    if (!hasSky) return vec3(0.0);

    float rain = clamp(cam.prevCameraPos.w, 0.0, 1.0);
    float elev = clamp(cam.sunDir.w, -1.0, 1.0);
    // Smooth zero-crossing at elev == 0.0 prevents twilight jump between sun & moon.
    if (elev >= 0.0) {
        float dayFade = smoothstep(0.0, 0.06, elev);
        vec3 sunTint = mix(vec3(1.0, 0.46, 0.18), vec3(1.0, 0.96, 0.88), smoothstep(0.0, 0.38, elev));
        return hwrtSanitize(sunTint * (2.6 * dayFade * (1.0 - 0.72 * rain)));
    }
    float nightFade = smoothstep(0.0, 0.08, -elev);
    return hwrtSanitize(vec3(0.14, 0.20, 0.34) * (nightFade * (1.0 - 0.65 * rain)));
}

// Dimension-aware procedural sky/ambient miss evaluator for GI and reflections.
vec3 hwrtEvaluateSkyMiss(vec3 dir, bool includeSunDisk) {
    vec3 d = hwrtSafeNormalize(dir, vec3(0.0, 1.0, 0.0));

    // Nether: warm crimson/amber cavern atmosphere.
    if (cam.world_type == 1u) {
        vec3 baseFog = max(hwrtSanitize(cam.fogColor.rgb), vec3(0.14, 0.042, 0.024));
        float horizonGlow = 0.72 + 0.38 * (1.0 - abs(d.y));
        vec3 lavaUnder = vec3(0.24, 0.075, 0.022) * max(-d.y, 0.0);
        return hwrtSanitize(baseFog * horizonGlow + lavaUnder);
    }

    // End: deep violet cosmic void.
    if (cam.world_type == 2u) {
        vec3 baseEnd = max(hwrtSanitize(cam.skyColor.rgb), vec3(0.055, 0.032, 0.095));
        float upGrad = 0.65 + 0.45 * max(d.y, 0.0);
        return hwrtSanitize(baseEnd * upGrad);
    }

    // Overworld: horizon-to-zenith gradient + weather + optional sun disk.
    float rain = clamp(cam.prevCameraPos.w, 0.0, 1.0);
    float elev = clamp(cam.sunDir.w, -1.0, 1.0);
    vec3 skyCol = max(hwrtSanitize(cam.skyColor.rgb), vec3(0.02, 0.03, 0.06));
    vec3 fogCol = max(hwrtSanitize(cam.fogColor.rgb), vec3(0.03, 0.04, 0.07));

    float upFactor = pow(clamp(d.y, 0.0, 1.0), 0.55);
    vec3 dome = mix(fogCol, skyCol, upFactor);
    if (d.y < 0.0) {
        dome = mix(fogCol * 0.55, skyCol * 0.14, clamp(-d.y * 1.6, 0.0, 1.0));
    }

    // Always track the true sun direction across dusk/dawn (cam.sunDir flips to moon at elev < 0).
    vec3 sDir = hwrtSafeNormalize(cam.sunDir.xyz, vec3(0.0, 1.0, 0.0));
    vec3 trueSunDir = (elev >= 0.0) ? sDir : -sDir;
    float sunsetBand = exp(-abs(elev) * 6.0) * (1.0 - rain);
    float sunAlign = max(dot(d, trueSunDir), 0.0);
    dome += vec3(0.85, 0.34, 0.12) * (sunsetBand * pow(sunAlign, 4.0) * 0.45 * (1.0 - upFactor));

    if (includeSunDisk && elev > 0.0) {
        float disk = smoothstep(0.9991, 0.9997, sunAlign);
        float halo = pow(sunAlign, 64.0) * 0.35;
        vec3 sunGlow = hwrtEvaluateSunRadiance();
        dome += sunGlow * (disk * 4.0 + halo) * (1.0 - 0.85 * rain);
    }

    // Subtle rain overcast flattening.
    float overcastLuma = hwrtLuminance(dome);
    dome = mix(dome, vec3(overcastLuma * 0.92, overcastLuma * 0.96, overcastLuma * 1.02), rain * 0.45);
    return hwrtSanitize(dome);
}

#endif // HWRT_STAGE_RGEN

#endif // HWRT_COMMON_GLSL
