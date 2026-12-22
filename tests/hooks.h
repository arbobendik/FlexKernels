// The constant hooks, called by name from the generated CPU code
bool fcptVaryingUsed(), fcptHairUsed(), fcptDispersionUsed(), fcptFogSkyUsed(), fcptLampsUsed(), fcptShadowFirst(), fcptWorldReadsPath(),
    fcptFlagsEscapes(), fcptSceneUnchanged(), fcptPreviousScenes(), fcptTemporalQueued(), fcptRegenerates(),
    fcptCameraMediaUsed(), fcptMediaUsed(), fcptManifoldUsed(), fcptReservoirsKept(),
    fcptRoughGlassUsed(), fcptPassesSeen(), fcptSubsurfaceUsed();
// The answers of a test that says nothing else
__attribute__((weak)) bool fcptPassesSeen() { return false; }
__attribute__((weak)) bool fcptSubsurfaceUsed() { return false; }
__attribute__((weak)) bool fcptFogSkyUsed() { return true; }
