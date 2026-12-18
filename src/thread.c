/* Threading code.
Copyright (C) 2012-2026 Free Software Foundation, Inc.

This file is part of GNU Emacs.

GNU Emacs is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or
(at your option) any later version.

GNU Emacs is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with GNU Emacs.  If not, see <https://www.gnu.org/licenses/>.  */


#include <config.h>
#include <setjmp.h>
#include <fcntl.h>
#include "lisp.h"
#include "igc.h"
#include "character.h"
#include "buffer.h"
#include "process.h"
#include "coding.h"
#include "syssignal.h"
#include "systime.h"
#include "pdumper.h"
#include "keyboard.h"

#ifdef HAVE_NS
#include "nsterm.h"
#endif

#if defined HAVE_GLIB && ! defined (HAVE_NS)
#include <xgselect.h>
#else
#define release_select_lock() do { } while (0)
#endif

#ifdef HAVE_MPS
static sys_jmp_buf main_thread_getcjmp;
static sys_cond_t main_thread_condvar;
#endif

union aligned_thread_state main_thread
  = {{
      .header.size = PVECHEADERSIZE (PVEC_THREAD,
				     PSEUDOVECSIZE (struct thread_state,
						    event_object),
				     VECSIZE (struct thread_state)),
      .m_last_thing_searched = LISPSYM_INITIALLY (Qnil),
      .m_saved_last_thing_searched = LISPSYM_INITIALLY (Qnil),
#ifdef HAVE_MPS
      .m_getcjmp = &main_thread_getcjmp,
      .thread_condvar = &main_thread_condvar,
#endif
      .name = LISPSYM_INITIALLY (Qnil),
      .function = LISPSYM_INITIALLY (Qnil),
      .result = LISPSYM_INITIALLY (Qnil),
      .error_symbol = LISPSYM_INITIALLY (Qnil),
      .error_data = LISPSYM_INITIALLY (Qnil),
      .event_object = LISPSYM_INITIALLY (Qnil),
    }};

struct thread_state *current_thread = &main_thread.s;

struct thread_state *all_threads = &main_thread.s;

static sys_mutex_t global_lock;

/* UI priority for the global lock (worker-VM measurement gate).
   A pthread mutex gives no fairness: a worker that releases it in
   `thread-yield' can reacquire it before the just-woken main thread
   runs, and with yielding workers the UI then waits for hundreds of
   milliseconds (measured: p99 > 1 s).  The main thread sets
   UI_LOCK_WANTED while it is blocked on the lock; a yielding worker
   that sees it sleeps briefly instead of barging, which lets the UI
   take the lock.  The sleep is outside the lock (the worker has
   already released it), so the UI is not blocked by it.
   UI_HANDOFFS counts the handoffs (debug helper, like
   `worker-vm-switch-skips').  */
static int ui_lock_wanted;
static unsigned long ui_handoffs;
/* Diagnostic: how often, and for how long, the main thread had to wait
   for the global lock after it woke from select.  A UI timer callback
   that runs late can then be attributed to lock contention rather than
   to GC or select granularity.  */
static unsigned long ui_lock_waits;
static unsigned long long ui_lock_wait_ns;
/* Split of UI_LOCK_WAIT_NS into the trylock spin and the blocking
   fallback, plus a count of fallbacks.  This tells whether the tail is
   the 20 sched_yield spins or the pthread mutex wakeup.  */
static unsigned long ui_lock_blocks;
static unsigned long long ui_lock_spin_ns;
static unsigned long long ui_lock_block_ns;
/* Largest single wait / block in the current session.  Sums alone cannot
   tell a 16 ms block apart from sixteen 1 ms blocks, which matters when
   deciding whether to shrink the worker's chunk or to chase the mutex
   wakeup.  Only the main thread updates these, but use an atomic max so
   the diagnostic getters are safe from any thread.  */
static unsigned long long ui_lock_wait_max_ns;
static unsigned long long ui_lock_block_max_ns;

static void
ui_lock_max_update (unsigned long long *slot, unsigned long long value)
{
  unsigned long long current = __atomic_load_n (slot, __ATOMIC_RELAXED);
  while (value > current
	 && !__atomic_compare_exchange_n (slot, &current, value, false,
					  __ATOMIC_RELAXED,
					  __ATOMIC_RELAXED))
    ;
}

/* Workers read UI_LOCK_WANTED and bump UI_HANDOFFS without holding the
   lock, so use atomics rather than plain accesses.  */
#define ui_wanted_load() __atomic_load_n (&ui_lock_wanted, __ATOMIC_SEQ_CST)
#define ui_wanted_store(v) __atomic_store_n (&ui_lock_wanted, (v), __ATOMIC_SEQ_CST)
#define ui_handoffs_bump() __atomic_fetch_add (&ui_handoffs, 1, __ATOMIC_RELAXED)
#define ui_handoffs_load() __atomic_load_n (&ui_handoffs, __ATOMIC_RELAXED)
#define ui_lock_waits_bump() __atomic_fetch_add (&ui_lock_waits, 1, __ATOMIC_RELAXED)
#define ui_lock_waits_load() __atomic_load_n (&ui_lock_waits, __ATOMIC_RELAXED)
#define ui_lock_wait_ns_add(v) \
  __atomic_fetch_add (&ui_lock_wait_ns, (v), __ATOMIC_RELAXED)
#define ui_lock_wait_ns_load() \
  __atomic_load_n (&ui_lock_wait_ns, __ATOMIC_RELAXED)
#define ui_lock_blocks_bump() \
  __atomic_fetch_add (&ui_lock_blocks, 1, __ATOMIC_RELAXED)
#define ui_lock_blocks_load() \
  __atomic_load_n (&ui_lock_blocks, __ATOMIC_RELAXED)
#define ui_lock_spin_ns_add(v) \
  __atomic_fetch_add (&ui_lock_spin_ns, (v), __ATOMIC_RELAXED)
#define ui_lock_spin_ns_load() \
  __atomic_load_n (&ui_lock_spin_ns, __ATOMIC_RELAXED)
#define ui_lock_block_ns_add(v) \
  __atomic_fetch_add (&ui_lock_block_ns, (v), __ATOMIC_RELAXED)
#define ui_lock_block_ns_load() \
  __atomic_load_n (&ui_lock_block_ns, __ATOMIC_RELAXED)

extern volatile int interrupt_input_blocked;



/* m_specpdl is set when the thread is created and cleared when the
   thread dies.  */
#define thread_live_p(STATE) ((STATE)->m_specpdl != NULL)



static void
release_global_lock (void)
{
  sys_mutex_unlock (&global_lock);
}

/* ---- VM registry (worker-VM stage 2 demo) ----------------------
   Which VM each Emacs thread runs in.  Plain threads share the main
   VM; a thread created with an isolated VM gets its own globals block
   (a copy at creation, registered as an MPS root).  Accessed under
   the global lock, except in run_thread at thread start where the
   entry was written before the OS thread was created.  Entries are
   removed by vm_remove_thread when the thread exits or when creation
   fails.  */

#define VM_SLOTS 64
static struct
{
  struct thread_state *ts;
  struct emacs_vm_ctx *vm;
} vm_slots[VM_SLOTS];

static struct emacs_vm_ctx *
vm_for_thread (struct thread_state *ts)
{
  for (int i = 0; i < VM_SLOTS; i++)
    if (vm_slots[i].ts == ts && vm_slots[i].vm)
      return vm_slots[i].vm;
  return &main_vm_ctx;
}

#ifdef HAVE_MPS
static void
vm_set_thread (struct thread_state *ts, struct emacs_vm_ctx *vm)
{
  for (int i = 0; i < VM_SLOTS; i++)
    if (vm_slots[i].ts == ts)
      {
	vm_slots[i].vm = vm;
	return;
      }
  for (int i = 0; i < VM_SLOTS; i++)
    if (!vm_slots[i].ts)
      {
	vm_slots[i].ts = ts;
	vm_slots[i].vm = vm;
	return;
      }
  emacs_abort ();		/* registry exhausted */
}
#endif /* HAVE_MPS */

/* Release a dead thread's VM, if it had one of its own, and forget the
   registry entry.  Called with the global lock held.  RESET_CURRENT is
   true when the calling thread is the one exiting (its TLS pointer must
   not outlive the freed context); false when the caller is another
   thread cleaning up a failed thread creation.  */
