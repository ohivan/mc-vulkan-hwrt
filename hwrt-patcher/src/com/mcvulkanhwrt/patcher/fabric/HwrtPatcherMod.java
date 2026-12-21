package com.mcvulkanhwrt.patcher.fabric;

import com.mcvulkanhwrt.patcher.HwrtPatcher;
import net.fabricmc.api.ClientModInitializer;
import net.fabricmc.loader.api.FabricLoader;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.Enumeration;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.stream.Stream;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/**
 * Version-agnostic Fabric client mod that automatically patches Complementary Shaders
 * (r5.10.1) and Complementary + Euphoria Patches (1.11.7) in the user's shaderpacks
 * folder on launch.
 *
 * Runs as a "client" entrypoint so it executes right after EuphoriaPatcher's "main"
 * entrypoint finishes generating its patched pack on first launch.
 */
public final class HwrtPatcherMod implements ClientModInitializer {

    private static final String LOG_PREFIX = "[MC-Vulkan-HWRT] ";
    private static final String OUTPUT_SUFFIX = " + HWRT";
    private static final String COMPLEMENTARY_ANCHOR = "[LIGHTING_SETTINGS] [ATMOSPHERE_SETTINGS]";

    private record CandidatePack(
            Path path,
            String baseName,
            String style,
            boolean isEuphoria,
            boolean isDirectory
    ) {}

    @Override
    public void onInitializeClient() {
        try {
            Path gameDir = FabricLoader.getInstance().getGameDir();
            Path shaderpacksDir = gameDir.resolve("shaderpacks");
            patchShaderpacksDirectory(shaderpacksDir);
        } catch (Throwable t) {
            System.err.println(LOG_PREFIX + "Auto-patching failed (game launch will continue): " + t.getMessage());
            t.printStackTrace(System.err);
        }
    }

    /** Public helper also usable from standalone tests. */
    public static int patchShaderpacksDirectory(Path shaderpacksDir) throws IOException {
        if (!Files.isDirectory(shaderpacksDir)) {
            System.out.println(LOG_PREFIX + "No shaderpacks folder at " + shaderpacksDir + "; nothing to patch.");
            return 0;
        }

        List<CandidatePack> candidates = new ArrayList<>();
        try (Stream<Path> entries = Files.list(shaderpacksDir)) {
            List<Path> sorted = entries.sorted(Comparator.comparing(p -> p.getFileName().toString())).toList();
            for (Path entry : sorted) {
                CandidatePack candidate = inspectCandidate(entry);
                if (candidate != null) {
                    candidates.add(candidate);
                }
            }
        }

        if (candidates.isEmpty()) {
            System.out.println(LOG_PREFIX + "No unpatched Complementary r5.10.1 shaderpacks found in " + shaderpacksDir);
            return 0;
        }

        // If an Euphoria Patches pack exists for a given style (Reimagined/Unbound),
        // prefer patching the EP pack and skip the raw base pack for that same style.
        Set<String> stylesWithEuphoria = new HashSet<>();
        for (CandidatePack c : candidates) {
            if (c.isEuphoria() && !c.style().equals("Custom")) {
                stylesWithEuphoria.add(c.style());
            }
        }

        // Deduplicate by output name (prefer directory over zip if both exist)
        Map<String, CandidatePack> selected = new LinkedHashMap<>();
        for (CandidatePack c : candidates) {
            if (!c.isEuphoria() && stylesWithEuphoria.contains(c.style())) {
                System.out.println(LOG_PREFIX + "Skipping base " + c.path().getFileName()
                        + " (Euphoria Patches " + c.style() + " pack is present).");
                continue;
            }
            String outName = c.baseName() + OUTPUT_SUFFIX;
            CandidatePack existing = selected.get(outName);
            if (existing == null || (c.isDirectory() && !existing.isDirectory())) {
                selected.put(outName, c);
            }
        }

        int patchedCount = 0;
        for (Map.Entry<String, CandidatePack> entry : selected.entrySet()) {
            String outName = entry.getKey();
            CandidatePack candidate = entry.getValue();
            Path outputDir = shaderpacksDir.resolve(outName);

            if (isUpToDate(outputDir)) {
                System.out.println(LOG_PREFIX + "Up to date: " + outName);
                continue;
            }
            if (Files.exists(outputDir) && !isManagedHwrtOutput(outputDir)) {
                System.err.println(LOG_PREFIX + "Skipping " + outName
                        + " because a non-patcher folder/file already exists at that path.");
                continue;
            }

            System.out.println(LOG_PREFIX + "Patching '" + candidate.path().getFileName()
                    + "' -> '" + outName + "' (variant=" + (candidate.isEuphoria() ? "EP" : "Base")
                    + ", style=" + candidate.style() + ")...");

            Path stagingDir = Files.createTempDirectory("mc-vulkan-hwrt-stage-");
            boolean moved = false;
            try {
                HwrtPatcher.patchFromBundledResources(candidate.path(), stagingDir);
                if (Files.exists(outputDir)) {
                    deleteRecursively(outputDir);
                }
                moveOrCopyDirectory(stagingDir, outputDir);
                moved = true;
                patchedCount++;
                System.out.println(LOG_PREFIX + "Ready: " + outName);
            } catch (Exception e) {
                System.err.println(LOG_PREFIX + "Failed to patch '" + candidate.path().getFileName()
                        + "': " + e.getMessage());
            } finally {
                if (!moved) {
                    deleteRecursively(stagingDir);
                }
            }
        }

        return patchedCount;
    }

