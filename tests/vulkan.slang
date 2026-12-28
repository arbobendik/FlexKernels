import pathtracer;

// The test's tensor binding: none, white, at the tests' default side
export public uint fkBlueNoise(uint x, uint y, uint t) { return NOISE_UNBOUND; }
export public uint fkBlueNoiseSize() { return 512u; }
export public bool fkRoughGlassUsed() { return true; }
export public bool fkRoughDiffuseUsed() { return true; }
export public bool fkReliefUsed() { return true; }
export public bool fkThinUsed() { return true; }
export public bool fkSheenUsed() { return true; }
export public bool fkVelvetUsed() { return true; }
export public bool fkAnisotropyUsed() { return true; }
export public bool fkTranslucencyUsed() { return true; }
export public bool fkCoatUsed() { return true; }
export public bool fkCoatLeansUsed() { return true; }
export public bool fkMixedMetalUsed() { return true; }
export public bool fkCoatTintUsed() { return true; }
// Nor any closures: no surface of the test's has two or more
export public Material fkClosureMaterial(uint offset, uint k) { Material material = {}; return material; }
export public float fkClosureWeight(uint offset, uint k) { return 0.0f; }

RWStructuredBuffer<Reservoir> reservoirs;
#ifdef FK_RESTIR
RWStructuredBuffer<uint> queue;
#endif

