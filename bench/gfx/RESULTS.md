# std.gfx against bgfx

The benchmarks of [docs/graphics.md §4](../../docs/graphics.md#4-what-as-fast-as-bgfx-means),
run by the `bench-gfx` workflow (`.github/workflows/bench-gfx.yml`):
`gfxbench.bi` (std.gfx) and `bgfxbench.cpp` (bgfx) draw the same scenes on
the same machine, headless, into a 1280x720 RGBA8 target with a D32F depth
buffer. Lower is better for times, higher for GB/s; the last column is
std.gfx's value over bgfx's.

All three machines now run std.gfx after renderer slice 3 (#63), which
added sorted passes (the submit benchmark's ", sorted" cases), translating
a pass's encoders in parallel (the threads benchmark's `commit_ms`) and GPU
time for every case (`gpu_ms`): torus on 30 November 2026, d6 and razer on
24 November 2026. razer's are the first with bgfx on Linux.

## Setup

| | |
|---|---|
| Machines | torus: AMD Ryzen 7 5700X (8 cores, 16 threads), AMD Radeon RX 6600 XT, driver 32.0.21045.29003, Windows 11 (build 26300) |
| | d6: AMD Ryzen 5 5600U (6 cores, 12 threads) and its integrated AMD Radeon Graphics, driver 31.0.21923.11000, Windows 11 Home (build 26300), on mains power with the Performance power plan |
| | razer: Intel Core i7-11800H (8 cores, 16 threads), NVIDIA GeForce RTX 3060 Laptop GPU, driver 550.163.01, Debian 13 (Linux 6.12), on mains power |
| std.gfx | `bic build -O 3`; Vulkan 1.3 (dynamic rendering), Direct3D 12, Direct3D 11.1. torus: main at `901e2b6`, built by the workflow's bootstrap from the bic 0.1.1417 release; d6 and razer: main at `4383801`, built with the bic 0.1.1265 release |
| bgfx | commit `3838cccd9478972295d3075520b3e753db0f0195` (July 2026), single-threaded (`bgfx::renderFrame()` before `bgfx::init`), headless (`nwh = NULL`). torus: the claymore checkout's Release x64 build (VS 2022 toolset, `/O2 /MT`); d6: bx `4a8ed7f` and bimg `3b3dc2b` (the last commits before it), genie's vs2022 projects built Release x64 with VS 2026's v145 toolset, then `build-bgfxbench.bat`; razer: the same bx and bimg, genie's gmake projects (`config=release64`, GCC 14.2), then `g++ -O2` as under Running it |
| Run | `--warmup 1 --secs 5 --runs 3`: each case warms up for 1 s, then runs frames for 5 s, three times; a run's value is the median over its frames, the table's the median of the runs |
| Shaders | bgfx: 17-drawstress's own (`vs_drawstress`, `vs_drawstress_tex`); std.gfx: the built-in `colorVs`/`colorFs` and `spriteVs`/`spriteFs` |

## Summary

Against the targets of docs/graphics.md §4 ("within 10% of bgfx, or
better"), on torus; ratios are std.gfx over bgfx, below 1 is faster:

| Benchmark | Vulkan | D3D12 | D3D11 | Verdict |
|---|---:|---:|---:|---|
| drawstress, CPU per 10k draws (64k cubes) | 0.64 | 0.083 | 0.90 | ahead |
| drawstress, frame interval | 0.65 | 0.083 | 0.90 | ahead |
| drawstress, GPU time | 0.91 | 0.021 | 0.85 | ahead |
| recording a draw | 0.16 | 0.16 | 0.17 | ahead: four words appended, no state to fill |
| committing a draw, no state change | 0.37 | 0.039 | 0.39 | ahead |
| committing, pipeline change every draw, sorted | 0.77 | 0.089 | 0.83 | ahead: the sorted pass groups the two states as bgfx does |
| committing, pipeline change every draw, in order | 3.27 | 0.43 | 6.93 | **behind** where the pass keeps the recorded order (bgfx always sorts) |
| committing, pipeline change every 10 / 100 draws | 0.67 / 0.38 | 0.084 / 0.044 | 1.10 / 0.42 | ahead, D3D11 every 10 behind by 10% in order (0.79 sorted) |
| committing, bindings change every 1 / 10 / 100 | 0.67 / 0.42 / 0.38 | 0.11 / 0.047 / 0.040 | 0.58 / 0.49 / 0.42 | ahead |
| recording on 8 threads (64k draws) | 0.28 | 0.21 | 0.25 | ahead: 3.7x over one thread on Vulkan, bgfx 1.7x |
| committing a pass recorded on 8 threads | 0.17 | 0.020 | 1.02 | ahead on Vulkan and D3D12, which translate encoders in parallel; level on D3D11 |
| clear-only frame, CPU | 0.52 | 0.31 | 0.77 | ahead |
| clear-only frame, interval | 1.89 | 0.66 | 0.79 | Vulkan behind by 29 µs (0.062 against 0.033 ms) |
| 1k sprites over 50 pipelines, CPU (median, p99) | 0.35, 0.42 | 0.31, 0.40 | 0.59, 0.61 | ahead |
| create and destroy a 4 KB buffer | 0.40 | 0.002 | 1.00 | ahead (level on D3D11, where the driver does it) |
| create and destroy a 64x64 image | 0.16 | 0.009 | 0.99 | ahead (level on D3D11) |
| 64 MB of dynamic updates (GB/s, above 1 is faster) | 3.34 | 6.01 | 1.50 | ahead |

Where std.gfx is behind: a pipeline switch on every draw in a pass that
keeps the recorded order, which bgfx avoids by always sorting (std.gfx
records in order unless the pass asks for sorting, as sokol and WebGPU do;
sorted, it is ahead on every backend), and the clear-only frame on Vulkan,
now 29 µs in a frame that does nothing (12 µs in the slice 2 run). bgfx's Direct3D 12 renderer behaves as if it waited for the GPU
every frame in this build, which is why its D3D12 numbers are so far off; the
comparison that says most about submission cost is Vulkan and D3D11.

### d6 and razer

On d6 (an integrated GPU, Windows) and razer (NVIDIA, Linux), after
slice 3; the sorted rows set std.gfx's sorted pass against bgfx, which
always sorts. "—": bgfx's Direct3D 12 renderer crashed there (see Reading
the numbers).

| Benchmark | d6 Vulkan | d6 D3D12 | d6 D3D11 | razer Vulkan | Verdict |
|---|---:|---:|---:|---:|---|
| drawstress, CPU per 10k draws (64k cubes) | 0.56 | 0.16 | 0.48 | 0.49 | ahead |
| drawstress, frame interval | 0.57 | 0.16 | 0.48 | 0.49 | ahead |
| recording a draw | 0.15 | 0.13 | 0.14 | 0.11 | ahead |
| committing a draw, no state change | 0.40 | 0.051 | 0.42 | 0.33 | ahead |
| committing, pipeline change every draw, in order | 3.26 | — | 2.65 | 3.66 | **behind**, as on torus |
| committing, pipeline change every draw, sorted pass | 0.54 | — | 0.38 | 0.57 | ahead: sorting closes it |
| committing, bindings change every draw, in order / sorted | 0.84 / 0.43 | — | 0.57 / 0.26 | 0.53 / 0.60 | ahead |
| recording and commit on 8 threads (64k draws, `cpu_ms`) | 0.18 | — | 0.35 | 0.18 | ahead: 3.2x over one thread on d6 Vulkan, 2.4x on razer; bgfx 1.0x and 0.85x |
| clear-only frame, CPU | 0.66 | 0.27 | 0.53 | 0.13 | ahead (razer: against bgfx's clear-only frame run alone) |
| clear-only frame, interval | 1.46 | 0.60 | 0.53 | 0.61 | d6 Vulkan behind by 27 µs (0.086 against 0.059 ms), as torus's Vulkan |
| 1k sprites over 50 pipelines, CPU | 0.32 | 0.29 | 0.46 | 0.28 | ahead |
| create and destroy a 4 KB buffer | 0.37 | 0.003 | 0.99 | 0.16 | ahead, level on D3D11 (5.3 against 5.4 µs, after #587; 25 µs before) |
| create and destroy a 64x64 image | 0.29 | 0.014 | 0.49 | 0.96 | ahead or level (D3D11 after #587) |
| 64 MB of dynamic updates (GB/s, above 1 is faster) | 7.40 | 9.68 | 7.27 | 7.48 | ahead |

## All results

torus: run 982 of `bench-gfx` (30 November 2026, main at `901e2b6`); the raw TSV is the run's `bench-gfx` artifact (kept 30 days), and the slice 2 run's (run 380, 20 November) is [`results-2026-11-20.tsv`](results-2026-11-20.tsv).
d6 and razer: run by hand on 24 November 2026 (main at `4383801`); the raw TSVs are
[`results-2026-11-24-d6.tsv`](results-2026-11-24-d6.tsv) and [`results-2026-11-24-razer.tsv`](results-2026-11-24-razer.tsv).

### Vulkan, torus

| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |
|---|---|---|---:|---:|---:|
| drawstress | 64000 draws | record_ms_per_10k | 0.526 ms | 0.771 ms | 0.68 |
| drawstress | 64000 draws | commit_ms_per_10k | 0.762 ms | 1.24 ms | 0.62 |
| drawstress | 64000 draws | cpu_ms_per_10k | 1.29 ms | 2.01 ms | 0.64 |
| drawstress | 64000 draws | frame_ms | 8.31 ms | 12.9 ms | 0.65 |
| drawstress | 64000 draws | gpu_ms | 1.94 ms | 2.13 ms | 0.91 |
| submit | no state change | record_ns_per_draw | 1.81 ns | 11.1 ns | 0.16 |
| submit | no state change | commit_ns_per_draw | 28.9 ns | 77.3 ns | 0.37 |
| submit | no state change | gpu_ms | 1.53 ms | 1.76 ms | 0.87 |
| submit | pipeline change every 1 | record_ns_per_draw | 3.63 ns | 12.6 ns | 0.29 |
| submit | pipeline change every 1 | commit_ns_per_draw | 274 ns | 83.9 ns | 3.27 |
| submit | pipeline change every 1 | gpu_ms | 18.8 ms | 1.72 ms | 10.90 |
| submit | pipeline change every 1, sorted | record_ns_per_draw | 3.66 ns | 12.6 ns | 0.29 |
| submit | pipeline change every 1, sorted | commit_ns_per_draw | 64.7 ns | 83.9 ns | 0.77 |
| submit | pipeline change every 1, sorted | gpu_ms | 1.55 ms | 1.72 ms | 0.90 |
| submit | pipeline change every 10 | record_ns_per_draw | 2.18 ns | 12.7 ns | 0.17 |
| submit | pipeline change every 10 | commit_ns_per_draw | 56 ns | 83.8 ns | 0.67 |
| submit | pipeline change every 10 | gpu_ms | 3.94 ms | 1.76 ms | 2.23 |
| submit | pipeline change every 10, sorted | record_ns_per_draw | 2.2 ns | 12.7 ns | 0.17 |
| submit | pipeline change every 10, sorted | commit_ns_per_draw | 61.2 ns | 83.8 ns | 0.73 |
| submit | pipeline change every 10, sorted | gpu_ms | 1.55 ms | 1.76 ms | 0.88 |
| submit | pipeline change every 100 | record_ns_per_draw | 2.02 ns | 11.8 ns | 0.17 |
| submit | pipeline change every 100 | commit_ns_per_draw | 31.6 ns | 83.2 ns | 0.38 |
| submit | pipeline change every 100 | gpu_ms | 1.56 ms | 1.73 ms | 0.90 |
| submit | pipeline change every 100, sorted | record_ns_per_draw | 2.03 ns | 11.8 ns | 0.17 |
| submit | pipeline change every 100, sorted | commit_ns_per_draw | 58.6 ns | 83.2 ns | 0.70 |
| submit | pipeline change every 100, sorted | gpu_ms | 1.55 ms | 1.73 ms | 0.89 |
| submit | bindings change every 1 | record_ns_per_draw | 3.6 ns | 12.8 ns | 0.28 |
| submit | bindings change every 1 | commit_ns_per_draw | 68.7 ns | 102 ns | 0.67 |
| submit | bindings change every 1 | gpu_ms | 3.81 ms | 2.12 ms | 1.80 |
| submit | bindings change every 1, sorted | record_ns_per_draw | 3.61 ns | 12.8 ns | 0.28 |
| submit | bindings change every 1, sorted | commit_ns_per_draw | 66.3 ns | 102 ns | 0.65 |
| submit | bindings change every 1, sorted | gpu_ms | 1.55 ms | 2.12 ms | 0.73 |
| submit | bindings change every 10 | record_ns_per_draw | 2.31 ns | 12.6 ns | 0.18 |
| submit | bindings change every 10 | commit_ns_per_draw | 33.7 ns | 80.4 ns | 0.42 |
| submit | bindings change every 10 | gpu_ms | 1.68 ms | 1.78 ms | 0.94 |
| submit | bindings change every 10, sorted | record_ns_per_draw | 2.34 ns | 12.6 ns | 0.19 |
| submit | bindings change every 10, sorted | commit_ns_per_draw | 62.2 ns | 80.4 ns | 0.77 |
| submit | bindings change every 10, sorted | gpu_ms | 1.55 ms | 1.78 ms | 0.87 |
| submit | bindings change every 100 | record_ns_per_draw | 2.03 ns | 11.7 ns | 0.17 |
| submit | bindings change every 100 | commit_ns_per_draw | 29.4 ns | 77.7 ns | 0.38 |
| submit | bindings change every 100 | gpu_ms | 1.55 ms | 1.71 ms | 0.91 |
| submit | bindings change every 100, sorted | record_ns_per_draw | 2.04 ns | 11.7 ns | 0.17 |
| submit | bindings change every 100, sorted | commit_ns_per_draw | 58.7 ns | 77.7 ns | 0.76 |
| submit | bindings change every 100, sorted | gpu_ms | 1.55 ms | 1.71 ms | 0.91 |
| threads | 1 threads, 64000 draws | record_ms | 3.34 ms | 5.54 ms | 0.60 |
| threads | 1 threads, 64000 draws | commit_ms | 4.64 ms | 8.67 ms | 0.53 |
| threads | 1 threads, 64000 draws | cpu_ms | 7.98 ms | 14.2 ms | 0.56 |
| threads | 1 threads, 64000 draws | gpu_ms | 1.87 ms | 2.19 ms | 0.85 |
| threads | 2 threads, 64000 draws | record_ms | 2.12 ms | 5.07 ms | 0.42 |
| threads | 2 threads, 64000 draws | commit_ms | 3.28 ms | 8.07 ms | 0.41 |
| threads | 2 threads, 64000 draws | cpu_ms | 5.36 ms | 13.3 ms | 0.40 |
| threads | 2 threads, 64000 draws | gpu_ms | 1.93 ms | 2.16 ms | 0.89 |
| threads | 4 threads, 64000 draws | record_ms | 1.31 ms | 4.07 ms | 0.32 |
| threads | 4 threads, 64000 draws | commit_ms | 1.84 ms | 8.06 ms | 0.23 |
| threads | 4 threads, 64000 draws | cpu_ms | 3.17 ms | 12.1 ms | 0.26 |
| threads | 4 threads, 64000 draws | gpu_ms | 1.88 ms | 1.83 ms | 1.03 |
| threads | 8 threads, 64000 draws | record_ms | 0.896 ms | 3.23 ms | 0.28 |
| threads | 8 threads, 64000 draws | commit_ms | 1.37 ms | 8.2 ms | 0.17 |
| threads | 8 threads, 64000 draws | cpu_ms | 2.16 ms | 11.5 ms | 0.19 |
| threads | 8 threads, 64000 draws | gpu_ms | 1.36 ms | 1.76 ms | 0.78 |
| frame | clear only | cpu_ms | 0.017 ms | 0.0325 ms | 0.52 |
| frame | clear only | cpu_ms_p99 | 0.0347 ms | 0.0564 ms | 0.62 |
| frame | clear only | frame_ms | 0.062 ms | 0.0328 ms | 1.89 |
| frame | clear only | frame_ms_p99 | 0.126 ms | 0.057 ms | 2.20 |
| frame | clear only | gpu_ms | 0.0174 ms | 0.0081 ms | 2.15 |
| frame | 1k sprites, 50 pipelines | cpu_ms | 0.119 ms | 0.343 ms | 0.35 |
| frame | 1k sprites, 50 pipelines | cpu_ms_p99 | 0.169 ms | 0.397 ms | 0.42 |
| frame | 1k sprites, 50 pipelines | frame_ms | 0.133 ms | 0.343 ms | 0.39 |
| frame | 1k sprites, 50 pipelines | frame_ms_p99 | 0.204 ms | 0.398 ms | 0.51 |
| frame | 1k sprites, 50 pipelines | gpu_ms | 0.0647 ms | 0.0816 ms | 0.79 |
| churn | 1k 4 KB buffers a frame | us_per_create_destroy | 0.604 us | 1.49 us | 0.40 |
| churn | 1k 64x64 images a frame | us_per_create_destroy | 2.9 us | 17.7 us | 0.16 |
| churn | 64 MB of dynamic updates a frame | upload_gb_per_s | 24.8 GB/s | 7.41 GB/s | 3.34 (rate) |
| churn | 64 MB of dynamic updates a frame | frame_ms | 2.73 ms | 17.4 ms | 0.16 |

### Direct3D 12, torus

| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |
|---|---|---|---:|---:|---:|
| drawstress | 64000 draws | record_ms_per_10k | 0.528 ms | 0.773 ms | 0.68 |
| drawstress | 64000 draws | commit_ms_per_10k | 0.648 ms | 13.4 ms | 0.049 |
| drawstress | 64000 draws | cpu_ms_per_10k | 1.18 ms | 14.1 ms | 0.083 |
| drawstress | 64000 draws | frame_ms | 7.54 ms | 90.5 ms | 0.083 |
| drawstress | 64000 draws | gpu_ms | 1.91 ms | 90.4 ms | 0.021 |
| submit | no state change | record_ns_per_draw | 1.81 ns | 11.4 ns | 0.16 |
| submit | no state change | commit_ns_per_draw | 28.9 ns | 739 ns | 0.039 |
| submit | no state change | gpu_ms | 1.56 ms | 74.9 ms | 0.021 |
| submit | pipeline change every 1 | record_ns_per_draw | 3.65 ns | 13.1 ns | 0.28 |
| submit | pipeline change every 1 | commit_ns_per_draw | 316 ns | 732 ns | 0.43 |
| submit | pipeline change every 1 | gpu_ms | 26 ms | 74.9 ms | 0.35 |
| submit | pipeline change every 1, sorted | record_ns_per_draw | 3.68 ns | 13.1 ns | 0.28 |
| submit | pipeline change every 1, sorted | commit_ns_per_draw | 65.2 ns | 732 ns | 0.089 |
| submit | pipeline change every 1, sorted | gpu_ms | 1.58 ms | 74.9 ms | 0.021 |
| submit | pipeline change every 10 | record_ns_per_draw | 2.19 ns | 12.9 ns | 0.17 |
| submit | pipeline change every 10 | commit_ns_per_draw | 61.8 ns | 736 ns | 0.084 |
| submit | pipeline change every 10 | gpu_ms | 4.41 ms | 75.1 ms | 0.059 |
| submit | pipeline change every 10, sorted | record_ns_per_draw | 2.22 ns | 12.9 ns | 0.17 |
| submit | pipeline change every 10, sorted | commit_ns_per_draw | 61.3 ns | 736 ns | 0.083 |
| submit | pipeline change every 10, sorted | gpu_ms | 1.58 ms | 75.1 ms | 0.021 |
| submit | pipeline change every 100 | record_ns_per_draw | 2.02 ns | 12.1 ns | 0.17 |
| submit | pipeline change every 100 | commit_ns_per_draw | 32.7 ns | 737 ns | 0.044 |
| submit | pipeline change every 100 | gpu_ms | 1.65 ms | 75 ms | 0.022 |
| submit | pipeline change every 100, sorted | record_ns_per_draw | 2.04 ns | 12.1 ns | 0.17 |
| submit | pipeline change every 100, sorted | commit_ns_per_draw | 58.7 ns | 737 ns | 0.080 |
| submit | pipeline change every 100, sorted | gpu_ms | 1.56 ms | 75 ms | 0.021 |
| submit | bindings change every 1 | record_ns_per_draw | 3.6 ns | 13.1 ns | 0.27 |
| submit | bindings change every 1 | commit_ns_per_draw | 81.8 ns | 738 ns | 0.11 |
| submit | bindings change every 1 | gpu_ms | 3.88 ms | 75 ms | 0.052 |
| submit | bindings change every 1, sorted | record_ns_per_draw | 3.61 ns | 13.1 ns | 0.28 |
| submit | bindings change every 1, sorted | commit_ns_per_draw | 66.5 ns | 738 ns | 0.090 |
| submit | bindings change every 1, sorted | gpu_ms | 1.56 ms | 75 ms | 0.021 |
| submit | bindings change every 10 | record_ns_per_draw | 2.34 ns | 12.7 ns | 0.18 |
| submit | bindings change every 10 | commit_ns_per_draw | 34.6 ns | 738 ns | 0.047 |
| submit | bindings change every 10 | gpu_ms | 1.71 ms | 75 ms | 0.023 |
| submit | bindings change every 10, sorted | record_ns_per_draw | 2.36 ns | 12.7 ns | 0.19 |
| submit | bindings change every 10, sorted | commit_ns_per_draw | 61.7 ns | 738 ns | 0.084 |
| submit | bindings change every 10, sorted | gpu_ms | 1.57 ms | 75 ms | 0.021 |
| submit | bindings change every 100 | record_ns_per_draw | 2.03 ns | 11.9 ns | 0.17 |
| submit | bindings change every 100 | commit_ns_per_draw | 29.6 ns | 739 ns | 0.040 |
| submit | bindings change every 100 | gpu_ms | 1.56 ms | 75 ms | 0.021 |
| submit | bindings change every 100, sorted | record_ns_per_draw | 2.05 ns | 11.9 ns | 0.17 |
| submit | bindings change every 100, sorted | commit_ns_per_draw | 58.8 ns | 739 ns | 0.080 |
| submit | bindings change every 100, sorted | gpu_ms | 1.56 ms | 75 ms | 0.021 |
| threads | 1 threads, 64000 draws | record_ms | 3.36 ms | 5.17 ms | 0.65 |
| threads | 1 threads, 64000 draws | commit_ms | 4.12 ms | 85.3 ms | 0.048 |
| threads | 1 threads, 64000 draws | cpu_ms | 7.49 ms | 90.6 ms | 0.083 |
| threads | 1 threads, 64000 draws | gpu_ms | 1.95 ms | 90.5 ms | 0.022 |
| threads | 2 threads, 64000 draws | record_ms | 2.09 ms | 5.35 ms | 0.39 |
| threads | 2 threads, 64000 draws | commit_ms | 3.21 ms | 85.2 ms | 0.038 |
| threads | 2 threads, 64000 draws | cpu_ms | 5.27 ms | 90.5 ms | 0.058 |
| threads | 2 threads, 64000 draws | gpu_ms | 1.93 ms | 90.5 ms | 0.021 |
| threads | 4 threads, 64000 draws | record_ms | 1.18 ms | 4.18 ms | 0.28 |
| threads | 4 threads, 64000 draws | commit_ms | 2.12 ms | 86.4 ms | 0.025 |
| threads | 4 threads, 64000 draws | cpu_ms | 3.32 ms | 90.6 ms | 0.037 |
| threads | 4 threads, 64000 draws | gpu_ms | 1.93 ms | 90.5 ms | 0.021 |
| threads | 8 threads, 64000 draws | record_ms | 0.881 ms | 4.19 ms | 0.21 |
| threads | 8 threads, 64000 draws | commit_ms | 1.73 ms | 86.1 ms | 0.020 |
| threads | 8 threads, 64000 draws | cpu_ms | 2.52 ms | 90.4 ms | 0.028 |
| threads | 8 threads, 64000 draws | gpu_ms | 1.67 ms | 90.5 ms | 0.018 |
| frame | clear only | cpu_ms | 0.0218 ms | 0.0696 ms | 0.31 |
| frame | clear only | cpu_ms_p99 | 0.0384 ms | 0.169 ms | 0.23 |
| frame | clear only | frame_ms | 0.046 ms | 0.0701 ms | 0.66 |
| frame | clear only | frame_ms_p99 | 0.0992 ms | 0.169 ms | 0.59 |
| frame | clear only | gpu_ms | 0.0146 ms | 0.0475 ms | 0.31 |
| frame | 1k sprites, 50 pipelines | cpu_ms | 0.12 ms | 0.386 ms | 0.31 |
| frame | 1k sprites, 50 pipelines | cpu_ms_p99 | 0.183 ms | 0.459 ms | 0.40 |
| frame | 1k sprites, 50 pipelines | frame_ms | 0.123 ms | 0.386 ms | 0.32 |
| frame | 1k sprites, 50 pipelines | frame_ms_p99 | 0.203 ms | 0.459 ms | 0.44 |
| frame | 1k sprites, 50 pipelines | gpu_ms | 0.0648 ms | 0.302 ms | 0.21 |
| churn | 1k 4 KB buffers a frame | us_per_create_destroy | 1.88 us | 977 us | 0.002 |
| churn | 1k 64x64 images a frame | us_per_create_destroy | 8.73 us | 1,010 us | 0.009 |
| churn | 64 MB of dynamic updates a frame | upload_gb_per_s | 25.4 GB/s | 4.22 GB/s | 6.01 (rate) |
| churn | 64 MB of dynamic updates a frame | frame_ms | 2.66 ms | 589 ms | 0.005 |

### Direct3D 11, torus

| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |
|---|---|---|---:|---:|---:|
| drawstress | 64000 draws | record_ms_per_10k | 0.558 ms | 0.79 ms | 0.71 |
| drawstress | 64000 draws | commit_ms_per_10k | 1.28 ms | 1.26 ms | 1.02 |
| drawstress | 64000 draws | cpu_ms_per_10k | 1.84 ms | 2.05 ms | 0.90 |
| drawstress | 64000 draws | frame_ms | 11.8 ms | 13.1 ms | 0.90 |
| drawstress | 64000 draws | gpu_ms | 1.87 ms | 2.18 ms | 0.85 |
| submit | no state change | record_ns_per_draw | 1.95 ns | 11.3 ns | 0.17 |
| submit | no state change | commit_ns_per_draw | 32.6 ns | 83.6 ns | 0.39 |
| submit | no state change | gpu_ms | 1.52 ms | 1.75 ms | 0.87 |
| submit | pipeline change every 1 | record_ns_per_draw | 3.77 ns | 12.8 ns | 0.30 |
| submit | pipeline change every 1 | commit_ns_per_draw | 626 ns | 90.3 ns | 6.93 |
| submit | pipeline change every 1 | gpu_ms | 16.5 ms | 1.82 ms | 9.06 |
| submit | pipeline change every 1, sorted | record_ns_per_draw | 3.73 ns | 12.8 ns | 0.29 |
| submit | pipeline change every 1, sorted | commit_ns_per_draw | 74.8 ns | 90.3 ns | 0.83 |
| submit | pipeline change every 1, sorted | gpu_ms | 1.54 ms | 1.82 ms | 0.85 |
| submit | pipeline change every 10 | record_ns_per_draw | 2.24 ns | 12.9 ns | 0.17 |
| submit | pipeline change every 10 | commit_ns_per_draw | 101 ns | 91.8 ns | 1.10 |
| submit | pipeline change every 10 | gpu_ms | 3.88 ms | 1.75 ms | 2.22 |
| submit | pipeline change every 10, sorted | record_ns_per_draw | 2.4 ns | 12.9 ns | 0.19 |
| submit | pipeline change every 10, sorted | commit_ns_per_draw | 72.1 ns | 91.8 ns | 0.79 |
| submit | pipeline change every 10, sorted | gpu_ms | 1.54 ms | 1.75 ms | 0.88 |
| submit | pipeline change every 100 | record_ns_per_draw | 2.47 ns | 11.9 ns | 0.21 |
| submit | pipeline change every 100 | commit_ns_per_draw | 38 ns | 89.7 ns | 0.42 |
| submit | pipeline change every 100 | gpu_ms | 1.54 ms | 1.81 ms | 0.85 |
| submit | pipeline change every 100, sorted | record_ns_per_draw | 2.37 ns | 11.9 ns | 0.20 |
| submit | pipeline change every 100, sorted | commit_ns_per_draw | 70.1 ns | 89.7 ns | 0.78 |
| submit | pipeline change every 100, sorted | gpu_ms | 1.54 ms | 1.81 ms | 0.85 |
| submit | bindings change every 1 | record_ns_per_draw | 4.04 ns | 13.2 ns | 0.31 |
| submit | bindings change every 1 | commit_ns_per_draw | 90 ns | 155 ns | 0.58 |
| submit | bindings change every 1 | gpu_ms | 3.72 ms | 2.16 ms | 1.73 |
| submit | bindings change every 1, sorted | record_ns_per_draw | 3.72 ns | 13.2 ns | 0.28 |
| submit | bindings change every 1, sorted | commit_ns_per_draw | 77.4 ns | 155 ns | 0.50 |
| submit | bindings change every 1, sorted | gpu_ms | 1.54 ms | 2.16 ms | 0.71 |
| submit | bindings change every 10 | record_ns_per_draw | 2.57 ns | 12.8 ns | 0.20 |
| submit | bindings change every 10 | commit_ns_per_draw | 41.2 ns | 84.2 ns | 0.49 |
| submit | bindings change every 10 | gpu_ms | 1.69 ms | 1.87 ms | 0.90 |
| submit | bindings change every 10, sorted | record_ns_per_draw | 2.48 ns | 12.8 ns | 0.19 |
| submit | bindings change every 10, sorted | commit_ns_per_draw | 72.9 ns | 84.2 ns | 0.87 |
| submit | bindings change every 10, sorted | gpu_ms | 1.54 ms | 1.87 ms | 0.82 |
| submit | bindings change every 100 | record_ns_per_draw | 2.46 ns | 11.9 ns | 0.21 |
| submit | bindings change every 100 | commit_ns_per_draw | 34 ns | 80.1 ns | 0.42 |
| submit | bindings change every 100 | gpu_ms | 1.55 ms | 1.8 ms | 0.86 |
| submit | bindings change every 100, sorted | record_ns_per_draw | 2.35 ns | 11.9 ns | 0.20 |
| submit | bindings change every 100, sorted | commit_ns_per_draw | 69.8 ns | 80.1 ns | 0.87 |
| submit | bindings change every 100, sorted | gpu_ms | 1.54 ms | 1.8 ms | 0.85 |
| threads | 1 threads, 64000 draws | record_ms | 3.55 ms | 5.74 ms | 0.62 |
| threads | 1 threads, 64000 draws | commit_ms | 8.19 ms | 8.2 ms | 1.00 |
| threads | 1 threads, 64000 draws | cpu_ms | 11.7 ms | 13.9 ms | 0.84 |
| threads | 1 threads, 64000 draws | gpu_ms | 1.87 ms | 2.45 ms | 0.76 |
| threads | 2 threads, 64000 draws | record_ms | 2.14 ms | 4.97 ms | 0.43 |
| threads | 2 threads, 64000 draws | commit_ms | 7.54 ms | 7.2 ms | 1.05 |
| threads | 2 threads, 64000 draws | cpu_ms | 9.62 ms | 12.2 ms | 0.79 |
| threads | 2 threads, 64000 draws | gpu_ms | 1.81 ms | 1.84 ms | 0.98 |
| threads | 4 threads, 64000 draws | record_ms | 1.15 ms | 4.09 ms | 0.28 |
| threads | 4 threads, 64000 draws | commit_ms | 7.57 ms | 7.25 ms | 1.04 |
| threads | 4 threads, 64000 draws | cpu_ms | 8.79 ms | 11.3 ms | 0.78 |
| threads | 4 threads, 64000 draws | gpu_ms | 1.86 ms | 1.77 ms | 1.05 |
| threads | 8 threads, 64000 draws | record_ms | 0.858 ms | 3.48 ms | 0.25 |
| threads | 8 threads, 64000 draws | commit_ms | 7.58 ms | 7.41 ms | 1.02 |
| threads | 8 threads, 64000 draws | cpu_ms | 8.45 ms | 10.9 ms | 0.77 |
| threads | 8 threads, 64000 draws | gpu_ms | 1.82 ms | 1.83 ms | 1.00 |
| frame | clear only | cpu_ms | 0.0305 ms | 0.0397 ms | 0.77 |
| frame | clear only | cpu_ms_p99 | 0.0495 ms | 0.0646 ms | 0.77 |
| frame | clear only | frame_ms | 0.0317 ms | 0.04 ms | 0.79 |
| frame | clear only | frame_ms_p99 | 0.0509 ms | 0.0652 ms | 0.78 |
| frame | clear only | gpu_ms | 0.0005 ms | 0.0005 ms | 1.00 |
| frame | 1k sprites, 50 pipelines | cpu_ms | 0.21 ms | 0.352 ms | 0.59 |
| frame | 1k sprites, 50 pipelines | cpu_ms_p99 | 0.283 ms | 0.461 ms | 0.61 |
| frame | 1k sprites, 50 pipelines | frame_ms | 0.21 ms | 0.353 ms | 0.60 |
| frame | 1k sprites, 50 pipelines | frame_ms_p99 | 0.285 ms | 0.462 ms | 0.62 |
| frame | 1k sprites, 50 pipelines | gpu_ms | 0.0586 ms | 0.0731 ms | 0.80 |
| churn | 1k 4 KB buffers a frame | us_per_create_destroy | 43.1 us | 43 us | 1.00 |
| churn | 1k 64x64 images a frame | us_per_create_destroy | 44 us | 44.5 us | 0.99 |
| churn | 64 MB of dynamic updates a frame | upload_gb_per_s | 11.3 GB/s | 7.51 GB/s | 1.50 (rate) |
| churn | 64 MB of dynamic updates a frame | frame_ms | 6.01 ms | 18.6 ms | 0.32 |

### Vulkan, d6

| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |
|---|---|---|---:|---:|---:|
| drawstress | 64000 draws | record_ms_per_10k | 0.628 ms | 0.933 ms | 0.67 |
| drawstress | 64000 draws | commit_ms_per_10k | 1.05 ms | 2.05 ms | 0.51 |
| drawstress | 64000 draws | cpu_ms_per_10k | 1.7 ms | 3.01 ms | 0.56 |
| drawstress | 64000 draws | frame_ms | 10.9 ms | 19.3 ms | 0.57 |
| drawstress | 64000 draws | gpu_ms | 2.31 ms | 2.12 ms | 1.09 |
| submit | no state change | record_ns_per_draw | 2.21 ns | 14.7 ns | 0.15 |
| submit | no state change | commit_ns_per_draw | 51.3 ns | 127 ns | 0.40 |
| submit | no state change | gpu_ms | 2.47 ms | 1.78 ms | 1.39 |
| submit | pipeline change every 1 | record_ns_per_draw | 4.3 ns | 16.4 ns | 0.26 |
| submit | pipeline change every 1 | commit_ns_per_draw | 448 ns | 137 ns | 3.26 |
| submit | pipeline change every 1 | gpu_ms | 21.8 ms | 1.79 ms | 12.18 |
| submit | pipeline change every 1, sorted | record_ns_per_draw | 4.29 ns | 16.4 ns | 0.26 |
| submit | pipeline change every 1, sorted | commit_ns_per_draw | 74 ns | 137 ns | 0.54 |
| submit | pipeline change every 1, sorted | gpu_ms | 2.48 ms | 1.79 ms | 1.39 |
| submit | pipeline change every 10 | record_ns_per_draw | 2.66 ns | 16.5 ns | 0.16 |
| submit | pipeline change every 10 | commit_ns_per_draw | 90.2 ns | 142 ns | 0.64 |
| submit | pipeline change every 10 | gpu_ms | 3.32 ms | 1.78 ms | 1.86 |
| submit | pipeline change every 10, sorted | record_ns_per_draw | 3.39 ns | 16.5 ns | 0.21 |
| submit | pipeline change every 10, sorted | commit_ns_per_draw | 92.7 ns | 142 ns | 0.65 |
| submit | pipeline change every 10, sorted | gpu_ms | 2.48 ms | 1.78 ms | 1.39 |
| submit | pipeline change every 100 | record_ns_per_draw | 3.77 ns | 15.8 ns | 0.24 |
| submit | pipeline change every 100 | commit_ns_per_draw | 82.1 ns | 139 ns | 0.59 |
| submit | pipeline change every 100 | gpu_ms | 2.49 ms | 1.81 ms | 1.37 |
| submit | pipeline change every 100, sorted | record_ns_per_draw | 3.87 ns | 15.8 ns | 0.25 |
| submit | pipeline change every 100, sorted | commit_ns_per_draw | 100 ns | 139 ns | 0.72 |
| submit | pipeline change every 100, sorted | gpu_ms | 2.49 ms | 1.81 ms | 1.37 |
| submit | bindings change every 1 | record_ns_per_draw | 5.72 ns | 17.5 ns | 0.33 |
| submit | bindings change every 1 | commit_ns_per_draw | 145 ns | 173 ns | 0.84 |
| submit | bindings change every 1 | gpu_ms | 2.74 ms | 2.17 ms | 1.26 |
| submit | bindings change every 1, sorted | record_ns_per_draw | 4.39 ns | 17.5 ns | 0.25 |
| submit | bindings change every 1, sorted | commit_ns_per_draw | 74.7 ns | 173 ns | 0.43 |
| submit | bindings change every 1, sorted | gpu_ms | 2.43 ms | 2.17 ms | 1.12 |
| submit | bindings change every 10 | record_ns_per_draw | 2.58 ns | 16.5 ns | 0.16 |
| submit | bindings change every 10 | commit_ns_per_draw | 50.2 ns | 135 ns | 0.37 |
| submit | bindings change every 10 | gpu_ms | 2.58 ms | 1.87 ms | 1.38 |
| submit | bindings change every 10, sorted | record_ns_per_draw | 2.58 ns | 16.5 ns | 0.16 |
| submit | bindings change every 10, sorted | commit_ns_per_draw | 70.4 ns | 135 ns | 0.52 |
| submit | bindings change every 10, sorted | gpu_ms | 2.43 ms | 1.87 ms | 1.30 |
| submit | bindings change every 100 | record_ns_per_draw | 2.47 ns | 15.3 ns | 0.16 |
| submit | bindings change every 100 | commit_ns_per_draw | 45.5 ns | 132 ns | 0.35 |
| submit | bindings change every 100 | gpu_ms | 2.45 ms | 1.83 ms | 1.34 |
| submit | bindings change every 100, sorted | record_ns_per_draw | 2.51 ns | 15.3 ns | 0.16 |
| submit | bindings change every 100, sorted | commit_ns_per_draw | 68.8 ns | 132 ns | 0.52 |
| submit | bindings change every 100, sorted | gpu_ms | 2.41 ms | 1.83 ms | 1.31 |
| threads | 1 threads, 64000 draws | record_ms | 4.03 ms | 6.4 ms | 0.63 |
| threads | 1 threads, 64000 draws | commit_ms | 6.97 ms | 13.2 ms | 0.53 |
| threads | 1 threads, 64000 draws | cpu_ms | 11.1 ms | 19.6 ms | 0.56 |
| threads | 1 threads, 64000 draws | gpu_ms | 2.3 ms | 2.14 ms | 1.08 |
| threads | 2 threads, 64000 draws | record_ms | 2.59 ms | 6.17 ms | 0.42 |
| threads | 2 threads, 64000 draws | commit_ms | 4.82 ms | 13.8 ms | 0.35 |
| threads | 2 threads, 64000 draws | cpu_ms | 7.62 ms | 20 ms | 0.38 |
| threads | 2 threads, 64000 draws | gpu_ms | 2.34 ms | 2.06 ms | 1.13 |
| threads | 4 threads, 64000 draws | record_ms | 1.84 ms | 5 ms | 0.37 |
| threads | 4 threads, 64000 draws | commit_ms | 3.53 ms | 13.7 ms | 0.26 |
| threads | 4 threads, 64000 draws | cpu_ms | 5.43 ms | 18.7 ms | 0.29 |
| threads | 4 threads, 64000 draws | gpu_ms | 2.42 ms | 2.17 ms | 1.12 |
| threads | 8 threads, 64000 draws | record_ms | 1.18 ms | 5.33 ms | 0.22 |
| threads | 8 threads, 64000 draws | commit_ms | 2.22 ms | 13.8 ms | 0.16 |
| threads | 8 threads, 64000 draws | cpu_ms | 3.41 ms | 19.1 ms | 0.18 |
| threads | 8 threads, 64000 draws | gpu_ms | 2.77 ms | 2.21 ms | 1.25 |
| frame | clear only | cpu_ms | 0.0382 ms | 0.0581 ms | 0.66 |
| frame | clear only | cpu_ms_p99 | 0.0886 ms | 0.127 ms | 0.70 |
| frame | clear only | frame_ms | 0.0856 ms | 0.0587 ms | 1.46 |
| frame | clear only | frame_ms_p99 | 0.219 ms | 0.128 ms | 1.71 |
| frame | clear only | gpu_ms | 0.0462 ms | 0.0176 ms | 2.62 |
| frame | 1k sprites, 50 pipelines | cpu_ms | 0.19 ms | 0.586 ms | 0.32 |
| frame | 1k sprites, 50 pipelines | cpu_ms_p99 | 0.428 ms | 1.12 ms | 0.38 |
| frame | 1k sprites, 50 pipelines | frame_ms | 0.22 ms | 0.587 ms | 0.37 |
| frame | 1k sprites, 50 pipelines | frame_ms_p99 | 0.519 ms | 1.12 ms | 0.46 |
| frame | 1k sprites, 50 pipelines | gpu_ms | 0.0891 ms | 0.0543 ms | 1.64 |
| churn | 1k 4 KB buffers a frame | us_per_create_destroy | 0.845 us | 2.29 us | 0.37 |
| churn | 1k 64x64 images a frame | us_per_create_destroy | 6.15 us | 21 us | 0.29 |
| churn | 64 MB of dynamic updates a frame | upload_gb_per_s | 25.9 GB/s | 3.49 GB/s | 7.40 (rate) |
| churn | 64 MB of dynamic updates a frame | frame_ms | 2.64 ms | 33.9 ms | 0.078 |

### Direct3D 12, d6

| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |
|---|---|---|---:|---:|---:|
| drawstress | 64000 draws | record_ms_per_10k | 0.653 ms | 0.918 ms | 0.71 |
| drawstress | 64000 draws | commit_ms_per_10k | 1.05 ms | 9.79 ms | 0.11 |
| drawstress | 64000 draws | cpu_ms_per_10k | 1.72 ms | 10.7 ms | 0.16 |
| drawstress | 64000 draws | frame_ms | 11.1 ms | 68.4 ms | 0.16 |
| drawstress | 64000 draws | gpu_ms | 2.27 ms | 68.1 ms | 0.033 |
| submit | no state change | record_ns_per_draw | 2.12 ns | 15.9 ns | 0.13 |
| submit | no state change | commit_ns_per_draw | 31.3 ns | 617 ns | 0.051 |
| submit | no state change | gpu_ms | 1.89 ms | 62 ms | 0.030 |
| submit | pipeline change every 1 | record_ns_per_draw | 4.47 ns | — | — |
| submit | pipeline change every 1 | commit_ns_per_draw | 345 ns | — | — |
| submit | pipeline change every 1 | gpu_ms | 21.5 ms | — | — |
| submit | pipeline change every 1, sorted | record_ns_per_draw | 4.46 ns | — | — |
| submit | pipeline change every 1, sorted | commit_ns_per_draw | 62.9 ns | — | — |
| submit | pipeline change every 1, sorted | gpu_ms | 2.33 ms | — | — |
| submit | pipeline change every 10 | record_ns_per_draw | 2.7 ns | — | — |
| submit | pipeline change every 10 | commit_ns_per_draw | 66.9 ns | — | — |
| submit | pipeline change every 10 | gpu_ms | 3.16 ms | — | — |
| submit | pipeline change every 10, sorted | record_ns_per_draw | 2.71 ns | — | — |
| submit | pipeline change every 10, sorted | commit_ns_per_draw | 59.1 ns | — | — |
| submit | pipeline change every 10, sorted | gpu_ms | 2.33 ms | — | — |
| submit | pipeline change every 100 | record_ns_per_draw | 2.46 ns | — | — |
| submit | pipeline change every 100 | commit_ns_per_draw | 35.6 ns | — | — |
| submit | pipeline change every 100 | gpu_ms | 1.9 ms | — | — |
| submit | pipeline change every 100, sorted | record_ns_per_draw | 2.48 ns | — | — |
| submit | pipeline change every 100, sorted | commit_ns_per_draw | 55.9 ns | — | — |
| submit | pipeline change every 100, sorted | gpu_ms | 2.34 ms | — | — |
| submit | bindings change every 1 | record_ns_per_draw | 4.47 ns | — | — |
| submit | bindings change every 1 | commit_ns_per_draw | 84.4 ns | — | — |
| submit | bindings change every 1 | gpu_ms | 2.56 ms | — | — |
| submit | bindings change every 1, sorted | record_ns_per_draw | 4.44 ns | — | — |
| submit | bindings change every 1, sorted | commit_ns_per_draw | 60.1 ns | — | — |
| submit | bindings change every 1, sorted | gpu_ms | 2.41 ms | — | — |
| submit | bindings change every 10 | record_ns_per_draw | 2.65 ns | — | — |
| submit | bindings change every 10 | commit_ns_per_draw | 36.8 ns | — | — |
| submit | bindings change every 10 | gpu_ms | 2.24 ms | — | — |
| submit | bindings change every 10, sorted | record_ns_per_draw | 2.61 ns | — | — |
| submit | bindings change every 10, sorted | commit_ns_per_draw | 55.6 ns | — | — |
| submit | bindings change every 10, sorted | gpu_ms | 2.4 ms | — | — |
| submit | bindings change every 100 | record_ns_per_draw | 2.5 ns | — | — |
| submit | bindings change every 100 | commit_ns_per_draw | 31.1 ns | — | — |
| submit | bindings change every 100 | gpu_ms | 1.9 ms | — | — |
| submit | bindings change every 100, sorted | record_ns_per_draw | 2.52 ns | — | — |
| submit | bindings change every 100, sorted | commit_ns_per_draw | 52.5 ns | — | — |
| submit | bindings change every 100, sorted | gpu_ms | 2.43 ms | — | — |
| threads | 1 threads, 64000 draws | record_ms | 3.94 ms | 6.46 ms | 0.61 |
| threads | 1 threads, 64000 draws | commit_ms | 6.19 ms | 62.6 ms | 0.099 |
| threads | 1 threads, 64000 draws | cpu_ms | 10.2 ms | 68.9 ms | 0.15 |
| threads | 1 threads, 64000 draws | gpu_ms | 2.28 ms | 68 ms | 0.033 |
| threads | 2 threads, 64000 draws | record_ms | 2.38 ms | — | — |
| threads | 2 threads, 64000 draws | commit_ms | 4.03 ms | — | — |
| threads | 2 threads, 64000 draws | cpu_ms | 6.86 ms | — | — |
| threads | 2 threads, 64000 draws | gpu_ms | 2.32 ms | — | — |
| threads | 4 threads, 64000 draws | record_ms | 1.8 ms | — | — |
| threads | 4 threads, 64000 draws | commit_ms | 3.2 ms | — | — |
| threads | 4 threads, 64000 draws | cpu_ms | 5.09 ms | — | — |
| threads | 4 threads, 64000 draws | gpu_ms | 2.34 ms | — | — |
| threads | 8 threads, 64000 draws | record_ms | 1.18 ms | — | — |
| threads | 8 threads, 64000 draws | commit_ms | 2.27 ms | — | — |
| threads | 8 threads, 64000 draws | cpu_ms | 3.46 ms | — | — |
| threads | 8 threads, 64000 draws | gpu_ms | 2 ms | — | — |
| frame | clear only | cpu_ms | 0.0467 ms | 0.17 ms | 0.27 |
| frame | clear only | cpu_ms_p99 | 0.133 ms | 0.349 ms | 0.38 |
| frame | clear only | frame_ms | 0.102 ms | 0.171 ms | 0.60 |
| frame | clear only | frame_ms_p99 | 1.07 ms | 0.351 ms | 3.05 |
| frame | clear only | gpu_ms | 0.0593 ms | 0.115 ms | 0.52 |
| frame | 1k sprites, 50 pipelines | cpu_ms | 0.191 ms | 0.659 ms | 0.29 |
| frame | 1k sprites, 50 pipelines | cpu_ms_p99 | 0.414 ms | 1.07 ms | 0.39 |
| frame | 1k sprites, 50 pipelines | frame_ms | 0.218 ms | 0.66 ms | 0.33 |
| frame | 1k sprites, 50 pipelines | frame_ms_p99 | 2.21 ms | 1.08 ms | 2.05 |
| frame | 1k sprites, 50 pipelines | gpu_ms | 0.0967 ms | 0.33 ms | 0.29 |
| churn | 1k 4 KB buffers a frame | us_per_create_destroy | 2.89 us | 850 us | 0.003 |
| churn | 1k 64x64 images a frame | us_per_create_destroy | 12.9 us | 930 us | 0.014 |
| churn | 64 MB of dynamic updates a frame | upload_gb_per_s | 27.9 GB/s | 2.88 GB/s | 9.68 (rate) |
| churn | 64 MB of dynamic updates a frame | frame_ms | 2.45 ms | 77.6 ms | 0.032 |

### Direct3D 11, d6

| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |
|---|---|---|---:|---:|---:|
| drawstress | 64000 draws | record_ms_per_10k | 1.09 ms | 0.964 ms | 1.13 |
| drawstress | 64000 draws | commit_ms_per_10k | 0.877 ms | 3 ms | 0.29 |
| drawstress | 64000 draws | cpu_ms_per_10k | 1.93 ms | 3.98 ms | 0.48 |
| drawstress | 64000 draws | frame_ms | 12.3 ms | 25.5 ms | 0.48 |
| drawstress | 64000 draws | gpu_ms | 12.4 ms | 24.7 ms | 0.50 |
| submit | no state change | record_ns_per_draw | 2.25 ns | 15.8 ns | 0.14 |
| submit | no state change | commit_ns_per_draw | 83.5 ns | 197 ns | 0.42 |
| submit | no state change | gpu_ms | 8.56 ms | 20.6 ms | 0.42 |
| submit | pipeline change every 1 | record_ns_per_draw | 7.08 ns | 17.5 ns | 0.40 |
| submit | pipeline change every 1 | commit_ns_per_draw | 548 ns | 207 ns | 2.65 |
| submit | pipeline change every 1 | gpu_ms | 55.6 ms | 21 ms | 2.65 |
| submit | pipeline change every 1, sorted | record_ns_per_draw | 7.21 ns | 17.5 ns | 0.41 |
| submit | pipeline change every 1, sorted | commit_ns_per_draw | 78.6 ns | 207 ns | 0.38 |
| submit | pipeline change every 1, sorted | gpu_ms | 8.57 ms | 21 ms | 0.41 |
| submit | pipeline change every 10 | record_ns_per_draw | 4.83 ns | 17.6 ns | 0.27 |
| submit | pipeline change every 10 | commit_ns_per_draw | 91.9 ns | 210 ns | 0.44 |
| submit | pipeline change every 10 | gpu_ms | 9.6 ms | 21.3 ms | 0.45 |
| submit | pipeline change every 10, sorted | record_ns_per_draw | 5.05 ns | 17.6 ns | 0.29 |
| submit | pipeline change every 10, sorted | commit_ns_per_draw | 80.8 ns | 210 ns | 0.38 |
| submit | pipeline change every 10, sorted | gpu_ms | 8.57 ms | 21.3 ms | 0.40 |
| submit | pipeline change every 100 | record_ns_per_draw | 2.95 ns | 16.6 ns | 0.18 |
| submit | pipeline change every 100 | commit_ns_per_draw | 83.9 ns | 207 ns | 0.41 |
| submit | pipeline change every 100 | gpu_ms | 8.67 ms | 21 ms | 0.41 |
| submit | pipeline change every 100, sorted | record_ns_per_draw | 4.89 ns | 16.6 ns | 0.29 |
| submit | pipeline change every 100, sorted | commit_ns_per_draw | 81 ns | 207 ns | 0.39 |
| submit | pipeline change every 100, sorted | gpu_ms | 8.57 ms | 21 ms | 0.41 |
| submit | bindings change every 1 | record_ns_per_draw | 6.37 ns | 18.6 ns | 0.34 |
| submit | bindings change every 1 | commit_ns_per_draw | 171 ns | 301 ns | 0.57 |
| submit | bindings change every 1 | gpu_ms | 17.6 ms | 31.2 ms | 0.56 |
| submit | bindings change every 1, sorted | record_ns_per_draw | 6.84 ns | 18.6 ns | 0.37 |
| submit | bindings change every 1, sorted | commit_ns_per_draw | 79 ns | 301 ns | 0.26 |
| submit | bindings change every 1, sorted | gpu_ms | 8.57 ms | 31.2 ms | 0.27 |
| submit | bindings change every 10 | record_ns_per_draw | 4.21 ns | 17.5 ns | 0.24 |
| submit | bindings change every 10 | commit_ns_per_draw | 82.1 ns | 215 ns | 0.38 |
| submit | bindings change every 10 | gpu_ms | 8.6 ms | 22.8 ms | 0.38 |
| submit | bindings change every 10, sorted | record_ns_per_draw | 4.49 ns | 17.5 ns | 0.26 |
| submit | bindings change every 10, sorted | commit_ns_per_draw | 81.4 ns | 215 ns | 0.38 |
| submit | bindings change every 10, sorted | gpu_ms | 8.57 ms | 22.8 ms | 0.38 |
| submit | bindings change every 100 | record_ns_per_draw | 2.92 ns | 17.1 ns | 0.17 |
| submit | bindings change every 100 | commit_ns_per_draw | 83.1 ns | 202 ns | 0.41 |
| submit | bindings change every 100 | gpu_ms | 8.59 ms | 21.3 ms | 0.40 |
| submit | bindings change every 100, sorted | record_ns_per_draw | 4.34 ns | 17.1 ns | 0.25 |
| submit | bindings change every 100, sorted | commit_ns_per_draw | 81.5 ns | 202 ns | 0.40 |
| submit | bindings change every 100, sorted | gpu_ms | 8.57 ms | 21.3 ms | 0.40 |
| threads | 1 threads, 64000 draws | record_ms | 6.75 ms | 6.74 ms | 1.00 |
| threads | 1 threads, 64000 draws | commit_ms | 5.64 ms | 19.8 ms | 0.29 |
| threads | 1 threads, 64000 draws | cpu_ms | 12 ms | 26.6 ms | 0.45 |
| threads | 1 threads, 64000 draws | gpu_ms | 12.1 ms | 25.9 ms | 0.47 |
| threads | 2 threads, 64000 draws | record_ms | 3.48 ms | 6.04 ms | 0.58 |
| threads | 2 threads, 64000 draws | commit_ms | 5.84 ms | 20.2 ms | 0.29 |
| threads | 2 threads, 64000 draws | cpu_ms | 9.14 ms | 26.3 ms | 0.35 |
| threads | 2 threads, 64000 draws | gpu_ms | 9.04 ms | 25 ms | 0.36 |
| threads | 4 threads, 64000 draws | record_ms | 2.2 ms | 4.62 ms | 0.48 |
| threads | 4 threads, 64000 draws | commit_ms | 6.72 ms | 20 ms | 0.34 |
| threads | 4 threads, 64000 draws | cpu_ms | 9.02 ms | 24.7 ms | 0.37 |
| threads | 4 threads, 64000 draws | gpu_ms | 8.78 ms | 23.6 ms | 0.37 |
| threads | 8 threads, 64000 draws | record_ms | 1.59 ms | 5.24 ms | 0.30 |
| threads | 8 threads, 64000 draws | commit_ms | 7.13 ms | 20.2 ms | 0.35 |
| threads | 8 threads, 64000 draws | cpu_ms | 8.87 ms | 25.4 ms | 0.35 |
| threads | 8 threads, 64000 draws | gpu_ms | 8.56 ms | 24.3 ms | 0.35 |
| frame | clear only | cpu_ms | 0.0423 ms | 0.0797 ms | 0.53 |
| frame | clear only | cpu_ms_p99 | 0.107 ms | 0.141 ms | 0.76 |
| frame | clear only | frame_ms | 0.0424 ms | 0.0804 ms | 0.53 |
| frame | clear only | frame_ms_p99 | 0.107 ms | 0.142 ms | 0.76 |
| frame | clear only | gpu_ms | 0.0003 ms | 0.0004 ms | 0.75 |
| frame | 1k sprites, 50 pipelines | cpu_ms | 0.336 ms | 0.725 ms | 0.46 |
| frame | 1k sprites, 50 pipelines | cpu_ms_p99 | 0.581 ms | 0.989 ms | 0.59 |
| frame | 1k sprites, 50 pipelines | frame_ms | 0.336 ms | 0.726 ms | 0.46 |
| frame | 1k sprites, 50 pipelines | frame_ms_p99 | 0.581 ms | 0.99 ms | 0.59 |
| frame | 1k sprites, 50 pipelines | gpu_ms | 0.325 ms | 0.0994 ms | 3.27 |
| churn | 1k 4 KB buffers a frame | us_per_create_destroy | 5.31 us | 5.38 us | 0.99 |
| churn | 1k 64x64 images a frame | us_per_create_destroy | 11.7 us | 24 us | 0.49 |
| churn | 64 MB of dynamic updates a frame | upload_gb_per_s | 33.6 GB/s | 4.62 GB/s | 7.27 (rate) |
| churn | 64 MB of dynamic updates a frame | frame_ms | 2.13 ms | 39.4 ms | 0.054 |

### Vulkan on Linux, razer

| Benchmark | Case | Metric | std.gfx | bgfx | std.gfx / bgfx |
|---|---|---|---:|---:|---:|
| drawstress | 64000 draws | record_ms_per_10k | 0.452 ms | 0.759 ms | 0.60 |
| drawstress | 64000 draws | commit_ms_per_10k | 0.618 ms | 1.41 ms | 0.44 |
| drawstress | 64000 draws | cpu_ms_per_10k | 1.07 ms | 2.17 ms | 0.49 |
| drawstress | 64000 draws | frame_ms | 6.86 ms | 13.9 ms | 0.49 |
| drawstress | 64000 draws | gpu_ms | 1.1 ms | 3.82 ms | 0.29 |
| submit | no state change | record_ns_per_draw | 1.45 ns | 12.7 ns | 0.11 |
| submit | no state change | commit_ns_per_draw | 24.9 ns | 75 ns | 0.33 |
| submit | no state change | gpu_ms | 0.63 ms | 1.61 ms | 0.39 |
| submit | pipeline change every 1 | record_ns_per_draw | 4.53 ns | 14 ns | 0.32 |
| submit | pipeline change every 1 | commit_ns_per_draw | 318 ns | 86.9 ns | 3.66 |
| submit | pipeline change every 1 | gpu_ms | 14.6 ms | 3.54 ms | 4.11 |
| submit | pipeline change every 1, sorted | record_ns_per_draw | 4.78 ns | 14 ns | 0.34 |
| submit | pipeline change every 1, sorted | commit_ns_per_draw | 49.3 ns | 86.9 ns | 0.57 |
| submit | pipeline change every 1, sorted | gpu_ms | 1.47 ms | 3.54 ms | 0.41 |
| submit | pipeline change every 10 | record_ns_per_draw | 2.7 ns | 14.5 ns | 0.19 |
| submit | pipeline change every 10 | commit_ns_per_draw | 44.9 ns | 95 ns | 0.47 |
| submit | pipeline change every 10 | gpu_ms | 1.89 ms | 3.78 ms | 0.50 |
| submit | pipeline change every 10, sorted | record_ns_per_draw | 2.67 ns | 14.5 ns | 0.18 |
| submit | pipeline change every 10, sorted | commit_ns_per_draw | 44.5 ns | 95 ns | 0.47 |
| submit | pipeline change every 10, sorted | gpu_ms | 1.46 ms | 3.78 ms | 0.39 |
| submit | pipeline change every 100 | record_ns_per_draw | 2.54 ns | 14 ns | 0.18 |
| submit | pipeline change every 100 | commit_ns_per_draw | 27.4 ns | 91.2 ns | 0.30 |
| submit | pipeline change every 100 | gpu_ms | 0.689 ms | 3.53 ms | 0.20 |
| submit | pipeline change every 100, sorted | record_ns_per_draw | 2.5 ns | 14 ns | 0.18 |
| submit | pipeline change every 100, sorted | commit_ns_per_draw | 44.3 ns | 91.2 ns | 0.49 |
| submit | pipeline change every 100, sorted | gpu_ms | 1.47 ms | 3.53 ms | 0.42 |
| submit | bindings change every 1 | record_ns_per_draw | 4.49 ns | 13.6 ns | 0.33 |
| submit | bindings change every 1 | commit_ns_per_draw | 43.7 ns | 82 ns | 0.53 |
| submit | bindings change every 1 | gpu_ms | 1.76 ms | 2.35 ms | 0.75 |
| submit | bindings change every 1, sorted | record_ns_per_draw | 4.77 ns | 13.6 ns | 0.35 |
| submit | bindings change every 1, sorted | commit_ns_per_draw | 49.5 ns | 82 ns | 0.60 |
| submit | bindings change every 1, sorted | gpu_ms | 1.47 ms | 2.35 ms | 0.62 |
| submit | bindings change every 10 | record_ns_per_draw | 2.83 ns | 12.4 ns | 0.23 |
| submit | bindings change every 10 | commit_ns_per_draw | 27.8 ns | 74.3 ns | 0.37 |
| submit | bindings change every 10 | gpu_ms | 0.663 ms | 1.69 ms | 0.39 |
| submit | bindings change every 10, sorted | record_ns_per_draw | 2.84 ns | 12.4 ns | 0.23 |
| submit | bindings change every 10, sorted | commit_ns_per_draw | 44.1 ns | 74.3 ns | 0.59 |
| submit | bindings change every 10, sorted | gpu_ms | 1.47 ms | 1.69 ms | 0.87 |
| submit | bindings change every 100 | record_ns_per_draw | 2.49 ns | 12.1 ns | 0.21 |
| submit | bindings change every 100 | commit_ns_per_draw | 25.5 ns | 72 ns | 0.35 |
| submit | bindings change every 100 | gpu_ms | 0.633 ms | 1.68 ms | 0.38 |
| submit | bindings change every 100, sorted | record_ns_per_draw | 2.62 ns | 12.1 ns | 0.22 |
| submit | bindings change every 100, sorted | commit_ns_per_draw | 44.2 ns | 72 ns | 0.61 |
| submit | bindings change every 100, sorted | gpu_ms | 1.47 ms | 1.68 ms | 0.87 |
| threads | 1 threads, 64000 draws | record_ms | 2.85 ms | 4.9 ms | 0.58 |
| threads | 1 threads, 64000 draws | commit_ms | 4.01 ms | 8.77 ms | 0.46 |
| threads | 1 threads, 64000 draws | cpu_ms | 6.87 ms | 13.7 ms | 0.50 |
| threads | 1 threads, 64000 draws | gpu_ms | 1.11 ms | 3.8 ms | 0.29 |
| threads | 2 threads, 64000 draws | record_ms | 2.5 ms | 7.58 ms | 0.33 |
| threads | 2 threads, 64000 draws | commit_ms | 4.94 ms | 9.33 ms | 0.53 |
| threads | 2 threads, 64000 draws | cpu_ms | 6.61 ms | 17 ms | 0.39 |
| threads | 2 threads, 64000 draws | gpu_ms | 1.19 ms | 3.77 ms | 0.31 |
| threads | 4 threads, 64000 draws | record_ms | 1.5 ms | 5.98 ms | 0.25 |
| threads | 4 threads, 64000 draws | commit_ms | 2.95 ms | 9.25 ms | 0.32 |
| threads | 4 threads, 64000 draws | cpu_ms | 4.42 ms | 15.2 ms | 0.29 |
| threads | 4 threads, 64000 draws | gpu_ms | 1.23 ms | 3.86 ms | 0.32 |
| threads | 8 threads, 64000 draws | record_ms | 0.973 ms | 6.19 ms | 0.16 |
| threads | 8 threads, 64000 draws | commit_ms | 1.9 ms | 10 ms | 0.19 |
| threads | 8 threads, 64000 draws | cpu_ms | 2.87 ms | 16.2 ms | 0.18 |
| threads | 8 threads, 64000 draws | gpu_ms | 1.35 ms | 3.97 ms | 0.34 |
| frame | clear only | cpu_ms | 0.0044 ms | 0.414 ms | 0.011 |
| frame | clear only | cpu_ms_p99 | 0.0084 ms | 0.468 ms | 0.018 |
| frame | clear only | frame_ms | 0.0209 ms | 0.414 ms | 0.050 |
| frame | clear only | frame_ms_p99 | 0.0356 ms | 0.468 ms | 0.076 |
| frame | clear only | gpu_ms | 0.0057 ms | 0.138 ms | 0.041 |
| frame | 1k sprites, 50 pipelines | cpu_ms | 0.0943 ms | 0.337 ms | 0.28 |
| frame | 1k sprites, 50 pipelines | cpu_ms_p99 | 0.117 ms | 0.436 ms | 0.27 |
| frame | 1k sprites, 50 pipelines | frame_ms | 0.0973 ms | 0.337 ms | 0.29 |
| frame | 1k sprites, 50 pipelines | frame_ms_p99 | 0.121 ms | 0.436 ms | 0.28 |
| frame | 1k sprites, 50 pipelines | gpu_ms | 0.0314 ms | 0.0746 ms | 0.42 |
| churn | 1k 4 KB buffers a frame | us_per_create_destroy | 0.509 us | 3.23 us | 0.16 |
| churn | 1k 64x64 images a frame | us_per_create_destroy | 4.61 us | 4.81 us | 0.96 |
| churn | 64 MB of dynamic updates a frame | upload_gb_per_s | 31.4 GB/s | 4.2 GB/s | 7.48 (rate) |
| churn | 64 MB of dynamic updates a frame | frame_ms | 2.14 ms | 23.2 ms | 0.092 |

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
  where the two are level. A sorted pass (`PassDesc.sort`, the ", sorted"
  rows on d6 and razer) groups the draws by pipeline as bgfx does and puts
  std.gfx ahead on every draw too; a sorted pass costs a little more than
  an in-order one where the state rarely changes (44 against 27 ns a draw
  on razer with a change every 100).
- **bgfx's Direct3D 12 renderer on d6** crashed with an access violation
  in drawstress, submit and threads at the full settings, and in all but
  the first case of submit and threads at `--warmup 0.5 --secs 1 --runs 3`;
  frame and churn ran at the full settings. The d6 Direct3D 12 table has
  bgfx's frame and churn rows at the full settings, and its drawstress, its
  submit "no state change" and its threads "1 threads" rows from the
  shorter runs; the rest have no bgfx value. Where it ran it looks as on
  torus, waiting for the GPU every frame.
- **bgfx's clear-only frame on razer** took 0.414 ms in the full run,
  which runs it after threads; run on its own (`bgfxbench frame`, twice) it
  took 0.034 ms of CPU and frame interval, against std.gfx's 0.0044 and
  0.021 ms. The summary uses the run on its own.
- **GPU time** (`gpu_ms`): std.gfx's from timestamp queries around its
  passes, bgfx's from its frame timer; they measure the same work only
  roughly. On razer and d6 the in-order pipeline change every draw costs
  the GPU as well (21.8 against 2.5 ms on d6 Vulkan, 14.6 against 1.5 ms
  sorted on razer).
- **Resource churn** includes the frame that creates and destroys the
  objects: bgfx creates them in `frame()`. std.gfx places small buffers
  and images in 64 MB blocks of device memory (Vulkan) or 64 MB heaps
  (D3D12); D3D11 leaves that to the driver. On d6's D3D11, std.gfx's
  4 KB buffer took 25 µs to create and destroy against bgfx's 5.4 µs
  (#587): its device was thread-safe, and d6's driver spent about 20 µs
  of each CreateBuffer on that, and a headless frame reached the GPU only
  when the next commit waited for it, so that wait was the frame's whole
  GPU time (3.8 ms for 1k buffers). The device is now SINGLETHREADED, as
  bgfx's is (std.gfx calls D3D11 from one thread at a time), and commit
  flushes a headless frame. The d6 D3D11 churn rows are from after the
  fix (the `perf/d3d11-resource-churn` branch's std built with the bic
  0.1.1265 release, same settings, two runs:
  4.37 and 5.31 µs a buffer, 10.8 and 11.7 µs an image; the table has the
  slower run); before it, on the same day, 32.2 and 26.2 µs, and 35.3
  and 35.7 µs. The dynamic update rows are the original run: the change
  leaves them within run-to-run noise (24.6 to 32.0 GB/s before, 26.0
  and 26.7 after). On torus the two were level and stay so (41.2 µs a
  buffer and 42.2 µs an image, before and after, against bgfx's 42.9 and
  44 µs in run 380).
- **Uploads**: 64 dynamic buffers of 1 MB each updated every frame.
  std.gfx writes straight into persistently mapped memory; bgfx copies into
  its own memory (`bgfx::copy`) and uploads in `frame()`.

## Not measured

- The macbook and Metal: the macbook was offline, and the macOS runner is
  down (#26).
- lavapipe (the cloud container's software Vulkan) measures CPU cost only.
  The crash beyond 65,536 pipeline or vertex buffer switches in one render
  pass, seen once with Mesa 26.0.8, does not happen with main: lavapipe
  from Mesa 26.0.8 (Ubuntu 26.04's build, LLVM 21.1.8) runs `submit` with
  `--draws` 100000, 300000 and 1000000, with and without timestamps, and
  at 100000 under the Khronos validation layer with no messages, as
  25.2.8 does.

## Running it

```bash
bic build -O 3 -o gfxbench bench/gfx/gfxbench.bi
./gfxbench --backend vulkan                    # drawstress submit threads frame churn
bench\gfx\build-bgfxbench.bat C:\path\to\bgfx  # Windows, with bgfx's Release libraries built
bench\gfx\bgfxbench.exe --backend d3d12
python3 bench/gfx/results.py out.tsv           # the tables above
```

On Linux, with bgfx, bx and bimg checked out side by side:

```bash
cd bgfx && ../bx/tools/bin/linux/genie --gcc=linux-gcc gmake
make -C .build/projects/gmake-linux-gcc config=release64 bx bimg bgfx && cd ..
L=bgfx/.build/linux64_gcc/bin
g++ -O2 -std=c++20 -DNDEBUG -DBX_CONFIG_DEBUG=0 -Ibgfx/include -Ibx/include -Ibimg/include \
  -Ibgfx/examples/17-drawstress bench/gfx/bgfxbench.cpp -o bgfxbench \
  $L/libbgfxRelease.a $L/libbimgRelease.a $L/libbxRelease.a -lGL -lX11 -ldl -lpthread
./bgfxbench --backend vulkan
```

Or dispatch the `bench-gfx` workflow by hand, which does all of it on the
Windows runner and leaves the TSV in its artifact.