static void
vm_remove_thread (struct thread_state *ts, bool reset_current)
{
  for (int i = 0; i < VM_SLOTS; i++)
    if (vm_slots[i].ts == ts)
      {
	struct emacs_vm_ctx *vm = vm_slots[i].vm;
	vm_slots[i].ts = NULL;
	vm_slots[i].vm = NULL;
	if (vm && vm != &main_vm_ctx)
	  {
	    /* Stop using it before it is freed.  */
	    if (reset_current && current_vm == vm)
	      current_vm = &main_vm_ctx;
		    /* Section 284: propagate first definitions to the
		       shared cells before the VM goes away.  A plain
		       defvar first executed in this VM recorded only
		       an override here, leaving the shared cell
		       unbound (void in the creator VM, section 241);
		       flush overrides whose shared cell is still
		       unbound.  Later sets already went to this VM's
		       override only, and a bound shared cell is never
		       overwritten, so this is first-definition only.  */
		    for (Lisp_Object tail = vm->symbol_overrides;
		 CONSP (tail); tail = XCDR (tail))
		      {
		Lisp_Object entry = XCAR (tail);
		struct Lisp_Symbol *sym = XSYMBOL (XCAR (entry));
		bool published = false;
		if (sym->u.s.redirect == SYMBOL_PLAINVAL
		    && !BASE_EQ (sym->u.s.val.value, Qunbound))
		  /* Section 303: shared cell bound by our own live
		     publication (tracked value still matches) may
		     take the VM's final override value; a main-VM
		     set since then changed the cell and wins.  */
		  for (Lisp_Object pt = vm->published_firstdefs;
		       CONSP (pt); pt = XCDR (pt))
		    {
		      Lisp_Object pe = XCAR (pt);
		      if (EQ (XCAR (pe), XCAR (entry))
			  && BASE_EQ (sym->u.s.val.value, XCDR (pe)))
			{ published = true; break; }
		    }
		if (sym->u.s.redirect == SYMBOL_PLAINVAL
		    && (published
			|| BASE_EQ (sym->u.s.val.value, Qunbound)))
		  sym->u.s.val.value = XCDR (entry);
		      }
		    /* Section 305: hoisted out of HAVE_MPS so non-MPS
		       builds flush at exit too.  */
#ifdef HAVE_MPS
	    /* The root was registered with START = VM (the whole
	       context, including the override table).  */
	    igc_destroy_root_with_start (vm);
#endif
	    xfree (vm);
	  }
	return;
      }
}

#ifdef HAVE_MPS
static struct emacs_vm_ctx *
vm_create_isolated (void)
{
  struct emacs_vm_ctx *vm = xzalloc (sizeof *vm);
  /* Start from the creating VM's values.  The copy shares the objects
     they point to; the obarray itself stays shared, so isolation is of
     the globals slots, not of the symbol table (WORKER_VM.md).  */
  vm->globals = current_vm->globals;
  vm->symbol_overrides = Qnil;
  vm->published_firstdefs = Qnil;
  /* Monotonic per-VM identity for buffer-local-value caches; this
     runs with the global lock held (it allocates below).  The main
     VM is static and keeps serial 0.  */
  static unsigned int next_blv_serial = 1;
  vm->blv_serial = next_blv_serial++;
  blv_vm_cache_inherit (vm->blv_serial);
#ifdef HAVE_MPS
  igc_register_vm_root (vm, sizeof *vm, "worker-vm");
#endif
  /* Inherit the creating VM's plain-symbol overrides as a fresh copy:
     mutating a shared alist later would leak values between VMs (which
     matters when an isolated thread creates another isolated thread).
     The root is registered first, so a GC triggered by Fcons sees the
     partial list stored in the context.  The loop may pin the source
     conses, which is harmless.  */
  for (Lisp_Object tail = current_vm->symbol_overrides;
       CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object entry = XCAR (tail);
      vm->symbol_overrides
	= Fcons (Fcons (XCAR (entry), XCDR (entry)),
		 vm->symbol_overrides);
    }
  /* Section 106: copy the creator's capability alist spine
     and entries (keys/values shared), so a worker mutating
     an entry cannot leak a grant into the creator's VM.  */
  vm->globals.f_Vcrdt_vm_capabilities = Qnil;
  for (Lisp_Object tail = Vcrdt_vm_capabilities;
       CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object entry = XCAR (tail);
      vm->globals.f_Vcrdt_vm_capabilities
	= Fcons (Fcons (XCAR (entry), XCDR (entry)),
		 vm->globals.f_Vcrdt_vm_capabilities);
    }
  /* Sections 132/162: freeze the creator's EFFECTIVE capabilities
     as the creation-time mask: intersection of the creator's
     mutable variable and its own mask (when any).  Copying the
     variable alone would let a worker that rewrote its variable
     (ineffective against its own mask, section 131) pass the
     rewritten grants to a nested VM (section 162 probe: nested
     deliver succeeded).  A nil alist allows all; a non-nil alist
     allows only truthy entries.  The field is stored
     incrementally so a GC triggered by Fcons sees the partial
     list (the root was registered first).  */
  {
    Lisp_Object var = Vcrdt_vm_capabilities;
    Lisp_Object cmask = current_vm->cap_mask;
    bool restricted = CONSP (var) || CONSP (cmask);
    vm->cap_mask = Qnil;
    Lisp_Object src = CONSP (cmask) ? cmask : var;
    for (Lisp_Object tail = src; CONSP (tail); tail = XCDR (tail))
      {
	Lisp_Object entry = XCAR (tail);
	Lisp_Object key = XCAR (entry);
	if (NILP (XCDR (entry)))
	  continue;
	if (CONSP (cmask) && CONSP (var))
	  {
	    Lisp_Object ventry = Fassq (key, var);
	    if (NILP (ventry) || NILP (XCDR (ventry)))
	      continue;
	  }
	vm->cap_mask = Fcons (Fcons (key, Qt), vm->cap_mask);
      }
    if (restricted && NILP (vm->cap_mask))
      /* Deny-all must stay a cons: Qnil as mask means no mask.  */
      vm->cap_mask = Fcons (Fcons (intern ("--crdt-none--"), Qt), Qnil);
  }
  return vm;
}
#endif /* HAVE_MPS */

static void
rebind_for_thread_switch (void)
{
  ptrdiff_t distance
    = current_thread->m_specpdl_ptr - current_thread->m_specpdl;
  specpdl_unrewind (specpdl_ptr, -distance, true);
}

static void
unbind_for_thread_switch (struct thread_state *thr)
{
  ptrdiff_t distance = thr->m_specpdl_ptr - thr->m_specpdl;
  specpdl_unrewind (thr->m_specpdl_ptr, distance, true);
}


/* You must call this after acquiring the global lock.
   acquire_global_lock does it for you.  */
static void
post_acquire_global_lock (struct thread_state *self)
{
  struct thread_state *prev_thread = current_thread;

  /* Switch the JNI interface pointer to the environment assigned to the
     current thread.  */
#if defined HAVE_ANDROID && !defined ANDROID_STUBIFY
  android_java_env = self->java_env;
#endif /* defined HAVE_ANDROID && !defined ANDROID_STUBIFY */

  /* Do this early on, so that code below could signal errors (e.g.,
     unbind_for_thread_switch might) correctly, because we are already
     running in the context of the thread pointed by SELF.  */
  current_thread = self;

  if (prev_thread != current_thread)
    {
      /* PREV_THREAD is NULL if the previously current thread
	 exited.  In this case, there is no reason to unbind, and
	 trying will crash.  */
      if (prev_thread != NULL)
	{
	  /* The unwind actions run while the OUTGOING thread's specpdl
	     is being torn down; they write global variables back
	     through current_vm, so the outgoing VM must be current
	     here, not the incoming one.  */
	  current_vm = vm_for_thread (prev_thread);
	  unbind_for_thread_switch (prev_thread);
	}
      current_vm = vm_for_thread (self);
      rebind_for_thread_switch ();

       /* Set the new thread's current buffer.  This needs to be done
	  even if it is the same buffer as that of the previous thread,
	  because of thread-local bindings.  */
      set_buffer_internal_2 (current_buffer);
    }

#if defined HAVE_ANDROID && !defined ANDROID_STUBIFY
  /* This step is performed in android_select when built without
     threads.  */
  android_check_query ();
#endif /* defined HAVE_ANDROID && !defined ANDROID_STUBIFY */

   /* We could have been signaled while waiting to grab the global lock
      for the first time since this thread was created, in which case
      we didn't yet have the opportunity to set up the handlers.  Delay
      raising the signal in that case (it will be actually raised when
      the thread comes here after acquiring the lock the next time).  */
  if (!NILP (current_thread->error_symbol) && handlerlist)
    {
      Lisp_Object sym = current_thread->error_symbol;
      Lisp_Object data = current_thread->error_data;

      current_thread->error_symbol = Qnil;
      current_thread->error_data = Qnil;
      Fsignal (sym, data);
    }
}

