#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads live benchmark JSON via --audit <path> when supplied, or full suite
results from bench/results/**/result.json when schema-compatible. Otherwise
emits the verified main @ 927801d (2026-12-31, v0.7.9-preview.1) benchmark snapshot compiled with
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

PROJECT_NOTES = {'trpc-server': '0 errors across all 3 modes (matching ts-rattle and Bun 1.5.0). Wins --fast Check '
                '(0.032s vs 0.050s), beats Bun 1.5.0 in default (0.0704s vs 0.1267s), wins --noCheck '
                '(0.483x, 0.647x RSS), and PGO vs plain (0.953x).',
 't3-shared': '9 errors across all 3 modes. Wins default wall (0.857x) & RSS (0.870x), beats Bun 1.5.0 '
              '(0.1917s vs 0.2211s), wins --noCheck (0.523x, 0.592x RSS), and PGO vs plain (0.941x).',
 'typeorm': '211 errors (--fast/default; 218 --singleThreaded). Wins --singleThreaded wall (0.7534s vs '
            '0.7849s, 0.960x), wins --noCheck (0.492x, 0.524x RSS), and PGO vs plain (0.946x).',
 't3-client-runtime': '632 errors across all 3 modes. Wins default wall (0.742x) & RSS (0.642x), beats '
                      'Bun 1.5.0 (0.3682s vs 0.5546s), wins --fast RSS (0.975x), --singleThreaded RSS '
                      '(0.967x), & --noCheck (0.444x, 0.491x RSS).',
 'excalidraw': '559 errors (--fast, 561-562 default, 575 --singleThreaded). Wins default RSS (0.952x), '
               '--noCheck (0.523x, 0.496x RSS), and PGO vs plain (0.920x, +8.0%). ASan clean; --fast '
               'gap (1.694x) tracked.',
 'playwright': '357-360 errors (--fast, 358-360 default, 360 --singleThreaded). Wins default wall '
               '(0.902x) & RSS (0.888x), beats Bun 1.5.0 (0.2717s vs 0.3261s), wins --noCheck (0.500x, '
               '0.549x RSS), and PGO vs plain (0.939x).',
 't3-mobile': '946 errors across all 3 modes. --fast improved -2.9% vs v0.7.8-preview.1 (0.3734s). Wins '
              'default wall (0.868x) & RSS (0.585x), --fast RSS (0.919x), --singleThreaded RSS '
              '(0.948x), --noCheck (0.532x, 0.412x RSS), & PGO vs plain (0.905x, +9.4%).',
 't3-web': '1,767-1,769 errors (--fast, 1,770 --singleThreaded). --fast improved -9.3% vs '
           'v0.7.8-preview.1 (0.7032s). Wins default RSS (0.728x), --fast RSS (0.946x), '
           '--singleThreaded RSS (0.961x), --noCheck (0.451x, 0.340x RSS), & PGO vs plain (0.955x).',
 't3-server': 'Down to 1,451-1,457 errors (--fast, -18 vs v0.7.8-preview.1; 1,459 --singleThreaded). '
              'Wins default RSS (0.772x), --fast RSS (0.964x), --noCheck (0.505x, 0.347x RSS), & PGO vs '
              'plain (0.879x, +12.1%). ASan clean; --fast gap (1.883x) tracked.',
 'sentry': 'Wins all 3 modes: --fast (1.1545s vs 1.3535s, 0.853x, 0.752x RSS), default (1.5058s vs '
           '2.3353s, 0.645x, 1.55x faster than ts-rattle, 2.92x faster than Bun 1.5.0 4.3937s, 0.701x '
           'RSS), and --singleThreaded (4.9339s vs 5.9054s, 0.836x, 0.888x RSS). --noCheck 0.546x '
           '(0.339x RSS); 6,723-6,727 errors (-48 vs v0.7.8-preview.1).',
 'vscode': 'Largest repo (3.75M lines). Wins --fast wall (2.0642s vs 2.0887s, 0.988x; r2 1.8790s, '
           'PGO-vs-plain 1.9616s), RSS (1,756.9 vs 2,471.2 MiB, 0.711x), & Check (1.350s vs 1.450s), '
           'default RSS (0.717x), --singleThreaded RSS (0.909x), & --noCheck (0.419x, 0.195x RSS). '
           '8,206-8,216 errors.'}

