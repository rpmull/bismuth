// vkcompute runs one SPIR-V compute shader through Vulkan, for the GPU
// half of tests/gpu_test.go. It needs no Vulkan headers: the few types it
// uses are declared here and libvulkan is loaded at run time.
//
//   vkcompute shader.spv entry groupsX binding...
//
// Each binding is in descriptor set 0, numbered in order:
//   u:FILE              a uniform buffer holding FILE's bytes
//   s:BYTES:FILL:KIND   a storage buffer of BYTES bytes, filled with FILL
//                       (zero, or ramp: 32-bit word k = (k % 17) * 0.25 - 2.0)
//                       and printed after the dispatch as KIND (f: floats,
//                       i: ints, n: not printed), one value per line, after
//                       "binding N:"
//
// Exit status 77 means no Vulkan device (the test skips).
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

int main(int argc, char **argv) {
	if (argc < 4) { fprintf(stderr, "usage: vkcompute shader.spv entry groupsX binding...\n"); return 2; }
	void *lib = dlopen("libvulkan.so.1", RTLD_NOW);
	if (!lib) { fprintf(stderr, "no libvulkan: %s\n", dlerror()); return 77; }
	gipa = (PFN_GetInstanceProcAddr)dlsym(lib, "vkGetInstanceProcAddr");
	FN(vkCreateInstance, const InstInfo *, const void *, VkHandle *);
	AppInfo app = {0, 0, "vkcompute", 1, "bic", 1, (1u << 22) | (1u << 12)};
	InstInfo ii = {1, 0, 0, &app, 0, 0, 0, 0};
	if (vkCreateInstance(&ii, 0, &inst) != 0) { fprintf(stderr, "vkCreateInstance failed\n"); return 77; }
	FN(vkEnumeratePhysicalDevices, VkHandle, uint32_t *, VkHandle *);
	uint32_t npd = 1;
	VkHandle pd = 0;
	if (vkEnumeratePhysicalDevices(inst, &npd, &pd) < 0 || npd == 0 || !pd) { fprintf(stderr, "no Vulkan device\n"); return 77; }
	VFN(vkGetPhysicalDeviceQueueFamilyProperties, VkHandle, uint32_t *, QueueFamily *);
	uint32_t nqf = 16;
	QueueFamily qf[16];
	vkGetPhysicalDeviceQueueFamilyProperties(pd, &nqf, qf);
	uint32_t family = 0;
	while (family < nqf && !(qf[family].flags & 2)) family++;
	if (family == nqf) { fprintf(stderr, "no compute queue\n"); return 77; }
	float prio = 1;
	QueueInfo qi = {2, 0, 0, family, 1, &prio};
	DevInfo di = {3, 0, 0, 1, &qi, 0, 0, 0, 0, 0};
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
	int groups = atoi(argv[3]);

	// buffers
	int nb = argc - 4;
	SetBinding sb[32];
	VkND bufs[32];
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
	CompInfo ci = {29, 0, 0, {18, 0, 0, 0x20, module, argv[2], 0}, layout, 0, -1};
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
	vkCmdDispatch(cb, (uint32_t)groups, 1, 1);
	FN(vkEndCommandBuffer, VkHandle);
	CHECK(vkEndCommandBuffer(cb));
	SubmitInfo si = {4, 0, 0, 0, 0, 1, &cb, 0, 0};
	FN(vkQueueSubmit, VkHandle, uint32_t, const SubmitInfo *, VkND);
	CHECK(vkQueueSubmit(queue, 1, &si, 0));
	FN(vkQueueWaitIdle, VkHandle);
	CHECK(vkQueueWaitIdle(queue));

	for (int i = 0; i < nb; i++) {
		if (kinds[i] != 'f' && kinds[i] != 'i') continue;
		printf("binding %d:\n", i);
		for (uint64_t k = 0; k < sizes[i] / 4; k++) {
			if (kinds[i] == 'i') printf("%d\n", ((int32_t *)maps[i])[k]);
			else printf("%.9g\n", ((float *)maps[i])[k]);
		}
	}
	return 0;
}