static void
acquire_global_lock (struct thread_state *self)
{
  if (self == &main_thread.s)
    {
      /* If the lock is free, take it without publishing the wait.  */
      if (sys_mutex_trylock (&global_lock))
	{
	  /* A SIGINT longjmp can leave this set; recover cheaply.  */
	  ui_wanted_store (0);
	  post_acquire_global_lock (self);
	  return;
	}
      /* Tell yielding workers that the UI is now waiting for the lock,
	 so they stand aside instead of reacquiring it themselves.
	 Polling (rather than a blocking pthread lock) avoids the mutex
	 wakeup order: a blocking UI can be queued behind several workers
	 that each acquire the lock once more before handing it over.  With
	 the flag set, those workers back off immediately, so a few
	 yields are enough for the UI to win.  */
      ui_wanted_store (1);
      struct timespec wait_start = current_timespec ();
      struct timespec spin_end = wait_start;
      bool blocked = false;
      int tries = 0;
      while (!sys_mutex_trylock (&global_lock))
	{
	  /* A cooperative worker yields within its chunk, so a short
	     poll usually wins.  In pathological cases (a worker that
	     never yields) fall back to blocking, so the UI does not
	     burn a CPU core for the whole wait; workers back off while
	     the flag is set, so the block is short.  A 2 ms timed spin
	     was tried (WORKER_VM.md section 10.2) and did not improve
	     the tail: it burned UI CPU without removing the over-16 ms
	     runs, so the cheaper 20-try poll is kept.  */
	  if (++tries > 20)
	    {
	      spin_end = current_timespec ();
	      blocked = true;
	      sys_mutex_lock (&global_lock);
	      break;
	    }
	  sys_thread_yield ();
	}
      struct timespec wait_end = current_timespec ();
      if (!blocked)
	spin_end = wait_end;
      struct timespec spin = timespec_sub (spin_end, wait_start);
      unsigned long long spin_ns
	= (unsigned long long) spin.tv_sec * 1000000000ULL + spin.tv_nsec;
      ui_lock_spin_ns_add (spin_ns);
      if (blocked)
	{
	  struct timespec block = timespec_sub (wait_end, spin_end);
	  unsigned long long block_ns
	    = (unsigned long long) block.tv_sec * 1000000000ULL
	      + block.tv_nsec;
	  ui_lock_block_ns_add (block_ns);
	  ui_lock_max_update (&ui_lock_block_max_ns, block_ns);
	  ui_lock_blocks_bump ();
	}
      ui_wanted_store (0);
      struct timespec waited = timespec_sub (wait_end, wait_start);
      unsigned long long waited_ns
	= (unsigned long long) waited.tv_sec * 1000000000ULL
	  + waited.tv_nsec;
      ui_lock_waits_bump ();
      ui_lock_wait_ns_add (waited_ns);
      ui_lock_max_update (&ui_lock_wait_max_ns, waited_ns);
    }
  else
    {
      /* A worker must not barge past the UI.  The UI sets
	 UI_LOCK_WANTED just before it blocks on the global lock.  A
	 pthread mutex is not fair: a worker that calls `sys_mutex_lock'
	 while the flag is set can reacquire the lock as soon as the UI's
	 wakeup is pending, so the UI keeps losing the race.  Measured
	 waits reached 41 ms (WORKER_VM.md section 10.1).  While the flag
	 is set, therefore, wait without touching the mutex at all; the
	 UI's trylock then has no competitor.  The bound prevents a flag
	 left set by a SIGINT longjmp from livelocking the workers.  */
      int backoffs = 0;
      while (ui_wanted_load () && backoffs < 20)
	{
	  ui_handoffs_bump ();
	  sys_thread_sleep (1);
	  backoffs++;
	}
      sys_mutex_lock (&global_lock);
    }
  post_acquire_global_lock (self);
}

/* This is called from keyboard.c when it detects that SIGINT was
   delivered to the main thread and interrupted thread_select before
   the main thread could acquire the lock.  We must acquire the lock
   to prevent a thread from running without holding the global lock,
   and to avoid repeated calls to sys_mutex_unlock, which invokes
   undefined behavior.  */
void
maybe_reacquire_global_lock (void)
{
  /* SIGINT handler is always run on the main thread, see
     deliver_process_signal, so reflect that in our thread-tracking
     variables.  */
  current_thread = &main_thread.s;
  current_vm = vm_for_thread (current_thread);

  if (current_thread->not_holding_lock)
    {
      struct thread_state *self = current_thread;

      acquire_global_lock (self);
      current_thread->not_holding_lock = 0;
    }
}



static void
lisp_mutex_init (lisp_mutex_t *mutex)
{
  mutex->owner = NULL;
  mutex->count = 0;
#ifdef HAVE_MPS
  mutex->condition = xzalloc (sizeof (*mutex->condition));
#endif
  sys_cond_init (mutex->condition);
}

/* Lock MUTEX for thread LOCKER, setting its lock count to COUNT, if
   non-zero, or to 1 otherwise.

   If MUTEX is locked by LOCKER, COUNT must be zero, and the MUTEX's
   lock count will be incremented.

   If MUTEX is locked by another thread, this function will release
   the global lock, giving other threads a chance to run, and will
   wait for the MUTEX to become unlocked; when MUTEX becomes unlocked,
   and will then re-acquire the global lock.

   Return value is 1 if the function waited for the MUTEX to become
   unlocked (meaning other threads could have run during the wait),
   zero otherwise.  */
static int
lisp_mutex_lock_for_thread (lisp_mutex_t *mutex, struct thread_state *locker,
			    int new_count)
{
  struct thread_state *self;

  if (mutex->owner == NULL)
    {
      mutex->owner = locker;
      mutex->count = new_count == 0 ? 1 : new_count;
      return 0;
    }
  if (mutex->owner == locker)
    {
      eassert (new_count == 0);
      ++mutex->count;
      return 0;
    }

  self = locker;
  self->wait_condvar = mutex->condition;
  while (mutex->owner != NULL && (new_count != 0
				  || NILP (self->error_symbol)))
    sys_cond_wait (mutex->condition, &global_lock);
  self->wait_condvar = NULL;

  if (new_count == 0 && !NILP (self->error_symbol))
    return 1;

  mutex->owner = self;
  mutex->count = new_count == 0 ? 1 : new_count;

  return 1;
}

static int
lisp_mutex_lock (lisp_mutex_t *mutex, int new_count)
{
  return lisp_mutex_lock_for_thread (mutex, current_thread, new_count);
}

/* Decrement MUTEX's lock count.  If the lock count becomes zero after
   decrementing it, meaning the mutex is now unlocked, broadcast that
   to all the threads that might be waiting to lock the mutex.  This
   function signals an error if MUTEX is locked by a thread other than
   the current one.  Return value is 1 if the mutex becomes unlocked,
   zero otherwise.  */
static int
lisp_mutex_unlock (lisp_mutex_t *mutex)
{
  if (mutex->owner != current_thread)
    error ("Cannot unlock mutex owned by another thread");

  if (--mutex->count > 0)
    return 0;

  mutex->owner = NULL;
  sys_cond_broadcast (mutex->condition);

  return 1;
}

/* Like lisp_mutex_unlock, but sets MUTEX's lock count to zero
   regardless of its value.  Return the previous lock count.  */
static unsigned int
lisp_mutex_unlock_for_wait (lisp_mutex_t *mutex)
{
  unsigned int result = mutex->count;

  /* Ensured by condvar code.  */
  eassert (mutex->owner == current_thread);

  mutex->count = 0;
  mutex->owner = NULL;
  sys_cond_broadcast (mutex->condition);

  return result;
}

static void
lisp_mutex_destroy (lisp_mutex_t *mutex)
{
  sys_cond_destroy (mutex->condition);
#ifdef HAVE_MPS
  xfree (mutex->condition);
#endif
}

static int
lisp_mutex_owned_p (lisp_mutex_t *mutex)
{
  return mutex->owner == current_thread;
}



DEFUN ("make-mutex", Fmake_mutex, Smake_mutex, 0, 1, 0,
       doc: /* Create a mutex.
A mutex provides a synchronization point for threads.
Only one thread at a time can hold a mutex.  Other threads attempting
to acquire it will block until the mutex is available.

A thread can acquire a mutex any number of times.

NAME, if given, is used as the name of the mutex.  The name is
informational only.  */)
  (Lisp_Object name)
{
  if (!NILP (name))
    CHECK_STRING (name);

  struct Lisp_Mutex *mutex
    = ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Mutex, name, PVEC_MUTEX);
  mutex->name = name;
  lisp_mutex_init (&mutex->mutex);

  Lisp_Object result;
  XSETMUTEX (result, mutex);
  return result;
}

static void
mutex_lock_callback (void *arg)
{
  struct Lisp_Mutex *mutex = arg;
  struct thread_state *self = current_thread;

  /* Calling lisp_mutex_lock might yield to other threads while this
     one waits for the mutex to become unlocked, so we need to
     announce us as the current thread by calling
     post_acquire_global_lock.  */
  if (lisp_mutex_lock (&mutex->mutex, 0))
    post_acquire_global_lock (self);
}

static void
do_unwind_mutex_lock (void)
{
  current_thread->event_object = Qnil;
}

DEFUN ("mutex-lock", Fmutex_lock, Smutex_lock, 1, 1, 0,
       doc: /* Acquire a mutex.
If the current thread already owns MUTEX, increment the count and
return.
Otherwise, if no thread owns MUTEX, make the current thread own it.
Otherwise, block until MUTEX is available, or until the current thread
is signaled using `thread-signal'.
Note that calls to `mutex-lock' and `mutex-unlock' must be paired.  */)
  (Lisp_Object mutex)
{
  struct Lisp_Mutex *lmutex;
  specpdl_ref count = SPECPDL_INDEX ();

  CHECK_MUTEX (mutex);
  lmutex = XMUTEX (mutex);

  current_thread->event_object = mutex;
  record_unwind_protect_void (do_unwind_mutex_lock);
  flush_stack_call_func (mutex_lock_callback, lmutex);
  return unbind_to (count, Qnil);
}

