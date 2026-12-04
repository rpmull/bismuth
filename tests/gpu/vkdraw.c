// vkdraw draws one triangle list with a vertex and a fragment shader
// through Vulkan into an offscreen RGBA8 image and prints its pixels, for
// tests/gpu_test.go. Like vkcompute it needs no Vulkan headers.
//
//   vkdraw W H vs.spv vsEntry fs.spv fsEntry vertices.bin stride count attrs vsUniform.bin [tex.bin texW texH]
//
// attrs is location:format:offset,... with format f2, f3, f4 or u8n4. The
// vertex stage's uniform block is set 0 binding 0; a texture (RGBA8,
// sampled nearest, clamped) and its sampler are set 1 bindings 0 and 1.
// The image is cleared to 0 and printed as "x y r g b a" per pixel, rows
// from the top. Exit status 77 means no Vulkan device. VKDRAW_INFO=1 lists
// the devices and the one used on stderr; VKDRAW_DEVICE=n draws on the
// loader's device n (by default a discrete GPU, as std.gfx picks).
//
// With VKDRAW_DRAWS naming a file of draws (int32 first vertex, vertex
// count and scissor x, y, width, height each), it draws as std.ui's
// frames are drawn (docs/graphics.md §5): straight alpha blending over a
// target cleared to opaque black, and each draw with its scissor
// rectangle, set as dynamic state.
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
typedef struct { int32_t type; uint32_t count; } PoolSize;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t maxSets; uint32_t n; const PoolSize *sizes; } PoolInfo;
typedef struct { int32_t sType; const void *next; VkND pool; uint32_t n; const VkND *layouts; } SetAlloc;
typedef struct { VkND buffer; uint64_t offset; uint64_t range; } BufDesc;
typedef struct { VkND sampler; VkND view; int32_t layout; } ImgDesc;
typedef struct { int32_t sType; const void *next; VkND set; uint32_t binding; uint32_t elem; uint32_t count; int32_t type; const ImgDesc *img; const BufDesc *buf; const void *view; } Write;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t family; } CmdPoolInfo;
typedef struct { int32_t sType; const void *next; VkND pool; int32_t level; uint32_t count; } CmdAlloc;
typedef struct { int32_t sType; const void *next; uint32_t flags; const void *inh; } BeginInfo;
typedef struct { int32_t sType; const void *next; uint32_t nw; const VkND *w; const uint32_t *ws; uint32_t nc; const VkHandle *c; uint32_t ns; const VkND *s; } SubmitInfo;
typedef struct { uint32_t aspect; uint32_t baseMip; uint32_t levels; uint32_t baseLayer; uint32_t layers; } Range;
typedef struct { int32_t sType; const void *next; uint32_t flags; int32_t type; int32_t format; uint32_t w, h, d; uint32_t mips; uint32_t layers; uint32_t samples; int32_t tiling; uint32_t usage; int32_t sharing; uint32_t nq; const uint32_t *q; int32_t layout; } ImageInfo;
typedef struct { int32_t sType; const void *next; uint32_t flags; VkND image; int32_t type; int32_t format; int32_t comp[4]; Range range; } ViewInfo;
typedef struct { uint32_t flags; int32_t format; uint32_t samples; int32_t load, store, sload, sstore; int32_t initial, final; } AttachDesc;
typedef struct { uint32_t attachment; int32_t layout; } AttachRef;
typedef struct { uint32_t flags; int32_t bind; uint32_t ni; const void *in; uint32_t nc; const AttachRef *c; const void *res; const void *depth; uint32_t np; const void *p; } SubpassDesc;
typedef struct { uint32_t src, dst, srcStage, dstStage, srcAccess, dstAccess, flags; } SubpassDep;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t na; const AttachDesc *a; uint32_t ns; const SubpassDesc *s; uint32_t nd; const SubpassDep *d; } RenderPassInfo;
typedef struct { int32_t sType; const void *next; uint32_t flags; VkND pass; uint32_t na; const VkND *a; uint32_t w, h, layers; } FramebufferInfo;
typedef struct { uint32_t binding; uint32_t stride; int32_t rate; } VtxBinding;
typedef struct { uint32_t location; uint32_t binding; int32_t format; uint32_t offset; } VtxAttr;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t nb; const VtxBinding *b; uint32_t na; const VtxAttr *a; } VtxState;
typedef struct { int32_t sType; const void *next; uint32_t flags; int32_t topology; uint32_t restart; } IAState;
typedef struct { float x, y, w, h, minD, maxD; } Viewport;
typedef struct { int32_t x, y; uint32_t w, h; } Rect;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t nv; const Viewport *v; uint32_t ns; const Rect *s; } VPState;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t clamp, discard; int32_t poly; uint32_t cull; int32_t front; uint32_t bias; float bc, bclamp, bslope, width; } RSState;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t samples; uint32_t shading; float minShading; const void *mask; uint32_t a2c, a2o; } MSState;
typedef struct { uint32_t enable; int32_t sc, dc, cop, sa, da, aop; uint32_t mask; } BlendAttach;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t logic; int32_t logicOp; uint32_t n; const BlendAttach *a; float consts[4]; } BlendState;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t n; const int32_t *states; } DynState;
typedef struct { int32_t sType; const void *next; uint32_t flags; uint32_t ns; const StageInfo *stages; const VtxState *vtx; const IAState *ia; const void *tess; const VPState *vp; const RSState *rs; const MSState *ms; const void *ds; const BlendState *cb; const void *dyn; VkND layout; VkND pass; uint32_t subpass; VkND base; int32_t baseIndex; } PipeInfo;
typedef struct { int32_t sType; const void *next; VkND pass; VkND fb; Rect area; uint32_t nc; const float *clear; } PassBegin;
typedef struct { uint64_t off; uint32_t rowLen, imgHeight; uint32_t aspect, mip, baseLayer, layers; int32_t x, y, z; uint32_t w, h, d; } CopyRegion;
typedef struct { int32_t sType; const void *next; uint32_t srcAccess, dstAccess; int32_t oldLayout, newLayout; uint32_t srcQ, dstQ; VkND image; Range range; } ImgBarrier;
typedef struct { int32_t sType; const void *next; uint32_t flags; int32_t mag, min, mip, u, v, w; float bias; uint32_t aniso; float maxAniso; uint32_t cmp; int32_t cmpOp; float minLod, maxLod; int32_t border; uint32_t unnorm; } SamplerInfo;

