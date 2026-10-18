# EIPB P5-1 segment matrix (analyzer output)

logs analyzed: bench/results/eipb_p51_agepair.log
rows: 47208   unparsed lines: 0
builds: A, B, C, D

Percentiles are nearest rank (index ceil(p/100*n)-1), identical to the
in-harness convention.  A segment shown as N/A is a MISSING FIELD with a
reason, never a zero.

## 1. Rig state and run order

- `EIPB5_RUN_BEGIN|1792278316|blocks=4|mode=agepair|age=7200|scale=1`
- `EIPB5_RUN_ENV|host=Linux 5.15.153.1-microsoft-standard-WSL2 x86_64`
- `EIPB5_RUN_ENV|cpu=12th Gen Intel(R) Core(TM) i7-12700H`
- `EIPB5_RUN_ENV|nproc=20`
- `EIPB5_RUN_ENV|git_head=50c0ab8423ddfaafd2c674c52be0e09daa7df622`
- `EIPB5_RUN_ENV|core_sha256=3f286660bd4e191d3db5350c720463da4621b981b09124f8f78c31c6069d31af`
- `EIPB5_RUN_ENV|loadavg_at_start=4.25 4.82 2.65`
- `EIPB5_RUN_ENV|uptime_at_start=542.59`
- `EIPB5_ORDER|B D C A`
- `EIPB5_RUN_DONE|1792308778`

- **A** `meta`: age_secs=7200, cell_scope=W1_W5_CONTRACT_ROWS__X1_X2_DECLARED_EXT, display_meaning=DISPLAY_COMMIT_TTY_FORCED_REDRAW, emacs_pid=172116.0000, emacs_version=32.0.50, gcs_done_end=132876.0000, memory_limit_end=45672.0000, mode=agepair, ops=840.0000, scale=1.0000, wall_s=7546.9741
- **A** `meta/W5/size_bytes`: buffer_size=1048581.0000
- **A** `meta/age7200`: buffer_count=21.0000, gcs_done=131824.0000, load1=1.0000, memory_limit=45536.0000, session_wall_s=7391.7480, uptime_s=30810.7200, wall_s=152.9426
- **A** `meta/t0`: buffer_count=20.0000, gcs_done=14.0000, load1=2.1600, memory_limit=31400.0000, session_wall_s=2.7046, uptime_s=23421.6700, wall_s=185.2021
- **B** `meta`: age_secs=7200, cell_scope=W1_W5_CONTRACT_ROWS__X1_X2_DECLARED_EXT, display_meaning=DISPLAY_COMMIT_TTY_FORCED_REDRAW, emacs_pid=8812.0000, emacs_version=32.0.50, gcs_done_end=123150.0000, memory_limit_end=45604.0000, mode=agepair, ops=840.0000, scale=1.0000, wall_s=7602.7668
- **B** `meta/W5/size_bytes`: buffer_size=1048581.0000
- **B** `meta/age7200`: buffer_count=21.0000, gcs_done=122098.0000, load1=13.0800, memory_limit=45604.0000, session_wall_s=7398.9235, uptime_s=7941.7800, wall_s=172.1574
- **B** `meta/t0`: buffer_count=20.0000, gcs_done=14.0000, load1=4.2500, memory_limit=31396.0000, session_wall_s=3.1113, uptime_s=545.9500, wall_s=186.5337
- **C** `meta`: age_secs=7200, cell_scope=W1_W5_CONTRACT_ROWS__X1_X2_DECLARED_EXT, display_meaning=DISPLAY_COMMIT_TTY_FORCED_REDRAW, emacs_pid=106316.0000, emacs_version=32.0.50, gcs_done_end=190932.0000, memory_limit_end=47816.0000, mode=agepair, ops=840.0000, scale=1.0000, wall_s=7558.7141
- **C** `meta/W5/size_bytes`: buffer_size=1048581.0000
- **C** `meta/age7200`: buffer_count=21.0000, gcs_done=189879.0000, load1=22.2700, memory_limit=47816.0000, session_wall_s=7264.0006, uptime_s=23099.3800, wall_s=291.8158
- **C** `meta/t0`: buffer_count=20.0000, gcs_done=14.0000, load1=0.5400, memory_limit=33664.0000, session_wall_s=1.4212, uptime_s=15836.7600, wall_s=60.9938
- **D** `meta`: age_secs=7200, cell_scope=W1_W5_CONTRACT_ROWS__X1_X2_DECLARED_EXT, display_meaning=DISPLAY_COMMIT_TTY_FORCED_REDRAW, emacs_pid=66648.0000, emacs_version=32.0.50, gcs_done_end=208281.0000, memory_limit_end=47728.0000, mode=agepair, ops=840.0000, scale=1.0000, wall_s=7602.8085
- **D** `meta/W5/size_bytes`: buffer_size=1048581.0000
- **D** `meta/age7200`: buffer_count=21.0000, gcs_done=207228.0000, load1=1.0000, memory_limit=47596.0000, session_wall_s=7537.8583, uptime_s=15728.8300, wall_s=63.7064
- **D** `meta/t0`: buffer_count=20.0000, gcs_done=14.0000, load1=3.8200, memory_limit=33448.0000, session_wall_s=14.7746, uptime_s=8205.8600, wall_s=318.0299

## 2. Per-cell segment distributions

