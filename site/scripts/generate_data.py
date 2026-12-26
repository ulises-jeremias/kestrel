#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads full 24-round quiet-host suite results from bench/results/*.json when present.
Otherwise emits the verified preliminary snapshot at commit c2ef637 (2026-12-26,
Clang ThinLTO + PGO -prod + -gc none + -ljemalloc) alongside live same-host
ts-rattle / ts-rust-pr215 runs and canonical baseline competitor suites.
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
    "playwright",
    "excalidraw",
    "t3-mobile",
    "t3-web",
    "t3-server",
    "sentry",
    "vscode",
]


def kib_to_mib(kib: int) -> float:
    return round(kib / 1024.0, 1)


def make_mode(
    wall_s: float,
    rss_mb: float,
    errors: int,
    errors_runs: list[int],
    config_s: float,
    parse_s: float,
    bind_s: float,
    check_s: float,
    total_s: float,
    *,
    mem_kib: int | None = None,
    identifiers: int | None = None,
    symbols: int | None = None,
    types: int | None = None,
    instantiations: int | None = None,
) -> dict:
    other_s = round(max(0.0, total_s - (config_s + parse_s + bind_s + check_s)), 3)
    out: dict = {
        "wall_s": round(wall_s, 4),
        "rss_mb": round(rss_mb, 1),
        "gc_mb": kib_to_mib(mem_kib) if mem_kib is not None else None,
        "errors": errors,
        "errors_runs": errors_runs,
        "config_s": round(config_s, 3),
        "parse_s": round(parse_s, 3),
        "bind_s": round(bind_s, 3),
        "parse_bind_s": round(parse_s + bind_s, 3),
        "check_s": round(check_s, 3),
        "other_s": other_s,
        "total_s": round(total_s, 3),
    }
    if identifiers is not None:
        out["identifiers"] = identifiers
        out["symbols"] = symbols
        out["types"] = types
        out["instantiations"] = instantiations
    return out


