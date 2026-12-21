# Option C Architecture Contract — Native-Vulkan HWRT for Complementary r5.10.1 + Euphoria Patches 1.11.7

This document is the single source of truth shared across all implementation workers (`Vulkanite Engine`, `HWRT Shaders`, `Complementary/Euphoria Patcher`, and `Smoke Verification`).

---

## 1. Vulkanite Engine Contract (`repos/vulkanite-modified`)

### 1.1 `shaders.properties` Directives
All directives are backwards-compatible with existing `PRE_GBUFFERS` packs (`Dirt-RT`, built-in smoke pack):
- `rt.stage = pre_gbuffers | post_gbuffers | pre_composite` (default: `pre_gbuffers`)
- `rt.<N>.stage = pre_gbuffers | post_gbuffers | pre_composite` (optional per-pass override)
- `rt.gbuffer = true | false` (auto-enabled if any pass uses `post_gbuffers` or `pre_composite`)
- `rt.storageImages = <name0> <name1> ...` (whitespace-separated list of Iris `image.<name>` names bound to `set = 4, binding = 40 + k` as `VK_DESCRIPTOR_TYPE_STORAGE_IMAGE`)
- `rt.vanillaLights = true | false` (default: `false`; when `true` alongside `rt.lightBvh = true`, `TerrainEmission` includes vanilla emissive block sprites even without LabPBR `_s` emission, while still prioritizing LabPBR `_s.a < 255` when present)
- `rt.entities = true | false` (default: `true` for legacy packs; Option C binds to `HWRT_ENTITY_RT`, defaulting to `false` to skip per-frame entity BLAS/TLAS rebuild overhead while keeping entities fully HWRT-lit via G-buffer rasterization)

### 1.2 Lifecycle Injection Points (`MixinIrisRenderingPipeline`)
- `beginLevelRendering` `HEAD`: `vulkanite$pipeline.beginFrame()` resets per-frame TLAS/BLAS/LightBVH recording guard so `recordScene()` runs at most once per frame across all stages, and increments `frameId` once per frame.
- `renderShadows` `TAIL`: dispatches `Stage.PRE_GBUFFERS` passes (preserving existing startup/resize 1-frame skip).
- `beginTranslucents` `@At(value = "INVOKE", target = "Lnet/irisshaders/iris/pipeline/CompositeRenderer;renderAll()V")`: dispatches `Stage.POST_GBUFFERS` passes right after `renderTargets.copyPreTranslucentDepth()` and immediately before `deferredRenderer.renderAll()`, passing `renderTargets`, `flippedAfterPrepare`, `customImages`, and `iris.getStorageBuffers()`.
- `finalizeLevelRendering` `@At(value = "INVOKE", target = "Lnet/irisshaders/iris/pipeline/CompositeRenderer;renderAll()V")`: dispatches `Stage.PRE_COMPOSITE` passes immediately before `compositeRenderer.renderAll()`, passing `renderTargets`, `flippedAfterTranslucent`, `customImages`, and `iris.getStorageBuffers()`.
- Synchronization: every stage invokes `backend.textures.flush()` and `backend.sync(VK_PIPELINE_STAGE_2_RAY_TRACING_SHADER_BIT_KHR, VK_ACCESS_2_SHADER_READ_BIT_KHR, VK_ACCESS_2_SHADER_WRITE_BIT_KHR)`. All RenderPearl/Iris textures stay permanently in `VK_IMAGE_LAYOUT_GENERAL`.
- 26.4.1 portability guardrail: all new G-buffer/storage-image code MUST operate strictly on `GpuTextureView` / `VulkanGpuTextureView` / `VulkanImage` / `VulkanCommandBridge` / `VulkanRenderBackend`, never on `AbstractTexture` or `vkCmdBeginRenderingKHR`.

