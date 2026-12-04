// The Vulkan side of compute.bi: the features compute stages use, read
// with vkGetPhysicalDeviceFeatures2 and Properties2 and turned on at
// vkCreateDevice where the device has them (Vulkan 1.1, 1.2 and 1.3
// features, VK_KHR_cooperative_matrix), and what computeFeatures()
// reports from them.

const VK_FEATURE_SHADER_INT16 = 41;

// VkFeat is one of the feature or property structs of a pNext chain:
// its sType and next, then room for its members.
struct VkFeat {
    i32 sType;
    *u8 next;
    [64]u32 b;
}

// VkCompute is a device's compute features: the structs it was queried
// and created with, and its cooperative matrix shapes.
struct VkCompute {
    VkFeat f11;             // VkPhysicalDeviceVulkan11Features
    VkFeat f12;             // ...12Features
    VkFeat f13;             // ...13Features (a Vulkan 1.3 device)
    VkFeat fcm;             // VkPhysicalDeviceCooperativeMatrixFeaturesKHR
    VkFeat p11;             // VkPhysicalDeviceVulkan11Properties
    VkFeat p13;             // ...13Properties
    bool v13;
    bool coopExt;           // VK_KHR_cooperative_matrix is enabled
    u32 int16;
    u32 sharedBytes;        // limits.maxComputeSharedMemorySize
    u32 invocations;        // limits.maxComputeWorkGroupInvocations
    int nshapes;
    [448]u32 shapes;        // 32 VkCooperativeMatrixPropertiesKHR, 14 words each
}

// VkRequiredSubgroupSize is VkPipelineShaderStageRequiredSubgroupSizeCreateInfo.
struct VkRequiredSubgroupSize {
    i32 sType;
    *u8 next;
    u32 size;
}

// VkProps2 is VkPhysicalDeviceProperties2.
struct VkProps2 {
    i32 sType;
    *u8 next;
    [1024]u8 props;
}

// vkComputeInit reads the physical device's compute features (props is
// its VkPhysicalDeviceProperties) and sets the core ones to enable.
fn vkComputeInit(*Vk v, *u8 props) : *VkCompute unsafe {
    let c = mem.cast<VkCompute>(calloc(1, sizeof(VkCompute)));
    let pd = v[0].physical;
    c[0].v13 = v[0].apiVersion >= VK_API_1_3;
    c[0].sharedBytes = mem.cast<u32>(mem.offset(props, 512))[0];
    c[0].invocations = mem.cast<u32>(mem.offset(props, 528))[0];
    c[0].int16 = v[0].features[VK_FEATURE_SHADER_INT16];
    var miss = "";
    let extern c fn(*u8, *u8) getFeatures2 = vkInst(v, v[0].instance, "vkGetPhysicalDeviceFeatures2", ref miss);
    let extern c fn(*u8, *u8) getProps2 = vkInst(v, v[0].instance, "vkGetPhysicalDeviceProperties2", ref miss);
    if miss != "" { return c; }
    c[0].coopExt = vkHasExt(v, pd, "VK_KHR_cooperative_matrix");
    // features
    var VkFeat f2;
    f2.sType = 1000059000;
    f2.next = mem.cast<u8>(mem.addr(c[0].f11));
    c[0].f11.sType = 49;
    c[0].f11.next = mem.cast<u8>(mem.addr(c[0].f12));
    c[0].f12.sType = 51;
    c[0].f13.sType = 53;
    c[0].fcm.sType = 1000506000;
    var last = mem.addr(c[0].f12);
    if c[0].v13 {
        last[0].next = mem.cast<u8>(mem.addr(c[0].f13));
        last = mem.addr(c[0].f13);
    }
    if c[0].coopExt { last[0].next = mem.cast<u8>(mem.addr(c[0].fcm)); }
    getFeatures2(pd, mem.cast<u8>(mem.addr(f2)));
    // the device's core features: shaderInt16 too
    v[0].features[VK_FEATURE_SHADER_INT16] = f2.b[VK_FEATURE_SHADER_INT16];
    c[0].int16 = v[0].features[VK_FEATURE_SHADER_INT16];
    if c[0].fcm.b[0] == 0 { c[0].coopExt = false; }
    // properties: subgroups, sizes, dot products
    var VkProps2 p2;
    p2.sType = 1000059001;
    p2.next = mem.cast<u8>(mem.addr(c[0].p11));
    c[0].p11.sType = 50;
    c[0].p13.sType = 54;
    if c[0].v13 { c[0].p11.next = mem.cast<u8>(mem.addr(c[0].p13)); }
    getProps2(pd, mem.cast<u8>(mem.addr(p2)));
    // cooperative matrix shapes
    if c[0].coopExt {
        let extern c fn(*u8, *u32, *u8) : i32 shapes = vkInst(v, v[0].instance, "vkGetPhysicalDeviceCooperativeMatrixPropertiesKHR", ref miss);
        if miss == "" {
            var u32 n = 0;
            shapes(pd, mem.addr(n), mem.null<u8>());
            if n > 32 { n = 32; }
            for i in 0..int(n) { c[0].shapes[i * 14] = 1000506001; }
            shapes(pd, mem.addr(n), mem.cast<u8>(mem.addr(c[0].shapes)));
            c[0].nshapes = int(n);
        }
    }
    c
}

