#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads live benchmark JSON via --audit <path> when supplied, or full suite
results from bench/results/**/result.json when schema-compatible. Otherwise
emits the verified 5f3b7f3 (2027-01-02, v0.7.17-preview.1) benchmark snapshot compiled with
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

PROJECT_NOTES = {'trpc-server': '0 errors across all 3 modes (TS2307=0). Wins vs ts-rattle: --fast 0.0597s vs '
                '0.0674s (0.886x), default 0.0637s vs 0.0679s (0.938x), ST 0.1357s vs 0.1589s '
                '(0.854x). Beats Bun 1.5.0 (0.0637s vs 0.1263s) and tsc 7.1.2 (0.1817s, 0.351x). '
                '--noCheck 0.544x (0.648x RSS), PGO 0.975x (+2.5%).',
 't3-shared': '9 errors across all 3 modes. Wins vs ts-rattle: default 0.1434s vs 0.1926s '
              '(0.745x), ST 0.3690s vs 0.3805s (0.970x). Beats Bun 1.5.0 (0.1434s vs 0.2069s) and '
              'tsc 7.1.2 (0.6316s, 0.227x). --noCheck 0.556x (0.604x RSS), PGO 0.918x (+8.2%).',
 'typeorm': '188 errors (--fast/default; 195 ST, -6 vs v0.7.16-preview.1). Wins vs ts-rattle: '
            '--fast 0.1736s vs 0.1767s (0.983x), default 0.2202s vs 0.2217s (0.993x), ST 0.5990s '
            'vs 0.6915s (0.866x), --fast Check (0.100s vs 0.116s). Beats Bun 1.5.0 (0.2202s vs '
            '0.2437s) and tsc 7.1.2 (0.6968s, 0.316x). --noCheck 0.413x (0.493x RSS), PGO 0.937x '
            '(+6.3%).',
 't3-client-runtime': '632 errors across all 3 modes. Wins vs ts-rattle: default 0.2680s vs '
                      '0.4190s (0.640x). Beats Bun 1.5.0 (0.2680s vs 0.4897s) and tsc 7.1.2 '
                      '(1.3706s, 0.196x). --noCheck 0.519x (0.460x RSS), PGO 0.920x (+8.0%).',
 'excalidraw': '453-455 errors (--fast; 452-457 default; 468 ST). ASan+UBSan clean in both --fast '
               'and --singleThreaded on default 8 MiB stack. Wins vs ts-rattle: ST 0.6792s vs '
               '0.7361s (0.923x). Head-to-head vs v0.7.16-preview.1: --fast -7.81% wall / -6.38% '
               'CPU, default -4.07% wall, ST -1.66% wall (+1.0 MiB). Beats tsc 7.1.2 (0.9808s, '
               '0.366x). --noCheck 0.527x (0.488x RSS), PGO 0.914x (+8.6%).',
 'playwright': '349-351 errors (--fast; 349-353 default; 351 ST, -5 vs v0.7.16-preview.1). Wins vs '
               'ts-rattle: --fast 0.1839s vs 0.1866s (0.986x), default 0.2334s vs 0.2770s '
               '(0.843x), ST 0.5775s vs 0.6864s (0.841x), --fast Check (0.123s vs 0.130s). Beats '
               'Bun 1.5.0 (0.2334s vs 0.3118s) and tsc 7.1.2 (0.8475s, 0.275x). --noCheck 0.541x '
               '(0.514x RSS), PGO 0.936x (+6.4%).',
 't3-mobile': '943 errors across all 3 modes. Wins vs ts-rattle: default 0.5736s vs 0.7234s '
              '(0.793x), ST 1.2393s vs 1.3384s (0.926x). Beats tsc 7.1.2 (2.2510s, 0.255x). '
              '--noCheck 0.545x (0.430x RSS), PGO 0.900x (+10.0%).',
 't3-web': '1,756-1,758 errors (--fast; 1,756-1,757 default; 1,760 ST). Parallel TS2859 resolved: '
           '0/38 recorded parallel runs (0/6 matrix, 0/10 --fast repeat, 0/10 default repeat, 0/12 '
           'head-to-head vs v0.7.16-preview.1). Head-to-head vs v0.7.16-preview.1: --fast -13.90% '
           'wall / -19.88% CPU, default -7.69% wall, ST -2.07% wall (+1.4 MiB). Beats tsc 7.1.2 '
           '(3.4911s, 0.356x). --noCheck 0.534x (0.346x RSS), PGO 0.902x (+9.8%).',
 't3-server': '1,392-1,397 errors (--fast; 1,398 default; 1,399 ST, -16 vs v0.7.16-preview.1). '
              'Wins vs ts-rattle: default 1.9278s vs 1.9588s (0.984x). Head-to-head vs '
              'v0.7.16-preview.1: --fast -11.53% wall / -15.19% CPU, default -10.48% wall, ST '
              '-6.06% wall (-13.2 MiB). --noCheck 0.522x (0.342x RSS), PGO 0.944x (+5.6%).',
 'sentry': '6,367-6,370 errors (--fast; 6,366-6,370 default; 6,384 ST, -9 vs v0.7.16-preview.1). '
           'TS2859=41 parity across all 3 modes. Wins vs ts-rattle: --fast 1.0391s vs 1.2922s '
           '(0.804x), default 1.4461s vs 2.3529s (0.615x), ST 4.5430s vs 6.1229s (0.742x), --fast '
           'Check (0.724s vs 1.086s). Head-to-head vs v0.7.16-preview.1: --fast -8.59% wall / '
           '-3.96% CPU, default -6.64% wall, ST -3.13% wall (-26.1 MiB). Beats Bun 1.5.0 (2.92x '
           'faster, 1.4461s vs 4.2193s). --noCheck 0.565x (0.339x RSS), PGO 0.917x (+8.3%).',
 'vscode': 'Largest repo (3.75M lines). 8,166-8,167 errors (--fast; 8,164-8,175 default; 8,153 ST, '
           '-30 vs v0.7.16-preview.1). Wins vs ts-rattle: ST 8.9952s vs 9.5242s (0.945x), --fast '
           'Check (1.245s vs 1.735s). Matrix --fast rerun showed shared-host load (2.4625s vs '
           '2.2181s, 1.110x, load1 med 5.98); initial run was 2.3165s vs 2.1091s (1.098x). '
           'Head-to-head vs v0.7.16-preview.1: --fast -11.20% wall / -5.61% CPU, default -6.40% '
           'wall, ST -2.06% wall (-17.2 MiB). --noCheck 0.497x (0.189x RSS), PGO 0.873x (+12.7%).'}

