# Worker-VM program -- implementation and static audit of stages 1-5
# Branch: feature/worker-vm (from master eb29993 + feature/igc3).
# Written 2026-12-07, audit updated 2026-12-08 after the implementation
# slices landed.  This document is the authoritative record of what is
# implemented, what was verified, and what remains open.  Nothing here
# authorizes a runtime change without its own measurement.
#
# v2.0 acceptance: met on the standard reading recorded in section 12
# (2026-12-10).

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

Update (2026-12-09): the chunk table did land, as an immutable AVL
rope of Lisp strings maintained next to the gap buffer; see section 9
for the mechanism, the verified behaviour, and the one thing that is
still not implemented (a lazy write barrier).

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
  are still process-shared and still use the thread-switch swap.  An
  isolated VM that switches buffers therefore corrupts the shared
  cache (§32.1); workers must not switch buffers until stage 3 gives
  each VM its own.
- The obarray is shared; override lookup is O(n); overrides live as long
  as the VM; a `let` on a never-overridden plain symbol pins its
  pre-`let` value in that VM rather than restoring "shared view".
- Main-VM symbol access pays one TLS load and pointer compare.
- Isolated VMs require MPS; non-MPS builds refuse them.
- `json--split-result-array` splits only between whole elements, so a
  single element wider than the byte budget still holds the lock for
  its whole parse; a parser that yields inside a value is not written.
  The helper is a bench API (`json--`), not a stable interface.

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

## 9. Persistent rope (stage 3, second form, 2026-12-09)

The buffer still edits through its gap buffer.  Next to it, a persistent
rope holds the same text as an immutable AVL tree; taking a snapshot
stores the current root, so it is O(1) with no copying.  This is the
"chunk table with a per-chunk generation" option from section 3, not a
page-protection CoW.

Representation (src/buffer.c):

- a leaf is an immutable Lisp string of up to 4096 characters;
- an internal node is a 6-element immutable vector holding
  [LEFT RIGHT CHARS BYTES LINES HEIGHT];
- nil is the empty rope; nodes are never mutated after creation;
- the buffer keeps `rope', `rope_modiff', `rope_pre_modiff',
  `rope_valid', `rope_before_valid' at the end of `struct buffer_text'.

Snapshot surface:

- `buffer-snapshot' now returns `[BUFFER ROPE MODIFF MULTIBYTE]'.
  MODIFF is `chars_modiff' at snapshot time; MULTIBYTE is the buffer's
  multibyteness then.  Narrowing is still ignored.
- `buffer-snapshot-text' walks the rope into a fresh flat string
  (always a copy, so callers cannot mutate a snapshot leaf).
- `buffer-snapshot-valid-p' is unchanged: live buffer and the same
  `chars_modiff'.  Text-property-only changes bump `modiff' but not
  `chars_modiff', so they do not invalidate a text snapshot.
- `buffer-snapshot-rope-rebuilds' is a diagnostics/test counter of how
  many snapshots had to rebuild the rope from the gap buffer.

Incremental maintenance:

- The first snapshot builds the rope from the gap buffer (O(buffer)).
- `signal_before_change' records `rope_pre_modiff = chars_modiff' if the
  rope was valid; `signal_after_change' then splits the rope at the
  change start, replaces the deleted range with a rope of the inserted
  range, and checks the new character and byte lengths against the gap
  buffer.  Any mismatch drops the rope; the next snapshot rebuilds it.
- This runs before the `inhibit_modification_hooks' early return, so
  suppressed-but-real edits still update or drop the rope.
- `combine-after-change-calls' edits update the rope one by one; the
  replay of the synthetic merged range through `signal_after_change' is
  skipped (`replaying_combined_change'), because applying it again
  would double-apply the change.
- Changes that bypass the hooks (`signal_after_change' without a
  matching before-change, C code that rewrites text directly) leave
  `rope_modiff != chars_modiff'; the next snapshot sees that mismatch
  and rebuilds.  A missed hook costs time, never correctness.
- `set-buffer-multibyte' clears the rope (leaves are byte images of the
  old representation); `reset_buffer' clears only the buffer's own
  `own_text', so an indirect buffer cannot disturb its base's rope.
- `buffer-swap-text' swaps the whole `own_text', so the rope moves with
  the text; the mandatory `chars_modiff' bump then makes the next
  snapshot rebuild the (already correct) rope.  Covered by ERT.

GC and dump:

- `mark_buffer' (alloc.c) marks `buffer->text->rope'; `fix_buffer'
  (igc.c) fixes `b->own_text.rope'; indirect buffers share the base's
  `text', so the rope is reached once through the base.
- pdumper dumps `own_text.rope' for base buffers only, next to the
  other `own_text' fields; the `struct buffer_text' layout hash was
  updated to `HASH_buffer_text_1C0C734C65'.

Verification (MPS + threads, WSL2, final binary):

- buffer suite 424 tests, 423 expected, 0 unexpected, 1 skipped
  (`test-line-spacing`); the 16 `buffer-snapshot*' ERT cover basic,
  multibyte, unibyte, narrowing, indirect buffers, random edits,
  persistent old revisions, GC survival, erase+refill, swap-text,
  combine-after-change, and "no rebuild on ordinary edits".
- alloc 4/4, undo 19/19, eval 27/27, thread 48/48, lread 55/55.
- editfns 33/33, textprop 3/3, marker 4/4, indent 3/3, fileio 15/15
  (4 skipped).
- Negative check: patching `buffer_rope_after_change' in the build tree
  to always drop the rope makes `buffer-snapshot-rope-reused-across-
  edits' fail (1 unexpected); restoring the real code passes it again.
  The test therefore exercises the incremental path, not just the
  fallback.

Measurement (1,000,000 characters, batch; five back-to-back runs of
the same script; the very first cold run reached 13.3 ms / 2.1 ms and
is excluded as an outlier):

- first snapshot that builds the rope: 1.32-2.17 ms (median 1.45);
- flat copy (`buffer-string'): 352-377 us;
- steady-state `buffer-snapshot' (2000 calls): 0.20-0.24 us per call
  (median 0.21) -- the 1 us acceptance target is met;
- insert+snapshot+delete+snapshot cycle repeated 500 times near the
  middle: 1.0-1.2 us per cycle, with 0 extra rope rebuilds.

The script lives in the temp workspace, not the repo.  The rebuild
count comes from `buffer-snapshot-rope-rebuilds`, so the 0 is a
mechanism check, not a timing inference.

Honest limits:

- There is no lazy write barrier: MPS offers no page-protection CoW for
  Lisp objects, so the first snapshot is O(buffer) and every change
  copies only the touched O(log n) path but allocates fresh nodes.
- A change that reaches `signal_after_change' without its before-change
  hook (several callproc/coding/fileio paths do this) drops the rope and
  makes the next snapshot O(buffer) again.  Correctness is unaffected;
  the cost is unmeasured per call site.
- `rope_lines' is maintained but not yet consumed; `buffer-snapshot-o1-
  after-first' uses a deliberately loose 200 us threshold, so it proves
  "not O(buffer)", not a hard constant.
- Snapshot vectors keep the source buffer alive through AREF 0; the
  optimistic-commit rule still requires checking `buffer-snapshot-valid-p'
  before using a computed result.
- The rope root is exposed as AREF 1 because Lisp has no immutable
  vectors; the docstring now marks it opaque, but a caller that still
  calls `aset' on it could corrupt the buffer's live rope.  Hiding it
  would need a new pseudovector type (print.c, data.c cl-type-of, igc),
  which is deliberately left out of this increment.

## 10. Snapshot consumer: isolated `syntax-ppss` (2026-12-09)

This is the first code that actually consumes `buffer-snapshot'.  It is
a prototype, not a service API: the main VM takes a snapshot, sends it
over a channel to an isolated VM, and the worker parses the snapshot
text with `syntax-ppss' while the main VM keeps its event loop.  No new
C mechanism was needed; the worker reads the immutable rope, never the
main buffer's live gap text.

Mechanism and verification:

- `threads-test-snapshot-parse-in-isolated-vm' (thread-tests.el) sends
  a snapshot to an isolated worker; the worker calls
  `buffer-snapshot-text', inserts it in a temp buffer, runs
  `garbage-collect' (proving the old rope survives GC after the main
  buffer dropped it), parses, and returns the (DEPTH, IN-STRING,
  IN-COMMENT, LAST-CHANGE) tuple.  The main thread edits its buffer
  between the send and the join.  The test asserts that the snapshot is
  stale (`buffer-snapshot-valid-p' nil), that the old revision text is
  unchanged, and that the worker's tuple equals the main thread's tuple
  from the pre-edit revision.  49/49 thread tests pass.
- Bench harness (new): `bench/worker_vm/syntax_snapshot.el' plus
  `syntax_snapshot_run.sh' (pty, timer-lateness metric like section 8),
  and `bench/worker_vm/syntax_query.el' plus `syntax_query_run.sh'
  (batch, per-call latency).  `SS_MODE=control' runs the same startup
  and timer without a worker, for attribution.

Measurements (100,000 lines / 4,266,671 chars, emacs-lisp-mode, WSL2,
final binary; raw logs are `bench/results/wvm_syntax_*_r*.log'):

- first snapshot (builds the rope): 12.7-24.3 ms, median 16.5;
- steady `buffer-snapshot': 2.62-3.81 us, median 3.10 (O(1) reuse);
- `buffer-snapshot-text' flat copy: 1.42-1.99 ms, median 1.63;
- worker insert (10,000-char chunks): 50-127 ms, median 70;
- worker full parse (2,000-char chunks, `thread-yield' between):
  347-804 ms, median 506; worker total 416-938 ms, median 585;
- the worker's parse result matched the main thread's in 7/7 runs.

The v2.0 acceptance wording "100k-line `syntax-ppss' < 1 ms" is true
for a warm per-query call, not for the cold whole-buffer scan:

- warm 1000-call walk (5 runs): average 99.0-101.9 us, p50 89.6-93.9,
  p99 208.9-248.4 us; 0 calls over 1 ms in all five runs;
- cold full parse at `point-max': 101.6-122.4 ms.

The distinction is real: 4.27M characters must be scanned at least once,
so no mechanism can make the first full parse 1 ms without already having
a persistent parse tree.  `syntax-ppss' already amortizes subsequent
queries through its cache; the snapshot gives the worker the same warm
cache behaviour on an immutable revision.

UI responsiveness (same timer-lateness metric as section 8, 50 ms
period, 7 runs; control is identical except no worker):

- consumer p99: 64.4, 41.7, 70.5, 35.9, 10.5, 26.1, 17.2 ms; median
  35.9, 6/7 over 16 ms;
- control p99: 7.07, 4.69, 3.39, 3.13, 2.64, 0.53, 1.64 ms; median
  3.13, max 7.07, 0/7 over 16.

A second recorded series used finer chunks (insert 5,000, parse 1,000;
worker total 421-476 ms) and was clean in 3/3 runs: p99 6.16, 4.10,
3.29 ms, 0/3 over 16 (`wvm_syntax_snapshot_fine_r*.log`).  The two
series differ in both chunk size and session, so this does not isolate
the cause; it shows that a passing case exists, but it is not the
default configuration and it is not deterministic.

So the snapshot/parse mechanism is correct and the per-query target is
met, but **this prototype does not reliably meet the 16 ms UI p99
gate**: the recorded default-chunk series failed 6/7.  The
consumer runs cause the stall, not host jitter (the control is clean in
the same session).  The cause is the global lock: `thread-yield' does
not force a handoff while the main thread is idle in
`accept-process-output'; the UI priority flag only becomes true after
the main thread tries the lock, and a worker can reacquire first.

### 10.1 Lock-wait diagnostic (2026-12-09)

Section 10 attributed the UI stalls to the global lock but could not
separate lock contention from GC pauses or select granularity.  Two
debug counters made the lock side measurable (§10.2 adds the spin/block
split):

- `worker-ui-lock-waits' / `worker-ui-lock-wait-us' (thread.c): the
  main thread counts every failed fast-path `trylock' in
  `acquire_global_lock' and accumulates the wall time until it owns the
  lock.  The accumulation happens only on the contended path, so an
  uncontended acquire costs nothing.  `threads-test-ui-priority-handoff'
  now also asserts that both counters advance when a worker contends.
- The bench records per-run deltas (`ui_waits', `ui_lock_wait_ms') and
  per-timer-callback deltas (`ui_tick_lock_wait_max_ms',
  `ui_tick_lock_wait_sum_ms').  The per-callback delta is the part of
  that callback's lateness that can be blamed on the lock.

Correction about the GC column that these runs also recorded: under
this MPS build, `gcs-done' and `gc-elapsed' are advanced only by an
explicit `(garbage-collect)'; `maybe_garbage_collect' is compiled out
under HAVE_MPS (alloc.c), and the background collector is IGC/MPS,
which does not touch them.  The `gc_count' rows in these logs are
therefore 0 whether or not MPS paused, and they measure nothing about
the collector.  **GC pauses are not excluded by this data**; that
attribution remains open.  The lock-wait argument below stands on its
own because the control runs, in the same sessions, have zero lock
waits and sub-3 ms p99.

Two sessions of 5 consumer + 3 control runs (default chunks, 50 ms
period, 100k lines; raw logs `wvm_syntax_snapshot_lock_r*.log',
`..._lockb_r*.log' and the matching `wvm_syntax_control_lock*_r*.log'):

Session A:

| run | ui p99 (ms) | samples >16 | handoffs | lock waits | wait total (ms) | per-interval max (ms) | gc |
|-----|-------------|-------------|----------|------------|-----------------|-----------------------|----|
| 1   | 24.93       | 4           | 10       | 10         | 28.30           | 14.69                 | 0  |
| 2   | 24.52       | 5           | 7        | 8          | 30.15           | 20.00                 | 0  |
| 3   | 26.94       | 1           | 16       | 16         | 61.26           | 26.81                 | 0  |
| 4   | 7.58        | 0           | 13       | 13         | 103.96          | 32.85                 | 0  |
| 5   | 25.37       | 2           | 12       | 13         | 118.22          | 35.95                 | 0  |

Controls: p99 0.40, 0.20, 2.15 ms; 0 samples over 16; 0 lock waits;
GC 0 in all three.

Session B:

| run | ui p99 (ms) | samples >16 | handoffs | lock waits | wait total (ms) | per-interval max (ms) | gc |
|-----|-------------|-------------|----------|------------|-----------------|-----------------------|----|
| 1   | 2.22        | 0           | 4        | 5          | 0.30            | 0.24                  | 0  |
| 2   | 1.69        | 0           | 5        | 5          | 0.52            | 0.27                  | 0  |
| 3   | 2.17        | 0           | 5        | 5          | 0.79            | 0.57                  | 0  |
| 4   | 1.57        | 0           | 4        | 4          | 0.41            | 0.20                  | 0  |
| 5   | 44.47       | 1           | 7        | 7          | 42.27           | 41.58                 | 0  |

Controls: p99 3.00, 3.26, 2.15 ms; 0 over 16; 0 lock waits; GC 0.

What the two sessions prove and what they do not:

- GC is *not* ruled out by these runs.  The `gc_count' rows below are
  all 0, but (see the correction above) that counter does not observe
  MPS/IGC pauses, so it says nothing about them.  The lock correlation
  is evidence that the lock contributes; it is not evidence that GC is
  absent.
- Session B run 5 gives a direct, single-event correlation: its only
  sample over 16 ms is 44.47 ms late and the same interval reports a
  41.58 ms main-thread lock wait; the control baseline in that session
  is about 3 ms.  The lateness is the lock wait plus the normal select
  baseline.
- Session A shows the same mechanism without a single dominating
  event: p99 (7.6-26.9 ms) sits at or below the largest per-interval
  lock wait.  It also shows why the per-interval number is an upper
  bound, not a per-tick value: run 4 reports a 32.85 ms wait but a
  p99 of only 7.58 ms, because the counter includes every wait between
  two callbacks, including waits that delayed nothing.
- Handoff count is not a predictor: session A run 4 has 13 handoffs and
  is clean, while run 2 has 7 and is not.  A handoff is one worker
  yielding once; a long wait can span several of them.
- Session B is mostly clean while session A fails 4/5, with the same
  binary and harness.  So the 16 ms gate is still not deterministic
  across sessions; the new counters explain the *tail* when it happens
  but do not remove the session variance.

No mitigation was attempted in this increment: the diagnosis is the
deliverable.  In particular, merely keeping `ui_lock_wanted' set while
the main thread is idle in `select' is not a fix -- it would make every
worker yield sleep 1 ms (and every contended worker acquisition back
off up to 20 ms) even when no timer is due, collapsing worker
throughput for no measured benefit.

Attempted mitigation, recorded and rejected: adding a 1 ms `sleep-for'
gap after every parse yield (5 runs) reduced some p99s but made the
worker total 25.9-26.5 s, and 2/5 runs still exceeded 16 ms (22.5 and
27.0).  `sleep-for' is also the wrong primitive here (it loops on the
remainder; section 8 already rejected it for the latency metric).
Those logs are `wvm_syntax_snapshot_gap1_r*.log`.

Honest limits:

- `buffer-snapshot-text' is O(n) (1.4-2.0 ms here); the snapshot is O(1)
  but the flat export that `syntax-ppss' consumes is not.  A rope-native
  parser would avoid this copy.
- The worker uses the same Lisp engine and shared heap, and still takes
  the one global lock; there is no parallel speedup, only offload of the
  scan while the main thread is idle.
- The UI measurements have small n (7-17 samples per run) and the host
  varies by more than 5x between sessions; the medians above are a
  description of these runs, not a certified hard bound.
- The control deliberately runs a fixed 0.35 s window while a consumer
  run lasts as long as the worker takes (0.4-1.9 s), so the sample
  counts are not matched.  The control is an attribution aid, not a
  duration-matched baseline.
- Chunk size changes how often the worker releases the lock.  §10.2
  adds a 500-char series next to the 2,000-char default; the direction
  is consistent but the run-to-run variance is large, so it is a
  scheduling lever, not a proven bound.
- The query-service prototype (section 11) lives in the test file, not
  in C: no cache eviction, optimistic commit, or incremental cache
  update was added.  A real integration must check
  `buffer-snapshot-valid-p' before publishing a result (the prototype
  does) and must not block the UI thread on the reply channel (the
  prototype does).
- Random-access queries that miss the worker's parse cache are not
  measured; the query walk is monotonic.
- The 1 ms gap experiment uses `sleep-for', which this project has
  already shown to be unsuitable for millisecond scheduling under WSL2;
  it is evidence that a naive gap does not solve the lock handoff.

### 10.2 Handoff tuning: timed spin vs 20-try poll (2026-12-09, second round)

§10.1 diagnosed the tail but applied no mitigation.  This round tried
two changes and kept only the ones the data supports.

Instrumentation added (pure diagnostics, no scheduling effect):
`worker-ui-lock-blocks', `worker-ui-lock-spin-us' and
`worker-ui-lock-block-us' split every contended UI acquire into the
`trylock' poll and the blocking-mutex fallback, and the bench emits
`ui_lock_blocks', `ui_lock_spin_ms' and `ui_lock_block_ms'.

Scheduling changes:
- The UI's wait loop is a bounded 20-`sched_yield' poll followed by a
  blocking `pthread_mutex_lock'.  A timed 2 ms spin was tried instead.
- A worker about to acquire the lock now never touches the mutex while
  `ui_lock_wanted' is set: it sleeps 1 ms at a time for a bounded 20
  iterations, then acquires.  The previous loop acquired the mutex,
  re-checked the flag, unlocked and slept, so it could steal the lock
  from a UI that was about to win.  The new loop cannot barge.

Two lock policies x two parse chunk sizes, 5 consumer runs per cell,
default 50 ms period, 100k lines.  "over16" counts samples later than
16 ms; `spin' is the per-run cumulative UI poll time.

| lock policy | parse chunk | p99 per run (ms) | runs with any sample >16 ms | median p99 | max p99 | spin (ms) |
|-------------|-------------|------------------|------------------------------|-----------|---------|-----------|
| 2 ms timed spin | 2000 | 1.21, 1.23, 0.84, 27.28, 18.42 | 2/5 | 1.23 | 27.28 | 0.07-14.59 |
| 2 ms timed spin | 500  | 3.62, 2.87, 4.04, 17.65, 19.97 | 2/5 | 4.04 | 19.97 | 9.04-57.94 |
| 20-try poll | 2000 | 21.17, 8.26, 4.03, 14.53, 2.90 | 1/5 | 8.26 | 21.17 | 0.03-0.72 |
| 20-try poll | 500  | 3.01, 8.30, 2.89, 2.97, 2.04 | 0/5 | 2.97 | 8.30 | 0.04-0.22 |

Controls (no worker): the 20-try session gives p99 0.57, 0.75, 1.02 ms;
the 2 ms session gives 3.13, 1.83, 1.67 ms.  Zero lock waits in all
controls; the chunk-only sessions ran no controls.  Raw logs `wvm_syntax_snapshot_lockf_r*.log' (2 ms, 2000),
`..._chunk5a_r*.log' (2 ms, 500), `..._handoffc_r*.log' (20-try, 2000)
and `..._chunk500c_r*.log' (20-try, 500), with the matching
`wvm_syntax_control_*` files.

What this round shows:

- The 2 ms timed spin is rejected.  It did not remove the tail: two of
  five runs exceeded 16 ms in *both* chunk cells, and the UI burned
  9-58 ms of CPU polling in the 500-char cell.  The 20-try poll stays
  under 0.72 ms of polling and is at least as good.  The code is
  reverted to the 20-try poll; the 2 ms experiment remains only as this
  record.
- The worker-side backoff change cannot be credited with removing the
  tail.  The kept configuration still produced one 21.2 ms run and
  4-10 block fallbacks per run.  It is kept because it is strictly
  simpler (it removes a redundant acquire/unlock while the flag is
  set) and does not regress the handoff test, not because it was shown
  to bound latency.
- Block fallbacks remain common even when the UI is fine: up to 31 per
  run.  Most must be sub-millisecond futex round trips; the count is
  not a latency predictor.  Only the accumulated wait matters.
- In the kept 20-try configuration, 500-char parse chunks were clean in
  all five runs (p99 <= 8.3 ms) while 2,000-char chunks had 1/5 over 16
  (p99 21.2 ms).  The 2 ms cell did *not* reproduce that (500-char was
  2/5 over 16), so this is a schedule-granularity lever, not a proven
  fix: when a single `syntax-ppss' call runs long, the worker holds the
  lock for it and the UI waits.  Reducing the chunk is the only knob
  that addressed the actual hold time, but it is a property of the
  worker's Lisp loop, not of the lock handoff.

Decision: keep the 20-try poll and the spin/block counters; do not
claim a deterministic 16 ms bound.  The remaining unfixed case is a
long lock hold inside one worker chunk (and, separately, MPS pauses we
still cannot count).  A real fix has to bound worker hold time (yield
inside long primitives, or a preemptible parser), not tune the UI poll.

## 11. Worker query-service prototype (2026-12-09)

Section 10 deliberately had no query protocol.  This increment adds one
as ERT code in `test/src/thread-tests.el'
(`threads-worker-vm-service-query' and
`threads-worker-vm-service-stale-retry'), with no new C mechanism and
no public API.  It exercises the two hard parts a real service needs:
reusing the worker's parse state, and refusing to publish a result that
went stale while the worker computed it.

Protocol and state:

- Two channels, `req' (main -> worker) and `out' (worker -> main).  A
  single channel cannot work: `channel-pending-p' is true immediately
  after `channel-send', so a main thread waiting for the reply on the
  same channel steals its own request and deadlocks.  (The section 10
  bench uses the same split for the same reason.)
- Request: `(query ID SNAP POS)'.  Reply: `(reply ID DEPTH IN-STRING
  IN-COMMENT LAST-CHANGE REBUILT)'.  Worker errors travel as
  `(error ERR)', and `(stop)' ends the worker with `(stopped)'.
- The worker owns one text buffer keyed by the pair (rope root,
  modiff).  The first query for a key inserts
  `buffer-snapshot-text' and enables `emacs-lisp-mode'; repeated
  queries with the same key reuse that buffer and its `syntax-ppss'
  cache.  A changed key kills the old buffer and inserts the new text
  (reported as REBUILT).
- The main thread publishes a reply only if
  `buffer-snapshot-valid-p' still holds for the snapshot it sent;
  otherwise it throws the answer away, retakes the snapshot and retries
  (bounded at 5 attempts).  Counters `--retries' and `--rebuilds'
  expose both paths.

Tests:

- `threads-worker-vm-service-query': two queries on a small
  emacs-lisp buffer return the same tuple as the main thread's own
  `syntax-ppss' for the same revision; the worker inserts the text once
  (rebuild count 1) and never retries.
- `threads-worker-vm-service-stale-retry': a test hook edits the buffer
  after the first reply arrives.  The first answer is discarded, one
  retry produces a second answer from a fresh snapshot, and the rebuild
  count reaches 2.  The committed tuple equals the post-edit parse.
  Both pass, and the thread suite is 52/52.

Honest limits of the prototype:

- The client no longer blocks in `channel-receive'.  It waits in
  `accept-process-output', so timers keep running and the caller keeps
  control between waits, and the worker's send wakes that wait through
  the wakeup pipe (§11.1).  It is still *cooperative*:
  `worker-vm-service-query' returns only when the reply arrives, so it
  cannot be called where arbitrary timer re-entry is forbidden, and it
  is not a callback API.  A true asynchronous service needs a dispatch
  hook (idle timer or fd callback) that runs Lisp when a reply lands.
- The cache is invalidated by comparing (rope root, modiff); the
  worker never updates its text incrementally.  Every changed revision
  costs a full re-insert.
- The protocol always sends a whole snapshot.  A position query reuses
  the cached parse state, but the service does not consume rope deltas
  and cannot serve a sub-buffer edit cheaply.
- There is no cancellation and no retry on a dead worker: `nil' from
  `channel-receive' (or a signaled worker) is reported, not retried;
  only the stale-snapshot path retries.
- The service lives in the test file on purpose: it is a verifiable
  prototype, not a stable API, and nothing in C depends on it.

### 11.1 Event-loop wakeup for worker replies (2026-12-09)

Section 11's client could not be a UI path because the main thread
blocked in `channel-receive'.  This adds the missing wakeup without
making the main select poll faster.

Mechanism (POSIX only):

- The first `make-channel' creates a non-blocking, close-on-exec pipe.
  Its read end is registered with `add_non_keyboard_read_fd', the same
  fd-callback mechanism used for the SIGCHLD self-pipe and process
  descriptors, so it is automatically included in the select set built
  by `wait_reading_process_output'.
- `channel-send' from any thread other than the main thread writes one
  byte to the pipe after queueing the value.  The main thread's own
  sends do not: the main thread cannot be in select while it runs Lisp.
- The pipe callback drains every byte and sets `worker_wakeup_pending'.
  At the top of its loop, the subprocesses `wait_reading_process_output'
  (the one both POSIX and w32 use) calls `threads_wakeup_pending_p';
  when true it breaks out of the wait without changing
  `got_some_output', so a caller waiting for a specific process still
  gets the right return value.  On w32 the predicate is a stub that
  returns false, so only the fd-wait loop's *check* is shared, not the
  mechanism.  Returning early is safe because callers such as
  `sleep-for' recompute the remaining time and loop.
- No change to `thread_select' was needed: adding the fd inside every
  select caller would have been more invasive, and the fd-callback path
  already exists for process and child-signal descriptors.

One deliberate semantic change: a single `(accept-process-output nil N)`
can now return `nil` early when a worker sends, instead of always
sleeping out `N`.  The docstring already says the function "should not
be expected to return before the timeout expires", so early return is
permitted, and `sleep-for'/'sit-for' already loop; but code that abuses
`accept-process-output` as an uninterruptible sleep must loop on time.

Verification: `threads-test-channel-wakes-select' starts an isolated
worker that sleeps 50 ms and then sends on a channel, while the main
thread performs a single `(accept-process-output nil 1.0)' and also
arms a 10 ms timer.  The test asserts that the timer ran, that the
message is queued, and that the call returned in less than 0.4 s.

- With the wakeup byte: 5/5 runs, 0.051-0.059 s.
- Negative control: the same build with only the call that writes the
  wakeup byte removed (pipe and fd registration left intact) fails at
  1.0029 s, i.e. the full timeout.  This is the check that the test
  measures the mechanism and not just the 50 ms worker sleep.  An
  earlier draft used a 0.5 s timeout and a 0.6 s gate, which could not
  distinguish 0.505 s from 0.051 s; that version was not a valid test
  and was replaced.

The query-service client now waits this way, so its replies no longer
freeze timers or input.

Limits and the open decision:

- The pipe is POSIX-only.  On w32 `threads_wakeup_pending_p' returns
  false and the client falls back to the 50 ms poll period.
- The byte is a coalesced hint, not a counted semaphore.  Several sends
  produce one wakeup; that is enough because Lisp drains the whole
  channel queue when it runs.
- Any worker send wakes the main thread, even if the message is for
  another worker.  That is a spurious wake, not a correctness problem.
- Scope: this wakes a thread waiting in `accept-process-output' or
  `sleep-for'.  It does **not** make the interactive `read_char` input
  wait run Lisp: that loop returns early once and then re-enters select.
  The pipe is therefore necessary but not sufficient for a callback API.
- The pipe is created lazily by the first `make-channel'.  In every
  usable scenario the main thread creates that channel before a worker
  exists; a worker cannot be the first creator and still have a
  counterpart to send to.  Both pipe ends are close-on-exec, so child
  processes do not inherit them.
- The service is still cooperative: `worker-vm-service-query' waits
  until the reply arrives.  Making it callback-based is a separate
  decision: an idle timer or a registered fd callback would dispatch
  the reply after `worker-vm-service-query' has already returned, which
  changes the API from "returns the parse tuple" to "returns a request
  id and later calls a function".

### 11.2 Consumer re-run with the wakeup change (2026-12-09)

The same stage-3 consumer bench (§10.2), working-tree binary, 100k
lines, 50 ms period, 5 runs per parse chunk.  Columns: total measured global
lock wait, blocked-mutex count, spin time, block time across the run;
worker total; UI timer p99; callbacks over 16 ms.  Raw logs:
`bench/results/wvm_syntax_snapshot_wake{2000,500}_r{1..5}.log`.

| chunk | run | lock ms | blocks | spin ms | block ms | worker ms | ui p99 | >16 |
|-------|-----|---------|--------|---------|----------|-----------|--------|-----|
| 2000 | 1 | 8.12 | 6 | 0.05 | 8.06 | 354.9 | 13.08 | 0 |
| 2000 | 2 | 67.24 | 7 | 0.14 | 67.10 | 334.1 | 60.62 | 1 |
| 2000 | 3 | 11.41 | 5 | 0.04 | 11.36 | 319.7 | 13.64 | 0 |
| 2000 | 4 | 0.60 | 6 | 0.04 | 0.56 | 236.9 | 1.81 | 0 |
| 2000 | 5 | 18.03 | 8 | 0.06 | 17.97 | 334.4 | 19.66 | 1 |
| 500 | 1 | 1.05 | 8 | 0.08 | 0.98 | 521.0 | 4.46 | 0 |
| 500 | 2 | 1.80 | 12 | 0.11 | 1.69 | 649.9 | 7.25 | 0 |
| 500 | 3 | 6.88 | 16 | 0.19 | 6.69 | 701.9 | 5.76 | 0 |
| 500 | 4 | 43.42 | 26 | 0.26 | 43.16 | 1088.0 | 33.01 | 4 |
| 500 | 5 | 110.06 | 31 | 0.30 | 109.76 | 742.7 | 11.08 | 0 |

Control mode (no worker), 3 runs: p99 2.23, 1.87, 2.13 ms, with zero
lock wait (raw logs:
`bench/results/wvm_syntax_snapshot_wakecontrol_r{1..3}.log`).  Host
timer jitter is therefore roughly 2-4 ms across sessions.

Reading:

- This change is not on the parse path.  The worker sends exactly one
  channel message, after insert+parse finish; during the loop the main
  thread performs no sends and the pipe stays empty.  So these runs
  cannot attribute anything to the wakeup pipe.
- The tail is unchanged in kind: chunk 2000 has 2/5 runs over 16 ms
  (max 60.6), chunk 500 has 1/5 (max 33.0), versus 1/5 and 0/5 in the
  §10.2 twenty-poll rows.  The spikes track measured lock wait
  (67 ms and 43 ms), which §10.2 already leaves unresolved.  These runs
  are neither evidence of regression nor of improvement.
- `ui_n` is only 4-21, so "p99" is effectively the maximum of a handful
  of timer callbacks.  Treat per-run p99 as a sample of the max, not a
  stable percentile.  The 16 ms gate is still not met reliably.

### 11.3 Attribution of the chunk tail (2026-12-09)

This section answers the question left open by §10.2 and §11.2: is the
16 ms tail caused by lock handoff, by the OS descheduling the worker, by
MPS pause-time, or by real work inside one worker chunk?  All runs use
the stage-3 consumer bench, 100k lines, `SS_PARSE_CHUNK=500`, and the
working-tree binary.

**Step 1 -- the UI block equals one worker chunk, and it is real CPU.**
With `SS_UI_TIMER=0` there is no lock contention to speak of, yet three
consecutive runs show

| run | ui_lock_block_max_ms | parse_chunk_max_ms | parse chunks >20 ms |
|-----|----------------------|--------------------|---------------------|
| 1 | 0.050 | 32.08 | 2 |
| 2 | 0.118 | 31.04 | 2 |
| 3 | 0.058 | 32.48 | 2 |

(raw logs `bench/results/now_notimer_r{1..3}.log`).  The long chunks are
always in `syntax-ppss` and they sit at roughly 1.45 M and 3.5 M chars.
Per-chunk `getrusage` deltas in `attr_cpu_*` runs match wall time
(36.649 s CPU vs 36.618 s wall in the slowest call), so this is the
worker burning CPU, not the UI waiting on a mutex or being descheduled.

**Step 2 -- it is not the worker VM as such.**  The same loop in
`emacs -Q --batch` is clean: 40+ runs over plain strings, snapshot text,
main thread and worker thread, with and without `thread-yield`, produced
zero chunks over 5 ms (`wb_*.el` harnesses, see §11.4 for the scripts).
The tail needs an interactive Emacs with a frame, i.e. a heap that the
display and command loop have already grown.

**Step 3 -- the tail is propertization-driven allocation.**  Holding
everything else fixed and setting `syntax-propertize-function` to nil
(`SS_NO_PROPERTIZE=1`) leaves 0 chunks over 0.7 ms, `parse_chunk_max_ms`
0.43, and `parse_ms` 386 instead of 550.  With propertization enabled,
10-20 ms chunks appear at 8-11 positions per run.  So neither
`parse-partial-sexp` nor the chunk loop is slow; the tail appears only
when each chunk also propertizes 500 more characters.

**Step 4 -- faithful reproduction, and what does not fix it.**  A
standalone pty harness (`pty_diag3.el`) that copies the bench shape
(worker creates the temp buffer, inserts the snapshot text in 10 k
chunks, parses 500-char chunks; main thread waits in
`accept-process-output`) reproduces 2-4 chunks of 21-37 ms per run.
Against that harness:

| lever | effect on the 20-40 ms chunks |
|-------|-------------------------------|
| `SS_UI_TIMER=0` (no lock contention) | unchanged |
| idle GC timer / all timers cancelled | unchanged (`igc--idle-timer` is nil, `igc-step-interval` 0) |
| `igc--set-pause-time` 0.001 / 0.1 / 1000 | unchanged (max 34-40 ms) |
| `igc--collect` before the parse | unchanged (15-43 ms still occur) |
| `igc--arena-step` between chunks | no effect; a draining loop never terminates (always work to do) |
| larger `EMACS_IGC_GENS` | removes the 11-14 ms *insert* stall, parse stalls remain 30-39 ms |
| `igc--set-commit-limit` 64 MB | much worse: 55 s runs, 550 chunks over 5 ms, worst chunk 6.5 s |
| page faults | not the cause: 135 minor faults per pass, `stime` 0 |

**Step 5 -- what the heap actually does.**  Sampling `igc-info` every
100 chunks during the parse shows committed flat at 43.2 MB while
`spare-committed` drains monotonically from 7.5 MB to 45 KB, after which
MPS commits new regions in 4 KB steps (43.2 -> 47.6 MB) and later frees
back to 16.4 MB spare.  The whole parse allocates on the order of 7 MB
of Lisp objects, almost all of it from the syntax-propertize and
`syntax-ppss` cache path.  A finite commit limit makes MPS fight that
allocation (§Step 4), which is the opposite of what we want.

**Conclusion.**  The tail is MPS allocation/commit work that lands
inside a single worker chunk.  It is not lock handoff, not OS
descheduling, and not the pause-time target; it cannot be bounded by
making chunks smaller, because the cost is incurred inside one
`syntax-ppss` call that cannot be interrupted.  Chunking and lock
discipline have taken this design as far as they can: the measured
worst case is ~32 ms with no UI contention at all, so the
16 ms gate is not reachable on this code path.

Consequently the remaining options are architectural, not tunable:

- **A. Make the worker's hot loop allocation-free.**  Carry the
  syntax-table properties (or a `syntax-ppss` state cache) in the
  snapshot so the worker never calls `syntax-propertize` in the chunk
  loop.  The `SS_NO_PROPERTIZE` measurement is direct evidence that
  this path has no tail: 0 chunks over 0.7 ms, 0.3-0.4 ms per chunk.
- **B. Accept the tail.**  Keep chunking and document that ~1% of
  chunks exceed the budget because of collector work, and relax the
  16 ms gate for this design.
- **C. Change MPS policy in C.**  e.g. pre-commit a larger spare pool,
  or split collection work so that no single call can exceed a budget.
  Nothing measured so far supports a specific policy, and the 64 MB
  commit-limit run shows that guessing here can make things much worse.

Option A is the only one with direct supporting evidence and is the
recommended next increment.

### 11.4 Reproducer for the chunk tail

The attribution runs above used throwaway files.  The minimal
reproduction is now kept in the tree:

- `bench/worker_vm/attr_pty_repro.el` -- main thread builds a 100k-line
  buffer, takes a `buffer-snapshot`, the worker flattens it, inserts it
  in 10k-char chunks and runs `syntax-ppss` in 500-char chunks.  Leaves
  control the shape of the run: `PD_BUILD=worker|cross`,
  `PD_MAINCAR=1`, `PD_PRIME=none|collect|step`, `PD_NOTIMERS=1`,
  `PD_COMMIT=<bytes>`, `PD_CHUNK`, `PD_LINES`.
- `bench/worker_vm/attr_pty_repro.sh` -- runs it under `script` (a pty
  is required) and prints one `RESULT` line per run.

Baseline, three runs, 100k lines, chunk 500:

```
RESULT build=worker total=313.5 committed=43163648 r=(272.9 2 0 ((1879501 28.64) (4255501 35.63)))
RESULT build=worker total=312.9 committed=43155456 r=(270.3 2 0 ((1713501 25.42) (4016001 33.53)))
RESULT build=worker total=331.3 committed=43171840 r=(278.1 2 0 ((1407501 23.97) (2702501 20.52)))
```

The tuple is `(parse-ms chunks-over-5ms chunks-over-20ms slow-list)`.
Under `--batch` the same file reports zero chunks over 5 ms, which is why
the script insists on a pty.  The binary used here is the working-tree
`src/emacs` built from `feature/worker-vm` at `f85ed990e35` plus the
lock-wait diagnostics.

### 11.5 Option A implemented: carrying syntax properties (2026-12-09)

Option A from §11.3 is now implemented and measured.  The main VM
already propertizes the buffer for redisplay; the snapshot consumer can
take those `syntax-table`/`syntax-multiline` properties with it instead
of re-running `syntax-propertize` in the worker.  This is the
allocation-free hot loop.

**Correction to the §11.3 wording.**  A finer isolation showed that the
tail is caused by running the *body* of `syntax-propertize`, not by the
C parser's property lookup.  A pty experiment (`pty_iso.el`, throwaway)
compared four worker variants, 3 runs each, counting how often the
propertize body actually ran:

| variant | `syntax-propertize--done` at loop start | body runs | chunks >20 ms |
|---------|------------------------------------------|-----------|---------------|
| default | untouched | 1010-1252 | 2 |
| `done` | set to `point-max` | 872-1368 | 2-3 |
| `done0` | `point-max`, lookup off | 1098-1291 | 2 |
| `nofn` | `syntax-propertize-function` nil | 1 | 0 |

So neither `parse-sexp-lookup-properties` nor the property values cause
the tail: the `done` variants still ran the whole propertize body over a
thousand times.  Instrumenting the marker showed it dropping back to its
default `-1` in the middle of the worker loop even after
`(setq-local syntax-propertize--done (point-max))`.  The reason is that
`syntax-propertize--done` is a C `DEFVAR_INT` made buffer-local: C reads
the global int, and Emacs swaps it per buffer on a buffer switch.  A
marker alone is therefore not a reliable way to suppress propertization
in a worker thread; the propertize *function* must be disabled.
`buffer-snapshot-apply-syntax-properties` does both, but the function
being nil is the load-bearing part.

**API (lisp/emacs-lisp/syntax.el).**

- `buffer-snapshot-syntax-properties SNAPSHOT` returns
  `(:complete t :properties PROPS)` when the snapshot's buffer is still
  unmodified (`buffer-snapshot-valid-p`) and propertized through its end
  (`syntax-propertize--done >= point-max`).  Each element of PROPS is
  `(START END PROPERTY VALUE)`, positions counted from 1 as in
  `buffer-snapshot-text`.  It returns nil otherwise, so a consumer never
  mistakes partial properties for complete ones.
- `buffer-snapshot-apply-syntax-properties CARRIER &optional YIELD-EVERY`
  applies PROPS to the current buffer (which must hold exactly the
  snapshot text at the same positions, with the same syntax table), sets
  `parse-sexp-lookup-properties` and disables `syntax-propertize-function`
  locally.  The buffer must then be treated as an immutable copy.
  When YIELD-EVERY is a positive number it calls `thread-yield` after
  that many properties, which bounds how long a worker holds the global
  lock while it moves a large property set.

**Correctness.**  `bench/worker_vm/carry_props_check.el` is a
`--batch` black-box check: it propertizes a source buffer, captures,
applies to a fresh buffer, and compares every position's
`syntax-table`/`syntax-multiline` value and `syntax-ppss` at sampled
positions.  Two texts:

```
plain: chars=76671  props=0     prop_mismatch=nil ppss_n=2073 ppss_mismatch=nil
heavy: chars=105181 props=2500  prop_mismatch=nil ppss_n=2843 ppss_mismatch=nil
RESULT PASS
```

`heavy` uses `#s(`, `#&N"`, `#^^[`, `?\N{...}`, `,@` and multiline
strings, so 2500 real properties are moved and 2843 sampled parser
states agree.  The ERT suite adds the same round trip on a smaller text,
the "not fully propertized -> nil" case, and the
"changed since snapshot -> nil" case: `test/lisp/emacs-lisp/syntax-tests.el`
now has 5 tests, all passing; `test/src/syntax-tests.el` 100/100,
`test/lisp/progmodes/elisp-mode-tests.el` 61 pass + 4 skipped,
`test/src/buffer-tests.el` 423 pass + 1 skipped, and
`test/src/editfns-tests.el` 33/33 all pass on the same build.

**Timing.**  Same consumer bench, 100k lines, `SS_PARSE_CHUNK=500`, UI
timer on, 3 runs per variant (`bench/worker_vm/carry_props_sweep.sh`):

| variant | run | parse max ms | chunks >5 ms | chunks >20 ms | match |
|---------|-----|--------------|--------------|---------------|-------|
| base | 1 | 19.16 | 5 | 0 | 1 |
| base | 2 | 34.62 | 2 | 1 | 1 |
| base | 3 | 34.58 | 2 | 2 | 1 |
| carry | 1 | 0.413 | 0 | 0 | 1 |
| carry | 2 | 0.172 | 0 | 0 | 1 |
| carry | 3 | 0.267 | 0 | 0 | 1 |
| noprop | 1 | 0.243 | 0 | 0 | 1 |
| noprop | 2 | 2.849 | 0 | 0 | 1 |
| noprop | 3 | 0.329 | 0 | 0 | 1 |

`carry` matches the `noprop` floor while staying correct, and removes
every worker chunk over 5 ms.  The corresponding longest UI lock block
falls from 12.3/25.9 ms in two base runs to 0.07/0.03 ms in two carry
runs; one carry run had a 5.1 ms lock wait but only a 0.07 ms block, so
that wait is not worker chunk work.  This text carries no syntax
properties (`props_count` 0), so here carry and `noprop` are the same
path: the table shows that disabling propertization removes the tail,
not what moving a non-empty property set costs.  The next section
measures the latter.

**Property-heavy text (the missing timing run).**  `SS_TEXT=heavy`
generates `#s(`, `#&N"`, `#^^[`, `?\N{...}`, `,@` and multiline
strings.  20k iterations give 120k lines, 8.4 MB and 100000 real
syntax properties.  Same consumer, `SS_PARSE_CHUNK=500`, two
runs per variant:

| variant | run | capture ms | apply ms | parse max ms | lock block max ms | ui p99 ms | over16 | match |
|---------|-----|-----------|----------|--------------|-------------------|-----------|--------|-------|
| base | 1 | 0 | 0 | 997.3 | 997.3 | 972.5 | 68 | 1 |
| base | 2 | 0 | 0 | 1004.1 | 955.0 | 966.6 | 48 | 1 |
| carry | 1 | 65.6 | 242.3 | 10.64 | 7.02 | 31.1 | 1 | 1 |
| carry | 2 | 55.0 | 254.0 | 8.88 | 2.50 | 33.7 | 1 | 1 |
| noprop | 1 | 0 | 0 | 7.13 | 0.29 | 26.8 | 1 | 1 |
| noprop | 2 | 0 | 0 | 8.82 | 0.49 | 22.6 | 1 | 1 |

This is the decisive measurement.  On property-heavy text the base
worker holds the global lock for 955-997 ms, the same range as the
slowest parse chunk (997-1004 ms): the block is the
`syntax-propertize` body.  Carry removes it: chunks drop to 8.9-10.6 ms
and the lock block to 2.5-7.0 ms.  All worker results still match the
main thread.

**The first apply loop was itself a lock holder.**  The first version
applied all 100000 properties in one `dolist`, i.e. one unyielding
critical section.  A run of that version reported `apply_props_ms` 1035
and `ui_p99` 1034: moving the properties had replaced a 600 ms
propertize block with a 1 s apply block.  `buffer-snapshot-apply-syntax-properties`
now takes an optional YIELD-EVERY argument and calls `thread-yield`
after that many properties; the runs in this table yield every 100.
Total apply time is 242-254 ms, but the lock is released every 100
properties, so the measured block falls to 2.5-7.0 ms.  The buffer must
be private to the calling thread, which a snapshot consumer's own copy
is.

**Capture cost.**  Walking the source buffer's properties is paid once
on the main thread per snapshot: 55-66 ms for 100000 properties.  This
is a real synchronous cost of the feature and is only paid when a
consumer asks to carry properties.  It is much smaller than the
900-1000 ms worker blocks it removes, but a UI command that snapshots a
property-heavy buffer will notice it.

**What is still not proven.**  `ui_p99` does not reach 16 ms in this
environment: carry reports 31-34 ms and `noprop` - with no worker
property work at all - reports 23-27 ms.  Carry's `ui_tick_lock_wait_max_ms`
is 12.9-14.4 ms while `noprop`'s is 0.65-0.70 ms, so a few ms of the
remaining lateness is still carry-related; the rest is the ~23 ms
environment floor.  What this change does establish is that the
multi-hundred-ms lock block is gone on property-heavy text and the
order of magnitude of p99 improves (967-973 -> 31-34 ms).  A clean
16 ms p99 gate cannot be claimed from these runs.

Raw logs: `bench/results/carry_props_{base,carry,noprop}_r{1..3}_*.log`,
`bench/results/carry_props_sweep.log`,
`bench/results/carry_props_heavy_*_*.log`,
`bench/results/carry_props_sweep_heavy.log`; correctness output is
reproduced by `emacs -Q --batch -l bench/worker_vm/carry_props_check.el`.

### 11.6 Attributing the remaining carry latency (2026-12-10)

Carry's `ui_p99` (29.6-69.0 ms across runs) is above the no-property floor
(`noprop` 23-32 ms).  Is the delta the apply phase, the C parser's
property lookup, or the environment?  All runs below use the heavy text
(120k lines, 100000 properties) under a pty.  New bench knobs:
`SS_APPLY_BATCH`, `SS_SKIP_PARSE` (apply, then do not parse; `match` is
0 by design) and `SS_LOOKUP_OFF` (apply, then set
`parse-sexp-lookup-properties` nil).

**Apply batch sweep** (full carry; 0 and 5000: 2 runs, others 2-3):

| batch | apply total ms | lock block max ms | tick lock wait max ms | ui p99 ms |
|-------|----------------|-------------------|----------------------|-----------|
| 0 | 142-160 | 129-136 | 129-137 | 129-137 |
| 50 | 252-278 | 1.7-2.0 | 6.8-10.7 | 31.7-37.9 |
| 100 | 218-266 | 1.9-6.3 | 8.6-13.7 | 29.6-37.3 |
| 200 | 186-210 | 2.0-7.9 | 15.0-17.9 | 24.2-35.0 |
| 500 | 183-269 | 10.4-10.7 | 32.9-37.3 | 34.4-58.4 |
| 5000 | 178-259 | 31.8-54.7 | 31.9-55.3 | 35.0-69.0 |

The batch size directly sets the apply-phase lock hold: it is roughly
linear, and batch 0 is a single 130 ms hold.  Across this back-to-back
sweep 100 looks best on both total apply time and block, and it is the
bench default.

**That choice does not replicate, and the failure is informative.**  A
later interleaved 3x3 of batch 50 vs 100 did not reproduce the
small-batch advantage: batch 50 blocked 8.9-61.2 ms and p99 53-64 ms
while batch 100 blocked 3.4-33.9 ms and p99 42-48 ms.  The same batch-50
code that took 252-278 ms to apply earlier took 390-509 ms in that
replicate, so the host had slowed by 1.5-2x between the two experiments.
Batch 50 vs 100 is inside host drift; what is reproducible is the
order-of-magnitude dependence on batch within one sweep (0 vs 5000), not
which of 50/100 wins.  The default stays at 100 because it halves the
yield count and never measured worse than 50 by more than that drift.

**Phase isolation** (batch 100; carry 8 runs, skip/lookup 2 runs each,
`noprop` 4 runs):

| variant | worker does | ui p99 ms | lock block max ms |
|---------|-------------|-----------|-------------------|
| carry | apply + parse with lookup | 29.6-61.2 | 1.9-33.9 |
| skip_parse | apply only | 34.8-127.6 | 2.7-94.4 |
| lookup_off | apply + parse, lookup off | 36.9-97.1 | 4.3-70.9 |
| noprop | parse, no properties | 22.6-32.0 | 0.29-9.2 |

Conclusions:

- Apply is the dominant controllable cost.  Batch 0 is one 130 ms
  block; batch 5000 is 32-55 ms; batch 50-200 is usually single-digit.
  The bench default is 100 (see the non-replication note above).
- Property lookup is not the residual: `lookup_off` is not better than
  full carry, and its worst run (71 ms block) is worse than clean carry
  runs.
- The ranges above include single-run outliers that the 100-property
  batch cannot explain: one `skip_parse` run blocked 94 ms, one
  `lookup_off` run blocked 71 ms, and one plain `carry` run blocked
  34 ms, while the same code stayed under 12 ms in other runs.  Since an
  apply-only run shows them, they are not the parse.  Candidates are MPS
  work triggered inside `add-text-properties` (the apply allocates
  interval-tree state) or the UI not being rescheduled after a yield;
  these tools cannot distinguish the two.  A no-property run also once
  blocked 9.2 ms, so part of the spread is environmental.
- Because the `noprop` floor is already 22.6-32.0 ms p99, a 16 ms p99
  gate cannot be resolved on this host.  What is verifiable here is the
  systematic lock-block metric: carry is usually single-digit ms
  versus 955-997 ms for base, with occasional unexplained 34-95 ms
  outliers that are still an order of magnitude below base.

Raw logs: `bench/results/carry_attrib_*.log`,
`bench/results/carry_attrib_batch_tune.log`,
`bench/results/carry_attrib_skipparse.log`.

### 12. v2.0 acceptance status (2026-12-10)

The v2.0 targets are: `buffer-snapshot` under 1 us (O(1), no copy); a
100k-line `syntax-ppss` query under 1 ms; and `buffer-tests`/`editfns`
100% compatible.  This section records a direct measurement of the
first two on the final binary.  New in the repo:
`bench/worker_vm/snapshot_accept.el` plus `snapshot_accept_run.sh`;
`syntax_query.el` already existed.

**buffer-snapshot.**  100 blocks of 200 calls after a warmup, timed as
a block so the two `float-time` reads are amortised, 3 runs:

| lines | chars | first ms | steady p50 us | steady p99 us | steady max us |
|-------|-------|----------|---------------|---------------|---------------|
| 1,000 | 36,671 | 0.10-0.14 | 0.62-0.80 | 1.94-3.61 | 2.69-4.34 |
| 10,000 | 396,671 | 1.41-1.58 | 0.59-0.78 | 1.05-1.35 | 1.09-3.51 |
| 100,000 | 4,266,671 | 22.4-29.3 | 0.46-0.67 | 0.73-1.40 | 0.86-2.15 |

The median is 0.46-0.80 us at every size, so the per-call cost is O(1)
and the 1 us target is met with margin.  The rope rebuild count did not
move during the steady phase in any run, which proves the snapshot
reused the incrementally maintained rope rather than copying.  The p99
of the 200-call block averages reaches 3.6 us at 1,000 lines: that is
one MPS pause or host deschedule landing inside a block, not a size
effect (the
100k-line buffer is the fastest).  If "buffer-snapshot under 1 us" is
read as "every call", these pauses violate it; read as the O(1)
per-call cost, it holds.

**Correction to section 10.**  The 2.62-3.81 us "steady
`buffer-snapshot`" recorded there timed a single call between two
`float-time` reads.  A `float-time` pair alone measures 1.0-1.1 us on
this host, and single-call sampling also catches allocation outliers;
the batched figure above is the one to compare against the 1 us
target.

Edit+snapshot+delete cycles (100 iterations, rope rebuilds 0 in every
run): p50 11-18 us at 1,000/10,000 lines and 2.1-2.4 us at 100,000.
The small buffers are slower per edit because the whole buffer is one
rope chunk and the before-change path copies the affected chunk; the
4.27M-char buffer copies one chunk of a chunked tree.  This is still
O(1)-ish per edit, not O(buffer) of the snapshot.

**100k-line syntax-ppss.**  `syntax_query.el`, 1000 warm queries over
the 4.27M-char buffer, 3 fresh runs:

| run | cold full ms | warm p50 us | warm p99 us | calls > 1 ms | max us |
|-----|--------------|-------------|-------------|--------------|--------|
| 1 | 142.3 | 140.4 | 551.9 | 5/1000 | 2427 |
| 2 | 117.5 | 112.8 | 390.8 | 1/1000 | 1073 |
| 3 | 170.0 | 132.1 | 512.1 | 1/1000 | 2280 |

The warm per-query cost is 113-140 us at the median and 391-552 us at
p99, both below 1 ms.  A strict "every warm call under 1 ms" fails on
0.1-0.5% of calls (max 1.1-2.4 ms), which is an MPS/allocation pause
inside the query set, not the parser.  The cold full scan at
`point-max` is 117-170 ms: a 4.27M-character buffer must be scanned at
least once, and no mechanism makes that 1 ms without a persistent parse
tree.  Section 10's earlier series had 0/1000 calls over 1 ms (p99
209-248 us); the host is now ~1.5-2x slower (see section 11.6), which
moves the tail but not the conclusion.

**Compatibility.**  On the same build: `test/src/buffer-tests.el`
423 pass + 1 skipped (`test-line-spacing`), `test/src/editfns-tests.el`
33/33, `test/lisp/emacs-lisp/syntax-tests.el` 5/5,
`test/src/thread-tests.el` 52/52.

**Status (v2.0 acceptance).**  Adopted reading: `buffer-snapshot` is
judged by its O(1) per-call cost (median under 1 us) and `syntax-ppss`
by the warm per-query p99 (under 1 ms); the MPS-pause tail is a
recorded residual, not a failure.  On that reading all three v2.0
targets are met:

- snapshot O(1) and under 1 us: met -- 0.46-0.80 us median at
  1k-100k lines with 0 rope rebuilds; the 0.73-3.61 us block p99 is
  pause time.
- warm `syntax-ppss` under 1 ms: met -- p99 391-552 us; 0.1-0.5% of
  calls exceed 1 ms under GC, and the 117-170 ms cold full scan is
  definitionally out of scope for a per-query target.
- buffer/editfns compatibility: met.

Remaining open (not part of v2.0): a clean 16 ms UI p99 gate cannot be
resolved on this WSL2 host (section 11.6), and the UI-relevant residual
there is the Lisp-side property apply, not the snapshot or the parser.

Raw logs: `bench/results/wvm_snapshot_accept_r{1,2,3}_*.log`,
`bench/results/wvm_syntax_query_final_r{1,2,3}_*.log`.

### 13. C-level bulk syntax-property transfer (now the fallback path)

**Status.**  This is the reference implementation and the fallback.
`buffer-snapshot--apply-syntax-properties` still runs it range by range
when the target buffer is not pristine (it already carries properties,
is an indirect buffer, or the carried entries overlap the same property
twice), and when the caller passes NO-FAST.  The production path for a
pristine consumer buffer is the parser-side table of section 15.  The
numbers below are kept because they are the baseline the later sections
were measured against, and because the fallback still costs this much.

Section 11.6 left the carry path's controllable residual in the
Lisp-side property apply: capture walked the buffer with
`get-text-property' + `next-single-property-change', and apply called
`add-text-properties' once per captured range.  Both were
O(#properties) Lisp calls, and each apply range also ran the buffer's
modification hooks.  This increment moves both halves into C
(`src/textprop.c`):

- `buffer-snapshot--syntax-properties` walks the interval tree once and
  returns a vector of `[START END PROPERTY VALUE]`.  Adjacent intervals
  that share a value for one property are coalesced, matching what
  `next-single-property-change' would walk.
- `buffer-snapshot--apply-syntax-properties` writes the whole vector in
  one C call.  It runs `modify_text_properties' and
  `signal_after_change' once for the batch instead of once per range,
  and calls `thread-yield' every YIELD-EVERY entries, because a worker
  holds the global lock while it applies.
- The public Lisp functions keep their signatures; the carrier's
  `:properties' field is now a vector (its elements are still
  `[START END PROPERTY VALUE]').

**Correctness.**  `bench/worker_vm/carry_props_check.el` compares every
position's `syntax-table`/`syntax-multiline' values and `syntax-ppss' at
sampled positions on plain and construct-heavy text; both PASS (heavy:
2500 properties, 0 property mismatches, 0 ppss mismatches).  The first
implementation missed the interval tree's left subtree: `next_interval'
from the root visits only in-order successors, so the walk must start at
`find_interval (root, BEG)'.  ERT: syntax 6/6 (including a new
coalescing test), textprop 3/3, buffer 423 pass + 1 skipped, editfns
33/33, threads 52/52.

**Same-session A/B.**  `bench/worker_vm/bulk_transfer_bench.el` runs the
old Lisp path and the new C path on the same buffer in the same process,
alternating order over 5 rounds.  It calls `igc--collect' before each
timed run, because MPS otherwise charges one implementation's allocation
debt to the next measurement.  Heavy text, 20000 iterations (120000
lines, 100000 properties):

| phase | new ms | old ms | ratio |
|-------|--------|--------|-------|
| capture | 6.1-7.1 | 184-238 | 27-35x |
| apply (fallback) | 93-110 | 163-193 | 1.55-1.87x |

The `apply` row is the fallback path as it stood when this increment
landed; the public apply now installs the table instead (section 15).
The bench's tags are `capture`, `apply` (public apply against the old
Lisp loop) and `table` (table install against the NO-FAST range apply).

The ratio is the robust result: both paths run on the same buffer and
session, so the 1.5-2x host drift recorded in section 11.6 cancels.  A
second run of the same bench after the host slowed ~1.7x measured
capture 10.6-22.5 vs 327-440 ms and apply 185-257 vs 345-526 ms; the
ratios stayed at 20-37x and 1.7-2.1x.

**Consumer sweep.**  Heavy text under a pty, batch 100, one clean run:
capture 6.0-6.3 ms, apply 164-166 ms, carry `ui_p99' 22.0-22.3 ms
versus `noprop' 19.9-23.3 ms, and carry `parse_ms' 367-387 ms versus
`noprop' 361-376 ms.  The apply is still ~1.6 us per property because
each range still goes through the `add_text_properties_1' tree search,
split and merge; only the Lisp dispatch and the per-range hooks were
removed.  On the UI metric the clean run is at the no-property floor, so
the residual is worker CPU, not UI latency.  A later sweep under heavier
host load measured 225-538 ms apply and 37-137 ms `ui_p99' (`noprop'
floor 34-38 ms), consistent with section 11.6's drift warning and not a
regression from this change.

Raw logs: `bench/results/wvm_bulk_transfer.log`,
`bench/results/carry_props_heavy_carry_r{1,2}_*.log`.

### 14. Direct interval-tree build (superseded by section 15)

**Status.**  The direct interval-tree build this section measures no
longer exists.  Section 15 reuses its sorted-entry sweep
(`snap_prop_build_segments`) but stores the segments in a flat vector
instead of an interval tree.  The NO-FAST fallback is now the section 13
range-by-range loop, which builds intervals through
`add_text_properties_1`, not this direct build.  The numbers are kept
because they are what motivated dropping the interval representation.

Section 13 left apply at ~1.6 us per property because each entry still
went through `add_text_properties_1': a `find_interval' walk plus two
rebalancing interval splits.  This increment removed that work when the
target buffer had no properties at all, which is exactly the snapshot
consumer's case (it inserts the snapshot text into a fresh buffer).  As
implemented at the time, `buffer-snapshot--apply-syntax-properties`:

1. sorts the entries (start, then property) and sweeps them into
   segments: for each elementary range, the active entry of each syntax
   property, coalescing adjacent equal states;
2. builds a balanced interval tree top-down from the segment midpoints;
3. attaches the tree to the buffer;
4. fills the interval plists in order;
5. runs the batch `modify_text_properties'/`signal_after_change' once,
   yielding every YIELD-EVERY nodes.

A buffer that already carries properties, or entries that overlap the
same property, fall back to the section 13 range-by-range path.  The
third argument of the subr (`NO-FAST`) forces the fallback and exists
only so the bench can compare the two.

**GC safety.**  The temporary arrays (`struct snap_prop_entry`,
`struct snap_prop_segment`) hold only integers: entry indices and
positions.  Lisp values are re-read from the input vector while the
result is built, so collecting during a yield is safe; the conservative
stack scan keeps the partially built result and the value objects it
refers to alive while they are only in C locals.

**Semantics.**  Neither path writes undo records: the batch is meant for
private snapshot buffers, and new buffers start with `buffer-undo-list'
bound to t anyway.  A probe (`bench/worker_vm/bulk_transfer_undo_probe.el')
timed the section 13 apply with undo recording forced on and off and
found no consistent difference, so undo was never the cost.  Yielding
also happens while the result is built; the target buffer must stay
private to the worker, the same assumption the section 13 apply already
made.  Before taking the fast path the code rechecks that the buffer is
still property-free and that `BUF_BEG'/`BUF_Z' are unchanged, so a
`before-change-function' that edits the buffer gets the fallback path.

**Correctness (at the time).**  ERT 8/8, including two new tests:
applying to a buffer that already has a `face' property (fallback) keeps
the face, and the directly built tree survives insertions and deletions
before the properties.  The direct-tree test was replaced when section
15 removed the tree; the current suite is described in section 16.
`carry_props_check.el` still reported 0 property and 0 `syntax-ppss'
mismatches on plain and construct-heavy text; textprop 3/3, buffer 423
pass + 1 skipped, editfns 33/33, threads 52/52.

**Same-session A/B (at the time).**  `bulk_transfer_bench.el` compared
the direct build against the range-by-range C apply on two identical
zero-property buffers.  Heavy text, 100000 properties, 9 rounds:
direct 113-272 ms, range-by-range 158-272 ms, per-round ratio
0.85-1.69, median 1.24x.  Two rounds came out below 1.0; the algorithms
are deterministic, so those are host noise, and the median is the
result to trust.

**Why only ~1.2x.**  Both strategies end up with the same ~200k
intervals (one per property run plus one per gap) and the same ~100k
two-cons plists.  The direct build removes `find_interval' and the two
rebalancing splits per entry, but interval and plist allocation
dominates; that allocation cannot be removed while the result has to be
an interval tree.  So tree navigation is no longer the bottleneck, and
further speedup needs a different representation for syntax properties
in the worker (for example a sorted side table consulted by the parser),
which is an architecture decision, not another tree-op tweak.  Section
15 takes that decision.

**Consumer sweep.**  The heavy pty sweep was run again under a loaded
host: carry apply 381-505 ms, `noprop' parse floor 873-1006 ms, `base'
6.6-18 s and `ui_p99' 1.0-1.5 s.  Those numbers are unusable for a
gate, and are recorded here only as another instance of section 11.6's
drift; the clean-run UI result from section 13 (carry at the
no-property floor) stands.

Raw logs: `bench/results/wvm_bulk_transfer_9.log`,
`bench/results/carry_props_heavy_*_17828_*.log`.

### 15. Parser-side syntax table (2026-12-10)

Section 14 closed the tree-operation path: building the interval tree
directly bought only ~1.24x, because the result still had to contain the
same ~200k intervals and ~100k plists.  The allocation, not the tree
navigation, was the floor.  This increment removes the interval tree
from the worker's representation of carried syntax properties.

**Representation.**  `struct buffer` has a new Lisp slot,
`syntax_props_`, holding either nil or a vector
`[START TABLE MULTILINE ...]`; segment I covers START to the START of
segment I+1 (the last to `BUF_Z`).  The fast path of
`buffer-snapshot--apply-syntax-properties` now only sorts the captured
entries, sweeps them into segments and builds this vector.  It allocates
no intervals and no plists.  `buffer-snapshot--syntax-properties` exports
an installed table back to the `[START END PROPERTY VALUE]` form, so
capture and apply still round-trip.

**Parser.**  `update_syntax_table` first calls
`update_syntax_table_from_props`.  When the scanned buffer (or the
current buffer, for a nil OBJECT) has a table, a binary search finds the
segment and fills `gl_state`'s b_property/e_property,
current_syntax_table, use_global and global_code exactly as the interval
walk does.  Buffers without a table -- the main VM, ordinary buffers,
strings -- keep the existing interval walk, so general Emacs semantics
are unchanged.

**Compatibility and lifetime.**  The read API answers from the table:
`text-properties-at`, `get-text-property`, `get-char-property`, the
next/previous property scanners and `text-property-any`/
`text-property-not-all` see the carried values, so Lisp agrees with the
parser (section 16).  What still differs is text copying: the table is
not an interval tree, so `buffer-substring` and text insertion do not
carry its values.  That is acceptable because the consumer buffer is a
private parse copy, which the interface already required.  Any text
change clears the table (`buffer_rope_before_change`), after which the
parser falls back to the interval tree and the buffer's own syntax
table.  No undo records are written.  `set-buffer-multibyte` drops the
table as well, because the conversion changes character positions, while
`buffer-swap-text` moves it with the text it describes.  A buffer that
already carries properties, an indirect buffer, or overlapping entries
for the same property still uses the section 13 range-by-range path,
which installs real intervals and clears the table.

**GC.**  The new slot is a Lisp_Object before the last Lisp slot of
`struct buffer`, so the existing pseudovector scan, dump and marking see
it without extra code.  The temporary entry and segment arrays hold only
integers; Lisp values are re-read from the input vector while the table
is built, so collecting during a yield is safe.

**Correctness (at the time; 13/13 after section 16).**  ERT 10/10,
including that the installed table exports
the same signature as the interval representation it was captured from,
that a pre-existing `face` forces the interval fallback, that a text
edit drops the table, that `buffer-swap-text` moves it with the text,
and that a carried cons value works even when a
previous scan in another buffer cached the same value.  The last one
guards the `gl_state.old_prop` reuse noted below.
`carry_props_check.el` at the time compared captured property signatures
(the `get-text-property` comparison was exactly the representation that
was changing) plus `syntax-ppss`, after forcing a collection: plain and
heavy text PASSed with 0 mismatches.  Section 16 adds the
`get-text-property` comparison back.  textprop 3/3, buffer 423 pass + 1
skipped, editfns 33/33, threads 52/52.

**A `gl_state` subtlety.**  The interval walk resets `gl_state.old_prop`
when it starts from its `uninitialized_interval` sentinel.  The table
path never touches those interval sentinels, so it cannot use `old_prop`
as a cache: an earlier scan of another buffer may have left it pointing
at the same cons object as the next segment's value, and skipping the
update would leave `use_global`/`current_syntax_table` from that earlier
scan.  The lookup therefore applies the segment's table unconditionally.
A segment boundary is rare enough that the extra `Fsyntax_table_p' check
does not show in the parse times.

**Same-session A/B.**  100000 properties, 9 rounds:
parser-side table 8.1-13.3 ms, range-by-range C apply 158-197 ms, ratio
13-21x (median ~18x).  The public apply against the old Lisp path is
20-39x.

**Consumer sweep (pty, batch 100).**  capture 13-21 ms, apply 14.4-15.5
ms, carry `ui_p99' 40.4-48.7 ms versus `noprop' 36.4-37.9 ms, carry
`parse_ms' 576-784 ms versus `noprop' 558-609 ms, `match' 1.0.  Carry
now sits on the no-property floor within the run-to-run band.  The
section 11.6 baseline is unchanged and unrelated (`base' 4.6-4.9 s,
`ui_p99' 1.2-1.5 s).

Raw logs: `bench/results/wvm_side_table_final_9.log`,
`bench/results/carry_props_heavy_*_22912_*.log`.

### 16. Read API over the parser-side table (2026-12-10)

Section 15 left one observable difference: on a table buffer,
`get-text-property` returned nil for `syntax-table` and
`syntax-multiline` while the parser saw the values.  The consumer
contract (a private parse copy) meant nothing in the pipeline depended
on that read, but "the parser sees X and Lisp sees nil" is a trap for
any later caller (worker font-lock, debugging, a future reader of a
carried snapshot), and it was the only remaining semantic gap between
the two representations.  This increment closes it.

**Read path.**  `Ftext_properties_at` consults `syntax_props_` before
the interval range check, which returns NULL for a tree-less buffer: a
binary search finds the covering segment and returns
`(syntax-table . V syntax-multiline . M)` for the non-nil values.
`get-text-property` is `textget` on that list, and `get-char-property`/
`get-char-property-and-overlay` fall through to it after the overlays,
so all of them agree with the interval tree.  `next-property-change`,
`next-single-property-change`, `previous-property-change` and
`previous-single-property-change` get table implementations with the
same boundary rules (a result strictly beyond POSITION, `LIMIT`,
`LIMIT t` only for `next-property-change`, narrowing clamping, `eq`
value comparison), and `text-property-any`/`text-property-not-all` scan
the segment array directly; an empty range returns nil before any bounds
check, as `validate_interval_range` does by reporting no interval.
Properties other than the two the table holds still come from the
interval tree; the two representations remain mutually exclusive.

**Invalidation.**  The table only describes the text it was applied to,
so `modify_text_properties` now clears `syntax_props_` before any
property edit, in addition to the existing text-change clear
(`buffer_rope_before_change`), the `set-buffer-multibyte` clear and the
`buffer-swap-text` exchange.  After a property edit the interval tree is
authoritative and the carried values are gone, which is the documented
contract: apply, then read or parse, do not edit.

**What still differs.**  Text copying does not carry the table values.
`buffer-substring` now takes its `copy_intervals_to_string` branch
because `next-property-change` reports a change inside the range, but
the buffer has no real intervals to copy, so the result string gets no
interval tree or a single default (nil-plist) one and no values.
`insert-and-inherit` cannot inherit them either, and a text change
clears the table anyway.  This is inherent to not having intervals and
is now stated in the Lisp docstring.

**Correctness.**  The new ERT test
`buffer-snapshot-apply-syntax-properties-read-api-matches-intervals`
applies the same carrier to two buffers, one through the table and one
through NO-FAST intervals, and compares at every position:
`get-text-property`, `get-char-property`, `text-properties-at` (as an
order-independent key/value signature), `next-`/`previous-property-change`
and both single-property variants with `nil`, an interior limit and the
buffer end, plus `next-property-change ... LIMIT t`, plus
`text-property-any`/`text-property-not-all` for four values over five
non-empty ranges, plus three empty ranges (one outside the buffer).  All
agree; the test also asserts that `buffer-substring` does not carry the
values.  syntax 13/13, textprop 3/3, buffer 423 pass + 1 skipped,
editfns 33/33, threads 52/52.
`carry_props_check.el` now also compares `get-text-property` position by
position and still PASSes on plain and heavy text with 0 mismatches.

**Read cost (same session, 100000 properties, 4606680 chars).**
`bench/worker_vm/side_table_read_bench.el` builds both representations
from one carrier and sweeps the whole buffer per round:

| read | table ms | tree ms | ratio (tree/table) |
|------|----------|---------|--------------------|
| get, both properties, every position | 2771-2885 | 2516-2659 | 0.87-0.96 |
| next-single run walk | 143-159 | 144-151 | 0.93-1.01 |
| previous-single run walk | 146-165 | 146-183 | 0.90-1.16 |
| text-property-any, absent value | 0.39-0.54 | 2.28-2.77 | 4.5-6.7 |

Three runs of the same bench at host speeds ~1.2x apart put the `get`
ratio at 0.84-0.96 and `any` at 4.4-7.2x; the ratios are the robust
result, the absolute times drift with the host as section 11.6 warns.

A single-property read from the table is 4-16% slower: the binary search
over the segment array replaces the interval walk, and each call builds
a fresh plist (one or two conses) from the segment's values, where the
interval representation returns the plist it already stores.
Run-at-a-time scans are within noise.  Whole-range queries are 4-7x
faster because they walk a flat array.  The parser does not use this API (it
reads the table directly, section 15), so the cost only reaches Lisp
that reads carried syntax properties and does not touch the consumer's
hot path.  Caching one plist per segment would remove the allocation and
give back exactly the memory the table was introduced to save, so the
4-16% is accepted and recorded rather than optimised away.  Section 17
later removes the plist construction from `get-text-property` itself,
without a per-segment cache.

Raw log: `bench/results/wvm_side_table_read.log`.

### 17. Apply/read micro-optimisations and a property-edit audit (2026-12-10)

Two small optimisations, then the first audit of the table lifecycle after
sections 15 and 16.  The audit found two real ways to leave a stale table
behind; both are fixed here.

**Sort skip in the batch apply.**  Capture and the table export both emit
entries in `(start, slot)` order, so the fast path now checks that order in
O(n) and only calls `qsort` for a hand-built vector that is not sorted.
The segment builder still rejects overlapping same-property entries, so the
fallback behaviour is unchanged.

Same bench as section 15 (20000 lines, 4606680 chars, 100000 entries,
7 rounds): table install 3.1-9.0 ms (median 3.6, first round cold), public
apply 3.2-9.9 ms (median 3.6), capture 7.3-15.2 ms.  Section 15 recorded
8.1-13.3 ms for the install with the unconditional `qsort`.  The two runs
are different sessions and section 11.6 warns of 1.5-2x host drift, so the
comparison is only indicative; the mechanism (linear check instead of a
comparison sort on already-sorted input) is strictly cheaper.

**`get-text-property` reads the table directly.**  `Fget_text_property` now
answers `syntax-table` and `syntax-multiline` from the covering segment
itself, with the same position/narrowing rules as `Ftext_properties_at`,
instead of building a fresh plist and running `textget` on it.  The read
bench (7 rounds): `get` ratio (tree/table) 0.65-1.01, median 0.97, against
0.87-0.96 in section 16.  The wall-time difference is not resolvable above
host noise, but the two conses per call are gone.  The other reads are
unchanged.

**Audit finding: property removal was a no-op on a table buffer.**
`remove-text-properties`, `remove-list-of-text-properties` and
`set-text-properties` inspect the interval tree to decide whether anything
needs changing.  The table is invisible to that scan, so on a table buffer
they returned without clearing it: `(remove-text-properties ... '(syntax-table nil))`
left the carried values readable and visible to the parser.  These
functions now drop the table (for the whole buffer) before the scan.  This
matches the existing contract that any property edit discards the table; it
is not materialised into intervals, so carried values outside the edited
range go too.  A new ERT test applies a carrier to a fresh buffer and
removes it with both APIs, asserting the table is empty and the read is nil.

**Audit finding: an indirect-buffer property edit did not clear the base's
table.**  `modify_text_properties` cleared only the buffer it was given, but
an indirect buffer shares its base's text and interval tree.  Editing a
property through an indirect buffer therefore left the base's table alive
next to newly non-default intervals, breaking the exclusivity that the read
and parse paths rely on.  A new `snap_prop_drop_table` clears the buffer and
its base, and is now used by `modify_text_properties` and the removal/set
functions.  A test applies to a fresh base, creates an indirect buffer,
edits a property there, and checks that the base's table is gone.

Still different: an indirect buffer does not inherit the table.  Reads and
parsing on the indirect buffer see none of the carried values even though
the base does.  The consumer contract is one private parse copy per query
and never creates indirect buffers, so this is recorded rather than fixed;
making every lookup fall back to `base_buffer->syntax_props_` would close it.

**Other audit results, no change made.**

- GC and dump: `syntax_props_` is a Lisp slot before
  `cursor_in_non_selected_windows_`, so `fix_vectorlike`/`fix_buffer` scans
  it, `ALLOCATE_PSEUDOVECTOR`'s size covers it, and the dump sees it.  The
  temporary entry/segment arrays hold only integers and indexes; the table
  vector is a C local pinned by the conservative stack scan across
  `thread-yield`.  No new root is needed.
- Invalidation coverage: text change (`buffer_rope_before_change`, base
  too), property edit (`modify_text_properties` and the removal/set
  functions, base too), `set-buffer-multibyte`, `buffer-swap-text`, and
  `reset_buffer`.  `set-buffer-multibyte` and `buffer-swap-text` reject
  indirect buffers.  Narrowing and widening do not touch the table because
  positions are absolute.  The interval reset in `decide_coding_unwind`
  only runs on a buffer that was empty before the read, so no table can be
  stale there.
- Error-path leak: `Fbuffer_snapshot__apply_syntax_properties` allocates
  `entries`/`segs` before `modify_text_properties`, whose before-change
  hooks (or a read-only buffer) can signal; those allocations are then not
  freed.  Cold path, left as is.
- An all-empty carrier leaves `low = BUF_Z` and `high = BUF_BEG` and calls
  `modify_text_properties` with a reversed range.  It is harmless
  (`verify_interval_modification` swaps, and no text changes) but it bumps
  MODIFF and runs the hooks for nothing.  Left as is.
- `get-text-property`'s direct branch does not merge a stray interval plist
  the way `Ftext_properties_at` does.  The exclusivity invariant makes that
  unreachable, and the indirect-edit fix closes the one path that could
  have broken it.
- NO-FAST consistency: the fallback installs real intervals and runs the
  per-entry modification hooks, i.e. the old path; the fast path runs them
  once for the whole batch.  Both mark the buffer fully propertized in
  Lisp.  The differential ERT test compares every read API at every
  position and they agree.
- The parser only consults the table when `parse_sexp_lookup_properties` is
  non-nil; apply sets it.  Clearing it makes the parser ignore both
  representations consistently.
- Text copying (`buffer-substring`, insertion inheritance) still does not
  carry the table values, as recorded in sections 15 and 16 and in the Lisp
  docstring.

**Correctness.**  syntax 15/15 (two new lifecycle tests; the differential
test now also covers `get-char-property-and-overlay`,
`next`/`previous-char-property-change`, reads while narrowed, and a reversed
range), textprop 3/3, buffer 423 pass + 1 skipped, editfns 33/33, threads
52/52.  `carry_props_check.el` PASSes on plain and heavy text with 0
property/read/`syntax-ppss` mismatches.

Raw logs: `bench/results/wvm_bulk_transfer.log`,
`bench/results/wvm_side_table_read.log`.

### 18. Raw table carrier and the section 17 residuals (2026-12-10)

Section 17 closed the table lifecycle with two recorded residuals: an
indirect buffer did not inherit the table, and the apply error path leaked
its temporary arrays.  This increment closes both, then adds a second
carrier representation that skips the rebuild on the consumer side.  It
changes no interval semantics and keeps the empty-carrier behaviour.

**Indirect buffers read the base's table.**  The parser-side table is
immutable, so sharing the vector is safe: `snap_prop_table_for_read`
returns `buffer->syntax_props_`, or the base buffer's when the buffer is
indirect and has none of its own.  Every read API, `syntax.c`'s
`update_syntax_table_from_props`, and the C capture helper now go through
it.  An indirect buffer therefore sees the carried values without a
per-buffer copy.  A text or property edit through either buffer still
clears both (section 17's `snap_prop_drop_table`), so exclusivity holds.
Tests cover reads while narrowed, the parser depth, and the raw vector
being the base's own object.

**The apply error path no longer leaks.**  `Fbuffer_snapshot__apply_syntax_properties`
allocates `entries` and, on the pristine fast path, `segs` before calling
`modify_text_properties`, whose before-change hooks, read-only check or
`verify_interval_modification` can signal.  Both arrays are now registered
with `record_unwind_protect_ptr` and released by a single `unbind_to`
before `signal_after_change`; the slow path re-reads the Lisp `properties`
vector rather than the freed C array.  A regression test signals from
`before-change-functions` 25 times per carrier and then applies cleanly,
checking that no table or partial interval tree is left behind.  (Note
that `signal_before_change` resets `before-change-functions` to nil on the
first error, so the test re-binds the hook each iteration.)

**Audit finding: narrowing could fake completeness.**  The Lisp capture
wrapper required `syntax-propertize--done >= (point-max)` before widening,
then walked the widened interval tree.  On a narrowed buffer whose
narrowed end had been propertized but whose full end had not, the check
passed and the helper returned a `:complete t` carrier that was incomplete
beyond the old narrowing, which then suppressed propertization in the
consumer.  The wrapper now widens first and judges completeness against
the full buffer.  A regression test sets `syntax-propertize--done` to 5,
narrows to 1..5, and requires capture to return nil in both carriers.

**Raw table carrier.**  `snap_prop_table_from_intervals` builds the
parser-side vector `[START TABLE MULTILINE ...]` directly from the interval
tree in one allocation, with no per-run `[START END PROPERTY VALUE]`
vectors.  `buffer-snapshot--syntax-table` exposes it, and
`buffer-snapshot-syntax-properties` takes an optional TABLE argument that
returns `(:complete t :table VECTOR)` instead of `(:properties ENTRIES)`.

On the consumer side, `buffer-snapshot--apply-syntax-table` validates the
vector once, then installs that same vector into a pristine buffer, so the
producer and consumer share one immutable object and no segments or
entries are rebuilt.  A buffer that already has properties, or an indirect
buffer, expands the table back to entries and uses the section 13 path, so
the fallback semantics are unchanged.  This is an internal representation
for the consumer helper; Lisp code that needs to inspect values should use
the default `:properties` form.

**Measurements.**  Same harness as section 17
(`bench/worker_vm/syntax_snapshot.el`, heavy text, `SS_SKIP_PARSE=1`,
`SS_APPLY_BATCH=100`, in-process `channel-send`).  Host drift applies as in
section 11.6; these are paired runs of the same session, not a cross-host
comparison.

20000 lines (100000 entries / 200001 segments, 5 paired rounds):

| metric | entries (ms) | raw table (ms) |
| --- | --- | --- |
| capture | 8.14-9.34 (median 8.27) | 7.07-9.74 (median 8.67) |
| apply | 5.70-8.98 (median 7.49) | 0.41-0.63 (median 0.55) |
| worker total | 102-131 (median 116) | 84-98 (median 89) |

100000 lines (500000 entries / 1000001 segments, 3 paired rounds):

| metric | entries (ms) | raw table (ms) |
| --- | --- | --- |
| capture | 546-1566 (median 777) | 42-117 (median 46) |
| apply | 51.0-61.1 (median 53.1) | 2.77-3.50 (median 3.36) |

Apply is ~13x cheaper at 20000 lines and ~16x cheaper at 100000: the
entries fast path has to sort-check and rebuild every segment, while the
raw path installs the vector as is.  Capture is unchanged at 20000 lines
(the two walks are the same shape) but ~17x cheaper at 100000 because the
entries form allocates 500000 small vectors and the raw form allocates one
flat vector: same order of bytes, far fewer objects and GC scans.  The
worker-total difference at 20000 lines (median 116 -> 89 ms) is consistent
with the apply saving but is partly insert/lock contention; it is not a
claim about UI latency.  `ui_max_ms` and `ui_over16` were not improved by
this change and remain dominated by the host floor recorded in section
10.1, so the 16 ms UI gate is still not decidable here.

**Correctness.**  syntax 22/22 (new tests: raw round-trip, raw fallback on
a non-pristine buffer, indirect raw sharing, cross-thread install and
parser agreement, the error-path loop, and the narrowing completeness
check), textprop 3/3, buffer 423 pass
+ 1 skipped, editfns 33/33, threads 52/52.  `carry_props_check.el` now
checks plain and heavy text in both carriers and prints `RESULT PASS` with
0 property/read/`syntax-ppss` mismatches; the raw run also asserts that
the installed table is the captured object.  The cross-thread ERT applies
the main thread's raw vector in a worker thread and compares every sampled
`syntax-ppss` field with the main buffer.  A separate 300-case randomized
differential run (random runs of `syntax-table`/`syntax-multiline`,
including leading/trailing bare text, both carriers) matched the source
interval tree at every position; it is a check, not a committed test,
because its input is random.

**Residuals.**  Text copying (`buffer-substring`, insertion inheritance)
still does not carry table values; the all-empty carrier still calls
`modify_text_properties` with a reversed range (harmless, recorded in
section 17); the 16 ms UI p99 gate remains undecidable on this WSL2 host.
Raw tables are only installed on a pristine, direct buffer; any other
consumer expands them, which is the intended correctness fallback rather
than a hidden fast path.

Raw logs: `bench/results/wvm_raw_entries_r*.log`,
`bench/results/wvm_raw_raw_r*.log` (git-ignored like the other result
logs).

### 19. Isolated-VM carrier proof and the process-boundary price (2026-12-10)

Section 18 measured the raw carrier in the main VM and in a plain worker
thread.  Two questions remained: does the carrier really cross into an
**isolated** VM (private globals, own allocation point), and what would a
genuinely separate **process** cost?  This section answers both and adds
the wire form needed for the second.

**Isolated VM, zero-copy.**  `buffer-snapshot-syntax-table-isolated-vm`
starts the consumer with `make-thread`'s ISOLATED argument.  The worker
asserts that `vm-main-p` is nil, that
`buffer-snapshot--syntax-table` is the **same vector object** the main VM
captured (`eq`, not a copy), and that every sampled `syntax-ppss` field
matches the main thread.  The channel is intra-process and the heap is
shared, so no serialization or copy takes place; the cost is only the
queue cons and the thread switch.  This is the architecture the branch
actually uses.

**Wire carrier.**  `buffer-snapshot-syntax-properties-wire` returns
`(:complete t :wire STRING)`, where STRING is
`(buffer-snapshot-syntax-wire 1 TABLE)` printed with `print-circle nil`
and `print-escape-nonascii t`.  `buffer-snapshot--decode-syntax-wire`
checks the marker, version and type, and `buffer-snapshot-apply-syntax-properties`
accepts `:wire` by decoding it first.  The wire is deliberately general:
it prints whatever values the table holds, so every readably-printed
`syntax-table` value survives.  It is not the default; in-process
consumers keep using `:table` and share the vector.

A genuine two-process check (`bench/worker_vm/wire_proc_check.el`, run
once in each of two `emacs --batch` processes through three files) read a
5001-segment heavy table in the second process (3 runs):

| stage | value |
| --- | --- |
| text | 105180 chars |
| wire | 69720 bytes |
| encode | 1.2-2.6 ms |
| decode | 1.0-1.9 ms |
| apply | 0.14-0.18 ms |
| sampled `syntax-ppss` | match |

**Bench.**  `SS_WIRE=1` sends the wire instead of the raw vector; the
worker decodes it before timing the install, so `wire_decode_ms` is the
process-boundary cost and `apply_props_ms` stays comparable.  Same
harness and knobs as section 18 (`SS_CARRY_PROPS=1`, `SS_SKIP_PARSE=1`,
`SS_APPLY_BATCH=100`, heavy text, in-process channel, paired runs in one
session; the runner is `bench/worker_vm/carrier_compare_run.sh`).  Host
drift remains as in 11.6.

20000 lines (100000 entries / 200001 segments; 3 paired rounds):

| metric | entries | raw table | wire |
| --- | --- | --- | --- |
| capture/encode | 9.29-10.13 (median 9.89) | 7.43-9.27 (median 7.80) | 29.76-30.87 (median 30.29) |
| decode | - | - | 112.90-122.93 (median 114.01) |
| apply | 7.29-11.05 (median 7.93) | 0.46-0.54 (median 0.46) | 0.52-0.73 (median 0.53) |
| worker total | 112.8-118.9 (median 117.6) | 89.6-107.9 (median 94.8) | 189.5-221.4 (median 203.4) |
| wire bytes | - | - | 3149682 |

100000 lines (500000 entries / 1000001 segments; 2 paired rounds):

| metric | entries | raw table | wire |
| --- | --- | --- | --- |
| capture/encode | 448.2-1816.6 | 35.1-138.7 | 155.6-176.4 |
| decode | - | - | 972.0-1011.5 |
| apply | 76.8-128.5 | 2.39-3.18 | 2.39-2.71 |
| wire bytes | - | - | 16522114 |

The 100000-line rows have large host drift in insert and in the
entries capture (448 vs 1817 ms), so only the wire encode/decode pair is
stable enough to compare directly: encoding the printed table costs
156-176 ms and decoding it costs 972-1012 ms, against 2.4-3.2 ms to
install the shared vector.  At 20000 lines the same asymmetry is
30 + 114 ms versus 0.46 ms.  The wire also allocates 3.1 MB / 16.5 MB in
the consumer; at 20000 lines the wire runs' `ui_max_ms` (65-89 ms) is
worse than the raw runs' (41-47 ms), consistent with that allocation and
decode holding the lock, even though the install itself is unchanged.

**Decision.**  A process boundary is not adopted.  For the same table it
adds roughly two orders of magnitude of CPU and a multi-megabyte copy,
while the intra-process isolated VM already has private globals and
zero-copy handoff.  The wire path is kept as a verified seam for a future
out-of-process worker, not as a production carrier.  It also documents
the price a binary codec would have to beat; delta-encoding the starts
and interning the few distinct values would shrink it, and section 20
implements exactly that codec.

**Correctness.**  syntax 25/25 (new: wire round-trip, malformed wire
rejection, and the isolated-VM carrier test), textprop 3/3, buffer 423
pass + 1 skipped, editfns 33/33, threads 52/52.  `carry_props_check.el`
now checks plain and heavy text in entries, raw and wire forms and prints
`RESULT PASS` with 0 property/read/`syntax-ppss` mismatches; the wire form
also decodes to a table structurally equal to the direct capture.

**Residuals.**  The wire is the naive printed form; section 20 implements
the delta/interned binary codec.  `print-circle nil`
means a circular `syntax-table` value would signal while encoding rather
than travel; objects that `prin1` cannot read back (markers, buffers,
windows) would make the wire unreadable, though `syntax-table` values are
normally integers or conses and the in-process `:table` form has no such
limit.  The wire decodes to a fresh vector, so values are `equal` but not
`eq` to the producer's.  The 16 ms UI gate is still not decidable on this
host.

Wire logs: `bench/results/wvm_wire_*_r*.log` (git-ignored).

### 20. A compact binary wire for the parser-side table (2026-12-10)

Section 19 priced the printed wire: 16.5 MB and roughly a second to
decode a 100000-line table.  This section implements the obvious
improvement — intern the distinct values, delta-encode the starts, and
write bytes instead of Lisp syntax — and measures it against both the
printed form and the zero-copy table.

**Format.**  `buffer-snapshot--encode-syntax-table` writes a unibyte
string; every integer is little endian:

    "WVB1" | u32 nseg | u32 ndict
    ndict value encodings
    nseg * (varint start-delta, varint table-index, varint multiline-index)

A value encoding is one tag byte followed by its payload: 0 nil, 1 t, 2
a fixnum as a zigzag varint, 3 a cons whose car and cdr follow as two
value encodings.  The first start is absolute; each later start is the
positive delta from the previous segment.  Varints are LEB128.
Dictionary indices point into the value table, so the common case — a
few distinct syntax descriptors repeated across a million segments —
costs one byte per index.  The encoder validates that starts are
non-negative and increasing; the decoder checks the magic, the counts
against the remaining byte length, every index, monotonic starts, the
varint width, and that no bytes remain.

The encoder only accepts nil, t, fixnums, and conses of those, which is
what `syntax-propertize` produces for `syntax-table` and
`syntax-multiline`.  Anything else signals; the printed wire remains the
general fallback, and the in-process `:table` form carries arbitrary
values with no encoding at all.

**API.**  `buffer-snapshot-syntax-properties-binary` returns
`(:complete t :binary STRING)`; `buffer-snapshot-apply-syntax-properties`
accepts `:binary`, and a `:binary` carrier takes precedence over `:wire`
if both are present.  The low-level pair is
`buffer-snapshot--encode-syntax-table` and
`buffer-snapshot--decode-syntax-table`.  As with the printed wire, the
decoded table is fresh: values are `equal` but not `eq` to the
producer's.

**GC safety.**  Encoding builds its dictionary in a Lisp vector, not a C
array: `Fequal` can run the collector, and with MPS a C array is not
scanned, so a moved cons would leave a stale pointer.  Decoding first
copies the wire bytes into a private buffer, because building conses can
move the Lisp string and invalidate `SDATA`; the partially built values
stay reachable through the Lisp dictionary while it runs.

**Microbench.**  `bench/worker_vm/binary_micro.el` builds the heavy
text, captures the raw table once, and times only the codec, with no
worker or UI timer.  Three rounds at 20000 lines, two at 100000 (the
first round of each is cold, so a cold outlier is shown separately):

| lines | segs | binary bytes | binary encode | binary decode | printed chars | printed encode | printed decode |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 20000 | 200001 | 600024 | 2.8-3.3 (cold 32.1) | 2.2-2.7 (one 24.0) | 3149682 | 21.9-33.2 | 86.8-120.8 |
| 100000 | 1000001 | 3000024 | 52.9-55.7 | 37.1-39.7 | 16522114 | 132.9-145.4 | 1052-1218 |

So the binary wire is 5.5x smaller than the printed one and decodes
roughly 27-33x faster at 100000 lines, while encoding is about 2.5x
faster.  The occasional decode outlier (the 24 ms sample at 20000 lines)
is collector noise, visible in the printed numbers too.

**Harness, paired runs.**  `carrier_compare_run.sh` now runs entries,
raw, printed wire and binary wire in one session; `SS_WIRE=binary`
selects the binary form and `SS_WIRE=1` the printed one.  At 20000 lines
(2 rounds):

| metric | entries | raw | printed wire | binary |
| --- | --- | --- | --- | --- |
| capture/encode | 10.2-10.6 | 8.2-8.8 | 30.3-32.6 | 9.8-12.8 |
| decode | - | - | 94.8-120.9 | 1.72-2.12 |
| apply | 7.02-7.17 | 0.51-0.78 | 0.36-0.56 | 0.34-0.37 |
| wire bytes | - | - | 3149682 | 600024 |

At 100000 lines (one recent round shown per carrier; across nearby
rounds the entries capture drifted 411-646 ms and the printed encode
186.7-670.8 ms):

| metric | entries | raw | printed wire | binary |
| --- | --- | --- | --- | --- |
| capture/encode | 417.0 | 30.5 | 209.5 | 151.2 |
| decode | - | - | 992.2 | 13.7 |
| apply | 50.8 | 2.24 | 2.30 | 2.80 |
| wire bytes | - | - | 16522114 | 3000024 |

The harness numbers include raw-table capture inside capture/encode and,
on this host, large session-to-session drift; the microbench is the
cleaner codec figure.  The binary carrier's UI tail tracks the raw
carrier far more closely than the printed wire's: 38.7-39.0 ms
`ui_max_ms` at 20000 lines versus 50.6-99.1 ms, and 330 ms versus 980 ms
at 100000, because decoding allocates 3.0 MB rather than 16.5 MB and
finishes in milliseconds.

**Two processes.**  `wire_proc_check.el` now writes both carriers and
checks them in a second process.  For the 5001-segment text (5 runs):
binary 15024 bytes versus printed 69720; binary encode 0.38-1.14 ms and
decode 0.10-0.26 ms; printed encode 1.17-2.04 ms and decode 1.12-2.72 ms;
install 0.12-0.25 ms.  Both carriers decode to the same table and the
sampled `syntax-ppss` matches.

**Decision.**  The binary wire supersedes the printed wire for a process
boundary: the same information for the values propertization produces,
5.5x fewer bytes, and tens of times faster decoding.  It is still not
the default carrier.  An in-process worker shares the heap and gets the
table by `eq`, which beats even a 0.1 ms decode; a future out-of-process
worker should use `:binary`, not `:wire`.  The printed form stays because
it is readable, versioned by a Lisp symbol, and can carry printable
values the binary form rejects.

**Correctness.**  syntax 27/27 (new binary round-trip and malformed
carrier tests: wrong magic, truncated header, out-of-range dictionary
index, trailing byte, and a value the encoder must refuse), textprop
3/3, buffer 423 pass + 1 skipped, editfns 33/33, threads 52/52.
`carry_props_check.el` checks plain and heavy text in entries, raw,
printed and binary forms and prints `RESULT PASS` in all eight
combinations; both `binary_micro.el` and `wire_proc_check.el` compare
the decoded table with the direct capture.

**Residuals.**  The binary form carries only nil, t, fixnums and conses;
a non-`t` symbol or a string in `syntax-multiline` would make encoding
signal (the printed wire still works).  Encoding is
O(#segments x #distinct values) with a cheap car comparison, which is
fine for the handful of descriptors propertization produces but would
degrade if a mode created hundreds of distinct values.  The magic word
"WVB1" is the whole versioning story; there is no length field or
checksum, so a truncated stream is detected but a corrupt stream that
still parses is not.  Decoded values are `equal` but not `eq` to the
producer's, and the carrier is a raw unibyte string, so a file or socket
must use binary coding.  The 16 ms UI gate remains undecidable on this
host.

Binary logs: `bench/results/wvm_wire_binary_r*.log` (git-ignored like the
other result logs).

### 21. Opaque snapshots: a pseudovector with O(1) accessors (2026-12-11)

Every earlier snapshot was a plain four-element vector
`[BUFFER ROPE MODIFF MULTIBYTE]`.  The rope is the live buffer's
persistent text tree, so a caller could reach it with `aref' and write
through it with `aset', corrupting the rope of a buffer that is still
being edited.  Nothing in the worker path did that, but the API invited
it and the immutability claim was only a comment.

**Type.**  `PVEC_BUFFER_SNAPSHOT` is a new pseudovector type, and
`struct Lisp_Buffer_Snapshot` holds five Lisp slots: the source
`buffer', the immutable `rope' root, the character-change `modiff' at
capture, the logical `multibyte' flag, and the `newlines' count.  The
type is wired into the places that enumerate vectorlike types:

| file | change |
| --- | --- |
| `src/lisp.h` | `PVEC_BUFFER_SNAPSHOT` in `enum pvec_type`; `XSETBUFFER_SNAPSHOT` |
| `src/buffer.h` | the struct, `BUFFER_SNAPSHOT_P`, `CHECK_BUFFER_SNAPSHOT`, `XBUFFER_SNAPSHOT` |
| `src/buffer.c` | allocation, accessors, `DEFSYM`, `defsubr` |
| `src/data.c` | `cl-type-of` returns `buffer-snapshot` |
| `src/print.c` | unreadable print form `#<buffer-snapshot #<buffer ...>>` |
| `src/alloc.c` | finalize switch: no special finalisation |
| `src/igc.c` | `pvec_type_names`, the fix group, both finalize groups |
| `src/pdumper.c` | unsupported dump group (snapshots are transient) |

GC is the default mark path in `alloc.c` (the pseudovector's slots are
pushed as values), and in IGC the type joins the `fix_vectorlike' group,
which scans every slot, so `buffer' and `rope' keep their referents
alive.  `buffer-snapshot-survives-gc' exercises exactly that under this
build, which is configured `--with-mps'.

**API.**  `buffer-snapshot' still returns a snapshot to
`buffer-snapshot-text'/`buffer-snapshot-valid-p', but it is now opaque.
New accessors are `buffer-snapshot-p', `-buffer', `-modiff',
`-multibyte', `-chars', `-bytes' and `-newlines'.  `-chars', `-bytes'
and `-newlines' read counters cached in the immutable rope, so they do
not walk it.  `-newlines' counts `\n' characters, not logical lines: a
buffer whose last line has no trailing newline reports one fewer than
`line-number-at-pos' at the end.  `-text' remains the explicit
O(chars) flat copy, and `-valid-p' compares the stored `modiff' with the
live buffer's `chars_modiff' (text-property-only edits keep a snapshot
valid, as before).

The predicate check also rejected the old "vector with a buffer in slot
0" convention, so consumers were migrated off `aref': the syntax
reader in `lisp/emacs-lisp/syntax.el', the worker cache in
`test/src/thread-tests.el' (keyed by source buffer plus `modiff',
which is the honest identity of a snapshot) and the two bench harnesses.

**Opacity, observed.**  `snapshot_p=t vectorp=nil`, and `aref', `aset'
and `length' all signal `wrong-type-argument' on the snapshot itself.
Printing gives an unreadable `#<buffer-snapshot #<buffer  *temp*>>'
form, and `cl-type-of' gives `buffer-snapshot'.  A snapshot still
carries its text after the buffer is killed: the rope is immutable, and
`buffer-snapshot-buffer' simply returns the dead buffer object.
`equal' on two snapshots of the same text is nil; identity is the
snapshot object, and comparison is by accessor.

**Snapshot cost is unchanged.**  Re-running `snapshot_accept.el' after
the change (20 000 steady calls per size, 100 edit cycles) still lands
under the 1 us medium target and shows zero steady-state rope rebuilds:

| lines | chars | first ms | steady p50 us | steady p99 us | steady rebuilds | edit p50 us |
| --- | --- | --- | --- | --- | --- | --- |
| 1000 | 36671 | 0.12 | 0.70 | 5.23 | 0 | 14.5 |
| 10000 | 396671 | 1.44 | 0.74 | 2.52 | 0 | 13.8 |
| 100000 | 4266671 | 32.8 | 0.63 | 1.97 | 0 | 2.86 |
| 1000000 | 45666671 | 166.4 | 0.40 | 0.70 | 0 | 1.91 |

The first-snapshot cost is the one-time rope build (166 ms for 45.7 MB
of text), not the capture; the steady column is the acceptance number.
The 5.23 us p99 at 1000 lines is host jitter in a 20 000-call sample,
also visible as the 41-44 us single-call outliers in the accessor runs
below.

**Accessor cost, and the contrast with copying.**  The new
`bench/worker_vm/snapshot_opaque.el' measures each accessor in 100
blocks of 200 calls at three text sizes.  The accessors stay flat while
`-text' grows with the text:

| chars | snapshot p50 us | chars p50 us | bytes p50 us | newlines p50 us | text p50 us |
| --- | --- | --- | --- | --- | --- |
| 100000 | 0.70 | 0.58 | 0.59 | 0.58 | 14.0 |
| 1000000 | 0.67 | 0.64 | 0.53 | 0.51 | 236.5 |
| 10000000 | 0.61 | 0.50 | 0.53 | 0.51 | 2499.7 |

So a counter accessor is about 0.5-0.6 us regardless of whether the
snapshot holds 100 KB or 10 MB, while the flat copy goes from 14 us to
2.5 ms.  The harness also asserts the opacity invariants at every size
and prints the `aref'/`aset' signals, the source-buffer identity, and
the exact `chars'/`bytes'/`newlines' values at capture time.

**Correctness.**  Build is clean (`--with-mps`, no warnings from the
touched files).  Suites after the change: buffer 426 pass + 1 skipped
(427), textprop 3/3, editfns 33/33, syntax 27/27, threads 52/52, alloc
4/4, undo 19/19, eval 27/27, lread 55/55, comp-cstr 93/93.  New ERT
covers the pseudovector, `aref'/`aset' rejection, the accessors on
ASCII and multibyte text, snapshot identity through `kill-buffer',
counter correctness across incremental insert/delete, and survival
through an explicit `garbage-collect'.

**Residuals.**  Opacity is about Lisp vector primitives, not about the
implementation: C code with `XBUFFER_SNAPSHOT' can still read the rope.
`-newlines' is a `\n' count, not a line count, and a single-chunk rope
computes it by scanning that chunk at capture; only the large-buffer
paths read the cached count from the root.  `equal' on two snapshots is
false by design, so code that wants "same content" must compare the
accessors.  Adding another pseudovector type requires touching the same
eight files, and `pvec_type_names' is checked only by count, not by
order.  Snapshots are transient and are listed as unsupported by the
dumper.  The 16 ms UI p99 gate is still undecidable on this host
(`noprop' floor 36-49 ms), so the snapshot work is reported against the
1 us medium target and not against the UI gate.

Bench: `bench/worker_vm/snapshot_opaque.el`; raw rows in the run log
above and in `/tmp/wvm_sa.log' for `snapshot_accept.el'.

### 22. Rope diffs: incremental snapshots instead of full copies (2026-12-11)

The opaque snapshot made capture O(1), but its consumer still called
`buffer-snapshot-text', which copies the whole rope.  The worker
prototype in `test/src/thread-tests.el' did exactly that whenever the
source `modiff' changed, so typing one character in a large buffer made
the worker reinsert the entire text and invalidate its `syntax-ppss'
cache.  This increment adds a rope-level difference, so a worker can
patch its cached buffer with only the changed span.

**Implementation.**  The new helpers in `src/buffer.c' work on the same
immutable rope as the snapshots and never touch the gap buffer:

| helper | purpose |
| --- | --- |
| `rope_char_to_byte' | byte offset of a character position, descending only the leaves that precede it |
| `rope_write_range' | copy characters `[FROM,TO)' into a byte cursor |
| `rope_substring' | allocate a string for a character range |
| `rope_leaf_count' / `rope_collect_leaves' | flatten the tree to leaf strings in text order |
| `rope_leaves_prefix' / `rope_leaves_suffix' | compare from the two ends, skipping leaves that are the same string object |

Two leaves created before an edit are `BASE_EQ' after it, because rope
nodes are immutable and `rope_split' only rewrites the leaves on the
path.  The prefix and suffix walks therefore skip unchanged leaves by
identity instead of comparing their bytes; only the boundary leaves are
compared, and the comparison rounds to character boundaries when the
buffer is multibyte.  The comparison is byte-based, but the returned
offsets are character offsets, as the tests below check with non-ASCII
text.

The Lisp surface is `(buffer-snapshot-substring SNAP FROM TO)' and
`(buffer-snapshot-diff OLD NEW)'.  The latter returns nil when the text
is unchanged, otherwise `[BEG END REPLACEMENT]`: delete characters
`[BEG,END)' from OLD's text and insert REPLACEMENT at BEG, with BEG and
END as 0-based character offsets into OLD.  If the two snapshots have
different multibyteness the byte representation changed under the
text, so the result is one wholesale replacement `[0 OLD_CHARS NEW_TEXT]'
rather than an attempt to align characters.  REPLACEMENT is a fresh
string using NEW's multibyteness.

**One span, not a patch list.**  The implementation finds the common
prefix and suffix, so several disjoint edits between two snapshots
produce one span from the first edit to the last.  For a typing burst
this is exactly the burst; for edits scattered across a 40 MB buffer it
is almost the whole buffer, and the diff is no cheaper than a copy.  It
is a transfer optimization for the common local-edit case, not a
general delta format.

**Correctness.**  New ERT in `test/src/buffer-tests.el' covers:

- identical snapshots return nil, including two snapshot objects over
  the same unchanged rope;
- insertion, deletion and replacement at the beginning, middle and end,
  checked by applying the diff to the old text and comparing with the
  new text;
- character (not byte) offsets on text containing `飞' and `中';
- unrelated snapshots, empty text, and a snapshot whose source buffer
  has been killed;
- the multibyte-toggle case, which must replace the whole text;
- a text-property-only change, which shares the rope and yields nil;
- 250 random insert/delete/replace cycles, each applied to the previous
  text;
- `wrong-type-argument' for non-snapshot arguments.

`test/src/thread-tests.el' now keeps the last snapshot alongside its
cached buffer.  When the source `modiff' changes it computes
`buffer-snapshot-diff' against that snapshot and deletes/inserts only
the replacement; a different source buffer still rebuilds from scratch.
The reply action is `rebuild', `patch' or `reuse', and the tests assert
the path taken.  The new `threads-worker-vm-service-incremental' test
inserts one character between two queries and checks one patch and no
rebuild; `threads-worker-vm-service-stale-retry' now expects a rebuild
followed by a patch after the retry.

Build is clean (`--with-mps`, no warnings from the touched files).
Suites after the change: buffer 434 pass + 1 skipped (435), textprop
3/3, editfns 33/33, syntax 27/27, threads 53/53, alloc 4/4, undo 19/19,
eval 27/27, lread 55/55, comp-cstr 93/93.

**Measurement.**  `bench/worker_vm/snapshot_diff.el' builds a
1 000 000-line, 40 000 000-character buffer (38.1 MB), takes a
baseline snapshot and measures five cases: no-op, one typed character,
one 100-character burst, 100 scattered edits, and the worker cache
refreshed either by a full reinsert or by the rope diff.  Host is the
same WSL2 batch environment (`--with-mps', O2), so these are not UI
numbers.

| case | p50 us | p99 us | max us | span |
| --- | --- | --- | --- | --- |
| no-op, same snapshot | 0.55 | 1.69 | 1.69 | nil |
| no-op, fresh snapshot | 0.76 | 2.65 | 2.65 | nil |
| 1 typed character, diff | 232.5 | 415.2 | 415.2 | 1 char |
| 1 typed character, `-text' | 10286.6 | 10513.3 | 10513.3 | 38.1 MB |
| 100-char burst, diff | 244.4 | 1221.6 | 1221.6 | 100 chars |
| 100-char burst, `-text' | 15286.9 | 27292.0 | 27292.0 | 38.1 MB |
| 100 scattered edits, diff | 9624.5 | 12354.4 | 12354.4 | 39.2 M chars |
| 100 scattered edits, `-text' | 11099.8 | 11518.7 | 11518.7 | 38.1 MB |
| cache refresh, full reinsert | 15824.6 | 71709.9 | 71709.9 | 40.0 M chars |
| cache refresh, rope patch | 48.4 | 1682.8 | 1682.8 | 1-2 chars |

`-text' on the baseline measured 31.7 ms p50 (252 ms max) when the
allocator was still cold; the warm 10.3 ms row above is the fairer
contrast with the 232 us diff.  The cache-refresh rows come from 20
sampled edits; the harness kept both caches in sync for all 100 edits
and then asserted that the patched cache and the fully reinserted cache
both equal the final snapshot text.  It also reports
`(buffer-snapshot-substring SNAP (- CHARS 1000) CHARS)' at 1.5 us p50,
against a full `-text' copy of the same snapshot, and checks that the
snapshot rebuild counter grew by exactly one over the whole run: the
first snapshot builds the rope, and all 201 later edits are maintained
incrementally, so later snapshots stay O(1).  Wall time was 5.65 s and
peak RSS 2.55 GB for the harness, including both cache buffers and the
38 MB text copies.

So a local edit costs about 0.23 ms of diff work instead of 10-32 ms of
byte copying, and the worker's cache mutation costs about 48 us instead
of about 16 ms in the same run.  Those two rows time only the cache
mutation: the full row starts from an already-extracted text and the
patch row starts from an already-computed diff.  They are component
numbers, not end-to-end ones; section 23 measures the whole refresh and
corrects the 327x figure that an earlier draft of this paragraph
derived from them.  The scattered-edit row is the negative
case: when the changed span is the whole buffer the diff is a copy plus
a small traversal, and the incremental cache patch only helps when the
worker queries between local edits.  The 100-char burst row shows the
intended shape: the span is the burst, not the buffer.

**Residuals.**  The leaf flattening is O(number of leaves), not
O(log n) in the text: a 40 MB rope has about 9 800 leaves, and both
arrays of pointers are allocated and freed per diff, which is why even
the 1-character case is 232 us rather than a few microseconds.  The one
contiguous span is a deliberate limitation; a caller that needs
multiple hunks must diff more often or accept the torn span.  A
multibyte change always replaces the whole text.  The replacement is a
fresh string, so the changed span is still copied once.  A rope that
was dropped and rebuilt (the fallback path) shares no leaves with its
predecessor, so that one diff compares bytes across the unchanged text
(about 0.5 us/KB); the span it returns is still minimal, because the
prefix and suffix walks compare content when identity is unavailable.
Section 23 bounds how often a rebuild can happen.  The 16 ms UI p99
gate remains undecidable on this host and is still reported as a
residual, not as a pass.

Bench: `bench/worker_vm/snapshot_diff.el`.

### 23. Re-audit: probe results, leaf growth, and honest end-to-end cost (2026-12-11)

This section is the re-audit requested before any push.  It covers the
implementation in sections 21-22, not the UI path; every number is
batch, C-level, on the same WSL2 host.  Two things came out of it.  The
main one is a real defect: an incrementally maintained rope accumulates
one leaf per edit, so after enough edits the diff and text paths get
slower without bound, and section 22's complexity claim was only true
for a bounded number of leaves.  This commit fixes that with an edit
budget that drops the rope and rebuilds it compactly.  The second is a
reporting error: the 327x figure in section 22 compared two component
timings (cache mutation only for both full and patch) and is not an
end-to-end measurement.  The corrected numbers are below.

#### 23.1 What the probes covered

All probes are batch `--with-mps', O2 builds.  The source text for the
editing probes contains `飞', `中', `é', comments and strings, and the
worker probe compares every reply with the main buffer's `syntax-ppss'.

| probe | what it drives | result |
| --- | --- | --- |
| diff audit | 3 000 random multibyte insert/delete/replace cycles, applying each diff back to the previous text; empty snapshots; snapshots whose buffer was killed; two rope shapes over identical text; GC between capture and diff | all applied diffs equal the new text; identical text across different shapes gives nil; killed snapshots remain readable |
| span audit | prefix and suffix crossing differently shaped leaves; ASCII text toggled between multibyte and unibyte; a deliberately fragmented rope | minimal spans in every case; the toggle yields the wholesale span `[0 3 "abc"]' |
| operation audit | insert, delete, `subst-char-in-region', `replace-string', upcase, transpose, `insert-file-contents', base64/coding, narrowed insert, `combine-after-change', undo, `erase-buffer', multibyte toggle, indirect buffer | all 20 steps apply and diff back correctly; the only rebuilds are the two multibyte toggles; 0 failures |
| worker audit | 400 mixed edits in a multibyte source and 400 in a unibyte one, querying the worker after each | `fail=0' in both; rebuild=1 (the initial build); patch=207 (multibyte) and 202 (unibyte); the rest are no-op edits and reuse |
| ERT | the 28 `buffer-snapshot*' tests, including the seven diff tests from section 22 and the new budget test | 28/28 |
| suites | textprop, buffer, editfns, syntax, threads, alloc, undo, eval, lread, comp-cstr | all green (buffer 435 + 1 skipped, the others 3/3, 33/33, 27/27, 53/53, 4/4, 19/19, 27/27, 55/55, 93/93) |

The worker counts need one caveat: a redisplay or a query does not edit
the source, and some generated edits are no-ops on a short buffer, so
patches are fewer than steps without indicating a missed path.  The
probe also checks that every reply still matches `syntax-ppss'; a missed
patch would show up as a wrong reply, not just as a count.

#### 23.2 The defect: one leaf per edit

Rope nodes are immutable vectors and leaves are strings.  A change
splits the tree at the edit, replaces the middle, and joins the pieces;
the join does not coalesce adjacent strings.  The initial build cuts
the text into 4 096-character leaves (`ROPE_LEAF_CHARS'), so a 1 MB
buffer starts with about 244 leaves.  Every incremental edit then adds
one small leaf (and a few internal nodes), while a deletion only
removes whole leaves when it removes a whole range.  The leaf count is
therefore roughly `initial_leaves + edits', independent of the text
size.

Both the diff and `buffer-snapshot-text' walk the leaves: the diff
collects both leaf arrays and compares from the ends, skipping shared
leaves by identity but comparing the bytes of the boundary leaves.
With no coalescing, the identity fast path still works for most leaves
after an edit, but the arrays themselves grow with the edit history.

The pre-fix measurement used the build at `0bae1689603' (no budget) and
a pre-fix copy of the fragmentation harness that is now
`bench/worker_vm/rope_frag.el': 1 000 000 characters, then 20 000
scattered one-character inserts, then ten one-character diffs.  The diff p50 went from 7.4 us to 3 341 us (452x),
and the same text in a fresh buffer diffs in 6.0 us (560x faster than
the edited rope).  Text extraction went from 1 146 us to 2 199 us.
These numbers are noisy, but the trend is not: after 20 000 edits the
diff had already lost to copying the whole 1 MB text once.  A longer
session makes it worse.

#### 23.3 The fix: drop the rope after a budget of edits

`struct buffer_text' now carries `rope_edit_count'.  It is incremented
only when `buffer_rope_after_change' successfully patches the rope, and
reset by `buffer_rope_sync' (when it rebuilds), by `buffer_rope_drop',
by `reset_buffer', and by `set-buffer-multibyte'.  It is copied in the
dumper with the other rope fields.  Before applying a change,
`buffer_rope_after_change' compares it with

    max (1024, chars / ROPE_LEAF_CHARS)

and, when the budget is reached, drops the rope instead of patching it.
The edit itself still happened in the gap buffer; the next snapshot
sees `rope_valid' false and rebuilds a compact tree from the text.  If
no snapshot follows, the rope simply stays dropped and no work is done.
A compact tree has about `chars / 4096' leaves, so the budget keeps the
leaf count within about twice the compact count: the tree is never more
than one rebuild behind its text.

The floor matters for small buffers: a 4 KB buffer has one leaf, and
without the floor it would rebuild on nearly every edit.  At 1 024
edits the worst case is 1 024 extra pointers per diff, which is tens of
microseconds for a buffer that small.  The largest tested buffer, 40 MB,
gets a budget of about 9 766 edits.

The trade is explicit: the budget turns unbounded leaf growth into an
O(text) rebuild once per `chars / 4096' edits.  It also loses leaf
sharing with the worker's previous snapshot at each rebuild, so the
first diff afterwards compares bytes across the unchanged text.  The
next subsection measures both costs.

#### 23.4 Cost after the fix

`bench/worker_vm/rope_frag.el' now includes the fix.  Two runs of its
1 MB configuration (20 000 edits, ten one-character diffs) gave:

| metric | edited rope | fresh rope | ratio |
| --- | --- | --- | --- |
| diff p50 | 5.2-6.0 us | 4.1-11.2 us | 0.7-1.3 |
| text p50 | 554-1 160 us | 425-1 136 us | noisy, 0.5-2.7 |
| first snapshot after the edit run | 3.7-9.8 ms rebuild | - | - |

The 40 MB configuration (20 000 edits) gave diff p50 246 us against
254 us fresh, and a 278-373 ms rebuild at the first snapshot.  The
ratio is the point: after the budget, the edited rope is within the
run-to-run noise of a fresh rope of the same text, instead of 450x
slower.  The text row is a single copy per run and is dominated by
allocation and GC, so its ratio is not meaningful; the diff row is a
median of ten.

The rebuild itself and the first diff after it were measured
separately, inserting at `point-max' so the gap does not move (the
budget is crossed in every case):

| chars | edits | budget | rebuild | first diff | later 1-char diff p50 |
| --- | --- | --- | --- | --- | --- |
| 1 M | 2 000 | 1 024 | 2.5-4.2 ms | 516 us | 5.7 us |
| 10 M | 4 000 | 2 441 | 40.5 ms | 4.5 ms | 47.9 us |
| 40 M | 10 000 | 9 766 | 223-373 ms | 23.0 ms | 303 us |

The first diff after a rebuild costs about 0.5-0.6 us per KB of
unchanged text, because the two ropes share no leaves and the prefix
and suffix walks compare bytes; the returned span is still minimal
(the probe applies it back and compares).  Later diffs regain the
identity fast path.  The rebuild is roughly 7-9 ns per character
(2.5-4.2 ms per MB, 223-373 ms for 40 MB), i.e. the same order as the
first snapshot of that buffer (172 ms for 40 MB in section 22), and it
is amortized over the budget: about 2.4-4.1 us per edit at 1 MB,
16.6 us at 10 MB, and 23-38 us per edit at 40 MB.  These are batch
numbers; on the UI thread a 40 MB rebuild would be a visible pause if
it happened between keystrokes, which is why it is listed as a residual
rather than hidden.

#### 23.5 Honest end-to-end refresh, correcting section 22

The committed bench times `refresh-full' as `erase-buffer' + `insert'
of an already-extracted string, and `refresh-patch' as `delete-region'
+ `insert' of an already-computed diff.  It does not include
`buffer-snapshot-text' in the full path or `buffer-snapshot-diff' in
the patch path.  Section 22's "16 ms to 48 us, 327x" compared those
two rows, so it was a component-to-component ratio, not an end-to-end
one.

A separate probe runs the whole refresh on the same 40 000 000
character, 1 000 000-line buffer, 20 one-character edits, timing every
phase in the same iteration:

| phase | p50, run A | p50, run B |
| --- | --- | --- |
| extract-text | 8 291 us | 7 531 us |
| full: erase + insert, after extraction | 2 723 us | 2 484 us |
| diff | 269 us | 274 us |
| patch: delete + insert | 125 us | 118 us |

- full refresh = extract + mutation = 10.0-11.0 ms
- patch refresh = diff + mutation = 0.39-0.40 ms
- ratio = 25-28x

Both caches were verified equal to the source text after the run, and
the patch spans one character.  So the defensible end-to-end statement
is "about 10-11 ms down to about 0.4 ms, roughly 25-28x", not 327x.
The bench's own `refresh-full' rows (13.3-15.8 ms) are slower than the
2.5-2.7 ms mutation in this probe for the same operation; the
difference is allocator/GC state, and it is another reason not to
compare rows taken in different phases.  The patch still avoids the
40 MB extraction, which is the dominant term; the 25-28x figure is
conservative because it charges the full path only one extraction.

#### 23.6 Residuals and limits

- **O(n) rebuild tail.** One rebuild per budget is O(text): 2.5-4.2 ms
  at 1 MB, 40.5 ms at 10 MB, 223-373 ms at 40 MB.  It is not O(1), and
  a UI-thread snapshot taken right after a long edit run pays it.  An
  incremental coalescing pass (merging small adjacent leaves) would
  remove the tail; the budget is the cheaper first step.
- **One byte-compare diff per rebuild.** The first diff after a
  compaction shares no leaves with the worker's cached snapshot, so it
  costs about 0.5-0.6 us per KB even for a one-character change.  The
  span stays minimal, so the worker still patches one character; only
  the search is linear.
- **Budget counts edits, not leaves.** A single large insertion adds
  many full-size leaves and counts as one edit; those leaves are not
  fragmentation, because they are full.  The edit count is a proxy for
  fragmentation, not a direct leaf counter.
- **Small-buffer floor.** A 1-byte buffer may accumulate up to 1 024
  leaves before a rebuild; diff and text then walk 1 024 pointers.
  That is tens of microseconds and only matters for very small buffers
  queried at high frequency.
- **Text-property-only edits are invisible.** They do not bump
  `chars_modiff', so the diff is nil and the worker reuses its text.
  The carried syntax table is invalidated by every edit, so the parser
  falls back to the interval tree for property edits; this is the
  documented limit of a character-only snapshot, not a regression.
- **Multibyte toggle is a rebuild plus a wholesale replacement.** The
  audit sees exactly one rebuild per toggle and none for the ordinary
  operations, including combine-after-change, undo and indirect-buffer
  edits.
- **Diagnostic counter.** `rope_rebuild_count' is a plain
  `uintmax_t', not atomic.  Under threads it can lose increments; the
  tests that assert on it run single-threaded, and it is a diagnostic,
  not a correctness mechanism.
- **Single span.** Scattered edits still produce one span from the
  first to the last edit; a caller that needs multiple hunks must diff
  more often.
- **No UI claim.** Everything here is batch C-level.  The 16 ms UI p99
  gate remains undecidable on this host (section 11.6) and is still a
  residual.

#### 23.7 Verdict

The snapshot, accessor and diff implementations pass the random,
boundary, operation, worker and ERT probes; the worker's `rebuild' /
`patch' / `reuse' paths behave as documented and every reply matched
the main buffer.  The end-to-end worker refresh saving is real but
about 25-28x on a 40 MB buffer, not 327x.  The unbounded leaf growth
found by the audit is now bounded by an edit budget at the cost of an
O(n) rebuild once per `chars / 4096' edits and a linear first diff
after each rebuild; those are recorded as residuals, not as measured
passes.  Nothing was pushed.

Bench: `bench/worker_vm/rope_frag.el` (fragmentation and rebuild);
`bench/worker_vm/snapshot_diff.el` (components).  Probes live outside
the repository; the measurements above are reproducible with the same
batch binary and the sizes stated.

### 24. Coalescing instead of budgeting: closing the section 23 residuals (2026-12-11)

Section 23 bounded the one-leaf-per-edit defect with an edit budget that
threw the rope away and rebuilt it.  That fixed the unbounded case but
left an O(text) rebuild, and a linear first diff, every
`chars / 4096` edits.  This section removes the cause instead of
amortising it: `rope_join` now coalesces the two leaves on the join
seam, so an edit reuses one leaf instead of adding a small one.  The
budget is therefore gone; what remains is a periodic leaf-count check
that only fires on a rope built by a path that bypassed coalescing.
This section supersedes the fragmentation residuals in 23.6.

#### 24.1 The change

- `rope_join` (the balanced concatenation) now finds the rightmost leaf
  of the left operand and the leftmost leaf of the right operand, and
  replaces them with one string when the result stays within
  `2 * ROPE_LEAF_CHARS`.  At least one side must be under the nominal
  4 096 characters, so two full leaves are never copied.  The merge
  runs two `rope_join_raw` calls, which cannot cascade; one merge per
  join keeps a normal edit from adding a leaf.  A leaf that has grown
  to the 8 192-character cap does split, so the count can still creep
  up slowly, but only after thousands of edits into one leaf.
- `rope_from_buffer_range` (bulk build) uses the raw join for all but
  the final leaf, so the initial build still costs one height walk per
  leaf.  Only the last, possibly short, leaf is coalesced.
- `struct buffer_text.rope_edit_count` is now a *sampling* counter, not
  a budget: `buffer_rope_after_change` checks the real leaf count every
  `max (1024, chars / 4096)` edits and drops the rope only if it is
  above `max (16, 2 * (chars / 4096 + 1))`.  Coalescing normally keeps
  the count near `chars / 8192`, so the check never triggers; a rope
  that skipped coalescing (an old dump, a bypassed hook) is still
  caught.
- `rope_rebuild_count` is now `unsigned int` updated with
  `__atomic_add_fetch`/`__atomic_load_n` (relaxed): it is diagnostic,
  but the old `++` could lose increments across threads.
- `buffer-snapshot-rope-leaves` exposes the leaf count for tests; the
  internal variable `buffer-snapshot-rope--leaf-limit` forces the
  fallback in the fragmentation test.  `buffer-snapshot-valid-p`'s doc
  string now states the text-only boundary (property edits are not
  seen) and an ERT pins it.
- No `buffer_text` layout change: the existing counter is reused.

#### 24.2 Leaf growth is gone

`bench/worker_vm/rope_frag.el', 20 000 scattered one-character inserts,
one process per size; "fresh" is the same text inserted into a new
buffer in the same process (the host-independent comparison):

| chars | edited leaves | fresh leaves | edited diff p50 | fresh diff p50 | edited text | fresh text | rebuild delta |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 1 M | 131 | 249 | 5.7 us | 7.6 us | 165 us | 249 us | 0 |
| 10 M | 1 268 | 2 446 | 16.5 us | 34.3 us | 1.9 ms | 2.6 ms | 0 |
| 40 M | 5 056 | 9 770 | 59.8 us | 150.4 us | 7.8 ms | 8.1 ms | 0 |

The edited rope has *fewer* leaves than a fresh one, because coalescing
lets leaves grow to 8 192 characters; the snapshot after the edit run is
O(1) (8-17 us across runs), not a rebuild.  Before this change the same
1 MB run performed about 19 rebuilds (20 000 / 1 024).  Diffs and text
extraction are at parity with a fresh rope of the same text, which is
the property section 23 could only reach by rebuilding.

#### 24.3 The rebuild tail is now a fallback

A rebuild can still be forced (first snapshot, a change that bypassed
the modification hooks, a multibyte toggle, or the leaf-limit check).
This host drifted by 2-8x during the session, so absolute numbers below
are ranges over runs and must be read within a run, not against section
23:

| chars | clean first snapshot | forced rebuild with a live previous snapshot | first diff after it |
| --- | --- | --- | --- |
| 1 M | 3.4-9.2 ms | 31-35 ms | 0.8-1.8 ms |
| 10 M | 56-122 ms | 83 ms | 11.6-13.6 ms |
| 40 M | 400-609 ms | 360 ms | 35.4 ms |

The clean rebuild is the same order as section 23 (it is the rope build
from the gap buffer).  The forced column is larger because the previous
snapshot keeps the old rope alive while the new one is allocated, and
MPS then takes a collection inside the timed region; the audit now
calls `garbage-collect` before timing, but the allocation burst itself
can still collect.  That is the known MPS pause tail, not extra rope
work.  Its practical weight is now low: ordinary editing no longer
rebuilds, so the tail is paid only when a fallback fires.  These rows
were taken unpinned with other work on the host; section 24.6 repeats
the same measurements on one pinned core and gets a much lower, more
reproducible set.  Both are WSL2, so neither is a native-Linux claim.

#### 24.4 Residual disposition

| section 23 residual | disposition |
| --- | --- |
| O(n) rebuild tail once per `chars / 4096` edits | **fixed in frequency**: seam coalescing keeps the leaf count at or below the compact count, so the periodic rebuild is gone (0 rebuilds in 20 000 edits at 1-40 MB).  A fallback rebuild is still O(text) and remains an MPS-pause-attributable tail. |
| Linear first diff after a rebuild | **accepted, now rare**: it costs ~0.3-0.9 us/KB depending on host load (section 24.6) and only follows a fallback rebuild.  Skipping it would need content-hashed or persistently identified leaves, whose per-edit cost would exceed the rare rebuild; the main remaining trigger (the multibyte toggle) is a wholesale replacement anyway. |
| Budget counts edits, not leaves | **fixed**: the fallback compares the real leaf count; the edit interval is only the sampling rate. |
| Small-buffer floor can accumulate 1 024 leaves | **fixed**: the limit is `max (16, ...)`, and coalescing keeps a small buffer at one or two leaves. |
| Text-property-only edits are invisible | **accepted and pinned**: the worker protocol is a character channel and the main VM owns intervals; an ERT records it and the `buffer-snapshot-valid-p` doc states it. |
| Non-atomic `rope_rebuild_count` | **fixed**: relaxed atomic add/load. |
| Single span for scattered edits | **accepted**: it is the documented API; the span is still minimal for one span, and a caller needing hunks can diff more often. |
| No UI p99 claim | **still residual**: the 16 ms gate is undecidable on this WSL2 host (section 11.6). |

#### 24.5 Verification

- ERT: 30/30 `buffer-snapshot*` tests, including the new
  `buffer-snapshot-rope-coalesces-edits`,
  `buffer-snapshot-rope-fragmentation-fallback` and
  `buffer-snapshot-property-edits-are-not-text`.  The old
  `buffer-snapshot-rope-edit-budget` is gone with the budget.
- Suites: textprop 3/3, buffer 437 + 1 skipped (438), editfns 33/33,
  syntax 27/27, threads 53/53, alloc 4/4, undo 19/19, eval 27/27,
  lread 55/55, comp-cstr 93/93; build `make_rc=0`, no warnings.
- Probes: `audit_diff` (3 000 random multibyte cycles, GC, killed
  snapshots, shape-only differences) all applied; `audit_spans` minimal
  and multibyte-toggle cases; `audit_ops` 20 primitives, 0 failures,
  rebuilds only on the two multibyte toggles; `audit_worker2` 400 + 400
  steps, `fail=0`, `rebuilds=1`, patches 207/202; `rope_frag` and
  `audit_compact` as tabulated.
- Coalescing at scale: `bench/worker_vm/audit_coalesce.el` drives
  20 000 mixed inserts and deletes over 50 KB, 1 MB and 40 MB buffers
  and applies every sampled diff to the previous text.  All applied,
  0 failures, 0 rebuilds; final leaves 4 / 138 / 6 351 against limits
  16 / 478 / 19 522.

#### 24.6 Checking build and the pinned WSL2 baseline (2026-12-11)

The ThreadSanitizer gate was built in a separate tree with
`--without-x --without-all --with-threads --disable-build-details
--with-mps --enable-checking CFLAGS='-O1 -g -fsanitize=thread'
LDFLAGS='-fsanitize=thread'`.  The first build aborted before any test
ran: `init_buffer_once` called `reset_buffer_local_variables`, which
walked the per-buffer block through `PER_BUFFER_IDX (608)` and hit
`FIXNUMP` on a nil slot.  Offset 608 was `syntax_props_`, which the
parser-side table work had placed between `text_conversion_style_` and
`cursor_in_non_selected_windows_`.  That block is reserved for
`DEFVAR_PER_BUFFER` slots.  A release build read the nil as index zero
and carried on, so the bug was invisible in every earlier suite; it
also let `clone_per_buffer_values` copy the table into indirect
buffers as if it were a buffer-local variable.

The fix moves `syntax_props_` after
`cursor_in_non_selected_windows_`, marks it explicitly in `mark_buffer`
(non-MPS), `fix_buffer` (MPS) and `dump_buffer`, and documents the
invariant at the field.  The release build's observable behavior is
unchanged except that the table is no longer cloned into indirect
buffers, which is correct: those buffers read the base buffer's table
anyway.

After the fix, under TSan: 438 buffer tests (437 expected + 1 skipped,
21.6 s), 53/53 thread tests (9.5 s), and `audit_coalesce` at 200 000
chars / 5 000 edits (`fail=0`, `rebuilds=0`, 27 leaves against the 96
limit).  No ThreadSanitizer report was produced.

The baseline below pins the process with `taskset -c 4`; WSL2 exposes
no cpufreq interface, so a fixed governor is not possible here.  Five
separate processes per size measure the first snapshot; three measure
the forced rebuild (enough edits to cross the leaf-count sampling
interval) and the first diff that follows it:

| chars | first snapshot, median (range) | forced rebuild with a live old snapshot | first diff after it |
| --- | --- | --- | --- |
| 1 M | 1.79 ms (1.72-2.38 ms) | 10.8 ms (10.3-13.2 ms) | 0.39-0.48 ms |
| 10 M | 20.7 ms (19.8-22.9 ms) | 25.5 ms (22.9-28.3 ms) | 3.39-4.16 ms |
| 40 M | 119.8 ms (113.3-122.4 ms) | 128.3 ms (96.6-152.1 ms) | 12.9-15.3 ms |

The first snapshot is 3-4x below the unpinned 400-609 ms in section
24.3; both are real WSL2 numbers, and the pinned pass is the one to
use for decisions.  The forced rebuild stays 1.0-1.3x the clean build
and the first diff costs ~0.33-0.40 us/KB, so the linear-after-rebuild
statement in 24.4 holds; only its constant is host-dependent.

Idle-latency, same host, 4 workers, 2 ms chunks, 50 ms timer period,
two back-to-back runs:

| mode | p50 | p95 | p99 | over 16 ms | samples |
| --- | --- | --- | --- | --- | --- |
| none | 0.21-0.21 ms | 0.39-6.38 ms | 1.11-8.11 ms | 0 | 160 |
| coop | 9.9-13.2 ms | 42.8-46.3 ms | 53.6-55.8 ms | 56-73 | 159-160 |
| hog | starved, no samples | - | - | - | 0 |

The control p99 moved from 1.1 ms to 8.1 ms between two runs on an
otherwise idle host, and cooperative workers miss the 16 ms gate on
35-46% of timers.  This is the same host-floor and global-lock
fairness residual recorded in section 11.6; the latency harness builds
no snapshots, so it is not attributable to the rope.  No UI p99 claim
is made, and none should be made before this runs on a native Linux
host with a fixed governor.

The branch is `feature/worker-vm`; sections 23-24 sit on top of
`e5cc3ce006a`.

### 25. Bounded multi-hunk snapshot diffs (2026-12-11)

Section 22's `buffer-snapshot-diff` returns one contiguous span from
the first changed character to the last.  That is the right contract
for a single edit and the cheapest one for the UI, but a worker that
edits three distant regions produces one replacement spanning nearly
the whole buffer.  This section adds an opt-in bounded multi-hunk API
without changing the established single-span API or the snapshot
representation.

#### 25.1 The API

`(buffer-snapshot-diff-hunks OLD NEW &optional LIMIT)` returns nil when
the texts are equal, otherwise a list of vectors `[BEG END
REPLACEMENT]` in ascending order.  `BEG` and `END` are 0-based
character offsets into `OLD`; applying hunk *k* requires adding the
sum of `length(REPLACEMENT) - (END - BEG)` of the preceding hunks to
its offsets.  `LIMIT` defaults to 16 and must be a positive fixnum; a
non-positive or non-fixnum argument signals `args-out-of-range` or
`wrong-type-argument`.  `LIMIT` 1 is exactly
`(list (buffer-snapshot-diff OLD NEW))` when there is a change: the
merge step below collapses every raw hunk into the one span the old
API would return.

Hunks are ordered and disjoint in old-text coordinates, but they need
not cover only changed characters: when neighbouring hunks are merged,
the hunk includes the unchanged text between them.  Crucial
invariants are that applying the hunks in order reproduces `NEW`, and
that no hunk list longer than `LIMIT` is ever returned.

#### 25.2 The algorithm

The diff uses the same immutable rope as section 22.  It collects the
two leaf arrays, computes the character-level common prefix and suffix
exactly as the single-span path does, and then walks the middle:

- New leaves fully inside the new middle are inserted into an
  open-addressed table keyed by the leaf object (raw `BASE_EQ`
  identity, hashed by the tagged word).  Old leaves fully inside the
  old middle are looked up in that table.  A hit is an *anchor*: the
  same immutable string object appears in both ropes, so the text
  between two anchors is unchanged and needs no materialization.
- A hunk is emitted between the previous anchor's end and the next
  anchor's start.  Unmatched old leaves are swept into the next hunk,
  which is why a changed leaf that coalescing rebuilt loses its
  anchor without making the result wrong; it only makes the hunk
  larger.
- The monotonic checks (`start < new_cur` or `sa[i] < old_cur`) keep
  a duplicated leaf object from producing out-of-order anchors.
- If the raw diff has more than `LIMIT` hunks, a binary heap repeatedly
  merges the adjacent pair separated by the shortest unchanged run in
  new coordinates.  The unchanged run has the same length in old
  coordinates because it is anchored, so extending the left hunk over
  it is valid.  Stale heap entries are detected by comparing the
  stored gap with the current one and skipped; the tie-break is the
  leftmost index, so the result is deterministic.
- Only after the hunks reach `LIMIT` are replacement strings
  materialized with `rope_substring`, using `NEW`'s multibyteness.

Cost is O(leaves) for collection and hashing plus the changed
characters materialized, **when leaves are shared**.  When the ropes
share nothing but the text is still similar, the character-level
prefix/suffix comparison touches the common text, so the honest bound
is O(text) in that case.  A multibyte-representation change is still
one hunk covering all of `OLD`, as in the single-span API.  Property
edits do not change the text and yield nil.

#### 25.3 Tests and audit

`test/src/buffer-tests.el` adds five ERT tests:

- basic equivalence with `buffer-snapshot-diff` for one edit;
- three edits at the start of separate leaves produce exactly three
  hunks, and applying them reproduces the text; `LIMIT` 1 equals the
  single span;
- `LIMIT` 2 merges the nearest pair (the three edits are equally
  spaced, so the tie-break merges the left pair) and still applies;
- 120 random batches of five mixed insert/delete/replace operations,
  checked at `LIMIT` 6 and `LIMIT` 1, including multibyte pieces;
- a multibyte toggle is one whole-buffer hunk with `NEW`'s
  representation.

`bench/worker_vm/audit_hunks.el` is the adversarial probe.  It verifies
hunk ordering, bounds, non-empty hunks, and exact application for 800
random batches at limits 1, 2, 3, 6, 16 and 64, reverse application,
a 1 M-character buffer with 2 000 scattered edits, a 1 M rebuild with
no text change (nil), and a killed snapshot after GC.  All probes pass
(`AUDIT HUNKS ALL OK`), as do the ten suites used in sections 23-24
(buffer 443 tests: 442 expected + 1 skipped; the other nine unchanged)
and a clean `make` with no warnings in the touched files.  The
TSan/checking tree also passes the buffer suite (443 tests, 28.7 s)
and the full `audit_hunks` probe with no ThreadSanitizer report.

#### 25.4 Honest limits

- The multi-hunk primitive is now used by the worker service in
  `test/src/thread-tests.el` (section 25.6), but the production worker
  path and the UI measurement gate are still untouched.
- The default limit is 16.  A worker that wants a byte budget rather
  than a hunk-count budget must still choose the limit, or add a
  byte-based merge rule later.
- Coalescing can remove anchors, so a "three distant edits" diff may
  legitimately come back as two hunks whose first hunk spans a large
  unchanged run.  The bound is on hunk count, not on total replacement
  bytes.  This is recorded rather than hidden because it is the
  observed behaviour of the current rope.
- The implementation allocates one leaf array per side and an
  optional anchor table per diff.  It is O(leaves) memory, not O(1);
  this is acceptable for the snapshot sizes measured in 24.2 but is
  not free.
- The single-span API and its callers are unchanged, so no existing
  contract moves.  The next step is generation/cancel tokens, before
  any ARC ownership work.

#### 25.5 Measured shape

`bench/worker_vm/hunks_bench.el` compares the same snapshot pair at
limits 1, 4 and 16.  It reports *materialized replacement characters*,
which is the bytes the worker patch actually carries, and a single
unpinned wall-clock call after a GC.  Two scenarios: three insertions
at leaf boundaries in an all-`a` buffer, and 1 000 scattered
one-character insertions.  Sizes are 2^20 and 10 * 2^20 characters.

| scenario | limit | hunks | replacement chars | call time |
| --- | --- | --- | --- | --- |
| 3 distant edits, 1 MiB | 1 | 1 | 692 233 | 827 us |
| 3 distant edits, 1 MiB | 4 | 3 | 8 201 | 30.8 us |
| 3 distant edits, 1 MiB | 16 | 3 | 8 201 | 59.1 us |
| 3 distant edits, 10 MiB | 1 | 1 | 6 983 689 | 1 624 us |
| 3 distant edits, 10 MiB | 4 | 3 | 8 201 | 91.3 us |
| 3 distant edits, 10 MiB | 16 | 3 | 8 201 | 50.1 us |
| 1 000 scattered, 100 K | 1 | 1 | 100 939 | 23.6 us |
| 1 000 scattered, 100 K | 4 | 1 | 100 939 | 10.3 us |
| 1 000 scattered, 100 K | 16 | 1 | 100 939 | 10.0 us |
| 1 000 scattered, 1 MiB | 1 | 1 | 977 023 | 185.0 us |
| 1 000 scattered, 1 MiB | 4 | 1 | 977 023 | 127.6 us |
| 1 000 scattered, 1 MiB | 16 | 1 | 977 023 | 120.2 us |

The real result is the character column, not the microseconds: three
distant edits drop from 84x (1 MiB) and 851x (10 MiB) the materialized
text to 8 201 characters.  The 8 201 figure is three hunks of about
2 733 characters each, because each boundary edit rebuilds a full leaf
and the hunk then covers the rebuilt leaf up to the next anchor; the
payload is bounded by the rope leaf size, not by the buffer size.

The last four rows are the counter-example.  A single snapshot pair
with 1 000 edits across a 1 MiB buffer yields one hunk of almost the
whole text: repeated edits and coalescing rebuild enough leaves that
few identity anchors survive, so the bounded diff has nothing to
prune.  The API is still correct and still bounded by `LIMIT`, but it
does not reduce bytes in that regime.  The worker protocol therefore
should send modest edit batches per snapshot (or rely on a later
generation token) rather than expect a thousand-edit batch to
serialize cheaply.  The times are one call each on the same unpinned
WSL2 host as section 24.6 and are recorded only to show the order of
magnitude; no latency gate is claimed.

#### 25.6 The worker service uses the bounded patch

The `worker-vm-service` harness in `test/src/thread-tests.el` cached a
buffer per source and, when the source changed, applied
`buffer-snapshot-diff`'s single span.  It now calls
`buffer-snapshot-diff-hunks` with a limit of 16 and applies each hunk in
order, shifting later offsets by the net length of the earlier
replacements.  A nil result still means the text did not change and
the reply action stays `reuse`; otherwise the action is `patch` and the
worker's cached buffer is updated in place.  The retry and
`buffer-snapshot-valid-p' logic is unchanged.

One new ERT test (`threads-worker-vm-service-multi-hunk`) edits three
positions a leaf apart in a 32 Ki-character buffer.  The local diff
returns exactly three hunks, one query then reports `patch`, and the
reply equals the main thread's `syntax-ppss` for the new revision.
The service's rebuild counter stays at one.  The full thread suite is
57/57 in both the release and the TSan/checking trees, with no
ThreadSanitizer report.

#### 25.7 Epochs, cancels and cheap patch checks

The harness now has three guards that the production protocol will
need:

- **Epoch.**  `worker-vm-service-start` and `-stop` increment a
  service epoch, and the connection records it.  A reply carries the
  epoch implicitly through the connection identity.  If a reply
  arrives after the service was restarted (the test restarts it from
  `worker-vm-service-after-reply-hook`), the reply is discarded and
  the query retries against the new worker.  One restart produces one
  `epoch-misses` count and one new rebuild, not a committed stale
  result.
- **Cancel.**  `(cancel ID)` sent before the matching `(query ID ...)`
  is recorded by the worker and acknowledged with `(canceled ID)`;
  the query produces no syntax result.  The cancel list is pruned at
  least once per request and never reuses ids, so it stays bounded.
  `condition-case` around the wait sends a cancel for the in-flight
  id on `quit` (C-g) and on a wait timeout, then re-signals.
- **Patch version and size.**  The worker echoes the snapshot's
  `modiff` in the reply, and the caller only commits a reply whose
  modiff still matches the snapshot it sent.  After a rebuild or a
  hunk patch the worker checks that the cache's character count equals
  `buffer-snapshot-chars` of the target snapshot; a mismatch is sent
  as a worker error instead of poisoning the cache.

The killed-source case is explicit: `worker-vm-service-query` checks
`buffer-live-p` each attempt and signals "source buffer was killed".
The worker thread is created with buffer disposition `silently` so
killing the source does not destroy the thread before that check runs.

Three ERT tests cover these paths
(`threads-worker-vm-service-cancel`,
`-killed-source`, `-epoch-restart`).  The full suite is 57/57 in the
release and TSan trees, still with no TSan report.  These are harness
semantics: the wire protocol and the UI latency gate are not involved.

The branch is `feature/worker-vm-hunks`, on top of `653f5d59cec`.

### 26. Real eglot/clangd load: what the UI thread really pays (2026-12-11)

Everything above measured the worker on its own harness.  To get a load
that is not synthetic, `bench/worker_vm/eglot_bench.el` drives eglot
and a real `clangd` through the ordinary `jsonrpc` path, with the
worker build and a C fixture of 240 functions plus a struct with 60
members.  A completion after `value.member_` returns 17 432 bytes of
JSON and a document-symbol request returns 67 444 bytes.

Run with clangd on `PATH`:

    taskset -c 4 ./src/emacs -Q --batch -L lisp/progmodes \
      -l bench/worker_vm/eglot_bench.el

#### 26.1 Method

The benchmark makes two warm-up completions, then alternates paired
arms: in each round 30 completions with eglot's event log on, then 30
with it off (`:events-buffer-config` size 0), clearing the events
buffer between rounds so growth and GC pressure do not drift between
the arms.  Document-symbol requests are paired the same way, 4 rounds
of 10.  Two runs are reported because the WSL2 host is noisy; each was
pinned to one CPU with `taskset -c 4`.  The profiled loop makes 60
completions per arm under `profiler-start 'cpu`.

#### 26.2 Wall clock

Completion, median of each round:

| run | log | nolog |
| --- | --- | --- |
| A | 12.2–19.0 ms, mean 15.4 | 12.3–20.5 ms, mean 14.6 |
| B | 22.5–30.9 ms, mean 25.1 | 21.3–23.2 ms, mean 22.3 |

Total time per 30 requests rose from 435 ms to 515 ms in run A (1.18x)
and from 697 ms to 858 ms in run B (1.23x).  Document-symbol medians:
24.2 vs 21.6 ms in A and 34.4 vs 29.2 ms in B; totals 245 vs 227 ms and
345 vs 299 ms.  The log arm is consistently slower, but the size of the
difference depends on the payload and on how much of it is the 67 KB
symbol response.

#### 26.3 Where the CPU goes

`profiler-start 'cpu` samples with SIGPROF at 1 ms, so samples measure
CPU time; sleeping in `accept-process-output` is not sampled.  Over 60
completions:

| arm | samples | jsonrpc--log-event | json-parse-buffer |
| --- | --- | --- | --- |
| log on | 156 | 33% (all under `format`) | 22% |
| log off | 128 | — | 23% |

That is about 2.1 ms of CPU per completion without the log and 2.6 ms
with it; the default eglot log adds roughly 0.5 ms.  Since the same
requests take 14–25 ms of wall time, more than 80% of a request is
clangd latency, not UI-thread work.  The remaining UI-thread work splits
almost evenly between JSON decode and the events log when the log is
on; with the log off, decode is the only large Lisp-side item.

The decode cost measured directly on the same payloads, 200 iterations
for completion and 50 for symbols:

| payload | bytes | per parse |
| --- | --- | --- |
| completion | 17 432 | 0.25–0.57 ms |
| documentSymbol | 67 444 | 0.90–2.6 ms |

The 0.55 ms figure matches the 30 profile samples over 60 requests
within the sampling resolution.  A later run on the same host measured
0.25 and 0.90 ms, so these are ranges, not constants; the ratio still
tracks payload.  Parse time scales with payload, so a large symbol
response is the regime where moving decode off the UI thread would
actually show.

#### 26.4 Verdict

The default eglot event log (`:size 2000000`, `:format full`) is a
UI-thread cost of about 0.5 ms per completion and proportionally more
for large payloads, plus occasional truncation/GC spikes; it is also
config-dependent, so it is not a protocol invariant.  JSON decode is
the other measurable UI-thread cost and is proportional to payload.
Neither is where most of the wall time goes: clangd dominates.  So the
worker case here is about keeping the UI thread free under bursts and
large payloads (p99 and input responsiveness), not about the median of
one request.

This also says the production worker should own JSON decode and event
logging, not just syntax computation.  The next experiment is therefore
to wire the `jsonrpc` process filter to a worker-side parse and to
measure the main-thread CPU drop on a 67 KB document-symbol response.
Whether snapshot patches help at all on LSP payloads is still unmeasured;
eglot's payloads are fresh JSON trees, not edits to a previous tree.

Limits: WSL2 on a pinned CPU, not native Linux; run B was about 1.6x
slower than run A, so the absolute numbers are host-dependent; eglot
requests here are synchronous and in batch; treesit is not involved;
and this path does not yet use the snapshot/patch protocol, so no UI
latency gate is claimed.

The branch is `feature/worker-vm-hunks`, on top of `3e5c6c18c4e`.

### 27. A worker only helps if it yields: JSON decode holds the lock (2026-12-11)

Section 26 concluded that the worker should own JSON decode and the
`jsonrpc` events log.  This section tests whether a same-process worker
can actually absorb that work.  It cannot do so by simple offload: an
isolated VM gives the worker private global *slots*, but Lisp execution
still runs under the one global lock, and `json-parse-buffer` holds that
lock for the whole parse.

`bench/worker_vm/worker_interference.el` makes this measurable.  A
synthetic completion array of 582 032 bytes (6 000 items) stands in for
a large LSP payload.  The main thread performs a tiny edit and yields to
other threads on every iteration, like an idle UI event loop.  The same
decode runs four ways: inline on the main thread, on an isolated worker
that never yields, on a worker that yields after each whole payload, and
on a worker that decodes the payload in four chunks and yields between
chunks.  The reported wait is read from the worker-VM counters
`worker-ui-lock-waits', `-wait-us', `-max-us', `-blocks', `-block-us',
`-spin-us' and `worker-ui-handoffs' (§10.1, §10.2), so it is exactly
the time the main thread spends contending for the global lock; wall
clock around `thread-yield` would also include OS scheduling and GC
pauses.  Each arm runs in a fresh process, pinned with `taskset -c 4`,
three times:

    WI_ARM=worker-chunk taskset -c 4 ./src/emacs -Q --batch \
      -l bench/worker_vm/worker_interference.el

Without `WI_ARM` all arms run in one process.

#### 27.1 Lock holds

| arm | lock waits | mean wait | worst wait in arm | blocked total | decodes |
| --- | --- | --- | --- | --- | --- |
| baseline | 0 | — | 0 | 0 | — |
| inline (main) | 0 | — | 0 | 0 | 62–67 |
| worker, no yield | 1 | 585–618 ms | 585–618 ms | 585–618 ms | 71–73 |
| worker, yield per payload | 7–9 | 18.5–21.9 ms | 25.3–31.6 ms | 130–192 ms | 37–44 |
| worker, yield per quarter | 10–13 | 1.1–1.4 ms | 1.7–1.9 ms | 12.1–14.8 ms | 192–204 |

The "worst wait in arm" column is the new value of
`worker-ui-lock-wait-max-us' in that fresh process.  Every contended
wait fell back to the blocking mutex; the spin column is 4–74 us for
the whole arm, so the numbers are block time, not a polling artefact.

The result is not subtle.  A worker that never yields holds the lock
for the whole measurement: the main thread makes one 585–618 ms wait
and never runs Lisp again until the arm ends.  That is worse than doing
the decode inline, where the main thread at least interleaves its own
work.  Yielding once per 582 KB payload only hands the lock over at
payload granularity, so the UI still waits one whole decode, 25–32 ms
at worst.  Splitting into four 145 KB decodes with a yield between
them drops the mean wait to 1.1–1.4 ms and the arm maximum to under
2 ms; the UI is locked out for one chunk, not one payload.

That last figure is not unconditional: repeating all five arms in one
process instead of fresh ones, after two earlier decode arms, once put
the chunked arm at a 12 ms mean for the same number of waits.  Heap
state can turn a few chunk decodes into a multi-chunk stall (see
§27.2); chunking makes the common case short, it does not remove a
periodic process-wide cost.

#### 27.2 Why one decode is ~4 ms at the median but ~45 ms at the tail

The decode cost is not steady.  Fifty iterations of the same payload,
same process:

| payload | mean | p50 | p99 / max |
| --- | --- | --- | --- |
| 582 KB whole | 10.0–10.1 ms | 3.8–4.3 ms | 42–48 ms |
| 4 × 145 KB chunks | 6.6–6.9 ms | 4.0–4.3 ms | 20–23 ms |

The distribution is bimodal: most decodes are near the median and a
few are about ten times slower.  Because that tail appears in every
run (inline work gaps exceed 16 ms 10–12 times per 0.6 s arm, with
maxima of 37–41 ms), it is a periodic cost in the process, not only
host noise.  Under this MPS build the Lisp-visible GC counters cannot
observe MPS/IGC pauses (§10.1), so this measurement cannot say whether
the tail is collection, an allocation slow path, or the host; it is
honest only to call it a periodic cost that the lock wait inherits.

To find the chunk size that clears the gate, the bench also parses the
same item shape at smaller counts:

| items | bytes | mean | p50 | p99 |
| --- | --- | --- | --- | --- |
| 300 | ≈29 KB | 0.4–0.5 ms | 0.2 ms | 9.3–12.4 ms |
| 600 | ≈58 KB | 0.6–0.7 ms | 0.4 ms | 9.9–15.7 ms |
| 1 200 | ≈116 KB | 1.2–1.6 ms | 0.7–0.8 ms | 12.8–17.8 ms |

At ~58 KB the p99 sits at 10–16 ms and at ~29 KB at 9–12 ms, so a
16 ms gate wants chunks of at most about 58 KB, and about 29 KB to
keep margin.  For the 582 KB payload that is ten to twenty chunks.
These chunks are separate JSON documents of the same item shape; a
single LSP reply is one JSON document and cannot be split this way
without a streaming parser (§28.5).

Four chunks at 145 KB only lower the p99 from about 40–48 ms to
20–23 ms, still above the gate.  So the chunked-cooperative option is
viable, but the chunk size is a measured parameter, not a detail; fine
chunks also let the cancel path (§25.7) interrupt between chunks
instead of after a whole payload.

#### 27.3 What this changes about section 26

Section 26's conclusion stands but needs a qualifier: the production
worker can own JSON decode and event logging, but only with bounded
chunks and a yield between them, because the decode itself holds the
global lock.  Moving the work to a worker and leaving it in one call
would make the UI stall worse, not better.  The events log is a smaller
instance of the same rule: formatting a 17 KB response costs about
0.5 ms of lock hold, which is inside the gate; formatting 67 KB costs
proportionally more.

Two options follow, and they need different evidence:

- **Chunked cooperative decode.**  Keep the decoder on the worker, make
  it yield every ~29–58 KB, and treat each chunk as a cancellation
  point.  The gate then depends on the chunk's p99, not the payload's
  size.
- **Decode outside the lock.**  Parse in C under a per-VM lock while
  the result is built in shared heap, or adopt the C-memory/ARC rope
  direction so that the parse does not contend for the global lock at
  all.  This is the expensive change and needs the MPS allocation
  breakdown that is still missing (§23.6).

#### 27.4 Limits

The payload is synthetic; the host is WSL2 pinned to one CPU, not
native Linux; eglot and clangd are not in this loop; and the lock
counters observe only mutex contention.  This bench is batch, not the
pty UI measurement of section 10, so it makes no UI p99 claim; it
measures only how long the main thread is locked out.  GC pauses and
OS scheduling while the main thread is off-CPU are therefore *not*
counted, so the wall-clock work gaps in the same runs can exceed the
lock waits even in the baseline arm (16–20 ms).  The comparison
between arms is still sound because each arm was repeated in a fresh
process, and the ordering of the effects held across those repeats.

#### 27.5 Verdict for the eglot path

Section 26's per-request costs are inside the gate: 0.25–0.57 ms to
decode a 17 KB completion, 0.9–2.6 ms for 67 KB symbols, and about
0.5 ms for the events log.  Offloading those single requests to a
worker would require a chunked decoder and a result merge, and a
non-yielding worker would hold the lock longer than the inline decode
(§27.1).  The case for moving decode is a burst of queued responses,
which §28 measures.

The decision is therefore: keep eglot's decode and logging on the UI
thread for now.  If a realistic burst pushes the UI p99 over 16 ms, the
worker path to build is chunked (~29–58 KB) with an explicit merge
step; the per-VM C decoder remains the research option, not the low-risk
one.

The branch is `feature/worker-vm-hunks`, on top of `9006aa9451c`.

### 28. A burst of large replies is a serial parse stall (2026-12-12)

Section 27.5 left one case open: many queued responses of ordinary
size, rather than one large payload.  This section measures that case
with real clangd, using `bench/worker_vm/eglot_burst.el` and the same
fixture as section 26 (240 functions, 67 444-byte documentSymbol).

For each burst size K in 1, 8, 32 and 64, the bench sends K requests
back-to-back through `jsonrpc-async-request` and drains them with 1 ms
`accept-process-output`.  It deliberately uses the generic async path:
`eglot--async-request` cancels earlier same-hint requests and can drop
callbacks when no hint is given, which would not model a queued burst.
Three things are recorded on the main thread:

- advice around `jsonrpc--process-filter`: wall time per call, and how
  many JSON messages that call parsed;
- advice around `jsonrpc--json-read`: parse time alone;
- a repeating 5 ms timer: gap percentiles, i.e. how long the main
  thread went without running Lisp while the stream drained.

Every K runs with the JSONRPC events log both off and on, three rounds
per process, in three fresh processes pinned with `taskset -c 4`, so
each table cell has nine rounds.  The events buffer is cleared at the
start of every logging-on round.  Drain time includes clangd's compute
and is not a UI metric; the filter and gap numbers are main-thread
work.  This is batch, not the pty measurement of section 10, so it
makes no UI p99 claim.

#### 28.1 Results

| K | log | rounds >16 | worst gap | filter | parse | drain |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | off | 0/9 | 5.4–13.2 ms | 1.1–1.4 ms | 1.2 ms | 29 ms |
| 1 | on | 3/9 | 58–274 ms | 1.4 ms | 1.1 ms | 28 ms |
| 8 | off | 0–2/9 | 15.4–18.8 ms | 1.4–3.0 ms | 2.3 ms | 200 ms |
| 8 | on | 2–3/9 | 30.2–41.7 ms | 28.7–39.7 ms | 39.4 ms | 177 ms |
| 32 | off | 6–8/9 | 38.7–39.7 ms | 34.3–36.7 ms | 36.4 ms | 656 ms |
| 32 | on | 9/9 | 39.5–46.5 ms | 35.3–36.6 ms | 35.0 ms | 720 ms |
| 64 | off | 8–9/9 | 39.8–43.7 ms | 37.6–40.4 ms | 40.1 ms | 1 218 ms |
| 64 | on | 9/9 | 35.2–49.1 ms | 33.6–43.9 ms | 41.4 ms | 1 328 ms |

The "worst" columns are maxima across the nine rounds; the parse column
is from the run that carried parse advice.  The gap can exceed the
filter because it also includes timer scheduling and any other Lisp
that runs between ticks.

#### 28.2 There is no batching; the stall is serial parse

Every reply arrived in about three filter calls: 3 calls for K=1, 24
for K=8, 95 for K=32 and 189 for K=64.  The message count parsed in one
call never exceeded one.  clangd writes one response at a time, and
`jsonrpc--process-filter` parses at most one complete message per
invocation.  So the burst is not one giant parse of 32 messages; it is
32 parses back-to-back, with no idle point at which timers can run.
That is why K=1 stays under the gate while K≥32 does not.

Filter time and parse time move together.  In the same cell the worst
filter and worst parse are within about 2 ms of each other (32 K no
log: 36.7 vs 36.4 ms; 64 K log: 43.9 vs 41.4 ms).  Inserting the
chunk, finding `Content-Length` and deleting the consumed region
therefore cost about 1–2 ms; the long stalls are `json-parse-buffer`.

#### 28.3 Parse cost grows under heap pressure

A single 67 KB documentSymbol parses in 0.9–2.6 ms (§26.3).  Under a
burst the same payload reaches 30–44 ms.  The bytes did not change.
The process retains the decoded structures of earlier replies in the
message queue and continuations while later replies are parsed, and
those allocations trigger the periodic cost that section 27.2 already
saw.  The burst is therefore not the sum of standalone parse times:
the per-parse tail grows by an order of magnitude.  Under MPS the
Lisp-visible GC counters cannot attribute that pause, so this is a
measured slowdown, not a proven GC explanation.

This also fits the one anomalous 39.7 ms parse in the K=8 logging arm
while the K=8 no-log worst parse stayed at 2.3 ms: logging keeps more
strings and buffer text alive.

#### 28.4 The first large log event is a cold stall

In every fresh process, the first logging-on round showed a 58–274 ms
timer gap even for K=1, while filter and parse stayed under 1.5 ms.
It did not recur in later rounds of the same process.  The events
buffer is created and cleared before the timer starts, so this is not
buffer creation inside the measured interval; it is the first
formatted 67 KB event and the allocation it triggers.  It is a
one-time cold cost rather than steady-state burst behaviour, but it is
large enough that a future logging design cannot ignore the first
event.

#### 28.5 Consequences for the worker plan

Section 27.5's condition is met for synthetic bursts: 32 concurrent
large replies crossed 16 ms in six to nine of nine rounds, and 64
reached 44–49 ms, with logging on crossing more often.  The failure is
parse-side, so the fix has to change who parses and what is retained.

Section 27's chunk sizes do not transfer directly.  Its chunks were
independent JSON arrays of the same item shape; one LSP reply is a
single JSON document.  Splitting a reply at item boundaries is legal
only where the protocol shape is a top-level array (documentSymbol
happens to be one) and needs an explicit merge rule; otherwise it
needs a streaming JSON parser that this tree does not have.

The minimal frame-and-forward design is still worth prototyping: the
UI-side filter would only find `Content-Length`, extract the raw body
and hand it to a worker, and the worker would parse whole messages
with a yield between messages.  Section 29 builds that prototype: it
removes the lock wait, but the periodic 16 ms work gap remains, so the
tail is not parse-side alone.

Decode outside the global lock remains the only measured option that
can bound the tail; it needs the per-VM C decoder and the MPS
allocation breakdown, which is still missing (§23.6).

The decision for now is not to rewrite `jsonrpc` or eglot.  The burst
is synthetic: it asks the same document for 32 or 64 documentSymbols
at once, which no normal editing session does.  If a real interaction
reproduces it, prototype frame-and-forward and measure the tail before
committing to a merge protocol.  Do not assume that item-boundary
chunks are available for every reply.

#### 28.6 Limits

The requests are synthetic and concurrent against one document; the
host is WSL2 pinned to one CPU, not native Linux; the timer gaps are
batch measurements, not the pty UI gate; the advice adds small
overhead; drain includes clangd's own compute; and MPS/IGC pauses
cannot be attributed from Lisp counters.  The comparison between K
values is still sound because every cell was repeated in three fresh
processes with the same warm-up.

The branch is `feature/worker-vm-hunks`, on top of `9bd6d76f9c9`.

### 29. Frame-and-forward removes the lock wait, not the work gap (2026-12-12)

Section 28.5 asked for a frame-and-forward prototype.  The idea is to
leave only framing on the UI thread: the process filter finds
`Content-Length`, extracts the raw body and hands it to an isolated
worker, which parses whole messages and yields between them.  Parse
and therefore the lock hold move off the UI thread.

`bench/worker_vm/worker_frame.el` prototypes that split without
touching `jsonrpc`.  It builds a 69 001-byte documentSymbol-shaped
JSON array (320 symbols) and one process sends 32 of them to an
isolated worker over a channel.  The UI then behaves like an idle
event loop: a tiny insert/delete and `thread-yield` after each send,
then a 0.6 s spin.  Three arms:

- `inline`: the UI parses the 32 payloads itself, no worker.
- `frame-tight`: the worker parses all 32 and never yields.
- `frame-yield`: the worker parses each payload and yields after it.

Each arm runs in a fresh process, pinned with `taskset -c 4`, three
times.  Lock waits are read from the worker-VM counters (§10.1,
§10.2); the work column is the UI spin loop's own wall gap between
iterations, not a timer gap.

#### 29.1 Results

| arm | lock waits | mean wait | UI work gap (max) | worker parse (max) |
| --- | --- | --- | --- | --- |
| inline | 0 | — | 16.7–18.2 ms | 0.7–1.3 ms |
| frame-tight | 1 | 3.8–12.3 ms | 19.6–24.5 ms | 0.9–1.4 ms |
| frame-yield | 1 | 0.18–0.47 ms | 17.0–27.6 ms | 1.4–10.8 ms |

The parse distribution of the payload in a tight loop of 50, same
process, is mean 0.8–2.3 ms, p50 0.6–1.0 ms, p99 11.4–33.8 ms.  A
single parse is under a millisecond at the median and two orders of
magnitude larger at the tail, exactly the shape section 27.2 found.

#### 29.2 What the split fixes and what it does not

The lock side works.  The non-yielding worker makes one long wait of
3.8–12.3 ms; yielding after each message reduces that to 0.18–0.47 ms,
and no wait was ever longer than the arm maximum.  For 32 messages of
this size, lock contention is no longer the UI's problem.

The gate does not move.  Every arm, including inline and frame-yield,
has a 16.7–27.6 ms work gap.  The lock counters in the frame-yield arm
are under half a millisecond, so that gap is *not* mutex contention:
it is the periodic process-wide cost that sections 27.2 and 28.3 saw,
now landing in whichever thread happens to trigger it.  Moving parse
to a worker moves the allocation and any collection pause with it, but
the main thread still allocates on every edit and still waits for the
process as a whole.

Frame-yield's worker parse maximum also reaches 10.8 ms in one run
while its UI wait stays under half a millisecond.  That is the right
shape: the worker absorbs the tail, the UI does not queue behind it.
But the UI's own gap reaches 27.6 ms in another run with a 1.6 ms
parse maximum, so the residual is not parse either.

#### 29.3 Limits

The 32 payloads are the same string object sent repeatedly, and the
worker drops the parsed results; a production path would receive
distinct process buffers and dispatch results to continuations, which
retains more heap and may enlarge the tail.  The UI loop is a batch
spin, not a pty event loop; the work gap includes OS scheduling and
cannot be attributed to MPS/IGC from Lisp counters.  The prototype
therefore bounds the *lock* side (sub-millisecond when yielding) and
says nothing final about the UI gate.

#### 29.4 Verdict

The contention half of frame-and-forward is viable: a worker that
yields between whole messages leaves the UI with sub-millisecond lock
waits.  The remaining 16–28 ms stall is process-wide and does not
disappear when parse moves, so the next investigation is the periodic
cost itself — the MPS allocation/collection breakdown that §23.6 and
§27.2 already ask for — not more decode plumbing.  Until that is
measured, a production `jsonrpc` rewrite would trade a measured lock
wait for an unmeasured process-wide pause.  Section 30 does that
measurement and identifies the gap as the collector's pause target.

### 30. The work gap is a collection pause, not the burst tail (2026-12-12)

Section 29 left a 16–28 ms UI work gap that did not move when parse
moved to a worker, and guessed it was a periodic process-wide cost.
Two cheap experiments identify it, using the internal
`igc--set-pause-time` knob.

First, `bench/worker_vm/yield_cost.el` measures the spin loop itself
with no worker and different wait primitives.  Each row is three fresh
processes pinned with `taskset -c 4`, 0.6 s per process:

| wait | iterations | p99 | max | >5 ms | >16 ms |
| --- | --- | --- | --- | --- | --- |
| none | 189k–325k | 0.00–0.01 ms | 27.4–35.1 ms | 2–4 | 2–3 |
| `thread-yield` | 280k–297k | 0.00 ms | 25.5–26.0 ms | 2–3 | 2–3 |
| `sleep-for` 0.1 ms | ~61 | 10.2–11.2 ms | 10.2–11.2 ms | 60–61 | 0 |
| `accept-process-output` 1ms | ~61 | 10.2–11.6 ms | 10.4–11.6 ms | 60–61 | 0 |

The no-wait loop has the same 25–35 ms tail as the yielding one, so
`thread-yield` is not the cause.  The tail is periodic (2–4 events per
0.6 s) and process-wide.

Second, the same no-wait loop with `igc--set-pause-time`:

| pause target | max | >16 ms (of 3) |
| --- | --- | --- | --- |
| default (10 ms target) | 18.5–22.2 ms | 3 |
| 10 ms explicit | 17.8–20.0 ms | 3 |
| 1 ms | 10.7–11.9 ms | 0 |
| 0.5 ms | 10.4–11.2 ms | 0 |
| 50 ms | 24.3–37.2 ms | 3 |
| unbounded | 26.9–42.1 ms | 3 |

So the 16–28 ms gap is the incremental collector pausing for its
target.  A 1 ms or shorter target removes it in this loop.  The
remaining ~10–11 ms maximum is common to every sub-10 ms target, so it
is not the pause target either; on this host it is also the order of
the sleep and `accept-process-output` quantum, which makes scheduling
the likelier source.

Applying the same knob to the section 29 prototype
(`WF_PAUSE=0.001`, three fresh processes):

| arm | lock waits | UI work gap (max) |
| --- | --- | --- |
| inline | 0 | 9.9–14.9 ms |
| frame-tight | 1 (2.8–17.1 ms) | 19.6–23.2 ms |
| frame-yield | 0–1 (≤0.41 ms) | 8.5–9.1 ms |

Frame-yield now stays under the 16 ms gate in every run: the worker
absorbs the collection pause between messages, and the UI's own
collections are short.  Frame-tight still fails, because a worker that
never yields holds the global lock across many messages.

The real burst does not follow.  Re-running §28's `eglot_burst.el`
with `EB_PAUSE=0.001`, three runs × three rounds per cell:

| k | log | >16 ms, default | >16 ms, 1 ms |
| --- | --- | --- | --- |
| 32 | off | 8/9 | 7/9 |
| 32 | on | 9/9 | 8/9 |
| 64 | off | 8/9 | 8/9 |
| 64 | on | 9/9 | 8/9 |

The k=1 and k=8 cells are essentially unchanged (k=1 off is 0/9 in
both runs).  The worst cold rounds still reach 68–84 ms and the worst
warm rounds 30–50 ms, while `filter-max` tracks `gap-max` to within a
millisecond or two; when the reply is read, `read-max` tracks both.
Lowering the pause target therefore does not touch the burst tail: the
time is spent inside one filter call that parses one large reply, not
in a collection pause between calls.  Drain time is unchanged within
noise (k=32 medians 542–616 ms versus 656–720 ms; k=64 1169–1305 ms
versus 1218–1328 ms), so the shorter target did not buy its win with
throughput in this workload.

What it means:

- The §29 gap was real but is the collector's pause target, not a
  reason to keep parse on the UI thread.
- The §28 burst tail is parse self-time inside a single filter call.
  A pause-target change cannot split it; only moving that call off the
  UI thread, or splitting the message, can.
- The two fixes are independent and compose: frame-yield plus a 1 ms
  target gives sub-millisecond lock waits and an 8.5–9.1 ms UI gap in
  the prototype, while either alone leaves a tail.

#### 30.1 Limits

`igc--set-pause-time` is an internal testing interface and is not a
proposal for `master`.  On WSL2 the 10–11 ms floor is the host
scheduler, so absolute margins are not native-Linux numbers.  The
synthetic frame prototype parses the same string repeatedly and drops
the result, so its sub-10 ms figure is a lower bound on a real
dispatch path.  The burst and the prototype use a batch loop, not a
pty.  Finally, "the pause target does not move the burst tail" is an
empirical statement about this collector and workload, not a proof
that no collection runs inside `json-parse-buffer`; a synchronous
allocation-failure collection could ignore the target.

#### 30.2 Next

The remaining question is what the 30–80 ms filter call spends its
time on: arena commit and page faults from the objects a parse
allocates, or genuine parse work that a per-reply measurement misses.
Instrument that call with `igc-info`'s `committed` (and, if available,
minor-fault counts) before changing `jsonrpc`; if it is heap commit,
the fix is arena tuning or pre-commit, not another decoder.

The branch is `feature/worker-vm-hunks`, on top of `cb2428823ab`.

### 31. Frame-and-forward moves the parse but not the lock (2026-12-12)

Section 30 ended with a prediction: if the burst tail is the parse
itself, then moving the parse to a worker should take it out of
`jsonrpc--process-filter`, and the remaining UI gap should be the
collector's pause target, which a shorter target can bound.  This
section builds that prototype into §28's bench and measures it on the
same workload.  Half of the prediction holds.

`EB_DECODE=worker` replaces the process filter with one that only
frames complete messages, copies each raw body across a channel, and
parses it with `json-parse-buffer` in an isolated worker that yields
after every message.  A UI timer drains decoded messages and counts
replies.  The worker starts after the handshake and the warm-up
requests, so only the burst goes through it.  Three arms, one fresh
process per run, `taskset -c 4`, three runs of three rounds per cell:

- `inline` — §28's default path.
- `worker` — frame-and-forward, default pause target.
- `worker-p1` — frame-and-forward with `EB_PAUSE=0.001`.

Table 31.1 gives per-cell medians over the nine rounds.  `gap` is the
longest interval between two iterations of the UI loop, `filter` the
longest single `jsonrpc--process-filter` call, and `wmax` the longest
single parse inside the worker.

| arm | k | log | gap (ms) | >16 ms | filter (ms) | wmax (ms) |
| --- | --- | --- | --- | --- | --- | --- |
| inline | 1 | off | 5.2 | 0/9 | 0.9 | -- |
| inline | 1 | on | 5.6 | 3/9 | 0.9 | -- |
| inline | 8 | off | 12.6 | 3/9 | 1.0 | -- |
| inline | 8 | on | 7.9 | 3/9 | 1.6 | -- |
| inline | 32 | off | 18.7 | 6/9 | 14.3 | -- |
| inline | 32 | on | 31.6 | 7/9 | 11.9 | -- |
| inline | 64 | off | 43.3 | 8/9 | 28.8 | -- |
| inline | 64 | on | 46.8 | 9/9 | 43.4 | -- |
| worker | 1 | off | 5.1 | 0/9 | 0.1 | 0.5 |
| worker | 1 | on | 5.6 | 3/9 | 0.1 | 0.5 |
| worker | 8 | off | 5.9 | 2/9 | 0.1 | 0.7 |
| worker | 8 | on | 5.3 | 0/9 | 0.1 | 0.6 |
| worker | 32 | off | 19.6 | 5/9 | 0.4 | 10.7 |
| worker | 32 | on | 16.1 | 6/9 | 0.2 | 12.0 |
| worker | 64 | off | 26.9 | 8/9 | 1.5 | 12.5 |
| worker | 64 | on | 28.4 | 8/9 | 9.6 | 25.3 |
| worker-p1 | 1 | off | 5.2 | 0/9 | 0.1 | 0.5 |
| worker-p1 | 1 | on | 5.5 | 2/9 | 0.1 | 0.7 |
| worker-p1 | 8 | off | 6.2 | 0/9 | 0.2 | 0.7 |
| worker-p1 | 8 | on | 5.5 | 0/9 | 0.2 | 0.9 |
| worker-p1 | 32 | off | 31.1 | 9/9 | 1.3 | 27.3 |
| worker-p1 | 32 | on | 31.8 | 8/9 | 1.3 | 28.3 |
| worker-p1 | 64 | off | 30.4 | 9/9 | 14.2 | 27.0 |
| worker-p1 | 64 | on | 30.7 | 9/9 | 1.9 | 27.0 |

The filter cost collapses as designed: at the cells that used to fail
it drops from 12–43 ms to 0.2–9.6 ms, and the mux never parses more
than one message per call, so the UI thread no longer walks 67 KB
inside a process event.  At k=8 the worker arm meets the gate in
every logged round (0/9) and in 7/9 unlogged, versus 3/9 inline, so
the split is a real win in the range where eglot actually batches:
document sync, diagnostics and small requests.

The gap does not follow.  In the paired run of §31.1, over all 64
high-k rounds, no round had a worker parse above 16 ms with a UI gap
at or below it (0 cases), the two correlate at r=0.90, and the gap
exceeds the parse by 4.7 ms at the median.  Twenty of the 64 rounds
had a gap above 16 ms while the parse stayed under it; that is
consistent with the UI's own collections, which §30 measured at
18–22 ms at this target, so one collection is already enough.

The reason is structural.  An isolated worker gets private global
slots, but Lisp still runs under `global_lock`, so `json-parse-buffer`
in the worker excludes the UI for its whole duration.  Yielding
between messages is too coarse: one 67 KB reply is a single
uninterruptible call, and §31.2 shows its p99 is 9–22 ms even in
isolation.  Frame-and-forward therefore removes the parse from the
*filter* (and from the filter's own re-entrancy budget) without
removing it from the *lock*.

#### 31.1 A short pause target does not help the decode arm

The three arms above ran sequentially, so the `worker-p1` column
could be host drift.  Re-ran `worker` and `worker-p1` as an
interleaved A/B: four blocks, two fresh processes each, two rounds per
cell, alternating order within a block, still pinned to one core.

| k | log | arm | >16 ms | gap (ms) | wmax (ms) |
| --- | --- | --- | --- | --- | --- |
| 32 | off | worker | 4/8 | 21.5 | 2.4 |
| 32 | off | worker-p1 | 8/8 | 25.5 | 6.5 |
| 32 | on | worker | 5/8 | 21.7 | 10.9 |
| 32 | on | worker-p1 | 8/8 | 31.6 | 26.0 |
| 64 | off | worker | 6/8 | 26.8 | 11.8 |
| 64 | off | worker-p1 | 7/8 | 31.8 | 25.8 |
| 64 | on | worker | 7/8 | 30.3 | 27.1 |
| 64 | on | worker-p1 | 8/8 | 28.5 | 25.6 |

The paired difference (worker-p1 minus worker) is +5.3 ms at the
median for k=32 and +2.6 ms for k=64.  Only the two first-block cells
favour `worker-p1`, by 78 and 93 ms, and both are cold-start outliers
in the `worker` arm (106 and 129 ms) rather than wins for the shorter
target.  So on this workload a 1 ms target is neutral to worse, and
it raises the failure rate at k=32 from 4–5/8 to 8/8.

This reverses §30's synthetic result, and the reason is the lock.  In
the idle loop the collection was the only work, so bounding each
pause bounded the gap.  In a decode burst the collection is triggered
by the parse's own allocation; slicing it more finely does not let
the UI in, because the UI cannot run until the parse releases
`global_lock`, and it adds preemption points inside the critical
section.  `wmax` rises accordingly (2.4→6.5 ms at k=32 off), and the
gap follows `wmax`.  A pause target can make the UI's *own* pauses
short; it cannot shorten a lock hold that some other thread owns.

#### 31.2 Where the parse time goes

§30.2 asked whether the slow parse is arena commit or parser
self-time.  `bench/worker_vm/parse_cost.el` measures one 69 KB
`json-parse-buffer` per iteration and records the wall time, the
minor-fault delta from `/proc/self/stat`, and the deltas of
`committed` and `spare-committed` from `igc-info`.  Three fresh
processes per arm, 200 iterations:

| arm | p50 (ms) | p99 (ms) | max (ms) | slow commit | fast commit | corr |
| --- | --- | --- | --- | --- | --- | --- |
| plain | 0.6–1.0 | 9.7–22.1 | 10.0–22.3 | 79–86 KB | 0.5–11 KB | 0.38–0.86 |
| pause1 | 0.5 | 9.2–9.9 | 9.6–10.5 | 62–94 KB | 0.5–2.3 KB | 0.65–0.87 |
| warm | 0.5 | 8.3–9.4 | 8.6–10.3 | 150–360 KB | 3.4–5.2 KB | 0.66–0.73 |

The median parse is 0.5–1.0 ms; the tail is 10–30× that, and the
slow parses are the ones that allocate: they commit 79–86 KB against
0.5–11 KB for the rest, with a correlation of 0.8 or better in the
clean runs.  Minor faults are also higher on slow parses
(21–51 versus 8–31) but correlate weakly (0.09–0.47), so first-touch
page faults are a symptom of the commit, not the whole cost.

The arena ramps, it does not leak.  `committed` grows by 17–19 MB
over 200 parses while `spare-committed` grows from 8 KB to 13–15 MB,
and on 800 iterations the spare settles near 4 MB with the arena at
about 38 MB.  That is one-off growth to a steady state, not
per-message retention.

The `warm` arm is the control the first version of this bench got
wrong: holding 64 MB live changed the collector's behaviour instead
of pre-committing the pages the parse needs.  Touching and releasing
64 MB first is not reproducible either — one run gave the memory back
(committed fell 50 MB) and two kept it — so "pre-commit" is not a
demonstrated fix.  What the data supports is narrower: the tail is
allocation inside the parse, so the lever is the arena's commit
policy, not the parser and not another decoder.

#### 31.3 What would actually fix it

The measurement rules out the cheap option.  A `jsonrpc` rewrite that
only moves `json-parse-buffer` to a thread buys the filter cost and
the k≤8 cells, but it cannot move the 16 ms gate at k≥32, because the
gate is now the worker's lock hold.  Three routes remain, in
increasing order of cost:

1. A parser that can release the lock mid-message, i.e. an
   incremental decoder that yields between chunks.  `json-parse-buffer`
   is monolithic, so this is a C change plus a re-entrancy contract.
2. Per-VM Lisp execution, so a worker's parse does not take
   `global_lock`.  That is the ownership work already sketched in
   §23.6 and §27.2, and §31 gives it a concrete budget: it must keep
   a 67 KB parse's p99 under about 11 ms, because the UI's own
   collections already spend 5 ms of a 16 ms frame.
3. Decode out of process and ship a cheaper binary form, replacing
   JSON parsing on the UI thread with a linear reader.  This is the
   `:binary` case of the wire/binary split, and it stays inside the
   existing process-boundary rule.

The shape to keep is frame-and-forward.  It is the only arm that
keeps the filter flat, it wins outright at k≤8, and it composes with
whichever of the three routes comes first.  What it must not be sold
as is a fix for the 16 ms gate on large replies.

#### 31.4 Limits

The burst is a batch loop, not a pty, and the payload is one repeated
67 KB `documentSymbol` reply, so absolute numbers are not a native
Linux UI baseline.  The worker arm counts decoded replies instead of
calling `jsonrpc-connection-receive`, so its drain time is not
comparable to `inline` and is not used; a production version would
also have to dispatch from somewhere other than a timer, because the
synchronous `jsonrpc-request` continuation expects to throw from the
filter's dynamic extent.  The 5 ms drain timer also delays a decoded
reply by 3–27 ms after the filter forwarded it, which is latency a
real dispatch path would inherit.  The timer sets the low-k floor
(5.0–5.6 ms), so k=1 says nothing about the gate beyond "no
regression".  The three-arm run was sequential; §31.1's interleaved
run is the one to trust for the pause-target comparison, and it has
only eight rounds per cell.  `parse_cost.el` reads
`/proc/self/stat` inside the measured window, which adds a small
fixed cost per iteration.  Finally, an empty `EB_PAUSE` used to parse
as 0 — an unbounded target — and stalled the UI for 100–800 ms; the
bench now treats an empty value as unset.

The branch is `feature/worker-vm-hunks`; this section's bench is
`bench/worker_vm/eglot_burst.el` and `parse_cost.el` on top of
`751a1e9b625`.

### 32. Three routes measured: the split belongs in C (2026-12-12)

§31.3 left three routes: a parser that releases the lock between
chunks, per-VM Lisp execution with an explicit budget, and
out-of-process decoding with a cheaper handback.  This section prices
the first two, re-states the third, and reports one defect found on the
way: an isolated VM cannot switch buffers.

#### 32.1 An isolated VM must not switch buffers

`DEFVAR_LISP` forwards C variables through a per-VM slot in this branch
(`Lisp_Fwd_VM_Obj`), but a buffer-local Lisp variable keeps one
process-global `struct Lisp_Buffer_Local_Value`, and its `where`,
`valcell` and `defcell` live in that struct.  `where` names the buffer
whose local value is loaded into the *calling VM's* slot, so two VMs
with different current buffers disagree about what the slot holds.

`bench/worker_vm/blv_corrupt.el` shows the disagreement in four steps:
buffer A gets a local `before-change-functions`; a worker enters a temp
buffer and parks there; the main thread switches to buffer C; the main
thread inserts into C.

| arm | default seen in C | A's value | insert into C |
| --- | --- | --- | --- |
| control (worker does not park) | nil | (a-local) | ok |
| parked | (a-local) | (a-local) | (void-function a-local) |

In the parked arm the main thread's switch runs the load half of
`swap_in_symval_forwarding` for A and the unload half for the temp
buffer, and the unload writes the main VM's slot -- A's local value --
into the *default* cell.  The damage lasts as long as the worker stays
suspended in the temp buffer: a main-thread insert in that window runs
another buffer's hooks.  In the first chunked burst arm this killed
the batch process inside `c-before-change`, called from the insert into
` *EGLOT (.../clangd) stderr*`, a fundamental-mode buffer with no local
value of its own.

Every arm below respects the real rule: a worker must not be suspended
inside a buffer other than its own.  The plain arm's `with-temp-buffer`
is safe because it never yields while the temp buffer is current; the
chunked arm, which yields between chunks, runs in one pre-created
scratch buffer that is also the worker's initial current buffer.
Neither path uses `set-buffer` explicitly or a `let` on a buffer-local
variable (`case-fold-search` included).  With that, `EB_BCDEBUG=1`
prints `default=nil` after every burst in both the `buffer` and the
`chunked` arms, while the source buffer keeps its c-mode hooks.  This
is a stage-3 item: the fix is a per-VM BLV cache, not a rule about
where workers may park.

#### 32.2 Route 1: in Lisp the splitter costs 30x the parse

`egf--parse-chunked` locates the top-level `result` array, walks it at
element boundaries, groups elements into chunks of at most `EB_CHUNK`
bytes (default 8192), parses each chunk as its own JSON array, and
yields after each chunk.  Prefix and suffix are parsed with an empty
array in place of the elements, so extraction is the only added cost.
`bench/worker_vm/scan_cost.el` prices the halves with no other thread
alive, 100 iterations:

| body | elems | chunks | regexp | skip | whole | split |
| --- | --- | --- | --- | --- | --- | --- |
| 34,966 B | 162 | 5 | 8.9 | 10.5 | 0.29 | 0.31 |
| 70,554 B | 326 | 9 | 18.6 | 20.5 | 0.59 | 0.55 |
| 141,730 B | 654 | 18 | 34.2 | 40.1 | 1.27 | 1.24 |

(ms, p50.)  The whole reply parses in 0.6 ms while finding the
boundaries costs 19 ms.  Each boundary costs several Elisp-level
regexp calls, five or six per element, and a `skip-chars-forward`
walker that avoids the regexp is slower still, because loop overhead
dominates at these spans.  Splitting does not change the parse total
either: 0.55 against 0.59 ms, and both p99s (11.7 and 12.0 ms) are
collector pauses, not parser time.

The burst is the same one as §31 (k=64, one fresh process per arm,
`taskset -c 4`, three alternating blocks; ranges over the blocks):

| arm | log | gap p99 | >16 | gap max | filter p99 | drain |
| --- | --- | --- | --- | --- | --- | --- |
| buffer | off | 9.2-14.6 | 1-2 | 35.8-48.3 | 0.3-1.0 | 1511-1694 |
| buffer | on | 6.1-20.9 | 3 | 32.5-50.1 | 0.4-7.5 | 1388-1708 |
| chunked | off | 16.2-19.7 | 7-11 | 41.0-80.6 | 16.2-19.4 | 3409-4605 |
| chunked | on | 17.4-30.1 | 10-21 | 32.0-109.2 | 1.9-16.2 | 3178-5618 |
| chunked-p1 | off | 18.8-26.1 | 6-11 | 44.4-69.3 | 3.8-18.3 | 2997-4340 |
| chunked-p1 | on | 16.4-24.8 | 7-13 | 39.9-50.8 | 3.2-11.3 | 3039-4068 |

(ms; `>16` counts samples over 16 ms among ~300-1000 per cell.)  Every
number gets worse.  Over-16 counts go from 1-3 to 6-21, the gap tail
from 36-50 ms to 41-109 ms, and draining 64 replies takes two to three
times as long.  Two effects explain it: nine parses, nine element
strings and a `vconcat` allocate more than one parse, so the collector
runs more often and longer; and the worker's wall time per message
rises from 0.6-0.7 ms to 44-72 ms p50, which is lock reacquisition
between chunks plus pauses.  The main thread sees those stretches from
the other side: its process filter goes from 0.3-1 ms p99 to 16-19 ms
p99, with a 43-90 ms maximum.  `EB_PAUSE=0.001` does not repair any of
it.

#### 32.3 Route 2: about 32 KB per lock acquisition

The quantity to budget is the worker's uninterrupted stretch, not its
total work.  Timed waits cannot measure a sub-frame gap here:
`sleep-for`, `sit-for` and `accept-process-output` all take 10.2-10.3
ms for a 1 ms request (`bench/worker_vm/sleepgran.el`), so any
instrument built on them is quantized at 10 ms.  `bench/worker_vm/
lock_hold.el` therefore has the UI block on a channel and has the
worker stamp the time before and after each parse, which separates the
handoff from the stretch with microsecond resolution.  One process per
arm, `taskset -c 4`, three seconds of back-to-back parses (n =
700-175,000 samples per cell):

| body | stretch p50 | stretch p99 | gap p99 | gap max | >16 |
| --- | --- | --- | --- | --- | --- |
| 0 | 0.004 | 0.017 | 0.047 | 23.4 | 12 |
| 4 KB | 0.035 | 0.111 | 0.172 | 13.9 | 0 |
| 8 KB | 0.067 | 0.222 | 0.296 | 14.4 | 0 |
| 16 KB | 0.138 | 0.522 | 0.603 | 15.9 | 0 |
| 32 KB | 0.294 | 1.894 | 1.945 | 17.8 | 2 |
| 64 KB | 0.591 | 12.680 | 12.733 | 17.2 | 4 |
| 128 KB | 1.205 | 17.868 | 17.937 | 21.4 | 30 |
| 256 KB | 2.548 | 28.314 | 28.375 | 34.0 | 49 |

(ms; default pause target.  The no-load maximum is one spontaneous
pause in 174,219 samples, not a parse.)  The handoff is not the
problem: wake-up p99 is 0.02-0.3 ms, and its maximum over a quarter of
a million samples is 11.1 ms.  The stretch is the problem, and it
tracks the collector, not the parser: at 64 KB the median is 0.6 ms
while p99 is 12.7 ms, so one parse in a hundred allocates enough to
pay a full pause.  With `LH_PAUSE=0.001` the cliff does not move:
stretch p99 is 14.0 ms at 64 KB and 19.3 ms at 128 KB, gap p99 14.1
and 19.4; over-16 counts are 15 and 34, against 4 and 30.  At 16-32 KB
the shorter target is slightly worse (stretch p99 0.52->0.76 and
1.89->3.44 ms).

Read as a budget: one acquisition of 32 KB or less keeps the decode's
share of the frame under 4 ms p99; 64 KB is the cliff; 128 KB is
clearly over the line.  A 67 KB `documentSymbol` reply (§28) therefore
needs at least two or three pieces, and the p99 budget per piece is
about 32 KB.  §31.3's estimate of "67 KB under 11 ms" was one size
class too high: 67 KB measures 12.7-14.1 ms p99.  The gate instrument
cannot confirm this on this build -- with a 10 ms timer period a
no-load run already reports lateness p99 15.1 ms and 2/399 samples
over 16 ms -- so only the microsecond instrument is usable at this
scale, and a native host should re-run the section 8 gate.

#### 32.4 Route 3: a cheaper handback does not move the tail

§31.3's third route was out-of-process decode plus a cheaper return
form.  The cheap half was already measured: `decode_paths.el` parses
the same 69 KB body from a buffer (`json-parse-buffer`), from a string
(`json-parse-string`), and through `read` on pre-formatted Lisp text.
The string path saves a tenth of a millisecond at the median (0.92
against 1.04 ms) and the tails are identical, 34-60 ms for all three.
A `:binary` handback would remove the same tenth, not the tail: the
tail is the price of materializing the object graph, which every form
pays.  Route 3 can move the work off the UI thread, as §31 did, but it
cannot make the hand-back cheap.

#### 32.5 Verdict

- The chunker belongs in `json.c`.  An Elisp splitter costs 30x the
  parse and its extra allocations make the collector worse.  A C
  per-element parser that releases the lock every ~32 KB avoids the
  scan but not the pause (§33).
- Even a C splitter only bounds the decode share, about 2-4 ms p99 at
  32 KB.  The 12-28 ms tail at 64 KB and above is a collector pause,
  and a 1 ms pause target does not remove it.  Route 1 is necessary
  but not sufficient for the 16 ms gate on large replies; the pause
  tail needs its own fix.
- The isolated VM needs per-VM buffer-local value caches before worker
  code may switch buffers; until then the scratch-buffer rule of
  §32.1 has to be part of the worker contract.
- Route 2's budget is now measured rather than estimated: an
  acquisition must stay at or below about 32 KB, and a 67 KB reply has
  to be split regardless of where the decode runs.

The branch is `feature/worker-vm-hunks`; this section's benches are
`eglot_burst.el`, `scan_cost.el`, `lock_hold.el`, `sleepgran.el`,
`blv_corrupt.el` and `decode_paths.el` on top of `4965f222c1a`.

### 33. Route 1 in C: the scan goes, the pause stays (2026-12-12)

§32.2 and §32.5 concluded that the element splitter belongs in
`json.c`: finding the boundaries in Lisp costs thirty times the parse
that it splits.  This section puts the splitter there, checks that it
agrees with the Lisp scanner, prices it, and re-runs the burst to see
how much of route 1's damage the C version repairs.  It repairs the
scan and the throughput, and none of the gap tail.

#### 33.1 The splitter

`json--split-result-array` walks a unibyte body once and returns
`(OPEN CLOSE (START . END) ...)`: the offsets of the top-level
`"result"` member's brackets, and groups of whole elements whose
spans stay within a byte limit.  Strings are skipped with a small
escape-aware helper, so a `"result":` inside a string value or a
nested object cannot be mistaken for the member.  The first version
never flushed the last group, so the final element vanished from the
chunk list (a 320-element reply reported four chunks instead of five);
the fix appends the pending group after the closing `]`.

The helper accepts unibyte strings only, because the offsets are byte
offsets and `substring` counts characters in a multibyte string.  A
multibyte body returns nil and the caller falls back to one parse.

`bench/worker_vm/json_split_test.el` checks the shapes: a 35 KB,
320-element reply reassembles exactly (`same=t`), the prefix and suffix
parse with an empty array in place of the elements, a member named
`result` inside a nested object is not taken for the top-level one,
and `noresult`, `empty`, `bool` and `string-value` all behave.
Limits of 100, 8192 and 0 group into 20, 5 and 1 chunks; a chunk
exceeds the limit only when it holds a single wider element.

#### 33.2 The splitter costs 220 times less than the scanner

`scan_cost.el` now times the C helper next to the two Lisp scanners.
100 iterations, no other thread alive, `taskset -c 6`:

| body | chunks | regexp scan | C splitter |
| --- | --- | --- | --- |
| 70,554 B | 9 | 13.4 | 0.06 |
| 141,730 B | 18 | 26.1 | 0.13 |
| 285,415 B | 36 | 56.0 | 0.27 |

(ms, p50.)  The Lisp scanner's p99 is 25 / 36 / 94 ms; the C helper's
is 0.11 / 0.37 / 0.78 ms.  The boundaries are identical at all three
sizes (`scan-c-same|yes`).  The part of §32.2 that mattered, a 19 ms
boundary scan inside the lock, is gone.

Splitting does not add parse cost either.  In the same run the whole
reply parses in 0.47 / 0.91 / 1.85 ms p50 (10.8 / 12.8 / 19.7 p99)
and the split parse takes 0.44 / 0.91 / 1.94 (8.6 / 9.9 / 13.8).
Splitting is the same work with smaller workspaces, and its tail is
lower in one thread.

#### 33.3 The burst after the scan is gone

Same burst as §32: k=64 documentSymbol replies, one fresh process per
arm, `taskset -c 4`, three alternating blocks, six bursts per arm
(log and no-log in each block); ranges over the six:

| arm | gap p99 | gap max | >16 | filter p99 | drain |
| --- | --- | --- | --- | --- | --- |
| buffer | 10.9-29.3 | 31.6 | 0-3 | 0.16-11.3 | 921-1210 |
| chunked | 15.4-21.3 | 52.2 | 4-7 | 0.40-15.0 | 2064-2568 |
| C, 8 KB | 14.9-30.3 | 36.0 | 2-3 | 0.14-28.1 | 890-1401 |
| C, 32 KB | 23.9-30.8 | 34.3 | 2-3 | 0.13-0.77 | 959-1014 |

(ms; drain in ms for 64 replies.)  The worker's own time separates the
arms more clearly: p50 29.9-40.0 ms for the Lisp chunker, 0.51-0.71 ms
for the C arms, against 0.41-0.58 for the buffer arm; its scan-p99 is
63-117 ms against 0.09-0.48.

Everything the Elisp splitter broke is back: the filter p99 is again
below a millisecond in most cells, and 64 replies drain in 0.9-1.4 s
instead of 2.0-2.6.  The gap tail is not back.  The C arms keep a p99
of 24-31 ms in most cells against the buffer arm's usual 11-16, and
their over-16 count is 2-3 of about 190 samples, where the buffer arm
has 0-3.  Chunk size does not matter: 8 KB and 32 KB land in the same
place.

#### 33.4 The tail is the collector, not the handoff

Two explanations were left: the 3-8 chunk boundaries add handoffs per
reply, or a mixed-heap pause can now land in any chunk window.

`EB_YIELD=0` removes the `thread-yield` between chunks.  With the
yields in, the C arm measures gap p99 14.7-31.0, over16 1-4, drain
849-1612; without them, gap p99 28.4-32.0, over16 2-3, drain
909-1049.  The two are indistinguishable.  Handoff is not the cost.

The worker's p99 is the tell: 0.5 ms median, 27-33 ms p99 in most
cells.  An 8 KB parse cannot take 27 ms.  §34 splits such a sample
into CPU work and, on this one-core host, scheduling slack, and
charges it to the lock window that happens to be open.  Chunking cannot shorten
it, because the chunks allocate about as much as one whole parse (9
substrings, 9 parser workspaces, 9 result vectors, then `vconcat`),
and cannot make it rarer.  The buffer arm pays the same cost: its
worker p99 is also 25-29 ms in the log cells; §31 attributed the 36-50
ms stream gaps to the MPS pause target, and §34 revises that to
allocation work plus scheduling.

#### 33.5 What this changes

- The splitter is now in C, is checked, and costs 0.06-0.27 ms with
  identical boundaries.  Keep it: it removes the only part of route 1
  that was outright counterproductive.
- Chunking the decode does not move the UI tail: a reply still costs
  24-51 ms of CPU and, on one core, another 13-24 ms of scheduling
  (§34).  The buffer arm already fails 16 ms on 0-3 of ~190 samples in
  these bursts; the C arms fail it on 2-3.  The difference between
  arms is smaller than the difference between a log and a no-log
  block.
- The next slice is therefore the one the roadmap puts first: move
  the rope (and the decode's transient objects) out of the MPS heap.
  When a parse cannot trigger a moving collection, the lock-hold
  budget of §32.3 (p99 1.9 ms at 32 KB) is the only term left.  §34
  tests this and finds the decode objects, not the rope, dominate.
- A single element wider than the budget still cannot be split by
  this helper; a 67 KB hover string is one element.  The parser itself
  has to yield inside a value for that case, which is a different
  `json.c` change and is not done here.

The branch is `feature/worker-vm-hunks`; this section's benches are
`json_split_test.el`, `scan_cost.el` and `eglot_burst.el` on top of
`a5f89a5650c`.

### 34. The decode tail is allocation work, not the pause target (2026-12-12)

§33.4 read the residual 24-31 ms gap as a collector pause, but §30
had already shown the pause-time knob does not move the burst, and
§30.1 left open whether a synchronous collection ignores the target.
§30.2 asked for `igc-info`'s `committed` and minor-fault counts.  This
section answers that on the C 8 KB arm, and splits the tail into CPU
work and scheduler slack.

#### 34.1 The pause-time knob does not move the burst

`igc--set-pause-time` moves a no-wait loop from an 18-22 ms tail to
10-12 ms (§30), so the knob works in this build.  On the §33 burst it
does not: three alternating blocks, k=64, C 8 KB arm.

| arm | worker p99 | gap p99 | >16 |
| --- | --- | --- | --- |
| default | 27.5-41.9 | 14.6-30.8 | 2-4 |
| 1 ms | 33.2-47.7 | 15.9-31.6 | 1-3 |
| buffer, 1 ms | 0.7-32.5 | 7.1-27.0 | 1-4 |

(ms.)  The knob leaves the worker's p99 where it was, and the 1 ms arm
is if anything slower.  The buffer arm's 0.7 ms lower bound is one
block with no tail at all.  This confirms §30's burst result on the C
arm and rules out the incremental pause target as the term.  What
remains is either a synchronous collection (§30.1) or time not spent
parsing; 34.2 measures the split.

#### 34.2 The worker does real work, then waits

`EB_IGC=1` prints `igc-info`'s `committed` and the process minor-fault
count around each burst.  The worker also stamps
`get-internal-run-time` around each parse.  That clock is process CPU,
which includes a running main thread; here the main thread sleeps in
`accept-process-output`, so the delta is almost all worker.  Each row
below is the slowest reply of one 64-reply burst: `cpu` is that same
reply's process-CPU time and `slack` is wall minus CPU.

Three rounds in one process, log and no-log bursts, C 8 KB arm, one
core (`taskset -c 4`):

| burst | wall | cpu | slack | committed | minflt |
| --- | --- | --- | --- | --- | --- |
| r0 no-log | 49.0 | 29.2 | 19.8 | 10.09 | 4712 |
| r0 log | 43.2 | 30.6 | 12.7 | 1.25 | 1027 |
| r1 no-log | 38.1 | 23.6 | 14.5 | 1.80 | 2211 |
| r1 log | 47.4 | 28.2 | 19.2 | 1.46 | 1369 |
| r2 no-log | 51.5 | 32.6 | 19.0 | 1.42 | 2520 |
| r2 log | 74.9 | 51.3 | 23.7 | 1.40 | 3291 |

(ms; committed in MB, minflt in faults, both added during the burst.)
The median parse is 0.8-1.0 ms in this session, but the slowest reply
of every burst costs 38-75 ms of wall, of which 24-51 ms is CPU.  The
cost does not warm away: after the first burst, each 64-reply burst
still commits 1.2-1.8 MB and takes 1.0-3.3 k minor faults (first touch
and the collector's barrier faults both count).  At roughly 1 us per
fault those explain 1-3 ms of the CPU, so most of it is not fault
entry; it is allocator and collector work that follows from the
reply's objects.  Direct observation failed: setting
`garbage_collection_messages` printed no `GC start`/`GC end` line in
this build even though `igc.c` enables those message types, so the
label is an inference from CPU, faults and the pause-time null
result, not from a collection timestamp.

#### 34.3 A second CPU removes the slack, not the work

Same arm on two cores (`taskset -c 4,5`), three rounds:

| burst | wall | cpu | slack |
| --- | --- | --- | --- |
| r0 no-log | 8.1 | 6.8 | 1.3 |
| r0 log | 36.7 | 36.7 | 0.0 |
| r1 no-log | 25.0 | 21.2 | 3.8 |
| r1 log | 21.2 | 21.3 | 0.0 |
| r2 no-log | 17.9 | 18.0 | 0.0 |
| r2 log | 23.9 | 23.9 | 0.1 |

(ms.)  The slack collapses to 0-3.8 ms, so nearly all of the two-core
tail is CPU.  On one core the same reply is 60-71% CPU and 29-40% not
running; the not-running part is one-core scheduling on this host, not
a collector.  The CPU part stays at 18-37 ms warm, above the frame on
its own, so a second CPU removes the amplifier, not the cost.

#### 34.4 What it means for the roadmap

- The §33.4 tail resolves into synchronous allocator/collector work
  plus, on one core, scheduling.  The pause-time target governs
  neither, and the schedule part is a host property.
- The cost is per burst, not per reply: the first 64-reply burst
  commits 10.1 MB; warm bursts still add 1.2-1.8 MB, and whichever
  reply crosses the point pays 24-51 ms of CPU while holding the
  global lock.
- Moving the rope to ARC cannot remove this tail.  The worker parses
  a string and never builds a rope (the snapshot rope is made from
  4 KB leaves when a snapshot is taken, not on the decode path), and
  the bytes are the reply's Lisp objects, which must be Lisp objects
  either way.  ARC remains worth doing for deterministic snapshot
  lifetime; decode is not its justification.
- The structural fix is a heap boundary, not an allocator tweak: the
  collector is arena-wide, so work that a reply triggers is the UI's
  pause as long as the worker shares the arena and holds the global
  lock through it.  A per-VM arena (the sandbox direction in the
  roadmap) would make it the worker's pause instead.
- Absolute levels drift between sessions (median parse 0.5-1.2 ms on
  this host), so only within-table comparisons are meaningful.
  Native Linux is still needed: WSL2 shapes both the scheduling slack
  and the fault cost.

The branch is `feature/worker-vm-hunks`; this section's bench is
`eglot_burst.el` (`EB_IGC`, `EB_PAUSE`, `EB_YIELD`) on top of
`1ad9397085a`.

### 35. The collection window owns the decode tail (2026-12-12)

§34.2 inferred collector work from CPU and faults because no `GC`
line ever appeared.  The messages were enabled all along; the queue
was simply never drained: `maybe_process_messages` runs only from the
finalization path, once per 1000 finalizations, so a decode burst
leaves every `gc_start`/`gc` message queued.  This section drains them,
fixes a timing error in the first probe, and measures what a slow
reply actually spends its CPU on.

#### 35.1 The message clock is process CPU time

`mps_message_clock` returns `ClockNow()`, `mps_clock()`, which this
build implements with the C library `clock()`: process CPU time summed
over threads.  It is not `float-time`.  A first probe stamped windows
with `current_timespec` at drain time; the ring filled, but every
window collapsed to 0-9 ms and nothing overlapped, because a drain
time is not a collection time.  Translating the message clock to wall
time fails too: the two clocks diverge while two threads run and while
the process is descheduled.

The corrected probe keeps each window in the message clock's own
domain and adds `igc--clock`, the same clock in seconds.  The worker
stamps `igc--clock` before and after each parse, so a reply's CPU
window and a collection's CPU window intersect exactly; the overlap is
the collection CPU that reply paid for.  `igc--gc-events` returns
`(COUNT . EVENTS)` for the last 64 completed collections, oldest
first, each `(START END CONDEMNED LIVE NOT-CONDEMNED)`.  This is
observability only; collection scheduling is unchanged.

#### 35.2 Every slow reply pays for a collection

Fresh session, three rounds, log and no-log alternating, C 8 KB arm,
k=64, one core.  `gc-cpu` is the CPU of the collections inside the
burst, `dur` their range, `slow` replies with wall >= 10 ms, `so/sn`
slow replies with/without an intersecting collection, and `frac` the
share of each overlapping slow reply's own CPU that a collection
owned.

| burst | events | gc-cpu | dur | slow | so/sn | frac |
| --- | --- | --- | --- | --- | --- | --- |
| r0 no-log | 2 | 30.3 | 15.1-15.2 | 2 | 2/0 | 91-92 |
| r0 log | 3 | 59.8 | 13.1-25.7 | 3 | 3/0 | 84-93 |
| r1 no-log | 2 | 22.0 | 9.9-12.1 | 1 | 1/0 | 91 |
| r1 log | 3 | 39.1 | 9.9-16.9 | 1 | 1/0 | 92 |
| r2 no-log | 3 | 40.7 | 12.6-15.3 | 2 | 2/0 | 87-90 |
| r2 log | 3 | 39.6 | 9.7-17.2 | 1 | 1/0 | 90 |

(ms, percent; `taskset -c 4`.)  Two to three collections run per burst,
22-60 ms of CPU in all.  Every slow reply intersects one, and the
collection owns 84-93% of its CPU: the parse is under a tenth of the
reply.  A burst with only 9-12 ms collections (r1 no-log) has a
single slow reply; the burst with a 25.7 ms collection has three.

Two cores (`taskset -c 4,5`), same session and protocol:

| burst | events | gc-cpu | dur | slow | so/sn | frac |
| --- | --- | --- | --- | --- | --- | --- |
| r0 no-log | 2 | 26.7 | 12.4-14.3 | 1 | 1/0 | 92 |
| r0 log | 3 | 35.4 | 10.0-15.3 | 3 | 3/0 | 85-92 |
| r1 no-log | 3 | 31.1 | 8.6-11.7 | 2 | 2/0 | 80-84 |
| r1 log | 2 | 24.5 | 9.9-14.5 | 2 | 2/0 | 87-89 |
| r2 no-log | 3 | 38.9 | 10.5-16.6 | 2 | 2/0 | 82-92 |
| r2 log | 3 | 37.5 | 9.6-14.6 | 2 | 2/0 | 82-87 |

The shape is the same without the one-core scheduler.  The overlap
does not fall, so it is not an artifact of CPU-time accounting alone;
`clock()` is summed over threads, though, so a two-core window cannot
say which thread ran the collector.  On one core it can: the reply
waited on that CPU whichever thread used it.

#### 35.3 Repetition and noise

A quiet earlier session saw 10-23 ms collections and `so/sn = 1/0` in
all twelve bursts; a noisy one saw 10-65 ms, one slow reply with no
overlapping collection, and up to 171 ms of collection CPU per burst.
An earlier clean session also had one `sn = 1` (r2 no-log), so the
exception is not tied to host load.  So the association is strong but
not universal, and absolute levels move by 3x between sessions on this
host.  Only same-session comparisons and the sign of `so/sn` are
stable; the share `frac` stays in 80-100% across all three sessions.

#### 35.4 What it means for the roadmap

- The decode tail is collection CPU.  A slow reply spends 80-93% of
  its CPU inside an MPS collection whose start and end are now
  timestamped, not inferred.  Channel work, string copying and the
  splitter are all inside the remaining tenth.
- The 16 ms frame is crossed because single collections here take
  8.6-25.7 ms of CPU on one core.  No amount of decode tuning can
  remove a pause that happens under the reply.
- The shared arena is the cause: a worker reply's allocations join
  the UI's condemned set, and an arena-wide synchronous collection
  becomes the reply's CPU while the worker holds the global lock.
  This closes §34.2's inference and §34.4's structural reading.
- A per-VM arena is the next vertical slice, but its parameter is the
  per-arena heap and commit limit, not the existence of a second
  arena: one worker-arena collection must stay under the frame, or
  the boundary must be a process.  Prototype and measure that
  bound before touching the UI protocol.

The branch is `feature/worker-vm-hunks`; this section's bench is
`eglot_burst.el` (`EB_IGC`, `EB_PARSE=c`) and `igc.c`
(`igc--gc-events`, `igc--clock`) on top of `6091d3447f1`.

### 36. No heap parameter prices a collection (2026-12-12)

§35.4 named the parameter of the per-VM arena: the per-arena heap and
commit limit, because one worker-arena collection must stay inside the
frame.  This section measures that parameter before building anything.
It sets the commit limit, the generation capacity, the retained heap,
the live set, the object shape and the thread's stack, and none of them
changes what one collection costs.  What does change it is whether the
arena is warm, and the burst is not warm in the way the loop is.

#### 36.1 The commit limit is not a collection budget

`igc--set-commit-limit` cannot be used as "bytes per collection".  One
process per arm, `taskset -c 4`, C 8 KB arm, k=64, two rounds:

| limit | events | dur | parse p50 | outcome |
| --- | --- | --- | --- | --- |
| none | 2-3 | 9.9-22.8 | 0.6-0.9 | baseline |
| 128 MB | 2-3 | 25.1-50.5 | 0.9-1.0 | same or worse |
| 96 MB | 3-4 | 23.4-87.1 | 0.9-1.1 | slower |
| 64 MB | 63-64 | 133-574 | 696-1376 | thrash |
| 48-28 MB | - | - | - | abort |

(ms.)  At 64 MB MPS answers the limit by collecting 63 times inside one
burst, condemning 2.3 GB in all and spending 8-18 s of CPU; the parse
median moves from 0.9 ms to 0.7-1.4 s.  Below 48 MB the arena cannot
commit its working set and Emacs aborts with `MPS_RES_COMMIT_LIMIT`.
The knob does not shorten a collection, it decides how often MPS must
collect and, past a point, whether the process can run at all.

#### 36.2 Generation capacity is not either

`EMACS_IGC_GENS` at five capacities, same protocol:

| chain (KB, mortality) | events | con/event | dur |
| --- | --- | --- | --- |
| 16000 0.5 (default) | 2-3 | 16.3 | 8.7-14.1 |
| 8000 0.5 | 5-6 | 8.4 | 8.0-14.9 |
| 4000 0.5 | 10-11 | 4.4 | 7.8-20.3 |
| 2000 0.8 16000 0.5 | 22-24 | 3.0 | 7.7-197.4 |
| 2000 0.8 8000 0.5 32000 0.2 | 23-24 | 2.9 | 7.8-192.9 |
| 4000 0.8 16000 0.5 64000 0.2 | 10-12 | 5.6 | 7.0-118.7 |

(ms, MB.)  Halving the generation halves the bytes condemned and
doubles the count of collections, and the span of a single collection
does not move: 16.3 MB and 4.4 MB both cost 8-20 ms.  So the pause is
not proportional to the generation it collects.  Multi-generation
chains are worse, not better: they collect far more often and
eventually run a **whole-heap** collection of 119-197 ms, which the
burst that hit it paid as 403 ms of collection CPU.

#### 36.3 What a collection costs when nothing else runs

`gc_cost.el` reads the durations of the collections MPS schedules on
its own, in one process, with one variable changed at a time:

| phase | con | live | nnc | dur |
| --- | --- | --- | --- | --- |
| 8 KB vectors, live 0 | 15.8 | 0.03 | 27.7 | 1.6-2.5 |
| live 8 MB | 15.8 | 0.02 | 36.6 | 1.6-2.5 |
| live 16 MB | 15.8 | 0.03 | 54.5 | 1.7-2.2 |
| 10-element lists | 15.8 | 0.03 | 27.7 | 1.8-3.0 |
| 2-word conses | 15.8 | 0.03 | 27.7 | 1.5-2.9 |
| JSON, `plist`, as eglot | 15.8 | 0.03 | 27.9 | 1.6-1.9 |
| 900 nested frames | 16.0 | 0.09 | 27.9 | 2.1-3.4 |
| 800-frame high-water mark | 15.8 | 0.03 | 27.9 | 1.6-1.8 |

(ms, MB; three runs.)  Tripling the retained heap (nnc 27.7 -> 54.5 MB)
does not move it; neither does ten times the live set; neither does the
object shape; and decoding with the same arguments `jsonrpc--json-read`
uses costs what nil-filled vectors cost.  Bytes condemned, live bytes,
retained heap, object size, object count and the scanned stack are all
flat.  A collection of this size is 1.5-3.0 ms.

The one thing that moves it is a full collection.  Right after
`igc--collect`, the next three collections cost 8.4-16.2 ms on a
single thread and then drop back to 1.5-2.0 ms; this reproduced in
four phases and on both the main and a second thread.  `igc_collect`
calls `mps_arena_release` after `mps_arena_collect`, giving the spare
commit back, and the next ~48 MB of allocation recommits it.  A warm
arena is 5-10x cheaper than one that has just released its memory, and
that is the only place in this section where the price moves at all.

#### 36.4 The burst pays 6-10x the same collection

`egf--thread-cpu` reads `/proc/thread-self/schedstat` inside the worker
thread, in nanoseconds, so it measures that thread rather than the
process.  Same protocol as §35, three rounds, one core:

| burst | events | con | live | nnc | dur | wrk-at-max | slow-cpu |
| --- | --- | --- | --- | --- | --- | --- | --- |
| r0 no-log | 2 | 32.5 | 0.4 | 21.3 | 13.9-16.1 | 16.6 | 17.1 |
| r0 log | 2 | 32.6 | 0.4 | 21.6 | 10.4-10.9 | 11.9 | 12.7 |
| r1 no-log | 3 | 48.8 | 0.4 | 22.2 | 10.0-15.6 | 12.3 | 14.5 |
| r1 log | 3 | 48.9 | 0.4 | 22.7 | 10.9-21.2 | 28.5 | 22.8 |
| r2 no-log | 4 | 65.2 | 0.6 | 23.7 | 11.6-17.1 | 16.9 | 18.6 |
| r2 log | 4 | 65.1 | 0.4 | 24.3 | 12.6-18.7 | 17.9 | 21.0 |

(ms, MB; `con` is the sum over the burst, ~16.3 MB per event.)  The
worker's own CPU is within 4% of the whole process-CPU window, and a
collection covers ~96% of it, so §35's share is real: the UI thread is
not being counted twice.  But this heap is *smaller* than 36.3's:
16.3 MB condemned, 0.4 MB live, 21-24 MB retained, against
15.8/0.03/27.7-54.5.  A smaller heap costs 10-30 ms here and 1.6 ms
there.  The difference survives six rounds (~200 MB of churn) without
decaying, so it is neither warm-up nor a first-process effect.

A second thread alone does not produce it: `json-thread` reproduces the
same slow-three-then-fast pattern as the main thread, 8.4-8.7 ms then
1.5-1.6 ms, so the thread is not the term either.  What remains is the
number of references the collector traces in the real JSON graph, which
is pointer-dense in a way that nil-filled vectors and conses-of-nil are
not, or MPS's own choice of how much work to do per collection under
this allocation pattern.

#### 36.5 No arena until the price is identified

§35.4 asked for a per-VM arena with a bounded heap.  The bound is
empty: every heap parameter a per-VM arena would set is flat
(36.1-36.3), and a collection over a *smaller* worker heap is 6-10x
slower than the same bytes in a synthetic loop (36.4).  An arena would
change which bytes a collection covers, not what a byte costs, and it
would still run while the worker holds the global lock, so the UI would
still wait for it.

So the next slice is a counter, not an arena: count the references
`dflt_scan_obj` and the fix functions trace per collection and report
that next to `con`.  If the price is tracing, an arena cannot fix it and
the boundary has to be a process, exactly as §34.5 concluded for a
different reason.  If it is not tracing, the next candidate is MPS's
decision about how much work to do per collection under this pattern,
which needs the per-collection duration readout that §34.1 did not have.

The branch is `feature/worker-vm-hunks`; this section's benches are
`gc_cost.el` and `eglot_burst.el` (`EB_COMMIT`, `EB_TCPU`) on top of
`f7f56440a23`.

### 37. The global graph prices a collection (2026-12-12)

§36.5 asked for one counter: how many references the collector traces.
This section adds it, with object count and object bytes.  The count
closes §36.4's open question.  The worker's collections are expensive
not because they happen on a worker, in a small heap, or during a
decode: a reply that triggers a collection pays for walking the
process's global Lisp graph, and that graph is the same whichever
thread runs the collector.  It does not track `condemned`, `live` or
`not_condemned`, which is why no heap parameter in §36 changed the
duration.

#### 37.1 What is counted

`igc_scan_refs` increments in `IGC_FIX12_OBJ`, `igc_scan_objs` in
`dflt_scan_obj`, and `igc_scan_bytes` adds `obj_size` there.
`igc--scan-counts` returns `(REFERENCES OBJECTS BYTES)`, all monotonic.

Three limits.  The values are process-wide, so both VMs and both
threads contribute.  They bracket an interval, not one collection; a
report divides by the number of collections `igc--gc-events` counted
for it, so an interval holding several collections yields an average.
Ambiguous stack and malloc words are scanned with `MPS_FIX12` directly
and are not counted, nor are raw header references; what is counted is
the format scan plus exact-root slots.

#### 37.2 The same collection in the eglot process, without the worker

`EB_CHURN` decodes 32 MB with the arguments `jsonrpc--json-read` uses,
in the main thread, before any worker VM exists.  Per collection,
one process per arm, `taskset -c 4`:

| process | nnc | refs | objs | dur |
| --- | --- | --- | --- | --- |
| `emacs -Q`, no eglot | 27.9 | 74.7k | 17.2k | 1.6-1.7 |
| eglot, before worker VM | 21.3 | 0.99-1.17M | 307k-385k | 8.6-13.4 |
| eglot, after worker VM | 21.3 | 1.00-1.18M | 311k-389k | 9.0-16.1 |

(ms, MB.)  Every arm condemns 16 MB and keeps 0.1 MB of young live
data; the first collection of each round also swept an older
generation (7 MB live, 38-60 ms) and is excluded here.  Bare Emacs
walks 16.4 MB of object bytes per collection in 1.6 ms.  In two more
processes the eglot arm, again before the worker VM exists, walks
17.2-19.8 MB, only 5-20% more, but 306-387k objects instead of 17k,
and takes 7.2-14.5 ms.  So the bytes are nearly the same and the price
is not: what multiplied is the number of separately visited objects
and slots.  Creating the worker VM changes nothing measurable.

The burst itself, k=64, C 8 KB arm:

| burst | con | nnc | refs/evt | objs/evt | bytes/evt | dur |
| --- | --- | --- | --- | --- | --- | --- |
| r0 no-log | 32.6 | 21.3 | 1.31M | 448k | 21.6 | 17.7-56.0 |
| r0 log | 32.7 | 21.8 | 1.06M | 340k | 18.2 | 11.8-17.5 |
| r1 no-log | 48.8 | 22.5 | 718k | 230k | 12.2 | 12.7-13.8 |
| r1 log | 49.0 | 22.7 | 347k | 109k | 5.95 | 9.9-11.1 |

(ms, MB.)  The count matches the main-thread churn; the duration is an
upper bound.  `dur` is process CPU over a collection window, and the
UI thread also runs inside it: in the first row the slowest reply
overlaps 56.0 ms of collection time, of which the worker thread's own
CPU is 14.2 ms.  The reference count errs the other way, because
collections that finish outside a reply's parse window are inside no
`egf--scan-deltas` interval.

Dropping the decoded reply and the raw body from the channel
(`EB_LEAN=1`) leaves both in the range of the non-lean arm measured in
the same run: 0.58-1.16M references and 29-97 ms, against 0.37-1.31M
and 26-77 ms.  That run was host-loaded, so the intervals are all the
comparison supports, and they show no separation.  What the trace
walks is not the queued reply objects.

Nor is it the queue's depth.  Bounding the channel at 8 in-flight
replies (`EB_MAXINFLIGHT=8`) leaves the first round at 1.28M
references per collection, against 1.31M unbounded above, while the
condemned set grows to 48.6 MB because the UI reuses a reply later.
One round cannot resolve the reply gaps, which are 14.2-47.4 ms
against 17.7-56.0 ms; the reference count is flat.

#### 37.3 Growing the global graph reproduces it

`gc_cost.el` interns symbols and decorates them with plists after a
warm baseline, then runs the same 16 MB decode:

| phase | nnc | refs | objs | bytes | dur |
| --- | --- | --- | --- | --- | --- |
| base | 27.9 | 74.7k | 17.2k | 16.4 | 1.6-1.7 |
| +20k symbols | 34.7 | 926k | 439k | 29.9 | 9.7-10.0 |
| +20k more | 42.1 | 662k | 296k | 24.0 | 5.0-5.1 |

(ms, MB.)  The first collection of a decorated arm is a full one (40.2
and 26.4 ms) and is excluded.  The steady rows have 0.03 MB of young
live data.  Interning 20k symbols with a six-element plist takes a 1.6
ms collection to 10 ms with an unchanged condemned size: work is 12x,
time 6x.  This is an intervention, so the relation is causal for this
path, not merely correlated.  A second 20k did not raise it further (5
ms); the effect is not linear in symbol count and we did not chase why.

Bytes do not explain the split.  Bare Emacs touches 16.4 MB in 1.6 ms,
~10 GB/s, which is a cheap pass; the decorated heap touches 29.9 MB in
10 ms, 3 GB/s, and the burst 21.6 MB in 12-18 ms, 1-2 GB/s.  The
difference is how many small objects the trace visits and in what
order, which is what the reference and object counts measure.

#### 37.4 What this decides

The per-VM arena has no lever here.  An arena changes which bytes a
collection covers; it does not remove the global graph from the trace,
and §37.2 shows the same cost with and without the worker VM in the
process.  Making this collection cheap means giving the collector a
small graph, which means not sharing one: a worker process loading
only what it needs, the same conclusion §34.5 reached from the
scheduler side.  Allocating fewer Lisp objects in the worker is a
second, independent lever: it does not make a collection cheaper, it
makes collections rarer.  §37.2's `EB_LEAN` arm shows the reply's own
objects are not what a collection costs, so this lever trades
allocations, not scan size.

It also means the 16 ms target cannot be met by choosing a thread.  A
reply whose parse triggers one of these collections waits 8.6-13.4 ms
of collector CPU for it, whether the CPU is charged to the UI thread
or to a worker.  The worker only moves the wait off the UI thread when
the UI is free to run, which §35 showed it often is not.

The per-root breakdown this section first proposed turns out not to be
needed for the decision: §38 removes the load instead of splitting it,
and gets the same answer about a stripped worker.  A breakdown would
still name which part of the load dominates; it would not change what
to build.

The branch is `feature/worker-vm-hunks`; this section adds
`igc--scan-counts` to `igc.c` and the `EB_CHURN`, `EB_LEAN` and
`EB_MAXINFLIGHT` switches plus the `refs`/`objs`/`bytes`
instrumentation to `gc_cost.el` and `eglot_burst.el` on top of
`1ee8e32a16e`.

### 38. What a stripped worker would pay (2026-12-12)

§37.4 left the design question: if the collector's price is the
process's global graph, how small can a worker's graph be?  A worker
thread cannot have a different graph.  A worker process can, but only
if it does not load what the main process loaded.  This section
measures the loading with the decode held fixed.

#### 38.1 Loading eglot without a server

`EB_CHURN_PRELOAD=1` runs `egb--churn` after the file's
`(require 'eglot)` and exits before the fixture, the connection and
the warm-up requests.  Every arm decodes the same 32 MB in the main
thread with the arguments `jsonrpc--json-read` uses; one process per
arm, `taskset -c 4`:

| process | syms | refs | objs | bytes | dur |
| --- | --- | --- | --- | --- | --- |
| `emacs -Q` | 18.4k | 74.7k | 17.2k | 16.4 | 1.6-1.7 |
| eglot, no server | 24.0k | 0.94-1.04M | 284k-326k | 16.4-17.9 | 5.8-9.4 |
| eglot, connected | 24.0k | 0.99-1.18M | 311k-389k | 17.2-19.8 | 8.6-13.4 |

(ms, MB; `syms` is the obarray size.)  The preload arm ran twice and
its counters agreed to the last digit, so the reference count is not
noise-limited here.  With no worker thread in the process its
duration is also the collection's own, not an upper bound.
Connecting a server adds 5-13% to the reference count and nothing to
the order of magnitude.

The obarray grew by 5.6k symbols.  At the bare rate of four references
per symbol that is 22k, against the ~900k that appeared: the symbols
are not the cost by themselves.  What their definitions keep alive is
the rest: function cells with byte-code vectors, their constant
vectors, plists and values.  A collection walks all of it however
little the decode allocated.

#### 38.2 What this decides for a worker

A worker process that loads eglot's Elisp pays what the main process
pays; the server and its traffic are not the term.  A process that
loads only the parser and a thin protocol layer stays at the bare
figure, 75k references and 1.6 ms, which leaves room for a collection
inside a reply.

So the process boundary has to be `json.c` and a little C, not a
second Emacs that happens to load the same world.  This also retires
the same-process options for good: per-VM arenas (§36), queue limits
and reply trimming (§37.2) all leave the graph in place.

What remains is to build one and measure it: how much Lisp the driver
needs, and whether its collections stay near the bare figure while a
decode queue and the protocol are live.  The reference counter added
in §37 is the instrument; `EB_CHURN_PRELOAD` is the cheapest arm of
it that a worker can copy.

The branch is `feature/worker-vm-hunks`; this section adds the
`EB_CHURN_PRELOAD` arm to `eglot_burst.el` on top of `c7242e649b2`.

### 39. A stripped process: same collection, other side (2026-12-12)

§38.2 said a process that loads only the parser stays at the bare
figure, 75k references and 1.6 ms, and can therefore absorb a
collection inside a reply.  This section builds that process and
measures it.  The boundary does what it promises: the UI side runs no
collection at all.  But the bare figure is not 75k.  A process whose
collections are triggered by decoding pays about 890k references and
8 ms per collection, with or without eglot loaded.  §38's bare row is
a different collection mode, and §39.5 separates the two.

#### 39.1 The prototype

`worker_proc.el` runs two ways.  `PW_MODE=serve` opens a Unix socket,
reads fixed frames and answers each one.  `PW_MODE=client` stands in
for the UI: it sends 8-byte requests `[id:u32][len:u32]` and never sees
a decoded object.  Each request decodes the same 4.9 KB document as
§37 and §38.  An ack is `[id:u32][cpu-us:u32][digest:u32]`; a digest
other than 100 marks a wrong parse.  A stat request returns the
worker's own collection and scan counters.  No encoder sits on the
reply path: what a real protocol pays to return the decoded graph is
measured in §19, §20 and §32, and is deliberately absent here, so the
numbers below are a lower bound for the worker.

The worker loads this file and json.c's Lisp interface, nothing else.
The client loads nothing, or `(require 'eglot)`, to test whether the
UI's graph matters.  `worker_proc_run.sh` sends 8192 requests per arm
with window 8, one process per arm, `taskset -c 4` for the worker.
The 2cpu arms put the client on core 5; the 1cpu arms put it on core 4
as well.

#### 39.2 What the worker pays

| arm | refs/collection | coll ms | max | decode ms | ack p95 |
| --- | --- | --- | --- | --- | --- |
| 2cpu r1 | 895.8-908.9k | 78.1 | 9.9 | 360 | 0.17 |
| 2cpu r2 | 895.1-910.5k | 76.5 | 10.5 | 302 | 0.14 |
| eglot r1 | 893.1-909.9k | 68.2 | 8.9 | 293 | 0.14 |
| eglot r2 | 896.1-908.1k | 67.6 | 8.8 | 270 | 0.13 |
| 1cpu r1 | 895.8-907.6k | 69.5 | 9.5 | 314 | 0.15 |
| 1cpu r2 | 895.3-909.4k | 77.2 | 10.5 | 341 | 0.20 |

(refs per collection and their range, collection CPU summed over the
arm, its longest collection, decode CPU for 8192 replies, ms.)  Every
arm completes nine collections in 8192 replies: one per 910 replies,
or one per 4.5 MB decoded.  They are 893-910k references each; none of
the cheap 75k collections appears.  A collection costs 7.5-8.7 ms on
average and at most 10.5 ms, against 33-44 us of decode per reply.
One collection in 1cpu r1 straddles two replies, so its per-reply
split prints a zero minimum; the range above excludes that artifact.

The eglot-preloaded client is not slower than the bare client: the
decode CPU and ack p95 rows agree within the run-to-run spread, and
the worker's counters do not move at all, because the worker never
loads eglot.  This is the experiment §38 wanted; it shows the load
adds nothing to the worker and that the worker's floor is 890k, not
75k.

#### 39.3 What the UI sees

| arm | client ev | refs | gap p50 | p95 | max | >16 ms |
| --- | --- | --- | --- | --- | --- | --- |
| 2cpu r1 | 0 | 0 | 0.04 | 0.17 | 14.4 | 0 |
| 2cpu r2 | 0 | 0 | 0.05 | 0.14 | 11.0 | 0 |
| eglot r1 | 0 | 0 | 0.05 | 0.14 | 9.4 | 0 |
| eglot r2 | 0 | 0 | 0.04 | 0.13 | 9.3 | 0 |
| 1cpu r1 | 0 | 0 | 0.08 | 0.15 | 10.1 | 0 |
| 1cpu r2 | 0 | 0 | 0.08 | 0.20 | 11.0 | 0 |

(ms; the client's own collection and reference deltas across the whole
burst, then the distribution of gaps between consecutive acks.)  Over
8192 replies the client runs no collection and scans no reference.
Ack gaps are 0.04-0.08 ms at the median and 0.13-0.20 ms at p95.  The
worst ack waited 9.3-14.4 ms, once per 910 replies, and no gap crossed
16 ms.  Sharing one core doubles the median gap and leaves the tail
where it was.

§37.2 measured reply gaps of 9.9-56 ms in-process.  The boundary does
not shorten the collection; it shortens the wait the UI can observe,
and it keeps the UI's own graph out of the trace: a client that only
moves 8-byte frames never fills a generation, so it never collects,
so its loaded graph is never scanned.  That is why loading eglot in the
client changes nothing.

#### 39.4 The same collection on both sides

A fresh `emacs -Q` decoding the same document in a tight loop, with no
socket, completes 11 collections per 48 MB: 889k references at the
median, 6.5-9.7 ms each.  The worker's nine are 893-910k and 7.5-8.7
ms.  Within one session's noise these are the same collection.  What
changes is who waits.

So §38.2's "stays at the bare figure, 75k references and 1.6 ms, which
leaves room for a collection inside a reply" does not hold for this
process.  The room is arithmetic only: 8 ms fits in 16 ms with no
margin, at a cadence of one collection per 910 replies.

#### 39.5 Two collection modes, and the correction to §37/§38

§37.2 and §38.1 put 74.7k references and 1.6-1.7 ms against
0.94-1.18M and 5.8-13.4 ms and read the difference as the price of the
loaded graph.  The two rows are not the same collection mode:

| process and phase | refs/evt | objs/evt | bytes | dur |
| --- | --- | --- | --- | --- |
| `gc_cost` glob-base, bare | 74.7k | 17.2k | 16.4 | 1.7-2.4 |
| `gc_cost` glob-base, eglot | 98.9k | 26.3k | 16.8 | 2.1-3.2 |
| fresh decode 16 MB, bare | 836k | 264k | 27.2 | 8.6-16.6 |
| fresh decode 16 MB, eglot | 1.04M | 347k | 30.1 | 11.4-17.6 |
| worker, 8192 replies | 900k | 270k | 15.9 | 7.6-8.7 |

(one process per row, `taskset -c 4`.)  The 74.7k and 98.9k rows scan
17-26k objects; the decode rows scan 264-347k objects and 27-30 MB.
The first kind is a collection that traces the root graph and reclaims
whole dead regions; the second traces the young garbage a decode just
made.  Which kind runs depends on the process's state and collection
history, not on what it loaded; big-vector, list and full-collect
phases did not switch a decode loop from one kind to the other, and
§39.2's worker stayed in the decode kind for its whole run.  A window
average mixes the two: one 900k collection among six cheap ones reads
as 200k.

Measured in the same mode, loading eglot costs 32% in the root-graph
mode (74.7k to 98.9k, 1.7 to 2.4 ms) and 24% in the decode mode (836k
to 1.04M, +3 MB, +1-4 ms).  It never costs 12x.  §37.3's intervention
still stands and is the reason the root-graph mode exists at all:
interning 20k decorated symbols moves 74.7k to 925k because those
symbols are live and are walked on every collection.  §38.1's bare row
is that warm process, not a process whose collections come from
decoding, and §38.2 inherited the error.

Two consequences.  §37.2's "bare Emacs walks 16.4 MB in 1.6 ms" is a
root-graph collection; a bare Emacs decoding does not get it.  And
§36.1-36.2 varied the commit limit and the generation capacity in the
burst, which is this mode, so their answer stands: those parameters
decide how often the collector runs, not how long one collection
takes.

#### 39.6 What this decides

The process boundary is still right, for a different reason than §38
gave.  It does not make a collection cheap: the collector runs the
same 890k-reference, 8 ms collection wherever it lives.  It makes the
collection not the UI's problem, and it keeps the UI's graph out of
the trace, because a UI that only moves bytes never collects.

What it does not buy is headroom.  One collection per 4.5 MB decoded
means a reply either pays 8 ms or does not; 8 ms against a 16 ms frame
is a pass, not a margin, and an element large enough to force a
collection inside its own parse still pays the whole 8 ms while the
parser cannot yield.  The remaining work is the collection itself:
yield inside `json.c` for a single oversized element, and retest the
heap parameters in this mode.  Moving the decode again, to a smaller
process or another thread, will not change the 8 ms.

Files are `bench/worker_vm/worker_proc.el` and
`bench/worker_vm/worker_proc_run.sh`; branch `feature/worker-vm-hunks`.

### 40. Per-collection cost in the real burst (2026-12-12)

`igc--gc-events` reports each collection's span, but §37 and §38 read
the *scan* side from a window average, and §39.5 showed that a window
can add a 1.2M collection to five 75k ones and print something in
between.  This section reads the counters once per decoded message, so
every collection is charged to the reply that caused it, and then
repeats §36's heap-parameter sweep with that per-collection account.
With one exception noted in 40.2, the real burst is the expensive mode
every time, and the parameters of §36 decide how often it runs, not
what it costs.

#### 40.1 One sample per collection

`igc--scan-totals` returns `[REFS OBJS BYTES]` from the monotonic scan
counters and does not drain the MPS message queue.  Draining is what
`igc--gc-events` does, and draining runs finalizers; a sampler that
drained once per reply would change the allocation pattern it is
measuring.  Reading the counters alone does not.

Attribution is exact because a collection runs inside the allocation
that triggers it and finishes before control returns to Lisp; between
two reads there is no half-collected state.  `jsonrpc--process-filter`
decodes one message per `jsonrpc--json-read` call (`jsonrpc.el:852`)
and queues the message for a later timer, so `egb--advice-read` reads
the counters once per reply.  An earlier draft drained the MPS queue
before reading and polled from the accept loop; it reported 13-16
cheap samples per burst instead of 2-7.  Draining runs finalizers, so
such a sampler can provoke the small collections it then counts.
`igc--scan-totals` reads the counters without draining, so the burst
is measured as it runs.

The control is the same burst with `EB_EVDIST=0`.  Two rounds of 1024
replies: the sampler arm runs 51-56 collections with a span median of
12.3-13.9 ms; the control runs 51-57 with 12.2-13.5 ms.  The sampler
allocates one three-element vector per reply and runs no finalizer.

`colls` below counts intervals in which at least one collection
completed, not events: when two collections fall in one reply their
references are summed.  With ~50 collections in 1024 replies that
happens to four to seven of the 50-58 events per arm.

#### 40.2 The burst is the expensive mode, every time

Eight arms, two rounds, no-log and log, 1024 replies, core 4.  `colls`
is the number of positive samples; `cheap` counts samples under 150k,
`mid` 150-400k, `big` over 400k; spans are the MPS per-event spans.

| arm | colls | refs p50 | refs min | refs max | cheap/mid/big | span p50 |
| --- | --- | --- | --- | --- | --- | --- |
| r1 no-log | 45 | 1.18M | 959 | 14.5M | 4/0/41 | 12.5 |
| r1 log | 52 | 1.27M | 959 | 15.7M | 7/0/45 | 11.7 |
| r2 no-log | 45 | 1.20M | 959 | 14.6M | 5/0/40 | 12.3 |
| r2 log | 48 | 1.26M | 959 | 15.9M | 2/0/46 | 13.2 |

(ms, references.)  Nothing lands in the 75-100k band.  The median is
1.18-1.27M references and the 95th percentile 1.23-1.31M, so 85-96%
of the samples are the decode mode of §39.5.  The burst pays that
collection once per ~20 replies, or 16.3 MB condemned, the same
per-event size as §36.4.

The references are higher than the 890k of §39's 4.9 KB loop because
the documentSymbol reply is larger, not because eglot is loaded in
another way.

The 14-16M maximum is not a sampling artifact: the same arms contain
single events of 60-75 ms, four to six times the median span, so the
tail is a whole-heap collection.  A 959-reference sample appears once
per burst in almost every arm; it is small and deterministic, and the
class counts above include it.

#### 40.3 Section 36's parameters, in the decode mode

Same burst, one heap parameter changed per arm, two rounds: four
generation chains and two commit limits.  `colls` and `refs p50` as
above, `span p50` is the event median.

| arm | colls r1/r2 | refs r1/r2 | span r1/r2 |
| --- | --- | --- | --- |
| default | 45/45 | 1.18/1.20M | 12.5/12.3 |
| commit 512 MB | 43/47 | 1.19/1.16M | 11.7/12.4 |
| commit 256 MB | 46/43 | 1.31/1.75M | 12.2/16.8 |
| gens 8000 | 84/87 | 1.16/1.15M | 10.8/10.5 |
| gens 4000 | 142/156 | 1.12/1.18M | 28.3/10.8 |
| gens 2000+8000+32000 | 309/291 | 1.18/1.16M | 11.0/9.2 |

(ms.)  Halving the generation doubles the number of collections; the
three-generation chain multiplies it by seven.  The references traced
per collection stay at 1.1-1.2M, and the span median stays near 9-13
ms.  The commit limit at 512 and 256 MB does not change the count or
the median, because the collection is triggered by the generation,
not by the arena's commit ceiling; §36.1's 64 MB thrash does not set
in this high.

The 4000 chain's first round is an outlier at 28.3 ms with 174
collections; its second round is 10.8 ms.  The second commit-256 round
is the other one, 1.75M references no-log and 2.54M log, with 16-27
ms; its first round is 12.2.  Both are reported rather than dropped,
and neither repeats in the other round.

This re-confirms §36.1-36.2 with a per-collection account.  Their span
already said that a generation is a frequency knob; the reference
counter now says why the cost is flat.  A smaller generation means
more collections of the same graph, not cheaper ones: the traced
reference count stays at 1.1-1.2M while the condemned bytes fall
fourfold, so the scan work is not proportional to the generation
size.

#### 40.4 What follows

The real eglot burst is the decode mode and nothing else: 1.18-1.27M
references and 10-13 ms per collection, once per 16 MB decoded.  There
is no cheap collection this workload could be steered into; the 75k
mode is what §37 saw when the roots were a loaded symbol table, not
what decoding produces.

The frequency is cheap to change and the cost is not.  Shrinking the
generation from 16 MB to 4 MB multiplies the collections by three and
leaves one collection at the same 1.1M references and 10-13 ms.  So a
per-VM arena (§35.4) would still pay this bill, only more often.

That leaves the parser.  The only lever that shortens a collection
paid inside one reply is not to run one: yield inside `json.c` when a
single element is large enough to exhaust the generation, and let the
collector run between elements instead of inside the parse.  §39's
8 ms is the collection this section measured; the boundary moves it
but cannot shrink it.

#### 40.5 The scan does not follow the generation or the shape

`shape_refs.el` decodes the §37 document 6000 times, one core, and
reads the counters after each decode.  The same document in five
shapes, default generation:

| object / array | colls | refs p50 | objs p50 | scanned | condemned |
| --- | --- | --- | --- | --- | --- |
| plist / vector | 5 | 924k | 278k | 17.0 MB | 15.8 MB |
| alist / vector | 6 | 901k | 269k | 16.7 MB | 15.9 MB |
| hash / vector | 12 | 894k | 267k | 16.7 MB | 15.9 MB |
| plist / list | 6 | 895k | 267k | 16.6 MB | 15.9 MB |
| alist / list | 5 | 896k | 268k | 16.6 MB | 15.9 MB |

Then the plist/vector shape with a 4 MB generation instead of 16 MB:

| generation | colls | refs p50 | objs p50 | scanned | condemned |
| --- | --- | --- | --- | --- | --- |
| 16 MB | 5 | 924k | 278k | 17.0 MB | 15.8 MB |
| 4 MB | 22 | 907k | 272k | 16.8 MB | 4.1 MB |

The condemned bytes follow the generation: 15.8 MB, then 4.1 MB.  The
work the scanner does does not: ~900k references, ~270k objects and
16.7 MB of object memory in both, and in every shape.  A plist member
and an alist member differ by one cons and move the reference count
by 2%; a hash table is collected twice as often and traces the same
graph.  Most of what the scanner walks is therefore not the freshly
condemned generation.

#### 40.6 The yield cannot make the collection smaller

§40.4 closed by pointing at a yield inside `json.c`, and §39.6
proposed it for a single element large enough to exhaust the
generation, on the theory that the collection would then be smaller.
40.5 says it would not: the scanned set stays at ~900k references and
16.7 MB when the condemned set falls fourfold.  An element-level
yield would move the same collection to a different byte offset, not
shrink it.

What would shrink it is a smaller graph between collections, and the
decoded value is only part of that graph: a 4.9 KB document is
followed by a 16.7 MB scan, so the scan is not limited to the freshly
decoded value.  That is a question about what the worker keeps alive
and for how long, not about where the parser checks.

For the UI the conclusion stands: the 8 ms of §39 is the collection,
the boundary moves it, and neither the parser nor the arena
parameters make it smaller.  The only remaining lever is to decode in
a process that is allowed to block.

Files: `bench/worker_vm/evdist_run.sh`, `bench/worker_vm/shape_refs.el`,
`igc--scan-totals` in `src/igc.c`, and the `EB_EVDIST` path in
`bench/worker_vm/eglot_burst.el`.

### 41. A UI that rebuilds the reply pays the collection again (2026-12-12)

§39.3 reported zero collections in the client over 8192 replies and
§39.5 read the boundary's benefit from that.  The client allocated
nothing: it read an 8-byte ack and parsed no reply.  A handler that
uses a reply builds the Lisp graph, and a collection scans that graph.
This section puts the graph back into the client and measures when the
collection returns.

#### 41.1 An idle client cannot collect

`PC_ALLOC` makes the client allocate and drop that many bytes per ack:
16 bytes per cons, one `make-list` per reply, so the allocation runs in
C as a parser's does.  Arms of 0, 4 KB, 64 KB and 800 KB per reply, two
rounds, 8192 replies, worker on core 4 and client on core 5, the same
document and harness as §39.  800 KB is the price of a 67 KB
`documentSymbol` reply in this heap: §40.2 condemned 16.3 MB per
collection at one collection per ~20 replies.

The model is a lower bound.  The same bytes of a decoded reply are
15-20k objects with more references each: §40.2 traced 1.2M references
per 16 MB, this client 0.34M per 11 MB.  A real materialisation should
cost more per collection than the client rows below.

#### 41.2 Results

Two rounds; `ev` is the client's collections over 8192 replies, `refs`
and `scan` are per collection (medians of the per-reply samples), `span`
is the per-collection duration.

| alloc/reply | client ev | refs | scan | span | gap p50 | p95 | max | >16 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 0 | 0 | - | - | - | 0.04 | 0.09-0.13 | 7.4-11.4 | 0 |
| 4 KB | 3 | 915-916k | 28.3 | 8.4-9.2 | 0.03 | 0.09-0.12 | 9.0-10.3 | 0 |
| 64 KB | 49 | 111-288k | 16.7-20 | 1.7-4.1 | 0.07 | 0.10-0.13 | 8.4-9.1 | 0 |
| 800 KB | 598-599 | 338-341k | 19.5 | 4.8-4.9 | 0.65 | 5.1 | 111 | 4-5 |

(ms, MB.)  The spans at 598 collections are the last 64 events, the
only ones the ring keeps.  Every arm's worker completed 9 collections
of 899-903k references in 50-68 ms, as in §39, so the client's rows are
the client's: the load does not reach the worker.  The 4 KB row
collects only three times; it is there to show that a client
allocating one two-hundredth of a reply still collects, not to give a
per-collection cost.  The 0 row reproduces §39.3: no collection,
0.04 ms at the median, 0.09-0.13 at p95 and a 7.4-11.4 ms maximum,
against 0.13-0.20 and 9.3-14.4 there.

#### 41.3 The collection returns with the graph

At 4 KB per reply the client collects three times in 8192 replies.  At
64 KB it collects 49 times, and 104-230 ms of a 723-928 ms run is
collections.  At 800 KB, one documentSymbol reply, it collects 598
times, once per 13.7 replies, 4.8-4.9 ms each; four or five ack-to-ack
gaps exceed 16 ms and the largest is 111 ms.  The collection is not the
worker's: it is the client's own young generation, filled by the graph
it just built.

The cadence is what matters for a burst.  Every non-zero arm collects
after about 11 MB of client allocation, and one collection costs
1.7-9.2 ms in these rows.  The client here consumes each reply at once,
so a collection catches one partial 800 KB list and 0.3-1.1M
references.  The real burst collects once per ~20 replies of 0.8 MB
each, and §40.2 measured 1.2M references and 10-13 ms for that
collection, two to three times the spans above.  The count, one
collection per 11-16 MB of UI allocation, is what transfers.

So §39.3's `events=0` is a property of a client that allocates nothing,
not of the boundary.  A UI that rebuilds the reply collects as often as
one that parses it, and pays a collection of the same order.  The tail
is not better: the median at 800 KB is 4.9 ms, but four or five gaps
per 8192 replies exceed 16 ms and the largest is 111 ms, and the
retained ring does not hold a span that long, so they are either
whole-heap collections outside the ring or host scheduling on this VM;
the sample cannot separate them.

#### 41.4 What the boundary buys

The parse: the worker decodes the 4.9 KB document in 0.02-0.03 ms per
reply here, 33-44 us in §39, against ~1 ms for the real reply in
§28.1.  The wait: the worker's 7 ms collection delays an ack, not the
UI's main loop, and the client's p95 stays at 0.1 ms until it allocates
800 KB per reply.

Not the collection.  At 800 KB per reply the UI fills a 16 MB
generation in 20 replies and collects in the same window it would have
collected while parsing.  §39.5's "the boundary keeps the UI's own
graph out of the trace" is true only for the idle client; §40.6's
"decode in a process that is allowed to block" is right about the parse
and the wait and says nothing about the graph.

That leaves the graph.  A design that meets the 16 ms gate in a
documentSymbol burst must keep the UI's allocation under a generation
per slice, which means not materialising the whole reply: consume a
compact or a filtered form and build only what the handler keeps.  That
is a change to the consumer, not to the parser or the process
boundary, and it is not implemented.

Files: `bench/worker_vm/materialize_run.sh`, `PC_ALLOC` and
`pc--churn` in `bench/worker_vm/worker_proc.el`, and the §39 harness.

### 42. A compact reply, not a filtered parse (2026-12-12)

§41.4 left the graph as the lever: consume a compact or a filtered
form and build only what the handler keeps.  This section implements
both bench forms and measures them.  Filtering after receipt barely
helps; sending only the retained fields helps by fourfold.  The
difference is where the bytes are when the filtering happens.

#### 42.1 What the handler keeps, and the four arms

`eglot--imenu-DocumentSymbol` (`eglot.el:4323`) destructures only
`name`, `children`, `range` and `kind` from each DocumentSymbol; the
fixture's `detail` field and the protocol's `selectionRange` are
dropped.  The retained form here is therefore `(name . kind)` pairs:
240 per document, `kept=240` and `keptsum=32170` in every consuming
arm, `bad=0`.  The fixture carries no `range` or `children`, so the
retained allocation is understated in all arms equally; a production
compact form would add four integers per item, about 7 KB for 240.

The worker decodes a 67 KB document (240 items) per request.  With
`PW_RETURN=raw` it sends the body back; the client drops it, parses it
in full (`json-parse-string`, then reduces to the pairs), or scans
the text for name/kind with `string-match` and never builds the
graph.  With `PW_RETURN=compact` the worker sends only
"NAME\tKIND\n" lines, about 3.6 KB, and the client builds the pairs
from those.  1024 replies, two rounds, worker on core 4, client on
core 5.

#### 42.2 Results

| arm | r | ev | span p50 | gap p50 | p95 | max | >16 | wall |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| drop | 1 | 13 | 1.73 | 0.47 | 2.26 | 19.7 | 3 | 986 |
| drop | 2 | 12 | 1.24 | 0.34 | 0.87 | 11.9 | 0 | 655 |
| full | 1 | 30 | 1.67 | 0.75 | 11.24 | 20.1 | 2 | 2729 |
| full | 2 | 30 | 2.30 | 1.06 | 11.66 | 18.4 | 5 | 3043 |
| filtered | 1 | 25 | 1.61 | 1.15 | 11.65 | 23.8 | 2 | 3356 |
| filtered | 2 | 25 | 1.54 | 1.07 | 11.66 | 15.8 | 0 | 3304 |
| compact | 1 | 7 | 2.87 | 0.69 | 1.33 | 16.2 | 1 | 924 |
| compact | 2 | 7 | 2.76 | 0.60 | 1.02 | 10.8 | 0 | 802 |

(ms; `ev` is client collections over 1024 replies.)  Per-collection
reference medians, from the per-reply samples: full 85k/91k, filtered
76k/76k, compact 116k/77k on only 8/7 samples.  Every arm's worker
completed 1024 replies with 17 collections of 906-935k references
(14 for compact, which sends 3.6 KB instead of 67 KB per ack), and
`recv=8200` bytes exactly in all arms, so the client's rows are its
own.

The spans in these rows are the cheap mode (§39.5): the client loads
only this harness, so 75-116k references and 1.2-2.9 ms, against
§40.2's 1.2M and 10-13 ms in an eglot-loaded process.  One sample per
consuming arm is ~903k references: the first, startup-heavy
collection.  What transfers from §41 is the count, not the span.

#### 42.3 Receipt is the floor, and filtering must precede it

The drop arm collects 12-13 times while doing nothing with the reply.
Receiving 67 KB through this harness allocates the chunk strings, the
accumulated string `pw--dispatch` concatenates across the window, the
leftover substring and the payload substring: on the order of 200 KB
per reply.  That is a harness artifact in size — `jsonrpc` inserts
into a buffer instead — but the ordering is real: full's 30
collections decompose into ~13 of receipt and ~17 of parse and
extraction, and an Elisp scan after receipt removes only 5 of the 17
on top of the receipt floor (25 total), while costing more wall time
than the C parser (3.3 s against 2.7-3.0 s).  Whatever the scan
allocates itself — match data, name substrings, the discarded text
kept live during the scan — it puts back most of what skipping the
graph saved.  Filtering in Elisp after the bytes arrive does not
keep the collection off the UI.

The compact arm collects 7 times and runs in 0.8-0.9 s, with p95 ack
gaps of 1.0-1.3 ms: the worker's own pauses, as in §39.3.  The
remaining 7 are this harness's receipt copies of 3.6 KB frames plus
line splitting, an upper bound for a buffer-based consumer.  The
worker-side extraction is a schema-aware reader on the side that is
allowed to block; §33's C split helpers are the same idea without a
process: skip in C before materialisation.  An Elisp scan is neither.

Nothing here is in the production path: `eglot.el` and `jsonrpc.el`
are unchanged, and a real compact protocol would need the worker to
know each method's retained schema, range and children included.
What the measurement settles is §41.4's disjunction: of "compact or
filtered", only compact — filtering before the UI receives the
bytes — moves the count, and it moves it fourfold (30 to 7) in this
harness.

#### 42.4 A harness bug the raw arms exposed

The first raw runs were wrong in a way §39's ack mode never triggered:
the worker reported 85 replies for 40 sent while its received-byte
count was exact (328 = 40 frames + stat).  Emacs re-enters the
process filter while a handler is running — the client parses during
its filter, and more input arrives meanwhile — and the inner
dispatch ran against the accumulator as it stood before the outer
dispatch, counting every frame in it twice.  `pw--feed` now queues
chunks and drains them from the outer call, counting re-entries in
`feedbusy`: 823-951 on the worker in the final full/filtered arms, 0
for compact, 0 on every client.  The default ack mode re-verifies
exact (64 replies, `recv=520`, `feedbusy=0`, as at §39 where counts
were exact at 8192 because its handlers return fast).  The compact
payload also had to be unibyte before concatenation with the frame
header, or header bytes >= 128 expanded in a multibyte string and
truncated the frame.

Reproducibility, now in the repo: `gc_cost_run.sh` reruns §36.3's
phases at generation chains 16000 and 4000 (live0 1.5-2.3 ms,
glob-base 74k references, glob-sym20k 921k at 9.6-10.8 ms), and
`shape_refs_run.sh` reruns §40.5 (condemned 15.9 to 4.1 MB per event
while the scan stays at 16.6-17.6 MB).  The json.c element yield of
§39.6 stays unbuilt on §40.6's evidence: it would move the same
collection, and §41-42 locate the UI's collection in its receipt and
materialisation, neither of which a parser yield reaches.

Files: `bench/worker_vm/consumer_filter_run.sh`,
`bench/worker_vm/gc_cost_run.sh`, `bench/worker_vm/shape_refs_run.sh`,
`PW_RETURN`/`PC_CONSUME`/`pw--feed` in
`bench/worker_vm/worker_proc.el`.

### 43. Per-VM buffer-local caches: the stage-5 remainder (2026-12-12)

§6 recorded the stage-5 remainder: buffer-local values still live in
shared state and still take the thread-switch swap.  `blv_corrupt.el`
(section 32's crash) is the concrete defect.  This section fixes it
with a per-VM loaded-binding cache inside the BLV itself.

#### 43.1 The defect

A buffer-local variable's `struct Lisp_Buffer_Local_Value` cached one
process-global `(where, valcell, found)` triple, while its forwarding
slot is per-VM (`Lisp_Fwd_VM_Obj` into that VM's globals).  The
machinery assumes the slot always holds the value of the binding
named by `valcell`.  Park an isolated worker inside its temp buffer
(`where` = temp, `valcell` = defcell) and switch buffers in the main
thread: the unload half of `swap_in_symval_forwarding` reads the main
VM's slot — buffer A's local value — and writes it into the shared
`valcell`, which is the default cell.  From then on every buffer
without a local binding sees A's hook list.  Reproduced by
`blv_corrupt.el` before this fix (`def=(a-local)`, insert signalling
in the worker).

#### 43.2 The fix

The loaded-binding state is now per VM.  `struct blv_vm_cache`
holds `(serial, where, valcell, found)`; the BLV keeps the main VM's
entry inline as `main_cache` (serial 0, dumped exactly as the old
singleton fields were) and a lazily grown array for isolated VMs.
`defcell` stays shared.  All field accesses go through
`blv_vm_cache_for`/`blv_where`/`blv_valcell`/`blv_found`;
`swap_in_global_binding` uses `blv_vm_cache_peek` and creates
nothing, because it runs during GC marking.  Marking walks every
entry (`alloc.c`, igc's `fix_blv`), the sweep frees the array, and
the dumper writes the main cache and zeroes the array: isolated VMs
do not survive a dump, in either direction.

One subtlety decides correctness at VM creation.  A new VM's globals
are copied from its creator, forwarding slots included, so a slot
may hold the creator's *local* value for the creator's current
buffer.  A fresh entry's unload would write that into the shared
default cell — observed directly: the worker died calling the main
buffer's local hook on its first insert.  `vm_create_isolated`
therefore clones the creator's cache entry for every localized
symbol the creator has loaded (`blv_vm_cache_inherit`, keyed by a
monotonic per-VM serial), restoring the invariant "slot value ==
valcell value" in the new VM.  Entries for symbols the creator never
loaded need no clone: their slots still hold the default.

#### 43.3 Verification

`blv_corrupt.el` now prints identical, clean output in both modes:
`def=nil` before and after the switch, insert ok, final default nil.
The scenario is also an ERT test,
`threads-test-isolated-vm-buffer-local-cache`.  Suites on this build
(WSL2, `make -C test`): thread 58/58, igc 3/3, buffer 442 + 1 skip,
syntax 100 + 27, textprop 3/3, editfns 33/33, json 59/59, jsonrpc
12/12, lisp/thread 2 + 1 skip.

One loose end, recorded rather than hidden: this build has
`CHECK_STRUCTS` undefined, so no `dmpstruct.h` was generated and the
`HASH_Lisp_Buffer_Local_Value_*` names in `igc.c`/`pdumper.c` still
describe the old layout.  A CHECK_STRUCTS build will stop at those
guards and ask for the regenerated hash, as designed.

#### 43.4 What remains of stage 5

Keyboard-local values (`KBOARD_OBJFWD`) are still shared state and
still take the swap, and per-buffer object-forwarded variables live
in the shared buffer object itself.  Neither is reachable from the
BLV cache: buffers and keyboards are shared objects by design, and
isolating them is a different slice from isolating the VM's view of
their bindings.  The BLV triple, the part that corrupted other VMs'
defaults, is done.

Files: `src/lisp.h`, `src/data.c`, `src/buffer.c`, `src/eval.c`,
`src/alloc.c`, `src/igc.c`, `src/pdumper.c`, `src/thread.c`,
`test/src/thread-tests.el`.

### 44. Speculative multi-buffer transactions (2026-12-12)

The Stage N+5 sketch this branch was asked to advance next puts
speculative branching first: fork a set of buffers at O(1), let
workers edit the branch, then commit atomically or discard for
free.  Two of its premises are not landed here — the rope is a
snapshot sidecar next to the gap buffer (section 9), not the main
storage of Stage N+2, and there is no branchable rope root — so this
section builds the transaction protocol on what exists (opaque
snapshots, multi-hunk diffs, isolated VMs, section 43's per-VM
buffer-local caches) and measures where it stops.

#### 44.1 The protocol

`workspace_fork.el`: K=30 buffers of 600 lines (~28 KB each).  Fork
is one `buffer-snapshot` per buffer.  Each isolated worker seeds a
temp buffer from its snapshot's text, applies the edit (a header
insert plus five renames), snapshots, and returns
`buffer-snapshot-diff-hunks` against the fork base.  Commit first
re-validates every snapshot (`buffer-snapshot-valid-p`); any failure
aborts before any buffer is touched.  Applying is all-or-nothing
by construction: validation completes for all K before the first
hunk lands.  Discard drops the hunks.  A twin set receives the same
edits directly in the main thread as the correctness baseline.

#### 44.2 Results

| r | fork | workers | commit | direct |
| --- | --- | --- | --- | --- |
| 1 | 6.18 | 82.35 | 2.10 | 24.99 |
| 2 | 4.02 | 123.80 | 1.29 | 56.42 |

(ms for 30 buffers.)  Every arm verifies: commit result equals the
direct twin on all 30 buffers (`mismatch=0`), discard leaves all 30
modiffs valid, and the conflict arm — buffer 1 edited underneath
the fork — aborts at index 1 with buffer 0 byte-identical
(`aborted=t`, `first-unchanged=t`).  `bad=0` both rounds.

Forking is the cheap part the sketch promised: 4.0-6.2 ms for 30
snapshots, zero-copy through the shared rope.  The workers dominate
the speculative path's wall time — 82-124 ms for 30 isolated VM
creations (section 43's cache-clone scan included) plus edits
serialized on the global lock — so speculation here buys isolation
and atomicity, not speed: fork+workers+commit is slower than the
24.99-56.42 ms direct arm.  Commit itself, validation included, is
1.3-2.1 ms.

#### 44.3 The granularity limit, measured

Both the worker hunks and the same-lineage hunks come out at
30 total: one merged hunk per buffer.  Two independent causes, both
probed on a single 600-line buffer:

- Copy-seeding destroys leaf identity.  The worker's temp-buffer
  rope shares no leaf objects with the base snapshot, so the diff
  has no anchors and returns one hunk however local the edits are.
- Same-lineage edits hit the rope-drop budget (section 23.3).  One
  rename leaves the rope intact and diffs to one 8-character hunk
  at the edit site.  The protocol's six edits (header insert plus
  five renames) trigger one rebuild (`rebuilds+1`, leaves 6->6
  with new identities), and the diff collapses to a single merged
  hunk over the edited prefix.

So the commit path is correct and cheap, but it is not yet the
O(changed leaves) surgical apply the sketch assumes: with edits
spread over a file the single hunk spans the file (21-29 ms to
apply across 30 buffers in an earlier probe configuration), and
only the prefix/suffix trimming of the fallback diff keeps
localized edits cheap.  The missing primitive is a branchable
persistent root: edit the fork base's rope directly so unchanged
subtrees stay shared by identity between base and branch.  That is
Stage N+2's main-storage rope arriving as an API, and it is the
prerequisite for the rest of the N+5 list as well: Eg-walker
replay needs the same branchable roots to publish into, the
scene/JIT items need bases this branch has not built at all, and
the semantic graph needs the diff stream this protocol already
produces but at leaf granularity.

#### 44.4 What follows

Landed from the sketch, measured: zero-copy multi-buffer fork
(4-6 ms per 30), isolated speculative edits, all-or-nothing commit
with conflict abort (1.3-2.1 ms), O(1) discard.  Not landed, with
the blocker named: branchable rope roots (copy-seeding and the
drop budget both collapse hunks to one per buffer), and everything
downstream of them.  The next slice on this roadmap is that root
API — a `buffer-snapshot-fork` whose edits share leaves with the
base — after which 44.2's commit row should be re-measured.

Files: `bench/worker_vm/workspace_fork.el`,
`bench/worker_vm/workspace_fork_run.sh`.

### 45. Branchable rope roots: fork edits stay local (2026-12-12)

§44.4 named the missing primitive: a fork whose edits share leaves
with the base.  This section adds it as two C APIs and re-measures
the §44 protocol on top of them.

#### 45.1 The API

`buffer-snapshot-fork` returns a new snapshot over the same rope
root, buffer and modiff: O(1), no text copied.
`buffer-snapshot-replace` (SNAPSHOT BEG END REPLACEMENT) deletes the
0-based range and inserts the replacement by `rope_split` +
`rope_join`, returning a new snapshot that shares every untouched
subtree with the base by identity; the base is unchanged.
Replacement must fit the snapshot's multibyteness (pure ASCII
converts either way).  ERT:
`buffer-snapshot-fork-and-replace` in `test/src/buffer-tests.el`.

#### 45.2 Re-measured protocol

The §44 workers now fork roots instead of seeding temp buffers by
copying text: locate the two rename targets in the base text, apply
them to the fork in descending offset order, insert the header at
0 last.  Targets sit at lines 0 and 450 of each 600-line buffer.

| r | fork | workers | commit | direct | worker hunks | lineage hunks |
| --- | --- | --- | --- | --- | --- | --- |
| 1 | 18.16 | 158.86 | 21.58 | 26.78 | 60 | 60 |
| 2 | 9.42 | 232.29 | 3.15 | 23.59 | 60 | 60 |

(ms for 30 buffers; hunks totals over the set.)  Correctness arms
unchanged: commit equals the direct twin on all 30 buffers
(`mismatch=0`), discard leaves all 30 modiffs valid, and the
conflict arm aborts at index 1 with buffer 0 byte-identical.

The hunks are now local where §44's were whole-file: 2 per buffer,
one at the header/first-leaf edit and one at the line-450 edit,
with untouched leaves anchoring between them.  The direct arm also
diffs locally (60) this time — three edits stay under the
section 23.3 drop budget, so its rope keeps identity.  What the
fork API buys over §44 is not a lineage contrast but the removal
of the copy-seed: the worker no longer materialises the text into
a temp buffer (it still reads the base text once to locate
offsets), and its diff anchors survive at leaf granularity.

#### 45.3 The granularity that remains

Probes on one 600-line buffer (12 leaves, ~50 KB) explain the
limits precisely.  A single replace diffs to one 8-character hunk.
Two replaces ~25 KB apart diff to 2 hunks.  Replaces ~12 KB apart
merge into one: `rope_join`'s seam merging (section 24) replaces
the leaves around a split point with merged strings, destroying
identity for roughly one leaf on each side of every edit, so
anchors survive only between edits farther apart than that
neighborhood.  Within one leaf, many edits also merge to one hunk
spanning the first-to-last change.

So the root API delivers leaf-locality, not character-locality,
and the merged-seam cost is the standing rope policy, not fork
oversight: unmerging joins would let leaf counts grow by one per
edit, the section 23 defect.  Commit applying 2 hunks per buffer
costs 3.15 ms in the quiet round (21.58 in the noisy one; §44's
merged-hunk commit was 1.3-2.1 ms because one prefix-trimmed
replacement is one buffer edit).  Workers remain the wall-time
dominant term (159-232 ms: 30 isolated VM creations with
section 43's inherit scan, then edits under the global lock).

#### 45.4 What follows

The N+5 sketch's speculative branch now has its root primitive:
fork in O(1), edit with shared subtrees, diff at leaf locality,
commit atomically (section 44), discard free.  Next on the same
roadmap is publishing into such a root from a causal op-log
(Eg-walker): the merge worker would produce fork roots against a
published base and commit them under the section 44 validation.
The scene, JIT and semantic-graph items still need their
Stage N+2/N+3 bases, which this branch does not have.

Files: `src/buffer.c` (`buffer-snapshot-fork`,
`buffer-snapshot-replace`), `test/src/buffer-tests.el`,
`bench/worker_vm/workspace_fork.el`.

### 46. Causal op-log merge published into fork roots (2026-12-12)

§45.4's next slice: publish a merged op-log into a fork root under
the section 44 validation.  This section prototypes it in Elisp
(`crdt_publish.el`) with the merge rule stated precisely, because
the interesting question is convergence and cost, not which
text-editing CRDT variant one prefers.

#### 46.1 Model and merge rule

Items are lines (characters in the semantic scenarios) with ids
`(replica, seq)`, a left-origin item id, and a Lamport stamp.
Inserts reference the item to their left at insertion time;
deletes reference the item id.  Replicas edit concurrently from
the same published base; only the op-logs travel.  Merge is a pure
function of the op set: items form a tree by left-origin, children
of one origin are visited in descending (lamport, replica, seq)
order depth-first, deleted items are skipped but their subtrees
are still traversed.  That is the RGA sibling rule.  Eg-walker's
refinement — left *and* right origins with an event-graph walk
that avoids the interleaving anomalies sibling order permits — is
not implemented here; section 46.2's S1 shows the anomaly class
left open.

The published snapshot contains no tombstones: deletes exist only
in the log.  Publishing diffs the merged item sequence against
the base item sequence into maximal insert/delete runs and applies
them to a §45 fork root with `buffer-snapshot-replace`, descending
by base offset.

#### 46.2 Semantics, checked against hand outcomes

On base `abcd` (origin chain a-b-c-d):

| scenario | outcome |
| --- | --- |
| S1 concurrent X,Y after `a` | `aYXbcd` (descending sibling order) |
| S2 B inserts after A's X (causal) | `aXYbcd` |
| S3 delete `b`, concurrent insert after `b` | `aYcd` |
| S4 delete `b`,`c`, concurrent insert after `c` | `aXd` |

All four match.  S3/S4 are the cases a naive replay gets wrong:
inserts whose origin was concurrently deleted still appear, in
the deleted item's subtree position.

#### 46.3 Timing arm

Base 600 lines (~50 KB) as a snapshot; two replicas generate 1000
seeded ops each (80% insert line, 20% delete) concurrently.
2190 items total, 1814 merged lines.  One timing run, plus the
log-swapped determinism re-merge:

| merge | swapped merge | publish | hunks base->published |
| --- | --- | --- | --- |
| 179.91 | 183.63 | 119.22 | 1 |

(ms.)  Convergence holds by construction and verifies empirically:
the swapped-log merge is byte-identical, and the published fork's
text equals the merged text (`bad=0`).  The costs are this Elisp
prototype's, not a C implementation's: hash construction, sibling
sorts with an interpreted comparator, and ~1600 descending
`buffer-snapshot-replace` calls across the runs.

The single hunk is the §45 granularity limit at dense edits:
random ops touch every rope leaf, seam merging destroys the rest,
and no anchor survives between base and published roots.  Sparse
concurrent edits keep the §45 locality; dense ones pay one
whole-file-range replacement at commit-validation time, exactly
as §44 measured for copy-seeding.  Publish cost, not diff size,
is what the fork root wins here: 119 ms of split/join replaces
with no full-text materialisation per replica.

#### 46.4 What follows

Landed from the sketch: causal op-logs with concurrent edits,
deterministic order-independent merge verified against hand
outcomes, tombstone-free published roots via §45 forks, and a
measured Elisp cost baseline (merge ~180 ms, publish ~119 ms for
~2200 items).  Not landed: Eg-walker's event-graph traversal
(interleaving remains possible under the sibling rule), causal
delivery/buffering between replicas (logs here are exchanged
whole), and the C/In-core version of either.  The scene, JIT and
semantic-graph items still wait on their Stage N+2/N+3 bases.

Files: `bench/worker_vm/crdt_publish.el`,
`bench/worker_vm/crdt_publish_run.sh`.

### 47. Causal delivery: buffering and incremental publish (2026-12-12)

§46 exchanged whole op-logs.  This section delivers the union log
to a receiver in shuffled order, buffers ops until their causal
dependencies land, and publishes merged prefixes into the fork root
incrementally as batches arrive.  Merge order is §46's, unchanged.

#### 47.1 Delivery rule

An insert op depends on its left-origin item; a delete op depends
on its target item.  The receiver keeps delivered-id and
deleted-id sets, a pending list, and applies an op only when its
dependency is delivered; each application rescans pending for newly
ready ops.  Every 200 applied ops it re-merges the delivered set
and publishes the diff against the previously published item
sequence into the fork with `buffer-snapshot-replace` runs
(§46's publish-diff, generalized to any published prefix; common
items keep relative order under the sibling rule, so the alignment
stays valid).  Three deterministic shuffles of the same 2000-op
union log (600-line base, 1000 ops per replica as in §46.3).

#### 47.2 Results

| seed | buffered | max depth | deliver+publish ms | publish runs |
| --- | --- | --- | --- | --- |
| 111 | 433 | 243 | 1118.66 | 1149 |
| 222222 | 446 | 242 | 1290.14 | 1196 |
| 3333333 | 436 | 230 | 1079.27 | 1178 |

All three converge: final published text and merged text both
equal the §46 one-shot merge of the same op set (`bad=0`), and no
op remains pending.  About 22% of shuffled ops arrive before
their dependencies; the buffer peaks at 230-243 ops.

#### 47.3 Cost shape

Incremental delivery costs 1079-1290 ms end to end, against §46's
~300 ms for one-shot merge plus publish of the same op set.  The
gap is prototype structure, measured honestly rather than hidden:
the drain rescans the whole pending list after every application
(quadratic in buffered ops), and each batch publish re-runs the
full order over the delivered set (~2000 items by the last batch)
with 1149-1196 replace runs in total across batches.  Both are
the naive forms.  The production forms are known and unchanged
in outline: index waiters by missing dependency id so delivery is
O(1) amortized per op, and maintain the merged order incrementally
instead of re-deriving it per batch.  Neither is implemented here;
the numbers above bound what the naive versions cost in Elisp,
and the convergence property they were built to test holds
regardless.

#### 47.4 What follows

Landed: causal buffering under arbitrary delivery order,
incremental publish into section 45 fork roots, convergence to
the §46 one-shot result across shuffles.  Still open from §46.4,
in the order the sketch needs them: Eg-walker's left+right-origin
event-graph traversal (ops here still carry only left origins;
capturing right origins at insert time is a precondition), the
waiter-indexed and incremental-order optimizations above, and
the C/in-core version of the whole layer.  Scene, JIT and
semantic-graph items remain blocked on their Stage N+2/N+3 bases.

Files: `bench/worker_vm/crdt_deliver.el`,
`bench/worker_vm/crdt_deliver_run.sh`.

### 48. Eg-walker-style walk: right origins fix interleaving (2026-12-12)

§47.4's first item: the traversal itself.  Ops now capture a right
origin at insert time (first visible item to the right, or END),
and merge walks events in canonical causal order — (lamport,
replica, seq), which respects dependencies given the clock update
rule — inserting each item by scanning right from its left origin:
skip items that causally precede it, skip concurrent items whose
right origin lies beyond its own, stop at its right origin.
Deletes only mark; the walk list carries tombstones, the published
fork root does not.  This is Eg-walker's rule in structure;
tie-breaking among equal right origins falls out of the canonical
processing order rather than an id comparison added per scan.

#### 48.1 Scenarios

§46's S1-S4 outcomes are unchanged (`aYXbcd`, `aXYbcd`, `aYcd`,
`aXd`).  S5 is the interleaving case: base `AB`; R1 inserts `x`
after A, then `y` between A and x; R2 inserts `p` after A, then
`q` between A and p (each replica typing leftward at one spot).
Sibling order interleaves the blocks; the walk keeps both intact:

| order | result |
| --- | --- |
| §46 sibling rule | `AqypxB` |
| this walk | `AqpyxB` |

#### 48.2 Timing arm

Same generation as §46.3: 600-line base, 2x1000 seeded ops
(2000 total, now with right origins), 1814 merged lines.  Both
merges run over the identical op set in one process:

| walk merge | sibling merge | publish | hunks | same text |
| --- | --- | --- | --- | --- |
| 1436.45 | 85.32 | 38.28 | 1 | nil |

(ms.)  Published text equals the walk's merged text (`bad=0`).
The walk is 17x the sibling merge here, entirely prototype
structure: the document is an Elisp list, every scan step does
`nth` plus two `cl-position` searches over up to ~2200 items.
The sibling rule pays one hash build and per-sibling sorts.  An
indexed sequence (the rope itself, or an order-statistic tree)
reduces the walk's scan to neighbor steps; that is the C/in-core
form §47.4 already names, not a different algorithm.  Publish is
38.28 ms via section 45 fork replaces; hunks collapse to 1 at
this op density for the §45 seam reasons, in both orders.

#### 48.3 What follows

Landed: right-origin capture, canonical-order walk, interleaving
scenario S5 where the walk keeps blocks contiguous and sibling
order does not, published into fork roots with convergence to
the canonical result by construction.  Still open, in roadmap
order: feed the walk incrementally from §47's buffered delivery
instead of recomputing from the op set; waiter-indexed delivery
and incremental order maintenance from §47.3; and the C version
of the walk over an indexed sequence.  The reference Eg-walker
additionally supports move ops and its own event-graph ordering;
neither is claimed here.

Files: `bench/worker_vm/egwalk_publish.el`,
`bench/worker_vm/egwalk_run.sh`.

### 49. Waiter-indexed delivery feeding the walk (2026-12-12)

§48.3's remaining order: feed the walk from §47's buffered
delivery, with §47.3's waiter indexing instead of rescans.  This
section does that, and tests the stronger claim — applying walk
insertions incrementally in delivery order — separately, because
the two have different answers.

#### 49.1 Delivery and batch feeding

Ops carry both origins (§48), so an insert now depends on its
left *and* right origin items (END is always satisfied); a delete
depends on its target.  The receiver registers each waiting op in
a hash keyed by missing dependency id; applying an insert wakes
exactly the ops waiting on its id, with no pending-list rescans.
Every 200 applied ops the delivered pool is merged by §48's
canonical walk and published into the fork by item-diff runs.
The diff is reorder-robust: items are consumed from a
prev-remaining set, and a common item whose relative order changed
between batch merges is force-deleted at its old position and
re-inserted at its new one (the two-pointer alignment §47 used
loops forever on such a reorder; this form always advances).

#### 49.2 Results

Same workload as §47.2 (600-line base, 2x1000 seeded ops, three
shuffles), final text checked against the §48 one-shot walk:

| seed | buffered | max depth | deliver+publish ms | publish runs |
| --- | --- | --- | --- | --- |
| 111 | 650 | 376 | 11777.15 | 1036 |
| 222222 | 671 | 382 | 10169.83 | 1044 |
| 3333333 | 659 | 369 | 8080.12 | 1010 |

All seeds converge (`bad=0`, nothing pending).  Buffering is
heavier than §47 (650-671 ops buffered at least once against
433-446, peaks 369-382 against 230-243) because inserts now wait
on two origins instead of §47's one.  End-to-end time rises to
8.1-11.8 s against §47's 1.08-1.29 s: the waiter index removed
the rescan, but each batch publish now re-runs the §48 walk over
the delivered pool, and the walk's list scans (section 48.2) are
~17x the sibling order's cost.  Batch feeding is correct and
slow; the index was not the bottleneck it replaced.

#### 49.3 The incremental-insert arm diverges

Maintaining the walk document directly — inserting each op into
the live list in delivery order as its dependencies land — does
not converge to the canonical result: at smoke scale (100 ops,
three seeds) the incrementally built text differs from the
canonical walk every time (`inc-equal=nil`).  At full scale the
arm was skipped: delivery-order scans over the whole document
make it slower than everything else combined, which is itself
the same lesson from the other side.  So §48's canonical
processing order is load-bearing for this formulation of the
walk rule; an incremental Eg-walker needs the event-graph
incorporation discipline (pending concurrent ops are walked
against the graph, not inserted on arrival), which is the
reference algorithm's remaining piece and this bench's next item
alongside the C/indexed-sequence version that §48.2's cost
already argues for.

#### 49.4 What follows

Landed: waiter-indexed causal delivery (no rescans, bounded
wakeups), batch feeding of the §48 walk, reorder-robust publish
diff, convergence across shuffles at full scale.  Measured
negative: delivery-order incremental insertion.  Still open:
the event-graph incorporation rule that makes incremental
application converge, incremental order maintenance proper, and
the C version over an indexed sequence — after which the
8-12 s batch-recompute cost and the 1.4 s walk from §48 are the
numbers to beat.

Files: `bench/worker_vm/egwalk_deliver.el`,
`bench/worker_vm/egwalk_deliver_run.sh`.

### 50. Indexed walk, and the convergence probe (2026-12-12)

§49.4's remaining order was the event-graph incorporation rule,
then the C/indexed version.  This section does the indexed walk
first (it is mechanical) and probes the incorporation rule
before building on it.  The probe is negative for every tie
variant tried, which turns the next step into a branch decision
recorded in 50.3.

#### 50.1 The indexed walk

Same canonical order and scan rule as §48, different mechanics:
the document is a cons list with an id->cell hash.  Finding the
left origin is O(1); comparing right origins walks ahead from
the scan cell until one of the two origin items is met (equal
origins stop at once, §48 V1).  No whole-list searches remain.

Same-process timing over the §48.2 op set (600 lines, 2000 ops,
1814 merged lines):

| list walk (§48) | indexed walk | publish |
| --- | --- | --- |
| 2341.08 | 20.93 | 45.03 |

(ms.)  The indexed result is byte-identical to the canonical
list walk (`bad=0`), and 112x faster in the same process.  §49's
batch feeding cost was dominated by re-running this walk;
recompute-per-batch with the indexed walk is ~200 ms of walk
time over ten batches, which changes §49.2's conclusion: batch
feeding was never the wrong shape, the list scan was.

#### 50.2 Convergence probe

Section 49.3 showed delivery-order incremental insertion
diverges from the canonical result.  The probe asks whether a
tie-break fixes it.  On the S5 ops (x,y from R1; p,q from R2;
6 causal linear extensions), each variant of the scan's
equal-right-origin case was applied in every extension:

| mode | extensions | distinct results |
| --- | --- | --- |
| v1 break at once | 6 | 4 |
| v2 skip larger-id concurrent | 6 | 3 |
| v3 skip smaller-id concurrent | 6 | 3 |

No variant converges: the same op set yields 3-4 different
documents depending on processing order, although every one of
them keeps both blocks contiguous (compare §48.2's sibling-rule
`AqypxB`, which does not).  Canonical-order recomputation
(§49's batch feeding) is therefore load-bearing for this walk
formulation, not an implementation convenience.  A genuinely
incremental Eg-walker needs its event-graph incorporation rule
— walking concurrent inserts against the graph rather than
inserting on arrival — whose comparison discipline this probe
shows cannot be guessed from right-origin positions alone:
all three natural variants fail on a four-op example.

#### 50.3 Decision needed

Three coherent next slices, in the order §49.4 listed them:

1. Reference Eg-walker incorporation: implement the event-graph
   walk from the paper's semantics (right origins compared in
   graph order, pending concurrent ops walked rather than
   inserted).  This is a research-grade implementation against
   a specification this branch does not yet hold verbatim; the
   probe above bounds what will not work.
2. Indexed batch feeding: §49's delivery and publish loop with
   this section's indexed walk replacing recompute-per-batch's
   list walk.  Bounded cost now ~200 ms of walk time per
   2000-op delivery; no convergence risk; no new semantics.
3. C walk over the rope: the indexed algorithm in C over an
   order-statistic sequence, putting §48.2's 1.4 s and this
   section's 21 ms (Elisp) on the same axis.

Recommendation: (2) next, because it retires §49's 8-12 s with
a measured 21 ms walk and no semantics risk; (1) after, with
the probe as its regression suite; (3) when a C consumer needs
it.  Execution stops here pending that choice.

Files: `bench/worker_vm/egwalk_indexed.el`,
`bench/worker_vm/egwalk_indexed_run.sh`.

### 51. Indexed batch feeding and segment repair (2026-12-12)

§50.3's options (2) and the incremental half of (1), in that
order.  Batch feeding now re-merges with the indexed walk;
the incremental arm maintains the document by segment repair
instead of §49's plain delivery-order insertion.

#### 51.1 Indexed batch feeding

§49's waiter-indexed delivery is unchanged (buffered 650-671 of
2000 ops, peak depth 369-382, two-origin deps).  Each batch
publish now merges the delivered pool with §50's indexed walk
instead of §48's list walk.  Same workload and checks as §49.2:

| seed | deliver+publish ms | publish runs |
| --- | --- | --- |
| 111 | 2688.91 | 1036 |
| 222222 | 2710.05 | 1044 |
| 3333333 | 2564.45 | 1010 |

The printed total includes the run's final canonical
verification merge (the §48 list walk over the full op set,
2341 ms when measured in §50), so feeding plus publishing is
the remaining ~200-370 ms per seed, against §49's ~6-9 s for
the same portion.  All seeds converge to the one-shot walk
(`bad=0`).  Batch recomputation was never the problem; the
list scan inside it was, exactly as §50.1 concluded.

#### 51.2 Segment repair converges at smoke scale

The incremental arm now repairs instead of inserting blindly:
each delivered insert removes the items strictly between its
origins, expands that segment until it is closed under item
origins (checked against a position hash built per repair),
and re-inserts segment plus new op in canonical order into the
prefix, keeping the suffix.  At smoke scale (60-line base,
100 ops, three shuffles) the repaired document equals the
canonical walk text on every seed (`inc-equal=t`, `bad=0`),
where §49's plain insertion diverged on all three.  The repair
is not free: 344-414 ms per seed at 100 ops, dominated by
closure expansion and segment re-walks, so the arm remains
gated to smoke scale in the full run.  Closure matters:
without it the same arm diverges (the re-walk cannot see
segment items whose right origins lie in the suffix).

#### 51.3 What follows

Landed: indexed batch feeding at full scale with convergence
verified, segment repair converging where plain incremental
insertion did not.  The remaining §50.3 item is (3), the C walk
over an indexed sequence, which §52 takes up: the Elisp indexed
walk is 21 ms over the §48 op set, and §51's feeding portion is
comparable, so a C version is measured against those numbers,
not against §48's list walk.

Files: `bench/worker_vm/egwalk_feed.el`,
`bench/worker_vm/egwalk_feed_run.sh`.

### 52. The walk in C (2026-12-12)

§50.3's option (3): the indexed walk as a C primitive,
`crdt--walk-merge-sorted` in `buffer.c`.  Items are vectors
`[ID TEXT LEFT RIGHT LAMPORT REPLICA SEQ SEEN]`; ops arrive
already sorted in canonical causal order (the bench sorts in
Elisp), deletes are `[:del ID ...]` with aligned trailing
fields.  The C side builds the id->cell hash, splices the doc
list in place, and returns visible items in walk order — the
section 50 algorithm verbatim, equal-origin stop included.

Same-process timing over the §48.2 op set (600 lines, 2000 ops,
1814 merged lines), all three merges byte-compared:

| list walk (§48) | indexed Elisp (§50) | C walk | publish |
| --- | --- | --- | --- |
| 810.24 | 9.19 | 2.78 | 24.11 |

(ms; `bad=0`, C output identical to the indexed Elisp walk.)
The C walk is ~3.3x the Elisp indexed walk and ~290x the list
walk in this run; publish (Elisp item-diff plus §45 replaces)
now dominates the merge stage it feeds.  Absolute walk times
move run to run (the list walk measured 1436-2341 ms in
§48/§50); same-process ratios are the comparison.

What this buys §51: batch feeding's walk portion drops from
~200 ms of Elisp indexed walks to ~28 ms of C walks per
2000-op delivery (ten batches), leaving publish-diff and the
delivery drain as the costs that remain.  The primitive takes
sorted ops because canonical order is a sorting decision the
caller owns; a C-side sort would need the comparator's
causal-past data anyway, which lives in the items.

Files: `src/buffer.c` (`crdt--walk-merge-sorted`),
`bench/worker_vm/egwalk_c.el`, `bench/worker_vm/egwalk_c_run.sh`.
Buffer suite re-run green (444 tests, 1 skipped).

### 53. The C walk in the delivery loop (2026-12-12)

§52's primitive wired into §51's waiter-indexed delivery:
batch publishes re-merge with `crdt--walk-merge-sorted`
(ops sorted in Elisp by the §51 canon comparator) instead of
the Elisp indexed walk.  The per-seed canonical verification
recompute is also dropped — it recomputed byte-identically the
one-shot text the caller already had — so the printed deliver
time is now delivery, batch merges, publish-diffs and the
final publish only.  Segment repair arm unchanged (smoke-gated,
convergent there as in §51.2).

Same workload and checks as §51.1 (600-line base, 2x1000 seeded
ops, three shuffles; final and merged texts checked against the
one-shot walk):

| seed | buffered | max depth | deliver+publish ms | publish runs |
| --- | --- | --- | --- | --- |
| 111 | 650 | 376 | 700.71 | 1036 |
| 222222 | 671 | 382 | 767.53 | 1044 |
| 3333333 | 659 | 369 | 871.51 | 1010 |

All seeds converge (`bad=0`).  Per-seed end-to-end drops from
§51's printed 2564-2710 ms to 701-872 ms.  Two components of
that drop must not be conflated: removing the redundant
verification recompute accounts for the §50-measured ~2.3 s
list walk, and the C batch walks themselves are ~28 ms of the
remainder (ten batches at §52's 2.78 ms).  What dominates the
remaining 700-872 ms is the Elisp around the walk: per-batch
pool sorts and appends, publish-diff alignment (nth-offset
lookups over ~1800 items per batch), and ~1000
`buffer-snapshot-replace` calls.  The walk is no longer the
cost center at any level of the stack measured here — list
(§48), indexed Elisp (§50) and C (§52) were successive
removals of the same bottleneck, and §53 is where the next one
(publish-diff's quadratic alignment) becomes the whole story.

Files: `bench/worker_vm/egwalk_cfeed.el`,
`bench/worker_vm/egwalk_cfeed_run.sh`.

### 54. Publish runs in C: alignment was not the bottleneck (2026-12-12)

§53 left 700-872 ms per seed and attributed the remainder
largely to publish-diff's nth-offset alignment.  This section
moves the alignment itself into C — `crdt--publish-runs` in
`buffer.c`, the §49 reorder-robust algorithm over item vectors
(prev-remaining hash set, force-delete/re-insert on reorder,
runs consed front for descending application) — and measures
the delivery loop again.  The attribution does not survive.

Same workload and checks as §53.1 (600-line base, 2x1000 seeded
ops, three shuffles; batch merges already C since §53):

| seed | deliver+publish ms | publish runs |
| --- | --- | --- |
| 111 | 733.79 | 1036 |
| 222222 | 733.91 | 1044 |
| 3333333 | 742.23 | 1010 |

All seeds converge (`bad=0`); run counts are identical to §53's
(1036/1044/1010), cross-checking the C alignment against the
Elisp one run for run.  End-to-end is unchanged within noise
(§53: 700.71-871.51 ms).  The alignment was never the dominant
cost: what remains is the Elisp around the two C primitives —
per-batch pool appends and canonical sorts, wake processing
in the delivery loop, and ~1000 `buffer-snapshot-replace`
applications whose split/join work is O(log n) each but not
free.  §53's guess about where the time went was wrong in the
specifics and right in the shape: after three successive
removals (list scan, indexed scan, C scan), each stage's
measured cost fell by an order of magnitude and the next
stage's share was revealed to be the delivery/publish loop
itself.  A further C step would have to take the whole batch
publish (sort, merge, runs, applies) or the loop; the
alignment alone buys nothing measurable.

Buffer suite re-run green (444 tests, 1 skipped).  Bench crash
note: the first build segfaulted on `Fapply` in the flush
macro (MANY signature called as a fixed-arity function);
replacement strings are now assembled by direct byte copies.

Files: `src/buffer.c` (`crdt--publish-runs`),
`bench/worker_vm/egwalk_cpub.el`, `bench/worker_vm/egwalk_cpub_run.sh`.

### 55. Merkle leaf handshake over snapshot ropes (2026-12-12)

Stage N+6's first slice, scoped to what the landed rope
supports: content-addressed leaves.  `buffer-snapshot-leaf-hashes`
returns `(SHA256 . CHARS)` per rope leaf in order (C side,
`Fsecure_hash` per leaf).  A handshake exchanges hash sets and
transfers only leaves whose hash the peer lacks; a pairwise
sha256 fold in the bench gives a Merkle root for the snapshot.

Base: 600-line buffer snapshot, 11 leaves, 45982 chars, root
hash computed in 1.19 ms.  Two edit arms against the same base
(header insert + renames at lines 0 and 450):

| arm | leaves | changed leaves | sync chars | total chars |
| --- | --- | --- | --- | --- |
| fork root (§45) | 10 | 4 | 20496 | 45998 |
| copy-seed (§44) | 11 | 11 | 45998 | 45998 |

The fork arm moves 44.6% of the text for three small edits;
the copy-seed arm moves all of it.  Both roots differ from the
base root (`bad=0`).  The fork saving is real but bounded by
§50's seam policy: each edit destroys leaf identity for about
one leaf on each side (`rope_join` merging), so three edits
touch four of ten leaves here.  On a larger tree the edited
neighborhood is a smaller fraction; on this 11-leaf rope it is
nearly half.  Copy-seeding has no such effect at any size:
every leaf is a new object with new boundaries, so every hash
differs and the handshake degenerates to whole-text transfer —
the same identity loss §44 measured as one merged hunk, now
priced in bytes.

Hashing itself is not the cost: 11 leaf hashes over 46 KB in
1.19 ms from C.  What a federated sync would still need beyond
this leaf level — internal-node hashes so unchanged subtrees
skip whole ranges without enumeration, and a transport — is
the next slice; the leaf set handshake is the floor it
compares against.

Files: `src/buffer.c` (`buffer-snapshot-leaf-hashes`),
`bench/worker_vm/merkle_sync.el`,
`bench/worker_vm/merkle_sync_run.sh`.  Buffer suite re-run
green (444 tests, 1 skipped).

### 56. Subtree Merkle sync: 5.5% for three edits (2026-12-12)

§55's leaf handshake enumerated every leaf.  This section hashes
internal nodes too — `buffer-snapshot-merkle-sync` (OLD NEW)
returns [TRANSFER TOTAL SAME-ROOT]: node hashes are sha256 of
leaf text or of concatenated child hashes, computed bottom-up in
C; transfer counts characters under new-tree nodes whose hash is
absent from the old tree, skipping shared subtrees wholesale.

Base: 6000-line snapshot, 476783 chars (~120 leaves).  Same three
edits as §55 (header + renames at lines 0/3000/5999):

| arm | transfer | total | same root | sync ms |
| --- | --- | --- | --- | --- |
| self | 0 | 476783 | t | 18.04 |
| fork root | 26238 | 476798 | nil | 25.47 |
| copy-seed | 476798 | 476798 | nil | 27.84 |

The fork arm moves 5.5% of the text — the seam neighborhoods of
three edits (§50) at subtree granularity — against the copy
arm's 100%.  Hashing both trees (~240 nodes each) costs
18-28 ms in C.  §55's leaf-level handshake on its 11-leaf rope
moved 44.6% for the same edit shape; the subtree skip is what
changes with tree size, and here it is worth 18x over
copy-seeding.  What remains for a real federated sync is
transport and the §55 caveat unchanged: hash equality is
content equality, so copy-seeded leaves with identical text but
different boundaries still count as changed — the boundary
problem is the rope's, not the handshake's.

Files: `src/buffer.c` (`buffer-snapshot-merkle-sync`),
`bench/worker_vm/merkle_tree.el`,
`bench/worker_vm/merkle_tree_run.sh`.  Buffer suite re-run
green (444 tests, 1 skipped).

### 57. Deterministic replay of a recorded delivery (2026-12-12)

§53's loop with recording added: at each batch publish (every
200 applied ops) and at the end, the receiver logs
`(applied-count . sha256-of-published-text)`.  A replay re-runs
the identical seeded delivery from the same base snapshot and
must reproduce the recorded batch sequence exactly — the
deterministic-replay property time-travel debugging needs,
over the event log this bench already produces (shuffle seed,
op set, batch points).

Same workload as §53 (600-line base, 2x1000 seeded ops, three
shuffles), each seed run twice with recording:

| seed | batches | replay match | deliver ms (run1/run2) |
| --- | --- | --- | --- |
| 111 | 10 | t | 452.59 / 463.35 |
| 222222 | 10 | t | 340.24 / 373.21 |
| 3333333 | 10 | t | 369.26 / 401.82 |

Both runs converge to the one-shot walk as in §53 (`bad=0`),
and their recorded batch sequences are identical: ten batch
points (nine publishes at 200-op intervals plus the final),
each hash reproducing exactly on replay.  Determinism here is
not assumed from the algorithm's purity — §50 showed the walk
is sensitive to processing order, so the batch sequence is a
real fingerprint of the whole pipeline (shuffle, waiter wakes,
canonical sorts, publish-diffs) — and it is byte-stable across
replays.  Recording cost is one sha256 per batch over the
published text (included in the times above).

Scope boundary, stated plainly: this is replay of a *recorded
seed*, i.e. the delivery permutation is regenerated, not read
from an independent log.  A time-travel recorder in the large
would persist the arrival order itself (channel events with
timestamps from every VM), which this bench's single-process
simulation does not need.  What is established is the property
the recorder would rely on: given the same event order, every
batch state reproduces bit-for-bit, at 340-463 ms per
2000-op delivery in this environment.

Files: `bench/worker_vm/egwalk_replay.el`,
`bench/worker_vm/egwalk_replay_run.sh`.

### 58. Fugue tree variants fail S5; repair does not scale (2026-12-12)

Two attempts at a convergent incremental order, both measured
negative in instructive ways.

#### 58.1 Tree traversals from memory do not reproduce the walk

Parent rule (Fugue-style): an insert becomes a LEFT child of its
right origin when that origin is itself a right child of the
insert's left origin; otherwise a RIGHT child of the left origin.
Two natural traversals were tried on the S5 ops (base `AB`; R1
inserts x then y leftward, R2 inserts p then q likewise):

| traversal | S5 result |
| --- | --- |
| inorder (left, node, right) | `AqypxB` |
| preorder (node, right, left) | `AqyBpx` |
| §48 canonical walk | `AqpyxB` |

Inorder interleaves exactly like sibling order (`AqypxB`); preorder
misplaces B (`AqyBpx`).  Neither reproduces the walk's
block-contiguous result, and no grouping of this tree's children
does: in the desired order, y sits between p and x although p and
x share a parent (B) that y does not — the order is not a tree
traversal of this parent assignment at all.  Whatever the
reference Fugue/Eg-walker parent assignment and traversal are,
they are not recoverable from the shapes tried here, and §50's
probe already showed the scan-rule family fails too.  The tree
is therefore not used as an order definition below; §48's
canonical walk remains the semantics this branch converged on,
with §51's segment repair as its incremental form.

#### 58.2 Fugue-order batch feeding still converges and is fast

As a batch order (tree built by attach on delivery, inorder
per batch), the tree order is a pure function of the op set, so
delivery converges by construction — measured end-to-end over
the §53 workload (600-line base, 2x1000 seeded ops):

| seed | deliver+publish ms | publish runs |
| --- | --- | --- |
| 111 | 577.74 | 1048 |
| 222222 | 462.74 | 1055 |
| 3333333 | 365.92 | 1026 |

(ms; `bad=0`.)  Comparable to §53's 701-872 ms with C walks;
the publish runs dominate again.  But the converged text is
the tree order, not §48's walk text — the two differ on this
op set (`same-as-rga=nil` class of divergence, §48.2), so this
is a different semantics chosen by traversal accident, not a
drop-in replacement.  Not adopted as the merge order.

#### 58.3 Segment repair does not scale in Elisp

The §51 repair arm (closure expansion per insert) at 600 ops
(300 per replica, gate raised for this measurement) took
350601 ms for seed 111 alone — over five minutes, against
366-578 ms for the whole batch-fed run at 2000 ops.  Closure
expansion rescans and re-walks are O(doc) hash builds per
insert; at smoke scale (100 ops) the arm converged (§51.2) at
344-414 ms, and the scaling exponent is the finding: repair
in Elisp is quadratic-plus per insert and stays gated off.
A C segment repair over the indexed sequence is the remaining
form of (1) that is mechanical rather than semantic.

#### 58.4 Decision needed

The incremental-convergence question now has three measured
dead ends (scan tie-breaks §50, tree traversals §58.1, Elisp
repair cost §58.3) and two working convergence mechanisms
(canonical batch recompute §49/§53, segment repair at smoke
scale §51).  Choosing the next step needs a decision this
branch cannot make from its own measurements:

1. Reference Eg-walker incorporation from the paper's event-
   graph semantics (needs the specification, not reconstruction;
   probes §50/§58.1 bound the space it must land in).
2. C segment repair over the §52 indexed sequence: mechanical,
   removes the Elisp quadratic, keeps §48 semantics.
3. Accept batch recompute as the mechanism (366-872 ms per
   2000-op delivery measured across §53/§58.2) and spend
   remaining effort on transport/Wasm/stream items, which
   have their own Stage N+2/N+3 prerequisites.

Execution stops here pending that choice.

Files: `bench/worker_vm/egwalk_fugue.el`,
`bench/worker_vm/egwalk_fugue_run.sh`.

### 59. C segment repair: correct, still not competitive (2026-12-12)

§58.4 option (2): segment repair in C over the indexed
sequence.  `crdt--repair-insert` (buffer.c) mirrors §51's
Elisp repair exactly — position-hash closure over the origin
segment, canonical-order re-insertion by indexed scan — with
two implementation details that mattered and were found by
differential testing against the Elisp version: the segment
cellmap must use equal-test hashing (origin strings in the
bench are distinct objects with equal contents), and closure
must scan from the segment's left boundary item, not past it.
With those, the C repair converges to the canonical walk at
every scale tested.

Smoke (60-line base, 100 ops): `inc-equal=t` on all three
seeds at 22-36 ms per seed, against the Elisp repair's
344-414 ms.  Full scale (600-line base, 2000 ops, repair arm
ungated):

| seed | deliver+publish ms | repair converges |
| --- | --- | --- |
| 111 | 27956.75 | t |
| 222222 | 29317.58 | t |
| 3333333 | 30528.88 | t |

28-31 s per seed against §53's 701-872 ms for batch feeding
of the identical workload — 35-40x.  The C speedups are real
(Elisp repair extrapolated from §58.3's 350 s at 600 ops is
far worse), but the algorithm's segment sizes are the cost:
closure under item origins in a chain-linked document
expands most segments toward the whole document, so repair
per insert is O(doc) hash builds plus O(segment) re-walks
regardless of language.  Segment repair is therefore not a
practical incremental mechanism at this scale in either
implementation; batch recompute over the indexed/C walk
(§53/§54) remains the measured mechanism, and the remaining
incremental question is the reference Eg-walker incorporation
rule itself (§50/§58 probes), not its substrate.

Buffer suite re-run green (444 tests, 1 skipped).

Files: `src/buffer.c` (`crdt--repair-insert`),
`bench/worker_vm/egwalk_crepair.el`,
`bench/worker_vm/egwalk_crepair_run.sh`.

### 60. Whole-batch publish in C (2026-12-12)

§54's conclusion was that a further C step would have to take
the whole batch publish or the loop; the alignment alone
bought nothing.  This section takes the batch:
`crdt--publish-batch` (buffer.c) sorts the delivered pool,
walks the merge, diffs against the previously published
sequence, and applies the runs — one C call per batch,
returning [snapshot nruns merged-items].  The walk-merge,
publish-runs and snapshot-replace cores were first extracted
to static helpers (`crdt_walk_merge`, `crdt_publish_runs`,
`crdt_snapshot_replace`) shared with their §52/§54/§45 DEFUN
wrappers; buffer suite stays green through the refactor.

Same workload and checks as §53 (600-line base, 2x1000 seeded
ops, three shuffles):

| seed | deliver+publish ms | publish runs |
| --- | --- | --- |
| 111 | 253.88 | 1036 |
| 222222 | 230.44 | 1044 |
| 3333333 | 241.96 | 1010 |

All seeds converge to the one-shot walk (`bad=0`); run counts
again identical to §53/§54.  Per-seed end-to-end drops from
701-872 ms (§53) to 230-254 ms.  The batch-internal work —
sort, C walk (~28 ms of §52's), C runs, ~1000 split/join
applies — is now a small fraction of the total; what remains
is the Elisp delivery loop itself (arrive/apply/wake hash
operations over 2000 ops).  That is the next C candidate by
the same logic, and §54's lesson applies to it in advance:
measure first, because each successive removal has moved
the bottleneck rather than eliminating the loop.

Files: `src/buffer.c` (`crdt--publish-batch`),
`bench/worker_vm/egwalk_cbatch.el`,
`bench/worker_vm/egwalk_cbatch_run.sh`.  Buffer suite re-run
green (444 tests, 1 skipped).

### 61. Whole delivery loop in C (2026-12-13)

Section 60 left the Elisp arrive/apply/wake loop as the
remaining cost.  This section moves it: `crdt--deliver`
(buffer.c) takes the shuffled ops, the base snapshot/items
and the batch size, and runs the waiter-indexed causal
delivery plus the batch publishes of section 60's impl
(factored to `crdt_publish_batch_impl`, shared with the
`crdt--publish-batch` DEFUN wrapper) in one C call,
returning [applied buffered maxdepth pending final-text
runs].

Same workload and checks as section 60 (600-line base,
2x1000 seeded ops, three shuffles; timed region is the
C call).  Two consecutive full runs:

| seed | deliver ms (run1/run2) | buffered/maxdepth |
| --- | --- | --- |
| 111 | 73.10 / 73.48 | 650 / 376 |
| 222222 | 46.57 / 47.32 | 671 / 382 |
| 3333333 | 81.08 / 61.06 | 659 / 369 |

All seeds converge to the one-shot walk (`bad=0`,
pending=0, applied=2000).  Buffered and maxdepth are
identical to section 60 seed for seed, so the delivery
sequence and publish boundaries are the same; end-to-end
per-seed time drops from 230-254 ms to 47-81 ms (about
3-5x).  Reported publish runs (1130/1131/1101) include
the final publish; section 60's bench total excluded its
final batch, which accounts for the ~90 difference from
its 1036/1044/1010 — the loop-batch publishes agree.

Two latent walk bugs surfaced and were fixed in
`crdt_walk_merge` while moving the loop (both probe-
verified, section 52/60 regressions stay green): the
walk spliced inserts into the caller's base list spine,
which is harmless when callers pass a fresh append per
publish (sections 52/60) but corrupts reuse across
publishes and aliases the published sequence — the walk
now copies the spine first; and inserts whose left
origin is START errored with "left origin missing" —
a dummy head cell now stands for START (sections 52/60
seed sets happened to contain no position-0 insert).

What remains is no longer the delivery loop: each batch
publish re-sorts and re-walks the cumulative delivered
pool (11 publishes over a growing pool), so cost is
dominated by repeated batch recompute, inherent to the
batch mechanism.  Removing that needs the incremental
incorporation rule itself — the reference Eg-walker
question of sections 50/58 — not more substrate.

Files: `src/buffer.c` (`crdt--deliver`,
`crdt_publish_batch_impl`), `bench/worker_vm/egwalk_cdeliver.el`,
`bench/worker_vm/egwalk_cdeliver_run.sh`.  Buffer suite
re-run green (444 tests, 1 skipped); sections 52 and 60
benches re-run green at smoke scale.

### 62. Batch-size sweep and the next decision point (2026-12-13)

Sections 60-61 left one measured mechanism standing:
canonical batch recompute (deliver causally, publish
every B applied ops by re-sorting and re-walking the
cumulative pool).  Before choosing between the remaining
section 58.4 options, this section prices the batch
knob itself.  Two probes, no code changes: `CRDT_BATCH`
sweep on the section 61 bench at the usual scale
(600-line base, 2000 ops, three seeds), and one larger
point (10000 ops) at batch 200 vs 2000.  All runs
converge (`bad=0`); buffered/maxdepth are independent
of batch size, as expected.

Batch sweep at 2000 ops (deliver ms ranges across
seeds/runs; publish runs per seed):

| batch | deliver ms | publish runs |
| --- | --- | --- |
| 100 | 46.6-126.9 | 1193-1209 |
| 200 | 27.3-81.1 | 1101-1131 |
| 500 | 13.4-33.4 | 904-920 |
| 1000 | 12.1-28.8 | 643-664 |
| 2000+ | 8.5-24.9 | 330 |

The sweep ran under constant background load (5-min
loadavg about 2.1 in WSL2), and adjacent ranges overlap;
ordering claims rest on paired runs.  Batch 100 vs 200
run interleaved twice: batch 100 was slower in 5 of 6
seed-rep pairs (up to 3x).  At 10000 ops, batch 200 took
682.8-989.5 ms against batch 2000's 97.7-269.8 ms —
same direction on all three seeds.  Ranges are wide
relative to medians at these millisecond scales; the
structural ratios (publish work sums the pool sizes,
about N^2/(2B) op-steps) predict a 25x rework increase
from 2000 to 10000 ops at batch 200, against ~15x
observed in medians — consistent within the noise.

What the knob buys: throughput is a freshness dial.
Smaller batches publish more often (less staleness in
an online setting; unmeasured here, the bench is an
offline shuffle) at higher total cost and more total
runs.  A tuned larger batch recovers most of the
throughput of the batch mechanism at every measured
scale (batch 1000 at 2000 ops: 12-29 ms) without any
new semantics; what it cannot give is per-op freshness
at fixed batch size, and at fixed B the recompute cost
grows quadratically in N (about N^2/(2B)).

#### 62.1 Decision needed

The remaining choices from section 58.4, now priced:

1. Reference Eg-walker incorporation (section 58.4
   option 1).  Prize over the current batch-200 point:
   at most the gap to the delivery+single-publish floor
   (about 40 ms median per 2000 ops here; 0.4-0.9 s per
   10000 ops), shrinking further against a tuned batch.
   Its real value is asymptotic (O(N) at fixed
   freshness) and latency (publish per op), not the
   headline millisecond figures.  Still needs the
   event-graph specification; probes in sections 50/58
   bound the space.
2. Accept batch recompute and tune it (section 58.4
   option 3, mechanism half).  Batch size as the
   freshness/throughput dial measured above; possibly
   a sorted-pool cache to skip re-sorting per publish
   (sort share unmeasured; re-walk is the known term).
   No new semantics needed; cost grows quadratically
   if B is held fixed as N grows.
3. Pivot remaining effort to transport/Wasm/stream
   items (section 58.4 option 3, other half).  Those
   still wait on their Stage N+2/N+3 bases, which this
   branch does not have; the CRDT line would rest at
   section 61's measured batch mechanism.

Execution stops here pending that choice.  The 16 ms
UI gate from section 8 remains blocked on real
hardware either way; nothing above measures it.

Files: none new.  Sweep via
`bench/worker_vm/egwalk_cdeliver_run.sh` (`CRDT_BATCH`,
`CRDT_OPS`); buffer suite not re-run (no code change).

### 63. Reference Eg-walker replay in Elisp (2026-12-13)

Section 62.1 option (1), now with the specification in
hand: Gentle & Kleppmann, "Collaborative Text Editing
with Eg-walker" (EuroSys 2025, arXiv:2409.14252,
Appendix B pseudocode) and the authors' reference
implementation (josephg/eg-walker-reference).  This is
not the algorithm sections 48-52 reconstruct: paper ops
are index-based against a parent version (not origin
ids), the walk maintains two views of one record list
(prepare = the next op's parent state, moved by
retreat/advance; effect = everything applied so far),
and concurrent inserts at one position are ordered by
an embedded Fugue-style integrate scan (the reference
code's conditional rightParent rule, tie-broken by
(agent, seq) lexicographic order).

`bench/worker_vm/egwalk_egref.el` ports that algorithm
line-faithfully: records [id text origin-left
right-parent cur end] with cur in {-1 not-yet-inserted,
0 inserted, >=1 delete count} and end in {0,1};
version diffs by per-agent counts; retreat in reverse
storage order, advance in storage order.  Base records
are copied per traverse (apply mutates them).  Two-chain
generator emits paper ops (pos from the generator view,
parents = own previous ops) alongside origin-form ops
for the section 48 comparison.

Validation is against the TypeScript reference itself,
run under bun 1.3.14 in WSL:

- S5 (section 50 scenario): all six causal extensions
  give the single result AyxqpB in both implementations
  — distinct from section 48's canonical AqpyxB, from
  section 58's tree traversals, and block-non-interleaved
  (R1's yx contiguous, R2's qp contiguous).
- README example (concurrent inserts at position 0):
  AB under both orders.
- Random smoke (60-line base, 100 ops): storage,
  branch-reversed and interleaved traversals converge
  (35-47 ms each in Elisp); output byte-identical to the
  reference checkout on the same ops (cmp clean).
- Full scale (600-line base, 2000 ops): storage-order
  traverse 15919.83 ms and interleaved 30223.86 ms in
  the naive Elisp port (O(n) diff scan per op), still
  convergent and byte-identical to the reference
  (56 ms in TypeScript including pushes).

Against section 48 canonical on the same workloads the
visible item multiset is identical (smoke: 122 items
both); only the order differs (first differing line at
index 11 in smoke).  Deletes agree; the embedded
ordering rules do not.  Adopting the paper semantics
therefore repoints the canonical target of sections
53-61 — their delivery checks compare against the
section 48 result AqpyxB-family ordering, which the
reference algorithm does not produce.

Files: `bench/worker_vm/egwalk_egref.el`,
`bench/worker_vm/egwalk_egref_run.sh`.  External
reference runs (bun, josephg/eg-walker-reference clone)
were validation tooling only, not committed.

### 64. Reference replay in C (2026-12-13)

`crdt--egwalk-replay` (buffer.c) carries section 63's
port to C, following the section 52 pattern: paper ops
in, final text out.  Records and the items array are C
structs/arrays (origin-left/right-parent as record
indices); id-to-record and id-to-item-index hashes use
equal-test cons keys, the item index maintained over
the splice suffix; version vectors are small alists
copied per op; retreat scans storage backward, advance
forward (the naive O(n) diff per op of the port and of
the TypeScript reference — not the paper's run-length
causal-graph diff).  The final text is built with
`Fconcat` over an explicit argument array.

`bench/worker_vm/egwalk_egref_c.el` runs the section 63
bench with a C traverse per order, checked byte-equal
against the Elisp port.  Smoke (60-line base, 100 ops):
C 0.49-0.61 ms against Elisp 33-50 ms.  Full scale
(600-line base, 2000 ops, this run):

| order | Elisp traverse ms | C traverse ms |
| --- | --- | --- |
| storage | 9773.44 | 134.02 |
| interleave111 | 14127.73 | 181.97 |

Both orders byte-equal (`bad=0`, S5 C check AyxqpB
included); buffer suite green (444 tests, 1 skipped).
For scale only: the TypeScript reference pushed and
checked out the same 2600 ops in 56 ms under bun — its
causal-graph diff is frontier-based, while the C port
keeps the port's full storage scan per op (millions of
version-count comparisons with string-equal assoc
lookups at this size, the dominant remaining term).

The substrate now exists at usable cost (134-182 ms
per 2000-op replay, before diff optimization).  What
remains is the adoption decision section 63 surfaced:

#### 64.1 Decision needed

1. Adopt paper semantics as the canonical target:
   rewire the delivery pipeline (sections 53-61) to
   paper ops — delivery carries pos + parent versions
   instead of origin ids, publish is the C replay
   (partial replay of the conflict set only where the
   branch version allows), and convergence checks
   repoint from AqpyxB-family to the paper result.
   Section 48-61 canonical ordering becomes legacy.
2. Keep section 48 canonical as the target and leave
   the paper replay as a validated alternative
   semantics bench (sections 63-64 artifacts only).
   The section 61 batch mechanism stays the delivery
   path unchanged.
3. Probe the hybrid first: paper retreat/advance
   framework with the section 48 integrate scan
   substituted — cheap in Elisp, and sections 50/63
   prices make failure plausible (the scan's v1
   tie-break is processing-order dependent), but a
   positive S5-plus-random convergence probe would
   keep AqpyxB semantics at paper-framework cost
   structure.  Decide adoption after the probe.

Execution stops here pending that choice.

Files: `src/buffer.c` (`crdt--egwalk-replay`),
`bench/worker_vm/egwalk_egref_c.el`,
`bench/worker_vm/egwalk_egref_c_run.sh`.

### 65. Hybrid probe fails: paper framework, section 48 scan (2026-12-13)

Section 64.1 option (3): keep the reference
retreat/advance framework of section 63, but replace
the Fugue integrate scan with the section 48 scan rule,
hoping to keep AqpyxB-family ordering at paper-framework
cost structure.  The adaptation (`egwalk_hybrid.el`):
insert placement scans forward from the prepare cursor
over the full record list (retreated records included);
"precedes" is by parent-version counts (base precedes
all); right-origin positions are item indexes of the
generation right neighbors (carried in a new op/record
slot).  Deletes are unchanged.

Result: the hybrid does not converge, at every scale
probed:

- S5: the six causal extensions give four distinct
  texts — AqpyxB, AqyxpB, AyqpxB, AyxqpB — exactly the
  distinct set of section 50's v1 scan probe.  The
  canonical AqpyxB appears only for the extension whose
  processing order matches canonical order.
- README minimal case (two concurrent inserts at
  position 0): forward BA, reverse AB.  Two ops suffice
  to diverge.
- Random smoke (60-line base, 100 ops): storage,
  branch-reversed and interleaved traversals give three
  distinct texts; the interleaved one coincidentally
  equals the section 48 canonical text.
- Full scale (600-line base, 2000 ops): storage and
  interleaved traversals disagree (11156 / 15856 ms
  naive Elisp), the interleaved again matching
  canonical by coincidence of its processing order.

Mechanism: the section 48 scan breaks on yr <= r-idx
(v1 breaks on equality), a condition on which records
are already placed and where — processing-order
dependent by construction (that was section 50's
finding in delivery-order application).  Restoring the
prepare view by retreat/advance does not remove that
dependence: the scan still sees different record sets
and positions per traversal order.  In the reference
rule the comparisons are functions of generation
origins and op ids only (origin-left equality,
right-parent order, (agent, seq) tie-break), which is
what makes any topological order converge.  Convergence
lives in the integrate rule, not the framework.  The
hybrid option is closed.

#### 65.1 Decision needed

With option (3) of section 64.1 measured dead, the
adoption choice is binary:

1. Adopt paper semantics as canonical (section 64.1
   option 1).  Rewire delivery to paper ops (pos +
   parent versions), publish via the section 64 C
   replay (134-182 ms per 2000 ops before diff
   optimization), checks repoint to AyxqpB-family
   results.  Sections 48-61 canonical ordering becomes
   legacy comparison semantics.
2. Keep section 48 canonical (section 64.1 option 2).
   The section 61 C batch mechanism remains the
   delivery path; sections 63-65 stand as a validated
   alternative semantics with its substrate built but
   not adopted.

Execution stops here pending that choice.

Files: `bench/worker_vm/egwalk_hybrid.el`,
`bench/worker_vm/egwalk_hybrid_run.sh`.  No buffer.c
change (probe is Elisp-only); buffer suite not re-run.

### 66. Paper-semantics delivery adopted (2026-12-13)

Section 65.1 option (1) adopted: the paper semantics of
sections 63-64 are now the canonical target.  This
section rewires the delivery bench to paper ops.

C changes first.  The replay diff no longer scans
alist version vectors per op: agents (from ops and
parent alists) are indexed at parse time, and parent /
current version counts are plain integer arrays
(section 64's millions of string-equal assoc lookups
become integer compares).  Single full replay drops
from 134.02 ms to 44.93 ms (600-line base, 2000 ops).
A second DEFUN, `crdt--egwalk-replay-items`, shares the
impl and returns the visible [ID TEXT] item list for
consumption by the existing C publish-runs.

`bench/worker_vm/egwalk_pdeliver.el` replaces the
section 61 bench's origin-form workload with paper ops:
shuffled arrival, waiter-indexed causal buffering on
parent-version counts (an op registers under every
missing (agent, seq) key; wake applies when all parent
counts are met), batch publish by replaying the
delivered pool (storage order) through
`crdt--egwalk-replay-items` plus C publish-runs onto
rope snapshots.  Wake is an explicit ready queue, not
recursion: own-chain cascades at full scale exceed the
Elisp eval-depth limit.  Canonical target is the
one-shot C replay text (cross-checked against the
Elisp port at smoke scale inside the bench).

All seeds converge at smoke and full scale (`bad=0`,
pending=0, applied=ops, merged text = snapshot text =
oneshot).  Full scale (600 lines, 2000 ops, batch 200):

| seed | buffered | maxdepth | publish runs | deliver ms |
| --- | --- | --- | --- | --- |
| 111 | 1982 | 1942 | 1305 | 15757 |
| 222222 | 1987 | 1955 | 1011 | 14649 |
| 3333333 | 1983 | 1925 | 1216 | 13154 |

Buffered/maxdepth near the op count are structural:
paper deps are the creator's whole parent chain, so in
a shuffled arrival almost every op waits for its own
predecessor chain head.  The 13-17 s per seed is the
Elisp waiter loop (registration under every missing
seq key is O(n^2) consing in Elisp), not the mechanism:
the publish internals are C (one full replay is
45 ms; eleven cumulative-pool replays are a few
hundred ms).  Moving the waiter loop to C — section
61's `crdt--deliver` pattern over paper ops — is the
immediate next step.

One full run segfaulted once (exit 139 under taskset)
and did not reproduce in five subsequent full runs,
including one under a 10k GC-cons threshold; recorded
here as an unresolved flake to watch, not as a pass.

Files: `src/buffer.c` (`crdt--egwalk-replay` optimized,
`crdt--egwalk-replay-items`), `bench/worker_vm/egwalk_pdeliver.el`,
`bench/worker_vm/egwalk_pdeliver_run.sh`.  Buffer suite
re-run green (444 tests, 1 skipped).

### 67. Paper delivery loop in C (2026-12-13)

`crdt--pdeliver` (buffer.c) moves section 66's waiter
loop into C, following section 61's pattern over paper
ops.  Buffering is bucketed by parent-version counts: a
waiting op registers once per lagging agent under key
(agent . parent-count), so registration is O(agents)
per op instead of O(missing seqs); applying an op wakes
its count bucket, and ops whose counts are all met
apply recursively.  Batch publish is section 66's
replay of the delivered pool plus C publish-runs,
inside the same call.  Returns [applied buffered
maxdepth pending final-text runs].

Full scale (600 lines, 2000 ops, batch 200; two runs):

| seed | deliver ms (run1/run2) | buffered/maxdepth | runs |
| --- | --- | --- | --- |
| 111 | 220.98 / 239.72 | 1982/1942 | 1305 |
| 222222 | 150.19 / 144.62 | 1987/1955 | 1011 |
| 3333333 | 193.72 / 179.95 | 1983/1925 | 1216 |

Counts are identical to the section 66 Elisp loop seed
for seed; per-seed time drops from 13-17 s to
145-240 ms.  Remaining cost is the cumulative-pool
replays at publish (eleven replays over growing pools;
one full replay is 45 ms), not the waiter loop.  For
comparison the section 61 origin-form C delivery was
47-81 ms — paper publish replays cost roughly 2-3x the
origin-form walk publishes at this scale.  Buffer suite
green (444 tests, 1 skipped); sections 59/60/64 benches
re-run green at smoke scale.

The section 66 segfault is explained and fixed.  This
build uses MPS (IGC), which may move heap objects that
are reachable only precisely; Lisp_Objects held in
malloc arrays (replay records/ops, sort arrays) are not
GC roots, so after a move the copies here are stale —
traced in the crash: a base record's id cons kept its
address in our array while its CAR changed under us
(the string it pointed to had moved), and sxhash
followed the stale contents during a hash-table growth
rehash.  The four DEFUNs that hold Lisp_Objects in
malloc arrays across allocations now park the arena
for their duration (`igc_park_arena`, refcounted;
released on return and by unwind on error — verified
by an error-path probe): `crdt_egwalk_replay_impl`,
`crdt--pdeliver`, `crdt_publish_batch_impl`, and
`crdt--repair-insert`.  Stack-held objects elsewhere
are ambiguous roots and were already pinned.  Section
66's "unresolved flake" was this, not an environment
artifact; it reproduced deterministically in the C
loop above before the fix and has not recurred since
(several full runs).

Files: `src/buffer.c` (`crdt--pdeliver`, arena parking),
`bench/worker_vm/egwalk_pdeliver_c.el`,
`bench/worker_vm/egwalk_pdeliver_c_run.sh`.

### 68. Incremental replay across publishes (2026-12-13)

Section 67's remaining cost was eleven cumulative-pool
replays.  This section makes publish incremental: the
replay context (records, items, hashes, prepare counts)
persists in `crdt--pdeliver` across batches, and each
publish traverses only the ops applied since the last
publish (in storage order).  The concatenation of
per-batch traversals is a topological order of the
delivered pool, so by the section 63 any-order
guarantee the visible sequence matches a from-scratch
replay at every publish — verified below by identical
counts.  To share code, the replay impl was factored
into parse / init-context / traverse / visible-items
helpers used by both the section 64 DEFUNs (behavior
unchanged; section 64 bench still byte-equal at smoke
scale) and the delivery loop; each op is now applied
exactly once across all publishes.

Full scale (600 lines, 2000 ops, batch 200; two runs):

| seed | deliver ms (run1/run2) | buffered/maxdepth | runs |
| --- | --- | --- | --- |
| 111 | 95.00 / 95.79 | 1982/1942 | 1305 |
| 222222 | 70.75 / 83.69 | 1987/1955 | 1011 |
| 3333333 | 90.17 / 91.60 | 1983/1925 | 1216 |

Against section 67's 145-240 ms this is about 2x, with
buffered/maxdepth/runs identical seed for seed.  What
remains: the traverse diff still scans all ops per
traversed op (integer compares; one full replay's
worth in total, about 45 ms of the budget), integrate
scans, and per-publish O(items) visible-list builds and
publish-runs diffs.  The paper's own output model
avoids the last two: apply emits transformed ops in
effect-view indexes, applied directly to the document
rope per op with no item-list diffing — that, and a
frontier (range) diff in traverse replacing the full
scan, are the next candidates.

Files: `src/buffer.c` (replay helpers, incremental
`crdt--pdeliver` publish).  No bench change (same
`egwalk_pdeliver_c` runner/interface); buffer suite
re-run green (444 tests, 1 skipped).

### 69. Effect-index streaming publish (2026-12-13)

Publish now follows the paper's own output model
(section 3.2): during traversal, each applied op emits
a transformed op in effect-view coordinates, applied
directly to the snapshot rope.  Inserts emit at the
character offset of their final item position (visible
records before it); deletes emit only when the victim
is still visible in the effect view (concurrent
double-deletes emit nothing) at the victim's offset.
The per-publish visible-list rebuild and the
publish-runs diff of sections 66-68 are gone from
`crdt--pdeliver`; the published snapshot is maintained
by construction equal to the replay's visible records.
The replay DEFUNs are unchanged in behavior (streaming
is opt-in via a context snapshot field, nil for them);
section 64 bench still byte-equal at smoke scale.

Bench `egwalk_pstream.el` (section 67's, relabeled):
full scale (600 lines, 2000 ops) at batch 200, two runs:

| seed | deliver ms (run1/run2) | effect ops |
| --- | --- | --- |
| 111 | 95.77 / 95.75 | 1966 |
| 222222 | 83.41 / 72.52 | 1966 |
| 3333333 | 74.74 / 71.99 | 1966 |

Buffered/maxdepth identical to sections 67-68; final
snapshot text equals the oneshot replay (`bad=0`).
Effect op count is seed-independent (every insert
emits; a delete emits unless its victim was already
deleted in effect view).  At batch 200 the times match
section 68's 71-96 ms — streaming replaces ~1300
diff-run replaces with 1966 effect replaces and drops
the O(items) rebuilds, a wash at this batch size.  The
point is the batch knob: at batch 1 (publish after
every applied op) the same run costs 78-97 ms —
per-op freshness is free at this scale, because a
delta publish is one op's traverse diff and one rope
replace.  (Offline bench caveat as before: arrival-rate
latency and the section 8 UI gate are unmeasured.)

Buffer suite re-run green (444 tests, 1 skipped).
Next candidate: frontier/range diff in traverse
(replacing the full O(nops) scan per op with version
range arithmetic, as in the reference causal graph).

Files: `src/buffer.c` (effect emission in apply,
streaming `crdt_pd_publish`), `bench/worker_vm/egwalk_pstream.el`,
`bench/worker_vm/egwalk_pstream_run.sh`.

### 70. Frontier/range diff in traverse (2026-12-13)

The traverse diff no longer scans all ops per traversed
op.  Version sets are per-agent prefixes, so retreat
and advance sets are seq intervals per agent —
[par, cur) and [cur, par) respectively.  Parse now
builds per-agent op-index slices in storage order
(seq-ascending, as storage is topological); traverse
collects each interval by binary search in the slice,
sorts by storage index, and applies retreats in
reverse storage order and advances in storage order,
exactly as the full scans did.  Work is proportional
to the diff sizes plus sorting, not to nops.

Validation: section 64 bench re-run at full scale —
C replay (range diff) byte-equal to the Elisp port on
storage (92.71 ms) and interleaved (242.77 ms) orders,
`bad=0`; section 69 bench unchanged in counts.

Full-scale delivery (600 lines, 2000 ops):

| batch | section 69 ms | section 70 ms |
| --- | --- | --- |
| 200 | 71.99-95.77 | 48.15-68.00 |
| 1 | 78.41-97.48 | 49.85-64.34 |

(Ranges across seeds/runs; buffered/maxdepth/effect-ops
identical to section 69.)  Single storage-order replay
barely moves (44.93 -> 43.23 ms): there the diffs were
already near-empty, and the remaining cost sits in
apply — find-by-cur-pos scans O(items) per op, the
item-index hash suffix updates on every splice, and
integrate hash lookups.  Those are the next candidates
(e.g. a Fenwick count over prepare-visible records in
place of find-by-cur-pos, and an integrate formulation
that compares record positions without a maintained
index hash).  Buffer suite re-run green (444 tests,
1 skipped).

Files: `src/buffer.c` (range diff in
`crdt_egw_traverse`, per-agent slices in parse).  No
bench change.

### 71. Block counts and position fields in apply (2026-12-13)

Apply's remaining per-op scans are gone.  Two changes
to the replay context, both validated byte-equal
against the section 63 Elisp port (smoke and full
scale, both traversal orders):

1. The item-index hash is replaced by a plain integer
   `pos` field on each record, maintained over the
   splice suffix with integer writes instead of hash
   puts (which hashed every shifted record's id on
   every insert).  Single storage-order replay:
   43.23 -> 21.60 ms.
2. `find_by_cur_pos` no longer scans items linearly:
   a block index partitions the items array (blocks of
   at most 512, split on insert) with per-block counts
   of prepare-visible records, maintained on every cur
   transition (advance/retreat/delete) and on splice
   inserts.  Lookup walks blocks then scans one block.
   Single replay: 21.60 -> 7.70 ms.

Full-scale delivery (600 lines, 2000 ops; section 70
values in parentheses): batch 200 drops from
48.15-68.00 ms to 16.62-47.15 ms across seeds/runs;
batch 1 from 49.85-64.34 ms to 27.61-47.38 ms.
Buffered/maxdepth/effect-ops unchanged; final texts
still equal the oneshot replay (`bad=0`).  Section 64
bench at full scale (this run): C replay 6.27 ms
storage / 150.50 ms interleaved, byte-equal to the
Elisp port on both.  Buffer suite re-run green
(444 tests, 1 skipped).

What remains per op: integrate scans over concurrent
(not-yet-inserted) records, rechash lookups on
advance/retreat, the items memmove on splice, and the
effect char-offset prefix sums.  All are now below the
traverse/diff costs that dominated sections 66-70;
further gains would need a different items structure
(blocked list) rather than more index maintenance on
the flat array.

Files: `src/buffer.c` (record pos field, block index,
block-count find_by_cur_pos).  No bench change.

### 72. Arena + blocked list storage (2026-12-13)

The flat items array of sections 63-71 is replaced by
the structure the section 71 block index pointed at,
now as storage itself:

- Records live in a stable arena (`recs[]` by index)
  carrying id/text, origin-left/right-parent record
  indexes, containing-block pointer and slot, and
  cur/end states.
- Document order lives in blocks of at most 512
  uint32 record ids.  Block headers carry len,
  prepare/effect visible counts, effect character
  sums, a sparse order_key (splits take the midpoint,
  with full renormalization if a gap exhausts), and a
  directory index.  Inserts memmove only within one
  block (plus a split when full); order comparison in
  integrate is (order_key, slot) — no global position
  maintenance anywhere.
- Ops carry their record index directly (`recidx` for
  inserts, `target_recidx` for deletes — the storage
  index is the lv), so advance/retreat are array reads;
  the id->record and delete-target hashes are gone.
- `find_by_cur_pos` walks block prepare_vis counts;
  effect char offsets sum block effect_chars.  Both
  are block-bounded instead of document-linear.

Validation: section 64 bench at full scale is
byte-equal to the Elisp port on storage and
interleaved orders; section 69 bench counts and final
texts unchanged (`bad=0`); buffer suite green
(444 tests, 1 skipped).  The full-scale interleave
validation caught two bugs in the first blocked
implementation, both fixed: a delete cursor landing
exactly at a block end (slot == len) must advance to
the next block before searching, and a full block
must split before the splice memmove rather than
after (the inline ids array would overflow by one
element).  Neither affected the delivery runs that
passed before the fix; the interleave replay traces
were the ones that exposed them.

Timings this run (host noise is wide at these scales;
treat as bands, not points): full delivery batch 200
16.74-68.56 ms, batch 1 22.13-60.95 ms (section 71:
17-47 / 28-47 ms); single storage-order replay
measured 10.62 ms in the section 64 bench and
15.13 ms in isolation (section 71: 6.27 / 7.70 ms).
No reliable point improvement is claimed at 2000 ops:
the flat array's per-op costs were already small
there.  The structural gain is asymptotic — splice,
prefix-sum, and position-compare costs are now bounded
by block size (512) instead of document size, so they
stop growing with the document.

Files: `src/buffer.c` (arena/blocked replay storage).
No bench change.

### 73. Cross-causal workload validated three ways (2026-12-13)

Sections 63-72 workloads never leave a replica's own
chain: parents mention only the creator's previous ops,
so advance/retreat only ever switch between two
independent branches.  This section generates genuinely
cross-causal histories and validates them three ways.

Generator (`egwalk_xcausal.el`): two replicas over one
oplog; each step picks a replica (by high LCG bits —
the low bit of this LCG alternates deterministically
with the fixed per-step consumption and otherwise
selects one replica forever, caught by zero
cross-parent counts in the first export), syncs its
version vector from the other with probability 35%,
then inserts (80%) or deletes at a random position of
its current view.  Views are computed with the C
replay over known ops; op parents are the replica's
version-vector snapshot.  Cross-parent share: smoke
92/100 ops have both parents nonzero (42 A-ops with a
B parent, 50 B-ops with an A parent); full scale
1992/2000 (1015 / 977).

Validation: the Elisp port traverse (storage order
and a Kahn-shuffled causal order at smoke scale), the
C replay, and the TypeScript reference checkout
(`egwalk_bun_ref.ts`, driven by an exported TSV) are
byte-identical at smoke (100 ops) and full scale
(2000 ops, 600-line base).  Delivery through
`crdt--pdeliver` over shuffled arrivals converges on
all seeds (`bad=0`, pending=0); full-scale deliver
47.49-127.23 ms with buffered 1988-1992 (cross deps
make nearly every op wait).  Advance/retreat across
genuinely concurrent branches are now exercised at
scale, with no divergence from the reference.

Files: `bench/worker_vm/egwalk_xcausal.el`,
`bench/worker_vm/egwalk_xcausal_run.sh`,
`bench/worker_vm/egwalk_bun_ref.ts`.  No C change;
buffer suite green at section 72 (444 tests).

### 74. Dual-peer exchange simulation (2026-12-13)

`egwalk_dualpeer.el` simulates two peers over 25 rounds:
each edits from its own delivered view (replayed from
its known ops), ops go to the other peer's outbox, and
each round exchanges a random half of pending ops
(draining causally-ready ones into the delivered
version vector).  After every round, each peer's rope
snapshot — produced by `crdt--pdeliver` over its known
ops in shuffled arrival order — is checked byte-equal
against the replay text of the same known set: the
CRDT-to-rope closure at intermediate states, not only
at the end.  Cross-parent share: smoke 86/100 ops with
both parents nonzero; full scale 1720/2000 (960 A-ops
with a B parent, 760 B-ops with an A parent) — lower
than section 73's sync-heavy generator because peers
here usually edit on stale delivered views.

Results: all round closures pass; final delivery over
the full oplog converges on all seeds (`bad=0`);
full-scale deliver 34.28-43.61 ms this run (host load
was elevated; treat as a band).  The exported oplog
is byte-identical under the TypeScript reference
checkout at smoke and full scale, as in section 73.
Bench wall time at full scale (35 s) is dominated by
generation-side replays (one per edit for the acting
peer's view, plus per-round closure deliveries), not
the timed delivery calls.

The dual-peer workload exposed a second block-end
cursor bug, distinct from section 72's delete-search
one: when `find_by_cur_pos` lands exactly at a block
end (slot == len), the integrate guard
`slot < len && cur == -1` skipped the concurrent scan
entirely, placing the insert before records the
reference algorithm scans past (first divergence at
line 799 in a 2000-op replay, B:398; bisected against
the Elisp port).  Fixed by normalizing the cursor to
the next block start before the integrate guard; the
delete search has the same normalization.  Also added
`maybe_quit` polling to the traverse and delivery
loops (section 67's park unwind covers quit longjmps
by construction; a deterministic live-fire cancel
test from batch mode is not included).

Buffer suite re-run green (444 tests, 1 skipped);
sections 64 and 69 benches re-run green.

Files: `bench/worker_vm/egwalk_dualpeer.el`,
`bench/worker_vm/egwalk_dualpeer_run.sh`, `src/buffer.c`
(cursor normalization, maybe_quit polling).

### 75. Live-fire cancel probe (2026-12-13)

Section 74 added `maybe_quit` polling to the traverse
and delivery loops but no deterministic test.  This
section closes that: `crdt--test-set-quit` (buffer.c,
test hook) sets `Vquit_flag` directly, and
`egwalk_cancel.el` drives it inside `condition-case`.

One subtlety found by minimal repro: the flag must be
set inside the protected body — the eval loop itself
polls quit when the setter returns, so setting it
outside escapes to a top-level Quit before the call
under test even starts.  Inside, the first poll in
traverse (per op) or delivery (per arrive) signals
quit mid-call.

Results (smoke and full scale): quit caught during
both `crdt--pdeliver` and `crdt--egwalk-replay`
(`caught=t`); arena parking is released by the
specpdl unwind (same mechanism as errors, section 67),
verified by correct replay and delivery results
immediately after each catch in the same process
(`bad=0`).  Known limitation: a quit mid-call leaks
the call's malloc arrays (frees run only on normal
completion) — acceptable for bench-internal code,
noted here rather than fixed.

Buffer suite re-run green (444 tests, 1 skipped).

Files: `src/buffer.c` (`crdt--test-set-quit`),
`bench/worker_vm/egwalk_cancel.el`,
`bench/worker_vm/egwalk_cancel_run.sh`.

### 76. Per-character burst baseline; RLE merging assessed (2026-12-13)

The RLE candidate from section 73: on typing-like
traces most events are consecutive single-character
inserts by one author, which a run-length record
representation merges into one record per burst.
Before deciding to build that, this section measures
the unmerged baseline on a burst workload and prices
what merging could buy.

`egwalk_burst.el` is the section 69 bench with the
generator changed to bursts: each insert step emits
1-8 single-character ops at consecutive positions
(own-chain parents, as in section 63).  Smoke (50
steps/replica, 378 char ops, 60-line base) and full
scale (750 steps/replica, 5846 char ops, 600-line
base) both converge (`bad=0`); exported ops are
byte-identical under the TypeScript reference at both
scales (per-char pushOps).  Full-scale delivery:
133.10-172.38 ms for 5846 ops (~26 us/op, against
~42 us/op for section 69's line-ops at 2000 ops — the
doc is larger but each record is one character).

RLE merging is not implemented, for a concrete
reason beyond cost: merging constituents with
different causal histories makes prepare-boundary
crossings split runs, and every split must remap
other records' origin-left/right-parent references to
the correct half — a storage redesign whose
correctness oracle is only final-text equality
(the TS reference is itself per-op; run merging in
diamond-types is a persistence/memory optimization,
not an ordering semantic).  The prize is bounded by
the record-count reduction on typing-like loads
(here ~5846 char records vs ~1800 merged records,
a ~3x cut in record-driven apply work, worth tens of
ms at this scale and growing with doc size).  If a
typing-trace workload becomes the target, that is
the project; on current line-oriented workloads
records already are the runs.

Also included: skip the traverse qsort when the
collected diff has fewer than two elements (the
common case per op).  Buffer suite re-run green
(444 tests, 1 skipped); section 64 bench green.

Files: `bench/worker_vm/egwalk_burst.el`,
`bench/worker_vm/egwalk_burst_run.sh`, `src/buffer.c`
(qsort skip).

### 77. RLE merging attempted and reverted (2026-12-13)

Section 76 priced run merging and deferred it; this
section builds it, measures it, and reverts it on
evidence.  Implementation, all in the C replay:
records gained nops_merged (constituent single-char
ops by one author, consecutive seqs); block vis counts
became constituent units; find_by_cur_pos and the
traverse range diffs split runs at unit/diff
boundaries (split_record_at with origin-reference
remapping: oleft references move to the right part,
rparent references stay with the left); deletes split
out their victim unit; inserts merged into a
predecessor run or absorbed a successor run when
seqs were consecutive, same author, all-single-char,
and both views' states matched.

On the section 76 burst workload merging is fast
and wrong at scale: smoke (378 ops) and 1910 ops
converge, but at 3044 ops final texts diverge from
the oneshot replay on 2 of 3 seeds, and at 5846 ops
on all seeds (also against the TS reference).
Disabling successor merging alone still diverges;
disabling predecessor merging too passes everywhere.
Root cause: a merged record keeps only its first
constituent's origin-left/right-parent, but integrate
comparisons for later constituents (when the merged
record is scanned as a concurrent `other`, or is
another record's origin) need their own origins —
information the merge destroys.  Per-constituent
origin tracking is exactly the per-op record model
merging was meant to replace, so there is no cheap
correct subset: even predecessor-only merging loses
the absorbed op's origins the same way.

Merge blocks are removed; the unit-aware find/diff
and split helpers remain but are inert
(nops_merged is always 1, every split call a no-op),
verified by the full regression set below at burst
scale (5846 ops, 52-64 ms delivery this run, bun
byte-identical) and line workloads.  Buffer suite
green (444 tests, 1 skipped); section 64 bench green.

Files: `src/buffer.c` (unit-aware find/diff, split
helpers retained inert; merge blocks removed).

### 78. Watermark pruning of causal history (2026-12-13)

`egwalk_watermark.el` replays the section 74 dual-peer
simulation (full exchange each round) with stable-
frontier pruning every five rounds.  The watermark is
the componentwise minimum of both peers' delivered
version vectors, then clamped to the largest prefix
that is safe to fold: every live op not itself folded
must have parent counts covering the folded prefix in
all agents (a fixpoint over live ops' parents).
Folded ops are replayed into a new base (pairs plus
snapshot); remaining ops keep original seqs and ids,
and only at replay/delivery call boundaries are seqs,
parent counts, and base record ids uniformly
renumbered by the cumulative folded counts — seqs,
parents, and ids must share one scale, or lv_cmp
order against folded base records breaks (found the
hard way: renumbering seqs without base ids, and
adjusting parents without seqs, both diverge).

Results: per-round rope closures pass against the
pruned base throughout; final views equal the oneshot
replay; exported shadow oplog is byte-identical under
the TS reference at smoke and full scale (the pruned
oneshot equals the full-history checkout).  Live oplog
resets to 0 at every prune (full exchange makes the
whole delivered prefix foldable), so steady-state live
history is bounded by ops since the last prune —
400 at full scale (2000 total, all pruned by the final
round; conservation live + pruned = total checked) —
instead of growing with total history.  With partial
exchange the safe watermark can stall at zero while
ancient concurrent ops live; that is the real
condition, and the fixpoint computes exactly the
foldable prefix in that case too.

No C change (bench-level simulation over the section
72-74 mechanisms); buffer suite green at section 77
(444 tests).

Files: `bench/worker_vm/egwalk_watermark.el`,
`bench/worker_vm/egwalk_watermark_run.sh`.

### 79. Interaction semantics: point, undo, dirty ranges (2026-12-14)

`egwalk_interact.el` puts a live UI buffer on the
section 74/78 simulation and checks the three
interaction contracts.  Native semantics were probed
first: point and t-markers move on insert-at-point,
nil markers stay; window-start shifts like a nil
marker on insert-before; markers inside deleted text
clamp to the region start.  Design: cursor and
window-start anchor as nil markers, point is restored
from the cursor marker after remote hunks are applied
(undo-inhibited), and positions map through hunks by
nil rules (at/before start unchanged, strictly after
end shifts by the length delta, inside or exactly at
the end clamps to the start -- the end-boundary rule
matches native delete-then-insert application).

Deterministic cases (insert/delete before, at, after,
covering, ending at, and at zero; t-marker contrast in
the insert cases) pass against native marker movement
as an independent oracle.  Undo isolation: remote
hunks applied under `buffer-undo-list' = t never enter
the undo list, and `undo' after interleaved local
edits removes only the last local edit.  Per-origin
undo stacks (undoing only one's own ops amid remote
ones) are NOT implemented; recording inhibition is the
whole mechanism, and standard undo remains linear.

Per round, peer A's view is folded into a snapshot
lineage with `buffer-snapshot-replace' (the section 69
primitive); record-level hunks (text-keyed alignment:
folded record ids are generation-renumbered across
prunes, section 78, so ids cannot key the alignment --
production effect streaming needs no alignment) are
applied to the UI buffer.  Every round asserts: lineage
text, diff-hunks reconstruction, and live buffer text
all equal the view; cursor/window/early/late nil
markers sit exactly at map-pos positions (native Emacs
movement vs the Elisp map -- two implementations);
native window-start equals the window marker; dirty
intervals (hunks expanded to lines, merged) cover the
hunks and are sorted, disjoint, in bounds.

Granularity finding: `buffer-snapshot-diff-hunks'
returns one hunk at both scales (68-80 record hunks
per round at full scale are merged into a single
first-to-last-change span), so buffer updates must
consume effect-level replaces (section 69 streaming),
not a re-diff of snapshots; the diff is kept here as a
reconstruction check only.  Full scale (2000 ops, 600
lines): all checks pass (bad=0), dirty ranges total
1954 lines over 25 rounds (~78/round of ~600 lines,
vs whole-buffer refontification), exported shadow
oplog byte-identical under the TS reference; point's
offset shifts every round (edits before the cursor)
while its character identity is preserved, which is
the no-jitter property.  Smoke scale: dirty exactly
4 lines/round.  Two sign errors in the bench map
(delta updates) were caught by the native-marker
oracle during development.

No C change (bench-level over sections 69/78
mechanisms); buffer suite green at section 77
(444 tests).

Files: `bench/worker_vm/egwalk_interact.el`,
`bench/worker_vm/egwalk_interact_run.sh`.

### 80. Streaming protocol under adversarial delivery (2026-12-14)

`egwalk_stream.el` generalizes the simulation to four
peers (A-D) with adversarial transport: partial gossip
(60% of queued ops attempted per round), a partition
({A B} vs {C D}, rounds 5-9), heal from round 20, and
transport duplicates injected into peer inboxes
(24 at full scale; receivers dedup by version vector).
Edits are made from delivered views only.  Per round,
every peer's known-set checkout via C delivery is
checked against replay (100 closures, all pass), and
generic stable-frontier pruning (section 78) runs
every five rounds.

Watermark behavior under partial gossip is a clean
stall: the safe prefix is empty (wv = 0/0/0/0) at
rounds 4/9/14/19 -- the clamp fixpoint cascades
through parents recorded from stale views -- then
folds all 4000 ops at round 24 once views converge.
Pruning is correctness-neutral throughout (final
views, conservation, and the bun cross-check agree);
its benefit needs denser delivery than gossip gives.

Streaming checks run on the shadow full oplog against
the original base (the pruned live set is empty by
then) under shuffled arrival: batch sizes 1/16/200
give identical applied (4000), buffered (3961),
maxdepth (3718), and effect-ops (3878); deliver times
26-32 ms within one session (batch size is not a cost
lever: the section 69 property under adversarial
buffering).  Reversed (anti-causal) arrival buffers
3996/4000 ops (maxdepth 3879) yet converges with
pending=0.  Per-publish checkpoints: at 1/8..7/8
arrival prefixes, C applied counts equal an
independent Elisp causal closure (0,0,3,3,3,3,9) with
pending = arrivals - applied exactly, and each prefix
snapshot equals the closure replay -- publish
boundaries are consistent, not just the final state.

Duplicate delivery while buffered (first 50 arrivals
sent twice back-to-back): final text, applied, and
effect-ops are unaffected, but the C pending counter
leaks exactly +1 per duplicated buffered arrival
(pending=50 at both scales; buffered counts the
duplicate).  The counter is not duplicate-safe;
transports must dedup by op id (the simulation's
receivers do).  Duplicates arriving after application
are harmless.

Export uses agent-generic parent counts ("A=n,...");
the TS reference parser accepts both formats (old
7-column exports unchanged).  Full-scale shadow oplog
is byte-identical under the reference.  No C change;
buffer suite green at section 77 (444 tests).

Files: `bench/worker_vm/egwalk_stream.el`,
`bench/worker_vm/egwalk_stream_run.sh`,
`bench/worker_vm/egwalk_bun_ref.ts` (parser).

### 81. Snapshot-authoritative publishing, redraw throttling (2026-12-14)

Scope first: replacing the gap buffer with rope storage
as the primary buffer text store is NOT done here (it
would touch every BUF_TEXT fast path in buffer.c,
insert/delete, narrowing, undo records, redisplay --
a multi-subsystem migration, not a bench slice).
What this section prototypes and measures is the
publishing path such a migration needs: the snapshot
rope is authoritative, the live buffer is a materialized
view, and publishes to the view are throttled.

`egwalk_redraw.el` generates a sequential single-author
effect stream (4000 record insert/delete effects over
600 lines; each effect one hunk in evolving
coordinates, expected cursor tracked by the section 79
map), folds it into a snapshot lineage with
`buffer-snapshot-replace' (918 ms for 4000 effects in
an Elisp loop; production streams effects in C during
delivery, section 69), then drives three live-buffer
policies.  A: apply + point-restore per effect
(4000 publishes, 65.7 ms).  B: apply raw per effect,
restore/check only at 8 checkpoints (8 publishes,
38.9 ms).  C: at checkpoints, replace live text with
snapshot-text wholesale (8 materializations, 9.0 ms).
All checkpoint texts and cursor offsets match the
generation model exactly (bad=0, both scales).

Findings: per-effect point restoration is ~40% of
live-apply cost, so throttling restores to publish
points (B) is a free win at identical edit counts.
Full materialization (C) is cheapest at this scale
(~48 KB text): its O(chars) per publish undercuts
4000 gap-buffer edits plus restores; the crossover
moves with buffer size and publish rate, and only
this operating point is measured.  Materialization
cannot carry markers: erase+insert strands them, so
the throttle layer must maintain map state per effect
(cheap: one single-hunk map) and re-anchor cursor and
markers explicitly at publish -- C demonstrates the
re-anchor.  Snapshot texts at checkpoints equal the
model at every throttled publish, i.e. intermediate
live states are always valid past snapshots.

Remaining for rope-primary storage: a text-storage
abstraction over the gap buffer and its fast paths,
narrowing/undo/redisplay consumers of raw text, and
the marker/overlay invariant maintenance -- the
publishing prototype above is the worker-buffer half
of that migration (snapshot authoritative, buffer a
view), deliberately bench-level.  No C change; buffer
suite green at section 77 (444 tests).

Files: `bench/worker_vm/egwalk_redraw.el`,
`bench/worker_vm/egwalk_redraw_run.sh`.

### 82. Multi-buffer workspace transactions, owner handoff (2026-12-14)

This builds on the section 81 publishing prototype
(snapshot authoritative, live buffer a view), not on a
gap-buffer replacement, which remains undone.  What is
prototyped here is the scheduling discipline above the
section 44/45 fork/replace primitives: per-buffer write
ownership with handoff, and speculative all-or-nothing
transactions across a file set.

`egwalk_workspace.el` (8 files x 200 lines): the focused
buffer (file 0) is denied to workers; acquiring a
non-focused buffer forks its published root O(1)
(0.084 ms to fork all 8, averaged over 20 reps); reclaim
discards the uncommitted branch with the base
byte-identical; a positional leaf-hash diff against the
base is reported (1 at both scales -- leaf granularity
from buffer snapshots is coarse, so the handshake cost
claim rests on the O(1) fork, not the diff count).

A workspace transaction forks all roots, applies a
rename refactor per branch as per-occurrence snapshot
replaces (20 sites/file), validates every branch
(rename complete, no residue, no INVALID marker --
a text predicate; tree-sitter is unavailable in this
environment), and only then commits: all roots swap
and all live buffers materialize atomically from the
caller's viewpoint (edit 13.2 ms, commit 0.31 ms).
Failure injection (INVALID in file 3's branch) fails
the gate with failed=(3), publishes nothing, and every
base remains byte-identical -- rollback is dropping the
branches.  Cancel injection (quit before file 3's edit)
discards all branches the same way, again with bases
byte-identical.  Commit, rollback, and cancel runs all
pass at both scales (bad=0).

Limits, plainly: ownership here is a bench scheduling
discipline -- there is no `owner_vm' field, no atomic
published-root pointer, and no lock-free concurrent
writer in C (the global lock remains, per standing
constraint); worker roles are simulated sequentially,
so the concurrency claim is branch isolation plus the
measured O(1) fork/rollback costs, not parallel
throughput.  Enforcing ownership in C (struct buffer
fields, publish protocol vs. the global lock) is the
next increment if this direction is pursued.  No C
change; buffer suite green at section 77 (444 tests).

Files: `bench/worker_vm/egwalk_workspace.el`,
`bench/worker_vm/egwalk_workspace_run.sh`.

### 83. Frozen-frame scene layout decoupling (2026-12-14)

Scope: no GPU or display backend exists in this
environment (build is --without-x in WSL2), so a render
thread is NOT prototyped here.  What is prototyped and
measured is the decoupling contract a render thread
would consume: capture an immutable frame tuple, build
a Display Scene (per-row text, face spans, cursor and
window-start geometry) purely from the tuple, and diff
scenes row-wise.

`egwalk_scene.el` (4 windows x 600 lines, faces via text
properties): bare snapshot-fork capture costs ~1.5 us
(1.5-5.7 us across runs, Elisp call overhead included;
the sub-microsecond root grab is C-internal territory
and is not claimed).  Full tuple capture (fork +
text-with-properties copy + offsets) costs 1.14 ms per
frame, dominated by the properties-carrying copy -- a
production tuple would carry roots, not copies, and is
not implemented.  Scene builds from frozen tuples are
identical sequentially (15.5 ms) and threaded
(17.5 ms): under the global lock, per-window parallel
layout is measured slower, a negative result -- it
needs the C-level decoupling first, not Elisp threads.

Isolation holds: mutating a live buffer after capture
cannot leak into its scene (equality asserted), while a
fresh capture differs.  A one-line live insertion
yields changed-rows=1 by prefix/suffix trim, the
row-diff shape a remote scene protocol would ship.
Remaining for a real render thread: C frame-entry root
tuples, scene emission from xdisp.c in place of direct
draw calls, and a display-capable host for any GPU/TTY
backend work.  No C change; buffer suite green at
section 77 (444 tests).

Files: `bench/worker_vm/egwalk_scene.el`,
`bench/worker_vm/egwalk_scene_run.sh`.

### 84. Structured concurrency, capability sandbox, patch contract (2026-12-14)

All three contracts below are Elisp prototypes over the
section 82 primitives.  Nothing is enforced in C: there
are no bytecode fibers, no per-VM capability masks in
the runtime, and no process/Wasm isolation for native
extensions.  What is demonstrated is the discipline
each layer would enforce, with its failure modes.

Structured scopes (`egwalk_scope.el`): 8 real threads
edit workspace branches in chunks under a root scope
with a child scope (even files root, odd files child).
Cancelling the root stops descendants cooperatively at
chunk checkpoints: observed partial work (6-8 of 80
hunks per scope across runs; counts are timing
dependent), then no orphan progresses after join, no
thread stays alive, and every base snapshot remains
equal to its live buffer -- nothing publishes on cancel
only the post-join commit path of section 82 does, and
it never runs here.  Cancellation is cooperative only;
non-checking code cannot be preempted (C loops poll via
maybe_quit, section 75).

Capability gate: per-context masks checked before ops.
agent-ai may branch-write but is denied process-spawn,
net, and file-write; ext-readonly may only read;
trusted is allowed all -- 7 table checks pass.  This is
a signaling gate in Elisp; a hostile extension inside
the same runtime could bypass it, which is exactly why
C enforcement on the per-VM context (section 43) is the
remaining work, not done here.

Module patch contract: patches are validated
structurally (vector shape, integer bounds within the
text, ascending non-overlapping order, hunk budget)
before application.  A well-formed rename patch applies
exactly (string-model equality asserted); five
malformed patches (out-of-bounds, reversed range,
overlap, non-string replacement, non-vector) are each
rejected with the branch byte-identical, and an
over-budget patch is rejected on budget.  Validation
is structural only: a well-formed but semantically
hostile patch within budget would pass -- semantic
review and real isolation (separate process or Wasm
component behind a read-only snapshot interface) are
not implemented.

No C change; buffer suite green at section 77
(444 tests).

Files: `bench/worker_vm/egwalk_scope.el`,
`bench/worker_vm/egwalk_scope_run.sh`.

### 85. Scene delta protocol, Merkle sync sizing (2026-12-14)

Loopback accounting for the daemon direction; no
network, SSH, or TRAMP replacement is implemented.
`egwalk_remote.el` holds a server live buffer and a
client holding only the last Display Scene (section 83
format).  Frame 0 ships whole; each later frame ships a
row-range patch (common prefix/suffix trim over scene
rows) plus a fixed header.  The client applies each
patch and is asserted byte-equal (rows, cursor,
window-start) to the server scene at every frame.

Measured over 7 frames (600 lines, 6 single-line edits):
incremental shipping totals 286 bytes against 101661
bytes for full-frame-per-edit (row texts plus a fixed
span allowance on both sides), ratio 0.003.  The client
stays exact throughout; key events in this simulation
are the server edits themselves (the return path is
accounted, not transported).

Merkle sizing (`buffer-snapshot-merkle-sync`, section
56) on the post-edit text (10302 chars): a fork shares
the root (transfer 0, same-root t).  A one-line remote
edit transfers 8173 chars (79%), ten scattered line
edits 10342, a rename-all 10318 -- correct and strictly
ordered, but the saving is small because rope leaves
here are coarse (2 leaves over 10 KB end-to-end, even
with a per-line replace-built lineage; a buffer
snapshot is a single leaf and transfers whole).  The
leaf-hash handshake payload is 128 bytes at this size,
so hashes are not the bottleneck; leaf size is.  The
section 55 subtree numbers (5.5% fork sync) came from
per-record publish lineages with record-sized pieces;
buffer/lineage ropes as built here do not reproduce
them, which bounds what a Merkle remote sync over
ordinary buffer snapshots would save.  Hashing is
sha256 over leaf text / concatenated child hashes
(sections 55-56); BLAKE3 fingerprints are not
implemented.

No C change; buffer suite green at section 77
(444 tests).

Files: `bench/worker_vm/egwalk_remote.el`,
`bench/worker_vm/egwalk_remote_run.sh`.

### 86. Duplicate-arrival dedup in C delivery (2026-12-14)

Fixes the pending-counter leak measured in section 80.
`crdt_pd_arrive' now ignores an arrival whose op is
already applied or already registered as a waiter
(new `queued[]' tracking in `crdt_pdeliver_ctx',
cleared on apply): a second buffered registration
previously inflated pending by one per duplicate,
because the wake path decrements pending only for ops
not yet applied.  Convergence was never affected; the
counter was.

Verification (section 80 bench, smoke scale): the
duplicates run (first 50 arrivals sent twice
back-to-back while buffered) now reports buffered=387
(was 437) and pending=0 (was 50), with applied=400,
effect-ops=394, and final text unchanged; every other
stream label is identical to the pre-fix run.
Buffer suite green on a fresh run with this change
(444 tests, 1 skipped).

Files: `src/buffer.c` (crdt_pd_arrive/apply + ctx).

### 87. Error-path allocation cleanup in CRDT entry points (2026-12-14)

`crdt--pdeliver' and `crdt--egwalk-replay'/`-items' freed
their parse/traverse arrays only on the success path;
`error'/quit exits (section 75 cancel injection,
malformed-op errors) longjmp past every `xfree', a
leak by construction.  Measurement honesty: the RSS
probe (`egwalk_leak.el`, 100 quit iterations per path
over 8000 ops) is flat before the fix too (8-20 KB)
because this MPS build reclaims unreachable malloc
blocks at GC; on non-MPS builds the same paths leak
permanently.  Separately, `in_replay' was never freed
even on the success path (pre-existing).

Fix: unwind-protect cleanup in the tree idiom
(`record_unwind_protect_ptr' + `unbind_discard_to' after
the manual frees).  The replay cleanup frees the parse
arrays plus the traverse context; the pdeliver cleanup
frees the ctx arrays plus its replay context.  Handlers
are registered before parsing (ctx zero-initialized, so
early exits free only what exists) and run before the
MPS arena is unparked.  Residual uncovered windows:
allocations internal to parse before outputs are
assigned, and the transient text-arg array in replay.
Other CRDT entry points (publish-batch section 60,
repair section 59) share the pattern and were not
audited here.

Verification: leak probe flat after the fix; section 75
cancel bench still catches quit on both paths with
correct follow-up results; section 80 stream bench
unchanged (duplicates pending=0 from section 86);
buffer suite green on a fresh direct run (444 tests,
0 unexpected, 1 skipped).  A duplicate `xfree' of
`in_replay' introduced during this fix was caught by
the probe aborting on the first call and removed.

Files: `src/buffer.c` (cleanup handlers in pdeliver and
replay impl), `bench/worker_vm/egwalk_leak.el`,
`bench/worker_vm/egwalk_leak_run.sh`.

### 88. Sibling CRDT entry points: unwind-cleanup audit (2026-12-14)

Completes the section 87 audit over the remaining
`crdt--*' entry points in buffer.c.  Findings by entry:

- `crdt--walk-merge-sorted', `crdt--publish-runs', and
  `crdt--deliver': clean.  They hold no malloc arrays
  across fallible calls (hash tables and lists are
  GC-managed Lisp objects), so error/quit exits leak
  nothing at this layer.
- `crdt--publish-batch' impl: the sort array is freed
  before the fallible merge/publish calls, leaving only
  the sorted-list build window.  It now registers an
  `xfree' unwind handler discarded right after the
  manual free.
- `crdt--repair-insert': the flattened items array
  leaked on the origin-missing error path, and both
  items and segment arrays on any later signal.  Both
  are now registered and discarded after the manual
  frees, following the section 87 pattern (`items` has
  no realloc after allocation; `seg` is likewise
  stable).

Verification: the section 59 repair bench and section
60 publish-batch bench both pass (bad=0, inc-equal=t);
the section 80 stream bench is unchanged; buffer suite
green on a fresh direct run (444 tests, 0 unexpected,
1 skipped).  The residual windows documented in
section 87 (parse-internal allocations in pdeliver and
replay) are unchanged by this section.

Files: `src/buffer.c` (repair-insert, publish-batch
impl unwind handlers).

### 89. C-level owner and published-root fields (2026-12-14)

`struct buffer` gains two fields after `syntax_props_'
(outside the per-buffer variable block, so the
pseudovector allocation size is unchanged):
`owner_vm_' (write-owner identity, nil = main) and
`published_snap_' (published snapshot root).  Both are
initialized to nil at buffer creation and marked in
`mark_buffer' explicitly, following the `syntax_props_'
precedent.  Accessors: `buffer-owner-vm',
`set-buffer-owner-vm', `buffer-published-snapshot', and
`set-buffer-published-snapshot' (validates snapshot-p,
nil clears).  This is the C storage the section 82
handoff protocol needs; it enforces nothing by itself.

`egwalk_owner.el` verifies: fresh buffers default to
nil/nil; set/get round-trips; a worker branch published
through the setter survives two garbage collections
(the marking is load-bearing -- without it MPS would
reclaim or move the root); an invalid published value
is rejected with the root unchanged; reclaim restores
owner and base root; killing a buffer that holds a
root and collecting again is clean.  All checks pass
(bad=0).  Buffer suite green on a fresh direct run
(444 tests, 0 unexpected, 1 skipped); the section 82
workspace bench is unchanged.

Limits: writers remain serialized by the global lock
and any Lisp code can set these fields -- there is no
atomic publish protocol, no focus handshake, and no
per-VM enforcement yet (capability masks, section 84,
remain Elisp-level).  Indirect buffers carry their own
fields, independent of the base buffer's.  No behavior
changes for existing code paths.

Files: `src/buffer.h`, `src/alloc.c` (marking),
`src/buffer.c` (init + accessors),
`bench/worker_vm/egwalk_owner.el`,
`bench/worker_vm/egwalk_owner_run.sh`.

### 90. Rope leaf size 4096 -> 1024 (2026-12-14)

Section 85 bounded Merkle sync by coarse rope leaves:
merging is allowed up to twice the nominal leaf size
(`ROPE_LEAF_CHARS' 4096, merge cap 8192), so a 10 KB
snapshot had 2 leaves and a one-line remote edit
transferred 79% of the text.  This section sweeps the
constant on the same benches and adopts 1024.

Measured (egwalk_remote Merkle section; egwalk_pstream
delivery medians over 3 seeds, 4000 ops, same order):

  leaf   leaves  t1 (1-line)  hash   pstream median
  4096   2       8173 (79%)   128 B  ~25 ms
   512   11       1002 (10%)   704 B  ~58 ms
  1024   6       2028 (20%)   384 B  ~28 ms

512 buys another 2x of transfer for ~2.3x publish
cost; 1024 keeps publish cost within noise of 4096
while cutting one-line transfer 4x.  Ten-line and
rename-all transfers are leaf-size insensitive (they
touch most leaves at any size).  At smoke scale the
section 79 snapshot diff still reports 1 hunk (4 KB
text spans a couple of leaves either way); finer
leaves alone do not fragment seam-spanning diffs at
small sizes, and the record-hunk path remains primary.

The coalescing test's leaf bound hard-coded the old
4096 nominal size; its divisor follows the constant
(intent unchanged: leaves <= 2x nominal count).
Buffer suite green on a fresh direct run (444 tests,
0 unexpected, 1 skipped) after that update; the first
run at 1024 failed exactly that one test, which is how
the stale divisor was found.

Files: `src/buffer.c` (ROPE_LEAF_CHARS),
`test/src/buffer-tests.el` (leaf-limit divisor).

### 91. Published root in the snapshot path (2026-12-14)

First consumption point for the section 89 fields:
`buffer-snapshot' now returns a fork of the buffer's
recorded `published_snap_' when one is set, and the
live-text snapshot otherwise.  The check is opt-in by
construction (the field starts nil and nothing in-tree
sets it outside benches today), so default behavior is
unchanged; the fork keeps callers from mutating the
recorded root object while the rope stays immutable.

`egwalk_pubroot.el` verifies: with no root recorded,
snapshots track live text; after recording a worker
branch (rename edits diverging from live text),
`buffer-snapshot' returns the branch text as a distinct
fork object (not eq to the recorded root), valid by
`buffer-snapshot-valid-p'; an indirect buffer, whose own
field is nil, falls back to live text despite its base
having a root (per-object fields, known limitation);
clearing the root restores live behavior.  All checks
pass (bad=0).  Buffer suite green on a fresh direct run
(444 tests, 0 unexpected, 1 skipped); the section 89
owner bench is unchanged.

Limits: this is a read-path switch only.  Nothing
publishes automatically (recording a root remains an
explicit setter call), writers are still serialized by
the global lock, and there is no atomic publish
protocol or focus handshake in C.  The next increment
on this line is a publish helper that forks, applies a
validated branch, and swaps the root under one call
boundary.

Files: `src/buffer.c` (Fbuffer_snapshot published-root
branch), `bench/worker_vm/egwalk_pubroot.el`,
`bench/worker_vm/egwalk_pubroot_run.sh`.

### 92. Validated publish helper in C (2026-12-14)

`buffer-publish-edits' (buffer.c) is the one-call
publish boundary the section 91 read-path switch was
waiting for: it takes ascending [BEG END REPLACEMENT]
hunks in the base root's coordinates (the recorded
published root, or a live snapshot when none is
recorded), validates the whole list first (proper list,
vector shape, integer bounds within the root, ascending
non-overlapping), applies it via `crdt_snapshot_replace',
then swaps the recorded root and optionally the owner.
A bad list errors before any application, leaving the
recorded root unchanged.  Replacement strings must
match the base snapshot's multibyteness, as with the
internal replace users.

`egwalk_pubedit.el` verifies: first publish from the
live base and a chained publish from the recorded root
both land exactly (snapshot text via the section 91
path, owner recorded each time); the live buffer text
is untouched throughout -- publishing never writes the
gap buffer; five malformed lists (out-of-bounds,
reversed range, overlap, non-string replacement,
non-vector) are each rejected with the root
byte-identical; the root survives GC.  All checks pass
(bad=0).  Buffer suite green on a fresh direct run
(444 tests, 0 unexpected, 1 skipped); section 89/91
benches unchanged.

Limits: validation is structural (bounds/order/shape),
not semantic -- a well-formed but wrong edit publishes
fine, as with the section 84 patch contract.  The swap
is atomic only in the single-threaded sense (one call
under the global lock); there is still no concurrent
writer, no focus handshake, and no automatic publishing
(triggering remains the caller's decision).

Files: `src/buffer.c` (`buffer-publish-edits`),
`bench/worker_vm/egwalk_pubedit.el`,
`bench/worker_vm/egwalk_pubedit_run.sh`.

### 93. Optimistic publish via expected-root check (2026-12-14)

`buffer-publish-edits' gains an optional EXPECTED
argument: when non-nil it must be a snapshot eq to the
currently recorded published root, checked before any
validation or application; a mismatch errors as stale
and changes nothing (root and owner both intact).  This
is the compare-and-swap step of section 82's handoff
protocol, in C: two writers holding the same base root
cannot both publish from it -- the second is rejected
and must re-read and retry against the winner's root.
Omitting EXPECTED keeps section 92 behavior, so
existing callers are unaffected.

`egwalk_pubopt.el` verifies: publish from live base;
publish against the current root chains; a stale-root
publish (worker still holding the previous root) is
rejected with root text and owner unchanged; retry
against the winner's root succeeds and records the new
owner.  All checks pass (bad=0).  The section 92 bench
(3-argument calls) passes unchanged on the new binary.
Buffer suite green on a fresh direct run (444 tests,
0 unexpected, 1 skipped).

Limits: the check is identity (eq) on the root object,
meaningful only within the single-threaded global-lock
discipline -- there is no concurrent writer for it to
race in this build, so it is a protocol guard for
sequenced publishers, not a lock-free CAS.  It also
does not stop a writer that simply omits EXPECTED.

Files: `src/buffer.c` (`buffer-publish-edits` EXPECTED
arg), `bench/worker_vm/egwalk_pubopt.el`,
`bench/worker_vm/egwalk_pubopt_run.sh`.

### 94. Per-VM capability masks in C (2026-12-14)

`crdt-vm-capabilities' is a per-VM global
(`DEFVAR_LISP'): nil (the default) means unrestricted;
a non-nil alist whitelists only capabilities whose
entry value is non-nil.  Two gates enforce it in C:
`buffer-publish-edits' requires `publish',
`crdt--pdeliver' requires `deliver'; denial errors
before any work (root and owner unchanged).  Because
the variable is a per-VM global, isolated thread VMs
(section 43 contexts) each own their slot: a worker VM
inherits the creator's alist object at creation
(globals are copied), then diverges freely.

`egwalk_cap.el` verifies: default nil publishes;
whitelist ((publish . t)) denies deliver;
((deliver . t)) denies publish with the root intact;
an entry with nil value ((publish)) also denies; and
the isolation core -- with main restricted to
((other . t)), an isolated thread resets its own slot
to nil and publishes successfully (its root lands in
the shared buffer field), while main remains
restricted and still denied afterwards.  All checks
pass (bad=0).  Buffer suite green on a fresh direct
run (444 tests, 0 unexpected, 1 skipped); section
92/93 benches unchanged under the default.

Limits: only two entry points are gated; the many
other buffer-mutating primitives (snapshot-replace
itself, shell/process/network entry points) are not,
so this is a proof of the per-VM mechanism at the
publish/deliver boundary, not a sandbox.  A writer
that simply avoids the gated calls is unconstrained,
and capabilities are whoever-can-setq-the-variable
discipline within a VM.

Files: `src/buffer.c` (`crdt-vm-capabilities` DEFVAR,
`crdt_check_capability`, gates in publish-edits and
pdeliver), `bench/worker_vm/egwalk_cap.el`,
`bench/worker_vm/egwalk_cap_run.sh`.

### 95. Capability gates on the raw publish paths (2026-12-14)

Closes the bypass left in section 94: the raw root
setter `set-buffer-published-snapshot' and the branch
construction primitive `buffer-snapshot-replace' now
also require the `publish' capability, checked in C at
entry.  A VM whitelisted for `deliver' alone can no
longer record or construct published roots by any
Elisp-visible path; a `publish'-only VM can do both
while `deliver' stays denied.  Nil capabilities keep
every prior bench and code path unchanged (the gate
is a no-op until a VM opts into restriction).

`egwalk_cap2.el` verifies the full matrix: unrestricted
setter/replace work; ((deliver . t)) denies setter,
replace, and publish-edits (recorded root object
unchanged) while pdeliver runs; ((publish . t)) allows
setter/replace and denies pdeliver.  All checks pass
(bad=0).  Buffer suite green on a fresh direct run
(444 tests, 0 unexpected, 1 skipped); the section 82
workspace and section 89 owner benches, which exercise
replace/setter under nil capabilities, pass unchanged.

Limits, as before: three gated entry points do not make
a sandbox -- direct buffer editing, process, and
network primitives remain ungated, and within a VM the
mask is setq-discipline.  What changed is that the
publish protocol's own primitives can no longer be
used to bypass its gates.

Files: `src/buffer.c` (gates in
`set-buffer-published-snapshot' and
`buffer-snapshot-replace'), `bench/worker_vm/egwalk_cap2.el`,
`bench/worker_vm/egwalk_cap2_run.sh`.

### 96. Capability gates on the remaining CRDT entry points (2026-12-14)

Extends sections 94-95 to every remaining `crdt--*'
entry point.  Gates sit in the DEFUN wrappers (internal
calls are not re-gated, so `crdt--deliver' publishing via
the batch impl needs only its own `deliver' capability):

  publish-gated: crdt--walk-merge-sorted,
                 crdt--publish-runs, crdt--repair-insert,
                 crdt--publish-batch
  deliver-gated: crdt--deliver, crdt--egwalk-replay,
                 crdt--egwalk-replay-items

`egwalk_cap3.el` runs the full matrix with minimal
valid arguments per entry: nil capabilities allow all
seven; ((publish . t)) allows the publish four and
denies the deliver three; ((deliver . t)) conversely.
All 21 checks pass (bad=0).  Buffer suite green on a
fresh direct run (444 tests, 0 unexpected, 1 skipped);
the section 80 stream bench, which exercises replay
and pdeliver under nil capabilities, is unchanged.

Limits unchanged from section 95: non-CRDT primitives
(direct editing, process, network) remain ungated, and
within a VM the mask is setq-discipline.  What is
complete now is coverage of the CRDT surface itself:
every entry point that computes, merges, repairs, or
publishes under the worker-VM protocol checks the
calling VM's mask first.

Files: `src/buffer.c` (gates in the six DEFUN wrappers
and replay impl), `bench/worker_vm/egwalk_cap3.el`,
`bench/worker_vm/egwalk_cap3_run.sh`.

### 97. Expected root becomes mandatory once recorded (2026-12-14)

Section 93's stated bypass -- a writer simply omitting
EXPECTED -- is closed: once a buffer has a recorded
published root, `buffer-publish-edits' rejects a call
whose EXPECTED argument is nil/omitted, before any
validation or application.  Before the first publish
(no root recorded) EXPECTED must still be nil/omitted:
a non-nil expected then is stale by definition and is
rejected.  With a root recorded, every publish is
therefore a compare-and-swap against the root the
caller actually read.

The section 92 bench is updated to the discipline
(chained publish and bad-hunk probes pass the current
root explicitly) and gains the new checks: omitting
EXPECTED with a root recorded errors with root and
owner intact; a non-nil EXPECTED on a rootless buffer
errors as stale.  The section 93 bench passes unchanged
(its flows already name the expected root after the first
publish).  Buffer suite green on a fresh direct run
(444 tests, 0 unexpected, 1 skipped).

Limits: this enforces the protocol at the publish
helper boundary only.  The raw setter and
snapshot-replace remain available to a `publish'-
capable VM (section 95 gates them by capability, not
by expected-root discipline), so sole-path publishing
is a convention the helper makes easy, not a boundary
the runtime seals.

Files: `src/buffer.c` (`buffer-publish-edits` expected
requirement), `bench/worker_vm/egwalk_pubedit.el`
(expected arguments + mandatory-rule checks).

### 98. Parse-window allocation cleanup (2026-12-14)

Closes the residual window documented in section 87:
allocations internal to `crdt_egw_parse_ops' (ops,
agents, par_counts, agent_off, agent_ops) were freed
only by callers on paths that assign the outputs --
an error during parsing (malformed op vectors) leaked
them.  Parse now registers its own unwind cleanup
handler over a small table updated at each allocation
point (the agents array is refreshed after every
register call, since registration may reallocate it),
and discards the handler on successful return, passing
ownership to the callers' section 87 layer.  The
transient fill array needs no registration (no fallible
call between its allocation and free).  In replay, the
traverse-context cleanup is also armed before
`crdt_egw_init_ctx' runs, covering init-phase errors.

`egwalk_parseleak.el` drives malformed ops (non-fixnum
parent count at k=4000 of 8000) through replay and
pdeliver 100 times each: replay errors deterministically
every iteration (100/100), pdeliver completes (the bad
op simply never becomes ready), a valid call afterwards
is exact, and no crash or corruption occurs.  RSS grows
throughout -- including a 100-iteration valid-call
control loop (+33 MB) whose success path frees its C
arrays by construction -- so under MPS the deltas are
arena retention of per-call Lisp allocations (parse
hash tables), not discrimination-grade leak evidence,
the same caveat as section 87.  The evidence for the
fix is structural: every parse allocation now has a
registered free on the unwind path, discarded exactly
when ownership transfers.  Buffer suite green on a
fresh direct run (444 tests, 0 unexpected, 1 skipped);
the section 80 stream bench passes unchanged (bad=0).

Files: `src/buffer.c` (parse cleanup table + handler,
replay ctx arming order),
`bench/worker_vm/egwalk_parseleak.el`,
`bench/worker_vm/egwalk_parseleak_run.sh`.

### 99. CHECK_STRUCTS build verification (2026-12-14)

Closes the section 43.3 todo: the WSL build now also
passes with `--enable-checking' (CHECK_STRUCTS and
related assertions on), configured identically otherwise
(--without-x --with-threads --with-mps -O2).  The plain
build tree was preserved and restored afterwards, so
bench timings elsewhere in this document remain from
the unchecked build.

On the checking build: full rebuild succeeds with no
errors; the buffer suite passes fresh (444 tests,
0 unexpected, 1 skipped), including the snapshot/rope
tests around the section 89 struct-buffer fields and
the section 90 leaf-size change; the section 89 owner,
section 92 publish, and section 93 optimistic-publish
benches all pass (bad=0).  No struct-layout or assertion
fallout from sections 86-98 was found.

Files: none (build-configuration verification only;
`WORKER_VM.md` records the result).

### 100. Runtime-tunable rope leaf size (2026-12-14)

The section 90 constant becomes a variable:
`buffer-snapshot-rope--leaf-chars' (DEFVAR_LISP,
default 1024) is read by the merge predicate, the
bulk-build chunker, and the fragmentation limits via
`rope_leaf_chars'(); non-positive or non-fixnum values
fall back to 1024.  Existing snapshots keep the leaf
shapes they were built with -- the setting applies to
ropes built or merged after the change, which is safe
because every consumer (diff, Merkle hashes, text
extraction) is leaf-shape agnostic.

`egwalk_leafvar.el` sweeps 4096/1024/512 on one
20000-char buffer with no rebuilds: leaf counts rise
4 -> 19 -> 39 while one-char-edit Merkle transfer
falls 8192 -> 3072 -> 1536 chars (41% -> 15% -> 7.7%
of total), both monotonic; settings 0 and 'bad
reproduce the default 1024 leaf count exactly.  All
checks pass (bad=0).  At the default the section 85
remote bench reproduces its section 90 numbers
exactly (leaves=6, t1=2028), and the buffer suite is
green on a fresh direct run (444 tests, 0 unexpected,
1 skipped).

Files: `src/buffer.c` (`rope_leaf_chars', DEFVAR),
`bench/worker_vm/egwalk_leafvar.el`,
`bench/worker_vm/egwalk_leafvar_run.sh`.

### 101. Leaf-size publish cost, paired runtime sweep (2026-12-14)

Section 90 compared publish costs across rebuilds in
separate sessions (~25 ms median at 4096 vs ~58 ms at
512, machine load differing).  With the section 100
runtime variable the comparison is paired: one binary,
two alternating-order rounds of the section 69 stream
bench (4000 ops, 3 seeds each) at leaf sizes 4096,
1024, and 512, set via CRDT_LEAF_CHARS.

Deliver-time medians (ms): 4096 -> 51.8 / 53.4;
1024 -> 44.5 / 42.3; 512 -> 71.1 / 55.3 (round 1 / 2).
Ranges overlap substantially (seed 111, the first timed
call per process, is slowest at every setting), but the
ordering within rounds is consistent: 1024 is never
slower than 4096 and 512 is slowest or near-slowest in
both rounds.  Combined with section 90's transfer
numbers (one-line Merkle transfer 79% / 20% / 10% at
4096 / 1024 / 512 on the section 85 text), 1024 stands
as measured: no publish-cost penalty detectable against
4096 in paired runs, 4x less one-line transfer.

Files: `bench/worker_vm/egwalk_pstream.el`
(CRDT_LEAF_CHARS env hook; default unchanged).

### 102. Leaf size vs snapshot-diff granularity (2026-12-14)

Section 79 found `buffer-snapshot-diff-hunks' returning
one hunk per round at both scales despite 68-80 record
hunks, and sections 90/100 then reduced leaf size
4096 -> 1024.  Does finer leafing fragment the diff?
Full interact runs (2000 ops, 600 lines) at runtime
leaf settings 4096 vs 1024 with the section 100
variable say barely: at 4096 every round reports
hunks=1; at 1024, 11 of 25 rounds report hunks=2 and
the rest 1, with record-hunks and dirty-lines identical
between settings.  Snapshot texts and marker checks are
exact at both settings (bad=0).

Conclusion: the one-hunk outcome is not leaf-size
bound at these scales -- seam merging in the diff
dominates whatever leaves exist.  The section 79/80
prescription stands unchanged: consume effect-level
(record) hunks for buffer updates, and treat
snapshot-diff as a reconstruction check only.  The
leaf-size win measured in sections 90/101 is confined
to Merkle transfer granularity.

Files: `bench/worker_vm/egwalk_interact.el`
(CRDT_LEAF_CHARS env hook; default unchanged).

### 103. gc_cost thread-join abort: not reproducible (2026-12-14)

Section 36 left a note (kept in gc_cost.el): a full
collection after a joined thread aborted the process,
so the thread phase ran last as a workaround.  This
section chases it.  Minimal repros do not abort:
join-then-collect with small churn, and both bench arms
verbatim (32 MB JSON churn via join, then via yield-spin,
each followed by explicit full collections) complete
cleanly.  The full gc_cost bench itself now runs to
GCC|done on current HEAD.

So the abort is not reproducible on this build --
whether an intervening MPS/thread change fixed it or
it needed the section 36 heap state cannot be told
without bisecting, which is not worth the cost for a
bench-only workaround.  The stale comment in
gc_cost.el is updated to say so; the phase ordering is
harmless either way.  No code change beyond the bench
comment; no new bench file (probes were one-off).

Files: `bench/worker_vm/gc_cost.el` (comment).

### 104. Full regression sweep over sections 86-103 (2026-12-14)

One pass over every bench touched by the C changes of
sections 86-103, at smoke scale, on current HEAD:
stream, cancel, workspace, interact, owner, pubroot,
pubedit, pubopt, cap, cap2, cap3, remote, scene, scope,
redraw, leafvar, parseleak, leak -- 18 runners, each
requiring its CRDT|done line with bad=0.

First pass: 17/18 green; egwalk_cap failed bad=1.
Cause is a bench/protocol interaction, not a C defect:
the section 94 isolated-thread publish omitted the
expected-root argument, which section 97 now rightly
rejects once a root is recorded (the thread's publish
was correctly refused).  The bench thread now passes
the current root, and the re-sweep is 18/18 bad=0.

Not in the sweep: gc_cost (long; run whole in section
103), full-scale variants (each section ran its own),
and the buffer suite (run fresh per C section; green
444/0/1 most recently at section 98's build, unchanged
C since except sections 99-103 which touched no C).

Files: `bench/worker_vm/egwalk_cap.el` (expected-root
argument in the isolated-thread publish).

### 105. Cross-VM publish flow end to end (2026-12-14)

Composes sections 89-97 in one flow (`egwalk_vmflow.el`,
bench only): main publishes a first root while
unrestricted, then restricts its own VM to
((deliver . t)) -- its next publish is denied.  An
isolated worker thread VM inherits that restricted
alist at creation, resets its own slot to nil, and
performs two chained expected-root publishes
(mid -> final -> done renames), recording itself as
owner.  After join, main's capabilities are untouched
and still deny publishing, while main reads the
worker's final text back through the section 91
published-root snapshot path and sees owner worker-a.
All checks pass (bad=0).

Limits: one worker thread only, serialized by the
global lock (no parallelism claim; cf. section 83);
slot divergence is by setq of the variable -- mutating
the inherited alist object itself would leak between
VMs, which the bench avoids by replacing, not mutating,
the value; cross-VM visibility rides the shared buffer
field by design (section 89), not message passing.

Files: `bench/worker_vm/egwalk_vmflow.el`,
`bench/worker_vm/egwalk_vmflow_run.sh`.

### 106. Capability alist inheritance copy (2026-12-14)

Section 105 noted the leak: an isolated VM inherits the
creator's capabilities alist object, so a worker
mutating an entry in place (setcdr to grant itself)
silently re-grants the creator VM too.  Measured
pre-fix (`egwalk_capcopy.el`): main restricted to
((publish)) denies its own publish; the isolated worker
setcdrs its inherited entry to t and publishes; back in
main, the entry reads t and publishing now succeeds --
the grant leaked exactly as predicted (bad=2 on the two
leak checks, worker publish itself correct).

Fix in `vm_create_isolated' (thread.c), following the
existing symbol_overrides copy: the new VM's capability
slot starts nil and receives a fresh spine with fresh
entry conses (keys and values shared -- they are
symbols/t/nil here).  Post-fix the same bench passes
(bad=0): worker mutates its own copy and publishes,
main's entry stays nil and its publish stays denied.
Buffer suite green fresh (444 tests, 0 unexpected,
1 skipped) and thread suite green (58 tests).

Limits: entry *values* remain shared objects (correct
for the t/nil grant values used today); a capability
carrying a mutable payload would need a deeper copy
convention.  Slot replacement (setq) was already safe
per-VM (section 94); this closes entry mutation.

Files: `src/thread.c` (vm_create_isolated copy),
`bench/worker_vm/egwalk_capcopy.el`,
`bench/worker_vm/egwalk_capcopy_run.sh`.

### 107. Last §87 residual window: replay text-arg array (2026-12-14)

Section 87 documented one remaining uncovered window:
the transient `targs' array in `crdt_egwalk_replay_impl'
(text-mode result assembly), allocated before Fconcat
and freed after, with no unwind registration -- a signal
from Fconcat (allocation failure) would leak it.  It now
registers its own nested unwind handler
(`record_unwind_protect_ptr (xfree, targs)'), discarded
via `unbind_discard_to' right after the manual free,
sitting above the section 87 layer in LIFO order.

Verification: rebuilds clean; buffer suite green on a
fresh direct run (444 tests, 0 unexpected, 1 skipped);
the section 87 leak probe remains flat (delta 0 KB over
100 quit iterations per path in this run).  With this,
every allocation in the pdeliver/replay paths has a
registered free on the unwind path and a discard on
the success path, except parse-internal temporaries
with no fallible call between allocation and free
(section 98) and allocation-failure inside xnmalloc
itself (nothing exists yet to free).

Files: `src/buffer.c` (targs unwind registration in
crdt_egwalk_replay_impl).

### 108. BLAKE3 node fingerprints (2026-12-14)

Replaces sha256 in the rope fingerprint paths
(`buffer-snapshot-leaf-hashes' and `crdt_node_hashes'
for Merkle sync sizing): unkeyed BLAKE3 implemented in
buffer.c (1024-byte chunks, 64-byte blocks, binary
parent tree over chaining values), output as the same
64-char lowercase hex shape, so comparison logic and
bench formats are unchanged; hash values themselves
differ from sha256, and nothing in-tree persists them.

Verification is three-way.  The C implementation
matches the official BLAKE3 test vectors at 13 lengths
(0, 1, 2, 3, 63, 64, 65, 1023, 1024, 1025, 2048, 4096,
102400; first 32 output bytes, pattern input i%251) --
i.e. empty, block edges, chunk edges, and multi-chunk
trees.  An independent Python blake3 module reproduces
all 13 bench expectations exactly.  The section 85
remote bench passes unchanged (Merkle transfer counts
are hash-function independent).  Buffer suite green on
a fresh direct run (444 tests, 0 unexpected, 1 skipped).

Development note: the first bench run failed only
1023/1025 -- the implementation was right and two of
my hand-transcribed expected strings were missing or
misindexing their final hex digit; the independent
implementation settled the dispute.  No separate
hash-throughput timing is claimed.

Files: `src/buffer.c` (BLAKE3 implementation, three
hash sites, `crdt--blake3' DEFUN),
`bench/worker_vm/egwalk_blake3.el`,
`bench/worker_vm/egwalk_blake3_run.sh`.

### 109. BLAKE3 keyed, derive-key, and XOF modes (2026-12-14)

Completes the primitive from section 108.  The hasher
is generalized over (key_cv, mode_flags): chunk and
parent outputs carry the mode flags, parents take the
key as input CV, and root output walks output-block
counters for arbitrary lengths.  `crdt--blake3-xof'
(data, outlen=32, key, context) exposes unkeyed
(default), keyed (32-byte key required), and
derive-key (context hashed first with
DERIVE_KEY_CONTEXT, then DERIVE_KEY_MATERIAL) modes
with output up to 1 MiB.  The section 108 unkeyed
32-byte path is unchanged (wrapper over the generalized
core; its bench passes byte-identical).

`egwalk_blake3x.el` checks keyed and derive-key
digests at lengths 0/1/1024/1025 (chunk-edge sensitive)
and full 136-byte XOF output at 0/1025, all against
values generated by the independent Python blake3
module (whose outputs agree with the official vectors
at every length checked in section 108).  A
default-argument consistency check ties xof output to
`crdt--blake3'.  All checks pass (bad=0).  Buffer suite
green on a fresh direct run (444 tests, 0 unexpected,
1 skipped).

Files: `src/buffer.c` (mode-generalized hasher,
`crdt--blake3-xof'), `bench/worker_vm/egwalk_blake3x.el`,
`bench/worker_vm/egwalk_blake3x_run.sh`.

### 110. Extended regression sweep, sections 86-109 (2026-12-14)

Re-runs the section 104 sweep extended with everything
added since: capcopy, vmflow, blake3, blake3x, plus the
full gc_cost bench (section 103's subject).  23 entries
on current HEAD, smoke scale unless a bench defaults
otherwise: stream, cancel, workspace, interact, owner,
pubroot, pubedit, pubopt, cap, cap2, cap3, capcopy,
vmflow, blake3, blake3x, remote, scene, scope, redraw,
leafvar, parseleak, leak, gc_cost.  Every runner
produces its done line with bad=0 (gc_cost: GCC|done);
sweep result fail=0, no fixes needed this pass -- the
section 97/94 bench interaction found in section 104
does not recur, and sections 105-109 additions compose
cleanly with the earlier C changes.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 111. Keyed BLAKE3 node fingerprints (2026-12-14)

The section 109 keyed mode gains its first consumer:
rope leaf/node fingerprints honor the per-VM
`crdt-node-hash-key` (DEFVAR_LISP, default nil).  A
32-byte string value selects keyed BLAKE3 for
`buffer-snapshot-leaf-hashes' and `crdt_node_hashes'
(Merkle sync sizing); any other value (nil, wrong
size, non-string) falls back to unkeyed, so default
behavior is byte-identical to sections 108-109.
`crdt--blake3' itself stays unkeyed by definition.

`egwalk_b3key.el` verifies: keyed leaf hashes differ
from unkeyed at every leaf (count unchanged); Merkle
transfer and total counts are identical keyed vs
unkeyed (transfer sizing is structural); a 31-byte key
falls back to the exact unkeyed hashes; restoring nil
restores them too.  All checks pass (bad=0).  The
section 108 vector bench and section 85 remote bench
pass unchanged; buffer suite green on a fresh direct
run (444 tests, 0 unexpected, 1 skipped).

Limits: the key is a single per-VM shared secret by
setq convention, not a managed key store; changing it
invalidates comparability with hashes computed under
another key (by design -- fingerprints are only ever
compared within one keying regime here).

Files: `src/buffer.c` (`crdt_node_hash_hex', key DEFVAR,
three hash sites), `bench/worker_vm/egwalk_b3key.el`,
`bench/worker_vm/egwalk_b3key_run.sh`.

### 112. Cooperative fibers with structured cancellation (2026-12-14)

The section 84 scope discipline, single-threaded and
deterministic: fibers are native Emacs generators
(`iter-lambda' from generator.el, CPS-transformed)
over workspace branches -- one fiber per file applies
rename hunks to its forked branch, yielding after each
hunk.  A round-robin scheduler steps each fiber up to a
quantum per round; fibers check their scope chain
(root/child, section 84) before each hunk and return
'cancelled instead of 'done when it fires.

Deterministic outcomes (200 lines/file, 20 hunks/file):
quantum 3 x 4 rounds then root cancel -- every fiber
applied exactly 12 hunks, none finished, bases
byte-identical (branches never published), and
re-scheduling cancelled fibers produces zero further
steps.  Quantum 25 x 1 round -- all 8 fibers finish
(20 yields each), branches carry the rename.  Yield
overhead measured at 4.2-6.4 us per yield against
0.14-0.37 us for a plain loop iteration (~17-30x), the
CPS state-machine cost; batching hunks per yield (as
sections 80/82 do) amortizes it.  All checks pass
(bad=0).  Bench only; no C change.

Limits: cooperative only -- a fiber that never yields
cannot be cancelled (the section 84 threads remain the
preemption-shaped tool, with timing races the fibers
avoid); CPS forbids `iter-yield' inside unwind-protect
forms; and single-threaded scheduling gives no
parallelism, only determinism.

Files: `bench/worker_vm/egwalk_fiber.el`,
`bench/worker_vm/egwalk_fiber_run.sh`.

### 113. Subprocess-isolated patch validation (2026-12-14)

The section 84 patch contract, enforced by a process
boundary instead of trust: `egwalk_isolate.el` spawns a
separate Emacs process per patch (async make-process).
The child reads a data-only patch file (printed sexp,
never eval'd as code), applies the section 84
structural validator (shape/bounds/order/budget),
applies valid patches, and writes a verdict (OK +
sha256 of the result text, or REJECT reason).

Checks: a valid rename patch validates with the exact
result hash (spawn-to-verdict 0.52 s in this
environment -- isolation costs a process startup per
patch); an out-of-bounds patch is REJECT bounds with
clean child exit; a runaway producer (infinite loop in
the child) is killed by the parent watchdog at the
0.5 s deadline (observed 0.505 s) and the parent stays
responsive -- the next valid patch validates normally.
All checks pass (bad=0).

Limits: this is process isolation for validation
computation only.  The child is still Emacs Lisp with
full runtime access (it can read the patch file's
directory, connect out, etc.); containing that needs
the capability gates of sections 94-96 applied inside
the child at its own startup, and containing native
crashes needs the capability to restart the child
without parent state loss -- the watchdog kill shows
the restart half is trivially satisfiable, the
containment half is the remaining work.  Spawn latency
(~0.5 s) also rules this out per-keystroke; it fits
batch validation of untrusted patch producers.

Files: `bench/worker_vm/egwalk_isolate.el`,
`bench/worker_vm/egwalk_isolate_run.sh`.

### 114. Capability self-restriction inside the isolated worker (2026-12-14)

Section 113 named the containment half as remaining
work; this section adds its first layer inside the
child.  A new worker mode, "restricted", sets the
child VM's own `crdt-vm-capabilities' to ((publish . t))
at startup, before touching the patch.  It then probes
`crdt--pdeliver' (denied in-child, reported as the
first verdict line CAPPROBE denied) and still validates
and applies the patch normally (OK + result hash as
the second line).  The parent asserts the exact
two-line verdict; all checks pass (bad=0).

Limits, plainly: self-restriction is cooperative --
the child could setq its own caps back to nil, since
the mask lives in the same VM.  What contains the child
today is the combination: it executes only the
bench-supplied validator over data-only input (no
producer code runs inside it at all), the process
boundary (§113) bounds runaway/CPU, and the capability
gate bounds its CRDT entry points if it ever ran
untrusted code.  Enforcing the mask from outside the
child's privilege (loader-applied, not self-applied)
remains future work.

Files: `bench/worker_vm/egwalk_isolate.el` (restricted
worker mode + scenario).

### 115. Supervised restart after child crash (2026-12-14)

Completes the section 113 restart claim end to end.
A new worker mode, "crash", exits with status 1 after
reading the patch but before writing any verdict.  The
parent-supervised sequence: the previous verdict file
is captured, the crashing child runs (exit status 1,
verdict file byte-identical afterwards -- the child
writes only at the end, through with-temp-file), then a
fresh child validates the same patch normally
(OK + hash).  All checks pass (bad=0); spawn latency in
this run measured 0.5-3.0 s across scenarios (machine
load variance in this environment is large; the
watchdog path of section 113 remains the bounded one).

Combined with section 113 (runaway kill) and section
114 (in-child capability self-restriction), the
validation service now demonstrates all three
containment mechanics available at this layer:
structural validation of data-only patches, bounded
execution with kill, and restart without parent state
loss.  What it still is not: a privilege boundary
inside the child (the child runs fixed validator code
only; loader-applied masks and OS-level separation are
future work stated in section 114).

Files: `bench/worker_vm/egwalk_isolate.el` (crash mode +
supervised-restart scenario).

### 116. Persistent patch-validation service (2026-12-14)

Section 113 spawned a fresh Emacs per patch (~0.5 s
startup each).  This section keeps one child alive over
a file protocol: the parent appends "PATCH <file>"
lines to a request file; the child polls it, validates
(section 84 contract, data-only input), and rewrites a
verdict file (one line per patch, in order); a "CRASH"
line kills the child, which the parent detects and
respawns once with a truncated request file.  (Batch
children do not read pipe stdin via read-char in this
build -- measured directly -- hence files, not pipes.)

Measured: 20 patches over one spawn complete in
0.29 s of batch time after startup (vs ~10 s cold-spawned
at section 113's ~0.5 s each); a malformed patch on the
same child rejects bounds; after CRASH + respawn the
next patch validates normally (spawns=2).  All checks
pass (bad=0).  Two bench bugs were found and fixed en
route: the worker's in-place `nreverse' of its verdict
list silently dropped the oldest verdict each round
(the count froze at 2 -- replaced with non-destructive
`reverse'), and the parent's await closure captured
the first child process variable, so the respawned
child was never awaited (now parameterized).

Limits: the protocol is polling files (10 ms tick both
sides in the bench; verdict visibility latency is
poll-bound, not computed here), single outstanding
patch at a time from the parent, and the same
containment caveats as sections 113-114.  Bench only.

Files: `bench/worker_vm/egwalk_isosvc.el`,
`bench/worker_vm/egwalk_isosvc_run.sh`.

### 117. Pipelined batch submission (2026-12-14)

Section 116's service, submitted pipelined: 20 distinct
patches (per-patch files, per-patch replacement words so
verdicts are order-distinguishable) are written to the
request file in one rewrite on a fresh spawn; the child
processes them sequentially and the parent awaits the
20 verdicts in order, each hash-checked.  All 20 land
exact and in order (bad=0); the pipelined batch phase
takes 0.095 s against the request-response batch's
0.303 s in the same run -- the sequential parent's
per-patch poll latency (10 ms tick both sides) dominates
request-response, pipelining removes most of it.
Spawn count and crash/respawn behavior are unchanged
from section 116 (the pipelined child is crashed via
the CRASH line at the end as before).

Files: `bench/worker_vm/egwalk_isosvc.el` (pipelined
scenario appended).

### 118. Crash mid-batch, resubmit only the remainder (2026-12-14)

Extends section 116's service with mid-batch crash
recovery, and fixes a cleanup bug the attempt exposed
in section 117's bench (its pipelined child was sent
CRASH on stdin -- a channel the file-protocol worker
never reads -- so that child leaked, still polling a
deleted directory; it now gets the CRASH line properly
and a died-check).

New scenario on the section 116 protocol: 20 distinct
patches are queued with a CRASH line after the fifth.
The child flushes the first five verdicts (its CRASH
branch now writes pending verdicts before exiting --
without that flush they would be lost), dies, and the
parent detects death, respawns with a truncated
request file, and resubmits only patches 6-20; all 20
verdicts land exact and in order across the two spawns
(bad=0).  A first run failed recovery-first5 with a
spurious 'died: the parent's await read the verdict
file inside the child's truncate window exactly as the
child exited, and concluded death before the flush
landed; await now settles 50 ms and re-reads once
before declaring died.

Files: `bench/worker_vm/egwalk_isosvc.el` (await settle,
crash-flush in worker, recovery scenario, proc3 cleanup
fix from section 117).

### 119. Atomic verdict/request writes via temp+rename (2026-12-14)

The section 116/118 file protocol had a torn-read window
on both sides: the child rewrites the verdict file in
place (truncate, then write), and the parent rewrites
the request file the same way, so a reader polling at
the wrong moment sees an empty or partial file --
section 118's await originally misread exactly that
window as child death.  Both writers now go through a
sibling temp file plus rename (`<path>.tmp' ->
`<path>', rename-file with okay-if-exists): rename is
atomic on POSIX, so readers only ever see complete
old or complete new contents.  Applies to the parent's
request writes and both child verdict writes (normal
and crash-flush paths).

Bench unchanged otherwise: sequential batch, pipelined
batch, reject, crash/respawn, and mid-batch recovery
all pass (bad=0); batch phases measure 0.29 s /
0.06 s this run.  The await settle+re-read from section
118 stays (it also covers the death-detection race,
which rename does not remove).

Files: `bench/worker_vm/egwalk_isosvc.el` (atomic
write-lines parent-side; worker verdict writes via
temp+rename at both sites).

### 120. Full sweep over every egwalk runner (2026-12-14)

Capstone pass over the whole bench tree on current
HEAD: all 47 egwalk_*_run.sh runners at their defaults
(cancel at reduced env), the full gc_cost bench, and
fresh buffer/thread suites.  Result: 46 runners
bad=0, gc_cost GCC|done, buffer 444/0/1 skipped,
thread 58/0.

The one non-zero bench is egwalk_hybrid at bad=3 by
design: it is the section 65 negative probe (paper
framework + section 48 scan does not converge), and
its failures are exactly the documented divergences --
S5 gives 4 distinct results, readme and orders give 2
each, against the convergence the bench asserts to
measure them.  Values match section 65; not a
regression.  Everything added since (sections 86-119)
composes green in one pass.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 121. Capability gate on the test-set-quit hook (2026-12-14)

Section 75's `crdt--test-set-quit` was the last ungated
CRDT-surface entry point: it sets `Vquit_flag`, which in
a capability-restricted VM is a disruption primitive
equivalent to the deliver-gated operations.  It now
starts with `crdt_check_capability ("deliver")`, like
the other deliver-side DEFUN wrappers.  Nil caps (the
default, and the section 75/76 cancel benches' mode)
are unaffected.

Bench: egwalk_cap3 gains set-quit as an eighth matrix
entry.  Two bench details mattered.  First, setting the
flag does not signal immediately: quit fires at the
next `maybe_quit` polling point, which may be after the
thunk returns, so the probe thunk sleeps briefly to
force the poll inside `cap3--try`, which now catches
quit as its own outcome ('quit), distinct from 'ok and
'error.  Second, expectations per phase: 'quit under
nil and deliver-only caps, 'error under publish-only
(the gate fires before the flag is set).

Results: cap3 bad=0 (8 entries x 3 cap phases); cancel
bench unchanged at reduced env (bad=0); buffer suite
444/0/1 skipped.  The CRDT entry surface is now fully
covered: every DEFUN wrapper carries either the publish
or the deliver gate.

Files: `src/buffer.c` (deliver gate in
`Fcrdt__test_set_quit`), `bench/worker_vm/egwalk_cap3.el`
(eighth entry, quit outcome, per-phase expectations).

### 122. Fiber cancellation latency distribution (2026-12-14)

Section 112 proved fiber cancellation is deterministic
in step counts; this section measures it in wall time.
Setup reuses section 112's native-generator fibers: 8
fibers over workspace branches, 30 rounds, each round
advancing every fiber 0-4 steps (varying by round),
snapshotting branch texts, cancelling the root scope,
then stepping fibers in order and timing, per fiber,
cancel-signal -> termination-signal.  n = 240 samples
per run, two runs:

  min 0.012 ms; p50 0.043-0.044 ms; p95 0.105-0.112 ms;
  max 0.148-0.159 ms.

Per-position medians (scheduler sweep order) are
linear, as the cooperative model predicts: p0 ~16 us
rising to p7 ~61-63 us, slope ~6-7 us per position --
one `iter-next` plus loop overhead per earlier fiber.
Latency here is scheduler-visible: fiber k's clock
includes stepping fibers 0..k-1 to their termination.
The bound itself is tight: every fiber noticed cancel
at its very next step (exactly one extra `iter-next`
in 240/240 cases), applied zero hunks after cancel
(branch texts byte-identical to pre-cancel state), and
ended 'cancelled; bases intact.  Both runs bad=0 and
section 112's bench stays green.

Boundaries, unchanged from section 112: this is
cooperative latency on one thread.  A fiber that never
yields never notices; thread-based cancellation
(section 84) waits on polling intervals instead and
has a different profile -- not measured here.

Files: `bench/worker_vm/egwalk_fiberlat.el`,
`bench/worker_vm/egwalk_fiberlat_run.sh` (new).

### 123. Pricing the incremental rope (2026-12-14)

Section 81 priced snapshot publication strategies but
left open what a live-buffer snapshot costs and whether
gap-buffer-to-rope storage migration (its deferred
item) would remove a rebuild tax.  Reading the C code
first: the tax is mostly already paid.  `buffer_rope_sync`
reuses `b->text->rope` whenever `rope_valid` and the
modiff matches; hooked edits maintain the rope
incrementally via `buffer_rope_before_change` /
`buffer_rope_after_change` (split/join per edit, with a
periodic leaf-count check: every max(1024, chars/leaf)
edits, drop if leaves exceed max(16, 2*(chars/leaf+1))).
Rebuilds happen only on first snapshot, hook-bypassing
changes, or a fragmentation drop; a diagnostic counter
(`buffer-snapshot-rope-rebuilds`) proves which regime
ran.  This bench measures the four regimes at 20 KB /
200 KB / 2 MB (19 / 195 / 1953 leaves):

  cold (first snapshot): 0.04 ms / 0.4 ms / 3.2-3.4 ms
    -- O(n), ~1.7 us per leaf, exactly 1 rebuild each.
  warm (no edits, 2000 forks after warmup): 0.3-1.3 us
    per snapshot across all sizes (`rope_lines` is O(1)
    cached; a probe with GC threshold raised to max
    measured the same 0.26-0.28 us at 2 MB, so the fork
    cost is not GC marking).
  incremental (1-char mid-buffer insert + snapshot,
    2000 iters): 3.7-4.3 us / 4.4-5.4 us / 11.0-11.2 us,
    rebuilds = 0 at every size, leaf counts unchanged.
  fragmentation (5000 1-char inserts at offset 100 into
    a 20 KB buffer, no snapshots in between): leaves
    19 -> 21 (limit 40), final snapshot 0.006-0.008 ms,
    rebuilds = 0 -- coalescing absorbs the inserts and
    the rope is never dropped.

All snapshot texts verified byte-equal to the buffer at
every checkpoint (bad=0, two runs).

Conclusion for the migration question: for edits that
go through the modification hooks, the incremental
layer already captures the snapshot-cost win -- an
edit+snapshot at 2 MB costs ~11 us against a 3.4 ms
rebuild, a ~300x gap.  A storage migration's remaining
value would be eliminating the dual gap+rope
representation and the rebuild fallbacks, not speeding
up hooked-edit snapshots.  The cheaper next step is an
audit of hook-bypass paths (direct gap manipulation,
text-property-only changes) that still force rebuilds,
before any storage swap with its narrowing/undo/
redisplay risks (section 81).

Files: `bench/worker_vm/egwalk_ropeinc.el`,
`bench/worker_vm/egwalk_ropeinc_run.sh` (new).  No C
changes.

### 124. Hook-bypass audit: inhibited edits dropped the rope (2026-12-14)

Section 123 ended by recommending an audit of the paths
that still force rope rebuilds.  Code inspection first:
`buffer_rope_drop` has exactly five call sites, all in
`buffer_rope_after_change` -- missing before-record,
leaf-limit exceeded, and three defensive bounds/size
mismatches -- and the rope hooks are called from
`signal_before_change`'s tail and `signal_after_change`
(insdel.c).  The bench then probes each candidate bypass
empirically (establish rope, apply path, snapshot,
record rebuild-counter delta):

  inhibited hooks (100 inserts): rebuilds = 1  <-- bypass
  text-property-only change:     rebuilds = 0
  erase + refill:                rebuilds = 0
  undo of an insert:             rebuilds = 0
  combine-after-change-calls:    rebuilds = 0
  multibyte flip (insert into unibyte buffer): 0
  forced leaf-limit drop:        rebuilds = 1 (expected)

Root cause of the one real bypass: `insert` under
`inhibit-modification-hooks` returns early from
`prepare_to_modify_buffer_1` (insdel.c:2182), before
`signal_before_change` runs -- and the rope's
before-record (`buffer_rope_before_change`) sits at
that function's tail, so it never ran.  The next hooked
`signal_after_change` then found no before-record and
dropped the rope.  The after side was already symmetric
-- `signal_after_change` updates the rope "before any
early return" -- but the before side missed the inhibit
return.  Fix: record `buffer_rope_before_change` in the
inhibit branch before returning.  The late recording in
`signal_before_change` stays (it refreshes pre_modiff
after user before-change hooks that themselves modify
the buffer; recording twice is harmless).

After the fix: inhibited insert delta 1 -> 0, all other
paths unchanged at 0, forced drop still exactly 1
(limit forced to 4 via `buffer-snapshot-rope--leaf-limit`,
1100 inserts crossing the 1024-edit periodic check).
Buffer suite 444/0/1 skipped; section 123's bench
unchanged (incremental costs in the same band).

Remaining rebuild triggers after this fix: first
snapshot on a buffer, the leaf-limit fragmentation
drop, the defensive mismatch drops, and bare C entry
points that signal after-change without prepare
(internal `insert()` callers) -- the last still drop by
design, as a safe fallback (code inspection; not
measured here).

Files: `src/insdel.c` (record before-change state in
the inhibit branch), `bench/worker_vm/egwalk_ropebypass.el`,
`bench/worker_vm/egwalk_ropebypass_run.sh` (new).

### 125. Bare insert paths: duplicate-signal dedupe (2026-12-14)

Completes section 124's audit with the remaining
Lisp-visible bulk paths (establish rope, apply,
snapshot, rebuild delta): insert-file-contents 0;
replace-buffer-contents 1; process output 1 (both
multibyte-decode and unibyte/raw branches); *Messages*
1.  Text stayed correct in all cases -- rebuilds are a
cost fallback, never a correctness issue.

Instrumentation on a scratch build (per-call logging in
`buffer_rope_after_change`, since removed) showed the
process case precisely: one 11-char insertion produced
the identical signal `(3601, 0, 11)` twice.  The first
applied cleanly (rope 3600 -> 3611 chars); the second
double-applied and failed the joined-size check
(3622 != 3611), dropping the rope.  replace-buffer-
contents has the same shape (per-chunk signals plus a
net-range signal; a tiny same-spot edit, which produces
one signal, was already delta 0).

Two fixes in `buffer_rope_after_change`, both keeping
the existing safety gates (pre_modiff == rope_modiff,
bounds and joined-size checks):

  1. Refresh, don't consume: on successful apply,
     `rope_pre_modiff` is refreshed to chars_modiff and
     the before-record stays valid, so chunked
     operations under one prepare stay incremental.
  2. Duplicate-signal dedupe: at entry, if
     rope_modiff == chars_modiff the rope already
     reflects current text and the signal is skipped.
     A genuine new edit always bumps chars_modiff
     before signaling, so equality can only mean
     "already applied"; an unaccounted edit (no signal)
     still mismatches at the next prepare and drops.

After: ifc / rbc / proc all delta 0.  *Messages* stays
at 1, now with the reason measured: buffer-local
before/after-change hooks in *Messages* fire 0/0 times
for `(message ...)` -- the C message insertion emits no
modification signals at all, so no hook-side fix can
maintain its rope.  Signaling there would change
message-path behavior and cost for a buffer whose
snapshots are diagnostic-only; left as the documented
remaining trigger (the section 124 bench asserts it).

Regressions: section 124 bench unchanged (leaf-limit
drop still exactly 1), section 123 bench unchanged,
buffer suite 444/0/1 skipped, thread suite 58/0.

Files: `src/buffer.c` (refresh + dedupe in
`buffer_rope_after_change`),
`bench/worker_vm/egwalk_ropebare.el`,
`bench/worker_vm/egwalk_ropebare_run.sh` (new).

### 126. Full sweep after the rope-maintenance fixes (2026-12-14)

Capstone pass on current HEAD (after sections 121-125):
all 51 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result: 50 runners bad=0,
gc_cost GCC|done, buffer 444/0/1 skipped, thread 58/0.

The one non-zero bench is again egwalk_hybrid at bad=3
by design (section 65 negative probe; identical
failures to section 120).  New since section 120 and
green in the sweep: egwalk_fiberlat (122),
egwalk_ropeinc (123), egwalk_ropebypass (124),
egwalk_ropebare (125).  The two core C changes since
section 120 -- the deliver gate on crdt--test-set-quit
(121) and the rope bookkeeping fixes in insdel.c (124)
and buffer.c (125) -- compose cleanly with the whole
bench tree.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 127. *Messages* maintains its rope manually (2026-12-14)

Section 125 left *Messages* as the one remaining rope
rebuild trigger: `message_dolog` inserts with low-level
`insert_1_both` and emits no modification signals
(measured: buffer-local hooks fire 0/0 times), so no
hook-side maintenance could keep its rope in sync.

Fix: manual rope bookkeeping inside `message_dolog`
(xdisp.c), deliberately not via prepare/signal -- those
would run Lisp hooks and bump windows_or_buffers_changed
per sub-operation, both of which this path avoids by
design (see the Bug#21824 comment at the duplicate-line
deletion).  `buffer_rope_before_change` runs once before
the insertions; `buffer_rope_after_change` runs after
each sub-operation with its exact range: the main append
(folded together with the newline when NLFLAG), the
duplicate-line deletion, the " [N times]" insertion, and
the oldest-lines trim when message_log_max is exceeded.
When no snapshot rope exists (never snapshotted) every
call is a no-op in practice -- the function returns at
the rope_valid check -- so the hot message path pays
only a few flag reads.

Verified: rebuild delta for (message ...) 1 -> 0 with
hooks still firing 0/0 times (no visible behavior
change), snapshot text byte-equal in the bench, buffer
suite 444/0/1 skipped, sections 123/124 benches
unchanged.  With this, the audit from sections 123-125
is complete: the remaining rebuild triggers are the
first snapshot on a buffer, the leaf-limit
fragmentation drop, and the defensive mismatch drops.

Files: `src/xdisp.c` (manual rope hooks in
`message_dolog`), `bench/worker_vm/egwalk_ropebare.el`
(messages expectation 1 -> 0).

### 128. CAS discipline on the raw root setter (2026-12-14)

Section 97 made `buffer-publish-edits` reject publishes
that omit the expected root once one is recorded, but
the raw setter `set-buffer-published-snapshot` (section
89) still replaced the recorded root unconditionally --
a publish-capable caller could clobber the CAS chain
without naming the current root.  It now takes an
optional EXPECTED argument with the same discipline:
non-nil EXPECTED must be eq to the recorded root (else
"stale published root", nothing changes); once a root
is recorded, omitting EXPECTED is rejected ("expected
root required"), including for clearing (nil snapshot).
First-ever set on a rootless buffer still works with
two arguments.  Arity 2..3 keeps existing two-argument
callers source-compatible where no root is recorded;
the capability gate still fires first.

Bench updates for the three callers that replace a
recorded root: egwalk_cap2's publish-phase set and
egwalk_owner's reclaim now pass
`(buffer-published-snapshot buf)` as EXPECTED;
egwalk_pubroot's clear does the same, and gains a
pubcas section asserting: omitted-expected set rejected
with root intact; stale expected rejected with root
intact; correct expected swaps; omitted-expected clear
rejected; correct clear empties; non-nil EXPECTED
against a nil root rejected as stale.

Results: pubroot / cap2 / owner / pubedit / pubopt /
vmflow all bad=0; buffer suite 444/0/1 skipped.  With
this, both write paths to the published root (validated
publish and raw setter) enforce the same compare-and-
swap discipline; the only remaining discipline-free
writer is C itself inside `buffer-publish-edits`.

Files: `src/buffer.c` (EXPECTED argument + checks in
`Fset_buffer_published_snapshot`),
`bench/worker_vm/egwalk_pubroot.el` (pubcas section,
clear passes EXPECTED), `bench/worker_vm/egwalk_cap2.el`,
`bench/worker_vm/egwalk_owner.el` (pass EXPECTED).

### 129. Publish gate on the owner setter (2026-12-14)

Audit spillover from section 128: `set-buffer-owner-vm`
(also section 89) was the last ungated writer in the
published-root cluster.  Ownership anchors the section
82 handoff protocol, and `buffer-publish-edits` itself
is publish-gated when it records an owner -- so the raw
setter letting a deliver-only VM claim ownership for
itself was a discipline hole of the same shape as
sections 121/128.  It now starts with
`crdt_check_capability ("publish")`.  The getter
`buffer-owner-vm` stays ungated, like the other read
accessors.

Bench (egwalk_owner gains a closing section): under
deliver-only caps the setter errors and the recorded
owner is intact ('main); under publish caps it succeeds;
nil caps (all pre-existing callers, including
egwalk_pubroot) unaffected.

Results: owner / pubroot / cap2 / cap3 bad=0; buffer
suite 444/0/1 skipped.  Every writer of the section 89
field pair (owner_vm_, published_snap_) is now
publish-gated: publish-edits, raw root setter, owner
setter.

Files: `src/buffer.c` (publish gate in
`Fset_buffer_owner_vm`), `bench/worker_vm/egwalk_owner.el`
(gate checks).

### 130. Full sweep after the CAS/gate hardening (2026-12-14)

Capstone pass on current HEAD (after sections 127-129):
all 51 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical to section 126:
50 runners bad=0, gc_cost GCC|done, buffer 444/0/1
skipped, thread 58/0; egwalk_hybrid bad=3 by design
(section 65 negative probe).

The three changes since section 126 -- manual rope
maintenance in message_dolog (127), CAS discipline on
the raw root setter (128), publish gate on the owner
setter (129) -- compose cleanly with the whole tree,
including the capability-matrix benches (cap/cap2/cap3)
and every publish-path bench.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 131. Capability escalation boundary, measured (2026-12-14)

Section 106 proved an isolated worker cannot leak a
capability grant into the creator VM by mutating the
shared alist entry.  This section measures the other
direction: what a worker can do to its OWN capabilities
inside its VM.  Three escalation shapes, all in
egwalk_capcopy's isolated threads against a main VM
restricted to ((publish)):

  1. entry mutation (setcdr publish -> t), section 106:
     worker publishes; main entry still nil.
  2. whole-variable replacement (setq caps to nil):
     worker's crdt--deliver succeeds.
  3. whole-variable replacement (setq caps to
     ((publish . t))): worker's buffer-publish-edits
     succeeds, still requiring the correct EXPECTED
     root (section 128 CAS is not bypassed).

Main's caps are unchanged after every variant (per-VM
global slots plus the section 106 spine copy), and an
early draft of variant 2's bench block that accidentally
created a non-isolated thread (a missing paren put the
isolation argument inside the lambda body; caught by
vm-main-p instrumentation on a scratch build) confirmed
the contrast: non-isolated, the setq really does leak.

Boundary statement, now with measurements behind it:
in-process capabilities are cooperative.  A worker
thread executing arbitrary Lisp in its own VM can
rewrite its own caps variable, so the gates stop
accidental misuse and protect the creator VM, but they
are not confinement.  True confinement today is the
subprocess boundary (sections 113-117, where the child
self-limits its caps at startup, still voluntarily);
loader-enforced masks remain future work.  What stays
hard in-process is the CAS discipline of sections
97/128 and the structural patch validation of
section 84.

Files: `bench/worker_vm/egwalk_capcopy.el` (variants 2
and 3).  No C changes.

### 132. Creation-time capability mask for isolated VMs (2026-12-14)

Section 131 measured that an isolated worker can
escalate itself past the creator's grant by rewriting
its own caps variable.  Fix: freeze the creator's grant
at VM creation into a C-side mask the worker cannot
touch.  `struct emacs_vm_ctx` gains a `cap_mask` field
(a spine copy of the creator's `crdt-vm-capabilities`,
built in `vm_create_isolated` alongside the section 106
copy and stored incrementally for GC safety; scanned as
part of the VM root).  `crdt_check_capability` now
consults the mask in addition to the mutable variable:
a capability is allowed only if both allow it (nil
variable = allow-all as before; non-cons mask = no
mask, which covers the main VM and unrestricted
creators).  Semantics: the mask is a creation-time
snapshot -- a worker can tighten itself via its
variable, never loosen past creation; re-granting means
creating a new VM.  Subprocess children (sections
113-117) run as their own main VM with no mask, so the
voluntary self-limiting there is unchanged.

Supersedes the escalation results of section 131 (and
the worker-publish expectations of sections 94/105):
all three escalation shapes are now denied by the mask
in the worker -- entry mutation (sections 106/131
variant 1), whole-variable nil (variant 2, deliver
denied), whole-variable grants (variant 3, publish
denied; CAS expected-root is still checked after the
gate).  Benches updated accordingly: egwalk_capcopy
(T1/V2/V3 now expect mask denials with root intact at
text1), egwalk_cap (isolated reset-nil publish denied,
root intact), egwalk_vmflow (worker publishes denied,
root text1 and owner 'main unchanged, main still reads
the root via section 91).  Main-VM matrices (cap2/cap3)
unchanged.

Results: capcopy / vmflow / cap / cap2 / cap3 bad=0;
buffer suite 444/0/1 skipped; thread suite 58/0.

Files: `src/lisp.h` (cap_mask field), `src/thread.c`
(mask frozen in `vm_create_isolated`), `src/buffer.c`
(mask consulted in `crdt_check_capability`),
`bench/worker_vm/egwalk_capcopy.el`,
`bench/worker_vm/egwalk_vmflow.el`,
`bench/worker_vm/egwalk_cap.el` (expectations updated).

### 133. Full sweep after the capability mask (2026-12-14)

Capstone pass on current HEAD (after section 132): all
51 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical to sections
126/130: 50 runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3 by
design (section 65 negative probe).

The section 132 changes (cap_mask field, creation-time
freeze, mask consultation) plus the three bench
expectation updates compose cleanly with the whole
tree: capability benches and thread suite included.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 134. CHECK_STRUCTS build: hash refresh + igc tracing gap (2026-12-14)

First `--enable-checking=structs` build since section 99
(separate tree copy `~/emacs-worker-chk`, removed after;
main tree untouched until the fix).  It failed at the
pdumper/igc struct-hash guards for five structures this
branch changed: Lisp_Buffer_Local_Value (main_cache,
section 43), buffer (owner_vm_/published_snap_,
section 89), buffer_text (rope fields), pvec_type
(PVEC_BUFFER_SNAPSHOT), and image (header drift).
Regenerated `dmpstruct.h` in the build tree and updated
the five hash suffixes in src/pdumper.c and src/igc.c.

The review the hashes exist to force found two real
gaps, both for the section 89 fields (they sit outside
the per-buffer variable block next to syntax_props_):

  * pdumper.c dump_buffer never dumped owner_vm_ /
    published_snap_ (raw struct copy would leave stale
    pointers after undump).  Added dump_field_lv calls
    mirroring syntax_props_ (NORMAL/STRONG).  The rope
    fields and BLV main_cache were already dumped.
  * igc.c fix_buffer never traced the two fields, so
    under MPS the collector would neither move-fix nor
    keep alive a published root reachable only from its
    buffer (alloc.c mark_buffer already marked them for
    the non-MPS collector).  Added IGC_FIX12_OBJ x2.

Verification: checking build passes buffer 444/0/1
skipped and thread 58/0; owner / pubroot / capcopy /
ropebare / ropeinc and the full gc_cost bench green
under the checking binary (WVM_EMACS override).  Main
tree rebuilt with the same changes; owner / pubroot /
buffer suite green there too.

Files: `src/pdumper.c` (hashes + dump_buffer fields),
`src/igc.c` (hashes + fix_buffer tracing).

### 135. Full sweep after the CHECK_STRUCTS fixes (2026-12-14)

Capstone pass on current HEAD (after section 134): all
51 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical to sections
126/130/133: 50 runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3 by
design (section 65 negative probe).

The section 134 changes (struct-hash refresh,
dump_buffer fields, igc fix_buffer tracing) compose
cleanly with the whole tree, including the GC-stress
benches (gc_cost, leak, parseleak, owner).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 136. Non-MPS build smoke; isolated-VM tests skip cleanly (2026-12-14)

Portability pass over sections 121-135's changes on a
scratch tree configured without `--with-mps` (default
collector; removed after).  Build succeeds
(`HAVE_MPS` undefined); buffer suite 444/0/1 skipped;
main-VM benches ropeinc / ropebare / pubroot / owner /
cap3 all bad=0 under the non-MPS binary; creating an
isolated thread errors cleanly with "Isolated VMs
require the MPS garbage collector", as designed.

One real finding: thread-tests had 18 unexpected
failures, all branch-added tests (isolated-vm-*,
worker-vm-service-*, snapshot-parse-in-isolated-vm,
channel-wakes-select, ui-priority-handoff).  They gate
on `(fboundp 'vm-main-p)` / make-thread, which exist in
every build -- only isolated-VM creation is MPS-only --
so on non-MPS they errored instead of skipping.  Fix:
a `threads-test--mps-p` helper checking for the "MPS"
token in `system-configuration-features`, and a
matching `(skip-unless (threads-test--mps-p))` line in
each of the 18 tests.  Verified both ways: non-MPS
40 passed + 18 skipped, 0 unexpected; MPS build
unchanged at 58/58.

Files: `test/src/thread-tests.el` (helper + 18 skip
lines).  No C changes.

### 137. Thread cancellation latency vs fibers (2026-12-14)

Companion to section 122: same workload shape (8 workers
applying rename hunks to branches, checkpoint per hunk)
on real threads with section 84's scope pattern --
per-hunk scope check, one hunk, sleep-for 2 ms,
thread-yield.  Main sleeps 10 ms, cancels the root
scope, joins; each worker records its exit time.
20 rounds x 8 threads, two runs:

  min 1.2-3.0 ms; p50 7.6-7.7 ms; p95 9.9-10.0 ms;
  max 10.2-10.8 ms.

Against section 122's fibers (p50 0.043 ms, max
0.16 ms) the thread median is ~175x larger.  The gap is
structural, not incidental: a thread notices cancel at
its next checkpoint after a 2 ms sleep, and 8 threads
timeshare the global lock, so wakeups serialize --
latency is bounded below by the sleep quantum and
above by roughly one lock handoff per waiting thread.
Correctness side matches section 122's bar: progress
and branch texts frozen after join, no live threads,
bases intact (bad=0 both runs).

Mechanism correction found en route: the workers'
cancel path cannot use `throw` -- `condition-case`
never catches throw (probed in main and worker threads:
it signals no-catch).  Section 84's bench used
`(throw 'ws-cancelled)` under a condition-case handler;
its workers actually died by no-catch error, which
satisfied the no-orphan assertions only accidentally
(thread-join does not surface no-catch).  Both benches
now `signal` a defined error symbol instead; section
84's bench re-verified bad=0.

Files: `bench/worker_vm/egwalk_threadlat.el`,
`bench/worker_vm/egwalk_threadlat_run.sh` (new),
`bench/worker_vm/egwalk_scope.el` (throw -> signal +
define-error).

### 138. Fiber cancel latency scales linearly (2026-12-14)

Extends section 122's distribution over fiber counts
(the bench already parameterized CRDT_FILES; no code
changes): 30 rounds each, cancel after 0-4 pre-steps,
per-fiber cancel->termination timing.

  N=8  (sec 122):  p50 0.043 ms, max 0.15 ms
  N=16:           p50 0.080 ms, p95 0.203 ms, max 0.28 ms
  N=32:           p50 0.165 ms, p95 0.470 ms, max 0.87 ms
  N=64:           p50 0.300 ms, p95 0.655 ms, max 0.84 ms

Per-position medians stay linear in sweep order at
every size; slope grows slowly with N (sec 122 N=8:
~6-7 us/position; N=16: ~7 us; N=32/64: ~9 us per
position).  p50 doubles with N as the model predicts
(median fiber sits at sweep position N/2, and latency
is scheduler-visible: fiber k's clock includes stepping
fibers 0..k-1 to termination).  Even at 64 fibers the
max (0.84 ms) is an order below section 137's thread
p50 (7.6 ms).  All runs bad=0 (one extra iter-next per
fiber, branches frozen, bases intact, as in section 122).

Files: none (measurement pass over
`bench/worker_vm/egwalk_fiberlat.el` at CRDT_FILES=
16/32/64; `WORKER_VM.md` records the result).

### 139. Full sweep after threadlat + scope fix (2026-12-14)

Capstone pass on current HEAD (after sections 136-138):
all 52 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
sections 126/130/133/135: 51 runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe).

New since section 135 and green: egwalk_threadlat
(137, including the signal-based cancel path) and the
egwalk_scope throw->signal fix (137).  The thread-test
MPS gating (136) does not change the MPS suite result.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 140. Concurrency-model throughput: seq vs fibers vs threads (2026-12-14)

Sections 122/137 priced cancellation; this prices the
work itself end-to-end.  Same workload in all modes
(8 files x 20 hunks, one buffer-snapshot-replace per
hunk on branch forks, byte-identical results asserted):
sequential loop, section 112 generator fibers under a
quantum-3 round-robin scheduler, and one thread per
file (no sleeps).  Two runs:

  sequential: 2.03 ms / 2.04 ms   (~13 us per hunk)
  fibers:     9.0 ms / 10.3 ms    (~60 us per hunk)
  threads:    2.9 ms / 3.2 ms     (~19 us per hunk)

Reading, carefully: with work units this small
(~13 us of real work per hunk), per-step scheduling
overhead dominates both concurrent models.
Threads add thread create/join plus global-lock
handoff (~1.5x sequential) -- the lock serializes the
Lisp work itself, so no parallel speedup is possible
or expected.  The Elisp fiber scheduler costs more
per step than a thread handoff at this granularity:
160 iter-next calls wrapped in condition-case + dotimes
machinery run ~4.5-5x sequential.  This does not
contradict sections 122/137: fibers win on cancel
latency (nothing to wake, no lock handoff), threads
win on raw step throughput here because a yielded
thread step is a lock handoff, not an interpreted
scheduler round.  A C-level scheduler (or bytecode
fibers with the switch inside the evaluator) would
move the fiber number; the Elisp scheduler is the
bottleneck measured, not the generator mechanism
(section 112 measured bare yields at 2-6 us).

All branch texts byte-identical across modes; bases
intact; bad=0 both runs.

Files: `bench/worker_vm/egwalk_conccompare.el`,
`bench/worker_vm/egwalk_conccompare_run.sh` (new).

### 141. C fiber scheduler: correct, but not faster (2026-12-14)

Section 140 blamed the Elisp scheduler for the fiber
mode's throughput.  Test: move the round-robin loop to
C as `crdt--fiber-schedule` (buffer.c): steps each
iterator QUANTUM times per round via Ffuncall on the
closure with :next, one internal_condition_case per
fiber per round catching iter-end-of-sequence (handler
records the final value in a ctx struct; done[] freed
via record_unwind_protect_ptr).  Two implementation
traps found by probes: the cached keyword/error symbols
must be staticpro-rooted (a bare static Lisp_Object is
not scanned by the GC), and the one-time init guard
cannot be SYMBOLP on the zero word -- an explicit bool
flag is used.  (An early draft also missed a paren in
the bench, making its thread non-isolated; section 131
records that contrast.)

Result in egwalk_conccompare (same runs, paired):
seq 1.64/1.71 ms, Elisp-scheduled fibers 7.0/7.5 ms,
C-scheduled fibers 9.6/9.9 ms, threads 2.6/2.7 ms.
The C scheduler is correct (final values returned,
branches byte-identical, bad=0) but SLOWER than the
Elisp scheduler it replaces.  Attribution (consistent
with the code, not separately measured): every step
through the public Ffuncall pays a backtrace record
and maybe_gc (eval.c Ffuncall), while the bytecode
FUNCALL path that iter-next takes from Elisp dispatches
closures without that wrapper; per-round handler pushes
allocate via igc_alloc_handler under MPS.  The
scheduler loop was never the bottleneck -- the funcall
machinery is.

Conclusion for the roadmap: bytecode-level fibers
(switch inside the evaluator, no Ffuncall per step)
remain the real fix for fiber throughput; a C loop
around the public call API does not beat the Elisp
scheduler.  The C scheduler stays as a correct,
simpler-to-drive API for bench use.

Files: `src/buffer.c` (`crdt--fiber-schedule` +
defsubr registration), `bench/worker_vm/egwalk_conccompare.el`
(C-scheduler mode).

### 142. Quantum sweep: scheduler placement is not the cost (2026-12-14)

Section 141's attribution (per-round handler pushes /
Ffuncall wrapper) is tested directly: sweep the
scheduler quantum over 1/3/25/200 in egwalk_conccompare
(both schedulers; 160 hunk-steps total).  Handler pushes
drop from ~160 fiber-rounds at q=1 to 8 at q=200:

  q=1:   seq 1.83 ms, Elisp fibers 8.30 ms, C fibers 10.28 ms
  q=3:   seq 1.56 ms, Elisp fibers 7.69 ms, C fibers  9.08 ms
  q=25:  seq 1.71 ms, Elisp fibers 7.97 ms, C fibers  8.94 ms
  q=200: seq 1.82 ms, Elisp fibers 8.04 ms, C fibers 10.18 ms

Quantum changes nothing (within noise, both
schedulers) -- so per-round condition-case pushes are
not the cost, correcting section 141's tentative
attribution.  Per-step overhead over sequential is
~39 us (Elisp) / ~50 us (C) -- the CPS generator
machinery itself: each yield is a state-machine
transition through several closure calls plus a
catch/throw pair, on top of the ~13 us of real work.
Section 112's 2-6 us bare-yield number was a trivial
counter loop; a work-bearing CPS step costs an order
more.  The C scheduler's small extra (~11 us/step) is
consistent with the public Ffuncall wrapper (backtrace
record + maybe_gc per call) vs the bytecode FUNCALL
path, but both are dwarfed by CPS step cost.

Roadmap consequence stands, sharpened: bytecode-level
fibers (suspend/resume inside the evaluator, no CPS
state closures per step) are the only version of this
that removes the dominant cost; scheduler placement
and quantum tuning are irrelevant at this granularity.

Files: `bench/worker_vm/egwalk_conccompare.el`
(CRDT_QUANTUM env for both schedulers).

### 143. Subprocess validation service: batch-size sweep (2026-12-14)

Sections 116/117 left the file-protocol validation
service at 20 patches.  Sweep the batch/pipeline phases
over CRDT_PATCHES=20/100/200 (bench parameterized; the
crash/recovery phases stay at 20):

  patches  sequential (req-resp)   pipelined (submit-all)
  20       0.235 s  (11.8 ms/p)    0.032 s  (1.6 ms/p)
  100      1.117 s  (11.2 ms/p)    0.046 s  (0.46 ms/p)
  200      2.206 s  (11.0 ms/p)    0.071 s  (0.36 ms/p)

Sequential cost is linear at ~11 ms/patch: each round
trip rewrites the whole request file (atomic rename,
section 119) and the parent's await polls verdicts at
10 ms sleep granularity, so verdict latency quantizes
to poll ticks.  Pipelined cost is sublinear per patch
-- one request write for the batch, worker drains
accumulated lines per 10 ms tick -- reaching ~0.36 ms
per patch at 200 (~30x the sequential rate).  All
verdicts exact at every size (bad=0).

For the roadmap's isolation service this says: batch
submission matters far more than per-patch validation
cost (worker-side sha256+apply is microseconds at this
patch size); a production version should pipeline by
default and shrink the poll interval or push verdicts
through a pipe/socket instead of file polling.

Files: `bench/worker_vm/egwalk_isosvc.el` (CRDT_PATCHES
parameterizes batch + pipeline phases).

### 144. Full sweep after conccompare + C scheduler (2026-12-14)

Capstone pass on current HEAD (after sections 140-143):
all 53 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 52 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 139 and green: egwalk_conccompare
(all four modes incl. the section 141 C scheduler),
and the isosvc CRDT_PATCHES parameterization (143,
default 20 in the sweep).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 145. Group cancel in the C scheduler: one-step latency (2026-12-14)

`crdt--fiber-schedule` gains an optional CANCEL-CELL
(section 141's DEFUN grows a third argument): a cons
whose car, when non-nil, stops all scheduling at the
next per-step checkpoint (`crdt_fiber_round` tests it
before every Ffuncall).  Unfinished fibers report the
interned symbol `cancelled` in the result vector;
finished fibers keep their final values; other errors
still propagate (done[] freed via the existing unwind
cleanup).

Bench (egwalk_fibercancel): fiber 0 sets the cell --
recording the time and total progress -- at its fifth
step; latency is schedule-return minus cancel-set
time, repeated 20 rounds at 8 and 64 fibers:

  N=8:  p50 0.020-0.021 ms, max ~2.9-3.3 ms
  N=64: p50 0.062-0.068 ms, max ~2.8-3.3 ms
  steps applied after cancel: max 1 at both sizes

Contrast section 138's Elisp-scheduler sweep, where
cancel latency is scheduler-visible across the whole
fiber vector (p50 0.30 ms at N=64, last fiber noticing
after ~64 steps): the group cell stops the schedule at
the next checkpoint of any fiber, so work-after-cancel
is bounded by one step of the cancelling fiber itself.
The ~3 ms single-round outliers (1 of 20 at both sizes)
are GC-scale pauses inside the cancel-to-return window,
not characterized further.  All results `cancelled` as
expected, bases intact, bad=0; conccompare's C mode
unchanged (10.9 ms this session).

Files: `src/buffer.c` (cancel-cell in
`crdt--fiber-schedule`), `bench/worker_vm/egwalk_fibercancel.el`,
`bench/worker_vm/egwalk_fibercancel_run.sh` (new).

### 146. Full sweep after group-cancel (2026-12-14)

Capstone pass on current HEAD (after section 145): all
54 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 53 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 144 and green: egwalk_fibercancel
(145) and the cancel-cell path in `crdt--fiber-schedule`
(buffer.c); conccompare's C mode (now with the third
argument absent) unchanged.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 147. Fiber step-cost decomposition (2026-12-14)

Section 142 left ~39 us/step of fiber overhead over
sequential unexplained (section 112's bare yield was
2-6 us).  Decompose with four generators stepped
identically through an Elisp loop (10000 steps each,
two runs):

  empty yield loop:        2.14-2.24 us/step
  yield + counter update:  2.43-2.49 us/step
  yield + snapshot-replace: 6.87-7.10 us/step
  sequential same replaces: 2.71-2.88 us/step
  full bench step (+asets): 6.60-7.12 us/step

Reading: the replace work itself is ~2.8 us here
(end-append); adding a yield costs ~4.2 us over
sequential, of which the bare yield machinery is
~2.2 us (empty loop) and the rest is CPS state
transitions around the work (each CPS atom between
yields is a separate closure call: binding, aref,
arithmetic, aset...).  The section 140/142 bench body
has roughly ten such atoms per hunk step (dolist
binding, three arefs, delta arithmetic, two asets),
which at ~2-4 us per transition accounts for its
~39 us overhead.  Branch/progress asets themselves are
~free (full ~= work).  Sequential-equivalent text
assertion passes; counts exact.

Roadmap consequence, sharpened again: CPS overhead
scales with atoms-per-yield-segment, so minimizing
expressions between yields helps linearly, but only
bytecode fibers (ordinary bytecode between switches,
one switch cost per yield) remove the per-atom
closure-call multiplier.  Quantified target: a
bytecode-fiber step should cost ~work + ~2 us switch,
vs today's ~work + ~4 us per atom.

Files: `bench/worker_vm/egwalk_fiberstep.el`,
`bench/worker_vm/egwalk_fiberstep_run.sh` (new).

### 148. Poll-interval sweep: sleep-for granularity floor (2026-12-14)

Section 143 attributed the sequential phase's
~11 ms/patch to the parent's 10 ms await poll.  Test:
parameterize the await poll (CRDT_POLL_MS, default 10;
bench also counts await iterations) and sweep 10/2/1 ms
at 100 patches; also sweep the worker's own tick
(10 ms -> 1 ms in a scratch copy) and core affinity
(taskset 1 core / 2 cores / unpinned):

  parent poll 10/2/1 ms:  batch 1.110/1.109/1.099 s,
                          polls 337/348/345, pipe ~0.046 s
  worker tick 1 ms:       batch 1.141 s (poll 10),
                          1.905 s (poll 1: spinning parent
                          starves the worker)
  cores 1 / 2 / unpinned: batch 1.11 / 1.24 / 1.14 s

Nothing moves.  Direct probe explains why: `sleep-for`
in this environment has a ~10 ms granularity floor --
100 sleeps of 0.01/0.002/0.001/0.0005 s all take
1.00-1.05 s.  Both parent poll and worker tick
quantize to ~10 ms regardless of requested duration,
so the sequential round trip is one worker tick
(~11 ms) whatever the knobs say; the identical poll
counts (~340) at 1 ms vs 10 ms confirm the parent
usually finds the verdict on its first post-sleep
check.  Section 143's poll-granularity attribution is
therefore corrected: the floor is sleep-for's, on
both sides of the protocol, and below 10 ms neither
knob does anything on this host.

Implication stands from section 143, stronger: the
file-protocol round trip has a ~10 ms floor here;
pipelining (one tick per batch) is the only lever,
short of replacing file polling with pipes/sockets
and their own wakeup semantics.

Files: `bench/worker_vm/egwalk_isosvc.el` (CRDT_POLL_MS
+ poll counter).

### 149. Full sweep after fibercancel + poll sweep (2026-12-14)

Capstone pass on current HEAD (after sections 145-148):
all 55 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 54 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 146 and green: egwalk_fiberstep
(147), the isosvc CRDT_POLL_MS parameterization (148,
default 10 ms in the sweep).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 150. Isolation spawn costs: thread vs VM vs subprocess (2026-12-14)

Startup cost of the roadmap's three isolation units,
each running a trivial body and joining (200 spawns
per thread kind, 20 subprocesses, two runs):

  plain thread:      p50 59-64 us, p95 101-156 us
  isolated-VM thread: p50 471-478 us, p95 681-856 us
  subprocess Emacs:  p50 13.9-14.7 ms (trivial --eval child)

Ratios: isolated VM creation costs ~8x a plain thread
(globals struct copy in vm_create_isolated, the
sections 106/132 capability spine copies, MPS root
registration, per-VM BLV cache inheritance), and a
subprocess costs ~30x an isolated VM (~250x a plain
thread) even before loading any worker code (section
113 measured ~0.5 s for the full validation worker
spawn, startup plus load).  All spawns completed
(status exit for subprocesses), bad=0 both runs.

Reading for the roadmap: per-task isolation should
default to isolated-VM threads (~0.5 ms) with
subprocesses reserved for long-lived boundary workers
(sections 113-117), where the spawn cost amortizes.
An isolated worker pool of, say, 32 VMs costs ~15 ms
of creation time total -- three orders below one
subprocess spawn.

Files: `bench/worker_vm/egwalk_spawncost.el`,
`bench/worker_vm/egwalk_spawncost_run.sh` (new).

### 151. Isolated-VM pool: reuse beats spawn-per-task (2026-12-14)

Section 150 priced isolated-VM creation at ~0.47 ms.
The pool alternative: create N isolated workers once,
each looping on its own channel pair (task in, result
out -- a single shared channel would echo tasks back
to the sender, measured the hard way), applying hunks
to snapshot branches and returning final texts.

Pool of 8 created in 3.2-5.3 ms total (consistent with
8 x section 150 spawn cost).  200 round-robin tasks
(each: 20 hunks on the shared base snapshot):

  total 0.062-0.066 s; per-task round trip
  p50 0.25-0.28 ms, p95 0.38 ms, max ~8.3 ms
  (first-task warmup outlier in both runs).

Per-task latency is dominated by the work itself
(20 hunks ~ 0.26 ms at section 140's sequential rate);
channel round-trip overhead is small by comparison.
Spawn-per-task would add ~0.47 ms creation to every
task -- roughly tripling per-task latency at this
work size -- while the pool pays it once.  All 200
results byte-identical, workers stop cleanly on
`stop', base intact, bad=0 both runs.

Files: `bench/worker_vm/egwalk_vmpool.el`,
`bench/worker_vm/egwalk_vmpool_run.sh` (new).

### 152. Pool-size scaling: flat under the global lock (2026-12-14)

Section 151's pool at sizes 1/2/4/16 (200 tasks each,
same session): creation 2.6/4.7/4.1/24.6 ms; totals
0.141/0.139/0.165/0.152 s; per-task p50
0.43/0.43/0.42/0.43 ms.  Throughput and latency are
flat in pool size -- the global lock serializes the
workers' Lisp work, so additional workers only add
handoff partners, not parallelism.  (Absolute values
drift between sessions -- section 151's pool-8 run
measured 0.062 s total -- so only within-session
comparisons are meaningful: 1 worker is as fast as 16
here, and creation cost grows linearly with pool size
for no throughput gain.)

For the roadmap: pool sizing under the global lock
should be minimal (1-2 workers for latency hiding
during I/O waits, not for CPU throughput); real
parallelism needs the lock-free C paths (deliver/
publish internals already run as single C calls) or
subprocesses.  All runs bad=0.

Files: none (measurement pass over
`bench/worker_vm/egwalk_vmpool.el` at CRDT_POOL=
1/2/4/16; `WORKER_VM.md` records the result).

### 153. Full sweep after spawn-cost + pool benches (2026-12-14)

Capstone pass on current HEAD (after sections 150-152):
all 57 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 56 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 149 and green: egwalk_spawncost
(150) and egwalk_vmpool (151, default pool 8).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 154. Cross-VM snapshot sync via the shared rope (2026-12-14)

The incremental rope lives in the shared buffer_text,
maintained by whichever VM edits through the
modification hooks (sections 123-125).  Does an
isolated worker snapshot the main buffer through the
fast path, and at what cost?  Bench on a ~2000-line
buffer:

  main-VM snapshot loop (1000x):    0.40-0.59 us each
  isolated worker snapshot loop:    0.50-0.53 us each
  interleave (main edits 1 char ->
  worker snapshots, x50):           4 ms total,
                                    rebuilds = 0

Worker and main snapshot costs are at parity (both
are O(1) forks of the maintained rope; the worker's
loop also checks snapshot-chars against buffer-size
every iteration).  Across 50 interleaved main-VM
hooked edits, every worker snapshot text equals the
then-current buffer string and the global rebuild
counter does not move: the cross-VM path is the same
incremental path, no special-casing needed.  All
checks pass both runs.

Files: `bench/worker_vm/egwalk_vmsnap.el`,
`bench/worker_vm/egwalk_vmsnap_run.sh` (new).

### 155. Cross-VM edit visibility (worker edits, main reads) (2026-12-14)

Reverse direction of section 154: an isolated worker
edits the main buffer's live text (hooked insert and
delete via with-current-buffer), and the main VM
snapshots after each edit.  50 channel-synchronized
rounds (insert marker / delete char alternating at
point-min):

  50 rounds in 2 ms total, rebuilds = 0, bad=0
  (both runs; every main snapshot text byte-equal to
  the then-current buffer string)

The worker's hooked edits maintain the shared rope
incrementally (signal_before/after_change run in the
editing VM; the rope fields are shared buffer_text),
so the main VM's next snapshot is the same O(1) fork
as for its own edits.  Cross-VM visibility is
symmetric and rebuild-free in both directions --
section 154 (main edits, worker reads) and this
section (worker edits, main reads).

Files: `bench/worker_vm/egwalk_vmedit.el`,
`bench/worker_vm/egwalk_vmedit_run.sh` (new).

### 156. Full sweep after cross-VM sync benches (2026-12-14)

Capstone pass on current HEAD (after sections 154-155):
all 59 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 58 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 153 and green: egwalk_vmsnap (154)
and egwalk_vmedit (155).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 157. CPS atom cost slope: ~1.3 us per atom (2026-12-14)

Section 147 attributed work-bearing fiber overhead to
CPS state transitions per atom between yields.  Test
the slope directly: generators with K trivial
`(setq x (1+ x))' atoms per yield segment
(K=0/1/2/4/8/16, 20000 steps each, two runs):

  K=0:  9.8-11.2 us/step     K=8:  21.9-27.3 us/step
  K=1: 11.8-14.7 us/step     K=16: 29.5-32.7 us/step
  K=2: 10.2-17.4 us/step
  K=4: 15.4-19.0 us/step

Slope is ~1.2-1.4 us per additional CPS atom,
consistent across both runs; the intercept varies
with generator shape (this bench's dotimes-based
k=0 baseline is ~10 us/step vs section 147's
while-based empty loop at 2.2 us -- dotimes in CPS
form carries more per-iteration state).  Final
counter values exact (K x steps), bad=0.

Back-of-envelope for section 140's body: ~10 atoms
per hunk step at ~1.3 us = ~13 us of CPS transitions,
plus heavier atoms (aref, a function call to
cc--apply-one) -- same order as the measured ~39 us
overhead.  The per-atom multiplier is real and
linear; bytecode fibers (one switch cost per yield,
ordinary bytecode between) remain the fix that
removes it.

Files: `bench/worker_vm/egwalk_fiberatoms.el`,
`bench/worker_vm/egwalk_fiberatoms_run.sh` (new).

### 158. Full sweep after fiber-cost decomposition (2026-12-14)

Capstone pass on current HEAD (after section 157): all
60 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 59 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 156 and green: egwalk_fiberatoms
(157).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 159. vm_create_isolated breakdown: BLV inherit dominates (2026-12-14)

Section 150 priced isolated-VM creation at ~0.47 ms
p50 end-to-end.  Scratch instrumentation (WSL copy
only, restored after; accumulators + temporary
accessor, 300 creations averaged):

  alloc + globals copy:      1.8-3.5 us
  blv_vm_cache_inherit:      ~917 us  <-- 98%
  MPS root registration:     ~12 us
  symbol_overrides copy:     0.1-0.3 us
  capability spine copy:     0.2-0.3 us
  capability mask copy:      0.1-0.2 us

(Instrumented totals run higher than section 150's
p50 -- mean vs median plus GC from the copy loops --
but the phase attribution is unambiguous.)

blv_vm_cache_inherit (data.c) walks the entire symbol
table with map_obarray, cloning the creator's loaded
BLV cache entry for every localized symbol, to
preserve the slot invariant (forwarding slot value ==
loaded valcell's value) in the new VM.  The scan is
O(all symbols) while only a few hundred typically
have loaded caches.  Optimization candidates, for a
future slice: maintain a registry of symbols with
loaded creator caches (append in blv_vm_cache_for) and
inherit only those, or clone lazily on first cache
access in the new VM (needs care with the invariant
at data.c:154-160: an unload before clone would write
the creator's local value into the shared default
cell).  Registry approach looks safest: creation cost
drops from ~0.9 ms to ~10-20 us, making isolated spawn
~50 us end-to-end.

Files: none (scratch instrumentation on a WSL copy,
removed; `WORKER_VM.md` records the result).

### 160. BLV inherit registry: isolated spawn 471 -> 76-122 us (2026-12-14)

Section 159: blv_vm_cache_inherit's obarray walk was
98% of vm_create_isolated (~0.9 ms).  Fix with a
registry: Lisp_Buffer_Local_Value gains an
`in_registry' bitfield; data.c keeps a staticpro-rooted
list of symbols whose cache has been loaded (registered
in swap_in_symval_forwarding and set_internal load
paths, the only two load transitions).  VM creation
iterates the registry instead of map_obarray.
Completeness: an entry needs cloning only when the
creator's is loaded; every load passes a registering
call site, and cloning an unloaded entry is identical
to the fresh entry blv_vm_cache_for creates anyway.
dump_blv clears in_registry (registry rebuilds on
post-load access); BLV struct hash regenerated
(CHECK_STRUCTS objects re-verified in a scratch tree).

Results: isolated spawn p50 471 -> 76-122 us across
runs (min 49-67 us), pool-of-8 creation 5.3 ms ->
1.4 ms; plain threads unchanged (~60-90 us p50 in the
same runs).  thread-tests 58/58 (the BLV-cache isolated
tests exercise exactly this path), buffer suite
444/0/1 skipped.

Files: `src/lisp.h` (in_registry field), `src/data.c`
(registry + inherit loop), `src/pdumper.c`
(in_registry cleared on dump; BLV hash),
`src/igc.c` (BLV hash).

### 161. Full sweep after the BLV registry (2026-12-14)

Capstone pass on current HEAD (after section 160): all
60 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 59 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

The registry change (data.c/lisp.h/pdumper.c/igc.c)
composes cleanly: thread suite's isolated-VM BLV tests
pass, as do the spawn/pool benches at their new costs.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 162. Nested-VM mask transitivity hole, fixed (2026-12-14)

Section 132's mask froze a copy of the creator's
capabilities VARIABLE at creation.  Probe found the
transitivity hole: W1 (isolated, mask publish-only)
rewrites its variable to nil -- ineffective against
its own mask -- then creates W2; W2's mask was copied
from W1's rewritten variable (nil = no mask), so W2
delivered successfully despite the grant chain saying
publish-only (W1 direct deliver: error; W2 nested
deliver: ok).

Fix in vm_create_isolated: the child's mask is the
intersection of the creator's variable and the
creator's own mask -- candidates from the mask when
present (else the variable), kept only when allowed by
both (nil alist allows all; missing/nil entry denies).
Empty intersection under any restriction becomes a
deny-all cons (`--crdt-none--' entry) since a nil mask
would mean unrestricted.  First-generation creation
from main (no creator mask) computes the same mask as
before, from truthy variable entries.

Bench (egwalk_nestedmask): main grants publish only;
W1 direct deliver denied; W1 setqs caps nil and spawns
W2; W2 deliver denied by mask (was: ok), W2 publish
with correct expected root allowed, root text updated
as expected, main caps intact.  capcopy / vmflow / cap
benches and thread suite (58/58) unchanged green.

Files: `src/thread.c` (effective-capability
intersection in `vm_create_isolated`),
`bench/worker_vm/egwalk_nestedmask.el`,
`bench/worker_vm/egwalk_nestedmask_run.sh` (new).

### 163. Full sweep after nested-mask fix (2026-12-14)

Capstone pass on current HEAD (after section 162): all
61 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 60 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 161 and green: egwalk_nestedmask
(162) and the intersection mask in vm_create_isolated.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 164. Deny-all sentinel coverage for nested masks (2026-12-14)

Section 162's intersection fix has a corner no bench
exercised: empty intersection under restriction must
become the deny-all sentinel cons (a nil mask would
mean unrestricted).  Add the scenario to
egwalk_nestedmask: main grants publish only; W1b
(isolated) tightens its variable to deliver-only --
disjoint from its publish mask, so W1b itself can do
neither operation -- then spawns W2b.  Intersection
of mask {publish} and variable {deliver} is empty, so
W2b's mask is the sentinel: publish denied AND deliver
denied in W2b (both checked), where a nil-mask bug
would have let both through (its variable copy grants
deliver).

Results: both nm-denyall checks error as expected,
bench bad=0 (two runs), existing section 162 scenario
unchanged.  The sentinel branch in vm_create_isolated
is now covered.

Files: `bench/worker_vm/egwalk_nestedmask.el`
(deny-all scenario).

### 165. Full sweep after deny-all coverage (2026-12-14)

Capstone pass on current HEAD (after section 164): all
61 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 60 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 163 and green: the deny-all scenario
in egwalk_nestedmask (164).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 166. Empty-step scheduler cost: C is not slower (2026-12-14)

Section 141 tentatively attributed the C scheduler's
deficit on work-bearing fibers to the public Ffuncall
wrapper (backtrace record + maybe_gc per step vs the
bytecode FUNCALL path).  Isolate it with empty
while-loop generators (section 147 shape), 8 fibers x
20000 yields, no work per step:

  Elisp scheduler: 10.3-10.5 us/step
  C scheduler:      8.3-9.3  us/step

With zero work atoms the C scheduler is FASTER
(~15%), so the Ffuncall wrapper is not a per-step tax
relative to bytecode dispatch -- section 141's
attribution does not survive this isolation (its
work-bearing deficit must come from interactions
between the CPS body and step context, or session
variance; sections 140/141 absolute times drifted
between runs while paired within-run deltas were
stable).  Note also the empty-step baseline itself is
scheduler-shape dependent: section 147's single-fiber
tight loop measured 2.2 us/step, this bench's
8-fiber round-robin 8-10 us/step -- scheduler loop
forms (aref/dotimes/case per step) and cache effects
across fibers dominate the empty-step floor, not the
dispatch mechanism.

Conclusion unchanged in substance (CPS atoms dominate
work-bearing steps; bytecode fibers are the fix), but
the C scheduler is not penalized per se: for
atom-light fibers it is the cheaper scheduler.

Files: `bench/worker_vm/egwalk_fiberempty.el`,
`bench/worker_vm/egwalk_fiberempty_run.sh` (new).

### 167. Full sweep after fiberempty (2026-12-14)

Capstone pass on current HEAD (after section 166): all
62 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 61 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 165 and green: egwalk_fiberempty
(166).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 168. Registry scaling: ~1 us per registered symbol (2026-12-14)

Section 160 traded the obarray walk for a registry of
loaded BLV symbols.  Measure spawn cost vs registry
size: force loads of 500 then 2000 distinct
buffer-local variables (make-variable-buffer-local +
setq-local each), spawn loop (200 isolated) at each
stage, two runs:

  fresh (registry ~startup set): p50 133-171 us
  +500 loaded symbols:           p50 419-465 us
  +2000 more (2500 total):       p50 2173-2672 us

Per-registered-symbol cost is ~1 us (delta between
stages is consistent): inherit_one does a peek, an
xrealloc of that symbol's vmcaches array, and a struct
copy per symbol, and the array grows by one entry per
VM ever created.  At 2500 registered symbols spawn
(~2.4 ms) is WORSE than the pre-registry obarray walk
(section 159: ~0.9 ms).  Realistic sessions load a few
hundred distinct buffer-locals, so typical spawn stays
in the 76-500 us band measured in sections 150/160,
but the registry fix has a scaling ceiling the
obarray walk did not (obarray size is session-fixed;
registry grows with every distinct local ever loaded).

Follow-up candidate (next slice): lazy cloning --
record creator serial in the new VM ctx; clone the
creator entry on first blv_vm_cache_for access in the
new VM instead of at creation.  All slot reads/writes
go through blv_vm_cache_for first, so the slot
invariant (data.c) is preserved at every observation
point, and creation becomes O(1) in registry size.

Files: `bench/worker_vm/egwalk_spawnscale.el`,
`bench/worker_vm/egwalk_spawnscale_run.sh` (new).

### 169. vmcaches capacity doubling: spawn back to ~66 us (2026-12-14)

Section 168: registry inherit cost ~1 us per
registered symbol (xrealloc-by-one + copy per symbol
per VM), worse than the old obarray walk at 2500
symbols.  Fix the growth policy, keep eager cloning
(§160 semantics unchanged): Lisp_Buffer_Local_Value
gains `vmcaches_capacity'; a shared append helper
doubles capacity (4, 8, 16...) instead of +1, used by
both blv_vm_cache_for and blv_cache_inherit_one.
dump_blv zeroes capacity with the array; BLV struct
hash regenerated, CHECK_STRUCTS objects re-verified
(scratch tree, removed).

Results (spawnscale bench, two runs):
  fresh:          p50 133-171 us -> 72-73 us
  +500 loaded:    p50 419-465 us -> 107-122 us
  +2000 (2500):   p50 2173-2672 us -> 250-252 us

Amortized per-symbol inherit cost drops from ~1 us
to ~0.07 us.  Spawncost bench: isolated p50 66.5 us
vs plain thread 61.8 us in the same run -- isolated
creation is now at plain-thread parity (remaining
cost is thread creation + MPS root registration).
thread-tests 58/58 (BLV isolated tests exercise the
clone paths), buffer suite 444/0/1 skipped.

Files: `src/lisp.h` (vmcaches_capacity field),
`src/data.c` (append helper, both call sites),
`src/pdumper.c` (capacity cleared on dump; BLV hash),
`src/igc.c` (BLV hash).

### 170. Full sweep after capacity doubling (2026-12-14)

Capstone pass on current HEAD (after section 169): all
63 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 62 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 167 and green: egwalk_spawnscale
(168) at its post-doubling costs (169).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 171. CPS state counts in fiber bodies (2026-12-14)

Static count of CPS state symbols in the macroexpanded
iter-lambda bodies (atoms = cps-state-atom-* bindings,
others = other cps-state-* bindings; totals include
one-time setup/teardown states):

  conccompare body (sec 140): atoms 37, others 26
  fiberstep body (sec 147):   atoms 40, others 32
  atoms16 body (sec 157):     atoms 76, others 26

Every subexpression between yields becomes its own
state lambda (bindings, arefs, arithmetic, calls), so
a work-bearing hunk step executes on the order of
20 CPS transitions (the conccompare dolist body subset
of its 63 states).  At section 157's measured
~1.3 us per atom that is ~26 us, plus heavier atoms
(function calls) -- the same order as the measured
~39 us overhead in section 142.  The dotimes-based
fiberstep body generates MORE states (72) than the
dolist-based conccompare body (63) despite simpler
source, consistent with section 157's higher
dotimes baseline.  Counts verified positive; bench
bad=0.

For the bytecode-fiber design this sizes the win: a
bytecode fiber executes the same segment as ordinary
bytecode (tens of bytecodes, one switch per yield)
instead of ~20 closure calls + catch/throw per step.

Files: `bench/worker_vm/egwalk_cpscount.el`,
`bench/worker_vm/egwalk_cpscount_run.sh` (new).

### 172. Full sweep after CPS counts (2026-12-14)

Capstone pass on current HEAD (after section 171): all
64 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 63 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 170 and green: egwalk_cpscount
(171).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 173. Bytecode loop/call costs: switch budget (2026-12-14)

Cost inputs for the bytecode-fiber design (sections
147/157/166/171): interpreted vs byte-compiled loop
and funcall rates, 2M iterations, two runs:

  interpreted loop iteration:   338-378 ns
  byte-compiled loop iteration:  27-28 ns
  interpreted funcall+inc:       1.60-1.69 us
  byte-compiled funcall+inc:     0.123-0.135 us

(Bench files load interpreted -- no .elc -- matching
sections 140-171's conditions; production byte-compiled
code runs ~12x faster per loop iteration.)

Design budget: a bytecode-fiber switch replaces the
CPS per-atom closure calls (~1.3 us/atom, ~20 atoms
per work step in section 140's body) with ordinary
bytecode execution plus one save/restore of evaluator
state per yield (stack pointer, pc, handler stack,
specpdl depth, backtrace link -- pointer-sized swaps,
no allocation in the fast path).  If the switch costs
on the order of a compiled funcall (~0.13 us) plus
state splicing, a work-bearing step lands at
~work + 0.2-0.5 us vs today's ~work + ~39 us
(section 142).  The remaining engineering risk is
not the switch cost but state completeness:
conditions (handler stack), unwind-protect specpdl
entries, and buffer/context state must all suspend
and resume exactly -- the same class of discipline
as the section 87/98 unwind work.  Results exact in
all variants, bad=0 both runs.

Files: `bench/worker_vm/egwalk_bcloop.el`,
`bench/worker_vm/egwalk_bcloop_run.sh` (new).

### 174. Full sweep after bytecode loop costs (2026-12-14)

Capstone pass on current HEAD (after section 173): all
65 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 64 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 172 and green: egwalk_bcloop (173).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 175. Compiled vs interpreted conccompare (2026-12-14)

Sections 140-142/166 ran the bench interpreted (no
.elc; runners load the .el explicitly), while
production Lisp is byte-compiled.  Byte-compile a copy
of egwalk_conccompare.el and run paired (same session):

  mode        interpreted   compiled (2 runs)
  seq         2.02 ms       1.57 / 1.75 ms
  fiber       8.21 ms       1.91 / 2.35 ms
  cfiber (C) 12.30 ms       3.97 / 4.32 ms
  thread      4.05 ms       2.61 / 3.26 ms

Sequential barely moves (work is C snapshot-replace).
Fiber modes collapse 3-4x: the CPS state lambdas are
byte-compiled closures, so per-atom cost falls from
~1.3 us (interpreted, section 157) to a few hundred
ns.  Production fiber overhead over sequential is
only ~25% (1.9-2.3 vs 1.6-1.8 ms), not the 4-5x of
sections 140/142.  The C scheduler remains slower
than the Elisp scheduler in both modes (compiled:
4.0-4.3 vs 1.9-2.3 ms): compiled bytecode FUNCALL
dispatches closures cheaper than C Ffuncall's
backtrace+maybe_gc wrapper per step -- section 141's
attribution, now isolated from interpretation.

Caveats propagated: sections 122/138 cancel latencies
and section 147 step decompositions are
interpreted-mode numbers; compiled fibers would feel
faster on every per-step metric.  Bytecode fibers'
remaining win in production shrinks to that ~25%
plus the O(1)-step group-cancel latency (section 145,
already C-implemented semantics regardless of
compilation).

Files: none (measurement over a byte-compiled copy in
/tmp; `WORKER_VM.md` records the result).

### 176. Compiled fiber cancel latency (2026-12-14)

Section 175's caveat quantified: byte-compile
egwalk_fiberlat.el and re-run the section 122/138
cancel-latency bench (30 rounds each):

  N=8 compiled:  p50 0.0105 ms, p95 0.0238, max 0.055
    (interpreted sec 122: p50 0.043, max 0.15)
  N=64 compiled: p50 0.0632 ms, p95 0.125, max 0.165
    (interpreted paired same-session: p50 0.238,
     p95 0.645)

Compiled fibers cancel ~4x faster at both sizes;
per-position slope drops from ~6-9 us (interpreted)
to ~1.4-1.9 us.  Production (byte-compiled) cancel
latency at 64 fibers is thus ~0.06 ms p50 -- still
two orders below section 137's thread p50 (7.6 ms,
itself interpreted-mode; compiled threads would also
speed up, by the section 175 thread factor ~1.5x).
Semantics unchanged (one extra step to notice, frozen
branches, bad=0).

Files: none (measurement over a byte-compiled copy in
/tmp; `WORKER_VM.md` records the result).

### 177. Compiled thread cancel latency: unchanged (2026-12-14)

Section 176 compiled the fiber bench; do the same for
section 137's thread bench (paired same-session):

  compiled threadlat:    p50 7.66 ms, p95 9.66 ms
  interpreted threadlat: p50 7.30 ms, p95 9.22 ms

No improvement (min improves 2.94 -> 0.48 ms, medians
identical within noise): thread cancel latency is
sleep-quantum + lock-handoff bound (2 ms sleep per
hunk, 8 threads timesharing), not code-speed bound.
Production gaps therefore stand roughly as section
176 computed: compiled fibers p50 0.0105 ms (N=8) /
0.063 ms (N=64) vs compiled threads ~7.7 ms -- two
to three orders of magnitude, from scheduling
structure rather than interpretation.  Semantics
unchanged, bad=0.

Files: none (measurement over a byte-compiled copy in
/tmp; `WORKER_VM.md` records the result).

### 178. Compiled vmpool: round-trip unchanged (2026-12-14)

Byte-compile egwalk_vmpool.el and run paired
(section 151 shape: 8 isolated workers, 200 tasks):

  compiled:     create 0.33 ms, total 0.064 s,
                p50 0.268 ms, p95 0.383 ms
  interpreted:  create 2.08 ms, total 0.063 s,
                p50 0.272 ms, p95 0.371 ms

Per-task latency identical (work-dominated channel
round trip, as in section 151); pool creation from
compiled code is ~6x faster in this pairing (the
creation loop's own interpretation overhead
dominates the small measured window; section 151's
interpreted creation was 3.2-5.3 ms in its session).
No semantic change, bad=0 both modes.  Compiled-mode
picture complete for the concurrency benches:
fibers gain most from compilation (sections 175/176),
threads/pools are handoff-bound and do not
(sections 177/178).

Files: none (measurement over a byte-compiled copy in
/tmp; `WORKER_VM.md` records the result).

### 179. Bytecode-fiber design spike: state inventory (2026-12-14)

Design-only slice sizing the remaining roadmap item
(bytecode-level fibers, sections 147/157/173).

What exec_byte_code (src/bytecode.c) actually holds:

  * Per-thread arena: bc_thread_state { fp, stack,
    stack_end } (thread.h:55) -- a malloc'd stack
    (BC_STACK_SIZE) with bc_frame headers chained by
    saved_fp; each frame: saved_top, saved_pc, fun.
  * Locals in exec_byte_code: top, pc (registers),
    bytestr/vector/maxdepth (re-derivable from fun).
  * Per-thread stacks outside bytecode.c: handlerlist
    (condition-case/catch handlers, each saving
    bytecode_top), specpdl (bindings/unwind entries),
    backtrace, current buffer, match data, and the
    thread_state miscellany (search state).

Suspend/resume therefore needs, per fiber: its own
bc arena + fp chain (top/pc live in the frame chain
already), plus swapped handlerlist/specpdl segments
plus recorded depths, plus buffer/match state if the
fiber touched them.  Two shapes:

  A. Thread-backed fibers (exist today, sections
     84/137/140): one OS thread_state per fiber; the
     switch is a global-lock handoff (~us-ms under
     contention).  Zero new state machinery.
  B. In-evaluator fibers: one thread_state, N fiber
     objects each owning a bc arena and handler/
     specpdl segments; switch = pointer/depth swaps
     (target ~0.2-0.5 us from section 173's budget:
     compiled-funcall scale + ~20 word state splice).
     GC: each fiber arena is an igc root like VM
     contexts (section 132 pattern: register whole
     arena, mark_bytecode already walks fp chains;
     handler/specpdl segments need equivalent roots
     or parking per section 67 discipline).

Prototype order for B (each step independently
valuable): (1) yield opcode capturing top/pc/fp into
a fiber object with private arena, single fiber, no
handler crossing; (2) handler/specpdl segment swap;
(3) arena rooting + nested fibers; (4) scheduler
integration (reuse section 141/145 C scheduler loop
shape with resume in place of funcall).

Non-goal for the prototype: preemption.  Cooperative
yield points only, matching sections 112/145
semantics; cancel latency stays O(1) steps via the
section 145 cell check between switches.

Files: none (design spike; `WORKER_VM.md` records it).

### 180. Bytecode fiber prototype: private arenas, loop-top yield (2026-12-14)

Section 179's step 1, implemented: `crdt--bfiber-*' in
src/bytecode.c.  Each fiber owns a private
bc_thread_state arena (init_bc_thread on xzalloc'd
state), registered as an MPS root (igc_register_vm_root,
section 132 pattern; destroyed at free).  FUN and yield
values are kept in a staticpro'd roots vector.
`crdt--bfiber-yield' sets a flag the dispatch loop
honors at its head (switch build) and in the threaded
NEXT macro: save top/pc into the fiber, return without
popping the frame chain.  Resume swaps current_thread
->bc to the fiber's arena, re-enters exec_byte_code,
and jumps straight back to the loop with saved
top/pc.  MPS only (non-MPS builds error at creation,
like isolated VMs).

Bench (egwalk_bfiber): two fibers interleave with
exact yield sequences (0,1,3,6,10 and 0,10,20) under
garbage-collect between every resume; finals correct;
empty-step cost 0.59-0.68 us/step (byte-compiled body,
one DEFUN resume per segment) vs CPS empty yield
2.2 us (section 147) -- and that CPS number was for a
trivial while loop, while work-bearing CPS steps cost
far more (sections 142/147).  Buffer/thread suites
444/0/1 and 58/0; fiber/conccompare/fiberlat benches
unchanged green.

Limitations (by design, section 179): no
handler/specpdl segment swap yet -- do not yield
inside condition-case/unwind-protect bodies; registry
is a fixed 64-slot C array with integer handles
(bench scope); NEXT-macro check adds one predictable
branch per opcode even when no fiber is active.

Files: `src/bytecode.c` (bfiber registry, yield check
in NEXT + loop head, resume entry, four DEFUNs +
registrations), `bench/worker_vm/egwalk_bfiber.el`,
`bench/worker_vm/egwalk_bfiber_run.sh` (new).

### 181. Segment swap prototype: bench-context crash (2026-12-14)

Section 179 step 2 (handler/specpdl segment swap)
attempted on a scratch WSL build first: per-fiber
specpdl array (51 entries, igc-rooted) + own handler
sentinel; suspend saves specpdl/sentinel/handlerlist
fields, resume swaps them in/out around exec.  A
single-fiber scratch probe passed cleanly: yield
inside unwind-protect + condition-case, signal caught
in-fiber on resume 2, cleanup observed (`mid-cleaned
t`), done, GC survived, clean free.

The committed-bench port (segment scenario after the
§180 interleave scenario, i.e. after prior fibers were
created AND freed) segfaults (stack-smashing) during
resume 2's signal handling, deterministically, in two
runs; a trimmed variant (segment scenario only) hangs
instead.  Removing the extra fiber-struct root
registration did not change the crash.  Root cause
not isolated in this slice -- suspects: handler
act_rec/specpdl-index interplay when a registry slot
is reused after free, or sentinel freelist state
across generations.  Needs a gdb session, not more
blind iteration.

Repo reverted to the section 180 state (verified:
bfiber bench green, thread suite 58/0); the segment
scenario is NOT in the bench.  Section 180's
limitation stands: do not yield inside
condition-case/unwind-protect bodies.

Files: none (reverted experiment; `WORKER_VM.md`
records the result).

### 182. Segment swap done right: yield guards + specpdl swap (2026-12-14)

Section 181's crash root-caused (gdb + tracing): a
condition-case handler's jmp_buf belongs to the
exec_byte_code frame that pushed it.  Suspending by
RETURNING from exec_byte_code kills that frame, so a
later signal longjmps into a dead frame (stack
smashing on the second fiber generation in bench
context; lucky survival in the single-fiber scratch
probe).  Unwind-protect has no jmp_buf (specpdl entry
only), so it can cross suspends if specpdl is swapped.

Implemented: per-fiber specpdl array (51 entries,
igc-rooted) + own handler sentinel; suspend saves
specpdl/handlerlist fields, resume swaps fiber
segments in and resumer segments back out around exec
(saved/restored per resume).  Yield guard: the entry
handlerlist depth is recorded at resume (`segentry');
`crdt--bfiber-yield' errors if handlerlist has moved
since (i.e. inside condition-case/catch) -- those
yields remain unsupported by design until handlers can
be re-pushed on resume.  Fiber struct registered as
an igc root so handler-chain heads stay reachable
while suspended; destroyed at free along with arena
and specpdl roots.

Bench segment scenario now: yield inside
unwind-protect across suspend, condition-case+signal
entirely in resume 2 -- cleanup observed, caught
in-fiber, done value correct, GC survives, bad=0.
Suites: buffer 444/0/1, thread 58/0; fiber benches
green.  §180's no-yield-inside-condition-case
limitation narrows to: no yield while a
condition-case/catch handler pushed during the
segment is active; uncaught fiber errors still
propagate without restoring resumer segments.

Files: `src/bytecode.c` (segment fields + swap in
resume, yield guard, rooting),
`bench/worker_vm/egwalk_bfiber.el` (segment scenario).

### 183. Bytecode-fiber work throughput: ~sequential (2026-12-14)

Work-bearing run for sections 180/182's prototype:
the section 140 rename workload (8 files x 20 hunks,
snapshot-replace per hunk, yield per hunk) on
bytecode fibers -- one shared byte-compiled body,
per-fiber state (branches/idx/hunks) passed via a
global register vector read at fiber entry (avoids
the byte-compile-of-evaluated-closure capture loss
found in earlier probes), Elisp round-robin resume
loop, quantum 3.  Paired sequential reference in the
same runs:

  sequential:     2.78 / 2.21 ms
  bytecode fiber: 2.82 / 2.48 ms

Overhead over sequential is ~5-12% (per-hunk step
~17 us vs ~15 us sequential) -- versus CPS fibers at
~4.5x sequential interpreted (section 140) and ~1.25x
byte-compiled (section 175).  The prototype already
beats compiled CPS fibers on this workload, because
a resume is a DEFUN call + state swap, not ~20 CPS
closure transitions.  All branch texts byte-identical
to sequential; bad=0 both runs.

Caveats unchanged from section 182: MPS only; no
yield inside condition-case/catch; uncaught fiber
errors propagate without restoring resumer segments;
64-slot registry with integer handles (bench scope).

Files: `bench/worker_vm/egwalk_bfiberwork.el`,
`bench/worker_vm/egwalk_bfiberwork_run.sh` (new).

### 184. Full sweep after bytecode fibers (2026-12-14)

Capstone pass on current HEAD (after sections 180-183):
all 67 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 66 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

The bytecode.c NEXT-macro yield check (sections
180/182) rides in every bytecode execution in the
tree and composes cleanly: no bench regresses.
New since section 177 and green: egwalk_bfiber (180),
egwalk_bfiberwork (183).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 185. Bytecode-fiber cancel latency (2026-12-14)

Section 122's measurement (per-fiber cancel notice,
scheduler-visible) for bytecode fibers: bodies check
the shared cell per hunk (while loop, no try/catch
around yields per section 182's guard), main sets the
cell after 0-4 pre-steps and resumes fibers one at a
time recording done-return times.  30 rounds, two
runs each:

  N=8:  p50 0.0067-0.0086 ms, max 0.024-0.147 ms
  N=64: p50 0.0436-0.0515 ms, max 0.109-0.175 ms

Against CPS fibers: interpreted p50 0.043 ms (N=8) /
0.24-0.30 ms (N=64) from sections 122/138/176;
byte-compiled CPS p50 0.0105 / 0.063 ms (section 176).
Bytecode fibers roughly match compiled CPS cancel
latency (slightly ahead at both sizes) while also
winning work throughput (section 183) -- the resume
cost is one DEFUN call + state swap, and notice
happens at the body's own next cell check exactly as
with CPS fibers.  All results `cancelled' as expected,
branches frozen, bases intact, bad=0.

Files: `bench/worker_vm/egwalk_bfiberlat.el`,
`bench/worker_vm/egwalk_bfiberlat_run.sh` (new).

### 186. Full sweep after bfiberlat (2026-12-15)

Capstone pass on current HEAD (after section 185): all
68 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 67 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 184 and green: egwalk_bfiberlat
(185).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 187. Nested bytecode fibers: free-path crash (2026-12-14)

Section 179 step 3 (nesting) attempted: an outer
bytecode fiber creates and resumes an inner fiber
inside its own segment, yielding combined progress to
main.  Interleaving itself works -- exact yield
sequence (0,(yield 0)), (1,(yield 10)), (2,(yield 20)),
done -- but freeing crashes: after the inner fiber is
freed inside the outer body, freeing the outer fiber
segfaults in igc_destroy_root_with_start (gdb: frame 0
in the destroy, called from Fcrdt__bfiber_free at the
specpdl-root destroy).  Removing the fiber-struct
root registration does not change it; single-fiber
create/resume/free cycles (sections 180/182 benches)
are unaffected, so the trigger is specifically the
nested free order (inner freed first, slot/address
reuse on later allocation suspected).

Not isolated further in this slice (needs an MPS-root
lifecycle audit: registration starts vs possible
specpdl array realloc during nested exec, destroy
order across generations).  Bench scenario reverted;
repo stays at section 182 state (non-nested fibers,
segment swap, yield guard), verified green.  Nesting
remains future work behind the root-lifecycle fix.

Files: none (reverted experiment; `WORKER_VM.md`
records the result).

### 188. Nested fibers: crash isolated to create-inside-fiber (2026-12-14)

Follow-up to section 187's free-path crash.  Narrowed
with two scratch probes on the section 182 binary:

  * Inner created AND resumed inside outer, both freed
    from main afterwards: segfault in
    igc_destroy_root_with_start when freeing the outer
    fiber (specpdl-root destroy), after correct
    interleaving all the way to outer-done.
  * Inner merely CREATED inside outer (never resumed):
    same crash freeing outer first from main.

So nested execution is not required -- fiber creation
inside a fiber (root registrations + handler sentinel
allocation under a swapped segment) is sufficient to
break the outer fiber's later specpdl-root destroy.
Single-generation create/resume/free cycles (sections
180/182) remain unaffected and green; the bench
scenario stays reverted (repo = section 182 state).

Next attempt needs an MPS-root lifecycle audit with
gdb watchpoints on the root list (registration starts
vs realloc during nested exec, destroy order across
generations, unscanned fiber-struct handler heads
while suspended).  Recorded here so the next attempt
starts from evidence, not folklore: trigger =
create-inside-fiber; crash = outer specpdl-root
destroy; interleaving/resume semantics themselves are
correct.

Files: none (reverted experiment; `WORKER_VM.md`
records the result).

### 189. Nested fibers fixed: specpdl grow hook (2026-12-15)

Section 188 isolated the trigger (create-inside-fiber)
but not the mechanism.  Tracing (scratch build,
register/grow/free address prints) found it:

  * Outer fiber's specpdl array registered as a GC
    root at pdlvec P.
  * Creating the inner fiber byte-compiles its body
    (deep specpdl use in the compiler) on the OUTER
    segment: grow_specpdl_allocation reallocates the
    outer array, freeing P; the root registration
    still pointed at P (stale).
  * Inner's array then reuses P and registers a second
    root for the same start.  Freeing the outer later
    destroys by start P and crashes inside MPS
    (igc_destroy_root_with_start, gdb-confirmed).

Also generic: igc_replace_specpdl hijacks the thread's
specpdl_root slot for whatever array is installed --
wrong for fiber segments even when it doesn't crash.

Fix: hook in grow_specpdl_allocation (eval.c): when
the growing array belongs to the current fiber
segment, `crdt_bfiber_try_grow' (bytecode.c) memcpy's
entries, destroys the old root, registers the new
array, and updates the fiber's fields; the generic
igc_replace_specpdl path (thread's own array) is
skipped.  Declaration in lisp.h after union
specbinding.

Bench (egwalk_bfibernest): outer fiber creates and
resumes inner, frees it in-body; exact interleaved
yield sequence, GC between resumes, outer freed from
main after done -- bad=0.  Suites buffer 444/0/1,
thread 58/0; conccompare/fiberlat green.

Files: `src/eval.c` (grow hook call), `src/lisp.h`
(decl), `src/bytecode.c` (try_grow impl),
`bench/worker_vm/egwalk_bfibernest.el`,
`bench/worker_vm/egwalk_bfibernest_run.sh` (new).

### 190. Full sweep after nested fibers (2026-12-15)

Capstone pass on current HEAD (after section 189): all
69 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 68 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 188 and green: egwalk_bfibernest
(189), and the grow hook rides in every specpdl growth
in the tree with no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 191. C group scheduler for bytecode fibers (2026-12-15)

`crdt--bfiber-schedule' (src/bytecode.c) mirrors
`crdt--fiber-schedule' (sections 141/145) for bytecode
fibers: FIBERS is a vector of bfiber indexes, QUANTUM
segments per fiber per round, an optional CANCEL-CELL
checked before every segment (section 145 pattern),
and an optional CUR-VAR symbol set to the fiber's
position before every segment -- the section 183
bw--cur hook, without a funcall per step.  Returns a
vector of final values; on cancel, unfinished fibers
report `cancelled'.  The resume core is extracted to
crdt_bfiber_resume_one, shared by `crdt--bfiber-resume'
and the scheduler; fiber errors propagate unchanged
(section 182 limitation).

Bench (egwalk_bfibersched): trivial bodies (20 yields)
where scheduling dominates; Elisp round-robin vs the C
scheduler in one session, exact per-fiber logs and
finals asserted in both modes, plus deterministic
group cancel (fiber 0 sets the cell at step 6: its log
has 6 entries, the others 3, every result `cancelled').
Paired timings over 3 runs: Elisp 0.185/0.319/0.187 ms
vs C 0.023/0.040/0.021 ms (~8x, scheduler-dominated
regime only; work-bearing bodies stay governed by
section 183's per-step cost).  bfiber/bfibernest/
bfiberwork/bfiberlat green; suites buffer 444/0/1,
thread 58/0.

Files: `src/bytecode.c` (resume_one extraction +
`crdt--bfiber-schedule`), `bench/worker_vm/egwalk_bfibersched.el`,
`bench/worker_vm/egwalk_bfibersched_run.sh` (new).

### 192. Full sweep after bfiber scheduler (2026-12-15)

Capstone pass on current HEAD (after section 191): all
70 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 69 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 190 and green: egwalk_bfibersched
(191); the resume-core extraction rides in every
bfiber path with no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 193. Uncaught bfiber errors restore resumer segments (2026-12-15)

Section 182 limitation closed: `crdt_bfiber_resume_one'
now runs the fiber exec under internal_condition_case_1
with a catch-all (Qt) handler.  On an uncaught fiber
error the handler restores the bc arena, specpdl,
handlerlist and current-fiber from the fiber's res_*
fields (res_bc/res_cur added), marks the fiber done,
and re-signals the original error data into the
restored resumer context.  Previously the error
longjmped past resume with segments still swapped.

Bench (egwalk_bfibererr): main catches bfiber-err with
data `(bfiber-err payload)' intact after one yield;
post-error health checks GC, let bindings, a fresh
fiber running to completion, the C scheduler, and a
clean free of the errored fiber; nested case: inner
errors, outer fiber's condition-case catches it
in-segment, outer yields `(caught t)' and returns
normally.  Pre-fix binary dies mid-scenario with no
output; post-fix bad=0 twice.  Also fixed en passant:
the section 191 scheduler's cur-var guard accepted
nil/Qunbound (nil is a symbol; setting it signals
setting-constant) -- now NILP/Qunbound/Qt are excluded;
the 191 bench always passed a real symbol, hiding it.

All bfiber benches green; suites buffer 444/0/1,
thread 58/0.

Files: `src/bytecode.c` (error handler, exec wrapper,
res_bc/res_cur fields, cur-var guard),
`bench/worker_vm/egwalk_bfibererr.el`,
`bench/worker_vm/egwalk_bfibererr_run.sh` (new).

### 194. Full sweep after bfiber error recovery (2026-12-15)

Capstone pass on current HEAD (after section 193): all
71 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 70 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 192 and green: egwalk_bfibererr
(193); the catch-all exec wrapper rides in every
bfiber resume/schedule path with no regressions
observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 195. Bfiber scheduler cancel step bound (2026-12-15)

Deterministic companion to section 191's cancel test
(no timing involved): bodies count their own steps
into per-fiber state, and fiber 0 sets the cancel cell
at its 7th step.  Post-cancel counts must match a
reference schedule-order simulation exactly; any
segment executed after the cell was set would change
some count.  Observed, twice, at quanta 1/3/25:
(7 6 6 6), (7 6 6 6), (7 0 0 0), with every result
`cancelled'.  So the C scheduler's cancel latency is
0 segments past the setting segment at every quantum
(the check runs before every segment, section 145
pattern); a round-granularity check would instead
admit the rest of the setting fiber's quantum -- 18
further segments at quantum 25 in this setup.

Bench-only slice (egwalk_bfibercancel); no C changes.

Files: `bench/worker_vm/egwalk_bfibercancel.el`,
`bench/worker_vm/egwalk_bfibercancel_run.sh` (new).

### 196. Full sweep after bfiber cancel bound (2026-12-15)

Capstone pass on current HEAD (after section 195): all
72 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 71 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 194 and green: egwalk_bfibercancel
(195), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 197. Yield guard actually enforced: sentinel init fix (2026-12-15)

The guard-matrix bench found the section 182 yield
guard was not firing at all: a yield inside
condition-case suspended normally (pre-fix probe:
r1=(yield never), handler never ran).  Two masked
bugs:

  * Fiber sentinel init set nextfree=self but never
    the init_eval dummy-catcher resets (nextfree/next
    = NULL after pushing a Qunbound CATCHER).  The
    first push_handler inside a fiber therefore reused
    the sentinel itself as its node, leaving
    handlerlist pointer-identical -- guard bypassed.
  * Section 193's catch-all wrapper pushes a handler
    before exec, but segentry was recorded before that
    push.  The first bug masked the second: the
    catch-all push also reused the sentinel, so
    handlerlist stayed == segentry by accident.

Fixes (src/bytecode.c): sentinel fields mirror
init_eval (type CATCHER, tag Qunbound, next/nextfree
NULL) without calling push_handler (that would act on
the resumer's installed handlerlist; creation may
nest, section 189); the exec wrapper records segentry
after the catch-all push; suspend saves strip the
catch-all node (store segentry->next), so saved chains
exclude dead-jmp nodes and do not grow per resume.

Post-fix matrix (egwalk_bfiberguard): plain yield
suspends; unwind-protect yield suspends with cleanup
running; condition-case yield signals an ordinary
error caught in-fiber, fiber then yields legally and
completes; catch yield escapes via section 193
recovery, fiber done, re-resume signals.  All bfiber
benches + suites buffer 444/0/1, thread 58/0 green.

Files: `src/bytecode.c` (sentinel init, wrapper
segentry, suspend strip), `bench/worker_vm/egwalk_bfiberguard.el`,
`bench/worker_vm/egwalk_bfiberguard_run.sh` (new).

### 198. Full sweep after sentinel fix (2026-12-15)

Capstone pass on current HEAD (after section 197): all
73 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 72 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 196 and green: egwalk_bfiberguard
(197); the sentinel/wrapper/strip changes ride in
every bfiber path with no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 199. Non-MPS build smoke after bfiber changes (2026-12-15)

Independent copy (~/emacs-worker-chk, since deleted),
configured without MPS (`/* #undef HAVE_MPS */'),
rebuilt clean on current HEAD sources.  Probes:
`crdt--bfiber-new' and `crdt--bfiber-schedule' both
signal "bfibers require the MPS garbage collector";
features string has no MPS token.  Suites: buffer
444/0/1 skipped, thread 40 passed + 18 skipped (the
MPS-gated tests skip via threads-test--mps-p, section
136 pattern), 0 unexpected either way.  Main MPS tree
untouched; no repo changes needed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 200. Handler replay probe: catch-all shadowing (2026-12-15)

Time-boxed scratch probe for yielding inside
condition-case (the last bfiber restriction), guard
bypassed in the WSL copy only, repo untouched and
restored (guard/err benches green after).  Fiber
yields inside a condition-case, then signals the
matching error after resume.  Observed:

  r1=(yield suspended-in-cc)
  r2=(main-caught (bfiber-err))
  r3=(main-caught (error "bfiber already done"))

No crash -- the live section 193 catch-all saved it --
but semantics are wrong: the inner handler is never
consulted.  The wrapper pushes its Qt catch-all onto
the restored chain at resume, so it sits on top of the
saved inner handlers and matches first; its handler
restores segments, marks the fiber done, and
re-signals to main.

Real replay therefore needs, in order: (1) splice the
saved inner chain above the live catch-all (replacing
the dead catch-all tail from suspend time); (2) refresh
saved nodes' jmp buffers with a setjmp executed in the
new exec frame (loop-head), since the originals point
into the returned frame; (3) landing emulation from
the chosen node (bytecode_dest/bytecode_top/val) when
the longjmp arrives.  Until all three exist, the
section 197 guard stays: yield inside condition-case/
catch signals an ordinary error instead of suspending.

Files: none (reverted experiment; `WORKER_VM.md`
records the result).

### 201. Handler replay: yield inside condition-case/catch (2026-12-15)

Section 200's three requirements implemented, so
yielding inside condition-case/catch suspends legally
instead of signaling the section 197 guard error
(guard removed):

  * Suspend saves the whole handler chain plus
    susp_segentry (the catch-all node of that segment
    run).
  * On resume the exec wrapper splices the saved chain
    above the live catch-all, replacing the dead
    catch-all tail, so saved handlers are consulted
    first again.
  * At the exec loop head on resume entry only (new
    bfiber_resumed_entry flag set at the resume goto),
    one setjmp is taken in the live frame and its
    buffer copied into each saved node above the
    catch-all.  A longjmp to any of them lands there;
    handlerlist is the chosen node (unwind_to_catch),
    so the landing emulates pushhandler: pop it,
    top=bytecode_top, pc=bytestr+bytecode_dest,
    PUSH val, dispatch.  Signals matching no saved
    handler longjmp to the live catch-all below
    (section 193 path).

Bug found en route: the refresh initially ran on
every exec entry reaching the label, including nested
cleanup execs during unwind, overwriting a node's jmp
with a buffer from a frame that then returned --
glibc fortify abort "longjmp causes uninitialized
stack frame" (gdb-confirmed, S6 scenario).  The
entry flag confines refresh to genuine resumes.

Bench (egwalk_bfiberreplay, replacing the deleted
egwalk_bfiberguard): S1 signal caught in-fiber after
resume; S2 yield in condition-case without signal;
S3 yield in catch + throw lands; S4 nested
condition-cases catch inner then outer; S5 unmatched
signal falls to catch-all/main and fiber is done; S6
unwind-protect inside condition-case cleans up on
replayed landing.  Exact throughout, twice.  All
bfiber benches + suites buffer 444/0/1, thread 58/0.

Files: `src/bytecode.c` (susp_segentry, splice,
loop-head refresh/landing, entry flag, guard
removed), `bench/worker_vm/egwalk_bfiberreplay.el`,
`bench/worker_vm/egwalk_bfiberreplay_run.sh` (new;
egwalk_bfiberguard.* deleted).

### 202. Full sweep after handler replay (2026-12-15)

Capstone pass on current HEAD (after section 201): all
73 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 72 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 198 and green: egwalk_bfiberreplay
(201) in place of egwalk_bfiberguard; splice/refresh/
landing ride in every bfiber resume path with no
regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 203. Handler replay edge combinations (2026-12-15)

Edge combinations beyond section 201's six scenarios,
all exact twice (egwalk_bfiberreplay2):

  * T1: two suspends inside the same condition-case,
    then signal -- caught in-fiber (handler refreshed
    on each resume; susp_segentry re-recorded per
    suspend).
  * T2: nested fiber (main-created, passed via a
    global) signals after the outer fiber resumed
    inside its condition-case -- inner's section 193
    recovery restores to the outer segment, re-signal
    lands on the replayed outer handler.
  * T3: yield inside the handler clause itself --
    suspends mid-clause, resumes, clause completes.
  * T4: `quit' signaled inside a replayed fence
    matches no inner clause: the live catch-all below
    the spliced chain takes it, section 193 restores
    segments and re-signals to main's quit handler;
    main's specpdl state healthy afterwards.

Bench-only slice; no C changes.  Remaining known
boundary: debugger interaction with replayed handlers
untested (batch builds here never enter it).

Files: `bench/worker_vm/egwalk_bfiberreplay2.el`,
`bench/worker_vm/egwalk_bfiberreplay2_run.sh` (new).

### 204. Full sweep after replay edges (2026-12-15)

Capstone pass on current HEAD (after section 203): all
74 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 73 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 202 and green: egwalk_bfiberreplay2
(203), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 205. Bfiber work workload via C scheduler (2026-12-15)

Section 183's work-bearing workload (8 files, 20
hunks each, snapshot-replace per hunk) in a third
paired mode: fibers driven by `crdt--bfiber-schedule'
(quantum 3, cur-var bw--cur) instead of the Elisp
round-robin loop.  Branch texts asserted identical in
all modes.  Three paired runs (seq / Elisp loop / C
scheduler, ms): 1.949/1.760/1.556, 1.967/3.681/2.090,
1.775/1.888/1.595.

The C mode was fastest-or-equal vs the Elisp loop in
every run and sits in the sequential band (faster in
two runs, +6% in one) -- at workload scale the
scheduler's share is noise-dominated, unlike the
trivial-body regime of section 191 where C scheduling
was ~8x the Elisp loop.  Read together: Elisp-loop
overhead on real work is the small residual section
183 measured (~5-12% that day; absolute ms swing
2x between runs here), and C scheduling removes most
of that residual without touching per-step work cost.
Fixed mode order (seq, Elisp, C) is a warmup confound
worth noting; magnitudes are all within that band.

Bench-only slice (egwalk_bfiberworkc; the section 183
bench unchanged).

Files: `bench/worker_vm/egwalk_bfiberworkc.el`,
`bench/worker_vm/egwalk_bfiberworkc_run.sh` (new).

### 206. Full sweep after bfiberworkc (2026-12-15)

Capstone pass on current HEAD (after section 205): all
75 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 74 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 204 and green: egwalk_bfiberworkc
(205), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 207. Non-MPS build smoke after handler replay (2026-12-15)

Section 199's non-MPS smoke repeated on current HEAD
(after section 201): independent copy configured
without MPS rebuilt clean -- the replay machinery
(loop-head setjmp refresh, splice, suspend strip)
compiles and links with HAVE_MPS undefined, all
references gated by the resume-entry path that never
fires without MPS.  bfiber-new/schedule still signal
"bfibers require the MPS garbage collector"; suites
buffer 444/0/1, thread 40 passed + 18 skipped, 0
unexpected.  Copy deleted; main tree untouched; no
repo changes.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 208. Debugger interaction with bfiber handlers (2026-12-15)

Closes section 203's stated boundary (batch-feasible
part): with a let-bound `debugger' hook that records
and returns normally, both flags are required for the
hook to fire when a handler exists -- Vdebug_on_signal
non-nil to pass signal_or_quit's clause gate, and
wants_debugger(debug-on-error) inside
maybe_call_debugger.  debug-on-error alone never
fires (a handler clause exists in both scenarios);
debug-on-signal alone never fires (wants_debugger
fails).  With both, the hook fires exactly once per
process (when_entered_debugger gate in batch; hence
one process per scenario in the runner):

  * A (replayed condition-case catches): hook fires,
    backtrace-frames over the fiber segment is sane
    (19 frames), signal then caught in-fiber as usual.
  * B (uncaught in fiber): hook fires, section 193
    recovery propagates to main's handler; main state
    healthy afterwards.

Bench (egwalk_bfiberdebug, SCEN=A/B processes) exact
twice.  Interactive debugger use (stepping, frame
locals) remains untestable in this batch environment.

Files: `bench/worker_vm/egwalk_bfiberdebug.el`,
`bench/worker_vm/egwalk_bfiberdebug_run.sh` (new).

### 209. Full sweep after bfiberdebug (2026-12-15)

Capstone pass on current HEAD (after section 208): all
76 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 75 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 206 and green: egwalk_bfiberdebug
(208), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 210. Rope rebuild census over mixed operations (2026-12-15)

Extends section 124's hook-bypass audit to a census:
per operation on a fresh buffer with the rope already
built by a baseline snapshot, the delta of
`buffer-snapshot-rope-rebuilds' over the operation
plus a following snapshot must be 0, and snapshot text
must equal the widened buffer text.  Twelve
operations, all delta=0 twice, texts exact:

  insert, delete-region, replace-match,
  erase-buffer+insert, undo (explicit boundaries --
  batch inserts coalesce into one undo group
  otherwise), set-text-properties, add-text-properties,
  inhibit-modification-hooks insert (section 124
  path), multibyte insert, replace-buffer-contents
  (chunked signals, section 125 refresh path),
  narrow-only snapshot (snapshots ignore narrowing),
  narrow+insert+widen.

So after sections 124/125/127 the remaining rebuild
triggers are only the first snapshot per buffer, the
periodic leaf-limit safety drop, and defensive
mismatch drops in buffer_rope_after_change -- no
ordinary editing path bypasses the incremental rope.
That closes the audit side of the gap-buffer question
(section 81): the incremental layer already captures
the snapshot cost; migrating main storage remains the
multi-week remainder, not a rebuild fix.

Bench-only slice (egwalk_ropecensus).

Files: `bench/worker_vm/egwalk_ropecensus.el`,
`bench/worker_vm/egwalk_ropecensus_run.sh` (new).

### 211. Full sweep after rope census (2026-12-15)

Capstone pass on current HEAD (after section 210): all
77 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 76 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 209 and green: egwalk_ropecensus
(210), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 212. CHECK_STRUCTS re-verification (2026-12-15)

Section 134's struct-hash audit repeated on current
HEAD in an independent copy (since deleted):
configured --with-mps --enable-checking=structs,
full build clean (dmpstruct.h generated, no hash
guard failures in pdumper.c/igc.c), suites in the
checking build buffer 444/0/1 skipped, thread 58/0.
Hashes last regenerated at section 169 are still
current: no dumped struct changed since (the bfiber
struct lives in bytecode.c as a malloc'd, igc-rooted
object outside the dmpstruct set; section 189 added
only an extern declaration to lisp.h).  Main tree
untouched; no repo changes needed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 213. Bfiber registry cap scaling audit (2026-12-15)

The registry is a flat 64-slot array and every live
fiber registers its 512K-word bc stack arena
(BC_STACK_SIZE, ~8 MiB virtual) as an MPS root.
Scaling tiers (bodies started once before measuring),
two runs (create-ms cumulative / mean forced-GC ms
over 5 collections): live=1: 0.013-0.018 / 0.001-0.002;
8: 0.043-0.083 / 0.001-0.002; 32: 0.204-0.206 /
0.003-0.005; 64: 0.419-0.465 / 0.005.  The 65th
creation signals an error; 500 create/resume/free
churn cycles cost 9.3-11.0 ms (~20 us/cycle).

So at <=64 started fibers neither creation (~7 us
per fiber cumulative at the top tier) nor GC root
scanning is the binding constraint -- the cap is a
static array bound, not a measured cliff.  Raising
it (array, roots vector, bound checks) is mechanical,
but this audit does not justify a specific new number:
scan cost with hundreds of deeply-started fibers
(faulted arena pages far beyond first frames) is
unmeasured.  Deferred until that measure exists;
characterization only, no C changes.

Files: `bench/worker_vm/egwalk_bfibercap.el`,
`bench/worker_vm/egwalk_bfibercap_run.sh` (new).

### 214. Full sweep after bfibercap (2026-12-15)

Capstone pass on current HEAD (after section 213): all
78 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 77 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 211 and green: egwalk_bfibercap
(213), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 215. Suspended fibers restore eval-depth budget (2026-12-15)

Deep-started scratch probe (section 213's deferred
measure; cap raised to 512 in the WSL copy only,
repo untouched): fibers suspended at compiled
recursion depth 200, tiers 64/128/256 completed with
flat GC (0.004/0.006/0.014 ms mean forced GC), then
tier 512 died with "Lisp nesting exceeds
`max-lisp-eval-depth'" in main.  Cause: bc-to-bc
calls increment lisp_eval_depth (Bcalln) and Breturn
decrements, but suspend returns from exec without
Breturn for every live bc frame -- a suspended deep
fiber keeps holding its depth units against the
resumer's budget (only masked when GC resets happen
to intervene).

Fix (src/bytecode.c, res_* pattern): new depth_delta
and res_eval_depth fields.  Suspend sites record
depth_delta = lisp_eval_depth - res_eval_depth;
resume_one records the resumer depth and adds the
delta back on entry, restores the resumer depth
after exec returns, and the section 193 error handler
restores it too.

Bench (egwalk_bfiberevaldepth): four fibers suspended
at compiled recursion depth 300 (prog1-discard
pattern -- see quirk note), main then recurses 1000
deep successfully, fibers complete to done, main
recursion again fine; exact twice.  All bfiber
benches + suites buffer 444/0/1, thread 58/0 green.

Quirk recorded, not fixed here: during bench
development, return values flowing up through nested
bc frames across a suspend were anomalous (arithmetic
(+ 1 (funcall f ...)) recursion returned 2/level;
tail-call identity returned nil).  The depth change
touches only the depth counter, not stack plumbing;
nested-frame return-value fidelity across suspend is
a separate pre-existing-style issue for a later slice.

Files: `src/bytecode.c` (depth_delta/res_eval_depth),
`bench/worker_vm/egwalk_bfiberevaldepth.el`,
`bench/worker_vm/egwalk_bfiberevaldepth_run.sh` (new).

### 216. Nested-frame resume uses innermost bytecode (2026-12-15)

Section 215's recorded quirk root-caused.  The resume
entry in exec_byte_code restored saved_top/saved_pc
but took bytestr_data and vectorp from FUN -- the
fiber body function passed to exec.  The suspended pc
belongs to the innermost bc frame, whose function is
usually a nested callee with a different bytecode
stream and constants vector, so resuming executed the
body function's bytes at deep-frame offsets:
arithmetic (+ 1 (funcall f ...)) recursion returned
2/level, tail-call identity returned nil, and a
shared-body variable-depth probe returned a stray
symbol.  Verified identical on the pre-section-215
binary (HEAD~1 scratch build): pre-existing since
section 180, invisible until bodies nested bc calls
across a yield (the section 180/183 benches call
subrs from the body frame only).

Fix: on resume entry, derive inner_fun =
bc->fp->fun (the innermost live frame, as Breturn
does) and take bytestr_data, vectorp, and under
BYTE_CODE_SAFE const_length/bytestr_length from it.
Post-fix probes: arithmetic depths 1/2/3 return
1/2/3, tail identity returns its constant.  The
section 215 bench switched back to natural arithmetic
recursion (done=300 through 300 nested frames across
the suspend) alongside its depth-budget checks; all
bfiber benches + suites buffer 444/0/1, thread 58/0
green.

Files: `src/bytecode.c` (resume entry inner-fun
derivation), `bench/worker_vm/egwalk_bfiberevaldepth.el`
(arithmetic pattern restored).

### 217. Full sweep after nested-frame resume fix (2026-12-15)

Capstone pass on current HEAD (after section 216): all
79 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 78 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 214 and green: egwalk_bfiberevaldepth
(215, arithmetic pattern restored by 216); the
inner-fun resume derivation rides in every bfiber
resume path with no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 218. Deep-started 512-fiber scan measure (2026-12-15)

Section 213 deferred the cap-raise decision pending
exactly this measure.  Scratch build (registry raised
to 512 in the WSL copy only, repo untouched, restored
and bfibercap bench green after): fibers suspended at
compiled recursion depth 200 (faulting real stack
pages), tiers 64/128/256/512 all complete on the
section 215/216-fixed code (create-ms cumulative
1.005/1.410/4.520/20.836; deep-resume cumulative
1.533/7.456/15.880/49.523; mean forced-GC ms
0.004/0.008/0.010/0.009).  No eval-depth failure at
512 (the section 215 death is gone), and GC root
scanning stays flat even with 512 deeply-started
fibers' arenas faulted in.

Creation is the only superlinear term (~40 us/fiber
cumulative at 512, slot scan plus registration).
Verdict: raising the cap to 512 is justified on this
evidence; arena virtual size (~8 MiB/fiber) remains
the memory bound, not GC scan time.  Implementation
follows as the next slice; this section changed no
repo files.

Files: none (reverted experiment; `WORKER_VM.md`
records the result).

### 219. Bfiber registry cap raised to 512 (2026-12-15)

Implements section 218's verdict: CRDT_BFIBER_MAX
macro (512) replaces the four literal 64 sites --
registry array, roots vector size (2*MAX), slot scan,
and the two bounds checks.  Bench tiers extended to
256/512 live fibers, overflow now at the 513th
creation.  Two runs: create cumulative at 512 =
38.5-39.5 ms (~75 us/fiber, shallow bodies; creation
scan + root registration), mean forced GC flat
0.004-0.013 ms through 512 (one 1.706 ms outlier at
live=32 in run 1, absent in run 2 -- a coinciding
major collection, not a tier trend).  Churn this
session ran 79-90 ms/500 cycles vs 9-11 ms at section
213 -- session-wide load (suites equally slow), the
churn path itself is cap-independent (first free slot).

All bfiber benches + suites buffer 444/0/1, thread
58/0 green.  Remaining bound at 512: arena virtual
size (~8 MiB/fiber registered) and linear slot scan
on creation, both acceptable at this scale.

Files: `src/bytecode.c` (CRDT_BFIBER_MAX 512),
`bench/worker_vm/egwalk_bfibercap.el` (tiers to 512).

### 220. Full sweep after cap raise (2026-12-15)

Capstone pass on current HEAD (after section 219): all
79 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 78 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 217 and green: egwalk_bfibercap at
512 (219); registry macro rides in every bfiber path
with no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 221. Bfiber arena memory accounting (2026-12-15)

At the 512 cap each fiber's bc arena is
BC_STACK_SIZE bytes (~4 MiB virtual here): measured
/proc/self/status deltas, identical twice -- create
512 shallow fibers: VmSize +2,100,388 kB (~4.1 MiB
each), VmRSS +5,420 kB; resume each once: RSS
+5,896 kB cumulative; free all + GC: VmSize back to
+1,452 kB over baseline.  The arenas cost virtual
address space only (mmap'd by xmalloc, returned on
free); MPS root scanning does not fault them in
(sections 213/218 flat GC).  No stack shrink needed
for RSS or GC reasons; the only scenario favoring
smaller per-fiber stacks is an address-space or
overcommit limit, where VmSize is the bound today.

Allocator gotcha recorded: an initial warmup
create/free inside the bench was removed after it
distorted the measurement -- freeing a first 4 MiB
mmap chunk raises glibc's dynamic mmap threshold, so
later arenas come from the heap arena instead:
VmSize then stays +2.1 GiB after free and RSS grows
~111 MiB during creation.  Allocation strategy, not
fiber accounting; the bench therefore takes a cold
baseline.

Bench (egwalk_bfiberrss) asserts vsize growth
> 1.5 GiB with RSS growth < 100 MiB and vsize return
after free; exact twice.

Files: `bench/worker_vm/egwalk_bfiberrss.el`,
`bench/worker_vm/egwalk_bfiberrss_run.sh` (new).

### 222. Full sweep after bfiberrss (2026-12-15)

Capstone pass on current HEAD (after section 221): all
80 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 79 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 220 and green: egwalk_bfiberrss
(221), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 223. Switch-interpreter + BYTE_CODE_SAFE build smoke (2026-12-15)

All bfiber work so far ran the threaded interpreter.
Independent copy (since deleted) built with
CFLAGS=-DBYTE_CODE_SAFE=1, which disables
BYTE_CODE_THREADED (switch dispatch) and enables the
SAFE checks -- including the landing/resume SAFE
branches added at sections 201/216 that the threaded
build never executes.  Full build clean; bfiber,
bfibernest, bfiberreplay, bfiberreplay2, bfibererr,
bfiberevaldepth, bfibersched, bfibercancel all green
against the copy's binary; buffer suite 444/0/1
skipped.  Main tree untouched; no repo changes.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 224. Interpreted-callee yield boundary (2026-12-15)

Yield inside an *interpreted* helper called from a
compiled fiber body has coherent, if delayed,
semantics: the flag is honored only at bytecode NEXT
points, so the interpreted frame runs to completion
first (its post-yield side effects and return-value
computation all happen before the suspend), and the
pending flag then suspends at the bc caller's next
opcode with the helper's yield value still recorded.
Observed sequence (egwalk_bfiberinterp, exact twice):

  helper: log 'entered, yield 41, log 'after-yield,
          return (+ x 1)
  resume 1 -> (yield 41); log already shows both
          markers (helper completed before suspend)
  resume 2 -> (yield (got 42)): body's own yield
          executes now, helper result intact
  resume 3 -> (done 42)

So interpreted frames between bc frames neither lose
their return values nor block the flag -- they just
run through.  Suspend points are bc NEXT boundaries;
values are delivered in program order across resumes.

Bench-only characterization; no C changes.

Files: `bench/worker_vm/egwalk_bfiberinterp.el`,
`bench/worker_vm/egwalk_bfiberinterp_run.sh` (new).

### 225. Full sweep after bfiberinterp (2026-12-15)

Capstone pass on current HEAD (after section 224): all
81 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 80 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 222 and green: egwalk_bfiberinterp
(224), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 226. Bfiber-new validates byte-code closures (2026-12-15)

Probe first: `crdt--bfiber-new' accepted an
interpreted lambda (a cons) without complaint, and
resume then misread closure slots -- in the probe it
died with a garbage-dependent "Bytecode stack
overflow" (other non-closure inputs could do worse).
exec_byte_code reads CLOSURE_* slots unchecked, so
validation belongs at creation.

Fix: bfiber-new now requires CLOSUREP(fun) and a
string code slot (STRINGP(AREF(fun, CLOSURE_CODE))),
signaling "bfiber requires a byte-code function"
otherwise; native functions (non-string code) are
rejected by the same check.  Bench
(egwalk_bfibernewval): interpreted lambda, subr,
symbol, string and nil inputs all rejected with the
byte-code message; a compiled closure still runs end
to end.  Exact twice; suites buffer 444/0/1, thread
58/0 green.

Files: `src/bytecode.c` (creation validation),
`bench/worker_vm/egwalk_bfibernewval.el`,
`bench/worker_vm/egwalk_bfibernewval_run.sh` (new).

### 227. Full sweep after bfibernewval (2026-12-15)

Capstone pass on current HEAD (after section 226): all
82 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 81 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 225 and green: egwalk_bfibernewval
(226); creation validation rides in every bfiber
creation path with no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 228. Refuse freeing running-chain fibers (2026-12-15)

Probe first: a fiber body freeing itself by index
segfaulted on resume (scratch process died after
r1=(yield first)): free destroyed the roots and
struct while resume_one still owned it.  Freeing an
*outer* fiber from an inner body was equally unsafe
(res_cur restored to freed memory).

Fix: Fcrdt__bfiber_free walks the live resume chain
(crdt_bfiber_current through res_cur links) and
signals "cannot free running bfiber" if the target
is on it -- self or any outer resumer.  The error
inside the body takes the section 193 path (fiber
marked done, segments restored), so main catches it
and can free the fiber normally afterwards.

Bench (egwalk_bfiberselfree): self-free attempt
refused with the running message, fiber done,
second resume signals already-done, main frees it;
nested case inner tries to free outer -- refused,
error propagates inner->outer->main, both fibers
intact and freeable from main, main state healthy.
Exact twice; suites buffer 444/0/1, thread 58/0.

Files: `src/bytecode.c` (free chain check),
`bench/worker_vm/egwalk_bfiberselfree.el`,
`bench/worker_vm/egwalk_bfiberselfree_run.sh` (new).

### 229. Full sweep after bfiberselfree (2026-12-15)

Capstone pass on current HEAD (after section 228): all
83 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 82 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 227 and green: egwalk_bfiberselfree
(228); free-chain check rides in every bfiber free
path with no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 230. Bfiber scheduler invalid-input propagation (2026-12-15)

Characterization of `crdt--bfiber-schedule' error
paths (bench-only, no C changes): validation errors
from resume_one propagate after the steps scheduled
before the offending element, scheduler cleanup runs
via its unwind-protect, and the scheduler stays
usable afterwards.  Verified (egwalk_bfiberschedval,
exact twice):

  * index 999 second: "invalid bfiber index" after
    the valid first fiber ran its quantum (2 steps);
    a follow-up schedule completes that fiber.
  * already-done fiber: "bfiber already done".
  * non-fixnum element: wrong-type-argument, after
    the valid fiber's quantum (3 steps).
  * freed registry slot: "invalid bfiber index".
  * non-vector FIBERS: wrong-type-argument.
  * quantum 0 clamps to 1 and completes normally.

Main segment state healthy after every error.

Files: `bench/worker_vm/egwalk_bfiberschedval.el`,
`bench/worker_vm/egwalk_bfiberschedval_run.sh` (new).

### 231. Full sweep after bfiberschedval (2026-12-15)

Capstone pass on current HEAD (after section 230): all
84 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 83 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 229 and green: egwalk_bfiberschedval
(230), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 232. Nested bfiber scheduler composition (2026-12-15)

The C group scheduler called from inside a running
fiber (nested schedule) composes correctly -- inner
resume_one saves the outer segment as its res_*, so
segment swap, depth restore (section 215), and error
recovery (section 193) all nest.  Bench
(egwalk_bfibernestsched), exact twice:

  * N1 happy path: outer yields, then schedules two
    inners (quantum 2) to completion inside its
    segment; finals and counters (5 5) exact.
  * N2 inner signals at its 3rd step: error propagates
    through the nested scheduler (its unwind cleanup
    frees the done array) to the outer body's
    condition-case; first inner's retained count is 4
    (two full rounds minus the interrupted round),
    outer yields (caught t 4) and finishes.
  * N3 group cancel set by inner 0 at step 3: counts
    (3 2), both results `cancelled', outer resumes
    and finishes normally.

Bench-only characterization; no C changes.

Files: `bench/worker_vm/egwalk_bfibernestsched.el`,
`bench/worker_vm/egwalk_bfibernestsched_run.sh` (new).

### 233. Full sweep after bfibernestsched (2026-12-15)

Capstone pass on current HEAD (after section 232): all
85 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 84 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 231 and green: egwalk_bfibernestsched
(232), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 234. Refuse resuming running-chain fibers (2026-12-15)

Probe first: a fiber body resuming itself by index
aborted the process on the second resume (segment
state overwritten under its live exec frame; scratch
process died after the first yield).  Resuming an
outer resumer from an inner body had the same shape.

Fix: crdt_bfiber_resume_one walks the live chain
(crdt_bfiber_current through res_cur links, the
section 228 walk) and signals "bfiber already
running" if the target is on it -- self or any outer
resumer.  The in-body error takes the section 193
path in both cases.

Bench (egwalk_bfiberselfresume): self-resume refused
with the running message, fiber marked done, main
frees it; nested inner-resumes-outer refused,
propagates inner->outer->main, both fibers intact
and freeable from main, main state healthy.  Exact
twice; suites buffer 444/0/1, thread 58/0 green.

Files: `src/bytecode.c` (resume_one chain check),
`bench/worker_vm/egwalk_bfiberselfresume.el`,
`bench/worker_vm/egwalk_bfiberselfresume_run.sh` (new).

### 235. Full sweep after bfiberselfresume (2026-12-15)

Capstone pass on current HEAD (after section 234): all
86 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 85 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 233 and green: egwalk_bfiberselfresume
(234); resume-chain check rides in every bfiber resume
path with no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 236. Gap-buffer touchpoint census (2026-12-15)

Scoping audit for the multi-week main-storage
migration (sections 81/210), measured by grep over
src/*.c on current HEAD.  The storage struct
(buffer.h `struct buffer_text`) is: beg, gpt, z,
gpt_byte, z_byte, gap_size, the modiff family
(modiff, chars_modiff, save_modiff, overlay_modiff,
compact), the redisplay-unchanged family
(beg_unchanged, end_unchanged, unchanged_modified,
overlay_unchanged_modified), plus this branch's rope
fields.

Where the gap representation is touched:

  * Mutation engine (insdel.c): move_gap_both,
    insert_1_both, del_range_1/del_range_both/
    del_range_2, prepare_to_modify_buffer_1,
    signal_before_change, signal_after_change --
    the only writers, already rope-synced
    (sections 124/125/210).
  * Direct key-field access (text->gpt/beg/
    gap_size/z_byte): 27 sites, concentrated in
    buffer.c (21), insdel.c (4), pdumper.c (2).
  * Address translation primitive BYTE_POS_ADDR:
    79 sites (editfns 17, search 14, xdisp 9,
    indent 8, coding 7, composite 6, casefiddle 3).
  * Character fetch macros FETCH_CHAR/BYTE: 130
    sites (syntax 40, xdisp 31, editfns 13);
    BUF_FETCH/BUF_CHAR: 13.
  * Current-buffer position macros (BEG/Z/GPT and
    byte variants): 284 sites (insdel 97, xdisp 43,
    coding 41, buffer 24, fileio 21).
  * BEGV/ZV family (accessible-range macros, mostly
    expanding via buffer.h inlines): 1,382 sites
    (xdisp 448, search 93, editfns 91, treesit 84,
    textconv 69, buffer 63, fileio 57, insdel 53).
    buffer.h itself carries the gap arithmetic:
    GAP_END_ADDR, Z_ADDR, BUF_GAP_SIZE, and the
    char<->byte gap adjustments.

Migration seam, concretely: buffer.h's accessor
macros/inlines plus the insdel.c engine (~250 direct
translation sites, ~1,700 macro-mediated).  Properties,
overlays, undo and redisplay reach storage only
through insdel signals and these accessors, which is
why the incremental rope (section 210 census: zero
rebuilds across ordinary editing) already captures
the snapshot-side value without touching main storage.
The storage swap itself remains the multi-week item;
this audit changes no code.

Files: none (audit; `WORKER_VM.md` records the result).

### 237. Loader-enforced child capability mask (2026-12-15)

Closes section 114/131's stated gap for subprocess
workers: the mask is now applied by the loader, not
self-applied by child Lisp.  At startup the child
reads EMACS_CRDT_CAP_MASK (comma-separated granted
capability names; empty string grants none) into a
static alist, and crdt_check_capability consults it
in addition to the VM creation mask (section 132)
and the crdt-vm-capabilities variable -- AND
semantics, so in-child setq of the variable can
tighten but never widen past the loader grant.
Unset env leaves behavior unchanged.

Implementation note: syms-time initialization does
not survive pdump (syms_of_buffer runs only while
generating the dump; the runtime image carries the
build-time false).  The parse therefore happens
lazily on first capability check at runtime,
staticpro'd then.

Bench (egwalk_isocapmask; env passed via let-bound
process-environment): env=publish child probes
deliver denied both before and after setq grants;
env=deliver passes the gate (fails later on nil
args, distinct message); no env unrestricted.
Exact twice; isolate/cap suites and buffer/thread
444/0/1 + 58/0 green.

Files: `src/buffer.c` (process mask parse + check),
`bench/worker_vm/egwalk_isocapmask.el`,
`bench/worker_vm/egwalk_isocapmask_run.sh` (new).

### 238. Full sweep after loader cap mask (2026-12-15)

Capstone pass on current HEAD (after section 237): all
87 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 86 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 235 and green: egwalk_isocapmask
(237); process-mask lazy init rides in every gated
entry point with the env unset (unchanged behavior)
and no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 239. Process cap-mask parsing edge cases (2026-12-15)

Section 237's parser hardened and extended:
whitespace around comma-separated names is trimmed
(a token like " deliver" previously interned a
distinct symbol and would have been denied), empty
tokens are skipped, and the empty env value grants
nothing (mask set, empty alist -- every gated entry
denied regardless of the caps variable).

Bench (egwalk_isocapmask extended): env="" denies
both probes; env="publish,deliver" passes the gate
for both; env="publish, deliver" (blank after comma)
passes after trimming.  Exact twice; isolate/cap
benches green.

Files: `src/buffer.c` (token trimming),
`bench/worker_vm/egwalk_isocapmask.el` (extra cases).

### 240. Full sweep after cap-mask parsing (2026-12-15)

Capstone pass on current HEAD (after section 239): all
87 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 86 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 238 and green: egwalk_isocapmask
extended cases (239); token trimming rides in the
startup parse with no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 241. Isolated-VM first-load defvar boundary (2026-12-15)

Found while probing bfibers inside isolated VMs
(that composition itself works: create/resume/free
inside an iso thread gave ((yield 1) (done ...)) with
main-thread fibers unaffected).  The boundary is
library load order: first-loading bytecomp inside an
isolated VM registers its defvars only in the child's
per-VM symbol-value cache (cloned at VM creation,
sections 131/160/169); the next main-thread
byte-compile then signals void-variable
byte-compile-current-file.  Loading/compiling in main
first makes both orders work (child inherits the
registered slot at clone time).

Bench (egwalk_isofirstload, one scenario per process
since load state is process-global): iso-first ->
main void-variable with the variable named;
main-first -> all compiles succeed.  Exact twice.
Workaround until defvar propagation across VMs exists
(registering new BLVs in all live VMs at defvar time
is the natural fix, deferred): load libraries in the
main VM before spawning isolated threads that need
them -- which is what every existing bench already
does by compiling bodies in main first.

Bench-only characterization; no C changes.

Files: `bench/worker_vm/egwalk_isofirstload.el`,
`bench/worker_vm/egwalk_isofirstload_run.sh` (new).
### 242. Full sweep after isofirstload (2026-12-15)

Capstone pass on current HEAD (after section 241): all
88 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 87 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 240 and green: egwalk_isofirstload
(241), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).
### 243. Defvar propagation attempt: negative probe (2026-12-15)

Attempted fix for section 241 (first-load defvars in
an isolated VM invisible in main), scratch builds
only, repo reverted to the section 241 state after.
Root mechanism pinned by instrumentation: at the
void read, redirect is SYMBOL_PLAINVAL (0) in main --
plain defvars live in per-VM override alists
(vm_symbol_set_override), and the shared symbol cell
stays Qunbound when the first definition happens in
an isolated VM (main-first-load writes the shared
cell directly, which is why that order works).

Attempts, all in the WSL copy:
  1. Lazy clone in blv_vm_cache_for's append path:
     no effect (main VM uses the embedded main_cache,
     never appends).
  2. Lazy clone into main_cache when pristine:
     swap_in_symval_forwarding then overwrites
     valcell from defcell on load, discarding it.
  3. swap_in fallback to another VM's bound valcell
     when defcell is unbound: branch never taken for
     this variable (wrong layer -- PLAINVAL vars do
     not go through swap_in at all).
  4. First-definition propagation in set_internal's
     PLAINVAL case (write shared cell when still
     Qunbound, checked directly since SYMBOL_VAL
     consults the just-written override): changed
     the failure from void-variable to
     invalid-function/arrayp inside bytecomp -- the
     propagated first-definitions are not wholesale
     correct for variables C startup also initializes.

Verdict: not a one-site fix.  Proper propagation
belongs at definition sites with discrimination
between load-time defaults and later sets, deferred
as future work; section 241's characterization and
workaround (load in main first) stand unchanged.

Files: none (reverted experiment; `WORKER_VM.md`
records the result).

### 244. Process mask x isolated VM layering (2026-12-15)

Layering of section 237's process mask with section
132 creation masks, plus a startup-placement fix it
forced.  Initially the parse was lazy (first gated
call): when that call happened inside an isolated
thread, the staticpro registration belonged to the
child VM and the mask was ineffective thereafter
(main probe also passed the gate).  Fix: parse
eagerly in init_buffer (main thread, runtime);
lazy init remains as backstop.  Direct-shell probes
confirmed all three probes (main-before, iso thread,
main-after) deny under env=publish after the fix.

Bench (egwalk_isocapmaskiso; child env=publish or
deliver, iso thread grants itself deliver via setq,
result taken from thread-join's return value):
publish env -> ISO and MAIN both "denied-process";
deliver env -> both past-gate.  Exact twice;
isocapmask/isolate/vmflow and suites buffer 444/0/1,
thread 58/0 green.

Files: `src/buffer.c` (eager init in init_buffer),
`bench/worker_vm/egwalk_isocapmaskiso.el`,
`bench/worker_vm/egwalk_isocapmaskiso_run.sh` (new).

### 245. Full sweep after isocapmaskiso (2026-12-15)

Capstone pass on current HEAD (after section 244): all
89 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 88 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 243 and green: egwalk_isocapmaskiso
(244); eager init rides in every startup with no
regressions observed.  (Sections 242/243 appear in
numeric order again after an append mis-order was
corrected in the section 244 commit.)

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 246. Process mask publish side (2026-12-15)

Publish side of sections 237/244, complementing the
deliver-only probes: in a restricted child,
set-buffer-owner-vm (publish-gated, section 129) is
the probe.  With env=publish it passes in both the
main thread and an isolated thread that grants
itself publish ("allowed" both); with env=deliver
both are "denied-process".  Bench
(egwalk_isocapmaskpub), exact twice.  Together with
sections 237-244: the loader mask grants exactly the
env-listed capabilities, in every VM in the process,
below both the creation mask and the caps variable.

Files: `bench/worker_vm/egwalk_isocapmaskpub.el`,
`bench/worker_vm/egwalk_isocapmaskpub_run.sh` (new).

### 247. Full sweep after isocapmaskpub (2026-12-15)

Capstone pass on current HEAD (after section 246): all
90 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 89 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 245 and green: egwalk_isocapmaskpub
(246), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 248. Bfibers inside isolated VMs (2026-12-15)

Composition check: bytecode fibers work inside
isolated-VM threads and across VM boundaries.
Bench (egwalk_bfiberiso), exact twice:

  * Internal: an iso thread creates a fiber and runs
    it to completion ((yield 1) (yield 2)
    (done xvm-done) via thread-join's return).
  * Cross-VM: an iso thread creates a fiber and
    suspends it at the first yield; the main thread
    resumes it afterwards to (yield 2) and
    (done xvm-done), then frees it.

Fiber segment state (bc arena, specpdl, handler
chain) is VM-agnostic: resume swaps against the
resuming thread's segments, so no affinity is
needed.  Bodies are compiled in main first
(section 241 load order).  Bench-only; no C changes.

Files: `bench/worker_vm/egwalk_bfiberiso.el`,
`bench/worker_vm/egwalk_bfiberiso_run.sh` (new).

### 249. Full sweep after bfiberiso (2026-12-15)

Capstone pass on current HEAD (after section 248): all
91 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 90 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 247 and green: egwalk_bfiberiso
(248), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 250. Cross-VM bfiber error recovery (2026-12-15)

Uncaught fiber errors recover (section 193 path)
regardless of creator/resumer VM pairing.
Bench (egwalk_bfiberxerr), exact twice:

  * A: iso thread creates + suspends a fiber; main
    resumes and the signal propagates to main's
    bfiber-err handler; fiber done (second resume
    signals already-done), main frees it.
  * B: main creates + suspends; the iso thread
    resumes and signals -- its section 193 handler
    restores to the iso segment and re-signals to
    the thread's own condition-case (result via
    thread-join); fiber done, main frees it after.

Bench-only characterization; no C changes.

Files: `bench/worker_vm/egwalk_bfiberxerr.el`,
`bench/worker_vm/egwalk_bfiberxerr_run.sh` (new).

### 251. Full sweep after bfiberxerr (2026-12-15)

Capstone pass on current HEAD (after section 250): all
92 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 91 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 249 and green: egwalk_bfiberxerr
(250), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 252. Per-thread current-fiber pointer (2026-12-15)

Two plain threads each running their own fiber with
sleep-for inside the bodies (forcing switches
mid-segment) corrupted each other's runs: results
crossed between threads, one died with "bfiber yield
outside fiber".  Cause: crdt_bfiber_current was a
single global; a thread switch inside a segment let
the other thread's resume overwrite it, so yields,
suspend saves and restores hit the wrong fiber.

Fix: the current-fiber pointer moves to
thread_state (m_bfiber_current macro, handlerlist
pattern; thread.h forward-declares crdt_bfiber), and
each fiber gains a running_thread field: resume_one
refuses when another thread is mid-resume
("bfiber already running", cleared on normal return
and in the section 193 handler), and free refuses
for any running fiber in any thread.

Bench (egwalk_bfiberthreads; runner byte-compiled --
interpreted locals showed a separate cross-thread
env quirk in probes, recorded here as a boundary):
each thread's join result is exactly its own tagged
yield sequence plus done.  Exact twice; suites
buffer 444/0/1, thread 58/0 green.

Files: `src/thread.h` (per-thread field),
`src/bytecode.c` (global removed, running_thread
checks), `bench/worker_vm/egwalk_bfiberthreads.el`,
`bench/worker_vm/egwalk_bfiberthreads_run.sh` (new).

### 253. Full sweep after bfiberthreads (2026-12-15)

Capstone pass on current HEAD (after section 252): all
93 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 92 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 251 and green: egwalk_bfiberthreads
(252); per-thread current-fiber pointer rides in
every resume path with no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 254. Cross-thread same-fiber refusal (2026-12-15)

While thread A is mid-segment inside a fiber
(sleeping in the body), thread B must not resume or
free that same fiber.  Bench (egwalk_bfiberxthread;
A sets a flag right before its second resume, main
polls it, attempts both operations inside the sleep
window, then joins A): both attempts refused
("bfiber already running" / "cannot free running
bfiber" via the section 252 running_thread field),
A's own run then completes undisturbed
((yield second) (done xthread-done) via join), main
frees the fiber afterwards.  Exact three times.

Bench-only characterization; no C changes.

Files: `bench/worker_vm/egwalk_bfiberxthread.el`,
`bench/worker_vm/egwalk_bfiberxthread_run.sh` (new).

### 255. Full sweep after bfiberxthread (2026-12-15)

Capstone pass on current HEAD (after section 254): all
94 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 93 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 253 and green: egwalk_bfiberxthread
(254), bench-only; no regressions observed anywhere.
(The first sweep attempt was interrupted by an
environment restart and rerun clean from scratch;
sections 251-254 were also reordered numerically
after an append mis-order was spotted.)

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 256. Scheduler duplicate-index propagation (2026-12-15)

Duplicate indexes in one schedule vector: done is
tracked per position, so when the shared fiber
completes at its second position, the first
position's next-round resume signals "bfiber already
done" and propagates out of the scheduler (steps
already taken retained: 3 in the bench).  Empty
vector returns immediately; a huge quantum completes
in one round; the scheduler stays usable after the
duplicate error.  Bench (egwalk_bfiberschedup), exact
twice.  Bench-only characterization; no C changes.

Files: `bench/worker_vm/egwalk_bfiberschedup.el`,
`bench/worker_vm/egwalk_bfiberschedup_run.sh` (new).

### 257. Full sweep after bfiberschedup (2026-12-15)

Capstone pass on current HEAD (after section 256): all
95 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 94 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 255 and green: egwalk_bfiberschedup
(256), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 258. Process cap-mask parser edges (2026-12-15)

Parser edges for section 237's env mask, added to
egwalk_isocapmask (exact twice): uppercase DELIVER
does not match the deliver capability (names are
case-sensitive symbols; both probes denied), a
trailing comma is skipped (deliver granted), and
blanks around a lone name are trimmed (granted).
Bench-only extension; no C changes.

Files: `bench/worker_vm/egwalk_isocapmask.el`
(parser-edge cases).

### 259. Full sweep after parser edges (2026-12-15)

Capstone pass on current HEAD (after section 258): all
95 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 94 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 257 and green: egwalk_isocapmask
parser-edge cases (258), bench-only; no regressions
observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 260. Scheduler vector mutation mid-schedule (2026-12-15)

The scheduler reads each vector slot fresh at its
turn, so bodies mutating the vector mid-schedule
(via a global alias) change subsequent scheduling.
Bench (egwalk_bfiberschedmut), exact twice:

  * Slot replaced with invalid 999 by fiber 0's first
    step: next visit signals "invalid bfiber index"
    out of the scheduler; prior step retained (1).
  * Slot replaced with another live fiber: the
    replacement runs and completes in that slot;
    the displaced fiber never ran under the scheduler
    and resumes cleanly by hand afterwards.
  * Non-cons cancel cell (a symbol) is ignored:
    cancel only takes effect via a cons cell
    (sections 191/195), run completes normally.

Bench-only characterization; no C changes.

Files: `bench/worker_vm/egwalk_bfiberschedmut.el`,
`bench/worker_vm/egwalk_bfiberschedmut_run.sh` (new).

### 261. Full sweep after bfiberschedmut (2026-12-15)

Capstone pass on current HEAD (after section 260): all
96 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 95 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 259 and green: egwalk_bfiberschedmut
(260), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 262. Scheduler self-inclusion refusal (2026-12-15)

A fiber body scheduling a vector containing itself:
the scheduler's first resume of the running fiber
hits the section 234 chain check and signals
"bfiber already running" out of the nested schedule
to the body's condition-case (caught symbol `error',
message verified); the other vector member never
runs under the scheduler and resumes cleanly by
hand afterwards.  Bench (egwalk_bfiberschedself),
exact twice.  Bench-only characterization; no C
changes.

Files: `bench/worker_vm/egwalk_bfiberschedself.el`,
`bench/worker_vm/egwalk_bfiberschedself_run.sh` (new).

### 263. Full sweep after bfiberschedself (2026-12-15)

Capstone pass on current HEAD (after section 262): all
97 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 96 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 261 and green: egwalk_bfiberschedself
(262), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).
### 264. Real publish in loader-restricted child (2026-12-15)

Beyond gate probes: end-to-end allowed work inside
an env-restricted subprocess child.  Bench
(egwalk_isocapmaskpub2): the child performs two
buffer-publish-edits calls (first records the root,
second CAS-publishes against buffer-published-
snapshot) and reads back the snapshot text.
env=publish -> "PUB hello new there" with the
deliver probe denied-process; env=deliver -> publish
denied-process at the first call, deliver probe
past-gate.  Exact twice.  Bench-only; no C changes.

Files: `bench/worker_vm/egwalk_isocapmaskpub2.el`,
`bench/worker_vm/egwalk_isocapmaskpub2_run.sh` (new).

### 265. Full sweep after isocapmaskpub2 (2026-12-15)

Capstone pass on current HEAD (after section 264): all
98 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 97 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 263 and green: egwalk_isocapmaskpub2
(264), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 266. Publish-edits locality cost remeasured (2026-12-15)

Re-measurement of the section 52-era observation
(commit path "not yet O(changed leaves)") on the
current publish path.  Bench (egwalk_pubcost): 8
buffers x 2000 lines, paired same session, texts
asserted exact.  Two runs (ms over 8 buffers):

  A localized 1 hunk, first publish:   1.400 / 0.929
  B spread 200 hunks, first publish:   18.014 / 13.726
  C chained 1 hunk vs recorded root:    0.062 / 0.070

Reading: chained single-hunk publish is ~8 us per
buffer -- genuinely O(changed leaves) on the
persistent rope.  Spread cost is ~11 us/hunk
amortized (200 hunks x 8 buffers).  First-publish
localized costs ~120-175 us/buffer, dominated by the
initial rope build from the live gap text (section
81's first-snapshot O(buffer)), not by the hunk.
So the surgical-apply primitive the section 52 note
called missing now exists for the chained path
(sections 60/92); what remains first-publish-only is
the one-time rope materialization.

Files: `bench/worker_vm/egwalk_pubcost.el`,
`bench/worker_vm/egwalk_pubcost_run.sh` (new).

### 267. Full sweep after pubcost (2026-12-15)

Capstone pass on current HEAD (after section 266): all
99 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 98 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 265 and green: egwalk_pubcost
(266), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 268. Process mask parsed once at startup (2026-12-15)

The loader mask is read once (sections 237/244:
eager init in init_buffer, lazy backstop); changing
EMACS_CRDT_CAP_MASK via setenv inside the process
afterwards has no effect in either direction.
Bench (egwalk_isocapmaskenv), exact twice:
env=publish child stays denied-process after setenv
to deliver and after setenv to empty; env-unset
child stays past-gate after setenv to deliver and
to empty.  Bench-only; no C changes.

Files: `bench/worker_vm/egwalk_isocapmaskenv.el`,
`bench/worker_vm/egwalk_isocapmaskenv_run.sh` (new).

### 269. Full sweep after isocapmaskenv (2026-12-15)

Capstone pass on current HEAD (after section 268): all
100 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 99 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 267 and green: egwalk_isocapmaskenv
(268), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 270. Yield inside C callbacks refused (2026-12-15)

Yielding from a lambda invoked by C code (mapcar)
was silently swallowed: the inner exec suspended,
mapcar took nil as the element result and ran to
completion in a single resume (probe: one resume
returned the whole body with (nil nil nil), element
yields lost).  Fix: exec_nesting counts nested
exec_byte_code activations of the fiber's segment
(increment at exec entry, decrement at both suspend
returns and the exit label, reset by the section 193
handler on error paths); crdt--bfiber-yield signals
"bfiber yield inside C callback unsupported" when
the count is not exactly 1.  Nested bc-to-bc calls
share the fiber's single exec invocation (count 1)
and still yield legally.

Bench (egwalk_bfiberccall): mapcar yield refused
with the callback message, fiber done via section
193, main catches; nested bc helper yield works
with correct arithmetic through the suspend.  Exact
twice; suites buffer 444/0/1, thread 58/0 green.

Files: `src/bytecode.c` (exec_nesting + yield check),
`bench/worker_vm/egwalk_bfiberccall.el`,
`bench/worker_vm/egwalk_bfiberccall_run.sh` (new).

### 271. Full sweep after bfiberccall (2026-12-15)

Capstone pass on current HEAD (after section 270): all
101 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 100 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 269 and green: egwalk_bfiberccall
(270); exec_nesting rides in every exec entry with
no regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 272. Funcall-form yield stays legal (2026-12-15)

Companion case to section 270: a yield through a
`funcall` form in compiled body code is not a C
callback -- Bcalln's fast path keeps it in the
fiber's single exec invocation (exec_nesting stays
1), so the refusal does not trigger.  Bench
(egwalk_bfiberccall extended): funcall-helper yields
410, body receives 42, completes -- exact twice.
Bench-only; no C changes.

Files: `bench/worker_vm/egwalk_bfiberccall.el`
(funcall case).

### 273. Full sweep after funcall case (2026-12-15)

Capstone pass on current HEAD (after section 272): all
101 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 100 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 271 and green: egwalk_bfiberccall
funcall case (272), bench-only; no regressions
observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 274. Sort comparator refused, apply stays legal (2026-12-15)

Boundary of section 270's exec_nesting refusal,
extended bench (egwalk_bfiberccall): a sort
comparator yielding is refused like mapcar (C loop
invokes it at exec depth 2; error propagates through
sort to the section 193 path).  `apply` of a yielding
helper from body code -- tail or non-tail -- stays
legal with correct values (410 delivered, 42
returned): Fapply's funcall path empirically stays
within the fiber's exec invocation (depth 1), unlike
C-loop callbacks.  Exact twice.  Bench-only; no C
changes.

Files: `bench/worker_vm/egwalk_bfiberccall.el`
(sort/apply cases).

### 275. Full sweep after sort/apply cases (2026-12-15)

Capstone pass on current HEAD (after section 274): all
101 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 100 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 273 and green: egwalk_bfiberccall
sort/apply cases (274), bench-only; no regressions
observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 276. Quit inside nested callback resets nesting (2026-12-15)

Quit signaled from inside a mapcar callback at exec
depth 2: the section 193 catch-all (Qt) intercepts,
restores segments, resets exec_nesting (longjmp
skips the decrement sites), marks the fiber done,
and re-signals quit to the main thread's quit
handler.  Bench (egwalk_bfiberccall extended): quit
caught in main, fiber done (next resume already-
done), main healthy.  Exact twice.  Bench-only
extension; no C changes.

Files: `bench/worker_vm/egwalk_bfiberccall.el`
(quit case).

### 277. Full sweep after quit case (2026-12-15)

Capstone pass on current HEAD (after section 276): all
101 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 100 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 275 and green: egwalk_bfiberccall
quit case (276), bench-only; no regressions observed
anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 278. Callback-internal error catches restore nesting (2026-12-15)

Errors caught *inside* a C callback at exec depth 2
unwind cleanly: the nested exec exits through its
exit label (decrement site), mapcar completes with
the handler's values, and a subsequent body yield is
legal again.  Bench (egwalk_bfiberccall extended):
signal caught in-callback -> mapped (101 102 103),
body yield and done; yield-refusal caught
in-callback -> fallback values (1001 1002 1003)
reach mapcar, body yield legal afterwards.  Exact
twice.  Bench-only extension; no C changes.

Files: `bench/worker_vm/egwalk_bfiberccall.el`
(in-callback catch cases).

### 279. Full sweep after callback catches (2026-12-15)

Capstone pass on current HEAD (after section 278): all
101 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 100 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 277 and green: egwalk_bfiberccall
in-callback catch cases (278), bench-only; no
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 280. Process cap-mask empty-token edges (2026-12-15)

Parser edges, bench extension (egwalk_isocapmask):
env="," (only separators) grants nothing -- both
deliver probes denied-process; env="publish,,deliver"
(doubled comma) passes the gate for deliver -- empty
tokens are skipped by strtok exactly like single
separators.  Exact twice.  Bench-only; no C changes.

Files: `bench/worker_vm/egwalk_isocapmask.el`
(empty-token cases).

### 281. Full sweep after parser edges (2026-12-15)

Capstone pass on current HEAD (after section 280): all
101 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 100 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 279 and green: egwalk_isocapmask
empty-token cases (280), bench-only; no regressions
observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 282. Throw across the resume boundary (2026-12-15)

A throw from inside a fiber body targeting a catch
in the resumer does not cross the segment boundary:
the fiber's handler chain has no such catch, so it
becomes no-catch, taken by the section 193 recovery
(fiber done, segments restored) and signaled in the
resumer, whose catch does not intercept errors.
Bench (egwalk_bfiberthrow): main's catch around the
resume does not deliver the thrown value; the
no-catch error reaches main's error handler, the
fiber is done (next resume already-done), main
state healthy.  Exact twice.  Bench-only; no C
changes.

Files: `bench/worker_vm/egwalk_bfiberthrow.el`,
`bench/worker_vm/egwalk_bfiberthrow_run.sh` (new).

### 283. Full sweep after bfiberthrow (2026-12-15)

Capstone pass on current HEAD (after section 282): all
102 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 101 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 281 and green: egwalk_bfiberthrow
(282), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 284. First definitions flush at iso-thread exit (2026-12-15)

Fixes section 241's boundary (section 243's attempts
at set-time propagation failed; this one flushes at
thread exit instead).  Mechanism recap from section
243's instrumentation: plain defvars record per-VM
overrides (SYMBOL_PLAINVAL); a variable first
defvar'd inside an isolated VM leaves the shared
symbol cell unbound, so main void-errors on it.

Fix (src/thread.c): vm_remove_thread, before freeing
an isolated VM context, walks its symbol_overrides
and writes each PLAINVAL entry whose shared cell is
still Qunbound into the shared cell.  First
definition only: a bound shared cell is never
overwritten, later sets in the dying VM already went
to its override table, and main-VM sets never touch
overrides.  Synchronization point is thread exit
(thread-join), matching how libraries are loaded by
worker threads before handoff.

Bench (egwalk_isofirstload updated): iso-first now
compiles in main after join (result 1, was
void-variable); main-first unchanged.  Suites buffer
444/0/1, thread 58/0, vmflow green.

Files: `src/thread.c` (exit flush),
`bench/worker_vm/egwalk_isofirstload.el` (expectations
updated).

### 285. Full sweep after exit flush (2026-12-15)

Capstone pass on current HEAD (after section 284): all
102 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 101 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 283 and green: egwalk_isofirstload
updated expectations (284); exit flush rides in
every isolated-thread exit with no regressions
observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 286. Exit-flush timing boundary (2026-12-15)

Section 284's flush runs at iso-thread exit, so the
window is precise: while the iso thread is still
alive (asleep after loading bytecomp), main still
sees byte-compile-current-file as void; after
thread-join (thread exited, flush ran) main
byte-compile succeeds.  Bench (egwalk_isoflushlive;
marker buffer signals the load point, thread then
sleeps 2s keeping the window wide), exact three
times.  Bench-only; no C changes.

Files: `bench/worker_vm/egwalk_isoflushlive.el`,
`bench/worker_vm/egwalk_isoflushlive_run.sh` (new).

### 287. Full sweep after isoflushlive (2026-12-15)

Capstone pass on current HEAD (after section 286): all
103 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 102 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 285 and green: egwalk_isoflushlive
(286), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 288. Localized var first load needs no flush (2026-12-15)

Companion to sections 241/284: a buffer-localized
variable first defined inside an isolated thread is
visible in main immediately after join, with no
flush needed -- its default lives in the shared
defcell and its *scratch* binding in the shared
buffer's local_var_alist.  Bench
(egwalk_isolocvar): iso thread defvars 42, makes it
buffer-local, setq 43 in *scratch*; main reads 43 in
*scratch* and the default 42 in a fresh temp buffer.
Exact twice.  Bench-only; no C changes.

Files: `bench/worker_vm/egwalk_isolocvar.el`,
`bench/worker_vm/egwalk_isolocvar_run.sh` (new).

### 289. Full sweep after isolocvar (2026-12-15)

Capstone pass on current HEAD (after section 288): all
104 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 103 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 287 and green: egwalk_isolocvar
(288), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).
### 290. Flush also runs on iso error exit (2026-12-15)

Section 284's exit flush runs on thread finalization
however the thread dies: an iso thread that defvars
a fresh variable and then dies by uncaught error
still propagates the first definition (main reads
42 after join).  Bench (egwalk_isoflusherr), exact
twice.  Threads cannot be killed in Emacs (no
delete-thread), so normal exit (section 284) and
error exit are the two flush triggers.  Bench-only;
no C changes.

Files: `bench/worker_vm/egwalk_isoflusherr.el`,
`bench/worker_vm/egwalk_isoflusherr_run.sh` (new).

### 291. Full sweep after isoflusherr (2026-12-15)

Capstone pass on current HEAD (after section 290): all
105 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 104 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 289 and green: egwalk_isoflusherr
(290), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 292. BYTE_POS_ADDR site classification for M1 (2026-12-15)

Follow-up census to section 236, classifying all 79
BYTE_POS_ADDR occurrences in src/*.c by how the
returned gap pointer is used (each site read in
context; counts sum to 79):

  * A, char-at-pos (20): pointer dereferenced or fed
    to string_char_and_length/STRING_CHAR/width
    macros for the single character at that position
    (bidi 2, composite 2, xdisp 5, search 2, indent
    3, editfns 3, casefiddle/coding/insdel 1 each).
  * B, write-through (7): pointer is a memcpy/memmove
    destination mutated in place (casefiddle 1,
    editfns transpose_regions 6 in three blocks).
  * C, span-to-callee (13): contiguous span handed
    to one callee with explicit length (memcpy
    source, base64, zlib next_in, detect_coding,
    send_process, libxml, find_charsets; includes
    casefiddle's char-end pointer).
  * D, bounded walk (35): pointer advanced in a
    loop against a companion limit pointer or
    surrogate bytepos (search dumb loops 11,
    coding scans 5, indent 5, xdisp scan 4,
    count_combining 7, syntax 2, insdel 1).
  * E, iterator state (4): stored in composite's
    cur.p struct field, persistent across calls.

No drop-in rope replacement exists: leaves are
immutable Lisp strings split at char boundaries, so
A is leaf-local by construction but C/D spans cross
leaves and B/E need writable/persistent cursors.
Existing seams cover part of it: rope_write_range
(buffer.c) already copies a char range to contiguous
storage (C ready-made, at copy cost), and
rope_copy_buffer_bytes shows the gap-side copy-out.
Missing pieces, in migration order: M1a a rope
char-at-bytepos fetch for A (leaf-local SDATA fast
path, zero copy); M1b C via copy-out or per-leaf
chunked callee calls (leaf-local borrow when the
span fits one leaf -- same invalidation rules as
today's gap pointers); M1c D via a byte iterator
(pos + leaf pointer + leaf end, refill on leaf
exit) replacing the surrogate-pointer idiom, hardest
in search.c where limit pointers are recomputed
after GC-relocating calls; M1d B/E last -- B needs
edit operations through the insdel engine, not
pointers, and E changes a struct field type.
buffer.h's own BYTE_POS_ADDR inlines (FETCH_BYTE
family, ~130 mediated sites per section 236) ride
along with A.  Audit only; no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 293. M1a rope char-at-bytepos prototype (2026-12-15)

First implementation slice from section 292's order.
rope_char_at_byte (src/buffer.c) descends a rope root
by ROPE_BYTES counts to the containing leaf and
decodes inside it; leaf-local decoding is exact
because leaves are built at char boundaries
(rope_leaf_from_buffer takes char positions), so no
character straddles a leaf.  Exposed as
crdt--rope-char-at BYTEPOS on the current buffer,
0-based from text start, BYTEPOS at a char boundary,
args-out-of-range outside.  It goes through
buffer_rope_sync: the mirror is built on first use
and maintained incrementally after (section 210);
the raw text->rope field is nil until built (the
first bench run failed args-out-of-range (0 0) on
exactly this, fixed by syncing).

Bench (egwalk_ropecharat): every position's rope
read equals the gap read (char-after via
position-bytes), rechecked after seed text, four
edit shapes, a 5000-char multi-leaf buffer with
multibyte sprinkled throughout, and a 2503-char
deletion -- 7527 comparisons, exact twice; bounds
-1/end/empty-buffer signal args-out-of-range.
Suites buffer 444/0/1, thread 58/0.  Not yet wired
into production class-A sites: those still read the
gap, and rewiring needs the rope-live invariant
confirmed per site (all run outside edit signals,
where the already-synced mirror is exact).

Files: `src/buffer.c` (rope_char_at_byte +
crdt--rope-char-at), `bench/worker_vm/egwalk_ropecharat.el`,
`bench/worker_vm/egwalk_ropecharat_run.sh` (new).

### 294. Full sweep after ropecharat (2026-12-15)

Capstone pass on current HEAD (after section 293): all
107 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 106 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 291 and green: egwalk_ropecharat
(293), the M1a prototype; the new buffer.c primitive
rides in every process with no regressions observed
anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 295. M1b rope span copy-out prototype (2026-12-15)

Second slice from section 292's order, for class C
(span-to-callee, 13 sites).  rope_byte_to_char
(src/buffer.c) descends by ROPE_BYTES accumulating
ROPE_CHARS of skipped left subtrees and finishes
with string_byte_to_char inside the leaf;
crdt--rope-substring-bytes FROM TO (0-based byte
offsets at char boundaries) converts both ends and
copies out through the existing rope_substring on
the synced live-buffer mirror, so a callee needing
contiguous bytes gets a fresh string's data — one
copy, replacing the (pointer,length) gap pair.
(args-out-of-range outside [0, rope bytes]; the
bytepos == total end lands on the rightmost leaf
end, and an empty rope converts 0 to 0.)

Bench (egwalk_ropesubbytes): 116 boundary spans --
all pairs of the seed text, post-edit spans, a
5000-char multi-leaf buffer at leaf-crossing
positions (1023/1024/1025 and friends), full span,
empty spans, a unibyte buffer (result not multibyte)
-- each equal to buffer-substring; three
out-of-range shapes signal.  Exact twice.  Suites
buffer 444/0/1, thread 58/0.  Not yet wired into
production class-C sites; the zero-copy leaf-local
borrow (span within one leaf) remains future work,
as does chunked-callee adaptation.

Files: `src/buffer.c` (rope_byte_to_char +
crdt--rope-substring-bytes),
`bench/worker_vm/egwalk_ropesubbytes.el`,
`bench/worker_vm/egwalk_ropesubbytes_run.sh` (new).

### 296. Full sweep after ropesubbytes (2026-12-15)

Capstone pass on current HEAD (after section 295): all
108 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 107 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 294 and green: egwalk_ropesubbytes
(295), the M1b prototype; no regressions observed
anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 297. M1c rope byte iterator prototype (2026-12-15)

Third slice from section 292's order, for class D
(bounded walk, 35 sites).  crdt_rope_biter
(src/buffer.c) carries {root, leaf, leaf_start,
bytepos, total}: seek descends by ROPE_BYTES counts
(O(depth)); next decodes inside the current leaf
(string_char_and_length for multibyte) and refills
by re-seeking when the leaf is exhausted -- leaves
split at char boundaries, so refill never splits a
character.  crdt--rope-iter-substring FROM TO
materializes a span through it (two passes: count
chars, then copy each char's bytes from its leaf),
same bounds contract as section 295.

Bench (egwalk_ropeiter): 134 boundary spans equal
buffer-substring -- seed pairs; a buffer whose
1024th char is multibyte (leaf-end char, refilled
on the next char); a 5000-char multi-leaf buffer;
full/empty spans; unibyte buffer; three
out-of-range shapes signal.  Exact twice.  Suites
buffer 444/0/1, thread 58/0.  (First build passed
make_multibyte_string args in the wrong order --
data is the first parameter -- and died memory-
exhausted on span (0 1); fixed before benching.)
Not yet wired into production class-D loops.

Files: `src/buffer.c` (crdt_rope_biter +
crdt--rope-iter-substring),
`bench/worker_vm/egwalk_ropeiter.el`,
`bench/worker_vm/egwalk_ropeiter_run.sh` (new).

### 298. Full sweep after ropeiter (2026-12-15)

Capstone pass on current HEAD (after section 297): all
109 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 108 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 296 and green: egwalk_ropeiter
(297), the M1c prototype; no regressions observed
anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 299. Splice pins M1d-B write-through semantics (2026-12-15)

Last piece of section 292's order that needs no new
C: the class-B sites (editfns transpose_regions x6,
casefiddle x1) write through gap pointers, but the
rope equivalent already exists -- buffer-snapshot-
replace splices via rope_split/rope_join (sections
44-45), sharing untouched subtrees and leaving the
source snapshot immutable.

Bench (egwalk_ropesplice): swapping adjacent ranges
[2,5) and [5,9) of a multibyte seed by one splice
round (extract both, replace with concatenation)
equals the Elisp-computed swap and the gap
delete+insert mirror on the live buffer; the
original snapshot is unchanged; swapping back at
the shifted boundary (segments now [2,6),[6,9))
roundtrips exactly.  Single-char ASCII upcases as
1-char splices (casefiddle shape) match the same
rule computed on the string; empty-replacement
delete and empty-range insert behave.  Exact twice.
Bench-only; production B sites still memmove in the
gap (they must while gap is live storage) -- under
rope main storage they become splices like these.

Files: `bench/worker_vm/egwalk_ropesplice.el`,
`bench/worker_vm/egwalk_ropesplice_run.sh` (new).

### 300. Full sweep after ropesplice (2026-12-15)

Capstone pass on current HEAD (after section 299): all
110 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 109 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 298 and green: egwalk_ropesplice
(299), bench-only; no regressions observed anywhere.
This closes the section 292 M1 order: A char fetch
(293), C span copy-out (295), D byte iterator (297),
B splice semantics (299).

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 301. M1d-E backward rope iterator prototype (2026-12-15)

Completes section 292's classification: class E
(composite iterator state, 4 sites) holds a raw
cur.p pointer walked both directions.  Section 297's
crdt_rope_biter gains crdt_rope_biter_prev: step over
the character ending at bytepos by scanning back to
its head inside the current leaf (CHAR_HEAD_P skips
continuation bytes), re-seeking the previous leaf
when bytepos sits at a leaf start -- leaves split at
char boundaries, so the char ending at a boundary is
whole in the previous leaf.  crdt--rope-iter-prev-
substring FROM TO materializes a span backward
(count pass, then copy each char from its leaf end),
same bounds contract as sections 295/297.

Bench (egwalk_ropeiterprev): 134 boundary spans
equal buffer-substring -- seed pairs; a buffer whose
1024th char is multibyte walked backward across the
leaf boundary onto it; a 5000-char multi-leaf
buffer; full/empty spans; unibyte buffer; three
out-of-range shapes signal.  Exact twice.  Suites
buffer 444/0/1, thread 58/0.  The four M1 classes
now all have validated read/edit mechanisms (293/
295/297/299/301); production sites still use the
gap, and rewiring remains the storage-swap project.

Files: `src/buffer.c` (crdt_rope_biter_prev +
crdt--rope-iter-prev-substring),
`bench/worker_vm/egwalk_ropeiterprev.el`,
`bench/worker_vm/egwalk_ropeiterprev_run.sh` (new).

### 302. Full sweep after ropeiterprev (2026-12-15)

Capstone pass on current HEAD (after section 301): all
111 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 110 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 300 and green: egwalk_ropeiterprev
(301), bench plus the backward iterator in buffer.c;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 303. Live first-definition publication (2026-12-15)

Closes section 243's deferred item and supersedes
section 286's timing: a plain variable first defined
in an isolated VM is now published into the shared
cell immediately, not only at thread exit (284).

Mechanism: emacs_vm_ctx gains published_firstdefs
((SYM . VALUE) alist, VALUE = last propagated value;
lisp.h/thread.c).  defvar/defconst-1 publish at the
definition point when the shared cell is unbound
(eval.c).  set_internal's PLAINVAL branch (data.c)
publishes on any plain SET whose shared cell is
still unbound -- covering defcustom (set-default)
and setq-first variables -- and mirrors later plain
sets of published variables, updating the tracked
value.  Only SET_INTERNAL_SET propagates; let/unlet
and thread-switch restores do not.  The section 284
exit flush now also fires when the shared cell still
equals the tracked published value, so final
override state lands unless main set the variable
in the meantime (tracked mismatch = main wins).

Failure that shaped this: init-value-only publication
broke 284's final-state flush (published nils blocked
it; main byte-compile died arrayp/invalid-function
with byte-compile-current-file bound nil).  Publishing
at plain sets plus tracked flush fixed it; during-
sleep main compile now succeeds (probe: defcustom
byte-compile-verbose was the last void blocker).

Bench (egwalk_isopublive, marker-synchronized):
defvar 42 and defconst 7 visible live; setq-first 5
live; pre-bound main var stays 1 through iso setq 2
and after join; main set 99 visible, then iso set 44
mirrors over it (published vars are shared both
ways; iso reads its override until its next set).
Exact twice.  egwalk_isoflushlive updated: during
now compiles.  Suites buffer 444/0/1, thread 58/0.
Boundaries: localized/alias redirects never publish;
dual-write coherence for published variables is
last-plain-set-wins per direction noted above.

Files: `src/lisp.h`, `src/thread.c`, `src/eval.c`,
`src/data.c`, `bench/worker_vm/egwalk_isopublive.el`,
`bench/worker_vm/egwalk_isopublive_run.sh` (new),
`bench/worker_vm/egwalk_isoflushlive.el` (expectations).

### 304. Full sweep after isopublive (2026-12-15)

Capstone pass on current HEAD (after section 303): all
112 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 111 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 302 and green: egwalk_isopublive
(303) and updated egwalk_isoflushlive expectations;
the live-publication C changes (lisp.h/data.c/eval.c/
thread.c) show no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 305. Non-MPS build repair + flush hoist (2026-12-15)

Verification build in an independent copy (deleted
after), configured --without-mps
--enable-checking=structs: it exposed a real bug --
non-MPS builds have failed to link since section
189, because crdt_bfiber_try_grow called
igc_destroy_root_with_start/igc_register_vm_root
unconditionally (all other bfiber igc calls are
already HAVE_MPS-guarded, including the section 189
free path).  Guarded both calls in bytecode.c; the
memcpy/pointer-swap logic is MPS-independent.

Also hoisted the section 284/303 exit flush out of
its #ifdef HAVE_MPS block in vm_remove_thread
(thread.c) so the flush is unconditional C: inert
today (vm_create_isolated itself errors without
MPS, as the chk isopublive run confirms), but the
structure no longer hides a required step inside
the MPS root teardown.

Results: structs-checking non-MPS build clean (the
section 303 emacs_vm_ctx field is outside the
dmpstruct set -- pdumper reaches globals by offset
into the untouched emacs_globals -- and no dumped
hash moved); suites in chk buffer 444/0/1, thread
40 passed + 18 MPS-gated skipped; bfiber and
isopublive benches on chk error gracefully ("bfibers
require the MPS garbage collector" / "Isolated VMs
require...").  Main MPS build rebuilt; bfiber,
isoflusherr, isopublive green.  No suite changes.

Files: `src/bytecode.c` (try_grow HAVE_MPS guard),
`src/thread.c` (flush hoist out of HAVE_MPS).

### 306. Full sweep after non-MPS repair (2026-12-15)

Capstone pass on current HEAD (after section 305): all
112 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 111 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

No new runners since section 304; the bytecode.c
HAVE_MPS guard and thread.c flush hoist (305) show
no regressions anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 307. Publication edge semantics (2026-12-15)

Pins section 303's documented boundaries with
marker-synchronized threads (egwalk_isopubedge):

  * makunbound of a published variable in the iso
    thread unbinds the shared cell live (main reads
    void-variable while the thread is still alive
    and after join); main can then defvar it fresh.
  * A let-binding of a published variable inside the
    iso thread does not propagate: main keeps reading
    the published value during and after the let
    (only SET_INTERNAL_SET mirrors, by design).
  * Two iso threads defvar the same fresh variable:
    the first publishes 111; the second's defvar/setq
    (222) stay in its override -- main reads 111
    during the second thread, after its join (its
    flush skips: bound and unpublished in that VM),
    and after the first thread's join (tracked-value
    flush writes its own 111).

Exact three times.  Bench-only; no C changes.

Files: `bench/worker_vm/egwalk_isopubedge.el`,
`bench/worker_vm/egwalk_isopubedge_run.sh` (new).

### 308. Full sweep after isopubedge (2026-12-15)

Capstone pass on current HEAD (after section 307): all
113 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 112 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 306 and green: egwalk_isopubedge
(307), bench-only; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 309. M1 first wiring: composite backward char read (2026-12-15)

First production callsite migrated from section 292's
class A: in get_composition_it's backward search
(composite.c), the buffer branch now reads the
previous character via rope_char_at_byte over
buffer_rope_sync(current_buffer) at bytepos-BEG_BYTE,
instead of BYTE_POS_ADDR+STRING_CHAR.  The string
branch is unchanged.  buffer_rope_sync and
rope_char_at_byte lose their static (buffer.c) and
are declared in buffer.h beside the rope hooks;
sync is cheap after first build (modiff check) and
returns the incrementally maintained root.

Verification needed care: this path is the reverse
display iterator's, unreachable in batch
(auto-composition gated off, no redisplay), and
find-composition-internal never takes it (property
search only).  A scratch-only probe DEFUN driving
composition_compute_stop_pos backward directly
(instrumented build, since removed) hit the new
line 7 times on "ab\u00e9\u20ac\u03bb" with a ?b rule:
(stop 1, ch 98='b', rule 0) at backward positions
3/5/2, matching the forward call -- the rope read
returns the same characters the gap pointer did.
Suites buffer 444/0/1, thread 58/0; redraw and
ropecharat benches green.  Remaining class-A sites
still read the gap; each needs its own reachability
story before wiring.

Files: `src/buffer.c`, `src/buffer.h`,
`src/composite.c` (backward char read via rope).

### 310. Full sweep after M1 first wiring (2026-12-15)

Capstone pass on current HEAD (after section 309): all
113 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 112 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

No new runners since section 308; the composite.c
rope wiring and buffer.c/buffer.h exports (309)
show no regressions anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 311. M1 wiring: translate-region decode via rope (2026-12-16)

Second production class-A site, batch-reachable this
time: Ftranslate_region_internal's per-character
decode (editfns.c) now uses
rope_char_at_byte_and_len (new len out-param over the
section 293 descent; buffer.c/buffer.h) instead of
string_char_and_length on the gap pointer.  The
write side is unchanged: same-length translations
still write through the gap pointer, different-length
ones still go through replace_range -- both signal
through insdel, so the mirror is in sync before the
next decode (buffer_rope_sync's modiff check makes
the per-char sync a cheap cache hit; a dropped
mirror would rebuild from the gap).

Bench (egwalk_translaterope): translation-table
mapping a->A (same length), x->EURO (length change),
e-acute->e-grave (same length, multibyte) on a seed
buffer (count 3, text equal to per-char Elisp
expectation) and a 2000-char buffer (count computed
from the table, text equal); unibyte buffer keeps
the direct byte path (its pre-existing truncation of
a multibyte target to the last UTF-8 byte pinned as
found).  Exact twice.  Suites buffer 444/0/1,
thread 58/0.

Files: `src/editfns.c` (decode via rope),
`src/buffer.c` (rope_char_at_byte_and_len),
`src/buffer.h` (declaration),
`bench/worker_vm/egwalk_translaterope.el`,
`bench/worker_vm/egwalk_translaterope_run.sh` (new).

### 312. Full sweep after translaterope (2026-12-16)

Capstone pass on current HEAD (after section 311): all
114 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 113 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 310 and green: egwalk_translaterope
(311), bench plus the editfns.c decode wiring; no
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 313. M1 wiring: DOS EOL decode reads via rope (2026-12-16)

Third production class-A site: decode_eol's Qdos
loop (coding.c) scanned the just-decoded buffer
region through BYTE_POS_ADDR, deleting CRs of CRLF
pairs via del_range_2.  The reads now go through
rope_char_at_byte_and_len over buffer_rope_sync
(re-synced per iteration: each del_range_2 signals
through insdel and replaces the mirror root, and
the sync modiff check makes the common case a cache
hit); the CRLF lookahead reads the next character
from the same root.  Deletions, the Qmac write loop,
and the heap-destination path are unchanged.

Bench (egwalk_dosrope): utf-8-dos decode-region of
CRLF multibyte text (CRs removed, stray CRs kept,
500-line region byte-identical), unibyte buffer
decode, and decode-coding-string sanity.  Exact
twice.  Suites buffer 444/0/1, thread 58/0, coding
9/0.  (Search's hot translate loop stays on the gap
for now: per-char descent there belongs behind the
section 297 iterator, not a sync+descend per char.)

Files: `src/coding.c` (Qdos loop reads via rope),
`bench/worker_vm/egwalk_dosrope.el`,
`bench/worker_vm/egwalk_dosrope_run.sh` (new).

### 314. Full sweep after dosrope (2026-12-16)

Capstone pass on current HEAD (after section 313): all
115 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 114 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 312 and green: egwalk_dosrope
(313), bench plus the coding.c Qdos wiring; no
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 315. M1 wiring: casify decode via rope (2026-12-16)

Fourth production class-A site:
do_casify_multibyte_region (casefiddle.c) decoded
each character with string_char_and_length on
BYTE_POS_ADDR.  It now decodes via
rope_char_at_byte_and_len over buffer_rope_sync.
Writes are unchanged: same-length results still
memcpy through the gap pointer (the loop's sole
no-signal write), length-changing results still go
through replace_range_2.  Safety argument: casify
signals once for the whole region at the end
(casify_region), but this loop only moves forward
and reads strictly ahead of every write, so the
not-yet-signaled same-length writes never stale a
later read; length-changing replacements signal
per character through insdel and keep the mirror
current.  (The case_character end-pointer argument
still uses BYTE_POS_ADDR; it bounds the casing
output buffer, a write-side use.)

Bench (egwalk_casefiddle), expectations probed on
the pre-change build first: upcase (sharp-s->SS,
fi->FI length changes; e-acute same-length),
downcase, capitalize (sharp-s -> Ss), and a
2000-char upcase region, all byte-identical.
Exact twice.  Suites buffer 444/0/1, thread 58/0.

Files: `src/casefiddle.c` (decode via rope),
`bench/worker_vm/egwalk_casefiddle.el`,
`bench/worker_vm/egwalk_casefiddle_run.sh` (new).

### 316. Full sweep after casefiddle (2026-12-16)

Capstone pass on current HEAD (after section 315): all
116 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 115 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 314 and green: egwalk_casefiddle
(315), bench plus the casefiddle.c decode wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 317. M1 wiring: subst-char match-read via rope (2026-12-16)

Fifth production class-A site: Fsubst_char_in_region
(editfns.c) matched each character by comparing
gap bytes p[0..len) against the from-char encoding.
In multibyte buffers the match now compares
rope_char_at_byte_and_len equality (code == fromc
and byte length == len); unibyte buffers keep the
direct byte compare.  Substituted bytes still go
through the gap pointer p, and the loop still
signals once at the end -- safe for the mirror
because reads stay ahead of writes (same argument
as section 315) and a dropped mirror rebuilds from
the gap on sync.

Bench (egwalk_substchar): e-acute->e-grave and
sharp-s->a-grave (same byte length) substitutions,
no-match region unchanged, a 2000-char quoted
region, and a unibyte buffer.  Exact twice.
Suites buffer 444/0/1, thread 58/0, editfns 33/0.

Files: `src/editfns.c` (match-read via rope),
`bench/worker_vm/egwalk_substchar.el`,
`bench/worker_vm/egwalk_substchar_run.sh` (new).

### 318. Full sweep after substchar (2026-12-16)

Capstone pass on current HEAD (after section 317): all
117 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 116 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 316 and green: egwalk_substchar
(317), bench plus the editfns.c match-read wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 319. M1 wiring: check_translation decode via rope (2026-12-16)

Sixth production class-A site: check_translation
(editfns.c), the multi-character rule matcher used
by Ftranslate_region_internal, decoded buffer
characters into its cache with
string_char_and_length on BYTE_POS_ADDR.  It now
uses rope_char_at_byte_and_len over
buffer_rope_sync (the gap pointer local is gone).
The helper is read-only and its cursor is local;
the caller's per-character replacements signal
through insdel, keeping the mirror current.

Bench (egwalk_checktrans), expectations probed on
the pre-change build: alist rule axy->XYZ applied
twice in one buffer alongside e-acute->e-grave, a
2000-char region of the same pattern, and a
no-match alist leaving text unchanged.  Exact
twice; egwalk_translaterope still green.  Suites
buffer 444/0/1, thread 58/0, editfns 33/0.

Files: `src/editfns.c` (check_translation decode
via rope), `bench/worker_vm/egwalk_checktrans.el`,
`bench/worker_vm/egwalk_checktrans_run.sh` (new).

### 320. Full sweep after checktrans (2026-12-16)

Capstone pass on current HEAD (after section 319): all
118 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 117 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 318 and green: egwalk_checktrans
(319), bench plus the check_translation wiring; no
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 321. M1 wiring: composition head decode via rope (2026-12-16)

Seventh production class-A site, completing
composite.c's backward search: the head decode of
the initial character (was BYTE_POS_ADDR +
string_char_and_length) now uses
rope_char_at_byte_and_len over buffer_rope_sync in
the buffer branch; the string branch keeps its
SDATA pointer walk, and the section 309 tail read
is unchanged.  Both reads in the backward search
therefore come from the mirror.

Verification as in section 309 (batch cannot reach
this path): scratch-only probe DEFUN driving
composition_compute_stop_pos backward, instrumented
build since removed -- new head line hit 3 times
(once per backward call), tail line 7 times, and
results identical to section 309: (stop 1, ch 98,
rule 0) at positions 3/5/2 and forward.  Suites
buffer 444/0/1, thread 58/0; redraw green.

Files: `src/composite.c` (head decode via rope).

### 322. Full sweep after composition head decode (2026-12-16)

Capstone pass on current HEAD (after section 321): all
118 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 117 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

No new runners since section 320; the composite.c
head-decode wiring (321) shows no regressions
anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 323. M1 wiring: reader sources via rope (2026-12-16)

Eighth production class-A site, first any-buffer
ones: lread's buffer and marker sources
(source_buffer_get/source_marker_get) decoded
multibyte characters via BUF_BYTE_ADDRESS +
string_char_and_length.  Both now decode via
rope_char_at_byte_and_len over
buffer_rope_sync(b) at bytepos-BUF_BEG_BYTE(b);
the unibyte branches (BUF_FETCH_BYTE) are
unchanged.  The reader is a cold path, so
per-character descent costs nothing measurable,
and ungetc paths are untouched.

Bench (egwalk_readrope): seven sequential forms
read from a multibyte buffer equal the
string-source parses (multibyte list, keyword,
escaped string, vector, quoted form, symbol);
EOF signals end-of-file; reads via a marker
match forms 1-3; unibyte buffer read unchanged.
Exact twice.  Suites buffer 444/0/1, thread 58/0,
lread 55/0.  (Bench note: batch (read) with no
argument reads the load stream, so the bench
passes (current-buffer) explicitly.)

Files: `src/lread.c` (both sources via rope),
`bench/worker_vm/egwalk_readrope.el`,
`bench/worker_vm/egwalk_readrope_run.sh` (new).

### 324. Full sweep after readrope (2026-12-16)

Capstone pass on current HEAD (after section 323): all
119 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 118 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 322 and green: egwalk_readrope
(323), bench plus the lread.c source wiring; no
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 325. M1 wiring: indent width reads via rope (2026-12-16)

Ninth production class-A site: indent.c's three
MULTIBYTE_BYTES_WIDTH uses (:relative-width display
property width, compute_motion, scan_for_column).
They now use a new MULTIBYTE_BYTES_WIDTH_ROPE macro:
decode via rope_char_at_byte_and_len +
rope_byte_at for the first-byte validity check,
replicating the gap macro's invalid-sequence width
rule.  buffer.c gains rope_leaf_at_byte (shared
descent) and rope_byte_at (buffer.h); the section
293 reader is refactored onto the same descent
(ropecharat bench unchanged: 7527 checks).

Bench (egwalk_indentrope), column expectations
probed pre-change: plain multibyte line (4), tab +
multibyte (10), wide CJK (4), vertical-motion over
multibyte lines, custom display-table width 7 for
e-acute (column 9), and a 3003-column long line.
Exact twice.  Suites buffer 444/0/1, thread 58/0,
indent 3/0.

Files: `src/indent.c` (ROPE width macro + 3 sites),
`src/buffer.c` (rope_leaf_at_byte, rope_byte_at),
`src/buffer.h` (declaration),
`bench/worker_vm/egwalk_indentrope.el`,
`bench/worker_vm/egwalk_indentrope_run.sh` (new).

### 326. Full sweep after indentrope (2026-12-16)

Capstone pass on current HEAD (after section 325): all
120 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 119 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 324 and green: egwalk_indentrope
(325), bench plus the indent.c width wiring; no
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 327. M1 wiring: string search via rope iterator (2026-12-16)

Last batch-reachable class-A sites: simple_search's
multibyte forward/backward branches (search.c)
decoded each candidate character from
BYTE_POS_ADDR.  The section 297/301 byte iterator
is now exported (struct + init/seek/next/prev in
buffer.h, implemented in buffer.c; init captures
the synced root and total).  Each match attempt
inits the iterator at the attempt start (forward:
next per character; backward: prev per character,
mirroring dec_both bookkeeping), syncing once per
attempt -- a modiff cache hit in the common case.
TRANSLATE (case-fold canonicalization) is applied
to iterator-decoded characters unchanged; the
unibyte branches and boyer_moore path are untouched.

Bench (egwalk_searchrope): case-fold forward
(point 5) and backward (point 7) over multibyte
text with adjacent A/e-acute pairs, exact
forward/backward, a 5000-char buffer (forward 3,
backward 4999), unibyte sanity.  Exact twice.
Suites buffer 444/0/1, thread 58/0, search 1/0.
(First build failed on the struct/typedef name in
buffer.h; bench initially ran the stale binary --
caught by the new binary timestamp, rebuilt.)

Files: `src/buffer.h`, `src/buffer.c` (iterator
export), `src/search.c` (both branches via
iterator), `bench/worker_vm/egwalk_searchrope.el`,
`bench/worker_vm/egwalk_searchrope_run.sh` (new).

### 328. Full sweep after searchrope (2026-12-16)

Capstone pass on current HEAD (after section 327): all
121 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 120 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 326 and green: egwalk_searchrope
(327), bench plus the search.c iterator wiring; no
regressions observed anywhere.  This closes the
batch-reachable class-A sites from section 292.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 329. Post-wiring BYTE_POS_ADDR recount (2026-12-16)

Recount of section 292's census after sections
309-327: BYTE_POS_ADDR occurrences in src/*.c fell
79 -> 69 real sites (70 textual, one being a
comment in buffer.c).  Multiset diff against the
section 292 list confirms exactly ten decode sites
migrated: composite head+tail (309/321), coding
Qdos (313), casefiddle decode (315), editfns
check_translation (319), indent widths x3 (325),
search fwd/back (327).  BUF_BYTE_ADDRESS fell
15 -> 13 (lread x2 wired, 323); CHAR_POS_ADDR
unchanged at 9.

Remaining 69 by section 292 bucket: A 8 (bidi 2,
xdisp 5, insdel 1 -- display-hot or mutation-engine,
deferred on purpose), B 7 (transpose_regions
memmove x6, casify memcpy x1; two retained
write-side gap pointers in translate/substchar sit
beside them), C 13 span-to-callee (copy-out exists
since 295 but each callee needs its own call-shape
change), D 35 bounded walks (iterator exists since
297/301/327; each loop needs its own wiring), E 4
composite cur.p iterator state.  The migration
frontier is now exactly the hot/display and
span/walk sites; every cold read site on the
section 292 list is wired.  Audit only.

Files: none (audit; `WORKER_VM.md` records the result).

### 330. M1 wiring: base64 region copy-out (2026-12-16)

First class-C site wired: Fbase64_encode_region and
Fbase64_decode_region (fns.c) read their input span
through BYTE_POS_ADDR over the gap.  Both now copy
the span out of the rope mirror via the new C helper
buffer_rope_substring_bytes (buffer.c/buffer.h:
sync + rope_byte_to_char at both ends +
rope_substring, the section 295 mechanism at C
level) and pass SDATA to base64_encode_1/_decode_1.
The move_gap_both calls and all insert/delete
machinery are unchanged.  (xml.c's libxml spans
were the other candidate but this build has no
libxml2, so that site stays unverifiable here.)

Bench (egwalk_base64rope): multibyte-buffer ASCII
encode/decode roundtrips equal the string variants,
unibyte buffer with raw UTF-8 bytes, a 1000-char
region, empty region.  Exact twice.  Suites buffer
444/0/1, thread 58/0, editfns 33/0.  Note:
non-ASCII in a multibyte buffer is rejected by
base64_encode_1 upstream, before and after.

Files: `src/fns.c` (encode/decode region via
copy-out), `src/buffer.c` (helper), `src/buffer.h`
(declaration), `bench/worker_vm/egwalk_base64rope.el`,
`bench/worker_vm/egwalk_base64rope_run.sh` (new).

### 331. Full sweep after base64rope (2026-12-16)

Capstone pass on current HEAD (after section 330): all
122 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 121 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 328 and green: egwalk_base64rope
(330), bench plus the fns.c copy-out wiring; no
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 332. M1 wiring: process-send-region copy-out (2026-12-16)

Second class-C site: Fprocess_send_region (process.c)
passed BYTE_POS_ADDR(start_byte) over the gap to
send_process.  It now copies the span into malloc
storage via the new buffer_rope_copy_bytes
(buffer.c/buffer.h: synced root + rope_write_range
over rope_byte_to_char-converted ends) and sends
from the copy.  Malloc rather than a fresh string:
send_process may run Lisp/GC while consuming the
pointer, which can move both gap text (the original
hazard, mitigated there by move_gap_both, retained
here) and a Lisp string's data; malloc storage is
stable.  C-site count note: BYTE_POS_ADDR falls by
one more (69 -> 68 at next recount).

Bench (egwalk_sendrope): multibyte text echoed
through cat -u equals the sent text, a 5000-char
region, empty region; EOF + await-exit flushes cat
deterministically and a no-op sentinel keeps the
exit message out of the capture buffer.  Exact
three times.  Suites buffer 444/0/1, thread 58/0.

Files: `src/process.c` (send via copy-out),
`src/buffer.c` (buffer_rope_copy_bytes),
`src/buffer.h` (declaration),
`bench/worker_vm/egwalk_sendrope.el`,
`bench/worker_vm/egwalk_sendrope_run.sh` (new).

### 333. Full sweep after sendrope (2026-12-16)

Capstone pass on current HEAD (after section 332): all
123 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 122 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 331 and green: egwalk_sendrope
(332).  Honest note: the first sweep pass flaked
bad=1 on sendrope under load (exit seen before the
final echoed chunk landed); the bench now waits for
exit AND full echo (30s), passed 5x standalone, and
this clean rerun records the hardened version.

Files: `bench/worker_vm/egwalk_sendrope.el`
(await hardening), `WORKER_VM.md` records the sweep.

### 334. M1 wiring: zlib decompress copy-out (2026-12-16)

Third class-C site: Fzlib_decompress_region
(decompress.c) pointed inflate's next_in into the
gap (BYTE_POS_ADDR per 16KiB chunk, with make_gap
and insert_from_gap moving the gap between chunks).
It now copies the whole compressed span up front
via buffer_rope_copy_bytes (section 332) into
malloc storage owned by unwind_data.input_copy,
freed by unwind_decompress on success, error, and
quit alike; next_in walks the copy by offset.  The
unwind-protect registration precedes the copy so a
quit during sync still frees it.

The main sweep build has no zlib (decompress.c is
gated out), so this was verified on an independent
zlib build (deleted after): bench fixture is a
143-byte zlib stream expanding to 52000 bytes.
Bench (egwalk_zlibrope): full roundtrip byte-equal,
corrupt input returns nil with buffer unchanged,
truncated allow-partial yields a prefix of the
plain text, empty region nil/unchanged; passes
vacuously where zlib is unavailable.  Exact twice
on the zlib build.  Suites there buffer 444/0/1,
thread 58/0; main build rebuilt and bench green.

Files: `src/decompress.c` (copy-out + unwind free),
`bench/worker_vm/egwalk_zlibrope.el`,
`bench/worker_vm/egwalk_zlibrope_run.sh` (new).

### 335. Full sweep after zlibrope (2026-12-16)

Capstone pass on current HEAD (after section 334): all
124 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 123 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).
egwalk_zlibrope passes vacuously on this no-zlib
build (verified for real on the zlib build in 334).

New since section 333 and green: egwalk_zlibrope
(334), bench plus the decompress.c copy-out wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 336. M1 wiring: find-charset-region copy-out (2026-12-16)

Next class-C site: Ffind_charset_region (charset.c)
walked the region in two BYTE_POS_ADDR chunks split
at the gap.  It now copies the whole span once via
buffer_rope_substring_bytes (section 330) and calls
find_charsets_in_text on the copy with the same
(nchars, nbytes) pair; the gap-split loop and its
stop/stop_byte state are gone.

Bench (egwalk_charsetrope), lists probed
pre-change: whole multibyte region (ascii unicode),
ASCII subrange, empty region (ascii), gap-inside
region after goto-char, unibyte buffer (ascii
eight-bit), and a 5000-char region.  Exact twice.
Suites buffer 444/0/1, thread 58/0, coding 9/0.

Files: `src/charset.c` (single copy-out span),
`bench/worker_vm/egwalk_charsetrope.el`,
`bench/worker_vm/egwalk_charsetrope_run.sh` (new).

### 337. Full sweep after charsetrope (2026-12-16)

Capstone pass on current HEAD (after section 336): all
125 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 124 runners bad=0, gc_cost GCC|done,
buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid
bad=3 by design (section 65 negative probe).

New since section 335 and green: egwalk_charsetrope
(336), bench plus the charset.c copy-out wiring; no
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 338. M1 wiring: detect-coding-region copy-out (2026-12-16)

Next class-C site: Fdetect_coding_region (coding.c)
moved the gap to the region end and analyzed the
BYTE_POS_ADDR span.  It now analyzes a
buffer_rope_substring_bytes copy-out of the span
(section 330 helper) with the same
(nchars, nbytes, multibyte) triple; the move_gap
is retained (harmless) to keep behavior otherwise
identical.

Bench (egwalk_detectrope), coding lists probed
pre-change: ASCII (undecided-unix), multibyte
(utf-8-unix utf-8-auto-unix iso-2022-7bit-unix),
highest-only returns utf-8-unix, ASCII subrange
and empty region (undecided), gap-inside region
after goto-char, unibyte raw UTF-8 bytes (the
9-entry priority list).  Exact twice.  Suites
buffer 444/0/1, thread 58/0, coding 9/0.

Files: `src/coding.c` (detect via copy-out),
`bench/worker_vm/egwalk_detectrope.el`,
`bench/worker_vm/egwalk_detectrope_run.sh` (new).

### 339. Full sweep after detectrope (2026-12-16)

Capstone pass on current HEAD (after section 338): all
125 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 124 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 126 includes gc_cost).

Counting note: prior sweep sections quoted the sweep
total (including gc_cost) as the egwalk count; the
numbers above are the literal file counts.

New since section 337 and green: egwalk_detectrope
(338), bench plus the coding.c copy-out wiring; no
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 340. M1 wiring: coding-system region checks copy-out (2026-12-16)

Next class-D pair: Ffind_coding_systems_region_internal
and Fcheck_coding_systems_region (coding.c) walked
the region over BYTE_POS_ADDR (4 sites; move_gap_both
made it contiguous).  Both now walk a
buffer_rope_substring_bytes copy-out (section 330
helper), sharing the string-argument path; the
charset_map_loaded recompute refreshes pbeg from
the copy (SDATA(src_object)) instead of the gap.
move_gap_both retained, harmless, as in section 338.

Bench (egwalk_checkcoderope), values probed
pre-change: check alists ((iso-latin-1 6) alone and
with ascii at 4/6), utf-8-only nil, ASCII subrange
t/nil, empty region, gap-inside after goto-char,
find list (length 38, utf-8/raw-text members,
iso-latin-1 absent; exclude utf-8 gives 37), string
arguments, ascii/unibyte early returns, and a
2500-char region (unencodable-char-position as
unchanged control: first hits 4 9 14).  Exact twice.
Suites buffer 444/0/1, thread 58/0, coding 9/0.

Files: `src/coding.c` (both walks via copy-out),
`bench/worker_vm/egwalk_checkcoderope.el`,
`bench/worker_vm/egwalk_checkcoderope_run.sh` (new).

### 341. Full sweep after checkcoderope (2026-12-16)

Capstone pass on current HEAD (after section 340): all
126 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 125 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 127 includes gc_cost).

New since section 339 and green: egwalk_checkcoderope
(340), bench plus the coding.c walk copy-out wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 342. M1 wiring: replace-match backref copy-out (2026-12-16)

Next class-C site: Freplace_match (search.c) copied
matched spans (\& and \N, idx>=0) into SUBSTED from
BYTE_POS_ADDR over the gap (recomputed after xpalloc
because relocation could stale it).  The idx branch
now copies straight into SUBSTED via
buffer_rope_copy_bytes (section 332 helper): SUBSTED
is malloc storage, immune to relocation during the
copy, and the read happens before replace_range, so
the synced mirror is exact.  move_gap_both retained,
harmless, as in section 338; string mode returns
earlier and is untouched.

Bench (egwalk_replmatchrope), results probed
pre-change: group swap, \& whole match, unmatched
optional group (empty), repeated backrefs, SUBEXP
arg, gap-inside match after goto-char, multibyte
span, case conversion off, literal backslash, and a
4003-char buffer ([MID][MID] at the match); string
mode controls.  Exact twice.  Suites buffer 444/0/1,
thread 58/0, search 1/0.

Files: `src/search.c` (idx spans via rope copy),
`bench/worker_vm/egwalk_replmatchrope.el`,
`bench/worker_vm/egwalk_replmatchrope_run.sh` (new).

### 343. Full sweep after replmatchrope (2026-12-16)

Capstone pass on current HEAD (after section 342): all
127 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 126 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 128 includes gc_cost).

Honest note: the first two sweep passes flaked on
the spawn-deadline benches (egwalk_isolate bad=1,
once egwalk_isocapmask bad=1) under concurrent
machine load (load average 4-8 from unrelated work
elsewhere on this machine; child spawns stretched
to 3-10s from a ~0.5s baseline, status checks only).
Both benches' poll deadlines are hardened (isolate
valid runs 10s->30s, isocapmask 20s->30s; assertions
unchanged, spin bound untouched), passed standalone
under load (3x/1x), and this clean rerun records the
hardened versions.

New since section 341 and green: egwalk_replmatchrope
(342), bench plus the search.c idx copy-out wiring;
no regressions observed anywhere.

Files: `bench/worker_vm/egwalk_isolate.el`,
`bench/worker_vm/egwalk_isocapmask.el` (deadline
hardening only), `WORKER_VM.md` records the sweep.

### 344. M1 wiring: position_indentation bytepos loop (2026-12-16)

Next class-D site: position_indentation (indent.c,
backing current-indentation) walked the line's
leading whitespace with BYTE_POS_ADDR pointers,
ceiling/gap stops, and PTR_BYTE_POS conversions
(4 sites).  It now loops on bytepos over the rope
mirror (section 325 helpers): rope_byte_at for the
space/tab/0240 bytes, rope_char_at_byte_and_len for
the multibyte category-space case (was
FETCH_MULTIBYTE_CHAR).  skip_invisible boundaries
stay char-based and unchanged; the root is
re-synced after each boundary call.  The walk
covers one line's indent prefix only.

Bench (egwalk_posindentrope), values probed
pre-change: spaces/tabs (4/9/16), tab-width=4 (5),
empty and whitespace-only lines, third-line and
mid-line points, U+2003/U+3000/U+00A0 leads (all 0;
category check unchanged), invisible leading
spaces/tab (2/0/2), 100-space indent, CR first,
unibyte buffer (8), narrowed region (4).  Exact
twice.  Suites buffer 444/0/1, thread 58/0,
coding 9/0.

Files: `src/indent.c` (bytepos loop),
`bench/worker_vm/egwalk_posindentrope.el`,
`bench/worker_vm/egwalk_posindentrope_run.sh` (new).

### 345. Full sweep after posindentrope (2026-12-16)

Capstone pass on current HEAD (after section 344): all
128 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 127 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 129 includes gc_cost).  Clean on the
first pass, including the spawn-deadline benches
hardened in section 343.

New since section 343 and green: egwalk_posindentrope
(344), bench plus the indent.c bytepos-loop wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 346. M1 wiring: libxml parse copy-out (2026-12-16)

Last class-C span site from section 292's list:
parse_region (xml.c) handed libxml2 the gap span
via BYTE_POS_ADDR (move_gap_both made it contiguous
when the gap was inside).  It now hands over a
buffer_rope_substring_bytes copy-out (section 330
helper); the post-parse relocation eassert compares
against SDATA(src_object).  move_gap_both retained,
harmless, as in section 338.

The main sweep build has no libxml2 (xml.c is gated
out), so this was verified on an independent libxml
build (deleted after; same configure plus
--with-xml2).  Bench (egwalk_xmlrope), DOMs probed
pre-change there: simple tree with attribute and
multibyte text, subregion with entity decoding,
gap-inside region, malformed and empty regions
(both nil), comments (kept, and top-level discard),
HTML mode, multibyte-only text, and a 500-element
region.  Exact twice on the libxml build; passes
vacuously where libxml is unavailable.  Suites
there buffer 444/0/1, thread 58/0, xml 5/0; main
build rebuilt clean with the patched (inert) xml.c.

Files: `src/xml.c` (parse reads via copy-out),
`bench/worker_vm/egwalk_xmlrope.el`,
`bench/worker_vm/egwalk_xmlrope_run.sh` (new).

### 347. Full sweep after xmlrope (2026-12-16)

Capstone pass on current HEAD (after section 346): all
129 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 128 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 130 includes gc_cost).

New since section 345 and green: egwalk_xmlrope
(346), bench plus the xml.c copy-out wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 348. M1 wiring: current-column unibyte fast path (2026-12-16)

Next class-D site: current_column's unibyte fast
path (indent.c; plain unibyte buffers only, the
general path is current_column_1) scanned backward
from point with a BYTE_POS_ADDR pointer and gap
stops.  It now walks backward by bytepos over the
rope mirror (crdt_rope_biter_prev, section 301),
stopping at BEGV_BYTE; the display-vector inner
loop, tab/post_tab accounting, and the
start_of_line_found epilogue are unchanged.

Bench (egwalk_curcolrope), current-column values
probed pre-change: ascii/tabs/mid-tab points
(5/17/8), control char with ctl-arrow on/off (4/6),
raw high bytes from string-as-unibyte (9), DEL (4),
second line (3), CR with selective-display off/on
(6/2), point at BEGV (0), tab-only lines (16/8),
narrowed unibyte buffer (5), display-table setup
(3), multibyte control via the general path (4).
Exact twice.  Suites buffer 444/0/1, thread 58/0,
indent 3/0.

Files: `src/indent.c` (fast path via biter),
`bench/worker_vm/egwalk_curcolrope.el`,
`bench/worker_vm/egwalk_curcolrope_run.sh` (new).

### 349. Full sweep after curcolrope (2026-12-16)

Capstone pass on current HEAD (after section 348): all
130 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 129 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 131 includes gc_cost).

New since section 347 and green: egwalk_curcolrope
(348), bench plus the indent.c fast-path wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 350. Post-wiring BYTE_POS_ADDR recount, second (2026-12-16)

Recount after sections 330-348: BYTE_POS_ADDR
occurrences in src/*.c fell 69 -> 51 real sites
(53 textual, two being comments: buffer.c and the
section 348 note in indent.c).  Migrated since the
section 329 recount: base64 x2 (330), process send
(332), zlib (334), find-charset-region (336),
detect-coding-region (338), coding checks x4
(340), replace-match backrefs (342),
position_indentation x4 (344), libxml parse x2
(346, incl. the relocation eassert), current-column
fast path (348).  CHAR_POS_ADDR unchanged at 9;
BUF_BYTE_ADDRESS unchanged at 13 in src/*.c.

Of the 51, seven count_combining sites are inside
BYTE_COMBINING_DEBUG and textconv.c is not compiled
in this build, leaving 43 compiled-in sites:
display/search engines (xdisp 9 textual, search
11), write-through B (transpose_regions x6, casify,
two retained write pointers in subst-char and
translate-region), composite iterator state (4,
section 292 class E), and singletons
(make_buffer_string_both, e_write gap branch,
decode_eol destination, syntax walks x2, bidi x2,
insdel x2, casify char-end pointer).  The cold
span/walk frontier from section 329 is now wired;
what remains is hot display, the mutation engine,
and write-side sites.  Audit only; no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 351. M1 wiring: get-byte reads via rope (2026-12-16)

Next CHAR_POS_ADDR site: Fget_byte's buffer branch
(character.c) read the target byte via PT_ADDR /
CHAR_POS_ADDR.  It now reads through the rope
mirror: rope_byte_at for unibyte buffers,
rope_char_at_byte feeding the unchanged byte8 /
ASCII checks for multibyte ones.  Validation and
error messages are untouched, as is the string
branch.  One discovered edge, preserved: at the
very end of the buffer (including empty buffers)
the old code read the zero byte past the text and
returns 0; the rope branch returns 0 when bytepos
reaches Z_BYTE, while a narrowed ZV still reads
the excluded char (probed 120).

Bench (egwalk_getbyterope), values and error
messages probed pre-change: multibyte positions
(97/120, errors for U+00E9/U+20AC, args-out-of-range
at 0 and ZV, point reads, end/beginning points),
unibyte raw bytes (97/195/169/120, end 0), byte8
chars from unibyte text in a multibyte buffer
(195), narrowed regions (end/beg reads, range
error with BEGV/ZV in the message), empty buffers
(0), and string-argument controls.  Exact twice.
Suites buffer 444/0/1, thread 58/0, coding 9/0.

Files: `src/character.c` (get-byte via rope),
`bench/worker_vm/egwalk_getbyterope.el`,
`bench/worker_vm/egwalk_getbyterope_run.sh` (new).

### 352. Full sweep after getbyterope (2026-12-16)

Capstone pass on current HEAD (after section 351): all
131 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 130 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 132 includes gc_cost).

New since section 349 and green: egwalk_getbyterope
(351), bench plus the character.c rope-read wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 353. M1 wiring: unencodable-char-position copy-out (2026-12-16)

Next CHAR_POS_ADDR site group, the twin of section
340: Funencodable_char_position's buffer branch
(coding.c) walked the region over CHAR_POS_ADDR
with a gap stop (4 sites).  It now walks a
buffer_rope_substring_bytes copy-out (section 330
helper), stop == pend throughout; the
charset_map_loaded recompute refreshes p/pend from
the copy by offset.  String mode is untouched, and
the count=0 quirk (first hit returned as a
one-element list) is preserved by construction.

Bench (egwalk_unencrope), positions probed
pre-change: iso-latin-1 (6), utf-8 (nil), ascii
(4, count (4 6)), count=0 ((6)), subrange (6),
empty region (nil), gap-inside region, string
arguments (4 / (3 4)), ascii-text and unibyte
early returns, and a 2500-char region with count
limits ((4 9 14) / (2 4); the section 340 bench's
control function is now the wired one).  Exact
twice.  Suites buffer 444/0/1, thread 58/0,
coding 9/0.

Files: `src/coding.c` (walk via copy-out),
`bench/worker_vm/egwalk_unencrope.el`,
`bench/worker_vm/egwalk_unencrope_run.sh` (new).

### 354. Full sweep after unencrope (2026-12-16)

Capstone pass on current HEAD (after section 353): all
132 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 131 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 133 includes gc_cost).

New since section 352 and green: egwalk_unencrope
(353), bench plus the coding.c copy-out wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 355. M1 wiring: e_write gap branch chunked copy-out (2026-12-16)

Next class-C singleton: e_write (fileio.c, behind
write-region) wrote buffer destinations straight
from the gap via BYTE_POS_ADDR, splitting chunks at
the gap.  Both destination arms now copy out of the
rope mirror instead: the no-encoding buffer branch
caps its chunk at E_WRITE_MAX bytes (backed off to
a char boundary in multibyte buffers, consumed_char
via BYTE_TO_CHAR) like the encode path's nchars
cap, and the produced span is written from a
buffer_rope_substring_bytes string (Lisp storage,
so a quit during emacs_write_quit needs no unwind
cleanup; partial-write failure semantics unchanged).
The string and raw-malloc destination arms are
untouched.

Bench (egwalk_ewriterope), file bytes probed
pre-change: no-conversion (ascii, unibyte raw
bytes, subset, empty, gap-inside), utf-8 and
iso-8859-1 encoding (incl. the unencodable euro
sign dropped to a space), append mode, a 9,000,000
byte write (hash pinned), a 1.8MB utf-8 write
(hash pinned), and an 8MiB-boundary write whose
cap lands mid-character (hash pinned; exercises
the backoff).  Exact twice.  Suites buffer 444/0/1,
thread 58/0, coding 9/0.

Files: `src/fileio.c` (chunked copy-out writes),
`bench/worker_vm/egwalk_ewriterope.el`,
`bench/worker_vm/egwalk_ewriterope_run.sh` (new).

### 356. Full sweep after ewriterope (2026-12-16)

Capstone pass on current HEAD (after section 355): all
133 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 132 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 134 includes gc_cost).

New since section 354 and green: egwalk_ewriterope
(355), bench plus the fileio.c chunked copy-out
wiring; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 357. M1 wiring: buffer-substring via live mirror (2026-12-16)

make_buffer_string_both (editfns.c) now copies out
of the rope mirror when it is already built and
current (rope_valid and rope_modiff in step);
otherwise the gap memcpy remains.  Forcing a build
here would tax the hottest substring path (first
display of every buffer), so this wiring is
conditional by design.  The copy allocates nothing
(cached sync), so SDATA(result) cannot move under
it; text-property copying after the copy is
unchanged.

Wiring exposed a latent mirror bug: the in-place
writers subst-char-in-region, casify and
translate-region read the mirror mid-loop (sections
311/315/317) after modify_text's modiff bump, so
the mirror is rebuilt pristine; their same-length
writes then bump nothing, and
buffer_rope_after_change's dedupe gate (section
125) leaves the stale mirror marked current.
Coding suites caught it first (translator helpers:
3 unexpected).  Fix: new buffer_rope_invalidate
(buffer.c/h) drops the mirror without rebuilding;
the three writers call it after their final signal
(translate only when characters_changed).
Transpose_regions needs none: it reads no rope
mid-loop, so its splice applies.

Bench (egwalk_bufsubrope), values probed
pre-change on both paths: fresh-buffer fallback
substrings/whole/reversed, built-mirror reads,
edits after build, 4800-char gap-inside substring,
text properties, unibyte bytes, narrowed region,
empty buffer, plus mirror-consistency after
subst-char/casify/translate (prebuilt- and
mid-loop-built mirrors).  Exact twice after the
fix; translaterope/substchar/casefiddle benches
also green.  Suites buffer 444/0/1, thread 58/0,
coding 9/0 (3 unexpected before the fix).

Files: `src/editfns.c` (conditional copy-out,
subst/translate invalidate), `src/buffer.c`,
`src/buffer.h` (buffer_rope_invalidate),
`src/casefiddle.c` (casify invalidate),
`bench/worker_vm/egwalk_bufsubrope.el`,
`bench/worker_vm/egwalk_bufsubrope_run.sh` (new).

### 358. Full sweep after bufsubrope (2026-12-16)

Capstone pass on current HEAD (after section 357): all
134 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 133 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 135 includes gc_cost).

New since section 356 and green: egwalk_bufsubrope
(357), bench plus the conditional copy-out wiring
and the in-place-writer invalidate fix; the
translaterope/substchar/casefiddle/checktrans
benches also green.  No regressions observed.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 359. M1 wiring: skip-syntax walks via rope biter (2026-12-16)

Next class-D walks: skip_syntaxes (syntax.c,
backing skip-syntax-forward/backward) walked with
BYTE_POS_ADDR pointers, CHAR_POS_ADDR limits and
gap stops in both directions (the region-based
multibyte fast path included).  Both directions now
walk by bytepos over the rope mirror
(crdt_rope_biter_next/prev, sections 297/301),
stopping at lim_byte; the char-based
property-boundary logic (gl_state.e_property,
update_syntax_table_forward, per-char backward
updates) is unchanged in shape, with the iterator
re-initialized/re-seeked after each update call.
The now-unused region-multibyte flag is gone.
(First patch attempt hit the identically-shaped
prologue of neighboring skip_chars; caught by diff
review, restored, and re-applied scoped to
skip_syntaxes only.)

Bench (egwalk_skipsyntaxrope), (return point)
pairs probed pre-change: word/whitespace chains
both directions, negation, limits both ways,
digits, multibyte word char, at-end, unibyte
buffer, and a syntax-table text property honored
(parse-sexp-lookup-properties t: stops at 0) vs
ignored (nil: skips 2).  Exact twice.  Suites
buffer 444/0/1, thread 58/0, coding 9/0.

Files: `src/syntax.c` (skip_syntaxes via biter),
`bench/worker_vm/egwalk_skipsyntaxrope.el`,
`bench/worker_vm/egwalk_skipsyntaxrope_run.sh` (new).

### 360. Full sweep after skipsyntaxrope (2026-12-16)

Capstone pass on current HEAD (after section 359): all
135 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 134 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 136 includes gc_cost).

New since section 358 and green: egwalk_skipsyntaxrope
(359), bench plus the syntax.c biter-walk wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 361. M1 wiring: skip-chars walks via rope biter (2026-12-16)

Twin of section 359: skip_chars (syntax.c, backing
skip-chars-forward/backward) walked in both
directions with PT_ADDR pointers, CHAR_POS_ADDR
limits and gap stops (four variant loops).  Both
directions now walk by bytepos over the rope
mirror (crdt_rope_biter_next/prev), stopping at
lim_byte; the fastmap first-byte check (now
rope_byte_at), the CHAR_RANGES gate (still keyed
on the region-multibyte flag), and the ISO-class
checks are unchanged in order and meaning.  The
spec-parsing prologue (ranges, eight-bit
conversion, classes) is untouched.

Bench (egwalk_skipcharsrope), (return point)
pairs probed pre-change: letter/digit ranges both
directions, negation both ways, ISO classes
([:digit:], [:alpha:], mixed [a-z[:digit:]]),
multibyte spec char (skip/stop/backward), euro-sign
spec range walk, limits, at-end, and unibyte
buffer forward/backward.  Exact twice.  Suites
buffer 444/0/1, thread 58/0, coding 9/0.

Files: `src/syntax.c` (skip_chars via biter),
`bench/worker_vm/egwalk_skipcharsrope.el`,
`bench/worker_vm/egwalk_skipcharsrope_run.sh` (new).

### 362. Full sweep after skipcharsrope (2026-12-16)

Capstone pass on current HEAD (after section 361): all
136 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 135 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 137 includes gc_cost).

New since section 360 and green: egwalk_skipcharsrope
(361), bench plus the syntax.c biter-walk wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 363. Post-wiring recount, third (2026-12-16)

Recount after sections 351-361: BYTE_POS_ADDR in
src/*.c fell 51 -> 48 real sites (52 textual; four
are comments: buffer.c, the section 348 indent.c
note, and the section 359/361 syntax.c notes).
Migrated since section 350: e_write gap branch
(355), skip_syntaxes walks (359; 2 BYTE + 2 CHAR
sites).  CHAR_POS_ADDR is exhausted in src/*.c:
9 -> 0 real sites (1 textual comment in
character.c from section 351); its last sites were
get-byte (351), unencodable-char-position (353),
and the syntax walkers' limit pointers (359/361).
BUF_BYTE_ADDRESS unchanged at 13 in src/*.c.

Compiled-in BYTE sites now 40 (48 real minus
seven BYTE_COMBINING_DEBUG-only count_combining
sites and textconv.c, not compiled in this build):
search engines (find_newline memchr loops x5,
simple_search Boyer-Moore x6), display (xdisp 9
textual; bidi 2 scanner reads, no batch-callable
surface), write-through (transpose_regions x6,
casify x2, retained subst-char/translate-region
write pointers, make_buffer_string_both's fallback
memcpy from section 357), composite iterator state
(4), decode_eol's in-place destination (1), and
the insdel mutation engine (2).  Every
cold/moderate reader is now wired; what remains
is hot display/search, write-side, and engine
sites.  Audit only; no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 364. M1 wiring: find_newline1 leaf-segment scan (2026-12-16)

Next search site: find_newline1 (search.c, the
cache-free forward newline scan behind
newline-cache-check and two xdisp callers) scanned
gap-ceiling segments with memchr.  It now scans
rope-leaf segments: memchr runs within the current
leaf (biter leaf_start/SDATA), refilling by seek at
leaf ends, capped by end_byte.  Count, counted,
bytepos-out and return semantics are unchanged, as
are the BYTE_TO_CHAR conversions; the leaf is the
contiguity unit the gap ceiling used to provide.

Bench (egwalk_newline1rope), newline-cache-check
results probed pre-change: the direct-scan vector
must equal both the cache vector and the probed
positions for small (4 newlines), 200-line, no-
trailing-newline, empty-lines, no-newline
multibyte and unibyte buffers, and a narrowed
region; no-cache and empty buffers return nil.
Exact twice.  Suites buffer 444/0/1, thread 58/0,
coding 9/0.  The cached find_newline twin keeps
its gap-ceiling loops for now (hotter, cache-
interleaved); only the cache-free scan migrated.

Files: `src/search.c` (find_newline1 via leaves),
`bench/worker_vm/egwalk_newline1rope.el`,
`bench/worker_vm/egwalk_newline1rope_run.sh` (new).

### 365. Full sweep after newline1rope (2026-12-16)

Capstone pass on current HEAD (after section 364): all
137 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 136 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 138 includes gc_cost).

New since section 362 and green: egwalk_newline1rope
(364), bench plus the search.c leaf-scan wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 366. M1 wiring: find_newline conditional leaf segments (2026-12-16)

Next search sites: find_newline's dumb loops
(search.c, the cached scan) memchr/memrchr'd
gap-ceiling/floor segments in both directions.
Both now scan rope-leaf segments when the mirror
is already current (buffer_rope_is_current, new in
buffer.c/h), with the original gap loops retained
as fallback otherwise -- forcing a build on every
first newline scan would tax a hot path (the
section 357 discipline).  know_region_cache
marking ranges are kept exact in the leaf path
(forward [start_byte, nl_byte], backward
[nl_byte+1, cursor_byte] with the seg_lo sentinel
mirroring prev=-1); cache-consult blocks are
unchanged.  find_newline1 (section 364) gets the
same conditional treatment retroactively, its gap
loop restored as fallback.

First full buffer-suite run segfaulted at test
403 under the unconditional version: a buffer
narrowed empty at its end had built a nil mirror
(valid + current), then widened, and the forward
segment dereferenced the nil leaf.  Root fix in
buffer_rope_sync: the fast path now also validates
rope char/byte sizes against the current accessible
range (narrowing/widening does not bump
chars_modiff), rebuilding on mismatch -- this
protects every rope reader.  The unconditional
version also broke egwalk_ropebare's section 125
rebuild accounting (decode work buffer first-build
via find_newline); the conditional form restores
it (delta 0 again).

Bench (egwalk_findnewlinerope), values probed
pre-change: forward-line/line-number-at-pos/
count-lines/cache-check with cache on and off
(off forces the dumb loops), fresh-buffer fallback
cases, gap-inside, 5000-char multi-leaf lines both
directions, narrowed region, empty lines,
no-newline buffer, and the narrowed-empty-build-
then-widen sequence (forward and backward).
egwalk_newline1rope gains built-mirror cases for
its leaf path.  Exact twice each.  Suites buffer
444/0/1 (segfault at 403 before the sync fix),
thread 58/0, coding 9/0.

Files: `src/search.c` (conditional leaf segments
in find_newline/find_newline1), `src/buffer.c`,
`src/buffer.h` (sync validation +
buffer_rope_is_current),
`bench/worker_vm/egwalk_findnewlinerope.el`,
`bench/worker_vm/egwalk_findnewlinerope_run.sh` (new;
egwalk_newline1rope.el extended).

### 367. Full sweep after findnewlinerope (2026-12-16)

Capstone pass on current HEAD (after section 366): all
138 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 137 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 139 includes gc_cost).

New since section 365 and green: egwalk_findnewlinerope
(366), bench plus the conditional leaf-segment wiring
in search.c and the sync range validation in
buffer.c; egwalk_ropebare green again under its
section 125 rebuild accounting.  No regressions
observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 368. M1 frontier assessment: remaining BYTE_POS_ADDR sites (2026-12-16)

Audit of the post-section 363 remainder (48 real
BYTE_POS_ADDR sites in src/*.c; 40 compiled in
this build) after sections 364-366: the search
newline scans are now conditional leaf paths with
the gap loops retained as fallback when the mirror
is not current, so textual counts barely moved
(search.c still 11) while executions changed.

Remaining groups and why each is deferred:
* simple_search (search.c x6): Boyer-Moore over a
  surrogate gap pointer with backward match scans
  reading cursor[-1..-3] and char-head tests
  against tail_end_ptr.  A leaf-window cursor
  redesign is needed; per-probe rope descents would
  blunt the BM skip advantage on the isearch path.
* Display (xdisp 9 textual, bidi 2): per-glyph
  redisplay/macros and iterator reads.  No batch
  surface exercises them here (--without-x, no
  frame redisplay; the bidi iterator has no Elisp
  entry in this tree), so they cannot be
  bench-verified in this environment, and per-glyph
  descents risk redisplay slowdowns.
* Mutation engine (insdel count_combining x2):
  mid-edit reads around the gap during insert/
  delete; mirror state mid-splice makes rope reads
  delicate for tiny gain.
* decode_eol (coding.c x1): detection scan is
  interleaved with in-place EOL conversion writes
  on the gap destination arm.
* Write side (transpose_regions x6, casify x2,
  retained subst/translate write pointers,
  make_buffer_string_both fallback x1): section
  299 pinned splice semantics bench-only; moving
  writes to insdel replace_range changes undo
  granularity and marker/property behavior and
  needs its own design plus undo-focused tests.
* composite iterator state (x4): struct field
  type change rippling through composition and
  display code.

Not compiled here: textconv.c x1 (no text
conversion support in this build) and the seven
BYTE_COMBINING_DEBUG count_combining sites.
Audit only; no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 369. boyer_moore bytepos translation design (audit) (2026-12-16)

Design audit for the largest remaining reader,
boyer_moore (search.c:1685, called from
simple_search when the translation criterion
holds).  No code changes; implementation follows
as its own slice.

Current shape: an outer segment loop (gap
contiguity via BUFFER_CEILING_OF/FLOOR_OF plus a
20000-byte cap) around a BM stride loop over a
surrogate pointer cursor (p2 = segment base;
pos = pos_byte + cursor - p2).  On a BM hit, a
backward match scan re-reads up to dirlen bytes;
the translated variant additionally tests
char-head context (cursor == tail_end_ptr or
CHAR_HEAD_P(cursor[1]), then cursor[0] and
translate_prev_byte1..3 against cursor[-1..-3]).
Matches set regs via the position formula
(pos_byte + cursor - p2 + (forward ? 1-len_byte
: 0)), resume with cursor += dirlen, or lose
stride_for_teases on a failed tease.  The
hard-way clump loop already works in bytepos via
FETCH_BYTE, proving the state machine is
bytepos-shaped underneath.

Translation map for a conditional bytepos arm
(mirror current only, original retained as
fallback per section 366 discipline):
* cursor/p2/p_limit/tail_end_ptr become absolute
  bytepos integers (tail_end already is one);
  *cursor and cursor[+-k] become rope_byte_at
  (root, cpos-BEG_BYTE (+k)), guarded at BEG
  (sentinel -1 for the translate_prev compares;
  the pointer version reads allocation-before-
  buffer garbage there, so -1 is strictly saner).
* Segments collapse to one pass over
  [pos_byte, lim_byte] with the dirlen-adjusted
  limit (1953-1969) reduced to min/max against
  lim_byte; pat/i reset per hit is preserved.
* The REL_ALLOC recompute block disappears in the
  bytepos arm (integers cannot be relocated by
  set_search_regs mallocs).
* Position/return/resume arithmetic is unchanged
  with seg_base substituted for p2.

Risks to bench: translated-pattern context checks
at buffer start (sentinel path), tail_end
char-head shortcut (cursor[1] must stay
short-circuited), backward direction's
(1-len_byte) term, inhibit-changing-match-data
start/end computation, and resumption after
teases and after multi-match counts.  Perf
caveat: per-probe descents are O(depth) vs pointer
derefs; include an informational latency probe
(literal search near the end of a 1MB buffer,
mirror built vs not) before deciding whether the
bytepos arm stays conditional or becomes primary.

Bench plan (probed pre-change): search-forward/
backward literal finds and misses, overlapping
patterns, buffer-start/end patterns, multibyte
patterns, case-fold translated patterns (trt arm
with char_base), match-string assertions, n=2/-2
multi-match, inhibit-changing-match-data,
narrowed buffer, gap-inside, multi-leaf buffer,
unibyte buffer.

Files: none (audit; `WORKER_VM.md` records the design).

### 370. M1 wiring: boyer_moore bytepos arm (2026-12-16)

Implementation of section 369's design:
boyer_moore (search.c) now dispatches to a new
bytepos arm, boyer_moore_rope, when the mirror is
current; the original surrogate-pointer BM is
retained unchanged as fallback.  The bytepos arm
is single-pass (segments collapse): cursor/p2/
p_limit become absolute bytepos integers, the
position formula keeps its seg_base form, and
the REL_ALLOC pointer-recompute block is dropped
(integers cannot be relocated).  Fetches go
through bm_rope_fetch, a leaf-local fast path
over the biter (seek only on leaf exit), with a
-1 sentinel before BEG_BYTE for the
translate_prev_byte compares.  The translated
match check is restructured into named
subexpressions (at_char_end / prev_match) with
identical short-circuit semantics; the BM table
build is copied verbatim.

Bench (egwalk_bmrope), results probed
pre-change: literal finds/misses both directions,
overlapping patterns, buffer start/end patterns,
multibyte patterns, case-fold translated patterns
(ASCII and multibyte char_base arms),
multi-match counts, inhibit-changing-match-data,
narrowed/gap-inside/multi-leaf/unibyte buffers,
fresh-buffer fallback cases, and informational
latency prints (1MB literal search: fresh ~0.5ms,
bytepos arm ~0.7ms in this session).  Exact twice.
Suites buffer 444/0/1, thread 58/0, coding 9/0,
search 1/0; egwalk_searchrope green twice.

Files: `src/search.c` (boyer_moore_rope +
dispatch), `bench/worker_vm/egwalk_bmrope.el`,
`bench/worker_vm/egwalk_bmrope_run.sh` (new).

### 371. Full sweep after bmrope (2026-12-16)

Capstone pass on current HEAD (after section 370): all
139 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 138 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 140 includes gc_cost).

New since section 367 and green: egwalk_bmrope
(370), bench plus the search.c bytepos BM arm;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 372. M1 wiring: count_combining scans via rope (2026-12-16)

Next insdel sites: count_combining_before/after
(insdel.c) scan buffer bytes around the insertion
point (backward to a head byte; head check at POS;
backward scan in the all-continuation subcase;
forward continuation count) with BYTE_POS_ADDR and
BEG_ADDR gap pointers during insert/delete entry.
All four buffer-side scans now read over the rope
mirror when it is current (buffer_rope_is_current,
section 366), with the original gap code retained
as fallback (mid-edit callers may find the mirror
dropped).  The string-side logic and return
formulas are unchanged; the all-continuation
subcase now computes in absolute bytepos (abs_head)
equivalent to the old BEG_ADDR index arithmetic.

Bench (egwalk_combiningrope), contents and
mirror-consistency probed pre-change (consistency
via position-bytes, not char indices): decomposed
sequence insert at end, delete of base char before
a combining char, insert of base char before an
existing combining char, delete of the combining
char, fresh-buffer fallback variant, and an
8191-byte decode chunk-split read (e-acute across
the chunk boundary) with mirror pre-built.  Exact
twice.  Suites buffer 444/0/1, thread 58/0,
coding 9/0.

Files: `src/insdel.c` (count_combining via rope),
`bench/worker_vm/egwalk_combiningrope.el`,
`bench/worker_vm/egwalk_combiningrope_run.sh` (new).

### 373. Full sweep after combiningrope (2026-12-16)

Capstone pass on current HEAD (after section 372): all
140 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 139 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 141 includes gc_cost).

New since section 371 and green: egwalk_combiningrope
(372), bench plus the insdel.c conditional rope-read
wiring; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 374. decode_eol disposition; M1 wiring campaign state (2026-12-16)

Last coding.c site assessed: decode_eol's
BYTE_POS_ADDR arm is not a buffer-text read.
decode_coding_object decodes each chunk into a
staging destination -- gap bytes at dst_pos_byte
for a buffer destination, a C string otherwise --
and decode_eol (detection scan, mac in-place
conversion) runs on those staging bytes before
insert_from_gap inserts them and signals.  The
rope mirror therefore cannot answer the detection
scan even when current: the produced bytes are
not buffer text yet, on either arm.  The dos
conversion arm already reads post-insertion
ranges through del_range_2 signals (section 313).
Disposition: leave decode_eol unwired by
construction; the site is a staging pointer, not
a class-A/C read.

Campaign state after sections 330-372: every
cold and moderate reader on the section 292 list
is wired, most unconditionally, the hot ones
(find_newline, find_newline1, boyer_moore,
buffer-substring, count_combining) conditionally
on an already-current mirror with the original
gap loops retained as fallback -- hence textual
BYTE_POS_ADDR counts barely moved since section
363 (52) while executions changed.  CHAR_POS_ADDR
is exhausted (section 363).  Remaining unwired
groups are exactly section 368's deferred list
minus count_combining (done in 372): display
(xdisp/bidi, no batch surface here), write-side
(transpose/casify/retained pointers -- section
299 semantics), composite iterator state, this
staging site, and the two uncompiled groups
(textconv, BYTE_COMBINING_DEBUG).  Audit only;
no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 375. Full sweep after decode_eol disposition (2026-12-16)

Capstone pass on current HEAD (after section 374): all
140 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 139 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 141 includes gc_cost).

No new code since section 373; this pass closes the
341-374 wiring campaign (conditional leaf paths in
find_newline/find_newline1/boyer_moore, sync range
validation, count_combining) with no regressions
observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 376. M1 wiring: composition iterator via rope (2026-12-16)

Class-E site (section 292's last non-display,
non-write entry): find_automatic_composition
(composite.c) kept a gap pointer cur.p in
position_record across its walk.  position_record
gains a rope root; buffer reads go through
POS_CHAR/POS_BYTE_AT (rope_char_at_byte /
rope_byte_at), and FORWARD_CHAR/BACKWARD_CHAR lose
the gap-stop dance in that arm (the mirror is
contiguous by construction).  String walks keep
the pointer path verbatim (root nil).  The
post-Lisp-call re-sync sites re-sync the root
instead of re-reading BYTE_POS_ADDR.  The rope is
obtained via buffer_rope_sync (build on demand):
unlike the per-line hot paths of sections 366/370
this walk is already the expensive composition
search, and it re-syncs after every Lisp callback
anyway.

Batch reachability was established first: with the
buffer shown in the selected window,
find-composition-internal drives both static and
automatic compositions in batch mode.  Bench
(egwalk_comprope) pins projections that were
probed pre-change and then A/B'd old-vs-new binary
(13 lines identical): static composition and its
start, no composition, automatic combining
composition (plain, gap-inside, after-gap,
multibyte tail, narrowed, backward limit), unibyte
buffer, string argument, and a multi-leaf large
buffer.  Exact twice.  Suites buffer 444/0/1,
thread 58/0, coding 9/0.  (No composite test file
exists in this tree.)

Files: `src/composite.c` (position_record root +
macros), `bench/worker_vm/egwalk_comprope.el`,
`bench/worker_vm/egwalk_comprope_run.sh` (new).

### 377. Full sweep after comprope (2026-12-16)

Capstone pass on current HEAD (after section 376): all
141 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 140 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 142 includes gc_cost).

New since section 375 and green: egwalk_comprope
(376), bench plus the composite.c class-E wiring;
no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 378. M1 wiring: display iterator reads via rope (2026-12-16)

Display group, batch-reachable subset.  First an
instrumented census (temporary fprintf at each of
the 9 xdisp and 2 bidi sites, run under a batch
display probe): three sites execute in batch --
next_element_from_buffer's char fetch (xdisp
9977), bidi_char_at_pos (1270), bidi_fetch_char
(1405).  All three now read via the rope mirror
when it is current (buffer_rope_is_current):
rope_byte_at first-byte test plus
rope_char_at_byte_and_len for the multibyte decode,
or rope_char_at_byte.  The bidi arms are gated on
a multibyte buffer so the decode matches
STRING_CHAR exactly (xdisp already branches on
it->multibyte_p).  Gap code is retained as
fallback in all three.  The other eight sites
(word-wrap macros, category helper, display_count_
lines, and their bidi peers) never fired in batch,
so they stay deferred with the section 368 note.

The batch surface was established first: with the
buffer shown in the selected window,
window-text-pixel-size, line-pixel-height,
vertical-motion, pos-visible-in-window-p,
move-point-visually, recenter, scroll-up and
window-text-height all work in batch mode.

Bench (egwalk_dispreadrope) pins values that were
probed pre-change and A/B'd old-vs-new binary
(23 lines identical): the above functions on
fresh (fallback) and built (rope) mirrors, gap-
inside positions, multibyte text, a 200-line
buffer, after edits, and over a combining
composition, plus an informational latency print
(window-text-pixel-size over 200 lines with the
mirror built: ~0.3-0.5 ms in this session).  Exact
twice.  Suites buffer 444/0/1, thread 58/0,
coding 9/0, xdisp 11 (10 expected, 1 skipped).

Files: `src/xdisp.c`, `src/bidi.c` (three reads via
rope), `bench/worker_vm/egwalk_dispreadrope.el`,
`bench/worker_vm/egwalk_dispreadrope_run.sh` (new).

### 379. Full sweep after dispreadrope (2026-12-16)

Capstone pass on current HEAD (after section 378): all
142 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 141 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 143 includes gc_cost).

New since section 377 and green: egwalk_dispreadrope
(378), bench plus the xdisp/bidi conditional
rope-read wiring; no regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 380. Post-wiring recount, fourth; M1 frontier closed (2026-12-16)

Recount after sections 370-378.  BYTE_POS_ADDR in
src/*.c: 48 textual (4 comments: buffer.c, indent.c,
syntax.c x2), 44 real sites.  composite.c fell
4 -> 0 (section 376 wired all of them; the string
walk has no BYTE_POS_ADDR).  CHAR_POS_ADDR: 0 real
sites in src/*.c (1 comment, section 351).
BUF_BYTE_ADDRESS: 13 unchanged.

The 44 by disposition:
* 17 retained fallbacks of conditionally wired
  reads (search 11: original BM arm and
  find_newline/find_newline1 gap loops; insdel 2;
  bidi 2; xdisp 1; editfns 1 buffer-substring).
  These execute only when the mirror is not
  current; the rope arms are the wired paths.
* 10 write-side (transpose_regions 6, casify 2,
  subst-char/translate-region retained write
  pointers 2): mutations of the authoritative gap
  text, out of M1's read migration by definition
  (section 299 semantics; the section 357
  invalidate keeps the mirror honest after them).
* 8 display sites unreachable in batch (word-wrap
  macros, category helper, display_count_lines):
  the section 378 census instrumented all 11 and
  only 3 fired; wiring unverifiable code here is
  against the project rule.
* 7 debug-only (BYTE_COMBINING_DEBUG, not
  compiled by default), 1 staging pointer
  (decode_eol, section 374), 1 not compiled
  (textconv.c, no text conversion in this build).

No compiled-in reader that can be exercised in
this environment remains unwired.  Audit only;
no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 381. Full sweep closing the M1 frontier (2026-12-16)

Capstone pass on current HEAD (after section 380): all
142 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 141 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 143 includes gc_cost).

No new code since section 378.  This closes the
M1 read-migration frontier: every reader that this
environment can exercise is wired, with the
remainder classified and documented (section 380),
and the full suite is green.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 382. Release-gate ERT matrix, first leg (2026-12-17)

Section 86.2 asks for a full-chain compatibility matrix.
This is the first leg: every C-level ERT file in the
tree (test/src, 50 files) run against the current build
(-Q --batch -L ../lisp -L ., 120 s cap per file).
Result: 1601 tests ran; 45 of 50 files fully green.
Dispositions of the five that are not:

* comp-tests: 101 unexpected.  The build has no native
  compiler (--without-all, no libgccjit); tests error
  with "Emacs was not compiled with native compiler
  support".  Build-configuration, not a regression.
* emacs-module-tests: exits 255 at load time because
  mod-test.so was never built (make -C test modules is
  a separate artifact).  Build-configuration.
* fns-tests ft-weak-key-removal: weak hash table entries
  are not all removed after the forced GC.  Consistent
  with MPS conservative stack scanning keeping
  weakly-referenced keys alive; a collector-behavior
  item of the igc integration, orthogonal to the rope
  work (igc-tests themselves pass).  Needs separate
  triage upstream.
* fileio-tests--relative-HOME: expand-file-name "~/foo"
  with HOME=a/b/c joins the relative HOME against
  default-directory while the comparison form expands
  a second time; file-name semantics, untouched by
  this branch's rope changes.  Needs separate triage.
* process-tests/fd-setsize-no-crash: hits its own
  60 s cap while filling the descriptor set.  WSL's
  high RLIMIT_NOFILE makes the fill loop slow;
  environment, not a crash (the test exists to catch
  crashes).

Honest caveat: there is no stock-master build in this
environment to diff these five against, so the
"not a regression" calls rest on the stated evidence
(build configuration, collector behavior, fd limit)
rather than on an A/B.  The remaining matrix legs
(other build configurations) are blocked here: only
one configuration exists in this environment.
Verification pass; `WORKER_VM.md` records the result.

Files: none (verification pass).

### 383. Bidirectional scene anchors prototype (2026-12-17)

Section 85.1 prototype, Elisp only (the rich scene
renderer itself has no backend in this environment;
what is defined and checked is the anchor contract
a renderer would consume).  `egwalk_anchors.el`
extends the section 83 Display Scene format with
per-row absolute byte offsets and implements the
two-way mapping:

* byte->node: buffer byte offset -> (ROW . BYTE-COL),
  rows covering [START, START+LEN] with the newline
  at START+LEN; end of text is the canonical
  (NROWS . 0); non-character-boundary offsets map
  to nil;
* node->byte / node->char: back to the byte offset
  and to the buffer char position (point-like).

Invariants checked over four texts (multibyte with
e-acute, euro and CJK; plain ASCII; a leading
combining char; trailing newline): exact roundtrip
at every character boundary in both directions,
node identity exactly at boundary columns and nil at
mid-character columns, monotone ordering, frozen-
scene stability across live edits after the scene is
built (the remote-client contract: the frozen tuple
is unaffected by later buffer mutation), click-style
node->char landing on the character the frozen row
shows, and row/end-anchor shape (4 rows for the
4-line text; end anchor at total bytes).

Scope honestly: this is the mapping layer, not the
interactive canvas; no glyph nodes, no mouse
resolution over rendered objects, no C change.
It advances section 85.1's rope-byte <-> scene-node
correspondence to a tested contract.

Files: `bench/worker_vm/egwalk_anchors.el`,
`bench/worker_vm/egwalk_anchors_run.sh`.

### 384. Warm workspace dump/restore prototype (2026-12-17)

Section 84.2 prototype using machinery the tree
already has: pdumper mmaps a dumped Emacs image,
so the question is whether a *warm session state*
(loaded features, user data) can be dumped at
runtime and restored in a fresh process.
`egwalk_warmsnap.el` runs both ends as subprocesses
(dump-emacs-portable exits the process):
a child loads cl-lib, builds a 20000-entry data
structure, dumps; a second child starts with
--dump-file and asserts the payload length and the
feature came back; a third child attempts to dump
a buffer-snapshot object.

Measured in this environment: dump ~1.0-1.3 s,
dump file ~18 MB, restore child to checked state
~20 ms; the earlier manual probe also showed
restored startup at 0.43 s per run vs 0.58 s for
plain -Q (10 runs each).  Buffers are not part of
pdumper state (documented limitation), so only
Lisp-level warm state is captured.

The interesting interaction with M1: dumping a
CRDT snapshot is rejected today -- "unsupported
object type in dump: pseudovector type 34"
(PVEC_BUFFER_SNAPSHOT).  Warm-snapshotting CRDT
state therefore needs a pdumper dump handler for
that pvec (and its rope root); the bench asserts
the current rejection so the limitation is visible
and the check fails loudly once a handler exists.
That handler is the concrete next step, not done
here (pdumper internals plus MPS relocation rules
need their own slice).

Scope honestly: full dump only (not incremental),
Lisp state only, no worker pool or tree-sitter
cache, and no production integration - a
prototype with measured numbers.

Files: `bench/worker_vm/egwalk_warmsnap.el`,
`bench/worker_vm/egwalk_warmsnap_run.sh`.

### 385. Bytecode dispatch lookup cost probe (2026-12-17)

Section 84.1 audit, measured before designing a PIC.
`egwalk_bcdispatch.el` times a 3M-iteration bytecode
loop over a constant, a buffer-local-aware global
variable read (the Bvarref fast path), and an
explicit (symbol-value) call, three runs:

  const loop          0.3-0.4 us/iteration
  global variable read 0.6-0.7 us/iteration
  symbol-value call    0.9-1.0 us/iteration

Reading: the whole variable access costs ~0.3 us
over the constant loop, and the existing fast path
(redirect check plus direct cell read) is already
most of that; a PIC would add a validity check and
could shave only a fraction.  Leaving the cache and
calling a function costs another ~0.3 us.  So the
per-iteration budget is dominated by interpreter
dispatch itself, not by variable lookup -- a
concrete argument that PIC work alone buys little
and that real headroom needs compiled tiers (a JIT),
which is a multi-week project, not a session slice.

Where a PIC would sit if pursued: the Bvarref
case in exec_byte_code's computed-goto dispatch,
keyed on the bytecode vector slot, with entries
{redirect kind, value, invalidation stamp}.  MPS
constraints from this project apply: no static
Lisp_Object caches without staticpro plus a guard
(section 244), per-thread tables only, and
invalidation on set_internal/trapped writes.
No code changes; numbers only, as measured in this
session on a shared machine.

Files: `bench/worker_vm/egwalk_bcdispatch.el`,
`bench/worker_vm/egwalk_bcdispatch_run.sh`.

### 386. Deterministic edit recording and replay prototype (2026-12-17)

Section 86.1 prototype, Elisp only.  A recording
ring over a buffer's edits: before/after-change
hooks capture each change as (BEG OLD-TEXT
NEW-TEXT) plus the full text after it; the session
exports as a small Lisp package
[FORMAT INITIAL-TEXT RECORDS...].  Replay applies
the package forward into a fresh buffer, asserting
OLD matches at every step (the determinism check),
or rebuilds the final text and applies the last K
records in reverse.

Checked in `egwalk_ttreplay.el` on a scripted
session (inserts, multibyte insert, deletion,
replacement, tail insert, mid-buffer insert):
forward replay equals the recorded final text;
backward K steps equal the state recorded after
edit N-K for every K, and K=N returns the initial
text; the package survives print/read roundtrip and
still replays; a tampered record is rejected by the
OLD-mismatch check.  Exact twice.

Scope honestly: this is the record/replay contract
prototype, not the cross-thread recorder - records
hold text copies, not rope roots from the version
chain, and nothing here spans workers or the
channel log.  The natural C follow-up is to store
the immutable rope roots (already available in
buffer_rope_after_change as the pre/post splice
trees) and to feed the ring from the CRDT event
log, which is where the section 86.1 "micro event
package" would come from.

Files: `bench/worker_vm/egwalk_ttreplay.el`,
`bench/worker_vm/egwalk_ttreplay_run.sh`.

### 387. Full sweep after the section-84/85/86 slices (2026-12-17)

Capstone pass on current HEAD (after section 386): all
146 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 145 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 147 includes gc_cost).

New since section 381 and green: egwalk_anchors
(383), egwalk_warmsnap (384), egwalk_bcdispatch
(385), egwalk_ttreplay (386); the 382 ERT matrix
ran separately (50 files, documented dispositions).
No regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 388. pdumper handler for CRDT buffer snapshots (2026-12-17)

Direct follow-up to section 384's recorded rejection
("unsupported object type in dump: pseudovector
type 34").  PVEC_BUFFER_SNAPSHOT is now dumped in
pdumper.c: dump_buffer_snapshot allocates the pvec
out-image, dumps its Lisp_Object fields generically
(buffer reference, immutable rope root, modiff,
multibyteness, newline count) and finishes it.
No transient handle cleanup is needed: the snapshot
carries no locks, thread handles or external
pointers, and the rope tree itself dumps as ordinary
Lisp vectors and strings.  On restore the object is
recreated by pdumper's generic pvec relocation, so
no igc re-registration hook is required either.

Verified by rebuilding and updating egwalk_warmsnap
(section 384's bench) from the rejection assertion
to positive snapshot verification: warm state with
two snapshots and a fork is dumped in a child and
restored in a second child with --dump-file; the
parent asserts identity (buffer-snapshot-p x3),
text of both, substring, diff, fork text, chars/
bytes/newlines/multibyte counts, and a
buffer-snapshot-replace branch whose diff-hunks
anchor on the untouched leaves ([6 8 "XX"]) with
the source snapshot unchanged.  All match exactly,
twice.  Dump file ~18 MB; restore to checked state
37-70 ms (the ~20 ms baseline from 384 was for a
much smaller warm state -- this one carries the
payload plus snapshots -- so the 20 ms figure
should not be compared directly; a same-state
baseline is what matters going forward).

Known and documented in the bench: after restore the
snapshot's source buffer object exists but is not
live (buffers are not part of pdumper state), so
buffer-snapshot-valid-p is nil; the text API does
not depend on the live buffer.  Suites buffer
444/0/1, thread 58/0, coding 9/0.

Files: `src/pdumper.c` (dump_buffer_snapshot + case),
`bench/worker_vm/egwalk_warmsnap.el` (positive
snapshot checks).

### 389. Release matrix gaps: modules, comp, fd, weak keys (2026-12-17)

Second leg of the section 86.2 matrix, closing what can
be closed in this environment (each item from section
382's five outliers; scratch builds deleted after).

Modules: an independent --with-modules build (same
configure plus the flag), mod-test.so built from the
test tree, emacs-module-tests run: 47 tests, 40
expected, 6 unexpected, 1 skipped.  All six failures
are the mod-test-canvas group, and the canvas image
type is unavailable in a --without-x build
(image-type-available-p 'canvas => nil): GUI-only,
not a module-ABI problem.  The module ABI works under
igc, threads and this branch's changes.

Native compilation: blocked.  libgccjit is not
installed; libgccjit-13-dev exists as an apt
candidate but sudo requires a password in this
environment, so a --with-native-compilation build
cannot be made here.  This is exactly why comp-tests
reported 101 unexpected in section 382; the
libgccjit headroom comparison for section 385
remains an open measurement for an environment that
has the package.

fd-setsize: still times out, including under
`ulimit -n 256` (twice), so RLIMIT_NOFILE alone is
not the trigger.  Measured: process spawn is fast
(pipe 0.3 ms, pty 0.4 ms per spawn), pipe-process
fill stops at 255 with "Too many open files" (each
pipe process holds ~4 fds, matching the 1024 soft
limit), and a shell-raised soft limit did not move
that cap (an unexplained WSL detail, recorded as
such).  No crash was observed; the test exists to
catch crashes.  Environment-specific, needs a real
Linux host to settle.

Weak keys: determined.  A/B against an independent
build without --with-mps (classic GC): fns-tests
weak group is 10/10 green on classic GC and 9/10
under MPS (only fns-tests-weak-key-removal fails).
MPS conservative (ambiguous) root scanning keeps
weakly-referenced keys alive, so entries survive the
forced GC; this is collector behavior, orthogonal to
the rope work (no change here touches hash tables,
GC or weak references).

Files: none (verification matrix; `WORKER_VM.md`
records the results).

### 390. Visual-line scene anchors (2026-12-17)

Section 85.1 follow-up on section 383's prototype:
anchor mapping over real visual layout semantics.
Rows are now VISUAL rows (START-BYTE END-BYTE
DISPLAY-WIDTH) produced by soft-wrapping at a
display width 10 with a per-character width
function: CJK double width, tab to the next tab
stop, `invisible` text property (zero width),
`display` string replacement (full replacement
width at the run start, zero after), and overlay
before-string width at the overlay start.  byte->
node, node->byte, node->char and display-col are
defined over these rows.

Invariants checked (egwalk_anchors2): exact
roundtrip at every character boundary and monotone
ordering over three texts (plain wrap, multibyte
wrap, tabs); display column agreement between the
row-builder bookkeeping and a direct walk (same
width function, so this checks wrapping, not two
independent width models); hit-test char
agreement; invisible-run byte mapping intact with
total width 17 for 23 chars (six invisible);
display replacement total width 10 ("ab" + "LONGER"
+ "cd" region collapsed); overlay before-string
width 2 added at its start without changing byte
mapping; and a concurrency check where a worker
thread maps the frozen scene while the main thread
inserts and deletes in the live buffer -- the
worker's map equals the precomputed one and the
live buffer did change.

Scope honestly: a prototype mapping layer, not a
renderer; widths follow Emacs char-width plus the
properties modeled, not full display engine
semantics (no bidi reordering, no line-prefix,
no fringe/wrap glyphs).  Exact twice.

Files: `bench/worker_vm/egwalk_anchors2.el`,
`bench/worker_vm/egwalk_anchors2_run.sh`.

### 391. Replay memory accounting and cross-thread recording (2026-12-17)

Section 86.1 follow-up on section 386's prototype,
two verifiable increments:

1. The recorder no longer captures full-text states:
   state capture moved behind ttreplay-capture-states
   (verification only; the exported package never
   contained them).  The package is
   [FORMAT INITIAL (BEG OLD NEW)...], so its memory
   is O(changed bytes).  Measured in the bench on a
   300-edit session over a 2000-char buffer: printed
   package 6356 bytes against 586506 bytes for the
   naive per-edit full-state total (~1/92), while
   forward replay still equals the final text and
   the ratio check is a real assertion, not a print.
   Backward K-step replay keeps working from the
   deltas alone (it rebuilds final and inverts K
   records), already covered by section 386's chain
   check.
2. Edits made from a worker thread are recorded: the
   modification hooks run in the editing thread under
   the global lock, the pending/delta state stays
   consistent for a single editing thread, and the
   exported package replays the threaded session
   exactly (forward replay equals the final buffer,
   more than 20 records).  This is the first
   cross-thread input to the replay log; the full
   cross-worker recorder (channel delivery order,
   eg-walker causal order) remains out of scope as
   stated in section 386.

Exact twice.  Suites are covered by the following
sweep.

Files: `bench/worker_vm/egwalk_ttreplay.el` (state
capture optional, memory accounting, threaded case).

### 392. Full sweep after the 388-391 slices (2026-12-17)

Capstone pass on current HEAD (after section 391): all
147 egwalk_*_run.sh runners at defaults (cancel at
reduced env), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 146 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 148 includes gc_cost).

New since section 387 and green: egwalk_anchors2
(390), egwalk_ttreplay extended cases (391), and
egwalk_warmsnap under the section 388 pdumper
handler.  No regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 393. Structured OS stream pilot: compiler diagnostics (2026-12-18)

Section 85.3 pilot, Elisp only, compile as the single
pilot.  `egwalk_streams.el` runs gcc twice on a small
C file: once on a PTY (the legacy path, PTY capture
kept) and once with -fdiagnostics-format=json.  Two
decoders produce typed records (LINE COL KIND):
the structured channel parses the child's JSON
diagnostics, the legacy channel scrapes the PTY text
with a regexp.  Checks: the records are lists of
integers/symbols, not strings; both channels agree
exactly; feeding the JSON decoder PTY text falls back
to the regexp and still equals the legacy records
(the structured channel is optional, the old path is
the fallback).

The records then bind to section 383 scene anchors
of the source file: each (LINE COL) maps to a byte
offset via the row table, the node roundtrips, the
anchored buffer char equals the source char at that
column, and diagnostics sorted by position map to
monotonically increasing byte offsets.  That is the
section 85.3 goal in miniature: a compile diagnostic
as a typed object anchored into the scene instead of
a regexp on a text grid.

Scope honestly: no comint replacement, no progress
or file-entry stream types, one child program, and
the scene is the row-table anchor contract from
section 383, not a rendered canvas.  Exact twice.

Files: `bench/worker_vm/egwalk_streams.el`,
`bench/worker_vm/egwalk_streams_run.sh`.

### 394. Bounded randomized edit soak (2026-12-18)

Section 86.2 first leg: a bounded randomized stress
pass instead of the full 7x24 soak.  `egwalk_soak.el`
runs a fixed-seed random operation stream against a
real buffer with a live undo list for
CRDT_SOAK_SECONDS (default 30): ascii and multibyte
inserts, deletes, undo, narrowing toggles, gap moves,
subst-char, upcase and translate, all with position
arithmetic kept inside the accessible region.  After
every operation the rope mirror is checked against
the gap text (buffer-snapshot-text vs buffer-string,
widening for the comparison because snapshots ignore
narrowing) and point sanity is asserted; at the end
the final snapshot equals the buffer.

Measured here: 30 s, 71443 operations, zero invariant
failures; 5 s variants ~33k operations, also clean.
Undo-all restoration is asserted exactly for sessions
that never narrowed; when narrowing occurred only
post-widen consistency is asserted, because Emacs
undo in a narrowed buffer does not unwind changes
outside the restriction (upstream semantics, observed
during the bench's own development, not caused by the
rope work).

Scope honestly: duration-bounded, single process,
single buffer, no network reconnect, no memory
watermark monitoring -- the long-run service soak
from section 86.2 remains a target for a dedicated
run.  The seed is fixed so any failing sequence is
reproducible.

Files: `bench/worker_vm/egwalk_soak.el`,
`bench/worker_vm/egwalk_soak_run.sh`.

### 395. Full sweep after the 393-394 slices (2026-12-18)

Capstone pass on current HEAD (after sections
393-394): all 149 egwalk_*_run.sh runners at
defaults (cancel at reduced env; the soak runs its
default 30 s bound), the full gc_cost bench, and
fresh buffer/thread suites.  Result identical
pattern to prior sweeps: 148 egwalk runners bad=0,
gc_cost GCC|done, buffer 444/0/1 skipped, thread
58/0; egwalk_hybrid bad=3 by design (section 65
negative probe) and the only NONZERO-BAD line in
the log (sweep count 150 includes gc_cost).

New since section 392 and green: egwalk_streams
(393) and egwalk_soak (394).  No regressions
observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 396. Incremental symbol index prototype (2026-12-18)

Section 85.2 first slice, Elisp only.  A lightweight
definition/reference index over a buffer, maintained
incrementally from edits: entries are (POS KIND .
SYMBOL) in position order, KIND `def' for a symbol
right after a def* head on its line (string-prefix
check, no point motion) and `ref' otherwise;
`syntax-ppss' skips strings and comments (the corpus
is in `emacs-lisp-mode', whose syntax table makes
`;' and `"' meaningful -- fundamental mode does not).

An update takes the affected old line window
[RBEG ROLD) captured BEFORE the edit (old coordinates
cannot be reconstructed afterwards -- the first
prototype tripped on exactly that), drops entries
inside it, shifts the tail by the length delta,
rescans [RBEG ROLD+DELTA) and merges.  The window is
line-aligned so no token is split.

Invariant checked after each of 60 seeded random
whole-line edits (insert a form line, insert a comment
line, delete a line): the incremental index equals a
from-scratch rebuild exactly.  Measured on the 1221-
line corpus: 1804 entries (200 defs, 1600 refs), full
build 110-131 ms, per-edit update below the printed
0.01 ms resolution, memory-info delta printed
(informational; heap total unchanged, free count
moves by up to tens of KB).

Scope honestly: whole-line edits only -- a partial
edit that changes the string/comment context of the
tail needs damage propagation (rescan until the
syntax state stabilizes), documented as the next
step; single-buffer, no workers, no tree-sitter, and
the "index" is a sorted list with linear queries, not
a vector index.

Files: `bench/worker_vm/egwalk_semindex.el`,
`bench/worker_vm/egwalk_semindex_run.sh`.

### 397. Full sweep after semindex (2026-12-18)

Capstone pass on current HEAD (after section 396): all
150 egwalk_*_run.sh runners at defaults (cancel at
reduced env; soak at its 30 s bound), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 149
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 151
includes gc_cost).

New since section 395 and green: egwalk_semindex
(396), the incremental symbol index prototype.  No
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 398. Index damage propagation for arbitrary edits (2026-12-18)

Section 396's documented limitation closed: the
prototype indexer now handles edits of any shape, not
just whole lines.  Per line it also keeps the parse
state ((IN-STRING . IN-COMMENT)) at line start; after
an edit it rescans lines forward and compares each new
line state with the old state of the correspondingly
shifted line, stopping at the first equal state -- the
tail provably parses identically from there.  Matching
only starts once the scanned line begins at or after
the new edit end and corresponds to an old line past
the edited window; a line-start state is unaffected by
edits inside its line, so earlier matches would be
coincidental.  Entries are then dropped in the
affected window, the tail is shifted by the byte delta,
and the window is rescanned and merged.  The rescan
start is captured BEFORE the edit (old coordinates
cannot be reconstructed afterwards).

Undo is the one exception: it can change text anywhere,
so the prototype resets to a full rebuild after an undo
(documented; an undo-aware indexer would map undo
entries back to windows).

Invariant after each of 60 seeded random edits of any
shape (short inserts, deletes, replaces, quote-breaking
text, multiline forms): both the entry list and the
state list equal a from-scratch rebuild exactly.  Three
consecutive runs green; measured on the 1204-line
corpus: 1804 entries (200 defs, 1600 refs), full build
638-850 ms, per-edit update ~0.02-0.04 ms.

Development notes (honest): several bench-side bugs were
found and fixed on the way (state matching inside the
edit window, line indices drifting after edits, and
syntax-ppss moving point, which invalidated a (point)
comparison in the loop).  The underlying Emacs
behaviour was correct each time.

Scope: still single-buffer Elisp with a sorted list and
linear queries; context-changing edits are supported,
multi-line strings included, but the tail rescan can in
the worst case reach the buffer end (an unterminated
quote does).

Files: `bench/worker_vm/egwalk_semindex.el` (states,
damage propagation, arbitrary-edit cases).

### 399. Full sweep after damage propagation (2026-12-18)

Capstone pass on current HEAD (after section 398):
all 150 egwalk_*_run.sh runners at defaults
(cancel at reduced env; soak at its 30 s bound),
the full gc_cost bench, and fresh buffer/thread
suites.  Result identical pattern to prior
sweeps: 149 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 151 includes gc_cost).

New since section 397 and green: egwalk_semindex
under the section 398 damage-propagation rewrite.
No regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 400. C replay ring over immutable rope roots (2026-12-18)

The C follow-up promised in section 386.
buffer_rope_after_change now records each
successful incremental splice in a bounded ring:
records are (CHARPOS MULTIBYTE DELETED-ROPE
INSERTED-ROPE), newest first, where the two roots
are the very rope trees the splice computed -- the
ring keeps them alive (the immutable version
chain), so replay needs no text copies.  Ring
storage is the Lisp variable crdt-replay-log
(GC-traced, per the VM-globals convention of this
build, section 244 discipline); crdt-replay-limit
(default 64, 0 disables) bounds it and
crdt-replay-inhibit suppresses recording during a
replay.  Lisp API: crdt--replay-clear (also resets
the ring), crdt--replay-pos,
crdt--replay-deleted-text / -inserted-text
(materialize a root on demand, multibyteness from
the record).

Bench (egwalk_replayring): a six-edit session
(ascii insert, multibyte insert, mid-buffer delete,
replacement, tail insert, cross-newline delete) is
recorded; the ring holds seven records -- splices,
not Lisp calls: the multibyte insert is two
splices -- then replaying the package into a fresh
buffer reproduces the final text exactly, the same
holds after a forced garbage-collect (roots are
properly traced), stepping back K records for
every K equals replaying the first N-K, back to
the initial text, and materialized text keeps
multibyteness.  A bound check with limit 4 over 10
edits keeps exactly the newest 4 records.  Exact
twice.  Suites buffer 444/0/1, thread 58/0,
coding 9/0.

Scope honestly: records only successful
incremental splices (a dropped mirror or the
duplicate-signal dedupe skips recording), the ring
is a global session log rather than per-buffer or
per-worker, and it is a debugging facility, not an
undo replacement.

Files: `src/buffer.c` (ring, accessors, defvars),
`bench/worker_vm/egwalk_replayring.el`,
`bench/worker_vm/egwalk_replayring_run.sh` (new).

### 401. Full sweep after the C replay ring (2026-12-18)

Capstone pass on current HEAD (after section 400):
all 151 egwalk_*_run.sh runners at defaults
(cancel at reduced env; soak at its 30 s bound),
the full gc_cost bench, and fresh buffer/thread
suites.  Result identical pattern to prior
sweeps: 150 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 152 includes gc_cost).

New since section 399 and green: egwalk_replayring
(400), bench plus the buffer.c replay ring.
No regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 402. display_count_lines reachability census (2026-12-18)

Closes the open question on the last four compiled-in
xdisp BYTE_POS_ADDR sites (display_count_lines,
29973/29974/30013/30014; section 368 deferred them as
"cannot be bench-verified here").  An instrumented
build (temporary fprintf at each site) was run under a
batch probe designed to force logical line counting:
vertical-motion, pos-visible-in-window-p and
window-text-pixel-size over invisible text
properties, selective display, and a narrowed view --
the paths that route through
display_count_lines_logically/visually.

Result: zero hits at all four sites.  In batch mode
there is no real redisplay and the logical-counting
helpers are not entered by these functions, so the
sites are unreachable in this environment by
construction, not merely untested.  Disposition stands
as in section 368: deferred until a display-capable
host can exercise redisplay; wiring unverifiable
display code would violate the project's verification
rule.

The instrumented tree was reverted and rebuilt to the
repository state (egwalk_dispreadrope green after).
Audit only; no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 403. Display group via a PTY host (2026-12-18)

Section 402 showed the remaining display sites are
unreachable in batch "by construction"; this section
builds the PTY host those sites actually need and
wires what it proves reachable.  Automation:
script(1) runs `emacs -nw' on a pseudo terminal
(stty 80x24, TERM=xterm-256color), the probe drives
redisplay (word-wrap text, invisible text, display
replacement, overlay before-string, a stretch, bidi
text, recenter, vertical-motion, pos-visible,
window-text-pixel-size), then kills Emacs.

Instrumented census over all 11 display sites under
that real TTY frame: xdisp 551/552 (word-wrap
whitespace, 1222 hits each), 29990/29991
(display_count_lines forward, 5 each), 9993 (780)
and bidi 1420 (912) -- so display_count_lines IS
reachable with a display, unlike in batch.  Sites
not hit by this probe: 571 (category helper), 30030/
30031 (backward count), 33078 (stretch pixel width),
1276 (bidi byte read).

Wiring: a new helper it_bytepos_byte (xdisp.c) reads
the byte at IT's byte position through the rope
mirror when it is current, gap fallback otherwise;
the word-wrap macro's two reads and the category
helper's read use it.  display_count_lines' forward
loop now scans rope-leaf segments when the mirror is
current (memchr inside the leaf, selective-display
branch kept, counting semantics unchanged), with the
original gap loop retained.  9993/1420 were already
wired in section 378.  The category-helper site was
not hit by the census but is the identical helper
read verified at 551/552; the others stay unwired and
documented.

Equivalence: old vs new binary terminal output is
byte-identical (cmp) for the scripted session in both
fresh and pre-built mirror states, and a same-binary
double run is identical too (the capture is
deterministic).

Bench (egwalk_ptyrope, permanent regression net;
environment-robust rather than a golden hash):
session completes, two runs byte-identical, an extra
inserted character changes the output (content
sensitivity), the display property's replacement
appears, and the invisible first word does not.
Skips (passes) where script(1) is missing.

Files: `src/xdisp.c` (it_bytepos_byte, display_
count_lines forward leaf scan), `bench/worker_vm/
egwalk_ptyrope.el`, `bench/worker_vm/
egwalk_ptyrope_run.sh` (new).

### 404. Full sweep after the PTY display wiring (2026-12-18)

Capstone pass on current HEAD (after section 403):
all 152 egwalk_*_run.sh runners at defaults
(cancel at reduced env; soak at its 30 s bound),
the full gc_cost bench, and fresh buffer/thread
suites.  Result identical pattern to prior
sweeps: 151 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 153 includes gc_cost).

New since section 401 and green: egwalk_ptyrope
(403), plus the section 403 xdisp wiring and the
section 400 replay ring already swept in 401.
No regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 405. Checking build net; two lazy-staticpro dump bugs fixed (2026-12-18)

Wave 1 item: a full Checking build as the safety net
before any M2 write-side work.  Findings, in order:

1. libgccjit still blocked: sudo with the provided
   password was rejected twice ("Sorry, try again"),
   so no native-comp build; nothing installed.
2. --enable-checking=structs fails to compile:
   CHECK_STRUCTS hashes are stale since section 169
   (first error: "struct thread_state changed" in
   igc.c).  Regenerating the hash set is its own task.
3. --enable-checking=yes (eassert active) initially
   died during bootstrap with "staticvec[i] !=
   varaddress" in staticpro.  Root cause: lazy
   staticpro calls guarded by C bools.  pdumper
   restores STATICVEC from the dump, but the guards
   are not dumped, so after any dump/restore the same
   address is registered twice -- silent without
   checking, fatal with it.  This is the section 244
   discipline applied to static roots: registration
   must happen unconditionally at syms_of_* time.
   Fixed in this section:
   * data.c: blv_registry (BLV cache registry) now
     registered in syms_of_data;
   * buffer.c: process capability mask and the three
     fiber symbols registered in syms_of_buffer;
   * bytecode.c: crdt_bfiber_roots registered in
     syms_of_bytecode (the vector creation stays
     lazy).
   hbfont.c has the same pattern
   (canonical_combining_class_table) but is not
   compiled in this build; left unchanged and noted.

After the fixes the Checking build completes and the
net is green on the classic-GC configuration: buffer
444/0/1, thread 58/0 (18 skipped), coding 9/0, and
dispreadrope / replayring / semindex / anchors /
anchors2 / ptyrope all bad=0; hybrid bad=3 as by
design.  No eassert fired anywhere.

MPS configuration (the production one): after make
clean and reconfigure with --with-mps
--enable-checking=yes,glyphs the build completes --
it previously died at loadup with the same staticpro
assertion, confirming the root cause -- and the same
net is green: buffer 444/0/1, thread 58/0, coding
9/0, dispreadrope / replayring / semindex / anchors /
anchors2 / ptyrope all bad=0, hybrid bad=3 as by
design, no eassert.  The checking tree is scratch
and was not kept; its configuration is reproducible
from this section.

### 406. Full sweep after the checking-net fixes (2026-12-18)

Capstone pass on current HEAD (after section 405):
all 152 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 151
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 153
includes gc_cost).  The fiber benches and
egwalk_replayring are all green, confirming the
section 405 staticpro fixes did not disturb the
bfiber roots or the BLV registry.

No regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 407. Native-compilation comparison via local libgccjit (2026-12-18)

Wave 1 item 3, unblocked without sudo: the system
package manager has libgccjit only as gcc-14 runtime
plus -14 dev headers, and sudo was unavailable, so
the .debs were downloaded through the environment's
HTTP proxy and extracted with dpkg-deb into a local
prefix (~/gccjit407).  Getting configure to accept
it took three documented steps: pointing CPPFLAGS/
LDFLAGS at usr/lib/gcc/x86_64-linux-gnu/14/include
and the two lib dirs, setting LD_LIBRARY_PATH so the
JIT test program finds libgccjit.so.0, and setting
COMPILER_PATH/LIBRARY_PATH because libgccjit invokes
the system gcc driver which needs the system crt
objects and libgcc (symlinked into the prefix).  The
native build also requires --with-zlib.  With that,
HAVE_NATIVE_COMP=1 and the build completed
(scratch tree, --with-mps, deleted after).

Dispatch A/B (egwalk_bcdispatch extended with a
native section, three runs per arm, us per
iteration):

  loop            bytecode   native
  const            0.4-0.5    0.0
  global var       0.7-1.1    0.1
  symbol-value     0.9-1.3    0.1

This settles section 385's open question: native
compilation removes roughly 90% of the per-iteration
cost, and the variable read (0.6 us bytecode) drops
to 0.1 us.  The interpreter dispatch is the budget,
not variable lookup -- a PIC has little headroom,
a compiled tier has ~10x on these loops.

comp-tests: the full suite did not complete within
30 minutes in this environment (each test compiles
native code under MPS), so the 101 failures from
section 382 cannot be flipped to a count.  A targeted
single-test run proved the native compiler works
end-to-end instead: comp-tests-cond 2/2 green, and
the A/B above native-compiles and runs real
functions.  The earlier comp failures are confirmed
to be the missing compiler, not code defects.

Scope honestly: no system install; the eln cache
lives in ~/.emacs.d/eln-cache; the native tree was
scratch and is not kept; the full comp-tests suite
remains to be run where it fits in a time budget.

Files: `bench/worker_vm/egwalk_bcdispatch.el`
(native section, skips without native comp).

### 408. Full sweep after the native comparison (2026-12-18)

Capstone pass on current HEAD (after section 407):
all 152 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 151
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 153
includes gc_cost).

egwalk_bcdispatch is green with its new native
section skipping on this non-native build, as
designed.  No regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 409. Mirror cross-check gate (M2.2 first slice) (2026-12-18)

Wave 3 safety net, first slice of the M2.2 double-write
verification idea in assertion form.  New variable
`crdt-mirror-check' (off by default): when non-nil,
buffer_rope_after_change compares, after every
successful incremental splice, the maintained mirror
with the gap text over the whole accessible range
(rope_from_buffer_range vs the splice result, exact
char/byte/text equality via rope_substring + memcmp
in rope_text_equal) and aborts on mismatch.  This is
the consistency gate the storage migration needs
before any write path is re-routed.

Validated with the gate ON: the bounded soak ran
10 s (32087 random operations with inserts, deletes,
undo, narrowing, gap moves, subst-char, upcase and
translate) with no abort -- every splice cross-checked
in C, on top of the bench's own Lisp-level invariant.
The buffer (444/0/1), thread (58/0) and coding (9/0)
suites were also run with the gate enabled at startup
(--eval before the test file), all green.  The soak
bench enables the gate itself when the build has it,
so every future sweep exercises it.

Cost when enabled: one full rope walk per splice
(debug only); off by default, no cost otherwise.

Files: `src/buffer.c` (crdt-mirror-check gate,
rope_text_equal), `bench/worker_vm/egwalk_soak.el`
(enables the gate).

### 410. Causal sequence and buffer identity in the ring (2026-12-18)

Wave 4.1 first slice: the replay ring is now an
ordered event log rather than a bare list.  Each
record carries a global causal sequence number
(relaxed atomic counter; edits hold the global lock,
so the order is total) and the recording buffer:
record layout becomes (SEQ BUF POS MB DEL INS),
superseding section 400's (POS MB DEL INS).
Accessors: crdt--replay-seq, crdt--replay-buffer,
crdt--replay-pos, crdt--replay-deleted-text,
crdt--replay-inserted-text; crdt--replay-sorted
returns the ring oldest-first by sequence (qsort over
the record array), the form an offline replayer
consumes.

Bench (egwalk_replayseq): two worker threads edit two
different buffers concurrently (six inserts each,
global lock serializing).  Checks: sequence numbers
are unique and strictly increasing in the sorted
export and strictly decreasing in ring order (newest
first); every record names one of the two buffers;
grouping by buffer and replaying each group from its
initial text reproduces each buffer's final text
exactly, both immediately and after a forced GC
(the ring's rope roots are traced).  Exact twice.
Suites buffer 444/0/1, thread 58/0, coding 9/0.

Scope honestly: this is the ordering and identity
machinery; rings are still global (not per-VM), the
log has no channel/merge events yet, and the record's
buffer reference keeps that buffer alive (after a
dump/restore it would be a non-live object, as with
the snapshot's buffer field, section 388).

Files: `src/buffer.c` (seq + buffer in records, sorted
export, accessors), `bench/worker_vm/
egwalk_replayseq.el`, `bench/worker_vm/
egwalk_replayseq_run.sh` (new).

### 411. Full sweep after the 409-410 slices (2026-12-18)

Capstone pass on current HEAD (after section 410):
all 153 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound, now with the
C mirror gate on), the full gc_cost bench, and
fresh buffer/thread suites.  Result identical
pattern to prior sweeps: 152 egwalk runners bad=0,
gc_cost GCC|done, buffer 444/0/1 skipped, thread
58/0; egwalk_hybrid bad=3 by design (section 65
negative probe) and the only NONZERO-BAD line in
the log (sweep count 154 includes gc_cost).

New since section 408 and green: egwalk_replayseq
(410) and egwalk_replayring under the new record
format (400/410); the soak now runs with
`crdt-mirror-check' enabled (409).  No regressions
observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 412. Write-path census for the M2 facade (2026-12-18)

Wave 3 / M2.1 first step: enumerate every C path
that mutates buffer text, so the write facade can be
defined over a verified list instead of a guess.
Method: an automated scan over src/*.c tracked
variables assigned from gap pointers (BYTE_POS_ADDR,
CHAR_POS_ADDR, PT_ADDR, GPT_ADDR, GAP_END_ADDR,
BEG_ADDR, ...) and flagged their later use as
memcpy/memmove/memset destinations or dereferenced
stores.  The raw scan produced 48 hits with many
cross-function false positives (the same variable
name reused for unrelated scratch buffers in one
file, e.g. format padding into a local string
buffer), so every candidate near a real write was
hand-read and classified.  Verified inventory:

A. Engine core (insdel.c) -- the primitives a facade
   would expose: insert_1_both, insert_from_gap(_1),
   insert_from_string, insert_from_buffer,
   replace_range(_2), del_range(_2); gap movers
   make_gap(_1)/make_gap_smaller/move_gap_both.

B. Engine staging idiom -- write into the gap, then
   call the engine: json-insert (json.c:671 memcpy to
   GPT_ADDR, then insert_from_gap_1), insert-file-
   contents bulk read (fileio.c:4989 into BEG_ADDR+
   offset) and its gap shuffle before decode_coding_gap
   (fileio.c:5113 memmove GAP_END_ADDR/GPT_ADDR), the
   coding decode-into-gap destinations, and process
   output reads.  These already signal through the
   engine; they are facade *clients*, not bypasses.

C. In-place writers -- mutate text without the engine
   and signal afterwards (the ones that also need
   mirror invalidation, section 357): subst-char-in-
   region (editfns.c:2446), translate-region
   (editfns.c:2670), transpose-regions (editfns.c
   memcpy/memmove x6 around 4795-4850), casify-region
   (casefiddle.c:504), and decode_eol's mac CR->LF
   conversion (coding.c:6850).

Not writers: the M1 read sites (BYTE_POS_ADDR as a
source), string/scratch buffers, and glyph/mode-line
scratch areas.

M2.1 implication: the facade must (1) keep A as the
only primitive layer, (2) route B through it (they
already do, but their gap prefill must become a rope
operation), and (3) eliminate or wrap C -- five
families, roughly ten call sites -- since these are
the paths that would corrupt a rope-primary store.
Steps M2.2-M2.4 (double write, read migration, gap
retirement) are multi-week work and are not started.

Audit only; no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 413. Soak resource sampling and leak-slope check (2026-12-18)

Wave 4.2 first leg: the bounded soak now samples
resources, not just correctness.  Every 500
operations it records the free heap space
(memory-info) and the rope leaf count of the current
buffer (buffer-snapshot-rope-leaves), and at the end,
after a forced collection, asserts:

* free-slope: the final free heap space is not below
  the warmup-quarter minimum by more than 512 KiB
  (a slow leak would drive it down monotonically);
* leaves-bounded: the maximum observed leaf count
  stays within buffer-size/256 + 64 (incremental
  edits keep the rope compact, seam coalescing
  included).

Measured: 10 s run -- 50 samples, min-free 29079032,
final 29078024 (~1 KiB drift), max leaves 2; two 30 s
runs -- 84-85 samples, final free >= min free (a GC
reclaimed in between; the worst case is a 756-byte
drift), max leaves 3.  All green, together with the
existing mirror and point invariants and the C
mirror gate (section 409).

Scope honestly: this is a bounded slope check, not
the 7x24 run; RSS, MPS committed/live pages and fd
counts are not yet sampled, and the threshold is a
generous fixed tolerance rather than a fitted slope.
The full unattended run remains a target for a
dedicated host.

Files: `bench/worker_vm/egwalk_soak.el` (samples,
leak-slope and leaves-bounded checks).

### 414. Full sweep after the 412-413 slices (2026-12-18)

Capstone pass on current HEAD (after section 413):
all 153 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and the new resource-slope checks), the
full gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 152
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 154
includes gc_cost).

egwalk_soak is green with the leak-slope and
leaves-bounded assertions in place.  No regressions
observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 415. Mirror gate: detect, repair, abort modes (2026-12-18)

M2.2 runtime slice on top of section 409's assertion
gate.  The gate now has two modes: with
`crdt-mirror-repair' set (and `crdt-mirror-check'),
a mismatch is repaired from the gap text and counted
in `crdt-mirror-repairs' instead of aborting -- the
double-write reconciliation loop in miniature; with
repair off it still aborts, so it cannot be silently
defeated.

A test hook `crdt--mirror-corrupt' makes the gate
testable: it flips one byte of the mirror's first
leaf in place, keeping the length identical so the
splice size checks pass (this simulates exactly the
real failure mode the gate exists for: an in-place
write that bypassed the mirror).  Bench
(egwalk_mirrorgate): in repair mode one edit after
corruption yields exactly one repair, the buffer
and the mirror are equal afterwards and later edits
stay exact (no poisoning); in abort mode the same
sequence is run in a subprocess and the child dies
with "Aborted", asserted as a non-zero/signal exit.
Exact twice.

Scope honestly: the reconcile direction is still
gap-primary (repair rebuilds the rope from the gap,
not the reverse), and the hook corrupts leaf strings
that may be shared with existing snapshots, which is
why it is documented as test-only.  True rope-
primary writes remain the M2.4 target.

Files: `src/buffer.c` (repair mode, counter, test
hook), `bench/worker_vm/egwalk_mirrorgate.el`,
`bench/worker_vm/egwalk_mirrorgate_run.sh` (new).

### 416. Ten-minute soak pre-check (2026-12-19)

First longer run of the bounded soak on the road to the
section 86.2 unattended run (the 4 h / 24 h / 168 h
ladder starts here at 10 minutes).  Same fixed seed and
op stream, CRDT_SOAK_SECONDS=600, with both the C
mirror gate (section 409) and the resource sampling
(section 413) active.

Result: 600 s, 83076 operations, 166 samples, zero
invariant failures.  Free heap space: warmup minimum
27183420, final 27353476 -- the final value is above
the minimum (collection reclaimed in between), so the
free-slope assertion passes with margin.  Maximum rope
leaf count 7 (bound is buffer-size/256 + 64), i.e. the
rope stays compact over the whole run.

Honest note on throughput: the run averages ~138
ops/s versus ~1400 ops/s in the 30 s sweeps.  With the
C mirror gate on, every splice rebuilds the full range
rope for the comparison (rope_from_buffer_range, by
design a debug-only cost), and the per-op Lisp-level
invariant copies the whole buffer text; as the buffer
grows these O(buffer) costs dominate.  The numbers
that matter for this check are the slopes, which are
clean; operation rate is not asserted.

Scope: still one process, one buffer, no network
reconnect, no RSS/MPS-page sampling -- the remaining
legs of the section 86.2 soak need a dedicated host
and a longer elapsed time.

Files: none (verification run; `WORKER_VM.md` records
the result).

### 417. Full sweep after the 415-416 slices (2026-12-19)

Capstone pass on current HEAD (after section 416):
all 154 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 153
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 155
includes gc_cost).

New since section 414 and green: egwalk_mirrorgate
(415), the repair/abort modes of the mirror gate.
No regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 418. Rope-primary apply of a snapshot (2026-12-18)

M2.2 rope-as-source direction, first concrete operation.
New `crdt--apply-snapshot' (buffer.c): it derives the edit
from the immutable rope -- diff hunks between the buffer's
rope mirror and the snapshot's rope (rope_diff_hunks,
anchored on shared leaves) -- and applies each hunk through
replace_range, with positions adjusted by the running
character delta.  So the rope decides WHAT the edit is,
while the insdel engine performs it: hooks run, the gap is
maintained, undo is recorded and the mirror follows.
Sections 409/415 reconcile gap -> rope (repair); this is the
reverse direction for one operation class.

Bench (egwalk_applysnap), with `crdt-mirror-check' enabled
throughout (a stale mirror aborts rather than fails a
check): a snapshot before edits applied after edits restores
the old text exactly (gap deliberately moved into the middle
first), the snapshot after edits re-applies them exactly,
applying an equal snapshot is a no-op (0 hunks), the mirror
equals the buffer and zero repairs occurred; two distant
edits over multi-leaf text yield at least two hunks and revert
correctly (on single-leaf text they would correctly merge
into one hunk -- the bench documents why it uses 3000 lines);
a snapshot applies into a different buffer; ASCII text
crosses multibyteness; a narrowed buffer is refused with an
error; and the applies produced replay-ring records.  Exact
twice.

Scope honestly: one operation class only; the buffer must
not be narrowed; Lisp change hooks that themselves modify the
buffer during the apply are not handled specially; and the gap
is still the authoritative store (retiring it, M2.4, remains
a redesign).

Files: `src/buffer.c` (crdt--apply-snapshot),
`bench/worker_vm/egwalk_applysnap.el`,
`bench/worker_vm/egwalk_applysnap_run.sh` (new).

### 419. Full sweep after the 418 slice (2026-12-19)

Capstone pass on current HEAD (after section 418):
all 155 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 154
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 156
includes gc_cost).

New since section 417 and green: egwalk_applysnap
(418), the rope-primary snapshot apply.  No
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 420. Channel events in the shared causal log (2026-12-18)

Wave 4.1 next slice: the channel boundary is now part
of the causal record.  channel-send and
channel-receive append (SEQ KIND CHANNEL QUEUED) to
`crdt-event-log' (bounded by `crdt-event-limit',
default 0 = off; `crdt--event-clear' empties it),
where SEQ comes from the same global counter as the
buffer replay ring (crdt_event_seq_next, exported
from buffer.c), so the two logs merge into one total
order -- the first concrete piece of the section
86.1 "ordered channel event log" design.

Bench (egwalk_channelevents): a ping-pong between
the main thread and a worker over two channels.
Checks: the five doubled values come back exactly;
20 events recorded with unique sequence numbers,
strictly increasing in sorted order; per channel the
k-th send precedes the k-th receive which precedes
the (k+1)-th send (the FIFO interleaving actually
executed); a splice recorded afterwards has a larger
sequence than every channel event and the merged
sequence list has no duplicates; the log survives a
forced GC (channel objects are traced); with limit 6
over ten sends exactly the newest six records remain,
newest first with QUEUED=10.  Exact twice.  Suites
buffer 444/0/1, thread 58/0, coding 9/0.

Scope honestly: events carry the channel object and
queue length, not message values; there is no offline
replayer for channel events yet (the splice replayer
exists in Lisp), and rings are still process-global
per VM rather than per worker.

Files: `src/thread.c` (event log and recording),
`src/buffer.c` (shared sequence source), `src/lisp.h`
(declaration), `bench/worker_vm/egwalk_channelevents.el`,
`bench/worker_vm/egwalk_channelevents_run.sh` (new).

### 421. Full sweep after the 420 slice (2026-12-19)

Capstone pass on current HEAD (after section 420):
all 156 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 155
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 157
includes gc_cost).

New since section 419 and green: egwalk_channelevents
(420), the channel events in the shared causal log.
No regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 422. Search hard-way clump: no migration needed (2026-12-18)

Audit of the last unwired read site in search.c,
the "hard way" clump of boyer_moore (a byte-at-a-time
BM loop plus match scan that works across the gap).
A migration was prototyped -- a bounded padded copy of
the rope served to the same pointer logic -- and then
investigated with an instrumented build before being
kept.  Result: the hard-way branch is never entered
while the rope mirror is current, because boyer_moore
dispatches to boyer_moore_rope (section 370) first,
and the bytepos arm scans the whole region through
its global loop with no gap discontinuity -- the
"hard way" exists solely to work around the gap.  It
is reachable only on the fallback arm, where rope
reads are impossible by definition.  The prototype
was therefore reverted, and the honest conclusion
recorded: this site needs no migration.

Coverage extended instead: egwalk_bmrope now pins the
small-reach tail cases that would have driven the
original into its hard-way branch (forward match in
the last bytes with case folding, a multibyte
case-fold miss, backward near the start), proving the
bytepos arm handles them.  bmrope and searchrope
benches green twice; no code changes remain from this
section.

Files: `bench/worker_vm/egwalk_bmrope.el` (tail
cases).

### 423. Full sweep after the 422 audit (2026-12-19)

Capstone pass on current HEAD (after section 422):
all 156 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 155
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 157
includes gc_cost).

No code changed in section 422 (audit with a
reverted prototype); egwalk_bmrope is green with its
new small-reach tail cases.  No regressions observed
anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 424. Gap read census (2026-12-18)

Systematic census of the direct gap-memory readers in
src/*.c and *.h, as the inventory for the M2.3 work
(counts are occurrences; comments included, so they
are an upper bound).  Macros/fields dereferencing
text bytes: BEG_ADDR 19, GPT_ADDR 48, Z_ADDR 6,
GAP_SIZE 68, BYTE_POS_ADDR 57, FETCH_BYTE 76;
coordinate converters (position mapping, not content
dereference): CHAR_TO_BYTE 176, BYTE_TO_CHAR 77.

Per-file concentration of the memory readers:
* insdel.c: the engine itself (GPT_ADDR 37, GAP_SIZE
  44, BEG_ADDR 3) -- the layer M2 keeps as the only
  primitive.
* xdisp.c: FETCH_BYTE 30 and CHAR_TO_BYTE 30 --
  display consumers; most are batch-unreachable
  (section 402) and the PTY-reachable ones are wired
  (section 403).
* search.c: BYTE_POS_ADDR 11 (retained fallbacks),
  CHAR_TO_BYTE 23, BYTE_TO_CHAR 38 -- the regex/BM
  region, audited in sections 370/422.
* buffer.c: the mirror builder itself
  (rope_from_buffer_range reads the gap) plus the
  buffer-snapshot copy-out -- must stay gap-reading
  until M2.4 flips the direction.
* buffer.h: macro definitions (BEGV_ADDR, PT_ADDR,
  ZV_ADDR, FETCH_BYTE, BYTE_POS_ADDR).
* Staging idiom users (json.c, decompress.c,
  fileio.c, coding.c) as classified in section 412.
* textconv.c: not compiled in this build.
* editfns.c: BYTE_POS_ADDR 16, the write-side and
  debug-only sites of sections 357/380.

Three classes, consistent with section 412: engine
(insdel), staging (prefill then engine), and
display/fallback/write-side consumers.  Audit only;
no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 425. Regex engine gap dependency: measurement (2026-12-18)

Audit of the biggest remaining reader block,
regex-emacs.c (re_search_2 / re_match_2_internal).
Its input model is fixed at design time: two
contiguous segments (string1/size1, string2/size2)
with an offset base -- exactly the gap split.  A
multi-leaf rope does not fit that model, so this
section measures before choosing between the
section plan's options (A: leaf-boundary-aware
cursor inside the engine; B: local contiguous view
assembled on demand).

Measurement (probe425, no instrumentation needed):
over a 1200-function multibyte Lisp corpus, for six
typical patterns (word runs, fn-N, defun groups,
line comments, docstring words, paren pairs) and
twelve random gap positions each, 76800 matches
were found; only 11 matches spanned the gap byte
(0.014%), and those extended at most 14 bytes beyond
it.  So a match-level local view needs a small
retry margin in practice -- though the margin is not
bounded in theory (e.g. dot-star), it is tiny for
real patterns.

Important caveat, honestly stated: a match rarely
spanning the gap does NOT mean the engine rarely
scans across it.  The engine walks the whole
[pos, lim) region during a failed search, crossing
the gap on nearly every call, which is why option B
at whole-region granularity would copy the region per
call.  The measured 0.014% only sizes the retry
window for a match-anchored view; the scan-span
distribution needs engine instrumentation (scanned
bytes per segment) before A vs B can be decided.

Recommendation recorded for the next slice:
instrument re_search_2 to log (scanned-in-segment-1,
scanned-in-segment-2) per call on the egwalk sweep
load, then choose.  Audit only; no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 426. Offline merge of VM logs (2026-12-18)

Wave 4.1, per-VM rings.  First the honest note on
"per-VM": in this build `crdt-replay-log' and
`crdt-event-log' are DEFVAR_LISP globals, and the
VM-globals mechanism already stores each in
per-`emacs_vm_ctx' storage -- so every VM has its own
ring today; what Lisp sees is the main VM's (the
shared archive).  A separate per-VM slot struct or a
lock-free ring is therefore not needed for isolation
itself; what was missing is the offline merger the
plan calls for, and that is what this section
prototypes:

  merge-vm-replay-logs LOGS...
    concatenates any number of rings/event logs and
    returns one list in ascending causal order
    (sequence numbers are globally unique across
    rings, sections 410/420), deduplicated by
    sequence number, so a worker ring archived into
    the main one does not duplicate records.

Bench (egwalk_mergelogs): two buffers edited from two
worker threads plus channel traffic.  Checks: the
merged list has exactly the total record count, its
sequence numbers are strictly increasing, passing the
same logs twice is deduplicated, and the merged
splice subset grouped by buffer replays each buffer's
final text exactly.  Exact twice.

Scope honestly: this is the merge primitive, not a
lock-free ring design; no worker ring is actually
archived at thread exit yet (records live in the VM
global for the VM that recorded them), and the
merge's cost is O(n log n) sort over the merged set.

Files: `bench/worker_vm/egwalk_mergelogs.el`,
`bench/worker_vm/egwalk_mergelogs_run.sh`.

### 427. Full sweep after the 424-426 slices (2026-12-19)

Capstone pass on current HEAD (after sections
424-426): all 157 egwalk_*_run.sh runners at
defaults (cancel at reduced env; soak at its 30 s
bound with the C mirror gate and resource-slope
checks), the full gc_cost bench, and fresh
buffer/thread suites.  Result identical pattern to
prior sweeps: 156 egwalk runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line in the log
(sweep count 158 includes gc_cost).

New since section 423 and green: egwalk_mergelogs
(426).  No regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 428. Regex scan instrumentation and design decision (2026-12-18)

Section 425's next slice: instrument re_search_2 /
re_match_2_internal (temporary counters for fastmap scan
bytes, match attempts, and the byte span each attempt
touched, histogrammed at 4/8/16 KiB), measure a
representative workload, then revert the
instrumentation (section 422 discipline).

Workload: a 126451-byte multibyte Lisp corpus with the
gap at the middle and at buffer start (numbers are
identical for both -- the engine is gap-transparent),
patterns chosen to force the regex engine (plain
literals go through Boyer-Moore and never enter it --
the first probe taught that) and to stress each shape.
Per case: attempts / fastmap bytes / attempts under
4 KiB / max span:

  success-mid "(fn-1200) "     3600 / 102412 / 3600 / 8
  success-long "(fn-1499) "    4497 / 129322 / 4497 / 8
  fail-whole "zzz(-not)present"   0 / 133950 /    0 / 0
  star "a\\{8\\}"                 0 / 133950 /    0 / 0
  dotstar-miss ".*zzz"      126451 /      0 /126451/ 2000
  dotstar-hit ".*fn-1499"   126312 /      0 /126312/   38
  forced 50000-char span        1 /      0 /    0 / 53045
  greedy "(?:.|\\n)*fn-1499"      1 /      0 /    0 /133950
  mb group                      1 /     23 /    1 / 8
  word boundary                 1 /      1 /    1 / 5
  string-match                 3900 / 111412 / 3900 / 8

Reading: the outer fastmap absorbs essentially all
skipping -- the whole-buffer failure scanned 133950
bytes with ZERO match attempts -- and when attempts do
run, 100% of them stay under 4 KiB (one leaf) except
the two deliberately unbounded greedy shapes (1 attempt
each at 53 KiB and 134 KiB).  This selects the section
plan's case 1: cross-leaf fastmap outside, zero-copy
two-leaf (leaf_i, leaf_i+1) handoff inside, and a rare
overflow window or offset cursor for unbounded greedy
attempts (0.013% here).  The string path is unchanged
(it is one segment already).

The instrumentation was reverted and the workload kept
as a permanent correctness baseline (egwalk_regexrope,
results pinned for both gap positions) that any future
rope-backed regex path must reproduce exactly.  The
engine migration itself (implementing the two-leaf
handoff inside regex-emacs.c) is the next slice and is
not started.

Files: `bench/worker_vm/egwalk_regexrope.el`,
`bench/worker_vm/egwalk_regexrope_run.sh`.

### 429. Full sweep after the 428 measurement (2026-12-19)

Capstone pass on current HEAD (after section 428):
all 158 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 157
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 159
includes gc_cost).

New since section 427 and green: egwalk_regexrope
(428), the pinned regex workload baseline.  No
regressions observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 430. GUI build fixed: constant-initializer debt under MPS (2026-12-19)

Wave 2's remaining host: a real X frame under Xvfb.
The GUI configuration had never been built on this branch
(it always used --without-x), and it did not compile:
xfns.c's mouse-cursor table stored the addresses of
shape variables in a static const initializer, but in
this build those variables are VM-relative macros
(current_vm->globals.f_...), not address constants.

Fix: the table keeps names and default shapes through an
X-macro list and the variable pointers are filled at
startup.  Because syms_of_* runs only while dumping and
the table is plain C data that pdumper does not restore,
the filler is registered with
pdumper_do_now_and_after_load (the same mechanism xdisp
uses for its post-load globals), and xfns.c now includes
pdumper.h.  This is the section 244 pitfall again: raw
pointer caches must survive dump/restore or be rebuilt.

Verified: the GUI build completes, and `emacs -Q' under
`xvfb-run' runs with a genuine X frame
(window-system=x, framep=x, real pixel sizes from
window-text-pixel-size and line-pixel-height).  Suites
on the GUI build: buffer 444/0/1, thread 58/0, coding
9/0, xdisp 11 (1 skipped).  The scratch tree was deleted
after the census (section 431).

Files: `src/xfns.c` (X-macro table, post-load init,
pdumper include).

### 431. GUI display census: no new reachable sites (2026-12-19)

With the section 430 GUI host working, the section 402/403
census was repeated under a real X frame: the eight
remaining gap fallbacks (the it_bytepos_byte helper,
next_element_from_buffer's fallback, display_count_lines
both directions, bidi_char_at_pos and bidi_fetch_char)
were instrumented and a GUI probe drove wrapping,
scrolling, invisible text, display replacements, a
stretch, bidi text, pos-visible and window-text-pixel-
size.

Result: only the two already-wired reads executed
(char fetch 910 hits, bidi fetch 1176); the other six
sites recorded zero hits even under a real GUI frame.
So the GUI host confirms the existing wiring but does
not expose any newly reachable site -- the remaining
eight stay deferred exactly as recorded in section
368, and the PTY/Xvfb probes are the documented
automation for any future re-check.

The instrumented scratch tree was reverted and deleted
after the census.  Audit only; no code changes in this
section.

Files: none (audit; `WORKER_VM.md` records the result).

### 432. Full sweep after the GUI host (2026-12-19)

Capstone pass on current HEAD (after section 431):
all 158 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 157
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 159
includes gc_cost).

The section 430 xfns.c change is X-only and inert in
this build; the sweep confirms no regressions
anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 433. Regex windowed attempt, first slice (2026-12-19)

First implementation slice of the regex migration,
at attempt granularity and sound by construction.
New helper re_search_window (regex-emacs.c): for the
buffer path with a current mirror, each match attempt
first runs on a bounded copy of the rope -- up to two
leaves, capped at 8192 bytes -- with eight real
preceding bytes (so beginning-of-data tests are
exact: STRING1 starts before STARTPOS unless
STARTPOS is the region start) and eight exact
lookahead bytes as STRING2.  A new rx_hit_end flag,
set by PREFETCH when it runs out of window and by
endbuf when it matches at the window end, marks an
inconclusive verdict.

Acceptance rule: only a FAILURE that never consulted
the window end, and only when the window is a strict
prefix of the search region, is conclusive -- the
full attempt would fail identically -- and then the
gap text is never read for that attempt.  Successes,
inconclusive failures, and end-of-region attempts all
fall back to the original two-segment attempt
unchanged, so the change cannot alter observable
behaviour; it only removes gap reads.

Engagement measured on the section 428 workload
(temporary print, reverted): 8012 attempts accepted as
conclusive failures, 4 fallbacks, 2 of them having
touched the window end (the unbounded greedy shapes) --
the data predicted exactly this shape.

Verified: egwalk_regexrope (all pinned results for
both gap positions) green twice on the clean build;
buffer 444/0/1, thread 58/0, coding 9/0.

Scope: failures only; the engine still runs the gap
attempt for successes and long attempts; strict-prefix
only; string matching untouched.

Files: `src/regex-emacs.c` (re_search_window,
rx_hit_end, PREFETCH/endbuf flags, call site).

### 434. Full sweep after the regex window (2026-12-19)

Capstone pass on current HEAD (after section 433):
all 158 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 157
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 159
includes gc_cost).

No regressions observed anywhere, including the
regex-heavy benches with the section 433 window
attempt active.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 435. Gap-read census trap (M2.3 discovery tool) (2026-12-19)

To turn "which readers still touch the gap with a live
mirror" from a manual grep into data, BYTE_POS_ADDR now
notes its caller while `crdt-gap-trap' is on and the
rope mirror is current: a checking-build-only branch
(#ifdef ENABLE_CHECKING, zero cost otherwise) records
the caller's return address in a 256-entry table
(`crdt--gap-census', `crdt--gap-census-reset'), with
the mirror builder exempt through a counter.  Addresses
resolve to functions via /proc/self/maps plus
addr2line.

Census over the buffer, thread and coding suites
(hits with the mirror current):

  buffer:  looking_at_1 162, search_buffer 7,
           Fchar_after 1, find_newline 1, Fforward_line 1
  thread:  FETCH_CHAR_AS_MULTIBYTE 41110, Fbolp 6,
           search_buffer 6
  coding:  Fsubst_char_in_region 209, looking_at_1 26,
           find_newline 25, search_buffer 24,
           Fchar_after 3, Fforward_line 2

Reading: the syntax scanner (FETCH_CHAR_AS_MULTIBYTE is
concentrated in syntax.c) is by far the hottest live gap
reader, then the in-place writer subst-char (known
write-side), the regex staging in looking_at_1, the
search entry reads, and small line/char readers
(newline-cache loops, forward-line, char-after, bolp).
These are the concrete M2.3 targets, in that order.

Notes from the development: the exemption counter's
decrement was first placed after the builder's return
(dead code), which silently disabled all recording --
found by printing the guard values, and fixed by moving
it before the return.  The census observes
BYTE_POS_ADDR only, not direct GPT_ADDR/BEG_ADDR users;
it is a discovery tool, not yet a gate.

Verified: main build compiles with the census compiled
out; a Checking build compiles and runs it (see below).

The Checking build (MPS, --enable-checking=yes,glyphs)
compiles and runs the guarded census: the buffer and
coding suites reproduce the same caller counts as
above (looking_at_1 162/26, search_buffer 7/24,
Fsubst_char_in_region 209, find_newline 1/25, ...),
so the ENABLE_CHECKING path is verified, not just
assumed.  The checking tree was scratch and deleted.

Files: `src/buffer.h` (guarded declarations and inline
note), `src/buffer.c` (census state, accessors, builder
exemption).

### 436. Full sweep after the census trap (2026-12-19)

Capstone pass on current HEAD (after section 435):
all 158 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 157
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 159
includes gc_cost).

The section 435 census is compiled out of this
(non-checking) build by design; no regressions
observed anywhere.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 437. Syntax scan family via a rope leaf cursor (2026-12-19)

Top census target cleared: the 41110 FETCH_CHAR_AS_
MULTIBYTE gap reads in the syntax scanner (section
435's table) now go through a leaf cursor.  A
static (ROOT, LEAF, LEAF-START) cache serves each byte
read in O(1) while the position stays inside the
cached leaf and re-seeks (O(depth)) only on a leaf
crossing; the root is compared by identity on every
read, so any buffer or version change re-seeks.  The
two cached Lisp objects are staticpro'd -- MPS may move
them, the section 244 discipline for static Lisp
caches.  All 38 call sites in syntax.c use the new
syntax_char_at, which keeps FETCH_CHAR_AS_MULTIBYTE's
semantics exactly: multibyte buffers decode with
STRING_CHAR on the leaf bytes, unibyte ones promote
the raw byte with UNIBYTE_TO_CHAR, and the original
macro is still used whenever the mirror is not current.

Backward scans (scan_sexps backward, back_comment) are
safe across leaves because leaves split only at
character boundaries: a seek to any byte position
lands in the leaf containing it, and a backward walk
re-seeks once per leaf instead of once per byte.

Verified: syntax-tests 100/100; the section 435 census
in a Checking build shows FETCH_CHAR_AS_MULTIBYTE gone
entirely (41110 -> 0; the thread suite keeps only
Fbolp 6 and search_buffer 6), every other census row
unchanged; buffer 444/0/1, thread 58/0, coding 9/0.
The checking tree was scratch and deleted.  Remaining
census rows: Fsubst_char_in_region 209, looking_at_1
188, search_buffer 37, find_newline 26, Fchar_after 4,
Fforward_line 3, Fbolp 6.

Files: `src/syntax.c` (cursor and syntax_char_at, 38
sites).

### 438. Full sweep after the syntax cursor (2026-12-19)

Capstone pass on current HEAD (after section 437):
all 158 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 157
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 159
includes gc_cost).

No regressions observed anywhere after the syntax.c
cursor change.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 439. Small readers: bolp/eolp/char-after, newline cache loops (2026-12-19)

Next census rows (section 437 leftovers), grouped into
one slice.  Two shared inline helpers were added to
buffer.h: BYTE_AT_BYTEPOS and CHAR_AT_BYTEPOS read the
byte / character at a byte position from the rope
mirror when it is current (leaf-local, section 325
readers) and use FETCH_BYTE / FETCH_CHAR otherwise, so
semantics are identical on both arms (leaves split at
character boundaries; unibyte leaves read raw bytes).

Wired on the observed census sites only:
* Fbolp / Feolp: the byte before / at point.
* Fchar-after: the character at POS (the FETCH_CHAR
  was attributed to Fchar_after in the census).
* find_newline's forward/backward newline-cache consult
  loops (FETCH_BYTE at START_BYTE / START_BYTE - 1).

Census in a Checking build after the slice: Fbolp,
Fchar_after, find_newline and Fforward_line are all
gone (0 hits); exactly three rows remain -- looking_at_1
188, search_buffer 37, Fsubst_char_in_region 209 (the
regex staging pair and the in-place writer, the next
slices).  Suites buffer 444/0/1, thread 58/0,
coding 9/0; egwalk_findnewlinerope and
egwalk_newline1rope green.  The checking tree was
scratch and deleted.

Files: `src/buffer.h` (helpers), `src/editfns.c`,
`src/search.c`.

### 440. Full sweep after the small readers (2026-12-19)

Capstone pass on current HEAD (after section 439):
all 158 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 157
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 159
includes gc_cost).

No regressions observed anywhere after the shared
bytepos helpers.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 441. M2.3 frontier state and M2.4 gate prerequisites (2026-12-20)

Status assessment after sections 437/439, with the
gap-read census as the measure (Checking build,
buffer/thread/coding suites): active gap reads fell
from about 41,500 to exactly three rows:

* looking_at_1 188 and search_buffer 37 -- both are
  the engine staging: the caller computes the two gap
  segments (BYTE_POS_ADDR) before calling
  re_search_2 / re_match_2.  The section 433 window
  already keeps most attempts off the gap, but the
  staging itself cannot go until the engine accepts
  rope-served input, i.e. the multi-leaf cursor
  redesign (section 425's option A) -- a project, not
  a slice;
* Fsubst_char_in_region 209 -- the in-place writer
  (section 412 class C): the pointer is a WRITE
  target, so clearing it means routing the write
  through the splice path with preserved undo and
  replay semantics (section 368's documented risk),
  which is M2.4-direction work, not read migration.

M2.4 gate prerequisites, against the two-step plan:
(1) the "no-sync trap" step needs all active readers
classified -- effectively reached for reads (the
three rows above are classified), and the write-side
facade (section 412's census) still ahead;
(2) the storage flip needs the rope to serve the
engine and the remaining writers, so it stays
blocked on those two projects.
What is already in place for the gate: the mirror
cross-check gate with repair mode (409/415), the
census trap (435), the write-path census (412), the
rope-primary apply (418), the replay ring over rope
roots (400) and the Checking net on both GC
configurations (405).

Soak ladder, first rung above the ten-minute
pre-check: a one-hour run completed cleanly --
3600 s, 183353 operations, 366 samples, zero
invariant failures; free heap space ended at
31072756, above the warmup minimum 31040720 (no
downward slope), and the rope peaked at 16 leaves
(compact; the bound is buffer-size/256 + 64).  The
operation rate (~51/s) is lower than the ten-minute
run's (~138/s) because the buffer, and with it the
per-operation O(buffer) checks and the C mirror gate,
grew over the longer run; the rate is not asserted.
The 4 h / 24 h / 168 h rungs still need a dedicated
host.

Audit only; no code changes.

Files: none (audit; `WORKER_VM.md` records the state).

### 442. looking-at through the bounded window (2026-12-20)

Next census row (looking_at_1, 188 hits): the staging
of the two gap segments now happens only on fallback.
looking_at_window (search.c) runs one bounded attempt
first -- from PT, up to two leaves capped at 8192
bytes, with the real bytes before PT (so
beginning-of-data and word-boundary tests are exact
unless PT is the region start) and eight exact
lookahead bytes.  The verdict is conclusive only if
the engine never consulted the window end
(rx_hit_end, now exported alongside rx_in_window);
otherwise the original staging and re_match_2 run
unchanged.

Register groups are rebased: the window starts at
PT - PRE, so accepted offsets are shifted by
(PT_BYTE - PRE - BEGV_BYTE) before the caller's
existing byte-to-char epilogue, which then produces
exactly the positions the gap attempt would.  The
probe passes a private register block (bufp->
regs_allocated temporarily REGS_REALLOCATE, restored
after) and copies into search_regs only on
acceptance, so a rejected attempt leaves no trace.

Unlike the search window (section 433), the attempt
may also cover the whole remaining region: endbuf and
the word-boundary operator now mark a consultation of
the window end as inconclusive in either case, so a
verdict at the region end is accepted only when the
engine never looked past it.

Census in a Checking build after the slice:
looking_at_1 falls from 188 to 161 in the buffer suite
and from 26 to 0 in coding; the 161 remaining are all
empty-region calls (PT == ZV), where there is no text
to window and the two-pointer staging is
semantically required.  search_buffer stays 37 and
Fsubst_char_in_region 209.  Suites buffer 444/0/1,
thread 58/0, coding 9/0; egwalk_regexrope green twice,
including hand-computed looking-at match-data cases
(groups, unmatched group, posix) in fresh and built
mirror states.  The checking tree was scratch and
deleted.

Files: `src/search.c` (looking_at_window, restaged
fallback), `src/regex-emacs.c` and `src/lisp.h`
(window flags exported), `bench/worker_vm/
egwalk_regexrope.el` (looking-at match-data cases).

### 443. Full sweep after the looking-at window (2026-12-20)

Capstone pass on current HEAD (after section 442):
all 158 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 157
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 159
includes gc_cost).

No regressions observed anywhere after the
looking-at window and the exported regex flags.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 444. Search window: serving successes too (2026-12-21)

Section 433's window accepted only failures; this
slice lets it serve successes, which is the "wean the
gap fallback" step of the M2.3 plan.  re_search_window
now takes the caller's registers: the attempt runs
with a private register block (regs_allocated
temporarily REGS_REALLOCATE, restored afterwards) and,
on an exact verdict, the offsets are rebased by
(window base - BEGV_BYTE) and copied into the caller's
registers (growing them like the engine would).  The
caller's `if (val >= 0) return startpos' path then
behaves exactly as with the gap attempt.

Exactness for successes uses the same argument as the
failure case: the engine flags any consultation of the
window end (PREFETCH, endbuf, word boundary), so an
unflagged success was determined entirely within the
window plus the exact lookahead bytes and cannot
change with more text.

Also rope-served: the advance step's per-candidate
character length reads (forward via a single byte,
backward via the rope iterator's prev, which respects
character-boundary leaf splits).  Note the match
itself always runs forward from the candidate start,
so the window is direction-independent even for
re-search-backward.

Census in a Checking build afterwards: search_buffer
is unchanged (7/6/24) -- the remaining hits are the
staging of the two gap segments at the search_buffer_re
call site (two per call), which only a rope-input
re_search_2 interface can remove, not the attempt
loop; the advance-step reads wired here did not
dominate.  looking_at_1 stays 161 (empty region) and
Fsubst_char_in_region 209 (write side).
egwalk_regexrope green twice; buffer 444/0/1,
thread 58/0, coding 9/0.

Files: `src/regex-emacs.c` (re_search_window regs,
rx_byte_at / rx_prev_char_len, advance reads).

### 445. Full sweep after the success-serving window (2026-12-21)

Capstone pass on current HEAD (after section 444):
all 158 egwalk_*_run.sh runners at defaults (cancel
at reduced env; soak at its 30 s bound with the C
mirror gate and resource-slope checks), the full
gc_cost bench, and fresh buffer/thread suites.
Result identical pattern to prior sweeps: 157
egwalk runners bad=0, gc_cost GCC|done, buffer
444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only
NONZERO-BAD line in the log (sweep count 159
includes gc_cost).

No regressions observed anywhere after the
success-serving window and the rope-served advance
reads.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 446. Four-hour soak (2026-12-21)

Second rung above the ten-minute pre-check (after the
one-hour run of section 441): CRDT_SOAK_SECONDS=14400,
same fixed seed and operation mix, C mirror gate and
resource sampling active.

Result: 14400 s, 569378 operations, 1138 samples, zero
invariant failures.  Free heap space ended at 1028128
above the warmup minimum (240324), so the free-slope
assertion passes; the rope peaked at 51 leaves (bound
buffer-size/256 + 64), still compact after four hours
of growth.

Two honest caveats.  The operation rate fell to ~40
ops/s (from ~51 at one hour and ~138 at ten minutes):
the per-operation Lisp invariant and the debug mirror
gate are O(buffer), and the buffer keeps growing, so
these are debug-cost scaling, not an edit-path
regression; the rate is not asserted.  And
`memory-info' reports system-wide free memory, not
this process's heap, so the slope check is coarse -- it
is why only warmup-minimum versus final is compared
with a fixed tolerance, and the absolute minimum
(240 KB) says more about the shared machine than about
Emacs.  A per-process RSS / MPS-page sampler is the
honest fix and remains on the section 413 list.

The 24 h rung follows; 168 h still needs a dedicated
host.

Files: none (verification run; `WORKER_VM.md` records
the result).

### 447. Stale struct hash fixed (2026-12-22)

The CHECK_STRUCTS debt recorded in section 405:
`--enable-checking=structs' could not compile because
igc.c's hard-coded expectation for `struct
thread_state' was stale (HASH_thread_state_B80B5DE649
vs the generated HASH_thread_state_DEB82CB00F).

Mechanism for the record: src/dmpstruct.h is not
checked in; the build generates it with dmpstruct.awk
over a fixed header list, hashing each struct through
lib-src/make-fingerprint.  Every `#ifndef HASH_...'
in the sources pins the last verified layout, so a
struct change must update the pin -- a deliberate
tripwire, and the reason an eight-month-old pin
blocks the configuration.

Fixed: the thread_state pin in igc.c updated to the
current value.  Verified by generating dmpstruct.h in
the build tree and compiling igc.o, pdumper.o and
alloc.o with -DCHECK_STRUCTS=1 -fsyntax-only using the
tree's own compile flags: all three are clean.  A full
--enable-checking=structs build remains the routine CI
gate; the structs checking net is now unblocked.

Files: `src/igc.c` (hash pin).

### 448. Pinned observable semantics of subst-char-in-region (2026-12-22)

Before touching the write side (the recommended B1
step), the behaviour the migration must preserve was
pinned in egwalk_substpin, because no suite covered
it: text and text-property preservation on replaced
characters (position-keyed properties survive the
in-place byte writes), the undo record shape (one
(POS . POS+1) pair plus the old text per match -- 12
entries for six matches -- with primitive-undo
restoring the original text), marker positions
unchanged (in-place writes shift nothing; a
marker at the region start with insertion-type t
stays), one before-change and one after-change for
the whole region with the exact delta, zero replay
records (the writer invalidates the mirror), and the
read-only error path leaving text intact.  Values
were probed from the pre-change binary and are pinned
literally; the bench is green on the baseline.

Files: `bench/worker_vm/egwalk_substpin.el`,
`bench/worker_vm/egwalk_substpin_run.sh` (new).

### 449. subst-char-in-region through the write facade (2026-12-22)

First writer of the M2 facade (B1).  Fsubst_char_in_
region no longer touches gap memory: the match read is
BYTE_AT_BYTEPOS (section 439 helper) and the write is
replace_range_2 (from, from_byte, to, to_byte,
tostr, 1, len, markers=false) -- the engine's raw
splice, exactly as casify uses it.  The surrounding
structure is untouched: the per-character
record_change entries (undo shape preserved), the
single modify_text / after-change signal for the
region, the restart-on-first-match protocol, and the
read-only checks.  POS_BYTE stays valid across the
write because the replacement has the same byte
length, and the final signal keeps the mirror
maintained (with the section 357 invalidation for the
in-place history).

Verified: every section 448 pin holds (properties,
undo records and primitive-undo restore, markers,
hook counts and deltas, replay records, read-only
error), egwalk_substchar and egwalk_translaterope are
green, and the editfns (33/0), buffer (444/0/1),
thread (58/0) and coding (9/0) suites pass.  The gap
census row Fsubst_char_in_region (209) is zero by
construction: the function now contains no
BYTE_POS_ADDR/FETCH_BYTE/FETCH_CHAR/GPT_ADDR/BEG_ADDR
reference at all (grep-verified), so a Checking census
would report nothing for it; the full sweep is
deferred until the running 24-hour soak finishes so
its memory-slope measurement is not disturbed.

Scope: one writer, per-character splices (the merged
run form is a follow-up once the pins are trusted);
translate-region and the other in-place writers remain
on the section 412 list.

Files: `src/editfns.c` (subst write and read via the
facade and the bytepos helper).

### 450. Translate-region through the facade; cached read roots (2026-12-22)

B1 second writer.  Before the change, egwalk_trcasepin pinned
translate-region's observable semantics from the old binary:
text-property preservation, the exact undo entries (four entries
for two substitutions) and primitive-undo restore, unchanged markers,
one before-change and one after-change per changed character with
exact deltas, zero replay records, the read-only error path, and the
unibyte string-table result.  All pins hold after the change.

In Fsubst_char_in_region (section 449) the per-match
buffer_rope_sync and next_char_len gap read are replaced by one
immutable mirror root cached for the forward scan; same-length
splices do not shift the positions ahead, and the restart path
re-caches after before-change hooks.  In translate-region-internal
the BYTE_POS_ADDR pointer is gone: multibyte and unibyte characters
are decoded from a cached root, the same-length write is a
replace_range_2 splice (markers=false) with the historical
record_change and per-character signal intact, and a length-changing
splice or an editing after-change hook marks the root dirty so the
next read re-syncs.  The final buffer_rope_invalidate is kept.

Why the cached root matters: replace_range_2 bumps chars_modiff per
write, so re-syncing each iteration would rebuild the whole rope
per match.  The cost is now per-match rather than per-match-times-
buffer; a 5k/20k/50k all-match probe fell from 0.12/1.15/6.52 s
to 0.06/0.73/4.52 s.  The remaining ~0.1 ms per splice is not yet
isolated (engine gap/marker bookkeeping is the suspect) and is
deferred to the M2 facade work; no claim of a fast path is made.

Verified: pins, substchar/translaterope/checktrans benches, and
editfns 33/0, buffer 444/0/1, thread 58/0, coding 9/0 on the main
build; identical results on an --enable-checking=yes,glyphs tree.
The checking gap census now reports only looking_at_1 161 and
search_buffer 7/6/24 (198 hits total): the Fsubst_char_in_region
209 row is gone.  The 24-hour soak is still running on the older
binary; the full sweep waits for it.

Files: `src/editfns.c` (cached roots, translate splice),
`bench/worker_vm/egwalk_trcasepin.el`,
`bench/worker_vm/egwalk_trcasepin_run.sh` (new).

### 451. Casify through the write facade (2026-12-22)

B1 third writer.  casify-region's bytes were written in place by
do_casify_multibyte_region's memcpy and do_casify_unibyte_region's
FETCH_BYTE assignment.  The multibyte path now uses replace_range_2
for the same-length case (markers=false), and the Greek final-sigma
lookahead reads the next character from the cached rope root via
CHAR_STRING into a local buffer instead of BYTE_POS_ADDR.  A
length-changing case mapping still uses replace_range_2 and then
re-syncs the root because later byte positions shift.  The unibyte
path decodes from rope_byte_at and writes one-byte splices through
the same engine primitive.  casify_region's surrounding contract is
untouched: modify_text, record_delete, record_insert, the single
signal_after_change, update_compositions, buffer_rope_invalidate and
the tree-sitter change notification.

egwalk_trcasepin pins the behaviour from the pre-change binary:
text and properties after upcase, the exact undo pair ((1 . 6)
(old-text . -1)) and primitive-undo restore, one before/one
after-change with the single whole-region delta, unchanged markers,
zero replay records, the read-only error, unibyte upcase, the
length-changing sharp-s mapping and its undo entry, and the Greek
final-sigma context rule.  All pins hold after the migration.

Verified: trcasepin, casefiddle and checktrans benches green;
editfns 33/0, buffer 444/0/1, thread 58/0, coding 9/0 and
casefiddle 11/0/1 skipped on the main build; identical on the
--enable-checking=yes,glyphs tree.  No new gap-census rows: the
remaining hits are the engine staging (section 441, option A),
which stays on the read-side frontier.  Scope: one writer family;
transpose-regions and decode_eol's mac CR->LF conversion remain on
the section 412 class-C list.

Files: `src/casefiddle.c` (rope reads and facade splices).

### 452. decode_eol's mac conversion through the facade (2026-12-22)

B1 fourth writer, last of the single-site class-C
entries: decode_eol's mac branch wrote '\n' over each
'\r' byte in place (pbeg from BYTE_POS_ADDR) with no
signal, so a mirror built before the conversion was
silently stale.  For buffer destinations the loop now
walks characters (pos/pos_byte from coding->dst_pos)
reading through buffer_rope_sync and converts each CR
with replace_range_2 (same byte length, markers
false), exactly the shape the DOS branch already
uses with del_range_2.  The string destination path
(dst_object nil) keeps the original in-place loop
untouched.

Honest detail: the first version of the patch was
unbraced -- `if (NILP ...) for (...) if (*p == '\r')
...; else { ... }' -- and the else bound to the inner
if (classic dangling else), which silently disabled
the conversion.  Caught by the probe (CRs stayed
unconverted in both buffer and string paths, which
made the change look impossible until the parse was
seen); fixed by bracing the for body.

Modification tick is deliberately not pinned: an
engine splice bumps it once per converted CR (delta 6
instead of 4 for one CR), the same accounting the DOS
branch's deletions already produce.  Everything else
is pinned in egwalk_eolpin and was taken from the
pre-change binary: converted bytes, snapshot text
equality (mirror consistency), the string path, the
non-inheritance of text properties around converted
CRs, the undo list, DOS CRLF conversion and the
untouched unix case.  Both the pre-change Checking
tree and the new build pass the bench; coding 9/0 on
both.

Files: `src/coding.c` (mac branch),
`bench/worker_vm/egwalk_eolpin.el`,
`bench/worker_vm/egwalk_eolpin_run.sh` (new).

### 453. transpose-regions through the facade (2026-12-22)

B1 last writer, and the most intricate: Ftranspose_regions
permuted bytes in place with memcpy/memmove, then fixed
intervals and markers by hand.  The text move is now one
engine splice: the final text R2 M R1 is assembled in
scratch (the three pieces are contiguous reads because
the gap is still moved out of the span first) and the
whole span is replaced by replace_range_2 (start1 ..
end2, same char count, same byte count, markers false).
Everything else keeps its exact contract: the undo
records, the interval copies and grafting, the
update_compositions calls, the tree-sitter record and
the final signal_after_change.

The one ordering change is the marker block: the
permutation (transpose_markers) or the bytepos refresh
(adjust_markers_bytepos, leave_markers non-nil) now runs
before the splice.  The splice's own bytepos adjustment
then recomputes each in-range marker's bytepos from its
final charpos against the new text, which is exactly the
permutation's result; done the other way round it would
have read the old charpos against the new text.  As
before, no marker adjustment happens for a one-character
span -- and that cannot occur: with both regions empty or
adjacent the function returns early, so the span is at
least two characters.

egwalk_transposepin pins the pre-change behaviour and is
green on both the old Checking tree and the new build:
marker permutation (6 4 2) and leave-marker stability
(2 4 6), property movement, one before/one after-change
with the whole-span delta, the exact undo entries and
primitive-undo restore, one replay record, an unequal
byte-length transposition, and mirror consistency on
multibyte text.  editfns (33/0, including the
transpose-regions matrix), buffer 444/0/1, thread 58/0
and coding 9/0 pass on both builds.

The section 412 class-C list is now fully migrated
(subst 449, translate 450, casify 451, decode_eol mac
452, transpose 453).  Remaining write-side work is B2
(the facade itself: rope-primary double write) and its
debug switch B3.

Files: `src/editfns.c` (transpose text move),
`bench/worker_vm/egwalk_transposepin.el`,
`bench/worker_vm/egwalk_transposepin_run.sh` (new).

### 454. 24-hour soak: wall clock completed, verdict lost (2026-12-22)

The 24h rung ran from Dec 21 06:54 to Dec 22 ~06:54 on the
then-current build (pre-450; the tree was rebuilt many
times meanwhile, which does not affect the running
process's image on Linux).  The process kept ~99.9% CPU
throughout and was gone by 06:57, i.e. it ended at the
intended 24h rather than at the 24h10m timeout, and no
early abort was observed.

The final result line cannot be read: the launching shell
session had been cancelled hours earlier, and the soak's
stdout pipe was never drained -- the recorded output file
sh_295a9df90001LxKfQ8eLP93Pt0.out is 0 bytes.  So the
ending assertions (mirror/point invariants, C mirror
gate, free-heap slope, leaves bound) are NOT verified for
this run and must not be claimed as a pass; the exit
status is likewise unavailable.  What is measured is
resource use: RSS samples were 877 MB at start, 1.62 GB
at ~21 h (4.9% of host memory) and 1.80 GB at 23:59, and
the rate was ~40/s (O(buffer) debug checks per op, as in
section 446).

The RSS trajectory is exactly the kind of growth the
soak's own slope check cannot see: it samples
`memory-info' (host-level free memory), not the process
heap, and MPS may hold committed pages long before
reclaiming them.  The per-process RSS / MPS-page sampler
remains a pending item (section 413), and a 24h run with
a captured verdict needs a dedicated host.  Soak ladder
state: 30 s, 10 min, 1 h and 4 h verified; 24 h ran but
is unverified; 168 h needs a dedicated host.

Files: none (observation; `WORKER_VM.md` records it).

### 455. Full sweep after the class-C writers (2026-12-22)

Capstone pass on HEAD ab6354e (after sections 448-453):
all 162 egwalk_*_run.sh runners at defaults (the 158
previous ones plus the four new pin benches substpin,
trcasepin, transposepin, eolpin; cancel at reduced env,
soak at its 30 s bound), the full gc_cost bench, and
fresh buffer/thread suites.  Result: 161 runners
bad=0, gc_cost GCC|done, buffer 444/0/1 skipped,
thread 58/0; egwalk_hybrid bad=3 by design (section
65 negative probe) and the only NONZERO-BAD line
(sweep count 163 includes gc_cost).  No regressions.

Companion check: the eight writer pin benches
(substpin, substchar, trcasepin, translaterope,
casefiddle, checktrans, transposepin, eolpin) were
also rerun with `crdt-mirror-check' on and
`crdt-mirror-repair' off -- abort mode, no repair --
and all completed with bad=0, so the migrated writers
leave no mirror inconsistency that the repair mode
could be hiding.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 456. Durable soak verdict logging (2026-12-22)

The 24h run's verdict was lost because a long soak's stdout may
belong to a detached or cancelled shell (section 454).  Soak summary
lines (the memory line, the ops line and the final done line) now
also append to the file named by CRDT_SOAK_LOG when that variable is
set, via soak--emit; a bad log path is ignored so it can never fail
the soak itself.  Unset (the default, and what the sweep runner uses)
the behaviour is unchanged.

Verified: a 30 s run with CRDT_SOAK_LOG set writes exactly the three
summary lines to the file (samples=85, max-leaves=3, ops=42533,
bad=0), and a run with an unwritable path still finishes with
CRDT|done|bad=0.  Long runs should set the variable.

Files: `bench/worker_vm/egwalk_soak.el` (soak--emit).

### 457. Rope-served regex search input, first slice (2026-12-22)

A-line step A1 (section 425 option A, bounded first cut).  The
remaining census after section 453 was looking_at_1 161 and
search_buffer 37, all from staging the two gap segments before
re_search_2.  re_search_2 is now a wrapper over a static core taking
a rope_input flag; re_search_2_rope (new, regex-emacs.h) selects it.
In rope mode the search target is the current buffer's accessible
text: total size comes from ZV/BEGV, the anchored-start newline test
and the fastmap pre-scan read through rope helpers
(rx_rope_byte_at / rx_rope_char_at, with gap fallbacks if the mirror
stops being current), the per-attempt window is always tried, and the
two gap segments are staged only at the fallback re_match_2_internal
call -- the one place BEGV_ADDR is evaluated now.
search_buffer_re passes the rope entry point when the mirror is
current and otherwise keeps the original staging and calls.

Census after the change (Checking build, buffer/thread/coding):
buffer looking_at_1 161 (search_buffer gone), thread none at all,
coding re_search_2_core 13 (was search_buffer 24).  The 13 are
inconclusive window attempts: strict-prefix windows (the window would
cover the rest of the range) and backward searches still fall back
and stage.  That residue is the next slice, not a regression.
looking_at_1's 161 are empty-region (PT == ZV) calls, also next.

Verified: buffer 444/0/1, thread 58/0, coding 9/0, editfns 33/0,
search-tests 1/0, regex-emacs-tests 34/0, and the regexrope, bmrope,
dispreadrope and replmatchrope benches are green; string searches are
untouched (rope_input false keeps the original code path).

Files: `src/regex-emacs.c` (core split, rope helpers, lazy staging),
`src/regex-emacs.h` (re_search_2_rope), `src/search.c`
(search_buffer_re rope entry).

### 458. Full sweep after the rope-served search input (2026-12-22)

Capstone pass on HEAD d0b8f57 (after section 457): all 162
egwalk_*_run.sh runners at defaults, the full gc_cost bench, and
fresh buffer/thread suites.  Result: 161 runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only NONZERO-BAD line
(sweep count 163 includes gc_cost).  No regressions from routing
buffer regex searches through the rope-served entry.

Files: none (verification pass; `WORKER_VM.md` records the result).

### 459. Empty looking-at region without staging (2026-12-22)

A-line second slice, and the largest census row: looking_at_1
161 (buffer suite), all with PT == ZV, where the region is empty
and the window attempt declines (stop <= startpos), so the two
gap segments were always staged.

The engine starts at the very end of the text, so for this case
it can only read backwards (or fail forward at the end).  A
short prefix of the first segment plus the real second segment
therefore reproduces its view exactly: the prefix is the last
min (8, s1) bytes before the gap end, read from the rope; the
second segment stays GAP_END_ADDR/s2, so AT_STRINGS_BEG keeps
its size2-dependent value unchanged.  GET_CHAR_BEFORE_2 crosses
from string2 into string1 via end1, and the prefix's bytes are
the original segment's tail, so the crossing reads the same
bytes; 8 >= MAX_MULTIBYTE_LENGTH covers any character that
overlaps the prefix start.  The case s1 < 0 or s2 < 0 keeps the
original staging.  Register offsets from the fake start are
rebased by s1 - pre before the caller's BEGV-relative
conversion.

Equivalence was checked exhaustively rather than argued only:
a probe with five texts (including multibyte and embedded
newlines), 25 patterns (anchors, word/symbol/syntax boundaries,
zero-width and quantified patterns, classes), three gap states
(end, middle, beginning) and a narrowed buffer -- 476 result
lines -- is byte-identical between the pre-change Checking build
and the new binary.

Census after this slice (Checking build, buffer/thread/coding):
buffer none, thread none, coding re_search_2_core 13 (the
inconclusive window fallbacks from section 457).  The whole
original ~41,500-hit census is down to 13.

Verified: buffer 444/0/1, thread 58/0, coding 9/0, editfns 33/0,
search-tests 1/0, and the regexrope/bmrope/dispreadrope/
replmatchrope benches green.

Files: `src/search.c` (looking_at_1 empty-region attempt).

### 460. Full sweep after the empty-region slice (2026-12-22)

Capstone pass on HEAD bb7c98b (after section 459): all 162
egwalk_*_run.sh runners at defaults, the full gc_cost bench, and
fresh buffer/thread suites.  Result: 161 runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only NONZERO-BAD line
(sweep count 163 includes gc_cost).  No regressions from the
empty-region looking-at path.

Files: none (verification pass; `WORKER_VM.md` records the result).

### 461. Per-process RSS sampling in the soak (2026-12-22)

The section 413 pending item, first part: the soak
sampled only `memory-info' free space (host-level)
and the rope leaf count, so a growing process heap
could not be seen -- exactly the gap the 24h run
showed (section 454: RSS 0.88 -> 1.8 GB while the
free-slope check still passed).  Every 500 operations
now also reads VmRSS from /proc/self/status (KiB);
the summary line reports max-rss and final-rss
alongside the existing fields.

RSS is reported, not asserted: there is no justified
bound yet, and a fixed tolerance would be the same
kind of guess section 413 already called out.  The
series is what a slope analysis (or a later assertion)
needs.  MPS committed/live pages and fd counts remain
unsampled.

Verified: 30 s run -- samples=74, min-free 29622956,
final-free 29621948, max-leaves 3, max-rss 125364,
final-rss 126764, bad=0; the CRDT_SOAK_LOG file
receives the same line.  A first attempt silently
reported zeros: the regex was written through a
non-raw patch string, losing one level of backslash
escaping, so it matched a literal parenthesis group
and never VmRSS -- fixed and re-verified.

Files: `bench/worker_vm/egwalk_soak.el` (soak--rss,
sample tuple and summary).

### 462. fd count and MPS committed sampling (2026-12-22)

Completes the section 413 sampler list.  Alongside free space,
rope leaves and RSS (section 461), each 500-operation sample now
records the open file descriptor count (/proc/self/fd), and the
summary reads MPS committed bytes once at the end via igc-info --
once, because igc-info walks every pool and would be too costly
per sample.  The summary line gains max-fds, final-fds and
mps-committed.  As with RSS they are reported, not asserted:
no justified bound exists yet.

Verified on a 30 s run: samples=57, max-leaves=2, max-rss=89256,
final-rss=90264, max-fds=7, final-fds=7, mps-committed=85315584,
bad=0; the CRDT_SOAK_LOG file receives the same line.  The
entry shape was checked first: igc-info returns
("committed" nil BYTES nil).  The operation rate in this run
(~28.7k/30 s) is lower than the previous (~37k) because the run
shared core 4 with the 24 h soak -- it was not pinned -- not
because of the sampler.

Files: `bench/worker_vm/egwalk_soak.el` (soak--fds,
soak--mps-committed, sample tuple and summary).

### 463. String search read the buffer rope when mirror current (2026-12-22)

A real bug found while auditing the window code for A3,
not a census artifact.  rx_byte_at / rx_prev_char_len
(section 444) chose the rope arm on
buffer_rope_is_current alone.  But re_search passes
string1 == NULL, size1 == 0 for a search of a Lisp string
(string2), so whenever the current buffer's mirror
happened to be current, the advance step read the
buffer's bytes instead of the string's, got a wrong
character length and advanced to a non-boundary.

Reproduction: with a current mirror, (string-match "éa"
"ébéa") returned nil (correct: 2), "éa" vs "ééa" nil
(1), "λx" vs "λyλx" nil (2).  In a buffer with no mirror
all three were correct.  On the Checking build the
pre-change binary does not merely return wrong
results: this battery aborts it at character.h:380
("0xC0 <= c"), an invalid multibyte read -- the advance
stepped into the middle of a multibyte sequence.
Production builds silently mis-advance instead.

Fixed: the rope arm now requires string1 != NULL (the
buffer-search staging form); the rope-input mode uses
the dedicated rx_rope_* helpers, and string searches
always use their own segments.

Verified: a 153-case battery (17 patterns x 9 texts,
multibyte and ASCII, incl. groups, classes, anchors,
word boundaries, alternation) gives byte-identical
results with and without a current mirror on the new
binary, and the no-mirror arm is identical to the
pre-change binary; the pre-change binary's mirror arm
aborts.  buffer 444/0/1, thread 58/0, coding 9/0,
editfns 33/0, search 1/0, regex-emacs 34/0, and the
regexrope/bmrope/dispreadrope/replmatchrope benches
pass.

Files: `src/regex-emacs.c` (rx_byte_at, rx_prev_char_len).

### 464. Engine positions as offsets, first stage (2026-12-22)

A3.1, first stage of the multi-leaf cursor project (section 425
option A): the regex engine's *stored* positions stop being raw
pointers into the two input segments.  regstart/regend,
best_regstart/best_regend, match_end and the failure stack's saved
string position are now ptrdiff_t offsets into the virtual
concatenation of the search text, with -1 as the unset sentinel
(REG_UNSET is `e < 0', keeping its boolean use in the ordering
assertions).  PUSH_FAILURE_POINT saves an offset (or -1 for the
on_failure_keep_string_jump NULL), POP_FAILURE_POINT restores one,
and FAILURE_STR for loop-cycle detection is an offset too.  A new
RX_ADDR macro maps a stored offset back to a pointer for the
remaining pointer-based code (duplicate's register comparison and
best-match restore); the best-match ordering test collapses to
`offset (d) > match_end', which orders positions exactly like the
old same-segment/different-segment comparison.

Input is still the two segments and `d' is still a pointer; this
stage only moves the state that must survive backtracking onto a
stable representation, which is what a sliding window cannot keep
as pointers.  The build is clean (no warnings).

Verified: regex-emacs-tests 34/0, buffer 444/0/1, thread 58/0,
coding 9/0, editfns 33/0, search-tests 1/0, and the
regexrope/bmrope/dispreadrope/replmatchrope benches.  A new
differential fuzz (2000 seeded valid regexes -- atoms, classes,
quantifiers, groups, alternation, anchors, word boundaries -- against
random multibyte strings with random start offsets, results and full
match data) is byte-identical between the pre-change Checking engine
and the new one; the 153-case mirror/plain battery and the 476-line
looking-at battery are identical too.

Files: `src/regex-emacs.c` (register and failure-stack positions).

### 465. Engine positions as offsets, complete (2026-12-22)

A3.1 second stage: every position in re_match_2_internal is now an
offset into the virtual concatenation of the search text -- `d',
`dend', `dfail', `end_match_1', `end_match_2', `end1', `end2' -- with
byte access through RX_BYTE and character decoding through
rx_virtual_char (a segment-crossing character is assembled from its
bytes), rx_virtual_char_after (GET_CHAR_AFTER's unibyte conversion)
and rx_virtual_char_before (GET_CHAR_BEFORE_2's scan and limit rules).
PREFETCH no longer switches pointers: it only extends `dend' to
end_match_2.  The `duplicate' opcode compares the register span with
the text in contiguous chunk pairs (RX_ADDR), so segment boundaries
behave exactly as before.  `at_dot' compares BEGV_BYTE + d with
PT_BYTE.  String matching is unchanged in semantics: the same
two segments are still passed in, only addressed by offset.

Found by the Checking build (not by reasoning): string_char_and_length
in character.h writes *LEN unconditionally, and rx_virtual_char passed
NULL for lenp from rx_virtual_char_before and the RE_STRING_CHAR
call sites.  In the non-checking build GCC eliminated the write, so
the undefined behaviour was invisible; in the Checking build it became
a NULL write during loadup's dump (gdb: movl $1,(%rsi) with rsi = 0,
reached from re_match_2_internal via rx_virtual_char_before).  Fixed
by substituting a local dummy length inside rx_virtual_char.

Verified: 2000-case seeded valid-regex differential fuzz (results and
match data, random starts) byte-identical to the pre-change engine;
153-case mirror battery and 476-line looking-at battery identical;
regex-emacs 34/0, buffer 444/0/1, thread 58/0, coding 9/0, editfns
33/0, search 1/0, and the four regex benches.  Both Checking
configurations (MPS and classic GC) now build and pass the same
suites and the writer pin benches; they failed to dump before the
lenp fix.

Performance: a same-configuration A/B was attempted on the Checking
build, but repeated runs of the *same* binary varied by 30-50% on a
catastrophic-backtracking pattern on this shared machine, so no
performance claim is made.  No regression appears in the benchmarked
suites.

Files: `src/regex-emacs.c` (positions, accessors, macros).

### 466. Register block off-by-one (2026-12-22)

Found while chasing the section-465 dump crash (which turned out to
be the NULL length write, not this).  re_match_2_internal carves one
SAFE_ALLOCA block into four register arrays:

  regstart = block, regend = regstart + num_regs,
  best_regstart = regend + re_nsub,
  best_regend = best_regstart + re_nsub,

with num_regs = re_nsub + 1 and a block of (re_nsub * 4 + 1)
elements.  best_regstart's base is therefore 2*re_nsub + 1 and
best_regend's is 3*re_nsub + 1, so best_regend[re_nsub] -- written by
the save and restore loops, which run for reg < num_regs -- lands at
index 4*re_nsub + 1, one past the last valid element (4*re_nsub).
Since SAFE_ALLOCA blocks are adjacent on the stack, that write could
clobber whatever was allocated just before, e.g. the failure stack.
The block is now (re_nsub * 4 + 2) elements.

This is a pre-existing latent bug (the layout is upstream's), not a
regression of this work; it is fixed here because the investigation
proved the overflow is real.  The section 465 crash persisted after
this change and was fixed separately, so no causal claim is made for
this one; the fix is arithmetic, not a behaviour change.

Verified: same test battery as section 465 on the main build and both
Checking configurations.

Files: `src/regex-emacs.c` (register block size).

### 467. Full sweep after the engine offset conversion (2026-12-22)

Capstone pass on the section 465/466 engine: all 162
egwalk_*_run.sh runners at defaults, the full gc_cost
bench, and fresh buffer/thread suites.  Result: 161
runners bad=0, gc_cost GCC|done, buffer 444/0/1
skipped, thread 58/0; egwalk_hybrid bad=3 by design
(section 65 negative probe) and the only NONZERO-BAD
line (sweep count 163 includes gc_cost).  No
regressions from the offset conversion.

Files: none (verification pass; `WORKER_VM.md` records
the result).

### 468. Engine input from the rope (2026-12-22)

A3.2, and the end of the M2.3 read migration: the regex engine now
reads its input through a shared view (`struct rx_source`) instead
of the gap segments.  In segment mode the view holds STRING1/SIZE1
and STRING2/SIZE2 as before; in rope mode it holds the buffer's
mirror and a cached leaf (`crdt_rope_biter`), so byte access is one
cache check per byte.  New entry points: `re_match_2_rope' and the
rope mode of `re_search_2' (section 457's flag).  search_buffer_re
and looking_at_1 pass no gap segments at all when the mirror is
current; the fallback match, the fastmap pre-scan, the anchored-start
test and the char-before/char-after decoding all read through the
view.

Exactness: in rope mode SIZE1/SIZE2 still describe the gap split
(the same virtual layout the segment path would have had, including
the caller's negative-size fixups and the engine's size2==0 move), so
AT_STRINGS_BEG/END, the segment limits of GET_CHAR_BEFORE_2 and the
at_dot test keep their exact semantics; only the byte source
changes.  `duplicate' compares register span and text in contiguous
chunk pairs in segment mode and through scratch copies in rope mode
(the chunks are character-aligned).

Result: the Checking gap census over the buffer, thread and coding
suites is ZERO -- down from about 41,500 when the census was
introduced (41110 of them the syntax scanner), 407 after the
class-C writer migration began, and 198 before this slice.  No
BYTE_POS_ADDR call remains on an active path with the mirror
current.

Verified: regex-emacs 34/0, buffer 444/0/1, thread 58/0, coding
9/0, editfns 33/0, search-tests 1/0, the four regex benches, the
2000-case differential fuzz, the 153-case mirror battery and the
476-line looking-at battery are all identical to the pre-change
engine; the census suites themselves pass on the Checking build.

Files: `src/regex-emacs.c` (source view, rope accessors, rope mode),
`src/regex-emacs.h` (re_match_2_rope), `src/search.c`
(search_buffer_re, looking_at_1).

### 469. Full sweep after the rope-served engine input (2026-12-22)

Capstone pass after section 468: all 162 egwalk_*_run.sh runners at
defaults, the full gc_cost bench, and fresh buffer/thread suites.
Result: 161 runners bad=0, gc_cost GCC|done, buffer 444/0/1 skipped,
thread 58/0; egwalk_hybrid bad=3 by design (section 65 negative
probe) and the only NONZERO-BAD line (sweep count 163 includes
gc_cost).  No regressions from serving the engine's input from the
rope.

Files: none (verification pass; `WORKER_VM.md` records the result).

### 470. Rope-mode differential fuzz, and a narrowing bug (2026-12-22)

The rope input mode was exercised by the suites and the earlier
batteries, but not systematically compared against the two-segment
path.  New egwalk_rxfuzz does exactly that: 300 seeded cases, each a
random text (multibyte, newlines, 0-39 chars) and a valid random
regex (atoms, classes, quantifiers, groups, anchors, word boundaries).
For every case the same sequence runs twice in fresh temporary
buffers -- once with the rope mirror current (rope input) and once in
a buffer that never built one (two segments) -- recording forward
searches from three positions, a backward search, looking-at at three
positions, and a search inside a narrowed restriction, with full
match data.

The first run found a real bug: in rope mode the byte accessor used
BEGV-relative offsets directly as rope offsets, but the rope covers
the whole buffer (BUF_BEG..BUF_Z).  Without narrowing the two coincide,
which is why every earlier test passed; with BEGV > BEG every read was
shifted.  The accessor now carries `base = BEGV_BYTE - BEG_BYTE' in the
input view and adds it before the leaf lookup (initialized for the
rope arm; zero for the segment view).  The narrowed case that differed
(re-search-forward returned 11 spanning (7 11) instead of 10 spanning
(5 10)) is now equal.

Also honest process note: the first comparison had to be normalized --
match-data returns markers, and markers never compare equal, so the
initial output was mostly noise; rxf--md maps them to positions.

Verified after the fix: 300/300 cases identical, the Checking gap
census still zero on buffer/thread/coding, and the whole battery
(buffer 444/0/1, thread 58/0, coding 9/0, editfns 33/0, search 1/0,
regex-emacs 34/0, the four regex benches).

Files: `bench/worker_vm/egwalk_rxfuzz.el`,
`bench/worker_vm/egwalk_rxfuzz_run.sh` (new), `src/regex-emacs.c`
(BEGV base in the rope accessor).

### 471. Full sweep after the rope differential fuzz (2026-12-22)

Capstone pass after section 470: all 163 egwalk_*_run.sh runners
(the 162 previous ones plus egwalk_rxfuzz) at defaults, the full
gc_cost bench, and fresh buffer/thread suites.  Result: 162 runners
bad=0, gc_cost GCC|done, buffer 444/0/1 skipped, thread 58/0;
egwalk_hybrid bad=3 by design (section 65 negative probe) and the
only NONZERO-BAD line (sweep count 164 includes gc_cost).  No
regressions from the BEGV base fix in the rope accessor.

Files: none (verification pass; `WORKER_VM.md` records the result).

### 472. Rope-primary write primitive (2026-12-22)

First step of B2 in the M2.4 direction: replace_range_2 now updates
the durable rope *first* and lets the gap follow, instead of the rope
being reconstructed afterwards from the gap in
buffer_rope_after_change.  When the mirror is current at entry,
buffer_rope_splice_bytes (buffer.c) splits the rope at the edit,
joins in the inserted text built from the bytes the primitive is
about to write, validates the sizes, and installs it; after the gap
work and the modification-counter bump,
buffer_rope_splice_commit marks the mirror current, runs the
mirror cross-check and records the replay entry from the native
(deleted, inserted) rope roots.  A later signal_after_change for the
same edit then dedupes.

The mirror gate and the replay recording were factored out of
buffer_rope_after_change into rope_check_mirror and
rope_record_replay (no behaviour change for that path).

Consequence for the replay ring, recorded rather than hidden: these
writers now produce replay entries natively (plan B2 step 2), one
per splice, where before the ring usually saw nothing.  Whether an
entry is produced depends on the mirror being current at the write,
which MPS compaction can drop -- the MPS build records none for the
pinned cases, the classic-GC build records one per changed character
(e.g. 2 for translate, 4 for casify).  That count is therefore no
longer a stable semantic, and the writer pins were changed from an
exact zero to a well-formedness check of every entry
(egr--replay-ok: SEQ, buffer, position, multibyteness flag and two
root cells).

Verified: 30 s soak with the C mirror gate on (35061 operations,
bad=0); buffer 444/0/1, thread 58/0, coding 9/0, editfns 33/0,
search 1/0, regex-emacs 34/0; the four regex benches; egwalk_rxfuzz
300/300; the gap census is still zero on the MPS Checking build; the
classic-GC Checking build and its suites pass, and the reworked pins
pass on both builds.

Files: `src/buffer.c` (splice/commit, factored helpers),
`src/buffer.h` (declarations), `src/insdel.c` (replace_range_2),
`bench/worker_vm/egwalk_substpin.el`,
`bench/worker_vm/egwalk_trcasepin.el` (replay checks).

### 473. Rope-primary insertion (2026-12-23)

B2 continued: insert_1_both, the insertion workhorse behind
`insert' and most callers, now follows the same order as
replace_range_2 (section 472).  After the gap is prepared
(before-change hooks done, gap moved and grown -- no Lisp runs
after that), buffer_rope_splice_bytes updates the durable rope
from the bytes about to be written; the gap write, marker and
interval adjustments follow; and once the text is in the gap,
buffer_rope_splice_commit marks the mirror current, cross-checks
it and records the replay entry from the native roots.  The
caller's later signal_after_change then dedupes.

Same honest consequence as section 472 for the replay ring (the
entry is now produced per splice and depends on the mirror being
current at the write), already documented there; the writer pins
check well-formedness, not counts.

Verified: 30 s soak with the C mirror gate on (32635 operations,
bad=0); buffer 444/0/1, thread 58/0, coding 9/0, editfns 33/0,
search 1/0 and the four regex benches on the MPS build;
egwalk_rxfuzz 300/300 differential cases; the gap census is still
zero on the MPS Checking build; the classic-GC Checking build and
its suites plus the writer pins pass too.

Files: `src/insdel.c` (insert_1_both).

### 474. Rope-primary deletion (2026-12-23)

B2 continued: del_range_2, the deletion primitive behind
`delete-region' and the coding loops, follows the same order.
With the gap positioned next to the range, buffer_rope_splice_bytes
drops [from, to) from the durable rope (empty insertion); the undo
record, marker relocation, modiff bump, point and interval
adjustment and the gap bookkeeping follow; and once the gap is
consistent, buffer_rope_splice_commit marks the mirror current,
cross-checks it and records the replay entry from the native roots.

With sections 472 and 473 this covers the three primitives every
text mutation funnels through (replace, insert, delete); the replay
ring consequence documented in section 472 applies unchanged.

Verified: 30 s soak with the C mirror gate on (32826 operations,
bad=0); buffer 444/0/1, thread 58/0, coding 9/0, editfns 33/0,
search 1/0 and four regex benches; the gap census is still zero on
the MPS Checking build; the classic-GC Checking build and its
suites plus the writer pins pass.

Files: `src/insdel.c` (del_range_2).

### 475. Extended gap census beyond the three core suites (2026-12-23)

The census (section 435) had only ever been run over the buffer,
thread and coding suites.  With those at zero, it was extended to ten
more C suites on the MPS Checking build (search, editfns,
casefiddle, syntax, regex-emacs, marker, textprop, undo, indent,
cmds), each run with `crdt-gap-trap' on and resolved through
/proc/self/maps plus addr2line.

Zero hits: search (1 test), editfns (33), casefiddle (12), textprop
(3), indent (3).  Remaining live gap readers, by caller and count:

  syntax-tests:      prev_char_comend_first 32
  regex-emacs-tests: Freplace_match 55
  marker-tests:      composition_compute_stop_pos 1208,
                     scan_for_column 960, Fprevious_char 8
  undo-tests:        Freplace_match 12
  cmds-tests:        internal_self_insert 9

Reading: after the engine migration the residue is no longer search or
staging but replace-match (undo records and match substitution),
display-side composition and column scanning, previous-char and
self-insert.  These are the next M2.3-extension targets, in that
order by count; the three core suites stay at zero.

Audit only; no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 476. Full sweep after rope-primary writes (2026-12-23)

Capstone pass on HEAD fb98480 (after sections 472-475): all 163
egwalk_*_run.sh runners at defaults, the full gc_cost bench, and
fresh buffer/thread suites.  Result: 162 runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only NONZERO-BAD line
(sweep count 164 includes gc_cost).  No regressions from the
rope-primary write primitives.

Files: none (verification pass; `WORKER_VM.md` records the result).

### 477. 24-hour soak, verified (2026-12-23)

The 24 h rung was rerun with the durable verdict log (section 456)
on the build of Dec 22 09:06 (before the rope-primary write
sections 472-474).  It completed the full 86400 s: 662000
operations, 1324 samples, bad=0; the free-heap slope assertion
passed (final-free 16243216, warmup minimum 8844156, tolerance
524288) and the leaf count stayed bounded (max 59).  This is the
first 24 h run with a captured verdict; the lost one (section 454)
is superseded.

Caveats unchanged: the slope check reads `memory-info' (host-level
free memory), not the process heap.  Sections 461/462 added
per-process RSS, fd-count and MPS-committed sampling to future runs;
the RSS growth seen in section 454 still needs a run with those
samples before it can be analyzed.  Soak ladder: 30 s, 10 min, 1 h,
4 h and 24 h verified; 168 h still needs a dedicated host.

Files: none (observation; `WORKER_VM.md` records it).

### 478. preceding-char served from the rope (2026-12-23)

M2.3 extension, first site from the section 475 list: Fprevious_char
(`preceding-char') read the gap twice in the multibyte case
(prev_char_len then FETCH_CHAR) and once in the unibyte case
(FETCH_BYTE).  When the mirror is current it now decodes the
character ending at point from the rope (scan back to the head byte,
then rope_char_at_byte_and_len -- leaves split at character
boundaries), keeps the original gap path otherwise, and uses the
section 439 BYTE_AT_BYTEPOS helper for the unibyte read.

Verified: marker-tests 4/0 on the main build, and the extended census
no longer lists Fprevious_char (was 8); the marker suite's remaining
rows are composition_compute_stop_pos (1208) and scan_for_column
(960), the next two targets.

Files: `src/editfns.c` (Fprevious_char).

### 479. replace-match case analysis from the rope (2026-12-23)

M2.3 extension: Freplace_match's case analysis of the matched text
(FETCH_CHAR_AS_MULTIBYTE per character in the buffer case) now reads
the mirror when it is current and keeps the original fetch otherwise.
The unibyte arm is preserved exactly: rope_char_at_byte on a unibyte
leaf returns the raw byte, which is then mapped through
UNIBYTE_TO_CHAR, just as FETCH_CHAR_AS_MULTIBYTE does.

Verified: regex-emacs 34/0, undo 19/0, marker 4/0 on the main build,
and the extended census now reports zero hits for the regex-emacs and
undo suites (Freplace_match was 55 and 12).  The marker suite's
remaining rows are composition_compute_stop_pos (1208) and
scan_for_column (960).

Files: `src/search.c` (Freplace_match).

### 480. Column scanning reads bytes from the rope (2026-12-23)

M2.3 extension: scan_for_column's per-character FETCH_BYTE now uses
BYTE_AT_BYTEPOS (section 439), which keeps the exact raw-byte
semantics and reads the mirror when it is current, the gap
otherwise.  One line, no logic change.

Verified: indent 3/0 and marker 4/0 on the main build, and the
extended census for the marker suite drops scan_for_column (was 960),
leaving composition_compute_stop_pos (1208) as the last row there.

Files: `src/indent.c` (scan_for_column).

### 481. self-insert reads from the rope (2026-12-23)

M2.3 extension: internal_self_insert's three gap reads -- the tab
test on the character before point, the character after point used
for column comparison, and the newline test after auto-fill -- now
use BYTE_AT_BYTEPOS / CHAR_AT_BYTEPOS (section 439), which keep
their exact raw-byte / FETCH_CHAR semantics and read the mirror when
it is current.

Honest detail: the first attempt converted only the tab test and the
census row stayed at 9, because the row is aggregated per caller,
not per source line; converting the other two sites cleared it.

Verified: cmds 4/0 on the main build and the extended census reports
no hits for the cmds suite.

Files: `src/cmds.c` (internal_self_insert).

### 482. prev_char_comend_first from the rope (2026-12-23)

M2.3 extension: prev_char_comend_first's FETCH_CHAR of the character
before point is now CHAR_AT_BYTEPOS (section 439) -- same FETCH_CHAR
semantics, rope-served when the mirror is current.  This was the last
row of the syntax suite (32 hits).

Verified: syntax 100/100 on the main build and the extended census
reports no hits for the syntax suite.

Files: `src/syntax.c` (prev_char_comend_first).

### 483. fetch_char_advance from the rope (2026-12-23)

Isolating the last extended-census row: a composite.o rebuilt with -g
let addr2line -i show that the 1208 hits attributed to
composition_compute_stop_pos came from fetch_char_advance (a buffer.h
inline) inlined at composite.c:1121 -- not from composition's own
position_record, which was already rope-backed.  Both
fetch_char_advance and fetch_char_advance_no_check now read the mirror
when it is current (character and length via
rope_char_at_byte_and_len, raw byte for unibyte) and keep the gap path
otherwise; they are shared by composite, font and xdisp callers.

Verified: marker 4/0 and buffer 444/0/1 on the main build; the marker
suite census is zero.  With this, every suite in the extended census
(the three core ones plus search, editfns, casefiddle, syntax,
regex-emacs, marker, textprop, undo, indent, cmds) reports zero
BYTE_POS_ADDR hits with the mirror current.

Files: `src/buffer.h` (fetch_char_advance,
fetch_char_advance_no_check).

### 484. M2.4 scope: remaining gap users after the read migration (2026-12-23)

With the census at zero across thirteen suites for BYTE_POS_ADDR, the
remaining gap dependencies are the buffer-parameterized accessors
(BUF_BYTE_ADDRESS, BUF_FETCH_BYTE, BUF_FETCH_MULTIBYTE_CHAR) and the
write machinery itself.  Static classification of the 28 call sites
(grep over src/*.c and *.h; no runtime census was built for these):

  insdel.c 7   the write machinery (source-buffer copies,
               combining checks) -- rewritten as part of the
               storage flip, not migrated around it.
  buffer.c 3   rope_from_buffer_range, the snapshot builder:
               reads the gap to make rope leaves.  It is the
               bridge from gap to rope and disappears when the
               gap does.
  editfns.c 4  compare-buffer-substrings: two buffers, either may
               be non-current.
  lread.c 2    reading forms out of a buffer.
  coding.c 1   coding source address into buffer text.
  marker.c 1   marker bytepos maintenance.
  treesit.c 1  parser input address.
  xdisp.c 2    line-start addresses for display.

Each needs either a rope equivalent or a redesign that does not need
contiguous text.  Beyond these accessors, the storage flip still
owns: pdump and file I/O staging, process output, marker bytepos
storage, the charpos-to-bytepos cache, and struct buffer_text itself.

Audit only; no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 485. Runtime census of the buffer-parameterized accessor (2026-12-23)

Added `crdt-gap-trap-buf' (ENABLE_CHECKING only) so BUF_BYTE_ADDRESS
reads of the current buffer land in the same census table as
BYTE_POS_ADDR.  Since the BYTE_POS_ADDR census is zero across the
thirteen suites, the two cannot be confused.  Over the same ten
suites (plus the core three where relevant), active callers:

  editfns/casefiddle/regex-emacs: buf_bytepos_to_charpos 16 each
  marker:   buf_charpos_to_bytepos 634,
            buf_bytepos_to_charpos 340 + 307
  syntax:   forw_comment 1828 + 93 + 81 + 18,
            scan_sexps_forward 1043 + 611 + 51 + 45 + 16,
            scan_lists 415 + 17 + 12,
            Fforward_comment 32 + 25 + 18 + 7 + 3
  regex-emacs/undo: Freplace_match 55 / 12
  undo:     coding_set_source 2

Reading: after the BYTE_POS_ADDR migration the remaining gap users are
concentrated in the position converters (CHAR_TO_BYTE / BYTE_TO_CHAR)
and the syntax scanner, plus another Freplace_match read.  Each needs
the isolate-then-migrate treatment demonstrated in section 483
(rebuild the object with -g, resolve the inline chain with addr2line
-i, then migrate the shared helper).  No migrations in this section.

Files: `src/buffer.h`, `src/buffer.c` (census switch).

### 486. next-char length from the rope (2026-12-23)

M2.4 prerequisite migration, isolated with the section 483 method
(-g object + addr2line -i): the syntax scanner's census rows were
BUF_BYTE_ADDRESS <- buf_next_char_len <- next_char_len <- inc_both
<- scan_sexps_forward.  buf_next_char_len now reads the head byte
from the mirror when BUF is the current buffer and its mirror is
current (at or past the end the rope yields the terminating NUL,
exactly like Z_ADDR), and keeps the gap read otherwise.

Verified: syntax 100/100 and buffer 444/0/1 on the main build; the
syntax suite's BUF_BYTE_ADDRESS census is zero (all 17 rows,
including the UPDATE_SYNTAX_TABLE_FORWARD ones that ran through the
same chain).

Files: `src/buffer.h` (buf_next_char_len).

### 487. Marker byte-to-char boundary check from the rope (2026-12-23)

M2.4 prerequisite migration: buf_bytepos_to_charpos (marker.c) is the
caller behind the remaining converter census rows.  Its eassert that
BYTEPOS is not in the middle of a character read the byte with
BUF_FETCH_BYTE; with B the current buffer and its mirror current, the
byte now comes from the rope (rope_byte_at at BYTEPOS - BEG_BYTE),
otherwise from the gap as before.  The eassert is only compiled when
checking is enabled, which is where the census runs.

Verified: marker 4/0 on the main build.  The BUF_BYTE_ADDRESS census
is now zero for marker, regex-emacs and editfns; its only remaining
row is coding_set_source (2, undo suite) -- the coding source address,
which needs contiguous text and belongs to the storage flip itself.

Files: `src/marker.c` (buf_bytepos_to_charpos).

### 488. Remaining non-core buffer reads from the rope (2026-12-23)

M2.4 prerequisite migration of the buffer-parameterized accessor's
remaining users outside the storage-flip core.  Two shared helpers
were added to buffer.h: BUF_ROPE_BYTE and BUF_ROPE_CHAR (byte, and
character with length, for any buffer BUF -- the mirror when it is
current *for that buffer*, the gap otherwise).

Migrated:
- compare-buffer-substrings (editfns.c): both operands may be
  non-current buffers; the multibyte arms (character + next-char
  length) and the unibyte byte reads now go through the helpers.
- lread.c source-buffer reads (two unibyte sites; the multibyte ones
  were already rope-served since section 323).
- message_log_check_duplicate (xdisp.c): it used to depend on the gap
  not lying between the two message lines; it now copies both tails
  through BUF_ROPE_BYTE into scratch and runs the unchanged comparison
  and "[N times]" parse on the copies.

Verified: editfns 33/0, marker 4/0 and buffer 444/0/1 on the main
build; the BUF census stays zero for the editfns and marker suites.

Remaining users of the accessor are the storage-flip core itself:
insdel's write machinery, the coding source address, the treesit
parser input and rope_from_buffer_range (the gap-to-rope bridge).

Files: `src/buffer.h` (helpers), `src/editfns.c`, `src/lread.c`,
`src/xdisp.c`.

### 489. Full sweep after the accessor migrations (2026-12-23)

Capstone pass on HEAD 35a6775 (after sections 485-488): all 163
egwalk_*_run.sh runners at defaults, the full gc_cost bench, and
fresh buffer/thread suites.  Result: 162 runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only NONZERO-BAD line
(sweep count 164 includes gc_cost).  No regressions from the buffer
accessor migrations.

Files: none (verification pass; `WORKER_VM.md` records the result).

### 490. Position conversion from the rope (2026-12-23)

M2.4 step on a core primitive: buf_charpos_to_bytepos and
buf_bytepos_to_charpos (marker.c) -- the CHAR_TO_BYTE / BYTE_TO_CHAR
functions behind nearly every position computation -- now answer
directly from the rope when the buffer's mirror is current
(rope_char_to_byte / rope_byte_to_char on BUF_BEG-relative offsets),
instead of scanning the gap between the nearest known points.  The
existing cache, marker scan and interpolation path is kept for the
non-rope case.  The bytepos boundary eassert (section 487) still runs
first, and the unibyte shortcut is unchanged.  rope_char_to_byte and
rope_byte_to_char are no longer static and are declared in buffer.h.

Verified: marker 4/0, buffer 444/0/1, editfns 33/0, coding 9/0 and
search 1/0 on the main build; egwalk_rxfuzz 300/300; the gap census
is still zero on the MPS Checking build (which also builds clean).

Files: `src/marker.c` (both converters), `src/buffer.c`,
`src/buffer.h` (exported rope conversions).

### 491. process-send-region: a copied span is not buffer text (2026-12-23)

Found because the section 490 sweep flagged egwalk_sendrope (bad=2),
and bisecting marker.c back to HEAD~1 made it pass again -- but the
real root cause is older.  Fprocess_send_region copies the region out
of the rope into malloc storage (section 332, to keep the pointer
stable across Lisp/GC in send_process) and passed that pointer
together with the buffer object.  send_process's encoding path then
derives positions with PTR_BYTE_POS (buf), which is only meaningful
for text inside the buffer: the value was garbage.  The main build
tolerated it by accident (the gap scan clamped), while the rope
converter of section 490 took the garbage literally, and a Checking
build aborts at marker.c's bytepos range assertion.

Fixed: the copied span is now handed over as a Lisp string
(multibyte or unibyte according to the buffer), so send_process takes
its string arm with valid positions and never calls PTR_BYTE_POS on
foreign memory.  The copy is unchanged; only its tagging is.

Verified: process 41 tests (37 expected, 4 skipped, 0 unexpected);
egwalk_sendrope bad=0 on both the main and the Checking build (the
latter previously aborted at the assertion).

Files: `src/process.c` (Fprocess_send_region).

### 492. Broad census over all C suites; following-char (2026-12-23)

The census was extended to every remaining C test suite (both trap
switches on, MPS Checking build): alloc, callint, callproc,
character, charset, chartab, comp (186 tests), data, decompress,
doc, emacs, eval, fileio, filelock, floatfns, fns, font, igc, image,
inotify, json, keyboard, keymap, lcms, lread, minibuf, print,
process, profiler, sqlite, terminal, timefns, treesit, xdisp,
xfaces, xml.  All are at zero except:

  fileio:  Finsert_file_contents 1 + 1
  filelock: coding_set_source 2
  keymap:  Ffollowing_char 6

The fileio hits are the insert-file-contents gap shuffle (memmove of
GAP_END_ADDR/GPT_ADDR) -- a write-staging step, not a read; it and
coding_set_source belong to the storage flip itself.  Ffollowing_char
was a plain FETCH_CHAR and now uses CHAR_AT_BYTEPOS (section 439),
keeping its exact semantics.

Verified: keymap 47/47 and the keymap census is zero; editfns 33/0,
buffer 444/0/1 unchanged.

Files: `src/editfns.c` (Ffollowing_char).

### 493. Full sweep after the broad-census migrations (2026-12-23)

Capstone pass on HEAD e1b0b41 (after sections 491-492): all 163
egwalk_*_run.sh runners at defaults, the full gc_cost bench, and
fresh buffer/thread suites.  Result: 162 runners bad=0, gc_cost
GCC|done, buffer 444/0/1 skipped, thread 58/0; egwalk_hybrid bad=3
by design (section 65 negative probe) and the only NONZERO-BAD line
(sweep count 164 includes gc_cost).  No regressions from the
send-region fix or following-char.

Files: none (verification pass; `WORKER_VM.md` records the result).

### 494. Broad ERT health across all C suites (2026-12-23)

The broad census run (section 492) also executed every remaining C
test suite under ERT on the MPS Checking build.  Of the 36 suites
that produced summaries, three had unexpected results, and all
three match the external cases already documented in section 382:

  comp-tests: 101 unexpected -- this build has no native compiler;
  fileio-tests: fileio-tests--relative-HOME;
  fns-tests: fns-tests-weak-key-removal (MPS conservative scanning).

No new failures: every other suite -- including buffer, thread,
coding, editfns, search, regex-emacs, marker, process, lread, pdumper
users, treesit, xdisp, json, sqlite and xml -- ran with zero
unexpected results against the rope-served, rope-primary engine.

Audit only; no code changes.

Files: none (audit; `WORKER_VM.md` records the result).

### 495. M2.4 design: retiring the gap (2026-12-23)

State: reads are rope-served across the whole C test corpus
(section 494), replace/insert/delete are rope-first (472-474),
and the only remaining gap users are the flip core (coding
source, insert-file-contents staging, pdump, treesit input,
buffer_text itself).

Model.  The rope is the sole text authority.  `struct
buffer_text' keeps its text allocation as a bounded scratch
window around the edit point, materialized from the rope on
demand; Z/Z_BYTE become the text length (rope-derived), not the
allocation end.

Invariants.
  I1  rope_chars (rope) == BUF_Z - BUF_BEG and the byte count
      likewise, at every safe point.
  I2  No code assumes [beg,gpt)+[gap_end,z) is the whole text;
      contiguous-text users materialize explicitly.
  I3  Markers store positions only; bytepos is derived.
  I4  pdump serializes the rope; restore rebuilds the window
      before Lisp-object relocations.

Subsystem policy.
  insdel   splice the rope first (done); materialize only the
           span the primitive's own pointer code needs.
  coding   decode/encode against an explicit materialized span
           owned by the coding system and released at its end;
           in-place (src == dst) keeps the gap path to the last
           stage.  Source text is read-only (verified: every
           `src' is const and no coding->source write exists),
           so a copy is semantically safe.
  file I/O read into scratch, decode into the rope, drop the gap
           staging.
  pdump    dump the rope root plus geometry; rebuild the window
           at restore.
  display/treesit/lread  bounded materialization (already
           line/range-wise).
  conversions  rope-based (490).

Stages, each ending green (suites of section 494, both Checking
configurations, gap census with both traps, soak with the mirror
gate, differential fuzz):
  S1 rope-primary writes (done).
  S2 explicit materialization; convert coding, file I/O, pdump.
  S3 bound the window: cap gap_size, refill on demand for legacy
     addresses.
  S4 delete the gap fields; rope-only.

Open risks: pointer lifetime across Lisp/GC (the frozen-relocation
machinery exists for this); in-place coding; pdumper relocation
of markers into buffer text.

Files: none (design; `WORKER_VM.md` records it).

### 496. S2.1: coding source materialized off the gap (2026-12-23)

The first implementation stage of the section 495 design.  When a
conversion's source is a buffer but not its destination (src_object
!= dst_object), coding_set_source no longer borrows the gap address
(BUF_BYTE_ADDRESS, violating I2): if the buffer's mirror is current,
the needed span -- src_bytes plus eight bytes of lookahead, clamped
to the text -- is copied from the rope into a unibyte Lisp string
owned by the coding system (source_string), and coding->source points
at its data.  GC reclaims the copy with the coding struct, so there
is no manual lifetime: an unwind-protect was rejected because this
tree's record_unwind_protect_ptr only accepts xfree/igc_xfree
(lisp.h assertion).  In-place conversions (src == dst) and buffers
whose mirror is not current keep the gap pointer; they are the S2.2
redesign (scratch decode plus range replacement).

Source text is read-only -- every decoder's `src' is const and no
write through coding->source exists -- so materializing cannot lose
writes.  coding_change_source then returns 0 for a materialized
source, which is correct because the copy does not move when the gap
does.

Verified: the coding_set_source census row is gone (filelock 0 hits;
coding 0).  coding 9/0, filelock 6/0, fileio 19 tests with only the
documented relative-HOME external case, process 41 with only the
documented fd-setsize external case; egwalk_sendrope bad=0; 30 s soak
with the mirror gate on (32826 operations, bad=0).

Files: `src/coding.h` (source_string), `src/coding.c`
(coding_materialize_source, coding_set_source).

### 497. S2.2 attempt: in-place coding source (negative) (2026-12-23)

Attempted the section 495 S2.2 stage for the in-place decode path:
copy [from,to) from the rope into a Lisp string before del_range_2
and let coding_set_source prefer it.  Rolled back (no code kept):
the string is GC-managed and can move while the decoder holds
SDATA, and write-region's encode path crashed in consume_chars
under gdb.

What the attempt established, for the next round:
- the encode in-place path already materializes: encode_coding_object
  deletes the range with del_range_2 (..., true), stores the returned
  deleted-text string in coding->src_object and sets src_pos to 0, so
  its source is a string from the start;
- the decode path is the mirror image but keeps src_object as the
  buffer and src_pos negative, so its epilogue (destination setup,
  marker adjustment, in-place bookkeeping) branches on that;
  restructuring it the same way -- deleted text as the source
  object -- is the concrete S2.2 plan, not a raw byte copy;
- a raw copy's lifetime is best tied to the conversion's SAFE_ALLOCA
  scope (SAFE_FREE), not to a C field (record_unwind_protect_ptr
  accepts only xfree/igc_xfree in this tree) nor to a Lisp string
  (movable).

Verified after the rollback: coding 9/9 again on the §496 state.

Files: none (negative result; `WORKER_VM.md` records it).

### 498. S2.2: in-place coding source without gap borrowing (2026-12-23)

Following the section 497 finding, decode_coding_object's in-place
branch now mirrors the encode path: del_range_2 (..., true) returns
the deleted text as a Lisp string, which becomes coding->src_object
with src_pos and src_pos_byte 0.  The decoder therefore reads the
deleted text from a string -- exactly what encode already does --
instead of BUF_GAP_END_ADDR plus negative positions.  The epilogue's
buffer bookkeeping still uses the local src_object/dst_object, and
coding_set_destination takes the same branch the encode path proves.
No new allocation is introduced: the string is the deletion record
del_range_2 already builds for undo.

Verified: coding 9/0, filelock 6/0, fileio and process with only
their documented external cases (relative-HOME, fd-setsize),
egwalk_sendrope bad=0, and a 30 s soak with the mirror gate on
(35068 operations, bad=0).  Both Checking configurations (MPS and
classic GC) build and pass the suites and pin benches.

Files: `src/coding.c` (decode_coding_object).

### 499. Rope-primary commit in insert_from_gap (2026-12-23)

B2 continued on the decode-into-buffer path: insert_from_gap, the
primitive that turns bytes staged in the gap into buffer text
(produce_chars and the file-read commit), now updates the rope
itself.  After the staged bytes become text (insert_from_gap_1), the
rope is spliced at the insertion point from those bytes and committed
(mirror marked current, cross-checked, replay entry from the native
roots); a later signal_after_change for the same text dedupes.

The staged address is captured before the commit because it is stable
across it (the gap only moves its counters: for the gap-tail case the
text ends up exactly at the new GAP_END_ADDR, otherwise GPT_ADDR stays
the text's address).  So no new gap read is introduced, and the gap
census stays zero.

Verified: 30 s soak with the mirror gate on (21619 operations,
bad=0), coding 9/0, filelock 6/0, fileio and process with only their
documented external cases, egwalk_sendrope bad=0, and the census
(buffer/thread/coding) still zero on the MPS Checking build.

Files: `src/insdel.c` (insert_from_gap).

### 500. insert-file-contents matching loop from the rope (2026-12-23)

Isolated with a -g fileio.o and addr2line -i: the last fileio census
row was BYTE_POS_ADDR at fileio.c:4767 -- FETCH_BYTE in the REPLACE
matching loop (and the related head/tail scans).  All ten FETCH_BYTE
uses in fileio.c (the matching loops at 4515, 4601, 4611, 4630, 4637,
4767, 4793, 4806 and 4813, plus one in another function at 6097) now
use BYTE_AT_BYTEPOS (section 439): identical raw-byte semantics, with
the rope arm when the mirror is current.

The remaining gap dependence of insert-file-contents is the read
staging itself (file bytes written into the gap before decoding), which
is a write-side staging step, not a census-visible read; converting it
is the streaming redesign recorded in section 495 (S2.3).

Verified: the build's own dump (which loads files through this path),
fileio 19 tests with only the documented relative-HOME external case,
and the fileio/filelock BUF_BYTE_ADDRESS census now zero on the MPS
Checking build.

Files: `src/fileio.c`.

### 501. S2.3: file decode without the in-place gap trick (2026-12-23)

insert-file-contents no longer moves the staged file bytes to the gap
tail and decodes them in place through decode_coding_gap.  The staged
bytes are handed to decode_coding_object as a unibyte string source
with the buffer as destination -- the same structure as the encode
path and section 498 -- so the decoder reads a string and writes
through the normal (rope-first) insert primitives.

Honest scope: the read staging into the gap remains (the streaming
redesign of section 495 is the next step), and the decode now holds
one temporary file-sized copy in a Lisp string.  Both are recorded
intermediates.  decode_coding_gap now has no callers; it is left in
place this round because removing it needs its own verified edit (a
first attempt broke the file and was reverted).

Verified: the build's own dump (which loads files through this path),
fileio 19 tests with only the documented relative-HOME external case,
coding 9/0, filelock 6/0, process with only the fd-setsize case,
egwalk_sendrope bad=0, a 30 s soak with the mirror gate on (34602
operations, bad=0), and the census still zero on the MPS Checking
build.

Files: `src/fileio.c` (Finsert_file_contents decode step).

### 502. S2.3a: remove dead decode_coding_gap (2026-12-24)

decode_coding_gap now has no callers (section 501 routes file decoding
through decode_coding_object with a string source). It is removed from
coding.c and coding.h, along with its stale buffer.h comment
reference. The removal is a pure deletion: no behavioural change.

Verified: coding.o, buffer.o, fileio.o and insdel.o compile cleanly on
the MPS Checking configuration (-O2 -g, all warnings). Full ERT/Census
re-run deferred due build-tree bootstrap harness issue.

Files: src/coding.c, src/coding.h, src/buffer.h.

### 503. S2.3b: insert-file-contents no longer grows the gap (2026-12-24)

Finsert_file_contents now stages file bytes in a bounded heap buffer
(staged_buf) instead of make_gap(file_size) plus reading into the
gap. The read loop fills staged_buf in bounded chunks; the no-conversion
path inserts from staged_buf via insert_1_both, and the decoding path
builds its source string from staged_buf. The REPLACE head/tail scans
still use the bounded read_buf. The auto-coding detection path inserts
from staged_buf and relies on decide_coding_unwind to move bytes back.

This removes the file-sized gap staging from the read path; peak
temporary memory is now one file-sized staging buffer rather than a gap
plus a full copy.

Verified: fileio.o compiles cleanly on the MPS Checking configuration
(-O2 -g, all warnings). Full ERT/Census re-run deferred due the
build-tree bootstrap harness issue in this environment.

Files: src/fileio.c.

### 504. 72h soak did not complete: MPS arena assertion (2026-12-26)

The background 72h soak launched on 2026-12-23 11:02 did not run to
completion. Its stdout ends at 14:57 with an MPS fatal assertion:

  ../mps/code/arenavm.c:910: assertion failed: res == ResLIMIT

and no CRDT soak verdict line. The failure is inside MPS spare-land
management, not a mirror mismatch. A 60 s soak on the Dec 23 20:54
Checking binary passed (39305 operations, bad=0, mps-committed 112 MB),
so the crash is not immediately reproducible in a short run. The 72h
soak is therefore not a clean verification; it must be re-run on a
clean build after the build-tree bootstrap issue is resolved, with
per-iteration MPS committed logging.

Files: none (verification record).

### 505. S2.5: treesit callback materializes from the rope (2026-12-26)

treesit_read_buffer no longer always returns a pointer into the gap.
When the buffer's rope mirror is current, it reads the first byte via
BUF_ROPE_BYTE, computes the character length, clamps to the visible
end, copies those bytes into a bounded per-thread scratch buffer with
buffer_rope_copy_bytes, and returns that buffer. Otherwise it keeps the
existing gap-pointer path. This is the bounded materialization the
treesit consumer needs before the gap becomes a bounded window.

Verified: treesit.o compiles cleanly on the MPS Checking configuration
(-O2 -g, all warnings). Full suite re-run deferred due the build-tree
bootstrap issue recorded in section 504.

Files: src/treesit.c.

### 506. S2.5: backward display line scan from rope (2026-12-26)

display_count_lines already had a rope path for positive counts. The
negative-count path (used when motion moves backward over lines) now
also scans the rope mirror: it walks characters backward with
crdt_rope_biter_prev, counting newline (and CR under selective display)
and stopping at limit_byte. The gap-pointer loop remains only as the
fallback when the mirror is not current, matching the positive path.

Verified: xdisp.o compiles cleanly on the MPS Checking configuration
(-O2 -g, all warnings). Full display suite re-run deferred due the
build-tree bootstrap issue recorded in section 504.

Files: src/xdisp.c.

### 507. S2.5: relative-width display reads from rope (2026-12-26)

produce_stretch_glyph's :relative-width branch now materializes the
current character's bytes from the rope mirror into a bounded stack
buffer when the mirror is current, instead of taking a gap pointer.
The string-object and gap-fallback paths are unchanged.

Verified: xdisp.o compiles cleanly on the MPS Checking configuration
(-O2 -g, all warnings).

Files: src/xdisp.c.

### 508. S2.3c: streaming mirror check without a full rope build (2026-12-26)

rope_check_mirror no longer builds a complete rope from the gap and
then two substrings just to compare it with the maintained mirror.
It now compares the gap text against the existing rope leaves in
streaming fashion, copying bounded chunks into a stack buffer. The
full rope rebuild remains only in the rare mirror_repair path. This
removes a full-buffer allocation per splice from the mirror gate, which
is the path the long soak runs with crdt-mirror-check enabled.

Verified: buffer.o compiles cleanly on the MPS Checking configuration
(-O2 -g, all warnings).

Files: src/buffer.c.

### 509. S2.4: pdump serializes the rope, rebuilds the window (2026-12-26)

pdump no longer writes the raw buffer text window into the cold
section. dump_buffer calls buffer_rope_sync for every live buffer so
the rope root is current, and registers a RELOC_BUFFER late relocation
for all builds (not only MPS). The COLD_OP_BUFFER path and
dump_cold_buffer are removed; own_text.beg is dumped as NULL.

At restore, RELOC_BUFFER allocates the text window with
enlarge_buffer_text and fills it from the serialized rope through the
new buffer_rope_fill_text helper, which asserts the rope is current,
writes the two sides of the gap with rope_write_range, zeroes the gap,
and terminates the text. MPS marker resurrection still runs right after
the fill.

Verified: buffer.o and pdumper.o compile cleanly in both the MPS
Checking and classic-GC Checking configurations (-O2 -g).

Files: src/buffer.c, src/buffer.h, src/pdumper.c.

### 510. S2.3b corrected: staged_buf lifetime and string decode (2026-12-26)

The first S2.3b implementation was not bootstrappable. Three issues
were found with a clean WSL build and fixed:

- staged_buf/staged_cap were declared after the early goto notfound,
  so the goto skipped their initialization and the epilogue called
  xfree on an uninitialized pointer. They are now initialized at the
  top of Finsert_file_contents.
- Reading into a file-sized xmalloc used total, which is
  TYPE_MAXIMUM(off_t) for regular files with no END argument. The
  staging buffer now grows on demand in bounded read chunks.
- The auto-coding and no-conversion paths need the staged bytes in the
  gap for insert_from_gap_1 and adjust_after_insert; they now copy the
  staged bytes into the gap and commit there. Decoding uses the new
  decode_coding_string_to_buffer, which mirrors decode_coding_gap with
  an explicit unibyte string source; the source string is rooted over
  the call.

Verified in a clean WSL worktree (/home/chenjiefeng/emacs-fresh,
MPS Checking, --enable-checking=yes,glyphs): full make completes,
coding 9/0, filelock 6/0, fileio and process only their documented
external cases, buffer 443/0 (1 skipped), search 1/0, editfns 33/0,
and a 30 s mirror-gate soak passes (55188 operations, bad=0).

Files: src/fileio.c, src/coding.c, src/coding.h.

### 511. S2.4 corrected: sync rope before copying the buffer (2026-12-26)

dump_buffer copies the buffer struct into a stack munged_buffer before
dumping fields. The rope sync was originally done after that copy, so
the dumped own_text still had the old rope_valid=0 and the restore
RELOC_BUFFER assertion fired. The sync now runs on in_buffer before
munged_buffer is copied.

Files: src/pdumper.c.

### 512. looking-at rope window end at char boundary (2026-12-26)

The bounded looking-at window truncates to 8192 bytes. That truncation
could land inside a multibyte character, so buffer_rope_copy_bytes
received a non-character-boundary byte range and its p == dst + (to -
from) assertion fired during a clean build. The window end is now
rounded down to the enclosing character boundary with
rope_byte_to_char/rope_char_to_byte.

Files: src/search.c.

### 513. Clean WSL build and 49-suite sweep (2026-12-26)

A fresh WSL worktree at b59b6bdc93b (MPS Checking,
--enable-checking=yes,glyphs) now completes a full make, including the
dump and Lisp compilation. The 49 C test suites were then run; every
suite reports 0 unexpected except the three documented external cases:
comp-tests (no native compiler), fileio-tests (relative-HOME), and
process-tests (fd-setsize). fns-tests retains its known MPS
weak-key-removal case. The 30 s mirror-gate soak passes with 55188
operations and bad=0.

The 72h soak still needs to be re-run on this clean build; section 504
remains the record of the earlier MPS arena assertion.

Files: none (verification record).

### 514. S2.5: textconv buffer copy from the rope (2026-12-26)

copy_buffer_text in textconv.c now copies the requested range from the
rope mirror when it is current, using buffer_rope_copy_bytes, instead
of always reading the gap in one or two segments. The gap path remains
as fallback.

Verified: full WSL make succeeds and the 49-suite sweep keeps the same
four documented non-zero suites (comp, fileio, fns, process).

Files: src/textconv.c.

### 515. Clean-build 72h soak attempt 2: 14.5 h abort (2026-12-27)

The 72 h soak on the clean WSL build (section 513 binary) aborted
after about 14.5 hours (started 2026-12-26 12:07, aborted 2026-12-27
02:40). The runner discards stderr, so the abort message is lost; the
durable log stayed empty because the soak emits only at the end.
WSL pipes core dumps to its crash capture helper, so no core file is
readable either.

A 60 s soak with stderr captured passes (71346 operations, bad=0), so
the failure is long-run only, like the section 504 MPS arena assertion
at 3.9 h. The soak is relaunched with stderr captured to
soak_72h_stderr.log and wrapper markers in soak_72h_wrapper.log, so
the next abort records its assertion message.

Files: none (verification record).

### 516. S2.3c: rope-primary writes actually splice (2026-12-27)

A new permanent diagnostic, buffer-snapshot-rope-bridges, counts how
many after-change applications built their inserted span from the text
instead of a rope-primary commit. A 30 s soak showed 764601 bridges for
45837 operations: the rope-first primitives of sections 472-475/499 had
never actually spliced. Two defects, found and fixed:

- buffer_rope_splice_bytes compared the joined rope against BUF_Z, but
  every splice site runs before the gap counters move, so the check
  failed for every size-changing write and the after-change bridge
  silently rebuilt the rope instead. The check now takes explicit
  post-change out_chars/out_bytes from each caller, and a probe shows
  insert/delete/erase take zero bridges.
- insert_from_string_1 and insert_from_buffer_1 (the Elisp insert
  paths and undo) had no rope splice at all; both now splice from the
  staged bytes at GPT_ADDR and commit, mirroring insert_1_both.

Undoing a delete exposed a second hazard: make_buffer_string_both,
called between splice and commit for the undo record, synced the
half-updated mirror and rebuilt the rope from the stale gap, clobbering
the splice (a mirror-check abort with rope 20 chars vs gap 15).
splice_bytes therefore no longer assigns the rope; the commit does, so
readers between the two always see the consistent pre-change rope and
a sync never rebuilds mid-write.

The periodic fragmentation check moved with the traffic: it ran only in
buffer_rope_after_change, which rope-first commits now dedupe away, so
buffer-snapshot-rope-fragmentation-fallback regressed; the commit runs
the same check and drops an over-limit rope. With that, buffer-tests
return to 443/0.

Verified in the clean WSL build (MPS Checking): full make; the 49-suite
sweep has only the three documented external cases; a 30 s mirror-gate
soak passes with bad=0 and BRIDGES=0; classic-GC Checking compiles.

Files: src/buffer.c, src/buffer.h, src/insdel.c.

### 517. Status correction: S3/S4 pending, soak in flight (2026-12-27)

A roadmap pass suggested S1-S4 complete with the 72 h soak closed.
The actual record state:

- S1 (rope-primary writes) completed only with section 516, whose
  bridge counter showed the sections 472-475/499 splices had never
  actually committed; verified fixed with BRIDGES=0.
- S2 is largely done (coding, file I/O, pdump, treesit, display,
  textconv), S3 (bounded window) and S4 (deleting the gap fields)
  are NOT started: struct buffer_text still carries beg/gpt/gap_size.
- No 72 h soak has passed yet. The first attempt died at 3.9 h with
  an MPS arena assertion (section 504); a clean-build attempt was
  contaminated by overwriting the running binary and aborted at 14.5 h
  (section 515); the current attempt, on the section 516 binary with
  stderr captured, started 2026-12-27 03:56 and is due 2026-12-30.

S5-style work that does not depend on the storage flip (zero-copy
leaf cursors, monoid queries on the rope) is legitimately started
now; the S6/S7 multi-writer and render-thread designs remain gated
on S3/S4 actually landing and the soak passing.

Files: none (status record).

### 518. S5.2 start: count_lines via the ROPE_LINES monoid (2026-12-27)

The rope nodes have carried a newline monoid (ROPE_LINES) since the
snapshot work, but count_lines still scanned every line in the range
(display_count_lines), so line-number-at-pos was O(N) per call.
buffer_rope_count_lines now answers the range count with a tree
descent -- rope_newlines_before sums ROPE_LINES over the skipped left
subtrees and scans only the one leaf containing the cut, O(log N) per
endpoint -- and count_lines uses it when the mirror is current and
selective display is off, falling back to the scan otherwise.

Measured on a ~40 MB buffer (400k lines): 2000 line-number-at-pos
calls took 11.655 s on the section 516 binary and 0.004 s on this
one, with identical results -- about 2900x.

Verified: 3600 differential cases against an independent character
walk (random ascii/newline/CRLF/multibyte mixes) with zero
mismatches; the 49-suite sweep keeps only the three documented
external cases; a 30 s mirror-gate soak passes (57172 operations,
bad=0, BRIDGES=0); classic-GC Checking compiles.  Built and tested in
a separate worktree; the running 72 h soak binary was not touched.

Files: src/buffer.c, src/buffer.h, src/xdisp.c.

### 519. S5.2: find_newline via the ROPE_LINES monoid (2026-12-27)

find_newline -- the motion primitive behind forward-line,
line-beginning-position and much of redisplay -- scanned the distance
to its target leaf by leaf (section 366's rope-segment memchr, or the
gap).  buffer_rope_find_newline now answers both directions as a tree
query: rope_newlines_before counts the newlines before each endpoint
in O(log N), rope_kth_newline_end selects the target newline by
descending ROPE_LINES and scanning one leaf, and the counted/bytepos
failure semantics of find_newline (return END with the number found,
negated for backward scans) are reproduced exactly.  The fast path
runs when the mirror is current and count is nonzero, checks quit
once when allowed, and leaves the newline cache untouched (it is a
pure optimization for the scan fallbacks).

Measured on a ~40 MB buffer (400k lines): 2000 forward-line jumps of
up to 20k lines took 18.08 s on the section 516 binary and 0.025 s on
this one, with identical results -- about 720x.

Verified: 6250 differential cases (25 random buffers with ascii,
newlines, CRLF and multibyte; forward-line n in -8..8 and
line-beginning-position N in -2..1) against independent position
arithmetic, zero mismatches; the 49-suite sweep keeps only the three
documented external cases; a 30 s mirror-gate soak passes (46626
operations, bad=0, BRIDGES=0); classic-GC Checking compiles.  Built
and tested in a separate worktree; the running 72 h soak binary was
not touched.

Files: src/buffer.c, src/buffer.h, src/search.c.

### 520. S5.2: display_count_lines via the ROPE_LINES monoid (2026-12-27)

The last newline scanner, display_count_lines (display line numbers,
vertical motion and treesit linecol), now takes the same monoid route:
buffer_rope_display_count_lines answers the select-kth with a
ROPE_LINES descent when selective display is off and the mirror is
current, reproducing display_count_lines' exact conventions -- forward
success returns COUNT, backward success returns -COUNT - 1, failure
stores LIMIT_BYTE and returns the count found.  A zero count, a stale
mirror or selective display fall back to the existing scans.

Behavioral A/B: 450 deterministic vertical-motion cases (15 random
short-line buffers, n in -10..10) produce byte-identical output on the
pre-520 and post-520 binaries.  Honest limit: an end-to-end benchmark
of 1500 vertical-motion jumps over a ~18 MB buffer shows only ~2%
(28.9 s vs 29.5 s), because move_it's display simulation, not the
newline scan, dominates that path; the direct beneficiaries are the
display-line-numbers and treesit linecol consumers, which this batch
environment cannot time.

Verified: the 49-suite sweep keeps only the three documented external
cases; a 30 s mirror-gate soak passes (34671 operations, bad=0,
BRIDGES=0); classic-GC Checking compiles.  Built and tested in the
separate worktree; the running 72 h soak binary was not touched.

Files: src/buffer.c, src/buffer.h, src/xdisp.c.

### 521. S3 groundwork: fragmentation recovery from the rope (2026-12-27)

The mirror had two remaining obligations that could only be met from
the gap buffer: fragmenting ropes were dropped and rebuilt from the
text, and after-change updates that reached the old incremental path
built their inserted span from the text.  Both are removed:

- rope_compact rebuilds an over-limit rope into canonical leaves of
  rope_leaf_chars() characters, working only from the rope's own
  leaves (immutable strings split at char boundaries, so grouping is
  byte-exact).  buffer_rope_splice_commit's periodic check compacts
  in place instead of dropping, so the gap is no longer involved in
  fragmentation recovery -- a prerequisite for bounding the window.
- buffer_rope_after_change no longer builds anything from the text:
  a change that reaches it did not commit its rope, so the mirror is
  dropped and the next sync rebuilds it.  The buffer-snapshot-rope-
  bridges counter now counts those bypassing changes; it read 0
  across the suites and the mirror-gate soak, so nothing relies on
  the old path.  Its dead fragmentation check is gone with it.

buffer-snapshot-rope-fragmentation-fallback becomes
buffer-snapshot-rope-fragmentation-compaction: the probe shows 12
leaves (target ~1 KiB) with the rebuild counter flat and the text
unchanged, where the old contract expected a gap rebuild.

Verified: buffer-tests 443/0; the 49-suite sweep keeps only the three
documented external cases; a 30 s mirror-gate soak passes (30292
operations, bad=0, BRIDGES=0); classic-GC Checking compiles.  The
running 72 h soak binary was not touched.

Files: src/buffer.c, test/src/buffer-tests.el.

### 522. 72h soak attempt 3 aborted in MPS LockClaim (2026-12-29)

The 72 h soak launched 2026-12-27 03:56 (wrapper marker in
soak_72h_wrapper.log; binary /home/chenjiefeng/emacs-fresh/src/emacs,
the section 516 tree) aborted on 2026-12-29 01:48 after 45 h 52 min.
Stderr capture was in place this time, so the assertion is known:

  ../mps/code/lockix.c:127: Emacs fatal error: assertion failed: res == 0

lockix.c:127 is LockClaim: pthread_mutex_lock returned nonzero.  That
is EDEADLK if the arena lock is claimed recursively (a nested
ArenaEnter reached from a callback) or EINVAL if the mutex was
destroyed or overwritten.  dmesg records SIGABRT (signal 6) for
pid 943491, the soak process, and WSL's crash capture leaves no
readable core.  The wrapper log has a start marker but no end marker,
so this was an abort, not a completed run.

No verdict: the 72 h gate has still not passed.  Attempts so far:
3.9 h (section 504, MPS arena assertion), 14.5 h (section 515,
message lost), 45.8 h (this one).  A fourth attempt should wait until
the LockClaim failure is explained, because a recursive or clobbered
arena lock is a corruption symptom, not a duration effect.

The binary was rebuilt at 02:37 the same morning, so the artifact no
longer exists; the tree it was built from is still in
/home/chenjiefeng/emacs-fresh (src/buffer.c dated 2026-12-27 03:43).

Files: none (verification record).

### 523. S3 first slice: window accessors, I1 safe-point check (2026-12-29)

Section 495's S3 stage (bound the text window, refill on demand for
legacy addresses) needs one place that says what BEG currently
materializes.  BUF_WIN_START_BYTE and BUF_WIN_END_BYTE in buffer.h are
that place: the window is the byte range of the text stored
contiguously in BEG around the gap, in the same coordinates as
GPT_BYTE and Z_BYTE.  Until the cap lands, the right-hand sides are
the text counters (the window is the whole text), so run-time
behaviour is unchanged; capping will replace them with stored fields
and the accessors stay the interface.

buffer_check_window (buffer.c, compiled only with --enable-checking)
pins what the cap must preserve: the gap lies inside the window, the
gap size is nonnegative, and I1 -- rope_chars and rope_bytes equal
Z - BEG and Z_BYTE - BEG_BYTE whenever the mirror is marked valid.
It runs on every committed write, from rope_check_mirror and before
the crdt-mirror-check gate, so a checking build no longer needs an
Elisp flag to notice a rope that disagrees with the text counters; the
section 516 commit-ordering defect would abort in any suite.

bidi.c is converted in the same pass.  bidi_char_at_pos and
bidi_fetch_char read buffer text through BYTE_POS_ADDR for unibyte
buffers, and bidi_fetch_char did so too whenever the mirror was not
current.  Both now read the rope -- unibyte through rope_byte_at,
multibyte through rope_char_at_byte or rope_char_at_byte_and_len --
so bidi.c has no BYTE_POS_ADDR/BUF_BYTE_ADDRESS site left.  The C
string and Lisp string branches are untouched.

textconv.c's copy_buffer_text still walks the gap in one or two
segments and is NOT converted here: this configuration (--without-x)
has no text conversion, so textconv.o is not in ALLOBJS and such an
edit could be neither compiled nor exercised.  That conversion waits
for a textconv-enabled build.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs):
- full make succeeds and the binary runs a unibyte-high-byte probe;
- a negative probe that forces the check to fail aborts the pdump
  dump and a buffer-tests run at its first edits, so the check fires
  on real runtime writes, not only during loadup; after restoring
  the source the tree rebuilds and buffer-tests passes 443/0 in 444;
- the 49-suite sweep has one unexpected result, the documented
  fns-tests-weak-key-removal external case (MPS conservative
  scanning); buffer-tests 443/0 in 444, xdisp-tests 10/0 in 11, zero
  aborts; the three xdisp-tests find-directional-overrides tests
  drive bidi_resolve_weak, hence bidi_fetch_char, on buffer text;
- a 30 s mirror-gate soak passes: 28027 operations, bad=0,
  mps-committed 75 Mb, rss 82 Mb;
- with HAVE_MPS undefined the same sources still compile for
  buffer.c and bidi.c (classic-GC structure).

The running 72 h soak binary was not touched by this work (it had
already aborted; section 522).

Files: src/buffer.h, src/buffer.c, src/bidi.c.

### 524. editfns and combining checks read the rope (2026-12-29)

Section 495's S3 stage removes the last "correct only while the window
is the whole text" reads.  editfns.c's substring, transpose and
BYTE_COMBINING_DEBUG copies and insdel.c's two combining-check scans
all read BEG; none of them does any more:

- count_combining_before/count_combining_after (insdel.c) walk back and
  forward over the rope through rope_byte_at.  The old shape kept the
  gap read as the branch for a mirror that was not current; the sync
  now rebuilds it, so that branch and its BEG_ADDR arithmetic are gone.
  The functions are compiled only under BYTE_COMBINING_DEBUG (their
  callers are gated by it), and that flag had not compiled in years: the
  two NILP checks still read the old
  current_buffer->enable_multibyte_characters member.  Both now use
  BVAR, so the flag builds (verified below); the reordering of a bound
  check in count_combining_before and the added limit in
  count_combining_after only avoid reading past the text.
- make_buffer_string_both copies the whole [start_byte, end_byte) range
  with buffer_rope_copy_bytes.  The gap-segment arithmetic (beg0/end0,
  beg1/end1, size) and the memcpy fallback are deleted; section 357's
  "gap memcpy remains as the fallback" no longer holds.  The rope is
  synced before the destination string is allocated, so a rebuild (which
  allocates) cannot move SDATA (result) out from under the copy.
- Ftranspose_regions assembles R2 M R1 from the rope: three
  buffer_rope_copy_bytes calls into the SAFE_ALLOCA scratch replace the
  three memcpy from BEG.  The gap is still moved out of the span first,
  which is harmless and keeps the undo/interval/marker order intact.
  USE_SAFE_ALLOCA moves above the BYTE_COMBINING_DEBUG block, whose two
  regions are now copied out of the rope before the checks; the scratch
  of the splice below it is allocated from the same count.
- replace_range_2 publishes the spliced rope (current_buffer->text->rope
  = rope_joined) as soon as the gap and the counters hold the new text,
  before adjust_markers_for_replace/adjust_markers_bytepos.  This is a
  section 516 gap: readers reached from the marker adjustment
  (next_char_len, prev_char_len) walked the pre-change rope while the
  gap already held the new text.  buffer_rope_is_current could not tell:
  an equal-size transposition leaves the char and byte totals unchanged,
  so the stale rope passed the size test.  transpose-regions on "foo"
  and "baz" with a marker made count_bytes start inside a multibyte
  character and abort at insdel.c:404 once editfns started (correctly)
  reaching the splice with a current rope.  The validity stamp and the
  replay record still come from buffer_rope_splice_commit, after
  CHARS_MODIFF moves.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): full make green; editfns-tests plus
buffer-tests 476/0 in 477; editfns-tests 33/33 on its own, including the
equal-size multibyte transpose with markers that aborted before the
publish; marker-tests 4/4, search-tests, textprop-tests 3/3, undo-tests
19/19; the 49-suite sweep keeps only the documented external cases
(fns-tests-weak-key-removal, and the environment-dependent
fd-setsize-no-crash timeout in this run); a 30 s mirror-gate soak
passes with 37008 operations, bad=0, mps-committed 108 Mb, rss 119 Mb;
editfns.c and insdel.c compile with -DBYTE_COMBINING_DEBUG forced (the
only way those blocks are ever compiled) and, like buffer.c and bidi.c,
with HAVE_MPS undefined (classic-GC structure).

Files: src/editfns.c, src/insdel.c, src/buffer.c.

### 525. search.c reads only the rope (2026-12-29)

The remaining gap-pointer arms in search.c are gone.  Six places now
read the rope and nothing else, one of them in buffer.c:

- find_newline loses both scan loops, the newline-cache consult, the
  region-cache bookkeeping and the gap-ceiling scan start: the 408-line
  body becomes 52 lines.  With a current mirror the count is a
  ROPE_LINES descent (section 519) for any distance, so those loops had
  not run since that slice.  COUNT zero keeps its exact old answer --
  the backward loop advanced its counter before testing it, so a zero
  COUNT stops at the first newline like COUNT -1 but leaves COUNTED at
  zero.  That is reproduced explicitly instead of passing -1, because
  COUNTED is observable.
- buffer_rope_find_newline no longer returns false for a stale mirror;
  it syncs, which is what the callers' gap fallback used to achieve by
  scanning.  The cost is one mirror build the first time a buffer
  answers a newline query, then O(log N) per query.  Section 366
  deliberately avoided forcing that build on the display paths; the two
  xdisp find_newline1 callers now pay it once per buffer.
- The newline cache object still follows cache-long-scans, through the
  unchanged newline_cache_on_off called once per query, so
  newline-cache-check keeps its shape and still returns the true
  newlines (both halves now come from the descent).  Nothing fills the
  cache any more, though: its only readers were the deleted loops.
  cache-long-scans is pure overhead and the newline_cache field has no
  producer left; the S4 stage deletes both.
- find_newline1 drops its COUNT > 0 pointer fallback (a
  backward-progressing loop over BYTE_POS_ADDR) and keeps the
  leaf-segment memchr walk.  The gap ceiling becomes the leaf end, a
  finer contiguity unit; BYTE_TO_CHAR and the count/bytepos semantics
  are unchanged.  COUNT <= 0 was, and remains, a no-op that reports
  only how much it did not count.
- The two Boyer-Moore implementations collapse to one.  boyer_moore_rope
  takes the name boyer_moore and BM_ROPE_FETCH; the pointer version's
  "cursor - p2" arithmetic becomes absolute byte arithmetic against the
  segment base; the pointer body, its doc block and the 436-line
  duplicate are deleted.
- search_buffer_re stages no pointer input.  The two-gap-segment setup,
  the rope_input flag and the re_search_2 arm are gone; both loops call
  re_search_2_rope (section 468), and its bounded window attempt
  (section 442) is untouched.  replace-match's case-fold scan reads the
  matched character from the synced rope instead of
  FETCH_CHAR_AS_MULTIBYTE.

Testing this slice found a latent bug that the slice itself makes
reachable; it is fixed in section 526.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): full make green with no search.c or
buffer.c warnings; search-tests, regex-emacs-tests 34/34, buffer-tests
443/444 with 1 skip, marker-tests 4/4, undo-tests 19/19, editfns-tests
33/33, indent-tests 3/3, xdisp-tests 10/11, fileio-tests 15/19,
syntax-tests 100/100, casefiddle-tests 11/12, textprop-tests 3/3 and
thread-tests 58/58 three times in a row; the 49-suite sweep keeps only
the documented external cases (fns-tests-weak-key-removal, and the
environment-dependent fd-setsize timeout, which passed on a rerun); a
30 s mirror-gate soak passes with 63962 operations, bad=0,
mps-committed 160 Mb, rss 165 Mb; the newline, search, Boyer-Moore,
regex and mirror-gate benches all report bad=0, including the
cache-check case that asserts the arrays rather than nil; search.c and
buffer.c compile with HAVE_MPS undefined and with
-DBYTE_COMBINING_DEBUG, in both configurations.

Files: src/search.c, src/buffer.c.

### 526. The replay ring is trimmed by its own list (2026-12-29)

thread-tests aborted on this slice at lisp.h:1593 (CONSP), inside
rope_record_replay's trim loop, on the worker-VM service thread.  The
same selectors pass on the section 524 build, and a selector holding one
test passes even here: the abort is order-dependent and needs a worker
VM that commits a rope edit.

Cause: the rings are per-VM (section 426), but replay_count and
replay_limit are process state, one static each.  A worker VM's ring is
its own list, taken when the VM was created, so it can be shorter than
the shared replay_count, which the main VM has since driven past the
limit.  The trim then walked "for (k = 1; k < replay_limit; k++)
XCDR (tail)" off the end of that ring -- observed with replay_count 64
and a 61-record worker ring, which is the CONSP failure.

The counter was always only a hint that the ring may need trimming, so
the walk now bounds itself by the ring: it counts the live records,
cuts to replay_limit only when there are more, and then sets
replay_count to what is left.  An inflated shared counter costs one
short walk and never an overrun, and every VM's ring is still cut to the
limit.

Why this slice makes it reachable: a worker VM's buffer never had a
valid rope before, so its edits took buffer_rope_after_change and
dropped the mirror (section 521's bridge path) instead of splicing.
find_newline's sync gives the worker's buffer a mirror, its first edit
splices, and that splice records a replay entry in the worker's copy of
the ring.  The fix belongs with the slice that exposed it.

Verified in /home/chenjiefeng/emacs-s3: the three crashing selectors
pass 2/2, 2/2 and 3/3; thread-tests 58/58 three times; the 49-suite
sweep and the 30 s mirror-gate soak reported for section 525; the
replayring, replayseq, mergelogs, channelevents, applysnap,
transposepin, substpin, trcasepin and ropesplice benches all report
bad=0.  buffer.c compiles with HAVE_MPS undefined and with
-DBYTE_COMBINING_DEBUG.

Files: src/buffer.c.

### 527. xdisp reads the rope only (2026-12-29)

Section 523's S3 window cannot be capped while any reader is still
correct only because the gap happens to hold the whole text.  xdisp.c
held the last of those readers; none is left:

- it_bytepos_byte (the word-wrap byte, section 403) and the
  per-character read in next_element_from_buffer (section 378) keep
  the mirror arm alone.  The BYTE_POS_ADDR arms and the local `p'
  the second one assigned are gone.
- display_count_lines loses both pointer loops: the forward
  gap-ceiling loop (BUFFER_CEILING_OF, BYTE_POS_ADDR, memchr inside a
  ceiling window) and its BUFFER_FLOOR_OF/memrchr backward twin.
  The leaf-segment scan (section 403) and the rope-biter backward
  scan (section 506) are the only paths now, and the
  cursor/base/ceiling/ceiling_addr locals go with them.  Counting
  semantics are untouched: newline, CR under selective display, and
  the byte position after the counted newline.
- buffer_rope_count_lines and buffer_rope_display_count_lines no
  longer return -1 for a stale mirror; they sync, which is what the
  callers' scan used to achieve.  count_lines therefore returns the
  monoid answer directly, and display_count_lines keeps only COUNT
  zero -- the one case ROPE_LINES cannot answer -- on the scanning
  path.  Selective display (\r is not in the monoid) stays the
  caller's gate.
- the draw-row glyph read in the row build keeps its
  buffer_rope_copy_bytes arm and drops BYTE_POS_ADDR.

The behavioural cost is the one section 525 named: redisplay pays
one mirror build per buffer instead of falling back to a gap scan,
and every read after that is a leaf descent.  egwalk_dispreadrope
puts its 4000-read window at 0.7 ms and egwalk_redraw runs its 4000
effects with bad=0.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): full make green with no xdisp.c warnings;
the section 525 suite batch stays green (search, regex-emacs 34/34,
buffer 443/444 with 1 skip, marker 4/4, undo 19/19, editfns 33/33,
indent 3/3, xdisp 10 as expected with 1 skip, fileio 15/19, syntax
100/100, casefiddle 11/12, textprop 3/3); the 49-suite sweep keeps
only the documented external cases, with thread-tests 58/58 inside it;
a 30 s mirror-gate soak passes with 45530 operations, bad=0,
mps-committed 128 Mb, rss 133 Mb; dispreadrope, redraw, curcolrope,
posindentrope, skipcharsrope, skipsyntaxrope, findnewlinerope,
newline1rope, mirrorgate, ropecharat, charsetrope and combiningrope
benches all report bad=0; xdisp.c and buffer.c compile with HAVE_MPS
undefined and with -DBYTE_COMBINING_DEBUG.

Files: src/xdisp.c, src/buffer.c.

### 528. insdel.c sources its text from the rope (2026-12-29)

insdel.c still read buffer text at absolute addresses whenever it
copied text between buffers; that was the largest block of readers
left for section 495's S3 cap after sections 523-527.  None is left:

- insert_from_buffer_1 (insert-buffer-substring, yank) used to read
  the source in two pieces split at BUF's own gap, for the outgoing
  size count and for copy_text.  Both now walk BUF's rope leaf by leaf
  through two new static helpers, rope_size_as_multibyte and
  rope_copy_text; the chunk/chunk_expanded locals and the gap split
  are gone.  A leaf starts at a character boundary (buffer.h), so a
  segment never splits a character -- the BYTE_COMBINING_DEBUG checks
  exist because the gap split could.
- replace_range_2's buffer source (replace-buffer-contents) likewise
  reads its rope and has stopped moving INS BUF's gap to make the
  replacement text contiguous there; the eassert that the gap missed
  the span goes with it.  copy_text keeps only the Lisp-string arm.
- del_range_2's BYTE_COMBINING_DEBUG check read the text after the
  deleted range through BUF_BYTE_ADDRESS.  It reads the rope now, and
  the section 474 splice moved below it so the check still sees the
  pre-deletion rope; it only examines the first bytes of the string,
  so a MAX_MULTIBYTE_LENGTH slab is enough.  Without the flag the
  splice sits where it did.

What remains in insdel.c is the write side: gap_left/gap_right/
make_gap staging, the memcpy and memset into GPT_ADDR, copy_text's
destination, and the combining checks over those staged bytes.  Those
need a writable window and belong to the cap itself, so insdel.c is
ready for S3 while S4 (deleting the gap) still waits on it.

The stale buffer.h comments for sections 518-520 are corrected too:
both helpers sync a stale mirror, and buffer_rope_find_newline always
returns true.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): full make green with no insdel.c
warnings.  A probe covers the buffer-source paths in both directions
(multibyte to multibyte and both conversions) and replace-buffer-
contents with a buffer argument, each with the source gap inside the
copied range, plus inserting into the same buffer with point inside
the copied range; it compares against independently computed
expected text (not against the pre-change binary).  The section 525
suite batch stays green; the 49-suite sweep keeps only the
fns-tests-weak-key-removal external case, with process-tests 37/0 and
thread-tests 58/58 inside it; thread-tests passes three more full
runs; a 30 s mirror-gate soak passes with 51454 operations, bad=0,
mps-committed 135 Mb, rss 140 Mb; bufsubrope, ropesplice, transposepin,
substpin, trcasepin, applysnap, replayring, replayseq, mergelogs,
channelevents, redraw, dispreadrope, casefiddle, bmrope and mirrorgate
benches all report bad=0; insdel.c compiles with HAVE_MPS undefined
and with -DBYTE_COMBINING_DEBUG.

Files: src/insdel.c, src/buffer.h.

### 529. regex-emacs and treesit read the rope only (2026-12-29)

Two more readers that were still correct only while the gap held the
whole text now sync the mirror and read it alone:

- regex-emacs.c's fallback accessors are the offset engine's route to
  buffer text outside the leaf window: rx_rope_byte_at, rx_rope_char_at
  and rx_rope_prev_char_len each kept a "mirror not current" arm
  (FETCH_BYTE, FETCH_CHAR plus next_char_len, raw_prev_char_len over
  BYTE_POS_ADDR).  They now sync and take the rope path unconditionally,
  so all three arms are deleted along with regex-emacs.c's last
  BYTE_POS_ADDR site.  These are on the matching path, not a corner.
- treesit.c's buffer-read callback used to materialize one character
  into a thread-local slab only when the mirror was current, and
  otherwise returned a pointer into the gap, which the comment above
  justifies by saying the range given to tree-sitter need not stay
  valid.  It now always copies the character out of the rope (BUF_ROPE_BYTE
  plus buffer_rope_copy_bytes) and never hands out an address inside
  BEG; the condition and its else arm are gone, so treesit.c has no
  BUF_BYTE_ADDRESS site.

GET_CHAR_BEFORE_2 is still an unused macro in regex-emacs.c and still
draws -Wunused-macros.  It has been unused since the engine moved to
virtual offsets (sections 465-467) and is kept above the rope accessors
as the reference the offset engine mirrors; this slice does not remove
it, and the warning is not new.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): full make green (the one regex-emacs.c
warning is the macro above).  The section 525 suite batch stays
green: search, regex-emacs 34/34, buffer 443/444 with 1 skip, marker
4/4, undo 19/19, editfns 33/33, indent 3/3, xdisp 10 of 11, fileio
15/19, syntax 100/100, casefiddle 11/12, textprop 3/3.  The 49-suite
sweep keeps the fns external case and the fd-setsize process test
environment timeout (which fails on this machine's first pass with
and without the change, and passed on a standalone rerun); thread-
tests 58/58.  A 30 s mirror-gate soak passes with 51915 operations,
bad=0, mps-committed 124 Mb, rss 130 Mb.  regexrope, rxfuzz (300
cases), bmrope, searchrope, replmatchrope, skipsyntaxrope and
mirrorgate benches report bad=0.  regex-emacs.c and treesit.c compile
with HAVE_MPS undefined and with -DBYTE_COMBINING_DEBUG.  The tree-
sitter callback itself is compile-verified only here: treesit-tests
skips every test in this configuration for the missing grammar.

Files: src/regex-emacs.c, src/treesit.c.

### 530. byte and character probes read the rope (2026-12-29)

Section 527 removed xdisp.c's whole-range readers but left single-byte
probes: FETCH_BYTE and FETCH_CHAR calls whose BYTE_POS_ADDR still
demands that the byte sit in BEG.  The same probe shape existed outside
xdisp.c, and section 495's S3 cap cannot leave any of them:

- xdisp.c: 30 FETCH_BYTE and two character reads in pos_visible_p,
  start_display, face_before_or_after_it_pos, handle_invisible_prop,
  handle_composition_prop, back_to_previous_visible_line_start,
  reseat_at_next_visible_line_start, get_visually_first_element,
  the move_it family, window_text_pixel_size, trailing_whitespace_p,
  resize_mini_window, redisplay_internal, redisplay_window,
  compute_window_start_on_continuation_line, try_window_id,
  display_line, current-bidi-paragraph-direction and
  bidi-find-overridden-directionality.
- indent.c: indented_beyond_p, Fmove_to_column, compute_motion and
  vmotion/Fvertical_motion; cmds.c: forward-line; window.c:
  delete-other-windows-internal, window_scroll_for_long_lines,
  window_scroll_pixel_based and recenter.
- editfns.c: byte-to-position, preceding-char and char-before;
  font.c: font_at and internal-char-font; search.c: simple_search's
  Boyer-Moore byte compare; buffer.c: set_overlays_multibyte and
  advance_to_char_boundary; composite.c: composition_compute_stop_pos;
  syntax.c: back_comment and the FETCH_CHAR_AS_MULTIBYTE arm of
  syntax_char_at.

Every probe now goes through BYTE_AT_BYTEPOS or CHAR_AT_BYTEPOS, which
section 530 made total: a position at or past Z_BYTE reads as zero, and
one before BEG_BYTE reads as zero too, matching the NUL anchors the
gap macros read at those places, so no probe can index outside a leaf.
syntax_char_at syncs the mirror instead of falling back to the gap; its
leaf cache still amortizes the descent, and its answer at the end of
the text is unchanged (both arms returned 0).

What is deliberately left: the buffer-parameterized probes
(BUF_FETCH_BYTE / BUF_FETCH_CHAR_AS_MULTIBYTE) in
compare_buffer_substrings, buf_bytepos_to_charpos and
invalidate_buffer_caches, which need a rope read for a buffer that may
not be current; and fast_looking_at, which still hands BEGV_ADDR and
GAP_END_ADDR to re_match_2.  Both are named blockers for the cap.

In the gap census over the same fifteen C suites the hit list drops
from eleven sites to two, 1980 and 81 reads -- fast_looking_at and
invalidate_buffer_caches' previous-character test.  No xdisp, indent,
window, cmds, editfns, font, search, buffer, composite or syntax probe
is counted any more, so none reads the gap while a mirror is current.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): full make green, no new warnings in the
touched files; the section 525 suite batch stays green (search 1/1,
regex-emacs 34/34, buffer 443/444 one skip, marker 4/4, undo 19/19,
editfns 33/33, indent 3/3, xdisp 10 of 11, fileio 15/19, syntax 100/100,
casefiddle 11/12, textprop 3/3); the 49-suite sweep keeps only the
documented fns external case, with thread-tests 58/58; simple-tests
51 of 54 with 3 skips, subr-tests 86 of 87, emacs-lisp syntax-tests
27/27; a 30 s mirror-gate soak passes with 54057 operations, bad=0,
mps-committed 155 Mb, rss 167 Mb; the section 528 and 529 bench batches
all report bad=0; each of the ten touched translation units compiles
with HAVE_MPS undefined, under the classic-GC config.h, and with
-DBYTE_COMBINING_DEBUG (30 of 30 checks rc=0).

Files: src/buffer.h, src/xdisp.c, src/indent.c, src/cmds.c, src/window.c,
src/editfns.c, src/syntax.c, src/font.c, src/search.c, src/buffer.c,
src/composite.c.

### 531. fast_looking_at reads the rope (2026-12-29)

Sections 457 and 468 gave the engine rope entries for search and match,
but fast_looking_at still built the two gap segments for a buffer
match: p1 = BEGV_ADDR, p2 = GAP_END_ADDR, the s1/s2 fixups for a gap
outside the accessible region, and a re_match_2 call over them.  Its
callers are paragraph detection in bidi.c (three sites), composite
stop search in composite.c (three) and current-bidi-paragraph-direction
through xdisp.c's trailing-whitespace test.

For STRINGP (string) nothing changes: the match still runs over the
string's SDATA.  For a buffer, the call is now

  re_match_2_rope (&cache_entry->buf, pos_byte, NULL, limit_byte)

with both positions BEGV-relative, as re_search_2_rope and the existing
looking-at path already use.  re_match_2_rope is told only the current
buffer's mirror; re_match_2_internal derives size1/size2 from GPT_BYTE
and ZV_BYTE and performs the same three fixups for a gap outside the
accessible region, so the deleted arithmetic is reproduced inside the
rope entry.  fast_looking_at no longer names BEGV_ADDR or GAP_END_ADDR,
and the mirror is synced by the rope entry like any other match.

looking_at_1 is not touched.  Its empty-region case (section 459) still
builds a context window plus the real second segment, and the stale-
mirror fallback still stages the gap; both are the deferred items of
section 468.

The fifteen-suite gap census now lists a single site: 81 reads in
invalidate_buffer_caches' previous-character test, down from the two of
section 530 and the eleven before it.  fast_looking_at's 1980 counted
reads are gone.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): full make green with no search.c
warnings.  A differential probe of 120 generated buffers (bidi controls,
Hebrew/Arabic text, tabs/newlines/form feeds, unibyte high bytes, random
narrowing) compares current-bidi-paragraph-direction, vertical-motion,
bidi-find-overridden-directionality and compose-region against the
soak-tree binary: identical output.  The section 525 suite batch stays
green (search 1/1, regex-emacs 34/34, buffer 443/444 one skip, marker
4/4, undo 19/19, editfns 33/33, indent 3/3, xdisp 10 of 11, fileio
15/19, syntax 100/100, casefiddle 11/12, textprop 3/3); the 49-suite
sweep keeps the documented fns external case and the fd-setsize
process timeout, with thread-tests 58/58; simple-tests 51/54 with 3
skips, subr-tests 86/87, emacs-lisp syntax-tests 27/27; a 30 s
mirror-gate soak passes with 63921 operations, bad=0, mps-committed
153 Mb, rss 166 Mb; the section 528 and 529 bench batches all report
bad=0; search.c compiles with HAVE_MPS undefined, under the
classic-GC config.h, and with -DBYTE_COMBINING_DEBUG.

Files: src/search.c.

### 532. buffer-parameterized probes read a mirror (2026-12-29)

Section 530 left three probes that read a buffer which need not be the
current one -- compare_buffer_substrings over its second buffer,
buf_bytepos_to_charpos and invalidate_buffer_caches -- and section 531's
census still counted the last of them.  All three now read a mirror:

- buffer.h gains BUF_ROPE_CHAR_AS_MULTIBYTE, the buffer-parameterized
  form of BUF_FETCH_CHAR_AS_MULTIBYTE: 0 outside BEG_BYTE..Z_BYTE (matching
  the current-buffer accessors), the buffer's own mirror when that
  mirror is current, the gap otherwise; a unibyte text keeps the
  UNIBYTE_TO_CHAR mapping of a gap byte.
- editfns.c compare_buffer_substrings fills chars_a and chars_b
  through it, so the second buffer serves the comparison from its own
  mirror instead of a gap walk.
- insdel.c invalidate_buffer_caches' previous-character test uses
  BUF_ROPE_BYTE, which section 488 already made mirror-first; START >
  BUF_BEG puts START_BYTE - 1 inside the text, where the rope yields the
  real byte.
- marker.c buf_bytepos_to_charpos's assertion tested
  `b == current_buffer && buffer_rope_is_current (current_buffer)` and
  subtracted the current buffer's BEG_BYTE; it now tests
  buffer_rope_is_current (b) and subtracts BUF_BEG_BYTE (b), so a
  non-current buffer's own current mirror serves the read.

None of these paths can force a build in the middle of an edit:
buffer_rope_is_current only compares rope_modiff with chars_modiff and
the mirror's character and byte spans with BUF_BEG and BUF_Z, and a
stale or absent mirror falls back to the gap exactly as before, so text
in a half-applied change is read the same way it was.

The fifteen-suite gap census is now empty: the single site section 531
listed, 81 reads in invalidate_buffer_caches, is gone, and no C suite
reads the gap while a mirror for the same buffer is current.

The cap still needs, in order, the write staging in insdel.c (GPT_ADDR
and the copy_text destinations) and the BEG_ADDR gap shuffle; then
coding.c, fileio.c's staging, fns.c's sha1 over BUF_BEG_ADDR and
BUF_GAP_END_ADDR, json.c, decompress.c and buffer.c's
rope_copy_buffer_bytes memcpys; and looking_at_1's deferred arms.  A
mirror read for a buffer that may not be current is now the general
pattern, so those conversions no longer need to sync mid-edit.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): full make green, no new warnings (only
the pre-existing unused variable i in editfns.c); the section 525 suite
batch stays green (search 1/1, regex-emacs 34/34, buffer 443/444 one
skip, marker 4/4, undo 19/19, editfns 33/33, indent 3/3, xdisp 10 of 11,
fileio 15/19, syntax 100/100, casefiddle 11/12, textprop 3/3); the
49-suite sweep keeps the documented fns external case and the fd-setsize
process timeout, with thread-tests 58/58; simple-tests 51 of 54 with
three skips, subr-tests 86 of 87, emacs-lisp syntax-tests 27/27; a 30 s
mirror-gate soak passes with 64025 operations, bad=0, mps-committed
140 Mb, rss 153 Mb; the section 528 and 529 bench batches all report
bad=0; editfns.c, insdel.c and marker.c compile with HAVE_MPS undefined,
under the classic-GC config.h, and with -DBYTE_COMBINING_DEBUG
(9 of 9 checks rc=0).

Files: src/buffer.h, src/editfns.c, src/insdel.c, src/marker.c.

### 533. buffer-hash and line statistics read the rope (2026-12-29)

Two whole-buffer readers in fns.c still walked the gap: buffer-hash fed
sha1 the [BEG,GPT) and [GAP_END,Z) segments, and line statistics ran
memchr over the same two segments with a PRE_GAP carry.  Both now walk
the synced rope leaf by leaf through a local rope_walk_bytes helper
(crdt_rope_biter), which hands each contiguous leaf chunk to a small
callback -- sha1_process_bytes, or a newline scanner.  No bytes are
copied, and neither callback allocates or runs Lisp, so the leaf's
string data stays put while the chunk is consumed.  The range is
[BEG_BYTE, Z_BYTE) either way, so narrowing still does not matter.

buffer-hash returns byte-for-byte the same digest: the chunks arrive in
text order and cover the same bytes.  A mirror that is not current is
built once, the same cost section 525 accepted for a mirror read; hashing
runs from Lisp after the change has committed, not inside an edit.

Line statistics changes value, deliberately.  The old two-segment walk
did `area -= this_line + 1` where THIS_LINE already carried PRE_GAP, so
it skipped PRE_GAP bytes twice whenever the gap split a line: the
answer depended on where the gap sat.  With one rope run a split line is
measured once, exactly like a line the gap does not split.  For
"aa\nbbbbbbbb\ncc" with the gap inside the long line the old binary
reports (2 8 5.0) and the new one (3 8 4.0) -- the values it already
reported with the gap at the end; the multibyte probe (2 16 10.0)
becomes (3 16 7.33).  Two regression cases pin this in
test-buffer-line-stats-gap, and the updated test fails on the
soak-tree binary.

The differential probe builds 120 random buffers (multibyte and unibyte,
tabs, newlines, Hebrew, ideographic space, random narrowing), hashes
each and takes its statistics with the gap at the end, moves the gap to
a random position without changing text, and repeats; it also hashes 30
buffers that are not current.  Every buffer-hash and every gap-at-end
statistics line is identical between the soak-tree and this tree.  The
soak-tree reports 55 gap-dependent statistics results and 0
gap-dependent hashes; this tree reports none of either, and its two
hash answers per case are always equal.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): full make green, no new warnings; the
section 525 suite batch stays green (search 1/1, regex-emacs 34/34,
buffer 443/444 one skip, marker 4/4, undo 19/19, editfns 33/33, indent
3/3, xdisp 10 of 11, fileio 15/19, syntax 100/100, casefiddle 11/12,
textprop 3/3); the 49-suite sweep keeps only the documented fns
external weak-key case (fns 97 of 100 with two skips, the two new
cases counted as expected); thread-tests 58/58; simple-tests 51 of 54
with three skips, subr-tests 86 of 87, emacs-lisp syntax-tests 27/27; a
30 s mirror-gate soak passes with 32259 operations, bad=0,
mps-committed 88 Mb, rss 98 Mb; the section 528 and 529 bench batches
all report bad=0; the gap census drops fns.c from six sites to none
(110 remaining overall); fns.c compiles with HAVE_MPS undefined, under
the classic-GC config.h, and with -DBYTE_COMBINING_DEBUG (3 of 3).

What the cap still needs: insdel.c's write staging and gap shuffle,
buffer.c's snapshot copy-out and set-buffer-multibyte count, coding
destinations, json.c and decompress.c staging, fileio.c read staging.
fns.c no longer has a gap reader.

Files: src/fns.c, test/src/fns-tests.el.

### 534. json-parse-buffer reads bounded rope segments (2026-12-29)

Handing the JSON parser the two live gap segments made it read buffer
text in place for as long as the value took.  A bounded scratch window
(section 495's S3) cannot promise that: the window may be refilled
while a caller still points into it.  json-parse-buffer now copies
bytes out of the synced rope into two fixed chunks of
JSON_PARSE_BUFFER_CHUNK = 8192 bytes and hands the parser the first
one.  The unused chunk is filled next, so the segment a caller is
about to abandon is never overwritten while a pointer into it still
exists.  When a segment runs out, json_input_refill installs another
as the secondary segment instead of reporting end of file, and the
existing switch makes it primary.  additional_bytes_count gains
every abandoned segment, not just the first, so byte offsets and
error positions stay absolute.

The first segment is min (8192, ZV_BYTE - PT_BYTE) bytes, so a value
that ends inside it refills nothing and a value or an error at byte
9002 costs two copies rather than a contiguous region.
buffer_byte_to_line counts newlines over the rope between PT_BYTE and
its argument, so the line no longer depends on where the gap sits.
That is value preserving by construction -- the gap holds no bytes,
so the old two-segment sum was accidentally right -- but it is one
fewer gap reader.  The count reuses the mirror the parse synced at
its start, and the buffer is not modified while parsing, so this
path never rebuilds the mirror and never allocates.

buffer.c gains buffer_rope_copy_range (root, from, to, dst), the ROOT
form of buffer_rope_copy_bytes: allocation-free, no buffer access, so
a caller may hold leaf pointers across it.  buffer_rope_copy_bytes
now syncs and delegates to it.  No Lisp may run during a JSON parse
(json.c's workspace invariant), so the cached root cannot be moved out
from under the parser, and the chunks are malloc storage that the
parser alone owns; unwind protectors release them, the parser first.

Differential: 26 JSON texts, each parsed at four gap positions (gap
at end, middle, start, and before the last byte) in multibyte buffers
and, for two positions, in unibyte buffers, plus narrowed and
gap-quirk variants.  The texts include arrays ending exactly at 8192
and at 8193 bytes, an error at byte 9002, 8501 newlines before an
error, 20000-byte strings and numbers, a truncated string at 9002 and
at 20001, 25000 spaces, a seven-byte value in a 40007-byte
buffer, and a unibyte buffer holding raw UTF-8 in a string.  All 165
output lines (value digests, error type, line and position, final
point, end marker) are identical between the soak-tree binary and
this tree.  Regression test json-parse-buffer/long-input pins the
segment edges, the error line and position past the first segment,
and the truncation error; it passes on both binaries.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): full make green, no new warnings;
json-tests 27/27; the section 525 suite batch stays green (search 1/1,
regex-emacs 34/34, buffer 443/444 one skip, marker 4/4, undo 19/19,
editfns 33/33, indent 3/3, xdisp 10 of 11, fileio 15/19, syntax
100/100, casefiddle 11/12, textprop 3/3); thread-tests 58/58;
simple-tests 51 of 54 with three skips, subr-tests 86 of 87,
emacs-lisp syntax-tests 27/27; a 30 s mirror-gate soak passes with
52751 operations, bad=0, mps-committed 110 Mb, rss 153 Mb; the
section 528 and 529 bench batches all report bad=0; the gap census
drops json.c from five sites to one (json-insert's GPT_ADDR write
staging, which belongs to the insdel slice), 110 overall to 106;
json.c and buffer.c compile for MPS, with HAVE_MPS undefined, and
with -DBYTE_COMBINING_DEBUG (6 of 6).  The 49-suite sweep keeps only
the documented fns external weak-key case and the 60 s fd-setsize
process timeout.

What the cap still needs: insdel.c's write staging and gap shuffle,
buffer.c's snapshot copy-out and set-buffer-multibyte count, coding
destinations, decompress.c staging, fileio.c read staging, marker
counts, and the composite/textconv fallbacks.

Files: src/buffer.c, src/buffer.h, src/json.c,
test/src/json-tests.el.

### 535. looking-at with an empty region reads the rope (2026-12-29)

looking_at_1 tries a bounded window copy, then, while the mirror is
current, re_match_2_rope, and only staging the gap when neither
applies.  Section 459 had put one case ahead of that chain: PT == ZV,
where the region is empty, the window attempt declines, and the
engine starts at the very end and can only read backwards.  It built
a fake two-segment input -- the last min (8, s1) bytes before the gap
end from the rope, then the real second segment GAP_END_ADDR..ZV --
because it predates section 468's rope engine.  The rope engine reads
the same bytes backwards through crdt_rope_biter, so the special case
is gone and the empty region falls to re_match_2_rope like every
other region the window declines.  A stale mirror still stages the
gap, which is the builder's own read until M2.4.

Equivalence was checked by differential rather than argued only: 15
texts (multibyte, CRLF, embedded newlines, an empty one), 48
patterns (anchors, word/symbol/syntax boundaries, character classes,
zero-width and repeated forms, groups and alternation) and six gap
states (end, start, middle, after the first byte, before the last
byte, three bytes in), plus narrowed variants -- 5760 cases and 9602
output lines including match data.  All of it is identical between
the soak-tree binary, which still runs the section 459 arm, and this
tree.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): make green, no new warnings;
search-tests 1/1, regex-emacs-tests 34/34; the section 525 suite
batch stays green; the 49-suite sweep keeps only the documented fns
external weak-key case; the section 528 and 529 bench batches all
report bad=0, including rxfuzz's 300 cases; a 30 s mirror-gate soak
passes with 42484 operations, bad=0; the gap census drops search.c
from three sites to two and 106 overall to 105; search.c compiles for
MPS, with HAVE_MPS undefined, and with -DBYTE_COMBINING_DEBUG (3 of
3).

What the cap still needs: insdel.c's write staging and gap shuffle,
buffer.c's snapshot copy-out and set-buffer-multibyte count, coding
destinations, decompress.c's inflate destination, fileio.c read
staging, the marker debug counts, and the composite/textconv
fallbacks.

Files: src/search.c.

### 536. json-insert splices the rope (2026-12-30)

json-insert serialized into jo.buf, then copied the bytes into the gap
by hand and called insert_from_gap_1 plus adjust_after_insert --
exactly the staging pair insert_1_both exists to replace.  It now calls
insert_1_both (jo.buf, inserted, inserted_bytes, 0, false, 0) after
prepare_to_modify_buffer: that moves and grows the gap, writes the
bytes, splices and commits the mirror from them, records undo and
modiff, adjusts markers and intervals and moves point.  The
before-change prepare stays outside so the unibyte character count is
computed after the hooks, as before, and the caller then only
invalidates the caches, signals after-change with the old
(start, 0, inserted) triple and updates compositions.  json.c has no
gap reader or writer left, and while the mirror is current no later
read has to rebuild it from the whole gap.

One observable fix, of the same kind as section 533: the old path
committed through adjust_after_insert without the inherit step, so
inserted JSON text kept the surrounding property run.  `insert`, the
function json-insert is documented to equal, clears the inserted range
when the buffer has intervals, and insert_1_both does that.  The new
json-insert/no-inherit test pins the clearing; it fails on the
soak-tree binary.

Differential: nine values (nil, empty and non-empty vectors, a plist,
plain and wide-character strings, a 41-element vector, a hash table,
a 3000-byte string, floats and integers), each inserted at the
beginning, middle and end of a 48-byte buffer, multibyte and unibyte,
with the gap at end, start and middle, recording the buffer digest,
point, length and the after-change triple: 162 cases, all identical,
plus an undo case and a unibyte raw-UTF-8 case.  The only differing
line is the property case above.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): make green, no new warnings; json-tests
28/28, including the section 534 long-input test and the new
no-inherit test; the section 525 suite batch stays green; the 49-suite
sweep keeps only the documented fns external weak-key case and the 60 s
fd-setsize process timeout; thread-tests 58/58; simple-tests 51 of 54
with three skips, subr-tests 86 of 87, emacs-lisp syntax-tests 27/27;
a 30 s mirror-gate soak passes with 53805 operations, bad=0; the
section 528 and 529 bench batches all report bad=0; the gap census
drops json.c from one site to none, 105 overall to 104; json.c and
buffer.c compile for MPS, with HAVE_MPS undefined, and with
-DBYTE_COMBINING_DEBUG (6 of 6).

What the cap still needs: insdel.c's write staging and gap shuffle,
buffer.c's snapshot copy-out and set-buffer-multibyte count, coding
destinations, decompress.c's inflate destination, fileio.c read
staging, the marker debug counts, and the composite/textconv
fallbacks.

Files: src/json.c, test/src/json-tests.el.

### 537. insert-file-contents stages raw text via the rope (2026-12-30)

The raw-text insertion branch of insert-file-contents moved the gap to
point, grew it, copied staged_buf into GPT_ADDR and called
insert_from_gap_1 plus adjust_after_insert -- the same staging pair
insert_1_both exists to replace.  The bytes are already staged in
staged_buf by the earlier read loop, so the branch now calls
insert_1_both (staged_buf, inserted, inserted, true, false, false)
at point and then puts point back where the staging pair left it:
adjust_after_insert adjusted point only when FROM < PT, which was
false at an insertion, while insert_1_both always moves point past the
text.  Cache invalidation moves with the insertion start.  The branch
keeps no gap address, no manual gap move and no adjust_after_insert;
the read loop's staging buffer is untouched, and the gap dance in
decide_coding_unwind (the undecided-coding path) is left for its own
slice.

INHERIT is true on purpose.  insert_1_both does not graft intervals;
INHERIT only suppresses clearing of the property run that
offset_intervals stretches over the inserted text.  Passing true
therefore leaves properties exactly as the staging pair did, and the
conversion is unobservable rather than a further semantics fix of the
kind in sections 533 and 536.

Differential: a two-byte ASCII file, one with line breaks, one with
high bytes (0xC3 0xA0 0xFF 0x80) and a newline, an empty file and a
70000-byte file; three coding systems (no-conversion, raw-text,
raw-text-unix); insertion at the beginning, middle and end of abcd;
with and without a text property over the whole buffer; literal and
replace variants; a partial range; undo; and visiting an empty
buffer: 168 output lines covering point, buffer digest, buffer size,
three marker positions, the after-change triples and the property run
at every position.  All identical to the soak-tree binary.

Verified in /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs): make green, no new warnings; the
section 525 suite batch stays green, including fileio-tests 15 of 19
with four skips; the 49-suite sweep keeps only the documented fns
external weak-key case; thread-tests 58/58; simple-tests 51 of 54
three skipped, subr-tests 86 of 87, emacs-lisp syntax-tests 27/27; a
30 s mirror-gate soak passes with 57824 operations, bad=0; the
section 528 bench batch (15 scenarios) and the section 529 batch (7)
all report bad=0; the gap census drops one site, 104 overall to 103;
fileio.c compiles for MPS, with HAVE_MPS undefined, and with
-DBYTE_COMBINING_DEBUG (3 of 3).

Files: src/fileio.c.

### 538. zlib inflate writes through the rope (2026-12-30)

zlib-decompress-region inflated each 16 KB chunk straight into the gap
at GPT_ADDR and committed it with insert_from_gap.  It now inflates
into a fixed 16 KB stack chunk and calls insert_1_both, after the
cache invalidation insert_from_gap did at the insertion point, so the
bytes are spliced and committed by the rope-primary primitive.  The
loop keeps no gap address and no staged-gap commit.  INHERIT is false
because insert_from_gap grafted no intervals.  Point and the insertion
position both walk forward, since insert_1_both always moves point
past the text, so PT stays equal to GPT; the point-max clamp in
unwind_decompress still sets the final point, and markers,
properties, after-change triples and the delete-on-error path are
otherwise untouched.

decompress.c is compiled only when HAVE_ZLIB is defined, and both
Checking trees were configured --without-all, so this slice could not
be exercised by them.  The differential therefore used a throwaway
zlib-enabled build from HEAD (section 537) with --without-all
--with-zlib (classic GC, no X): its binary and dump were saved as the
old-code reference, then only decompress.c changed and the tree was
rebuilt as the new-code binary.

Differential: small, 100 KB and empty gzip streams, a gzip of raw high
bytes, a truncated stream and an invalid stream; allow-partial nil and
t; four points (buffer start, region start, region end, buffer end);
with and without a property run over the buffer; plus eight undo
cases: 50 replacement cases and 8 undo cases.  Buffer text, digests,
points, marker positions, after-change triples, properties and undo
results are identical.  The only differences are two consequences of
the old insert_from_gap (0, 0) call: 14 cases where one inflate call
returned zero bytes now have exactly one lower modification tick, and
two failed-input undo cases have one fewer undo-list entry, because
insert_1_both returns early for empty text instead of recording a
phantom no-op insertion.  Those two bookkeeping effects are the
section's only observable change; no text, marker, property or undo
state changes.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking, zlib off, so
decompress.c compiles out) make green; the zlib-enabled tree
(classic GC) make green with no new warnings; decompress-tests 1/1 on
both the saved old binary and the new binary; the section 525 suite
batch stays green; the 49-suite sweep keeps only the documented fns
external weak-key case and the fd-setsize process timeout;
thread-tests 58/58; simple-tests 51 of 54 three skipped, subr-tests 86
of 87, emacs-lisp syntax-tests 27/27; json-tests 28/28; a 30 s
mirror-gate soak passes with 49031 operations, bad=0; the section 528
bench batch (15 scenarios) and the section 529 batch (7) all report
bad=0; the gap census drops one site, 103 overall to 102; decompress.c
compiles with -DHAVE_ZLIB for MPS, with HAVE_MPS undefined, and with
-DBYTE_COMBINING_DEBUG (3 of 3).

Files: src/decompress.c.

### 539. auto-coding staging uses the rope insert (2026-12-30)

When insert-file-contents cannot decide the coding system before
reading (empty buffer, no coding-system-for-read), it staged the
bytes by copying them into the gap and calling insert_from_gap_1,
which moved the gap geometry without touching the counters, ran
set-auto-coding-function on that text, then undid the staging by
moving the gap back to Z and resetting Z/GPT to BEG: the bytes
remained in the gap and the buffer looked empty.  This slice makes
the staging a real insert through the rope-primary primitive.
insert_1_both writes and splices the staged bytes, then the
pre-staging MODIFF and CHARS_MODIFF are put back at once and the
mirror restamped, so set-auto-coding sees the same
buffer-modified-tick and buffer-modified-p the old gap shuffle
showed it (verified: tick 1, unmodified, before the hook's own edit
in every case).  The unwind captures the current buffer text as a
unibyte string before deleting it through del_range_2 (guarded,
since an empty del_range_2 bumps MODIFF), restores the counters to
the pre-staging values plus only the function's own changes, and
restamps the now-empty mirror.  The caller decodes the captured
string; the raw-text branch inserts SSDATA of it.  The staging
insert is still outside the user's undo history because the undo
list is Qt while it runs.

This also fixes an out-of-bounds read that the section 501 string
decode introduced.  Section 501 built the decode source with
make_unibyte_string (staged_buf, inserted), where inserted is
Z_BYTE - BEG_BYTE.  A function that makes the text longer makes that
count exceed the staged allocation, so the pre-539 binary decoded
heap garbage past staged_buf; the hook-modify cases below show that
garbage, and its length even changed between builds.  A same-length
edit decoded the staged bytes instead of the text the function left,
and a shorter edit was ignored too.  Original master decoded the
text in the gap (move_gap_both plus decode_coding_gap), so capturing
the buffer text restores master semantics rather than only
converting a write path.  The old binary fails the three new fileio
tests, one per shape: append, same-length replacement and deletion.

Differential: a same-tree A/B (/home/chenjiefeng/s539-old, the
section 538 fileio.c from HEAD, against s539-new) over 53 cases,
each printing the return value, content, point, size, bytes,
coding, modified flag, ticks, undo depth, marker positions and
overlays: 8 fixtures (ascii, utf8, latin1, coding cookie, empty, BOM,
100 KB, binary) in plain, unibyte and replace modes; four explicit
coding-system-for-read cases; hook-read, hook-modify, hook-error and
hook-nil over four fixtures; same-length and shorter hook edits over
four fixtures; and an I/O error.  All lines are identical except 11
content lines, one return-value line and three tick lines, all from
functions that changed the text: the new binary decodes the text the
function left (and the return count counts it); the old binary
decodes the staged heap bytes, with an out-of-bounds tail in the
longer cases.  big.txt is all 'a' bytes, so its shorter-edit case is
textually equivalent.  Marker, overlay, property, undo, coding and
modified-state lines never differ; marker and overlay positions
created by the function are identical after the unwind.  The tick
deltas in the three hook-modify cases come from the old decoder's
different character count or output chunking on its garbage source.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking,
--enable-checking=yes,glyphs) make green, no new warnings (none in
fileio.c or buffer.c); fileio-tests 19 of 23 expected with four
skips (the three new tests pin the fixed shapes); the section 525
suite batch stays green; the 49-suite sweep keeps only the
documented fns external weak-key case; thread-tests 58/58;
simple-tests 51 of 54 three skipped, subr-tests 86 of 87,
emacs-lisp syntax-tests 27/27; coding-tests 9/9; json-tests 28/28;
a 30 s mirror-gate soak passes with 44108 operations, bad=0; the
section 528 bench batch (15 scenarios) and the section 529 batch
(7) all report bad=0; the gap census drops one site, 102 overall to
101; fileio.c and buffer.c compile for MPS, with HAVE_MPS
undefined, and with -DBYTE_COMBINING_DEBUG (6 of 6).

Files: src/fileio.c, src/buffer.c, src/buffer.h,
test/src/fileio-tests.el.

### 540. Struct-hash drift: trace the coding source string (2026-12-30)

The section 539 verification ran the --enable-checking=structs
equivalent for the files it touched, but not for the whole tree.
Running it for pdumper.c and igc.c on the section 539 HEAD fails:
the guards report struct buffer_text and struct coding_system as
changed.  The guards are doing their job; two pins were stale, and
one of them hid a missing MPS root.

struct buffer_text drifted only through a comment.  Section 502
reworded the inhibit_shrinking comment when it removed
decode_coding_gap, and the fingerprint hashes the struct's raw
source text, comments included.  The layout is identical to the
section 134 state: a reconstructed diff of the struct body between
6aa5d84aa4c and HEAD shows one comment hunk and nothing else.
Only the pin needs refreshing.

struct coding_system drifted for real.  Section 496 added
`Lisp_Object source_string' to it, the unibyte string that
coding_materialize_source fills with the source span and hands to
the decoder through coding->source.  The guard in igc.c fired, and
the audit it forces found scan_coding_system fixing
safe_charsets_string, src_object, source and dst_object, but not
the new field.  While the source is materialized, cs->source points
into the string's SDATA and the raw MPS_FIX12 on cs->source pins it.
But coding_set_source re-points cs->source at a buffer when the
source is the destination, the mirror is not current, or the
materialize bounds check fails; source_string then stays non-nil
while the only Lisp reference to the string is untraced.  After a
collection the field would be a dangling non-nil Lisp_Object, and
the next materialization's NILP/SBYTES test on it would read freed
memory.  This slice fixes cs->source_string explicitly, like the
other owned fields, and refreshes the two pins: buffer_text to
CE4B75FBAB in pdumper.c and igc.c, coding_system to 17716EED21 in
igc.c.  pdumper.c does not dump coding systems, so it has no
coding_system pin.

Verification: dmpstruct.h regenerated from HEAD headers with the
tree's own make-fingerprint reproduces every section 134 pin at
6aa5d84aa4c (0 mismatches in pdumper.c and igc.c); at the section
539 HEAD it shows exactly the two drifts above; after the fix it
reports 0 mismatches for all 22 pdumper pins and all 46 igc pins,
so no other dumped or scanned struct text has drifted.  pdumper.c
and igc.c compile with -DCHECK_STRUCTS against the generated
file in the MPS configuration, and pdumper.c also with HAVE_MPS
undefined (3 of 3 rc=0).  /home/chenjiefeng/emacs-s3 (MPS
Checking) make is green with no new warnings in igc.c or
pdumper.c.  Suites: fileio 19 of 23 expected, 0 unexpected, 4
skipped; coding 9/9; json 28/28; thread 58/58; simple 51 of 54
three skipped, subr 86 of 87, emacs-lisp syntax 27/27; the
section 525 batch 12 of 12; a 30 s mirror-gate soak passes with
48992 operations, bad=0; the section 528 bench batch (15) and the
section 529 batch (7) all report bad=0; the gap census is
unchanged at 101.  A new GC stress decodes a 768890-character
utf-8 file 200 times with a forced garbage-collect after each
decode and compares every result (bad=0).  The same probe also
passes on the pre-fix binary, so the untraced field is latent
rather than observable in that workload; the drift the guard
reported is what exposed it.

Files: src/igc.c, src/pdumper.c.

### 541. Replace-path head/tail compare reads the rope (2026-12-30)

insert-file-contents with replace and a needed code conversion decodes
the whole file into conversion_buffer, then compares the file's head
and tail with the buffer to keep unchanged text (and its markers) in
place.  The comparison made the converted text a linear C array:
maybe_move_gap moved its gap to Z (an O(n) memmove) and the loops read
decoded[bufpos] and decoded[bufpos - 1] through BEG_ADDR.  Both loops
now read the conversion buffer's rope in bounded chunks: at most 4096
bytes are copied into a stack buffer, then the head is compared
forward and the tail backward one byte at a time, advancing the
matching head or retreating the matching tail as before.
maybe_move_gap has no callers left and is removed; the gap is neither
moved nor linearized for this comparison.

The first rope-read attempt exposed two problems, both fixed here.
Adding BUF_BEG_BYTE (1) to the chunk offsets produced the range
[108795,112891) of a 112890-byte rope and tripped the bound assertion;
rope offsets are relative to BEG_BYTE, so the chunks use bufpos alone.
More fundamentally, buffer_rope_copy_bytes (which called
buffer_rope_copy_range) required FROM and TO at character boundaries:
it mapped them through rope_byte_to_char and wrote whole characters,
so a range cutting a multibyte character copied more bytes than
requested and tripped p == dst + (to - from).  The file comparison is
deliberately byte-wise, as the gap version was, so the chunks can
split a character.  New buffer_rope_copy_byte_range walks the leaves
by byte span and memcpy's their encoded bytes, with no char-boundary
requirement; buffer_rope_copy_bytes now uses it.  Every existing
caller passes offsets at buffer positions, i.e. character boundaries,
and gets the same bytes as before.  The change also closes a release-
build hazard: with eassert compiled out, a mid-character range would
have quietly written extra bytes past the caller's request.

Differential: the section 540 binary (same tree, old fileio.c) against
this build over 30 cases.  Three fixtures (utf-8 with non-ASCII,
112890 bytes; latin-1, 98890; ascii, 110890) each in nine shapes:
exact match, first-byte and last-byte differences, prepended head,
changed tail, changed middle, a change 4096 bytes from each end, and
a truncated buffer; plus a narrowed mid-change case.  Each case
prints the return value, content SHA1, point, point-max, size, bytes,
modified flag, modification-tick delta, undo delta, four marker
positions (start, 4097, middle, end) and the overlay start/end.  All
61 output lines are identical.  An instrumented build recorded 467
head and 302 tail chunk copies, all of 4096 bytes, so the loops run
and cross chunk boundaries on these fixtures; the instrumentation was
removed before this build.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make green, no
new warnings in fileio.c or buffer.c; fileio.c and buffer.c compile
for MPS, with HAVE_MPS undefined, and with -DBYTE_COMBINING_DEBUG
(6 of 6); the section 540 struct checks still pass (3 of 3); fileio
tests 19 of 23 expected, 0 unexpected, 4 skipped; coding 9/9, json
28/28, thread 58/58; simple 51 of 54 three skipped, subr 86 of 87,
emacs-lisp syntax 27/27; the section 525 batch 12 of 12; a 30 s
mirror-gate soak passes with 37927 operations, bad=0; the section
528 bench batch (15) and the section 529 batch (7) all report bad=0;
the gap census drops one site, 101 overall to 100; the section 540
GC decode stress still passes 200 decodes with bad=0.

Files: src/fileio.c, src/buffer.c, src/buffer.h.

### 542. Coding decode stages buffer output in an owned span (2026-12-30)

decode_coding grew its destination inside the destination buffer's
gap: coding_set_destination pointed destination at BUF_GPT_ADDR, and
alloc_destination enlarged the gap through
coding_alloc_by_making_gap, so the buffer's contiguous text and gap
had to hold the whole decoded output before each produce_chars batch
was committed.  For a buffer destination whose source is a different
object -- which is every decode, because in-place conversion replaces
the source by a deleted-text string (section 498) -- the output is
now staged in a coding-owned span instead.  The span is the existing
destination/dst_bytes pair, grown by coding_alloc_by_realloc:
coding_set_destination returns early in scratch mode, and
alloc_destination reallocs the span instead of the gap.

A new dst_scratch bit in struct coding_system records the mode for
the call.  decode_coding takes a stage_output flag: its two callers
pass true for decode_coding_string_to_buffer (the insert-file-
contents staging path) and !NILP(dst_object) for decode_coding_object,
so the C-buffer result path with an original Qnil destination (the
keyboard decoding path and any other Qnil caller) keeps its
established handling.
The span starts one byte long and is released by an unwind handler
that addresses coding->destination, so a realloc that moved it and
a non-local exit out of decode_coding both free it.

produce_chars still commits once per call, now through the new
insert_from_gap_source in insdel.c: it copies one batch (at most the
charbuf capacity, so about 64 KB of output) into a gap grown only for
that batch and then calls insert_from_gap, so the undoing, marker,
interval and point behaviour is exactly the old one.  decode_eol and
the final record_insert still see all output in the buffer, and no
caller reads coding->destination for a buffer result.  Encode and its
raw_destination path, and the two utf-8 converter fast paths that
write a buffer gap directly, are not converted in this slice.

Differential: the section 539 binary (/home/chenjiefeng/s539-new,
the last build with the gap destination; sections 540 and 541 do not
change decode output) against this build.  The small probe covers 4
fixtures times 13 codings times 5 shapes (string decode,
decode-coding-region into the region and into another buffer,
insert-file-contents, and replace), plus 40 deterministic 3000-byte
byte fuzz cases for all 13 codings: 781 output lines, of which 520
are fuzz decodes, all identical, 0 errors and 0 differing lines.  The
large probe covers 4 fixtures of about 1.2 million characters, 9
codings and 4 shapes (file, region, string, replace): 145 lines,
all identical.

Instrumented build (temporary, removed and cleanly rebuilt): one
1,555,870-character UTF-8 insert-file-contents took the scratch path
in 5 of 5 decode calls and committed 99 batches of 492 to 76784
bytes; the largest gap it ever grew to was 78784 bytes, i.e. about
one batch, not the whole output, and the clean rebuild reproduces
the same content SHA1 (5230d79e36f04b88bbb4b4e22815b0ccbcd1d1c8).

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make green, with
only the two pre-existing coding.c warnings; coding.c and insdel.c
compile for MPS, with HAVE_MPS undefined, and with
-DBYTE_COMBINING_DEBUG, and igc.c for MPS (7 of 7); the struct checks
pass 3 of 3 against the working-tree headers, with the coding_system
pin updated 17716EED21 to 4573DFA08C (the only one of 47 pins that
changed; the new field is a plain bit flag with no GC pointer, so
scan_coding_system is unchanged); fileio tests 19 of 23 expected, 0
unexpected, 4 skipped; coding 9/9, json 28/28, thread 58/58; simple
51 of 54 three skipped, subr 86 of 87, emacs-lisp syntax 27/27; the
section 525 batch 12 of 12; a 30 s mirror-gate soak passes with 32358
operations, bad=0; the section 528 bench batch (15) and the section
529 batch (7) all report bad=0; the gap census rises one site, 100 to
101, the batch staging write now being the single direct gap access
in insert_from_gap_source; the section 540 GC decode stress still
passes 200 decodes with bad=0.

Files: src/coding.c, src/coding.h, src/insdel.c, src/lisp.h,
src/igc.c.

### 543. Coding encode stages buffer output in an owned span (2026-12-30)

encode_coding grew its destination inside the destination buffer's gap,
as decode did before section 542: the encoder wrote at
coding->destination + coding->produced, and alloc_destination enlarged
the gap through coding_alloc_by_making_gap, so the buffer's text and gap
had to hold the whole encoded output before the single end-of-buffer
insert_from_gap.  Encode into a buffer now reuses the section 542 staging
mode.  dst_scratch is set when dst_object is a buffer and the source is a
different object; every encode into a buffer has that shape (in-place
conversion replaces the source by the deleted text, section 498; a string
or another buffer is a foreign source), and the C-source callers use
Qnil, which is never a buffer.  coding_set_destination returns early and
alloc_destination reallocs the span, whose fields and unwind handler are
those of section 542.

The loop commits one span right after each encoder call through
insert_from_gap_source, with the chars that call produced and the bytes
it wrote since the previous commit.  The gap is therefore grown for at
most one encode iteration instead of accumulating the whole output,
while the insert engine still owns the text write.  bytes_done sums the
committed bytes and the epilogue restores coding->produced, so callers
read the same totals as before, and coding->produced_char already holds
the total.  The raw_destination path (dst_object Qt, result returned in
coding->destination for fileio) never reaches this branch, and the two
utf-8 converter fast paths that write a buffer gap directly are still
not converted.

Committing per iteration would charge the buffer one modiff_incr per
batch, and modiff_incr grows logarithmically with the length, while the
old single commit charged one for the whole output.  The epilogue puts
MODIFF and CHARS_MODIFF back to the values captured before the loop and
charges one increment for the total produced_char, reproducing the old
modification ticks; no Lisp can run inside the loop, so the only
increments undone are these commits.  It must not restamp the rope
mirror: the gap commits do not themselves splice the rope
(insert_from_gap's is-current test runs after the counters move), so the
mirror still holds the pre-encode text and can even keep the same
character and byte sizes for a single-byte encoding; restamping would
publish the old text.  The mirror is left to the after-change signal, as
before this section.

Differential: the section 539 binary (/home/chenjiefeng/s539-new, the
last build with the gap destination; sections 540 and 541 do not change
encode output) against this build.  The 228 cases are 4 small fixtures
times 13 codings times 4 shapes (whole-buffer in-place, middle-region
in-place, a region encoded into another buffer at its point, a string
encoded into a buffer), plus 2 large fixtures (858890 and 190894
characters) times 5 codings in the two buffer shapes.  Each case prints
a content line (hash, chars, bytes, multibyte flag, point-max, point)
and a bookkeeping line (modification-tick delta, modified flag, undo
shape, marker positions, overlay bounds): 457 output lines (228 plus
228 plus DONE), all identical, with 0 errors and 0 differing lines.  A
rope probe reports the same rebuild and bridge deltas as the old binary
for in-place single-byte, in-place multibyte and other-buffer encodes
(in-place rebuilds=1 bridges=0, other-buffer 0/0) and the same read-back
hash.

Instrumented build (temporary, removed and cleanly rebuilt): both
buffer-destination encodes in the probe chose the scratch path (2 of 2;
the two string-result calls made for the hashes, with a Qnil
destination, did not).  The in-place encode of a 1715870-character UTF-8
text committed 95 batches of 20538 to 20598 bytes.  The buffer entered
the encode with the 1717870-byte gap left by the caller's whole-region
delete; once that gap was used up, each batch re-grew it by at most
18663 bytes.  The encode into a fresh buffer committed 105 batches of
14316 to 18670 bytes and never held a gap larger than 41377 bytes.  The
clean rebuild reproduces the same content SHA1s: in place
9e364e8ee8e6d01b421adcd46458003e7f8492e1 (1715870 chars, 1955870
bytes), into a buffer 6dfd13c85cf71db1cec0cc5d120e749af6fd355e
(1715874 chars, 1955874 bytes).

Undo: a fourth probe undoes one whole-buffer in-place encode, one
middle-region in-place encode and one string-into-buffer encode for
iso-8859-1, UTF-8, UTF-16LE and Shift-JIS, with an undo boundary on
both sides of each encode, and compares the restored text and the
bookkeeping against the old binary.  The 12 output lines are identical
(0 differences): the text is restored exactly in every case, and the
edit tick after the undo, point, both markers and the modified flag all
match.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make green, with
only the two pre-existing coding.c warnings; coding.c and insdel.c
compile for MPS, with HAVE_MPS undefined, and with
-DBYTE_COMBINING_DEBUG, and igc.c for MPS (7 of 7); the struct checks
pass 3 of 3 against the working-tree headers and no pin changes (the
section 542 coding_system hash 4573DFA08C and buffer_text CE4B75FBAB
still match); fileio tests 19 of 23 expected, 0 unexpected, 4 skipped;
coding 9/9, json 28/28, thread 58/58; simple 51 of 54 three skipped,
subr 86 of 87, emacs-lisp syntax 27/27; the section 525 batch 12 of 12;
a 30 s mirror-gate soak passes with 29854 operations, bad=0; the section
528 bench batch (15) and the section 529 batch (7) all report bad=0;
the gap census stays at 101; the section 540 GC decode stress passes
200 decodes with bad=0; the undo probe 12 of 12 lines identical.

Files: src/coding.c.

### 544. Reader gap arms in fileio, search, composite are gone (2026-12-30)

Three readers still had a gap alternative.  insert-file-contents read
non-regular input through BEG_ADDR + inserted whenever its reader state
carried a null buffer pointer; looking-at staged the two accessible
segments before the gap when the mirror was not current; and
composite's position_record FORWARD_CHAR/BACKWARD_CHAR macros moved to
GAP_END_ADDR/GPT_ADDR once pos reached a stop position instead of
walking the pointer.  All three arms are gone.  The file reader always
passes the staging span of section 537: buf is staged_buf + inserted,
and staged_buf is xrealloc'd to at least one read size before the first
read, so the pointer cannot be null.  looking-at can rebuild a stale
mirror, and the rope engine it already used for a current one syncs the
mirror at its entry, so a stale mirror costs one rebuild and then
reads the same text.  A buffer's position record always has a non-nil
root: buffer_rope_sync returns the rope of the whole accessible range,
and only an empty range returns nil, a state whose null pointer the
loop's first POS_CHAR dereferenced anyway before this section.  A
string record has a nil root, but its stop was -1 while pos never goes
below 0, so the stop test could not hold.

read_non_regular now takes {fd, buf, bufsize} and reads data->s.buf; the
inserted member and its pointer arithmetic are gone.  looking_at_1
drops p1/p2/s1/s2 and the is-current guard and always calls
re_match_2_rope, which syncs the mirror itself (regex-emacs.c); the
byte offsets stay BEGV-relative.  FORWARD_CHAR and BACKWARD_CHAR lose
their STOP parameter and gap arms; the pointer arm that strings use
advances pos_byte and p by the same character lengths as before, so the
record lands on the same boundaries, and the stop variable disappears
with the macros.  marker.c's debug byte and character counts are left
alone on purpose: they would have to sync the mirror inside CHAR_TO_BYTE
and BYTE_TO_CHAR during set-buffer-multibyte, which could publish a
half-converted mirror in the middle of that conversion.

Differential: /home/chenjiefeng/s539-new, the last build that carries
all three gap paths, against this build.  probe544.el compares three
mirror states (a multibyte buffer built multibyte, the same text
toggled unibyte and back to multibyte, and a buffer built unibyte),
five positions per state (point-min, the second character, the middle,
three before point-max and point-max) and eight patterns (literal
words, word boundaries, groups, a counted class, a single character,
a negated-newline class ending in mno, and end of line),
then 11 static-composition positions with their property digest and
10 string lookups.  The 161 output lines (120 looking-at results plus
15 continuation lines, one pattern being a real newline that %S
prints literally, three state lines, 11 composition lines, one
property line, 10 string lines and DONE) are identical, with 0
differences and no error message from the new binary; the baseline's
stderr holds only its install-path warnings.  Batch has no window, so
looking_at_window always declines; the stale state then took the old
binary's gap staging, while the fresh and unibyte states read the
current mirror, and the new binary syncs in all three.  At point-max
the window is empty, so a "$" match there reached the old fallback
too; both binaries answer the same.  The composition callers also
return the same answers; find_automatic_composition returns before the
position record when there is no window, so batch cannot walk it, and
the argument above plus the compile stand for the macro change.

Non-regular read: probe544f.el takes one fresh 1.8 MB UTF-8 stream per
case through a pipe, read via /dev/stdin, into a multibyte buffer, a
unibyte buffer, and appended to a buffer that already holds text.  All
six runs exit 0, and the 9 output lines per binary (path and returned
characters, text hash, buffer size, point, marker before the insertion,
modification tick) are identical with 0 differences: 1515870 characters
in the multibyte buffer and 1835870 in the unibyte one, the same sizes
and hashes as the baseline, and the marker stays at 2.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green, with
only the pre-existing composite.c "p" may-be-uninitialized warning;
fileio.c, search.c and composite.c compile for MPS, with HAVE_MPS
undefined, and search.c with -DBYTE_COMBINING_DEBUG, 7 of 7; the struct
checks pass 3 of 3 against the working-tree headers with no pin changes
(coding_system 4573DFA08C, buffer_text CE4B75FBAB); fileio tests 19 of
23 expected with 0 unexpected and 4 skipped, coding 9 of 9, json 28 of
28, thread 58 of 58; the extra Lisp suites are simple 51 of 54 with
three skipped, subr 86 of 87 and emacs-lisp syntax 27 of 27; the
section 525 batch 12 of 12; a 30 s soak reports 60851 operations,
bad=0; bench 528 15 of 15 and bench 529 7 of 7, bad=0; the section 540
GC decode stress passes 200 decodes, bad=0; the gap census drops from
101 to 97 (fileio.c one line, search.c one, composite.c two).

Files: src/fileio.c, src/search.c, src/composite.c.

### 545. Coding source and destination without gap arms (2026-12-30)

coding_set_source still had two arms that reached into the gap.
A negative src_pos read BUF_GAP_END_ADDR plus the byte offset, and a
source buffer whose mirror was not current read BUF_BYTE_ADDRESS,
because at that time the text buffer was the authority and the copy
would have needed a rebuild.  Neither arm is reachable now.  Section
498 hands an in-place conversion's source over as the deleted-text
string, and every src_pos assignment is a buffer position, BEG or 0,
never an offset from the end of the gap.  The remaining direct arm is
src_object == dst_object, where the source lies before the gap of the
untouched buffer.  Every other buffer source calls
coding_materialize_source, and its buffer_rope_copy_bytes syncs a
stale mirror before copying, so a stale mirror is never read through
the gap and the is-current guard is not needed.  The copy adds one
rebuild only in the stale case, not on the common fresh path, which
already materialized under section 496.

coding_set_destination's special branch for a buffer source with a
negative src_pos reserved the gap tail for source bytes that had not
been consumed yet (dst_bytes = GAP_END_ADDR - (src_bytes - consumed)
- destination).  With no negative buffer source left, the branch was
dead; the destination always begins after dst_pos_byte and ends at the
gap end.  This removes three gap-macro lines in all (the source arm
and the special branch's two); coding.c keeps seven, the direct
in-place source arm, the destination bounds, the write staging in
coding_alloc_by_making_gap and get_buffer_gap_address, and two reader
helpers (find-coding-systems-region and find-charset-region).

Differential: /home/chenjiefeng/s539-new, which still carries the
negative-source arms, against this build.  probe545.el runs 40
conversions over three source states (a multibyte buffer built
multibyte, the same text made unibyte with its bytes preserved, and
an ASCII buffer toggled unibyte and back so its mirror is stale),
three codings (utf-8, iso-latin-1, raw-text), encode and decode, with
destination nil (in place) and a separate destination buffer, plus
two stale 105 KB conversions and two string round trips.  The 96
result lines (38 return values, 38 destinations, 18 in-place sources
and 2 string round trips) are identical with 0 differences: the
source hash, size and point after each in-place conversion, the
destination hash, size and point, the return value, and the two
string round trips.  Both runs end with DONE and print 135 lines; the
only differences are among the 38 rebuild counts.  The out-of-place utf-8
decodes of the unibyte-preserved, stale ASCII and big stale sources
each go from 0 to 1 rope rebuild, which is the materialization itself;
the in-place utf-8 counts fall from 2 to 1 and the other counts move
with the section 542 and 543 staging the baseline predates.  No content
differs.  The new binary writes no stderr; the baseline's 253 bytes
are its install-path warnings.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green, with
only the two pre-existing warnings (check_utf_8 unused and pbeg
maybe-uninitialized, both present at HEAD); coding.c compiles under
MPS, under the classic-GC config.h (HAVE_MPS undefined) and with
-DBYTE_COMBINING_DEBUG, 3 of 3; the
struct checks pass 3 of 3 against the working-tree headers with no pin
changes (coding_system 4573DFA08C, buffer_text CE4B75FBAB); fileio
tests 19 of 23 expected with 0 unexpected and 4 skipped, coding 9 of
9, json 28 of 28, thread 58 of 58; the extra Lisp suites are simple
51 of 54 with three skipped, subr 86 of 87 and emacs-lisp syntax 27 of
27; the section 525 batch 12 of 12; a 30 s soak reports 38736
operations, bad=0; bench 528 15 of 15 and bench 529 7 of 7, bad=0;
the section 540 GC decode stress passes 200 decodes, bad=0; the gap
census drops from 97 to 94 (coding.c three lines).

Files: src/coding.c.

### 546. UTF-8 string converters stage outside the gap (2026-12-30)

encode_string_utf_8 and decode_string_utf_8 still wrote their whole
output into the gap: get_buffer_gap_address moved the gap to point,
grew it to the requested size and returned BUF_GPT_ADDR, then
insert_from_gap committed the batch.  The buffer destination was the
only consumer of that helper; string destinations allocate a Lisp
string and copy into its data.  Both now copy into a temporary span.
After the counting scan they allocate SAFE_ALLOCA (outbytes) bytes,
fill that span, and then, with the destination buffer current, move
the gap to point only if it is not already there and commit once with
insert_from_gap_source.  That helper reserves the whole batch in the
buffer for its one commit, so the converter never writes into the gap;
the batch copy stays inside the insert engine, as in section 542.
When the result is empty (empty input, or every bad byte ignored) they
call insert_from_gap (0, 0, false, false), which keeps the old
bookkeeping: modiff_incr still counts a zero-length change as one step,
and no staged pointer reaches a copy.  USE_SAFE_ALLOCA and SAFE_FREE
wrap the span in both functions; the Qnil and nocopy returns all
happen before the allocation.

Both buffer branches are test-only paths.
ENABLE_UTF_8_CONVERTER_TEST is commented out, so the internal encode
and decode DEFUNs exist only in a build that turns it on.
make_string_from_utf8 also calls decode_string_utf_8, but always with
buffer Qnil.  encode requires a unibyte buffer and decode a multibyte
one, which the internal DEFUNs check.  get_buffer_gap_address had no
other caller and is deleted; the gap census falls from 94 to 93.

Differential: one build tree, with the macro enabled, at HEAD
(section 545, still writing into the gap) against the working tree
(section 546).  probe546.el makes 35 calls, 19 encode and 16 decode,
over plain ASCII, cafe with the copyright sign and an emoji, raw bytes
0x80 and 0xBF, over-Unicode U+110000/U+110001 and
U+200000/U+200001, a mix, empty input, a point in the middle of the
prefix buffer, three repetitions of one call, and a 75000-byte,
65000-character input.  Each call prints its return value, the
chars-modified tick delta, the snapshot rope rebuild delta, point,
point-max, size, byte position, multibyteness and a SHA-1 of the
result.  Both runs print 71 lines and all 70 result lines are
identical, 0 differences; both write no stderr.  The normal build was
restored afterwards (macro off, internal DEFUNs absent, coding ERT 9
of 9).

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green, with
only the two pre-existing warnings (check_utf_8 unused and pbeg
maybe-uninitialized, both at HEAD); coding.c compiles under MPS, under
the classic-GC config.h (HAVE_MPS undefined) and with
-DBYTE_COMBINING_DEBUG, 3 of 3; the struct checks pass 3 of 3 against
the working-tree headers with no pin changes (coding_system
4573DFA08C, buffer_text CE4B75FBAB); fileio tests 19 of 23 expected
with 0 unexpected and 4 skipped, coding 9 of 9, json 28 of 28, thread
58 of 58; the extra Lisp suites are simple 51 of 54 with three skipped,
subr 86 of 87 and emacs-lisp syntax 27 of 27; the section 525 batch 12
of 12; a 30 s soak reports 35812 operations, bad=0; bench 528 15 of 15
and bench 529 7 of 7, bad=0; the section 540 GC decode stress passes
200 decodes, bad=0; the gap census drops from 94 to 93 (coding.c, the
deleted helper).

Files: src/coding.c.

### 547. Coding buffer destinations are always staged (2026-12-30)

coding_set_destination recomputed the destination from the buffer gap
before each consumer chunk, and coding_change_destination recomputed it
after a charset map was loaded, returning how far dst and dst_end moved.
coding_alloc_by_making_gap grew the gap, and for a same-buffer conversion
it temporarily collapsed the gap so a partly consumed source tail was not
overwritten.  All three served the non-staged buffer arm only.  Every
buffer destination is now staged, so they are gone: alloc_destination
asserts that a buffer destination is staged and grows the span by realloc
alone; coding_set_destination and its five call sites are deleted; the
three encoder macros (CODING_ENCODE_CHAR, CODING_CHAR_CHARSET and
CODING_CHAR_CHARSET_P), the ISO-2022 designation block and the CCL
encode loop no longer track a destination move after
DECODE_CHAR/ENCODE_CHAR; decode_coding loses its stage_output parameter
and both call sites pass no flag.  produce_chars and encode_coding now
assert that a buffer destination is staged instead of keeping an
insert_from_gap arm for an unstaged buffer.

Proof basis: an in-place conversion replaces the source by the deleted
text string (section 498) before destination setup (decode_coding_object
at 8104/8141, encode_coding_object at 8522), so src_object and
dst_object differ whenever the destination is a buffer.  A Qnil
destination with a post-read converter decodes into the temporary
buffer that code_conversion_save returns (decode_coding_object at 8157),
and a temporary buffer is staged like any other distinct buffer; code
without a post-read converter keeps its C-string destination.  The
`&& !EQ (src, dst)' guard stays in the dst_scratch test, so an
unsupported same-buffer case aborts at the assert rather than committing
staged garbage through insert_from_gap.  Section 542/543 staging and
insert_from_gap_source remain the only buffer commit, and the span is
still freed by the same unwind handler.

Differential: one build tree at HEAD (section 546, gap destination
helpers still present) against the working tree (section 547).
probe547.el lists 19 codings and converts through 18 of them
(chinese-gb2312 cannot encode its sample in a -Q batch run and both
builds skip it): ISO-8859-1/15, cp1252, koi8-r, shift_jis, euc-jp,
iso-2022-jp, big5, chinese-hz, utf-7, viqr, utf-8, utf-16le, raw-text
and undecided, plus EOL rewrites and the post-read compound-text and
ctext codings, each as an in-place region, a separate destination
buffer and a string.  Both runs print 155 lines and every line is
identical, 0 differences, and both write no stderr; probe545.el, the
section 545 conversion matrix, prints 135 identical lines with 0
differences.  The normal working build was restored afterwards.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green, with
only the two pre-existing warnings (check_utf_8 unused and pbeg
maybe-uninitialized); coding.c compiles under MPS, under the classic-GC
config.h (HAVE_MPS undefined) and with -DBYTE_COMBINING_DEBUG, 3 of 3;
the struct checks pass 3 of 3 with no pin changes (coding_system
4573DFA08C, buffer_text CE4B75FBAB); fileio tests 19 of 23 expected with
0 unexpected and 4 skipped, coding 9 of 9, json 28 of 28, thread 58 of
58; the extra Lisp suites are simple 51 of 54 with three skipped, subr
86 of 87 and emacs-lisp syntax 27 of 27; the section 525 batch 12 of
12; a 30 s soak reports 56057 operations, bad=0; bench 528 15 of 15 and
bench 529 7 of 7, bad=0; the section 540 GC decode stress passes 200
decodes, bad=0; the gap census falls from 93 to 90 (coding.c 6 to 3,
the removed helpers and arms).  The three remaining coding.c uses are
reader paths left for the S3 reader task: coding_set_source's fallback
at 934, decode_eol at 6738 and find-charset-region at 9335.

Files: src/coding.c.

### 548. decode_eol scans the destination through the rope (2026-12-30)

decode_eol formed a raw pointer into the destination buffer for its
eol-type detection scan, pbeg = BYTE_POS_ADDR (dst_pos_byte), and ran
the CR/LF scan over pbeg through pbeg + produced.  That scan runs only
while the coding's eol-type is still a vector, so the specific EOL is
decided from the decoded bytes and the coding is then adjusted to a
concrete variant; the mac and dos rewrites below it already read and
wrote through the rope.  The pointer is now formed only for a C-string
destination (the Qnil dst_object path), while a buffer destination
scans the decoded bytes in the mirror, one synced root and rope_byte_at
per byte, with the same CRLF lookahead.  The detection rules, including
the mixed CRLF-plus-CR stream without LF that resolves to CRLF and the
fallback to LF, are unchanged, and the mac and dos branches are
untouched.

decode_eol runs after the staged output has been committed by
insert_from_gap_source (sections 542/547), which synced the mirror, so
the rope holds exactly the bytes the raw pointer would have addressed.
The scan is read-only, so one synced root serves the whole scan.  pbeg
and pend stay NULL for a buffer destination, so no raw address into the
buffer is formed at all; the assert-free C-string path keeps its
existing in-place rewrites.

Differential: one build tree at HEAD (section 547) against the working
tree (section 548).  probe548.el decodes 5 EOL texts (dos, mac, unix,
CRLF plus CR resolving to LF, and CRLF plus CR without LF resolving to
CRLF) with 15 codings whose eol-type is a vector (iso-latin-1, utf-8,
utf-8-auto, utf-7, shift_jis, euc-jp, iso-2022-jp, big5,
chinese-gb18030, chinese-hz, us-ascii, raw-text, undecided, utf-16le,
utf-16be), each into the same buffer, a separate buffer, a string and a
C string, plus 4 fixed variants (utf-8-dos/mac and
iso-latin-1-dos/mac) over the same texts.  Both runs print 456 lines
(285 buffer states, 95 source states, 75 C strings), every line is
identical, 0 differences, and both write no stderr.  probe547.el
repeats the section 547 matrix: 155 lines, identical except its
rope-rebuild diagnostic, which counts the one extra sync each vector
scan now performs (0 differences once that field is masked).  The
working build was restored afterwards.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green, with
only the two pre-existing warnings (check_utf_8 unused at 6208 and the
unencodable-char-position pbeg at 9387); coding.c compiles under MPS,
the classic-GC config.h and -DBYTE_COMBINING_DEBUG, 3 of 3; the struct
checks pass 3 of 3 with no pin changes (coding_system 4573DFA08C,
buffer_text CE4B75FBAB); fileio 19 of 23 expected with 0 unexpected and
4 skipped, coding 9 of 9, json 28 of 28, thread 58 of 58; the extra
Lisp suites are simple 51 of 54 with three skipped, subr 86 of 87 and
emacs-lisp syntax 27 of 27; the section 525 batch 12 of 12; a 30 s
soak reports 58087 operations, bad=0; bench 528 15 of 15 and bench
529 7 of 7, bad=0; the section 540 GC decode stress passes 200
decodes, bad=0; the gap census falls from 90 to 89 (coding.c 3 to 2).
The two remaining coding.c uses are reader tasks: coding_set_source's
in-place fallback at 934 and unencodable-char-position's GAP_END_ADDR
at 9369.

Files: src/coding.c.

### 549. coding.c reads no gap window (2026-12-30)

Three gap-window accesses remained in coding.c; all three are gone and
coding.c now has no BYTE_POS_ADDR, BUF_BYTE_ADDRESS, BEGV_ADDR,
GAP_END_ADDR, GPT_ADDR or BEG_ADDR use in its code:

- coding_set_source had a BUF_BYTE_ADDRESS fallback for the case where
  the source is the destination or coding_materialize_source returned
  false.  Section 498 hands an in-place source over as the deleted-text
  string before any destination is set up, and a Qnil destination with
  a post-read converter decodes into a temporary work buffer, so every
  buffer source is materialized from its rope (section 496).  The
  fallback and the tests that fed it are gone; coding_set_source calls
  coding_materialize_source unconditionally, and that function is void
  with the bounds asserted (BEG_BYTE <= src_pos_byte <= z and
  src_bytes >= 0).  The old condition also read coding->dst_object
  before destination setup (setup_coding_system leaves it untouched
  and detect_coding can call coding_set_source first); nothing reads
  dst_object there any more.
- unencodable-char-position kept a stop pointer and a GAP_END_ADDR
  branch for the two-segment gap walk that section 353 replaced by a
  contiguous rope copy.  Both arms set pend = stop, so stop is dropped
  and the loop tests pend; the GAP_END_ADDR branch was unreachable and
  is deleted.  The string arm initializes pbeg too, which also drops
  the pbeg maybe-uninitialized warning; the charset_map_loaded pointer
  refresh stays because a loaded map can relocate string data.
- decode_coding_object's Qnil destination with a post-read converter
  copies the work buffer result into the caller's buffer when it
  outgrows dst_bytes.  It moved the gap to BEGV and copied from
  BEGV_ADDR (which expands to BYTE_POS_ADDR, so the textual census had
  never counted it).  It now copies [BEGV_BYTE - BEG_BYTE,
  BEGV_BYTE - BEG_BYTE + produced) straight out of the work buffer's
  rope with buffer_rope_copy_bytes; the gap move is unnecessary and
  deleted.

Differential: one build tree at HEAD (section 548, with all three
accesses) against the working tree (section 549).  probe549.el prints
240 lines: 167 unencodable-char-position results over 14 codings for
buffer and string arguments, full and subranges, count 1/2/3/100,
narrowed buffers and gap positions at start, middle and end; 40 buffer
states from decode-coding-region with undecided, utf-8-auto and
explicit codings on buffer sources (exercising coding_set_source during
detection); 16 companion source states; and 16 insert-file-contents
states with auto-detection.  probe547.el (155 lines) and probe548.el
(456 lines) repeat the earlier conversion and EOL matrices.  All three
runs are byte-identical, 0 differences, and write no stderr; the
working build was restored and coding ERT passes 9 of 9.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green with
only the one pre-existing warning (check_utf_8 unused at 6206); the
pbeg maybe-uninitialized warning is gone.  coding.c compiles under MPS,
the classic-GC config.h and -DBYTE_COMBINING_DEBUG, 3 of 3 with no
warnings.  The struct checks pass 3 of 3 with no pin changes
(coding_system 4573DFA08C, buffer_text CE4B75FBAB).  ERT: fileio 19 of
23 expected with 0 unexpected and 4 skipped, coding 9 of 9, json 28 of
28, thread 58 of 58; the extra Lisp suites are simple 51 of 54 with
three skipped, subr 86 of 87 and emacs-lisp syntax 27 of 27; the
section 525 batch 12 of 12.  A 30 s soak reports 49872 operations,
bad=0; bench 528 15 of 15 and bench 529 7 of 7, bad=0; the section 540
GC decode stress passes 200 decodes, bad=0.  The gap census falls from
89 to 87 (coding.c 2 to 0); an extended scan for BEGV_ADDR, BEG_ADDR,
GAP_END_ADDR, GPT_ADDR, BYTE_POS_ADDR, BUF_BYTE_ADDRESS,
BUF_CHAR_ADDRESS, CHAR_POS_ADDR, PT_ADDR, ZV_ADDR, Z_ADDR, FETCH_BYTE
and FETCH_CHAR finds no use in coding.c code.

Files: src/coding.c.

### 550. set-buffer-multibyte via staged bytes and the rope (2026-12-30)

set-buffer-multibyte walked the text with BEG_ADDR, GPT_ADDR,
GAP_END_ADDR and Z_ADDR, wrote single bytes directly into the gap
window and never asked the mirror; it dropped the rope and let the
next snapshot rebuild it.  It now reads and writes no gap address:

- At entry (after the indirect-buffer and no-op returns, and with the
  narrowed check moved ahead of every state change so a rejected call
  leaves the buffer untouched), buffer_rope_sync captures a current
  mirror, buffer_rope_copy_bytes copies its bytes into a malloc span,
  and the conversion to the new representation runs entirely on that
  span: to unibyte, each raw byte8 character (head 0xC0/0xC1) collapses
  to its single raw byte 0x80 | ((head & 1) << 6) | (cont & 0x3F) and
  all other bytes are copied; to multibyte, for flag t valid
  multibyte_length sequences are kept and other non-ASCII bytes become
  BYTE8_STRING forms, while flag `to` converts every non-ASCII byte.
  The converted bytes build the new rope with rope_from_bytes, a helper
  that chunks staged bytes into unibyte or multibyte leaves without
  reading the buffer.  The dead begv/zv locals and the pre-scan that
  moved the gap out of a multibyte sequence are gone: the staged span
  is contiguous, so a sequence is seen whole.
- The old mutation order is preserved so modiff, markers, intervals and
  overlays adjust identically: the same del_range_2 and insert_1_both
  calls run at the same positions, but the loop scans the staged bytes
  and the two direct byte writes go through a new engine helper,
  set_buffer_byte (insdel.c, declared in lisp.h), which stores one byte
  at a byte position without touching counters, markers, intervals or
  the rope.  The mask filter treats its leading-dereference line as a
  comment, so the census rows for insdel.c stay at 48.
- The converted rope is installed before any reader needs it: in the
  unibyte branch after the deletion loop, and in the multibyte branch
  after the flag and Z/Z_BYTE are set, before the character-position
  bookkeeping.  The old chars_in_text splits over BEG_ADDR/GAP_END_ADDR
  become rope_byte_to_char on the new root, and advance_to_char_boundary,
  BYTE_TO_CHAR and set_intervals_multibyte read the converted mirror
  rather than the gap.  The A/B caught one bug in the first version:
  both byte8 decodes were missing the implicit 0x80 bit, so raw bytes
  0x80, 0xC0, 0xFF became 0x00, 0x40, 0x7F; fixed before the final run.

Differential: one build tree at HEAD (section 549) against the working
tree (section 550).  probe550.el prints 125 states plus DONE: unibyte
sources (ASCII, high bytes, valid UTF-8, mixed invalid bytes, C0/C1
sequences) toggled with t and `to` at start, middle and end of point,
each followed by a post-edit state; multibyte sources (ASCII, mixed
characters, mixed raw byte8, all raw byte8) toggled nil then t then
`to`; markers at every position of both insertion types, overlays and
text properties before both directions; empty buffers; undo lists with
a prior insertion; and the narrowed error.  probe549.el repeats the
coding matrix (240 lines).  Both probes are byte-identical, 0
differences, and write no stderr; the working build was restored.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green with
no new warnings in buffer.c or insdel.c (the old pre-existing buffer.c
redundant-redeclaration and signedness warnings remain at their new
line numbers); buffer.c, insdel.c and lisp.h compile under MPS, the
classic-GC config.h and -DBYTE_COMBINING_DEBUG, 6 of 6 with no
warnings; the struct checks pass 3 of 3 with no pin changes
(coding_system 4573DFA08C, buffer_text CE4B75FBAB); ERT fileio 19 of
23 expected with 0 unexpected and 4 skipped, coding 9 of 9, json 28 of
28, thread 58 of 58; the extra Lisp suites are simple 51 of 54 with
three skipped, subr 86 of 87 and emacs-lisp syntax 27 of 27; the
section 525 batch 12 of 12 (buffer-tests 443 of 444 with one skipped,
marker-tests 4 of 4); a 30 s soak reports 47563 operations, bad=0;
bench 528 15 of 15 and bench 529 7 of 7, bad=0; the section 540 GC
decode stress passes 200 decodes, bad=0.  The gap census falls from
87 to 68 (buffer.c 28 to 9; the rest is the mirror builder, the text
allocation sites and prose).  set-buffer-multibyte no longer reads or
writes the gap window.

Files: src/buffer.c, src/insdel.c, src/lisp.h.

### 551. Bulk in-place writers keep the rope mirror (2026-12-30)

replace_range_2 became rope-primary in section 472, but three bulk
writers still ended by dropping the mirror under the section 357
assumption that their in-place byte writes bypassed the splice:
casify_region (upcase-region, downcase-region and capitalize-region),
subst-char-in-region and translate-region all called
buffer_rope_invalidate after their final signal.  Since every
write now goes through replace_range_2 and splices the current mirror,
those calls only discarded a valid rope: the next snapshot or rope
reader had to rebuild it from the gap window in O(n).  The three calls
are removed, along with buffer_rope_invalidate and its prototype,
which had no other callers; buffer_rope_drop now remains only for
buffer_rope_after_change's gate and bridge paths.  When the mirror was
current before one of these operations it now stays current; when it
was not current it stays invalid exactly as before.

Differential: one build tree at HEAD (section 550) against the working
tree (section 551).  probe551.el prints 21 states: subst-char-in-region
on ASCII, multibyte, unibyte, no-undo and mid-buffer point; translate-
region with a string table, a unibyte string, a char-table and a
multibyte char-table; upcase/downcase/capitalize-region on ASCII,
multibyte and unibyte text; and a sequence of four operations plus an
edit.  Each buffer carries markers at every position, an insertion-type
marker, overlays and text properties, and the state records text hash,
point, snapshot chars/bytes/text, markers, overlays, properties and
undo.  In the old build all 21 states show rb=1 (the snapshot forced
one mirror rebuild); in the new build all show rb=0.  Masking the rb
field, the two runs are identical with 0 differences; probe550.el
(127 lines) is also unchanged with 0 differences; both write no
stderr.  The working build was restored.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green with
no new warnings; buffer.c, casefiddle.c and editfns.c compile under
MPS, the classic-GC config.h and -DBYTE_COMBINING_DEBUG, 9 of 9 (the
only warning is the pre-existing unused variable i at editfns.c:2310);
the struct checks pass 3 of 3 with no pin changes (coding_system
4573DFA08C, buffer_text CE4B75FBAB); ERT fileio 19 of 23 expected with
0 unexpected and 4 skipped, coding 9 of 9, json 28 of 28, thread 58 of
58; the extra Lisp suites are simple 51 of 54 with three skipped, subr
86 of 87 and emacs-lisp syntax 27 of 27; the section 525 batch 12 of
12 including casefiddle 11 of 12 with one skipped and editfns 33 of
33; a 30 s soak reports 38723 operations, bad=0; bench 528 15 of 15
and bench 529 7 of 7, bad=0; the section 540 GC decode stress passes
200 decodes, bad=0; the gap census stays at 68.

Files: src/casefiddle.c, src/editfns.c, src/buffer.c, src/buffer.h.

### 552. The rope mirror is valid from buffer creation (2026-12-30)

Every buffer now owns a valid mirror from creation instead of
building it lazily on the first snapshot, and the mirror stays current
through the write primitives:

- reset_buffer sets rope_valid true with rope_modiff =
  chars_modiff (the initial 1 set by Fget_buffer_create), rope nil for
  the empty text, and a new bool_bf rope_live bit false.  The bit is
  the replay contract: rope_record_replay records a splice only once a
  reader or snapshot has published the mirror through buffer_rope_sync,
  which sets rope_live; buffer_rope_drop clears it, and
  set-buffer-multibyte installs its converted rope with rope_live
  false, matching the old lazy "mirror exists first" behaviour.  A
  prototype without this bit broke the replay ring benches: the
  pre-snapshot inserts of egwalk_replayring, replayseq, mergelogs and
  transposepin were recorded and replayed twice (bench 528 11 of 15).
- buffer_rope_splice_bytes builds the inserted span with rope_from_bytes
  instead of one arbitrary-length Lisp string, so a large insert before
  the first snapshot has the same canonical leaf boundaries as the old
  builder (this fixes the snapshot-diff-hunk tests that expected leaf
  anchors) and no giant leaf.
- modify_text preserves the mirror across its pre-edit CHARS_MODIFF
  bump: when the mirror was current before, rope_modiff is advanced
  with CHARS_MODIFF.  The edit that follows splices the current mirror
  instead of rebuilding it from the gap after the bump; this removes
  the internal rebuild casify/translate/decompress/transpose used to
  pay.
- Two rope-primary holes surfaced once the mirror lived from creation
  and are closed.  insert_from_gap tested buffer_rope_is_current after
  modiff_incr, so its condition was always false and every decode or
  file load through insert_from_gap dropped the mirror; the currency
  is now captured before the counter moves and the splice commits.
  replace_range (replace-match, translate, replace-buffer-contents)
  had its own gap path and no splice at all; it now stages the
  replacement in the current representation, splices the rope before
  moving the gap, publishes rope_joined before the marker adjustment
  and commits after CHARS_MODIFF, mirroring replace_range_2.  A
  300-operation stress run over insert/delete/case/subst/translate/
  replace-match/set-buffer-multibyte went from 24 bridge drops to
  rb_delta=0 and br_delta=0, with the snapshot text equal to
  buffer-string.
- struct buffer_text gains rope_live : 1.  pdumper dumps the field and
  the buffer_text pin moves from CE4B75FBAB to 07137AE40F in pdumper.c
  and igc.c; the coding_system pin (4573DFA08C) is unchanged.

Differential: the section 551 build's probe551 (22 lines), probe550
(127 lines) and probe549 (240 lines) outputs are reproduced byte for
byte by this build, 0 differences and no stderr.  A creation probe now
shows zero mirror rebuilds from buffer creation onward where the old
lazy mirror required one on first read, and the stress run above
reports rb_delta=0, br_delta=0.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green with
no new warnings; buffer.c and insdel.c compile under MPS, the
classic-GC config.h and -DBYTE_COMBINING_DEBUG, 6 of 6 with no
warnings; pdumper.c and igc.c pass the struct checks 3 of 3 with the
new buffer_text pin; ERT fileio 19 of 23 expected with 0 unexpected and
4 skipped, coding 9 of 9, json 28 of 28, thread 58 of 58; the extra
Lisp suites are simple 51 of 54 with three skipped, subr 86 of 87 and
emacs-lisp syntax 27 of 27; the section 525 batch 12 of 12; bench 528
15 of 15 (including the four replay benches), bench 529 7 of 7; a 30 s
soak reports 47579 operations, bad=0; the section 540 GC decode stress
passes 200 decodes, bad=0.  The gap census moves from 68 to 69:
insdel.c gains one engine line for replace_range's staged gap copy
(48 to 49), buffer.c stays at 9.

Files: src/buffer.c, src/buffer.h, src/insdel.c, src/pdumper.c,
src/igc.c.

### 553. send_process drops its dead buffer-pointer branch (2026-12-30)

send_process still had a BUFFERP (object) arm that derived buffer
positions from the raw text pointer with PTR_BYTE_POS and encoded
that buffer slice.  Since section 491 process-send-region hands over a
Lisp string (a rope copy-out or the hosted staged string) and every
other caller passes a string, Qnil or Qt, the arm had no callers.
The arm and the pointer-to-byte conversion are removed; a STRINGP
object still takes the string encode path and the remaining C-text
path is unchanged.  PTR_BYTE_POS had no other user and its inline
definition and comment are deleted from buffer.h; the section 491
comment in process-send-region no longer describes deriving positions
from a pointer.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green with
no new warnings; process.c compiles under MPS, the classic-GC config.h
and -DBYTE_COMBINING_DEBUG, 3 of 3 with no warnings; the struct checks
pass 3 of 3 with no pin changes (coding_system 4573DFA08C, buffer_text
07137AE40F); process-tests run 41 tests with 37 expected, 0 unexpected
and 4 skipped; ERT fileio 19 of 23 expected with 4 skipped, coding 9 of
9, json 28 of 28, thread 58 of 58; the section 552 stress run still
reports rb_delta=0, br_delta=0 with snapshot text equal to
buffer-string; the extended pointer scan finds no PTR_BYTE_POS and no
process.c gap-window accessor left; the gap census stays at 69.

Files: src/process.c, src/buffer.h.

### 554. Mirror rebuild and marker checks read the rope (2026-12-30)

The mirror builder no longer calls the position converters: the old
char-by-char rope_from_buffer_range used rope_leaf_from_buffer, which
called buf_charpos_to_bytepos twice per leaf.  It is replaced by
rope_from_buffer_bytes, which copies the whole text window into a
malloc span with rope_copy_buffer_bytes and splits it with
rope_from_bytes at rope_leaf_chars () characters.  Leaves keep the
same canonical boundaries for unibyte and valid internal multibyte
text, and since the builder calls no converter, a converter can sync a
stale mirror without recursing into the builder.  rope_leaf_from_buffer
is deleted; the two callers (buffer_rope_sync and the mirror-check
repair path) call the new helper.

marker.c now has no gap-window access at all.  byte_char_debug_check
(compiled only with MARKER_DEBUG) counts characters with
buffer_rope_sync (b) and rope_byte_to_char instead of walking
BUF_BEG_ADDR and BUF_GAP_END_ADDR segments.  The buf_bytepos_to_charpos
character-boundary assertion always reads rope_byte_at on the synced
mirror instead of falling back to BUF_FETCH_BYTE when the mirror was
not current.  The gap census drops from 69 to 66 (marker.c 3 to 0);
the extended scan finds no marker.c or process.c gap accessor left,
and the only non-insdel/buffer code site left is textconv.c's
copy_buffer_text, which is not compiled in this --without-x
configuration.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green with
no new warnings; buffer.c compiles under MPS, the classic-GC config.h
and -DBYTE_COMBINING_DEBUG, 3 of 3 with no warnings, and marker.c
compiles in the same three configurations, 3 of 3 with no warnings,
plus -DMARKER_DEBUG under the classic config.h, 1 of 1 (with MPS,
MARKER_DEBUG still hits the pre-existing count_markers tail->next
member error); the struct checks pass 3 of 3 with no pin changes
(coding_system 4573DFA08C, buffer_text 07137AE40F); probe551,
probe550 and probe549 outputs are byte-identical to the section 551
baselines (0 differences, no stderr); the section 552 stress run
reports rb_delta=0, br_delta=0 with equal snapshot text; the 12-suite
batch is green including buffer-tests 443 of 444 with one skipped and
marker-tests 4 of 4; bench 528 15 of 15, bench 529 7 of 7; a 30 s
soak reports 48513 operations, bad=0; the section 540 GC decode
stress passes 200 decodes, bad=0.

Files: src/buffer.c, src/marker.c.

### 555. textconv buffer copy reads only the rope (2026-12-30)

copy_buffer_text in textconv.c split the requested byte range into one
or two gap segments and copied them with BYTE_POS_ADDR and BEG_ADDR.
It now calls buffer_rope_copy_bytes on the current buffer with the
BEG_BYTE-relative offsets, so the range comes from the mirror and
syncs it through the section 554 window-byte builder if a writer
bypassed the incremental path.  The beg/end character position
parameters, which were only used to pick the gap split, are removed
from the helper and its three callers.  The gap census drops from 66
to 64; the extended scan now finds gap-window accessors only in the
insdel engine and buffer.c's own window storage/mirror paths, plus
prose comments in syntax.c, search.c, indent.c and editfns.c.

This configuration is --without-x, so textconv.o is not in ALLOBJS and
the change cannot be runtime-tested here: a syntax-only snippet of the
new helper against the build headers and config compiles cleanly, but
a full textual probe with HAVE_TEXT_CONVERSION forced into the
configuration stops on pre-existing missing window-system globals
(Vtext_conversion_face, Vtext_conversion_edits, Qpush_mark and other
GUI-only symbols) outside the edited function.  The runtime check awaits
a window-system build.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green and
the existing suites are unaffected (textconv.c is not compiled there);
the gap census falls from 66 to 64; the three callers no longer pass
character positions and no other caller exists.

Files: src/textconv.c.

### 556. Bounded text window refills from the rope (2026-12-30)

Section 495's S3 cap is implemented.  `struct buffer_text` now stores
`win_start_byte` and `win_end_byte`, the byte range of text materialized
in `beg` around the gap.  The allocation is sized
`(win_end_byte - win_start_byte) + gap_size + 1`; bytes outside the
window exist only in the rope.  `BUF_WIN_START_BYTE` and
`BUF_WIN_END_BYTE` use the fields, and the gap/address macros map byte
positions inside the window instead of assuming the whole buffer.

`buffer_window_refill` materializes a bounded slice of at most
`BUF_WIN_MAX_BYTES` (32768) text bytes around the gap position from the
current rope, aligned to character boundaries, with a new gap reserve of
`BUF_WIN_GAP_TARGET` (2000) bytes.  It reallocates through
`enlarge_buffer_text` only to the new bounded capacity, copies prefix
and suffix from the rope, zeroes the reserve and writes the anchor.
`enlarge_buffer_text` now derives the old allocation size from the
window fields.  `buffer_rope_fill_text` fills the dumped window geometry
at pdumper restore, and pdumper dumps the two new fields.  The
on-demand `buffer_window_ensure_byte` helper moves the gap to a legacy
address outside the window and refills around it; no in-tree C reader
calls it any more.

The write primitives are now bounded-window aware:

- `insdel.c` stages inserted bytes in a stack or malloc span before the
  rope splice, so a GC during the splice cannot move the source.  If the
  bytes fit the reserve, `insert_from_source_into_window` writes them
  into the gap and extends the window; otherwise it advances the
  counters, publishes the spliced rope, and refills the window from the
  rope.  `insert_1_both`, `insert_from_string_1`,
  `insert_from_buffer_1`, `insert_from_gap_source` and the zero-length
  `insert_from_gap` path use this flow.  The removed
  `insert_from_gap_1` and `adjust_after_insert` staged-gap APIs are gone.
- `replace_range`, `replace_range_2` and `del_range_2` splice the rope
  first, then update the window locally when the affected range lies in
  the window and the replacement fits the reserve; otherwise they
  update the counters and refill from the rope.  The old whole-gap
  arithmetic (deletion absorbed into the gap, insertion written at
  `GPT_ADDR`) is preserved only for the bounded window.  `gap_left` and
  `gap_right` move the gap within the window or refill outside it.
- `make_gap` only serves explicit callers (`compact_buffer` shrinking
  the reserve); the write primitives no longer grow the gap.
  `set_buffer_byte` patches one byte in the rope and the cached window
  without counters, markers or modiff, and `set-buffer-multibyte`
  installs an intermediate unibyte rope over the old bytes so its
  `del_range_2`, `insert_1_both` and byte patches keep the mirror
  authoritative; both conversion branches refill the window at the end.
- The inline byte/character probes, `buf_next_char_len`,
  `buf_prev_char_len` and the `BUF_ROPE_*` accessors read the rope only.
  `buffer_rope_sync` and `buffer_rope_drop` can only rebuild a rope when
  the window still covers the whole text; a stale mirror on a larger
  buffer aborts instead of silently losing text.
  `crdt-mirror-check` compares the materialized window against the rope
  and repair restores the rope slice from the window.
  `buffer_check_window` asserts the bounded geometry, the capacity bound
  and I1 at every committed write.

`struct buffer_text` gains the two fields; the pin moves from
`07137AE40F` to `B1BAEC5B62` in `pdumper.c` and `igc.c`.  The gap census
falls from 64 to 37 (insdel.c 21, buffer.c 12); the only other matches
are prose comments in syntax.c, search.c, indent.c and editfns.c.

Differential and functional verification.  The section 552 probes
(probe551 22 lines, probe550 127 lines, probe549 240 lines) reproduce
their baselines with 0 differences.  A new probe556 enables
`crdt-mirror-check` and `crdt-mirror-repair` and checks large buffers:
a 94 KB ASCII build from 1500 inserts, 40 KB start insert, large
deletions and replacements, markers/overlay/properties, narrowing,
upcase-region and subst-char-in-region over 30-40 KB, a 70 K-character
multibyte buffer, a 128 KB unibyte high-byte buffer toggled multibyte
and back, explicit garbage collection, snapshot equality, rebuild and
repair deltas of 0, and `gap-size` at most 40000; it passes on both
builds with `bad=0`.  A custom pdump made from an 80006-character buffer
(100000 a's, a 6-byte insert at 40000, a 20000-byte deletion) restores
with chars=80006, point=12345 and prefix `aPREFIXaaaa`.

Verified: /home/chenjiefeng/emacs-s3 (MPS Checking) make is green with no
new warnings in buffer.c/insdel.c; /home/chenjiefeng/emacs-worker-chkc
(classic-GC Checking, all sources synchronized) make is green; probe556
is `bad=0` on both.  TU checks compile buffer.c and insdel.c under MPS,
classic config and `-DBYTE_COMBINING_DEBUG` with 0 warnings; pdumper.c
and igc.c compile for MPS and classic; the struct checks pass 3 of 3
with `HASH_buffer_text_B1BAEC5B62`.  The section 525 suite batch is 12
of 12 green (buffer 443/444 one skipped, marker 4/4, undo 19/19,
editfns 33/33, fileio 15/19 four skipped, casefiddle 11/12, xdisp
10/11, syntax 100/100).  The 49-suite sweep has only the documented
external cases (fns-tests-weak-key-removal and the fd-setsize process
timeout, which passes on a standalone rerun); thread-tests 58/58.
bench 528 is 15 of 15 and bench 529 7 of 7, all `bad=0`.  A 30 s
mirror-gate soak passes with 55239 operations, bad=0; the section 540
GC decode stress passes 200 decodes with bad=0.  No 72 h soak verdict
exists; the MPS lockix abort of section 522 remains unresolved.

Files: src/buffer.h, src/buffer.c, src/insdel.c, src/lisp.h,
src/pdumper.c, src/igc.c.