// The members turned on at vkCreateDevice, where the device has them.
const VK11_STORAGE16 = 0;
const VK12_STORAGE8 = 2;
const VK12_FLOAT16 = 7;
const VK12_INT8 = 8;
const VK12_SUBGROUP_EXTENDED = 34;
const VK13_SIZE_CONTROL = 7;
const VK13_FULL_SUBGROUPS = 8;
const VK13_DYNAMIC_RENDERING = 12;
const VK13_INT_DOT = 13;

// vkComputeChain is the pNext chain for vkCreateDevice: the compute
// features the device has, and dynamic rendering (dyn, its
// VkPhysicalDeviceDynamicRenderingFeatures, unless the Vulkan 1.3 struct
// carries it). The structs keep only what std.gfx turns on.
fn vkComputeChain(*VkCompute c, *u8 dyn) : *u8 unsafe {
    let keep11 = c[0].f11.b[VK11_STORAGE16];
    let f12 = c[0].f12.b;
    let f13 = c[0].f13.b;
    c[0].f11.b = [0; 64];
    c[0].f12.b = [0; 64];
    c[0].f13.b = [0; 64];
    c[0].f11.b[VK11_STORAGE16] = keep11;
    for k in [VK12_STORAGE8, VK12_FLOAT16, VK12_INT8, VK12_SUBGROUP_EXTENDED] { c[0].f12.b[k] = f12[k]; }
    c[0].f11.next = mem.cast<u8>(mem.addr(c[0].f12));
    var head = mem.cast<u8>(mem.addr(c[0].f11));
    if c[0].v13 {
        for k in [VK13_SIZE_CONTROL, VK13_FULL_SUBGROUPS, VK13_INT_DOT] { c[0].f13.b[k] = f13[k]; }
        c[0].f13.b[VK13_DYNAMIC_RENDERING] = 1;
        c[0].f12.next = mem.cast<u8>(mem.addr(c[0].f13));
        c[0].f13.next = c[0].coopExt ? mem.cast<u8>(mem.addr(c[0].fcm)) : mem.null<u8>();
    } else {
        // dynamic rendering through its extension struct, ahead of the rest
        c[0].f12.next = c[0].coopExt ? mem.cast<u8>(mem.addr(c[0].fcm)) : mem.null<u8>();
        mem.cast<VkFeat>(dyn)[0].next = head;
        head = dyn;
    }
    if c[0].coopExt {
        c[0].fcm.b = [0; 64];
        c[0].fcm.b[0] = 1;
        c[0].fcm.next = mem.null<u8>();
    }
    head
}

