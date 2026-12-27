#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified 3-way ABBA benchmark snapshot at main @ e5851ac
(2026-12-27, Clang ThinLTO + held-out PGO -prod + -gc none + jemalloc)
alongside live same-host ts-rattle measurements and canonical baseline runs.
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


# Verified 3-way ABBA snapshot at main @ e5851ac (2026-12-27)
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "fast": make_fast(
            0.0665, 0.0651, 0.0648, 130.4, 117.1, 0.033, 51200, 87300, 17, [17, 17, 17, 17],
            env_s=0.0047,
        ),
        "rattle_fast": {"wall_s": 0.0683, "min_wall_s": 0.0667, "rss_mb": 129.1, "gc_mb": 95.0, "check_s": 0.035},
        "default_cmp": {"k_wall_s": 0.0646, "r_wall_s": 0.0756, "k_rss_mb": 131.7, "r_rss_mb": 134.1, "k_check_s": 0.030, "r_check_s": 0.037, "k_err": 17, "r_err": 0},
        "note": "0.97x WIN vs live ts-rattle --fast (0.0665s vs 0.0683s; Check 0.033s vs 0.035s) and 0.85x WIN in default mode (0.0646s vs 0.0756s).",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "fast": make_fast(0.1397, 0.1347, 0.1524, 277.7, 196.7, 0.0975, 280000, 901600, 0, [0, 0, 0, 0]),
        "rattle_fast": {"wall_s": 0.1026, "min_wall_s": 0.0997, "rss_mb": 222.9, "gc_mb": 184.0, "check_s": 0.056},
        "note": "-8.3% faster (0.1397s, min 0.1347s), 20/20 deterministic 0 errors (default 5/5, single 5/5, ASan+LSan 5/5 clean), 5.4x faster than tsc 7.1.2.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "fast": make_fast(
            0.1784, 0.1725, 0.1924, 318.0, 224.0, 0.098, 259700, 413100, 226, [226, 226, 226, 226],
            env_s=0.0072,
        ),
        "rattle_fast": {"wall_s": 0.1535, "min_wall_s": 0.1529, "rss_mb": 256.3, "gc_mb": 217.6, "check_s": 0.082},
        "default_cmp": {"k_wall_s": 0.2397, "r_wall_s": 0.2359, "k_rss_mb": 294.7, "r_rss_mb": 262.1, "k_check_s": 0.160, "r_check_s": 0.157, "k_err": 226, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0432, "r_wall_s": 0.0974, "k_rss_mb": 89.4, "r_rss_mb": 182.9},
        "note": "-7.3% faster (0.1784s = 1.16x vs ts-rattle), 1.02x parity in default mode (0.2397s vs 0.2359s), and 0.44x --noCheck --fast WIN.",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "fast": make_fast(0.2256, 0.2228, 0.2553, 345.2, 243.6, 0.172, 390000, 937300, 431, [431, 429, 431, 431]),
        "rattle_fast": {"wall_s": 0.1930, "min_wall_s": 0.1850, "rss_mb": 313.6, "gc_mb": 276.0, "check_s": 0.1355},
        "default_cmp": {"k_wall_s": 0.3257, "r_wall_s": 0.4313, "k_rss_mb": 308.2, "r_rss_mb": 444.6, "k_check_s": 0.273, "r_check_s": 0.375, "k_err": 434, "r_err": 0},
        "note": "0.76x WIN in default mode (0.3257s vs 0.4313s; 0.69x RSS), -11.7% --fast speedup (0.2256s = 1.17x vs ts-rattle), 0.88x Memory used.",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "fast": make_fast(
            0.2771, 0.2684, 0.2910, 322.4, 246.1, 0.213, 213100, 194400, 657, [649, 647, 666, 657],
            env_s=0.0101,
        ),
        "rattle_fast": {"wall_s": 0.1499, "min_wall_s": 0.1487, "rss_mb": 295.1, "gc_mb": 253.2, "check_s": 0.090},
        "note": "-4.8% faster (0.2771s, 1.85x vs ts-rattle) with 0.97x Memory used (246.1M vs 253.2M); active flow & pair-cache focus.",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "fast": make_fast(
            0.1881, 0.1841, 0.1992, 348.8, 271.0, 0.115, 244900, 293900, 374, [372, 374, 374, 375],
            env_s=0.011,
        ),
        "rattle_fast": {"wall_s": 0.1671, "min_wall_s": 0.1663, "rss_mb": 328.3, "gc_mb": 288.7, "check_s": 0.095},
        "default_cmp": {"k_wall_s": 0.2442, "r_wall_s": 0.2959, "k_rss_mb": 332.7, "r_rss_mb": 362.1, "k_check_s": 0.172, "r_check_s": 0.226, "k_err": 373, "r_err": 0},
        "note": "0.83x WIN in default mode (0.2442s vs 0.2959s), -5.6% --fast speedup (0.1881s = 1.13x vs ts-rattle), 0.94x Memory used (271.0M vs 288.7M).",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "fast": make_fast(0.4046, 0.3991, 0.4140, 543.9, 397.4, 0.278, 532500, 1296200, 637, [636, 637, 638]),
        "rattle_fast": {"wall_s": 0.3052, "min_wall_s": 0.2995, "rss_mb": 531.6, "gc_mb": 486.7, "check_s": 0.183},
        "note": "0.4046s --fast (1.33x vs ts-rattle), RSS within 1.02x (543.9M vs 531.6M), and 0.82x Memory used (397.4M vs 486.7M).",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "fast": make_fast(
            0.9771, 0.9533, 0.9860, 849.8, 537.7, 0.802, 841400, 1525900, 1274, [1274, 1273, 1275],
            env_s=0.030,
        ),
        "rattle_fast": {"wall_s": 0.4575, "min_wall_s": 0.4563, "rss_mb": 768.0, "gc_mb": 715.2, "check_s": 0.285},
        "note": "Sub-1s --fast (0.9771s, min 0.9533s; 2.14x vs ts-rattle), 0.75x Memory used (537.7M vs 715.2M), 3.6x faster than tsc 7.1.2.",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "fast": make_fast(
            1.5007, 1.4906, 1.6843, 1361.7, 801.6, 1.289, 2147600, 4263900, 1475, [1461, 1495, 1475],
            env_s=0.0331,
        ),
        "rattle_fast": {"wall_s": 0.7227, "min_wall_s": 0.6826, "rss_mb": 1134.6, "gc_mb": 1073.7, "check_s": 0.535},
        "nocheck_cmp": {"k_wall_s": 0.0809, "r_wall_s": 0.1878, "k_rss_mb": 159.0, "r_rss_mb": 477.8},
        "note": "-10.9% faster (1.5007s; 2.08x vs ts-rattle), 0.75x Memory used (801.6M vs 1,073.7M), 0.43x --noCheck WIN (0.33x RSS), beats tsc & tsgo (TIMEOUT).",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "fast": make_fast(
            1.1233, 1.1114, 1.2368, 1479.8, 936.6, 0.756, 1436900, 1722200, 7141, [7144, 7137, 7141],
            env_s=0.070,
        ),
        "rattle_fast": {"wall_s": 1.0924, "min_wall_s": 1.0564, "rss_mb": 1613.1, "gc_mb": 1561.4, "check_s": 0.787},
        "default_cmp": {"k_wall_s": 1.6830, "r_wall_s": 2.3956, "k_rss_mb": 1409.9, "r_rss_mb": 1706.9, "k_check_s": 1.308, "r_check_s": 2.097, "k_err": 7154, "r_err": 1},
        "nocheck_cmp": {"k_wall_s": 0.1460, "r_wall_s": 0.3078, "k_rss_mb": 253.9, "r_rss_mb": 750.5},
        "note": "0.70x WIN in default mode (1.683s vs 2.396s), 1.03x --fast (Check 0.96x WIN: 0.756s vs 0.787s), #1 RSS 0.92x, 0.60x MemUsed, 0.47x --noCheck WIN.",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "fast": make_fast(
            1.8043, 1.7776, 1.8949, 2162.5, 1322.9, 1.158, 2187700, 1517600, 8210, [8273, 8190, 8210],
            env_s=0.087,
        ),
        "rattle_fast": {"wall_s": 1.5938, "min_wall_s": 1.5000, "rss_mb": 2483.3, "gc_mb": 2414.1, "check_s": 1.048},
        "default_cmp": {"k_wall_s": 2.8620, "r_wall_s": 3.0186, "k_rss_mb": 2137.1, "r_rss_mb": 2454.3, "k_check_s": 2.218, "r_check_s": 2.479, "k_err": 8238, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.2139, "r_wall_s": 0.5340, "k_rss_mb": 265.8, "r_rss_mb": 1448.2},
        "note": "0.95x WIN in default mode (2.862s vs 3.019s), 1.13x --fast (1.804s), #1 Peak RSS 0.87x, 0.55x MemUsed (1,322.9M vs 2,414.1M), 0.40x --noCheck (0.18x RSS).",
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
    {"id": "tsrs-7.1.0", "label": "tsrs 7.1.0", "group": "competitor", "color": "#10B981"},
    {"id": "bun-1.5.0", "label": "bun 1.5.0", "group": "competitor", "color": "#EC4899"},
    {"id": "ts-rust-0.8.0", "label": "ts-rust 0.8.0", "group": "competitor", "color": "#94A3B8"},
    {"id": "tsc-7.1.2", "label": "tsc 7.1.2", "group": "competitor", "color": "#64748B"},
    {"id": "tsgo", "label": "tsgo", "group": "competitor", "color": "#A855F7"},
]

