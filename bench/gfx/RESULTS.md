# std.gfx against bgfx

The benchmarks of [docs/graphics.md §4](../../docs/graphics.md#4-what-as-fast-as-bgfx-means),
run by the `bench-gfx` workflow (`.github/workflows/bench-gfx.yml`):
`gfxbench.bi` (std.gfx) and `bgfxbench.cpp` (bgfx) draw the same scenes on
the same machine, headless, into a 1280x720 RGBA8 target with a D32F depth
buffer. Lower is better for times, higher for GB/s; the last column is
std.gfx's value over bgfx's.

These results are from before renderer slice 3 (#63), which added sorted
passes (the submit benchmark's ", sorted" cases), translating a pass's
encoders in parallel (the threads benchmark's `commit_ms`) and GPU time
for every case (`gpu_ms`). They have not been run on torus yet (#89).

## Setup

| | |
|---|---|
| Machine | torus: AMD Ryzen 7 5700X (8 cores, 16 threads), AMD Radeon RX 6600 XT, driver 32.0.21045.29003, Windows 11 (build 26300) |
| std.gfx | this branch, `bic build -O 3`; Vulkan 1.3 (dynamic rendering), Direct3D 12, Direct3D 11.1 |
| bgfx | commit `3838cccd9478972295d3075520b3e753db0f0195` (July 2026), the claymore checkout's Release x64 build (VS 2022 toolset, `/O2 /MT`), single-threaded (`bgfx::renderFrame()` before `bgfx::init`), headless (`nwh = NULL`) |
| Run | `--warmup 1 --secs 5 --runs 3`: each case warms up for 1 s, then runs frames for 5 s, three times; a run's value is the median over its frames, the table's the median of the runs |
| Shaders | bgfx: 17-drawstress's own (`vs_drawstress`, `vs_drawstress_tex`); std.gfx: the built-in `colorVs`/`colorFs` and `spriteVs`/`spriteFs` |

## Summary

Against the targets of docs/graphics.md §4 ("within 10% of bgfx, or
better"), on torus; ratios are std.gfx over bgfx, below 1 is faster:

| Benchmark | Vulkan | D3D12 | D3D11 | Verdict |
|---|---:|---:|---:|---|
| drawstress, CPU per 10k draws (64k cubes) | 0.72 | 0.10 | 0.77 | ahead |
| drawstress, frame interval | 0.72 | 0.10 | 0.77 | ahead |
| recording a draw | 0.14 | 0.14 | 0.16 | ahead: four words appended, no state to fill |
| committing a draw, no state change | 0.33 | 0.03 | 0.42 | ahead |
| committing, pipeline change every draw | 3.09 | 0.48 | 7.44 | **behind**: bgfx sorts the two alternating states into two runs; std.gfx keeps the recorded order |
| committing, pipeline change every 10 / 100 draws | 0.58 / 0.34 | 0.08 / 0.04 | 1.05 / 0.46 | ahead, level on D3D11 every 10 |
| committing, bindings change every 1 / 10 / 100 | 0.60 / 0.38 / 0.34 | 0.10 / 0.04 / 0.03 | 0.61 / 0.46 / 0.41 | ahead |
| recording on 8 threads (64k draws) | 0.31 | 0.30 | 0.42 | ahead: 3.7x over one thread on Vulkan, bgfx 1.4x |
| clear-only frame, CPU | 0.58 | 0.28 | 0.93 | ahead |
| clear-only frame, interval | 1.39 | 0.61 | 0.93 | Vulkan behind by 12 µs (0.045 against 0.032 ms) |
| 1k sprites over 50 pipelines, CPU (median, p99) | 0.36, 0.36 | 0.29, 0.24 | 0.55, 0.53 | ahead |
| create and destroy a 4 KB buffer | 0.46 | 0.002 | 1.00 | ahead (level on D3D11, where the driver does it) |
| create and destroy a 64x64 image | 0.17 | 0.008 | 1.00 | ahead (level on D3D11) |
| 64 MB of dynamic updates (GB/s, above 1 is faster) | 3.69 | 5.90 | 1.51 | ahead |

Where std.gfx is behind: a pipeline switch on every draw, which bgfx
avoids by sorting (std.gfx records in order, as sokol and WebGPU do; a
sort-key option per pass is in the design, docs/graphics.md §2, but not built), and the
clear-only frame on Vulkan, a 12 µs difference in a frame that does
nothing. bgfx's Direct3D 12 renderer behaves as if it waited for the GPU
every frame in this build, which is why its D3D12 numbers are so far off; the
comparison that says most about submission cost is Vulkan and D3D11.

## All results

Run 380 of `bench-gfx` (20 November 2026, this branch's commit `000b6ca`); the raw TSV is [`results-2026-11-20.tsv`](results-2026-11-20.tsv).

### Vulkan, torus

| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |
|---|---|---|---:|---:|---:|
| drawstress | 64000 draws | record_ms_per_10k | 0.734 ms | 0.823 ms | 0.89 |
| drawstress | 64000 draws | commit_ms_per_10k | 0.821 ms | 1.37 ms | 0.60 |
| drawstress | 64000 draws | cpu_ms_per_10k | 1.57 ms | 2.2 ms | 0.72 |
| drawstress | 64000 draws | frame_ms | 10.1 ms | 14.1 ms | 0.72 |
| submit | no state change | record_ns_per_draw | 1.77 ns | 12.6 ns | 0.14 |
| submit | no state change | commit_ns_per_draw | 25.5 ns | 78.3 ns | 0.33 |
| submit | pipeline change every 1 | record_ns_per_draw | 3.73 ns | 13.9 ns | 0.27 |
| submit | pipeline change every 1 | commit_ns_per_draw | 260 ns | 84 ns | 3.09 |
| submit | pipeline change every 10 | record_ns_per_draw | 2.17 ns | 13.9 ns | 0.16 |
| submit | pipeline change every 10 | commit_ns_per_draw | 51.7 ns | 89.6 ns | 0.58 |
| submit | pipeline change every 100 | record_ns_per_draw | 1.99 ns | 13.1 ns | 0.15 |
| submit | pipeline change every 100 | commit_ns_per_draw | 29.1 ns | 86.1 ns | 0.34 |
| submit | bindings change every 1 | record_ns_per_draw | 3.71 ns | 14.2 ns | 0.26 |
| submit | bindings change every 1 | commit_ns_per_draw | 62 ns | 103 ns | 0.60 |
| submit | bindings change every 10 | record_ns_per_draw | 2.28 ns | 13.7 ns | 0.17 |
| submit | bindings change every 10 | commit_ns_per_draw | 31 ns | 81.2 ns | 0.38 |
| submit | bindings change every 100 | record_ns_per_draw | 2 ns | 12.8 ns | 0.16 |
| submit | bindings change every 100 | commit_ns_per_draw | 26.5 ns | 77.6 ns | 0.34 |
| threads | 1 threads, 64000 draws | record_ms | 4.62 ms | 5.61 ms | 0.82 |
| threads | 1 threads, 64000 draws | cpu_ms | 9.14 ms | 14.5 ms | 0.63 |
| threads | 2 threads, 64000 draws | record_ms | 2.91 ms | 4.94 ms | 0.59 |
| threads | 2 threads, 64000 draws | cpu_ms | 7.96 ms | 13.6 ms | 0.59 |
| threads | 4 threads, 64000 draws | record_ms | 1.65 ms | 4.15 ms | 0.40 |
| threads | 4 threads, 64000 draws | cpu_ms | 7.24 ms | 12.5 ms | 0.58 |
| threads | 8 threads, 64000 draws | record_ms | 1.25 ms | 4.07 ms | 0.31 |
| threads | 8 threads, 64000 draws | cpu_ms | 6.73 ms | 13.1 ms | 0.51 |
| frame | clear only | cpu_ms | 0.0186 ms | 0.0322 ms | 0.58 |
| frame | clear only | cpu_ms_p99 | 0.0403 ms | 0.0671 ms | 0.60 |
| frame | clear only | frame_ms | 0.0449 ms | 0.0324 ms | 1.39 |
| frame | clear only | frame_ms_p99 | 0.103 ms | 0.0676 ms | 1.52 |
| frame | 1k sprites, 50 pipelines | cpu_ms | 0.129 ms | 0.357 ms | 0.36 |
| frame | 1k sprites, 50 pipelines | cpu_ms_p99 | 0.246 ms | 0.675 ms | 0.36 |
| frame | 1k sprites, 50 pipelines | frame_ms | 0.133 ms | 0.357 ms | 0.37 |
| frame | 1k sprites, 50 pipelines | frame_ms_p99 | 0.251 ms | 0.675 ms | 0.37 |
| churn | 1k 4 KB buffers a frame | us_per_create_destroy | 0.593 us | 1.28 us | 0.46 |
| churn | 1k 64x64 images a frame | us_per_create_destroy | 3.25 us | 18.6 us | 0.17 |
| churn | 64 MB of dynamic updates a frame | upload_gb_per_s | 25.1 GB/s | 6.78 GB/s | 3.69 (rate) |
| churn | 64 MB of dynamic updates a frame | frame_ms | 2.7 ms | 18.9 ms | 0.14 |

### Direct3D 12, torus

| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |
|---|---|---|---:|---:|---:|
| drawstress | 64000 draws | record_ms_per_10k | 0.734 ms | 0.846 ms | 0.87 |
| drawstress | 64000 draws | commit_ms_per_10k | 0.612 ms | 13.3 ms | 0.046 |
| drawstress | 64000 draws | cpu_ms_per_10k | 1.35 ms | 14.2 ms | 0.095 |
| drawstress | 64000 draws | frame_ms | 8.64 ms | 90.6 ms | 0.095 |
| submit | no state change | record_ns_per_draw | 1.79 ns | 12.5 ns | 0.14 |
| submit | no state change | commit_ns_per_draw | 23.9 ns | 739 ns | 0.032 |
| submit | pipeline change every 1 | record_ns_per_draw | 3.78 ns | 13.6 ns | 0.28 |
| submit | pipeline change every 1 | commit_ns_per_draw | 352 ns | 735 ns | 0.48 |
| submit | pipeline change every 10 | record_ns_per_draw | 2.19 ns | 13.9 ns | 0.16 |
| submit | pipeline change every 10 | commit_ns_per_draw | 58.7 ns | 732 ns | 0.080 |
| submit | pipeline change every 100 | record_ns_per_draw | 2 ns | 13.2 ns | 0.15 |
| submit | pipeline change every 100 | commit_ns_per_draw | 27.4 ns | 733 ns | 0.037 |
| submit | bindings change every 1 | record_ns_per_draw | 3.75 ns | 13.9 ns | 0.27 |
| submit | bindings change every 1 | commit_ns_per_draw | 72 ns | 735 ns | 0.098 |
| submit | bindings change every 10 | record_ns_per_draw | 2.3 ns | 13.7 ns | 0.17 |
| submit | bindings change every 10 | commit_ns_per_draw | 30.1 ns | 738 ns | 0.041 |
| submit | bindings change every 100 | record_ns_per_draw | 2.06 ns | 13.3 ns | 0.15 |
| submit | bindings change every 100 | commit_ns_per_draw | 24.5 ns | 738 ns | 0.033 |
| threads | 1 threads, 64000 draws | record_ms | 4.67 ms | 6.06 ms | 0.77 |
| threads | 1 threads, 64000 draws | cpu_ms | 8.49 ms | 90.6 ms | 0.094 |
| threads | 2 threads, 64000 draws | record_ms | 2.88 ms | 5.12 ms | 0.56 |
| threads | 2 threads, 64000 draws | cpu_ms | 7.54 ms | 90.4 ms | 0.083 |
| threads | 4 threads, 64000 draws | record_ms | 1.49 ms | 3.99 ms | 0.37 |
| threads | 4 threads, 64000 draws | cpu_ms | 6 ms | 90.4 ms | 0.066 |
| threads | 8 threads, 64000 draws | record_ms | 1.26 ms | 4.22 ms | 0.30 |
| threads | 8 threads, 64000 draws | cpu_ms | 5.47 ms | 90.2 ms | 0.061 |
| frame | clear only | cpu_ms | 0.0201 ms | 0.073 ms | 0.28 |
| frame | clear only | cpu_ms_p99 | 0.0373 ms | 0.215 ms | 0.17 |
| frame | clear only | frame_ms | 0.0447 ms | 0.0734 ms | 0.61 |
| frame | clear only | frame_ms_p99 | 0.101 ms | 0.215 ms | 0.47 |
| frame | 1k sprites, 50 pipelines | cpu_ms | 0.12 ms | 0.412 ms | 0.29 |
| frame | 1k sprites, 50 pipelines | cpu_ms_p99 | 0.168 ms | 0.697 ms | 0.24 |
| frame | 1k sprites, 50 pipelines | frame_ms | 0.125 ms | 0.413 ms | 0.30 |
| frame | 1k sprites, 50 pipelines | frame_ms_p99 | 0.186 ms | 0.698 ms | 0.27 |
| churn | 1k 4 KB buffers a frame | us_per_create_destroy | 1.87 us | 1,041 us | 0.002 |
| churn | 1k 64x64 images a frame | us_per_create_destroy | 8.48 us | 1,026 us | 0.008 |
| churn | 64 MB of dynamic updates a frame | upload_gb_per_s | 25.3 GB/s | 4.29 GB/s | 5.90 (rate) |
| churn | 64 MB of dynamic updates a frame | frame_ms | 2.67 ms | 577 ms | 0.005 |

### Direct3D 11, torus

| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |
|---|---|---|---:|---:|---:|
| drawstress | 64000 draws | record_ms_per_10k | 0.712 ms | 0.79 ms | 0.90 |
| drawstress | 64000 draws | commit_ms_per_10k | 0.701 ms | 1.05 ms | 0.66 |
| drawstress | 64000 draws | cpu_ms_per_10k | 1.41 ms | 1.85 ms | 0.77 |
| drawstress | 64000 draws | frame_ms | 9.05 ms | 11.8 ms | 0.77 |
| submit | no state change | record_ns_per_draw | 1.83 ns | 11.6 ns | 0.16 |
| submit | no state change | commit_ns_per_draw | 34.2 ns | 82.1 ns | 0.42 |
| submit | pipeline change every 1 | record_ns_per_draw | 3.63 ns | 13 ns | 0.28 |
| submit | pipeline change every 1 | commit_ns_per_draw | 658 ns | 88.4 ns | 7.44 |
| submit | pipeline change every 10 | record_ns_per_draw | 2.27 ns | 13 ns | 0.17 |
| submit | pipeline change every 10 | commit_ns_per_draw | 93.8 ns | 89.5 ns | 1.05 |
| submit | pipeline change every 100 | record_ns_per_draw | 2.19 ns | 12 ns | 0.18 |
| submit | pipeline change every 100 | commit_ns_per_draw | 40.5 ns | 88.1 ns | 0.46 |
| submit | bindings change every 1 | record_ns_per_draw | 3.61 ns | 13.4 ns | 0.27 |
| submit | bindings change every 1 | commit_ns_per_draw | 98.8 ns | 163 ns | 0.61 |
| submit | bindings change every 10 | record_ns_per_draw | 2.41 ns | 12.9 ns | 0.19 |
| submit | bindings change every 10 | commit_ns_per_draw | 40 ns | 87.2 ns | 0.46 |
| submit | bindings change every 100 | record_ns_per_draw | 2.34 ns | 12 ns | 0.20 |
| submit | bindings change every 100 | commit_ns_per_draw | 34 ns | 82.9 ns | 0.41 |
| threads | 1 threads, 64000 draws | record_ms | 4.51 ms | 5.76 ms | 0.78 |
| threads | 1 threads, 64000 draws | cpu_ms | 9 ms | 14.2 ms | 0.63 |
| threads | 2 threads, 64000 draws | record_ms | 3.5 ms | 4.92 ms | 0.71 |
| threads | 2 threads, 64000 draws | cpu_ms | 8.28 ms | 12.9 ms | 0.64 |
| threads | 4 threads, 64000 draws | record_ms | 1.84 ms | 4.06 ms | 0.45 |
| threads | 4 threads, 64000 draws | cpu_ms | 6.95 ms | 11.7 ms | 0.59 |
| threads | 8 threads, 64000 draws | record_ms | 1.43 ms | 3.38 ms | 0.42 |
| threads | 8 threads, 64000 draws | cpu_ms | 7.11 ms | 11.4 ms | 0.62 |
| frame | clear only | cpu_ms | 0.0378 ms | 0.0406 ms | 0.93 |
| frame | clear only | cpu_ms_p99 | 0.067 ms | 0.0638 ms | 1.05 |
| frame | clear only | frame_ms | 0.0379 ms | 0.0408 ms | 0.93 |
| frame | clear only | frame_ms_p99 | 0.0671 ms | 0.0642 ms | 1.05 |
| frame | 1k sprites, 50 pipelines | cpu_ms | 0.198 ms | 0.362 ms | 0.55 |
| frame | 1k sprites, 50 pipelines | cpu_ms_p99 | 0.249 ms | 0.473 ms | 0.53 |
| frame | 1k sprites, 50 pipelines | frame_ms | 0.198 ms | 0.362 ms | 0.55 |
| frame | 1k sprites, 50 pipelines | frame_ms_p99 | 0.25 ms | 0.473 ms | 0.53 |
| churn | 1k 4 KB buffers a frame | us_per_create_destroy | 42.9 us | 42.9 us | 1.00 |
| churn | 1k 64x64 images a frame | us_per_create_destroy | 44 us | 44 us | 1.00 |
| churn | 64 MB of dynamic updates a frame | upload_gb_per_s | 11.3 GB/s | 7.48 GB/s | 1.51 (rate) |
| churn | 64 MB of dynamic updates a frame | frame_ms | 6.07 ms | 18.6 ms | 0.33 |

### Vulkan on Linux, std.gfx alone: razer (NVIDIA GeForce RTX 3060 Laptop GPU), no bgfx built there

| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |
|---|---|---|---:|---:|---:|
| drawstress | 64000 draws | record_ms_per_10k | 0.915 ms | — | — |
| drawstress | 64000 draws | commit_ms_per_10k | 0.899 ms | — | — |
| drawstress | 64000 draws | cpu_ms_per_10k | 1.89 ms | — | — |
| drawstress | 64000 draws | frame_ms | 12.1 ms | — | — |
| submit | no state change | record_ns_per_draw | 1.86 ns | — | — |
| submit | no state change | commit_ns_per_draw | 33.5 ns | — | — |
| submit | pipeline change every 1 | record_ns_per_draw | 5.92 ns | — | — |
| submit | pipeline change every 1 | commit_ns_per_draw | 424 ns | — | — |
| submit | pipeline change every 10 | record_ns_per_draw | 3.53 ns | — | — |
| submit | pipeline change every 10 | commit_ns_per_draw | 56.3 ns | — | — |
| submit | pipeline change every 100 | record_ns_per_draw | 3.36 ns | — | — |
| submit | pipeline change every 100 | commit_ns_per_draw | 34 ns | — | — |
| submit | bindings change every 1 | record_ns_per_draw | 6.01 ns | — | — |
| submit | bindings change every 1 | commit_ns_per_draw | 57.4 ns | — | — |
| submit | bindings change every 10 | record_ns_per_draw | 4.45 ns | — | — |
| submit | bindings change every 10 | commit_ns_per_draw | 33.8 ns | — | — |
| submit | bindings change every 100 | record_ns_per_draw | 3.21 ns | — | — |
| submit | bindings change every 100 | commit_ns_per_draw | 30.8 ns | — | — |
| threads | 1 threads, 64000 draws | record_ms | 5.23 ms | — | — |
| threads | 1 threads, 64000 draws | cpu_ms | 10.5 ms | — | — |
| threads | 2 threads, 64000 draws | record_ms | 4.89 ms | — | — |
| threads | 2 threads, 64000 draws | cpu_ms | 10.2 ms | — | — |
| threads | 4 threads, 64000 draws | record_ms | 3.11 ms | — | — |
| threads | 4 threads, 64000 draws | cpu_ms | 8.97 ms | — | — |
| threads | 8 threads, 64000 draws | record_ms | 1.6 ms | — | — |
| threads | 8 threads, 64000 draws | cpu_ms | 7.33 ms | — | — |
| frame | clear only | cpu_ms | 0.0061 ms | — | — |
| frame | clear only | cpu_ms_p99 | 0.0523 ms | — | — |
| frame | clear only | frame_ms | 0.0124 ms | — | — |
| frame | clear only | frame_ms_p99 | 0.06 ms | — | — |
| frame | 1k sprites, 50 pipelines | cpu_ms | 0.117 ms | — | — |
| frame | 1k sprites, 50 pipelines | cpu_ms_p99 | 0.278 ms | — | — |
| frame | 1k sprites, 50 pipelines | frame_ms | 0.12 ms | — | — |
| frame | 1k sprites, 50 pipelines | frame_ms_p99 | 0.284 ms | — | — |
| churn | 1k 4 KB buffers a frame | us_per_create_destroy | 0.569 us | — | — |
| churn | 1k 64x64 images a frame | us_per_create_destroy | 4.84 us | — | — |
| churn | 64 MB of dynamic updates a frame | upload_gb_per_s | 28.1 GB/s | — | — |
| churn | 64 MB of dynamic updates a frame | frame_ms | 2.39 ms | — | — |


## Reading the numbers

- **Vulkan drawstress, a correction.** These runs predate #67: std.gfx's
  Vulkan backend bound every index buffer as 32-bit, and drawstress's cube
  uses 16-bit indices, so on Vulkan the GPU read wrong indices. The CPU
  side (recording and commit, `*_ms_per_10k`) made the same calls and
  stands; the Vulkan `frame_ms` rows for drawstress and threads may be
  low, as the GPU drew less than it should have. D3D12 and D3D11 were not
  affected. A rerun after #67 will replace them.

- **Recording** (`record_*`) is the cost of the API calls that describe
  draws: std.gfx's encoders append four or five 32-bit words a draw; bgfx's
  encoders fill a draw state and sort key. **Commit** is the translation
  into the native API and the submission: std.gfx's `endPass` and
  `commit()`, bgfx's `frame()`. bgfx sorts by key there.
- **Where the wait for the GPU lands differs.** std.gfx waits for a frame
  slot in `beginPass`, outside the timed CPU sections; bgfx waits inside
  `frame()`. The frame time (`frame_ms`, the interval between frames) is
  the comparable end-to-end number.
- **bgfx's Direct3D 12 renderer** behaves as if it waited for the GPU
  at every frame in this build (about 90 ms a frame for 64k draws, a flat
  735 ns a draw for one-triangle draws, whatever the state changes); its
  D3D11 and Vulkan renderers do not. We did not dig into why. Those rows say more about
  that renderer than about submission cost.
- **Pipeline change every draw.** bgfx sorts draws by state within a view,
  so 100k draws alternating two states become two runs, while std.gfx
  replays draws in the order recorded and switches pipelines 100k times
  (sorting is the caller's choice, as in sokol and WebGPU). With a change
  every 10 or 100 draws std.gfx is ahead again, except D3D11 every 10,
  where the two are level.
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
- bgfx on Linux, and d6 and the macbook at all: bgfx is built only on
  torus, d6 and the macbook were offline, and the macOS runner is down
  (#26). The Linux table is std.gfx alone, on razer's NVIDIA GPU.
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