static void
mutex_unlock_callback (void *arg)
{
  struct Lisp_Mutex *mutex = arg;
  struct thread_state *self = current_thread;

  if (lisp_mutex_unlock (&mutex->mutex))
    post_acquire_global_lock (self); /* FIXME: is this call needed? */
}

DEFUN ("mutex-unlock", Fmutex_unlock, Smutex_unlock, 1, 1, 0,
       doc: /* Release the mutex.
If this thread does not own MUTEX, signal an error.
Otherwise, decrement the mutex's count.  If the count is zero,
release MUTEX.   */)
  (Lisp_Object mutex)
{
  struct Lisp_Mutex *lmutex;

  CHECK_MUTEX (mutex);
  lmutex = XMUTEX (mutex);

  flush_stack_call_func (mutex_unlock_callback, lmutex);
  return Qnil;
}

DEFUN ("mutex-name", Fmutex_name, Smutex_name, 1, 1, 0,
       doc: /* Return the name of MUTEX.
If no name was given when MUTEX was created, return nil.  */)
  (Lisp_Object mutex)
{
  struct Lisp_Mutex *lmutex;

  CHECK_MUTEX (mutex);
  lmutex = XMUTEX (mutex);

  return lmutex->name;
}

void
finalize_one_mutex (struct Lisp_Mutex *mutex)
{
  lisp_mutex_destroy (&mutex->mutex);
}



DEFUN ("make-condition-variable",
       Fmake_condition_variable, Smake_condition_variable,
       1, 2, 0,
       doc: /* Make a condition variable associated with MUTEX.
A condition variable provides a way for a thread to sleep while
waiting for a state change.

MUTEX is the mutex associated with this condition variable.
NAME, if given, is the name of this condition variable.  The name is
informational only.  */)
  (Lisp_Object mutex, Lisp_Object name)
{
  CHECK_MUTEX (mutex);
  if (!NILP (name))
    CHECK_STRING (name);

  struct Lisp_CondVar *condvar
    = ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_CondVar, name, PVEC_CONDVAR);
  condvar->mutex = mutex;
  condvar->name = name;
#ifdef HAVE_MPS
  condvar->cond = xzalloc (sizeof (*condvar->cond));
#endif
  sys_cond_init (condvar->cond);

  Lisp_Object result;
  XSETCONDVAR (result, condvar);
  return result;
}

static void
condition_wait_callback (void *arg)
{
  struct Lisp_CondVar *cvar = arg;
  struct Lisp_Mutex *mutex = XMUTEX (cvar->mutex);
  struct thread_state *self = current_thread;
  unsigned int saved_count;
  Lisp_Object cond;

  XSETCONDVAR (cond, cvar);
  self->event_object = cond;
  saved_count = lisp_mutex_unlock_for_wait (&mutex->mutex);
  /* If signaled while unlocking, skip the wait but reacquire the lock.  */
  if (NILP (self->error_symbol))
    {
      self->wait_condvar = cvar->cond;
      /* This call could switch to another thread.  */
      sys_cond_wait (cvar->cond, &global_lock);
      self->wait_condvar = NULL;
    }
  self->event_object = Qnil;
  /* Since sys_cond_wait could switch threads, we need to lock the
     mutex for the thread which was the current when we were called,
     otherwise lisp_mutex_lock will record the wrong thread as the
     owner of the mutex lock.  */
  lisp_mutex_lock_for_thread (&mutex->mutex, self, saved_count);
  /* Calling lisp_mutex_lock_for_thread might yield to other threads
     while this one waits for the mutex to become unlocked, so we need
     to announce us as the current thread by calling
     post_acquire_global_lock.  */
  post_acquire_global_lock (self);
}

DEFUN ("condition-wait", Fcondition_wait, Scondition_wait, 1, 1, 0,
       doc: /* Wait for the condition variable COND to be notified.
COND is the condition variable to wait on.

The mutex associated with COND must be held when this is called.
It is an error if it is not held.

This releases the mutex and waits for COND to be notified or for
this thread to be signaled with `thread-signal'.  When
`condition-wait' returns, COND's mutex will again be locked by
this thread.  */)
  (Lisp_Object cond)
{
  struct Lisp_CondVar *cvar;
  struct Lisp_Mutex *mutex;

  CHECK_CONDVAR (cond);
  cvar = XCONDVAR (cond);

  mutex = XMUTEX (cvar->mutex);
  if (!lisp_mutex_owned_p (&mutex->mutex))
    error ("Condition variable's mutex is not held by current thread");

  flush_stack_call_func (condition_wait_callback, cvar);

  return Qnil;
}

/* Used to communicate arguments to condition_notify_callback.  */
struct notify_args
{
  struct Lisp_CondVar *cvar;
  int all;
};

static void
condition_notify_callback (void *arg)
{
  struct notify_args *na = arg;
  struct Lisp_Mutex *mutex = XMUTEX (na->cvar->mutex);
  struct thread_state *self = current_thread;
  unsigned int saved_count;
  Lisp_Object cond;

  XSETCONDVAR (cond, na->cvar);
  saved_count = lisp_mutex_unlock_for_wait (&mutex->mutex);
  if (na->all)
    sys_cond_broadcast (na->cvar->cond);
  else
    sys_cond_signal (na->cvar->cond);
  /* Calling lisp_mutex_lock might yield to other threads while this
     one waits for the mutex to become unlocked, so we need to
     announce us as the current thread by calling
     post_acquire_global_lock.  */
  lisp_mutex_lock (&mutex->mutex, saved_count);
  post_acquire_global_lock (self);
}

DEFUN ("condition-notify", Fcondition_notify, Scondition_notify, 1, 2, 0,
       doc: /* Notify COND, a condition variable.
This wakes a thread waiting on COND.
If ALL is non-nil, all waiting threads are awoken.

The mutex associated with COND must be held when this is called.
It is an error if it is not held.

This releases COND's mutex when notifying COND.  When
`condition-notify' returns, the mutex will again be locked by this
thread.  */)
  (Lisp_Object cond, Lisp_Object all)
{
  struct Lisp_CondVar *cvar;
  struct Lisp_Mutex *mutex;
  struct notify_args args;

  CHECK_CONDVAR (cond);
  cvar = XCONDVAR (cond);

  mutex = XMUTEX (cvar->mutex);
  if (!lisp_mutex_owned_p (&mutex->mutex))
    error ("Condition variable's mutex is not held by current thread");

  args.cvar = cvar;
  args.all = !NILP (all);
  flush_stack_call_func (condition_notify_callback, &args);

  return Qnil;
}

DEFUN ("condition-mutex", Fcondition_mutex, Scondition_mutex, 1, 1, 0,
       doc: /* Return the mutex associated with condition variable COND.  */)
  (Lisp_Object cond)
{
  struct Lisp_CondVar *cvar;

  CHECK_CONDVAR (cond);
  cvar = XCONDVAR (cond);

  return cvar->mutex;
}

DEFUN ("condition-name", Fcondition_name, Scondition_name, 1, 1, 0,
       doc: /* Return the name of condition variable COND.
If no name was given when COND was created, return nil.  */)
  (Lisp_Object cond)
{
  struct Lisp_CondVar *cvar;

  CHECK_CONDVAR (cond);
  cvar = XCONDVAR (cond);

  return cvar->name;
}

void
finalize_one_condvar (struct Lisp_CondVar *condvar)
{
  sys_cond_destroy (condvar->cond);
#ifdef HAVE_MPS
  xfree (condvar->cond);
#endif
}

/* ---- channels (worker-VM stage 4) --------------------------------
   A FIFO of Lisp values between threads.  The queue is only touched
   while the global lock is held (all Lisp execution), so it needs no
   mutex of its own; receivers wait on COND, which releases the global
   lock while waiting -- the same pattern as `thread-join'.

   A blocking `channel-receive' is fine for a worker, but the main
   thread must not use it: the event loop would stop running timers and
   reading input.  So a worker that queues a message also writes one
   byte to a wakeup pipe that the main select set includes.  The pipe
   callback drains it and sets WORKER_WAKEUP_PENDING; process.c breaks
   out of `wait_reading_process_output' on the next iteration, so a
   caller such as `accept-process-output' or `sleep-for' returns to
   Lisp without waiting for the select timeout.  The pipe needs a
   subprocess-style fd-wait loop; it is built on POSIX only, and other
   configurations keep the polling path.  */

/* Section 420 (Wave 4.1): channel send/receive events are recorded in
   `crdt-event-log' with sequence numbers from the same global counter
   as the buffer replay ring (crdt_event_seq_next), so a time-travel
   package can merge both logs into one causal order.  Recording is off
   unless `crdt-event-limit' is positive.  VEevent_LOG and EVENT_LIMIT
   are DEFVAR'd below (the build's VM-globals mechanism provides their
   storage); only the local counter is a plain static.  */
