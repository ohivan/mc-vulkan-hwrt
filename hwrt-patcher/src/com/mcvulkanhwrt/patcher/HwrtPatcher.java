package com.mcvulkanhwrt.patcher;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.FileVisitResult;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.SimpleFileVisitor;
import java.nio.file.StandardCopyOption;
import java.nio.file.attribute.BasicFileAttributes;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.Enumeration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.TreeSet;
import java.util.stream.Stream;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

/**
 * Clean, legal declarative anchor patcher for wiring original Option C
 * Native-Vulkan Hardware Ray Tracing shaders into Complementary Shaders
 * (Reimagined / Unbound) and Complementary + Euphoria Patches.
 *
 * Strictly zero third-party shader source files are stored in or bundled with
 * this tool. The user supplies their own base shaderpack at runtime; inputs
 * are never mutated in place.
 */
public final class HwrtPatcher {

    public static final String PATCHER_VERSION = "0.1.0";
    public static final String MARKER_FILE = "shaders/lib/hwrt/.hwrt_patched";
    public static final String EP_MARKER = "shaders/lib/misc/myFile.glsl";
    private static final String BUNDLED_ROOT = "hwrt-assets/";
    private static final String BUNDLED_MANIFEST = BUNDLED_ROOT + "manifest.txt";

    private enum Variant {
        BASE_COMPLEMENTARY("base_complementary.recipe"),
        EUPHORIA_PATCHES("euphoria_patches.recipe");

        final String recipeFile;

        Variant(String recipeFile) {
            this.recipeFile = recipeFile;
        }
    }

    private enum Op {
        REPLACE_ONCE,
        INSERT_AFTER_ONCE,
        INSERT_BEFORE_ONCE,
        OPTIONAL_REPLACE_ONCE,
        APPEND
    }

    private record Hunk(
            String recipeName,
            int lineNumber,
            String targetRelativePath,
            Op op,
            String anchor,
            String content) {}

    private record RayWrapper(String fileName, String includePath, boolean needsBdaExtensions) {}

    private record AtrousPass(String fileName, int passIndex, int target, int dir, int step, int minLevel) {}

    private static final List<RayWrapper> RAY_WRAPPERS = List.of(
            new RayWrapper("ray0.rgen", "lib/hwrt/passes/ray0_rgen.glsl", true),
            new RayWrapper("ray0_0.rchit", "lib/hwrt/passes/ray0_0_rchit.glsl", false),
            new RayWrapper("ray0_0.rahit", "lib/hwrt/passes/ray0_0_rahit.glsl", false),
            new RayWrapper("ray0_0.rmiss", "lib/hwrt/passes/ray0_0_rmiss.glsl", false),
            new RayWrapper("ray0_1.rchit", "lib/hwrt/passes/ray0_1_rchit.glsl", false),
            new RayWrapper("ray0_1.rahit", "lib/hwrt/passes/ray0_1_rahit.glsl", false),
            new RayWrapper("ray0_1.rmiss", "lib/hwrt/passes/ray0_1_rmiss.glsl", false),
            new RayWrapper("ray1.rgen", "lib/hwrt/passes/ray1_rgen.glsl", true),
            new RayWrapper("ray1_0.rchit", "lib/hwrt/passes/ray1_0_rchit.glsl", false),
            new RayWrapper("ray1_0.rahit", "lib/hwrt/passes/ray1_0_rahit.glsl", false),
            new RayWrapper("ray1_0.rmiss", "lib/hwrt/passes/ray1_0_rmiss.glsl", false)
    );

    private static final List<AtrousPass> ATROUS_PASSES = List.of(
            new AtrousPass("deferred.csh",    0, 3, 0, 1, 1), // Joint Direct+GI step 1: direct,gi -> aux,aux2
            new AtrousPass("deferred_a.csh",  1, 3, 1, 2, 1), // Joint Direct+GI step 2: aux,aux2 -> direct,gi
            new AtrousPass("deferred_b.csh",  2, 3, 0, 4, 3), // Joint Direct+GI step 4 (Ultra only): direct,gi -> aux,aux2
            new AtrousPass("deferred_c.csh",  3, 3, 1, 8, 3), // Joint Direct+GI step 8 (Ultra only): aux,aux2 -> direct,gi
            new AtrousPass("deferred1_a.csh", 4, 2, 0, 1, 1), // Refl step 1 (when HWRT_REFLECTIONS==1): refl -> aux
            new AtrousPass("deferred1_b.csh", 5, 2, 1, 2, 1)  // Refl step 2 (when HWRT_REFLECTIONS==1): aux -> refl
    );

