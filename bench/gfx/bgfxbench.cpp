// The bgfx side of docs/graphics.md §4's benchmarks: the same scenes,
// cases and output as gfxbench.bi, through bgfx. It uses the shaders of
// bgfx's own examples/17-drawstress (built into it as embedded shaders),
// runs bgfx single-threaded (bgfx::renderFrame before bgfx::init), so that
// bgfx::frame() translates and submits the frame on the calling thread as
// std.gfx's commit() does, and draws with no window into a 1280x720 RGBA8
// frame buffer with a D32F depth buffer.
//
// Build (from a bgfx checkout built with its genie/VS project; see
// bench/gfx/build-bgfxbench.bat):
//   cl /O2 /EHsc /MT /std:c++20 /Zc:__cplusplus /Zc:preprocessor /I<bgfx>/include /I<bx>/include /I<bimg>/include
//      /I<bx>/include/compat/msvc /I<bgfx>/examples/17-drawstress bgfxbench.cpp
//      bgfxRelease.lib bimgRelease.lib bxRelease.lib user32.lib gdi32.lib
//
//   bgfxbench --backend d3d11|d3d12|vulkan [--quick] [--secs S] [--warmup S]
//             [--runs N] [--dim N] [--draws N] [bench...]
//
// Output: tab-separated lines, as gfxbench.bi's:
//   bgfx <backend> <bench> <case> <metric> <value> <unit>

#include <bgfx/bgfx.h>
#include <bgfx/embedded_shader.h>
#include <bx/math.h>
#include <bx/timer.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <functional>
#include <map>
#include <string>
#include <thread>
#include <vector>

#include "vs_drawstress.bin.h"
#include "fs_drawstress.bin.h"
#include "vs_drawstress_tex.bin.h"
#include "fs_drawstress_tex.bin.h"

static const bgfx::EmbeddedShader s_shaders[] = {
    BGFX_EMBEDDED_SHADER(vs_drawstress),
    BGFX_EMBEDDED_SHADER(fs_drawstress),
    BGFX_EMBEDDED_SHADER(vs_drawstress_tex),
    BGFX_EMBEDDED_SHADER(fs_drawstress_tex),
    BGFX_EMBEDDED_SHADER_END()
};

static const uint16_t W = 1280, H = 720;

struct PosColor {
    float x, y, z;
    uint32_t abgr;
};

struct PosColorTex {
    float x, y, z;
    uint32_t abgr;
    float u, v;
};

static bgfx::VertexLayout s_posColor, s_posColorTex;

static PosColor s_cube[8] = {
    {-1.0f, 1.0f, 1.0f, 0xff000000}, {1.0f, 1.0f, 1.0f, 0xff0000ff}, {-1.0f, -1.0f, 1.0f, 0xff00ff00}, {1.0f, -1.0f, 1.0f, 0xff00ffff},
    {-1.0f, 1.0f, -1.0f, 0xffff0000}, {1.0f, 1.0f, -1.0f, 0xffff00ff}, {-1.0f, -1.0f, -1.0f, 0xffffff00}, {1.0f, -1.0f, -1.0f, 0xffffffff},
};

static const uint16_t s_cubeIdx[36] = {
    0, 1, 2, 1, 3, 2, 4, 6, 5, 5, 6, 7, 0, 2, 4, 4, 2, 6, 1, 5, 3, 5, 7, 3, 0, 4, 1, 4, 5, 1, 2, 3, 6, 6, 3, 7,
};

struct Opts {
    bgfx::RendererType::Enum renderer = bgfx::RendererType::Count;
    std::string backend = "auto";
    double secs = 10.0, warmup = 2.0;
    int runs = 5, dim = 40, draws = 100000;
    std::vector<std::string> benches;
};

static Opts g;
static bgfx::FrameBufferHandle s_fb;
static const char* s_backend = "";

static double now() { return double(bx::getHPCounter()) * 1e9 / double(bx::getHPFrequency()); }

static double quantile(std::vector<double> xs, double q) {
    if (xs.empty()) return 0.0;
    std::sort(xs.begin(), xs.end());
    size_t i = size_t(q * double(xs.size() - 1) + 0.5);
    if (i >= xs.size()) i = xs.size() - 1;
    return xs[i];
}