# Verified snapshot at main @ 927801d (2026-12-31, v0.7.9-preview.1, V 0.5.3 f6e6698, clang 23.1.7)
# 11 repos x 3 modes + --fast --noCheck + PGO vs plain ThinLTO (1 warmup + 3 counterbalanced rounds, os.wait4)
CURRENT_SNAPSHOT = {'trpc-server': {'files': 944,
                 'lines': 210271,
                 'tier': 'medium',
                 'fast': {'wall_s': 0.069,
                          'min_wall_s': 0.0682,
                          'rss_mb': 161.7,
                          'parse_s': 0.013,
                          'bind_s': 0.006,
                          'check_s': 0.032,
                          'non_check_s': 0.037,
                          'types': 50383,
                          'instantiations': 93528,
                          'errors': 0,
                          'errors_runs': [0, 0, 0],
                          'minflt_med': 14418},
                 'default': {'wall_s': 0.0704,
                             'min_wall_s': 0.0693,
                             'rss_mb': 144.6,
                             'parse_s': 0.014,
                             'bind_s': 0.006,
                             'check_s': 0.037,
                             'types': 48079,
                             'instantiations': 78006,
                             'errors': 0,
                             'errors_runs': [0, 0, 0],
                             'minflt_med': 11619},
                 'single': {'wall_s': 0.1766,
                            'min_wall_s': 0.1708,
                            'rss_mb': 110.0,
                            'parse_s': 0.046,
                            'bind_s': 0.021,
                            'check_s': 0.095,
                            'types': 64378,
                            'instantiations': 98527,
                            'errors': 0,
                            'errors_runs': [0, 0, 0],
                            'minflt_med': 6169},
                 'rattle_fast': {'wall_s': 0.0609,
                                 'min_wall_s': 0.0607,
                                 'rss_mb': 126.6,
                                 'check_s': 0.05,
                                 'types': 73606,
                                 'instantiations': 245045,
                                 'errs': 0},
                 'bun_default': {'rc': 0, 'wall_s': 0.1267, 'rss_mb': 116.1, 'errs': 0, 'timeout': False},
                 'default_cmp': {'k_wall_s': 0.0704,
                                 'r_wall_s': 0.0689,
                                 'k_rss_mb': 144.6,
                                 'r_rss_mb': 132.3,
                                 'ratio': 1.0218,
                                 'rss_ratio': 1.093,
                                 'win': False},
                 'single_cmp': {'k_wall_s': 0.1766,
                                'r_wall_s': 0.1739,
                                'k_rss_mb': 110.0,
                                'r_rss_mb': 106.6,
                                'ratio': 1.0155,
                                'rss_ratio': 1.0319,
                                'win': False},
                 'nocheck_cmp': {'k_wall_s': 0.0168,
                                 'r_wall_s': 0.0348,
                                 'k_rss_mb': 67.6,
                                 'r_rss_mb': 104.4,
                                 'ratio': 0.4828,
                                 'rss_ratio': 0.6475,
                                 'win': True},
                 'pgo_cmp': {'pgo_wall_s': 0.066,
                             'plain_wall_s': 0.0692,
                             'pgo_over_plain_wall': 0.9532,
                             'speedup_pct': 4.68,
                             'pgo_rss_mib': 160.7,
                             'plain_rss_mib': 160.4,
                             'pgo_over_plain_rss': 1.0019},
                 'note': '0 errors across all 3 modes (matching ts-rattle and Bun 1.5.0). Wins --fast Check '
                         '(0.032s vs 0.050s), beats Bun 1.5.0 in default (0.0704s vs 0.1267s), wins '
                         '--noCheck (0.483x, 0.647x RSS), and PGO vs plain (0.953x).'},
 't3-shared': {'files': 781,
               'lines': 432149,
               'tier': 't3',
               'fast': {'wall_s': 0.1383,
                        'min_wall_s': 0.1339,
                        'rss_mb': 244.1,
                        'parse_s': 0.017,
                        'bind_s': 0.007,
                        'check_s': 0.095,
                        'non_check_s': 0.043,
                        'types': 191887,
                        'instantiations': 538061,
                        'errors': 9,
                        'errors_runs': [9, 9, 9],
                        'minflt_med': 24978},
               'default': {'wall_s': 0.1917,
                           'min_wall_s': 0.1835,
                           'rss_mb': 218.0,
                           'parse_s': 0.018,
                           'bind_s': 0.008,
                           'check_s': 0.144,
                           'types': 189199,
                           'instantiations': 497539,
                           'errors': 9,
                           'errors_runs': [9, 9, 9],
                           'minflt_med': 21291},
               'single': {'wall_s': 0.4075,
                          'min_wall_s': 0.3985,
                          'rss_mb': 183.1,
                          'parse_s': 0.054,
                          'bind_s': 0.027,
                          'check_s': 0.319,
                          'types': 247956,
                          'instantiations': 540714,
                          'errors': 9,
                          'errors_runs': [9, 9, 9],
                          'minflt_med': 12673},
               'rattle_fast': {'wall_s': 0.106,
                               'min_wall_s': 0.1057,
                               'rss_mb': 216.3,
                               'check_s': 0.07,
                               'types': 187367,
                               'instantiations': 761582,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.2211, 'rss_mb': 175.7, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.1917,
                               'r_wall_s': 0.2236,
                               'k_rss_mb': 218.0,
                               'r_rss_mb': 250.5,
                               'ratio': 0.8573,
                               'rss_ratio': 0.8703,
                               'win': True},
               'single_cmp': {'k_wall_s': 0.4075,
                              'r_wall_s': 0.3751,
                              'k_rss_mb': 183.1,
                              'r_rss_mb': 182.3,
                              'ratio': 1.0864,
                              'rss_ratio': 1.0044,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0189,
                               'r_wall_s': 0.0361,
                               'k_rss_mb': 73.0,
                               'r_rss_mb': 123.4,
                               'ratio': 0.5235,
                               'rss_ratio': 0.5916,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.1362,
                           'plain_wall_s': 0.1448,
                           'pgo_over_plain_wall': 0.9406,
                           'speedup_pct': 5.94,
                           'pgo_rss_mib': 243.4,
                           'plain_rss_mib': 243.7,
                           'pgo_over_plain_rss': 0.9988},
               'note': '9 errors across all 3 modes. Wins default wall (0.857x) & RSS (0.870x), beats Bun '
                       '1.5.0 (0.1917s vs 0.2211s), wins --noCheck (0.523x, 0.592x RSS), and PGO vs plain '
                       '(0.941x).'},
 'typeorm': {'files': 3568,
             'lines': 386097,
             'tier': 'medium',
             'fast': {'wall_s': 0.2131,
                      'min_wall_s': 0.2021,
                      'rss_mb': 293.2,
                      'parse_s': 0.024,
                      'bind_s': 0.015,
                      'check_s': 0.127,
                      'non_check_s': 0.086,
                      'types': 236303,
                      'instantiations': 359600,
                      'errors': 211,
                      'errors_runs': [211, 211, 211],
                      'minflt_med': 29940},
             'default': {'wall_s': 0.2569,
                         'min_wall_s': 0.2561,
                         'rss_mb': 269.7,
                         'parse_s': 0.024,
                         'bind_s': 0.016,
                         'check_s': 0.185,
                         'types': 233103,
                         'instantiations': 349240,
                         'errors': 211,
                         'errors_runs': [211, 211, 211],
                         'minflt_med': 26014},
             'single': {'wall_s': 0.7534,
                        'min_wall_s': 0.746,
                        'rss_mb': 226.0,
                        'parse_s': 0.097,
                        'bind_s': 0.069,
                        'check_s': 0.574,
                        'types': 235351,
                        'instantiations': 335782,
                        'errors': 218,
                        'errors_runs': [218, 218, 218],
                        'minflt_med': 13922},
             'rattle_fast': {'wall_s': 0.1802,
                             'min_wall_s': 0.1757,
                             'rss_mb': 252.6,
                             'check_s': 0.107,
                             'types': 175834,
                             'instantiations': 313278,
                             'errs': 0},
             'bun_default': {'rc': 0, 'wall_s': 0.2443, 'rss_mb': 171.7, 'errs': 0, 'timeout': False},
             'default_cmp': {'k_wall_s': 0.2569,
                             'r_wall_s': 0.2202,
                             'k_rss_mb': 269.7,
                             'r_rss_mb': 256.8,
                             'ratio': 1.1667,
                             'rss_ratio': 1.0502,
                             'win': False},
             'single_cmp': {'k_wall_s': 0.7534,
                            'r_wall_s': 0.7849,
                            'k_rss_mb': 226.0,
                            'r_rss_mb': 216.8,
                            'ratio': 0.9599,
                            'rss_ratio': 1.0424,
                            'win': True},
             'nocheck_cmp': {'k_wall_s': 0.0436,
                             'r_wall_s': 0.0886,
                             'k_rss_mb': 94.6,
                             'r_rss_mb': 180.4,
                             'ratio': 0.4921,
                             'rss_ratio': 0.5244,
                             'win': True},
             'pgo_cmp': {'pgo_wall_s': 0.209,
                         'plain_wall_s': 0.2211,
                         'pgo_over_plain_wall': 0.9457,
                         'speedup_pct': 5.43,
                         'pgo_rss_mib': 293.2,
                         'plain_rss_mib': 292.0,
                         'pgo_over_plain_rss': 1.004},
             'note': '211 errors (--fast/default; 218 --singleThreaded). Wins --singleThreaded wall (0.7534s '
                     'vs 0.7849s, 0.960x), wins --noCheck (0.492x, 0.524x RSS), and PGO vs plain (0.946x).'},
 't3-client-runtime': {'files': 1398,
                       'lines': 480224,
                       'tier': 't3',
                       'fast': {'wall_s': 0.2646,
                                'min_wall_s': 0.261,
                                'rss_mb': 303.7,
                                'parse_s': 0.025,
                                'bind_s': 0.012,
                                'check_s': 0.2,
                                'non_check_s': 0.065,
                                'types': 326415,
                                'instantiations': 727397,
                                'errors': 632,
                                'errors_runs': [632, 632, 632],
                                'minflt_med': 33788},
                       'default': {'wall_s': 0.3682,
                                   'min_wall_s': 0.3488,
                                   'rss_mb': 281.2,
                                   'parse_s': 0.025,
                                   'bind_s': 0.011,
                                   'check_s': 0.285,
                                   'types': 314127,
                                   'instantiations': 653345,
                                   'errors': 632,
                                   'errors_runs': [632, 632, 632],
                                   'minflt_med': 30102},
                       'single': {'wall_s': 1.0456,
                                  'min_wall_s': 1.0009,
                                  'rss_mb': 252.3,
                                  'parse_s': 0.073,
                                  'bind_s': 0.038,
                                  'check_s': 0.776,
                                  'types': 399514,
                                  'instantiations': 686622,
                                  'errors': 632,
                                  'errors_runs': [632, 632, 632],
                                  'minflt_med': 20282},
                       'rattle_fast': {'wall_s': 0.2243,
                                       'min_wall_s': 0.2233,
                                       'rss_mb': 311.4,
                                       'check_s': 0.186,
                                       'types': 327415,
                                       'instantiations': 2846697,
                                       'errs': 0},
                       'bun_default': {'rc': 0,
                                       'wall_s': 0.5546,
                                       'rss_mb': 242.2,
                                       'errs': 0,
                                       'timeout': False},
                       'default_cmp': {'k_wall_s': 0.3682,
                                       'r_wall_s': 0.4962,
                                       'k_rss_mb': 281.2,
                                       'r_rss_mb': 437.9,
                                       'ratio': 0.742,
                                       'rss_ratio': 0.6422,
                                       'win': True},
                       'single_cmp': {'k_wall_s': 1.0456,
                                      'r_wall_s': 0.8264,
                                      'k_rss_mb': 252.3,
                                      'r_rss_mb': 260.8,
                                      'ratio': 1.2652,
                                      'rss_ratio': 0.9674,
                                      'win': False},
                       'nocheck_cmp': {'k_wall_s': 0.0211,
                                       'r_wall_s': 0.0475,
                                       'k_rss_mb': 73.6,
                                       'r_rss_mb': 149.9,
                                       'ratio': 0.4442,
                                       'rss_ratio': 0.491,
                                       'win': True},
                       'pgo_cmp': {'pgo_wall_s': 0.2493,
                                   'plain_wall_s': 0.2643,
                                   'pgo_over_plain_wall': 0.9432,
                                   'speedup_pct': 5.68,
                                   'pgo_rss_mib': 305.0,
                                   'plain_rss_mib': 302.6,
                                   'pgo_over_plain_rss': 1.0078},
                       'note': '632 errors across all 3 modes. Wins default wall (0.742x) & RSS (0.642x), '
                               'beats Bun 1.5.0 (0.3682s vs 0.5546s), wins --fast RSS (0.975x), '
                               '--singleThreaded RSS (0.967x), & --noCheck (0.444x, 0.491x RSS).'},
 'excalidraw': {'files': 1504,
                'lines': 449971,
                'tier': 'medium',
                'fast': {'wall_s': 0.3021,
                         'min_wall_s': 0.273,
                         'rss_mb': 313.1,
                         'parse_s': 0.026,
                         'bind_s': 0.014,
                         'check_s': 0.237,
                         'non_check_s': 0.065,
                         'types': 159759,
                         'instantiations': 131851,
                         'errors': 559,
                         'errors_runs': [559, 559, 559],
                         'minflt_med': 28900},
                'default': {'wall_s': 0.4059,
                            'min_wall_s': 0.4013,
                            'rss_mb': 301.2,
                            'parse_s': 0.024,
                            'bind_s': 0.012,
                            'check_s': 0.342,
                            'types': 156431,
                            'instantiations': 120584,
                            'errors': 562,
                            'errors_runs': [562, 562, 561],
                            'minflt_med': 24749},
                'single': {'wall_s': 0.7631,
                           'min_wall_s': 0.7591,
                           'rss_mb': 255.2,
                           'parse_s': 0.086,
                           'bind_s': 0.05,
                           'check_s': 0.614,
                           'types': 238106,
                           'instantiations': 108423,
                           'errors': 575,
                           'errors_runs': [575, 575, 575],
                           'minflt_med': 13303},
                'rattle_fast': {'wall_s': 0.1783,
                                'min_wall_s': 0.1679,
                                'rss_mb': 285.7,
                                'check_s': 0.14,
                                'types': 213007,
                                'instantiations': 541636,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3462, 'rss_mb': 234.3, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.4059,
                                'r_wall_s': 0.3018,
                                'k_rss_mb': 301.2,
                                'r_rss_mb': 316.5,
                                'ratio': 1.3449,
                                'rss_ratio': 0.9517,
                                'win': False},
                'single_cmp': {'k_wall_s': 0.7631,
                               'r_wall_s': 0.753,
                               'k_rss_mb': 255.2,
                               'r_rss_mb': 242.4,
                               'ratio': 1.0134,
                               'rss_ratio': 1.0528,
                               'win': False},
                'nocheck_cmp': {'k_wall_s': 0.0259,
                                'r_wall_s': 0.0495,
                                'k_rss_mb': 81.6,
                                'r_rss_mb': 164.4,
                                'ratio': 0.5232,
                                'rss_ratio': 0.4964,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2745,
                            'plain_wall_s': 0.2985,
                            'pgo_over_plain_wall': 0.9196,
                            'speedup_pct': 8.04,
                            'pgo_rss_mib': 311.7,
                            'plain_rss_mib': 309.3,
                            'pgo_over_plain_rss': 1.0075},
                'note': '559 errors (--fast, 561-562 default, 575 --singleThreaded). Wins default RSS '
                        '(0.952x), --noCheck (0.523x, 0.496x RSS), and PGO vs plain (0.920x, +8.0%). ASan '
                        'clean; --fast gap (1.694x) tracked.'},
 'playwright': {'files': 1527,
                'lines': 586655,
                'tier': 'medium',
                'fast': {'wall_s': 0.2061,
                         'min_wall_s': 0.2017,
                         'rss_mb': 342.3,
                         'parse_s': 0.031,
                         'bind_s': 0.015,
                         'check_s': 0.129,
                         'non_check_s': 0.077,
                         'types': 235791,
                         'instantiations': 301768,
                         'errors': 359,
                         'errors_runs': [359, 357, 360],
                         'minflt_med': 31458},
                'default': {'wall_s': 0.2717,
                            'min_wall_s': 0.2632,
                            'rss_mb': 321.6,
                            'parse_s': 0.043,
                            'bind_s': 0.022,
                            'check_s': 0.274,
                            'types': 230927,
                            'instantiations': 277378,
                            'errors': 358,
                            'errors_runs': [358, 358, 360],
                            'minflt_med': 26488},
                'single': {'wall_s': 1.035,
                           'min_wall_s': 0.9999,
                           'rss_mb': 271.2,
                           'parse_s': 0.203,
                           'bind_s': 0.105,
                           'check_s': 0.774,
                           'types': 254909,
                           'instantiations': 270713,
                           'errors': 360,
                           'errors_runs': [360, 360, 360],
                           'minflt_med': 63671},
                'rattle_fast': {'wall_s': 0.19,
                                'min_wall_s': 0.1713,
                                'rss_mb': 321.3,
                                'check_s': 0.124,
                                'types': 358969,
                                'instantiations': 605385,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3261, 'rss_mb': 255.0, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.2717,
                                'r_wall_s': 0.3011,
                                'k_rss_mb': 321.6,
                                'r_rss_mb': 362.0,
                                'ratio': 0.9024,
                                'rss_ratio': 0.8884,
                                'win': True},
                'single_cmp': {'k_wall_s': 1.035,
                               'r_wall_s': 0.9165,
                               'k_rss_mb': 271.2,
                               'r_rss_mb': 263.3,
                               'ratio': 1.1293,
                               'rss_ratio': 1.03,
                               'win': False},
                'nocheck_cmp': {'k_wall_s': 0.0292,
                                'r_wall_s': 0.0584,
                                'k_rss_mb': 104.0,
                                'r_rss_mb': 189.4,
                                'ratio': 0.5,
                                'rss_ratio': 0.5491,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2043,
                            'plain_wall_s': 0.2177,
                            'pgo_over_plain_wall': 0.9385,
                            'speedup_pct': 6.15,
                            'pgo_rss_mib': 346.2,
                            'plain_rss_mib': 342.0,
                            'pgo_over_plain_rss': 1.0122},
                'note': '357-360 errors (--fast, 358-360 default, 360 --singleThreaded). Wins default wall '
                        '(0.902x) & RSS (0.888x), beats Bun 1.5.0 (0.2717s vs 0.3261s), wins --noCheck '
                        '(0.500x, 0.549x RSS), and PGO vs plain (0.939x).'},
 't3-mobile': {'files': 3893,
               'lines': 878179,
               'tier': 't3',
               'fast': {'wall_s': 0.3734,
                        'min_wall_s': 0.3719,
                        'rss_mb': 480.5,
                        'parse_s': 0.051,
                        'bind_s': 0.026,
                        'check_s': 0.261,
                        'non_check_s': 0.112,
                        'types': 439567,
                        'instantiations': 962307,
                        'errors': 946,
                        'errors_runs': [946, 946, 946],
                        'minflt_med': 46910},
               'default': {'wall_s': 0.6947,
                           'min_wall_s': 0.6793,
                           'rss_mb': 431.1,
                           'parse_s': 0.053,
                           'bind_s': 0.027,
                           'check_s': 0.587,
                           'types': 441103,
                           'instantiations': 927027,
                           'errors': 946,
                           'errors_runs': [946, 946, 946],
                           'minflt_med': 124296},
               'single': {'wall_s': 1.3682,
                          'min_wall_s': 1.3657,
                          'rss_mb': 425.0,
                          'parse_s': 0.186,
                          'bind_s': 0.104,
                          'check_s': 1.053,
                          'types': 512457,
                          'instantiations': 857175,
                          'errors': 946,
                          'errors_runs': [946, 946, 946],
                          'minflt_med': 28742},
               'rattle_fast': {'wall_s': 0.3356,
                               'min_wall_s': 0.3335,
                               'rss_mb': 523.1,
                               'check_s': 0.239,
                               'types': 534262,
                               'instantiations': 3269824,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.6243, 'rss_mb': 404.9, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.6947,
                               'r_wall_s': 0.8005,
                               'k_rss_mb': 431.1,
                               'r_rss_mb': 726.6,
                               'ratio': 0.8678,
                               'rss_ratio': 0.5933,
                               'win': True},
               'single_cmp': {'k_wall_s': 1.3682,
                              'r_wall_s': 1.3396,
                              'k_rss_mb': 425.0,
                              'r_rss_mb': 448.5,
                              'ratio': 1.0213,
                              'rss_ratio': 0.9476,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0537,
                               'r_wall_s': 0.101,
                               'k_rss_mb': 118.6,
                               'r_rss_mb': 287.8,
                               'ratio': 0.5317,
                               'rss_ratio': 0.4121,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.3698,
                           'plain_wall_s': 0.4084,
                           'pgo_over_plain_wall': 0.9055,
                           'speedup_pct': 9.45,
                           'pgo_rss_mib': 486.7,
                           'plain_rss_mib': 483.6,
                           'pgo_over_plain_rss': 1.0063},
               'note': '946 errors across all 3 modes. --fast improved -2.9% vs v0.7.8-preview.1 (0.3734s). '
                       'Wins default wall (0.868x) & RSS (0.585x), --fast RSS (0.919x), --singleThreaded RSS '
                       '(0.948x), --noCheck (0.532x, 0.412x RSS), & PGO vs plain (0.905x, +9.4%).'},
 't3-web': {'files': 5396,
            'lines': 1234716,
            'tier': 'large',
            'fast': {'wall_s': 0.7032,
                     'min_wall_s': 0.7031,
                     'rss_mb': 718.1,
                     'parse_s': 0.073,
                     'bind_s': 0.038,
                     'check_s': 0.547,
                     'non_check_s': 0.156,
                     'types': 678927,
                     'instantiations': 1081180,
                     'errors': 1767,
                     'errors_runs': [1767, 1769, 1767],
                     'minflt_med': 43117},
            'default': {'wall_s': 1.358,
                        'min_wall_s': 1.2568,
                        'rss_mb': 718.3,
                        'parse_s': 0.071,
                        'bind_s': 0.036,
                        'check_s': 1.123,
                        'types': 699407,
                        'instantiations': 1057998,
                        'errors': 1767,
                        'errors_runs': [1767, 1767, 1770],
                        'minflt_med': 39268},
            'single': {'wall_s': 2.3688,
                       'min_wall_s': 2.3577,
                       'rss_mb': 627.6,
                       'parse_s': 0.265,
                       'bind_s': 0.153,
                       'check_s': 1.953,
                       'types': 754579,
                       'instantiations': 1034301,
                       'errors': 1770,
                       'errors_runs': [1770, 1770, 1770],
                       'minflt_med': 44620},
            'rattle_fast': {'wall_s': 0.5278,
                            'min_wall_s': 0.5264,
                            'rss_mb': 759.4,
                            'check_s': 0.397,
                            'types': 744078,
                            'instantiations': 4357074,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 0.9001, 'rss_mb': 586.7, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.358,
                            'r_wall_s': 1.0318,
                            'k_rss_mb': 718.3,
                            'r_rss_mb': 986.6,
                            'ratio': 1.3161,
                            'rss_ratio': 0.7281,
                            'win': False},
            'single_cmp': {'k_wall_s': 2.3688,
                           'r_wall_s': 2.1608,
                           'k_rss_mb': 627.6,
                           'r_rss_mb': 652.9,
                           'ratio': 1.0963,
                           'rss_ratio': 0.9612,
                           'win': False},
            'nocheck_cmp': {'k_wall_s': 0.0656,
                            'r_wall_s': 0.1455,
                            'k_rss_mb': 142.7,
                            'r_rss_mb': 420.3,
                            'ratio': 0.4509,
                            'rss_ratio': 0.3395,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 0.7102,
                        'plain_wall_s': 0.7433,
                        'pgo_over_plain_wall': 0.9554,
                        'speedup_pct': 4.46,
                        'pgo_rss_mib': 720.5,
                        'plain_rss_mib': 719.3,
                        'pgo_over_plain_rss': 1.0017},
            'note': '1,767-1,769 errors (--fast, 1,770 --singleThreaded). --fast improved -9.3% vs '
                    'v0.7.8-preview.1 (0.7032s). Wins default RSS (0.728x), --fast RSS (0.946x), '
                    '--singleThreaded RSS (0.961x), --noCheck (0.451x, 0.340x RSS), & PGO vs plain '
                    '(0.955x).'},
 't3-server': {'files': 3107,
               'lines': 1458241,
               'tier': 'large',
               'fast': {'wall_s': 1.679,
                        'min_wall_s': 1.5617,
                        'rss_mb': 1094.4,
                        'parse_s': 0.086,
                        'bind_s': 0.054,
                        'check_s': 1.555,
                        'non_check_s': 0.124,
                        'types': 1840655,
                        'instantiations': 3181605,
                        'errors': 1456,
                        'errors_runs': [1457, 1456, 1451],
                        'minflt_med': 81533},
               'default': {'wall_s': 2.5347,
                           'min_wall_s': 2.2935,
                           'rss_mb': 1089.7,
                           'parse_s': 0.089,
                           'bind_s': 0.054,
                           'check_s': 2.044,
                           'types': 1803535,
                           'instantiations': 2998615,
                           'errors': 1457,
                           'errors_runs': [1457, 1457, 1457],
                           'minflt_med': 71278},
               'single': {'wall_s': 7.1053,
                          'min_wall_s': 7.0708,
                          'rss_mb': 1129.0,
                          'parse_s': 0.288,
                          'bind_s': 0.17,
                          'check_s': 6.6,
                          'types': 2530204,
                          'instantiations': 3248707,
                          'errors': 1459,
                          'errors_runs': [1459, 1459, 1459],
                          'minflt_med': 114115},
               'rattle_fast': {'wall_s': 0.8916,
                               'min_wall_s': 0.8677,
                               'rss_mb': 1134.8,
                               'check_s': 0.713,
                               'types': 1417970,
                               'instantiations': 10145729,
                               'errs': 1},
               'bun_default': {'rc': 1, 'wall_s': 1.3741, 'rss_mb': 807.7, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 2.5347,
                               'r_wall_s': 1.95,
                               'k_rss_mb': 1089.7,
                               'r_rss_mb': 1410.8,
                               'ratio': 1.2998,
                               'rss_ratio': 0.7724,
                               'win': False},
               'single_cmp': {'k_wall_s': 7.1053,
                              'r_wall_s': 3.5302,
                              'k_rss_mb': 1129.0,
                              'r_rss_mb': 953.6,
                              'ratio': 2.0127,
                              'rss_ratio': 1.1839,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0789,
                               'r_wall_s': 0.1563,
                               'k_rss_mb': 165.0,
                               'r_rss_mb': 475.4,
                               'ratio': 0.5048,
                               'rss_ratio': 0.3471,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 1.6461,
                           'plain_wall_s': 1.8724,
                           'pgo_over_plain_wall': 0.8791,
                           'speedup_pct': 12.09,
                           'pgo_rss_mib': 1091.1,
                           'plain_rss_mib': 1092.9,
                           'pgo_over_plain_rss': 0.9984},
               'note': 'Down to 1,451-1,457 errors (--fast, -18 vs v0.7.8-preview.1; 1,459 '
                       '--singleThreaded). Wins default RSS (0.772x), --fast RSS (0.964x), --noCheck '
                       '(0.505x, 0.347x RSS), & PGO vs plain (0.879x, +12.1%). ASan clean; --fast gap '
                       '(1.883x) tracked.'},
 'sentry': {'files': 12957,
            'lines': 2113224,
            'tier': 'large',
            'fast': {'wall_s': 1.1545,
                     'min_wall_s': 1.1544,
                     'rss_mb': 1210.1,
                     'parse_s': 0.143,
                     'bind_s': 0.083,
                     'check_s': 0.777,
                     'non_check_s': 0.378,
                     'types': 1132815,
                     'instantiations': 1161441,
                     'errors': 6725,
                     'errors_runs': [6725, 6723, 6727],
                     'minflt_med': 62427},
            'default': {'wall_s': 1.5058,
                        'min_wall_s': 1.5057,
                        'rss_mb': 1194.9,
                        'parse_s': 0.148,
                        'bind_s': 0.087,
                        'check_s': 1.184,
                        'types': 1109263,
                        'instantiations': 1074681,
                        'errors': 6724,
                        'errors_runs': [6723, 6743, 6724],
                        'minflt_med': 55990},
            'single': {'wall_s': 4.9339,
                       'min_wall_s': 4.9253,
                       'rss_mb': 1218.1,
                       'parse_s': 0.538,
                       'bind_s': 0.342,
                       'check_s': 3.912,
                       'types': 1266965,
                       'instantiations': 1202812,
                       'errors': 6769,
                       'errors_runs': [6769, 6769, 6769],
                       'minflt_med': 79010},
            'rattle_fast': {'wall_s': 1.3535,
                            'min_wall_s': 1.3395,
                            'rss_mb': 1609.1,
                            'check_s': 1.003,
                            'types': 1906668,
                            'instantiations': 5887449,
                            'errs': 1},
            'bun_default': {'rc': 1, 'wall_s': 4.3937, 'rss_mb': 1120.8, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.5058,
                            'r_wall_s': 2.3353,
                            'k_rss_mb': 1194.9,
                            'r_rss_mb': 1703.4,
                            'ratio': 0.6448,
                            'rss_ratio': 0.7015,
                            'win': True},
            'single_cmp': {'k_wall_s': 4.9339,
                           'r_wall_s': 5.9054,
                           'k_rss_mb': 1218.1,
                           'r_rss_mb': 1371.0,
                           'ratio': 0.8355,
                           'rss_ratio': 0.8885,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.1432,
                            'r_wall_s': 0.2621,
                            'k_rss_mb': 249.5,
                            'r_rss_mb': 735.9,
                            'ratio': 0.5464,
                            'rss_ratio': 0.339,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.1726,
                        'plain_wall_s': 1.2157,
                        'pgo_over_plain_wall': 0.9646,
                        'speedup_pct': 3.54,
                        'pgo_rss_mib': 1203.7,
                        'plain_rss_mib': 1208.3,
                        'pgo_over_plain_rss': 0.9962},
            'note': 'Wins all 3 modes: --fast (1.1545s vs 1.3535s, 0.853x, 0.752x RSS), default (1.5058s vs '
                    '2.3353s, 0.645x, 1.55x faster than ts-rattle, 2.92x faster than Bun 1.5.0 4.3937s, '
                    '0.701x RSS), and --singleThreaded (4.9339s vs 5.9054s, 0.836x, 0.888x RSS). --noCheck '
                    '0.546x (0.339x RSS); 6,723-6,727 errors (-48 vs v0.7.8-preview.1).'},
 'vscode': {'files': 11014,
            'lines': 3753164,
            'tier': 'large',
            'fast': {'wall_s': 2.0642,
                     'min_wall_s': 1.879,
                     'rss_mb': 1756.9,
                     'parse_s': 0.264,
                     'bind_s': 0.163,
                     'check_s': 1.35,
                     'non_check_s': 0.714,
                     'types': 2094095,
                     'instantiations': 1549900,
                     'errors': 8210,
                     'errors_runs': [8206, 8210, 8216],
                     'minflt_med': 254979},
            'default': {'wall_s': 3.0514,
                        'min_wall_s': 3.0061,
                        'rss_mb': 1760.1,
                        'parse_s': 0.272,
                        'bind_s': 0.171,
                        'check_s': 2.353,
                        'types': 2076943,
                        'instantiations': 1491026,
                        'errors': 8221,
                        'errors_runs': [8221, 8222, 8212],
                        'minflt_med': 254409},
            'single': {'wall_s': 10.1916,
                       'min_wall_s': 10.0769,
                       'rss_mb': 2005.6,
                       'parse_s': 1.036,
                       'bind_s': 0.679,
                       'check_s': 8.171,
                       'types': 2207402,
                       'instantiations': 1464603,
                       'errors': 8206,
                       'errors_runs': [8206, 8206, 8206],
                       'minflt_med': 270900},
            'rattle_fast': {'wall_s': 2.0887,
                            'min_wall_s': 2.0799,
                            'rss_mb': 2471.2,
                            'check_s': 1.45,
                            'types': 2881562,
                            'instantiations': 3666119,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 2.8458, 'rss_mb': 1289.7, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 3.0514,
                            'r_wall_s': 2.955,
                            'k_rss_mb': 1760.1,
                            'r_rss_mb': 2453.2,
                            'ratio': 1.0326,
                            'rss_ratio': 0.7175,
                            'win': False},
            'single_cmp': {'k_wall_s': 10.1916,
                           'r_wall_s': 9.2322,
                           'k_rss_mb': 2005.6,
                           'r_rss_mb': 2206.0,
                           'ratio': 1.1039,
                           'rss_ratio': 0.9092,
                           'win': False},
            'nocheck_cmp': {'k_wall_s': 0.1994,
                            'r_wall_s': 0.4759,
                            'k_rss_mb': 280.7,
                            'r_rss_mb': 1440.3,
                            'ratio': 0.419,
                            'rss_ratio': 0.1949,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.9616,
                        'plain_wall_s': 2.1088,
                        'pgo_over_plain_wall': 0.9302,
                        'speedup_pct': 6.98,
                        'pgo_rss_mib': 1773.3,
                        'plain_rss_mib': 1773.6,
                        'pgo_over_plain_rss': 0.9998},
            'note': 'Largest repo (3.75M lines). Wins --fast wall (2.0642s vs 2.0887s, 0.988x; r2 1.8790s, '
                    'PGO-vs-plain 1.9616s), RSS (1,756.9 vs 2,471.2 MiB, 0.711x), & Check (1.350s vs '
                    '1.450s), default RSS (0.717x), --singleThreaded RSS (0.909x), & --noCheck (0.419x, '
                    '0.195x RSS). 8,206-8,216 errors.'}}

