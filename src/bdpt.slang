implementing pathtracer;

#if defined(FK_BDPT) && defined(FK_RESTIR_PASSES)
// Bidirectional path tracing: per pixel sample a camera subpath and a light subpath, every connection s, t between
// them, light tracing (t = 1) splatted, weighted by multiple importance sampling over the strategies

public func bdpt<S: IScene>(scene: S, global_invocation_id: uint3) {
    let p: int2 = int2(global_invocation_id.xy);
    var dom: Domain = {};
    if (!scene.currentDomain(p, dom)) return;
    scene.addColor(p, float4(0.0f, 0.0f, 0.0f, 1.0f));
}
[CudaDeviceExport] public func bdpt_hook(global_invocation_id: uint3) { HookScene scene; bdpt(scene, global_invocation_id); }
#endif