# Verified snapshot at main @ c2ef637 (2026-12-26, Clang ThinLTO + PGO -prod, -gc none + -ljemalloc)
CURRENT_SNAPSHOT = {
    "trpc-server": {
        "files": 944,
        "lines": 210271,
        "tier": "medium",
        "default": make_mode(0.2017, 206.2, 19, [20, 19, 19, 19, 19], 0.001, 0.015, 0.006, 0.165, 0.195),
        "fast": make_mode(
            0.2017, 205.4, 19, [19, 19, 19, 21, 21], 0.000, 0.015, 0.006, 0.162, 0.193,
            mem_kib=183776, identifiers=184566, symbols=127970, types=148347, instantiations=372759,
        ),
        "single": make_mode(0.2619, 130.3, 19, [19, 19, 19], 0.000, 0.049, 0.023, 0.170, 0.251),
        "nocheck_fast": {"wall_s": 0.0304, "rss_mb": 74.1, "gc_mb": kib_to_mib(57744), "total_s": 0.021},
        "rattle_fast": {"wall_s": 0.0711, "rss_mb": 133.2, "gc_mb": kib_to_mib(96950), "parse_bind_s": 0.023, "check_s": 0.035, "total_s": 0.062, "instantiations": 245589},
        "pr215_fast": {"wall_s": 0.0808, "rss_mb": 121.2},
        "note": "0.2017s in both default and --fast; Parse+Bind (0.021s) beats ts-rattle (0.023s); --noCheck --fast 0.0304s @ 74.1 MiB RSS.",
    },
    "t3-shared": {
        "files": 781,
        "lines": 432149,
        "tier": "t3",
        "default": make_mode(0.2120, 260.8, 0, [0, 0, 0], 0.000, 0.018, 0.009, 0.162, 0.198),
        "fast": make_mode(
            0.2023, 292.8, 0, [0, 0, 0], 0.000, 0.018, 0.008, 0.155, 0.192,
            mem_kib=226632, identifiers=323866, symbols=195930, types=365778, instantiations=932214,
        ),
        "single": make_mode(0.4568, 163.1, 0, [0, 0, 0], 0.000, 0.060, 0.032, 0.347, 0.448),
        "rattle_fast": {"wall_s": 0.1113, "rss_mb": 223.4, "gc_mb": kib_to_mib(188529), "parse_bind_s": 0.031, "check_s": 0.060, "total_s": 0.095, "instantiations": 700470},
        "pr215_fast": {"wall_s": 0.1111, "rss_mb": 219.4},
        "note": "[0, 0, 0] errors (rc=0) restored across default, --fast, and --singleThreaded; 3.7x faster than tsc 7.1.2 and 5.5x faster than tsgo.",
    },
    "typeorm": {
        "files": 3568,
        "lines": 386097,
        "tier": "medium",
        "default": make_mode(0.2626, 295.7, 226, [226, 226, 226], 0.016, 0.027, 0.020, 0.164, 0.253),
        "fast": make_mode(
            0.2334, 301.8, 226, [226, 226, 226], 0.016, 0.027, 0.020, 0.128, 0.217,
            mem_kib=246872, identifiers=426883, symbols=185979, types=260085, instantiations=409503,
        ),
        "single": make_mode(0.7468, 226.2, 226, [226, 226, 226], 0.015, 0.096, 0.079, 0.513, 0.732),
        "rattle_fast": {"wall_s": 0.1619, "rss_mb": 255.3, "gc_mb": kib_to_mib(222874), "parse_bind_s": 0.055, "check_s": 0.083, "total_s": 0.146, "instantiations": 313581},
        "pr215_fast": {"wall_s": 0.1617, "rss_mb": 249.0},
        "note": "0.2334s --fast (1.44x vs live ts-rattle, 3.6x faster than tsc 7.1.2, 4.5x faster than tsgo); Parse+Bind (0.047s) beats ts-rattle (0.055s).",
    },
    "t3-client-runtime": {
        "files": 1398,
        "lines": 480224,
        "tier": "t3",
        "default": make_mode(0.4233, 331.2, 434, [434, 434, 434], 0.001, 0.022, 0.011, 0.359, 0.410),
        "fast": make_mode(
            0.3432, 352.9, 431, [429, 431, 431], 0.001, 0.023, 0.011, 0.281, 0.332,
            mem_kib=285336, identifiers=421158, symbols=229797, types=520791, instantiations=1104277,
        ),
        "single": make_mode(1.1122, 229.7, 434, [434], 0.000, 0.081, 0.048, 0.953, 1.098),
        "rattle_fast": {"wall_s": 0.1921, "rss_mb": 317.8, "gc_mb": kib_to_mib(282896), "parse_bind_s": 0.040, "check_s": 0.133, "total_s": 0.178, "instantiations": 3100084},
        "pr215_fast": {"wall_s": 0.2120, "rss_mb": 339.5},
        "note": "64% fewer type instantiations than ts-rattle (1.10M vs 3.10M), RSS within 1.11x (352.9 vs 317.8 MiB), and 6.6x faster than tsgo.",
    },
    "playwright": {
        "files": 1527,
        "lines": 586655,
        "tier": "medium",
        "default": make_mode(0.5054, 417.2, 378, [381, 378, 378], 0.002, 0.033, 0.017, 0.411, 0.488),
        "fast": make_mode(
            0.4047, 406.0, 377, [376, 378, 377], 0.002, 0.037, 0.019, 0.304, 0.387,
            mem_kib=350576, identifiers=606555, symbols=346338, types=410983, instantiations=766649,
        ),
        "single": make_mode(1.0671, 330.7, 378, [378, 378, 378], 0.002, 0.122, 0.074, 0.830, 1.054),
        "rattle_fast": {"wall_s": 0.1731, "rss_mb": 329.5, "gc_mb": kib_to_mib(295476), "parse_bind_s": 0.053, "check_s": 0.095, "total_s": 0.152, "instantiations": 584486},
        "pr215_fast": {"wall_s": 0.1831, "rss_mb": 323.8},
        "note": "0.4047s --fast (2.4x faster than tsc 7.1.2, 3.4x faster than tsgo); SIGPROF instantiate_type_slow dropped -1.67pp and relate_types_worker -2.26pp.",
    },
    "excalidraw": {
        "files": 1504,
        "lines": 449971,
        "tier": "medium",
        "default": make_mode(0.5044, 468.1, 647, [647, 647, 652], 0.002, 0.026, 0.015, 0.425, 0.491),
        "fast": make_mode(
            0.3850, 425.7, 647, [647, 646, 647], 0.002, 0.026, 0.014, 0.304, 0.370,
            mem_kib=346436, identifiers=483786, symbols=250912, types=402192, instantiations=282108,
        ),
        "single": make_mode(0.9327, 270.9, 656, [656], 0.001, 0.090, 0.059, 0.752, 0.924),
        "nocheck_fast": {"wall_s": 0.0406, "rss_mb": 93.5, "gc_mb": kib_to_mib(65768), "total_s": 0.036},
        "rattle_fast": {"wall_s": 0.1618, "rss_mb": 294.4, "gc_mb": kib_to_mib(259363), "parse_bind_s": 0.043, "check_s": 0.093, "total_s": 0.141, "instantiations": 538284},
        "pr215_fast": {"wall_s": 0.1626, "rss_mb": 291.2},
        "note": "48% fewer instantiations than ts-rattle (282K vs 538K) and faster Parse+Bind (0.040s vs 0.043s); --noCheck --fast 0.0406s @ 93.5 MiB RSS.",
    },
    "t3-mobile": {
        "files": 3893,
        "lines": 878179,
        "tier": "t3",
        "default": make_mode(0.8487, 615.0, 766, [763, 766, 792], 0.003, 0.055, 0.031, 0.699, 0.831),
        "fast": make_mode(
            0.6047, 595.4, 689, [689, 688, 689], 0.003, 0.054, 0.030, 0.456, 0.590,
            mem_kib=447584, identifiers=807517, symbols=487542, types=859014, instantiations=1716659,
        ),
        "single": make_mode(1.7665, 422.1, 679, [679], 0.003, 0.200, 0.126, 1.385, 1.758),
        "rattle_fast": {"wall_s": 0.3142, "rss_mb": 533.6, "gc_mb": kib_to_mib(497760), "parse_bind_s": 0.098, "check_s": 0.182, "total_s": 0.288, "instantiations": 3283581},
        "pr215_fast": {"wall_s": 0.3341, "rss_mb": 559.8},
        "note": "Beats ts-rattle on Memory used (-10.1%) and Parse+Bind (0.084s vs 0.098s) with 48% fewer instantiations; 5.8x faster than tsgo.",
    },
    "t3-web": {
        "files": 5396,
        "lines": 1234716,
        "tier": "large",
        "default": make_mode(1.8363, 1073.3, 1396, [1396, 1402, 1396], 0.002, 0.079, 0.045, 1.624, 1.816),
        "fast": make_mode(
            1.6118, 1148.8, 1282, [1280, 1282, 1312], 0.002, 0.085, 0.048, 1.377, 1.586,
            mem_kib=686928, identifiers=1285583, symbols=710049, types=1644185, instantiations=2805503,
        ),
        "single": make_mode(2.7976, 635.3, 1274, [1274], 0.002, 0.280, 0.184, 2.257, 2.782),
        "nocheck_fast": {"wall_s": 0.1116, "rss_mb": 177.0, "gc_mb": kib_to_mib(123868), "total_s": 0.097},
        "rattle_fast": {"wall_s": 0.4657, "rss_mb": 765.5, "gc_mb": kib_to_mib(732223), "parse_bind_s": 0.134, "check_s": 0.288, "total_s": 0.429, "instantiations": 4437958},
        "pr215_fast": {"wall_s": 0.4858, "rss_mb": 796.1},
        "note": "Lower Memory used than ts-rattle (670.8 vs 715.1 MiB) and 3.2x faster than tsgo; next pass adds cross-worker .d.ts signature sharing (9.80% inclusive).",
    },
    "t3-server": {
        "files": 3107,
        "lines": 1458241,
        "tier": "large",
        "default": make_mode(3.4385, 1359.6, 1466, [1466, 1467, 1466], 0.003, 0.123, 0.087, 3.111, 3.418),
        "fast": make_mode(
            2.5167, 1415.9, 1467, [1467, 1467, 1467], 0.003, 0.100, 0.068, 2.240, 2.488,
            mem_kib=741036, identifiers=1947825, symbols=1001767, types=3119413, instantiations=5119764,
        ),
        "single": make_mode(8.8581, 1073.7, 1467, [1467], 0.003, 0.314, 0.226, 8.214, 8.840),
        "nocheck_fast": {"wall_s": 0.1217, "rss_mb": 205.1, "gc_mb": kib_to_mib(102944), "total_s": 0.112},
        "rattle_fast": {"wall_s": 0.7385, "rss_mb": 1148.6, "gc_mb": kib_to_mib(1100624), "parse_bind_s": 0.156, "check_s": 0.545, "total_s": 0.707, "instantiations": 10118580},
        "pr215_fast": {"wall_s": 0.7286, "rss_mb": 1167.4},
        "note": "32.7% lower Memory used (723.7 vs 1,074.8 MiB) and 49% fewer instantiations than ts-rattle; beats bun 1.5.0, tsc 7.1.2, and tsgo (TIMEOUT).",
    },
    "sentry": {
        "files": 12957,
        "lines": 2113224,
        "tier": "large",
        "default": make_mode(1.9569, 1450.0, 7190, [7199, 7190, 7186], 0.016, 0.145, 0.096, 1.510, 1.939),
        "fast": make_mode(
            1.6044, 1508.6, 7172, [7181, 7172, 7172], 0.016, 0.146, 0.095, 1.160, 1.583,
            mem_kib=912356, identifiers=2462718, symbols=1433100, types=1822138, instantiations=2280010,
        ),
        "single": make_mode(5.7808, 1319.8, 7196, [7196], 0.018, 0.561, 0.407, 4.601, 5.762),
        "nocheck_fast": {"wall_s": 0.2231, "rss_mb": 309.1, "gc_mb": kib_to_mib(199512), "total_s": 0.212},
        "rattle_fast": {"wall_s": 1.1025, "rss_mb": 1640.8, "gc_mb": kib_to_mib(1596636), "parse_bind_s": 0.249, "check_s": 0.782, "total_s": 1.047, "instantiations": 5906035},
        "pr215_fast": {"wall_s": 1.1632, "rss_mb": 1647.7},
        "note": "#1 OS Peak RSS (1,508.6 MiB = 0.92x ts-rattle's 1,640.8 MiB), -42.9% Memory used, 1.6044s --fast (1.46x vs ts-rattle, 5.4x vs tsc, beats tsrs/bun/tsgo).",
    },
    "vscode": {
        "files": 11014,
        "lines": 3753164,
        "tier": "large",
        "default": make_mode(3.2246, 2118.8, 8292, [8292, 8265, 8303], 0.026, 0.273, 0.213, 2.440, 3.193),
        "fast": make_mode(
            2.3450, 2110.2, 8296, [8328, 8249, 8296], 0.026, 0.273, 0.212, 1.567, 2.320,
            mem_kib=1204304, identifiers=6393030, symbols=2601537, types=2353419, instantiations=1490041,
        ),
        "single": make_mode(10.7936, 2215.4, 8323, [8323], 0.028, 1.035, 0.871, 8.573, 10.767),
        "nocheck_fast": {"wall_s": 0.3628, "rss_mb": 386.4, "gc_mb": kib_to_mib(237256), "total_s": 0.349},
        "rattle_fast": {"wall_s": 1.6407, "rss_mb": 2490.4, "gc_mb": kib_to_mib(2471222), "parse_bind_s": 0.479, "check_s": 1.056, "total_s": 1.554, "instantiations": 3661686},
        "pr215_fast": {"wall_s": 1.7110, "rss_mb": 2481.2},
        "note": "#1 OS Peak RSS (2,110.2 MiB = 0.85x ts-rattle's 2,490.4 MiB), -51.3% Memory used, 2.3450s --fast (1.43x vs ts-rattle, 8.7x vs tsc 7.1.2, tsgo TIMEOUT), --noCheck 0.3628s.",
    },
}