# Historical same-host reference baselines (not re-run at 927801d)
COMPETITORS_REFERENCE = {
    "trpc-server": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.12, "gc_mb": 218.6, "check_s": 0.037, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.15, "gc_mb": 220.3, "check_s": 0.062, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.25, "gc_mb": 121.9, "check_s": 0.103, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 0.33, "gc_mb": 193.6, "check_s": 0.140, "timeout": False},
    },
    "t3-shared": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.24, "gc_mb": 327.6, "check_s": 0.152, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.43, "gc_mb": 493.6, "check_s": 0.337, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.75, "gc_mb": 313.8, "check_s": 0.535, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.11, "gc_mb": 638.4, "check_s": 0.789, "timeout": False},
    },
    "typeorm": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.32, "gc_mb": 352.5, "check_s": 0.153, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.49, "gc_mb": 524.3, "check_s": 0.277, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.84, "gc_mb": 296.6, "check_s": 0.426, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.04, "gc_mb": 484.4, "check_s": 0.498, "timeout": False},
    },
    "t3-client-runtime": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.49, "gc_mb": 482.8, "check_s": 0.400, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.87, "gc_mb": 929.7, "check_s": 0.748, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 1.48, "gc_mb": 617.7, "check_s": 1.121, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 2.26, "gc_mb": 1251.9, "check_s": 1.746, "timeout": False},
    },
    "excalidraw": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.38, "gc_mb": 471.7, "check_s": 0.280, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.88, "gc_mb": 618.4, "check_s": 0.746, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 1.14, "gc_mb": 498.3, "check_s": 0.800, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.43, "gc_mb": 779.9, "check_s": 1.041, "timeout": False},
    },
    "playwright": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.33, "gc_mb": 450.0, "check_s": 0.218, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.59, "gc_mb": 706.7, "check_s": 0.432, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.96, "gc_mb": 495.2, "check_s": 0.616, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.38, "gc_mb": 841.9, "check_s": 0.916, "timeout": False},
    },
    "t3-mobile": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.82, "gc_mb": 730.8, "check_s": 0.652, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 1.40, "gc_mb": 1522.4, "check_s": 1.136, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 2.36, "gc_mb": 1034.9, "check_s": 1.760, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 3.48, "gc_mb": 1937.7, "check_s": 2.590, "timeout": False},
    },
    "t3-web": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 1.18, "gc_mb": 946.4, "check_s": 0.942, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 2.25, "gc_mb": 2024.5, "check_s": 1.707, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 3.49, "gc_mb": 1414.9, "check_s": 2.557, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 5.21, "gc_mb": 2656.3, "check_s": 3.801, "timeout": False},
    },
    "t3-server": {
        "tsrs-7.1.0": {"rc": 2, "wall_s": 2.41, "gc_mb": 1327.3, "check_s": 2.162, "timeout": False},
        "ts-rust-0.8.0": {"rc": 2, "wall_s": 4.00, "gc_mb": 3613.3, "check_s": 3.538, "timeout": False},
        "tsc-7.1.2": {"rc": 2, "wall_s": 8.19, "gc_mb": 2197.8, "check_s": 6.911, "timeout": False},
        "tsgo": {"rc": -9, "wall_s": 22.14, "gc_mb": None, "check_s": None, "timeout": True},
    },
    "sentry": {
        "tsrs-7.1.0": {"rc": 2, "wall_s": 3.00, "gc_mb": 1577.2, "check_s": 2.646, "timeout": False},
        "ts-rust-0.8.0": {"rc": 2, "wall_s": 6.38, "gc_mb": 3706.2, "check_s": 5.463, "timeout": False},
        "tsc-7.1.2": {"rc": 2, "wall_s": 8.69, "gc_mb": 2543.3, "check_s": 6.825, "timeout": False},
        "tsgo": {"rc": -9, "wall_s": 22.15, "gc_mb": None, "check_s": None, "timeout": True},
    },
    "vscode": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 3.17, "gc_mb": 1971.4, "check_s": 2.558, "timeout": False},
        "ts-rust-0.8.0": {"rc": -9, "wall_s": 22.14, "gc_mb": None, "check_s": None, "timeout": True},
        "tsc-7.1.2": {"rc": 0, "wall_s": 20.43, "gc_mb": 3945.1, "check_s": 12.524, "timeout": False},
        "tsgo": {"rc": -9, "wall_s": 22.13, "gc_mb": None, "check_s": None, "timeout": True},
    },
}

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
    "oracle_same": 484,
    "oracle_total": 500,
    "oracle_pct": 96.8,
    "oracle_semantic_same": 488,
    "oracle_different": 16,
    "oracle_crash": 0,
    "oracle_timeouts": 0,
    "asan_hits": 0,
    "asan_checks": 5,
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
        "area": "t3-server parallel & single-threaded wall-time gap",
        "evidence": "t3-server trails ts-rattle at 1.883x (--fast, 1.6790s vs 0.8916s) and 2.013x (--singleThreaded, 7.1053s vs 3.5302s). CPU sampling profiles point to instantiate_type_slow (1.81% --fast, 3.13% --singleThreaded), infer_from_signature (1.63%), FlatSlab_checker__PropertyInfo__alloc_slice_raw (1.62%, 3.93% on sentry), union_cmp_struct_slow_counted (1.56%), get_union_type_uncached_heap (1.51%), and RelationCache__local_get_and_promote_slow (1.52% --singleThreaded).",
        "target": "t3-server, excalidraw (1.694x), t3-web (1.332x)"
    },
    {
        "area": "Bounded diagnostic window ring & L1i footprint delivered",
        "evidence": "checker__fast_worker_loop shrank from 135,408 B to 4,859 B (-96.4%, smaller than plain ThinLTO's 4,911 B), dropping out of top-10 .text. Replacing the global 256 MiB diagnostic cache with a bounded 4x8 KiB pread64 ring kept vscode Peak RSS flat (1,756.9 MiB --fast, 1,760.1 MiB default), and deferred lazy-shell signature caching cut shared cache entries by 98.6% on excalidraw.",
        "target": "sentry (+30.6 MiB RSS with +35.6K more types) and t3-server (+17.0 MiB with +40.7K more types)"
    },
    {
        "area": "Remaining oracle-500 diffs & real-world diagnostics",
        "evidence": "oracle-500 reached 484/500 exact (96.8%, +6 vs v0.7.8-preview.1, +36 vs prior 448/500) and 488/500 semantic (97.6%, 0 crashes, 0 timeouts, 0 regressions). Real-world errors dropped on sentry (6,773-6,793 -> 6,723-6,727, ST -52), t3-server (1,475 -> 1,451-1,457, ST -19), vscode (8,209-8,222 -> 8,206-8,216, ST -10), excalidraw (560-561 -> 559), t3-web (1,770-1,774 -> 1,767-1,769), t3-mobile (947 -> 946), and zod (1,524 -> 1,464, -60).",
        "target": "12 semantic corner-case diffs, strict checking, excalidraw/t3code/typeorm/sentry/vscode"
    },
    {
        "area": "Shared-host load contention, parallel variance & syscalls",
        "evidence": "Audit ran under elevated shared-host background load (3.98 -> 2.14 in the main batch, spiking to 7.07, clean reruns 2.92 -> 5.63); geomean shifts vs v0.7.8-preview.1 reflect host contention (confirmed by PGO vs plain holding 11/11 at 0.934x). Minor parallel error variance remains on playwright (357-360), t3-web (1,767-1,769), t3-server (1,451-1,457), sentry (6,723-6,727), and vscode (8,206-8,216). OS syscalls dropped across all 4 multi-threaded targets (e.g., sentry 5.66% -> 4.97%, vscode 3.95% -> 3.68%) and FastSharedPairCache__insert_or_get_slow fell 3.83% -> 3.13% on excalidraw.",
        "target": "quiet-host rerun for default/ST geomeans, parallel determinism, directory/file I/O"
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
    o = audit["oracle_500"]
    asan = audit["asan"]["checks"]
    verif = {
        "oracle_same": o["same"],
        "oracle_total": o["max_cases"],
        "oracle_pct": o["pass_pct"],
        "oracle_semantic_same": o.get("semantic_same"),
        "oracle_different": o["different"],
        "oracle_crash": o["crashes"],
        "oracle_timeouts": o["timeouts"],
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


def build_payload(audit_path: Path | None, baselines_path: Path | None) -> dict:
    full_suite = load_full_suite_results(ROOT / "bench" / "results")
    if full_suite is not None:
        return full_suite

    if audit_path and audit_path.is_file():
        audit = json.loads(audit_path.read_text())
        snapshot, verification, commit, snap_date, v_version = snapshot_from_audit(audit)
    else:
        snapshot = CURRENT_SNAPSHOT
        verification = VERIFICATION_METRICS
        commit = "927801d"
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
        "schema_version": 6,
        "snapshot_status": "verified_snapshot",
        "snapshot_label": "v0.7.9-preview.1 · Verified 11-Repo Snapshot (PGO + ThinLTO, -gc none + jemalloc)",
        "snapshot": f"main @ {commit}",
        "snapshot_date": snap_date,
        "commit": commit,
        "v_version": v_version,
        "methodology_note": (
            f"Verified benchmark snapshot at main @ {commit} (v0.7.9-preview.1, {snap_date}, {v_version}, clang 23.1.7, "
            "profile-guided optimization trained on a separate 7-repo corpus + Clang ThinLTO, -no-bounds-checking -gc none -ljemalloc, "
            "narenas:8, dirty_decay_ms:250). All 11 repositories across --fast, default, --singleThreaded, and --fast --noCheck ran with "
            "1 warmup + 3 counterbalanced rounds via os.wait4 on a Linux x86_64 AMD Ryzen 9 5900X host under elevated shared-host background load "
            "(3.98 -> 2.14 main batch, spiking to 7.07, clean reruns 2.92 -> 5.63; vscode --fast 2.0642s median, r2 1.8790s, PGO-vs-plain 1.9616s) "
            "against live ts-rattle (7.2.0-dev.20261208.1) and Bun 1.5.0 (default mode). Historical tsc 7.1.2, tsgo, tsrs 7.1.0, and ts-rust 0.8.0 figures are shown for reference only."
        ),
        "summary": {
            "fast_wins_vs_rattle": sum(1 for r in fast_wall_ratios if r <= 1.0),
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
            "tag": "v0.7.9-preview.1",
            "url": "https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.9-preview.1",
            "asset": "kestrel-v0.7.9-preview.1-linux-x86_64.tar.gz",
            "asset_url": "https://github.com/ulises-jeremias/kestrel/releases/download/v0.7.9-preview.1/kestrel-v0.7.9-preview.1-linux-x86_64.tar.gz",
            "binary_bytes": 7421728,
            "binary_sha256": "4d3d1dc5e5e5cd485d17175b992bbf8473cc577559fe1df5fd1633ab08715ca9",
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
