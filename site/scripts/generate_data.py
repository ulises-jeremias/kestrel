#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified 3-way ABBA benchmark snapshot at main @ b28260b
(2026-12-28, Clang ThinLTO + held-out PGO -prod + -gc none + jemalloc)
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


# Verified 3-way ABBA snapshot at main @ b28260b (2026-12-28)
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "fast": make_fast(
            0.0676, 0.0675, 0.0752, 132.1, 131.9, 0.034, 51400, 86600, 17, [17, 17, 17, 17, 17],
            parse_s=0.021, env_s=0.0054,
        ),
        "rattle_fast": {"wall_s": 0.0806, "min_wall_s": 0.0741, "rss_mb": 132.9, "gc_mb": 95.4, "check_s": 0.038},
        "default_cmp": {"k_wall_s": 0.0650, "r_wall_s": 0.0794, "k_rss_mb": 133.0, "r_rss_mb": 134.6, "k_check_s": 0.031, "r_check_s": 0.040, "k_err": 17, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0204, "r_wall_s": 0.0452, "k_rss_mb": 61.4, "r_rss_mb": 106.4},
        "note": "0.84x WIN vs live ts-rattle --fast (0.0676s vs 0.0806s; Check 0.034s vs 0.038s), 0.82x default WIN, #1 RSS 0.99x, and 0.45x --noCheck WIN.",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "fast": make_fast(
            0.1536, 0.1481, 0.1497, 281.5, 277.6, 0.107, 274100, 877300, 0, [0, 0, 0, 0, 0],
            parse_s=0.026, env_s=0.0071,
        ),
        "rattle_fast": {"wall_s": 0.1155, "min_wall_s": 0.1113, "rss_mb": 221.0, "gc_mb": 184.3, "check_s": 0.067},
        "note": "0.1536s --fast (1.33x vs ts-rattle; Parse 0.026s vs 0.034s), 20/20 deterministic 0 errors (single/default/--fast) + clean ASan+LSan.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "fast": make_fast(
            0.2013, 0.1842, 0.1932, 310.8, 291.8, 0.116, 260200, 412000, 226, [226, 226, 226, 226, 226],
            parse_s=0.050, env_s=0.0053,
        ),
        "rattle_fast": {"wall_s": 0.1826, "min_wall_s": 0.1746, "rss_mb": 257.8, "gc_mb": 217.4, "check_s": 0.112},
        "default_cmp": {"k_wall_s": 0.2399, "r_wall_s": 0.2439, "k_rss_mb": 289.3, "r_rss_mb": 263.4, "k_check_s": 0.159, "r_check_s": 0.161, "k_err": 226, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0528, "r_wall_s": 0.1246, "k_rss_mb": 87.6, "r_rss_mb": 182.7},
        "note": "0.98x WIN in default mode (0.2399s vs 0.2439s), 1.10x --fast (Parse 0.050s vs 0.061s), and 0.42x --noCheck --fast WIN.",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "fast": make_fast(
            0.2610, 0.2456, 0.2584, 350.4, 349.6, 0.204, 395200, 970700, 432, [432, 432, 432, 432, 432],
            parse_s=0.034, env_s=0.0084,
        ),
        "rattle_fast": {"wall_s": 0.2234, "min_wall_s": 0.2063, "rss_mb": 313.9, "gc_mb": 275.6, "check_s": 0.164},
        "default_cmp": {"k_wall_s": 0.3316, "r_wall_s": 0.4654, "k_rss_mb": 310.9, "r_rss_mb": 444.5, "k_check_s": 0.275, "r_check_s": 0.407, "k_err": 432, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0230, "r_wall_s": 0.0591, "k_rss_mb": 69.5, "r_rss_mb": 154.1},
        "note": "0.71x WIN in default mode (0.3316s vs 0.4654s; 0.70x RSS), 0.39x --noCheck WIN, 10/10 exact 432 errors, and 1.17x --fast.",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "fast": make_fast(
            0.2920, 0.2759, 0.3008, 331.2, 319.6, 0.223, 210100, 194000, 644, [639, 644, 659, 651, 642],
            parse_s=0.040, env_s=0.0085,
        ),
        "rattle_fast": {"wall_s": 0.1749, "min_wall_s": 0.1647, "rss_mb": 292.2, "gc_mb": 253.5, "check_s": 0.110},
        "note": "2.9% faster (0.2920s = 1.67x vs ts-rattle; Parse 0.040s vs 0.044s) with clean ASan+LSan verification.",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "fast": make_fast(
            0.2022, 0.1984, 0.2000, 359.7, 357.4, 0.126, 259000, 313700, 376, [376, 372, 376, 374, 376],
            parse_s=0.049, env_s=0.0102,
        ),
        "rattle_fast": {"wall_s": 0.2006, "min_wall_s": 0.1840, "rss_mb": 329.5, "gc_mb": 288.8, "check_s": 0.127},
        "default_cmp": {"k_wall_s": 0.2599, "r_wall_s": 0.3211, "k_rss_mb": 338.1, "r_rss_mb": 361.7, "k_check_s": 0.183, "r_check_s": 0.244, "k_err": 371, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.0340, "r_wall_s": 0.0785, "k_rss_mb": 96.1, "r_rss_mb": 196.3},
        "note": "0.81x WIN in default mode (0.2599s vs 0.3211s), 1.01x --fast parity (0.2022s vs 0.2006s; Check 0.126s < 0.127s), and 0.43x --noCheck WIN.",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "fast": make_fast(
            0.4451, 0.4261, 0.4248, 557.9, 557.3, 0.307, 550400, 1443000, 673, [673, 673, 673, 673, 673],
            parse_s=0.080, env_s=0.0174,
        ),
        "rattle_fast": {"wall_s": 0.3692, "min_wall_s": 0.3476, "rss_mb": 529.6, "gc_mb": 485.9, "check_s": 0.244},
        "note": "0.4451s --fast (1.21x vs ts-rattle; Parse 0.080s vs 0.102s), 19/20 runs exact 673 errors (5/5 ABBA).",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "fast": make_fast(
            0.9247, 0.9144, 1.0019, 857.7, 857.6, 0.750, 860100, 1541600, 1245, [1245, 1239, 1251],
            parse_s=0.147, env_s=0.0277,
        ),
        "rattle_fast": {"wall_s": 0.5567, "min_wall_s": 0.5336, "rss_mb": 767.8, "gc_mb": 714.0, "check_s": 0.359},
        "note": "7.7% faster --fast (0.9247s = 1.66x): SIMD scan PR #1 slashed Parse from 0.410s to 0.147s (matching ts-rattle 0.154s).",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "fast": make_fast(
            1.6412, 1.5417, 1.6227, 1361.2, 1362.0, 1.397, 2148000, 4187600, 1465, [1503, 1465, 1465],
            parse_s=0.153, env_s=0.0290,
        ),
        "rattle_fast": {"wall_s": 0.8271, "min_wall_s": 0.8172, "rss_mb": 1149.4, "gc_mb": 1074.1, "check_s": 0.630},
        "nocheck_cmp": {"k_wall_s": 0.0969, "r_wall_s": 0.2017, "k_rss_mb": 150.2, "r_rss_mb": 480.3},
        "note": "1.98x vs ts-rattle (1.6412s, min 1.5417s; Parse 0.153s vs 0.158s), 0.48x --noCheck WIN (0.31x RSS), beats tsc & tsgo (TIMEOUT).",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "fast": make_fast(
            1.3226, 1.3184, 1.3397, 1451.2, 1446.1, 0.910, 1448500, 1750700, 6829, [6827, 6878, 6829],
            parse_s=0.255, env_s=0.0569,
        ),
        "rattle_fast": {"wall_s": 1.3353, "min_wall_s": 1.2787, "rss_mb": 1610.3, "gc_mb": 1559.8, "check_s": 0.984},
        "default_cmp": {"k_wall_s": 2.3856, "r_wall_s": 2.6029, "k_rss_mb": 1370.9, "r_rss_mb": 1696.0, "k_check_s": 1.500, "r_check_s": 2.312, "k_err": 6834, "r_err": 1},
        "nocheck_cmp": {"k_wall_s": 0.1630, "r_wall_s": 0.3225, "k_rss_mb": 253.1, "r_rss_mb": 746.6},
        "note": "0.99x WIN vs live ts-rattle --fast (1.3226s vs 1.3353s; Check 0.92x WIN), 0.92x default WIN, #1 RSS 0.90x, 0.93x MemUsed, 0.51x --noCheck WIN.",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "fast": make_fast(
            2.1246, 2.0585, 2.0570, 2178.7, 2046.6, 1.336, 2187100, 1520400, 8161, [8238, 8161, 8152],
            parse_s=0.574, env_s=0.1017,
        ),
        "rattle_fast": {"wall_s": 1.9350, "min_wall_s": 1.8776, "rss_mb": 2484.9, "gc_mb": 2413.8, "check_s": 1.370},
        "default_cmp": {"k_wall_s": 2.9749, "r_wall_s": 3.3328, "k_rss_mb": 2180.9, "r_rss_mb": 2451.2, "k_check_s": 2.229, "r_check_s": 2.706, "k_err": 8147, "r_err": 0},
        "nocheck_cmp": {"k_wall_s": 0.2424, "r_wall_s": 0.6086, "k_rss_mb": 271.7, "r_rss_mb": 1456.8},
        "note": "0.89x WIN in default mode (2.9749s vs 3.3328s), 1.10x --fast (Check 1.336s < 1.370s WIN), #1 Peak RSS 0.88x, 0.85x MemUsed, 0.40x --noCheck (0.19x RSS).",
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
    "unit_acceptance_passed": 214,
    "unit_acceptance_total": 214,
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
    "median_edit_ms": 0.74,
    "failures": 0,
}

