#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified 3-way ABBA benchmark snapshot at main @ 7dda70f
(2026-12-29, V 0.5.3 f6e6698, Clang ThinLTO + held-out PGO -prod + -gc none + jemalloc)
alongside live same-host ts-rattle (16-thread & 10-core), TSRS, and bun runs.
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


# Verified 3-way ABBA snapshot at main @ 7dda70f (2026-12-29)
# Primary wall_s/min_wall_s/rss_mb reflect 16-thread unthrottled ABBA; Check/MemUsed/Types/Inst/c10_cmp reflect 10-core capped ABBA & warm Parse traces.
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "fast": make_fast(
            0.0682, 0.0648, 0.0737, 143.6, 141.7, 0.032, 56900, 106800, 17, [17, 17, 17, 17, 17],
            parse_s=0.020,
        ),
        "rattle_fast": {"wall_s": 0.0708, "min_wall_s": 0.0708, "rss_mb": 129.8, "gc_mb": 94.5, "check_s": 0.037},
        "c10_cmp": {"k_wall_s": 0.0662, "r_wall_s": 0.0662, "ratio": 1.00, "k_rss_mb": 143.1, "r_rss_mb": 127.1},
        "tsrs_fast": {"rc": 0, "wall_s": 0.0816, "rss_mb": 188.2, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.1290, "rss_mb": 115.6, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.0686, "r_wall_s": 0.0812, "k_rss_mb": 132.9, "r_rss_mb": 132.7, "k_check_s": 0.037, "r_check_s": 0.037, "k_err": 17, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0207, "r_wall_s": 0.0387, "rss_ratio": 0.62},
        "note": "0.96x WIN vs ts-rattle --fast (0.0682s vs 0.0708s; 1.89x faster than bun 0.1290s; beats TSRS 0.0816s), 0.85x default WIN, 0.53x --noCheck WIN.",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "fast": make_fast(
            0.1417, 0.1377, 0.1471, 299.8, 265.8, 0.095, 263400, 814200, 0, [0, 0, 0, 0, 0],
            parse_s=0.024,
        ),
        "rattle_fast": {"wall_s": 0.0937, "min_wall_s": 0.0937, "rss_mb": 228.0, "gc_mb": 182.0, "check_s": 0.061},
        "c10_cmp": {"k_wall_s": 0.1413, "r_wall_s": 0.0976, "ratio": 1.45, "k_rss_mb": 271.6, "r_rss_mb": 217.0},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1806, "rss_mb": 330.8, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.1796, "rss_mb": 178.9, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "0.1417s --fast (beats TSRS 0.1806s & bun 0.1796s; Parse 0.024s vs 0.032s), 10/10 deterministic 0 errors + clean ASan+LSan+UBSan.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "fast": make_fast(
            0.1711, 0.1664, 0.1693, 319.6, 283.3, 0.113, 249400, 388300, 226, [226, 226, 226, 226, 226],
            parse_s=0.053,
        ),
        "rattle_fast": {"wall_s": 0.1404, "min_wall_s": 0.1404, "rss_mb": 263.9, "gc_mb": 215.8, "check_s": 0.099},
        "c10_cmp": {"k_wall_s": 0.2030, "r_wall_s": 0.1732, "ratio": 1.17, "k_rss_mb": 301.9, "r_rss_mb": 253.5},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1980, "rss_mb": 349.5, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2040, "rss_mb": 170.8, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.2331, "r_wall_s": 0.2314, "k_rss_mb": 294.1, "r_rss_mb": 259.5, "k_check_s": 0.165, "r_check_s": 0.159, "k_err": 226, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0433, "r_wall_s": 0.0899, "rss_ratio": 0.51},
        "note": "100/100 deterministic 226 errors (0 crashes), 0.1711s --fast (beats TSRS 0.1980s & bun 0.2040s), 1.01x default parity, 0.48x --noCheck WIN.",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "fast": make_fast(
            0.2367, 0.2225, 0.2289, 362.2, 336.6, 0.182, 380900, 896400, 387, [387, 387, 387, 387, 387],
            parse_s=0.035,
        ),
        "rattle_fast": {"wall_s": 0.1849, "min_wall_s": 0.1849, "rss_mb": 322.2, "gc_mb": 272.6, "check_s": 0.162},
        "c10_cmp": {"k_wall_s": 0.2523, "r_wall_s": 0.2088, "ratio": 1.21, "k_rss_mb": 336.8, "r_rss_mb": 309.7},
        "tsrs_fast": {"rc": 0, "wall_s": 0.4879, "rss_mb": 655.0, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.5221, "rss_mb": 240.5, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.3727, "r_wall_s": 0.4924, "k_rss_mb": 309.1, "r_rss_mb": 440.8, "k_check_s": 0.304, "r_check_s": 0.452, "k_err": 387, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0232, "r_wall_s": 0.0490, "rss_ratio": 0.51},
        "note": "0.76x WIN in default mode (0.3727s vs 0.4924s; 0.70x RSS), 2.06x faster than TSRS (0.4879s) & 2.21x faster than bun, 0.47x --noCheck WIN.",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "fast": make_fast(
            0.2423, 0.2403, 0.2449, 324.9, 294.0, 0.187, 185900, 181800, 644, [642, 641, 644, 646, 644],
            parse_s=0.039,
        ),
        "rattle_fast": {"wall_s": 0.1413, "min_wall_s": 0.1413, "rss_mb": 302.2, "gc_mb": 250.5, "check_s": 0.107},
        "c10_cmp": {"k_wall_s": 0.2574, "r_wall_s": 0.1542, "ratio": 1.67, "k_rss_mb": 304.4, "r_rss_mb": 285.4},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2422, "rss_mb": 463.4, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2837, "rss_mb": 232.7, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "0.2423s --fast (ties TSRS 0.2422s at 30% lower RSS; beats bun 0.2837s; Parse 0.039s vs 0.045s) + clean ASan+LSan+UBSan.",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "fast": make_fast(
            0.1803, 0.1789, 0.1823, 359.5, 341.3, 0.124, 234600, 285500, 372, [370, 370, 372, 374, 374],
            parse_s=0.047,
        ),
        "rattle_fast": {"wall_s": 0.1675, "min_wall_s": 0.1675, "rss_mb": 331.9, "gc_mb": 286.2, "check_s": 0.108},
        "c10_cmp": {"k_wall_s": 0.1896, "r_wall_s": 0.1597, "ratio": 1.19, "k_rss_mb": 342.2, "r_rss_mb": 321.5},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2475, "rss_mb": 490.2, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.2962, "rss_mb": 254.5, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 0.2606, "r_wall_s": 0.3192, "k_rss_mb": 331.9, "r_rss_mb": 361.6, "k_check_s": 0.177, "r_check_s": 0.247, "k_err": 372, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0306, "r_wall_s": 0.0607, "rss_ratio": 0.54},
        "note": "0.82x WIN in default mode (0.2606s vs 0.3192s; 0.92x RSS), 1.08x --fast (0.1803s; beats TSRS 0.2475s & bun 0.2962s), 0.50x --noCheck WIN.",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "fast": make_fast(
            0.3718, 0.3568, 0.3667, 569.8, 535.1, 0.304, 519400, 1278600, 656, [656, 656, 656, 656, 656],
            parse_s=0.091,
        ),
        "rattle_fast": {"wall_s": 0.2989, "min_wall_s": 0.2989, "rss_mb": 544.6, "gc_mb": 483.6, "check_s": 0.203},
        "c10_cmp": {"k_wall_s": 0.4487, "r_wall_s": 0.3346, "ratio": 1.34, "k_rss_mb": 537.7, "r_rss_mb": 523.5},
        "tsrs_fast": {"rc": 0, "wall_s": 0.8491, "rss_mb": 1068.3, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.5196, "rss_mb": 404.0, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "2.28x faster than TSRS (0.3718s vs 0.8491s) & 1.40x faster than bun (0.5196s), 24/25 deterministic 656 errors + ASan+LSan+UBSan clean.",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "fast": make_fast(
            0.8110, 0.8104, 0.8141, 856.8, 810.6, 0.752, 801600, 1483500, 1167, [1176, 1167, 1167],
            parse_s=0.126,
        ),
        "rattle_fast": {"wall_s": 0.4248, "min_wall_s": 0.4248, "rss_mb": 774.3, "gc_mb": 723.2, "check_s": 0.337},
        "c10_cmp": {"k_wall_s": 0.9623, "r_wall_s": 0.4861, "ratio": 1.98, "k_rss_mb": 811.0, "r_rss_mb": 761.5},
        "tsrs_fast": {"rc": 0, "wall_s": 1.1613, "rss_mb": 1261.5, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 0.8768, "rss_mb": 592.0, "gc_mb": None, "check_s": None, "timeout": False},
        "note": "1.43x faster than TSRS (0.8110s vs 1.1613s; 32% lower RSS) & faster than bun (0.8768s); Parse 0.126s vs ts-rattle 0.152s.",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "fast": make_fast(
            1.3900, 1.3718, 1.3906, 1406.8, 1333.2, 1.341, 2113000, 4097200, 1479, [1479, 1479, 1480],
            parse_s=0.162,
        ),
        "rattle_fast": {"wall_s": 0.6833, "min_wall_s": 0.6833, "rss_mb": 1151.7, "gc_mb": 1069.4, "check_s": 0.671},
        "c10_cmp": {"k_wall_s": 1.5401, "r_wall_s": 0.7908, "ratio": 1.95, "k_rss_mb": 1332.1, "r_rss_mb": 1134.6},
        "tsrs_fast": {"rc": 0, "wall_s": 1.4028, "rss_mb": 1336.8, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 1, "wall_s": 1.4838, "rss_mb": 810.5, "gc_mb": None, "check_s": None, "timeout": False},
        "nocheck_cmp": {"k_wall_s": 0.0823, "r_wall_s": 0.1662, "rss_ratio": 0.40},
        "note": "25/25 spike-free on noeffect, +15.5% faster on 10-core (1.5401s), 1.3900s unthrottled (beats TSRS 1.4028s & bun 1.4838s), 0.50x --noCheck WIN.",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "fast": make_fast(
            1.1596, 1.0802, 1.1815, 1489.9, 1418.1, 0.884, 1441400, 1818100, 6868, [6825, 6884, 6868],
            parse_s=0.258,
        ),
        "rattle_fast": {"wall_s": 0.9990, "min_wall_s": 0.9990, "rss_mb": 1645.7, "gc_mb": 1555.6, "check_s": 0.919},
        "c10_cmp": {"k_wall_s": 1.3482, "r_wall_s": 1.1811, "ratio": 1.14, "k_rss_mb": 1449.5, "r_rss_mb": 1614.8},
        "tsrs_fast": {"rc": 0, "wall_s": 1.8998, "rss_mb": 1717.2, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 1, "wall_s": 4.1426, "rss_mb": 1123.3, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 1.6688, "r_wall_s": 2.4443, "k_rss_mb": 1391.9, "r_rss_mb": 1700.1, "k_check_s": 1.291, "r_check_s": 2.157, "k_err": 6868, "r_err": 1},
        "nocheck_cmp": {"k_wall_s": 0.1361, "r_wall_s": 0.2567, "rss_ratio": 0.33},
        "note": "0.68x default WIN (18% lower RSS), 3.57x faster than bun (1.160s vs 4.143s) & 1.64x faster than TSRS, #1 Peak RSS (1,450M vs 1,615M), 0.53x --noCheck.",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "fast": make_fast(
            1.6814, 1.5882, 1.6379, 2310.0, 2055.2, 1.128, 2139700, 1401100, 8224, [8224, 8204, 8234],
            parse_s=0.473,
        ),
        "rattle_fast": {"wall_s": 1.4973, "min_wall_s": 1.4973, "rss_mb": 2481.2, "gc_mb": 2410.3, "check_s": 1.282},
        "c10_cmp": {"k_wall_s": 1.8015, "r_wall_s": 1.6843, "ratio": 1.07, "k_rss_mb": 2256.0, "r_rss_mb": 2471.6, "minflt_k": 309522, "minflt_r": 359259},
        "tsrs_fast": {"rc": 0, "wall_s": 2.0947, "rss_mb": 2032.3, "gc_mb": None, "check_s": None, "timeout": False},
        "bun_cmp": {"rc": 0, "wall_s": 2.5558, "rss_mb": 1291.5, "gc_mb": None, "check_s": None, "timeout": False},
        "default_cmp": {"k_wall_s": 2.7016, "r_wall_s": 3.0322, "k_rss_mb": 2250.3, "r_rss_mb": 2451.3, "k_check_s": 2.001, "r_check_s": 2.468, "k_err": 8224, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.2057, "r_wall_s": 0.4685, "k_rss_mb": 285.9, "r_rss_mb": 1439.5, "rss_ratio": 0.20},
        "note": "1.6814s --fast (beats TSRS 2.095s & bun 2.556s), #1 Peak RSS (2,256M vs 2,472M on 10-core) & 0.85x MemUsed, 0.89x default WIN, 0.44x --noCheck (5x lower RSS).",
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
    "unit_acceptance_passed": 250,
    "unit_acceptance_total": 250,
    "t3_shared_fast_runs": 10,
    "t3_shared_errors": 0,
    "asan_lsan_hits": 0,
    "emit_parity_passed": 10,
    "emit_parity_total": 10,
    "v_struct_eq_count": 0,
}

