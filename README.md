# mc-vulkan-hwrt

**A proof-of-concept adding real Vulkan hardware ray tracing (RT cores) to Complementary Shaders + Euphoria Patches on Minecraft Java 26.4.1.**

> **Heads up before you expect a polished Modrinth release:** I'm just a teenager vibecoding random stuff (heavily AI-assisted) to get a glimpse of what the next era of modded Minecraft Java graphics actually feels like right now, while we wait for Iris's upcoming Aperture/Slang rewrite and proper community RT packs. It works, it's genuinely playable at high FPS, and it also has real rough edges — all listed honestly below.

---

## Interactive Before / After Comparisons (slow.pics style)

GitHub READMEs don't support interactive JavaScript sliders, so I put a lightweight **`slow.pics`-style viewer** on GitHub Pages with a drag slider, click/Space instant A/B flip, and 2× zoom across 7 scenes (Trial Chamber, Lava Cave, Nether, Cave Lantern, Lush Cave, The End, Pillager Outpost):

### 👉 **[Open the Interactive A/B Comparison Slider](https://ohivan.github.io/mc-vulkan-hwrt/)**

*(All comparisons captured at 2560×1440 on Minecraft 26.4.1 with Complementary Reimagined r5.10.1 + Euphoria Patches 1.11.7.)*

### Quick Previews

