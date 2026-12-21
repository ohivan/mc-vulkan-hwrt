#ifndef HWRT_LIGHT_BVH_GLSL
#define HWRT_LIGHT_BVH_GLSL

#include "hwrt_common.glsl"

// ============================================================================
// Vulkanite VltLightBvh 64-bit BDA Importance Sampler & Reverse Lookup
// Requires: GL_EXT_buffer_reference, GL_EXT_shader_explicit_arithmetic_types_int64,
//           HWRT_STAGE_RT, and HWRT_USE_LIGHT_BVH.
// ============================================================================

#if defined(HWRT_STAGE_RT) && defined(HWRT_USE_LIGHT_BVH)

struct HwrtBvhNode {
    vec4 minPower;
    vec3 maxCorner;
    uvec4 link;
};

struct HwrtLightSample {
    vec3 position;
    vec3 normal;
    vec3 radiance;
    float area;
    float power;
    float discretePdf;
    uint geomSlot;
    uint quadIdx;
    vec2 quadUV;
};

uint hwrtLightBvhCount() {
    return vltLightBvh.header.w;
}

HwrtBvhNode hwrtLoadTopNode(uint index) {
    uint offset = index * 3u;
    return HwrtBvhNode(
        uintBitsToFloat(vltLightBvh.records[offset]),
        uintBitsToFloat(vltLightBvh.records[offset + 1u].xyz),
        vltLightBvh.records[offset + 2u]
    );
}

HwrtBvhNode hwrtLoadLocalNode(VltLightSection section, uint index) {
    uint offset = index * 3u;
    return HwrtBvhNode(
        uintBitsToFloat(section.records[offset]),
        uintBitsToFloat(section.records[offset + 1u].xyz),
        section.records[offset + 2u]
    );
}

VltLightSection hwrtSectionFromTop(HwrtBvhNode topNode) {
    uint64_t addr = uint64_t(topNode.link.x) | (uint64_t(topNode.link.y) << 32u);
    return VltLightSection(addr);
}

uint hwrtEmitterRecordOffset(VltLightSection section, uint emitterIndex) {
    return (section.header.x >> 2u) - 2u + 3u * emitterIndex;
}

uvec4 hwrtEmitterInfo(VltLightSection section, uint emitterIndex) {
    return section.records[hwrtEmitterRecordOffset(section, emitterIndex) + 2u];
}

void hwrtReadEmitterQuadVerts(VltLightSection section, uint emitterIndex,
                              out vec3 a, out vec3 b, out vec3 c, out vec3 d) {
    uint offset = hwrtEmitterRecordOffset(section, emitterIndex);
    uvec4 ab = section.records[offset];
    uvec4 cd = section.records[offset + 1u];
    a = vec3(unpackHalf2x16(ab.x), unpackHalf2x16(ab.y).x);
    b = vec3(unpackHalf2x16(ab.z), unpackHalf2x16(ab.w).x);
    c = vec3(unpackHalf2x16(cd.x), unpackHalf2x16(cd.y).x);
    d = vec3(unpackHalf2x16(cd.z), unpackHalf2x16(cd.w).x);
}

// Deterministic area-uniform quad point mapping from quadUV in [0, 1)^2.
bool hwrtEvaluateQuadPoint(vec3 a, vec3 b, vec3 c, vec3 d, vec2 quadUV,
                           out vec3 localPos, out vec3 unitNormal, out float totalArea) {
    vec3 n0 = cross(b - a, c - a);
    vec3 n1 = cross(c - a, d - a);
    float area0 = 0.5 * length(n0);
    float area1 = 0.5 * length(n1);
    totalArea = area0 + area1;
    if (!(totalArea > 1e-8) || !hwrtIsFinite(totalArea)) {
        localPos = a;
        unitNormal = vec3(0.0, 1.0, 0.0);
        totalArea = 0.0;
        return false;
    }

    float pick = clamp(quadUV.x, 0.0, 0.999999) * totalArea;
    bool useSecond = (area0 <= 1e-8) || (area1 > 1e-8 && pick >= area0);
    float uTri = useSecond ? ((pick - area0) / max(area1, 1e-8)) : (pick / max(area0, 1e-8));
    float s = sqrt(clamp(uTri, 0.0, 1.0));
    float t = clamp(quadUV.y, 0.0, 1.0);

    vec3 p1 = useSecond ? c : b;
    vec3 p2 = useSecond ? d : c;
    localPos = mix(a, mix(p1, p2, t), s);
    unitNormal = hwrtSafeNormalize(useSecond ? n1 : n0, vec3(0.0, 1.0, 0.0));
    return true;
}