static ptrdiff_t event_count;

static void
channel_record_event (Lisp_Object channel, const char *kind,
		      ptrdiff_t queued)
{
  if (event_limit <= 0)
    return;
  Lisp_Object rec
    = Fcons (make_fixnum ((EMACS_INT) crdt_event_seq_next ()),
	     Fcons (intern_c_string (kind),
		    Fcons (channel, Fcons (make_fixnum (queued), Qnil))));
  Vevent_log = Fcons (rec, Vevent_log);
  if (++event_count > event_limit)
    {
      Lisp_Object tail = Vevent_log;
      for (ptrdiff_t k = 1; k < event_limit; k++)
	tail = XCDR (tail);
      XSETCDR (tail, Qnil);
      event_count = event_limit;
    }
}

#if defined (subprocesses) && !defined WINDOWSNT
static int worker_wakeup_pipe[2] = { -1, -1 };
static volatile int worker_wakeup_pending;

static void
worker_wakeup_callback (int fd, void *data)
{
  char buf[64];
  /* Drain every byte, or the descriptor stays readable and select
     returns immediately forever.  */
  while (emacs_read (fd, buf, sizeof buf) > 0)
    ;
  worker_wakeup_pending = 1;
}

static void
worker_wakeup_init (void)
{
  if (worker_wakeup_pipe[0] >= 0)
    return;

  int fds[2];
  if (emacs_pipe (fds) < 0)
    return;
  if (fds[0] >= FD_SETSIZE || fds[1] >= FD_SETSIZE)
    {
      emacs_close (fds[0]);
      emacs_close (fds[1]);
      return;
    }
  /* A full pipe is already readable, so a failed write is harmless.  */
  fcntl (fds[0], F_SETFL, O_NONBLOCK);
  fcntl (fds[1], F_SETFL, O_NONBLOCK);
  worker_wakeup_pipe[0] = fds[0];
  worker_wakeup_pipe[1] = fds[1];
  add_non_keyboard_read_fd (fds[0], worker_wakeup_callback, NULL);
}

static void
worker_wakeup_main (void)
{
  if (worker_wakeup_pipe[1] < 0)
    return;
  char byte = 0;
  emacs_write (worker_wakeup_pipe[1], &byte, 1);
}

bool
threads_wakeup_pending_p (void)
{
  if (!worker_wakeup_pending)
    return false;
  worker_wakeup_pending = 0;
  return true;
}
#else
static void
worker_wakeup_init (void)
{
}

static void
worker_wakeup_main (void)
{
}

bool
threads_wakeup_pending_p (void)
{
  return false;
}
#endif

void
finalize_one_channel (struct Lisp_Channel *channel)
{
  sys_cond_destroy (channel->cond);
#ifdef HAVE_MPS
  xfree (channel->cond);
#endif
}

DEFUN ("make-channel", Fmake_channel, Smake_channel, 0, 0, 0,
       doc: /* Create a message channel between threads.
Messages sent with `channel-send' are received in order with
`channel-receive'.  */)
  (void)
{
  struct Lisp_Channel *channel
    = ALLOCATE_ZEROED_PSEUDOVECTOR (struct Lisp_Channel, queue_tail,
				   PVEC_CHANNEL);
  channel->queue_head = Qnil;
  channel->queue_tail = Qnil;
  channel->count = 0;
  worker_wakeup_init ();
#ifdef HAVE_MPS
  channel->cond = xzalloc (sizeof (*channel->cond));
#endif
  sys_cond_init (channel->cond);

  Lisp_Object result;
  XSETCHANNEL (result, channel);
  return result;
}

DEFUN ("channel-send", Fchannel_send, Schannel_send, 2, 2, 0,
       doc: /* Send VALUE through CHANNEL and return it.
Never blocks: the queue is unbounded.  */)
  (Lisp_Object channel, Lisp_Object value)
{
  CHECK_CHANNEL (channel);
  struct Lisp_Channel *ch = XCHANNEL (channel);
  Lisp_Object cell = Fcons (value, Qnil);

  if (NILP (ch->queue_tail))
    ch->queue_head = cell;
  else
    XSETCDR (ch->queue_tail, cell);
  ch->queue_tail = cell;
  ch->count++;

  channel_record_event (channel, "channel-send", ch->count);
  sys_cond_signal (ch->cond);
  /* If the main thread may be blocked in select, get it out so it can
     consume this message.  The main thread itself never needs this.  */
  if (current_thread && current_thread != &main_thread.s)
    worker_wakeup_main ();
  return value;
}

DEFUN ("channel-pending-p", Fchannel_pending_p, Schannel_pending_p, 1, 1, 0,
       doc: /* Return non-nil if CHANNEL has queued messages.  */)
  (Lisp_Object channel)
{
  CHECK_CHANNEL (channel);
  return XCHANNEL (channel)->count > 0 ? Qt : Qnil;
}

static void
channel_receive_callback (void *arg)
{
  struct Lisp_Channel *ch = arg;
  struct thread_state *self = current_thread;

  /* The caller runs under the global lock; the wait releases it until
     a sender signals.  Spurious wakeups and thread signals are handled
     by re-checking the queue and the error symbol.  */
  while (ch->count == 0 && NILP (self->error_symbol))
    sys_cond_wait (ch->cond, &global_lock);
  post_acquire_global_lock (self);
}

DEFUN ("channel-receive", Fchannel_receive, Schannel_receive, 1, 1, 0,
       doc: /* Receive the oldest message from CHANNEL, waiting if empty.
Blocks (releasing the global lock) until a message arrives or this
thread is signaled.  */)
  (Lisp_Object channel)
{
  CHECK_CHANNEL (channel);
  struct Lisp_Channel *ch = XCHANNEL (channel);

  if (ch->count == 0)
    flush_stack_call_func (channel_receive_callback, ch);
  if (ch->count == 0)
    /* A signal interrupted the wait; it is raised by the switch code.  */
    return Qnil;

  Lisp_Object value = XCAR (ch->queue_head);
  ch->queue_head = XCDR (ch->queue_head);
  ch->count--;
  if (ch->count == 0)
    ch->queue_tail = Qnil;
  channel_record_event (channel, "channel-receive", ch->count);
  return value;
}

DEFUN ("channelp", Fchannelp, Schannelp, 1, 1, 0,
       doc: /* Return t if OBJECT is a channel.  */)
  (Lisp_Object object)
{
  return CHANNELP (object) ? Qt : Qnil;
}



struct select_args
{
  select_func *func;
  int max_fds;
  fd_set *rfds;
  fd_set *wfds;
  fd_set *efds;
  struct timespec *timeout;
  sigset_t *sigmask;
  int result;
};

static void
really_call_select (void *arg)
{
  struct select_args *sa = arg;
  struct thread_state *self = current_thread;
  sigset_t oldset;

  block_interrupt_signal (&oldset);
  self->not_holding_lock = 1;
  release_global_lock ();
  restore_signal_mask (&oldset);

  sa->result = (sa->func) (sa->max_fds, sa->rfds, sa->wfds, sa->efds,
			   sa->timeout, sa->sigmask);

  release_select_lock ();

  block_interrupt_signal (&oldset);
  /* If we were interrupted by C-g while inside sa->func above, the
     signal handler could have called maybe_reacquire_global_lock, in
     which case we are already holding the lock and shouldn't try
     taking it again, or else we will hang forever.  */
  if (self->not_holding_lock)
    {
      acquire_global_lock (self);
      self->not_holding_lock = 0;
    }
  restore_signal_mask (&oldset);
}

int
thread_select (select_func *func, int max_fds, fd_set *rfds,
	       fd_set *wfds, fd_set *efds, struct timespec *timeout,
	       sigset_t *sigmask)
{
  struct select_args sa;

  sa.func = func;
  sa.max_fds = max_fds;
  sa.rfds = rfds;
  sa.wfds = wfds;
  sa.efds = efds;
  sa.timeout = timeout;
  sa.sigmask = sigmask;
#if defined HAVE_ANDROID && !defined ANDROID_STUBIFY
  android_before_select ();
#endif /* HAVE_ANDROID && !defined ANDROID_STUBIFY */
  flush_stack_call_func (really_call_select, &sa);
  return sa.result;
}


#ifndef HAVE_MPS
static void
mark_one_thread (struct thread_state *thread)
{
  /* Get the stack top now, in case mark_specpdl changes it.  */
  void const *stack_top = thread->stack_top;

  mark_specpdl (thread->m_specpdl, thread->m_specpdl_ptr);

  mark_c_stack (thread->m_stack_bottom, stack_top);

  for (struct handler *handler = thread->m_handlerlist;
       handler; handler = handler->next)
    {
      mark_object (handler->tag_or_ch);
      mark_object (handler->val);
    }

  if (thread->m_current_buffer)
    {
      Lisp_Object tem;
      XSETBUFFER (tem, thread->m_current_buffer);
      mark_object (tem);
    }

  mark_bytecode (thread->bc);

  /* No need to mark Lisp_Object members like m_last_thing_searched,
     as mark_threads_callback does that by calling mark_object.  */
}

