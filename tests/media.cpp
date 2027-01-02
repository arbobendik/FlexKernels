#include <bit>
#include <stdio.h>
#include <math.h>
#include <cmath>
#include <vector>
#include <initializer_list>
#include "pathtracer.cpp"

using V = Vector<float, 3>;
static const V ZERO(0, 0, 0), ONE(1, 1, 1);
static V scaled(V a, float s) { return V(a.x * s, a.y * s, a.z * s); }

static Medium outside = {V(0.3f, 0.3f, 0.3f), V(0.7f, 0.7f, 0.7f)};  // Medium outside all volumes
static Medium cam_fog = {ZERO, ZERO, 0.0f};
static uint32_t max_bounces = 4;
static bool mapped_sky = false, relief_on = false, world_reads_path = false, shadowless_used = false, varying_used = false;
static uint32_t out_fills = 0xFFFFFFFFu, cam_fills = 0xFFFFFFFFu, expected_shadow_filling = 0u;
static int majorant_calls = 0, medium_at_calls = 0, shadow_calls = 0, shadow_filling_mismatch = 0;
struct Ball { V center; float radius; Material mat; bool encloses; Medium vol; uint32_t fills = 0xFFFFFFFFu; };
static std::vector<Ball> balls;

Medium HookScene_outsideMedium_0(Hit) { return outside; }
uint32_t HookScene_outsideFills_0(Hit) { return out_fills; }
bool fcptMediaUsed() { return true; }
bool fcptCameraMediaUsed() { return true; }
bool fcptFogSkyUsed() { return true; }
bool fcptReliefUsed() { return relief_on; }
bool fcptWorldReadsPath() { return world_reads_path; }
bool fcptShadowlessUsed() { return shadowless_used; }
bool fcptVaryingUsed() { return varying_used; }
float HookScene_majorant_0(uint32_t) { majorant_calls++; return 1.0f; }
Medium HookScene_mediumAt_0(uint32_t, V, V, MediumRay, V*) { medium_at_calls++; return {}; }
bool HookScene_restirUsed_0() { return true; }
uint32_t HookScene_maxBounces_0() { return max_bounces; }
Medium HookScene_cameraMedium_0(V, float, Vector<uint32_t, 2>* filling) {
    *filling = Vector<uint32_t, 2>(cam_fills, 0xFFFFFFFFu);
    return cam_fog;
}
V HookScene_hitPosition_0(Hit hit) {
    const Ball& b = balls[hit.instance_index];
    const V on(sinf(hit.uv.x) * cosf(hit.uv.y), sinf(hit.uv.x) * sinf(hit.uv.y), cosf(hit.uv.x));
    return b.center + scaled(on, b.radius);
}
Hit HookScene_traverseInstanceBVH_0(Ray ray, bool, float max_len, bool surface, Hit left, bool, uint32_t = 30, float = 0) {
    Hit hit = {Vector<float, 2>(0, 0), 0xFFFFFFFFu, 0, 0, max_len};
    const float near = surface ? 1e-4f : 0.0f;
    for (unsigned i = 0; i < balls.size(); i++) {
        const double ox = double(ray.origin.x) - balls[i].center.x, oy = double(ray.origin.y) - balls[i].center.y,
            oz = double(ray.origin.z) - balls[i].center.z, r = balls[i].radius;
        const double b = ox * ray.unit_direction.x + oy * ray.unit_direction.y + oz * ray.unit_direction.z,
            c = (ox * ox + oy * oy + oz * oz) - r * r;
        if (b * b - c < 0) continue;
        const bool own = left.instance_index == i;
        const double s = sqrt(b * b - c);
        for (const float t : {float(-b - s), float(-b + s)}) {
            if (!(t > near) || (own && !(t > 1e-4f * balls[i].radius))) continue;
            if (t < hit.distance) {
                const V on = ray.origin + scaled(ray.unit_direction, t) - balls[i].center;
                hit.instance_index = i, hit.distance = t;
                hit.uv = Vector<float, 2>(acosf(fmaxf(-1, fminf(1, on.z / balls[i].radius))), atan2f(on.y, on.x));
            }
            break;
        }
    }
    return hit;
}
Surface HookScene_surfaceAtPath_0(Hit hit, V origin, uint32_t state, float, uint32_t, uint32_t, V, Vector<float, 2>) {
    const Ball& b = balls[hit.instance_index];
    const V n = scaled(origin - b.center, 1.0f / b.radius);
    Surface s{n, n, 1e-4f, b.mat, false, state, 1.0f, b.encloses, b.vol, b.fills};
    if (relief_on) {
        const V bump(n.x + 0.8f, n.y, n.z);
        const float inv = 1.0f / sqrtf(bump.x * bump.x + bump.y * bump.y + bump.z * bump.z);
        s.smooth_n = scaled(bump, inv), s.relief_n = n;
    }
    return s;
}
V HookScene_env_map_sample_0(V, uint32_t, uint32_t) { return ONE; }
Vector<uint32_t, 2> HookScene_environmentMapSize_0() { return Vector<uint32_t, 2>(4, 2); }
Vector<uint32_t, 2> HookScene_environmentCdfSize_0() { return mapped_sky ? Vector<uint32_t, 2>(5, 2) : Vector<uint32_t, 2>(1, 1); }
Vector<float, 4> HookScene_environmentCdf_0(Vector<uint32_t, 2> cell) {
    return cell.x == 4 ? Vector<float, 4>((cell.y + 1) / 2.0f, 0.5f, 0, 0) : Vector<float, 4>((cell.x + 1) / 4.0f, 0.25f, 0, 0);
}
V HookScene_shadowTransmittanceIn_0(Ray ray, float l, V extinction, Vector<uint32_t, 2> filling, uint32_t, uint32_t, uint32_t,
    bool surface, float, float, Hit left, Hit) {
    shadow_calls++;
    if (expected_shadow_filling != 0u && filling.x != expected_shadow_filling) shadow_filling_mismatch++;
    const Hit first = HookScene_traverseInstanceBVH_0(ray, false, l, surface, left, false);
    const float inside = first.instance_index == 0xFFFFFFFFu ? 0.0f : fminf(first.distance, l);
    for (float along = 0;; surface = true, left = {Vector<float, 2>(0, 0), 0xFFFFFFFFu, 0, 0, 0}) {
        const Hit h = HookScene_traverseInstanceBVH_0(ray, false, l - along, surface, left, false);
        if (h.instance_index == 0xFFFFFFFFu) break;
        const Material& m = balls[h.instance_index].mat;
        if (!(m.transmission == 1 && m.ior == 1)) return ZERO;
        along += h.distance, ray.origin = ray.origin + scaled(ray.unit_direction, h.distance);
    }
    return V(expf(-extinction.x * inside), expf(-extinction.y * inside), expf(-extinction.z * inside));
}