| build | cell | pass | segment | n | p50 | p95 | p99 | max |
|---|---|---|---|---:|---:|---:|---:|---:|
| A | `W1/typing@age7200` | age7200 | display_commit_ms | 120 | 8.5938 | 52.5451 | 58.4929 | 59.0270 |
| A | `W1/typing@age7200` | age7200 | input_commit_ms | 120 | 1.7891 | 29.3870 | 36.0126 | 40.0906 |
| A | `W1/typing@t0` | t0 | display_commit_ms | 120 | 6.5465 | 35.9478 | 48.7988 | 49.8383 |
| A | `W1/typing@t0` | t0 | input_commit_ms | 120 | 1.6747 | 18.7249 | 30.5080 | 37.3945 |
| A | `W2/capf-hit[inline]@age7200` | age7200 | display_commit_ms | 40 | 0.5193 | 0.8748 | 1.5016 | 1.5016 |
| A | `W2/capf-hit[inline]@age7200` | age7200 | input_commit_ms | 40 | 0.0098 | 0.0138 | 0.0336 | 0.0336 |
| A | `W2/capf-hit[inline]@t0` | t0 | display_commit_ms | 40 | 0.4699 | 1.2226 | 2.2695 | 2.2695 |
| A | `W2/capf-hit[inline]@t0` | t0 | input_commit_ms | 40 | 0.0088 | 0.0339 | 0.0973 | 0.0973 |
| A | `W2/capf-hit[popup]@age7200` | age7200 | display_commit_ms | 40 | 0.5243 | 0.7834 | 1.1051 | 1.1051 |
| A | `W2/capf-hit[popup]@age7200` | age7200 | input_commit_ms | 40 | 0.0095 | 0.0119 | 0.0441 | 0.0441 |
| A | `W2/capf-hit[popup]@t0` | t0 | display_commit_ms | 40 | 0.4425 | 0.9995 | 1.3547 | 1.3547 |
| A | `W2/capf-hit[popup]@t0` | t0 | input_commit_ms | 40 | 0.0088 | 0.0103 | 0.0114 | 0.0114 |
| A | `W3/capf-miss[inline]@age7200` | age7200 | display_commit_ms | 40 | 0.5770 | 0.8116 | 1.0107 | 1.0107 |
| A | `W3/capf-miss[inline]@age7200` | age7200 | input_commit_ms | 40 | 0.0100 | 0.0186 | 0.1013 | 0.1013 |
| A | `W3/capf-miss[inline]@t0` | t0 | display_commit_ms | 40 | 0.5107 | 0.6940 | 0.7722 | 0.7722 |
| A | `W3/capf-miss[inline]@t0` | t0 | input_commit_ms | 40 | 0.0081 | 0.0110 | 0.0615 | 0.0615 |
| A | `W3/capf-miss[popup]@age7200` | age7200 | display_commit_ms | 40 | 0.5236 | 0.6425 | 0.7820 | 0.7820 |
| A | `W3/capf-miss[popup]@age7200` | age7200 | input_commit_ms | 40 | 0.0091 | 0.0110 | 0.0112 | 0.0112 |
| A | `W3/capf-miss[popup]@t0` | t0 | display_commit_ms | 40 | 0.5186 | 0.6740 | 1.0393 | 1.0393 |
| A | `W3/capf-miss[popup]@t0` | t0 | input_commit_ms | 40 | 0.0083 | 0.0100 | 0.0117 | 0.0117 |
| A | `W4/edit-after-completion@age7200` | age7200 | display_commit_ms | 40 | 0.2997 | 0.4063 | 0.4234 | 0.4234 |
| A | `W4/edit-after-completion@age7200` | age7200 | input_commit_ms | 40 | 0.0110 | 0.0157 | 0.0165 | 0.0165 |
| A | `W4/edit-after-completion@t0` | t0 | display_commit_ms | 40 | 0.3550 | 0.4556 | 0.5219 | 0.5219 |
| A | `W4/edit-after-completion@t0` | t0 | input_commit_ms | 40 | 0.0134 | 0.0174 | 0.0184 | 0.0184 |
| A | `W5/large-file@age7200` | age7200 | display_commit_ms | 60 | 3.7220 | 1348.2912 | 1954.8216 | 1954.8216 |
| A | `W5/large-file@age7200` | age7200 | input_commit_ms | 60 | 5.1589 | 35.6255 | 59.5300 | 59.5300 |
| A | `W5/large-file@t0` | t0 | display_commit_ms | 60 | 3.6538 | 1354.8932 | 1658.2773 | 1658.2773 |
| A | `W5/large-file@t0` | t0 | input_commit_ms | 60 | 5.3971 | 31.5573 | 49.2177 | 49.2177 |
| A | `X1/backend-chain@age7200` | age7200 | backend_turnaround_ms | 20 | 1.6246 | 2.0032 | 3.9258 | 3.9258 |
| A | `X1/backend-chain@age7200` | age7200 | display_commit_ms | 20 | 1.5233 | 1.7478 | 1.8170 | 1.8170 |
| A | `X1/backend-chain@age7200` | age7200 | request_emit_ms | 20 | 0.5445 | 0.8364 | 1.2262 | 1.2262 |
| A | `X1/backend-chain@age7200` | age7200 | result_integrate_ms | 20 | 0.0362 | 0.0408 | 0.0427 | 0.0427 |
| A | `X1/backend-chain@t0` | t0 | backend_turnaround_ms | 20 | 1.5574 | 2.2171 | 2.9328 | 2.9328 |
| A | `X1/backend-chain@t0` | t0 | display_commit_ms | 20 | 1.4760 | 1.7550 | 1.9567 | 1.9567 |
| A | `X1/backend-chain@t0` | t0 | request_emit_ms | 20 | 0.5798 | 0.6695 | 0.7226 | 0.7226 |
| A | `X1/backend-chain@t0` | t0 | result_integrate_ms | 20 | 0.0377 | 0.0577 | 0.0815 | 0.0815 |
| B | `W1/typing@age7200` | age7200 | display_commit_ms | 120 | 7.7620 | 42.0094 | 56.4351 | 58.7437 |
| B | `W1/typing@age7200` | age7200 | input_commit_ms | 120 | 1.8277 | 29.8758 | 44.0860 | 51.8670 |
| B | `W1/typing@t0` | t0 | display_commit_ms | 120 | 7.0500 | 40.9901 | 51.6989 | 53.2918 |
| B | `W1/typing@t0` | t0 | input_commit_ms | 120 | 1.7238 | 26.2394 | 36.8702 | 37.1790 |
| B | `W2/capf-hit[inline]@age7200` | age7200 | display_commit_ms | 40 | 0.4895 | 0.6783 | 1.0612 | 1.0612 |
| B | `W2/capf-hit[inline]@age7200` | age7200 | input_commit_ms | 40 | 0.0103 | 0.0453 | 0.0525 | 0.0525 |
| B | `W2/capf-hit[inline]@t0` | t0 | display_commit_ms | 40 | 0.5059 | 0.8988 | 1.5121 | 1.5121 |
| B | `W2/capf-hit[inline]@t0` | t0 | input_commit_ms | 40 | 0.0103 | 0.0129 | 0.0436 | 0.0436 |
| B | `W2/capf-hit[popup]@age7200` | age7200 | display_commit_ms | 40 | 0.5884 | 1.1308 | 1.2932 | 1.2932 |
| B | `W2/capf-hit[popup]@age7200` | age7200 | input_commit_ms | 40 | 0.0100 | 0.0129 | 0.0157 | 0.0157 |
| B | `W2/capf-hit[popup]@t0` | t0 | display_commit_ms | 40 | 0.5028 | 0.6378 | 0.6471 | 0.6471 |
| B | `W2/capf-hit[popup]@t0` | t0 | input_commit_ms | 40 | 0.0100 | 0.0134 | 0.0603 | 0.0603 |
| B | `W3/capf-miss[inline]@age7200` | age7200 | display_commit_ms | 40 | 0.5579 | 0.7472 | 0.8295 | 0.8295 |
| B | `W3/capf-miss[inline]@age7200` | age7200 | input_commit_ms | 40 | 0.0100 | 0.0114 | 0.0119 | 0.0119 |
| B | `W3/capf-miss[inline]@t0` | t0 | display_commit_ms | 40 | 0.5908 | 0.6902 | 1.9808 | 1.9808 |
| B | `W3/capf-miss[inline]@t0` | t0 | input_commit_ms | 40 | 0.0105 | 0.0553 | 0.1171 | 0.1171 |
| B | `W3/capf-miss[popup]@age7200` | age7200 | display_commit_ms | 40 | 0.5345 | 0.6726 | 1.1394 | 1.1394 |
| B | `W3/capf-miss[popup]@age7200` | age7200 | input_commit_ms | 40 | 0.0095 | 0.0114 | 0.0119 | 0.0119 |
| B | `W3/capf-miss[popup]@t0` | t0 | display_commit_ms | 40 | 0.5612 | 0.7212 | 0.8283 | 0.8283 |
| B | `W3/capf-miss[popup]@t0` | t0 | input_commit_ms | 40 | 0.0098 | 0.0119 | 0.0138 | 0.0138 |
| B | `W4/edit-after-completion@age7200` | age7200 | display_commit_ms | 40 | 0.3455 | 0.4611 | 24.6511 | 24.6511 |
| B | `W4/edit-after-completion@age7200` | age7200 | input_commit_ms | 40 | 0.0124 | 0.0198 | 0.0675 | 0.0675 |
| B | `W4/edit-after-completion@t0` | t0 | display_commit_ms | 40 | 0.3674 | 1.2405 | 1.5996 | 1.5996 |
| B | `W4/edit-after-completion@t0` | t0 | input_commit_ms | 40 | 0.0153 | 0.0246 | 0.1266 | 0.1266 |
| B | `W5/large-file@age7200` | age7200 | display_commit_ms | 60 | 3.4132 | 1147.2430 | 1882.3588 | 1882.3588 |
| B | `W5/large-file@age7200` | age7200 | input_commit_ms | 60 | 4.9086 | 31.9428 | 51.5232 | 51.5232 |
| B | `W5/large-file@t0` | t0 | display_commit_ms | 60 | 3.5629 | 1231.7472 | 2901.8593 | 2901.8593 |
| B | `W5/large-file@t0` | t0 | input_commit_ms | 60 | 4.3604 | 31.2092 | 47.7941 | 47.7941 |
| B | `X1/backend-chain@age7200` | age7200 | backend_turnaround_ms | 20 | 1.5280 | 2.5651 | 6.7980 | 6.7980 |
| B | `X1/backend-chain@age7200` | age7200 | display_commit_ms | 20 | 1.6396 | 19.2664 | 22.5549 | 22.5549 |
| B | `X1/backend-chain@age7200` | age7200 | request_emit_ms | 20 | 0.5524 | 0.7746 | 2.2776 | 2.2776 |
| B | `X1/backend-chain@age7200` | age7200 | result_integrate_ms | 20 | 0.0381 | 0.0448 | 0.0470 | 0.0470 |
| B | `X1/backend-chain@t0` | t0 | backend_turnaround_ms | 20 | 1.9832 | 6.0794 | 7.1614 | 7.1614 |
| B | `X1/backend-chain@t0` | t0 | display_commit_ms | 20 | 1.6665 | 2.2764 | 2.4617 | 2.4617 |
| B | `X1/backend-chain@t0` | t0 | request_emit_ms | 20 | 0.5944 | 1.4911 | 1.7176 | 1.7176 |
| B | `X1/backend-chain@t0` | t0 | result_integrate_ms | 20 | 0.0398 | 0.0589 | 0.0665 | 0.0665 |
| C | `W1/typing@age7200` | age7200 | display_commit_ms | 120 | 7.6363 | 57.5964 | 67.5521 | 72.4063 |
| C | `W1/typing@age7200` | age7200 | input_commit_ms | 120 | 1.8623 | 27.2977 | 38.1982 | 53.6625 |
| C | `W1/typing@t0` | t0 | display_commit_ms | 120 | 2.9438 | 13.0479 | 13.9952 | 15.6536 |
| C | `W1/typing@t0` | t0 | input_commit_ms | 120 | 0.7710 | 10.4175 | 10.9577 | 11.0853 |
| C | `W2/capf-hit[inline]@age7200` | age7200 | display_commit_ms | 40 | 0.5059 | 0.7324 | 1.1895 | 1.1895 |
| C | `W2/capf-hit[inline]@age7200` | age7200 | input_commit_ms | 40 | 0.0103 | 0.0157 | 0.0532 | 0.0532 |
| C | `W2/capf-hit[inline]@t0` | t0 | display_commit_ms | 40 | 0.2415 | 0.4258 | 0.8197 | 0.8197 |
| C | `W2/capf-hit[inline]@t0` | t0 | input_commit_ms | 40 | 0.0052 | 0.0074 | 0.0081 | 0.0081 |
| C | `W2/capf-hit[popup]@age7200` | age7200 | display_commit_ms | 40 | 0.5085 | 0.6063 | 0.7946 | 0.7946 |
| C | `W2/capf-hit[popup]@age7200` | age7200 | input_commit_ms | 40 | 0.0103 | 0.0112 | 0.0479 | 0.0479 |
| C | `W2/capf-hit[popup]@t0` | t0 | display_commit_ms | 40 | 0.2353 | 0.3331 | 0.3440 | 0.3440 |
| C | `W2/capf-hit[popup]@t0` | t0 | input_commit_ms | 40 | 0.0052 | 0.0069 | 0.0083 | 0.0083 |
| C | `W3/capf-miss[inline]@age7200` | age7200 | display_commit_ms | 40 | 0.5856 | 0.7062 | 1.0056 | 1.0056 |
| C | `W3/capf-miss[inline]@age7200` | age7200 | input_commit_ms | 40 | 0.0105 | 0.0117 | 0.0145 | 0.0145 |
| C | `W3/capf-miss[inline]@t0` | t0 | display_commit_ms | 40 | 0.2789 | 0.3529 | 0.3791 | 0.3791 |
| C | `W3/capf-miss[inline]@t0` | t0 | input_commit_ms | 40 | 0.0052 | 0.0069 | 0.0086 | 0.0086 |
| C | `W3/capf-miss[popup]@age7200` | age7200 | display_commit_ms | 40 | 0.5844 | 0.6793 | 1.2596 | 1.2596 |
| C | `W3/capf-miss[popup]@age7200` | age7200 | input_commit_ms | 40 | 0.0103 | 0.0114 | 0.0157 | 0.0157 |
| C | `W3/capf-miss[popup]@t0` | t0 | display_commit_ms | 40 | 0.2806 | 0.2968 | 0.3757 | 0.3757 |
| C | `W3/capf-miss[popup]@t0` | t0 | input_commit_ms | 40 | 0.0052 | 0.0060 | 0.0064 | 0.0064 |
| C | `W4/edit-after-completion@age7200` | age7200 | display_commit_ms | 40 | 0.3688 | 0.5000 | 0.5922 | 0.5922 |
| C | `W4/edit-after-completion@age7200` | age7200 | input_commit_ms | 40 | 0.0138 | 0.0191 | 0.0203 | 0.0203 |
| C | `W4/edit-after-completion@t0` | t0 | display_commit_ms | 40 | 0.1504 | 0.1967 | 0.1991 | 0.1991 |
| C | `W4/edit-after-completion@t0` | t0 | input_commit_ms | 40 | 0.0048 | 0.0072 | 0.0103 | 0.0103 |
| C | `W5/large-file@age7200` | age7200 | display_commit_ms | 60 | 4.5490 | 2192.1997 | 3931.7954 | 3931.7954 |
| C | `W5/large-file@age7200` | age7200 | input_commit_ms | 60 | 4.7257 | 56.5445 | 97.8513 | 97.8513 |
| C | `W5/large-file@t0` | t0 | display_commit_ms | 60 | 1.6637 | 442.2953 | 809.5920 | 809.5920 |
| C | `W5/large-file@t0` | t0 | input_commit_ms | 60 | 2.1009 | 11.3835 | 19.8178 | 19.8178 |
| C | `X1/backend-chain@age7200` | age7200 | backend_turnaround_ms | 20 | 1.4787 | 1.9014 | 6.2532 | 6.2532 |
| C | `X1/backend-chain@age7200` | age7200 | display_commit_ms | 20 | 1.6105 | 3.2082 | 5.8689 | 5.8689 |
| C | `X1/backend-chain@age7200` | age7200 | request_emit_ms | 20 | 0.5352 | 1.2982 | 16.4618 | 16.4618 |
| C | `X1/backend-chain@age7200` | age7200 | result_integrate_ms | 20 | 0.0403 | 0.0451 | 0.0465 | 0.0465 |
| C | `X1/backend-chain@t0` | t0 | backend_turnaround_ms | 20 | 0.8428 | 0.9749 | 1.2455 | 1.2455 |
| C | `X1/backend-chain@t0` | t0 | display_commit_ms | 20 | 0.7389 | 1.0481 | 1.2329 | 1.2329 |
| C | `X1/backend-chain@t0` | t0 | request_emit_ms | 20 | 0.3290 | 0.4449 | 0.5295 | 0.5295 |
| C | `X1/backend-chain@t0` | t0 | result_integrate_ms | 20 | 0.0200 | 0.0253 | 0.0308 | 0.0308 |
| D | `W1/typing@age7200` | age7200 | display_commit_ms | 120 | 3.9418 | 19.8703 | 23.9038 | 41.3570 |
| D | `W1/typing@age7200` | age7200 | input_commit_ms | 120 | 0.9508 | 12.6271 | 16.3150 | 19.3253 |
| D | `W1/typing@t0` | t0 | display_commit_ms | 120 | 13.1855 | 67.9655 | 79.4618 | 82.5934 |
| D | `W1/typing@t0` | t0 | input_commit_ms | 120 | 1.9155 | 38.2817 | 52.0012 | 54.5247 |
| D | `W2/capf-hit[inline]@age7200` | age7200 | display_commit_ms | 40 | 0.2587 | 0.4172 | 0.5777 | 0.5777 |
| D | `W2/capf-hit[inline]@age7200` | age7200 | input_commit_ms | 40 | 0.0060 | 0.0098 | 0.0103 | 0.0103 |
| D | `W2/capf-hit[inline]@t0` | t0 | display_commit_ms | 40 | 0.5708 | 1.0054 | 2.1522 | 2.1522 |
| D | `W2/capf-hit[inline]@t0` | t0 | input_commit_ms | 40 | 0.0122 | 0.0138 | 0.0157 | 0.0157 |
| D | `W2/capf-hit[popup]@age7200` | age7200 | display_commit_ms | 40 | 0.2606 | 0.3266 | 0.3662 | 0.3662 |
| D | `W2/capf-hit[popup]@age7200` | age7200 | input_commit_ms | 40 | 0.0060 | 0.0088 | 0.0465 | 0.0465 |
| D | `W2/capf-hit[popup]@t0` | t0 | display_commit_ms | 40 | 0.5796 | 0.8314 | 1.1601 | 1.1601 |
| D | `W2/capf-hit[popup]@t0` | t0 | input_commit_ms | 40 | 0.0112 | 0.0236 | 0.1667 | 0.1667 |
| D | `W3/capf-miss[inline]@age7200` | age7200 | display_commit_ms | 40 | 0.2897 | 0.3548 | 0.8328 | 0.8328 |
| D | `W3/capf-miss[inline]@age7200` | age7200 | input_commit_ms | 40 | 0.0060 | 0.0067 | 0.0091 | 0.0091 |
| D | `W3/capf-miss[inline]@t0` | t0 | display_commit_ms | 40 | 0.6504 | 0.7715 | 0.9594 | 0.9594 |
| D | `W3/capf-miss[inline]@t0` | t0 | input_commit_ms | 40 | 0.0107 | 0.0136 | 0.0494 | 0.0494 |
| D | `W3/capf-miss[popup]@age7200` | age7200 | display_commit_ms | 40 | 0.2851 | 0.3493 | 0.4110 | 0.4110 |
| D | `W3/capf-miss[popup]@age7200` | age7200 | input_commit_ms | 40 | 0.0057 | 0.0069 | 0.0083 | 0.0083 |
| D | `W3/capf-miss[popup]@t0` | t0 | display_commit_ms | 40 | 0.6053 | 0.8397 | 0.9508 | 0.9508 |
| D | `W3/capf-miss[popup]@t0` | t0 | input_commit_ms | 40 | 0.0107 | 0.0150 | 0.1304 | 0.1304 |
| D | `W4/edit-after-completion@age7200` | age7200 | display_commit_ms | 40 | 0.1621 | 0.1912 | 0.2134 | 0.2134 |
| D | `W4/edit-after-completion@age7200` | age7200 | input_commit_ms | 40 | 0.0048 | 0.0081 | 0.0086 | 0.0086 |
| D | `W4/edit-after-completion@t0` | t0 | display_commit_ms | 40 | 0.4122 | 0.6304 | 1.8630 | 1.8630 |
| D | `W4/edit-after-completion@t0` | t0 | input_commit_ms | 40 | 0.0174 | 0.0281 | 0.0298 | 0.0298 |
| D | `W5/large-file@age7200` | age7200 | display_commit_ms | 60 | 1.7128 | 468.6918 | 898.9713 | 898.9713 |
| D | `W5/large-file@age7200` | age7200 | input_commit_ms | 60 | 2.2795 | 14.1180 | 23.0119 | 23.0119 |
| D | `W5/large-file@t0` | t0 | display_commit_ms | 60 | 4.5764 | 1672.3659 | 3225.5850 | 3225.5850 |
| D | `W5/large-file@t0` | t0 | input_commit_ms | 60 | 6.1936 | 39.5246 | 66.1354 | 66.1354 |
| D | `X1/backend-chain@age7200` | age7200 | backend_turnaround_ms | 20 | 0.7584 | 0.9706 | 1.0412 | 1.0412 |
| D | `X1/backend-chain@age7200` | age7200 | display_commit_ms | 20 | 0.7079 | 1.0762 | 1.1086 | 1.1086 |
| D | `X1/backend-chain@age7200` | age7200 | request_emit_ms | 20 | 0.2601 | 0.3653 | 0.4354 | 0.4354 |
| D | `X1/backend-chain@age7200` | age7200 | result_integrate_ms | 20 | 0.0150 | 0.0212 | 0.0229 | 0.0229 |
| D | `X1/backend-chain@t0` | t0 | backend_turnaround_ms | 20 | 1.2717 | 1.5938 | 2.0773 | 2.0773 |
| D | `X1/backend-chain@t0` | t0 | display_commit_ms | 20 | 1.1518 | 1.7648 | 1.9655 | 1.9655 |
| D | `X1/backend-chain@t0` | t0 | request_emit_ms | 20 | 0.4852 | 0.6125 | 0.7684 | 0.7684 |
| D | `X1/backend-chain@t0` | t0 | result_integrate_ms | 20 | 0.0362 | 0.0434 | 0.0956 | 0.0956 |

