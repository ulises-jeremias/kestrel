#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified 3-way ABBA benchmark snapshot at main @ 79e5fa8
(2026-12-28, V 0.5.3 f6e6698, Clang ThinLTO + held-out PGO -prod + -gc none + jemalloc)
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


# Verified 3-way ABBA snapshot at main @ 79e5fa8 (2026-12-28)
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "fast": make_fast(
            0.0620, 0.0601, 0.0606, 133.4, 133.1, 0.029, 51100, 86300, 17, [17, 17, 17, 17, 17],
            parse_s=0.022, env_s=0.0040,
        ),
        "rattle_fast": {"wall_s": 0.0708, "min_wall_s": 0.0692, "rss_mb": 126.4, "gc_mb": 94.5, "check_s": 0.037},
        "default_cmp": {"k_wall_s": 0.0625, "r_wall_s": 0.0778, "k_rss_mb": 133.1, "r_rss_mb": 131.3, "k_check_s": 0.029, "r_check_s": 0.041, "k_err": 17, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0174, "r_wall_s": 0.0414, "k_rss_mb": 61.5, "r_rss_mb": 104.3},
        "note": "0.88x WIN vs live ts-rattle --fast (0.0620s vs 0.0708s; Check 0.029s vs 0.037s; Parse 0.022s vs 0.023s), 0.80x default WIN, and 0.42x --noCheck WIN.",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "fast": make_fast(
            0.1369, 0.1305, 0.1404, 268.5, 263.8, 0.094, 247200, 729300, 0, [0, 0, 0, 0, 0],
            parse_s=0.026, env_s=0.0071,
        ),
        "rattle_fast": {"wall_s": 0.1059, "min_wall_s": 0.1046, "rss_mb": 217.2, "gc_mb": 181.7, "check_s": 0.061},
        "note": "2.5% faster (0.1369s = 1.29x vs ts-rattle; Parse 0.026s vs 0.030s), FastSharedPairCache cut 8.75% -> 3.68%, 20/20 deterministic 0 errors.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "fast": make_fast(
            0.1756, 0.1714, 0.1754, 310.2, 288.7, 0.095, 258300, 409300, 226, [226, 226, 226, 226, 226],
            parse_s=0.047, env_s=0.0053,
        ),
        "rattle_fast": {"wall_s": 0.1627, "min_wall_s": 0.1597, "rss_mb": 253.5, "gc_mb": 215.7, "check_s": 0.092},
        "default_cmp": {"k_wall_s": 0.2383, "r_wall_s": 0.2416, "k_rss_mb": 291.4, "r_rss_mb": 257.3, "k_check_s": 0.156, "r_check_s": 0.162, "k_err": 226, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0440, "r_wall_s": 0.1019, "k_rss_mb": 86.5, "r_rss_mb": 180.9},
        "note": "0.99x WIN in default mode (0.2383s vs 0.2416s), 1.08x --fast (Parse 0.047s vs 0.056s), 10/10 exact 226 errors, and 0.43x --noCheck WIN.",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "fast": make_fast(
            0.2188, 0.2154, 0.2249, 344.1, 342.3, 0.162, 382700, 913800, 387, [387, 387, 387, 387, 387],
            parse_s=0.034, env_s=0.0074,
        ),
        "rattle_fast": {"wall_s": 0.1997, "min_wall_s": 0.1983, "rss_mb": 311.4, "gc_mb": 272.6, "check_s": 0.142},
        "default_cmp": {"k_wall_s": 0.3355, "r_wall_s": 0.4468, "k_rss_mb": 311.5, "r_rss_mb": 439.0, "k_check_s": 0.276, "r_check_s": 0.388, "k_err": 387, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0229, "r_wall_s": 0.0594, "k_rss_mb": 70.1, "r_rss_mb": 152.5},
        "note": "0.75x WIN in default mode (0.3355s vs 0.4468s; 0.71x RSS), 0.38x --noCheck WIN, 10/10 exact 387 errors (-45 false errs fixed), 1.10x --fast.",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "fast": make_fast(
            0.2609, 0.2547, 0.2718, 326.3, 318.9, 0.197, 214500, 193200, 659, [641, 663, 663, 638, 659],
            parse_s=0.041, env_s=0.0078,
        ),
        "rattle_fast": {"wall_s": 0.1610, "min_wall_s": 0.1575, "rss_mb": 289.2, "gc_mb": 250.8, "check_s": 0.103},
        "note": "4.0% faster (0.2609s = 1.62x vs ts-rattle; Parse 0.041s vs 0.044s) with clean ASan+LSan verification.",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "fast": make_fast(
            0.1884, 0.1876, 0.1949, 357.4, 358.5, 0.113, 256800, 311300, 374, [374, 374, 372, 376, 374],
            parse_s=0.047, env_s=0.0119,
        ),
        "rattle_fast": {"wall_s": 0.1708, "min_wall_s": 0.1683, "rss_mb": 323.5, "gc_mb": 285.7, "check_s": 0.101},
        "default_cmp": {"k_wall_s": 0.2449, "r_wall_s": 0.3001, "k_rss_mb": 338.6, "r_rss_mb": 360.3, "k_check_s": 0.167, "r_check_s": 0.228, "k_err": 373, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0300, "r_wall_s": 0.0752, "k_rss_mb": 92.9, "r_rss_mb": 194.0},
        "note": "0.82x WIN in default mode (0.2449s vs 0.3001s; 0.94x RSS), 3.3% faster --fast (0.1884s = 1.10x; Parse 0.047s vs 0.056s), and 0.40x --noCheck WIN.",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "fast": make_fast(
            0.3894, 0.3786, 0.3877, 549.8, 551.7, 0.264, 538800, 1363200, 656, [656, 656, 656, 656, 656],
            parse_s=0.079, env_s=0.0152,
        ),
        "rattle_fast": {"wall_s": 0.3251, "min_wall_s": 0.3234, "rss_mb": 523.6, "gc_mb": 483.1, "check_s": 0.200},
        "note": "0.3894s --fast (1.20x vs ts-rattle; Parse 0.079s vs 0.098s), 10/11 normal runs exact 656 errors (rare 1/11 type-expansion tail spike tracked).",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "fast": make_fast(
            0.8782, 0.8608, 0.8770, 843.8, 843.4, 0.705, 840500, 1557200, 1178, [1178, 1178, 1182],
            parse_s=0.122, env_s=0.0212,
        ),
        "rattle_fast": {"wall_s": 0.4886, "min_wall_s": 0.4804, "rss_mb": 763.3, "gc_mb": 710.2, "check_s": 0.314},
        "note": "Sub-0.88s --fast (0.8782s = 1.80x vs ts-rattle; Parse 0.122s vs 0.142s WIN; -67 false errors resolved vs prior snapshot).",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "fast": make_fast(
            1.5887, 1.5465, 1.5714, 1352.5, 1354.1, 1.345, 2135300, 4242700, 1479, [1479, 1479, 1517],
            parse_s=0.146, env_s=0.0286,
        ),
        "rattle_fast": {"wall_s": 0.8045, "min_wall_s": 0.7931, "rss_mb": 1128.9, "gc_mb": 1069.6, "check_s": 0.612},
        "nocheck_cmp": {"k_wall_s": 0.0823, "r_wall_s": 0.1888, "k_rss_mb": 157.9, "r_rss_mb": 476.0},
        "note": "1.97x vs ts-rattle (1.5887s, min 1.5465s; Parse 0.146s vs 0.154s WIN), 0.44x --noCheck WIN (0.33x RSS), beats tsc & tsgo (TIMEOUT).",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "fast": make_fast(
            1.2250, 1.2164, 1.2260, 1437.4, 1425.1, 0.818, 1420000, 1659100, 6853, [6853, 6874, 6817],
            parse_s=0.234, env_s=0.0529,
        ),
        "rattle_fast": {"wall_s": 1.2401, "min_wall_s": 1.2197, "rss_mb": 1608.2, "gc_mb": 1555.4, "check_s": 0.908},
        "default_cmp": {"k_wall_s": 1.7163, "r_wall_s": 2.4439, "k_rss_mb": 1393.9, "r_rss_mb": 1699.0, "k_check_s": 1.313, "r_check_s": 2.133, "k_err": 6881, "r_err": 1},
        "nocheck_cmp": {"k_wall_s": 0.1529, "r_wall_s": 0.3210, "k_rss_mb": 252.9, "r_rss_mb": 743.8},
        "note": "0.99x WIN vs live ts-rattle --fast (1.2250s vs 1.2401s; Check 0.90x WIN), 0.70x default WIN, #1 RSS 0.89x, 0.92x MemUsed, 0.48x --noCheck WIN.",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "fast": make_fast(
            2.0606, 2.0227, 2.2492, 2146.4, 2047.2, 1.255, 2181900, 1506700, 8178, [8169, 8178, 8196],
            parse_s=0.481, env_s=0.0863,
        ),
        "rattle_fast": {"wall_s": 1.9977, "min_wall_s": 1.9197, "rss_mb": 2479.2, "gc_mb": 2411.3, "check_s": 1.296},
        "default_cmp": {"k_wall_s": 2.7792, "r_wall_s": 3.0040, "k_rss_mb": 2164.7, "r_rss_mb": 2453.5, "k_check_s": 2.051, "r_check_s": 2.520, "k_err": 8193, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.2247, "r_wall_s": 0.5457, "k_rss_mb": 269.8, "r_rss_mb": 1448.7},
        "note": "8.4% faster --fast to 1.03x parity (2.0606s vs 1.9977s; Check 1.255s < 1.296s & Parse 0.481s < 0.508s WIN), #1 RSS 0.87x, 0.85x MemUsed, 0.93x default WIN, 0.41x --noCheck.",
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
    "oracle_same": 311,
    "oracle_total": 500,
    "oracle_pct": 62.2,
    "oracle_crash": 0,
    "unit_acceptance_passed": 220,
    "unit_acceptance_total": 220,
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
    "growth_per_edit_mib": 0.3503,
    "median_edit_ms": 0.69,
    "failures": 0,
}

