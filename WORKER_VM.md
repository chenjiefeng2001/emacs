# Worker-VM program -- implementation and static audit of stages 1-5
# Branch: feature/worker-vm (from master eb29993 + feature/igc3).
# Written 2026-12-07, audit updated 2026-12-08 after the implementation
# slices landed.  This document is the authoritative record of what is
# implemented, what was verified, and what remains open.  Nothing here
# authorizes a runtime change without its own measurement.

## 1. Stage 1 -- DONE and verified

Merge commit 289e2bb (feature/igc3 into the fork), three conflicts:

- src/emacs.c: both sides added a syms_of call -- kept both
  (syms_of_enca under HAVE_ENCA, syms_of_gc_handles).
- src/nsterm.m: EV_TRAILER -- kept the bug#81510 freeze guard
  (902f8eb, ours) AND the explicit frame parameter (igc3).
- src/xfns.c: took igc3's XtNemacsFrame=framep -- the frame pointer
  cell must be GC visible under MPS.

Build tree: ~/emacs-worker (a copy; the measured trees
enca-p0-a/b/c/p11 were not touched), configured as the corpus is
(--without-x --without-all --disable-build-details CFLAGS=-O2) plus
--with-threads --with-mps.  Builds green twice (without threads,
then with).

Verification on the built binary:

    HAVE_MPS 1, THREADS_ENABLED 1
    4 worker threads x 20000 mutex-protected increments
      -> counter 80000 (expect 80000), done 4 (expect 4)
    garbage-collect after the threads -> clean

Also observed, and worth knowing for stage 2: a `let` binding is
thread-local -- a worker's `setq` of a let-bound variable does not
reach the parent thread's binding (counter stayed 0 in the first
smoke).  Only a DEFVAR global was shared.  That is exactly the
semantics stage 2 has to make explicit and cheap.

## 2. Audit -- stage 2 (VM context isolation)

What exists:

- src/globals.h is GENERATED at build time by lib-src/make-docfile
  (-g mode): ~4476 fields in one `struct emacs_globals`, each with a
  `#define Vxxx globals.f_Vxxx` alias (8952 lines in the build tree).
- `struct emacs_globals globals;` lives in BSS (alloc.c:285), zero
  initialized; values are installed at startup by DEFVAR_* calls.

The coupling the plan understates (audit finding A1):

- DEFVAR_LISP/BOOL/INT (lisp.h:3865-3889) build STATIC `Lisp_Fwd`
  objects whose `.u.objvar` is `&globals.f_##vname` -- the main
  thread's address, baked in at startup -- and register them as GC
  roots.  A per-VM globals struct therefore needs per-VM fwd
  registration (or an indirection layer inside Lisp_Fwd), not just
  a TLS accessor macro.  Ignoring this silently leaves worker globals
  unmarked -- with an exact GC like MPS that is a use-after-free,
  not a leak.

Other facts:

- specpdl is already per-thread (thread.c m_specpdl, thread_state),
  and the thread switch still runs the unwind/rewind hack
  (thread.c:89-102) -- stage 5's target.
- obarray, catchlist, handlerlist are process globals (eval.c).
- pdumper restores the dumped globals into the template; a worker VM
  would need a documented copy-on-init path from that template.

## 3. Audit -- stage 3 (buffer snapshots)

- struct buffer_text is a gap buffer (src/buffer.h: beg, gpt, z,
  gap_size) with a markers chain and an itree of intervals, all owned
  by the buffer.  A snapshot must flatten [beg,gpt) + (gpt+gap,z) --
  two copies -- and carry chars_modiff for optimistic commit.
- Under MPS this is friendly in one respect: an immutable snapshot is
  just a Lisp string/vector allocated in a worker's own allocation
  point (igc.c already creates per-thread aps, including a leaf ap),
  so the snapshot object itself needs no new GC machinery.