#ifdef FK_RESTIR
struct TestScene : IScene {
    Hit traverseInstanceBVH(Ray ray, bool consider_point_lights, float max_len, bool surface, Hit left, bool viewed,
        uint kind, float gone) {
        return Hit(ray.origin.xy, ray.unit_direction.x > 0.0f ? 0u : UINT_MAX, uint(consider_point_lights) + uint(surface) + left.triangle_index + uint(viewed), 0u, max_len * 0.5f + gone);
    }
    float3 shadowTransmittance(Ray ray, float l) { return float3(l > ray.origin.x ? 0.0f : 1.0f, 1.0f, 0.5f); }
    float3 shadowTransmittanceIn(Ray ray, float l, float3 extinction, uint2 filling, uint random_state, uint depth, uint lobe, bool surface, float length, float width, Hit left, Hit light) {
        return shadowTransmittance(ray, l) * exp(- extinction * l * length)
            * float(filling.x + random_state + depth + lobe + uint(surface)) * width;
    }
    Surface surfaceAt(Hit hit, float3 origin, uint init_random_state) {
        return Surface(normalize(origin), float3(0.0f, 0.0f, 1.0f), 1e-4f, Material(origin, float3(hit.uv, 0.0f), 0.5f,
            0.0f, hit.distance, 1.5f, origin), hit.is_point_light != 0u, init_random_state + 1u);
    }
    float4 hairRecord(uint index) { return float4(float(index % 7u) + 2.0f, 8.0f, 16.0f, 0.5f); }
    float4 hairTexel(uint image, float2 uv) { return float4(uv, float(image), 1.0f); }
    Surface lightSurfaceAt(Hit hit, float3 point, uint init_random_state, float3 dir, uint depth, float length) {
        return surfaceAt(hit, point + dir * length, init_random_state + depth);
    }
    float3 lightEmission(uint light, float2 uv, bool back) { return float3(uv, back ? 1.0f : 0.0f); }
    Surface surfaceAtPath(Hit hit, float3 origin, uint init_random_state, float width, uint depth, uint lobe,
        float3 dir, float2 raster) {
        return surfaceAt(hit, origin + width + dir, init_random_state + depth * 4u + lobe);
    }
    float majorant(uint filling) { return float(filling) * 0.5f; }
    bool varyingUsed() { return true; }
    bool overlapUsed() { return true; }
    bool hairUsed() { return true; }
    bool lampsUsed() { return true; }
    bool cameraMediaUsed() { return true; }
    bool mediaUsed() { return true; }
    bool dispersionUsed() { return true; }
    bool fogSkyUsed() { return true; }
    bool shadowlessUsed() { return true; }
    uint passingKind(Hit light) { return light.instance_index == UINT_MAX ? 36u : 30u; }
    uint shadowless(Hit hit, Hit light) { return hit.instance_index == light.instance_index ? 16u : 15u; }
    bool shadowFirst() { return true; }
    bool worldReadsPath() { return false; }
    bool passesSeen() { return false; }
    float4 sceneSphere() { return float4(0.0f, 0.0f, 0.0f, 10.0f); }
    bool veiledUsed() { return true; }
    uint lightHidden(Hit light) { return light.instance_index & 7u; }
    float3 veilTransmittance(Ray ray, float l, uint kind, uint lobe, uint depth, Hit light, uint random_state) {
        return shadowTransmittance(ray, l) * float(kind + lobe + depth + random_state);
    }
    bool insideVeiled(Ray ray, uint kind) { return ray.origin.x > float(kind); }
    float3 lobeTransmittance(Ray ray, float3 extinction, uint2 filling, uint random_state, uint depth, uint lobe,
        uint sampled, uint kind, bool surface, float length, float width) {
        return shadowTransmittanceIn(ray, POW32, extinction, filling, random_state, depth, lobe + sampled + kind, surface, length,
            width, Hit(float2(0.0f), 0xFFFFFFFFu, 0u, 0u, 0.0f), Hit(float2(0.0f), 0xFFFFFFFFu, 0u, 0u, 0.0f));
    }
    bool shadowsApart() { return false; }
    bool flagsEscapes() { return true; }
    bool reliefUsed() { return true; }
    bool passUsed() { return true; }
    void viewedLight(uint item, float3 light) {}
    bool clears(float share) { return false; }
    bool manifoldUsed() { return false; }
    bool aimUsed() { return true; }
    float aimShare() { return 0.25f; }
    float4 aim(float3 origin) { return float4(0.0f, 0.0f, 1.0f, 0.01f); }
    bool subsurfaceUsed() { return false; }
    Surface manifoldSurfaceAt(Hit hit, float3 origin, uint init_random_state, float3 dir, float length) {
        return surfaceAt(hit, origin, init_random_state);
    }
    float3x3 worldNormals(uint instance_index, uint triangle_index) {
        return float3x3(float3(0.0f, 0.0f, 1.0f), float3(0.0f, 0.0f, 1.0f), float3(0.0f, 0.0f, 1.0f));
    }
    bool manifoldNormalUsed() { return false; }
    float4x4 manifoldNormal(Hit hit, float length) { return float4x4(0.0f); }
    bool isManifoldCaster(Hit hit) { return hit.instance_index == 0u; }
    uint manifoldMaterial(Hit hit) { return hit.triangle_index; }
    Hit sampleManifoldCaster(float3 origin, float3 axis, float3 u) { return Hit(u.yz, 0u, 0u, 0u, 0.0f); }
    float3 manifoldCallable(ManifoldVertex v, uint seed, float3 throughput, float3 spectral_weight) {
        return manifoldSample(this, v, seed, throughput, spectral_weight);
    }
    bool manifoldRefound(ManifoldTrail trail, float3 light, Hit lit, uint seed) {
        return manifoldAgain(this, trail, light, lit, seed);
    }
    float3 manifoldSegment(Ray ray, float l, inout float3 extinction, inout uint2 filling, uint random_state,
        uint depth, uint lobe, bool surface, float length, float width, Hit left, Hit light) {
        return shadowTransmittanceIn(ray, l, extinction, filling, random_state, depth, lobe, surface, length, width,
            left, light);
    }
    Medium outsideMedium(Hit hit) { return Medium(float3(0.125f), float3(0.25f), 0.0f); }
    uint outsideFills(Hit hit) { return 0xFFFFFFFFu; }
    uint insideAlone(Hit hit, uint fills, uint held) { return fills; }
    uint outsideAlone(Hit hit, uint held) { return 0xFFFFFFFFu; }
    Medium cameraMedium(float3 direction, float distance, out uint2 filling) {
        filling = uint2(7u, 0xFFFFFFFFu);
        return Medium(float3(0.25f) * direction, float3(0.5f * distance), 0.5f);
    }
    Medium mediumAt(uint filling, float3 p, float3 dir, MediumRay ray, out float3 glow) {
        glow = p + float3(float(ray.depth + ray.lobe + uint(ray.camera)));
        return Medium(dir, float3(float(filling)), float(ray.depth) * 0.1f);
    }
    Medium mediumMet(uint filling, float3 p, float3 dir, MediumRay ray, float bound, float u, out float3 glow) {
        return mediumAt(filling, p, dir, ray, glow);
    }
    void scattered(float3 scatter, float3 extinction) {}
    float4 majorantCells(uint filling, float3 p) { return float4(p, 0.0f); }
    float majorantCell(uint filling, uint cell) { return float(filling + cell); }
    float3 hitPosition(Hit hit) { return float3(hit.uv, hit.distance); }
    float3x3 worldTriangle(uint instance_index, uint triangle_index) {
        return float3x3(float3(float(instance_index)), float3(1.0f, 0.0f, 0.0f), float3(0.0f, float(triangle_index), 1.0f));
    }
    LightBounds lightBounds(uint n) { return LightBounds(float3(-1.0f), float3(float(n)), float3(0.0f, 0.0f, 1.0f), 1.0f, 0.5f); }
    uint4 lightNode(uint n) { return uint4(n == 0u ? 0u : n, n, 0u, 0u); }
    uint lightSecond(uint n) { return 2u; }
    uint lightSlot(Hit hit) { return hit.triangle_index; }
    uint4 lightTrail(uint j) { return uint4(j, 0u, 1u + j % 2u, 0u); }
    bool slotLeaf(uint n, uint j, uint4 trail_texel) { return n == trail_texel.z; }
    Light light(uint index) { return Light(float3(float(index)), 0.0f, float3(1.0f), 1.0f, 0.1f); }
    uint triangleOffset(uint instance_index) { return instance_index; }
    float3 calculatePointLightContrib(uint index, float3 dir, uint depth, uint lobe, float length, float3 point) {
        return float3(float(index));
    }
    float3 env_map_sample(float3 dir, uint depth, uint lobe) { return abs(dir) * float(depth + (lobe & ~LOBE_ESCAPE)); }
    bool zUp() { return true; }
    bool twoSided() { return true; }
    float4 environmentCdf(uint2 cell) { return float4(float(cell.x + 1u) / 5.0f, 0.25f, 0.0f, 0.0f); }
    uint2 environmentCdfSize() { return uint2(5u, 4u); }
    uint2 environmentMapSize() { return uint2(4u, 4u); }
    float3 ambient() { return float3(0.1f); }
    uint maxBounces() { return 4u; }
    uint bounceLimits() { return 0x1F7DF7C2u; }
    uint2 renderSize() { return uint2(64u, 48u); }
    uint frame() { return 7u; }
    int4 pairing(int2 texel, uint t) { return int4(texel.yx - int2(int(t)), 0, 0); }
    uint4 reservoirPrevious(int2 q, uint layer) { return uint4(uint(q.x), layer, 0u, asuint(float(q.y))); }
    Domain previousDomain(int2 q) { return Domain(float3(0.0f), float3(float2(q), 1.0f), Hit(float2(0.5f), uint(q.x), uint(q.y), 0u, 1.0f)); }
    Domain previousDomain(int2 q, uint seed) { Domain dom = previousDomain(q); dom.x0 = float3(float(seed)); return dom; }
    uint restirNeighbours() { return 3u; }
    Reservoir loadReservoirPrevious(int2 q) { return reservoirs[uint(q.x)]; }
    Reservoir loadReservoirInitial(int2 p) { return reservoirs[uint(p.y)]; }
    Reservoir loadReservoirTemporal(int2 p) { return reservoirs[uint(p.x + p.y)]; }
    bool storedDomainInitial(int2 p, uint seed, out Domain dom) { dom = previousDomain(p, seed); return p.x > 0; }
    bool storedDomainTemporal(int2 p, uint seed, out Domain dom) { dom = previousDomain(p.yx, seed); return p.y > 0; }
    bool sceneUnchanged() { return true; }
    bool previousScenes() { return false; }
    bool reservoirsKept() { return true; }
    Domain centerDomain(int2 p, bool previous) { return previousDomain(p + int(previous), 0u); }
    void storeTemporalNeighbor(int2 p, int2 q) { queue[uint(p.x)] = uint(q.y); }
    int2 loadTemporalNeighbor(int2 p) { return int2(p.y, int(queue[uint(p.x)])); }
    bool temporalQueued() { return true; }
    Shift shiftPrevious(Domain dom, Reservoir r) { return Shift(dom.x1 * r.w, r.c); }
    Shift walkCallable(Domain dom, Reservoir r, bool replay, float scale, inout Selection sel) {
        sel.w_sum += scale;
        return Shift(dom.x0 * float(replay), r.w);
    }
    float2 pixelOf(float3 position, bool previous) { return position.xy * (previous ? 2.0f : 1.0f); }
    bool restirUsed() { return true; }
    float3 missed(int2 p, Domain dom, float scale) { return dom.x1 * scale; }
    void addColor(int2 p, float4 color) { queue[uint(p.y)] = asuint(color.x + color.w); }
    override bool regenerates() { return false; }
    override uint takeItem() { return UINT_MAX; }
    override void storePathColor(uint item, float4 color) {}
    override Shift walkRegenCallable(Domain dom, Reservoir r, float scale, inout Selection sel) {
        return Shift(float3(0.0f), 0.0f);
    }
    uint queueCountAdd(uint bin, uint jobs) { uint before; InterlockedAdd(queue[bin], jobs, before); return before; }
    uint queueCountLoad(uint bin) { return queue[bin]; }
    uint queueCursorAdd(uint bin, uint jobs) { uint before; InterlockedAdd(queue[40u + bin], jobs, before); return before; }
    void queueJobStore(uint index, uint job) { queue[80u + index] = job; }
    void queueDispatchStore(uint x, uint y, uint z) { queue[0] = x + y + z; }
    uint queuedShifts(uint index) { return queue[index]; }
    bool currentDomain(int2 p, out Domain dom) { dom = previousDomain(p + 1); return p.y > 1; }
    uint samples() { return 2u; }
    uint restirDecorrelation() { return 1u; }
    void storeReservoirInitial(int2 p, Reservoir r, Hit x1) { reservoirs[uint(p.x)] = r; queue[2] = x1.triangle_index; }
    void storeReservoirTemporal(int2 p, Reservoir r, Hit x1) { reservoirs[uint(p.y)] = r; queue[1] = x1.instance_index; }
    void storeReservoirPrevious(int2 p, Reservoir r, Hit x1) { reservoirs[uint(p.x + p.y)] = r; queue[0] = x1.instance_index; }
    void storePreviousLayer(int2 p, uint layer, uint4 value) { queue[uint(p.x) + layer] = value.x + value.y; }
    uint4 duplication(int2 q) { return uint4(queue[uint(q.x)]); }
    void storeDuplication(int2 p, uint4 value) { queue[uint(p.y)] = value.x; }
    uint4 temporalShift(int2 p, uint layer) { return uint4(queue[uint(p.x) + layer]); }
    void storeTemporalShift(int2 p, uint layer, uint4 value) { queue[uint(p.y) + layer] = value.w; }
    uint4 shiftData(int2 p, uint layer) { return uint4(queue[uint(p.y) + layer]); }
    void storeShiftData(int2 p, uint layer, uint4 value) { queue[uint(p.x) + layer] = value.z; }
    uint4 reservoirTemporal(int2 q, uint layer) { return uint4(queue[uint(q.x) + layer]); }
}
#endif