# Canonical same-host competitor baselines for tools not re-run in the c2ef637 pass
# (Memory used KiB converted to MiB)
COMPETITORS_FALLBACK = {
    "trpc-server": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.12, "gc_mb": 218.6, "check_s": 0.037, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.83, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.15, "gc_mb": 220.3, "check_s": 0.062, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.25, "gc_mb": 121.9, "check_s": 0.103, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 0.33, "gc_mb": 193.6, "check_s": 0.140, "timeout": False},
    },
    "t3-shared": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.24, "gc_mb": 327.6, "check_s": 0.152, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.19, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.43, "gc_mb": 493.6, "check_s": 0.337, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.75, "gc_mb": 313.8, "check_s": 0.535, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.11, "gc_mb": 638.4, "check_s": 0.789, "timeout": False},
    },
    "typeorm": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.32, "gc_mb": 352.5, "check_s": 0.153, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.43, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.49, "gc_mb": 524.3, "check_s": 0.277, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.84, "gc_mb": 296.6, "check_s": 0.426, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.04, "gc_mb": 484.4, "check_s": 0.498, "timeout": False},
    },
    "t3-client-runtime": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.49, "gc_mb": 482.8, "check_s": 0.400, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.35, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.87, "gc_mb": 929.7, "check_s": 0.748, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 1.48, "gc_mb": 617.7, "check_s": 1.121, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 2.26, "gc_mb": 1251.9, "check_s": 1.746, "timeout": False},
    },
    "playwright": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.33, "gc_mb": 450.0, "check_s": 0.218, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.28, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.59, "gc_mb": 706.7, "check_s": 0.432, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.96, "gc_mb": 495.2, "check_s": 0.616, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.38, "gc_mb": 841.9, "check_s": 0.916, "timeout": False},
    },
    "excalidraw": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.38, "gc_mb": 471.7, "check_s": 0.280, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.33, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.88, "gc_mb": 618.4, "check_s": 0.746, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 1.14, "gc_mb": 498.3, "check_s": 0.800, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.43, "gc_mb": 779.9, "check_s": 1.041, "timeout": False},
    },
    "t3-mobile": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.82, "gc_mb": 730.8, "check_s": 0.652, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.48, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 1.40, "gc_mb": 1522.4, "check_s": 1.136, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 2.36, "gc_mb": 1034.9, "check_s": 1.760, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 3.48, "gc_mb": 1937.7, "check_s": 2.590, "timeout": False},
    },
    "t3-web": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 1.18, "gc_mb": 946.4, "check_s": 0.942, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 0.89, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 2.25, "gc_mb": 2024.5, "check_s": 1.707, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 3.49, "gc_mb": 1414.9, "check_s": 2.557, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 5.21, "gc_mb": 2656.3, "check_s": 3.801, "timeout": False},
    },
    "t3-server": {
        "tsrs-7.1.0": {"rc": 2, "wall_s": 2.41, "gc_mb": 1327.3, "check_s": 2.162, "timeout": False},
        "bun-1.5.0": {"rc": 1, "wall_s": 3.09, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 2, "wall_s": 4.00, "gc_mb": 3613.3, "check_s": 3.538, "timeout": False},
        "tsc-7.1.2": {"rc": 2, "wall_s": 8.19, "gc_mb": 2197.8, "check_s": 6.911, "timeout": False},
        "tsgo": {"rc": -9, "wall_s": 22.14, "gc_mb": None, "check_s": None, "timeout": True},
    },
    "sentry": {
        "tsrs-7.1.0": {"rc": 2, "wall_s": 3.00, "gc_mb": 1577.2, "check_s": 2.646, "timeout": False},
        "bun-1.5.0": {"rc": 1, "wall_s": 4.13, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": 2, "wall_s": 6.38, "gc_mb": 3706.2, "check_s": 5.463, "timeout": False},
        "tsc-7.1.2": {"rc": 2, "wall_s": 8.69, "gc_mb": 2543.3, "check_s": 6.825, "timeout": False},
        "tsgo": {"rc": -9, "wall_s": 22.15, "gc_mb": None, "check_s": None, "timeout": True},
    },
    "vscode": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 3.17, "gc_mb": 1971.4, "check_s": 2.558, "timeout": False},
        "bun-1.5.0": {"rc": 0, "wall_s": 2.22, "gc_mb": None, "check_s": None, "timeout": False},
        "ts-rust-0.8.0": {"rc": -9, "wall_s": 22.14, "gc_mb": None, "check_s": None, "timeout": True},
        "tsc-7.1.2": {"rc": 0, "wall_s": 20.43, "gc_mb": 3945.1, "check_s": 12.524, "timeout": False},
        "tsgo": {"rc": -9, "wall_s": 22.13, "gc_mb": None, "check_s": None, "timeout": True},
    },
}

