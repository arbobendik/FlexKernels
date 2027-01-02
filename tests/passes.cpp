#include <stdio.h>
#include <string.h>
#include <algorithm>
#include <vector>
#include "pathtracer.cpp"

static const int W = 16, H = 8, BINS = 40;
static uint32_t bits(float f) { return *(const uint32_t*)&f; }
static Reservoir temporal[W * H];
// Dispatch size, counts and cursors per bin, then the jobs
static uint32_t queue[3 + 2 * BINS + 3 * W * H];
static bool inside(Vector<int32_t, 2> p) { return p.x >= 0 && p.y >= 0 && p.x < W && p.y < H; }

Vector<uint32_t, 2> HookScene_renderSize_0() { return Vector<uint32_t, 2>(W, H); }
static uint32_t frame_number = 3;
uint32_t HookScene_frame_0() { return frame_number; }
static uint32_t neighbours = 3;
uint32_t HookScene_restirNeighbours_0() { return neighbours; }
// A mutual pairing texture: each even column paired with the next, the sizes 254, 230 and 210 even
Vector<int32_t, 4> HookScene_pairing_0(Vector<int32_t, 2> texel, uint32_t t) {
    return Vector<int32_t, 4>(texel.x % 2 == 0 ? 1 : -1, 0, 0, 0);
}
static int temporal_loads = 0;
Reservoir HookScene_loadReservoirTemporal_0(Vector<int32_t, 2> p) { return temporal_loads++, temporal[p.y * W + p.x]; }
// Domain of the sample of seed at p: x0 its seed, x1 on the pixel's center at depth 1 under a still pinhole, off it
// in x by edge pixels
static float edge = 0;
static bool missed = false;
// Pixels half covered, by the samples of odd seeds
static bool halved = false;
static bool uncovered(uint32_t seed) { return halved && seed % 2 == 0; }
static Domain domainOf(Vector<int32_t, 2> p, uint32_t seed) {
    const float x = (p.x + 0.5f + edge) / W * 2 - 1, y = (1 - (p.y + 0.5f) / H) * 2 - 1;
    return Domain{Vector<float, 3>(float(seed), 0, 0), Vector<float, 3>(x, y, 1),
        Hit{Vector<float, 2>(0, 0), missed || uncovered(seed) ? 0xFFFFFFFFu : uint32_t(p.y * W + p.x), seed, 0,
            sqrtf(x * x + y * y + 1)}, 0};
}
// Partners off the image and in its last column have no domain
// Target domains traced: of partners, and of previous samples here
static int target_traces = 0;
bool HookScene_storedDomainTemporal_0(Vector<int32_t, 2> q, uint32_t seed, Domain* dom) {
    target_traces++;
    *dom = domainOf(q, seed);
    return inside(q) && q.x != W - 1;
}
static Reservoir initial[W * H], previous[W * H];
static bool unchanged = false, scenes = true;
static int slot_reads = 0;
Reservoir HookScene_loadReservoirInitial_0(Vector<int32_t, 2> p) { return initial[p.y * W + p.x]; }
Reservoir HookScene_loadReservoirPrevious_0(Vector<int32_t, 2> q) { return previous[q.y * W + q.x]; }
Vector<uint32_t, 4> HookScene_reservoirPrevious_0(Vector<int32_t, 2> q, uint32_t) {
    const Reservoir& r = previous[q.y * W + q.x];
    return Vector<uint32_t, 4>(r.seed, r.path, bits(r.w), bits(r.c));
}
// Previous samples' seeds trace no domain in the current frame
static bool previous_unseen = false;
// Seeds asked for domains, in order, while recording, and every path missing
static std::vector<uint32_t> asked_seeds;
static bool recording = false, all_miss = false;
// Domains asked of the current and the previous frame
static int domain_asks = 0, previous_asks = 0;
bool HookScene_storedDomainInitial_0(Vector<int32_t, 2> p, uint32_t seed, Domain* dom) {
    if (recording) asked_seeds.push_back(seed);
    domain_asks++;
    target_traces += seed >= 2000;
    *dom = domainOf(p, seed);
    return inside(p) && !(previous_unseen && seed >= 2000) && !all_miss && !uncovered(seed);
}
// The previous frame's domains moved off the current ones by moved in x0
static float moved = 0;
Domain HookScene_previousDomain_0(Vector<int32_t, 2> q, uint32_t seed) {
    previous_asks++;
    Domain dom = domainOf(q, seed);
    dom.x0.y = moved;
    return dom;
}
// The pixels' centers, seen from 0 through cones of spread cone, past every surface where open
static float cone = 1;
static bool open = false;
static int center_asks[2] = {};
Domain HookScene_centerDomain_0(Vector<int32_t, 2> p, bool previous) {
    center_asks[previous]++;
    const bool samples = halved;
    halved = false;
    Domain dom = domainOf(p, 0);
    halved = samples, dom.x0.y = previous ? moved : 0, dom.spread = cone;
    if (open) dom.hit.instance_index = 0xFFFFFFFFu;
    return dom;
}
static int shifted_previous = 0, walked = 0, asked[2] = {};
Shift HookScene_shiftPrevious_0(Domain dom, Reservoir) {
    return shifted_previous++, dom.hit.instance_index == 0xFFFFFFFFu ? Shift{} : Shift{Vector<float, 3>(1, 1, 1), 1};
}
// A path offers its own sample at its scale and sums its camera medium's glow unscaled, as the walk does
static Vector<float, 3> path_glow(0, 0, 0);
Shift HookScene_walkCallable_0(Domain, Reservoir r, bool replay, float scale, Selection* sel) {
    r.f = Vector<float, 3>(1, 1, 1);
    if (!replay) sel->glow = sel->glow + path_glow;
    if (!replay) offer(sel, r, Vector<float, 3>(scale, scale, scale));
    return walked += replay, Shift{Vector<float, 3>(1, 1, 1), 1};
}
static bool reuse = true;
static int missed_paths = 0;
static Vector<float, 4> added[W * H];
static Reservoir stored[W * H];
static Hit stored_hit[W * H];
bool HookScene_restirUsed_0() { return reuse; }
uint32_t HookScene_samples_0() { return 4; }
bool fcptPartsApart() { return false; }
uint32_t HookScene_partingTurn_0(uint32_t) { return 0xFFFFFFFFu; }
void HookScene_addParting_0(Vector<int32_t, 2>, Vector<float, 4>) {}
void HookScene_storeParting_0(uint32_t, Vector<float, 4>) {}
bool fcptForesees(uint32_t) { return false; }
void HookScene_foretell_0(uint32_t, bool) {}
// A missed path sees 0.5 at its scale
static Vector<float, 3> missed_color(0, 0, 0);
Vector<float, 3> HookScene_missed_0(Vector<int32_t, 2>, Domain, float scale) {
    return missed_paths++, Vector<float, 3>(missed_color.x * scale, missed_color.y * scale, missed_color.z * scale);
}
// The world by FlexCudaPT's Ray Depth, FlexKernels' depth and 2: 0.5 to a camera's ray, 1, and 1 to all others
Vector<uint32_t, 2> HookScene_environmentMapSize_0() { return Vector<uint32_t, 2>(2, 2); }
Vector<float, 3> HookScene_env_map_sample_0(Vector<float, 3>, uint32_t depth, uint32_t) {
    return depth + 2 == 1 ? Vector<float, 3>(0.5f, 0.5f, 0.5f) : Vector<float, 3>(1, 1, 1);
}
static int add_calls = 0;
void HookScene_addColor_0(Vector<int32_t, 2> p, Vector<float, 4> color) { add_calls++, added[p.y * W + p.x] = color; }
void HookScene_storeReservoirInitial_0(Vector<int32_t, 2> p, Reservoir r, Hit hit) {
    stored[p.y * W + p.x] = r, stored_hit[p.y * W + p.x] = hit;
}
// The pinhole of domainOf, the previous one's panned by columns and moved along x
static int panned = 0;
static float slid = 0;
Vector<float, 2> HookScene_pixelOf_0(Vector<float, 3> x, bool previous) {
    asked[previous]++;
    return Vector<float, 2>(((x.x - (previous ? slid : 0)) / x.z * 0.5f + 0.5f) * W + (previous ? panned : 0), (0.5f - x.y / x.z * 0.5f) * H);
}
bool HookScene_currentDomain_0(Vector<int32_t, 2> p, Domain* dom) { return *dom = domainOf(p, 0), inside(p); }
bool fcptSceneUnchanged() { return unchanged; }
bool fcptPreviousScenes() { return scenes; }
// Slots written this frame, their shifts, and reads of slots not written
static bool written[2][W * H];
static Vector<uint32_t, 4> slots[2][W * H];
static int stale_reads = 0;
Vector<uint32_t, 4> HookScene_temporalShift_0(Vector<int32_t, 2> p, uint32_t t) {
    return slot_reads++, stale_reads += !written[t][p.y * W + p.x], slots[t][p.y * W + p.x];
}
void HookScene_storeTemporalShift_0(Vector<int32_t, 2> p, uint32_t t, Vector<uint32_t, 4> shifted) {
    written[t][p.y * W + p.x] = true, slots[t][p.y * W + p.x] = shifted;
}
// The temporal round's shifts from its queue, else made by restir_temporal
static bool queued_round = true;
bool fcptTemporalQueued() { return queued_round; }
static Reservoir reused[W * H];
void HookScene_storeReservoirTemporal_0(Vector<int32_t, 2> p, Reservoir r, Hit) { reused[p.y * W + p.x] = r; }
// The neighbours the count pass stored this frame
static Vector<int32_t, 2> neighbors[W * H];
static int neighbor_loads = 0;
void HookScene_storeTemporalNeighbor_0(Vector<int32_t, 2> p, Vector<int32_t, 2> q) { neighbors[p.y * W + p.x] = q; }
Vector<int32_t, 2> HookScene_loadTemporalNeighbor_0(Vector<int32_t, 2> p) {
    return neighbor_loads++, neighbors[p.y * W + p.x];
}
uint32_t HookScene_queueCountAdd_0(uint32_t bin, uint32_t jobs) { return (queue[3 + bin] += jobs) - jobs; }
uint32_t HookScene_queueCountLoad_0(uint32_t bin) { return queue[3 + bin]; }
uint32_t HookScene_queueCursorAdd_0(uint32_t bin, uint32_t jobs) { return (queue[3 + BINS + bin] += jobs) - jobs; }
void HookScene_queueJobStore_0(uint32_t index, uint32_t job) { queue[3 + 2 * BINS + index] = job; }
void HookScene_queueDispatchStore_0(uint32_t x, uint32_t y, uint32_t z) { queue[0] = x, queue[1] = y, queue[2] = z; }
uint32_t HookScene_queuedShifts_0(uint32_t index) { return queue[index]; }
// Shifts stored per pixel and neighbour this frame
static int shift_writes[3][W * H];
void HookScene_storeShiftData_0(Vector<int32_t, 2> p, uint32_t t, Vector<uint32_t, 4>) {
    if (inside(p)) shift_writes[t][p.y * W + p.x]++;
}
static float shifted_f = 0;  // Of every shift, whose Jacobian is 2
Vector<uint32_t, 4> HookScene_shiftData_0(Vector<int32_t, 2>, uint32_t) {
    return Vector<uint32_t, 4>(bits(shifted_f), bits(shifted_f), bits(shifted_f), bits(2.0f));
}
Vector<uint32_t, 4> HookScene_reservoirTemporal_0(Vector<int32_t, 2> q, uint32_t layer) {
    const Reservoir& r = temporal[q.y * W + q.x];
    if (layer == 1) return Vector<uint32_t, 4>(bits(r.f.x), bits(r.f.y), bits(r.f.z), bits(r.jac));
    return Vector<uint32_t, 4>(r.seed, r.path, bits(r.w), bits(r.c));
}
static bool kept = true;
bool fcptReservoirsKept() { return kept; }
static Reservoir ended[W * H];
static int ended_stores = 0;
void HookScene_storeReservoirPrevious_0(Vector<int32_t, 2> p, Reservoir r, Hit) { ended_stores++, ended[p.y * W + p.x] = r; }