typedef std::map<std::string, std::vector<double>> Samples;

struct Result {
    const char* metric;
    const char* unit;
    bool p99;
};

// gpu adds the GPU time of the last frame bgfx measured, where it has
// timestamps (gfxbench.bi's gpu_ms).
static void gpu(Samples& s) {
    const bgfx::Stats* st = bgfx::getStats();
    if (st->gpuTimerFreq > 0 && st->gpuTimeEnd > st->gpuTimeBegin) {
        s["gpu_ms"].push_back(double(st->gpuTimeEnd - st->gpuTimeBegin) * 1000.0 / double(st->gpuTimerFreq));
    }
}

// run: as Bench.run in gfxbench.bi
static void run(const char* bench, const std::string& label, std::vector<Result> results, std::function<void(Samples&)> frame) {
    std::vector<Samples> perRun;
    for (int r = 0; r < g.runs; r++) {
        Samples warm;
        double w0 = now();
        while (now() - w0 < g.warmup * 1e9) frame(warm);
        Samples s;
        double t0 = now();
        int frames = 0;
        while (now() - t0 < g.secs * 1e9 || frames < 3) {
            frame(s);
            frames++;
        }
        perRun.push_back(s);
    }
    for (auto& res : results) {
        std::vector<double> meds, p99s;
        for (auto& s : perRun) {
            auto it = s.find(res.metric);
            if (it == s.end()) continue;
            meds.push_back(quantile(it->second, 0.5));
            p99s.push_back(quantile(it->second, 0.99));
        }
        if (meds.empty()) continue;     // gpu_ms without timestamps
        printf("bgfx\t%s\t%s\t%s\t%s\t%.4f\t%s\n", s_backend, bench, label.c_str(), res.metric, quantile(meds, 0.5), res.unit);
        if (res.p99) printf("bgfx\t%s\t%s\t%s\t%s_p99\t%.4f\t%s\n", s_backend, bench, label.c_str(), res.metric, quantile(p99s, 0.5), res.unit);
        fflush(stdout);
    }
}

static bgfx::ProgramHandle program(const char* vs, const char* fs) {
    bgfx::RendererType::Enum t = bgfx::getRendererType();
    return bgfx::createProgram(bgfx::createEmbeddedShader(s_shaders, t, vs), bgfx::createEmbeddedShader(s_shaders, t, fs), true);
}

static void viewSetup() {
    float view[16], proj[16];
    const bx::Vec3 at = {0.0f, 0.0f, 0.0f};
    const bx::Vec3 eye = {0.0f, 0.0f, -35.0f};
    bx::mtxLookAt(view, eye, at);
    bx::mtxProj(proj, 60.0f, float(W) / float(H), 0.1f, 100.0f, bgfx::getCaps()->homogeneousDepth);
    bgfx::setViewFrameBuffer(0, s_fb);
    bgfx::setViewRect(0, 0, 0, W, H);
    bgfx::setViewClear(0, BGFX_CLEAR_COLOR | BGFX_CLEAR_DEPTH, 0x1a1a1fff, 1.0f, 0);
    bgfx::setViewTransform(0, view, proj);
}

// cubes: as gfxbench.bi's, drawstress's per-cube work
static void cubes(bgfx::Encoder* enc, bgfx::ProgramHandle prog, bgfx::VertexBufferHandle vb, bgfx::IndexBufferHandle ib,
                  int dim, int x0, int nx, float t) {
    const float step = 0.6f;
    const float half = step * float(dim) * 0.5f;
    for (int x = x0; x < x0 + nx; x++)
        for (int y = 0; y < dim; y++)
            for (int z = 0; z < dim; z++) {
                float mtx[16];
                bx::mtxRotateXY(mtx, t + float(x) * 0.21f, t + float(y) * 0.37f);
                float s = 0.25f;
                for (int i = 0; i < 12; i++) mtx[i] *= s;
                mtx[12] = -half + float(x) * step;
                mtx[13] = -half + float(y) * step;
                mtx[14] = -half + float(z) * step;
                enc->setTransform(mtx);
                enc->setVertexBuffer(0, vb);
                enc->setIndexBuffer(ib);
                enc->setState(BGFX_STATE_DEFAULT);
                enc->submit(0, prog);
            }
}

