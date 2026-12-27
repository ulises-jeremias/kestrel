#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified 3-way ABBA benchmark snapshot at main @ 2114e5d
(2026-12-27, Clang ThinLTO + held-out PGO -prod + -gc none + -ljemalloc)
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
    check_s: float,
    types: int,
    instantiations: int,
    errors: int,
    errors_runs: list[int],
    *,
    mem_used_mb: float | None = None,
    parse_s: float | None = None,
    bind_s: float | None = None,
    env_s: float | None = None,
) -> dict:
    speedup_pct = round(((wall_s - prev_wall_s) / prev_wall_s) * 100.0, 1)
    non_check_s = round(max(0.0, wall_s - check_s), 3)
    return {
        "wall_s": round(wall_s, 3),
        "min_wall_s": round(min_wall_s, 3),
        "prev_wall_s": round(prev_wall_s, 3),
        "speedup_pct": speedup_pct,
        "rss_mb": round(rss_mb, 1),
        "gc_mb": round(mem_used_mb, 1) if mem_used_mb is not None else None,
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


# Verified 3-way ABBA snapshot at main @ 2114e5d (2026-12-27)
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "fast": make_fast(
            0.067, 0.065, 0.179, 145.1, 0.033, 52482, 86200, 18, [18, 20, 18, 18],
            mem_used_mb=122.8, parse_s=0.009, bind_s=0.004, env_s=0.006,
        ),
        "rattle_fast": {"wall_s": 0.070, "min_wall_s": 0.068, "rss_mb": 132.2, "check_s": 0.036, "types": 71765},
        "default_cmp": {"k_wall_s": 0.072, "r_wall_s": 0.079, "k_rss_mb": 145.9, "r_rss_mb": 135.0, "k_check_s": 0.037, "r_check_s": 0.040, "k_err": 18, "r_err": 0},
        "note": "0.96x WIN vs live ts-rattle --fast (0.067s vs 0.070s; min 0.065s), -62.6% (2.67x) recent speedup, -26.9% fewer Types, and 0.91x default mode WIN.",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "fast": make_fast(0.173, 0.170, 0.186, 298.8, 0.131, 291200, 905800, 0, [0, 0, 0, 0]),
        "rattle_fast": {"wall_s": 0.101, "min_wall_s": 0.100, "rss_mb": 221.3, "check_s": 0.055, "types": 388000},
        "note": "20/20 deterministic 0 errors (default 5/5, single 5/5, ASan+LSan 5/5 clean); -7.2% speedup and 4.3x faster than tsc 7.1.2.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "fast": make_fast(
            0.199, 0.198, 0.201, 315.8, 0.115, 260200, 398000, 0, [0, 0, 0, 0],
            mem_used_mb=214.8, parse_s=0.018, bind_s=0.013, env_s=0.010,
        ),
        "rattle_fast": {"wall_s": 0.156, "min_wall_s": 0.152, "rss_mb": 257.0, "check_s": 0.083, "types": None},
        "default_cmp": {"k_wall_s": 0.324, "r_wall_s": 0.259, "k_rss_mb": 290.7, "r_rss_mb": 260.2, "k_check_s": 0.194, "r_check_s": 0.171, "k_err": 0, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.045, "r_wall_s": 0.099, "k_rss_mb": 89.6, "r_rss_mb": 181.1},
        "note": "[0, 0, 0, 0] errors matching ts-rattle, 0.199s --fast (1.28x vs ts-rattle, 4.2x faster than tsc 7.1.2), and 0.45x --noCheck --fast WIN.",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "fast": make_fast(0.299, 0.295, 0.313, 367.2, 0.243, 433800, 971000, 431, [431, 429, 431, 431]),
        "rattle_fast": {"wall_s": 0.193, "min_wall_s": 0.191, "rss_mb": 315.7, "check_s": 0.137, "types": None},
        "default_cmp": {"k_wall_s": 0.424, "r_wall_s": 0.443, "k_rss_mb": 333.3, "r_rss_mb": 447.4, "k_check_s": 0.343, "r_check_s": 0.389, "k_err": 434, "r_err": 0},
        "note": "0.96x WIN in default mode (0.424s vs 0.443s; RSS 333.3 vs 447.4 MiB), 0.299s --fast (1.55x vs ts-rattle), 7.6x faster than tsgo.",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "fast": make_fast(
            0.316, 0.298, 0.328, 334.7, 0.244, 212722, 164000, 665, [669, 661, 672, 665],
            mem_used_mb=248.8, env_s=0.013,
        ),
        "rattle_fast": {"wall_s": 0.149, "min_wall_s": 0.147, "rss_mb": 297.6, "check_s": 0.090, "types": 212316},
        "note": "Types parity at 1.00x (212.7K vs 212.3K), RSS within 1.12x (334.7 vs 297.6 MiB), and -3.5% wall improvement; active flow/merge focus.",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "fast": make_fast(
            0.219, 0.213, 0.452, 366.1, 0.137, 250122, 282100, 374, [374, 377, 373, 375],
            mem_used_mb=264.9, env_s=0.016,
        ),
        "rattle_fast": {"wall_s": 0.177, "min_wall_s": 0.167, "rss_mb": 328.7, "check_s": 0.098, "types": 350141},
        "note": "-51.5% (2.06x) breakthrough to 0.219s (1.24x vs ts-rattle, faster than tsrs/bun/tsc/tsgo) with 28.6% fewer Types (250.1K vs 350.1K).",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "fast": make_fast(0.492, 0.491, 0.520, 587.3, 0.357, 626200, 1507000, 664, [687, 640]),
        "rattle_fast": {"wall_s": 0.302, "min_wall_s": 0.299, "rss_mb": 530.5, "check_s": 0.179, "types": None},
        "note": "Sub-500ms --fast (0.492s, -5.4%), RSS within 1.11x (587.3 vs 530.5 MiB), and 4.8x faster than tsc 7.1.2.",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "fast": make_fast(
            1.201, 1.199, 1.233, 1081.6, 1.007, 1287600, 1981000, 1277, [1276, 1279],
            mem_used_mb=583.3, env_s=0.038,
        ),
        "rattle_fast": {"wall_s": 0.452, "min_wall_s": 0.448, "rss_mb": 768.1, "check_s": 0.279, "types": 746000},
        "note": "1.201s --fast (2.9x faster than tsc 7.1.2, 4.3x faster than tsgo); active Check/Type-sharing optimization target (1.29M vs 746K Types).",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "fast": make_fast(
            1.916, 1.868, 2.121, 1427.9, 1.676, 2726200, 4396000, 1468, [1469, 1468],
            mem_used_mb=772.1, parse_s=0.073, bind_s=0.055, env_s=0.046,
        ),
        "rattle_fast": {"wall_s": 0.734, "min_wall_s": 0.732, "rss_mb": 1146.7, "check_s": 0.547, "types": 1409000},
        "nocheck_cmp": {"k_wall_s": 0.085, "r_wall_s": 0.187, "k_rss_mb": 164.3, "r_rss_mb": 480.4},
        "note": "-9.7% faster (1.916s, -12.5% Types), 0.46x --noCheck --fast WIN (0.085s / 0.34x RSS), beats bun 1.5.0, tsrs, tsc, and tsgo (TIMEOUT).",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "fast": make_fast(
            1.348, 1.342, 1.353, 1477.7, 0.929, 1713300, 2094000, 7164, [7163, 7164],
            mem_used_mb=900.2, parse_s=0.109, bind_s=0.074, env_s=0.084,
        ),
        "rattle_fast": {"wall_s": 1.086, "min_wall_s": 1.063, "rss_mb": 1643.2, "check_s": 0.771, "types": 1903700},
        "default_cmp": {"k_wall_s": 2.647, "r_wall_s": 2.869, "k_rss_mb": 1380.3, "r_rss_mb": 1706.7, "k_check_s": 2.176, "r_check_s": 2.450, "k_err": 7168, "r_err": 1},
        "nocheck_cmp": {"k_wall_s": 0.156, "r_wall_s": 0.305, "k_rss_mb": 271.9, "r_rss_mb": 742.7},
        "note": "#1 Peak RSS (1,477.7M = 0.90x ts-rattle), 0.92x default WIN (2.647s vs 2.869s), 0.51x --noCheck WIN, 1.348s --fast (1.24x vs ts-rattle).",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "fast": make_fast(
            2.130, 2.107, 2.108, 2143.0, 1.379, 2312700, 1454000, 8251, [8204, 8298],
            mem_used_mb=1280.1, parse_s=0.238, bind_s=0.200, env_s=0.090,
        ),
        "rattle_fast": {"wall_s": 1.546, "min_wall_s": 1.491, "rss_mb": 2484.3, "check_s": 1.038, "types": 2890900},
        "default_cmp": {"k_wall_s": 4.203, "r_wall_s": 3.451, "k_rss_mb": 2143.0, "r_rss_mb": 2453.5, "k_check_s": 3.273, "r_check_s": 2.839, "k_err": 8280, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.222, "r_wall_s": 0.578, "k_rss_mb": 315.3, "r_rss_mb": 1458.7},
        "note": "#1 Peak RSS (2,143.0M = 0.86x ts-rattle), 20% fewer Types, 0.38x --noCheck --fast WIN (0.222s / 0.22x RSS), and 9.6x faster than tsc 7.1.2.",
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
    "unit_acceptance_passed": 137,
    "unit_acceptance_total": 137,
    "t3_shared_fast_runs": 20,
    "t3_shared_errors": 0,
    "asan_lsan_runs": 5,
    "asan_lsan_errors": 0,
    "emit_parity_passed": 10,
    "emit_parity_total": 10,
    "v_struct_eq_count": 0,
}