static int testFogSuffixReplay() {
    const Material diffuse = {scaled(ONE, 0.8f), ZERO, 1, 0, 0, 1, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    const Material clear = {ONE, ZERO, 0, 0, 1, 1, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    const V cam(0, 0, 1), down(0, 0, -1);
    int failed = 0;
    auto makeDomain = [&]() {
        const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, down}, true, 1e30f, false,
            {Vector<float, 2>(0, 0), 0xFFFFFFFFu, 0, 0, 0}, false);
        return Domain{cam, cam + scaled(down, h.distance), h, 0.0f};
    };
    auto buildScene = [&](bool enclosed, uint32_t mb, bool mapped, Medium fog) {
        balls.clear();
        balls.push_back({V(0, 0, -2), 2.0f, diffuse, false, {ZERO, ZERO, 0}});
        balls.push_back({V(1.5f, 0, 0.3f), 1.0f, diffuse, false, {ZERO, ZERO, 0}});
        if (enclosed) {
            // Clear fog cloud outside the camera/floor/wall pair: x_k forms in air, suffix enters and exits cloud
            balls.push_back({V(-1.2f, 0, 1.5f), 1.6f, clear, true, fog});
            cam_fog = {ZERO, ZERO, 0}, outside = {ZERO, ZERO, 0};
        } else {
            // Clear air bubble around floor/wall opening into world fog with a backdrop sphere
            balls.push_back({V(-4.0f, 0, 1.0f), 2.0f, diffuse, false, {ZERO, ZERO, 0}});
            balls.push_back({ZERO, 2.2f, clear, true, {ZERO, ZERO, 0}});
            cam_fog = {ZERO, ZERO, 0}, outside = fog;
        }
        max_bounces = mb, mapped_sky = mapped;
    };
    auto runSelf = [&](const char* label, bool enclosed, uint32_t mb, bool mapped, Medium fog) {
        buildScene(enclosed, mb, mapped, fog);
        const Domain dom = makeDomain();
        int rc_total = 0, rc_dropped = 0, rc_mismatch = 0, env_past_k = 0, env_past_mb = 0;
        const int N = 4096;
        for (int i = 0; i < N; i++) {
            Reservoir seed_r = {}; seed_r.seed = hash(100000u + uint32_t(i));
            Selection sel = {}; sel.random_state = hash(200000u + uint32_t(i));
            walk_hook(dom, seed_r, false, 1.0f, &sel);
            if (!(sel.w_sum > 0.0f)) continue;
            const Reservoir r = sel.r;
            const uint32_t rc = (r.path >> 10) & 3u;
            const uint32_t k = (r.path >> 5) & 31u;
            const uint32_t end = r.path & 31u;
            const uint32_t end_type = (r.path >> 12) & 7u;
            if (rc != 1u) continue;
            rc_total++;
            if (end_type == 3u && end > k) env_past_k++;
            if (end_type == 3u && end > mb) env_past_mb++;
            Selection rsel = {}; rsel.r = r;
            const Shift s = walk_hook(dom, r, true, 1.0f, &rsel);
            if (!(s.jac > 0.0f) || !(s.f.x + s.f.y + s.f.z > 0.0f)) rc_dropped++;
            else if (fabsf(s.f.x - r.f.x) > 1e-3f * fmaxf(1.0f, r.f.x)
                || !std::isfinite(rsel.r.radiance.x)) rc_mismatch++;
        }
        const bool ok = rc_total > 100 && env_past_k > 20 && (!enclosed || env_past_mb > 10)
            && rc_dropped == 0 && rc_mismatch == 0;
        failed += !ok;
        printf("fog full_suffix %s: %d/%d replayed (%d dropped, %d off, env>k=%d, env>mb=%d)%s\n",
            label, rc_total - rc_dropped, rc_total, rc_dropped, rc_mismatch, env_past_k, env_past_mb,
            ok ? "" : "  FAILED");
    };
    runSelf("open fog (cause 1)", false, 3, false, {V(0.8f, 0.8f, 0.8f), V(0.9f, 0.9f, 0.9f), 0.2f});
    runSelf("open fog mapped sky", false, 3, true, {V(0.8f, 0.8f, 0.8f), V(0.9f, 0.9f, 0.9f), 0.2f});
    runSelf("clear shell (cause 2)", true, 2, false, {V(0.8f, 0.8f, 0.8f), V(0.9f, 0.9f, 0.9f), 0.2f});
    runSelf("clear shell mapped sky", true, 3, true, {V(0.8f, 0.8f, 0.8f), V(0.9f, 0.9f, 0.9f), 0.2f});
    // Animated fog pairwise temporal MIS: changing scatter, extinction, and phase g between frames
    for (const bool enclosed : {false, true}) {
        const Medium fog0 = {V(0.4f, 0.4f, 0.4f), V(0.5f, 0.5f, 0.5f), 0.3f};
        const Medium fog1 = {V(1.1f, 1.1f, 1.1f), V(1.3f, 1.3f, 1.3f), -0.2f};
        const uint32_t mb = enclosed ? 2u : 3u;
        auto setFog = [&](Medium fog) { buildScene(enclosed, mb, false, fog); };
        setFog(fog0);
        const Domain dom = makeDomain();
        const int N = 16384;
        double ref_sum = 0, mis_sum = 0, diff_sum = 0, diff2_sum = 0;
        int rc_kept = 0, bad_rad = 0;
        for (int i = 0; i < N; i++) {
            setFog(fog0);
            Reservoir s0 = {}; s0.seed = hash(300000u + uint32_t(i));
            Selection sel0 = {}; sel0.random_state = hash(400000u + uint32_t(i));
            walk_hook(dom, s0, false, 1.0f, &sel0);
            Reservoir r0 = sel0.r;
            if (sel0.w_sum > 0.0f && r0.f.x > 0.0f) r0.w = sel0.w_sum / r0.f.x;
            setFog(fog1);
            Reservoir s1 = {}; s1.seed = hash(500000u + uint32_t(i));
            Selection sel1 = {}; sel1.random_state = hash(600000u + uint32_t(i));
            walk_hook(dom, s1, false, 1.0f, &sel1);
            Reservoir r1 = sel1.r;
            if (sel1.w_sum > 0.0f && r1.f.x > 0.0f) r1.w = sel1.w_sum / r1.f.x;
            Selection sh01_sel = {}; sh01_sel.r = r0;
            const Shift s01 = r0.w > 0.0f ? walk_hook(dom, r0, true, 1.0f, &sh01_sel) : Shift{};
            if (s01.f.x > 0.0f) {
                if (((r0.path >> 10) & 3u) == 1u) rc_kept++;
                if (!std::isfinite(sh01_sel.r.radiance.x)) bad_rad++;
            }
            setFog(fog0);
            Selection sh10_sel = {}; sh10_sel.r = r1;
            const Shift s10 = r1.w > 0.0f ? walk_hook(dom, r1, true, 1.0f, &sh10_sel) : Shift{};
            const double ref = r1.w > 0.0f ? double(r1.w) * r1.f.x : 0.0;
            const double m_prev = s01.f.x > 0.0f ? double(r0.w) * s01.f.x * r0.f.x / (r0.f.x + s01.f.x) : 0.0;
            const double m_curr = r1.w > 0.0f ? double(r1.w) * r1.f.x * (s10.f.x > 0.0f ? r1.f.x / (r1.f.x + s10.f.x) : 1.0) : 0.0;
            const double mis = m_prev + m_curr;
            const double d = mis - ref;
            ref_sum += ref, mis_sum += mis, diff_sum += d, diff2_sum += d * d;
        }
        const double ref_mean = ref_sum / N, mis_mean = mis_sum / N, off = diff_sum / N;
        const double se = sqrt(fmax(0.0, diff2_sum / N - off * off) / N);
        const bool ok = rc_kept > 300 && bad_rad == 0 && fabs(off) < 4 * se;
        failed += !ok;
        printf("fog full_suffix animated MIS (%s): ref %.5f, mis %.5f, off %+.5f +- %.5f (rc_kept=%d, bad_rad=%d)%s\n",
            enclosed ? "clear shell" : "open fog", ref_mean, mis_mean, off, se, rc_kept, bad_rad, ok ? "" : "  FAILED");
    }
    return failed;
}