#define CHECK(x) do { VkResult r_ = (x); if (r_ != 0) { fprintf(stderr, "%s failed: %d\n", #x, r_); exit(1); } } while (0)

static PFN_GetInstanceProcAddr gipa;
static VkHandle inst, dev;
static MemProps mp;
// owned are the memory and shader modules made by buffer, image and
// module, freed before exit
static VkND owned[16];
static int nowned, ownedMod[16];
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

static uint32_t memType(uint32_t bits, uint32_t want) {
	for (uint32_t i = 0; i < mp.nt; i++)
		if ((bits & (1u << i)) && (mp.t[i].flags & want) == want) return i;
	fprintf(stderr, "no memory type\n");
	exit(1);
}

// buffer makes a host-visible buffer holding data (or n zero bytes).
static VkND buffer(uint32_t usage, const void *data, size_t n, void **mapped) {
	FN(vkCreateBuffer, VkHandle, const BufInfo *, const void *, VkND *);
	VFN(vkGetBufferMemoryRequirements, VkHandle, VkND, MemReq *);
	FN(vkAllocateMemory, VkHandle, const AllocInfo *, const void *, VkND *);
	FN(vkBindBufferMemory, VkHandle, VkND, VkND, uint64_t);
	FN(vkMapMemory, VkHandle, VkND, uint64_t, uint64_t, uint32_t, void **);
	BufInfo bi = {12, 0, 0, n, usage, 0, 0, 0};
	VkND b, mem;
	CHECK(vkCreateBuffer(dev, &bi, 0, &b));
	MemReq mr;
	vkGetBufferMemoryRequirements(dev, b, &mr);
	AllocInfo ai = {5, 0, mr.size, memType(mr.bits, 6)};
	CHECK(vkAllocateMemory(dev, &ai, 0, &mem));
	CHECK(vkBindBufferMemory(dev, b, mem, 0));
	void *p;
	owned[nowned++] = mem;
	CHECK(vkMapMemory(dev, mem, 0, mr.size, 0, &p));
	memset(p, 0, n);
	if (data) memcpy(p, data, n);
	if (mapped) *mapped = p;
	return b;
}

