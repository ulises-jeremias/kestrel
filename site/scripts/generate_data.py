#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads live benchmark JSON via --audit <path> when supplied, or full suite
results from bench/results/**/result.json when schema-compatible. Otherwise
emits the verified main @ 013a438 (2026-12-30, v0.7.8-preview.1) benchmark snapshot compiled with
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

PROJECT_NOTES = {'trpc-server': '0 errors across all 3 modes (matching ts-rattle and Bun 1.5.0). Wins --fast (0.941x, '
                '-6.6%), default (0.986x), --singleThreaded (0.933x, -7.7%), beats Bun 1.5.0 (0.0711s vs '
                '0.1304s), and wins --noCheck (0.446x, 0.636x RSS).',
 't3-shared': 'Down to 9 errors (from 102 at fa825af). Wins default wall (0.774x) & RSS (0.883x), beats Bun '
              '1.5.0 (0.1552s vs 0.2000s), wins --singleThreaded RSS (0.979x) & --noCheck (0.407x, 0.591x '
              'RSS).',
 'typeorm': 'Down to 211 errors (--fast/default, -8 vs v0.7.7-preview.1; 218 --singleThreaded). --fast -9.2% '
            '(0.2063s) and --singleThreaded -9.9% (1.016x); wins --noCheck (0.421x, 0.521x RSS) and PGO vs '
            'plain (0.947x).',
 't3-client-runtime': 'Down to 628 errors (from 1,091). Wins default wall (0.706x) & RSS (0.647x), beats Bun '
                      '1.5.0 (0.3036s vs 0.4780s), wins --fast RSS (0.965x), --singleThreaded RSS (0.949x), '
                      '& --noCheck (0.386x, 0.502x RSS).',
 'excalidraw': '560-561 errors (--fast, 575 --singleThreaded). --singleThreaded -11.7% (0.7640s, 1.014x). '
               'Wins default RSS (0.941x), --noCheck (0.438x, 0.478x RSS), and PGO vs plain (0.915x, +8.5%). '
               'ASan clean; --fast gap (1.491x) tracked.',
 'playwright': '358-362 errors (--fast/default, 360 --singleThreaded). Wins default wall (0.851x) & RSS '
               '(0.898x), beats Bun 1.5.0 (0.2482s vs 0.3083s), wins --fast Check (0.126s vs 0.131s), '
               '--singleThreaded wall (0.930x, -15.3%), & --noCheck (0.449x, 0.548x RSS).',
 't3-mobile': 'Down to 947 errors across all 3 modes (from 1,164). --singleThreaded -22.0% (1.3591s, '
              '1.003x). Wins default wall (0.777x) & RSS (0.623x), --fast RSS (0.919x), --singleThreaded RSS '
              '(0.938x), & --noCheck (0.454x, 0.417x RSS).',
 't3-web': '1,770-1,774 errors (1,771 --singleThreaded). Clean --fast rerun 0.7754s (-6.1%, 1.389x). Wins '
           'default RSS (0.728x), --fast RSS (0.966x), --singleThreaded RSS (0.965x), --noCheck (0.412x, '
           '0.344x RSS), & PGO vs plain (0.917x).',
 't3-server': 'Down to 1,475 errors (--fast, from 3,854). --fast -8.8% (1.5769s). Wins default RSS (0.766x), '
              '--fast RSS (0.967x), & --noCheck (0.431x, 0.354x RSS). ASan clean; --fast gap (1.887x) '
              'tracked.',
 'sentry': 'Wins --fast wall (1.1656s vs 1.4049s, 0.830x, -11.5%) & RSS (0.736x), default wall (0.673x, '
           '1.49x faster) & RSS (0.698x), --singleThreaded wall (0.839x) & RSS (0.879x), beats Bun 1.5.0 '
           '(1.6003s vs 4.5434s), & wins --noCheck (0.456x, 0.337x RSS). 6,773-6,793 errors (--fast).',
 'vscode': 'Largest repo (3.75M lines). Wins default wall (3.0335s vs 3.0842s, 0.984x) & RSS (0.725x), '
           '--fast RSS (1,752.8 vs 2,480.3 MiB, 0.707x) & Check (1.453s vs 1.698s), --singleThreaded RSS '
           '(0.904x), & --noCheck (0.379x, 0.193x RSS). Clean --fast rerun median 2.4516s (r3 1.9033s, '
           'PGO-vs-plain 1.9649s). 8,209-8,222 errors.'}