#ifdef FK_RESTIR
float walkOver(Domain dom, Reservoir r) {
    TestScene scene;
    Selection sel = {};
    const Shift shifted = walk(scene, dom, r, (r.path & 1u) != 0u, r.c, sel);
    float passes = 0.0f;
#ifdef FK_RESTIR_PASSES
    const int2 p = int2(int(r.seed % 64u), int(r.seed / 64u % 48u));
    const int2 q = temporalNeighbor(scene, p) + partner(scene, p, r.path % 3u);
    const uint[3] bins = temporalBins(scene, p);
    const uint[3] spatial = spatialBins(scene, q);
    passes = float(q.x * q.y) + float(bins[0] + bins[1] + spatial[2] + shiftBin(r));
#endif
    return shifted.f.x * shifted.jac + sel.w_sum
        + walk(scene, dom, r, true, 0.0f, sel).jac * float(sameDomain(dom, dom)) + passes
        + meanEmission(scene, r.seed, r.c);
}

#endif

#ifdef FK_RESTIR_PASSES
void queueRound(uint3 id, uint local, uint3 group, uint3 local3) {
    TestScene scene;
    const uint[3] bins = spatialBins(scene, int2(id.xy));
    queueShifts<TestScene, true>(scene, int2(id.xy), bins, id, local);
    queueShifts<TestScene, false>(scene, int2(id.xy), bins, id, local);
    queue[3u + id.x] = queuedShift(scene, group, local);
    restir_initial(scene, id);
    restir_temporal(scene, id);
    restir_temporal_count(scene, id, local);
    restir_temporal_prepass(scene, id, local);
    restir_temporal_shift(scene, group, local);
    restir_count(scene, id, local);
    restir_prepass(scene, id, local);
    restir_shift(scene, group, local);
    restir_spatial(scene, id);
    restir_duplicates(scene, id, local3, local);
}
#endif