    private static CandidatePack inspectCandidate(Path entry) {
        String name = entry.getFileName().toString();
        if (name.startsWith(".") || name.endsWith(".txt") || name.endsWith(".properties")) {
            return null;
        }
        String lower = name.toLowerCase(Locale.ROOT);
        if (lower.endsWith(" + hwrt") || lower.endsWith(" + hwrt.zip")) {
            return null;
        }

        boolean isDir = Files.isDirectory(entry);
        boolean isZip = Files.isRegularFile(entry) && lower.endsWith(".zip");
        if (!isDir && !isZip) {
            return null;
        }

        try {
            if (isDir) {
                return inspectDirectory(entry, name);
            }
            return inspectZip(entry, name);
        } catch (Exception e) {
            return null;
        }
    }

    private static CandidatePack inspectDirectory(Path dir, String name) throws IOException {
        Path root = dir;
        if (!Files.isDirectory(root.resolve("shaders"))) {
            try (Stream<Path> children = Files.list(dir)) {
                List<Path> sub = children
                        .filter(Files::isDirectory)
                        .filter(p -> Files.isDirectory(p.resolve("shaders")))
                        .toList();
                if (sub.size() != 1) {
                    return null;
                }
                root = sub.getFirst();
            }
        }

        if (Files.exists(root.resolve(HwrtPatcher.MARKER_FILE))) {
            return null;
        }
        Path propsPath = root.resolve("shaders/shaders.properties");
        Path commonPath = root.resolve("shaders/lib/common.glsl");
        if (!Files.isRegularFile(propsPath) || !Files.isRegularFile(commonPath)) {
            return null;
        }

        String props = Files.readString(propsPath, StandardCharsets.UTF_8);
        if (!props.contains(COMPLEMENTARY_ANCHOR)) {
            return null;
        }
        String common = Files.readString(commonPath, StandardCharsets.UTF_8);
        String style = parseStyle(common);
        if (style == null) {
            return null;
        }

        boolean isEp = Files.isRegularFile(root.resolve(HwrtPatcher.EP_MARKER));
        return new CandidatePack(dir, name, style, isEp, true);
    }

