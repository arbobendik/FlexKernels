SLANG_VERSION ?= 2026.19
SLANG_PATH ?= .deps/slang-$(SLANG_VERSION)
SLANGC ?= $(SLANG_PATH)/bin/slangc
# -g2 keeps statements Slang would fold, warning 30081 (implicit conversion) fails the build
SLANGFLAGS = -line-directive-mode none -g2 -warnings-as-errors 30081
ACTIONLINT_VERSION ?= 1.7.7
ACTIONLINT ?= .deps/actionlint
SOURCE = src/bsdf.slang src/walk.slang src/noise.slang src/bdpt.slang
NVCC ?= nvcc
# compile-cuda on a machine without an NVIDIA card, told so by its caller, never found out here
CUDA_TEST = test-cuda
# Golden source
FLEXLIGHT ?= ../FlexLight
WGSL_REFERENCE ?= $(FLEXLIGHT)/src/flexlight/webgpu/shaders/pathtracer-compute.wgsl

all: build/cuda-restir/noise.cuh build/cuda-restir/noise.cpp \
	build/cuda-restir/noise-start.spv build/cuda-restir/noise-sweep.spv \
	build/wgsl/pathtracer.wgsl build/glsl/pathtracer.glsl \
	build/cuda-restir/pathtracer.cuh build/wgsl-restir/pathtracer.wgsl \
	build/cuda-restir/pathtracer.slang-module build/cuda-restir/passes.cuh build/cuda-restir/regen.cuh \
	build/cuda-restir/wave.cuh

# The bidirectional walk alone, a module of its own a consumer compiles only where it is the integrator
build/cuda-restir/bdpt.cuh: SLANGFLAGS += -DFK_RESTIR=1 -DFK_RESTIR_PASSES=1 -DFK_RAYGEN_PASSES=1 -DFK_REGEN_ALONE=1 \
	-DFK_HAIR=1 -DFK_TOON=1 -DFK_BDPT=1
build/cuda-bdpt/pathtracer.slang-module: MODULEFLAGS = -DFK_RESTIR=1 -DFK_HAIR=1 -DFK_TOON=1 -DFK_RESTIR_PASSES=1 \
	-DFK_BDPT=1

# ReSTIR variants
build/cuda-restir/pathtracer.cuh build/wgsl-restir/pathtracer.wgsl: SLANGFLAGS += -DFK_RESTIR=1
build/cuda-restir/pathtracer.cuh: SLANGFLAGS += -DFK_RESTIR_PASSES=1 -DFK_RAYGEN_PASSES=1
# The regenerating walk and initial pass alone, a module of their own
build/cuda-restir/regen.cuh: SLANGFLAGS += -DFK_RESTIR=1 -DFK_RESTIR_PASSES=1 -DFK_RAYGEN_PASSES=1 \
	-DFK_REGEN=1 -DFK_REGEN_ALONE=1 -DFK_HAIR=1 -DFK_TOON=1
# The wavefront walk and its entry alone, a module of its own that a consumer compiles only where it wants waves
build/cuda-restir/wave.cuh: SLANGFLAGS += -DFK_RESTIR=1 -DFK_RESTIR_PASSES=1 -DFK_RAYGEN_PASSES=1 \
	-DFK_REGEN=1 -DFK_REGEN_ALONE=1 -DFK_HAIR=1 -DFK_TOON=1 -DFK_WAVE=1 -DFK_WAVE_ALONE=1
build/cuda-restir/passes.cuh: SLANGFLAGS += -DFK_RESTIR=1 -DFK_RESTIR_PASSES=1 -DFK_PASS_KERNELS=1
build/cuda-restir/pathtracer.slang-module: MODULEFLAGS = -DFK_RESTIR=1 -DFK_HAIR=1 \
	-DFK_TOON=1 -DFK_RESTIR_PASSES=1
build/cuda/pathtracer.cuh build/cuda-restir/pathtracer.cuh build/cpp/pathtracer.cpp build/cpp-restir/pathtracer.cpp \
		build/cpp-passes/pathtracer.cpp: SLANGFLAGS += -DFK_HAIR=1