[shader("compute")]
[numthreads(64, 1, 1)]
void main(uint3 id: SV_DispatchThreadID, uint local: SV_GroupIndex, uint3 group: SV_GroupID, uint3 local3: SV_GroupThreadID) {
#ifdef FK_RESTIR_PASSES
    queueRound(id, local, group, local3);
#endif
    const Reservoir r = reservoirs[id.x];
    const float3 n = normalize(mix(r.dir, r.radiance, sign(r.w)));
    const Material material = Material(r.f, r.radiance, r.w, r.c, r.jac, 1.5f, r.dir);
    const Facets facets = drawFacets(r.dir, n, material, stream(r.seed, id.x));
    const SampleBSDF sampled = sampleBSDF(r.dir, n, material, 1.0f, 1.5f, facets, stream(r.seed, id.x), float2(0.0f));
    float3 throughputs[6];
    float pdfs[6];
    BSDF(r.dir, sampled.unit_direction, n, material, 1.0f, 1.5f,
        dot(n, -r.dir) * dot(n, sampled.unit_direction) <= 0.0f, facets, stream(r.seed, id.x), throughputs, pdfs);
    var connected: float3 = float3(0.0f);
    for (var i: uint = 0u; i < 6u; i++) {
        if (pdfs[i] > 0.0f) {
            connected += throughputs[i] * pdfs[i];
        }
    }
    Selection sel = {};
    offer(sel, withEnd(r, 1u, 2u, connected * smithG1(r.w, fresnel(r.c, 1.0f, 1.5f))),
        safeDivide(r.f, tangentToWorldNormalMap(r.radiance, float3x3(r.dir, r.f, n))));
    offerShifted(sel, r, Shift(r.f, rgb_to_greyscale(r.radiance)), r.c);
    const LightBounds bounds = LightBounds(r.dir, r.radiance, n, r.w, r.c);
    float pick = r.jac, probability = 1.0f;
    const uint child = pickChild(bounds, bounds, r.f, n, pick, probability);
#ifdef FK_RESTIR
    const Domain dom = Domain(r.dir, r.radiance, Hit(r.f.xy, r.rc.x, r.rc.y, END_POINT, r.w));
    const Vertex v = Vertex(LOBE_REFRACT, select(0.0f, r.c, r.w > 0.0f), dot(dom.x0, dom.x1), (r.path >> PATH_INSIDE & 1u) != 0u);
#endif
    reservoirs[id.x] = finalize(sel, r.c * childShare(bounds, bounds, r.f, n, child) * solidAngle(probability, r.f, n)
        + importance(bounds, r.f, n) * sine(pick) * powerHeuristic(r.w, r.jac)
        * float(neeDecision(material, dot(n, r.dir), 1.0f, material.ior))
#ifdef FK_RESTIR
        + v.pdf * v.cos * dom.hit.distance * float(v.inside)
        + walkOver(dom, r)
#endif
        );
}