    private static final String ATROUS_INCLUDE = "lib/hwrt/passes/deferred_atrous.glsl";

    public static void main(String[] args) {
        try {
            run(args);
        } catch (PatchException e) {
            System.err.println("[HWRT-PATCHER ERROR] " + e.getMessage());
            System.exit(1);
        } catch (Exception e) {
            System.err.println("[HWRT-PATCHER FATAL] " + e.getMessage());
            e.printStackTrace(System.err);
            System.exit(2);
        }
    }

    private static void printUsage() {
        System.out.println("""
                Usage:
                  java com.mcvulkanhwrt.patcher.HwrtPatcher \\
                    --input   <base-shaderpack.zip | extracted-dir> \\
                    --shaders <hwrt-pack/shaders> \\
                    --recipes <hwrt-patcher/recipes> \\
                    --output  <output-dir | output.zip> \\
                    [--strict-shaders]
                """);
    }

    private static void run(String[] args) throws IOException {
        Path input = null;
        Path shadersDir = null;
        Path recipesDir = null;
        Path output = null;
        boolean strictShaders = false;

        for (int i = 0; i < args.length; i++) {
            switch (args[i]) {
                case "--input", "-i" -> input = Path.of(requireArg(args, ++i, "--input"));
                case "--shaders", "-s" -> shadersDir = Path.of(requireArg(args, ++i, "--shaders"));
                case "--recipes", "-r" -> recipesDir = Path.of(requireArg(args, ++i, "--recipes"));
                case "--output", "-o" -> output = Path.of(requireArg(args, ++i, "--output"));
                case "--strict-shaders" -> strictShaders = true;
                case "--help", "-h" -> {
                    printUsage();
                    return;
                }
                default -> throw new PatchException("Unknown argument: " + args[i]);
            }
        }

        if (input == null || output == null) {
            printUsage();
            throw new PatchException("Missing required arguments (--input and --output).");
        }
        if (shadersDir == null && recipesDir == null) {
            patchFromBundledResources(input, output);
            return;
        }
        if (shadersDir == null || recipesDir == null) {
            printUsage();
            throw new PatchException("Pass both --shaders and --recipes, or omit both to use resources bundled inside the jar.");
        }
        patch(input, shadersDir, recipesDir, output, strictShaders);
    }

    public static void patchFromBundledResources(Path input, Path output) throws IOException {
        Path bundledTemp = Files.createTempDirectory("hwrt-bundled-assets-");
        try {
            extractBundledAssets(bundledTemp);
            patch(input, bundledTemp.resolve("shaders"), bundledTemp.resolve("recipes"), output, true);
        } finally {
            deleteDirectory(bundledTemp);
        }
    }

    private static void extractBundledAssets(Path destDir) throws IOException {
        ClassLoader cl = HwrtPatcher.class.getClassLoader();
        try (InputStream manifestIn = cl.getResourceAsStream(BUNDLED_MANIFEST)) {
            if (manifestIn == null) {
                throw new PatchException("Bundled HWRT assets manifest not found on classpath (" + BUNDLED_MANIFEST
                        + "). Pass --shaders and --recipes explicitly when running outside the packaged jar.");
            }
            String manifest = new String(manifestIn.readAllBytes(), StandardCharsets.UTF_8);
            if (manifest.startsWith("\uFEFF")) {
                manifest = manifest.substring(1);
            }
            int extracted = 0;
            for (String rawLine : splitLinesLF(manifest)) {
                String rel = rawLine.trim().replace('\\', '/');
                if (rel.isEmpty() || rel.startsWith("#")) {
                    continue;
                }
                Path target = destDir.resolve(rel).normalize();
                if (!target.startsWith(destDir.normalize())) {
                    throw new PatchException("Illegal bundled asset path: " + rel);
                }
                try (InputStream resIn = cl.getResourceAsStream(BUNDLED_ROOT + rel)) {
                    if (resIn == null) {
                        throw new PatchException("Missing bundled asset resource: " + BUNDLED_ROOT + rel);
                    }
                    if (target.getParent() != null) {
                        Files.createDirectories(target.getParent());
                    }
                    Files.copy(resIn, target, StandardCopyOption.REPLACE_EXISTING);
                    extracted++;
                }
            }
            if (extracted == 0) {
                throw new PatchException("Bundled HWRT assets manifest was empty.");
            }
        }
    }

