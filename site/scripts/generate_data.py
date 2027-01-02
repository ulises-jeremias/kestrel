#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads live benchmark JSON via --audit <path> when supplied, or full suite
results from bench/results/**/result.json when schema-compatible. Otherwise
emits the verified d7b9c1b (2027-01-02, v0.7.18-preview.1) benchmark snapshot compiled with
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

PROJECT_NOTES = {'trpc-server': '0 errors across all 3 modes (TS2307=0). Wins vs ts-rattle: --fast 0.0579s vs '
                '0.0666s (0.869x), default 0.0624s vs 0.0687s (0.908x), ST 0.1321s vs 0.1583s '
                '(0.835x), --fast Check (0.029s vs 0.032s). Initial --fast run spiked on ts-rattle '
                '(R=29.2% spread, [0.0598, 0.0661, 0.0791]s, load1=0.80); rerun preserved. Beats '
                'Bun 1.5.0 (0.0624s vs 0.1258s, 0.496x). Beats tsc 7.1.2 (0.1718s, 0.363x). '
                '--noCheck 0.511x (0.600x RSS), PGO 0.948x (+5.2%).',
 't3-shared': '9 errors across all 3 modes. Wins vs ts-rattle: default 0.1399s vs 0.1936s '
              '(0.723x), ST 0.3577s vs 0.3707s (0.965x). Beats Bun 1.5.0 (0.1399s vs 0.2024s, '
              '0.691x). Beats tsc 7.1.2 (0.6099s, 0.229x). --noCheck 0.511x (0.576x RSS), PGO '
              '0.939x (+6.1%).',
 'typeorm': '188 errors (--fast; 188 default; 195 ST). Wins vs ts-rattle: default 0.2169s vs '
            '0.2227s (0.974x), ST 0.6045s vs 0.6975s (0.867x), --fast Check (0.109s vs 0.116s). '
            'Beats Bun 1.5.0 (0.2169s vs 0.2377s, 0.912x). Beats tsc 7.1.2 (0.6888s, 0.315x). '
            '--noCheck 0.412x (0.504x RSS), PGO 0.927x (+7.3%).',
 't3-client-runtime': '632 errors across all 3 modes. Wins vs ts-rattle: default 0.2621s vs '
                      '0.4108s (0.638x). Beats Bun 1.5.0 (0.2621s vs 0.4871s, 0.538x). Beats tsc '
                      '7.1.2 (1.2523s, 0.209x). --noCheck 0.496x (0.475x RSS), PGO 0.926x (+7.4%).',
 'excalidraw': '461-462 errors (--fast; 452 default; 469 ST, +1 vs v0.7.17-preview.1). ASan+UBSan '
               'clean in --fast and --singleThreaded on default 8 MiB stack. Wins vs ts-rattle: '
               'default 0.2777s vs 0.2961s (0.938x), ST 0.6312s vs 0.7324s (0.862x). H2H vs '
               'v0.7.17-preview.1: --fast -14.00% wall, default -21.60% wall, ST -4.92% wall. '
               'Beats Bun 1.5.0 (0.2777s vs 0.3514s, 0.790x). Beats tsc 7.1.2 (0.9245s, 0.300x). '
               '--noCheck 0.525x (0.484x RSS), PGO 0.925x (+7.5%).',
 'playwright': '348-351 errors (--fast; 351-353 default; 351 ST). Wins vs ts-rattle: default '
               '0.2276s vs 0.2754s (0.826x), ST 0.5682s vs 0.6782s (0.838x), --fast Check (0.122s '
               'vs 0.130s). Beats Bun 1.5.0 (0.2276s vs 0.3222s, 0.706x). Beats tsc 7.1.2 '
               '(0.7733s, 0.294x). --noCheck 0.554x (0.536x RSS), PGO 0.943x (+5.7%).',
 't3-mobile': '943 errors (--fast; 943-945 default; 943 ST). Wins vs ts-rattle: default 0.5487s vs '
              '0.6999s (0.784x), ST 1.2303s vs 1.3309s (0.924x), --fast Check (0.225s vs 0.231s). '
              '--fast near-tie vs ts-rattle (0.3355s vs 0.3349s, 1.002x). Beats tsc 7.1.2 '
              '(2.1471s, 0.256x). --noCheck 0.541x (0.401x RSS), PGO 0.969x (+3.1%).',
 't3-web': '1,756-1,759 errors (--fast; 1,756-1,759 default; 1,760 ST). Parallel TS2859 resolved: '
           '0/38 recorded parallel runs (0/48 incl. ST). Wins vs ts-rattle: default 0.9585s vs '
           '1.0231s (0.937x), ST 1.9614s vs 2.1487s (0.913x). H2H vs v0.7.17-preview.1: --fast '
           '-2.04% wall, default -18.78% wall, ST -5.66% wall. Beats tsc 7.1.2 (3.2099s, 0.299x). '
           '--noCheck 0.512x (0.339x RSS), PGO 0.926x (+7.4%).',
 't3-server': '1,393-1,397 errors (--fast; 1,398 default; 1,399 ST). Wins vs ts-rattle: default '
              '1.8677s vs 1.9362s (0.965x). H2H vs v0.7.17-preview.1: --fast +2.60% wall, default '
              '-0.57% wall, ST +0.32% wall. --noCheck 0.580x (0.347x RSS), PGO 0.928x (+7.2%).',
 'sentry': '6,378-6,382 errors (--fast; 6,375-6,378 default; 6,375 ST, -9 vs v0.7.17-preview.1). '
           'TS2859=41 parity across all 3 modes. Wins vs ts-rattle: --fast 1.0323s vs 1.3442s '
           '(0.768x), default 1.4228s vs 2.3209s (0.613x), ST 4.4317s vs 6.1405s (0.722x), --fast '
           'Check (0.691s vs 1.079s). H2H vs v0.7.17-preview.1: --fast -1.48% wall, default -1.53% '
           'wall, ST -0.86% wall. Beats Bun 1.5.0 (1.4228s vs 4.6017s, 0.309x). --noCheck 0.567x '
           '(0.340x RSS), PGO 0.911x (+8.9%).',
 'vscode': 'Largest repo (3.75M lines). 8,161-8,168 errors (--fast; 8,160-8,172 default; 8,153 '
           'ST). Wins vs ts-rattle: --fast 1.8447s vs 2.0573s (0.897x), default 2.7699s vs 2.8275s '
           '(0.980x), ST 9.0098s vs 9.4503s (0.953x), --fast Check (1.249s vs 1.474s). H2H vs '
           'v0.7.17-preview.1: --fast +1.56% wall, default -1.21% wall, ST -0.25% wall. --noCheck '
           '0.498x (0.194x RSS), PGO 0.897x (+10.3%).'}

