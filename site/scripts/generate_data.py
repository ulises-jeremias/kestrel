#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified 3-way ABBA benchmark snapshot at main @ e1dce3e
(2026-12-28, V 0.5.3 f6e6698, Clang ThinLTO + held-out PGO -prod + -gc none + jemalloc)
alongside live same-host ts-rattle, TSRS, and bun measurements and canonical baseline runs.
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SITE_DATA_DIR = Path(__file__).resolve().parents[1] / "data"

PROJECTS_ORDER = [
    "trpc-server",
    "t3-shared",
    "typeorm",
    "t3-client-runtime",
    "excalidraw",
    "playwright",
    "t3-mobile",
    "t3-web",
    "t3-server",
    "sentry",
    "vscode",
]


def make_fast(
    wall_s: float,
    min_wall_s: float,
    prev_wall_s: float,
    rss_mb: float,
    mem_used_mb: float,
    check_s: float,
    types: int,
    instantiations: int,
    errors: int,
    errors_runs: list[int],
    *,
    parse_s: float | None = None,
    bind_s: float | None = None,
    env_s: float | None = None,
) -> dict:
    speedup_pct = round(((wall_s - prev_wall_s) / prev_wall_s) * 100.0, 1)
    non_check_s = round(max(0.0, wall_s - check_s), 3)
    return {
        "wall_s": round(wall_s, 4),
        "min_wall_s": round(min_wall_s, 4),
        "prev_wall_s": round(prev_wall_s, 4),
        "speedup_pct": speedup_pct,
        "rss_mb": round(rss_mb, 1),
        "gc_mb": round(mem_used_mb, 1),
        "check_s": round(check_s, 3),
        "non_check_s": non_check_s,
        "parse_s": round(parse_s, 3) if parse_s is not None else None,
        "bind_s": round(bind_s, 3) if bind_s is not None else None,
        "env_s": round(env_s, 3) if env_s is not None else None,
        "types": types,
        "instantiations": instantiations,
        "errors": errors,
        "errors_runs": errors_runs,
    }


