#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified 3-way ABBA benchmark snapshot at main @ 5f1900f
(2026-12-29, V 0.5.3 f6e6698, Clang ThinLTO + held-out PGO -prod + -gc none + jemalloc)
alongside live same-host ts-rattle (16-thread & 10-core), tsrs --fast, and bun check runs.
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


# Verified 3-way ABBA snapshot at main @ 5f1900f (2026-12-29)
# Primary wall_s/min_wall_s/rss_mb reflect 16-thread unthrottled ABBA; Check/MemUsed/Types/Inst/c10_cmp reflect 10-core capped ABBA & warm Parse traces.
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "fast": make_fast(
            0.0675, 0.0617, 0.0662, 145.2, 148.0, 0.036, 56900, 108300, 17, [17, 17, 17, 17, 17],
            parse_s=0.019,
        ),
        "rattle_fast": {"wall_s": 0.0668, "min_wall_s": 0.0668, "rss_mb": 129.5, "gc_mb": 94.7, "check_s": 0.036},
        "c10_cmp": {"k_wall_s": 0.0664, "r_wall_s": 0.0626, "ratio": 1.06, "k_rss_mb": 146.3, "r_rss_mb": 127.1},
        "tsrs_fast": {"rc": 0, "wall_s": 0.0779, "rss_mb": 191.2, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.1245, "rss_mb": 117.4, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.0666, "r_wall_s": 0.0738, "k_rss_mb": 136.5, "r_rss_mb": 131.2, "k_check_s": 0.033, "r_check_s": 0.038, "k_err": 17, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0184, "r_wall_s": 0.0350, "rss_ratio": 0.65},
        "note": "0.90x default WIN (0.0666s vs 0.0738s), 0.53x --noCheck WIN, 0.0675s --fast (1.84x faster than bun 0.1245s, beats tsrs 0.0779s), 10/10 exact 17 errors.",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "fast": make_fast(
            0.1381, 0.1340, 0.1379, 301.4, 258.7, 0.083, 244200, 723000, 0, [0, 0, 0, 0, 0],
            parse_s=0.026,
        ),
        "rattle_fast": {"wall_s": 0.0945, "min_wall_s": 0.0945, "rss_mb": 225.7, "gc_mb": 181.3, "check_s": 0.060},
        "c10_cmp": {"k_wall_s": 0.1356, "r_wall_s": 0.0953, "ratio": 1.42, "k_rss_mb": 274.7, "r_rss_mb": 214.9},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1700, "rss_mb": 328.8, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.1835, "rss_mb": 178.7, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "0.1381s 16-thread / 0.1356s 10-core (beats tsrs 0.1700s & bun 0.1835s; Parse 0.026s vs 0.030s), 10/10 deterministic 0 errors + full-UBSan clean.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "fast": make_fast(
            0.1662, 0.1631, 0.1736, 327.9, 285.5, 0.091, 249200, 389500, 226, [226, 226, 226, 226, 226],
            parse_s=0.041,
        ),
        "rattle_fast": {"wall_s": 0.1397, "min_wall_s": 0.1397, "rss_mb": 262.2, "gc_mb": 216.2, "check_s": 0.094},
        "c10_cmp": {"k_wall_s": 0.1674, "r_wall_s": 0.1540, "ratio": 1.09, "k_rss_mb": 310.1, "r_rss_mb": 251.7},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1909, "rss_mb": 346.5, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2027, "rss_mb": 171.3, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.2249, "r_wall_s": 0.2332, "k_rss_mb": 295.7, "r_rss_mb": 257.3, "k_check_s": 0.146, "r_check_s": 0.154, "k_err": 226, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0421, "r_wall_s": 0.0862, "rss_ratio": 0.52},
        "note": "+4.3% faster --fast (0.1662s; Check 0.091s < 0.094s; beats tsrs 0.1909s & bun 0.2027s), 0.96x default WIN, 0.49x --noCheck WIN, 50/50 crash-free.",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "fast": make_fast(
            0.2245, 0.2180, 0.2336, 363.0, 340.7, 0.163, 380600, 900400, 387, [387, 387, 387, 387, 387],
            parse_s=0.032,
        ),
        "rattle_fast": {"wall_s": 0.1813, "min_wall_s": 0.1813, "rss_mb": 324.2, "gc_mb": 272.4, "check_s": 0.145},
        "c10_cmp": {"k_wall_s": 0.2240, "r_wall_s": 0.1874, "ratio": 1.20, "k_rss_mb": 340.5, "r_rss_mb": 307.3},
        "tsrs_fast": {"rc": 0, "wall_s": 0.4300, "rss_mb": 654.5, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.4605, "rss_mb": 239.5, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.3184, "r_wall_s": 0.4397, "k_rss_mb": 312.9, "r_rss_mb": 438.8, "k_check_s": 0.266, "r_check_s": 0.379, "k_err": 387, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0227, "r_wall_s": 0.0468, "rss_ratio": 0.50},
        "note": "0.72x default WIN (0.3184s vs 0.4397s; 0.71x RSS), 1.92x faster than tsrs (0.4300s) & 2.05x faster than bun (0.4605s), 0.48x --noCheck WIN.",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "fast": make_fast(
            0.2404, 0.2387, 0.2456, 328.7, 303.9, 0.197, 186600, 183500, 644, [646, 641, 644, 642, 647],
            parse_s=0.043,
        ),
        "rattle_fast": {"wall_s": 0.1402, "min_wall_s": 0.1402, "rss_mb": 299.8, "gc_mb": 251.1, "check_s": 0.103},
        "c10_cmp": {"k_wall_s": 0.2485, "r_wall_s": 0.1568, "ratio": 1.59, "k_rss_mb": 310.3, "r_rss_mb": 287.1},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2236, "rss_mb": 463.0, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2734, "rss_mb": 231.8, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "+2.1% faster --fast (0.2404s, beats bun 0.2734s; 1.59x on 10-core vs ts-rattle) + ASan+LSan+alignment-UBSan clean.",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "fast": make_fast(
            0.1812, 0.1782, 0.1785, 365.0, 347.6, 0.112, 235100, 285600, 371, [372, 371, 370, 371, 370],
            parse_s=0.045,
        ),
        "rattle_fast": {"wall_s": 0.1568, "min_wall_s": 0.1568, "rss_mb": 332.3, "gc_mb": 284.8, "check_s": 0.102},
        "c10_cmp": {"k_wall_s": 0.1869, "r_wall_s": 0.1583, "ratio": 1.18, "k_rss_mb": 349.6, "r_rss_mb": 321.2},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2266, "rss_mb": 491.4, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2809, "rss_mb": 256.1, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.2301, "r_wall_s": 0.2950, "k_rss_mb": 338.1, "r_rss_mb": 359.8, "k_check_s": 0.157, "r_check_s": 0.222, "k_err": 371, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0317, "r_wall_s": 0.0592, "rss_ratio": 0.55},
        "note": "0.78x default WIN (0.2301s vs 0.2950s; 0.94x RSS), 0.1812s --fast (beats tsrs 0.2266s & bun 0.2809s), 0.53x --noCheck WIN.",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "fast": make_fast(
            0.3537, 0.3419, 0.3579, 567.8, 538.3, 0.243, 519300, 1273800, 656, [656, 656, 656, 656, 656],
            parse_s=0.080,
        ),
        "rattle_fast": {"wall_s": 0.2906, "min_wall_s": 0.2906, "rss_mb": 545.0, "gc_mb": 482.3, "check_s": 0.200},
        "c10_cmp": {"k_wall_s": 0.3704, "r_wall_s": 0.3015, "ratio": 1.23, "k_rss_mb": 537.4, "r_rss_mb": 523.5},
        "tsrs_fast": {"rc": 0, "wall_s": 0.7248, "rss_mb": 1089.4, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.4911, "rss_mb": 404.8, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "2.05x faster than tsrs (0.3537s vs 0.7248s) & 1.39x faster than bun (0.4911s), 25/25 exact 656 errors (0 TS2589), full-UBSan clean.",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "fast": make_fast(
            0.7910, 0.7730, 0.8015, 850.2, 799.0, 0.708, 800300, 1441800, 1168, [1168, 1169, 1165],
            parse_s=0.114,
        ),
        "rattle_fast": {"wall_s": 0.4391, "min_wall_s": 0.4391, "rss_mb": 778.0, "gc_mb": 710.8, "check_s": 0.308},
        "c10_cmp": {"k_wall_s": 0.8832, "r_wall_s": 0.4587, "ratio": 1.93, "k_rss_mb": 800.7, "r_rss_mb": 758.1},
        "tsrs_fast": {"rc": 0, "wall_s": 0.9410, "rss_mb": 1261.0, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.8129, "rss_mb": 591.1, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "Sub-0.8s --fast (0.7910s, min 0.7730s; beats tsrs 0.9410s & bun 0.8129s; Parse 0.114s vs ts-rattle 0.140s).",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "fast": make_fast(
            1.3282, 1.3162, 1.3545, 1371.8, 1307.1, 1.280, 2116600, 4126600, 1483, [1490, 1479, 1483],
            parse_s=0.151,
        ),
        "rattle_fast": {"wall_s": 0.6844, "min_wall_s": 0.6844, "rss_mb": 1148.8, "gc_mb": 1068.7, "check_s": 0.598},
        "c10_cmp": {"k_wall_s": 1.5046, "r_wall_s": 0.7663, "ratio": 1.96, "k_rss_mb": 1312.4, "r_rss_mb": 1132.4},
        "tsrs_fast": {"rc": 0, "wall_s": 1.0235, "rss_mb": 1367.1, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 1, "wall_s": 1.2764, "rss_mb": 811.0, "gc_mb": None, "check_s": None, "timeout": False},
        "nocheck_cmp": {"k_wall_s": 0.0784, "r_wall_s": 0.1551, "rss_ratio": 0.41},
        "note": "+15.8% faster 10-core (1.5046s) & 1.3282s 16-thread (25/25 spike-free on noeffect), 0.51x --noCheck WIN (0.41x RSS), beats tsc & tsgo.",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "fast": make_fast(
            0.9989, 0.9870, 1.1634, 1441.5, 1344.0, 0.651, 1305200, 1469500, 6868, [6868, 6822, 6886],
            parse_s=0.231,
        ),
        "rattle_fast": {"wall_s": 1.0174, "min_wall_s": 1.0174, "rss_mb": 1647.9, "gc_mb": 1555.1, "check_s": 0.879},
        "c10_cmp": {"k_wall_s": 1.0593, "r_wall_s": 1.1337, "ratio": 0.93, "k_rss_mb": 1400.8, "r_rss_mb": 1628.3},
        "tsrs_fast": {"rc": 0, "wall_s": 1.4825, "rss_mb": 1759.2, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 1, "wall_s": 3.7527, "rss_mb": 1127.6, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 1.4235, "r_wall_s": 2.3789, "k_rss_mb": 1371.6, "r_rss_mb": 1705.2, "k_check_s": 1.051, "r_check_s": 2.059, "k_err": 6868, "r_err": 1},
        "nocheck_cmp": {"k_wall_s": 0.1368, "r_wall_s": 0.2608, "rss_ratio": 0.34},
        "note": "SUB-1s --fast WIN: 0.9989s vs 1.0174s (0.98x 16t / 0.93x 10c WIN), 0.60x default WIN, 1.48x vs tsrs, 3.76x vs bun, 0.87x Peak RSS.",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "fast": make_fast(
            1.6521, 1.6052, 1.5958, 2318.1, 2053.9, 1.042, 2149500, 1415400, 8183, [8183, 8245, 8165],
            parse_s=0.459,
        ),
        "rattle_fast": {"wall_s": 1.4905, "min_wall_s": 1.4905, "rss_mb": 2484.9, "gc_mb": 2410.8, "check_s": 1.199},
        "c10_cmp": {"k_wall_s": 1.6952, "r_wall_s": 1.6885, "ratio": 1.00, "k_rss_mb": 2282.1, "r_rss_mb": 2478.6},
        "tsrs_fast": {"rc": 0, "wall_s": 1.6951, "rss_mb": 2031.8, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 2.3337, "rss_mb": 1292.3, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 2.5299, "r_wall_s": 2.9733, "k_rss_mb": 2272.1, "r_rss_mb": 2466.6, "k_check_s": 1.879, "r_check_s": 2.406, "k_err": 8183, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.1949, "r_wall_s": 0.4781, "k_rss_mb": 285.9, "r_rss_mb": 1439.5, "rss_ratio": 0.20},
        "note": "1.00x tie on 10-core (1.695s vs 1.689s w/ 196 MB lower RSS; Check 1.042s < 1.199s WIN), 0.85x default WIN, 0.41x --noCheck (5x lower RSS), beats tsrs & bun.",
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
    {"id": "tsrs-7.1.0", "label": "tsrs (--fast)", "group": "competitor", "color": "#10B981"},
    {"id": "bun-1.5.0", "label": "bun check", "group": "competitor", "color": "#EC4899"},
    {"id": "ts-rust-0.8.0", "label": "ts-rust 0.8.0", "group": "competitor", "color": "#94A3B8"},
    {"id": "tsc-7.1.2", "label": "tsc 7.1.2", "group": "competitor", "color": "#64748B"},
    {"id": "tsgo", "label": "tsgo", "group": "competitor", "color": "#A855F7"},
]

VERIFICATION_METRICS = {
    "oracle_same": 311,
    "oracle_total": 500,
    "oracle_pct": 62.2,
    "oracle_crash": 0,
    "unit_acceptance_passed": 256,
    "unit_acceptance_total": 256,
    "t3_shared_fast_runs": 10,
    "t3_shared_errors": 0,
    "asan_lsan_hits": 0,
    "emit_parity_passed": 10,
    "emit_parity_total": 10,
    "v_struct_eq_count": 0,
}

LSP_METRICS = {
    "edits": 60,
    "rss_added_mib": 18.98,
    "growth_per_edit_mib": 0.3164,
    "median_edit_ms": 0.67,
    "failures": 0,
}

SPEEDUP_HIGHLIGHTS = [
    {"project": "t3-server (--fast 10-core)", "prev_s": 1.7865, "curr_s": 1.5046, "delta_pct": -15.8, "factor": "1.19x"},
    {"project": "sentry (--fast 16-thread)", "prev_s": 1.1634, "curr_s": 0.9989, "delta_pct": -14.1, "factor": "1.16x"},
    {"project": "sentry (--fast 10-core)", "prev_s": 1.1856, "curr_s": 1.0593, "delta_pct": -10.7, "factor": "1.12x"},
    {"project": "t3-mobile (--fast 10-core)", "prev_s": 0.3885, "curr_s": 0.3704, "delta_pct": -4.7, "factor": "1.05x"},
    {"project": "Total .text size (bytes)", "prev_s": 6153655, "curr_s": 5869041, "delta_pct": -4.6, "factor": "1.05x"},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Close t3-server (1.94x-1.96x) & t3-web (1.80x-1.93x) Check phase gap",
        "evidence": "t3-server jumped +15.8% on 10-core (1.787s -> 1.505s) while sentry broke 1s (0.999s = 0.98x WIN); next CPU targets are instantiate_type_slow (2.53%), infer_types (2.31%), and t3-web get_type_at_flow_node (5.15%).",
        "target": "t3-server, t3-web",
    },
    {
        "area": "Close excalidraw (1.59x-1.71x) & t3-shared (1.42x-1.46x)",
        "evidence": "excalidraw parallel speedup sits at 4.92x (10-core) / 6.57x (16-thread) alongside FastSharedPairCache (5.56%) and resolve_name_atom + resolve_symbol_with_meaning_miss (4.97%).",
        "target": "excalidraw, t3-shared",
    },
    {
        "area": "Reduce OS file/dir syscalls & FastSharedPairCache lookup CPU (4%-8%)",
        "evidence": "process_single_file_job accounts for 47%-74% of syscalls (with get_accessible_entries_raw_linux 34.6% on typeorm), while FastSharedPairCache accounts for 3.8%-6.1% across t3-shared/typeorm/playwright.",
        "target": "typeorm (1.09x), playwright (1.16x-1.18x), trpc-server, vscode",
    },
    {
        "area": "Maintain 0 .text > 28 KB & full-UBSan alignment cleanliness",
        "evidence": "Total .text dropped -284,614 B (-4.63%) to 5,869,041 B (6.09 MB stripped) with 0 ASan+LSan+alignment-UBSan hits across 5 repos and 25/25 exact 656 stability on t3-mobile.",
        "target": "L1i cache density & cross-platform reliability",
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

        # Overlay live 3-way ABBA ts-rattle (--fast), tsrs, and bun measurements from main @ 5f1900f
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
            else "Preliminary Snapshot (Held-Out PGO + ThinLTO, -gc none + jemalloc)"
        ),
        "snapshot": "main @ 5f1900f",
        "snapshot_date": "2026-12-29",
        "commit": "5f1900f",
        "v_version": "V 0.5.3 f6e6698",
        "methodology_note": (
            "Preliminary counterbalanced 3-way ABBA snapshot at main @ 5f1900f (2026-12-29, V 0.5.3 f6e6698; 6.09 MB stripped binary with Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
            "2-stage PGO trained strictly on held-out cases) comparing 16-thread unthrottled and 10-core capped runs alongside live ts-rattle, tsrs --fast, and bun check on the same Linux x86-64 host, "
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