static void
mark_threads_callback (void *ignore)
{
  struct thread_state *iter;

  for (iter = all_threads; iter; iter = iter->next_thread)
    {
      Lisp_Object thread_obj;

      XSETTHREAD (thread_obj, iter);
      mark_object (thread_obj);
      mark_one_thread (iter);
    }
}

void
mark_threads (void)
{
  flush_stack_call_func (mark_threads_callback, NULL);
}

void
unmark_main_thread (void)
{
  main_thread.s.header.size &= ~ARRAY_MARK_FLAG;
}

#endif // not HAVE_MPS


static void
yield_callback (void *ignore)
{
  struct thread_state *self = current_thread;

  release_global_lock ();
  if (self != &main_thread.s && ui_wanted_load ())
    {
      /* The UI is waiting for the lock.  Sleeping (rather than just
	 yielding) matters: the UI is blocked on the mutex, and a
	 running thread would otherwise reacquire it first.  We hold no
	 lock here, so the sleep cannot delay the UI.  The acquisition
	 path below backs off again if the flag is still set when this
	 worker gets the lock, so one sleep is enough here.  */
      ui_handoffs_bump ();
      sys_thread_sleep (1);
    }
  sys_thread_yield ();
  acquire_global_lock (self);
}

DEFUN ("thread-yield", Fthread_yield, Sthread_yield, 0, 0, 0,
       doc: /* Yield the CPU to another thread.  */)
     (void)
{
  flush_stack_call_func (yield_callback, NULL);
  return Qnil;
}

static Lisp_Object
invoke_thread_function (void)
{
  specpdl_ref count = SPECPDL_INDEX ();

  current_thread->result = calln (current_thread->function);
  return unbind_to (count, Qnil);
}

static Lisp_Object last_thread_error;

static Lisp_Object
record_thread_error (Lisp_Object error_form)
{
  last_thread_error = error_form;
  return error_form;
}

static void *
run_thread (void *state)
{
  /* Make sure stack_top and m_stack_bottom are properly aligned as GC
     expects.  */
  union
  {
    Lisp_Object o;
    void *p;
    char c;
  } stack_pos;

  struct thread_state *self = state;
  struct thread_state **iter;
#ifdef THREADS_ENABLED
#if defined HAVE_ANDROID && !defined ANDROID_STUBIFY
  jint rc;
#endif /* #if defined HAVE_ANDROID && !defined ANDROID_STUBIFY */
#endif /* THREADS_ENABLED */

#ifdef HAVE_NS
  /* Allocate an autorelease pool in case this thread calls any
     Objective C code.

     FIXME: In long running threads we may want to drain the pool
     regularly instead of just at the end.  */
  void *pool = ns_alloc_autorelease_pool ();
#endif

#ifdef THREADS_ENABLED
#if defined HAVE_ANDROID && !defined ANDROID_STUBIFY
  rc
    = (*android_jvm)->AttachCurrentThread (android_jvm, &self->java_env,
					   NULL);
  if (rc != JNI_OK)
    emacs_abort ();
#endif /* defined HAVE_ANDROID && !defined ANDROID_STUBIFY */
#endif /* THREADS_ENABLED */

  self->m_stack_bottom = self->stack_top = &stack_pos.c;
  self->thread_id = sys_thread_self ();

  if (self->thread_name)
    sys_thread_set_name (self->thread_name);

  /* Enter this thread's VM before touching any global variable.  The
     registry entry was written before this OS thread was created, so
     the read needs no lock.  */
  current_vm = vm_for_thread (self);

  acquire_global_lock (self);

  /* Put a dummy catcher at top-level so that handlerlist is never NULL.
     This is important since handlerlist->nextfree holds the freelist
     which would otherwise leak every time we unwind back to top-level.   */
#ifdef HAVE_MPS
  self->gc_info = igc_thread_add (self);
  handlerlist_sentinel = igc_alloc_handler ();
#else
  handlerlist_sentinel = xzalloc (sizeof (struct handler));
#endif
  handlerlist = handlerlist_sentinel->nextfree = handlerlist_sentinel;
  struct handler *c = push_handler (Qunbound, CATCHER);
  eassert (c == handlerlist_sentinel);
  handlerlist_sentinel->nextfree = NULL;
  handlerlist_sentinel->next = NULL;

  /* It might be nice to do something with errors here.  */
  internal_condition_case (invoke_thread_function, Qt, record_thread_error);

  update_processes_for_thread_death (Fcurrent_thread ());

  xfree (self->m_specpdl - 1);
  self->m_specpdl = NULL;
  self->m_specpdl_ptr = NULL;
  self->m_specpdl_end = NULL;
#ifdef HAVE_MPS
  igc_xfree (self->m_getcjmp);
  self->m_getcjmp = NULL;
#endif

   for (struct handler *c = handlerlist_sentinel, *c_next; c; c = c_next)
     {
       c_next = c->nextfree;
#ifndef HAVE_MPS
       xfree (c);
#elif !(defined DARWIN_OS && defined __arm64__)
       igc_xfree (c);
#endif
     }

  xfree (self->thread_name);

#ifdef HAVE_MPS
  igc_thread_remove (&self->gc_info);
#endif

  vm_remove_thread (self, true);

  current_thread = NULL;
  sys_cond_broadcast (self->thread_condvar);

#ifdef HAVE_NS
  ns_release_autorelease_pool (pool);
#endif

#ifdef THREADS_ENABLED
#if defined HAVE_ANDROID && !defined ANDROID_STUBIFY
  rc = (*android_jvm)->DetachCurrentThread (android_jvm);
  if (rc != JNI_OK)
    emacs_abort ();
#endif /* defined HAVE_ANDROID && !defined ANDROID_STUBIFY */
#endif /* THREADS_ENABLED */

  /* Unlink this thread from the list of all threads.  Note that we
     have to do this very late, after broadcasting our death.
     Otherwise the GC may decide to reap the thread_state object,
     leading to crashes.  */
  for (iter = &all_threads; *iter != self; iter = &(*iter)->next_thread)
    ;
  *iter = (*iter)->next_thread;

  release_global_lock ();

  return NULL;
}

static void
free_search_regs (struct re_registers *regs)
{
  if (regs->num_regs != 0)
    {
      xfree (regs->start);
      xfree (regs->end);
    }
}

void
finalize_one_thread (struct thread_state *state)
{
  free_search_regs (&state->m_search_regs);
  free_search_regs (&state->m_saved_search_regs);
  sys_cond_destroy (state->thread_condvar);
#ifdef HAVE_MPS
  xfree (state->thread_condvar);
#endif
  free_bc_thread (state->bc);
}

DEFUN ("make-thread", Fmake_thread, Smake_thread, 1, 4, 0,
       doc: /* Start a new thread and run FUNCTION in it.
When the function exits, the thread dies.
If NAME is given, it must be a string; it names the new thread.

BUFFER-DISPOSITION determines how attached the thread is to its current
buffer.  If the value is t, that buffer can't be killed.  Any other
value, including nil (the default), means that if its buffer is killed,
the thread is switched to another buffer and receives an error signal
`thread-buffer-killed'.  But if the value is symbol `silently', no error
will be signaled.

If ISOLATED is non-nil, the thread runs in its own VM context: it gets
a private copy of the global variable slots, so `setq' of a global
variable inside the thread does not change the value seen by other
threads.  Symbols (the obarray) are still shared.  This is an
experimental worker-VM facility; see WORKER_VM.md.  */)
  (Lisp_Object function, Lisp_Object name, Lisp_Object buffer_disposition,
   Lisp_Object isolated)
{
  /* Can't start a thread in temacs.  */
  if (!initialized)
    emacs_abort ();

  if (!NILP (name))
    CHECK_STRING (name);

  struct thread_state *new_thread
    = ALLOCATE_ZEROED_PSEUDOVECTOR (struct thread_state, event_object,
				    PVEC_THREAD);
  new_thread->function = function;
  new_thread->name = name;
#ifdef HAVE_MPS
  new_thread->m_getcjmp = igc_xzalloc_ambig (sizeof (*new_thread->m_getcjmp),
					    "jmp_buf");
  new_thread->thread_condvar = xzalloc (sizeof (*new_thread->thread_condvar));
  new_thread->bc = xzalloc (sizeof (*new_thread->bc));
#endif
  /* Perhaps copy m_last_thing_searched from parent?  */
  new_thread->m_current_buffer = current_thread->m_current_buffer;

  ptrdiff_t size = 50;
  union specbinding *pdlvec = xzalloc ((1 + size) * sizeof (union specbinding));
  new_thread->m_specpdl = pdlvec + 1;  /* Skip the dummy entry.  */
  new_thread->m_specpdl_end = new_thread->m_specpdl + size;
  new_thread->m_specpdl_ptr = new_thread->m_specpdl;

  init_bc_thread (new_thread->bc);
  sys_cond_init (new_thread->thread_condvar);

  /* Give the thread its own VM context if requested, before the OS
     thread exists (run_thread reads the registry entry lock-free).  */
  if (!NILP (isolated))
    {
#ifdef HAVE_MPS
      vm_set_thread (new_thread, vm_create_isolated ());
#else
      /* Without MPS there is no way to root a VM's globals block, so
	 the Lisp_Object slots would be collected under the worker's
	 feet.  Refuse rather than corrupt memory.  */
      error ("Isolated VMs require the MPS garbage collector");
#endif
    }

  /* We'll need locking here eventually.  */
  new_thread->next_thread = all_threads;
  all_threads = new_thread;

  char const *c_name = !NILP (name) ? SSDATA (ENCODE_SYSTEM (name)) : NULL;
  if (c_name)
    new_thread->thread_name = xstrdup (c_name);
  else
    new_thread->thread_name = NULL;
  sys_thread_t thr;
  if (! sys_thread_create (&thr, run_thread, new_thread))
    {
      /* Restore the previous situation.  */
      all_threads = all_threads->next_thread;
      /* The VM was created before the OS thread; the thread will never
	 run its exit path, so release it here.  The caller's TLS still
	 points at its own VM, so don't reset it.  */
      vm_remove_thread (new_thread, false);
#ifdef THREADS_ENABLED
      error ("Could not start a new thread");
#else
      error ("Concurrency is not supported in this configuration");
#endif
    }

  new_thread->buffer_disposition = buffer_disposition;

  /* FIXME: race here where new thread might not be filled in?  */
  Lisp_Object result;
  XSETTHREAD (result, new_thread);
  return result;
}