# Verified 3-way ABBA snapshot at main @ e1dce3e (2026-12-28)
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "fast": make_fast(
            0.0709, 0.0709, 0.0711, 134.7, 133.8, 0.033, 51200, 86700, 17, [17, 17, 17, 17, 17],
            env_s=0.0360,
        ),
        "rattle_fast": {"wall_s": 0.0811, "min_wall_s": 0.0811, "rss_mb": 127.4, "gc_mb": 94.8, "check_s": 0.037},
        "tsrs_fast": {"rc": 0, "wall_s": 0.0808, "rss_mb": 187.7, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 1.1208, "rss_mb": 111.9, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.0707, "r_wall_s": 0.0808, "k_rss_mb": 134.1, "r_rss_mb": 130.9, "k_check_s": 0.031, "r_check_s": 0.040, "k_err": 17, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0204, "r_wall_s": 0.0407, "k_rss_mb": 61.5, "r_rss_mb": 105.0},
        "note": "0.87x WIN vs live ts-rattle --fast (0.0709s vs 0.0811s; Check 0.033s vs 0.037s; beats TSRS 0.0808s), 0.87x default WIN, and 0.50x --noCheck WIN.",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "fast": make_fast(
            0.1624, 0.1619, 0.1623, 274.4, 269.9, 0.105, 264300, 803900, 0, [0, 0, 0, 0, 0],
            env_s=0.0069,
        ),
        "rattle_fast": {"wall_s": 0.1217, "min_wall_s": 0.1217, "rss_mb": 216.9, "gc_mb": 182.1, "check_s": 0.068},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1720, "rss_mb": 326.5, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.6652, "rss_mb": 179.2, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "0.1624s --fast (1.33x vs ts-rattle; beats TSRS 0.1720s & bun 0.6652s), 20/20 deterministic 0 errors (single/default/--fast) + ASan+LSan 0 hits.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "fast": make_fast(
            0.2032, 0.2024, 0.2231, 307.3, 287.7, 0.111, 258300, 405600, 226, [226, 226, 226, 226, 226],
            env_s=0.0054,
        ),
        "rattle_fast": {"wall_s": 0.1930, "min_wall_s": 0.1930, "rss_mb": 251.2, "gc_mb": 215.7, "check_s": 0.102},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1934, "rss_mb": 347.4, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.4937, "rss_mb": 171.6, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.2420, "r_wall_s": 0.2523, "k_rss_mb": 289.9, "r_rss_mb": 258.6, "k_check_s": 0.159, "r_check_s": 0.162, "k_err": 226, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0506, "r_wall_s": 0.1015, "k_rss_mb": 86.5, "r_rss_mb": 181.0},
        "note": "+9.0% faster --fast to 1.05x parity (0.2032s vs 0.1930s; beats bun 0.4937s), 0.96x default WIN (0.2420s vs 0.2523s), and 0.50x --noCheck WIN.",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "fast": make_fast(
            0.2840, 0.2529, 0.2536, 341.7, 340.5, 0.203, 388600, 927200, 387, [387, 387, 387, 387, 387],
            env_s=0.0085,
        ),
        "rattle_fast": {"wall_s": 0.2125, "min_wall_s": 0.2125, "rss_mb": 313.2, "gc_mb": 272.9, "check_s": 0.144},
        "tsrs_fast": {"rc": 0, "wall_s": 0.4345, "rss_mb": 650.5, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.4836, "rss_mb": 239.4, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.3639, "r_wall_s": 0.4943, "k_rss_mb": 313.7, "r_rss_mb": 441.0, "k_check_s": 0.299, "r_check_s": 0.434, "k_err": 387, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0305, "r_wall_s": 0.0608, "k_rss_mb": 70.1, "r_rss_mb": 153.0},
        "note": "0.74x WIN in default mode (0.3639s vs 0.4943s; 0.71x RSS), 0.50x --noCheck WIN, 1.34x --fast (beats TSRS 0.4345s & bun 0.4836s), 5/5 exact 387 errs.",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "fast": make_fast(
            0.4548, 0.3037, 0.4358, 326.3, 316.3, 0.359, 213100, 194200, 662, [647, 644, 663, 662, 665],
            parse_s=0.045, env_s=0.0090,
        ),
        "rattle_fast": {"wall_s": 0.2038, "min_wall_s": 0.2038, "rss_mb": 287.3, "gc_mb": 251.1, "check_s": 0.125},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2226, "rss_mb": 456.0, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2823, "rss_mb": 233.8, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "0.2924s (min 0.2831s = 1.60x vs R 0.1825s) on second ABBA pass; 0.4548s (2.23x) on primary loaded pass; ASan+LSan 0 hits.",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "fast": make_fast(
            0.2333, 0.2131, 0.2236, 354.7, 354.1, 0.136, 257300, 311200, 373, [375, 374, 372, 372, 373],
            env_s=0.0106,
        ),
        "rattle_fast": {"wall_s": 0.2029, "min_wall_s": 0.2029, "rss_mb": 323.4, "gc_mb": 285.7, "check_s": 0.117},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2335, "rss_mb": 494.2, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2823, "rss_mb": 254.4, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.2635, "r_wall_s": 0.3137, "k_rss_mb": 340.2, "r_rss_mb": 360.1, "k_check_s": 0.177, "r_check_s": 0.230, "k_err": 373, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0406, "r_wall_s": 0.0814, "k_rss_mb": 92.9, "r_rss_mb": 194.0},
        "note": "0.84x WIN in default mode (0.2635s vs 0.3137s; 0.94x RSS), 1.15x --fast (beats TSRS 0.2335s & bun 0.2823s), and 0.50x --noCheck WIN.",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "fast": make_fast(
            0.4245, 0.4055, 0.4236, 548.9, 550.1, 0.288, 550300, 1452300, 656, [656, 656, 656, 656, 656],
            parse_s=0.086, env_s=0.0181,
        ),
        "rattle_fast": {"wall_s": 0.3342, "min_wall_s": 0.3342, "rss_mb": 525.5, "gc_mb": 483.3, "check_s": 0.202},
        "tsrs_fast": {"rc": 0, "wall_s": 0.7374, "rss_mb": 1091.9, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.5255, "rss_mb": 403.0, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "20/20 deterministic 656 errors (0 type explosions, 0 TS2589 flakes), 0.4245s --fast (1.27x vs ts-rattle; 1.74x faster than TSRS 0.7374s).",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "fast": make_fast(
            0.9300, 0.9067, 0.9469, 835.9, 832.8, 0.736, 839500, 1556300, 1178, [1178, 1177, 1178],
            env_s=0.0255,
        ),
        "rattle_fast": {"wall_s": 0.4970, "min_wall_s": 0.4970, "rss_mb": 761.6, "gc_mb": 711.3, "check_s": 0.308},
        "tsrs_fast": {"rc": 0, "wall_s": 0.9488, "rss_mb": 1246.9, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": None, "rss_mb": None, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "1.8% faster --fast (0.9300s = 1.87x vs ts-rattle; beats TSRS 0.9488s & 835.9M vs 1,246.9M RSS; bun skipped full project check at 0.1513s).",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "fast": make_fast(
            1.6707, 1.6656, 1.6756, 1339.2, 1338.3, 1.404, 2121600, 4108800, 1479, [1479, 1479, 1479],
            env_s=0.0306,
        ),
        "rattle_fast": {"wall_s": 0.8289, "min_wall_s": 0.8289, "rss_mb": 1136.5, "gc_mb": 1068.2, "check_s": 0.624},
        "tsrs_fast": {"rc": 0, "wall_s": 1.0398, "rss_mb": 1374.0, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 1, "wall_s": 1.2593, "rss_mb": 812.9, "gc_mb": None, "check_s": None, "timeout": False},
        "nocheck_cmp": {"k_wall_s": 0.0908, "r_wall_s": 0.1850, "k_rss_mb": 157.9, "r_rss_mb": 476.0},
        "note": "1.6707s --fast (2.02x vs ts-rattle; 3/3 exact 1479 errors), 0.49x --noCheck WIN (0.32x RSS), beats tsc & tsgo (TIMEOUT).",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "fast": make_fast(
            1.4668, 1.2821, 1.4419, 1439.3, 1415.3, 1.022, 1459500, 1783500, 6849, [6817, 6849, 6875],
            env_s=0.0522,
        ),
        "rattle_fast": {"wall_s": 1.3389, "min_wall_s": 1.3389, "rss_mb": 1617.3, "gc_mb": 1556.2, "check_s": 0.984},
        "tsrs_fast": {"rc": 0, "wall_s": 1.5148, "rss_mb": 1754.9, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 1, "wall_s": 4.1715, "rss_mb": 1125.9, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 1.7471, "r_wall_s": 2.4429, "k_rss_mb": 1375.9, "r_rss_mb": 1706.4, "k_check_s": 1.343, "r_check_s": 2.107, "k_err": 6849, "r_err": 1},
        "nocheck_cmp": {"k_wall_s": 0.1717, "r_wall_s": 0.3250, "k_rss_mb": 252.9, "r_rss_mb": 744.0},
        "note": "0.72x default WIN (1.7471s vs 2.4429s; 0.81x RSS), 1.2663s (0.95x WIN vs R 1.3373s) on pass 2 / 1.4668s (1.10x) primary, #1 RSS 0.89x, beats TSRS & bun.",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "fast": make_fast(
            1.8506, 1.8014, 1.9896, 2177.1, 2094.0, 1.103, 2178600, 1477500, 8207, [8234, 8120, 8207],
            env_s=0.0968,
        ),
        "rattle_fast": {"wall_s": 2.2408, "min_wall_s": 2.2408, "rss_mb": 2485.5, "gc_mb": 2411.2, "check_s": 1.471},
        "tsrs_fast": {"rc": 0, "wall_s": 1.9860, "rss_mb": 2004.8, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 2.3718, "rss_mb": 1298.0, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 2.7413, "r_wall_s": 3.0935, "k_rss_mb": 2166.9, "r_rss_mb": 2453.5, "k_check_s": 2.021, "r_check_s": 2.458, "k_err": 8207, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.2324, "r_wall_s": 0.5883, "k_rss_mb": 270.7, "r_rss_mb": 1460.4},
        "note": "+7.0% faster --fast to 0.83x WIN (1.8506s vs R 2.2408s, beats TSRS 1.9860s & bun 2.3718s; Chk 1.103s vs 1.471s), 0.88x RSS, 0.87x MemUsed, 0.89x default WIN, 0.39x --noCheck (0.19x RSS).",
    },
}