# Verified snapshot at main @ 013a438 (2026-12-30, v0.7.8-preview.1, V 0.5.3 f6e6698, clang 23.1.7)
# 11 repos x 3 modes + --fast --noCheck + PGO vs plain ThinLTO (1 warmup + 3 counterbalanced rounds, os.wait4)
CURRENT_SNAPSHOT = {'trpc-server': {'files': 944,
                 'lines': 210271,
                 'tier': 'medium',
                 'fast': {'wall_s': 0.0665,
                          'min_wall_s': 0.0636,
                          'rss_mb': 161.0,
                          'parse_s': 0.013,
                          'bind_s': 0.005,
                          'check_s': 0.033,
                          'non_check_s': 0.034,
                          'types': 49295,
                          'instantiations': 84095,
                          'errors': 0,
                          'errors_runs': [0, 0, 0],
                          'minflt_med': 14355},
                 'default': {'wall_s': 0.0711,
                             'min_wall_s': 0.071,
                             'rss_mb': 139.5,
                             'parse_s': 0.017,
                             'bind_s': 0.006,
                             'check_s': 0.039,
                             'types': 47183,
                             'instantiations': 73481,
                             'errors': 0,
                             'errors_runs': [0, 0, 0],
                             'minflt_med': 11730},
                 'single': {'wall_s': 0.1557,
                            'min_wall_s': 0.1544,
                            'rss_mb': 111.8,
                            'parse_s': 0.04,
                            'bind_s': 0.02,
                            'check_s': 0.082,
                            'types': 63882,
                            'instantiations': 95641,
                            'errors': 0,
                            'errors_runs': [0, 0, 0],
                            'minflt_med': 5957},
                 'rattle_fast': {'wall_s': 0.0707,
                                 'min_wall_s': 0.0705,
                                 'rss_mb': 131.1,
                                 'check_s': 0.036,
                                 'types': 72932,
                                 'instantiations': 246034,
                                 'errs': 0},
                 'bun_default': {'rc': 0, 'wall_s': 0.1304, 'rss_mb': 115.4, 'errs': 0, 'timeout': False},
                 'default_cmp': {'k_wall_s': 0.0711,
                                 'r_wall_s': 0.0721,
                                 'k_rss_mb': 139.5,
                                 'r_rss_mb': 130.9,
                                 'ratio': 0.9861,
                                 'rss_ratio': 1.0657,
                                 'win': True},
                 'single_cmp': {'k_wall_s': 0.1557,
                                'r_wall_s': 0.1668,
                                'k_rss_mb': 111.8,
                                'r_rss_mb': 105.0,
                                'ratio': 0.9335,
                                'rss_ratio': 1.0648,
                                'win': True},
                 'nocheck_cmp': {'k_wall_s': 0.0175,
                                 'r_wall_s': 0.0392,
                                 'k_rss_mb': 66.6,
                                 'r_rss_mb': 104.7,
                                 'ratio': 0.4464,
                                 'rss_ratio': 0.6361,
                                 'win': True},
                 'pgo_cmp': {'pgo_wall_s': 0.0674,
                             'plain_wall_s': 0.0676,
                             'pgo_over_plain_wall': 0.997,
                             'speedup_pct': 0.3,
                             'pgo_rss_mib': 159.3,
                             'plain_rss_mib': 160.3,
                             'pgo_over_plain_rss': 0.9938},
                 'note': '0 errors across all 3 modes (matching ts-rattle and Bun 1.5.0). Wins --fast '
                         '(0.941x, -6.6%), default (0.986x), --singleThreaded (0.933x, -7.7%), beats Bun '
                         '1.5.0 (0.0711s vs 0.1304s), and wins --noCheck (0.446x, 0.636x RSS).'},
 't3-shared': {'files': 781,
               'lines': 432149,
               'tier': 't3',
               'fast': {'wall_s': 0.1333,
                        'min_wall_s': 0.1284,
                        'rss_mb': 245.3,
                        'parse_s': 0.016,
                        'bind_s': 0.007,
                        'check_s': 0.093,
                        'non_check_s': 0.04,
                        'types': 189775,
                        'instantiations': 555649,
                        'errors': 9,
                        'errors_runs': [9, 9, 9],
                        'minflt_med': 24350},
               'default': {'wall_s': 0.1552,
                           'min_wall_s': 0.1548,
                           'rss_mb': 219.7,
                           'parse_s': 0.017,
                           'bind_s': 0.008,
                           'check_s': 0.112,
                           'types': 188047,
                           'instantiations': 494839,
                           'errors': 9,
                           'errors_runs': [9, 9, 9],
                           'minflt_med': 21202},
               'single': {'wall_s': 0.4092,
                          'min_wall_s': 0.4082,
                          'rss_mb': 181.0,
                          'parse_s': 0.053,
                          'bind_s': 0.027,
                          'check_s': 0.315,
                          'types': 247766,
                          'instantiations': 539638,
                          'errors': 9,
                          'errors_runs': [9, 9, 9],
                          'minflt_med': 12280},
               'rattle_fast': {'wall_s': 0.1142,
                               'min_wall_s': 0.1054,
                               'rss_mb': 221.4,
                               'check_s': 0.07,
                               'types': 201506,
                               'instantiations': 839671,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.2, 'rss_mb': 179.6, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.1552,
                               'r_wall_s': 0.2006,
                               'k_rss_mb': 219.7,
                               'r_rss_mb': 248.8,
                               'ratio': 0.7737,
                               'rss_ratio': 0.883,
                               'win': True},
               'single_cmp': {'k_wall_s': 0.4092,
                              'r_wall_s': 0.3834,
                              'k_rss_mb': 181.0,
                              'r_rss_mb': 184.8,
                              'ratio': 1.0673,
                              'rss_ratio': 0.9794,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0179,
                               'r_wall_s': 0.044,
                               'k_rss_mb': 73.1,
                               'r_rss_mb': 123.8,
                               'ratio': 0.4068,
                               'rss_ratio': 0.5905,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.1333,
                           'plain_wall_s': 0.1339,
                           'pgo_over_plain_wall': 0.9955,
                           'speedup_pct': 0.45,
                           'pgo_rss_mib': 244.2,
                           'plain_rss_mib': 243.6,
                           'pgo_over_plain_rss': 1.0025},
               'note': 'Down to 9 errors (from 102 at fa825af). Wins default wall (0.774x) & RSS (0.883x), '
                       'beats Bun 1.5.0 (0.1552s vs 0.2000s), wins --singleThreaded RSS (0.979x) & --noCheck '
                       '(0.407x, 0.591x RSS).'},
 'typeorm': {'files': 3568,
             'lines': 386097,
             'tier': 'medium',
             'fast': {'wall_s': 0.2063,
                      'min_wall_s': 0.2003,
                      'rss_mb': 296.6,
                      'parse_s': 0.024,
                      'bind_s': 0.015,
                      'check_s': 0.132,
                      'non_check_s': 0.074,
                      'types': 233103,
                      'instantiations': 358641,
                      'errors': 211,
                      'errors_runs': [211, 211, 211],
                      'minflt_med': 30840},
             'default': {'wall_s': 0.2577,
                         'min_wall_s': 0.2534,
                         'rss_mb': 272.5,
                         'parse_s': 0.026,
                         'bind_s': 0.016,
                         'check_s': 0.178,
                         'types': 229007,
                         'instantiations': 343664,
                         'errors': 211,
                         'errors_runs': [211, 211, 211],
                         'minflt_med': 26042},
             'single': {'wall_s': 0.7136,
                        'min_wall_s': 0.7132,
                        'rss_mb': 231.9,
                        'parse_s': 0.094,
                        'bind_s': 0.066,
                        'check_s': 0.523,
                        'types': 234708,
                        'instantiations': 333349,
                        'errors': 218,
                        'errors_runs': [218, 218, 218],
                        'minflt_med': 14457},
             'rattle_fast': {'wall_s': 0.1858,
                             'min_wall_s': 0.1814,
                             'rss_mb': 254.0,
                             'check_s': 0.118,
                             'types': 176059,
                             'instantiations': 314287,
                             'errs': 0},
             'bun_default': {'rc': 0, 'wall_s': 0.2439, 'rss_mb': 171.6, 'errs': 0, 'timeout': False},
             'default_cmp': {'k_wall_s': 0.2577,
                             'r_wall_s': 0.227,
                             'k_rss_mb': 272.5,
                             'r_rss_mb': 259.0,
                             'ratio': 1.1352,
                             'rss_ratio': 1.0521,
                             'win': False},
             'single_cmp': {'k_wall_s': 0.7136,
                            'r_wall_s': 0.7022,
                            'k_rss_mb': 231.9,
                            'r_rss_mb': 217.0,
                            'ratio': 1.0162,
                            'rss_ratio': 1.0687,
                            'win': False},
             'nocheck_cmp': {'k_wall_s': 0.0403,
                             'r_wall_s': 0.0958,
                             'k_rss_mb': 94.0,
                             'r_rss_mb': 180.5,
                             'ratio': 0.4207,
                             'rss_ratio': 0.5208,
                             'win': True},
             'pgo_cmp': {'pgo_wall_s': 0.1973,
                         'plain_wall_s': 0.2084,
                         'pgo_over_plain_wall': 0.9467,
                         'speedup_pct': 5.33,
                         'pgo_rss_mib': 296.0,
                         'plain_rss_mib': 291.6,
                         'pgo_over_plain_rss': 1.0151},
             'note': 'Down to 211 errors (--fast/default, -8 vs v0.7.7-preview.1; 218 --singleThreaded). '
                     '--fast -9.2% (0.2063s) and --singleThreaded -9.9% (1.016x); wins --noCheck (0.421x, '
                     '0.521x RSS) and PGO vs plain (0.947x).'},
 't3-client-runtime': {'files': 1398,
                       'lines': 480224,
                       'tier': 't3',
                       'fast': {'wall_s': 0.2371,
                                'min_wall_s': 0.2362,
                                'rss_mb': 300.3,
                                'parse_s': 0.02,
                                'bind_s': 0.009,
                                'check_s': 0.183,
                                'non_check_s': 0.054,
                                'types': 317199,
                                'instantiations': 702733,
                                'errors': 628,
                                'errors_runs': [628, 628, 628],
                                'minflt_med': 33755},
                       'default': {'wall_s': 0.3036,
                                   'min_wall_s': 0.3019,
                                   'rss_mb': 285.1,
                                   'parse_s': 0.021,
                                   'bind_s': 0.01,
                                   'check_s': 0.248,
                                   'types': 310287,
                                   'instantiations': 649954,
                                   'errors': 628,
                                   'errors_runs': [628, 628, 628],
                                   'minflt_med': 29601},
                       'single': {'wall_s': 0.886,
                                  'min_wall_s': 0.8835,
                                  'rss_mb': 249.3,
                                  'parse_s': 0.074,
                                  'bind_s': 0.039,
                                  'check_s': 0.757,
                                  'types': 399092,
                                  'instantiations': 685243,
                                  'errors': 628,
                                  'errors_runs': [628, 628, 628],
                                  'minflt_med': 19657},
                       'rattle_fast': {'wall_s': 0.2102,
                                       'min_wall_s': 0.2089,
                                       'rss_mb': 311.3,
                                       'check_s': 0.155,
                                       'types': 325981,
                                       'instantiations': 2878166,
                                       'errs': 0},
                       'bun_default': {'rc': 0,
                                       'wall_s': 0.478,
                                       'rss_mb': 241.4,
                                       'errs': 0,
                                       'timeout': False},
                       'default_cmp': {'k_wall_s': 0.3036,
                                       'r_wall_s': 0.4302,
                                       'k_rss_mb': 285.1,
                                       'r_rss_mb': 440.9,
                                       'ratio': 0.7057,
                                       'rss_ratio': 0.6466,
                                       'win': True},
                       'single_cmp': {'k_wall_s': 0.886,
                                      'r_wall_s': 0.725,
                                      'k_rss_mb': 249.3,
                                      'r_rss_mb': 262.8,
                                      'ratio': 1.2221,
                                      'rss_ratio': 0.9486,
                                      'win': False},
                       'nocheck_cmp': {'k_wall_s': 0.0219,
                                       'r_wall_s': 0.0568,
                                       'k_rss_mb': 75.4,
                                       'r_rss_mb': 150.2,
                                       'ratio': 0.3856,
                                       'rss_ratio': 0.502,
                                       'win': True},
                       'pgo_cmp': {'pgo_wall_s': 0.2428,
                                   'plain_wall_s': 0.2625,
                                   'pgo_over_plain_wall': 0.925,
                                   'speedup_pct': 7.5,
                                   'pgo_rss_mib': 302.4,
                                   'plain_rss_mib': 302.2,
                                   'pgo_over_plain_rss': 1.0007},
                       'note': 'Down to 628 errors (from 1,091). Wins default wall (0.706x) & RSS (0.647x), '
                               'beats Bun 1.5.0 (0.3036s vs 0.4780s), wins --fast RSS (0.965x), '
                               '--singleThreaded RSS (0.949x), & --noCheck (0.386x, 0.502x RSS).'},
 'excalidraw': {'files': 1504,
                'lines': 449971,
                'tier': 'medium',
                'fast': {'wall_s': 0.2856,
                         'min_wall_s': 0.2852,
                         'rss_mb': 309.9,
                         'parse_s': 0.025,
                         'bind_s': 0.012,
                         'check_s': 0.219,
                         'non_check_s': 0.067,
                         'types': 151823,
                         'instantiations': 120403,
                         'errors': 561,
                         'errors_runs': [560, 561, 561],
                         'minflt_med': 28503},
                'default': {'wall_s': 0.4239,
                            'min_wall_s': 0.413,
                            'rss_mb': 300.3,
                            'parse_s': 0.026,
                            'bind_s': 0.014,
                            'check_s': 0.347,
                            'types': 152079,
                            'instantiations': 113085,
                            'errors': 560,
                            'errors_runs': [561, 559, 560],
                            'minflt_med': 24539},
                'single': {'wall_s': 0.764,
                           'min_wall_s': 0.7585,
                           'rss_mb': 254.6,
                           'parse_s': 0.089,
                           'bind_s': 0.052,
                           'check_s': 0.605,
                           'types': 236613,
                           'instantiations': 104956,
                           'errors': 575,
                           'errors_runs': [575, 575, 575],
                           'minflt_med': 12941},
                'rattle_fast': {'wall_s': 0.1915,
                                'min_wall_s': 0.1773,
                                'rss_mb': 287.5,
                                'check_s': 0.133,
                                'types': 210764,
                                'instantiations': 539033,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3549, 'rss_mb': 236.9, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.4239,
                                'r_wall_s': 0.3128,
                                'k_rss_mb': 300.3,
                                'r_rss_mb': 319.1,
                                'ratio': 1.3552,
                                'rss_ratio': 0.9411,
                                'win': False},
                'single_cmp': {'k_wall_s': 0.764,
                               'r_wall_s': 0.7534,
                               'k_rss_mb': 254.6,
                               'r_rss_mb': 240.9,
                               'ratio': 1.0141,
                               'rss_ratio': 1.0569,
                               'win': False},
                'nocheck_cmp': {'k_wall_s': 0.0249,
                                'r_wall_s': 0.0568,
                                'k_rss_mb': 78.5,
                                'r_rss_mb': 164.1,
                                'ratio': 0.4384,
                                'rss_ratio': 0.4784,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2726,
                            'plain_wall_s': 0.2979,
                            'pgo_over_plain_wall': 0.9151,
                            'speedup_pct': 8.49,
                            'pgo_rss_mib': 311.0,
                            'plain_rss_mib': 308.9,
                            'pgo_over_plain_rss': 1.0068},
                'note': '560-561 errors (--fast, 575 --singleThreaded). --singleThreaded -11.7% (0.7640s, '
                        '1.014x). Wins default RSS (0.941x), --noCheck (0.438x, 0.478x RSS), and PGO vs '
                        'plain (0.915x, +8.5%). ASan clean; --fast gap (1.491x) tracked.'},
 'playwright': {'files': 1527,
                'lines': 586655,
                'tier': 'medium',
                'fast': {'wall_s': 0.2018,
                         'min_wall_s': 0.1998,
                         'rss_mb': 344.7,
                         'parse_s': 0.029,
                         'bind_s': 0.015,
                         'check_s': 0.126,
                         'non_check_s': 0.076,
                         'types': 225039,
                         'instantiations': 271321,
                         'errors': 360,
                         'errors_runs': [360, 358, 362],
                         'minflt_med': 29974},
                'default': {'wall_s': 0.2482,
                            'min_wall_s': 0.2477,
                            'rss_mb': 321.5,
                            'parse_s': 0.031,
                            'bind_s': 0.017,
                            'check_s': 0.176,
                            'types': 222735,
                            'instantiations': 257387,
                            'errors': 360,
                            'errors_runs': [358, 360, 362],
                            'minflt_med': 27800},
                'single': {'wall_s': 0.6623,
                           'min_wall_s': 0.6496,
                           'rss_mb': 285.8,
                           'parse_s': 0.105,
                           'bind_s': 0.062,
                           'check_s': 0.472,
                           'types': 252699,
                           'instantiations': 263568,
                           'errors': 360,
                           'errors_runs': [360, 360, 360],
                           'minflt_med': 16826},
                'rattle_fast': {'wall_s': 0.1932,
                                'min_wall_s': 0.19,
                                'rss_mb': 325.6,
                                'check_s': 0.131,
                                'types': 351320,
                                'instantiations': 590402,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3083, 'rss_mb': 255.3, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.2482,
                                'r_wall_s': 0.2916,
                                'k_rss_mb': 321.5,
                                'r_rss_mb': 358.1,
                                'ratio': 0.8512,
                                'rss_ratio': 0.8978,
                                'win': True},
                'single_cmp': {'k_wall_s': 0.6623,
                               'r_wall_s': 0.7118,
                               'k_rss_mb': 285.8,
                               'r_rss_mb': 267.0,
                               'ratio': 0.9305,
                               'rss_ratio': 1.0704,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0314,
                                'r_wall_s': 0.07,
                                'k_rss_mb': 104.2,
                                'r_rss_mb': 190.0,
                                'ratio': 0.4486,
                                'rss_ratio': 0.5484,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2017,
                            'plain_wall_s': 0.2119,
                            'pgo_over_plain_wall': 0.9519,
                            'speedup_pct': 4.81,
                            'pgo_rss_mib': 343.1,
                            'plain_rss_mib': 341.7,
                            'pgo_over_plain_rss': 1.0041},
                'note': '358-362 errors (--fast/default, 360 --singleThreaded). Wins default wall (0.851x) & '
                        'RSS (0.898x), beats Bun 1.5.0 (0.2482s vs 0.3083s), wins --fast Check (0.126s vs '
                        '0.131s), --singleThreaded wall (0.930x, -15.3%), & --noCheck (0.449x, 0.548x RSS).'},
 't3-mobile': {'files': 3893,
               'lines': 878179,
               'tier': 't3',
               'fast': {'wall_s': 0.3846,
                        'min_wall_s': 0.3705,
                        'rss_mb': 483.2,
                        'parse_s': 0.053,
                        'bind_s': 0.027,
                        'check_s': 0.258,
                        'non_check_s': 0.127,
                        'types': 430351,
                        'instantiations': 1053952,
                        'errors': 947,
                        'errors_runs': [947, 947, 947],
                        'minflt_med': 48279},
               'default': {'wall_s': 0.5599,
                           'min_wall_s': 0.557,
                           'rss_mb': 463.6,
                           'parse_s': 0.051,
                           'bind_s': 0.026,
                           'check_s': 0.442,
                           'types': 428815,
                           'instantiations': 911248,
                           'errors': 947,
                           'errors_runs': [947, 947, 947],
                           'minflt_med': 40000},
               'single': {'wall_s': 1.3591,
                          'min_wall_s': 1.3583,
                          'rss_mb': 421.1,
                          'parse_s': 0.187,
                          'bind_s': 0.105,
                          'check_s': 1.032,
                          'types': 511682,
                          'instantiations': 840188,
                          'errors': 947,
                          'errors_runs': [947, 947, 947],
                          'minflt_med': 28480},
               'rattle_fast': {'wall_s': 0.3553,
                               'min_wall_s': 0.3551,
                               'rss_mb': 525.7,
                               'check_s': 0.236,
                               'types': 536411,
                               'instantiations': 3235564,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.5549, 'rss_mb': 406.8, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.5599,
                               'r_wall_s': 0.7204,
                               'k_rss_mb': 463.6,
                               'r_rss_mb': 744.7,
                               'ratio': 0.7772,
                               'rss_ratio': 0.6225,
                               'win': True},
               'single_cmp': {'k_wall_s': 1.3591,
                              'r_wall_s': 1.3553,
                              'k_rss_mb': 421.1,
                              'r_rss_mb': 448.8,
                              'ratio': 1.0028,
                              'rss_ratio': 0.9383,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0543,
                               'r_wall_s': 0.1195,
                               'k_rss_mb': 121.3,
                               'r_rss_mb': 290.6,
                               'ratio': 0.4544,
                               'rss_ratio': 0.4174,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.3721,
                           'plain_wall_s': 0.3995,
                           'pgo_over_plain_wall': 0.9314,
                           'speedup_pct': 6.86,
                           'pgo_rss_mib': 483.8,
                           'plain_rss_mib': 482.6,
                           'pgo_over_plain_rss': 1.0025},
               'note': 'Down to 947 errors across all 3 modes (from 1,164). --singleThreaded -22.0% '
                       '(1.3591s, 1.003x). Wins default wall (0.777x) & RSS (0.623x), --fast RSS (0.919x), '
                       '--singleThreaded RSS (0.938x), & --noCheck (0.454x, 0.417x RSS).'},
 't3-web': {'files': 5396,
            'lines': 1234716,
            'tier': 'large',
            'fast': {'wall_s': 0.7754,
                     'min_wall_s': 0.7666,
                     'rss_mb': 721.0,
                     'parse_s': 0.077,
                     'bind_s': 0.038,
                     'check_s': 0.602,
                     'non_check_s': 0.173,
                     'types': 652559,
                     'instantiations': 1029438,
                     'errors': 1772,
                     'errors_runs': [1774, 1770, 1772],
                     'minflt_med': 43439},
            'default': {'wall_s': 1.2929,
                        'min_wall_s': 1.285,
                        'rss_mb': 717.0,
                        'parse_s': 0.075,
                        'bind_s': 0.038,
                        'check_s': 1.12,
                        'types': 679951,
                        'instantiations': 997164,
                        'errors': 1771,
                        'errors_runs': [1770, 1771, 1774],
                        'minflt_med': 43566},
            'single': {'wall_s': 2.3715,
                       'min_wall_s': 2.3633,
                       'rss_mb': 629.7,
                       'parse_s': 0.271,
                       'bind_s': 0.153,
                       'check_s': 1.93,
                       'types': 753904,
                       'instantiations': 1031046,
                       'errors': 1771,
                       'errors_runs': [1771, 1771, 1771],
                       'minflt_med': 43807},
            'rattle_fast': {'wall_s': 0.5583,
                            'min_wall_s': 0.5466,
                            'rss_mb': 746.5,
                            'check_s': 0.396,
                            'types': 743007,
                            'instantiations': 4262178,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 0.9211, 'rss_mb': 588.7, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.2929,
                            'r_wall_s': 1.048,
                            'k_rss_mb': 717.0,
                            'r_rss_mb': 984.8,
                            'ratio': 1.2337,
                            'rss_ratio': 0.7281,
                            'win': False},
            'single_cmp': {'k_wall_s': 2.3715,
                           'r_wall_s': 2.1782,
                           'k_rss_mb': 629.7,
                           'r_rss_mb': 652.8,
                           'ratio': 1.0887,
                           'rss_ratio': 0.9646,
                           'win': False},
            'nocheck_cmp': {'k_wall_s': 0.07,
                            'r_wall_s': 0.1699,
                            'k_rss_mb': 144.8,
                            'r_rss_mb': 420.3,
                            'ratio': 0.412,
                            'rss_ratio': 0.3445,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 0.7717,
                        'plain_wall_s': 0.8416,
                        'pgo_over_plain_wall': 0.9169,
                        'speedup_pct': 8.31,
                        'pgo_rss_mib': 721.5,
                        'plain_rss_mib': 723.4,
                        'pgo_over_plain_rss': 0.9974},
            'note': '1,770-1,774 errors (1,771 --singleThreaded). Clean --fast rerun 0.7754s (-6.1%, '
                    '1.389x). Wins default RSS (0.728x), --fast RSS (0.966x), --singleThreaded RSS (0.965x), '
                    '--noCheck (0.412x, 0.344x RSS), & PGO vs plain (0.917x).'},
 't3-server': {'files': 3107,
               'lines': 1458241,
               'tier': 'large',
               'fast': {'wall_s': 1.5769,
                        'min_wall_s': 1.4757,
                        'rss_mb': 1077.4,
                        'parse_s': 0.087,
                        'bind_s': 0.051,
                        'check_s': 1.363,
                        'non_check_s': 0.214,
                        'types': 1799951,
                        'instantiations': 3067347,
                        'errors': 1475,
                        'errors_runs': [1475, 1475, 1475],
                        'minflt_med': 161164},
               'default': {'wall_s': 2.2654,
                           'min_wall_s': 2.2624,
                           'rss_mb': 1085.3,
                           'parse_s': 0.085,
                           'bind_s': 0.053,
                           'check_s': 2.048,
                           'types': 1783567,
                           'instantiations': 2957418,
                           'errors': 1476,
                           'errors_runs': [1476, 1476, 1476],
                           'minflt_med': 163492},
               'single': {'wall_s': 7.1861,
                          'min_wall_s': 7.1432,
                          'rss_mb': 1127.1,
                          'parse_s': 0.293,
                          'bind_s': 0.172,
                          'check_s': 6.623,
                          'types': 2526601,
                          'instantiations': 3333998,
                          'errors': 1478,
                          'errors_runs': [1478, 1478, 1478],
                          'minflt_med': 147792},
               'rattle_fast': {'wall_s': 0.8355,
                               'min_wall_s': 0.8354,
                               'rss_mb': 1113.9,
                               'check_s': 0.696,
                               'types': 1420614,
                               'instantiations': 10160384,
                               'errs': 1},
               'bun_default': {'rc': 1, 'wall_s': 1.4683, 'rss_mb': 799.0, 'errs': 1, 'timeout': False},
               'default_cmp': {'k_wall_s': 2.2654,
                               'r_wall_s': 1.9597,
                               'k_rss_mb': 1085.3,
                               'r_rss_mb': 1416.2,
                               'ratio': 1.156,
                               'rss_ratio': 0.7663,
                               'win': False},
               'single_cmp': {'k_wall_s': 7.1861,
                              'r_wall_s': 3.5711,
                              'k_rss_mb': 1127.1,
                              'r_rss_mb': 952.7,
                              'ratio': 2.0123,
                              'rss_ratio': 1.1831,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.078,
                               'r_wall_s': 0.1811,
                               'k_rss_mb': 169.2,
                               'r_rss_mb': 478.2,
                               'ratio': 0.4307,
                               'rss_ratio': 0.3538,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 1.6796,
                           'plain_wall_s': 1.7608,
                           'pgo_over_plain_wall': 0.9539,
                           'speedup_pct': 4.61,
                           'pgo_rss_mib': 1078.0,
                           'plain_rss_mib': 1078.3,
                           'pgo_over_plain_rss': 0.9997},
               'note': 'Down to 1,475 errors (--fast, from 3,854). --fast -8.8% (1.5769s). Wins default RSS '
                       '(0.766x), --fast RSS (0.967x), & --noCheck (0.431x, 0.354x RSS). ASan clean; --fast '
                       'gap (1.887x) tracked.'},
 'sentry': {'files': 12957,
            'lines': 2113224,
            'tier': 'large',
            'fast': {'wall_s': 1.1656,
                     'min_wall_s': 1.1548,
                     'rss_mb': 1179.5,
                     'parse_s': 0.145,
                     'bind_s': 0.085,
                     'check_s': 0.763,
                     'non_check_s': 0.403,
                     'types': 1097231,
                     'instantiations': 1090739,
                     'errors': 6773,
                     'errors_runs': [6793, 6773, 6773],
                     'minflt_med': 170375},
            'default': {'wall_s': 1.6003,
                        'min_wall_s': 1.5878,
                        'rss_mb': 1183.4,
                        'parse_s': 0.147,
                        'bind_s': 0.087,
                        'check_s': 1.233,
                        'types': 1089551,
                        'instantiations': 1034214,
                        'errors': 6779,
                        'errors_runs': [6779, 6777, 6779],
                        'minflt_med': 170007},
            'single': {'wall_s': 5.0862,
                       'min_wall_s': 5.0821,
                       'rss_mb': 1204.1,
                       'parse_s': 0.533,
                       'bind_s': 0.35,
                       'check_s': 4.073,
                       'types': 1267409,
                       'instantiations': 1203981,
                       'errors': 6821,
                       'errors_runs': [6821, 6821, 6821],
                       'minflt_med': 170627},
            'rattle_fast': {'wall_s': 1.4049,
                            'min_wall_s': 1.3361,
                            'rss_mb': 1603.7,
                            'check_s': 1.099,
                            'types': 1900928,
                            'instantiations': 5839986,
                            'errs': 1},
            'bun_default': {'rc': 1, 'wall_s': 4.5434, 'rss_mb': 1121.1, 'errs': 1, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.6003,
                            'r_wall_s': 2.3769,
                            'k_rss_mb': 1183.4,
                            'r_rss_mb': 1694.7,
                            'ratio': 0.6733,
                            'rss_ratio': 0.6983,
                            'win': True},
            'single_cmp': {'k_wall_s': 5.0862,
                           'r_wall_s': 6.0637,
                           'k_rss_mb': 1204.1,
                           'r_rss_mb': 1369.3,
                           'ratio': 0.8388,
                           'rss_ratio': 0.8794,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.1376,
                            'r_wall_s': 0.3018,
                            'k_rss_mb': 249.4,
                            'r_rss_mb': 740.1,
                            'ratio': 0.4559,
                            'rss_ratio': 0.337,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.1193,
                        'plain_wall_s': 1.2501,
                        'pgo_over_plain_wall': 0.8954,
                        'speedup_pct': 10.46,
                        'pgo_rss_mib': 1183.5,
                        'plain_rss_mib': 1173.8,
                        'pgo_over_plain_rss': 1.0083},
            'note': 'Wins --fast wall (1.1656s vs 1.4049s, 0.830x, -11.5%) & RSS (0.736x), default wall '
                    '(0.673x, 1.49x faster) & RSS (0.698x), --singleThreaded wall (0.839x) & RSS (0.879x), '
                    'beats Bun 1.5.0 (1.6003s vs 4.5434s), & wins --noCheck (0.456x, 0.337x RSS). '
                    '6,773-6,793 errors (--fast).'},
 'vscode': {'files': 11014,
            'lines': 3753164,
            'tier': 'large',
            'fast': {'wall_s': 2.4516,
                     'min_wall_s': 1.9033,
                     'rss_mb': 1752.8,
                     'parse_s': 0.451,
                     'bind_s': 0.283,
                     'check_s': 1.453,
                     'non_check_s': 0.999,
                     'types': 2037007,
                     'instantiations': 1425064,
                     'errors': 8218,
                     'errors_runs': [8218, 8209, 8222],
                     'minflt_med': 396791},
            'default': {'wall_s': 3.0335,
                        'min_wall_s': 3.0063,
                        'rss_mb': 1768.0,
                        'parse_s': 0.274,
                        'bind_s': 0.179,
                        'check_s': 2.312,
                        'types': 2033423,
                        'instantiations': 1395018,
                        'errors': 8222,
                        'errors_runs': [8222, 8221, 8223],
                        'minflt_med': 395494},
            'single': {'wall_s': 10.4954,
                       'min_wall_s': 10.3133,
                       'rss_mb': 1994.4,
                       'parse_s': 1.243,
                       'bind_s': 0.777,
                       'check_s': 8.231,
                       'types': 2191855,
                       'instantiations': 1428784,
                       'errors': 8216,
                       'errors_runs': [8216, 8216, 8216],
                       'minflt_med': 461093},
            'rattle_fast': {'wall_s': 2.1817,
                            'min_wall_s': 2.0108,
                            'rss_mb': 2480.3,
                            'check_s': 1.698,
                            'types': 2879601,
                            'instantiations': 3659270,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 2.7005, 'rss_mb': 1294.9, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 3.0335,
                            'r_wall_s': 3.0842,
                            'k_rss_mb': 1768.0,
                            'r_rss_mb': 2440.4,
                            'ratio': 0.9836,
                            'rss_ratio': 0.7245,
                            'win': True},
            'single_cmp': {'k_wall_s': 10.4954,
                           'r_wall_s': 9.7568,
                           'k_rss_mb': 1994.4,
                           'r_rss_mb': 2206.8,
                           'ratio': 1.0757,
                           'rss_ratio': 0.9038,
                           'win': False},
            'nocheck_cmp': {'k_wall_s': 0.1951,
                            'r_wall_s': 0.5146,
                            'k_rss_mb': 279.9,
                            'r_rss_mb': 1448.1,
                            'ratio': 0.3791,
                            'rss_ratio': 0.1933,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.9649,
                        'plain_wall_s': 2.1736,
                        'pgo_over_plain_wall': 0.904,
                        'speedup_pct': 9.6,
                        'pgo_rss_mib': 1769.0,
                        'plain_rss_mib': 1777.5,
                        'pgo_over_plain_rss': 0.9952},
            'note': 'Largest repo (3.75M lines). Wins default wall (3.0335s vs 3.0842s, 0.984x) & RSS '
                    '(0.725x), --fast RSS (1,752.8 vs 2,480.3 MiB, 0.707x) & Check (1.453s vs 1.698s), '
                    '--singleThreaded RSS (0.904x), & --noCheck (0.379x, 0.193x RSS). Clean --fast rerun '
                    'median 2.4516s (r3 1.9033s, PGO-vs-plain 1.9649s). 8,209-8,222 errors.'}}

