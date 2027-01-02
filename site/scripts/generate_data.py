#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads live benchmark JSON via --audit <path> when supplied, or full suite
results from bench/results/**/result.json when schema-compatible. Otherwise
emits the verified bec767c (2027-01-01, v0.7.16-preview.1) benchmark snapshot compiled with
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

PROJECT_NOTES = {'trpc-server': '0 errors across all 3 modes (TS2307=0). Wins all 3 modes vs ts-rattle: --fast 0.0646s '
                'vs 0.0654s (0.988x), default 0.0674s vs 0.0701s (0.962x), --singleThreaded 0.1381s vs '
                '0.1681s (0.822x), and --fast Check (0.031s vs 0.036s). Beats Bun 1.5.0 (0.0674s vs '
                '0.1262s) and tsc 7.1.2 (0.1896s, 0.355x), --noCheck 0.537x (0.629x RSS), PGO 0.923x '
                '(+7.7%).',
 't3-shared': '9 errors across all 3 modes. Wins default wall (0.784x) & RSS (0.891x), --singleThreaded '
              'wall (0.3845s vs 0.4003s, 0.961x) & RSS (0.936x). Beats Bun 1.5.0 (0.1559s vs 0.2097s) '
              'and tsc 7.1.2 (0.6979s, 0.223x), --noCheck 0.517x (0.565x RSS), PGO 0.917x (+8.2%).',
 'typeorm': '194 errors (--fast/default; 201 --singleThreaded). Wins --singleThreaded (0.6259s vs '
            '0.7139s, 0.877x) and --fast Check (0.118s vs 0.124s). Beats tsc 7.1.2 (0.7663s, 0.338x), '
            '--noCheck 0.507x (0.484x RSS), PGO 0.943x (+5.7%).',
 't3-client-runtime': '632 errors across all 3 modes. Wins default wall (0.646x) & RSS (0.628x), --fast '
                      'RSS (0.973x), and ST RSS (0.870x). Beats Bun 1.5.0 (0.2931s vs 0.4935s) and tsc '
                      '7.1.2 (1.4151s, 0.207x), --noCheck 0.489x (0.499x RSS), PGO 0.883x (+11.7%).',
 'excalidraw': '453-454 errors (--fast; 452-458 default; 468 ST, -1 vs v0.7.15-preview.1). ASan+UBSan '
               'clean in both --fast and --singleThreaded on default 8 MiB stack. Wins --singleThreaded '
               '(0.7158s vs 0.7644s, 0.936x; head-to-head -4.34% wall), default RSS (0.945x), and ST '
               'RSS (0.995x). Beats tsc 7.1.2 (0.4239s vs 1.0096s, 0.420x), --noCheck 0.511x (0.481x '
               'RSS), PGO 0.902x (+9.8%).',
 'playwright': '356-358 errors (--fast; 356 default/ST). Wins default wall (0.958x) & RSS (0.891x) and '
               '--singleThreaded (0.6242s vs 0.7079s, 0.882x). Beats Bun 1.5.0 (0.2835s vs 0.3267s) and '
               'tsc 7.1.2 (0.8603s, 0.330x), --noCheck 0.475x (0.506x RSS), PGO 0.911x (+8.9%).',
 't3-mobile': '943 errors across all 3 modes. Wins default wall (0.859x) & RSS (0.629x), --fast Check '
              '(0.259s vs 0.262s) & RSS (0.908x), and --singleThreaded wall (1.2774s vs 1.3967s, '
              '0.915x) & RSS (0.942x). Note shared-host load1 spikes on initial run (18.75..24.05 '
              'default; 15.41..18.09 ST; rerun med 21.76 default, 11.36 ST). Beats tsc 7.1.2 (2.6979s, '
              '0.257x), --noCheck 0.532x (0.396x RSS), PGO 0.924x (+7.5%).',
 't3-web': '1,754-1,759 errors (--fast; 1,756-1,760 default; 1,760 ST). Parallel TS2859 resolved: 0/38 '
           'recorded parallel runs (0/6 matrix, 0/10 --fast repeat, 0/10 default repeat, 0/12 '
           'head-to-head vs v0.7.15-preview.1). Wins --singleThreaded wall (2.1777s vs 2.1829s, 0.998x; '
           'head-to-head -6.46% wall / -9.6 MiB), default RSS (0.726x), --fast RSS (0.949x), ST RSS '
           '(0.935x). Beats tsc 7.1.2 (1.2394s vs 3.1511s, 0.393x), --noCheck 0.492x (0.325x RSS), PGO '
           '0.910x (+9.0%).',
 't3-server': '1,413-1,414 errors (--fast, 1,414 default, 1,415 ST, -1 vs v0.7.15-preview.1). Wins '
              'default wall (1.9554s vs 1.9635s, 0.996x, 0.729x RSS) and --fast RSS (0.921x). Direct '
              'head-to-head vs v0.7.15-preview.1: --fast -1.45% wall / -2.22% CPU, default -1.21% wall, '
              'ST -12.30% wall / -12.57% CPU / -117.8 MiB RSS. --noCheck 0.505x (0.331x RSS), PGO '
              '0.843x (+15.7%).',
 'sentry': 'Wins all 3 modes vs ts-rattle: --fast 1.0961s vs 1.3188s (0.831x, 0.751x RSS, Check 0.718s '
           'vs 1.132s; head-to-head -2.93% wall), default 1.5288s vs 2.3610s (0.647x, 2.96x faster than '
           'Bun 1.5.0 4.5221s, 0.688x RSS), ST 4.6258s vs 6.0435s (0.765x, 0.840x RSS, -3.20% wall '
           'head-to-head). 6,393 ST errors (TS2859=41 parity across all 3 modes).',
 'vscode': 'Largest repo (3.75M lines). Wins --singleThreaded (9.2958s vs 9.6428s, 0.964x, 0.846x RSS), '
           'default RSS (0.718x), and --fast Check (1.585s vs 1.697s, 0.707x RSS, -723.4 MiB). Matrix '
           '--fast showed shared-host load spike (2.6720s vs 2.0379s, 1.311x, load1 5.05-6.21 after '
           'rerun); direct head-to-head vs v0.7.15-preview.1 improved -8.09% wall / -3.83% CPU (2.0544s '
           'vs 2.2352s). --noCheck 0.528x (0.187x RSS), PGO 0.907x (+9.3%). 8,183 ST errors.'}

