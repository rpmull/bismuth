// The Vulkan backend: libvulkan (vulkan-1.dll on Windows) loaded at run
// time, its functions reached through vkGetInstanceProcAddr and
// vkGetDeviceProcAddr into a dispatch table of `extern c fn` fields.
//
// Vulkan 1.3, or 1.2 with VK_KHR_dynamic_rendering: passes are
// vkCmdBeginRendering/vkCmdEndRendering, so there are no VkRenderPass or
// VkFramebuffer objects and pipelines name their attachment formats.
//
// Frames: two in flight, each with a command buffer, a fence, an "image
// acquired" semaphore, a staging buffer for uploads, and a list of objects
// to destroy once its fence has passed; a "rendering done" semaphore per
// swapchain image. Uploads (immutable buffers and images, updateImage) are
// copies recorded into the frame's command buffer ahead of the next pass.
// Dynamic buffers have two host-visible copies, and update() writes the
// one the GPU is not reading. Uniforms go through one host-visible ring
// with a region per frame: each block's bytes are copied there when a
// pass is translated, and draws bind descriptor sets with dynamic offsets
// into it, so a set depends only on the pipeline's layout and the
// bindings' images and samplers, and is made once and cached.
//
// The window surface comes from vkSurface (sys_<os>.bi). Where there is
// none to present to (OSMX's windows, openPixels), each frame draws into
// an image of the device's own and commit() copies it into memory: the
// window's shared pixels, which it then presents (vkCopyTargets).
//
// The driver: the system's Vulkan loader (VK_LIB), or one linked into the
// program and named with provideVulkan, which OSMX needs (it has no
// loader).

import std.interop.dl;
import std.io.fs;
import std.os;

const VK_SUCCESS = 0;
const VK_TIMEOUT = 2;
const VK_ERROR_DEVICE_LOST = -4;
const VK_SUBOPTIMAL = 1000001003;
const VK_ERROR_OUT_OF_DATE = -1000001004;
const VK_FRAMES = 2;
// with Options.timing, a frame slot's timestamps: the frame's start, its
// end, then the end of each of its first VK_STAMPS - 2 passes
const VK_STAMPS = 512;
// A frame's staging buffer over this size goes when its last frame used less
// than a quarter of it (a load's uploads are gone, and so is their room)
const VK_STAGING_KEPT = 32 << 20;
const VK_UNIFORM_ALIGN = 256;      // minUniformBufferOffsetAlignment is at most 256 everywhere
const VK_WHOLE = 18446744073709551615;
const VK_API_1_2 = 4202496;
const VK_API_1_3 = 4206592;

// image layouts
const LAYOUT_UNDEFINED = 0;
const LAYOUT_GENERAL = 1;
const LAYOUT_COLOR = 2;
const LAYOUT_DEPTH = 3;
const LAYOUT_READ = 5;
const LAYOUT_TRANSFER_SRC = 6;
const LAYOUT_TRANSFER_DST = 7;
const LAYOUT_PRESENT = 1000001002;
const VK_ALL_LEVELS = 4294967295;  // VK_REMAINING_MIP_LEVELS
const VK_ALL_LAYERS = 4294967295;  // VK_REMAINING_ARRAY_LAYERS

// pipeline stages
const STAGE_TOP = 1;
const STAGE_DRAW_INDIRECT = 2;
const STAGE_VERTEX_INPUT = 4;
const STAGE_VERTEX_SHADER = 8;
const STAGE_FRAGMENT_SHADER = 128;
const STAGE_EARLY_TESTS = 256;
const STAGE_LATE_TESTS = 512;
const STAGE_COLOR_OUTPUT = 1024;
const STAGE_COMPUTE = 2048;
const STAGE_TRANSFER = 4096;
const STAGE_BOTTOM = 8192;
const STAGE_SHADERS = 2184;       // vertex, fragment and compute shaders
const STAGE_HOST = 16384;

// access flags
const ACCESS_INDIRECT = 1;
const ACCESS_INDEX = 2;
const ACCESS_VERTEX = 4;
const ACCESS_UNIFORM = 8;
const ACCESS_SHADER_READ = 32;
const ACCESS_SHADER_WRITE = 64;
const ACCESS_COLOR_READ = 128;
const ACCESS_COLOR_WRITE = 256;
const ACCESS_DEPTH_READ = 512;
const ACCESS_DEPTH_WRITE = 1024;
const ACCESS_TRANSFER_READ = 2048;
const ACCESS_TRANSFER_WRITE = 4096;
const ACCESS_HOST_READ = 8192;
const ACCESS_HOST_WRITE = 16384;

// VkPhysicalDeviceFeatures members, by index
const VK_FEATURE_ROBUST_BUFFER_ACCESS = 0;
const VK_FEATURE_INDEPENDENT_BLEND = 3;
const VK_FEATURE_DEPTH_BIAS_CLAMP = 12;
const VK_FEATURE_SAMPLER_ANISOTROPY = 19;
const VK_FEATURE_TEXTURE_COMPRESSION_BC = 22;
const VK_FEATURE_OCCLUSION_QUERY_PRECISE = 23;
const VK_FEATURE_STORAGE_WRITE_WITHOUT_FORMAT = 32;

struct VkApplicationInfo {
    i32 sType;
    *u8 next;
    *u8 appName;
    u32 appVersion;
    *u8 engineName;
    u32 engineVersion;
    u32 apiVersion;
}

struct VkInstanceCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    *VkApplicationInfo app;
    u32 layerCount;
    **u8 layers;
    u32 extensionCount;
    **u8 extensions;
}

struct VkDeviceQueueCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 family;
    u32 count;
    *f32 priorities;
}

struct VkDeviceCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 queueInfoCount;
    *VkDeviceQueueCreateInfo queueInfos;
    u32 layerCount;
    **u8 layers;
    u32 extensionCount;
    **u8 extensions;
    *u8 features;
}

// VkPhysicalDeviceDynamicRenderingFeatures
struct VkDynamicRenderingFeatures {
    i32 sType;
    *u8 next;
    u32 dynamicRendering;
}

struct VkExtent2D {
    u32 width;
    u32 height;
}

struct VkExtent3D {
    u32 width;
    u32 height;
    u32 depth;
}

struct VkRect2D {
    i32 x;
    i32 y;
    u32 width;
    u32 height;
}

struct VkViewport {
    f32 x;
    f32 y;
    f32 width;
    f32 height;
    f32 minDepth;
    f32 maxDepth;
}

struct VkSurfaceCapabilities {
    u32 minImageCount;
    u32 maxImageCount;
    VkExtent2D currentExtent;
    VkExtent2D minImageExtent;
    VkExtent2D maxImageExtent;
    u32 maxImageArrayLayers;
    u32 supportedTransforms;
    u32 currentTransform;
    u32 supportedCompositeAlpha;
    u32 supportedUsageFlags;
}

struct VkSwapchainCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u64 surface;
    u32 minImageCount;
    i32 imageFormat;
    i32 imageColorSpace;
    VkExtent2D imageExtent;
    u32 imageArrayLayers;
    u32 imageUsage;
    i32 imageSharingMode;
    u32 queueFamilyIndexCount;
    *u32 queueFamilyIndices;
    u32 preTransform;
    u32 compositeAlpha;
    i32 presentMode;
    u32 clipped;
    u64 oldSwapchain;
}

struct VkCommandPoolCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 family;
}

struct VkCommandBufferAllocateInfo {
    i32 sType;
    *u8 next;
    u64 pool;
    i32 level;
    u32 count;
}

struct VkCommandBufferBeginInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    *u8 inheritance;
}

struct VkFlagsCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
}

struct VkImageSubresourceRange {
    u32 aspectMask;
    u32 baseMipLevel;
    u32 levelCount;
    u32 baseArrayLayer;
    u32 layerCount;
}

struct VkImageSubresourceLayers {
    u32 aspectMask;
    u32 mipLevel;
    u32 baseArrayLayer;
    u32 layerCount;
}

struct VkImageMemoryBarrier {
    i32 sType;
    *u8 next;
    u32 srcAccess;
    u32 dstAccess;
    i32 oldLayout;
    i32 newLayout;
    u32 srcFamily;
    u32 dstFamily;
    u64 image;
    VkImageSubresourceRange range;
}

struct VkMemoryBarrier {
    i32 sType;
    *u8 next;
    u32 srcAccess;
    u32 dstAccess;
}

struct VkSubmitInfo {
    i32 sType;
    *u8 next;
    u32 waitCount;
    *u64 waitSemaphores;
    *u32 waitStages;
    u32 commandBufferCount;
    **u8 commandBuffers;
    u32 signalCount;
    *u64 signalSemaphores;
}

struct VkPresentInfo {
    i32 sType;
    *u8 next;
    u32 waitCount;
    *u64 waitSemaphores;
    u32 swapchainCount;
    *u64 swapchains;
    *u32 imageIndices;
    *i32 results;
}

struct VkBufferCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u64 size;
    u32 usage;
    i32 sharingMode;
    u32 familyCount;
    *u32 families;
}

struct VkMemoryRequirements {
    u64 size;
    u64 alignment;
    u32 typeBits;
}

struct VkMemoryAllocateInfo {
    i32 sType;
    *u8 next;
    u64 size;
    u32 typeIndex;
}

// VK_EXT_external_memory_host: importing host memory as device memory.
const VK_HOST_ALLOCATION = 128;      // VK_EXTERNAL_MEMORY_HANDLE_TYPE_HOST_ALLOCATION_BIT_EXT

struct VkExternalMemoryBufferCreateInfo {
    i32 sType;           // 1000072001
    *u8 next;
    u32 handleTypes;
}

struct VkImportMemoryHostPointerInfo {
    i32 sType;           // 1000178000
    *u8 next;
    i32 handleType;
    *u8 hostPointer;
}

struct VkHostPointerProps {
    i32 sType;           // 1000178001
    *u8 next;
    u32 memoryTypeBits;
}

// VkPhysicalDeviceExternalMemoryHostPropertiesEXT, then
// VkPhysicalDeviceMaintenance3Properties, chained under
// VkPhysicalDeviceProperties2.
struct VkHostImportProps {
    i32 sType;           // 1000178002
    *u8 next;
    u64 minImportedHostPointerAlignment;
}

struct VkMaintenance3Props {
    i32 sType;           // 1000168000
    *u8 next;
    u32 maxPerSetDescriptors;
    u64 maxMemoryAllocationSize;
}

struct VkImageCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    i32 imageType;
    i32 format;
    VkExtent3D extent;
    u32 mipLevels;
    u32 arrayLayers;
    u32 samples;
    i32 tiling;
    u32 usage;
    i32 sharingMode;
    u32 familyCount;
    *u32 families;
    i32 initialLayout;
}

struct VkImageViewCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u64 image;
    i32 viewType;
    i32 format;
    [4]i32 components;
    VkImageSubresourceRange range;
}

struct VkSamplerCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    i32 magFilter;
    i32 minFilter;
    i32 mipmapMode;
    i32 addressU;
    i32 addressV;
    i32 addressW;
    f32 mipLodBias;
    u32 anisotropyEnable;
    f32 maxAnisotropy;
    u32 compareEnable;
    i32 compareOp;
    f32 minLod;
    f32 maxLod;
    i32 borderColor;
    u32 unnormalized;
}

struct VkShaderModuleCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u64 codeSize;
    *u32 code;
}

struct VkPipelineCacheCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u64 initialDataSize;
    *u8 initialData;
}

comptime assert sizeof(VkPipelineCacheCreateInfo) == 40;

struct VkDescriptorSetLayoutBinding {
    u32 binding;
    i32 descriptorType;
    u32 count;
    u32 stages;
    *u64 immutableSamplers;
}

struct VkDescriptorSetLayoutCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 bindingCount;
    *VkDescriptorSetLayoutBinding bindings;
}

struct VkPipelineLayoutCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 setLayoutCount;
    *u64 setLayouts;
    u32 pushRangeCount;
    *u8 pushRanges;
}

struct VkDescriptorPoolSize {
    i32 kind;
    u32 count;
}

struct VkDescriptorPoolCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 maxSets;
    u32 sizeCount;
    *VkDescriptorPoolSize sizes;
}

struct VkDescriptorSetAllocateInfo {
    i32 sType;
    *u8 next;
    u64 pool;
    u32 count;
    *u64 layouts;
}

struct VkDescriptorImageInfo {
    u64 sampler;
    u64 iview;
    i32 layout;
}

struct VkDescriptorBufferInfo {
    u64 buffer;
    u64 offset;
    u64 range;
}

struct VkWriteDescriptorSet {
    i32 sType;
    *u8 next;
    u64 set;
    u32 binding;
    u32 arrayElement;
    u32 count;
    i32 kind;
    *VkDescriptorImageInfo images;
    *VkDescriptorBufferInfo buffers;
    *u64 texelViews;
}

struct VkPipelineShaderStageCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 stage;
    u64 module;
    *u8 name;
    *u8 specialization;
}

struct VkVertexInputBindingDescription {
    u32 binding;
    u32 stride;
    i32 inputRate;
}

struct VkVertexInputAttributeDescription {
    u32 location;
    u32 binding;
    i32 format;
    u32 offset;
}

struct VkPipelineVertexInputStateCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 bindingCount;
    *VkVertexInputBindingDescription bindings;
    u32 attributeCount;
    *VkVertexInputAttributeDescription attributes;
}

struct VkPipelineInputAssemblyStateCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    i32 topology;
    u32 primitiveRestart;
}

struct VkPipelineViewportStateCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 viewportCount;
    *VkViewport viewports;
    u32 scissorCount;
    *VkRect2D scissors;
}

struct VkPipelineRasterizationStateCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 depthClamp;
    u32 discard;
    i32 polygonMode;
    u32 cullMode;
    i32 frontFace;
    u32 depthBias;
    f32 depthBiasConstant;
    f32 depthBiasClamp;
    f32 depthBiasSlope;
    f32 lineWidth;
}

struct VkPipelineMultisampleStateCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 samples;
    u32 sampleShading;
    f32 minSampleShading;
    *u32 sampleMask;
    u32 alphaToCoverage;
    u32 alphaToOne;
}

struct VkStencilOpState {
    i32 failOp;
    i32 passOp;
    i32 depthFailOp;
    i32 compareOp;
    u32 compareMask;
    u32 writeMask;
    u32 reference;
}

struct VkPipelineDepthStencilStateCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 depthTest;
    u32 depthWrite;
    i32 depthCompare;
    u32 depthBounds;
    u32 stencilTest;
    VkStencilOpState front;
    VkStencilOpState back;
    f32 minDepthBounds;
    f32 maxDepthBounds;
}

struct VkPipelineColorBlendAttachmentState {
    u32 enable;
    i32 srcColor;
    i32 dstColor;
    i32 colorOp;
    i32 srcAlpha;
    i32 dstAlpha;
    i32 alphaOp;
    u32 writeMask;
}

struct VkPipelineColorBlendStateCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 logicOpEnable;
    i32 logicOp;
    u32 attachmentCount;
    *VkPipelineColorBlendAttachmentState attachments;
    [4]f32 constants;
}

struct VkPipelineDynamicStateCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 count;
    *i32 states;
}

struct VkPipelineRenderingCreateInfo {
    i32 sType;
    *u8 next;
    u32 viewMask;
    u32 colorCount;
    *i32 colorFormats;
    i32 depthFormat;
    i32 stencilFormat;
}

struct VkGraphicsPipelineCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 stageCount;
    *VkPipelineShaderStageCreateInfo stages;
    *VkPipelineVertexInputStateCreateInfo vertexInput;
    *VkPipelineInputAssemblyStateCreateInfo inputAssembly;
    *u8 tessellation;
    *VkPipelineViewportStateCreateInfo viewport;
    *VkPipelineRasterizationStateCreateInfo raster;
    *VkPipelineMultisampleStateCreateInfo multisample;
    *VkPipelineDepthStencilStateCreateInfo depthStencil;
    *VkPipelineColorBlendStateCreateInfo blend;
    *VkPipelineDynamicStateCreateInfo dynamic;
    u64 layout;
    u64 renderPass;
    u32 subpass;
    u64 basePipeline;
    i32 basePipelineIndex;
}

struct VkClearValue {
    [4]f32 v;    // a color, or depth then stencil
}

struct VkRenderingAttachmentInfo {
    i32 sType;
    *u8 next;
    u64 iview;
    i32 layout;
    u32 resolveMode;
    u64 resolveView;
    i32 resolveLayout;
    i32 loadOp;
    i32 storeOp;
    VkClearValue clear;
}

struct VkRenderingInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    VkRect2D area;
    u32 layerCount;
    u32 viewMask;
    u32 colorCount;
    *VkRenderingAttachmentInfo colors;
    *VkRenderingAttachmentInfo depth;
    *VkRenderingAttachmentInfo stencil;
}

struct VkBufferCopy {
    u64 src;
    u64 dst;
    u64 size;
}

struct VkImageBlit {
    VkImageSubresourceLayers src;
    [6]i32 srcOffsets;
    VkImageSubresourceLayers dst;
    [6]i32 dstOffsets;
}

struct VkComputePipelineCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    VkPipelineShaderStageCreateInfo stage;
    u64 layout;
    u64 basePipeline;
    i32 basePipelineIndex;
}

struct VkQueryPoolCreateInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    i32 queryType;
    u32 queryCount;
    u32 statistics;
}

struct VkCommandBufferInheritanceInfo {
    i32 sType;
    *u8 next;
    u64 renderPass;
    u32 subpass;
    u64 framebuffer;
    u32 occlusionQuery;
    u32 queryFlags;
    u32 statistics;
}

struct VkCommandBufferInheritanceRenderingInfo {
    i32 sType;
    *u8 next;
    u32 flags;
    u32 viewMask;
    u32 colorCount;
    *i32 colorFormats;
    i32 depthFormat;
    i32 stencilFormat;
    u32 samples;
}

struct VkImageCopy {
    VkImageSubresourceLayers src;
    [3]i32 srcOffset;
    VkImageSubresourceLayers dst;
    [3]i32 dstOffset;
    VkExtent3D extent;
}

// VkReadback is a readback's host-visible buffer and the submission that
// copies into it.
struct VkReadback {
    VkMem buf;
    u64 serial;
}

struct VkBufferImageCopy {
    u64 bufferOffset;
    u32 rowLength;
    u32 imageHeight;
    VkImageSubresourceLayers layers;
    [3]i32 offset;
    VkExtent3D extent;
}

// objects to destroy when a frame's fence has passed
const DOOM_BUFFER = 1;
const DOOM_MEMORY = 2;
const DOOM_IMAGE = 3;
const DOOM_VIEW = 4;
const DOOM_SAMPLER = 5;
const DOOM_MODULE = 6;
const DOOM_PIPELINE = 7;
const DOOM_LAYOUT = 8;
const DOOM_SET_LAYOUT = 9;
const DOOM_SET = 10;        // a: the pool, b: the set
const DOOM_FREE = 11;       // a: a malloc'ed block
const DOOM_SUBALLOC = 12;   // a: the VkBlock, b: offset << 32 | size

const VK_BLOCK_SIZE = 64 << 20;       // device-local memory comes in blocks of this
const VK_DEDICATED = 16 << 20;        // resources this large get their own allocation
const VK_HOST_BLOCK_SIZE = 16 << 20;  // host-visible memory for dynamic buffers comes in blocks of this
const VK_HOST_DEDICATED = 2 << 20;    // dynamic buffers this large get their own allocation

// VkBlock is a block of device memory that buffers (or images: the two
// never share a block, so buffer-image granularity cannot bite) are placed
// in: device-local, or host-visible and mapped for good (host, map) for
// dynamic buffers. free holds its free ranges, offset << 32 | size, by
// offset.
struct VkBlock {
    u64 mem;
    u32 typeIndex;
    bool images;
    bool host;
    *u8 map;
    List<u64> free;
}

// VkAlloc is where a resource's memory is: a block and an offset, or a
// dedicated allocation (block null).
struct VkAlloc {
    u64 mem;
    u64 offset;
    *VkBlock block;
    int size;
}

struct VkDoomed {
    int kind;
    u64 a;
    u64 b;
}

// VkMem is a buffer with its memory, mapped when host-visible.
struct VkMem {
    u64 buf;
    u64 mem;
    *u8 map;
    int size;
    VkAlloc alloc;       // for device-local buffers
}

struct VkBufObj {
    [2]VkMem copies;     // one for immutable buffers; two for dynamic ones
    int active;          // the copy draws read
}

struct VkImgObj {
    u64 image;
    u64 mem;
    u64 iview;           // every mip level and layer, for sampling (a cube or array view for those images)
    u64 aview;           // level 0, for passes (iview when there is one level)
    i32 format;
    u32 aspect;
    int levels;
    int samples;
    VkAlloc alloc;
    int layers;
    *u64 lviews;         // a layered render target's: level 0 of each layer, for passes
    i32 rest;            // the layout it rests in between passes and copies: LAYOUT_READ, or LAYOUT_GENERAL for a storage image
}

struct VkSmpObj {
    u64 sampler;
}

struct VkShaderObj {
    u64 module;
}

// VkSetCache is a descriptor set made for one pipeline layout from a
// bindings object (or none), for the ring of one generation.
struct VkSetCache {
    u32 layout;               // the VkLayout's id
    int gen;
    u64 dynKey;               // the dynamic storage buffers' copies it points at (vkDynKey)
    [2]u64 sets;
    [2]u64 pools;
}

// VkLayout is a pipeline layout and its two descriptor set layouts,
// shared by the pipelines whose stages bind the same kinds of resources,
// uniform blocks of the same sizes, at the same places: draws switching between them keep their descriptor
// sets bound.
struct VkLayout {
    u32 id;                   // never reused, so set caches can name it
    str key;
    int refs;
    u64 layout;
    [2]u64 setLayouts;
    [2]bool setUsed;          // the set has bindings
    [2]bool setNeedsBindings; // it has images or samplers
    int ndyn;                 // dynamic uniform offsets, in set then binding order
    [16]int dynSlots;         // the uniform slot of each
    VkSetCache own;           // sets that need no bindings object
}

struct VkPipeObj {
    u64 pipeline;
    *VkLayout lay;
}

const VK_BIND_CACHE = 4;

struct VkBindObj {
    [4]VkSetCache cache;
    int next;
}

// VkSecondary is a secondary command buffer with a pool of its own, so
// that threads translating a pass's streams in parallel each record one.
struct VkSecondary {
    u64 pool;
    *u8 cb;
}

const VK_PARALLEL_DRAWS = 1024;   // a pass with fewer draws is translated on one thread

// Vk is the backend state: the dispatch table, then the objects.
struct Vk {
    *u8 lib;
    extern c fn(*u8, *u8) : *u8 getInstanceProcAddr;
    extern c fn(*u8, *u8) : *u8 getDeviceProcAddr;
    extern c fn(*VkInstanceCreateInfo, *u8, **u8) : i32 createInstance;
    extern c fn(*u32) : i32 enumerateInstanceVersion;
    extern c fn(*u8, *u8) destroyInstance;
    extern c fn(*u8, *u32, **u8) : i32 enumeratePhysicalDevices;
    extern c fn(*u8, *u8) getPhysicalDeviceProperties;
    extern c fn(*u8, *u8) getPhysicalDeviceFeatures;
    extern c fn(*u8, *u8) getMemoryProperties;
    extern c fn(*u8, *u8, *u32, *u8) : i32 enumerateDeviceExtensions;
    extern c fn(*u8, *u32, *u8) getQueueFamilyProperties;
    extern c fn(*u8, u32, u64, *u32) : i32 getSurfaceSupport;
    extern c fn(*u8, u64, *VkSurfaceCapabilities) : i32 getSurfaceCapabilities;
    extern c fn(*u8, u64, *u32, *i32) : i32 getSurfaceFormats;
    extern c fn(*u8, u64, *u32, *i32) : i32 getSurfacePresentModes;
    extern c fn(*u8, u64, *u8) destroySurface;
    extern c fn(*u8, *VkDeviceCreateInfo, *u8, **u8) : i32 createDevice;
    extern c fn(*u8, *u8) destroyDevice;
    extern c fn(*u8, u32, u32, **u8) getDeviceQueue;
    extern c fn(*u8) : i32 deviceWaitIdle;
    extern c fn(*u8, *VkSwapchainCreateInfo, *u8, *u64) : i32 createSwapchain;
    extern c fn(*u8, u64, *u8) destroySwapchain;
    extern c fn(*u8, u64, *u32, *u64) : i32 getSwapchainImages;
    extern c fn(*u8, u64, u64, u64, u64, *u32) : i32 acquireNextImage;
    extern c fn(*u8, *VkPresentInfo) : i32 queuePresent;
    extern c fn(*u8, *VkCommandPoolCreateInfo, *u8, *u64) : i32 createCommandPool;
    extern c fn(*u8, u64, *u8) destroyCommandPool;
    extern c fn(*u8, *VkCommandBufferAllocateInfo, **u8) : i32 allocateCommandBuffers;
    extern c fn(*u8, *VkCommandBufferBeginInfo) : i32 beginCommandBuffer;
    extern c fn(*u8) : i32 endCommandBuffer;
    extern c fn(*u8, u32) : i32 resetCommandBuffer;
    extern c fn(*u8, u64, u32) : i32 resetCommandPool;
    extern c fn(*u8, u32, *VkSubmitInfo, u64) : i32 queueSubmit;
    extern c fn(*u8, *VkFlagsCreateInfo, *u8, *u64) : i32 createSemaphore;
    extern c fn(*u8, u64, *u8) destroySemaphore;
    extern c fn(*u8, *VkFlagsCreateInfo, *u8, *u64) : i32 createFence;
    extern c fn(*u8, u64, *u8) destroyFence;
    extern c fn(*u8, u32, *u64, u32, u64) : i32 waitForFences;
    extern c fn(*u8, u64) : i32 getFenceStatus;
    extern c fn(*u8, u64, i32, u64, i32, u32, *VkImageCopy) cmdCopyImage;
    extern c fn(*u8, u32, *u64) : i32 resetFences;
    extern c fn(*u8, *VkBufferCreateInfo, *u8, *u64) : i32 createBuffer;
    extern c fn(*u8, u64, *u8) destroyBuffer;
    extern c fn(*u8, u64, *VkMemoryRequirements) getBufferMemoryRequirements;
    extern c fn(*u8, u64, u64, u64) : i32 bindBufferMemory;
    extern c fn(*u8, *VkImageCreateInfo, *u8, *u64) : i32 createImage;
    extern c fn(*u8, u64, *u8) destroyImage;
    extern c fn(*u8, u64, *VkMemoryRequirements) getImageMemoryRequirements;
    extern c fn(*u8, u64, u64, u64) : i32 bindImageMemory;
    extern c fn(*u8, *VkMemoryAllocateInfo, *u8, *u64) : i32 allocateMemory;
    extern c fn(*u8, u64, *u8) freeMemory;
    extern c fn(*u8, u64, u64, u64, u32, **u8) : i32 mapMemory;
    extern c fn(*u8, *VkImageViewCreateInfo, *u8, *u64) : i32 createImageView;
    extern c fn(*u8, u64, *u8) destroyImageView;
    extern c fn(*u8, *VkSamplerCreateInfo, *u8, *u64) : i32 createSampler;
    extern c fn(*u8, u64, *u8) destroySampler;
    extern c fn(*u8, *VkShaderModuleCreateInfo, *u8, *u64) : i32 createShaderModule;
    extern c fn(*u8, u64, *u8) destroyShaderModule;
    extern c fn(*u8, *VkDescriptorSetLayoutCreateInfo, *u8, *u64) : i32 createSetLayout;
    extern c fn(*u8, u64, *u8) destroySetLayout;
    extern c fn(*u8, *VkPipelineLayoutCreateInfo, *u8, *u64) : i32 createPipelineLayout;
    extern c fn(*u8, u64, *u8) destroyPipelineLayout;
    extern c fn(*u8, *VkDescriptorPoolCreateInfo, *u8, *u64) : i32 createDescriptorPool;
    extern c fn(*u8, u64, *u8) destroyDescriptorPool;
    extern c fn(*u8, *VkDescriptorSetAllocateInfo, *u64) : i32 allocateDescriptorSets;
    extern c fn(*u8, u64, u32, *u64) : i32 freeDescriptorSets;
    extern c fn(*u8, u32, *VkWriteDescriptorSet, u32, *u8) updateDescriptorSets;
    extern c fn(*u8, u64, u32, *VkGraphicsPipelineCreateInfo, *u8, *u64) : i32 createGraphicsPipelines;
    extern c fn(*u8, u64, *u8) destroyPipeline;
    extern c fn(*u8, *VkPipelineCacheCreateInfo, *u8, *u64) : i32 createPipelineCache;
    extern c fn(*u8, u64, *u8) destroyPipelineCache;
    extern c fn(*u8, u64, *u64, *u8) : i32 getPipelineCacheData;
    extern c fn(*u8, u32, u32, u32, u32, *VkMemoryBarrier, u32, *u8, u32, *VkImageMemoryBarrier) cmdPipelineBarrier;
    extern c fn(*u8, *VkRenderingInfo) cmdBeginRendering;
    extern c fn(*u8) cmdEndRendering;
    extern c fn(*u8, i32, u64) cmdBindPipeline;
    extern c fn(*u8, u32, u32, *u64, *u64) cmdBindVertexBuffers;
    extern c fn(*u8, u64, u64, i32) cmdBindIndexBuffer;
    extern c fn(*u8, i32, u64, u32, u32, *u64, u32, *u32) cmdBindDescriptorSets;
    extern c fn(*u8, u32, u32, u32, u32) cmdDraw;
    extern c fn(*u8, u32, u32, u32, i32, u32) cmdDrawIndexed;
    extern c fn(*u8, u32, u32, *VkViewport) cmdSetViewport;
    extern c fn(*u8, u32, u32, *VkRect2D) cmdSetScissor;
    extern c fn(*u8, *f32) cmdSetBlendConstants;
    extern c fn(*u8, u64, u64, u32, *VkBufferCopy) cmdCopyBuffer;
    extern c fn(*u8, u64, u64, i32, u32, *VkBufferImageCopy) cmdCopyBufferToImage;
    extern c fn(*u8, i32, *u8) getFormatProperties;
    extern c fn(*u8, i32, i32, i32, u32, u32, *u8) : i32 getImageFormatProperties;
    extern c fn(*u8, u64, u32, *VkComputePipelineCreateInfo, *u8, *u64) : i32 createComputePipelines;
    extern c fn(*u8, u32, u32, u32) cmdDispatch;
    extern c fn(*u8, u64, u64, u32, u32) cmdDrawIndirect;
    extern c fn(*u8, u64, u64, u32, u32) cmdDrawIndexedIndirect;
    extern c fn(*u8, u64, u64) cmdDispatchIndirect;
    extern c fn(*u8, u64, i32, u64, i32, u32, *VkImageBlit, i32) cmdBlitImage;
    extern c fn(*u8, u64, u64, u64, u32) cmdFillBuffer;
    extern c fn(*u8, *VkQueryPoolCreateInfo, *u8, *u64) : i32 createQueryPool;
    extern c fn(*u8, u64, *u8) destroyQueryPool;
    extern c fn(*u8, u64, u32, u32, u64, *u8, u64, u32) : i32 getQueryPoolResults;
    extern c fn(*u8, u64, u32, u32) cmdResetQueryPool;
    extern c fn(*u8, u32, u64, u32) cmdWriteTimestamp;
    extern c fn(*u8, u64, u32, u32) cmdBeginQuery;
    extern c fn(*u8, u64, u32) cmdEndQuery;
    extern c fn(*u8, u32, **u8) cmdExecuteCommands;
    extern c fn(*u8, u64, i32, u64, u32, *VkBufferImageCopy) cmdCopyImageToBuffer;