build/cuda/pathtracer.slang-module: MODULEFLAGS = -DFK_HAIR=1
build/cuda-restir/pathtracer.cuh build/cpp/pathtracer.cpp build/cpp-restir/pathtracer.cpp \
		build/cpp-passes/pathtracer.cpp: SLANGFLAGS += -DFK_TOON=1
build/wgsl-restir/pathtracer.wgsl: SLANGFLAGS += -DFK_RESTIR_PASSES=1
build/restir-passes/pathtracer.slang-module: MODULEFLAGS = -DFK_RESTIR=1 -DFK_RESTIR_PASSES=1

# Prelude included by name, Matrix renamed SlangMatrix
# In a wave the walk without ReSTIR (walkPaths_1) is written into the callable and the one with it called, as NVVM writes
# in but one of the two, by chance the other; the regenerating walk into its callable too, which past some size NVVM calls
# and the plain one into each of its two, of which neither then compiles the other's part: one generates, one replays.
# So is the wave, and a mix's lobes into its walks, which kept the surface in memory to hand its address
# Functions that take a surface or a material whole, bdpt's, emissionPass and occluderTransmittance, are FK_WHOLE, by
# which a consumer may have them written into their callers: past 128 bytes NVVM reads one through its parameter's
# address, which small OptiX programs lose
build/cuda/pathtracer.cuh build/cuda-restir/pathtracer.cuh build/cuda-restir/passes.cuh build/cuda-restir/regen.cuh \
		build/cuda-restir/wave.cuh build/cuda-restir/bdpt.cuh: \
		$(SOURCE) $(SLANGC)
	mkdir -p $(@D)
	$(SLANGC) $(SLANGFLAGS) $< -target cuda -o $@
	sed -i 's|^#include ".*/slang-cuda-prelude.h"|#pragma once\n#define Matrix SlangMatrix\n#include "slang-cuda-prelude.h"|' $@
	sed -i -E 's/^__device__ (float3  (reflected|refracted)Half)\(/__device__ __forceinline__ \1(/' $@
	sed -i -E 's/^__device__ (Weights lobeWeights)\(/__device__ __forceinline__ \1(/' $@
	sed -i -E 's/^__device__ (Facets (draw|path)Facets)\(/__device__ __forceinline__ \1(/' $@
	sed -i -E 's/^__device__ (ToonProfile toonProfile|SheenProfile sheenProfile)\(/__device__ __forceinline__ \1(/' $@
	sed -i -E 's/^__device__ (float (toonP|toonIntegral))\(/__device__ __forceinline__ \1(/' $@
	sed -i -E 's/^__device__ (float3  (diffuse|refract|reflect|sheenVelvet|toon)BSDF)\(/__device__ __forceinline__ \1(/' $@
	sed -i -E 's/^static __device__ (float3 +diffuseOf_[0-9]+|SampleBSDF +diffuseSampleOf_[0-9]+)\(/static __device__ __forceinline__ \1(/' $@
	sed -i -E 's/^__device__ (SampleBSDF [a-zA-Z]+Sample|float [a-zA-Z]+PDF)\(/__device__ __forceinline__ \1(/' $@
	sed -i -E 's/^__device__ (void BSDF|SampleBSDF sampleBSDF|bool bouncesOn|float (leavingChance|glassLeaving))\(/__device__ __forceinline__ \1(/' $@
	sed -i -E 's/^__device__ (float3  sampleHalfVector)\(/__device__ __forceinline__ \1(/' $@
	sed -i -E 's/^#pragma once$$/#pragma once\n#ifndef FK_WHOLE\n#define FK_WHOLE(otherwise) otherwise\n#endif/; s/^(static )?__device__ (float3  (emissionPass|occluderTransmittance)\()/\1__device__ FK_WHOLE() \2/' $@
	case $@ in */bdpt.cuh) sed -i -E '/ ((skyColor|skyLit|mixLobes|closures[A-Za-z]+|manifold[A-Za-z]+|bdpt[A-Za-z]+|metalUnder|metalShare|metalReflected|layersLight(Slow)?|layersMean|reliefOn|reliefToward|coatOn|filmFresnel)_0|manifoldOffer[A-Za-z]+_[01]|bounceOn_[01])\(/!s/^static __device__ __noinline__ /static __device__ /' $@; \
		sed -i -E 's/^static __device__ __noinline__ (.* bdpt(Terms|Density|WalkedSky|Onward|Bounced)(Clear)?_0\()/static __device__ FK_WHOLE(__noinline__) \1/; s/^(static )?__device__ (.* bdptSurfaceNee_0\()/\1__device__ FK_WHOLE() \2/' $@; \
		sed -i -E '/^static __device__.*(bdptSideDensity|bdptDensity|bdptVertexDensities|bdptGrooved|bdptFactor)_0\(/,/^\}/ s/^([ ]*)for\(;;\)/\1#pragma unroll 1\n\1for(;;)/' $@;; \
		*) sed -i -E '/ ((skyColor|skyLit|mixLobes|closures[A-Za-z]+|manifold[A-Za-z]+|metalUnder|metalShare|metalReflected|layersLight(Slow)?|layersMean|reliefOn|reliefToward|coatOn|filmFresnel)_0|manifoldOffer[A-Za-z]+_[01]|bounceOn_[01])\(/!s/^static __device__ __noinline__ /static __device__ /' $@;; esac
	sed -i -E 's/^static __device__ (TreeSample sampleLightTree_0|float3  lightSeen_0)\(/static __device__ __forceinline__ \1(/' $@
	sed -i -E 's/^static __device__ (SkySample sampleSky_0)\(/static __device__ __forceinline__ \1(/' $@
	sed -i -E 's/^__device__ (float3  manifold_hook|bool manifold_refound_hook)\(/static __device__ \1(/' $@
	sed -i -E 's/^__device__ (__noinline__ float3  glassToward)\(/static __device__ \1(/' $@
	case $@ in *-restir/*) sed -i -E 's/^__device__ (float childShare|uint pickChild|float importance)\(/__device__ __forceinline__ \1(/' $@;; esac
	case $@ in */pathtracer.cuh|*/regen.cuh) sed -i -E 's/^static __device__ (Shift walkPaths_0)\(/static __device__ __forceinline__ \1(/; s/^__device__ (Shift walk(_regen)?_hook)\(/__device__ __forceinline__ \1(/' $@; \
		case $@ in */pathtracer.cuh) sed -i -E 's/^static __device__ __noinline__ (void mixLobes_0)\(/static __device__ __forceinline__ \1(/' $@;; esac;; \
		*/wave.cuh) sed -i -E 's/^static __device__ (__noinline__ )?(void wave_[0-9]+)\(/static __device__ __forceinline__ \2(/; s/^__device__ (void wave_hook)\(/__device__ __forceinline__ \1(/; s/^static __device__ (__noinline__ )?((float3  (facetsToward_0|glassToward)|SampleBSDF bounceOn_[01]|void mixLobes_0)\()/static __device__ __forceinline__ \2/' $@;; esac
	echo '#undef Matrix' >> $@
	case '$(SLANGFLAGS)' in *-DFK_WAVE=1*) sed -i '1i #define FK_WAVE 1' $@; \
		sed -i -E 's/^static __device__ (Shift walkPaths_0)\(/static __device__ __noinline__ \1(/; s/^static __device__ (Shift walkPaths_1)\(/static __device__ __forceinline__ \1(/' $@;; esac