# Verified snapshot at bec767c (2027-01-01, v0.7.16-preview.1, V 0.5.3 f6e6698, clang 23.1.7)
# 11 repos x 3 modes + --fast --noCheck + PGO vs plain ThinLTO (1 warmup + 3 counterbalanced rounds, os.wait4)
CURRENT_SNAPSHOT = {'trpc-server': {'files': 944,
                 'lines': 210271,
                 'tier': 'medium',
                 'fast': {'wall_s': 0.0646,
                          'min_wall_s': 0.0594,
                          'rss_mb': 162.5,
                          'parse_s': 0.014,
                          'bind_s': 0.006,
                          'check_s': 0.031,
                          'non_check_s': 0.034,
                          'types': 48079,
                          'instantiations': 87345,
                          'errors': 0,
                          'errors_runs': [0, 0, 0],
                          'minflt_med': 14538},
                 'default': {'wall_s': 0.0674,
                             'min_wall_s': 0.0659,
                             'rss_mb': 143.1,
                             'parse_s': 0.014,
                             'bind_s': 0.005,
                             'check_s': 0.034,
                             'types': 45071,
                             'instantiations': 71938,
                             'errors': 0,
                             'errors_runs': [0, 0, 0],
                             'minflt_med': 10794},
                 'single': {'wall_s': 0.1381,
                            'min_wall_s': 0.1351,
                            'rss_mb': 107.9,
                            'parse_s': 0.042,
                            'bind_s': 0.02,
                            'check_s': 0.064,
                            'types': 45572,
                            'instantiations': 63287,
                            'errors': 0,
                            'errors_runs': [0, 0, 0],
                            'minflt_med': 4343},
                 'rattle_fast': {'wall_s': 0.0654,
                                 'min_wall_s': 0.063,
                                 'rss_mb': 118.2,
                                 'check_s': 0.036,
                                 'types': 73937,
                                 'instantiations': 245942,
                                 'errs': 0},
                 'bun_default': {'rc': 0,
                                 'wall_s': 0.1262,
                                 'rss_mb': 117.8,
                                 'errs': 0,
                                 'timeout': False},
                 'default_cmp': {'k_wall_s': 0.0674,
                                 'r_wall_s': 0.0701,
                                 'k_rss_mb': 143.1,
                                 'r_rss_mb': 130.7,
                                 'ratio': 0.9615,
                                 'rss_ratio': 1.0949,
                                 'win': True},
                 'single_cmp': {'k_wall_s': 0.1381,
                                'r_wall_s': 0.1681,
                                'k_rss_mb': 107.9,
                                'r_rss_mb': 101.9,
                                'ratio': 0.8215,
                                'rss_ratio': 1.0589,
                                'win': True},
                 'nocheck_cmp': {'k_wall_s': 0.0183,
                                 'r_wall_s': 0.0341,
                                 'k_rss_mb': 64.7,
                                 'r_rss_mb': 102.9,
                                 'ratio': 0.5367,
                                 'rss_ratio': 0.6288,
                                 'win': True},
                 'pgo_cmp': {'pgo_wall_s': 0.0646,
                             'plain_wall_s': 0.07,
                             'pgo_over_plain_wall': 0.9229,
                             'speedup_pct': 7.71,
                             'pgo_rss_mib': 165.4,
                             'plain_rss_mib': 165.1,
                             'pgo_over_plain_rss': 1.0018},
                 'note': '0 errors across all 3 modes (TS2307=0). Wins all 3 modes vs ts-rattle: --fast '
                         '0.0646s vs 0.0654s (0.988x), default 0.0674s vs 0.0701s (0.962x), '
                         '--singleThreaded 0.1381s vs 0.1681s (0.822x), and --fast Check (0.031s vs '
                         '0.036s). Beats Bun 1.5.0 (0.0674s vs 0.1262s) and tsc 7.1.2 (0.1896s, '
                         '0.355x), --noCheck 0.537x (0.629x RSS), PGO 0.923x (+7.7%).'},
 't3-shared': {'files': 781,
               'lines': 432149,
               'tier': 't3',
               'fast': {'wall_s': 0.1351,
                        'min_wall_s': 0.1271,
                        'rss_mb': 240.7,
                        'parse_s': 0.016,
                        'bind_s': 0.008,
                        'check_s': 0.101,
                        'non_check_s': 0.034,
                        'types': 190159,
                        'instantiations': 541401,
                        'errors': 9,
                        'errors_runs': [9, 9, 9],
                        'minflt_med': 25850},
               'default': {'wall_s': 0.1559,
                           'min_wall_s': 0.1555,
                           'rss_mb': 213.8,
                           'parse_s': 0.018,
                           'bind_s': 0.007,
                           'check_s': 0.115,
                           'types': 186831,
                           'instantiations': 500904,
                           'errors': 9,
                           'errors_runs': [9, 9, 9],
                           'minflt_med': 25466},
               'single': {'wall_s': 0.3845,
                          'min_wall_s': 0.3743,
                          'rss_mb': 169.0,
                          'parse_s': 0.054,
                          'bind_s': 0.026,
                          'check_s': 0.286,
                          'types': 186563,
                          'instantiations': 489499,
                          'errors': 9,
                          'errors_runs': [9, 9, 9],
                          'minflt_med': 10121},
               'rattle_fast': {'wall_s': 0.1069,
                               'min_wall_s': 0.103,
                               'rss_mb': 203.8,
                               'check_s': 0.075,
                               'types': 187371,
                               'instantiations': 761849,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.2097, 'rss_mb': 178.6, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.1559,
                               'r_wall_s': 0.1988,
                               'k_rss_mb': 213.8,
                               'r_rss_mb': 239.9,
                               'ratio': 0.7842,
                               'rss_ratio': 0.8912,
                               'win': True},
               'single_cmp': {'k_wall_s': 0.3845,
                              'r_wall_s': 0.4003,
                              'k_rss_mb': 169.0,
                              'r_rss_mb': 180.6,
                              'ratio': 0.9605,
                              'rss_ratio': 0.9358,
                              'win': True},
               'nocheck_cmp': {'k_wall_s': 0.0196,
                               'r_wall_s': 0.0379,
                               'k_rss_mb': 69.7,
                               'r_rss_mb': 123.3,
                               'ratio': 0.5172,
                               'rss_ratio': 0.5653,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.1368,
                           'plain_wall_s': 0.1491,
                           'pgo_over_plain_wall': 0.9175,
                           'speedup_pct': 8.25,
                           'pgo_rss_mib': 250.3,
                           'plain_rss_mib': 249.9,
                           'pgo_over_plain_rss': 1.0016},
               'note': '9 errors across all 3 modes. Wins default wall (0.784x) & RSS (0.891x), '
                       '--singleThreaded wall (0.3845s vs 0.4003s, 0.961x) & RSS (0.936x). Beats Bun '
                       '1.5.0 (0.1559s vs 0.2097s) and tsc 7.1.2 (0.6979s, 0.223x), --noCheck 0.517x '
                       '(0.565x RSS), PGO 0.917x (+8.2%).'},
 'typeorm': {'files': 3568,
             'lines': 386097,
             'tier': 'medium',
             'fast': {'wall_s': 0.2013,
                      'min_wall_s': 0.1903,
                      'rss_mb': 274.9,
                      'parse_s': 0.024,
                      'bind_s': 0.016,
                      'check_s': 0.118,
                      'non_check_s': 0.083,
                      'types': 225167,
                      'instantiations': 354945,
                      'errors': 194,
                      'errors_runs': [194, 194, 194],
                      'minflt_med': 41472},
             'default': {'wall_s': 0.2589,
                         'min_wall_s': 0.2574,
                         'rss_mb': 258.6,
                         'parse_s': 0.024,
                         'bind_s': 0.016,
                         'check_s': 0.177,
                         'types': 218831,
                         'instantiations': 336814,
                         'errors': 194,
                         'errors_runs': [194, 194, 194],
                         'minflt_med': 41817},
             'single': {'wall_s': 0.6259,
                        'min_wall_s': 0.6257,
                        'rss_mb': 215.7,
                        'parse_s': 0.094,
                        'bind_s': 0.066,
                        'check_s': 0.433,
                        'types': 211978,
                        'instantiations': 319983,
                        'errors': 201,
                        'errors_runs': [201, 201, 201],
                        'minflt_med': 16889},
             'rattle_fast': {'wall_s': 0.177,
                             'min_wall_s': 0.1752,
                             'rss_mb': 239.3,
                             'check_s': 0.124,
                             'types': 175470,
                             'instantiations': 313029,
                             'errs': 0},
             'bun_default': {'rc': 0, 'wall_s': 0.249, 'rss_mb': 171.1, 'errs': 0, 'timeout': False},
             'default_cmp': {'k_wall_s': 0.2589,
                             'r_wall_s': 0.2214,
                             'k_rss_mb': 258.6,
                             'r_rss_mb': 247.8,
                             'ratio': 1.1694,
                             'rss_ratio': 1.0436,
                             'win': False},
             'single_cmp': {'k_wall_s': 0.6259,
                            'r_wall_s': 0.7139,
                            'k_rss_mb': 215.7,
                            'r_rss_mb': 212.9,
                            'ratio': 0.8767,
                            'rss_ratio': 1.0132,
                            'win': True},
             'nocheck_cmp': {'k_wall_s': 0.0458,
                             'r_wall_s': 0.0904,
                             'k_rss_mb': 88.5,
                             'r_rss_mb': 182.8,
                             'ratio': 0.5066,
                             'rss_ratio': 0.4841,
                             'win': True},
             'pgo_cmp': {'pgo_wall_s': 0.2005,
                         'plain_wall_s': 0.2126,
                         'pgo_over_plain_wall': 0.9431,
                         'speedup_pct': 5.69,
                         'pgo_rss_mib': 304.3,
                         'plain_rss_mib': 298.4,
                         'pgo_over_plain_rss': 1.0198},
             'note': '194 errors (--fast/default; 201 --singleThreaded). Wins --singleThreaded (0.6259s '
                     'vs 0.7139s, 0.877x) and --fast Check (0.118s vs 0.124s). Beats tsc 7.1.2 '
                     '(0.7663s, 0.338x), --noCheck 0.507x (0.484x RSS), PGO 0.943x (+5.7%).'},
 't3-client-runtime': {'files': 1398,
                       'lines': 480224,
                       'tier': 't3',
                       'fast': {'wall_s': 0.2359,
                                'min_wall_s': 0.2278,
                                'rss_mb': 286.9,
                                'parse_s': 0.021,
                                'bind_s': 0.01,
                                'check_s': 0.189,
                                'non_check_s': 0.047,
                                'types': 307471,
                                'instantiations': 707839,
                                'errors': 632,
                                'errors_runs': [632, 632, 632],
                                'minflt_med': 41166},
                       'default': {'wall_s': 0.2931,
                                   'min_wall_s': 0.2916,
                                   'rss_mb': 269.5,
                                   'parse_s': 0.022,
                                   'bind_s': 0.011,
                                   'check_s': 0.251,
                                   'types': 295439,
                                   'instantiations': 632346,
                                   'errors': 632,
                                   'errors_runs': [632, 632, 632],
                                   'minflt_med': 37926},
                       'single': {'wall_s': 0.7764,
                                  'min_wall_s': 0.7721,
                                  'rss_mb': 225.5,
                                  'parse_s': 0.071,
                                  'bind_s': 0.038,
                                  'check_s': 0.65,
                                  'types': 292907,
                                  'instantiations': 605495,
                                  'errors': 632,
                                  'errors_runs': [632, 632, 632],
                                  'minflt_med': 16146},
                       'rattle_fast': {'wall_s': 0.2086,
                                       'min_wall_s': 0.2066,
                                       'rss_mb': 294.8,
                                       'check_s': 0.173,
                                       'types': 327533,
                                       'instantiations': 2996435,
                                       'errs': 0},
                       'bun_default': {'rc': 0,
                                       'wall_s': 0.4935,
                                       'rss_mb': 240.7,
                                       'errs': 0,
                                       'timeout': False},
                       'default_cmp': {'k_wall_s': 0.2931,
                                       'r_wall_s': 0.4537,
                                       'k_rss_mb': 269.5,
                                       'r_rss_mb': 428.9,
                                       'ratio': 0.646,
                                       'rss_ratio': 0.6284,
                                       'win': True},
                       'single_cmp': {'k_wall_s': 0.7764,
                                      'r_wall_s': 0.7353,
                                      'k_rss_mb': 225.5,
                                      'r_rss_mb': 259.2,
                                      'ratio': 1.0559,
                                      'rss_ratio': 0.87,
                                      'win': False},
                       'nocheck_cmp': {'k_wall_s': 0.023,
                                       'r_wall_s': 0.047,
                                       'k_rss_mb': 73.6,
                                       'r_rss_mb': 147.6,
                                       'ratio': 0.4894,
                                       'rss_ratio': 0.4986,
                                       'win': True},
                       'pgo_cmp': {'pgo_wall_s': 0.2281,
                                   'plain_wall_s': 0.2583,
                                   'pgo_over_plain_wall': 0.8831,
                                   'speedup_pct': 11.69,
                                   'pgo_rss_mib': 301.9,
                                   'plain_rss_mib': 299.4,
                                   'pgo_over_plain_rss': 1.0084},
                       'note': '632 errors across all 3 modes. Wins default wall (0.646x) & RSS '
                               '(0.628x), --fast RSS (0.973x), and ST RSS (0.870x). Beats Bun 1.5.0 '
                               '(0.2931s vs 0.4935s) and tsc 7.1.2 (1.4151s, 0.207x), --noCheck 0.489x '
                               '(0.499x RSS), PGO 0.883x (+11.7%).'},
 'excalidraw': {'files': 1504,
                'lines': 449971,
                'tier': 'medium',
                'fast': {'wall_s': 0.2829,
                         'min_wall_s': 0.2808,
                         'rss_mb': 299.8,
                         'parse_s': 0.024,
                         'bind_s': 0.012,
                         'check_s': 0.213,
                         'non_check_s': 0.07,
                         'types': 163087,
                         'instantiations': 156928,
                         'errors': 453,
                         'errors_runs': [453, 453, 454],
                         'minflt_med': 41486},
                'default': {'wall_s': 0.4239,
                            'min_wall_s': 0.4193,
                            'rss_mb': 292.2,
                            'parse_s': 0.024,
                            'bind_s': 0.012,
                            'check_s': 0.348,
                            'types': 158735,
                            'instantiations': 139364,
                            'errors': 454,
                            'errors_runs': [452, 454, 458],
                            'minflt_med': 46843},
                'single': {'wall_s': 0.7158,
                           'min_wall_s': 0.7148,
                           'rss_mb': 238.1,
                           'parse_s': 0.088,
                           'bind_s': 0.052,
                           'check_s': 0.557,
                           'types': 146338,
                           'instantiations': 110440,
                           'errors': 468,
                           'errors_runs': [468, 468, 468],
                           'minflt_med': 19449},
                'rattle_fast': {'wall_s': 0.1797,
                                'min_wall_s': 0.1674,
                                'rss_mb': 272.3,
                                'check_s': 0.129,
                                'types': 210368,
                                'instantiations': 537679,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3393, 'rss_mb': 231.9, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.4239,
                                'r_wall_s': 0.3005,
                                'k_rss_mb': 292.2,
                                'r_rss_mb': 309.1,
                                'ratio': 1.4106,
                                'rss_ratio': 0.9453,
                                'win': False},
                'single_cmp': {'k_wall_s': 0.7158,
                               'r_wall_s': 0.7644,
                               'k_rss_mb': 238.1,
                               'r_rss_mb': 239.4,
                               'ratio': 0.9364,
                               'rss_ratio': 0.9946,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0272,
                                'r_wall_s': 0.0532,
                                'k_rss_mb': 80.1,
                                'r_rss_mb': 166.5,
                                'ratio': 0.5113,
                                'rss_ratio': 0.4811,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2734,
                            'plain_wall_s': 0.303,
                            'pgo_over_plain_wall': 0.9023,
                            'speedup_pct': 9.77,
                            'pgo_rss_mib': 320.6,
                            'plain_rss_mib': 319.8,
                            'pgo_over_plain_rss': 1.0025},
                'note': '453-454 errors (--fast; 452-458 default; 468 ST, -1 vs v0.7.15-preview.1). '
                        'ASan+UBSan clean in both --fast and --singleThreaded on default 8 MiB stack. '
                        'Wins --singleThreaded (0.7158s vs 0.7644s, 0.936x; head-to-head -4.34% wall), '
                        'default RSS (0.945x), and ST RSS (0.995x). Beats tsc 7.1.2 (0.4239s vs '
                        '1.0096s, 0.420x), --noCheck 0.511x (0.481x RSS), PGO 0.902x (+9.8%).'},
 'playwright': {'files': 1527,
                'lines': 586655,
                'tier': 'medium',
                'fast': {'wall_s': 0.2229,
                         'min_wall_s': 0.2228,
                         'rss_mb': 318.9,
                         'parse_s': 0.032,
                         'bind_s': 0.019,
                         'check_s': 0.142,
                         'non_check_s': 0.081,
                         'types': 223503,
                         'instantiations': 282095,
                         'errors': 357,
                         'errors_runs': [357, 358, 356],
                         'minflt_med': 49491},
                'default': {'wall_s': 0.2835,
                            'min_wall_s': 0.2737,
                            'rss_mb': 313.5,
                            'parse_s': 0.034,
                            'bind_s': 0.017,
                            'check_s': 0.192,
                            'types': 218639,
                            'instantiations': 259827,
                            'errors': 356,
                            'errors_runs': [356, 356, 356],
                            'minflt_med': 45171},
                'single': {'wall_s': 0.6242,
                           'min_wall_s': 0.6147,
                           'rss_mb': 267.1,
                           'parse_s': 0.102,
                           'bind_s': 0.062,
                           'check_s': 0.426,
                           'types': 211767,
                           'instantiations': 221364,
                           'errors': 356,
                           'errors_runs': [356, 356, 356],
                           'minflt_med': 24238},
                'rattle_fast': {'wall_s': 0.1858,
                                'min_wall_s': 0.1729,
                                'rss_mb': 306.8,
                                'check_s': 0.121,
                                'types': 359124,
                                'instantiations': 606116,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3267, 'rss_mb': 257.3, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.2835,
                                'r_wall_s': 0.296,
                                'k_rss_mb': 313.5,
                                'r_rss_mb': 351.8,
                                'ratio': 0.9578,
                                'rss_ratio': 0.8911,
                                'win': True},
                'single_cmp': {'k_wall_s': 0.6242,
                               'r_wall_s': 0.7079,
                               'k_rss_mb': 267.1,
                               'r_rss_mb': 264.1,
                               'ratio': 0.8818,
                               'rss_ratio': 1.0114,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0289,
                                'r_wall_s': 0.0608,
                                'k_rss_mb': 96.0,
                                'r_rss_mb': 189.6,
                                'ratio': 0.4753,
                                'rss_ratio': 0.5063,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.1965,
                            'plain_wall_s': 0.2157,
                            'pgo_over_plain_wall': 0.911,
                            'speedup_pct': 8.9,
                            'pgo_rss_mib': 347.0,
                            'plain_rss_mib': 346.6,
                            'pgo_over_plain_rss': 1.0012},
                'note': '356-358 errors (--fast; 356 default/ST). Wins default wall (0.958x) & RSS '
                        '(0.891x) and --singleThreaded (0.6242s vs 0.7079s, 0.882x). Beats Bun 1.5.0 '
                        '(0.2835s vs 0.3267s) and tsc 7.1.2 (0.8603s, 0.330x), --noCheck 0.475x (0.506x '
                        'RSS), PGO 0.911x (+8.9%).'},
 't3-mobile': {'files': 3893,
               'lines': 878179,
               'tier': 't3',
               'fast': {'wall_s': 0.4035,
                        'min_wall_s': 0.4001,
                        'rss_mb': 459.8,
                        'parse_s': 0.049,
                        'bind_s': 0.025,
                        'check_s': 0.259,
                        'non_check_s': 0.145,
                        'types': 440335,
                        'instantiations': 892410,
                        'errors': 943,
                        'errors_runs': [943, 943, 943],
                        'minflt_med': 96480},
               'default': {'wall_s': 0.6934,
                           'min_wall_s': 0.6795,
                           'rss_mb': 465.7,
                           'parse_s': 0.058,
                           'bind_s': 0.03,
                           'check_s': 0.519,
                           'types': 432143,
                           'instantiations': 840556,
                           'errors': 943,
                           'errors_runs': [943, 943, 943],
                           'minflt_med': 38116},
               'single': {'wall_s': 1.2774,
                          'min_wall_s': 1.275,
                          'rss_mb': 422.2,
                          'parse_s': 0.193,
                          'bind_s': 0.111,
                          'check_s': 0.945,
                          'types': 399786,
                          'instantiations': 730632,
                          'errors': 943,
                          'errors_runs': [943, 943, 943],
                          'minflt_med': 22966},
               'rattle_fast': {'wall_s': 0.3403,
                               'min_wall_s': 0.3267,
                               'rss_mb': 506.3,
                               'check_s': 0.262,
                               'types': 532918,
                               'instantiations': 3238338,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.6552, 'rss_mb': 404.6, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.6934,
                               'r_wall_s': 0.8071,
                               'k_rss_mb': 465.7,
                               'r_rss_mb': 740.6,
                               'ratio': 0.8591,
                               'rss_ratio': 0.6288,
                               'win': True},
               'single_cmp': {'k_wall_s': 1.2774,
                              'r_wall_s': 1.3967,
                              'k_rss_mb': 422.2,
                              'r_rss_mb': 448.4,
                              'ratio': 0.9146,
                              'rss_ratio': 0.9416,
                              'win': True},
               'nocheck_cmp': {'k_wall_s': 0.0551,
                               'r_wall_s': 0.1035,
                               'k_rss_mb': 113.3,
                               'r_rss_mb': 286.3,
                               'ratio': 0.5324,
                               'rss_ratio': 0.3957,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.3661,
                           'plain_wall_s': 0.396,
                           'pgo_over_plain_wall': 0.9245,
                           'speedup_pct': 7.55,
                           'pgo_rss_mib': 493.1,
                           'plain_rss_mib': 489.7,
                           'pgo_over_plain_rss': 1.0069},
               'note': '943 errors across all 3 modes. Wins default wall (0.859x) & RSS (0.629x), '
                       '--fast Check (0.259s vs 0.262s) & RSS (0.908x), and --singleThreaded wall '
                       '(1.2774s vs 1.3967s, 0.915x) & RSS (0.942x). Note shared-host load1 spikes on '
                       'initial run (18.75..24.05 default; 15.41..18.09 ST; rerun med 21.76 default, '
                       '11.36 ST). Beats tsc 7.1.2 (2.6979s, 0.257x), --noCheck 0.532x (0.396x RSS), '
                       'PGO 0.924x (+7.5%).'},
 't3-web': {'files': 5396,
            'lines': 1234716,
            'tier': 'large',
            'fast': {'wall_s': 0.7142,
                     'min_wall_s': 0.7044,
                     'rss_mb': 718.4,
                     'parse_s': 0.074,
                     'bind_s': 0.039,
                     'check_s': 0.559,
                     'non_check_s': 0.155,
                     'types': 647183,
                     'instantiations': 1049423,
                     'errors': 1756,
                     'errors_runs': [1759, 1756, 1754],
                     'minflt_med': 38251},
            'default': {'wall_s': 1.2394,
                        'min_wall_s': 1.2172,
                        'rss_mb': 715.2,
                        'parse_s': 0.073,
                        'bind_s': 0.036,
                        'check_s': 1.11,
                        'types': 668943,
                        'instantiations': 1013233,
                        'errors': 1758,
                        'errors_runs': [1760, 1758, 1756],
                        'minflt_med': 35118},
            'single': {'wall_s': 2.1777,
                       'min_wall_s': 2.1686,
                       'rss_mb': 610.2,
                       'parse_s': 0.272,
                       'bind_s': 0.158,
                       'check_s': 1.681,
                       'types': 604399,
                       'instantiations': 932708,
                       'errors': 1760,
                       'errors_runs': [1760, 1760, 1760],
                       'minflt_med': 20807},
            'rattle_fast': {'wall_s': 0.5368,
                            'min_wall_s': 0.533,
                            'rss_mb': 757.4,
                            'check_s': 0.387,
                            'types': 746015,
                            'instantiations': 4385586,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 0.9437, 'rss_mb': 587.3, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.2394,
                            'r_wall_s': 1.0773,
                            'k_rss_mb': 715.2,
                            'r_rss_mb': 985.0,
                            'ratio': 1.1505,
                            'rss_ratio': 0.7261,
                            'win': False},
            'single_cmp': {'k_wall_s': 2.1777,
                           'r_wall_s': 2.1829,
                           'k_rss_mb': 610.2,
                           'r_rss_mb': 652.4,
                           'ratio': 0.9976,
                           'rss_ratio': 0.9353,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.0748,
                            'r_wall_s': 0.1521,
                            'k_rss_mb': 136.5,
                            'r_rss_mb': 420.2,
                            'ratio': 0.4918,
                            'rss_ratio': 0.3248,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 0.7042,
                        'plain_wall_s': 0.7741,
                        'pgo_over_plain_wall': 0.9097,
                        'speedup_pct': 9.03,
                        'pgo_rss_mib': 700.3,
                        'plain_rss_mib': 700.3,
                        'pgo_over_plain_rss': 1.0},
            'note': '1,754-1,759 errors (--fast; 1,756-1,760 default; 1,760 ST). Parallel TS2859 '
                    'resolved: 0/38 recorded parallel runs (0/6 matrix, 0/10 --fast repeat, 0/10 '
                    'default repeat, 0/12 head-to-head vs v0.7.15-preview.1). Wins --singleThreaded '
                    'wall (2.1777s vs 2.1829s, 0.998x; head-to-head -6.46% wall / -9.6 MiB), default '
                    'RSS (0.726x), --fast RSS (0.949x), ST RSS (0.935x). Beats tsc 7.1.2 (1.2394s vs '
                    '3.1511s, 0.393x), --noCheck 0.492x (0.325x RSS), PGO 0.910x (+9.0%).'},
 't3-server': {'files': 3107,
               'lines': 1458241,
               'tier': 'large',
               'fast': {'wall_s': 1.5302,
                        'min_wall_s': 1.4495,
                        'rss_mb': 1035.5,
                        'parse_s': 0.085,
                        'bind_s': 0.054,
                        'check_s': 1.346,
                        'non_check_s': 0.184,
                        'types': 1599503,
                        'instantiations': 2954614,
                        'errors': 1413,
                        'errors_runs': [1413, 1413, 1414],
                        'minflt_med': 45379},
               'default': {'wall_s': 1.9554,
                           'min_wall_s': 1.9407,
                           'rss_mb': 1028.9,
                           'parse_s': 0.094,
                           'bind_s': 0.053,
                           'check_s': 1.797,
                           'types': 1569807,
                           'instantiations': 2783344,
                           'errors': 1414,
                           'errors_runs': [1414, 1414, 1414],
                           'minflt_med': 41974},
               'single': {'wall_s': 5.3362,
                          'min_wall_s': 5.3357,
                          'rss_mb': 956.3,
                          'parse_s': 0.289,
                          'bind_s': 0.173,
                          'check_s': 4.831,
                          'types': 1553245,
                          'instantiations': 2939554,
                          'errors': 1415,
                          'errors_runs': [1415, 1415, 1415],
                          'minflt_med': 28406},
               'rattle_fast': {'wall_s': 0.8744,
                               'min_wall_s': 0.844,
                               'rss_mb': 1124.4,
                               'check_s': 0.732,
                               'types': 1423479,
                               'instantiations': 10183864,
                               'errs': 1},
               'bun_default': {'rc': 1, 'wall_s': 1.5869, 'rss_mb': 803.2, 'errs': 1, 'timeout': False},
               'default_cmp': {'k_wall_s': 1.9554,
                               'r_wall_s': 1.9635,
                               'k_rss_mb': 1028.9,
                               'r_rss_mb': 1411.0,
                               'ratio': 0.9959,
                               'rss_ratio': 0.7292,
                               'win': True},
               'single_cmp': {'k_wall_s': 5.3362,
                              'r_wall_s': 3.5328,
                              'k_rss_mb': 956.3,
                              'r_rss_mb': 953.6,
                              'ratio': 1.5105,
                              'rss_ratio': 1.0028,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0796,
                               'r_wall_s': 0.1576,
                               'k_rss_mb': 155.4,
                               'r_rss_mb': 470.2,
                               'ratio': 0.5051,
                               'rss_ratio': 0.3305,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 1.419,
                           'plain_wall_s': 1.683,
                           'pgo_over_plain_wall': 0.8431,
                           'speedup_pct': 15.69,
                           'pgo_rss_mib': 1001.6,
                           'plain_rss_mib': 993.4,
                           'pgo_over_plain_rss': 1.0083},
               'note': '1,413-1,414 errors (--fast, 1,414 default, 1,415 ST, -1 vs v0.7.15-preview.1). '
                       'Wins default wall (1.9554s vs 1.9635s, 0.996x, 0.729x RSS) and --fast RSS '
                       '(0.921x). Direct head-to-head vs v0.7.15-preview.1: --fast -1.45% wall / -2.22% '
                       'CPU, default -1.21% wall, ST -12.30% wall / -12.57% CPU / -117.8 MiB RSS. '
                       '--noCheck 0.505x (0.331x RSS), PGO 0.843x (+15.7%).'},
 'sentry': {'files': 12957,
            'lines': 2113224,
            'tier': 'large',
            'fast': {'wall_s': 1.0961,
                     'min_wall_s': 1.038,
                     'rss_mb': 1201.6,
                     'parse_s': 0.151,
                     'bind_s': 0.086,
                     'check_s': 0.718,
                     'non_check_s': 0.378,
                     'types': 1097231,
                     'instantiations': 1188837,
                     'errors': 6374,
                     'errors_runs': [6374, 6374, 6376],
                     'minflt_med': 90395},
            'default': {'wall_s': 1.5288,
                        'min_wall_s': 1.4989,
                        'rss_mb': 1168.5,
                        'parse_s': 0.147,
                        'bind_s': 0.087,
                        'check_s': 1.145,
                        'types': 1076751,
                        'instantiations': 1085755,
                        'errors': 6374,
                        'errors_runs': [6374, 6371, 6379],
                        'minflt_med': 147717},
            'single': {'wall_s': 4.6258,
                       'min_wall_s': 4.5422,
                       'rss_mb': 1149.0,
                       'parse_s': 0.551,
                       'bind_s': 0.358,
                       'check_s': 3.553,
                       'types': 1090649,
                       'instantiations': 1131662,
                       'errors': 6393,
                       'errors_runs': [6393, 6393, 6393],
                       'minflt_med': 118878},
            'rattle_fast': {'wall_s': 1.3188,
                            'min_wall_s': 1.3178,
                            'rss_mb': 1600.5,
                            'check_s': 1.132,
                            'types': 1905017,
                            'instantiations': 5881612,
                            'errs': 1},
            'bun_default': {'rc': 1, 'wall_s': 4.5221, 'rss_mb': 1124.2, 'errs': 1, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.5288,
                            'r_wall_s': 2.361,
                            'k_rss_mb': 1168.5,
                            'r_rss_mb': 1699.3,
                            'ratio': 0.6475,
                            'rss_ratio': 0.6876,
                            'win': True},
            'single_cmp': {'k_wall_s': 4.6258,
                           'r_wall_s': 6.0435,
                           'k_rss_mb': 1149.0,
                           'r_rss_mb': 1368.4,
                           'ratio': 0.7654,
                           'rss_ratio': 0.8397,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.1471,
                            'r_wall_s': 0.2537,
                            'k_rss_mb': 259.1,
                            'r_rss_mb': 724.4,
                            'ratio': 0.5798,
                            'rss_ratio': 0.3577,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.1602,
                        'plain_wall_s': 1.2536,
                        'pgo_over_plain_wall': 0.9255,
                        'speedup_pct': 7.45,
                        'pgo_rss_mib': 1172.8,
                        'plain_rss_mib': 1173.5,
                        'pgo_over_plain_rss': 0.9994},
            'note': 'Wins all 3 modes vs ts-rattle: --fast 1.0961s vs 1.3188s (0.831x, 0.751x RSS, '
                    'Check 0.718s vs 1.132s; head-to-head -2.93% wall), default 1.5288s vs 2.3610s '
                    '(0.647x, 2.96x faster than Bun 1.5.0 4.5221s, 0.688x RSS), ST 4.6258s vs 6.0435s '
                    '(0.765x, 0.840x RSS, -3.20% wall head-to-head). 6,393 ST errors (TS2859=41 parity '
                    'across all 3 modes).'},
 'vscode': {'files': 11014,
            'lines': 3753164,
            'tier': 'large',
            'fast': {'wall_s': 2.672,
                     'min_wall_s': 2.552,
                     'rss_mb': 1747.4,
                     'parse_s': 0.27,
                     'bind_s': 0.179,
                     'check_s': 1.585,
                     'non_check_s': 1.087,
                     'types': 2009871,
                     'instantiations': 1503742,
                     'errors': 8190,
                     'errors_runs': [8190, 8189, 8191],
                     'minflt_med': 343246},
            'default': {'wall_s': 3.435,
                        'min_wall_s': 3.3477,
                        'rss_mb': 1741.5,
                        'parse_s': 0.273,
                        'bind_s': 0.174,
                        'check_s': 2.303,
                        'types': 1991183,
                        'instantiations': 1437154,
                        'errors': 8190,
                        'errors_runs': [8185, 8197, 8190],
                        'minflt_med': 382938},
            'single': {'wall_s': 9.2958,
                       'min_wall_s': 9.1719,
                       'rss_mb': 1864.0,
                       'parse_s': 1.488,
                       'bind_s': 0.952,
                       'check_s': 7.351,
                       'types': 1984768,
                       'instantiations': 1371831,
                       'errors': 8183,
                       'errors_runs': [8183, 8183, 8183],
                       'minflt_med': 401703},
            'rattle_fast': {'wall_s': 2.0379,
                            'min_wall_s': 1.9884,
                            'rss_mb': 2470.8,
                            'check_s': 1.697,
                            'types': 2876966,
                            'instantiations': 3654380,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 2.8624, 'rss_mb': 1283.1, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 3.435,
                            'r_wall_s': 2.9806,
                            'k_rss_mb': 1741.5,
                            'r_rss_mb': 2426.3,
                            'ratio': 1.1525,
                            'rss_ratio': 0.7178,
                            'win': False},
            'single_cmp': {'k_wall_s': 9.2958,
                           'r_wall_s': 9.6428,
                           'k_rss_mb': 1864.0,
                           'r_rss_mb': 2204.6,
                           'ratio': 0.964,
                           'rss_ratio': 0.8455,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.2241,
                            'r_wall_s': 0.4247,
                            'k_rss_mb': 269.3,
                            'r_rss_mb': 1438.9,
                            'ratio': 0.5277,
                            'rss_ratio': 0.1872,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.9404,
                        'plain_wall_s': 2.1388,
                        'pgo_over_plain_wall': 0.9072,
                        'speedup_pct': 9.28,
                        'pgo_rss_mib': 1742.8,
                        'plain_rss_mib': 1735.4,
                        'pgo_over_plain_rss': 1.0043},
            'note': 'Largest repo (3.75M lines). Wins --singleThreaded (9.2958s vs 9.6428s, 0.964x, '
                    '0.846x RSS), default RSS (0.718x), and --fast Check (1.585s vs 1.697s, 0.707x RSS, '
                    '-723.4 MiB). Matrix --fast showed shared-host load spike (2.6720s vs 2.0379s, '
                    '1.311x, load1 5.05-6.21 after rerun); direct head-to-head vs v0.7.15-preview.1 '
                    'improved -8.09% wall / -3.83% CPU (2.0544s vs 2.2352s). --noCheck 0.528x (0.187x '
                    'RSS), PGO 0.907x (+9.3%). 8,183 ST errors.'}}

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
                               'wall_s': 0.1896,
                               'rss_mb': 174.2,
                               'check_s': 0.099,
                               'timeout': False},
                 'tsgo': {'rc': 0, 'wall_s': 0.33, 'gc_mb': 193.6, 'check_s': 0.14, 'timeout': False}},
 't3-shared': {'tsrs-7.1.0': {'rc': 0,
                              'wall_s': 0.24,
                              'gc_mb': 327.6,
                              'check_s': 0.152,
                              'timeout': False},
               'ts-rust-0.8.0': {'rc': 0,
                                 'wall_s': 0.43,
                                 'gc_mb': 493.6,
                                 'check_s': 0.337,
                                 'timeout': False},
               'tsc-7.1.2': {'rc': 0,
                             'wall_s': 0.6979,
                             'rss_mb': 400.8,
                             'check_s': 0.569,
                             'timeout': False},
               'tsgo': {'rc': 0, 'wall_s': 1.11, 'gc_mb': 638.4, 'check_s': 0.789, 'timeout': False}},
 'typeorm': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 0.32, 'gc_mb': 352.5, 'check_s': 0.153, 'timeout': False},
             'ts-rust-0.8.0': {'rc': 0,
                               'wall_s': 0.49,
                               'gc_mb': 524.3,
                               'check_s': 0.277,
                               'timeout': False},
             'tsc-7.1.2': {'rc': 0,
                           'wall_s': 0.7663,
                           'rss_mb': 466.1,
                           'check_s': 0.438,
                           'timeout': False},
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
                                     'wall_s': 1.4151,
                                     'rss_mb': 774.6,
                                     'check_s': 1.373,
                                     'timeout': False},
                       'tsgo': {'rc': 0,
                                'wall_s': 2.26,
                                'gc_mb': 1251.9,
                                'check_s': 1.746,
                                'timeout': False}},
 'excalidraw': {'tsrs-7.1.0': {'rc': 0,
                               'wall_s': 0.38,
                               'gc_mb': 471.7,
                               'check_s': 0.28,
                               'timeout': False},
                'ts-rust-0.8.0': {'rc': 0,
                                  'wall_s': 0.88,
                                  'gc_mb': 618.4,
                                  'check_s': 0.746,
                                  'timeout': False},
                'tsc-7.1.2': {'rc': 0,
                              'wall_s': 1.0096,
                              'rss_mb': 646.8,
                              'check_s': 0.865,
                              'timeout': False},
                'tsgo': {'rc': 0, 'wall_s': 1.43, 'gc_mb': 779.9, 'check_s': 1.041, 'timeout': False}},
 'playwright': {'tsrs-7.1.0': {'rc': 0,
                               'wall_s': 0.33,
                               'gc_mb': 450.0,
                               'check_s': 0.218,
                               'timeout': False},
                'ts-rust-0.8.0': {'rc': 0,
                                  'wall_s': 0.59,
                                  'gc_mb': 706.7,
                                  'check_s': 0.432,
                                  'timeout': False},
                'tsc-7.1.2': {'rc': 0,
                              'wall_s': 0.8603,
                              'rss_mb': 617.3,
                              'check_s': 0.691,
                              'timeout': False},
                'tsgo': {'rc': 0, 'wall_s': 1.38, 'gc_mb': 841.9, 'check_s': 0.916, 'timeout': False}},
 't3-mobile': {'tsrs-7.1.0': {'rc': 0,
                              'wall_s': 0.82,
                              'gc_mb': 730.8,
                              'check_s': 0.652,
                              'timeout': False},
               'ts-rust-0.8.0': {'rc': 0,
                                 'wall_s': 1.4,
                                 'gc_mb': 1522.4,
                                 'check_s': 1.136,
                                 'timeout': False},
               'tsc-7.1.2': {'rc': 0,
                             'wall_s': 2.6979,
                             'rss_mb': 1344.2,
                             'check_s': 2.247,
                             'timeout': False},
               'tsgo': {'rc': 0, 'wall_s': 3.48, 'gc_mb': 1937.7, 'check_s': 2.59, 'timeout': False}},
 't3-web': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 1.18, 'gc_mb': 946.4, 'check_s': 0.942, 'timeout': False},
            'ts-rust-0.8.0': {'rc': 0,
                              'wall_s': 2.25,
                              'gc_mb': 2024.5,
                              'check_s': 1.707,
                              'timeout': False},
            'tsc-7.1.2': {'rc': 0,
                          'wall_s': 3.1511,
                          'rss_mb': 1801.4,
                          'check_s': 2.65,
                          'timeout': False},
            'tsgo': {'rc': 0, 'wall_s': 5.21, 'gc_mb': 2656.3, 'check_s': 3.801, 'timeout': False}},
 't3-server': {'tsrs-7.1.0': {'rc': 2,
                              'wall_s': 2.41,
                              'gc_mb': 1327.3,
                              'check_s': 2.162,
                              'timeout': False},
               'ts-rust-0.8.0': {'rc': 2,
                                 'wall_s': 4.0,
                                 'gc_mb': 3613.3,
                                 'check_s': 3.538,
                                 'timeout': False},
               'tsc-7.1.2': {'rc': 2,
                             'wall_s': 8.19,
                             'gc_mb': 2197.8,
                             'check_s': 6.911,
                             'timeout': False},
               'tsgo': {'rc': -9, 'wall_s': 22.14, 'gc_mb': None, 'check_s': None, 'timeout': True}},
 'sentry': {'tsrs-7.1.0': {'rc': 2, 'wall_s': 3.0, 'gc_mb': 1577.2, 'check_s': 2.646, 'timeout': False},
            'ts-rust-0.8.0': {'rc': 2,
                              'wall_s': 6.38,
                              'gc_mb': 3706.2,
                              'check_s': 5.463,
                              'timeout': False},
            'tsc-7.1.2': {'rc': 2, 'wall_s': 8.69, 'gc_mb': 2543.3, 'check_s': 6.825, 'timeout': False},
            'tsgo': {'rc': -9, 'wall_s': 22.15, 'gc_mb': None, 'check_s': None, 'timeout': True}},
 'vscode': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 3.17, 'gc_mb': 1971.4, 'check_s': 2.558, 'timeout': False},
            'ts-rust-0.8.0': {'rc': -9,
                              'wall_s': 22.14,
                              'gc_mb': None,
                              'check_s': None,
                              'timeout': True},
            'tsc-7.1.2': {'rc': 0,
                          'wall_s': 20.43,
                          'gc_mb': 3945.1,
                          'check_s': 12.524,
                          'timeout': False},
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