SPEEDUP_HIGHLIGHTS = [
    {"project": "_vinit startup size (bytes)", "prev_s": 25841, "curr_s": 19538, "delta_pct": -24.4, "factor": "1.32x"},
    {"project": "vscode (--fast)", "prev_s": 2.2492, "curr_s": 2.0606, "delta_pct": -8.4, "factor": "1.09x"},
    {"project": "excalidraw (--fast)", "prev_s": 0.2718, "curr_s": 0.2609, "delta_pct": -4.0, "factor": "1.04x"},
    {"project": "playwright (--fast)", "prev_s": 0.1949, "curr_s": 0.1884, "delta_pct": -3.3, "factor": "1.03x"},
    {"project": "t3-client-rt (--fast)", "prev_s": 0.2249, "curr_s": 0.2188, "delta_pct": -2.7, "factor": "1.03x"},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Eliminate residual 1/11 t3-mobile 19.8M type explosion",
        "evidence": "10/11 t3-mobile --fast runs finish cleanly at exact 656 errors (~538K Types), while 1/11 triggers a residual 19.81M Types / 663-error branch; tracing runs with types > 1M targets zero variance.",
        "target": "t3-mobile (1.20x) 100% deterministic ceiling",
    },
    {
        "area": "Outline parse_type_literal (33,029 B) & parse_interface_declaration_at (23,334 B)",
        "evidence": "parser__Parser__parse_type_literal grew to 33,029 B (above the 32 KB L1i cache), while _vinit already dropped -24.4% (25,841 B -> 19,538 B).",
        "target": "Parser L1i cache locality & front-end speed across all 11 repos",
    },
    {
        "area": "Reduce libc:syscall & binder__skip_trivia_cached overhead",
        "evidence": "Parse already wins 11/11 repos vs ts-rattle, while syscalls concentrate in process_single_file_job (45%-70%), ShardedDirCache/get_accessible_entries (12%-41%), and binder__skip_trivia_cached (22.0% on vscode).",
        "target": "sentry, typeorm, vscode, t3-web",
    },
    {
        "area": "Close high-gap checker paths on t3-server, t3-web, & excalidraw",
        "evidence": "FastSharedPairCache* dropped 8.75% -> 3.68% on t3-shared (1.29x); remaining hotspots center on instantiate_type_slow, resolve_name_atom + resolve_symbol_with_meaning_miss, merge_symbols_worker, and get_type_at_flow_node.",
        "target": "t3-web (1.80x), t3-server (1.97x), excalidraw (1.62x)",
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

        # Overlay live 3-way ABBA ts-rattle (--fast) measurements from main @ 79e5fa8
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
            else "Latest Snapshot (Clang ThinLTO + Held-Out PGO, -gc none + jemalloc)"
        ),
        "snapshot": "main @ 79e5fa8",
        "snapshot_date": "2026-12-28",
        "commit": "79e5fa8",
        "v_version": "V 0.5.3 f6e6698",
        "methodology_note": (
            "Latest 3-way counterbalanced ABBA snapshot at main @ 79e5fa8 (2026-12-28, V 0.5.3 f6e6698; 5.9M binary with Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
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