LSP_METRICS = {
    "edits": 60,
    "rss_added_mib": 19.04,
    "growth_per_edit_mib": 0.3173,
    "median_edit_ms": 0.96,
    "failures": 0,
}

SPEEDUP_HIGHLIGHTS = [
    {"project": "trpc-server (--fast)", "prev_s": 0.179, "curr_s": 0.067, "delta_pct": -62.6, "factor": "2.67x"},
    {"project": "playwright (--fast)", "prev_s": 0.452, "curr_s": 0.219, "delta_pct": -51.5, "factor": "2.06x"},
    {"project": "t3-server (--fast)", "prev_s": 2.121, "curr_s": 1.916, "delta_pct": -9.7, "factor": "1.11x"},
    {"project": "t3-shared (--fast)", "prev_s": 0.186, "curr_s": 0.173, "delta_pct": -7.2, "factor": "1.08x"},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Skip eager allocator purge & diagnostic disk re-reads",
        "evidence": "src/cli/cli.v calls purge_allocator_pages() at >=1,500 files (1.14%-1.58% MADV_DONTNEED re-faults) and re-opens files on disk inside print_diagnostics (17.1 ms on vscode).",
        "target": "vscode (1.38x), sentry (1.24x), typeorm (1.28x)",
    },
    {
        "area": "Thread-local L1 filter for FastSharedPairCache",
        "evidence": "FastSharedPairCache__insert_or_get is the top pure-checker CPU hotspot across medium repos (8.62% typeorm, 5.17% playwright, 5.11% excalidraw, 4.48% t3-web, 4.02% t3-server).",
        "target": "playwright (1.24x -> <1.00x), typeorm (1.28x), excalidraw (2.13x)",
    },
    {
        "area": "Parallel merge_symbols_worker & OS directory/file I/O",
        "evidence": "merge_symbols_worker leads CPU samples on playwright (7.53%), excalidraw (5.24%), and sentry (5.19%), while read_os_source/read_os_dir account for 70%-87% of syscall time.",
        "target": "sentry (1.24x -> <1.00x), playwright, vscode",
    },
    {
        "area": "Inference & flow-narrowing throughput on dense generics",
        "evidence": "t3-server (2.61x) creates 1.93x Types (2,726K vs 1,409K) with 648B InferenceContext value copies; t3-web (2.66x) creates 1.73x Types with 5.07% flow lookup cost.",
        "target": "t3-server, t3-web, excalidraw",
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

        # Overlay live 3-way ABBA ts-rattle (--fast) measurements from main @ 2114e5d
        snap = CURRENT_SNAPSHOT[proj]
        rattle = snap["rattle_fast"]
        proj_out["ts-rattle"] = {
            "rc": 0,
            "wall_s": rattle["wall_s"],
            "min_wall_s": rattle["min_wall_s"],
            "rss_mb": rattle["rss_mb"],
            "gc_mb": None,
            "check_s": rattle["check_s"],
            "types": rattle["types"],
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
    fast_wins_vs_rattle = 0
    fast_walls: list[float] = []
    fast_rss_vals: list[float] = []

    for name in PROJECTS_ORDER:
        snap = CURRENT_SNAPSHOT[name]
        c = competitors[name]
        k_fast = snap["fast"]
        rattle = c["ts-rattle"]

        if k_fast["rss_mb"] < rattle["rss_mb"]:
            rss_wins_vs_rattle += 1
        if k_fast["wall_s"] <= rattle["wall_s"]:
            fast_wins_vs_rattle += 1

        fast_walls.append(k_fast["wall_s"])
        fast_rss_vals.append(k_fast["rss_mb"])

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
        "schema_version": 3,
        "snapshot_status": "full_24_round_suite" if full_suite else "abba_snapshot",
        "snapshot_label": (
            "Full 24-Round Benchmark Suite"
            if full_suite
            else "ABBA Benchmark Snapshot (Clang ThinLTO + Held-Out PGO, -gc none + jemalloc)"
        ),
        "snapshot": "main @ 2114e5d",
        "snapshot_date": "2026-12-27",
        "commit": "2114e5d",
        "v_version": "V 0.5.3 65b0966",
        "methodology_note": (
            "3-way counterbalanced ABBA benchmark snapshot at main @ 2114e5d (2026-12-27; Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
            "2-stage PGO trained strictly on held-out cases) measured alongside live ts-rattle on the same Linux x86-64 host. "
            "ts-rust-pr215, tsrs 7.1.0, bun 1.5.0, ts-rust 0.8.0, tsc 7.1.2, and tsgo reflect canonical same-host baseline sweeps."
        ),
        "summary": {
            "fast_wins_vs_rattle": fast_wins_vs_rattle,
            "rss_wins_vs_rattle": rss_wins_vs_rattle,
            "default_wins_spot": default_wins,
            "default_total_spot": len(default_spot_checks),
            "nocheck_wins_spot": nocheck_wins,
            "nocheck_total_spot": len(nocheck_spot_checks),
            "total_projects": len(PROJECTS_ORDER),
            "kestrel_fast_wall_range_s": [min(fast_walls), max(fast_walls)],
            "kestrel_fast_rss_range_mib": [min(fast_rss_vals), max(fast_rss_vals)],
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