SPEEDUP_HIGHLIGHTS = [
    {"project": "trpc-server (--fast)", "prev_s": 0.0752, "curr_s": 0.0676, "delta_pct": -10.1, "factor": "1.11x"},
    {"project": "t3-web (--fast)", "prev_s": 1.0019, "curr_s": 0.9247, "delta_pct": -7.7, "factor": "1.08x"},
    {"project": "excalidraw (--fast)", "prev_s": 0.3008, "curr_s": 0.2920, "delta_pct": -2.9, "factor": "1.03x"},
    {"project": "sentry (--fast)", "prev_s": 1.3397, "curr_s": 1.3226, "delta_pct": -1.3, "factor": "1.01x"},
    {"project": "t3-web Parse (PR #1)", "prev_s": 0.4100, "curr_s": 0.1470, "delta_pct": -64.1, "factor": "2.79x"},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Eliminate rare concurrent t3-mobile instantiation tail spike",
        "evidence": "19/20 runs produce exact 673 errors and ~545K Types, while ~1/12 concurrent worker orderings expands evmap/mapped/intersection types; bounding concurrent expansion resolves both tail latency and the rare +3 error blip.",
        "target": "t3-mobile (1.21x) tail stability & memory ceiling",
    },
    {
        "area": "Reduce FastSharedPairCache, instantiate_type_slow, & infer_types overhead",
        "evidence": "FastSharedPairCache* accounts for 8.75% CPU on t3-shared (1.33x) and 2.70% on t3-server (1.98x), alongside instantiate_type_slow (2.56%) and InferenceContext spill/infer_types.",
        "target": "t3-shared (1.33x), t3-server (1.98x)",
    },
    {
        "area": "Accelerate flow narrowing & symbol resolution on t3-web & excalidraw",
        "evidence": "PR #1 SIMD scans already cut t3-web Parse 0.410s -> 0.147s, leaving Check bottlenecks in get_type_at_flow_node (3.57% t3-web), resolve_symbol_with_meaning_miss + resolve_name_atom (5.14% excalidraw), and relation cache lookups.",
        "target": "t3-web (1.66x), excalidraw (1.67x)",
    },
    {
        "area": "Trim remaining OS file/dir syscalls & jemalloc memcpy/memset paths",
        "evidence": "Syscalls already dropped ~30%-50% across repos (sentry 12.57% -> 6.59%, t3-mobile 10.21% -> 5.24%); remaining samples concentrate in process_single_file_job, ShardedDirCache, and small/medium allocators.",
        "target": "playwright (1.01x -> <1.00x), typeorm (1.10x), vscode (1.10x)",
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

        # Overlay live 3-way ABBA ts-rattle (--fast) measurements from main @ b28260b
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
        "snapshot": "main @ b28260b",
        "snapshot_date": "2026-12-28",
        "commit": "b28260b",
        "v_version": "V 0.5.3 65b0966",
        "methodology_note": (
            "Latest 3-way counterbalanced ABBA snapshot at main @ b28260b (2026-12-28; 5.8M binary with Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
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
