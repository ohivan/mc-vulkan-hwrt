#ifndef HWRT_BINDINGS_GLSL
#define HWRT_BINDINGS_GLSL

#include "hwrt_settings.glsl"

// ============================================================================
// Shared Data Structures (Byte-Exact ABI per docs/ARCHITECTURE.md)
// ============================================================================

// Vulkanite 40-byte terrain/entity vertex ABI (160 bytes per quad).
struct HwrtVertex {
    uvec2 position;
    uvec2 colorAndUV;
    uvec2 lightAndMidUV;
    uvec2 tangentAndNormal;
    uvec2 blockAndMidBlock;
};

struct HwrtQuad {
    HwrtVertex vertices[4];
};

// ReSTIR DI Reservoir (32 bytes / pixel, bufferObject.4 & bufferObject.5).
//   sampleInfo.x = geomSlot
//   sampleInfo.y = quadIdx
//   sampleInfo.z = packUnorm2x16(quadUV)
//   sampleInfo.w = packHalf2x16(vec2(sourcePdf, emitterPower))
//   state.x      = wSum
//   state.y      = M (clamped <= 20.0)
//   state.z      = W (unbiased contribution weight)
//   state.w      = targetPdf
struct HwrtReservoir {
    uvec4 sampleInfo;
    vec4 state;
};

// Temporal History & Moments Item (64 bytes / pixel, bufferObject.6).
//   directHistAndLen.rgb  = accumulated direct + handheld linear irradiance
//   directHistAndLen.a    = history frame count
//   giHistAndVar.rgb      = accumulated 1-bounce GI linear irradiance
//   giHistAndVar.a        = 1st luminance moment (mean)
//   reflHistAndM2.rgb     = accumulated reflection linear radiance
//   reflHistAndM2.a       = 2nd luminance moment (M2)
//   prevRelPosAndDepth.xyz = worldPos - cameraPos (camera-relative precision)
//   prevRelPosAndDepth.w   = linear view distance
struct HwrtHistoryItem {
    vec4 directHistAndLen;
    vec4 giHistAndVar;
    vec4 reflHistAndM2;
    vec4 prevRelPosAndDepth;
};

// Ray Payloads (max recursion depth = 1; all iterative tracing in .rgen).
struct HwrtSurfacePayload {
    float hitT;
    uint geometryKey;
    uint primitiveId;
    vec2 barycentrics;
    uint flags;
};

const uint HWRT_SHADOW_FLAG_MISSED           = 1u;
const uint HWRT_SHADOW_FLAG_SKIP_NEAR_ENTITY = 2u;
const uint HWRT_SHADOW_FLAG_ALLOW_TRANSLUCENT = 4u;

struct HwrtShadowPayload {
    vec3 transmittance;
    uint flags;
    uint skipGeom;
    uint skipQuad;
};

// ============================================================================
// Ray-Tracing Stage Descriptor Bindings (set = 0, 1, 3, 4)
// ============================================================================
#ifdef HWRT_STAGE_RT

// Extended 512-byte CameraInfo UBO (std140, set = 0, binding = 0).
layout(std140, set = 0, binding = 0) uniform CameraInfo {
    vec3 corners[4];          //   0..63   (std140 16B stride: BL, BR, TL, TR)
    mat4 viewInverse;         //  64..127  (inverse(gbufferModelView * translate(-cameraPos)))
    uint frameId;             // 128..131  (monotonic per-frame counter)
    uint flags;               // 132..135  (bits 0..1: fluid; bit 2: hasSkyLight)
    uint world_type;          // 136..139  (0=overworld, 1=nether, 2=end)
    float dhFarPlane;         // 140..143  (DH far plane or 0.0)
    mat4 projectionInverse;   // 144..207  (Iris gbufferProjectionInverse, undoRevZ applied)
    mat4 prevViewProj;        // 208..271  (prevProj * prevMV * translate(camPos - prevCamPos))
    vec4 screenSize;          // 272..287  (width, height, 1.0/width, 1.0/height)
    vec4 cameraPos;           // 288..303  (cameraPos.xyz, sunAngle [0..1])
    vec4 prevCameraPos;       // 304..319  (prevCameraPos.xyz, rainStrength [0..1])
    vec4 sunDir;              // 320..335  (world-space sun/moon dir.xyz, sunElevation [-1..1])
    vec4 heldLightMain;       // 336..351  (linear RGB color, intensity [0..1])
    vec4 heldLightOff;        // 352..367  (linear RGB color, intensity [0..1])
    vec4 skyColor;            // 368..383  (linear ambient sky RGB, eyeBrightnessSky [0..1])
    vec4 fogColor;            // 384..399  (linear fog RGB, nearPlane)
    vec4 extraParams;         // 400..415  (jitterX, jitterY, farPlane, worldTimeNorm [0..1])
} cam;

layout(set = 0, binding = 1) uniform accelerationStructureEXT acc;

// Entity motion vertices (8 bytes each: 4x FP16 stored in uvec2).
layout(std430, set = 0, binding = 2) readonly buffer EntityMotionBuffer {
    uvec2 deltaAndValidHalf[];
} entityMotionBuffer;

layout(set = 0, binding = 3) uniform sampler2D blockTex;
layout(set = 0, binding = 4) uniform sampler2D blockTexNormal;
layout(set = 0, binding = 5) uniform sampler2D blockTexSpecular;
layout(set = 0, binding = 6) uniform sampler2D entityTextures[256];