build/wgsl/pathtracer.wgsl build/wgsl-restir/pathtracer.wgsl: $(SOURCE) $(SLANGC)
	mkdir -p $(@D)
	$(SLANGC) $(SLANGFLAGS) $< -target wgsl -o $@

# GLSL ES 3.00 without the version and layout lines and the entry point
build/glsl/pathtracer.glsl: src/glsl.slang $(SOURCE) $(SLANGC)
	mkdir -p build/glsl
	$(SLANGC) $(SLANGFLAGS) -DFK_NO_CLOSURES=1 $< -entry main -stage fragment -target glsl -o $@
	sed -i -e '/^#version/d' -e '/^layout(row_major)/d' -e '/^layout(location = 0)$$/,/^}$$/d' $@

# The blue-noise tensor's generation, its own compute shaders: noise.cuh and noise.cpp beside the CUDA kernels, the
# CPU's for building it ahead, and SPIR-V of each pass, the tensor at set 0 binding 0,
# size, sweep and colour push constants at 0, 4 and 8
build/cuda-restir/noise.cuh: NOISE_TARGET = cuda
build/cuda-restir/noise.cpp: NOISE_TARGET = cpp
build/cuda-restir/noise.cuh build/cuda-restir/noise.cpp: src/noise.slang $(SLANGC)
	mkdir -p $(@D)
	$(SLANGC) $(SLANGFLAGS) $< -target $(NOISE_TARGET) -o $@
	case $@ in *.cuh) sed -i 's|^#include ".*/slang-cuda-prelude.h"|#pragma once\n#include "slang-cuda-prelude.h"|' $@;; \
		*.cpp) sed -i 's|^#include ".*/slang-cpp-prelude.h"|#include "slang-cpp-prelude.h"|' $@;; esac