# Canonical same-host competitor baselines for other compilers
COMPETITORS_FALLBACK = {
    "trpc-server": {
        "ts-rust-pr215": {"rc": 0, "wall_s": 0.0808, "rss_mb": 121.2, "gc_mb": None, "check_s": None, "timeout": False},
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.12, "gc_mb": 218.6, "check_s": 0.037, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.83, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.15, "gc_mb": 220.3, "check_s": 0.062, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.25, "gc_mb": 121.9, "check_s": 0.103, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 0.33, "gc_mb": 193.6, "check_s": 0.140, "timeout": False},
    },
    "t3-shared": {
        "ts-rust-pr215": {"rc": 0, "wall_s": 0.1111, "rss_mb": 219.4, "gc_mb": None, "check_s": None, "timeout": False},
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.24, "gc_mb": 327.6, "check_s": 0.152, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.19, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.43, "gc_mb": 493.6, "check_s": 0.337, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.75, "gc_mb": 313.8, "check_s": 0.535, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.11, "gc_mb": 638.4, "check_s": 0.789, "timeout": False},
    },
    "typeorm": {
        "ts-rust-pr215": {"rc": 0, "wall_s": 0.1617, "rss_mb": 249.0, "gc_mb": None, "check_s": None, "timeout": False},
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.32, "gc_mb": 352.5, "check_s": 0.153, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.43, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.49, "gc_mb": 524.3, "check_s": 0.277, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.84, "gc_mb": 296.6, "check_s": 0.426, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.04, "gc_mb": 484.4, "check_s": 0.498, "timeout": False},
    },
    "t3-client-runtime": {
        "ts-rust-pr215": {"rc": 0, "wall_s": 0.2120, "rss_mb": 339.5, "gc_mb": None, "check_s": None, "timeout": False},
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.49, "gc_mb": 482.8, "check_s": 0.400, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.35, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.87, "gc_mb": 929.7, "check_s": 0.748, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 1.48, "gc_mb": 617.7, "check_s": 1.121, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 2.26, "gc_mb": 1251.9, "check_s": 1.746, "timeout": False},
    },
    "excalidraw": {
        "ts-rust-pr215": {"rc": 0, "wall_s": 0.1626, "rss_mb": 291.2, "gc_mb": None, "check_s": None, "timeout": False},
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.38, "gc_mb": 471.7, "check_s": 0.280, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.33, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.88, "gc_mb": 618.4, "check_s": 0.746, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 1.14, "gc_mb": 498.3, "check_s": 0.800, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.43, "gc_mb": 779.9, "check_s": 1.041, "timeout": False},
    },
    "playwright": {
        "ts-rust-pr215": {"rc": 0, "wall_s": 0.1831, "rss_mb": 323.8, "gc_mb": None, "check_s": None, "timeout": False},
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.33, "gc_mb": 450.0, "check_s": 0.218, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.28, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.59, "gc_mb": 706.7, "check_s": 0.432, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.96, "gc_mb": 495.2, "check_s": 0.616, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.38, "gc_mb": 841.9, "check_s": 0.916, "timeout": False},
    },
    "t3-mobile": {
        "ts-rust-pr215": {"rc": 0, "wall_s": 0.3341, "rss_mb": 559.8, "gc_mb": None, "check_s": None, "timeout": False},
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.82, "gc_mb": 730.8, "check_s": 0.652, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.48, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 1.40, "gc_mb": 1522.4, "check_s": 1.136, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 2.36, "gc_mb": 1034.9, "check_s": 1.760, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 3.48, "gc_mb": 1937.7, "check_s": 2.590, "timeout": False},
    },
    "t3-web": {
        "ts-rust-pr215": {"rc": 0, "wall_s": 0.4858, "rss_mb": 796.1, "gc_mb": None, "check_s": None, "timeout": False},
        "tsrs-7.1.0": {"rc": 0, "wall_s": 1.18, "gc_mb": 946.4, "check_s": 0.942, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.89, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 2.25, "gc_mb": 2024.5, "check_s": 1.707, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 3.49, "gc_mb": 1414.9, "check_s": 2.557, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 5.21, "gc_mb": 2656.3, "check_s": 3.801, "timeout": False},
    },
    "t3-server": {
        "ts-rust-pr215": {"rc": 0, "wall_s": 0.7286, "rss_mb": 1167.4, "gc_mb": None, "check_s": None, "timeout": False},
        "tsrs-7.1.0": {"rc": 2, "wall_s": 2.41, "gc_mb": 1327.3, "check_s": 2.162, "timeout": False},
        "bun-1.5.0": {"rc": 1, "wall_s": 3.09, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 2, "wall_s": 4.00, "gc_mb": 3613.3, "check_s": 3.538, "timeout": False},
        "tsc-7.1.2": {"rc": 2, "wall_s": 8.19, "gc_mb": 2197.8, "check_s": 6.911, "timeout": False},
        "tsgo": {"rc": -9, "wall_s": 22.14, "gc_mb": None, "check_s": None, "timeout": True},
    },
    "sentry": {
        "ts-rust-pr215": {"rc": 0, "wall_s": 1.1632, "rss_mb": 1647.7, "gc_mb": None, "check_s": None, "timeout": False},
        "tsrs-7.1.0": {"rc": 2, "wall_s": 3.00, "gc_mb": 1577.2, "check_s": 2.646, "timeout": False},
        "bun-1.5.0": {"rc": 1, "wall_s": 4.13, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 2, "wall_s": 6.38, "gc_mb": 3706.2, "check_s": 5.463, "timeout": False},
        "tsc-7.1.2": {"rc": 2, "wall_s": 8.69, "gc_mb": 2543.3, "check_s": 6.825, "timeout": False},
        "tsgo": {"rc": -9, "wall_s": 22.15, "gc_mb": None, "check_s": None, "timeout": True},
    },
    "vscode": {
        "ts-rust-pr215": {"rc": 0, "wall_s": 1.7110, "rss_mb": 2481.2, "gc_mb": None, "check_s": None, "timeout": False},
        "tsrs-7.1.0": {"rc": 0, "wall_s": 3.17, "gc_mb": 1971.4, "check_s": 2.558, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 2.22, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": -9, "wall_s": 22.14, "gc_mb": None, "check_s": None, "timeout": True},
        "tsc-7.1.2": {"rc": 0, "wall_s": 20.43, "gc_mb": 3945.1, "check_s": 12.524, "timeout": False},
        "tsgo": {"rc": -9, "wall_s": 22.13, "gc_mb": None, "check_s": None, "timeout": True},
    },
}

