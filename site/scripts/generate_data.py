#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads live benchmark JSON via --audit <path> when supplied, or full suite
results from bench/results/**/result.json when schema-compatible. Otherwise
emits the verified ce579bf matrix / 237608d release (2026-12-31, v0.7.10-preview.1) benchmark snapshot compiled with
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

PROJECT_NOTES = {'trpc-server': '1 error at ce579bf (deferred Exclude regression), restored to 0 across all 3 modes on '
                'release binary 237608d. Wins --singleThreaded (0.998x), beats Bun 1.5.0 (0.0753s vs '
                '0.1266s) and tsc 7.1.2 (0.1850s, 0.407x), ties --fast Check (0.033s), --noCheck 0.528x '
                '(0.645x RSS), PGO 0.978x.',
 't3-shared': '9 errors across all 3 modes. Wins default wall (0.817x) & RSS (0.896x), beats Bun 1.5.0 '
              '(0.1569s vs 0.2032s) and tsc 7.1.2 (0.6305s, 0.249x), --noCheck 0.525x (0.601x RSS), PGO '
              '0.932x.',
 'typeorm': 'Down to 195 errors (-16 vs v0.7.9-preview.1; 202 --singleThreaded). Beats tsc 7.1.2 '
            '(0.2540s vs 0.7017s, 0.362x), --noCheck 0.500x (0.526x RSS), PGO 0.959x.',
 't3-client-runtime': '632 errors across all 3 modes. --fast improved -9.4% (0.2397s), default -17.8% '
                      '(0.3025s, 0.713x vs ts-rattle, 0.645x RSS), beats Bun 1.5.0 (0.4768s) and tsc '
                      '7.1.2 (1.2683s, 0.239x), --noCheck 0.477x (0.500x RSS), PGO 0.909x.',
 'excalidraw': 'Down to 463 errors (-96 false errs vs v0.7.9-preview.1; 479 ST, -96). --fast improved '
               '-6.2% (0.2835s). Wins default RSS (0.952x), beats tsc 7.1.2 (0.4017s vs 0.9509s, '
               '0.422x), --noCheck 0.533x (0.503x RSS), PGO 0.904x (+9.6%).',
 'playwright': '360-361 errors (--fast; 360 default/ST). Wins default wall (0.882x) & RSS (0.903x), '
               'wins --singleThreaded (0.972x), beats Bun 1.5.0 (0.2533s vs 0.3066s) and tsc 7.1.2 '
               '(0.7694s, 0.329x), --noCheck 0.502x (0.551x RSS), PGO 0.947x.',
 't3-mobile': '946 errors across all 3 modes. default improved -16.4% (0.5804s, 0.817x vs ts-rattle, '
              '0.642x RSS), beats tsc 7.1.2 (2.0801s, 0.279x), --fast RSS (0.940x), ST RSS (0.932x), '
              '--noCheck 0.523x (0.404x RSS), PGO 0.943x.',
 't3-web': '1,764-1,769 errors (--fast; 1,770 ST). Wins default RSS (0.735x), --fast RSS (0.967x), ST '
           'RSS (0.964x), beats tsc 7.1.2 (1.2939s vs 3.1293s, 0.413x), --noCheck 0.475x (0.343x RSS), '
           'PGO 0.937x.',
 't3-server': '1,453 errors (--fast; 1,456 ST). --fast improved -5.8% (1.5813s), default -9.0% '
              '(2.3069s). Wins default RSS (0.770x), --fast RSS (0.977x), --noCheck 0.492x (0.356x '
              'RSS), PGO 0.958x. ASan+UBSan clean; --fast gap (1.839x) tracked.',
 'sentry': 'Wins all 3 modes vs ts-rattle: --fast 1.1605s vs 1.3326s (0.871x, 0.749x RSS), default '
           '1.6006s vs 2.3066s (0.694x, 2.84x faster than Bun 1.5.0 4.5527s, 0.696x RSS), ST 5.1497s vs '
           '5.9417s (0.867x, 0.887x RSS). 6,663-6,671 errors (-57..-62 vs v0.7.9-preview.1).',
 'vscode': 'Largest repo (3.75M lines). --fast 2.0851s vs 1.9688s (1.059x, 0.707x RSS, Check 1.456s vs '
           '1.597s win), default RSS 0.707x, ST RSS 0.905x, --noCheck 0.485x (0.197x RSS), PGO 0.900x '
           '(+10.0%). 8,195-8,209 errors (-10).'}