DEFUN ("vm-main-p", Fvm_main_p, Svm_main_p, 0, 0, 0,
       doc: /* Debug helper: non-nil if the current VM is the main VM.  */)
  (void)
{
  return current_vm == &main_vm_ctx ? Qt : Qnil;
}

/* Debug counter for stage 5: specpdl entries skipped at a thread
   switch because the binding already lives in this VM's own override
   table.  Monotonic and never reset.  */
static uint64_t vm_switch_skips;

void
vm_note_switch_skip (void)
{
  vm_switch_skips++;
}

DEFUN ("worker-vm-switch-skips", Fworker_vm_switch_skips,
       Sworker_vm_switch_skips, 0, 0, 0,
       doc: /* Debug helper: count of thread-switch bindings skipped as
already VM-local (worker-VM stage 5).  */)
  (void)
{
  return make_fixnum (vm_switch_skips);
}

DEFUN ("worker-ui-handoffs", Fworker_ui_handoffs,
       Sworker_ui_handoffs, 0, 0, 0,
       doc: /* Debug helper: count of worker yields that waited for the
main thread to take the global lock first (worker-VM UI priority).  */)
  (void)
{
  return make_fixnum (ui_handoffs_load ());
}

DEFUN ("worker-ui-lock-waits", Fworker_ui_lock_waits,
       Sworker_ui_lock_waits, 0, 0, 0,
       doc: /* Debug helper: count of main-thread global-lock waits since
startup (worker-VM UI priority diagnostics).  */)
  (void)
{
  return make_fixnum (ui_lock_waits_load ());
}

DEFUN ("worker-ui-lock-wait-us", Fworker_ui_lock_wait_us,
       Sworker_ui_lock_wait_us, 0, 0, 0,
       doc: /* Debug helper: cumulative microseconds the main thread spent
waiting for the global lock (worker-VM UI priority diagnostics).  */)
  (void)
{
  return make_fixnum (ui_lock_wait_ns_load () / 1000);
}

DEFUN ("worker-ui-lock-blocks", Fworker_ui_lock_blocks,
       Sworker_ui_lock_blocks, 0, 0, 0,
       doc: /* Debug helper: count of main-thread lock waits that fell back
to the blocking mutex after the trylock spin (worker-VM diagnostics).  */)
  (void)
{
  return make_fixnum (ui_lock_blocks_load ());
}

DEFUN ("worker-ui-lock-spin-us", Fworker_ui_lock_spin_us,
       Sworker_ui_lock_spin_us, 0, 0, 0,
       doc: /* Debug helper: cumulative microseconds the main thread spent
in the trylock spin (worker-VM diagnostics).  */)
  (void)
{
  return make_fixnum (ui_lock_spin_ns_load () / 1000);
}

DEFUN ("worker-ui-lock-block-us", Fworker_ui_lock_block_us,
       Sworker_ui_lock_block_us, 0, 0, 0,
       doc: /* Debug helper: cumulative microseconds the main thread spent
blocked on the mutex fallback (worker-VM diagnostics).  */)
  (void)
{
  return make_fixnum (ui_lock_block_ns_load () / 1000);
}

DEFUN ("worker-ui-lock-wait-max-us", Fworker_ui_lock_wait_max_us,
       Sworker_ui_lock_wait_max_us, 0, 0, 0,
       doc: /* Debug helper: longest single global-lock wait of the main
thread, in microseconds (worker-VM diagnostics).  */)
  (void)
{
  return make_fixnum (__atomic_load_n (&ui_lock_wait_max_ns, __ATOMIC_RELAXED)
		      / 1000);
}

DEFUN ("worker-ui-lock-block-max-us", Fworker_ui_lock_block_max_us,
       Sworker_ui_lock_block_max_us, 0, 0, 0,
       doc: /* Debug helper: longest single mutex-fallback block of the
main thread, in microseconds (worker-VM diagnostics).  */)
  (void)
{
  return make_fixnum (__atomic_load_n (&ui_lock_block_max_ns, __ATOMIC_RELAXED)
		      / 1000);
}

DEFUN ("current-thread", Fcurrent_thread, Scurrent_thread, 0, 0, 0,
       doc: /* Return the current thread.  */)
  (void)
{
  Lisp_Object result;
  XSETTHREAD (result, current_thread);
  return result;
}

DEFUN ("thread-name", Fthread_name, Sthread_name, 1, 1, 0,
       doc: /* Return the name of the THREAD.
The name is the same object that was passed to `make-thread'.  */)
     (Lisp_Object thread)
{
  struct thread_state *tstate;

  CHECK_THREAD (thread);
  tstate = XTHREAD (thread);

  return tstate->name;
}

static void
thread_signal_callback (void *arg)
{
  struct thread_state *tstate = arg;
  struct thread_state *self = current_thread;

  sys_cond_broadcast (tstate->wait_condvar);
  post_acquire_global_lock (self);
}

static void
thread_set_error (struct thread_state *tstate, Lisp_Object error_symbol, Lisp_Object data)
{
  /* What to do if thread is already signaled?  */
  /* What if error_symbol is Qnil?  */
  tstate->error_symbol = error_symbol;
  tstate->error_data = data;
}

DEFUN ("thread-signal", Fthread_signal, Sthread_signal, 3, 3, 0,
       doc: /* Signal an error in a thread.
This acts like `signal', but arranges for the signal to be raised
in THREAD.  If THREAD is the current thread, acts just like `signal'.
This will interrupt a blocked call to `mutex-lock', `condition-wait',
or `thread-join' in the target thread.
If THREAD is the main thread, just the error message is shown.  */)
  (Lisp_Object thread, Lisp_Object error_symbol, Lisp_Object data)
{
  struct thread_state *tstate;

  CHECK_THREAD (thread);
  tstate = XTHREAD (thread);

  if (tstate == current_thread)
    Fsignal (error_symbol, data);

#ifdef THREADS_ENABLED
  if (main_thread_p (tstate))
    {
      /* Construct an event.  */
      struct input_event event;
      EVENT_INIT (event);
      event.kind = THREAD_EVENT;
      event.frame_or_window = Qnil;
      event.arg = list3 (Fcurrent_thread (), error_symbol, data);

      /* Store it into the input event queue.  */
      kbd_buffer_store_event (&event);
    }

  else
#endif
    {
      thread_set_error (tstate, error_symbol, data);

      if (tstate->wait_condvar)
	flush_stack_call_func (thread_signal_callback, tstate);
    }

  return Qnil;
}

DEFUN ("thread-live-p", Fthread_live_p, Sthread_live_p, 1, 1, 0,
       doc: /* Return t if THREAD is alive, or nil if it has exited.  */)
  (Lisp_Object thread)
{
  struct thread_state *tstate;

  CHECK_THREAD (thread);
  tstate = XTHREAD (thread);

  return thread_live_p (tstate) ? Qt : Qnil;
}

DEFUN ("thread-buffer-disposition", Fthread_buffer_disposition, Sthread_buffer_disposition,
       1, 1, 0,
       doc: /* Return the value of THREAD's buffer disposition.
See `make-thread' for the description of possible values.  */)
  (Lisp_Object thread)
{
  struct thread_state *tstate;

  CHECK_THREAD (thread);
  tstate = XTHREAD (thread);

  return tstate->buffer_disposition;
}

DEFUN ("thread-set-buffer-disposition", Fthread_set_buffer_disposition, Sthread_set_buffer_disposition,
       2, 2, 0,
       doc: /* Set THREAD's buffer disposition.
See `make-thread' for the description of possible values.

Buffer disposition of the main thread cannot be modified.  */)
  (Lisp_Object thread, Lisp_Object value)
{
  struct thread_state *tstate;

  CHECK_THREAD (thread);
  tstate = XTHREAD (thread);

  if (main_thread_p (tstate))
    CHECK_TYPE (NILP (value), Qnull, value);

  tstate->buffer_disposition = value;

  return value;
}

