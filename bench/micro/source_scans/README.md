# Line maps, JSX text and path normalization

Run `v -prod -cc gcc run bench/micro/source_scans` from the repository root.
For comparison, build this same benchmark against the original and changed
sources with `v -prod -cc gcc -o <binary> bench/micro/source_scans`.

Median batch times in milliseconds on an Intel Core i5-12400 with V 0.5.3
(515158d) and GCC 16.2.1. The baseline included the selective package.json
changes and used the original line map, scanner and path code from 33b26f4.
After a warmup for each binary, 15 runs per build alternated execution order
on logical CPU 2. All checksums matched.

| Workload | Before | After | Speedup |
| --- | ---: | ---: | ---: |
| Line map, LF | 5.280 | 4.746 | 1.11× |
| Line map, CRLF | 29.169 | 11.282 | 2.59× |
| Line map, em dash and U+2028 | 29.095 | 10.268 | 2.83× |
| JSX, five-byte text | 36.254 | 36.660 | 0.99× |
| JSX, long text | 20.707 | 5.091 | 4.07× |
| JSX, indentation | 25.402 | 9.144 | 2.78× |
| Short path | 13.715 | 9.454 | 1.45× |
| Clean absolute path | 38.178 | 11.963 | 3.19× |
| Hidden directory | 32.069 | 12.781 | 2.51× |
| Parent segment | 9.611 | 8.843 | 1.09× |

Line maps use 64 passes over roughly 1 MiB with varying start offsets.
JSX cases scan roughly 512 KiB 32 times, including scanner setup and cleanup.
Path cases normalize 256 distinct names 3,000 times each, or 300 times for
the parent segment case. Compare times within each row. The five-byte JSX
case took 1.1% longer. These synthetic workloads isolate individual APIs
and do not measure full compilation.