    *u8 instance;
    *u8 physical;
    // the marks of BISMUTH_GFX_MARKS=1 (vkMarkInit): what the GPU began and ended
    extern c fn(*u8, u32, u64, u64, u32) cmdWriteMarker;
    VkMem marks;            // two u32 for each mark: begun, ended; VK_MARKS a frame in flight
    *VkMark markInfo;       // what each mark is
    [2]int marked;          // the slot's marks so far
    f32 timestampPeriod;    // nanoseconds a timestamp tick
    [55]u32 features;       // VkPhysicalDeviceFeatures: the optional ones the device has are enabled (VK_FEATURE_*)
    f32 maxAnisotropy;      // limits.maxSamplerAnisotropy
    u32 timestampBits;      // valid bits of the queue's timestamps; 0: none
    u64 queryPool;          // with Options.timing: two timestamps per frame in flight
    u64 occPool;            // occlusion queries: MAX_QUERY_BEGINS per frame in flight, made with the first Query
    [2]QueryUses occ;       // each frame slot's begins, numbered from slot * MAX_QUERY_BEGINS
    *DevState ds;           // the device, for harvesting query results
    [2]bool timed;          // the slot's frame wrote both
    [2]List<PassTime> stamped;   // per slot: the passes whose ends it stamped, in order (ms unset)
    f64 gpuMs;
    int setLock;            // vkSets while streams are translated in parallel
    [2]List<VkSecondary> secondaries;   // per frame in flight
    [2]int secUsed;
    *u8 device;
    *u8 queue;
    u32 family;
    u32 apiVersion;
    *u8 compute;            // its compute features (*VkCompute, vulkan_compute.bi)
    [1024]u8 memProps;      // VkPhysicalDeviceMemoryProperties
    u64 surface;
    u64 swapchain;
    i32 format;
    i32 colorSpace;
    i32 presentMode;
    u32 imageCount;
    u32 imageIndex;
    bool acquired;          // a swapchain image is acquired for this frame
    bool swapUsed;          // and a pass drew into it
    [8]u64 images;
    [8]u64 views;
    [8]u64 renderDone;      // per swapchain image
    VkImgObj depth;         // the window's depth buffer, with Options.depth
    VkImgObj msaa;          // the window's multisampled color target, with Options.samples > 1
    [2]u64 pools;           // a command pool per frame in flight, reset with its frame
    [2]*u8 cmd;
    [2]u64 acquiredSem;     // per frame in flight
    [2]u64 fences;
    [2]bool submitted;      // the slot's fence will be signaled
    u64 submits;            // frame command buffers submitted so far
    [2]u64 slotSerial;      // which of them each slot's fence signals
    u64 doneSerial;         // the last one known to have finished
    int slot;               // the frame in flight being recorded
    bool open;              // its command buffer is recording
    bool uploads;           // copies recorded since the last pass
    [2]List<VkDoomed> doomed;
    [4]VkMem spare;         // readback buffers whose bytes were taken, for the next ones (vkSpareReadback)
    [2]VkMem staging;
    [2]int stagingUsed;
    VkMem ring;             // uniforms: VK_FRAMES regions of ringRegion bytes
    int ringRegion;
    int ringUsed;
    int ringGen;
    List<u64> setPools;
    u64 emptySetLayout;
    List<*VkLayout> layouts;
    u32 nextLayout;
    List<*VkBlock> blocks;
    u64 pipelineCache;
    str pipelineCachePath;
    bool pipelineCacheDirty;

    // buffers over host memory (VK_EXT_external_memory_host), and the
    // storage binding limits
    extern c fn(*u8, i32, *u8, *VkHostPointerProps) : i32 getHostPointerProps;
    bool hostImport;        // the extension is on
    int  hostWhy;           // why it is not: 1 no extension, 2 no vkGetPhysicalDeviceProperties2, 3 no vkGetMemoryHostPointerPropertiesEXT
    u64  hostAlign;         // minImportedHostPointerAlignment
    u64  maxAlloc;          // maxMemoryAllocationSize
    u64  storageAlign;      // limits.minStorageBufferOffsetAlignment
    u32  maxStorageRange;   // limits.maxStorageBufferRange
    u32  vendor;            // VkPhysicalDeviceProperties.vendorID
    bool provided;          // getInstanceProcAddr came from provideVulkan
    // a device that copies its frames into memory (vkCopyTargets)
    bool copyPresent;
    *u8  copyPixels;        // where: width x height 32-bit pixels, row stride width * 4
    int  copyWidth;
    int  copyHeight;
    [2]VkImgObj copyImgs;   // a frame's color image, per frame in flight
    [2]VkMem copyBufs;      // and the host-visible buffer it is copied into
}

// ---------------------------------------------------------------- driver provider

// VkGetInstanceProcAddr is PFN_vkGetInstanceProcAddr: a loader's
// vkGetInstanceProcAddr, or an installable client driver's
// vk_icdGetInstanceProcAddr (each of Mesa's drivers exports one).
type VkGetInstanceProcAddr = extern c fn(*u8, *u8) : *u8;

fn vkProviderCell() : **u8 unsafe { mem.cast<*u8>(core.static<[1]int>("gfx.vkprovider")) }

// provideVulkan names the Vulkan driver the program links in: open,
// headless and openPixels then reach Vulkan through gipa, and not through
// the system's loader. On OSMX (--target osmx), which has no loader, it is
// the only way to Vulkan; with none, open says so (GfxError.Unavailable).
// gipa answers vkGetInstanceProcAddr's questions: a null instance for
// vkCreateInstance, vkEnumerateInstanceVersion and the other global
// commands, the instance for the rest, vkGetDeviceProcAddr included. A
// driver that wants vk_icdNegotiateLoaderICDInterfaceVersion called first
// (as a loader would) is the caller's to negotiate with. Devices opened
// before keep the driver they have.
fn provideVulkan(VkGetInstanceProcAddr gipa) unsafe { vkProviderCell()[0] = core.bitcast<*u8>(gipa); }

// withdrawVulkan forgets the driver provideVulkan named: later devices use
// the system's loader again, where there is one.
fn withdrawVulkan() unsafe { vkProviderCell()[0] = mem.null<u8>(); }

// vulkanProvided says whether provideVulkan has named a driver.
fn vulkanProvided() : bool unsafe { !mem.isNull(vkProviderCell()[0]) }

fn vkNull<T>() : T unsafe { core.bitcast<T>(mem.null<u8>()) }

// vkInst looks a function up through getInstanceProcAddr; a missing one
// names itself in missing.
fn vkInst<T>(*Vk v, *u8 inst, str name, ref str missing) : T unsafe {
    let p = v[0].getInstanceProcAddr(inst, name.cstr());
    if mem.isNull(p) && missing == "" { missing = name; }
    core.bitcast<T>(p)
}

fn vkDev<T>(*Vk v, str name, ref str missing) : T unsafe {
    let p = v[0].getDeviceProcAddr(v[0].device, name.cstr());
    if mem.isNull(p) && missing == "" { missing = name; }
    core.bitcast<T>(p)
}

// vkDev2 looks up a core name, else its extension's name.
fn vkDev2<T>(*Vk v, str name, str ext, ref str missing) : T unsafe {
    var p = v[0].getDeviceProcAddr(v[0].device, name.cstr());
    if mem.isNull(p) { p = v[0].getDeviceProcAddr(v[0].device, ext.cstr()); }
    if mem.isNull(p) && missing == "" { missing = name; }
    core.bitcast<T>(p)
}

fn vkCheck(i32 r, str what) : void ! GfxError {
    if r != 0 { return GfxError.Failed("{what} failed (VkResult {r})"); }
}

// fnOk reports whether a dispatch table entry was loaded.
fn fnOk<T>(T f) : bool unsafe { !mem.isNull(core.bitcast<*u8>(f)) }

fn vkState(*DevState s) : *Vk unsafe { mem.cast<Vk>(s[0].be) }

// ---------------------------------------------------------------- formats

fn vkFormat(PixelFormat f) : i32 {
    match f {
        Rgba8 => 37,
        Bgra8 => 44,
        R8 => 9,
        Rgba16F => 97,
        Rgba32F => 109,
        Depth32F => 126,
        R16F => 76,
        Rg16F => 83,
        R32F => 100,
        Rg32F => 103,
        Rgba16 => 91,
        Rgba8Srgb => 43,
        Bgra8Srgb => 50,
        Depth16 => 124,
        Depth24Stencil8 => 129,
        R32U => 98,
        Bc1 => 133,       // BC1_RGBA_UNORM_BLOCK
        Bc3 => 137,
        Bc5 => 141,
        Bc7 => 145,
        _ => 0,
    }
}

// vkDepthAspect is a depth format's aspects for barriers and attachments:
// depth, and stencil with it where the format has one.
fn vkDepthAspect(PixelFormat f) : u32 { hasStencil(f) ? 6 : 2 }

// vkSupports asks the device whether optimal-tiling images of a format
// can be sampled (and drawn into, for a render target).
fn vkSupports(*DevState s, PixelFormat f, bool target) : bool unsafe {
    let v = vkState(s);
    if isCompressed(f) && v[0].features[VK_FEATURE_TEXTURE_COMPRESSION_BC] == 0 { return false; }
    var [3]u32 fp;
    v[0].getFormatProperties(v[0].physical, vkFormat(f), mem.cast<u8>(mem.addr(fp)));
    let feats = fp[1];                    // optimalTilingFeatures
    var u32 want = isDepth(f) ? 0 : 1;    // SAMPLED_IMAGE (depth images are sampled where they are attachments)
    if target || isDepth(f) { want = want | (isDepth(f) ? 512 : 128); }    // DEPTH_STENCIL_ATTACHMENT, COLOR_ATTACHMENT
    (feats & want) == want
}

fn vkVertexFormat(ShaderVertexFormat f) : i32 {
    match f {
        Float => 100,
        Float2 => 103,
        Float3 => 106,
        Float4 => 109,
        Int => 99,
        Int2 => 102,
        Int3 => 105,
        Int4 => 108,
        Uint => 98,
        Uint2 => 101,
        Uint3 => 104,
        Uint4 => 107,
        Unorm8x4 => 37,
        Unorm8x2 => 16,
        Snorm8x2 => 17,
        Snorm8x4 => 38,
        Uint8x2 => 20,
        Uint8x4 => 41,
        Sint8x2 => 21,
        Sint8x4 => 42,
        Unorm16x2 => 77,
        Unorm16x4 => 91,
        Snorm16x2 => 78,
        Snorm16x4 => 92,
        Uint16x2 => 81,
        Uint16x4 => 95,
        Sint16x2 => 82,
        Sint16x4 => 96,
        Half2 => 83,
        Half4 => 97,
        Unorm1010102 => 64,       // A2B10G10R10_UNORM_PACK32: red in the low bits
        None => 0,
    }
}

// ---------------------------------------------------------------- open

// vkOpen sets up the device, or frees what it made and leaves be null.
fn vkOpen(*DevState s, window.Native n) : void ! GfxError unsafe {
    match vkOpenIn(s, n) {
        Ok => {},
        Err(e) => {
            if !mem.isNull(s[0].be) { vkDestroy(mem.cast<Vk>(s[0].be)); }
            s[0].be = mem.null<u8>();
            return e;
        },
    }
}