static void drawstress() {
    bgfx::ProgramHandle prog = program("vs_drawstress", "fs_drawstress");
    bgfx::VertexBufferHandle vb = bgfx::createVertexBuffer(bgfx::makeRef(s_cube, sizeof(s_cube)), s_posColor);
    bgfx::IndexBufferHandle ib = bgfx::createIndexBuffer(bgfx::makeRef(s_cubeIdx, sizeof(s_cubeIdx)));
    int dim = g.dim, draws = dim * dim * dim;
    double last = now();
    float t = 0.0f;
    run("drawstress", std::to_string(draws) + " draws",
        {{"record_ms_per_10k", "ms", false}, {"commit_ms_per_10k", "ms", false}, {"cpu_ms_per_10k", "ms", false}, {"frame_ms", "ms", false},
         {"gpu_ms", "ms", false}},
        [&](Samples& s) {
            double t0 = now();
            bgfx::Encoder* enc = bgfx::begin();
            cubes(enc, prog, vb, ib, dim, 0, dim, t);
            bgfx::end(enc);
            double t1 = now();
            bgfx::frame();
            double t2 = now();
            double per = 10000.0 / double(draws) / 1e6;
            s["record_ms_per_10k"].push_back((t1 - t0) * per);
            s["commit_ms_per_10k"].push_back((t2 - t1) * per);
            s["cpu_ms_per_10k"].push_back((t2 - t0) * per);
            s["frame_ms"].push_back((t2 - last) / 1e6);
            gpu(s);
            last = t2;
            t += 0.016f;
        });
    bgfx::destroy(vb);
    bgfx::destroy(ib);
    bgfx::destroy(prog);
}

static void submit() {
    static PosColor tri[3] = {{-1.0f, 1.0f, 0.5f, 0xffffffff}, {-0.998f, 1.0f, 0.5f, 0xffffffff}, {-1.0f, 0.996f, 0.5f, 0xffffffff}};
    bgfx::ProgramHandle prog = program("vs_drawstress", "fs_drawstress");
    bgfx::VertexBufferHandle vb1 = bgfx::createVertexBuffer(bgfx::makeRef(tri, sizeof(tri)), s_posColor);
    bgfx::VertexBufferHandle vb2 = bgfx::createVertexBuffer(bgfx::makeRef(tri, sizeof(tri)), s_posColor);
    const uint64_t st1 = BGFX_STATE_WRITE_RGB | BGFX_STATE_WRITE_A;
    const uint64_t st2 = st1 | BGFX_STATE_BLEND_ALPHA;
    int n = g.draws;
    float ident[16];
    bx::mtxIdentity(ident);
    for (const char* kind : {"none", "pipeline", "bindings"}) {
        for (int every : {1, 10, 100}) {
            if (std::string(kind) == "none" && every != 1) continue;
            std::string label = std::string(kind) == "none" ? "no state change" : std::string(kind) + " change every " + std::to_string(every);
            run("submit", label, {{"record_ns_per_draw", "ns", false}, {"commit_ns_per_draw", "ns", false}, {"gpu_ms", "ms", false}}, [&](Samples& s) {
                double t0 = now();
                bgfx::Encoder* enc = bgfx::begin();
                enc->setTransform(ident);
                enc->setVertexBuffer(0, vb1);
                enc->setState(st1);
                // BGFX_DISCARD_NONE keeps the bindings and state for the next draw
                if (std::string(kind) == "none") {
                    for (int i = 0; i < n; i++) enc->submit(0, prog, 0, BGFX_DISCARD_NONE);
                } else if (std::string(kind) == "pipeline") {
                    for (int i = 0; i < n; i++) {
                        if (i % every == 0) enc->setState((i / every) % 2 == 0 ? st1 : st2);
                        enc->submit(0, prog, 0, BGFX_DISCARD_NONE);
                    }
                } else {
                    for (int i = 0; i < n; i++) {
                        if (i % every == 0) enc->setVertexBuffer(0, (i / every) % 2 == 0 ? vb1 : vb2);
                        enc->submit(0, prog, 0, BGFX_DISCARD_NONE);
                    }
                }
                enc->discard();
                bgfx::end(enc);
                double t1 = now();
                bgfx::frame();
                double t2 = now();
                s["record_ns_per_draw"].push_back((t1 - t0) / double(n));
                s["commit_ns_per_draw"].push_back((t2 - t1) / double(n));
                gpu(s);
            });
        }
    }
    bgfx::destroy(vb1);
    bgfx::destroy(vb2);
    bgfx::destroy(prog);
}