# Historical same-host reference baselines (not re-run at 013a438)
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
    "oracle_same": 478,
    "oracle_total": 500,
    "oracle_pct": 95.6,
    "oracle_semantic_same": 481,
    "oracle_different": 22,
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
        "evidence": "t3-server trails ts-rattle at 1.887x (--fast, down from 1.7288s to 1.5769s) and 2.012x (--singleThreaded). CPU sampling profiles point to instantiate_type_slow (1.94% --fast, 3.18% --singleThreaded), union_cmp_struct_slow_counted (1.58%), get_union_type_uncached_heap (1.50%), build_signature_from_declaration_worker (1.41%), check_expression_worker (1.41%), and RelationCache__get_local_slow (2.30% --singleThreaded).",
        "target": "t3-server, excalidraw (1.491x), t3-web (1.389x)"
    },
    {
        "area": "PGO inlining growth in checker__fast_worker_loop",
        "evidence": "collect_unused_refs_in_node (36,404 B -> 11,731 B) and check_unused_in_node (22,547 B -> 14,431 B) both dropped out of top-10 .text and CPU profiles, but LLVM PGO re-inlined hot callees into checker__fast_worker_loop (6,067 B -> 135,408 B vs 6,378 B plain ThinLTO).",
        "target": "L1i footprint on t3-server and vscode"
    },
    {
        "area": "Remaining oracle-500 diffs & real-world diagnostics",
        "evidence": "oracle-500 reached 478/500 exact (95.6%, +8 vs v0.7.7-preview.1, +30 vs prior 448/500) and 481/500 semantic (96.2%, 0 crashes, 0 timeouts). The only new normalized diff (reactJsxReactResolvedNodeNext.tsx#check) is trace-cache wording only; promiseAllKeyed.ts#check remains from prior baseline 448/500. Real-world errors dropped on typeorm (219->211), sentry (6,800->6,773-6,793), and vscode (8,245->8,209-8,222).",
        "target": "promiseAllKeyed.ts, strict checking, excalidraw/t3code/typeorm/sentry/vscode"
    },
    {
        "area": "Host contention note, parallel error variance & syscalls",
        "evidence": "Clean vscode --fast rerun median was 2.4516s (r3 1.9033s, PGO-vs-plain 1.9649s) after a transient load spike to 6.82. Minor parallel error variance remains on excalidraw (559-561), playwright (358-362), t3-web (1,770-1,774), sentry (6,773-6,793), and vscode (8,209-8,223). OS syscalls (5.66% on sentry, down from 9.30%) and FastSharedPairCache__insert_or_get_slow (3.83% on excalidraw) remain top samples.",
        "target": "parallel determinism, directory/file I/O, FastSharedPairCache slow path"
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
        commit = "013a438"
        snap_date = "2026-12-30"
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
        "snapshot_label": "v0.7.8-preview.1 · Verified 11-Repo Snapshot (PGO + ThinLTO, -gc none + jemalloc)",
        "snapshot": f"main @ {commit}",
        "snapshot_date": snap_date,
        "commit": commit,
        "v_version": v_version,
        "methodology_note": (
            f"Verified benchmark snapshot at main @ {commit} (v0.7.8-preview.1, {snap_date}, {v_version}, clang 23.1.7, "
            "profile-guided optimization trained on a separate 7-repo corpus + Clang ThinLTO, -no-bounds-checking -gc none -ljemalloc, "
            "narenas:8, dirty_decay_ms:250). All 11 repositories across --fast, default, --singleThreaded, and --fast --noCheck ran with "
            "1 warmup + 3 counterbalanced rounds via os.wait4 on a Linux x86_64 AMD Ryzen 9 5900X host (main run started at load 1.21 -> 2.34; "
            "transient spike to 6.82 prompted clean reruns for t3-web --fast and vscode --fast; vscode rerun median 2.4516s, r3 1.9033s, PGO-vs-plain 1.9649s) against live ts-rattle (7.2.0-dev.20261208.1) "
            "and Bun 1.5.0 (default mode). Historical tsc 7.1.2, tsgo, tsrs 7.1.0, and ts-rust 0.8.0 figures are shown for reference only."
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
            "tag": "v0.7.8-preview.1",
            "url": "https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.8-preview.1",
            "asset": "kestrel-v0.7.8-preview.1-linux-x86_64.tar.gz",
            "asset_url": "https://github.com/ulises-jeremias/kestrel/releases/download/v0.7.8-preview.1/kestrel-v0.7.8-preview.1-linux-x86_64.tar.gz",
            "binary_bytes": 7339808,
            "binary_sha256": "7b03169fed0a6b0cbc49b0d51c3df2a97c6bb15ccced2e8c23ad7bf0f2353dbb",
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