# Verified snapshot at 5f3b7f3 (2027-01-02, v0.7.17-preview.1, V 0.5.3 f6e6698, clang 23.1.7)
# 11 repos x 3 modes + --fast --noCheck + PGO vs plain ThinLTO (1 warmup + 3 counterbalanced rounds, os.wait4)
CURRENT_SNAPSHOT = {'trpc-server': {'files': 944,
                 'lines': 210271,
                 'tier': 'medium',
                 'fast': {'wall_s': 0.0597,
                          'min_wall_s': 0.0589,
                          'rss_mb': 169.9,
                          'parse_s': 0.013,
                          'bind_s': 0.005,
                          'check_s': 0.033,
                          'non_check_s': 0.027,
                          'types': 48143,
                          'instantiations': 87766,
                          'errors': 0,
                          'errors_runs': [0, 0, 0],
                          'minflt_med': 14131},
                 'default': {'wall_s': 0.0637,
                             'min_wall_s': 0.063,
                             'rss_mb': 148.8,
                             'parse_s': 0.014,
                             'bind_s': 0.006,
                             'check_s': 0.036,
                             'types': 46223,
                             'instantiations': 74433,
                             'errors': 0,
                             'errors_runs': [0, 0, 0],
                             'minflt_med': 11552},
                 'single': {'wall_s': 0.1357,
                            'min_wall_s': 0.1346,
                            'rss_mb': 108.6,
                            'parse_s': 0.042,
                            'bind_s': 0.02,
                            'check_s': 0.062,
                            'types': 45572,
                            'instantiations': 63206,
                            'errors': 0,
                            'errors_runs': [0, 0, 0],
                            'minflt_med': 4551},
                 'rattle_fast': {'wall_s': 0.0674,
                                 'min_wall_s': 0.0635,
                                 'rss_mb': 129.2,
                                 'check_s': 0.032,
                                 'types': 73039,
                                 'instantiations': 245594,
                                 'errs': 0},
                 'bun_default': {'rc': 0,
                                 'wall_s': 0.1263,
                                 'rss_mb': 115.3,
                                 'errs': 0,
                                 'timeout': False},
                 'default_cmp': {'k_wall_s': 0.0637,
                                 'r_wall_s': 0.0679,
                                 'k_rss_mb': 148.8,
                                 'r_rss_mb': 133.0,
                                 'ratio': 0.9381,
                                 'rss_ratio': 1.1188,
                                 'win': True},
                 'single_cmp': {'k_wall_s': 0.1357,
                                'r_wall_s': 0.1589,
                                'k_rss_mb': 108.6,
                                'r_rss_mb': 105.3,
                                'ratio': 0.854,
                                'rss_ratio': 1.0313,
                                'win': True},
                 'nocheck_cmp': {'k_wall_s': 0.018,
                                 'r_wall_s': 0.0331,
                                 'k_rss_mb': 66.5,
                                 'r_rss_mb': 102.6,
                                 'ratio': 0.5438,
                                 'rss_ratio': 0.6481,
                                 'win': True},
                 'pgo_cmp': {'pgo_wall_s': 0.0625,
                             'plain_wall_s': 0.0641,
                             'pgo_over_plain_wall': 0.975,
                             'speedup_pct': 2.5,
                             'pgo_rss_mib': 169.1,
                             'plain_rss_mib': 166.2,
                             'pgo_over_plain_rss': 1.0174},
                 'note': '0 errors across all 3 modes (TS2307=0). Wins vs ts-rattle: --fast '
                         '0.0597s vs 0.0674s (0.886x), default 0.0637s vs 0.0679s (0.938x), ST '
                         '0.1357s vs 0.1589s (0.854x). Beats Bun 1.5.0 (0.0637s vs 0.1263s) and '
                         'tsc 7.1.2 (0.1817s, 0.351x). --noCheck 0.544x (0.648x RSS), PGO 0.975x '
                         '(+2.5%).'},
 't3-shared': {'files': 781,
               'lines': 432149,
               'tier': 't3',
               'fast': {'wall_s': 0.1255,
                        'min_wall_s': 0.1204,
                        'rss_mb': 251.6,
                        'parse_s': 0.018,
                        'bind_s': 0.008,
                        'check_s': 0.093,
                        'non_check_s': 0.033,
                        'types': 193039,
                        'instantiations': 571847,
                        'errors': 9,
                        'errors_runs': [9, 9, 9],
                        'minflt_med': 22616},
               'default': {'wall_s': 0.1434,
                           'min_wall_s': 0.1397,
                           'rss_mb': 228.4,
                           'parse_s': 0.017,
                           'bind_s': 0.007,
                           'check_s': 0.108,
                           'types': 186703,
                           'instantiations': 499235,
                           'errors': 9,
                           'errors_runs': [9, 9, 9],
                           'minflt_med': 19981},
               'single': {'wall_s': 0.369,
                          'min_wall_s': 0.363,
                          'rss_mb': 170.2,
                          'parse_s': 0.054,
                          'bind_s': 0.026,
                          'check_s': 0.276,
                          'types': 186562,
                          'instantiations': 489499,
                          'errors': 9,
                          'errors_runs': [9, 9, 9],
                          'minflt_med': 10313},
               'rattle_fast': {'wall_s': 0.103,
                               'min_wall_s': 0.0959,
                               'rss_mb': 215.0,
                               'check_s': 0.063,
                               'types': 190988,
                               'instantiations': 779739,
                               'errs': 0},
               'bun_default': {'rc': 0,
                               'wall_s': 0.2069,
                               'rss_mb': 176.6,
                               'errs': 0,
                               'timeout': False},
               'default_cmp': {'k_wall_s': 0.1434,
                               'r_wall_s': 0.1926,
                               'k_rss_mb': 228.4,
                               'r_rss_mb': 250.7,
                               'ratio': 0.7445,
                               'rss_ratio': 0.911,
                               'win': True},
               'single_cmp': {'k_wall_s': 0.369,
                              'r_wall_s': 0.3805,
                              'k_rss_mb': 170.2,
                              'r_rss_mb': 182.8,
                              'ratio': 0.9698,
                              'rss_ratio': 0.9311,
                              'win': True},
               'nocheck_cmp': {'k_wall_s': 0.0198,
                               'r_wall_s': 0.0356,
                               'k_rss_mb': 73.7,
                               'r_rss_mb': 122.0,
                               'ratio': 0.5562,
                               'rss_ratio': 0.6041,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.1227,
                           'plain_wall_s': 0.1336,
                           'pgo_over_plain_wall': 0.9184,
                           'speedup_pct': 8.16,
                           'pgo_rss_mib': 252.1,
                           'plain_rss_mib': 251.2,
                           'pgo_over_plain_rss': 1.0036},
               'note': '9 errors across all 3 modes. Wins vs ts-rattle: default 0.1434s vs 0.1926s '
                       '(0.745x), ST 0.3690s vs 0.3805s (0.970x). Beats Bun 1.5.0 (0.1434s vs '
                       '0.2069s) and tsc 7.1.2 (0.6316s, 0.227x). --noCheck 0.556x (0.604x RSS), '
                       'PGO 0.918x (+8.2%).'},
 'typeorm': {'files': 3568,
             'lines': 386097,
             'tier': 'medium',
             'fast': {'wall_s': 0.1736,
                      'min_wall_s': 0.163,
                      'rss_mb': 306.6,
                      'parse_s': 0.025,
                      'bind_s': 0.016,
                      'check_s': 0.1,
                      'non_check_s': 0.074,
                      'types': 225103,
                      'instantiations': 355374,
                      'errors': 188,
                      'errors_runs': [188, 188, 188],
                      'minflt_med': 29962},
             'default': {'wall_s': 0.2202,
                         'min_wall_s': 0.216,
                         'rss_mb': 276.3,
                         'parse_s': 0.025,
                         'bind_s': 0.016,
                         'check_s': 0.156,
                         'types': 218575,
                         'instantiations': 336203,
                         'errors': 188,
                         'errors_runs': [188, 188, 188],
                         'minflt_med': 24174},
             'single': {'wall_s': 0.599,
                        'min_wall_s': 0.597,
                        'rss_mb': 214.8,
                        'parse_s': 0.092,
                        'bind_s': 0.065,
                        'check_s': 0.408,
                        'types': 211952,
                        'instantiations': 319847,
                        'errors': 195,
                        'errors_runs': [195, 195, 195],
                        'minflt_med': 12046},
             'rattle_fast': {'wall_s': 0.1767,
                             'min_wall_s': 0.1752,
                             'rss_mb': 251.7,
                             'check_s': 0.116,
                             'types': 175847,
                             'instantiations': 313781,
                             'errs': 0},
             'bun_default': {'rc': 0,
                             'wall_s': 0.2437,
                             'rss_mb': 170.6,
                             'errs': 0,
                             'timeout': False},
             'default_cmp': {'k_wall_s': 0.2202,
                             'r_wall_s': 0.2217,
                             'k_rss_mb': 276.3,
                             'r_rss_mb': 257.3,
                             'ratio': 0.9932,
                             'rss_ratio': 1.0738,
                             'win': True},
             'single_cmp': {'k_wall_s': 0.599,
                            'r_wall_s': 0.6915,
                            'k_rss_mb': 214.8,
                            'r_rss_mb': 217.0,
                            'ratio': 0.8662,
                            'rss_ratio': 0.9899,
                            'win': True},
             'nocheck_cmp': {'k_wall_s': 0.0365,
                             'r_wall_s': 0.0883,
                             'k_rss_mb': 89.2,
                             'r_rss_mb': 180.9,
                             'ratio': 0.4134,
                             'rss_ratio': 0.4931,
                             'win': True},
             'pgo_cmp': {'pgo_wall_s': 0.18,
                         'plain_wall_s': 0.1921,
                         'pgo_over_plain_wall': 0.937,
                         'speedup_pct': 6.3,
                         'pgo_rss_mib': 304.4,
                         'plain_rss_mib': 301.1,
                         'pgo_over_plain_rss': 1.011},
             'note': '188 errors (--fast/default; 195 ST, -6 vs v0.7.16-preview.1). Wins vs '
                     'ts-rattle: --fast 0.1736s vs 0.1767s (0.983x), default 0.2202s vs 0.2217s '
                     '(0.993x), ST 0.5990s vs 0.6915s (0.866x), --fast Check (0.100s vs 0.116s). '
                     'Beats Bun 1.5.0 (0.2202s vs 0.2437s) and tsc 7.1.2 (0.6968s, 0.316x). '
                     '--noCheck 0.413x (0.493x RSS), PGO 0.937x (+6.3%).'},
 't3-client-runtime': {'files': 1398,
                       'lines': 480224,
                       'tier': 't3',
                       'fast': {'wall_s': 0.2273,
                                'min_wall_s': 0.2202,
                                'rss_mb': 303.3,
                                'parse_s': 0.02,
                                'bind_s': 0.01,
                                'check_s': 0.164,
                                'non_check_s': 0.063,
                                'types': 309263,
                                'instantiations': 711177,
                                'errors': 632,
                                'errors_runs': [632, 632, 632],
                                'minflt_med': 32326},
                       'default': {'wall_s': 0.268,
                                   'min_wall_s': 0.2669,
                                   'rss_mb': 278.9,
                                   'parse_s': 0.02,
                                   'bind_s': 0.01,
                                   'check_s': 0.224,
                                   'types': 297999,
                                   'instantiations': 645524,
                                   'errors': 632,
                                   'errors_runs': [632, 632, 632],
                                   'minflt_med': 28962},
                       'single': {'wall_s': 0.7482,
                                  'min_wall_s': 0.7359,
                                  'rss_mb': 227.2,
                                  'parse_s': 0.072,
                                  'bind_s': 0.038,
                                  'check_s': 0.637,
                                  'types': 292912,
                                  'instantiations': 605422,
                                  'errors': 632,
                                  'errors_runs': [632, 632, 632],
                                  'minflt_med': 16140},
                       'rattle_fast': {'wall_s': 0.1941,
                                       'min_wall_s': 0.1937,
                                       'rss_mb': 299.6,
                                       'check_s': 0.153,
                                       'types': 326357,
                                       'instantiations': 2883268,
                                       'errs': 0},
                       'bun_default': {'rc': 0,
                                       'wall_s': 0.4897,
                                       'rss_mb': 239.4,
                                       'errs': 0,
                                       'timeout': False},
                       'default_cmp': {'k_wall_s': 0.268,
                                       'r_wall_s': 0.419,
                                       'k_rss_mb': 278.9,
                                       'r_rss_mb': 437.4,
                                       'ratio': 0.6396,
                                       'rss_ratio': 0.6376,
                                       'win': True},
                       'single_cmp': {'k_wall_s': 0.7482,
                                      'r_wall_s': 0.7116,
                                      'k_rss_mb': 227.2,
                                      'r_rss_mb': 260.8,
                                      'ratio': 1.0514,
                                      'rss_ratio': 0.8712,
                                      'win': False},
                       'nocheck_cmp': {'k_wall_s': 0.0234,
                                       'r_wall_s': 0.0451,
                                       'k_rss_mb': 69.2,
                                       'r_rss_mb': 150.3,
                                       'ratio': 0.5188,
                                       'rss_ratio': 0.4604,
                                       'win': True},
                       'pgo_cmp': {'pgo_wall_s': 0.2261,
                                   'plain_wall_s': 0.2457,
                                   'pgo_over_plain_wall': 0.9202,
                                   'speedup_pct': 7.98,
                                   'pgo_rss_mib': 302.3,
                                   'plain_rss_mib': 301.8,
                                   'pgo_over_plain_rss': 1.0017},
                       'note': '632 errors across all 3 modes. Wins vs ts-rattle: default 0.2680s '
                               'vs 0.4190s (0.640x). Beats Bun 1.5.0 (0.2680s vs 0.4897s) and tsc '
                               '7.1.2 (1.3706s, 0.196x). --noCheck 0.519x (0.460x RSS), PGO 0.920x '
                               '(+8.0%).'},
 'excalidraw': {'files': 1504,
                'lines': 449971,
                'tier': 'medium',
                'fast': {'wall_s': 0.2494,
                         'min_wall_s': 0.2492,
                         'rss_mb': 319.8,
                         'parse_s': 0.025,
                         'bind_s': 0.012,
                         'check_s': 0.191,
                         'non_check_s': 0.058,
                         'types': 162831,
                         'instantiations': 156481,
                         'errors': 454,
                         'errors_runs': [454, 455, 453],
                         'minflt_med': 25549},
                'default': {'wall_s': 0.3589,
                            'min_wall_s': 0.3524,
                            'rss_mb': 301.0,
                            'parse_s': 0.024,
                            'bind_s': 0.013,
                            'check_s': 0.301,
                            'types': 151055,
                            'instantiations': 125612,
                            'errors': 456,
                            'errors_runs': [457, 452, 456],
                            'minflt_med': 25012},
                'single': {'wall_s': 0.6792,
                           'min_wall_s': 0.666,
                           'rss_mb': 248.3,
                           'parse_s': 0.086,
                           'bind_s': 0.05,
                           'check_s': 0.514,
                           'types': 146343,
                           'instantiations': 110208,
                           'errors': 468,
                           'errors_runs': [468, 468, 468],
                           'minflt_med': 10016},
                'rattle_fast': {'wall_s': 0.1746,
                                'min_wall_s': 0.1524,
                                'rss_mb': 289.5,
                                'check_s': 0.132,
                                'types': 210888,
                                'instantiations': 539241,
                                'errs': 0},
                'bun_default': {'rc': 0,
                                'wall_s': 0.3105,
                                'rss_mb': 231.8,
                                'errs': 0,
                                'timeout': False},
                'default_cmp': {'k_wall_s': 0.3589,
                                'r_wall_s': 0.2993,
                                'k_rss_mb': 301.0,
                                'r_rss_mb': 318.5,
                                'ratio': 1.1991,
                                'rss_ratio': 0.9451,
                                'win': False},
                'single_cmp': {'k_wall_s': 0.6792,
                               'r_wall_s': 0.7361,
                               'k_rss_mb': 248.3,
                               'r_rss_mb': 241.1,
                               'ratio': 0.9227,
                               'rss_ratio': 1.0299,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.026,
                                'r_wall_s': 0.0493,
                                'k_rss_mb': 80.0,
                                'r_rss_mb': 164.0,
                                'ratio': 0.5274,
                                'rss_ratio': 0.4878,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2493,
                            'plain_wall_s': 0.2728,
                            'pgo_over_plain_wall': 0.9139,
                            'speedup_pct': 8.61,
                            'pgo_rss_mib': 317.0,
                            'plain_rss_mib': 316.0,
                            'pgo_over_plain_rss': 1.0032},
                'note': '453-455 errors (--fast; 452-457 default; 468 ST). ASan+UBSan clean in '
                        'both --fast and --singleThreaded on default 8 MiB stack. Wins vs '
                        'ts-rattle: ST 0.6792s vs 0.7361s (0.923x). Head-to-head vs '
                        'v0.7.16-preview.1: --fast -7.81% wall / -6.38% CPU, default -4.07% wall, '
                        'ST -1.66% wall (+1.0 MiB). Beats tsc 7.1.2 (0.9808s, 0.366x). --noCheck '
                        '0.527x (0.488x RSS), PGO 0.914x (+8.6%).'},
 'playwright': {'files': 1527,
                'lines': 586655,
                'tier': 'medium',
                'fast': {'wall_s': 0.1839,
                         'min_wall_s': 0.1839,
                         'rss_mb': 349.1,
                         'parse_s': 0.031,
                         'bind_s': 0.016,
                         'check_s': 0.123,
                         'non_check_s': 0.061,
                         'types': 223759,
                         'instantiations': 289586,
                         'errors': 350,
                         'errors_runs': [351, 349, 350],
                         'minflt_med': 26042},
                'default': {'wall_s': 0.2334,
                            'min_wall_s': 0.2329,
                            'rss_mb': 328.1,
                            'parse_s': 0.031,
                            'bind_s': 0.016,
                            'check_s': 0.163,
                            'types': 215823,
                            'instantiations': 255931,
                            'errors': 351,
                            'errors_runs': [351, 353, 349],
                            'minflt_med': 24146},
                'single': {'wall_s': 0.5775,
                           'min_wall_s': 0.5759,
                           'rss_mb': 282.4,
                           'parse_s': 0.102,
                           'bind_s': 0.06,
                           'check_s': 0.395,
                           'types': 211773,
                           'instantiations': 221203,
                           'errors': 351,
                           'errors_runs': [351, 351, 351],
                           'minflt_med': 13005},
                'rattle_fast': {'wall_s': 0.1866,
                                'min_wall_s': 0.1755,
                                'rss_mb': 321.4,
                                'check_s': 0.13,
                                'types': 351446,
                                'instantiations': 589379,
                                'errs': 0},
                'bun_default': {'rc': 0,
                                'wall_s': 0.3118,
                                'rss_mb': 256.8,
                                'errs': 0,
                                'timeout': False},
                'default_cmp': {'k_wall_s': 0.2334,
                                'r_wall_s': 0.277,
                                'k_rss_mb': 328.1,
                                'r_rss_mb': 356.9,
                                'ratio': 0.8426,
                                'rss_ratio': 0.9193,
                                'win': True},
                'single_cmp': {'k_wall_s': 0.5775,
                               'r_wall_s': 0.6864,
                               'k_rss_mb': 282.4,
                               'r_rss_mb': 267.0,
                               'ratio': 0.8413,
                               'rss_ratio': 1.0577,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0315,
                                'r_wall_s': 0.0582,
                                'k_rss_mb': 97.8,
                                'r_rss_mb': 190.2,
                                'ratio': 0.5412,
                                'rss_ratio': 0.5142,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.1877,
                            'plain_wall_s': 0.2006,
                            'pgo_over_plain_wall': 0.9357,
                            'speedup_pct': 6.43,
                            'pgo_rss_mib': 345.9,
                            'plain_rss_mib': 348.0,
                            'pgo_over_plain_rss': 0.994},
                'note': '349-351 errors (--fast; 349-353 default; 351 ST, -5 vs '
                        'v0.7.16-preview.1). Wins vs ts-rattle: --fast 0.1839s vs 0.1866s '
                        '(0.986x), default 0.2334s vs 0.2770s (0.843x), ST 0.5775s vs 0.6864s '
                        '(0.841x), --fast Check (0.123s vs 0.130s). Beats Bun 1.5.0 (0.2334s vs '
                        '0.3118s) and tsc 7.1.2 (0.8475s, 0.275x). --noCheck 0.541x (0.514x RSS), '
                        'PGO 0.936x (+6.4%).'},
 't3-mobile': {'files': 3893,
               'lines': 878179,
               'tier': 't3',
               'fast': {'wall_s': 0.4388,
                        'min_wall_s': 0.4304,
                        'rss_mb': 490.5,
                        'parse_s': 0.051,
                        'bind_s': 0.025,
                        'check_s': 0.329,
                        'non_check_s': 0.11,
                        'types': 433679,
                        'instantiations': 875921,
                        'errors': 943,
                        'errors_runs': [943, 943, 943],
                        'minflt_med': 44254},
               'default': {'wall_s': 0.5736,
                           'min_wall_s': 0.5202,
                           'rss_mb': 472.5,
                           'parse_s': 0.05,
                           'bind_s': 0.027,
                           'check_s': 0.479,
                           'types': 431887,
                           'instantiations': 831318,
                           'errors': 943,
                           'errors_runs': [943, 943, 943],
                           'minflt_med': 38027},
               'single': {'wall_s': 1.2393,
                          'min_wall_s': 1.227,
                          'rss_mb': 421.5,
                          'parse_s': 0.185,
                          'bind_s': 0.105,
                          'check_s': 0.908,
                          'types': 399791,
                          'instantiations': 730971,
                          'errors': 943,
                          'errors_runs': [943, 943, 943],
                          'minflt_med': 22475},
               'rattle_fast': {'wall_s': 0.3427,
                               'min_wall_s': 0.3418,
                               'rss_mb': 510.6,
                               'check_s': 0.238,
                               'types': 538651,
                               'instantiations': 3299823,
                               'errs': 0},
               'bun_default': {'rc': 0,
                               'wall_s': 0.5288,
                               'rss_mb': 407.1,
                               'errs': 0,
                               'timeout': False},
               'default_cmp': {'k_wall_s': 0.5736,
                               'r_wall_s': 0.7234,
                               'k_rss_mb': 472.5,
                               'r_rss_mb': 740.6,
                               'ratio': 0.7929,
                               'rss_ratio': 0.638,
                               'win': True},
               'single_cmp': {'k_wall_s': 1.2393,
                              'r_wall_s': 1.3384,
                              'k_rss_mb': 421.5,
                              'r_rss_mb': 448.0,
                              'ratio': 0.926,
                              'rss_ratio': 0.9408,
                              'win': True},
               'nocheck_cmp': {'k_wall_s': 0.0554,
                               'r_wall_s': 0.1016,
                               'k_rss_mb': 118.6,
                               'r_rss_mb': 275.9,
                               'ratio': 0.5453,
                               'rss_ratio': 0.4299,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.4488,
                           'plain_wall_s': 0.4985,
                           'pgo_over_plain_wall': 0.9003,
                           'speedup_pct': 9.97,
                           'pgo_rss_mib': 487.1,
                           'plain_rss_mib': 484.7,
                           'pgo_over_plain_rss': 1.005},
               'note': '943 errors across all 3 modes. Wins vs ts-rattle: default 0.5736s vs '
                       '0.7234s (0.793x), ST 1.2393s vs 1.3384s (0.926x). Beats tsc 7.1.2 '
                       '(2.2510s, 0.255x). --noCheck 0.545x (0.430x RSS), PGO 0.900x (+10.0%).'},
 't3-web': {'files': 5396,
            'lines': 1234716,
            'tier': 'large',
            'fast': {'wall_s': 0.649,
                     'min_wall_s': 0.6439,
                     'rss_mb': 670.7,
                     'parse_s': 0.075,
                     'bind_s': 0.04,
                     'check_s': 0.482,
                     'non_check_s': 0.167,
                     'types': 618767,
                     'instantiations': 1021179,
                     'errors': 1757,
                     'errors_runs': [1758, 1756, 1757],
                     'minflt_med': 99327},
            'default': {'wall_s': 1.2433,
                        'min_wall_s': 1.2241,
                        'rss_mb': 675.6,
                        'parse_s': 0.073,
                        'bind_s': 0.037,
                        'check_s': 1.06,
                        'types': 634383,
                        'instantiations': 989663,
                        'errors': 1757,
                        'errors_runs': [1757, 1756, 1757],
                        'minflt_med': 96226},
            'single': {'wall_s': 2.2,
                       'min_wall_s': 2.198,
                       'rss_mb': 602.3,
                       'parse_s': 0.266,
                       'bind_s': 0.153,
                       'check_s': 1.75,
                       'types': 604544,
                       'instantiations': 932901,
                       'errors': 1760,
                       'errors_runs': [1760, 1760, 1760],
                       'minflt_med': 64588},
            'rattle_fast': {'wall_s': 0.5289,
                            'min_wall_s': 0.5227,
                            'rss_mb': 739.1,
                            'check_s': 0.42,
                            'types': 742783,
                            'instantiations': 4334361,
                            'errs': 0},
            'bun_default': {'rc': 0,
                            'wall_s': 0.8671,
                            'rss_mb': 589.3,
                            'errs': 0,
                            'timeout': False},
            'default_cmp': {'k_wall_s': 1.2433,
                            'r_wall_s': 1.0446,
                            'k_rss_mb': 675.6,
                            'r_rss_mb': 978.6,
                            'ratio': 1.1902,
                            'rss_ratio': 0.6904,
                            'win': False},
            'single_cmp': {'k_wall_s': 2.2,
                           'r_wall_s': 2.192,
                           'k_rss_mb': 602.3,
                           'r_rss_mb': 651.9,
                           'ratio': 1.0036,
                           'rss_ratio': 0.9239,
                           'win': False},
            'nocheck_cmp': {'k_wall_s': 0.0715,
                            'r_wall_s': 0.134,
                            'k_rss_mb': 140.2,
                            'r_rss_mb': 404.7,
                            'ratio': 0.5336,
                            'rss_ratio': 0.3464,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 0.6526,
                        'plain_wall_s': 0.7235,
                        'pgo_over_plain_wall': 0.902,
                        'speedup_pct': 9.8,
                        'pgo_rss_mib': 670.4,
                        'plain_rss_mib': 667.9,
                        'pgo_over_plain_rss': 1.0037},
            'note': '1,756-1,758 errors (--fast; 1,756-1,757 default; 1,760 ST). Parallel TS2859 '
                    'resolved: 0/38 recorded parallel runs (0/6 matrix, 0/10 --fast repeat, 0/10 '
                    'default repeat, 0/12 head-to-head vs v0.7.16-preview.1). Head-to-head vs '
                    'v0.7.16-preview.1: --fast -13.90% wall / -19.88% CPU, default -7.69% wall, ST '
                    '-2.07% wall (+1.4 MiB). Beats tsc 7.1.2 (3.4911s, 0.356x). --noCheck 0.534x '
                    '(0.346x RSS), PGO 0.902x (+9.8%).'},
 't3-server': {'files': 3107,
               'lines': 1458241,
               'tier': 'large',
               'fast': {'wall_s': 1.3422,
                        'min_wall_s': 1.2746,
                        'rss_mb': 992.1,
                        'parse_s': 0.086,
                        'bind_s': 0.049,
                        'check_s': 1.259,
                        'non_check_s': 0.083,
                        'types': 1591823,
                        'instantiations': 2900402,
                        'errors': 1397,
                        'errors_runs': [1392, 1397, 1397],
                        'minflt_med': 196793},
               'default': {'wall_s': 1.9278,
                           'min_wall_s': 1.9228,
                           'rss_mb': 983.7,
                           'parse_s': 0.086,
                           'bind_s': 0.052,
                           'check_s': 1.738,
                           'types': 1569551,
                           'instantiations': 2763411,
                           'errors': 1398,
                           'errors_runs': [1398, 1398, 1398],
                           'minflt_med': 189864},
               'single': {'wall_s': 5.3812,
                          'min_wall_s': 5.3676,
                          'rss_mb': 905.0,
                          'parse_s': 0.288,
                          'bind_s': 0.172,
                          'check_s': 4.889,
                          'types': 1552529,
                          'instantiations': 2940510,
                          'errors': 1399,
                          'errors_runs': [1399, 1399, 1399],
                          'minflt_med': 155860},
               'rattle_fast': {'wall_s': 0.8614,
                               'min_wall_s': 0.8591,
                               'rss_mb': 1112.5,
                               'check_s': 0.777,
                               'types': 1410694,
                               'instantiations': 10115974,
                               'errs': 1},
               'bun_default': {'rc': 1,
                               'wall_s': 1.3849,
                               'rss_mb': 800.1,
                               'errs': 1,
                               'timeout': False},
               'default_cmp': {'k_wall_s': 1.9278,
                               'r_wall_s': 1.9588,
                               'k_rss_mb': 983.7,
                               'r_rss_mb': 1407.8,
                               'ratio': 0.9842,
                               'rss_ratio': 0.6987,
                               'win': True},
               'single_cmp': {'k_wall_s': 5.3812,
                              'r_wall_s': 3.625,
                              'k_rss_mb': 905.0,
                              'r_rss_mb': 950.8,
                              'ratio': 1.4845,
                              'rss_ratio': 0.9518,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0748,
                               'r_wall_s': 0.1432,
                               'k_rss_mb': 157.0,
                               'r_rss_mb': 459.3,
                               'ratio': 0.5223,
                               'rss_ratio': 0.3418,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 1.4389,
                           'plain_wall_s': 1.5242,
                           'pgo_over_plain_wall': 0.944,
                           'speedup_pct': 5.6,
                           'pgo_rss_mib': 987.1,
                           'plain_rss_mib': 987.6,
                           'pgo_over_plain_rss': 0.9995},
               'note': '1,392-1,397 errors (--fast; 1,398 default; 1,399 ST, -16 vs '
                       'v0.7.16-preview.1). Wins vs ts-rattle: default 1.9278s vs 1.9588s '
                       '(0.984x). Head-to-head vs v0.7.16-preview.1: --fast -11.53% wall / -15.19% '
                       'CPU, default -10.48% wall, ST -6.06% wall (-13.2 MiB). --noCheck 0.522x '
                       '(0.342x RSS), PGO 0.944x (+5.6%).'},
 'sentry': {'files': 12957,
            'lines': 2113224,
            'tier': 'large',
            'fast': {'wall_s': 1.0391,
                     'min_wall_s': 1.0374,
                     'rss_mb': 1171.8,
                     'parse_s': 0.139,
                     'bind_s': 0.083,
                     'check_s': 0.724,
                     'non_check_s': 0.315,
                     'types': 1097743,
                     'instantiations': 1188593,
                     'errors': 6368,
                     'errors_runs': [6367, 6370, 6368],
                     'minflt_med': 244615},
            'default': {'wall_s': 1.4461,
                        'min_wall_s': 1.4364,
                        'rss_mb': 1150.8,
                        'parse_s': 0.14,
                        'bind_s': 0.083,
                        'check_s': 1.135,
                        'types': 1073679,
                        'instantiations': 1087936,
                        'errors': 6367,
                        'errors_runs': [6366, 6367, 6370],
                        'minflt_med': 252345},
            'single': {'wall_s': 4.543,
                       'min_wall_s': 4.5089,
                       'rss_mb': 1111.4,
                       'parse_s': 0.612,
                       'bind_s': 0.382,
                       'check_s': 3.425,
                       'types': 1088649,
                       'instantiations': 1124763,
                       'errors': 6384,
                       'errors_runs': [6384, 6384, 6384],
                       'minflt_med': 225902},
            'rattle_fast': {'wall_s': 1.2922,
                            'min_wall_s': 1.2662,
                            'rss_mb': 1600.3,
                            'check_s': 1.086,
                            'types': 1906550,
                            'instantiations': 5853128,
                            'errs': 1},
            'bun_default': {'rc': 1,
                            'wall_s': 4.2193,
                            'rss_mb': 1123.8,
                            'errs': 1,
                            'timeout': False},
            'default_cmp': {'k_wall_s': 1.4461,
                            'r_wall_s': 2.3529,
                            'k_rss_mb': 1150.8,
                            'r_rss_mb': 1695.1,
                            'ratio': 0.6146,
                            'rss_ratio': 0.6789,
                            'win': True},
            'single_cmp': {'k_wall_s': 4.543,
                           'r_wall_s': 6.1229,
                           'k_rss_mb': 1111.4,
                           'r_rss_mb': 1369.7,
                           'ratio': 0.742,
                           'rss_ratio': 0.8114,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.1324,
                            'r_wall_s': 0.2343,
                            'k_rss_mb': 245.8,
                            'r_rss_mb': 724.7,
                            'ratio': 0.5651,
                            'rss_ratio': 0.3392,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.0631,
                        'plain_wall_s': 1.1589,
                        'pgo_over_plain_wall': 0.9173,
                        'speedup_pct': 8.27,
                        'pgo_rss_mib': 1171.5,
                        'plain_rss_mib': 1167.5,
                        'pgo_over_plain_rss': 1.0034},
            'note': '6,367-6,370 errors (--fast; 6,366-6,370 default; 6,384 ST, -9 vs '
                    'v0.7.16-preview.1). TS2859=41 parity across all 3 modes. Wins vs ts-rattle: '
                    '--fast 1.0391s vs 1.2922s (0.804x), default 1.4461s vs 2.3529s (0.615x), ST '
                    '4.5430s vs 6.1229s (0.742x), --fast Check (0.724s vs 1.086s). Head-to-head vs '
                    'v0.7.16-preview.1: --fast -8.59% wall / -3.96% CPU, default -6.64% wall, ST '
                    '-3.13% wall (-26.1 MiB). Beats Bun 1.5.0 (2.92x faster, 1.4461s vs 4.2193s). '
                    '--noCheck 0.565x (0.339x RSS), PGO 0.917x (+8.3%).'},
 'vscode': {'files': 11014,
            'lines': 3753164,
            'tier': 'large',
            'fast': {'wall_s': 2.4625,
                     'min_wall_s': 2.4108,
                     'rss_mb': 1733.0,
                     'parse_s': 0.261,
                     'bind_s': 0.17,
                     'check_s': 1.245,
                     'non_check_s': 1.217,
                     'types': 2010127,
                     'instantiations': 1504619,
                     'errors': 8166,
                     'errors_runs': [8166, 8167, 8166],
                     'minflt_med': 442375},
            'default': {'wall_s': 3.187,
                        'min_wall_s': 2.9455,
                        'rss_mb': 1716.1,
                        'parse_s': 0.272,
                        'bind_s': 0.178,
                        'check_s': 2.195,
                        'types': 1992719,
                        'instantiations': 1442389,
                        'errors': 8170,
                        'errors_runs': [8164, 8170, 8175],
                        'minflt_med': 474224},
            'single': {'wall_s': 8.9952,
                       'min_wall_s': 8.9322,
                       'rss_mb': 1838.2,
                       'parse_s': 1.273,
                       'bind_s': 0.815,
                       'check_s': 6.761,
                       'types': 1985374,
                       'instantiations': 1371782,
                       'errors': 8153,
                       'errors_runs': [8153, 8153, 8153],
                       'minflt_med': 482610},
            'rattle_fast': {'wall_s': 2.2181,
                            'min_wall_s': 2.0835,
                            'rss_mb': 2469.9,
                            'check_s': 1.735,
                            'types': 2879356,
                            'instantiations': 3659574,
                            'errs': 0},
            'bun_default': {'rc': 0,
                            'wall_s': 2.8915,
                            'rss_mb': 1298.1,
                            'errs': 0,
                            'timeout': False},
            'default_cmp': {'k_wall_s': 3.187,
                            'r_wall_s': 3.0836,
                            'k_rss_mb': 1716.1,
                            'r_rss_mb': 2413.7,
                            'ratio': 1.0335,
                            'rss_ratio': 0.711,
                            'win': False},
            'single_cmp': {'k_wall_s': 8.9952,
                           'r_wall_s': 9.5242,
                           'k_rss_mb': 1838.2,
                           'r_rss_mb': 2206.4,
                           'ratio': 0.9445,
                           'rss_ratio': 0.8331,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.2032,
                            'r_wall_s': 0.4089,
                            'k_rss_mb': 271.7,
                            'r_rss_mb': 1439.3,
                            'ratio': 0.4969,
                            'rss_ratio': 0.1888,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.7853,
                        'plain_wall_s': 2.0443,
                        'pgo_over_plain_wall': 0.8733,
                        'speedup_pct': 12.67,
                        'pgo_rss_mib': 1731.4,
                        'plain_rss_mib': 1710.9,
                        'pgo_over_plain_rss': 1.012},
            'note': 'Largest repo (3.75M lines). 8,166-8,167 errors (--fast; 8,164-8,175 default; '
                    '8,153 ST, -30 vs v0.7.16-preview.1). Wins vs ts-rattle: ST 8.9952s vs 9.5242s '
                    '(0.945x), --fast Check (1.245s vs 1.735s). Matrix --fast rerun showed '
                    'shared-host load (2.4625s vs 2.2181s, 1.110x, load1 med 5.98); initial run '
                    'was 2.3165s vs 2.1091s (1.098x). Head-to-head vs v0.7.16-preview.1: --fast '
                    '-11.20% wall / -5.61% CPU, default -6.40% wall, ST -2.06% wall (-17.2 MiB). '
                    '--noCheck 0.497x (0.189x RSS), PGO 0.873x (+12.7%).'}}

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
                               'wall_s': 0.1817,
                               'rss_mb': 178.6,
                               'check_s': 0.117,
                               'timeout': False},
                 'tsgo': {'rc': 0,
                          'wall_s': 0.33,
                          'gc_mb': 193.6,
                          'check_s': 0.14,
                          'timeout': False}},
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
                             'wall_s': 0.6316,
                             'rss_mb': 396.6,
                             'check_s': 0.518,
                             'timeout': False},
               'tsgo': {'rc': 0,
                        'wall_s': 1.11,
                        'gc_mb': 638.4,
                        'check_s': 0.789,
                        'timeout': False}},
 'typeorm': {'tsrs-7.1.0': {'rc': 0,
                            'wall_s': 0.32,
                            'gc_mb': 352.5,
                            'check_s': 0.153,
                            'timeout': False},
             'ts-rust-0.8.0': {'rc': 0,
                               'wall_s': 0.49,
                               'gc_mb': 524.3,
                               'check_s': 0.277,
                               'timeout': False},
             'tsc-7.1.2': {'rc': 0,
                           'wall_s': 0.6968,
                           'rss_mb': 459.4,
                           'check_s': 0.432,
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
                                     'wall_s': 1.3706,
                                     'rss_mb': 776.5,
                                     'check_s': 1.138,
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
                              'wall_s': 0.9808,
                              'rss_mb': 649.4,
                              'check_s': 0.811,
                              'timeout': False},
                'tsgo': {'rc': 0,
                         'wall_s': 1.43,
                         'gc_mb': 779.9,
                         'check_s': 1.041,
                         'timeout': False}},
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
                              'wall_s': 0.8475,
                              'rss_mb': 619.7,
                              'check_s': 0.643,
                              'timeout': False},
                'tsgo': {'rc': 0,
                         'wall_s': 1.38,
                         'gc_mb': 841.9,
                         'check_s': 0.916,
                         'timeout': False}},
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
                             'wall_s': 2.251,
                             'rss_mb': 1399.1,
                             'check_s': 1.976,
                             'timeout': False},
               'tsgo': {'rc': 0,
                        'wall_s': 3.48,
                        'gc_mb': 1937.7,
                        'check_s': 2.59,
                        'timeout': False}},
 't3-web': {'tsrs-7.1.0': {'rc': 0,
                           'wall_s': 1.18,
                           'gc_mb': 946.4,
                           'check_s': 0.942,
                           'timeout': False},
            'ts-rust-0.8.0': {'rc': 0,
                              'wall_s': 2.25,
                              'gc_mb': 2024.5,
                              'check_s': 1.707,
                              'timeout': False},
            'tsc-7.1.2': {'rc': 0,
                          'wall_s': 3.4911,
                          'rss_mb': 1755.7,
                          'check_s': 2.772,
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
               'tsgo': {'rc': -9,
                        'wall_s': 22.14,
                        'gc_mb': None,
                        'check_s': None,
                        'timeout': True}},
 'sentry': {'tsrs-7.1.0': {'rc': 2,
                           'wall_s': 3.0,
                           'gc_mb': 1577.2,
                           'check_s': 2.646,
                           'timeout': False},
            'ts-rust-0.8.0': {'rc': 2,
                              'wall_s': 6.38,
                              'gc_mb': 3706.2,
                              'check_s': 5.463,
                              'timeout': False},
            'tsc-7.1.2': {'rc': 2,
                          'wall_s': 8.69,
                          'gc_mb': 2543.3,
                          'check_s': 6.825,
                          'timeout': False},
            'tsgo': {'rc': -9, 'wall_s': 22.15, 'gc_mb': None, 'check_s': None, 'timeout': True}},
 'vscode': {'tsrs-7.1.0': {'rc': 0,
                           'wall_s': 3.17,
                           'gc_mb': 1971.4,
                           'check_s': 2.558,
                           'timeout': False},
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
  'evidence': 'Direct head-to-head vs v0.7.16-preview.1 won 15/15 core cells on wall time '
              '(0.930x), 15/15 on CPU (0.931x), and 11/15 on Peak RSS — including --fast 5/5 wall '
              '(0.894x, -10.63%) & 5/5 CPU (0.896x; t3-web -13.90% wall / -19.88% CPU, t3-server '
              '-11.53% / -15.19%, vscode -11.20%, sentry -8.59%, excalidraw -7.81%), default 5/5 '
              'wall (0.929x, -7.08%), 5/5 CPU (0.922x) & 5/5 RSS (t3-server -10.48%, t3-web -7.69% '
              '/ -21.5 MiB, sentry -6.64% / -20.0 MiB, vscode -6.40% / -24.2 MiB, excalidraw '
              '-4.07%), and --singleThreaded 5/5 wall (0.970x, -3.01%) & 5/5 CPU (0.976x; '
              't3-server -6.06% / -13.2 MiB, sentry -3.13% / -26.1 MiB, t3-web -2.07%, vscode '
              '-2.06% / -17.2 MiB, excalidraw -1.66%). Against ts-rattle, --fast still trails on '
              't3-server (1.3422s vs 0.8614s, 1.558x; 5.3812s vs 3.6250s ST, 1.484x), excalidraw '
              '(0.2494s vs 0.1746s, 1.428x), and t3-web (0.6490s vs 0.5289s, 1.227x). CPU sampling '
              'profiles list instantiate_type_slow (1.91% --fast, 1.89% ST on t3-server), '
              'infer_types_dispatch (1.30%), infer_from_signature_lazy_params_slow (1.19%), and '
              'FastSharedPairCache::insert_or_get_slow (3.38% on excalidraw --fast, 2.23% on '
              't3-web --fast, 1.30% on t3-server --fast).',
  'target': 't3-server (1.558x), excalidraw (1.428x), t3-web (1.227x)'},
 {'area': 'Major throughput, startup & accuracy gains since v0.7.16-preview.1',
  'evidence': 'Shipped work-stealing parallel glob, unsorted directory hook, 16-byte '
              'WildcardStemTable, and map pre-reserves (cutting startup pre-check substantially '
              'across sentry and vscode); L1D-tagged 32-byte 2,048-slot FlowMemo with flow '
              'assignment/call caching; removed false duplicate inference memo hits and restricted '
              'infer_types_memo_try to depth 0; 64-byte cache-line-aligned 4-way SIMD '
              'LineMapU64U32 and lazy shared-only IntersectionPropStore; CLONE_VM async exit '
              'unmapper (0 zombies; deterministic check modes match identically); FlatMapU32 '
              'in-progress property and Pick/Omit indexing, interface keyof memo, and exact 16 KiB '
              'lock-free privacy table; u32 memo_walk_seq with overflow context memo enabled; '
              'opt.narenas jemalloc query fix eliminating stranded arena pinning; flattened '
              '.merged mapper chains, reordered 24-byte FlowSkipEntry cache-line layout, and '
              'UnionLongCache; FactsInWork convoy wait tuning with direct 1-hop '
              'resolved_import_pairs; and 66 false-positive real-world diagnostics resolved across '
              '11 repos (typeorm -6, playwright -5, t3-server -16, sentry -9, vscode -30). default '
              'improved to 8/11 wall wins (0.886x, 10/11 CPU 0.753x, 9/11 RSS 0.804x), --fast '
              'doubled from 2/11 to 4/11 wall wins (1.130x, 8/11 CPU 0.885x), and --singleThreaded '
              'improved to 0.950x geomean wall (8/11) & 8/11 RSS (0.940x).',
  'target': 'default 0.886x (8/11), --fast 1.130x (4/11), ST 0.950x (8/11), -66 false positives'},
 {'area': '500-case TypeScript conformance & real-world diagnostics',
  'evidence': 'The 500-case conformance suite matches 490/500 (98.0%, 10 diffs) against ts-rust '
              '(TypeScript 7.2-dev) and 488/500 (97.6%, 12 diffs) against tsc 7.1.2, with 0 '
              'crashes and 0 timeouts. The two baseline-only differences '
              '(controlFlowNullishCoalescingFalsyLeft.ts#check and '
              'reactJsxReactResolvedNodeNext.tsx#check) match ts-rust. t3-web parallel TS2859 is '
              'resolved (0/38 recorded parallel runs: 0/6 matrix, 0/10 --fast repeat, 0/10 default '
              'repeat, 0/12 head-to-head vs v0.7.16-preview.1; 0/47 including --singleThreaded). '
              'trpc-server stays at 0 errors across all 3 modes; typeorm ST dropped to 195 (-6), '
              'playwright ST to 351 (-5), t3-server ST to 1,399 (-16), sentry ST to 6,384 (-9, '
              'TS2859=41 parity across all 3 modes), and vscode ST to 8,153 (-30).',
  'target': 'remaining 10 corpus diffs vs ts-rust, sentry TS2859=41 and real-world diagnostics'},
 {'area': 'Shared-host load disclosure, GC collector progress & OS overhead',
  'evidence': 'All 33 matrix cells ran on a shared host (load1 range 0.96..7.23, med 2.43; extra '
              'checks 2.09 -> 2.66; head-to-head 2.66 -> 1.57). One spiked cell was rerun once '
              '(initial raw rounds preserved): vscode --fast (spread K=9.4% R=39.0%; initial '
              'K=[2.228, 2.4454, 2.3165]s, R=[2.9103, 2.087, 2.1091]s, load1=[3.8, 4.3, '
              '4.84]/[3.26, 3.8, 4.3]; rerun 2.4625s vs 2.2181s, 1.110x, load1 med 5.98). Direct '
              'head-to-head vs v0.7.16-preview.1 on vscode --fast improved -11.20% wall / -5.61% '
              'CPU (1.7531s vs 1.9742s, load1 3.41). CPU sampling profiles list libc:sem_trywait '
              'at 1.94%-4.53%, libc:syscall at 1.01%-1.73%, libc:[internal] at 2.90%-5.84%, '
              'jemalloc:[internal] at 0.80%-1.71%, and FastSharedPairCache::insert_or_get_slow at '
              '3.38% on excalidraw --fast and 2.23% on t3-web --fast. A -gc boehm parallel-mark '
              'collector issue remains open for investigation (progress: g_scc_plan_registry GC '
              'root fix added alongside existing CallArgCache, SharedSet/SharedPairShardCold, and '
              'UnmanagedPtrStrU8Set scanning; release binaries use -gc none + jemalloc).',
  'target': 'shared pair cache overhead, syscall/semaphore overhead, -gc boehm parallel-mark '
            'investigation'}]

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
        commit = "5f3b7f3"
        snap_date = "2027-01-02"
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
        "snapshot_label": "v0.7.17-preview.1 · Verified 11-Repo Snapshot (PGO + ThinLTO, -gc none + jemalloc)",
        "snapshot": f"main @ {commit}",
        "snapshot_date": snap_date,
        "commit": commit,
        "v_version": v_version,
        "methodology_note": (
            f"Verified 33-cell benchmark matrix at {commit} (v0.7.17-preview.1, {snap_date}, {v_version}, clang 23.1.7; "
            "profile-guided optimization trained on 7 separate repositories across 14 clean runs + Clang ThinLTO, -no-bounds-checking -gc none -ljemalloc). "
            "All 11 repos ran 1 warmup + 3 counterbalanced rounds via os.wait4 on AMD Ryzen 9 5900X "
            "(shared host load1 range 0.96..7.23, med 2.43; extra checks 2.09 -> 2.66; head-to-head 2.66 -> 1.57). "
            "Transparency notes: one spiked cell was rerun once (initial vscode --fast spread K=9.4% R=39.0%, "
            "K=[2.228, 2.4454, 2.3165]s, R=[2.9103, 2.087, 2.1091]s, load1=[3.8, 4.3, 4.84]/[3.26, 3.8, 4.3]; "
            "rerun vscode --fast 2.4625s vs 2.2181s, 1.110x, load1 med 5.98; "
            "direct head-to-head vs v0.7.16-preview.1 improved -11.20% wall / -5.61% CPU at load1 3.41); "
            "t3-web parallel TS2859 is resolved (0/38 recorded parallel runs: 0/6 matrix, 0/10 --fast repeat, 0/10 default repeat, 0/12 head-to-head); "
            "sentry keeps TS2859=41 parity across all 3 modes; -66 false-positive diagnostics resolved across the 11 repos; "
            "a -gc boehm parallel-mark collector issue remains open "
            "(progress: g_scc_plan_registry GC root fix alongside CallArgCache, SharedSet/SharedPairShardCold, and UnmanagedPtrStrU8Set scanning; release builds use -gc none + jemalloc). "
            "Live rivals: ts-rattle (7.2.0-dev.20261208.1), Bun 1.5.0 (default, 6/11 wall wins 0.826x, 11/11 CPU 0.430x), "
            "and tsc 7.1.2 (8 smaller repos inside 2.5 GiB cap: 8/8 default 0.286x wall / 0.490x RSS, 8/8 ST 0.349x wall / 0.556x RSS; "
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
            "tag": "v0.7.17-preview.1",
            "url": "https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.17-preview.1",
            "asset": "kestrel-v0.7.17-preview.1-linux-x86_64.tar.gz",
            "asset_url": "https://github.com/ulises-jeremias/kestrel/releases/download/v0.7.17-preview.1/kestrel-v0.7.17-preview.1-linux-x86_64.tar.gz",
            "binary_bytes": 7823168,
            "binary_sha256": "ebddf71b8376f3b5a61bf173277c3da2fbb26e72ce7b6daeecf99e87394fafd8",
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