static VkND image(uint32_t w, uint32_t h, uint32_t usage, VkND *view) {
	FN(vkCreateImage, VkHandle, const ImageInfo *, const void *, VkND *);
	VFN(vkGetImageMemoryRequirements, VkHandle, VkND, MemReq *);
	FN(vkAllocateMemory, VkHandle, const AllocInfo *, const void *, VkND *);
	FN(vkBindImageMemory, VkHandle, VkND, VkND, uint64_t);
	FN(vkCreateImageView, VkHandle, const ViewInfo *, const void *, VkND *);
	ImageInfo ii = {14, 0, 0, 1, 37, w, h, 1, 1, 1, 1, 0, usage, 0, 0, 0, 0};
	VkND img, mem;
	CHECK(vkCreateImage(dev, &ii, 0, &img));
	MemReq mr;
	vkGetImageMemoryRequirements(dev, img, &mr);
	AllocInfo ai = {5, 0, mr.size, memType(mr.bits, 0)};
	CHECK(vkAllocateMemory(dev, &ai, 0, &mem));
	CHECK(vkBindImageMemory(dev, img, mem, 0));
	owned[nowned++] = mem;
	ViewInfo vi = {15, 0, 0, img, 1, 37, {0, 0, 0, 0}, {1, 0, 1, 0, 1}};
	CHECK(vkCreateImageView(dev, &vi, 0, view));
	return img;
}

static VkND module(const char *path) {
	FN(vkCreateShaderModule, VkHandle, const ModInfo *, const void *, VkND *);
	size_t n;
	uint32_t *code = readFile(path, &n);
	ModInfo mi = {16, 0, 0, n, code};
	VkND m;
	CHECK(vkCreateShaderModule(dev, &mi, 0, &m));
	free(code);
	ownedMod[nowned] = 1;
	owned[nowned++] = m;
	return m;
}

// pickDevice is the physical device to run on: the one std.gfx takes
// (std/gfx/vulkan.bi), a discrete GPU first, then an integrated one, then
// anything (lavapipe), the first the loader lists of each kind, among
// those with a queue family with flags; null when there is none.
// VKDRAW_DEVICE=n takes the loader's device n instead. The loader's own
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
	const char *want = getenv("VKDRAW_DEVICE");
	if (want) best = atoi(want) >= 0 && (uint32_t)atoi(want) < n ? atoi(want) : -1;
	if (best < 0) return 0;
	if (info) fprintf(stderr, "using device %d\n", best);
	return pds[best];
}

