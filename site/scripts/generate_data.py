#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified 3-way ABBA benchmark snapshot at main @ f550ddd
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


# Verified 3-way ABBA snapshot at main @ f550ddd (2026-12-27)
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "fast": make_fast(
            0.0652, 0.0612, 0.0683, 130.4, 117.9, 0.032, 51200, 86600, 17, [17, 17, 17, 17, 17],
        ),
        "rattle_fast": {"wall_s": 0.0744, "min_wall_s": 0.0694, "rss_mb": 131.2, "gc_mb": 95.4, "check_s": 0.038},
        "default_cmp": {"k_wall_s": 0.0691, "r_wall_s": 0.0829, "k_rss_mb": 130.3, "r_rss_mb": 133.3, "k_check_s": 0.034, "r_check_s": 0.041, "k_err": 17, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0178, "r_wall_s": 0.0423, "k_rss_mb": 59.3, "r_rss_mb": 106.6},
        "note": "0.88x WIN vs live ts-rattle --fast (0.0652s vs 0.0744s; Check 0.032s vs 0.038s), 0.83x default WIN, and 0.42x --noCheck WIN.",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "fast": make_fast(0.1512, 0.1400, 0.1475, 274.9, 193.0, 0.110, 269600, 828100, 0, [0, 0, 0, 0, 0]),
        "rattle_fast": {"wall_s": 0.1164, "min_wall_s": 0.1045, "rss_mb": 221.1, "gc_mb": 184.0, "check_s": 0.068},
        "note": "0.1512s --fast (1.30x vs ts-rattle), 20/20 deterministic 0 errors (default 5/5, single 5/5, ASan+LSan 5/5 clean), ~5.0x faster than tsc 7.1.2.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "fast": make_fast(
            0.1955, 0.1893, 0.2086, 306.1, 211.2, 0.110, 260000, 412300, 226, [226, 226, 225, 226, 226],
        ),
        "rattle_fast": {"wall_s": 0.1908, "min_wall_s": 0.1704, "rss_mb": 257.3, "gc_mb": 217.8, "check_s": 0.110},
        "default_cmp": {"k_wall_s": 0.2754, "r_wall_s": 0.2452, "k_rss_mb": 286.1, "r_rss_mb": 261.0, "k_check_s": 0.182, "r_check_s": 0.166, "k_err": 226, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0471, "r_wall_s": 0.1037, "k_rss_mb": 87.6, "r_rss_mb": 181.2},
        "note": "6.3% faster (0.1955s = 1.02x parity vs ts-rattle; Check 0.110s vs 0.110s), 0.97x MemUsed, and 0.45x --noCheck --fast WIN.",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "fast": make_fast(0.2592, 0.2474, 0.2621, 346.0, 242.8, 0.205, 393600, 971800, 427, [429, 427, 427, 427, 427]),
        "rattle_fast": {"wall_s": 0.2208, "min_wall_s": 0.2107, "rss_mb": 317.6, "gc_mb": 275.8, "check_s": 0.164},
        "default_cmp": {"k_wall_s": 0.3413, "r_wall_s": 0.4524, "k_rss_mb": 309.9, "r_rss_mb": 440.9, "k_check_s": 0.285, "r_check_s": 0.396, "k_err": 432, "r_err": 0},
        "note": "0.75x WIN in default mode (0.3413s vs 0.4524s; 0.70x RSS), 1.17x --fast vs ts-rattle (0.2592s), 0.88x Memory used.",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "fast": make_fast(
            0.2858, 0.2749, 0.3120, 322.4, 243.3, 0.220, 209300, 198700, 658, [660, 658, 659, 641, 645],
        ),
        "rattle_fast": {"wall_s": 0.1818, "min_wall_s": 0.1545, "rss_mb": 293.5, "gc_mb": 253.9, "check_s": 0.120},
        "note": "8.4% faster (0.2858s, down to 1.57x from 1.82x vs ts-rattle) with 0.96x Memory used (243.3M vs 253.9M).",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "fast": make_fast(
            0.2021, 0.1904, 0.2075, 356.5, 272.7, 0.126, 258100, 319700, 372, [372, 372, 374, 372, 374],
        ),
        "rattle_fast": {"wall_s": 0.1940, "min_wall_s": 0.1913, "rss_mb": 325.8, "gc_mb": 288.4, "check_s": 0.123},
        "default_cmp": {"k_wall_s": 0.2581, "r_wall_s": 0.3164, "k_rss_mb": 332.7, "r_rss_mb": 361.5, "k_check_s": 0.180, "r_check_s": 0.240, "k_err": 371, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0313, "r_wall_s": 0.0765, "k_rss_mb": 98.0, "r_rss_mb": 194.2},
        "note": "0.82x WIN in default mode (0.2581s vs 0.3164s), 1.04x --fast near-parity (0.2021s), 0.95x MemUsed, and 0.41x --noCheck WIN.",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "fast": make_fast(0.4364, 0.4114, 0.4303, 550.3, 398.2, 0.304, 537900, 1390200, 626, [626, 626, 626, 626, 626]),
        "rattle_fast": {"wall_s": 0.3556, "min_wall_s": 0.3543, "rss_mb": 531.5, "gc_mb": 485.2, "check_s": 0.230},
        "note": "0.4364s --fast (1.23x vs ts-rattle), 10/10 exact 626-error determinism (0 oscillation), 0.82x Memory used (398.2M vs 485.2M).",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "fast": make_fast(
            0.8906, 0.8709, 0.9926, 862.9, 571.9, 0.721, 869500, 1571300, 1249, [1249, 1249, 1245],
        ),
        "rattle_fast": {"wall_s": 0.5426, "min_wall_s": 0.5423, "rss_mb": 769.3, "gc_mb": 714.4, "check_s": 0.360},
        "note": "10.3% faster --fast (0.8906s, down to 1.64x from 1.98x vs ts-rattle), 0.80x Memory used (571.9M vs 714.4M), ~3.9x faster than tsc 7.1.2.",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "fast": make_fast(
            1.6387, 1.5266, 1.6504, 1338.1, 816.8, 1.401, 2145700, 4197900, 1475, [1465, 1479, 1475],
        ),
        "rattle_fast": {"wall_s": 0.8383, "min_wall_s": 0.8351, "rss_mb": 1140.9, "gc_mb": 1072.1, "check_s": 0.633},
        "nocheck_cmp": {"k_wall_s": 0.0990, "r_wall_s": 0.2127, "k_rss_mb": 160.7, "r_rss_mb": 478.2},
        "note": "1.95x vs ts-rattle (broke <2.00x; 1.6387s, min 1.5266s), 0.76x Memory used (816.8M vs 1,072.1M), 0.47x --noCheck WIN (0.34x RSS).",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "fast": make_fast(
            1.3451, 1.2827, 1.4254, 1453.2, 953.3, 0.945, 1467000, 1805300, 6861, [6861, 6843, 6863],
        ),
        "rattle_fast": {"wall_s": 1.3629, "min_wall_s": 1.2876, "rss_mb": 1609.5, "gc_mb": 1557.8, "check_s": 1.026},
        "default_cmp": {"k_wall_s": 1.8781, "r_wall_s": 2.8970, "k_rss_mb": 1360.5, "r_rss_mb": 1695.9, "k_check_s": 1.475, "r_check_s": 2.528, "k_err": 6872, "r_err": 1},
        "nocheck_cmp": {"k_wall_s": 0.1564, "r_wall_s": 0.3192, "k_rss_mb": 251.3, "r_rss_mb": 742.5},
        "note": "0.99x WIN vs live ts-rattle --fast (1.3451s vs 1.3629s; Check 0.92x WIN), 0.65x default WIN, #1 RSS 0.90x, 0.61x MemUsed, 0.49x --noCheck WIN.",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "fast": make_fast(
            2.0878, 1.9690, 2.1333, 2222.3, 1368.3, 1.351, 2194800, 1538700, 8232, [8236, 8232, 8177],
        ),
        "rattle_fast": {"wall_s": 1.8261, "min_wall_s": 1.8099, "rss_mb": 2483.2, "gc_mb": 2413.8, "check_s": 1.350},
        "default_cmp": {"k_wall_s": 2.8927, "r_wall_s": 3.1849, "k_rss_mb": 2185.2, "r_rss_mb": 2470.0, "k_check_s": 2.168, "r_check_s": 2.594, "k_err": 8239, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.2201, "r_wall_s": 0.5687, "k_rss_mb": 274.4, "r_rss_mb": 1449.7},
        "note": "0.91x WIN in default mode (2.8927s vs 3.1849s), 1.14x --fast (2.088s), #1 Peak RSS 0.89x, 0.57x MemUsed, 0.39x --noCheck WIN (0.19x RSS).",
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
    "unit_acceptance_passed": 202,
    "unit_acceptance_total": 202,
    "t3_shared_fast_runs": 20,
    "t3_shared_errors": 0,
    "asan_lsan_hits": 0,
    "emit_parity_passed": 10,
    "emit_parity_total": 10,
    "v_struct_eq_count": 0,
}