## 3. Missing-field ledger (N/A with reason)

| build | cell | segment | reason | ops |
|---|---|---|---|---:|
| A | `W1/typing@age7200` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| A | `W1/typing@age7200` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| A | `W1/typing@age7200` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| A | `W1/typing@t0` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| A | `W1/typing@t0` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| A | `W1/typing@t0` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| A | `W2/capf-hit[inline]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W2/capf-hit[inline]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| A | `W2/capf-hit[inline]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W2/capf-hit[inline]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W2/capf-hit[inline]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W2/capf-hit[inline]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| A | `W2/capf-hit[inline]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W2/capf-hit[inline]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W2/capf-hit[popup]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W2/capf-hit[popup]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| A | `W2/capf-hit[popup]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W2/capf-hit[popup]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W2/capf-hit[popup]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W2/capf-hit[popup]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| A | `W2/capf-hit[popup]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W2/capf-hit[popup]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[inline]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[inline]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| A | `W3/capf-miss[inline]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[inline]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[inline]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[inline]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| A | `W3/capf-miss[inline]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[inline]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[popup]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[popup]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| A | `W3/capf-miss[popup]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[popup]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[popup]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[popup]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| A | `W3/capf-miss[popup]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W3/capf-miss[popup]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| A | `W4/edit-after-completion@age7200` | backend_turnaround_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| A | `W4/edit-after-completion@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| A | `W4/edit-after-completion@age7200` | request_emit_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| A | `W4/edit-after-completion@age7200` | result_integrate_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| A | `W4/edit-after-completion@t0` | backend_turnaround_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| A | `W4/edit-after-completion@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| A | `W4/edit-after-completion@t0` | request_emit_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| A | `W4/edit-after-completion@t0` | result_integrate_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| A | `W5/large-file@age7200` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| A | `W5/large-file@age7200` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| A | `W5/large-file@age7200` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| A | `W5/large-file@t0` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| A | `W5/large-file@t0` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| A | `W5/large-file@t0` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| A | `X1/backend-chain@age7200` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| A | `X1/backend-chain@t0` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| A | `X2/xref-userpath@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| A | `X2/xref-userpath@age7200` | display_commit_ms | `COMMAND_PRESENTS_NO_BUFFER` | 20 |
| A | `X2/xref-userpath@age7200` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| A | `X2/xref-userpath@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| A | `X2/xref-userpath@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| A | `X2/xref-userpath@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| A | `X2/xref-userpath@t0` | display_commit_ms | `COMMAND_PRESENTS_NO_BUFFER` | 20 |
| A | `X2/xref-userpath@t0` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| A | `X2/xref-userpath@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| A | `X2/xref-userpath@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| B | `W1/typing@age7200` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| B | `W1/typing@age7200` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| B | `W1/typing@age7200` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| B | `W1/typing@t0` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| B | `W1/typing@t0` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| B | `W1/typing@t0` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| B | `W2/capf-hit[inline]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W2/capf-hit[inline]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| B | `W2/capf-hit[inline]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W2/capf-hit[inline]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W2/capf-hit[inline]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W2/capf-hit[inline]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| B | `W2/capf-hit[inline]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W2/capf-hit[inline]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W2/capf-hit[popup]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W2/capf-hit[popup]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| B | `W2/capf-hit[popup]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W2/capf-hit[popup]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W2/capf-hit[popup]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W2/capf-hit[popup]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| B | `W2/capf-hit[popup]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W2/capf-hit[popup]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[inline]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[inline]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| B | `W3/capf-miss[inline]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[inline]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[inline]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[inline]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| B | `W3/capf-miss[inline]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[inline]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[popup]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[popup]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| B | `W3/capf-miss[popup]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[popup]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[popup]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[popup]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| B | `W3/capf-miss[popup]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W3/capf-miss[popup]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| B | `W4/edit-after-completion@age7200` | backend_turnaround_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| B | `W4/edit-after-completion@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| B | `W4/edit-after-completion@age7200` | request_emit_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| B | `W4/edit-after-completion@age7200` | result_integrate_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| B | `W4/edit-after-completion@t0` | backend_turnaround_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| B | `W4/edit-after-completion@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| B | `W4/edit-after-completion@t0` | request_emit_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| B | `W4/edit-after-completion@t0` | result_integrate_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| B | `W5/large-file@age7200` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| B | `W5/large-file@age7200` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| B | `W5/large-file@age7200` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| B | `W5/large-file@t0` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| B | `W5/large-file@t0` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| B | `W5/large-file@t0` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| B | `X1/backend-chain@age7200` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| B | `X1/backend-chain@t0` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| B | `X2/xref-userpath@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| B | `X2/xref-userpath@age7200` | display_commit_ms | `COMMAND_PRESENTS_NO_BUFFER` | 20 |
| B | `X2/xref-userpath@age7200` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| B | `X2/xref-userpath@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| B | `X2/xref-userpath@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| B | `X2/xref-userpath@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| B | `X2/xref-userpath@t0` | display_commit_ms | `COMMAND_PRESENTS_NO_BUFFER` | 20 |
| B | `X2/xref-userpath@t0` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| B | `X2/xref-userpath@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| B | `X2/xref-userpath@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| C | `W1/typing@age7200` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| C | `W1/typing@age7200` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| C | `W1/typing@age7200` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| C | `W1/typing@t0` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| C | `W1/typing@t0` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| C | `W1/typing@t0` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| C | `W2/capf-hit[inline]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W2/capf-hit[inline]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| C | `W2/capf-hit[inline]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W2/capf-hit[inline]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W2/capf-hit[inline]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W2/capf-hit[inline]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| C | `W2/capf-hit[inline]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W2/capf-hit[inline]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W2/capf-hit[popup]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W2/capf-hit[popup]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| C | `W2/capf-hit[popup]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W2/capf-hit[popup]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W2/capf-hit[popup]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W2/capf-hit[popup]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| C | `W2/capf-hit[popup]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W2/capf-hit[popup]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[inline]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[inline]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| C | `W3/capf-miss[inline]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[inline]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[inline]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[inline]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| C | `W3/capf-miss[inline]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[inline]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[popup]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[popup]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| C | `W3/capf-miss[popup]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[popup]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[popup]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[popup]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| C | `W3/capf-miss[popup]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W3/capf-miss[popup]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| C | `W4/edit-after-completion@age7200` | backend_turnaround_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| C | `W4/edit-after-completion@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| C | `W4/edit-after-completion@age7200` | request_emit_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| C | `W4/edit-after-completion@age7200` | result_integrate_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| C | `W4/edit-after-completion@t0` | backend_turnaround_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| C | `W4/edit-after-completion@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| C | `W4/edit-after-completion@t0` | request_emit_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| C | `W4/edit-after-completion@t0` | result_integrate_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| C | `W5/large-file@age7200` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| C | `W5/large-file@age7200` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| C | `W5/large-file@age7200` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| C | `W5/large-file@t0` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| C | `W5/large-file@t0` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| C | `W5/large-file@t0` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| C | `X1/backend-chain@age7200` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| C | `X1/backend-chain@t0` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| C | `X2/xref-userpath@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| C | `X2/xref-userpath@age7200` | display_commit_ms | `COMMAND_PRESENTS_NO_BUFFER` | 20 |
| C | `X2/xref-userpath@age7200` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| C | `X2/xref-userpath@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| C | `X2/xref-userpath@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| C | `X2/xref-userpath@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| C | `X2/xref-userpath@t0` | display_commit_ms | `COMMAND_PRESENTS_NO_BUFFER` | 20 |
| C | `X2/xref-userpath@t0` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| C | `X2/xref-userpath@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| C | `X2/xref-userpath@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| D | `W1/typing@age7200` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| D | `W1/typing@age7200` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| D | `W1/typing@age7200` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| D | `W1/typing@t0` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| D | `W1/typing@t0` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| D | `W1/typing@t0` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 120 |
| D | `W2/capf-hit[inline]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W2/capf-hit[inline]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| D | `W2/capf-hit[inline]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W2/capf-hit[inline]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W2/capf-hit[inline]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W2/capf-hit[inline]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| D | `W2/capf-hit[inline]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W2/capf-hit[inline]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W2/capf-hit[popup]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W2/capf-hit[popup]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| D | `W2/capf-hit[popup]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W2/capf-hit[popup]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W2/capf-hit[popup]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W2/capf-hit[popup]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| D | `W2/capf-hit[popup]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W2/capf-hit[popup]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[inline]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[inline]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| D | `W3/capf-miss[inline]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[inline]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[inline]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[inline]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| D | `W3/capf-miss[inline]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[inline]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[popup]@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[popup]@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| D | `W3/capf-miss[popup]@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[popup]@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[popup]@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[popup]@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| D | `W3/capf-miss[popup]@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W3/capf-miss[popup]@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 40 |
| D | `W4/edit-after-completion@age7200` | backend_turnaround_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| D | `W4/edit-after-completion@age7200` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| D | `W4/edit-after-completion@age7200` | request_emit_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| D | `W4/edit-after-completion@age7200` | result_integrate_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| D | `W4/edit-after-completion@t0` | backend_turnaround_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| D | `W4/edit-after-completion@t0` | n_cand | `NO_CANDIDATE_SET_OFFERED` | 40 |
| D | `W4/edit-after-completion@t0` | request_emit_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| D | `W4/edit-after-completion@t0` | result_integrate_ms | `NO_DISPATCH_AFTER_POPUP` | 40 |
| D | `W5/large-file@age7200` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| D | `W5/large-file@age7200` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| D | `W5/large-file@age7200` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| D | `W5/large-file@t0` | backend_turnaround_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| D | `W5/large-file@t0` | request_emit_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| D | `W5/large-file@t0` | result_integrate_ms | `LOCAL_EDIT_NO_DISPATCH` | 60 |
| D | `X1/backend-chain@age7200` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| D | `X1/backend-chain@t0` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| D | `X2/xref-userpath@age7200` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| D | `X2/xref-userpath@age7200` | display_commit_ms | `COMMAND_PRESENTS_NO_BUFFER` | 20 |
| D | `X2/xref-userpath@age7200` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| D | `X2/xref-userpath@age7200` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| D | `X2/xref-userpath@age7200` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| D | `X2/xref-userpath@t0` | backend_turnaround_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| D | `X2/xref-userpath@t0` | display_commit_ms | `COMMAND_PRESENTS_NO_BUFFER` | 20 |
| D | `X2/xref-userpath@t0` | input_commit_ms | `NO_INPUT_OP_IN_CELL` | 20 |
| D | `X2/xref-userpath@t0` | request_emit_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |
| D | `X2/xref-userpath@t0` | result_integrate_ms | `SINGLE_CALL_DISPATCH_NOT_SEPARABLE` | 20 |

