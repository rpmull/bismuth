#!/usr/bin/env bash
# The bench-gfx workflow's Windows benchmarks: std.gfx (out/gfxbench.exe)
# and, when bench/gfx/bgfxbench.exe was built, bgfx, on each backend in
# $BACKENDS, appended to out/windows.tsv. The workflow starts it with Git's
# bash.exe by full path: a bare `bash` on a Windows runner service can be
# System32's WSL launcher, which refuses to run as LocalSystem.
set -u
args=(--secs "$SECS" --warmup "$WARMUP" --runs "$RUNS" $ONLY)
: > out/windows.tsv
for be in $BACKENDS; do
  echo "::group::std.gfx, $be"
  out/gfxbench.exe --backend $be "${args[@]}" | tr -d '\r' | tee -a out/windows.tsv || echo "std.gfx on $be failed"
  echo "::endgroup::"
  if [ -x bench/gfx/bgfxbench.exe ]; then
    echo "::group::bgfx, $be"
    bench/gfx/bgfxbench.exe --backend $be "${args[@]}" | tr -d '\r' | tee -a out/windows.tsv || echo "bgfx on $be failed"
    echo "::endgroup::"
  fi
done
python bench/gfx/results.py out/windows.tsv || true
