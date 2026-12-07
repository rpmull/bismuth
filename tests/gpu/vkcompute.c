// vkcompute runs one SPIR-V compute shader through Vulkan, for the GPU
// half of tests/gpu_test.go. It needs no Vulkan headers: the few types it
// uses are declared here and libvulkan is loaded at run time.
//
//   vkcompute shader.spv entry groups binding...
//
// groups is X, XxY or XxYxZ workgroups. Each binding is in descriptor
// set 0, numbered in order:
//   u:FILE              a uniform buffer holding FILE's bytes
//   s:BYTES:FILL:KIND   a storage buffer of BYTES bytes, filled with FILL
//                       (zero, or ramp: 32-bit word k = (k % 17) * 0.25 - 2.0)
//                       and printed after the dispatch as KIND (f: floats,
//                       i: ints, u: unsigned ints, h: f16s, n: not
//                       printed), one value per line, after "binding N:"
//   b:FILE:KIND         a storage buffer holding FILE's bytes, printed as KIND
//
// The device has every feature it offers on (f16, 8- and 16-bit types and
// storage, subgroup size control, integer dot products, cooperative
// matrices). VKCOMPUTE_SUBGROUP=n asks for subgroups of n invocations;
// a stage whose width is a multiple of its subgroup size runs in full
// subgroups, as std.gfx asks;
// VKCOMPUTE_REPEAT=n times n more dispatches and prints the milliseconds
// each took to stderr; VKCOMPUTE_INFO=1 lists the devices, the one used
// and its subgroup size and features on stderr; VKCOMPUTE_DEVICE=n runs on
// the loader's device n (by default a discrete GPU, as std.gfx picks);
// VKCOMPUTE_NEED=coop exits 77 on a device without cooperative matrices,
// VKCOMPUTE_NEED=coop:MxNxK:A:B:C (types f16 f32 i8 u8 i16 u16 i32 u32,
// C the accumulator's and the result's) on one that doesn't multiply
// that shape and those types (devices differ: RDNA3 multiplies i8 16x16x16,
// NVIDIA 16x16x32).
//
// Exit status 77 means no Vulkan device (the test skips).
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

typedef void *VkHandle;
typedef uint64_t VkND;
typedef int32_t VkResult;
typedef void (*PFN)(void);
typedef PFN (*PFN_GetInstanceProcAddr)(VkHandle, const char *);

typedef struct { int32_t sType; const void *next; const char *app; uint32_t appV; const char *eng; uint32_t engV; uint32_t api; } AppInfo;
typedef struct { int32_t sType; const void *next; uint32_t flags; const AppInfo *app; uint32_t nl; const char *const *l; uint32_t ne; const char *const *e; } InstInfo;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t family; uint32_t count; const float *prio; } QueueInfo;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t nq; const QueueInfo *q; uint32_t nl; const char *const *l; uint32_t ne; const char *const *e; const void *feat; } DevInfo;
typedef struct { uint32_t flags; uint32_t count; uint32_t ts; uint32_t gran[3]; } QueueFamily;
typedef struct { uint32_t flags; uint32_t heap; } MemType;
typedef struct { uint64_t size; uint32_t flags; uint32_t pad; } MemHeap;
typedef struct { uint32_t nt; MemType t[32]; uint32_t nh; uint32_t pad; MemHeap h[16]; } MemProps;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint64_t size; uint32_t usage; int32_t sharing; uint32_t nq; const uint32_t *q; } BufInfo;
typedef struct { uint64_t size; uint64_t align; uint32_t bits; uint32_t pad; } MemReq;
typedef struct { int32_t sType; const void *next; uint64_t size; uint32_t type; } AllocInfo;
typedef struct { int32_t sType; const void *next; uint32_t flags; size_t size; const uint32_t *code; } ModInfo;
typedef struct { uint32_t binding; int32_t type; uint32_t count; uint32_t stages; const void *samplers; } SetBinding;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t n; const SetBinding *b; } SetLayoutInfo;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t ns; const VkND *sets; uint32_t np; const void *pc; } LayoutInfo;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t stage; VkND module; const char *name; const void *spec; } StageInfo;
typedef struct { int32_t sType; const void *next; uint32_t flags; StageInfo stage; VkND layout; VkND base; int32_t baseIndex; } CompInfo;
typedef struct { int32_t type; uint32_t count; } PoolSize;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t maxSets; uint32_t n; const PoolSize *sizes; } PoolInfo;
typedef struct { int32_t sType; const void *next; VkND pool; uint32_t n; const VkND *layouts; } SetAlloc;
typedef struct { VkND buffer; uint64_t offset; uint64_t range; } BufDesc;
typedef struct { int32_t sType; const void *next; VkND set; uint32_t binding; uint32_t elem; uint32_t count; int32_t type; const void *img; const BufDesc *buf; const void *view; } Write;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t family; } CmdPoolInfo;
typedef struct { int32_t sType; const void *next; VkND pool; int32_t level; uint32_t count; } CmdAlloc;
typedef struct { int32_t sType; const void *next; uint32_t flags; const void *inh; } BeginInfo;
typedef struct { int32_t sType; const void *next; uint32_t nw; const VkND *w; const uint32_t *ws; uint32_t nc; const VkHandle *c; uint32_t ns; const VkND *s; } SubmitInfo;