DEFUN ("thread--blocker", Fthread_blocker, Sthread_blocker, 1, 1, 0,
       doc: /* Return the object that THREAD is blocking on.
If THREAD is blocked in `thread-join' on a second thread, return that
thread.
If THREAD is blocked in `mutex-lock', return the mutex.
If THREAD is blocked in `condition-wait', return the condition variable.
Otherwise, if THREAD is not blocked, return nil.  */)
  (Lisp_Object thread)
{
  struct thread_state *tstate;

  CHECK_THREAD (thread);
  tstate = XTHREAD (thread);

  return tstate->event_object;
}

static void
thread_join_callback (void *arg)
{
  struct thread_state *tstate = arg;
  struct thread_state *self = current_thread;
  Lisp_Object thread;

  XSETTHREAD (thread, tstate);
  self->event_object = thread;
  self->wait_condvar = tstate->thread_condvar;
  while (thread_live_p (tstate) && NILP (self->error_symbol))
    sys_cond_wait (self->wait_condvar, &global_lock);

  self->wait_condvar = NULL;
  self->event_object = Qnil;
  post_acquire_global_lock (self);
}

DEFUN ("thread-join", Fthread_join, Sthread_join, 1, 1, 0,
       doc: /* Wait for THREAD to exit.
This blocks the current thread until THREAD exits or until the current
thread is signaled.  It returns the result of the THREAD function.  It
is an error for a thread to try to join itself.  */)
  (Lisp_Object thread)
{
  struct thread_state *tstate;
  Lisp_Object error_symbol, error_data;

  CHECK_THREAD (thread);
  tstate = XTHREAD (thread);

  if (tstate == current_thread)
    error ("Cannot join current thread");

  error_symbol = tstate->error_symbol;
  error_data = tstate->error_data;

  if (thread_live_p (tstate))
    flush_stack_call_func (thread_join_callback, tstate);

  if (!NILP (error_symbol))
    Fsignal (error_symbol, error_data);

  return tstate->result;
}

DEFUN ("all-threads", Fall_threads, Sall_threads, 0, 0, 0,
       doc: /* Return a list of all the live threads.  */)
  (void)
{
  Lisp_Object result = Qnil;
  struct thread_state *iter;

  for (iter = all_threads; iter; iter = iter->next_thread)
    {
      if (thread_live_p (iter))
	{
	  Lisp_Object thread;

	  XSETTHREAD (thread, iter);
	  result = Fcons (thread, result);
	}
    }

  return result;
}

DEFUN ("thread-last-error", Fthread_last_error, Sthread_last_error, 0, 1, 0,
       doc: /* Return the last error form recorded by a dying thread.
If CLEANUP is non-nil, remove this error form from history.  */)
     (Lisp_Object cleanup)
{
  Lisp_Object result = last_thread_error;

  if (!NILP (cleanup))
    last_thread_error = Qnil;

  return result;
}



bool
thread_check_current_buffer (struct buffer *buffer)
{
  struct thread_state *iter;

  for (iter = all_threads; iter; iter = iter->next_thread)
    {
      if (iter == current_thread)
	continue;

      if (iter->m_current_buffer == buffer && EQ (iter->buffer_disposition, Qt))
	return true;
    }

  return false;
}

void
thread_all_before_buffer_killed (Lisp_Object current)
{
  struct thread_state *iter;
  struct buffer *other = NULL;
  struct buffer *b = XBUFFER (current);
  struct thread_state *caller_thread = current_thread;

  for (iter = all_threads; iter; iter = iter->next_thread)
    {
      if (iter == caller_thread)
	continue;

      if (iter->m_current_buffer == b)
	{
	  Lisp_Object thread;

	  XSETTHREAD (thread, iter);

	  if (other == NULL)
	    other = XBUFFER (Fother_buffer (current, Qnil, Qnil));

	  if (!EQ (iter->buffer_disposition, Qsilently))
	    thread_set_error (iter, Qthread_buffer_killed, Qnil);

	  iter->m_current_buffer = other;
	}
    }
}



bool
main_thread_p (const void *ptr)
{
  return ptr == &main_thread.s;
}

bool
in_current_thread (void)
{
  if (current_thread == NULL)
    return false;
  return sys_thread_equal (sys_thread_self (), current_thread->thread_id);
}

void
init_threads (void)
{
  sys_cond_init (main_thread.s.thread_condvar);
  sys_mutex_init (&global_lock);
  sys_mutex_lock (&global_lock);
  current_thread = &main_thread.s;
#if defined HAVE_ANDROID && !defined ANDROID_STUBIFY
  current_thread->java_env = android_java_env;
#endif /* defined HAVE_ANDROID && !defined ANDROID_STUBIFY */

  main_thread.s.thread_id = sys_thread_self ();
  main_thread.s.buffer_disposition = Qnil;
#ifdef HAVE_MPS
  main_thread.s.bc = xzalloc (sizeof (*main_thread.s.bc));
#endif
  init_bc_thread (main_thread.s.bc);
#ifdef HAVE_MPS
  igc_on_alloc_main_thread_bc ();
  igc_init_header (&main_thread.s.header.gc_header, IGC_OBJ_VECTOR);
#endif
}

DEFUN ("crdt--event-clear", Fcrdt_event_clear, Scrdt_event_clear,
       0, 0, 0,
       doc: /* Empty `crdt-event-log'.  */)
  (void)
{
  Vevent_log = Qnil;
  event_count = 0;
  return Qnil;
}

void
syms_of_threads (void)
{
#ifndef THREADS_ENABLED
  if (0)
#endif
    {
      defsubr (&Sthread_yield);
      defsubr (&Smake_thread);
      defsubr (&Svm_main_p);
      defsubr (&Sworker_vm_switch_skips);
      defsubr (&Sworker_ui_handoffs);
      defsubr (&Sworker_ui_lock_waits);
      defsubr (&Sworker_ui_lock_wait_us);
      defsubr (&Sworker_ui_lock_blocks);
      defsubr (&Sworker_ui_lock_spin_us);
      defsubr (&Sworker_ui_lock_block_us);
      defsubr (&Sworker_ui_lock_wait_max_us);
      defsubr (&Sworker_ui_lock_block_max_us);
      defsubr (&Scurrent_thread);
      defsubr (&Sthread_name);
      defsubr (&Sthread_signal);
      defsubr (&Sthread_live_p);
      defsubr (&Sthread_join);
      defsubr (&Sthread_blocker);
      defsubr (&Sall_threads);
      defsubr (&Smake_mutex);
      defsubr (&Smutex_lock);
      defsubr (&Smutex_unlock);
      defsubr (&Smutex_name);
      defsubr (&Smake_condition_variable);
      defsubr (&Scondition_wait);
      defsubr (&Scondition_notify);
      defsubr (&Scondition_mutex);
      defsubr (&Scondition_name);
      defsubr (&Smake_channel);
      defsubr (&Schannelp);
      defsubr (&Schannel_send);
      defsubr (&Schannel_pending_p);
      defsubr (&Schannel_receive);
      defsubr (&Scrdt_event_clear);
      DEFVAR_LISP ("crdt-event-log", Vevent_log,
		   doc: /* Channel events, newest first, for time-travel packages.
Each record is (SEQ KIND CHANNEL QUEUED): KIND is `channel-send' or
`channel-receive' and QUEUED is the queue length after the operation.
Sequence numbers share one counter with `crdt-replay-log', so the two
logs merge into a single causal order.  Bounded by
`crdt-event-limit'.  */);
      DEFVAR_INT ("crdt-event-limit", event_limit,
		  doc: /* Maximum channel event records kept; 0 (the default)
disables recording.  */);
      defsubr (&Sthread_last_error);
      defsubr (&Sthread_buffer_disposition);
      defsubr (&Sthread_set_buffer_disposition);

      staticpro (&last_thread_error);
      last_thread_error = Qnil;

      Fprovide (intern_c_string ("threads"), Qnil);
    }

  DEFSYM (Qthreadp, "threadp");
  DEFSYM (Qmutexp, "mutexp");
  DEFSYM (Qcondition_variable_p, "condition-variable-p");
  DEFSYM (Qchannelp, "channelp");
  DEFSYM (Qchannel, "channel");

  DEFSYM (Qthread_buffer_killed, "thread-buffer-killed");
  Fput (Qthread_buffer_killed, Qerror_conditions,
	list (Qthread_buffer_killed, Qerror));
  Fput (Qthread_buffer_killed, Qerror_message,
	build_string ("Thread's current buffer killed"));
  DEFSYM (Qsilently, "silently");

  DEFVAR_LISP ("main-thread", Vmain_thread,
    doc: /* The main thread of Emacs.  */);
#ifdef THREADS_ENABLED
  XSETTHREAD (Vmain_thread, &main_thread.s);
#else
  Vmain_thread = Qnil;
#endif
}