build/cuda-restir/noise-start.spv build/cuda-restir/noise-sweep.spv: src/noise.slang $(SLANGC)
	mkdir -p $(@D)
	$(SLANGC) $(SLANGFLAGS) $< -target spirv -stage compute \
		-entry $(if $(findstring start,$@),noiseStart,noiseSweep) -o $@

# The modules leave the blue-noise tensor's SPIR-V read to the module importing them, FK_NOISE_LINKED
build/cuda/noise.slang-module build/cuda-restir/noise.slang-module build/restir-passes/noise.slang-module \
		build/cuda-bdpt/noise.slang-module: \
		src/noise.slang $(SLANGC)
	mkdir -p $(@D)
	$(SLANGC) $< -warnings-as-errors 30081 -DFK_NOISE_LINKED=1 -o $@

build/cuda/pathtracer.slang-module build/cuda-restir/pathtracer.slang-module \
		build/restir-passes/pathtracer.slang-module build/cuda-bdpt/pathtracer.slang-module: $(SOURCE) $(SLANGC) \
		build/cuda/noise.slang-module build/cuda-restir/noise.slang-module build/restir-passes/noise.slang-module \
		build/cuda-bdpt/noise.slang-module
	mkdir -p $(@D)
	$(SLANGC) $< -warnings-as-errors 30081 $(MODULEFLAGS) -DFK_NOISE_LINKED=1 -o $@

# Where a function takes a struct it reads by its address (HELD)
build/cuda-restir/%.cuh build/cpp%.cpp: SLANGFLAGS += -DFK_HELD=1
# The CPU tests' builds: FK_CPU keeps random unexported, as glibc's random() takes its C name there
build/cpp%: SLANGFLAGS += -DFK_CPU=1
build/cpp/pathtracer.cpp: $(SOURCE) $(SLANGC)
	mkdir -p build/cpp
	$(SLANGC) $(SLANGFLAGS) $< -target cpp -o $@

$(SLANGC):
	mkdir -p $(SLANG_PATH)
	curl -sSfL https://github.com/shader-slang/slang/releases/download/v$(SLANG_VERSION)/slang-$(SLANG_VERSION)-linux-x86_64.tar.gz \
		| tar -xz -C $(SLANG_PATH)

# The CPU build without FK_TOON, against which a material without toon must stay bit-identical
build/cpp-untoon/pathtracer.cpp: $(SOURCE) $(SLANGC)
	mkdir -p build/cpp-untoon
	$(SLANGC) $(SLANGFLAGS) -DFK_HAIR=1 $< -target cpp -o $@

build/%-cpu: CXX += -include tests/hooks.h
# The hooks' defaults, weak
build/%/hooks.o: tests/defaults.mjs tests/hooks.h build/%/pathtracer.cpp
	node $< $(@D)/pathtracer.cpp > $(@D)/hooks.cpp
	$(CXX) -std=c++20 -include tests/hooks.h -ffunction-sections -I$(@D) -c $(@D)/hooks.cpp -o $@ && objcopy --weaken $@