static void threads() {
    bgfx::ProgramHandle prog = program("vs_drawstress", "fs_drawstress");
    bgfx::VertexBufferHandle vb = bgfx::createVertexBuffer(bgfx::makeRef(s_cube, sizeof(s_cube)), s_posColor);
    bgfx::IndexBufferHandle ib = bgfx::createIndexBuffer(bgfx::makeRef(s_cubeIdx, sizeof(s_cubeIdx)));
    int dim = g.dim;
    for (int nt : {1, 2, 4, 8}) {
        run("threads", std::to_string(nt) + " threads, " + std::to_string(dim * dim * dim) + " draws",
            {{"record_ms", "ms", false}, {"commit_ms", "ms", false}, {"cpu_ms", "ms", false}, {"gpu_ms", "ms", false}}, [&](Samples& s) {
                double t0 = now();
                int per = dim / nt;
                std::vector<std::thread> ts;
                for (int i = 0; i < nt; i++) {
                    ts.emplace_back([&, i]() {
                        bgfx::Encoder* enc = bgfx::begin(true);
                        int nx = i == nt - 1 ? dim - per * (nt - 1) : per;
                        cubes(enc, prog, vb, ib, dim, i * per, nx, 0.0f);
                        bgfx::end(enc);
                    });
                }
                for (auto& t : ts) t.join();
                double t1 = now();
                bgfx::frame();
                double t2 = now();
                s["record_ms"].push_back((t1 - t0) / 1e6);
                s["commit_ms"].push_back((t2 - t1) / 1e6);
                s["cpu_ms"].push_back((t2 - t0) / 1e6);
                gpu(s);
            });
    }
    bgfx::destroy(vb);
    bgfx::destroy(ib);
    bgfx::destroy(prog);
}

static void frame() {
    double last = now();
    run("frame", "clear only", {{"cpu_ms", "ms", true}, {"frame_ms", "ms", true}, {"gpu_ms", "ms", false}}, [&](Samples& s) {
        double t0 = now();
        bgfx::touch(0);
        bgfx::frame();
        double t1 = now();
        s["cpu_ms"].push_back((t1 - t0) / 1e6);
        s["frame_ms"].push_back((t1 - last) / 1e6);
        gpu(s);
        last = t1;
    });

    // 1k sprites, 20 each with 50 states: blend, cull and depth variants
    bgfx::ProgramHandle prog = program("vs_drawstress_tex", "fs_drawstress_tex");
    bgfx::UniformHandle sampler = bgfx::createUniform("s_texColor", bgfx::UniformType::Sampler);
    const uint64_t blends[4] = {0, BGFX_STATE_BLEND_ALPHA, BGFX_STATE_BLEND_FUNC(BGFX_STATE_BLEND_ONE, BGFX_STATE_BLEND_INV_SRC_ALPHA), BGFX_STATE_BLEND_ADD};
    const uint64_t culls[3] = {0, BGFX_STATE_CULL_CW, BGFX_STATE_CULL_CCW};
    const uint64_t depths[5] = {0, BGFX_STATE_DEPTH_TEST_LEQUAL, BGFX_STATE_DEPTH_TEST_LESS, BGFX_STATE_DEPTH_TEST_GREATER, BGFX_STATE_DEPTH_TEST_GEQUAL};
    uint64_t states[50];
    for (int k = 0; k < 50; k++) states[k] = BGFX_STATE_WRITE_RGB | BGFX_STATE_WRITE_A | blends[k % 4] | culls[(k / 4) % 3] | depths[(k / 12) % 5];
    static PosColorTex quad[6] = {
        {0, 0, 0, 0xffffffff, 0, 0}, {1, 0, 0, 0xffffffff, 1, 0}, {1, 1, 0, 0xffffffff, 1, 1},
        {0, 0, 0, 0xffffffff, 0, 0}, {1, 1, 0, 0xffffffff, 1, 1}, {0, 1, 0, 0xffffffff, 0, 1},
    };
    std::vector<uint8_t> texels(64 * 64 * 4);
    for (int i = 0; i < 64 * 64; i++) {
        texels[i * 4] = 200; texels[i * 4 + 1] = 120; texels[i * 4 + 2] = 40; texels[i * 4 + 3] = 255;
    }
    bgfx::VertexBufferHandle vb = bgfx::createVertexBuffer(bgfx::makeRef(quad, sizeof(quad)), s_posColorTex);
    bgfx::TextureHandle tex = bgfx::createTexture2D(64, 64, false, 1, bgfx::TextureFormat::RGBA8, 0, bgfx::copy(texels.data(), uint32_t(texels.size())));
    float t = 0.0f;
    last = now();
    run("frame", "1k sprites, 50 pipelines", {{"cpu_ms", "ms", true}, {"frame_ms", "ms", true}, {"gpu_ms", "ms", false}}, [&](Samples& s) {
        double t0 = now();
        bgfx::Encoder* enc = bgfx::begin();
        for (int i = 0; i < 1000; i++) {
            float m[16];
            bx::mtxIdentity(m);
            m[0] = 0.05f;
            m[5] = 0.08f;
            m[12] = float(i % 40) / 20.0f - 1.0f + 0.01f * std::sin(t + float(i));
            m[13] = float(i / 40) / 12.5f - 1.0f;
            enc->setTransform(m);
            enc->setVertexBuffer(0, vb);
            enc->setTexture(0, sampler, tex);
            enc->setState(states[i / 20]);
            enc->submit(0, prog);
        }
        bgfx::end(enc);
        bgfx::frame();
        double t1 = now();
        s["cpu_ms"].push_back((t1 - t0) / 1e6);
        s["frame_ms"].push_back((t1 - last) / 1e6);
        gpu(s);
        last = t1;
        t += 1.0f;
    });
    bgfx::destroy(vb);
    bgfx::destroy(tex);
    bgfx::destroy(sampler);
    bgfx::destroy(prog);
}