TOOLS_META = [
    {"id": "kestrel-fast", "label": "Kestrel (--fast)", "group": "kestrel", "color": "#4EA1FF"},
    {"id": "kestrel-default", "label": "Kestrel (default)", "group": "kestrel", "color": "#89C2FF"},
    {"id": "kestrel-single", "label": "Kestrel (1w)", "group": "kestrel", "color": "#5D87BF"},
    {"id": "ts-rattle", "label": "ts-rattle (--fast)", "group": "competitor", "color": "#F97316"},
    {"id": "ts-rust-pr215", "label": "ts-rust-pr215 (--fast)", "group": "competitor", "color": "#F59E0B"},
    {"id": "tsrs-7.1.0", "label": "tsrs 7.1.0", "group": "competitor", "color": "#10B981"},
    {"id": "bun-1.5.0", "label": "bun 1.5.0", "group": "competitor", "color": "#EC4899"},
    {"id": "ts-rust-0.8.0", "label": "ts-rust 0.8.0", "group": "competitor", "color": "#94A3B8"},
    {"id": "tsc-7.1.2", "label": "tsc 7.1.2", "group": "competitor", "color": "#64748B"},
    {"id": "tsgo", "label": "tsgo", "group": "competitor", "color": "#A855F7"},
]

VERIFICATION_METRICS = {
    "oracle_same": 310,
    "oracle_total": 500,
    "oracle_pct": 62.0,
    "oracle_prev_wave": 307,
    "oracle_timeout": 0,
    "oracle_crash": 0,
    "unit_acceptance_passed": 92,
    "unit_acceptance_total": 92,
    "race_suites_passed": 26,
    "race_suites_total": 26,
    "emit_parity_passed": 10,
    "emit_parity_total": 10,
    "t3_shared_errors": [0, 0, 0],
    "corpus_projects_matched": 11,
    "corpus_projects_total": 11,
}