| HWRT Off (Complementary + EP) | HWRT On (Native-Vulkan RT) |
| :---: | :---: |
| ![Trial Chamber Off](docs/comparisons/01-trial-chamber-off.webp) | ![Trial Chamber On](docs/comparisons/01-trial-chamber-on.webp) |
| **Trial Chamber** — flat vanilla/approximate light | **Trial Chamber** — copper bulbs & torches cast real ray-traced shadows behind pillars |
| ![Lava Cave Off](docs/comparisons/02-lava-cave-off.webp) | ![Lava Cave On](docs/comparisons/02-lava-cave-on.webp) |
| **Deep Lava Cave** — limited local glow | **Deep Lava Cave** — lava bounce light fills the whole cavern with real overhang shadows |
| ![Cave Lantern Off](docs/comparisons/04-cave-lantern-off.webp) | ![Cave Lantern On](docs/comparisons/04-cave-lantern-on.webp) |
| **Cave Lantern** — light bleeds through solid stone | **Cave Lantern** — stone overhang cleanly blocks the lantern's light |
| ![Nether Off](docs/comparisons/03-nether-off.webp) | ![Nether On](docs/comparisons/03-nether-on.webp) |
| **Nether Crimson Forest** — baseline lighting | **Nether Crimson Forest** — lava falls illuminate the cliffs *(and shows a known bug: shader-emissive crimson stems don't emit RT light yet)* |

---

## What is this actually doing?

Normally in Minecraft shaders, colored lighting is faked in one of two ways:
- **ACT (Advanced Color Tracing):** packs nearby blocks into a low-res voxel grid and flood-fills light through it (limited range, leaks through thin blocks).
- **SSCL (Screenspace Colored Lighting):** guesses colored light only from what's currently visible on your screen (disappears when you look away from the light).

Because **Minecraft 26.4.1** runs natively on Vulkan, this project takes a fork of [sjrsjz/vulkanite-modified](https://github.com/ohivan/vulkanite-modified) and hooks it in **after** Minecraft/Iris finishes drawing the normal world (so Complementary's skies, clouds, water, Euphoria Patches effects, and regular entities all stay intact), then uses your GPU's actual ray-tracing hardware (`VK_KHR_ray_tracing_pipeline` + a Light BVH of glowing blocks) to trace:
- Real shadowed colored blocklight (including colored light passing through stained glass)
- Soft-shadowed handheld torches/lanterns
- 1-bounce colored global illumination (bounce light off walls, lava glow, etc.)
- Optional ray-traced reflections & contact sun shadows

Instead of illegally re-uploading Complementary Shaders or Euphoria Patches, this repo ships a small **Java patcher** (`hwrt-patcher/`) + our **100% original RT shaders** (`hwrt-pack/`). You supply your own Complementary (or Complementary + EP) pack, run one script, and it spits out the HWRT-enabled shaderpack.

*(If you're a dev curious about the Vulkan descriptor sets, UBO layouts, and pass order, see [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).)*

---

## Performance Benchmarks (Real Numbers)

Measured using the built-in automated 4-scene flythrough benchmark (`scripts/benchmark.ps1`) on Minecraft **26.4.1** (Vulkan, VSync off, Unlimited FPS, Render Distance **12**, Simulation Distance **8**).

**Test rig:** AMD Ryzen 7 7800X3D · NVIDIA GeForce RTX 5070 Ti (Driver `621.47`) · 32 GB RAM · **2560×1440 (1440p)**

| Configuration (2560×1440, RD 12) | Avg FPS | Median FPS | 1% Low | 0.1% Low | Avg Frame Time |
| :--- | ---: | ---: | ---: | ---: | ---: |
| Complementary + EP (Baseline, No HWRT) | **326.4** | 355.8 | 177.3 | 95.4 | 3.06 ms |
| Complementary + EP (ACT 6 Chunks + SSCL) | **267.5** | 296.5 | 146.3 | 90.6 | 3.74 ms |
| **HWRT Half-Res (Default — Recommended)** | **183.1** | 186.4 | **91.7** | **69.3** | 5.46 ms |
| HWRT Half-Res + RT Reflections | **172.9** | 176.4 | 87.3 | 61.8 | 5.79 ms |
| HWRT Full-Res (Ultra) | **92.2** | 90.6 | 57.6 | 48.3 | 10.85 ms |

*Takeaway:* On an RTX 5070 Ti at native 1440p, the default **Half-Res HWRT** preset adds only **~2.4 ms** over baseline (or **~1.7 ms** over ACT + SSCL), staying around **180+ FPS average / 90+ FPS 1% lows**. Full-Res traces 4× as many rays and still sits around **92 FPS average**.

<details>
<summary><strong>Click for per-scene breakdown (all 4 benchmark scenes)</strong></summary>

Each run loads deterministic seed `8675309`, builds indoor light/stained-glass/lava/water test chambers near spawn, warms up for 3s per scene, and records every frame over an 8s automated camera flythrough per scene (~32s / 3,000–10,000+ frames per config):

| Scene (2560×1440, RD 12) | Baseline Avg / 1% | ACT 6ch + SSCL Avg / 1% | HWRT Half-Res Avg / 1% | HWRT Full-Res Avg / 1% | HWRT Half-Res + Refl Avg / 1% |
| :--- | ---: | ---: | ---: | ---: | ---: |
| 1. Daylight Outdoor Overworld | 260.8 / 134.9 | 209.7 / 110.2 | 170.5 / 80.9 | 102.8 / 56.8 | 167.0 / 78.3 |
| 2. Copper/Torch Chamber & Stained Glass | 411.3 / 260.3 | 336.4 / 217.0 | 199.3 / 100.5 | 86.3 / 58.6 | 183.1 / 96.3 |
| 3. Deep Lava Cavern & Water | 372.7 / 232.6 | 310.4 / 205.3 | 190.6 / 101.3 | 83.5 / 56.7 | 173.6 / 90.7 |
| 4. Night Forest + Handheld Torch | 260.8 / 181.5 | 213.3 / 151.6 | 171.9 / 93.8 | 96.0 / 61.7 | 167.8 / 89.5 |

Raw JSON data: [`docs/benchmark-1440p.json`](docs/benchmark-1440p.json). Want to run this exact benchmark on your own GPU? Clone the repo + Vulkanite fork and run `.\scripts\benchmark.ps1` (supports `-Width 1920 -Height 1080`, `-RenderDistance 12`, and `-ShowWindow` to watch the flythrough live).

</details>

---

## How to Try It Yourself (Simple Install Guide)

### What you'll need
- A **hardware ray-tracing GPU** (NVIDIA RTX 20-series or newer, AMD RX 6000+, or Intel Arc) with up-to-date Vulkan drivers.
- **Java 25** (needed for both Minecraft 26.4.1 and running the shader patcher).
- **Minecraft 26.4.1** with **Fabric Loader** (PrismLauncher makes this super easy).
- Make sure Minecraft launches with Vulkan enabled (add `--graphicsBackend vulkan` to your instance/game arguments if your launcher doesn't enable it automatically).

### Step 1 — Install the Mods
Drop these into your MC 26.4.1 `mods/` folder:
1. **[Fabric API](https://modrinth.com/mod/fabric-api)** (`0.170.0+26.4.1`)
2. **[Sodium](https://modrinth.com/mod/sodium)** (`0.9.4+mc26.4`)
3. **[Iris Shaders](https://modrinth.com/mod/iris)** (`1.12.5+mc26.4.1`)
4. **Our modified Vulkanite mod** — download `vulkanite-0.0.8-vulkan.7+mc26.4.1.jar` from **[ohivan/vulkanite-modified Releases](https://github.com/ohivan/vulkanite-modified/releases)** *(MC 26.3 jar is also there if you need it)*.
5. *(Optional, for Euphoria Patches)* **[EuphoriaPatcher](https://modrinth.com/mod/euphoria-patches)** (`1.11.7-r5.10.1-fabric`).

### Step 2 — Get Complementary Shaders `r5.10.1`
Download **Complementary Shaders - Reimagined** (or **Unbound**) **`r5.10.1`** from [Modrinth](https://modrinth.com/shader/complementary-reimagined).
- **If you want Euphoria Patches too:** Put the Complementary `.zip` into your `shaderpacks/` folder, launch Minecraft once with the `EuphoriaPatcher` mod installed, and let it generate the `ComplementaryReimagined_r5.10.1 + EuphoriaPatches_1.11.7` folder/zip inside `shaderpacks/`. Then close the game — that generated pack is what you'll patch in Step 3.

### Step 3 — Run the Patcher
Clone or download this repo, open a terminal inside it, and point the patcher at your Complementary (or Complementary + EP) `.zip` or folder:

**Windows (PowerShell):**
```powershell
# Example patching Complementary + Euphoria Patches into a ready-to-drop .zip:
.\scripts\patch-pack.ps1 `
    -InputPack "C:\path\to\ComplementaryReimagined_r5.10.1 + EuphoriaPatches_1.11.7" `
    -OutputDir "C:\path\to\minecraft\shaderpacks\ComplementaryEP-HWRT.zip"
```
*(You can also point `-InputPack` directly at `ComplementaryReimagined_r5.10.1.zip` or `ComplementaryUnbound_r5.10.1.zip` without Euphoria Patches. Passing a folder path instead of `.zip` to `-OutputDir` outputs an unzipped shaderpack folder.)*

**Linux / macOS:**
```bash
./scripts/patch-pack.sh "/path/to/ComplementaryReimagined_r5.10.1 + EuphoriaPatches_1.11.7" "/path/to/shaderpacks/ComplementaryEP-HWRT.zip"
```

### Step 4 — Play & Tweak
Launch Minecraft 26.4.1, open **Video Settings -> Shader Packs**, and select `ComplementaryEP-HWRT`!
- Inside **Shader Pack Settings -> HWRT Settings**, you can toggle **Half-Res vs Full-Res**, **RT Reflections**, **Sun Shadows**, **GI Intensity**, **Blocklight Intensity**, and **Denoiser Passes**.
- When HWRT is turned on, conflicting ACT and Screenspace Colored Lighting options are automatically bypassed so they don't waste FPS.

---

## Known Rough Edges (Being Honest)

Since this is a proof of concept and not something I'm trying to pass off as a finished Modrinth release, here are the real bugs and quirks I ran into while playing:

- **Shader-only emissive textures don't cast real RT light yet:** Things like Complementary's glowing ores or crimson stems glow on the surface, but because they aren't vanilla light-emitting blocks, they don't get added to Vulkanite's Light BVH yet.
- **Inconsistent blocklight colors / small emitters:** Emitter color sampling sometimes grabs the wrong pixel on complex textures (for example, glow berries occasionally tinting green from the vine pixels in Lush Caves), and tiny emitters tucked into blocks (like The End exit portal torches) can get under-sampled or clipped.
- **Dimension transitions are rough:** Switching between Overworld / Nether / End can cause a heavy freeze or near-crash while acceleration structures rebuild.
- **Slow shader reloads when tweaking Euphoria Patches settings:** Changing EP options triggers a long shader recompile/reload wait.
- **No pixelated shading support yet:** Complementary's pixelated lighting style isn't integrated with the HWRT pass.
- **Mod shader-compat gaps:** No custom compatibility fixes yet for mods like **Jacaranda - Enchantment Visuals**.
- **Occasional artifacts:** Under certain angles, fast turns, or tricky corners you can spot denoiser ghosting or lighting artifacts.
- **Daytime outdoor GI looks pretty close to normal Complementary + EP:** Where HWRT really shines right now is caves, Trial Chambers, Nether, interiors, and night scenes; bright sunny outdoor scenes look mostly like normal Complementary + EP with slightly lifted shadows under overhangs.

---

## Credits & Inspirations

None of this would exist without the actual graphics wizards whose work this stands on top of:
- **[MCRcortex](https://github.com/MCRcortex/vulkanite)** — original Vulkanite creator
- **[sjrsjz](https://github.com/sjrsjz/vulkanite-modified)** — `vulkanite-modified` (native MC 26.x Vulkan port, Light BVH, Entity PBR) and **[Dirt-RT](https://github.com/sjrsjz/Dirt-RT)**
- **[EminGT](https://www.complementary.dev/)** — Complementary Shaders
- **[SpacEagle17](https://www.euphoriapatches.com/)** — Euphoria Patches & `ShaderPatcher` (inspiration for the legal patcher workflow)
- **[IrisShaders](https://github.com/IrisShaders/Iris)** & **[CaffeineMC](https://github.com/CaffeineMC/sodium)** — Iris & Sodium on Vulkan
- **[Redi2Go](https://github.com/Redi2Go/PhotonicEngine)** — Photonics (inspiration for the hybrid G-buffer + RT lighting integration style)

---

## License

All original files in this repository (`hwrt-pack/`, `hwrt-patcher/`, `scripts/`, `docs/`) are licensed under the [MIT License](LICENSE). No Complementary Shaders or Euphoria Patches files are distributed in this repository. The companion mod fork ([ohivan/vulkanite-modified](https://github.com/ohivan/vulkanite-modified)) follows upstream Vulkanite's license.
