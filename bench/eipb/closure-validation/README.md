# ENCA native gate logs -- P5-0 closure validation

Raw logs from the five-configuration native ENCA gate run at P5-0
closure, 2026-09-17.  Findings and their interpretation:
../phase5/probe/REPORT.md section 7 (V1, V2, V3).

Result summary (verbatim from the run):

| configuration | result |
|---|---|
| `-O1 -Wall -Wextra -Werror` | BUILD FAIL -- V2, unused parameter in `src/enca/lsp/transport.c:27` |
| `-O2 -Wall -Wextra -Werror` | BUILD FAIL -- same finding |
| ASan + LSan | builds; 108/108 suites ok; **exit 1** -- V3, 46204 bytes in 443 allocations |
| UBSan `-fno-sanitize-recover=all` | **PASS** -- 34198 checks, 0 failures |
| TSan | **PASS** -- 34198 checks, 0 failures |

Files:

    werror.build.log   -Werror build output (fails at transport.c:27)
    opt.build.log      -O2 -Werror build output (same failure)
    asan.build.log     ASan build output (ok)
    asan.run.log       ASan+LSan run: 108 suite lines, leak records
    ubsan.build.log    UBSan build output (ok)
    ubsan.run.log      UBSan run: 34198 checks, 0 failures
    tsan.build.log     TSan build output (ok)
    tsan.run.log       TSan run: 34198 checks, 0 failures, no races

How these were produced (source lists come from `test/enca/Makefile`,
the authoritative list):

    cd test/enca
    gcc -std=gnu11 -O1 -g -Wall -Wextra -Werror -I../../src \
        -o enca_tests_werror  $(ENCA_SRC) $(TEST_SRC)
    gcc -std=gnu11 -O1 -g -fsanitize=address -fno-omit-frame-pointer \
        -Wall -Wextra -I../../src -o enca_tests_asan $(ENCA_SRC) $(TEST_SRC)
    ASAN_OPTIONS=detect_leaks=1 ./enca_tests_asan
    gcc -std=gnu11 -O1 -g -fsanitize=undefined \
        -fno-sanitize-recover=all -fno-omit-frame-pointer \
        -DENCA_TEST_UBSAN=1 -Wall -Wextra -I../../src \
        -o enca_tests_ubsan $(ENCA_SRC) $(TEST_SRC) && ./enca_tests_ubsan
    gcc -std=gnu11 -O1 -g -fsanitize=thread -fno-omit-frame-pointer \
        -Wall -Wextra -I../../src -o enca_tests_tsan $(ENCA_SRC) $(TEST_SRC) \
        && ./enca_tests_tsan

Compiler: gcc 13.3.0 (Ubuntu 24.04).  This host has no clang, so the
Makefile's clang `-std=c23` was rendered as `-std=gnu11` -- the standard
the Makefile's own `gcc-check` target uses.  `-std=c23` is also what
makes strict-ISO builds fail on `posix_memalign` / `clock_gettime` /
`CLOCK_MONOTONIC`; that is a property of the strict dialect, not of the
code, and is why the gcc path uses gnu11.

V1 (the CI workflow cannot link because its hardcoded source list is
stale) was found by running the workflow's own list first; it is
described in REPORT.md section 7 because no log is needed to show it:
`.github/workflows/enca-linux.yml` omits 6 ENCA sources and 7 test
files that `test/enca/main.c` references.