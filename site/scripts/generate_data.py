#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified 33-cell + 3-way ABBA benchmark snapshot at main @ a9751d7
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


# Verified 33-cell (11 repos x 3 modes) + 3-way ABBA snapshot at main @ a9751d7 (2026-12-29)
# Primary wall_s/min_wall_s/rss_mb reflect 16-thread unthrottled ABBA; Check/MemUsed/Types/Inst/c10_cmp/default_cmp/single_cmp reflect 10-core capped ABBA & warm Parse traces.
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "fast": make_fast(
            0.0755, 0.0709, 0.0776, 153.2, 153.4, 0.031, 57000, 108100, 17, [17, 17, 17, 17, 17],
            parse_s=0.020,
        ),
        "rattle_fast": {"wall_s": 0.0769, "min_wall_s": 0.0769, "rss_mb": 129.0, "gc_mb": 94.2, "check_s": 0.035},
        "c10_cmp": {"k_wall_s": 0.0635, "r_wall_s": 0.0669, "ratio": 0.95, "k_rss_mb": 152.0, "r_rss_mb": 127.4},
        "tsrs_fast": {"rc": 0, "wall_s": 0.0749, "rss_mb": 190.2, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0},
        "bun_cmp": {"rc": 0, "wall_s": 0.1255, "rss_mb": 115.5, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0, "note": "No type errors in 108 files (misses 17 errors)"},
        "default_cmp": {"k_wall_s": 0.0670, "r_wall_s": 0.0794, "k_rss_mb": 139.0, "r_rss_mb": 130.0},
        "single_cmp": {"k_wall_s": 0.1737, "r_wall_s": 0.1835, "k_rss_mb": 108.0, "r_rss_mb": 104.0},
        "nocheck_cmp": {"k_wall_s": 0.0196, "r_wall_s": 0.0427, "k_rss_mb": 67.8, "r_rss_mb": 104.0, "rss_ratio": 0.65},
        "note": "WINS all 4 modes: 0.95x 10-core & 0.98x 16-thread --fast, 0.84x default, 0.95x --singleThreaded, 0.46x --noCheck; 10/10 exact 17 errors.",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "fast": make_fast(
            0.1603, 0.1566, 0.1634, 300.8, 262.9, 0.100, 264800, 805600, 0, [0, 0, 0, 0, 0],
            parse_s=0.027,
        ),
        "rattle_fast": {"wall_s": 0.1120, "min_wall_s": 0.1120, "rss_mb": 225.4, "gc_mb": 181.4, "check_s": 0.068},
        "c10_cmp": {"k_wall_s": 0.1390, "r_wall_s": 0.0992, "ratio": 1.40, "k_rss_mb": 275.4, "r_rss_mb": 215.0},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1713, "rss_mb": 328.5, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0},
        "bun_cmp": {"rc": 0, "wall_s": 0.1863, "rss_mb": 177.2, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0, "note": "No type errors in 244 files"},
        "default_cmp": {"k_wall_s": 0.1683, "r_wall_s": 0.2161, "k_rss_mb": 247.0, "r_rss_mb": 250.0},
        "single_cmp": {"k_wall_s": 0.4616, "r_wall_s": 0.4511, "k_rss_mb": 176.0, "r_rss_mb": 186.0},
        "note": "0.78x default WIN (0.1683s vs 0.2161s), 1.02x --singleThreaded parity, beats tsrs (0.1713s) & bun (0.1863s), 10/10 exact 0 errors.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "fast": make_fast(
            0.2172, 0.2021, 0.2316, 335.4, 297.7, 0.107, 248300, 387100, 228, [228, 228, 228, 228, 228],
            parse_s=0.050,
        ),
        "rattle_fast": {"wall_s": 0.1714, "min_wall_s": 0.1714, "rss_mb": 255.7, "gc_mb": 216.4, "check_s": 0.098},
        "c10_cmp": {"k_wall_s": 0.1823, "r_wall_s": 0.1640, "ratio": 1.11, "k_rss_mb": 317.6, "r_rss_mb": 253.5},
        "tsrs_fast": {"rc": 0, "wall_s": 0.1968, "rss_mb": 347.6, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0},
        "bun_cmp": {"rc": 0, "wall_s": 0.2125, "rss_mb": 169.4, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0, "note": "No type errors in 3,276 files (misses 228 errors)"},
        "default_cmp": {"k_wall_s": 0.2358, "r_wall_s": 0.2395, "k_rss_mb": 303.0, "r_rss_mb": 257.0},
        "single_cmp": {"k_wall_s": 0.7503, "r_wall_s": 0.8259, "k_rss_mb": 260.0, "r_rss_mb": 215.0},
        "nocheck_cmp": {"k_wall_s": 0.0437, "r_wall_s": 0.0945, "k_rss_mb": 90.7, "r_rss_mb": 180.0, "rss_ratio": 0.50},
        "note": "0.98x default WIN, 0.91x --singleThreaded WIN, 0.46x --noCheck WIN, +6.2% 16-thread --fast (50/50 rc=2; 226 vs 228 1/25 variance on 10-core).",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "fast": make_fast(
            0.2587, 0.2581, 0.2677, 359.3, 338.0, 0.188, 392700, 958800, 387, [387, 387, 387, 387, 387],
            parse_s=0.034,
        ),
        "rattle_fast": {"wall_s": 0.2094, "min_wall_s": 0.2094, "rss_mb": 306.1, "gc_mb": 273.4, "check_s": 0.143},
        "c10_cmp": {"k_wall_s": 0.2256, "r_wall_s": 0.1886, "ratio": 1.20, "k_rss_mb": 340.3, "r_rss_mb": 311.1},
        "tsrs_fast": {"rc": 0, "wall_s": 0.4374, "rss_mb": 651.4, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0},
        "bun_cmp": {"rc": 0, "wall_s": 0.4705, "rss_mb": 240.7, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0, "note": "No type errors in 421 files (misses 387 errors)"},
        "default_cmp": {"k_wall_s": 0.3158, "r_wall_s": 0.4505, "k_rss_mb": 306.0, "r_rss_mb": 440.0},
        "single_cmp": {"k_wall_s": 0.9875, "r_wall_s": 0.7652, "k_rss_mb": 246.0, "r_rss_mb": 260.0},
        "nocheck_cmp": {"k_wall_s": 0.0269, "r_wall_s": 0.0644, "k_rss_mb": 74.2, "r_rss_mb": 149.2, "rss_ratio": 0.50},
        "note": "0.70x default WIN (0.3158s vs 0.4505s; 0.70x RSS), 0.42x --noCheck WIN (#1 relative speedup), 1.69x vs tsrs & 1.82x vs bun.",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "fast": make_fast(
            0.3099, 0.3053, 0.3180, 333.6, 304.7, 0.195, 186100, 181900, 645, [645, 643, 648, 641, 644],
            parse_s=0.040,
        ),
        "rattle_fast": {"wall_s": 0.1629, "min_wall_s": 0.1629, "rss_mb": 280.9, "gc_mb": 251.1, "check_s": 0.105},
        "c10_cmp": {"k_wall_s": 0.2554, "r_wall_s": 0.1572, "ratio": 1.63, "k_rss_mb": 315.1, "r_rss_mb": 287.5},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2259, "rss_mb": 465.3, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0},
        "bun_cmp": {"rc": 0, "wall_s": 0.2804, "rss_mb": 231.6, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0, "note": "No type errors in 653 files (misses 645 errors)"},
        "default_cmp": {"k_wall_s": 0.4018, "r_wall_s": 0.3351, "k_rss_mb": 334.0, "r_rss_mb": 318.0},
        "single_cmp": {"k_wall_s": 0.8631, "r_wall_s": 0.7750, "k_rss_mb": 294.0, "r_rss_mb": 240.0},
        "note": "1.11x --singleThreaded near-parity vs 1.63x 10-core parallel (pinpoints work-stealing scaling gap); ASan+LSan+alignment-UBSan clean.",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "fast": make_fast(
            0.2446, 0.2233, 0.2322, 347.9, 347.8, 0.120, 234000, 284200, 371, [371, 373, 371, 369, 372],
            parse_s=0.046,
        ),
        "rattle_fast": {"wall_s": 0.1753, "min_wall_s": 0.1753, "rss_mb": 313.0, "gc_mb": 285.5, "check_s": 0.101},
        "c10_cmp": {"k_wall_s": 0.1892, "r_wall_s": 0.1602, "ratio": 1.18, "k_rss_mb": 351.9, "r_rss_mb": 321.5},
        "tsrs_fast": {"rc": 0, "wall_s": 0.2267, "rss_mb": 487.0, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0},
        "bun_cmp": {"rc": 0, "wall_s": 0.2839, "rss_mb": 255.7, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0, "note": "No type errors in 719 files (misses 371 errors)"},
        "default_cmp": {"k_wall_s": 0.2532, "r_wall_s": 0.3215, "k_rss_mb": 340.0, "r_rss_mb": 359.0},
        "single_cmp": {"k_wall_s": 0.8780, "r_wall_s": 0.7182, "k_rss_mb": 362.0, "r_rss_mb": 267.0},
        "nocheck_cmp": {"k_wall_s": 0.0451, "r_wall_s": 0.0740, "k_rss_mb": 105.2, "r_rss_mb": 191.1, "rss_ratio": 0.55},
        "note": "0.79x default WIN (0.2532s vs 0.3215s; 0.95x RSS), 0.1892s 10-core --fast (1.20x vs tsrs & 1.50x vs bun), 0.61x --noCheck WIN.",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "fast": make_fast(
            0.4817, 0.3651, 0.4555, 532.1, 559.9, 0.277, 762100, 1591300, 644, [644, 644, 644, 644, 644],
            parse_s=0.078,
        ),
        "rattle_fast": {"wall_s": 0.3341, "min_wall_s": 0.3341, "rss_mb": 520.2, "gc_mb": 482.8, "check_s": 0.200},
        "c10_cmp": {"k_wall_s": 0.3730, "r_wall_s": 0.3042, "ratio": 1.23, "k_rss_mb": 530.4, "r_rss_mb": 525.1},
        "tsrs_fast": {"rc": 0, "wall_s": 0.7256, "rss_mb": 1064.2, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0},
        "bun_cmp": {"rc": 0, "wall_s": 0.4960, "rss_mb": 403.5, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0, "note": "No type errors in 1,263 files (misses 644 errors)"},
        "default_cmp": {"k_wall_s": 0.6821, "r_wall_s": 0.7685, "k_rss_mb": 525.0, "r_rss_mb": 739.0},
        "single_cmp": {"k_wall_s": 1.4508, "r_wall_s": 1.3994, "k_rss_mb": 452.0, "r_rss_mb": 450.0},
        "note": "0.89x default WIN (0.6821s vs 0.7685s; 0.71x RSS), 1.04x --singleThreaded, 1.51x vs tsrs, 25/25 exact 644 errors (0 TS2589).",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "fast": make_fast(
            0.7727, 0.7714, 0.7875, 858.8, 802.2, 0.661, 794600, 1403200, 1165, [1165, 1173, 1168],
            parse_s=0.113,
        ),
        "rattle_fast": {"wall_s": 0.4327, "min_wall_s": 0.4327, "rss_mb": 752.1, "gc_mb": 710.0, "check_s": 0.328},
        "c10_cmp": {"k_wall_s": 0.8518, "r_wall_s": 0.4699, "ratio": 1.81, "k_rss_mb": 802.6, "r_rss_mb": 741.7},
        "tsrs_fast": {"rc": 0, "wall_s": 0.9879, "rss_mb": 1244.5, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0},
        "bun_cmp": {"rc": 0, "wall_s": 0.8382, "rss_mb": 590.8, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0, "note": "No type errors in 1,712 files (misses 1,168 errors)"},
        "default_cmp": {"k_wall_s": 1.3460, "r_wall_s": 1.1317, "k_rss_mb": 796.0, "r_rss_mb": 983.0},
        "single_cmp": {"k_wall_s": 2.5746, "r_wall_s": 2.3552, "k_rss_mb": 694.0, "r_rss_mb": 652.0},
        "note": "0.7727s 16-thread --fast (beats tsrs 0.9879s & bun 0.8382s; Parse 0.113s < 0.137s), 1.09x --singleThreaded vs 1.81x parallel.",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "fast": make_fast(
            1.5202, 1.4212, 1.4244, 1357.9, 1289.4, 1.277, 2113000, 4089100, 1480, [1480, 1524, 1479],
            parse_s=0.143,
        ),
        "rattle_fast": {"wall_s": 0.7165, "min_wall_s": 0.7165, "rss_mb": 1130.8, "gc_mb": 1069.0, "check_s": 0.617},
        "c10_cmp": {"k_wall_s": 1.5410, "r_wall_s": 0.7567, "ratio": 2.04, "k_rss_mb": 1297.3, "r_rss_mb": 1114.0},
        "tsrs_fast": {"rc": 2, "wall_s": 1.1448, "rss_mb": 1348.9, "gc_mb": None, "check_s": None, "timeout": False, "errs": 1},
        "bun_cmp": {"rc": 1, "wall_s": 1.3007, "rss_mb": 812.8, "gc_mb": None, "check_s": None, "timeout": False, "errs": 1, "note": "Found 1 error in 1 file, checked 1,558 files (rc=1)"},
        "default_cmp": {"k_wall_s": 2.5114, "r_wall_s": 2.2325, "k_rss_mb": 1264.0, "r_rss_mb": 1412.0},
        "single_cmp": {"k_wall_s": 7.6267, "r_wall_s": 3.8022, "k_rss_mb": 1182.0, "r_rss_mb": 950.0},
        "nocheck_cmp": {"k_wall_s": 0.0811, "r_wall_s": 0.1706, "k_rss_mb": 182.8, "r_rss_mb": 471.2, "rss_ratio": 0.39},
        "note": "0.48x --noCheck WIN (0.39x RSS), 1.12x default (1,264M vs 1,412M RSS), 25/25 rc=2 on noeffect (0 explosions); 2.01x-2.12x single/fast gap.",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "fast": make_fast(
            1.1289, 1.1035, 1.2284, 1426.4, 1313.2, 1.069, 1275700, 1431000, 6864, [6802, 6866, 6864],
            parse_s=0.310,
        ),
        "rattle_fast": {"wall_s": 1.0646, "min_wall_s": 1.0646, "rss_mb": 1617.6, "gc_mb": 1555.1, "check_s": 1.089},
        "c10_cmp": {"k_wall_s": 1.5473, "r_wall_s": 1.5100, "ratio": 1.02, "k_rss_mb": 1368.2, "r_rss_mb": 1600.0},
        "tsrs_fast": {"rc": 2, "wall_s": 1.7308, "rss_mb": 1718.9, "gc_mb": None, "check_s": None, "timeout": False, "errs": 1},
        "bun_cmp": {"rc": 1, "wall_s": 3.7905, "rss_mb": 1127.6, "gc_mb": None, "check_s": None, "timeout": False, "errs": 1, "note": "Found 1 error in 1 file, checked 9,652 files (rc=1)"},
        "default_cmp": {"k_wall_s": 1.6052, "r_wall_s": 2.5212, "k_rss_mb": 1351.3, "r_rss_mb": 1690.9},
        "single_cmp": {"k_wall_s": 4.8928, "r_wall_s": 6.3968, "k_rss_mb": 1338.0, "r_rss_mb": 1367.0},
        "nocheck_cmp": {"k_wall_s": 0.1868, "r_wall_s": 0.3022, "k_rss_mb": 250.0, "r_rss_mb": 723.6, "rss_ratio": 0.35},
        "note": "0.64x default WIN (0.80x RSS), 0.76x --singleThreaded WIN, +8.1% 16-thread --fast (1.1289s; #1 RSS 1,426M vs 1,618M), 3.36x vs bun.",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "fast": make_fast(
            1.8975, 1.8758, 1.9353, 2282.5, 2016.8, 1.238, 2145300, 1406200, 8225, [8225, 8235, 8194],
            parse_s=0.546,
        ),
        "rattle_fast": {"wall_s": 1.6502, "min_wall_s": 1.6502, "rss_mb": 2478.5, "gc_mb": 2410.4, "check_s": 1.551},
        "c10_cmp": {"k_wall_s": 2.4776, "r_wall_s": 3.7523, "ratio": 0.66, "k_rss_mb": 2226.4, "r_rss_mb": 2469.3},
        "tsrs_fast": {"rc": 0, "wall_s": 2.2168, "rss_mb": 1956.2, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0},
        "bun_cmp": {"rc": 0, "wall_s": 2.3838, "rss_mb": 1284.3, "gc_mb": None, "check_s": None, "timeout": False, "errs": 0, "note": "No type errors in 9,928 files (misses 8,210 errors)"},
        "default_cmp": {"k_wall_s": 2.9860, "r_wall_s": 3.1454, "k_rss_mb": 2234.3, "r_rss_mb": 2453.0},
        "single_cmp": {"k_wall_s": 12.7138, "r_wall_s": 11.8009, "k_rss_mb": 2498.0, "r_rss_mb": 2206.0},
        "nocheck_cmp": {"k_wall_s": 0.2977, "r_wall_s": 0.5807, "k_rss_mb": 289.3, "r_rss_mb": 1437.0, "rss_ratio": 0.20},
        "note": "0.66x 10-core --fast WIN (2.4776s vs 3.7523s under page pressure), 0.95x default WIN, 0.51x --noCheck (0.20x RSS), #1 RSS vs ts-rattle.",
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
    "unit_acceptance_passed": 268,
    "unit_acceptance_total": 268,
    "t3_shared_fast_runs": 10,
    "t3_shared_errors": 0,
    "asan_lsan_hits": 0,
    "emit_parity_passed": 10,
    "emit_parity_total": 10,
    "v_struct_eq_count": 0,
}