    public static void patch(Path input, Path shadersDir, Path recipesDir, Path output, boolean strictShaders) throws IOException {
        if (!Files.exists(input)) {
            throw new PatchException("Input path does not exist: " + input);
        }
        if (!Files.isDirectory(recipesDir)) {
            throw new PatchException("Recipes directory does not exist: " + recipesDir);
        }

        boolean outputIsZip = output.getFileName().toString().toLowerCase(Locale.ROOT).endsWith(".zip");
        Path workDir;
        boolean deleteWorkDir;
        if (outputIsZip) {
            workDir = Files.createTempDirectory("hwrt-patcher-work-");
            deleteWorkDir = true;
        } else {
            workDir = output.toAbsolutePath().normalize();
            deleteWorkDir = false;
            if (Files.exists(workDir)) {
                if (workDir.equals(input.toAbsolutePath().normalize())) {
                    throw new PatchException("Output directory must not equal input directory (input is read-only): " + workDir);
                }
                deleteDirectory(workDir);
            }
            Files.createDirectories(workDir);
        }

        boolean succeeded = false;
        try {
            // 1. Copy or extract input pack cleanly without mutating source
            int inputFiles = stageInput(input, workDir);
            validatePackRoot(workDir, input);

            // Prevent double-patching an already patched pack
            if (Files.exists(workDir.resolve(MARKER_FILE))) {
                throw new PatchException("Input pack appears to already be HWRT-patched (" + MARKER_FILE + " exists). Pass an unpatched base pack.");
            }

            // 2. Detect variant & Complementary visual style
            Variant variant = Files.exists(workDir.resolve(EP_MARKER))
                    ? Variant.EUPHORIA_PATCHES
                    : Variant.BASE_COMPLEMENTARY;
            String styleHint = detectStyle(workDir);

            System.out.println("=================================================================");
            System.out.println("MC Vulkan HWRT Declarative Anchor Patcher");
            System.out.println("  Input   : " + input.toAbsolutePath().normalize());
            System.out.println("  Output  : " + output.toAbsolutePath().normalize());
            System.out.println("  Variant : " + variant + " (" + styleHint + ")");
            System.out.println("  Staged  : " + inputFiles + " base pack files");
            System.out.println("=================================================================");

            // 3. Copy original HWRT shaders into <workDir>/shaders/lib/hwrt/
            int copiedShaders = copyOriginalShaders(shadersDir, workDir, strictShaders);

            // 4. Parse and apply declarative recipes
            List<Path> recipePaths = List.of(
                    recipesDir.resolve("common.recipe"),
                    recipesDir.resolve(variant.recipeFile)
            );
            int appliedHunks = 0;
            int skippedOptional = 0;
            TreeSet<String> modifiedFiles = new TreeSet<>();

            for (Path recipePath : recipePaths) {
                if (!Files.isRegularFile(recipePath)) {
                    throw new PatchException("Required recipe file not found: " + recipePath);
                }
                List<Hunk> hunks = parseRecipe(recipePath);
                for (Hunk hunk : hunks) {
                    boolean applied = applyHunk(workDir, hunk);
                    if (applied) {
                        appliedHunks++;
                        modifiedFiles.add(hunk.targetRelativePath);
                    } else {
                        skippedOptional++;
                    }
                }
            }

            // 5. Generate dimension wrappers (ray0/ray1 + deferred..deferred_g)
            int wrappersGenerated = generateWrappers(workDir);

            // 6. Write non-intrusive patch marker inside lib/hwrt/
            Path marker = workDir.resolve(MARKER_FILE);
            Files.createDirectories(marker.getParent());
            Files.writeString(marker,
                    "patcherVersion=" + PATCHER_VERSION + "\nvariant=" + variant + "\nstyle=" + styleHint + "\nhunks=" + appliedHunks + "\n",
                    StandardCharsets.UTF_8);

            // 7. Zip output if requested
            if (outputIsZip) {
                Path absOut = output.toAbsolutePath().normalize();
                if (absOut.getParent() != null) {
                    Files.createDirectories(absOut.getParent());
                }
                packZip(workDir, absOut);
            }

            succeeded = true;

            // 8. Verification summary
            System.out.println("-----------------------------------------------------------------");
            System.out.println("Patch Summary:");
            System.out.println("  Variant detected     : " + variant + " (" + styleHint + ")");
            System.out.println("  Recipe hunks applied : " + appliedHunks
                    + (skippedOptional > 0 ? " (" + skippedOptional + " optional skipped)" : ""));
            System.out.println("  Files patched        : " + modifiedFiles.size() + " -> " + modifiedFiles);
            System.out.println("  HWRT shaders copied  : " + copiedShaders);
            System.out.println("  Wrappers generated   : " + wrappersGenerated);
            System.out.println("  Output written to    : " + output.toAbsolutePath().normalize());
            System.out.println("=================================================================");
        } finally {
            if (deleteWorkDir || !succeeded) {
                deleteDirectory(workDir);
            }
        }
    }

