#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads live benchmark JSON via --audit <path> when supplied, or full suite
results from bench/results/**/result.json when schema-compatible. Otherwise
emits the verified c9283bf (2027-01-01, v0.7.15-preview.1) benchmark snapshot compiled with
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

PROJECT_NOTES = {'trpc-server': '0 errors across all 3 modes (TS2307=0). Wins --fast (0.0659s vs 0.0682s, 0.966x), '
                '--singleThreaded (0.1566s vs 0.1619s, 0.967x), and --fast Check (0.035s vs 0.037s). '
                'Beats Bun 1.5.0 (0.0703s vs 0.1294s) and tsc 7.1.2 (0.1854s, 0.379x), --noCheck 0.480x '
                '(0.614x RSS), PGO 0.945x (+5.5%).',
 't3-shared': '9 errors across all 3 modes. Wins default wall (0.740x) & RSS (0.902x) and ST RSS '
              '(0.988x). Beats Bun 1.5.0 (0.1539s vs 0.2086s) and tsc 7.1.2 (0.6429s, 0.239x), '
              '--noCheck 0.540x (0.606x RSS), PGO 0.924x (+7.6%).',
 'typeorm': '194 errors (--fast/default; 201 --singleThreaded). Wins --singleThreaded (0.6130s vs '
            '0.7005s, 0.875x). Beats Bun 1.5.0 (0.2408s vs 0.2450s, 0.983x) and tsc 7.1.2 (0.7166s, '
            '0.336x), --noCheck 0.470x (0.520x RSS), PGO 0.948x (+5.2%).',
 't3-client-runtime': '632 errors across all 3 modes. Wins default wall (0.661x) & RSS (0.636x), --fast '
                      'RSS (0.987x), and ST RSS (0.924x). Beats Bun 1.5.0 (0.2810s vs 0.5005s) and tsc '
                      '7.1.2 (1.2883s, 0.218x), --noCheck 0.480x (0.488x RSS), PGO 0.884x (+11.6%).',
 'excalidraw': '453-454 errors (--fast; 451-454 default; 469 ST). ASan+UBSan clean in both --fast and '
               '--singleThreaded on default 8 MiB stack. Wins --singleThreaded (0.7047s vs 0.7361s, '
               '0.957x) and default RSS (0.951x); beats tsc 7.1.2 (0.3819s vs 0.9349s, 0.408x), '
               '--noCheck 0.536x (0.497x RSS), PGO 0.902x (+9.8%).',
 'playwright': '356-357 errors (--fast; 356 default/ST). Wins default wall (0.871x) & RSS (0.910x), '
               '--singleThreaded (0.6174s vs 0.6934s, 0.890x), and --fast Check (0.130s vs 0.131s). '
               'Beats Bun 1.5.0 (0.2471s vs 0.3148s) and tsc 7.1.2 (0.7848s, 0.315x), --noCheck 0.496x '
               '(0.528x RSS), PGO 0.937x (+6.3%).',
 't3-mobile': '943 errors across all 3 modes. Wins default wall (0.763x) & RSS (0.641x), --fast RSS '
              '(0.946x), and --singleThreaded wall (1.3302s vs 1.3553s, 0.982x) & RSS (0.947x). Default '
              'got faster (0.5668s -> 0.5539s), tying Bun 1.5.0 (0.5537s, 1.0004x); beats tsc 7.1.2 '
              '(2.2220s, 0.249x), --noCheck 0.538x (0.399x RSS), PGO 0.942x (+5.8%).',
 't3-web': '1,757-1,759 errors (--fast; 1,755-1,759 default; 1,760 ST). Parallel TS2859 resolved: 0/38 '
           'recorded parallel runs (0/6 matrix, 0/10 --fast repeat, 0/10 default repeat, 0/12 '
           'head-to-head vs v0.7.14-preview.1). Direct head-to-head vs v0.7.14-preview.1: --fast -1.88% '
           'wall / -1.98% CPU, ST -0.93% wall / -0.97% CPU. Wins default RSS (0.731x), --fast RSS '
           '(0.967x), ST RSS (0.954x). Beats tsc 7.1.2 (1.2696s vs 3.2249s, 0.394x), --noCheck 0.478x '
           '(0.342x RSS), PGO 0.971x (+2.9%).',
 't3-server': '1,413 errors (--fast, 1,414 default, 1,416 ST). Direct head-to-head vs '
              'v0.7.14-preview.1: --fast -1.83% wall / -3.58% CPU, default -2.01% wall / -0.62% CPU, ST '
              '-1.15% wall / -1.15% CPU. Wins default RSS (0.720x), --fast RSS (0.904x), --noCheck '
              '0.530x (0.377x RSS), PGO 0.831x (+16.9%). Remaining --fast (1.676x) and ST (1.755x) gap '
              'is an active optimization target.',
 'sentry': 'Wins all 3 modes vs ts-rattle: --fast 1.1547s vs 1.3910s (0.830x, 0.738x RSS, Check 0.747s '
           'vs 1.109s; head-to-head -2.00% wall / -1.61% CPU), default 1.5689s vs 2.4175s (0.649x, '
           '2.95x faster than Bun 1.5.0 4.6345s, 0.696x RSS), ST 4.6874s vs 6.0390s (0.776x, 0.847x '
           'RSS, -1.21% CPU head-to-head). 6,393 ST errors (TS2859=41 parity across all 3 modes).',
 'vscode': 'Largest repo (3.75M lines). Wins default (2.9916s vs 3.2877s, 0.910x, 0.722x RSS), '
           '--singleThreaded (9.3924s vs 9.6495s, 0.973x, 0.845x RSS), and --fast Check (1.312s vs '
           '1.787s, 0.724x RSS, -667.4 MiB). Matrix --fast showed a shared-host load spike (2.6788s vs '
           '2.0642s, 1.298x, load1 5.20 after rerun); direct head-to-head vs v0.7.14-preview.1 improved '
           '-2.60% wall / -2.92% CPU (1.9897s vs 2.0428s). --noCheck 0.511x (0.196x RSS), PGO 0.906x '
           '(+9.4%). 8,183 ST errors.'}