### 1.3 Extended `CameraInfo` UBO (`set = 0, binding = 0`, 512 bytes, `std140`)
Bytes `0..143` are 100% binary-identical to stock Vulkanite:
```glsl
layout(std140, set = 0, binding = 0) uniform CameraInfo {
    vec3 corners[4];          //   0..63   (std140 16B stride: BL, BR, TL, TR)
    mat4 viewInverse;         //  64..127  (inverse(gbufferModelView * translate(-cameraPos)))
    uint frameId;             // 128..131  (monotonic per-frame counter)
    uint flags;               // 132..135  (bits 0..1: fluid 0=air,1=water,2=lava,3=snow; bit 2: hasSkyLight)
    uint world_type;          // 136..139  (0=overworld, 1=nether, 2=end)
    float dhFarPlane;         // 140..143  (DH far plane or 0.0)
    mat4 projectionInverse;   // 144..207  (Iris gbufferProjectionInverse, undoRevZ applied)
    mat4 prevViewProj;        // 208..271  (prevProjection * prevModelView * translate(cameraPos - prevCameraPos))
    vec4 screenSize;          // 272..287  (width, height, 1.0/width, 1.0/height)
    vec4 cameraPos;           // 288..303  (cameraPos.xyz, sunAngle [0..1])
    vec4 prevCameraPos;       // 304..319  (prevCameraPos.xyz, rainStrength [0..1])
    vec4 sunDir;              // 320..335  (world-space active shadow/sun-or-moon dir.xyz [End: 45 deg tilted by sunPathRotation], sunElevation [-1..1] [End: 0.7])
    vec4 heldLightMain;       // 336..351  (linear RGB color, intensity [0..1]; 0 if not emitting)
    vec4 heldLightOff;        // 352..367  (linear RGB color, intensity [0..1]; 0 if not emitting)
    vec4 skyColor;            // 368..383  (linear ambient sky RGB, eyeBrightnessSky [0..1])
    vec4 fogColor;            // 384..399  (linear fog RGB, nearPlane)
    vec4 extraParams;         // 400..415  (currFramemod8, prevFramemod8, farPlane, worldTimeNorm [0..1])
} cam;
```
Notes:
- `prevViewProj` operates on **camera-relative** coordinates: `vec4 clipPrev = cam.prevViewProj * vec4(worldPos - cam.cameraPos.xyz, 1.0);` (prevents float32 precision loss at large world coords).
- `cam.viewInverse[3].xyz == cam.cameraPos.xyz` (absolute Minecraft world space == TLAS space).
- `depthtex0` stores **hardware reverse-Z** (`0.0` = sky, `1.0` = near):
  ```glsl
  float rawDepth = texelFetch(depthtex0, pixel, 0).r;
  // sky if rawDepth <= 0.0
  float irisDepth = 1.0 - rawDepth;
  vec2 uv = (vec2(pixel) + 0.5) * cam.screenSize.zw;
  vec4 ndc = vec4(uv * 2.0 - 1.0, irisDepth * 2.0 - 1.0, 1.0);
  vec4 viewPos = cam.projectionInverse * ndc;
  viewPos.xyz /= viewPos.w;
  vec3 worldPos = (cam.viewInverse * vec4(viewPos.xyz, 1.0)).xyz;
  ```

### 1.4 Descriptor Set `set = 4` (`gbufferLayout`, bound only when `usesGbuffers == true`)
All descriptors use `VK_IMAGE_LAYOUT_GENERAL` and are visible to all RT stages (`RAYGEN | CLOSEST_HIT | ANY_HIT | MISS | INTERSECTION`):
- `binding = 0`: `depthtex0` (`COMBINED_IMAGE_SAMPLER`, nearest+clamp)
- `binding = 1`: `depthtex1` (`COMBINED_IMAGE_SAMPLER`, nearest+clamp)
- `binding = 2`: `depthtex2` (`COMBINED_IMAGE_SAMPLER`, nearest+clamp)
- `binding = 3..34`: `colortex0` .. `colortex31` (`COMBINED_IMAGE_SAMPLER`, binding = `3 + i`; linear+clamp if `allowsLinearFiltering()` else nearest+clamp; 1x1 fallback view when `renderTargets.get(i) == null`; respects `flippedAfterPrepare` / `flippedAfterTranslucent`)
- `binding = 40 + k`: `rt.storageImages[k]` (`STORAGE_IMAGE`, `VK_IMAGE_LAYOUT_GENERAL`, `CustomImage.image().getView()`; falls back to a valid 1x1 `RGBA16F` storage image if not found)

---