# Verified snapshot at ce579bf (2026-12-31, v0.7.10-preview.1, V 0.5.3 f6e6698, clang 23.1.7)
# Shipped release binary is built from 237608d (restoring trpc-server 1 -> 0 across all 3 modes).
# 11 repos x 3 modes + --fast --noCheck + PGO vs plain ThinLTO (1 warmup + 3 counterbalanced rounds, os.wait4)
CURRENT_SNAPSHOT = {'trpc-server': {'files': 944,
                 'lines': 210271,
                 'tier': 'medium',
                 'fast': {'wall_s': 0.0675,
                          'min_wall_s': 0.0619,
                          'rss_mb': 161.0,
                          'parse_s': 0.013,
                          'bind_s': 0.005,
                          'check_s': 0.033,
                          'non_check_s': 0.035,
                          'types': 48335,
                          'instantiations': 86978,
                          'errors': 1,
                          'errors_runs': [1, 1, 1],
                          'minflt_med': 14589},
                 'default': {'wall_s': 0.0753,
                             'min_wall_s': 0.0725,
                             'rss_mb': 141.6,
                             'parse_s': 0.013,
                             'bind_s': 0.006,
                             'check_s': 0.037,
                             'types': 47247,
                             'instantiations': 75804,
                             'errors': 1,
                             'errors_runs': [1, 1, 1],
                             'minflt_med': 12002},
                 'single': {'wall_s': 0.1611,
                            'min_wall_s': 0.1606,
                            'rss_mb': 111.8,
                            'parse_s': 0.042,
                            'bind_s': 0.02,
                            'check_s': 0.086,
                            'types': 63496,
                            'instantiations': 97297,
                            'errors': 1,
                            'errors_runs': [1, 1, 1],
                            'minflt_med': 5981},
                 'rattle_fast': {'wall_s': 0.0621,
                                 'min_wall_s': 0.061,
                                 'rss_mb': 129.2,
                                 'check_s': 0.033,
                                 'types': 72732,
                                 'instantiations': 245820,
                                 'errs': 0},
                 'bun_default': {'rc': 0,
                                 'wall_s': 0.1266,
                                 'rss_mb': 115.1,
                                 'errs': 0,
                                 'timeout': False},
                 'default_cmp': {'k_wall_s': 0.0753,
                                 'r_wall_s': 0.0692,
                                 'k_rss_mb': 141.6,
                                 'r_rss_mb': 132.3,
                                 'ratio': 1.0882,
                                 'rss_ratio': 1.0703,
                                 'win': False},
                 'single_cmp': {'k_wall_s': 0.1611,
                                'r_wall_s': 0.1615,
                                'k_rss_mb': 111.8,
                                'r_rss_mb': 106.8,
                                'ratio': 0.9975,
                                'rss_ratio': 1.0468,
                                'win': True},
                 'nocheck_cmp': {'k_wall_s': 0.0178,
                                 'r_wall_s': 0.0337,
                                 'k_rss_mb': 67.7,
                                 'r_rss_mb': 104.9,
                                 'ratio': 0.5282,
                                 'rss_ratio': 0.6454,
                                 'win': True},
                 'pgo_cmp': {'pgo_wall_s': 0.0676,
                             'plain_wall_s': 0.0691,
                             'pgo_over_plain_wall': 0.9783,
                             'speedup_pct': 2.17,
                             'pgo_rss_mib': 162.6,
                             'plain_rss_mib': 162.9,
                             'pgo_over_plain_rss': 0.9982},
                 'note': '1 error at ce579bf (deferred Exclude regression), restored to 0 across all 3 '
                         'modes on release binary 237608d. Wins --singleThreaded (0.998x), beats Bun '
                         '1.5.0 (0.0753s vs 0.1266s) and tsc 7.1.2 (0.1850s, 0.407x), ties --fast Check '
                         '(0.033s), --noCheck 0.528x (0.645x RSS), PGO 0.978x.'},
 't3-shared': {'files': 781,
               'lines': 432149,
               'tier': 't3',
               'fast': {'wall_s': 0.1455,
                        'min_wall_s': 0.1347,
                        'rss_mb': 249.9,
                        'parse_s': 0.019,
                        'bind_s': 0.008,
                        'check_s': 0.098,
                        'non_check_s': 0.047,
                        'types': 201551,
                        'instantiations': 585628,
                        'errors': 9,
                        'errors_runs': [9, 9, 9],
                        'minflt_med': 25683},
               'default': {'wall_s': 0.1569,
                           'min_wall_s': 0.1528,
                           'rss_mb': 222.6,
                           'parse_s': 0.017,
                           'bind_s': 0.007,
                           'check_s': 0.122,
                           'types': 189967,
                           'instantiations': 501242,
                           'errors': 9,
                           'errors_runs': [9, 9, 9],
                           'minflt_med': 20156},
               'single': {'wall_s': 0.4224,
                          'min_wall_s': 0.419,
                          'rss_mb': 183.1,
                          'parse_s': 0.053,
                          'bind_s': 0.025,
                          'check_s': 0.33,
                          'types': 250094,
                          'instantiations': 546998,
                          'errors': 9,
                          'errors_runs': [9, 9, 9],
                          'minflt_med': 13613},
               'rattle_fast': {'wall_s': 0.1076,
                               'min_wall_s': 0.1048,
                               'rss_mb': 217.1,
                               'check_s': 0.067,
                               'types': 193073,
                               'instantiations': 788274,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.2032, 'rss_mb': 177.2, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.1569,
                               'r_wall_s': 0.1921,
                               'k_rss_mb': 222.6,
                               'r_rss_mb': 248.3,
                               'ratio': 0.8168,
                               'rss_ratio': 0.8965,
                               'win': True},
               'single_cmp': {'k_wall_s': 0.4224,
                              'r_wall_s': 0.3746,
                              'k_rss_mb': 183.1,
                              'r_rss_mb': 182.7,
                              'ratio': 1.1276,
                              'rss_ratio': 1.0022,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.019,
                               'r_wall_s': 0.0362,
                               'k_rss_mb': 72.9,
                               'r_rss_mb': 121.3,
                               'ratio': 0.5249,
                               'rss_ratio': 0.601,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.1386,
                           'plain_wall_s': 0.1487,
                           'pgo_over_plain_wall': 0.9321,
                           'speedup_pct': 6.79,
                           'pgo_rss_mib': 251.5,
                           'plain_rss_mib': 251.0,
                           'pgo_over_plain_rss': 1.002},
               'note': '9 errors across all 3 modes. Wins default wall (0.817x) & RSS (0.896x), beats '
                       'Bun 1.5.0 (0.1569s vs 0.2032s) and tsc 7.1.2 (0.6305s, 0.249x), --noCheck '
                       '0.525x (0.601x RSS), PGO 0.932x.'},
 'typeorm': {'files': 3568,
             'lines': 386097,
             'tier': 'medium',
             'fast': {'wall_s': 0.2088,
                      'min_wall_s': 0.2046,
                      'rss_mb': 291.5,
                      'parse_s': 0.025,
                      'bind_s': 0.016,
                      'check_s': 0.124,
                      'non_check_s': 0.085,
                      'types': 233679,
                      'instantiations': 371547,
                      'errors': 195,
                      'errors_runs': [195, 195, 195],
                      'minflt_med': 31201},
             'default': {'wall_s': 0.254,
                         'min_wall_s': 0.2523,
                         'rss_mb': 269.4,
                         'parse_s': 0.024,
                         'bind_s': 0.016,
                         'check_s': 0.179,
                         'types': 220815,
                         'instantiations': 338261,
                         'errors': 195,
                         'errors_runs': [195, 195, 195],
                         'minflt_med': 26283},
             'single': {'wall_s': 0.7332,
                        'min_wall_s': 0.7298,
                        'rss_mb': 225.5,
                        'parse_s': 0.095,
                        'bind_s': 0.065,
                        'check_s': 0.534,
                        'types': 223077,
                        'instantiations': 324437,
                        'errors': 202,
                        'errors_runs': [202, 202, 202],
                        'minflt_med': 13501},
             'rattle_fast': {'wall_s': 0.1803,
                             'min_wall_s': 0.1752,
                             'rss_mb': 251.5,
                             'check_s': 0.116,
                             'types': 175485,
                             'instantiations': 313121,
                             'errs': 0},
             'bun_default': {'rc': 0, 'wall_s': 0.2148, 'rss_mb': 170.4, 'errs': 0, 'timeout': False},
             'default_cmp': {'k_wall_s': 0.254,
                             'r_wall_s': 0.2253,
                             'k_rss_mb': 269.4,
                             'r_rss_mb': 256.8,
                             'ratio': 1.1274,
                             'rss_ratio': 1.0491,
                             'win': False},
             'single_cmp': {'k_wall_s': 0.7332,
                            'r_wall_s': 0.6971,
                            'k_rss_mb': 225.5,
                            'r_rss_mb': 216.8,
                            'ratio': 1.0518,
                            'rss_ratio': 1.0401,
                            'win': False},
             'nocheck_cmp': {'k_wall_s': 0.0433,
                             'r_wall_s': 0.0866,
                             'k_rss_mb': 95.3,
                             'r_rss_mb': 181.0,
                             'ratio': 0.5,
                             'rss_ratio': 0.5265,
                             'win': True},
             'pgo_cmp': {'pgo_wall_s': 0.2052,
                         'plain_wall_s': 0.214,
                         'pgo_over_plain_wall': 0.9589,
                         'speedup_pct': 4.11,
                         'pgo_rss_mib': 296.4,
                         'plain_rss_mib': 290.6,
                         'pgo_over_plain_rss': 1.02},
             'note': 'Down to 195 errors (-16 vs v0.7.9-preview.1; 202 --singleThreaded). Beats tsc '
                     '7.1.2 (0.2540s vs 0.7017s, 0.362x), --noCheck 0.500x (0.526x RSS), PGO 0.959x.'},
 't3-client-runtime': {'files': 1398,
                       'lines': 480224,
                       'tier': 't3',
                       'fast': {'wall_s': 0.2397,
                                'min_wall_s': 0.2393,
                                'rss_mb': 306.6,
                                'parse_s': 0.021,
                                'bind_s': 0.011,
                                'check_s': 0.194,
                                'non_check_s': 0.046,
                                'types': 326927,
                                'instantiations': 723481,
                                'errors': 632,
                                'errors_runs': [632, 632, 632],
                                'minflt_med': 34001},
                       'default': {'wall_s': 0.3025,
                                   'min_wall_s': 0.3005,
                                   'rss_mb': 284.1,
                                   'parse_s': 0.021,
                                   'bind_s': 0.01,
                                   'check_s': 0.246,
                                   'types': 315919,
                                   'instantiations': 661075,
                                   'errors': 632,
                                   'errors_runs': [632, 632, 632],
                                   'minflt_med': 29117},
                       'single': {'wall_s': 0.91,
                                  'min_wall_s': 0.9043,
                                  'rss_mb': 254.2,
                                  'parse_s': 0.074,
                                  'bind_s': 0.039,
                                  'check_s': 0.783,
                                  'types': 402950,
                                  'instantiations': 695468,
                                  'errors': 632,
                                  'errors_runs': [632, 632, 632],
                                  'minflt_med': 20151},
                       'rattle_fast': {'wall_s': 0.2077,
                                       'min_wall_s': 0.1985,
                                       'rss_mb': 311.2,
                                       'check_s': 0.157,
                                       'types': 325987,
                                       'instantiations': 2803295,
                                       'errs': 0},
                       'bun_default': {'rc': 0,
                                       'wall_s': 0.4768,
                                       'rss_mb': 239.6,
                                       'errs': 0,
                                       'timeout': False},
                       'default_cmp': {'k_wall_s': 0.3025,
                                       'r_wall_s': 0.4242,
                                       'k_rss_mb': 284.1,
                                       'r_rss_mb': 440.4,
                                       'ratio': 0.7131,
                                       'rss_ratio': 0.6451,
                                       'win': True},
                       'single_cmp': {'k_wall_s': 0.91,
                                      'r_wall_s': 0.7172,
                                      'k_rss_mb': 254.2,
                                      'r_rss_mb': 262.6,
                                      'ratio': 1.2688,
                                      'rss_ratio': 0.968,
                                      'win': False},
                       'nocheck_cmp': {'k_wall_s': 0.0222,
                                       'r_wall_s': 0.0465,
                                       'k_rss_mb': 75.2,
                                       'r_rss_mb': 150.4,
                                       'ratio': 0.4774,
                                       'rss_ratio': 0.5,
                                       'win': True},
                       'pgo_cmp': {'pgo_wall_s': 0.2463,
                                   'plain_wall_s': 0.2709,
                                   'pgo_over_plain_wall': 0.9092,
                                   'speedup_pct': 9.08,
                                   'pgo_rss_mib': 304.7,
                                   'plain_rss_mib': 307.2,
                                   'pgo_over_plain_rss': 0.9919},
                       'note': '632 errors across all 3 modes. --fast improved -9.4% (0.2397s), default '
                               '-17.8% (0.3025s, 0.713x vs ts-rattle, 0.645x RSS), beats Bun 1.5.0 '
                               '(0.4768s) and tsc 7.1.2 (1.2683s, 0.239x), --noCheck 0.477x (0.500x '
                               'RSS), PGO 0.909x.'},
 'excalidraw': {'files': 1504,
                'lines': 449971,
                'tier': 'medium',
                'fast': {'wall_s': 0.2835,
                         'min_wall_s': 0.279,
                         'rss_mb': 318.1,
                         'parse_s': 0.024,
                         'bind_s': 0.012,
                         'check_s': 0.208,
                         'non_check_s': 0.075,
                         'types': 165903,
                         'instantiations': 154044,
                         'errors': 463,
                         'errors_runs': [463, 463, 463],
                         'minflt_med': 27560},
                'default': {'wall_s': 0.4017,
                            'min_wall_s': 0.4006,
                            'rss_mb': 305.4,
                            'parse_s': 0.025,
                            'bind_s': 0.014,
                            'check_s': 0.338,
                            'types': 157711,
                            'instantiations': 127957,
                            'errors': 465,
                            'errors_runs': [463, 465, 465],
                            'minflt_med': 23553},
                'single': {'wall_s': 0.7606,
                           'min_wall_s': 0.7589,
                           'rss_mb': 256.1,
                           'parse_s': 0.087,
                           'bind_s': 0.05,
                           'check_s': 0.6,
                           'types': 241931,
                           'instantiations': 131315,
                           'errors': 479,
                           'errors_runs': [479, 479, 479],
                           'minflt_med': 12663},
                'rattle_fast': {'wall_s': 0.1821,
                                'min_wall_s': 0.1807,
                                'rss_mb': 285.5,
                                'check_s': 0.13,
                                'types': 210970,
                                'instantiations': 538900,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3297, 'rss_mb': 233.2, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.4017,
                                'r_wall_s': 0.2979,
                                'k_rss_mb': 305.4,
                                'r_rss_mb': 320.8,
                                'ratio': 1.3484,
                                'rss_ratio': 0.952,
                                'win': False},
                'single_cmp': {'k_wall_s': 0.7606,
                               'r_wall_s': 0.7421,
                               'k_rss_mb': 256.1,
                               'r_rss_mb': 242.9,
                               'ratio': 1.0249,
                               'rss_ratio': 1.0543,
                               'win': False},
                'nocheck_cmp': {'k_wall_s': 0.0263,
                                'r_wall_s': 0.0493,
                                'k_rss_mb': 82.8,
                                'r_rss_mb': 164.6,
                                'ratio': 0.5335,
                                'rss_ratio': 0.503,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2857,
                            'plain_wall_s': 0.316,
                            'pgo_over_plain_wall': 0.9041,
                            'speedup_pct': 9.59,
                            'pgo_rss_mib': 321.2,
                            'plain_rss_mib': 319.7,
                            'pgo_over_plain_rss': 1.0047},
                'note': 'Down to 463 errors (-96 false errs vs v0.7.9-preview.1; 479 ST, -96). --fast '
                        'improved -6.2% (0.2835s). Wins default RSS (0.952x), beats tsc 7.1.2 (0.4017s '
                        'vs 0.9509s, 0.422x), --noCheck 0.533x (0.503x RSS), PGO 0.904x (+9.6%).'},
 'playwright': {'files': 1527,
                'lines': 586655,
                'tier': 'medium',
                'fast': {'wall_s': 0.2082,
                         'min_wall_s': 0.2077,
                         'rss_mb': 349.2,
                         'parse_s': 0.029,
                         'bind_s': 0.014,
                         'check_s': 0.132,
                         'non_check_s': 0.076,
                         'types': 233487,
                         'instantiations': 295638,
                         'errors': 360,
                         'errors_runs': [360, 361, 360],
                         'minflt_med': 31074},
                'default': {'wall_s': 0.2533,
                            'min_wall_s': 0.2489,
                            'rss_mb': 324.6,
                            'parse_s': 0.031,
                            'bind_s': 0.016,
                            'check_s': 0.181,
                            'types': 227343,
                            'instantiations': 273930,
                            'errors': 360,
                            'errors_runs': [360, 360, 360],
                            'minflt_med': 27472},
                'single': {'wall_s': 0.6659,
                           'min_wall_s': 0.6594,
                           'rss_mb': 288.0,
                           'parse_s': 0.102,
                           'bind_s': 0.06,
                           'check_s': 0.477,
                           'types': 252408,
                           'instantiations': 271054,
                           'errors': 360,
                           'errors_runs': [360, 360, 360],
                           'minflt_med': 17400},
                'rattle_fast': {'wall_s': 0.176,
                                'min_wall_s': 0.165,
                                'rss_mb': 321.4,
                                'check_s': 0.131,
                                'types': 351722,
                                'instantiations': 590795,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3066, 'rss_mb': 255.8, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.2533,
                                'r_wall_s': 0.2872,
                                'k_rss_mb': 324.6,
                                'r_rss_mb': 359.4,
                                'ratio': 0.882,
                                'rss_ratio': 0.9032,
                                'win': True},
                'single_cmp': {'k_wall_s': 0.6659,
                               'r_wall_s': 0.6854,
                               'k_rss_mb': 288.0,
                               'r_rss_mb': 267.3,
                               'ratio': 0.9715,
                               'rss_ratio': 1.0774,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0301,
                                'r_wall_s': 0.0599,
                                'k_rss_mb': 104.7,
                                'r_rss_mb': 190.1,
                                'ratio': 0.5025,
                                'rss_ratio': 0.5508,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2083,
                            'plain_wall_s': 0.22,
                            'pgo_over_plain_wall': 0.9468,
                            'speedup_pct': 5.32,
                            'pgo_rss_mib': 350.3,
                            'plain_rss_mib': 347.5,
                            'pgo_over_plain_rss': 1.0081},
                'note': '360-361 errors (--fast; 360 default/ST). Wins default wall (0.882x) & RSS '
                        '(0.903x), wins --singleThreaded (0.972x), beats Bun 1.5.0 (0.2533s vs 0.3066s) '
                        'and tsc 7.1.2 (0.7694s, 0.329x), --noCheck 0.502x (0.551x RSS), PGO 0.947x.'},
 't3-mobile': {'files': 3893,
               'lines': 878179,
               'tier': 't3',
               'fast': {'wall_s': 0.3735,
                        'min_wall_s': 0.3729,
                        'rss_mb': 494.3,
                        'parse_s': 0.051,
                        'bind_s': 0.026,
                        'check_s': 0.26,
                        'non_check_s': 0.113,
                        'types': 457999,
                        'instantiations': 908383,
                        'errors': 946,
                        'errors_runs': [946, 946, 946],
                        'minflt_med': 48524},
               'default': {'wall_s': 0.5804,
                           'min_wall_s': 0.5796,
                           'rss_mb': 478.1,
                           'parse_s': 0.052,
                           'bind_s': 0.028,
                           'check_s': 0.458,
                           'types': 451087,
                           'instantiations': 863851,
                           'errors': 946,
                           'errors_runs': [946, 946, 946],
                           'minflt_med': 43751},
               'single': {'wall_s': 1.3858,
                          'min_wall_s': 1.3832,
                          'rss_mb': 420.0,
                          'parse_s': 0.19,
                          'bind_s': 0.106,
                          'check_s': 1.069,
                          'types': 514778,
                          'instantiations': 823944,
                          'errors': 946,
                          'errors_runs': [946, 946, 946],
                          'minflt_med': 29210},
               'rattle_fast': {'wall_s': 0.3422,
                               'min_wall_s': 0.3379,
                               'rss_mb': 526.1,
                               'check_s': 0.24,
                               'types': 538059,
                               'instantiations': 3258488,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.5495, 'rss_mb': 403.9, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.5804,
                               'r_wall_s': 0.7106,
                               'k_rss_mb': 478.1,
                               'r_rss_mb': 744.9,
                               'ratio': 0.8168,
                               'rss_ratio': 0.6418,
                               'win': True},
               'single_cmp': {'k_wall_s': 1.3858,
                              'r_wall_s': 1.3492,
                              'k_rss_mb': 420.0,
                              'r_rss_mb': 450.6,
                              'ratio': 1.0271,
                              'rss_ratio': 0.9321,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0529,
                               'r_wall_s': 0.1012,
                               'k_rss_mb': 116.7,
                               'r_rss_mb': 288.8,
                               'ratio': 0.5227,
                               'rss_ratio': 0.4041,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.3807,
                           'plain_wall_s': 0.4037,
                           'pgo_over_plain_wall': 0.943,
                           'speedup_pct': 5.7,
                           'pgo_rss_mib': 494.6,
                           'plain_rss_mib': 493.6,
                           'pgo_over_plain_rss': 1.002},
               'note': '946 errors across all 3 modes. default improved -16.4% (0.5804s, 0.817x vs '
                       'ts-rattle, 0.642x RSS), beats tsc 7.1.2 (2.0801s, 0.279x), --fast RSS (0.940x), '
                       'ST RSS (0.932x), --noCheck 0.523x (0.404x RSS), PGO 0.943x.'},
 't3-web': {'files': 5396,
            'lines': 1234716,
            'tier': 'large',
            'fast': {'wall_s': 0.7479,
                     'min_wall_s': 0.7439,
                     'rss_mb': 732.3,
                     'parse_s': 0.074,
                     'bind_s': 0.039,
                     'check_s': 0.809,
                     'non_check_s': 0.0,
                     'types': 675343,
                     'instantiations': 1090571,
                     'errors': 1767,
                     'errors_runs': [1767, 1769, 1764],
                     'minflt_med': 44968},
            'default': {'wall_s': 1.2939,
                        'min_wall_s': 1.2884,
                        'rss_mb': 724.3,
                        'parse_s': 0.074,
                        'bind_s': 0.038,
                        'check_s': 1.106,
                        'types': 690703,
                        'instantiations': 1033067,
                        'errors': 1766,
                        'errors_runs': [1766, 1768, 1766],
                        'minflt_med': 39913},
            'single': {'wall_s': 2.4272,
                       'min_wall_s': 2.4042,
                       'rss_mb': 628.9,
                       'parse_s': 0.272,
                       'bind_s': 0.153,
                       'check_s': 1.931,
                       'types': 755086,
                       'instantiations': 1037506,
                       'errors': 1770,
                       'errors_runs': [1770, 1770, 1770],
                       'minflt_med': 45069},
            'rattle_fast': {'wall_s': 0.5309,
                            'min_wall_s': 0.4924,
                            'rss_mb': 757.6,
                            'check_s': 0.384,
                            'types': 744628,
                            'instantiations': 4424138,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 0.8828, 'rss_mb': 589.0, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.2939,
                            'r_wall_s': 1.0279,
                            'k_rss_mb': 724.3,
                            'r_rss_mb': 985.6,
                            'ratio': 1.2588,
                            'rss_ratio': 0.7349,
                            'win': False},
            'single_cmp': {'k_wall_s': 2.4272,
                           'r_wall_s': 2.16,
                           'k_rss_mb': 628.9,
                           'r_rss_mb': 652.7,
                           'ratio': 1.1237,
                           'rss_ratio': 0.9635,
                           'win': False},
            'nocheck_cmp': {'k_wall_s': 0.0697,
                            'r_wall_s': 0.1467,
                            'k_rss_mb': 143.6,
                            'r_rss_mb': 418.5,
                            'ratio': 0.4751,
                            'rss_ratio': 0.3431,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 0.7267,
                        'plain_wall_s': 0.7753,
                        'pgo_over_plain_wall': 0.9373,
                        'speedup_pct': 6.27,
                        'pgo_rss_mib': 727.7,
                        'plain_rss_mib': 721.7,
                        'pgo_over_plain_rss': 1.0083},
            'note': '1,764-1,769 errors (--fast; 1,770 ST). Wins default RSS (0.735x), --fast RSS '
                    '(0.967x), ST RSS (0.964x), beats tsc 7.1.2 (1.2939s vs 3.1293s, 0.413x), --noCheck '
                    '0.475x (0.343x RSS), PGO 0.937x.'},
 't3-server': {'files': 3107,
               'lines': 1458241,
               'tier': 'large',
               'fast': {'wall_s': 1.5813,
                        'min_wall_s': 1.5531,
                        'rss_mb': 1100.4,
                        'parse_s': 0.085,
                        'bind_s': 0.053,
                        'check_s': 1.486,
                        'non_check_s': 0.095,
                        'types': 1871887,
                        'instantiations': 3501867,
                        'errors': 1453,
                        'errors_runs': [1453, 1453, 1453],
                        'minflt_med': 91212},
               'default': {'wall_s': 2.3069,
                           'min_wall_s': 2.2775,
                           'rss_mb': 1091.8,
                           'parse_s': 0.086,
                           'bind_s': 0.055,
                           'check_s': 2.051,
                           'types': 1830671,
                           'instantiations': 3057223,
                           'errors': 1454,
                           'errors_runs': [1453, 1454, 1454],
                           'minflt_med': 110478},
               'single': {'wall_s': 7.1983,
                          'min_wall_s': 7.1817,
                          'rss_mb': 1139.7,
                          'parse_s': 0.289,
                          'bind_s': 0.17,
                          'check_s': 6.719,
                          'types': 2569023,
                          'instantiations': 3349706,
                          'errors': 1456,
                          'errors_runs': [1456, 1456, 1456],
                          'minflt_med': 124352},
               'rattle_fast': {'wall_s': 0.8599,
                               'min_wall_s': 0.8468,
                               'rss_mb': 1126.3,
                               'check_s': 0.726,
                               'types': 1422394,
                               'instantiations': 10208196,
                               'errs': 1},
               'bun_default': {'rc': 1, 'wall_s': 1.4041, 'rss_mb': 797.0, 'errs': 1, 'timeout': False},
               'default_cmp': {'k_wall_s': 2.3069,
                               'r_wall_s': 1.9297,
                               'k_rss_mb': 1091.8,
                               'r_rss_mb': 1417.7,
                               'ratio': 1.1955,
                               'rss_ratio': 0.7701,
                               'win': False},
               'single_cmp': {'k_wall_s': 7.1983,
                              'r_wall_s': 3.5405,
                              'k_rss_mb': 1139.7,
                              'r_rss_mb': 953.2,
                              'ratio': 2.0331,
                              'rss_ratio': 1.1957,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0778,
                               'r_wall_s': 0.1581,
                               'k_rss_mb': 168.9,
                               'r_rss_mb': 474.2,
                               'ratio': 0.4921,
                               'rss_ratio': 0.3562,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 1.7149,
                           'plain_wall_s': 1.7908,
                           'pgo_over_plain_wall': 0.9576,
                           'speedup_pct': 4.24,
                           'pgo_rss_mib': 1099.5,
                           'plain_rss_mib': 1093.7,
                           'pgo_over_plain_rss': 1.0053},
               'note': '1,453 errors (--fast; 1,456 ST). --fast improved -5.8% (1.5813s), default -9.0% '
                       '(2.3069s). Wins default RSS (0.770x), --fast RSS (0.977x), --noCheck 0.492x '
                       '(0.356x RSS), PGO 0.958x. ASan+UBSan clean; --fast gap (1.839x) tracked.'},
 'sentry': {'files': 12957,
            'lines': 2113224,
            'tier': 'large',
            'fast': {'wall_s': 1.1605,
                     'min_wall_s': 1.1587,
                     'rss_mb': 1200.9,
                     'parse_s': 0.146,
                     'bind_s': 0.085,
                     'check_s': 0.812,
                     'non_check_s': 0.349,
                     'types': 1139727,
                     'instantiations': 1197219,
                     'errors': 6668,
                     'errors_runs': [6663, 6668, 6671],
                     'minflt_med': 162743},
            'default': {'wall_s': 1.6006,
                        'min_wall_s': 1.5928,
                        'rss_mb': 1183.4,
                        'parse_s': 0.146,
                        'bind_s': 0.083,
                        'check_s': 1.206,
                        'types': 1114127,
                        'instantiations': 1093220,
                        'errors': 6668,
                        'errors_runs': [6668, 6668, 6668],
                        'minflt_med': 151377},
            'single': {'wall_s': 5.1497,
                       'min_wall_s': 5.1089,
                       'rss_mb': 1213.7,
                       'parse_s': 0.547,
                       'bind_s': 0.348,
                       'check_s': 4.098,
                       'types': 1268207,
                       'instantiations': 1217122,
                       'errors': 6712,
                       'errors_runs': [6712, 6712, 6712],
                       'minflt_med': 133374},
            'rattle_fast': {'wall_s': 1.3326,
                            'min_wall_s': 1.2783,
                            'rss_mb': 1602.6,
                            'check_s': 1.107,
                            'types': 1904998,
                            'instantiations': 5868795,
                            'errs': 1},
            'bun_default': {'rc': 1, 'wall_s': 4.5527, 'rss_mb': 1123.2, 'errs': 1, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.6006,
                            'r_wall_s': 2.3066,
                            'k_rss_mb': 1183.4,
                            'r_rss_mb': 1699.6,
                            'ratio': 0.6939,
                            'rss_ratio': 0.6963,
                            'win': True},
            'single_cmp': {'k_wall_s': 5.1497,
                           'r_wall_s': 5.9417,
                           'k_rss_mb': 1213.7,
                           'r_rss_mb': 1369.0,
                           'ratio': 0.8667,
                           'rss_ratio': 0.8866,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.1381,
                            'r_wall_s': 0.259,
                            'k_rss_mb': 250.6,
                            'r_rss_mb': 738.4,
                            'ratio': 0.5332,
                            'rss_ratio': 0.3394,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.1411,
                        'plain_wall_s': 1.2079,
                        'pgo_over_plain_wall': 0.9447,
                        'speedup_pct': 5.53,
                        'pgo_rss_mib': 1200.3,
                        'plain_rss_mib': 1199.3,
                        'pgo_over_plain_rss': 1.0008},
            'note': 'Wins all 3 modes vs ts-rattle: --fast 1.1605s vs 1.3326s (0.871x, 0.749x RSS), '
                    'default 1.6006s vs 2.3066s (0.694x, 2.84x faster than Bun 1.5.0 4.5527s, 0.696x '
                    'RSS), ST 5.1497s vs 5.9417s (0.867x, 0.887x RSS). 6,663-6,671 errors (-57..-62 vs '
                    'v0.7.9-preview.1).'},
 'vscode': {'files': 11014,
            'lines': 3753164,
            'tier': 'large',
            'fast': {'wall_s': 2.0851,
                     'min_wall_s': 2.0782,
                     'rss_mb': 1748.7,
                     'parse_s': 0.275,
                     'bind_s': 0.175,
                     'check_s': 1.456,
                     'non_check_s': 0.629,
                     'types': 2084367,
                     'instantiations': 1546895,
                     'errors': 8207,
                     'errors_runs': [8195, 8209, 8207],
                     'minflt_med': 358258},
            'default': {'wall_s': 3.0353,
                        'min_wall_s': 2.9852,
                        'rss_mb': 1733.5,
                        'parse_s': 0.271,
                        'bind_s': 0.17,
                        'check_s': 2.351,
                        'types': 2065935,
                        'instantiations': 1487108,
                        'errors': 8216,
                        'errors_runs': [8245, 8216, 8205],
                        'minflt_med': 358807},
            'single': {'wall_s': 10.5741,
                       'min_wall_s': 10.4773,
                       'rss_mb': 1996.3,
                       'parse_s': 1.148,
                       'bind_s': 0.729,
                       'check_s': 8.429,
                       'types': 2197522,
                       'instantiations': 1456389,
                       'errors': 8200,
                       'errors_runs': [8200, 8200, 8200],
                       'minflt_med': 381693},
            'rattle_fast': {'wall_s': 1.9688,
                            'min_wall_s': 1.9282,
                            'rss_mb': 2472.0,
                            'check_s': 1.597,
                            'types': 2879468,
                            'instantiations': 3659803,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 2.6246, 'rss_mb': 1287.8, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 3.0353,
                            'r_wall_s': 2.856,
                            'k_rss_mb': 1733.5,
                            'r_rss_mb': 2450.3,
                            'ratio': 1.0628,
                            'rss_ratio': 0.7075,
                            'win': False},
            'single_cmp': {'k_wall_s': 10.5741,
                           'r_wall_s': 9.2798,
                           'k_rss_mb': 1996.3,
                           'r_rss_mb': 2205.8,
                           'ratio': 1.1395,
                           'rss_ratio': 0.905,
                           'win': False},
            'nocheck_cmp': {'k_wall_s': 0.2161,
                            'r_wall_s': 0.4458,
                            'k_rss_mb': 283.2,
                            'r_rss_mb': 1439.2,
                            'ratio': 0.4847,
                            'rss_ratio': 0.1968,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 2.0371,
                        'plain_wall_s': 2.2632,
                        'pgo_over_plain_wall': 0.9001,
                        'speedup_pct': 9.99,
                        'pgo_rss_mib': 1742.9,
                        'plain_rss_mib': 1741.0,
                        'pgo_over_plain_rss': 1.0011},
            'note': 'Largest repo (3.75M lines). --fast 2.0851s vs 1.9688s (1.059x, 0.707x RSS, Check '
                    '1.456s vs 1.597s win), default RSS 0.707x, ST RSS 0.905x, --noCheck 0.485x (0.197x '
                    'RSS), PGO 0.900x (+10.0%). 8,195-8,209 errors (-10).'}}