    private static String requireArg(String[] args, int index, String flag) {
        if (index >= args.length) {
            throw new PatchException("Missing value for " + flag);
        }
        return args[index];
    }

    private static int stageInput(Path input, Path workDir) throws IOException {
        if (Files.isRegularFile(input)) {
            if (!input.getFileName().toString().toLowerCase(Locale.ROOT).endsWith(".zip")) {
                throw new PatchException("Input file must be a .zip archive or a directory: " + input);
            }
            return extractZip(input, workDir);
        }
        if (Files.isDirectory(input)) {
            Path packRoot = resolveInputDirRoot(input);
            return copyDirectory(packRoot, workDir);
        }
        throw new PatchException("Unsupported input path: " + input);
    }

    private static Path resolveInputDirRoot(Path dir) throws IOException {
        if (Files.isDirectory(dir.resolve("shaders"))) {
            return dir;
        }
        try (Stream<Path> children = Files.list(dir)) {
            List<Path> candidates = children
                    .filter(Files::isDirectory)
                    .filter(p -> Files.isDirectory(p.resolve("shaders")))
                    .toList();
            if (candidates.size() == 1) {
                System.out.println("  [INFO] Auto-descended into pack subdirectory: " + candidates.getFirst().getFileName());
                return candidates.getFirst();
            }
        }
        return dir;
    }

    private static int extractZip(Path zipPath, Path destDir) throws IOException {
        try (ZipFile zip = new ZipFile(zipPath.toFile(), StandardCharsets.UTF_8)) {
            String stripPrefix = detectZipRootPrefix(zip);
            int count = 0;
            Enumeration<? extends ZipEntry> entries = zip.entries();
            while (entries.hasMoreElements()) {
                ZipEntry entry = entries.nextElement();
                String name = entry.getName().replace('\\', '/');
                if (!stripPrefix.isEmpty()) {
                    if (!name.startsWith(stripPrefix)) {
                        continue;
                    }
                    name = name.substring(stripPrefix.length());
                }
                while (name.startsWith("/")) {
                    name = name.substring(1);
                }
                if (name.isEmpty()) {
                    continue;
                }

                Path target = destDir.resolve(name).normalize();
                if (!target.startsWith(destDir.normalize())) {
                    throw new PatchException("Refusing unsafe zip entry path: " + entry.getName());
                }
                if (entry.isDirectory()) {
                    Files.createDirectories(target);
                } else {
                    if (target.getParent() != null) {
                        Files.createDirectories(target.getParent());
                    }
                    try (InputStream in = zip.getInputStream(entry)) {
                        Files.copy(in, target, StandardCopyOption.REPLACE_EXISTING);
                    }
                    count++;
                }
            }
            return count;
        }
    }