int main() {
    int failed = 0;
    // Over a mutual pairing texture every flip and transpose pairs both ways: partner(partner(p)) = p, for pixels
    // across the texture's wrap
    int unpaired = 0, flips = 0, pairs = 0;
    for (frame_number = 0; frame_number < 64; frame_number++) for (uint32_t t = 0; t < 3; t++) {
        flips |= 1 << (hash(frame_number * 3 + t) & 7);
        for (int y = 0; y < 300; y += 7) for (int x = 0; x < 600; x += 3) {
            const Vector<int32_t, 2> p(x, y), q = partner_0(p, t);
            // Partners off the image are dropped by every caller
            if (q.x < 0 || q.y < 0) continue;
            const Vector<int32_t, 2> back = partner_0(q, t);
            unpaired += back.x != p.x || back.y != p.y, pairs++;
        }
    }
    frame_number = 3;
    failed += unpaired > 0 || flips != 255 || pairs == 0;
    printf("mutual pairing: %d of %d pairs over every flip and transpose unpaired%s\n", unpaired, pairs,
        unpaired > 0 || flips != 255 ? "  FAILED" : "");
    // Reservoirs of every reconnection type, end type and depth, every fifth empty
    for (int i = 0; i < W * H; i++) {
        temporal[i] = Reservoir{};
        temporal[i].w = i % 5 == 0 ? 0 : 1;
        temporal[i].path = (i % 8) << 5 | (i % 4) << 10 | (i % 7) << 12 | (i % 9);
    }
    // Spatial round: count, prepass, then the queue drained group by group
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++)
        restir_count_hook(Vector<uint32_t, 3>(x, y, 0), (y % 8) * 8 + x % 8);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++)
        restir_prepass_hook(Vector<uint32_t, 3>(x, y, 0), (y % 8) * 8 + x % 8);
    std::vector<uint32_t> run, expected;
    for (uint32_t group = 0; group < queue[0] * queue[1]; group++) for (uint32_t local = 0; local < 64; local++) {
        const uint32_t job = queuedShift_0(Vector<uint32_t, 3>(group % 65535, group / 65535, 0), local);
        if (job == 0xFFFFFFFFu) continue;
        // Queued by the pixel whose domain it replays in, its sample's pixel the partner
        const Vector<int32_t, 2> p = partner_0(Vector<int32_t, 2>(job & 16383, job >> 14 & 16383), job >> 28);
        run.push_back(p.x | p.y << 14 | job >> 28 << 28);
    }
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) for (uint32_t t = 0; t < 3; t++) {
        ShiftJob job = {};
        if (spatialJob_0(Vector<int32_t, 2>(x, y), partner_0(Vector<int32_t, 2>(x, y), t), t, &job, false))
            expected.push_back(x | y << 14 | t << 28);
    }
    std::vector<uint32_t> sorted = run;
    std::sort(sorted.begin(), sorted.end()), std::sort(expected.begin(), expected.end());
    const bool once = sorted == expected && !expected.empty();
    failed += !once;
    printf("spatial queue: %zu jobs run, %zu expected, each once%s\n", run.size(), expected.size(),
        once ? "" : "  FAILED");
    // Jobs run bin after bin
    uint32_t last = 0, unordered = 0;
    for (const uint32_t job : run) {
        Reservoir r = temporal[(job >> 14 & 16383) * W + (job & 16383)];
        const uint32_t bin = shiftBin_0(&r);
        unordered += bin < last, last = bin;
    }
    failed += unordered > 0;
    printf("spatial queue: %u jobs before a lower bin%s\n", unordered, unordered > 0 ? "  FAILED" : "");
    // Temporal round: every job's domain is its sample's, none for the identity in an unchanged scene, t = 1 none
    // without previous scenes, and restir_temporal reads no shift the round ran none for
    for (int i = 0; i < W * H; i++) {
        initial[i] = previous[i] = Reservoir{};
        initial[i].seed = 1000 + i, previous[i].seed = 2000 + i;
        initial[i].w = previous[i].w = initial[i].c = previous[i].c = 1;
        initial[i].f = previous[i].f = Vector<float, 3>(1, 1, 1);
    }
    const auto jobs = [&](uint32_t t, int& misfits) {
        int count = 0;
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++)
            restir_temporal_count_hook(Vector<uint32_t, 3>(x, y, 0), 0);
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
            ShiftJob job = {};
            if (temporalJob_0(Vector<int32_t, 2>(x, y), neighbors[y * W + x], t, &job, true))
                count++, misfits += job.dom.x0.x != float(job.r.seed);
        }
        return count;
    };
    int misfits = 0;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) for (uint32_t t = 0; t < 3; t++) {
        ShiftJob job = {};
        if (spatialJob_0(Vector<int32_t, 2>(x, y), partner_0(Vector<int32_t, 2>(x, y), t), t, &job, true))
            misfits += job.dom.x0.x != float(job.r.seed);
    }
    const int moved_current = jobs(0, misfits), moved_previous = jobs(1, misfits);
    scenes = false;
    const int unkept = jobs(1, misfits);
    unchanged = true;
    const int still = jobs(0, misfits) + jobs(1, misfits);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) restir_temporal_hook(Vector<uint32_t, 3>(x, y, 0));
    const bool temporal = misfits == 0 && moved_current == W * H && moved_previous == W * H && unkept == 0 && still == 0
        && slot_reads == 0;
    failed += !temporal;
    printf("temporal round: %d domains off their sample's seed; jobs %d and %d in a changed scene, %d for t = 1 "
        "without previous scenes, %d unchanged; %d shifts read%s\n", misfits, moved_current, moved_previous, unkept,
        still, slot_reads, temporal ? "" : "  FAILED");
    // A still view's reprojection rounded off by a pixel keeps q = p
    edge = -0.5f - 1e-4f;
    int off = 0;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
        const Vector<int32_t, 2> q = temporalNeighbor_0(Vector<int32_t, 2>(x, y));
        off += q.x != x || q.y != y;
    }
    edge = 0;
    failed += off > 0;
    printf("temporal neighbour at a pixel's edge: %d of %d off their pixel%s\n", off, W * H, off > 0 ? "  FAILED" : "");
    // Shift passes: job 1 into the previous frame's scene, job 0 and the spatial round through the consumer's walk
    const auto drain = [&](void (*count)(Vector<uint32_t, 3>, uint32_t), void (*prepass)(Vector<uint32_t, 3>, uint32_t),
        void (*shift)(Vector<uint32_t, 3>, uint32_t)) {
        for (uint32_t& word : queue) word = 0;
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) count(Vector<uint32_t, 3>(x, y, 0), 0);
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) prepass(Vector<uint32_t, 3>(x, y, 0), 0);
        for (uint32_t group = 0; group < queue[0] * queue[1]; group++) for (uint32_t local = 0; local < 64; local++)
            shift(Vector<uint32_t, 3>(group % 65535, group / 65535, 0), local);
    };
    unchanged = false, scenes = true, moved = 1;
    drain(restir_temporal_count_hook, restir_temporal_prepass_hook, restir_temporal_shift_hook);
    const int temporal_walked = walked;
    walked = 0;
    memset(shift_writes, 0, sizeof(shift_writes));
    drain(restir_count_hook, restir_prepass_hook, restir_shift_hook);
    int rewritten = 0;
    for (const auto& writes : shift_writes) for (const int count : writes) rewritten += count != 1;
    // The spatial round walks the jobs whose partner's domain the shift pass finds
    int found = 0;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) for (uint32_t t = 0; t < 3; t++) {
        ShiftJob job = {};
        found += spatialJob_0(Vector<int32_t, 2>(x, y), partner_0(Vector<int32_t, 2>(x, y), t), t, &job, true);
    }
    const bool through = shifted_previous == W * H && temporal_walked == W * H && walked == found
        && rewritten == 0;
    failed += !through;
    printf("shift passes: %d previous-scene shifts, %d walks in the temporal and %d in the spatial round, %d shifts not "
        "stored once%s\n", shifted_previous, temporal_walked, walked, rewritten, through ? "" : "  FAILED");
    // Reprojection by the consumer's pixelOf; a center that misses keeps its own pixel's, found at infinity once
    // the camera moved, a blind pixel's none
    asked[0] = asked[1] = 0;
    int kept = 0, far = 0, blind = 0;
    for (int run = 0; run < 2; run++) {
        moved = slid = run, missed = true;
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) {
            const Vector<int32_t, 2> q = temporalNeighbor_0(Vector<int32_t, 2>(x, y));
            (run ? far : kept) += q.x == x && q.y == y;
            cone = -1, blind += run && temporalNeighbor_0(Vector<int32_t, 2>(x, y)).x < 0, cone = 1;
        }
        missed = false;
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) temporalNeighbor_0(Vector<int32_t, 2>(x, y));
    }
    moved = slid = 0;
    const bool projected = kept == W * H && far == W * H && blind == W * H && asked[1] == 2 * W * H;
    failed += !projected;
    printf("reprojection: %d previous pixels asked of pixelOf; missed centers %d kept still, %d at infinity "
        "moved, %d blind without a neighbour%s\n", asked[1], kept, far, blind, projected ? "" : "  FAILED");
    // Reuse between two frames of half covered pixels keeps their mean, 1/2, over fresh and stored samples that hit or
    // miss alike, whether the center hits or misses, the camera still or panned
    const std::vector<Reservoir> held(initial, initial + W * H), held_previous(previous, previous + W * H);
    queued_round = false;
    for (int run = 0; run < 4; run++) {
        halved = true, open = run % 2, panned = moved = run / 2;
        std::vector<float> mean(W * H, 0);
        for (int pair = 0; pair < 4; pair++) {
            for (int i = 0; i < W * H; i++) {
                const auto sample = [&](uint32_t seed) {
                    Reservoir r = {};
                    r.seed = seed, r.w = r.f.x = r.f.y = r.f.z = seed % 2, r.c = r.jac = 1;
                    return r;
                };
                initial[i] = sample(2000 + 4 * i + pair % 2), previous[i] = sample(1000 + 4 * i + pair / 2);
            }
            for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) restir_temporal_hook(Vector<uint32_t, 3>(x, y, 0));
            for (int i = 0; i < W * H; i++) mean[i] += reused[i].f.x * reused[i].w / 4;
        }
        const int dark = std::count_if(mean.begin(), mean.end(), [](float m) { return !(fabsf(m - 0.5f) < 1e-6f); });
        failed += dark > 0;
        printf("half covered pixels, center %s, camera %s: %d of %d off 1/2, the first %.4f%s\n", open ? "missed"
            : "hit", panned ? "panned" : "still", dark, W * H, mean.front(), dark > 0 ? "  FAILED" : "");
    }
    std::copy(held.begin(), held.end(), initial), std::copy(held_previous.begin(), held_previous.end(), previous);
    queued_round = true, halved = open = false, panned = moved = 0;
    // A previous sample without a domain here runs no shift, and restir_temporal reads the zero its prepass wrote
    unchanged = false, scenes = true, moved = 1, previous_unseen = true, slot_reads = stale_reads = 0;
    for (auto& slots : written) for (bool& w : slots) w = false;
    drain(restir_temporal_count_hook, restir_temporal_prepass_hook, restir_temporal_shift_hook);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) restir_temporal_hook(Vector<uint32_t, 3>(x, y, 0));
    previous_unseen = false, moved = 0;
    failed += slot_reads == 0 || stale_reads > 0;
    printf("unseen previous samples: %d shift slots read, %d not written this frame%s\n", slot_reads, stale_reads,
        slot_reads == 0 || stale_reads > 0 ? "  FAILED" : "");
    // An unchanged view asks no domain in the whole round and runs no job; a pixel whose own sample misses keeps
    // its previous reservoir
    unchanged = true, all_miss = true, domain_asks = previous_asks = walked = shifted_previous = 0;
    drain(restir_temporal_count_hook, restir_temporal_prepass_hook, restir_temporal_shift_hook);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) restir_temporal_hook(Vector<uint32_t, 3>(x, y, 0));
    int history = 0;
    for (const Reservoir& r : reused) history += r.c == 2;
    unchanged = all_miss = false;
    const bool still_view = domain_asks == 0 && previous_asks == 0 && walked + shifted_previous == 0 && queue[0] == 0
        && history == W * H;
    failed += !still_view;
    printf("unchanged view: %d domains and %d previous domains asked, %d jobs run; %d of %d missed samples keep their "
        "history%s\n", domain_asks, previous_asks, walked + shifted_previous, history, W * H,
        still_view ? "" : "  FAILED");
    // A changed view asks each pixel's center's domain once in the count pass, a target per job in the shift pass, and
    // none in restir_temporal, which reads the neighbour the count pass stored
    unchanged = false, scenes = true, moved = 1, walked = shifted_previous = 0;
    for (uint32_t& word : queue) word = 0;
    domain_asks = center_asks[0] = 0;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++)
        restir_temporal_count_hook(Vector<uint32_t, 3>(x, y, 0), 0);
    const int count_asks = domain_asks, centers = center_asks[0];
    domain_asks = 0;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++)
        restir_temporal_prepass_hook(Vector<uint32_t, 3>(x, y, 0), 0);
    const int prepass_asks = domain_asks;
    domain_asks = previous_asks = 0;
    for (uint32_t group = 0; group < queue[0] * queue[1]; group++) for (uint32_t local = 0; local < 64; local++)
        restir_temporal_shift_hook(Vector<uint32_t, 3>(group % 65535, group / 65535, 0), local);
    const int shift_asks = domain_asks + previous_asks, shift_jobs = walked + shifted_previous;
    domain_asks = previous_asks = neighbor_loads = center_asks[0] = center_asks[1] = 0;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) restir_temporal_hook(Vector<uint32_t, 3>(x, y, 0));
    moved = 0;
    const bool lookups = count_asks == 0 && centers == W * H && prepass_asks == 0 && shift_asks == shift_jobs
        && shift_jobs > 0 && domain_asks + previous_asks + center_asks[0] + center_asks[1] == 0
        && neighbor_loads == W * H;
    failed += !lookups;
    printf("changed view: %d domains and %d centers asked by the count pass, %d by the prepass, %d for %d jobs, %d by "
        "restir_temporal reading %d stored neighbours%s\n", count_asks, centers, prepass_asks, shift_asks, shift_jobs,
        domain_asks + previous_asks, neighbor_loads, lookups ? "" : "  FAILED");
    // Unqueued, restir_temporal makes each pixel's two shifts itself: the queued round's output bit for bit, reading no
    // stored neighbour or shift slot
    moved = 1;
    drain(restir_temporal_count_hook, restir_temporal_prepass_hook, restir_temporal_shift_hook);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) restir_temporal_hook(Vector<uint32_t, 3>(x, y, 0));
    std::vector<Reservoir> from_queue(reused, reused + W * H);
    queued_round = false, slot_reads = neighbor_loads = 0;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) restir_temporal_hook(Vector<uint32_t, 3>(x, y, 0));
    queued_round = true, moved = 0;
    int differ = 0;
    for (int i = 0; i < W * H; i++) differ += memcmp(&from_queue[i], &reused[i], sizeof(Reservoir)) != 0;
    const bool inline_round = differ == 0 && slot_reads == 0 && neighbor_loads == 0;
    failed += !inline_round;
    printf("unqueued temporal round: %d of %d pixels differ from the queued round's, %d slots and %d neighbours "
        "read%s\n", differ, W * H, slot_reads, neighbor_loads, inline_round ? "" : "  FAILED");
    // Initial pass: a domain per path by its seed, missed paths to the consumer keeping c = 1, the winner's hit stored,
    // and ReSTIR off summing every path
    const auto initial_pass = [&]() {
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) restir_initial_hook(Vector<uint32_t, 3>(x, y, 0));
    };
    recording = true, asked_seeds.clear();
    initial_pass();
    recording = false;
    int seeds_off = 0, hits_off = 0, colored = 0;
    for (int y = 0, k = 0; y < H; y++) for (int x = 0; x < W; x++) {
        for (uint32_t i = 0; i < 4; i++)
            seeds_off += asked_seeds[k++] != noiseOrigin(Vector<uint32_t, 2>(x, y), HookScene_frame_0() * 4 + i);
        hits_off += stored_hit[y * W + x].triangle_index != stored[y * W + x].seed || !(stored[y * W + x].w > 0);
        colored += added[y * W + x].x != 0 || added[y * W + x].w != 1;
    }
    all_miss = true;
    initial_pass();
    all_miss = false;
    int unmet = 0;
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++)
        unmet += stored[y * W + x].c == 1
            && stored[y * W + x].seed == stream(stream(hash(HookScene_frame_0()), x + W * y), 0);
    reuse = false;
    initial_pass();
    reuse = true;
    int summed = 0;
    for (const auto& c : added) summed += fabsf(c.x - 1) < 1e-6f && c.w == 1;
    const bool initial = asked_seeds.size() == 4 * W * H && seeds_off == 0 && hits_off == 0 && colored == 0
        && missed_paths == 4 * W * H && unmet == W * H && summed == W * H;
    failed += !initial;
    printf("initial pass: %d of %zu domains off their path's seed, %d winners' hits off, %d missed paths, %d of %d "
        "all-missed pixels kept, %d of %d summed to 1%s\n", seeds_off, asked_seeds.size(), hits_off, missed_paths,
        unmet, W * H, summed, W * H, initial ? "" : "  FAILED");
    // The camera medium's glow of 4 paths, 0.2 each, adds 0.2; missed paths' colours, 0.5 each at the paths' share, add
    // 0.5 with the glow in one call per pixel
    path_glow = Vector<float, 3>(0.2f, 0.2f, 0.2f), add_calls = 0;
    initial_pass();
    int glowing = 0;
    for (const auto& c : added) glowing += fabsf(c.x - 0.2f) < 1e-6f;
    const int glow_calls = add_calls;
    missed_color = Vector<float, 3>(0.5f, 0.5f, 0.5f), all_miss = true, add_calls = 0;
    initial_pass();
    int seen = 0;
    for (int i = 0; i < W * H; i++) seen += added[i].x == 0 && fabsf(stored[i].f.x * stored[i].w - 0.5f) < 1e-6f
        && (stored[i].path >> 10 & 3) == 0 && (stored[i].path >> 12 & 7) == 3;
    path_glow = missed_color = Vector<float, 3>(0, 0, 0), all_miss = false;
    const bool shared = glowing == W * H && seen == W * H && glow_calls == W * H && add_calls == W * H;
    failed += !shared;
    printf("initial colour: %d of %d pixels add the glow once, %d of %d resample their missed paths' colour, %d and %d "
        "calls%s\n", glowing, W * H, seen, W * H, glow_calls, add_calls, shared ? "" : "  FAILED");
    // A sample of the sky shifted where its camera ray misses sees it at the camera's depth, as missed does, none else does
    Domain miss = domainOf(Vector<int32_t, 2>(3, 2), 1);
    miss.hit.instance_index = 0xFFFFFFFFu;
    Reservoir light = {};
    light.w = 1, light.path = 3u << 12;
    const Shift sky = passShift_0(&miss, &light);
    light.path |= 1u << 10;
    const Shift none = passShift_0(&miss, &light);
    const bool met = sky.f.x == 0.5f && sky.jac == 1 && none.jac == 0;
    failed += !met;
    printf("sky sample shifted to a missing camera ray: %.2f of 0.50, one reconnecting %.2f%s\n", sky.f.x, none.f.x,
        met ? "" : "  FAILED");
    // Count and prepass trace no target, an unchanged view none at all; a target missing at the shift runs none
    unchanged = false, scenes = true, moved = 1;
    using Pass = void (*)(Vector<uint32_t, 3>, uint32_t);
    const auto judged = [&](Pass count, Pass prepass) {
        for (uint32_t& word : queue) word = 0;
        target_traces = 0;
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) count(Vector<uint32_t, 3>(x, y, 0), 0);
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) prepass(Vector<uint32_t, 3>(x, y, 0), 0);
        return target_traces;
    };
    const int changed_temporal = judged(restir_temporal_count_hook, restir_temporal_prepass_hook),
        changed_spatial = judged(restir_count_hook, restir_prepass_hook);
    unchanged = true;
    const int unchanged_temporal = judged(restir_temporal_count_hook, restir_temporal_prepass_hook);
    unchanged = false, previous_unseen = true, walked = shifted_previous = 0;
    drain(restir_temporal_count_hook, restir_temporal_prepass_hook, restir_temporal_shift_hook);
    previous_unseen = false, moved = 0;
    const bool lazy = changed_temporal == 0 && changed_spatial == 0 && unchanged_temporal == 0 && walked == 0
        && shifted_previous == W * H;
    failed += !lazy;
    printf("judging jobs: %d and %d targets traced in a changed scene, %d unchanged; unseen targets %d walks, %d "
        "previous-scene shifts%s\n", changed_temporal, changed_spatial, unchanged_temporal, walked, shifted_previous,
        lazy ? "" : "  FAILED");
    // Spatial reuse's colour to the consumer unclamped, without the primary surface
    for (int i = 0; i < W * H; i++)
        ::temporal[i].f = Vector<float, 3>(1e9f, 1e9f, 1e9f), ::temporal[i].c = 1, added[i] = Vector<float, 4>(0);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) restir_spatial_hook(Vector<uint32_t, 3>(x, y, 0));
    int unclamped = 0, offered = 0;
    for (int i = 0; i < W * H; i++) offered += ::temporal[i].w > 0, unclamped += added[i].x > 65519 && added[i].w == 0;
    failed += unclamped != offered;
    printf("spatial colour: %d of %d pixels above 65519 to addColor%s\n", unclamped, offered,
        unclamped != offered ? "  FAILED" : "");
    // The sample selected stored whole, with its shifted target and the confidences' sum; a frame whose reservoirs nobody
    // reads stores and loads none, its colour the same bit for bit
    for (int i = 0; i < W * H; i++) {
        ::temporal[i] = {}, ::temporal[i].seed = i + 1, ::temporal[i].path = 1000 + i, ::temporal[i].bounces = 2000 + i;
        ::temporal[i].w = i % 5 > 0, ::temporal[i].c = 1, ::temporal[i].jac = 3, ::temporal[i].f = Vector<float, 3>(1, 1, 1);
        ::temporal[i].dir = ::temporal[i].radiance = Vector<float, 3>(i, i, i);
    }
    shifted_f = 1;
    std::vector<Vector<float, 4>> colors[2];
    int stores[2], loads[2], own = 0, others = 0, mixed = 0;
    for (int keeps = 1; keeps >= 0; keeps--) {
        ::kept = keeps, ended_stores = temporal_loads = 0;
        for (auto& color : added) color = Vector<float, 4>(0);
        for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) restir_spatial_hook(Vector<uint32_t, 3>(x, y, 0));
        colors[keeps].assign(added, added + W * H), stores[keeps] = ended_stores, loads[keeps] = temporal_loads;
    }
    ::kept = true, shifted_f = 0;
    for (int i = 0; i < W * H; i++) {
        const Reservoir& r = ended[i];
        const int from = int(r.seed) - 1;
        if (from < 0) continue;
        const bool here = from == i;
        own += here, others += !here;
        mixed += r.path != uint32_t(1000 + from) || r.bounces != uint32_t(2000 + from) || r.dir.x != from
            || r.radiance.x != from || r.f.x != (here ? 1 : 0.5f) || r.jac != (here ? 3 : 6) || !(r.w > 0) || !(r.c >= 1);
    }
    const bool whole = own > 0 && others > 0 && mixed == 0 && stores[1] == W * H && stores[0] == 0 && loads[0] == 0
        && loads[1] <= W * H && !memcmp(colors[0].data(), colors[1].data(), sizeof(added));
    failed += !whole;
    printf("spatial reservoirs: %d own and %d neighbours' samples selected, %d not whole; %d stored by %d loads, %d by %d "
        "where nobody reads them%s\n", own, others, mixed, stores[1], loads[1], stores[0], loads[0], whole ? "" : "  FAILED");
    // Asked for more neighbours than the 3 a pixel has, it takes these
    shifted_f = 1, neighbours = 5;
    for (auto& color : added) color = Vector<float, 4>(0);
    for (int y = 0; y < H; y++) for (int x = 0; x < W; x++) restir_spatial_hook(Vector<uint32_t, 3>(x, y, 0));
    shifted_f = 0, neighbours = 3;
    const bool three = !memcmp(colors[1].data(), added, sizeof(added));
    failed += !three;
    printf("spatial colour asked for 5 neighbours: %s\n", three ? "3's" : "another than 3's  FAILED");
    return failed;
}