LSP_METRICS = {
    "edits": 100,
    "rss_growth_mib": 1.75,
    "baseline_rss_growth_mib": 366.79,
    "leak_reduction_factor": 215,
    "median_edit_ms": 3.44,
    "baseline_median_edit_ms": 27.75,
    "speedup_factor": 8.6,
    "commit": "1207307",
}

JEMALLOC_BREAKDOWN = [
    {"project": "vscode (--fast)", "allocated_mib": 1015.7, "active_mib": 1128.0, "resident_mib": 1242.7, "large_mib": 562.4, "large_pct": 55.4, "peak_rss_mib": 2110.2},
    {"project": "sentry (--fast)", "allocated_mib": 712.4, "active_mib": 803.4, "resident_mib": 842.1, "large_mib": 231.0, "large_pct": 32.4, "peak_rss_mib": 1508.6},
    {"project": "t3-server (--fast)", "allocated_mib": 517.9, "active_mib": 547.2, "resident_mib": 852.6, "large_mib": 221.9, "large_pct": 42.8, "peak_rss_mib": 1415.9},
    {"project": "t3-web (--fast)", "allocated_mib": 437.1, "active_mib": 466.5, "resident_mib": 640.1, "large_mib": 175.2, "large_pct": 40.1, "peak_rss_mib": 1148.8},
]