#define CHECK(x) do { VkResult r_ = (x); if (r_ != 0) { fprintf(stderr, "%s failed: %d\n", #x, r_); exit(1); } } while (0)

static PFN_GetInstanceProcAddr gipa;
static VkHandle inst;
#define FN(name, ...) VkResult (*name)(__VA_ARGS__) = (VkResult (*)(__VA_ARGS__))gipa(inst, #name)
#define VFN(name, ...) void (*name)(__VA_ARGS__) = (void (*)(__VA_ARGS__))gipa(inst, #name)

static void *readFile(const char *path, size_t *n) {
	FILE *f = fopen(path, "rb");
	if (!f) { perror(path); exit(1); }
	fseek(f, 0, SEEK_END);
	*n = (size_t)ftell(f);
	fseek(f, 0, SEEK_SET);
	void *p = malloc(*n + 4);
	if (fread(p, 1, *n, f) != *n) { perror(path); exit(1); }
	fclose(f);
	return p;
}

static float halfToFloat(uint16_t h) {
	uint32_t sign = (uint32_t)(h & 0x8000) << 16, exp = (h >> 10) & 31, mant = h & 1023;
	if (exp == 0) { float v = (float)mant * 5.9604645e-8f; return sign ? -v : v; }
	uint32_t w = exp == 31 ? (sign | 0x7f800000 | (mant << 13)) : (sign | ((exp + 112) << 23) | (mant << 13));
	float f;
	memcpy(&f, &w, 4);
	return f;
}

// coopNames are the VkComponentTypeKHRs' names, in order.
static const char *coopNames[] = {"f16", "f32", "f64", "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64"};

// coopType is the VkComponentTypeKHR of a type name, or -1.
static int coopType(const char *t) {
	for (int i = 0; i < 11; i++) {
		if (strcmp(t, coopNames[i]) == 0) return i;
	}
	return -1;
}

static const char *coopName(uint32_t t) { return t < 11 ? coopNames[t] : "?"; }

// coopShape reports whether the device multiplies need's shape and types
// (coop:MxNxK:A:B:C) in a subgroup; it lists what it does run when not.
static int coopShape(VkHandle pd, const char *need, const char *device) {
	unsigned m, n, k;
	char ta[8], tb[8], tc[8];
	if (sscanf(need, "coop:%ux%ux%u:%7[^:]:%7[^:]:%7s", &m, &n, &k, ta, tb, tc) != 6) return 1;
	int a = coopType(ta), b = coopType(tb), c = coopType(tc);
	if (a < 0 || b < 0 || c < 0) { fprintf(stderr, "VKCOMPUTE_NEED=%s: unknown type\n", need); exit(2); }
	typedef struct { int32_t sType; void *next; uint32_t m, n, k, a, b, c, result, sat, scope; } CoopProps;
	FN(vkGetPhysicalDeviceCooperativeMatrixPropertiesKHR, VkHandle, uint32_t *, CoopProps *);
	if (!vkGetPhysicalDeviceCooperativeMatrixPropertiesKHR) return 0;
	uint32_t np = 0;
	vkGetPhysicalDeviceCooperativeMatrixPropertiesKHR(pd, &np, 0);
	CoopProps *ps = calloc(np ? np : 1, sizeof(CoopProps));
	for (uint32_t i = 0; i < np; i++) ps[i].sType = 1000506001;
	vkGetPhysicalDeviceCooperativeMatrixPropertiesKHR(pd, &np, ps);
	for (uint32_t i = 0; i < np; i++) {
		CoopProps p = ps[i];
		if (p.scope == 3 && p.m == m && p.n == n && p.k == k && p.a == (uint32_t)a && p.b == (uint32_t)b && p.c == (uint32_t)c && p.result == (uint32_t)c) return 1;
	}
	fprintf(stderr, "%s multiplies no %ux%ux%u %s by %s into %s cooperative matrix; it runs", device, m, n, k, ta, tb, tc);
	for (uint32_t i = 0; i < np; i++) fprintf(stderr, " %ux%ux%u:%s:%s:%s", ps[i].m, ps[i].n, ps[i].k, coopName(ps[i].a), coopName(ps[i].b), coopName(ps[i].c));
	fprintf(stderr, "\n");
	return 0;
}

