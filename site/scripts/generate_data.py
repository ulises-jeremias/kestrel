#!/usr/bin/env python3
"""Generate verified benchmark JSON for the Kestrel GitHub Pages site.

Reads live benchmark JSON via --audit <path> when supplied, or full suite
results from bench/results/**/result.json when schema-compatible. Otherwise
emits the verified c271099 (2027-01-01, v0.7.14-preview.1) benchmark snapshot compiled with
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

PROJECT_NOTES = {'trpc-server': '0 errors across all 3 modes (TS2307=0). Wins --fast (0.0679s vs 0.0685s, 0.991x), '
                '--singleThreaded (0.1579s vs 0.1603s, 0.985x), and --fast Check (0.033s vs 0.035s). '
                'Beats Bun 1.5.0 (0.0718s vs 0.1268s) and tsc 7.1.2 (0.1872s, 0.384x), --noCheck 0.496x '
                '(0.624x RSS), PGO 0.992x (+0.8%).',
 't3-shared': '9 errors across all 3 modes. Wins default wall (0.753x) & RSS (0.883x) and ST RSS '
              '(0.987x). Beats Bun 1.5.0 (0.1537s vs 0.2099s) and tsc 7.1.2 (0.6332s, 0.243x), '
              '--noCheck 0.519x (0.617x RSS), PGO 0.889x (+11.1%).',
 'typeorm': '194 errors (--fast/default; 201 --singleThreaded). Wins --singleThreaded (0.6240s vs '
            '0.7007s, 0.890x) and --fast Check (0.105s vs 0.127s). Beats Bun 1.5.0 (0.2410s vs 0.2486s, '
            '0.969x) and tsc 7.1.2 (0.7143s, 0.337x), --noCheck 0.444x (0.535x RSS), PGO 0.899x '
            '(+10.1%).',
 't3-client-runtime': '632 errors across all 3 modes. Wins default wall (0.647x) & RSS (0.618x), --fast '
                      'RSS (0.974x), and ST RSS (0.923x). Beats Bun 1.5.0 (0.2825s vs 0.4992s) and tsc '
                      '7.1.2 (1.2979s, 0.218x), --noCheck 0.477x (0.490x RSS), PGO 0.891x (+10.9%).',
 'excalidraw': '453 errors (--fast; 452-456 default; 469 ST). ASan+UBSan clean in both --fast and '
               '--singleThreaded on default 8 MiB stack. Wins --singleThreaded (0.7144s vs 0.7455s, '
               '0.958x) and default RSS (0.962x); beats tsc 7.1.2 (0.3939s vs 0.9549s, 0.412x), '
               '--noCheck 0.499x (0.501x RSS), PGO 0.905x (+9.5%).',
 'playwright': '355-356 errors (--fast; 354-356 default; 356 ST). Wins default wall (0.874x) & RSS '
               '(0.908x), --singleThreaded (0.6321s vs 0.6952s, 0.909x), and --fast Check (0.128s vs '
               '0.137s). Beats Bun 1.5.0 (0.2559s vs 0.3234s) and tsc 7.1.2 (0.7889s, 0.324x), '
               '--noCheck 0.529x (0.553x RSS), PGO 0.943x (+5.7%).',
 't3-mobile': '943 errors across all 3 modes. Wins default wall (0.763x) & RSS (0.623x), --fast RSS '
              '(0.935x), and --singleThreaded wall (1.3161s vs 1.3665s, 0.963x) & RSS (0.943x). Beats '
              'Bun 1.5.0 (0.5668s vs 0.5715s) and tsc 7.1.2 (2.0991s, 0.270x), --noCheck 0.538x (0.414x '
              'RSS), PGO 0.887x (+11.3%).',
 't3-web': '1,757-1,760 errors (--fast; 1,755-1,759 default; 1,760 ST). Parallel TS2859 resolved: 0/38 '
           'recorded parallel runs (0/10 --fast repeat, 0/10 default repeat, 0/6 matrix, 0/12 '
           'head-to-head vs v0.7.13-preview.1). Direct head-to-head vs v0.7.13-preview.1: default '
           '-1.81% wall, --fast -1.06% wall / -2.60% CPU. Wins default RSS (0.720x), --fast RSS '
           '(0.943x), ST RSS (0.948x). Beats tsc 7.1.2 (1.2587s vs 3.1768s, 0.396x), --noCheck 0.464x '
           '(0.347x RSS), PGO 0.966x (+3.4%).',
 't3-server': '1,413 errors (--fast, 1,414 default, 1,416 ST). Direct head-to-head vs '
              'v0.7.13-preview.1: default -1.02% wall / -1.44% CPU / -3.2 MiB RSS, ST -0.96% wall / '
              '-1.21% CPU / -1.4 MiB RSS. Wins default RSS (0.719x), --fast RSS (0.908x), --noCheck '
              '0.505x (0.363x RSS), PGO 0.905x (+9.5%). Remaining --fast (1.657x) and ST (1.769x) gap '
              'is an active optimization target.',
 'sentry': 'Wins all 3 modes vs ts-rattle: --fast 1.2080s vs 1.4444s (0.836x, 0.744x RSS, Check 0.716s '
           'vs 1.211s), default 1.5594s vs 2.3881s (0.653x, 2.83x faster than Bun 1.5.0 4.4132s, 0.688x '
           'RSS), ST 4.7023s vs 6.1204s (0.768x, 0.846x RSS, -2.68% wall / -2.59% CPU head-to-head). '
           '6,393 ST errors (TS2859=41 parity across all 3 modes).',
 'vscode': 'Largest repo (3.75M lines). Wins default (2.9628s vs 3.0151s, 0.983x, 0.722x RSS; beats Bun '
           '1.5.0 3.2430s), --singleThreaded (9.1918s vs 9.5450s, 0.963x, 0.845x RSS; head-to-head '
           '-2.93% wall / -15.2 MiB RSS), and --fast Check (1.473s vs 1.693s, 0.718x RSS, -690.8 MiB). '
           'Matrix --fast showed a shared-host load spike (2.5835s vs 2.0693s, 1.248x, load1 5.67/6.10 '
           'after rerun); direct head-to-head vs v0.7.13-preview.1 improved -4.75% wall / -5.86% CPU '
           '(1.9338s vs 2.0303s). --noCheck 0.476x (0.192x RSS), PGO 0.924x (+7.6%). 8,183 ST errors.'}

# Verified snapshot at c271099 (2027-01-01, v0.7.14-preview.1, V 0.5.3 f6e6698, clang 23.1.7)
# 11 repos x 3 modes + --fast --noCheck + PGO vs plain ThinLTO (1 warmup + 3 counterbalanced rounds, os.wait4)
CURRENT_SNAPSHOT = {'trpc-server': {'files': 944,
                 'lines': 210271,
                 'tier': 'medium',
                 'fast': {'wall_s': 0.0679,
                          'min_wall_s': 0.0665,
                          'rss_mb': 162.9,
                          'parse_s': 0.013,
                          'bind_s': 0.005,
                          'check_s': 0.033,
                          'non_check_s': 0.035,
                          'types': 47631,
                          'instantiations': 86469,
                          'errors': 0,
                          'errors_runs': [0, 0, 0],
                          'minflt_med': 14518},
                 'default': {'wall_s': 0.0718,
                             'min_wall_s': 0.0709,
                             'rss_mb': 138.9,
                             'parse_s': 0.012,
                             'bind_s': 0.005,
                             'check_s': 0.037,
                             'types': 46415,
                             'instantiations': 74489,
                             'errors': 0,
                             'errors_runs': [0, 0, 0],
                             'minflt_med': 12099},
                 'single': {'wall_s': 0.1579,
                            'min_wall_s': 0.1552,
                            'rss_mb': 111.2,
                            'parse_s': 0.042,
                            'bind_s': 0.02,
                            'check_s': 0.083,
                            'types': 63386,
                            'instantiations': 97833,
                            'errors': 0,
                            'errors_runs': [0, 0, 0],
                            'minflt_med': 6079},
                 'rattle_fast': {'wall_s': 0.0685,
                                 'min_wall_s': 0.064,
                                 'rss_mb': 125.6,
                                 'check_s': 0.035,
                                 'types': 73466,
                                 'instantiations': 245504,
                                 'errs': 0},
                 'bun_default': {'rc': 0,
                                 'wall_s': 0.1268,
                                 'rss_mb': 115.5,
                                 'errs': 0,
                                 'timeout': False},
                 'default_cmp': {'k_wall_s': 0.0718,
                                 'r_wall_s': 0.0693,
                                 'k_rss_mb': 138.9,
                                 'r_rss_mb': 130.9,
                                 'ratio': 1.0361,
                                 'rss_ratio': 1.0611,
                                 'win': False},
                 'single_cmp': {'k_wall_s': 0.1579,
                                'r_wall_s': 0.1603,
                                'k_rss_mb': 111.2,
                                'r_rss_mb': 106.9,
                                'ratio': 0.985,
                                'rss_ratio': 1.0402,
                                'win': True},
                 'nocheck_cmp': {'k_wall_s': 0.017,
                                 'r_wall_s': 0.0343,
                                 'k_rss_mb': 65.2,
                                 'r_rss_mb': 104.5,
                                 'ratio': 0.4956,
                                 'rss_ratio': 0.6239,
                                 'win': True},
                 'pgo_cmp': {'pgo_wall_s': 0.0696,
                             'plain_wall_s': 0.0702,
                             'pgo_over_plain_wall': 0.9915,
                             'speedup_pct': 0.85,
                             'pgo_rss_mib': 163.4,
                             'plain_rss_mib': 160.8,
                             'pgo_over_plain_rss': 1.0162},
                 'note': '0 errors across all 3 modes (TS2307=0). Wins --fast (0.0679s vs 0.0685s, '
                         '0.991x), --singleThreaded (0.1579s vs 0.1603s, 0.985x), and --fast Check '
                         '(0.033s vs 0.035s). Beats Bun 1.5.0 (0.0718s vs 0.1268s) and tsc 7.1.2 '
                         '(0.1872s, 0.384x), --noCheck 0.496x (0.624x RSS), PGO 0.992x (+0.8%).'},
 't3-shared': {'files': 781,
               'lines': 432149,
               'tier': 't3',
               'fast': {'wall_s': 0.1367,
                        'min_wall_s': 0.1235,
                        'rss_mb': 247.0,
                        'parse_s': 0.017,
                        'bind_s': 0.007,
                        'check_s': 0.096,
                        'non_check_s': 0.041,
                        'types': 192783,
                        'instantiations': 575745,
                        'errors': 9,
                        'errors_runs': [9, 9, 9],
                        'minflt_med': 23449},
               'default': {'wall_s': 0.1537,
                           'min_wall_s': 0.1524,
                           'rss_mb': 219.6,
                           'parse_s': 0.016,
                           'bind_s': 0.007,
                           'check_s': 0.115,
                           'types': 188495,
                           'instantiations': 505944,
                           'errors': 9,
                           'errors_runs': [9, 9, 9],
                           'minflt_med': 20850},
               'single': {'wall_s': 0.4069,
                          'min_wall_s': 0.4,
                          'rss_mb': 180.5,
                          'parse_s': 0.054,
                          'bind_s': 0.026,
                          'check_s': 0.305,
                          'types': 251752,
                          'instantiations': 550252,
                          'errors': 9,
                          'errors_runs': [9, 9, 9],
                          'minflt_med': 12360},
               'rattle_fast': {'wall_s': 0.1124,
                               'min_wall_s': 0.1089,
                               'rss_mb': 215.3,
                               'check_s': 0.073,
                               'types': 196024,
                               'instantiations': 802440,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.2099, 'rss_mb': 177.8, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.1537,
                               'r_wall_s': 0.2042,
                               'k_rss_mb': 219.6,
                               'r_rss_mb': 248.7,
                               'ratio': 0.7527,
                               'rss_ratio': 0.883,
                               'win': True},
               'single_cmp': {'k_wall_s': 0.4069,
                              'r_wall_s': 0.3824,
                              'k_rss_mb': 180.5,
                              'r_rss_mb': 182.8,
                              'ratio': 1.0641,
                              'rss_ratio': 0.9874,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0193,
                               'r_wall_s': 0.0372,
                               'k_rss_mb': 73.9,
                               'r_rss_mb': 119.7,
                               'ratio': 0.5188,
                               'rss_ratio': 0.6174,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.1324,
                           'plain_wall_s': 0.149,
                           'pgo_over_plain_wall': 0.8886,
                           'speedup_pct': 11.14,
                           'pgo_rss_mib': 246.7,
                           'plain_rss_mib': 245.1,
                           'pgo_over_plain_rss': 1.0065},
               'note': '9 errors across all 3 modes. Wins default wall (0.753x) & RSS (0.883x) and ST '
                       'RSS (0.987x). Beats Bun 1.5.0 (0.1537s vs 0.2099s) and tsc 7.1.2 (0.6332s, '
                       '0.243x), --noCheck 0.519x (0.617x RSS), PGO 0.889x (+11.1%).'},
 'typeorm': {'files': 3568,
             'lines': 386097,
             'tier': 'medium',
             'fast': {'wall_s': 0.1993,
                      'min_wall_s': 0.1948,
                      'rss_mb': 296.9,
                      'parse_s': 0.026,
                      'bind_s': 0.016,
                      'check_s': 0.105,
                      'non_check_s': 0.094,
                      'types': 224591,
                      'instantiations': 354674,
                      'errors': 194,
                      'errors_runs': [194, 194, 194],
                      'minflt_med': 28374},
             'default': {'wall_s': 0.241,
                         'min_wall_s': 0.2386,
                         'rss_mb': 268.1,
                         'parse_s': 0.024,
                         'bind_s': 0.015,
                         'check_s': 0.17,
                         'types': 219535,
                         'instantiations': 338576,
                         'errors': 194,
                         'errors_runs': [194, 194, 194],
                         'minflt_med': 25919},
             'single': {'wall_s': 0.624,
                        'min_wall_s': 0.6223,
                        'rss_mb': 222.8,
                        'parse_s': 0.094,
                        'bind_s': 0.066,
                        'check_s': 0.433,
                        'types': 223133,
                        'instantiations': 325089,
                        'errors': 201,
                        'errors_runs': [201, 201, 201],
                        'minflt_med': 13006},
             'rattle_fast': {'wall_s': 0.1801,
                             'min_wall_s': 0.1754,
                             'rss_mb': 251.5,
                             'check_s': 0.127,
                             'types': 176125,
                             'instantiations': 312857,
                             'errs': 0},
             'bun_default': {'rc': 0, 'wall_s': 0.2486, 'rss_mb': 171.4, 'errs': 0, 'timeout': False},
             'default_cmp': {'k_wall_s': 0.241,
                             'r_wall_s': 0.2296,
                             'k_rss_mb': 268.1,
                             'r_rss_mb': 261.2,
                             'ratio': 1.0497,
                             'rss_ratio': 1.0264,
                             'win': False},
             'single_cmp': {'k_wall_s': 0.624,
                            'r_wall_s': 0.7007,
                            'k_rss_mb': 222.8,
                            'r_rss_mb': 217.0,
                            'ratio': 0.8905,
                            'rss_ratio': 1.0267,
                            'win': True},
             'nocheck_cmp': {'k_wall_s': 0.0403,
                             'r_wall_s': 0.0907,
                             'k_rss_mb': 95.8,
                             'r_rss_mb': 179.2,
                             'ratio': 0.4443,
                             'rss_ratio': 0.5346,
                             'win': True},
             'pgo_cmp': {'pgo_wall_s': 0.1896,
                         'plain_wall_s': 0.2108,
                         'pgo_over_plain_wall': 0.8994,
                         'speedup_pct': 10.06,
                         'pgo_rss_mib': 298.9,
                         'plain_rss_mib': 297.4,
                         'pgo_over_plain_rss': 1.005},
             'note': '194 errors (--fast/default; 201 --singleThreaded). Wins --singleThreaded (0.6240s '
                     'vs 0.7007s, 0.890x) and --fast Check (0.105s vs 0.127s). Beats Bun 1.5.0 (0.2410s '
                     'vs 0.2486s, 0.969x) and tsc 7.1.2 (0.7143s, 0.337x), --noCheck 0.444x (0.535x '
                     'RSS), PGO 0.899x (+10.1%).'},
 't3-client-runtime': {'files': 1398,
                       'lines': 480224,
                       'tier': 't3',
                       'fast': {'wall_s': 0.2255,
                                'min_wall_s': 0.2223,
                                'rss_mb': 301.4,
                                'parse_s': 0.021,
                                'bind_s': 0.01,
                                'check_s': 0.179,
                                'non_check_s': 0.047,
                                'types': 307215,
                                'instantiations': 705673,
                                'errors': 632,
                                'errors_runs': [632, 632, 632],
                                'minflt_med': 33233},
                       'default': {'wall_s': 0.2825,
                                   'min_wall_s': 0.2779,
                                   'rss_mb': 273.6,
                                   'parse_s': 0.022,
                                   'bind_s': 0.011,
                                   'check_s': 0.231,
                                   'types': 297487,
                                   'instantiations': 640294,
                                   'errors': 632,
                                   'errors_runs': [632, 632, 632],
                                   'minflt_med': 28151},
                       'single': {'wall_s': 0.842,
                                  'min_wall_s': 0.8374,
                                  'rss_mb': 240.7,
                                  'parse_s': 0.072,
                                  'bind_s': 0.038,
                                  'check_s': 0.713,
                                  'types': 404421,
                                  'instantiations': 698306,
                                  'errors': 632,
                                  'errors_runs': [632, 632, 632],
                                  'minflt_med': 19519},
                       'rattle_fast': {'wall_s': 0.2063,
                                       'min_wall_s': 0.2063,
                                       'rss_mb': 309.6,
                                       'check_s': 0.162,
                                       'types': 326085,
                                       'instantiations': 2828764,
                                       'errs': 0},
                       'bun_default': {'rc': 0,
                                       'wall_s': 0.4992,
                                       'rss_mb': 240.1,
                                       'errs': 0,
                                       'timeout': False},
                       'default_cmp': {'k_wall_s': 0.2825,
                                       'r_wall_s': 0.4368,
                                       'k_rss_mb': 273.6,
                                       'r_rss_mb': 442.9,
                                       'ratio': 0.6467,
                                       'rss_ratio': 0.6177,
                                       'win': True},
                       'single_cmp': {'k_wall_s': 0.842,
                                      'r_wall_s': 0.739,
                                      'k_rss_mb': 240.7,
                                      'r_rss_mb': 260.9,
                                      'ratio': 1.1394,
                                      'rss_ratio': 0.9226,
                                      'win': False},
                       'nocheck_cmp': {'k_wall_s': 0.0219,
                                       'r_wall_s': 0.0459,
                                       'k_rss_mb': 72.5,
                                       'r_rss_mb': 147.9,
                                       'ratio': 0.4771,
                                       'rss_ratio': 0.4902,
                                       'win': True},
                       'pgo_cmp': {'pgo_wall_s': 0.2373,
                                   'plain_wall_s': 0.2664,
                                   'pgo_over_plain_wall': 0.8908,
                                   'speedup_pct': 10.92,
                                   'pgo_rss_mib': 305.4,
                                   'plain_rss_mib': 297.4,
                                   'pgo_over_plain_rss': 1.0269},
                       'note': '632 errors across all 3 modes. Wins default wall (0.647x) & RSS '
                               '(0.618x), --fast RSS (0.974x), and ST RSS (0.923x). Beats Bun 1.5.0 '
                               '(0.2825s vs 0.4992s) and tsc 7.1.2 (1.2979s, 0.218x), --noCheck 0.477x '
                               '(0.490x RSS), PGO 0.891x (+10.9%).'},
 'excalidraw': {'files': 1504,
                'lines': 449971,
                'tier': 'medium',
                'fast': {'wall_s': 0.27,
                         'min_wall_s': 0.2699,
                         'rss_mb': 315.7,
                         'parse_s': 0.026,
                         'bind_s': 0.014,
                         'check_s': 0.206,
                         'non_check_s': 0.064,
                         'types': 162831,
                         'instantiations': 157424,
                         'errors': 453,
                         'errors_runs': [453, 453, 453],
                         'minflt_med': 29519},
                'default': {'wall_s': 0.3939,
                            'min_wall_s': 0.3927,
                            'rss_mb': 303.4,
                            'parse_s': 0.025,
                            'bind_s': 0.014,
                            'check_s': 0.314,
                            'types': 150543,
                            'instantiations': 124933,
                            'errors': 456,
                            'errors_runs': [456, 456, 452],
                            'minflt_med': 25220},
                'single': {'wall_s': 0.7144,
                           'min_wall_s': 0.7133,
                           'rss_mb': 250.1,
                           'parse_s': 0.092,
                           'bind_s': 0.054,
                           'check_s': 0.558,
                           'types': 242344,
                           'instantiations': 136451,
                           'errors': 469,
                           'errors_runs': [469, 469, 469],
                           'minflt_med': 13042},
                'rattle_fast': {'wall_s': 0.1829,
                                'min_wall_s': 0.1566,
                                'rss_mb': 287.4,
                                'check_s': 0.126,
                                'types': 210645,
                                'instantiations': 538274,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3442, 'rss_mb': 231.6, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.3939,
                                'r_wall_s': 0.3189,
                                'k_rss_mb': 303.4,
                                'r_rss_mb': 315.3,
                                'ratio': 1.2352,
                                'rss_ratio': 0.9623,
                                'win': False},
                'single_cmp': {'k_wall_s': 0.7144,
                               'r_wall_s': 0.7455,
                               'k_rss_mb': 250.1,
                               'r_rss_mb': 241.0,
                               'ratio': 0.9583,
                               'rss_ratio': 1.0378,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0258,
                                'r_wall_s': 0.0517,
                                'k_rss_mb': 82.4,
                                'r_rss_mb': 164.6,
                                'ratio': 0.499,
                                'rss_ratio': 0.5006,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2745,
                            'plain_wall_s': 0.3033,
                            'pgo_over_plain_wall': 0.905,
                            'speedup_pct': 9.5,
                            'pgo_rss_mib': 315.3,
                            'plain_rss_mib': 314.3,
                            'pgo_over_plain_rss': 1.0032},
                'note': '453 errors (--fast; 452-456 default; 469 ST). ASan+UBSan clean in both --fast '
                        'and --singleThreaded on default 8 MiB stack. Wins --singleThreaded (0.7144s vs '
                        '0.7455s, 0.958x) and default RSS (0.962x); beats tsc 7.1.2 (0.3939s vs '
                        '0.9549s, 0.412x), --noCheck 0.499x (0.501x RSS), PGO 0.905x (+9.5%).'},
 'playwright': {'files': 1527,
                'lines': 586655,
                'tier': 'medium',
                'fast': {'wall_s': 0.2062,
                         'min_wall_s': 0.2041,
                         'rss_mb': 343.3,
                         'parse_s': 0.03,
                         'bind_s': 0.015,
                         'check_s': 0.128,
                         'non_check_s': 0.078,
                         'types': 226063,
                         'instantiations': 290243,
                         'errors': 355,
                         'errors_runs': [356, 355, 355],
                         'minflt_med': 31929},
                'default': {'wall_s': 0.2559,
                            'min_wall_s': 0.2532,
                            'rss_mb': 326.2,
                            'parse_s': 0.032,
                            'bind_s': 0.017,
                            'check_s': 0.176,
                            'types': 218639,
                            'instantiations': 259389,
                            'errors': 356,
                            'errors_runs': [356, 356, 354],
                            'minflt_med': 27815},
                'single': {'wall_s': 0.6321,
                           'min_wall_s': 0.632,
                           'rss_mb': 279.2,
                           'parse_s': 0.107,
                           'bind_s': 0.063,
                           'check_s': 0.438,
                           'types': 251759,
                           'instantiations': 270864,
                           'errors': 356,
                           'errors_runs': [356, 356, 356],
                           'minflt_med': 16782},
                'rattle_fast': {'wall_s': 0.1793,
                                'min_wall_s': 0.1732,
                                'rss_mb': 319.2,
                                'check_s': 0.137,
                                'types': 352161,
                                'instantiations': 591779,
                                'errs': 0},
                'bun_default': {'rc': 0, 'wall_s': 0.3234, 'rss_mb': 255.9, 'errs': 0, 'timeout': False},
                'default_cmp': {'k_wall_s': 0.2559,
                                'r_wall_s': 0.2928,
                                'k_rss_mb': 326.2,
                                'r_rss_mb': 359.4,
                                'ratio': 0.874,
                                'rss_ratio': 0.9076,
                                'win': True},
                'single_cmp': {'k_wall_s': 0.6321,
                               'r_wall_s': 0.6952,
                               'k_rss_mb': 279.2,
                               'r_rss_mb': 268.8,
                               'ratio': 0.9092,
                               'rss_ratio': 1.0387,
                               'win': True},
                'nocheck_cmp': {'k_wall_s': 0.0323,
                                'r_wall_s': 0.0611,
                                'k_rss_mb': 106.1,
                                'r_rss_mb': 192.0,
                                'ratio': 0.5286,
                                'rss_ratio': 0.5526,
                                'win': True},
                'pgo_cmp': {'pgo_wall_s': 0.2058,
                            'plain_wall_s': 0.2182,
                            'pgo_over_plain_wall': 0.9432,
                            'speedup_pct': 5.68,
                            'pgo_rss_mib': 344.6,
                            'plain_rss_mib': 341.8,
                            'pgo_over_plain_rss': 1.0082},
                'note': '355-356 errors (--fast; 354-356 default; 356 ST). Wins default wall (0.874x) & '
                        'RSS (0.908x), --singleThreaded (0.6321s vs 0.6952s, 0.909x), and --fast Check '
                        '(0.128s vs 0.137s). Beats Bun 1.5.0 (0.2559s vs 0.3234s) and tsc 7.1.2 '
                        '(0.7889s, 0.324x), --noCheck 0.529x (0.553x RSS), PGO 0.943x (+5.7%).'},
 't3-mobile': {'files': 3893,
               'lines': 878179,
               'tier': 't3',
               'fast': {'wall_s': 0.3685,
                        'min_wall_s': 0.3674,
                        'rss_mb': 491.3,
                        'parse_s': 0.051,
                        'bind_s': 0.027,
                        'check_s': 0.248,
                        'non_check_s': 0.12,
                        'types': 439311,
                        'instantiations': 905041,
                        'errors': 943,
                        'errors_runs': [943, 943, 943],
                        'minflt_med': 45052},
               'default': {'wall_s': 0.5668,
                           'min_wall_s': 0.5662,
                           'rss_mb': 462.7,
                           'parse_s': 0.052,
                           'bind_s': 0.028,
                           'check_s': 0.448,
                           'types': 433423,
                           'instantiations': 848527,
                           'errors': 943,
                           'errors_runs': [943, 943, 943],
                           'minflt_med': 40503},
               'single': {'wall_s': 1.3161,
                          'min_wall_s': 1.316,
                          'rss_mb': 423.6,
                          'parse_s': 0.187,
                          'bind_s': 0.103,
                          'check_s': 1.009,
                          'types': 515838,
                          'instantiations': 826249,
                          'errors': 943,
                          'errors_runs': [943, 943, 943],
                          'minflt_med': 27228},
               'rattle_fast': {'wall_s': 0.3469,
                               'min_wall_s': 0.3326,
                               'rss_mb': 525.3,
                               'check_s': 0.245,
                               'types': 535644,
                               'instantiations': 3243416,
                               'errs': 0},
               'bun_default': {'rc': 0, 'wall_s': 0.5715, 'rss_mb': 405.0, 'errs': 0, 'timeout': False},
               'default_cmp': {'k_wall_s': 0.5668,
                               'r_wall_s': 0.7426,
                               'k_rss_mb': 462.7,
                               'r_rss_mb': 743.0,
                               'ratio': 0.7633,
                               'rss_ratio': 0.6227,
                               'win': True},
               'single_cmp': {'k_wall_s': 1.3161,
                              'r_wall_s': 1.3665,
                              'k_rss_mb': 423.6,
                              'r_rss_mb': 449.0,
                              'ratio': 0.9631,
                              'rss_ratio': 0.9434,
                              'win': True},
               'nocheck_cmp': {'k_wall_s': 0.0546,
                               'r_wall_s': 0.1015,
                               'k_rss_mb': 119.4,
                               'r_rss_mb': 288.5,
                               'ratio': 0.5379,
                               'rss_ratio': 0.4139,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 0.3608,
                           'plain_wall_s': 0.4066,
                           'pgo_over_plain_wall': 0.8874,
                           'speedup_pct': 11.26,
                           'pgo_rss_mib': 490.3,
                           'plain_rss_mib': 487.7,
                           'pgo_over_plain_rss': 1.0053},
               'note': '943 errors across all 3 modes. Wins default wall (0.763x) & RSS (0.623x), '
                       '--fast RSS (0.935x), and --singleThreaded wall (1.3161s vs 1.3665s, 0.963x) & '
                       'RSS (0.943x). Beats Bun 1.5.0 (0.5668s vs 0.5715s) and tsc 7.1.2 (2.0991s, '
                       '0.270x), --noCheck 0.538x (0.414x RSS), PGO 0.887x (+11.3%).'},
 't3-web': {'files': 5396,
            'lines': 1234716,
            'tier': 'large',
            'fast': {'wall_s': 0.7183,
                     'min_wall_s': 0.7015,
                     'rss_mb': 712.5,
                     'parse_s': 0.076,
                     'bind_s': 0.04,
                     'check_s': 0.522,
                     'non_check_s': 0.196,
                     'types': 644367,
                     'instantiations': 1053799,
                     'errors': 1760,
                     'errors_runs': [1757, 1760, 1760],
                     'minflt_med': 43602},
            'default': {'wall_s': 1.2587,
                        'min_wall_s': 1.227,
                        'rss_mb': 709.0,
                        'parse_s': 0.076,
                        'bind_s': 0.04,
                        'check_s': 1.1,
                        'types': 666639,
                        'instantiations': 1009118,
                        'errors': 1759,
                        'errors_runs': [1759, 1755, 1759],
                        'minflt_med': 38289},
            'single': {'wall_s': 2.2805,
                       'min_wall_s': 2.2759,
                       'rss_mb': 618.5,
                       'parse_s': 0.271,
                       'bind_s': 0.156,
                       'check_s': 1.846,
                       'types': 757810,
                       'instantiations': 1044462,
                       'errors': 1760,
                       'errors_runs': [1760, 1760, 1760],
                       'minflt_med': 42797},
            'rattle_fast': {'wall_s': 0.5328,
                            'min_wall_s': 0.5131,
                            'rss_mb': 755.3,
                            'check_s': 0.39,
                            'types': 745052,
                            'instantiations': 4376019,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 0.9301, 'rss_mb': 590.5, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.2587,
                            'r_wall_s': 1.0405,
                            'k_rss_mb': 709.0,
                            'r_rss_mb': 984.9,
                            'ratio': 1.2097,
                            'rss_ratio': 0.7199,
                            'win': False},
            'single_cmp': {'k_wall_s': 2.2805,
                           'r_wall_s': 2.1875,
                           'k_rss_mb': 618.5,
                           'r_rss_mb': 652.7,
                           'ratio': 1.0425,
                           'rss_ratio': 0.9476,
                           'win': False},
            'nocheck_cmp': {'k_wall_s': 0.0688,
                            'r_wall_s': 0.1482,
                            'k_rss_mb': 145.3,
                            'r_rss_mb': 418.7,
                            'ratio': 0.4642,
                            'rss_ratio': 0.347,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 0.7259,
                        'plain_wall_s': 0.7517,
                        'pgo_over_plain_wall': 0.9657,
                        'speedup_pct': 3.43,
                        'pgo_rss_mib': 713.7,
                        'plain_rss_mib': 709.4,
                        'pgo_over_plain_rss': 1.0061},
            'note': '1,757-1,760 errors (--fast; 1,755-1,759 default; 1,760 ST). Parallel TS2859 '
                    'resolved: 0/38 recorded parallel runs (0/10 --fast repeat, 0/10 default repeat, '
                    '0/6 matrix, 0/12 head-to-head vs v0.7.13-preview.1). Direct head-to-head vs '
                    'v0.7.13-preview.1: default -1.81% wall, --fast -1.06% wall / -2.60% CPU. Wins '
                    'default RSS (0.720x), --fast RSS (0.943x), ST RSS (0.948x). Beats tsc 7.1.2 '
                    '(1.2587s vs 3.1768s, 0.396x), --noCheck 0.464x (0.347x RSS), PGO 0.966x (+3.4%).'},
 't3-server': {'files': 3107,
               'lines': 1458241,
               'tier': 'large',
               'fast': {'wall_s': 1.4515,
                        'min_wall_s': 1.3902,
                        'rss_mb': 1016.1,
                        'parse_s': 0.09,
                        'bind_s': 0.055,
                        'check_s': 1.334,
                        'non_check_s': 0.117,
                        'types': 1600015,
                        'instantiations': 2947994,
                        'errors': 1413,
                        'errors_runs': [1413, 1413, 1413],
                        'minflt_med': 74651},
               'default': {'wall_s': 1.9964,
                           'min_wall_s': 1.9952,
                           'rss_mb': 1014.3,
                           'parse_s': 0.085,
                           'bind_s': 0.052,
                           'check_s': 1.772,
                           'types': 1570575,
                           'instantiations': 2773223,
                           'errors': 1414,
                           'errors_runs': [1414, 1414, 1414],
                           'minflt_med': 63474},
               'single': {'wall_s': 6.3304,
                          'min_wall_s': 6.3,
                          'rss_mb': 1044.8,
                          'parse_s': 0.288,
                          'bind_s': 0.172,
                          'check_s': 5.91,
                          'types': 2564381,
                          'instantiations': 3333963,
                          'errors': 1416,
                          'errors_runs': [1416, 1416, 1416],
                          'minflt_med': 116535},
               'rattle_fast': {'wall_s': 0.8759,
                               'min_wall_s': 0.8536,
                               'rss_mb': 1119.2,
                               'check_s': 0.78,
                               'types': 1413527,
                               'instantiations': 10128176,
                               'errs': 1},
               'bun_default': {'rc': 1, 'wall_s': 1.4396, 'rss_mb': 804.9, 'errs': 1, 'timeout': False},
               'default_cmp': {'k_wall_s': 1.9964,
                               'r_wall_s': 1.9678,
                               'k_rss_mb': 1014.3,
                               'r_rss_mb': 1410.1,
                               'ratio': 1.0145,
                               'rss_ratio': 0.7193,
                               'win': False},
               'single_cmp': {'k_wall_s': 6.3304,
                              'r_wall_s': 3.5787,
                              'k_rss_mb': 1044.8,
                              'r_rss_mb': 953.1,
                              'ratio': 1.7689,
                              'rss_ratio': 1.0962,
                              'win': False},
               'nocheck_cmp': {'k_wall_s': 0.0783,
                               'r_wall_s': 0.1551,
                               'k_rss_mb': 172.8,
                               'r_rss_mb': 475.8,
                               'ratio': 0.5048,
                               'rss_ratio': 0.3632,
                               'win': True},
               'pgo_cmp': {'pgo_wall_s': 1.534,
                           'plain_wall_s': 1.6943,
                           'pgo_over_plain_wall': 0.9054,
                           'speedup_pct': 9.46,
                           'pgo_rss_mib': 1014.7,
                           'plain_rss_mib': 1011.7,
                           'pgo_over_plain_rss': 1.003},
               'note': '1,413 errors (--fast, 1,414 default, 1,416 ST). Direct head-to-head vs '
                       'v0.7.13-preview.1: default -1.02% wall / -1.44% CPU / -3.2 MiB RSS, ST -0.96% '
                       'wall / -1.21% CPU / -1.4 MiB RSS. Wins default RSS (0.719x), --fast RSS '
                       '(0.908x), --noCheck 0.505x (0.363x RSS), PGO 0.905x (+9.5%). Remaining --fast '
                       '(1.657x) and ST (1.769x) gap is an active optimization target.'},
 'sentry': {'files': 12957,
            'lines': 2113224,
            'tier': 'large',
            'fast': {'wall_s': 1.208,
                     'min_wall_s': 1.1553,
                     'rss_mb': 1191.2,
                     'parse_s': 0.146,
                     'bind_s': 0.085,
                     'check_s': 0.716,
                     'non_check_s': 0.492,
                     'types': 1101583,
                     'instantiations': 1198237,
                     'errors': 6374,
                     'errors_runs': [6373, 6374, 6374],
                     'minflt_med': 141038},
            'default': {'wall_s': 1.5594,
                        'min_wall_s': 1.5593,
                        'rss_mb': 1164.1,
                        'parse_s': 0.142,
                        'bind_s': 0.084,
                        'check_s': 1.16,
                        'types': 1075727,
                        'instantiations': 1085999,
                        'errors': 6379,
                        'errors_runs': [6371, 6379, 6379],
                        'minflt_med': 187741},
            'single': {'wall_s': 4.7023,
                       'min_wall_s': 4.6696,
                       'rss_mb': 1157.1,
                       'parse_s': 0.55,
                       'bind_s': 0.356,
                       'check_s': 3.666,
                       'types': 1274941,
                       'instantiations': 1251621,
                       'errors': 6393,
                       'errors_runs': [6393, 6393, 6393],
                       'minflt_med': 154838},
            'rattle_fast': {'wall_s': 1.4444,
                            'min_wall_s': 1.4391,
                            'rss_mb': 1601.1,
                            'check_s': 1.211,
                            'types': 1910060,
                            'instantiations': 5855000,
                            'errs': 1},
            'bun_default': {'rc': 1, 'wall_s': 4.4132, 'rss_mb': 1124.8, 'errs': 1, 'timeout': False},
            'default_cmp': {'k_wall_s': 1.5594,
                            'r_wall_s': 2.3881,
                            'k_rss_mb': 1164.1,
                            'r_rss_mb': 1691.0,
                            'ratio': 0.653,
                            'rss_ratio': 0.6884,
                            'win': True},
            'single_cmp': {'k_wall_s': 4.7023,
                           'r_wall_s': 6.1204,
                           'k_rss_mb': 1157.1,
                           'r_rss_mb': 1368.6,
                           'ratio': 0.7683,
                           'rss_ratio': 0.8455,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.1305,
                            'r_wall_s': 0.2665,
                            'k_rss_mb': 247.2,
                            'r_rss_mb': 738.9,
                            'ratio': 0.4897,
                            'rss_ratio': 0.3346,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 1.0993,
                        'plain_wall_s': 1.1833,
                        'pgo_over_plain_wall': 0.929,
                        'speedup_pct': 7.1,
                        'pgo_rss_mib': 1198.7,
                        'plain_rss_mib': 1190.9,
                        'pgo_over_plain_rss': 1.0065},
            'note': 'Wins all 3 modes vs ts-rattle: --fast 1.2080s vs 1.4444s (0.836x, 0.744x RSS, '
                    'Check 0.716s vs 1.211s), default 1.5594s vs 2.3881s (0.653x, 2.83x faster than Bun '
                    '1.5.0 4.4132s, 0.688x RSS), ST 4.7023s vs 6.1204s (0.768x, 0.846x RSS, -2.68% wall '
                    '/ -2.59% CPU head-to-head). 6,393 ST errors (TS2859=41 parity across all 3 '
                    'modes).'},
 'vscode': {'files': 11014,
            'lines': 3753164,
            'tier': 'large',
            'fast': {'wall_s': 2.5835,
                     'min_wall_s': 1.9469,
                     'rss_mb': 1762.4,
                     'parse_s': 0.773,
                     'bind_s': 0.444,
                     'check_s': 1.473,
                     'non_check_s': 1.11,
                     'types': 2015247,
                     'instantiations': 1507814,
                     'errors': 8185,
                     'errors_runs': [8178, 8196, 8185],
                     'minflt_med': 364536},
            'default': {'wall_s': 2.9628,
                        'min_wall_s': 2.9021,
                        'rss_mb': 1758.5,
                        'parse_s': 0.616,
                        'bind_s': 0.36,
                        'check_s': 2.244,
                        'types': 1992719,
                        'instantiations': 1434894,
                        'errors': 8199,
                        'errors_runs': [8190, 8199, 8199],
                        'minflt_med': 354687},
            'single': {'wall_s': 9.1918,
                       'min_wall_s': 9.1253,
                       'rss_mb': 1862.0,
                       'parse_s': 1.169,
                       'bind_s': 0.762,
                       'check_s': 7.0,
                       'types': 2197005,
                       'instantiations': 1455760,
                       'errors': 8183,
                       'errors_runs': [8183, 8183, 8183],
                       'minflt_med': 370711},
            'rattle_fast': {'wall_s': 2.0693,
                            'min_wall_s': 2.0201,
                            'rss_mb': 2453.2,
                            'check_s': 1.693,
                            'types': 2878380,
                            'instantiations': 3659646,
                            'errs': 0},
            'bun_default': {'rc': 0, 'wall_s': 3.243, 'rss_mb': 1303.4, 'errs': 0, 'timeout': False},
            'default_cmp': {'k_wall_s': 2.9628,
                            'r_wall_s': 3.0151,
                            'k_rss_mb': 1758.5,
                            'r_rss_mb': 2435.2,
                            'ratio': 0.9827,
                            'rss_ratio': 0.7221,
                            'win': True},
            'single_cmp': {'k_wall_s': 9.1918,
                           'r_wall_s': 9.545,
                           'k_rss_mb': 1862.0,
                           'r_rss_mb': 2204.8,
                           'ratio': 0.963,
                           'rss_ratio': 0.8445,
                           'win': True},
            'nocheck_cmp': {'k_wall_s': 0.2108,
                            'r_wall_s': 0.4431,
                            'k_rss_mb': 276.6,
                            'r_rss_mb': 1439.5,
                            'ratio': 0.4757,
                            'rss_ratio': 0.1922,
                            'win': True},
            'pgo_cmp': {'pgo_wall_s': 2.0696,
                        'plain_wall_s': 2.2389,
                        'pgo_over_plain_wall': 0.9244,
                        'speedup_pct': 7.56,
                        'pgo_rss_mib': 1757.2,
                        'plain_rss_mib': 1758.5,
                        'pgo_over_plain_rss': 0.9993},
            'note': 'Largest repo (3.75M lines). Wins default (2.9628s vs 3.0151s, 0.983x, 0.722x RSS; '
                    'beats Bun 1.5.0 3.2430s), --singleThreaded (9.1918s vs 9.5450s, 0.963x, 0.845x '
                    'RSS; head-to-head -2.93% wall / -15.2 MiB RSS), and --fast Check (1.473s vs '
                    '1.693s, 0.718x RSS, -690.8 MiB). Matrix --fast showed a shared-host load spike '
                    '(2.5835s vs 2.0693s, 1.248x, load1 5.67/6.10 after rerun); direct head-to-head vs '
                    'v0.7.13-preview.1 improved -4.75% wall / -5.86% CPU (1.9338s vs 2.0303s). '
                    '--noCheck 0.476x (0.192x RSS), PGO 0.924x (+7.6%). 8,183 ST errors.'}}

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
                               'wall_s': 0.1872,
                               'rss_mb': 179.8,
                               'check_s': 0.1,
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
                             'wall_s': 0.6332,
                             'rss_mb': 410.6,
                             'check_s': 0.597,
                             'timeout': False},
               'tsgo': {'rc': 0, 'wall_s': 1.11, 'gc_mb': 638.4, 'check_s': 0.789, 'timeout': False}},
 'typeorm': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 0.32, 'gc_mb': 352.5, 'check_s': 0.153, 'timeout': False},
             'ts-rust-0.8.0': {'rc': 0,
                               'wall_s': 0.49,
                               'gc_mb': 524.3,
                               'check_s': 0.277,
                               'timeout': False},
             'tsc-7.1.2': {'rc': 0,
                           'wall_s': 0.7143,
                           'rss_mb': 478.4,
                           'check_s': 0.425,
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
                                     'wall_s': 1.2979,
                                     'rss_mb': 785.7,
                                     'check_s': 1.144,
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
                              'wall_s': 0.9549,
                              'rss_mb': 696.3,
                              'check_s': 0.797,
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
                              'wall_s': 0.7889,
                              'rss_mb': 629.7,
                              'check_s': 0.674,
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
                             'wall_s': 2.0991,
                             'rss_mb': 1403.7,
                             'check_s': 1.804,
                             'timeout': False},
               'tsgo': {'rc': 0, 'wall_s': 3.48, 'gc_mb': 1937.7, 'check_s': 2.59, 'timeout': False}},
 't3-web': {'tsrs-7.1.0': {'rc': 0, 'wall_s': 1.18, 'gc_mb': 946.4, 'check_s': 0.942, 'timeout': False},
            'ts-rust-0.8.0': {'rc': 0,
                              'wall_s': 2.25,
                              'gc_mb': 2024.5,
                              'check_s': 1.707,
                              'timeout': False},
            'tsc-7.1.2': {'rc': 0,
                          'wall_s': 3.1768,
                          'rss_mb': 1783.9,
                          'check_s': 2.636,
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
        "evidence": "Head-to-head vs v0.7.13-preview.1 improved 11/15 core cells (0.991x wall, 0.989x CPU, 11/15 RSS), including t3-server default (-1.02% wall, -3.2 MiB RSS), t3-server ST (-0.96% wall, -1.4 MiB RSS), t3-web --fast (-1.06% wall, -2.60% CPU), and t3-web default (-1.81% wall). Wall time vs ts-rattle still trails on t3-server (1.4515s vs 0.8759s --fast, 1.657x; 6.3304s vs 3.5787s ST, 1.769x), excalidraw (0.2700s vs 0.1829s --fast, 1.476x), and t3-web (0.7183s vs 0.5328s --fast, 1.348x). CPU sampling profiles list instantiate_type_slow (1.87% --fast, 1.76% ST), build_signature_from_declaration_worker (1.34% --fast), union_cmp_struct_top (1.21% --fast), infer_types_dispatch (1.20% --fast), and infer_from_signature_lazy_params_slow (1.15% --fast).",
        "target": "t3-server (1.657x), excalidraw (1.476x), t3-web (1.348x)"
    },
    {
        "area": "Inference, binder, parser & cache-tier wins shipped",
        "evidence": "Ten verified merges since v0.7.13-preview.1 added a rank-indexed locals bitmap inside u_locals and pure-locals fast arm, reusable unmanaged scratch for unused-identifier checks with frozen has_mod_decls bits, right-sized monotonic n_dts/n_fpu/n_rsym tiers with inline single-threaded ArrayMapperL1Slot, outlined get_call_signatures_of_type with a stack [16] signature buffer, zero-frame check_expression_worker (443 B PGO / 389 B plain) and parse_primary_expression (265 B plain), a zero-call n_inf==1 infer_types_memo_try fast path, and deferred arena scanning with SSE2 8-wide candidate scan plus an 8-slot lazy parameter cache. default improved 0.940x -> 0.907x vs ts-rattle and climbed 7/11 -> 8/11 vs Bun 1.5.0 (0.827x); --singleThreaded improved 1.036x -> 1.018x (7/11 wins); --noCheck improved 0.519x -> 0.493x (11/11); and profile-guided optimization improved 0.938x -> 0.920x (11/11).",
        "target": "default 0.907x, ST 1.018x, --noCheck 0.493x, PGO 0.920x"
    },
    {
        "area": "500-case TypeScript conformance & real-world diagnostics",
        "evidence": "Synthetic conformance matches 490/500 (98.0%, 10 diffs) against ts-rust (TypeScript 7.2-dev) and 488/500 (97.6%, 12 diffs) against tsc 7.1.2, with 0 crashes and 0 timeouts. The two baseline-only differences (controlFlowNullishCoalescingFalsyLeft.ts#check and reactJsxReactResolvedNodeNext.tsx#check) match ts-rust. t3-web parallel TS2859 is resolved (0/38 recorded parallel runs: 0/6 matrix, 0/10 --fast repeat, 0/10 default repeat, 0/12 head-to-head vs v0.7.13-preview.1). trpc-server stays at 0 errors across all 3 modes; sentry stays at 6,393 ST (TS2859=41 parity across all 3 modes); vscode stays at 8,183 ST.",
        "target": "remaining 10 corpus diffs vs ts-rust, sentry/vscode/t3code/excalidraw diagnostics"
    },
    {
        "area": "Shared-host load disclosure, GC collector issue & OS overhead",
        "evidence": "Main 33-cell matrix ran on a shared host (load 1.04 -> 2.00; extra 2.00 -> 5.29; head-to-head 5.29 -> 1.59). vscode_fast was rerun once after an initial load spike (initial K=[3.1042, 3.2319, 1.9276]s, R=[3.0483, 2.0516, 2.2640]s, load1 3.23-4.45; rerun 2.5835s vs 2.0693s, 1.248x, load1 5.67/6.10), while direct head-to-head vs v0.7.13-preview.1 improved -4.75% wall / -5.86% CPU (1.9338s vs 2.0303s, load1 3.58/3.52). CPU sampling profiles list libc:syscall at 2.16%-6.00%, libc:[internal] at 2.80%-5.27%, jemalloc:[internal] at 1.21%-2.04%, and FastSharedPairCache::insert_or_get_slow at 2.97% on excalidraw --fast and 1.44% on t3-web --fast. Separately, a -gc boehm parallel-mark collector issue remains open for investigation (release builds use -gc none + jemalloc).",
        "target": "shared pair cache overhead, directory/file I/O syscalls, -gc boehm parallel-mark investigation"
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
        commit = "c271099"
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
        "snapshot_label": "v0.7.14-preview.1 · Verified 11-Repo Snapshot (PGO + ThinLTO, -gc none + jemalloc)",
        "snapshot": f"main @ {commit}",
        "snapshot_date": snap_date,
        "commit": commit,
        "v_version": v_version,
        "methodology_note": (
            f"Verified 33-cell benchmark matrix at {commit} (v0.7.14-preview.1, {snap_date}, {v_version}, clang 23.1.7; "
            "profile-guided optimization trained on 7 separate repositories across 14 clean runs + Clang ThinLTO, -no-bounds-checking -gc none -ljemalloc). "
            "All 11 repos ran 1 warmup + 3 counterbalanced rounds via os.wait4 on AMD Ryzen 9 5900X "
            "(shared host load 1.04 -> 2.00; extra checks 2.00 -> 5.29; head-to-head 5.29 -> 1.59). "
            "Transparency notes: vscode_fast was rerun once after an initial load spike (rerun 2.5835s vs 2.0693s, 1.248x, load1 5.67/6.10; "
            "direct head-to-head vs v0.7.13-preview.1 improved -4.75% wall / -5.86% CPU); t3-web parallel TS2859 is resolved (0/38 recorded parallel runs); "
            "sentry keeps TS2859=41 parity across all 3 modes; a -gc boehm parallel-mark collector issue remains open for investigation. "
            "Live rivals: ts-rattle (7.2.0-dev.20261208.1), Bun 1.5.0 (default), and tsc 7.1.2 (8 smaller repos inside 2.5 GiB cap; "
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
            "tag": "v0.7.14-preview.1",
            "url": "https://github.com/ulises-jeremias/kestrel/releases/tag/v0.7.14-preview.1",
            "asset": "kestrel-v0.7.14-preview.1-linux-x86_64.tar.gz",
            "asset_url": "https://github.com/ulises-jeremias/kestrel/releases/download/v0.7.14-preview.1/kestrel-v0.7.14-preview.1-linux-x86_64.tar.gz",
            "binary_bytes": 7708448,
            "binary_sha256": "299f47374d2c8630e695f524000f2a1c610ac14d051926a759b1ef0bd2931d67",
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
