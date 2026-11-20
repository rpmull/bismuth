# std.gfx against bgfx

The benchmarks of [docs/graphics.md §4](../../docs/graphics.md#4-what-as-fast-as-bgfx-means),
run by the `bench-gfx` workflow (`.github/workflows/bench-gfx.yml`):
`gfxbench.bi` (std.gfx) and `bgfxbench.cpp` (bgfx) draw the same scenes on
the same machine, headless, into a 1280x720 RGBA8 target with a D32F depth
buffer. Lower is better for times, higher for GB/s; the last column is
std.gfx's value over bgfx's.

## Setup

| | |
|---|---|
| Machine | torus: AMD Ryzen 7 5700X (8 cores, 16 threads), AMD Radeon RX 6600 XT, driver 32.0.21045.29003, Windows 11 (build 26300) |
| std.gfx | this branch, `bic build -O 3`; Vulkan 1.3 (dynamic rendering), Direct3D 12, Direct3D 11.1 |
| bgfx | commit `3838cccd9478972295d3075520b3e753db0f0195` (July 2026), the claymore checkout's Release x64 build (VS 2022 toolset, `/O2 /MT`), single-threaded (`bgfx::renderFrame()` before `bgfx::init`), headless (`nwh = NULL`) |
| Run | `--warmup 1 --secs 5 --runs 3`: each case warms up for 1 s, then runs frames for 5 s, three times; a run's value is the median over its frames, the table's the median of the runs |
| Shaders | bgfx: 17-drawstress's own (`vs_drawstress`, `vs_drawstress_tex`); std.gfx: the built-in `colorVs`/`colorFs` and `spriteVs`/`spriteFs` |

RESULTS_TABLES

## Reading the numbers

- **Recording** (`record_*`) is the cost of the API calls that describe
  draws: std.gfx's encoders append four or five 32-bit words a draw; bgfx's
  encoders fill a draw state and sort key. **Commit** is the translation
  into the native API and the submission: std.gfx's `endPass` and
  `commit()`, bgfx's `frame()`. bgfx sorts by key there.
- **Where the wait for the GPU lands differs.** std.gfx waits for a frame
  slot in `beginPass`, outside the timed CPU sections; bgfx waits inside
  `frame()`. The frame time (`frame_ms`, the interval between frames) is
  the comparable end-to-end number.
- **bgfx's Direct3D 12 renderer** waits for the GPU at every frame in this
  build (about 90 ms a frame for 64k draws, 735 ns a draw for one-triangle
  draws); its D3D11 and Vulkan renderers do not. Those rows say more about
  that renderer than about submission cost.
- **Pipeline change every draw.** bgfx sorts draws by state within a view,
  so 100k draws alternating two states become two runs, while std.gfx
  replays draws in the order recorded and switches pipelines 100k times
  (sorting is the caller's choice, as in sokol and WebGPU). Every 10 or
  100 draws, std.gfx is ahead again.
- **Resource churn** includes the frame that creates and destroys the
  objects: bgfx creates them in `frame()`. std.gfx places small buffers
  and images in 64 MB blocks of device memory (Vulkan) or 64 MB heaps
  (D3D12); D3D11 leaves that to the driver.
- **Uploads**: 64 dynamic buffers of 1 MB each updated every frame.
  std.gfx writes straight into persistently mapped memory; bgfx copies into
  its own memory (`bgfx::copy`) and uploads in `frame()`.

## Not measured

- GPU time (timestamp queries): the GPU work is the same for both, and
  these scenes are CPU-bound by design.
- d6, razer and the macbook: bgfx is built only on torus, d6 and the
  macbook were offline, and the macOS runner is down (#26). The Linux
  numbers above are std.gfx alone, on the Linux runner the job landed on.
- lavapipe (the cloud container's software Vulkan) measures CPU cost only,
  and crashes beyond 65,536 pipeline or vertex buffer switches in one
  render pass (Mesa 26.0.8); `--draws 60000` keeps `submit` under that.

## Running it

```bash
bic build -O 3 -o gfxbench bench/gfx/gfxbench.bi
./gfxbench --backend vulkan                    # drawstress submit threads frame churn
bench\gfx\build-bgfxbench.bat C:\path\to\bgfx  # Windows, with bgfx's Release libraries built
bench\gfx\bgfxbench.exe --backend d3d12
python3 bench/gfx/results.py out.tsv           # the tables above
```

Or dispatch the `bench-gfx` workflow by hand, which does all of it on the
Windows runner and leaves the TSV in its artifact.