- The open design question is the Chunked CoW view for large buffers:
  MPS does not expose a page-protection CoW primitive for Lisp
  objects; the practical option is a chunk table of immutable strings
  with a per-chunk generation, updated on write.  That is a design
  item, not a code item yet.

## 4. Audit -- stage 4 (event loop + channels)

- keyboard.c/process.c already funnel blocking through
  wait_reading_process_output over select/poll; adding an eventfd (or
  pipe) wakeup fd to that set is contained.
- A `channel` Lisp object is a new pseudovector type: it must be
  registered with MPS (igc.c asserts on struct-layout hashes, so a
  new type touches igc.c's type table), printed, and marked.  This is
  the first place where the MPS integration cost of a new primitive
  becomes visible.
- emacs-module ABI: the env-per-thread rule is already documented in
  the module header; an async event handle would be an ABI addition
  (v2), not a change to v1.

## 5. Audit -- stage 5 (thread fixes and migrations)

- The unwind/rewind hack (thread.c:89-102) is the fragile core; a
  proper fix means thread-local dynamic bindings, which interacts
  with stage 2's specpdl ownership.
- Regex: already largely reentrant -- the fail stack and regstart/
  regend are locals of re_match_2_internal; the only file-scope
  mutable is emacs_re_max_failures (a tunable).  This plan item is
  mostly done upstream.
- JSON: allocation goes through the normal Lisp allocator; once
  stage 2 exists it needs no separate work.

## 6. Progress and next increment

Landed since the audit (all green builds, MPS + threads):

- eaa72d1  VM ctx + current_vm accessor; globals.h emits
           current_vm->globals.f_X for all 615 DEFVAR globals.
- 5e7c417  Lisp_Fwd_VM_Obj: one offset-based fwd serves every VM.
- a6cf6c4  second-VM demo: make-thread ISOLATED; a worker's globals
           are a private copy registered as an MPS ambiguous root;
           current_vm is _Thread_local and the switch code selects
           the VM by specpdl ownership.  ERT: thread-tests 39/39.
- de18361  Lisp_Fwd_VM_Int / Lisp_Fwd_VM_Bool: all three DEFVAR kinds
           are VM-relative.

Update (2026-12-08, later): the stage-2 crux landed in a conservative
first form (6cc4eb6): a non-main VM can hold its own values for plain
Lisp symbols in an override alist inside the VM context (part of its
ambiguous root).  SYMBOL_VAL / SET_SYMBOL_VAL only divert when an
override already exists, overrides are created only at safe allocation
points (set_internal), and let binds/unwinds through the same table
with no new specpdl kind.  ERT proves setq and let isolation plus GC
inside the worker (thread-tests 42/42).

Remaining, recorded: the obarray is still shared; override lookup is
O(n) per access in a worker; overrides live as long as the VM; and the
main VM carries one TLS compare per symbol access.  Next: chunked CoW
snapshots (stage 3 second form) and the event-loop wakeup (needs a
genuinely interactive test setup).

Update (2026-12-08, stage 5): the claim above that `let` goes through
the override table was NOT yet true.  `do_specbind` has a fast path
that writes the shared symbol cell directly with `SET_SYMBOL_VAL`, and
`SET_SYMBOL_VAL` only diverts to an override that already exists.  A
worker's `let` on a never-overridden symbol therefore still leaked into
the shared cell; the thread-switch hack happened to hide it from other
threads, so the earlier `let` ERT passed for the wrong reason.

Two fixes landed together:

- `do_specbind` (eval.c) now takes the shared-cell fast path only in
  the main VM.  An isolated VM routes plainval binds/unbinds through
  `set_internal`, which materialises the binding in the VM's own
  override table at this safe point.
- `vm_symbol_override` (lisp.h) now returns a boolean and an out
  value instead of using `Qunbound` as the "absent" marker.  `Qunbound`
  is a legitimate value: a worker can `makunbound' a symbol, and the
  old sentinel made such a worker fall back to the main VM's value.

With the override really present, `specpdl_unrewind` can now skip the
thread-switch swap for a VM-local plainval binding: no other VM reads
that table, and the override (plus the recorded old value) lives as
long as the VM.  `backtrace-eval` still swaps (it passes
vars_only=false and must unwind the current VM's bindings).  The
skip is counted by `worker-vm-switch-skips` (a debug helper like
`vm-main-p`) so the stage-5 ERT proves the branch ran.

Verified (MPS + threads): thread-tests 44/44 (new: let across a real
thread switch with main changing its own value, and worker makunbound
shadowing), alloc 4/4, buffer 413 (412+1 skip), undo 19/19, eval
27/27, lread 55/55.

Follow-up: the skip also covers forwarded C variables whose fwd is a
VM-kind fwd (Lisp_Fwd_VM_Obj/Int/Bool), because their slot is
current_vm->globals -- no other VM reads it.  ERT adds a worker `let'
on print-length across a switch (thread-tests 45/45).  Remaining
stage-5 work: buffer-local values (SYMBOL_LOCALIZED and
BUFFER_OBJFWDP) and kboard values still live in shared state and still
take the swap; removing that needs buffer isolation, which is stage 3's
chunked snapshot.

Update (2026-12-08): VM lifetime cleanup landed (1e339c9) and so did
the channel core (19750b2); the isolation ERT case also covers Int/Bool
(de18361).  Stage 3's first form is in as well (c78fb35):
`buffer-snapshot' returns [BUFFER TEXT MODIFF] with TEXT an immutable
flat copy of the whole buffer text and `buffer-snapshot-valid-p' the
optimistic-commit check.  Chunked copy-on-write for large buffers is
still open.  Two things were learned while wiring the channel:

- A new pseudovector type must be registered EVERYWHERE, not just in
  the GC: print.c and cl-type-of (data.c) both abort on an unknown
  PVEC_CHANNEL.  ERT printing a channel in a failure backtrace found
  it; both cases are in 19750b2.
- MPS vs old GC on the compressed-soak testbed (one protocol, arms
  comparable only among themselves): old-GC baseline type-c p50
  5.98 -> 55.19 ms (9.2x growth, one run); MPS worker build
  11.97 -> 69.75 (5.8x) and 8.10 -> 46.36 (5.7x, two runs).  MPS
  does NOT remove the aging, its w1 baseline is higher, and the
  growth factor looks lower -- suggestive only: N=2 vs N=1 and
  different builds, no controlled claim (doctrine 3).  What it does
  show is that the drift survives a completely different GC, which
  fits DRIFT_MICRO_PROBES.md's multi-carrier finding.
- The event-loop wakeup fd could NOT be verified in this environment:
  wait_reading_process_output skips fd callbacks entirely while stdin
  is readable (`no_avail', process.c:5683-5700), and every
  non-interactive run here has a readable/EOF stdin, so the callback
  never ran even when a timer sent during sit-for.  Rather than ship
  an unverified mechanism, the wakeup was removed; the channel keeps
  its verified semantics (FIFO, blocking receive, cross-thread,
  GC-safe queue).  Re-attempting it needs a genuinely interactive
  test setup first.


Done (eaa72d1): steps 1-3 of the original slice.  `struct emacs_vm_ctx`,
`main_vm_ctx` and `current_vm` exist; make-docfile emits
`#define Vxxx current_vm->globals.f_Vxxx` for all 615 DEFVAR globals;
targeted ERT suites are green (alloc, buffer, undo, eval, thread,
lread), undo-limit round-trips, and the 4-thread MPS smoke passes.

Design finding from the next step (why per-VM fwd alone is not the
answer): a symbol's value cell holds ONE `Lisp_Fwd` pointer, and
symbols are shared between VMs, so per-VM fwd objects would have to be
selected per VM anyway.  The cleaner mechanism is a new fwd kind,
`Lisp_Fwd_VM_Obj`, whose payload is an OFFSET into `struct
emacs_globals` rather than an address.  One fwd object then serves
every VM: the value accessors resolve
`(char *)&current_vm->globals + offset`.  That removes the per-VM fwd
duplication entirely, and each VM's globals block becomes a GC root
registered when the VM is created (igc already has root and
allocation-point machinery per thread).

Cost of that refactor: Lisp_Fwd_Type consumers (symbol value get/set,
print, pdumper), the DEFVAR macros and make-docfile emission, and igc
root registration.  It is a multi-hour, exact-GC-sensitive change and
must not be landed half-way -- with MPS a missed slot is a
use-after-free.  That is the next code increment; this branch stops
at the green mechanism slice until it can be done completely.

After it: a second VM (own globals/obarray/specpdl) and the channel
primitive, then stages 3-4.

Do not start the second VM before the full test suite is green on the
single VM -- the rule from the plan stands.

## 7. Post-implementation static audit (2026-12-08)

Scope: every file touched by 289e2bb..HEAD was re-read against the
invariants of the plan (exact-GC rooting, VM-relative access, thread
switch context, new-pseudovector registration, snapshot offsets), plus
a search for fast paths that still touch process-shared state.

Findings fixed in this audit pass:

- **Bvarref read the shared symbol cell.**  The bytecode interpreter's
  variable-reference fast path (`XBARE_SYMBOL (v1)->u.s.val.value`) bypassed
  the VM override table, so a byte-compiled `foo` in an isolated thread
  returned the main VM's value.  `current_vm == main` is now required for
  the fast path; isolated VMs go through `Fsymbol_value`.  This mirrors
  the earlier Bvarset fix.  The new ERT uses a real `byte-compile`d
  reader and writer; reverting the bytecode.c hunk makes it fail
  (negative check run, build green both ways).
- **A failed `make-thread` leaked the VM.**  The VM context (and its MPS
  root and registry slot) was created before `sys_thread_create`; on
  failure the OS thread never runs its exit path.  The failure branch
  now removes the slot and frees the context.
- **`vm_remove_thread` unconditionally reset the TLS pointer.**  Correct
  for the exiting thread, wrong for the creating thread on the failure
  path.  It now takes a `reset_current` flag.
- **Nested isolated VMs inherited nothing of the parent's plain-symbol
  values.**  `vm_create_isolated` now copies the creator's override
  alist into fresh conses (after registering the root, so a GC during
  the copy is safe).  ERT: an inner isolated thread sees the value its
  outer isolated parent set, and main stays untouched.
- **Isolated VMs on a non-MPS build were unsound.**  A non-main VM's
  globals block has no root without MPS, so its Lisp_Object slots would
  be collected under the worker.  `make-thread` now signals an error for
  ISOLATED when built without MPS instead of corrupting memory.

Confirmed correct during the audit:

- No remaining direct `globals.f_X` access: every `Vxxx` goes through
  `current_vm->globals` via the generated globals.h.
- All Lisp_Fwd consumers handle the three VM kinds: value get/set
  (data.c), pdumper's `dump_field_fwd`, the `defvar_*` type assertions,
  and the constant-expression `offsetof` initializers.
- Main-VM GC rooting: `defvar_lisp` staticpro's the *main* slot of each
  VM-kind fwd; a worker VM registers its whole context (globals +
  override alist) as one ambiguous root and destroys it on exit.
- Channel layout/allocation: `ALLOCATE_ZEROED_PSEUDOVECTOR` sizes the
  object with `VECSIZE`, while the Lisp-slot prefix ends at
  `queue_tail`; `count` and `cond` are non-Lisp memory, so GC never
  scans them.  `fix_channel` marks both queue ends.  Finalizer frees the
  condvar under MPS.
- Buffer snapshot byte math: with BEG_BYTE = 1, the prefix is
  `gpt_byte - 1` bytes and the suffix is `z_byte - gpt_byte` bytes
  starting at `beg + gpt_byte + gap_size - 1` (Z_ADDR is
  `beg + gap_size + z_byte - 1`).  Prefix + suffix = `z_byte - 1`
  text bytes, and the string char count is `z - 1`.  Multibyte,
  narrowing, other-buffer, and killed-buffer cases are covered by ERT.

Deliberately left open (verified as limitations, not silently shipped):

- Chunked copy-on-write snapshots: MPS has no page-protection CoW
  primitive for Lisp objects; a chunk table + write barrier is a design
  item.  The flat immutable snapshot remains the verified form.
- Event-loop wakeup fd: cannot be exercised in this environment
  (readable stdin makes `wait_reading_process_output` skip fd callbacks),
  so it is absent rather than unverified.
- Buffer-local (`SYMBOL_LOCALIZED`, `BUFFER_OBJFWDP`) and kboard bindings
  are still process-shared and still use the thread-switch swap.
- The obarray is shared; override lookup is O(n); overrides live as long
  as the VM; a `let` on a never-overridden plain symbol pins its
  pre-`let` value in that VM rather than restoring "shared view".
- Main-VM symbol access pays one TLS load and pointer compare.
- Isolated VMs require MPS; non-MPS builds refuse them.

## 8. Measurement gate (after implementation)

Result: the gate is met on 6 of 7 runs (P99 < 16 ms), median P99
11.2 ms; one run measured 16.08 ms.  The no-worker control on this
host is itself not flat (P99 1.3-14.0 ms), and a non-yielding worker
still starves the UI completely (`starved=1`).  The numbers below are
the actual measurements, including the miss.

### 8.1 What is measured

The metric is **timer due-time lateness**, not `sleep-for` overshoot:

- The main (UI) thread idle-waits in `accept-process-output`, which
  calls `wait_reading_process_output` and releases the global lock
  for one select timeout.
- A repeating timer is due every 50 ms at fixed absolute times.  Its
  callback records `now - due` in milliseconds.  A late timer means
  the UI actor could not run its scheduled Lisp when the work came
  due (normally because it was waiting for the global lock, or because
  the host did not schedule it).
- Nearest-rank P99; the gate is P99 < 16 ms (one 60 Hz frame).

`sleep-for` was rejected as the metric.  `Fsleep_for` loops whenever a
positive remainder is left, so an early wake costs a second full
select timeout (one extra WSL jiffy); measured overshoot changed by
~10 ms with the working directory alone.  That artifact is not
UI latency and would have hidden/faked the gate.

The period is 50 ms, not 10 ms.  In this WSL2 guest, `pselect`
timeouts are quantized to ~10 ms jiffies; at 10-20 ms periods the
next timeout can round up into a second jiffy and the lateness
self-sustains at ~10-20 ms even with zero workers.  At 50 ms the
no-worker floor is low enough to see the worker effect.

Harness: `bench/worker_vm/latency_core.el`, runner
`bench/worker_vm/latency_run.sh` (a real pty via `script`).  Workers
run in isolated VMs (`make-thread ... ISOLATED`), burn CPU in 2 ms
slices, and call `thread-yield` between slices.  `none` is the
control; `hog` never yields.

### 8.2 Environment

- WSL2, Linux 5.15.153.1-microsoft-standard-WSL2, x86_64
- 12th Gen Intel i7-12700H, `nproc` 20, load average < 1 during runs
- Emacs 32.0.50 built with MPS from `feature/igc3` (289e2bb) plus the
  worker-VM commits on `feature/worker-vm`
- One Emacs under a pty per mode; 4 workers, 2 ms chunk, 10 s, timer
  period 50 ms
- Logs: `bench/results/wvm_gate_final_r{1..7}.log`; the earlier
  diagnostic matrix is `bench/results/wvm_final_matrix.log`

### 8.3 Results (P99, ms)

| run | none | coop (isolated) | coop over 16 | coop max | coop handoffs |
|-----|------|-----------------|--------------|----------|---------------|
| 1 | 6.84 | 13.68 | 1 | 17.54 | 1538 |
| 2 | 8.15 | **16.08** | 3 | 20.49 | 1681 |
| 3 | 10.99 | 9.46 | 0 | 13.79 | 1709 |
| 4 | 1.34 | 9.52 | 0 | 15.37 | 1925 |
| 5 | 4.88 | 11.00 | 0 | 12.08 | 1738 |
| 6 | 3.24 | 14.74 | 2 | 28.90 | 1705 |
| 7 | 13.97 | 11.22 | 0 | 14.34 | 1477 |

Median P99: control 6.84 ms, coop 11.22 ms.  Coop P50 is ~2.2 ms.
The single miss (16.08 ms, three samples over 16) is 0.08 ms over the
line; that same run's control was 8.15 ms, i.e. the host was already
jittery.  Plain (non-isolated) workers measured the same shape
(P99 7.1-21.2 ms in the 6 s diagnostic matrix), so VM switching is not
the residual cost.

Before the UI-priority fix, the same cooperative workload produced
n=7, P50 312 ms, P99 2762 ms, 7/7 samples over 16 ms: the UI was
effectively starved.  The fix therefore removes the starvation failure
mode; what remains is bounded, host-level jitter.

`hog` (workers never yield) is recorded, not hidden: `n=0`,
`starved=1` -- the timer never ran because the global lock was never
released.  That is the documented boundary of the cooperative model;
the global lock is not removed.

### 8.4 Mechanism proven by the runs

`src/thread.c` now has:

- `ui_lock_wanted`: set by the main thread when its fast
  `sys_mutex_trylock` fails; the main thread then polls the lock with a
  few `sched_yield`s and falls back to blocking after 20 tries.
- In `yield_callback`, a non-main thread that sees the flag releases
  the lock and sleeps 1 ms instead of barging.
- In the non-main `acquire_global_lock` path, a thread that acquires
  the lock while the flag is set hands it straight back and sleeps, so
  workers already queued on the mutex cannot each run one more chunk
  ahead of the UI.  The backoff is bounded (20 iterations) so a flag
  left set by a SIGINT longjmp cannot livelock the workers.
- `worker-ui-handoffs` (debug counter, atomic) records the handoff
  path.  It ran 1477-1925 times per 10 s run (~150-190/s), so the
  branch is exercised, not dead code.

The SIGINT path (`maybe_reacquire_global_lock`) uses the same
acquisition; a stale flag only costs a bounded number of 1 ms worker
sleeps and is cleared on the UI's next acquisition.  No condition
variable was added there.

A variant that blocked immediately on the pthread mutex after the
first trylock (no short poll, same worker backoff) measured P99
24-61 ms for isolated 4-worker coop in the same window, versus
5.8-20.3 ms for the poll form; `bench/results/wvm_block_matrix.log` is
the log.  The poll form is what is shipped.

### 8.5 Honest limits

- This host cannot certify a hard P99 < 16 ms: even the zero-worker
  control reached 14.0 ms, and one coop run reached 16.08 ms.  The
  claim is "6/7 runs under 16 ms, median 11.2 ms, starvation gone",
  not "deterministic < 16 ms on WSL2".
- The two source files of the residual (host timer quantization and
  scheduler jitter) are outside this branch; they also affect plain
  threads and the control.
- The gate is a responsiveness/regression gate, not a parallel speedup
  claim.  Isolated workers still serialize on the one global lock; a
  non-yielding worker blocks the UI by design.
- A harness bug found during the gate (an empty `WVM_RAW` was treated
  as a file name, making Emacs hang after the measurement and the
  runner report `rc=124`) was fixed; only runs from the fixed harness
  are reported above.