    private static String detectZipRootPrefix(ZipFile zip) {
        Enumeration<? extends ZipEntry> entries = zip.entries();
        boolean hasRootShaders = false;
        String nestedPrefix = null;
        while (entries.hasMoreElements()) {
            String name = entries.nextElement().getName().replace('\\', '/');
            if (name.equals("shaders/") || name.startsWith("shaders/")) {
                hasRootShaders = true;
                break;
            }
            int idx = name.indexOf("/shaders/");
            if (idx > 0 && name.indexOf('/') == idx) {
                String prefix = name.substring(0, idx + 1);
                if (nestedPrefix == null) {
                    nestedPrefix = prefix;
                } else if (!nestedPrefix.equals(prefix)) {
                    return "";
                }
            }
        }
        return hasRootShaders ? "" : (nestedPrefix != null ? nestedPrefix : "");
    }

    private static void validatePackRoot(Path workDir, Path originalInput) {
        Path shaders = workDir.resolve("shaders");
        if (!Files.isDirectory(shaders) || !Files.isRegularFile(shaders.resolve("shaders.properties"))) {
            throw new PatchException("Input does not look like a valid Iris shaderpack (missing shaders/shaders.properties): " + originalInput);
        }
    }

    private static String detectStyle(Path workDir) throws IOException {
        Path common = workDir.resolve("shaders/lib/common.glsl");
        if (!Files.isRegularFile(common)) {
            return "Unknown";
        }
        String src = Files.readString(common, StandardCharsets.UTF_8);
        if (src.contains("#define SHADER_STYLE 4")) {
            return "Unbound";
        }
        if (src.contains("#define SHADER_STYLE 1")) {
            return "Reimagined";
        }
        return "Custom";
    }

    private static int copyOriginalShaders(Path shadersDir, Path workDir, boolean strictShaders) throws IOException {
        Path hwrtSrc = shadersDir.resolve("lib/hwrt");
        if (!Files.isDirectory(hwrtSrc)) {
            String msg = "HWRT shader library directory not found at: " + hwrtSrc.toAbsolutePath().normalize();
            if (strictShaders) {
                throw new PatchException(msg);
            }
            System.out.println("  [WARN] " + msg + " - continuing without copying lib/hwrt/**");
            return 0;
        }
        Path hwrtDst = workDir.resolve("shaders/lib/hwrt");
        Files.createDirectories(hwrtDst);
        int copied = copyDirectory(hwrtSrc, hwrtDst);
        System.out.println("  [OK]   Copied " + copied + " original HWRT shader file(s) into shaders/lib/hwrt/");
        return copied;
    }

    private static List<Hunk> parseRecipe(Path recipePath) throws IOException {
        String recipeName = recipePath.getFileName().toString();
        String raw = Files.readString(recipePath, StandardCharsets.UTF_8);
        List<String> lines = splitLinesLF(raw);

        List<Hunk> hunks = new ArrayList<>();
        String currentFile = null;
        int i = 0;

        while (i < lines.size()) {
            String trimmed = lines.get(i).trim();
            int lineNo = i + 1;
            if (trimmed.isEmpty() || trimmed.startsWith("#")) {
                i++;
                continue;
            }
            if (trimmed.startsWith("FILE ")) {
                currentFile = trimmed.substring("FILE ".length()).trim().replace('\\', '/');
                if (currentFile.isEmpty()) {
                    throw new PatchException(recipeName + ":" + lineNo + " empty FILE path");
                }
                i++;
                continue;
            }

            Op op = switch (trimmed) {
                case "REPLACE_ONCE" -> Op.REPLACE_ONCE;
                case "INSERT_AFTER_ONCE" -> Op.INSERT_AFTER_ONCE;
                case "INSERT_BEFORE_ONCE" -> Op.INSERT_BEFORE_ONCE;
                case "OPTIONAL_REPLACE_ONCE" -> Op.OPTIONAL_REPLACE_ONCE;
                case "APPEND" -> Op.APPEND;
                default -> throw new PatchException(recipeName + ":" + lineNo + " unknown directive: " + trimmed);
            };

            if (currentFile == null) {
                throw new PatchException(recipeName + ":" + lineNo + " operation " + op + " appears before any FILE directive");
            }

            i++;
            String anchor = null;
            if (op != Op.APPEND) {
                i = skipBlankAndComments(lines, i);
                if (i >= lines.size() || !lines.get(i).trim().equals("<<<ANCHOR")) {
                    throw new PatchException(recipeName + ":" + lineNo + " expected <<<ANCHOR after " + op);
                }
                BlockResult anchorBlock = readBlock(lines, i + 1, "ANCHOR>>>", recipeName, lineNo);
                anchor = anchorBlock.text;
                i = anchorBlock.nextIndex;
                if (anchor.isEmpty()) {
                    throw new PatchException(recipeName + ":" + lineNo + " empty <<<ANCHOR block");
                }
            }

            i = skipBlankAndComments(lines, i);
            if (i >= lines.size() || !lines.get(i).trim().equals("<<<CONTENT")) {
                throw new PatchException(recipeName + ":" + lineNo + " expected <<<CONTENT for " + op);
            }
            BlockResult contentBlock = readBlock(lines, i + 1, "CONTENT>>>", recipeName, lineNo);
            String content = contentBlock.text;
            i = contentBlock.nextIndex;

            hunks.add(new Hunk(recipeName, lineNo, currentFile, op, anchor, content));
        }

        return hunks;
    }