# Live tsc-7.1.2 (default) on 8 smaller repos inside 2.5 GiB cap; historical ref for 3 largest & other tools
COMPETITORS_REFERENCE = {
    "trpc-server": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.12, "gc_mb": 218.6, "check_s": 0.037, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.15, "gc_mb": 220.3, "check_s": 0.062, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.185, "rss_mb": 177.9, "check_s": 0.091, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 0.33, "gc_mb": 193.6, "check_s": 0.140, "timeout": False},
    },
    "t3-shared": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.24, "gc_mb": 327.6, "check_s": 0.152, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.43, "gc_mb": 493.6, "check_s": 0.337, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.6305, "rss_mb": 394.8, "check_s": 0.522, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.11, "gc_mb": 638.4, "check_s": 0.789, "timeout": False},
    },
    "typeorm": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.32, "gc_mb": 352.5, "check_s": 0.153, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.49, "gc_mb": 524.3, "check_s": 0.277, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.7017, "rss_mb": 476.0, "check_s": 0.428, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.04, "gc_mb": 484.4, "check_s": 0.498, "timeout": False},
    },
    "t3-client-runtime": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.49, "gc_mb": 482.8, "check_s": 0.400, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.87, "gc_mb": 929.7, "check_s": 0.748, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 1.2683, "rss_mb": 820.4, "check_s": 1.121, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 2.26, "gc_mb": 1251.9, "check_s": 1.746, "timeout": False},
    },
    "excalidraw": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.38, "gc_mb": 471.7, "check_s": 0.280, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.88, "gc_mb": 618.4, "check_s": 0.746, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.9509, "rss_mb": 647.3, "check_s": 0.798, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.43, "gc_mb": 779.9, "check_s": 1.041, "timeout": False},
    },
    "playwright": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.33, "gc_mb": 450.0, "check_s": 0.218, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 0.59, "gc_mb": 706.7, "check_s": 0.432, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 0.7694, "rss_mb": 628.1, "check_s": 0.616, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 1.38, "gc_mb": 841.9, "check_s": 0.916, "timeout": False},
    },
    "t3-mobile": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 0.82, "gc_mb": 730.8, "check_s": 0.652, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 1.40, "gc_mb": 1522.4, "check_s": 1.136, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 2.0801, "rss_mb": 1350.3, "check_s": 1.781, "timeout": False},
        "tsgo": {"rc": 0, "wall_s": 3.48, "gc_mb": 1937.7, "check_s": 2.590, "timeout": False},
    },
    "t3-web": {
        "tsrs-7.1.0": {"rc": 0, "wall_s": 1.18, "gc_mb": 946.4, "check_s": 0.942, "timeout": False},
        "ts-rust-0.8.0": {"rc": 0, "wall_s": 2.25, "gc_mb": 2024.5, "check_s": 1.707, "timeout": False},
        "tsc-7.1.2": {"rc": 0, "wall_s": 3.1293, "rss_mb": 1774.2, "check_s": 2.661, "timeout": False},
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
    "oracle_same": 489,
    "oracle_total": 500,
    "oracle_pct": 97.8,
    "oracle_semantic_same": 492,
    "oracle_different": 11,
    "oracle_crash": 0,
    "oracle_timeouts": 0,
    "asan_hits": 0,
    "asan_checks": 5,
    "trpc_errors": 0,
    "trpc_errors_ce579bf": 1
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
        "evidence": "t3-server improved to 1.5813s (--fast, -5.8%, 1.839x vs ts-rattle) and 2.3069s (default, -9.0%, 1.196x), while --singleThreaded is 7.1983s (2.033x). CPU sampling profiles point to infer_from_signature (1.84%), build_signature_from_declaration_worker (1.62%), instantiate_type_slow (1.47%), get_property_of_type_ex_depth (1.42% --fast, 2.46% --singleThreaded), get_type_at_flow_node (1.27%), instantiate_signature_entry_slow (1.24%), and check_expression_worker (1.23% --fast, 1.90% --singleThreaded).",
        "target": "t3-server, excalidraw (1.557x), t3-web (1.409x)"
    },
    {
        "area": "Lazy deferred conditional branches, JSDoc & JSX memo delivered",
        "evidence": "Live lazy deferred conditional branches eliminated -96 false errors on excalidraw (559 -> 463) and -48 on sentry while cutting t3-server --fast wall and RSS. JsxManagedMemo shrank 578 -> 404 KiB with lazy 35.5 KiB JsxGenericInferMemo, FlatSlab.alloc_slice_raw switched to memcpy, and JS JSDoc @typedef/@property/@param/@returns checking pushed oracle-500 to 489/500. Release commit 237608d adds concrete scalar disjointness for deferred Exclude, restoring trpc-server 1 -> 0 across all 3 modes.",
        "target": "checker__fast_worker_loop held at 4,869 B; top .text symbol down to 27,695 B"
    },
    {
        "area": "Remaining oracle-500 diffs & real-world diagnostics",
        "evidence": "oracle-500 reached 489/500 exact (97.8%, +5 vs v0.7.9-preview.1, +41 vs prior 448/500) and 492/500 semantic (98.4%, 0 regressions, 0 crashes, 0 timeouts). Real-world errors dropped on excalidraw (559 -> 463, -96), sentry (6,723-6,727 -> 6,663-6,671, -57..-62), typeorm (211 -> 195, -16), vscode (8,206-8,216 -> 8,195-8,209, -10), and zod (1,464 -> 1,422, -42 at ce579bf).",
        "target": "8 semantic corner-case diffs, strict checking, excalidraw/t3code/typeorm/sentry/vscode"
    },
    {
        "area": "Shared-host load, parallel variance & syscalls",
        "evidence": "33-cell matrix ran at load 1.42 start (8 smaller repos alongside tsc 7.1.2 inside 2.5 GiB cap), 2.45 -> 1.68 for the remaining 8 cells without tsc 7.1.2, and 4.93 -> 6.12 for vscode reruns. FastSharedPairCache__insert_or_get_slow is 3.11% on excalidraw and 2.18% on t3-web; resolve_name_atom is 2.68% on vscode; libc:syscall is 2.45%-5.57%. Minor parallel error variance remains on playwright (360-361), t3-web (1,764-1,769), t3-server (1,453-1,454 default), sentry (6,663-6,671), and vscode (8,195-8,209 --fast, 8,205-8,245 default).",
        "target": "parallel determinism, shared pair cache misses, directory/file I/O"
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
        commit = "ce579bf"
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
        "snapshot_label": "v0.7.10-preview.1 · Verified 11-Repo Snapshot (PGO + ThinLTO, -gc none + jemalloc)",
        "snapshot": f"matrix {commit} · release 237608d",
        "snapshot_date": snap_date,
        "commit": commit,
        "v_version": v_version,
        "methodology_note": (
            f"Verified 33-cell benchmark matrix at {commit} (v0.7.10-preview.1, {snap_date}, {v_version}, clang 23.1.7; shipped release binary built from 237608d restoring trpc-server 1 -> 0 across all 3 modes; "
            "held-out 14/14 PGO + Clang ThinLTO, -no-bounds-checking -gc none -ljemalloc). All 11 repos ran 1 warmup + 3 counterbalanced rounds via os.wait4 on AMD Ryzen 9 5900X "
            "(load 1.42 start, 2.45 -> 1.68 remaining 8 cells, 4.93 -> 6.12 vscode reruns) against live ts-rattle (7.2.0-dev.20261208.1), Bun 1.5.0 (default), and tsc 7.1.2 (8 smaller repos inside 2.5 GiB cap; "
            "t3-server, sentry, and vscode exceeded 2500M and fall back with tsgo/tsrs/ts-rust to historical reference baselines)."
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
            "tag": "v0.7.10-preview.1",
            "url": "https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.10-preview.1",
            "asset": "kestrel-v0.7.10-preview.1-linux-x86_64.tar.gz",
            "asset_url": "https://github.com/ulises-jeremias/kestrel/releases/download/v0.7.10-preview.1/kestrel-v0.7.10-preview.1-linux-x86_64.tar.gz",
            "binary_bytes": 7499552,
            "binary_sha256": "3b5d3db95ecb5c85dda2affce0887169256078751ad33e611d081821b58a7982",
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