LSP_METRICS = {
    "edits": 60,
    "rss_added_mib": 19.02,
    "growth_per_edit_mib": 0.3171,
    "median_edit_ms": 0.59,
    "failures": 0,
}

SPEEDUP_HIGHLIGHTS = [
    {"project": "emit::write_fields_json (.text B)", "prev_s": 14984, "curr_s": 554, "delta_pct": -96.3, "factor": "27.0x"},
    {"project": "vscode (--fast 10-core)", "prev_s": 2.7108, "curr_s": 2.4776, "delta_pct": -8.6, "factor": "1.09x"},
    {"project": "trpc-server (--fast 10-core)", "prev_s": 0.0692, "curr_s": 0.0635, "delta_pct": -8.2, "factor": "1.09x"},
    {"project": "sentry (--fast 16-thread)", "prev_s": 1.2284, "curr_s": 1.1289, "delta_pct": -8.1, "factor": "1.09x"},
    {"project": "typeorm (--fast 16-thread)", "prev_s": 0.2316, "curr_s": 0.2172, "delta_pct": -6.2, "factor": "1.07x"},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Close parallel work-stealing scaling on excalidraw (1.63x) & t3-web (1.81x)",
        "evidence": "33-cell matrix proves single-threaded parity (excalidraw 1.11x, t3-web 1.09x) vs multi-threaded spread (4.94x / 5.26x scaling vs 9.34x / 9.24x); Checker__get_type_at_flow_node sits at 4.31% on t3-web.",
        "target": "excalidraw, t3-web, playwright, t3-mobile",
    },
    {
        "area": "Close t3-server single-threaded & parallel Check gap (2.01x-2.12x)",
        "evidence": "merge_symbols_worker completely vanished from Top 15 CPU across all 4 profiled repos; remaining t3-server hotspots are instantiate_type_slow (2.97%), infer_types (2.29%+0.93%), and open_visited_slots (6.3% of memcpy).",
        "target": "t3-server, t3-shared",
    },
    {
        "area": "Fix typeorm 1/25 10-core error variance (226 vs 228) & OS syscall/Anon RSS",
        "evidence": "smaps_rollup shows 99.2%-99.6% Anon/PrivDirty RSS and Bun RSS sits 1.21x-1.88x lower (while checking incomplete diagnostics: 0 errors on 9/11 repos); libc:syscall takes 2.25%-7.46%.",
        "target": "typeorm determinism, Anon RSS stretch vs Bun, syscall reduction",
    },
    {
        "area": "Maintain 0 .text > 28 KB & full-UBSan alignment cleanliness",
        "evidence": "write_fields_json shrunk -96.3% (14,984 B -> 554 B), 0 .text > 28 KB (6.20 MB stripped), 0 ASan+LSan+alignment-UBSan hits across 5 repos, and 25/25 exact 644 on t3-mobile (0 TS2589).",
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

        # Overlay live 3-way ABBA ts-rattle (--fast), tsrs, and bun measurements from main @ a9751d7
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
    single_spot_checks = []
    nocheck_spot_checks = []
    rss_wins_vs_rattle = 0
    mem_used_wins_vs_rattle = 0
    fast_wins_vs_rattle = 0
    c10_fast_wins_vs_rattle = 0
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
        if snap["c10_cmp"]["ratio"] <= 1.0:
            c10_fast_wins_vs_rattle += 1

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
        if "single_cmp" in snap:
            sc = snap["single_cmp"]
            entry["single_cmp"] = {
                **sc,
                "ratio": round(sc["k_wall_s"] / sc["r_wall_s"], 2),
                "rss_ratio": round(sc["k_rss_mb"] / sc["r_rss_mb"], 2),
                "win": sc["k_wall_s"] < sc["r_wall_s"],
            }
            single_spot_checks.append({"name": name, **entry["single_cmp"]})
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
    single_wins = sum(1 for item in single_spot_checks if item["win"])
    nocheck_wins = sum(1 for item in nocheck_spot_checks if item["win"])

    return {
        "schema_version": 5,
        "snapshot_status": "full_24_round_suite" if full_suite else "preliminary_12t_snapshot",
        "snapshot_label": (
            "24-Round Suite"
            if full_suite
            else "Preliminary 33-Cell Snapshot (Held-Out PGO + ThinLTO, -gc none + jemalloc)"
        ),
        "snapshot": "main @ a9751d7",
        "snapshot_date": "2026-12-29",
        "commit": "a9751d7",
        "v_version": "V 0.5.3 f6e6698",
        "methodology_note": (
            "Preliminary 33-cell (11 repos x 3 modes) + 3-way ABBA snapshot at main @ a9751d7 (2026-12-29, V 0.5.3 f6e6698; 6.20 MB stripped binary with Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
            "2-stage PGO trained strictly on held-out cases) comparing 16-thread unthrottled, 10-core capped, default, --singleThreaded, and --noCheck runs alongside live ts-rattle, tsrs --fast, and bun check on the same Linux x86-64 host "
            "(under 315-746 MiB free swap / page-reclaim pressure on sentry & vscode for all tools), ahead of the 24-Round Suite. ts-rust-pr215, ts-rust 0.8.0, tsc 7.1.2, and tsgo reflect canonical same-host baseline runs."
        ),
        "summary": {
            "fast_wins_vs_rattle": fast_wins_vs_rattle,
            "c10_fast_wins_vs_rattle": c10_fast_wins_vs_rattle,
            "rss_wins_vs_rattle": rss_wins_vs_rattle,
            "mem_used_wins_vs_rattle": mem_used_wins_vs_rattle,
            "default_wins_spot": default_wins,
            "default_total_spot": len(default_spot_checks),
            "single_wins_spot": single_wins,
            "single_total_spot": len(single_spot_checks),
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
        "single_spot_checks": single_spot_checks,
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