## 2. Option C Buffer & Image Allocation (Zero Conflict in Base r5.10.1 & EP 1.11.7)

### 2.1 G-Buffers Read by Post-GBuffers RT (`set = 4`)
- `depthtex0` (`set = 4, binding = 0`): opaque + solid hand depth (hardware reverse-Z)
- `colortex4` (`set = 4, binding = 7`): `RGBA8_SNORM` world-space normal-mapped `normalM`
- `colortex6` (`set = 4, binding = 9`): `.r = smoothnessD`, `.g = materialMask`, `.b = skyLightFactor`
- `colortex10` (`set = 4, binding = 13`): `RGBA8` raw surface albedo `oldAlbedo` (matches EP Photonics)
- `colortex20` (`set = 4, binding = 23`): `RGBA16F` world-space geometric normal `worldGeoNormal` in `.rgb` (matches EP Photonics; on EP, `deferred1.glsl` preserves `.rgb` for `composite.glsl` reflection upsampling and writes `hwrtLightMask` into `.a` for `composite5.glsl` Purkinje desaturation)

### 2.2 Iris Custom Images (`shaders.properties`, `set = 4, binding = 40..43` + compute-only `hwrt_aux2_img`)
Controlled by `HWRT_HALF_RES` (`1` = `0.5 0.5` Fast default with bilateral upsample in `deferred1.glsl` & `composite.glsl`; `0` = `1.0 1.0` Ultra full-resolution):
```properties
# Scale S is 0.5 when HWRT_HALF_RES == 1 (default), or 1.0 when HWRT_HALF_RES == 0 (Ultra):
rt.0.dispatch = S S 1
rt.1.dispatch = S S 1

image.hwrt_direct_img = hwrt_direct_sampler rgba rgba16f half_float false true S S
image.hwrt_gi_img     = hwrt_gi_sampler     rgba rgba16f half_float false true S S
image.hwrt_refl_img   = hwrt_refl_sampler   rgba rgba16f half_float false true S S
image.hwrt_aux_img    = hwrt_aux_sampler    rgba rgba16f half_float false true S S
image.hwrt_aux2_img   = none                rgba rgba16f half_float false true S S
rt.storageImages      = hwrt_direct_img hwrt_gi_img hwrt_refl_img hwrt_aux_img
```
- `hwrt_direct_img` (`set = 4, binding = 40`): `.rgb` = denoised shadowed colored blocklight + handheld light; `.a` = RT sun shadow visibility (`1.0` lit, `0.0` occluded)
- `hwrt_gi_img` (`set = 4, binding = 41`): `.rgb` = denoised 1-bounce colored GI; `.a` = combined luminance variance
- `hwrt_refl_img` (`set = 4, binding = 42`): `.rgb` = denoised HWRT reflections; `.a` = hit confidence / specular mask
- `hwrt_aux_img` (`set = 4, binding = 43`): scratch ping-pong image for À-Trous spatial denoiser (Direct / Refl)
- `hwrt_aux2_img` (Iris compute-only, NOT in `rt.storageImages`): second scratch ping-pong image enabling fused joint Direct+GI À-Trous passes in a single compute dispatch

### 2.3 Iris SSBOs (`set = 3, binding = 4..7`, free in both Complementary & EP)
Scaled identically to `S` (`0.5 0.5` when `HWRT_HALF_RES == 1`, `1.0 1.0` when `HWRT_HALF_RES == 0`):
```properties
bufferObject.4 = 32 true S S
bufferObject.5 = 32 true S S
bufferObject.6 = 64 true S S
bufferObject.7 = 16 true S S
```
- `bufferObject.4` (`binding = 4`): ReSTIR DI Reservoir Buffer A (`32 B/pixel` = `HwrtReservoir`: `uvec4 sampleInfo`, `vec4 state`)
- `bufferObject.5` (`binding = 5`): ReSTIR DI Reservoir Buffer B (`32 B/pixel`, ping-ponged by `cam.frameId & 1u`)
- `bufferObject.6` (`binding = 6`): Temporal History & Moments Buffer (`64 B/pixel`: `vec4 directHistAndLen`, `vec4 giHistAndVar`, `vec4 reflHistAndM2`, `vec4 prevRelPosAndDepth`)
- `bufferObject.7` (`binding = 7`): Previous-Frame Surface Metadata (`16 B/pixel`: `vec4 prevNormalAndSunShadow`)