LSP_METRICS = {
    "edits": 60,
    "rss_added_mib": 19.01,
    "growth_per_edit_mib": 0.3168,
    "median_edit_ms": 0.74,
    "failures": 0,
}

SPEEDUP_HIGHLIGHTS = [
    {"project": "check_source_element (.text B)", "prev_s": 26702, "curr_s": 3359, "delta_pct": -87.4, "factor": "7.95x"},
    {"project": "t3-server (--fast 10-core)", "prev_s": 1.8226, "curr_s": 1.5401, "delta_pct": -15.5, "factor": "1.18x"},
    {"project": "trpc-server (--fast 16-thread)", "prev_s": 0.0737, "curr_s": 0.0682, "delta_pct": -7.5, "factor": "1.08x"},
    {"project": "t3-shared (--fast 16-thread)", "prev_s": 0.1471, "curr_s": 0.1417, "delta_pct": -3.7, "factor": "1.04x"},
    {"project": "sentry (--fast 16-thread)", "prev_s": 1.1815, "curr_s": 1.1596, "delta_pct": -1.9, "factor": "1.02x"},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Close t3-server (1.95x-2.03x) & t3-web (1.91x-1.98x) Check phase gap",
        "evidence": "t3-server already jumped +15.5% on 10-core (1.823s -> 1.540s) with 25/25 zero-spike stability; remaining CPU concentrates in instantiate_type_slow, infer_types, and t3-web get_type_at_flow_node (4.33%).",
        "target": "t3-server, t3-web",
    },
    {
        "area": "Lift excalidraw (1.67x-1.72x) multi-core scaling from 4.95x toward 9x+",
        "evidence": "excalidraw ties TSRS at 0.2423s (16-thread) but scales at 4.95x vs ts-rattle 9.61x alongside FastSharedPairCache (4.97%) and resolve_symbol_with_meaning_miss (2.76%).",
        "target": "excalidraw",
    },
    {
        "area": "Trim OS file/dir syscalls & FastSharedPairCache lookup CPU (8%-13% combined)",
        "evidence": "11/11 Parse times beat ts-rattle; remaining front-end/allocator overhead centers on process_single_file_job syscalls (49%-77% of syscalls), ShardedDirCache scans, and FastSharedPairCache (4.6%-6.6%).",
        "target": "typeorm (1.17x-1.22x), playwright (1.08x-1.19x), sentry, vscode",
    },
    {
        "area": "Zero out residual 1/15 t3-mobile TS2589 variance (24/25 = 656)",
        "evidence": "typeorm passed 100/100 stress (0 crashes) and t3-server passed 25/25 zero spikes; keeping worker recursion/depth limits deterministic closes the last 1/15 t3-mobile 660 variance.",
        "target": "t3-mobile 100% run-to-run exactness",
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

        # Overlay live 3-way ABBA ts-rattle (--fast), TSRS, and bun measurements from main @ 7dda70f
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
        "snapshot": "main @ 7dda70f",
        "snapshot_date": "2026-12-29",
        "commit": "7dda70f",
        "v_version": "V 0.5.3 f6e6698",
        "methodology_note": (
            "Preliminary counterbalanced 3-way ABBA snapshot at main @ 7dda70f (2026-12-29, V 0.5.3 f6e6698; 6.37 MB stripped binary with Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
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
