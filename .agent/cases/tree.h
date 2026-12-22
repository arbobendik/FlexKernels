// Median-split boxes over the mesh; candidates of a ray up to far, every triangle of each leaf it meets
struct TreeNode { V lo, hi; int first, count, right; };
static std::vector<TreeNode> tree; static std::vector<uint32_t> tree_ids;
static int treeBuild(int first, int count) {
    const int me = tree.size(); tree.push_back({V(1e9f, 1e9f, 1e9f), V(-1e9f, -1e9f, -1e9f), first, count, 0});
    V lo(1e9f, 1e9f, 1e9f), hi(-1e9f, -1e9f, -1e9f);
    for (int i = first; i < first + count; i++) for (const V& p : mesh[tree_ids[i]].p) for (int a = 0; a < 3; a++)
        lo[a] = fminf(lo[a], p[a]), hi[a] = fmaxf(hi[a], p[a]);
    for (int a = 0; a < 3; a++) { const float e = 1e-5f * (1 + fabsf(lo[a]) + fabsf(hi[a])); lo[a] -= e, hi[a] += e; }
    tree[me].lo = lo, tree[me].hi = hi;
    if (count <= 4) return me;
    int ax = 0; for (int a = 1; a < 3; a++) if (hi[a] - lo[a] > hi[ax] - lo[ax]) ax = a;
    std::nth_element(tree_ids.begin() + first, tree_ids.begin() + first + count / 2, tree_ids.begin() + first + count, [&](uint32_t x, uint32_t y) {
        return mesh[x].p[0][ax] + mesh[x].p[1][ax] + mesh[x].p[2][ax] < mesh[y].p[0][ax] + mesh[y].p[1][ax] + mesh[y].p[2][ax]; });
    treeBuild(first, count / 2); const int r = treeBuild(first + count / 2, count - count / 2);
    tree[me].right = r, tree[me].count = 0; return me;
}
static void treeMake() { tree.clear(), tree_ids.clear(); for (uint32_t i = 0; i < mesh.size(); i++) tree_ids.push_back(i); if (!mesh.empty()) treeBuild(0, mesh.size()); }
static int treeCandidates(V o, V d, float far, uint32_t* out) {
    int n = 0, stack[64], top = 0; stack[top++] = 0;
    const V inv(1 / d.x, 1 / d.y, 1 / d.z);
    while (top) { const TreeNode& t = tree[stack[--top]]; float a = 0, b = far;
        for (int k = 0; k < 3; k++) { const float p = (t.lo[k] - o[k]) * inv[k], q = (t.hi[k] - o[k]) * inv[k]; a = fmaxf(a, fminf(p, q)), b = fminf(b, fmaxf(p, q)); }
        if (a > b) continue;
        if (t.count) for (int i = 0; i < t.count; i++) out[n++] = tree_ids[t.first + i];
        else stack[top++] = t.right, stack[top++] = int(&t - tree.data()) + 1; }
    return n;
}