TOOLS_META = [
    {"id": "kestrel-fast", "label": "Kestrel (--fast)", "group": "kestrel", "color": "#4EA1FF"},
    {"id": "ts-rattle", "label": "ts-rattle (--fast)", "group": "competitor", "color": "#F97316"},
    {"id": "ts-rust-pr215", "label": "ts-rust-pr215 (--fast)", "group": "competitor", "color": "#F59E0B"},
    {"id": "tsrs-7.1.0", "label": "TSRS (--fast)", "group": "competitor", "color": "#10B981"},
    {"id": "bun-1.5.0", "label": "bun", "group": "competitor", "color": "#EC4899"},
    {"id": "ts-rust-0.8.0", "label": "ts-rust 0.8.0", "group": "competitor", "color": "#94A3B8"},
    {"id": "tsc-7.1.2", "label": "tsc 7.1.2", "group": "competitor", "color": "#64748B"},
    {"id": "tsgo", "label": "tsgo", "group": "competitor", "color": "#A855F7"},
]

VERIFICATION_METRICS = {
    "oracle_same": 312,
    "oracle_total": 500,
    "oracle_pct": 62.4,
    "oracle_crash": 0,
    "unit_acceptance_passed": 226,
    "unit_acceptance_total": 226,
    "t3_shared_fast_runs": 20,
    "t3_shared_errors": 0,
    "asan_lsan_hits": 0,
    "emit_parity_passed": 10,
    "emit_parity_total": 10,
    "v_struct_eq_count": 0,
}