static void churn() {
    std::vector<uint8_t> data(4096), pixels(64 * 64 * 4), mb(1 << 20);
    for (size_t i = 0; i < data.size(); i++) data[i] = uint8_t(i);
    for (size_t i = 0; i < pixels.size(); i++) pixels[i] = uint8_t(i * 7);
    for (size_t i = 0; i < mb.size(); i++) mb[i] = uint8_t(i);
    bgfx::VertexLayout bytes;
    bytes.begin().add(bgfx::Attrib::Position, 4, bgfx::AttribType::Float).end();     // 16-byte vertices
    std::vector<bgfx::VertexBufferHandle> bufs(1000);
    std::vector<bgfx::TextureHandle> imgs(1000);
    run("churn", "1k 4 KB buffers a frame", {{"us_per_create_destroy", "us", false}}, [&](Samples& s) {
        double t0 = now();
        for (auto& b : bufs) b = bgfx::createVertexBuffer(bgfx::copy(data.data(), uint32_t(data.size())), bytes);
        for (auto& b : bufs) bgfx::destroy(b);
        bgfx::frame();
        double t1 = now();
        s["us_per_create_destroy"].push_back((t1 - t0) / 1000.0 / 1000.0);
    });
    run("churn", "1k 64x64 images a frame", {{"us_per_create_destroy", "us", false}}, [&](Samples& s) {
        double t0 = now();
        for (auto& x : imgs) x = bgfx::createTexture2D(64, 64, false, 1, bgfx::TextureFormat::RGBA8, 0, bgfx::copy(pixels.data(), uint32_t(pixels.size())));
        for (auto& x : imgs) bgfx::destroy(x);
        bgfx::frame();
        double t1 = now();
        s["us_per_create_destroy"].push_back((t1 - t0) / 1000.0 / 1000.0);
    });
    std::vector<bgfx::DynamicVertexBufferHandle> dyn(64);
    for (auto& d : dyn) d = bgfx::createDynamicVertexBuffer(uint32_t(mb.size() / 16), bytes);
    run("churn", "64 MB of dynamic updates a frame", {{"upload_gb_per_s", "GB/s", false}, {"frame_ms", "ms", false}}, [&](Samples& s) {
        double t0 = now();
        for (auto& d : dyn) bgfx::update(d, 0, bgfx::copy(mb.data(), uint32_t(mb.size())));
        double t1 = now();
        bgfx::touch(0);
        bgfx::frame();
        double t2 = now();
        s["upload_gb_per_s"].push_back(double(64 << 20) / (t1 - t0));
        s["frame_ms"].push_back((t2 - t0) / 1e6);
    });
    for (auto& d : dyn) bgfx::destroy(d);
}