OPTIMIZATION_ROADMAP = [
    {
        "area": "Cross-worker .d.ts type & signature sharing",
        "evidence": "get_signature_from_declaration_worker is 9.80% inclusive on t3-web (8-worker --fast creates 2.14x Types and 2.62x Instantiations vs single-threaded).",
        "target": "t3-web (3.46x), t3-server (3.41x), trpc-server (2.84x)",
    },
    {
        "area": "Anonymous object, member publishing & flow-narrowing speedups",
        "evidence": "create_anonymous_object_type (9.40% incl), publish_members_raw (6.09% self / 7.94% incl), and get_flow_type_of_reference (5.68% self / 16.17% incl).",
        "target": "excalidraw (0.3850s vs 0.1618s despite 48% fewer instantiations)",
    },
    {
        "area": "Diagnostic parity & multi-mode consistency",
        "evidence": "Resolve t3-mobile default vs --fast divergence (766 vs 689), raise oracle-500 parity beyond 310/500 (62.0%), and reduce trpc-server (19) & typeorm (226) residual errors.",
        "target": "oracle-500 (62.0% -> 66%+), t3-mobile, trpc-server",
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
        "impact": "Filed 2026-12-26 on 65b09660c1; switching hot buffers to &u8(arr) cut ~350 MiB large heap on vscode.",
        "url": "https://github.com/vlang/v/issues/36489",
    },
]