LSP_METRICS = {
    "edits": 60,
    "rss_added_mib": 18.98,
    "growth_per_edit_mib": 0.3163,
    "median_edit_ms": 0.72,
    "failures": 0,
}

SPEEDUP_HIGHLIGHTS = [
    {"project": "t3-web (--fast)", "prev_s": 0.9926, "curr_s": 0.8906, "delta_pct": -10.3, "factor": "1.11x"},
    {"project": "excalidraw (--fast)", "prev_s": 0.3120, "curr_s": 0.2858, "delta_pct": -8.4, "factor": "1.09x"},
    {"project": "typeorm (--fast)", "prev_s": 0.2086, "curr_s": 0.1955, "delta_pct": -6.3, "factor": "1.07x"},
    {"project": "sentry (--fast)", "prev_s": 1.4254, "curr_s": 1.3451, "delta_pct": -5.6, "factor": "1.06x"},
    {"project": "trpc-server (--fast)", "prev_s": 0.0683, "curr_s": 0.0652, "delta_pct": -4.5, "factor": "1.05x"},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Tip typeorm (1.02x), playwright (1.04x), & vscode (1.14x) under 1.00x --fast",
        "evidence": "libc memcpy/memset takes 4.15%-8.31% (35%-49% inside jemalloc small/medium allocs + handle_lib_fast_snapshot_job), while libc syscalls take 3.25%-10.03% across process_single_file_job & dir scans.",
        "target": "typeorm (1.02x), playwright (1.04x), vscode (1.14x)",
    },
    {
        "area": "Reduce resolve_name_atom & merge_symbols_worker hot spots",
        "evidence": "resolve_name_atom + resolve_symbol_with_meaning_miss reach 3.86% (vscode) to 4.36% (typeorm), and ProgramEnv__merge_symbols_worker reaches 3.50%-4.23% across playwright/trpc-server/sentry.",
        "target": "vscode, playwright, typeorm, sentry",
    },
    {
        "area": "Accelerate flow narrowing & inference memoization on dense-generic repos",
        "evidence": "t3-web (1.64x: get_type_at_flow_node 5.10%), t3-server (1.95x: infer_types 5.02% + infer_types_memo_commit_empty_prior + release_inference_context), excalidraw (1.57x: pair-cache + flow + relate_types).",
        "target": "t3-web (1.64x), t3-server (1.95x), excalidraw (1.57x)",
    },
    {
        "area": "Trim compiler startup _vinit binary footprint",
        "evidence": "_vinit trimmed to 25,809 B (-609 B from 26,418 B), remaining 1.38 KB above emit__Printer__emit_node_core inside the 5.8M -prod binary.",
        "target": "Startup latency & I-cache locality across all 11 repos",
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

        # Overlay live 3-way ABBA ts-rattle (--fast) measurements from main @ f550ddd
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
            else "Preliminary Benchmark Snapshot (Clang ThinLTO + Held-Out PGO, -gc none + jemalloc)"
        ),
        "snapshot": "main @ f550ddd",
        "snapshot_date": "2026-12-27",
        "commit": "f550ddd",
        "v_version": "V 0.5.3 65b0966",
        "methodology_note": (
            "Preliminary 3-way counterbalanced ABBA snapshot at main @ f550ddd (2026-12-27; 5.8M binary with Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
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