### 2.4 Pass Schedule
1. `ray0.rgen` (`POST_GBUFFERS`, Group 0, `S x S`): G-buffer unpack -> ReSTIR DI initial candidates (`rt.lightBvh`) + visibility ray + temporal reservoir reuse -> handheld dynamic shadowed light -> 1-bounce colored GI (emissive + sun bounce + sky bounce + Light BVH bounce) -> optional RT sun shadow -> optional RT GGX reflections -> writes raw GI/Refl/Handheld/SunShadow + Reservoir.
2. `ray1.rgen` (`POST_GBUFFERS`, Group 1, `S x S`): ReSTIR DI spatial reuse (3-4 neighbors with depth/normal edge-stopping + visibility validation ray) -> final direct blocklight + handheld shading -> SVGF temporal accumulation & variance moments (`bufferObject.6/7`) -> writes `hwrt_direct_img`, `hwrt_gi_img`, `hwrt_refl_img`.
3. Fused 6-pass 3×3 edge-stopping À-Trous wavelet spatial denoiser (Iris compute before `deferred1.fsh`, using `depthtex0`, `colortex4`/`colortex20`, variance, `hwrt_aux_img`, `hwrt_aux2_img`):
   - `deferred.csh`   (`TARGET=3, DIR=0, STEP=1, MIN_LEVEL=1`): Joint Direct+GI step 1 (`direct,gi -> aux,aux2`)
   - `deferred_a.csh` (`TARGET=3, DIR=1, STEP=2, MIN_LEVEL=1`): Joint Direct+GI step 2 (`aux,aux2 -> direct,gi`)
   - `deferred_b.csh` (`TARGET=3, DIR=0, STEP=4, MIN_LEVEL=3`): Joint Direct+GI step 4 (Ultra only, disabled via `shaders.properties` when `HWRT_DENOISER_PASSES < 3`)
   - `deferred_c.csh` (`TARGET=3, DIR=1, STEP=8, MIN_LEVEL=3`): Joint Direct+GI step 8 (Ultra only, disabled via `shaders.properties` when `HWRT_DENOISER_PASSES < 3`)
   - `deferred1_a.csh` (`TARGET=2, DIR=0, STEP=1, MIN_LEVEL=1`): Reflection step 1 (`refl -> aux`, disabled when `HWRT_REFLECTIONS == 0` or `HWRT_DENOISER_PASSES == 0`)
   - `deferred1_b.csh` (`TARGET=2, DIR=1, STEP=2, MIN_LEVEL=1`): Reflection step 2 (`aux -> refl`, disabled when `HWRT_REFLECTIONS == 0` or `HWRT_DENOISER_PASSES == 0`)
   *(Note: reflection passes use `deferred1_a.csh`/`deferred1_b.csh` rather than `deferred1.csh` because Iris's `ShaderPack` maps `program.<dim>/deferred1.enabled=false` to ALL stages sharing the `deferred1` base name, which would otherwise disable Complementary's `deferred1.fsh`/`deferred1.vsh` when reflections or HWRT are off! Iris's `ProgramSet.readComputeArray` loads `_a`/`_b` cleanly even when slot 0 `deferred1.csh` is absent.)*
4. `deferred1.glsl`: calls `ApplyHwrtDeferredLighting(...)` right after `playerPos` computation (bilateral upsample when `HWRT_HALF_RES == 1`; before SSAO, `waterRefColor`, `DoFog`, clouds, bloom, tonemap, TAA).
5. `composite.glsl`: calls `bool hwrtReflApplied = ApplyHwrtReflections(...)` when `HWRT_REFLECTIONS == 1`, skipping duplicate `colortex7` far-plane temporal reprojection on strong HWRT hits.

---

## 3. Licensing Hard Rule
- `hwrt-pack/` and `hwrt-patcher/` MUST contain ONLY 100% original code, GLSL shaders, and declarative anchor patch recipes.
- NEVER copy or commit Complementary or Euphoria Patches shader source files into any repository.
- Patched outputs go strictly to `workspace/` (gitignored / local only).
