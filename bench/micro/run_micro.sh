#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

BIN_DIR="$ROOT/bench/micro/bin"
mkdir -p "$BIN_DIR"

echo "=== 1. Unit & Race Tests ==="
v test bench/micro/
v -race test bench/micro/

echo ""
echo "=== 2. GC Modes & Arena/FlatMap (gcc vs clang, -gc none vs -gc boehm vs -d gc_parallel_mark) ==="
v -prod -cc gcc -gc none -d gc_none -o "$BIN_DIR/gc_none_gcc" bench/micro/gc_arena/main.v
v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin" -gc none -d gc_none -o "$BIN_DIR/gc_none_clang" bench/micro/gc_arena/main.v
v -prod -cc gcc -gc boehm -o "$BIN_DIR/gc_boehm_gcc" bench/micro/gc_arena/main.v
v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin" -gc boehm -o "$BIN_DIR/gc_boehm_clang" bench/micro/gc_arena/main.v
v -prod -cc gcc -gc boehm -d gc_parallel_mark -o "$BIN_DIR/gc_boehm_pm_gcc" bench/micro/gc_arena/main.v
v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin" -gc boehm -d gc_parallel_mark -o "$BIN_DIR/gc_boehm_pm_clang" bench/micro/gc_arena/main.v

echo -n "gc=none,cc=gcc:           "; "$BIN_DIR/gc_none_gcc"
echo -n "gc=none,cc=clang_lto:     "; "$BIN_DIR/gc_none_clang"
echo -n "gc=boehm,cc=gcc:          "; "$BIN_DIR/gc_boehm_gcc"
echo -n "gc=boehm,cc=clang_lto:    "; "$BIN_DIR/gc_boehm_clang"
echo -n "gc=boehm_pm,cc=gcc:       "; "$BIN_DIR/gc_boehm_pm_gcc"
echo -n "gc=boehm_pm,cc=clang_lto: "; "$BIN_DIR/gc_boehm_pm_clang"

echo ""
echo "=== 2b. LeakSanitizer check on Arena/Pool/FlatMap (-gc none -cc clang -cflags -fsanitize=leak) ==="
v -cc clang -gc none -d gc_none -cflags -fsanitize=leak -o "$BIN_DIR/gc_lsan" bench/micro/gc_arena/main.v
"$BIN_DIR/gc_lsan" --leak-check

echo ""
echo "=== 3. Atomics & Sharded Mutex (1, 4, 12, 24 threads) ==="
v -prod -cc gcc -o "$BIN_DIR/atomics_gcc" bench/micro/atomics/main.v
v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin" -o "$BIN_DIR/atomics_clang" bench/micro/atomics/main.v
v -race -cc gcc -o "$BIN_DIR/atomics_race" bench/micro/atomics/main.v

echo "-- gcc -prod --"
"$BIN_DIR/atomics_gcc"
echo "-- clang -prod -copt 3 -flto=thin --"
"$BIN_DIR/atomics_clang"
echo "-- gcc -race --"
"$BIN_DIR/atomics_race"

echo ""
echo "=== 4. SIMD (vlib/simd) vs u64 SWAR (gcc vs clang, SSE2 vs AVX2) ==="
v -prod -cc gcc -o "$BIN_DIR/simd_gcc" bench/micro/simd_swar/main.v
v -prod -cc gcc -cflags -mavx2 -o "$BIN_DIR/simd_gcc_avx2" bench/micro/simd_swar/main.v
v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin" -o "$BIN_DIR/simd_clang" bench/micro/simd_swar/main.v
v -prod -cc clang -no-prod-options -cflags "-O3 -flto=thin -mavx2" -o "$BIN_DIR/simd_clang_avx2" bench/micro/simd_swar/main.v

echo -n "gcc -prod:           "; "$BIN_DIR/simd_gcc"
echo -n "gcc -prod -mavx2:    "; "$BIN_DIR/simd_gcc_avx2"
echo -n "clang -prod lto:     "; "$BIN_DIR/simd_clang"
echo -n "clang -prod avx2:    "; "$BIN_DIR/simd_clang_avx2"
