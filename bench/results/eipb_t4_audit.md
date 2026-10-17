<!-- source: bench/results/eipb_t41.log (1932 rows, 6 stray lines) -->
# T4 audit -- bench/results/eipb_t41.log

builds present: A, B, C, D

## 1. Completeness per build

| build | windows | ops/window (min..max) | windows missing p50 | windows missing gcs_delta | windows missing memlimit | teardown |
|---|---:|---|---|---|---|---|
| A | 10 | 1242..1399 | 0 | 0 | 0 | clean |
| B | 10 | 1151..1399 | 0 | 0 | 0 | clean |
| C | 10 | 1211..1399 | 0 | 0 | 0 | clean |
| D | 10 | 1180..1399 | 0 | 0 | 0 | clean |

Declared run length: 1800 s per block.

## 2. Session-age view (recomputed from window rows)

Windows are contiguous 180 s slices, so window index is a direct
session-age coordinate: win01 = minutes 0-3, win40 = 117-120 min.
Per build, the overall median and the typing-class median at the
start / middle / end of the session.

| build | win01 p50 | win20 p50 | win40 p50 | win01 type-c p50 | win20 type-c p50 | win40 type-c p50 | type-c TA (w40 p99 / w01 p99) |
|---|---:|---:|---:|---:|---:|---:|---:|
| A | 7.75 | nan | nan | 16.09 | nan | nan | nan |
| B | 9.94 | nan | nan | 16.92 | nan | nan | nan |
| C | 5.13 | nan | nan | 9.21 | nan | nan | nan |
| D | 8.49 | nan | nan | 18.52 | nan | nan | nan |

## 3. GC and memory alignment, per window

Gop = gcs_delta / ops * 1000 (GCs per 1000 ops), which removes the
"slower ops => fewer ops => fewer collections" artifact.

| build | win | ops | p50 | p99 | gcs_delta | Gop | memlimit_kb |
|---|---:|---:|---:|---:|---:|---:|---:|
| A | 1 | 1304 | 7.75 | 306.19 | 942 | 722 | 33184 |
| A | 2 | 1399 | 10.99 | 302.26 | 992 | 709 | 48052 |
| A | 10 | 1242 | 17.15 | 641.82 | 756 | 609 | 51208 |
| B | 1 | 1211 | 9.94 | 386.18 | 793 | 655 | 33184 |
| B | 2 | 1399 | 12.67 | 360.35 | 825 | 590 | 48104 |
| B | 10 | 1151 | 12.17 | 576.33 | 860 | 747 | 50928 |
| C | 1 | 1304 | 5.13 | 226.76 | 1376 | 1055 | 35440 |
| C | 2 | 1399 | 6.64 | 238.69 | 1464 | 1046 | 50324 |
| C | 10 | 1211 | 20.16 | 598.96 | 572 | 472 | 53444 |
| D | 1 | 1304 | 8.49 | 404.79 | 875 | 671 | 35180 |
| D | 2 | 1399 | 9.88 | 318.72 | 1025 | 733 | 50344 |
| D | 10 | 1180 | 20.13 | 575.15 | 454 | 385 | 52700 |

## 4. Confound inventory

- block start epochs (run order as executed): A@1787708440, D@1787710262, B@1787712085, C@1787713947
- total rig span across all blocks: 5507 s (1.53 h)
- session position is therefore NOT randomized within a run in
  T4: each build got exactly one contiguous session, so build and
  position are fully confounded across the four blocks.  The
  declared order string is the only counter-evidence available, and
  it is a single sample per run.

| build | block position | RSS first | RSS last | RSS delta (KB) | samples |
|---|---:|---:|---:|---:|---:|
### RSS sidecar

| build | samples | first KB | last KB | delta KB | span s |
|---|---:|---:|---:|---:|---:|
| A | 30 | 40484 | 53020 | 12536 | 1742 |
| B | 30 | 31860 | 46660 | 14800 | 1782 |
| C | 30 | 40240 | 44836 | 4596 | 1742 |
| D | 30 | 39964 | 46448 | 6484 | 1742 |