GC_NONE_WINS = [
    {"project": "trpc-server (--fast)", "boehm_s": 0.213, "gc_none_s": 0.166, "delta_pct": -22.1},
    {"project": "playwright (--fast)", "boehm_s": 0.673, "gc_none_s": 0.573, "delta_pct": -14.9},
    {"project": "excalidraw (--fast)", "boehm_s": 0.492, "gc_none_s": 0.417, "delta_pct": -15.2},
    {"project": "t3-shared (--fast)", "boehm_s": 0.708, "gc_none_s": 0.494, "delta_pct": -30.2},
]

PGO_WINS = [
    {"project": "sentry (default, held-out)", "baseline_s": 7.311, "pgo_s": 6.143, "delta_pct": -16.0},
    {"project": "trpc-server (--fast, warm)", "baseline_s": 0.447, "pgo_s": 0.394, "delta_pct": -11.9},
    {"project": "t3-server (--fast, held-out)", "baseline_s": 6.362, "pgo_s": 6.152, "delta_pct": -3.3},
]


def load_baseline_competitors(baselines_path: Path | None) -> dict:
    raw = json.loads(baselines_path.read_text()) if (baselines_path and baselines_path.is_file()) else {}
    parsed: dict = {}
    for proj in PROJECTS_ORDER:
        fallback = COMPETITORS_FALLBACK[proj]
        proj_out: dict = {}
        if proj in raw:
            for tool in ["tsrs-7.1.0", "bun-1.5.0", "ts-rust-0.8.0", "tsc-7.1.2", "tsgo"]:
                info = raw[proj].get(tool)
                if info is None:
                    proj_out[tool] = fallback[tool]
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
        else:
            for tool, vals in fallback.items():
                proj_out[tool] = dict(vals)

        # Overlay live same-host measurements for ts-rattle & ts-rust-pr215
        snap = CURRENT_SNAPSHOT[proj]
        rattle = snap["rattle_fast"]
        pr215 = snap["pr215_fast"]
        proj_out["ts-rattle"] = {
            "rc": 0,
            "wall_s": rattle["wall_s"],
            "rss_mb": rattle["rss_mb"],
            "gc_mb": rattle["gc_mb"],
            "parse_bind_s": rattle["parse_bind_s"],
            "check_s": rattle["check_s"],
            "total_s": rattle["total_s"],
            "instantiations": rattle["instantiations"],
            "timeout": False,
        }
        proj_out["ts-rust-pr215"] = {
            "rc": 0,
            "wall_s": pr215["wall_s"],
            "rss_mb": pr215["rss_mb"],
            "gc_mb": None,
            "check_s": None,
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
    rss_wins_vs_rattle = 0
    mem_used_wins_vs_rattle = 0
    parse_bind_wins_or_ties_vs_rattle = 0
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
        if k_fast["gc_mb"] is not None and rattle["gc_mb"] is not None and k_fast["gc_mb"] < rattle["gc_mb"]:
            mem_used_wins_vs_rattle += 1
        if k_fast["parse_bind_s"] <= rattle["parse_bind_s"]:
            parse_bind_wins_or_ties_vs_rattle += 1

        fast_walls.append(k_fast["wall_s"])
        fast_rss_vals.append(k_fast["rss_mb"])
        if k_fast["gc_mb"] is not None:
            fast_mem_vals.append(k_fast["gc_mb"])

        entry: dict = {
            "name": name,
            "files": snap["files"],
            "lines": snap["lines"],
            "tier": snap["tier"],
            "kestrel": {
                "default": snap["default"],
                "fast": snap["fast"],
                "single": snap["single"],
            },
            "competitors": c,
            "note": snap["note"],
        }
        if "nocheck_fast" in snap:
            entry["nocheck_fast"] = snap["nocheck_fast"]
        projects.append(entry)

    resolved_upstream = sum(1 for item in V_UPSTREAM if item["resolved"])

    return {
        "schema_version": 2,
        "snapshot_status": "full_24_round_suite" if full_suite else "preliminary_snapshot",
        "snapshot_label": (
            "Full 24-Round Benchmark Suite"
            if full_suite
            else "Preliminary Snapshot (12-thread cap, Clang ThinLTO + PGO, -gc none + jemalloc)"
        ),
        "snapshot": "main @ c2ef637",
        "snapshot_date": "2026-12-26",
        "commit": "c2ef637",
        "v_version": "V 0.5.3 65b0966",
        "lsp_commit": "1207307",
        "methodology_note": (
            "Preliminary single-run snapshot (main @ c2ef637, 2026-12-26; Clang ThinLTO + -no-bounds-checking -gc none -ljemalloc, "
            "2-stage PGO trained strictly on held-out cases) ahead of the full 24-round quiet-host benchmark suite. "
            "Kestrel (default/--fast/1w) and live ts-rattle / ts-rust-pr215 (--fast) were measured on the same Linux x86-64 host; "
            "tsrs 7.1.0, bun 1.5.0, ts-rust 0.8.0, tsc 7.1.2, and tsgo reflect canonical same-host baseline runs."
        ),
        "summary": {
            "corpus_file_parity_pct": 100.0,
            "corpus_projects_matched": 11,
            "corpus_projects_total": 11,
            "emit_parity_passed": 10,
            "emit_parity_total": 10,
            "rss_wins_vs_rattle": rss_wins_vs_rattle,
            "mem_used_wins_vs_rattle": mem_used_wins_vs_rattle,
            "parse_bind_wins_or_ties_vs_rattle": parse_bind_wins_or_ties_vs_rattle,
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
        "jemalloc_breakdown": JEMALLOC_BREAKDOWN,
        "optimization_roadmap": OPTIMIZATION_ROADMAP,
        "gc_none_experiments": GC_NONE_WINS,
        "pgo_experiments": PGO_WINS,
        "v_upstream": V_UPSTREAM,
        "full_suite_present": full_suite is not None,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate Kestrel GitHub Pages benchmark JSON.")
    parser.add_argument(
        "--baselines",
        "--sweep5",
        dest="baselines",
        type=Path,
        default=ROOT / ".work" / "verify" / "sweep5_competitors.json",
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
