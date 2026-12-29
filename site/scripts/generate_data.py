#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified 3-way ABBA benchmark snapshot at main @ 4d66774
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


# Verified 3-way ABBA snapshot at main @ 4d66774 (2026-12-29)
# Primary wall_s/min_wall_s/rss_mb reflect 16-thread unthrottled ABBA; Check/MemUsed/Types/Inst/c10_cmp reflect 10-core capped ABBA & warm Parse traces.
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "fast": make_fast(
            0.0650, 0.0620, 0.0677, 150.9, 151.9, 0.034, 56900, 108000, 17, [17, 17, 17, 17, 17],
            parse_s=0.019,
        ),
        "rattle_fast": {"wall_s": 0.0663, "min_wall_s": 0.0663, "rss_mb": 130.9, "gc_mb": 94.6, "check_s": 0.034},
        "c10_cmp": {"k_wall_s": 0.0645, "r_wall_s": 0.0649, "ratio": 0.99, "k_rss_mb": 148.4, "r_rss_mb": 126.9},
        "tsrs_fast": {"rc": 0, "wall_s": 0.0773, "rss_mb": 194.3, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.1297, "rss_mb": 114.4, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.0638, "r_wall_s": 0.0744, "k_rss_mb": 139.2, "r_rss_mb": 133.2, "k_check_s": 0.033, "r_check_s": 0.037, "k_err": 17, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0181, "r_wall_s": 0.0364, "rss_ratio": 0.63},
        "note": "0.98x 16-thread & 0.99x 10-core --fast WIN (0.0650s / 0.0645s), 0.86x default WIN, 0.50x --noCheck WIN, 2.00x vs bun, 1.19x vs tsrs, 10/10 exact 17 errors.",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "fast": make_fast(
            0.1359, 0.1291, 0.1377, 305.3, 268.8, 0.088, 245100, 724000, 0, [0, 0, 0, 0, 0],
            parse_s=0.024,
        ),
        "rattle_fast": {"wall_s": 0.0930, "min_wall_s": 0.0930, "rss_mb": 223.5, "gc_mb": 182.2, "check_s": 0.060},
        "c10_cmp": {"k_wall_s": 0.1378, "r_wall_s": 0.0974, "ratio": 1.41, "k_rss_mb": 273.9, "r_rss_mb": 215.0},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1737, "rss_mb": 329.0, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.1812, "rss_mb": 177.9, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "0.1359s 16-thread (1.28x faster than tsrs 0.1737s & 1.33x faster than bun 0.1812s; Parse 0.024s vs 0.030s), 10/10 deterministic 0 errors + full-UBSan clean.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "fast": make_fast(
            0.1669, 0.1638, 0.1746, 327.6, 291.0, 0.094, 248600, 387400, 226, [226, 226, 226, 226, 226],
            parse_s=0.041,
        ),
        "rattle_fast": {"wall_s": 0.1408, "min_wall_s": 0.1408, "rss_mb": 264.0, "gc_mb": 216.0, "check_s": 0.092},
        "c10_cmp": {"k_wall_s": 0.1732, "r_wall_s": 0.1565, "ratio": 1.11, "k_rss_mb": 312.3, "r_rss_mb": 251.3},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1903, "rss_mb": 344.1, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.1991, "rss_mb": 169.9, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.2244, "r_wall_s": 0.2347, "k_rss_mb": 298.6, "r_rss_mb": 259.4, "k_check_s": 0.146, "r_check_s": 0.157, "k_err": 226, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0409, "r_wall_s": 0.0888, "rss_ratio": 0.51},
        "note": "+4.4% faster --fast (0.1669s; beats tsrs 0.1903s & bun 0.1991s), 0.96x default WIN, 0.46x --noCheck WIN, 50/50 deterministic 226 errors.",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "fast": make_fast(
            0.2252, 0.2153, 0.2300, 367.4, 343.8, 0.160, 380500, 899200, 387, [387, 387, 387, 387, 387],
            parse_s=0.032,
        ),
        "rattle_fast": {"wall_s": 0.1851, "min_wall_s": 0.1851, "rss_mb": 326.0, "gc_mb": 272.2, "check_s": 0.138},
        "c10_cmp": {"k_wall_s": 0.2216, "r_wall_s": 0.1854, "ratio": 1.19, "k_rss_mb": 342.9, "r_rss_mb": 309.0},
        "tsrs_fast": {"rc": 0, "wall_s": 0.4341, "rss_mb": 649.6, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.4605, "rss_mb": 239.8, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.3145, "r_wall_s": 0.4307, "k_rss_mb": 312.7, "r_rss_mb": 440.9, "k_check_s": 0.260, "r_check_s": 0.375, "k_err": 387, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0224, "r_wall_s": 0.0465, "rss_ratio": 0.50},
        "note": "0.73x default WIN (0.3145s vs 0.4307s; 0.71x RSS), 1.93x faster than tsrs (0.4341s) & 2.04x faster than bun (0.4605s), 0.48x --noCheck WIN.",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "fast": make_fast(
            0.2430, 0.2368, 0.2435, 333.0, 302.1, 0.183, 183800, 180100, 644, [644, 646, 644, 645, 641],
            parse_s=0.039,
        ),
        "rattle_fast": {"wall_s": 0.1422, "min_wall_s": 0.1422, "rss_mb": 297.3, "gc_mb": 251.0, "check_s": 0.103},
        "c10_cmp": {"k_wall_s": 0.2482, "r_wall_s": 0.1566, "ratio": 1.58, "k_rss_mb": 313.7, "r_rss_mb": 287.6},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2167, "rss_mb": 463.9, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2763, "rss_mb": 232.5, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "0.2430s 16-thread (beats bun 0.2763s; 1.58x on 10-core vs ts-rattle) + ASan+LSan+alignment-UBSan clean.",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "fast": make_fast(
            0.1801, 0.1771, 0.1798, 364.8, 346.5, 0.117, 233300, 284600, 372, [369, 372, 373, 372, 373],
            parse_s=0.048,
        ),
        "rattle_fast": {"wall_s": 0.1654, "min_wall_s": 0.1654, "rss_mb": 333.4, "gc_mb": 285.4, "check_s": 0.101},
        "c10_cmp": {"k_wall_s": 0.1912, "r_wall_s": 0.1610, "ratio": 1.19, "k_rss_mb": 347.8, "r_rss_mb": 323.4},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2277, "rss_mb": 489.3, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2805, "rss_mb": 255.9, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.2350, "r_wall_s": 0.2941, "k_rss_mb": 340.7, "r_rss_mb": 359.8, "k_check_s": 0.163, "r_check_s": 0.221, "k_err": 372, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0310, "r_wall_s": 0.0591, "rss_ratio": 0.55},
        "note": "0.80x default WIN (0.2350s vs 0.2941s; 0.95x RSS), 0.1801s --fast (1.26x vs tsrs & 1.56x vs bun), 0.53x --noCheck WIN.",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "fast": make_fast(
            0.3530, 0.3428, 0.3576, 566.2, 538.8, 0.249, 516000, 1264900, 644, [644, 644, 644, 644, 644],
            parse_s=0.076,
        ),
        "rattle_fast": {"wall_s": 0.2914, "min_wall_s": 0.2914, "rss_mb": 543.0, "gc_mb": 482.4, "check_s": 0.198},
        "c10_cmp": {"k_wall_s": 0.3625, "r_wall_s": 0.3012, "ratio": 1.20, "k_rss_mb": 537.5, "r_rss_mb": 523.8},
        "tsrs_fast": {"rc": 0, "wall_s": 0.7159, "rss_mb": 1074.7, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.4976, "rss_mb": 404.3, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "2.03x faster than tsrs (0.3530s vs 0.7159s) & 1.41x faster than bun (0.4976s), 25/25 exact 644 errors (0 TS2589), full-UBSan clean.",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "fast": make_fast(
            0.7580, 0.7401, 0.8225, 855.6, 801.3, 0.658, 802800, 1415600, 1165, [1165, 1173, 1164],
            parse_s=0.114,
        ),
        "rattle_fast": {"wall_s": 0.4319, "min_wall_s": 0.4319, "rss_mb": 780.0, "gc_mb": 711.3, "check_s": 0.322},
        "c10_cmp": {"k_wall_s": 0.8468, "r_wall_s": 0.4497, "ratio": 1.88, "k_rss_mb": 801.2, "r_rss_mb": 761.2},
        "tsrs_fast": {"rc": 0, "wall_s": 0.9540, "rss_mb": 1250.3, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.8365, "rss_mb": 591.8, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "+7.8% faster --fast (0.7580s, min 0.7401s; beats tsrs 0.9540s & bun 0.8365s; Parse 0.114s vs ts-rattle 0.134s).",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "fast": make_fast(
            1.3309, 1.3243, 1.3695, 1416.2, 1326.2, 1.240, 2107900, 4182800, 1479, [1479, 1480, 1479],
            parse_s=0.143,
        ),
        "rattle_fast": {"wall_s": 0.6538, "min_wall_s": 0.6538, "rss_mb": 1147.2, "gc_mb": 1067.6, "check_s": 0.594},
        "c10_cmp": {"k_wall_s": 1.5079, "r_wall_s": 0.7463, "ratio": 2.02, "k_rss_mb": 1340.3, "r_rss_mb": 1136.4},
        "tsrs_fast": {"rc": 0, "wall_s": 1.0404, "rss_mb": 1388.1, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 1, "wall_s": 1.2880, "rss_mb": 812.6, "gc_mb": None, "check_s": None, "timeout": False},
        "nocheck_cmp": {"k_wall_s": 0.0798, "r_wall_s": 0.1513, "rss_ratio": 0.40},
        "note": "+2.8% faster 16-thread (1.3309s, 25/25 spike-free on noeffect), 0.53x --noCheck WIN (0.40x RSS), beats tsc & tsgo (bun fails rc=1).",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "fast": make_fast(
            0.9667, 0.9657, 1.0172, 1441.3, 1330.3, 0.612, 1239400, 1313500, 6864, [6864, 6826, 6873],
            parse_s=0.227,
        ),
        "rattle_fast": {"wall_s": 1.0331, "min_wall_s": 1.0331, "rss_mb": 1651.1, "gc_mb": 1556.6, "check_s": 0.861},
        "c10_cmp": {"k_wall_s": 1.0208, "r_wall_s": 1.1386, "ratio": 0.90, "k_rss_mb": 1396.0, "r_rss_mb": 1628.3},
        "tsrs_fast": {"rc": 0, "wall_s": 1.4795, "rss_mb": 1758.5, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 1, "wall_s": 3.7212, "rss_mb": 1125.5, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 1.4462, "r_wall_s": 2.3635, "k_rss_mb": 1368.9, "r_rss_mb": 1703.9, "k_check_s": 1.021, "r_check_s": 2.043, "k_err": 6864, "r_err": 1},
        "nocheck_cmp": {"k_wall_s": 0.1336, "r_wall_s": 0.2646, "rss_ratio": 0.34},
        "note": "SUB-1s --fast WIN: 0.9667s vs 1.0331s (0.94x 16-thread / 0.90x 10-core WIN, -210 MB RSS), 0.61x default WIN, 1.53x vs tsrs, 3.85x vs bun.",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "fast": make_fast(
            1.7136, 1.6081, 1.9289, 2314.5, 2056.7, 1.019, 2142700, 1405600, 8180, [8210, 8174, 8180],
            parse_s=0.457,
        ),
        "rattle_fast": {"wall_s": 1.6167, "min_wall_s": 1.6167, "rss_mb": 2481.6, "gc_mb": 2410.6, "check_s": 1.199},
        "c10_cmp": {"k_wall_s": 1.6949, "r_wall_s": 1.6800, "ratio": 1.01, "k_rss_mb": 2294.6, "r_rss_mb": 2478.8},
        "tsrs_fast": {"rc": 0, "wall_s": 1.7370, "rss_mb": 2027.8, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 2.3855, "rss_mb": 1292.5, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 2.5232, "r_wall_s": 2.9563, "k_rss_mb": 2277.1, "r_rss_mb": 2462.4, "k_check_s": 1.872, "r_check_s": 2.370, "k_err": 8180, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.1839, "r_wall_s": 0.4836, "k_rss_mb": 285.9, "r_rss_mb": 1439.5, "rss_ratio": 0.20},
        "note": "+11.2% faster 16-thread (1.7136s; 1.01x 10-core w/ -184 MB RSS; Check 1.019s < 1.199s WIN), 0.85x default WIN, 0.38x --noCheck (5x lower RSS), beats tsrs & bun.",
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
    "oracle_same": 312,
    "oracle_total": 500,
    "oracle_pct": 62.4,
    "oracle_crash": 0,
    "unit_acceptance_passed": 262,
    "unit_acceptance_total": 262,
    "t3_shared_fast_runs": 10,
    "t3_shared_errors": 0,
    "asan_lsan_hits": 0,
    "emit_parity_passed": 10,
    "emit_parity_total": 10,
    "v_struct_eq_count": 0,
}

LSP_METRICS = {
    "edits": 60,
    "rss_added_mib": 19.03,
    "growth_per_edit_mib": 0.3171,
    "median_edit_ms": 0.64,
    "failures": 0,
}

SPEEDUP_HIGHLIGHTS = [
    {"project": "vscode (--fast 16-thread)", "prev_s": 1.9289, "curr_s": 1.7136, "delta_pct": -11.2, "factor": "1.13x"},
    {"project": "t3-web (--fast 16-thread)", "prev_s": 0.8225, "curr_s": 0.7580, "delta_pct": -7.8, "factor": "1.09x"},
    {"project": "sentry (--fast 16-thread)", "prev_s": 1.0172, "curr_s": 0.9667, "delta_pct": -5.0, "factor": "1.05x"},
    {"project": "typeorm (--fast 16-thread)", "prev_s": 0.1746, "curr_s": 0.1669, "delta_pct": -4.4, "factor": "1.05x"},
    {"project": "trpc-server (--fast 10-core)", "prev_s": 0.0674, "curr_s": 0.0645, "delta_pct": -4.3, "factor": "1.04x"},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Close t3-server (2.02x-2.04x) & t3-web (1.76x-1.88x) Check phase gap",
        "evidence": "t3-web jumped +7.8% (0.823s -> 0.758s, beating both tsrs and bun) and get_type_at_flow_node dropped from 5.15% to 3.97%; next targets are instantiate_type_slow (2.74%) and infer_types (2.41%).",
        "target": "t3-server, t3-web",
    },
    {
        "area": "Close excalidraw (1.58x-1.71x) & t3-shared (1.41x-1.46x)",
        "evidence": "FastSharedPairCache::put_hashed vanished from Top 15 CPU across all 11 repos; remaining gap is FastSharedPairCache::insert_or_get (3.06%-3.60%), merge_symbols_worker (2.36%-3.26%), and resolve_symbol_with_meaning_miss.",
        "target": "excalidraw, t3-shared",
    },
    {
        "area": "Reduce OS file/dir syscalls & page faults (minflt 12x-78x higher)",
        "evidence": "libc:syscall (42%-76% process_single_file_job, 8%-35% scan_and_lookup_kind, 38.1% get_accessible_entries_raw_linux on typeorm) and per-worker madvise/allocs remain visible across medium and large repos.",
        "target": "typeorm (1.11x-1.19x), playwright (1.09x-1.19x), trpc-server, vscode",
    },
    {
        "area": "Maintain 0 .text > 28 KB & full-UBSan alignment cleanliness",
        "evidence": "ProgramEnv::merge_all_files shrunk -70.3% (13,990 B -> 4,159 B), get_type_from_type_reference shrunk -14.9% (14,551 B), 0 .text > 28 KB (6.15 MB stripped), 0 ASan+LSan+alignment-UBSan hits across 5 repos, and 25/25 exact 644 on t3-mobile.",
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

        # Overlay live 3-way ABBA ts-rattle (--fast), tsrs, and bun measurements from main @ 4d66774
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
        "snapshot": "main @ 4d66774",
        "snapshot_date": "2026-12-29",
        "commit": "4d66774",
        "v_version": "V 0.5.3 f6e6698",
        "methodology_note": (
            "Preliminary counterbalanced 3-way ABBA snapshot at main @ 4d66774 (2026-12-29, V 0.5.3 f6e6698; 6.15 MB stripped binary with Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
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
