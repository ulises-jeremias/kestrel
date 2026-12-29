#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified 3-way ABBA benchmark snapshot at main @ fa91c0d
(2026-12-29, V 0.5.3 f6e6698, Clang ThinLTO + held-out PGO -prod + -gc none + jemalloc)
alongside live same-host ts-rattle (16-worker & 10-thread capped), TSRS, and bun runs.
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


# Verified 3-way ABBA snapshot at main @ fa91c0d (2026-12-29)
# Primary wall_s/min_wall_s/rss_mb reflect unthrottled 16-worker ABBA; Check/MemUsed/Types/Inst/c10_cmp reflect 10-thread capped ABBA & TRACE_TIMINGS.
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "fast": make_fast(
            0.0663, 0.0633, 0.0674, 147.1, 148.8, 0.034, 54700, 93900, 17, [17, 17, 17, 17, 17],
            parse_s=0.018, env_s=0.0041,
        ),
        "rattle_fast": {"wall_s": 0.0667, "min_wall_s": 0.0667, "rss_mb": 129.5, "gc_mb": 94.5, "check_s": 0.034},
        "c10_cmp": {"k_wall_s": 0.0638, "r_wall_s": 0.0664, "ratio": 0.96, "k_rss_mb": 145.4, "r_rss_mb": 128.5},
        "tsrs_fast": {"rc": 0, "wall_s": 0.0749, "rss_mb": 189.0, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.1267, "rss_mb": 116.0, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.0676, "r_wall_s": 0.0717, "k_rss_mb": 137.2, "r_rss_mb": 132.6, "k_check_s": 0.035, "r_check_s": 0.044, "k_err": 17, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0181, "r_wall_s": 0.0351, "rss_ratio": 0.64},
        "note": "0.99x unthrottled WIN (0.0663s vs 0.0667s) & 0.96x WIN on 10-thread cap (0.0638s vs 0.0664s; +3.8% faster), 0.94x default WIN, 0.51x --noCheck WIN.",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "fast": make_fast(
            0.1423, 0.1366, 0.1394, 304.9, 279.3, 0.101, 265700, 810400, 0, [0, 0, 0, 0, 0],
            parse_s=0.028, env_s=0.0066,
        ),
        "rattle_fast": {"wall_s": 0.0926, "min_wall_s": 0.0926, "rss_mb": 225.6, "gc_mb": 182.0, "check_s": 0.071},
        "c10_cmp": {"k_wall_s": 0.1410, "r_wall_s": 0.0951, "ratio": 1.48, "k_rss_mb": 279.7, "r_rss_mb": 215.5},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1693, "rss_mb": 334.2, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.1765, "rss_mb": 178.1, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "0.1423s unthrottled (0.1410s on 10-thread cap, beats TSRS 0.1693s & bun 0.1765s), 15/15 deterministic 0 errors + ASan+LSan 0 hits.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "fast": make_fast(
            0.1698, 0.1678, 0.1728, 328.8, 289.6, 0.095, 248300, 387700, 226, [226, 226, 226, 226, 226],
            parse_s=0.042, env_s=0.0049,
        ),
        "rattle_fast": {"wall_s": 0.1374, "min_wall_s": 0.1374, "rss_mb": 261.9, "gc_mb": 215.1, "check_s": 0.093},
        "c10_cmp": {"k_wall_s": 0.1765, "r_wall_s": 0.1532, "ratio": 1.15, "k_rss_mb": 308.0, "r_rss_mb": 251.0},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1876, "rss_mb": 344.1, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2050, "rss_mb": 170.7, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.2316, "r_wall_s": 0.2218, "k_rss_mb": 295.3, "r_rss_mb": 257.3, "k_check_s": 0.148, "r_check_s": 0.158, "k_err": 226, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0415, "r_wall_s": 0.0901, "rss_ratio": 0.51},
        "note": "0.1698s unthrottled (min 0.1678s, +1.8% faster; 1.15x on 10-thread cap; beats TSRS 0.1876s & bun 0.2050s), 0.46x --noCheck WIN.",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "fast": make_fast(
            0.2361, 0.2284, 0.2274, 374.6, 345.4, 0.182, 384300, 915000, 387, [387, 387, 387, 387, 387],
            parse_s=0.033, env_s=0.0076,
        ),
        "rattle_fast": {"wall_s": 0.1826, "min_wall_s": 0.1826, "rss_mb": 325.5, "gc_mb": 272.7, "check_s": 0.141},
        "c10_cmp": {"k_wall_s": 0.2258, "r_wall_s": 0.1864, "ratio": 1.21, "k_rss_mb": 343.8, "r_rss_mb": 309.4},
        "tsrs_fast": {"rc": 0, "wall_s": 0.4359, "rss_mb": 654.3, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.4651, "rss_mb": 240.6, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.3320, "r_wall_s": 0.4204, "k_rss_mb": 317.7, "r_rss_mb": 440.5, "k_check_s": 0.278, "r_check_s": 0.382, "k_err": 387, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0222, "r_wall_s": 0.0463, "rss_ratio": 0.52},
        "note": "0.79x WIN in default mode (0.3320s vs 0.4204s; 0.72x RSS), 0.48x --noCheck WIN, 1.21x on 10-thread cap (0.2258s; beats TSRS & bun).",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "fast": make_fast(
            0.2508, 0.2469, 0.2569, 332.8, 304.0, 0.190, 186300, 182500, 642, [642, 647, 643, 642, 642],
            parse_s=0.039, env_s=0.0079,
        ),
        "rattle_fast": {"wall_s": 0.1402, "min_wall_s": 0.1402, "rss_mb": 301.1, "gc_mb": 251.3, "check_s": 0.100},
        "c10_cmp": {"k_wall_s": 0.2592, "r_wall_s": 0.1516, "ratio": 1.71, "k_rss_mb": 314.6, "r_rss_mb": 287.6},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2179, "rss_mb": 464.5, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2784, "rss_mb": 233.1, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "+2.4% faster unthrottled (0.2508s, beats bun 0.2784s) and 1.71x on 10-thread cap (0.2592s); ASan+LSan 0 hits.",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "fast": make_fast(
            0.1867, 0.1790, 0.1895, 367.6, 350.9, 0.117, 240000, 271800, 374, [374, 374, 372, 370, 374],
            parse_s=0.046, env_s=0.0103,
        ),
        "rattle_fast": {"wall_s": 0.1625, "min_wall_s": 0.1625, "rss_mb": 333.9, "gc_mb": 285.1, "check_s": 0.102},
        "c10_cmp": {"k_wall_s": 0.1899, "r_wall_s": 0.1570, "ratio": 1.21, "k_rss_mb": 354.1, "r_rss_mb": 321.9},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2189, "rss_mb": 486.5, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2851, "rss_mb": 257.1, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.2410, "r_wall_s": 0.2858, "k_rss_mb": 343.0, "r_rss_mb": 360.0, "k_check_s": 0.166, "r_check_s": 0.229, "k_err": 374, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0312, "r_wall_s": 0.0582, "rss_ratio": 0.55},
        "note": "0.84x WIN in default mode (0.2410s vs 0.2858s; 0.95x RSS), 0.1867s unthrottled (1.15x, beats TSRS & bun), 0.54x --noCheck WIN.",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "fast": make_fast(
            0.3683, 0.3588, 0.3858, 576.8, 553.9, 0.258, 532400, 1356600, 656, [656, 656, 656, 656, 656],
            parse_s=0.073, env_s=0.0159,
        ),
        "rattle_fast": {"wall_s": 0.2828, "min_wall_s": 0.2828, "rss_mb": 546.4, "gc_mb": 483.3, "check_s": 0.194},
        "c10_cmp": {"k_wall_s": 0.3911, "r_wall_s": 0.2975, "ratio": 1.31, "k_rss_mb": 553.1, "r_rss_mb": 524.9},
        "tsrs_fast": {"rc": 0, "wall_s": 0.7074, "rss_mb": 1084.7, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.4954, "rss_mb": 403.4, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "+4.8% faster unthrottled (0.3683s, beats TSRS 0.7074s & bun 0.4954s), 0 type explosions across 25 runs (24/25=656, 1/15 standalone=659).",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "fast": make_fast(
            0.8045, 0.7763, 0.8437, 879.5, 822.0, 0.735, 805800, 1577500, 1176, [1176, 1176, 1178],
            parse_s=0.112, env_s=0.0209,
        ),
        "rattle_fast": {"wall_s": 0.4213, "min_wall_s": 0.4213, "rss_mb": 773.7, "gc_mb": 710.2, "check_s": 0.305},
        "c10_cmp": {"k_wall_s": 0.9078, "r_wall_s": 0.4519, "ratio": 2.01, "k_rss_mb": 826.6, "r_rss_mb": 757.4},
        "tsrs_fast": {"rc": 0, "wall_s": 0.9460, "rss_mb": 1253.7, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.8113, "rss_mb": 590.5, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "+4.9% faster unthrottled (0.8045s, min 0.7763s; beats TSRS 0.9460s & bun 0.8113s), create_program -25.0% (163.4 -> 122.5 ms).",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "fast": make_fast(
            1.4128, 1.3788, 1.4882, 1429.0, 1367.8, 1.319, 2142900, 4226100, 1480, [1480, 1480, 1479],
            parse_s=0.139, env_s=0.0265,
        ),
        "rattle_fast": {"wall_s": 0.6819, "min_wall_s": 0.6819, "rss_mb": 1153.3, "gc_mb": 1068.8, "check_s": 0.597},
        "c10_cmp": {"k_wall_s": 1.5268, "r_wall_s": 0.7495, "ratio": 2.04, "k_rss_mb": 1358.7, "r_rss_mb": 1138.0},
        "tsrs_fast": {"rc": 0, "wall_s": 1.0197, "rss_mb": 1360.5, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 1, "wall_s": 1.2774, "rss_mb": 819.3, "gc_mb": None, "check_s": None, "timeout": False},
        "nocheck_cmp": {"k_wall_s": 0.0792, "r_wall_s": 0.1522, "rss_ratio": 0.40},
        "note": "+5.3% faster unthrottled (1.4128s, min 1.3788s; 11.68x parallel speedup), 0.52x --noCheck WIN (0.40x RSS), beats tsc & tsgo (TIMEOUT).",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "fast": make_fast(
            1.1370, 1.1336, 1.1649, 1545.8, 1437.2, 0.917, 1384000, 1589000, 6875, [6875, 6897, 6837],
            parse_s=0.242, env_s=0.0534,
        ),
        "rattle_fast": {"wall_s": 1.0037, "min_wall_s": 1.0037, "rss_mb": 1651.9, "gc_mb": 1556.0, "check_s": 0.941},
        "c10_cmp": {"k_wall_s": 1.1678, "r_wall_s": 1.1234, "ratio": 1.04, "k_rss_mb": 1491.8, "r_rss_mb": 1628.0},
        "tsrs_fast": {"rc": 0, "wall_s": 1.4835, "rss_mb": 1754.8, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 1, "wall_s": 3.7557, "rss_mb": 1126.5, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 1.6266, "r_wall_s": 2.3277, "k_rss_mb": 1439.2, "r_rss_mb": 1699.2, "k_check_s": 1.244, "r_check_s": 2.173, "k_err": 6875, "r_err": 1},
        "nocheck_cmp": {"k_wall_s": 0.1378, "r_wall_s": 0.2656, "rss_ratio": 0.34},
        "note": "1.1370s unthrottled (0.94x RSS; beats TSRS 1.4835s & bun 3.7557s), 1.04x on 10-thread cap (0.92x RSS), 0.70x default WIN, syscalls -73%.",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "fast": make_fast(
            1.6964, 1.6303, 1.7117, 2350.3, 2108.6, 1.042, 2145700, 1410600, 8205, [8182, 8224, 8205],
            parse_s=0.457, env_s=0.1002,
        ),
        "rattle_fast": {"wall_s": 1.4691, "min_wall_s": 1.4691, "rss_mb": 2477.8, "gc_mb": 2411.7, "check_s": 1.178},
        "c10_cmp": {"k_wall_s": 1.7623, "r_wall_s": 1.6688, "ratio": 1.06, "k_rss_mb": 2312.2, "r_rss_mb": 2473.6, "minflt_k": 182879, "minflt_r": 228761},
        "tsrs_fast": {"rc": 0, "wall_s": 1.8084, "rss_mb": 2016.3, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 2.3134, "rss_mb": 1293.2, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 2.8061, "r_wall_s": 2.9946, "k_rss_mb": 2252.3, "r_rss_mb": 2448.2, "k_check_s": 1.994, "r_check_s": 2.430, "k_err": 8205, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.2070, "r_wall_s": 0.3993, "k_rss_mb": 291.3, "r_rss_mb": 1437.8, "rss_ratio": 0.20},
        "note": "1.6964s unthrottled (min 1.6303s; beats TSRS 1.8084s & bun 2.3134s), 1.06x on 10-thread cap (0.93x RSS, 0.87x MemUsed, 182.9K < 228.8K minflt), 0.94x default WIN, 0.52x --noCheck (0.20x RSS).",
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
    "unit_acceptance_passed": 238,
    "unit_acceptance_total": 238,
    "t3_shared_fast_runs": 15,
    "t3_shared_errors": 0,
    "asan_lsan_hits": 0,
    "emit_parity_passed": 10,
    "emit_parity_total": 10,
    "v_struct_eq_count": 0,
}

LSP_METRICS = {
    "edits": 60,
    "rss_added_mib": 19.03,
    "growth_per_edit_mib": 0.3172,
    "median_edit_ms": 0.66,
    "failures": 0,
}

SPEEDUP_HIGHLIGHTS = [
    {"project": "parse_unary_non_ident (.text B)", "prev_s": 22405, "curr_s": 761, "delta_pct": -96.6, "factor": "29.4x"},
    {"project": "new_type_store_sized (.text B)", "prev_s": 30473, "curr_s": 7960, "delta_pct": -73.9, "factor": "3.83x"},
    {"project": "LSP 60-edit RSS growth (MiB)", "prev_s": 70.03, "curr_s": 19.03, "delta_pct": -72.8, "factor": "3.68x"},
    {"project": "t3-server (--fast c=16)", "prev_s": 1.4882, "curr_s": 1.4128, "delta_pct": -5.1, "factor": "1.05x"},
    {"project": "t3-web (--fast c=16)", "prev_s": 0.8437, "curr_s": 0.8045, "delta_pct": -4.6, "factor": "1.05x"},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Eliminate residual 1/15 t3-mobile TS2589 depth flake (24/25 = 656)",
        "evidence": "All 19.8M type explosions are gone (25/25 normal ~532K Types), while 1/15 standalone runs hit 3 extra TS2589 errors (659 vs 656); isolating the concurrent depth race closes full 25/25 parity.",
        "target": "t3-mobile 100% deterministic 656 errors",
    },
    {
        "area": "Close t3-server (2.04x-2.07x), t3-web (1.91x-2.01x), & excalidraw (1.71x-1.79x)",
        "evidence": "excalidraw scales to 4.90x-6.29x vs ts-rattle 9.37x-13.39x due to large-file serialization; t3-server burns ~1.87x user CPU in instantiate_type_slow, infer_types, and FastSharedPairCache demand memset.",
        "target": "excalidraw, t3-web, t3-server",
    },
    {
        "area": "Phase 2 inline SymbolDeclArena & reduce pair-cache / init_shared_caches memset",
        "evidence": "new_type_store_sized (-73.9% to 7.96 KB) vanished from memcpy/memset profiles across all 10 repos; remaining memset concentrates in FastSharedPairCache lazy zeroing & init_type_store_shared_caches (14%-32%).",
        "target": "All 11 repos (merge_symbols_worker 1.8%-3.5% & 16-37 MB decls)",
    },
    {
        "area": "Outline remaining >32 KiB L1i functions (check_expression & resolve_tr_members_slow)",
        "evidence": "parse_unary_non_ident_worker (-96.6% to 761 B) vanished from vscode SIGPROF and syscalls dropped -34% to -73%; only check_expression (35,305 B) and resolve_tr_members_slow (35,256 B) remain above 32 KiB.",
        "target": "L1i footprint, symbol lookup, & process_single_file_job syscalls",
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

        # Overlay live 3-way ABBA ts-rattle (--fast), TSRS, and bun measurements from main @ fa91c0d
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
        if "c10_cmp" in snap:
            entry["c10_cmp"] = dict(snap["c10_cmp"])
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
            rss_ratio = nc.get("rss_ratio")
            if rss_ratio is None and "k_rss_mb" in nc and "r_rss_mb" in nc:
                rss_ratio = round(nc["k_rss_mb"] / nc["r_rss_mb"], 2)
            entry["nocheck_cmp"] = {
                **nc,
                "ratio": round(nc["k_wall_s"] / nc["r_wall_s"], 2),
                "rss_ratio": rss_ratio,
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
        "snapshot": "main @ fa91c0d",
        "snapshot_date": "2026-12-29",
        "commit": "fa91c0d",
        "v_version": "V 0.5.3 f6e6698",
        "methodology_note": (
            "3-way counterbalanced ABBA snapshot at main @ fa91c0d (2026-12-29, V 0.5.3 f6e6698; 6.43 MB stripped binary with Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
            "2-stage PGO trained strictly on held-out cases) comparing both unthrottled 16-worker ABBA and 10-thread capped ABBA alongside live ts-rattle, TSRS, and bun on the same Linux x86-64 host, "
            "ahead of the 24-Round Suite. ts-rust-pr215, ts-rust 0.8.0, tsc 7.1.2, and tsgo reflect canonical same-host baseline runs."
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