# Verified snapshot at d7b9c1b (2027-01-02, v0.7.18-preview.1, V 0.5.3 f6e6698, clang 23.1.7)
# 11 repos x 3 modes + --fast --noCheck + PGO vs plain ThinLTO (1 warmup + 3 counterbalanced rounds, os.wait4)
CURRENT_SNAPSHOT = {'trpc-server': {'files': 944,
                 'lines': 210271,
                 'tier': 'medium',
                 'fast': {'wall_s': 0.0579,
                          'min_wall_s': 0.0561,
                          'rss_mb': 163.6,
                          'parse_s': 0.013,
                          'bind_s': 0.005,
                          'check_s': 0.029,
                          'non_check_s': 0.029,
                          'types': 46095,
                          'instantiations': 74153,
                          'errors': 0,
                          'errors_runs': [0, 0, 0],
                          'minflt_med': 15175},
                 'default': {'wall_s': 0.0624,
                             'min_wall_s': 0.0615,
                             'rss_mb': 141.7,
                             'parse_s': 0.013,
                             'bind_s': 0.005,
                             'check_s': 0.037,
                             'types': 45455,
                             'instantiations': 71686,
                             'errors': 0,
                             'errors_runs': [0, 0, 0],
                             'minflt_med': 13761},
                 'single': {'wall_s': 0.1321,
                            'min_wall_s': 0.1318,
                            'rss_mb': 112.5,
                            'parse_s': 0.043,
                            'bind_s': 0.02,
                            'check_s': 0.061,
                            'types': 45572,
                            'instantiations': 63202,
                            'errors': 0,
                            'errors_runs': [0, 0, 0],
                            'minflt_med': 4401},
                 'rattle_fast': {'wall_s': 0.0666,
                                 'min_wall_s': 0.0607,
                                 'rss_mb': 125.4,
                                 'check_s': 0.032,
                                 'types': 73129,
                                 'instantiations': 244644,
                                 'errs': 0},
                 'bun_default': {'rc': 0,
                                 'wall_s': 0.1258,
                                 'rss_mb': 116.5,
                                 'errs': 0,
                                 'timeout': False},
                 'default_cmp': {'k_wall_s': 0.0624,
                                 'r_wall_s': 0.0687,
                                 'k_rss_mb': 141.7,
                                 'r_rss_mb': 135.0,
                                 'ratio': 0.9083,
                                 'rss_ratio': 1.0496,
                                 'win': True},
                 'single_cmp': {'k_wall_s': 0.1321,
                                'r_wall_s': 0.1583,
                                'k_rss_mb': 112.5,
                                'r_rss_mb': 105.0,
                                'ratio': 0.8345,
                                'rss_ratio': 1.0714,
                                'win': True},
                 'nocheck_cmp': {'k_wall_s': 0.0179,
                                 'r_wall_s': 0.035,
                                 'k_rss_mb': 62.9,
                                 'r_rss_mb': 104.8,
                                 'ratio': 0.5114,
                                 'rss_ratio': 0.6002,
                                 'win': True},
                 'pgo_cmp': {'pgo_wall_s': 0.0585,
                             'plain_wall_s': 0.0617,
                             'pgo_over_plain_wall': 0.9481,
                             'speedup_pct': 5.19,
                             'pgo_rss_mib': 161.1,
                             'plain_rss_mib': 160.4,
                             'pgo_over_plain_rss': 1.0044},
                 'note': '0 errors across all 3 modes (TS2307=0). Wins vs ts-rattle: --fast '
                         '0.0579s vs 0.0666s (0.869x), default 0.0624s vs 0.0687s (0.908x), ST '
                         '0.1321s vs 0.1583s (0.835x), --fast Check (0.029s vs 0.032s). Initial '
                         '--fast run spiked on ts-rattle (R=29.2% spread, [0.0598, 0.0661, '
                         '0.0791]s, load1=0.80); rerun preserved. Beats Bun 1.5.0 (0.0624s vs '
                         '0.1258s, 0.496x). Beats tsc 7.1.2 (0.1718s, 0.363x). --noCheck 0.511x '
                         '(0.600x RSS), PGO 0.948x (+5.2%).'},
 't3-shared': {'files': 781,
               'lines': 432149,
               'tier': 't3',
               'fast': {'wall_s': 0.1178,
                        'min_wall_s': 0.1151,
                        'rss_mb': 253.7,
                        'parse_s': 0.016,
                        'bind_s': 0.007,
                        'check_s': 0.088,
                        'non_check_s': 0.03,
                        'types': 193487,
                        'instantiations': 579589,
                        'errors': 9,
                        'errors_runs': [9, 9, 9],
                        'minflt_med': 22426},
               'default': {'wall_s': 0.1399,
                           'min_wall_s': 0.138,
                           'rss_mb': 226.0,
                           'parse_s': 0.017,
                           'bind_s': 0.008,
                           'check_s': 0.107,
                           'types': 186959,
                           'instantiations': 496144,
                           'errors': 9,
                           'errors_runs': [9, 9, 9],
                           'minflt_med': 19468},
               'single': {'wall_s': 0.3577,
                          'min_wall_s': 0.3571,
                          'rss_mb': 171.6,
                          'parse_s': 0.055,
                          'bind_s': 0.026,
                          'check_s': 0.272,
                          'types': 186473,
                          'instantiations': 485227,
                          'errors': 9,
                          'errors_runs': [9, 9, 9],
                          'minflt_med': 10137},
               'rattle_fast': {'wall_s': 0.1062,
                               'min_wall_s': 0.1051,
                               'rss_mb': 217.3,
                               'check_s': 0.07,
                               'types': 198448,
                               'instantiations': 811388,
                               'errs': 0},
               'bun_default': {'rc': 0,
                               'wall_s': 0.2024,
                               'rss_mb': 177.8,
                               'errs': 0,
                               'timeout': False},
               'default_cmp': {'k_wall_s': 0.1399,
                               'r_wall_s': 0.1936,
                               'k_rss_mb': 226.0,
                               'r_rss_mb': 253.1,
                               'ratio': 0.7226,
                               'rss_ratio': 0.8929,
                               'win': True},
               'single_cmp': {'k_wall_s': 0.3577,
                              'r_wall_s': 0.3707,
                              'k_rss_mb': 171.6,
                              'r_rss_mb': 182.7,
                              'ratio': 0.9649,
                              'rss_ratio': 0.9392,
                              'win': True},
               'nocheck_cmp': {'k_wall_s': 0.0188,
                               'r_wall_s': 0.0368,
                               'k_rss_mb': 71.4,
                               'r_rss_mb': 124.0,
                               'ratio': 0.5109,
                               'rss_ratio': 0.5758,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.1195,
                           'plain_wall_s': 0.1273,
                           'pgo_over_plain_wall': 0.9387,
                           'speedup_pct': 6.13,
                           'pgo_rss_mib': 252.4,
                           'plain_rss_mib': 249.1,
                           'pgo_over_plain_rss': 1.0132},
               'note': '9 errors across all 3 modes. Wins vs ts-rattle: default 0.1399s vs 0.1936s '
                       '(0.723x), ST 0.3577s vs 0.3707s (0.965x). Beats Bun 1.5.0 (0.1399s vs '
                       '0.2024s, 0.691x). Beats tsc 7.1.2 (0.6099s, 0.229x). --noCheck 0.511x '
                       '(0.576x RSS), PGO 0.939x (+6.1%).'},
 'typeorm': {'files': 3568,
             'lines': 386097,
             'tier': 'medium',
             'fast': {'wall_s': 0.1741,
                      'min_wall_s': 0.1611,
                      'rss_mb': 306.7,
                      'parse_s': 0.026,
                      'bind_s': 0.016,
                      'check_s': 0.109,
                      'non_check_s': 0.065,
                      'types': 228111,
                      'instantiations': 362381,
                      'errors': 188,
                      'errors_runs': [188, 188, 188],
                      'minflt_med': 27870},
             'default': {'wall_s': 0.2169,
                         'min_wall_s': 0.2145,
                         'rss_mb': 276.7,
                         'parse_s': 0.025,
                         'bind_s': 0.016,
                         'check_s': 0.152,
                         'types': 218767,
                         'instantiations': 336711,
                         'errors': 188,
                         'errors_runs': [188, 188, 188],
                         'minflt_med': 26217},
             'single': {'wall_s': 0.6045,
                        'min_wall_s': 0.5984,
                        'rss_mb': 217.1,
                        'parse_s': 0.09,
                        'bind_s': 0.065,
                        'check_s': 0.411,
                        'types': 211952,
                        'instantiations': 319842,
                        'errors': 195,
                        'errors_runs': [195, 195, 195],
                        'minflt_med': 11845},
             'rattle_fast': {'wall_s': 0.1666,
                             'min_wall_s': 0.1647,
                             'rss_mb': 253.7,
                             'check_s': 0.116,
                             'types': 175823,
                             'instantiations': 313954,
                             'errs': 0},
             'bun_default': {'rc': 0,
                             'wall_s': 0.2377,
                             'rss_mb': 171.0,
                             'errs': 0,
                             'timeout': False},
             'default_cmp': {'k_wall_s': 0.2169,
                             'r_wall_s': 0.2227,
                             'k_rss_mb': 276.7,
                             'r_rss_mb': 257.3,
                             'ratio': 0.974,
                             'rss_ratio': 1.0754,
                             'win': True},
             'single_cmp': {'k_wall_s': 0.6045,
                            'r_wall_s': 0.6975,
                            'k_rss_mb': 217.1,
                            'r_rss_mb': 217.1,
                            'ratio': 0.8667,
                            'rss_ratio': 1.0,
                            'win': True},
             'nocheck_cmp': {'k_wall_s': 0.0355,
                             'r_wall_s': 0.0862,
                             'k_rss_mb': 90.1,
                             'r_rss_mb': 178.7,
                             'ratio': 0.4118,
                             'rss_ratio': 0.5042,
                             'win': True},
             'pgo_cmp': {'pgo_wall_s': 0.1783,
                         'plain_wall_s': 0.1923,
                         'pgo_over_plain_wall': 0.9272,
                         'speedup_pct': 7.28,
                         'pgo_rss_mib': 303.4,
                         'plain_rss_mib': 304.0,
                         'pgo_over_plain_rss': 0.998},
             'note': '188 errors (--fast; 188 default; 195 ST). Wins vs ts-rattle: default 0.2169s '
                     'vs 0.2227s (0.974x), ST 0.6045s vs 0.6975s (0.867x), --fast Check (0.109s vs '
                     '0.116s). Beats Bun 1.5.0 (0.2169s vs 0.2377s, 0.912x). Beats tsc 7.1.2 '
                     '(0.6888s, 0.315x). --noCheck 0.412x (0.504x RSS), PGO 0.927x (+7.3%).'},
 't3-client-runtime': {'files': 1398,
                       'lines': 480224,
                       'tier': 't3',
                       'fast': {'wall_s': 0.2179,
                                'min_wall_s': 0.2031,
                                'rss_mb': 300.9,
                                'parse_s': 0.02,
                                'bind_s': 0.009,
                                'check_s': 0.158,
                                'non_check_s': 0.06,
                                'types': 306959,
                                'instantiations': 685482,
                                'errors': 632,
                                'errors_runs': [632, 632, 632],
                                'minflt_med': 32081},
                       'default': {'wall_s': 0.2621,
                                   'min_wall_s': 0.2611,
                                   'rss_mb': 274.7,
                                   'parse_s': 0.021,
                                   'bind_s': 0.01,
                                   'check_s': 0.218,
                                   'types': 297231,
                                   'instantiations': 631415,
                                   'errors': 632,
                                   'errors_runs': [632, 632, 632],
                                   'minflt_med': 28921},
                       'single': {'wall_s': 0.7427,
                                  'min_wall_s': 0.7423,
                                  'rss_mb': 229.9,
                                  'parse_s': 0.074,
                                  'bind_s': 0.04,
                                  'check_s': 0.627,
                                  'types': 292796,
                                  'instantiations': 597225,
                                  'errors': 632,
                                  'errors_runs': [632, 632, 632],
                                  'minflt_med': 15564},
                       'rattle_fast': {'wall_s': 0.2005,
                                       'min_wall_s': 0.1969,
                                       'rss_mb': 311.1,
                                       'check_s': 0.157,
                                       'types': 326877,
                                       'instantiations': 2849988,
                                       'errs': 0},
                       'bun_default': {'rc': 0,
                                       'wall_s': 0.4871,
                                       'rss_mb': 239.0,
                                       'errs': 0,
                                       'timeout': False},
                       'default_cmp': {'k_wall_s': 0.2621,
                                       'r_wall_s': 0.4108,
                                       'k_rss_mb': 274.7,
                                       'r_rss_mb': 441.1,
                                       'ratio': 0.638,
                                       'rss_ratio': 0.6228,
                                       'win': True},
                       'single_cmp': {'k_wall_s': 0.7427,
                                      'r_wall_s': 0.7155,
                                      'k_rss_mb': 229.9,
                                      'r_rss_mb': 260.8,
                                      'ratio': 1.038,
                                      'rss_ratio': 0.8815,
                                      'win': False},
                       'nocheck_cmp': {'k_wall_s': 0.0239,
                                       'r_wall_s': 0.0482,
                                       'k_rss_mb': 72.4,
                                       'r_rss_mb': 152.3,
                                       'ratio': 0.4959,
                                       'rss_ratio': 0.4754,
                                       'win': True},
                       'pgo_cmp': {'pgo_wall_s': 0.2189,
                                   'plain_wall_s': 0.2364,
                                   'pgo_over_plain_wall': 0.926,
                                   'speedup_pct': 7.4,
                                   'pgo_rss_mib': 300.0,
                                   'plain_rss_mib': 297.8,
                                   'pgo_over_plain_rss': 1.0074},
                       'note': '632 errors across all 3 modes. Wins vs ts-rattle: default 0.2621s '
                               'vs 0.4108s (0.638x). Beats Bun 1.5.0 (0.2621s vs 0.4871s, 0.538x). '
                               'Beats tsc 7.1.2 (1.2523s, 0.209x). --noCheck 0.496x (0.475x RSS), '
                               'PGO 0.926x (+7.4%).'},
 'excalidraw': {'files': 1504,
                'lines': 449971,
                'tier': 'medium',
                'fast': {'wall_s': 0.2148,
                         'min_wall_s': 0.2127,
                         'rss_mb': 319.7,
                         'parse_s': 0.025,
                         'bind_s': 0.012,
                         'check_s': 0.162,
                         'non_check_s': 0.053,
                         'types': 156175,
                         'instantiations': 140662,
                         'errors': 461,
                         'errors_runs': [462, 461, 461],
                         'minflt_med': 27069},
                'default': {'wall_s': 0.2777,
                            'min_wall_s': 0.2746,
                            'rss_mb': 300.0,
                            'parse_s': 0.024,
                            'bind_s': 0.012,
                            'check_s': 0.221,
                            'types': 150543,
                            'instantiations': 124640,
                            'errors': 452,
                            'errors_runs': [452, 452, 452],
                            'minflt_med': 23171},
                'single': {'wall_s': 0.6312,
                           'min_wall_s': 0.6251,
                           'rss_mb': 251.5,
                           'parse_s': 0.089,
                           'bind_s': 0.05,
                           'check_s': 0.473,
                           'types': 146284,
                           'instantiations': 109758,
                           'errors': 469,
                           'errors_runs': [469, 469, 469],
                           'minflt_med': 9986},
                'rattle_fast': {'wall_s': 0.1796,
                                'min_wall_s': 0.1748,
                                'rss_mb': 287.5,
                                'check_s': 0.131,
                                'types': 213574,
                                'instantiations': 543387,
                                'errs': 0},
                'bun_default': {'rc': 0,
                                'wall_s': 0.3514,
                                'rss_mb': 234.9,
                                'errs': 0,
                                'timeout': False},
                'default_cmp': {'k_wall_s': 0.2777,
                                'r_wall_s': 0.2961,
                                'k_rss_mb': 300.0,
                                'r_rss_mb': 319.3,
                                'ratio': 0.9379,
                                'rss_ratio': 0.9396,
                                'win': True},
                'single_cmp': {'k_wall_s': 0.6312,
                               'r_wall_s': 0.7324,
                               'k_rss_mb': 251.5,
                               'r_rss_mb': 241.0,
                               'ratio': 0.8618,
                               'rss_ratio': 1.0436,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0266,
                                'r_wall_s': 0.0507,
                                'k_rss_mb': 79.5,
                                'r_rss_mb': 164.3,
                                'ratio': 0.5247,
                                'rss_ratio': 0.4839,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2133,
                            'plain_wall_s': 0.2305,
                            'pgo_over_plain_wall': 0.9254,
                            'speedup_pct': 7.46,
                            'pgo_rss_mib': 317.1,
                            'plain_rss_mib': 316.7,
                            'pgo_over_plain_rss': 1.0013},
                'note': '461-462 errors (--fast; 452 default; 469 ST, +1 vs v0.7.17-preview.1). '
                        'ASan+UBSan clean in --fast and --singleThreaded on default 8 MiB stack. '
                        'Wins vs ts-rattle: default 0.2777s vs 0.2961s (0.938x), ST 0.6312s vs '
                        '0.7324s (0.862x). H2H vs v0.7.17-preview.1: --fast -14.00% wall, default '
                        '-21.60% wall, ST -4.92% wall. Beats Bun 1.5.0 (0.2777s vs 0.3514s, '
                        '0.790x). Beats tsc 7.1.2 (0.9245s, 0.300x). --noCheck 0.525x (0.484x '
                        'RSS), PGO 0.925x (+7.5%).'},
 'playwright': {'files': 1527,
                'lines': 586655,
                'tier': 'medium',
                'fast': {'wall_s': 0.1858,
                         'min_wall_s': 0.1834,
                         'rss_mb': 350.0,
                         'parse_s': 0.031,
                         'bind_s': 0.016,
                         'check_s': 0.122,
                         'non_check_s': 0.064,
                         'types': 222991,
                         'instantiations': 281802,
                         'errors': 351,
                         'errors_runs': [348, 351, 351],
                         'minflt_med': 27898},
                'default': {'wall_s': 0.2276,
                            'min_wall_s': 0.2265,
                            'rss_mb': 330.3,
                            'parse_s': 0.031,
                            'bind_s': 0.015,
                            'check_s': 0.162,
                            'types': 216079,
                            'instantiations': 253916,
                            'errors': 351,
                            'errors_runs': [351, 353, 351],
                            'minflt_med': 25622},
                'single': {'wall_s': 0.5682,
                           'min_wall_s': 0.5678,
                           'rss_mb': 286.2,
                           'parse_s': 0.101,
                           'bind_s': 0.059,
                           'check_s': 0.388,
                           'types': 211685,
                           'instantiations': 221107,
                           'errors': 351,
                           'errors_runs': [351, 351, 351],
                           'minflt_med': 13051},
                'rattle_fast': {'wall_s': 0.1794,
                                'min_wall_s': 0.1764,
                                'rss_mb': 321.4,
                                'check_s': 0.13,
                                'types': 352136,
                                'instantiations': 591506,
                                'errs': 0},
                'bun_default': {'rc': 0,
                                'wall_s': 0.3222,
                                'rss_mb': 256.1,
                                'errs': 0,
                                'timeout': False},
                'default_cmp': {'k_wall_s': 0.2276,
                                'r_wall_s': 0.2754,
                                'k_rss_mb': 330.3,
                                'r_rss_mb': 361.9,
                                'ratio': 0.8264,
                                'rss_ratio': 0.9127,
                                'win': True},
                'single_cmp': {'k_wall_s': 0.5682,
                               'r_wall_s': 0.6782,
                               'k_rss_mb': 286.2,
                               'r_rss_mb': 268.8,
                               'ratio': 0.8378,
                               'rss_ratio': 1.0647,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0312,
                                'r_wall_s': 0.0563,
                                'k_rss_mb': 100.8,
                                'r_rss_mb': 188.1,
                                'ratio': 0.5542,
                                'rss_ratio': 0.5359,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.1859,
                            'plain_wall_s': 0.1972,
                            'pgo_over_plain_wall': 0.9427,
                            'speedup_pct': 5.73,
                            'pgo_rss_mib': 349.7,
                            'plain_rss_mib': 351.8,
                            'pgo_over_plain_rss': 0.994},
                'note': '348-351 errors (--fast; 351-353 default; 351 ST). Wins vs ts-rattle: '
                        'default 0.2276s vs 0.2754s (0.826x), ST 0.5682s vs 0.6782s (0.838x), '
                        '--fast Check (0.122s vs 0.130s). Beats Bun 1.5.0 (0.2276s vs 0.3222s, '
                        '0.706x). Beats tsc 7.1.2 (0.7733s, 0.294x). --noCheck 0.554x (0.536x '
                        'RSS), PGO 0.943x (+5.7%).'},
 't3-mobile': {'files': 3893,
               'lines': 878179,
               'tier': 't3',
               'fast': {'wall_s': 0.3355,
                        'min_wall_s': 0.324,
                        'rss_mb': 491.0,
                        'parse_s': 0.049,
                        'bind_s': 0.025,
                        'check_s': 0.225,
                        'non_check_s': 0.111,
                        'types': 424463,
                        'instantiations': 836249,
                        'errors': 943,
                        'errors_runs': [943, 943, 943],
                        'minflt_med': 41542},
               'default': {'wall_s': 0.5487,
                           'min_wall_s': 0.5395,
                           'rss_mb': 470.9,
                           'parse_s': 0.052,
                           'bind_s': 0.026,
                           'check_s': 0.422,
                           'types': 423439,
                           'instantiations': 806906,
                           'errors': 943,
                           'errors_runs': [943, 943, 945],
                           'minflt_med': 38542},
               'single': {'wall_s': 1.2303,
                          'min_wall_s': 1.2176,
                          'rss_mb': 423.8,
                          'parse_s': 0.185,
                          'bind_s': 0.106,
                          'check_s': 0.915,
                          'types': 399659,
                          'instantiations': 722454,
                          'errors': 943,
                          'errors_runs': [943, 943, 943],
                          'minflt_med': 22583},
               'rattle_fast': {'wall_s': 0.3349,
                               'min_wall_s': 0.324,
                               'rss_mb': 525.7,
                               'check_s': 0.231,
                               'types': 535662,
                               'instantiations': 3229904,
                               'errs': 0},
               'bun_default': {'rc': 0,
                               'wall_s': 0.5464,
                               'rss_mb': 406.2,
                               'errs': 0,
                               'timeout': False},
               'default_cmp': {'k_wall_s': 0.5487,
                               'r_wall_s': 0.6999,
                               'k_rss_mb': 470.9,
                               'r_rss_mb': 744.8,
                               'ratio': 0.784,
                               'rss_ratio': 0.6323,
                               'win': True},
               'single_cmp': {'k_wall_s': 1.2303,
                              'r_wall_s': 1.3309,
                              'k_rss_mb': 423.8,
                              'r_rss_mb': 448.9,
                              'ratio': 0.9244,
                              'rss_ratio': 0.9441,
                              'win': True},
               'nocheck_cmp': {'k_wall_s': 0.0538,
                               'r_wall_s': 0.0995,
                               'k_rss_mb': 115.6,
                               'r_rss_mb': 288.4,
                               'ratio': 0.5407,
                               'rss_ratio': 0.4008,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.3322,
                           'plain_wall_s': 0.3428,
                           'pgo_over_plain_wall': 0.9691,
                           'speedup_pct': 3.09,
                           'pgo_rss_mib': 476.6,
                           'plain_rss_mib': 475.3,
                           'pgo_over_plain_rss': 1.0027},
               'note': '943 errors (--fast; 943-945 default; 943 ST). Wins vs ts-rattle: default '
                       '0.5487s vs 0.6999s (0.784x), ST 1.2303s vs 1.3309s (0.924x), --fast Check '
                       '(0.225s vs 0.231s). --fast near-tie vs ts-rattle (0.3355s vs 0.3349s, '
                       '1.002x). Beats tsc 7.1.2 (2.1471s, 0.256x). --noCheck 0.541x (0.401x RSS), '
                       'PGO 0.969x (+3.1%).'},
 't3-web': {'files': 5396,
            'lines': 1234716,
            'tier': 'large',
            'fast': {'wall_s': 0.6053,
                     'min_wall_s': 0.5867,
                     'rss_mb': 703.0,
                     'parse_s': 0.076,
                     'bind_s': 0.039,
                     'check_s': 0.436,
                     'non_check_s': 0.169,
                     'types': 612367,
                     'instantiations': 971165,
                     'errors': 1757,
                     'errors_runs': [1759, 1757, 1756],
                     'minflt_med': 36546},
            'default': {'wall_s': 0.9585,
                        'min_wall_s': 0.9246,
                        'rss_mb': 687.8,
                        'parse_s': 0.07,
                        'bind_s': 0.035,
                        'check_s': 0.817,
                        'types': 622095,
                        'instantiations': 949439,
                        'errors': 1759,
                        'errors_runs': [1759, 1756, 1759],
                        'minflt_med': 35882},
            'single': {'wall_s': 1.9614,
                       'min_wall_s': 1.9544,
                       'rss_mb': 616.8,
                       'parse_s': 0.264,
                       'bind_s': 0.152,
                       'check_s': 1.523,
                       'types': 599414,
                       'instantiations': 909156,
                       'errors': 1760,
                       'errors_runs': [1760, 1760, 1760],
                       'minflt_med': 19429},
            'rattle_fast': {'wall_s': 0.5289,
                            'min_wall_s': 0.5222,
                            'rss_mb': 739.6,
                            'check_s': 0.378,
                            'types': 745549,
                            'instantiations': 4465703,
                            'errs': 0},
            'bun_default': {'rc': 0,
                            'wall_s': 0.9026,
                            'rss_mb': 591.6,
                            'errs': 0,
                            'timeout': False},
            'default_cmp': {'k_wall_s': 0.9585,
                            'r_wall_s': 1.0231,
                            'k_rss_mb': 687.8,
                            'r_rss_mb': 980.9,
                            'ratio': 0.9369,
                            'rss_ratio': 0.7012,
                            'win': True},
            'single_cmp': {'k_wall_s': 1.9614,
                           'r_wall_s': 2.1487,
                           'k_rss_mb': 616.8,
                           'r_rss_mb': 652.7,
                           'ratio': 0.9128,
                           'rss_ratio': 0.945,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.069,
                            'r_wall_s': 0.1348,
                            'k_rss_mb': 137.0,
                            'r_rss_mb': 404.4,
                            'ratio': 0.5119,
                            'rss_ratio': 0.3388,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 0.6217,
                        'plain_wall_s': 0.6713,
                        'pgo_over_plain_wall': 0.9261,
                        'speedup_pct': 7.39,
                        'pgo_rss_mib': 661.4,
                        'plain_rss_mib': 660.2,
                        'pgo_over_plain_rss': 1.0018},
            'note': '1,756-1,759 errors (--fast; 1,756-1,759 default; 1,760 ST). Parallel TS2859 '
                    'resolved: 0/38 recorded parallel runs (0/48 incl. ST). Wins vs ts-rattle: '
                    'default 0.9585s vs 1.0231s (0.937x), ST 1.9614s vs 2.1487s (0.913x). H2H vs '
                    'v0.7.17-preview.1: --fast -2.04% wall, default -18.78% wall, ST -5.66% wall. '
                    'Beats tsc 7.1.2 (3.2099s, 0.299x). --noCheck 0.512x (0.339x RSS), PGO 0.926x '
                    '(+7.4%).'},
 't3-server': {'files': 3107,
               'lines': 1458241,
               'tier': 'large',
               'fast': {'wall_s': 1.2881,
                        'min_wall_s': 1.2395,
                        'rss_mb': 999.5,
                        'parse_s': 0.086,
                        'bind_s': 0.046,
                        'check_s': 1.191,
                        'non_check_s': 0.097,
                        'types': 1582351,
                        'instantiations': 2844881,
                        'errors': 1397,
                        'errors_runs': [1397, 1397, 1393],
                        'minflt_med': 150110},
               'default': {'wall_s': 1.8677,
                           'min_wall_s': 1.8637,
                           'rss_mb': 992.1,
                           'parse_s': 0.087,
                           'bind_s': 0.052,
                           'check_s': 1.703,
                           'types': 1565967,
                           'instantiations': 2756668,
                           'errors': 1398,
                           'errors_runs': [1398, 1398, 1398],
                           'minflt_med': 142139},
               'single': {'wall_s': 5.3562,
                          'min_wall_s': 5.3005,
                          'rss_mb': 929.8,
                          'parse_s': 0.284,
                          'bind_s': 0.171,
                          'check_s': 4.845,
                          'types': 1552464,
                          'instantiations': 2929132,
                          'errors': 1399,
                          'errors_runs': [1399, 1399, 1399],
                          'minflt_med': 128265},
               'rattle_fast': {'wall_s': 0.873,
                               'min_wall_s': 0.8558,
                               'rss_mb': 1115.0,
                               'check_s': 0.726,
                               'types': 1409093,
                               'instantiations': 9959417,
                               'errs': 1},
               'bun_default': {'rc': 1,
                               'wall_s': 1.4713,
                               'rss_mb': 799.1,
                               'errs': 1,
                               'timeout': False},
               'default_cmp': {'k_wall_s': 1.8677,
                               'r_wall_s': 1.9362,
                               'k_rss_mb': 992.1,
                               'r_rss_mb': 1415.6,
                               'ratio': 0.9646,
                               'rss_ratio': 0.7008,
                               'win': True},
               'single_cmp': {'k_wall_s': 5.3562,
                              'r_wall_s': 3.5371,
                              'k_rss_mb': 929.8,
                              'r_rss_mb': 951.4,
                              'ratio': 1.5143,
                              'rss_ratio': 0.9773,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0782,
                               'r_wall_s': 0.1348,
                               'k_rss_mb': 159.1,
                               'r_rss_mb': 458.1,
                               'ratio': 0.5801,
                               'rss_ratio': 0.3473,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 1.351,
                           'plain_wall_s': 1.455,
                           'pgo_over_plain_wall': 0.9285,
                           'speedup_pct': 7.15,
                           'pgo_rss_mib': 987.2,
                           'plain_rss_mib': 985.0,
                           'pgo_over_plain_rss': 1.0022},
               'note': '1,393-1,397 errors (--fast; 1,398 default; 1,399 ST). Wins vs ts-rattle: '
                       'default 1.8677s vs 1.9362s (0.965x). H2H vs v0.7.17-preview.1: --fast '
                       '+2.60% wall, default -0.57% wall, ST +0.32% wall. --noCheck 0.580x (0.347x '
                       'RSS), PGO 0.928x (+7.2%).'},
 'sentry': {'files': 12957,
            'lines': 2113224,
            'tier': 'large',
            'fast': {'wall_s': 1.0323,
                     'min_wall_s': 0.9941,
                     'rss_mb': 1172.4,
                     'parse_s': 0.139,
                     'bind_s': 0.082,
                     'check_s': 0.691,
                     'non_check_s': 0.341,
                     'types': 1105423,
                     'instantiations': 1203364,
                     'errors': 6381,
                     'errors_runs': [6378, 6381, 6382],
                     'minflt_med': 220345},
            'default': {'wall_s': 1.4228,
                        'min_wall_s': 1.4203,
                        'rss_mb': 1155.8,
                        'parse_s': 0.139,
                        'bind_s': 0.082,
                        'check_s': 1.091,
                        'types': 1070863,
                        'instantiations': 1078378,
                        'errors': 6375,
                        'errors_runs': [6378, 6375, 6375],
                        'minflt_med': 228728},
            'single': {'wall_s': 4.4317,
                       'min_wall_s': 4.4254,
                       'rss_mb': 1116.1,
                       'parse_s': 0.61,
                       'bind_s': 0.384,
                       'check_s': 3.414,
                       'types': 1088359,
                       'instantiations': 1124593,
                       'errors': 6375,
                       'errors_runs': [6375, 6375, 6375],
                       'minflt_med': 211067},
            'rattle_fast': {'wall_s': 1.3442,
                            'min_wall_s': 1.3254,
                            'rss_mb': 1598.1,
                            'check_s': 1.079,
                            'types': 1903669,
                            'instantiations': 5869681,
                            'errs': 1},
            'bun_default': {'rc': 1,
                            'wall_s': 4.6017,
                            'rss_mb': 1123.3,
                            'errs': 1,
                            'timeout': False},
            'default_cmp': {'k_wall_s': 1.4228,
                            'r_wall_s': 2.3209,
                            'k_rss_mb': 1155.8,
                            'r_rss_mb': 1695.4,
                            'ratio': 0.613,
                            'rss_ratio': 0.6817,
                            'win': True},
            'single_cmp': {'k_wall_s': 4.4317,
                           'r_wall_s': 6.1405,
                           'k_rss_mb': 1116.1,
                           'r_rss_mb': 1369.7,
                           'ratio': 0.7217,
                           'rss_ratio': 0.8148,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.1339,
                            'r_wall_s': 0.2361,
                            'k_rss_mb': 246.3,
                            'r_rss_mb': 724.4,
                            'ratio': 0.5671,
                            'rss_ratio': 0.34,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.0254,
                        'plain_wall_s': 1.1255,
                        'pgo_over_plain_wall': 0.9111,
                        'speedup_pct': 8.89,
                        'pgo_rss_mib': 1173.1,
                        'plain_rss_mib': 1173.6,
                        'pgo_over_plain_rss': 0.9996},
            'note': '6,378-6,382 errors (--fast; 6,375-6,378 default; 6,375 ST, -9 vs '
                    'v0.7.17-preview.1). TS2859=41 parity across all 3 modes. Wins vs ts-rattle: '
                    '--fast 1.0323s vs 1.3442s (0.768x), default 1.4228s vs 2.3209s (0.613x), ST '
                    '4.4317s vs 6.1405s (0.722x), --fast Check (0.691s vs 1.079s). H2H vs '
                    'v0.7.17-preview.1: --fast -1.48% wall, default -1.53% wall, ST -0.86% wall. '
                    'Beats Bun 1.5.0 (1.4228s vs 4.6017s, 0.309x). --noCheck 0.567x (0.340x RSS), '
                    'PGO 0.911x (+8.9%).'},
 'vscode': {'files': 11014,
            'lines': 3753164,
            'tier': 'large',
            'fast': {'wall_s': 1.8447,
                     'min_wall_s': 1.821,
                     'rss_mb': 1727.6,
                     'parse_s': 0.258,
                     'bind_s': 0.167,
                     'check_s': 1.249,
                     'non_check_s': 0.596,
                     'types': 2009103,
                     'instantiations': 1499521,
                     'errors': 8164,
                     'errors_runs': [8164, 8168, 8161],
                     'minflt_med': 457635},
            'default': {'wall_s': 2.7699,
                        'min_wall_s': 2.7374,
                        'rss_mb': 1735.6,
                        'parse_s': 0.272,
                        'bind_s': 0.176,
                        'check_s': 2.189,
                        'types': 1993999,
                        'instantiations': 1444634,
                        'errors': 8162,
                        'errors_runs': [8160, 8162, 8172],
                        'minflt_med': 468536},
            'single': {'wall_s': 9.0098,
                       'min_wall_s': 8.8984,
                       'rss_mb': 1856.2,
                       'parse_s': 1.27,
                       'bind_s': 0.787,
                       'check_s': 6.764,
                       'types': 1985036,
                       'instantiations': 1371601,
                       'errors': 8153,
                       'errors_runs': [8153, 8153, 8153],
                       'minflt_med': 495504},
            'rattle_fast': {'wall_s': 2.0573,
                            'min_wall_s': 1.9478,
                            'rss_mb': 2472.3,
                            'check_s': 1.474,
                            'types': 2877657,
                            'instantiations': 3656600,
                            'errs': 0},
            'bun_default': {'rc': 0,
                            'wall_s': 2.6396,
                            'rss_mb': 1291.7,
                            'errs': 0,
                            'timeout': False},
            'default_cmp': {'k_wall_s': 2.7699,
                            'r_wall_s': 2.8275,
                            'k_rss_mb': 1735.6,
                            'r_rss_mb': 2453.3,
                            'ratio': 0.9796,
                            'rss_ratio': 0.7075,
                            'win': True},
            'single_cmp': {'k_wall_s': 9.0098,
                           'r_wall_s': 9.4503,
                           'k_rss_mb': 1856.2,
                           'r_rss_mb': 2205.9,
                           'ratio': 0.9534,
                           'rss_ratio': 0.8415,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.198,
                            'r_wall_s': 0.3978,
                            'k_rss_mb': 278.7,
                            'r_rss_mb': 1438.2,
                            'ratio': 0.4977,
                            'rss_ratio': 0.1938,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.7102,
                        'plain_wall_s': 1.9061,
                        'pgo_over_plain_wall': 0.8972,
                        'speedup_pct': 10.28,
                        'pgo_rss_mib': 1735.9,
                        'plain_rss_mib': 1724.2,
                        'pgo_over_plain_rss': 1.0068},
            'note': 'Largest repo (3.75M lines). 8,161-8,168 errors (--fast; 8,160-8,172 default; '
                    '8,153 ST). Wins vs ts-rattle: --fast 1.8447s vs 2.0573s (0.897x), default '
                    '2.7699s vs 2.8275s (0.980x), ST 9.0098s vs 9.4503s (0.953x), --fast Check '
                    '(1.249s vs 1.474s). H2H vs v0.7.17-preview.1: --fast +1.56% wall, default '
                    '-1.21% wall, ST -0.25% wall. --noCheck 0.498x (0.194x RSS), PGO 0.897x '
                    '(+10.3%).'}}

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
                               'wall_s': 0.1718,
                               'rss_mb': 184.1,
                               'check_s': 0.097,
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
                             'wall_s': 0.6099,
                             'rss_mb': 406.6,
                             'check_s': 0.555,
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
                           'wall_s': 0.6888,
                           'rss_mb': 486.6,
                           'check_s': 0.415,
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
                                     'wall_s': 1.2523,
                                     'rss_mb': 779.5,
                                     'check_s': 1.107,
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
                              'wall_s': 0.9245,
                              'rss_mb': 655.3,
                              'check_s': 0.772,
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
                              'wall_s': 0.7733,
                              'rss_mb': 627.6,
                              'check_s': 0.589,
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
                             'wall_s': 2.1471,
                             'rss_mb': 1355.3,
                             'check_s': 1.846,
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
                          'wall_s': 3.2099,
                          'rss_mb': 1766.2,
                          'check_s': 2.645,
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
    "oracle_ts712_same": 489,
    "oracle_ts712_pct": 97.8,
    "oracle_different": 10,
    "oracle_ts712_different": 11,
    "oracle_crash": 0,
    "oracle_timeouts": 0,
    "asan_hits": 0,
    "asan_checks": 12,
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