## 3b. Valid samples and missing rate per segment

missing rate = N/A rows for that segment / ops in that cell.
A cell with a 100% missing rate is NOT a zero and must never be
read as one; it is an unobserved boundary.

| build | cell | segment | ops | valid | missing | missing rate |
|---|---|---|---:|---:|---:|---:|
| A | `W1/typing@age7200` | backend_turnaround_ms | 120 | 0 | 120 | 100.0% |
| A | `W1/typing@age7200` | display_commit_ms | 120 | 120 | 0 | 0.0% |
| A | `W1/typing@age7200` | input_commit_ms | 120 | 120 | 0 | 0.0% |
| A | `W1/typing@age7200` | request_emit_ms | 120 | 0 | 120 | 100.0% |
| A | `W1/typing@age7200` | result_integrate_ms | 120 | 0 | 120 | 100.0% |
| A | `W1/typing@t0` | backend_turnaround_ms | 120 | 0 | 120 | 100.0% |
| A | `W1/typing@t0` | display_commit_ms | 120 | 120 | 0 | 0.0% |
| A | `W1/typing@t0` | input_commit_ms | 120 | 120 | 0 | 0.0% |
| A | `W1/typing@t0` | request_emit_ms | 120 | 0 | 120 | 100.0% |
| A | `W1/typing@t0` | result_integrate_ms | 120 | 0 | 120 | 100.0% |
| A | `W2/capf-hit[inline]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[inline]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W2/capf-hit[inline]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W2/capf-hit[inline]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[inline]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[inline]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[inline]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[inline]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W2/capf-hit[inline]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W2/capf-hit[inline]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[inline]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[inline]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[popup]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[popup]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W2/capf-hit[popup]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W2/capf-hit[popup]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[popup]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[popup]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[popup]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[popup]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W2/capf-hit[popup]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W2/capf-hit[popup]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[popup]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| A | `W2/capf-hit[popup]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[inline]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[inline]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W3/capf-miss[inline]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W3/capf-miss[inline]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[inline]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[inline]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[inline]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[inline]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W3/capf-miss[inline]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W3/capf-miss[inline]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[inline]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[inline]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[popup]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[popup]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W3/capf-miss[popup]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W3/capf-miss[popup]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[popup]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[popup]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[popup]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[popup]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W3/capf-miss[popup]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W3/capf-miss[popup]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[popup]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| A | `W3/capf-miss[popup]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| A | `W4/edit-after-completion@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| A | `W4/edit-after-completion@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W4/edit-after-completion@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W4/edit-after-completion@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| A | `W4/edit-after-completion@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| A | `W4/edit-after-completion@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| A | `W4/edit-after-completion@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| A | `W4/edit-after-completion@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W4/edit-after-completion@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| A | `W4/edit-after-completion@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| A | `W4/edit-after-completion@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| A | `W4/edit-after-completion@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| A | `W5/large-file@age7200` | backend_turnaround_ms | 60 | 0 | 60 | 100.0% |
| A | `W5/large-file@age7200` | display_commit_ms | 60 | 60 | 0 | 0.0% |
| A | `W5/large-file@age7200` | input_commit_ms | 60 | 60 | 0 | 0.0% |
| A | `W5/large-file@age7200` | request_emit_ms | 60 | 0 | 60 | 100.0% |
| A | `W5/large-file@age7200` | result_integrate_ms | 60 | 0 | 60 | 100.0% |
| A | `W5/large-file@t0` | backend_turnaround_ms | 60 | 0 | 60 | 100.0% |
| A | `W5/large-file@t0` | display_commit_ms | 60 | 60 | 0 | 0.0% |
| A | `W5/large-file@t0` | input_commit_ms | 60 | 60 | 0 | 0.0% |
| A | `W5/large-file@t0` | request_emit_ms | 60 | 0 | 60 | 100.0% |
| A | `W5/large-file@t0` | result_integrate_ms | 60 | 0 | 60 | 100.0% |
| A | `X1/backend-chain@age7200` | backend_turnaround_ms | 20 | 20 | 0 | 0.0% |
| A | `X1/backend-chain@age7200` | display_commit_ms | 20 | 20 | 0 | 0.0% |
| A | `X1/backend-chain@age7200` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| A | `X1/backend-chain@age7200` | request_emit_ms | 20 | 20 | 0 | 0.0% |
| A | `X1/backend-chain@age7200` | result_integrate_ms | 20 | 20 | 0 | 0.0% |
| A | `X1/backend-chain@t0` | backend_turnaround_ms | 20 | 20 | 0 | 0.0% |
| A | `X1/backend-chain@t0` | display_commit_ms | 20 | 20 | 0 | 0.0% |
| A | `X1/backend-chain@t0` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| A | `X1/backend-chain@t0` | request_emit_ms | 20 | 20 | 0 | 0.0% |
| A | `X1/backend-chain@t0` | result_integrate_ms | 20 | 20 | 0 | 0.0% |
| A | `X2/xref-userpath@age7200` | backend_turnaround_ms | 20 | 0 | 20 | 100.0% |
| A | `X2/xref-userpath@age7200` | display_commit_ms | 20 | 0 | 20 | 100.0% |
| A | `X2/xref-userpath@age7200` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| A | `X2/xref-userpath@age7200` | request_emit_ms | 20 | 0 | 20 | 100.0% |
| A | `X2/xref-userpath@age7200` | result_integrate_ms | 20 | 0 | 20 | 100.0% |
| A | `X2/xref-userpath@t0` | backend_turnaround_ms | 20 | 0 | 20 | 100.0% |
| A | `X2/xref-userpath@t0` | display_commit_ms | 20 | 0 | 20 | 100.0% |
| A | `X2/xref-userpath@t0` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| A | `X2/xref-userpath@t0` | request_emit_ms | 20 | 0 | 20 | 100.0% |
| A | `X2/xref-userpath@t0` | result_integrate_ms | 20 | 0 | 20 | 100.0% |
| B | `W1/typing@age7200` | backend_turnaround_ms | 120 | 0 | 120 | 100.0% |
| B | `W1/typing@age7200` | display_commit_ms | 120 | 120 | 0 | 0.0% |
| B | `W1/typing@age7200` | input_commit_ms | 120 | 120 | 0 | 0.0% |
| B | `W1/typing@age7200` | request_emit_ms | 120 | 0 | 120 | 100.0% |
| B | `W1/typing@age7200` | result_integrate_ms | 120 | 0 | 120 | 100.0% |
| B | `W1/typing@t0` | backend_turnaround_ms | 120 | 0 | 120 | 100.0% |
| B | `W1/typing@t0` | display_commit_ms | 120 | 120 | 0 | 0.0% |
| B | `W1/typing@t0` | input_commit_ms | 120 | 120 | 0 | 0.0% |
| B | `W1/typing@t0` | request_emit_ms | 120 | 0 | 120 | 100.0% |
| B | `W1/typing@t0` | result_integrate_ms | 120 | 0 | 120 | 100.0% |
| B | `W2/capf-hit[inline]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[inline]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W2/capf-hit[inline]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W2/capf-hit[inline]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[inline]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[inline]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[inline]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[inline]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W2/capf-hit[inline]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W2/capf-hit[inline]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[inline]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[inline]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[popup]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[popup]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W2/capf-hit[popup]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W2/capf-hit[popup]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[popup]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[popup]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[popup]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[popup]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W2/capf-hit[popup]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W2/capf-hit[popup]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[popup]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| B | `W2/capf-hit[popup]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[inline]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[inline]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W3/capf-miss[inline]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W3/capf-miss[inline]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[inline]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[inline]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[inline]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[inline]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W3/capf-miss[inline]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W3/capf-miss[inline]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[inline]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[inline]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[popup]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[popup]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W3/capf-miss[popup]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W3/capf-miss[popup]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[popup]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[popup]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[popup]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[popup]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W3/capf-miss[popup]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W3/capf-miss[popup]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[popup]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| B | `W3/capf-miss[popup]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| B | `W4/edit-after-completion@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| B | `W4/edit-after-completion@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W4/edit-after-completion@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W4/edit-after-completion@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| B | `W4/edit-after-completion@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| B | `W4/edit-after-completion@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| B | `W4/edit-after-completion@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| B | `W4/edit-after-completion@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W4/edit-after-completion@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| B | `W4/edit-after-completion@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| B | `W4/edit-after-completion@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| B | `W4/edit-after-completion@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| B | `W5/large-file@age7200` | backend_turnaround_ms | 60 | 0 | 60 | 100.0% |
| B | `W5/large-file@age7200` | display_commit_ms | 60 | 60 | 0 | 0.0% |
| B | `W5/large-file@age7200` | input_commit_ms | 60 | 60 | 0 | 0.0% |
| B | `W5/large-file@age7200` | request_emit_ms | 60 | 0 | 60 | 100.0% |
| B | `W5/large-file@age7200` | result_integrate_ms | 60 | 0 | 60 | 100.0% |
| B | `W5/large-file@t0` | backend_turnaround_ms | 60 | 0 | 60 | 100.0% |
| B | `W5/large-file@t0` | display_commit_ms | 60 | 60 | 0 | 0.0% |
| B | `W5/large-file@t0` | input_commit_ms | 60 | 60 | 0 | 0.0% |
| B | `W5/large-file@t0` | request_emit_ms | 60 | 0 | 60 | 100.0% |
| B | `W5/large-file@t0` | result_integrate_ms | 60 | 0 | 60 | 100.0% |
| B | `X1/backend-chain@age7200` | backend_turnaround_ms | 20 | 20 | 0 | 0.0% |
| B | `X1/backend-chain@age7200` | display_commit_ms | 20 | 20 | 0 | 0.0% |
| B | `X1/backend-chain@age7200` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| B | `X1/backend-chain@age7200` | request_emit_ms | 20 | 20 | 0 | 0.0% |
| B | `X1/backend-chain@age7200` | result_integrate_ms | 20 | 20 | 0 | 0.0% |
| B | `X1/backend-chain@t0` | backend_turnaround_ms | 20 | 20 | 0 | 0.0% |
| B | `X1/backend-chain@t0` | display_commit_ms | 20 | 20 | 0 | 0.0% |
| B | `X1/backend-chain@t0` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| B | `X1/backend-chain@t0` | request_emit_ms | 20 | 20 | 0 | 0.0% |
| B | `X1/backend-chain@t0` | result_integrate_ms | 20 | 20 | 0 | 0.0% |
| B | `X2/xref-userpath@age7200` | backend_turnaround_ms | 20 | 0 | 20 | 100.0% |
| B | `X2/xref-userpath@age7200` | display_commit_ms | 20 | 0 | 20 | 100.0% |
| B | `X2/xref-userpath@age7200` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| B | `X2/xref-userpath@age7200` | request_emit_ms | 20 | 0 | 20 | 100.0% |
| B | `X2/xref-userpath@age7200` | result_integrate_ms | 20 | 0 | 20 | 100.0% |
| B | `X2/xref-userpath@t0` | backend_turnaround_ms | 20 | 0 | 20 | 100.0% |
| B | `X2/xref-userpath@t0` | display_commit_ms | 20 | 0 | 20 | 100.0% |
| B | `X2/xref-userpath@t0` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| B | `X2/xref-userpath@t0` | request_emit_ms | 20 | 0 | 20 | 100.0% |
| B | `X2/xref-userpath@t0` | result_integrate_ms | 20 | 0 | 20 | 100.0% |
| C | `W1/typing@age7200` | backend_turnaround_ms | 120 | 0 | 120 | 100.0% |
| C | `W1/typing@age7200` | display_commit_ms | 120 | 120 | 0 | 0.0% |
| C | `W1/typing@age7200` | input_commit_ms | 120 | 120 | 0 | 0.0% |
| C | `W1/typing@age7200` | request_emit_ms | 120 | 0 | 120 | 100.0% |
| C | `W1/typing@age7200` | result_integrate_ms | 120 | 0 | 120 | 100.0% |
| C | `W1/typing@t0` | backend_turnaround_ms | 120 | 0 | 120 | 100.0% |
| C | `W1/typing@t0` | display_commit_ms | 120 | 120 | 0 | 0.0% |
| C | `W1/typing@t0` | input_commit_ms | 120 | 120 | 0 | 0.0% |
| C | `W1/typing@t0` | request_emit_ms | 120 | 0 | 120 | 100.0% |
| C | `W1/typing@t0` | result_integrate_ms | 120 | 0 | 120 | 100.0% |
| C | `W2/capf-hit[inline]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[inline]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W2/capf-hit[inline]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W2/capf-hit[inline]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[inline]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[inline]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[inline]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[inline]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W2/capf-hit[inline]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W2/capf-hit[inline]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[inline]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[inline]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[popup]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[popup]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W2/capf-hit[popup]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W2/capf-hit[popup]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[popup]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[popup]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[popup]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[popup]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W2/capf-hit[popup]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W2/capf-hit[popup]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[popup]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| C | `W2/capf-hit[popup]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[inline]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[inline]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W3/capf-miss[inline]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W3/capf-miss[inline]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[inline]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[inline]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[inline]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[inline]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W3/capf-miss[inline]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W3/capf-miss[inline]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[inline]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[inline]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[popup]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[popup]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W3/capf-miss[popup]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W3/capf-miss[popup]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[popup]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[popup]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[popup]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[popup]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W3/capf-miss[popup]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W3/capf-miss[popup]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[popup]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| C | `W3/capf-miss[popup]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| C | `W4/edit-after-completion@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| C | `W4/edit-after-completion@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W4/edit-after-completion@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W4/edit-after-completion@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| C | `W4/edit-after-completion@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| C | `W4/edit-after-completion@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| C | `W4/edit-after-completion@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| C | `W4/edit-after-completion@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W4/edit-after-completion@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| C | `W4/edit-after-completion@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| C | `W4/edit-after-completion@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| C | `W4/edit-after-completion@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| C | `W5/large-file@age7200` | backend_turnaround_ms | 60 | 0 | 60 | 100.0% |
| C | `W5/large-file@age7200` | display_commit_ms | 60 | 60 | 0 | 0.0% |
| C | `W5/large-file@age7200` | input_commit_ms | 60 | 60 | 0 | 0.0% |
| C | `W5/large-file@age7200` | request_emit_ms | 60 | 0 | 60 | 100.0% |
| C | `W5/large-file@age7200` | result_integrate_ms | 60 | 0 | 60 | 100.0% |
| C | `W5/large-file@t0` | backend_turnaround_ms | 60 | 0 | 60 | 100.0% |
| C | `W5/large-file@t0` | display_commit_ms | 60 | 60 | 0 | 0.0% |
| C | `W5/large-file@t0` | input_commit_ms | 60 | 60 | 0 | 0.0% |
| C | `W5/large-file@t0` | request_emit_ms | 60 | 0 | 60 | 100.0% |
| C | `W5/large-file@t0` | result_integrate_ms | 60 | 0 | 60 | 100.0% |
| C | `X1/backend-chain@age7200` | backend_turnaround_ms | 20 | 20 | 0 | 0.0% |
| C | `X1/backend-chain@age7200` | display_commit_ms | 20 | 20 | 0 | 0.0% |
| C | `X1/backend-chain@age7200` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| C | `X1/backend-chain@age7200` | request_emit_ms | 20 | 20 | 0 | 0.0% |
| C | `X1/backend-chain@age7200` | result_integrate_ms | 20 | 20 | 0 | 0.0% |
| C | `X1/backend-chain@t0` | backend_turnaround_ms | 20 | 20 | 0 | 0.0% |
| C | `X1/backend-chain@t0` | display_commit_ms | 20 | 20 | 0 | 0.0% |
| C | `X1/backend-chain@t0` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| C | `X1/backend-chain@t0` | request_emit_ms | 20 | 20 | 0 | 0.0% |
| C | `X1/backend-chain@t0` | result_integrate_ms | 20 | 20 | 0 | 0.0% |
| C | `X2/xref-userpath@age7200` | backend_turnaround_ms | 20 | 0 | 20 | 100.0% |
| C | `X2/xref-userpath@age7200` | display_commit_ms | 20 | 0 | 20 | 100.0% |
| C | `X2/xref-userpath@age7200` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| C | `X2/xref-userpath@age7200` | request_emit_ms | 20 | 0 | 20 | 100.0% |
| C | `X2/xref-userpath@age7200` | result_integrate_ms | 20 | 0 | 20 | 100.0% |
| C | `X2/xref-userpath@t0` | backend_turnaround_ms | 20 | 0 | 20 | 100.0% |
| C | `X2/xref-userpath@t0` | display_commit_ms | 20 | 0 | 20 | 100.0% |
| C | `X2/xref-userpath@t0` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| C | `X2/xref-userpath@t0` | request_emit_ms | 20 | 0 | 20 | 100.0% |
| C | `X2/xref-userpath@t0` | result_integrate_ms | 20 | 0 | 20 | 100.0% |
| D | `W1/typing@age7200` | backend_turnaround_ms | 120 | 0 | 120 | 100.0% |
| D | `W1/typing@age7200` | display_commit_ms | 120 | 120 | 0 | 0.0% |
| D | `W1/typing@age7200` | input_commit_ms | 120 | 120 | 0 | 0.0% |
| D | `W1/typing@age7200` | request_emit_ms | 120 | 0 | 120 | 100.0% |
| D | `W1/typing@age7200` | result_integrate_ms | 120 | 0 | 120 | 100.0% |
| D | `W1/typing@t0` | backend_turnaround_ms | 120 | 0 | 120 | 100.0% |
| D | `W1/typing@t0` | display_commit_ms | 120 | 120 | 0 | 0.0% |
| D | `W1/typing@t0` | input_commit_ms | 120 | 120 | 0 | 0.0% |
| D | `W1/typing@t0` | request_emit_ms | 120 | 0 | 120 | 100.0% |
| D | `W1/typing@t0` | result_integrate_ms | 120 | 0 | 120 | 100.0% |
| D | `W2/capf-hit[inline]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[inline]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W2/capf-hit[inline]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W2/capf-hit[inline]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[inline]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[inline]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[inline]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[inline]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W2/capf-hit[inline]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W2/capf-hit[inline]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[inline]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[inline]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[popup]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[popup]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W2/capf-hit[popup]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W2/capf-hit[popup]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[popup]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[popup]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[popup]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[popup]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W2/capf-hit[popup]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W2/capf-hit[popup]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[popup]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| D | `W2/capf-hit[popup]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[inline]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[inline]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W3/capf-miss[inline]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W3/capf-miss[inline]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[inline]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[inline]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[inline]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[inline]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W3/capf-miss[inline]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W3/capf-miss[inline]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[inline]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[inline]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[popup]@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[popup]@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W3/capf-miss[popup]@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W3/capf-miss[popup]@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[popup]@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[popup]@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[popup]@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[popup]@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W3/capf-miss[popup]@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W3/capf-miss[popup]@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[popup]@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| D | `W3/capf-miss[popup]@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| D | `W4/edit-after-completion@age7200` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| D | `W4/edit-after-completion@age7200` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W4/edit-after-completion@age7200` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W4/edit-after-completion@age7200` | n_cand | 40 | 0 | 40 | 100.0% |
| D | `W4/edit-after-completion@age7200` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| D | `W4/edit-after-completion@age7200` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| D | `W4/edit-after-completion@t0` | backend_turnaround_ms | 40 | 0 | 40 | 100.0% |
| D | `W4/edit-after-completion@t0` | display_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W4/edit-after-completion@t0` | input_commit_ms | 40 | 40 | 0 | 0.0% |
| D | `W4/edit-after-completion@t0` | n_cand | 40 | 0 | 40 | 100.0% |
| D | `W4/edit-after-completion@t0` | request_emit_ms | 40 | 0 | 40 | 100.0% |
| D | `W4/edit-after-completion@t0` | result_integrate_ms | 40 | 0 | 40 | 100.0% |
| D | `W5/large-file@age7200` | backend_turnaround_ms | 60 | 0 | 60 | 100.0% |
| D | `W5/large-file@age7200` | display_commit_ms | 60 | 60 | 0 | 0.0% |
| D | `W5/large-file@age7200` | input_commit_ms | 60 | 60 | 0 | 0.0% |
| D | `W5/large-file@age7200` | request_emit_ms | 60 | 0 | 60 | 100.0% |
| D | `W5/large-file@age7200` | result_integrate_ms | 60 | 0 | 60 | 100.0% |
| D | `W5/large-file@t0` | backend_turnaround_ms | 60 | 0 | 60 | 100.0% |
| D | `W5/large-file@t0` | display_commit_ms | 60 | 60 | 0 | 0.0% |
| D | `W5/large-file@t0` | input_commit_ms | 60 | 60 | 0 | 0.0% |
| D | `W5/large-file@t0` | request_emit_ms | 60 | 0 | 60 | 100.0% |
| D | `W5/large-file@t0` | result_integrate_ms | 60 | 0 | 60 | 100.0% |
| D | `X1/backend-chain@age7200` | backend_turnaround_ms | 20 | 20 | 0 | 0.0% |
| D | `X1/backend-chain@age7200` | display_commit_ms | 20 | 20 | 0 | 0.0% |
| D | `X1/backend-chain@age7200` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| D | `X1/backend-chain@age7200` | request_emit_ms | 20 | 20 | 0 | 0.0% |
| D | `X1/backend-chain@age7200` | result_integrate_ms | 20 | 20 | 0 | 0.0% |
| D | `X1/backend-chain@t0` | backend_turnaround_ms | 20 | 20 | 0 | 0.0% |
| D | `X1/backend-chain@t0` | display_commit_ms | 20 | 20 | 0 | 0.0% |
| D | `X1/backend-chain@t0` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| D | `X1/backend-chain@t0` | request_emit_ms | 20 | 20 | 0 | 0.0% |
| D | `X1/backend-chain@t0` | result_integrate_ms | 20 | 20 | 0 | 0.0% |
| D | `X2/xref-userpath@age7200` | backend_turnaround_ms | 20 | 0 | 20 | 100.0% |
| D | `X2/xref-userpath@age7200` | display_commit_ms | 20 | 0 | 20 | 100.0% |
| D | `X2/xref-userpath@age7200` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| D | `X2/xref-userpath@age7200` | request_emit_ms | 20 | 0 | 20 | 100.0% |
| D | `X2/xref-userpath@age7200` | result_integrate_ms | 20 | 0 | 20 | 100.0% |
| D | `X2/xref-userpath@t0` | backend_turnaround_ms | 20 | 0 | 20 | 100.0% |
| D | `X2/xref-userpath@t0` | display_commit_ms | 20 | 0 | 20 | 100.0% |
| D | `X2/xref-userpath@t0` | input_commit_ms | 20 | 0 | 20 | 100.0% |
| D | `X2/xref-userpath@t0` | request_emit_ms | 20 | 0 | 20 | 100.0% |
| D | `X2/xref-userpath@t0` | result_integrate_ms | 20 | 0 | 20 | 100.0% |