    private record BlockResult(String text, int nextIndex) {}

    private static int skipBlankAndComments(List<String> lines, int idx) {
        while (idx < lines.size()) {
            String t = lines.get(idx).trim();
            if (t.isEmpty() || t.startsWith("#")) {
                idx++;
            } else {
                break;
            }
        }
        return idx;
    }

    private static BlockResult readBlock(List<String> lines, int startIdx, String endMarker, String recipeName, int startLine) {
        StringBuilder sb = new StringBuilder();
        for (int i = startIdx; i < lines.size(); i++) {
            String line = lines.get(i);
            if (line.trim().equals(endMarker)) {
                return new BlockResult(sb.toString(), i + 1);
            }
            if (!sb.isEmpty()) {
                sb.append('\n');
            }
            sb.append(line);
        }
        throw new PatchException(recipeName + ":" + startLine + " unterminated block, expected " + endMarker);
    }

    private static boolean applyHunk(Path workDir, Hunk hunk) throws IOException {
        Path target = workDir.resolve(hunk.targetRelativePath).normalize();
        if (!target.startsWith(workDir.normalize())) {
            throw new PatchException(hunk.recipeName + ":" + hunk.lineNumber + " illegal target path: " + hunk.targetRelativePath);
        }
        if (!Files.isRegularFile(target)) {
            throw new PatchException(hunk.recipeName + ":" + hunk.lineNumber + " target file not found: " + hunk.targetRelativePath);
        }

        String raw = Files.readString(target, StandardCharsets.UTF_8);
        boolean useCrlf = raw.contains("\r\n");
        String text = raw.replace("\r\n", "\n").replace("\r", "\n");

        String updated;
        if (hunk.op == Op.APPEND) {
            if (!text.isEmpty() && !text.endsWith("\n")) {
                text += "\n";
            }
            updated = text + hunk.content + "\n";
            writeWithLineEndings(target, updated, useCrlf);
            System.out.println("  [OK]   " + hunk.recipeName + ":" + hunk.lineNumber + " APPEND -> " + hunk.targetRelativePath);
            return true;
        }

        int matches = countOccurrences(text, hunk.anchor);
        if (hunk.op == Op.OPTIONAL_REPLACE_ONCE) {
            if (matches == 0) {
                System.out.println("  [SKIP] " + hunk.recipeName + ":" + hunk.lineNumber + " OPTIONAL_REPLACE_ONCE (0 matches) -> " + hunk.targetRelativePath);
                return false;
            }
            if (matches > 1) {
                throw new PatchException(formatMatchFailure(hunk, matches));
            }
        } else if (matches != 1) {
            throw new PatchException(formatMatchFailure(hunk, matches));
        }

        int pos = text.indexOf(hunk.anchor);
        int endPos = pos + hunk.anchor.length();
        updated = switch (hunk.op) {
            case REPLACE_ONCE, OPTIONAL_REPLACE_ONCE ->
                    text.substring(0, pos) + hunk.content + text.substring(endPos);
            case INSERT_AFTER_ONCE ->
                    text.substring(0, endPos) + "\n" + hunk.content + text.substring(endPos);
            case INSERT_BEFORE_ONCE ->
                    text.substring(0, pos) + hunk.content + "\n" + text.substring(pos);
            case APPEND -> throw new AssertionError();
        };

        writeWithLineEndings(target, updated, useCrlf);
        System.out.println("  [OK]   " + hunk.recipeName + ":" + hunk.lineNumber + " " + hunk.op + " -> " + hunk.targetRelativePath);
        return true;
    }