// vkIntDot says whether the device has SPV_KHR_integer_dot_product (else
// a stage's spirvPlain is what it gets).
fn vkIntDot(*Vk v) : bool unsafe {
    let c = mem.cast<VkCompute>(v[0].compute);
    !mem.isNull(c) && c[0].v13 && c[0].f13.b[VK13_INT_DOT] != 0
}

// vkSubgroupFlags is the stage create flags and required size of a
// compute stage that asks for subgroups of n invocations (workgroups of
// groupX across): REQUIRE_FULL_SUBGROUPS where its width allows.
fn vkSubgroupFlags(*Vk v, int n, int groupX) : u32 unsafe {
    let c = mem.cast<VkCompute>(v[0].compute);
    if mem.isNull(c) || n <= 0 || c[0].f13.b[VK13_FULL_SUBGROUPS] == 0 || groupX % n != 0 { return 0; }
    2
}

fn vkScalar(u32 t) : ShaderScalar? {
    match int(t) {
        0 => ShaderScalar.F16,
        1 => ShaderScalar.F32,
        3 => ShaderScalar.I8,
        4 => ShaderScalar.I16,
        5 => ShaderScalar.I32,
        7 => ShaderScalar.U8,
        8 => ShaderScalar.U16,
        9 => ShaderScalar.U32,
        _ => null,
    }
}

fn vkComputeFeatures(*DevState s) : ComputeFeatures unsafe {
    let v = vkState(s);
    let c = mem.cast<VkCompute>(v[0].compute);
    if mem.isNull(c) { return ComputeFeatures {}; }
    let ops = c[0].p11.b[14];           // subgroupSupportedOperations
    let compute = (c[0].p11.b[13] & 32) != 0;  // subgroupSupportedStages has compute
    var f = ComputeFeatures {
        float16: c[0].f12.b[VK12_FLOAT16] != 0, int8: c[0].f12.b[VK12_INT8] != 0, int16: c[0].int16 != 0,
        storage8: c[0].f12.b[VK12_STORAGE8] != 0, storage16: c[0].f11.b[VK11_STORAGE16] != 0,
        subgroupSize: compute ? int(c[0].p11.b[12]) : 0,
        subgroupVote: compute && (ops & 2) != 0, subgroupArithmetic: compute && (ops & 4) != 0,
        subgroupBallot: compute && (ops & 8) != 0, subgroupShuffle: compute && (ops & 16) != 0,
        subgroupExtendedTypes: compute && c[0].f12.b[VK12_SUBGROUP_EXTENDED] != 0,
        intDot: vkIntDot(v), coopMatrix: c[0].coopExt,
        maxWorkgroupBytes: int(c[0].sharedBytes), maxWorkgroupInvocations: int(c[0].invocations),
    };
    f.minSubgroupSize = f.subgroupSize;
    f.maxSubgroupSize = f.subgroupSize;
    if c[0].v13 {
        f.intDotAccelerated = f.intDot && c[0].p13.b[14] != 0;      // integerDotProduct4x8BitPackedSignedAccelerated
        if c[0].f13.b[VK13_SIZE_CONTROL] != 0 && (c[0].p13.b[3] & 32) != 0 {
            f.subgroupSizeControl = true;
            f.minSubgroupSize = int(c[0].p13.b[0]);
            f.maxSubgroupSize = int(c[0].p13.b[1]);
        }
    }
    for i in 0..c[0].nshapes {
        let w = c[0].shapes;
        let o = i * 14 + 4;
        // MSize, NSize, KSize, AType, BType, CType, ResultType, saturatingAccumulation, scope (3: subgroup)
        if w[o + 8] != 3 || w[o + 7] != 0 || w[o + 5] != w[o + 6] { continue; }
        let a = vkScalar(w[o + 3]);
        let b = vkScalar(w[o + 4]);
        let cc = vkScalar(w[o + 5]);
        if a != null && b != null && cc != null {
            ref f.coopShapes.push(CoopShape { m: int(w[o]), n: int(w[o + 1]), k: int(w[o + 2]), a: a, b: b, c: cc });
        }
    }
    f
}