build/parity-untoon-cpu: tests/parity.cpp build/cpp-untoon/pathtracer.cpp
	$(CXX) -std=c++20 -O2 -DFK_UNTOON=1 -Ibuild/cpp-untoon $< -o $@

build/parity-cpu: tests/parity.cpp build/cpp/pathtracer.cpp
	$(CXX) -std=c++20 -O2 -Ibuild/cpp $< -o $@

build/albedo-cpu: tests/albedo.cpp build/cpp/pathtracer.cpp
	$(CXX) -std=c++20 -O2 -Ibuild/cpp $< -o $@

build/cpp-restir/pathtracer.cpp: $(SOURCE) $(SLANGC)
	mkdir -p build/cpp-restir
	$(SLANGC) $(SLANGFLAGS) -DFK_RESTIR=1 $< -target cpp -o $@

build/cpp-passes/pathtracer.cpp: $(SOURCE) $(SLANGC)
	mkdir -p build/cpp-passes
	$(SLANGC) $(SLANGFLAGS) -DFK_RESTIR=1 -DFK_RESTIR_PASSES=1 -DFK_REGEN=1 -DFK_WAVE=1 $< -target cpp -o $@

build/cpp-bdpt/pathtracer.cpp: $(SOURCE) $(SLANGC)
	mkdir -p build/cpp-bdpt
	$(SLANGC) $(SLANGFLAGS) -DFK_RESTIR=1 -DFK_RESTIR_PASSES=1 -DFK_HAIR=1 -DFK_TOON=1 -DFK_BDPT=1 $< -target cpp -o $@

# A test's program: its source, the kernels it includes and their hooks' defaults
define PROGRAM
$(CXX) -std=c++20 -O2 -ffunction-sections -fdata-sections -Wl,--gc-sections $(1) -I$(dir $(filter %.o,$^)) $^ -o $@
@echo "$@ leaves to tests/defaults.mjs:" $$(nm -C $@ | sed -nE 's/^\S+ [WV] (HookScene_(\w+)_0|(fcpt\w+))\(.*/\2\3/p' | sort -u)
endef
build/dispersion-cpu build/summing-cpu build/scatternee-cpu build/flight-cpu \
		build/shadowmedia-cpu build/media-cpu build/pathray-cpu build/closures-cpu build/hair-cpu: build/%-cpu: tests/%.cpp build/cpp-restir/hooks.o
	$(PROGRAM)
build/bdpt-cpu build/bundles-cpu: build/%-cpu: tests/%.cpp build/cpp-bdpt/hooks.o
	$(PROGRAM)
build/passes-cpu build/walk-cpu: build/%-cpu: tests/%.cpp build/cpp-passes/hooks.o
	$(PROGRAM)

# BDPT's single strategies, unweighted (FK_BDPT_STRATEGY 1 s = 0 alone, 3 t = 1 alone), each complete
# for a scene of no delta lobes and so against the path tracer
build/cpp-bdpt-s1/pathtracer.cpp build/cpp-bdpt-s3/pathtracer.cpp: \
		build/cpp-bdpt-s%/pathtracer.cpp: $(SOURCE) $(SLANGC)
	mkdir -p $(@D)
	$(SLANGC) $(SLANGFLAGS) -DFK_RESTIR=1 -DFK_RESTIR_PASSES=1 -DFK_HAIR=1 -DFK_TOON=1 -DFK_BDPT=1 \
		-DFK_BDPT_STRATEGY=$* $< -target cpp -o $@

build/bdpt-s1-cpu build/bdpt-s3-cpu: build/bdpt-s%-cpu: tests/bdpt.cpp build/cpp-bdpt-s%/hooks.o
	$(call PROGRAM,-DBDPT_STRATEGY=$*)

build/noise-cpu: tests/noise.cpp build/cuda-restir/noise.cpp
	$(CXX) -std=c++20 -O2 -Ibuild/cuda-restir -I$(SLANG_PATH)/include $< -o $@