fn vkOpenIn(*DevState s, window.Native n) : void ! GfxError unsafe {
    // the driver: one the program linked in (provideVulkan), else the loader
    var gipa = vkProviderCell()[0];
    let provided = !mem.isNull(gipa);
    var handle = mem.null<u8>();
    if !provided {
        if VK_LIB == "" { return GfxError.Unavailable("no Vulkan driver: this OS has no Vulkan loader, and the program linked none in (gfx.provideVulkan)"); }
        let libm = dl.open(VK_LIB);
        if libm == null { return GfxError.Unavailable("{VK_LIB} is not installed (no Vulkan driver)"); }
        let lib = libm;
        gipa = lib.sym("vkGetInstanceProcAddr");
        if mem.isNull(gipa) { return GfxError.Unavailable("{VK_LIB} has no vkGetInstanceProcAddr"); }
        handle = lib.handle;
    }
    let loader = provided ? "the Vulkan driver (gfx.provideVulkan)" : "Vulkan loader";
    let v = mem.cast<Vk>(calloc(1, sizeof(Vk)));
    v[0].lib = handle;
    v[0].provided = provided;
    v[0].getInstanceProcAddr = core.bitcast<extern c fn(*u8, *u8) : *u8>(gipa);
    mem.write(mem.cast<List<VkDoomed>>(mem.addr(v[0].doomed)), 0, List<VkDoomed>());
    mem.write(mem.cast<List<VkDoomed>>(mem.addr(v[0].doomed)), 1, List<VkDoomed>());
    mem.write(mem.cast<List<VkSecondary>>(mem.addr(v[0].secondaries)), 0, List<VkSecondary>());
    mem.write(mem.cast<List<VkSecondary>>(mem.addr(v[0].secondaries)), 1, List<VkSecondary>());
    mem.write(mem.cast<List<PassTime>>(mem.addr(v[0].stamped)), 0, List<PassTime>());
    mem.write(mem.cast<List<PassTime>>(mem.addr(v[0].stamped)), 1, List<PassTime>());
    mem.write(mem.addr(v[0].setPools), 0, List<u64>());
    mem.write(mem.addr(v[0].layouts), 0, List<*VkLayout>());
    mem.write(mem.addr(v[0].blocks), 0, List<*VkBlock>());
    mem.write(mem.addr(v[0].pipelineCachePath), 0, "");
    s[0].be = mem.cast<u8>(v);
    v[0].ds = s;
    var missing = "";
    let none = mem.null<u8>();
    // a memory surface (OSMX's window, openPixels): no surface, swapchain
    // or WSI extension, as headless; frames are copied out at commit
    let copy = n.kind == window.NATIVE_OSMX;
    v[0].copyPresent = copy;
    v[0].copyPixels = n.display;
    let headless = s[0].headless || copy;

    // the instance, with the surface extensions this OS needs
    v[0].createInstance = vkInst(v, none, "vkCreateInstance", ref missing);
    if missing != "" { return GfxError.Unavailable("{loader} lacks {missing}"); }
    var u32 loaderVersion = 4198400;           // 1.1 when the loader cannot say
    var miss2 = "";
    v[0].enumerateInstanceVersion = vkInst(v, none, "vkEnumerateInstanceVersion", ref miss2);
    if fnOk(v[0].enumerateInstanceVersion) { v[0].enumerateInstanceVersion(mem.addr(loaderVersion)); }
    if loaderVersion < VK_API_1_2 { return GfxError.Unavailable("{loader} is older than Vulkan 1.2"); }
    var app = VkApplicationInfo {
        sType: 0, next: none, appName: "bismuth".cstr(), appVersion: 1,
        engineName: "bismuth gfx".cstr(), engineVersion: 2, apiVersion: loaderVersion >= VK_API_1_3 ? VK_API_1_3 : VK_API_1_2,
    };
    let surfaceExt = n.kind == window.NATIVE_WAYLAND ? "VK_KHR_wayland_surface" : VK_SURFACE_EXT;
    var [2]*u8 exts;
    exts[0] = "VK_KHR_surface".cstr();
    exts[1] = surfaceExt.cstr();
    var [1]*u8 layers;
    layers[0] = "VK_LAYER_KHRONOS_validation".cstr();
    var ici = VkInstanceCreateInfo {
        sType: 1, next: none, flags: 0, app: mem.addr(app), layerCount: s[0].debug ? 1 : 0, layers: mem.cast<*u8>(mem.addr(layers)),
        extensionCount: headless ? 0 : 2, extensions: mem.cast<*u8>(mem.addr(exts)),
    };
    var inst = none;
    var r = v[0].createInstance(mem.addr(ici), none, mem.addr(inst));
    if r != 0 && s[0].debug {
        eprint("gfx: no Vulkan validation layer (VkResult {r}); going on without it");
        ici.layerCount = 0;
        r = v[0].createInstance(mem.addr(ici), none, mem.addr(inst));
    }
    if r != 0 {
        if headless { return GfxError.Unavailable("vkCreateInstance failed (VkResult {r})"); }
        return GfxError.Unavailable("vkCreateInstance failed (VkResult {r}): no driver with {surfaceExt}");
    }
    v[0].instance = inst;
    v[0].destroyInstance = vkInst(v, inst, "vkDestroyInstance", ref missing);
    v[0].enumeratePhysicalDevices = vkInst(v, inst, "vkEnumeratePhysicalDevices", ref missing);
    v[0].getPhysicalDeviceProperties = vkInst(v, inst, "vkGetPhysicalDeviceProperties", ref missing);
    v[0].getPhysicalDeviceFeatures = vkInst(v, inst, "vkGetPhysicalDeviceFeatures", ref missing);
    v[0].getMemoryProperties = vkInst(v, inst, "vkGetPhysicalDeviceMemoryProperties", ref missing);
    v[0].enumerateDeviceExtensions = vkInst(v, inst, "vkEnumerateDeviceExtensionProperties", ref missing);
    v[0].getQueueFamilyProperties = vkInst(v, inst, "vkGetPhysicalDeviceQueueFamilyProperties", ref missing);
    v[0].getFormatProperties = vkInst(v, inst, "vkGetPhysicalDeviceFormatProperties", ref missing);
    v[0].getImageFormatProperties = vkInst(v, inst, "vkGetPhysicalDeviceImageFormatProperties", ref missing);
    v[0].createDevice = vkInst(v, inst, "vkCreateDevice", ref missing);
    v[0].getDeviceProcAddr = vkInst(v, inst, "vkGetDeviceProcAddr", ref missing);
    if !headless {
        v[0].getSurfaceSupport = vkInst(v, inst, "vkGetPhysicalDeviceSurfaceSupportKHR", ref missing);
        v[0].getSurfaceCapabilities = vkInst(v, inst, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR", ref missing);
        v[0].getSurfaceFormats = vkInst(v, inst, "vkGetPhysicalDeviceSurfaceFormatsKHR", ref missing);
        v[0].getSurfacePresentModes = vkInst(v, inst, "vkGetPhysicalDeviceSurfacePresentModesKHR", ref missing);
        v[0].destroySurface = vkInst(v, inst, "vkDestroySurfaceKHR", ref missing);
    }
    if missing != "" { return GfxError.Unavailable("Vulkan instance lacks {missing}"); }

    if !headless {
        match vkSurface(v, n) {
            Ok(sf) => { v[0].surface = sf; },
            Err(e) => { return e; },
        }
    }

    // a GPU with a queue family that draws (and presents to the surface),
    // and dynamic rendering; discrete GPUs first, then integrated, then
    // anything (lavapipe)
    var u32 count = 0;
    v[0].enumeratePhysicalDevices(inst, mem.addr(count), mem.null<*u8>());
    if count == 0 { return GfxError.Unavailable("no Vulkan devices"); }
    if count > 16 { count = 16; }
    var [16]*u8 pds;
    v[0].enumeratePhysicalDevices(inst, mem.addr(count), mem.cast<*u8>(mem.addr(pds)));
    let props = calloc(1, 1024);
    defer free(props);
    var best = -1;
    var bestScore = -1;
    var u32 bestFamily = 0;
    var bestNeedsExt = false;
    var reason = "no Vulkan device can present to this window";
    var i = 0;
    while i < int(count) {
        v[0].getPhysicalDeviceProperties(pds[i], props);
        let api = mem.cast<u32>(props)[0];
        let kind = mem.cast<i32>(props)[4];        // deviceType
        let score = kind == 2 ? 3 : kind == 1 ? 2 : 1;
        let fam = vkFindFamily(v, pds[i], headless);
        let needsExt = api < VK_API_1_3;
        var ok = fam >= 0;
        if ok && api < VK_API_1_2 { ok = false; reason = "the Vulkan device is older than 1.2"; }
        if ok && needsExt && !vkHasExt(v, pds[i], "VK_KHR_dynamic_rendering") {
            ok = false;
            reason = "the Vulkan device has neither 1.3 nor VK_KHR_dynamic_rendering";
        }
        if ok && score > bestScore {
            best = i;
            bestScore = score;
            bestFamily = u32.wrap(fam);
            bestNeedsExt = needsExt;
        }
        i += 1;
    }
    if best < 0 { return GfxError.Unavailable(reason); }
    v[0].physical = pds[best];
    v[0].family = bestFamily;
    v[0].getPhysicalDeviceProperties(v[0].physical, props);
    v[0].apiVersion = mem.cast<u32>(props)[0];
    let namep = mem.offset(props, 20);
    s[0].adapter = core.strFromBytes(namep, core.strlen(namep));
    v[0].timestampPeriod = mem.cast<f32>(mem.offset(props, 720))[0];     // limits.timestampPeriod
    v[0].timestampBits = vkTimestampBits(v, v[0].physical, int(bestFamily));
    v[0].gpuMs = -1.0;
    v[0].getMemoryProperties(v[0].physical, mem.cast<u8>(mem.addr(v[0].memProps)));

    // the optional features std.gfx uses, where the device has them
    var [55]u32 have;
    v[0].getPhysicalDeviceFeatures(v[0].physical, mem.cast<u8>(mem.addr(have)));
    // (robust buffers: a shader that reads past the end of one gets a value,
    // as on Direct3D and Metal; without it the read may reset the GPU)
    for f in [VK_FEATURE_ROBUST_BUFFER_ACCESS, VK_FEATURE_INDEPENDENT_BLEND, VK_FEATURE_DEPTH_BIAS_CLAMP, VK_FEATURE_SAMPLER_ANISOTROPY, VK_FEATURE_TEXTURE_COMPRESSION_BC,
        VK_FEATURE_STORAGE_WRITE_WITHOUT_FORMAT, VK_FEATURE_OCCLUSION_QUERY_PRECISE] {
        v[0].features[f] = have[f];
    }
    v[0].maxAnisotropy = mem.cast<f32>(mem.offset(props, 568))[0];     // limits.maxSamplerAnisotropy
    let vc = vkComputeInit(v, props);
    v[0].compute = mem.cast<u8>(vc);

    let hostExt = vkProbeHostImport(v, props);

    // the device and its queue, with dynamic rendering on
    var f32 prio = 1.0;
    var qci = VkDeviceQueueCreateInfo { sType: 2, next: none, flags: 0, family: bestFamily, count: 1, priorities: mem.addr(prio) };
    var [5]*u8 dexts;
    var u32 ndext = 0;
    if !headless {
        dexts[0] = "VK_KHR_swapchain".cstr();
        ndext = 1;
    }
    if bestNeedsExt {
        dexts[int(ndext)] = "VK_KHR_dynamic_rendering".cstr();
        ndext += 1;
    }
    if vc[0].coopExt {
        dexts[int(ndext)] = "VK_KHR_cooperative_matrix".cstr();
        ndext += 1;
    }
    if hostExt {
        dexts[int(ndext)] = "VK_EXT_external_memory_host".cstr();
        ndext += 1;
    }
    let marks = (os.env("BISMUTH_GFX_MARKS") ?? "") == "1" && vkHasExt(v, v[0].physical, "VK_AMD_buffer_marker");
    if marks {
        dexts[int(ndext)] = "VK_AMD_buffer_marker".cstr();
        ndext += 1;
    }
    var dyn = VkDynamicRenderingFeatures { sType: 1000044003, next: none, dynamicRendering: 1 };
    var dci = VkDeviceCreateInfo {
        sType: 3, next: vkComputeChain(vc, mem.cast<u8>(mem.addr(dyn))), flags: 0, queueInfoCount: 1, queueInfos: mem.addr(qci),
        layerCount: 0, layers: mem.null<*u8>(), extensionCount: ndext, extensions: mem.cast<*u8>(mem.addr(dexts)),
        features: mem.cast<u8>(mem.addr(v[0].features)),
    };
    var dev = none;
    let rd = v[0].createDevice(v[0].physical, mem.addr(dci), none, mem.addr(dev));
    if rd != 0 { return GfxError.Failed("vkCreateDevice failed (VkResult {rd})"); }
    v[0].device = dev;
    vkLoadDevice(v, headless, ref missing);
    if missing != "" { return GfxError.Unavailable("Vulkan device lacks {missing}"); }
    if hostExt { vkLoadHostImport(v); }
    var q = none;
    v[0].getDeviceQueue(dev, bestFamily, 0, mem.addr(q));
    v[0].queue = q;
    vkOpenPipelineCache(v, props);
    if marks { vkMarkInit(v); }

    if headless {
        s[0].swapFormat = copy ? vkCopyFormat() : PixelFormat.Rgba8;
    } else {
        vkPickSurfaceFormat(s, v)?;
    }

    // per-frame command buffers, fences and semaphores
    for f in 0..VK_FRAMES {
        // TRANSIENT: reset whole with vkResetCommandPool every frame, as drivers prefer to resetting buffers
        var pci = VkCommandPoolCreateInfo { sType: 39, next: none, flags: 1, family: bestFamily };
        vkCheck(v[0].createCommandPool(dev, mem.addr(pci), none, mem.addr(v[0].pools[f])), "vkCreateCommandPool")?;
        var ai = VkCommandBufferAllocateInfo { sType: 40, next: none, pool: v[0].pools[f], level: 0, count: 1 };
        vkCheck(v[0].allocateCommandBuffers(dev, mem.addr(ai), mem.offset(mem.cast<*u8>(mem.addr(v[0].cmd)), f)), "vkAllocateCommandBuffers")?;
    }
    var fi = 0;
    while fi < VK_FRAMES {
        var sci = VkFlagsCreateInfo { sType: 9, next: none, flags: 0 };
        vkCheck(v[0].createSemaphore(dev, mem.addr(sci), none, mem.addr(v[0].acquiredSem[fi])), "vkCreateSemaphore")?;
        var fci = VkFlagsCreateInfo { sType: 8, next: none, flags: 1 };     // signaled
        vkCheck(v[0].createFence(dev, mem.addr(fci), none, mem.addr(v[0].fences[fi])), "vkCreateFence")?;
        v[0].submitted[fi] = true;
        fi += 1;
    }
    var eci = VkDescriptorSetLayoutCreateInfo { sType: 32, next: none, flags: 0, bindingCount: 0, bindings: mem.null<VkDescriptorSetLayoutBinding>() };
    vkCheck(v[0].createSetLayout(dev, mem.addr(eci), none, mem.addr(v[0].emptySetLayout)), "vkCreateDescriptorSetLayout")?;
    vkGrowRing(v, 1 << 20)?;
    if s[0].timing && v[0].timestampBits > 0 && v[0].timestampPeriod > 0.0 {
        var qi = VkQueryPoolCreateInfo { sType: 11, next: none, flags: 0, queryType: 2, queryCount: u32(VK_STAMPS * VK_FRAMES), statistics: 0 };   // TIMESTAMP
        vkCheck(v[0].createQueryPool(dev, mem.addr(qi), none, mem.addr(v[0].queryPool)), "vkCreateQueryPool")?;
    }
    if copy {
        vkCopyTargets(s, v)?;
    } else if !headless {
        vkSwapchain(s, v)?;
    }
}

// vkTimestampBits is the valid bits of a queue family's timestamps.
fn vkTimestampBits(*Vk v, *u8 pd, int family) : u32 unsafe {
    var u32 n = 0;
    v[0].getQueueFamilyProperties(pd, mem.addr(n), mem.null<u8>());
    if n > 32 { n = 32; }
    let fp = calloc(32, 24);
    defer free(fp);
    v[0].getQueueFamilyProperties(pd, mem.addr(n), fp);
    if family >= int(n) { return 0; }
    mem.cast<u32>(fp)[family * 6 + 2]
}

fn vkLoadDevice(*Vk v, bool headless, ref str missing) unsafe {
    v[0].destroyDevice = vkDev(v, "vkDestroyDevice", ref missing);
    v[0].getDeviceQueue = vkDev(v, "vkGetDeviceQueue", ref missing);
    v[0].deviceWaitIdle = vkDev(v, "vkDeviceWaitIdle", ref missing);
    if !headless {
        v[0].createSwapchain = vkDev(v, "vkCreateSwapchainKHR", ref missing);
        v[0].destroySwapchain = vkDev(v, "vkDestroySwapchainKHR", ref missing);
        v[0].getSwapchainImages = vkDev(v, "vkGetSwapchainImagesKHR", ref missing);
        v[0].acquireNextImage = vkDev(v, "vkAcquireNextImageKHR", ref missing);
        v[0].queuePresent = vkDev(v, "vkQueuePresentKHR", ref missing);
    }
    v[0].createCommandPool = vkDev(v, "vkCreateCommandPool", ref missing);
    v[0].destroyCommandPool = vkDev(v, "vkDestroyCommandPool", ref missing);
    v[0].allocateCommandBuffers = vkDev(v, "vkAllocateCommandBuffers", ref missing);
    v[0].beginCommandBuffer = vkDev(v, "vkBeginCommandBuffer", ref missing);
    v[0].endCommandBuffer = vkDev(v, "vkEndCommandBuffer", ref missing);
    v[0].resetCommandBuffer = vkDev(v, "vkResetCommandBuffer", ref missing);
    v[0].resetCommandPool = vkDev(v, "vkResetCommandPool", ref missing);
    v[0].queueSubmit = vkDev(v, "vkQueueSubmit", ref missing);
    v[0].createSemaphore = vkDev(v, "vkCreateSemaphore", ref missing);
    v[0].destroySemaphore = vkDev(v, "vkDestroySemaphore", ref missing);
    v[0].createFence = vkDev(v, "vkCreateFence", ref missing);
    v[0].destroyFence = vkDev(v, "vkDestroyFence", ref missing);
    v[0].waitForFences = vkDev(v, "vkWaitForFences", ref missing);
    v[0].getFenceStatus = vkDev(v, "vkGetFenceStatus", ref missing);
    v[0].cmdCopyImage = vkDev(v, "vkCmdCopyImage", ref missing);
    v[0].resetFences = vkDev(v, "vkResetFences", ref missing);
    v[0].createBuffer = vkDev(v, "vkCreateBuffer", ref missing);
    v[0].destroyBuffer = vkDev(v, "vkDestroyBuffer", ref missing);
    v[0].getBufferMemoryRequirements = vkDev(v, "vkGetBufferMemoryRequirements", ref missing);
    v[0].bindBufferMemory = vkDev(v, "vkBindBufferMemory", ref missing);
    v[0].createImage = vkDev(v, "vkCreateImage", ref missing);
    v[0].destroyImage = vkDev(v, "vkDestroyImage", ref missing);
    v[0].getImageMemoryRequirements = vkDev(v, "vkGetImageMemoryRequirements", ref missing);
    v[0].bindImageMemory = vkDev(v, "vkBindImageMemory", ref missing);
    v[0].allocateMemory = vkDev(v, "vkAllocateMemory", ref missing);
    v[0].freeMemory = vkDev(v, "vkFreeMemory", ref missing);
    v[0].mapMemory = vkDev(v, "vkMapMemory", ref missing);
    v[0].createImageView = vkDev(v, "vkCreateImageView", ref missing);
    v[0].destroyImageView = vkDev(v, "vkDestroyImageView", ref missing);
    v[0].createSampler = vkDev(v, "vkCreateSampler", ref missing);
    v[0].destroySampler = vkDev(v, "vkDestroySampler", ref missing);
    v[0].createShaderModule = vkDev(v, "vkCreateShaderModule", ref missing);
    v[0].destroyShaderModule = vkDev(v, "vkDestroyShaderModule", ref missing);
    v[0].createSetLayout = vkDev(v, "vkCreateDescriptorSetLayout", ref missing);
    v[0].destroySetLayout = vkDev(v, "vkDestroyDescriptorSetLayout", ref missing);
    v[0].createPipelineLayout = vkDev(v, "vkCreatePipelineLayout", ref missing);
    v[0].destroyPipelineLayout = vkDev(v, "vkDestroyPipelineLayout", ref missing);
    v[0].createDescriptorPool = vkDev(v, "vkCreateDescriptorPool", ref missing);
    v[0].destroyDescriptorPool = vkDev(v, "vkDestroyDescriptorPool", ref missing);
    v[0].allocateDescriptorSets = vkDev(v, "vkAllocateDescriptorSets", ref missing);
    v[0].freeDescriptorSets = vkDev(v, "vkFreeDescriptorSets", ref missing);
    v[0].updateDescriptorSets = vkDev(v, "vkUpdateDescriptorSets", ref missing);
    v[0].createGraphicsPipelines = vkDev(v, "vkCreateGraphicsPipelines", ref missing);
    v[0].destroyPipeline = vkDev(v, "vkDestroyPipeline", ref missing);
    v[0].createPipelineCache = vkDev(v, "vkCreatePipelineCache", ref missing);
    v[0].destroyPipelineCache = vkDev(v, "vkDestroyPipelineCache", ref missing);
    v[0].getPipelineCacheData = vkDev(v, "vkGetPipelineCacheData", ref missing);
    v[0].cmdPipelineBarrier = vkDev(v, "vkCmdPipelineBarrier", ref missing);
    v[0].cmdBeginRendering = vkDev2(v, "vkCmdBeginRendering", "vkCmdBeginRenderingKHR", ref missing);
    v[0].cmdEndRendering = vkDev2(v, "vkCmdEndRendering", "vkCmdEndRenderingKHR", ref missing);
    v[0].cmdBindPipeline = vkDev(v, "vkCmdBindPipeline", ref missing);
    v[0].cmdBindVertexBuffers = vkDev(v, "vkCmdBindVertexBuffers", ref missing);
    v[0].cmdBindIndexBuffer = vkDev(v, "vkCmdBindIndexBuffer", ref missing);
    v[0].cmdBindDescriptorSets = vkDev(v, "vkCmdBindDescriptorSets", ref missing);
    v[0].cmdDraw = vkDev(v, "vkCmdDraw", ref missing);
    v[0].cmdDrawIndexed = vkDev(v, "vkCmdDrawIndexed", ref missing);
    v[0].cmdSetViewport = vkDev(v, "vkCmdSetViewport", ref missing);
    v[0].cmdSetScissor = vkDev(v, "vkCmdSetScissor", ref missing);
    v[0].cmdSetBlendConstants = vkDev(v, "vkCmdSetBlendConstants", ref missing);
    v[0].cmdCopyBuffer = vkDev(v, "vkCmdCopyBuffer", ref missing);
    v[0].cmdCopyBufferToImage = vkDev(v, "vkCmdCopyBufferToImage", ref missing);
    v[0].createComputePipelines = vkDev(v, "vkCreateComputePipelines", ref missing);
    v[0].cmdDispatch = vkDev(v, "vkCmdDispatch", ref missing);
    v[0].cmdDrawIndirect = vkDev(v, "vkCmdDrawIndirect", ref missing);
    v[0].cmdDrawIndexedIndirect = vkDev(v, "vkCmdDrawIndexedIndirect", ref missing);
    v[0].cmdDispatchIndirect = vkDev(v, "vkCmdDispatchIndirect", ref missing);
    v[0].cmdBlitImage = vkDev(v, "vkCmdBlitImage", ref missing);
    v[0].cmdFillBuffer = vkDev(v, "vkCmdFillBuffer", ref missing);
    v[0].createQueryPool = vkDev(v, "vkCreateQueryPool", ref missing);
    v[0].destroyQueryPool = vkDev(v, "vkDestroyQueryPool", ref missing);
    v[0].getQueryPoolResults = vkDev(v, "vkGetQueryPoolResults", ref missing);
    v[0].cmdResetQueryPool = vkDev(v, "vkCmdResetQueryPool", ref missing);
    v[0].cmdWriteTimestamp = vkDev(v, "vkCmdWriteTimestamp", ref missing);
    v[0].cmdBeginQuery = vkDev(v, "vkCmdBeginQuery", ref missing);
    v[0].cmdEndQuery = vkDev(v, "vkCmdEndQuery", ref missing);
    v[0].cmdExecuteCommands = vkDev(v, "vkCmdExecuteCommands", ref missing);
    // last: vkDestroy takes it as the sign of a complete table
    v[0].cmdCopyImageToBuffer = vkDev(v, "vkCmdCopyImageToBuffer", ref missing);
}

// vkProbeHostImport reads the storage binding limits from the device's
// properties (props), and whether it imports host memory and with what
// alignment and size; it reports whether to enable
// VK_EXT_external_memory_host.
fn vkProbeHostImport(*Vk v, *u8 props) : bool unsafe {
    v[0].vendor = mem.cast<u32>(props)[2];
    v[0].storageAlign = mem.cast<u64>(mem.offset(props, 624))[0];          // limits.minStorageBufferOffsetAlignment
    v[0].maxStorageRange = mem.cast<u32>(mem.offset(props, 324))[0];       // limits.maxStorageBufferRange
    v[0].maxAlloc = 0;
    if !vkHasExt(v, v[0].physical, "VK_EXT_external_memory_host") {
        v[0].hostWhy = 1;
        return false;
    }
    var miss = "";
    let extern c fn(*u8, *u8) props2 = vkInst(v, v[0].instance, "vkGetPhysicalDeviceProperties2", ref miss);
    if miss != "" {
        v[0].hostWhy = 2;
        return false;
    }
    var m3 = VkMaintenance3Props { sType: 1000168000, next: mem.null<u8>(), maxPerSetDescriptors: 0, maxMemoryAllocationSize: 0 };
    var hp = VkHostImportProps { sType: 1000178002, next: mem.cast<u8>(mem.addr(m3)), minImportedHostPointerAlignment: 0 };
    let p2 = calloc(1, 1024);         // VkPhysicalDeviceProperties2: sType, next, then the properties
    defer free(p2);
    mem.cast<i32>(p2)[0] = 1000059001;
    mem.cast<*u8>(mem.offset(p2, 8))[0] = mem.cast<u8>(mem.addr(hp));
    props2(v[0].physical, p2);
    v[0].hostAlign = hp.minImportedHostPointerAlignment < 1 ? 4096 : hp.minImportedHostPointerAlignment;
    v[0].maxAlloc = m3.maxMemoryAllocationSize;
    true
}

// vkLoadHostImport looks up vkGetMemoryHostPointerPropertiesEXT once the
// device has the extension on.
fn vkLoadHostImport(*Vk v) unsafe {
    var miss = "";
    v[0].getHostPointerProps = vkDev(v, "vkGetMemoryHostPointerPropertiesEXT", ref miss);
    v[0].hostImport = miss == "";
    if miss != "" { v[0].hostWhy = 3; }
}

// vkFindFamily returns a queue family of pd with graphics that presents to
// the surface (any with graphics when headless), or -1.
fn vkFindFamily(*Vk v, *u8 pd, bool headless) : int unsafe {
    var u32 n = 0;
    v[0].getQueueFamilyProperties(pd, mem.addr(n), mem.null<u8>());
    if n > 32 { n = 32; }
    let fp = calloc(32, 24);
    defer free(fp);
    v[0].getQueueFamilyProperties(pd, mem.addr(n), fp);
    var i = 0;
    while i < int(n) {
        let flags = mem.cast<u32>(fp)[i * 6];
        var u32 ok = 1;
        if !headless { v[0].getSurfaceSupport(pd, u32.wrap(i), v[0].surface, mem.addr(ok)); }
        if (flags & 1) != 0 && ok != 0 { return i; }
        i += 1;
    }
    -1
}

// vkHasExt reports whether the device offers an extension.
fn vkHasExt(*Vk v, *u8 pd, str name) : bool unsafe {
    var u32 n = 0;
    v[0].enumerateDeviceExtensions(pd, mem.null<u8>(), mem.addr(n), mem.null<u8>());
    if n == 0 { return false; }
    let buf = calloc(int(n), 260);         // VkExtensionProperties
    defer free(buf);
    v[0].enumerateDeviceExtensions(pd, mem.null<u8>(), mem.addr(n), buf);
    var i = 0;
    while i < int(n) {
        let p = mem.offset(buf, i * 260);
        if core.strFromBytes(p, core.strlen(p)) == name { return true; }
        i += 1;
    }
    false
}

fn vkPickSurfaceFormat(*DevState s, *Vk v) : void ! GfxError unsafe {
    // BGRA8 UNORM as on D3D and Metal, else RGBA8 UNORM
    var u32 nf = 0;
    v[0].getSurfaceFormats(v[0].physical, v[0].surface, mem.addr(nf), mem.null<i32>());
    if nf == 0 { return GfxError.Failed("the surface has no formats"); }
    if nf > 64 { nf = 64; }
    var [128]i32 fmts;
    v[0].getSurfaceFormats(v[0].physical, v[0].surface, mem.addr(nf), mem.cast<i32>(mem.addr(fmts)));
    v[0].format = 0;
    var j = 0;
    while j < int(nf) {
        if fmts[2 * j] == 44 || (fmts[2 * j] == 37 && v[0].format != 44) {
            v[0].format = fmts[2 * j];
            v[0].colorSpace = fmts[2 * j + 1];
        }
        j += 1;
    }
    if v[0].format == 0 { return GfxError.Failed("the surface offers neither BGRA8 nor RGBA8 (first format {fmts[0]})"); }
    s[0].swapFormat = v[0].format == 44 ? PixelFormat.Bgra8 : PixelFormat.Rgba8;
    vkPickPresentMode(s, v);
}

// the present mode: FIFO (always there) with vsync; else MAILBOX, IMMEDIATE
fn vkPickPresentMode(*DevState s, *Vk v) unsafe {
    s[0].vsyncChanged = false;
    v[0].presentMode = 2;
    if !s[0].vsync {
        var u32 nm = 0;
        v[0].getSurfacePresentModes(v[0].physical, v[0].surface, mem.addr(nm), mem.null<i32>());
        if nm > 16 { nm = 16; }
        var [16]i32 modes;
        v[0].getSurfacePresentModes(v[0].physical, v[0].surface, mem.addr(nm), mem.cast<i32>(mem.addr(modes)));
        var k = 0;
        while k < int(nm) {
            if modes[k] == 1 { v[0].presentMode = 1; }
            if modes[k] == 0 && v[0].presentMode == 2 { v[0].presentMode = 0; }
            k += 1;
        }
    }
}

// ---------------------------------------------------------------- memory

// vkMemType finds a memory type among bits with the flags, or -1.
fn vkMemType(*Vk v, u32 bits, u32 want) : int unsafe {
    let mp = mem.cast<u32>(mem.addr(v[0].memProps));
    let n = int(mp[0]);
    var i = 0;
    while i < n && i < 32 {
        let flags = mp[1 + 2 * i];
        if ((bits >> u32.wrap(i)) & 1) != 0 && (flags & want) == want { return i; }
        i += 1;
    }
    -1
}

fn vkAllocate(*Vk v, VkMemoryRequirements req, u32 want, u32 fallback) : u64 ! GfxError unsafe {
    var t = vkMemType(v, req.typeBits, want);
    if t < 0 { t = vkMemType(v, req.typeBits, fallback); }
    if t < 0 { return GfxError.Failed("no Vulkan memory type for {req.size} bytes (flags {want})"); }
    var ai = VkMemoryAllocateInfo { sType: 5, next: mem.null<u8>(), size: req.size, typeIndex: u32.wrap(t) };
    var u64 m = 0;
    let r = v[0].allocateMemory(v[0].device, mem.addr(ai), mem.null<u8>(), mem.addr(m));
    if r != 0 { return GfxError.Failed("vkAllocateMemory of {req.size} bytes failed (VkResult {r})"); }
    m
}

// vkSuballoc places a resource with these requirements in a block of
// device-local memory, making a block when none has room; large ones get
// their own allocation.
fn vkSuballoc(*Vk v, VkMemoryRequirements req, bool images) : VkAlloc ! GfxError unsafe {
    let size = int(req.size);
    if size > VK_DEDICATED {
        let m = vkAllocate(v, req, 1, 0)?;
        return VkAlloc { mem: m, offset: 0, block: mem.null<VkBlock>(), size: size };
    }
    var t = vkMemType(v, req.typeBits, 1);
    if t < 0 { t = vkMemType(v, req.typeBits, 0); }
    if t < 0 { return GfxError.Failed("no Vulkan memory type for {size} bytes"); }
    let align = int(req.alignment) < 1 ? 1 : int(req.alignment);
    for b in v[0].blocks {
        if int(b[0].typeIndex) != t || b[0].images != images || b[0].host { continue; }
        let off = vkTakeRange(ref b[0].free, size, align);
        if off >= 0 { return VkAlloc { mem: b[0].mem, offset: u64(off), block: b, size: size }; }
    }
    var ai = VkMemoryAllocateInfo { sType: 5, next: mem.null<u8>(), size: u64(VK_BLOCK_SIZE), typeIndex: u32.wrap(t) };
    var u64 m = 0;
    let r = v[0].allocateMemory(v[0].device, mem.addr(ai), mem.null<u8>(), mem.addr(m));
    if r != 0 {
        // no room for a block: try this resource on its own
        let own = vkAllocate(v, req, 1, 0)?;
        return VkAlloc { mem: own, offset: 0, block: mem.null<VkBlock>(), size: size };
    }
    let b = mem.cast<VkBlock>(calloc(1, sizeof(VkBlock)));
    b[0].mem = m;
    b[0].typeIndex = u32.wrap(t);
    b[0].images = images;
    mem.write(mem.addr(b[0].free), 0, List<u64>());
    ref b[0].free.push(u64(VK_BLOCK_SIZE));          // offset 0, the whole block
    ref v[0].blocks.push(b);
    let off = vkTakeRange(ref b[0].free, size, align);
    VkAlloc { mem: m, offset: u64(off), block: b, size: size }
}

// vkHostSuballoc places a buffer in a block of host-visible, coherent
// memory that stays mapped, making a block when none has room. Making a
// dynamic buffer then costs no vkAllocateMemory and no vkMapMemory (each a
// trip to the kernel: about 0.3 ms on Windows, and the allocations count
// against maxMemoryAllocationCount). Fails where the block cannot be made,
// for the caller to give the buffer its own memory instead.
fn vkHostSuballoc(*Vk v, VkMemoryRequirements req) : VkAlloc ! GfxError unsafe {
    let size = int(req.size);
    var t = vkMemType(v, req.typeBits, 6);       // HOST_VISIBLE | HOST_COHERENT
    if t < 0 { return GfxError.Failed("no coherent host-visible Vulkan memory type"); }
    // alignment: the buffer's own (which covers minStorageBufferOffsetAlignment
    // for storage buffers); blocks hold only buffers, so no buffer-image
    // granularity applies
    let align = int(req.alignment) < 1 ? 1 : int(req.alignment);
    for b in v[0].blocks {
        if !b[0].host || int(b[0].typeIndex) != t { continue; }
        let off = vkTakeRange(ref b[0].free, size, align);
        if off >= 0 { return VkAlloc { mem: b[0].mem, offset: u64(off), block: b, size: size }; }
    }
    var ai = VkMemoryAllocateInfo { sType: 5, next: mem.null<u8>(), size: u64(VK_HOST_BLOCK_SIZE), typeIndex: u32.wrap(t) };
    var u64 m = 0;
    let r = v[0].allocateMemory(v[0].device, mem.addr(ai), mem.null<u8>(), mem.addr(m));
    if r != 0 { return GfxError.Failed("vkAllocateMemory of a {VK_HOST_BLOCK_SIZE}-byte host block failed (VkResult {r})"); }
    var p = mem.null<u8>();
    let rm = v[0].mapMemory(v[0].device, m, 0, VK_WHOLE, 0, mem.addr(p));
    if rm != 0 {
        v[0].freeMemory(v[0].device, m, mem.null<u8>());
        return GfxError.Failed("vkMapMemory of a host block failed (VkResult {rm})");
    }
    let b = mem.cast<VkBlock>(calloc(1, sizeof(VkBlock)));
    b[0].mem = m;
    b[0].typeIndex = u32.wrap(t);
    b[0].host = true;
    b[0].map = p;
    mem.write(mem.addr(b[0].free), 0, List<u64>());
    ref b[0].free.push(u64(VK_HOST_BLOCK_SIZE));
    ref v[0].blocks.push(b);
    let off = vkTakeRange(ref b[0].free, size, align);
    VkAlloc { mem: m, offset: u64(off), block: b, size: size }
}

// vkTakeRange takes size bytes at a multiple of align from the first free
// range with room, or returns -1.
fn vkTakeRange(ref List<u64> free, int size, int align) : int {
    for i in 0..free.len() {
        let x = free[i];
        let off = int(x >> 32);
        let n = int(x & 4294967295);
        let at = (off + align - 1) / align * align;
        if at + size > off + n { continue; }
        let tail = off + n - (at + size);
        // the head stays where it is, the tail goes after it
        if at > off {
            free[i] = (u64(off) << 32) | u64(at - off);
            if tail > 0 { ref free.insert(i + 1, (u64(at + size) << 32) | u64(tail)); }
        } else if tail > 0 {
            free[i] = (u64(at + size) << 32) | u64(tail);
        } else {
            ref free.remove(i);
        }
        return at;
    }
    -1
}

// vkGiveRange returns a range to the block's free list, joining neighbours.
fn vkGiveRange(ref List<u64> free, int off, int size) {
    var i = 0;
    while i < free.len() && int(free[i] >> 32) < off { i += 1; }
    var start = off;
    var end = off + size;
    if i > 0 {
        let p = free[i - 1];
        if int(p >> 32) + int(p & 4294967295) == start {
            start = int(p >> 32);
            ref free.remove(i - 1);
            i -= 1;
        }
    }
    if i < free.len() && int(free[i] >> 32) == end {
        end = int(free[i] >> 32) + int(free[i] & 4294967295);
        ref free.remove(i);
    }
    ref free.insert(i, (u64(start) << 32) | u64(end - start));
}

// vkFreeAlloc frees memory now: the GPU must be done with it.
fn vkFreeAlloc(*Vk v, VkAlloc a) unsafe {
    if mem.isNull(mem.cast<u8>(a.block)) {
        if a.mem != 0 { v[0].freeMemory(v[0].device, a.mem, mem.null<u8>()); }
        return;
    }
    vkGiveRange(ref a.block[0].free, int(a.offset), a.size);
}

fn vkDoomAlloc(*Vk v, VkAlloc a) unsafe {
    if mem.isNull(mem.cast<u8>(a.block)) {
        vkDoom(v, DOOM_MEMORY, a.mem, 0);
        return;
    }
    vkDoom(v, DOOM_SUBALLOC, core.bitcast<u64>(mem.cast<u8>(a.block)), (a.offset << 32) | u64(a.size));
}

// vkMakeBuffer makes a buffer with its own memory: host-visible and mapped
// when host is set, else device-local.
// vkMakeReadback is a host buffer the GPU copies into for the CPU to read:
// HOST_CACHED where the device has such memory, so reading it back is a
// memcpy from cached memory.
fn vkMakeReadback(*Vk v, int size) : VkMem ! GfxError unsafe { vkMakeBufferFlags(v, size, 2, true, 14) }   // TRANSFER_DST

// READBACK_KEPT is the largest readback buffer kept for reuse, in bytes.
const READBACK_KEPT = 64 * 1048576;

// vkSpareReadback is a readback buffer of at least size bytes: a kept one
// that is not much too large, else a new one with some room, since a
// program that reads back each frame (a part of the screen, say) reads a
// little more or less every time. A new buffer each frame costs an
// allocation, a map and a free, which are calls into the kernel, or out of
// a virtual machine.
fn vkSpareReadback(*Vk v, int size) : VkMem ! GfxError unsafe {
    var best = -1;
    for i in 0..4 {
        let k = v[0].spare[i];
        if k.buf == 0 || k.size < size || k.size > max(size * 4, 262144) { continue; }
        if best < 0 || k.size < v[0].spare[best].size { best = i; }
    }
    if best >= 0 {
        let k = v[0].spare[best];
        v[0].spare[best] = vkNoMem();
        return k;
    }
    vkMakeReadback(v, size >= READBACK_KEPT ? size : (size + size / 4 + 65535) / 65536 * 65536)
}

// vkKeepReadback keeps a readback buffer that the GPU has finished with. A
// full set lets its smallest go.
fn vkKeepReadback(*Vk v, VkMem m) unsafe {
    if m.size > READBACK_KEPT { vkDoomMem(v, m); return; }
    var at = 0;
    for i in 0..4 { if v[0].spare[i].size < v[0].spare[at].size { at = i; } }
    if v[0].spare[at].size >= m.size { vkDoomMem(v, m); return; }
    if v[0].spare[at].buf != 0 { vkDoomMem(v, v[0].spare[at]); }
    v[0].spare[at] = m;
}

fn vkNoMem() : VkMem unsafe {
    VkMem { buf: 0, mem: 0, map: mem.null<u8>(), size: 0, alloc: VkAlloc { mem: 0, offset: 0, block: mem.null<VkBlock>(), size: 0 } }
}

fn vkMakeBuffer(*Vk v, int size, u32 usage, bool host) : VkMem ! GfxError unsafe { vkMakeBufferFlags(v, size, usage, host, 6) }

// vkMakeDynamic makes one copy of a dynamic buffer: host-visible and
// mapped, placed in a host block (vkHostSuballoc) when it is small, else
// with its own memory as vkMakeBuffer. Its memory is freed through
// vkDoomMem as any buffer's; it is never unmapped on its own.
fn vkMakeDynamic(*Vk v, int size, u32 usage) : VkMem ! GfxError unsafe {
    if size > VK_HOST_DEDICATED { return vkMakeBuffer(v, size, usage, true); }
    let dev = v[0].device;
    var ci = VkBufferCreateInfo {
        sType: 12, next: mem.null<u8>(), flags: 0, size: u64(size), usage: usage, sharingMode: 0, familyCount: 0, families: mem.null<u32>(),
    };
    var u64 b = 0;
    vkCheck(v[0].createBuffer(dev, mem.addr(ci), mem.null<u8>(), mem.addr(b)), "vkCreateBuffer")?;
    var req = VkMemoryRequirements { size: 0, alignment: 0, typeBits: 0 };
    v[0].getBufferMemoryRequirements(dev, b, mem.addr(req));
    let a = match vkHostSuballoc(v, req) {
        Ok(a) => a,
        Err(_) => {
            v[0].destroyBuffer(dev, b, mem.null<u8>());
            return vkMakeBuffer(v, size, usage, true);
        },
    };
    let rb = v[0].bindBufferMemory(dev, b, a.mem, a.offset);
    if rb != 0 {
        v[0].destroyBuffer(dev, b, mem.null<u8>());
        vkFreeAlloc(v, a);
        return GfxError.Failed("vkBindBufferMemory (dynamic) failed (VkResult {rb})");
    }
    VkMem { buf: b, mem: 0, map: mem.offset(a.block[0].map, int(a.offset)), size: size, alloc: a }
}

fn vkMakeBufferFlags(*Vk v, int size, u32 usage, bool host, u32 hostFlags) : VkMem ! GfxError unsafe {
    let dev = v[0].device;
    var ci = VkBufferCreateInfo {
        sType: 12, next: mem.null<u8>(), flags: 0, size: u64(size), usage: usage, sharingMode: 0, familyCount: 0, families: mem.null<u32>(),
    };
    var u64 b = 0;
    vkCheck(v[0].createBuffer(dev, mem.addr(ci), mem.null<u8>(), mem.addr(b)), "vkCreateBuffer")?;
    var req = VkMemoryRequirements { size: 0, alignment: 0, typeBits: 0 };
    v[0].getBufferMemoryRequirements(dev, b, mem.addr(req));
    if !host {
        let a = match vkSuballoc(v, req, false) {
            Ok(a) => a,
            Err(e) => {
                v[0].destroyBuffer(dev, b, mem.null<u8>());
                return e;
            },
        };
        v[0].bindBufferMemory(dev, b, a.mem, a.offset);
        return VkMem { buf: b, mem: 0, map: mem.null<u8>(), size: size, alloc: a };
    }
    let m = match vkAllocate(v, req, hostFlags, hostFlags == 6 ? 2 : 6) {
        Ok(m) => m,
        Err(e) => {
            v[0].destroyBuffer(dev, b, mem.null<u8>());
            return e;
        },
    };
    v[0].bindBufferMemory(dev, b, m, 0);
    var p = mem.null<u8>();
    if host {
        let r = v[0].mapMemory(dev, m, 0, VK_WHOLE, 0, mem.addr(p));
        if r != 0 {
            v[0].destroyBuffer(dev, b, mem.null<u8>());
            v[0].freeMemory(dev, m, mem.null<u8>());
            return GfxError.Failed("vkMapMemory failed (VkResult {r})");
        }
    }
    VkMem { buf: b, mem: m, map: p, size: size, alloc: VkAlloc { mem: 0, offset: 0, block: mem.null<VkBlock>(), size: 0 } }
}

fn vkDoom(*Vk v, int kind, u64 a, u64 b) unsafe {
    if a == 0 && b == 0 { return; }
    // the frame being recorded may use it; between frames, the last one
    // submitted may: it goes once that frame's slot is waited for
    let f = v[0].open ? v[0].slot : (v[0].slot + VK_FRAMES - 1) % VK_FRAMES;
    let l = mem.offset(mem.cast<List<VkDoomed>>(mem.addr(v[0].doomed)), f);
    ref l[0].push(VkDoomed { kind: kind, a: a, b: b });
}

fn vkDoomMem(*Vk v, VkMem m) unsafe {
    vkDoom(v, DOOM_BUFFER, m.buf, 0);
    if m.mem != 0 { vkDoom(v, DOOM_MEMORY, m.mem, 0); } else { vkDoomAlloc(v, m.alloc); }
}

fn vkKill(*Vk v, VkDoomed d) unsafe {
    let dev = v[0].device;
    let none = mem.null<u8>();
    let k = d.kind;
    if k == DOOM_BUFFER { v[0].destroyBuffer(dev, d.a, none); }
    else if k == DOOM_MEMORY { v[0].freeMemory(dev, d.a, none); }
    else if k == DOOM_IMAGE { v[0].destroyImage(dev, d.a, none); }
    else if k == DOOM_VIEW { v[0].destroyImageView(dev, d.a, none); }
    else if k == DOOM_SAMPLER { v[0].destroySampler(dev, d.a, none); }
    else if k == DOOM_MODULE { v[0].destroyShaderModule(dev, d.a, none); }
    else if k == DOOM_PIPELINE { v[0].destroyPipeline(dev, d.a, none); }
    else if k == DOOM_LAYOUT { v[0].destroyPipelineLayout(dev, d.a, none); }
    else if k == DOOM_SET_LAYOUT { v[0].destroySetLayout(dev, d.a, none); }
    else if k == DOOM_SET {
        var set = d.b;
        v[0].freeDescriptorSets(dev, d.a, 1, mem.addr(set));
    } else if k == DOOM_FREE { free(core.bitcast<*u8>(d.a)); }
    else if k == DOOM_SUBALLOC {
        let b = mem.cast<VkBlock>(core.bitcast<*u8>(d.a));
        vkGiveRange(ref b[0].free, int(d.b >> 32), int(d.b & 4294967295));
    }
}

// vkKillSlot destroys what slot f's frame doomed; its fence has passed.
fn vkKillSlot(*Vk v, int f) unsafe {
    let l = mem.offset(mem.cast<List<VkDoomed>>(mem.addr(v[0].doomed)), f);
    for d in l[0] { vkKill(v, d); }
    ref l[0].clear();
}

// ---------------------------------------------------------------- frames

fn vkLost(*Vk v, i32 r) unsafe {
    let what = vkMarkReport(v);
    panic("gfx: the GPU stopped answering, and its device is lost (VkResult {r}){what}");
}

// ---------------------------------------------------------------- marks

// With BISMUTH_GFX_MARKS=1 and a driver that has VK_AMD_buffer_marker,
// the GPU itself writes down each draw and dispatch it begins and ends, into
// memory the program can read after the device is lost. The message of a lost
// device then names the work that never ended.

const VK_MARKS = 32768;     // a frame's most

struct VkMark {
    u32 pass;               // the pass's number in its frame
    u32 op;
    u32 a;                  // vertices, indices or groups; the byte offset of indirect arguments
    u32 b;                  // instances
    u32 vsLen;              // the sizes of the SPIR-V: they tell the shaders apart
    u32 fsLen;
    [48]u8 label;           // the pass's
}

fn vkMarkInit(*Vk v) unsafe {
    let name = "vkCmdWriteBufferMarkerAMD";
    var missing = "";
    v[0].cmdWriteMarker = vkDev(v, name, ref missing);
    if missing != "" { return; }
    match vkMakeReadback(v, VK_FRAMES * VK_MARKS * 8) {
        Ok(m) => {
            v[0].marks = m;
            v[0].markInfo = mem.cast<VkMark>(calloc(VK_FRAMES * VK_MARKS, sizeof(VkMark)));
            vkZero(m.map, VK_FRAMES * VK_MARKS * 8);
        },
        Err(e) => {},
    }
}

fn vkZero(*u8 p, int n) unsafe {
    let w = mem.cast<u64>(p);
    for i in 0..n / 8 { w[i] = 0; }
}

fn vkMarking(*Vk v) : bool unsafe { !mem.isNull(v[0].markInfo) }

// vkMark starts mark for one draw or dispatch, and gives its number (-1:
// none left, or no marks). Streams recorded in parallel take numbers in turn.
fn vkMark(*Vk v, *u8 cb, *PassRec rec, *PipelineObj po, int op, u32 a, u32 b) : int unsafe {
    if !vkMarking(v) { return -1; }
    let f = v[0].slot;
    let k = core.atomicAddAt(mem.addr(v[0].marked[f]), 1);
    if k >= VK_MARKS { return -1; }
    let at = f * VK_MARKS + k;
    let m = mem.offset(v[0].markInfo, at);
    m[0].op = u32(op);
    m[0].a = a;
    m[0].b = b;
    m[0].vsLen = u32.wrap(po[0].stageCode(0).spirv.len());
    m[0].fsLen = po[0].compute ? 0 : u32.wrap(po[0].stageCode(1).spirv.len());
    let l = rec[0].desc.label;
    let n = min(l.len(), 47);
    for i in 0..n { m[0].label[i] = l.byteAt(i); }
    m[0].label[n] = 0;
    v[0].cmdWriteMarker(cb, STAGE_TOP, v[0].marks.buf, u64(at * 8), 1);
    k
}

fn vkMarkEnd(*Vk v, *u8 cb, int k) unsafe {
    if k < 0 { return; }
    v[0].cmdWriteMarker(cb, STAGE_BOTTOM, v[0].marks.buf, u64((v[0].slot * VK_MARKS + k) * 8 + 4), 1);
}

// vkMarkReport lists what the GPU began and never ended, "" without marks.
fn vkMarkReport(*Vk v) : str unsafe {
    if !vkMarking(v) { return ""; }
    var b = StrBuf.new();
    let w = mem.cast<u32>(v[0].marks.map);
    for f in 0..VK_FRAMES {
        let n = min(v[0].marked[f], VK_MARKS);
        var begun = 0;
        var ended = 0;
        var shown = 0;
        for k in 0..n {
            let at = f * VK_MARKS + k;
            if w[at * 2] != 0 { begun += 1; }
            if w[at * 2 + 1] != 0 { ended += 1; }
        }
        ref b.write("\n  frame slot {f}{f == v[0].slot ? " (current)" : ""}: {n} draws recorded, {begun} begun, {ended} ended");
        for k in 0..n {
            let at = f * VK_MARKS + k;
            if w[at * 2] == 0 || w[at * 2 + 1] != 0 || shown >= 24 { continue; }
            shown += 1;
            let m = mem.offset(v[0].markInfo, at);
            let lp = mem.cast<u8>(mem.addr(m[0].label));
            ref b.write("\n    not ended: {k} \"{core.strFromBytes(lp, core.strlen(lp))}\" op {m[0].op} a {m[0].a} b {m[0].b} shaders {m[0].vsLen}/{m[0].fsLen}");
        }
    }
    ref b.take()
}

// vkWaitSlot waits for frame slot f's submission. A GPU that hangs is reset
// by the system and its device is lost for good: nothing it was given ends,
// and a wait without a limit would keep the program there for ever. So the
// wait comes back each second, and a lost device ends the program with a
// message. Not every driver reports that to a wait. No frame of a window takes
// half a minute, so that tells there; a device without a window may compute
// for as long as it likes.
fn vkWaitSlot(*Vk v, int f) unsafe {
    var waited = 0;
    loop {
        let r = v[0].waitForFences(v[0].device, 1, mem.addr(v[0].fences[f]), 1, 1000000000);
        if r == VK_SUCCESS { return; }
        waited += 1;
        if r != VK_TIMEOUT || (waited >= 30 && v[0].ds[0].win != null) { vkLost(v, r); }
    }
}

// vkFrame makes sure the frame's command buffer is recording: it waits
// for the slot's last frame, frees what that frame doomed, and starts the
// staging and uniform regions over.
fn vkFrame(*Vk v) unsafe {
    if v[0].open { return; }
    let f = v[0].slot;
    let dev = v[0].device;
    if v[0].submitted[f] {
        vkWaitSlot(v, f);
        v[0].resetFences(dev, 1, mem.addr(v[0].fences[f]));
        v[0].submitted[f] = false;
        if v[0].slotSerial[f] > v[0].doneSerial { v[0].doneSerial = v[0].slotSerial[f]; }
        if v[0].timed[f] { vkReadTimestamps(v, f); }
        vkHarvestQueries(v, f);
    }
    v[0].timed[f] = false;
    ref vkStamped(v, f)[0].clear();
    vkKillSlot(v, f);
    let room = v[0].staging[f];
    if room.size > VK_STAGING_KEPT && v[0].stagingUsed[f] < room.size / 4 {
        vkDoomMem(v, room);
        v[0].staging[f] = VkMem { buf: 0, mem: 0, map: mem.null<u8>(), size: 0, alloc: room.alloc };
    }
    if vkMarking(v) {
        vkZero(mem.offset(v[0].marks.map, f * VK_MARKS * 8), min(v[0].marked[f], VK_MARKS) * 8);
        v[0].marked[f] = 0;
    }
    v[0].stagingUsed[f] = 0;
    v[0].ringUsed = 0;
    v[0].secUsed[f] = 0;
    let cb = v[0].cmd[f];
    v[0].resetCommandPool(dev, v[0].pools[f], 0);
    var bi = VkCommandBufferBeginInfo { sType: 42, next: mem.null<u8>(), flags: 1, inheritance: mem.null<u8>() };
    v[0].beginCommandBuffer(cb, mem.addr(bi));
    if v[0].queryPool != 0 {
        v[0].cmdResetQueryPool(cb, v[0].queryPool, u32.wrap(f * VK_STAMPS), u32(VK_STAMPS));
        v[0].cmdWriteTimestamp(cb, STAGE_TOP, v[0].queryPool, u32.wrap(f * VK_STAMPS));
    }
    // the slot's occlusion queries, before any pass begins one
    if v[0].occPool != 0 { v[0].cmdResetQueryPool(cb, v[0].occPool, u32.wrap(f * MAX_QUERY_BEGINS), u32(MAX_QUERY_BEGINS)); }
    v[0].open = true;
}

// vkQueryInit makes the occlusion query pool, the first time a Query is
// made; a frame already recording resets its slot's queries now.
fn vkQueryInit(*DevState s) : void ! GfxError unsafe {
    let v = vkState(s);
    if v[0].occPool != 0 { return; }
    var qi = VkQueryPoolCreateInfo { sType: 11, next: mem.null<u8>(), flags: 0, queryType: 0, queryCount: u32(VK_FRAMES * MAX_QUERY_BEGINS), statistics: 0 };   // OCCLUSION
    vkCheck(v[0].createQueryPool(v[0].device, mem.addr(qi), mem.null<u8>(), mem.addr(v[0].occPool)), "vkCreateQueryPool (occlusion)")?;
    if v[0].open {
        let f = v[0].slot;
        v[0].cmdResetQueryPool(v[0].cmd[f], v[0].occPool, u32.wrap(f * MAX_QUERY_BEGINS), u32(MAX_QUERY_BEGINS));
    }
}

fn vkOcc(*Vk v, int f) : *QueryUses unsafe { mem.offset(mem.cast<QueryUses>(mem.addr(v[0].occ)), f) }

// vkHarvestQueries reads the occlusion queries frame slot f began, once
// the GPU has finished its submissions, into their results.
fn vkHarvestQueries(*Vk v, int f) unsafe {
    let qu = vkOcc(v, f);
    let n = qu[0].n;
    if n == 0 { return; }
    let data = mem.alloc<i64>(n);
    let r = v[0].getQueryPoolResults(v[0].device, v[0].occPool, u32.wrap(f * MAX_QUERY_BEGINS), u32.wrap(n), u64(n * 8), mem.cast<u8>(data), 8, 1);   // 64-bit
    if r == VK_SUCCESS {
        queryHarvest(v[0].ds, qu, data);
    } else {
        qu[0].n = 0;
    }
    mem.free(data);
}

// vkQueryPoll harvests the slots whose submissions have finished, asking
// their fences without waiting, the older first.
fn vkQueryPoll(*DevState s) unsafe {
    let v = vkState(s);
    if v[0].occPool == 0 { return; }
    for k in 0..VK_FRAMES {
        let f = (v[0].slot + k) % VK_FRAMES;
        // a slot recording now has harvested what it submitted before
        if v[0].submitted[f] && vkOcc(v, f)[0].n > 0 && v[0].getFenceStatus(v[0].device, v[0].fences[f]) == 0 { vkHarvestQueries(v, f); }
    }
}

fn vkStamped(*Vk v, int f) : *List<PassTime> unsafe { mem.offset(mem.cast<List<PassTime>>(mem.addr(v[0].stamped)), f) }

// vkStampPass stamps the end of the pass just recorded, while the slot has
// stamps left.
fn vkStampPass(*Vk v, *u8 cb, *PassRec rec) unsafe {
    if v[0].queryPool == 0 { return; }
    let f = v[0].slot;
    let l = vkStamped(v, f);
    let n = l[0].len();
    if n >= VK_STAMPS - 2 { return; }
    v[0].cmdWriteTimestamp(cb, STAGE_BOTTOM, v[0].queryPool, u32.wrap(f * VK_STAMPS + 2 + n));
    ref l[0].push(PassTime { label: rec[0].desc.label, compute: rec[0].compute, ms: 0.0 });
}

// vkReadTimestamps reads the GPU time of the frame slot f finished, and
// of its stamped passes into the device's gpuPasses.
fn vkReadTimestamps(*Vk v, int f) unsafe {
    let l = vkStamped(v, f);
    let n = 2 + l[0].len();
    let t = mem.alloc<u64>(n);
    defer mem.free(t);
    let r = v[0].getQueryPoolResults(v[0].device, v[0].queryPool, u32.wrap(f * VK_STAMPS), u32.wrap(n), u64(n * 8), mem.cast<u8>(t), 8, 1);   // 64-bit
    if r != 0 { return; }
    var u64 mask = VK_WHOLE;
    if v[0].timestampBits < 64 { mask = (u64(1) << u64(v[0].timestampBits)) - 1; }
    let scale = f64(v[0].timestampPeriod) / 1000000.0;
    v[0].gpuMs = f64((t[1] - t[0]) & mask) * scale;
    var out = List<PassTime>();
    var prev = t[0];
    for k in 0..l[0].len() {
        let at = t[2 + k];
        var p = l[0][k];
        p.ms = f64((at - prev) & mask) * scale;
        ref out.push(p);
        prev = at;
    }
    v[0].ds[0].gpuPasses = out;
}

// vkStage returns room for n bytes in the frame's staging buffer, as the
// buffer and the offset; a larger buffer replaces it when it is full.
fn vkStage(*Vk v, int n, ref u64 buf) : int unsafe {
    let f = v[0].slot;
    let off = (v[0].stagingUsed[f] + 15) & -16;
    if off + n > v[0].staging[f].size {
        var size = v[0].staging[f].size * 2;
        if size < (4 << 20) { size = 4 << 20; }
        while size < n { size *= 2; }
        let old = v[0].staging[f];
        let nb = vkMakeBuffer(v, size, 1, true).expect("gfx: Vulkan staging buffer");
        // copies already recorded this frame read the old one
        if old.buf != 0 { vkDoomMem(v, old); }
        v[0].staging[f] = nb;
        v[0].stagingUsed[f] = n;
        buf = nb.buf;
        return 0;
    }
    v[0].stagingUsed[f] = off + n;
    buf = v[0].staging[f].buf;
    off
}

fn vkStagePtr(*Vk v, int off) : *u8 unsafe { mem.offset(v[0].staging[v[0].slot].map, off) }

// vkGrowRing makes a uniform ring with regions of at least size bytes.
fn vkGrowRing(*Vk v, int size) : void ! GfxError unsafe {
    var region = v[0].ringRegion * 2;
    if region < size { region = size; }
    let nb = vkMakeBuffer(v, region * VK_FRAMES, 16, true)?;     // UNIFORM_BUFFER
    if v[0].ring.buf != 0 { vkDoomMem(v, v[0].ring); }
    v[0].ring = nb;
    v[0].ringRegion = region;
    v[0].ringGen += 1;
}

// vkImageBarrier moves every mip level of an image between layouts.
fn vkImageBarrier(*Vk v, *u8 cb, u64 image, u32 aspect, i32 from, i32 to, u32 srcAccess, u32 dstAccess, u32 srcStage, u32 dstStage) unsafe {
    vkLevelBarrier(v, cb, image, aspect, 0, VK_ALL_LEVELS, from, to, srcAccess, dstAccess, srcStage, dstStage);
}

// VkBarriers gathers image barriers to record in one vkCmdPipelineBarrier.
struct VkBarriers {
    [12]VkImageMemoryBarrier b;     // 8 color targets, a resolve image and depth
    int n;
    u32 src;
    u32 dst;
}

fn vkBarriers() : VkBarriers unsafe {
    var [12]VkImageMemoryBarrier none;
    VkBarriers { b: none, n: 0, src: 0, dst: 0 }
}

impl VkBarriers {
    // add moves every level of an image between layouts.
    fn add(ref self, u64 image, u32 aspect, i32 from, i32 to, u32 srcAccess, u32 dstAccess, u32 srcStage, u32 dstStage) unsafe {
        self.b[self.n] = VkImageMemoryBarrier {
            sType: 45, next: mem.null<u8>(), srcAccess: srcAccess, dstAccess: dstAccess, oldLayout: from, newLayout: to,
            srcFamily: 4294967295, dstFamily: 4294967295, image: image,
            range: VkImageSubresourceRange { aspectMask: aspect, baseMipLevel: 0, levelCount: VK_ALL_LEVELS, baseArrayLayer: 0, layerCount: VK_ALL_LAYERS },
        };
        self.n += 1;
        self.src = self.src | srcStage;
        self.dst = self.dst | dstStage;
    }

    fn record(ref self, *Vk v, *u8 cb) unsafe {
        if self.n == 0 { return; }
        v[0].cmdPipelineBarrier(cb, self.src, self.dst, 0, 0, mem.null<VkMemoryBarrier>(), 0, mem.null<u8>(), u32.wrap(self.n),
            mem.cast<VkImageMemoryBarrier>(mem.addr(self.b)));
        self.n = 0;
        self.src = 0;
        self.dst = 0;
    }
}

// vkLevelBarrier moves count mip levels from base.
fn vkLevelBarrier(*Vk v, *u8 cb, u64 image, u32 aspect, int base, u32 count, i32 from, i32 to, u32 srcAccess, u32 dstAccess, u32 srcStage, u32 dstStage) unsafe {
    var b = VkImageMemoryBarrier {
        sType: 45, next: mem.null<u8>(), srcAccess: srcAccess, dstAccess: dstAccess, oldLayout: from, newLayout: to,
        srcFamily: 4294967295, dstFamily: 4294967295, image: image,
        range: VkImageSubresourceRange { aspectMask: aspect, baseMipLevel: u32.wrap(base), levelCount: count, baseArrayLayer: 0, layerCount: VK_ALL_LAYERS },
    };
    v[0].cmdPipelineBarrier(cb, srcStage, dstStage, 0, 0, mem.null<VkMemoryBarrier>(), 0, mem.null<u8>(), 1, mem.addr(b));
}

fn vkMemoryBarrier(*Vk v, *u8 cb, u32 srcAccess, u32 dstAccess, u32 srcStage, u32 dstStage) unsafe {
    var b = VkMemoryBarrier { sType: 46, next: mem.null<u8>(), srcAccess: srcAccess, dstAccess: dstAccess };
    v[0].cmdPipelineBarrier(cb, srcStage, dstStage, 0, 1, mem.addr(b), 0, mem.null<u8>(), 0, mem.null<VkImageMemoryBarrier>());
}

// ---------------------------------------------------------------- swapchain

// vkSwapchain (re)creates the swapchain for the device's current size.
fn vkSwapchain(*DevState s, *Vk v) : void ! GfxError unsafe {
    let dev = v[0].device;
    let none = mem.null<u8>();
    v[0].deviceWaitIdle(dev);
    var caps = VkSurfaceCapabilities {
        minImageCount: 0, maxImageCount: 0,
        currentExtent: VkExtent2D { width: 0, height: 0 }, minImageExtent: VkExtent2D { width: 0, height: 0 },
        maxImageExtent: VkExtent2D { width: 0, height: 0 }, maxImageArrayLayers: 0, supportedTransforms: 0,
        currentTransform: 0, supportedCompositeAlpha: 0, supportedUsageFlags: 0,
    };
    vkCheck(v[0].getSurfaceCapabilities(v[0].physical, v[0].surface, mem.addr(caps)), "vkGetPhysicalDeviceSurfaceCapabilitiesKHR")?;
    var w = u32.wrap(s[0].width);
    var h = u32.wrap(s[0].height);
    if caps.currentExtent.width != 4294967295 {
        w = caps.currentExtent.width;
        h = caps.currentExtent.height;
    }
    w = w < caps.minImageExtent.width ? caps.minImageExtent.width : w > caps.maxImageExtent.width ? caps.maxImageExtent.width : w;
    h = h < caps.minImageExtent.height ? caps.minImageExtent.height : h > caps.maxImageExtent.height ? caps.maxImageExtent.height : h;
    if w == 0 || h == 0 { return; }     // minimized: no swapchain until it has a size
    var images = caps.minImageCount + 1;
    if caps.maxImageCount != 0 && images > caps.maxImageCount { images = caps.maxImageCount; }
    if images > 8 { images = 8; }
    var alpha = u32(1);
    if (caps.supportedCompositeAlpha & 1) == 0 {
        alpha = caps.supportedCompositeAlpha & (0 - caps.supportedCompositeAlpha);   // lowest bit
    }
    let old = v[0].swapchain;
    var ci = VkSwapchainCreateInfo {
        sType: 1000001000, next: none, flags: 0, surface: v[0].surface, minImageCount: images,
        imageFormat: v[0].format, imageColorSpace: v[0].colorSpace, imageExtent: VkExtent2D { width: w, height: h },
        imageArrayLayers: 1, imageUsage: 16,     // COLOR_ATTACHMENT
        imageSharingMode: 0, queueFamilyIndexCount: 0, queueFamilyIndices: mem.null<u32>(),
        preTransform: caps.currentTransform, compositeAlpha: alpha, presentMode: v[0].presentMode,
        clipped: 1, oldSwapchain: old,
    };
    var u64 sc = 0;
    vkCheck(v[0].createSwapchain(dev, mem.addr(ci), none, mem.addr(sc)), "vkCreateSwapchainKHR")?;
    vkDropImages(v);
    if old != 0 { v[0].destroySwapchain(dev, old, none); }
    v[0].swapchain = sc;
    var u32 n = 8;
    vkCheck(v[0].getSwapchainImages(dev, sc, mem.addr(n), mem.cast<u64>(mem.addr(v[0].images))), "vkGetSwapchainImagesKHR")?;
    v[0].imageCount = n;
    var i = 0;
    while i < int(n) {
        var sci = VkFlagsCreateInfo { sType: 9, next: none, flags: 0 };
        vkCheck(v[0].createSemaphore(dev, mem.addr(sci), none, mem.addr(v[0].renderDone[i])), "vkCreateSemaphore")?;
        v[0].views[i] = vkView(v, v[0].images[i], v[0].format, 1, 0, 1)?;
        i += 1;
    }
    s[0].width = int(w);
    s[0].height = int(h);
    s[0].resized = false;
    if s[0].depth {
        var o = ImageObj { width: int(w), height: int(h), format: PixelFormat.Depth32F, renderTarget: true, mipLevels: 1, samples: s[0].samples, be: mem.null<u8>() };
        v[0].depth = vkMakeImage(v, ref o)?;
        vkFrame(v);
        vkImageBarrier(v, v[0].cmd[v[0].slot], v[0].depth.image, 2, LAYOUT_UNDEFINED, LAYOUT_DEPTH, 0, ACCESS_DEPTH_WRITE, STAGE_TOP, STAGE_EARLY_TESTS);
    }
    if s[0].samples > 1 {
        var o = ImageObj { width: int(w), height: int(h), format: s[0].swapFormat, renderTarget: true, mipLevels: 1, samples: s[0].samples, be: mem.null<u8>() };
        v[0].msaa = vkMakeImage(v, ref o)?;
        vkFrame(v);
        vkImageBarrier(v, v[0].cmd[v[0].slot], v[0].msaa.image, 1, LAYOUT_UNDEFINED, LAYOUT_COLOR, 0, ACCESS_COLOR_WRITE, STAGE_TOP, STAGE_COLOR_OUTPUT);
    }
}

// ---------------------------------------------------------------- frames copied into memory

// vkCopyTargets (re)makes a device's frame images when it has no surface
// to present to, only memory to copy its frames into: OSMX's windows,
// whose drawable area is shared pixels the desktop composites, and
// openPixels. Each frame in flight has a color image at the device's size
// in the memory's byte order (swapFormat) and a host-visible buffer;
// commit copies the frame's image into its buffer (vkCopyRecord), waits
// for it and copies the buffer into the memory (vkCopyShow). A window's
// surface is asked for again here, as a Resize gives it a new one.
fn vkCopyTargets(*DevState s, *Vk v) : void ! GfxError unsafe {
    v[0].deviceWaitIdle(v[0].device);
    vkDropImages(v);
    let wo = s[0].win;
    if wo != null {
        let n = wo.native();
        v[0].copyPixels = n.display;
        s[0].width = wo.width();
        s[0].height = wo.height();
    }
    s[0].resized = false;
    s[0].vsyncChanged = false;
    let w = s[0].width;
    let h = s[0].height;
    if w <= 0 || h <= 0 || mem.isNull(v[0].copyPixels) { return; }     // minimized: nothing to draw into
    var i = 0;
    while i < VK_FRAMES {
        var o = ImageObj { width: w, height: h, format: s[0].swapFormat, renderTarget: true, mipLevels: 1, samples: 1, be: mem.null<u8>() };
        v[0].copyImgs[i] = vkMakeImage(v, ref o)?;
        v[0].images[i] = v[0].copyImgs[i].image;
        v[0].views[i] = v[0].copyImgs[i].aview;
        v[0].imageCount = u32.wrap(i + 1);
        v[0].copyBufs[i] = vkMakeReadback(v, w * h * 4)?;
        i += 1;
    }
    v[0].copyWidth = w;
    v[0].copyHeight = h;
    if s[0].depth {
        var o = ImageObj { width: w, height: h, format: PixelFormat.Depth32F, renderTarget: true, mipLevels: 1, samples: s[0].samples, be: mem.null<u8>() };
        v[0].depth = vkMakeImage(v, ref o)?;
        vkFrame(v);
        vkImageBarrier(v, v[0].cmd[v[0].slot], v[0].depth.image, 2, LAYOUT_UNDEFINED, LAYOUT_DEPTH, 0, ACCESS_DEPTH_WRITE, STAGE_TOP, STAGE_EARLY_TESTS);
    }
    if s[0].samples > 1 {
        var o = ImageObj { width: w, height: h, format: s[0].swapFormat, renderTarget: true, mipLevels: 1, samples: s[0].samples, be: mem.null<u8>() };
        v[0].msaa = vkMakeImage(v, ref o)?;
        vkFrame(v);
        vkImageBarrier(v, v[0].cmd[v[0].slot], v[0].msaa.image, 1, LAYOUT_UNDEFINED, LAYOUT_COLOR, 0, ACCESS_COLOR_WRITE, STAGE_TOP, STAGE_COLOR_OUTPUT);
    }
}

// vkCopyAcquire is vkBegin's acquire for a device that copies its frames
// out: the frame in flight's own image.
fn vkCopyAcquire(*DevState s, *Vk v, ref PassRec rec) : bool unsafe {
    if s[0].resized || s[0].vsyncChanged || v[0].imageCount == 0 {
        match vkCopyTargets(s, v) { Ok => {}, Err(e) => { return false; } }
        if v[0].imageCount == 0 { return false; }
        rec.width = s[0].width;
        rec.height = s[0].height;
    }
    v[0].imageIndex = u32.wrap(v[0].slot);
    v[0].acquired = true;
    v[0].swapUsed = false;
    true
}

// vkCopyRecord records the copy of frame image idx into its buffer.
fn vkCopyRecord(*Vk v, *u8 cb, int idx) unsafe {
    vkImageBarrier(v, cb, v[0].images[idx], 1, LAYOUT_COLOR, LAYOUT_TRANSFER_SRC, ACCESS_COLOR_WRITE, ACCESS_TRANSFER_READ, STAGE_COLOR_OUTPUT, STAGE_TRANSFER);
    var region = VkBufferImageCopy {
        bufferOffset: 0, rowLength: 0, imageHeight: 0,
        layers: VkImageSubresourceLayers { aspectMask: 1, mipLevel: 0, baseArrayLayer: 0, layerCount: 1 },
        offset: [0, 0, 0], extent: VkExtent3D { width: u32.wrap(v[0].copyWidth), height: u32.wrap(v[0].copyHeight), depth: 1 },
    };
    v[0].cmdCopyImageToBuffer(cb, v[0].images[idx], LAYOUT_TRANSFER_SRC, v[0].copyBufs[idx].buf, 1, mem.addr(region));
    vkMemoryBarrier(v, cb, ACCESS_TRANSFER_WRITE, ACCESS_HOST_READ, STAGE_TRANSFER, STAGE_HOST);
}

// vkCopyShow waits for the frame just submitted and copies its buffer into
// the memory, then presents a window's. A window that has changed size or
// surface since the images were made gets nothing this frame (its old
// surface may be gone): the next beginPass makes images for the new one.
fn vkCopyShow(*DevState s, *Vk v, int idx) unsafe {
    let f = v[0].slot;
    vkWaitSlot(v, f);
    let wo = s[0].win;
    if wo != null {
        let n = wo.native();
        if wo.width() != v[0].copyWidth || wo.height() != v[0].copyHeight || n.display != v[0].copyPixels {
            s[0].resized = true;
            return;
        }
    }
    mem.copy(v[0].copyPixels, v[0].copyBufs[idx].map, v[0].copyWidth * v[0].copyHeight * 4);
    if wo != null { wo.present(); }
}

// vkFreeImg destroys an image's objects now (the GPU is done with it).
fn vkFreeImg(*Vk v, ref VkImgObj i) unsafe {
    if i.image == 0 { return; }
    let none = mem.null<u8>();
    if i.aview != i.iview { v[0].destroyImageView(v[0].device, i.aview, none); }
    if !mem.isNull(i.lviews) {
        for k in 0..i.layers { v[0].destroyImageView(v[0].device, i.lviews[k], none); }
        free(mem.cast<u8>(i.lviews));
        i.lviews = mem.null<u64>();
    }
    v[0].destroyImageView(v[0].device, i.iview, none);
    v[0].destroyImage(v[0].device, i.image, none);
    vkFreeAlloc(v, i.alloc);
    i.image = 0;
}

fn vkDropImages(*Vk v) unsafe {
    let none = mem.null<u8>();
    var i = 0;
    while i < int(v[0].imageCount) {
        if v[0].copyPresent {
            vkFreeImg(v, ref v[0].copyImgs[i]);
            if v[0].copyBufs[i].buf != 0 {
                v[0].destroyBuffer(v[0].device, v[0].copyBufs[i].buf, none);
                v[0].freeMemory(v[0].device, v[0].copyBufs[i].mem, none);
                v[0].copyBufs[i].buf = 0;
            }
            v[0].images[i] = 0;
        } else {
            v[0].destroySemaphore(v[0].device, v[0].renderDone[i], none);
            v[0].destroyImageView(v[0].device, v[0].views[i], none);
            v[0].renderDone[i] = 0;
        }
        v[0].views[i] = 0;
        i += 1;
    }
    v[0].imageCount = 0;
    vkFreeImg(v, ref v[0].depth);
    vkFreeImg(v, ref v[0].msaa);
}

fn vkView(*Vk v, u64 image, i32 format, u32 aspect, int base, int levels) : u64 ! GfxError unsafe {
    vkLayerView(v, image, format, aspect, base, levels, 1, 0, 1)
}

// vkLayerView is a view of an image's levels base.. and layers first..,
// of view type kind: 2D (1), CUBE (3) or 2D_ARRAY (5).
fn vkLayerView(*Vk v, u64 image, i32 format, u32 aspect, int base, int levels, i32 kind, int first, int layers) : u64 ! GfxError unsafe {
    var [4]i32 identity;
    var ci = VkImageViewCreateInfo {
        sType: 15, next: mem.null<u8>(), flags: 0, image: image, viewType: kind, format: format, components: identity,
        range: VkImageSubresourceRange {
            aspectMask: aspect, baseMipLevel: u32.wrap(base), levelCount: u32.wrap(levels), baseArrayLayer: u32.wrap(first), layerCount: u32.wrap(layers),
        },
    };
    var u64 iview = 0;
    vkCheck(v[0].createImageView(v[0].device, mem.addr(ci), mem.null<u8>(), mem.addr(iview)), "vkCreateImageView")?;
    iview
}

// ---------------------------------------------------------------- objects

// vkBufUsage is a buffer's VkBufferUsageFlags: VERTEX, INDEX or STORAGE
// (and STORAGE with BufferDesc.storage), TRANSFER_SRC and TRANSFER_DST.
fn vkBufUsage(view BufferObj o) : u32 {
    var u = u32(match o.usage { Vertex => 128, Index => 64, Storage => 32 }) | 3;
    if o.storage { u = u | 32; }
    if o.indirect { u = u | 256; }      // INDIRECT_BUFFER
    u
}

fn vkBuffer(*DevState s, ref BufferObj o, Slice<u8> data) : void ! GfxError unsafe {
    let v = vkState(s);
    let usage = vkBufUsage(o);
    let b = mem.cast<VkBufObj>(calloc(1, sizeof(VkBufObj)));
    if o.dynamic {
        for i in 0..2 {
            match vkMakeDynamic(v, o.size, usage) {
                Ok(m) => { b[0].copies[i] = m; },
                Err(e) => {
                    if i == 1 { vkDoomMem(v, b[0].copies[0]); }
                    free(mem.cast<u8>(b));
                    return e;
                },
            }
        }
        // pooled memory is not zeroed when it is reused: what draws read
        // before the first update is the data, then zeros
        let first = b[0].copies[0].map;
        if data.len() > 0 { mem.copy(first, data.data(), data.len()); }
        if o.size > data.len() { memset(mem.offset(first, data.len()), 0, o.size - data.len()); }
        if data.len() > 0 { o.frameUpdated = s[0].frame; }
    } else {
        match vkMakeBuffer(v, o.size, usage, false) {
            Ok(m) => { b[0].copies[0] = m; },
            Err(e) => {
                free(mem.cast<u8>(b));
                return e;
            },
        }
        vkFrame(v);
        let cb = v[0].cmd[v[0].slot];
        if data.len() == 0 {
            // a storage buffer with no data starts zeroed
            v[0].cmdFillBuffer(cb, b[0].copies[0].buf, 0, VK_WHOLE, 0);
        } else {
            // storage buffers get zeros after the data
            let n = isStorage(o) ? o.size : data.len();
            var u64 sb = 0;
            let off = vkStage(v, n, ref sb);
            let dst = vkStagePtr(v, off);
            mem.copy(dst, data.data(), data.len());
            var k = data.len();
            while k < n {
                dst[k] = 0;
                k += 1;
            }
            var region = VkBufferCopy { src: u64(off), dst: 0, size: u64(n) };
            v[0].cmdCopyBuffer(cb, sb, b[0].copies[0].buf, 1, mem.addr(region));
        }
        v[0].uploads = true;
    }
    o.be = mem.cast<u8>(b);
}

fn vkHostImport(*DevState s) : HostImport unsafe {
    let v = vkState(s);
    let why = match v[0].hostWhy {
        1 => "the Vulkan device has no VK_EXT_external_memory_host",
        2 => "Vulkan lacks vkGetPhysicalDeviceProperties2",
        _ => "the Vulkan device lacks vkGetMemoryHostPointerPropertiesEXT",
    };
    HostImport { supported: v[0].hostImport, why: v[0].hostImport ? "" : why, alignment: int(v[0].hostAlign), maxSize: int(v[0].maxAlloc) }
}

fn vkStorageLimits(*DevState s) : StorageLimits unsafe {
    let v = vkState(s);
    StorageLimits { offsetAlignment: v[0].storageAlign < 1 ? 1 : int(v[0].storageAlign), maxRange: int(v[0].maxStorageRange) }
}

// vkImportBuffer makes a buffer over host memory: device memory imported
// from the host pointer (VkImportMemoryHostPointerInfoEXT), of a memory
// type the pointer allows, bound to a buffer made for that handle type.
fn vkImportBuffer(*DevState s, ref BufferObj o, Slice<u8> host) : void ! GfxError unsafe {
    let v = vkState(s);
    let dev = v[0].device;
    let none = mem.null<u8>();
    let ptr = mem.cast<u8>(host.data());
    var hp = VkHostPointerProps { sType: 1000178001, next: none, memoryTypeBits: 0 };
    let rp = v[0].getHostPointerProps(dev, VK_HOST_ALLOCATION, ptr, mem.addr(hp));
    if rp != 0 || hp.memoryTypeBits == 0 {
        return GfxError.Failed("importBuffer: the driver cannot import this memory (vkGetMemoryHostPointerPropertiesEXT: VkResult {rp}, memory types {hp.memoryTypeBits})");
    }
    var ext = VkExternalMemoryBufferCreateInfo { sType: 1000072001, next: none, handleTypes: VK_HOST_ALLOCATION };
    var ci = VkBufferCreateInfo {
        sType: 12, next: mem.cast<u8>(mem.addr(ext)), flags: 0, size: u64(o.size), usage: vkBufUsage(o), sharingMode: 0, familyCount: 0, families: mem.null<u32>(),
    };
    var u64 b = 0;
    vkCheck(v[0].createBuffer(dev, mem.addr(ci), none, mem.addr(b)), "vkCreateBuffer (imported)")?;
    var req = VkMemoryRequirements { size: 0, alignment: 0, typeBits: 0 };
    v[0].getBufferMemoryRequirements(dev, b, mem.addr(req));
    // of the types both allow, a device-local one (an integrated GPU's),
    // else any
    let bits = req.typeBits & hp.memoryTypeBits;
    var t = vkMemType(v, bits, 1);
    if t < 0 { t = vkMemType(v, bits, 0); }
    if t < 0 || int(req.size) > host.len() {
        v[0].destroyBuffer(dev, b, none);
        return GfxError.Failed("importBuffer: no memory type serves both the buffer and the imported memory (buffer {req.typeBits}, memory {hp.memoryTypeBits}, {req.size} bytes needed)");
    }
    var imp = VkImportMemoryHostPointerInfo { sType: 1000178000, next: none, handleType: VK_HOST_ALLOCATION, hostPointer: ptr };
    var ai = VkMemoryAllocateInfo { sType: 5, next: mem.cast<u8>(mem.addr(imp)), size: u64(host.len()), typeIndex: u32.wrap(t) };
    var u64 m = 0;
    let r = v[0].allocateMemory(dev, mem.addr(ai), none, mem.addr(m));
    if r != 0 {
        v[0].destroyBuffer(dev, b, none);
        return GfxError.Failed("importBuffer: the driver refused to import {host.len()} bytes of host memory (vkAllocateMemory: VkResult {r}); RADV imports only anonymous memory the process may write, not file mappings or read-only pages");
    }
    let rb = v[0].bindBufferMemory(dev, b, m, 0);
    if rb != 0 {
        v[0].destroyBuffer(dev, b, none);
        v[0].freeMemory(dev, m, none);
        return GfxError.Failed("vkBindBufferMemory (imported) failed (VkResult {rb})");
    }
    let x = mem.cast<VkBufObj>(calloc(1, sizeof(VkBufObj)));
    x[0].copies[0] = VkMem { buf: b, mem: m, map: mem.null<u8>(), size: o.size, alloc: VkAlloc { mem: 0, offset: 0, block: mem.null<VkBlock>(), size: 0 } };
    o.be = mem.cast<u8>(x);
}

fn vkUpdate(*DevState s, *BufferObj o, Slice<u8> data) unsafe {
    let v = vkState(s);
    vkFrame(v);
    let b = mem.cast<VkBufObj>(o[0].be);
    let next = 1 - b[0].active;
    if data.len() > b[0].copies[next].size {
        var size = b[0].copies[next].size * 2;
        while size < data.len() { size *= 2; }
        let usage = vkBufUsage(o[0]);
        vkDoomMem(v, b[0].copies[next]);
        b[0].copies[next] = vkMakeDynamic(v, size, usage).expect("gfx: growing a Vulkan buffer");
        if size > o[0].size { o[0].size = size; }
    }
    mem.copy(b[0].copies[next].map, data.data(), data.len());
    b[0].active = next;
}

fn vkDropBuffer(*DevState s, *BufferObj o) unsafe {
    let v = vkState(s);
    let b = mem.cast<VkBufObj>(o[0].be);
    if o[0].imported && !v[0].acquired {
        // the program unmaps the memory once destroyBuffer returns: wait
        // for the GPU and free the import now
        match vkFinish(s) {
            Ok => {},
            Err(e) => eprint("gfx: waiting for the GPU before freeing an imported buffer: {e}"),
        }
        v[0].destroyBuffer(v[0].device, b[0].copies[0].buf, mem.null<u8>());
        v[0].freeMemory(v[0].device, b[0].copies[0].mem, mem.null<u8>());
        free(o[0].be);
        return;
    }
    vkDoomMem(v, b[0].copies[0]);
    vkDoomMem(v, b[0].copies[1]);
    vkDoom(v, DOOM_FREE, core.bitcast<u64>(o[0].be), 0);
}

fn vkMakeImage(*Vk v, ref ImageObj o) : VkImgObj ! GfxError unsafe {
    let dev = v[0].device;
    let depth = isDepth(o.format);
    let format = vkFormat(o.format);
    // TRANSFER_SRC | TRANSFER_DST | SAMPLED; a multisampled target is only an attachment
    var usage = o.samples > 1 ? u32(0) : u32(7);
    if o.renderTarget { usage = usage | (depth ? 32 : 16); }
    if o.storage { usage = usage | 8; }      // STORAGE
    if o.samples > 1 {
        var [32]u8 fp;
        let r = v[0].getImageFormatProperties(v[0].physical, format, 1, 0, usage, 0, mem.cast<u8>(mem.addr(fp)));
        let counts = r == 0 ? mem.cast<u32>(mem.addr(fp))[5] : u32(1);
        if (counts & u32.wrap(o.samples)) == 0 { return GfxError.Invalid("this Vulkan device has no {o.samples}-sample {o.format} images (sample counts {counts})"); }
    }
    let cube = o.kind == ImageKind.Cube;
    var ci = VkImageCreateInfo {
        sType: 14, next: mem.null<u8>(), flags: cube ? 16 : 0, imageType: 1, format: format,      // CUBE_COMPATIBLE
        extent: VkExtent3D { width: u32.wrap(o.width), height: u32.wrap(o.height), depth: 1 },
        mipLevels: u32.wrap(o.mipLevels), arrayLayers: u32.wrap(o.layers), samples: u32.wrap(o.samples), tiling: 0, usage: usage, sharingMode: 0,
        familyCount: 0, families: mem.null<u32>(), initialLayout: 0,
    };
    var u64 img = 0;
    vkCheck(v[0].createImage(dev, mem.addr(ci), mem.null<u8>(), mem.addr(img)), "vkCreateImage ({o.width}x{o.height} {o.format})")?;
    var req = VkMemoryRequirements { size: 0, alignment: 0, typeBits: 0 };
    v[0].getImageMemoryRequirements(dev, img, mem.addr(req));
    let a = match vkSuballoc(v, req, true) {
        Ok(a) => a,
        Err(e) => {
            v[0].destroyImage(dev, img, mem.null<u8>());
            return e;
        },
    };
    v[0].bindImageMemory(dev, img, a.mem, a.offset);
    // barriers and attachments take every aspect; sampling takes depth alone
    let aspect = depth ? vkDepthAspect(o.format) : u32(1);
    let i32 viewType = match o.kind { D2 => 1, Cube => 3, D2Array => 5 };
    let iview = match vkLayerView(v, img, format, depth ? 2 : 1, 0, o.mipLevels, viewType, 0, o.layers) {
        Ok(x) => x,
        Err(e) => {
            v[0].destroyImage(dev, img, mem.null<u8>());
            vkFreeAlloc(v, a);
            return e;
        },
    };
    var aview = iview;
    var lviews = mem.null<u64>();
    if o.renderTarget && o.kind != ImageKind.D2 {
        // a pass draws into one layer: a 2D view of each
        lviews = mem.cast<u64>(calloc(o.layers, 8));
        for k in 0..o.layers {
            match vkLayerView(v, img, format, aspect, 0, 1, 1, k, 1) {
                Ok(x) => { lviews[k] = x; },
                Err(e) => {
                    for j in 0..k { v[0].destroyImageView(dev, lviews[j], mem.null<u8>()); }
                    free(mem.cast<u8>(lviews));
                    v[0].destroyImageView(dev, iview, mem.null<u8>());
                    v[0].destroyImage(dev, img, mem.null<u8>());
                    vkFreeAlloc(v, a);
                    return e;
                },
            }
        }
    } else if o.renderTarget && (o.mipLevels > 1 || aspect != (depth ? u32(2) : u32(1))) {
        aview = match vkView(v, img, format, aspect, 0, 1) {
            Ok(x) => x,
            Err(e) => {
                v[0].destroyImageView(dev, iview, mem.null<u8>());
                v[0].destroyImage(dev, img, mem.null<u8>());
                vkFreeAlloc(v, a);
                return e;
            },
        };
    }
    VkImgObj {
        image: img, mem: 0, iview: iview, aview: aview, format: format, aspect: aspect, levels: o.mipLevels, samples: o.samples, alloc: a,
        layers: o.layers, lviews: lviews, rest: o.storage ? LAYOUT_GENERAL : LAYOUT_READ,
    }
}

// vkAttachView is the view a pass draws into for image o: its layer's
// for a layered image.
fn vkAttachView(*ImageObj o, view PassDesc d) : u64 unsafe {
    let i = mem.cast<VkImgObj>(o[0].be);
    if mem.isNull(i[0].lviews) { return i[0].aview; }
    i[0].lviews[targetLayer(o, d)]
}

fn vkImage(*DevState s, ref ImageObj o, Slice<u8> data) : void ! GfxError unsafe {
    let v = vkState(s);
    let made = vkMakeImage(v, ref o)?;
    let i = mem.cast<VkImgObj>(calloc(1, sizeof(VkImgObj)));
    i[0] = made;
    o.be = mem.cast<u8>(i);
    vkFrame(v);
    let cb = v[0].cmd[v[0].slot];
    // images rest in LAYOUT_READ between passes (storage images in
    // LAYOUT_GENERAL, where shaders write them), but for multisampled
    // targets, which only passes use
    if o.samples > 1 && isDepth(o.format) {
        vkImageBarrier(v, cb, made.image, made.aspect, LAYOUT_UNDEFINED, LAYOUT_DEPTH, 0, ACCESS_DEPTH_WRITE, STAGE_TOP, STAGE_EARLY_TESTS);
    } else if o.samples > 1 {
        vkImageBarrier(v, cb, made.image, 1, LAYOUT_UNDEFINED, LAYOUT_COLOR, 0, ACCESS_COLOR_WRITE, STAGE_TOP, STAGE_COLOR_OUTPUT);
    } else if data.len() > 0 {
        vkUpload(v, i, o.width, o.height, LAYOUT_UNDEFINED, data);
    } else {
        vkImageBarrier(v, cb, made.image, made.aspect, LAYOUT_UNDEFINED, made.rest, 0, ACCESS_SHADER_READ, STAGE_TOP, STAGE_SHADERS);
    }
}

// vkUpload records a copy of data into level 0 of every layer of the
// image, which ends in its resting layout.
fn vkUpload(*Vk v, *VkImgObj i, int width, int height, i32 from, Slice<u8> data) unsafe {
    let cb = v[0].cmd[v[0].slot];
    var u64 sb = 0;
    let off = vkStage(v, data.len(), ref sb);
    mem.copy(vkStagePtr(v, off), data.data(), data.len());
    // a storage image's dispatches wrote it before this write
    let u32 before = i[0].rest == LAYOUT_GENERAL ? ACCESS_SHADER_WRITE : 0;
    vkImageBarrier(v, cb, i[0].image, 1, from, LAYOUT_TRANSFER_DST, before, ACCESS_TRANSFER_WRITE,
        STAGE_SHADERS | STAGE_TRANSFER, STAGE_TRANSFER);
    var region = VkBufferImageCopy {
        bufferOffset: u64(off), rowLength: 0, imageHeight: 0,
        layers: VkImageSubresourceLayers { aspectMask: 1, mipLevel: 0, baseArrayLayer: 0, layerCount: u32.wrap(i[0].layers) },
        offset: [0, 0, 0], extent: VkExtent3D { width: u32.wrap(width), height: u32.wrap(height), depth: 1 },
    };
    v[0].cmdCopyBufferToImage(cb, sb, i[0].image, LAYOUT_TRANSFER_DST, 1, mem.addr(region));
    vkImageBarrier(v, cb, i[0].image, 1, LAYOUT_TRANSFER_DST, i[0].rest, ACCESS_TRANSFER_WRITE, ACCESS_SHADER_READ,
        STAGE_TRANSFER, STAGE_SHADERS);
}

// vkGenerateMipmaps blits each mip level from the one above, linearly
// filtered where the format allows. Every level is in LAYOUT_READ before
// and after.
fn vkGenerateMipmaps(*DevState s, *ImageObj o) unsafe {
    let v = vkState(s);
    let i = mem.cast<VkImgObj>(o[0].be);
    let n = i[0].levels;
    if n < 2 { return; }
    vkFrame(v);
    let cb = v[0].cmd[v[0].slot];
    var [3]u32 fp;
    v[0].getFormatProperties(v[0].physical, i[0].format, mem.cast<u8>(mem.addr(fp)));
    let i32 filter = (fp[1] & 4096) != 0 ? 1 : 0;      // optimalTilingFeatures has SAMPLED_IMAGE_FILTER_LINEAR
    vkImageBarrier(v, cb, i[0].image, 1, LAYOUT_READ, LAYOUT_TRANSFER_DST, ACCESS_TRANSFER_WRITE | ACCESS_COLOR_WRITE,
        ACCESS_TRANSFER_WRITE, STAGE_SHADERS | STAGE_TRANSFER | STAGE_COLOR_OUTPUT, STAGE_TRANSFER);
    var l = 1;
    while l < n {
        vkLevelBarrier(v, cb, i[0].image, 1, l - 1, 1, LAYOUT_TRANSFER_DST, LAYOUT_TRANSFER_SRC, ACCESS_TRANSFER_WRITE, ACCESS_TRANSFER_READ,
            STAGE_TRANSFER, STAGE_TRANSFER);
        var blit = VkImageBlit {
            src: VkImageSubresourceLayers { aspectMask: 1, mipLevel: u32.wrap(l - 1), baseArrayLayer: 0, layerCount: u32.wrap(i[0].layers) },
            srcOffsets: [0, 0, 0, i32.wrap(mipSize(o[0].width, l - 1)), i32.wrap(mipSize(o[0].height, l - 1)), 1],
            dst: VkImageSubresourceLayers { aspectMask: 1, mipLevel: u32.wrap(l), baseArrayLayer: 0, layerCount: u32.wrap(i[0].layers) },
            dstOffsets: [0, 0, 0, i32.wrap(mipSize(o[0].width, l)), i32.wrap(mipSize(o[0].height, l)), 1],
        };
        v[0].cmdBlitImage(cb, i[0].image, LAYOUT_TRANSFER_SRC, i[0].image, LAYOUT_TRANSFER_DST, 1, mem.addr(blit), filter);
        l += 1;
    }
    vkLevelBarrier(v, cb, i[0].image, 1, 0, u32.wrap(n - 1), LAYOUT_TRANSFER_SRC, LAYOUT_READ, ACCESS_TRANSFER_READ, ACCESS_SHADER_READ,
        STAGE_TRANSFER, STAGE_SHADERS);
    vkLevelBarrier(v, cb, i[0].image, 1, n - 1, 1, LAYOUT_TRANSFER_DST, LAYOUT_READ, ACCESS_TRANSFER_WRITE, ACCESS_SHADER_READ,
        STAGE_TRANSFER, STAGE_SHADERS);
}

fn vkUpdateImage(*DevState s, *ImageObj o, Slice<u8> data) unsafe {
    let v = vkState(s);
    if isDepth(o[0].format) { panic("gfx: updateImage of a depth image"); }
    vkFrame(v);
    let i = mem.cast<VkImgObj>(o[0].be);
    vkUpload(v, i, o[0].width, o[0].height, i[0].rest, data);
}

fn vkDropImage(*DevState s, *ImageObj o) unsafe {
    let v = vkState(s);
    let i = mem.cast<VkImgObj>(o[0].be);
    if i[0].aview != i[0].iview { vkDoom(v, DOOM_VIEW, i[0].aview, 0); }
    if !mem.isNull(i[0].lviews) {
        for k in 0..i[0].layers { vkDoom(v, DOOM_VIEW, i[0].lviews[k], 0); }
        vkDoom(v, DOOM_FREE, core.bitcast<u64>(i[0].lviews), 0);
    }
    vkDoom(v, DOOM_VIEW, i[0].iview, 0);
    vkDoom(v, DOOM_IMAGE, i[0].image, 0);
    vkDoomAlloc(v, i[0].alloc);
    vkDoom(v, DOOM_FREE, core.bitcast<u64>(o[0].be), 0);
}

fn vkReadImage(*DevState s, *ImageObj o) : List<u8> ! GfxError unsafe {
    let v = vkState(s);
    if v[0].acquired { return GfxError.Invalid("readImage after a pass into the window: commit() first"); }
    if isDepth(o[0].format) { return GfxError.Invalid("readImage of a depth image"); }
    let n = imageBytes(o[0].format, o[0].width, o[0].height) * o[0].layers;
    let rb = vkMakeReadback(v, n)?;
    vkFrame(v);
    let cb = v[0].cmd[v[0].slot];
    let i = mem.cast<VkImgObj>(o[0].be);
    vkImageBarrier(v, cb, i[0].image, 1, i[0].rest, LAYOUT_TRANSFER_SRC, ACCESS_COLOR_WRITE | ACCESS_TRANSFER_WRITE, ACCESS_TRANSFER_READ,
        STAGE_COLOR_OUTPUT | STAGE_TRANSFER, STAGE_TRANSFER);
    var region = VkBufferImageCopy {
        bufferOffset: 0, rowLength: 0, imageHeight: 0,
        layers: VkImageSubresourceLayers { aspectMask: 1, mipLevel: 0, baseArrayLayer: 0, layerCount: u32.wrap(o[0].layers) },
        offset: [0, 0, 0], extent: VkExtent3D { width: u32.wrap(o[0].width), height: u32.wrap(o[0].height), depth: 1 },
    };
    v[0].cmdCopyImageToBuffer(cb, i[0].image, LAYOUT_TRANSFER_SRC, rb.buf, 1, mem.addr(region));
    vkImageBarrier(v, cb, i[0].image, 1, LAYOUT_TRANSFER_SRC, i[0].rest, 0, ACCESS_SHADER_READ, STAGE_TRANSFER, STAGE_SHADERS);
    vkMemoryBarrier(v, cb, ACCESS_TRANSFER_WRITE, ACCESS_HOST_READ, STAGE_TRANSFER, STAGE_HOST);
    vkReadBack(v, rb, n)
}

// vkReadBack submits the frame so far, waits for it and returns the n
// bytes it copied into rb, which it frees. Recording goes on in the
// same slot.
// vkCopyOut copies n mapped bytes into a new list with one memcpy.
fn vkCopyOut(*u8 src, int n) : List<u8> unsafe {
    let p = mem.cast<u8>(malloc(max(n, 1)));
    mem.copy(p, src, n);
    List<u8>.fromRaw(p, n, max(n, 1))
}

fn vkReadBack(*Vk v, VkMem rb, int n) : List<u8> ! GfxError unsafe {
    match vkSubmitWait(v) {
        Ok => {},
        Err(e) => {
            vkDoomMem(v, rb);
            return e;
        },
    }
    let out = vkCopyOut(rb.map, n);
    v[0].destroyBuffer(v[0].device, rb.buf, mem.null<u8>());
    v[0].freeMemory(v[0].device, rb.mem, mem.null<u8>());
    out
}

// vkArgs is the VkBuffer an indirect command at w reads its arguments from.
fn vkArgs(*DevState s, *u32 w) : u64 unsafe {
    let b = argsBuffer(s, w);
    let x = mem.cast<VkBufObj>(b[0].be);
    x[0].copies[x[0].active].buf
}

// vkSubmitWait submits the frame recorded so far and waits for it.
// Recording goes on in the same slot.
fn vkSubmitWait(*Vk v) : void ! GfxError unsafe {
    let f = v[0].slot;
    let cb = v[0].cmd[f];
    v[0].endCommandBuffer(cb);
    var cbs = cb;
    var si = VkSubmitInfo {
        sType: 4, next: mem.null<u8>(), waitCount: 0, waitSemaphores: mem.null<u64>(), waitStages: mem.null<u32>(),
        commandBufferCount: 1, commandBuffers: mem.addr(cbs), signalCount: 0, signalSemaphores: mem.null<u64>(),
    };
    let r = v[0].queueSubmit(v[0].queue, 1, mem.addr(si), v[0].fences[f]);
    v[0].submitted[f] = true;
    v[0].open = false;
    v[0].submits += 1;
    v[0].slotSerial[f] = v[0].submits;
    if r != 0 { return GfxError.Failed("vkQueueSubmit failed (VkResult {r})"); }
    vkWaitSlot(v, f);
    v[0].doneSerial = v[0].submits;
}

// vkFinish submits what is recorded and waits for everything submitted.
fn vkFinish(*DevState s) : void ! GfxError unsafe {
    let v = vkState(s);
    if v[0].open {
        if v[0].acquired { return GfxError.Invalid("reading back after a pass into the window: commit() first"); }
        return vkSubmitWait(v);
    }
    for f in 0..VK_FRAMES {
        if v[0].submitted[f] { vkWaitSlot(v, f); }
    }
    v[0].doneSerial = v[0].submits;
}

// vkRegionCopy is a buffer-image copy of region r, tightly packed from
// offset.
fn vkRegionCopy(ImageRegion r, int offset) : VkBufferImageCopy {
    VkBufferImageCopy {
        bufferOffset: u64(offset), rowLength: 0, imageHeight: 0,
        layers: VkImageSubresourceLayers { aspectMask: 1, mipLevel: u32.wrap(r.level), baseArrayLayer: u32.wrap(r.layer), layerCount: 1 },
        offset: [i32.wrap(r.x), i32.wrap(r.y), 0], extent: VkExtent3D { width: u32.wrap(r.width), height: u32.wrap(r.height), depth: 1 },
    }
}

// vkUpdateRegion records a copy of data into region r of an image.
fn vkUpdateRegion(*DevState s, *ImageObj o, ImageRegion r, Slice<u8> data) unsafe {
    let v = vkState(s);
    vkFrame(v);
    let cb = v[0].cmd[v[0].slot];
    let i = mem.cast<VkImgObj>(o[0].be);
    var u64 sb = 0;
    let off = vkStage(v, data.len(), ref sb);
    mem.copy(vkStagePtr(v, off), data.data(), data.len());
    let u32 written = ACCESS_COLOR_WRITE | ACCESS_TRANSFER_WRITE | (i[0].rest == LAYOUT_GENERAL ? ACCESS_SHADER_WRITE : 0);
    vkImageBarrier(v, cb, i[0].image, 1, i[0].rest, LAYOUT_TRANSFER_DST, written, ACCESS_TRANSFER_WRITE,
        STAGE_SHADERS | STAGE_TRANSFER | STAGE_COLOR_OUTPUT, STAGE_TRANSFER);
    var region = vkRegionCopy(r, off);
    v[0].cmdCopyBufferToImage(cb, sb, i[0].image, LAYOUT_TRANSFER_DST, 1, mem.addr(region));
    vkImageBarrier(v, cb, i[0].image, 1, LAYOUT_TRANSFER_DST, i[0].rest, ACCESS_TRANSFER_WRITE, ACCESS_SHADER_READ, STAGE_TRANSFER, STAGE_SHADERS);
}

// vkCopyImage records a copy of region r of image a into image b at t;
// within one image, both sides are in the GENERAL layout. A depth image's
// copy takes its every aspect, after the depth writes of the passes before
// it and before the depth tests of those after it.
fn vkCopyImage(*DevState s, *ImageObj a, ImageRegion r, *ImageObj b, ImageRegion t) unsafe {
    let v = vkState(s);
    vkFrame(v);
    let cb = v[0].cmd[v[0].slot];
    let x = mem.cast<VkImgObj>(a[0].be);
    let y = mem.cast<VkImgObj>(b[0].be);
    let same = x[0].image == y[0].image;
    let depth = isDepth(a[0].format);
    let i32 srcLayout = same ? 1 : LAYOUT_TRANSFER_SRC;
    let i32 dstLayout = same ? 1 : LAYOUT_TRANSFER_DST;
    let storage = x[0].rest == LAYOUT_GENERAL || y[0].rest == LAYOUT_GENERAL;
    let u32 written = ACCESS_COLOR_WRITE | ACCESS_TRANSFER_WRITE | (storage ? ACCESS_SHADER_WRITE : 0) | (depth ? ACCESS_DEPTH_WRITE : 0);
    let u32 before = STAGE_SHADERS | STAGE_TRANSFER | STAGE_COLOR_OUTPUT | (depth ? STAGE_LATE_TESTS : 0);
    let u32 afterAccess = ACCESS_SHADER_READ | (depth ? ACCESS_DEPTH_READ | ACCESS_DEPTH_WRITE : 0);
    let u32 afterStage = STAGE_SHADERS | (depth ? STAGE_EARLY_TESTS | STAGE_LATE_TESTS : 0);
    let ax = depth ? x[0].aspect : u32(1);
    let ay = depth ? y[0].aspect : u32(1);
    vkImageBarrier(v, cb, x[0].image, ax, x[0].rest, srcLayout, written, ACCESS_TRANSFER_READ | (same ? ACCESS_TRANSFER_WRITE : 0), before, STAGE_TRANSFER);
    if !same { vkImageBarrier(v, cb, y[0].image, ay, y[0].rest, dstLayout, written, ACCESS_TRANSFER_WRITE, before, STAGE_TRANSFER); }
    var c = VkImageCopy {
        src: VkImageSubresourceLayers { aspectMask: ax, mipLevel: u32.wrap(r.level), baseArrayLayer: u32.wrap(r.layer), layerCount: 1 },
        srcOffset: [i32.wrap(r.x), i32.wrap(r.y), 0],
        dst: VkImageSubresourceLayers { aspectMask: ay, mipLevel: u32.wrap(t.level), baseArrayLayer: u32.wrap(t.layer), layerCount: 1 },
        dstOffset: [i32.wrap(t.x), i32.wrap(t.y), 0],
        extent: VkExtent3D { width: u32.wrap(r.width), height: u32.wrap(r.height), depth: 1 },
    };
    v[0].cmdCopyImage(cb, x[0].image, srcLayout, y[0].image, dstLayout, 1, mem.addr(c));
    vkImageBarrier(v, cb, x[0].image, ax, srcLayout, x[0].rest, ACCESS_TRANSFER_READ | ACCESS_TRANSFER_WRITE, afterAccess, STAGE_TRANSFER, afterStage);
    if !same { vkImageBarrier(v, cb, y[0].image, ay, dstLayout, y[0].rest, ACCESS_TRANSFER_WRITE, afterAccess, STAGE_TRANSFER, afterStage); }
}

// vkReadImageAsync records a copy of region r of an image into a
// host-visible buffer, filled by the frame's next submission.
fn vkReadImageAsync(*DevState s, ref ReadbackObj rb, *ImageObj o, ImageRegion r) : void ! GfxError unsafe {
    let v = vkState(s);
    let buf = vkSpareReadback(v, rb.size)?;
    vkFrame(v);
    let cb = v[0].cmd[v[0].slot];
    let i = mem.cast<VkImgObj>(o[0].be);
    vkImageBarrier(v, cb, i[0].image, 1, i[0].rest, LAYOUT_TRANSFER_SRC, ACCESS_COLOR_WRITE | ACCESS_TRANSFER_WRITE, ACCESS_TRANSFER_READ,
        STAGE_COLOR_OUTPUT | STAGE_TRANSFER, STAGE_TRANSFER);
    var region = vkRegionCopy(r, 0);
    v[0].cmdCopyImageToBuffer(cb, i[0].image, LAYOUT_TRANSFER_SRC, buf.buf, 1, mem.addr(region));
    vkImageBarrier(v, cb, i[0].image, 1, LAYOUT_TRANSFER_SRC, i[0].rest, 0, ACCESS_SHADER_READ, STAGE_TRANSFER, STAGE_SHADERS);
    vkMemoryBarrier(v, cb, ACCESS_TRANSFER_WRITE, ACCESS_HOST_READ, STAGE_TRANSFER, STAGE_HOST);
    vkNewReadback(v, ref rb, buf);
}

fn vkNewReadback(*Vk v, ref ReadbackObj rb, VkMem buf) unsafe {
    let x = mem.cast<VkReadback>(calloc(1, sizeof(VkReadback)));
    x[0] = VkReadback { buf: buf, serial: v[0].submits + 1 };
    rb.be = mem.cast<u8>(x);
}

// vkReadBufferAsync records a copy of n bytes of a buffer from offset, as
// vkReadImageAsync does.
fn vkReadBufferAsync(*DevState s, ref ReadbackObj rb, *BufferObj o, int offset, int n) : void ! GfxError unsafe {
    let v = vkState(s);
    let buf = vkSpareReadback(v, n)?;
    vkFrame(v);
    let cb = v[0].cmd[v[0].slot];
    let b = mem.cast<VkBufObj>(o[0].be);
    let from = o[0].dynamic ? b[0].copies[b[0].active].buf : b[0].copies[0].buf;
    vkMemoryBarrier(v, cb, ACCESS_SHADER_WRITE | ACCESS_TRANSFER_WRITE, ACCESS_TRANSFER_READ, STAGE_SHADERS | STAGE_TRANSFER, STAGE_TRANSFER);
    var region = VkBufferCopy { src: u64(offset), dst: 0, size: u64(n) };
    v[0].cmdCopyBuffer(cb, from, buf.buf, 1, mem.addr(region));
    vkMemoryBarrier(v, cb, ACCESS_TRANSFER_WRITE, ACCESS_HOST_READ, STAGE_TRANSFER, STAGE_HOST);
    vkNewReadback(v, ref rb, buf);
}

// vkReadbackReady reports whether the submission that fills a readback
// has finished, asking the fences without waiting.
fn vkReadbackReady(*DevState s, *ReadbackObj o) : bool unsafe {
    let v = vkState(s);
    let x = mem.cast<VkReadback>(o[0].be);
    if v[0].doneSerial >= x[0].serial { return true; }
    if x[0].serial > v[0].submits { return false; }
    for f in 0..VK_FRAMES {
        // a queue finishes its submissions in order
        if v[0].submitted[f] && v[0].slotSerial[f] >= x[0].serial && v[0].getFenceStatus(v[0].device, v[0].fences[f]) == 0 {
            if v[0].slotSerial[f] > v[0].doneSerial { v[0].doneSerial = v[0].slotSerial[f]; }
            return true;
        }
    }
    false
}

fn vkReadbackTake(*DevState s, *ReadbackObj o) : List<u8> ! GfxError unsafe {
    let v = vkState(s);
    let x = mem.cast<VkReadback>(o[0].be);
    if !vkReadbackReady(s, o) {
        if x[0].serial > v[0].submits { return GfxError.Invalid("takeReadback before the frame that copies it is committed: commit() first"); }
        for f in 0..VK_FRAMES {
            if v[0].submitted[f] && v[0].slotSerial[f] >= x[0].serial {
                vkWaitSlot(v, f);
                if v[0].slotSerial[f] > v[0].doneSerial { v[0].doneSerial = v[0].slotSerial[f]; }
            }
        }
    }
    vkCopyOut(x[0].buf.map, o[0].size)
}

fn vkDropReadback(*DevState s, *ReadbackObj o) unsafe {
    let v = vkState(s);
    let x = mem.cast<VkReadback>(o[0].be);
    if vkReadbackReady(s, o) { vkKeepReadback(v, x[0].buf); } else { vkDoomMem(v, x[0].buf); }
    free(o[0].be);
}

fn vkReadBuffer(*DevState s, *BufferObj o) : List<u8> ! GfxError unsafe {
    let v = vkState(s);
    if v[0].acquired { return GfxError.Invalid("readBuffer after a pass into the window: commit() first"); }
    let b = mem.cast<VkBufObj>(o[0].be);
    let n = o[0].size;
    if o[0].dynamic {
        // the GPU only reads dynamic buffers: their bytes are the last update's
        let m = b[0].copies[b[0].active];
        return vkCopyOut(m.map, n);
    }
    let rb = vkMakeReadback(v, n)?;
    vkFrame(v);
    let cb = v[0].cmd[v[0].slot];
    vkMemoryBarrier(v, cb, ACCESS_SHADER_WRITE | ACCESS_TRANSFER_WRITE, ACCESS_TRANSFER_READ, STAGE_SHADERS | STAGE_TRANSFER, STAGE_TRANSFER);
    var region = VkBufferCopy { src: 0, dst: 0, size: u64(n) };
    v[0].cmdCopyBuffer(cb, b[0].copies[0].buf, rb.buf, 1, mem.addr(region));
    vkMemoryBarrier(v, cb, ACCESS_TRANSFER_WRITE, ACCESS_HOST_READ, STAGE_TRANSFER, STAGE_HOST);
    vkReadBack(v, rb, n)
}

fn vkSampler(*DevState s, ref SamplerObj o) : void ! GfxError unsafe {
    let v = vkState(s);
    let d = o.desc;
    let i32 mip = d.mipFilter == MipFilter.Linear ? 1 : 0;
    let lod = d.lodRange();
    // mipFilter None: level 0 only (a max of 0.25 keeps it on level 0 whatever the filter)
    let f32 maxLod = d.mipFilter == MipFilter.None ? 0.25 : lod[1];
    let aniso = d.anisotropy() > 1 && v[0].features[VK_FEATURE_SAMPLER_ANISOTROPY] != 0;
    var maxAniso = f32(d.anisotropy());
    if maxAniso > v[0].maxAnisotropy { maxAniso = v[0].maxAnisotropy; }
    var ci = VkSamplerCreateInfo {
        sType: 31, next: mem.null<u8>(), flags: 0, magFilter: vkFilter(d.magF()), minFilter: vkFilter(d.minF()), mipmapMode: mip,
        addressU: vkWrap(d.u()), addressV: vkWrap(d.v()), addressW: vkWrap(d.w()), mipLodBias: d.lodBias, anisotropyEnable: aniso ? 1 : 0,
        maxAnisotropy: aniso ? maxAniso : 1.0, compareEnable: d.compare != Compare.Never ? 1 : 0, compareOp: vkCompare(d.compare),
        minLod: lod[0], maxLod: maxLod, borderColor: match d.border { TransparentBlack => 0, OpaqueBlack => 2, OpaqueWhite => 4 }, unnormalized: 0,
    };
    let x = mem.cast<VkSmpObj>(calloc(1, sizeof(VkSmpObj)));
    let r = v[0].createSampler(v[0].device, mem.addr(ci), mem.null<u8>(), mem.addr(x[0].sampler));
    if r != 0 {
        free(mem.cast<u8>(x));
        return GfxError.Failed("vkCreateSampler failed (VkResult {r})");
    }
    o.be = mem.cast<u8>(x);
}

fn vkDropSampler(*DevState s, *SamplerObj o) unsafe {
    let v = vkState(s);
    vkDoom(v, DOOM_SAMPLER, mem.cast<VkSmpObj>(o[0].be)[0].sampler, 0);
    vkDoom(v, DOOM_FREE, core.bitcast<u64>(o[0].be), 0);
}

fn vkShader(*DevState s, ref ShaderObj o) : void ! GfxError unsafe {
    let v = vkState(s);
    // without SPV_KHR_integer_dot_product: the module with plain integer code
    let code = o.code.spirvPlain.len() > 0 && !vkIntDot(v) ? o.code.spirvPlain : o.code.spirv;
    if code.len() == 0 || code.len() % 4 != 0 { return GfxError.Invalid("{o.code.name} has no SPIR-V"); }
    // the module's words, aligned
    let words = mem.cast<u32>(calloc(code.len() / 4, 4));
    defer free(mem.cast<u8>(words));
    mem.copy(mem.cast<u8>(words), code.cstr(), code.len());
    var ci = VkShaderModuleCreateInfo { sType: 16, next: mem.null<u8>(), flags: 0, codeSize: u64(code.len()), code: words };
    let x = mem.cast<VkShaderObj>(calloc(1, sizeof(VkShaderObj)));
    let r = v[0].createShaderModule(v[0].device, mem.addr(ci), mem.null<u8>(), mem.addr(x[0].module));
    if r != 0 {
        free(mem.cast<u8>(x));
        return GfxError.Failed("vkCreateShaderModule of {o.code.name} failed (VkResult {r})");
    }
    o.be = mem.cast<u8>(x);
}

fn vkDropShader(*DevState s, *ShaderObj o) unsafe {
    let v = vkState(s);
    vkDoom(v, DOOM_MODULE, mem.cast<VkShaderObj>(o[0].be)[0].module, 0);
    vkDoom(v, DOOM_FREE, core.bitcast<u64>(o[0].be), 0);
}

// cz copies a string with a terminating zero, for C.
fn cz(str x) : *u8 unsafe {
    let p = calloc(x.len() + 1, 1);
    mem.copy(p, x.cstr(), x.len());
    p
}

fn vkPipeline(*DevState s, ref PipelineObj o) : void ! GfxError unsafe {
    if o.compute { return vkComputePipeline(s, ref o); }
    let v = vkState(s);
    let dev = v[0].device;
    let none = mem.null<u8>();
    let d = o.desc;
    let p = mem.cast<VkPipeObj>(calloc(1, sizeof(VkPipeObj)));
    defer if mem.isNull(o.be) { vkFreePipe(v, p); }
    p[0].lay = vkLayoutFor(v, o)?;

    let vso = s[0].shaders.get(o.vs.id);
    let fso = s[0].shaders.get(o.fs.id);
    let vsEntry = cz(d.vertex.entry);
    let fsEntry = cz(d.fragment.entry);
    defer free(vsEntry);
    defer free(fsEntry);
    var [2]VkPipelineShaderStageCreateInfo stages;
    stages[0] = VkPipelineShaderStageCreateInfo {
        sType: 18, next: none, flags: 0, stage: 1, module: mem.cast<VkShaderObj>(vso[0].be)[0].module, name: vsEntry, specialization: none,
    };
    stages[1] = VkPipelineShaderStageCreateInfo {
        sType: 18, next: none, flags: 0, stage: 16, module: mem.cast<VkShaderObj>(fso[0].be)[0].module, name: fsEntry, specialization: none,
    };
    var [8]VkVertexInputBindingDescription vbs;
    for i in 0..int(d.vertex.bufferCount) {
        let b = d.vertex.buffers[i];
        vbs[i] = VkVertexInputBindingDescription { binding: u32.wrap(i), stride: u32.wrap(b.stride), inputRate: b.instance ? 1 : 0 };
    }
    var [16]VkVertexInputAttributeDescription attrs;
    for i in 0..int(d.vertex.attrCount) {
        let a = d.vertex.attrs[i];
        attrs[i] = VkVertexInputAttributeDescription {
            location: u32.wrap(a.location), binding: u32.wrap(a.buffer), format: vkVertexFormat(a.format), offset: u32.wrap(a.offset),
        };
    }
    var vi = VkPipelineVertexInputStateCreateInfo {
        sType: 19, next: none, flags: 0, bindingCount: u32.wrap(d.vertex.bufferCount), bindings: mem.cast<VkVertexInputBindingDescription>(mem.addr(vbs)),
        attributeCount: u32.wrap(d.vertex.attrCount), attributes: mem.cast<VkVertexInputAttributeDescription>(mem.addr(attrs)),
    };
    let i32 topology = match d.primitive { Points => 0, Lines => 1, LineStrip => 2, Triangles => 3, TriangleStrip => 4 };
    var ia = VkPipelineInputAssemblyStateCreateInfo { sType: 20, next: none, flags: 0, topology: topology, primitiveRestart: 0 };
    var vp = VkPipelineViewportStateCreateInfo {
        sType: 22, next: none, flags: 0, viewportCount: 1, viewports: mem.null<VkViewport>(), scissorCount: 1, scissors: mem.null<VkRect2D>(),
    };
    // Vulkan finds the winding in framebuffer coordinates (y down) after
    // the SPIR-V vertex stage's y flip, which leaves counter-clockwise on
    // screen counter-clockwise there
    var rs = VkPipelineRasterizationStateCreateInfo {
        sType: 23, next: none, flags: 0, depthClamp: 0, discard: 0, polygonMode: 0,
        cullMode: match d.cull { None => 0, Front => 1, Back => 2 },
        frontFace: d.frontFace == Winding.Ccw ? 0 : 1,
        depthBias: hasDepthBias(d) ? 1 : 0, depthBiasConstant: d.depthBias,
        depthBiasClamp: v[0].features[VK_FEATURE_DEPTH_BIAS_CLAMP] != 0 ? d.depthBiasClamp : 0.0, depthBiasSlope: d.depthBiasSlope, lineWidth: 1.0,
    };
    var ms = VkPipelineMultisampleStateCreateInfo {
        sType: 24, next: none, flags: 0, samples: u32.wrap(d.samples), sampleShading: 0, minSampleShading: 0.0, sampleMask: mem.null<u32>(),
        alphaToCoverage: d.alphaToCoverage ? 1 : 0, alphaToOne: 0,
    };
    let keep = VkStencilOpState { failOp: 0, passOp: 0, depthFailOp: 0, compareOp: 7, compareMask: 0, writeMask: 0, reference: 0 };
    let hasDepth = d.depthFormat != PixelFormat.None;
    let test = hasDepth && (d.depthCompare != Compare.Always || d.depthWrite);
    var ds = VkPipelineDepthStencilStateCreateInfo {
        sType: 25, next: none, flags: 0, depthTest: test ? 1 : 0, depthWrite: test && d.depthWrite ? 1 : 0,
        depthCompare: vkCompare(d.depthCompare), depthBounds: 0, stencilTest: 0, front: keep, back: keep, minDepthBounds: 0.0, maxDepthBounds: 1.0,
    };
    var [8]VkPipelineColorBlendAttachmentState atts;
    var [8]i32 colorFormats;
    for t in 0..o.ntargets {
        let x = o.targets[t];
        let b = x.state;
        atts[t] = VkPipelineColorBlendAttachmentState {
            enable: x.blend ? 1 : 0, srcColor: vkBlendFactor(b.srcColor), dstColor: vkBlendFactor(b.dstColor), colorOp: vkBlendOp(b.opColor),
            srcAlpha: vkBlendFactor(b.srcAlpha), dstAlpha: vkBlendFactor(b.dstAlpha), alphaOp: vkBlendOp(b.opAlpha), writeMask: u32(x.writeMask),
        };
        colorFormats[t] = vkFormat(x.format);
    }
    if v[0].features[VK_FEATURE_INDEPENDENT_BLEND] == 0 {
        for t in 1..o.ntargets {
            if o.targets[t].blend != o.targets[0].blend || o.targets[t].state != o.targets[0].state || o.targets[t].writeMask != o.targets[0].writeMask {
                return GfxError.Invalid("this Vulkan device blends every color target the same way (no independentBlend)");
            }
        }
    }
    var cb = VkPipelineColorBlendStateCreateInfo {
        sType: 26, next: none, flags: 0, logicOpEnable: 0, logicOp: 0, attachmentCount: u32.wrap(o.ntargets),
        attachments: mem.cast<VkPipelineColorBlendAttachmentState>(mem.addr(atts)), constants: [0.0, 0.0, 0.0, 0.0],
    };
    var [3]i32 dynStates;
    dynStates[0] = 0;     // VIEWPORT
    dynStates[1] = 1;     // SCISSOR
    dynStates[2] = 4;     // BLEND_CONSTANTS
    var dy = VkPipelineDynamicStateCreateInfo { sType: 27, next: none, flags: 0, count: 3, states: mem.cast<i32>(mem.addr(dynStates)) };
    var ri = VkPipelineRenderingCreateInfo {
        sType: 1000044002, next: none, viewMask: 0, colorCount: u32.wrap(o.ntargets), colorFormats: mem.cast<i32>(mem.addr(colorFormats)),
        depthFormat: hasDepth ? vkFormat(d.depthFormat) : 0, stencilFormat: 0,
    };
    var gci = VkGraphicsPipelineCreateInfo {
        sType: 28, next: mem.cast<u8>(mem.addr(ri)), flags: 0, stageCount: 2, stages: mem.cast<VkPipelineShaderStageCreateInfo>(mem.addr(stages)),
        vertexInput: mem.addr(vi), inputAssembly: mem.addr(ia), tessellation: none, viewport: mem.addr(vp), raster: mem.addr(rs),
        multisample: mem.addr(ms), depthStencil: mem.addr(ds), blend: mem.addr(cb), dynamic: mem.addr(dy),
        layout: p[0].lay[0].layout, renderPass: 0, subpass: 0, basePipeline: 0, basePipelineIndex: -1,
    };
    let r = v[0].createGraphicsPipelines(dev, v[0].pipelineCache, 1, mem.addr(gci), none, mem.addr(p[0].pipeline));
    if r != 0 { return GfxError.Failed("vkCreateGraphicsPipelines ({d.vertex.name}, {d.fragment.name}) failed (VkResult {r})"); }
    v[0].pipelineCacheDirty = true;
    o.be = mem.cast<u8>(p);
}

fn vkComputePipeline(*DevState s, ref PipelineObj o) : void ! GfxError unsafe {
    let v = vkState(s);
    let none = mem.null<u8>();
    let p = mem.cast<VkPipeObj>(calloc(1, sizeof(VkPipeObj)));
    defer if mem.isNull(o.be) { vkFreePipe(v, p); }
    p[0].lay = vkLayoutFor(v, o)?;
    let cso = s[0].shaders.get(o.vs.id);
    let entry = cz(o.desc.vertex.entry);
    defer free(entry);
    // the subgroup size the stage asks for (VkPipelineShaderStageRequiredSubgroupSizeCreateInfo)
    let sg = int(o.desc.vertex.subgroupSize);
    var rss = VkRequiredSubgroupSize { sType: 1000225001, next: none, size: u32(sg < 0 ? 0 : sg) };
    let sgNext = sg > 0 ? mem.cast<u8>(mem.addr(rss)) : none;
    var ci = VkComputePipelineCreateInfo {
        sType: 29, next: none, flags: 0,
        stage: VkPipelineShaderStageCreateInfo {
            sType: 18, next: sgNext, flags: vkSubgroupFlags(v, sg, int(o.desc.vertex.groupX)), stage: 32,
            module: mem.cast<VkShaderObj>(cso[0].be)[0].module, name: entry, specialization: none,
        },
        layout: p[0].lay[0].layout, basePipeline: 0, basePipelineIndex: -1,
    };
    let r = v[0].createComputePipelines(v[0].device, v[0].pipelineCache, 1, mem.addr(ci), none, mem.addr(p[0].pipeline));
    if r != 0 { return GfxError.Failed("vkCreateComputePipelines ({o.desc.vertex.name}) failed (VkResult {r})"); }
    v[0].pipelineCacheDirty = true;
    o.be = mem.cast<u8>(p);
}

// vkStageFlags is the VkShaderStageFlags of a pipeline's stage.
fn vkStageFlags(view PipelineObj o, int stage) : u32 { o.compute ? 32 : stage == 0 ? 1 : 16 }

// vkLayoutKey names what a pipeline's layout and the sets made for it
// depend on: per stage, each binding's kind, slot and binding number, and
// a uniform block's size, which is the range its descriptor gives (a
// larger block read through a smaller one's set is zeros past its end).
fn vkLayoutKey(view PipelineObj o) : str {
    var k = o.compute ? "c|" : "g|";
    for stage in 0..o.stageCount() {
        let code = o.stageCode(stage);
        for i in 0..int(code.bindingCount) {
            let b = code.bindings[i];
            k = "{k}{b.kind}:{b.slot}:{b.binding}:{b.kind == ShaderBindingKind.Uniform ? int(b.size) : 0},";
        }
        k = "{k}|";
    }
    k
}

// vkLayoutFor returns the layout shared by pipelines whose stages bind
// like d's, making it the first time.
fn vkLayoutFor(*Vk v, view PipelineObj d) : *VkLayout ! GfxError unsafe {
    let key = vkLayoutKey(d);
    for l in v[0].layouts {
        if l[0].key == key {
            l[0].refs += 1;
            return l;
        }
    }
    let dev = v[0].device;
    let none = mem.null<u8>();
    let l = mem.cast<VkLayout>(calloc(1, sizeof(VkLayout)));
    mem.write(mem.addr(l[0].key), 0, key);
    v[0].nextLayout += 1;
    l[0].id = v[0].nextLayout;
    l[0].refs = 1;
    match vkMakeLayout(v, d, l) {
        Ok => {},
        Err(e) => {
            for i in 0..2 {
                if l[0].setLayouts[i] != 0 && l[0].setLayouts[i] != v[0].emptySetLayout { v[0].destroySetLayout(dev, l[0].setLayouts[i], none); }
            }
            mem.drop(l, 0);
            free(mem.cast<u8>(l));
            return e;
        },
    }
    ref v[0].layouts.push(l);
    l
}

fn vkMakeLayout(*Vk v, view PipelineObj d, *VkLayout l) : void ! GfxError unsafe {
    let dev = v[0].device;
    let none = mem.null<u8>();
    // a descriptor set layout per stage: set 0 vertex (or compute), set 1 fragment
    for stage in 0..2 {
        if stage >= d.stageCount() {
            l[0].setLayouts[stage] = v[0].emptySetLayout;
            continue;
        }
        let code = d.stageCode(stage);
        var [16]VkDescriptorSetLayoutBinding bs;
        var nb = 0;
        for i in 0..int(code.bindingCount) {
            let b = code.bindings[i];
            if int(b.set) != stage { return GfxError.Invalid("{code.name}: binding {i} is in descriptor set {b.set}, not {stage}"); }
            let i32 kind = match b.kind { Uniform => 8, Texture => 2, Sampler => 0, StorageImage => 3, _ => 7 };    // storage buffers: STORAGE_BUFFER
            if b.kind != ShaderBindingKind.Uniform { l[0].setNeedsBindings[stage] = true; }
            bs[nb] = VkDescriptorSetLayoutBinding {
                binding: u32.wrap(b.binding), descriptorType: kind, count: 1, stages: vkStageFlags(d, stage), immutableSamplers: mem.null<u64>(),
            };
            nb += 1;
        }
        l[0].setUsed[stage] = nb > 0;
        if nb == 0 {
            l[0].setLayouts[stage] = v[0].emptySetLayout;
        } else {
            var ci = VkDescriptorSetLayoutCreateInfo { sType: 32, next: none, flags: 0, bindingCount: u32.wrap(nb), bindings: mem.cast<VkDescriptorSetLayoutBinding>(mem.addr(bs)) };
            vkCheck(v[0].createSetLayout(dev, mem.addr(ci), none, mem.addr(l[0].setLayouts[stage])), "vkCreateDescriptorSetLayout")?;
        }
    }
    // dynamic offsets: set 0's uniforms then set 1's, in binding order
    for stage in 0..d.stageCount() {
        let code = d.stageCode(stage);
        for b in 0..16 {
            for i in 0..int(code.bindingCount) {
                let x = code.bindings[i];
                if x.kind == ShaderBindingKind.Uniform && int(x.binding) == b {
                    l[0].dynSlots[l[0].ndyn] = int(x.slot);
                    l[0].ndyn += 1;
                }
            }
        }
    }
    var lci = VkPipelineLayoutCreateInfo {
        sType: 30, next: none, flags: 0, setLayoutCount: 2, setLayouts: mem.cast<u64>(mem.addr(l[0].setLayouts)), pushRangeCount: 0, pushRanges: none,
    };
    vkCheck(v[0].createPipelineLayout(dev, mem.addr(lci), none, mem.addr(l[0].layout)), "vkCreatePipelineLayout")?;
}

// vkReleaseLayout drops a pipeline's reference; the last one dooms it.
fn vkReleaseLayout(*Vk v, *VkLayout l) unsafe {
    l[0].refs -= 1;
    if l[0].refs > 0 { return; }
    vkDoomSets(v, l[0].own);
    vkDoom(v, DOOM_LAYOUT, l[0].layout, 0);
    for i in 0..2 {
        if l[0].setLayouts[i] != v[0].emptySetLayout { vkDoom(v, DOOM_SET_LAYOUT, l[0].setLayouts[i], 0); }
    }
    for i in 0..v[0].layouts.len() {
        if v[0].layouts[i] == l {
            let last = v[0].layouts.len() - 1;
            v[0].layouts[i] = v[0].layouts[last];
            ref v[0].layouts.pop();
            break;
        }
    }
    mem.drop(l, 0);
    vkDoom(v, DOOM_FREE, core.bitcast<u64>(mem.cast<u8>(l)), 0);
}

// vkFreePipe destroys a pipeline's objects now (a failed creation).
fn vkFreePipe(*Vk v, *VkPipeObj p) unsafe {
    if p[0].pipeline != 0 { v[0].destroyPipeline(v[0].device, p[0].pipeline, mem.null<u8>()); }
    if !mem.isNull(mem.cast<u8>(p[0].lay)) { vkReleaseLayout(v, p[0].lay); }
    free(mem.cast<u8>(p));
}

fn vkDoomSets(*Vk v, VkSetCache c) unsafe {
    for i in 0..2 {
        if c.sets[i] != 0 { vkDoom(v, DOOM_SET, c.pools[i], c.sets[i]); }
    }
}

fn vkDropPipeline(*DevState s, *PipelineObj o) unsafe {
    let v = vkState(s);
    let p = mem.cast<VkPipeObj>(o[0].be);
    // sets cached on bindings objects for its layout go when they do, or
    // when their cache slot is reused
    vkDoom(v, DOOM_PIPELINE, p[0].pipeline, 0);
    vkReleaseLayout(v, p[0].lay);
    vkDoom(v, DOOM_FREE, core.bitcast<u64>(o[0].be), 0);
}

fn vkBindings(*DevState s, ref BindingsObj o) : void ! GfxError unsafe {
    o.be = calloc(1, sizeof(VkBindObj));
}

fn vkDropBindings(*DevState s, *BindingsObj o) unsafe {
    let v = vkState(s);
    let b = mem.cast<VkBindObj>(o[0].be);
    for i in 0..VK_BIND_CACHE { vkDoomSets(v, b[0].cache[i]); }
    vkDoom(v, DOOM_FREE, core.bitcast<u64>(o[0].be), 0);
}

// vkAllocSet allocates a descriptor set, adding a pool when they are full.
fn vkAllocSet(*Vk v, u64 layout, ref u64 pool) : u64 unsafe {
    let dev = v[0].device;
    var lay = layout;
    var u64 set = 0;
    let np = v[0].setPools.len();
    if np > 0 {
        let p = v[0].setPools[np - 1];
        var ai = VkDescriptorSetAllocateInfo { sType: 34, next: mem.null<u8>(), pool: p, count: 1, layouts: mem.addr(lay) };
        if v[0].allocateDescriptorSets(dev, mem.addr(ai), mem.addr(set)) == 0 {
            pool = p;
            return set;
        }
    }
    var [5]VkDescriptorPoolSize sizes;
    sizes[0] = VkDescriptorPoolSize { kind: 8, count: 4096 };
    sizes[1] = VkDescriptorPoolSize { kind: 2, count: 4096 };
    sizes[2] = VkDescriptorPoolSize { kind: 0, count: 4096 };
    sizes[3] = VkDescriptorPoolSize { kind: 7, count: 4096 };
    sizes[4] = VkDescriptorPoolSize { kind: 3, count: 1024 };       // STORAGE_IMAGE
    var ci = VkDescriptorPoolCreateInfo { sType: 33, next: mem.null<u8>(), flags: 1, maxSets: 2048, sizeCount: 5, sizes: mem.cast<VkDescriptorPoolSize>(mem.addr(sizes)) };
    var u64 p = 0;
    let r = v[0].createDescriptorPool(dev, mem.addr(ci), mem.null<u8>(), mem.addr(p));
    if r != 0 { panic("gfx: vkCreateDescriptorPool failed (VkResult {r})"); }
    ref v[0].setPools.push(p);
    var ai = VkDescriptorSetAllocateInfo { sType: 34, next: mem.null<u8>(), pool: p, count: 1, layouts: mem.addr(lay) };
    let r2 = v[0].allocateDescriptorSets(dev, mem.addr(ai), mem.addr(set));
    if r2 != 0 { panic("gfx: vkAllocateDescriptorSets failed (VkResult {r2})"); }
    pool = p;
    set
}

// vkMakeSets makes the pipeline's descriptor sets for a bindings object
// (null for none): uniforms point at the ring, textures, samplers and
// storage buffers at the bindings' images, samplers and buffers.
fn vkMakeSets(*DevState s, *Vk v, *PipelineObj po, *VkLayout p, *BindingsObj bo, u64 dynKey) : VkSetCache unsafe {
    var c = VkSetCache { layout: p[0].id, gen: v[0].ringGen, dynKey: dynKey, sets: [0, 0], pools: [0, 0] };
    for stage in 0..po[0].stageCount() {
        if !p[0].setUsed[stage] { continue; }
        var u64 pool = 0;
        let set = vkAllocSet(v, p[0].setLayouts[stage], ref pool);
        c.sets[stage] = set;
        c.pools[stage] = pool;
        let code = po[0].stageCode(stage);
        var [16]VkWriteDescriptorSet writes;
        var [16]VkDescriptorImageInfo imgs;
        var [16]VkDescriptorBufferInfo bufs;
        var n = 0;
        var nstore = 0;
        for i in 0..int(code.bindingCount) {
            let b = code.bindings[i];
            let k = int(b.slot);
            var i32 kind = 8;
            match b.kind {
                Uniform => {
                    bufs[n] = VkDescriptorBufferInfo { buffer: v[0].ring.buf, offset: 0, range: u64(int(b.size)) };
                },
                Texture => {
                    kind = 2;
                    let io = boundImage(s, bo, code, b);
                    // depth images rest in LAYOUT_READ too, and read as their depth in .r
                    let x = mem.cast<VkImgObj>(io[0].be);
                    imgs[n] = VkDescriptorImageInfo { sampler: 0, iview: x[0].iview, layout: x[0].rest };
                },
                StorageImage => {
                    kind = 3;
                    let io = boundStorageImage(s, bo, code, b);
                    imgs[n] = VkDescriptorImageInfo { sampler: 0, iview: mem.cast<VkImgObj>(io[0].be)[0].iview, layout: LAYOUT_GENERAL };
                },
                Sampler => {
                    kind = 0;
                    if mem.isNull(bo) || k >= bo[0].nsamplers { panic("gfx: {code.name} reads sampler {k}, and the bindings have no sampler {k}"); }
                    let so = s[0].samplers.get(bo[0].samplers[k].id);
                    if mem.isNull(so) { panic("gfx: bindings use a destroyed sampler"); }
                    imgs[n] = VkDescriptorImageInfo { sampler: mem.cast<VkSmpObj>(so[0].be)[0].sampler, iview: 0, layout: 0 };
                },
                _ => {
                    kind = 7;
                    let sb = storageBuffer(s, bo, nstore, b.kind == ShaderBindingKind.Storage, code.name);
                    let vb = mem.cast<VkBufObj>(sb[0].be);
                    let off = mem.isNull(bo) ? 0 : bo[0].storageOffsets[nstore];
                    let size = mem.isNull(bo) ? 0 : bo[0].storageSizes[nstore];
                    bufs[n] = VkDescriptorBufferInfo { buffer: vb[0].copies[vb[0].active].buf, offset: u64(off), range: size == 0 ? VK_WHOLE : u64(size) };
                    nstore += 1;
                },
            }
            writes[n] = VkWriteDescriptorSet {
                sType: 35, next: mem.null<u8>(), set: set, binding: u32.wrap(b.binding), arrayElement: 0, count: 1, kind: kind,
                images: mem.offset(mem.cast<VkDescriptorImageInfo>(mem.addr(imgs)), n),
                buffers: mem.offset(mem.cast<VkDescriptorBufferInfo>(mem.addr(bufs)), n), texelViews: mem.null<u64>(),
            };
            n += 1;
        }
        v[0].updateDescriptorSets(v[0].device, u32.wrap(n), mem.cast<VkWriteDescriptorSet>(mem.addr(writes)), 0, mem.null<u8>());
    }
    c
}

// vkSets returns the cached sets of a pipeline's layout with a bindings
// object (or none), making them on a miss.
fn vkSets(*DevState s, *Vk v, *PipelineObj po, *BindingsObj bo) : *VkSetCache unsafe {
    let p = mem.cast<VkPipeObj>(po[0].be)[0].lay;
    let gen = v[0].ringGen;
    if !(p[0].setNeedsBindings[0] || p[0].setNeedsBindings[1]) || mem.isNull(bo) || mem.isNull(bo[0].be) {
        let c = mem.addr(p[0].own);
        if c[0].gen != gen || c[0].layout != p[0].id {
            vkDoomSets(v, c[0]);
            c[0] = vkMakeSets(s, v, po, p, bo, 0);
        }
        return c;
    }
    let key = vkDynKey(s, bo);
    let b = mem.cast<VkBindObj>(bo[0].be);
    for i in 0..VK_BIND_CACHE {
        let c = mem.offset(mem.cast<VkSetCache>(mem.addr(b[0].cache)), i);
        if c[0].layout == p[0].id && c[0].gen == gen && c[0].dynKey == key { return c; }
    }
    let c = mem.offset(mem.cast<VkSetCache>(mem.addr(b[0].cache)), b[0].next);
    b[0].next = (b[0].next + 1) % VK_BIND_CACHE;
    vkDoomSets(v, c[0]);
    c[0] = vkMakeSets(s, v, po, p, bo, key);
    c
}

// vkDynKey stands for the copies the bindings' dynamic storage buffers
// have active, which update() changes: sets made for other copies are
// stale. 0 when there are none.
fn vkDynKey(*DevState s, *BindingsObj bo) : u64 unsafe {
    var u64 k = 0;
    for i in 0..bo[0].nstorage {
        let b = s[0].buffers.get(bo[0].storage[i].id);
        if !mem.isNull(b) && b[0].dynamic {
            let vb = mem.cast<VkBufObj>(b[0].be);
            k = ((k << 7) | (k >> 57)) ^ vb[0].copies[vb[0].active].buf;
        }
    }
    k
}

// ---------------------------------------------------------------- passes

fn vkBegin(*DevState s, ref PassRec rec) : bool unsafe {
    let v = vkState(s);
    vkFrame(v);
    if rec.compute || rec.colors[0].id != 0 || rec.desc.depth.id != 0 || v[0].acquired { return true; }
    if v[0].copyPresent { return vkCopyAcquire(s, v, ref rec); }
    let dev = v[0].device;
    if s[0].resized || s[0].vsyncChanged || v[0].swapchain == 0 {
        if s[0].vsyncChanged { vkPickPresentMode(s, v); }
        match vkSwapchain(s, v) { Ok => {}, Err(e) => { return false; } }
        if v[0].swapchain == 0 { return false; }
        rec.width = s[0].width;
        rec.height = s[0].height;
    }
    let f = v[0].slot;
    var u32 idx = 0;
    let r = v[0].acquireNextImage(dev, v[0].swapchain, 2000000000, v[0].acquiredSem[f], 0, mem.addr(idx));
    if r == VK_ERROR_OUT_OF_DATE {
        s[0].resized = true;
        return false;
    }
    if r != VK_SUCCESS && r != VK_SUBOPTIMAL { return false; }
    v[0].imageIndex = idx;
    v[0].acquired = true;
    v[0].swapUsed = false;
    true
}

// vkEnd translates the pass's streams into the frame's command buffer.
fn vkEnd(*DevState s, *PassRec rec) unsafe {
    let v = vkState(s);
    let cb = v[0].cmd[v[0].slot];
    let d = rec[0].desc;

    // every uniform block of the pass fits in the ring's region
    let need = passUniformBytes(s, rec);
    if v[0].ringUsed + need > v[0].ringRegion { vkGrowRing(v, v[0].ringUsed + need).expect("gfx: Vulkan uniform ring"); }
    if rec[0].compute {
        vkEndCompute(s, v, cb, rec);
        vkStampPass(v, cb, rec);
        return;
    }

    if v[0].uploads {
        vkMemoryBarrier(v, cb, ACCESS_TRANSFER_WRITE, ACCESS_VERTEX | ACCESS_INDEX | ACCESS_SHADER_READ | ACCESS_INDIRECT, STAGE_TRANSFER,
            STAGE_VERTEX_INPUT | STAGE_VERTEX_SHADER | STAGE_FRAGMENT_SHADER | STAGE_DRAW_INDIRECT);
        v[0].uploads = false;
    }

    // attachments into their layouts: a single-sample target and resolve
    // image from LAYOUT_READ, where they rest; multisampled targets stay
    // in their attachment layouts. One barrier call for them all.
    var bars = vkBarriers();
    var [8]u64 colorViews;
    var [8]u64 colorImages;
    var [8]i32 colorRest;       // LAYOUT_READ, or LAYOUT_GENERAL for a storage image
    var ncolors = 0;
    var colorRests = false;
    var u64 resolveView = 0;
    var u64 resolveImage = 0;
    var i32 resolveRest = LAYOUT_READ;
    let images = rec[0].colors[0].id != 0;
    if images {
        ncolors = rec[0].ncolors;
        for k in 0..ncolors {
            let po = s[0].images.get(rec[0].colors[k].id);
            let io = mem.cast<VkImgObj>(po[0].be);
            colorViews[k] = vkAttachView(po, d);
            colorImages[k] = io[0].image;
            colorRest[k] = io[0].rest;
            colorRests = io[0].samples == 1;
            if colorRests {
                ref bars.add(io[0].image, 1, io[0].rest, LAYOUT_COLOR, 0, ACCESS_COLOR_READ | ACCESS_COLOR_WRITE,
                    STAGE_SHADERS | STAGE_TRANSFER, STAGE_COLOR_OUTPUT);
            } else {
                ref bars.add(io[0].image, 1, LAYOUT_COLOR, LAYOUT_COLOR, ACCESS_COLOR_WRITE, ACCESS_COLOR_READ | ACCESS_COLOR_WRITE,
                    STAGE_COLOR_OUTPUT, STAGE_COLOR_OUTPUT);
            }
        }
        if d.resolve.id != 0 {
            let ro = mem.cast<VkImgObj>(s[0].images.get(d.resolve.id)[0].be);
            resolveView = ro[0].aview;
            resolveImage = ro[0].image;
            resolveRest = ro[0].rest;
            ref bars.add(resolveImage, 1, resolveRest, LAYOUT_COLOR, 0, ACCESS_COLOR_WRITE, STAGE_SHADERS | STAGE_TRANSFER, STAGE_COLOR_OUTPUT);
        }
    } else if depthOnly(d) {
        // no color attachment
    } else {
        let idx = int(v[0].imageIndex);
        ref bars.add(v[0].images[idx], 1, v[0].swapUsed ? LAYOUT_COLOR : LAYOUT_UNDEFINED, LAYOUT_COLOR,
            v[0].swapUsed ? ACCESS_COLOR_WRITE : 0, ACCESS_COLOR_READ | ACCESS_COLOR_WRITE, STAGE_COLOR_OUTPUT, STAGE_COLOR_OUTPUT);
        v[0].swapUsed = true;
        ncolors = 1;
        if s[0].samples > 1 {
            // into the multisampled target, resolved into the window's image
            colorViews[0] = v[0].msaa.iview;
            colorImages[0] = v[0].msaa.image;
            ref bars.add(colorImages[0], 1, LAYOUT_COLOR, LAYOUT_COLOR, ACCESS_COLOR_WRITE, ACCESS_COLOR_READ | ACCESS_COLOR_WRITE,
                STAGE_COLOR_OUTPUT, STAGE_COLOR_OUTPUT);
            resolveView = v[0].views[idx];
            resolveImage = v[0].images[idx];
        } else {
            colorViews[0] = v[0].views[idx];
            colorImages[0] = v[0].images[idx];
        }
    }
    var u64 depthView = 0;
    var u64 depthImage = 0;
    var depthRests = false;
    var u32 depthAspect = 2;
    if d.depth.id != 0 {
        let zp = s[0].images.get(d.depth.id);
        let zo = mem.cast<VkImgObj>(zp[0].be);
        depthView = vkAttachView(zp, d);
        depthImage = zo[0].image;
        depthRests = zo[0].samples == 1;
        depthAspect = zo[0].aspect;
    } else if !images && s[0].depth {
        depthView = v[0].depth.iview;
        depthImage = v[0].depth.image;
    }
    if depthImage != 0 && depthRests {
        ref bars.add(depthImage, depthAspect, LAYOUT_READ, LAYOUT_DEPTH, 0, ACCESS_DEPTH_READ | ACCESS_DEPTH_WRITE,
            STAGE_SHADERS | STAGE_TRANSFER, STAGE_EARLY_TESTS | STAGE_LATE_TESTS);
    } else if depthImage != 0 {
        ref bars.add(depthImage, depthAspect, LAYOUT_DEPTH, LAYOUT_DEPTH, ACCESS_DEPTH_WRITE, ACCESS_DEPTH_READ | ACCESS_DEPTH_WRITE,
            STAGE_LATE_TESTS, STAGE_EARLY_TESTS | STAGE_LATE_TESTS);
    }
    ref bars.record(v, cb);

    let i32 load = vkLoadOp(d.action);
    var [8]VkRenderingAttachmentInfo colors;
    for k in 0..ncolors {
        let c = passClear(d, k);
        let rv = k == 0 ? resolveView : 0;
        colors[k] = VkRenderingAttachmentInfo {
            sType: 1000044001, next: mem.null<u8>(), iview: colorViews[k], layout: LAYOUT_COLOR,
            resolveMode: rv != 0 ? 2 : 0, resolveView: rv, resolveLayout: rv != 0 ? LAYOUT_COLOR : 0,   // AVERAGE
            loadOp: load, storeOp: 0, clear: VkClearValue { v: [c.r, c.g, c.b, c.a] },
        };
    }
    var depth = VkRenderingAttachmentInfo {
        sType: 1000044001, next: mem.null<u8>(), iview: depthView, layout: LAYOUT_DEPTH, resolveMode: 0, resolveView: 0, resolveLayout: 0,
        loadOp: vkLoadOp(depthLoad(d)), storeOp: 0, clear: VkClearValue { v: [d.clearDepth, 0.0, 0.0, 0.0] },
    };
    let parallel = s[0].parallel && passStreams(rec) >= 2 && passDraws(s, rec) >= VK_PARALLEL_DRAWS;
    let w = rec[0].width;
    let h = rec[0].height;
    var ri = VkRenderingInfo {
        sType: 1000044000, next: mem.null<u8>(), flags: parallel ? 1 : 0,       // CONTENTS_SECONDARY_COMMAND_BUFFERS
        area: VkRect2D { x: 0, y: 0, width: u32.wrap(w), height: u32.wrap(h) },
        layerCount: 1, viewMask: 0, colorCount: u32.wrap(ncolors), colors: mem.cast<VkRenderingAttachmentInfo>(mem.addr(colors)),
        depth: depthImage != 0 ? mem.addr(depth) : mem.null<VkRenderingAttachmentInfo>(), stencil: mem.null<VkRenderingAttachmentInfo>(),
    };
    v[0].cmdBeginRendering(cb, mem.addr(ri));
    if parallel {
        vkTranslateParallel(s, v, cb, rec);
    } else {
        var at = v[0].ringUsed;
        var dispatched = false;
        for k in 0..passStreams(rec) {
            let e = passStream(s, rec, k);
            vkReplay(s, v, cb, rec, e, at, false, ref dispatched);
            at += e[0].uniformBytes;
        }
        v[0].ringUsed = at;
    }
    v[0].cmdEndRendering(cb);
    if colorRests {
        for k in 0..ncolors {
            ref bars.add(colorImages[k], 1, LAYOUT_COLOR, colorRest[k], ACCESS_COLOR_WRITE, ACCESS_SHADER_READ, STAGE_COLOR_OUTPUT, STAGE_SHADERS);
        }
    }
    if resolveImage != 0 && images {
        ref bars.add(resolveImage, 1, LAYOUT_COLOR, resolveRest, ACCESS_COLOR_WRITE, ACCESS_SHADER_READ, STAGE_COLOR_OUTPUT, STAGE_SHADERS);
    }
    if depthImage != 0 && depthRests {
        ref bars.add(depthImage, depthAspect, LAYOUT_DEPTH, LAYOUT_READ, ACCESS_DEPTH_WRITE, ACCESS_SHADER_READ, STAGE_LATE_TESTS, STAGE_SHADERS);
    }
    ref bars.record(v, cb);
    vkStampPass(v, cb, rec);
}

// vkEndCompute translates a compute pass: what came before it (uploads,
// passes) is visible to its dispatches, each dispatch sees what the ones
// before it wrote, and what they write is visible to what comes after.
fn vkEndCompute(*DevState s, *Vk v, *u8 cb, *PassRec rec) unsafe {
    vkMemoryBarrier(v, cb, ACCESS_TRANSFER_WRITE | ACCESS_SHADER_WRITE | ACCESS_COLOR_WRITE, ACCESS_SHADER_READ | ACCESS_SHADER_WRITE | ACCESS_UNIFORM | ACCESS_INDIRECT,
        STAGE_TRANSFER | STAGE_SHADERS | STAGE_VERTEX_INPUT | STAGE_COLOR_OUTPUT, STAGE_COMPUTE | STAGE_DRAW_INDIRECT);
    var at = v[0].ringUsed;
    var dispatched = false;
    for k in 0..passStreams(rec) {
        let e = passStream(s, rec, k);
        vkReplay(s, v, cb, rec, e, at, false, ref dispatched);
        at += e[0].uniformBytes;
    }
    v[0].ringUsed = at;
    if dispatched {
        vkMemoryBarrier(v, cb, ACCESS_SHADER_WRITE, ACCESS_VERTEX | ACCESS_INDEX | ACCESS_SHADER_READ | ACCESS_SHADER_WRITE | ACCESS_TRANSFER_READ | ACCESS_INDIRECT,
            STAGE_COMPUTE, STAGE_VERTEX_INPUT | STAGE_SHADERS | STAGE_TRANSFER | STAGE_DRAW_INDIRECT);
    }
}

// vkSecondary hands out the next secondary command buffer of frame slot
// f, making one (with its own pool) when all are in use.
fn vkSecondary(*Vk v, int f) : *u8 unsafe {
    let l = mem.offset(mem.cast<List<VkSecondary>>(mem.addr(v[0].secondaries)), f);
    if v[0].secUsed[f] == l[0].len() {
        var pci = VkCommandPoolCreateInfo { sType: 39, next: mem.null<u8>(), flags: 2, family: v[0].family };     // RESET_COMMAND_BUFFER
        var u64 pool = 0;
        let r = v[0].createCommandPool(v[0].device, mem.addr(pci), mem.null<u8>(), mem.addr(pool));
        if r != 0 { panic("gfx: vkCreateCommandPool failed (VkResult {r})"); }
        var ai = VkCommandBufferAllocateInfo { sType: 40, next: mem.null<u8>(), pool: pool, level: 1, count: 1 };    // SECONDARY
        var cb = mem.null<u8>();
        let r2 = v[0].allocateCommandBuffers(v[0].device, mem.addr(ai), mem.addr(cb));
        if r2 != 0 { panic("gfx: vkAllocateCommandBuffers failed (VkResult {r2})"); }
        ref l[0].push(VkSecondary { pool: pool, cb: cb });
    }
    let x = l[0][v[0].secUsed[f]];
    v[0].secUsed[f] += 1;
    x.cb
}

// vkTranslateParallel records each of the pass's streams into a
// secondary command buffer of its own, on the parallel for pool, and
// executes them in order. Each stream's uniforms go to its own range of
// the ring; descriptor sets are made under v.setLock.
fn vkTranslateParallel(*DevState s, *Vk v, *u8 cb, *PassRec rec) unsafe {
    let n = passStreams(rec);
    let f = v[0].slot;
    let secs = mem.alloc<*u8>(n);
    let bases = mem.alloc<int>(n);
    var at = v[0].ringUsed;
    for k in 0..n {
        secs[k] = vkSecondary(v, f);
        bases[k] = at;
        at += passStream(s, rec, k)[0].uniformBytes;
    }
    v[0].ringUsed = at;
    var [8]i32 colorFormats;
    for k in 0..rec[0].ncolors { colorFormats[k] = vkFormat(rec[0].colorFormats[k]); }
    var ri = VkCommandBufferInheritanceRenderingInfo {
        sType: 1000044004, next: mem.null<u8>(), flags: 0, viewMask: 0, colorCount: u32.wrap(rec[0].ncolors),
        colorFormats: mem.cast<i32>(mem.addr(colorFormats)),
        depthFormat: rec[0].depthFormat != PixelFormat.None ? vkFormat(rec[0].depthFormat) : 0, stencilFormat: 0, samples: u32.wrap(rec[0].samples),
    };
    var inh = VkCommandBufferInheritanceInfo {
        sType: 41, next: mem.cast<u8>(mem.addr(ri)), renderPass: 0, subpass: 0, framebuffer: 0, occlusionQuery: 0, queryFlags: 0, statistics: 0,
    };
    let ip = mem.addr(inh);
    v[0].setLock = 0;
    parallel(chunk: 1) for k in 0..n {
        vkRecordSecondary(s, v, rec, k, secs[k], bases[k], ip);
    }
    v[0].cmdExecuteCommands(cb, u32.wrap(n), secs);
    mem.free(secs);
    mem.free(bases);
}

fn vkRecordSecondary(*DevState s, *Vk v, *PassRec rec, int k, *u8 sec, int ringAt, *VkCommandBufferInheritanceInfo inh) unsafe {
    var bi = VkCommandBufferBeginInfo { sType: 42, next: mem.null<u8>(), flags: 3, inheritance: mem.cast<u8>(inh) };   // ONE_TIME_SUBMIT | RENDER_PASS_CONTINUE
    v[0].beginCommandBuffer(sec, mem.addr(bi));
    var dispatched = false;
    vkReplay(s, v, sec, rec, passStream(s, rec, k), ringAt, true, ref dispatched);
    v[0].endCommandBuffer(sec);
}

// vkReplay records one stream's commands into cb, its uniform blocks into
// the ring from ringAt. locked takes v.setLock around descriptor set
// lookups, for streams translated in parallel.
fn vkReplay(*DevState s, *Vk v, *u8 cb, *PassRec rec, *EncState e, int ringAt, bool locked, ref bool dispatched) unsafe {
    let compute = rec[0].compute;
    let i32 bindPoint = compute ? 1 : 0;
    let w = rec[0].width;
    let h = rec[0].height;
    if !compute {
        var vp = VkViewport { x: 0.0, y: 0.0, width: f32(w), height: f32(h), minDepth: 0.0, maxDepth: 1.0 };
        v[0].cmdSetViewport(cb, 0, 1, mem.addr(vp));
        var sc = VkRect2D { x: 0, y: 0, width: u32.wrap(w), height: u32.wrap(h) };
        v[0].cmdSetScissor(cb, 0, 1, mem.addr(sc));
        var [4]f32 zero;
        v[0].cmdSetBlendConstants(cb, mem.cast<f32>(mem.addr(zero)));
    }

    var po = mem.null<PipelineObj>();
    var p = mem.null<VkPipeObj>();
    var u32 pipeId = 0;
    var bo = mem.null<BindingsObj>();
    var u32 bindId = 0;
    var setsDirty = true;     // the pipeline or bindings changed: look the sets up
    var dynDirty = true;      // a uniform block changed: bind with new offsets
    var ibDirty = true;       // bind the index buffer with the pipeline's type at the next drawIndexed
    var c = mem.null<VkSetCache>();
    var [16]u32 unif;         // ring offsets by uniform slot
    var [16]int usz;          // and the bytes set
    var [16]u32 dyn;
    var bx = noBindings();    // the bindings with setVertexBuffer/setIndexBuffer's buffers in place
    var overridden = false;   // bo is bx
    // what is bound: draws that change neither keep it
    var u64 boundLayout = 0;
    var [2]u64 boundSets;
    var [16]u32 boundDyn;
    let ring = v[0].ring.map;
    let regionBase = v[0].slot * v[0].ringRegion;
    var off = ringAt;
    var u32 query = 0;        // the query counting
    var u32 queryAt = 0;      // its index in the pool
    let words = e[0].words;
    let n = e[0].len;
    var i = 0;
    while i < n {
        let op = int(words[i] & 255);
        if op == OP_BEGIN_QUERY {
            let k = queryBegin(s, mem.offset(words, i), ref query, compute, vkOcc(v, v[0].slot));
            queryAt = u32.wrap(v[0].slot * MAX_QUERY_BEGINS + k);
            v[0].cmdBeginQuery(cb, v[0].occPool, queryAt, v[0].features[VK_FEATURE_OCCLUSION_QUERY_PRECISE] != 0 ? 1 : 0);    // PRECISE
            i += 2;
            continue;
        }
        if op == OP_END_QUERY {
            queryEnd(ref query);
            v[0].cmdEndQuery(cb, v[0].occPool, queryAt);
            i += 1;
            continue;
        }
        if op == OP_DRAW || op == OP_DRAW_INDEXED || op == OP_DISPATCH || op == OP_DRAW_INDIRECT || op == OP_DISPATCH_INDIRECT {
            let isDispatch = op == OP_DISPATCH || op == OP_DISPATCH_INDIRECT;
            if isDispatch && !compute { panic("gfx: dispatch in a render pass (use beginCompute)"); }
            if !isDispatch && compute { panic("gfx: draw in a compute pass"); }
            if mem.isNull(po) { panic("gfx: {compute ? "dispatch" : "draw"} with no pipeline set"); }
            if setsDirty {
                if locked { while !core.atomicCas(mem.addr(v[0].setLock), 0, 1) {} }
                c = vkSets(s, v, po, bo);
                if locked { core.atomicStore(mem.addr(v[0].setLock), 0); }
                setsDirty = false;
                dynDirty = true;
            }
            if dynDirty {
                checkUniforms(po, mem.cast<int>(mem.addr(usz)));
                let l = p[0].lay;
                var same = l[0].layout == boundLayout && c[0].sets[0] == boundSets[0] && c[0].sets[1] == boundSets[1];
                for k in 0..l[0].ndyn {
                    dyn[k] = unif[l[0].dynSlots[k]];
                    if dyn[k] != boundDyn[k] { same = false; }
                }
                let first = l[0].setUsed[0] ? 0 : 1;
                let count = (l[0].setUsed[0] ? 1 : 0) + (l[0].setUsed[1] ? 1 : 0);
                if count > 0 && !same {
                    v[0].cmdBindDescriptorSets(cb, bindPoint, l[0].layout, u32.wrap(first), u32.wrap(count),
                        mem.offset(mem.cast<u64>(mem.addr(c[0].sets)), first), u32.wrap(l[0].ndyn), mem.cast<u32>(mem.addr(dyn)));
                    boundLayout = l[0].layout;
                    boundSets[0] = c[0].sets[0];
                    boundSets[1] = c[0].sets[1];
                    for k in 0..l[0].ndyn { boundDyn[k] = dyn[k]; }
                }
                dynDirty = false;
            }
            let mark = vkMark(v, cb, rec, po, op, op == OP_DRAW_INDIRECT || op == OP_DISPATCH_INDIRECT ? words[i + 2] : words[i + 1], op == OP_DRAW || op == OP_DISPATCH || op == OP_DRAW_INDEXED ? words[i + 2] : words[i + 1]);
            if op == OP_DRAW {
                v[0].cmdDraw(cb, words[i + 2], words[i + 3], words[i + 1], words[i + 4]);
                i += 5;
            } else if op == OP_DISPATCH || op == OP_DISPATCH_INDIRECT {
                if dispatched {
                    // the dispatches before may have written this one's arguments too
                    vkMemoryBarrier(v, cb, ACCESS_SHADER_WRITE, ACCESS_SHADER_READ | ACCESS_SHADER_WRITE | ACCESS_INDIRECT, STAGE_COMPUTE,
                        STAGE_COMPUTE | STAGE_DRAW_INDIRECT);
                }
                if op == OP_DISPATCH {
                    v[0].cmdDispatch(cb, words[i + 1], words[i + 2], words[i + 3]);
                    i += 4;
                } else {
                    let ab = vkArgs(s, mem.offset(words, i));
                    v[0].cmdDispatchIndirect(cb, ab, u64(words[i + 2]));
                    i += 3;
                }
                dispatched = true;
            } else if op == OP_DRAW_INDIRECT {
                let ab = vkArgs(s, mem.offset(words, i));
                let indexed = (words[i] & 256) != 0;
                if indexed {
                    if mem.isNull(bo) || bo[0].index.id == 0 { panic("gfx: drawIndexedIndirect with no index buffer bound"); }
                    if ibDirty {
                        vkBindIndex(s, v, cb, po, bo);
                        ibDirty = false;
                    }
                }
                // a draw at a time: several in one call need the multiDrawIndirect feature
                for k in 0..int(words[i + 3]) {
                    let at = u64(int(words[i + 2]) + k * int(words[i + 4]));
                    if indexed { v[0].cmdDrawIndexedIndirect(cb, ab, at, 1, 20); } else { v[0].cmdDrawIndirect(cb, ab, at, 1, 16); }
                }
                i += 5;
            } else {
                if mem.isNull(bo) || bo[0].index.id == 0 { panic("gfx: drawIndexed with no index buffer bound"); }
                if ibDirty {
                    vkBindIndex(s, v, cb, po, bo);
                    ibDirty = false;
                }
                v[0].cmdDrawIndexed(cb, words[i + 1], words[i + 4], words[i + 2], i32.wrap(int(words[i + 3])), words[i + 5]);
                i += 6;
            }
            vkMarkEnd(v, cb, mark);
        } else if op == OP_UNIFORMS {
            let slot = int(words[i] >> 8);
            let size = int(words[i + 1]);
            mem.copy(mem.offset(ring, regionBase + off), mem.cast<u8>(mem.offset(words, i + 2)), size);
            if slot < 16 {
                unif[slot] = u32.wrap(regionBase + off);
                usz[slot] = size;
            }
            off += (size + VK_UNIFORM_ALIGN - 1) & -VK_UNIFORM_ALIGN;
            dynDirty = true;
            i += 2 + (size + 3) / 4;
        } else if op == OP_PIPELINE {
            let id = words[i + 1];
            if id != pipeId {
                po = s[0].pipelines.get(id);
                if mem.isNull(po) { panic("gfx: setPipeline with a destroyed pipeline"); }
                if po[0].compute != compute {
                    panic(compute ? "gfx: a render pipeline in a compute pass" : "gfx: a compute pipeline in a render pass");
                }
                if !compute && pipelineFits(po, rec) != "" {
                    panic("gfx: {pipelineFits(po, rec)}");
                }
                p = mem.cast<VkPipeObj>(po[0].be);
                pipeId = id;
                v[0].cmdBindPipeline(cb, bindPoint, p[0].pipeline);
                setsDirty = true;
                ibDirty = true;
            }
            i += 2;
        } else if op == OP_BINDINGS {
            let id = words[i + 1];
            if id != bindId || overridden {
                bo = s[0].bindings.get(id);
                if mem.isNull(bo) { panic("gfx: setBindings with destroyed bindings"); }
                bindId = id;
                overridden = false;
                if !compute { vkBindBuffers(s, v, cb, bo); }
                setsDirty = true;
                ibDirty = true;
            }
            i += 2;
        } else if op == OP_VERTEX_BUFFER || op == OP_INDEX_BUFFER {
            if !overridden {
                bx = mem.isNull(bo) ? noBindings() : bo[0];
                overridden = true;
            }
            if op == OP_VERTEX_BUFFER { overrideVertex(s, ref bx, mem.offset(words, i)); } else { overrideIndex(s, ref bx, mem.offset(words, i)); }
            bo = mem.addr(bx);
            if op == OP_VERTEX_BUFFER && !compute { vkBindBuffers(s, v, cb, bo); }
            ibDirty = true;
            i += 3;
        } else if op == OP_SCISSOR {
            if !compute {
                let r = clampRect(wordRect(words, i), w, h);
                var x = VkRect2D { x: i32.wrap(r.x), y: i32.wrap(r.y), width: u32.wrap(r.w), height: u32.wrap(r.h) };
                v[0].cmdSetScissor(cb, 0, 1, mem.addr(x));
            }
            i += 5;
        } else if op == OP_VIEWPORT {
            if !compute {
                var x = VkViewport {
                    x: f32(int(i32.wrap(int(words[i + 1])))), y: f32(int(i32.wrap(int(words[i + 2])))),
                    width: f32(int(i32.wrap(int(words[i + 3])))), height: f32(int(i32.wrap(int(words[i + 4])))), minDepth: 0.0, maxDepth: 1.0,
                };
                v[0].cmdSetViewport(cb, 0, 1, mem.addr(x));
            }
            i += 5;
        } else if op == OP_BLEND_CONSTANT {
            if !compute {
                var c = wordColor(words, i);
                v[0].cmdSetBlendConstants(cb, mem.cast<f32>(mem.addr(c)));
            }
            i += 5;
        } else if op == OP_SORT_KEY {
            i += 2;
        } else {
            panic("gfx: corrupt command stream (op {op})");
        }
    }
    queryStreamEnd(query);
}

fn vkBindBuffers(*DevState s, *Vk v, *u8 cb, *BindingsObj bo) unsafe {
    let n = bo[0].nvertex;
    if n > 0 {
        var [8]u64 bufs;
        var [8]u64 offs;
        for k in 0..n {
            let b = s[0].buffers.get(bo[0].vertex[k].id);
            if mem.isNull(b) { panic("gfx: bindings use a destroyed vertex buffer"); }
            let vb = mem.cast<VkBufObj>(b[0].be);
            bufs[k] = vb[0].copies[vb[0].active].buf;
            offs[k] = u64(bo[0].vertexOffsets[k]);
        }
        v[0].cmdBindVertexBuffers(cb, 0, u32.wrap(n), mem.cast<u64>(mem.addr(bufs)), mem.cast<u64>(mem.addr(offs)));
    }
}

// vkBindIndex binds the bindings' index buffer as the pipeline's index type.
fn vkBindIndex(*DevState s, *Vk v, *u8 cb, *PipelineObj po, *BindingsObj bo) unsafe {
    let b = s[0].buffers.get(bo[0].index.id);
    if mem.isNull(b) { panic("gfx: bindings use a destroyed index buffer"); }
    let ib = mem.cast<VkBufObj>(b[0].be);
    let i32 kind = po[0].desc.indexType == IndexType.U16 ? 0 : 1;      // VK_INDEX_TYPE_UINT16, UINT32
    v[0].cmdBindIndexBuffer(cb, ib[0].copies[ib[0].active].buf, u64(bo[0].indexOffset), kind);
}

fn vkCommit(*DevState s) unsafe {
    let v = vkState(s);
    if !v[0].open { return; }
    let f = v[0].slot;
    let cb = v[0].cmd[f];
    let present = v[0].acquired && v[0].swapUsed;
    let idx = int(v[0].imageIndex);
    let copy = v[0].copyPresent;
    if copy {
        if present { vkCopyRecord(v, cb, idx); }
    } else if v[0].acquired && !v[0].swapUsed {
        // acquired but never drawn: present it cleared
        vkImageBarrier(v, cb, v[0].images[idx], 1, LAYOUT_UNDEFINED, LAYOUT_PRESENT, 0, 0, STAGE_COLOR_OUTPUT, STAGE_COLOR_OUTPUT);
    } else if present {
        vkImageBarrier(v, cb, v[0].images[idx], 1, LAYOUT_COLOR, LAYOUT_PRESENT, ACCESS_COLOR_WRITE, 0, STAGE_COLOR_OUTPUT, STAGE_COLOR_OUTPUT);
    }
    if v[0].queryPool != 0 {
        v[0].cmdWriteTimestamp(cb, STAGE_BOTTOM, v[0].queryPool, u32.wrap(f * VK_STAMPS + 1));
        v[0].timed[f] = true;
    }
    s[0].gpuMs = v[0].gpuMs;
    v[0].endCommandBuffer(cb);
    var u32 stage = STAGE_COLOR_OUTPUT;
    var cbs = cb;
    let acquired = v[0].acquired && !copy;    // a copied frame waits on no swapchain image
    var si = VkSubmitInfo {
        sType: 4, next: mem.null<u8>(), waitCount: acquired ? 1 : 0, waitSemaphores: mem.addr(v[0].acquiredSem[f]), waitStages: mem.addr(stage),
        commandBufferCount: 1, commandBuffers: mem.addr(cbs), signalCount: acquired ? 1 : 0, signalSemaphores: mem.addr(v[0].renderDone[idx]),
    };
    let sent = v[0].queueSubmit(v[0].queue, 1, mem.addr(si), v[0].fences[f]);
    if sent == VK_ERROR_DEVICE_LOST { vkLost(v, sent); }
    v[0].submitted[f] = true;
    v[0].open = false;
    v[0].submits += 1;
    v[0].slotSerial[f] = v[0].submits;
    if copy && v[0].acquired {
        if present { vkCopyShow(s, v, idx); }
        v[0].acquired = false;
        v[0].swapUsed = false;
    }
    if acquired {
        var sc = v[0].swapchain;
        var u32 ii = v[0].imageIndex;
        var pi = VkPresentInfo {
            sType: 1000001001, next: mem.null<u8>(), waitCount: 1, waitSemaphores: mem.addr(v[0].renderDone[idx]),
            swapchainCount: 1, swapchains: mem.addr(sc), imageIndices: mem.addr(ii), results: mem.null<i32>(),
        };
        let r = v[0].queuePresent(v[0].queue, mem.addr(pi));
        if r == VK_ERROR_OUT_OF_DATE || r == VK_SUBOPTIMAL { s[0].resized = true; }
        v[0].acquired = false;
        v[0].swapUsed = false;
    }
    v[0].slot = (f + 1) % VK_FRAMES;
}

// ---------------------------------------------------------------- close

fn vkClose(*DevState s) unsafe {
    let v = vkState(s);
    if mem.isNull(mem.cast<u8>(v)) { return; }
    // what the program did not destroy
    vkDropAll(s);
    vkDestroy(v);
}

// vkDropAll dooms every live object (close() frees them with the rest).
fn vkDropAll(*DevState s) unsafe {
    for i in 0..s[0].bindings.used {
        let id = s[0].bindings.idAt(i);
        if id != 0 { vkDropBindings(s, s[0].bindings.get(id)); }
    }
    for i in 0..s[0].pipelines.used {
        let id = s[0].pipelines.idAt(i);
        if id != 0 { vkDropPipeline(s, s[0].pipelines.get(id)); }
    }
    for i in 0..s[0].shaders.used {
        let id = s[0].shaders.idAt(i);
        if id != 0 { vkDropShader(s, s[0].shaders.get(id)); }
    }
    for i in 0..s[0].samplers.used {
        let id = s[0].samplers.idAt(i);
        if id != 0 { vkDropSampler(s, s[0].samplers.get(id)); }
    }
    for i in 0..s[0].images.used {
        let id = s[0].images.idAt(i);
        if id != 0 { vkDropImage(s, s[0].images.get(id)); }
    }
    for i in 0..s[0].buffers.used {
        let id = s[0].buffers.idAt(i);
        if id != 0 { vkDropBuffer(s, s[0].buffers.get(id)); }
    }
}

fn vkDestroy(*Vk v) unsafe {
    let none = mem.null<u8>();
    let dev = v[0].device;
    if !mem.isNull(dev) && !fnOk(v[0].cmdCopyImageToBuffer) {
        // the device's table is incomplete: only destroy it
        if fnOk(v[0].destroyDevice) { v[0].destroyDevice(dev, none); }
    } else if !mem.isNull(dev) {
        if v[0].open {
            v[0].endCommandBuffer(v[0].cmd[v[0].slot]);
        }
        v[0].deviceWaitIdle(dev);
        vkKillSlot(v, 0);
        vkKillSlot(v, 1);
        vkDropImages(v);
        for i in 0..4 {
            if v[0].spare[i].buf != 0 {
                v[0].destroyBuffer(dev, v[0].spare[i].buf, none);
                v[0].freeMemory(dev, v[0].spare[i].mem, none);
            }
        }
        for f in 0..VK_FRAMES {
            if v[0].staging[f].buf != 0 {
                v[0].destroyBuffer(dev, v[0].staging[f].buf, none);
                v[0].freeMemory(dev, v[0].staging[f].mem, none);
            }
        }
        if v[0].ring.buf != 0 {
            v[0].destroyBuffer(dev, v[0].ring.buf, none);
            v[0].freeMemory(dev, v[0].ring.mem, none);
        }
        for p in v[0].setPools { v[0].destroyDescriptorPool(dev, p, none); }
        for b in v[0].blocks {
            v[0].freeMemory(dev, b[0].mem, none);
            mem.drop(b, 0);
            free(mem.cast<u8>(b));
        }
        ref v[0].blocks.clear();
        if v[0].emptySetLayout != 0 { v[0].destroySetLayout(dev, v[0].emptySetLayout, none); }
        var i = 0;
        while i < VK_FRAMES {
            if v[0].acquiredSem[i] != 0 { v[0].destroySemaphore(dev, v[0].acquiredSem[i], none); }
            if v[0].fences[i] != 0 { v[0].destroyFence(dev, v[0].fences[i], none); }
            i += 1;
        }
        for f in 0..VK_FRAMES {
            if v[0].pools[f] != 0 { v[0].destroyCommandPool(dev, v[0].pools[f], none); }
        }
        for f in 0..VK_FRAMES {
            let l = mem.offset(mem.cast<List<VkSecondary>>(mem.addr(v[0].secondaries)), f);
            for x in l[0] { v[0].destroyCommandPool(dev, x.pool, none); }
        }
        if v[0].queryPool != 0 { v[0].destroyQueryPool(dev, v[0].queryPool, none); }
        if v[0].occPool != 0 { v[0].destroyQueryPool(dev, v[0].occPool, none); }
        if vkMarking(v) {
            free(mem.cast<u8>(v[0].markInfo));
            v[0].destroyBuffer(dev, v[0].marks.buf, none);
            v[0].freeMemory(dev, v[0].marks.mem, none);
        }
        if v[0].pipelineCache != 0 {
            vkSavePipelineCache(v);
            v[0].destroyPipelineCache(dev, v[0].pipelineCache, none);
            v[0].pipelineCache = 0;
        }
        if v[0].swapchain != 0 { v[0].destroySwapchain(dev, v[0].swapchain, none); }
        v[0].destroyDevice(dev, none);
    }
    if !mem.isNull(v[0].instance) {
        if v[0].surface != 0 && fnOk(v[0].destroySurface) { v[0].destroySurface(v[0].instance, v[0].surface, none); }
        if fnOk(v[0].destroyInstance) { v[0].destroyInstance(v[0].instance, none); }
    }
    if !mem.isNull(v[0].compute) { free(v[0].compute); }
    // the loader stays loaded: drivers may keep threads running
    mem.drop(mem.cast<List<VkDoomed>>(mem.addr(v[0].doomed)), 0);
    mem.drop(mem.cast<List<VkDoomed>>(mem.addr(v[0].doomed)), 1);
    mem.drop(mem.cast<List<VkSecondary>>(mem.addr(v[0].secondaries)), 0);
    mem.drop(mem.cast<List<VkSecondary>>(mem.addr(v[0].secondaries)), 1);
    for l in v[0].layouts {
        mem.drop(l, 0);
        free(mem.cast<u8>(l));
    }
    mem.drop(mem.addr(v[0].setPools), 0);
    mem.drop(mem.addr(v[0].layouts), 0);
    mem.drop(mem.addr(v[0].blocks), 0);
    mem.drop(mem.addr(v[0].pipelineCachePath), 0);
    for f in 0..VK_FRAMES { queryFree(vkOcc(v, f)); }
    free(mem.cast<u8>(v));
}

// ---------------------------------------------------------------- pipeline cache

// vkPipelineCacheDir is where compiled Vulkan pipelines are kept between runs:
// BISMUTH_SHADER_CACHE, else %LOCALAPPDATA%\bismuth\shader-cache on Windows
// or $XDG_CACHE_HOME/bismuth/shader-cache ($HOME/.cache/bismuth/shader-cache)
// on Unix; "" when disabled (BISMUTH_SHADER_CACHE=off) or unavailable.
fn vkPipelineCacheDir() : str {
    let env = os.env("BISMUTH_SHADER_CACHE") ?? "";
    if env == "off" { return ""; }
    var dir = env;
    if dir == "" {
        if os.IS_WINDOWS {
            let base = os.env("LOCALAPPDATA") ?? "";
            if base == "" { return ""; }
            dir = "{base}\\bismuth\\shader-cache";
        } else {
            let xdg = os.env("XDG_CACHE_HOME") ?? "";
            if xdg != "" {
                dir = "{xdg}/bismuth/shader-cache";
            } else {
                let home = os.env("HOME") ?? "";
                if home == "" { return ""; }
                dir = "{home}/.cache/bismuth/shader-cache";
            }
        }
    }
    if !fs.exists(dir) { match fs.makeDirAll(dir) { Ok(_) => {}, Err(_) => {} } }
    fs.exists(dir) ? dir : ""
}

fn vkHexBytes(*u8 p, int n) : str unsafe {
    let digits = "0123456789abcdef";
    var b = StrBuf.new();
    for i in 0..n {
        let x = int(p[i]);
        ref b.writeByte(digits.byteAt((x >> 4) & 15));
        ref b.writeByte(digits.byteAt(x & 15));
    }
    ref b.take()
}

// vkPipelineCachePath keys the cache file on vendorID, deviceID, driverVersion
// and pipelineCacheUUID from VkPhysicalDeviceProperties.
fn vkPipelineCachePath(*u8 props) : str unsafe {
    let dir = vkPipelineCacheDir();
    if dir == "" { return ""; }
    let driver = mem.cast<u32>(props)[1];
    let vendor = mem.cast<u32>(props)[2];
    let devId = mem.cast<u32>(props)[3];
    let uuid = vkHexBytes(mem.offset(props, 276), 16);
    let sep = os.IS_WINDOWS ? "\\" : "/";
    "{dir}{sep}vk-{vendor:hex}-{devId:hex}-{driver:hex}-{uuid}.vkcache"
}

fn vkOpenPipelineCache(*Vk v, *u8 props) unsafe {
    let none = mem.null<u8>();
    let path = vkPipelineCachePath(props);
    v[0].pipelineCachePath = path;
    if path != "" {
        match fs.read(path) {
            Ok(data) => {
                if data.len() > 0 {
                    var ci = VkPipelineCacheCreateInfo {
                        sType: 17, next: none, flags: 0, initialDataSize: u64(data.len()), initialData: data.asSlice().data(),
                    };
                    var u64 pc = 0;
                    if v[0].createPipelineCache(v[0].device, mem.addr(ci), none, mem.addr(pc)) == 0 {
                        v[0].pipelineCache = pc;
                        return;
                    }
                }
            },
            Err(_) => {},
        }
    }
    var ci = VkPipelineCacheCreateInfo { sType: 17, next: none, flags: 0, initialDataSize: 0, initialData: none };
    var u64 pc = 0;
    if v[0].createPipelineCache(v[0].device, mem.addr(ci), none, mem.addr(pc)) == 0 {
        v[0].pipelineCache = pc;
    }
}

// vkSavePipelineCache writes the driver's pipeline cache atomically to disk.
// Failing is only a miss on the next run.
fn vkSavePipelineCache(*Vk v) unsafe {
    if !v[0].pipelineCacheDirty || v[0].pipelineCachePath == "" || v[0].pipelineCache == 0 { return; }
    var u64 n = 0;
    if v[0].getPipelineCacheData(v[0].device, v[0].pipelineCache, mem.addr(n), mem.null<u8>()) != 0 || n == 0 { return; }
    let buf = mem.alloc<u8>(int(n));
    let r = v[0].getPipelineCacheData(v[0].device, v[0].pipelineCache, mem.addr(n), buf);
    if r != 0 || n == 0 {
        mem.free(buf);
        return;
    }
    let data = List<u8>.fromRaw(buf, int(n), int(n));
    let tmp = "{v[0].pipelineCachePath}.{os.pid()}.tmp";
    if fs.writeBytes(tmp, data).isErr() { return; }
    if fs.rename(tmp, v[0].pipelineCachePath).isErr() {
        match fs.remove(tmp) { Ok(_) => {}, Err(_) => {} }
    }
}

fn vkFilter(Filter f) : i32 { f == Filter.Linear ? 1 : 0 }

fn vkWrap(Wrap w) : i32 { match w { Repeat => 0, Mirror => 1, Clamp => 2, Border => 3 } }

fn vkLoadOp(LoadAction a) : i32 { match a { Clear => 1, Load => 0, DontCare => 2 } }

fn vkBlendFactor(BlendFactor f) : i32 {
    match f {
        Zero => 0, One => 1, SrcColor => 2, OneMinusSrcColor => 3, DstColor => 4, OneMinusDstColor => 5, SrcAlpha => 6, OneMinusSrcAlpha => 7,
        DstAlpha => 8, OneMinusDstAlpha => 9, Constant => 10, OneMinusConstant => 11, SrcAlphaSaturated => 14,
    }
}

fn vkBlendOp(BlendOp o) : i32 { match o { Add => 0, Subtract => 1, ReverseSubtract => 2, Min => 3, Max => 4 } }

fn vkCompare(Compare c) : i32 {
    match c { Never => 0, Less => 1, Equal => 2, LessEqual => 3, Greater => 4, NotEqual => 5, GreaterEqual => 6, Always => 7 }
}