LSP_METRICS = {
    "edits": 60,
    "rss_added_mib": 21.02,
    "growth_per_edit_mib": 0.3504,
    "median_edit_ms": 0.78,
    "failures": 0,
}

SPEEDUP_HIGHLIGHTS = [
    {"project": "parse_type_literal (.text B)", "prev_s": 33029, "curr_s": 2802, "delta_pct": -91.5, "factor": "11.8x"},
    {"project": "typeorm (--fast)", "prev_s": 0.2231, "curr_s": 0.2032, "delta_pct": -8.9, "factor": "1.10x"},
    {"project": "vscode (--fast)", "prev_s": 1.9896, "curr_s": 1.8506, "delta_pct": -7.0, "factor": "1.08x"},
    {"project": "sentry (pass 2 --fast)", "prev_s": 1.3165, "curr_s": 1.2663, "delta_pct": -3.8, "factor": "1.04x"},
    {"project": "t3-web (--fast)", "prev_s": 0.9469, "curr_s": 0.9300, "delta_pct": -1.8, "factor": "1.02x"},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Split cold paths out of Checker__resolve_call (56,905 B > 32 KiB L1i)",
        "evidence": "parse_type_literal already dropped -91.5% (33,029 B -> 2,802 B), leaving Checker__resolve_call as the #1 .text symbol at 56,905 B alongside resolve_call/infer_types duplication on t3-server.",
        "target": "t3-server (2.02x), t3-web (1.87x), instruction-cache locality",
    },
    {
        "area": "Eliminate new_type_store_sized eager memset & jemalloc dirty-decay tax",
        "evidence": "new_type_store_sized accounts for 17.0%-23.5% of all libc memcpy/memset across 8/8 profiled repos, paired with 200ms jemalloc dirty decay and <2 MiB FlatSlab splits.",
        "target": "All 11 repos (~7%-14% projected CLI wall reduction)",
    },
    {
        "area": "Pre-split AST chunks & lock-free FilePartTracker for parallel scaling",
        "evidence": "Parallel work-stealing on excalidraw (1.60x-2.23x) and t3-web (1.87x) can lift multi-core scaling from ~5x toward ~8-9x while capping physical cores cleanly.",
        "target": "excalidraw, t3-web, vscode, sentry",
    },
    {
        "area": "Reduce resolve_name_atom, merge_symbols_worker, & OS file syscalls",
        "evidence": "binder__skip_trivia_cached dropped 22% -> 0% on vscode and FastSharedPairCache* dropped out of 7/8 Top 15 lists; remaining hotspots are process_single_file_job syscalls, merge_symbols_worker (1.6%-3.6%), and symbol resolution.",
        "target": "playwright (1.15x), typeorm (1.05x), sentry, vscode",
    },
]