## 4. Integrity: harness aggregate vs analyzer recomputation

OK: 576 aggregate rows recomputed from the per-op rows, all within 1e-6.

## 5. Completion evidence (HIT/MISS licensing)

- **A** `W2/capf-hit[inline]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **A** `W2/capf-hit[inline]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **A** `W2/capf-hit[popup]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **A** `W2/capf-hit[popup]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **A** `W3/capf-miss[inline]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **A** `W3/capf-miss[inline]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **A** `W3/capf-miss[popup]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **A** `W3/capf-miss[popup]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **A** `W4/edit-after-completion@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **A** `W4/edit-after-completion@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **B** `W2/capf-hit[inline]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **B** `W2/capf-hit[inline]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **B** `W2/capf-hit[popup]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **B** `W2/capf-hit[popup]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **B** `W3/capf-miss[inline]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **B** `W3/capf-miss[inline]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **B** `W3/capf-miss[popup]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **B** `W3/capf-miss[popup]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **B** `W4/edit-after-completion@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **B** `W4/edit-after-completion@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **C** `W2/capf-hit[inline]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **C** `W2/capf-hit[inline]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **C** `W2/capf-hit[popup]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **C** `W2/capf-hit[popup]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **C** `W3/capf-miss[inline]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **C** `W3/capf-miss[inline]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **C** `W3/capf-miss[popup]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **C** `W3/capf-miss[popup]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **C** `W4/edit-after-completion@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **C** `W4/edit-after-completion@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **D** `W2/capf-hit[inline]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **D** `W2/capf-hit[inline]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **D** `W2/capf-hit[popup]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **D** `W2/capf-hit[popup]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **D** `W3/capf-miss[inline]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **D** `W3/capf-miss[inline]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **D** `W3/capf-miss[popup]@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **D** `W3/capf-miss[popup]@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **D** `W4/edit-after-completion@age7200`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**
- **D** `W4/edit-after-completion@t0`: ops=40 distinct_cand_sig=1 n_cand=['0'] integration=['none'] reason=['NO_CANDIDATE_SET_OFFERED'] -> **NO-SET**