// Orientation + distance importance heuristic for BVH node selection.
float hwrtNodeImportance(HwrtBvhNode node, vec3 point, vec3 normal) {
    float pwr = max(node.minPower.w, 0.0);
    if (pwr <= 0.0) return 0.0;

    vec3 closest = clamp(point, node.minPower.xyz, node.maxCorner);
    vec3 delta = closest - point;
    float distSq = dot(delta, delta);

    // Furthest AABB corner along receiver normal checks hemisphere visibility.
    vec3 bestCorner = mix(node.minPower.xyz, node.maxCorner, greaterThanEqual(normal, vec3(0.0)));
    float hemiProj = dot(bestCorner - point, normal);
    float orientWeight = (hemiProj > -0.05) ? 1.0 : 0.0025;

    return (pwr * orientWeight) / (0.5 + distSq);
}

uint hwrtStepBranch(uvec2 children, vec2 weights, inout float xi, inout float prob) {
    float sum = weights.x + weights.y;
    float pLeft = (sum > 1e-12) ? clamp(weights.x / sum, 1e-5, 1.0 - 1e-5) : 0.5;
    bool chooseLeft = (xi < pLeft);
    float chosenP = chooseLeft ? pLeft : (1.0 - pLeft);
    xi = clamp((chooseLeft ? xi : (xi - pLeft)) / max(chosenP, 1e-6), 0.0, 0.99999994);
    prob *= chosenP;
    return chooseLeft ? children.x : children.y;
}

// Stochastic top-down importance sampling of Vulkanite's 2-level Light BVH.
bool hwrtSampleLightBvh(vec3 worldPos, vec3 worldNormal, vec3 xi, out HwrtLightSample outSample) {
    outSample.discretePdf = 0.0;
    outSample.area = 0.0;
    outSample.power = 0.0;
    outSample.radiance = vec3(0.0);

    if (hwrtLightBvhCount() == 0u) return false;

    float uTree = clamp(xi.x, 0.0, 0.99999994);
    float prob = 1.0;

    // Level 1: Top-level section BVH traversal.
    HwrtBvhNode node = hwrtLoadTopNode(0u);
    int guard = 0;
    while (node.link.w == 0u && guard < 64) {
        HwrtBvhNode leftNode = hwrtLoadTopNode(node.link.x);
        HwrtBvhNode rightNode = hwrtLoadTopNode(node.link.y);
        vec2 w = vec2(
            hwrtNodeImportance(leftNode, worldPos, worldNormal),
            hwrtNodeImportance(rightNode, worldPos, worldNormal)
        );
        uint nextIdx = hwrtStepBranch(node.link.xy, w, uTree, prob);
        node = (nextIdx == node.link.x) ? leftNode : rightNode;
        guard++;
    }
    if (node.link.w == 0u) return false;

    // Level 2: Section-local emitter BVH traversal.
    VltLightSection section = hwrtSectionFromTop(node);
    vec3 localPos = worldPos - section.origin.xyz;
    node = hwrtLoadLocalNode(section, 0u);
    guard = 0;
    while (node.link.w == 0u && guard < 64) {
        HwrtBvhNode leftNode = hwrtLoadLocalNode(section, node.link.x);
        HwrtBvhNode rightNode = hwrtLoadLocalNode(section, node.link.y);
        vec2 w = vec2(
            hwrtNodeImportance(leftNode, localPos, worldNormal),
            hwrtNodeImportance(rightNode, localPos, worldNormal)
        );
        uint nextIdx = hwrtStepBranch(node.link.xy, w, uTree, prob);
        node = (nextIdx == node.link.x) ? leftNode : rightNode;
        guard++;
    }
    if (node.link.w == 0u || node.link.y == 0u) return false;

    // Select emitter from leaf proportional to emitter power.
    uint emitterIdx = node.link.x;
    uint leafCount = min(node.link.y, 16u);
    uvec4 info = hwrtEmitterInfo(section, emitterIdx);
    float emitterWeight = max(uintBitsToFloat(info.w), 0.0);
    float leafPower = max(node.minPower.w, 1e-8);
    float target = uTree * leafPower;

    for (uint i = 1u; i < leafCount && target >= emitterWeight; i++) {
        target -= emitterWeight;
        emitterIdx++;
        info = hwrtEmitterInfo(section, emitterIdx);
        emitterWeight = max(uintBitsToFloat(info.w), 0.0);
    }

    if (!(emitterWeight > 0.0)) return false;
    prob *= (emitterWeight / leafPower);
    if (!(prob > 1e-10) || !hwrtIsFinite(prob)) return false;

    vec3 a, b, c, d;
    hwrtReadEmitterQuadVerts(section, emitterIdx, a, b, c, d);

    vec2 quadUV = clamp(xi.yz, vec2(0.0), vec2(0.999999));
    vec3 localPt, unitNorm;
    float quadArea;
    if (!hwrtEvaluateQuadPoint(a, b, c, d, quadUV, localPt, unitNorm, quadArea)) {
        return false;
    }

    uint geomSlot = info.x;
    uint quadIdx = info.y;

    // Sample approximate UV for emitter texture evaluation.
    HwrtVertex v0 = HWRT_QUAD_VTX(geomSlot, quadIdx, 0u);
    vec2 midUv = hwrtDecodeUV(v0.lightAndMidUV.y);

    outSample.position = section.origin.xyz + localPt;
    outSample.normal = unitNorm;
    outSample.area = quadArea;
    outSample.power = emitterWeight;
    outSample.discretePdf = prob;
    outSample.geomSlot = geomSlot;
    outSample.quadIdx = quadIdx;
    outSample.quadUV = quadUV;
    outSample.radiance = hwrtEvaluateEmitterRadiance(geomSlot, quadIdx, midUv, emitterWeight, quadArea);
    return any(greaterThan(outSample.radiance, vec3(1e-5)));
}