#ifdef HWRT_USE_LIGHT_BVH
layout(std430, set = 0, binding = 7) readonly buffer VltLightBvh {
    uvec4 header;
    uvec4 records[];
} vltLightBvh;

layout(buffer_reference, std430, buffer_reference_align = 16) readonly buffer VltLightSection {
    uvec4 header;
    vec4 origin;
    uvec4 records[];
};

layout(buffer_reference, std430, buffer_reference_align = 8) readonly buffer VltQuadLookup {
    uvec2 entries[];
};
#endif // HWRT_USE_LIGHT_BVH

// Geometry attribute buffers indexed by TLAS geometry slot (set = 1, binding = 0).
layout(std430, set = 1, binding = 0) readonly buffer HwrtGeometryBuffer {
    HwrtQuad quads[];
} geometryBuffers[];

#ifdef HWRT_STAGE_RGEN
// Iris SSBO bindings (set = 3, bindings 4..7).
layout(std430, set = 3, binding = 4) buffer HwrtReservoirBufA {
    HwrtReservoir items[];
} hwrtReservoirA;

layout(std430, set = 3, binding = 5) buffer HwrtReservoirBufB {
    HwrtReservoir items[];
} hwrtReservoirB;

layout(std430, set = 3, binding = 6) buffer HwrtHistoryBuf {
    HwrtHistoryItem items[];
} hwrtHistory;

layout(std430, set = 3, binding = 7) buffer HwrtMetaBuf {
    vec4 prevNormalAndSun[];
} hwrtMeta;

// Post-GBuffers Iris render targets & custom storage images (set = 4).
layout(set = 4, binding = 0)  uniform sampler2D depthtex0;
layout(set = 4, binding = 1)  uniform sampler2D depthtex1;
layout(set = 4, binding = 2)  uniform sampler2D depthtex2;
layout(set = 4, binding = 7)  uniform sampler2D colortex4;
layout(set = 4, binding = 9)  uniform sampler2D colortex6;
layout(set = 4, binding = 13) uniform sampler2D colortex10;
layout(set = 4, binding = 23) uniform sampler2D colortex20;

layout(set = 4, binding = 40, rgba16f) uniform image2D hwrt_direct_img;
layout(set = 4, binding = 41, rgba16f) uniform image2D hwrt_gi_img;
layout(set = 4, binding = 42, rgba16f) uniform image2D hwrt_refl_img;
layout(set = 4, binding = 43, rgba16f) uniform image2D hwrt_aux_img;

// Flat RT-grid index (clamped for 100% OOB safety on odd window sizes).
uint hwrtPixelIndex(ivec2 px, ivec2 dim) {
    ivec2 safeDim = max(dim, ivec2(1));
    ivec2 safePx = clamp(px, ivec2(0), safeDim - ivec2(1));
    return uint(safePx.y) * uint(safeDim.x) + uint(safePx.x);
}

HwrtReservoir hwrtLoadCurrReservoir(uint idx) {
    return ((cam.frameId & 1u) == 0u) ? hwrtReservoirA.items[idx] : hwrtReservoirB.items[idx];
}

void hwrtStoreCurrReservoir(uint idx, HwrtReservoir r) {
    if ((cam.frameId & 1u) == 0u) {
        hwrtReservoirA.items[idx] = r;
    } else {
        hwrtReservoirB.items[idx] = r;
    }
}

HwrtReservoir hwrtLoadPrevReservoir(uint idx) {
    return ((cam.frameId & 1u) == 0u) ? hwrtReservoirB.items[idx] : hwrtReservoirA.items[idx];
}
#endif // HWRT_STAGE_RGEN

#endif // HWRT_STAGE_RT

// ============================================================================
// Iris Compute Stage Bindings (À-Trous Denoiser deferred*.csh)
// Iris VulkanResourceTransformer strips binding on samplers/images and resolves
// them by exact Iris uniform name; explicit bindings allow offline glslang -V
// validation without altering runtime Iris behavior.
// ============================================================================
#ifdef HWRT_STAGE_IRIS_COMP
layout(binding = 0) uniform sampler2D depthtex0;
layout(binding = 1) uniform sampler2D colortex4;
layout(binding = 2) uniform sampler2D colortex6;
layout(binding = 3) uniform sampler2D colortex20;

layout(binding = 4, rgba16f) uniform image2D hwrt_direct_img;
layout(binding = 5, rgba16f) uniform image2D hwrt_gi_img;
layout(binding = 6, rgba16f) uniform image2D hwrt_refl_img;
layout(binding = 7, rgba16f) uniform image2D hwrt_aux_img;
layout(binding = 8, rgba16f) uniform image2D hwrt_aux2_img;
#endif // HWRT_STAGE_IRIS_COMP

// ============================================================================
// Iris Fragment Stage Bindings (deferred1.glsl & composite.glsl)
// ============================================================================
#ifdef HWRT_STAGE_IRIS_FRAG
uniform sampler2D hwrt_direct_sampler;
uniform sampler2D hwrt_gi_sampler;
uniform sampler2D hwrt_refl_sampler;
#endif // HWRT_STAGE_IRIS_FRAG

#endif // HWRT_BINDINGS_GLSL
