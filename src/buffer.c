/* Buffer manipulation primitives for GNU Emacs.

Copyright (C) 1985-2026 Free Software Foundation, Inc.

This file is part of GNU Emacs.

GNU Emacs is free software: you can redistribute it and/or modify
it under the terms of the GNU General Public License as published by
the Free Software Foundation, either version 3 of the License, or (at
your option) any later version.

GNU Emacs is distributed in the hope that it will be useful,
but WITHOUT ANY WARRANTY; without even the implied warranty of
MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
GNU General Public License for more details.

You should have received a copy of the GNU General Public License
along with GNU Emacs.  If not, see <https://www.gnu.org/licenses/>.  */

#include <config.h>

#include <sys/types.h>
#include <sys/stat.h>
#include <sys/param.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

#include "lisp.h"
#include "intervals.h"
#include "process.h"
#include "systime.h"
#include "window.h"
#include "commands.h"
#include "character.h"
#include "buffer.h"
#include "region-cache.h"
#include "indent.h"
#include "blockinput.h"
#include "keymap.h"
#include "frame.h"
#include "xwidget.h"
#include "itree.h"
#include "pdumper.h"
#include "igc.h"

#ifdef WINDOWSNT
#include "w32heap.h"		/* for mmap_* */
#endif

#ifdef HAVE_TREE_SITTER
#include "treesit.h"
#endif

/* Work around GCC bug 109847
   https://gcc.gnu.org/bugzilla/show_bug.cgi?id=109847
   which causes GCC to mistakenly complain about
   AUTO_STRING with "*scratch*".  */
#if GNUC_PREREQ (13, 0, 0)
# pragma GCC diagnostic ignored "-Wanalyzer-out-of-bounds"
#endif

/* This structure holds the default values of the buffer-local variables
   defined with DEFVAR_PER_BUFFER, that have special slots in each buffer.
   The default value occupies the same slot in this structure
   as an individual buffer's value occupies in that buffer.
   Setting the default value also goes through the alist of buffers
   and stores into each buffer that does not say it has a local value.  */

struct buffer buffer_defaults;

/* This structure marks which slots in a buffer have corresponding
   default values in buffer_defaults.
   Each such slot has a value in this structure.
   The value is a positive Lisp integer that must be smaller than
   MAX_PER_BUFFER_VARS.

   When a buffer has its own local value for a slot,
   the entry for that slot (found in the same slot in this structure)
   is turned on in the buffer's local_flags array.

   If a slot in this structure is -1, then even though there may
   be a DEFVAR_PER_BUFFER for the slot, there is no default value for it;
   and the corresponding slot in buffer_defaults is not used.

   If a slot in this structure corresponding to a DEFVAR_PER_BUFFER is
   zero, that is a bug.  */

struct buffer buffer_local_flags;

/* This structure holds the names of symbols whose values may be
   buffer-local.  It is indexed and accessed in the same way as the above.  */

struct buffer buffer_local_symbols;

/* Return the symbol of the per-buffer variable at offset OFFSET in
   the buffer structure.  */

#define PER_BUFFER_SYMBOL(OFFSET) \
      (*(Lisp_Object *)((OFFSET) + (char *) &buffer_local_symbols))

/* Maximum length of an overlay vector.  */
#define OVERLAY_COUNT_MAX						\
  ((ptrdiff_t) min (MOST_POSITIVE_FIXNUM,				\
		    min (PTRDIFF_MAX, SIZE_MAX) / word_size))

/* Flags indicating which built-in buffer-local variables
   are permanent locals.  */
static char buffer_permanent_local_flags[MAX_PER_BUFFER_VARS];

/* Number of per-buffer variables used.  */

static int last_per_buffer_idx;

static void call_overlay_mod_hooks (Lisp_Object list, Lisp_Object overlay,
                                    bool after, Lisp_Object arg1,
                                    Lisp_Object arg2, Lisp_Object arg3);
static void reset_buffer_local_variables (struct buffer *, int);

/* Alist of all buffer names vs the buffers.  This used to be
   a Lisp-visible variable, but is no longer, to prevent lossage
   due to user rplac'ing this alist or its elements.  */
Lisp_Object Vbuffer_alist;

static Lisp_Object QSFundamental;	/* A string "Fundamental".  */

static void alloc_buffer_text (struct buffer *, ptrdiff_t);
static void free_buffer_text (struct buffer *b);
static void copy_overlays (struct buffer *, struct buffer *);
static void modify_overlay (struct buffer *, ptrdiff_t, ptrdiff_t);
static Lisp_Object buffer_lisp_local_variables (struct buffer *, bool);
static Lisp_Object buffer_local_variables_1 (struct buffer *buf, int offset, Lisp_Object sym);

static void
CHECK_OVERLAY (Lisp_Object x)
{
  CHECK_TYPE (OVERLAYP (x), Qoverlayp, x);
}

/* Convert the position POS to an EMACS_INT that fits in a fixnum.
   Yield POS's value if POS is already a fixnum, POS's marker position
   if POS is a marker, and MOST_NEGATIVE_FIXNUM or
   MOST_POSITIVE_FIXNUM if POS is a negative or positive bignum.
   Signal an error if POS is not of the proper form.  */

EMACS_INT
fix_position (Lisp_Object pos)
{
  if (FIXNUMP (pos))
    return XFIXNUM (pos);
  if (MARKERP (pos))
    return marker_position (pos);
  CHECK_TYPE (BIGNUMP (pos), Qinteger_or_marker_p, pos);
  return !NILP (Fnatnump (pos)) ? MOST_POSITIVE_FIXNUM : MOST_NEGATIVE_FIXNUM;
}

/* These setters are used only in this file, so they can be private.
   The public setters are inline functions defined in buffer.h.  */
static void
bset_abbrev_mode (struct buffer *b, Lisp_Object val)
{
  b->abbrev_mode_ = val;
}
static void
bset_abbrev_table (struct buffer *b, Lisp_Object val)
{
  b->abbrev_table_ = val;
}
static void
bset_auto_fill_function (struct buffer *b, Lisp_Object val)
{
  b->auto_fill_function_ = val;
}
static void
bset_auto_save_file_format (struct buffer *b, Lisp_Object val)
{
  b->auto_save_file_format_ = val;
}
static void
bset_auto_save_file_name (struct buffer *b, Lisp_Object val)
{
  b->auto_save_file_name_ = val;
}
static void
bset_backed_up (struct buffer *b, Lisp_Object val)
{
  b->backed_up_ = val;
}
static void
bset_begv_marker (struct buffer *b, Lisp_Object val)
{
  b->begv_marker_ = val;
}
static void
bset_bidi_display_reordering (struct buffer *b, Lisp_Object val)
{
  b->bidi_display_reordering_ = val;
}
static void
bset_bidi_paragraph_start_re (struct buffer *b, Lisp_Object val)
{
  b->bidi_paragraph_start_re_ = val;
}
static void
bset_bidi_paragraph_separate_re (struct buffer *b, Lisp_Object val)
{
  b->bidi_paragraph_separate_re_ = val;
}
static void
bset_buffer_file_coding_system (struct buffer *b, Lisp_Object val)
{
  b->buffer_file_coding_system_ = val;
}
static void
bset_ctl_arrow (struct buffer *b, Lisp_Object val)
{
  b->ctl_arrow_ = val;
}
static void
bset_cursor_in_non_selected_windows (struct buffer *b, Lisp_Object val)
{
  b->cursor_in_non_selected_windows_ = val;
}
static void
bset_cursor_type (struct buffer *b, Lisp_Object val)
{
  b->cursor_type_ = val;
}
static void
bset_display_table (struct buffer *b, Lisp_Object val)
{
  b->display_table_ = val;
}
static void
bset_extra_line_spacing (struct buffer *b, Lisp_Object val)
{
  b->extra_line_spacing_ = val;
}
#ifdef HAVE_TREE_SITTER
static void
bset_ts_parser_list (struct buffer *b, Lisp_Object val)
{
  b->ts_parser_list_ = val;
}
#endif
static void
bset_file_format (struct buffer *b, Lisp_Object val)
{
  b->file_format_ = val;
}
static void
bset_file_truename (struct buffer *b, Lisp_Object val)
{
  b->file_truename_ = val;
}
static void
bset_fringe_cursor_alist (struct buffer *b, Lisp_Object val)
{
  b->fringe_cursor_alist_ = val;
}
static void
bset_fringe_indicator_alist (struct buffer *b, Lisp_Object val)
{
  b->fringe_indicator_alist_ = val;
}
static void
bset_fringes_outside_margins (struct buffer *b, Lisp_Object val)
{
  b->fringes_outside_margins_ = val;
}
static void
bset_header_line_format (struct buffer *b, Lisp_Object val)
{
  b->header_line_format_ = val;
}
static void
bset_tab_line_format (struct buffer *b, Lisp_Object val)
{
  b->tab_line_format_ = val;
}
static void
bset_indicate_buffer_boundaries (struct buffer *b, Lisp_Object val)
{
  b->indicate_buffer_boundaries_ = val;
}
static void
bset_indicate_empty_lines (struct buffer *b, Lisp_Object val)
{
  b->indicate_empty_lines_ = val;
}
static void
bset_invisibility_spec (struct buffer *b, Lisp_Object val)
{
  b->invisibility_spec_ = val;
}
static void
bset_left_fringe_width (struct buffer *b, Lisp_Object val)
{
  b->left_fringe_width_ = val;
}
static void
bset_major_mode (struct buffer *b, Lisp_Object val)
{
  b->major_mode_ = val;
}
static void
bset_local_minor_modes (struct buffer *b, Lisp_Object val)
{
  b->local_minor_modes_ = val;
}
static void
bset_mark (struct buffer *b, Lisp_Object val)
{
  b->mark_ = val;
}
static void
bset_mode_line_format (struct buffer *b, Lisp_Object val)
{
  b->mode_line_format_ = val;
}
static void
bset_mode_name (struct buffer *b, Lisp_Object val)
{
  b->mode_name_ = val;
}
static void
bset_name (struct buffer *b, Lisp_Object val)
{
  b->name_ = val;
}
static void
bset_last_name (struct buffer *b, Lisp_Object val)
{
  b->last_name_ = val;
}
static void
bset_overwrite_mode (struct buffer *b, Lisp_Object val)
{
  b->overwrite_mode_ = val;
}
static void
bset_pt_marker (struct buffer *b, Lisp_Object val)
{
  b->pt_marker_ = val;
}
static void
bset_right_fringe_width (struct buffer *b, Lisp_Object val)
{
  b->right_fringe_width_ = val;
}
static void
bset_save_length (struct buffer *b, Lisp_Object val)
{
  b->save_length_ = val;
}
static void
bset_scroll_bar_width (struct buffer *b, Lisp_Object val)
{
  b->scroll_bar_width_ = val;
}
static void
bset_scroll_bar_height (struct buffer *b, Lisp_Object val)
{
  b->scroll_bar_height_ = val;
}
static void
bset_scroll_down_aggressively (struct buffer *b, Lisp_Object val)
{
  b->scroll_down_aggressively_ = val;
}
static void
bset_scroll_up_aggressively (struct buffer *b, Lisp_Object val)
{
  b->scroll_up_aggressively_ = val;
}
static void
bset_selective_display (struct buffer *b, Lisp_Object val)
{
  b->selective_display_ = val;
}
static void
bset_selective_display_ellipses (struct buffer *b, Lisp_Object val)
{
  b->selective_display_ellipses_ = val;
}
static void
bset_vertical_scroll_bar_type (struct buffer *b, Lisp_Object val)
{
  b->vertical_scroll_bar_type_ = val;
}
static void
bset_horizontal_scroll_bar_type (struct buffer *b, Lisp_Object val)
{
  b->horizontal_scroll_bar_type_ = val;
}
static void
bset_word_wrap (struct buffer *b, Lisp_Object val)
{
  b->word_wrap_ = val;
}
static void
bset_zv_marker (struct buffer *b, Lisp_Object val)
{
  b->zv_marker_ = val;
}

void
nsberror (Lisp_Object spec)
{
  if (STRINGP (spec))
    error ("No buffer named %s", SDATA (spec));
  error ("Invalid buffer argument");
}

DEFUN ("buffer-live-p", Fbuffer_live_p, Sbuffer_live_p, 1, 1, 0,
       doc: /* Return t if OBJECT is a buffer which has not been killed.
Value is nil if OBJECT is not a buffer or if it has been killed.  */)
  (Lisp_Object object)
{
  return ((BUFFERP (object) && BUFFER_LIVE_P (XBUFFER (object)))
	  ? Qt : Qnil);
}

DEFUN ("buffer-list", Fbuffer_list, Sbuffer_list, 0, 1, 0,
       doc: /* Return a list of all live buffers.
If the optional arg FRAME is a frame, return the buffer list in the
proper order for that frame: the buffers shown in FRAME come first,
followed by the rest of the buffers.  */)
  (Lisp_Object frame)
{
  Lisp_Object general;
  general = Fmapcar (Qcdr, Vbuffer_alist);

  if (FRAMEP (frame))
    {
      Lisp_Object framelist, prevlist, tail;

      framelist = Fcopy_sequence (XFRAME (frame)->buffer_list);
      prevlist = Fnreverse (Fcopy_sequence
			    (XFRAME (frame)->buried_buffer_list));

      /* Remove from GENERAL any buffer that duplicates one in
         FRAMELIST or PREVLIST.  */
      tail = framelist;
      while (CONSP (tail))
	{
	  general = Fdelq (XCAR (tail), general);
	  tail = XCDR (tail);
	}
      tail = prevlist;
      while (CONSP (tail))
	{
	  general = Fdelq (XCAR (tail), general);
	  tail = XCDR (tail);
	}

      return CALLN (Fnconc, framelist, general, prevlist);
    }
  else
    return general;
}

/* Like Fassoc, but use Fstring_equal to compare
   (which ignores text properties), and don't ever quit.  */

static Lisp_Object
assoc_ignore_text_properties (Lisp_Object key, Lisp_Object list)
{
  Lisp_Object tail;
  for (tail = list; CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object elt = XCAR (tail);
      if (!NILP (Fstring_equal (Fcar (elt), key)))
	return elt;
    }
  return Qnil;
}

DEFUN ("get-buffer", Fget_buffer, Sget_buffer, 1, 1, 0,
       doc: /* Return the buffer named BUFFER-OR-NAME.
BUFFER-OR-NAME must be either a string or a buffer.  If BUFFER-OR-NAME
is a string and there is no buffer with that name, return nil.  If
BUFFER-OR-NAME is a buffer, return it as given.  */)
  (register Lisp_Object buffer_or_name)
{
  if (BUFFERP (buffer_or_name))
    return buffer_or_name;
  CHECK_STRING (buffer_or_name);

  return Fcdr (assoc_ignore_text_properties (buffer_or_name, Vbuffer_alist));
}

DEFUN ("get-file-buffer", Fget_file_buffer, Sget_file_buffer, 1, 1, 0,
       doc: /* Return the buffer visiting file FILENAME (a string).
The buffer's `buffer-file-name' must match exactly the expansion of FILENAME.
If there is no such live buffer, return nil.
See also `find-buffer-visiting'.  */)
  (register Lisp_Object filename)
{
  register Lisp_Object tail, buf, handler;

  CHECK_STRING (filename);
  filename = Fexpand_file_name (filename, Qnil);

  /* If the file name has special constructs in it,
     call the corresponding file name handler.  */
  handler = Ffind_file_name_handler (filename, Qget_file_buffer);
  if (!NILP (handler))
    {
      Lisp_Object handled_buf = calln (handler, Qget_file_buffer,
				       filename);
      return BUFFERP (handled_buf) ? handled_buf : Qnil;
    }

  FOR_EACH_LIVE_BUFFER (tail, buf)
    {
      if (!STRINGP (BVAR (XBUFFER (buf), filename))) continue;
      if (!NILP (Fstring_equal (BVAR (XBUFFER (buf), filename), filename)))
	return buf;
    }
  return Qnil;
}

DEFUN ("get-truename-buffer", Fget_truename_buffer, Sget_truename_buffer, 1, 1, 0,
       doc: /* Return the buffer with `file-truename' equal to FILENAME (a string).
If there is no such live buffer, return nil.
See also `find-buffer-visiting'.  */)
  (register Lisp_Object filename)
{
  register Lisp_Object tail, buf;

  FOR_EACH_LIVE_BUFFER (tail, buf)
    {
      if (!STRINGP (BVAR (XBUFFER (buf), file_truename))) continue;
      if (!NILP (Fstring_equal (BVAR (XBUFFER (buf), file_truename), filename)))
	return buf;
    }
  return Qnil;
}

DEFUN ("find-buffer", Ffind_buffer, Sfind_buffer, 2, 2, 0,
       doc: /* Return the buffer with buffer-local VARIABLE `equal' to VALUE.
If there is no such live buffer, return nil.
See also `find-buffer-visiting'.  */)
  (Lisp_Object variable, Lisp_Object value)
{
  register Lisp_Object tail, buf;

  FOR_EACH_LIVE_BUFFER (tail, buf)
    {
      if (!NILP (Fequal (value, Fbuffer_local_value (variable, buf))))
	return buf;
    }
  return Qnil;
}

/* Run buffer-list-update-hook if Vrun_hooks is non-nil and BUF does
   not have buffer hooks inhibited.  */

static void
run_buffer_list_update_hook (struct buffer *buf)
{
  eassert (buf);
  if (! (NILP (Vrun_hooks) || buf->inhibit_buffer_hooks))
    calln (Vrun_hooks, Qbuffer_list_update_hook);
}

/* Section 556: every buffer owns a valid rope mirror from creation;
   initialize the fields that the mirror relies on.  reset_buffer must
   not clear them on a live buffer (kill-all-local-variables reset and
   minibuffer reuse keep the text).  */
static void
init_buffer_rope_fields (struct buffer *b)
{
  b->own_text.rope = Qnil;
  b->own_text.rope_modiff = b->own_text.chars_modiff;
  b->own_text.rope_pre_modiff = 0;
  b->own_text.rope_edit_count = 0;
  b->own_text.rope_valid = true;
  b->own_text.rope_before_valid = false;
  b->own_text.rope_live = false;
}

DEFUN ("get-buffer-create", Fget_buffer_create, Sget_buffer_create, 1, 2, 0,
       doc: /* Return the buffer specified by BUFFER-OR-NAME, creating a new one if needed.
If BUFFER-OR-NAME is a string and a live buffer with that name exists,
return that buffer.  If no such buffer exists, create a new buffer with
that name and return it.

If BUFFER-OR-NAME starts with a space, the new buffer does not keep undo
information.  If optional argument INHIBIT-BUFFER-HOOKS is non-nil, the
new buffer does not run the hooks `kill-buffer-hook',
`kill-buffer-query-functions', and `buffer-list-update-hook'.  This
avoids slowing down internal or temporary buffers that are never
presented to users or passed on to other applications.

If BUFFER-OR-NAME is a buffer instead of a string, return it as given,
even if it is dead.  The return value is never nil.  */)
  (register Lisp_Object buffer_or_name, Lisp_Object inhibit_buffer_hooks)
{
  register Lisp_Object buffer, name;
  register struct buffer *b;

  buffer = Fget_buffer (buffer_or_name);
  if (!NILP (buffer))
    return buffer;

  if (SCHARS (buffer_or_name) == 0)
    error ("Empty string for buffer name is not allowed");

  b = allocate_buffer ();

  /* An ordinary buffer uses its own struct buffer_text.  */
  b->text = &b->own_text;
  b->base_buffer = NULL;
  /* No one shares the text with us now.  */
  b->indirections = 0;
  /* No one shows us now.  */
  b->window_count = 0;

  memset (&b->local_flags, 0, sizeof (b->local_flags));

  BUF_GAP_SIZE (b) = 20;
  BUF_WIN_START_BYTE (b) = BEG_BYTE;
  BUF_WIN_END_BYTE (b) = BEG_BYTE;
  block_input ();
  /* We allocate extra 1-byte at the tail and keep it always '\0' for
     anchoring a search.  */
  alloc_buffer_text (b, BUF_GAP_SIZE (b) + 1);
  unblock_input ();
  if (! BUF_BEG_ADDR (b))
    buffer_memory_full (BUF_GAP_SIZE (b) + 1);

  b->pt = BEG;
  b->begv = BEG;
  b->zv = BEG;
  b->pt_byte = BEG_BYTE;
  b->begv_byte = BEG_BYTE;
  b->zv_byte = BEG_BYTE;

  BUF_GPT (b) = BEG;
  BUF_GPT_BYTE (b) = BEG_BYTE;

  BUF_Z (b) = BEG;
  BUF_Z_BYTE (b) = BEG_BYTE;
  BUF_MODIFF (b) = 1;
  BUF_CHARS_MODIFF (b) = 1;
  BUF_OVERLAY_MODIFF (b) = 1;
  BUF_SAVE_MODIFF (b) = 1;
  BUF_COMPACT (b) = 1;
  set_buffer_intervals (b, NULL);
  init_buffer_rope_fields (b);
  BUF_UNCHANGED_MODIFIED (b) = 1;
  BUF_OVERLAY_UNCHANGED_MODIFIED (b) = 1;
  BUF_END_UNCHANGED (b) = 0;
  BUF_BEG_UNCHANGED (b) = 0;
  *(BUF_GPT_ADDR (b)) = *(BUF_Z_ADDR (b)) = 0; /* Put an anchor '\0'.  */
  b->text->inhibit_shrinking = false;
  b->text->redisplay = false;

  b->newline_cache = 0;
  b->width_run_cache = 0;
  b->bidi_paragraph_cache = 0;
  bset_width_table (b, Qnil);
  b->prevent_redisplay_optimizations_p = 1;

#ifdef HAVE_TREE_SITTER
  /* By default, use empty linecol, which means disable tracking.  */
  SET_BUF_TS_LINECOL_BEGV (b, TREESIT_EMPTY_LINECOL);
  SET_BUF_TS_LINECOL_POINT (b, TREESIT_EMPTY_LINECOL);
  SET_BUF_TS_LINECOL_ZV (b, TREESIT_EMPTY_LINECOL);
#endif

  /* An ordinary buffer normally doesn't need markers
     to handle BEGV and ZV.  */
  bset_pt_marker (b, Qnil);
  bset_begv_marker (b, Qnil);
  bset_zv_marker (b, Qnil);

  name = Fcopy_sequence (buffer_or_name);
  set_string_intervals (name, NULL);
  bset_name (b, name);
  bset_last_name (b, name);

  b->inhibit_buffer_hooks = !NILP (inhibit_buffer_hooks);
  bset_undo_list (b, SREF (name, 0) != ' ' ? Qnil : Qt);

  reset_buffer (b);
  reset_buffer_local_variables (b, 1);

  bset_mark (b, Fmake_marker ());
#ifdef HAVE_MPS
  BUF_MARKERS (b) = Qnil;
#else
  BUF_MARKERS (b) = NULL;
#endif
  /* Put this in the alist of all live buffers.  */
  XSETBUFFER (buffer, b);
  Vbuffer_alist = nconc2 (Vbuffer_alist, list1 (Fcons (name, buffer)));

  run_buffer_list_update_hook (b);

  return buffer;
}

static void
add_buffer_overlay (struct buffer *b, struct Lisp_Overlay *ov,
                    ptrdiff_t begin, ptrdiff_t end)
{
  eassert (! ov->buffer);
  if (! b->overlays)
    b->overlays = itree_create ();
  ov->buffer = b;
  itree_insert (b->overlays, ov->interval, begin, end);
}

/* Copy overlays of buffer FROM to buffer TO.  */

static void
copy_overlays (struct buffer *from, struct buffer *to)
{
  eassert (to && ! to->overlays);
  struct itree_node *node;

  ITREE_FOREACH (node, from->overlays, PTRDIFF_MIN, PTRDIFF_MAX, ASCENDING)
    {
      Lisp_Object ov = node->data;
      Lisp_Object copy = build_overlay (node->front_advance,
                                        node->rear_advance,
                                        Fcopy_sequence (OVERLAY_PLIST (ov)));
      add_buffer_overlay (to, XOVERLAY (copy), node->begin, node->end);
    }
}

bool
valid_per_buffer_idx (int idx)
{
  return 0 <= idx && idx < last_per_buffer_idx;
}

/* Clone per-buffer values of buffer FROM.

   Buffer TO gets the same per-buffer values as FROM, with the
   following exceptions: (1) TO's name is left untouched, (2) markers
   are copied and made to refer to TO, and (3) overlay lists are
   copied.  */

static void
clone_per_buffer_values (struct buffer *from, struct buffer *to)
{
  int offset;

  FOR_EACH_PER_BUFFER_OBJECT_AT (offset)
    {
      Lisp_Object obj;

      /* Don't touch the `name' which should be unique for every buffer.  */
      if (offset == PER_BUFFER_VAR_OFFSET (name))
	continue;

      obj = per_buffer_value (from, offset);
      if (MARKERP (obj) && XMARKER (obj)->buffer == from)
	{
	  struct Lisp_Marker *m = XMARKER (obj);

	  obj = build_marker (to, m->charpos, m->bytepos);
	  XMARKER (obj)->insertion_type = m->insertion_type;
	}

      set_per_buffer_value (to, offset, obj);
    }

  memcpy (to->local_flags, from->local_flags, sizeof to->local_flags);

  copy_overlays (from, to);

  /* Get (a copy of) the alist of Lisp-level local variables of FROM
     and install that in TO.  */
  bset_local_var_alist (to, buffer_lisp_local_variables (from, 1));
}


/* If buffer B has markers to record PT, BEGV and ZV when it is not
   current, update these markers.  */

static void
record_buffer_markers (struct buffer *b)
{
  if (! NILP (BVAR (b, pt_marker)))
    {
      Lisp_Object buffer;

      eassert (!NILP (BVAR (b, begv_marker)));
      eassert (!NILP (BVAR (b, zv_marker)));

      XSETBUFFER (buffer, b);
      set_marker_both (BVAR (b, pt_marker), buffer, b->pt, b->pt_byte);
      set_marker_both (BVAR (b, begv_marker), buffer, b->begv, b->begv_byte);
      set_marker_both (BVAR (b, zv_marker), buffer, b->zv, b->zv_byte);
    }
}


/* If buffer B has markers to record PT, BEGV and ZV when it is not
   current, fetch these values into B->begv etc.  */

static void
fetch_buffer_markers (struct buffer *b)
{
  if (! NILP (BVAR (b, pt_marker)))
    {
      Lisp_Object m;

      eassert (!NILP (BVAR (b, begv_marker)));
      eassert (!NILP (BVAR (b, zv_marker)));

      m = BVAR (b, pt_marker);
      SET_BUF_PT_BOTH (b, marker_position (m), marker_byte_position (m));

      m = BVAR (b, begv_marker);
      SET_BUF_BEGV_BOTH (b, marker_position (m), marker_byte_position (m));

      m = BVAR (b, zv_marker);
      SET_BUF_ZV_BOTH (b, marker_position (m), marker_byte_position (m));
    }
}


DEFUN ("make-indirect-buffer", Fmake_indirect_buffer, Smake_indirect_buffer,
       2, 4,
       "bMake indirect buffer (to buffer): \nBName of indirect buffer: ",
       doc: /* Create and return an indirect buffer for buffer BASE-BUFFER, named NAME.
BASE-BUFFER should be a live buffer, or the name of an existing buffer.

NAME should be a string which is not the name of an existing buffer.

Interactively, prompt for BASE-BUFFER (offering the current buffer as
the default), and for NAME (offering as default the name of a recently
used buffer).

Optional argument CLONE non-nil means preserve BASE-BUFFER's state,
such as major and minor modes, in the indirect buffer.
CLONE nil means the indirect buffer's state is reset to default values.

If optional argument INHIBIT-BUFFER-HOOKS is non-nil, the new buffer
does not run the hooks `kill-buffer-hook',
`kill-buffer-query-functions', and `buffer-list-update-hook'.

Interactively, CLONE and INHIBIT-BUFFER-HOOKS are nil.  */)
  (Lisp_Object base_buffer, Lisp_Object name, Lisp_Object clone,
   Lisp_Object inhibit_buffer_hooks)
{
  Lisp_Object buf, tem;
  struct buffer *b;

  CHECK_STRING (name);
  buf = Fget_buffer (name);
  if (!NILP (buf))
    error ("Buffer name `%s' is in use", SDATA (name));

  tem = base_buffer;
  base_buffer = Fget_buffer (base_buffer);
  if (NILP (base_buffer))
    error ("No such buffer: `%s'", SDATA (tem));
  if (!BUFFER_LIVE_P (XBUFFER (base_buffer)))
    error ("Base buffer has been killed");

  if (SCHARS (name) == 0)
    error ("Empty string for buffer name is not allowed");

  b = allocate_buffer ();

  /* No double indirection - if base buffer is indirect,
     new buffer becomes an indirect to base's base.  */
  b->base_buffer = (XBUFFER (base_buffer)->base_buffer
		    ? XBUFFER (base_buffer)->base_buffer
		    : XBUFFER (base_buffer));

  /* Use the base buffer's text object.  */
  b->text = b->base_buffer->text;
  /* We have no own text.  */
  b->indirections = -1;
  /* Notify base buffer that we share the text now.  */
  b->base_buffer->indirections++;
  /* Always -1 for an indirect buffer.  */
  b->window_count = -1;

  memset (&b->local_flags, 0, sizeof (b->local_flags));

  b->pt = b->base_buffer->pt;
  b->begv = b->base_buffer->begv;
  b->zv = b->base_buffer->zv;
  b->pt_byte = b->base_buffer->pt_byte;
  b->begv_byte = b->base_buffer->begv_byte;
  b->zv_byte = b->base_buffer->zv_byte;
  b->inhibit_buffer_hooks = !NILP (inhibit_buffer_hooks);

  b->newline_cache = 0;
  b->width_run_cache = 0;
  b->bidi_paragraph_cache = 0;
  bset_width_table (b, Qnil);

#ifdef HAVE_TREE_SITTER
  /* By default, use empty linecol, which means disable tracking.  */
  SET_BUF_TS_LINECOL_BEGV (b, TREESIT_EMPTY_LINECOL);
  SET_BUF_TS_LINECOL_POINT (b, TREESIT_EMPTY_LINECOL);
  SET_BUF_TS_LINECOL_ZV (b, TREESIT_EMPTY_LINECOL);
#endif

  name = Fcopy_sequence (name);
  set_string_intervals (name, NULL);
  bset_name (b, name);
  bset_last_name (b, name);

  /* An indirect buffer shares undo list of its base (Bug#18180).  */
  bset_undo_list (b, BVAR (b->base_buffer, undo_list));

  reset_buffer (b);
  init_buffer_rope_fields (b);
  reset_buffer_local_variables (b, 1);

  /* Put this in the alist of all live buffers.  */
  XSETBUFFER (buf, b);
  Vbuffer_alist = nconc2 (Vbuffer_alist, list1 (Fcons (name, buf)));

  bset_mark (b, Fmake_marker ());

  /* The multibyte status belongs to the base buffer.  */
  bset_enable_multibyte_characters
    (b, BVAR (b->base_buffer, enable_multibyte_characters));

  /* Make sure the base buffer has markers for its narrowing.  */
  if (NILP (BVAR (b->base_buffer, pt_marker)))
    {
      eassert (NILP (BVAR (b->base_buffer, begv_marker)));
      eassert (NILP (BVAR (b->base_buffer, zv_marker)));

      bset_pt_marker (b->base_buffer,
		      build_marker (b->base_buffer, b->base_buffer->pt,
				    b->base_buffer->pt_byte));

      bset_begv_marker (b->base_buffer,
			build_marker (b->base_buffer, b->base_buffer->begv,
				      b->base_buffer->begv_byte));

      bset_zv_marker (b->base_buffer,
		      build_marker (b->base_buffer, b->base_buffer->zv,
				    b->base_buffer->zv_byte));

      XMARKER (BVAR (b->base_buffer, zv_marker))->insertion_type = 1;
    }

  if (NILP (clone))
    {
      /* Give the indirect buffer markers for its narrowing.  */
      bset_pt_marker (b, build_marker (b, b->pt, b->pt_byte));
      bset_begv_marker (b, build_marker (b, b->begv, b->begv_byte));
      bset_zv_marker (b, build_marker (b, b->zv, b->zv_byte));
      XMARKER (BVAR (b, zv_marker))->insertion_type = 1;
    }
  else
    {
      specpdl_ref count = SPECPDL_INDEX ();

      clone_per_buffer_values (b->base_buffer, b);
      bset_filename (b, Qnil);
      bset_file_truename (b, Qnil);
      bset_display_count (b, make_fixnum (0));
      bset_backed_up (b, Qnil);
      bset_local_minor_modes (b, Qnil);
      bset_auto_save_file_name (b, Qnil);
      record_unwind_current_buffer ();
      set_buffer_internal_1 (b);
      Fset (Qbuffer_save_without_query, Qnil);
      Fset (Qbuffer_file_number, Qnil);
      if (!NILP (Flocal_variable_p (Qbuffer_stale_function, base_buffer)))
	Fkill_local_variable (Qbuffer_stale_function);
      /* Cloned buffers need extra setup, to do things such as deep
	 variable copies for list variables that might be mangled due
	 to destructive operations in the indirect buffer. */
      run_hook (Qclone_indirect_buffer_hook);
      unbind_to (count, Qnil);
    }

  run_buffer_list_update_hook (b);

  return buf;
}

static void
remove_buffer_overlay (struct buffer *b, struct Lisp_Overlay *ov)
{
  eassert (b->overlays);
  eassert (ov->buffer == b);
  itree_remove (ov->buffer->overlays, ov->interval);
  ov->buffer = NULL;
}

/* Mark OV as no longer associated with its buffer.  */

static void
drop_overlay (struct Lisp_Overlay *ov)
{
  if (! ov->buffer)
    return;

  if (!NILP (ov->plist))
    modify_overlay (ov->buffer, overlay_start (ov), overlay_end (ov));
  remove_buffer_overlay (ov->buffer, ov);
}

/* Delete all overlays of B and reset its overlay lists.  */

void
delete_all_overlays (struct buffer *b)
{
  struct itree_node *node;

  if (! b->overlays)
    return;

  /* The general rule is that the tree cannot be modified from within
     ITREE_FOREACH, but here we bend this rule a little because we know
     that the POST_ORDER iterator will not need to look at `node` again.  */
  ITREE_FOREACH (node, b->overlays, PTRDIFF_MIN, PTRDIFF_MAX, POST_ORDER)
    {
      modify_overlay (b, node->begin, node->end);
      XOVERLAY (node->data)->buffer = NULL;
      node->parent = NULL;
      node->left = NULL;
      node->right = NULL;
    }
  itree_clear (b->overlays);
}

static void
free_buffer_overlays (struct buffer *b)
{
  /* Actually this does not free any overlay, but the tree only.  --ap */
  if (b->overlays)
    {
      itree_destroy (b->overlays);
      b->overlays = NULL;
    }
}

/* Adjust the position of overlays in the current buffer according to
   MULTIBYTE.

   Assume that positions currently correspond to byte positions, if
   MULTIBYTE is true and to character positions if not.
*/

static void
set_overlays_multibyte (bool multibyte)
{
  if (! current_buffer->overlays || Z == Z_BYTE)
    return;

  struct itree_node **nodes = NULL;
  struct itree_tree *tree = current_buffer->overlays;
  const intmax_t size = itree_size (tree);

  /* We can't use `itree_node_set_region` at the same time
     as we iterate over the itree, so we need an auxiliary storage
     to keep the list of nodes.  */
  USE_SAFE_ALLOCA;
  SAFE_NALLOCA (nodes, 1, size);
  {
    struct itree_node *node, **cursor = nodes;
    ITREE_FOREACH (node, tree, PTRDIFF_MIN, PTRDIFF_MAX, ASCENDING)
      *(cursor++) = node;
  }

  for (int i = 0; i < size; ++i, ++nodes)
    {
      struct itree_node * const node = *nodes;

      if (multibyte)
        {
          ptrdiff_t begin = itree_node_begin (tree, node);
          ptrdiff_t end = itree_node_end (tree, node);

          /* This models the behavior of markers.  (The behavior of
             text-intervals differs slightly.) */
          while (begin < Z_BYTE
                 && !CHAR_HEAD_P (BYTE_AT_BYTEPOS (begin)))
            begin++;
          while (end < Z_BYTE
                 && !CHAR_HEAD_P (BYTE_AT_BYTEPOS (end)))
            end++;
          itree_node_set_region (tree, node, BYTE_TO_CHAR (begin),
                                    BYTE_TO_CHAR (end));
        }
      else
        {
          itree_node_set_region (tree, node, CHAR_TO_BYTE (node->begin),
                                    CHAR_TO_BYTE (node->end));
        }
    }
  SAFE_FREE ();
}

/* Reinitialize everything about a buffer except its name and contents
   and local variables.
   If called on an already-initialized buffer, the list of overlays
   should be deleted before calling this function, otherwise we end up
   with overlays that claim to belong to the buffer but the buffer
   claims it doesn't belong to it.  */

void
reset_buffer (register struct buffer *b)
{
  bset_filename (b, Qnil);
  bset_file_truename (b, Qnil);
  bset_directory (b, current_buffer ? BVAR (current_buffer, directory) : Qnil);
  b->modtime = make_timespec (0, UNKNOWN_MODTIME_NSECS);
  b->modtime_size = -1;
  XSETFASTINT (BVAR (b, save_length), 0);
  b->last_window_start = 1;
  /* It is more conservative to start out "changed" than "unchanged".  */
  b->clip_changed = 0;
  b->prevent_redisplay_optimizations_p = 1;
  b->long_line_optimizations_p = 0;
  bset_backed_up (b, Qnil);
  bset_local_minor_modes (b, Qnil);
  BUF_AUTOSAVE_MODIFF (b) = 0;
  b->auto_save_failure_time = 0;
  bset_auto_save_file_name (b, Qnil);
  bset_read_only (b, Qnil);
  b->overlays = NULL;
  bset_mark_active (b, Qnil);
  bset_point_before_scroll (b, Qnil);
  bset_file_format (b, Qnil);
  bset_auto_save_file_format (b, Qt);
  bset_last_selected_window (b, Qnil);
  bset_display_count (b, make_fixnum (0));
  bset_display_time (b, Qnil);
  bset_enable_multibyte_characters
    (b, BVAR (&buffer_defaults, enable_multibyte_characters));
  bset_cursor_type (b, BVAR (&buffer_defaults, cursor_type));
  bset_extra_line_spacing (b, BVAR (&buffer_defaults, extra_line_spacing));
#ifdef HAVE_TREE_SITTER
  bset_ts_parser_list (b, Qnil);
#endif

  /* Clear any carried syntax-property table.  */
  b->syntax_props_ = Qnil;
  b->owner_vm_ = Qnil;
  b->published_snap_ = Qnil;

  b->display_error_modiff = 0;
}

/* Reset buffer B's local variables info.
   Don't use this on a buffer that has already been in use;
   it does not treat permanent locals consistently.
   Instead, use Fkill_all_local_variables.

   If PERMANENT_TOO, reset permanent buffer-local variables.
   If not, preserve those.  PERMANENT_TOO = 2 means ignore
   the permanent-local property of non-builtin variables.  */

static void
reset_buffer_local_variables (struct buffer *b, int permanent_too)
{
  int offset, i;

  /* Reset the major mode to Fundamental, together with all the
     things that depend on the major mode.
     default-major-mode is handled at a higher level.
     We ignore it here.  */
  bset_major_mode (b, Qfundamental_mode);
  bset_keymap (b, Qnil);
  bset_mode_name (b, QSFundamental);

  /* If the standard case table has been altered and invalidated,
     fix up its insides first.  */
  if (! (CHAR_TABLE_P (XCHAR_TABLE (Vascii_downcase_table)->extras[0])
	 && CHAR_TABLE_P (XCHAR_TABLE (Vascii_downcase_table)->extras[1])
	 && CHAR_TABLE_P (XCHAR_TABLE (Vascii_downcase_table)->extras[2])))
    Fset_standard_case_table (Vascii_downcase_table);

  bset_downcase_table (b, Vascii_downcase_table);
  bset_upcase_table (b, XCHAR_TABLE (Vascii_downcase_table)->extras[0]);
  bset_case_canon_table (b, XCHAR_TABLE (Vascii_downcase_table)->extras[1]);
  bset_case_eqv_table (b, XCHAR_TABLE (Vascii_downcase_table)->extras[2]);
  bset_invisibility_spec (b, Qt);

  /* Reset all (or most) per-buffer variables to their defaults.  */
  if (permanent_too == 1)
    bset_local_var_alist (b, Qnil);
  else
    {
      Lisp_Object tmp, last = Qnil;
      Lisp_Object buffer;
      XSETBUFFER (buffer, b);

      for (tmp = BVAR (b, local_var_alist); CONSP (tmp); tmp = XCDR (tmp))
        {
          Lisp_Object local_var = XCAR (XCAR (tmp));
          Lisp_Object prop = Fget (local_var, Qpermanent_local);
          Lisp_Object sym = local_var;

          /* Watchers are run *before* modifying the var.  */
          if (XSYMBOL (local_var)->u.s.trapped_write == SYMBOL_TRAPPED_WRITE)
            notify_variable_watchers (local_var, Qnil,
                                      Qmakunbound, Fcurrent_buffer ());

          eassert (XSYMBOL (sym)->u.s.redirect == SYMBOL_LOCALIZED);
          /* Need not do anything if some other buffer's binding is
	     now cached.  */
          if (BASE_EQ (blv_where (SYMBOL_BLV (XSYMBOL (sym))), buffer))
	    {
	      /* Symbol is set up for this buffer's old local value:
	         swap it out!  */
	      swap_in_global_binding (XSYMBOL (sym));
	    }

          if (!NILP (prop) && !permanent_too)
            {
              /* If permanent-local, keep it.  */
              last = tmp;
              if (EQ (prop, Qpermanent_local_hook))
                {
                  /* This is a partially permanent hook variable.
                     Preserve only the elements that want to be preserved.  */
                  Lisp_Object list, newlist;
                  list = XCDR (XCAR (tmp));
                  if (!CONSP (list))
                    newlist = list;
                  else
                    for (newlist = Qnil; CONSP (list); list = XCDR (list))
                      {
                        Lisp_Object elt = XCAR (list);
                        /* Preserve element ELT if it's t, or if it is a
                           function with a `permanent-local-hook'
                           property. */
                        if (EQ (elt, Qt)
                            || (SYMBOLP (elt)
                                && !NILP (Fget (elt, Qpermanent_local_hook))))
                          newlist = Fcons (elt, newlist);
                      }
                  newlist = Fnreverse (newlist);
                  if (XSYMBOL (local_var)->u.s.trapped_write
		      == SYMBOL_TRAPPED_WRITE)
                    notify_variable_watchers (local_var, newlist,
                                              Qmakunbound, Fcurrent_buffer ());
                  XSETCDR (XCAR (tmp), newlist);
                  continue; /* Don't do variable write trapping twice.  */
                }
            }
          /* Delete this local variable.  */
          else if (NILP (last))
            bset_local_var_alist (b, XCDR (tmp));
          else
            XSETCDR (last, XCDR (tmp));
        }
    }

  for (i = 0; i < last_per_buffer_idx; ++i)
    if (permanent_too || buffer_permanent_local_flags[i] == 0)
      SET_PER_BUFFER_VALUE_P (b, i, 0);

  /* For each slot that has a default value, copy that into the slot.  */
  FOR_EACH_PER_BUFFER_OBJECT_AT (offset)
    {
      int idx = PER_BUFFER_IDX (offset);
      if ((idx > 0
	   && (permanent_too
	       || buffer_permanent_local_flags[idx] == 0)))
	set_per_buffer_value (b, offset, per_buffer_default (offset));
    }
}

/* We split this away from generate-new-buffer, because rename-buffer
   and set-visited-file-name ought to be able to use this to really
   rename the buffer properly.  */

DEFUN ("generate-new-buffer-name", Fgenerate_new_buffer_name,
       Sgenerate_new_buffer_name, 1, 2, 0,
       doc: /* Return a string that is the name of no existing buffer based on NAME.
If there is no live buffer named NAME, then return NAME.
Otherwise modify name by appending `<NUMBER>', incrementing NUMBER
\(starting at 2) until an unused name is found, and then return that name.
Optional second argument IGNORE specifies a name that is okay to use (if
it is in the sequence to be tried) even if a buffer with that name exists.

If NAME begins with a space (i.e., a buffer that is not normally
visible to users), then if buffer NAME already exists a random number
is first appended to NAME, to speed up finding a non-existent buffer.  */)
  (Lisp_Object name, Lisp_Object ignore)
{
  Lisp_Object genbase;

  CHECK_STRING (name);

  if ((!NILP (ignore) && !NILP (Fstring_equal (name, ignore)))
      || NILP (Fget_buffer (name)))
    return name;

  if (SREF (name, 0) != ' ') /* See bug#1229.  */
    genbase = name;
  else
    {
      enum { bug_57211 = true };  /* https://bugs.gnu.org/57211 */
      char number[bug_57211 ? INT_BUFSIZE_BOUND (int) + 1 : sizeof "-999999"];
      EMACS_INT r = get_random ();
      eassume (0 <= r);
      int i = r % 1000000;
      AUTO_STRING_WITH_LEN (lnumber, number, sprintf (number, "-%d", i));
      genbase = concat2 (name, lnumber);
      if (NILP (Fget_buffer (genbase)))
	return genbase;
    }

  for (ptrdiff_t count = 2; ; count++)
    {
      char number[INT_BUFSIZE_BOUND (ptrdiff_t) + sizeof "<>"];
      AUTO_STRING_WITH_LEN (lnumber, number,
			    sprintf (number, "<%"pD"d>", count));
      Lisp_Object gentemp = concat2 (genbase, lnumber);
      if (!NILP (Fstring_equal (gentemp, ignore))
	  || NILP (Fget_buffer (gentemp)))
	return gentemp;
    }
}


DEFUN ("buffer-name", Fbuffer_name, Sbuffer_name, 0, 1, 0,
       doc: /* Return the name of BUFFER, as a string.
BUFFER defaults to the current buffer.
Return nil if BUFFER has been killed.  */)
  (register Lisp_Object buffer)
{
  return BVAR (decode_buffer (buffer), name);
}

DEFUN ("buffer-last-name", Fbuffer_last_name, Sbuffer_last_name, 0, 1, 0,
       doc: /* Return last name of BUFFER, as a string.
BUFFER defaults to the current buffer.

This is the name BUFFER had before the last time it was renamed or
immediately before it was killed.  */)
  (Lisp_Object buffer)
{
  return BVAR (decode_buffer (buffer), last_name);
}

DEFUN ("buffer-file-name", Fbuffer_file_name, Sbuffer_file_name, 0, 1, 0,
       doc: /* Return absolute name of file BUFFER is visiting, or nil if none.
No argument or nil as argument means use the current buffer.  */)
  (register Lisp_Object buffer)
{
  return BVAR (decode_buffer (buffer), filename);
}

DEFUN ("buffer-base-buffer", Fbuffer_base_buffer, Sbuffer_base_buffer,
       0, 1, 0,
       doc: /* Return the base buffer of indirect buffer BUFFER.
If BUFFER is not indirect, return nil.
BUFFER defaults to the current buffer.  */)
  (register Lisp_Object buffer)
{
  struct buffer *base = decode_buffer (buffer)->base_buffer;
  return base ? (XSETBUFFER (buffer, base), buffer) : Qnil;
}

DEFUN ("buffer-local-value", Fbuffer_local_value,
       Sbuffer_local_value, 2, 2, 0,
       doc: /* Return the value of VARIABLE in BUFFER.
If VARIABLE does not have a buffer-local binding in BUFFER, the value
is the default binding of the variable.  */)
  (register Lisp_Object variable, register Lisp_Object buffer)
{
  register Lisp_Object result = buffer_local_value (variable, buffer);

  if (BASE_EQ (result, Qunbound))
    xsignal1 (Qvoid_variable, variable);

  return result;
}


/* Like Fbuffer_local_value, but return Qunbound if the variable is
   locally unbound.  */

Lisp_Object
buffer_local_value (Lisp_Object variable, Lisp_Object buffer)
{
  register struct buffer *buf;
  register Lisp_Object result;
  struct Lisp_Symbol *sym;

  CHECK_SYMBOL (variable);
  CHECK_BUFFER (buffer);
  buf = XBUFFER (buffer);
  sym = XSYMBOL (variable);

 start:
  switch (sym->u.s.redirect)
    {
    case SYMBOL_VARALIAS: sym = SYMBOL_ALIAS (sym); goto start;
    case SYMBOL_PLAINVAL: result = SYMBOL_VAL (sym); break;
    case SYMBOL_LOCALIZED:
      { /* Look in local_var_alist.  */
	struct Lisp_Buffer_Local_Value *blv = SYMBOL_BLV (sym);
	XSETSYMBOL (variable, sym); /* Update in case of aliasing.  */
	result = assq_no_quit (variable, BVAR (buf, local_var_alist));
	if (!NILP (result))
	  {
	    if (blv->fwd)
	      { /* What binding is loaded right now?  */
		Lisp_Object current_alist_element = blv_valcell (blv);

		/* The value of the currently loaded binding is not
		   stored in it, but rather in the realvalue slot.
		   Store that value into the binding it belongs to
		   in case that is the one we are about to use.  */

		XSETCDR (current_alist_element,
			 do_symval_forwarding (blv->fwd));
	      }
	    /* Now get the (perhaps updated) value out of the binding.  */
	    result = XCDR (result);
	  }
	else
	  result = Fdefault_value (variable);
	break;
      }
    case SYMBOL_FORWARDED:
      {
	lispfwd fwd = SYMBOL_FWD (sym);
	if (BUFFER_OBJFWDP (fwd))
	  result = per_buffer_value (buf, XBUFFER_OFFSET (fwd));
	else
	  result = Fdefault_value (variable);
	break;
      }
    default: emacs_abort ();
    }

  return result;
}

/* Return an alist of the Lisp-level buffer-local bindings of
   buffer BUF.  That is, don't include the variables maintained
   in special slots in the buffer object.
   If not CLONE, replace elements of the form (VAR . unbound)
   by VAR.  */

static Lisp_Object
buffer_lisp_local_variables (struct buffer *buf, bool clone)
{
  Lisp_Object result = Qnil;
  Lisp_Object tail;
  for (tail = BVAR (buf, local_var_alist); CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object val, elt;

      elt = XCAR (tail);

      /* Reference each variable in the alist in buf.
	 If inquiring about the current buffer, this gets the current values,
	 so store them into the alist so the alist is up to date.
	 If inquiring about some other buffer, this swaps out any values
	 for that buffer, making the alist up to date automatically.  */
      val = find_symbol_value (XCAR (elt));
      /* Use the current buffer value only if buf is the current buffer.  */
      if (buf != current_buffer)
	val = XCDR (elt);

      result = Fcons (!clone && BASE_EQ (val, Qunbound)
		      ? XCAR (elt)
		      : Fcons (XCAR (elt), val),
		      result);
    }

  return result;
}


/* If the variable at position index OFFSET in buffer BUF has a
   buffer-local value, return (name . value).  If SYM is non-nil,
   it replaces name.  */

static Lisp_Object
buffer_local_variables_1 (struct buffer *buf, int offset, Lisp_Object sym)
{
  int idx = PER_BUFFER_IDX (offset);
  if ((idx == -1 || PER_BUFFER_VALUE_P (buf, idx))
      && SYMBOLP (PER_BUFFER_SYMBOL (offset)))
    {
      sym = NILP (sym) ? PER_BUFFER_SYMBOL (offset) : sym;
      Lisp_Object val = per_buffer_value (buf, offset);
      return BASE_EQ (val, Qunbound) ? sym : Fcons (sym, val);
    }
  return Qnil;
}

DEFUN ("buffer-local-variables", Fbuffer_local_variables,
       Sbuffer_local_variables, 0, 1, 0,
       doc: /* Return an alist of variables that are buffer-local in BUFFER.
Most elements look like (SYMBOL . VALUE), describing one variable.
For a symbol that is locally unbound, just the symbol appears in the value.
Note that storing new VALUEs in these elements doesn't change the variables.
No argument or nil as argument means use current buffer as BUFFER.  */)
  (Lisp_Object buffer)
{
  struct buffer *buf = decode_buffer (buffer);
  Lisp_Object result = buffer_lisp_local_variables (buf, 0);
  Lisp_Object tem;

  /* Add on all the variables stored in special slots.  */
  {
    int offset;

    FOR_EACH_PER_BUFFER_OBJECT_AT (offset)
      {
        tem = buffer_local_variables_1 (buf, offset, Qnil);
        if (!NILP (tem))
          result = Fcons (tem, result);
      }
  }

  tem = buffer_local_variables_1 (buf, PER_BUFFER_VAR_OFFSET (undo_list),
				  Qbuffer_undo_list);
  if (!NILP (tem))
    result = Fcons (tem, result);

  return result;
}

DEFUN ("buffer-modified-p", Fbuffer_modified_p, Sbuffer_modified_p,
       0, 1, 0,
       doc: /* Return non-nil if BUFFER was modified since its file was last read or saved.
No argument or nil as argument means use current buffer as BUFFER.

If BUFFER was autosaved since it was last modified, this function
returns the symbol `autosaved'.  */)
  (Lisp_Object buffer)
{
  struct buffer *buf = decode_buffer (buffer);
  if (BUF_SAVE_MODIFF (buf) < BUF_MODIFF (buf))
    {
      if (BUF_AUTOSAVE_MODIFF (buf) == BUF_MODIFF (buf))
	return Qautosaved;
      else
	return Qt;
    }
  else
    return Qnil;
}

DEFUN ("force-mode-line-update", Fforce_mode_line_update,
       Sforce_mode_line_update, 0, 1, 0,
       doc: /* Force redisplay of the current buffer's mode line and header line.
With optional non-nil ALL, force redisplay of all mode lines, tab lines and
header lines.  This function also forces recomputation of the
menu bar menus and the frame title.  */)
     (Lisp_Object all)
{
  if (!NILP (all))
    {
      update_mode_lines = 10;
      /* FIXME: This can't be right.  */
      current_buffer->prevent_redisplay_optimizations_p = true;
    }
  else if (buffer_window_count (current_buffer))
    {
      bset_update_mode_line (current_buffer);
      current_buffer->prevent_redisplay_optimizations_p = true;
    }
  return all;
}

DEFUN ("set-buffer-modified-p", Fset_buffer_modified_p, Sset_buffer_modified_p,
       1, 1, 0,
       doc: /* Mark current buffer as modified or unmodified according to FLAG.
A non-nil FLAG means mark the buffer modified.
In addition, this function unconditionally forces redisplay of the
mode lines of the windows that display the current buffer, and also
locks or unlocks the file visited by the buffer, depending on whether
the function's argument is non-nil, but only if both `buffer-file-name'
and `buffer-file-truename' are non-nil.  */)
  (Lisp_Object flag)
{
  Frestore_buffer_modified_p (flag);

  /* Set update_mode_lines only if buffer is displayed in some window.
     Packages like jit-lock or lazy-lock preserve a buffer's modified
     state by recording/restoring the state around blocks of code.
     Setting update_mode_lines makes redisplay consider all windows
     (on all frames).  Stealth fontification of buffers not displayed
     would incur additional redisplay costs if we'd set
     update_modes_lines unconditionally.

     Ideally, I think there should be another mechanism for fontifying
     buffers without "modifying" buffers, or redisplay should be
     smarter about updating the `*' in mode lines.  --gerd  */
  return Fforce_mode_line_update (Qnil);
}

DEFUN ("restore-buffer-modified-p", Frestore_buffer_modified_p,
       Srestore_buffer_modified_p, 1, 1, 0,
       doc: /* Like `set-buffer-modified-p', but doesn't redisplay buffer's mode line.
A nil FLAG means to mark the buffer as unmodified.  A non-nil FLAG
means mark the buffer as modified.  A special value of `autosaved'
will mark the buffer as modified and also as autosaved since it was
last modified.

This function also locks or unlocks the file visited by the buffer,
if both `buffer-file-truename' and `buffer-file-name' are non-nil.

It is not ensured that mode lines will be updated to show the modified
state of the current buffer.  Use with care.  */)
  (Lisp_Object flag)
{

  /* If buffer becoming modified, lock the file.
     If buffer becoming unmodified, unlock the file.  */

  struct buffer *b = current_buffer->base_buffer
    ? current_buffer->base_buffer
    : current_buffer;

  if (!inhibit_modification_hooks)
    {
      Lisp_Object fn = BVAR (b, file_truename);
      /* Test buffer-file-name so that binding it to nil is effective.  */
      if (!NILP (fn) && ! NILP (BVAR (b, filename)))
        {
          bool already = SAVE_MODIFF < MODIFF;
          if (!already && !NILP (flag))
	    Flock_file (fn);
          else if (already && NILP (flag))
	    Funlock_file (fn);
        }
    }

  /* Here we have a problem.  SAVE_MODIFF is used here to encode
     buffer-modified-p (as SAVE_MODIFF<MODIFF) as well as
     recent-auto-save-p (as SAVE_MODIFF<auto_save_modified).  So if we
     modify SAVE_MODIFF to affect one, we may affect the other
     as well.
     E.g. if FLAG is nil we need to set SAVE_MODIFF to MODIFF, but
     if SAVE_MODIFF<auto_save_modified that means we risk changing
     recent-auto-save-p from t to nil.
     Vice versa, if FLAG is non-nil and SAVE_MODIFF>=auto_save_modified
     we risk changing recent-auto-save-p from nil to t.  */
  if (NILP (flag))
    /* This unavoidably sets recent-auto-save-p to nil.  */
    SAVE_MODIFF = MODIFF;
  else
    {
      /* If SAVE_MODIFF == auto_save_modified == MODIFF, we can either
	 decrease SAVE_MODIFF and auto_save_modified or increase
	 MODIFF.  */
      if (SAVE_MODIFF >= MODIFF)
	SAVE_MODIFF = modiff_incr (&MODIFF, 1);
      if (EQ (flag, Qautosaved))
	BUF_AUTOSAVE_MODIFF (b) = MODIFF;
    }
  return flag;
}

DEFUN ("buffer-modified-tick", Fbuffer_modified_tick, Sbuffer_modified_tick,
       0, 1, 0,
       doc: /* Return BUFFER's tick counter, incremented for each change in text.
Each buffer has a tick counter which is incremented each time the
text in that buffer is changed.  No argument or nil as argument means
use current buffer as BUFFER.  */)
  (Lisp_Object buffer)
{
  return modiff_to_integer (BUF_MODIFF (decode_buffer (buffer)));
}

DEFUN ("internal--set-buffer-modified-tick",
       Finternal__set_buffer_modified_tick, Sinternal__set_buffer_modified_tick,
       1, 2, 0,
       doc: /* Set BUFFER's tick counter to TICK.
No argument or nil as argument means use current buffer as BUFFER.  */)
  (Lisp_Object tick, Lisp_Object buffer)
{
  CHECK_FIXNUM (tick);
  BUF_MODIFF (decode_buffer (buffer)) = XFIXNUM (tick);
  return Qnil;
}

DEFUN ("buffer-chars-modified-tick", Fbuffer_chars_modified_tick,
       Sbuffer_chars_modified_tick, 0, 1, 0,
       doc: /* Return BUFFER's character-change tick counter.
Each buffer has a character-change tick counter, which is set to the
value of the buffer's tick counter (see `buffer-modified-tick'), each
time text in that buffer is inserted or deleted.  By comparing the
values returned by two individual calls of `buffer-chars-modified-tick',
you can tell whether a character change occurred in that buffer in
between these calls.  No argument or nil as argument means use current
buffer as BUFFER.  */)
  (Lisp_Object buffer)
{
  return modiff_to_integer (BUF_CHARS_MODIFF (decode_buffer (buffer)));
}

/* Worker-VM v2.0: persistent chunked text.
   The buffer keeps its gap buffer as the editing representation, but
   snapshots do not copy it.  Instead a rope -- an immutable AVL tree of
   immutable Lisp strings -- is maintained alongside the gap buffer.
   A snapshot stores the current rope root, so taking a snapshot is O(1)
   once the rope exists.  Every edit replaces the affected path with a
   fresh root; old roots, and the strings they hold, stay valid and are
   reclaimed by GC when no snapshot refers to them.

   The rope is built lazily on the first snapshot.  From then on
   signal_before_change/signal_after_change update it in place.  A
   change that bypasses those hooks (or arrives in a shape we cannot
   verify) clears the rope; the next snapshot rebuilds it from the gap
   buffer, so a missed hook costs time, never correctness.  */

#define ROPE_NODE_SIZE 6

/* Nominal leaf size, in characters.  Seam coalescing may make a leaf up
   to twice this size (see rope_leaves_mergeable_p).  */
enum { ROPE_LEAF_CHARS_DEFAULT = 1024 };

/* Section 100: nominal leaf size, runtime-tunable via
   `buffer-snapshot-rope--leaf-chars' (default 1024;
   non-positive or non-fixnum values fall back to it).  */
static ptrdiff_t
rope_leaf_chars (void)
{
  Lisp_Object v = Vbuffer_snapshot_rope_leaf_chars;
  return (FIXNUMP (v) && XFIXNUM (v) > 0)
    ? XFIXNUM (v) : ROPE_LEAF_CHARS_DEFAULT;
}

enum
{
  ROPE_LEFT,
  ROPE_RIGHT,
  ROPE_CHARS,
  ROPE_BYTES,
  ROPE_LINES,
  ROPE_HEIGHT,
};

/* Leaves are strings (or nil for the empty rope); nodes are vectors of
   ROPE_NODE_SIZE elements.  Nodes are never mutated after creation.  */
static ptrdiff_t rope_leaf_count (Lisp_Object);
static Lisp_Object rope_compact (Lisp_Object, bool);

static bool
rope_node_p (Lisp_Object x)
{
  return VECTORP (x) && ASIZE (x) == ROPE_NODE_SIZE;
}

static ptrdiff_t
rope_chars (Lisp_Object x)
{
  if (NILP (x))
    return 0;
  if (STRINGP (x))
    return SCHARS (x);
  eassert (rope_node_p (x));
  return XFIXNUM (AREF (x, ROPE_CHARS));
}

static ptrdiff_t
rope_bytes (Lisp_Object x)
{
  if (NILP (x))
    return 0;
  if (STRINGP (x))
    return SBYTES (x);
  eassert (rope_node_p (x));
  return XFIXNUM (AREF (x, ROPE_BYTES));
}

static ptrdiff_t
rope_lines (Lisp_Object x)
{
  if (NILP (x))
    return 0;
  if (STRINGP (x))
    {
      ptrdiff_t n = 0;
      const unsigned char *p = SDATA (x);
      for (ptrdiff_t i = 0; i < SBYTES (x); ++i)
	if (p[i] == '\n')
	  ++n;
      return n;
    }
  eassert (rope_node_p (x));
  return XFIXNUM (AREF (x, ROPE_LINES));
}

static int
rope_height (Lisp_Object x)
{
  if (NILP (x))
    return 0;
  if (STRINGP (x))
    return 1;
  eassert (rope_node_p (x));
  return XFIXNUM (AREF (x, ROPE_HEIGHT));
}

/* Build an immutable node.  Nil is the empty rope.  */
static Lisp_Object
rope_node (Lisp_Object left, Lisp_Object right)
{
  if (NILP (left))
    return right;
  if (NILP (right))
    return left;
  Lisp_Object v = make_uninit_vector (ROPE_NODE_SIZE);
  ASET (v, ROPE_LEFT, left);
  ASET (v, ROPE_RIGHT, right);
  ASET (v, ROPE_CHARS,
	make_fixnum (rope_chars (left) + rope_chars (right)));
  ASET (v, ROPE_BYTES,
	make_fixnum (rope_bytes (left) + rope_bytes (right)));
  ASET (v, ROPE_LINES,
	make_fixnum (rope_lines (left) + rope_lines (right)));
  ASET (v, ROPE_HEIGHT,
	make_fixnum (max (rope_height (left), rope_height (right)) + 1));
  return v;
}

/* Restore the AVL invariant after a join.  LEFT and RIGHT differ in
   height by at most 2.  */
static Lisp_Object
rope_balance (Lisp_Object left, Lisp_Object right)
{
  int lh = rope_height (left);
  int rh = rope_height (right);

  if (lh > rh + 1)
    {
      eassert (rope_node_p (left));
      Lisp_Object ll = AREF (left, ROPE_LEFT);
      Lisp_Object lr = AREF (left, ROPE_RIGHT);
      if (rope_height (ll) >= rope_height (lr))
	return rope_node (ll, rope_node (lr, right));
      eassert (rope_node_p (lr));
      return rope_node (rope_node (ll, AREF (lr, ROPE_LEFT)),
			rope_node (AREF (lr, ROPE_RIGHT), right));
    }
  if (rh > lh + 1)
    {
      eassert (rope_node_p (right));
      Lisp_Object rl = AREF (right, ROPE_LEFT);
      Lisp_Object rr = AREF (right, ROPE_RIGHT);
      if (rope_height (rr) >= rope_height (rl))
	return rope_node (rope_node (left, rl), rr);
      eassert (rope_node_p (rl));
      return rope_node (rope_node (left, AREF (rl, ROPE_LEFT)),
			rope_node (AREF (rl, ROPE_RIGHT), rr));
    }
  return rope_node (left, right);
}

/* Balanced concatenation, without coalescing the seam leaves.  */
static Lisp_Object
rope_join_raw (Lisp_Object a, Lisp_Object b)
{
  if (NILP (a))
    return b;
  if (NILP (b))
    return a;
  int ha = rope_height (a);
  int hb = rope_height (b);
  if (ha > hb + 1)
    {
      eassert (rope_node_p (a));
      return rope_balance (AREF (a, ROPE_LEFT),
			   rope_join_raw (AREF (a, ROPE_RIGHT), b));
    }
  if (hb > ha + 1)
    {
      eassert (rope_node_p (b));
      return rope_balance (rope_join_raw (a, AREF (b, ROPE_LEFT)),
			   AREF (b, ROPE_RIGHT));
    }
  return rope_node (a, b);
}

/* The extreme leaves of ROOT, which may be nil for an empty rope.  */
static Lisp_Object
rope_leftmost_leaf (Lisp_Object root)
{
  while (rope_node_p (root))
    root = AREF (root, ROPE_LEFT);
  return root;
}

static Lisp_Object
rope_rightmost_leaf (Lisp_Object root)
{
  while (rope_node_p (root))
    root = AREF (root, ROPE_RIGHT);
  return root;
}

/* Return true when the two leaves on a join seam should be replaced by
   one leaf.  The left side of the test keeps bulk construction cheap:
   a fresh rope is built from full leaves and only its last, partial
   leaf is merged.  The size cap lets an edited leaf absorb its
   neighbours up to twice the nominal size, which is what keeps the
   leaf count from growing by one per edit.  */
static bool
rope_leaves_mergeable_p (Lisp_Object a, Lisp_Object b)
{
  if (!STRINGP (a) || !STRINGP (b)
      || STRING_MULTIBYTE (a) != STRING_MULTIBYTE (b))
    return false;
  ptrdiff_t ac = SCHARS (a), bc = SCHARS (b);
  ptrdiff_t lc = rope_leaf_chars ();
  return (ac < lc || bc < lc)
    && ac + bc <= 2 * lc;
}

static Lisp_Object
rope_merge_leaves (Lisp_Object a, Lisp_Object b)
{
  ptrdiff_t ac = SCHARS (a), bc = SCHARS (b);
  ptrdiff_t ab = SBYTES (a), bb = SBYTES (b);
  Lisp_Object s = (STRING_MULTIBYTE (a)
		   ? make_uninit_multibyte_string (ac + bc, ab + bb)
		   : make_uninit_string (ab + bb));
  memcpy (SDATA (s), SDATA (a), ab);
  memcpy (SDATA (s) + ab, SDATA (b), bb);
  return s;
}

/* Remove the extreme leaf of ROOT, keeping the AVL invariant.  */
static Lisp_Object
rope_drop_rightmost (Lisp_Object root)
{
  if (STRINGP (root))
    return Qnil;
  eassert (rope_node_p (root));
  Lisp_Object left = AREF (root, ROPE_LEFT);
  Lisp_Object right = AREF (root, ROPE_RIGHT);
  if (STRINGP (right))
    return left;
  return rope_balance (left, rope_drop_rightmost (right));
}

static Lisp_Object
rope_drop_leftmost (Lisp_Object root)
{
  if (STRINGP (root))
    return Qnil;
  eassert (rope_node_p (root));
  Lisp_Object left = AREF (root, ROPE_LEFT);
  Lisp_Object right = AREF (root, ROPE_RIGHT);
  if (STRINGP (left))
    return right;
  return rope_balance (rope_drop_leftmost (left), right);
}

/* Balanced concatenation that also merges the two leaves on the seam
   when the result stays within two nominal leaves.  Each merge removes
   a leaf, so the recursion terminates; in practice it stops after one
   or two steps, which is what prevents an edit from adding a leaf.
   Recursive joins use rope_join_raw so a merge never triggers an
   unbounded cascade.  */
static Lisp_Object
rope_join (Lisp_Object a, Lisp_Object b)
{
  if (NILP (a))
    return b;
  if (NILP (b))
    return a;

  Lisp_Object la = rope_rightmost_leaf (a);
  Lisp_Object lb = rope_leftmost_leaf (b);
  if (rope_leaves_mergeable_p (la, lb))
    {
      Lisp_Object merged = rope_merge_leaves (la, lb);
      Lisp_Object rest = rope_join_raw (rope_drop_rightmost (a), merged);
      return rope_join_raw (rest, rope_drop_leftmost (b));
    }
  return rope_join_raw (a, b);
}

/* Split a string into an immutable prefix and suffix at character K.  */
static void
rope_split_string (Lisp_Object s, ptrdiff_t k, Lisp_Object *left,
		   Lisp_Object *right)
{
  ptrdiff_t chars = SCHARS (s);
  ptrdiff_t bytes = SBYTES (s);
  if (k <= 0)
    {
      *left = Qnil;
      *right = s;
      return;
    }
  if (k >= chars)
    {
      *left = s;
      *right = Qnil;
      return;
    }

  bool mb = STRING_MULTIBYTE (s);
  ptrdiff_t kbyte = mb ? string_char_to_byte (s, k) : k;

  Lisp_Object a = (mb ? make_uninit_multibyte_string (k, kbyte)
		   : make_uninit_string (kbyte));
  memcpy (SDATA (a), SDATA (s), kbyte);

  ptrdiff_t rchars = chars - k;
  ptrdiff_t rbytes = bytes - kbyte;
  Lisp_Object b = (mb ? make_uninit_multibyte_string (rchars, rbytes)
		   : make_uninit_string (rbytes));
  memcpy (SDATA (b), SDATA (s) + kbyte, rbytes);

  *left = a;
  *right = b;
}

/* Split ROOT at character offset K (0 <= K <= length).  */
static void
rope_split (Lisp_Object root, ptrdiff_t k, Lisp_Object *left,
	    Lisp_Object *right)
{
  ptrdiff_t n = rope_chars (root);
  if (k <= 0)
    {
      *left = Qnil;
      *right = root;
      return;
    }
  if (k >= n)
    {
      *left = root;
      *right = Qnil;
      return;
  }

  if (STRINGP (root))
    {
      rope_split_string (root, k, left, right);
      return;
    }

  eassert (rope_node_p (root));
  Lisp_Object l = AREF (root, ROPE_LEFT);
  Lisp_Object r = AREF (root, ROPE_RIGHT);
  ptrdiff_t nl = rope_chars (l);
  if (k < nl)
    {
      Lisp_Object ll, lr;
      rope_split (l, k, &ll, &lr);
      *left = ll;
      *right = rope_join (lr, r);
    }
  else if (k == nl)
    {
      *left = l;
      *right = r;
    }
  else
    {
      Lisp_Object rl, rr;
      rope_split (r, k - nl, &rl, &rr);
      *left = rope_join (l, rl);
      *right = rr;
    }
}

/* Copy the bytes [BP,BE) of B's materialized text window to DST.
   Section 556: the window is a bounded slice of the rope; BP..BE must
   lie inside it.  */
static void
rope_copy_buffer_bytes (struct buffer *b, ptrdiff_t bp, ptrdiff_t be,
			unsigned char *dst)
{
  struct buffer_text *t = b->text;
  eassert (BUF_WIN_START_BYTE (b) <= bp && bp <= be
	   && be <= BUF_WIN_END_BYTE (b));
  while (bp < be)
    {
      if (bp < t->gpt_byte)
	{
	  ptrdiff_t n = min (be, t->gpt_byte) - bp;
	  memcpy (dst, t->beg + (bp - t->win_start_byte), n);
	  dst += n;
	  bp += n;
	}
      else
	{
	  ptrdiff_t n = be - bp;
	  memcpy (dst, t->beg + (bp - t->win_start_byte) + t->gap_size, n);
	  dst += n;
	  bp += n;
	}
    }
}

/* The leaf count is checked every this many incremental edits.  The
   check itself walks the tree, so it must not run on every keystroke;
   coalescing keeps the tree compact in between.  */
static ptrdiff_t
rope_leaf_check_interval (struct buffer *b)
{
  ptrdiff_t chars = BUF_Z (b) - BUF_BEG (b);
  return max (1024, chars / rope_leaf_chars ());
}

/* Leaves a maintained rope may have before it is considered
   fragmented.  Coalescing makes a leaf up to twice the nominal size,
   so a healthy tree has at least `chars / (2 * leaf-chars)'
   leaves; allow twice the nominal count plus a fixed slack for small
   buffers.  */
static ptrdiff_t
rope_leaf_limit (struct buffer *b)
{
  if (FIXNUMP (Vbuffer_snapshot_rope_leaf_limit))
    return XFIXNUM (Vbuffer_snapshot_rope_leaf_limit);
  ptrdiff_t chars = BUF_Z (b) - BUF_BEG (b);
  return max (16, 2 * (chars / rope_leaf_chars () + 1));
}

/* Section 550: build a rope from NBYTES staged bytes of converted
   buffer text (valid internal multibyte form when MB) without reading
   the text window; each leaf holds at most rope_leaf_chars ()
   characters.  */
static Lisp_Object
rope_from_bytes (const unsigned char *bytes, ptrdiff_t nbytes, bool mb)
{
  Lisp_Object root = Qnil;
  ptrdiff_t leaf_chars = rope_leaf_chars ();
  ptrdiff_t p = 0;

  while (p < nbytes)
    {
      ptrdiff_t start = p;
      Lisp_Object leaf;

      if (mb)
	{
	  ptrdiff_t nchars = 0;

	  while (p < nbytes && nchars < leaf_chars)
	    {
	      int len = multibyte_length (bytes + p, bytes + nbytes,
					  true, true);
	      eassert (len > 0);
	      p += len;
	      nchars++;
	    }
	  leaf = make_uninit_multibyte_string (nchars, p - start);
	  memcpy (SDATA (leaf), bytes + start, p - start);
	}
      else
	{
	  ptrdiff_t n = min (leaf_chars, nbytes - p);

	  leaf = make_uninit_string (n);
	  memcpy (SDATA (leaf), bytes + p, n);
	  p += n;
	}

      if (p < nbytes)
	root = rope_join_raw (root, leaf);
      else
	root = rope_join (root, leaf);
    }
  return root;
}

/* Section 556: rebuild a rope from the materialized window.  With a
   bounded window this is only possible when the window covers the whole
   text (small buffers); a stale mirror on a larger buffer is an
   invariant violation, since the rope is the sole text authority.  */
static Lisp_Object
rope_from_buffer_bytes (struct buffer *b)
{
  ptrdiff_t nbytes = BUF_Z_BYTE (b) - BUF_BEG_BYTE (b);
  if (BUF_WIN_START_BYTE (b) != BUF_BEG_BYTE (b)
      || BUF_WIN_END_BYTE (b) != BUF_Z_BYTE (b))
    emacs_abort ();
  bool mb = !NILP (BVAR (b, enable_multibyte_characters));
  unsigned char *bytes = xmalloc (nbytes > 0 ? nbytes : 1);

#ifdef ENABLE_CHECKING
  /* Section 435: the mirror builder is the one gap reader M2 keeps.  */
  crdt_gap_trap_exempt++;
#endif
  if (nbytes > 0)
    rope_copy_buffer_bytes (b, BUF_BEG_BYTE (b), BUF_Z_BYTE (b), bytes);
#ifdef ENABLE_CHECKING
  crdt_gap_trap_exempt--;
#endif
  Lisp_Object root = rope_from_bytes (bytes, nbytes, mb);
  xfree (bytes);
  return root;
}

/* Section 556: align a byte offset in ROOT to a character boundary
   (moving START backward, END forward).  Unibyte text has a boundary at
   every byte.  */
static ptrdiff_t
rope_align_start (Lisp_Object root, ptrdiff_t off, bool mb)
{
  if (mb)
    while (off > 0 && !CHAR_HEAD_P (rope_byte_at (root, off)))
      off--;
  return off;
}

static ptrdiff_t
rope_align_end (Lisp_Object root, ptrdiff_t off, ptrdiff_t total, bool mb)
{
  if (mb)
    while (off < total && !CHAR_HEAD_P (rope_byte_at (root, off)))
      off++;
  return off;
}

/* Section 556: materialize the bounded text window of B around its
   current gap position (BUF_GPT_BYTE) from the authoritative rope.  The
   window holds at most BUF_WIN_MAX_BYTES (plus char-boundary rounding)
   text bytes and keeps BUF_WIN_GAP_TARGET gap bytes free.  The callers
   have already updated BUF_GPT/GPT_BYTE and the text counters and have
   installed the rope root to materialize.  */
void
buffer_window_refill (struct buffer *b)
{
  struct buffer_text *t = b->text;
  Lisp_Object root = t->rope;
  ptrdiff_t total = BUF_Z_BYTE (b) - BUF_BEG_BYTE (b);
  ptrdiff_t gpt_off = BUF_GPT_BYTE (b) - BUF_BEG_BYTE (b);
  bool mb = !NILP (BVAR (b, enable_multibyte_characters));

  eassert (0 <= total);
  eassert (rope_bytes (root) == total);
  eassert (0 <= gpt_off && gpt_off <= total);

  ptrdiff_t win_len = min (total, (ptrdiff_t) BUF_WIN_MAX_BYTES);
  ptrdiff_t start_off, end_off;
  if (total <= BUF_WIN_MAX_BYTES)
    start_off = 0, end_off = total;
  else
    {
      start_off = max (0, gpt_off - win_len / 2);
      if (start_off + win_len > total)
	start_off = total - win_len;
      end_off = start_off + win_len;
      /* Keep the gap position inside the window even at the ends.  */
      if (gpt_off < start_off)
	start_off = gpt_off, end_off = min (total, gpt_off + win_len);
      else if (gpt_off > end_off)
	end_off = gpt_off, start_off = max (0, gpt_off - win_len);
    }
  start_off = rope_align_start (root, start_off, mb);
  end_off = rope_align_end (root, end_off, total, mb);

  ptrdiff_t win_start = BEG_BYTE + start_off;
  ptrdiff_t win_end = BEG_BYTE + end_off;
  ptrdiff_t win_bytes = win_end - win_start;
  ptrdiff_t new_gap = BUF_WIN_GAP_TARGET;
  ptrdiff_t new_alloc = win_bytes + new_gap + 1;
  ptrdiff_t old_alloc = (t->win_end_byte - t->win_start_byte)
    + t->gap_size + 1;

  eassert (win_start <= BUF_GPT_BYTE (b) && BUF_GPT_BYTE (b) <= win_end);
  if (new_alloc != old_alloc || t->beg == NULL
      || pdumper_object_p (t->beg))
    enlarge_buffer_text (b, new_alloc - old_alloc);

  t->win_start_byte = win_start;
  t->win_end_byte = win_end;
  t->gap_size = new_gap;

  ptrdiff_t gpt_byte = BUF_GPT_BYTE (b);
  unsigned char *beg = t->beg;
  ptrdiff_t prefix = gpt_byte - win_start;
  ptrdiff_t suffix = win_end - gpt_byte;
  if (prefix > 0)
    buffer_rope_copy_byte_range (root, win_start - BEG_BYTE,
				 gpt_byte - BEG_BYTE, beg);
  if (suffix > 0)
    buffer_rope_copy_byte_range (root, gpt_byte - BEG_BYTE,
				 win_end - BEG_BYTE,
				 beg + prefix + new_gap);
  memset (beg + prefix, 0, new_gap);
  beg[win_bytes + new_gap] = 0;
}

/* Section 556: on-demand refill for a legacy byte address that falls
   outside the current window.  The gap is moved to the character
   containing (or starting at) BYTEPOS and the window is refilled around
   it.  No remaining C reader uses this path; it preserves the address
   macro for any legacy caller.  */
void
buffer_window_ensure_byte (struct buffer *b, ptrdiff_t bytepos)
{
  if (BUF_WIN_START_BYTE (b) <= bytepos
      && bytepos <= BUF_WIN_END_BYTE (b))
    return;

  if (bytepos < BUF_BEG_BYTE (b))
    bytepos = BUF_BEG_BYTE (b);
  if (bytepos > BUF_Z_BYTE (b))
    bytepos = BUF_Z_BYTE (b);

  Lisp_Object root = buffer_rope_sync (b);
  ptrdiff_t total = BUF_Z_BYTE (b) - BUF_BEG_BYTE (b);
  ptrdiff_t off = bytepos - BUF_BEG_BYTE (b);
  bool mb = !NILP (BVAR (b, enable_multibyte_characters));
  if (off >= total)
    {
      BUF_GPT_BYTE (b) = BUF_Z_BYTE (b);
      BUF_GPT (b) = BUF_Z (b);
    }
  else
    {
      off = rope_align_start (root, off, mb);
      BUF_GPT_BYTE (b) = BUF_BEG_BYTE (b) + off;
      BUF_GPT (b) = BUF_BEG (b) + rope_byte_to_char (root, off);
    }
  buffer_window_refill (b);
}

/* Diagnostic counter: how many times a snapshot had to rebuild the
   rope from the gap buffer instead of reusing an incrementally updated
   one.  Exposed to Lisp so tests can prove the fast path is taken.
   Rebuilds can run in different threads, so the counter is updated
   atomically; it is diagnostic, and a relaxed order is enough.  */
static unsigned int rope_rebuild_count;

/* Section 516: how many after-change applications built their
   inserted span from the text instead of a rope-primary commit.
   Every rope-first write sets rope_modiff at its commit, so the
   after-change dedupe returns before this can count; a non-zero
   value therefore names a writer that still bypasses the rope.
   Atomic like rope_rebuild_count: diagnostic, relaxed order.  */
static unsigned int rope_bridge_count;

/* Section 366: true when B's mirror is built, in step with
   chars_modiff, and covers exactly the current accessible
   range.  Narrowing/widening does not bump chars_modiff, so
   a mirror built for a different range (possibly empty,
   root nil) can look current while covering the wrong span;
   the size checks catch that.  Section 556: the mirror is valid from
   buffer creation and kept current by every write, so no reader falls
   back to the gap.  */
bool
buffer_rope_is_current (struct buffer *b)
{
  return (b->text->rope_valid
	  && b->text->rope_modiff == b->text->chars_modiff
	  && rope_chars (b->text->rope) == BUF_Z (b) - BUF_BEG (b)
	  && rope_bytes (b->text->rope)
	       == BUF_Z_BYTE (b) - BUF_BEG_BYTE (b));
}

/* Return the rope matching B's current text, rebuilding it if a change
   was not applied incrementally.  Section 552: the mirror is valid
   from buffer creation, so the first reader/snapshot publishes it for
   replay without a rebuild.  Section 556: rope_from_buffer_bytes only
   works when the bounded window covers the whole text.  */
Lisp_Object
buffer_rope_sync (struct buffer *b)
{
  b->text->rope_live = true;
  if (buffer_rope_is_current (b))
    return b->text->rope;

  __atomic_add_fetch (&rope_rebuild_count, 1, __ATOMIC_RELAXED);
  Lisp_Object root = rope_from_buffer_bytes (b);
  b->text->rope = root;
  b->text->rope_modiff = b->text->chars_modiff;
  b->text->rope_pre_modiff = 0;
  b->text->rope_edit_count = 0;
  b->text->rope_valid = true;
  return root;
}

/* Section 400: number of records currently in the replay ring
   (the ring itself is the `crdt-replay-log' Lisp variable).  */
static ptrdiff_t replay_count;

/* Section 410 (86.1/86.2 cross-thread order): global causal sequence for
   replay records.  Edits hold the global lock, so a relaxed atomic
   increment gives a total order that the offline replayer can sort by.
   Section 420: channel events draw from the same counter, so the two
   logs merge into one causal order.  */
static uint64_t replay_seq;

uint64_t
crdt_event_seq_next (void)
{
  return __atomic_add_fetch (&replay_seq, 1, __ATOMIC_RELAXED);
}

/* Section 415: mirror repairs performed by the double-write
   reconciliation loop (see `crdt-mirror-check').  */
static ptrdiff_t mirror_repairs;

/* Section 435: gap-read census (checking builds only).  CRDT_GAP_TRAP
   is the Lisp switch (DEFVAR_BOOL below); hits are collected per caller
   return address so one run yields the whole list of still-active gap
   readers.  */
#ifdef ENABLE_CHECKING
ptrdiff_t crdt_gap_trap_exempt;

struct gap_hit
{
  const void *ra;
  ptrdiff_t count;
};

static struct gap_hit gap_hits[256];
static ptrdiff_t gap_hit_count;

void
crdt_gap_note (ptrdiff_t pos)
{
  if (crdt_gap_trap_exempt > 0
      || !buffer_rope_is_current (current_buffer))
    return;
  const void *ra = __builtin_return_address (0);
  for (ptrdiff_t i = 0; i < gap_hit_count; i++)
    if (gap_hits[i].ra == ra)
      {
	gap_hits[i].count++;
	return;
      }
  if (gap_hit_count < 256)
    {
      gap_hits[gap_hit_count].ra = ra;
      gap_hits[gap_hit_count].count = 1;
      gap_hit_count++;
    }
}
#endif /* ENABLE_CHECKING */

/* Record that the gap buffer is about to change.  Called by
   signal_before_change after the user's before-change hooks ran.  */
void
buffer_rope_before_change (struct buffer *b)
{
  /* A carried syntax-property table describes the text as it was when
     the snapshot was applied.  Any edit invalidates it; the parser then
     falls back to the interval tree and the buffer's own syntax table.
     Invalidate the base buffer too, since indirect buffers share text.  */
  b->syntax_props_ = Qnil;
  if (b->base_buffer)
    b->base_buffer->syntax_props_ = Qnil;

  if (b->text->rope_valid)
    {
      b->text->rope_pre_modiff = b->text->chars_modiff;
      b->text->rope_before_valid = true;
    }
}

/* Section 556: the rope is the sole text authority, so it cannot be
   dropped when the bounded window holds only part of the text.  For a
   small buffer whose window still covers all text, recover the rope
   from the window (the historical drop-and-rebuild path); otherwise an
   uncommitted writer violated the rope-primary contract.  */
static void
buffer_rope_drop (struct buffer *b)
{
  if (BUF_WIN_START_BYTE (b) == BUF_BEG_BYTE (b)
      && BUF_WIN_END_BYTE (b) == BUF_Z_BYTE (b))
    {
      __atomic_add_fetch (&rope_rebuild_count, 1, __ATOMIC_RELAXED);
      Lisp_Object root = rope_from_buffer_bytes (b);
      b->text->rope = root;
      b->text->rope_modiff = b->text->chars_modiff;
      b->text->rope_pre_modiff = 0;
      b->text->rope_edit_count = 0;
      b->text->rope_valid = true;
      b->text->rope_before_valid = false;
      b->text->rope_live = false;
      return;
    }
  emacs_abort ();
}

/* Section 539: a caller temporarily changed the text and then rolled
   the modification counters back (the coding-decision staging insert
   and the unwind that discarded it).  When the stored mirror still
   matches the current text size, adopt the rolled-back stamp instead
   of forcing a rebuild on the next reader.  Otherwise leave the mirror
   alone; the next sync can only recover a full-text window.  */
void
buffer_rope_restamp (struct buffer *b)
{
  if (b->text->rope_valid
      && rope_chars (b->text->rope) == BUF_Z (b) - BUF_BEG (b)
      && rope_bytes (b->text->rope)
	   == BUF_Z_BYTE (b) - BUF_BEG_BYTE (b))
    b->text->rope_modiff = b->text->chars_modiff;
}

/* Section 409 (M2.2 first slice): when `crdt-mirror-check' is on,
   cross-check the maintained mirror against the materialized text
   window after every successful splice.  Section 556: the window is a
   bounded slice; the rope outside it is the sole authority.  Section
   415: in repair mode restore the rope bytes for the window range from
   the window cache and count the repair instead of aborting.  */
static bool
rope_node_matches_window (struct buffer *b, Lisp_Object node,
			  ptrdiff_t base, ptrdiff_t wstart, ptrdiff_t wend)
{
  if (NILP (node))
    return true;
  if (base + rope_bytes (node) <= wstart || base >= wend)
    return true;
  if (STRINGP (node))
    {
      ptrdiff_t n = SBYTES (node);
      ptrdiff_t lo = max (base, wstart);
      ptrdiff_t hi = min (base + n, wend);
      if (lo >= hi)
	return true;
      const unsigned char *s = SDATA (node) + (lo - base);
      unsigned char tmp[4096];

      while (lo < hi)
	{
	  ptrdiff_t chunk = min (hi - lo, (ptrdiff_t) sizeof tmp);
	  rope_copy_buffer_bytes (b, BEG_BYTE + lo, BEG_BYTE + lo + chunk, tmp);
	  if (memcmp (tmp, s, chunk) != 0)
	    return false;
	  s += chunk;
	  lo += chunk;
	}
      return true;
    }
  Lisp_Object left = AREF (node, ROPE_LEFT);
  return (rope_node_matches_window (b, left, base, wstart, wend)
	  && rope_node_matches_window (b, AREF (node, ROPE_RIGHT),
				       base + rope_bytes (left),
				       wstart, wend));
}

static bool
rope_matches_buffer (struct buffer *b, Lisp_Object root)
{
  ptrdiff_t nchars = BUF_Z (b) - BUF_BEG (b);
  ptrdiff_t nbytes = BUF_Z_BYTE (b) - BUF_BEG_BYTE (b);
  ptrdiff_t wstart = BUF_WIN_START_BYTE (b) - BEG_BYTE;
  ptrdiff_t wend = BUF_WIN_END_BYTE (b) - BEG_BYTE;

  if (rope_chars (root) != nchars || rope_bytes (root) != nbytes)
    return false;
  return rope_node_matches_window (b, root, 0, wstart, wend);
}

/* Section 523/556: pin the bounded window geometry and I1 at every
   committed write.  */

#ifdef ENABLE_CHECKING
void
buffer_check_window (struct buffer *b)
{
  struct buffer_text *t = b->text;
  ptrdiff_t start = BUF_WIN_START_BYTE (b);
  ptrdiff_t end = BUF_WIN_END_BYTE (b);
  ptrdiff_t win_bytes = end - start;

  if (start < BEG_BYTE || end > t->z_byte || start > end
      || start > t->gpt_byte || t->gpt_byte > end
      || t->gap_size < 0
      || win_bytes
	   > BUF_WIN_MAX_BYTES + 2 * MAX_MULTIBYTE_LENGTH
	       + BUF_WIN_GAP_TARGET
      || win_bytes + t->gap_size
	   > BUF_WIN_MAX_BYTES + 2 * MAX_MULTIBYTE_LENGTH
	       + BUF_WIN_GAP_TARGET
      || t->beg == NULL
      || t->beg[win_bytes + t->gap_size] != 0)
    emacs_abort ();
  /* I1: at a safe point the rope and the text counters agree.  */
  if (t->rope_valid
      && (rope_chars (t->rope) != t->z - BEG
	  || rope_bytes (t->rope) != t->z_byte - BEG_BYTE))
    emacs_abort ();
}
#endif

/* Cross-check the maintained mirror against the text window after every
   successful splice (section 409), and pin the S3 window invariants
   (sections 523/556).  */
static void
rope_check_mirror (struct buffer *b)
{
#ifdef ENABLE_CHECKING
  buffer_check_window (b);
#endif
  if (!mirror_check)
    return;

  if (!rope_matches_buffer (b, b->text->rope))
    {
      if (!mirror_repair)
	emacs_abort ();
      mirror_repairs++;
      Lisp_Object oldroot = b->text->rope;
      ptrdiff_t ws = BUF_WIN_START_BYTE (b);
      ptrdiff_t we = BUF_WIN_END_BYTE (b);
      ptrdiff_t insbytes = we - ws;
      unsigned char *buf = xmalloc (insbytes > 0 ? insbytes : 1);
      if (insbytes > 0)
	rope_copy_buffer_bytes (b, ws, we, buf);
      if (insbytes == 0
	  || (ws == BEG_BYTE && we == b->text->z_byte))
	{
	  b->text->rope = rope_from_bytes (buf, insbytes,
					   !NILP (BVAR (b,
						   enable_multibyte_characters)));
	}
      else
	{
	  ptrdiff_t cs = rope_byte_to_char (oldroot, ws - BEG_BYTE);
	  ptrdiff_t ce = rope_byte_to_char (oldroot, we - BEG_BYTE);
	  Lisp_Object joined = Qnil, middle = Qnil, inserted = Qnil;
	  if (!buffer_rope_splice_bytes (b, BEG + cs, ce - cs,
					 (const char *) buf, ce - cs,
					 insbytes,
					 b->text->z - BEG,
					 b->text->z_byte - BEG_BYTE,
					 &joined, &middle, &inserted))
	    emacs_abort ();
	  b->text->rope = joined;
	}
      xfree (buf);
      b->text->rope_modiff = b->text->chars_modiff;
      b->text->rope_pre_modiff = 0;
      b->text->rope_edit_count = 0;
      b->text->rope_valid = true;
    }
}

/* Section 400 (M1/86.1 C follow-up): record a successful splice in the
   replay ring.  The deleted and inserted rope roots are kept alive by
   the ring (the immutable version chain), so a later replay can
   re-apply or invert the edit without text copies.  */
static void
rope_record_replay (struct buffer *b, ptrdiff_t charpos,
		    Lisp_Object middle, Lisp_Object inserted)
{
  if (replay_limit <= 0 || replay_inhibit || !b->text->rope_live)
    return;
  uint64_t seq = crdt_event_seq_next ();
  Lisp_Object rec
    = Fcons (make_fixnum ((EMACS_INT) seq),
	     Fcons (Fcurrent_buffer (),
		    Fcons (make_fixnum (charpos),
			   Fcons (NILP (BVAR (b, enable_multibyte_characters))
				  ? Qnil : Qt,
				  Fcons (middle, Fcons (inserted,
							Qnil))))));

  Vreplay_log = Fcons (rec, Vreplay_log);
  /* Section 525: the rings are per-VM (section 426) while this
     counter is process state, so REPLAY_COUNT can name a longer
     ring than the one this VM holds -- a worker's ring is a copy
     taken when the VM was created.  Bound the walk by the ring
     itself and re-derive the count from what is kept, so the
     shared counter is only a hint that a ring may need trimming.  */
  if (++replay_count > replay_limit)
    {
      ptrdiff_t len = 1;
      Lisp_Object tail = Vreplay_log;

      while (CONSP (XCDR (tail)))
	{
	  tail = XCDR (tail);
	  len++;
	}
      if (len > replay_limit)
	{
	  ptrdiff_t k = 1;

	  tail = Vreplay_log;
	  while (k < replay_limit)
	    {
	      tail = XCDR (tail);
	      k++;
	    }
	  XSETCDR (tail, Qnil);
	  len = replay_limit;
	}
      replay_count = len;
    }
}


/* Apply one completed change to the rope.  CHARPOS is the change start
   in characters, LENDEL the number of characters deleted, LENINS the
   number inserted.  Called by signal_after_change, before any Lisp
   after-change hook can run.  */
void
buffer_rope_after_change (struct buffer *b, ptrdiff_t charpos,
			  ptrdiff_t lendel, ptrdiff_t lenins)
{
  bool had_before = b->text->rope_before_valid;
  /* The before-record is not consumed here.  Chunked operations
     (replace-buffer-contents, process decoding) signal
     after-change per chunk under a single prepare; on a
     successful apply below we refresh the record instead, so
     later chunks of the same operation stay incremental.
     Every drop path clears it via buffer_rope_drop.  The
     pre_modiff == rope_modiff gate plus the size checks below
     remain the safety net (WORKER_VM.md section 125).  */

  /* Nothing to maintain until the first snapshot has built the rope.  */
  if (!b->text->rope_valid)
    return;

  /* Duplicate-signal dedupe: some paths signal the same change
     twice (process output insertion plus the decode insert, for
     example).  The first signal applied the change and set
     rope_modiff to the current chars_modiff; a genuine new edit
     always bumps chars_modiff before signaling, so equality
     here means this signal is already reflected in the rope.
     (WORKER_VM.md section 125.)  In-place writers that
     change bytes without a post-build modiff bump
     (subst-char-in-region, casify) must invalidate
     explicitly instead (section 357).  */
  if (b->text->rope_modiff == b->text->chars_modiff)
    return;

  if (!had_before
      || b->text->rope_pre_modiff != b->text->rope_modiff)
    {
      buffer_rope_drop (b);
      return;
    }

  /* Section 521: a change that reaches here did not commit its rope
     (rope-first writes are deduped above, and the bridge counter
     read 0 across the suites and soak).  Without the gap there is
     no span to read, so the mirror is dropped and rebuilt by the
     next sync; the counter now names writers that bypass the rope.  */
  __atomic_add_fetch (&rope_bridge_count, 1, __ATOMIC_RELAXED);
  buffer_rope_drop (b);
}

/* Section 472: rope-primary write.  The durable rope is spliced from the
   inserted bytes first; the gap update follows in the caller.  Return
   true when the rope was updated, with the deleted and inserted roots for
   buffer_rope_splice_commit.  Requires the rope to be current.  */
bool
buffer_rope_splice_bytes (struct buffer *b, ptrdiff_t charpos,
			  ptrdiff_t lendel, const char *ins,
			  ptrdiff_t inschars, ptrdiff_t insbytes,
			  ptrdiff_t out_chars, ptrdiff_t out_bytes,
			  Lisp_Object *joined_ret,
			  Lisp_Object *middle_ret, Lisp_Object *inserted_ret)
{
  ptrdiff_t off = charpos - BUF_BEG (b);
  Lisp_Object rope = b->text->rope;

  if (off < 0 || lendel < 0 || inschars < 0
      || rope_chars (rope) < off + lendel)
    return false;

  Lisp_Object inserted
    = rope_from_bytes ((const unsigned char *) ins, insbytes,
		       !NILP (BVAR (b, enable_multibyte_characters)));
  Lisp_Object left, rest, middle, right;

  rope_split (rope, off, &left, &rest);
  rope_split (rest, lendel, &middle, &right);
  if (rope_chars (middle) != lendel)
    return false;
  Lisp_Object joined = rope_join (left, rope_join (inserted, right));

  /* Section 516: the rope is spliced before the gap counters move
     (rope-primary), so the invariant is checked against the caller's
     post-change totals, not the stale BUF_Z.  */
  if (rope_chars (joined) != out_chars
      || rope_bytes (joined) != out_bytes)
    return false;

  /* Section 516: the rope itself is only assigned by the commit.  A
     reader between splice and commit (the undo record of a delete,
     for example) must see the pre-change rope, which still matches
     the pre-change gap counters; assigning here would make the
     mirror look non-current and a sync would rebuild from the stale
     gap, clobbering the splice.  Section 524 publishes the spliced
     rope later, once the gap holds the new text.  */
  *joined_ret = joined;
  *middle_ret = middle;
  *inserted_ret = inserted;
  return true;
}

/* Section 472: finish a rope-primary write: the gap and the modification
   counters are already updated, so the mirror is current by definition;
   cross-check it and record the replay entry.  */
void
buffer_rope_splice_commit (struct buffer *b, Lisp_Object joined,
			   Lisp_Object middle, Lisp_Object inserted,
			   ptrdiff_t charpos)
{
  b->text->rope = joined;
  b->text->rope_modiff = b->text->chars_modiff;

  rope_check_mirror (b);
  rope_record_replay (b, charpos, middle, inserted);

  /* Refresh the before-record so a following chunk of the same
     operation can apply incrementally.  */
  b->text->rope_pre_modiff = b->text->chars_modiff;
  b->text->rope_before_valid = true;
  b->text->rope_edit_count++;

  /* Section 516: the periodic fragmentation check used to live only
     in buffer_rope_after_change, which a rope-first commit now
     dedupes away; run it here so an over-limit rope is still dropped
     and rebuilt by the next snapshot.  */
  if (b->text->rope_edit_count >= rope_leaf_check_interval (b))
    {
      if (rope_leaf_count (b->text->rope) > rope_leaf_limit (b))
	/* Section 521: fragmentation recovery works from the rope alone
	   -- canonical leaves of rope_leaf_chars() characters -- so the
	   gap is no longer needed to rebuild an over-limit mirror.  */
	b->text->rope = rope_compact (b->text->rope,
				      !NILP (BVAR (b,
						   enable_multibyte_characters)));
      b->text->rope_edit_count = 0;
    }
}

/* Append the bytes of ROOT to *P in text order.  */
static void
rope_write_bytes (Lisp_Object root, unsigned char **p)
{
  if (NILP (root))
    return;
  if (STRINGP (root))
    {
      ptrdiff_t n = SBYTES (root);
      memcpy (*p, SDATA (root), n);
      *p += n;
      return;
    }
  eassert (rope_node_p (root));
  rope_write_bytes (AREF (root, ROPE_LEFT), p);
  rope_write_bytes (AREF (root, ROPE_RIGHT), p);
}

/* Worker-VM v2.0: character ranges and snapshot diffs over the rope.
   These never touch the gap buffer, so they also work after the source
   buffer has been killed.  */

/* Return the byte offset of character position POS in ROOT.  */
ptrdiff_t
rope_char_to_byte (Lisp_Object root, ptrdiff_t pos)
{
  if (NILP (root))
    return 0;
  if (STRINGP (root))
    return STRING_MULTIBYTE (root) ? string_char_to_byte (root, pos) : pos;
  eassert (rope_node_p (root));
  Lisp_Object left = AREF (root, ROPE_LEFT);
  ptrdiff_t nl = rope_chars (left);
  if (pos <= nl)
    return rope_char_to_byte (left, pos);
  return rope_bytes (left)
    + rope_char_to_byte (AREF (root, ROPE_RIGHT), pos - nl);
}

/* Append characters [FROM,TO) of ROOT to *P.  */
static void
rope_write_range (Lisp_Object root, ptrdiff_t from, ptrdiff_t to,
		  unsigned char **p)
{
  if (from >= to || NILP (root))
    return;
  if (STRINGP (root))
    {
      bool mb = STRING_MULTIBYTE (root);
      ptrdiff_t b0 = mb ? string_char_to_byte (root, from) : from;
      ptrdiff_t b1 = mb ? string_char_to_byte (root, to) : to;
      memcpy (*p, SDATA (root) + b0, b1 - b0);
      *p += b1 - b0;
      return;
    }
  eassert (rope_node_p (root));
  Lisp_Object left = AREF (root, ROPE_LEFT);
  ptrdiff_t nl = rope_chars (left);
  if (to <= nl)
    rope_write_range (left, from, to, p);
  else if (from >= nl)
    rope_write_range (AREF (root, ROPE_RIGHT), from - nl, to - nl, p);
  else
    {
      rope_write_range (left, from, nl, p);
      rope_write_range (AREF (root, ROPE_RIGHT), 0, to - nl, p);
    }
}

/* Return characters [FROM,TO) of ROOT as a fresh string.  */
static Lisp_Object
rope_substring (Lisp_Object root, ptrdiff_t from, ptrdiff_t to, bool mb)
{
  eassert (0 <= from && from <= to && to <= rope_chars (root));
  ptrdiff_t b0 = rope_char_to_byte (root, from);
  ptrdiff_t b1 = rope_char_to_byte (root, to);
  Lisp_Object s = (mb ? make_uninit_multibyte_string (to - from, b1 - b0)
		   : make_uninit_string (b1 - b0));
  unsigned char *p = SDATA (s);
  rope_write_range (root, from, to, &p);
  eassert (p == SDATA (s) + (b1 - b0));
  return s;
}

/* Section 293 (M1a): return the character at byte offset BYTEPOS
   (0-based from the start of ROOT's text) in ROPE ROOT, descending
   by ROPE_BYTES counts to the containing leaf and decoding inside
   it.  Leaves are built at char boundaries (rope_from_bytes walks
   bytes with multibyte_length), so a multibyte
   character never straddles a leaf and leaf-local decoding is
   exact.  Caller guarantees BYTEPOS is within [0, rope_bytes)
   and at a char boundary.  This is the rope counterpart of the
   section 292 class-A BYTE_POS_ADDR sites (char-at-pos).  */
/* Section 325: descend ROOT to the leaf containing byte offset
   BYTEPOS, reporting the leaf's absolute byte start.  Shared by
   the char/byte-at readers below (indent's width macro needs
   both the decoded char and its first byte).  */
static Lisp_Object
rope_leaf_at_byte (Lisp_Object root, ptrdiff_t bytepos,
		   ptrdiff_t *leaf_startp)
{
  ptrdiff_t start = 0;
  while (!STRINGP (root))
    {
      eassert (rope_node_p (root));
      Lisp_Object left = AREF (root, ROPE_LEFT);
      ptrdiff_t lb = rope_bytes (left);
      if (bytepos < start + lb)
	root = left;
      else
	{
	  start += lb;
	  root = AREF (root, ROPE_RIGHT);
	}
    }
  *leaf_startp = start;
  return root;
}

int
rope_char_at_byte_and_len (Lisp_Object root, ptrdiff_t bytepos, int *lenp)
{
  ptrdiff_t start;
  Lisp_Object leaf = rope_leaf_at_byte (root, bytepos, &start);
  ptrdiff_t off = bytepos - start;
  if (STRING_MULTIBYTE (leaf))
    {
      int len;
      int ch = string_char_and_length (SDATA (leaf) + off, &len);
      if (lenp)
	*lenp = len;
      return ch;
    }
  if (lenp)
    *lenp = 1;
  return SDATA (leaf)[off];
}

/* Section 518: number of newline bytes in ROOT's prefix
   [0, BYTEPOS).  Descends by ROPE_BYTES summing the per-subtree
   ROPE_LINES counts; the final partial leaf is scanned once (leaves
   are ~1 KiB).  '
' is single-byte and never a continuation byte,
   so a byte-wise search is exact in multibyte text.  */
static ptrdiff_t
rope_newlines_before (Lisp_Object root, ptrdiff_t bytepos)
{
  ptrdiff_t start = 0, lines = 0;
  Lisp_Object node = root;

  while (!NILP (node) && !STRINGP (node))
    {
      eassert (rope_node_p (node));
      Lisp_Object left = AREF (node, ROPE_LEFT);
      ptrdiff_t lb = rope_bytes (left);
      if (bytepos < start + lb)
	node = left;
      else
	{
	  lines += rope_lines (left);
	  start += lb;
	  node = AREF (node, ROPE_RIGHT);
	}
    }
  if (STRINGP (node) && bytepos > start)
    {
      ptrdiff_t n = min (bytepos - start, SBYTES (node));
      const unsigned char *base = SDATA (node);
      const unsigned char *hit;
      ptrdiff_t i = 0;
      while (i < n && (hit = memchr (base + i, '\n', n - i)))
	{
	  lines++;
	  i = (hit - base) + 1;
	}
    }
  return lines;
}

/* Section 518: newlines in the byte range [START_BYTE, END_BYTE) of
   B's synced rope -- an O(log N) monoid query.  Section 527: the sync
   is the only fallback, so the caller never scans.  */
ptrdiff_t
buffer_rope_count_lines (struct buffer *b,
			 ptrdiff_t start_byte, ptrdiff_t end_byte)
{
  Lisp_Object root = buffer_rope_sync (b);
  eassert (BUF_BEG_BYTE (b) <= start_byte);
  eassert (start_byte <= end_byte);
  eassert (end_byte <= BUF_Z_BYTE (b));
  return (rope_newlines_before (root, end_byte - BUF_BEG_BYTE (b))
	  - rope_newlines_before (root, start_byte - BUF_BEG_BYTE (b)));
}

static ptrdiff_t rope_kth_newline_end (Lisp_Object, ptrdiff_t);

/* Section 520: display_count_lines' select-kth over the ROPE_LINES
   monoid.  COUNT semantics and return conventions match
   display_count_lines exactly: forward success returns COUNT, backward
   success returns -COUNT - 1, failure stores LIMIT_BYTE in *BYTE_POS
   and returns the number found (always nonnegative).  Returns -1 only
   for count zero, the one case the monoid cannot answer; section 527
   dropped the "mirror not current" case, because the helper syncs.
   Selective display is the caller's gate -- \r is not in the monoid.  */
ptrdiff_t
buffer_rope_display_count_lines (struct buffer *b,
				 ptrdiff_t start_byte,
				 ptrdiff_t limit_byte,
				 ptrdiff_t count, ptrdiff_t *byte_pos)
{
  if (count == 0)
    return -1;
  Lisp_Object root = buffer_rope_sync (b);
  ptrdiff_t base = BUF_BEG_BYTE (b);

  eassert (base <= start_byte && start_byte <= BUF_Z_BYTE (b));
  eassert (base <= limit_byte && limit_byte <= BUF_Z_BYTE (b));

  if (count > 0)
    {
      ptrdiff_t n_start = rope_newlines_before (root, start_byte - base);
      ptrdiff_t n_limit = rope_newlines_before (root, limit_byte - base);
      ptrdiff_t avail = max (n_limit - n_start, 0);
      if (avail >= count)
	{
	  *byte_pos = base + rope_kth_newline_end (root, n_start + count - 1);
	  return count;
	}
      *byte_pos = limit_byte;
      return avail;
    }
  else
    {
      ptrdiff_t n_start = rope_newlines_before (root, start_byte - base);
      ptrdiff_t n_limit = rope_newlines_before (root, limit_byte - base);
      ptrdiff_t avail = max (n_start - n_limit, 0);
      ptrdiff_t want = -count;
      if (avail >= want)
	{
	  *byte_pos = base + rope_kth_newline_end (root, n_start - want);
	  return -count - 1;
	}
      *byte_pos = limit_byte;
      return avail;
    }
}

/* Section 519: byte position just past the 0-based Kth newline of
   ROOT.  The caller guarantees K < rope_lines (ROOT).  Descends by
   ROPE_LINES, scanning only the one leaf holding the target.  */
static ptrdiff_t
rope_kth_newline_end (Lisp_Object root, ptrdiff_t k)
{
  ptrdiff_t start = 0;
  Lisp_Object node = root;

  while (!NILP (node) && !STRINGP (node))
    {
      eassert (rope_node_p (node));
      Lisp_Object left = AREF (node, ROPE_LEFT);
      ptrdiff_t ll = rope_lines (left);
      if (k < ll)
	node = left;
      else
	{
	  k -= ll;
	  start += rope_bytes (left);
	  node = AREF (node, ROPE_RIGHT);
	}
    }
  eassert (STRINGP (node));
  const unsigned char *base = SDATA (node);
  ptrdiff_t n = SBYTES (node);
  ptrdiff_t i = 0;
  while (i < n)
    {
      const unsigned char *hit = memchr (base + i, '\n', n - i);
      if (!hit)
	break;
      if (k == 0)
	return start + (hit - base) + 1;
      k--;
      i = (hit - base) + 1;
    }
  /* Unreachable by contract; stay defensive in release builds.  */
  eassert (false);
  return start + n;
}

/* Section 519: find_newline over the ROPE_LINES monoid -- O(log N)
   per query instead of scanning the distance.  Search for COUNT
   newlines from START_BYTE toward END (exclusive of END in the
   search direction, as in find_newline: forward examines
   [START_BYTE, END_BYTE), backward [END_BYTE, START_BYTE)).
   On success (COUNT newlines found) store the byte position past the
   COUNTth newline and the matching character position, leave *COUNTED
   at COUNT, and return true.  When fewer are available, store the
   number found (negated for negative COUNT) in *COUNTED, the END
   positions, and return true.  Return false -- touching nothing --
   when the mirror is not current and the caller must scan.
   COUNTED may be NULL (find_newline callers pass NULL when they do
   not care, and the entry value there is COUNT anyway).  */
bool
buffer_rope_find_newline (struct buffer *b,
			  ptrdiff_t start_byte,
			  ptrdiff_t end_char, ptrdiff_t end_byte,
			  ptrdiff_t count,
			  ptrdiff_t *res_char, ptrdiff_t *res_byte,
			  ptrdiff_t *counted)
{
  /* Section 525: the descent is the only path; a stale mirror is
     rebuilt by the sync instead of sending the caller to a gap scan.  */
  Lisp_Object root = buffer_rope_sync (b);
  ptrdiff_t base = BUF_BEG_BYTE (b);

  eassert (base <= start_byte && start_byte <= BUF_Z_BYTE (b));
  eassert (base <= end_byte && end_byte <= BUF_Z_BYTE (b));

  if (count > 0)
    {
      ptrdiff_t n_start = rope_newlines_before (root, start_byte - base);
      ptrdiff_t n_end = rope_newlines_before (root, end_byte - base);
      ptrdiff_t avail = n_end - n_start;
      if (avail >= count)
	{
	  ptrdiff_t past
	    = base + rope_kth_newline_end (root, n_start + count - 1);
	  *res_byte = past;
	  *res_char = BYTE_TO_CHAR (past);
	  return true;
	}
      if (counted)
	*counted = avail;
      *res_byte = end_byte;
      *res_char = end_char;
      return true;
    }
  else
    {
      ptrdiff_t n_start = rope_newlines_before (root, start_byte - base);
      ptrdiff_t n_end = rope_newlines_before (root, end_byte - base);
      ptrdiff_t avail = n_start - n_end;
      ptrdiff_t want = -count;
      if (avail >= want)
	{
	  ptrdiff_t past
	    = base + rope_kth_newline_end (root, n_start - want);
	  *res_byte = past;
	  *res_char = BYTE_TO_CHAR (past);
	  return true;
	}
      if (counted)
	*counted = -avail;
      *res_byte = end_byte;
      *res_char = end_char;
      return true;
    }
}

/* Return the raw byte at byte offset BYTEPOS in ROPE ROOT.  */
int
rope_byte_at (Lisp_Object root, ptrdiff_t bytepos)
{
  ptrdiff_t start;
  Lisp_Object leaf = rope_leaf_at_byte (root, bytepos, &start);
  return SDATA (leaf)[bytepos - start];
}

int
rope_char_at_byte (Lisp_Object root, ptrdiff_t bytepos)
{
  return rope_char_at_byte_and_len (root, bytepos, NULL);
}

/* Section 295 (M1b): return the char offset of byte offset
   BYTEPOS in ROPE ROOT, descending by ROPE_BYTES counts and
   accumulating ROPE_CHARS of skipped left subtrees; inside the
   leaf, string_byte_to_char converts.  Caller guarantees
   BYTEPOS in [0, rope_bytes] at a char boundary (the == total
   case lands on the rightmost leaf end).  This is the
   byte-domain entry the section 292 class-C span sites need:
   their (pointer,length) pairs become (bytepos,length) here
   and copy out through rope_substring.  */
ptrdiff_t
rope_byte_to_char (Lisp_Object root, ptrdiff_t bytepos)
{
  if (NILP (root))
    return 0;
  ptrdiff_t acc = 0;
  while (!STRINGP (root))
    {
      eassert (rope_node_p (root));
      Lisp_Object left = AREF (root, ROPE_LEFT);
      ptrdiff_t lb = rope_bytes (left);
      if (bytepos < lb)
	root = left;
      else
	{
	  acc += rope_chars (left);
	  bytepos -= lb;
	  root = AREF (root, ROPE_RIGHT);
	}
    }
  if (STRING_MULTIBYTE (root))
    acc += string_byte_to_char (root, bytepos);
  else
    acc += bytepos;
  return acc;
}

/* Section 330 (M1 wiring): C copy-out entry for class-C span
   sites -- return bytes [FROM,TO) (0-based byte offsets at
   char boundaries) of B's synced rope as a fresh string.
   Callers eassert-free: bounds are the caller's contract
   (validated regions), checked here with eassert.  */
Lisp_Object
buffer_rope_substring_bytes (struct buffer *b, ptrdiff_t from, ptrdiff_t to)
{
  Lisp_Object root = buffer_rope_sync (b);
  eassert (0 <= from && from <= to && to <= rope_bytes (root));
  bool mb = !NILP (BVAR (b, enable_multibyte_characters));
  return rope_substring (root, rope_byte_to_char (root, from),
			 rope_byte_to_char (root, to), mb);
}

/* Section 509/556: fill B's already-allocated bounded text window from
   the rope.  Used by pdumper restore to materialize the serialized
   window geometry without serializing the raw text.  */
void
buffer_rope_fill_text (struct buffer *b)
{
  if (!buffer_rope_is_current (b))
    emacs_abort ();
  Lisp_Object root = b->text->rope;
  ptrdiff_t total_chars = rope_chars (root);
  ptrdiff_t total_bytes = rope_bytes (root);
  ptrdiff_t win_start = BUF_WIN_START_BYTE (b);
  ptrdiff_t win_end = BUF_WIN_END_BYTE (b);
  ptrdiff_t gpt_byte = BUF_GPT_BYTE (b);
  ptrdiff_t gap_size = BUF_GAP_SIZE (b);
  ptrdiff_t win_bytes = win_end - win_start;

  eassert (total_chars == BUF_Z (b) - BUF_BEG (b));
  eassert (total_bytes == BUF_Z_BYTE (b) - BUF_BEG_BYTE (b));
  eassert (BEG_BYTE <= win_start && win_start <= gpt_byte
	   && gpt_byte <= win_end && win_end <= BUF_Z_BYTE (b));
  eassert (b->text->beg != NULL);
  ptrdiff_t prefix = gpt_byte - win_start;
  ptrdiff_t suffix = win_end - gpt_byte;
  if (prefix > 0)
    buffer_rope_copy_byte_range (root, win_start - BEG_BYTE,
				 gpt_byte - BEG_BYTE, b->text->beg);
  if (suffix > 0)
    buffer_rope_copy_byte_range (root, gpt_byte - BEG_BYTE,
				 win_end - BEG_BYTE,
				 b->text->beg + prefix + gap_size);
  if (gap_size > 0)
    memset (b->text->beg + prefix, 0, gap_size);
  b->text->beg[win_bytes + gap_size] = '\0';
}

/* Section 332 (M1 wiring): copy bytes [FROM,TO) of B's synced
   rope into caller DST (room for TO-FROM bytes).  For callees
   that consume a raw pointer while Lisp may run (process
   send): a malloc copy cannot be moved by GC, unlike both
   the gap pointer it replaces and a fresh string's SDATA.  */
void
buffer_rope_copy_bytes (struct buffer *b, ptrdiff_t from, ptrdiff_t to,
			unsigned char *dst)
{
  buffer_rope_copy_byte_range (buffer_rope_sync (b), from, to, dst);
}

/* Section 534: the ROOT form of buffer_rope_copy_bytes, for callers
   that already hold a synced root (and must not sync, allocate or run
   Lisp while they copy).  */
void
buffer_rope_copy_range (Lisp_Object root, ptrdiff_t from, ptrdiff_t to,
			unsigned char *dst)
{
  eassert (0 <= from && from <= to && to <= rope_bytes (root));
  unsigned char *p = dst;
  rope_write_range (root, rope_byte_to_char (root, from),
		    rope_byte_to_char (root, to), &p);
  eassert (p == dst + (to - from));
}

/* Section 541: copy the raw bytes [FROM,TO) of ROOT into DST.  The
   offsets need not be character boundaries: leaves are walked by
   byte span and their encoded bytes memcpy'd, so a caller can compare
   or hash any byte range, including one that cuts a character.  */
void
buffer_rope_copy_byte_range (Lisp_Object root, ptrdiff_t from, ptrdiff_t to,
			     unsigned char *dst)
{
  eassert (0 <= from && from <= to && to <= rope_bytes (root));
  unsigned char *p = dst;
  ptrdiff_t pos = from;
  crdt_rope_biter it;

  if (from < to)
    crdt_rope_biter_init (&it, root, from);
  while (pos < to)
    {
      ptrdiff_t off = pos - it.leaf_start;
      ptrdiff_t avail = SBYTES (it.leaf) - off;
      ptrdiff_t n = min (avail, to - pos);

      memcpy (p, SDATA (it.leaf) + off, n);
      p += n;
      pos += n;
      if (pos < to)
	crdt_rope_biter_seek (&it, pos);
    }
  eassert (p == dst + (to - from));
}

/* Section 297 (M1c): byte iterator over a rope root -- the
   replacement for the section 292 class-D bounded-walk idiom
   (local pointer advanced against a companion limit pointer).
   State: the containing leaf string, the absolute byte offset
   of the leaf's first byte, and the absolute offset of the
   next byte to read.  Seeking descends by ROPE_BYTES counts
   (O(depth)); advancing within a leaf is O(1) per char, and
   crossing a leaf end refills by re-seeking the next byte --
   leaves split at char boundaries, so a character is always
   whole inside one leaf and refill never splits a char.  */
/* Section 327: struct crdt_rope_biter now lives in buffer.h
   (exported for search.c); functions below are non-static.  */
void
crdt_rope_biter_init (crdt_rope_biter *it, Lisp_Object root, ptrdiff_t bytepos)
{
  it->root = root;
  it->total = rope_bytes (root);
  crdt_rope_biter_seek (it, bytepos);
}

void
crdt_rope_biter_seek (crdt_rope_biter *it, ptrdiff_t bytepos)
{
  it->leaf_start = 0;
  it->bytepos = bytepos;
  it->leaf = it->root;
  while (!NILP (it->leaf) && !STRINGP (it->leaf))
    {
      eassert (rope_node_p (it->leaf));
      Lisp_Object left = AREF (it->leaf, ROPE_LEFT);
      ptrdiff_t lb = rope_bytes (left);
      if (bytepos < it->leaf_start + lb)
	it->leaf = left;
      else
	{
	  it->leaf_start += lb;
	  it->leaf = AREF (it->leaf, ROPE_RIGHT);
	}
    }
}

/* Return the next character code and advance, or -1 at end.  */
int
crdt_rope_biter_next (crdt_rope_biter *it)
{
  if (it->bytepos >= it->total)
    return -1;
  if (NILP (it->leaf)
      || it->bytepos - it->leaf_start >= SBYTES (it->leaf))
    crdt_rope_biter_seek (it, it->bytepos);
  ptrdiff_t off = it->bytepos - it->leaf_start;
  if (STRING_MULTIBYTE (it->leaf))
    {
      int len;
      int ch = string_char_and_length (SDATA (it->leaf) + off, &len);
      it->bytepos += len;
      return ch;
    }
  it->bytepos += 1;
  return SDATA (it->leaf)[off];
}

/* Section 301 (M1d-E): step the iterator backward over the
   character ending at it->bytepos (exclusive end), returning
   its code and leaving bytepos at the character's start.
   Within a leaf, scan back from the last byte to the char
   head (multibyte continuation bytes are not heads); at a
   leaf boundary, re-seek the previous byte -- leaves split
   at char boundaries, so the char ending at the boundary
   lies whole in the previous leaf.  This is the backward
   half the composite iterator's cur.p state (section 292
   class E) would need over rope storage.  */
int
crdt_rope_biter_prev (crdt_rope_biter *it)
{
  if (it->bytepos <= 0)
    return -1;
  ptrdiff_t end = it->bytepos;
  if (NILP (it->leaf) || end - 1 < it->leaf_start)
    crdt_rope_biter_seek (it, end - 1);
  ptrdiff_t off_end = end - it->leaf_start;
  ptrdiff_t off = off_end - 1;
  if (STRING_MULTIBYTE (it->leaf))
    while (off > 0 && !CHAR_HEAD_P (SDATA (it->leaf)[off]))
      off--;
  int ch;
  if (STRING_MULTIBYTE (it->leaf))
    {
      int len;
      ch = string_char_and_length (SDATA (it->leaf) + off, &len);
    }
  else
    ch = SDATA (it->leaf)[off];
  it->bytepos = it->leaf_start + off;
  return ch;
}

static ptrdiff_t
rope_leaf_count (Lisp_Object root)
{
  if (NILP (root))
    return 0;
  if (STRINGP (root))
    return 1;
  return rope_leaf_count (AREF (root, ROPE_LEFT))
    + rope_leaf_count (AREF (root, ROPE_RIGHT));
}

/* Collect the leaves of ROOT in text order.  OUT must have room for
   rope_leaf_count (ROOT) entries.  */
static void
rope_collect_leaves (Lisp_Object root, Lisp_Object *out, ptrdiff_t *n)
{
  if (NILP (root))
    return;
  if (STRINGP (root))
    {
      out[(*n)++] = root;
      return;
    }
  eassert (rope_node_p (root));
  rope_collect_leaves (AREF (root, ROPE_LEFT), out, n);
  rope_collect_leaves (AREF (root, ROPE_RIGHT), out, n);
}

/* Section 521: rebuild ROOT into canonical leaves of
   rope_leaf_chars() characters, working only from the rope.  Leaves
   are immutable strings split at char boundaries, so grouping is
   byte-exact and the result is text-identical; this is the gap-free
   fragmentation recovery used by buffer_rope_splice_commit.  */
static Lisp_Object
rope_compact (Lisp_Object root, bool mb)
{
  ptrdiff_t cap = rope_leaf_count (root);
  if (cap <= 1)
    return root;

  Lisp_Object *leaves = xnmalloc (cap, sizeof *leaves);
  ptrdiff_t n = 0;
  rope_collect_leaves (root, leaves, &n);
  ptrdiff_t target = rope_leaf_chars ();

  Lisp_Object result = Qnil;
  for (ptrdiff_t i = 0; i < n; )
    {
      ptrdiff_t j = i, chars = 0, bytes = 0;
      while (j < n)
	{
	  ptrdiff_t lc = rope_chars (leaves[j]);
	  ptrdiff_t lb = rope_bytes (leaves[j]);
	  if (j > i && chars + lc > target)
	    break;
	  chars += lc;
	  bytes += lb;
	  j++;
	}
      Lisp_Object s = (mb ? make_uninit_multibyte_string (chars, bytes)
			      : make_uninit_string (bytes));
      unsigned char *p = SDATA (s);
      for (ptrdiff_t k = i; k < j; k++)
	{
	  memcpy (p, SDATA (leaves[k]), SBYTES (leaves[k]));
	  p += SBYTES (leaves[k]);
	}
      result = j < n ? rope_join_raw (result, s) : rope_join (result, s);
      i = j;
    }
  xfree (leaves);
  return result;
}

/* Number of leading characters common to SA[FA,TA) and SB[FB,TB).
   Both ranges have the same character length.  Prefix comparison is
   byte-based; the result is rounded down to a character boundary.  */
static ptrdiff_t
rope_prefix_chars (Lisp_Object sa, ptrdiff_t fa, ptrdiff_t ta,
		   Lisp_Object sb, ptrdiff_t fb, ptrdiff_t tb)
{
  bool mb = STRING_MULTIBYTE (sa);
  if (mb != STRING_MULTIBYTE (sb))
    return 0;
  ptrdiff_t ba = mb ? string_char_to_byte (sa, fa) : fa;
  ptrdiff_t ea = mb ? string_char_to_byte (sa, ta) : ta;
  ptrdiff_t bb = mb ? string_char_to_byte (sb, fb) : fb;
  ptrdiff_t eb = mb ? string_char_to_byte (sb, tb) : tb;
  ptrdiff_t n = min (ea - ba, eb - bb);
  const unsigned char *pa = SDATA (sa), *pb = SDATA (sb);
  ptrdiff_t i = 0;
  while (i < n && pa[ba + i] == pb[bb + i])
    i++;
  if (mb && i < n)
    while (i > 0 && !CHAR_HEAD_P (pa[ba + i]))
      i--;
  return mb ? string_byte_to_char (sa, ba + i) - fa : i;
}

/* Number of trailing characters common to SA[FA,TA) and SB[FB,TB).
   Both ranges have the same character length.  The byte suffix is
   rounded up to a character boundary, and the character count is taken
   from SA; the identical suffix bytes make the count valid for SB.  */
static ptrdiff_t
rope_suffix_chars (Lisp_Object sa, ptrdiff_t fa, ptrdiff_t ta,
		   Lisp_Object sb, ptrdiff_t fb, ptrdiff_t tb)
{
  bool mb = STRING_MULTIBYTE (sa);
  if (mb != STRING_MULTIBYTE (sb))
    return 0;
  ptrdiff_t ba = mb ? string_char_to_byte (sa, fa) : fa;
  ptrdiff_t ea = mb ? string_char_to_byte (sa, ta) : ta;
  ptrdiff_t bb = mb ? string_char_to_byte (sb, fb) : fb;
  ptrdiff_t eb = mb ? string_char_to_byte (sb, tb) : tb;
  ptrdiff_t n = min (ea - ba, eb - bb);
  const unsigned char *pa = SDATA (sa), *pb = SDATA (sb);
  ptrdiff_t i = 0;
  while (i < n && pa[ea - 1 - i] == pb[eb - 1 - i])
    i++;
  if (!mb)
    return i;
  ptrdiff_t start = ea - i;
  while (start < ea && !CHAR_HEAD_P (pa[start]))
    start++;
  return ta - string_byte_to_char (sa, start);
}

/* Common prefix of two leaf arrays, skipping leaves that are the same
   string object.  */
static ptrdiff_t
rope_leaves_prefix (Lisp_Object *la, ptrdiff_t na,
		    Lisp_Object *lb, ptrdiff_t nb)
{
  ptrdiff_t ia = 0, ib = 0, offa = 0, offb = 0, prefix = 0;
  while (ia < na && ib < nb)
    {
      Lisp_Object sa = la[ia], sb = lb[ib];
      ptrdiff_t ca = SCHARS (sa), cb = SCHARS (sb);
      if (BASE_EQ (sa, sb) && offa == 0 && offb == 0)
	{
	  prefix += ca;
	  ia++;
	  ib++;
	  continue;
	}
      ptrdiff_t m = min (ca - offa, cb - offb);
      ptrdiff_t d = rope_prefix_chars (sa, offa, offa + m,
				       sb, offb, offb + m);
      prefix += d;
      if (d < m)
	return prefix;
      offa += m;
      offb += m;
      if (offa == ca)
	{
	  ia++;
	  offa = 0;
	}
      if (offb == cb)
	{
	  ib++;
	  offb = 0;
	}
    }
  return prefix;
}

/* Common suffix of two leaf arrays, scanning from the end.  */
static ptrdiff_t
rope_leaves_suffix (Lisp_Object *la, ptrdiff_t na,
		    Lisp_Object *lb, ptrdiff_t nb)
{
  ptrdiff_t ia = na - 1, ib = nb - 1, rema = 0, remb = 0, suffix = 0;
  if (ia >= 0)
    rema = SCHARS (la[ia]);
  if (ib >= 0)
    remb = SCHARS (lb[ib]);
  while (ia >= 0 && ib >= 0)
    {
      Lisp_Object sa = la[ia], sb = lb[ib];
      if (BASE_EQ (sa, sb)
	  && rema == SCHARS (sa) && remb == SCHARS (sb))
	{
	  suffix += rema;
	  ia--;
	  ib--;
	  rema = ia >= 0 ? SCHARS (la[ia]) : 0;
	  remb = ib >= 0 ? SCHARS (lb[ib]) : 0;
	  continue;
	}
      ptrdiff_t m = min (rema, remb);
      ptrdiff_t d = rope_suffix_chars (sa, rema - m, rema,
				       sb, remb - m, remb);
      suffix += d;
      if (d < m)
	return suffix;
      rema -= m;
      remb -= m;
      if (rema == 0)
	{
	  ia--;
	  rema = ia >= 0 ? SCHARS (la[ia]) : 0;
	}
      if (remb == 0)
	{
	  ib--;
	  remb = ib >= 0 ? SCHARS (lb[ib]) : 0;
	}
    }
  return suffix;
}

/* One replacement in the bounded multi-hunk diff.  The offsets are
   0-based characters in the old text; NEXT links the live hunks in
   ascending order.  */
struct rope_hunk
{
  ptrdiff_t old_beg, old_end, new_beg, new_end;
  ptrdiff_t next;
};

/* Open-addressed map from a shared leaf object to its new start.  */
struct rope_anchor
{
  Lisp_Object key;
  ptrdiff_t start;
};

/* Adjacent hunks with the smallest unchanged gap are merged first when
   the raw diff has more hunks than the caller's limit.  */
struct rope_merge
{
  ptrdiff_t gap;
  ptrdiff_t index;
};

static uintptr_t
rope_object_hash (Lisp_Object obj)
{
  /* Object identity, not text: only leaves shared by both ropes are
     anchors, so hashing the tagged word is enough.  The shifts stay
     below 32 bits so this also works on 32-bit builds.  */
  uintptr_t w = (uintptr_t) XLI (obj);
  w ^= w >> 17;
  w *= (uintptr_t) 0x9e3779b1u;
  w ^= w >> 11;
  return w;
}

static void
rope_anchor_insert (struct rope_anchor *table, ptrdiff_t size,
		    Lisp_Object key, ptrdiff_t start)
{
  ptrdiff_t i = rope_object_hash (key) & (size - 1);
  while (!NILP (table[i].key))
    i = (i + 1) & (size - 1);
  table[i].key = key;
  table[i].start = start;
}

static bool
rope_anchor_lookup (struct rope_anchor *table, ptrdiff_t size,
		    Lisp_Object key, ptrdiff_t *start)
{
  ptrdiff_t i = rope_object_hash (key) & (size - 1);
  while (!NILP (table[i].key))
    {
      if (BASE_EQ (table[i].key, key))
	{
	  *start = table[i].start;
	  return true;
	}
      i = (i + 1) & (size - 1);
    }
  return false;
}

static bool
rope_merge_less (const struct rope_merge *a, const struct rope_merge *b)
{
  if (a->gap != b->gap)
    return a->gap < b->gap;
  return a->index < b->index;
}

static void
rope_merge_push (struct rope_merge *heap, ptrdiff_t *n,
		 ptrdiff_t gap, ptrdiff_t index)
{
  ptrdiff_t i = (*n)++;
  heap[i].gap = gap;
  heap[i].index = index;
  while (i > 0)
    {
      ptrdiff_t parent = (i - 1) / 2;
      if (!rope_merge_less (&heap[i], &heap[parent]))
	break;
      struct rope_merge tmp = heap[i];
      heap[i] = heap[parent];
      heap[parent] = tmp;
      i = parent;
    }
}

static struct rope_merge
rope_merge_pop (struct rope_merge *heap, ptrdiff_t *n)
{
  struct rope_merge top = heap[0];
  heap[0] = heap[--(*n)];
  ptrdiff_t i = 0;
  for (;;)
    {
      ptrdiff_t left = 2 * i + 1, right = left + 1, best = i;
      if (left < *n && rope_merge_less (&heap[left], &heap[best]))
	best = left;
      if (right < *n && rope_merge_less (&heap[right], &heap[best]))
	best = right;
      if (best == i)
	break;
      struct rope_merge tmp = heap[i];
      heap[i] = heap[best];
      heap[best] = tmp;
      i = best;
    }
  return top;
}

static void
rope_add_hunk (struct rope_hunk *hunks, ptrdiff_t *n,
	       ptrdiff_t old_beg, ptrdiff_t old_end,
	       ptrdiff_t new_beg, ptrdiff_t new_end)
{
  if (old_beg == old_end && new_beg == new_end)
    return;
  ptrdiff_t i = (*n)++;
  hunks[i].old_beg = old_beg;
  hunks[i].old_end = old_end;
  hunks[i].new_beg = new_beg;
  hunks[i].new_end = new_end;
  hunks[i].next = -1;
  if (i > 0)
    hunks[i - 1].next = i;
}

/* Return up to LIMIT hunks describing the change from RA to RB, or nil
   when the texts are equal.  SAME_MB is false when the two snapshots
   use different byte representations, in which case the change is
   replaced wholesale.  MB selects the replacement's representation.
   Leaves shared by identity are anchors, so the scan is O(leaves) and
   only the gaps between anchors are materialized.  */
static Lisp_Object
rope_diff_hunks (Lisp_Object ra, Lisp_Object rb, bool same_mb, bool mb,
		 ptrdiff_t limit)
{
  ptrdiff_t ca = rope_chars (ra), cb = rope_chars (rb);
  if (BASE_EQ (ra, rb) || (ca == 0 && cb == 0))
    return Qnil;

  struct rope_hunk *hunks;
  ptrdiff_t nh = 0;

  if (!same_mb)
    {
      nh = 0;
      hunks = xnmalloc (2, sizeof *hunks);
      rope_add_hunk (hunks, &nh, 0, ca, 0, cb);
    }
  else
    {
      ptrdiff_t na = rope_leaf_count (ra), nb = rope_leaf_count (rb);
      Lisp_Object *la = xnmalloc (na + 1, sizeof *la);
      Lisp_Object *lb = xnmalloc (nb + 1, sizeof *lb);
      ptrdiff_t nla = 0, nlb = 0;
      rope_collect_leaves (ra, la, &nla);
      rope_collect_leaves (rb, lb, &nlb);

      ptrdiff_t *sa = xnmalloc (nla + 1, sizeof *sa);
      ptrdiff_t *sb = xnmalloc (nlb + 1, sizeof *sb);
      sa[0] = 0;
      for (ptrdiff_t i = 0; i < nla; i++)
	sa[i + 1] = sa[i] + SCHARS (la[i]);
      sb[0] = 0;
      for (ptrdiff_t i = 0; i < nlb; i++)
	sb[i + 1] = sb[i] + SCHARS (lb[i]);
      eassert (sa[nla] == ca && sb[nlb] == cb);

      ptrdiff_t prefix = rope_leaves_prefix (la, nla, lb, nlb);
      ptrdiff_t suffix = rope_leaves_suffix (la, nla, lb, nlb);
      eassert (prefix <= min (ca, cb));
      ptrdiff_t room = min (ca, cb) - prefix;
      if (suffix > room)
	suffix = room;
      ptrdiff_t beg = prefix;
      ptrdiff_t old_end = ca - suffix;
      ptrdiff_t new_end = cb - suffix;
      if (old_end < beg)
	old_end = beg;
      if (new_end < beg)
	new_end = beg;

      hunks = xnmalloc (min (nla, nlb) + 2, sizeof *hunks);
      if (beg < old_end || beg < new_end)
	{
	  /* Index new leaves fully inside the middle by object.  A
	     leaf that was rebuilt with identical text but is not the
	     same object is simply not an anchor; that makes the hunk
	     larger, never wrong.  */
	  ptrdiff_t anchors = 0;
	  for (ptrdiff_t i = 0; i < nlb; i++)
	    if (sb[i] >= beg && sb[i + 1] <= new_end)
	      anchors++;
	  struct rope_anchor *table = NULL;
	  ptrdiff_t tsize = 0;
	  if (anchors > 0)
	    {
	      tsize = 1;
	      while (tsize < 2 * anchors)
		tsize <<= 1;
	      table = xnmalloc (tsize, sizeof *table);
	      for (ptrdiff_t i = 0; i < tsize; i++)
		table[i].key = Qnil;
	      for (ptrdiff_t i = 0; i < nlb; i++)
		if (sb[i] >= beg && sb[i + 1] <= new_end)
		  rope_anchor_insert (table, tsize, lb[i], sb[i]);
	    }

	  ptrdiff_t old_cur = beg, new_cur = beg;
	  for (ptrdiff_t i = 0; i < nla; i++)
	    {
	      if (sa[i] < beg || sa[i + 1] > old_end)
		continue;
	      ptrdiff_t start;
	      if (!table
		  || !rope_anchor_lookup (table, tsize, la[i], &start))
		continue;
	      if (start < new_cur || sa[i] < old_cur)
		continue;
	      if (sa[i] > old_cur || start > new_cur)
		rope_add_hunk (hunks, &nh, old_cur, sa[i], new_cur, start);
	      old_cur = sa[i + 1];
	      new_cur = start + (sa[i + 1] - sa[i]);
	    }
	  if (old_cur < old_end || new_cur < new_end)
	    rope_add_hunk (hunks, &nh, old_cur, old_end, new_cur, new_end);

	  if (table)
	    xfree (table);
	}

      xfree (sa);
      xfree (sb);
      xfree (la);
      xfree (lb);
    }

  /* Merge the closest neighbours until at most LIMIT hunks remain.
     The text between two hunks is anchored (equal in old and new), so
     extending a hunk across it is valid.  */
  if (nh > limit)
    {
      ptrdiff_t heap_n = 0;
      struct rope_merge *heap = xnmalloc (2 * nh + 1, sizeof *heap);
      for (ptrdiff_t i = 0; i + 1 < nh; i++)
	{
	  ptrdiff_t gap = hunks[i + 1].new_beg - hunks[i].new_end;
	  eassert (gap >= 0);
	  rope_merge_push (heap, &heap_n, gap, i);
	}
      while (nh > limit && heap_n > 0)
	{
	  struct rope_merge item = rope_merge_pop (heap, &heap_n);
	  ptrdiff_t i = item.index, j = hunks[i].next;
	  if (hunks[i].next == -2 || j < 0 || hunks[j].next == -2)
	    continue;
	  if (item.gap != hunks[j].new_beg - hunks[i].new_end)
	    continue;
	  hunks[i].old_end = hunks[j].old_end;
	  hunks[i].new_end = hunks[j].new_end;
	  hunks[i].next = hunks[j].next;
	  hunks[j].next = -2;
	  nh--;
	  if (hunks[i].next >= 0)
	    {
	      ptrdiff_t k = hunks[i].next;
	      ptrdiff_t gap = hunks[k].new_beg - hunks[i].new_end;
	      eassert (gap >= 0);
	      rope_merge_push (heap, &heap_n, gap, i);
	    }
	}
      xfree (heap);
    }

  Lisp_Object result = Qnil;
  if (nh > 0)
    for (ptrdiff_t i = 0; i >= 0; i = hunks[i].next)
      {
	Lisp_Object replacement
	  = rope_substring (rb, hunks[i].new_beg, hunks[i].new_end, mb);
	Lisp_Object hunk = make_uninit_vector (3);
	ASET (hunk, 0, make_fixnum (hunks[i].old_beg));
	ASET (hunk, 1, make_fixnum (hunks[i].old_end));
	ASET (hunk, 2, replacement);
	result = Fcons (hunk, result);
      }
  xfree (hunks);
  return Fnreverse (result);
}

/* Section 91: forward declaration (definition below).  */
extern Lisp_Object Fbuffer_snapshot_fork (Lisp_Object);

DEFUN ("buffer-snapshot", Fbuffer_snapshot, Sbuffer_snapshot, 0, 1, 0,
       doc: /* Return an immutable snapshot of BUFFER's text.
BUFFER defaults to the current buffer.  The snapshot is an opaque
`buffer-snapshot' object; use `buffer-snapshot-text' for the text,
`buffer-snapshot-buffer', `buffer-snapshot-modiff',
`buffer-snapshot-multibyte', `buffer-snapshot-chars',
`buffer-snapshot-bytes' and `buffer-snapshot-newlines' for its
properties, `buffer-snapshot-diff' or `buffer-snapshot-diff-hunks' for
the change to another snapshot, and `buffer-snapshot-valid-p' to test
optimistic validity.
The snapshot ignores narrowing.  If BUFFER has a published
snapshot root recorded (see `set-buffer-published-snapshot'),
a fork of that root is returned instead of the live text.

Taking the snapshot is O(1) once the buffer's rope exists (the first
snapshot after a change that bypassed the modification hooks rebuilds
it).  */)
  (Lisp_Object buffer)
{
  struct buffer *b = decode_buffer (buffer);
  if (!NILP (b->published_snap_))
    return Fbuffer_snapshot_fork (b->published_snap_);
  Lisp_Object root = buffer_rope_sync (b);
  struct Lisp_Buffer_Snapshot *snap
    = ALLOCATE_PSEUDOVECTOR (struct Lisp_Buffer_Snapshot, newlines,
			     PVEC_BUFFER_SNAPSHOT);
  snap->buffer = BUFFERP (buffer) ? buffer : Fcurrent_buffer ();
  snap->rope = root;
  snap->modiff = modiff_to_integer (b->text->chars_modiff);
  snap->multibyte = NILP (BVAR (b, enable_multibyte_characters)) ? Qnil : Qt;
  snap->newlines = make_fixnum (rope_lines (root));
  Lisp_Object result;
  XSETBUFFER_SNAPSHOT (result, snap);
  return result;
}

DEFUN ("buffer-snapshot-p", Fbuffer_snapshot_p, Sbuffer_snapshot_p,
       1, 1, 0,
       doc: /* Return non-nil if OBJECT is a buffer snapshot.  */)
  (Lisp_Object object)
{
  return BUFFER_SNAPSHOT_P (object) ? Qt : Qnil;
}

DEFUN ("buffer-snapshot-buffer", Fbuffer_snapshot_buffer,
       Sbuffer_snapshot_buffer, 1, 1, 0,
       doc: /* Return the buffer SNAPSHOT was taken from.
The buffer may have been killed; the snapshot text is still readable.  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  return XBUFFER_SNAPSHOT (snapshot)->buffer;
}

DEFUN ("buffer-snapshot-modiff", Fbuffer_snapshot_modiff,
       Sbuffer_snapshot_modiff, 1, 1, 0,
       doc: /* Return SNAPSHOT's character-change tick at capture.  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  return XBUFFER_SNAPSHOT (snapshot)->modiff;
}

DEFUN ("buffer-snapshot-multibyte", Fbuffer_snapshot_multibyte,
       Sbuffer_snapshot_multibyte, 1, 1, 0,
       doc: /* Return non-nil if SNAPSHOT's buffer was multibyte at capture.  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  return XBUFFER_SNAPSHOT (snapshot)->multibyte;
}

DEFUN ("buffer-snapshot-chars", Fbuffer_snapshot_chars,
       Sbuffer_snapshot_chars, 1, 1, 0,
       doc: /* Return the number of characters in SNAPSHOT.
This reads a count stored in the immutable rope, so it is O(1).  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  return make_fixnum (rope_chars (XBUFFER_SNAPSHOT (snapshot)->rope));
}

DEFUN ("buffer-snapshot-bytes", Fbuffer_snapshot_bytes,
       Sbuffer_snapshot_bytes, 1, 1, 0,
       doc: /* Return the number of bytes in SNAPSHOT.
This reads a count stored in the immutable rope, so it is O(1).  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  return make_fixnum (rope_bytes (XBUFFER_SNAPSHOT (snapshot)->rope));
}

DEFUN ("buffer-snapshot-newlines", Fbuffer_snapshot_newlines,
       Sbuffer_snapshot_newlines, 1, 1, 0,
       doc: /* Return the number of newline characters in SNAPSHOT.
This counts `\\n' characters, not logical lines: a final line without a
trailing newline is not counted, so it is one less than
`line-number-at-pos' at the end of such a buffer.  The count is cached
in the immutable rope, so this is O(1) once the rope exists.  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  return XBUFFER_SNAPSHOT (snapshot)->newlines;
}

DEFUN ("buffer-snapshot-text", Fbuffer_snapshot_text,
       Sbuffer_snapshot_text, 1, 1, 0,
       doc: /* Return SNAPSHOT's text as a flat string.
This copies the immutable rope; it does not touch the buffer.  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  struct Lisp_Buffer_Snapshot *snap = XBUFFER_SNAPSHOT (snapshot);

  Lisp_Object root = snap->rope;
  bool mb = !NILP (snap->multibyte);
  ptrdiff_t chars = rope_chars (root);
  ptrdiff_t bytes = rope_bytes (root);
  Lisp_Object text = (mb ? make_uninit_multibyte_string (chars, bytes)
		     : make_uninit_string (bytes));
  unsigned char *p = SDATA (text);
  rope_write_bytes (root, &p);
  eassert (p == SDATA (text) + bytes);
  return text;
}

DEFUN ("buffer-snapshot-substring", Fbuffer_snapshot_substring,
       Sbuffer_snapshot_substring, 3, 3, 0,
       doc: /* Return characters [FROM,TO) of SNAPSHOT as a string.
FROM and TO are 0-based character offsets and TO is exclusive.  The
result uses SNAPSHOT's multibyteness.  Signal `args-out-of-range' if the
range is not within the snapshot text.  This copies only the requested
range from the immutable rope, not the whole text.  */)
  (Lisp_Object snapshot, Lisp_Object from, Lisp_Object to)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  CHECK_FIXNUM (from);
  CHECK_FIXNUM (to);
  struct Lisp_Buffer_Snapshot *snap = XBUFFER_SNAPSHOT (snapshot);
  ptrdiff_t a = XFIXNUM (from), b = XFIXNUM (to);
  ptrdiff_t n = rope_chars (snap->rope);
  if (! (0 <= a && a <= b && b <= n))
    args_out_of_range (from, to);
  return rope_substring (snap->rope, a, b, !NILP (snap->multibyte));
}

/* Section 293 (M1a prototype): return the character at 0-based
   byte offset BYTEPOS in the current buffer's rope-mirror text.
   BYTEPOS must be at a char boundary; signal
   `args-out-of-range' outside [0, rope bytes).  The rope mirror
   is maintained incrementally on every edit (section 210), so
   this reads the same text as the gap buffer without touching
   it -- the read path a future main-storage rope would expose
   to the class-A sites of section 292.  */
DEFUN ("crdt--rope-char-at", Fcrdt__rope_char_at, Scrdt__rope_char_at,
       1, 1, 0,
       doc: /* Return character at 0-based byte offset BYTEPOS.  */)
  (Lisp_Object bytepos)
{
  CHECK_FIXNUM (bytepos);
  /* buffer_rope_sync builds the mirror on first use and returns
     the incrementally maintained root afterwards (section 210);
     the raw text->rope field is nil until then.  */
  Lisp_Object root = buffer_rope_sync (current_buffer);
  ptrdiff_t n = XFIXNUM (bytepos);
  ptrdiff_t total = rope_bytes (root);
  if (! (0 <= n && n < total))
    args_out_of_range (bytepos, make_fixnum (total));
  return make_fixnum (rope_char_at_byte (root, n));
}

/* Section 295 (M1b prototype): return the current buffer's text
   in [FROM,TO) as a fresh string, FROM/TO 0-based byte offsets
   at char boundaries, copied out of the rope mirror.  This is
   the copy-out path for section 292 class-C sites (span handed
   to one callee): a callee needing contiguous bytes gets this
   string's SDATA, at one copy; the zero-copy leaf-local borrow
   is a later optimization.  Signal `args-out-of-range' outside
   [0, rope bytes].  */
DEFUN ("crdt--rope-substring-bytes", Fcrdt__rope_substring_bytes,
       Scrdt__rope_substring_bytes, 2, 2, 0,
       doc: /* Return text in byte range [FROM,TO) as a string.  */)
  (Lisp_Object from, Lisp_Object to)
{
  CHECK_FIXNUM (from);
  CHECK_FIXNUM (to);
  Lisp_Object root = buffer_rope_sync (current_buffer);
  ptrdiff_t a = XFIXNUM (from), b = XFIXNUM (to);
  ptrdiff_t total = rope_bytes (root);
  if (! (0 <= a && a <= b && b <= total))
    args_out_of_range (from, to);
  bool mb = !NILP (BVAR (current_buffer, enable_multibyte_characters));
  return rope_substring (root, rope_byte_to_char (root, a),
			 rope_byte_to_char (root, b), mb);
}

/* Section 297 (M1c prototype): like crdt--rope-substring-bytes
   but materialized char-by-char through crdt_rope_biter --
   the walk class-D sites (search/coding/indent loops) would
   drive this iterator instead of a gap pointer pair.  Same
   bounds contract.  */
DEFUN ("crdt--rope-iter-substring", Fcrdt__rope_iter_substring,
       Scrdt__rope_iter_substring, 2, 2, 0,
       doc: /* Return text in byte range [FROM,TO) via rope iterator.  */)
  (Lisp_Object from, Lisp_Object to)
{
  CHECK_FIXNUM (from);
  CHECK_FIXNUM (to);
  Lisp_Object root = buffer_rope_sync (current_buffer);
  ptrdiff_t a = XFIXNUM (from), b = XFIXNUM (to);
  ptrdiff_t total = rope_bytes (root);
  if (! (0 <= a && a <= b && b <= total))
    args_out_of_range (from, to);
  bool mb = !NILP (BVAR (current_buffer, enable_multibyte_characters));
  ptrdiff_t nbytes = b - a;
  if (nbytes == 0)
    return mb ? make_uninit_multibyte_string (0, 0) : make_string ("", 0);
  unsigned char *buf = xmalloc (nbytes);
  crdt_rope_biter it = { .root = root, .total = total };
  crdt_rope_biter_seek (&it, a);
  ptrdiff_t used = 0, nchars = 0;
  int ch;
  while (it.bytepos < b)
    {
      ch = crdt_rope_biter_next (&it);
      eassert (ch >= 0);
      nchars++;
    }
  (void) ch;
  /* Second pass: copy each char's bytes out of its leaf.  */
  crdt_rope_biter_seek (&it, a);
  while (it.bytepos < b)
    {
      ptrdiff_t before = it.bytepos;
      ch = crdt_rope_biter_next (&it);
      eassert (ch >= 0);
      ptrdiff_t len = it.bytepos - before;
      memcpy (buf + used, SDATA (it.leaf) + (before - it.leaf_start), len);
      used += len;
    }
  eassert (used == nbytes);
  Lisp_Object result = mb ? make_multibyte_string ((char *) buf, nchars, nbytes)
    : make_string ((char *) buf, nbytes);
  xfree (buf);
  return result;
}

/* Section 301 (M1d-E prototype): like crdt--rope-iter-substring
   but walks backward with crdt_rope_biter_prev from TO to
   FROM.  Same bounds contract.  */
DEFUN ("crdt--rope-iter-prev-substring", Fcrdt__rope_iter_prev_substring,
       Scrdt__rope_iter_prev_substring, 2, 2, 0,
       doc: /* Return text in byte range [FROM,TO) via backward iterator.  */)
  (Lisp_Object from, Lisp_Object to)
{
  CHECK_FIXNUM (from);
  CHECK_FIXNUM (to);
  Lisp_Object root = buffer_rope_sync (current_buffer);
  ptrdiff_t a = XFIXNUM (from), b = XFIXNUM (to);
  ptrdiff_t total = rope_bytes (root);
  if (! (0 <= a && a <= b && b <= total))
    args_out_of_range (from, to);
  bool mb = !NILP (BVAR (current_buffer, enable_multibyte_characters));
  ptrdiff_t nbytes = b - a;
  if (nbytes == 0)
    return mb ? make_uninit_multibyte_string (0, 0) : make_string ("", 0);
  unsigned char *buf = xmalloc (nbytes);
  crdt_rope_biter it = { .root = root, .total = total };
  ptrdiff_t nchars = 0;
  crdt_rope_biter_seek (&it, b);
  while (it.bytepos > a)
    {
      int ch = crdt_rope_biter_prev (&it);
      eassert (ch >= 0);
      nchars++;
    }
  crdt_rope_biter_seek (&it, b);
  while (it.bytepos > a)
    {
      ptrdiff_t end = it.bytepos;
      int ch = crdt_rope_biter_prev (&it);
      eassert (ch >= 0);
      ptrdiff_t len = end - it.bytepos;
      memcpy (buf + (it.bytepos - a),
	      SDATA (it.leaf) + (it.bytepos - it.leaf_start), len);
    }
  Lisp_Object result = mb ? make_multibyte_string ((char *) buf, nchars, nbytes)
    : make_string ((char *) buf, nbytes);
  xfree (buf);
  return result;
}

DEFUN ("buffer-snapshot-diff", Fbuffer_snapshot_diff,
       Sbuffer_snapshot_diff, 2, 2, 0,
       doc: /* Return the text difference from OLD to NEW.
The result is nil when OLD and NEW have the same text, otherwise a
vector [BEG END REPLACEMENT]: delete characters [BEG,END) from OLD's
text and insert REPLACEMENT at BEG.  BEG and END are 0-based character
offsets into OLD, and REPLACEMENT is a fresh string using NEW's
multibyteness.

The difference is one contiguous span: the common prefix and suffix of
the two texts are found first, so several disjoint edits between the
snapshots produce one span from the first to the last edit.  Unchanged
rope subtrees are shared objects and are skipped by identity: finding
the span walks one pointer per leaf (about 4096 characters each) and
compares no unchanged bytes, then only the changed characters are
materialized into REPLACEMENT.  A single edit therefore costs
O(leaves + changed characters) with a small constant, instead of
O(text) byte copying.  Use `buffer-snapshot-diff-hunks' when the
change may consist of several distant edits and a bounded list of
smaller replacements is preferable.  */)
  (Lisp_Object old, Lisp_Object new)
{
  CHECK_BUFFER_SNAPSHOT (old);
  CHECK_BUFFER_SNAPSHOT (new);
  struct Lisp_Buffer_Snapshot *o = XBUFFER_SNAPSHOT (old);
  struct Lisp_Buffer_Snapshot *n = XBUFFER_SNAPSHOT (new);
  Lisp_Object ra = o->rope, rb = n->rope;
  ptrdiff_t ca = rope_chars (ra), cb = rope_chars (rb);
  ptrdiff_t beg, old_end, new_end;

  if (BASE_EQ (ra, rb) || (ca == 0 && cb == 0))
    return Qnil;

  bool mb = !NILP (n->multibyte);

  if (!EQ (o->multibyte, n->multibyte))
    {
      /* The byte representation changed under the text; replace it
	 wholesale rather than trying to align characters.  */
      beg = 0;
      old_end = ca;
      new_end = cb;
    }
  else
    {
      ptrdiff_t na = rope_leaf_count (ra), nb = rope_leaf_count (rb);
      Lisp_Object *la = xnmalloc (na, sizeof *la);
      Lisp_Object *lb = xnmalloc (nb, sizeof *lb);
      ptrdiff_t nla = 0, nlb = 0;
      rope_collect_leaves (ra, la, &nla);
      rope_collect_leaves (rb, lb, &nlb);
      ptrdiff_t prefix = rope_leaves_prefix (la, nla, lb, nlb);
      ptrdiff_t suffix = rope_leaves_suffix (la, nla, lb, nlb);
      xfree (la);
      xfree (lb);

      eassert (prefix <= min (ca, cb));
      ptrdiff_t limit = min (ca, cb) - prefix;
      if (suffix > limit)
	suffix = limit;
      beg = prefix;
      old_end = ca - suffix;
      new_end = cb - suffix;
      if (old_end < beg)
	old_end = beg;
      if (new_end < beg)
	new_end = beg;
      if (old_end == beg && new_end == beg)
	return Qnil;
    }

  Lisp_Object replacement = rope_substring (rb, beg, new_end, mb);
  Lisp_Object result = make_uninit_vector (3);
  ASET (result, 0, make_fixnum (beg));
  ASET (result, 1, make_fixnum (old_end));
  ASET (result, 2, replacement);
  return result;
}

DEFUN ("buffer-snapshot-diff-hunks", Fbuffer_snapshot_diff_hunks,
       Sbuffer_snapshot_diff_hunks, 2, 3, 0,
       doc: /* Return text differences from OLD to NEW as at most LIMIT hunks.
Each hunk is a vector [BEG END REPLACEMENT] with the same meaning as
`buffer-snapshot-diff': delete characters [BEG,END) from OLD's text and
insert REPLACEMENT at BEG.  BEG and END are 0-based character offsets
into OLD, not into the text produced by earlier hunks, and the hunks
are returned in ascending order.  When applying them, add the sum of
\(length(REPLACEMENT) - (END - BEG)) of all preceding hunks to each BEG
and END.

LIMIT defaults to 16 and must be positive.  If the change has more
disjoint hunks than LIMIT, the adjacent hunks separated by the shortest
unchanged runs are merged until LIMIT remain; a merged hunk includes
the unchanged text between its parts.  A change of the multibyte
representation is always one hunk covering all of OLD.

The scan anchors on leaf strings that both snapshots share and skips
them by identity, so it costs O(leaves) plus the changed characters,
not O(text).  It returns nil when the texts are equal.  Property-only
changes do not change the text and yield nil.  */)
  (Lisp_Object old, Lisp_Object new, Lisp_Object limit)
{
  CHECK_BUFFER_SNAPSHOT (old);
  CHECK_BUFFER_SNAPSHOT (new);
  ptrdiff_t lim = 16;
  if (!NILP (limit))
    {
      CHECK_FIXNUM (limit);
      lim = XFIXNUM (limit);
      if (lim < 1)
	args_out_of_range (limit, limit);
    }
  struct Lisp_Buffer_Snapshot *o = XBUFFER_SNAPSHOT (old);
  struct Lisp_Buffer_Snapshot *n = XBUFFER_SNAPSHOT (new);
  return rope_diff_hunks (o->rope, n->rope,
			  EQ (o->multibyte, n->multibyte),
			  !NILP (n->multibyte), lim);
}

/* Build a snapshot object over an existing rope root, inheriting the
   provenance fields of BASE.  Used by the fork APIs below.  */
static Lisp_Object
make_snapshot_from (Lisp_Object base, Lisp_Object rope)
{
  struct Lisp_Buffer_Snapshot *bsnap = XBUFFER_SNAPSHOT (base);
  struct Lisp_Buffer_Snapshot *snap
    = ALLOCATE_PSEUDOVECTOR (struct Lisp_Buffer_Snapshot, newlines,
			     PVEC_BUFFER_SNAPSHOT);
  snap->buffer = bsnap->buffer;
  snap->rope = rope;
  snap->modiff = bsnap->modiff;
  snap->multibyte = bsnap->multibyte;
  snap->newlines = make_fixnum (rope_lines (rope));
  Lisp_Object result;
  XSETBUFFER_SNAPSHOT (result, snap);
  return result;
}

DEFUN ("buffer-snapshot-fork", Fbuffer_snapshot_fork,
       Sbuffer_snapshot_fork, 1, 1, 0,
       doc: /* Return a branch of SNAPSHOT sharing its rope root.
The fork is a new snapshot object with the same text, buffer and
modiff; edits to the fork are made with `buffer-snapshot-replace'
and leave SNAPSHOT (and the live buffer) untouched.  Forking is
O(1).  This is the branch primitive for speculative multi-buffer
transactions (WORKER_VM.md sections 44-45).  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  return make_snapshot_from (snapshot, XBUFFER_SNAPSHOT (snapshot)->rope);
}


/* Core of `buffer-snapshot-replace' without the argument checks:
   caller guarantees BEG/END in range and REPLACEMENT fits.  */
static Lisp_Object
crdt_snapshot_replace (Lisp_Object snapshot, ptrdiff_t b, ptrdiff_t e,
		       Lisp_Object replacement)
{
  struct Lisp_Buffer_Snapshot *snap = XBUFFER_SNAPSHOT (snapshot);
  Lisp_Object left, rest, mid, right;
  rope_split (snap->rope, b, &left, &rest);
  rope_split (rest, e - b, &mid, &right);
  Lisp_Object piece = SCHARS (replacement) == 0 ? Qnil : replacement;
  Lisp_Object root = rope_join (rope_join (left, piece), right);
  return make_snapshot_from (snapshot, root);
}

/* Section 94: forward declaration (definition below).  */
static void crdt_check_capability (const char *capname);

/* Section 418 (M2.2 rope-primary direction): apply SNAPSHOT's text to the
   current buffer.  The edit hunks are computed between the buffer's
   rope mirror and the snapshot's immutable rope -- the rope is the
   source of the change -- and each hunk is applied through replace_range,
   so before/after-change hooks run and the mirror follows the engine.  */
DEFUN ("crdt--apply-snapshot", Fapply_snapshot, Sapply_snapshot, 1, 1, 0,
       doc: /* Replace this buffer's text with SNAPSHOT's text.
The edit is derived from the immutable rope (diff hunks between the
buffer's mirror and SNAPSHOT) and applied through the insdel engine, so
change hooks run and the mirror is maintained.  The buffer must not be
narrowed.  Return the number of hunks applied.  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  if (BEGV != BEG || ZV != Z)
    error ("crdt--apply-snapshot: buffer must not be narrowed");
  struct Lisp_Buffer_Snapshot *snap = XBUFFER_SNAPSHOT (snapshot);
  bool buf_mb = !NILP (BVAR (current_buffer, enable_multibyte_characters));
  bool snap_mb = !NILP (snap->multibyte);
  Lisp_Object cur = buffer_rope_sync (current_buffer);
  Lisp_Object hunks = rope_diff_hunks (cur, snap->rope, buf_mb == snap_mb,
				      snap_mb, 16);
  ptrdiff_t delta = 0;
  ptrdiff_t applied = 0;

  for (Lisp_Object tail = hunks; CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object h = XCAR (tail);
      ptrdiff_t obeg = XFIXNUM (AREF (h, 0));
      ptrdiff_t oend = XFIXNUM (AREF (h, 1));
      Lisp_Object repl = AREF (h, 2);

      replace_range (BEG + obeg + delta, BEG + oend + delta, repl,
		     true, false, true);
      delta += SCHARS (repl) - (oend - obeg);
      applied++;
    }
  return make_fixnum (applied);
}

DEFUN ("buffer-snapshot-replace", Fbuffer_snapshot_replace,
       Sbuffer_snapshot_replace, 4, 4, 0,
       doc: /* Return a branch of SNAPSHOT with one range replaced.
Delete characters [BEG,END) of SNAPSHOT's text (0-based character
offsets, as in `buffer-snapshot-diff-hunks') and insert REPLACEMENT
there.  The result is a new snapshot whose rope shares every
unchanged subtree with SNAPSHOT by identity, so a subsequent
`buffer-snapshot-diff-hunks' from SNAPSHOT to the result anchors on
the untouched leaves and reports only the edited ranges (plus
merged seam leaves).  SNAPSHOT itself is unchanged.  REPLACEMENT
must be a string with the snapshot's multibyteness.  */)
  (Lisp_Object snapshot, Lisp_Object beg, Lisp_Object end,
   Lisp_Object replacement)
{
  crdt_check_capability ("publish");
  CHECK_BUFFER_SNAPSHOT (snapshot);
  CHECK_FIXNUM (beg);
  CHECK_FIXNUM (end);
  CHECK_STRING (replacement);
  struct Lisp_Buffer_Snapshot *snap = XBUFFER_SNAPSHOT (snapshot);
  ptrdiff_t b = XFIXNUM (beg);
  ptrdiff_t e = XFIXNUM (end);
  ptrdiff_t chars = rope_chars (snap->rope);
  if (b < 0 || e < b || e > chars)
    args_out_of_range (beg, end);
  /* REPLACEMENT must fit the snapshot's multibyteness; pure-ASCII
     text converts freely in either direction.  A character >= 128
     has all its bytes >= 128 in multibyte encoding, so a byte scan
     decides ASCII-ness for both representations.  */
  if ((STRING_MULTIBYTE (replacement) != 0) != !NILP (snap->multibyte))
    {
      bool ascii = true;
      for (ptrdiff_t i = 0; i < SBYTES (replacement); i++)
	if ((unsigned char) SDATA (replacement)[i] >= 128)
	  { ascii = false; break; }
      if (!ascii)
	wrong_type_argument (Qstring, replacement);
      if (STRING_MULTIBYTE (replacement))
	{
	  Lisp_Object t = make_uninit_string (SBYTES (replacement));
	  memcpy (SDATA (t), SDATA (replacement), SBYTES (replacement));
	  replacement = t;
	}
      else
	replacement = make_multibyte_string (SDATA (replacement),
					     SBYTES (replacement),
					     SBYTES (replacement));
    }
  return crdt_snapshot_replace (snapshot, b, e, replacement);
}

/* Section 52: C version of the indexed walk (bench/worker_vm/egwalk_c.el).
   ITEMS are vectors [ID TEXT LEFT RIGHT LAMPORT REPLICA SEQ SEEN];
   OPS must already be in canonical causal order.  Returns the
   visible (non-deleted) items in walk order.  Bench use only.  */

static bool
crdt_equal (Lisp_Object a, Lisp_Object b)
{
  return !NILP (Fequal (a, b));
}

static bool
crdt_str_eq (Lisp_Object s, const char *lit)
{
  return STRINGP (s) && SBYTES (s) == (ptrdiff_t) strlen (lit)
    && !memcmp (SDATA (s), lit, SBYTES (s));
}

static bool
crdt_precedes_p (Lisp_Object y, Lisp_Object x)
{
  if (crdt_equal (AREF (y, 5), AREF (x, 5))
      && XFIXNUM (AREF (y, 6)) < XFIXNUM (AREF (x, 6)))
    return true;
  if (crdt_str_eq (AREF (y, 5), "base"))
    return true;
  for (Lisp_Object seen = AREF (x, 7); CONSP (seen); seen = XCDR (seen))
    if (crdt_equal (AREF (y, 0), XCAR (seen)))
      return true;
  return false;
}

static Lisp_Object
crdt_walk_merge (Lisp_Object base_items, Lisp_Object ops)
{
  Lisp_Object cellmap = CALLN (Fmake_hash_table, QCtest, Qequal);
  Lisp_Object deleted = CALLN (Fmake_hash_table, QCtest, Qequal);
  /* The walk splices new cells into DOC, so work on a copy of the
     caller's spine: callers may reuse BASE-ITEMS across publishes
     (section 61) or alias it as the published sequence.  A dummy
     head cell stands for the START origin (its CAR is nil and is
     skipped in the output); without it, inserts at position 0
     errored as "left origin missing".  */
  Lisp_Object doc = Fcons (Qnil, CONSP (base_items)
			   ? Fcopy_sequence (base_items) : Qnil);
  Fputhash (make_string ("START", 5), doc, cellmap);
  for (Lisp_Object cell = XCDR (doc); CONSP (cell); cell = XCDR (cell))
    Fputhash (AREF (XCAR (cell), 0), cell, cellmap);
  for (Lisp_Object tail = ops; CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object op = XCAR (tail);
      if (crdt_str_eq (AREF (op, 0), ":del"))
	{
	  Fputhash (AREF (op, 1), Qt, deleted);
	  continue;
	}
      Lisp_Object lcell = Fgethash (AREF (op, 2), cellmap, Qnil);
      if (NILP (lcell))
	error ("crdt: left origin missing");
      Lisp_Object rid = AREF (op, 3);
      Lisp_Object cell = lcell;
      bool done = false;
      while (!done && CONSP (XCDR (cell)))
	{
	  Lisp_Object y = XCAR (XCDR (cell));
	  Lisp_Object next = XCDR (cell);
	  if (crdt_equal (AREF (y, 0), rid))
	    done = true;
	  else if (crdt_precedes_p (y, op))
	    cell = next;
	  else
	    {
	      Lisp_Object yr_id = AREF (y, 3);
	      int verdict = 0;	/* 0 none, 1 skip, 2 stop */
	      if (crdt_equal (yr_id, rid))
		verdict = 2;
	      else
		for (Lisp_Object walk = next;
		     CONSP (walk) && !verdict; walk = XCDR (walk))
		  {
		    Lisp_Object wid = AREF (XCAR (walk), 0);
		    if (crdt_equal (wid, rid))
		      verdict = 1;
		    else if (crdt_equal (wid, yr_id))
		      verdict = 2;
		  }
	      if (verdict == 1)
		cell = next;
	      else
		done = true;
	    }
	}
      Lisp_Object newcell = Fcons (op, XCDR (cell));
      XSETCDR (cell, newcell);
      Fputhash (AREF (op, 0), newcell, cellmap);
    }
  Lisp_Object out = Qnil;
  for (Lisp_Object cell = XCDR (doc); CONSP (cell); cell = XCDR (cell))
    if (NILP (Fgethash (AREF (XCAR (cell), 0), deleted, Qnil)))
      out = Fcons (XCAR (cell), out);
  return Fnreverse (out);
}

DEFUN ("crdt--walk-merge-sorted", Fcrdt__walk_merge_sorted,
       Scrdt__walk_merge_sorted, 2, 2, 0,
       doc: /* Merge sorted OPS over BASE-ITEMS by the section 48 walk.
BASE-ITEMS and the result are lists of item vectors
[ID TEXT LEFT RIGHT LAMPORT REPLICA SEQ SEEN].  OPS must be in
canonical causal order (lamport, replica, seq); delete ops are
vectors [:del ID ...] with the same trailing fields.  Returns the
visible items in walk order.  Internal bench use.  */)
  (Lisp_Object base_items, Lisp_Object ops)
{
  crdt_check_capability ("publish");
  return crdt_walk_merge (base_items, ops);
}

/* Section 54: item-sequence publish runs in C (bench egwalk_cpub.el).
   PREV and NEW are item vectors [ID TEXT ...].  Returns runs
   [BEG END REPLACEMENT] in descending BEG order, deletions and
   insertions relative to PREV, robust to reordering: items are
   consumed from a prev-remaining set, and a common item whose
   relative order changed is force-deleted at its old position and
   re-inserted at its new one.  Every loop iteration advances.  */

static Lisp_Object
crdt_publish_runs (Lisp_Object prev_items, Lisp_Object new_items)
{
  ptrdiff_t np = ASIZE (prev_items), nm = ASIZE (new_items);
  Lisp_Object offsets = make_uninit_vector (np);
  Lisp_Object prev_rem = CALLN (Fmake_hash_table, QCtest, Qequal);
  Lisp_Object new_ids = CALLN (Fmake_hash_table, QCtest, Qequal);
  ptrdiff_t off = 0;
  for (ptrdiff_t k = 0; k < np; k++)
    {
      ASET (offsets, k, make_fixnum (off));
      off += SCHARS (AREF (AREF (prev_items, k), 1));
      Fputhash (AREF (AREF (prev_items, k), 0), Qt, prev_rem);
    }
  for (ptrdiff_t k = 0; k < nm; k++)
    Fputhash (AREF (AREF (new_items, k), 0), Qt, new_ids);
  Lisp_Object runs = Qnil;
  Lisp_Object parts = Qnil;
  bool have_run = false;
  ptrdiff_t run_beg = 0, run_end = 0;
  ptrdiff_t i = 0, j = 0;
#define CRDT_FLUSH_RUN()						      \
  do {									      \
    if (have_run)							      \
      {									      \
	Lisp_Object plist = Fnreverse (parts);			      \
	ptrdiff_t tchars = 0, tbytes = 0;				      \
	bool mb = false;						      \
	for (Lisp_Object pp = plist; CONSP (pp); pp = XCDR (pp))	      \
	  {								      \
	    tchars += SCHARS (XCAR (pp));				      \
	    tbytes += SBYTES (XCAR (pp));				      \
	    if (STRING_MULTIBYTE (XCAR (pp))) mb = true;		      \
	  }								      \
	Lisp_Object rep = mb ? make_uninit_multibyte_string (tchars, tbytes) \
	  : make_uninit_string (tbytes);				      \
	unsigned char *dst = SDATA (rep);				      \
	for (Lisp_Object pp = plist; CONSP (pp); pp = XCDR (pp))	      \
	  {								      \
	    memcpy (dst, SDATA (XCAR (pp)), SBYTES (XCAR (pp)));	      \
	    dst += SBYTES (XCAR (pp));					      \
	  }								      \
	Lisp_Object run = make_uninit_vector (3);			      \
	ASET (run, 0, make_fixnum (run_beg));				      \
	ASET (run, 1, make_fixnum (run_end));				      \
	ASET (run, 2, rep);						      \
	runs = Fcons (run, runs);					      \
	have_run = false;						      \
	run_end = run_beg;						      \
	parts = Qnil;							      \
      }									      \
  } while (0)
#define CRDT_DELETE_PREV()						      \
  do {									      \
    if (!have_run) { have_run = true; run_beg = XFIXNUM (AREF (offsets, i)); \
		     run_end = run_beg; }				      \
    run_end = XFIXNUM (AREF (offsets, i))				      \
      + SCHARS (AREF (AREF (prev_items, i), 1));			      \
    Fremhash (AREF (AREF (prev_items, i), 0), prev_rem);		      \
    i++;								      \
  } while (0)
#define CRDT_INSERT_NEW()						      \
  do {									      \
    if (!have_run) { have_run = true;					      \
		     run_beg = i < np ? XFIXNUM (AREF (offsets, i)) : off;    \
		     run_end = run_beg; }				      \
    parts = Fcons (AREF (AREF (new_items, j), 1), parts);		      \
    j++;								      \
  } while (0)
  while (i < np || j < nm)
    {
      if (i < np && j < nm
	  && crdt_equal (AREF (AREF (prev_items, i), 0),
			 AREF (AREF (new_items, j), 0)))
	{
	  CRDT_FLUSH_RUN ();
	  Fremhash (AREF (AREF (prev_items, i), 0), prev_rem);
	  i++; j++;
	}
      else if (i < np
	       && NILP (Fgethash (AREF (AREF (prev_items, i), 0),
				  new_ids, Qnil)))
	CRDT_DELETE_PREV ();
      else if (j < nm
	       && NILP (Fgethash (AREF (AREF (new_items, j), 0),
				  prev_rem, Qnil)))
	CRDT_INSERT_NEW ();
      else if (i < np)
	CRDT_DELETE_PREV ();
      else
	CRDT_INSERT_NEW ();
    }
  CRDT_FLUSH_RUN ();
#undef CRDT_FLUSH_RUN
#undef CRDT_DELETE_PREV
#undef CRDT_INSERT_NEW
  return runs;
}

DEFUN ("crdt--publish-runs", Fcrdt__publish_runs, Scrdt__publish_runs,
       2, 2, 0,
       doc: /* Return publish runs from PREV-ITEMS to NEW-ITEMS.
Arguments are vectors of item vectors [ID TEXT ...].  Each run is
[BEG END REPLACEMENT] in PREV character offsets, ascending runs
collected then consed front, so the list is descending by BEG and
can be applied in order with `buffer-snapshot-replace'.  Internal
bench use.  */)
  (Lisp_Object prev_items, Lisp_Object new_items)
{
  crdt_check_capability ("publish");
  return crdt_publish_runs (prev_items, new_items);
}

/* Section 108: BLAKE3 (unkeyed, 32-byte output) for rope
   node fingerprints, replacing sha256 (sections 55-56).
   Reference structure: 1024-byte chunks, 64-byte blocks,
   binary parent tree over chunk chaining values.  */
static const uint32_t crdt_b3_iv[8] =
  { 0x6A09E667u, 0xBB67AE85u, 0x3C6EF372u, 0xA54FF53Au,
    0x510E527Fu, 0x9B05688Cu, 0x1F83D9ABu, 0x5BE0CD19u };
static const uint8_t crdt_b3_perm[16] =
  { 2, 6, 3, 10, 7, 0, 4, 13, 1, 11, 12, 5, 9, 14, 15, 8 };
enum
{
  B3F_CHUNK_START = 1, B3F_CHUNK_END = 2, B3F_PARENT = 4, B3F_ROOT = 8,
  B3F_KEYED_HASH = 16, B3F_DERIVE_KEY_CONTEXT = 32, B3F_DERIVE_KEY_MATERIAL = 64
};

static uint32_t
crdt_b3_load32 (const unsigned char *p)
{
  return ((uint32_t) p[0] | (uint32_t) p[1] << 8
	  | (uint32_t) p[2] << 16 | (uint32_t) p[3] << 24);
}

static void
crdt_b3_store32 (unsigned char *p, uint32_t v)
{
  p[0] = v; p[1] = v >> 8; p[2] = v >> 16; p[3] = v >> 24;
}

static uint32_t
crdt_b3_rotr (uint32_t x, int n)
{
  return (x >> n) | (x << (32 - n));
}

static void
crdt_b3_g (uint32_t st[16], int a, int b, int c, int d,
	   uint32_t mx, uint32_t my)
{
  st[a] = st[a] + st[b] + mx; st[d] = crdt_b3_rotr (st[d] ^ st[a], 16);
  st[c] = st[c] + st[d];      st[b] = crdt_b3_rotr (st[b] ^ st[c], 12);
  st[a] = st[a] + st[b] + my; st[d] = crdt_b3_rotr (st[d] ^ st[a], 8);
  st[c] = st[c] + st[d];      st[b] = crdt_b3_rotr (st[b] ^ st[c], 7);
}

static void
crdt_b3_round (uint32_t st[16], const uint32_t m[16])
{
  crdt_b3_g (st, 0, 4, 8, 12, m[0], m[1]);
  crdt_b3_g (st, 1, 5, 9, 13, m[2], m[3]);
  crdt_b3_g (st, 2, 6, 10, 14, m[4], m[5]);
  crdt_b3_g (st, 3, 7, 11, 15, m[6], m[7]);
  crdt_b3_g (st, 0, 5, 10, 15, m[8], m[9]);
  crdt_b3_g (st, 1, 6, 11, 12, m[10], m[11]);
  crdt_b3_g (st, 2, 7, 8, 13, m[12], m[13]);
  crdt_b3_g (st, 3, 4, 9, 14, m[14], m[15]);
}

static void
crdt_b3_compress (const uint32_t cv[8], const unsigned char block[64],
		  uint64_t counter, uint32_t block_len, uint32_t flags,
		  uint32_t out[16])
{
  uint32_t m[16], st[16];
  for (int i = 0; i < 16; i++)
    m[i] = crdt_b3_load32 (block + 4 * i);
  memcpy (st, cv, 8 * sizeof (uint32_t));
  st[8] = crdt_b3_iv[0]; st[9] = crdt_b3_iv[1];
  st[10] = crdt_b3_iv[2]; st[11] = crdt_b3_iv[3];
  st[12] = (uint32_t) counter; st[13] = (uint32_t) (counter >> 32);
  st[14] = block_len; st[15] = flags;
  for (int r = 0; r < 7; r++)
    {
      uint32_t tmp[16];
      crdt_b3_round (st, m);
      if (r < 6)
	{
	  for (int i = 0; i < 16; i++)
	    tmp[i] = m[crdt_b3_perm[i]];
	  memcpy (m, tmp, sizeof m);
	}
    }
  for (int i = 0; i < 8; i++)
    {
      out[i] = st[i] ^ st[i + 8];
      out[i + 8] = st[i + 8] ^ cv[i];
    }
}

struct crdt_b3_output
{
  uint32_t input_cv[8];
  unsigned char block[64];
  uint64_t counter;
  uint8_t block_len;
  uint32_t flags;
};

static void
crdt_b3_output_cv (const struct crdt_b3_output *o, uint32_t cv[8])
{
  uint32_t out[16];
  crdt_b3_compress (o->input_cv, o->block, o->counter, o->block_len,
		    o->flags, out);
  memcpy (cv, out, 8 * sizeof (uint32_t));
}

static void
crdt_b3_parent_output (const uint32_t left[8], const uint32_t right[8],
		       const uint32_t key_cv[8], uint32_t mode_flags,
		       struct crdt_b3_output *o)
{
  memcpy (o->input_cv, key_cv, 8 * sizeof (uint32_t));
  for (int i = 0; i < 8; i++)
    {
      crdt_b3_store32 (o->block + 4 * i, left[i]);
      crdt_b3_store32 (o->block + 32 + 4 * i, right[i]);
    }
  o->counter = 0;
  o->block_len = 64;
  o->flags = B3F_PARENT | mode_flags;
}

struct crdt_b3_chunk
{
  uint32_t cv[8];
  uint64_t counter;
  unsigned char buf[64];
  uint8_t buf_len;
  uint8_t blocks;
  uint32_t flags;
};

static void
crdt_b3_chunk_init (struct crdt_b3_chunk *c, uint64_t counter,
		    const uint32_t cv[8], uint32_t flags)
{
  memcpy (c->cv, cv, 8 * sizeof (uint32_t));
  c->counter = counter;
  memset (c->buf, 0, sizeof c->buf);
  c->buf_len = 0;
  c->blocks = 0;
  c->flags = flags;
}

static ptrdiff_t
crdt_b3_chunk_len (const struct crdt_b3_chunk *c)
{
  return (ptrdiff_t) c->blocks * 64 + c->buf_len;
}

static void
crdt_b3_chunk_output (const struct crdt_b3_chunk *c,
		      struct crdt_b3_output *o)
{
  memcpy (o->input_cv, c->cv, 8 * sizeof (uint32_t));
  memset (o->block, 0, 64);
  memcpy (o->block, c->buf, c->buf_len);
  o->counter = c->counter;
  o->block_len = c->buf_len;
  o->flags = c->flags | B3F_CHUNK_END | (c->blocks == 0 ? B3F_CHUNK_START : 0);
}

static void
crdt_b3_chunk_update (struct crdt_b3_chunk *c,
		      const unsigned char *input, ptrdiff_t len)
{
  while (len > 0)
    {
      if (c->buf_len == 64)
	{
	  uint32_t out[16];
	  crdt_b3_compress (c->cv, c->buf, c->counter, 64,
			    c->flags | (c->blocks == 0 ? B3F_CHUNK_START : 0), out);
	  memcpy (c->cv, out, 8 * sizeof (uint32_t));
	  c->blocks++;
	  c->buf_len = 0;
	}
      ptrdiff_t want = 64 - c->buf_len;
      if (want > len)
	want = len;
      memcpy (c->buf + c->buf_len, input, want);
      c->buf_len += want;
      input += want;
      len -= want;
    }
}

struct crdt_b3_hasher
{
  struct crdt_b3_chunk chunk;
  uint32_t stack[54][8];
  int stack_len;
  uint32_t key_cv[8];
  uint32_t flags;
};

static void
crdt_b3_push_stack (struct crdt_b3_hasher *h, uint32_t cv[8],
		    uint64_t total_chunks)
{
  while ((total_chunks & 1) == 0)
    {
      uint32_t left[8], out[16];
      struct crdt_b3_output o;
      h->stack_len--;
      memcpy (left, h->stack[h->stack_len], 32);
      crdt_b3_parent_output (left, cv, h->key_cv, h->flags, &o);
      crdt_b3_compress (o.input_cv, o.block, 0, 64, o.flags, out);
      memcpy (cv, out, 32);
      total_chunks >>= 1;
    }
  memcpy (h->stack[h->stack_len++], cv, 32);
}

static void
crdt_blake3_mode (const unsigned char *input, ptrdiff_t len,
		  const uint32_t key_cv[8], uint32_t mode_flags,
		  unsigned char *out, ptrdiff_t outlen)
{
  struct crdt_b3_hasher h;
  memcpy (h.key_cv, key_cv, 8 * sizeof (uint32_t));
  h.flags = mode_flags;
  crdt_b3_chunk_init (&h.chunk, 0, key_cv, mode_flags);
  h.stack_len = 0;
  while (len > 0)
    {
      if (crdt_b3_chunk_len (&h.chunk) == 1024)
	{
	  struct crdt_b3_output o;
	  uint32_t cv[8];
	  crdt_b3_chunk_output (&h.chunk, &o);
	  crdt_b3_output_cv (&o, cv);
	  crdt_b3_chunk_init (&h.chunk, h.chunk.counter + 1,
			      key_cv, mode_flags);
	  crdt_b3_push_stack (&h, cv, h.chunk.counter);
	}
      ptrdiff_t want = 1024 - crdt_b3_chunk_len (&h.chunk);
      if (want > len)
	want = len;
      crdt_b3_chunk_update (&h.chunk, input, want);
      input += want;
      len -= want;
    }
  struct crdt_b3_output o;
  crdt_b3_chunk_output (&h.chunk, &o);
  while (h.stack_len > 0)
    {
      uint32_t cv[8];
      struct crdt_b3_output parent;
      crdt_b3_output_cv (&o, cv);
      h.stack_len--;
      crdt_b3_parent_output (h.stack[h.stack_len], cv, key_cv,
			     mode_flags, &parent);
      o = parent;
    }
  for (ptrdiff_t done = 0; done < outlen; )
    {
      uint32_t words[16];
      unsigned char blockout[64];
      crdt_b3_compress (o.input_cv, o.block, (uint64_t) (done / 64),
			o.block_len, o.flags | B3F_ROOT, words);
      for (int i = 0; i < 16; i++)
	crdt_b3_store32 (blockout + 4 * i, words[i]);
      ptrdiff_t take = outlen - done;
      if (take > 64)
	take = 64;
      memcpy (out + done, blockout, take);
      done += take;
    }
}

static void
crdt_blake3 (const unsigned char *input, ptrdiff_t len,
	     unsigned char out32[32])
{
  crdt_blake3_mode (input, len, crdt_b3_iv, 0, out32, 32);
}

static Lisp_Object
crdt_b3_hex_encode (const unsigned char digest[32])
{
  Lisp_Object s = make_uninit_string (64);
  unsigned char *dst = SDATA (s);
  static const char hexd[] = "0123456789abcdef";
  for (int i = 0; i < 32; i++)
    {
      dst[2 * i] = hexd[digest[i] >> 4];
      dst[2 * i + 1] = hexd[digest[i] & 15];
    }
  return s;
}

static Lisp_Object
crdt_blake3_hex (const unsigned char *data, ptrdiff_t len)
{
  unsigned char digest[32];
  crdt_blake3 (data, len, digest);
  return crdt_b3_hex_encode (digest);
}

/* Section 111: node fingerprints honor the optional
   per-VM key (`crdt-node-hash-key', 32-byte string);
   anything else falls back to unkeyed. */
static Lisp_Object
crdt_node_hash_hex (const unsigned char *data, ptrdiff_t len)
{
  Lisp_Object key = Vcrdt_node_hash_key;
  if (STRINGP (key) && SBYTES (key) == 32)
    {
      uint32_t key_cv[8];
      unsigned char digest[32];
      for (int i = 0; i < 8; i++)
	key_cv[i] = crdt_b3_load32 (SDATA (key) + 4 * i);
      crdt_blake3_mode (data, len, key_cv, B3F_KEYED_HASH, digest, 32);
      return crdt_b3_hex_encode (digest);
    }
  return crdt_blake3_hex (data, len);
}

DEFUN ("crdt--blake3", Fcrdt__blake3, Scrdt__blake3, 1, 1, 0,
       doc: /* Return the BLAKE3 hex digest (64 chars) of STRING's bytes.
Internal bench use (WORKER_VM.md section 108).  */)
  (Lisp_Object string)
{
  CHECK_STRING (string);
  return crdt_blake3_hex (SDATA (string), SBYTES (string));
}

DEFUN ("crdt--blake3-xof", Fcrdt__blake3_xof, Scrdt__blake3_xof, 1, 4, 0,
       doc: /* Return OUTLEN bytes (default 32) of BLAKE3 XOF output for STRING.
With KEY (32-byte string), keyed hashing; with CONTEXT, derive-key
mode (takes precedence over KEY).  Internal bench use
(WORKER_VM.md section 109).  */)
  (Lisp_Object string, Lisp_Object outlen_arg, Lisp_Object key,
   Lisp_Object context)
{
  CHECK_STRING (string);
  ptrdiff_t outlen = 32;
  if (!NILP (outlen_arg))
    {
      CHECK_FIXNUM (outlen_arg);
      outlen = XFIXNUM (outlen_arg);
      if (outlen < 0 || outlen > (1 << 20))
	error ("crdt--blake3-xof: length out of range");
    }
  uint32_t key_cv[8];
  uint32_t mode_flags = 0;
  memcpy (key_cv, crdt_b3_iv, sizeof key_cv);
  if (!NILP (context))
    {
      unsigned char ctxkey[32];
      CHECK_STRING (context);
      crdt_blake3_mode (SDATA (context), SBYTES (context), crdt_b3_iv,
			B3F_DERIVE_KEY_CONTEXT, ctxkey, 32);
      for (int i = 0; i < 8; i++)
	key_cv[i] = crdt_b3_load32 (ctxkey + 4 * i);
      mode_flags = B3F_DERIVE_KEY_MATERIAL;
    }
  else if (!NILP (key))
    {
      CHECK_STRING (key);
      if (SBYTES (key) != 32)
	error ("crdt--blake3-xof: key must be 32 bytes");
      for (int i = 0; i < 8; i++)
	key_cv[i] = crdt_b3_load32 (SDATA (key) + 4 * i);
      mode_flags = B3F_KEYED_HASH;
    }
  Lisp_Object result = make_uninit_string (outlen);
  crdt_blake3_mode (SDATA (string), SBYTES (string), key_cv, mode_flags,
		    SDATA (result), outlen);
  return result;
}

DEFUN ("buffer-snapshot-leaf-hashes", Fbuffer_snapshot_leaf_hashes,
       Sbuffer_snapshot_leaf_hashes, 1, 1, 0,
       doc: /* Return (HASH . CHARS) for each rope leaf of SNAPSHOT.
HASH is the hex BLAKE3 of the leaf's text and CHARS its character
count, in leaf order.  Leaves shared by identity between two
snapshots have equal hashes, which is what content-addressed
sync handshakes compare (WORKER_VM.md section 55).  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  struct Lisp_Buffer_Snapshot *snap = XBUFFER_SNAPSHOT (snapshot);
  ptrdiff_t n = rope_leaf_count (snap->rope);
  Lisp_Object *leaves = xnmalloc (n + 1, sizeof *leaves);
  ptrdiff_t nla = 0;
  rope_collect_leaves (snap->rope, leaves, &nla);
  Lisp_Object result = Qnil;
  for (ptrdiff_t i = nla - 1; i >= 0; i--)
    {
      Lisp_Object h = crdt_node_hash_hex (SDATA (leaves[i]), SBYTES (leaves[i]));
      result = Fcons (Fcons (h, make_fixnum (SCHARS (leaves[i]))), result);
    }
  xfree (leaves);
  return result;
}

/* Section 56: subtree Merkle sync sizing.  Node hashes are BLAKE3
   over leaf text (leaves) or concatenated child hashes (internal
   nodes).  Transfer counts characters under new-tree nodes whose
   hash the old tree lacks, skipping shared subtrees wholesale.  */

static void
crdt_collect_nodes (Lisp_Object root, Lisp_Object *array, ptrdiff_t *n)
{
  if (NILP (root))
    return;
  if (STRINGP (root))
    {
      array[(*n)++] = root;
      return;
    }
  eassert (rope_node_p (root));
  crdt_collect_nodes (AREF (root, ROPE_LEFT), array, n);
  crdt_collect_nodes (AREF (root, ROPE_RIGHT), array, n);
  array[(*n)++] = root;
}

static Lisp_Object
crdt_node_hashes (Lisp_Object root, Lisp_Object *root_hash_out)
{
  Lisp_Object map = CALLN (Fmake_hash_table, QCtest, Qeq);
  if (NILP (root))
    {
      *root_hash_out = crdt_node_hash_hex ((const unsigned char *) "", 0);
      return map;
    }
  ptrdiff_t cap = 2 * rope_leaf_count (root) + 1;
  Lisp_Object *nodes = xnmalloc (cap, sizeof *nodes);
  ptrdiff_t nn = 0;
  crdt_collect_nodes (root, nodes, &nn);
  for (ptrdiff_t k = 0; k < nn; k++)
    {
      Lisp_Object node = nodes[k];
      Lisp_Object h;
      if (STRINGP (node))
	h = crdt_node_hash_hex (SDATA (node), SBYTES (node));
      else
	{
	  Lisp_Object hl = Fgethash (AREF (node, ROPE_LEFT), map, Qnil);
	  Lisp_Object hr = Fgethash (AREF (node, ROPE_RIGHT), map, Qnil);
	  Lisp_Object both = CALLN (Fconcat, hl, hr);
	  h = crdt_node_hash_hex (SDATA (both), SBYTES (both));
	}
      Fputhash (node, h, map);
      if (k == nn - 1)
	*root_hash_out = h;
    }
  xfree (nodes);
  return map;
}

struct crdt_sync_ctx
{
  Lisp_Object oldset;		/* hash -> t for all old node hashes */
  Lisp_Object newmap;		/* node -> hash for the new tree */
  ptrdiff_t transfer;
};

static void
crdt_sync_walk (Lisp_Object node, struct crdt_sync_ctx *ctx)
{
  Lisp_Object h = Fgethash (node, ctx->newmap, Qnil);
  if (!NILP (Fgethash (h, ctx->oldset, Qnil)))
    return;			/* shared subtree: skip wholesale */
  if (STRINGP (node))
    {
      ctx->transfer += SCHARS (node);
      return;
    }
  crdt_sync_walk (AREF (node, ROPE_LEFT), ctx);
  crdt_sync_walk (AREF (node, ROPE_RIGHT), ctx);
}

DEFUN ("buffer-snapshot-merkle-sync", Fbuffer_snapshot_merkle_sync,
       Sbuffer_snapshot_merkle_sync, 2, 2, 0,
       doc: /* Return sync sizing between snapshot OLD and NEW.
Result is [TRANSFER TOTAL SAME-ROOT]: TOTAL is NEW's character
count and TRANSFER the characters under NEW nodes whose Merkle
hash (BLAKE3 over leaf text or concatenated child hashes) does
not occur in OLD, skipping shared subtrees wholesale.  Internal
bench use (WORKER_VM.md section 56).  */)
  (Lisp_Object old, Lisp_Object new)
{
  CHECK_BUFFER_SNAPSHOT (old);
  CHECK_BUFFER_SNAPSHOT (new);
  Lisp_Object oldroot = XBUFFER_SNAPSHOT (old)->rope;
  Lisp_Object newroot = XBUFFER_SNAPSHOT (new)->rope;
  Lisp_Object oldhash_root, newhash_root;
  Lisp_Object oldmap = crdt_node_hashes (oldroot, &oldhash_root);
  Lisp_Object newmap = crdt_node_hashes (newroot, &newhash_root);
  Lisp_Object oldset = CALLN (Fmake_hash_table, QCtest, Qequal);
  ptrdiff_t cap = 2 * rope_leaf_count (oldroot) + 1;
  Lisp_Object *nodes = xnmalloc (cap, sizeof *nodes);
  ptrdiff_t nn = 0;
  crdt_collect_nodes (oldroot, nodes, &nn);
  for (ptrdiff_t k = 0; k < nn; k++)
    Fputhash (Fgethash (nodes[k], oldmap, Qnil), Qt, oldset);
  xfree (nodes);
  struct crdt_sync_ctx ctx = { .oldset = oldset, .newmap = newmap,
			       .transfer = 0 };
  if (!NILP (newroot))
    crdt_sync_walk (newroot, &ctx);
  Lisp_Object result = make_uninit_vector (3);
  ASET (result, 0, make_fixnum (ctx.transfer));
  ASET (result, 1, make_fixnum (rope_chars (newroot)));
  ASET (result, 2, crdt_equal (oldhash_root, newhash_root) ? Qt : Qnil);
  return result;
}

/* Section 59: segment repair in C (bench egwalk_crepair.el).
   Insert OP into DOC (list of item vectors, tombstones kept) by
   re-walking OP's origin segment in canonical order, section 51's
   repair with position-hash closure and indexed scans.  Returns
   the new doc list.  Items are [ID TEXT LEFT RIGHT LAMPORT
   REPLICA SEQ SEEN] as for `crdt--walk-merge-sorted'.  */

static int
crdt_item_cmp (const void *pa, const void *pb)
{
  Lisp_Object a = *(Lisp_Object const *) pa;
  Lisp_Object b = *(Lisp_Object const *) pb;
  EMACS_INT la = XFIXNUM (AREF (a, 4)), lb = XFIXNUM (AREF (b, 4));
  if (la != lb)
    return la < lb ? -1 : 1;
  Lisp_Object ra = AREF (a, 5), rb = AREF (b, 5);
  ptrdiff_t na = SBYTES (ra), nb = SBYTES (rb);
  int c = memcmp (SDATA (ra), SDATA (rb), min (na, nb));
  if (c != 0)
    return c;
  if (na != nb)
    return na < nb ? -1 : 1;
  EMACS_INT sa = XFIXNUM (AREF (a, 6)), sb = XFIXNUM (AREF (b, 6));
  return sa < sb ? -1 : sa > sb ? 1 : 0;
}

DEFUN ("crdt--repair-insert", Fcrdt__repair_insert, Scrdt__repair_insert,
       2, 2, 0,
       doc: /* Insert OP into DOC by segment repair, returning the new list.
DOC is a list of item vectors; OP is one item vector whose origins
are in DOC or \"START\"/\"END\".  The segment between OP's origins
is expanded until closed under item origins, removed, and its
items plus OP are re-inserted in canonical order by the indexed
scan.  Internal bench use (WORKER_VM.md section 59).  */)
  (Lisp_Object doc, Lisp_Object op)
{
  crdt_check_capability ("publish");
#ifdef HAVE_MPS
  /* Items/segment arrays hold Lisp_Objects in malloc memory;
     park the arena so MPS cannot move them (see section 67).  */
  specpdl_ref crdt_park_count = SPECPDL_INDEX ();
  igc_park_arena ();
#endif
  /* Flatten DOC into an array and build id -> index / id -> cell.  */
  specpdl_ref crdt_count = SPECPDL_INDEX ();
  ptrdiff_t n = 0;
  for (Lisp_Object cell = doc; CONSP (cell); cell = XCDR (cell))
    n++;
  Lisp_Object *items = xnmalloc (n + 1, sizeof *items);
  record_unwind_protect_ptr (xfree, items);
  Lisp_Object pos = CALLN (Fmake_hash_table, QCtest, Qequal);
  Lisp_Object cellmap = CALLN (Fmake_hash_table, QCtest, Qequal);
  ptrdiff_t k = 0;
  for (Lisp_Object cell = doc; CONSP (cell); cell = XCDR (cell), k++)
    {
      items[k] = XCAR (cell);
      Fputhash (AREF (XCAR (cell), 0), make_fixnum (k), pos);
      Fputhash (AREF (XCAR (cell), 0), cell, cellmap);
    }
  Lisp_Object lop = AREF (op, 2), rop = AREF (op, 3);
  ptrdiff_t li = crdt_str_eq (lop, "START")
    ? -1 : XFIXNUM (Fgethash (lop, pos, Qnil));
  ptrdiff_t ri = crdt_str_eq (rop, "END")
    ? n : XFIXNUM (Fgethash (rop, pos, Qnil));
  if (!crdt_str_eq (lop, "START") && NILP (Fgethash (lop, pos, Qnil)))
    error ("crdt: repair left origin missing");
  ptrdiff_t lo = li, hi = ri;
  bool changed = true;
  while (changed)
    {
      changed = false;
      for (ptrdiff_t t = lo < 0 ? 0 : lo; t < hi; t++)
	{
	  Lisp_Object it = items[t];
	  ptrdiff_t o1, o2;
	  if (crdt_str_eq (AREF (it, 2), "START"))
	    o1 = -1;
	  else
	    {
	      Lisp_Object v = Fgethash (AREF (it, 2), pos, Qnil);
	      o1 = NILP (v) ? -1 : XFIXNUM (v);
	    }
	  if (crdt_str_eq (AREF (it, 3), "END"))
	    o2 = n;
	  else
	    {
	      Lisp_Object v = Fgethash (AREF (it, 3), pos, Qnil);
	      o2 = NILP (v) ? n : XFIXNUM (v);
	    }
	  if (o1 < lo) { lo = o1; changed = true; }
	  if (o2 > hi) { hi = o2; changed = true; }
	}
    }
  /* Detach segment cells (lo, hi): link cell at lo to cell at hi.  */
  Lisp_Object locell = lo < 0 ? Qnil : Fgethash (AREF (items[lo], 0), cellmap, Qnil);
  Lisp_Object hicell = hi < n ? Fgethash (AREF (items[hi], 0), cellmap, Qnil) : Qnil;
  ptrdiff_t nseg = hi - lo - 1;
  Lisp_Object *seg = xnmalloc (nseg + 1, sizeof *seg);
  record_unwind_protect_ptr (xfree, seg);
  for (ptrdiff_t t = 0; t < nseg; t++)
    seg[t] = items[lo + 1 + t];
  seg[nseg] = op;
  qsort (seg, nseg + 1, sizeof *seg, crdt_item_cmp);
  if (lo >= 0)
    XSETCDR (locell, Qnil);
  else
    doc = Qnil;
  /* Re-insert segment items in canonical order by indexed scan.  */
  for (ptrdiff_t s = 0; s <= nseg; s++)
    {
      Lisp_Object o = seg[s];
      Lisp_Object lcell = Fgethash (AREF (o, 2), cellmap, Qnil);
      Lisp_Object rid = AREF (o, 3);
      Lisp_Object cell;
      if (crdt_str_eq (AREF (o, 2), "START"))
	{
	  /* Scan from a virtual head: use doc head handling below.  */
	  cell = Qnil;
	}
      else
	cell = lcell;
      bool done = false;
      bool used_dummy = false;
      if (NILP (cell))
	{
	  /* Left origin is START: scan from a dummy head cell.  */
	  cell = Fcons (Qnil, doc);
	  doc = cell;
	  used_dummy = true;
	}
      while (!done && CONSP (XCDR (cell)))
	{
	  Lisp_Object y = XCAR (XCDR (cell));
	  Lisp_Object next = XCDR (cell);
	  if (crdt_equal (AREF (y, 0), rid))
	    done = true;
	  else if (crdt_precedes_p (y, o))
	    cell = next;
	  else
	    {
	      Lisp_Object yr_id = AREF (y, 3);
	      int verdict = 0;
	      if (crdt_equal (yr_id, rid))
		verdict = 2;
	      else
		for (Lisp_Object walk = next;
		     CONSP (walk) && !verdict; walk = XCDR (walk))
		  {
		    Lisp_Object wid = AREF (XCAR (walk), 0);
		    if (crdt_equal (wid, rid))
		      verdict = 1;
		    else if (crdt_equal (wid, yr_id))
		      verdict = 2;
		  }
	      if (verdict == 1)
		cell = next;
	      else
		done = true;
	    }
	}
      Lisp_Object newcell = Fcons (o, XCDR (cell));
      XSETCDR (cell, newcell);
      Fputhash (AREF (o, 0), newcell, cellmap);
      if (used_dummy)
	doc = XCDR (doc);
    }
  /* Link the suffix back on after the segment.  */
  if (CONSP (doc))
    {
      Lisp_Object tail = doc;
      while (CONSP (XCDR (tail)))
	tail = XCDR (tail);
      XSETCDR (tail, hicell);
    }
  else
    doc = hicell;
  xfree (items);
  xfree (seg);
  unbind_discard_to (crdt_count);
#ifdef HAVE_MPS
  unbind_to (crdt_park_count, Qnil);
#endif
  return doc;
}

/* Section 60: whole batch publish in C (bench egwalk_cbatch.el).
   Sorts OPS canonically, walks the merge over BASE-ITEMS, diffs
   against PUBLISHED-ITEMS, and applies the runs to
   PUBLISHED-SNAP.  Returns [SNAPSHOT NRUNS MERGED-ITEMS].
   Section 61 factors this into a static impl shared with the
   DEFUN wrapper below and with `crdt--deliver'.  */

static Lisp_Object
crdt_publish_batch_impl (Lisp_Object published_snap,
			 Lisp_Object published_items,
			 Lisp_Object base_items, Lisp_Object ops)
{
#ifdef HAVE_MPS
  /* The sort array holds Lisp_Objects in malloc memory; park
     the arena against MPS motion (see section 67).  */
  specpdl_ref crdt_park_count = SPECPDL_INDEX ();
  igc_park_arena ();
#endif
  ptrdiff_t nops = 0;
  for (Lisp_Object tail = ops; CONSP (tail); tail = XCDR (tail))
    nops++;
  specpdl_ref crdt_count = SPECPDL_INDEX ();
  Lisp_Object *arr = xnmalloc (nops + 1, sizeof *arr);
  record_unwind_protect_ptr (xfree, arr);
  ptrdiff_t k = 0;
  for (Lisp_Object tail = ops; CONSP (tail); tail = XCDR (tail))
    arr[k++] = XCAR (tail);
  qsort (arr, nops, sizeof *arr, crdt_item_cmp);
  Lisp_Object sorted = Qnil;
  for (ptrdiff_t t = nops - 1; t >= 0; t--)
    sorted = Fcons (arr[t], sorted);
  xfree (arr);
  unbind_discard_to (crdt_count);
  Lisp_Object merged = crdt_walk_merge (base_items, sorted);
  Lisp_Object pv = VECTORP (published_items)
    ? published_items : CALLN (Fvconcat, published_items);
  Lisp_Object nv = VECTORP (merged)
    ? merged : CALLN (Fvconcat, merged);
  Lisp_Object runs = crdt_publish_runs (pv, nv);
  Lisp_Object cur = published_snap;
  ptrdiff_t nruns = 0;
  for (Lisp_Object tail = runs; CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object run = XCAR (tail);
      cur = crdt_snapshot_replace (cur, XFIXNUM (AREF (run, 0)),
				   XFIXNUM (AREF (run, 1)),
				   AREF (run, 2));
      nruns++;
    }
  Lisp_Object result = make_uninit_vector (3);
  ASET (result, 0, cur);
  ASET (result, 1, make_fixnum (nruns));
  ASET (result, 2, merged);
#ifdef HAVE_MPS
  unbind_to (crdt_park_count, Qnil);
#endif
  return result;
}

DEFUN ("crdt--publish-batch", Fcrdt__publish_batch, Scrdt__publish_batch,
       4, 4, 0,
       doc: /* Publish OPS over BASE-ITEMS onto PUBLISHED-SNAP.
PUBLISHED-ITEMS is the item sequence PUBLISHED-SNAP currently
holds; BASE-ITEMS is the walk base list; OPS is an unsorted list
of insert/delete item vectors.  Returns [NEW-SNAPSHOT NRUNS
MERGED-ITEMS].  Internal bench use (WORKER_VM.md section 60).  */)
  (Lisp_Object published_snap, Lisp_Object published_items,
   Lisp_Object base_items, Lisp_Object ops)
{
  crdt_check_capability ("publish");
  return crdt_publish_batch_impl (published_snap, published_items,
				   base_items, ops);
}

/* Section 61: waiter-indexed delivery in C (bench egwalk_cdeliver.el).
   Ops arrive in caller-given order; an op waits until its
   dependencies (insert: both origin items; delete: target) are
   delivered, registered in a hash keyed by missing dependency id.
   Every BATCH applied ops, the delivered pool is published via
   crdt_publish_batch_impl.  Returns [APPLIED BUFFERED MAXDEPTH
   PENDING FINAL-TEXT RUNS].  */

struct crdt_deliver_ctx
{
  Lisp_Object delivered;	/* id -> t */
  Lisp_Object waiters;		/* missing id -> op list */
  Lisp_Object applied_ids;	/* op vector -> t (eq) */
  Lisp_Object poolall;		/* applied ops, newest first */
  Lisp_Object base_items;
  Lisp_Object published_snap;
  Lisp_Object published_items;
  ptrdiff_t applied, buffered_once, pending, max_depth;
  ptrdiff_t last_pub, runs_total, batch;
};

static bool
crdt_deps_met (struct crdt_deliver_ctx *ctx, Lisp_Object op)
{
  if (crdt_str_eq (AREF (op, 0), ":del"))
    return !NILP (Fgethash (AREF (op, 1), ctx->delivered, Qnil));
  Lisp_Object l = AREF (op, 2), r = AREF (op, 3);
  return (crdt_str_eq (l, "START")
	  || !NILP (Fgethash (l, ctx->delivered, Qnil)))
    && (crdt_str_eq (r, "END")
	|| !NILP (Fgethash (r, ctx->delivered, Qnil)));
}

static void crdt_deliver_apply (struct crdt_deliver_ctx *, Lisp_Object);

static void
crdt_deliver_wake (struct crdt_deliver_ctx *ctx, Lisp_Object oid)
{
  Lisp_Object ws = Fgethash (oid, ctx->waiters, Qnil);
  if (NILP (ws))
    return;
  Fremhash (oid, ctx->waiters);
  for (Lisp_Object tail = ws; CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object w = XCAR (tail);
      if (NILP (Fgethash (w, ctx->applied_ids, Qnil))
	  && crdt_deps_met (ctx, w))
	{
	  ctx->pending--;
	  crdt_deliver_apply (ctx, w);
	}
    }
}

static void
crdt_deliver_apply (struct crdt_deliver_ctx *ctx, Lisp_Object op)
{
  if (!NILP (Fgethash (op, ctx->applied_ids, Qnil)))
    return;
  Fputhash (op, Qt, ctx->applied_ids);
  ctx->applied++;
  ctx->poolall = Fcons (op, ctx->poolall);
  if (!crdt_str_eq (AREF (op, 0), ":del"))
    {
      Fputhash (AREF (op, 0), Qt, ctx->delivered);
      crdt_deliver_wake (ctx, AREF (op, 0));
    }
}

static void
crdt_deliver_arrive (struct crdt_deliver_ctx *ctx, Lisp_Object op)
{
  if (crdt_deps_met (ctx, op))
    {
      crdt_deliver_apply (ctx, op);
      return;
    }
  ctx->buffered_once++;
  ctx->pending++;
  if (ctx->pending > ctx->max_depth)
    ctx->max_depth = ctx->pending;
  if (crdt_str_eq (AREF (op, 0), ":del"))
    {
      Lisp_Object dep = AREF (op, 1);
      Fputhash (dep, Fcons (op, Fgethash (dep, ctx->waiters, Qnil)),
		ctx->waiters);
    }
  else
    {
      Lisp_Object deps[2] = { AREF (op, 2), AREF (op, 3) };
      for (int t = 0; t < 2; t++)
	{
	  Lisp_Object dep = deps[t];
	  if ((t == 0 && crdt_str_eq (dep, "START"))
	      || (t == 1 && crdt_str_eq (dep, "END")))
	    continue;
	  if (NILP (Fgethash (dep, ctx->delivered, Qnil)))
	    Fputhash (dep, Fcons (op, Fgethash (dep, ctx->waiters, Qnil)),
		      ctx->waiters);
	}
    }
}

static void
crdt_deliver_publish (struct crdt_deliver_ctx *ctx)
{
  Lisp_Object res = crdt_publish_batch_impl (ctx->published_snap,
					     ctx->published_items,
					     ctx->base_items,
					     ctx->poolall);
  ctx->published_snap = AREF (res, 0);
  ctx->runs_total += XFIXNUM (AREF (res, 1));
  ctx->published_items = AREF (res, 2);
  ctx->last_pub = ctx->applied;
}

DEFUN ("crdt--deliver", Fcrdt__deliver, Scrdt__deliver, 4, 4, 0,
       doc: /* Deliver OPS in order with waiter-indexed causal buffering.
BASE-SNAP is the published snapshot BASE-ITEMS were taken from;
batch-publish every BATCH applied ops via `crdt--publish-batch'.
Returns [APPLIED BUFFERED-ONCE MAX-DEPTH PENDING FINAL-TEXT RUNS].
Internal bench use (WORKER_VM.md section 61).  */)
  (Lisp_Object base_snap, Lisp_Object base_items,
   Lisp_Object ops, Lisp_Object batch)
{
  crdt_check_capability ("deliver");
  struct crdt_deliver_ctx ctx;
  ctx.delivered = CALLN (Fmake_hash_table, QCtest, Qequal);
  ctx.waiters = CALLN (Fmake_hash_table, QCtest, Qequal);
  ctx.applied_ids = CALLN (Fmake_hash_table, QCtest, Qeq);
  ctx.poolall = Qnil;
  ctx.base_items = base_items;
  ctx.published_snap = Fbuffer_snapshot_fork (base_snap);
  ctx.published_items = base_items;
  ctx.applied = ctx.buffered_once = ctx.pending = ctx.max_depth = 0;
  ctx.last_pub = ctx.runs_total = 0;
  ctx.batch = XFIXNUM (batch);
  Fputhash (make_string ("START", 5), Qt, ctx.delivered);
  Fputhash (make_string ("END", 3), Qt, ctx.delivered);
  for (Lisp_Object cell = base_items; CONSP (cell); cell = XCDR (cell))
    Fputhash (AREF (XCAR (cell), 0), Qt, ctx.delivered);
  for (Lisp_Object tail = ops; CONSP (tail); tail = XCDR (tail))
    {
      crdt_deliver_arrive (&ctx, XCAR (tail));
      if (ctx.batch > 0 && ctx.applied - ctx.last_pub >= ctx.batch)
	crdt_deliver_publish (&ctx);
    }
  crdt_deliver_publish (&ctx);
  Lisp_Object result = make_uninit_vector (6);
  ASET (result, 0, make_fixnum (ctx.applied));
  ASET (result, 1, make_fixnum (ctx.buffered_once));
  ASET (result, 2, make_fixnum (ctx.max_depth));
  ASET (result, 3, make_fixnum (ctx.pending));
  ASET (result, 4, Fbuffer_snapshot_text (ctx.published_snap));
  ASET (result, 5, make_fixnum (ctx.runs_total));
  return result;
}

/* Section 64: reference Eg-walker replay in C (bench
   egwalk_egref_c.el).  Faithful port of section 63's Elisp
   traverse (itself a port of Gentle & Kleppmann's reference
   implementation): records carry CUR (prepare state: -1
   not-yet-inserted, 0 inserted, >=1 delete count) and END
   (effect state: 0 inserted, 1 deleted); each op first moves
   the prepare version to its parents by retreat/advance over
   the storage order, then applies (Fugue integrate for
   inserts).  BASE is a list of [ID TEXT] vectors with ID a
   cons (AGENT . SEQ); OPS are [AGENT SEQ PARENTS TYPE POS
   TEXT] with PARENTS an alist (AGENT . COUNT); ORDER is a
   topological permutation of STORAGE.  Returns final text.
   Internal bench use (WORKER_VM.md section 64).  */

/* Section 72: arena + blocked-list storage.  Records live in a
   stable arena (recs[] by index); document order lives in blocks
   of at most 512 uint32 record ids with prepare_vis / effect_vis
   / effect_chars headers and sparse order_keys for O(1) order
   comparison without a maintained global position.  Ops carry
   their record index directly (lv = storage index), so
   advance/retreat need no hash lookup.  */

struct egw_rec
{
  Lisp_Object id;
  Lisp_Object text;
  int32_t oleft;		/* record index, -1 = none */
  int32_t rparent;		/* record index, -1 = none */
  struct egw_block *blk;	/* containing block */
  uint16_t slot;		/* slot within blk */
  int32_t nops_merged;		/* constituent ops in this record */
  int cur, end;
};

struct egw_block
{
  uint32_t ids[512];		/* record indices, document order */
  uint16_t len;
  uint32_t prepare_vis;		/* records with cur == 0 */
  uint32_t effect_vis;		/* records with end == 0 */
  ptrdiff_t effect_chars;	/* sum of SCHARS over end == 0 */
  uint64_t order_key;		/* sparse order; split takes midpoint */
  ptrdiff_t dir_idx;		/* index in ctx->blocks */
};

struct egw_op
{
  Lisp_Object id;		/* cons (agent . seq) */
  Lisp_Object agent;
  ptrdiff_t agent_idx;		/* index into version-count arrays */
  Lisp_Object vec;		/* original op vector (section 67) */
  int32_t recidx;		/* record created by this insert, -1 */
  int32_t target_recidx;	/* victim record of this delete, -1 */
  ptrdiff_t seq;
  Lisp_Object parents;		/* alist (agent . count) */
  bool is_del;
  ptrdiff_t pos;
  Lisp_Object text;
};

struct egw_ctx
{
  struct egw_rec *recs;
  ptrdiff_t nrecs, recs_cap;
  struct egw_block **blocks;
  ptrdiff_t nblk, blk_cap;
  struct egw_op *ops;		/* parsed ops (for split remaps) */
  ptrdiff_t *agent_ops, *agent_off;
  Lisp_Object *agents;
  ptrdiff_t nagents;
  Lisp_Object effect_snap;	/* streaming output snapshot or nil */
  ptrdiff_t effect_ops;		/* effect ops emitted so far */
};

static bool
crdt_sym_eq (Lisp_Object s, const char *lit)
{
  return SYMBOLP (s) && crdt_str_eq (SYMBOL_NAME (s), lit);
}

static int
crdt_egw_lv_cmp (struct egw_ctx *ctx, ptrdiff_t a, ptrdiff_t b)
{
  Lisp_Object ida = ctx->recs[a].id, idb = ctx->recs[b].id;
  Lisp_Object aa = XCAR (ida), ab = XCAR (idb);
  ptrdiff_t na = SBYTES (aa), nb = SBYTES (ab);
  int c = memcmp (SDATA (aa), SDATA (ab), min (na, nb));
  if (c != 0)
    return c;
  if (na != nb)
    return na < nb ? -1 : 1;
  EMACS_INT sa = XFIXNUM (XCDR (ida)), sb = XFIXNUM (XCDR (idb));
  return sa < sb ? -1 : sa > sb ? 1 : 0;
}

/* Order comparison between two records in document order:
   block order_key first, then slot.  O(1), no index hash.  */
static int
crdt_egw_pos_cmp (struct egw_ctx *ctx, int32_t a, int32_t b)
{
  if (a == b)
    return 0;
  struct egw_block *ba = ctx->recs[a].blk, *bb = ctx->recs[b].blk;
  if (ba != bb)
    return ba->order_key < bb->order_key ? -1 : 1;
  return ctx->recs[a].slot < ctx->recs[b].slot ? -1 : 1;
}

static int32_t crdt_egw_split_record_at (struct egw_ctx *, int32_t,
					 ptrdiff_t);

static void
crdt_egw_find_by_cur_pos (struct egw_ctx *ctx, ptrdiff_t target,
			  struct egw_block **blk_out, ptrdiff_t *dir_out,
			  ptrdiff_t *slot_out)
{
  /* First position with TARGET prepare-visible units before it
     (units are constituent ops; merged records count by
     nops_merged).  Landing inside a merged record splits it at
     the unit boundary (section 77).  */
  if (target <= 0)
    {
      *blk_out = ctx->nblk ? ctx->blocks[0] : NULL;
      *dir_out = 0;
      *slot_out = 0;
      return;
    }
  ptrdiff_t t = target;
  for (ptrdiff_t b = 0; b < ctx->nblk; b++)
    {
      struct egw_block *blk = ctx->blocks[b];
      if (t > blk->prepare_vis)
	{
	  t -= blk->prepare_vis;
	  continue;
	}
      for (ptrdiff_t s = 0; s < blk->len; s++)
	{
	  int32_t ri = (int32_t) blk->ids[s];
	  struct egw_rec *r = &ctx->recs[ri];
	  if (r->cur != 0)
	    continue;
	  if (t == 0)
	    {
	      *blk_out = blk; *dir_out = b; *slot_out = s;
	      return;
	    }
	  if (t < r->nops_merged)
	    {
	      int32_t right = crdt_egw_split_record_at (ctx, ri, t);
	      struct egw_rec *nr = &ctx->recs[right];
	      *blk_out = nr->blk; *dir_out = nr->blk->dir_idx;
	      *slot_out = nr->slot;
	      return;
	    }
	  t -= r->nops_merged;
	  if (t == 0)
	    {
	      *blk_out = blk; *dir_out = b; *slot_out = s + 1;
	      return;
	    }
	}
    }
  if (t == 0 && ctx->nblk > 0)
    {
      struct egw_block *blk = ctx->blocks[ctx->nblk - 1];
      *blk_out = blk; *dir_out = ctx->nblk - 1; *slot_out = blk->len;
      return;
    }
  error ("crdt-egw: document too short for pos");
}

static void
crdt_egw_blk_split (struct egw_ctx *ctx, ptrdiff_t dir)
{
  struct egw_block *b = ctx->blocks[dir];
  struct egw_block *nb = xnmalloc (1, sizeof *nb);
  memset (nb, 0, sizeof *nb);
  ptrdiff_t left_len = b->len / 2;
  ptrdiff_t right_len = b->len - left_len;
  memcpy (nb->ids, b->ids + left_len, right_len * sizeof *nb->ids);
  nb->len = (uint16_t) right_len;
  b->len = (uint16_t) left_len;
  if (ctx->nblk >= ctx->blk_cap)
    {
      ctx->blk_cap = ctx->blk_cap ? ctx->blk_cap * 2 : 16;
      ctx->blocks = xrealloc (ctx->blocks,
			      ctx->blk_cap * sizeof *ctx->blocks);
    }
  memmove (&ctx->blocks[dir + 2], &ctx->blocks[dir + 1],
	   (ctx->nblk - dir - 1) * sizeof *ctx->blocks);
  ctx->blocks[dir + 1] = nb;
  ctx->nblk++;
  for (ptrdiff_t j = dir + 1; j < ctx->nblk; j++)
    ctx->blocks[j]->dir_idx = j;
  uint64_t ka = b->order_key;
  uint64_t kb = (dir + 2 < ctx->nblk) ? ctx->blocks[dir + 2]->order_key
    : ka + (2ULL << 32);
  uint64_t mid = ka + (kb - ka) / 2;
  nb->order_key = mid;
  if (mid <= ka || mid >= kb)
    for (ptrdiff_t j = 0; j < ctx->nblk; j++)
      ctx->blocks[j]->order_key = ((uint64_t) (j + 1)) << 32;
  uint32_t pv_b = 0, ev_b = 0, pv_n = 0, ev_n = 0;
  ptrdiff_t ec_b = 0, ec_n = 0;
  for (ptrdiff_t s = 0; s < b->len; s++)
    {
      struct egw_rec *r = &ctx->recs[b->ids[s]];
      if (r->cur == 0) pv_b += r->nops_merged;
      if (r->end == 0) { ev_b += r->nops_merged; ec_b += SCHARS (r->text); }
    }
  for (ptrdiff_t s = 0; s < nb->len; s++)
    {
      struct egw_rec *r = &ctx->recs[nb->ids[s]];
      r->blk = nb;
      r->slot = (uint16_t) s;
      if (r->cur == 0) pv_n += r->nops_merged;
      if (r->end == 0) { ev_n += r->nops_merged; ec_n += SCHARS (r->text); }
    }
  b->prepare_vis = pv_b; b->effect_vis = ev_b; b->effect_chars = ec_b;
  nb->prepare_vis = pv_n; nb->effect_vis = ev_n; nb->effect_chars = ec_n;
}


/* Section 77: unit-aware find/diff helpers (run merging was
   attempted and reverted: merging constituents with different
   causal histories loses per-constituent origin-left/right-
   parent references that integrate comparisons need, and
   diverges at scale -- see WORKER_VM.md section 77.  The
   split machinery below is retained but inert: nops_merged
   is always 1, so every split call is a no-op.  Block vis
   counts are in constituent units.  */

static void
crdt_egw_blk_add_vis (struct egw_ctx *ctx, int32_t recidx)
{
  struct egw_rec *r = &ctx->recs[recidx];
  if (!r->blk)
    return;
  if (r->cur == 0)
    r->blk->prepare_vis += r->nops_merged;
  if (r->end == 0)
    {
      r->blk->effect_vis += r->nops_merged;
      r->blk->effect_chars += SCHARS (r->text);
    }
}

static void
crdt_egw_blk_sub_vis (struct egw_ctx *ctx, int32_t recidx)
{
  struct egw_rec *r = &ctx->recs[recidx];
  if (!r->blk)
    return;
  if (r->cur == 0)
    r->blk->prepare_vis -= r->nops_merged;
  if (r->end == 0)
    {
      r->blk->effect_vis -= r->nops_merged;
      r->blk->effect_chars -= SCHARS (r->text);
    }
}

static void
crdt_egw_blk_insert_at (struct egw_ctx *ctx, struct egw_block *blk,
			ptrdiff_t dir, ptrdiff_t slot, int32_t recidx)
{
  if (blk->len >= 512)
    {
      crdt_egw_blk_split (ctx, dir);
      ptrdiff_t left_len = ctx->blocks[dir]->len;
      if (slot > left_len)
	{
	  dir++;
	  blk = ctx->blocks[dir];
	  slot -= left_len;
	}
      else
	blk = ctx->blocks[dir];
    }
  memmove (&blk->ids[slot + 1], &blk->ids[slot],
	   (blk->len - slot) * sizeof *blk->ids);
  blk->ids[slot] = (uint32_t) recidx;
  blk->len++;
  for (ptrdiff_t s = slot; s < blk->len; s++)
    {
      ctx->recs[blk->ids[s]].blk = blk;
      ctx->recs[blk->ids[s]].slot = (uint16_t) s;
    }
}

static int32_t
crdt_egw_split_record_at (struct egw_ctx *ctx, int32_t recidx, ptrdiff_t off)
{
  struct egw_rec *rec = &ctx->recs[recidx];
  if (off <= 0 || off >= rec->nops_merged)
    return recidx;
  struct egw_block *blk = rec->blk;
  ptrdiff_t dir = blk->dir_idx, slot = rec->slot;
  int32_t orig_nops = rec->nops_merged;
  int32_t first_seq = (int32_t) XFIXNUM (XCDR (rec->id));
  Lisp_Object agent = XCAR (rec->id);
  crdt_egw_blk_sub_vis (ctx, recidx);
  if (ctx->nrecs >= ctx->recs_cap)
    {
      ctx->recs_cap = ctx->recs_cap ? ctx->recs_cap * 2 : 64;
      ctx->recs = xrealloc (ctx->recs,
			    ctx->recs_cap * sizeof *ctx->recs);
      rec = &ctx->recs[recidx];
    }
  int32_t right = (int32_t) ctx->nrecs++;
  struct egw_rec *nr = &ctx->recs[right];
  nr->text = Fsubstring (rec->text, make_fixnum (off), Qnil);
  nr->oleft = recidx;
  nr->rparent = rec->rparent;
  nr->blk = NULL;
  nr->slot = 0;
  nr->nops_merged = orig_nops - (int32_t) off;
  nr->cur = rec->cur;
  nr->end = rec->end;
  /* Right part id = constituent op's id at first_seq+off.  */
  {
    ptrdiff_t aidx = -1;
    for (ptrdiff_t a = 0; a < ctx->nagents; a++)
      if (crdt_equal (ctx->agents[a], agent))
	{ aidx = a; break; }
    ptrdiff_t s = ctx->agent_off[aidx], e = ctx->agent_off[aidx + 1];
    ptrdiff_t want = first_seq + off;
    while (s < e)
      {
	ptrdiff_t m = (s + e) / 2;
	if (ctx->ops[ctx->agent_ops[m]].seq < want) s = m + 1; else e = m;
      }
    nr->id = ctx->ops[ctx->agent_ops[s]].id;
    /* Remap constituent ops of the right part to the new record. */
    for (ptrdiff_t t = s; t < ctx->agent_off[aidx + 1]
	   && ctx->ops[ctx->agent_ops[t]].seq < first_seq + orig_nops; t++)
      ctx->ops[ctx->agent_ops[t]].recidx = right;
  }
  rec->text = Fsubstring (rec->text, make_fixnum (0), make_fixnum (off));
  rec->nops_merged = (int32_t) off;
  crdt_egw_blk_insert_at (ctx, blk, dir, slot + 1, right);
  crdt_egw_blk_add_vis (ctx, recidx);
  crdt_egw_blk_add_vis (ctx, right);
  for (ptrdiff_t q = 0; q < ctx->nrecs; q++)
    if (q != right && ctx->recs[q].oleft == recidx)
      ctx->recs[q].oleft = right;
  return right;
}

static void
crdt_egw_split_at_seq (struct egw_ctx *ctx, ptrdiff_t aidx, ptrdiff_t seq)
{
  if (seq <= 0 || aidx < 0)
    return;
  ptrdiff_t s = ctx->agent_off[aidx], e = ctx->agent_off[aidx + 1];
  while (s < e)
    {
      ptrdiff_t m = (s + e) / 2;
      if (ctx->ops[ctx->agent_ops[m]].seq < seq) s = m + 1; else e = m;
    }
  if (s >= ctx->agent_off[aidx + 1]
      || ctx->ops[ctx->agent_ops[s]].seq != seq)
    return;
  int32_t ri = ctx->ops[ctx->agent_ops[s]].recidx;
  if (ri < 0)
    return;
  struct egw_rec *rec = &ctx->recs[ri];
  ptrdiff_t off = seq - (ptrdiff_t) XFIXNUM (XCDR (rec->id));
  if (off > 0 && off < rec->nops_merged)
    crdt_egw_split_record_at (ctx, ri, off);
}

static void
crdt_egw_advance1 (struct egw_ctx *ctx, struct egw_op *op)
{
  int32_t ri;
  if (op->is_del)
    {
      ri = op->target_recidx;
      if (ri < 0)
	error ("crdt-egw: advance del without target");
      if (ctx->recs[ri].cur < 0)
	error ("crdt-egw: advance del state");
      if (ctx->recs[ri].cur == 0)
	ctx->recs[ri].blk->prepare_vis -= ctx->recs[ri].nops_merged;
      ctx->recs[ri].cur++;
    }
  else
    {
      ri = op->recidx;
      if (ri < 0)
	error ("crdt-egw: advance ins without record");
      if (ctx->recs[ri].cur == -1)
	{
	  ctx->recs[ri].blk->prepare_vis += ctx->recs[ri].nops_merged;
	  ctx->recs[ri].cur = 0;
	}
      else if (ctx->recs[ri].cur != 0)
	error ("crdt-egw: advance ins state");
      /* cur == 0: sibling constituent already advanced this
	 merged record in the same range; nothing to do.  */
    }
}

static void
crdt_egw_retreat1 (struct egw_ctx *ctx, struct egw_op *op)
{
  int32_t ri;
  if (op->is_del)
    {
      ri = op->target_recidx;
      if (ri < 0)
	error ("crdt-egw: retreat del without target");
      if (ctx->recs[ri].cur < 1)
	error ("crdt-egw: retreat del state");
      if (ctx->recs[ri].cur == 1)
	ctx->recs[ri].blk->prepare_vis += ctx->recs[ri].nops_merged;
      ctx->recs[ri].cur--;
    }
  else
    {
      ri = op->recidx;
      if (ri < 0)
	error ("crdt-egw: retreat ins without record");
      if (ctx->recs[ri].cur == 0)
	{
	  ctx->recs[ri].blk->prepare_vis -= ctx->recs[ri].nops_merged;
	  ctx->recs[ri].cur = -1;
	}
      else if (ctx->recs[ri].cur != -1)
	error ("crdt-egw: retreat ins state");
      /* cur == -1: sibling constituent already retreated this
	 merged record in the same range; nothing to do.  */
    }
}

/* Character offset of (BLK, SLOT) in the effect view.  */
static ptrdiff_t
crdt_egw_effect_char_off (struct egw_ctx *ctx, struct egw_block *blk,
			  ptrdiff_t slot)
{
  ptrdiff_t off = 0;
  for (ptrdiff_t b = 0; b < blk->dir_idx; b++)
    off += ctx->blocks[b]->effect_chars;
  for (ptrdiff_t s = 0; s < slot; s++)
    if (ctx->recs[blk->ids[s]].end == 0)
      off += SCHARS (ctx->recs[blk->ids[s]].text);
  return off;
}

static void
crdt_egw_apply1 (struct egw_ctx *ctx, struct egw_op *op)
{
  struct egw_block *cblk;
  ptrdiff_t cdir, cslot;
  crdt_egw_find_by_cur_pos (ctx, op->pos, &cblk, &cdir, &cslot);
  if (op->is_del)
    {
      for (;;)
	{
	  while (cblk && cslot >= cblk->len)
	    {
	      cdir++;
	      cblk = cdir < ctx->nblk ? ctx->blocks[cdir] : NULL;
	      cslot = 0;
	    }
	  if (!cblk)
	    error ("crdt-egw: delete falls off end");
	  int32_t ri = (int32_t) cblk->ids[cslot];
	  if (ctx->recs[ri].cur == 0)
	    {
	      if (ctx->recs[ri].nops_merged > 1)
		{
		  crdt_egw_split_record_at (ctx, ri, 1);
		  cblk = ctx->recs[ri].blk;
		  cdir = cblk->dir_idx;
		  cslot = ctx->recs[ri].slot;
		}
	      bool was_visible = ctx->recs[ri].end == 0;
	      Lisp_Object victim_text = ctx->recs[ri].text;
	      ptrdiff_t beg = -1;
	      if (was_visible && !NILP (ctx->effect_snap))
		beg = crdt_egw_effect_char_off (ctx, cblk, cslot);
	      ctx->recs[ri].cur = 1;
	      cblk->prepare_vis--;
	      if (was_visible)
		{
		  ctx->recs[ri].end = 1;
		  cblk->effect_vis--;
		  cblk->effect_chars -= SCHARS (victim_text);
		  if (beg >= 0)
		    {
		      ctx->effect_snap
			= crdt_snapshot_replace (ctx->effect_snap, beg,
						 beg + SCHARS (victim_text),
						 make_string ("", 0));
		      ctx->effect_ops++;
		    }
		}
	      op->target_recidx = ri;
	      return;
	    }
	  cslot++;
	  if (cslot >= cblk->len)
	    {
	      cdir++;
	      cblk = cdir < ctx->nblk ? ctx->blocks[cdir] : NULL;
	      cslot = 0;
	    }
	}
    }
  int32_t oleft = -1;
  if (cblk)
    {
      if (cslot > 0)
	oleft = (int32_t) cblk->ids[cslot - 1];
      else if (cdir > 0)
	{
	  struct egw_block *pb = ctx->blocks[cdir - 1];
	  oleft = (int32_t) pb->ids[pb->len - 1];
	}
    }
  int32_t rparent = -1;
  {
    struct egw_block *b = cblk;
    ptrdiff_t d = cdir, s = cslot;
    bool found = false;
    while (b && !found)
      {
	while (s < b->len)
	  {
	    int32_t nx = (int32_t) b->ids[s];
	    if (ctx->recs[nx].cur != -1)
	      {
		if (ctx->recs[nx].oleft == oleft)
		  rparent = nx;
		found = true;
		break;
	      }
	    s++;
	  }
	if (!found)
	  {
	    d++;
	    b = d < ctx->nblk ? ctx->blocks[d] : NULL;
	    s = 0;
	  }
      }
  }
  if (ctx->nrecs >= ctx->recs_cap)
    {
      ctx->recs_cap = ctx->recs_cap ? ctx->recs_cap * 2 : 64;
      ctx->recs = xrealloc (ctx->recs,
			    ctx->recs_cap * sizeof *ctx->recs);
    }
  int32_t newri = (int32_t) ctx->nrecs++;
  op->recidx = newri;
  struct egw_rec *rec = &ctx->recs[newri];
  rec->id = op->id;
  rec->text = op->text;
  rec->oleft = oleft;
  rec->rparent = rparent;
  rec->blk = NULL;
  rec->slot = 0;
  rec->nops_merged = 1;
  rec->cur = 0;
  rec->end = 0;
  /* Normalize a cursor sitting at a block end (slot == len) to
     the next block's start, so the integrate guard below sees
     the record actually at the cursor (section 74).  */
  while (cblk && cslot >= cblk->len)
    {
      cdir++;
      cblk = cdir < ctx->nblk ? ctx->blocks[cdir] : NULL;
      cslot = 0;
    }
  /* Fugue integrate: scan concurrent (cur == -1) records.  */
  if (cblk && cslot < cblk->len
      && ctx->recs[cblk->ids[cslot]].cur == -1)
    {
      bool scanning = false;
      ptrdiff_t dir = cdir, slot = cslot;
      for (;;)
	{
	  struct egw_block *blk = dir < ctx->nblk ? ctx->blocks[dir] : NULL;
	  if (!blk || slot >= blk->len)
	    break;
	  int32_t ori = (int32_t) blk->ids[slot];
	  struct egw_rec *other = &ctx->recs[ori];
	  if (other->cur != -1)
	    break;
	  bool stop = false;
	  if (other->oleft == oleft)
	    {
	      int orc;
	      if (other->rparent == -1 && rparent == -1)
		orc = 0;
	      else if (other->rparent == -1)
		orc = 1;
	      else if (rparent == -1)
		orc = -1;
	      else
		orc = crdt_egw_pos_cmp (ctx, other->rparent, rparent);
	      if (orc == 0 && crdt_egw_lv_cmp (ctx, newri, ori) < 0)
		stop = true;
	      else
		scanning = orc < 0;
	    }
	  else if (other->oleft == -1)
	    {
	      if (oleft != -1)
		stop = true;
	    }
	  else if (oleft != -1
		   && crdt_egw_pos_cmp (ctx, other->oleft, oleft) < 0)
	    stop = true;
	  if (stop)
	    break;
	  slot++;
	  if (slot >= blk->len)
	    {
	      dir++;
	      slot = 0;
	    }
	  if (!scanning)
	    {
	      cblk = dir < ctx->nblk ? ctx->blocks[dir] : NULL;
	      cdir = dir;
	      cslot = slot;
	    }
	}
    }
  if (!cblk && ctx->nblk == 0)
    {
      cblk = xnmalloc (1, sizeof *cblk);
      memset (cblk, 0, sizeof *cblk);
      cblk->order_key = (1ULL << 32);
      cblk->dir_idx = 0;
      if (ctx->nblk >= ctx->blk_cap)
	{
	  ctx->blk_cap = ctx->blk_cap ? ctx->blk_cap * 2 : 16;
	  ctx->blocks = xrealloc (ctx->blocks,
				  ctx->blk_cap * sizeof *ctx->blocks);
	}
      ctx->blocks[0] = cblk;
      ctx->nblk = 1;
      cdir = 0;
      cslot = 0;
    }
  else if (!cblk)
    {
      /* Integrate advanced the cursor past the last record:
	 insert at the end of the last block.  */
      cdir = ctx->nblk - 1;
      cblk = ctx->blocks[cdir];
      cslot = cblk->len;
    }
  if (cblk->len >= 512)
    {
      /* Split a full block first so the ids memmove below stays
	 within the inline array; re-decide the half by slot.  */
      crdt_egw_blk_split (ctx, cdir);
      ptrdiff_t left_len = ctx->blocks[cdir]->len;
      if (cslot > left_len)
	{
	  cdir++;
	  cblk = ctx->blocks[cdir];
	  cslot -= left_len;
	}
      else
	cblk = ctx->blocks[cdir];
    }
  memmove (&cblk->ids[cslot + 1], &cblk->ids[cslot],
	   (cblk->len - cslot) * sizeof *cblk->ids);
  cblk->ids[cslot] = (uint32_t) newri;
  cblk->len++;
  for (ptrdiff_t s = cslot; s < cblk->len; s++)
    {
      ctx->recs[cblk->ids[s]].blk = cblk;
      ctx->recs[cblk->ids[s]].slot = (uint16_t) s;
    }
  crdt_egw_blk_add_vis (ctx, newri);
  if (cblk->len > 512)
    crdt_egw_blk_split (ctx, cdir);
  if (!NILP (ctx->effect_snap))
    {
      struct egw_rec *nr = &ctx->recs[newri];
      ptrdiff_t beg = crdt_egw_effect_char_off (ctx, nr->blk, nr->slot);
      ctx->effect_snap = crdt_snapshot_replace (ctx->effect_snap, beg,
						beg, op->text);
      ctx->effect_ops++;
    }
}

/* Section 68 helpers shared by the replay DEFUNs and by
   `crdt--pdeliver' (incremental replay across publishes).
   Caller must have parked the arena: the parsed ops/records
   arrays hold Lisp_Objects in malloc memory.  */

static ptrdiff_t
crdt_egw_register_agent (Lisp_Object agent_map, Lisp_Object agent,
			 Lisp_Object **agents, ptrdiff_t *nagents,
			 ptrdiff_t *cap)
{
  Lisp_Object v = Fgethash (agent, agent_map, Qnil);
  if (!NILP (v))
    return XFIXNUM (v);
  ptrdiff_t idx = *nagents;
  Fputhash (agent, make_fixnum (idx), agent_map);
  if (idx >= *cap)
    {
      *cap = *cap ? *cap * 2 : 8;
      *agents = xrealloc (*agents, *cap * sizeof **agents);
    }
  (*agents)[idx] = agent;
  *nagents = idx + 1;
  return idx;
}

/* Section 98: parse-internal unwind cleanup.  The agents
   array is updated after every register call (it may have
   been reallocated); on successful return the handlers are
   discarded and ownership passes to the caller's §87 layer. */
struct crdt_parse_cleanup
{
  void *ptrs[5];	/* ops, agents, par_counts, agent_off, agent_ops */
};

static void
crdt_parse_cleanup_fn (void *p)
{
  struct crdt_parse_cleanup *c = p;
  for (int i = 0; i < 5; i++)
    if (c->ptrs[i])
      xfree (c->ptrs[i]);
}

static void
crdt_egw_parse_ops (Lisp_Object storage, struct egw_op **ops_out,
		    ptrdiff_t *nops_out, Lisp_Object *opmap_out,
		    Lisp_Object **agents_out, ptrdiff_t *nagents_out,
		    ptrdiff_t **par_counts_out, ptrdiff_t *stride_out,
		    ptrdiff_t **agent_ops_out, ptrdiff_t **agent_off_out,
		    Lisp_Object *id_anchor_out)
{
  struct crdt_parse_cleanup pcleanup;
  memset (&pcleanup, 0, sizeof pcleanup);
  specpdl_ref pcount = SPECPDL_INDEX ();
  record_unwind_protect_ptr (crdt_parse_cleanup_fn, &pcleanup);
  ptrdiff_t nops = 0;
  for (Lisp_Object tail = storage; CONSP (tail); tail = XCDR (tail))
    nops++;
  struct egw_op *ops = xnmalloc (nops + 1, sizeof *ops);
  pcleanup.ptrs[0] = ops;
  Lisp_Object opmap = CALLN (Fmake_hash_table, QCtest, Qeq);
  Lisp_Object agent_map = CALLN (Fmake_hash_table, QCtest, Qequal);
  Lisp_Object *agents = NULL;
  ptrdiff_t nagents = 0, agents_cap = 0;
  Lisp_Object id_anchor = Qnil;
  ptrdiff_t k = 0;
  for (Lisp_Object tail = storage; CONSP (tail); tail = XCDR (tail), k++)
    {
      Lisp_Object ov = XCAR (tail);
      struct egw_op *op = &ops[k];
      op->vec = ov;
      op->recidx = -1;
      op->target_recidx = -1;
      op->agent = AREF (ov, 0);
      op->agent_idx = crdt_egw_register_agent (agent_map, op->agent,
					       &agents, &nagents,
					       &agents_cap);
      pcleanup.ptrs[1] = agents;
      op->seq = XFIXNUM (AREF (ov, 1));
      op->id = Fcons (op->agent, make_fixnum (op->seq));
      id_anchor = Fcons (op->id, id_anchor);
      op->parents = AREF (ov, 2);
      for (Lisp_Object cell = op->parents; CONSP (cell);
	   cell = XCDR (cell))
	{
	  Lisp_Object pair = XCAR (cell);
	  if (CONSP (pair))
	    {
	      crdt_egw_register_agent (agent_map, XCAR (pair), &agents,
				       &nagents, &agents_cap);
	      pcleanup.ptrs[1] = agents;
	    }
	}
      op->is_del = crdt_sym_eq (AREF (ov, 3), "del");
      op->pos = XFIXNUM (AREF (ov, 4));
      op->text = AREF (ov, 5);
      Fputhash (ov, make_fixnum (k), opmap);
    }
  ptrdiff_t stride = nagents > 0 ? nagents : 1;
  ptrdiff_t *par_counts = xnmalloc ((nops + 1) * stride,
				    sizeof *par_counts);
  pcleanup.ptrs[2] = par_counts;
  memset (par_counts, 0, (nops + 1) * stride * sizeof *par_counts);
  for (ptrdiff_t i = 0; i < nops; i++)
    for (Lisp_Object cell = ops[i].parents; CONSP (cell);
	 cell = XCDR (cell))
      {
	Lisp_Object pair = XCAR (cell);
	if (CONSP (pair))
	  {
	    Lisp_Object v = Fgethash (XCAR (pair), agent_map, Qnil);
	    par_counts[i * stride + XFIXNUM (v)] = XFIXNUM (XCDR (pair));
	  }
      }
  /* Per-agent op-index slices in storage order (seq-ascending,
     as storage is topological).  Section 70 range diffs look
     up seq intervals in these slices.  */
  ptrdiff_t *agent_off = xnmalloc (nagents + 1, sizeof *agent_off);
  pcleanup.ptrs[3] = agent_off;
  memset (agent_off, 0, (nagents + 1) * sizeof *agent_off);
  for (ptrdiff_t i = 0; i < nops; i++)
    agent_off[ops[i].agent_idx + 1]++;
  for (ptrdiff_t a = 0; a < nagents; a++)
    agent_off[a + 1] += agent_off[a];
  ptrdiff_t *agent_ops = xnmalloc (nops + 1, sizeof *agent_ops);
  pcleanup.ptrs[4] = agent_ops;
  {
    ptrdiff_t *fill = xnmalloc (nagents + 1, sizeof *fill);
    memcpy (fill, agent_off, (nagents + 1) * sizeof *fill);
    for (ptrdiff_t i = 0; i < nops; i++)
      agent_ops[fill[ops[i].agent_idx]++] = i;
    xfree (fill);
  }
  *ops_out = ops;
  *nops_out = nops;
  *opmap_out = opmap;
  *agents_out = agents;
  *nagents_out = nagents;
  *par_counts_out = par_counts;
  *stride_out = stride;
  *agent_ops_out = agent_ops;
  *agent_off_out = agent_off;
  *id_anchor_out = id_anchor;
  unbind_discard_to (pcount);
}

static void
crdt_egw_init_ctx (struct egw_ctx *ctx, Lisp_Object base)
{
  memset (ctx, 0, sizeof *ctx);
  ctx->effect_snap = Qnil;
  ptrdiff_t nbase = 0;
  for (Lisp_Object tail = base; CONSP (tail); tail = XCDR (tail))
    nbase++;
  ctx->recs_cap = nbase + 16;
  ctx->recs = xnmalloc (ctx->recs_cap, sizeof *ctx->recs);
  int32_t prev_rec = -1;
  for (Lisp_Object tail = base; CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object b = XCAR (tail);
      struct egw_rec *rec = &ctx->recs[ctx->nrecs];
      rec->id = AREF (b, 0);
      rec->text = AREF (b, 1);
      rec->oleft = prev_rec;
      rec->rparent = -1;
      rec->blk = NULL;
      rec->slot = 0;
      rec->nops_merged = 1;
      rec->cur = 0;
      rec->end = 0;
      prev_rec = (int32_t) ctx->nrecs;
      ctx->nrecs++;
    }
  /* Chunk base records into blocks of 256.  */
  if (ctx->nrecs > 0)
    {
      ctx->blk_cap = (ctx->nrecs + 255) / 256 + 8;
      ctx->blocks = xnmalloc (ctx->blk_cap, sizeof *ctx->blocks);
      for (ptrdiff_t s = 0; s < ctx->nrecs; s += 256)
	{
	  struct egw_block *blk = xnmalloc (1, sizeof *blk);
	  memset (blk, 0, sizeof *blk);
	  ptrdiff_t e = s + 256 < ctx->nrecs ? s + 256 : ctx->nrecs;
	  blk->len = (uint16_t) (e - s);
	  blk->dir_idx = ctx->nblk;
	  blk->order_key = ((uint64_t) (ctx->nblk + 1)) << 32;
	  ptrdiff_t chars = 0;
	  for (ptrdiff_t i = s; i < e; i++)
	    {
	      blk->ids[i - s] = (uint32_t) i;
	      ctx->recs[i].blk = blk;
	      ctx->recs[i].slot = (uint16_t) (i - s);
	      chars += SCHARS (ctx->recs[i].text);
	    }
	  blk->prepare_vis = blk->len;
	  blk->effect_vis = blk->len;
	  blk->effect_chars = chars;
	  ctx->blocks[ctx->nblk++] = blk;
	}
    }
}

static int
crdt_egw_idx_cmp (const void *pa, const void *pb)
{
  ptrdiff_t a = *(const ptrdiff_t *) pa, b = *(const ptrdiff_t *) pb;
  return a < b ? -1 : a > b ? 1 : 0;
}

static void
crdt_egw_traverse (struct egw_ctx *ctx, struct egw_op *ops,
		   ptrdiff_t nops, ptrdiff_t *par_counts,
		   ptrdiff_t stride, ptrdiff_t *cur_counts,
		   ptrdiff_t *agent_ops, ptrdiff_t *agent_off,
		   ptrdiff_t nagents,
		   ptrdiff_t *indices, ptrdiff_t nindices)
{
  /* Frontier/range diff (section 70): per agent, retreat set is
     seqs in [par, cur) and advance set is [cur, par).  Collect
     from the per-agent storage slices (binary search by seq),
     sort by storage index, retreat in reverse storage order
     and advance in storage order, exactly as the full scans
     did.  Work is proportional to the diff sizes, not nops.  */
  ptrdiff_t *buf = xnmalloc (nops + 1, sizeof *buf);
  for (ptrdiff_t oi = 0; oi < nindices; oi++)
    {
      maybe_quit ();
      ptrdiff_t opi = indices[oi];
      struct egw_op *op = &ops[opi];
      ptrdiff_t *par = &par_counts[opi * stride];
      for (int phase = 0; phase < 2; phase++)
	{
	  for (ptrdiff_t a = 0; a < nagents; a++)
	    {
	      ptrdiff_t lo_b = phase == 0 ? par[a] : cur_counts[a];
	      ptrdiff_t hi_b = phase == 0 ? cur_counts[a] : par[a];
	      if (hi_b > lo_b)
		{
		  crdt_egw_split_at_seq (ctx, a, lo_b);
		  crdt_egw_split_at_seq (ctx, a, hi_b);
		}
	    }
	  ptrdiff_t nbuf = 0;
	  for (ptrdiff_t a = 0; a < nagents; a++)
	    {
	      ptrdiff_t lo = phase == 0 ? par[a] : cur_counts[a];
	      ptrdiff_t hi = phase == 0 ? cur_counts[a] : par[a];
	      if (hi <= lo)
		continue;
	      ptrdiff_t s = agent_off[a], e = agent_off[a + 1];
	      while (s < e)
		{
		  ptrdiff_t m = (s + e) / 2;
		  if (ops[agent_ops[m]].seq < lo) s = m + 1; else e = m;
		}
	      for (ptrdiff_t t = s; t < agent_off[a + 1]
		     && ops[agent_ops[t]].seq < hi; t++)
		buf[nbuf++] = agent_ops[t];
	    }
	  if (nbuf > 1)
	    qsort (buf, nbuf, sizeof *buf, crdt_egw_idx_cmp);
	  if (phase == 0)
	    for (ptrdiff_t i = nbuf - 1; i >= 0; i--)
	      crdt_egw_retreat1 (ctx, &ops[buf[i]]);
	  else
	    for (ptrdiff_t i = 0; i < nbuf; i++)
	      crdt_egw_advance1 (ctx, &ops[buf[i]]);
	}
      crdt_egw_apply1 (ctx, op);
      memcpy (cur_counts, par, stride * sizeof *cur_counts);
      cur_counts[op->agent_idx] = op->seq + 1;
    }
  xfree (buf);
}

static Lisp_Object
crdt_egw_visible_items (struct egw_ctx *ctx)
{
  Lisp_Object out = Qnil;
  for (ptrdiff_t b = ctx->nblk - 1; b >= 0; b--)
    {
      struct egw_block *blk = ctx->blocks[b];
      for (ptrdiff_t s = blk->len - 1; s >= 0; s--)
	{
	  struct egw_rec *r = &ctx->recs[blk->ids[s]];
	  if (r->end == 0)
	    {
	      Lisp_Object it = make_uninit_vector (2);
	      ASET (it, 0, r->id);
	      ASET (it, 1, r->text);
	      out = Fcons (it, out);
	    }
	}
    }
  return out;
}

static void
crdt_egw_free_ctx (struct egw_ctx *ctx)
{
  xfree (ctx->recs);
  for (ptrdiff_t b = 0; b < ctx->nblk; b++)
    xfree (ctx->blocks[b]);
  xfree (ctx->blocks);
}

/* Section 87: unwind cleanup for replay allocations, so
   quit/error exits free what the success path frees. */
struct crdt_replay_cleanup
{
  void *ptrs[7];
  struct egw_ctx *ctx;
};

static void
crdt_replay_cleanup_fn (void *p)
{
  struct crdt_replay_cleanup *c = p;
  for (int i = 0; i < 7; i++)
    if (c->ptrs[i])
      xfree (c->ptrs[i]);
  if (c->ctx)
    crdt_egw_free_ctx (c->ctx);
}

/* Section 66: version diffs by integer count arrays.  Agents
   (from ops and parent alists) get small indices at parse time;
   per-op parent counts and the current-version counts are
   plain ptrdiff_t arrays, replacing the section 64 per-op
   alist assoc lookups.  WANT_ITEMS selects the result form:
   final text, or the visible [ID TEXT] item list.  */
static Lisp_Object
crdt_egwalk_replay_impl (Lisp_Object base, Lisp_Object storage,
			 Lisp_Object order, bool want_items)
{
  crdt_check_capability ("deliver");
#ifdef HAVE_MPS
  /* Ops/records arrays hold Lisp_Objects in malloc memory, which
     are not GC roots; MPS may move those objects and leave the
     copies here stale (section 67).  Park the arena (no motion,
     no collection) for the duration; released on return and on
     unwind.  */
  specpdl_ref crdt_park_count = SPECPDL_INDEX ();
  igc_park_arena ();
#endif
  struct crdt_replay_cleanup cleanup;
  memset (&cleanup, 0, sizeof cleanup);
  specpdl_ref crdt_count = SPECPDL_INDEX ();
  record_unwind_protect_ptr (crdt_replay_cleanup_fn, &cleanup);
  struct egw_op *ops;
  ptrdiff_t nops, nagents, stride;
  Lisp_Object *agents, opmap, id_anchor;
  ptrdiff_t *par_counts;
  ptrdiff_t *agent_ops, *agent_off;
  crdt_egw_parse_ops (storage, &ops, &nops, &opmap, &agents, &nagents,
		      &par_counts, &stride, &agent_ops, &agent_off,
		      &id_anchor);
  cleanup.ptrs[0] = ops;
  cleanup.ptrs[1] = agents;
  cleanup.ptrs[2] = par_counts;
  cleanup.ptrs[3] = agent_ops;
  cleanup.ptrs[4] = agent_off;
  struct egw_ctx ctx;
  cleanup.ctx = &ctx;
  crdt_egw_init_ctx (&ctx, base);
  ctx.ops = ops;
  ctx.agent_ops = agent_ops;
  ctx.agent_off = agent_off;
  ctx.agents = agents;
  ctx.nagents = nagents;
  ptrdiff_t *order_idx = xnmalloc (nops + 1, sizeof *order_idx);
  cleanup.ptrs[5] = order_idx;
  ptrdiff_t norder = 0;
  for (Lisp_Object tail = order; CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object v = Fgethash (XCAR (tail), opmap, Qnil);
      if (NILP (v))
	error ("crdt-egw: order op not in storage");
      order_idx[norder++] = XFIXNUM (v);
    }
  ptrdiff_t *cur_counts = xnmalloc (stride, sizeof *cur_counts);
  cleanup.ptrs[6] = cur_counts;
  memset (cur_counts, 0, stride * sizeof *cur_counts);
  crdt_egw_traverse (&ctx, ops, nops, par_counts, stride, cur_counts,
		     agent_ops, agent_off, nagents, order_idx, norder);
  Lisp_Object result;
  if (want_items)
    result = crdt_egw_visible_items (&ctx);
  else
    {
      ptrdiff_t ntexts = 0;
      for (ptrdiff_t b = 0; b < ctx.nblk; b++)
	for (ptrdiff_t s = 0; s < ctx.blocks[b]->len; s++)
	  if (ctx.recs[ctx.blocks[b]->ids[s]].end == 0)
	    ntexts++;
      specpdl_ref tcount = SPECPDL_INDEX ();
      Lisp_Object *targs = xnmalloc (ntexts + 1, sizeof *targs);
      record_unwind_protect_ptr (xfree, targs);
      ptrdiff_t ti = 0;
      for (ptrdiff_t b = 0; b < ctx.nblk; b++)
	for (ptrdiff_t s = 0; s < ctx.blocks[b]->len; s++)
	  if (ctx.recs[ctx.blocks[b]->ids[s]].end == 0)
	    targs[ti++] = ctx.recs[ctx.blocks[b]->ids[s]].text;
      result = Fconcat (ntexts, targs);
      xfree (targs);
      unbind_discard_to (tcount);
    }
  xfree (par_counts);
  xfree (cur_counts);
  xfree (ops);
  xfree (agents);
  xfree (agent_ops);
  xfree (agent_off);
  xfree (order_idx);
  crdt_egw_free_ctx (&ctx);
  unbind_discard_to (crdt_count);
#ifdef HAVE_MPS
  unbind_to (crdt_park_count, Qnil);
#endif
  return result;
}

DEFUN ("crdt--egwalk-replay", Fcrdt__egwalk_replay, Scrdt__egwalk_replay,
       3, 3, 0,
       doc: /* Replay Eg-walker OPS over BASE and return final text.
BASE is a list of [ID TEXT] vectors, ID a cons (AGENT . SEQ).
STORAGE is a list of ops [AGENT SEQ PARENTS TYPE POS TEXT] in
storage (topological) order; ORDER is a topological permutation
of STORAGE.  PARENTS is an alist (AGENT . COUNT).  Internal
bench use (WORKER_VM.md sections 64/66).  */)
  (Lisp_Object base, Lisp_Object storage, Lisp_Object order)
{
  return crdt_egwalk_replay_impl (base, storage, order, false);
}

DEFUN ("crdt--egwalk-replay-items", Fcrdt__egwalk_replay_items,
       Scrdt__egwalk_replay_items, 3, 3, 0,
       doc: /* Replay Eg-walker OPS over BASE, return visible items.
Like `crdt--egwalk-replay' but returns the list of visible
[ID TEXT] item vectors in document order (for publish runs).
Internal bench use (WORKER_VM.md section 66).  */)
  (Lisp_Object base, Lisp_Object storage, Lisp_Object order)
{
  return crdt_egwalk_replay_impl (base, storage, order, true);
}

/* Section 67: paper-op delivery in C (bench egwalk_pdeliver_c.el).
   Waiter-indexed causal buffering over parent-version counts:
   a waiting op registers once per lagging agent under key
   (agent . parent-count); when an agent's delivered prefix
   reaches that count the bucket is woken and ops whose counts
   are all met apply (recursively, C stack).  Batch publish
   replays the delivered pool through the section 66 impl and
   applies publish runs to the snapshot, as in section 61.  */

struct crdt_pdeliver_ctx
{
  struct egw_op *ops;
  ptrdiff_t nops, nagents, stride;
  ptrdiff_t *par_counts;	/* nops x stride */
  ptrdiff_t *agent_ops;		/* per-agent op indices by seq */
  ptrdiff_t *agent_off;		/* per-agent slice offsets */
  Lisp_Object *agents;		/* agent string by index */
  ptrdiff_t *delivered_counts;
  bool *applied;
  bool *queued;		/* section 86: op registered as waiter */
  struct egw_ctx rctx;		/* persistent replay context */
  ptrdiff_t *replay_cur;	/* replay prepare counts */
  bool *in_replay;		/* op already traversed by replay */
  Lisp_Object waiters;
  Lisp_Object base_pairs;
  Lisp_Object published_snap;
  ptrdiff_t effect_ops_done;
  ptrdiff_t applied_count, buffered_once, pending, max_depth;
  ptrdiff_t last_pub, runs_total, batch;
};

static bool
crdt_pd_deps_met (struct crdt_pdeliver_ctx *ctx, ptrdiff_t oi)
{
  ptrdiff_t *par = &ctx->par_counts[oi * ctx->stride];
  for (ptrdiff_t a = 0; a < ctx->nagents; a++)
    if (ctx->delivered_counts[a] < par[a])
      return false;
  return true;
}

static void crdt_pd_apply (struct crdt_pdeliver_ctx *, ptrdiff_t);

static void
crdt_pd_apply (struct crdt_pdeliver_ctx *ctx, ptrdiff_t oi)
{
  if (ctx->applied[oi])
    return;
  ctx->applied[oi] = true;
  ctx->queued[oi] = false;
  ctx->applied_count++;
  struct egw_op *op = &ctx->ops[oi];
  ctx->delivered_counts[op->agent_idx] = op->seq + 1;
  Lisp_Object key = Fcons (op->agent, make_fixnum (op->seq + 1));
  Lisp_Object ws = Fgethash (key, ctx->waiters, Qnil);
  if (!NILP (ws))
    {
      Fremhash (key, ctx->waiters);
      for (Lisp_Object tail = ws; CONSP (tail); tail = XCDR (tail))
	{
	  ptrdiff_t wi = XFIXNUM (XCAR (tail));
	  if (!ctx->applied[wi] && crdt_pd_deps_met (ctx, wi))
	    {
	      ctx->pending--;
	      crdt_pd_apply (ctx, wi);
	    }
	}
    }
}

static void
crdt_pd_arrive (struct crdt_pdeliver_ctx *ctx, ptrdiff_t oi)
{
  /* Section 86: duplicate arrivals are ignored.  A second
     buffered registration would leak the pending count
     (the wake path decrements pending only for ops not
     yet applied, and the first registration applies it). */
  if (ctx->applied[oi] || ctx->queued[oi])
    return;
  if (crdt_pd_deps_met (ctx, oi))
    {
      crdt_pd_apply (ctx, oi);
      return;
    }
  ctx->queued[oi] = true;
  ctx->buffered_once++;
  ctx->pending++;
  if (ctx->pending > ctx->max_depth)
    ctx->max_depth = ctx->pending;
  ptrdiff_t *par = &ctx->par_counts[oi * ctx->stride];
  for (ptrdiff_t a = 0; a < ctx->nagents; a++)
    if (par[a] > ctx->delivered_counts[a])
      {
	Lisp_Object key = Fcons (ctx->agents[a], make_fixnum (par[a]));
	Fputhash (key, Fcons (make_fixnum (oi),
			      Fgethash (key, ctx->waiters, Qnil)),
		  ctx->waiters);
      }
}

static void
crdt_pd_publish (struct crdt_pdeliver_ctx *ctx)
{
  /* Incremental replay with effect-index streaming (section 69):
     traverse only ops applied since the last publish, in storage
     order, continuing the persistent replay context; apply1
     emits each transformed op directly onto the snapshot rope
     at its effect index.  No visible-list rebuild and no
     publish-runs diff.  The published snapshot always equals
     the visible records of the replay context.  */
  ptrdiff_t *delta = xnmalloc (ctx->nops + 1, sizeof *delta);
  ptrdiff_t ndelta = 0;
  for (ptrdiff_t i = 0; i < ctx->nops; i++)
    if (ctx->applied[i] && !ctx->in_replay[i])
      delta[ndelta++] = i;
  ctx->rctx.effect_snap = ctx->published_snap;
  crdt_egw_traverse (&ctx->rctx, ctx->ops, ctx->nops, ctx->par_counts,
		     ctx->stride, ctx->replay_cur,
		     ctx->agent_ops, ctx->agent_off, ctx->nagents,
		     delta, ndelta);
  for (ptrdiff_t i = 0; i < ndelta; i++)
    ctx->in_replay[delta[i]] = true;
  xfree (delta);
  ctx->published_snap = ctx->rctx.effect_snap;
  ctx->rctx.effect_snap = Qnil;
  ctx->runs_total += ctx->rctx.effect_ops - ctx->effect_ops_done;
  ctx->effect_ops_done = ctx->rctx.effect_ops;
  ctx->last_pub = ctx->applied_count;
}


/* Section 94: per-VM capability gate.  Nil caps means
   unrestricted (backwards compatible); a non-nil alist
   whitelists only capabilities with non-nil values.
   Section 132: the creation-time mask (current_vm->cap_mask,
   set only for isolated VMs) is consulted in addition, so a
   worker that rewrites its own caps variable can tighten but
   never loosen past the creator's grant at creation.  The main
   VM's mask is never a cons, so main-VM behavior is unchanged.  */

/* Section 237: loader-enforced process capability mask.
   When the environment variable EMACS_CRDT_CAP_MASK is
   set (comma-separated capability names granted, empty
   meaning none), it is parsed once at startup into an
   alist and consulted by crdt_check_capability in
   addition to the VM mask and the caps variable, so
   code inside a restricted child process cannot widen
   its own grants by rewriting crdt-vm-capabilities
   (sections 114/131: in-process masks are cooperative;
   this one is applied by the loader before any Lisp
   runs).  Unset env leaves behavior unchanged.  */
static Lisp_Object crdt_process_cap_mask;
static bool crdt_process_cap_mask_set;
static bool crdt_process_cap_mask_tried;

static void
crdt_init_process_cap_mask (void)
{
  const char *env = getenv ("EMACS_CRDT_CAP_MASK");
  if (!env)
    return;
  crdt_process_cap_mask_set = true;
  crdt_process_cap_mask = Qnil;
  char *copy = xstrdup (env);
	for (char *tok = strtok (copy, ","); tok; tok = strtok (NULL, ","))
	  {
	    /* Section 239: trim blanks around each name.  */
	    while (*tok == ' ' || *tok == '\t')
	      tok++;
	    char *end = tok + strlen (tok);
	    while (end > tok && (end[-1] == ' ' || end[-1] == '\t'))
	      *--end = '\0';
	    if (*tok)
	      crdt_process_cap_mask
		= Fcons (list2 (intern (tok), Qt), crdt_process_cap_mask);
	  }
  xfree (copy);
}
static void
crdt_check_capability (const char *capname)
{
	/* Section 237: lazy init -- syms_of_buffer runs only
	   at dump-build time, so parse the env on first use
	   at runtime instead.  */
	if (!crdt_process_cap_mask_tried)
	  {
	    crdt_process_cap_mask_tried = true;
	    crdt_init_process_cap_mask ();
	  }
  Lisp_Object mask = current_vm->cap_mask;
  if (CONSP (mask))
    {
      Lisp_Object mentry = Fassq (intern (capname), mask);
      if (NILP (mentry) || NILP (XCDR (mentry)))
	error ("crdt: capability denied in this VM: %s", capname);
    }
	if (crdt_process_cap_mask_set)
	  {
	    Lisp_Object pentry = Fassq (intern (capname), crdt_process_cap_mask);
	    if (NILP (pentry) || NILP (XCDR (pentry)))
	      error ("crdt: capability denied in this process: %s", capname);
	  }
  Lisp_Object caps = Vcrdt_vm_capabilities;
  if (NILP (caps))
    return;
  Lisp_Object entry = Fassq (intern (capname), caps);
  if (NILP (entry) || NILP (XCDR (entry)))
    error ("crdt: capability denied in this VM: %s", capname);
}

/* Section 87: unwind cleanup for pdeliver allocations. */
static void
crdt_pd_cleanup (void *p)
{
  struct crdt_pdeliver_ctx *ctx = p;
  if (ctx->ops) xfree (ctx->ops);
  if (ctx->par_counts) xfree (ctx->par_counts);
  if (ctx->agent_ops) xfree (ctx->agent_ops);
  if (ctx->agent_off) xfree (ctx->agent_off);
  if (ctx->agents) xfree (ctx->agents);
  if (ctx->delivered_counts) xfree (ctx->delivered_counts);
  if (ctx->applied) xfree (ctx->applied);
  if (ctx->queued) xfree (ctx->queued);
  if (ctx->replay_cur) xfree (ctx->replay_cur);
  if (ctx->in_replay) xfree (ctx->in_replay);
  crdt_egw_free_ctx (&ctx->rctx);
}

DEFUN ("crdt--pdeliver", Fcrdt__pdeliver, Scrdt__pdeliver, 5, 5, 0,
       doc: /* Deliver paper OPS in arrival ORDER with batch publish.
BASE-SNAP is the base snapshot BASE-PAIRS were taken from;
STORAGE lists all ops in storage order, ORDER is the arrival
permutation.  Every BATCH applied ops, publish by replay.
Returns [APPLIED BUFFERED MAXDEPTH PENDING FINAL-TEXT
EFFECT-OPS].
Internal bench use (WORKER_VM.md section 67).  */)
  (Lisp_Object base_snap, Lisp_Object base_pairs,
   Lisp_Object storage, Lisp_Object order, Lisp_Object batch)
{
#ifdef HAVE_MPS
  specpdl_ref crdt_park_count = SPECPDL_INDEX ();
  igc_park_arena ();
#endif
  struct crdt_pdeliver_ctx ctx;
  memset (&ctx, 0, sizeof ctx);
  specpdl_ref crdt_count = SPECPDL_INDEX ();
  record_unwind_protect_ptr (crdt_pd_cleanup, &ctx);
  crdt_check_capability ("deliver");
  ctx.base_pairs = base_pairs;
  ctx.batch = XFIXNUM (batch);
  Lisp_Object opmap, id_anchor;
  crdt_egw_parse_ops (storage, &ctx.ops, &ctx.nops, &opmap,
		      &ctx.agents, &ctx.nagents, &ctx.par_counts,
		      &ctx.stride, &ctx.agent_ops, &ctx.agent_off,
		      &id_anchor);
  ptrdiff_t nops = ctx.nops;
  (void) id_anchor;
  /* Persistent replay context for incremental publishes.  */
  crdt_egw_init_ctx (&ctx.rctx, base_pairs);
  ctx.rctx.ops = ctx.ops;
  ctx.rctx.agent_ops = ctx.agent_ops;
  ctx.rctx.agent_off = ctx.agent_off;
  ctx.rctx.agents = ctx.agents;
  ctx.rctx.nagents = ctx.nagents;
  ctx.replay_cur = xnmalloc (ctx.stride, sizeof *ctx.replay_cur);
  memset (ctx.replay_cur, 0, ctx.stride * sizeof *ctx.replay_cur);
  ctx.in_replay = xnmalloc (nops + 1, sizeof *ctx.in_replay);
  memset (ctx.in_replay, 0, (nops + 1) * sizeof *ctx.in_replay);
  ctx.delivered_counts = xnmalloc (ctx.stride,
				   sizeof *ctx.delivered_counts);
  memset (ctx.delivered_counts, 0,
	  ctx.stride * sizeof *ctx.delivered_counts);
  ctx.applied = xnmalloc (nops + 1, sizeof *ctx.applied);
  memset (ctx.applied, 0, (nops + 1) * sizeof *ctx.applied);
  ctx.queued = xnmalloc (nops + 1, sizeof *ctx.queued);
  memset (ctx.queued, 0, (nops + 1) * sizeof *ctx.queued);
  ctx.waiters = CALLN (Fmake_hash_table, QCtest, Qequal);
  ctx.published_snap = Fbuffer_snapshot_fork (base_snap);
  for (Lisp_Object tail = order; CONSP (tail); tail = XCDR (tail))
    {
      maybe_quit ();
      Lisp_Object v = Fgethash (XCAR (tail), opmap, Qnil);
      if (NILP (v))
	error ("crdt-pd: order op not in storage");
      crdt_pd_arrive (&ctx, XFIXNUM (v));
      if (ctx.batch > 0 && ctx.applied_count - ctx.last_pub >= ctx.batch)
	crdt_pd_publish (&ctx);
    }
  crdt_pd_publish (&ctx);
  Lisp_Object result = make_uninit_vector (6);
  ASET (result, 0, make_fixnum (ctx.applied_count));
  ASET (result, 1, make_fixnum (ctx.buffered_once));
  ASET (result, 2, make_fixnum (ctx.max_depth));
  ASET (result, 3, make_fixnum (ctx.pending));
  ASET (result, 4, Fbuffer_snapshot_text (ctx.published_snap));
  ASET (result, 5, make_fixnum (ctx.runs_total));
  xfree (ctx.ops);
  xfree (ctx.par_counts);
  xfree (ctx.agent_ops);
  xfree (ctx.agent_off);
  xfree (ctx.agents);
  xfree (ctx.delivered_counts);
  xfree (ctx.applied);
  xfree (ctx.queued);
  crdt_egw_free_ctx (&ctx.rctx);
  xfree (ctx.replay_cur);
  xfree (ctx.in_replay);
  unbind_discard_to (crdt_count);
#ifdef HAVE_MPS
  unbind_to (crdt_park_count, Qnil);
#endif
  return result;
}

DEFUN ("crdt--test-set-quit", Fcrdt__test_set_quit, Scrdt__test_set_quit,
       0, 0, 0,
       doc: /* Set the quit flag so the next `maybe_quit' poll signals quit.
Test hook for cancel probes (WORKER_VM.md section 75).  */)
  (void)
{
  crdt_check_capability ("deliver");
  Vquit_flag = Qt;
  return Qnil;
}

DEFUN ("buffer-snapshot-rope-rebuilds", Fbuffer_snapshot_rope_rebuilds,
       Sbuffer_snapshot_rope_rebuilds, 0, 0, 0,
       doc: /* Return how many times a snapshot rebuilt its rope from the text.
A snapshot normally reuses the incrementally maintained immutable rope;
this counts the fallbacks: first use, a change that bypassed the
modification hooks, a multibyte representation change, or a rope that
exceeded its leaf limit and was dropped.  Intended for tests and
diagnostics.  */)
  (void)
{
  return make_fixnum (__atomic_load_n (&rope_rebuild_count, __ATOMIC_RELAXED));
}

DEFUN ("buffer-snapshot-rope-bridges", Fbuffer_snapshot_rope_bridges,
       Sbuffer_snapshot_rope_bridges, 0, 0, 0,
       doc: /* Return how many after-change updates bypassed the rope.
Rope-primary writes never hit this path (they are deduped); a
non-zero value names a writer that changed text without a rope
commit, whose mirror was then dropped for the next sync to rebuild
(sections 516 and 521).  */)
  (void)
{
  return make_fixnum (__atomic_load_n (&rope_bridge_count, __ATOMIC_RELAXED));
}

/* Section 141: C round-robin scheduler for generator fibers.
   The Elisp scheduler of section 140 costs more per step than
   the work it schedules at small quanta; stepping in C leaves
   only the generator's own yield cost.  One condition-case is
   pushed per fiber per round (not per step): the round body
   steps QUANTUM times, and iter-end-of-sequence unwinds to
   the handler, which records that fiber's final value in the
   scheduler ctx (kept in a file-static pointer, saved/restored
   around nested schedules, safe under the global lock).  */
static Lisp_Object crdt_fiber_kw_next;
static Lisp_Object crdt_fiber_errsym;
static Lisp_Object crdt_fiber_cancelled_sym;

struct crdt_fiber_sched_ctx
{
  bool *done;
  Lisp_Object results;
  Lisp_Object fibers;
  Lisp_Object cancel_cell;
  bool cancelled;
  ptrdiff_t quantum;
  ptrdiff_t remaining;
  ptrdiff_t cur;
};

static struct crdt_fiber_sched_ctx *crdt_fiber_current_ctx;

static Lisp_Object
crdt_fiber_round (Lisp_Object ignored)
{
  struct crdt_fiber_sched_ctx *ctx = crdt_fiber_current_ctx;
  Lisp_Object iterator = AREF (ctx->fibers, ctx->cur);
  Lisp_Object args[3] = {iterator, crdt_fiber_kw_next, Qnil};
  for (ptrdiff_t k = 0; k < ctx->quantum; k++)
    {
      /* Section 145: group cancel is checked before every step,
	 so latency to stop scheduling is one step, independent
	 of the fiber count (contrast section 138's sweep).  */
      if (CONSP (ctx->cancel_cell) && !NILP (XCAR (ctx->cancel_cell)))
	{
	  ctx->cancelled = true;
	  return Qnil;
	}
      Ffuncall (3, args);
    }
  return Qnil;
}

static Lisp_Object
crdt_fiber_done_handler (Lisp_Object err)
{
  struct crdt_fiber_sched_ctx *ctx = crdt_fiber_current_ctx;
  ctx->done[ctx->cur] = true;
  ASET (ctx->results, ctx->cur, XCDR (err));
  ctx->remaining--;
  return Qnil;
}

static void
crdt_fiber_sched_cleanup (void *p)
{
  xfree (((struct crdt_fiber_sched_ctx *) p)->done);
}

DEFUN ("crdt--fiber-schedule", Fcrdt__fiber_schedule,
       Scrdt__fiber_schedule, 2, 3, 0,
       doc: /* Step FIBERS (a vector of generator iterators) round-robin,
QUANTUM steps each per round, until every iterator signals
`iter-end-of-sequence'.  Return a vector of their final
values.  If CANCEL-CELL is a cons whose car is non-nil,
stop scheduling as soon as that is noticed (checked before
every step); unfinished iterators then report `cancelled'
in the result vector.  Other errors propagate.  Internal
bench use (WORKER_VM.md sections 141/145).  */)
  (Lisp_Object fibers, Lisp_Object quantum, Lisp_Object cancel_cell)
{
  CHECK_VECTOR (fibers);
  CHECK_FIXNUM (quantum);
  {
    /* Root the cached symbols: a bare static Lisp_Object is not
       scanned by the GC, so MPS could move the symbol and leave
       the cached word stale (section 141, found by probe).  A
       plain bool guards one-time init (the word 0's SYMBOLP
       answer is not a reliable "unset" test).  */
  }
  ptrdiff_t n = ASIZE (fibers);
  struct crdt_fiber_sched_ctx ctx;
  ctx.done = xzalloc ((n ? n : 1) * sizeof *ctx.done);
  ctx.results = make_vector (n, Qnil);
  ctx.fibers = fibers;
  ctx.cancel_cell = cancel_cell;
  ctx.cancelled = false;
  ctx.quantum = max (1, XFIXNUM (quantum));
  ctx.remaining = n;
  ctx.cur = 0;
  specpdl_ref count = SPECPDL_INDEX ();
  record_unwind_protect_ptr (crdt_fiber_sched_cleanup, &ctx);
  struct crdt_fiber_sched_ctx *saved_ctx = crdt_fiber_current_ctx;
  crdt_fiber_current_ctx = &ctx;
  while (ctx.remaining > 0 && !ctx.cancelled)
    {
      for (ptrdiff_t i = 0; i < n; i++)
	if (!ctx.done[i])
	  {
	    ctx.cur = i;
	    internal_condition_case_1 (crdt_fiber_round, Qnil,
				       crdt_fiber_errsym,
				       crdt_fiber_done_handler);
	    if (ctx.cancelled)
	      break;
	  }
    }
  crdt_fiber_current_ctx = saved_ctx;
  if (ctx.cancelled)
    for (ptrdiff_t i = 0; i < n; i++)
      if (!ctx.done[i])
	ASET (ctx.results, i, crdt_fiber_cancelled_sym);
  crdt_fiber_sched_cleanup (&ctx);
  unbind_discard_to (count);
  return ctx.results;
}

DEFUN ("buffer-snapshot-rope-leaves", Fbuffer_snapshot_rope_leaves,
       Sbuffer_snapshot_rope_leaves, 1, 1, 0,
       doc: /* Return the number of leaf strings in SNAPSHOT's rope.
This walks the tree, so it is O(number of leaves); it exists to check
that incremental edits keep the rope compact.  Intended for tests and
diagnostics.  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  return make_fixnum (rope_leaf_count (XBUFFER_SNAPSHOT (snapshot)->rope));
}

/* Section 400/410: materialize REC's deleted (FIELD 4) or inserted
   (FIELD 5) text.  Record layout: (SEQ BUF POS MB DEL INS).  Roots are
   immutable rope trees kept alive by the ring, so this is a pure read.  */
static Lisp_Object
replay_record_text (Lisp_Object rec, ptrdiff_t field)
{
  CHECK_CONS (rec);
  Lisp_Object tail = Fnthcdr (make_fixnum (field), rec);
  Lisp_Object root = XCAR (tail);
  bool mb = !NILP (XCAR (Fnthcdr (make_fixnum (3), rec)));
  return rope_substring (root, 0, rope_chars (root), mb);
}

DEFUN ("crdt--replay-clear", Freplay_clear, Sreplay_clear, 0, 0, 0,
       doc: /* Empty the replay ring (see `crdt-replay-log').  */)
  (void)
{
  Vreplay_log = Qnil;
  replay_count = 0;
  return Qnil;
}

DEFUN ("crdt--replay-seq", Freplay_seq, Sreplay_seq, 1, 1, 0,
       doc: /* Return REC's global causal sequence number.  */)
  (Lisp_Object rec)
{
  CHECK_CONS (rec);
  return XCAR (rec);
}

DEFUN ("crdt--replay-buffer", Freplay_buffer, Sreplay_buffer, 1, 1, 0,
       doc: /* Return the buffer REC was recorded in.  */)
  (Lisp_Object rec)
{
  CHECK_CONS (rec);
  return XCAR (Fcdr (rec));
}

DEFUN ("crdt--replay-pos", Freplay_pos, Sreplay_pos, 1, 1, 0,
       doc: /* Return REC's buffer character position.  */)
  (Lisp_Object rec)
{
  CHECK_CONS (rec);
  return XCAR (Fnthcdr (make_fixnum (2), rec));
}

static int
replay_seq_compare (const void *a, const void *b)
{
  Lisp_Object ra = *(Lisp_Object const *) a;
  Lisp_Object rb = *(Lisp_Object const *) b;
  EMACS_INT sa = XFIXNUM (XCAR (ra));
  EMACS_INT sb = XFIXNUM (XCAR (rb));

  return (sa > sb) - (sa < sb);
}

DEFUN ("crdt--replay-sorted", Freplay_sorted, Sreplay_sorted, 0, 0, 0,
       doc: /* Return the replay ring as a list ordered oldest first by
sequence number (stable cross-thread order).  */)
  (void)
{
  ptrdiff_t n = 0;
  Lisp_Object tail = Vreplay_log;
  for (; CONSP (tail); tail = XCDR (tail))
    n++;
  Lisp_Object *arr = xnmalloc (n ? n : 1, sizeof *arr);
  ptrdiff_t i = 0;
  for (tail = Vreplay_log; CONSP (tail); tail = XCDR (tail))
    arr[i++] = XCAR (tail);
  qsort (arr, n, sizeof *arr, replay_seq_compare);
  Lisp_Object res = Qnil;
  for (i = n - 1; i >= 0; i--)
    res = Fcons (arr[i], res);
  xfree (arr);
  return res;
}

DEFUN ("crdt--replay-deleted-text", Freplay_deleted_text,
       Sreplay_deleted_text, 1, 1, 0,
       doc: /* Return the text REC deleted, as a string.  */)
  (Lisp_Object rec)
{
  return replay_record_text (rec, 4);
}

DEFUN ("crdt--replay-inserted-text", Freplay_inserted_text,
       Sreplay_inserted_text, 1, 1, 0,
       doc: /* Return the text REC inserted, as a string.  */)
  (Lisp_Object rec)
{
  return replay_record_text (rec, 5);
}

#ifdef ENABLE_CHECKING
DEFUN ("crdt--gap-census", Fcrdt_gap_census, Scrdt_gap_census, 0, 0, 0,
       doc: /* Return the gap-read census as a list of (CALLER . COUNT).
CALLER is a caller return address (resolve with addr2line).  Filled while
`crdt-gap-trap' is on and the rope mirror is current.  */)
  (void)
{
  Lisp_Object res = Qnil;

  for (ptrdiff_t i = gap_hit_count - 1; i >= 0; i--)
    res = Fcons (Fcons (make_uint ((uintptr_t) gap_hits[i].ra),
		       make_fixnum (gap_hits[i].count)),
		 res);
  return res;
}

DEFUN ("crdt--gap-census-reset", Fcrdt_gap_census_reset,
       Scrdt_gap_census_reset, 0, 0, 0,
       doc: /* Clear the gap-read census.  */)
  (void)
{
  gap_hit_count = 0;
  return Qnil;
}

#endif /* ENABLE_CHECKING */

DEFUN ("crdt--mirror-corrupt", Fmirror_corrupt, Smirror_corrupt, 0, 0, 0,
       doc: /* Test hook: flip one byte of the current buffer's rope
mirror in place (same length, so the splice size checks pass), to prove
`crdt-mirror-check' detects corruption.  Corrupts the mirror's leaf
strings, which may be shared with snapshots: test only.  */)
  (void)
{
  Lisp_Object leaf = current_buffer->text->rope;

  while (!NILP (leaf) && !STRINGP (leaf))
    leaf = AREF (leaf, ROPE_LEFT);
  if (NILP (leaf) || SBYTES (leaf) == 0)
    return Qnil;
  unsigned char *p = SDATA (leaf);
  p[0] = (p[0] == 'x') ? 'y' : 'x';
  return Qt;
}

DEFUN ("crdt-mirror-repairs", Fmirror_repairs, Smirror_repairs, 0, 0, 0,
       doc: /* Number of mirror repairs done by `crdt-mirror-check' in
`crdt-mirror-repair' mode since startup.  */)
  (void)
{
  return make_fixnum (mirror_repairs);
}

DEFUN ("buffer-snapshot-valid-p", Fbuffer_snapshot_valid_p,
       Sbuffer_snapshot_valid_p, 1, 1, 0,
       doc: /* Non-nil if SNAPSHOT's buffer has not changed since the snapshot.
Only the buffer *text* is tracked: a change that edits text properties
without changing characters does not make the snapshot stale, and
`buffer-snapshot-diff' never reports property changes.  The worker VM is
a text channel; the main VM keeps the authoritative property and
syntax state.  A stale snapshot is not an error: the optimistic-commit
rule is to discard the result computed from it.  */)
  (Lisp_Object snapshot)
{
  CHECK_BUFFER_SNAPSHOT (snapshot);
  struct Lisp_Buffer_Snapshot *snap = XBUFFER_SNAPSHOT (snapshot);
  struct buffer *b = XBUFFER (snap->buffer);
  return (BUFFER_LIVE_P (b)
	  && BUF_CHARS_MODIFF (b) == XFIXNUM (snap->modiff))
    ? Qt : Qnil;
}

/* Section 89: per-buffer write ownership + published root.
   Fields only; no scheduling enforcement yet (the global
   lock still serializes writers).  See WORKER_VM.md.  */

DEFUN ("buffer-owner-vm", Fbuffer_owner_vm, Sbuffer_owner_vm, 1, 1, 0,
       doc: /* Return the write-owner identity recorded for BUFFER, or nil.
Internal bench use (WORKER_VM.md section 89).  */)
  (Lisp_Object buffer)
{
  CHECK_BUFFER (buffer);
  return XBUFFER (buffer)->owner_vm_;
}

DEFUN ("set-buffer-owner-vm", Fset_buffer_owner_vm, Sset_buffer_owner_vm, 2, 2, 0,
       doc: /* Record OWNER as the write-owner identity of BUFFER; return OWNER.
Publish-gated like the other root writers (section 129):
ownership is the anchor of the section 82 handoff protocol,
so a deliver-only VM must not be able to claim it.
Internal bench use (WORKER_VM.md sections 89/129).  */)
  (Lisp_Object buffer, Lisp_Object owner)
{
  CHECK_BUFFER (buffer);
  crdt_check_capability ("publish");
  XBUFFER (buffer)->owner_vm_ = owner;
  return owner;
}

DEFUN ("buffer-published-snapshot", Fbuffer_published_snapshot,
       Sbuffer_published_snapshot, 1, 1, 0,
       doc: /* Return the published snapshot root recorded for BUFFER, or nil.
Internal bench use (WORKER_VM.md section 89).  */)
  (Lisp_Object buffer)
{
  CHECK_BUFFER (buffer);
  return XBUFFER (buffer)->published_snap_;
}

DEFUN ("set-buffer-published-snapshot", Fset_buffer_published_snapshot,
       Sset_buffer_published_snapshot, 2, 3, 0,
       doc: /* Record SNAPSHOT as BUFFER's published root (nil clears); return it.
EXPECTED, when non-nil, must be eq to the currently recorded
published root, else the update is rejected as stale and nothing
changes; once a root is recorded, omitting EXPECTED is likewise
rejected (section 128, mirroring section 97 for
`buffer-publish-edits'), so the raw setter cannot bypass the
compare-and-swap discipline.  Clearing a recorded root also
requires naming it.  Internal bench use (WORKER_VM.md
sections 89/128).  */)
  (Lisp_Object buffer, Lisp_Object snapshot, Lisp_Object expected)
{
  CHECK_BUFFER (buffer);
  crdt_check_capability ("publish");
  if (!NILP (snapshot))
    CHECK_BUFFER_SNAPSHOT (snapshot);
  if (!NILP (expected))
    {
      CHECK_BUFFER_SNAPSHOT (expected);
      if (!EQ (expected, XBUFFER (buffer)->published_snap_))
	error ("set-buffer-published-snapshot: stale published root");
    }
  else if (!NILP (XBUFFER (buffer)->published_snap_))
    error ("set-buffer-published-snapshot: expected root required");
  XBUFFER (buffer)->published_snap_ = snapshot;
  return snapshot;
}

/* Section 92: validated publish of a hunk list onto the
   buffer's published root, swapped in one call.  */
DEFUN ("buffer-publish-edits", Fbuffer_publish_edits,
       Sbuffer_publish_edits, 2, 4, 0,
       doc: /* Apply ascending HUNKS [BEG END REPLACEMENT] to BUFFER's
published root (or its live snapshot when none is recorded),
then record the result as the new published root.  Hunks are
in the base root's character coordinates and must be
ascending and non-overlapping; all are validated before any
is applied, so a bad list leaves the recorded root unchanged.
Replacement strings must match the base snapshot's
multibyteness.  OWNER, when non-nil, becomes the buffer's
recorded write owner.  EXPECTED, when non-nil, must be eq to
the currently recorded published root, else the publish is
rejected as stale and nothing changes; once a root is
recorded, omitting EXPECTED is likewise rejected
(sections 93/97).
Return the new root.
Internal bench use (WORKER_VM.md sections 92-94).  */)
  (Lisp_Object buffer, Lisp_Object hunks, Lisp_Object owner,
   Lisp_Object expected)
{
  CHECK_BUFFER (buffer);
  crdt_check_capability ("publish");
  struct buffer *b = XBUFFER (buffer);
  if (!NILP (expected))
    {
      CHECK_BUFFER_SNAPSHOT (expected);
      if (!EQ (expected, b->published_snap_))
	error ("buffer-publish-edits: stale published root");
    }
  else if (!NILP (b->published_snap_))
    /* Section 97: once a root is recorded, publishing
       without naming the expected root is rejected, so
       the CAS check cannot be bypassed by omission.  */
    error ("buffer-publish-edits: expected root required");
  if (list_length (hunks) < 0)
    error ("buffer-publish-edits: hunks must be a proper list");
  Lisp_Object base = NILP (b->published_snap_)
    ? Fbuffer_snapshot (buffer) : b->published_snap_;
  ptrdiff_t total = rope_chars (XBUFFER_SNAPSHOT (base)->rope);
  ptrdiff_t prev_end = 0;
  for (Lisp_Object tail = hunks; CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object h = XCAR (tail);
      if (!VECTORP (h) || ASIZE (h) != 3
	  || !FIXNUMP (AREF (h, 0)) || !FIXNUMP (AREF (h, 1))
	  || !STRINGP (AREF (h, 2)))
	error ("buffer-publish-edits: malformed hunk");
      ptrdiff_t beg = XFIXNUM (AREF (h, 0));
      ptrdiff_t end = XFIXNUM (AREF (h, 1));
      if (beg < prev_end || beg > end || end > total)
	error ("buffer-publish-edits: hunk out of order or bounds");
      prev_end = end;
    }
  Lisp_Object cur = base;
  ptrdiff_t delta = 0;
  for (Lisp_Object tail = hunks; CONSP (tail); tail = XCDR (tail))
    {
      Lisp_Object h = XCAR (tail);
      ptrdiff_t beg = XFIXNUM (AREF (h, 0));
      ptrdiff_t end = XFIXNUM (AREF (h, 1));
      cur = crdt_snapshot_replace (cur, beg + delta, end + delta,
				   AREF (h, 2));
      delta += SCHARS (AREF (h, 2)) - (end - beg);
    }
  b->published_snap_ = cur;
  if (!NILP (owner))
    b->owner_vm_ = owner;
  return cur;
}

DEFUN ("rename-buffer", Frename_buffer, Srename_buffer, 1, 2,
       "(list (read-string \"Rename buffer (to new name): \" \
	      nil 'buffer-name-history (buffer-name (current-buffer))) \
	      current-prefix-arg)",
       doc: /* Change current buffer's name to NEWNAME (a string).
If second arg UNIQUE is nil or omitted, it is an error if a
buffer named NEWNAME already exists.
If UNIQUE is non-nil, come up with a new name using
`generate-new-buffer-name'.
Interactively, you can set UNIQUE with a prefix argument.
We return the name we actually gave the buffer.
This does not change the name of the visited file (if any).  */)
  (register Lisp_Object newname, Lisp_Object unique)
{
  register Lisp_Object tem, buf;
  Lisp_Object oldname = BVAR (current_buffer, name);
  Lisp_Object requestedname = newname;

  CHECK_STRING (newname);

  if (SCHARS (newname) == 0)
    error ("Empty string is invalid as a buffer name");

  tem = Fget_buffer (newname);
  if (!NILP (tem))
    {
      /* Don't short-circuit if UNIQUE is t.  That is a useful way to
	 rename the buffer automatically so you can create another
	 with the original name.  It makes UNIQUE equivalent to
	 (rename-buffer (generate-new-buffer-name NEWNAME)).  */
      if (NILP (unique) && XBUFFER (tem) == current_buffer)
	return BVAR (current_buffer, name);
      if (!NILP (unique))
	newname = Fgenerate_new_buffer_name (newname, oldname);
      else
	error ("Buffer name `%s' is in use", SDATA (newname));
    }

  bset_last_name (current_buffer, oldname);
  bset_name (current_buffer, newname);

  /* Catch redisplay's attention.  Unless we do this, the mode lines for
     any windows displaying current_buffer will stay unchanged.  */
  bset_update_mode_line (current_buffer);

  XSETBUFFER (buf, current_buffer);
  Fsetcar (Frassq (buf, Vbuffer_alist), newname);
  if (NILP (BVAR (current_buffer, filename))
      && !NILP (BVAR (current_buffer, auto_save_file_name)))
    call0 (Qrename_auto_save_file);

  run_buffer_list_update_hook (current_buffer);

  calln (Quniquify__rename_buffer_advice, requestedname, unique);

  /* Refetch since that last call may have done GC.  */
  return BVAR (current_buffer, name);
}

/* True if B can be used as 'other-than-BUFFER' buffer.  */

static bool
candidate_buffer (Lisp_Object b, Lisp_Object buffer)
{
  return (BUFFERP (b) && !BASE_EQ (b, buffer)
	  && BUFFER_LIVE_P (XBUFFER (b))
	  && !BUFFER_HIDDEN_P (XBUFFER (b)));
}

DEFUN ("other-buffer", Fother_buffer, Sother_buffer, 0, 3, 0,
       doc: /* Return most recently selected buffer other than BUFFER.
Buffers not visible in windows are preferred to visible buffers, unless
optional second argument VISIBLE-OK is non-nil.  Ignore the argument
BUFFER unless it denotes a live buffer.  If the optional third argument
FRAME specifies a live frame, then use that frame's buffer list instead
of the selected frame's buffer list.  Do not return a hidden buffer --
a buffer whose name starts with a space.

The buffer is found by scanning the selected or specified frame's buffer
list first, followed by the list of all buffers.  If no other buffer
exists, return the buffer `*scratch*' (creating it if necessary).  */)
  (Lisp_Object buffer, Lisp_Object visible_ok, Lisp_Object frame)
{
  struct frame *f = decode_live_frame (frame);
  Lisp_Object tail = f->buffer_list, pred = f->buffer_predicate;
  Lisp_Object buf, notsogood = Qnil;

  /* Consider buffers that have been seen in the frame first.  */
  for (; CONSP (tail); tail = XCDR (tail))
    {
      buf = XCAR (tail);
      if (candidate_buffer (buf, buffer)
	  /* If the frame has a buffer_predicate, disregard buffers that
	     don't fit the predicate.  */
	  && (NILP (pred) || !NILP (calln (pred, buf))))
	{
	  if (!NILP (visible_ok)
	      || NILP (Fget_buffer_window (buf, Qvisible)))
	    return buf;
	  else if (NILP (notsogood))
	    notsogood = buf;
	}
    }

  /* Consider alist of all buffers next.  */
  FOR_EACH_LIVE_BUFFER (tail, buf)
    {
      if (candidate_buffer (buf, buffer)
	  /* If the frame has a buffer_predicate, disregard buffers that
	     don't fit the predicate.  */
	  && (NILP (pred) || !NILP (calln (pred, buf))))
	{
	  if (!NILP (visible_ok)
	      || NILP (Fget_buffer_window (buf, Qvisible)))
	    return buf;
	  else if (NILP (notsogood))
	    notsogood = buf;
	}
    }

  if (!NILP (notsogood))
    return notsogood;
  else
    return safe_calln (Qget_scratch_buffer_create);
}

/* The following function is a safe variant of Fother_buffer: It doesn't
   pay attention to any frame-local buffer lists, doesn't care about
   visibility of buffers, and doesn't evaluate any frame predicates.  */

Lisp_Object
other_buffer_safely (Lisp_Object buffer)
{
  Lisp_Object tail, buf;

  FOR_EACH_LIVE_BUFFER (tail, buf)
    if (candidate_buffer (buf, buffer))
      return buf;

  /* This function must return a valid buffer, since it is frequently
     our last line of defense in the face of the expected buffers
     becoming dead under our feet.  safe_call below could return nil
     if recreating *scratch* in Lisp, which does some fancy stuff,
     signals an error in some weird use case.  */
  buf = safe_calln (Qget_scratch_buffer_create);
  if (NILP (buf))
    {
      AUTO_STRING (scratch, "*scratch*");
      buf = Fget_buffer_create (scratch, Qnil);
      Fset_buffer_major_mode (buf);
    }
  return buf;
}

DEFUN ("buffer-enable-undo", Fbuffer_enable_undo, Sbuffer_enable_undo,
       0, 1, "",
       doc: /* Start keeping undo information for buffer BUFFER.
No argument or nil as argument means do this for the current buffer.  */)
  (register Lisp_Object buffer)
{
  Lisp_Object real_buffer;

  if (NILP (buffer))
    XSETBUFFER (real_buffer, current_buffer);
  else
    {
      real_buffer = Fget_buffer (buffer);
      if (NILP (real_buffer))
	nsberror (buffer);
    }

  if (EQ (BVAR (XBUFFER (real_buffer), undo_list), Qt))
    bset_undo_list (XBUFFER (real_buffer), Qnil);

  return Qnil;
}

/* Truncate undo list and shrink the gap of BUFFER.  */

void
compact_buffer (struct buffer *buffer)
{
  BUFFER_CHECK_INDIRECTION (buffer);

  /* Skip dead buffers, indirect buffers and buffers
     which aren't changed since last compaction.  */
  if (BUFFER_LIVE_P (buffer)
      && (buffer->base_buffer == NULL)
      && (BUF_COMPACT (buffer) != BUF_MODIFF (buffer)))
    {
      /* If a buffer's undo list is Qt, that means that undo is
	 turned off in that buffer.  Calling truncate_undo_list on
	 Qt tends to return NULL, which effectively turns undo back on.
	 So don't call truncate_undo_list if undo_list is Qt.  */
      if (!EQ (BVAR(buffer, undo_list), Qt))
	truncate_undo_list (buffer);

      /* Shrink buffer gaps.  */
      if (!buffer->text->inhibit_shrinking)
	{
	  /* If a buffer's gap size is more than 10% of the buffer
	     size, or larger than GAP_BYTES_DFL bytes, then shrink it
	     accordingly.  Keep a minimum size of GAP_BYTES_MIN bytes.  */
	  ptrdiff_t size = clip_to_bounds (GAP_BYTES_MIN,
					   BUF_Z_BYTE (buffer) / 10,
					   GAP_BYTES_DFL);
	  if (BUF_GAP_SIZE (buffer) > size)
	    make_gap_1 (buffer, -(BUF_GAP_SIZE (buffer) - size));
	}
      BUF_COMPACT (buffer) = BUF_MODIFF (buffer);
    }
}

DEFUN ("kill-buffer", Fkill_buffer, Skill_buffer, 0, 1, "bKill buffer: ",
       doc: /* Kill the buffer specified by BUFFER-OR-NAME.
The argument may be a buffer or the name of an existing buffer.
Argument nil or omitted means kill the current buffer.  Return t if the
buffer is actually killed, nil otherwise.

The functions in `kill-buffer-query-functions' are called with the
buffer to be killed as the current buffer.  If any of them returns nil,
the buffer is not killed.  The hook `kill-buffer-hook' is run before the
buffer is actually killed.  The buffer being killed will be current
while the hook is running.  Functions called by any of these hooks are
supposed to not change the current buffer.  Neither hook is run for
internal or temporary buffers created by `get-buffer-create' or
`generate-new-buffer' with argument INHIBIT-BUFFER-HOOKS non-nil.

Any processes that have this buffer as the `process-buffer' are killed
with SIGHUP.  This function calls `replace-buffer-in-windows' for
cleaning up all windows currently displaying the buffer to be killed. */)
  (Lisp_Object buffer_or_name)
{
  Lisp_Object buffer;
  struct buffer *b;
  Lisp_Object tem;

  if (NILP (buffer_or_name))
    buffer = Fcurrent_buffer ();
  else
    buffer = Fget_buffer (buffer_or_name);
  if (NILP (buffer))
    nsberror (buffer_or_name);

  b = XBUFFER (buffer);

  /* Avoid trouble for buffer already dead.  */
  if (!BUFFER_LIVE_P (b))
    return Qnil;

  if (thread_check_current_buffer (b))
    return Qnil;

  /* Run hooks with the buffer to be killed as the current buffer.  */
  {
    specpdl_ref count = SPECPDL_INDEX ();
    bool modified;

    record_unwind_protect_excursion ();
    set_buffer_internal (b);

    /* First run the query functions; if any query is answered no,
       don't kill the buffer.  */
    if (!b->inhibit_buffer_hooks)
      {
	tem = CALLN (Frun_hook_with_args_until_failure,
		     Qkill_buffer_query_functions);
	if (NILP (tem))
	  return unbind_to (count, Qnil);
      }

    /* Is this a modified buffer that's visiting a file? */
    modified = !NILP (BVAR (b, filename))
      && BUF_MODIFF (b) > BUF_SAVE_MODIFF (b);

    /* Query if the buffer is still modified.  */
    if (INTERACTIVE && modified)
      {
	/* Ask whether to kill the buffer, and exit if the user says
	   "no".  */
	if (NILP (calln (Qkill_buffer__possibly_save, buffer)))
	  return unbind_to (count, Qnil);
	/* Recheck modified.  */
	modified = BUF_MODIFF (b) > BUF_SAVE_MODIFF (b);
      }

    /* Delete the autosave file, if requested. */
    if (modified
	&& kill_buffer_delete_auto_save_files
	&& delete_auto_save_files
	&& !NILP (Frecent_auto_save_p ())
	&& STRINGP (BVAR (b, auto_save_file_name))
	&& !NILP (Ffile_exists_p (BVAR (b, auto_save_file_name)))
	/* If `auto-save-visited-mode' is on, then we're auto-saving
	   to the visited file -- don't delete it.. */
	&& NILP (Fstring_equal (BVAR (b, auto_save_file_name),
				BVAR (b, filename))))
      {
	tem = do_yes_or_no_p (build_string ("Delete auto-save file? "));
	if (!NILP (tem))
	  call0 (Qdelete_auto_save_file_if_necessary);
      }

    /* If the hooks have killed the buffer, exit now.  */
    if (!BUFFER_LIVE_P (b))
      return unbind_to (count, Qt);

    /* Then run the hooks.  */
    if (!b->inhibit_buffer_hooks)
      run_hook (Qkill_buffer_hook);
    unbind_to (count, Qnil);
  }

  /* If the hooks have killed the buffer, exit now.  */
  if (!BUFFER_LIVE_P (b))
    return Qt;

  /* We have no more questions to ask.  Verify that it is valid
     to kill the buffer.  This must be done after the questions
     since anything can happen within do_yes_or_no_p.  */

  /* Don't kill the minibuffer now current.  */
  if (BASE_EQ (buffer, XWINDOW (minibuf_window)->contents))
    return Qnil;

  /* When we kill an ordinary buffer which shares its buffer text
     with indirect buffer(s), we must kill indirect buffer(s) too.
     We do it at this stage so nothing terrible happens if they
     ask questions or their hooks get errors.  */
  if (!b->base_buffer && b->indirections > 0)
    {
      Lisp_Object tail, other;

      FOR_EACH_LIVE_BUFFER (tail, other)
	{
	  struct buffer *obuf = XBUFFER (other);
	  if (obuf->base_buffer == b)
	    {
	      Fkill_buffer (other);
	      if (BUFFER_LIVE_P (obuf))
		error ("Unable to kill buffer whose indirect buffer `%s' cannot be killed",
		       SDATA (BVAR (obuf, name)));
	    }
	}

      /* Exit if we now have killed the base buffer (Bug#11665).  */
      if (!BUFFER_LIVE_P (b))
	return Qt;
    }

  /* Run replace_buffer_in_windows before making another buffer current
     since set-window-buffer-start-and-point will refuse to make another
     buffer current if the selected window does not show the current
     buffer (bug#10114).  */
  replace_buffer_in_windows (buffer);

  /* For dead windows that have not been collected yet, remove this
     buffer from those windows' lists of previously and next shown
     buffers and remove any 'quit-restore' or 'quit-restore-prev'
     parameters mentioning the buffer.  */
  if (XFIXNUM (BVAR (b, display_count)) > 0)
    window_discard_buffer_from_dead_windows (buffer);

  /* Exit if replacing the buffer in windows has killed our buffer.  */
  if (!BUFFER_LIVE_P (b))
    return Qt;

  /* Make this buffer not be current.  Exit if it is the sole visible
     buffer.  */
  if (b == current_buffer)
    {
      tem = Fother_buffer (buffer, Qnil, Qnil);
      Fset_buffer (tem);
      if (b == current_buffer)
	return Qnil;
    }

  /* Check all threads again, in case a hook changed something.  */
  if (thread_check_current_buffer (b))
    return Qnil;

  /* Clean up references to the buffer in threads.  */
  thread_all_before_buffer_killed (buffer);

  /* If the buffer now current is shown in the minibuffer and our buffer
     is the sole other buffer give up.  */
  XSETBUFFER (tem, current_buffer);
  if (BASE_EQ (tem, XWINDOW (minibuf_window)->contents)
      && BASE_EQ (buffer, Fother_buffer (buffer, Qnil, Qnil)))
    return Qnil;

  /* Now there is no question: we can kill the buffer.  */

  /* Unlock this buffer's file, if it is locked.  */
  unlock_buffer (b);

  kill_buffer_processes (buffer);
  kill_buffer_xwidgets (buffer);

  /* Killing buffer processes may run sentinels which may have killed
     our buffer.  */
  if (!BUFFER_LIVE_P (b))
    return Qt;

  /* These may run Lisp code and into infinite loops (if someone
     insisted on circular lists) so allow quitting here.  */
  frames_discard_buffer (buffer);

  clear_charpos_cache (b);

  tem = Vinhibit_quit;
  Vinhibit_quit = Qt;
  /* Once the buffer is removed from Vbuffer_alist, its undo_list field is
     not traced by the GC in the same way.  So set it to nil early.  */
  bset_undo_list (b, Qnil);
  /* Remove the buffer from the list of all buffers.  */
  Vbuffer_alist = Fdelq (Frassq (buffer, Vbuffer_alist), Vbuffer_alist);
  /* If replace_buffer_in_windows didn't do its job fix that now.  */
  replace_buffer_in_windows_safely (buffer);
  Vinhibit_quit = tem;

  if (b->base_buffer)
    {
      INTERVAL i;
      /* Unchain all markers that belong to this indirect buffer.
	 Don't unchain the markers that belong to the base buffer
	 or its other indirect buffers.  */
#ifdef HAVE_MPS
      DO_MARKERS (b, m)
	{
	  if (m->buffer == b)
	    igc_remove_marker (b, m);
	}
      END_DO_MARKERS;
#else
      struct Lisp_Marker **mp = &BUF_MARKERS (b);
      struct Lisp_Marker *m;
      while ((m = *mp))
	{
	  if (m->buffer == b)
	    {
	      m->buffer = NULL;
	      *mp = m->next;
	    }
	  else
	    mp = &m->next;
	}
 #endif
     /* Intervals should be owned by the base buffer (Bug#16502).  */
      i = buffer_intervals (b);
      if (i)
	{
	  Lisp_Object owner;
	  XSETBUFFER (owner, b->base_buffer);
	  set_interval_object (i, owner);
	}
    }
  else
    {
      /* Unchain all markers of this buffer and its indirect buffers.
	 and leave them pointing nowhere.  */
#ifdef HAVE_MPS
      igc_remove_all_markers (b);
#else
      for (struct Lisp_Marker *m = BUF_MARKERS (b); m; )
	{
	  struct Lisp_Marker *next = m->next;
	  m->buffer = 0;
	  m->next = NULL;
	  m = next;
	}
      BUF_MARKERS (b) = NULL;
#endif
      set_buffer_intervals (b, NULL);

      /* Perhaps we should explicitly free the interval tree here...  */
    }
  delete_all_overlays (b);
  free_buffer_overlays (b);

  /* Reset the local variables, so that this buffer's local values
     won't be protected from GC.  They would be protected
     if they happened to remain cached in their symbols.
     This gets rid of them for certain.  */
  reset_buffer_local_variables (b, 1);

  bset_last_name (b, BVAR (b, name));
  bset_name (b, Qnil);

  block_input ();
  if (b->base_buffer)
    {
      /* Notify our base buffer that we don't share the text anymore.  */
      eassert (b->indirections == -1);
      b->base_buffer->indirections--;
      eassert (b->base_buffer->indirections >= 0);
      /* Make sure that we wasn't confused.  */
      eassert (b->window_count == -1);
    }
  else
    {
      /* Make sure that no one shows us.  */
      eassert (b->window_count == 0);
      /* No one shares our buffer text, can free it.  */
      free_buffer_text (b);
    }

  if (b->newline_cache)
    {
      free_region_cache (b->newline_cache);
      b->newline_cache = 0;
    }
  if (b->width_run_cache)
    {
      free_region_cache (b->width_run_cache);
      b->width_run_cache = 0;
    }
  if (b->bidi_paragraph_cache)
    {
      free_region_cache (b->bidi_paragraph_cache);
      b->bidi_paragraph_cache = 0;
    }
  bset_width_table (b, Qnil);
  unblock_input ();

  run_buffer_list_update_hook (b);

  return Qt;
}

/* Move association for BUFFER to the front of buffer (a)lists.  Since
   we do this each time BUFFER is selected visibly, the more recently
   selected buffers are always closer to the front of those lists.  This
   means that other_buffer is more likely to choose a relevant buffer.

   Note that this moves BUFFER to the front of the buffer lists of the
   selected frame even if BUFFER is not shown there.  If BUFFER is not
   shown in the selected frame, consider the present behavior a feature.
   `select-window' gets this right since it shows BUFFER in the selected
   window when calling us.  */

void
record_buffer (Lisp_Object buffer)
{
  Lisp_Object aelt, aelt_cons, tem;
  register struct frame *f = XFRAME (selected_frame);

  CHECK_BUFFER (buffer);

  /* Update Vbuffer_alist (we know that it has an entry for BUFFER).
     Don't allow quitting since this might leave the buffer list in an
     inconsistent state.  */
  tem = Vinhibit_quit;
  Vinhibit_quit = Qt;
  aelt = Frassq (buffer, Vbuffer_alist);
  aelt_cons = Fmemq (aelt, Vbuffer_alist);
  Vbuffer_alist = Fdelq (aelt, Vbuffer_alist);
  XSETCDR (aelt_cons, Vbuffer_alist);
  Vbuffer_alist = aelt_cons;
  Vinhibit_quit = tem;

  /* Update buffer list of selected frame.  */
  fset_buffer_list (f, Fcons (buffer, Fdelq (buffer, f->buffer_list)));
  fset_buried_buffer_list (f, Fdelq (buffer, f->buried_buffer_list));

  run_buffer_list_update_hook (XBUFFER (buffer));
}


/* Move BUFFER to the end of the buffer (a)lists.  Do nothing if the
   buffer is killed.  For the selected frame's buffer list this moves
   BUFFER to its end even if it was never shown in that frame.  If
   this happens we have a feature, hence `bury-buffer-internal' should be
   called only when BUFFER was shown in the selected frame.  */

DEFUN ("bury-buffer-internal", Fbury_buffer_internal, Sbury_buffer_internal,
       1, 1, 0,
       doc: /* Move BUFFER to the end of the buffer list.  */)
  (Lisp_Object buffer)
{
  Lisp_Object aelt, aelt_cons, tem;
  register struct frame *f = XFRAME (selected_frame);

  CHECK_BUFFER (buffer);

  /* Update Vbuffer_alist (we know that it has an entry for BUFFER).
     Don't allow quitting since this might leave the buffer list in an
     inconsistent state.  */
  tem = Vinhibit_quit;
  Vinhibit_quit = Qt;
  aelt = Frassq (buffer, Vbuffer_alist);
  aelt_cons = Fmemq (aelt, Vbuffer_alist);
  Vbuffer_alist = Fdelq (aelt, Vbuffer_alist);
  XSETCDR (aelt_cons, Qnil);
  Vbuffer_alist = nconc2 (Vbuffer_alist, aelt_cons);
  Vinhibit_quit = tem;

  /* Update buffer lists of selected frame.  */
  fset_buffer_list (f, Fdelq (buffer, f->buffer_list));
  fset_buried_buffer_list
    (f, Fcons (buffer, Fdelq (buffer, f->buried_buffer_list)));

  run_buffer_list_update_hook (XBUFFER (buffer));

  return Qnil;
}

DEFUN ("set-buffer-major-mode", Fset_buffer_major_mode, Sset_buffer_major_mode, 1, 1, 0,
       doc: /* Set an appropriate major mode for BUFFER.
For the *scratch* buffer, use `initial-major-mode', otherwise choose a mode
according to the default value of `major-mode'.
Use this function before selecting the buffer, since it may need to inspect
the current buffer's major mode.  */)
  (Lisp_Object buffer)
{
  Lisp_Object function;

  CHECK_BUFFER (buffer);

  if (!BUFFER_LIVE_P (XBUFFER (buffer)))
    error ("Attempt to set major mode for a dead buffer");

  if (strcmp (SSDATA (BVAR (XBUFFER (buffer), name)), "*scratch*") == 0)
    function = find_symbol_value (Qinitial_major_mode);
  else
    {
      function = BVAR (&buffer_defaults, major_mode);
      if (NILP (function)
	  && NILP (Fget (BVAR (current_buffer, major_mode), Qmode_class)))
	function = BVAR (current_buffer, major_mode);
    }

  if (NILP (function)) /* If function is `fundamental-mode', allow it to run
                          so that `run-mode-hooks' and thus
                          `hack-local-variables' get run. */
    return Qnil;

  specpdl_ref count = SPECPDL_INDEX ();

  /* To select a nonfundamental mode,
     select the buffer temporarily and then call the mode function.  */

  record_unwind_current_buffer ();

  Fset_buffer (buffer);
  call0 (function);

  return unbind_to (count, Qnil);
}

DEFUN ("current-buffer", Fcurrent_buffer, Scurrent_buffer, 0, 0, 0,
       doc: /* Return the current buffer as a Lisp object.  */)
  (void)
{
  register Lisp_Object buf;
  XSETBUFFER (buf, current_buffer);
  return buf;
}

/* Set the current buffer to B, and do not set windows_or_buffers_changed.
   This is used by redisplay.  */

void
set_buffer_internal_1 (register struct buffer *b)
{
#ifdef USE_MMAP_FOR_BUFFERS
  if (b->text->beg == NULL)
    enlarge_buffer_text (b, 0);
#endif /* USE_MMAP_FOR_BUFFERS */

  if (current_buffer == b)
    return;

  set_buffer_internal_2 (b);
}

/* Like set_buffer_internal_1, but doesn't check whether B is already
   the current buffer.  Called upon switch of the current thread, see
   post_acquire_global_lock.  */
void set_buffer_internal_2 (register struct buffer *b)
{
  register struct buffer *old_buf;
  register Lisp_Object tail;

  BUFFER_CHECK_INDIRECTION (b);

  old_buf = current_buffer;
  current_buffer = b;
  last_known_column_point = -1;   /* Invalidate indentation cache.  */

  if (old_buf)
    {
      /* Put the undo list back in the base buffer, so that it appears
	 that an indirect buffer shares the undo list of its base.  */
      if (old_buf->base_buffer)
	bset_undo_list (old_buf->base_buffer, BVAR (old_buf, undo_list));

      /* If the old current buffer has markers to record PT, BEGV and ZV
	 when it is not current, update them now.  */
      record_buffer_markers (old_buf);
    }

  /* Get the undo list from the base buffer, so that it appears
     that an indirect buffer shares the undo list of its base.  */
  if (b->base_buffer)
    bset_undo_list (b, BVAR (b->base_buffer, undo_list));

  /* If the new current buffer has markers to record PT, BEGV and ZV
     when it is not current, fetch them now.  */
  fetch_buffer_markers (b);

  /* Look down buffer's list of local Lisp variables
     to find and update any that forward into C variables.  */

  do
    {
      for (tail = BVAR (b, local_var_alist); CONSP (tail); tail = XCDR (tail))
	{
	  Lisp_Object var = XCAR (XCAR (tail));
	  struct Lisp_Symbol *sym = XSYMBOL (var);
	  if (sym->u.s.redirect == SYMBOL_LOCALIZED /* Just to be sure.  */
	      && SYMBOL_BLV (sym)->fwd)
	    /* Just reference the variable
	       to cause it to become set for this buffer.  */
	    Fsymbol_value (var);
	}
    }
  /* Do the same with any others that were local to the previous buffer */
  while (b != old_buf && (b = old_buf, b));
}

/* Switch to buffer B temporarily for redisplay purposes.
   This avoids certain things that don't need to be done within redisplay.  */

void
set_buffer_temp (struct buffer *b)
{
  register struct buffer *old_buf;

  if (current_buffer == b)
    return;

  old_buf = current_buffer;
  current_buffer = b;

  /* If the old current buffer has markers to record PT, BEGV and ZV
     when it is not current, update them now.  */
  record_buffer_markers (old_buf);

  /* If the new current buffer has markers to record PT, BEGV and ZV
     when it is not current, fetch them now.  */
  fetch_buffer_markers (b);
}

DEFUN ("set-buffer", Fset_buffer, Sset_buffer, 1, 1, 0,
       doc: /* Make buffer BUFFER-OR-NAME current for editing operations.
BUFFER-OR-NAME may be a buffer or the name of an existing buffer.
See also `with-current-buffer' when you want to make a buffer current
temporarily.  This function does not display the buffer, so its effect
ends when the current command terminates.  Use `switch-to-buffer' or
`pop-to-buffer' to switch buffers permanently.
The return value is the buffer made current.  */)
  (register Lisp_Object buffer_or_name)
{
  register Lisp_Object buffer;
  buffer = Fget_buffer (buffer_or_name);
  if (NILP (buffer))
    nsberror (buffer_or_name);
  if (!BUFFER_LIVE_P (XBUFFER (buffer)))
    error ("Selecting deleted buffer");
  set_buffer_internal (XBUFFER (buffer));
  return buffer;
}

void
restore_buffer (Lisp_Object buffer_or_name)
{
  Fset_buffer (buffer_or_name);
}

/* Set the current buffer to BUFFER provided if it is alive.  */

void
set_buffer_if_live (Lisp_Object buffer)
{
  if (BUFFER_LIVE_P (XBUFFER (buffer)))
    set_buffer_internal (XBUFFER (buffer));
}

DEFUN ("barf-if-buffer-read-only", Fbarf_if_buffer_read_only,
				   Sbarf_if_buffer_read_only, 0, 1, 0,
       doc: /* Signal a `buffer-read-only' error if the current buffer is read-only.
If the text under POSITION (which defaults to point) has the
`inhibit-read-only' text property set, the error will not be raised.  */)
  (Lisp_Object position)
{
  if (NILP (position))
    XSETFASTINT (position, PT);
  else
    CHECK_FIXNUM (position);

  if (!NILP (BVAR (current_buffer, read_only))
      && NILP (Vinhibit_read_only)
      && NILP (Fget_text_property (position, Qinhibit_read_only, Qnil)))
    xsignal1 (Qbuffer_read_only, Fcurrent_buffer ());
  return Qnil;
}

DEFUN ("erase-buffer", Ferase_buffer, Serase_buffer, 0, 0, "*",
       doc: /* Delete the entire contents of the current buffer.
Any narrowing restriction in effect (see `narrow-to-region') is removed,
so the buffer is truly empty after this.  */)
  (void)
{
  labeled_restrictions_remove_in_current_buffer ();
  Fwiden ();

  del_range (BEG, Z);

  current_buffer->last_window_start = 1;
  /* Prevent warnings, or suspension of auto saving, that would happen
     if future size is less than past size.  Use of erase-buffer
     implies that the future text is not really related to the past text.  */
  XSETFASTINT (BVAR (current_buffer, save_length), 0);
  return Qnil;
}

void
validate_region (Lisp_Object *b, Lisp_Object *e)
{
  EMACS_INT beg = fix_position (*b), end = fix_position (*e);

  if (end < beg)
    {
      EMACS_INT tem = beg;  beg = end;  end = tem;
    }

  if (! (BEGV <= beg && end <= ZV))
    args_out_of_range_3 (Fcurrent_buffer (), *b, *e);

  *b = make_fixnum (beg);
  *e = make_fixnum (end);
}

/* Advance BYTE_POS up to a character boundary
   and return the adjusted position.  */

ptrdiff_t
advance_to_char_boundary (ptrdiff_t byte_pos)
{
  int c;

  if (byte_pos == BEG)
    /* Beginning of buffer is always a character boundary.  */
    return BEG;

  c = BYTE_AT_BYTEPOS (byte_pos);
  if (! CHAR_HEAD_P (c))
    {
      /* We should advance BYTE_POS only when C is a constituent of a
         multibyte sequence.  */
      ptrdiff_t orig_byte_pos = byte_pos;

      do
	{
	  byte_pos--;
	  c = BYTE_AT_BYTEPOS (byte_pos);
	}
      while (! CHAR_HEAD_P (c) && byte_pos > BEG);
      byte_pos += next_char_len (byte_pos);
      if (byte_pos < orig_byte_pos)
	byte_pos = orig_byte_pos;
      /* If C is a constituent of a multibyte sequence, BYTE_POS was
         surely advance to the correct character boundary.  If C is
         not, BYTE_POS was unchanged.  */
    }

  return byte_pos;
}

static void
swap_buffer_overlays (struct buffer *buffer, struct buffer *other)
{
  struct itree_node *node;

  ITREE_FOREACH (node, buffer->overlays, PTRDIFF_MIN, PTRDIFF_MAX, ASCENDING)
    XOVERLAY (node->data)->buffer = other;

  ITREE_FOREACH (node, other->overlays, PTRDIFF_MIN, PTRDIFF_MAX, ASCENDING)
    XOVERLAY (node->data)->buffer = buffer;

  /* Swap the interval trees. */
  void *tmp = buffer->overlays;
  buffer->overlays = other->overlays;
  other->overlays = tmp;
}

DEFUN ("buffer-swap-text", Fbuffer_swap_text, Sbuffer_swap_text,
       1, 1, 0,
       doc: /* Swap the text between current buffer and BUFFER.
Using this function from `save-excursion' might produce surprising
results, see Info node `(elisp)Swapping Text'.  */)
  (Lisp_Object buffer)
{
  struct buffer *other_buffer;
  CHECK_BUFFER (buffer);
  other_buffer = XBUFFER (buffer);

  if (!BUFFER_LIVE_P (other_buffer))
    error ("Cannot swap a dead buffer's text");

  /* Actually, it probably works just fine.
   * if (other_buffer == current_buffer)
   *   error ("Cannot swap a buffer's text with itself"); */

  /* Actually, this may be workable as well, tho probably only if they're
     *both* indirect.  */
  if (other_buffer->base_buffer
      || current_buffer->base_buffer)
    error ("Cannot swap indirect buffers's text");

  { /* This is probably harder to make work.  */
    Lisp_Object tail, other;
    FOR_EACH_LIVE_BUFFER (tail, other)
      if (XBUFFER (other)->base_buffer == other_buffer
	  || XBUFFER (other)->base_buffer == current_buffer)
	error ("One of the buffers to swap has indirect buffers");
  }

#define swapfield(field, type) \
  do {							\
    type tmp##field = other_buffer->field;		\
    other_buffer->field = current_buffer->field;	\
    current_buffer->field = tmp##field;			\
  } while (0)
#define swapfield_(field, type) \
  do {							\
    type tmp##field = BVAR (other_buffer, field);		\
    bset_##field (other_buffer, BVAR (current_buffer, field));	\
    bset_##field (current_buffer, tmp##field);			\
  } while (0)

  swapfield (own_text, struct buffer_text);
  eassert (current_buffer->text == &current_buffer->own_text);
  eassert (other_buffer->text == &other_buffer->own_text);
#ifdef REL_ALLOC
  r_alloc_reset_variable ((void **) &current_buffer->own_text.beg,
			  (void **) &other_buffer->own_text.beg);
  r_alloc_reset_variable ((void **) &other_buffer->own_text.beg,
			  (void **) &current_buffer->own_text.beg);
#endif /* REL_ALLOC */

  swapfield (pt, ptrdiff_t);
  swapfield (pt_byte, ptrdiff_t);
  swapfield (begv, ptrdiff_t);
  swapfield (begv_byte, ptrdiff_t);
  swapfield (zv, ptrdiff_t);
  swapfield (zv_byte, ptrdiff_t);
  eassert (!current_buffer->base_buffer);
  eassert (!other_buffer->base_buffer);
  swapfield (indirections, ptrdiff_t);
  current_buffer->clip_changed = 1;	other_buffer->clip_changed = 1;
  swapfield (newline_cache, struct region_cache *);
  swapfield (width_run_cache, struct region_cache *);
  swapfield (bidi_paragraph_cache, struct region_cache *);
  current_buffer->prevent_redisplay_optimizations_p = 1;
  other_buffer->prevent_redisplay_optimizations_p = 1;
  swapfield (long_line_optimizations_p, bool_bf);
  swapfield_ (undo_list, Lisp_Object);
  swapfield_ (mark, Lisp_Object);
  swapfield_ (mark_active, Lisp_Object); /* Belongs with the `mark'.  */
  /* The parser-side syntax table describes the text that swaps with
     `own_text', so it goes with it.  */
  swapfield (syntax_props_, Lisp_Object);
  swapfield_ (enable_multibyte_characters, Lisp_Object);
  swapfield_ (bidi_display_reordering, Lisp_Object);
  swapfield_ (bidi_paragraph_direction, Lisp_Object);
  swapfield_ (bidi_paragraph_separate_re, Lisp_Object);
  swapfield_ (bidi_paragraph_start_re, Lisp_Object);
  /* FIXME: Not sure what we should do with these *_marker fields.
     Hopefully they're just nil anyway.  */
  swapfield_ (pt_marker, Lisp_Object);
  swapfield_ (begv_marker, Lisp_Object);
  swapfield_ (zv_marker, Lisp_Object);
  bset_point_before_scroll (current_buffer, Qnil);
  bset_point_before_scroll (other_buffer, Qnil);

#ifdef HAVE_TREE_SITTER
  swapfield_ (ts_parser_list, Lisp_Object);
  swapfield (ts_linecol_begv, struct ts_linecol);
  swapfield (ts_linecol_point, struct ts_linecol);
  swapfield (ts_linecol_zv, struct ts_linecol);
#endif

  modiff_incr (&current_buffer->text->modiff, 1);
  modiff_incr (&other_buffer->text->modiff, 1);
  modiff_incr (&current_buffer->text->chars_modiff, 1);
  modiff_incr (&other_buffer->text->chars_modiff, 1);
  modiff_incr (&current_buffer->text->overlay_modiff, 1);
  modiff_incr (&other_buffer->text->overlay_modiff, 1);
  current_buffer->text->beg_unchanged = current_buffer->text->gpt;
  current_buffer->text->end_unchanged = current_buffer->text->gpt;
  other_buffer->text->beg_unchanged = other_buffer->text->gpt;
  other_buffer->text->end_unchanged = other_buffer->text->gpt;
  swap_buffer_overlays (current_buffer, other_buffer);
  {
    DO_MARKERS (current_buffer, m)
      {
	if (m->buffer == other_buffer)
	  m->buffer = current_buffer;
	else
	  /* Since there's no indirect buffer in sight, markers on
	     BUF_MARKERS(buf) should either be for `buf' or dead.  */
	  eassert (!m->buffer);
      }
    END_DO_MARKERS;
    DO_MARKERS (other_buffer, m)
      {
	if (m->buffer == current_buffer)
	  m->buffer = other_buffer;
	else
	  /* Since there's no indirect buffer in sight, markers on
	     BUF_MARKERS(buf) should either be for `buf' or dead.  */
	  eassert (!m->buffer);
      }
    END_DO_MARKERS;
  }
  { /* Some of the C code expects that both window markers of a
       live window points to that window's buffer.  So since we
       just swapped the markers between the two buffers, we need
       to undo the effect of this swap for window markers.  */
    Lisp_Object w = selected_window, ws = Qnil;
    Lisp_Object buf1, buf2;
    XSETBUFFER (buf1, current_buffer); XSETBUFFER (buf2, other_buffer);

    while (NILP (Fmemq (w, ws)))
      {
	ws = Fcons (w, ws);
	if (MARKERP (XWINDOW (w)->pointm)
	    && (BASE_EQ (XWINDOW (w)->contents, buf1)
		|| BASE_EQ (XWINDOW (w)->contents, buf2)))
	  Fset_marker (XWINDOW (w)->pointm,
		       make_fixnum
		       (BUF_BEGV (XBUFFER (XWINDOW (w)->contents))),
		       XWINDOW (w)->contents);
	/* Blindly copied from pointm part.  */
	if (MARKERP (XWINDOW (w)->old_pointm)
	    && (BASE_EQ (XWINDOW (w)->contents, buf1)
		|| BASE_EQ (XWINDOW (w)->contents, buf2)))
	  Fset_marker (XWINDOW (w)->old_pointm,
		       make_fixnum
		       (BUF_BEGV (XBUFFER (XWINDOW (w)->contents))),
		       XWINDOW (w)->contents);
	if (MARKERP (XWINDOW (w)->start)
	    && (BASE_EQ (XWINDOW (w)->contents, buf1)
		|| BASE_EQ (XWINDOW (w)->contents, buf2)))
	  Fset_marker (XWINDOW (w)->start,
		       make_fixnum
		       (XBUFFER (XWINDOW (w)->contents)->last_window_start),
		       XWINDOW (w)->contents);
	w = Fnext_window (w, Qt, Qt);
      }
  }

  if (current_buffer->text->intervals)
    (eassert (BASE_EQ (current_buffer->text->intervals->up.obj, buffer)),
     XSETBUFFER (current_buffer->text->intervals->up.obj, current_buffer));
  if (other_buffer->text->intervals)
    (eassert (BASE_EQ (other_buffer->text->intervals->up.obj,
		       Fcurrent_buffer ())),
     XSETBUFFER (other_buffer->text->intervals->up.obj, other_buffer));

  return Qnil;
}

DEFUN ("set-buffer-multibyte", Fset_buffer_multibyte, Sset_buffer_multibyte,
       1, 1, 0,
       doc: /* Set the multibyte flag of the current buffer to FLAG.
If FLAG is t, this makes the buffer a multibyte buffer.
If FLAG is nil, this makes the buffer a single-byte buffer.
In these cases, the buffer contents remain unchanged as a sequence of
bytes but the contents viewed as characters do change.
If FLAG is `to', this makes the buffer a multibyte buffer by changing
all eight-bit bytes to eight-bit characters.
If the multibyte flag was really changed, undo information of the
current buffer is cleared.  */)
  (Lisp_Object flag)
{
#ifndef HAVE_MPS
  struct Lisp_Marker *tail, *markers;
#endif
  Lisp_Object btail, other;
  bool narrowed = (BEG != BEGV || Z != ZV);
  bool modified_p = !NILP (Fbuffer_modified_p (Qnil));
  Lisp_Object old_undo = BVAR (current_buffer, undo_list);

  if (current_buffer->base_buffer)
    error ("Cannot do `set-buffer-multibyte' on an indirect buffer");

  /* Do nothing if nothing actually changes.  */
  if (NILP (flag) == NILP (BVAR (current_buffer, enable_multibyte_characters)))
    return flag;

  if (narrowed)
    error ("Changing multibyteness in a narrowed buffer");

  /* Section 550: capture the old text from the mirror before the
     conversion replaces it; the loops below read this copy instead of
     gap addresses.  */
  Lisp_Object oldroot = buffer_rope_sync (current_buffer);
  ptrdiff_t old_nbytes = rope_bytes (oldroot);
  ptrdiff_t old_nchars = rope_chars (oldroot);
  eassert (old_nchars == Z - BEG && old_nbytes == Z_BYTE - BEG_BYTE);
  unsigned char *oldbytes = xmalloc (old_nbytes + 1);
  if (old_nbytes > 0)
    buffer_rope_copy_bytes (current_buffer, 0, old_nbytes, oldbytes);

  bool new_multibyte = !NILP (flag);
  ptrdiff_t max_bytes = old_nbytes + 1;
  if (new_multibyte
      && (ckd_mul (&max_bytes, old_nbytes, 2)
	  || ckd_add (&max_bytes, max_bytes, 1)))
    string_overflow ();
  unsigned char *newbytes = xmalloc (max_bytes);
  ptrdiff_t new_nbytes = 0, new_nchars = 0;

  if (new_multibyte)
    {
      for (ptrdiff_t i = 0; i < old_nbytes; )
	{
	  unsigned char c = oldbytes[i];

	  if (ASCII_CHAR_P (c))
	    {
	      newbytes[new_nbytes++] = c;
	      i++;
	      new_nchars++;
	    }
	  else if (EQ (flag, Qt))
	    {
	      int len = multibyte_length (oldbytes + i,
					  oldbytes + old_nbytes,
					  true, false);

	      if (len > 0)
		{
		  memcpy (newbytes + new_nbytes, oldbytes + i, len);
		  new_nbytes += len;
		  i += len;
		  new_nchars++;
		}
	      else
		{
		  new_nbytes += BYTE8_STRING (c, newbytes + new_nbytes);
		  i++;
		  new_nchars++;
		}
	    }
	  else
	    {
	      new_nbytes += BYTE8_STRING (c, newbytes + new_nbytes);
	      i++;
	      new_nchars++;
	    }
	}
    }
  else
    {
      for (ptrdiff_t i = 0; i < old_nbytes; )
	{
	  unsigned char c = oldbytes[i];

	  if (ASCII_CHAR_P (c))
	    newbytes[new_nbytes++] = c, i++;
	  else if (CHAR_BYTE8_HEAD_P (c))
	    {
	      eassert (i + 1 < old_nbytes);
	      newbytes[new_nbytes++]
		= 0x80 | ((c & 0x01) << 6) | (oldbytes[i + 1] & 0x3F);
	      i += 2;
	    }
	  else
	    {
	      int bytes = BYTES_BY_CHAR_HEAD (c);
	      eassert (i + bytes <= old_nbytes);
	      memcpy (newbytes + new_nbytes, oldbytes + i, bytes);
	      new_nbytes += bytes;
	      i += bytes;
	    }
	}
      new_nchars = new_nbytes;
    }

  /* Build the converted mirror now, from the staged bytes.  */
  Lisp_Object newroot
    = rope_from_bytes (newbytes, new_nbytes, new_multibyte);
  xfree (newbytes);

  /* Section 556: the conversion loops below edit the text through
     del_range_2/insert_1_both/set_buffer_byte.  Keep an authoritative
     intermediate unibyte rope over the original bytes so those edits
     splice and refill the bounded window without ever dropping the
     mirror.  */
  Lisp_Object old_unibyte_root
    = rope_from_bytes (oldbytes, old_nbytes, false);

  /* The carried syntax table is indexed by character positions, which
     the conversion below changes; drop it.  */
  current_buffer->syntax_props_ = Qnil;

  /* Don't record these buffer changes.  We will put a special undo entry
     instead.  */
  bset_undo_list (current_buffer, Qt);

  /* If the cached position is for this buffer, clear it out.  */
  clear_charpos_cache (current_buffer);

  invalidate_buffer_caches (current_buffer, BEGV, ZV);

  if (NILP (flag))
    {
      ptrdiff_t pos = BEG;
      ptrdiff_t i = 0;

      /* Do this first, so it can use CHAR_TO_BYTE
	 to calculate the old correspondences.  */
      set_intervals_multibyte (false);
      set_overlays_multibyte (false);

      /* Section 556: install the unibyte interpretation of the old
	 bytes before the loop's deletions and byte patches run.  */
      current_buffer->text->rope = old_unibyte_root;
      current_buffer->text->rope_modiff = current_buffer->text->chars_modiff;
      current_buffer->text->rope_pre_modiff = 0;
      current_buffer->text->rope_edit_count = 0;
      current_buffer->text->rope_valid = true;
      current_buffer->text->rope_before_valid = false;
      current_buffer->text->rope_live = false;

      bset_enable_multibyte_characters (current_buffer, Qnil);

      Z = Z_BYTE;
      BEGV = BEGV_BYTE;
      ZV = ZV_BYTE;
      GPT = GPT_BYTE;
      TEMP_SET_PT_BOTH (PT_BYTE, PT_BYTE);

      DO_MARKERS (current_buffer, tail)
	{
	  tail->charpos = tail->bytepos;
	}
      END_DO_MARKERS;

      /* Convert multibyte form of 8-bit characters to unibyte.  */
      while (i < old_nbytes)
	{
	  unsigned char c = oldbytes[i];

	  if (ASCII_CHAR_P (c))
	    pos++, i++;
	  else if (CHAR_BYTE8_HEAD_P (c))
	    {
	      eassert (i + 1 < old_nbytes);
	      /* Delete all bytes for this 8-bit character but the
		 last one, and change the last one to the character
		 code.  */
	      del_range_2 (pos, pos, pos + 1, pos + 1, 0);
	      set_buffer_byte (pos, 0x80 | ((c & 0x01) << 6)
				    | (oldbytes[i + 1] & 0x3F));
	      pos++;
	      i += 2;
	    }
	  else
	    {
	      int bytes = BYTES_BY_CHAR_HEAD (c);
	      eassert (i + bytes <= old_nbytes);
	      pos += bytes;
	      i += bytes;
	    }
	}

      /* Section 550: install the converted mirror so later readers do
	 not rebuild it from the window.  */
      current_buffer->text->rope = newroot;
      current_buffer->text->rope_modiff = current_buffer->text->chars_modiff;
      current_buffer->text->rope_pre_modiff = 0;
      current_buffer->text->rope_edit_count = 0;
      current_buffer->text->rope_valid = true;
      current_buffer->text->rope_before_valid = false;
      current_buffer->text->rope_live = false;
      buffer_window_refill (current_buffer);
    }
    else
    {
      ptrdiff_t pt = PT;
      ptrdiff_t pos = BEG;
      ptrdiff_t i = 0;

      /* Section 556: install the unibyte rope over the old bytes; the
	 loop's byte patches and insertions keep it authoritative while
	 the multibyte flag is still nil.  */
      current_buffer->text->rope = old_unibyte_root;
      current_buffer->text->rope_modiff = current_buffer->text->chars_modiff;
      current_buffer->text->rope_pre_modiff = 0;
      current_buffer->text->rope_edit_count = 0;
      current_buffer->text->rope_valid = true;
      current_buffer->text->rope_before_valid = false;
      current_buffer->text->rope_live = false;

      /* Make the buffer contents valid as multibyte by converting
	 8-bit characters to multibyte form.  The staged bytes are
	 contiguous, so a sequence is seen whole without moving the
	 gap out of it first.  */
      while (i < old_nbytes)
	{
	  unsigned char c = oldbytes[i];
	  int bytes;

	  if (ASCII_CHAR_P (c))
	    pos++, i++;
	  else if (EQ (flag, Qt)
		   && 0 < (bytes = multibyte_length (oldbytes + i,
						     oldbytes + old_nbytes,
						     true, false)))
	    pos += bytes, i += bytes;
	  else
	    {
	      unsigned char tmp[MAX_MULTIBYTE_LENGTH];
	      int ch = BYTE8_TO_CHAR (c);

	      bytes = CHAR_STRING (ch, tmp);
	      set_buffer_byte (pos, tmp[0]);
	      TEMP_SET_PT_BOTH (pos + 1, pos + 1);
	      bytes--;
	      insert_1_both ((char *) tmp + 1, bytes, bytes, 1, 0, 0);
	      /* Now the gap is after the just inserted data.  */
	      pos = GPT;
	      i++;
	      if (pos <= pt)
		pt += bytes;
	    }
	}

      if (pt != PT)
	TEMP_SET_PT (pt);

      /* Do this first, so that the position conversions below ask the
	 right question.  set_intervals_multibyte needs it too.  */
      bset_enable_multibyte_characters (current_buffer, Qt);

      /* Section 550: install the converted mirror before the
	 character-position bookkeeping, so BYTE_AT_BYTEPOS and
	 BYTE_TO_CHAR read the converted rope and never the gap.  */
      Z = BEG + new_nchars;
      Z_BYTE = BEG_BYTE + new_nbytes;
      current_buffer->text->rope = newroot;
      current_buffer->text->rope_modiff = current_buffer->text->chars_modiff;
      current_buffer->text->rope_pre_modiff = 0;
      current_buffer->text->rope_edit_count = 0;
      current_buffer->text->rope_valid = true;
      current_buffer->text->rope_before_valid = false;
      current_buffer->text->rope_live = false;

      GPT_BYTE = advance_to_char_boundary (GPT_BYTE);
      GPT = BEG + rope_byte_to_char (newroot, GPT_BYTE - BEG_BYTE);

      BEGV_BYTE = advance_to_char_boundary (BEGV_BYTE);
      BEGV = BEG + rope_byte_to_char (newroot, BEGV_BYTE - BEG_BYTE);

      ZV_BYTE = advance_to_char_boundary (ZV_BYTE);
      ZV = BEG + rope_byte_to_char (newroot, ZV_BYTE - BEG_BYTE);

      {
	ptrdiff_t byte = advance_to_char_boundary (PT_BYTE);

	TEMP_SET_PT_BOTH (BEG + rope_byte_to_char (newroot,
						    byte - BEG_BYTE),
			  byte);
      }

#ifdef HAVE_MPS
      DO_MARKERS (current_buffer, tail)
	{
	  Lisp_Object buf_markers = BUF_MARKERS (current_buffer);
	  BUF_MARKERS (current_buffer) = Qnil;
	  tail->bytepos = advance_to_char_boundary (tail->bytepos);
	  tail->charpos = BYTE_TO_CHAR (tail->bytepos);
	  BUF_MARKERS (current_buffer) = buf_markers;
	}
      END_DO_MARKERS;
#else
      tail = markers = BUF_MARKERS (current_buffer);

      /* This prevents BYTE_TO_CHAR (that is, buf_bytepos_to_charpos) from
	 getting confused by the markers that have not yet been updated.
	 It is also a signal that it should never create a marker.  */
      BUF_MARKERS (current_buffer) = NULL;

      for (; tail; tail = tail->next)
	{
	  tail->bytepos = advance_to_char_boundary (tail->bytepos);
	  tail->charpos = BYTE_TO_CHAR (tail->bytepos);
	}

      /* Make sure no markers were put on the chain
	 while the chain value was incorrect.  */
      if (BUF_MARKERS (current_buffer))
	emacs_abort ();

      BUF_MARKERS (current_buffer) = markers;
#endif

      /* Do this last, so it can calculate the new correspondences
	 between chars and bytes.  */
      /* FIXME: Is it worth the trouble, really?  Couldn't we just throw
         away all the text-properties instead of trying to guess how
         to adjust them?  AFAICT the result is not reliable anyway.  */
      set_intervals_multibyte (true);
      set_overlays_multibyte (true);
      buffer_window_refill (current_buffer);
    }

  xfree (oldbytes);

  if (!EQ (old_undo, Qt))
    {
      /* Represent all the above changes by a special undo entry.  */
      bset_undo_list (current_buffer,
		      Fcons (list3 (Qapply,
				    Qset_buffer_multibyte,
				    NILP (flag) ? Qt : Qnil),
			     old_undo));
    }

  current_buffer->prevent_redisplay_optimizations_p = 1;

  /* If buffer is shown in a window, let redisplay consider other windows.  */
  if (buffer_window_count (current_buffer))
    windows_or_buffers_changed = 10;

  /* Copy this buffer's new multibyte status
     into all of its indirect buffers.  */
  FOR_EACH_LIVE_BUFFER (btail, other)
    {
      struct buffer *o = XBUFFER (other);
      if (o->base_buffer == current_buffer && BUFFER_LIVE_P (o))
	{
	  BVAR (o, enable_multibyte_characters)
	    = BVAR (current_buffer, enable_multibyte_characters);
	  o->prevent_redisplay_optimizations_p = true;
	}
    }

  /* Restore the modifiedness of the buffer.  */
  if (!modified_p && !NILP (Fbuffer_modified_p (Qnil)))
    Fset_buffer_modified_p (Qnil);

  /* Update coding systems of this buffer's process (if any).  */
  {
    Lisp_Object process;

    process = Fget_buffer_process (Fcurrent_buffer ());
    if (PROCESSP (process))
      setup_process_coding_systems (process);
  }

  return flag;
}

DEFUN ("kill-all-local-variables", Fkill_all_local_variables,
       Skill_all_local_variables, 0, 1, 0,
       doc: /* Switch to Fundamental mode by killing current buffer's local variables.
Most local variable bindings are eliminated so that the default values
become effective once more.  Also, the syntax table is set from
`standard-syntax-table', the local keymap is set to nil,
and the abbrev table from `fundamental-mode-abbrev-table'.
This function also forces redisplay of the mode line.

Every function to select a new major mode starts by
calling this function.

As a special exception, local variables whose names have a non-nil
`permanent-local' property are not eliminated by this function.  If
the optional KILL-PERMANENT argument is non-nil, clear out these local
variables, too.

If KILL-PERMANENT is the symbol `permanent-local', kill local variables
and ignore variable watchers.  If KILL-PERMANENT is the symbol `reset',
ignore variable watchers and reset the buffer as if newly created.  Use
these with caution.  For example, `reset' sets buffer variables such as
`default-directory' to nil and may result in unexpected behavior.

The first thing this function does is run
the normal hook `change-major-mode-hook'.  */)
  (Lisp_Object kill_permanent)
{
  run_hook (Qchange_major_mode_hook);

  int permanent_too = 0;
  if (!NILP (kill_permanent))
    {
      permanent_too = 2;
      if (EQ (kill_permanent, Qpermanent_local))
        permanent_too = 1;
      else if (EQ (kill_permanent, Qreset))
        {
          permanent_too = 1;
          reset_buffer (current_buffer);
        }
    }

  /* Actually eliminate all local bindings of this buffer.  */
  reset_buffer_local_variables (current_buffer, permanent_too);

  /* Force mode-line redisplay.  Useful here because all major mode
     commands call this function.  */
  bset_update_mode_line (current_buffer);

  return Qnil;
}


/* Find all the overlays in the current buffer that overlap the range
   [BEG, END).

   If EMPTY is true, include empty overlays in that range and also
   those at END, provided END denotes the position at the end of the
   buffer.

   If TRAILING is true, include overlays that begin at ZV.
   (FIXME: This argument is nowadays effectively ignored, since the code
   no longer pays any attention to ZV.  We basically rely on the caller
   to ensure that TRAILING is only true when END > ZV.  This happens, e.g.,
   when we are called from overlays_at with BEG = ZV and END = ZV + 1.)

   Return the number found, and store them in a vector in *VEC_PTR.
   Store in *LEN_PTR the size allocated for the vector.
   Store in *NEXT_PTR the next position after POS where an overlay starts,
     or Z if there are no more overlays after POS.
   NEXT_PTR may be 0, meaning don't store that info.

   *VEC_PTR and *LEN_PTR should contain a valid vector and size
   when this function is called.

   If EXTEND, make the vector bigger if necessary.  If not, never
   extend the vector, and store only as many overlays as will fit.
   But still return the total number of overlays.
*/

static ptrdiff_t
overlays_in (ptrdiff_t beg, ptrdiff_t end, bool extend,
	     Lisp_Object **vec_ptr, ptrdiff_t *len_ptr,
	     bool empty, bool trailing,
             ptrdiff_t *next_ptr)
{
  ptrdiff_t idx = 0;
  ptrdiff_t len = *len_ptr;
  ptrdiff_t next = Z;
  Lisp_Object *vec = *vec_ptr;
  struct itree_node *node;

  /* Extend the search range if overlays beginning at Z are wanted.  */
  ptrdiff_t search_end = Z;
  if (end >= Z && (empty || trailing))
    ++search_end;

  ITREE_FOREACH (node, current_buffer->overlays, beg, search_end,
                 ASCENDING)
    {
      if (node->begin > end)
        {
          next = min (next, node->begin);
          break;
        }
      else if (node->begin == end)
        {
          next = node->begin;
          if ((! empty || end < Z) && beg < end)
            break;
          if (empty && node->begin != node->end)
            continue;
        }

      if (! empty && node->begin == node->end)
        continue;

      if (extend && idx == len)
        {
#ifdef HAVE_MPS
          vec = igc_xpalloc_ambig (vec, len_ptr, 1, OVERLAY_COUNT_MAX,
				   sizeof *vec, "overlays_in");
#else
          vec = xpalloc (vec, len_ptr, 1, OVERLAY_COUNT_MAX,
                         sizeof *vec);
#endif
          *vec_ptr = vec;
          len = *len_ptr;
        }
      if (idx < len)
        vec[idx] = node->data;
      /* Keep counting overlays even if we can't return them all.  */
      idx++;
    }
  if (next_ptr)
    *next_ptr = next ? next : Z;

  return idx;
}

/* Find all non-empty overlays in the current buffer that contain
   position POS.

   See overlays_in for the meaning of the arguments.
  */

ptrdiff_t
overlays_at (ptrdiff_t pos, bool extend,
             Lisp_Object **vec_ptr, ptrdiff_t *len_ptr,
             ptrdiff_t *next_ptr)
{
  return overlays_in (pos, pos + 1, extend, vec_ptr, len_ptr,
		      false, true, next_ptr);
}

ptrdiff_t
next_overlay_change (ptrdiff_t pos)
{
  ptrdiff_t next = ZV;
  struct itree_node *node;

  ITREE_FOREACH (node, current_buffer->overlays, pos, next, ASCENDING)
    {
      if (node->begin > pos)
        {
          /* If we reach this branch, node->begin must be the least upper bound
             of pos, because the search is limited to [pos,next) . */
          eassert (node->begin < next);
          next = node->begin;
          break;
        }
      else if (node->begin < node->end && node->end < next)
        {
          next = node->end;
          ITREE_FOREACH_NARROW (pos, next);
        }
    }

  return next;
}

static ptrdiff_t
previous_overlay_change (ptrdiff_t pos)
{
  struct itree_node *node;
  ptrdiff_t prev = BEGV;

  ITREE_FOREACH (node, current_buffer->overlays, prev, pos, DESCENDING)
    {
      if (node->end < pos)
        prev = node->end;
      else
        prev = max (prev, node->begin);
      ITREE_FOREACH_NARROW (prev, pos);
    }

  return prev;
}

/* Return true if there exists an overlay with a non-nil
   `mouse-face' property overlapping OVERLAY.  */

bool
mouse_face_overlay_overlaps (Lisp_Object overlay)
{
  ptrdiff_t start = OVERLAY_START (overlay);
  ptrdiff_t end = OVERLAY_END (overlay);
  Lisp_Object tem;
  struct itree_node *node;

  ITREE_FOREACH (node, current_buffer->overlays,
                 start, min (end, ZV) + 1,
                 ASCENDING)
    {
      if (node->begin < end && node->end > start
          && node->begin < node->end
          && !BASE_EQ (node->data, overlay)
          && (tem = Foverlay_get (overlay, Qmouse_face),
	      !NILP (tem)))
	return true;
    }
  return false;
}

/* Return the value of the 'display-line-numbers-disable' property at
   EOB, if there's an overlay at ZV with a non-nil value of that property.  */
bool
disable_line_numbers_overlay_at_eob (void)
{
  Lisp_Object tem = Qnil;
  struct itree_node *node;

  ITREE_FOREACH (node, current_buffer->overlays, ZV, ZV, ASCENDING)
    {
      if ((tem = Foverlay_get (node->data, Qdisplay_line_numbers_disable),
	   !NILP (tem)))
	return true;
    }
  return false;
}


/* Fast function to just test if we're at an overlay boundary.

   Returns true if some overlay starts or ends (or both) at POS,
*/
bool
overlay_touches_p (ptrdiff_t pos)
{
  struct itree_node *node;

  /* We need to find overlays ending in pos, as well as empty ones at
     pos. */
  ITREE_FOREACH (node, current_buffer->overlays, pos - 1, pos + 1, DESCENDING)
    if (node->begin == pos || node->end == pos)
      return true;
  return false;
}


int
compare_overlays (const void *v1, const void *v2)
{
  const struct sortvec *s1 = v1;
  const struct sortvec *s2 = v2;
  /* Return 1 if s1 should take precedence, -1 if v2 should take precedence,
     and 0 if they're equal.  */
  if (s1->priority != s2->priority)
    return s1->priority < s2->priority ? -1 : 1;
  /* If the priority is equal, give precedence to the one not covered by the
     other.  If neither covers the other, obey spriority.  */
  else if (s1->beg < s2->beg)
    return (s1->end < s2->end && s1->spriority > s2->spriority ? 1 : -1);
  else if (s1->beg > s2->beg)
    return (s1->end > s2->end && s1->spriority < s2->spriority ? -1 : 1);
  else if (s1->end != s2->end)
    return s2->end < s1->end ? -1 : 1;
  else if (s1->spriority != s2->spriority)
    return (s1->spriority < s2->spriority ? -1 : 1);
  else if (BASE_EQ (s1->overlay, s2->overlay))
    return 0;
  else
    /* Avoid the non-determinism of qsort by choosing an arbitrary ordering
       between "equal" overlays.  The result can still change between
       invocations of Emacs, but it won't change in the middle of
       `find_field' (bug#6830).  */
    return XLI (s1->overlay) < XLI (s2->overlay) ? -1 : 1;
}

void
make_sortvec_item (struct sortvec *item, Lisp_Object overlay)
{
  Lisp_Object tem;
  /* This overlay is good and counts: put it into sortvec.  */
  item->overlay = overlay;
  item->beg = OVERLAY_START (overlay);
  item->end = OVERLAY_END (overlay);
  tem = Foverlay_get (overlay, Qpriority);
  if (NILP (tem))
    {
      item->priority = 0;
      item->spriority = 0;
    }
  else if (FIXNUMP (tem))
    {
      item->priority = XFIXNUM (tem);
      item->spriority = 0;
    }
  else if (CONSP (tem))
    {
      Lisp_Object car = XCAR (tem);
      Lisp_Object cdr = XCDR (tem);
      item->priority  = FIXNUMP (car) ? XFIXNUM (car) : 0;
      item->spriority = FIXNUMP (cdr) ? XFIXNUM (cdr) : 0;
    }
}
/* Sort an array of overlays by priority.  The array is modified in place.
   The return value is the new size; this may be smaller than the original
   size if some of the overlays were invalid or were window-specific.  */
ptrdiff_t
sort_overlays (Lisp_Object *overlay_vec, ptrdiff_t noverlays, struct window *w)
{
  ptrdiff_t i, j;
  USE_SAFE_ALLOCA;
  struct sortvec *sortvec;

  SAFE_NALLOCA (sortvec, 1, noverlays);

  /* Put the valid and relevant overlays into sortvec.  */

  for (i = 0, j = 0; i < noverlays; i++)
    {
      Lisp_Object overlay;

      overlay = overlay_vec[i];
      if (OVERLAYP (overlay)
	  && OVERLAY_START (overlay) > 0
	  && OVERLAY_END (overlay) > 0)
	{
          /* If we're interested in a specific window, then ignore
             overlays that are limited to some other window.  */
          if (w && ! overlay_matches_window (w, overlay))
            continue;
          make_sortvec_item (sortvec + j, overlay);
	  j++;
	}
    }
  noverlays = j;

  /* Sort the overlays into the proper order: increasing priority.  */

  if (noverlays > 1)
    qsort (sortvec, noverlays, sizeof (struct sortvec), compare_overlays);

  for (i = 0; i < noverlays; i++)
    overlay_vec[i] = sortvec[i].overlay;

  SAFE_FREE ();
  return (noverlays);
}

struct sortstr
{
  Lisp_Object string, string2;
  ptrdiff_t size;
  EMACS_INT priority;
};

struct sortstrlist
{
  struct sortstr *buf;	/* An array that expands as needed; never freed.  */
  ptrdiff_t size;	/* Allocated length of that array.  */
  ptrdiff_t used;	/* How much of the array is currently in use.  */
  ptrdiff_t bytes;	/* Total length of the strings in buf.  */
};

/* Buffers for storing information about the overlays touching a given
   position.  These could be automatic variables in overlay_strings, but
   it's more efficient to hold onto the memory instead of repeatedly
   allocating and freeing it.  */
static struct sortstrlist overlay_heads, overlay_tails;
static unsigned char *overlay_str_buf;

/* Allocated length of overlay_str_buf.  */
static ptrdiff_t overlay_str_len;

/* A comparison function suitable for passing to qsort.  */
static int
cmp_for_strings (const void *as1, const void *as2)
{
  struct sortstr const *s1 = as1;
  struct sortstr const *s2 = as2;
  if (s1->size != s2->size)
    return s2->size < s1->size ? -1 : 1;
  if (s1->priority != s2->priority)
    return s1->priority < s2->priority ? -1 : 1;
  return 0;
}

static void
record_overlay_string (struct sortstrlist *ssl, Lisp_Object str,
		       Lisp_Object str2, Lisp_Object pri, ptrdiff_t size)
{
  ptrdiff_t nbytes;

  if (ssl->used == ssl->size)
    {
#ifdef HAVE_MPS
      /* Never freed. */
      eassert (ssl == &overlay_heads || ssl == &overlay_tails);
      ssl->buf = igc_xpalloc_ambig (ssl->buf, &ssl->size, 5, -1,
				    sizeof *ssl->buf,
				    "record_overlay_string");
#else
      ssl->buf = xpalloc (ssl->buf, &ssl->size, 5, -1, sizeof *ssl->buf);
#endif
    }
  ssl->buf[ssl->used].string = str;
  ssl->buf[ssl->used].string2 = str2;
  ssl->buf[ssl->used].size = size;
  ssl->buf[ssl->used].priority = (FIXNUMP (pri) ? XFIXNUM (pri) : 0);
  ssl->used++;

  if (NILP (BVAR (current_buffer, enable_multibyte_characters)))
    nbytes = SCHARS (str);
  else if (! STRING_MULTIBYTE (str))
    nbytes = count_size_as_multibyte (SDATA (str),
				      SBYTES (str));
  else
    nbytes = SBYTES (str);

  if (ckd_add (&nbytes, nbytes, ssl->bytes))
    memory_full_up ();
  ssl->bytes = nbytes;

  if (STRINGP (str2))
    {
      if (NILP (BVAR (current_buffer, enable_multibyte_characters)))
	nbytes = SCHARS (str2);
      else if (! STRING_MULTIBYTE (str2))
	nbytes = count_size_as_multibyte (SDATA (str2),
					  SBYTES (str2));
      else
	nbytes = SBYTES (str2);

      if (ckd_add (&nbytes, nbytes, ssl->bytes))
	memory_full_up ();
      ssl->bytes = nbytes;
    }
}

/* Concatenate the strings associated with overlays that begin or end
   at POS, ignoring overlays that are specific to windows other than W.
   The strings are concatenated in the appropriate order: shorter
   overlays nest inside longer ones, and higher priority inside lower.
   Normally all of the after-strings come first, but zero-sized
   overlays have their after-strings ride along with the
   before-strings because it would look strange to print them
   inside-out.

   Returns the concatenated string's length, and return the pointer to
   that string via PSTR, if that variable is non-NULL.  The storage of
   the concatenated strings may be overwritten by subsequent calls.  */

ptrdiff_t
overlay_strings (ptrdiff_t pos, struct window *w, unsigned char **pstr)
{
  bool multibyte = ! NILP (BVAR (current_buffer, enable_multibyte_characters));
  struct itree_node *node;

  overlay_heads.used = overlay_heads.bytes = 0;
  overlay_tails.used = overlay_tails.bytes = 0;

  ITREE_FOREACH (node, current_buffer->overlays, pos - 1, pos + 1, DESCENDING)
    {
      Lisp_Object overlay = node->data;
      eassert (OVERLAYP (overlay));

      ptrdiff_t startpos = node->begin;
      ptrdiff_t endpos = node->end;

      if (endpos != pos && startpos != pos)
	continue;
      Lisp_Object window = Foverlay_get (overlay, Qwindow);
      if (WINDOWP (window) && XWINDOW (window) != w)
	continue;
      Lisp_Object str;
      /* FIXME: Are we really sure that `record_overlay_string` can
         never cause a non-local exit?  */
      if (startpos == pos
	  && (str = Foverlay_get (overlay, Qbefore_string), STRINGP (str)))
	record_overlay_string (&overlay_heads, str,
			       (startpos == endpos
				? Foverlay_get (overlay, Qafter_string)
				: Qnil),
			       Foverlay_get (overlay, Qpriority),
			       endpos - startpos);
      else if (endpos == pos
	  && (str = Foverlay_get (overlay, Qafter_string), STRINGP (str)))
	record_overlay_string (&overlay_tails, str, Qnil,
			       Foverlay_get (overlay, Qpriority),
			       endpos - startpos);
    }

  if (overlay_tails.used > 1)
    qsort (overlay_tails.buf, overlay_tails.used, sizeof (struct sortstr),
	   cmp_for_strings);
  if (overlay_heads.used > 1)
    qsort (overlay_heads.buf, overlay_heads.used, sizeof (struct sortstr),
	   cmp_for_strings);
  if (overlay_heads.bytes || overlay_tails.bytes)
    {
      Lisp_Object tem;
      ptrdiff_t i;
      unsigned char *p;
      ptrdiff_t total;

      if (ckd_add (&total, overlay_heads.bytes, overlay_tails.bytes))
	memory_full_up ();
      if (total > overlay_str_len)
	overlay_str_buf = xpalloc (overlay_str_buf, &overlay_str_len,
				   total - overlay_str_len, -1, 1);

      p = overlay_str_buf;
      for (i = overlay_tails.used; --i >= 0;)
	{
	  ptrdiff_t nbytes;
	  tem = overlay_tails.buf[i].string;
	  nbytes = copy_text (SDATA (tem), p,
			      SBYTES (tem),
			      STRING_MULTIBYTE (tem), multibyte);
	  p += nbytes;
	}
      for (i = 0; i < overlay_heads.used; ++i)
	{
	  ptrdiff_t nbytes;
	  tem = overlay_heads.buf[i].string;
	  nbytes = copy_text (SDATA (tem), p,
			      SBYTES (tem),
			      STRING_MULTIBYTE (tem), multibyte);
	  p += nbytes;
	  tem = overlay_heads.buf[i].string2;
	  if (STRINGP (tem))
	    {
	      nbytes = copy_text (SDATA (tem), p,
				  SBYTES (tem),
				  STRING_MULTIBYTE (tem), multibyte);
	      p += nbytes;
	    }
	}
      if (p != overlay_str_buf + total)
	emacs_abort ();
      if (pstr)
	*pstr = overlay_str_buf;
      return total;
    }
  return 0;
}


void
adjust_overlays_for_insert (ptrdiff_t pos, ptrdiff_t length, bool before_markers)
{
  if (!current_buffer->indirections)
    itree_insert_gap (current_buffer->overlays, pos, length, before_markers);
  else
    {
      struct buffer *base = current_buffer->base_buffer
                            ? current_buffer->base_buffer
                            : current_buffer;
      Lisp_Object tail, other;
      itree_insert_gap (base->overlays, pos, length, before_markers);
      FOR_EACH_LIVE_BUFFER (tail, other)
        if (XBUFFER (other)->base_buffer == base)
	  itree_insert_gap (XBUFFER (other)->overlays, pos, length,
			    before_markers);
    }
}

static void
adjust_overlays_for_delete_in_buffer (struct buffer * buf,
                                      ptrdiff_t pos, ptrdiff_t length)
{
  Lisp_Object hit_list = Qnil;
  struct itree_node *node;

  /* Ideally, the evaporate check would be done directly within
     `itree_delete_gap`, but that code isn't supposed to know about overlays,
     only about `itree_node`s, so it would break an abstraction boundary.  */
  itree_delete_gap (buf->overlays, pos, length);

  /* Delete any zero-sized overlays at position POS, if the `evaporate'
     property is set.  */

  ITREE_FOREACH (node, buf->overlays, pos, pos, ASCENDING)
    {
      if (node->end == pos && node->begin == pos
          && ! NILP (Foverlay_get (node->data, Qevaporate)))
        hit_list = Fcons (node->data, hit_list);
    }

  for (; CONSP (hit_list); hit_list = XCDR (hit_list))
    Fdelete_overlay (XCAR (hit_list));
}

void
adjust_overlays_for_delete (ptrdiff_t pos, ptrdiff_t length)
{
  if (!current_buffer->indirections)
    adjust_overlays_for_delete_in_buffer (current_buffer, pos, length);
  else
    {
      struct buffer *base = current_buffer->base_buffer
                            ? current_buffer->base_buffer
                            : current_buffer;
      Lisp_Object tail, other;
      adjust_overlays_for_delete_in_buffer (base, pos, length);
      FOR_EACH_LIVE_BUFFER (tail, other)
        if (XBUFFER (other)->base_buffer == base)
          adjust_overlays_for_delete_in_buffer (XBUFFER (other), pos, length);
    }
}


DEFUN ("overlayp", Foverlayp, Soverlayp, 1, 1, 0,
       doc: /* Return t if OBJECT is an overlay.  */)
  (Lisp_Object object)
{
  return (OVERLAYP (object) ? Qt : Qnil);
}

DEFUN ("make-overlay", Fmake_overlay, Smake_overlay, 2, 5, 0,
       doc: /* Create a new overlay with range BEG to END in BUFFER and return it.
If omitted, BUFFER defaults to the current buffer.
BEG and END may be integers or markers.
The fourth arg FRONT-ADVANCE, if non-nil, makes the marker
for the front of the overlay advance when text is inserted there
\(which means the text *is not* included in the overlay).
The fifth arg REAR-ADVANCE, if non-nil, makes the marker
for the rear of the overlay advance when text is inserted there
\(which means the text *is* included in the overlay).  */)
  (Lisp_Object beg, Lisp_Object end, Lisp_Object buffer,
   Lisp_Object front_advance, Lisp_Object rear_advance)
{
  Lisp_Object ov;
  struct buffer *b;

  if (NILP (buffer))
    XSETBUFFER (buffer, current_buffer);
  else
    CHECK_BUFFER (buffer);

  b = XBUFFER (buffer);
  if (! BUFFER_LIVE_P (b))
    error ("Attempt to create overlay in a dead buffer");

  if (MARKERP (beg) && !BASE_EQ (Fmarker_buffer (beg), buffer))
    signal_error ("Marker points into wrong buffer", beg);
  if (MARKERP (end) && !BASE_EQ (Fmarker_buffer (end), buffer))
    signal_error ("Marker points into wrong buffer", end);

  CHECK_FIXNUM_COERCE_MARKER (beg);
  CHECK_FIXNUM_COERCE_MARKER (end);

  if (XFIXNUM (beg) > XFIXNUM (end))
    {
      Lisp_Object temp;
      temp = beg; beg = end; end = temp;
    }

  ptrdiff_t obeg = clip_to_bounds (BUF_BEG (b), XFIXNUM (beg), BUF_Z (b));
  ptrdiff_t oend = clip_to_bounds (obeg, XFIXNUM (end), BUF_Z (b));
  ov = build_overlay (! NILP (front_advance),
                      ! NILP (rear_advance), Qnil);
  add_buffer_overlay (b, XOVERLAY (ov), obeg, oend);

  /* We don't need to redisplay the region covered by the overlay, because
     the overlay has no properties at the moment.  */

  return ov;
}

/* Mark a section of BUF as needing redisplay because of overlays changes.  */

static void
modify_overlay (struct buffer *buf, ptrdiff_t start, ptrdiff_t end)
{
  if (start > end)
    {
      ptrdiff_t temp = start;
      start = end;
      end = temp;
    }

  BUF_COMPUTE_UNCHANGED (buf, start, end);

  bset_redisplay (buf);

  modiff_incr (&BUF_OVERLAY_MODIFF (buf), 1);
}

DEFUN ("move-overlay", Fmove_overlay, Smove_overlay, 3, 4, 0,
       doc: /* Set the endpoints of OVERLAY to BEG and END in BUFFER.
If BUFFER is omitted, leave OVERLAY in the same buffer it inhabits now.
If BUFFER is omitted, and OVERLAY is in no buffer, put it in the current
buffer.  */)
  (Lisp_Object overlay, Lisp_Object beg, Lisp_Object end, Lisp_Object buffer)
{
  struct buffer *b, *ob = 0;
  Lisp_Object obuffer;
  specpdl_ref count = SPECPDL_INDEX ();
  ptrdiff_t o_beg UNINIT, o_end UNINIT;

  CHECK_OVERLAY (overlay);
  if (NILP (buffer))
    buffer = Foverlay_buffer (overlay);
  if (NILP (buffer))
    XSETBUFFER (buffer, current_buffer);
  CHECK_BUFFER (buffer);

  if (NILP (Fbuffer_live_p (buffer)))
    error ("Attempt to move overlay to a dead buffer");

  if (MARKERP (beg) && !BASE_EQ (Fmarker_buffer (beg), buffer))
    signal_error ("Marker points into wrong buffer", beg);
  if (MARKERP (end) && !BASE_EQ (Fmarker_buffer (end), buffer))
    signal_error ("Marker points into wrong buffer", end);

  CHECK_FIXNUM_COERCE_MARKER (beg);
  CHECK_FIXNUM_COERCE_MARKER (end);

  if (XFIXNUM (beg) > XFIXNUM (end))
    {
      Lisp_Object temp;
      temp = beg; beg = end; end = temp;
    }

  specbind (Qinhibit_quit, Qt); /* FIXME: Why?  */

  obuffer = Foverlay_buffer (overlay);
  b = XBUFFER (buffer);

  ptrdiff_t n_beg = clip_to_bounds (BUF_BEG (b), XFIXNUM (beg), BUF_Z (b));
  ptrdiff_t n_end = clip_to_bounds (n_beg, XFIXNUM (end), BUF_Z (b));

  if (!NILP (obuffer))
    {
      ob = XBUFFER (obuffer);

      o_beg = OVERLAY_START (overlay);
      o_end = OVERLAY_END (overlay);
    }

  if (! BASE_EQ (buffer, obuffer))
    {
      if (! NILP (obuffer))
        remove_buffer_overlay (XBUFFER (obuffer), XOVERLAY (overlay));
      add_buffer_overlay (XBUFFER (buffer), XOVERLAY (overlay), n_beg, n_end);
    }
  else
    itree_node_set_region (b->overlays, XOVERLAY (overlay)->interval,
                              n_beg, n_end);

  /* If the overlay has changed buffers, do a thorough redisplay.  */
  if (NILP (OVERLAY_PLIST (overlay)))
    ; /* No props so the overlay doesn't affect the display.  */
  else if (!BASE_EQ (buffer, obuffer))
    {
      /* Redisplay where the overlay was.  */
      if (ob)
        modify_overlay (ob, o_beg, o_end);

      /* Redisplay where the overlay is going to be.  */
      modify_overlay (b, n_beg, n_end);
    }
  else
    /* Redisplay the area the overlay has just left, or just enclosed.  */
    {
      if (o_beg == n_beg)
	modify_overlay (b, o_end, n_end);
      else if (o_end == n_end)
	modify_overlay (b, o_beg, n_beg);
      else
	modify_overlay (b, min (o_beg, n_beg), max (o_end, n_end));
    }

  /* Delete the overlay if it is empty after clipping and has the
     evaporate property.  */
  if (n_beg == n_end && !NILP (Foverlay_get (overlay, Qevaporate)))
    { /* We used to call `Fdelete_overlay' here, but it causes problems:
         - At this stage, `overlay' is not included in its buffer's lists
           of overlays (the data-structure is in an inconsistent state),
           contrary to `Fdelete_overlay's assumptions.
         - Most of the work done by Fdelete_overlay has already been done
           here for other reasons.  */
      drop_overlay (XOVERLAY (overlay));
      return unbind_to (count, overlay);
    }

  return unbind_to (count, overlay);
}

DEFUN ("delete-overlay", Fdelete_overlay, Sdelete_overlay, 1, 1, 0,
       doc: /* Delete the overlay OVERLAY from its buffer.  */)
  (Lisp_Object overlay)
{
  struct buffer *b;
  specpdl_ref count = SPECPDL_INDEX ();

  CHECK_OVERLAY (overlay);

  b = OVERLAY_BUFFER (overlay);
  if (! b)
    return Qnil;

  specbind (Qinhibit_quit, Qt);

  drop_overlay (XOVERLAY (overlay));

  /* When deleting an overlay with before or after strings, turn off
     display optimizations for the affected buffer, on the basis that
     these strings may contain newlines.  This is easier to do than to
     check for that situation during redisplay.  */
  if (!windows_or_buffers_changed
      && (!NILP (Foverlay_get (overlay, Qbefore_string))
	  || !NILP (Foverlay_get (overlay, Qafter_string))))
    b->prevent_redisplay_optimizations_p = 1;

  return unbind_to (count, Qnil);
}

DEFUN ("delete-all-overlays", Fdelete_all_overlays, Sdelete_all_overlays, 0, 1, 0,
       doc: /* Delete all overlays of BUFFER.
BUFFER omitted or nil means delete all overlays of the current
buffer.  */)
  (Lisp_Object buffer)
{
  delete_all_overlays (decode_buffer (buffer));
  return Qnil;
}

/* Overlay dissection functions.  */

DEFUN ("overlay-start", Foverlay_start, Soverlay_start, 1, 1, 0,
       doc: /* Return the position at which OVERLAY starts.  */)
  (Lisp_Object overlay)
{
  CHECK_OVERLAY (overlay);
  if (! OVERLAY_BUFFER (overlay))
    return Qnil;

  return make_fixnum (OVERLAY_START (overlay));
}

DEFUN ("overlay-end", Foverlay_end, Soverlay_end, 1, 1, 0,
       doc: /* Return the position at which OVERLAY ends.  */)
  (Lisp_Object overlay)
{
  CHECK_OVERLAY (overlay);
  if (! OVERLAY_BUFFER (overlay))
    return Qnil;

  return make_fixnum (OVERLAY_END (overlay));
}

DEFUN ("overlay-buffer", Foverlay_buffer, Soverlay_buffer, 1, 1, 0,
       doc: /* Return the buffer OVERLAY belongs to.
Return nil if OVERLAY has been deleted.  */)
  (Lisp_Object overlay)
{
  Lisp_Object buffer;

  CHECK_OVERLAY (overlay);

  if (! OVERLAY_BUFFER (overlay))
    return Qnil;

  XSETBUFFER (buffer, OVERLAY_BUFFER (overlay));

  return buffer;
}

DEFUN ("overlay-properties", Foverlay_properties, Soverlay_properties, 1, 1, 0,
       doc: /* Return a list of the properties on OVERLAY.
This is a copy of OVERLAY's plist; modifying its conses has no effect on
OVERLAY.  */)
  (Lisp_Object overlay)
{
  CHECK_OVERLAY (overlay);

  return Fcopy_sequence (OVERLAY_PLIST (overlay));
}


DEFUN ("overlays-at", Foverlays_at, Soverlays_at, 1, 2, 0,
       doc: /* Return a list of the overlays that contain the character at POS.
If SORTED is non-nil, then sort them by decreasing priority.

Zero-length (a.k.a. "empty") overlays that start and stop at POS are not
included in the return value.  Use `overlays-in' if empty overlays are of
interest.

This function can return overlays outside of the current narrowing of
the buffer if POS is outside of the narrowing.  */)
  (Lisp_Object pos, Lisp_Object sorted)
{
  ptrdiff_t len, noverlays;
  Lisp_Object *overlay_vec;
  Lisp_Object result;

  CHECK_FIXNUM_COERCE_MARKER (pos);

  if (!buffer_has_overlays ())
    return Qnil;

  len = 10;
  /* We can't use alloca here because overlays_at can call xrealloc.  */
#ifdef HAVE_MPS
  overlay_vec = igc_xzalloc_ambig (len * sizeof *overlay_vec, __func__);
#else
  overlay_vec = xmalloc (len * sizeof *overlay_vec);
#endif

  /* Put all the overlays we want in a vector in overlay_vec.
     Store the length in len.  */
  noverlays = overlays_at (XFIXNUM (pos), true, &overlay_vec, &len, NULL);

  if (!NILP (sorted))
    noverlays = sort_overlays (overlay_vec, noverlays,
			       WINDOWP (sorted) ? XWINDOW (sorted) : NULL);

  /* Make a list of them all.  */
  result = Flist (noverlays, overlay_vec);

  /* The doc string says the list should be in decreasing order of
     priority, so we reverse the list, because sort_overlays sorts in
     the increasing order of priority.  */
  if (!NILP (sorted))
    result = Fnreverse (result);

#ifdef HAVE_MPS
  igc_xfree (overlay_vec);
#else
  xfree (overlay_vec);
#endif
  return result;
}

DEFUN ("overlays-in", Foverlays_in, Soverlays_in, 2, 2, 0,
       doc: /* Return a list of the overlays that overlap the region BEG ... END.
Overlap means that at least one character between BEG and END is contained
within the overlay.  Note that this excludes the character at (i.e., after)
END.

Empty overlays do not contain any characters, so they are included in the
result if they are located at BEG, between BEG and END, or at END provided
END denotes the position at the end of the buffer.  (If BEG and END are the
same buffer position, an empty overlay at BEG will also be at END, but it
still qualifies because it's at BEG.)

The resulting list of overlays is in an arbitrary unpredictable order.

This function can return overlays outside of the current narrowing of
the buffer if BEG and/or END are outside of the narrowing.  */)
  (Lisp_Object beg, Lisp_Object end)
{
  ptrdiff_t len, noverlays;
  Lisp_Object *overlay_vec;
  Lisp_Object result;

  CHECK_FIXNUM_COERCE_MARKER (beg);
  CHECK_FIXNUM_COERCE_MARKER (end);

  if (!buffer_has_overlays ())
    return Qnil;

  len = 10;
 #ifdef HAVE_MPS
  overlay_vec = igc_xzalloc_ambig (len * sizeof *overlay_vec, __func__);
#else
  overlay_vec = xmalloc (len * sizeof *overlay_vec);
#endif

  /* Put all the overlays we want in a vector in overlay_vec.
     Store the length in len.  */
  noverlays = overlays_in (XFIXNUM (beg), XFIXNUM (end), 1, &overlay_vec, &len,
                           true, false, NULL);

  /* Make a list of them all.  */
  result = Flist (noverlays, overlay_vec);

#ifdef HAVE_MPS
  igc_xfree (overlay_vec);
#else
  xfree (overlay_vec);
#endif
  return result;
}

DEFUN ("next-overlay-change", Fnext_overlay_change, Snext_overlay_change,
       1, 1, 0,
       doc: /* Return the next position after POS where an overlay starts or ends.
If there are no overlay boundaries from POS to (point-max),
the value is (point-max).  */)
  (Lisp_Object pos)
{
  CHECK_FIXNUM_COERCE_MARKER (pos);

  if (!buffer_has_overlays ())
    return make_fixnum (ZV);

  return make_fixnum (next_overlay_change (XFIXNUM (pos)));
}

DEFUN ("previous-overlay-change", Fprevious_overlay_change,
       Sprevious_overlay_change, 1, 1, 0,
       doc: /* Return the previous position before POS where an overlay starts or ends.
If there are no overlay boundaries from (point-min) to POS,
the value is (point-min).  */)
  (Lisp_Object pos)
{

  CHECK_FIXNUM_COERCE_MARKER (pos);

  if (!buffer_has_overlays ())
    return make_fixnum (BEGV);

  return make_fixnum (previous_overlay_change (XFIXNUM (pos)));
}


/* These functions are for debugging overlays.  */

DEFUN ("overlay-lists", Foverlay_lists, Soverlay_lists, 0, 0, 0,
       doc: /* Return a list giving all the overlays of the current buffer.

For backward compatibility, the value is actually a list that
holds another list; the overlays are in the inner list.
The list you get is a copy, so that changing it has no effect.
However, the overlays you get are the real objects that the buffer uses. */)
  (void)
{
  Lisp_Object overlays = Qnil;
  struct itree_node *node;

  ITREE_FOREACH (node, current_buffer->overlays, BEG, Z, DESCENDING)
    overlays = Fcons (node->data, overlays);

  return Fcons (overlays, Qnil);
}

DEFUN ("overlay-recenter", Foverlay_recenter, Soverlay_recenter, 1, 1, 0,
       doc: /* Recenter the overlays of the current buffer around position POS.
That makes overlay lookup faster for positions near POS (but perhaps slower
for positions far away from POS).

Since Emacs 29.1, this function is a no-op, because the implementation
of overlays changed and their lookup is now fast regardless of their
position in the buffer.  In particular, this function no longer affects
the value returned by `overlay-lists'.  */)
  (Lisp_Object pos)
{
  CHECK_FIXNUM_COERCE_MARKER (pos);
  /* Noop */
  return Qnil;
}

DEFUN ("overlay-get", Foverlay_get, Soverlay_get, 2, 2, 0,
       doc: /* Get the property of overlay OVERLAY with property name PROP.  */)
  (Lisp_Object overlay, Lisp_Object prop)
{
  CHECK_OVERLAY (overlay);
  return lookup_char_property (XOVERLAY (overlay)->plist, prop, 0);
}

DEFUN ("overlay-put", Foverlay_put, Soverlay_put, 3, 3, 0,
       doc: /* Set one property of overlay OVERLAY: give property PROP value VALUE.
VALUE will be returned.*/)
  (Lisp_Object overlay, Lisp_Object prop, Lisp_Object value)
{
  Lisp_Object tail;
  struct buffer *b;
  bool changed;

  CHECK_OVERLAY (overlay);

  b = OVERLAY_BUFFER (overlay);

  for (tail = XOVERLAY (overlay)->plist;
       CONSP (tail) && CONSP (XCDR (tail));
       tail = XCDR (XCDR (tail)))
    if (EQ (XCAR (tail), prop))
      {
	changed = !EQ (XCAR (XCDR (tail)), value);
	XSETCAR (XCDR (tail), value);
	goto found;
      }
  /* It wasn't in the list, so add it to the front.  */
  changed = !NILP (value);
  set_overlay_plist
    (overlay, Fcons (prop, Fcons (value, XOVERLAY (overlay)->plist)));
 found:
  if (b)
    {
      if (changed)
	modify_overlay (b, OVERLAY_START (overlay),
                        OVERLAY_END (overlay));
      if (EQ (prop, Qevaporate) && ! NILP (value)
	  && (OVERLAY_START (overlay)
              == OVERLAY_END (overlay)))
	Fdelete_overlay (overlay);
    }

  return value;
}

/* Subroutine of report_overlay_modification.  */

/* Lisp vector holding overlay hook functions to call.
   Vector elements come in pairs.
   Each even-index element is a list of hook functions.
   The following odd-index element is the overlay they came from.

   Before the buffer change, we fill in this vector
   as we call overlay hook functions.
   After the buffer change, we get the functions to call from this vector.
   This way we always call the same functions before and after the change.  */
static Lisp_Object last_overlay_modification_hooks;

/* Number of elements actually used in last_overlay_modification_hooks.  */
static ptrdiff_t last_overlay_modification_hooks_used;

/* Add one functionlist/overlay pair
   to the end of last_overlay_modification_hooks.  */

static void
add_overlay_mod_hooklist (Lisp_Object functionlist, Lisp_Object overlay)
{
  ptrdiff_t oldsize = ASIZE (last_overlay_modification_hooks);

  if (oldsize - 1 <= last_overlay_modification_hooks_used)
    last_overlay_modification_hooks =
      larger_vector (last_overlay_modification_hooks, 2, -1);
  ASET (last_overlay_modification_hooks, last_overlay_modification_hooks_used,
	functionlist); last_overlay_modification_hooks_used++;
  ASET (last_overlay_modification_hooks, last_overlay_modification_hooks_used,
	overlay);      last_overlay_modification_hooks_used++;
}

/* Run the modification-hooks of overlays that include
   any part of the text in START to END.
   If this change is an insertion, also
   run the insert-before-hooks of overlay starting at END,
   and the insert-after-hooks of overlay ending at START.

   This is called both before and after the modification.
   AFTER is true when we call after the modification.

   ARG1, ARG2, ARG3 are arguments to pass to the hook functions.
   When AFTER is nonzero, they are the start position,
   the position after the inserted new text,
   and the length of deleted or replaced old text.  */

void
report_overlay_modification (Lisp_Object start, Lisp_Object end, bool after,
			     Lisp_Object arg1, Lisp_Object arg2, Lisp_Object arg3)
{
  /* True if this change is an insertion.  */
  bool insertion = (after ? XFIXNAT (arg3) == 0 : BASE_EQ (start, end));

  /* We used to run the functions as soon as we found them and only register
     them in last_overlay_modification_hooks for the purpose of the `after'
     case.  But running elisp code as we traverse the list of overlays is
     painful because the list can be modified by the elisp code so we had to
     copy at several places.  We now simply do a read-only traversal that
     only collects the functions to run and we run them afterwards.  It's
     simpler, especially since all the code was already there.  -stef  */

  if (!after)
    {
      struct itree_node *node;
      EMACS_INT begin_arg = XFIXNUM (start);
      EMACS_INT end_arg = XFIXNUM (end);
      /* We are being called before a change.
	 Scan the overlays to find the functions to call.  */
      last_overlay_modification_hooks_used = 0;

      if (! current_buffer->overlays)
        return;
      ITREE_FOREACH (node, current_buffer->overlays,
                     begin_arg - (insertion ? 1 : 0),
                     end_arg   + (insertion ? 1 : 0),
                     ASCENDING)
	{
          Lisp_Object overlay = node->data;
	  ptrdiff_t obegin = OVERLAY_START (overlay);
	  ptrdiff_t oend = OVERLAY_END (overlay);

	  if (insertion && (begin_arg == obegin
			    || end_arg == obegin))
	    {
	      Lisp_Object prop = Foverlay_get (overlay, Qinsert_in_front_hooks);
	      if (!NILP (prop))
		add_overlay_mod_hooklist (prop, overlay);
	    }
	  if (insertion && (begin_arg == oend
			    || end_arg == oend))
	    {
	      Lisp_Object prop = Foverlay_get (overlay, Qinsert_behind_hooks);
	      if (!NILP (prop))
		add_overlay_mod_hooklist (prop, overlay);
	    }
	  /* Test for intersecting intervals.  This does the right thing
	     for both insertion and deletion.  */
	  if (end_arg > obegin && begin_arg < oend)
	    {
	      Lisp_Object prop = Foverlay_get (overlay, Qmodification_hooks);
	      if (!NILP (prop))
		add_overlay_mod_hooklist (prop, overlay);
	    }
	}
    }
  {
    /* Call the functions recorded in last_overlay_modification_hooks.
       First copy the vector contents, in case some of these hooks
       do subsequent modification of the buffer.  */
    ptrdiff_t size = last_overlay_modification_hooks_used;
    Lisp_Object *copy;
    ptrdiff_t i;

    USE_SAFE_ALLOCA;
    SAFE_ALLOCA_LISP (copy, size);
    memcpy (copy, XVECTOR (last_overlay_modification_hooks)->contents,
	    size * word_size);

    for (i = 0; i < size;)
      {
	Lisp_Object prop_i, overlay_i;
	prop_i = copy[i++];
	overlay_i = copy[i++];
	/* It is possible that the recorded overlay has been deleted
	   (which makes its markers' buffers be nil), or that (due to
	   some bug) it belongs to a different buffer.  Only run this
	   hook if the overlay belongs to the current buffer.  */
	if (OVERLAY_BUFFER (overlay_i) == current_buffer)
	  call_overlay_mod_hooks (prop_i, overlay_i, after, arg1, arg2, arg3);
      }

    SAFE_FREE ();
  }
}

static void
call_overlay_mod_hooks (Lisp_Object list, Lisp_Object overlay, bool after,
			Lisp_Object arg1, Lisp_Object arg2, Lisp_Object arg3)
{
  while (CONSP (list))
    {
      if (NILP (arg3))
	calln (XCAR (list), overlay, after ? Qt : Qnil, arg1, arg2);
      else
	calln (XCAR (list), overlay, after ? Qt : Qnil, arg1, arg2, arg3);
      list = XCDR (list);
    }
}

/***********************************************************************
			 Allocation with mmap
 ***********************************************************************/

/* Note: WINDOWSNT implements this stuff on w32heap.c.  */
#if defined USE_MMAP_FOR_BUFFERS && !defined WINDOWSNT

#include <sys/mman.h>

#ifndef MAP_ANON
#ifdef MAP_ANONYMOUS
#define MAP_ANON MAP_ANONYMOUS
#else
#define MAP_ANON 0
#endif
#endif

#ifndef MAP_FAILED
#define MAP_FAILED ((void *) -1)
#endif

#if MAP_ANON == 0
#include <fcntl.h>
#endif


/* Memory is allocated in regions which are mapped using mmap(2).
   The current implementation lets the system select mapped
   addresses;  we're not using MAP_FIXED in general, except when
   trying to enlarge regions.

   Each mapped region starts with a mmap_region structure, the user
   area starts after that structure, aligned to MEM_ALIGN.

	+-----------------------+
	| struct mmap_info +	|
	| padding		|
	+-----------------------+
	| user data		|
	|			|
	|			|
	+-----------------------+  */

struct mmap_region
{
  /* User-specified size.  */
  size_t nbytes_specified;

  /* Number of bytes mapped */
  size_t nbytes_mapped;

  /* Pointer to the location holding the address of the memory
     allocated with the mmap'd block.  The variable actually points
     after this structure.  */
  void **var;

  /* Next and previous in list of all mmap'd regions.  */
  struct mmap_region *next, *prev;
};

/* Doubly-linked list of mmap'd regions.  */

static struct mmap_region *mmap_regions;

/* File descriptor for mmap.  If we don't have anonymous mapping,
   /dev/zero will be opened on it.  */

static int mmap_fd;

/* Page size on this system.  */

static int mmap_page_size;

/* 1 means mmap has been initialized.  */

static bool mmap_initialized_p;

/* Value is X rounded up to the next multiple of N.  */

#define ROUND(X, N)	(((X) + (N) - 1) / (N) * (N))

/* Size of mmap_region structure plus padding.  */

#define MMAP_REGION_STRUCT_SIZE	\
     ROUND (sizeof (struct mmap_region), MEM_ALIGN)

/* Given a pointer P to the start of the user-visible part of a mapped
   region, return a pointer to the start of the region.  */

#define MMAP_REGION(P) \
     ((struct mmap_region *) ((char *) (P) - MMAP_REGION_STRUCT_SIZE))

/* Given a pointer P to the start of a mapped region, return a pointer
   to the start of the user-visible part of the region.  */

#define MMAP_USER_AREA(P) \
     ((void *) ((char *) (P) + MMAP_REGION_STRUCT_SIZE))

#define MEM_ALIGN	sizeof (double)

/* Predicate returning true if part of the address range [START .. END]
   is currently mapped.  Used to prevent overwriting an existing
   memory mapping.

   Default is to conservatively assume the address range is occupied by
   something else.  This can be overridden by system configuration
   files if system-specific means to determine this exists.  */

#ifndef MMAP_ALLOCATED_P
#define MMAP_ALLOCATED_P(start, end) 1
#endif

/* Perform necessary initializations for the use of mmap.  */

static void
mmap_init (void)
{
#if MAP_ANON == 0
  /* The value of mmap_fd is initially 0 in temacs, and -1
     in a dumped Emacs.  */
  if (mmap_fd <= 0)
    {
      /* No anonymous mmap -- we need the file descriptor.  */
      mmap_fd = emacs_open_noquit ("/dev/zero", O_RDONLY, 0);
      if (mmap_fd == -1)
	fatal ("Cannot open /dev/zero: %s", emacs_strerror (errno));
    }
#endif /* MAP_ANON == 0 */

  if (mmap_initialized_p)
    return;
  mmap_initialized_p = 1;

#if MAP_ANON != 0
  mmap_fd = -1;
#endif

  mmap_page_size = getpagesize ();
}

/* Unmap a region.  P is a pointer to the start of the user-araa of
   the region.  */

static void
mmap_free_1 (struct mmap_region *r)
{
  if (r->next)
    r->next->prev = r->prev;
  if (r->prev)
    r->prev->next = r->next;
  else
    mmap_regions = r->next;

  if (munmap (r, r->nbytes_mapped) == -1)
    fprintf (stderr, "munmap: %s\n", emacs_strerror (errno));
}


/* Enlarge region R by NPAGES pages.  NPAGES < 0 means shrink R.
   Value is true if successful.  */

static bool
mmap_enlarge (struct mmap_region *r, int npages)
{
  char *region_end = (char *) r + r->nbytes_mapped;
  size_t nbytes;
  bool success = 0;

  if (npages < 0)
    {
      /* Unmap pages at the end of the region.  */
      nbytes = - npages * mmap_page_size;
      if (munmap (region_end - nbytes, nbytes) == -1)
	fprintf (stderr, "munmap: %s\n", emacs_strerror (errno));
      else
	{
	  r->nbytes_mapped -= nbytes;
	  success = 1;
	}
    }
  else if (npages > 0)
    {
      nbytes = npages * mmap_page_size;

      /* Try to map additional pages at the end of the region.  We
	 cannot do this if the address range is already occupied by
	 something else because mmap deletes any previous mapping.
	 I'm not sure this is worth doing, let's see.  */
      if (!MMAP_ALLOCATED_P (region_end, region_end + nbytes))
	{
	  void *p;

	  p = mmap (region_end, nbytes, PROT_READ | PROT_WRITE,
		    MAP_ANON | MAP_PRIVATE | MAP_FIXED, mmap_fd, 0);
	  if (p == MAP_FAILED)
	    ; /* fprintf (stderr, "mmap: %s\n", emacs_strerror (errno)); */
	  else if (p != region_end)
	    {
	      /* Kernels are free to choose a different address.  In
		 that case, unmap what we've mapped above; we have
		 no use for it.  */
	      if (munmap (p, nbytes) == -1)
		fprintf (stderr, "munmap: %s\n", emacs_strerror (errno));
	    }
	  else
	    {
	      r->nbytes_mapped += nbytes;
	      success = 1;
	    }
	}
    }

  return success;
}


/* Allocate a block of storage large enough to hold NBYTES bytes of
   data.  A pointer to the data is returned in *VAR.  VAR is thus the
   address of some variable which will use the data area.

   The allocation of 0 bytes is valid.

   If we can't allocate the necessary memory, set *VAR to null, and
   return null.  */

static void *
mmap_alloc (void **var, size_t nbytes)
{
  void *p;
  size_t map;

  mmap_init ();

  map = ROUND (nbytes + MMAP_REGION_STRUCT_SIZE, mmap_page_size);
  p = mmap (NULL, map, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE,
	    mmap_fd, 0);

  if (p == MAP_FAILED)
    {
      if (errno != ENOMEM)
	fprintf (stderr, "mmap: %s\n", emacs_strerror (errno));
      p = NULL;
    }
  else
    {
      struct mmap_region *r = p;

      r->nbytes_specified = nbytes;
      r->nbytes_mapped = map;
      r->var = var;
      r->prev = NULL;
      r->next = mmap_regions;
      if (r->next)
	r->next->prev = r;
      mmap_regions = r;

      p = MMAP_USER_AREA (p);
    }

  return *var = p;
}


/* Free a block of relocatable storage whose data is pointed to by
   PTR.  Store 0 in *PTR to show there's no block allocated.  */

static void
mmap_free (void **var)
{
  mmap_init ();

  if (*var)
    {
      mmap_free_1 (MMAP_REGION (*var));
      *var = NULL;
    }
}


/* Given a pointer at address VAR to data allocated with mmap_alloc,
   resize it to size NBYTES.  Change *VAR to reflect the new block,
   and return this value.  If more memory cannot be allocated, then
   leave *VAR unchanged, and return null.  */

static void *
mmap_realloc (void **var, size_t nbytes)
{
  void *result;

  mmap_init ();

  if (*var == NULL)
    result = mmap_alloc (var, nbytes);
  else if (nbytes == 0)
    {
      mmap_free (var);
      result = mmap_alloc (var, nbytes);
    }
  else
    {
      struct mmap_region *r = MMAP_REGION (*var);
      size_t room = r->nbytes_mapped - MMAP_REGION_STRUCT_SIZE;

      if (room < nbytes)
	{
	  /* Must enlarge.  */
	  void *old_ptr = *var;

	  /* Try to map additional pages at the end of the region.
	     If that fails, allocate a new region,  copy data
	     from the old region, then free it.  */
	  if (mmap_enlarge (r, (ROUND (nbytes - room, mmap_page_size)
				/ mmap_page_size)))
	    {
	      r->nbytes_specified = nbytes;
	      *var = result = old_ptr;
	    }
	  else if (mmap_alloc (var, nbytes))
	    {
	      memcpy (*var, old_ptr, r->nbytes_specified);
	      mmap_free_1 (MMAP_REGION (old_ptr));
	      result = *var;
	      r = MMAP_REGION (result);
	      r->nbytes_specified = nbytes;
	    }
	  else
	    {
	      *var = old_ptr;
	      result = NULL;
	    }
	}
      else if (room - nbytes >= mmap_page_size)
	{
	  /* Shrinking by at least a page.  Let's give some
	     memory back to the system.

	     The extra parens are to make the division happens first,
	     on positive values, so we know it will round towards
	     zero.  */
	  mmap_enlarge (r, - ((room - nbytes) / mmap_page_size));
	  result = *var;
	  r->nbytes_specified = nbytes;
	}
      else
	{
	  /* Leave it alone.  */
	  result = *var;
	  r->nbytes_specified = nbytes;
	}
    }

  return result;
}


#endif /* USE_MMAP_FOR_BUFFERS */



/***********************************************************************
			    Buffer-text Allocation
 ***********************************************************************/

/* Allocate NBYTES bytes for buffer B's text buffer.  */

static void
alloc_buffer_text (struct buffer *b, ptrdiff_t nbytes)
{
  void *p;

  block_input ();
#if defined USE_MMAP_FOR_BUFFERS
  p = mmap_alloc ((void **) &b->text->beg, nbytes);
#elif defined REL_ALLOC
  p = r_alloc ((void **) &b->text->beg, nbytes);
#else
  p = xmalloc (nbytes);
#endif

  if (p == NULL)
    {
      unblock_input ();
      memory_full (nbytes);
    }

  b->text->beg = p;
  unblock_input ();
}

/* Enlarge buffer B's text buffer by DELTA bytes.  DELTA < 0 means
   shrink it.  */

void
enlarge_buffer_text (struct buffer *b, ptrdiff_t delta)
{
  block_input ();
  void *p;
  unsigned char *old_beg = b->text->beg;
  ptrdiff_t old_nbytes =
    (BUF_WIN_END_BYTE (b) - BUF_WIN_START_BYTE (b))
    + BUF_GAP_SIZE (b) + 1;
  ptrdiff_t new_nbytes = old_nbytes + delta;

  if (pdumper_object_p (old_beg))
    b->text->beg = NULL;
  else
    old_beg = NULL;

#if defined USE_MMAP_FOR_BUFFERS
  p = mmap_realloc ((void **) &b->text->beg, new_nbytes);
#elif defined REL_ALLOC
  p = r_re_alloc ((void **) &b->text->beg, new_nbytes);
#else
  p = xrealloc (b->text->beg, new_nbytes);
#endif
  __lsan_ignore_object (p);

  if (p == NULL)
    {
      if (old_beg)
        b->text->beg = old_beg;
      unblock_input ();
      memory_full (new_nbytes);
    }

  if (old_beg)
    memcpy (p, old_beg, min (old_nbytes, new_nbytes));

  BUF_BEG_ADDR (b) = p;
  unblock_input ();
}


/* Free buffer B's text buffer.  */

static void
free_buffer_text (struct buffer *b)
{
  block_input ();

  if (!pdumper_object_p (b->text->beg))
    {
#if defined USE_MMAP_FOR_BUFFERS
      mmap_free ((void **) &b->text->beg);
#elif defined REL_ALLOC
      r_alloc_free ((void **) &b->text->beg);
#else
      xfree (b->text->beg);
#endif
    }

  BUF_BEG_ADDR (b) = NULL;
  unblock_input ();
}



/***********************************************************************
			    Initialization
 ***********************************************************************/
void
init_buffer_once (void)
{
  /* TODO: clean up the buffer-local machinery.  Right now,
     we have:

     buffer_defaults: default values of buffer-locals
     buffer_local_flags: metadata
     buffer_permanent_local_flags: metadata
     buffer_local_symbols: metadata

     There must be a simpler way to store the metadata.
  */

  int idx;

  /* Items flagged permanent get an explicit permanent-local property
     added in bindings.el, for clarity.  */
  PDUMPER_REMEMBER_SCALAR (buffer_permanent_local_flags);
  memset (buffer_permanent_local_flags, 0, sizeof buffer_permanent_local_flags);

  /* 0 means not a lisp var, -1 means always local, else mask.  */
  memset (&buffer_local_flags, 0, sizeof buffer_local_flags);
  bset_filename (&buffer_local_flags, make_fixnum (-1));
  bset_directory (&buffer_local_flags, make_fixnum (-1));
  bset_backed_up (&buffer_local_flags, make_fixnum (-1));
  bset_save_length (&buffer_local_flags, make_fixnum (-1));
  bset_auto_save_file_name (&buffer_local_flags, make_fixnum (-1));
  bset_read_only (&buffer_local_flags, make_fixnum (-1));
  bset_major_mode (&buffer_local_flags, make_fixnum (-1));
  bset_local_minor_modes (&buffer_local_flags, make_fixnum (-1));
  bset_mode_name (&buffer_local_flags, make_fixnum (-1));
  bset_undo_list (&buffer_local_flags, make_fixnum (-1));
  bset_mark_active (&buffer_local_flags, make_fixnum (-1));
  bset_point_before_scroll (&buffer_local_flags, make_fixnum (-1));
  bset_file_truename (&buffer_local_flags, make_fixnum (-1));
  bset_invisibility_spec (&buffer_local_flags, make_fixnum (-1));
  bset_file_format (&buffer_local_flags, make_fixnum (-1));
  bset_auto_save_file_format (&buffer_local_flags, make_fixnum (-1));
  bset_display_count (&buffer_local_flags, make_fixnum (-1));
  bset_display_time (&buffer_local_flags, make_fixnum (-1));
  bset_enable_multibyte_characters (&buffer_local_flags, make_fixnum (-1));

  /* These used to be stuck at 0 by default, but now that the all-zero value
     means Qnil, we have to initialize them explicitly.  */
  bset_name (&buffer_local_flags, make_fixnum (0));
  bset_last_name (&buffer_local_flags, make_fixnum (0));
  bset_mark (&buffer_local_flags, make_fixnum (0));
  bset_local_var_alist (&buffer_local_flags, make_fixnum (0));
  bset_keymap (&buffer_local_flags, make_fixnum (0));
  bset_downcase_table (&buffer_local_flags, make_fixnum (0));
  bset_upcase_table (&buffer_local_flags, make_fixnum (0));
  bset_case_canon_table (&buffer_local_flags, make_fixnum (0));
  bset_case_eqv_table (&buffer_local_flags, make_fixnum (0));
  bset_width_table (&buffer_local_flags, make_fixnum (0));
  bset_pt_marker (&buffer_local_flags, make_fixnum (0));
  bset_begv_marker (&buffer_local_flags, make_fixnum (0));
  bset_zv_marker (&buffer_local_flags, make_fixnum (0));
  bset_last_selected_window (&buffer_local_flags, make_fixnum (0));

  idx = 1;
  XSETFASTINT (BVAR (&buffer_local_flags, mode_line_format), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, abbrev_mode), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, overwrite_mode), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, auto_fill_function), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, selective_display), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, selective_display_ellipses), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, tab_width), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, truncate_lines), idx);
  /* Make this one a permanent local.  */
  buffer_permanent_local_flags[idx++] = 1;
  XSETFASTINT (BVAR (&buffer_local_flags, word_wrap), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, ctl_arrow), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, fill_column), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, left_margin), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, abbrev_table), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, display_table), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, syntax_table), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, cache_long_scans), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, category_table), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, bidi_display_reordering), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, bidi_paragraph_direction), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, bidi_paragraph_separate_re), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, bidi_paragraph_start_re), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, buffer_file_coding_system), idx);
  /* Make this one a permanent local.  */
  buffer_permanent_local_flags[idx++] = 1;
  XSETFASTINT (BVAR (&buffer_local_flags, left_margin_cols), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, right_margin_cols), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, left_fringe_width), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, right_fringe_width), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, fringes_outside_margins), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, scroll_bar_width), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, scroll_bar_height), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, vertical_scroll_bar_type), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, horizontal_scroll_bar_type), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, indicate_empty_lines), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, indicate_buffer_boundaries), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, fringe_indicator_alist), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, fringe_cursor_alist), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, scroll_up_aggressively), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, scroll_down_aggressively), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, header_line_format), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, tab_line_format), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, cursor_type), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, extra_line_spacing), idx); ++idx;
#ifdef HAVE_TREE_SITTER
  XSETFASTINT (BVAR (&buffer_local_flags, ts_parser_list), idx); ++idx;
#endif
  XSETFASTINT (BVAR (&buffer_local_flags, text_conversion_style), idx); ++idx;
  XSETFASTINT (BVAR (&buffer_local_flags, cursor_in_non_selected_windows), idx); ++idx;

  /* buffer_local_flags contains no pointers, so it's safe to treat it
     as a blob for pdumper.  */
  PDUMPER_REMEMBER_SCALAR (buffer_local_flags);

  /* Need more room? */
  if (idx >= MAX_PER_BUFFER_VARS)
    emacs_abort ();
  last_per_buffer_idx = idx;
  PDUMPER_REMEMBER_SCALAR (last_per_buffer_idx);

  /* Make sure all markable slots in buffer_defaults
     are initialized reasonably, so mark_buffer won't choke.  */
  reset_buffer (&buffer_defaults);
  init_buffer_rope_fields (&buffer_defaults);
  eassert (NILP (BVAR (&buffer_defaults, name)));
  reset_buffer_local_variables (&buffer_defaults, 1);
  eassert (NILP (BVAR (&buffer_local_symbols, name)));
  reset_buffer (&buffer_local_symbols);
  init_buffer_rope_fields (&buffer_local_symbols);
  reset_buffer_local_variables (&buffer_local_symbols, 1);
  /* Prevent GC from getting confused.  */
  buffer_defaults.text = &buffer_defaults.own_text;
  buffer_local_symbols.text = &buffer_local_symbols.own_text;
  /* No one will share the text with these buffers, but let's play it safe.  */
  buffer_defaults.indirections = 0;
  buffer_local_symbols.indirections = 0;
  /* Likewise no one will display them.  */
  buffer_defaults.window_count = 0;
  buffer_local_symbols.window_count = 0;
  set_buffer_intervals (&buffer_defaults, NULL);
  set_buffer_intervals (&buffer_local_symbols, NULL);
  /* This is not strictly necessary, but let's make them initialized.  */
  bset_name (&buffer_defaults, build_string (" *buffer-defaults*"));
  bset_name (&buffer_local_symbols, build_string (" *buffer-local-symbols*"));
  BUFFER_PVEC_INIT (&buffer_defaults);
  BUFFER_PVEC_INIT (&buffer_local_symbols);

  /* Set up the default values of various buffer slots.  */
  /* Must do these before making the first buffer! */

  /* real setup is done in bindings.el */
  bset_mode_line_format (&buffer_defaults, build_string ("%-"));
  bset_header_line_format (&buffer_defaults, Qnil);
  bset_tab_line_format (&buffer_defaults, Qnil);
  bset_abbrev_mode (&buffer_defaults, Qnil);
  bset_overwrite_mode (&buffer_defaults, Qnil);
  bset_auto_fill_function (&buffer_defaults, Qnil);
  bset_selective_display (&buffer_defaults, Qnil);
  bset_selective_display_ellipses (&buffer_defaults, Qt);
  bset_abbrev_table (&buffer_defaults, Qnil);
  bset_display_table (&buffer_defaults, Qnil);
  bset_undo_list (&buffer_defaults, Qnil);
  bset_mark_active (&buffer_defaults, Qnil);
  bset_file_format (&buffer_defaults, Qnil);
  bset_auto_save_file_format (&buffer_defaults, Qt);
  buffer_defaults.overlays = NULL;

  XSETFASTINT (BVAR (&buffer_defaults, tab_width), 8);
  bset_truncate_lines (&buffer_defaults, Qnil);
  bset_word_wrap (&buffer_defaults, Qnil);
  bset_ctl_arrow (&buffer_defaults, Qt);
  bset_bidi_display_reordering (&buffer_defaults, Qt);
  bset_bidi_paragraph_direction (&buffer_defaults, Qnil);
  bset_bidi_paragraph_start_re (&buffer_defaults, Qnil);
  bset_bidi_paragraph_separate_re (&buffer_defaults, Qnil);
  bset_cursor_type (&buffer_defaults, Qt);
  bset_extra_line_spacing (&buffer_defaults, Qnil);
#ifdef HAVE_TREE_SITTER
  bset_ts_parser_list (&buffer_defaults, Qnil);
#endif
  bset_text_conversion_style (&buffer_defaults, Qnil);
  bset_cursor_in_non_selected_windows (&buffer_defaults, Qt);

  bset_enable_multibyte_characters (&buffer_defaults, Qt);
  bset_buffer_file_coding_system (&buffer_defaults, Qnil);
  XSETFASTINT (BVAR (&buffer_defaults, fill_column), 70);
  XSETFASTINT (BVAR (&buffer_defaults, left_margin), 0);
  bset_cache_long_scans (&buffer_defaults, Qt);
  bset_file_truename (&buffer_defaults, Qnil);
  XSETFASTINT (BVAR (&buffer_defaults, display_count), 0);
  XSETFASTINT (BVAR (&buffer_defaults, left_margin_cols), 0);
  XSETFASTINT (BVAR (&buffer_defaults, right_margin_cols), 0);
  bset_left_fringe_width (&buffer_defaults, Qnil);
  bset_right_fringe_width (&buffer_defaults, Qnil);
  bset_fringes_outside_margins (&buffer_defaults, Qnil);
  bset_scroll_bar_width (&buffer_defaults, Qnil);
  bset_scroll_bar_height (&buffer_defaults, Qnil);
  bset_vertical_scroll_bar_type (&buffer_defaults, Qt);
  bset_horizontal_scroll_bar_type (&buffer_defaults, Qt);
  bset_indicate_empty_lines (&buffer_defaults, Qnil);
  bset_indicate_buffer_boundaries (&buffer_defaults, Qnil);
  bset_fringe_indicator_alist (&buffer_defaults, Qnil);
  bset_fringe_cursor_alist (&buffer_defaults, Qnil);
  bset_scroll_up_aggressively (&buffer_defaults, Qnil);
  bset_scroll_down_aggressively (&buffer_defaults, Qnil);
  bset_display_time (&buffer_defaults, Qnil);

  /* Assign the local-flags to the slots that have default values.
     The local flag is a bit that is used in the buffer
     to say that it has its own local value for the slot.
     The local flag bits are in the local_var_flags slot of the buffer.  */

  /* Nothing can work if this isn't true.  */
  { static_assert (sizeof (EMACS_INT) == word_size); }

  Vbuffer_alist = Qnil;
  current_buffer = 0;
  pdumper_remember_lv_ptr_raw (&current_buffer, Lisp_Vectorlike);

  QSFundamental = build_string ("Fundamental");

  DEFSYM (Qfundamental_mode, "fundamental-mode");
  bset_major_mode (&buffer_defaults, Qfundamental_mode);

  DEFSYM (Qmode_class, "mode-class");
  DEFSYM (Qprotected_field, "protected-field");

  DEFSYM (Qpermanent_local, "permanent-local");
  DEFSYM (Qkill_buffer_hook, "kill-buffer-hook");
  Fput (Qkill_buffer_hook, Qpermanent_local, Qt);

  /* Super-magic invisible buffer.  */
  Vprin1_to_string_buffer =
    Fget_buffer_create (build_string (" prin1"), Qt);
  Vbuffer_alist = Qnil;

  Fset_buffer (Fget_buffer_create (build_string ("*scratch*"), Qnil));

  inhibit_modification_hooks = 0;
}

void
init_buffer (void)
{
  Lisp_Object temp;

  /* Section 244: parse the process cap mask here, in the
     main thread at runtime, so its staticpro registration
     belongs to the main VM.  (Lazy init on first gated
     call would run in whatever VM happens to call first;
     an isolated thread there left the mask unrooted for
     the main VM.)  The lazy fallback in
     crdt_check_capability remains as a backstop.  */
  crdt_process_cap_mask_tried = true;
  crdt_init_process_cap_mask ();

  AUTO_STRING (scratch, "*scratch*");
  Fset_buffer (Fget_buffer_create (scratch, Qnil));
  if (NILP (BVAR (&buffer_defaults, enable_multibyte_characters)))
    Fset_buffer_multibyte (Qnil);

  char const *pwd = emacs_wd;

  if (!pwd)
    {
      fprintf (stderr, "Error getting directory: %s\n",
               emacs_strerror (errno));
      bset_directory (current_buffer, Qnil);
    }
  else
    {
      /* Maybe this should really use some standard subroutine
         whose definition is filename syntax dependent.  */
      ptrdiff_t len = strlen (pwd);
      bool add_slash = ! IS_DIRECTORY_SEP (pwd[len - 1]);

      /* At this moment, we still don't know how to decode the directory
         name.  So, we keep the bytes in unibyte form so that file I/O
         routines correctly get the original bytes.  */
      Lisp_Object dirname = make_unibyte_string (pwd, len + add_slash);
      if (add_slash)
	SSET (dirname, len, DIRECTORY_SEP);
      bset_directory (current_buffer, dirname);

      /* Add /: to the front of the name
         if it would otherwise be treated as magic.  */
      temp = Ffind_file_name_handler (BVAR (current_buffer, directory), Qt);
      if (! NILP (temp)
          /* If the default dir is just /, TEMP is non-nil
             because of the ange-ftp completion handler.
             However, it is not necessary to turn / into /:/.
             So avoid doing that.  */
          && strcmp ("/", SSDATA (BVAR (current_buffer, directory))))
        {
          AUTO_STRING (slash_colon, "/:");
          bset_directory (current_buffer,
                          concat2 (slash_colon,
                                   BVAR (current_buffer, directory)));
        }
    }

  temp = get_minibuffer (0);
  bset_directory (XBUFFER (temp), BVAR (current_buffer, directory));
}

/* Similar to defvar_lisp but define a variable whose value is the
   Lisp_Object stored in the current buffer.  LNAME is the Lisp-level
   variable name.  VNAME is the name of the buffer slot.  PREDICATE
   is nil for a general Lisp variable.  If PREDICATE is non-nil, then
   only Lisp values that satisfies the PREDICATE are allowed (except
   that nil is allowed too).  DOC is a dummy where you write the doc
   string as a comment.  */

#define DEFVAR_PER_BUFFER(lname, vname, predicate_, doc)	\
  do {								\
    static const struct Lisp_Fwd bo_fwd = {			\
      .type = Lisp_Fwd_Buffer_Obj,				\
      .u.buf = {						\
	.offset = offsetof (struct buffer, vname##_),		\
	.predicate = FWDPRED_##predicate_			\
      }								\
    };								\
    static_assert (offsetof (struct buffer, vname##_)		\
		   < (1 << 8 * sizeof bo_fwd.u.buf.offset));	\
    defvar_per_buffer (&bo_fwd, lname);				\
  } while (0)

static void
defvar_per_buffer (const struct Lisp_Fwd *fwd, const char *namestring)
{
  eassert (fwd->type == Lisp_Fwd_Buffer_Obj);
  struct Lisp_Symbol *sym = XSYMBOL (intern (namestring));

  sym->u.s.declared_special = true;
  sym->u.s.redirect = SYMBOL_FORWARDED;
  SET_SYMBOL_FWD (sym, fwd);
  XSETSYMBOL (PER_BUFFER_SYMBOL (XBUFFER_OFFSET (fwd)), sym);

  if (PER_BUFFER_IDX (XBUFFER_OFFSET (fwd)) == 0)
    /* Did a DEFVAR_PER_BUFFER without initializing the corresponding
       slot of buffer_local_flags.  */
    emacs_abort ();
}

#ifdef ITREE_DEBUG
static Lisp_Object
make_lispy_itree_node (const struct itree_node *node)
{
  return list (intern (":begin"),
	       make_fixnum (node->begin),
	       intern (":end"),
	       make_fixnum (node->end),
	       intern (":limit"),
	       make_fixnum (node->limit),
	       intern (":offset"),
	       make_fixnum (node->offset),
	       intern (":rear-advance"),
	       node->rear_advance ? Qt : Qnil,
	       intern (":front-advance"),
	       node->front_advance ? Qt : Qnil);
}

static Lisp_Object
overlay_tree (const struct itree_tree *tree,
              const struct itree_node *node)
{
  if (node == ITREE_NULL)
    return Qnil;
  return list3 (make_lispy_itree_node (node),
                overlay_tree (tree, node->left),
                overlay_tree (tree, node->right));
}

DEFUN ("overlay-tree", Foverlay_tree, Soverlay_tree, 0, 1, 0,
       doc: /* Get the overlay tree for BUFFER.  */)
     (Lisp_Object buffer)
{
  struct buffer *b = decode_buffer (buffer);
  if (! b->overlays)
    return Qnil;
  return overlay_tree (b->overlays, b->overlays->root);
}
#endif



/* Initialize the buffer routines.  */
void
syms_of_buffer (void)
{
  staticpro (&last_overlay_modification_hooks);
  last_overlay_modification_hooks = make_nil_vector (10);

  staticpro (&QSFundamental);
  staticpro (&Vbuffer_alist);

  DEFSYM (Qchoice, "choice");
  DEFSYM (Qleft, "left");
  DEFSYM (Qright, "right");
  DEFSYM (Qrange, "range");

  DEFSYM (Qpermanent_local_hook, "permanent-local-hook");
  DEFSYM (Qoverlayp, "overlayp");
  DEFSYM (Qevaporate, "evaporate");
  DEFSYM (Qmodification_hooks, "modification-hooks");
  DEFSYM (Qinsert_in_front_hooks, "insert-in-front-hooks");
  DEFSYM (Qinsert_behind_hooks, "insert-behind-hooks");
  DEFSYM (Qget_file_buffer, "get-file-buffer");
  DEFSYM (Qpriority, "priority");
  DEFSYM (Qbefore_string, "before-string");
  DEFSYM (Qafter_string, "after-string");
  DEFSYM (Qfirst_change_hook, "first-change-hook");
  DEFSYM (Qbefore_change_functions, "before-change-functions");
  DEFSYM (Qafter_change_functions, "after-change-functions");
  DEFSYM (Qkill_buffer_query_functions, "kill-buffer-query-functions");
  DEFSYM (Qget_scratch_buffer_create, "get-scratch-buffer-create");

  DEFSYM (Qvertical_scroll_bar, "vertical-scroll-bar");
  Fput (Qvertical_scroll_bar, Qchoice, list4 (Qnil, Qt, Qleft, Qright));
  DEFSYM (Qhorizontal_scroll_bar, "horizontal-scroll-bar");

  DEFSYM (Qfraction, "fraction");
  Fput (Qfraction, Qrange, Fcons (make_float (0.0), make_float (1.0)));

  DEFSYM (Qoverwrite_mode, "overwrite-mode");
  Fput (Qoverwrite_mode, Qchoice,
	list3 (Qnil, intern ("overwrite-mode-textual"),
	       Qoverwrite_mode_binary));

  Fput (Qprotected_field, Qerror_conditions,
	list (Qprotected_field, Qerror));
  Fput (Qprotected_field, Qerror_message,
	build_string ("Attempt to modify a protected field"));

  DEFSYM (Qclone_indirect_buffer_hook, "clone-indirect-buffer-hook");

  DEFVAR_PER_BUFFER ("tab-line-format",
		     tab_line_format,
		     Qnil,
		     doc: /* Analogous to `mode-line-format', but controls the tab line.
The tab line appears, optionally, at the top of a window;
the mode line appears at the bottom.  */);

  DEFVAR_PER_BUFFER ("header-line-format",
		     header_line_format,
		     Qnil,
		     doc: /* Analogous to `mode-line-format', but controls the header line.
The header line appears, optionally, at the top of a window; the mode
line appears at the bottom.

Also see `header-line-indent-mode' if `display-line-numbers-mode' is
turned on and header-line text should be aligned with buffer text.  */);

  DEFVAR_PER_BUFFER ("mode-line-format", mode_line_format,
		     Qnil,
		     doc: /* Template for displaying mode line for a window's buffer.

The value may be nil, a string, a symbol or a list.

A value of nil means don't display a mode line.

For any symbol other than t or nil, the symbol's value is processed as
 a mode line construct.  As a special exception, if that value is a
 string, the string is processed verbatim, without handling any
 %-constructs (see below).  Also, unless the symbol has a non-nil
 `risky-local-variable' property, all properties in any strings, as
 well as all :eval and :propertize forms in the value, are ignored.

When the value is processed, the window's buffer is temporarily the
current buffer.

A list whose car is a string or list is processed by processing each
 of the list elements recursively, as separate mode line constructs,
 and concatenating the results.

A list of the form `(:eval FORM)' is processed by evaluating FORM and
 using the result as a mode line construct.  Be careful--FORM should
 not load any files, because that can cause an infinite recursion.

A list of the form `(:propertize ELT PROPS...)' is processed by
 processing ELT as the mode line construct, and adding the text
 properties PROPS to the result.

A list whose car is a symbol is processed by examining the symbol's
 value, and, if that value is non-nil, processing the cadr of the list
 recursively; and if that value is nil, processing the caddr of the
 list recursively.

A list whose car is an integer is processed by processing the cadr of
 the list, and padding (if the number is positive) or truncating (if
 negative) to the width specified by that number.

A string is printed verbatim in the mode line except for %-constructs:
  %b -- print buffer name.
  %c -- print the current column number (this makes editing slower).
        Columns are numbered starting from the left margin, and the
        leftmost column is displayed as zero.
        To make the column number update correctly in all cases,
        `column-number-mode' must be non-nil.
  %C -- Like %c, but the leftmost column is displayed as one.
  %e -- print error message about full memory.
  %f -- print visited file name.
  %F -- print frame name.
  %i -- print the size of the buffer.
  %I -- like %i, but use k, M, G, etc., to abbreviate.
  %l -- print the current line number.
  %n -- print Narrow if appropriate.
  %o -- print percent of window travel through buffer, or Top, Bot or All.
  %p -- print percent of buffer above top of window, or Top, Bot or All.
  %P -- print percent of buffer above bottom of window, perhaps plus Top,
        or print Bottom or All.
  %q -- print percent of buffer above both the top and the bottom of the
        window, separated by `-', or `All'.
  %s -- print process status.
  %z -- print mnemonics of keyboard, terminal, and buffer coding systems.
  %Z -- like %z, but including the end-of-line format.
  %& -- print * if the buffer is modified, otherwise hyphen.
  %+ -- print *, % or hyphen (modified, read-only, neither).
  %* -- print %, * or hyphen (read-only, modified, neither).
        For a modified read-only buffer, %+ prints * and %* prints %.
  %@ -- print @ if default-directory is on a remote machine, else hyphen.
  %[ -- print one [ for each recursive editing level.
  %] -- print one ] for each recursive editing level.
  %- -- print enough dashes to fill the mode line.
  %% -- print %.
Decimal digits after the % specify field width to which to pad.  */);

  DEFVAR_PER_BUFFER ("major-mode", major_mode,
		     Qsymbolp,
		     doc: /* Symbol for current buffer's major mode.
The default value (normally `fundamental-mode') affects new buffers.
A value of nil means to use the current buffer's major mode, provided
it is not marked as "special".  */);

  DEFVAR_PER_BUFFER ("local-minor-modes",
		     local_minor_modes,
		     Qnil,
		     doc: /* Minor modes currently active in the current buffer.
This is a list of symbols, or nil if there are no minor modes active.  */);

  DEFVAR_PER_BUFFER ("mode-name", mode_name,
                     Qnil,
		     doc: /* Pretty name of current buffer's major mode.
Usually a string, but can use any of the constructs for `mode-line-format',
which see.
Format with `format-mode-line' to produce a string value.  */);

  DEFVAR_PER_BUFFER ("local-abbrev-table", abbrev_table, Qnil,
		     doc: /* Local (mode-specific) abbrev table of current buffer.  */);

  DEFVAR_PER_BUFFER ("abbrev-mode", abbrev_mode, Qnil,
		     doc: /* Non-nil if Abbrev mode is enabled.
Use the command `abbrev-mode' to change the value of this variable in
the current buffer.  Customize this variable to non-nil to enable Abbrev
mode by default in all buffers.  */);

  DEFVAR_PER_BUFFER ("fill-column", fill_column,
		     Qintegerp,
		     doc: /* Column beyond which automatic line-wrapping should happen.
It is used by filling commands, such as `fill-region' and `fill-paragraph',
and by `auto-fill-mode', which see.
See also `current-fill-column'.
Interactively, you can set the buffer local value using \\[set-fill-column].  */);

  DEFVAR_PER_BUFFER ("left-margin", left_margin,
		     Qintegerp,
		     doc: /* Column for the default `indent-line-function' to indent to.
Linefeed indents to this column in Fundamental mode.  */);

  DEFVAR_PER_BUFFER ("tab-width", tab_width,
		     Qintegerp,
		     doc: /* Distance between tab stops (for display of tab characters), in columns.
This controls the width of a TAB character on display.
The value should be a positive integer.
Note that this variable doesn't necessarily affect the size of the
indentation step.  However, if the major mode's indentation facility
inserts one or more TAB characters, this variable will affect the
indentation step as well, even if `indent-tabs-mode' is non-nil.  */);

  DEFVAR_PER_BUFFER ("ctl-arrow", ctl_arrow, Qnil,
		     doc: /* Non-nil means display control chars with uparrow `^'.
A value of nil means use backslash `\\' and octal digits.
This variable does not apply to characters whose display is specified in
the current display table (if there is one; see `standard-display-table').  */);

  DEFVAR_PER_BUFFER ("enable-multibyte-characters",
		     enable_multibyte_characters,
		     Qnil,
		     doc: /* Non-nil means the buffer contents are regarded as multi-byte characters.
Otherwise they are regarded as unibyte.  This affects the display,
file I/O and the behavior of various editing commands.

This variable is buffer-local but you cannot set it directly;
use the function `set-buffer-multibyte' to change a buffer's representation.
To prevent any attempts to set it or make it buffer-local, Emacs will
signal an error in those cases.
See also Info node `(elisp)Text Representations'.  */);
  make_symbol_constant (intern_c_string ("enable-multibyte-characters"));

  DEFVAR_PER_BUFFER ("buffer-file-coding-system",
		     buffer_file_coding_system, Qnil,
		     doc: /* Coding system to be used for encoding the buffer contents on saving.
This variable applies to saving the buffer, and also to `write-region'
and other functions that use `write-region'.
It does not apply to sending output to subprocesses, however.

If this is nil, the buffer is saved without any code conversion
unless some coding system is specified in `file-coding-system-alist'
for the buffer file.

If the text to be saved cannot be encoded as specified by this variable,
an alternative encoding is selected by `select-safe-coding-system', which see.

The variable `coding-system-for-write', if non-nil, overrides this variable.

This variable is never applied to a way of decoding a file while reading it.  */);

  DEFVAR_PER_BUFFER ("bidi-display-reordering",
		     bidi_display_reordering, Qnil,
		     doc: /* Non-nil means reorder bidirectional text for display in the visual order.
Setting this to nil is intended for use in debugging the display code.
Don't set to nil in normal sessions, as that is not supported.
See also `bidi-paragraph-direction'; setting that non-nil might
speed up redisplay.  */);

  DEFVAR_PER_BUFFER ("bidi-paragraph-start-re",
		     bidi_paragraph_start_re, Qnil,
		     doc: /* If non-nil, a regexp matching a line that starts OR separates paragraphs.

The value of nil means to use empty lines as lines that start and
separate paragraphs.

When Emacs displays bidirectional text, it by default computes
the base paragraph direction separately for each paragraph.
Setting this variable changes the places where paragraph base
direction is recomputed.

The regexp is always matched after a newline, so it is best to
anchor it by beginning it with a "^".

If you change the value of this variable, be sure to change
the value of `bidi-paragraph-separate-re' accordingly.  For
example, to have a single newline behave as a paragraph separator,
set both these variables to "^".

See also `bidi-paragraph-direction'.  */);

  DEFVAR_PER_BUFFER ("bidi-paragraph-separate-re",
		     bidi_paragraph_separate_re, Qnil,
		     doc: /* If non-nil, a regexp matching a line that separates paragraphs.

The value of nil means to use empty lines as paragraph separators.

When Emacs displays bidirectional text, it by default computes
the base paragraph direction separately for each paragraph.
Setting this variable changes the places where paragraph base
direction is recomputed.

The regexp is always matched after a newline, so it is best to
anchor it by beginning it with a "^".

If you change the value of this variable, be sure to change
the value of `bidi-paragraph-start-re' accordingly.  For
example, to have a single newline behave as a paragraph separator,
set both these variables to "^".

See also `bidi-paragraph-direction'.  */);

  DEFVAR_PER_BUFFER ("bidi-paragraph-direction",
		     bidi_paragraph_direction, Qnil,
		     doc: /* If non-nil, forces directionality of text paragraphs in the buffer.

If this is nil (the default), the direction of each paragraph is
determined by the first strong directional character of its text.
The values of `right-to-left' and `left-to-right' override that.
Any other value is treated as nil.

This variable has no effect unless the buffer's value of
`bidi-display-reordering' is non-nil.  */);

 DEFVAR_PER_BUFFER ("truncate-lines", truncate_lines, Qnil,
		     doc: /* Non-nil means do not display continuation lines.
Instead, give each line of text just one screen line.

Note that this is overridden by the variable
`truncate-partial-width-windows' if that variable is non-nil
and this buffer is not full-frame width.

Minibuffers set this variable to nil.

Don't set this to a non-nil value when `visual-line-mode' is
turned on, as it could produce confusing results.   */);

  DEFVAR_PER_BUFFER ("word-wrap", word_wrap, Qnil,
		     doc: /* Non-nil means to use word-wrapping for continuation lines.
When word-wrapping is on, continuation lines are wrapped at the space
or tab character nearest to the right window edge.
If nil, continuation lines are wrapped at the right screen edge.

This variable has no effect if long lines are truncated (see
`truncate-lines' and `truncate-partial-width-windows').  If you use
word-wrapping, you might want to reduce the value of
`truncate-partial-width-windows', since wrapping can make text readable
in narrower windows.

Instead of setting this variable directly, most users should use
Visual Line mode.  Visual Line mode, when enabled, sets `word-wrap'
to t, and additionally redefines simple editing commands to act on
visual lines rather than logical lines.  See the documentation of
`visual-line-mode'.  */);

  DEFVAR_PER_BUFFER ("default-directory", directory,
		     Qstringp,
		     doc: /* Name of default directory of current buffer.
It should be an absolute directory name; on GNU and Unix systems,
these names start with "/" or "~" and end with "/".
To interactively change the default directory, use the command `cd'. */);

  DEFVAR_PER_BUFFER ("auto-fill-function", auto_fill_function,
		     Qnil,
		     doc: /* Function called (if non-nil) to perform auto-fill.
It is called after self-inserting any character specified in
the `auto-fill-chars' table.
NOTE: This variable is not a hook;
its value may not be a list of functions.  */);

  DEFVAR_PER_BUFFER ("buffer-file-name", filename,
		     Qstringp,
		     doc: /* Name of file visited in current buffer, or nil if not visiting a file.
This should be an absolute file name.  */);

  DEFVAR_PER_BUFFER ("buffer-file-truename", file_truename,
		     Qstringp,
		     doc: /* Abbreviated truename of file visited in current buffer, or nil if none.
The truename of a file is calculated by `file-truename'
and then abbreviated with `abbreviate-file-name'.  */);

  DEFVAR_PER_BUFFER ("buffer-auto-save-file-name",
		     auto_save_file_name,
		     Qstringp,
		     doc: /* Name of file for auto-saving current buffer.
If it is nil, that means don't auto-save this buffer.  */);

  DEFVAR_PER_BUFFER ("buffer-read-only", read_only, Qnil,
		     doc: /* Non-nil if this buffer is read-only.  */);

  DEFVAR_PER_BUFFER ("buffer-backed-up", backed_up, Qnil,
		     doc: /* Non-nil if this buffer's file has been backed up.
Backing up is done before the first time the file is saved.  */);

  DEFVAR_PER_BUFFER ("buffer-saved-size", save_length,
		     Qintegerp,
		     doc: /* Length of current buffer when last read in, saved or auto-saved.
0 initially.
-1 means auto-saving turned off until next real save.

If you set this to -2, that means don't turn off auto-saving in this buffer
if its text size shrinks.   If you use `buffer-swap-text' on a buffer,
you probably should set this to -2 in that buffer.  */);

  DEFVAR_PER_BUFFER ("selective-display", selective_display,
		     Qnil,
		     doc: /* Non-nil enables selective display.

An integer N as value means display only lines
that start with less than N columns of space.

A value of t means that the character ^M makes itself and
all the rest of the line invisible; also, when saving the buffer
in a file, save the ^M as a newline.  This usage is obsolete; use
overlays or text properties instead.  */);

  DEFVAR_PER_BUFFER ("selective-display-ellipses",
		     selective_display_ellipses,
		     Qnil,
		     doc: /* Non-nil means display ... on previous line when a line is invisible.  */);

  DEFVAR_PER_BUFFER ("overwrite-mode", overwrite_mode,
		     Qoverwrite_mode,
		     doc: /* Non-nil if self-insertion should replace existing text.
The value should be one of `overwrite-mode-textual',
`overwrite-mode-binary', or nil.
If it is `overwrite-mode-textual', self-insertion still
inserts at the end of a line, and inserts when point is before a tab,
until the tab is filled in.
If `overwrite-mode-binary', self-insertion replaces newlines and tabs too.  */);

  DEFVAR_PER_BUFFER ("buffer-display-table", display_table,
		     Qnil,
		     doc: /* Display table that controls display of the contents of current buffer.

If this variable is nil, the value of `standard-display-table' is used.
Each window can have its own, overriding display table, see
`set-window-display-table' and `window-display-table'.

The display table is a char-table created with `make-display-table'.
A char-table is an array indexed by character codes.  Normal array
primitives `aref' and `aset' can be used to access elements of a char-table.

Each of the char-table elements control how to display the corresponding
text character: the element at index C in the table says how to display
the character whose code is C.  Each element should be a vector of
characters or nil.  The value nil means display the character in the
default fashion; otherwise, the characters from the vector are delivered
to the screen instead of the original character.

For example, (aset buffer-display-table ?X [?Y]) tells Emacs
to display a capital Y instead of each X character.

In addition, a char-table has six extra slots to control the display of:

  the end of a truncated screen line (extra-slot 0, a single character);
  the end of a continued line (extra-slot 1, a single character);
  the escape character used to display character codes in octal
    (extra-slot 2, a single character);
  the character used as an arrow for control characters (extra-slot 3,
    a single character);
  the decoration indicating the presence of invisible lines (extra-slot 4,
    a vector of characters);
  the character used to draw the border between side-by-side windows
    (extra-slot 5, a single character).

See also the functions `display-table-slot' and `set-display-table-slot'.  */);

  DEFVAR_PER_BUFFER ("left-margin-width", left_margin_cols,
		     Qintegerp,
		     doc: /* Width in columns of left marginal area for display of a buffer.
A value of nil means no marginal area.

Setting this variable does not take effect until a new buffer is displayed
in a window.  To make the change take effect, call `set-window-buffer'.  */);

  DEFVAR_PER_BUFFER ("right-margin-width", right_margin_cols,
		     Qintegerp,
		     doc: /* Width in columns of right marginal area for display of a buffer.
A value of nil means no marginal area.

Setting this variable does not take effect until a new buffer is displayed
in a window.  To make the change take effect, call `set-window-buffer'.  */);

  DEFVAR_PER_BUFFER ("left-fringe-width", left_fringe_width,
		     Qintegerp,
		     doc: /* Width of this buffer's left fringe (in pixels).
A value of 0 means no left fringe is shown in this buffer's window.
A value of nil means to use the left fringe width from the window's frame.

Setting this variable does not take effect until a new buffer is displayed
in a window.  To make the change take effect, call `set-window-buffer'.  */);

  DEFVAR_PER_BUFFER ("right-fringe-width", right_fringe_width,
		     Qintegerp,
		     doc: /* Width of this buffer's right fringe (in pixels).
A value of 0 means no right fringe is shown in this buffer's window.
A value of nil means to use the right fringe width from the window's frame.

Setting this variable does not take effect until a new buffer is displayed
in a window.  To make the change take effect, call `set-window-buffer'.  */);

  DEFVAR_PER_BUFFER ("fringes-outside-margins", fringes_outside_margins,
		     Qnil,
		     doc: /* Non-nil means to display fringes outside display margins.
A value of nil means to display fringes between margins and buffer text.

Setting this variable does not take effect until a new buffer is displayed
in a window.  To make the change take effect, call `set-window-buffer'.  */);

  DEFVAR_PER_BUFFER ("scroll-bar-width", scroll_bar_width,
		     Qintegerp,
		     doc: /* Width of this buffer's vertical scroll bars in pixels.
A value of nil means to use the scroll bar width from the window's frame.  */);

  DEFVAR_PER_BUFFER ("scroll-bar-height", scroll_bar_height,
		     Qintegerp,
		     doc: /* Height of this buffer's horizontal scroll bars in pixels.
A value of nil means to use the scroll bar height from the window's frame.  */);

  DEFVAR_PER_BUFFER ("vertical-scroll-bar", vertical_scroll_bar_type,
		     Qvertical_scroll_bar,
		     doc: /* Position of this buffer's vertical scroll bar.
The value takes effect whenever you tell a window to display this buffer;
for instance, with `set-window-buffer' or when `display-buffer' displays it.

A value of `left' or `right' means put the vertical scroll bar at that side
of the window; a value of nil means don't show any vertical scroll bars.
A value of t (the default) means do whatever the window's frame specifies.  */);

  DEFVAR_PER_BUFFER ("horizontal-scroll-bar", horizontal_scroll_bar_type,
		     Qnil,
		     doc: /* Position of this buffer's horizontal scroll bar.
The value takes effect whenever you tell a window to display this buffer;
for instance, with `set-window-buffer' or when `display-buffer' displays it.

A value of `bottom' means put the horizontal scroll bar at the bottom of
the window; a value of nil means don't show any horizontal scroll bars.
A value of t (the default) means do whatever the window's frame
specifies.  */);

  DEFVAR_PER_BUFFER ("indicate-empty-lines",
		     indicate_empty_lines, Qnil,
		     doc: /* Visually indicate unused ("empty") screen lines after the buffer end.
If non-nil, a bitmap is displayed in the left fringe of a window
on graphical displays for each screen line that doesn't correspond
to any buffer text.  */);

  DEFVAR_PER_BUFFER ("indicate-buffer-boundaries",
		     indicate_buffer_boundaries, Qnil,
		     doc: /* Visually indicate buffer boundaries and scrolling.
If non-nil, the first and last line of the buffer are marked in the fringe
of a window on graphical displays with angle bitmaps, or if the window can be
scrolled, the top and bottom line of the window are marked with up and down
arrow bitmaps.

If value is a symbol `left' or `right', both angle and arrow bitmaps
are displayed in the left or right fringe, resp.  Any other value
that doesn't look like an alist means display the angle bitmaps in
the left fringe but no arrows.

You can exercise more precise control by using an alist as the
value.  Each alist element (INDICATOR . POSITION) specifies
where to show one of the indicators.  INDICATOR is one of `top',
`bottom', `up', `down', or t, which specifies the default position,
and POSITION is one of `left', `right', or nil, meaning do not show
this indicator.

For example, ((top . left) (t . right)) places the top angle bitmap in
left fringe, the bottom angle bitmap in right fringe, and both arrow
bitmaps in right fringe.  To show just the angle bitmaps in the left
fringe, but no arrow bitmaps, use ((top .  left) (bottom . left)).  */);

  DEFVAR_PER_BUFFER ("fringe-indicator-alist",
		     fringe_indicator_alist, Qnil,
		     doc: /* Mapping from logical to physical fringe indicator bitmaps.
The value is an alist where each element (INDICATOR . BITMAPS)
specifies the fringe bitmaps used to display a specific logical
fringe indicator.

INDICATOR specifies the logical indicator type which is one of the
following symbols: `truncation' , `continuation', `overlay-arrow',
`top', `bottom', `top-bottom', `up', `down', empty-line', or `unknown'.

BITMAPS is a list of symbols (LEFT RIGHT [LEFT1 RIGHT1]) which specifies
the actual bitmap shown in the left or right fringe for the logical
indicator.  LEFT and RIGHT are the bitmaps shown in the left and/or
right fringe for the specific indicator.  The LEFT1 or RIGHT1 bitmaps
are used only for the `bottom' and `top-bottom' indicators when the
last (only) line has no final newline.  BITMAPS may also be a single
symbol which is used in both left and right fringes.  */);

  DEFVAR_PER_BUFFER ("fringe-cursor-alist",
		     fringe_cursor_alist, Qnil,
		     doc: /* Mapping from logical to physical fringe cursor bitmaps.
The value is an alist where each element (CURSOR . BITMAP)
specifies the fringe bitmaps used to display a specific logical
cursor type in the fringe.

CURSOR specifies the logical cursor type which is one of the following
symbols: `box' , `hollow', `bar', `hbar', or `hollow-small'.  The last
one is used to show a hollow cursor on narrow lines display lines
where the normal hollow cursor will not fit.

BITMAP is the corresponding fringe bitmap shown for the logical
cursor type.  */);

  DEFVAR_PER_BUFFER ("scroll-up-aggressively",
		     scroll_up_aggressively, Qfraction,
		     doc: /* How far to scroll windows upward.
If you move point off the bottom, the window scrolls automatically.
This variable controls how far it scrolls.  The value nil, the default,
means scroll to center point.  A fraction means scroll to put point
that fraction of the window's height from the bottom of the window.
When the value is 0.0, point goes at the bottom line, which in the
simple case that you moved off with C-f means scrolling just one line.
1.0 means point goes at the top, so that in that simple case, the
window scrolls by a full window height.  Meaningful values are
between 0.0 and 1.0, inclusive.  */);

  DEFVAR_PER_BUFFER ("scroll-down-aggressively",
		     scroll_down_aggressively, Qfraction,
		     doc: /* How far to scroll windows downward.
If you move point off the top, the window scrolls automatically.
This variable controls how far it scrolls.  The value nil, the default,
means scroll to center point.  A fraction means scroll to put point
that fraction of the window's height from the top of the window.
When the value is 0.0, point goes at the top line, which in the
simple case that you moved off with C-b means scrolling just one line.
1.0 means point goes at the bottom, so that in that simple case, the
window scrolls by a full window height.  Meaningful values are
between 0.0 and 1.0, inclusive.  */);

  DEFVAR_LISP ("before-change-functions", Vbefore_change_functions,
	       doc: /* List of functions to call before each text change.
Two arguments are passed to each function: the positions of
the beginning and end of the range of old text to be changed.
\(For an insertion, the beginning and end are at the same place.)
No information is given about the length of the text after the change.

Buffer changes made while executing the `before-change-functions'
don't call any before-change or after-change functions.
That's because `inhibit-modification-hooks' is temporarily set non-nil.

If an unhandled error happens in running these functions,
the variable's value remains nil.  That prevents the error
from happening repeatedly and making Emacs nonfunctional.  */);
  Vbefore_change_functions = Qnil;

  DEFVAR_LISP ("after-change-functions", Vafter_change_functions,
	       doc: /* List of functions to call after each text change.
Three arguments are passed to each function: the positions of
the beginning and end of the range of changed text,
and the length in chars of the pre-change text replaced by that range.
\(For an insertion, the pre-change length is zero;
for a deletion, that length is the number of chars deleted,
and the post-change beginning and end are at the same place.)

Buffer changes made while executing the `after-change-functions'
don't call any before-change or after-change functions.
That's because `inhibit-modification-hooks' is temporarily set non-nil.

If an unhandled error happens in running these functions,
the variable's value remains nil.  That prevents the error
from happening repeatedly and making Emacs nonfunctional.  */);
  Vafter_change_functions = Qnil;

  DEFVAR_LISP ("first-change-hook", Vfirst_change_hook,
	       doc: /* A list of functions to call before changing a buffer which is unmodified.
The functions are run using the `run-hooks' function.  */);
  Vfirst_change_hook = Qnil;

  DEFVAR_PER_BUFFER ("buffer-undo-list", undo_list, Qnil,
		     doc: /* List of undo entries in current buffer.
Recent changes come first; older changes follow newer.

An entry (BEG . END) represents an insertion which begins at
position BEG and ends at position END.

An entry (TEXT . POSITION) represents the deletion of the string TEXT
from (abs POSITION).  If POSITION is positive, point was at the front
of the text being deleted; if negative, point was at the end.

An entry (t . TIMESTAMP), where TIMESTAMP is in the style of
`current-time', indicates that the buffer was previously unmodified;
TIMESTAMP is the visited file's modification time, as of that time.
If the modification time of the most recent save is different, this
entry is obsolete.

An entry (t . 0) means the buffer was previously unmodified but
its time stamp was unknown because it was not associated with a file.
An entry (t . -1) is similar, except that it means the buffer's visited
file did not exist.

An entry (nil PROPERTY VALUE BEG . END) indicates that a text property
was modified between BEG and END.  PROPERTY is the property name,
and VALUE is the old value.

An entry (apply FUN-NAME . ARGS) means undo the change with
\(apply FUN-NAME ARGS).

An entry (apply DELTA BEG END FUN-NAME . ARGS) supports selective undo
in the active region.  BEG and END is the range affected by this entry
and DELTA is the number of characters added or deleted in that range by
this change.

An entry (MARKER . DISTANCE) indicates that the marker MARKER
was adjusted in position by the offset DISTANCE (an integer).

An entry of the form POSITION indicates that point was at the buffer
location given by the integer.  Undoing an entry of this form places
point at POSITION.

Entries with value nil mark undo boundaries.  The undo command treats
the changes between two undo boundaries as a single step to be undone.

If the value of the variable is t, undo information is not recorded.  */);

  DEFVAR_PER_BUFFER ("mark-active", mark_active, Qnil,
		     doc: /* Non-nil means the mark and region are currently active in this buffer.  */);

  DEFVAR_PER_BUFFER ("cache-long-scans", cache_long_scans, Qnil,
		     doc: /* Non-nil means that Emacs should use caches in attempt to speedup buffer scans.

There is no reason to set this to nil except for debugging purposes.

Normally, the line-motion functions work by scanning the buffer for
newlines.  Columnar operations (like `move-to-column' and
`compute-motion') also work by scanning the buffer, summing character
widths as they go.  This works well for ordinary text, but if the
buffer's lines are very long (say, more than 500 characters), these
motion functions will take longer to execute.  Emacs may also take
longer to update the display.

If `cache-long-scans' is non-nil, these motion functions cache the
results of their scans, and consult the cache to avoid rescanning
regions of the buffer until the text is modified.  The caches are most
beneficial when they prevent the most searching---that is, when the
buffer contains long lines and large regions of characters with the
same, fixed screen width.

When `cache-long-scans' is non-nil, processing short lines will
become slightly slower (because of the overhead of consulting the
cache), and the caches will use memory roughly proportional to the
number of newlines and characters whose screen width varies.

Bidirectional editing also requires buffer scans to find paragraph
separators.  If you have large paragraphs or no paragraph separators
at all, these scans may be slow.  If `cache-long-scans' is non-nil,
results of these scans are cached.  This doesn't help too much if
paragraphs are of the reasonable (few thousands of characters) size.

The caches require no explicit maintenance; their accuracy is
maintained internally by the Emacs primitives.  Enabling or disabling
the cache should not affect the behavior of any of the motion
functions; it should only affect their performance.  */);

  DEFVAR_PER_BUFFER ("point-before-scroll", point_before_scroll, Qnil,
		     doc: /* Value of point before the last series of scroll operations, or nil.  */);

  DEFVAR_PER_BUFFER ("buffer-file-format", file_format, Qnil,
		     doc: /* List of formats to use when saving this buffer.
Formats are defined by `format-alist'.  This variable is
set when a file is visited.  */);

  DEFVAR_PER_BUFFER ("buffer-auto-save-file-format",
		     auto_save_file_format, Qnil,
		     doc: /* Format in which to write auto-save files.
Should be a list of symbols naming formats that are defined in `format-alist'.
If it is t, which is the default, auto-save files are written in the
same format as a regular save would use.  */);

  DEFVAR_PER_BUFFER ("buffer-invisibility-spec",
		     invisibility_spec, Qnil,
		     doc: /* Invisibility spec of this buffer.
The default is t, which means that text is invisible if it has a non-nil
`invisible' property.
This variable can also be a list.  The list can have two kinds of elements:
`ATOM' and `(ATOM . ELLIPSIS)'.  A text character is invisible if its
`invisible' property is `ATOM', or has an `invisible' property that is a list
that contains `ATOM'.
If the `(ATOM . ELLIPSIS)' form is used, and `ELLIPSIS' is non-nil, an
ellipsis will be displayed after the invisible characters.
Setting this variable is very fast, much faster than scanning all the text in
the buffer looking for properties to change.  */);

  DEFVAR_PER_BUFFER ("buffer-display-count",
		     display_count, Qintegerp,
		     doc: /* A number incremented each time this buffer is displayed in a window.
The function `set-window-buffer' increments it.  */);

  DEFVAR_PER_BUFFER ("buffer-display-time",
		     display_time, Qnil,
		     doc: /* Time stamp updated each time this buffer is displayed in a window.
The function `set-window-buffer' updates this variable
to the value obtained by calling `current-time'.
If the buffer has never been shown in a window, the value is nil.  */);

  DEFVAR_LISP ("transient-mark-mode", Vtransient_mark_mode,
	       doc: /*  Non-nil if Transient Mark mode is enabled.
See the command `transient-mark-mode' for a description of this minor mode.

Non-nil also enables highlighting of the region whenever the mark is active.
The region is highlighted with the `region' face.
The variable `highlight-nonselected-windows' controls whether to highlight
all windows or just the selected window.

Lisp programs may give this variable certain special values:

- The symbol `lambda' enables Transient Mark mode temporarily.
  The mode is disabled again after any subsequent action that would
  normally deactivate the mark (e.g. buffer modification).

- The pair (only . OLDVAL) enables Transient Mark mode
  temporarily.  After any subsequent point motion command that is
  not shift-translated, or any other action that would normally
  deactivate the mark (e.g. buffer modification), the value of
  `transient-mark-mode' is set to OLDVAL.  */);
  Vtransient_mark_mode = Qnil;

  DEFVAR_LISP ("inhibit-read-only", Vinhibit_read_only,
	       doc: /* Non-nil means disregard read-only status of buffers or characters.
A non-nil value that is a list means disregard `buffer-read-only' status,
and disregard a `read-only' text property if the property value is a
member of the list.  Any other non-nil value means disregard `buffer-read-only'
and all `read-only' text properties.  */);
  Vinhibit_read_only = Qnil;

  DEFVAR_PER_BUFFER ("cursor-type", cursor_type, Qnil,
		     doc: /* Cursor to use when this buffer is in the selected window.
Values are interpreted as follows:

  t               use the cursor specified for the frame
  nil             don't display a cursor
  box             display a filled box cursor
  (box . SIZE)    display a filled box cursor, but make it
                  hollow if cursor is under masked image larger than
                  SIZE pixels in either dimension.
  hollow          display a hollow box cursor
  bar             display a vertical bar cursor with default width
  (bar . WIDTH)   display a vertical bar cursor with width WIDTH
  hbar            display a horizontal bar cursor with default height
  (hbar . HEIGHT) display a horizontal bar cursor with height HEIGHT
  ANYTHING ELSE   display a hollow box cursor

WIDTH and HEIGHT can't exceed the frame's canonical character size.

When the buffer is displayed in a non-selected window, the
cursor's appearance is instead controlled by the variable
`cursor-in-non-selected-windows'.  */);

  DEFVAR_PER_BUFFER ("line-spacing",
		     extra_line_spacing, Qnil,
		     doc: /* Additional space to put between lines when displaying a buffer.
The space is measured in pixels, and put below lines on graphic displays,
see `display-graphic-p'.
If value is a floating point number, it specifies the spacing relative
to the default frame line height.
If value is a cons cell containing a pair of floats or integers,
it is interpreted as space above and below the line, respectively.
A value of nil means add no extra space.  */);

  DEFVAR_PER_BUFFER ("cursor-in-non-selected-windows",
		     cursor_in_non_selected_windows, Qnil,
		     doc: /* Non-nil means show a cursor in non-selected windows.
If nil, only shows a cursor in the selected window.
If t, displays a cursor related to the usual cursor type
\(a solid box becomes hollow, a bar becomes a narrower bar).
You can also specify the cursor type as in the `cursor-type' variable.
Use Custom to set this variable and update the display.  */);

  /* While this is defined here, each *term.c module must implement
     the logic itself.  */

  DEFVAR_PER_BUFFER ("text-conversion-style", text_conversion_style,
		     Qnil,
    doc: /* How the on screen keyboard's input method should insert in this buffer.

If nil, the input method will be disabled and an ordinary keyboard
will be displayed in its place.

If the value is the symbol `action', the input method will insert text
directly, but will send `return' key events instead of inserting new
line characters.

If the value is the symbol `password', an input method capable of ASCII
input will be enabled, and will not save the entered text where it will
be retrieved for text suggestions or other features not suitable for
handling sensitive information, in addition to reporting `return' as
when `action'.

Any other value means that the input method will insert text directly.

If you need to make non-buffer local changes to this variable, use
`overriding-text-conversion-style', which see.

This variable does not take immediate effect when set; rather, it
takes effect upon the next redisplay after the selected window or
its buffer changes.  */);

  DEFVAR_LISP ("kill-buffer-query-functions", Vkill_buffer_query_functions,
	       doc: /* List of functions called with no args to query before killing a buffer.
The buffer being killed will be current while the functions are running.
See `kill-buffer'.

If any of them returns nil, the buffer is not killed.  Functions run by
this hook are supposed to not change the current buffer.

This hook is not run for internal or temporary buffers created by
`get-buffer-create' or `generate-new-buffer' with argument
INHIBIT-BUFFER-HOOKS non-nil.  */);
  Vkill_buffer_query_functions = Qnil;

  DEFVAR_LISP ("change-major-mode-hook", Vchange_major_mode_hook,
	       doc: /* Normal hook run before changing the major mode of a buffer.
The function `kill-all-local-variables' runs this before doing anything else.  */);
  Vchange_major_mode_hook = Qnil;
  DEFSYM (Qchange_major_mode_hook, "change-major-mode-hook");

  DEFVAR_LISP ("buffer-list-update-hook", Vbuffer_list_update_hook,
	       doc: /* Hook run when the buffer list changes.
Functions (implicitly) running this hook are `get-buffer-create',
`make-indirect-buffer', `rename-buffer', `kill-buffer', `bury-buffer'
and `select-window'.  This hook is not run for internal or temporary
buffers created by `get-buffer-create' or `generate-new-buffer' with
argument INHIBIT-BUFFER-HOOKS non-nil.

Functions run by this hook should avoid calling `select-window' with a
nil NORECORD argument since it may lead to infinite recursion.  */);
  Vbuffer_list_update_hook = Qnil;
  DEFSYM (Qbuffer_list_update_hook, "buffer-list-update-hook");

  DEFVAR_BOOL ("kill-buffer-delete-auto-save-files",
	       kill_buffer_delete_auto_save_files,
	       doc: /* If non-nil, offer to delete any autosave file when killing a buffer.

If `delete-auto-save-files' is nil, any autosave deletion is inhibited.  */);
  kill_buffer_delete_auto_save_files = 0;

  DEFVAR_BOOL ("delete-auto-save-files", delete_auto_save_files,
	       doc: /* Non-nil means delete auto-save file when a buffer is saved.
This is the default.  If nil, auto-save file deletion is inhibited.  */);
  delete_auto_save_files = 1;

  DEFVAR_LISP ("case-fold-search", Vcase_fold_search,
	       doc: /* Non-nil if searches and matches should ignore case.  */);
  Vcase_fold_search = Qt;
  DEFSYM (Qcase_fold_search, "case-fold-search");
  Fmake_variable_buffer_local (Qcase_fold_search);

  DEFVAR_LISP ("clone-indirect-buffer-hook", Vclone_indirect_buffer_hook,
	       doc: /* Normal hook to run in the new buffer at the end of `make-indirect-buffer'.

Since `clone-indirect-buffer' calls `make-indirect-buffer', this hook
will run for `clone-indirect-buffer' calls as well.  */);
  Vclone_indirect_buffer_hook = Qnil;

  DEFVAR_LISP ("long-line-threshold", Vlong_line_threshold,
    doc: /* Line length above which to use redisplay shortcuts.

The value should be a positive integer or nil.
If the value is an integer, shortcuts in the display code intended
to speed up redisplay for long lines will automatically be enabled
in buffers which contain one or more lines whose length is above
this threshold.
If nil, these display shortcuts will always remain disabled.

There is no reason to change that value except for debugging purposes.  */);
  XSETFASTINT (Vlong_line_threshold, 50000);

  DEFVAR_INT ("long-line-optimizations-region-size",
	      long_line_optimizations_region_size,
	      doc: /* Region size for narrowing in buffers with long lines.

This variable has effect only in buffers in which
`long-line-optimizations-p' is non-nil.  For performance reasons, in
such buffers, the `fontification-functions', `pre-command-hook' and
`post-command-hook' hooks are executed on a narrowed buffer around
point, as if they were called in a `with-restriction' form with a label.
This variable specifies the size of the narrowed region around point.

To disable that narrowing, set this variable to 0.

See also `long-line-optimizations-bol-search-limit'.

There is no reason to change that value except for debugging purposes.  */);
  long_line_optimizations_region_size = 500000;

  DEFVAR_INT ("long-line-optimizations-bol-search-limit",
	      long_line_optimizations_bol_search_limit,
	      doc: /* Limit for beginning of line search in buffers with long lines.

This variable has effect only in buffers in which
`long-line-optimizations-p' is non-nil.  For performance reasons, in
such buffers, the `fontification-functions', `pre-command-hook' and
`post-command-hook' hooks are executed on a narrowed buffer around
point, as if they were called in a `with-restriction' form with a label.
The variable `long-line-optimizations-region-size' specifies the
size of the narrowed region around point.  This variable, which should
be a small integer, specifies the number of characters by which that
region can be extended backwards to make it start at the beginning of
a line.

There is no reason to change that value except for debugging purposes.  */);
  long_line_optimizations_bol_search_limit = 128;

  DEFVAR_INT ("large-hscroll-threshold", large_hscroll_threshold,
    doc: /* Horizontal scroll of truncated lines above which to use redisplay shortcuts.

The value should be a positive integer.

Shortcuts in the display code intended to speed up redisplay for long
and truncated lines will automatically be enabled when a line's
horizontal scroll amount is or about to become larger than the value
of this variable.

This variable has effect only in buffers which contain one or more
lines whose length is above `long-line-threshold', which see.
To disable redisplay shortcuts for long truncated line, set this
variable to `most-positive-fixnum'.

There is no reason to change that value except for debugging purposes.  */);
  large_hscroll_threshold = 10000;

  defsubr (&Sbuffer_live_p);
  defsubr (&Sbuffer_list);
  defsubr (&Sget_buffer);
  defsubr (&Sget_file_buffer);
  defsubr (&Sget_truename_buffer);
  defsubr (&Sfind_buffer);
  defsubr (&Sget_buffer_create);
  defsubr (&Smake_indirect_buffer);
  defsubr (&Sgenerate_new_buffer_name);
  defsubr (&Sbuffer_name);
  defsubr (&Sbuffer_last_name);
  defsubr (&Sbuffer_file_name);
  defsubr (&Sbuffer_base_buffer);
  defsubr (&Sbuffer_local_value);
  defsubr (&Sbuffer_local_variables);
  defsubr (&Sbuffer_modified_p);
  defsubr (&Sforce_mode_line_update);
  defsubr (&Sset_buffer_modified_p);
  defsubr (&Sbuffer_modified_tick);
  defsubr (&Sinternal__set_buffer_modified_tick);
  defsubr (&Sbuffer_chars_modified_tick);
  defsubr (&Sbuffer_snapshot);
  defsubr (&Sbuffer_snapshot_p);
  defsubr (&Sbuffer_snapshot_buffer);
  defsubr (&Sbuffer_snapshot_modiff);
  defsubr (&Sbuffer_snapshot_multibyte);
  defsubr (&Sbuffer_snapshot_chars);
  defsubr (&Sbuffer_snapshot_bytes);
  defsubr (&Sbuffer_snapshot_newlines);
  defsubr (&Sbuffer_snapshot_text);
  defsubr (&Sbuffer_snapshot_substring);
  defsubr (&Scrdt__rope_char_at);
  defsubr (&Scrdt__rope_substring_bytes);
  defsubr (&Scrdt__rope_iter_substring);
  defsubr (&Scrdt__rope_iter_prev_substring);
  defsubr (&Sbuffer_snapshot_diff);
  defsubr (&Sbuffer_snapshot_diff_hunks);
  defsubr (&Sbuffer_snapshot_fork);
  defsubr (&Sbuffer_snapshot_replace);
  defsubr (&Scrdt__walk_merge_sorted);
  defsubr (&Scrdt__publish_runs);
  defsubr (&Scrdt__repair_insert);
  defsubr (&Scrdt__publish_batch);
  defsubr (&Scrdt__deliver);
  defsubr (&Scrdt__egwalk_replay);
  defsubr (&Scrdt__egwalk_replay_items);
  defsubr (&Scrdt__pdeliver);
  defsubr (&Scrdt__test_set_quit);
  defsubr (&Scrdt__fiber_schedule);
  defsubr (&Sbuffer_snapshot_leaf_hashes);
  defsubr (&Scrdt__blake3);
  defsubr (&Scrdt__blake3_xof);
  defsubr (&Sbuffer_snapshot_merkle_sync);
  defsubr (&Sbuffer_snapshot_rope_rebuilds);
  defsubr (&Sbuffer_snapshot_rope_bridges);
  defsubr (&Sbuffer_snapshot_rope_leaves);
  defsubr (&Sbuffer_snapshot_valid_p);
  defsubr (&Sreplay_clear);
  defsubr (&Sapply_snapshot);
  defsubr (&Smirror_corrupt);
#ifdef ENABLE_CHECKING
  defsubr (&Scrdt_gap_census);
  defsubr (&Scrdt_gap_census_reset);
#endif
  defsubr (&Smirror_repairs);
  defsubr (&Sreplay_seq);
  defsubr (&Sreplay_buffer);
  defsubr (&Sreplay_pos);
  defsubr (&Sreplay_sorted);
  defsubr (&Sreplay_deleted_text);
  defsubr (&Sreplay_inserted_text);
  /* Section 405: register these static roots unconditionally here.
     pdumper restores STATICVEC from the dump, so lazy staticpro calls
     guarded by C bools register the same address twice after any
     dump/restore (the bools are not dumped) -- harmless without
     checking, fatal with ENABLE_CHECKING.  */
  crdt_process_cap_mask = Qnil;
  staticpro (&crdt_process_cap_mask);
  crdt_fiber_kw_next = intern (":next");
  staticpro (&crdt_fiber_kw_next);
  crdt_fiber_errsym = intern ("iter-end-of-sequence");
  staticpro (&crdt_fiber_errsym);
  crdt_fiber_cancelled_sym = intern ("cancelled");
  staticpro (&crdt_fiber_cancelled_sym);
  DEFVAR_LISP ("crdt-replay-log", Vreplay_log,
	       doc: /* Replay ring of rope splices, newest record first.
Each record is (CHARPOS MULTIBYTE DELETED-ROPE INSERTED-ROPE): the
immutable rope roots of one successful incremental edit splice, kept
alive by the ring.  See `crdt--replay-deleted-text' and
`crdt--replay-inserted-text'.  Bounded by `crdt-replay-limit'.  */);
  DEFVAR_INT ("crdt-replay-limit", replay_limit,
	      doc: /* Maximum replay-ring records kept; 0 disables
recording.  */);
  replay_limit = 64;
  DEFVAR_BOOL ("crdt-mirror-check", mirror_check,
	       doc: /* If non-nil, cross-check the rope mirror against the
gap text after every successful incremental splice (aborts on mismatch).
Debugging aid for the M2 migration; off by default.  */);
#ifdef ENABLE_CHECKING
  DEFVAR_BOOL ("crdt-gap-trap", crdt_gap_trap,
	       doc: /* If non-nil, census direct gap reads (BYTE_POS_ADDR)
while the rope mirror is current; see `crdt--gap-census'.  Debugging aid
for the M2 migration; off by default.  */);
  DEFVAR_BOOL ("crdt-gap-trap-buf", crdt_gap_trap_buf,
	       doc: /* If non-nil, census BUF_BYTE_ADDRESS reads of the
current buffer (the buffer-parameterized gap accessor) into the same
table as `crdt-gap-trap'.  Debugging aid for the M2 migration; off by
default.  */);
#endif
  DEFVAR_BOOL ("crdt-mirror-repair", mirror_repair,
	       doc: /* If non-nil with `crdt-mirror-check', repair a mismatched
mirror from the gap text and count it (`crdt-mirror-repairs') instead of
aborting.  */);
  DEFVAR_BOOL ("crdt-replay-inhibit", replay_inhibit,
	       doc: /* Non-nil suppresses replay-ring recording (set while
replaying a package).  */);
  defsubr (&Sbuffer_owner_vm);
  defsubr (&Sset_buffer_owner_vm);
  defsubr (&Sbuffer_published_snapshot);
  defsubr (&Sset_buffer_published_snapshot);
  defsubr (&Sbuffer_publish_edits);
  defsubr (&Srename_buffer);
  defsubr (&Sother_buffer);
  defsubr (&Sbuffer_enable_undo);
  defsubr (&Skill_buffer);
  defsubr (&Sbury_buffer_internal);
  defsubr (&Sset_buffer_major_mode);
  defsubr (&Scurrent_buffer);
  defsubr (&Sset_buffer);
  defsubr (&Sbarf_if_buffer_read_only);
  defsubr (&Serase_buffer);
  defsubr (&Sbuffer_swap_text);
  defsubr (&Sset_buffer_multibyte);
  defsubr (&Skill_all_local_variables);

  defsubr (&Soverlayp);
  defsubr (&Smake_overlay);
  defsubr (&Sdelete_overlay);
  defsubr (&Sdelete_all_overlays);
  defsubr (&Smove_overlay);
  defsubr (&Soverlay_start);
  defsubr (&Soverlay_end);
  defsubr (&Soverlay_buffer);
  defsubr (&Soverlay_properties);
  defsubr (&Soverlays_at);
  defsubr (&Soverlays_in);
  defsubr (&Snext_overlay_change);
  defsubr (&Sprevious_overlay_change);
  defsubr (&Soverlay_recenter);
  defsubr (&Soverlay_lists);
  defsubr (&Soverlay_get);
  defsubr (&Soverlay_put);
  defsubr (&Srestore_buffer_modified_p);

  DEFVAR_LISP ("buffer-snapshot-rope--leaf-limit",
	       Vbuffer_snapshot_rope_leaf_limit,
	       doc: /* Internal.  Override the snapshot rope's leaf limit.
When nil, the limit is computed from the buffer size.  A fixnum forces
the fragmentation fallback at the next periodic check; tests use this.
Do not set this in user code.  */);
  Vbuffer_snapshot_rope_leaf_limit = Qnil;

  DEFVAR_LISP ("buffer-snapshot-rope--leaf-chars",
	       Vbuffer_snapshot_rope_leaf_chars,
	       doc: /* Internal.  Nominal rope leaf size in characters.
Positive fixnum overrides; anything else means the default 1024.
Applies to ropes built or merged after the change; existing
snapshots keep their leaf shapes.  See WORKER_VM.md section 100.  */);
  Vbuffer_snapshot_rope_leaf_chars = make_fixnum (1024);

  DEFVAR_LISP ("crdt-node-hash-key", Vcrdt_node_hash_key,
	       doc: /* Internal.  Optional 32-byte key for rope node fingerprints.
Nil or any non-32-byte value means unkeyed BLAKE3 (the default).
See WORKER_VM.md section 111.  */);
  Vcrdt_node_hash_key = Qnil;

  DEFVAR_LISP ("crdt-vm-capabilities", Vcrdt_vm_capabilities,
	       doc: /* Internal.  Per-VM capability whitelist for CRDT entry
points, as an alist (CAPABILITY . VALUE).  Nil (the default) means
unrestricted.  When non-nil, a gated operation requires an entry
for its capability with a non-nil value, else it signals an error.
Isolated VMs inherit the creator's alist object at creation but own
their variable slot thereafter.  See WORKER_VM.md section 94.  */);
  Vcrdt_vm_capabilities = Qnil;

  DEFSYM (Qautosaved, "autosaved");

#ifdef ITREE_DEBUG
  defsubr (&Soverlay_tree);
#endif

  DEFSYM (Qkill_buffer__possibly_save, "kill-buffer--possibly-save");

  DEFSYM (Qbuffer_stale_function, "buffer-stale-function");

  Fput (intern_c_string ("erase-buffer"), Qdisabled, Qt);

  DEFSYM (Qbuffer_save_without_query, "buffer-save-without-query");
  DEFSYM (Qbuffer_file_number, "buffer-file-number");
  DEFSYM (Qbuffer_undo_list, "buffer-undo-list");
  DEFSYM (Qbuffer_snapshot, "buffer-snapshot");
  DEFSYM (Qbuffer_snapshot_p, "buffer-snapshot-p");
  DEFSYM (Qrename_auto_save_file, "rename-auto-save-file");
  DEFSYM (Quniquify__rename_buffer_advice, "uniquify--rename-buffer-advice");
  DEFSYM (Qdelete_auto_save_file_if_necessary, "delete-auto-save-file-if-necessary");
  DEFSYM (Qinitial_major_mode, "initial-major-mode");
  DEFSYM (Qset_buffer_multibyte, "set-buffer-multibyte");
}