# Verified snapshot at c9283bf (2027-01-01, v0.7.15-preview.1, V 0.5.3 f6e6698, clang 23.1.7)
# 11 repos x 3 modes + --fast --noCheck + PGO vs plain ThinLTO (1 warmup + 3 counterbalanced rounds, os.wait4)
CURRENT_SNAPSHOT = {'trpc-server': {'files': 944,
                 'lines': 210271,
                 'tier': 'medium',
                 'fast': {'wall_s': 0.0659,
                          'min_wall_s': 0.0649,
                          'rss_mb': 163.5,
                          'parse_s': 0.013,
                          'bind_s': 0.005,
                          'check_s': 0.035,
                          'non_check_s': 0.031,
                          'types': 47567,
                          'instantiations': 86433,
                          'errors': 0,
                          'errors_runs': [0, 0, 0],
                          'minflt_med': 12709},
                 'default': {'wall_s': 0.0703,
                             'min_wall_s': 0.0686,
                             'rss_mb': 144.4,
                             'parse_s': 0.013,
                             'bind_s': 0.006,
                             'check_s': 0.037,
                             'types': 45967,
                             'instantiations': 73380,
                             'errors': 0,
                             'errors_runs': [0, 0, 0],
                             'minflt_med': 10604},
                 'single': {'wall_s': 0.1566,
                            'min_wall_s': 0.1556,
                            'rss_mb': 112.5,
                            'parse_s': 0.044,
                            'bind_s': 0.02,
                            'check_s': 0.08,
                            'types': 63386,
                            'instantiations': 97833,
                            'errors': 0,
                            'errors_runs': [0, 0, 0],
                            'minflt_med': 5074},
                 'rattle_fast': {'wall_s': 0.0682,
                                 'min_wall_s': 0.0661,
                                 'rss_mb': 129.3,
                                 'check_s': 0.037,
                                 'types': 72233,
                                 'instantiations': 242698,
                                 'errs': 0},
                 'bun_default': {'rc': 0,
                                 'wall_s': 0.1294,
                                 'rss_mb': 115.8,
                                 'errs': 0,
                                 'timeout': False},
                 'default_cmp': {'k_wall_s': 0.0703,
                                 'r_wall_s': 0.0688,
                                 'k_rss_mb': 144.4,
                                 'r_rss_mb': 130.8,
                                 'ratio': 1.0218,
                                 'rss_ratio': 1.104,
                                 'win': False},
                 'single_cmp': {'k_wall_s': 0.1566,
                                'r_wall_s': 0.1619,
                                'k_rss_mb': 112.5,
                                'r_rss_mb': 104.9,
                                'ratio': 0.9673,
                                'rss_ratio': 1.0724,
                                'win': True},
                 'nocheck_cmp': {'k_wall_s': 0.0179,
                                 'r_wall_s': 0.0373,
                                 'k_rss_mb': 65.6,
                                 'r_rss_mb': 106.9,
                                 'ratio': 0.4799,
                                 'rss_ratio': 0.6137,
                                 'win': True},
                 'pgo_cmp': {'pgo_wall_s': 0.0684,
                             'plain_wall_s': 0.0724,
                             'pgo_over_plain_wall': 0.9448,
                             'speedup_pct': 5.52,
                             'pgo_rss_mib': 162.1,
                             'plain_rss_mib': 163.0,
                             'pgo_over_plain_rss': 0.9945},
                 'note': '0 errors across all 3 modes (TS2307=0). Wins --fast (0.0659s vs 0.0682s, '
                         '0.966x), --singleThreaded (0.1566s vs 0.1619s, 0.967x), and --fast Check '
                         '(0.035s vs 0.037s). Beats Bun 1.5.0 (0.0703s vs 0.1294s) and tsc 7.1.2 '
                         '(0.1854s, 0.379x), --noCheck 0.480x (0.614x RSS), PGO 0.945x (+5.5%).'},
 't3-shared': {'files': 781,
               'lines': 432149,
               'tier': 't3',
               'fast': {'wall_s': 0.1371,
                        'min_wall_s': 0.137,
                        'rss_mb': 253.2,
                        'parse_s': 0.018,
                        'bind_s': 0.007,
                        'check_s': 0.095,
                        'non_check_s': 0.042,
                        'types': 192399,
                        'instantiations': 576574,
                        'errors': 9,
                        'errors_runs': [9, 9, 9],
                        'minflt_med': 23070},
               'default': {'wall_s': 0.1539,
                           'min_wall_s': 0.1513,
                           'rss_mb': 224.5,
                           'parse_s': 0.017,
                           'bind_s': 0.007,
                           'check_s': 0.111,
                           'types': 186895,
                           'instantiations': 501224,
                           'errors': 9,
                           'errors_runs': [9, 9, 9],
                           'minflt_med': 20689},
               'single': {'wall_s': 0.4017,
                          'min_wall_s': 0.4014,
                          'rss_mb': 182.3,
                          'parse_s': 0.057,
                          'bind_s': 0.027,
                          'check_s': 0.314,
                          'types': 251752,
                          'instantiations': 550252,
                          'errors': 9,
                          'errors_runs': [9, 9, 9],
                          'minflt_med': 11755},
               'rattle_fast': {'wall_s': 0.1104,
                               'min_wall_s': 0.1032,
                               'rss_mb': 216.9,
                               'check_s': 0.074,
                               'types': 200182,
                               'instantiations': 823297,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.2086, 'rss_mb': 178.4, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.1539,
                               'r_wall_s': 0.208,
                               'k_rss_mb': 224.5,
                               'r_rss_mb': 248.9,
                               'ratio': 0.7399,
                               'rss_ratio': 0.902,
                               'win': True},
               'single_cmp': {'k_wall_s': 0.4017,
                              'r_wall_s': 0.3825,
                              'k_rss_mb': 182.3,
                              'r_rss_mb': 184.5,
                              'ratio': 1.0502,
                              'rss_ratio': 0.9881,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0197,
                               'r_wall_s': 0.0365,
                               'k_rss_mb': 73.8,
                               'r_rss_mb': 121.7,
                               'ratio': 0.5397,
                               'rss_ratio': 0.6064,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.1384,
                           'plain_wall_s': 0.1498,
                           'pgo_over_plain_wall': 0.9239,
                           'speedup_pct': 7.61,
                           'pgo_rss_mib': 250.1,
                           'plain_rss_mib': 249.6,
                           'pgo_over_plain_rss': 1.002},
               'note': '9 errors across all 3 modes. Wins default wall (0.740x) & RSS (0.902x) and ST '
                       'RSS (0.988x). Beats Bun 1.5.0 (0.1539s vs 0.2086s) and tsc 7.1.2 (0.6429s, '
                       '0.239x), --noCheck 0.540x (0.606x RSS), PGO 0.924x (+7.6%).'},
 'typeorm': {'files': 3568,
             'lines': 386097,
             'tier': 'medium',
             'fast': {'wall_s': 0.1955,
                      'min_wall_s': 0.1903,
                      'rss_mb': 301.3,
                      'parse_s': 0.025,
                      'bind_s': 0.017,
                      'check_s': 0.121,
                      'non_check_s': 0.075,
                      'types': 223887,
                      'instantiations': 351790,
                      'errors': 194,
                      'errors_runs': [194, 194, 194],
                      'minflt_med': 27172},
             'default': {'wall_s': 0.2408,
                         'min_wall_s': 0.2386,
                         'rss_mb': 275.7,
                         'parse_s': 0.024,
                         'bind_s': 0.015,
                         'check_s': 0.162,
                         'types': 219023,
                         'instantiations': 336677,
                         'errors': 194,
                         'errors_runs': [194, 194, 194],
                         'minflt_med': 23159},
             'single': {'wall_s': 0.613,
                        'min_wall_s': 0.6129,
                        'rss_mb': 227.6,
                        'parse_s': 0.092,
                        'bind_s': 0.067,
                        'check_s': 0.426,
                        'types': 223133,
                        'instantiations': 325089,
                        'errors': 201,
                        'errors_runs': [201, 201, 201],
                        'minflt_med': 12067},
             'rattle_fast': {'wall_s': 0.1806,
                             'min_wall_s': 0.1763,
                             'rss_mb': 253.3,
                             'check_s': 0.118,
                             'types': 175416,
                             'instantiations': 313303,
                             'errs': 0},
             'bun_default': {'rc': 0, 'wall_s': 0.245, 'rss_mb': 172.5, 'errs': 0, 'timeout': False},
             'default_cmp': {'k_wall_s': 0.2408,
                             'r_wall_s': 0.2308,
                             'k_rss_mb': 275.7,
                             'r_rss_mb': 257.0,
                             'ratio': 1.0433,
                             'rss_ratio': 1.0728,
                             'win': False},
             'single_cmp': {'k_wall_s': 0.613,
                            'r_wall_s': 0.7005,
                            'k_rss_mb': 227.6,
                            'r_rss_mb': 216.7,
                            'ratio': 0.8751,
                            'rss_ratio': 1.0503,
                            'win': True},
             'nocheck_cmp': {'k_wall_s': 0.041,
                             'r_wall_s': 0.0873,
                             'k_rss_mb': 94.3,
                             'r_rss_mb': 181.2,
                             'ratio': 0.4696,
                             'rss_ratio': 0.5204,
                             'win': True},
             'pgo_cmp': {'pgo_wall_s': 0.2001,
                         'plain_wall_s': 0.211,
                         'pgo_over_plain_wall': 0.9483,
                         'speedup_pct': 5.17,
                         'pgo_rss_mib': 303.5,
                         'plain_rss_mib': 301.8,
                         'pgo_over_plain_rss': 1.0056},
             'note': '194 errors (--fast/default; 201 --singleThreaded). Wins --singleThreaded (0.6130s '
                     'vs 0.7005s, 0.875x). Beats Bun 1.5.0 (0.2408s vs 0.2450s, 0.983x) and tsc 7.1.2 '
                     '(0.7166s, 0.336x), --noCheck 0.470x (0.520x RSS), PGO 0.948x (+5.2%).'},
 't3-client-runtime': {'files': 1398,
                       'lines': 480224,
                       'tier': 't3',
                       'fast': {'wall_s': 0.2303,
                                'min_wall_s': 0.228,
                                'rss_mb': 303.2,
                                'parse_s': 0.021,
                                'bind_s': 0.009,
                                'check_s': 0.177,
                                'non_check_s': 0.053,
                                'types': 308751,
                                'instantiations': 713321,
                                'errors': 632,
                                'errors_runs': [632, 632, 632],
                                'minflt_med': 31175},
                       'default': {'wall_s': 0.281,
                                   'min_wall_s': 0.2776,
                                   'rss_mb': 280.1,
                                   'parse_s': 0.023,
                                   'bind_s': 0.011,
                                   'check_s': 0.226,
                                   'types': 295695,
                                   'instantiations': 629494,
                                   'errors': 632,
                                   'errors_runs': [632, 632, 632],
                                   'minflt_med': 26828},
                       'single': {'wall_s': 0.8321,
                                  'min_wall_s': 0.8267,
                                  'rss_mb': 241.1,
                                  'parse_s': 0.072,
                                  'bind_s': 0.038,
                                  'check_s': 0.711,
                                  'types': 404421,
                                  'instantiations': 698306,
                                  'errors': 632,
                                  'errors_runs': [632, 632, 632],
                                  'minflt_med': 18398},
                       'rattle_fast': {'wall_s': 0.2129,
                                       'min_wall_s': 0.2086,
                                       'rss_mb': 307.2,
                                       'check_s': 0.167,
                                       'types': 327503,
                                       'instantiations': 2828448,
                                       'errs': 0},
                       'bun_default': {'rc': 0,
                                       'wall_s': 0.5005,
                                       'rss_mb': 238.5,
                                       'errs': 0,
                                       'timeout': False},
                       'default_cmp': {'k_wall_s': 0.281,
                                       'r_wall_s': 0.4253,
                                       'k_rss_mb': 280.1,
                                       'r_rss_mb': 440.6,
                                       'ratio': 0.6607,
                                       'rss_ratio': 0.6357,
                                       'win': True},
                       'single_cmp': {'k_wall_s': 0.8321,
                                      'r_wall_s': 0.7238,
                                      'k_rss_mb': 241.1,
                                      'r_rss_mb': 260.8,
                                      'ratio': 1.1496,
                                      'rss_ratio': 0.9245,
                                      'win': False},
                       'nocheck_cmp': {'k_wall_s': 0.0219,
                                       'r_wall_s': 0.0456,
                                       'k_rss_mb': 72.5,
                                       'r_rss_mb': 148.5,
                                       'ratio': 0.4803,
                                       'rss_ratio': 0.4882,
                                       'win': True},
                       'pgo_cmp': {'pgo_wall_s': 0.2335,
                                   'plain_wall_s': 0.2641,
                                   'pgo_over_plain_wall': 0.8841,
                                   'speedup_pct': 11.59,
                                   'pgo_rss_mib': 306.5,
                                   'plain_rss_mib': 302.6,
                                   'pgo_over_plain_rss': 1.0129},
                       'note': '632 errors across all 3 modes. Wins default wall (0.661x) & RSS '
                               '(0.636x), --fast RSS (0.987x), and ST RSS (0.924x). Beats Bun 1.5.0 '
                               '(0.2810s vs 0.5005s) and tsc 7.1.2 (1.2883s, 0.218x), --noCheck 0.480x '
                               '(0.488x RSS), PGO 0.884x (+11.6%).'},
 'excalidraw': {'files': 1504,
                'lines': 449971,
                'tier': 'medium',
                'fast': {'wall_s': 0.2686,
                         'min_wall_s': 0.2672,
                         'rss_mb': 321.7,
                         'parse_s': 0.024,
                         'bind_s': 0.012,
                         'check_s': 0.204,
                         'non_check_s': 0.065,
                         'types': 164111,
                         'instantiations': 157986,
                         'errors': 453,
                         'errors_runs': [453, 453, 454],
                         'minflt_med': 26724},
                'default': {'wall_s': 0.3819,
                            'min_wall_s': 0.3697,
                            'rss_mb': 303.3,
                            'parse_s': 0.026,
                            'bind_s': 0.014,
                            'check_s': 0.335,
                            'types': 154127,
                            'instantiations': 128234,
                            'errors': 453,
                            'errors_runs': [451, 453, 454],
                            'minflt_med': 22870},
                'single': {'wall_s': 0.7047,
                           'min_wall_s': 0.7038,
                           'rss_mb': 248.2,
                           'parse_s': 0.087,
                           'bind_s': 0.051,
                           'check_s': 0.542,
                           'types': 242344,
                           'instantiations': 136451,
                           'errors': 469,
                           'errors_runs': [469, 469, 469],
                           'minflt_med': 11520},
                'rattle_fast': {'wall_s': 0.1796,
                                'min_wall_s': 0.1676,
                                'rss_mb': 288.2,
                                'check_s': 0.127,
                                'types': 212728,
                                'instantiations': 540217,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3014, 'rss_mb': 231.4, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.3819,
                                'r_wall_s': 0.3025,
                                'k_rss_mb': 303.3,
                                'r_rss_mb': 318.8,
                                'ratio': 1.2625,
                                'rss_ratio': 0.9514,
                                'win': False},
                'single_cmp': {'k_wall_s': 0.7047,
                               'r_wall_s': 0.7361,
                               'k_rss_mb': 248.2,
                               'r_rss_mb': 240.9,
                               'ratio': 0.9573,
                               'rss_ratio': 1.0303,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0276,
                                'r_wall_s': 0.0515,
                                'k_rss_mb': 81.7,
                                'r_rss_mb': 164.4,
                                'ratio': 0.5359,
                                'rss_ratio': 0.497,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2711,
                            'plain_wall_s': 0.3004,
                            'pgo_over_plain_wall': 0.9025,
                            'speedup_pct': 9.75,
                            'pgo_rss_mib': 319.5,
                            'plain_rss_mib': 320.6,
                            'pgo_over_plain_rss': 0.9966},
                'note': '453-454 errors (--fast; 451-454 default; 469 ST). ASan+UBSan clean in both '
                        '--fast and --singleThreaded on default 8 MiB stack. Wins --singleThreaded '
                        '(0.7047s vs 0.7361s, 0.957x) and default RSS (0.951x); beats tsc 7.1.2 '
                        '(0.3819s vs 0.9349s, 0.408x), --noCheck 0.536x (0.497x RSS), PGO 0.902x '
                        '(+9.8%).'},
 'playwright': {'files': 1527,
                'lines': 586655,
                'tier': 'medium',
                'fast': {'wall_s': 0.2001,
                         'min_wall_s': 0.1989,
                         'rss_mb': 347.4,
                         'parse_s': 0.033,
                         'bind_s': 0.017,
                         'check_s': 0.13,
                         'non_check_s': 0.07,
                         'types': 223759,
                         'instantiations': 286172,
                         'errors': 356,
                         'errors_runs': [357, 356, 356],
                         'minflt_med': 29502},
                'default': {'wall_s': 0.2471,
                            'min_wall_s': 0.2417,
                            'rss_mb': 325.9,
                            'parse_s': 0.032,
                            'bind_s': 0.017,
                            'check_s': 0.169,
                            'types': 217871,
                            'instantiations': 258470,
                            'errors': 356,
                            'errors_runs': [356, 356, 356],
                            'minflt_med': 24951},
                'single': {'wall_s': 0.6174,
                           'min_wall_s': 0.6173,
                           'rss_mb': 282.9,
                           'parse_s': 0.103,
                           'bind_s': 0.06,
                           'check_s': 0.43,
                           'types': 251759,
                           'instantiations': 270864,
                           'errors': 356,
                           'errors_runs': [356, 356, 356],
                           'minflt_med': 15267},
                'rattle_fast': {'wall_s': 0.1919,
                                'min_wall_s': 0.1912,
                                'rss_mb': 321.6,
                                'check_s': 0.131,
                                'types': 358952,
                                'instantiations': 605714,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3148, 'rss_mb': 257.0, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.2471,
                                'r_wall_s': 0.2837,
                                'k_rss_mb': 325.9,
                                'r_rss_mb': 358.2,
                                'ratio': 0.871,
                                'rss_ratio': 0.9098,
                                'win': True},
                'single_cmp': {'k_wall_s': 0.6174,
                               'r_wall_s': 0.6934,
                               'k_rss_mb': 282.9,
                               'r_rss_mb': 266.9,
                               'ratio': 0.8904,
                               'rss_ratio': 1.0599,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0292,
                                'r_wall_s': 0.0589,
                                'k_rss_mb': 99.2,
                                'r_rss_mb': 187.9,
                                'ratio': 0.4958,
                                'rss_ratio': 0.5279,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2028,
                            'plain_wall_s': 0.2164,
                            'pgo_over_plain_wall': 0.9372,
                            'speedup_pct': 6.28,
                            'pgo_rss_mib': 349.3,
                            'plain_rss_mib': 344.5,
                            'pgo_over_plain_rss': 1.0139},
                'note': '356-357 errors (--fast; 356 default/ST). Wins default wall (0.871x) & RSS '
                        '(0.910x), --singleThreaded (0.6174s vs 0.6934s, 0.890x), and --fast Check '
                        '(0.130s vs 0.131s). Beats Bun 1.5.0 (0.2471s vs 0.3148s) and tsc 7.1.2 '
                        '(0.7848s, 0.315x), --noCheck 0.496x (0.528x RSS), PGO 0.937x (+6.3%).'},
 't3-mobile': {'files': 3893,
               'lines': 878179,
               'tier': 't3',
               'fast': {'wall_s': 0.3689,
                        'min_wall_s': 0.3573,
                        'rss_mb': 493.5,
                        'parse_s': 0.051,
                        'bind_s': 0.025,
                        'check_s': 0.254,
                        'non_check_s': 0.115,
                        'types': 435983,
                        'instantiations': 892020,
                        'errors': 943,
                        'errors_runs': [943, 943, 943],
                        'minflt_med': 43545},
               'default': {'wall_s': 0.5539,
                           'min_wall_s': 0.5445,
                           'rss_mb': 473.4,
                           'parse_s': 0.052,
                           'bind_s': 0.027,
                           'check_s': 0.444,
                           'types': 427279,
                           'instantiations': 815495,
                           'errors': 943,
                           'errors_runs': [943, 943, 943],
                           'minflt_med': 40082},
               'single': {'wall_s': 1.3302,
                          'min_wall_s': 1.3283,
                          'rss_mb': 425.2,
                          'parse_s': 0.186,
                          'bind_s': 0.106,
                          'check_s': 1.005,
                          'types': 515838,
                          'instantiations': 826249,
                          'errors': 943,
                          'errors_runs': [943, 943, 943],
                          'minflt_med': 25510},
               'rattle_fast': {'wall_s': 0.3412,
                               'min_wall_s': 0.34,
                               'rss_mb': 521.5,
                               'check_s': 0.24,
                               'types': 537410,
                               'instantiations': 3245303,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.5537, 'rss_mb': 404.0, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.5539,
                               'r_wall_s': 0.7255,
                               'k_rss_mb': 473.4,
                               'r_rss_mb': 739.1,
                               'ratio': 0.7635,
                               'rss_ratio': 0.6405,
                               'win': True},
               'single_cmp': {'k_wall_s': 1.3302,
                              'r_wall_s': 1.3553,
                              'k_rss_mb': 425.2,
                              'r_rss_mb': 448.9,
                              'ratio': 0.9815,
                              'rss_ratio': 0.9472,
                              'win': True},
               'nocheck_cmp': {'k_wall_s': 0.0561,
                               'r_wall_s': 0.1042,
                               'k_rss_mb': 115.8,
                               'r_rss_mb': 290.5,
                               'ratio': 0.5384,
                               'rss_ratio': 0.3986,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.3763,
                           'plain_wall_s': 0.3997,
                           'pgo_over_plain_wall': 0.9415,
                           'speedup_pct': 5.85,
                           'pgo_rss_mib': 488.6,
                           'plain_rss_mib': 491.7,
                           'pgo_over_plain_rss': 0.9937},
               'note': '943 errors across all 3 modes. Wins default wall (0.763x) & RSS (0.641x), '
                       '--fast RSS (0.946x), and --singleThreaded wall (1.3302s vs 1.3553s, 0.982x) & '
                       'RSS (0.947x). Default got faster (0.5668s -> 0.5539s), tying Bun 1.5.0 '
                       '(0.5537s, 1.0004x); beats tsc 7.1.2 (2.2220s, 0.249x), --noCheck 0.538x (0.399x '
                       'RSS), PGO 0.942x (+5.8%).'},
 't3-web': {'files': 5396,
            'lines': 1234716,
            'tier': 'large',
            'fast': {'wall_s': 0.7018,
                     'min_wall_s': 0.6709,
                     'rss_mb': 717.9,
                     'parse_s': 0.075,
                     'bind_s': 0.039,
                     'check_s': 0.547,
                     'non_check_s': 0.155,
                     'types': 650767,
                     'instantiations': 1041017,
                     'errors': 1759,
                     'errors_runs': [1759, 1759, 1757],
                     'minflt_med': 37611},
            'default': {'wall_s': 1.2696,
                        'min_wall_s': 1.2348,
                        'rss_mb': 718.7,
                        'parse_s': 0.076,
                        'bind_s': 0.039,
                        'check_s': 1.115,
                        'types': 672015,
                        'instantiations': 1010926,
                        'errors': 1757,
                        'errors_runs': [1759, 1755, 1757],
                        'minflt_med': 33472},
            'single': {'wall_s': 2.2931,
                       'min_wall_s': 2.268,
                       'rss_mb': 622.9,
                       'parse_s': 0.267,
                       'bind_s': 0.155,
                       'check_s': 1.817,
                       'types': 757810,
                       'instantiations': 1044462,
                       'errors': 1760,
                       'errors_runs': [1760, 1760, 1760],
                       'minflt_med': 41814},
            'rattle_fast': {'wall_s': 0.536,
                            'min_wall_s': 0.5283,
                            'rss_mb': 742.5,
                            'check_s': 0.384,
                            'types': 745299,
                            'instantiations': 4342583,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 0.9019, 'rss_mb': 589.2, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.2696,
                            'r_wall_s': 1.0605,
                            'k_rss_mb': 718.7,
                            'r_rss_mb': 983.5,
                            'ratio': 1.1972,
                            'rss_ratio': 0.7308,
                            'win': False},
            'single_cmp': {'k_wall_s': 2.2931,
                           'r_wall_s': 2.1674,
                           'k_rss_mb': 622.9,
                           'r_rss_mb': 652.7,
                           'ratio': 1.058,
                           'rss_ratio': 0.9543,
                           'win': False},
            'nocheck_cmp': {'k_wall_s': 0.0698,
                            'r_wall_s': 0.146,
                            'k_rss_mb': 142.3,
                            'r_rss_mb': 416.1,
                            'ratio': 0.4781,
                            'rss_ratio': 0.342,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 0.7577,
                        'plain_wall_s': 0.7802,
                        'pgo_over_plain_wall': 0.9712,
                        'speedup_pct': 2.88,
                        'pgo_rss_mib': 698.1,
                        'plain_rss_mib': 700.9,
                        'pgo_over_plain_rss': 0.996},
            'note': '1,757-1,759 errors (--fast; 1,755-1,759 default; 1,760 ST). Parallel TS2859 '
                    'resolved: 0/38 recorded parallel runs (0/6 matrix, 0/10 --fast repeat, 0/10 '
                    'default repeat, 0/12 head-to-head vs v0.7.14-preview.1). Direct head-to-head vs '
                    'v0.7.14-preview.1: --fast -1.88% wall / -1.98% CPU, ST -0.93% wall / -0.97% CPU. '
                    'Wins default RSS (0.731x), --fast RSS (0.967x), ST RSS (0.954x). Beats tsc 7.1.2 '
                    '(1.2696s vs 3.2249s, 0.394x), --noCheck 0.478x (0.342x RSS), PGO 0.971x (+2.9%).'},
 't3-server': {'files': 3107,
               'lines': 1458241,
               'tier': 'large',
               'fast': {'wall_s': 1.4621,
                        'min_wall_s': 1.4053,
                        'rss_mb': 1008.8,
                        'parse_s': 0.086,
                        'bind_s': 0.049,
                        'check_s': 1.266,
                        'non_check_s': 0.196,
                        'types': 1601807,
                        'instantiations': 2941300,
                        'errors': 1413,
                        'errors_runs': [1413, 1413, 1413],
                        'minflt_med': 112716},
               'default': {'wall_s': 1.9895,
                           'min_wall_s': 1.9808,
                           'rss_mb': 1020.0,
                           'parse_s': 0.088,
                           'bind_s': 0.054,
                           'check_s': 1.774,
                           'types': 1572367,
                           'instantiations': 2796552,
                           'errors': 1414,
                           'errors_runs': [1414, 1414, 1414],
                           'minflt_med': 104195},
               'single': {'wall_s': 6.2922,
                          'min_wall_s': 6.2635,
                          'rss_mb': 1047.1,
                          'parse_s': 0.29,
                          'bind_s': 0.171,
                          'check_s': 5.699,
                          'types': 2564381,
                          'instantiations': 3333963,
                          'errors': 1416,
                          'errors_runs': [1416, 1416, 1416],
                          'minflt_med': 110912},
               'rattle_fast': {'wall_s': 0.8723,
                               'min_wall_s': 0.8659,
                               'rss_mb': 1116.4,
                               'check_s': 0.717,
                               'types': 1421197,
                               'instantiations': 10114175,
                               'errs': 1},
               'bun_default': {'rc': 1, 'wall_s': 1.4418, 'rss_mb': 797.8, 'errs': 1, 'timeout': False},
               'default_cmp': {'k_wall_s': 1.9895,
                               'r_wall_s': 1.9541,
                               'k_rss_mb': 1020.0,
                               'r_rss_mb': 1416.6,
                               'ratio': 1.0181,
                               'rss_ratio': 0.72,
                               'win': False},
               'single_cmp': {'k_wall_s': 6.2922,
                              'r_wall_s': 3.5856,
                              'k_rss_mb': 1047.1,
                              'r_rss_mb': 951.5,
                              'ratio': 1.7549,
                              'rss_ratio': 1.1005,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0802,
                               'r_wall_s': 0.1513,
                               'k_rss_mb': 173.9,
                               'r_rss_mb': 461.3,
                               'ratio': 0.5301,
                               'rss_ratio': 0.377,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 1.4766,
                           'plain_wall_s': 1.7771,
                           'pgo_over_plain_wall': 0.8309,
                           'speedup_pct': 16.91,
                           'pgo_rss_mib': 991.2,
                           'plain_rss_mib': 992.2,
                           'pgo_over_plain_rss': 0.999},
               'note': '1,413 errors (--fast, 1,414 default, 1,416 ST). Direct head-to-head vs '
                       'v0.7.14-preview.1: --fast -1.83% wall / -3.58% CPU, default -2.01% wall / '
                       '-0.62% CPU, ST -1.15% wall / -1.15% CPU. Wins default RSS (0.720x), --fast RSS '
                       '(0.904x), --noCheck 0.530x (0.377x RSS), PGO 0.831x (+16.9%). Remaining --fast '
                       '(1.676x) and ST (1.755x) gap is an active optimization target.'},
 'sentry': {'files': 12957,
            'lines': 2113224,
            'tier': 'large',
            'fast': {'wall_s': 1.1547,
                     'min_wall_s': 1.1419,
                     'rss_mb': 1182.1,
                     'parse_s': 0.144,
                     'bind_s': 0.083,
                     'check_s': 0.747,
                     'non_check_s': 0.408,
                     'types': 1102607,
                     'instantiations': 1190085,
                     'errors': 6377,
                     'errors_runs': [6374, 6385, 6377],
                     'minflt_med': 163131},
            'default': {'wall_s': 1.5689,
                        'min_wall_s': 1.5334,
                        'rss_mb': 1177.1,
                        'parse_s': 0.147,
                        'bind_s': 0.085,
                        'check_s': 1.165,
                        'types': 1074447,
                        'instantiations': 1087420,
                        'errors': 6379,
                        'errors_runs': [6378, 6379, 6383],
                        'minflt_med': 170631},
            'single': {'wall_s': 4.6874,
                       'min_wall_s': 4.6669,
                       'rss_mb': 1158.2,
                       'parse_s': 0.545,
                       'bind_s': 0.348,
                       'check_s': 3.649,
                       'types': 1274941,
                       'instantiations': 1251621,
                       'errors': 6393,
                       'errors_runs': [6393, 6393, 6393],
                       'minflt_med': 153963},
            'rattle_fast': {'wall_s': 1.391,
                            'min_wall_s': 1.3742,
                            'rss_mb': 1601.2,
                            'check_s': 1.109,
                            'types': 1902964,
                            'instantiations': 5869808,
                            'errs': 1},
            'bun_default': {'rc': 1, 'wall_s': 4.6345, 'rss_mb': 1121.7, 'errs': 1, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.5689,
                            'r_wall_s': 2.4175,
                            'k_rss_mb': 1177.1,
                            'r_rss_mb': 1690.6,
                            'ratio': 0.649,
                            'rss_ratio': 0.6963,
                            'win': True},
            'single_cmp': {'k_wall_s': 4.6874,
                           'r_wall_s': 6.039,
                           'k_rss_mb': 1158.2,
                           'r_rss_mb': 1367.9,
                           'ratio': 0.7762,
                           'rss_ratio': 0.8467,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.1365,
                            'r_wall_s': 0.2353,
                            'k_rss_mb': 250.9,
                            'r_rss_mb': 724.8,
                            'ratio': 0.5801,
                            'rss_ratio': 0.3462,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.2395,
                        'plain_wall_s': 1.3006,
                        'pgo_over_plain_wall': 0.953,
                        'speedup_pct': 4.7,
                        'pgo_rss_mib': 1185.8,
                        'plain_rss_mib': 1175.5,
                        'pgo_over_plain_rss': 1.0088},
            'note': 'Wins all 3 modes vs ts-rattle: --fast 1.1547s vs 1.3910s (0.830x, 0.738x RSS, '
                    'Check 0.747s vs 1.109s; head-to-head -2.00% wall / -1.61% CPU), default 1.5689s vs '
                    '2.4175s (0.649x, 2.95x faster than Bun 1.5.0 4.6345s, 0.696x RSS), ST 4.6874s vs '
                    '6.0390s (0.776x, 0.847x RSS, -1.21% CPU head-to-head). 6,393 ST errors (TS2859=41 '
                    'parity across all 3 modes).'},
 'vscode': {'files': 11014,
            'lines': 3753164,
            'tier': 'large',
            'fast': {'wall_s': 2.6788,
                     'min_wall_s': 2.1974,
                     'rss_mb': 1750.4,
                     'parse_s': 0.763,
                     'bind_s': 0.434,
                     'check_s': 1.312,
                     'non_check_s': 1.367,
                     'types': 2009359,
                     'instantiations': 1503689,
                     'errors': 8182,
                     'errors_runs': [8178, 8182, 8190],
                     'minflt_med': 403412},
            'default': {'wall_s': 2.9916,
                        'min_wall_s': 2.9517,
                        'rss_mb': 1740.8,
                        'parse_s': 0.531,
                        'bind_s': 0.31,
                        'check_s': 2.241,
                        'types': 1993231,
                        'instantiations': 1441829,
                        'errors': 8187,
                        'errors_runs': [8187, 8232, 8187],
                        'minflt_med': 409267},
            'single': {'wall_s': 9.3924,
                       'min_wall_s': 9.3208,
                       'rss_mb': 1861.7,
                       'parse_s': 1.269,
                       'bind_s': 0.792,
                       'check_s': 7.092,
                       'types': 2197005,
                       'instantiations': 1455760,
                       'errors': 8183,
                       'errors_runs': [8183, 8183, 8183],
                       'minflt_med': 441138},
            'rattle_fast': {'wall_s': 2.0642,
                            'min_wall_s': 2.0338,
                            'rss_mb': 2417.8,
                            'check_s': 1.787,
                            'types': 2881753,
                            'instantiations': 3662403,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 2.8338, 'rss_mb': 1292.6, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 2.9916,
                            'r_wall_s': 3.2877,
                            'k_rss_mb': 1740.8,
                            'r_rss_mb': 2410.0,
                            'ratio': 0.9099,
                            'rss_ratio': 0.7223,
                            'win': True},
            'single_cmp': {'k_wall_s': 9.3924,
                           'r_wall_s': 9.6495,
                           'k_rss_mb': 1861.7,
                           'r_rss_mb': 2204.2,
                           'ratio': 0.9734,
                           'rss_ratio': 0.8446,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.2124,
                            'r_wall_s': 0.4153,
                            'k_rss_mb': 281.6,
                            'r_rss_mb': 1438.6,
                            'ratio': 0.5114,
                            'rss_ratio': 0.1957,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.9966,
                        'plain_wall_s': 2.2046,
                        'pgo_over_plain_wall': 0.9057,
                        'speedup_pct': 9.43,
                        'pgo_rss_mib': 1749.3,
                        'plain_rss_mib': 1744.1,
                        'pgo_over_plain_rss': 1.003},
            'note': 'Largest repo (3.75M lines). Wins default (2.9916s vs 3.2877s, 0.910x, 0.722x RSS), '
                    '--singleThreaded (9.3924s vs 9.6495s, 0.973x, 0.845x RSS), and --fast Check '
                    '(1.312s vs 1.787s, 0.724x RSS, -667.4 MiB). Matrix --fast showed a shared-host '
                    'load spike (2.6788s vs 2.0642s, 1.298x, load1 5.20 after rerun); direct '
                    'head-to-head vs v0.7.14-preview.1 improved -2.60% wall / -2.92% CPU (1.9897s vs '
                    '2.0428s). --noCheck 0.511x (0.196x RSS), PGO 0.906x (+9.4%). 8,183 ST errors.'}}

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
                               'wall_s': 0.1854,
                               'rss_mb': 176.1,
                               'check_s': 0.094,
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
                             'wall_s': 0.6429,
                             'rss_mb': 396.8,
                             'check_s': 0.539,
                             'timeout': False},
               'tsgo': {'rc': 0, 'wall_s': 1.11, 'gc_mb': 638.4, 'check_s': 0.789, 'timeout': False}},
 'typeorm': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 0.32, 'gc_mb': 352.5, 'check_s': 0.153, 'timeout': False},
             'ts-rust-0.8.0': {'rc': 0,
                               'wall_s': 0.49,
                               'gc_mb': 524.3,
                               'check_s': 0.277,
                               'timeout': False},
             'tsc-7.1.2': {'rc': 0,
                           'wall_s': 0.7166,
                           'rss_mb': 476.2,
                           'check_s': 0.416,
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
                                     'wall_s': 1.2883,
                                     'rss_mb': 789.5,
                                     'check_s': 1.207,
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
                              'wall_s': 0.9349,
                              'rss_mb': 645.4,
                              'check_s': 0.777,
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
                              'wall_s': 0.7848,
                              'rss_mb': 625.6,
                              'check_s': 0.609,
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
                             'wall_s': 2.222,
                             'rss_mb': 1348.2,
                             'check_s': 1.872,
                             'timeout': False},
               'tsgo': {'rc': 0, 'wall_s': 3.48, 'gc_mb': 1937.7, 'check_s': 2.59, 'timeout': False}},
 't3-web': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 1.18, 'gc_mb': 946.4, 'check_s': 0.942, 'timeout': False},
            'ts-rust-0.8.0': {'rc': 0,
                              'wall_s': 2.25,
                              'gc_mb': 2024.5,
                              'check_s': 1.707,
                              'timeout': False},
            'tsc-7.1.2': {'rc': 0,
                          'wall_s': 3.2249,
                          'rss_mb': 1782.3,
                          'check_s': 2.668,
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

OPTIMIZATION_ROADMAP = [
    {
        "area": "t3-server, excalidraw & t3-web parallel wall-time gap",
        "evidence": "Head-to-head vs v0.7.14-preview.1 improved 11/15 core cells (0.996x wall, 0.995x CPU, 2/15 RSS), including --fast 5/5 wall (t3-server -1.83% wall / -3.58% CPU, t3-web -1.88% wall / -1.98% CPU, sentry -2.00% wall / -1.61% CPU, vscode -2.60% wall / -2.92% CPU, excalidraw -0.04%), t3-server default (-2.01% wall), and --singleThreaded 5/5 CPU (t3-server -1.15%, excalidraw -1.66% wall). Wall time vs ts-rattle still trails on t3-server (1.4621s vs 0.8723s --fast, 1.676x; 6.2922s vs 3.5856s ST, 1.755x), excalidraw (0.2686s vs 0.1796s --fast, 1.496x), and t3-web (0.7018s vs 0.5360s --fast, 1.309x). CPU sampling profiles list instantiate_type_slow (1.49% --fast, 1.56% ST), infer_from_signature_lazy_params_slow (1.33% --fast), instantiate_signature_entry_slow (1.24% --fast), and resolve_symbol_with_meaning_miss (1.22% --fast on t3-server, 2.73% on vscode).",
        "target": "t3-server (1.676x), excalidraw (1.496x), t3-web (1.309x)"
    },
    {
        "area": "Caching, SWAR atom hash, direct I/O & alias-bit wins shipped",
        "evidence": "Five verified merges since v0.7.14-preview.1 added an AtomTable-backed string literal L1 cache, SWAR atom hashing with a 4,096-entry cache, pre-interned this_atom, and deduplicated collect_unused_refs_in_node (12,229 B -> 11,327 B PGO); removed pre-check purge_allocator_pages and switched to direct openat/read/close with cloned non-OS stat_ keys; GC-scanned CallArgCache under -gc boehm while short-circuiting infer_types_dispatch, lazy slots, and flow walks; simplified publish_single_call_sig_member_fresh (836 B -> 272 B standard ThinLTO, 814 B PGO); and cached the immutable merged alias bit in extra_u8, probed union_cmp cache-first with a widened sort key, inlined resolve_name_atom_checked, and dropped premature dts PREFETCHW hints. default improved 0.907x -> 0.900x vs ts-rattle (6/11 wall, 9/11 RSS), --fast improved 1.179x -> 1.170x, and --singleThreaded improved 1.018x -> 1.017x (7/11 wall, 6/11 RSS).",
        "target": "default 0.900x, ST 1.017x, --fast 1.170x, PGO 0.921x"
    },
    {
        "area": "500-case TypeScript conformance & real-world diagnostics",
        "evidence": "Synthetic conformance matches 490/500 (98.0%, 10 diffs) against ts-rust (TypeScript 7.2-dev) and 488/500 (97.6%, 12 diffs) against tsc 7.1.2, with 0 crashes and 0 timeouts. The two baseline-only differences (controlFlowNullishCoalescingFalsyLeft.ts#check and reactJsxReactResolvedNodeNext.tsx#check) match ts-rust. t3-web parallel TS2859 is resolved (0/38 recorded parallel runs: 0/6 matrix, 0/10 --fast repeat, 0/10 default repeat, 0/12 head-to-head vs v0.7.14-preview.1). trpc-server stays at 0 errors across all 3 modes; sentry stays at 6,393 ST (TS2859=41 parity across all 3 modes); vscode stays at 8,183 ST.",
        "target": "remaining 10 corpus diffs vs ts-rust, sentry/vscode/t3code/excalidraw diagnostics"
    },
    {
        "area": "Shared-host load disclosure, GC collector progress & OS overhead",
        "evidence": "Main 33-cell matrix ran on a shared host (load 1.12 -> 1.94; extra checks 1.94 -> 6.19; head-to-head 6.19 -> 1.81). vscode_fast was rerun once after an initial load spike (initial K=[2.8201, 3.1304, 2.1339]s, R=[3.9955, 2.0454, 2.3258]s, load1 3.52-4.59; rerun 2.6788s vs 2.0642s, 1.298x, load1 5.20), while direct head-to-head vs v0.7.14-preview.1 improved -2.60% wall / -2.92% CPU (1.9897s vs 2.0428s, load1 4.38/4.27). On Bun 1.5.0 default, Kestrel holds 6/11 wins (0.843x geomean); t3-mobile improved 0.5668s -> 0.5539s for a 1.0004x tie vs Bun's 0.5537s. CPU sampling profiles list libc:sem_trywait at 2.07%-4.53%, libc:syscall at 0.99%-1.46% on excalidraw/sentry/t3-web --fast, libc:[internal] at 2.97%-5.39%, jemalloc:[internal] at 0.90%-1.80%, and FastSharedPairCache::insert_or_get_slow at 3.01% on excalidraw --fast and 1.41% on t3-web --fast. A -gc boehm parallel-mark collector issue remains open (progress: GC-scanning CallArgCache cut spurious TS2307 on sentry GC_MARKERS=1 from 2,938 to 130; release builds use -gc none + jemalloc).",
        "target": "shared pair cache overhead, wrapper/syscall overhead, -gc boehm parallel-mark investigation"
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
        commit = "c9283bf"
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
        "snapshot_label": "v0.7.15-preview.1 · Verified 11-Repo Snapshot (PGO + ThinLTO, -gc none + jemalloc)",
        "snapshot": f"main @ {commit}",
        "snapshot_date": snap_date,
        "commit": commit,
        "v_version": v_version,
        "methodology_note": (
            f"Verified 33-cell benchmark matrix at {commit} (v0.7.15-preview.1, {snap_date}, {v_version}, clang 23.1.7; "
            "profile-guided optimization trained on 7 separate repositories across 14 clean runs + Clang ThinLTO, -no-bounds-checking -gc none -ljemalloc). "
            "All 11 repos ran 1 warmup + 3 counterbalanced rounds via os.wait4 on AMD Ryzen 9 5900X "
            "(shared host load 1.12 -> 1.94; extra checks 1.94 -> 6.19; head-to-head 6.19 -> 1.81). "
            "Transparency notes: vscode_fast was rerun once after an initial load spike (rerun 2.6788s vs 2.0642s, 1.298x, load1 5.20; "
            "direct head-to-head vs v0.7.14-preview.1 improved -2.60% wall / -2.92% CPU); t3-web parallel TS2859 is resolved (0/38 recorded parallel runs); "
            "sentry keeps TS2859=41 parity across all 3 modes; a -gc boehm parallel-mark collector issue remains open "
            "(progress: GC-scanning CallArgCache reduced spurious TS2307 on sentry GC_MARKERS=1 from 2,938 to 130). "
            "Live rivals: ts-rattle (7.2.0-dev.20261208.1), Bun 1.5.0 (default, 6/11 wins, 0.843x; t3-mobile 1.0004x tie at 0.5539s), "
            "and tsc 7.1.2 (8 smaller repos inside 2.5 GiB cap; "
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
            "tag": "v0.7.15-preview.1",
            "url": "https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.15-preview.1",
            "asset": "kestrel-v0.7.15-preview.1-linux-x86_64.tar.gz",
            "asset_url": "https://github.com/ulises-jeremias/kestrel/releases/download/v0.7.15-preview.1/kestrel-v0.7.15-preview.1-linux-x86_64.tar.gz",
            "binary_bytes": 7778088,
            "binary_sha256": "91961758fb50c05cb78a8982351ae793e1fdbf94164fe22b922c874b9a643529",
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