build/coverage-cpu: tests/coverage.cpp build/cpp-restir/pathtracer.cpp
	$(CXX) -std=c++20 -O2 -ffunction-sections -fdata-sections -Wl,--gc-sections -Ibuild/cpp-restir \
		-DGENERATED='"build/cpp-restir/pathtracer.cpp"' $< -o $@

build/parity-cuda: tests/parity.cpp build/cuda/pathtracer.cuh
	$(NVCC) -std=c++20 -O2 -DFK_UNTOON=1 -x cu -Ibuild/cuda -I$(SLANG_PATH)/include $< -o $@

# The parity cases' kernel over the module and by the options FlexCudaPT builds its Vulkan renderer with
build/parity.spv: tests/wgsl.mjs build/cuda-restir/pathtracer.slang-module
	node $< --slang > build/parity.slang
	$(SLANGC) -O2 -Ibuild/cuda-restir -warnings-as-errors 30081 build/parity.slang -target spirv -o $@

build/parity-vulkan: tests/vulkan.cpp
	mkdir -p $(@D)
	$(CXX) -std=c++20 -O2 $< -o $@ -lvulkan

$(ACTIONLINT):
	mkdir -p .deps
	curl -sSfL https://github.com/rhysd/actionlint/releases/download/v$(ACTIONLINT_VERSION)/actionlint_$(ACTIONLINT_VERSION)_linux_amd64.tar.gz \
		| tar -xz -C .deps actionlint

.PHONY: all lint test test-cpu test-wgsl compile-cuda test-cuda test-vulkan golden-wgsl clean
lint: $(ACTIONLINT)
	$(ACTIONLINT)

test: test-cpu test-wgsl test-vulkan $(CUDA_TEST)

test-cpu: build/parity-cpu build/parity-untoon-cpu build/albedo-cpu build/coverage-cpu build/noise-cpu \
		build/pathray-cpu build/media-cpu build/shadowmedia-cpu \
		build/flight-cpu build/scatternee-cpu build/walk-cpu build/hair-cpu \
		build/summing-cpu build/passes-cpu build/dispersion-cpu build/closures-cpu \
		build/bdpt-cpu build/bdpt-s1-cpu build/bdpt-s3-cpu build/bundles-cpu
	$< < tests/golden-cuda.txt > build/cpu.txt
	build/parity-untoon-cpu < tests/golden-cuda.txt | cmp - build/cpu.txt
	build/albedo-cpu
	build/coverage-cpu
	build/noise-cpu
	build/pathray-cpu
	build/media-cpu
	build/shadowmedia-cpu
	build/flight-cpu
	build/scatternee-cpu
	build/walk-cpu
	build/hair-cpu
	build/summing-cpu
	build/passes-cpu
	build/dispersion-cpu
	build/closures-cpu
	build/bundles-cpu
	build/bdpt-cpu scene=fhjkm4 spp=128 out=
	# Flat lamps shining within 10 degrees of their normal, where their light paths then all start
	build/bdpt-cpu scene=k rows=default spread=0.03 spp=512 out=
	# Light rays in bundles of 64 seldom light a pixel, but then by many at once: at 128 samples its error is misjudged at 15
	# to 22 of 576 pixels, at 512 at 7, at 2048 at 4 but for 8 of one row
	build/bdpt-cpu scene=acnosuvW7- spp=512 out=
	# Sun, smooth normals, alpha and panes, media, dispersion, Principled walls, cornell.blend, sheen, translucent, toon,
	# coat and soft lamps, limits by kind and passes, rays sampled to a smooth face's wrong side,
	# surfaces scattering and passing rays straight on
	build/bdpt-cpu scene=lpqrtwxyz0123689ACDEFGHIKLMNOPQRTVXYZ+%, spp=128 out=
	# Coplanar fog box on floor (double pullback and single precision) and stacked fog on thin glass
	build/bdpt-cpu scene=^_~{} spp=512 out=
	# Glass clear to shadow rays alone: few paths light a pixel, whose errors 128 samples misjudge at 32 of 576, 2048 at 1
	build/bdpt-cpu scene=B spp=2048 out=
	build/bdpt-cpu scene=JU spp=2048 out=
	build/bdpt-cpu scene=@: spp=2048 out=
	# Two tinted panes that part light a little, past a bounce: a wavelength a path, whose colours 128 samples leave 15 % off
	build/bdpt-cpu scene=S spp=8192 out=
	# Media 4000 off the origin, where light scatters within a rounding of its start: every pixel finite
	build/bdpt-cpu scene=pq mode=bdpt rows=default at=4000 spp=256 out=
	build/bdpt-cpu 'scene=&' spp=512 out=
	build/bdpt-s1-cpu scene=aL spp=256 out=
	build/bdpt-s3-cpu scene=12 spp=256 out=
	# With 3 bundles (b3) scenes get ~1 splat/pixel at 512 spp under t = 1 alone; 2048 converges a, and wide j and l
	build/bdpt-s3-cpu scene=a=: spp=2048 out=
	build/bdpt-s3-cpu scene=jl wide=100 spp=2048 out=
	node tests/compare.mjs tests/golden-cuda.txt build/cpu.txt
	node tests/compare.mjs tests/golden-wgsl.txt build/cpu.txt 58