int main(int argc, char** argv) {
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        std::string next = i + 1 < argc ? argv[i + 1] : "";
        if (a == "--backend") {
            g.backend = next;
            if (next == "d3d11") g.renderer = bgfx::RendererType::Direct3D11;
            else if (next == "d3d12") g.renderer = bgfx::RendererType::Direct3D12;
            else if (next == "vulkan") g.renderer = bgfx::RendererType::Vulkan;
            else if (next == "metal") g.renderer = bgfx::RendererType::Metal;
            i++;
        } else if (a == "--secs") { g.secs = atof(next.c_str()); i++; }
        else if (a == "--warmup") { g.warmup = atof(next.c_str()); i++; }
        else if (a == "--runs") { g.runs = atoi(next.c_str()); i++; }
        else if (a == "--dim") { g.dim = atoi(next.c_str()); i++; }
        else if (a == "--draws") { g.draws = atoi(next.c_str()); i++; }
        else if (a == "--quick") { g.secs = 1.0; g.warmup = 0.5; g.runs = 1; }
        else g.benches.push_back(a);
    }
    if (g.benches.empty()) g.benches = {"drawstress", "submit", "threads", "frame", "churn"};

    bgfx::renderFrame();     // no render thread: frame() renders on this one
    bgfx::Init init;
    init.type = g.renderer;
    // no window: bgfx's headless mode, whose backbuffer is 0x0; the frame
    // buffer below is the target
    init.resolution.width = 0;
    init.resolution.height = 0;
    init.resolution.reset = BGFX_RESET_NONE;
    init.platformData.nwh = nullptr;
    init.limits.maxEncoders = 9;
    if (!bgfx::init(init)) {
        fprintf(stderr, "bgfx::init failed for %s\n", g.backend.c_str());
        return 1;
    }
    switch (bgfx::getRendererType()) {
    case bgfx::RendererType::Direct3D11: s_backend = "d3d11"; break;
    case bgfx::RendererType::Direct3D12: s_backend = "d3d12"; break;
    case bgfx::RendererType::Vulkan: s_backend = "vulkan"; break;
    case bgfx::RendererType::Metal: s_backend = "metal"; break;
    default: s_backend = bgfx::getRendererName(bgfx::getRendererType()); break;
    }
    const bgfx::Caps* caps = bgfx::getCaps();
    fprintf(stderr, "bgfx %s: vendor %04x device %04x, %u encoders\n", s_backend, caps->vendorId, caps->deviceId, caps->limits.maxEncoders);
    s_posColor.begin().add(bgfx::Attrib::Position, 3, bgfx::AttribType::Float).add(bgfx::Attrib::Color0, 4, bgfx::AttribType::Uint8, true).end();
    s_posColorTex.begin().add(bgfx::Attrib::Position, 3, bgfx::AttribType::Float).add(bgfx::Attrib::Color0, 4, bgfx::AttribType::Uint8, true)
        .add(bgfx::Attrib::TexCoord0, 2, bgfx::AttribType::Float).end();
    bgfx::TextureHandle rt[2] = {
        bgfx::createTexture2D(W, H, false, 1, bgfx::TextureFormat::RGBA8, BGFX_TEXTURE_RT),
        bgfx::createTexture2D(W, H, false, 1, bgfx::TextureFormat::D32F, BGFX_TEXTURE_RT_WRITE_ONLY),
    };
    s_fb = bgfx::createFrameBuffer(2, rt, true);
    viewSetup();
    for (auto& b : g.benches) {
        if (b == "drawstress") drawstress();
        else if (b == "submit") submit();
        else if (b == "threads") threads();
        else if (b == "frame") frame();
        else if (b == "churn") churn();
        else fprintf(stderr, "unknown benchmark %s\n", b.c_str());
    }
    bgfx::destroy(s_fb);
    bgfx::shutdown();
    return 0;
}