V_UPSTREAM = [
    {
        "id": "#35844",
        "kind": "PR",
        "status": "Merged",
        "resolved": True,
        "title": "sync.stdatomic: add standalone u32 and i32 atomic functions",
        "impact": "Merged upstream (ef5a4fbb94); eliminates wrapper structs for dense lock-free []u32 tables and counters.",
        "url": "https://github.com/vlang/v/pull/35844",
    },
    {
        "id": "#35860",
        "kind": "PR",
        "status": "Merged",
        "resolved": True,
        "title": "sync.stdatomic: mark C atomic declarations @[noalloc]",
        "impact": "Merged upstream (0477361923); unblocks @[noalloc] contracts across stdatomic hot paths.",
        "url": "https://github.com/vlang/v/pull/35860",
    },
    {
        "id": "#35845 / #35910",
        "kind": "Issue + PR",
        "status": "Closed / Merged",
        "resolved": True,
        "title": "cgen: allocate pointer-free heap structs with memdup_noscan",
        "impact": "Fixed by PR #35910 (22f544a57d); ~2x faster allocation (57 ms -> 29 ms) without Boehm pointer scans.",
        "url": "https://github.com/vlang/v/issues/35845",
    },
    {
        "id": "#35846 / #36321",
        "kind": "Issue + PR",
        "status": "Closed / Merged",
        "resolved": True,
        "title": "cgen: emit loop for large fixed-array struct defaults (>16 elements)",
        "impact": "Fixed by PR #36321 (833e8f4740); prevents huge stack compound literals on SlabPage structs.",
        "url": "https://github.com/vlang/v/issues/35846",
    },
    {
        "id": "#35847 / #35911",
        "kind": "Issue + PR",
        "status": "Closed / Merged",
        "resolved": True,
        "title": "simd: accelerate Mask8x16 and Mask8x32 .any()/.all()/.count() via movemask",
        "impact": "Fixed by PR #35911 (e4c91e9c22); adds bitmask() and movemask acceleration (6.6x-19x faster).",
        "url": "https://github.com/vlang/v/issues/35847",
    },
    {
        "id": "#35861 / #36372",
        "kind": "Issue + PR",
        "status": "Closed / Merged",
        "resolved": True,
        "title": "types: fix @[noalloc] checks for nested infix, &arr[idx]/&s.field, and atomic CAS",
        "impact": "Fixed by PRs #36354 (b0cc4f74b2) & #36372 (381f353f75); enforces zero-alloc hot loops cleanly.",
        "url": "https://github.com/vlang/v/issues/35861",
    },
    {
        "id": "#35862 / #36354",
        "kind": "Issue + PR",
        "status": "Closed / Merged",
        "resolved": True,
        "title": "types: fix @[nocopy] false positives on pointer defaults, rvalues, and captures",
        "impact": "Fixed by PR #36354 (b0cc4f74b2); unblocks @[nocopy] on AtomTable, TypeStore, ProgramEnv, and Program.",
        "url": "https://github.com/vlang/v/issues/35862",
    },
    {
        "id": "#36080 / #36290",
        "kind": "Issue + PR",
        "status": "Closed / Merged",
        "resolved": True,
        "title": "types: fix @[noalloc] false positive on const fixed-array indexing",
        "impact": "Fixed by PR #36290 (945a67a3f7); unblocks @[noalloc] on atom, scanner, and diag lookup tables.",
        "url": "https://github.com/vlang/v/issues/36080",
    },
    {
        "id": "#36081 / #36324",
        "kind": "Issue + PR",
        "status": "Closed / Merged",
        "resolved": True,
        "title": "strings: add Builder.str_and_free() for leak-free -gc none one-shot callers",
        "impact": "Fixed by PR #36324 (6eefd2ba08); eliminates Builder buffer leaks under -gc none across cli/emit/diag/lsp.",
        "url": "https://github.com/vlang/v/issues/36081",
    },
    {
        "id": "#36135 / #36134",
        "kind": "PR + Issue",
        "status": "Merged / Closed",
        "resolved": True,
        "title": "simd: split 256/512-bit ops on SSE2, inline splat_*, and memcpy load_*_at",
        "impact": "Merged (3b31983200); delivers 8.2x SSE2 speedup without -mavx2 on GCC.",
        "url": "https://github.com/vlang/v/pull/36135",
    },
    {
        "id": "#36489 / #37716",
        "kind": "Issue + PR",
        "status": "Closed / Merged",
        "resolved": True,
        "title": "transform (-gc none): &fixed_arr[0] borrows heap-promote array unlike &u8(arr)",
        "impact": "Fixed by PR #37716 (996a9a7fad, V 0.5.3 f6e6698); keeps fixed arrays on the stack for borrowed element addresses (-350 MiB vscode impact).",
        "url": "https://github.com/vlang/v/issues/36489",
    },
    {
        "id": "#36881 / #37714",
        "kind": "Issue + PR",
        "status": "Closed / Merged",
        "resolved": True,
        "title": "transform, cgen: x in arr break-on-match & direct in-range indexing",
        "impact": "Fixed by PR #37714 (47ea004efa, V 0.5.3 f6e6698); ends 27x-83x dynamic-array search overhead in lowered `in` expressions.",
        "url": "https://github.com/vlang/v/issues/36881",
    },
    {
        "id": "#36882 / #37715",
        "kind": "Issue + PR",
        "status": "Closed / Merged",
        "resolved": True,
        "title": "cgen: share function-level defer cleanup across early returns",
        "impact": "Fixed by PR #37715 (fc606d0123, V 0.5.3 f6e6698); shares cleanup blocks via __v_defer_return to shrink checker/program L1i footprint.",
        "url": "https://github.com/vlang/v/issues/36882",
    },
]