int main(int argc, char **argv) {
	if (argc != 12 && argc != 15) { fprintf(stderr, "usage: vkdraw W H vs.spv vsEntry fs.spv fsEntry vertices.bin stride count attrs uniform.bin [tex.bin texW texH]\n"); return 2; }
	uint32_t W = (uint32_t)atoi(argv[1]), H = (uint32_t)atoi(argv[2]);
	void *lib = dlopen("libvulkan.so.1", RTLD_NOW);
	if (!lib) { fprintf(stderr, "no libvulkan: %s\n", dlerror()); return 77; }
	gipa = (PFN_GetInstanceProcAddr)dlsym(lib, "vkGetInstanceProcAddr");
	FN(vkCreateInstance, const InstInfo *, const void *, VkHandle *);
	AppInfo app = {0, 0, "vkdraw", 1, "bic", 1, (1u << 22) | (1u << 12)};
	InstInfo ii = {1, 0, 0, &app, 0, 0, 0, 0};
	if (vkCreateInstance(&ii, 0, &inst) != 0) { fprintf(stderr, "vkCreateInstance failed\n"); return 77; }
	VkHandle pd = pickDevice(1, getenv("VKDRAW_INFO") != 0);
	if (!pd) { fprintf(stderr, "no Vulkan device\n"); return 77; }
	VFN(vkGetPhysicalDeviceQueueFamilyProperties, VkHandle, uint32_t *, QueueFamily *);
	uint32_t nqf = 16;
	QueueFamily qf[16];
	vkGetPhysicalDeviceQueueFamilyProperties(pd, &nqf, qf);
	uint32_t family = 0;
	while (family < nqf && !(qf[family].flags & 1)) family++;
	if (family == nqf) { fprintf(stderr, "no graphics queue\n"); return 77; }
	float prio = 1;
	QueueInfo qi = {2, 0, 0, family, 1, &prio};
	DevInfo di = {3, 0, 0, 1, &qi, 0, 0, 0, 0, 0};
	FN(vkCreateDevice, VkHandle, const DevInfo *, const void *, VkHandle *);
	CHECK(vkCreateDevice(pd, &di, 0, &dev));
	VFN(vkGetDeviceQueue, VkHandle, uint32_t, uint32_t, VkHandle *);
	VkHandle queue;
	vkGetDeviceQueue(dev, family, 0, &queue);
	VFN(vkGetPhysicalDeviceMemoryProperties, VkHandle, MemProps *);
	vkGetPhysicalDeviceMemoryProperties(pd, &mp);

	// vertex data, uniform block, render target, readback buffer
	size_t nv, nu;
	void *verts = readFile(argv[7], &nv);
	void *uni = readFile(argv[11], &nu);
	VkND vbuf = buffer(0x80, verts, nv, 0);  // VERTEX_BUFFER
	VkND ubuf = buffer(0x10, uni, nu, 0);    // UNIFORM_BUFFER
	VkND rtView;
	VkND rt = image(W, H, 0x10 | 0x1, &rtView); // COLOR_ATTACHMENT, TRANSFER_SRC
	void *pixels;
	VkND rb = buffer(0x2, 0, (size_t)W * H * 4, &pixels); // TRANSFER_DST
	int textured = argc == 15;
	const char *drawsPath = getenv("VKDRAW_DRAWS");
	int32_t *draws = 0;
	size_t ndraws = 0;
	if (drawsPath) {
		size_t n;
		draws = readFile(drawsPath, &n);
		ndraws = n / 24;
	}
	VkND tex = 0, texView = 0, staging = 0, smp = 0;
	uint32_t tw = 0, th = 0;
	if (textured) {
		size_t nt;
		void *texels = readFile(argv[12], &nt);
		tw = (uint32_t)atoi(argv[13]);
		th = (uint32_t)atoi(argv[14]);
		staging = buffer(0x1, texels, nt, 0);            // TRANSFER_SRC
		tex = image(tw, th, 0x4 | 0x2, &texView);       // SAMPLED, TRANSFER_DST
		SamplerInfo si = {31, 0, 0, 0, 0, 0, 2, 2, 2, 0, 0, 1, 0, 0, 0, 0, 0, 0};
		FN(vkCreateSampler, VkHandle, const SamplerInfo *, const void *, VkND *);
		CHECK(vkCreateSampler(dev, &si, 0, &smp));
	}

	// render pass and framebuffer
	AttachDesc ad = {0, 37, 1, 1, 0, 2, 1, 0, 6};
	AttachRef ar = {0, 2};
	SubpassDesc sd = {0, 0, 0, 0, 1, &ar, 0, 0, 0, 0};
	SubpassDep dep = {0, ~0u, 0x400, 0x1000, 0x100, 0x800, 0};
	RenderPassInfo rpi = {38, 0, 0, 1, &ad, 1, &sd, 1, &dep};
	VkND pass, fb;
	FN(vkCreateRenderPass, VkHandle, const RenderPassInfo *, const void *, VkND *);
	CHECK(vkCreateRenderPass(dev, &rpi, 0, &pass));
	FramebufferInfo fbi = {37, 0, 0, pass, 1, &rtView, W, H, 1};
	FN(vkCreateFramebuffer, VkHandle, const FramebufferInfo *, const void *, VkND *);
	CHECK(vkCreateFramebuffer(dev, &fbi, 0, &fb));

	// descriptor sets: set 0 = the vertex stage's uniform, set 1 = the fragment stage's texture and sampler
	FN(vkCreateDescriptorSetLayout, VkHandle, const SetLayoutInfo *, const void *, VkND *);
	SetBinding b0 = {0, 6, 1, 0x1, 0};
	SetBinding b1[2] = {{0, 2, 1, 0x10, 0}, {1, 0, 1, 0x10, 0}};
	VkND setLayouts[2];
	SetLayoutInfo sl0 = {32, 0, 0, 1, &b0};
	CHECK(vkCreateDescriptorSetLayout(dev, &sl0, 0, &setLayouts[0]));
	SetLayoutInfo sl1 = {32, 0, 0, 2, b1};
	if (textured) CHECK(vkCreateDescriptorSetLayout(dev, &sl1, 0, &setLayouts[1]));
	uint32_t nsets = textured ? 2 : 1;
	LayoutInfo li = {30, 0, 0, nsets, setLayouts, 0, 0};
	VkND layout;
	FN(vkCreatePipelineLayout, VkHandle, const LayoutInfo *, const void *, VkND *);
	CHECK(vkCreatePipelineLayout(dev, &li, 0, &layout));
	PoolSize ps[3] = {{6, 1}, {2, 1}, {0, 1}};
	PoolInfo pi = {33, 0, 0, 2, 3, ps};
	VkND pool, sets[2];
	FN(vkCreateDescriptorPool, VkHandle, const PoolInfo *, const void *, VkND *);
	CHECK(vkCreateDescriptorPool(dev, &pi, 0, &pool));
	SetAlloc sa = {34, 0, pool, nsets, setLayouts};
	FN(vkAllocateDescriptorSets, VkHandle, const SetAlloc *, VkND *);
	CHECK(vkAllocateDescriptorSets(dev, &sa, sets));
	BufDesc bd = {ubuf, 0, nu};
	ImgDesc idImg = {0, texView, 5}, idSmp = {smp, 0, 0};
	Write w[3] = {
		{35, 0, sets[0], 0, 0, 1, 6, 0, &bd, 0},
		{35, 0, sets[1], 0, 0, 1, 2, &idImg, 0, 0},
		{35, 0, sets[1], 1, 0, 1, 0, &idSmp, 0, 0},
	};
	VFN(vkUpdateDescriptorSets, VkHandle, uint32_t, const Write *, uint32_t, const void *);
	vkUpdateDescriptorSets(dev, textured ? 3 : 1, w, 0, 0);

	// pipeline: vertex input from the attrs argument
	VtxAttr va[16];
	uint32_t na = 0;
	for (char *a = strtok(argv[10], ","); a && na < 16; a = strtok(0, ",")) {
		uint32_t loc, off;
		char f[8];
		if (sscanf(a, "%u:%7[a-z0-9]:%u", &loc, f, &off) != 3) { fprintf(stderr, "bad attribute %s\n", a); return 2; }
		int32_t fmt = !strcmp(f, "f2") ? 103 : !strcmp(f, "f3") ? 106 : !strcmp(f, "f4") ? 109 : !strcmp(f, "u8n4") ? 37 : -1;
		if (fmt < 0) { fprintf(stderr, "bad format %s\n", f); return 2; }
		va[na++] = (VtxAttr){loc, 0, fmt, off};
	}
	VtxBinding vb = {0, (uint32_t)atoi(argv[8]), 0};
	VtxState vs = {19, 0, 0, 1, &vb, na, va};
	IAState ia = {20, 0, 0, 3, 0};
	Viewport vp = {0, 0, (float)W, (float)H, 0, 1};
	Rect sc = {0, 0, W, H};
	VPState vps = {22, 0, 0, 1, &vp, 1, &sc};
	RSState rs = {23, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1};
	MSState ms = {24, 0, 0, 1, 0, 0, 0, 0, 0};
	// with draws: color SrcAlpha, OneMinusSrcAlpha; alpha One, OneMinusSrcAlpha
	BlendAttach ba = {draws ? 1u : 0u, 6, 7, 0, 1, 7, 0, 0xF};
	BlendState bs = {26, 0, 0, 0, 0, 1, &ba, {0, 0, 0, 0}};
	int32_t dynStates[1] = {1}; // VK_DYNAMIC_STATE_SCISSOR
	DynState dyn = {27, 0, 0, 1, dynStates};
	StageInfo st[2] = {{18, 0, 0, 0x1, module(argv[3]), argv[4], 0}, {18, 0, 0, 0x10, module(argv[5]), argv[6], 0}};
	PipeInfo pli = {28, 0, 0, 2, st, &vs, &ia, 0, &vps, &rs, &ms, 0, &bs, draws ? &dyn : 0, layout, pass, 0, 0, -1};
	VkND pipe;
	FN(vkCreateGraphicsPipelines, VkHandle, VkND, uint32_t, const PipeInfo *, const void *, VkND *);
	CHECK(vkCreateGraphicsPipelines(dev, 0, 1, &pli, 0, &pipe));

	// record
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
	VFN(vkCmdPipelineBarrier, VkHandle, uint32_t, uint32_t, uint32_t, uint32_t, const void *, uint32_t, const void *, uint32_t, const ImgBarrier *);
	VFN(vkCmdCopyBufferToImage, VkHandle, VkND, VkND, int32_t, uint32_t, const CopyRegion *);
	VFN(vkCmdCopyImageToBuffer, VkHandle, VkND, int32_t, VkND, uint32_t, const CopyRegion *);
	if (textured) {
		ImgBarrier toDst = {45, 0, 0, 0x1000, 0, 7, ~0u, ~0u, tex, {1, 0, 1, 0, 1}};
		vkCmdPipelineBarrier(cb, 0x1, 0x1000, 0, 0, 0, 0, 0, 1, &toDst);
		CopyRegion up = {0, 0, 0, 1, 0, 0, 1, 0, 0, 0, tw, th, 1};
		vkCmdCopyBufferToImage(cb, staging, tex, 7, 1, &up);
		ImgBarrier toRead = {45, 0, 0x1000, 0x20, 7, 5, ~0u, ~0u, tex, {1, 0, 1, 0, 1}};
		vkCmdPipelineBarrier(cb, 0x1000, 0x80, 0, 0, 0, 0, 0, 1, &toRead);
	}
	float clear[4] = {0, 0, 0, draws ? 1.0f : 0.0f};
	PassBegin pb = {43, 0, pass, fb, {0, 0, W, H}, 1, clear};
	VFN(vkCmdBeginRenderPass, VkHandle, const PassBegin *, int32_t);
	vkCmdBeginRenderPass(cb, &pb, 0);
	VFN(vkCmdBindPipeline, VkHandle, int32_t, VkND);
	vkCmdBindPipeline(cb, 0, pipe);
	VFN(vkCmdBindDescriptorSets, VkHandle, int32_t, VkND, uint32_t, uint32_t, const VkND *, uint32_t, const uint32_t *);
	vkCmdBindDescriptorSets(cb, 0, layout, 0, nsets, sets, 0, 0);
	uint64_t zero = 0;
	VFN(vkCmdBindVertexBuffers, VkHandle, uint32_t, uint32_t, const VkND *, const uint64_t *);
	vkCmdBindVertexBuffers(cb, 0, 1, &vbuf, &zero);
	VFN(vkCmdDraw, VkHandle, uint32_t, uint32_t, uint32_t, uint32_t);
	if (draws) {
		VFN(vkCmdSetScissor, VkHandle, uint32_t, uint32_t, const Rect *);
		for (size_t i = 0; i < ndraws; i++) {
			const int32_t *d = draws + i * 6;
			Rect r = {d[2], d[3], (uint32_t)d[4], (uint32_t)d[5]};
			vkCmdSetScissor(cb, 0, 1, &r);
			vkCmdDraw(cb, (uint32_t)d[1], 1, (uint32_t)d[0], 0);
		}
	} else {
		vkCmdDraw(cb, (uint32_t)atoi(argv[9]), 1, 0, 0);
	}
	VFN(vkCmdEndRenderPass, VkHandle);
	vkCmdEndRenderPass(cb);
	CopyRegion down = {0, 0, 0, 1, 0, 0, 1, 0, 0, 0, W, H, 1};
	vkCmdCopyImageToBuffer(cb, rt, 6, rb, 1, &down);
	FN(vkEndCommandBuffer, VkHandle);
	CHECK(vkEndCommandBuffer(cb));
	SubmitInfo si = {4, 0, 0, 0, 0, 1, &cb, 0, 0};
	FN(vkQueueSubmit, VkHandle, uint32_t, const SubmitInfo *, VkND);
	CHECK(vkQueueSubmit(queue, 1, &si, 0));
	FN(vkQueueWaitIdle, VkHandle);
	CHECK(vkQueueWaitIdle(queue));

	uint8_t *px = pixels;
	for (uint32_t y = 0; y < H; y++)
		for (uint32_t x = 0; x < W; x++) {
			uint8_t *p = px + (y * W + x) * 4;
			printf("%u %u %u %u %u %u\n", x, y, p[0], p[1], p[2], p[3]);
		}
	fflush(stdout);
	// everything destroyed before exit: NVIDIA's driver threads otherwise
	// still run while the process unloads it, and crash it (SIGSEGV) once
	// in a few runs, after the output (as vkcompute did, #686)
	VFN(vkDestroyCommandPool, VkHandle, VkND, const void *);
	vkDestroyCommandPool(dev, cmdPool, 0);
	VFN(vkDestroyPipeline, VkHandle, VkND, const void *);
	vkDestroyPipeline(dev, pipe, 0);
	VFN(vkDestroyDescriptorPool, VkHandle, VkND, const void *);
	vkDestroyDescriptorPool(dev, pool, 0);
	VFN(vkDestroyPipelineLayout, VkHandle, VkND, const void *);
	vkDestroyPipelineLayout(dev, layout, 0);
	VFN(vkDestroyDescriptorSetLayout, VkHandle, VkND, const void *);
	for (uint32_t i = 0; i < nsets; i++) vkDestroyDescriptorSetLayout(dev, setLayouts[i], 0);
	VFN(vkDestroyFramebuffer, VkHandle, VkND, const void *);
	vkDestroyFramebuffer(dev, fb, 0);
	VFN(vkDestroyRenderPass, VkHandle, VkND, const void *);
	vkDestroyRenderPass(dev, pass, 0);
	VFN(vkDestroyImageView, VkHandle, VkND, const void *);
	VFN(vkDestroyImage, VkHandle, VkND, const void *);
	VFN(vkDestroyBuffer, VkHandle, VkND, const void *);
	if (textured) {
		VFN(vkDestroySampler, VkHandle, VkND, const void *);
		vkDestroySampler(dev, smp, 0);
		vkDestroyImageView(dev, texView, 0);
		vkDestroyImage(dev, tex, 0);
		vkDestroyBuffer(dev, staging, 0);
	}
	vkDestroyImageView(dev, rtView, 0);
	vkDestroyImage(dev, rt, 0);
	vkDestroyBuffer(dev, vbuf, 0);
	vkDestroyBuffer(dev, ubuf, 0);
	vkDestroyBuffer(dev, rb, 0);
	VFN(vkDestroyShaderModule, VkHandle, VkND, const void *);
	VFN(vkFreeMemory, VkHandle, VkND, const void *);
	for (int i = 0; i < nowned; i++) {
		if (ownedMod[i]) vkDestroyShaderModule(dev, owned[i], 0);
		else vkFreeMemory(dev, owned[i], 0);
	}
	VFN(vkDestroyDevice, VkHandle, const void *);
	vkDestroyDevice(dev, 0);
	VFN(vkDestroyInstance, VkHandle, const void *);
	vkDestroyInstance(inst, 0);
	return 0;
}