    private static String formatMatchFailure(Hunk hunk, int matches) {
        return hunk.recipeName + ":" + hunk.lineNumber + " " + hunk.op + " failed on '"
                + hunk.targetRelativePath + "': expected 1 match, found " + matches
                + "\n  Anchor:\n    " + hunk.anchor.replace("\n", "\n    ");
    }

    private static int countOccurrences(String haystack, String needle) {
        int count = 0;
        int idx = 0;
        while ((idx = haystack.indexOf(needle, idx)) != -1) {
            count++;
            idx += 1;
        }
        return count;
    }

    private static void writeWithLineEndings(Path file, String lfText, boolean useCrlf) throws IOException {
        String out = useCrlf ? lfText.replace("\n", "\r\n") : lfText;
        Files.writeString(file, out, StandardCharsets.UTF_8);
    }

    private static int generateWrappers(Path workDir) throws IOException {
        Path shadersRoot = workDir.resolve("shaders");

        // Ordered map: relative dir under shaders/ -> dimension macro
        Map<String, String> targetDims = new LinkedHashMap<>();
        targetDims.put("", "OVERWORLD");
        targetDims.put("world0", "OVERWORLD");
        targetDims.put("world-1", "NETHER");
        targetDims.put("world1", "END");

        // Also cover any extra dimension folders present (e.g. EP's world_space, world_planet, world_cave_void, world_no_clouds)
        try (Stream<Path> entries = Files.list(shadersRoot)) {
            entries.filter(Files::isDirectory)
                    .map(p -> p.getFileName().toString())
                    .filter(name -> name.startsWith("world") && !targetDims.containsKey(name))
                    .sorted()
                    .forEach(name -> targetDims.put(name, "OVERWORLD"));
        }

        int generated = 0;
        for (Map.Entry<String, String> entry : targetDims.entrySet()) {
            String relDir = entry.getKey();
            String dimMacro = entry.getValue();
            Path dir = relDir.isEmpty() ? shadersRoot : shadersRoot.resolve(relDir);
            String includePrefix = relDir.isEmpty() ? "" : "../";
            Files.createDirectories(dir);

            // Ray tracing entry points (ray0 / ray1)
            for (RayWrapper rw : RAY_WRAPPERS) {
                boolean includeHasVersion = includedFileHasVersion(shadersRoot, rw.includePath);
                StringBuilder sb = new StringBuilder();
                if (!includeHasVersion) {
                    sb.append("#version 460 core\n");
                }
                sb.append("#extension GL_GOOGLE_include_directive : enable\n");
                sb.append("#extension GL_EXT_ray_tracing : require\n");
                sb.append("#extension GL_EXT_nonuniform_qualifier : require\n");
                if (rw.needsBdaExtensions) {
                    sb.append("#extension GL_EXT_buffer_reference : require\n");
                    sb.append("#extension GL_EXT_shader_explicit_arithmetic_types_int64 : require\n");
                }
                sb.append("\n#define ").append(dimMacro).append("\n");
                sb.append("#include \"").append(includePrefix).append(rw.includePath).append("\"\n");
                Files.writeString(dir.resolve(rw.fileName), sb.toString(), StandardCharsets.UTF_8);
                generated++;
            }

            // Fused 6-pass À-Trous compute denoiser entry points (deferred.csh..deferred_c.csh + deferred1_a/b.csh)
            boolean atrousHasVersion = includedFileHasVersion(shadersRoot, ATROUS_INCLUDE);
            for (AtrousPass pass : ATROUS_PASSES) {
                StringBuilder sb = new StringBuilder();
                if (!atrousHasVersion) {
                    sb.append("#version 460 core\n");
                }
                sb.append("#extension GL_GOOGLE_include_directive : enable\n\n");
                sb.append("#define COMPUTE_SHADER\n");
                sb.append("#define ").append(dimMacro).append("\n");
                sb.append("#define HWRT_ATROUS_PASS      ").append(pass.passIndex).append("\n");
                sb.append("#define HWRT_ATROUS_TARGET    ").append(pass.target).append("\n");
                sb.append("#define HWRT_ATROUS_DIR       ").append(pass.dir).append("\n");
                sb.append("#define HWRT_ATROUS_STEP      ").append(pass.step).append("\n");
                sb.append("#define HWRT_ATROUS_MIN_LEVEL ").append(pass.minLevel).append("\n\n");
                sb.append("#include \"").append(includePrefix).append(ATROUS_INCLUDE).append("\"\n");
                Files.writeString(dir.resolve(pass.fileName), sb.toString(), StandardCharsets.UTF_8);
                generated++;
            }
        }

        System.out.println("  [OK]   Generated " + generated + " dimension entry-point wrappers across "
                + targetDims.size() + " target dirs (" + String.join(", ", targetDims.keySet().stream()
                .map(k -> k.isEmpty() ? "<root>" : k).toList()) + ")");
        return generated;
    }