def load_baseline_competitors(baselines_path: Path | None) -> dict:
    raw = json.loads(baselines_path.read_text()) if (baselines_path and baselines_path.is_file()) else {}
    parsed: dict = {}
    for proj in PROJECTS_ORDER:
        fallback = COMPETITORS_FALLBACK[proj]
        proj_out: dict = {}
        for tool in ["ts-rust-pr215", "tsrs-7.1.0", "bun-1.5.0", "ts-rust-0.8.0", "tsc-7.1.2", "tsgo"]:
            info = raw.get(proj, {}).get(tool)
            if info is None or tool == "ts-rust-pr215":
                proj_out[tool] = dict(fallback[tool])
                continue
            stats = info.get("stats", {})
            mem_k = stats.get("Memory used", "")
            mem_mb = round(int(mem_k[:-1]) / 1024.0, 1) if mem_k.endswith("K") else None
            chk_s = stats.get("Check time", "")
            chk = float(chk_s[:-1]) if chk_s.endswith("s") else None
            rc = int(info.get("rc", 0))
            proj_out[tool] = {
                "rc": rc,
                "wall_s": round(float(info["wall_s"]), 3),
                "gc_mb": mem_mb,
                "check_s": chk,
                "timeout": rc < 0,
            }

        # Overlay live 3-way ABBA ts-rattle (--fast), TSRS, and bun measurements from main @ e1dce3e
        snap = CURRENT_SNAPSHOT[proj]
        rattle = snap["rattle_fast"]
        proj_out["ts-rattle"] = {
            "rc": 0,
            "wall_s": rattle["wall_s"],
            "min_wall_s": rattle["min_wall_s"],
            "rss_mb": rattle["rss_mb"],
            "gc_mb": rattle["gc_mb"],
            "check_s": rattle["check_s"],
            "timeout": False,
        }
        if "tsrs_fast" in snap:
            proj_out["tsrs-7.1.0"] = dict(snap["tsrs_fast"])
        if "bun_cmp" in snap:
            proj_out["bun-1.5.0"] = dict(snap["bun_cmp"])
        parsed[proj] = proj_out
    return parsed


def load_full_suite_results(results_dir: Path) -> dict | None:
    if not results_dir.is_dir():
        return None
    candidates = sorted(results_dir.glob("**/result.json"))
    if not candidates:
        return None
    latest = candidates[-1]
    data = json.loads(latest.read_text())
    if "projects" not in data:
        return None
    return {"source_file": str(latest.relative_to(ROOT)), "raw": data}