OPTIMIZATION_ROADMAP = [{'area': 't3-server, excalidraw & t3-web parallel wall-time gap',
  'evidence': 'Direct head-to-head vs v0.7.15-preview.1 won 15/15 core cells on wall time (0.965x), 12/15 on '
              'CPU (0.972x), and 11/15 on Peak RSS — including --singleThreaded 5/5 across wall (0.942x), '
              'CPU (0.940x), and RSS (t3-server -12.30% wall / -12.57% CPU / -117.8 MiB; t3-web -6.46% wall '
              '/ -9.6 MiB; excalidraw -4.34% wall; sentry -3.20% wall / -18.9 MiB; vscode -2.13% wall) and '
              '--fast 5/5 wall (vscode -8.09% wall / -3.83% CPU, sentry -2.93%, excalidraw -1.59%, t3-server '
              '-1.45% wall / -2.22% CPU). Against ts-rattle, --fast still trails on t3-server (1.5302s vs '
              '0.8744s, 1.750x; 5.3362s vs 3.5328s ST, 1.510x), excalidraw (0.2829s vs 0.1797s, 1.574x), and '
              't3-web (0.7142s vs 0.5368s, 1.330x). CPU sampling profiles list instantiate_type_slow (1.84% '
              '--fast, 1.53% ST), infer_from_signature_lazy_params_slow (1.43% --fast), and '
              'resolve_symbol_with_meaning_miss (1.32% --fast on t3-server, 2.85% on vscode, 2.75% on '
              'excalidraw).',
  'target': 't3-server (1.750x), excalidraw (1.574x), t3-web (1.330x)'},
 {'area': 'Nine verified optimizations shipped since v0.7.15-preview.1',
  'evidence': 'Shipped exact TS2739/TS2740 diagnostics for multiple missing required properties (+62 TS2739, '
              '+145 TS2740, +207 combined across 11 repos in --singleThreaded; excalidraw 469 -> 468, '
              't3-server 1,416 -> 1,415); GC-scanned SharedSet/SharedPairShardCold and UnmanagedPtrStrU8Set '
              'under -gc boehm (zero -gc none overhead); packed 5 flow-skip arrays into 24-byte '
              'FlowSkipEntry AoS (-192 B Checker, -32 B walk frame); packed 16,384 long_cmp slots into u64 '
              '(-16 KiB/worker) and unified resolve_symbol_with_meaning_miss tail; sized non-shared '
              '--singleThreaded TypeStore from env.symbols.len and enabled res_sym_l1; kept dense TypeStore '
              'slabs THP-eligible (>600K/>900K) with tuned park_or_exit (128 spins / 500 us); skipped >=80 '
              'MiB symbol populate cliffs with live sf.imports augmentation scanning, single-CCD merge cap '
              '(<=6), and quota-aware parse+bind workers; added --singleThreaded anon_obj_map deduplication '
              '(cutting t3-server ST types and -117.8 MiB RSS) with acquire loads in reclaim_retired and '
              'local-ring-first sig_tp_mask checks; and cached effective_fast_cpus with bare augmentation '
              'texts pre-filtering. --singleThreaded broke below parity at 9/11 wall wins (0.957x geomean, '
              'from 1.017x) and 7/11 RSS wins (0.947x); default reached 7/11 wall wins (0.950x, 10/11 CPU '
              '0.801x, 9/11 RSS 0.802x); PGO beat plain ThinLTO 11/11 (0.908x, +5.7% to +15.7%).',
  'target': '--singleThreaded 0.957x (9/11), default 0.950x (7/11), PGO 0.908x (11/11)'},
 {'area': '500-case TypeScript conformance & real-world diagnostics',
  'evidence': 'The 500-case conformance suite matches 490/500 (98.0%, 10 diffs) against ts-rust (TypeScript '
              '7.2-dev) and 488/500 (97.6%, 12 diffs) against tsc 7.1.2, with 0 crashes and 0 timeouts. The '
              'two baseline-only differences (controlFlowNullishCoalescingFalsyLeft.ts#check and '
              'reactJsxReactResolvedNodeNext.tsx#check) match ts-rust. t3-web parallel TS2859 is resolved '
              '(0/38 recorded parallel runs: 0/6 matrix, 0/10 --fast repeat, 0/10 default repeat, 0/12 '
              'head-to-head vs v0.7.15-preview.1; 0/47 including --singleThreaded). trpc-server stays at 0 '
              'errors across all 3 modes; t3-server ST is 1,415 (-1), excalidraw ST is 468 (-1), t3-web ST '
              'is 1,760, sentry ST is 6,393 (TS2859=41 parity across all 3 modes), and vscode ST is 8,183.',
  'target': 'remaining 10 corpus diffs vs ts-rust, sentry TS2859=41 and real-world diagnostics'},
 {'area': 'Shared-host load disclosure, GC collector progress & OS overhead',
  'evidence': 'All 33 matrix cells ran on a shared host (matrix load 1.89 -> 3.03; extra checks 3.03 -> '
              '3.33; head-to-head 3.33 -> 1.71). Three spiked cells were rerun once (initial raw rounds '
              'preserved): t3-mobile default (initial load1 18.75..24.05, K=[3.4137, 0.6553, 0.771]s, '
              'R=[1.0441, 1.2674, 1.1444]s; rerun load1 med 21.76), t3-mobile --singleThreaded (initial '
              'load1 15.41..18.09, K=[1.828, 1.4508, 1.4787]s, R=[1.7743, 1.5203, 1.5572]s; rerun load1 med '
              '11.36), and vscode --fast (initial load1 3.45..4.90, K=[2.8422, 2.5122, 3.0988]s, R=[3.0867, '
              '2.0684, 2.0833]s; rerun load1 5.05..6.21, med 5.88, 2.6720s vs 2.0379s, 1.311x). Direct '
              'head-to-head vs v0.7.15-preview.1 on vscode --fast improved -8.09% wall / -3.83% CPU (2.0544s '
              'vs 2.2352s, load1 3.24). CPU sampling profiles list libc:sem_trywait at 2.34%-6.52%, '
              'libc:syscall at 0.77%-1.94%, libc:[internal] at 2.58%-5.78%, jemalloc:[internal] at '
              '0.87%-1.78%, and FastSharedPairCache::insert_or_get_slow at 3.21% on excalidraw --fast and '
              '1.53% on t3-web --fast. A -gc boehm parallel-mark collector issue remains open for '
              'investigation (progress: GC-scanning CallArgCache, SharedSet/SharedPairShardCold, and '
              'UnmanagedPtrStrU8Set; release binaries use -gc none + jemalloc).',
  'target': 'shared pair cache overhead, syscall/semaphore overhead, -gc boehm parallel-mark investigation'}]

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
        commit = "bec767c"
        snap_date = "2027-01-01"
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
        "snapshot_label": "v0.7.16-preview.1 · Verified 11-Repo Snapshot (PGO + ThinLTO, -gc none + jemalloc)",
        "snapshot": f"main @ {commit}",
        "snapshot_date": snap_date,
        "commit": commit,
        "v_version": v_version,
        "methodology_note": (
            f"Verified 33-cell benchmark matrix at {commit} (v0.7.16-preview.1, {snap_date}, {v_version}, clang 23.1.7; "
            "profile-guided optimization trained on 7 separate repositories across 14 clean runs + Clang ThinLTO, -no-bounds-checking -gc none -ljemalloc). "
            "All 11 repos ran 1 warmup + 3 counterbalanced rounds via os.wait4 on AMD Ryzen 9 5900X "
            "(shared host load 1.89 -> 3.03; extra checks 3.03 -> 3.33; head-to-head 3.33 -> 1.71). "
            "Transparency notes: three spiked cells were rerun once (initial t3-mobile default load1 18.75..24.05, "
            "t3-mobile ST load1 15.41..18.09, vscode --fast load1 3.45..4.90; rerun vscode --fast 2.6720s vs 2.0379s, 1.311x at load1 5.05..6.21; "
            "direct head-to-head vs v0.7.15-preview.1 improved -8.09% wall / -3.83% CPU at load1 3.24); "
            "t3-web parallel TS2859 is resolved (0/38 recorded parallel runs: 0/6 matrix, 0/10 --fast repeat, 0/10 default repeat, 0/12 head-to-head); "
            "sentry keeps TS2859=41 parity across all 3 modes; a -gc boehm parallel-mark collector issue remains open "
            "(progress: GC-scanning CallArgCache, SharedSet/SharedPairShardCold, and UnmanagedPtrStrU8Set; release builds use -gc none + jemalloc). "
            "Live rivals: ts-rattle (7.2.0-dev.20261208.1), Bun 1.5.0 (default, 5/11 wall wins 0.858x, 11/11 CPU 0.446x), "
            "and tsc 7.1.2 (8 smaller repos inside 2.5 GiB cap: 8/8 default 0.306x wall / 0.477x RSS, 8/8 ST 0.352x wall / 0.556x RSS; "
            "t3-server, sentry, and vscode exceeded 2500M and fall back with tsgo/tsrs/ts-rust to historical reference baselines)."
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
            "tag": "v0.7.16-preview.1",
            "url": "https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.16-preview.1",
            "asset": "kestrel-v0.7.16-preview.1-linux-x86_64.tar.gz",
            "asset_url": "https://github.com/ulises-jeremias/kestrel/releases/download/v0.7.16-preview.1/kestrel-v0.7.16-preview.1-linux-x86_64.tar.gz",
            "binary_bytes": 7798568,
            "binary_sha256": "eb8897d192be8e8df792706473850f39f6690610b1f773d1fbe797152f3cac92",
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
