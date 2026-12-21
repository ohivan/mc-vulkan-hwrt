# mc-vulkan-hwrt — Agent Swarm Briefing

## Goal
Build **Option C: "Euphoria Patches + Photonics, but with Native-Vulkan Hardware Ray Tracing"**:
1. Extend `repos/vulkanite-modified` (`26.3-vulkan`) with a **post-gbuffers / pre-deferred** Vulkan ray-tracing dispatch hook that binds Iris's rasterized `depthtex0` + `colortex*` (read-only sampled images/storage images) alongside Vulkanite's TLAS (`VK_KHR_acceleration_structure`), Light BVH (`rt.lightBvh`), Entity LabPBR, and Iris SSBOs (`bufferObject.N`).
2. Implement a **Photonics-style hybrid HWRT lighting/reflection pass** (shadowed colored blocklight via `rt.lightBvh` + ReSTIR DI, handheld dynamic shadowed light, 1-bounce colored GI, optional RT reflections / sun shadows, temporal + spatial denoiser) wired into **Complementary Shaders (`r5.10.1`) + Euphoria Patches (`1.11.7`)**, replacing `Screenspace Colored Lighting` (`SSCL`) and `Advanced Color Tracing` (`ACT`).
3. Ship clean distribution via a **patcher** (never redistribute raw Complementary shader files — follow `EuphoriaPatcher` / `ShaderPatcher` license pattern).
4. *(Phase 2)* Port forward from **MC 26.3** to **MC 26.4.1** (`binaries/mods/26.4.1/` + `repos/iris` branch `26.4`).

---

## Hardware & Environment
- **GPU:** NVIDIA GeForce RTX 5070 Ti (`Vulkan 1.4.357`, driver `621.47`) — supports `VK_KHR_acceleration_structure`, `VK_KHR_ray_query`, `VK_KHR_ray_tracing_pipeline`.
- **JDK:** JDK 25 (`C:\Program Files\Eclipse Adoptium\jdk-25.0.5.10002-hotspot` / `C:\Program Files\BellSoft\LibericaJDK-25`). Always dot-source `.\scripts\env.ps1` first.
- **Asset Cache:** PrismLauncher caches MC 26.3 (`34.json`) and 26.4 (`36.json`) assets at `%APPDATA%\PrismLauncher\assets`.

---

## Directory Layout

| Path | Role | Git Remotes / Branch |
| :--- | :--- | :--- |
| `repos/vulkanite-modified/` | **Primary mod fork** — Native-Vulkan HWRT Iris extension (`MixinIrisRenderingPipeline.java`, `VulkanPipeline.java`, `src/smoke/`) | `origin`: `ohivan/vulkanite-modified` (`26.3-vulkan`), `upstream`: `sjrsjz/vulkanite-modified` |
| `repos/iris/` | **Iris fork** — lowercase `iris` so Vulkanite's `../iris/build/libs/...` resolves automatically | `origin`: `ohivan/Iris` (`vulkanite-pinned` @ `8ebd1c2ba`; also `26.3-new`, `26.4`), `upstream`: `IrisShaders/Iris` |
| `repos/EuphoriaPatcher/` | **Patcher fork** (MPL-2.0) — reference / base for shipping shader patches legally | `origin`: `ohivan/EuphoriaPatcher` (`multiloader`), `upstream`: `EuphoriaPatches/EuphoriaPatcher` |
| `repos/reference/Dirt-RT/` | **Read-only reference** — working Vulkanite `rayN`, Light BVH (`lib/rt/vulkanite/`), Entity LabPBR, denoiser, `tools/shader_compile.py` | `sjrsjz/Dirt-RT` (`radiance-cache-dev`) |
| `repos/reference/photonics-docs/` | **Read-only reference** — Photonics `shader_interface.glsl` + `README.md` (clean G-buffer adapter contract to emulate) | `Redi2Go/PhotonicEngine` (`docs`) |
| `repos/reference/ShaderPatcher/` | **Read-only reference** — Euphoria Patches' standalone patching library | `EuphoriaPatches/ShaderPatcher` |
| `workspace/complementary-base/` | Extracted `ComplementaryReimagined_r5.10.1.zip` for read-only inspection (do **not** commit Complementary files to public repos!) | Local only |
| `binaries/mods/26.3/` | Mod jars for MC 26.3 (`sodium` 0.9.3-beta.5 + 0.9.4, `iris` 1.12.3 + local snapshot, `fabric-api` 0.170.0, `EuphoriaPatcher` 1.11.7, `DistantHorizons` 3.4.1, locally built `vulkanite`) | — |
| `binaries/mods/26.4.1/` | Mod jars for MC 26.4.1 (`sodium` 0.9.4, `iris` 1.12.5, `fabric-api` 0.170.0, `EuphoriaPatcher` 1.11.7) | — |
| `binaries/shaderpacks/` | `ComplementaryReimagined_r5.10.1.zip`, `ComplementaryUnbound_r5.10.1.zip`, `Dirt RT.zip`, `VulkaniteDemoPack.zip` | — |
| `binaries/tools/` | Portable CLI tools: `glslang/bin/glslangValidator.exe` (16.7.0), `renderdoc/RenderDoc_1.47_64/renderdoccmd.exe` (1.47), `headlessmc/headlessmc-launcher-windows-x64.exe` (3.0.0-RC9) | — |
| `scripts/` | `env.ps1`, `compile-shaders.ps1`, `smoke-test.ps1` | — |