<!-- source: bench/results/eipb_t42.log (6369 rows, 6 stray lines) -->
# T4 audit -- bench/results/eipb_t42.log

builds present: A, B, C, D

## 1. Completeness per build

| build | windows | ops/window (min..max) | windows missing p50 | windows missing gcs_delta | windows missing memlimit | teardown |
|---|---:|---|---|---|---|---|
| A | 40 | 963..1399 | 0 | 0 | 0 | clean |
| B | 40 | 622..1399 | 0 | 0 | 0 | clean |
| C | 40 | 403..1399 | 0 | 0 | 0 | clean |
| D | 40 | 746..1399 | 0 | 0 | 0 | clean |

Declared run length: 7200 s per block.

## 2. Session-age view (recomputed from window rows)

Windows are contiguous 180 s slices, so window index is a direct
session-age coordinate: win01 = minutes 0-3, win40 = 117-120 min.
Per build, the overall median and the typing-class median at the
start / middle / end of the session.

| build | win01 p50 | win20 p50 | win40 p50 | win01 type-c p50 | win20 type-c p50 | win40 type-c p50 | type-c TA (w40 p99 / w01 p99) |
|---|---:|---:|---:|---:|---:|---:|---:|
| A | 2.39 | 7.24 | 19.90 | 3.92 | 39.48 | 74.17 | 5.49 |
| B | 2.37 | 34.18 | 78.06 | 3.79 | 137.39 | 350.66 | 2.91 |
| C | 8.13 | 34.79 | 71.19 | 16.16 | 150.76 | 303.64 | 3.34 |
| D | 7.88 | 32.49 | 14.21 | 16.04 | 135.96 | 71.96 | 1.63 |

## 3. GC and memory alignment, per window

Gop = gcs_delta / ops * 1000 (GCs per 1000 ops), which removes the
"slower ops => fewer ops => fewer collections" artifact.