// Fast O(log N) binary lookup in VltQuadLookup for (geomSlot, quadIdx).
bool hwrtFindEmitterInBvh(uint geomSlot, uint quadIdx,
                          out VltLightSection section, out uint emitterIdx, out float emitterPower) {
    emitterIdx = 0u;
    emitterPower = 0.0;
    if (hwrtLightBvhCount() == 0u || geomSlot >= vltLightBvh.header.z) return false;

    uint lookupStart = (vltLightBvh.header.y >> 2u) - 1u;
    uvec3 range = vltLightBvh.records[lookupStart + geomSlot].xyz;
    if (range.z == 0u) return false;

    HwrtBvhNode topNode = hwrtLoadTopNode(range.x);
    section = hwrtSectionFromTop(topNode);
    VltQuadLookup lookup = VltQuadLookup(uint64_t(section) + uint64_t(section.header.y) * 4ul);

    uint lo = range.y;
    uint hi = lo + range.z;
    uint limit = hi;
    while (lo < hi) {
        uint mid = lo + ((hi - lo) >> 1u);
        if (lookup.entries[mid].x < quadIdx) {
            lo = mid + 1u;
        } else {
            hi = mid;
        }
    }
    if (lo == limit || lookup.entries[lo].x != quadIdx) return false;

    emitterIdx = lookup.entries[lo].y;
    uvec4 info = hwrtEmitterInfo(section, emitterIdx);
    emitterPower = max(uintBitsToFloat(info.w), 0.0);
    return emitterPower > 0.0;
}

// Lightweight emitter power + quad area query for GI/reflection surface hits.
float hwrtLookupEmitterPower(uint geomSlot, uint quadIdx, out float quadArea) {
    quadArea = 1.0;
    VltLightSection section;
    uint emitterIdx;
    float emitterPower;
    if (!hwrtFindEmitterInBvh(geomSlot, quadIdx, section, emitterIdx, emitterPower)) {
        return 0.0;
    }
    vec3 a, b, c, d;
    hwrtReadEmitterQuadVerts(section, emitterIdx, a, b, c, d);
    quadArea = max(0.5 * (length(cross(b - a, c - a)) + length(cross(c - a, d - a))), 0.01);
    return emitterPower;
}

// Reconstruct exact world-space light sample from a stored 32B ReSTIR reservoir.
// Automatically returns false if the block was broken or chunk unloaded.
bool hwrtReconstructLightSample(uint geomSlot, uint quadIdx, vec2 quadUV,
                                out vec3 lightPos, out vec3 lightNormal,
                                out vec3 lightRadiance, out float quadArea,
                                out float emitterPower) {
    lightPos = vec3(0.0);
    lightNormal = vec3(0.0, 1.0, 0.0);
    lightRadiance = vec3(0.0);
    quadArea = 0.0;
    emitterPower = 0.0;

    VltLightSection section;
    uint emitterIdx;
    if (!hwrtFindEmitterInBvh(geomSlot, quadIdx, section, emitterIdx, emitterPower)) {
        return false;
    }

    vec3 a, b, c, d;
    hwrtReadEmitterQuadVerts(section, emitterIdx, a, b, c, d);

    vec3 localPt;
    if (!hwrtEvaluateQuadPoint(a, b, c, d, quadUV, localPt, lightNormal, quadArea)) {
        return false;
    }

    lightPos = section.origin.xyz + localPt;
    HwrtVertex v0 = HWRT_QUAD_VTX(geomSlot, quadIdx, 0u);
    vec2 midUv = hwrtDecodeUV(v0.lightAndMidUV.y);
    lightRadiance = hwrtEvaluateEmitterRadiance(geomSlot, quadIdx, midUv, emitterPower, quadArea);
    return any(greaterThan(lightRadiance, vec3(1e-5)));
}

#endif // HWRT_STAGE_RT && HWRT_USE_LIGHT_BVH

#endif // HWRT_LIGHT_BVH_GLSL