// FK #332: coatOn and grooved kinds must not clobber sky_on before END_SKY full_suffix checks
static int testCoatSkySuffixReplay() {
    const Material diffuse = {scaled(ONE, 0.8f), ZERO, 1, 0, 0, 1, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    Material coated = diffuse;
    coated.coat = 1.0f, coated.coat_roughness = 0.25f, coated.coat_ior = 1.5f, coated.coat_tint = ONE;
    const V cam(0, 0, 1), down(0, 0, -1);
    int failed = 0;
    cam_fog = {ZERO, ZERO, 0}, outside = {ZERO, ZERO, 0}, max_bounces = 3, mapped_sky = true;
    for (const int mode : {0, 1, 2}) {
        relief_on = mode == 2, world_reads_path = mode == 2;
        balls = {{V(0, 0, -2), 2.0f, diffuse, false, {ZERO, ZERO, 0}},
                 {V(1.5f, 0, 0.3f), 1.0f, mode == 1 ? coated : diffuse, false, {ZERO, ZERO, 0}}};
        const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, down}, true, 1e30f, false,
            {Vector<float, 2>(0, 0), 0xFFFFFFFFu, 0, 0, 0}, false);
        const Domain dom{cam, cam + scaled(down, h.distance), h, 0.0f};
        const int N = 16384;
        int sky_rc = 0, dropped = 0;
        double diff_sum = 0, diff2_sum = 0;
        for (int i = 0; i < N; i++) {
            Reservoir s0 = {}; s0.seed = hash(700000u + uint32_t(i));
            Selection sel0 = {}; sel0.random_state = hash(800000u + uint32_t(i));
            walk_hook(dom, s0, false, 1.0f, &sel0);
            Reservoir r0 = sel0.r;
            if (sel0.w_sum > 0.0f && r0.f.x > 0.0f) r0.w = sel0.w_sum / r0.f.x;
            Reservoir s1 = {}; s1.seed = hash(900000u + uint32_t(i));
            Selection sel1 = {}; sel1.random_state = hash(1000000u + uint32_t(i));
            walk_hook(dom, s1, false, 1.0f, &sel1);
            Reservoir r1 = sel1.r;
            if (sel1.w_sum > 0.0f && r1.f.x > 0.0f) r1.w = sel1.w_sum / r1.f.x;
            Selection sh01_sel = {}; sh01_sel.r = r0;
            const Shift s01 = r0.w > 0.0f ? walk_hook(dom, r0, true, 1.0f, &sh01_sel) : Shift{};
            if (r0.w > 0.0f && ((r0.path >> 10) & 3u) == 1u && ((r0.path >> 12) & 7u) == 4u) {
                sky_rc++;
                if (!(s01.jac > 0.0f) || !(s01.f.x > 0.0f)) dropped++;
            }
            Selection sh10_sel = {}; sh10_sel.r = r1;
            const Shift s10 = r1.w > 0.0f ? walk_hook(dom, r1, true, 0.0f, &sh10_sel) : Shift{};
            const double ref = r1.w > 0.0f ? double(r1.w) * r1.f.x : 0.0;
            const double m_prev = s01.f.x > 0.0f ? double(r0.w) * s01.f.x * r0.f.x / (r0.f.x + s01.f.x) : 0.0;
            const double m_curr = r1.w > 0.0f ? double(r1.w) * r1.f.x * (s10.f.x > 0.0f ? r1.f.x / (r1.f.x + s10.f.x) : 1.0) : 0.0;
            const double d = (m_prev + m_curr) - ref;
            diff_sum += d, diff2_sum += d * d;
        }
        const double off = diff_sum / N, se = sqrt(fmax(0.0, diff2_sum / N - off * off) / N);
        const bool ok = sky_rc > 100 && dropped == 0 && fabs(off) < 4 * se;
        failed += !ok;
        printf("sky_on full_suffix (%s): %d/%d dropped, MIS off %+.5f +- %.5f (z=%+.2f)%s\n",
            mode == 0 ? "uncoated ctrl" : mode == 1 ? "coated" : "grooved kinds",
            dropped, sky_rc, off, se, se > 0 ? off / se : 0.0, ok ? "" : "  FAILED");
    }
    relief_on = false, world_reads_path = false;
    return failed;
}

