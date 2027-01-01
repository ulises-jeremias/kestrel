#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads live benchmark JSON via --audit <path> when supplied, or full suite
results from bench/results/**/result.json when schema-compatible. Otherwise
emits the verified 94417fe (2026-12-31, v0.7.12-preview.1) benchmark snapshot compiled with
V 0.5.3 f6e6698, Clang ThinLTO + profile-guided optimization (-gc none + jemalloc).
"""

from __future__ import annotations

import argparse
import json
import math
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

PROJECT_TIERS = {
    "trpc-server": "medium",
    "t3-shared": "t3",
    "typeorm": "medium",
    "t3-client-runtime": "t3",
    "excalidraw": "medium",
    "playwright": "medium",
    "t3-mobile": "t3",
    "t3-web": "large",
    "t3-server": "large",
    "sentry": "large",
    "vscode": "large",
}

PROJECT_NOTES = {'trpc-server': '0 errors across all 3 modes (TS2307=0). Tied --fast vs ts-rattle (0.0678s vs 0.0678s, '
                '1.000x); wins --singleThreaded (0.968x) and --fast Check (0.033s vs 0.039s). Beats Bun '
                '1.5.0 (0.0708s vs 0.1292s) and tsc 7.1.2 (0.1873s, 0.378x), --noCheck 0.507x (0.623x '
                'RSS), PGO 1.003x (-0.3%).',
 't3-shared': '9 errors across all 3 modes. Wins default wall (0.788x) & RSS (0.884x) and ST RSS (0.992x). '
              'Beats Bun 1.5.0 (0.1539s vs 0.2058s) and tsc 7.1.2 (0.6415s, 0.240x), --noCheck 0.534x '
              '(0.596x RSS), PGO 0.983x (+1.8%).',
 'typeorm': '195 errors (--fast/default; 202 --singleThreaded). Wins --singleThreaded (0.6479s vs 0.6999s, '
            '0.926x) and --fast Check (0.113s vs 0.122s). Beats tsc 7.1.2 (0.2484s vs 0.7041s, 0.353x), '
            '--noCheck 0.479x (0.520x RSS), PGO 0.916x (+8.4%).',
 't3-client-runtime': '632 errors across all 3 modes. Wins default wall (0.673x) & RSS (0.629x), --fast '
                      'RSS (0.988x), and ST RSS (0.930x). Beats Bun 1.5.0 (0.2920s vs 0.5060s) and tsc '
                      '7.1.2 (1.2800s, 0.228x), --noCheck 0.475x (0.506x RSS), PGO 0.905x (+9.5%).',
 'excalidraw': '454 errors (--fast, 453-460 default, 470 ST). ASan+UBSan clean in both --fast and '
               '--singleThreaded on the default 8 MiB stack. Wins --singleThreaded (0.7386s vs 0.7563s, '
               '0.977x) and default RSS (0.950x); beats tsc 7.1.2 (0.4028s vs 0.9401s, 0.428x), --noCheck '
               '0.508x (0.475x RSS), PGO 0.931x (+6.9%). Note: head-to-head default wall vs '
               'v0.7.11-preview.1 showed +10.27% (load1=2.90) while CPU time improved -1.22%.',
 'playwright': '357-361 errors (--fast; 359-361 default, 359 ST). Wins default wall (0.898x) & RSS '
               '(0.903x) and --singleThreaded (0.6447s vs 0.6991s, 0.922x). Beats Bun 1.5.0 (0.2537s vs '
               '0.3213s) and tsc 7.1.2 (0.8007s, 0.317x), --noCheck 0.556x (0.548x RSS), PGO 0.947x '
               '(+5.3%).',
 't3-mobile': '943 errors across all 3 modes (-2 vs v0.7.11-preview.1). Wins default wall (0.780x) & RSS '
              '(0.632x), --fast RSS (0.929x), and --singleThreaded wall (1.3401s vs 1.3669s, 0.980x) & RSS '
              '(0.937x). Beats tsc 7.1.2 (0.5669s vs 2.1610s, 0.262x), --noCheck 0.492x (0.412x RSS), PGO '
              '0.913x (+8.7%).',
 't3-web': '1,754-1,759 errors (--fast; 1,759-1,760 default, 1,760 ST). Initial --fast round spiked '
           '([0.7381, 0.9756, 0.7016], load1=3.25) and was rerun once (0.7440s vs 0.5387s, 1.381x). Wins '
           'default RSS (0.728x), --fast RSS (0.954x), ST RSS (0.957x). Beats tsc 7.1.2 (1.3015s vs '
           '3.2497s, 0.400x), --noCheck 0.489x (0.334x RSS), PGO 0.990x (+1.0%).',
 't3-server': '1,413 errors (--fast, 1,414 default, 1,416 ST, -2 vs v0.7.11-preview.1). Head-to-head vs '
              'v0.7.11-preview.1: -6.35% wall / -6.61% CPU / -28.6 MiB RSS (--fast), -2.74% / -32.8 MiB '
              '(default), -2.71% / -38.3 MiB (ST); internal rss_peak 921.6 -> 872.1 MiB (-49.5 MiB). Wins '
              'default RSS (0.718x), --fast RSS (0.909x), --noCheck 0.508x (0.352x RSS), PGO 0.908x '
              '(+9.2%).',
 'sentry': 'Wins all 3 modes vs ts-rattle: --fast 1.1337s vs 1.4015s (0.809x, 0.751x RSS, Check 0.780s vs '
           '1.109s), default 1.5357s vs 2.3738s (0.647x, 2.77x faster than Bun 1.5.0 4.2552s, 0.703x RSS), '
           'ST 4.9016s vs 6.0324s (0.812x, 0.865x RSS, -23.4 MiB vs v0.7.11-preview.1). 6,457 ST errors '
           "(-192 vs v0.7.11-preview.1; all 37/37 '& void' fixed).",
 'vscode': 'Largest repo (3.75M lines). Uncontended --fast win: 2.0979s vs 2.1145s (0.992x, -701.3 MiB '
           'RSS: 1,758.8 vs 2,460.1 MiB, Check 1.232s vs 1.464s); head-to-head --fast vs '
           'v0.7.11-preview.1: -3.69% wall / -4.16% CPU. default RSS 0.716x, ST RSS 0.901x, --noCheck '
           '0.475x (0.195x RSS), PGO 0.961x (+3.9%). 8,200-8,201 --fast errors (ST 8,192).'}

# Verified snapshot at 94417fe (2026-12-31, v0.7.12-preview.1, V 0.5.3 f6e6698, clang 23.1.7)
# 11 repos x 3 modes + --fast --noCheck + PGO vs plain ThinLTO (1 warmup + 3 counterbalanced rounds, os.wait4)
CURRENT_SNAPSHOT = {'trpc-server': {'files': 944,
                 'lines': 210271,
                 'tier': 'medium',
                 'fast': {'wall_s': 0.0678,
                          'min_wall_s': 0.0661,
                          'rss_mb': 161.4,
                          'parse_s': 0.014,
                          'bind_s': 0.006,
                          'check_s': 0.033,
                          'non_check_s': 0.035,
                          'types': 46735,
                          'instantiations': 75826,
                          'errors': 0,
                          'errors_runs': [0, 0, 0],
                          'minflt_med': 16045},
                 'default': {'wall_s': 0.0708,
                             'min_wall_s': 0.07,
                             'rss_mb': 142.2,
                             'parse_s': 0.013,
                             'bind_s': 0.006,
                             'check_s': 0.037,
                             'types': 46287,
                             'instantiations': 74711,
                             'errors': 0,
                             'errors_runs': [0, 0, 0],
                             'minflt_med': 12213},
                 'single': {'wall_s': 0.1568,
                            'min_wall_s': 0.156,
                            'rss_mb': 111.0,
                            'parse_s': 0.042,
                            'bind_s': 0.02,
                            'check_s': 0.082,
                            'types': 63388,
                            'instantiations': 97836,
                            'errors': 0,
                            'errors_runs': [0, 0, 0],
                            'minflt_med': 5933},
                 'rattle_fast': {'wall_s': 0.0678,
                                 'min_wall_s': 0.0647,
                                 'rss_mb': 127.1,
                                 'check_s': 0.039,
                                 'types': 73747,
                                 'instantiations': 245717,
                                 'errs': 0},
                 'bun_default': {'rc': 0, 'wall_s': 0.1292, 'rss_mb': 116.7, 'errs': 0, 'timeout': False},
                 'default_cmp': {'k_wall_s': 0.0708,
                                 'r_wall_s': 0.0686,
                                 'k_rss_mb': 142.2,
                                 'r_rss_mb': 130.8,
                                 'ratio': 1.0321,
                                 'rss_ratio': 1.0872,
                                 'win': False},
                 'single_cmp': {'k_wall_s': 0.1568,
                                'r_wall_s': 0.162,
                                'k_rss_mb': 111.0,
                                'r_rss_mb': 104.8,
                                'ratio': 0.9679,
                                'rss_ratio': 1.0592,
                                'win': True},
                 'nocheck_cmp': {'k_wall_s': 0.017,
                                 'r_wall_s': 0.0335,
                                 'k_rss_mb': 62.7,
                                 'r_rss_mb': 100.7,
                                 'ratio': 0.5075,
                                 'rss_ratio': 0.6226,
                                 'win': True},
                 'pgo_cmp': {'pgo_wall_s': 0.0707,
                             'plain_wall_s': 0.0705,
                             'pgo_over_plain_wall': 1.0028,
                             'speedup_pct': -0.28,
                             'pgo_rss_mib': 164.2,
                             'plain_rss_mib': 159.6,
                             'pgo_over_plain_rss': 1.0288},
                 'note': '0 errors across all 3 modes (TS2307=0). Tied --fast vs ts-rattle (0.0678s vs '
                         '0.0678s, 1.000x); wins --singleThreaded (0.968x) and --fast Check (0.033s vs '
                         '0.039s). Beats Bun 1.5.0 (0.0708s vs 0.1292s) and tsc 7.1.2 (0.1873s, 0.378x), '
                         '--noCheck 0.507x (0.623x RSS), PGO 1.003x (-0.3%).'},
 't3-shared': {'files': 781,
               'lines': 432149,
               'tier': 't3',
               'fast': {'wall_s': 0.139,
                        'min_wall_s': 0.1381,
                        'rss_mb': 248.6,
                        'parse_s': 0.017,
                        'bind_s': 0.007,
                        'check_s': 0.093,
                        'non_check_s': 0.046,
                        'types': 190223,
                        'instantiations': 579230,
                        'errors': 9,
                        'errors_runs': [9, 9, 9],
                        'minflt_med': 25553},
               'default': {'wall_s': 0.1539,
                           'min_wall_s': 0.1527,
                           'rss_mb': 221.6,
                           'parse_s': 0.017,
                           'bind_s': 0.007,
                           'check_s': 0.112,
                           'types': 187983,
                           'instantiations': 501503,
                           'errors': 9,
                           'errors_runs': [9, 9, 9],
                           'minflt_med': 21094},
               'single': {'wall_s': 0.4161,
                          'min_wall_s': 0.4068,
                          'rss_mb': 181.3,
                          'parse_s': 0.054,
                          'bind_s': 0.027,
                          'check_s': 0.318,
                          'types': 251759,
                          'instantiations': 550270,
                          'errors': 9,
                          'errors_runs': [9, 9, 9],
                          'minflt_med': 12551},
               'rattle_fast': {'wall_s': 0.1105,
                               'min_wall_s': 0.11,
                               'rss_mb': 216.9,
                               'check_s': 0.071,
                               'types': 195609,
                               'instantiations': 800888,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.2058, 'rss_mb': 174.6, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.1539,
                               'r_wall_s': 0.1952,
                               'k_rss_mb': 221.6,
                               'r_rss_mb': 250.7,
                               'ratio': 0.7884,
                               'rss_ratio': 0.8839,
                               'win': True},
               'single_cmp': {'k_wall_s': 0.4161,
                              'r_wall_s': 0.3852,
                              'k_rss_mb': 181.3,
                              'r_rss_mb': 182.8,
                              'ratio': 1.0802,
                              'rss_ratio': 0.9918,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0197,
                               'r_wall_s': 0.0369,
                               'k_rss_mb': 73.7,
                               'r_rss_mb': 123.7,
                               'ratio': 0.5339,
                               'rss_ratio': 0.5958,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.1403,
                           'plain_wall_s': 0.1428,
                           'pgo_over_plain_wall': 0.9825,
                           'speedup_pct': 1.75,
                           'pgo_rss_mib': 247.9,
                           'plain_rss_mib': 246.6,
                           'pgo_over_plain_rss': 1.0053},
               'note': '9 errors across all 3 modes. Wins default wall (0.788x) & RSS (0.884x) and ST RSS '
                       '(0.992x). Beats Bun 1.5.0 (0.1539s vs 0.2058s) and tsc 7.1.2 (0.6415s, 0.240x), '
                       '--noCheck 0.534x (0.596x RSS), PGO 0.983x (+1.8%).'},
 'typeorm': {'files': 3568,
             'lines': 386097,
             'tier': 'medium',
             'fast': {'wall_s': 0.2064,
                      'min_wall_s': 0.199,
                      'rss_mb': 300.0,
                      'parse_s': 0.025,
                      'bind_s': 0.015,
                      'check_s': 0.113,
                      'non_check_s': 0.093,
                      'types': 222351,
                      'instantiations': 347913,
                      'errors': 195,
                      'errors_runs': [195, 195, 195],
                      'minflt_med': 30011},
             'default': {'wall_s': 0.2484,
                         'min_wall_s': 0.2455,
                         'rss_mb': 269.5,
                         'parse_s': 0.024,
                         'bind_s': 0.016,
                         'check_s': 0.168,
                         'types': 218831,
                         'instantiations': 336427,
                         'errors': 195,
                         'errors_runs': [195, 195, 195],
                         'minflt_med': 25671},
             'single': {'wall_s': 0.6479,
                        'min_wall_s': 0.6449,
                        'rss_mb': 228.2,
                        'parse_s': 0.095,
                        'bind_s': 0.068,
                        'check_s': 0.452,
                        'types': 223247,
                        'instantiations': 325191,
                        'errors': 202,
                        'errors_runs': [202, 202, 202],
                        'minflt_med': 13447},
             'rattle_fast': {'wall_s': 0.1807,
                             'min_wall_s': 0.1702,
                             'rss_mb': 251.3,
                             'check_s': 0.122,
                             'types': 175686,
                             'instantiations': 312683,
                             'errs': 0},
             'bun_default': {'rc': 0, 'wall_s': 0.246, 'rss_mb': 172.2, 'errs': 0, 'timeout': False},
             'default_cmp': {'k_wall_s': 0.2484,
                             'r_wall_s': 0.224,
                             'k_rss_mb': 269.5,
                             'r_rss_mb': 255.0,
                             'ratio': 1.1089,
                             'rss_ratio': 1.0569,
                             'win': False},
             'single_cmp': {'k_wall_s': 0.6479,
                            'r_wall_s': 0.6999,
                            'k_rss_mb': 228.2,
                            'r_rss_mb': 216.9,
                            'ratio': 0.9257,
                            'rss_ratio': 1.0521,
                            'win': True},
             'nocheck_cmp': {'k_wall_s': 0.0433,
                             'r_wall_s': 0.0904,
                             'k_rss_mb': 95.1,
                             'r_rss_mb': 182.8,
                             'ratio': 0.479,
                             'rss_ratio': 0.5202,
                             'win': True},
             'pgo_cmp': {'pgo_wall_s': 0.199,
                         'plain_wall_s': 0.2172,
                         'pgo_over_plain_wall': 0.9162,
                         'speedup_pct': 8.38,
                         'pgo_rss_mib': 298.9,
                         'plain_rss_mib': 296.0,
                         'pgo_over_plain_rss': 1.0098},
             'note': '195 errors (--fast/default; 202 --singleThreaded). Wins --singleThreaded (0.6479s vs '
                     '0.6999s, 0.926x) and --fast Check (0.113s vs 0.122s). Beats tsc 7.1.2 (0.2484s vs '
                     '0.7041s, 0.353x), --noCheck 0.479x (0.520x RSS), PGO 0.916x (+8.4%).'},
 't3-client-runtime': {'files': 1398,
                       'lines': 480224,
                       'tier': 't3',
                       'fast': {'wall_s': 0.2386,
                                'min_wall_s': 0.2305,
                                'rss_mb': 305.1,
                                'parse_s': 0.021,
                                'bind_s': 0.01,
                                'check_s': 0.204,
                                'non_check_s': 0.035,
                                'types': 310543,
                                'instantiations': 721582,
                                'errors': 632,
                                'errors_runs': [632, 632, 632],
                                'minflt_med': 32973},
                       'default': {'wall_s': 0.292,
                                   'min_wall_s': 0.2888,
                                   'rss_mb': 277.2,
                                   'parse_s': 0.022,
                                   'bind_s': 0.01,
                                   'check_s': 0.23,
                                   'types': 296463,
                                   'instantiations': 638437,
                                   'errors': 632,
                                   'errors_runs': [632, 632, 632],
                                   'minflt_med': 27717},
                       'single': {'wall_s': 0.8621,
                                  'min_wall_s': 0.8505,
                                  'rss_mb': 242.5,
                                  'parse_s': 0.077,
                                  'bind_s': 0.041,
                                  'check_s': 0.723,
                                  'types': 404415,
                                  'instantiations': 697744,
                                  'errors': 632,
                                  'errors_runs': [632, 632, 632],
                                  'minflt_med': 19197},
                       'rattle_fast': {'wall_s': 0.2096,
                                       'min_wall_s': 0.1951,
                                       'rss_mb': 308.8,
                                       'check_s': 0.155,
                                       'types': 325599,
                                       'instantiations': 2773986,
                                       'errs': 0},
                       'bun_default': {'rc': 0,
                                       'wall_s': 0.506,
                                       'rss_mb': 241.3,
                                       'errs': 0,
                                       'timeout': False},
                       'default_cmp': {'k_wall_s': 0.292,
                                       'r_wall_s': 0.434,
                                       'k_rss_mb': 277.2,
                                       'r_rss_mb': 440.9,
                                       'ratio': 0.6728,
                                       'rss_ratio': 0.6287,
                                       'win': True},
                       'single_cmp': {'k_wall_s': 0.8621,
                                      'r_wall_s': 0.7367,
                                      'k_rss_mb': 242.5,
                                      'r_rss_mb': 260.7,
                                      'ratio': 1.1702,
                                      'rss_ratio': 0.9302,
                                      'win': False},
                       'nocheck_cmp': {'k_wall_s': 0.0224,
                                       'r_wall_s': 0.0472,
                                       'k_rss_mb': 75.1,
                                       'r_rss_mb': 148.3,
                                       'ratio': 0.4746,
                                       'rss_ratio': 0.5064,
                                       'win': True},
                       'pgo_cmp': {'pgo_wall_s': 0.2424,
                                   'plain_wall_s': 0.2677,
                                   'pgo_over_plain_wall': 0.9055,
                                   'speedup_pct': 9.45,
                                   'pgo_rss_mib': 300.6,
                                   'plain_rss_mib': 299.8,
                                   'pgo_over_plain_rss': 1.0027},
                       'note': '632 errors across all 3 modes. Wins default wall (0.673x) & RSS (0.629x), '
                               '--fast RSS (0.988x), and ST RSS (0.930x). Beats Bun 1.5.0 (0.2920s vs '
                               '0.5060s) and tsc 7.1.2 (1.2800s, 0.228x), --noCheck 0.475x (0.506x RSS), '
                               'PGO 0.905x (+9.5%).'},
 'excalidraw': {'files': 1504,
                'lines': 449971,
                'tier': 'medium',
                'fast': {'wall_s': 0.2726,
                         'min_wall_s': 0.2709,
                         'rss_mb': 313.6,
                         'parse_s': 0.025,
                         'bind_s': 0.013,
                         'check_s': 0.224,
                         'non_check_s': 0.049,
                         'types': 165903,
                         'instantiations': 161485,
                         'errors': 454,
                         'errors_runs': [454, 454, 454],
                         'minflt_med': 27614},
                'default': {'wall_s': 0.4028,
                            'min_wall_s': 0.376,
                            'rss_mb': 304.9,
                            'parse_s': 0.026,
                            'bind_s': 0.013,
                            'check_s': 0.331,
                            'types': 153871,
                            'instantiations': 128344,
                            'errors': 455,
                            'errors_runs': [460, 455, 453],
                            'minflt_med': 23569},
                'single': {'wall_s': 0.7386,
                           'min_wall_s': 0.7292,
                           'rss_mb': 253.9,
                           'parse_s': 0.09,
                           'bind_s': 0.051,
                           'check_s': 0.57,
                           'types': 242323,
                           'instantiations': 136424,
                           'errors': 470,
                           'errors_runs': [470, 470, 470],
                           'minflt_med': 12469},
                'rattle_fast': {'wall_s': 0.1792,
                                'min_wall_s': 0.1616,
                                'rss_mb': 286.7,
                                'check_s': 0.126,
                                'types': 210789,
                                'instantiations': 541686,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3454, 'rss_mb': 233.9, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.4028,
                                'r_wall_s': 0.3001,
                                'k_rss_mb': 304.9,
                                'r_rss_mb': 321.1,
                                'ratio': 1.3422,
                                'rss_ratio': 0.9495,
                                'win': False},
                'single_cmp': {'k_wall_s': 0.7386,
                               'r_wall_s': 0.7563,
                               'k_rss_mb': 253.9,
                               'r_rss_mb': 241.0,
                               'ratio': 0.9766,
                               'rss_ratio': 1.0535,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0258,
                                'r_wall_s': 0.0508,
                                'k_rss_mb': 78.3,
                                'r_rss_mb': 164.8,
                                'ratio': 0.5079,
                                'rss_ratio': 0.4751,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2814,
                            'plain_wall_s': 0.3021,
                            'pgo_over_plain_wall': 0.9315,
                            'speedup_pct': 6.85,
                            'pgo_rss_mib': 318.5,
                            'plain_rss_mib': 318.8,
                            'pgo_over_plain_rss': 0.9991},
                'note': '454 errors (--fast, 453-460 default, 470 ST). ASan+UBSan clean in both --fast and '
                        '--singleThreaded on the default 8 MiB stack. Wins --singleThreaded (0.7386s vs '
                        '0.7563s, 0.977x) and default RSS (0.950x); beats tsc 7.1.2 (0.4028s vs 0.9401s, '
                        '0.428x), --noCheck 0.508x (0.475x RSS), PGO 0.931x (+6.9%). Note: head-to-head '
                        'default wall vs v0.7.11-preview.1 showed +10.27% (load1=2.90) while CPU time '
                        'improved -1.22%.'},
 'playwright': {'files': 1527,
                'lines': 586655,
                'tier': 'medium',
                'fast': {'wall_s': 0.2097,
                         'min_wall_s': 0.2068,
                         'rss_mb': 345.0,
                         'parse_s': 0.029,
                         'bind_s': 0.015,
                         'check_s': 0.134,
                         'non_check_s': 0.076,
                         'types': 225039,
                         'instantiations': 286762,
                         'errors': 359,
                         'errors_runs': [359, 357, 361],
                         'minflt_med': 30267},
                'default': {'wall_s': 0.2537,
                            'min_wall_s': 0.2524,
                            'rss_mb': 326.9,
                            'parse_s': 0.031,
                            'bind_s': 0.017,
                            'check_s': 0.172,
                            'types': 217359,
                            'instantiations': 253952,
                            'errors': 359,
                            'errors_runs': [359, 361, 359],
                            'minflt_med': 26374},
                'single': {'wall_s': 0.6447,
                           'min_wall_s': 0.6371,
                           'rss_mb': 284.1,
                           'parse_s': 0.105,
                           'bind_s': 0.061,
                           'check_s': 0.443,
                           'types': 251602,
                           'instantiations': 270553,
                           'errors': 359,
                           'errors_runs': [359, 359, 359],
                           'minflt_med': 16638},
                'rattle_fast': {'wall_s': 0.1862,
                                'min_wall_s': 0.1811,
                                'rss_mb': 321.7,
                                'check_s': 0.124,
                                'types': 351166,
                                'instantiations': 590252,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3213, 'rss_mb': 257.0, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.2537,
                                'r_wall_s': 0.2825,
                                'k_rss_mb': 326.9,
                                'r_rss_mb': 362.1,
                                'ratio': 0.8981,
                                'rss_ratio': 0.9028,
                                'win': True},
                'single_cmp': {'k_wall_s': 0.6447,
                               'r_wall_s': 0.6991,
                               'k_rss_mb': 284.1,
                               'r_rss_mb': 267.0,
                               'ratio': 0.9222,
                               'rss_ratio': 1.064,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0339,
                                'r_wall_s': 0.061,
                                'k_rss_mb': 104.1,
                                'r_rss_mb': 189.8,
                                'ratio': 0.5557,
                                'rss_ratio': 0.5485,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2107,
                            'plain_wall_s': 0.2224,
                            'pgo_over_plain_wall': 0.9474,
                            'speedup_pct': 5.26,
                            'pgo_rss_mib': 346.7,
                            'plain_rss_mib': 346.3,
                            'pgo_over_plain_rss': 1.0012},
                'note': '357-361 errors (--fast; 359-361 default, 359 ST). Wins default wall (0.898x) & '
                        'RSS (0.903x) and --singleThreaded (0.6447s vs 0.6991s, 0.922x). Beats Bun 1.5.0 '
                        '(0.2537s vs 0.3213s) and tsc 7.1.2 (0.8007s, 0.317x), --noCheck 0.556x (0.548x '
                        'RSS), PGO 0.947x (+5.3%).'},
 't3-mobile': {'files': 3893,
               'lines': 878179,
               'tier': 't3',
               'fast': {'wall_s': 0.3708,
                        'min_wall_s': 0.3588,
                        'rss_mb': 486.8,
                        'parse_s': 0.052,
                        'bind_s': 0.027,
                        'check_s': 0.252,
                        'non_check_s': 0.119,
                        'types': 438543,
                        'instantiations': 907106,
                        'errors': 943,
                        'errors_runs': [943, 943, 943],
                        'minflt_med': 44983},
               'default': {'wall_s': 0.5669,
                           'min_wall_s': 0.5633,
                           'rss_mb': 468.0,
                           'parse_s': 0.052,
                           'bind_s': 0.026,
                           'check_s': 0.438,
                           'types': 428303,
                           'instantiations': 819166,
                           'errors': 943,
                           'errors_runs': [943, 943, 943],
                           'minflt_med': 41051},
               'single': {'wall_s': 1.3401,
                          'min_wall_s': 1.338,
                          'rss_mb': 420.7,
                          'parse_s': 0.188,
                          'bind_s': 0.105,
                          'check_s': 1.032,
                          'types': 515714,
                          'instantiations': 826473,
                          'errors': 943,
                          'errors_runs': [943, 943, 943],
                          'minflt_med': 26754},
               'rattle_fast': {'wall_s': 0.3421,
                               'min_wall_s': 0.3358,
                               'rss_mb': 523.8,
                               'check_s': 0.237,
                               'types': 534842,
                               'instantiations': 3240566,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.562, 'rss_mb': 405.1, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.5669,
                               'r_wall_s': 0.7269,
                               'k_rss_mb': 468.0,
                               'r_rss_mb': 740.8,
                               'ratio': 0.7799,
                               'rss_ratio': 0.6317,
                               'win': True},
               'single_cmp': {'k_wall_s': 1.3401,
                              'r_wall_s': 1.3669,
                              'k_rss_mb': 420.7,
                              'r_rss_mb': 448.8,
                              'ratio': 0.9804,
                              'rss_ratio': 0.9374,
                              'win': True},
               'nocheck_cmp': {'k_wall_s': 0.0522,
                               'r_wall_s': 0.106,
                               'k_rss_mb': 119.1,
                               'r_rss_mb': 288.9,
                               'ratio': 0.4925,
                               'rss_ratio': 0.4123,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.3763,
                           'plain_wall_s': 0.412,
                           'pgo_over_plain_wall': 0.9133,
                           'speedup_pct': 8.67,
                           'pgo_rss_mib': 484.7,
                           'plain_rss_mib': 489.6,
                           'pgo_over_plain_rss': 0.99},
               'note': '943 errors across all 3 modes (-2 vs v0.7.11-preview.1). Wins default wall '
                       '(0.780x) & RSS (0.632x), --fast RSS (0.929x), and --singleThreaded wall (1.3401s '
                       'vs 1.3669s, 0.980x) & RSS (0.937x). Beats tsc 7.1.2 (0.5669s vs 2.1610s, 0.262x), '
                       '--noCheck 0.492x (0.412x RSS), PGO 0.913x (+8.7%).'},
 't3-web': {'files': 5396,
            'lines': 1234716,
            'tier': 'large',
            'fast': {'wall_s': 0.744,
                     'min_wall_s': 0.657,
                     'rss_mb': 719.1,
                     'parse_s': 0.074,
                     'bind_s': 0.038,
                     'check_s': 0.537,
                     'non_check_s': 0.207,
                     'types': 644367,
                     'instantiations': 1045456,
                     'errors': 1759,
                     'errors_runs': [1759, 1754, 1759],
                     'minflt_med': 43025},
            'default': {'wall_s': 1.3015,
                        'min_wall_s': 1.2626,
                        'rss_mb': 717.1,
                        'parse_s': 0.076,
                        'bind_s': 0.04,
                        'check_s': 1.159,
                        'types': 676879,
                        'instantiations': 1025801,
                        'errors': 1759,
                        'errors_runs': [1759, 1760, 1759],
                        'minflt_med': 38284},
            'single': {'wall_s': 2.3667,
                       'min_wall_s': 2.3641,
                       'rss_mb': 625.0,
                       'parse_s': 0.268,
                       'bind_s': 0.153,
                       'check_s': 1.887,
                       'types': 757823,
                       'instantiations': 1044618,
                       'errors': 1760,
                       'errors_runs': [1760, 1760, 1760],
                       'minflt_med': 44586},
            'rattle_fast': {'wall_s': 0.5387,
                            'min_wall_s': 0.5346,
                            'rss_mb': 753.7,
                            'check_s': 0.383,
                            'types': 744827,
                            'instantiations': 4349366,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 0.9559, 'rss_mb': 587.4, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.3015,
                            'r_wall_s': 1.0308,
                            'k_rss_mb': 717.1,
                            'r_rss_mb': 984.8,
                            'ratio': 1.2626,
                            'rss_ratio': 0.7282,
                            'win': False},
            'single_cmp': {'k_wall_s': 2.3667,
                           'r_wall_s': 2.1609,
                           'k_rss_mb': 625.0,
                           'r_rss_mb': 652.9,
                           'ratio': 1.0952,
                           'rss_ratio': 0.9573,
                           'win': False},
            'nocheck_cmp': {'k_wall_s': 0.0726,
                            'r_wall_s': 0.1483,
                            'k_rss_mb': 140.5,
                            'r_rss_mb': 420.1,
                            'ratio': 0.4895,
                            'rss_ratio': 0.3344,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 0.7532,
                        'plain_wall_s': 0.7605,
                        'pgo_over_plain_wall': 0.9904,
                        'speedup_pct': 0.96,
                        'pgo_rss_mib': 720.7,
                        'plain_rss_mib': 715.4,
                        'pgo_over_plain_rss': 1.0074},
            'note': '1,754-1,759 errors (--fast; 1,759-1,760 default, 1,760 ST). Initial --fast round '
                    'spiked ([0.7381, 0.9756, 0.7016], load1=3.25) and was rerun once (0.7440s vs 0.5387s, '
                    '1.381x). Wins default RSS (0.728x), --fast RSS (0.954x), ST RSS (0.957x). Beats tsc '
                    '7.1.2 (1.3015s vs 3.2497s, 0.400x), --noCheck 0.489x (0.334x RSS), PGO 0.990x '
                    '(+1.0%).'},
 't3-server': {'files': 3107,
               'lines': 1458241,
               'tier': 'large',
               'fast': {'wall_s': 1.5727,
                        'min_wall_s': 1.5534,
                        'rss_mb': 1019.3,
                        'parse_s': 0.089,
                        'bind_s': 0.055,
                        'check_s': 1.355,
                        'non_check_s': 0.218,
                        'types': 1595407,
                        'instantiations': 2942033,
                        'errors': 1413,
                        'errors_runs': [1413, 1413, 1413],
                        'minflt_med': 77444},
               'default': {'wall_s': 2.1102,
                           'min_wall_s': 2.1049,
                           'rss_mb': 1013.4,
                           'parse_s': 0.089,
                           'bind_s': 0.053,
                           'check_s': 1.902,
                           'types': 1571087,
                           'instantiations': 2791554,
                           'errors': 1414,
                           'errors_runs': [1414, 1414, 1414],
                           'minflt_med': 63893},
               'single': {'wall_s': 6.6228,
                          'min_wall_s': 6.5992,
                          'rss_mb': 1067.7,
                          'parse_s': 0.292,
                          'bind_s': 0.174,
                          'check_s': 6.157,
                          'types': 2564132,
                          'instantiations': 3335458,
                          'errors': 1416,
                          'errors_runs': [1416, 1416, 1416],
                          'minflt_med': 116633},
               'rattle_fast': {'wall_s': 0.8727,
                               'min_wall_s': 0.8695,
                               'rss_mb': 1121.6,
                               'check_s': 0.723,
                               'types': 1407059,
                               'instantiations': 10080123,
                               'errs': 1},
               'bun_default': {'rc': 1, 'wall_s': 1.4852, 'rss_mb': 803.6, 'errs': 1, 'timeout': False},
               'default_cmp': {'k_wall_s': 2.1102,
                               'r_wall_s': 1.934,
                               'k_rss_mb': 1013.4,
                               'r_rss_mb': 1412.4,
                               'ratio': 1.0911,
                               'rss_ratio': 0.7175,
                               'win': False},
               'single_cmp': {'k_wall_s': 6.6228,
                              'r_wall_s': 3.5737,
                              'k_rss_mb': 1067.7,
                              'r_rss_mb': 953.2,
                              'ratio': 1.8532,
                              'rss_ratio': 1.1201,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.078,
                               'r_wall_s': 0.1536,
                               'k_rss_mb': 167.7,
                               'r_rss_mb': 476.0,
                               'ratio': 0.5078,
                               'rss_ratio': 0.3523,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 1.5943,
                           'plain_wall_s': 1.755,
                           'pgo_over_plain_wall': 0.9084,
                           'speedup_pct': 9.16,
                           'pgo_rss_mib': 1013.5,
                           'plain_rss_mib': 1011.1,
                           'pgo_over_plain_rss': 1.0024},
               'note': '1,413 errors (--fast, 1,414 default, 1,416 ST, -2 vs v0.7.11-preview.1). '
                       'Head-to-head vs v0.7.11-preview.1: -6.35% wall / -6.61% CPU / -28.6 MiB RSS '
                       '(--fast), -2.74% / -32.8 MiB (default), -2.71% / -38.3 MiB (ST); internal rss_peak '
                       '921.6 -> 872.1 MiB (-49.5 MiB). Wins default RSS (0.718x), --fast RSS (0.909x), '
                       '--noCheck 0.508x (0.352x RSS), PGO 0.908x (+9.2%).'},
 'sentry': {'files': 12957,
            'lines': 2113224,
            'tier': 'large',
            'fast': {'wall_s': 1.1337,
                     'min_wall_s': 1.115,
                     'rss_mb': 1203.6,
                     'parse_s': 0.146,
                     'bind_s': 0.084,
                     'check_s': 0.78,
                     'non_check_s': 0.354,
                     'types': 1099791,
                     'instantiations': 1197404,
                     'errors': 6441,
                     'errors_runs': [6441, 6444, 6439],
                     'minflt_med': 120779},
            'default': {'wall_s': 1.5357,
                        'min_wall_s': 1.4989,
                        'rss_mb': 1197.6,
                        'parse_s': 0.141,
                        'bind_s': 0.081,
                        'check_s': 1.211,
                        'types': 1072911,
                        'instantiations': 1083937,
                        'errors': 6437,
                        'errors_runs': [6436, 6437, 6437],
                        'minflt_med': 130992},
            'single': {'wall_s': 4.9016,
                       'min_wall_s': 4.8911,
                       'rss_mb': 1184.2,
                       'parse_s': 0.554,
                       'bind_s': 0.353,
                       'check_s': 3.864,
                       'types': 1277862,
                       'instantiations': 1257999,
                       'errors': 6457,
                       'errors_runs': [6457, 6457, 6457],
                       'minflt_med': 118024},
            'rattle_fast': {'wall_s': 1.4015,
                            'min_wall_s': 1.2801,
                            'rss_mb': 1603.4,
                            'check_s': 1.109,
                            'types': 1907588,
                            'instantiations': 5868464,
                            'errs': 1},
            'bun_default': {'rc': 1, 'wall_s': 4.2552, 'rss_mb': 1126.2, 'errs': 1, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.5357,
                            'r_wall_s': 2.3738,
                            'k_rss_mb': 1197.6,
                            'r_rss_mb': 1702.6,
                            'ratio': 0.6469,
                            'rss_ratio': 0.7034,
                            'win': True},
            'single_cmp': {'k_wall_s': 4.9016,
                           'r_wall_s': 6.0324,
                           'k_rss_mb': 1184.2,
                           'r_rss_mb': 1368.6,
                           'ratio': 0.8125,
                           'rss_ratio': 0.8653,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.138,
                            'r_wall_s': 0.2632,
                            'k_rss_mb': 246.3,
                            'r_rss_mb': 724.7,
                            'ratio': 0.5243,
                            'rss_ratio': 0.3399,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.2006,
                        'plain_wall_s': 1.2859,
                        'pgo_over_plain_wall': 0.9337,
                        'speedup_pct': 6.63,
                        'pgo_rss_mib': 1195.9,
                        'plain_rss_mib': 1181.8,
                        'pgo_over_plain_rss': 1.0119},
            'note': 'Wins all 3 modes vs ts-rattle: --fast 1.1337s vs 1.4015s (0.809x, 0.751x RSS, Check '
                    '0.780s vs 1.109s), default 1.5357s vs 2.3738s (0.647x, 2.77x faster than Bun 1.5.0 '
                    '4.2552s, 0.703x RSS), ST 4.9016s vs 6.0324s (0.812x, 0.865x RSS, -23.4 MiB vs '
                    "v0.7.11-preview.1). 6,457 ST errors (-192 vs v0.7.11-preview.1; all 37/37 '& void' "
                    'fixed).'},
 'vscode': {'files': 11014,
            'lines': 3753164,
            'tier': 'large',
            'fast': {'wall_s': 2.0979,
                     'min_wall_s': 2.0546,
                     'rss_mb': 1758.8,
                     'parse_s': 0.364,
                     'bind_s': 0.215,
                     'check_s': 1.232,
                     'non_check_s': 0.866,
                     'types': 2012687,
                     'instantiations': 1507386,
                     'errors': 8201,
                     'errors_runs': [8201, 8201, 8200],
                     'minflt_med': 338264},
            'default': {'wall_s': 3.1637,
                        'min_wall_s': 3.0298,
                        'rss_mb': 1751.0,
                        'parse_s': 0.269,
                        'bind_s': 0.164,
                        'check_s': 2.34,
                        'types': 1991951,
                        'instantiations': 1441315,
                        'errors': 8195,
                        'errors_runs': [8193, 8195, 8196],
                        'minflt_med': 370781},
            'single': {'wall_s': 10.2677,
                       'min_wall_s': 10.12,
                       'rss_mb': 1987.3,
                       'parse_s': 1.217,
                       'bind_s': 0.774,
                       'check_s': 7.902,
                       'types': 2196900,
                       'instantiations': 1456095,
                       'errors': 8192,
                       'errors_runs': [8192, 8192, 8192],
                       'minflt_med': 439805},
            'rattle_fast': {'wall_s': 2.1145,
                            'min_wall_s': 2.0019,
                            'rss_mb': 2460.1,
                            'check_s': 1.464,
                            'types': 2880506,
                            'instantiations': 3661661,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 2.606, 'rss_mb': 1291.5, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 3.1637,
                            'r_wall_s': 2.9401,
                            'k_rss_mb': 1751.0,
                            'r_rss_mb': 2445.5,
                            'ratio': 1.0761,
                            'rss_ratio': 0.716,
                            'win': False},
            'single_cmp': {'k_wall_s': 10.2677,
                           'r_wall_s': 9.5432,
                           'k_rss_mb': 1987.3,
                           'r_rss_mb': 2205.1,
                           'ratio': 1.0759,
                           'rss_ratio': 0.9012,
                           'win': False},
            'nocheck_cmp': {'k_wall_s': 0.2077,
                            'r_wall_s': 0.4372,
                            'k_rss_mb': 280.5,
                            'r_rss_mb': 1437.9,
                            'ratio': 0.4751,
                            'rss_ratio': 0.1951,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.9768,
                        'plain_wall_s': 2.0563,
                        'pgo_over_plain_wall': 0.9613,
                        'speedup_pct': 3.87,
                        'pgo_rss_mib': 1751.3,
                        'plain_rss_mib': 1752.3,
                        'pgo_over_plain_rss': 0.9994},
            'note': 'Largest repo (3.75M lines). Uncontended --fast win: 2.0979s vs 2.1145s (0.992x, '
                    '-701.3 MiB RSS: 1,758.8 vs 2,460.1 MiB, Check 1.232s vs 1.464s); head-to-head --fast '
                    'vs v0.7.11-preview.1: -3.69% wall / -4.16% CPU. default RSS 0.716x, ST RSS 0.901x, '
                    '--noCheck 0.475x (0.195x RSS), PGO 0.961x (+3.9%). 8,200-8,201 --fast errors (ST '
                    '8,192).'}}

# Live tsc-7.1.2 (default) on 8 smaller repos inside 2.5 GiB cap; historical ref for 3 largest & other tools
COMPETITORS_REFERENCE = {'trpc-server': {'tsrs-7.1.0': {'rc': 0,
                                'wall_s': 0.12,
                                'gc_mb': 218.6,
                                'check_s': 0.037,
                                'timeout': False},
                 'ts-rust-0.8.0': {'rc': 0,
                                   'wall_s': 0.15,
                                   'gc_mb': 220.3,
                                   'check_s': 0.062,
                                   'timeout': False},
                 'tsc-7.1.2': {'rc': 0,
                               'wall_s': 0.1873,
                               'rss_mb': 177.6,
                               'check_s': 0.092,
                               'timeout': False},
                 'tsgo': {'rc': 0, 'wall_s': 0.33, 'gc_mb': 193.6, 'check_s': 0.14, 'timeout': False}},
 't3-shared': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 0.24, 'gc_mb': 327.6, 'check_s': 0.152, 'timeout': False},
               'ts-rust-0.8.0': {'rc': 0,
                                 'wall_s': 0.43,
                                 'gc_mb': 493.6,
                                 'check_s': 0.337,
                                 'timeout': False},
               'tsc-7.1.2': {'rc': 0,
                             'wall_s': 0.6415,
                             'rss_mb': 410.6,
                             'check_s': 0.533,
                             'timeout': False},
               'tsgo': {'rc': 0, 'wall_s': 1.11, 'gc_mb': 638.4, 'check_s': 0.789, 'timeout': False}},
 'typeorm': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 0.32, 'gc_mb': 352.5, 'check_s': 0.153, 'timeout': False},
             'ts-rust-0.8.0': {'rc': 0, 'wall_s': 0.49, 'gc_mb': 524.3, 'check_s': 0.277, 'timeout': False},
             'tsc-7.1.2': {'rc': 0, 'wall_s': 0.7041, 'rss_mb': 474.6, 'check_s': 0.42, 'timeout': False},
             'tsgo': {'rc': 0, 'wall_s': 1.04, 'gc_mb': 484.4, 'check_s': 0.498, 'timeout': False}},
 't3-client-runtime': {'tsrs-7.1.0': {'rc': 0,
                                      'wall_s': 0.49,
                                      'gc_mb': 482.8,
                                      'check_s': 0.4,
                                      'timeout': False},
                       'ts-rust-0.8.0': {'rc': 0,
                                         'wall_s': 0.87,
                                         'gc_mb': 929.7,
                                         'check_s': 0.748,
                                         'timeout': False},
                       'tsc-7.1.2': {'rc': 0,
                                     'wall_s': 1.28,
                                     'rss_mb': 782.1,
                                     'check_s': 1.172,
                                     'timeout': False},
                       'tsgo': {'rc': 0,
                                'wall_s': 2.26,
                                'gc_mb': 1251.9,
                                'check_s': 1.746,
                                'timeout': False}},
 'excalidraw': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 0.38, 'gc_mb': 471.7, 'check_s': 0.28, 'timeout': False},
                'ts-rust-0.8.0': {'rc': 0,
                                  'wall_s': 0.88,
                                  'gc_mb': 618.4,
                                  'check_s': 0.746,
                                  'timeout': False},
                'tsc-7.1.2': {'rc': 0,
                              'wall_s': 0.9401,
                              'rss_mb': 651.0,
                              'check_s': 0.762,
                              'timeout': False},
                'tsgo': {'rc': 0, 'wall_s': 1.43, 'gc_mb': 779.9, 'check_s': 1.041, 'timeout': False}},
 'playwright': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 0.33, 'gc_mb': 450.0, 'check_s': 0.218, 'timeout': False},
                'ts-rust-0.8.0': {'rc': 0,
                                  'wall_s': 0.59,
                                  'gc_mb': 706.7,
                                  'check_s': 0.432,
                                  'timeout': False},
                'tsc-7.1.2': {'rc': 0,
                              'wall_s': 0.8007,
                              'rss_mb': 626.6,
                              'check_s': 0.622,
                              'timeout': False},
                'tsgo': {'rc': 0, 'wall_s': 1.38, 'gc_mb': 841.9, 'check_s': 0.916, 'timeout': False}},
 't3-mobile': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 0.82, 'gc_mb': 730.8, 'check_s': 0.652, 'timeout': False},
               'ts-rust-0.8.0': {'rc': 0,
                                 'wall_s': 1.4,
                                 'gc_mb': 1522.4,
                                 'check_s': 1.136,
                                 'timeout': False},
               'tsc-7.1.2': {'rc': 0,
                             'wall_s': 2.161,
                             'rss_mb': 1377.9,
                             'check_s': 1.886,
                             'timeout': False},
               'tsgo': {'rc': 0, 'wall_s': 3.48, 'gc_mb': 1937.7, 'check_s': 2.59, 'timeout': False}},
 't3-web': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 1.18, 'gc_mb': 946.4, 'check_s': 0.942, 'timeout': False},
            'ts-rust-0.8.0': {'rc': 0, 'wall_s': 2.25, 'gc_mb': 2024.5, 'check_s': 1.707, 'timeout': False},
            'tsc-7.1.2': {'rc': 0, 'wall_s': 3.2497, 'rss_mb': 1748.3, 'check_s': 2.602, 'timeout': False},
            'tsgo': {'rc': 0, 'wall_s': 5.21, 'gc_mb': 2656.3, 'check_s': 3.801, 'timeout': False}},
 't3-server': {'tsrs-7.1.0': {'rc': 2, 'wall_s': 2.41, 'gc_mb': 1327.3, 'check_s': 2.162, 'timeout': False},
               'ts-rust-0.8.0': {'rc': 2,
                                 'wall_s': 4.0,
                                 'gc_mb': 3613.3,
                                 'check_s': 3.538,
                                 'timeout': False},
               'tsc-7.1.2': {'rc': 2, 'wall_s': 8.19, 'gc_mb': 2197.8, 'check_s': 6.911, 'timeout': False},
               'tsgo': {'rc': -9, 'wall_s': 22.14, 'gc_mb': None, 'check_s': None, 'timeout': True}},
 'sentry': {'tsrs-7.1.0': {'rc': 2, 'wall_s': 3.0, 'gc_mb': 1577.2, 'check_s': 2.646, 'timeout': False},
            'ts-rust-0.8.0': {'rc': 2, 'wall_s': 6.38, 'gc_mb': 3706.2, 'check_s': 5.463, 'timeout': False},
            'tsc-7.1.2': {'rc': 2, 'wall_s': 8.69, 'gc_mb': 2543.3, 'check_s': 6.825, 'timeout': False},
            'tsgo': {'rc': -9, 'wall_s': 22.15, 'gc_mb': None, 'check_s': None, 'timeout': True}},
 'vscode': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 3.17, 'gc_mb': 1971.4, 'check_s': 2.558, 'timeout': False},
            'ts-rust-0.8.0': {'rc': -9, 'wall_s': 22.14, 'gc_mb': None, 'check_s': None, 'timeout': True},
            'tsc-7.1.2': {'rc': 0, 'wall_s': 20.43, 'gc_mb': 3945.1, 'check_s': 12.524, 'timeout': False},
            'tsgo': {'rc': -9, 'wall_s': 22.13, 'gc_mb': None, 'check_s': None, 'timeout': True}}}

TOOLS_META = [
    {"id": "kestrel-fast", "label": "Kestrel (--fast)", "group": "kestrel", "color": "#4EA1FF"},
    {"id": "ts-rattle", "label": "ts-rattle (--fast)", "group": "competitor", "color": "#F97316"},
    {"id": "bun-1.5.0", "label": "Bun 1.5.0 (default)", "group": "competitor", "color": "#EC4899"},
    {"id": "tsrs-7.1.0", "label": "TSRS 7.1.0 (ref)", "group": "reference", "color": "#10B981"},
    {"id": "ts-rust-0.8.0", "label": "ts-rust 0.8.0 (ref)", "group": "reference", "color": "#94A3B8"},
    {"id": "tsc-7.1.2", "label": "tsc 7.1.2 (ref)", "group": "reference", "color": "#64748B"},
    {"id": "tsgo", "label": "tsgo (ref)", "group": "reference", "color": "#A855F7"},
]

VERIFICATION_METRICS = {
    "oracle_same": 490,
    "oracle_total": 500,
    "oracle_pct": 98.0,
    "oracle_ts712_same": 488,
    "oracle_ts712_pct": 97.6,
    "oracle_different": 10,
    "oracle_ts712_different": 12,
    "oracle_crash": 0,
    "oracle_timeouts": 0,
    "asan_hits": 0,
    "asan_checks": 9,
    "trpc_errors": 0
}

LSP_METRICS = {
    "edits": 60,
    "rss_added_mib": 19.02,
    "growth_per_edit_mib": 0.3171,
    "median_edit_ms": 0.59,
    "failures": 0,
    "measured_at": "fa825af",
}

OPTIMIZATION_ROADMAP = [
    {
        "area": "t3-server, excalidraw & t3-web parallel wall-time gap",
        "evidence": "t3-server cut wall time by -6.35% / CPU -6.61% / OS Peak RSS -28.6 MiB (--fast), -2.74% / -32.8 MiB (default), and -2.71% / -38.3 MiB (--singleThreaded) vs v0.7.11-preview.1, with internal rss_peak down 921.6 -> 872.1 MiB (-49.5 MiB). Wall time still trails ts-rattle at 1.5727s vs 0.8727s (--fast, 1.802x) and 6.6228s vs 3.5737s (ST, 1.853x). CPU sampling profiles show instantiate_type_slow (1.80% --fast, 1.65% ST), infer_types_memo_try (1.66%), get_property_of_type_ex_depth (1.58% --fast, 2.42% ST), and get_type_at_flow_node_walk (1.56%).",
        "target": "t3-server (1.802x), excalidraw (1.521x), t3-web (1.381x)"
    },
    {
        "area": "Deferred alias inference, mapper packing & fused unused checks shipped",
        "evidence": "Preserving literal inference for deferred alias constraints fixed all 37/37 '& void' errors on sentry (-192 ST errors vs v0.7.11-preview.1: 6,649 -> 6,457, and -2 on t3-server: 1,418 -> 1,416). Additional gains came from unifying mtag=1 symbol reuse in property access (-23.4 MiB sentry ST RSS), seen-mask & merged-pruning short-circuits in append_mapper_pairs, fusing check_unused_in_node into collect_unused_refs_in_node (0 B standalone symbol), 2-way LRU array_mapper_l1 + FastSharedPairCache slot handoff, yield* fusion/memoization with iterator slice freeing, union_sort_key collision fixes with cached export*/NonNullable, and eliminating wim_build_key double builds.",
        "target": "checker__fast_worker_loop held at 4,859 B; 6/11 --singleThreaded wall wins (doubled from 3/11)"
    },
    {
        "area": "500-case TypeScript compiler corpus & real-world diagnostics",
        "evidence": "The 500-case TypeScript compiler corpus matches 490/500 (98.0%, 10 diffs) against TypeScript 7.2-dev and 488/500 (97.6%, 12 diffs) against tsc 7.1.2, with 0 crashes and 0 timeouts. The single new diff vs tsc 7.1.2 (reactJsxReactResolvedNodeNext.tsx#check) matches TypeScript 7.2-dev and differs from tsc 7.1.2 by one --traceResolution cache-hit wording line. Real-world errors: trpc-server 0 across all 3 modes, sentry 6,457 ST (down from 6,712 -> 6,649 -> 6,457), t3-server 1,413-1,416, t3-mobile 943 (-2), vscode 8,192 ST.",
        "target": "remaining 10 corpus diffs vs TypeScript 7.2-dev, sentry/vscode/t3code/excalidraw diagnostics"
    },
    {
        "area": "Shared-host load caveats, cache sizing & OS overhead",
        "evidence": "vscode --fast won uncontended at 2.0979s vs 2.1145s (0.992x, -701.3 MiB RSS; load1 2.68-3.81). t3-web --fast spiked on the initial round ([0.7381, 0.9756, 0.7016], spread 37.1%, load1=3.25) and was rerun once (0.7440s vs 0.5387s, 1.381x). In head-to-head vs v0.7.11-preview.1, excalidraw default wall showed +10.27% (load1=2.90) while CPU time improved -1.22%. FastSharedPairCache fast_simple_mapper reached 88.7% load factor on vscode (232,427/262,144), and CPU sampling profiles list libc:syscall at 2.17%-5.18%, libc:[internal] at 2.69%-5.54%, resolve_name_atom at 2.03% on vscode, and FastSharedPairCache::insert_or_get_slow at 2.82% on excalidraw. Minor parallel error variance remains on playwright, t3-web, sentry, excalidraw default, and vscode.",
        "target": "fast_simple_mapper sizing tier, parallel determinism, directory/file I/O syscalls"
    }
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
        "impact": "Fixed by PR #37716 (996a9a7fad, V 0.5.3 f6e6698); keeps fixed arrays on the stack for borrowed element addresses.",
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


def median_val(vals: list[int]) -> int:
    s = sorted(vals)
    return s[len(s) // 2]


def geomean(vals: list[float]) -> float:
    return round(math.exp(sum(math.log(v) for v in vals) / len(vals)), 4)


def snapshot_from_audit(audit: dict) -> tuple[dict, dict, str, str, str]:
    snap: dict = {}
    for name in PROJECTS_ORDER:
        c = audit["cells"][name]
        f, df, st = c["fast"], c["default"], c["single"]
        nc = audit["nocheck_fast"][name]
        pgo = audit["pgo_vs_plain_fast"]["per_project"][name]
        fk, fr = f["kestrel"], f["rival"]
        dk, dr, db = df["kestrel"], df["rival"], df["bun"]
        sk, sr = st["kestrel"], st["rival"]
        fd, frd, dd, sd = fk["diag"], fr["diag"], dk["diag"], sk["diag"]
        snap[name] = {
            "files": fd["Files"],
            "lines": fd["Lines"],
            "tier": PROJECT_TIERS[name],
            "fast": {
                "wall_s": fk["wall_med"],
                "min_wall_s": min(fk["wall_all"]),
                "rss_mb": fk["rss_med_mib"],
                "parse_s": fd["Parse time"],
                "bind_s": fd["Bind time"],
                "check_s": fd["Check time"],
                "non_check_s": round(max(0.0, fk["wall_med"] - fd["Check time"]), 3),
                "types": fd["Types"],
                "instantiations": fd["Instantiations"],
                "errors": median_val(fk["errors"]),
                "errors_runs": fk["errors"],
                "minflt_med": fk["minflt_med"],
            },
            "default": {
                "wall_s": dk["wall_med"],
                "min_wall_s": min(dk["wall_all"]),
                "rss_mb": dk["rss_med_mib"],
                "parse_s": dd["Parse time"],
                "bind_s": dd["Bind time"],
                "check_s": dd["Check time"],
                "types": dd["Types"],
                "instantiations": dd["Instantiations"],
                "errors": median_val(dk["errors"]),
                "errors_runs": dk["errors"],
                "minflt_med": dk["minflt_med"],
            },
            "single": {
                "wall_s": sk["wall_med"],
                "min_wall_s": min(sk["wall_all"]),
                "rss_mb": sk["rss_med_mib"],
                "parse_s": sd["Parse time"],
                "bind_s": sd["Bind time"],
                "check_s": sd["Check time"],
                "types": sd["Types"],
                "instantiations": sd["Instantiations"],
                "errors": median_val(sk["errors"]),
                "errors_runs": sk["errors"],
                "minflt_med": sk["minflt_med"],
            },
            "rattle_fast": {
                "wall_s": fr["wall_med"],
                "min_wall_s": min(fr["wall_all"]),
                "rss_mb": fr["rss_med_mib"],
                "check_s": frd["Check time"],
                "types": frd["Types"],
                "instantiations": frd["Instantiations"],
                "errs": median_val(fr["errors"]),
            },
            "bun_default": {
                "rc": median_val(db["exits"]),
                "wall_s": db["wall_med"],
                "rss_mb": db["rss_med_mib"],
                "errs": median_val(db["errors"]),
                "timeout": False,
            },
            "default_cmp": {
                "k_wall_s": dk["wall_med"],
                "r_wall_s": dr["wall_med"],
                "k_rss_mb": dk["rss_med_mib"],
                "r_rss_mb": dr["rss_med_mib"],
                "ratio": df["kr_wall"],
                "rss_ratio": df["kr_rss"],
                "win": dk["wall_med"] < dr["wall_med"],
            },
            "single_cmp": {
                "k_wall_s": sk["wall_med"],
                "r_wall_s": sr["wall_med"],
                "k_rss_mb": sk["rss_med_mib"],
                "r_rss_mb": sr["rss_med_mib"],
                "ratio": st["kr_wall"],
                "rss_ratio": st["kr_rss"],
                "win": sk["wall_med"] < sr["wall_med"],
            },
            "nocheck_cmp": {
                "k_wall_s": nc["kestrel"]["wall_med"] if "kestrel" in nc else nc["k_wall"],
                "r_wall_s": nc["rival"]["wall_med"] if "rival" in nc else nc["r_wall"],
                "k_rss_mb": nc["kestrel"]["rss_med_mib"] if "kestrel" in nc else nc["k_rss"],
                "r_rss_mb": nc["rival"]["rss_med_mib"] if "rival" in nc else nc["r_rss"],
                "ratio": nc["kr_wall"],
                "rss_ratio": nc["kr_rss"],
                "win": (nc["kestrel"]["wall_med"] if "kestrel" in nc else nc["k_wall"]) < (nc["rival"]["wall_med"] if "rival" in nc else nc["r_wall"]),
            },
            "pgo_cmp": {
                "pgo_wall_s": pgo["pgo_wall_s"],
                "plain_wall_s": pgo["plain_wall_s"],
                "pgo_over_plain_wall": pgo["pgo_over_plain_wall"],
                "speedup_pct": pgo["speedup_pct"],
                "pgo_rss_mib": pgo["pgo_rss_mib"],
                "plain_rss_mib": pgo["plain_rss_mib"],
                "pgo_over_plain_rss": pgo["pgo_over_plain_rss"],
            },
            "note": PROJECT_NOTES[name],
        }
    o_raw = audit["oracle_500"]
    o_72 = o_raw.get("vs_ts_7_2_dev") or next(
        (v for k, v in o_raw.items() if isinstance(v, dict) and k != "vs_tsc_7_1_2"),
        o_raw,
    )
    o_712 = o_raw.get("vs_tsc_7_1_2", o_raw)
    asan = audit["asan"]["checks"]
    verif = {
        "oracle_same": o_72["same"],
        "oracle_total": o_72["max_cases"],
        "oracle_pct": o_72["pass_pct"],
        "oracle_ts712_same": o_712["same"],
        "oracle_ts712_pct": o_712["pass_pct"],
        "oracle_different": o_72["different"],
        "oracle_ts712_different": o_712["different"],
        "oracle_crash": o_72["crashes"],
        "oracle_timeouts": o_72["timeouts"],
        "asan_hits": sum(v["asan_hits"] for v in asan.values()),
        "asan_checks": len(asan),
        "trpc_errors": median_val(audit["cells"]["trpc-server"]["fast"]["kestrel"]["errors"]),
    }
    return snap, verif, audit["commit"], audit["date"], audit["compiler"]["v"]


def load_full_suite_results(results_dir: Path) -> dict | None:
    """Return a validated full-suite result payload only when compatible project data exists."""
    if not results_dir.is_dir():
        return None
    for candidate in sorted(results_dir.glob("**/result.json"), reverse=True):
        try:
            data = json.loads(candidate.read_text())
        except (OSError, json.JSONDecodeError):
            continue
        projects = data.get("projects")
        if not isinstance(projects, list) or not projects:
            continue
        if not all(isinstance(p, dict) and "name" in p and "kestrel" in p for p in projects):
            continue
        if not all(k in data for k in ("summary", "verification", "commit")):
            continue
        return data
    return None


def load_competitors(snap_name: str, snap: dict, baselines_path: Path | None) -> dict:
    raw = {}
    if baselines_path and baselines_path.is_file():
        try:
            raw = json.loads(baselines_path.read_text())
        except (OSError, json.JSONDecodeError):
            raw = {}
    ref = COMPETITORS_REFERENCE[snap_name]
    out: dict = {}
    for tool in ["tsrs-7.1.0", "ts-rust-0.8.0", "tsc-7.1.2", "tsgo"]:
        info = raw.get(snap_name, {}).get(tool)
        if info is None:
            out[tool] = dict(ref[tool])
            continue
        stats = info.get("stats", {})
        mem_k = stats.get("Memory used", "")
        mem_mb = round(int(mem_k[:-1]) / 1024.0, 1) if mem_k.endswith("K") else None
        chk_s = stats.get("Check time", "")
        chk = float(chk_s[:-1]) if chk_s.endswith("s") else None
        rc = int(info.get("rc", 0))
        out[tool] = {
            "rc": rc,
            "wall_s": round(float(info["wall_s"]), 3),
            "gc_mb": mem_mb,
            "check_s": chk,
            "timeout": rc < 0,
        }
    rf = snap["rattle_fast"]
    out["ts-rattle"] = {
        "rc": 0,
        "wall_s": rf["wall_s"],
        "min_wall_s": rf["min_wall_s"],
        "rss_mb": rf["rss_mb"],
        "check_s": rf["check_s"],
        "types": rf["types"],
        "instantiations": rf["instantiations"],
        "errs": rf["errs"],
        "timeout": False,
    }
    bd = snap["bun_default"]
    out["bun-1.5.0"] = dict(bd)
    return out


def build_payload(snapshot_path: Path | None, baselines_path: Path | None) -> dict:
    full_suite = load_full_suite_results(ROOT / "bench" / "results")
    if full_suite is not None:
        return full_suite

    if snapshot_path and snapshot_path.is_file():
        audit = json.loads(snapshot_path.read_text())
        snapshot, verification, commit, snap_date, v_version = snapshot_from_audit(audit)
    else:
        snapshot = CURRENT_SNAPSHOT
        verification = VERIFICATION_METRICS
        commit = "94417fe"
        snap_date = "2026-12-31"
        v_version = "V 0.5.3 f6e6698"

    projects = []
    default_spot_checks = []
    single_spot_checks = []
    nocheck_spot_checks = []
    fast_wall_ratios, fast_rss_ratios = [], []
    def_wall_ratios, def_rss_ratios = [], []
    bun_wall_ratios, bun_rss_ratios = [], []
    st_wall_ratios, st_rss_ratios = [], []
    nc_wall_ratios, nc_rss_ratios = [], []
    pgo_wall_ratios, pgo_rss_ratios = [], []
    fast_walls, fast_rss_vals = [], []
    speedup_candidates = []

    for name in PROJECTS_ORDER:
        snap = snapshot[name]
        c = load_competitors(name, snap, baselines_path)
        fk = snap["fast"]
        rf = c["ts-rattle"]
        dc = snap["default_cmp"]
        sc = snap["single_cmp"]
        nc = snap["nocheck_cmp"]
        pg = snap["pgo_cmp"]
        bd = c["bun-1.5.0"]

        fast_wall_ratios.append(fk["wall_s"] / rf["wall_s"])
        fast_rss_ratios.append(fk["rss_mb"] / rf["rss_mb"])
        def_wall_ratios.append(dc["k_wall_s"] / dc["r_wall_s"])
        def_rss_ratios.append(dc["k_rss_mb"] / dc["r_rss_mb"])
        bun_wall_ratios.append(dc["k_wall_s"] / bd["wall_s"])
        bun_rss_ratios.append(dc["k_rss_mb"] / bd["rss_mb"])
        st_wall_ratios.append(sc["k_wall_s"] / sc["r_wall_s"])
        st_rss_ratios.append(sc["k_rss_mb"] / sc["r_rss_mb"])
        nc_wall_ratios.append(nc["k_wall_s"] / nc["r_wall_s"])
        nc_rss_ratios.append(nc["k_rss_mb"] / nc["r_rss_mb"])
        pgo_wall_ratios.append(pg["pgo_over_plain_wall"])
        pgo_rss_ratios.append(pg["pgo_over_plain_rss"])
        fast_walls.append(fk["wall_s"])
        fast_rss_vals.append(fk["rss_mb"])

        speedup_candidates.append({
            "project": f"{name} (PGO vs plain)",
            "prev_s": pg["plain_wall_s"],
            "curr_s": pg["pgo_wall_s"],
            "delta_pct": round(-pg["speedup_pct"], 1),
            "factor": f"{pg['plain_wall_s'] / pg['pgo_wall_s']:.2f}x",
        })

        default_spot_checks.append({"name": name, **dc})
        single_spot_checks.append({"name": name, **sc})
        nocheck_spot_checks.append({"name": name, **nc})

        projects.append({
            "name": name,
            "files": snap["files"],
            "lines": snap["lines"],
            "tier": snap["tier"],
            "kestrel": {
                "fast": snap["fast"],
                "default": snap["default"],
                "single": snap["single"],
            },
            "competitors": c,
            "default_cmp": dc,
            "single_cmp": sc,
            "nocheck_cmp": nc,
            "pgo_cmp": pg,
            "note": snap["note"],
        })

    speedup_highlights = sorted(speedup_candidates, key=lambda x: x["delta_pct"])[:5]
    resolved_upstream = sum(1 for item in V_UPSTREAM if item["resolved"])

    return {
        "schema_version": 7,
        "snapshot_status": "verified_snapshot",
        "snapshot_label": "v0.7.12-preview.1 · Verified 11-Repo Snapshot (PGO + ThinLTO, -gc none + jemalloc)",
        "snapshot": f"main @ {commit}",
        "snapshot_date": snap_date,
        "commit": commit,
        "v_version": v_version,
        "methodology_note": (
            f"Verified 33-cell benchmark matrix at {commit} (v0.7.12-preview.1, {snap_date}, {v_version}, clang 23.1.7; "
            "held-out 14/14 PGO + Clang ThinLTO, -no-bounds-checking -gc none -ljemalloc). All 11 repos ran 1 warmup + 3 counterbalanced rounds via os.wait4 on AMD Ryzen 9 5900X "
            "(bench33 load 1.16 -> 1.74; extra load 1.74 -> 5.19; head-to-head load 5.19 -> 1.86). Transparency notes: t3-web --fast spiked on the initial round "
            "([0.7381, 0.9756, 0.7016], spread 37.1%, load1=3.25) and was rerun once (0.7440s vs 0.5387s, 1.381x); vscode --fast won uncontended at 2.0979s vs 2.1145s "
            "(0.992x, -701.3 MiB RSS); head-to-head excalidraw default wall showed +10.27% (load1=2.90) while CPU time improved -1.22%. Live rivals: ts-rattle (7.2.0-dev.20261208.1), "
            "Bun 1.5.0 (default), and tsc 7.1.2 (8 smaller repos inside 2.5 GiB cap; t3-server, sentry, and vscode exceeded 2500M and fall back with tsgo/tsrs/ts-rust to historical reference baselines)."
        ),
        "summary": {
            "fast_wins_vs_rattle": sum(1 for r in fast_wall_ratios if r < 1.0),
            "fast_ties_vs_rattle": sum(1 for r in fast_wall_ratios if abs(r - 1.0) < 1e-6),
            "fast_rss_wins_vs_rattle": sum(1 for r in fast_rss_ratios if r < 1.0),
            "fast_geomean_kr_wall": geomean(fast_wall_ratios),
            "fast_geomean_kr_rss": geomean(fast_rss_ratios),
            "default_wins_spot": sum(1 for r in def_wall_ratios if r < 1.0),
            "default_rss_wins_vs_rattle": sum(1 for r in def_rss_ratios if r < 1.0),
            "default_geomean_kr_wall": geomean(def_wall_ratios),
            "default_geomean_kr_rss": geomean(def_rss_ratios),
            "default_wall_wins_vs_bun": sum(1 for r in bun_wall_ratios if r < 1.0),
            "default_rss_wins_vs_bun": sum(1 for r in bun_rss_ratios if r < 1.0),
            "default_geomean_kb_wall": geomean(bun_wall_ratios),
            "default_geomean_kb_rss": geomean(bun_rss_ratios),
            "default_total_spot": len(default_spot_checks),
            "single_wins_spot": sum(1 for r in st_wall_ratios if r < 1.0),
            "single_rss_wins_vs_rattle": sum(1 for r in st_rss_ratios if r < 1.0),
            "single_geomean_kr_wall": geomean(st_wall_ratios),
            "single_geomean_kr_rss": geomean(st_rss_ratios),
            "single_total_spot": len(single_spot_checks),
            "nocheck_wins_spot": sum(1 for r in nc_wall_ratios if r < 1.0),
            "nocheck_rss_wins_vs_rattle": sum(1 for r in nc_rss_ratios if r < 1.0),
            "nocheck_geomean_kr_wall": geomean(nc_wall_ratios),
            "nocheck_geomean_kr_rss": geomean(nc_rss_ratios),
            "nocheck_total_spot": len(nocheck_spot_checks),
            "pgo_wins_vs_plain": sum(1 for r in pgo_wall_ratios if r < 1.0),
            "pgo_geomean_wall": geomean(pgo_wall_ratios),
            "pgo_geomean_rss": geomean(pgo_rss_ratios),
            "total_projects": len(PROJECTS_ORDER),
            "kestrel_fast_wall_range_s": [min(fast_walls), max(fast_walls)],
            "kestrel_fast_rss_range_mib": [min(fast_rss_vals), max(fast_rss_vals)],
            "upstream_v_resolved": resolved_upstream,
            "upstream_v_total": len(V_UPSTREAM),
        },
        "verification": verification,
        "lsp": LSP_METRICS,
        "tools": TOOLS_META,
        "projects": projects,
        "default_spot_checks": default_spot_checks,
        "single_spot_checks": single_spot_checks,
        "nocheck_spot_checks": nocheck_spot_checks,
        "speedup_highlights": speedup_highlights,
        "optimization_roadmap": OPTIMIZATION_ROADMAP,
        "v_upstream": V_UPSTREAM,
        "release": {
            "tag": "v0.7.12-preview.1",
            "url": "https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.12-preview.1",
            "asset": "kestrel-v0.7.12-preview.1-linux-x86_64.tar.gz",
            "asset_url": "https://github.com/ulises-jeremias/kestrel/releases/download/v0.7.12-preview.1/kestrel-v0.7.12-preview.1-linux-x86_64.tar.gz",
            "binary_bytes": 7671584,
            "binary_sha256": "e3f1bafe3158fdd4650838b682cb4ec0948d9e090e37d2e446869d176d318411",
        },
        "full_suite_present": False,
    }


def main() -> int:
    parser = argparse.ArgumentParser(description="Generate Kestrel GitHub Pages benchmark JSON.")
    parser.add_argument(
        "--audit",
        type=Path,
        default=None,
        help="Optional path to a verified audit JSON snapshot.",
    )
    parser.add_argument(
        "--baselines",
        dest="baselines",
        type=Path,
        default=None,
        help="Optional path to external competitor reference JSON.",
    )
    parser.add_argument(
        "--out",
        type=Path,
        default=SITE_DATA_DIR / "benchmarks.json",
        help="Output JSON file path.",
    )
    args = parser.parse_args()

    payload = build_payload(args.audit, args.baselines)
    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps(payload, indent=2) + "\n")
    print(f"Wrote {args.out} ({len(payload['projects'])} projects, status={payload['snapshot_status']})")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