// pickDevice is the physical device to run on: the one std.gfx takes
// (std/gfx/vulkan.bi), a discrete GPU first, then an integrated one, then
// anything (lavapipe), the first the loader lists of each kind, among
// those with a queue family with flags; null when there is none.
// VKCOMPUTE_DEVICE=n takes the loader's device n instead. The loader's own
// first is no choice: on a laptop Mesa's device-select layer lists the GPU
// that drives the display first, and which devices are listed at all
// depends on the render nodes the user may open (root: every one), so a
// runner running as root can take another GPU than the same test run by
// hand. With info it lists every device and the one taken on stderr.
static VkHandle pickDevice(uint32_t flags, int info) {
	FN(vkEnumeratePhysicalDevices, VkHandle, uint32_t *, VkHandle *);
	VFN(vkGetPhysicalDeviceProperties, VkHandle, void *);
	VFN(vkGetPhysicalDeviceQueueFamilyProperties, VkHandle, uint32_t *, QueueFamily *);
	static const char *kinds[] = {"other", "integrated", "discrete", "virtual", "cpu"};
	uint32_t n = 16;
	VkHandle pds[16];
	if (vkEnumeratePhysicalDevices(inst, &n, pds) < 0) return 0;
	int best = -1, bestScore = -1;
	for (uint32_t i = 0; i < n; i++) {
		uint32_t props[256];
		vkGetPhysicalDeviceProperties(pds[i], props);
		uint32_t nqf = 16;
		QueueFamily qf[16];
		vkGetPhysicalDeviceQueueFamilyProperties(pds[i], &nqf, qf);
		int ok = 0;
		for (uint32_t f = 0; f < nqf; f++) ok |= (qf[f].flags & flags) != 0;
		uint32_t kind = props[4] < 5 ? props[4] : 0;
		int score = kind == 2 ? 3 : kind == 1 ? 2 : 1;
		if (ok && score > bestScore) { best = (int)i; bestScore = score; }
		if (info) fprintf(stderr, "device %u: %s (%s, %04x:%04x)%s\n", i, (char *)props + 20, kinds[kind], props[2], props[3],
			ok ? "" : ", no queue for this");
	}
	const char *want = getenv("VKCOMPUTE_DEVICE");
	if (want) best = atoi(want) >= 0 && (uint32_t)atoi(want) < n ? atoi(want) : -1;
	if (best < 0) return 0;
	if (info) fprintf(stderr, "using device %d\n", best);
	return pds[best];
}

static double nowMs(void) {
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return (double)t.tv_sec * 1e3 + (double)t.tv_nsec / 1e6;
}

// localSizeX is the workgroup width a SPIR-V module's LocalSize gives (0: none).
static uint32_t localSizeX(const uint32_t *w, size_t n) {
	for (size_t i = 5; i < n && (w[i] >> 16); i += w[i] >> 16) {
		if ((w[i] & 0xffff) == 16 && (w[i] >> 16) >= 6 && w[i + 2] == 17) return w[i + 3];
	}
	return 0;
}