test-wgsl: build/wgsl/pathtracer.wgsl build/wgsl-restir/pathtracer.wgsl build/parity-cpu
	node tests/parse-wgsl.mjs build/wgsl/pathtracer.wgsl build/wgsl-restir/pathtracer.wgsl
	node tests/wgsl.mjs $< < tests/golden-wgsl.txt > build/wgsl.txt
	build/parity-cpu < tests/golden-wgsl.txt > build/cpu-wgsl.txt
	node tests/compare.mjs build/cpu-wgsl.txt build/wgsl.txt 58

compile-cuda: build/parity-cuda  # Needs no GPU
	@echo "CUDA: compiled, not run"

test-cuda: build/parity-cuda build/parity-cpu
	$< < tests/golden-cuda.txt > build/cuda.txt
	build/parity-cpu < tests/golden-cuda.txt > build/cpu-cuda.txt
	node tests/compare.mjs build/cpu-cuda.txt build/cuda.txt
	node tests/compare.mjs tests/golden-cuda.txt build/cuda.txt
	node tests/compare.mjs tests/golden-wgsl.txt build/cuda.txt 58

test-vulkan: tests/vulkan.slang build/cuda/pathtracer.slang-module build/cuda-restir/pathtracer.slang-module \
		build/restir-passes/pathtracer.slang-module build/parity.spv build/parity-vulkan build/parity-cpu
	spirv-val --target-env vulkan1.3 build/parity.spv
	node tests/wgsl.mjs build/parity.spv build/parity-vulkan < tests/golden-cuda.txt > build/vulkan.txt
	build/parity-cpu < tests/golden-cuda.txt > build/cpu-vulkan.txt
	node tests/compare.mjs build/cpu-vulkan.txt build/vulkan.txt
	# The walk's entries: compile and validate only
	$(SLANGC) -Ibuild/cuda -warnings-as-errors 30081 $< -target spirv -o build/vulkan.spv
	spirv-val --target-env vulkan1.3 build/vulkan.spv
	$(SLANGC) -Ibuild/cuda-restir -DFK_RESTIR=1 -DFK_RESTIR_PASSES=1 -warnings-as-errors 30081 $< \
		-target spirv -o build/vulkan-restir.spv
	spirv-val --target-env vulkan1.3 build/vulkan-restir.spv
	$(SLANGC) -Ibuild/restir-passes -DFK_RESTIR=1 -DFK_RESTIR_PASSES=1 -warnings-as-errors 30081 $< -target spirv \
		-o build/vulkan-passes.spv
	spirv-val --target-env vulkan1.3 build/vulkan-passes.spv

golden-wgsl: tests/wgsl.mjs tests/golden-cuda.txt $(WGSL_REFERENCE)
	node tests/wgsl.mjs $(WGSL_REFERENCE) --flexlight < tests/golden-cuda.txt > tests/golden-wgsl.txt

clean:
	rm -rf build
