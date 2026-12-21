# mc-vulkan-hwrt

<img width="2560" height="1440" alt="rt7" src="https://github.com/user-attachments/assets/109f528e-de76-434c-81cf-37cccad4cbb2" />

Proof of concept that adds native Vulkan hardware ray tracing to Complementary Shaders (`r5.10.1`) + Euphoria Patches (`1.11.7`) on Minecraft 26.4.1.

Mostly vibecoded with AI just to mess around and see what actual RT-core lighting looks like in modded MC Java while waiting for Iris/Aperture and Slang to mature. It runs surprisingly well, has plenty of rough edges, and isn't meant to be a serious Modrinth release.

**Before / after screenshots:** https://slow.pics/s/olF4FPBK

## What it does

Since MC 26.4.1 runs on Vulkan natively, this uses a fork of [vulkanite-modified](https://github.com/ohivan/vulkanite-modified) hooked in after Iris draws the normal world. That keeps Complementary's sky, clouds, water, entities, and Euphoria Patches features intact while tracing real shadowed colored blocklight, handheld torches, 1-bounce GI, and optional reflections on your GPU's RT hardware instead of using ACT or SSCL.

Rather than re-uploading Complementary or EP's files, this repo only has the original RT shaders (`hwrt-pack/`) and a small Java patcher (`hwrt-patcher/`) that patches your own copy. Technical details are in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) if you want them.

## Benchmarks

Automated 4-scene flythrough (`scripts/benchmark.ps1`) on a Ryzen 7 7800X3D + RTX 5070 Ti (driver 621.47, 32 GB RAM) at 2560x1440, render distance 12, sim distance 8, unlimited FPS, VSync off:

| Config | Avg FPS | 1% Low | Frame Time |
| :--- | ---: | ---: | ---: |
| Baseline (No RT) | 326 | 177 | 3.1 ms |
| ACT 6ch + SSCL | 267 | 146 | 3.7 ms |
| HWRT Half-Res (default) | 183 | 92 | 5.5 ms |
| HWRT Half-Res + Reflections | 173 | 87 | 5.8 ms |
| HWRT Full-Res | 92 | 58 | 10.9 ms |

<details>
<summary>Per-scene breakdown (Avg FPS)</summary>

Seed 8675309, 3s warmup + 8s recorded glide per scene. Full numbers (including 1% / 0.1% lows) are in [docs/benchmark-1440p.json](docs/benchmark-1440p.json).

| Config | Daylight | Lit Chamber | Lava Cave | Night + Torch |
| :--- | ---: | ---: | ---: | ---: |
| Baseline (No RT) | 261 | 411 | 373 | 261 |
| ACT 6ch + SSCL | 210 | 336 | 310 | 213 |
| HWRT Half-Res (default) | 171 | 199 | 191 | 172 |
| HWRT Half-Res + Reflections | 167 | 183 | 174 | 168 |
| HWRT Full-Res | 103 | 86 | 84 | 96 |

</details>

## Install

You need an RT-capable GPU (RTX 20+, RX 6000+, Intel Arc), recent Vulkan drivers, Java 25, and a Minecraft **26.4.1** Fabric instance with Vulkan enabled (`--graphicsBackend vulkan`).

1. Drop these mods into your `mods/` folder:
   - [Fabric API](https://modrinth.com/mod/fabric-api) `0.170.0+26.4.1`
   - [Sodium](https://modrinth.com/mod/sodium) `0.9.4+mc26.4`
   - [Iris](https://modrinth.com/mod/iris) `1.12.5+mc26.4.1`
   - `vulkanite-0.0.8-vulkan.7+mc26.4.1.jar` from [ohivan/vulkanite-modified Releases](https://github.com/ohivan/vulkanite-modified/releases) (MC 26.3 build is there too)
   - [EuphoriaPatcher](https://modrinth.com/mod/euphoria-patches) `1.11.7-r5.10.1-fabric` (optional, only if you want EP)

2. Grab **Complementary Reimagined** (or **Unbound**) **`r5.10.1`** from [Modrinth](https://modrinth.com/shader/complementary-reimagined). If you're using Euphoria Patches, put the Complementary zip in `shaderpacks/` and launch the game once so EP generates the `ComplementaryReimagined_r5.10.1 + EuphoriaPatches_1.11.7` pack, then close the game.

3. Clone/download this repo and run the patcher against that pack:

```powershell
# Windows (PowerShell)
.\scripts\patch-pack.ps1 `
    -InputPack "C:\path\to\ComplementaryReimagined_r5.10.1 + EuphoriaPatches_1.11.7" `
    -OutputDir "C:\path\to\minecraft\shaderpacks\ComplementaryEP-HWRT.zip"
```

```bash
# Linux / macOS
./scripts/patch-pack.sh "/path/to/ComplementaryReimagined_r5.10.1 + EuphoriaPatches_1.11.7" "/path/to/shaderpacks/ComplementaryEP-HWRT.zip"
```

Passing a `.zip` to `-OutputDir` outputs a zipped shaderpack; passing a folder path outputs an unzipped folder. Works on base Complementary Reimagined/Unbound `r5.10.1` too without EP.

4. Launch MC 26.4.1, pick `ComplementaryEP-HWRT` in Iris, and tweak whatever you want under `Shader Pack Settings -> HWRT Settings`.

## Known issues

- Shader-only emissives (glowing ores, crimson stems, etc.) don't actually cast RT blocklight since only vanilla light-emitting blocks go into the Light BVH right now.
- Blocklight colors can look slightly off or inconsistent on some blocks (like glow berries picking up green from the vine texture), and tiny emitters like the End exit portal torches can get clipped/under-sampled.
- Switching dimensions can freeze the game hard or almost crash it.
- Changing Euphoria Patches settings takes forever to apply/reload.
- Pixelated shading isn't hooked up to HWRT.
- No compatibility fixes for mods like Jacaranda - Enchantment Visuals.
- Occasional denoiser ghosting or artifacts in certain spots.
- Daytime outdoor GI looks pretty much the same with RT on or off; caves, Trial Chambers, Nether, and night scenes are where you actually notice it.

## Credits & License

Built on top of work by [MCRcortex](https://github.com/MCRcortex/vulkanite), [sjrsjz](https://github.com/sjrsjz/vulkanite-modified) (`vulkanite-modified` & [Dirt-RT](https://github.com/sjrsjz/Dirt-RT)), [EminGT](https://www.complementary.dev/) (Complementary), [SpacEagle17](https://www.euphoriapatches.com/) (Euphoria Patches), [IrisShaders](https://github.com/IrisShaders/Iris), [CaffeineMC](https://github.com/CaffeineMC/sodium), and [Redi2Go](https://github.com/Redi2Go/PhotonicEngine) (Photonics).

Original files in this repo are [MIT](LICENSE). No Complementary or Euphoria Patches files are included here.