OPTIMIZATION_ROADMAP = [{'area': 'v0.7.18-preview.1 headline wins across all modes',
  'evidence': 'default mode reached 11/11 wall wins vs ts-rattle (0.833x geomean, up from 8/11 at '
              'v0.7.17-preview.1), 11/11 CPU (0.741x), and 9/11 Peak RSS (0.795x). Against Bun '
              '1.5.0, default improved to 7/11 wall (0.748x, up from 6/11) and 11/11 CPU (0.409x). '
              'Against tsc 7.1.2 on the 8 smaller repos inside the 2.5 GiB cap, default wins 8/8 '
              'wall (0.279x, 3.58x faster), 8/8 CPU (0.213x), and 8/8 RSS (0.480x). '
              '--singleThreaded climbed to 9/11 wall (0.932x, up from 8/11), 9/11 CPU (0.944x), '
              'and 7/11 RSS (0.953x; 8/8 vs tsc 7.1.2 ST at 0.348x). Direct head-to-head vs '
              'v0.7.17-preview.1 (6 counterbalanced rounds per cell) won 12/15 wall (0.951x), led '
              'by default 5/5 (-9.24%: excalidraw -21.60%, t3-web -18.78%), ST 4/5 (-2.31%), and '
              'excalidraw --fast -14.00%. t3-server and vscode --fast showed modest H2H deltas '
              '(+2.60% and +1.56%).',
  'target': 'default 11/11 (0.833x), ST 9/11 (0.932x), H2H 12/15 (0.951x)'},
 {'area': '--fast wall-time gap narrowed to 1.043x geomean',
  'evidence': '--fast geomean vs ts-rattle dropped from 1.223x -> 1.130x -> 1.043x, with 9/11 CPU '
              'wins (0.862x), 6/11 Peak RSS wins (0.988x), 6/11 Check-phase wins, 9/11 types '
              'created, and 10/11 instantiations. Wall wins include sentry (0.768x), trpc-server '
              '(0.869x), and vscode (0.897x), with t3-mobile at a near-tie (1.002x). Remaining '
              '--fast gaps sit on t3-server (1.476x), excalidraw (1.196x), t3-web (1.145x), and '
              't3-shared (1.109x). CPU sampling highlights instantiate_type_slow (2.19% on '
              't3-server --fast), infer_from_signature_lazy_params_slow (1.35%), '
              'infer_types_dispatch (1.09%), and FastSharedPairCache::insert_or_get_slow (3.65% on '
              'excalidraw --fast, 2.39% on t3-web --fast, 1.29% on t3-server --fast).',
  'target': 't3-server (1.476x), excalidraw (1.196x), t3-web (1.145x)'},
 {'area': '500-case TypeScript corpus & real-world diagnostics',
  'evidence': 'The 500-case TypeScript corpus matches 490/500 (98.0%, 10 diffs) against ts-rust '
              '(TypeScript 7.2-dev) and 489/500 (97.8%, 11 diffs, +1 fixed: '
              'reactJsxReactResolvedNodeNext.tsx#check) against tsc 7.1.2, with 0 crashes and 0 '
              'timeouts. In --singleThreaded, sentry dropped 6,384 -> 6,375 (-7 TS2345, -2 TS2339, '
              'TS2859=41 parity) and excalidraw moved 468 -> 469 (+1 TS2345, e.g. delta.ts:554). '
              't3-web parallel TS2859 stays resolved (0/38 recorded parallel runs; 0/48 incl. ST). '
              'trpc-server remains at 0 errors across all 3 modes (TS2307=0).',
  'target': 'remaining 10 corpus diffs vs ts-rust, sentry TS2859=41 and real-world diagnostics'},
 {'area': 'Shared-host load, determinism & runtime overhead',
  'evidence': 'All 33 matrix cells ran on a shared host (load1 range 0.80..5.23, med 2.19; extra '
              'checks 1.87 -> 2.69; head-to-head 2.69 -> 1.42). One spiked cell was rerun once '
              '(initial raw preserved): trpc-server --fast (spread K=0.7% R=29.2%, R=[0.0598, '
              '0.0661, 0.0791]s at load1 0.80; rerun 0.0579s vs 0.0666s, 0.869x). 10-run zod '
              '--fast check recorded 0 panics and 0 non-zero stderr with parallel error-count '
              'variance (1367..1385, spread 18; ST deterministic at 1389). CPU sampling lists '
              'libc:sem_trywait at 2.15%-4.58%, libc:syscall at 0.96%-1.78%, libc:[internal] at '
              '3.09%-6.51%, and jemalloc:[internal] at 0.75%-1.96%. A -gc boehm parallel-mark '
              'collector issue remains open for investigation (release binaries build with -gc '
              'none + jemalloc).',
  'target': 'shared pair cache overhead, syscall/semaphore overhead, zod --fast variance, -gc '
            'boehm investigation'}]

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
        commit = "d7b9c1b"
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
        "snapshot_label": "v0.7.18-preview.1 · Verified 11-Repo Snapshot (PGO + ThinLTO, -gc none + jemalloc)",
        "snapshot": f"main @ {commit}",
        "snapshot_date": snap_date,
        "commit": commit,
        "v_version": v_version,
        "methodology_note": (
            f"Verified 33-cell benchmark matrix at {commit} (v0.7.18-preview.1, {snap_date}, {v_version}, clang 23.1.7; "
            "profile-guided optimization trained on 7 separate repositories across 14 clean runs + Clang ThinLTO, -no-bounds-checking -gc none -ljemalloc). "
            "All 11 repos ran 1 warmup + 3 counterbalanced rounds via os.wait4 on AMD Ryzen 9 5900X "
            "(shared host load1 range 0.80..5.23, med 2.19; extra checks 1.87 -> 2.69; head-to-head 2.69 -> 1.42). "
            "Transparency notes: one spiked cell was rerun once (initial trpc-server --fast spread K=0.7% R=29.2%, "
            "K=[0.0591, 0.0595, 0.0592]s, R=[0.0598, 0.0661, 0.0791]s, load1=0.80; "
            "rerun trpc-server --fast 0.0579s vs 0.0666s, 0.869x); "
            "direct head-to-head vs v0.7.17-preview.1 (6 counterbalanced rounds per cell) won 12/15 wall (0.951x), "
            "incl. default 5/5 (-9.24%: excalidraw -21.60%, t3-web -18.78%), ST 4/5 (-2.31%), and excalidraw --fast -14.00% "
            "(t3-server/vscode --fast +2.60%/+1.56%); "
            "t3-web parallel TS2859 stays resolved (0/38 recorded parallel runs; 0/48 incl. ST); "
            "sentry keeps TS2859=41 parity across all 3 modes (6,384 -> 6,375 ST, -7 TS2345, -2 TS2339); "
            "excalidraw ST moved 468 -> 469 (+1 TS2345, e.g. delta.ts:554); "
            "10-run zod --fast check showed 0 panics and error variance 1367..1385 (ST deterministic at 1389); "
            "a -gc boehm parallel-mark collector issue remains open (release builds use -gc none + jemalloc). "
            "Live rivals: ts-rattle (7.2.0-dev.20261208.1), Bun 1.5.0 (default, 7/11 wall wins 0.748x, 11/11 CPU 0.409x), "
            "and tsc 7.1.2 (8 smaller repos inside 2.5 GiB cap: 8/8 default 0.279x wall / 0.480x RSS, 8/8 ST 0.348x wall / 0.563x RSS; "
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
            "tag": "v0.7.18-preview.1",
            "url": "https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.18-preview.1",
            "asset": "kestrel-v0.7.18-preview.1-linux-x86_64.tar.gz",
            "asset_url": "https://github.com/ulises-jeremias/kestrel/releases/download/v0.7.18-preview.1/kestrel-v0.7.18-preview.1-linux-x86_64.tar.gz",
            "binary_bytes": 7802688,
            "binary_sha256": "811523bc2b212c4b7a54aeb28a858f0c7be38ce309b8539c616bb95835f32ad8",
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