---

## Key Technical Anchors (Already Verified)

1. **Where Vulkanite currently hooks Iris (`MixinIrisRenderingPipeline.java`):**
   - Currently `@Inject(method = "renderShadows", at = @At("TAIL"))` — runs **before** `gbuffers_*`, with only 4 descriptor sets (`set=0` scene/TLAS/LightBVH/atlas, `set=1` geometry SSBOs, `set=2` custom textures, `set=3` Iris `bufferObject.N` SSBOs).
   - **Option C core change:** Add a post-gbuffers / pre-deferred (or pre-composite) dispatch stage in `MixinIrisRenderingPipeline` + `VulkanPipeline` that binds Iris's native Vulkan `depthtex0` and `colortex*` image views (after proper `VK_PIPELINE_STAGE_2_RAY_TRACING_SHADER_BIT_KHR` layout/sync transitions), controllable from `shaders.properties` (e.g., `rt.stage = post_gbuffers` or per-pass stage).
2. **Complementary `r5.10.1` SSBO usage (`workspace/complementary-base/shaders/shaders.properties`):**
   - Uses `bufferObject.0` (ACT voxel volume) and `bufferObject.3` (5376 bytes).
   - Free SSBO bindings for RT passes: **`bufferObject.1`, `bufferObject.2`, `bufferObject.4..12`**.
3. **Photonics contract to mirror (`repos/reference/photonics-docs/shader_interface.glsl`):**
   - Shader pack supplies `albedo`, `world_pos` (reconstructed from `depthtex0`), `world_normal`, `world_normal_mapped`, and sky miss color.
   - HWRT pass outputs denoised `direct_blocklight`, `handheld_light`, `indirect_gi` (plus optional `rt_reflection` / `rt_sun_shadow`) into SSBOs/images that Complementary's deferred/composite lighting reads instead of `SSCL` and `ACT`.
4. **Licensing hard rule:**
   - **Never** publish unmodified or modified Complementary shaderpack files in public Git repos (`ohivan/*`). Only commit our own `.rgen`/`.rchit`/`.rahit`/`.rmiss`/`.glsl` files and patch recipes/diffs.

---

## Agent CLI Testing & Debugging Loop

Agents MUST verify changes via CLI before claiming work is done:

### 1. Instant Static Shader Validation (<1s, no Minecraft launch)
```powershell
.\scripts\compile-shaders.ps1 -ShaderDir <path-to-shaders>
# Or single file:
.\scripts\compile-shaders.ps1 -File <path\ray0.rgen> -IncludeRoot <path\shaders>
```

### 2. Automated Hidden-Window Minecraft Vulkan Smoke Test (GPU Readback!)
Vulkanite ships a built-in headless/hidden-window Fabric test harness (`src/smoke/java/me/cortex/vulkanite/smoke/SmokeClient.java`) that boots MC 26.3 on `--graphicsBackend vulkan`, creates an isolated test world, places light/entity fixtures, runs GPU SSBO readback assertions (detecting zero hits, NaN/Inf, memory leaks, resize/reload/toggle regressions), and writes `smoke-result.txt`:
```powershell
# Fast built-in ray hit/miss probe:
.\scripts\smoke-test.ps1

# Light BVH + Dirt-RT end-to-end GPU readback test:
.\scripts\smoke-test.ps1 -Shaderpack ".\repos\reference\Dirt-RT" -LightBvh

# With custom Option C shaderpack (add custom GPU probe assertions in src/smoke/):
.\scripts\smoke-test.ps1 -Shaderpack "<path-to-test-pack>"
```
*(Add `-Validation` once LunarG Vulkan SDK is installed to turn on `VK_LAYER_KHRONOS_validation`.)*

### 3. Programmatic GPU Frame Capture (`RenderDoc CLI`)
When debugging black screens, descriptor mismatches, or broken normals/depth in Vulkan:
```powershell
. .\scripts\env.ps1
renderdoccmd capture -d "$env:MC_HWRT_ROOT\repos\vulkanite-modified" -c "$env:MC_HWRT_ROOT\captures\frame" -- cmd /c ".\gradlew.bat runSmokeClient -PsmokeTest --no-daemon"
```
Inspect `.rdc` captures via RenderDoc GUI (`qrenderdoc.exe`) or Python (`renderdoc` module inside `binaries\tools\renderdoc\RenderDoc_1.47_64\`).

### 4. Standalone CLI Minecraft Launcher (`HeadlessMC`)
For launching arbitrary modpack combinations (e.g., 26.3 or 26.4.1 with `EuphoriaPatcher` + `Complementary` + custom `vulkanite`) outside Gradle:
```powershell
. .\scripts\env.ps1
headlessmc-launcher-windows-x64.exe
```

### Optional One-Time Host Installs (Not Yet Installed)
- **LunarG Vulkan SDK** (adds `VK_LAYER_KHRONOS_validation` + `spirv-val.exe` — currently not installed on host): `winget install KhronosGroup.VulkanSDK`
- **NVIDIA Nsight Graphics** (optional, for RTX 5070 Ti ray-tracing shader profiling): install via NVIDIA developer site if needed.