| build | win | ops | p50 | p99 | gcs_delta | Gop | memlimit_kb |
|---|---:|---:|---:|---:|---:|---:|---:|
| A | 1 | 1366 | 2.39 | 128.16 | 3193 | 2337 | 33180 |
| A | 2 | 1399 | 2.92 | 103.19 | 3092 | 2210 | 48080 |
| A | 10 | 1397 | 3.89 | 229.77 | 2583 | 1849 | 50684 |
| A | 20 | 1397 | 7.24 | 412.86 | 2191 | 1568 | 53412 |
| A | 30 | 1397 | 10.54 | 437.07 | 1862 | 1333 | 55352 |
| A | 31 | 1399 | 10.54 | 429.62 | 1923 | 1375 | 55352 |
| A | 32 | 1368 | 12.27 | 440.18 | 1545 | 1129 | 55352 |
| A | 33 | 1399 | 12.16 | 384.95 | 1715 | 1226 | 55352 |
| A | 34 | 1399 | 11.47 | 405.59 | 1884 | 1347 | 55760 |
| A | 38 | 1399 | 12.55 | 137.72 | 2002 | 1431 | 56344 |
| A | 39 | 1399 | 12.43 | 110.81 | 2063 | 1475 | 56944 |
| A | 40 | 963 | 19.90 | 772.42 | 915 | 950 | 56944 |
| B | 1 | 1366 | 2.37 | 104.44 | 3402 | 2490 | 33180 |
| B | 2 | 1399 | 2.80 | 97.57 | 3469 | 2480 | 48044 |
| B | 10 | 1397 | 3.95 | 225.28 | 2615 | 1872 | 50840 |
| B | 20 | 1397 | 34.18 | 333.76 | 714 | 511 | 53632 |
| B | 30 | 1399 | 48.43 | 340.86 | 494 | 353 | 55484 |
| B | 31 | 1399 | 52.21 | 360.03 | 464 | 332 | 55484 |
| B | 32 | 1399 | 48.78 | 367.19 | 503 | 360 | 55484 |
| B | 33 | 1337 | 61.65 | 446.43 | 293 | 219 | 55484 |
| B | 34 | 1304 | 66.76 | 497.94 | 202 | 155 | 55788 |
| B | 38 | 1025 | 96.28 | 654.36 | 146 | 142 | 56336 |
| B | 39 | 1149 | 79.72 | 646.90 | 163 | 142 | 56336 |
| B | 40 | 622 | 78.06 | 528.11 | 80 | 129 | 56608 |
| C | 1 | 1273 | 8.13 | 347.68 | 959 | 753 | 35472 |
| C | 2 | 1399 | 12.12 | 293.67 | 935 | 668 | 50316 |
| C | 10 | 1397 | 19.01 | 559.01 | 587 | 420 | 52956 |
| C | 20 | 1399 | 34.79 | 901.46 | 445 | 318 | 55504 |
| C | 30 | 1306 | 42.51 | 937.44 | 552 | 423 | 57700 |
| C | 31 | 1397 | 12.46 | 269.29 | 1750 | 1253 | 57700 |
| C | 32 | 1399 | 13.37 | 190.53 | 1774 | 1268 | 57700 |
| C | 33 | 1399 | 21.57 | 407.79 | 1136 | 812 | 57700 |
| C | 34 | 1337 | 44.99 | 819.58 | 540 | 404 | 57700 |
| C | 38 | 1056 | 81.40 | 1180.68 | 137 | 130 | 58676 |
| C | 39 | 1089 | 70.49 | 1188.00 | 155 | 142 | 58676 |
| C | 40 | 403 | 71.19 | 1159.62 | 56 | 139 | 58676 |
| D | 1 | 1273 | 7.88 | 421.97 | 904 | 710 | 35176 |
| D | 2 | 1399 | 9.90 | 370.65 | 1040 | 743 | 50092 |
| D | 10 | 1397 | 5.29 | 227.89 | 1934 | 1384 | 52780 |
| D | 20 | 1366 | 32.49 | 711.97 | 702 | 514 | 55196 |
| D | 30 | 1399 | 13.34 | 421.13 | 1439 | 1029 | 57476 |
| D | 31 | 1399 | 12.59 | 362.64 | 1500 | 1072 | 57476 |
| D | 32 | 1399 | 16.86 | 557.05 | 1150 | 822 | 57476 |
| D | 33 | 1399 | 13.68 | 497.60 | 1405 | 1004 | 57476 |
| D | 34 | 1397 | 12.39 | 485.54 | 1533 | 1097 | 57820 |
| D | 38 | 1366 | 15.13 | 560.29 | 1243 | 910 | 58356 |
| D | 39 | 1399 | 14.10 | 383.38 | 1440 | 1029 | 58744 |
| D | 40 | 746 | 14.21 | 497.63 | 761 | 1020 | 59224 |

## 4. Confound inventory

- block start epochs (run order as executed): C@1787716719, D@1787723945, A@1787731182, B@1787738405
- total rig span across all blocks: 21686 s (6.02 h)
- session position is therefore NOT randomized within a run in
  T4: each build got exactly one contiguous session, so build and
  position are fully confounded across the four blocks.  The
  declared order string is the only counter-evidence available, and
  it is a single sample per run.

| build | block position | RSS first | RSS last | RSS delta (KB) | samples |
|---|---:|---:|---:|---:|---:|
### RSS sidecar

| build | samples | first KB | last KB | delta KB | span s |
|---|---:|---:|---:|---:|---:|
| A | 120 | 40924 | 50584 | 9660 | 7143 |
| B | 120 | 40872 | 65444 | 24572 | 7144 |
| C | 120 | 38276 | 50764 | 12488 | 7146 |
| D | 120 | 39644 | 52336 | 12692 | 7157 |
