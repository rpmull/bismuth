// What a device's compute stages can use beyond what every backend has:
// 8- and 16-bit types, subgroup operations, packed int8 dot products,
// cooperative matrices and workgroup memory (docs/shaders.md §2). A
// program reads dev.computeFeatures() to pick a kernel; computePipeline
// refuses a stage that needs what the device lacks, saying what.

// ComputeFeatures is what a device runs in compute stages.
struct ComputeFeatures {
    bool float16 = false;             // f16 values (shaderFloat16)
    bool int8 = false;                // i8 and u8 values (shaderInt8)
    bool int16 = false;               // i16 and u16 values (shaderInt16)
    bool storage8 = false;            // 8-bit values in storage buffers (storageBuffer8BitAccess)
    bool storage16 = false;           // 16-bit values in storage buffers (storageBuffer16BitAccess)
    int subgroupSize = 0;             // a compute stage's subgroups when it asks for none; 0: no subgroup operations
    int minSubgroupSize = 0;          // the sizes @compute(.., subgroupSize: n) can ask for, with subgroupSizeControl
    int maxSubgroupSize = 0;
    bool subgroupSizeControl = false;
    bool subgroupVote = false;        // subgroupAll, subgroupAny
    bool subgroupArithmetic = false;  // subgroupAdd, Min, Max, And, Or, Xor and the scans
    bool subgroupBallot = false;      // subgroupBallot, BallotCount, Broadcast (a constant lane), BroadcastFirst
    bool subgroupShuffle = false;     // subgroupShuffle, ShuffleXor, Broadcast (any lane)
    bool subgroupExtendedTypes = false;   // subgroup operations on f16 and 8- and 16-bit integers
    bool intDot = false;              // dot4I8Packed and the rest are the device's dot product instructions (else plain integer code)
    bool intDotAccelerated = false;   // and the signed 4x8-bit one is fast (one instruction)
    bool coopMatrix = false;          // cooperative matrices (VK_KHR_cooperative_matrix)
    List<CoopShape> coopShapes = [];  // the multiplies it runs
    int maxWorkgroupBytes = 0;        // @workgroup memory a stage may have
    int maxWorkgroupInvocations = 0;
}

// CoopShape is a cooperative matrix multiply a device runs: an m x k
// matrix of a times a k x n one of b, plus an m x n accumulator of c.
struct CoopShape {
    int m;
    int n;
    int k;
    ShaderScalar a;
    ShaderScalar b;
    ShaderScalar c;
}

impl ComputeFeatures {
    // runs says whether the device multiplies that shape.
    fn runs(view self, view ShaderCoopShape s) : bool {
        for c in self.coopShapes {
            if c.m == int(s.m) && c.n == int(s.n) && c.k == int(s.k) && c.a == s.a && c.b == s.b && c.c == s.c { return true; }
        }
        false
    }
}

impl Device {
    // computeFeatures is what this device runs in compute stages.
    fn computeFeatures(view self) : ComputeFeatures unsafe { computeFeaturesOf(self.p) }
}

fn computeFeaturesOf(*DevState s) : ComputeFeatures unsafe {
    match s[0].backend {
        Vulkan => vkComputeFeatures(s),
        // MSL has 8- and 16-bit types and SIMD-group functions; not cooperative matrices
        Metal => ComputeFeatures {
            float16: true, int8: true, int16: true, storage8: true, storage16: true, subgroupSize: 32, minSubgroupSize: 32,
            maxSubgroupSize: 32, subgroupVote: true, subgroupArithmetic: true, subgroupBallot: true, subgroupShuffle: true,
            subgroupExtendedTypes: true, maxWorkgroupBytes: 32768, maxWorkgroupInvocations: 1024,
        },
        WebGPU => sysComputeFeatures(s) ?? ComputeFeatures { maxWorkgroupBytes: 16384, maxWorkgroupInvocations: 256 },
        // shader model 5.0: groupshared memory and barriers only
        _ => ComputeFeatures { maxWorkgroupBytes: 32768, maxWorkgroupInvocations: 1024 },
    }
}

// checkCompute refuses a compute stage the device can't run, saying what it lacks.
fn checkCompute(*DevState s, view ShaderCode code) : void ! GfxError unsafe {
    let f = computeFeaturesOf(s);
    let name = code.name;
    let api = "{s[0].backend}";
    var lacks = List<str>();
    if code.needs(ShaderFeature.Float16) && !f.float16 { ref lacks.push("f16 values"); }
    if code.needs(ShaderFeature.Int8) && !f.int8 { ref lacks.push("8-bit integers"); }
    if code.needs(ShaderFeature.Int16) && !f.int16 { ref lacks.push("16-bit integers"); }
    if code.needs(ShaderFeature.Storage8) && !f.storage8 { ref lacks.push("8-bit values in storage buffers"); }
    if code.needs(ShaderFeature.Storage16) && !f.storage16 { ref lacks.push("16-bit values in storage buffers"); }
    if code.needs(ShaderFeature.Subgroup) && f.subgroupSize == 0 { ref lacks.push("subgroup operations"); }
    if code.needs(ShaderFeature.SubgroupVote) && !f.subgroupVote { ref lacks.push("subgroupAll and subgroupAny"); }
    if code.needs(ShaderFeature.SubgroupArithmetic) && !f.subgroupArithmetic { ref lacks.push("subgroup reductions and scans"); }
    if code.needs(ShaderFeature.SubgroupBallot) && !f.subgroupBallot { ref lacks.push("subgroup ballots and broadcasts"); }
    if code.needs(ShaderFeature.SubgroupShuffle) && !f.subgroupShuffle { ref lacks.push("subgroup shuffles"); }
    if code.needs(ShaderFeature.SubgroupExtendedTypes) && !f.subgroupExtendedTypes { ref lacks.push("subgroup operations on f16 and 8- and 16-bit values"); }
    if code.needs(ShaderFeature.CoopMatrix) {
        if !f.coopMatrix {
            ref lacks.push("cooperative matrices");
        } else {
            for i in 0..int(code.coopCount) {
                let c = code.coops[i];
                if !f.runs(c) { ref lacks.push("a {c.m}x{c.n}x{c.k} cooperative matrix multiply of {c.a} by {c.b} into {c.c} (it runs {coopList(f)})"); }
            }
        }
    }
    if int(code.workgroupBytes) > f.maxWorkgroupBytes {
        ref lacks.push("{code.workgroupBytes} bytes of workgroup memory (it has {f.maxWorkgroupBytes})");
    }
    let sg = int(code.subgroupSize);
    if sg > 0 && (!f.subgroupSizeControl || sg < f.minSubgroupSize || sg > f.maxSubgroupSize) && sg != f.subgroupSize {
        let sizes = f.subgroupSizeControl ? "{f.minSubgroupSize} to {f.maxSubgroupSize}" : "only {f.subgroupSize}";
        ref lacks.push("subgroups of {sg} (it has {sizes})");
    }
    if lacks.len() == 0 { return; }
    GfxError.Unavailable("compute stage {name} needs {lacks.join(", ")}, which {api} on {s[0].adapter} lacks; pick another kernel from dev.computeFeatures()")
}

fn coopList(view ComputeFeatures f) : str {
    var b = StrBuf.new();
    for i, c in f.coopShapes {
        if i > 0 { ref b.write(", "); }
        ref b.write("{c.m}x{c.n}x{c.k} {c.a}*{c.b}+{c.c}");
    }
    b.str()
}