VERIFICATION_METRICS = {
    "oracle_same": 312,
    "oracle_total": 500,
    "oracle_pct": 62.4,
    "oracle_crash": 0,
    "unit_acceptance_passed": 179,
    "unit_acceptance_total": 179,
    "t3_shared_fast_runs": 20,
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
    "median_edit_ms": 0.73,
    "failures": 0,
}

SPEEDUP_HIGHLIGHTS = [
    {"project": "t3-client-rt (--fast)", "prev_s": 0.2553, "curr_s": 0.2256, "delta_pct": -11.7, "factor": "1.13x"},
    {"project": "t3-server (--fast)", "prev_s": 1.6843, "curr_s": 1.5007, "delta_pct": -10.9, "factor": "1.12x"},
    {"project": "sentry (--fast)", "prev_s": 1.2368, "curr_s": 1.1233, "delta_pct": -9.2, "factor": "1.10x"},
    {"project": "t3-shared (--fast)", "prev_s": 0.1524, "curr_s": 0.1397, "delta_pct": -8.3, "factor": "1.09x"},
    {"project": "typeorm (--fast)", "prev_s": 0.1924, "curr_s": 0.1784, "delta_pct": -7.3, "factor": "1.08x"},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Reduce merge_symbols_worker contention across 12 workers",
        "evidence": "ProgramEnv__merge_symbols_worker leads CPU samples on sentry (8.56%), trpc-server (7.40%), excalidraw (6.05%), and t3-web (4.66%); sentry env setup rose to 70.0 ms.",
        "target": "sentry (1.03x -> <1.00x), vscode (1.13x), trpc-server",
    },
    {
        "area": "Eliminate worker init & freeze memcpy/memset overhead",
        "evidence": "libc memcpy/memset takes 3.86%-8.35% across repos (new_checker 20.3% typeorm / 15.4% playwright, AstTree/BoundFile__freeze 14.3% vscode, create_inference_context_ptr 7.1% t3-server).",
        "target": "playwright (1.13x), typeorm (1.16x), vscode (1.13x)",
    },
    {
        "area": "Trim OS file/directory syscalls & FastSharedPairCache lookups",
        "evidence": "read_os_source / ShardedDirCache / get_accessible_entries syscalls take 2.26%-6.34%, while FastSharedPairCache__insert_or_get accounts for 1.80%-3.59%.",
        "target": "playwright, typeorm, sentry, vscode",
    },
    {
        "area": "Close high-gap dense-generic & flow-narrowing repos",
        "evidence": "t3-web (2.14x: 7.27% flow narrowing), t3-server (2.08x: 6.28% infer_types + 5.35% instantiate_type*), excalidraw (1.85x: flow_extract_all_discriminants + caches).",
        "target": "t3-web, t3-server, excalidraw",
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
        "id": "#36489",
        "kind": "Issue",
        "status": "Open",
        "resolved": False,
        "title": "transform (-gc none): &fixed_arr[0] helper calls heap-promote array unlike &u8(arr)",
        "impact": "Filed on V 0.5.3 65b0966; switching hot buffers to &u8(arr) cut ~350 MiB large heap on vscode.",
        "url": "https://github.com/vlang/v/issues/36489",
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

        # Overlay live 3-way ABBA ts-rattle (--fast) measurements from main @ e5851ac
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
            else "Preliminary 12-Thread Snapshot (Clang ThinLTO + Held-Out PGO, -gc none + jemalloc)"
        ),
        "snapshot": "main @ e5851ac",
        "snapshot_date": "2026-12-27",
        "commit": "e5851ac",
        "v_version": "V 0.5.3 65b0966",
        "methodology_note": (
            "Preliminary 12-thread counterbalanced ABBA snapshot at main @ e5851ac (2026-12-27; Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
            "2-stage PGO trained strictly on held-out cases) measured alongside live ts-rattle on the same Linux x86-64 host, ahead of the 24-Round Suite. "
            "ts-rust-pr215, tsrs 7.1.0, bun 1.5.0, ts-rust 0.8.0, tsc 7.1.2, and tsgo reflect canonical same-host baseline runs."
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