HIT/MISS verdict rules applied:

- HIT requires every op but the first to offer the SAME candidate set
  (identical cand_sig) with a non-empty candidate count.
- MISS requires a candidate set that differs from the HIT cell's, with
  a non-empty candidate count.
- If the candidate count is 0 with reason NO_CANDIDATE_SET_OFFERED, the
  cell is reported NO-SET and NO HIT/MISS CLAIM IS LICENSED, regardless
  of how the prefixes differ.  NO-SET is a MISSING FIELD, not a result.

## 6. Session-age pair (contract row W6)

| build | cell | segment | p50 t0 | p50 aged | ratio | p99 t0 | p99 aged | ratio |
|---|---|---|---:|---:|---:|---:|---:|---:|
| A | `W1/typing` | display_commit_ms | 6.5465 | 8.5938 | 1.313 | 48.7988 | 58.4929 | 1.199 |
| A | `W1/typing` | input_commit_ms | 1.6747 | 1.7891 | 1.068 | 30.5080 | 36.0126 | 1.180 |
| A | `W2/capf-hit[inline]` | display_commit_ms | 0.4699 | 0.5193 | 1.105 | 2.2695 | 1.5016 | 0.662 |
| A | `W2/capf-hit[inline]` | input_commit_ms | 0.0088 | 0.0098 | 1.114 | 0.0973 | 0.0336 | 0.345 |
| A | `W2/capf-hit[popup]` | display_commit_ms | 0.4425 | 0.5243 | 1.185 | 1.3547 | 1.1051 | 0.816 |
| A | `W2/capf-hit[popup]` | input_commit_ms | 0.0088 | 0.0095 | 1.080 | 0.0114 | 0.0441 | 3.868 |
| A | `W3/capf-miss[inline]` | display_commit_ms | 0.5107 | 0.5770 | 1.130 | 0.7722 | 1.0107 | 1.309 |
| A | `W3/capf-miss[inline]` | input_commit_ms | 0.0081 | 0.0100 | 1.235 | 0.0615 | 0.1013 | 1.647 |
| A | `W3/capf-miss[popup]` | display_commit_ms | 0.5186 | 0.5236 | 1.010 | 1.0393 | 0.7820 | 0.752 |
| A | `W3/capf-miss[popup]` | input_commit_ms | 0.0083 | 0.0091 | 1.096 | 0.0117 | 0.0112 | 0.957 |
| A | `W4/edit-after-completion` | display_commit_ms | 0.3550 | 0.2997 | 0.844 | 0.5219 | 0.4234 | 0.811 |
| A | `W4/edit-after-completion` | input_commit_ms | 0.0134 | 0.0110 | 0.821 | 0.0184 | 0.0165 | 0.897 |
| A | `W5/large-file` | display_commit_ms | 3.6538 | 3.7220 | 1.019 | 1658.2773 | 1954.8216 | 1.179 |
| A | `W5/large-file` | input_commit_ms | 5.3971 | 5.1589 | 0.956 | 49.2177 | 59.5300 | 1.210 |
| A | `X1/backend-chain` | backend_turnaround_ms | 1.5574 | 1.6246 | 1.043 | 2.9328 | 3.9258 | 1.339 |
| A | `X1/backend-chain` | display_commit_ms | 1.4760 | 1.5233 | 1.032 | 1.9567 | 1.8170 | 0.929 |
| A | `X1/backend-chain` | request_emit_ms | 0.5798 | 0.5445 | 0.939 | 0.7226 | 1.2262 | 1.697 |
| A | `X1/backend-chain` | result_integrate_ms | 0.0377 | 0.0362 | 0.960 | 0.0815 | 0.0427 | 0.524 |
| B | `W1/typing` | display_commit_ms | 7.0500 | 7.7620 | 1.101 | 51.6989 | 56.4351 | 1.092 |
| B | `W1/typing` | input_commit_ms | 1.7238 | 1.8277 | 1.060 | 36.8702 | 44.0860 | 1.196 |
| B | `W2/capf-hit[inline]` | display_commit_ms | 0.5059 | 0.4895 | 0.968 | 1.5121 | 1.0612 | 0.702 |
| B | `W2/capf-hit[inline]` | input_commit_ms | 0.0103 | 0.0103 | 1.000 | 0.0436 | 0.0525 | 1.204 |
| B | `W2/capf-hit[popup]` | display_commit_ms | 0.5028 | 0.5884 | 1.170 | 0.6471 | 1.2932 | 1.998 |
| B | `W2/capf-hit[popup]` | input_commit_ms | 0.0100 | 0.0100 | 1.000 | 0.0603 | 0.0157 | 0.260 |
| B | `W3/capf-miss[inline]` | display_commit_ms | 0.5908 | 0.5579 | 0.944 | 1.9808 | 0.8295 | 0.419 |
| B | `W3/capf-miss[inline]` | input_commit_ms | 0.0105 | 0.0100 | 0.952 | 0.1171 | 0.0119 | 0.102 |
| B | `W3/capf-miss[popup]` | display_commit_ms | 0.5612 | 0.5345 | 0.952 | 0.8283 | 1.1394 | 1.376 |
| B | `W3/capf-miss[popup]` | input_commit_ms | 0.0098 | 0.0095 | 0.969 | 0.0138 | 0.0119 | 0.862 |
| B | `W4/edit-after-completion` | display_commit_ms | 0.3674 | 0.3455 | 0.940 | 1.5996 | 24.6511 | 15.411 |
| B | `W4/edit-after-completion` | input_commit_ms | 0.0153 | 0.0124 | 0.810 | 0.1266 | 0.0675 | 0.533 |
| B | `W5/large-file` | display_commit_ms | 3.5629 | 3.4132 | 0.958 | 2901.8593 | 1882.3588 | 0.649 |
| B | `W5/large-file` | input_commit_ms | 4.3604 | 4.9086 | 1.126 | 47.7941 | 51.5232 | 1.078 |
| B | `X1/backend-chain` | backend_turnaround_ms | 1.9832 | 1.5280 | 0.770 | 7.1614 | 6.7980 | 0.949 |
| B | `X1/backend-chain` | display_commit_ms | 1.6665 | 1.6396 | 0.984 | 2.4617 | 22.5549 | 9.162 |
| B | `X1/backend-chain` | request_emit_ms | 0.5944 | 0.5524 | 0.929 | 1.7176 | 2.2776 | 1.326 |
| B | `X1/backend-chain` | result_integrate_ms | 0.0398 | 0.0381 | 0.957 | 0.0665 | 0.0470 | 0.707 |
| C | `W1/typing` | display_commit_ms | 2.9438 | 7.6363 | 2.594 | 13.9952 | 67.5521 | 4.827 |
| C | `W1/typing` | input_commit_ms | 0.7710 | 1.8623 | 2.415 | 10.9577 | 38.1982 | 3.486 |
| C | `W2/capf-hit[inline]` | display_commit_ms | 0.2415 | 0.5059 | 2.095 | 0.8197 | 1.1895 | 1.451 |
| C | `W2/capf-hit[inline]` | input_commit_ms | 0.0052 | 0.0103 | 1.981 | 0.0081 | 0.0532 | 6.568 |
| C | `W2/capf-hit[popup]` | display_commit_ms | 0.2353 | 0.5085 | 2.161 | 0.3440 | 0.7946 | 2.310 |
| C | `W2/capf-hit[popup]` | input_commit_ms | 0.0052 | 0.0103 | 1.981 | 0.0083 | 0.0479 | 5.771 |
| C | `W3/capf-miss[inline]` | display_commit_ms | 0.2789 | 0.5856 | 2.100 | 0.3791 | 1.0056 | 2.653 |
| C | `W3/capf-miss[inline]` | input_commit_ms | 0.0052 | 0.0105 | 2.019 | 0.0086 | 0.0145 | 1.686 |
| C | `W3/capf-miss[popup]` | display_commit_ms | 0.2806 | 0.5844 | 2.083 | 0.3757 | 1.2596 | 3.353 |
| C | `W3/capf-miss[popup]` | input_commit_ms | 0.0052 | 0.0103 | 1.981 | 0.0064 | 0.0157 | 2.453 |
| C | `W4/edit-after-completion` | display_commit_ms | 0.1504 | 0.3688 | 2.452 | 0.1991 | 0.5922 | 2.974 |
| C | `W4/edit-after-completion` | input_commit_ms | 0.0048 | 0.0138 | 2.875 | 0.0103 | 0.0203 | 1.971 |
| C | `W5/large-file` | display_commit_ms | 1.6637 | 4.5490 | 2.734 | 809.5920 | 3931.7954 | 4.857 |
| C | `W5/large-file` | input_commit_ms | 2.1009 | 4.7257 | 2.249 | 19.8178 | 97.8513 | 4.938 |
| C | `X1/backend-chain` | backend_turnaround_ms | 0.8428 | 1.4787 | 1.755 | 1.2455 | 6.2532 | 5.021 |
| C | `X1/backend-chain` | display_commit_ms | 0.7389 | 1.6105 | 2.180 | 1.2329 | 5.8689 | 4.760 |
| C | `X1/backend-chain` | request_emit_ms | 0.3290 | 0.5352 | 1.627 | 0.5295 | 16.4618 | 31.089 |
| C | `X1/backend-chain` | result_integrate_ms | 0.0200 | 0.0403 | 2.015 | 0.0308 | 0.0465 | 1.510 |
| D | `W1/typing` | display_commit_ms | 13.1855 | 3.9418 | 0.299 | 79.4618 | 23.9038 | 0.301 |
| D | `W1/typing` | input_commit_ms | 1.9155 | 0.9508 | 0.496 | 52.0012 | 16.3150 | 0.314 |
| D | `W2/capf-hit[inline]` | display_commit_ms | 0.5708 | 0.2587 | 0.453 | 2.1522 | 0.5777 | 0.268 |
| D | `W2/capf-hit[inline]` | input_commit_ms | 0.0122 | 0.0060 | 0.492 | 0.0157 | 0.0103 | 0.656 |
| D | `W2/capf-hit[popup]` | display_commit_ms | 0.5796 | 0.2606 | 0.450 | 1.1601 | 0.3662 | 0.316 |
| D | `W2/capf-hit[popup]` | input_commit_ms | 0.0112 | 0.0060 | 0.536 | 0.1667 | 0.0465 | 0.279 |
| D | `W3/capf-miss[inline]` | display_commit_ms | 0.6504 | 0.2897 | 0.445 | 0.9594 | 0.8328 | 0.868 |
| D | `W3/capf-miss[inline]` | input_commit_ms | 0.0107 | 0.0060 | 0.561 | 0.0494 | 0.0091 | 0.184 |
| D | `W3/capf-miss[popup]` | display_commit_ms | 0.6053 | 0.2851 | 0.471 | 0.9508 | 0.4110 | 0.432 |
| D | `W3/capf-miss[popup]` | input_commit_ms | 0.0107 | 0.0057 | 0.533 | 0.1304 | 0.0083 | 0.064 |
| D | `W4/edit-after-completion` | display_commit_ms | 0.4122 | 0.1621 | 0.393 | 1.8630 | 0.2134 | 0.115 |
| D | `W4/edit-after-completion` | input_commit_ms | 0.0174 | 0.0048 | 0.276 | 0.0298 | 0.0086 | 0.289 |
| D | `W5/large-file` | display_commit_ms | 4.5764 | 1.7128 | 0.374 | 3225.5850 | 898.9713 | 0.279 |
| D | `W5/large-file` | input_commit_ms | 6.1936 | 2.2795 | 0.368 | 66.1354 | 23.0119 | 0.348 |
| D | `X1/backend-chain` | backend_turnaround_ms | 1.2717 | 0.7584 | 0.596 | 2.0773 | 1.0412 | 0.501 |
| D | `X1/backend-chain` | display_commit_ms | 1.1518 | 0.7079 | 0.615 | 1.9655 | 1.1086 | 0.564 |
| D | `X1/backend-chain` | request_emit_ms | 0.4852 | 0.2601 | 0.536 | 0.7684 | 0.4354 | 0.567 |
| D | `X1/backend-chain` | result_integrate_ms | 0.0362 | 0.0150 | 0.414 | 0.0956 | 0.0229 | 0.240 |