    private static CandidatePack inspectZip(Path zipPath, String name) throws IOException {
        try (ZipFile zip = new ZipFile(zipPath.toFile(), StandardCharsets.UTF_8)) {
            String prefix = detectZipPrefix(zip);
            if (zip.getEntry(prefix + HwrtPatcher.MARKER_FILE) != null) {
                return null;
            }
            ZipEntry propsEntry = zip.getEntry(prefix + "shaders/shaders.properties");
            ZipEntry commonEntry = zip.getEntry(prefix + "shaders/lib/common.glsl");
            if (propsEntry == null || commonEntry == null) {
                return null;
            }

            String props = readZipEntry(zip, propsEntry);
            if (!props.contains(COMPLEMENTARY_ANCHOR)) {
                return null;
            }
            String common = readZipEntry(zip, commonEntry);
            String style = parseStyle(common);
            if (style == null) {
                return null;
            }

            boolean isEp = zip.getEntry(prefix + HwrtPatcher.EP_MARKER) != null;
            String baseName = name.substring(0, name.length() - 4);
            return new CandidatePack(zipPath, baseName, style, isEp, false);
        }
    }

    private static String detectZipPrefix(ZipFile zip) {
        Enumeration<? extends ZipEntry> entries = zip.entries();
        String nested = null;
        while (entries.hasMoreElements()) {
            String n = entries.nextElement().getName().replace('\\', '/');
            if (n.equals("shaders/") || n.startsWith("shaders/")) {
                return "";
            }
            int idx = n.indexOf("/shaders/");
            if (idx > 0 && n.indexOf('/') == idx) {
                String p = n.substring(0, idx + 1);
                if (nested == null) {
                    nested = p;
                } else if (!nested.equals(p)) {
                    return "";
                }
            }
        }
        return nested != null ? nested : "";
    }

    private static String readZipEntry(ZipFile zip, ZipEntry entry) throws IOException {
        try (InputStream in = zip.getInputStream(entry)) {
            return new String(in.readAllBytes(), StandardCharsets.UTF_8);
        }
    }

    private static String parseStyle(String commonGlsl) {
        if (!commonGlsl.contains("SHADER_STYLE")) {
            return null;
        }
        if (commonGlsl.contains("#define SHADER_STYLE 4")) {
            return "Unbound";
        }
        if (commonGlsl.contains("#define SHADER_STYLE 1")) {
            return "Reimagined";
        }
        return "Custom";
    }

    private static boolean isManagedHwrtOutput(Path outputDir) {
        return Files.isDirectory(outputDir) && Files.isRegularFile(outputDir.resolve(HwrtPatcher.MARKER_FILE));
    }

    private static boolean isUpToDate(Path outputDir) {
        Path marker = outputDir.resolve(HwrtPatcher.MARKER_FILE);
        if (!Files.isRegularFile(marker)) {
            return false;
        }
        try {
            String content = Files.readString(marker, StandardCharsets.UTF_8);
            return content.contains("patcherVersion=" + HwrtPatcher.PATCHER_VERSION);
        } catch (IOException e) {
            return false;
        }
    }

    private static void moveOrCopyDirectory(Path src, Path dst) throws IOException {
        try {
            Files.move(src, dst);
        } catch (IOException crossDevice) {
            // Fall back to recursive copy when temp dir is on a different drive/volume
            try (Stream<Path> walk = Files.walk(src)) {
                List<Path> paths = walk.toList();
                for (Path p : paths) {
                    Path target = dst.resolve(src.relativize(p));
                    if (Files.isDirectory(p)) {
                        Files.createDirectories(target);
                    } else {
                        if (target.getParent() != null) {
                            Files.createDirectories(target.getParent());
                        }
                        Files.copy(p, target);
                    }
                }
            }
            deleteRecursively(src);
        }
    }

    private static void deleteRecursively(Path dir) {
        if (!Files.exists(dir)) {
            return;
        }
        try (Stream<Path> walk = Files.walk(dir)) {
            walk.sorted(Comparator.reverseOrder()).forEach(p -> {
                try {
                    Files.deleteIfExists(p);
                } catch (IOException ignored) {}
            });
        } catch (IOException ignored) {}
    }
}