int main(int argc, char **argv) {
	if (argc < 4) { fprintf(stderr, "usage: vkcompute shader.spv entry groups binding...\n"); return 2; }
	void *lib = dlopen("libvulkan.so.1", RTLD_NOW);
	if (!lib) { fprintf(stderr, "no libvulkan: %s\n", dlerror()); return 77; }
	gipa = (PFN_GetInstanceProcAddr)dlsym(lib, "vkGetInstanceProcAddr");
	FN(vkCreateInstance, const InstInfo *, const void *, VkHandle *);
	AppInfo app = {0, 0, "vkcompute", 1, "bic", 1, (1u << 22) | (3u << 12)};
	InstInfo ii = {1, 0, 0, &app, 0, 0, 0, 0};
	if (vkCreateInstance(&ii, 0, &inst) != 0) { fprintf(stderr, "vkCreateInstance failed\n"); return 77; }
	VkHandle pd = pickDevice(2, getenv("VKCOMPUTE_INFO") != 0);
	if (!pd) { fprintf(stderr, "no Vulkan device\n"); return 77; }
	VFN(vkGetPhysicalDeviceQueueFamilyProperties, VkHandle, uint32_t *, QueueFamily *);
	uint32_t nqf = 16;
	QueueFamily qf[16];
	vkGetPhysicalDeviceQueueFamilyProperties(pd, &nqf, qf);
	uint32_t family = 0;
	while (family < nqf && !(qf[family].flags & 2)) family++;
	if (family == nqf) { fprintf(stderr, "no compute queue\n"); return 77; }
	float prio = 1;
	QueueInfo qi = {2, 0, 0, family, 1, &prio};
	// every feature the device has: Vulkan 1.1, 1.2 and 1.3 and cooperative matrices
	uint32_t props[256];
	VFN(vkGetPhysicalDeviceProperties, VkHandle, void *);
	vkGetPhysicalDeviceProperties(pd, props);
	uint32_t api = props[0];
	FN(vkEnumerateDeviceExtensionProperties, VkHandle, const char *, uint32_t *, void *);
	uint32_t next = 0;
	vkEnumerateDeviceExtensionProperties(pd, 0, &next, 0);
	char *extProps = calloc(next ? next : 1, 260);
	vkEnumerateDeviceExtensionProperties(pd, 0, &next, extProps);
	int coop = 0;
	for (uint32_t k = 0; k < next; k++) {
		if (strcmp(extProps + 260 * k, "VK_KHR_cooperative_matrix") == 0) coop = 1;
	}
	struct { int32_t sType; void *next; uint32_t b[64]; } f11 = {49, 0, {0}}, f12 = {51, 0, {0}}, f13 = {53, 0, {0}}, fcm = {1000506000, 0, {0}};
	struct { int32_t sType; void *next; uint32_t f[55]; } f2 = {1000059000, &f11, {0}};
	f11.next = &f12;
	if (api >= ((1u << 22) | (3u << 12))) f12.next = &f13;
	if (coop) { if (f12.next) f13.next = &fcm; else f12.next = &fcm; }
	VFN(vkGetPhysicalDeviceFeatures2, VkHandle, void *);
	vkGetPhysicalDeviceFeatures2(pd, &f2);
	f13.b[12] = 0;      // dynamicRendering: no need
	const char *need = getenv("VKCOMPUTE_NEED");
	if (need && strncmp(need, "coop", 4) == 0) {
		if (!(coop && fcm.b[0])) {
			fprintf(stderr, "%s has no cooperative matrices\n", (char *)props + 20);
			return 77;
		}
		if (!coopShape(pd, need, (char *)props + 20)) return 77;
	}
	const char *exts[1] = {"VK_KHR_cooperative_matrix"};
	DevInfo di = {3, &f2, 0, 1, &qi, 0, 0, (uint32_t)coop, exts, 0};
	uint64_t q11[14] = {50}, q13[27] = {54};
	uint32_t *p11 = (uint32_t *)q11, *p13 = (uint32_t *)q13;
	struct { int32_t sType; void *next; uint32_t b[256]; } p2 = {1000059001, p11, {0}};
	*(void **)(p11 + 2) = p13;
	VFN(vkGetPhysicalDeviceProperties2, VkHandle, void *);
	vkGetPhysicalDeviceProperties2(pd, &p2);
	if (getenv("VKCOMPUTE_INFO")) {
		fprintf(stderr, "%s: api %u.%u, subgroup %u (%u..%u, ops 0x%x), f16 %u int8 %u storage8 %u storage16 %u, dot %u (4x8 signed accelerated %u), coop %u (feature %u), shared %u bytes\n",
			(char *)props + 20, api >> 22, (api >> 12) & 1023, p11[16], p13[4], p13[5], p11[18], f12.b[7], f12.b[8], f12.b[2], f11.b[0],
			f13.b[13], p13[18], coop, fcm.b[0], props[128]);
	}
	VkHandle dev;
	FN(vkCreateDevice, VkHandle, const DevInfo *, const void *, VkHandle *);
	CHECK(vkCreateDevice(pd, &di, 0, &dev));
	VFN(vkGetDeviceQueue, VkHandle, uint32_t, uint32_t, VkHandle *);
	VkHandle queue;
	vkGetDeviceQueue(dev, family, 0, &queue);
	VFN(vkGetPhysicalDeviceMemoryProperties, VkHandle, MemProps *);
	MemProps mp;
	vkGetPhysicalDeviceMemoryProperties(pd, &mp);

	// shader module
	size_t spvLen;
	uint32_t *spv = readFile(argv[1], &spvLen);
	ModInfo mi = {16, 0, 0, spvLen, spv};
	VkND module;
	FN(vkCreateShaderModule, VkHandle, const ModInfo *, const void *, VkND *);
	CHECK(vkCreateShaderModule(dev, &mi, 0, &module));
	int groups = 1, groupsY = 1, groupsZ = 1;
	sscanf(argv[3], "%dx%dx%d", &groups, &groupsY, &groupsZ);

	// buffers
	int nb = argc - 4;
	SetBinding sb[32];
	VkND bufs[32], mems[32];
	void *maps[32];
	uint64_t sizes[32];
	char kinds[32];
	FN(vkCreateBuffer, VkHandle, const BufInfo *, const void *, VkND *);
	VFN(vkGetBufferMemoryRequirements, VkHandle, VkND, MemReq *);
	FN(vkAllocateMemory, VkHandle, const AllocInfo *, const void *, VkND *);
	FN(vkBindBufferMemory, VkHandle, VkND, VkND, uint64_t);
	FN(vkMapMemory, VkHandle, VkND, uint64_t, uint64_t, uint32_t, void **);
	int nUniform = 0, nStorage = 0;
	for (int i = 0; i < nb; i++) {
		char *spec = argv[4 + i];
		int uniform = spec[0] == 'u';
		void *init = 0;
		size_t n = 0;
		char fill[16] = "zero";
		kinds[i] = 0;
		if (uniform) {
			init = readFile(spec + 2, &n);
			nUniform++;
		} else if (spec[0] == 'b') {
			char *colon = strrchr(spec + 2, ':');
			if (!colon) { fprintf(stderr, "bad binding %s\n", spec); return 2; }
			kinds[i] = colon[1];
			*colon = 0;
			init = readFile(spec + 2, &n);
			nStorage++;
		} else {
			char k = 'f';
			if (sscanf(spec + 2, "%zu:%15[a-z]:%c", &n, fill, &k) < 2) { fprintf(stderr, "bad binding %s\n", spec); return 2; }
			kinds[i] = k;
			nStorage++;
		}
		sizes[i] = n;
		BufInfo bi = {12, 0, 0, n, uniform ? 0x10u : 0x20u, 0, 0, 0};
		CHECK(vkCreateBuffer(dev, &bi, 0, &bufs[i]));
		MemReq mr;
		vkGetBufferMemoryRequirements(dev, bufs[i], &mr);
		uint32_t type = 0;
		while (type < mp.nt && !((mr.bits & (1u << type)) && (mp.t[type].flags & 6) == 6)) type++;
		if (type == mp.nt) { fprintf(stderr, "no host-visible memory\n"); return 1; }
		AllocInfo ai = {5, 0, mr.size, type};
		VkND mem;
		CHECK(vkAllocateMemory(dev, &ai, 0, &mem));
		mems[i] = mem;
		CHECK(vkBindBufferMemory(dev, bufs[i], mem, 0));
		CHECK(vkMapMemory(dev, mem, 0, mr.size, 0, &maps[i]));
		memset(maps[i], 0, n);
		if (init) {
			memcpy(maps[i], init, n);
		} else if (strcmp(fill, "ramp") == 0) {
			float *f = maps[i];
			for (size_t k = 0; k < n / 4; k++) f[k] = (float)(k % 17) * 0.25f - 2.0f;
		}
		sb[i] = (SetBinding){(uint32_t)i, uniform ? 6 : 7, 1, 0x20, 0};
	}

	// pipeline
	SetLayoutInfo sli = {32, 0, 0, (uint32_t)nb, sb};
	VkND setLayout, layout, pipeline;
	FN(vkCreateDescriptorSetLayout, VkHandle, const SetLayoutInfo *, const void *, VkND *);
	CHECK(vkCreateDescriptorSetLayout(dev, &sli, 0, &setLayout));
	LayoutInfo li = {30, 0, 0, 1, &setLayout, 0, 0};
	FN(vkCreatePipelineLayout, VkHandle, const LayoutInfo *, const void *, VkND *);
	CHECK(vkCreatePipelineLayout(dev, &li, 0, &layout));
	struct { int32_t sType; void *next; uint32_t size; } rss = {1000225001, 0, 0};
	CompInfo ci = {29, 0, 0, {18, 0, 0, 0x20, module, argv[2], 0}, layout, 0, -1};
	if (getenv("VKCOMPUTE_SUBGROUP")) {
		rss.size = (uint32_t)atoi(getenv("VKCOMPUTE_SUBGROUP"));
		ci.stage.next = &rss;
	}
	// full subgroups where the width allows, as std.gfx asks: else a driver
	// may run partly filled ones (Intel: 16 lanes under subgroupSize() 32)
	uint32_t sg = rss.size ? rss.size : p11[16], width = localSizeX(spv, spvLen / 4);
	if (f13.b[8] && sg && width && width % sg == 0) ci.stage.flags = 2;
	FN(vkCreateComputePipelines, VkHandle, VkND, uint32_t, const CompInfo *, const void *, VkND *);
	CHECK(vkCreateComputePipelines(dev, 0, 1, &ci, 0, &pipeline));

	// descriptors
	PoolSize ps[2];
	int nps = 0;
	if (nUniform) ps[nps++] = (PoolSize){6, (uint32_t)nUniform};
	if (nStorage) ps[nps++] = (PoolSize){7, (uint32_t)nStorage};
	PoolInfo pi = {33, 0, 0, 1, (uint32_t)nps, ps};
	VkND pool, set;
	FN(vkCreateDescriptorPool, VkHandle, const PoolInfo *, const void *, VkND *);
	CHECK(vkCreateDescriptorPool(dev, &pi, 0, &pool));
	SetAlloc sa = {34, 0, pool, 1, &setLayout};
	FN(vkAllocateDescriptorSets, VkHandle, const SetAlloc *, VkND *);
	CHECK(vkAllocateDescriptorSets(dev, &sa, &set));
	BufDesc bd[32];
	Write w[32];
	for (int i = 0; i < nb; i++) {
		bd[i] = (BufDesc){bufs[i], 0, sizes[i]};
		w[i] = (Write){35, 0, set, (uint32_t)i, 0, 1, sb[i].type, 0, &bd[i], 0};
	}
	VFN(vkUpdateDescriptorSets, VkHandle, uint32_t, const Write *, uint32_t, const void *);
	vkUpdateDescriptorSets(dev, (uint32_t)nb, w, 0, 0);

	// record and run
	CmdPoolInfo cpi = {39, 0, 0, family};
	VkND cmdPool;
	FN(vkCreateCommandPool, VkHandle, const CmdPoolInfo *, const void *, VkND *);
	CHECK(vkCreateCommandPool(dev, &cpi, 0, &cmdPool));
	CmdAlloc ca = {40, 0, cmdPool, 0, 1};
	VkHandle cb;
	FN(vkAllocateCommandBuffers, VkHandle, const CmdAlloc *, VkHandle *);
	CHECK(vkAllocateCommandBuffers(dev, &ca, &cb));
	BeginInfo bgi = {42, 0, 1, 0};
	FN(vkBeginCommandBuffer, VkHandle, const BeginInfo *);
	CHECK(vkBeginCommandBuffer(cb, &bgi));
	VFN(vkCmdBindPipeline, VkHandle, int32_t, VkND);
	vkCmdBindPipeline(cb, 1, pipeline);
	VFN(vkCmdBindDescriptorSets, VkHandle, int32_t, VkND, uint32_t, uint32_t, const VkND *, uint32_t, const uint32_t *);
	vkCmdBindDescriptorSets(cb, 1, layout, 0, 1, &set, 0, 0);
	VFN(vkCmdDispatch, VkHandle, uint32_t, uint32_t, uint32_t);
	vkCmdDispatch(cb, (uint32_t)groups, (uint32_t)groupsY, (uint32_t)groupsZ);
	FN(vkEndCommandBuffer, VkHandle);
	CHECK(vkEndCommandBuffer(cb));
	SubmitInfo si = {4, 0, 0, 0, 0, 1, &cb, 0, 0};
	FN(vkQueueSubmit, VkHandle, uint32_t, const SubmitInfo *, VkND);
	CHECK(vkQueueSubmit(queue, 1, &si, 0));
	FN(vkQueueWaitIdle, VkHandle);
	CHECK(vkQueueWaitIdle(queue));
	int repeat = getenv("VKCOMPUTE_REPEAT") ? atoi(getenv("VKCOMPUTE_REPEAT")) : 0;
	if (repeat > 0) {
		// the same dispatch again, repeat times in one command buffer (after a warm-up run)
		FN(vkResetCommandBuffer, VkHandle, uint32_t);
		CHECK(vkResetCommandBuffer(cb, 0));
		CHECK(vkBeginCommandBuffer(cb, &bgi));
		vkCmdBindPipeline(cb, 1, pipeline);
		vkCmdBindDescriptorSets(cb, 1, layout, 0, 1, &set, 0, 0);
		for (int r = 0; r < repeat; r++) vkCmdDispatch(cb, (uint32_t)groups, (uint32_t)groupsY, (uint32_t)groupsZ);
		CHECK(vkEndCommandBuffer(cb));
		CHECK(vkQueueSubmit(queue, 1, &si, 0));
		CHECK(vkQueueWaitIdle(queue));
		double t0 = nowMs();
		CHECK(vkQueueSubmit(queue, 1, &si, 0));
		CHECK(vkQueueWaitIdle(queue));
		fprintf(stderr, "%.4f ms per dispatch\n", (nowMs() - t0) / repeat);
	}

	for (int i = 0; i < nb; i++) {
		char kd = kinds[i];
		if (kd != 'f' && kd != 'i' && kd != 'u' && kd != 'h') continue;
		printf("binding %d:\n", i);
		if (kd == 'h') {
			for (uint64_t k = 0; k < sizes[i] / 2; k++) printf("%.9g\n", halfToFloat(((uint16_t *)maps[i])[k]));
			continue;
		}
		for (uint64_t k = 0; k < sizes[i] / 4; k++) {
			if (kd == 'i') printf("%d\n", ((int32_t *)maps[i])[k]);
			else if (kd == 'u') printf("%u\n", ((uint32_t *)maps[i])[k]);
			else printf("%.9g\n", ((float *)maps[i])[k]);
		}
	}
	fflush(stdout);
	// everything destroyed before exit: NVIDIA's driver threads otherwise
	// still run while the process unloads it, and crash it (SIGSEGV) once
	// in a few runs, after the output
	VFN(vkDestroyCommandPool, VkHandle, VkND, const void *);
	vkDestroyCommandPool(dev, cmdPool, 0);
	VFN(vkDestroyDescriptorPool, VkHandle, VkND, const void *);
	vkDestroyDescriptorPool(dev, pool, 0);
	VFN(vkDestroyPipeline, VkHandle, VkND, const void *);
	vkDestroyPipeline(dev, pipeline, 0);
	VFN(vkDestroyPipelineLayout, VkHandle, VkND, const void *);
	vkDestroyPipelineLayout(dev, layout, 0);
	VFN(vkDestroyDescriptorSetLayout, VkHandle, VkND, const void *);
	vkDestroyDescriptorSetLayout(dev, setLayout, 0);
	VFN(vkDestroyShaderModule, VkHandle, VkND, const void *);
	vkDestroyShaderModule(dev, module, 0);
	VFN(vkDestroyBuffer, VkHandle, VkND, const void *);
	VFN(vkFreeMemory, VkHandle, VkND, const void *);
	for (int i = 0; i < nb; i++) {
		vkDestroyBuffer(dev, bufs[i], 0);
		vkFreeMemory(dev, mems[i], 0);
	}
	VFN(vkDestroyDevice, VkHandle, const void *);
	vkDestroyDevice(dev, 0);
	VFN(vkDestroyInstance, VkHandle, const void *);
	vkDestroyInstance(inst, 0);
	return 0;
}