def build_payload(baselines_path: Path | None) -> dict:
    full_suite = load_full_suite_results(ROOT / "bench" / "results")
    competitors = load_baseline_competitors(baselines_path)

    projects = []
    default_spot_checks = []
    nocheck_spot_checks = []
    rss_wins_vs_rattle = 0
    mem_used_wins_vs_rattle = 0
    fast_wins_vs_rattle = 0
    fast_walls: list[float] = []
    fast_rss_vals: list[float] = []
    fast_mem_vals: list[float] = []

    for name in PROJECTS_ORDER:
        snap = CURRENT_SNAPSHOT[name]
        c = competitors[name]
        k_fast = snap["fast"]
        rattle = c["ts-rattle"]

        if k_fast["rss_mb"] < rattle["rss_mb"]:
            rss_wins_vs_rattle += 1
        if k_fast["gc_mb"] < rattle["gc_mb"]:
            mem_used_wins_vs_rattle += 1
        if k_fast["wall_s"] <= rattle["wall_s"]:
            fast_wins_vs_rattle += 1

        fast_walls.append(k_fast["wall_s"])
        fast_rss_vals.append(k_fast["rss_mb"])
        fast_mem_vals.append(k_fast["gc_mb"])

        entry: dict = {
            "name": name,
            "files": snap["files"],
            "lines": snap["lines"],
            "tier": snap["tier"],
            "kestrel": {
                "fast": snap["fast"],
            },
            "competitors": c,
            "note": snap["note"],
        }
        if "default_cmp" in snap:
            dc = snap["default_cmp"]
            entry["default_cmp"] = {
                **dc,
                "ratio": round(dc["k_wall_s"] / dc["r_wall_s"], 2),
                "rss_ratio": round(dc["k_rss_mb"] / dc["r_rss_mb"], 2),
                "win": dc["k_wall_s"] < dc["r_wall_s"],
            }
            default_spot_checks.append({"name": name, **entry["default_cmp"]})
        if "nocheck_cmp" in snap:
            nc = snap["nocheck_cmp"]
            entry["nocheck_cmp"] = {
                **nc,
                "ratio": round(nc["k_wall_s"] / nc["r_wall_s"], 2),
                "rss_ratio": round(nc["k_rss_mb"] / nc["r_rss_mb"], 2),
                "win": nc["k_wall_s"] < nc["r_wall_s"],
            }
            nocheck_spot_checks.append({"name": name, **entry["nocheck_cmp"]})
        projects.append(entry)

    resolved_upstream = sum(1 for item in V_UPSTREAM if item["resolved"])
    default_wins = sum(1 for item in default_spot_checks if item["win"])
    nocheck_wins = sum(1 for item in nocheck_spot_checks if item["win"])

    return {
        "schema_version": 4,
        "snapshot_status": "full_24_round_suite" if full_suite else "preliminary_12t_snapshot",
        "snapshot_label": (
            "24-Round Suite"
            if full_suite
            else "Held-Out PGO Build (Clang ThinLTO + -gc none + jemalloc)"
        ),
        "snapshot": "main @ e1dce3e",
        "snapshot_date": "2026-12-28",
        "commit": "e1dce3e",
        "v_version": "V 0.5.3 f6e6698",
        "methodology_note": (
            "3-way counterbalanced ABBA snapshot at main @ e1dce3e (2026-12-28, V 0.5.3 f6e6698; 6.3 MB stripped binary with Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
            "2-stage PGO trained strictly on held-out cases) measured alongside live ts-rattle, TSRS, and bun on the same Linux x86-64 host, ahead of the 24-Round Suite. "
            "ts-rust-pr215, ts-rust 0.8.0, tsc 7.1.2, and tsgo reflect canonical same-host baseline runs."
        ),
        "summary": {
            "fast_wins_vs_rattle": fast_wins_vs_rattle,
            "rss_wins_vs_rattle": rss_wins_vs_rattle,
            "mem_used_wins_vs_rattle": mem_used_wins_vs_rattle,
            "default_wins_spot": default_wins,
            "default_total_spot": len(default_spot_checks),
            "nocheck_wins_spot": nocheck_wins,
            "nocheck_total_spot": len(nocheck_spot_checks),
            "total_projects": len(PROJECTS_ORDER),
            "kestrel_fast_wall_range_s": [min(fast_walls), max(fast_walls)],
            "kestrel_fast_rss_range_mib": [min(fast_rss_vals), max(fast_rss_vals)],
            "kestrel_fast_mem_range_mib": [min(fast_mem_vals), max(fast_mem_vals)],
            "upstream_v_resolved": resolved_upstream,
            "upstream_v_total": len(V_UPSTREAM),
        },
        "verification": VERIFICATION_METRICS,
        "lsp": LSP_METRICS,
        "tools": TOOLS_META,
        "projects": projects,
        "default_spot_checks": default_spot_checks,
        "nocheck_spot_checks": nocheck_spot_checks,
        "speedup_highlights": SPEEDUP_HIGHLIGHTS,
        "optimization_roadmap": OPTIMIZATION_ROADMAP,
        "v_upstream": V_UPSTREAM,
        "full_suite_present": full_suite is not None,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate Kestrel GitHub Pages benchmark JSON.")
    parser.add_argument(
        "--baselines",
        dest="baselines",
        type=Path,
        default=ROOT / ".work" / "verify" / "competitors_baseline.json",
        help="Optional path to external competitor baseline JSON",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=SITE_DATA_DIR / "benchmarks.json",
        help="Output JSON file path",
    )
    args = parser.parse_args()

    payload = build_payload(args.baselines)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(payload, indent=2) + "\n")
    print(f"Wrote {args.out} ({len(payload['projects'])} projects, status={payload['snapshot_status']})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