    private static boolean includedFileHasVersion(Path shadersRoot, String includePath) throws IOException {
        String rel = includePath.startsWith("/") ? includePath.substring(1) : includePath;
        Path p = shadersRoot.resolve(rel);
        if (!Files.isRegularFile(p)) {
            return false;
        }
        String src = Files.readString(p, StandardCharsets.UTF_8);
        for (String line : splitLinesLF(src)) {
            String t = line.trim();
            if (t.startsWith("#version ") || t.startsWith("#version\t")) {
                return true;
            }
        }
        return false;
    }

    private static List<String> splitLinesLF(String raw) {
        String normalized = raw.replace("\r\n", "\n").replace("\r", "\n");
        String[] arr = normalized.split("\n", -1);
        List<String> list = new ArrayList<>(arr.length);
        for (String s : arr) {
            list.add(s);
        }
        return list;
    }

    private static int copyDirectory(Path src, Path dst) throws IOException {
        final int[] count = {0};
        Files.walkFileTree(src, new SimpleFileVisitor<>() {
            @Override
            public FileVisitResult preVisitDirectory(Path dir, BasicFileAttributes attrs) throws IOException {
                Path targetDir = dst.resolve(src.relativize(dir));
                Files.createDirectories(targetDir);
                return FileVisitResult.CONTINUE;
            }

            @Override
            public FileVisitResult visitFile(Path file, BasicFileAttributes attrs) throws IOException {
                Path targetFile = dst.resolve(src.relativize(file));
                if (targetFile.getParent() != null) {
                    Files.createDirectories(targetFile.getParent());
                }
                Files.copy(file, targetFile, StandardCopyOption.REPLACE_EXISTING);
                count[0]++;
                return FileVisitResult.CONTINUE;
            }
        });
        return count[0];
    }

    private static void deleteDirectory(Path dir) throws IOException {
        if (!Files.exists(dir)) {
            return;
        }
        try (Stream<Path> walk = Files.walk(dir)) {
            walk.sorted(Comparator.reverseOrder()).forEach(p -> {
                try {
                    Files.deleteIfExists(p);
                } catch (IOException e) {
                    throw new RuntimeException("Failed to delete " + p + ": " + e.getMessage(), e);
                }
            });
        }
    }

    private static void packZip(Path sourceDir, Path zipOut) throws IOException {
        try (OutputStream fos = Files.newOutputStream(zipOut);
             ZipOutputStream zos = new ZipOutputStream(fos, StandardCharsets.UTF_8)) {
            List<Path> files;
            try (Stream<Path> walk = Files.walk(sourceDir)) {
                files = walk.filter(Files::isRegularFile).sorted().toList();
            }
            for (Path file : files) {
                String entryName = sourceDir.relativize(file).toString().replace('\\', '/');
                zos.putNextEntry(new ZipEntry(entryName));
                Files.copy(file, zos);
                zos.closeEntry();
            }
        }
    }

    public static final class PatchException extends RuntimeException {
        private static final long serialVersionUID = 1L;

        public PatchException(String message) {
            super(message);
        }
    }
}