static int testHomogFillingTag() {
    const uint32_t NONE = 0xFFFFFFFFu, FILL_HOMOG = 0x80000000u, INNER = 42u | FILL_HOMOG, OUTER = 7u | FILL_HOMOG;
    const Material diffuse = {scaled(ONE, 0.8f), ZERO, 1, 0, 0, 1, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    const Material clear = {ONE, ZERO, 0, 0, 1, 1, ONE, ONE, 1, ZERO, ZERO, 0.5f, 0, 0, ZERO};
    const V down(0, 0, -1);
    int failed = 0;
    auto makeDomain = [&](V cam) {
        const Hit h = HookScene_traverseInstanceBVH_0(Ray{cam, down}, true, 1e30f, false,
            {Vector<float, 2>(0, 0), NONE, 0, 0, 0}, false);
        return Domain{cam, cam + scaled(down, h.distance), h, 0.0f};
    };
    auto runCase = [&](const char* label, V cam, bool enter, Medium vol) {
        auto setup = [&](bool tagged, bool varying) {
            balls.clear();
            const uint32_t k_in = tagged ? INNER : NONE, k_out = tagged ? OUTER : NONE;
            if (enter) {
                balls.push_back({V(0, 0, -2), 1.5f, clear, true, vol, k_in});
                balls.push_back({V(0, 0, -2), 0.5f, diffuse, false, {ZERO, ZERO, 0}});
                cam_fog = {ZERO, ZERO, 0}, outside = {ZERO, ZERO, 0}, cam_fills = NONE, out_fills = NONE;
            } else {
                balls.push_back({ZERO, 1.0f, clear, true, vol, k_in});
                balls.push_back({V(0, 0, -3), 0.5f, diffuse, false, {ZERO, ZERO, 0}});
                cam_fog = vol, outside = {ZERO, V(0.2f, 0.3f, 0.4f), 0}, cam_fills = k_in, out_fills = k_out;
            }
            max_bounces = 1, mapped_sky = true, shadowless_used = tagged, varying_used = varying;
        };
        const int N = 64;
        V ref[N];
        setup(false, false);
        const Domain dom = makeDomain(cam);
        expected_shadow_filling = 0u;
        for (int i = 0; i < N; i++) {
            Reservoir sr = {}; sr.seed = hash(700000u + uint32_t(i));
            Selection sel = {}; sel.random_state = hash(800000u + uint32_t(i));
            walk_hook(dom, sr, false, 1.0f, &sel);
            ref[i] = sel.r.f;
        }
        for (const bool varying : {false, true}) {
            setup(true, varying);
            majorant_calls = medium_at_calls = shadow_calls = shadow_filling_mismatch = 0;
            expected_shadow_filling = enter ? INNER : OUTER;
            int bit_diff = 0, nonzero = 0;
            for (int i = 0; i < N; i++) {
                Reservoir sr = {}; sr.seed = hash(700000u + uint32_t(i));
                Selection sel = {}; sel.random_state = hash(800000u + uint32_t(i));
                walk_hook(dom, sr, false, 1.0f, &sel);
                if (sel.r.f.x > 0.0f) nonzero++;
                if (sel.r.f.x != ref[i].x || sel.r.f.y != ref[i].y || sel.r.f.z != ref[i].z) bit_diff++;
            }
            const bool ok = shadow_calls > 10 && shadow_filling_mismatch == 0 && majorant_calls == 0
                && medium_at_calls == 0 && bit_diff == 0 && nonzero > 0;
            failed += !ok;
            printf("homog filling tag %s (varying=%d): shadows=%d wrong=%d track=%d/%d diff=%d%s\n",
                label, int(varying), shadow_calls, shadow_filling_mismatch, majorant_calls, medium_at_calls,
                bit_diff, ok ? "" : "  FAILED");
        }
    };
    runCase("enter absorb", V(0, 0, 1), true, {ZERO, V(0.5f, 1.0f, 1.5f), 0.0f});
    runCase("leave outsideFills", ZERO, false, {ZERO, V(0.4f, 0.8f, 1.2f), 0.0f});
    runCase("enter scatter", V(0, 0, 1), true, {V(0.6f, 0.8f, 0.7f), V(0.9f, 1.2f, 1.4f), 0.2f});
    for (const bool varying : {false, true}) {
        shadowless_used = true, varying_used = varying, majorant_calls = medium_at_calls = 0;
        const Medium m = {V(0.3f, 0.5f, 0.4f), V(0.7f, 1.1f, 1.5f), 0.0f};
        uint32_t s0 = 12345u, s1 = 12345u;
        V g0 = ZERO, g1 = ZERO;
        const V p_ref = passing_hook(m, Vector<uint32_t, 2>(NONE, NONE), ZERO, down, 0.25f, 1.75f, &s0, MediumRay{}, false, &g0);
        const V p_tag = passing_hook(m, Vector<uint32_t, 2>(INNER, NONE), ZERO, down, 0.25f, 1.75f, &s1, MediumRay{}, false, &g1);
        const bool ok = p_tag.x == p_ref.x && p_tag.y == p_ref.y && p_tag.z == p_ref.z
            && majorant_calls == 0 && medium_at_calls == 0 && s0 == s1;
        failed += !ok;
        printf("homog filling tag passing (varying=%d): track=%d/%d%s\n", int(varying), majorant_calls,
            medium_at_calls, ok ? "" : "  FAILED");
    }
    shadowless_used = varying_used = mapped_sky = false;
    out_fills = cam_fills = NONE, expected_shadow_filling = 0u;
    cam_fog = {ZERO, ZERO, 0.0f}, outside = {V(0.3f, 0.3f, 0.3f), V(0.7f, 0.7f, 0.7f)};
    return failed;
}

static int testVolumePhases() {
    auto pack = [](int k, float a, float b) {
        const float y = k == 4 ? fmaxf(b, 0.0f) : fmaxf(b - 1.0f, 1e-3f);
        const uint32_t hi = uint32_t(fminf(fmaxf((k == 4 ? (a / 0.999f + 1.0f) * 8190.0f : a / 0.499f * 16380.0f)
            + 0.5f, 0.0f), 16380.0f)), lo = uint32_t(fminf(fmaxf(y / (y + (k == 4 ? 1.0f : 0.5f)) * 16380.0f + 0.5f,
            0.0f), 16379.0f));
        return std::bit_cast<float>((k == 4 ? 0x50000000u : 0x60000000u) | (hi << 14u) | lo);
    };
    const float ff = pack(5, 0.0183f, 1.33f), gs[] = {2.0f, -2.05f, -7.0f, pack(4, 0.0f, 500.0f),
        pack(4, 0.01f, 10.0f), pack(4, 0.5f, 1.0f), pack(5, 0.1f, 1.33f), pack(5, 0.25f, 1.5f)};
    int failed = 0;
    const V dir(0.36f, 0.48f, 0.8f);
    for (const float g : gs) {
        double norm = 0.0, m1 = 0.0, m2 = 0.0, s1 = 0.0, s2 = 0.0;
        int bad = 0;
        for (int i = 0; i < 4000; i++) {
            const double t = (i + 0.5) / 4000.0, s = 2.0 * exp(-15.5 * (1.0 - t)), ds = s * 15.5 / 4000.0;
            const float p = phaseHG_0(g, float(1.0 - s));
            if (!std::isfinite(p) || p < 0.0f) bad++;
            const double w = 2.0 * M_PI * p * ds;
            norm += w, m1 += w * (1.0 - s), m2 += w * (1.0 - s) * (1.0 - s);
        }
        for (uint32_t i = 0; i < 20000; i++) {
            float pdf = 0.0f;
            const V w = samplePhase_0(g, dir, (i + 1u) * 2654435761u, &pdf);
            const float mu = dot_0(dir, w), ref = phaseHG_0(g, mu);
            if (!std::isfinite(pdf) || !(pdf > 0.0f)
                || (mu < 0.999f && fabsf(pdf - ref) > 2e-3f * fmaxf(ref, 1.0f))) bad++;
            s1 += mu, s2 += double(mu) * mu;
        }
        const bool fail = bad != 0 || fabs(norm - 1.0) > 0.02 || fabs(s1 / 20000.0 - m1) > 0.015
            || fabs(s2 / 20000.0 - m2) > 0.015;
        if (fail) printf("  phase g=%g bad=%d norm=%.4f m1=%.4f/%.4f m2=%.4f/%.4f\n", g, bad, norm, s1 / 20000.0, m1,
            s2 / 20000.0, m2);
        failed += fail;
    }
    const float h = 1.5f * 0.33f * 0.33f, p0 = phaseHG_0(ff, 1.0f - h * 0.985f), p1 = phaseHG_0(ff, 1.0f - h * 1.015f),
        pm = phaseHG_0(ff, 1.0f - h * 1.004f), pi_r = float(3.0 / (16.0 * M_PI));
    failed += fabsf(phaseHG_0(2.0f, 0.0f) - pi_r) > 1e-5f || fabsf(phaseHG_0(2.0f, 1.0f) - 2.0f * pi_r) > 1e-5f
        || fabsf(pm / (p0 + (p1 - p0) * (0.019f / 0.03f)) - 1.0f) > 0.05f;
    printf("volume phases: %d failed%s\n", failed, failed ? "  FAILED" : "");
    return failed;
}

int main() {
    using V = Vector<float, 3>;
    const V up(0, 0, 1), ZERO(0, 0, 0), ONE(1, 1, 1);
    const unsigned NONE = 0xFFFFFFFFu, FILLS = 7, AIR = 3;
    const Medium carried = {V(0.1f, 0.1f, 0.1f), V(0.2f, 0.2f, 0.2f)}, volume = {V(1, 2, 3), V(4, 5, 6)};
    int cases = 0, differ = 0;
    for (const bool encloses : {false, true})
        for (const float arriving : {-1.0f, 1.0f})  // Along -f (entering a volume behind f) or along f (leaving it)
            for (const float facing : {-1.0f, 1.0f})  // The faced normal g = facing f
                for (int k = 0; k < 16; k++) {
                        const float a = 0.4f * k;
                        const V f = up, g(0, 0, facing), in(0.6f, 0, 0.8f * arriving);
                        const V dir(cosf(a), 0, sinf(a));
                        Surface surface = {up, f, 1e-4f, {ONE, ZERO, 1, 0, 0, 1, ZERO, ONE, 1}, false, 0, 1,
                            encloses, volume, FILLS};
                        Medium medium = carried;
                        Hit hit = {};
                        const MediumSides sides = mediumSides_0(&surface, surface.geometry_n, &medium,
                            Vector<uint32_t, 2>(AIR, 0xFFFFFFFFu), in, &hit);
                        const bool front = (dot_0(dir, g) > 0.0f) == (dot_0(g, f) > 0.0f);
                        const Medium left = front ? sides.front : sides.behind;
                        const unsigned filling = front ? sides.fillings.z : sides.fillings.x;
                        // sides[0] behind g, sides[1] in front of it
                        Medium fcpt[2] = {carried, carried};
                        unsigned fill[2] = {AIR, AIR};
                        if (encloses) {
                            const bool back = dot_0(g, f) < 0, ahead = dot_0(g, f) > 0;
                            fcpt[back] = volume, fill[back] = FILLS;
                            if (dot_0(in, f) > 0) fcpt[ahead] = outside, fill[ahead] = NONE;
                        }
                        const unsigned i = dot_0(dir, g) > 0;
                        cases++, differ += left.scatter.x != fcpt[i].scatter.x
                            || left.extinction.z != fcpt[i].extinction.z || filling != fill[i];
                    }
    int turns = 0;
    for (const float transmission : {0.0f, 1.0f})
        for (int k = 0; k < 16; k++) {
            const float a = 0.4f * k;
            Surface s = {up, up, 1e-4f, {ONE, ZERO, 1, 0, transmission, 1.5f, ZERO, ONE, 1}, false, 0, 1, false,
                {ZERO, ZERO}, NONE};
            const V in(cosf(a), 0, sinf(a));
            const bool turned = facingSign(s.material.transmission, s.geometry_n, in) < 0;
            facingRay_0(&s, in);
            const V g = s.geometry_n, back = turned ? V(-g.x, -g.y, -g.z) : g;
            turns += back.z != up.z;
        }
    printf("media: %d of %d sides left into differ from flex-cuda-pt's, %d of 32 faces rebuilt wrong%s\n", differ,
        cases, turns, differ || turns ? "  FAILED" : "");
    const int suffix_failed = testFogSuffixReplay() + testCoatSkySuffixReplay();
    const int homog_failed = testHomogFillingTag();
    const int phase_failed = testVolumePhases();
    return differ != 0 || turns != 0 || suffix_failed != 0 || homog_failed != 0 || phase_failed != 0;
}
