/* Interface code for dealing with text properties.
   Copyright (C) 1993-2026 Free Software Foundation, Inc.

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

#include <stdlib.h>

#include "lisp.h"
#include "intervals.h"
#include "buffer.h"
#include "window.h"

/* Test for membership, allowing for t (actually any non-cons) to mean the
   universal set.  */

#define TMEM(sym, set) (CONSP (set) ? ! NILP (Fmemq (sym, set)) : ! NILP (set))


/* NOTES:  previous- and next- property change will have to skip
  zero-length intervals if they are implemented.  This could be done
  inside next_interval and previous_interval.

  set_properties needs to deal with the interval property cache.

  It is assumed that for any interval plist, a property appears
  only once on the list.  Although some code i.e., remove_properties,
  handles the more general case, the uniqueness of properties is
  necessary for the system to remain consistent.  This requirement
  is enforced by the subrs installing properties onto the intervals.  */



enum property_set_type
{
  TEXT_PROPERTY_REPLACE,
  TEXT_PROPERTY_PREPEND,
  TEXT_PROPERTY_APPEND
};

/* If o1 is a cons whose cdr is a cons, return true and set o2 to
   the o1's cdr.  Otherwise, return false.  This is handy for
   traversing plists.  */
#define PLIST_ELT_P(o1, o2) (CONSP (o1) && ((o2)=XCDR (o1), CONSP (o2)))

/* verify_interval_modification saves insertion hooks here
   to be run later by report_interval_modification.  */
Lisp_Object interval_insert_behind_hooks;
Lisp_Object interval_insert_in_front_hooks;

/* Signal a `text-read-only' error.  This function makes it easier
   to capture that error in GDB by putting a breakpoint on it.  */

static AVOID
text_read_only (Lisp_Object propval)
{
  if (STRINGP (propval))
    xsignal1 (Qtext_read_only, propval);

  xsignal0 (Qtext_read_only);
}

/* Worker-VM: drop a parser-side syntax table from B and, because an
   indirect buffer edits the shared text, from its base buffer too.  Any
   property edit makes the interval tree authoritative, so a carried
   table must not shadow it.  */

static void
snap_prop_drop_table (struct buffer *b)
{
  b->syntax_props_ = Qnil;
  if (b->base_buffer)
    b->base_buffer->syntax_props_ = Qnil;
}

/* Prepare to modify the text properties of BUFFER from START to END.  */

static void
modify_text_properties (Lisp_Object buffer, Lisp_Object start, Lisp_Object end)
{
  ptrdiff_t b = XFIXNUM (start), e = XFIXNUM (end);
  struct buffer *buf = XBUFFER (buffer), *old = current_buffer;

  /* Worker-VM: the interval tree is about to become authoritative.
     Drop a parser-side syntax table so it cannot shadow the values
     being changed; the caller sees a buffer with no carried table.  */
  snap_prop_drop_table (buf);

  set_buffer_internal (buf);

  prepare_to_modify_buffer_1 (b, e, NULL);

  BUF_COMPUTE_UNCHANGED (buf, b - 1, e);
  if (MODIFF <= SAVE_MODIFF)
    record_first_change ();
  modiff_incr (&MODIFF, 1);

  bset_point_before_scroll (current_buffer, Qnil);

  set_buffer_internal (old);
}

/* Complain if object is not string or buffer type.  */

static void
CHECK_STRING_OR_BUFFER (Lisp_Object x)
{
  CHECK_TYPE (STRINGP (x) || BUFFERP (x), Qbuffer_or_string_p, x);
}

/* Extract the interval at the position pointed to by BEGIN from
   OBJECT, a string or buffer.  Additionally, check that the positions
   pointed to by BEGIN and END are within the bounds of OBJECT, and
   reverse them if *BEGIN is greater than *END.  The objects pointed
   to by BEGIN and END may be integers or markers; if the latter, they
   are coerced to integers.

   Note that buffer points don't correspond to interval indices.
   For example, point-max is 1 greater than the index of the last
   character.  This difference is handled in the caller, which uses
   the validated points to determine a length, and operates on that.
   Exceptions are Ftext_properties_at, Fnext_property_change, and
   Fprevious_property_change which call this function with BEGIN == END.
   Handle this case specially.

   If FORCE is soft (false), it's OK to return NULL.  Otherwise,
   create an interval tree for OBJECT if one doesn't exist, provided
   the object actually contains text.  In the current design, if there
   is no text, there can be no text properties.  */

enum { soft = false, hard = true };

INTERVAL
validate_interval_range (Lisp_Object object, Lisp_Object *begin,
			 Lisp_Object *end, bool force)
{
  INTERVAL i;
  ptrdiff_t searchpos;
  Lisp_Object begin0 = *begin, end0 = *end;

  CHECK_STRING_OR_BUFFER (object);
  CHECK_FIXNUM_COERCE_MARKER (*begin);
  CHECK_FIXNUM_COERCE_MARKER (*end);

  /* If we are asked for a point, but from a subr which operates
     on a range, then return nothing.  */
  if (EQ (*begin, *end) && begin != end)
    return NULL;

  if (XFIXNUM (*begin) > XFIXNUM (*end))
    {
      Lisp_Object n;
      n = *begin;
      *begin = *end;
      *end = n;
    }

  if (BUFFERP (object))
    {
      register struct buffer *b = XBUFFER (object);

      if (!(BUF_BEGV (b) <= XFIXNUM (*begin) && XFIXNUM (*begin) <= XFIXNUM (*end)
	    && XFIXNUM (*end) <= BUF_ZV (b)))
	args_out_of_range (begin0, end0);
      i = buffer_intervals (b);

      /* If there's no text, there are no properties.  */
      if (BUF_BEGV (b) == BUF_ZV (b))
	return NULL;

      searchpos = XFIXNUM (*begin);
    }
  else
    {
      ptrdiff_t len = SCHARS (object);

      if (! (0 <= XFIXNUM (*begin) && XFIXNUM (*begin) <= XFIXNUM (*end)
	     && XFIXNUM (*end) <= len))
	args_out_of_range (begin0, end0);
      i = string_intervals (object);

      if (len == 0)
	return NULL;

      searchpos = XFIXNUM (*begin);
    }

  if (!i)
    return (force ? create_root_interval (object) : i);

  return find_interval (i, searchpos);
}

/* Validate LIST as a property list.  If LIST is not a list, then
   make one consisting of (LIST nil).  Otherwise, verify that LIST
   is even numbered and thus suitable as a plist.  */

static Lisp_Object
validate_plist (Lisp_Object list)
{
  if (NILP (list))
    return Qnil;

  if (CONSP (list))
    {
      Lisp_Object tail = list;
      do
	{
	  tail = XCDR (tail);
	  if (! CONSP (tail))
	    error ("Odd length text property list");
	  tail = XCDR (tail);
	  maybe_quit ();
	}
      while (CONSP (tail));

      return list;
    }

  return list2 (list, Qnil);
}

/* Return true if interval I has all the properties,
   with the same values, of list PLIST.  */

static bool
interval_has_all_properties (Lisp_Object plist, INTERVAL i)
{
  Lisp_Object tail1, tail2;

  /* Go through each element of PLIST.  */
  for (tail1 = plist; CONSP (tail1); tail1 = Fcdr (XCDR (tail1)))
    {
      Lisp_Object sym1 = XCAR (tail1);
      bool found = false;

      /* Go through I's plist, looking for sym1 */
      for (tail2 = i->plist; CONSP (tail2); tail2 = Fcdr (XCDR (tail2)))
	if (EQ (sym1, XCAR (tail2)))
	  {
	    /* Found the same property on both lists.  If the
	       values are unequal, return false.  */
	    if (! EQ (Fcar (XCDR (tail1)), Fcar (XCDR (tail2))))
	      return false;

	    /* Property has same value on both lists; go to next one.  */
	    found = true;
	    break;
	  }

      if (! found)
	return false;
    }

  return true;
}

/* Return true if the plist of interval I has any of the
   properties of PLIST, regardless of their values.  */

static bool
interval_has_some_properties (Lisp_Object plist, INTERVAL i)
{
  Lisp_Object tail1, tail2, sym;

  /* Go through each element of PLIST.  */
  for (tail1 = plist; CONSP (tail1); tail1 = Fcdr (XCDR (tail1)))
    {
      sym = XCAR (tail1);

      /* Go through i's plist, looking for tail1 */
      for (tail2 = i->plist; CONSP (tail2); tail2 = Fcdr (XCDR (tail2)))
	if (EQ (sym, XCAR (tail2)))
	  return true;
    }

  return false;
}

/* Return true if the plist of interval I has any of the
   property names in LIST, regardless of their values.  */

static bool
interval_has_some_properties_list (Lisp_Object list, INTERVAL i)
{
  Lisp_Object tail1, tail2, sym;

  /* Go through each element of LIST.  */
  for (tail1 = list; CONSP (tail1); tail1 = XCDR (tail1))
    {
      sym = XCAR (tail1);

      /* Go through i's plist, looking for tail1 */
      for (tail2 = i->plist; CONSP (tail2); tail2 = XCDR (XCDR (tail2)))
	if (EQ (sym, XCAR (tail2)))
	  return true;
    }

  return false;
}

/* Changing the plists of individual intervals.  */

/* Return the value of PROP in property-list PLIST, or Qunbound if it
   has none.  */
static Lisp_Object
property_value (Lisp_Object plist, Lisp_Object prop)
{
  Lisp_Object value;

  while (PLIST_ELT_P (plist, value))
    if (EQ (XCAR (plist), prop))
      return XCAR (value);
    else
      plist = XCDR (value);

  return Qunbound;
}

/* Set the properties of INTERVAL to PROPERTIES,
   and record undo info for the previous values.
   OBJECT is the string or buffer that INTERVAL belongs to.  */

static void
set_properties (Lisp_Object properties, INTERVAL interval, Lisp_Object object)
{
  Lisp_Object sym, value;

  if (BUFFERP (object))
    {
      /* For each property in the old plist which is missing from PROPERTIES,
	 or has a different value in PROPERTIES, make an undo record.  */
      for (sym = interval->plist;
	   PLIST_ELT_P (sym, value);
	   sym = XCDR (value))
	if (! EQ (property_value (properties, XCAR (sym)),
		  XCAR (value)))
	  {
	    record_property_change (interval->position, LENGTH (interval),
				    XCAR (sym), XCAR (value),
				    object);
	  }

      /* For each new property that has no value at all in the old plist,
	 make an undo record binding it to nil, so it will be removed.  */
      for (sym = properties;
	   PLIST_ELT_P (sym, value);
	   sym = XCDR (value))
	if (BASE_EQ (property_value (interval->plist, XCAR (sym)), Qunbound))
	  {
	    record_property_change (interval->position, LENGTH (interval),
				    XCAR (sym), Qnil,
				    object);
	  }
    }

  /* Store new properties.  */
  set_interval_plist (interval, Fcopy_sequence (properties));
}

/* Add the properties of PLIST to the interval I, or set
   the value of I's property to the value of the property on PLIST
   if they are different.

   OBJECT should be the string or buffer the interval is in.

   If DESTRUCTIVE, the function is allowed to reuse list values in the
   properties.

   Return true if this changes I (i.e., if any members of PLIST
   are actually added to I's plist) */

static bool
add_properties (Lisp_Object plist, INTERVAL i, Lisp_Object object,
		enum property_set_type set_type, bool destructive)
{
  Lisp_Object tail1, tail2, sym1, val1;
  bool changed = false;

  tail1 = plist;
  sym1 = Qnil;
  val1 = Qnil;

  /* Go through each element of PLIST.  */
  for (tail1 = plist; CONSP (tail1); tail1 = Fcdr (XCDR (tail1)))
    {
      bool found = false;
      sym1 = XCAR (tail1);
      val1 = Fcar (XCDR (tail1));

      /* Go through I's plist, looking for sym1 */
      for (tail2 = i->plist; CONSP (tail2); tail2 = Fcdr (XCDR (tail2)))
	if (EQ (sym1, XCAR (tail2)))
	  {
	    Lisp_Object this_cdr;

	    this_cdr = XCDR (tail2);
	    /* Found the property.  Now check its value.  */
	    found = true;

	    /* The properties have the same value on both lists.
	       Continue to the next property.  */
	    if (EQ (val1, Fcar (this_cdr)))
	      break;

	    /* Record this change in the buffer, for undo purposes.  */
	    if (BUFFERP (object))
	      {
		record_property_change (i->position, LENGTH (i),
					sym1, Fcar (this_cdr), object);
	      }

	    /* I's property has a different value -- change it */
	    if (set_type == TEXT_PROPERTY_REPLACE)
	      Fsetcar (this_cdr, val1);
	    else {
	      if (CONSP (Fcar (this_cdr)) &&
		  /* Special-case anonymous face properties. */
		  (! EQ (sym1, Qface) ||
		   NILP (Fkeywordp (Fcar (Fcar (this_cdr))))))
		/* The previous value is a list, so prepend (or
		   append) the new value to this list. */
		if (set_type == TEXT_PROPERTY_PREPEND)
		  Fsetcar (this_cdr, Fcons (val1, Fcar (this_cdr)));
		else
		  {
		    /* Appending. */
		    if (destructive)
		      nconc2 (Fcar (this_cdr), list1 (val1));
		    else
		      Fsetcar (this_cdr, CALLN (Fappend,
						Fcar (this_cdr),
						list1 (val1)));
		  }
	      else {
		/* The previous value is a single value, so make it
		   into a list. */
		if (set_type == TEXT_PROPERTY_PREPEND)
		  Fsetcar (this_cdr, list2 (val1, Fcar (this_cdr)));
		else
		  Fsetcar (this_cdr, list2 (Fcar (this_cdr), val1));
	      }
	    }
	    changed = true;
	    break;
	  }

      if (! found)
	{
	  /* Record this change in the buffer, for undo purposes.  */
	  if (BUFFERP (object))
	    {
	      record_property_change (i->position, LENGTH (i),
				      sym1, Qnil, object);
	    }
	  set_interval_plist (i, Fcons (sym1, Fcons (val1, i->plist)));
	  changed = true;
	}
    }

  return changed;
}

/* For any members of PLIST, or LIST,
   which are properties of I, remove them from I's plist.
   (If PLIST is non-nil, use that, otherwise use LIST.)
   OBJECT is the string or buffer containing I.  */

static bool
remove_properties (Lisp_Object plist, Lisp_Object list, INTERVAL i, Lisp_Object object)
{
  bool changed = false;

  /* True means tail1 is a plist, otherwise it is a list.  */
  bool use_plist = ! NILP (plist);
  Lisp_Object tail1 = use_plist ? plist : list;

  Lisp_Object current_plist = i->plist;

  /* Go through each element of LIST or PLIST.  */
  while (CONSP (tail1))
    {
      Lisp_Object sym = XCAR (tail1);

      /* First, remove the symbol if it's at the head of the list */
      while (CONSP (current_plist) && EQ (sym, XCAR (current_plist)))
	{
	  if (BUFFERP (object))
	    record_property_change (i->position, LENGTH (i),
				    sym, XCAR (XCDR (current_plist)),
				    object);

	  current_plist = XCDR (XCDR (current_plist));
	  changed = true;
	}

      /* Go through I's plist, looking for SYM.  */
      Lisp_Object tail2 = current_plist;
      while (! NILP (tail2))
	{
	  Lisp_Object this = XCDR (XCDR (tail2));
	  if (CONSP (this) && EQ (sym, XCAR (this)))
	    {
	      if (BUFFERP (object))
		record_property_change (i->position, LENGTH (i),
					sym, XCAR (XCDR (this)), object);

	      Fsetcdr (XCDR (tail2), XCDR (XCDR (this)));
	      changed = true;
	    }
	  tail2 = this;
	}

      /* Advance thru TAIL1 one way or the other.  */
      tail1 = XCDR (tail1);
      if (use_plist && CONSP (tail1))
	tail1 = XCDR (tail1);
    }

  if (changed)
    set_interval_plist (i, current_plist);
  return changed;
}

/* Returns the interval of POSITION in OBJECT.
   POSITION is BEG-based.  */

INTERVAL
interval_of (ptrdiff_t position, Lisp_Object object)
{
  register INTERVAL i;
  ptrdiff_t beg, end;

  if (NILP (object))
    XSETBUFFER (object, current_buffer);
  else if (EQ (object, Qt))
    return NULL;

  CHECK_STRING_OR_BUFFER (object);

  if (BUFFERP (object))
    {
      register struct buffer *b = XBUFFER (object);

      beg = BUF_BEGV (b);
      end = BUF_ZV (b);
      i = buffer_intervals (b);
    }
  else
    {
      beg = 0;
      end = SCHARS (object);
      i = string_intervals (object);
    }

  if (!(beg <= position && position <= end))
    args_out_of_range (make_fixnum (position), make_fixnum (position));
  if (beg == end || !i)
    return NULL;

  return find_interval (i, position);
}

/* Worker-VM parser-side syntax tables.

   `buffer-snapshot--apply-syntax-properties' can store the carried
   `syntax-table' and `syntax-multiline' values in the buffer's
   `syntax_props_' field instead of the interval tree (see WORKER_VM.md
   section 15).  The helpers below answer the text-property read API
   from that table, so Lisp sees the properties it would see if they
   were intervals.  Only the two properties the table can hold are
   diverted; every other property still comes from the tree.

   The table and non-default intervals are mutually exclusive: the fast
   path requires a buffer with no properties, and `modify_text_properties'
   drops the table before the tree changes.  Text copied out of the
   buffer (`buffer-substring') or inherited by inserted text therefore
   still does not include the table's values.  */

static int
snap_prop_slot (Lisp_Object prop)
{
  if (EQ (prop, Qsyntax_table))
    return 0;
  if (EQ (prop, Qsyntax_multiline))
    return 1;
  return -1;
}

/* Index of the last segment of TABLE whose START is <= POS, or -1 if
   POS precedes the first segment.  TABLE is a parser-side table.  */

ptrdiff_t
snap_prop_table_lookup (Lisp_Object table, ptrdiff_t pos)
{
  ptrdiff_t nseg = ASIZE (table) / 3;
  if (nseg == 0 || pos < XFIXNUM (AREF (table, 0)))
    return -1;
  ptrdiff_t lo = 0, hi = nseg;
  while (hi - lo > 1)
    {
      ptrdiff_t mid = lo + (hi - lo) / 2;
      if (XFIXNUM (AREF (table, 3 * mid)) <= pos)
	lo = mid;
      else
	hi = mid;
    }
  return lo;
}

/* The parser-side table that describes B's syntax properties, or nil.
   An indirect buffer shares its base buffer's text, so it reads the
   base's table when it has none of its own.  Tables are immutable, so
   sharing the vector is safe.  */

Lisp_Object
snap_prop_table_for_read (struct buffer *b)
{
  Lisp_Object table = b->syntax_props_;
  if (NILP (table) && b->base_buffer)
    table = b->base_buffer->syntax_props_;
  return table;
}

/* The plist of carried properties at POS in TABLE, in capture order.  */

static Lisp_Object
snap_prop_table_plist (Lisp_Object table, ptrdiff_t pos)
{
  ptrdiff_t seg = snap_prop_table_lookup (table, pos);
  if (seg < 0)
    return Qnil;
  Lisp_Object syntax = AREF (table, 3 * seg + 1);
  Lisp_Object multiline = AREF (table, 3 * seg + 2);
  Lisp_Object plist = Qnil;
  if (!NILP (multiline))
    plist = list2 (Qsyntax_multiline, multiline);
  if (!NILP (syntax))
    plist = Fcons (Qsyntax_table, Fcons (syntax, plist));
  return plist;
}

/* Return POSITION as a valid buffer position in B, or signal.  */

static ptrdiff_t
snap_prop_check_position (struct buffer *b, Lisp_Object position)
{
  EMACS_INT pos = fix_position (position);
  if (! (BUF_BEGV (b) <= pos && pos <= BUF_ZV (b)))
    args_out_of_range (position, position);
  return pos;
}

/* Return START and END as an ordered valid range in B, or signal.
   Return false for an empty range: `validate_interval_range' reports
   "no interval" for those before checking bounds, and both range
   queries return nil for them.  */

static bool
snap_prop_check_range (struct buffer *b, Lisp_Object start, Lisp_Object end,
		       ptrdiff_t *s, ptrdiff_t *e)
{
  EMACS_INT a = fix_position (start), z = fix_position (end);
  if (a > z)
    {
      EMACS_INT tmp = a;
      a = z;
      z = tmp;
    }
  if (a == z)
    {
      *s = *e = a;
      return false;
    }
  if (! (BUF_BEGV (b) <= a && z <= BUF_ZV (b)))
    args_out_of_range (start, end);
  *s = a;
  *e = z;
  return true;
}

/* `next-single-property-change' for the table's SLOT.  */

static Lisp_Object
snap_prop_next_single (struct buffer *b, Lisp_Object table,
		       Lisp_Object position, int slot, Lisp_Object limit)
{
  ptrdiff_t nseg = ASIZE (table) / 3;
  ptrdiff_t pos = snap_prop_check_position (b, position);
  ptrdiff_t stop = NILP (limit) ? BUF_ZV (b) : XFIXNUM (limit);
  ptrdiff_t seg = snap_prop_table_lookup (table, pos);
  Lisp_Object value = seg < 0 ? Qnil : AREF (table, 3 * seg + 1 + slot);

  for (ptrdiff_t j = seg + 1; j < nseg; j++)
    if (!EQ (AREF (table, 3 * j + 1 + slot), value))
      {
	ptrdiff_t change = XFIXNUM (AREF (table, 3 * j));
	if (change >= stop)
	  break;
	return make_fixnum (change);
      }
  return limit;
}

/* `previous-single-property-change' for the table's SLOT.  */

static Lisp_Object
snap_prop_previous_single (struct buffer *b, Lisp_Object table,
			   Lisp_Object position, int slot,
			   Lisp_Object limit)
{
  ptrdiff_t pos = snap_prop_check_position (b, position);
  ptrdiff_t beg = BUF_BEGV (b);
  if (pos <= beg)
    return limit;

  ptrdiff_t seg = snap_prop_table_lookup (table, pos - 1);
  if (seg < 0)
    return limit;
  Lisp_Object value = AREF (table, 3 * seg + 1 + slot);
  ptrdiff_t run = seg;
  while (run > 0
	 && EQ (AREF (table, 3 * (run - 1) + 1 + slot), value))
    run--;
  if (run == 0 && NILP (value))
    return limit;

  ptrdiff_t change = XFIXNUM (AREF (table, 3 * run));
  ptrdiff_t stop = NILP (limit) ? beg : XFIXNUM (limit);
  if (change <= stop)
    return limit;
  return make_fixnum (change);
}

/* `next-property-change' for a buffer whose properties are in a table.  */

static Lisp_Object
snap_prop_next_any (struct buffer *b, Lisp_Object table,
		    Lisp_Object position, Lisp_Object limit)
{
  ptrdiff_t nseg = ASIZE (table) / 3;
  ptrdiff_t pos = snap_prop_check_position (b, position);
  ptrdiff_t seg = snap_prop_table_lookup (table, pos);

  /* LIMIT t means "the start of the next interval", no value checks.  */
  if (EQ (limit, Qt))
    return make_fixnum (seg + 1 < nseg
			? XFIXNUM (AREF (table, 3 * (seg + 1)))
			: BUF_ZV (b));

  ptrdiff_t stop = NILP (limit) ? BUF_ZV (b) : XFIXNUM (limit);
  Lisp_Object syntax = seg < 0 ? Qnil : AREF (table, 3 * seg + 1);
  Lisp_Object multiline = seg < 0 ? Qnil : AREF (table, 3 * seg + 2);
  for (ptrdiff_t j = seg + 1; j < nseg; j++)
    if (!EQ (AREF (table, 3 * j + 1), syntax)
	|| !EQ (AREF (table, 3 * j + 2), multiline))
      {
	ptrdiff_t change = XFIXNUM (AREF (table, 3 * j));
	if (change >= stop)
	  break;
	return make_fixnum (change);
      }
  return limit;
}

/* `previous-property-change' for a buffer whose properties are in a
   table.  */

static Lisp_Object
snap_prop_previous_any (struct buffer *b, Lisp_Object table,
			Lisp_Object position, Lisp_Object limit)
{
  ptrdiff_t pos = snap_prop_check_position (b, position);
  ptrdiff_t beg = BUF_BEGV (b);
  if (pos <= beg)
    return limit;

  ptrdiff_t seg = snap_prop_table_lookup (table, pos - 1);
  if (seg < 0)
    return limit;
  Lisp_Object syntax = AREF (table, 3 * seg + 1);
  Lisp_Object multiline = AREF (table, 3 * seg + 2);
  ptrdiff_t run = seg;
  while (run > 0
	 && EQ (AREF (table, 3 * (run - 1) + 1), syntax)
	 && EQ (AREF (table, 3 * (run - 1) + 2), multiline))
    run--;
  if (run == 0 && NILP (syntax) && NILP (multiline))
    return limit;

  ptrdiff_t change = XFIXNUM (AREF (table, 3 * run));
  ptrdiff_t stop = NILP (limit) ? beg : XFIXNUM (limit);
  if (change <= stop)
    return limit;
  return make_fixnum (change);
}

/* `text-property-any' for the table's SLOT.  */

static Lisp_Object
snap_prop_text_property_any (struct buffer *b, Lisp_Object table,
			     ptrdiff_t s, ptrdiff_t e,
			     int slot, Lisp_Object value)
{
  ptrdiff_t nseg = ASIZE (table) / 3;
  if (s == e)
    return Qnil;

  ptrdiff_t seg = snap_prop_table_lookup (table, s);
  Lisp_Object at = seg < 0 ? Qnil : AREF (table, 3 * seg + 1 + slot);
  if (EQ (at, value))
    return make_fixnum (s);
  for (ptrdiff_t j = seg + 1; j < nseg; j++)
    {
      ptrdiff_t pos = XFIXNUM (AREF (table, 3 * j));
      if (pos >= e)
	break;
      if (EQ (AREF (table, 3 * j + 1 + slot), value))
	return make_fixnum (pos);
    }
  return Qnil;
}

/* `text-property-not-all' for the table's SLOT.  */

static Lisp_Object
snap_prop_text_property_not_all (struct buffer *b, Lisp_Object table,
				 ptrdiff_t s, ptrdiff_t e,
				 int slot, Lisp_Object value)
{
  ptrdiff_t nseg = ASIZE (table) / 3;
  if (s == e)
    return Qnil;

  ptrdiff_t seg = snap_prop_table_lookup (table, s);
  Lisp_Object at = seg < 0 ? Qnil : AREF (table, 3 * seg + 1 + slot);
  if (!EQ (at, value))
    return make_fixnum (s);
  for (ptrdiff_t j = seg + 1; j < nseg; j++)
    {
      ptrdiff_t pos = XFIXNUM (AREF (table, 3 * j));
      if (pos >= e)
	break;
      if (!EQ (AREF (table, 3 * j + 1 + slot), value))
	return make_fixnum (pos);
    }
  return Qnil;
}

DEFUN ("text-properties-at", Ftext_properties_at,
       Stext_properties_at, 1, 2, 0,
       doc: /* Return the list of properties of the character at POSITION in OBJECT.
If the optional second argument OBJECT is a buffer (or nil, which means
the current buffer), POSITION is a buffer position (integer or marker).

If OBJECT is a string, POSITION is a 0-based index into it.

If POSITION is at the end of OBJECT, the value is nil, but note that
buffer narrowing does not affect the value.  That is, if OBJECT is a
buffer or nil, and the buffer is narrowed and POSITION is at the end
of the narrowed buffer, the result may be non-nil.

If you want to display the text properties at point in a human-readable
form, use the `describe-text-properties' command.  */)
  (Lisp_Object position, Lisp_Object object)
{
  register INTERVAL i;

  if (NILP (object))
    XSETBUFFER (object, current_buffer);

  /* Worker-VM: read carried syntax properties from the parser-side
     table when there is one.  */
  if (BUFFERP (object))
    {
      struct buffer *b = XBUFFER (object);
      Lisp_Object table = snap_prop_table_for_read (b);
      if (!NILP (table))
	{
	  ptrdiff_t pos = snap_prop_check_position (b, position);
	  /* No character follows POSITION.  */
	  if (pos == BUF_Z (b))
	    return Qnil;
	  Lisp_Object plist = snap_prop_table_plist (table, pos);
	  /* The two representations are exclusive, but keep any interval
	     plist should that ever change.  */
	  INTERVAL root = buffer_intervals (b);
	  if (root)
	    {
	      INTERVAL at = find_interval (root, pos);
	      if (at && !NILP (at->plist))
		plist = NILP (plist)
		  ? at->plist
		  : CALLN (Fappend, plist, at->plist);
	    }
	  return plist;
	}
    }

  i = validate_interval_range (object, &position, &position, soft);
  if (!i)
    return Qnil;
  /* If POSITION is at the end of the interval,
     it means it's the end of OBJECT.
     There are no properties at the very end,
     since no character follows.  */
  if (XFIXNUM (position) == LENGTH (i) + i->position)
    return Qnil;

  return i->plist;
}

DEFUN ("get-text-property", Fget_text_property, Sget_text_property, 2, 3, 0,
       doc: /* Return the value of POSITION's property PROP, in OBJECT.
OBJECT should be a buffer or a string; if omitted or nil, it defaults
to the current buffer.

If POSITION is at the end of OBJECT, the value is nil, but note that
buffer narrowing does not affect the value.  That is, if the buffer is
narrowed and POSITION is at the end of the narrowed buffer, the result
may be non-nil.  */)
  (Lisp_Object position, Lisp_Object prop, Lisp_Object object)
{
  /* Worker-VM: answer the two carried properties from the parser-side
     table directly.  Going through `Ftext_properties_at' would build a
     fresh plist just to read one of its two entries.  */
  if (NILP (object))
    XSETBUFFER (object, current_buffer);
  if (BUFFERP (object))
    {
      struct buffer *b = XBUFFER (object);
      Lisp_Object table = snap_prop_table_for_read (b);
      int slot = snap_prop_slot (prop);
      if (!NILP (table) && slot >= 0)
	{
	  ptrdiff_t pos = snap_prop_check_position (b, position);
	  /* No character follows POSITION.  */
	  if (pos == BUF_Z (b))
	    return Qnil;
	  ptrdiff_t seg = snap_prop_table_lookup (table, pos);
	  return seg < 0 ? Qnil : AREF (table, 3 * seg + 1 + slot);
	}
    }
  return textget (Ftext_properties_at (position, object), prop);
}

/* Return the value of char's property PROP, in OBJECT at POSITION.
   OBJECT is optional and defaults to the current buffer.
   If OVERLAY is non-0, then in the case that the returned property is from
   an overlay, the overlay found is returned in *OVERLAY, otherwise nil is
   returned in *OVERLAY.
   If POSITION is at the end of OBJECT, the value is nil.
   If OBJECT is a buffer, then overlay properties are considered as well as
   text properties.
   If OBJECT is a window, then that window's buffer is used, but
   window-specific overlays are considered only if they are associated
   with OBJECT. */
Lisp_Object
get_char_property_and_overlay (Lisp_Object position, register Lisp_Object prop, Lisp_Object object, Lisp_Object *overlay)
{
  struct window *w = 0;

  EMACS_INT pos = fix_position (position);

  if (NILP (object))
    XSETBUFFER (object, current_buffer);

  if (WINDOWP (object))
    {
      CHECK_LIVE_WINDOW (object);
      w = XWINDOW (object);
      object = w->contents;
    }
  if (BUFFERP (object))
    {
      struct buffer *b = XBUFFER (object);
      struct itree_node *node;
      struct sortvec items[2];
      struct sortvec *result = NULL;
      Lisp_Object result_tem = Qnil;

      if (! (BUF_BEGV (b) <= pos
	     && pos <= BUF_ZV (b)))
	xsignal1 (Qargs_out_of_range, position);

      /* Now check the overlays in order of decreasing priority.  */
      ITREE_FOREACH (node, b->overlays, pos, pos + 1, ASCENDING)
	{
	  Lisp_Object tem = Foverlay_get (node->data, prop);
          struct sortvec *this;

	  if (NILP (tem) || node->end < pos + 1
	      || (w && ! overlay_matches_window (w, node->data)))
	    continue;

          this = (result == items ? items + 1 : items);
          make_sortvec_item (this, node->data);
          if (! result || (compare_overlays (result, this) < 0))
            {
              result = this;
              result_tem = tem;
            }
	}
      if (result)
        {
          if (overlay)
            *overlay = result->overlay;
          return result_tem;
        }
    }

  if (overlay)
    /* Indicate that the return value is not from an overlay.  */
    *overlay = Qnil;

  /* Not a buffer, or no appropriate overlay, so fall through to the
     simpler case.  */
  return Fget_text_property (make_fixnum (pos), prop, object);
}

DEFUN ("get-char-property", Fget_char_property, Sget_char_property, 2, 3, 0,
       doc: /* Return the value of POSITION's property PROP, in OBJECT.
Both overlay properties and text properties are checked.
OBJECT is optional and defaults to the current buffer.
If POSITION is at the end of OBJECT, the value is nil.
If OBJECT is a buffer, then overlay properties are considered as well as
text properties.
If OBJECT is a window, then that window's buffer is used, but window-specific
overlays are considered only if they are associated with OBJECT.  */)
  (Lisp_Object position, Lisp_Object prop, Lisp_Object object)
{
  return get_char_property_and_overlay (position, prop, object, 0);
}

DEFUN ("get-char-property-and-overlay", Fget_char_property_and_overlay,
       Sget_char_property_and_overlay, 2, 3, 0,
       doc: /* Like `get-char-property', but with extra overlay information.
The value is a cons cell.  Its car is the return value of `get-char-property'
with the same arguments--that is, the value of POSITION's property
PROP in OBJECT.  Its cdr is the overlay in which the property was
found, or nil, if it was found as a text property or not found at all.

OBJECT is optional and defaults to the current buffer.  OBJECT may be
a string, a buffer or a window.  For strings, the cdr of the return
value is always nil, since strings do not have overlays.  If OBJECT is
a window, then that window's buffer is used, but window-specific
overlays are considered only if they are associated with OBJECT.  If
POSITION is at the end of OBJECT, both car and cdr are nil.  */)
  (Lisp_Object position, Lisp_Object prop, Lisp_Object object)
{
  Lisp_Object overlay;
  Lisp_Object val
    = get_char_property_and_overlay (position, prop, object, &overlay);
  return Fcons (val, overlay);
}


DEFUN ("next-char-property-change", Fnext_char_property_change,
       Snext_char_property_change, 1, 2, 0,
       doc: /* Return the position of next text property or overlay change.
This scans characters forward in the current buffer from POSITION till
it finds a change in some text property, or the beginning or end of an
overlay, and returns the position of that.
If none is found, and LIMIT is nil or omitted, the function
returns (point-max).

If the optional second argument LIMIT is non-nil, the function doesn't
search past position LIMIT, and returns LIMIT if nothing is found
before LIMIT.  LIMIT is a no-op if it is greater than (point-max).  */)
  (Lisp_Object position, Lisp_Object limit)
{
  Lisp_Object temp;

  temp = Fnext_overlay_change (position);
  if (! NILP (limit))
    {
      CHECK_FIXNUM_COERCE_MARKER (limit);
      if (XFIXNUM (limit) < XFIXNUM (temp))
	temp = limit;
    }
  return Fnext_property_change (position, Qnil, temp);
}

DEFUN ("previous-char-property-change", Fprevious_char_property_change,
       Sprevious_char_property_change, 1, 2, 0,
       doc: /* Return the position of previous text property or overlay change.
Scans characters backward in the current buffer from POSITION till it
finds a change in some text property, or the beginning or end of an
overlay, and returns the position of that.
If none is found, and LIMIT is nil or omitted, the function
returns (point-min).

If the optional second argument LIMIT is non-nil, the function doesn't
search before position LIMIT, and returns LIMIT if nothing is found
before LIMIT.  LIMIT is a no-op if it is less than (point-min).  */)
  (Lisp_Object position, Lisp_Object limit)
{
  Lisp_Object temp;

  temp = Fprevious_overlay_change (position);
  if (! NILP (limit))
    {
      CHECK_FIXNUM_COERCE_MARKER (limit);
      if (XFIXNUM (limit) > XFIXNUM (temp))
	temp = limit;
    }
  return Fprevious_property_change (position, Qnil, temp);
}


DEFUN ("next-single-char-property-change", Fnext_single_char_property_change,
       Snext_single_char_property_change, 2, 4, 0,
       doc: /* Return the position of next text property or overlay change for a specific property.
Scans characters forward from POSITION till it finds
a change in the PROP property, then returns the position of the change.
If the optional third argument OBJECT is a buffer (or nil, which means
the current buffer), POSITION is a buffer position (integer or marker).
If OBJECT is a string, POSITION is a 0-based index into it.

In a string, scan runs to the end of the string, unless LIMIT is non-nil.
In a buffer, scan runs to end of buffer, unless LIMIT is non-nil.
If the optional fourth argument LIMIT is non-nil, don't search
past position LIMIT; return LIMIT if nothing is found before LIMIT.
However, if OBJECT is a buffer and LIMIT is beyond the end of the
buffer, this function returns `point-max', not LIMIT.

The property values are compared with `eq'.  */)
  (Lisp_Object position, Lisp_Object prop, Lisp_Object object, Lisp_Object limit)
{
  if (STRINGP (object))
    {
      position = Fnext_single_property_change (position, prop, object, limit);
      if (NILP (position))
	{
	  if (NILP (limit))
	    position = make_fixnum (SCHARS (object));
	  else
	    {
	      CHECK_FIXNUM (limit);
	      position = limit;
	    }
	}
    }
  else
    {
      Lisp_Object initial_value, value;
      specpdl_ref count = SPECPDL_INDEX ();

      if (! NILP (object))
	CHECK_BUFFER (object);

      if (BUFFERP (object) && current_buffer != XBUFFER (object))
	{
	  record_unwind_current_buffer ();
	  Fset_buffer (object);
	}

      CHECK_FIXNUM_COERCE_MARKER (position);

      initial_value = Fget_char_property (position, prop, object);

      if (NILP (limit))
	XSETFASTINT (limit, ZV);
      else
	CHECK_FIXNUM_COERCE_MARKER (limit);

      if (XFIXNUM (position) >= XFIXNUM (limit))
	{
	  position = limit;
	  if (XFIXNUM (position) > ZV)
	    XSETFASTINT (position, ZV);
	}
      else
	while (true)
	  {
	    position = Fnext_char_property_change (position, limit);
	    if (XFIXNAT (position) >= XFIXNAT (limit))
	      {
		position = limit;
		break;
	      }

	    value = Fget_char_property (position, prop, object);
	    if (!EQ (value, initial_value))
	      break;

	    if (XFIXNAT (position) >= ZV)
	      break;
	  }

      position = unbind_to (count, position);
    }

  return position;
}

DEFUN ("previous-single-char-property-change",
       Fprevious_single_char_property_change,
       Sprevious_single_char_property_change, 2, 4, 0,
       doc: /* Return the position of previous text property or overlay change for a specific property.
Scans characters backward from POSITION till it finds
a change in the PROP property, then returns the position of the change.
If the optional third argument OBJECT is a buffer (or nil, which means
the current buffer), POSITION is a buffer position (integer or marker).
If OBJECT is a string, POSITION is a 0-based index into it.

In a string, scan runs to the start of the string, unless LIMIT is non-nil.
In a buffer, if LIMIT is nil or omitted, it runs to (point-min), and the
value cannot be less than that.
If the optional fourth argument LIMIT is non-nil, don't search back past
position LIMIT; return LIMIT if nothing is found before reaching LIMIT.

The property values are compared with `eq'.
If the property is constant all the way to the start of OBJECT, return the
first valid position in OBJECT.  */)
  (Lisp_Object position, Lisp_Object prop, Lisp_Object object, Lisp_Object limit)
{
  if (STRINGP (object))
    {
      position = Fprevious_single_property_change (position, prop, object, limit);
      if (NILP (position))
	{
	  if (NILP (limit))
	    position = make_fixnum (0);
	  else
	    {
	      CHECK_FIXNUM (limit);
	      position = limit;
	    }
	}
    }
  else
    {
      specpdl_ref count = SPECPDL_INDEX ();

      if (! NILP (object))
	CHECK_BUFFER (object);

      if (BUFFERP (object) && current_buffer != XBUFFER (object))
	{
	  record_unwind_current_buffer ();
	  Fset_buffer (object);
	}

      CHECK_FIXNUM_COERCE_MARKER (position);

      if (NILP (limit))
	XSETFASTINT (limit, BEGV);
      else
	CHECK_FIXNUM_COERCE_MARKER (limit);

      if (XFIXNUM (position) <= XFIXNUM (limit))
	{
	  position = limit;
	  if (XFIXNUM (position) < BEGV)
	    XSETFASTINT (position, BEGV);
	}
      else
	{
	  Lisp_Object initial_value
	    = Fget_char_property (make_fixnum (XFIXNUM (position)
					       - (0 <= XFIXNUM (position))),
				  prop, object);

	  while (true)
	    {
	      position = Fprevious_char_property_change (position, limit);

	      if (XFIXNAT (position) <= XFIXNAT (limit))
		{
		  position = limit;
		  break;
		}
	      else
		{
		  Lisp_Object value
		    = Fget_char_property (make_fixnum (XFIXNAT (position) - 1),
					  prop, object);

		  if (!EQ (value, initial_value))
		    break;
		}
	    }
	}

      position = unbind_to (count, position);
    }

  return position;
}

DEFUN ("next-property-change", Fnext_property_change,
       Snext_property_change, 1, 3, 0,
       doc: /* Return the position of next property change.
Scans characters forward from POSITION in OBJECT till it finds
a change in some text property, then returns the position of the change.
If the optional second argument OBJECT is a buffer (or nil, which means
the current buffer), POSITION is a buffer position (integer or marker).
If OBJECT is a string, POSITION is a 0-based index into it.
Return nil if LIMIT is nil or omitted, and the property is constant all
the way to the end of OBJECT; if the value is non-nil, it is a position
greater than POSITION, never equal.

If the optional third argument LIMIT is non-nil, don't search
past position LIMIT; return LIMIT if nothing is found before LIMIT.  */)
  (Lisp_Object position, Lisp_Object object, Lisp_Object limit)
{
  register INTERVAL i, next;

  if (NILP (object))
    XSETBUFFER (object, current_buffer);

  if (!NILP (limit) && !EQ (limit, Qt))
    CHECK_FIXNUM_COERCE_MARKER (limit);

  if (BUFFERP (object))
    {
      struct buffer *b = XBUFFER (object);
      Lisp_Object table = snap_prop_table_for_read (b);
      if (!NILP (table))
	return snap_prop_next_any (b, table, position, limit);
    }

  i = validate_interval_range (object, &position, &position, soft);

  /* If LIMIT is t, return start of next interval--don't
     bother checking further intervals.  */
  if (EQ (limit, Qt))
    {
      if (!i)
	next = i;
      else
	next = next_interval (i);

      if (!next)
	XSETFASTINT (position, (STRINGP (object)
				? SCHARS (object)
				: BUF_ZV (XBUFFER (object))));
      else
	XSETFASTINT (position, next->position);
      return position;
    }

  if (!i)
    return limit;

  next = next_interval (i);

  while (next && intervals_equal (i, next)
	 && (NILP (limit) || next->position < XFIXNUM (limit)))
    next = next_interval (next);

  if (!next
      || (next->position
	  >= (FIXNUMP (limit)
	      ? XFIXNUM (limit)
	      : (STRINGP (object)
		 ? SCHARS (object)
		 : BUF_ZV (XBUFFER (object))))))
    return limit;
  else
    return make_fixnum (next->position);
}

DEFUN ("next-single-property-change", Fnext_single_property_change,
       Snext_single_property_change, 2, 4, 0,
       doc: /* Return the position of next property change for a specific property.
Scans characters forward from POSITION till it finds
a change in the PROP property, then returns the position of the change.
If the optional third argument OBJECT is a buffer (or nil, which means
the current buffer), POSITION is a buffer position (integer or marker).
If OBJECT is a string, POSITION is a 0-based index into it.
The property values are compared with `eq'.
Return nil if LIMIT is nil or omitted, and the property is constant all
the way to the end of OBJECT; if the value is non-nil, it is a position
greater than POSITION, never equal.

If the optional fourth argument LIMIT is non-nil, don't search
past position LIMIT; return LIMIT if nothing is found before LIMIT.  */)
  (Lisp_Object position, Lisp_Object prop, Lisp_Object object, Lisp_Object limit)
{
  register INTERVAL i, next;
  register Lisp_Object here_val;

  if (NILP (object))
    XSETBUFFER (object, current_buffer);

  if (!NILP (limit))
    CHECK_FIXNUM_COERCE_MARKER (limit);

  if (BUFFERP (object))
    {
      struct buffer *b = XBUFFER (object);
      Lisp_Object table = snap_prop_table_for_read (b);
      int slot = snap_prop_slot (prop);
      if (!NILP (table) && slot >= 0)
	return snap_prop_next_single (b, table, position, slot, limit);
    }

  i = validate_interval_range (object, &position, &position, soft);
  if (!i)
    return limit;

  here_val = textget (i->plist, prop);
  next = next_interval (i);
  while (next
	 && EQ (here_val, textget (next->plist, prop))
	 && (NILP (limit) || next->position < XFIXNUM (limit)))
    next = next_interval (next);

  if (!next
      || (next->position
	  >= (FIXNUMP (limit)
	      ? XFIXNUM (limit)
	      : (STRINGP (object)
		 ? SCHARS (object)
		 : BUF_ZV (XBUFFER (object))))))
    return limit;
  else
    return make_fixnum (next->position);
}

DEFUN ("previous-property-change", Fprevious_property_change,
       Sprevious_property_change, 1, 3, 0,
       doc: /* Return the position of previous property change.
Scans characters backwards from POSITION in OBJECT till it finds
a change in some text property, then returns the position of the change.
If the optional second argument OBJECT is a buffer (or nil, which means
the current buffer), POSITION is a buffer position (integer or marker).
If OBJECT is a string, POSITION is a 0-based index into it.
Return nil if LIMIT is nil or omitted, and the property is constant all
the way to the start of OBJECT; if the value is non-nil, it is a position
less than POSITION, never equal.

If the optional third argument LIMIT is non-nil, don't search
back past position LIMIT; return LIMIT if nothing is found until LIMIT.  */)
  (Lisp_Object position, Lisp_Object object, Lisp_Object limit)
{
  register INTERVAL i, previous;

  if (NILP (object))
    XSETBUFFER (object, current_buffer);

  if (!NILP (limit))
    CHECK_FIXNUM_COERCE_MARKER (limit);

  if (BUFFERP (object))
    {
      struct buffer *b = XBUFFER (object);
      Lisp_Object table = snap_prop_table_for_read (b);
      if (!NILP (table))
	return snap_prop_previous_any (b, table, position, limit);
    }

  i = validate_interval_range (object, &position, &position, soft);
  if (!i)
    return limit;

  /* Start with the interval containing the char before point.  */
  if (i->position == XFIXNAT (position))
    i = previous_interval (i);

  previous = previous_interval (i);
  while (previous && intervals_equal (previous, i)
	 && (NILP (limit)
	     || (previous->position + LENGTH (previous) > XFIXNUM (limit))))
    previous = previous_interval (previous);

  if (!previous
      || (previous->position + LENGTH (previous)
	  <= (FIXNUMP (limit)
	      ? XFIXNUM (limit)
	      : (STRINGP (object) ? 0 : BUF_BEGV (XBUFFER (object))))))
    return limit;
  else
    return make_fixnum (previous->position + LENGTH (previous));
}

DEFUN ("previous-single-property-change", Fprevious_single_property_change,
       Sprevious_single_property_change, 2, 4, 0,
       doc: /* Return the position of previous property change for a specific property.
Scans characters backward from POSITION till it finds
a change in the PROP property, then returns the position of the change.
If the optional third argument OBJECT is a buffer (or nil, which means
the current buffer), POSITION is a buffer position (integer or marker).
If OBJECT is a string, POSITION is a 0-based index into it.
The property values are compared with `eq'.
Return nil if LIMIT is nil or omitted, and the property is constant all
the way to the start of OBJECT; if the value is non-nil, it is a position
less than POSITION, never equal.

If the optional fourth argument LIMIT is non-nil, don't search
back past position LIMIT; return LIMIT if nothing is found until LIMIT.  */)
  (Lisp_Object position, Lisp_Object prop, Lisp_Object object, Lisp_Object limit)
{
  register INTERVAL i, previous;
  register Lisp_Object here_val;

  if (NILP (object))
    XSETBUFFER (object, current_buffer);

  if (!NILP (limit))
    CHECK_FIXNUM_COERCE_MARKER (limit);

  if (BUFFERP (object))
    {
      struct buffer *b = XBUFFER (object);
      Lisp_Object table = snap_prop_table_for_read (b);
      int slot = snap_prop_slot (prop);
      if (!NILP (table) && slot >= 0)
	return snap_prop_previous_single (b, table, position, slot, limit);
    }

  i = validate_interval_range (object, &position, &position, soft);

  /* Start with the interval containing the char before point.  */
  if (i && i->position == XFIXNAT (position))
    i = previous_interval (i);

  if (!i)
    return limit;

  here_val = textget (i->plist, prop);
  previous = previous_interval (i);
  while (previous
	 && EQ (here_val, textget (previous->plist, prop))
	 && (NILP (limit)
	     || (previous->position + LENGTH (previous) > XFIXNUM (limit))))
    previous = previous_interval (previous);

  if (!previous
      || (previous->position + LENGTH (previous)
	  <= (FIXNUMP (limit)
	      ? XFIXNUM (limit)
	      : (STRINGP (object) ? 0 : BUF_BEGV (XBUFFER (object))))))
    return limit;
  else
    return make_fixnum (previous->position + LENGTH (previous));
}

/* Used by add-text-properties and add-face-text-property. */

static Lisp_Object
add_text_properties_1 (Lisp_Object start, Lisp_Object end,
		       Lisp_Object properties, Lisp_Object object,
		       enum property_set_type set_type,
		       bool destructive, bool hooks) {
  /* Ensure we run the modification hooks for the right buffer,
     without switching buffers twice (bug 36190).  FIXME: Switching
     buffers is slow and often unnecessary.  */
  if (BUFFERP (object) && XBUFFER (object) != current_buffer)
    {
      specpdl_ref count = SPECPDL_INDEX ();
      record_unwind_current_buffer ();
      set_buffer_internal (XBUFFER (object));
      return unbind_to (count, add_text_properties_1 (start, end, properties,
						      object, set_type,
						      destructive, hooks));
    }

  INTERVAL i, unchanged;
  ptrdiff_t s, len;
  bool modified = false;
  bool first_time = true;

  properties = validate_plist (properties);
  if (NILP (properties))
    return Qnil;

  if (NILP (object))
    XSETBUFFER (object, current_buffer);

 retry:
  i = validate_interval_range (object, &start, &end, hard);
  if (!i)
    return Qnil;

  s = XFIXNUM (start);
  len = XFIXNUM (end) - s;

  /* If this interval already has the properties, we can skip it.  */
  if (interval_has_all_properties (properties, i))
    {
      ptrdiff_t got = LENGTH (i) - (s - i->position);

      do
	{
	  if (got >= len)
	    return Qnil;
	  len -= got;
	  i = next_interval (i);
	  got = LENGTH (i);
	}
      while (interval_has_all_properties (properties, i));
    }
  else if (i->position != s)
    {
      /* If we're not starting on an interval boundary, we have to
	 split this interval.  */
      unchanged = i;
      i = split_interval_right (unchanged, s - unchanged->position);
      copy_properties (unchanged, i);
    }

  if (hooks && BUFFERP (object) && first_time)
    {
      ptrdiff_t prev_total_length = TOTAL_LENGTH (i);
      ptrdiff_t prev_pos = i->position;

      modify_text_properties (object, start, end);
      /* If someone called us recursively as a side effect of
	 modify_text_properties, and changed the intervals behind our back
	 (could happen if lock_file, called by prepare_to_modify_buffer,
	 triggers redisplay, and that calls add-text-properties again
	 in the same buffer), we cannot continue with I, because its
	 data changed.  So we restart the interval analysis anew.  */
      if (TOTAL_LENGTH (i) != prev_total_length
	  || i->position != prev_pos)
	{
	  first_time = false;
	  goto retry;
	}
    }

  /* We are at the beginning of interval I, with LEN chars to scan.  */
  for (;;)
    {
      eassert (i != 0);

      if (LENGTH (i) >= len)
	{
	  if (interval_has_all_properties (properties, i))
	    {
	      if (hooks && BUFFERP (object))
		signal_after_change (XFIXNUM (start), XFIXNUM (end) - XFIXNUM (start),
				     XFIXNUM (end) - XFIXNUM (start));

	      eassert (modified);
	      return Qt;
	    }

	  if (LENGTH (i) == len)
	    {
	      add_properties (properties, i, object, set_type, destructive);
	      if (hooks && BUFFERP (object))
		signal_after_change (XFIXNUM (start), XFIXNUM (end) - XFIXNUM (start),
				     XFIXNUM (end) - XFIXNUM (start));
	      return Qt;
	    }

	  /* i doesn't have the properties, and goes past the change limit */
	  unchanged = i;
	  i = split_interval_left (unchanged, len);
	  copy_properties (unchanged, i);
	  add_properties (properties, i, object, set_type, destructive);
	  if (hooks && BUFFERP (object))
	    signal_after_change (XFIXNUM (start), XFIXNUM (end) - XFIXNUM (start),
				 XFIXNUM (end) - XFIXNUM (start));
	  return Qt;
	}

      len -= LENGTH (i);
      modified |= add_properties (properties, i, object, set_type, destructive);
      i = next_interval (i);
    }
}

/* Callers note, this can GC when OBJECT is a buffer (or nil).  */

DEFUN ("add-text-properties", Fadd_text_properties,
       Sadd_text_properties, 3, 4, 0,
       doc: /* Add properties to the text from START to END.
The third argument PROPERTIES is a property list
specifying the property values to add.  If the optional fourth argument
OBJECT is a buffer (or nil, which means the current buffer),
START and END are buffer positions (integers or markers).
If OBJECT is a string, START and END are 0-based indices into it.
Return t if any property value actually changed, nil otherwise.  */)
  (Lisp_Object start, Lisp_Object end, Lisp_Object properties,
   Lisp_Object object)
{
  return add_text_properties_1 (start, end, properties, object,
				TEXT_PROPERTY_REPLACE, true, true);
}

/* Worker-VM v2.0: bulk syntax-property transfer.
   Carrying `syntax-table' and `syntax-multiline' across a snapshot with
   `get-text-property'/`next-single-property-change' costs one Lisp call
   per interval, and applying them with one `add-text-properties' call
   per interval also runs the modification hooks once per interval.  The
   two subrs below walk the interval tree directly instead: capture emits
   a vector of [START END PROPERTY VALUE] entries, and apply writes them
   all under a single hook invocation.  See WORKER_VM.md.  */

static Lisp_Object snap_prop_table_to_vector (Lisp_Object, ptrdiff_t);

DEFUN ("buffer-snapshot--syntax-properties",
       Fbuffer_snapshot__syntax_properties,
       Sbuffer_snapshot__syntax_properties, 0, 1, 0,
       doc: /* Return BUFFER's syntax text properties as an unpacked vector.
BUFFER defaults to the current buffer.  Each element is a four-element
vector [START END PROPERTY VALUE] for a `syntax-table' or
`syntax-multiline' property, in buffer order.  The result is always a
vector, empty when the buffer has no such properties.

This is the raw form consumed by `buffer-snapshot--apply-syntax-properties'.  */)
  (Lisp_Object buffer)
{
  struct buffer *b = decode_buffer (buffer);
  Lisp_Object table = snap_prop_table_for_read (b);
  if (!NILP (table))
    return snap_prop_table_to_vector (table, BUF_Z (b));
  INTERVAL root = buffer_intervals (b);
  /* `next_interval' walks in-order successors, so start at the leftmost
     interval rather than at the tree root.  */
  INTERVAL first = root ? find_interval (root, BUF_BEG (b)) : NULL;
  Lisp_Object props[2] = { Qsyntax_table, Qsyntax_multiline };
  Lisp_Object last_value[2] = { Qunbound, Qunbound };
  ptrdiff_t last_end[2] = { -1, -1 };
  ptrdiff_t n = 0;

  /* Coalesce adjacent intervals that share the same value for one
     property, matching what `next-single-property-change' would walk.  */
  for (INTERVAL p = first; p; p = next_interval (p))
    {
      for (int j = 0; j < 2; j++)
	{
	  Lisp_Object value = property_value (p->plist, props[j]);
	  /* A nil value reads back as absent, so the original Lisp
	     walker skipped it; keep that behaviour.  */
	  if (!EQ (value, Qunbound) && !NILP (value))
	    {
	      if (!(EQ (value, last_value[j]) && p->position == last_end[j]))
		n++;
	      last_value[j] = value;
	      last_end[j] = p->position + LENGTH (p);
	    }
	}
    }

  Lisp_Object vec = make_uninit_vector (n);
  ptrdiff_t k = 0;
  ptrdiff_t prev_index[2] = { -1, -1 };
  for (int j = 0; j < 2; j++)
    {
      last_value[j] = Qunbound;
      last_end[j] = -1;
    }
  for (INTERVAL p = first; p; p = next_interval (p))
    {
      Lisp_Object start = make_fixnum (p->position);
      Lisp_Object end = make_fixnum (p->position + LENGTH (p));
      for (int j = 0; j < 2; j++)
	{
	  Lisp_Object value = property_value (p->plist, props[j]);
	  if (EQ (value, Qunbound) || NILP (value))
	    continue;
	  if (prev_index[j] >= 0 && EQ (value, last_value[j])
	      && p->position == last_end[j])
	    ASET (AREF (vec, prev_index[j]), 1, end);
	  else
	    {
	      Lisp_Object entry = make_uninit_vector (4);
	      ASET (entry, 0, start);
	      ASET (entry, 1, end);
	      ASET (entry, 2, props[j]);
	      ASET (entry, 3, value);
	      ASET (vec, k, entry);
	      prev_index[j] = k++;
	    }
	  last_value[j] = value;
	  last_end[j] = p->position + LENGTH (p);
	}
    }
  return vec;
}

/* Fast path for `buffer-snapshot--apply-syntax-properties'.

   When the target buffer has no properties yet -- the snapshot
   consumer's case -- the captured entries describe the whole result, so
   instead of running one `find_interval' and two rebalancing interval
   splits per entry, sweep the entries into elementary segments and
   store them in a flat vector that the syntax parser reads directly.
   No intervals and no plists are allocated; see `syntax_props_' in
   buffer.h and the lookup in syntax.c.  */

struct snap_prop_entry
{
  ptrdiff_t start, end;
  ptrdiff_t index;		/* Index into the input vector.  */
  unsigned char slot;		/* 0 = syntax-table, 1 = syntax-multiline.  */
};

struct snap_prop_segment
{
  ptrdiff_t start, end;
  ptrdiff_t entry[2];		/* Sorted entry index, or -1.  */
};

static int
snap_prop_entry_cmp (const void *pa, const void *pb)
{
  const struct snap_prop_entry *a = pa, *b = pb;
  if (a->start != b->start)
    return a->start < b->start ? -1 : 1;
  return a->slot - b->slot;
}

/* True if B's interval tree is a single default interval spanning the
   whole buffer (or missing), i.e. no text properties are set.  */
static bool
buffer_has_only_default_interval (struct buffer *b)
{
  INTERVAL root = buffer_intervals (b);
  ptrdiff_t beg = BUF_BEG (b), end = BUF_Z (b);
  return (!root
	  || (ONLY_INTERVAL_P (root)
	      && NILP (root->plist)
	      && root->position == beg
	      && LENGTH (root) == end - beg
	      && !root->write_protect && !root->visible
	      && !root->front_sticky && !root->rear_sticky));
}

/* Turn the sorted ENTRIES into the segments of a fresh interval tree.
   Return the segment count, or -1 if a property overlaps itself, in
   which case the caller must use the slow path.  */
static ptrdiff_t
snap_prop_build_segments (const struct snap_prop_entry *entries, ptrdiff_t n,
			  ptrdiff_t beg, ptrdiff_t end,
			  struct snap_prop_segment *segs)
{
  ptrdiff_t nsegs = 0, idx = 0, pos = beg;
  ptrdiff_t cur[2] = { -1, -1 };

  while (pos < end)
    {
      for (int s = 0; s < 2; s++)
	if (cur[s] >= 0 && entries[cur[s]].end <= pos)
	  cur[s] = -1;
      while (idx < n && entries[idx].start == pos)
	{
	  int s = entries[idx].slot;
	  if (cur[s] >= 0)
	    return -1;
	  cur[s] = idx++;
	}
      if (idx < n && entries[idx].start < pos)
	return -1;
      ptrdiff_t next = end;
      if (idx < n)
	next = min (next, entries[idx].start);
      for (int s = 0; s < 2; s++)
	if (cur[s] >= 0)
	  next = min (next, entries[cur[s]].end);
      if (next <= pos)
	return -1;
      if (nsegs > 0 && segs[nsegs - 1].entry[0] == cur[0]
	  && segs[nsegs - 1].entry[1] == cur[1])
	segs[nsegs - 1].end = next;
      else
	{
	  if (nsegs > 0 && segs[nsegs - 1].end != pos)
	    return -1;
	  segs[nsegs].start = pos;
	  segs[nsegs].end = next;
	  segs[nsegs].entry[0] = cur[0];
	  segs[nsegs].entry[1] = cur[1];
	  nsegs++;
	}
      pos = next;
    }

  return nsegs > 0 && segs[nsegs - 1].end == end ? nsegs : -1;
}

/* Build the flat parser-side table for SEGS:
   [START TABLE MULTILINE ...], one triple per segment.  Values are read
   back from PROPERTIES so that the collector keeps the strings, conses
   and syntax tables they point to alive while the vector is built.  */

static Lisp_Object
snap_prop_build_table (const struct snap_prop_segment *segs, ptrdiff_t nsegs,
		       const struct snap_prop_entry *entries,
		       Lisp_Object properties, ptrdiff_t every,
		       ptrdiff_t *count)
{
  Lisp_Object table = make_vector (3 * nsegs, Qnil);
  for (ptrdiff_t i = 0; i < nsegs; i++)
    {
      ASET (table, 3 * i, make_fixnum (segs[i].start));
      for (int s = 0; s < 2; s++)
	if (segs[i].entry[s] >= 0)
	  {
	    Lisp_Object vec = AREF (properties,
				    entries[segs[i].entry[s]].index);
	    ASET (table, 3 * i + 1 + s, AREF (vec, 3));
	  }
      if (every > 0 && ++*count % every == 0)
	Fthread_yield ();
    }
  return table;
}

/* Expand a parser-side table back to the [START END PROPERTY VALUE]
   vectors that capture produces, coalescing adjacent equal runs.  */

static Lisp_Object
snap_prop_table_to_vector (Lisp_Object table, ptrdiff_t z)
{
  ptrdiff_t nseg = ASIZE (table) / 3;
  Lisp_Object props[2] = { Qsyntax_table, Qsyntax_multiline };
  Lisp_Object last_value[2] = { Qunbound, Qunbound };
  ptrdiff_t last_end[2] = { -1, -1 };
  ptrdiff_t n = 0;

  for (ptrdiff_t i = 0; i < nseg; i++)
    {
      ptrdiff_t end = (i + 1 < nseg
		       ? XFIXNUM (AREF (table, 3 * (i + 1)))
		       : z);
      for (int j = 0; j < 2; j++)
	{
	  Lisp_Object value = AREF (table, 3 * i + 1 + j);
	  if (NILP (value))
	    continue;
	  if (!(EQ (value, last_value[j])
		&& last_end[j] == XFIXNUM (AREF (table, 3 * i))))
	    n++;
	  last_value[j] = value;
	  last_end[j] = end;
	}
    }

  Lisp_Object vec = make_uninit_vector (n);
  ptrdiff_t k = 0;
  ptrdiff_t prev_index[2] = { -1, -1 };
  for (int j = 0; j < 2; j++)
    {
      last_value[j] = Qunbound;
      last_end[j] = -1;
    }
  for (ptrdiff_t i = 0; i < nseg; i++)
    {
      Lisp_Object start = AREF (table, 3 * i);
      ptrdiff_t start_i = XFIXNUM (start);
      ptrdiff_t end_i = (i + 1 < nseg
			 ? XFIXNUM (AREF (table, 3 * (i + 1)))
			 : z);
      Lisp_Object end = make_fixnum (end_i);
      for (int j = 0; j < 2; j++)
	{
	  Lisp_Object value = AREF (table, 3 * i + 1 + j);
	  if (NILP (value))
	    continue;
	  if (prev_index[j] >= 0 && EQ (value, last_value[j])
	      && start_i == last_end[j])
	    ASET (AREF (vec, prev_index[j]), 1, end);
	  else
	    {
	      Lisp_Object entry = make_uninit_vector (4);
	      ASET (entry, 0, start);
	      ASET (entry, 1, end);
	      ASET (entry, 2, props[j]);
	      ASET (entry, 3, value);
	      ASET (vec, k, entry);
	      prev_index[j] = k++;
	    }
	  last_value[j] = value;
	  last_end[j] = end_i;
	}
    }
  return vec;
}

/* Build a parser-side table that describes B's syntax properties,
   directly from the interval tree.  Segment I covers START to the start
   of segment I+1; the last one implicitly covers to BUF_Z.  Return nil
   when no interval carries a non-nil syntax value.  */

static Lisp_Object
snap_prop_table_from_intervals (struct buffer *b)
{
  INTERVAL root = buffer_intervals (b);
  ptrdiff_t beg = BUF_BEG (b);
  if (!root)
    return Qnil;
  INTERVAL first = find_interval (root, beg);
  Lisp_Object props[2] = { Qsyntax_table, Qsyntax_multiline };
  /* Intervals tile the buffer, but keep a leading nil segment if the
     first one somehow starts after BEG.  */
  bool lead = first && first->position > beg;
  ptrdiff_t nseg = lead ? 1 : 0;
  bool any = false;
  Lisp_Object prev[2] = { Qnil, Qnil };

  for (INTERVAL p = first; p; p = next_interval (p))
    {
      Lisp_Object v[2];
      bool diff = nseg == 0;
      for (int j = 0; j < 2; j++)
	{
	  v[j] = property_value (p->plist, props[j]);
	  if (EQ (v[j], Qunbound) || NILP (v[j]))
	    v[j] = Qnil;
	  else
	    any = true;
	  if (!EQ (v[j], prev[j]))
	    diff = true;
	}
      if (diff)
	{
	  nseg++;
	  prev[0] = v[0];
	  prev[1] = v[1];
	}
    }
  if (!any || nseg == 0)
    return Qnil;

  Lisp_Object table = make_vector (3 * nseg, Qnil);
  ptrdiff_t k = 0;
  if (lead)
    {
      ASET (table, 0, make_fixnum (beg));
      k = 1;
    }
  prev[0] = prev[1] = Qnil;
  for (INTERVAL p = first; p; p = next_interval (p))
    {
      Lisp_Object v[2];
      bool diff = k == 0;
      for (int j = 0; j < 2; j++)
	{
	  v[j] = property_value (p->plist, props[j]);
	  if (EQ (v[j], Qunbound) || NILP (v[j]))
	    v[j] = Qnil;
	  if (!EQ (v[j], prev[j]))
	    diff = true;
	}
      if (diff)
	{
	  ASET (table, 3 * k, make_fixnum (p->position));
	  ASET (table, 3 * k + 1, v[0]);
	  ASET (table, 3 * k + 2, v[1]);
	  k++;
	  prev[0] = v[0];
	  prev[1] = v[1];
	}
    }
  eassert (k == nseg);
  return table;
}

/* A compact binary wire for the parser-side table.  See the two DEFUNs
   below.  The printed form in syntax.el is readable but large and slow;
   this form encodes the shapes syntax propertization actually produces.
   Format, little endian:

     "WVB1" | u32 nseg | u32 ndict
     ndict value encodings
     nseg * (varint start-delta, varint value-index, varint multiline-index)

   A value encoding starts with one tag byte: 0 nil, 1 t, 2 fixnum
   (zigzag varint), 3 cons (car then cdr).  Other objects are refused;
   the in-process table form carries them without any encoding.  */

#define SNAP_WIRE_MAX_DEPTH 16

static ptrdiff_t
snap_wire_varint_size (uintmax_t v)
{
  ptrdiff_t n = 1;
  while (v >= 0x80)
    {
      v >>= 7;
      n++;
    }
  return n;
}

static unsigned char *
snap_wire_put_varint (unsigned char *p, uintmax_t v)
{
  while (v >= 0x80)
    {
      *p++ = (unsigned char) ((v & 0x7f) | 0x80);
      v >>= 7;
    }
  *p++ = (unsigned char) v;
  return p;
}

static uintmax_t
snap_wire_get_varint (const unsigned char **pp, const unsigned char *end)
{
  uintmax_t v = 0;
  int shift = 0;
  while (*pp < end && shift <= 63)
    {
      unsigned char b = *(*pp)++;
      /* A 64-bit varint has at most ten bytes; the tenth may only carry
	 the one remaining bit.  Refuse silently truncated values.  */
      if (shift == 63 && b > 1)
	error ("Malformed binary syntax wire");
      v |= (uintmax_t) (b & 0x7f) << shift;
      if (!(b & 0x80))
	return v;
      shift += 7;
    }
  error ("Malformed binary syntax wire");
}

static uintmax_t
snap_wire_zigzag (intmax_t v)
{
  return v < 0 ? (uintmax_t) (-(v + 1)) * 2 + 1 : (uintmax_t) v * 2;
}

static intmax_t
snap_wire_unzigzag (uintmax_t u)
{
  return (u & 1) ? -(intmax_t) (u / 2) - 1 : (intmax_t) (u / 2);
}

static void
snap_wire_check_depth (int depth)
{
  if (depth >= SNAP_WIRE_MAX_DEPTH)
    error ("Syntax property value is too deeply nested");
}

static ptrdiff_t
snap_wire_value_size (Lisp_Object v, int depth)
{
  if (NILP (v) || EQ (v, Qt))
    return 1;
  if (FIXNUMP (v))
    return 1 + snap_wire_varint_size (snap_wire_zigzag (XFIXNUM (v)));
  if (CONSP (v))
    {
      snap_wire_check_depth (depth);
      return 1 + snap_wire_value_size (XCAR (v), depth + 1)
	+ snap_wire_value_size (XCDR (v), depth + 1);
    }
  error ("Syntax property value cannot cross a binary wire");
}

static unsigned char *
snap_wire_put_value (unsigned char *p, Lisp_Object v, int depth)
{
  if (NILP (v))
    *p++ = 0;
  else if (EQ (v, Qt))
    *p++ = 1;
  else if (FIXNUMP (v))
    {
      *p++ = 2;
      p = snap_wire_put_varint (p, snap_wire_zigzag (XFIXNUM (v)));
    }
  else if (CONSP (v))
    {
      snap_wire_check_depth (depth);
      *p++ = 3;
      p = snap_wire_put_value (p, XCAR (v), depth + 1);
      p = snap_wire_put_value (p, XCDR (v), depth + 1);
    }
  else
    error ("Syntax property value cannot cross a binary wire");
  return p;
}

static Lisp_Object
snap_wire_get_value (const unsigned char **pp, const unsigned char *end,
		     int depth)
{
  if (*pp >= end)
    error ("Malformed binary syntax wire");
  snap_wire_check_depth (depth);
  unsigned char tag = *(*pp)++;
  switch (tag)
    {
    case 0:
      return Qnil;
    case 1:
      return Qt;
    case 2:
      {
	uintmax_t u = snap_wire_get_varint (pp, end);
	intmax_t n = snap_wire_unzigzag (u);
	if (n < MOST_NEGATIVE_FIXNUM || n > MOST_POSITIVE_FIXNUM)
	  error ("Malformed binary syntax wire");
	return make_fixnum (n);
      }
    case 3:
      {
	Lisp_Object car = snap_wire_get_value (pp, end, depth + 1);
	Lisp_Object cdr = snap_wire_get_value (pp, end, depth + 1);
	return Fcons (car, cdr);
      }
    default:
      error ("Malformed binary syntax wire");
    }
}

/* Return the dictionary index of V in DICT, adding it if new.  Values
   are compared with EQ first; conses that are not EQ use Fequal, so the
   two `(4)' objects that separate `string-to-syntax' calls produce
   share one dictionary entry.

   DICT is a Lisp vector, not a C array, because Fequal can run GC.  With
   MPS the collector may move objects, and a C array is not scanned, so
   holding Lisp_Objects there would leave stale pointers after a move.  */

static ptrdiff_t
snap_wire_dict_index (Lisp_Object dict, ptrdiff_t *ndict, Lisp_Object v)
{
  for (ptrdiff_t i = 0; i < *ndict; i++)
    {
      Lisp_Object d = AREF (dict, i);
      if (EQ (d, v))
	return i;
      /* Equal conses must have equal cars; checking that first avoids
	 most of the Fequal calls when the values are the usual
	 (SYNTAX-CODE . MATCHING-CHAR) descriptors.  */
      if (CONSP (v) && CONSP (d)
	  && EQ (XCAR (d), XCAR (v)) && !NILP (Fequal (d, v)))
	return i;
    }
  ASET (dict, *ndict, v);
  return (*ndict)++;
}

static unsigned char *
snap_wire_put_u32 (unsigned char *p, uint32_t v)
{
  p[0] = (unsigned char) v;
  p[1] = (unsigned char) (v >> 8);
  p[2] = (unsigned char) (v >> 16);
  p[3] = (unsigned char) (v >> 24);
  return p + 4;
}

static uint32_t
snap_wire_get_u32 (const unsigned char **pp, const unsigned char *end)
{
  if (end - *pp < 4)
    error ("Malformed binary syntax wire");
  const unsigned char *p = *pp;
  uint32_t v = ((uint32_t) p[0] | ((uint32_t) p[1] << 8)
		| ((uint32_t) p[2] << 16) | ((uint32_t) p[3] << 24));
  *pp = p + 4;
  return v;
}

DEFUN ("buffer-snapshot--encode-syntax-table",
       Fbuffer_snapshot__encode_syntax_table,
       Sbuffer_snapshot__encode_syntax_table, 1, 1, 0,
       doc: /* Return TABLE as a compact binary wire string.
TABLE is a parser-side vector [START TABLE MULTILINE ...], as returned
by `buffer-snapshot--syntax-table', or nil.  A worker in another process
can pass the result's bytes to `buffer-snapshot--decode-syntax-table'.

The format stores each distinct value once and delta-encodes the
segment starts, so the wire is far smaller than the printed form.  It
accepts nil, t, fixnums, and conses of those, which are the shapes
`syntax-propertize' produces; any other value signals, because the
in-process table form can carry it without encoding.  */)
  (Lisp_Object table)
{
  if (!NILP (table))
    {
      CHECK_VECTOR (table);
      if (ASIZE (table) % 3 != 0)
	error ("Malformed syntax property table");
    }
  ptrdiff_t nseg = NILP (table) ? 0 : ASIZE (table) / 3;

  if (nseg == 0)
    {
      Lisp_Object wire = make_uninit_string (12);
      unsigned char *p = SDATA (wire);
      memcpy (p, "WVB1", 4);
      p = snap_wire_put_u32 (p + 4, 0);
      snap_wire_put_u32 (p, 0);
      return wire;
    }

  if (nseg > UINT32_MAX)
    error ("Syntax property table is too large to encode");

  ptrdiff_t prev = -1;
  for (ptrdiff_t i = 0; i < nseg; i++)
    {
      Lisp_Object start = AREF (table, 3 * i);
      if (!FIXNUMP (start))
	error ("Malformed syntax property table");
      ptrdiff_t pos = XFIXNUM (start);
      if (pos < 0 || pos <= prev)
	error ("Malformed syntax property table");
      prev = pos;
    }

  /* The dictionary holds Lisp values, so it must be GC-scanned.  The
     per-segment index arrays only hold integers and can stay on the C
     heap; the unwind handlers free them if encoding signals.  */
  Lisp_Object dict = make_vector (2 * nseg, Qnil);
  ptrdiff_t *tidx = xnmalloc (nseg, sizeof *tidx);
  specpdl_ref count = SPECPDL_INDEX ();
  record_unwind_protect_ptr (xfree, tidx);
  ptrdiff_t *midx = xnmalloc (nseg, sizeof *midx);
  record_unwind_protect_ptr (xfree, midx);

  ptrdiff_t ndict = 0;
  for (ptrdiff_t i = 0; i < nseg; i++)
    {
      tidx[i] = snap_wire_dict_index (dict, &ndict,
				      AREF (table, 3 * i + 1));
      midx[i] = snap_wire_dict_index (dict, &ndict,
				      AREF (table, 3 * i + 2));
    }
  if (ndict > UINT32_MAX)
    error ("Syntax property table has too many distinct values");

  ptrdiff_t dict_bytes = 0;
  for (ptrdiff_t i = 0; i < ndict; i++)
    dict_bytes += snap_wire_value_size (AREF (dict, i), 0);

  ptrdiff_t seg_bytes = 0;
  prev = 0;
  for (ptrdiff_t i = 0; i < nseg; i++)
    {
      ptrdiff_t pos = XFIXNUM (AREF (table, 3 * i));
      uintmax_t delta = i == 0 ? (uintmax_t) pos : (uintmax_t) (pos - prev);
      seg_bytes += snap_wire_varint_size (delta)
	+ snap_wire_varint_size ((uintmax_t) tidx[i])
	+ snap_wire_varint_size ((uintmax_t) midx[i]);
      prev = pos;
    }

  ptrdiff_t total = 12 + dict_bytes + seg_bytes;
  Lisp_Object wire = make_uninit_string (total);
  unsigned char *p = SDATA (wire);
  memcpy (p, "WVB1", 4);
  p = snap_wire_put_u32 (p + 4, (uint32_t) nseg);
  p = snap_wire_put_u32 (p, (uint32_t) ndict);
  for (ptrdiff_t i = 0; i < ndict; i++)
    p = snap_wire_put_value (p, AREF (dict, i), 0);
  prev = 0;
  for (ptrdiff_t i = 0; i < nseg; i++)
    {
      ptrdiff_t pos = XFIXNUM (AREF (table, 3 * i));
      uintmax_t delta = i == 0 ? (uintmax_t) pos : (uintmax_t) (pos - prev);
      p = snap_wire_put_varint (p, delta);
      p = snap_wire_put_varint (p, (uintmax_t) tidx[i]);
      p = snap_wire_put_varint (p, (uintmax_t) midx[i]);
      prev = pos;
    }
  eassert (p == SDATA (wire) + total);

  unbind_to (count, Qnil);
  return wire;
}

DEFUN ("buffer-snapshot--decode-syntax-table",
       Fbuffer_snapshot__decode_syntax_table,
       Sbuffer_snapshot__decode_syntax_table, 1, 1, 0,
       doc: /* Decode WIRE, a binary parser-side table, and return the vector.
Signal an error when WIRE is not a well-formed "WVB1" carrier.  A wire
with no segments decodes to nil.  */)
  (Lisp_Object wire)
{
  CHECK_STRING (wire);
  ptrdiff_t len = SBYTES (wire);
  /* Decoding conses, and a GC while doing so can move the Lisp string
     and invalidate an SDATA pointer.  Work from a private byte copy.  */
  unsigned char *buf = xmalloc (len ? len : 1);
  memcpy (buf, SDATA (wire), len);
  specpdl_ref count = SPECPDL_INDEX ();
  record_unwind_protect_ptr (xfree, buf);

  const unsigned char *p = buf;
  const unsigned char *end = buf + len;
  if (end - p < 12 || memcmp (p, "WVB1", 4) != 0)
    error ("Malformed binary syntax wire");
  p += 4;
  uint32_t nseg = snap_wire_get_u32 (&p, end);
  uint32_t ndict = snap_wire_get_u32 (&p, end);
  /* Each segment needs three varints of at least one byte, and each
     dictionary value needs at least one tag byte.  Rejecting an
     impossible count here keeps the allocations that follow bounded by
     the actual wire length.  */
  if ((uintmax_t) nseg > (uintmax_t) (end - p) / 3
      || (uintmax_t) ndict > (uintmax_t) (end - p))
    error ("Malformed binary syntax wire");

  Lisp_Object dict = make_vector (ndict, Qnil);
  for (uint32_t i = 0; i < ndict; i++)
    ASET (dict, i, snap_wire_get_value (&p, end, 0));

  if (nseg == 0)
    {
      if (p != end)
	error ("Malformed binary syntax wire");
      unbind_to (count, Qnil);
      return Qnil;
    }

  Lisp_Object table = make_vector ((ptrdiff_t) nseg * 3, Qnil);
  uintmax_t prev = 0;
  for (uint32_t i = 0; i < nseg; i++)
    {
      uintmax_t delta = snap_wire_get_varint (&p, end);
      /* Starts must be strictly increasing and fit both a buffer
	 position and an Emacs fixnum; check before adding so a wrapped
	 unsigned sum cannot slip through.  */
      if ((i > 0 && delta == 0)
	  || delta > (uintmax_t) PTRDIFF_MAX - prev
	  || prev + delta > (uintmax_t) MOST_POSITIVE_FIXNUM)
	error ("Malformed binary syntax wire");
      uintmax_t start = prev + delta;
      uintmax_t ti = snap_wire_get_varint (&p, end);
      uintmax_t mi = snap_wire_get_varint (&p, end);
      if (ti >= ndict || mi >= ndict)
	error ("Malformed binary syntax wire");
      ASET (table, 3 * i, make_fixnum ((ptrdiff_t) start));
      ASET (table, 3 * i + 1, AREF (dict, ti));
      ASET (table, 3 * i + 2, AREF (dict, mi));
      prev = start;
    }
  if (p != end)
    error ("Malformed binary syntax wire");
  unbind_to (count, Qnil);
  return table;
}

DEFUN ("buffer-snapshot--syntax-table",
       Fbuffer_snapshot__syntax_table,
       Sbuffer_snapshot__syntax_table, 0, 1, 0,
       doc: /* Return BUFFER's syntax properties as a parser-side table.
BUFFER defaults to the current buffer.  The value is either nil or a
vector [START TABLE MULTILINE ...]; segment I covers START to the START
of segment I+1, and the last segment covers to the end of the buffer.
It is the same representation that the syntax parser reads directly
when the vector is installed in a buffer, so it is cheaper to hand to
`buffer-snapshot--apply-syntax-table' than to unpack into entries first.

When BUFFER already has such a table, including through its base
buffer if it is indirect, that vector is returned as is.  */)
  (Lisp_Object buffer)
{
  struct buffer *b = decode_buffer (buffer);
  Lisp_Object table = snap_prop_table_for_read (b);
  if (!NILP (table))
    return table;
  return snap_prop_table_from_intervals (b);
}

DEFUN ("buffer-snapshot--apply-syntax-properties",
       Fbuffer_snapshot__apply_syntax_properties,
       Sbuffer_snapshot__apply_syntax_properties, 1, 3, 0,
       doc: /* Apply carried syntax properties to the current buffer.
PROPERTIES is a vector of [START END PROPERTY VALUE] entries, as
returned by `buffer-snapshot--syntax-properties'.  The current buffer
must hold the snapshot text at the same positions.

Unlike one `add-text-properties' call per entry, this runs the buffer's
modification hooks once for the whole batch.  When the buffer has no
properties yet, the entries are stored in a compact parser-side table
that the syntax parser reads directly; a buffer that already carries
properties is updated range by range.  In the first case no undo
records are made and no interval or plist is allocated, because
snapshots are consumed in private buffers.  When YIELD-EVERY is a
positive integer, yield after that many entries, so a worker holding
the global lock does not starve the main VM.

NO-FAST disables the parser-side table; it exists to benchmark the two
strategies against each other.  */)
  (Lisp_Object properties, Lisp_Object yield_every, Lisp_Object no_fast)
{
  if (NILP (properties))
    return Qnil;
  CHECK_VECTOR (properties);
  ptrdiff_t n = ASIZE (properties);
  if (n == 0)
    return Qnil;
  ptrdiff_t every = FIXNUMP (yield_every) ? XFIXNUM (yield_every) : 0;
  bool try_fast = NILP (no_fast);

  ptrdiff_t beg = BUF_BEG (current_buffer);
  ptrdiff_t end = BUF_Z (current_buffer);
  ptrdiff_t low = end;
  ptrdiff_t high = beg;
  bool plain = true;
  struct snap_prop_entry *entries = xnmalloc (n, sizeof *entries);
  struct snap_prop_segment *segs = NULL;
  ptrdiff_t nentries = 0;
  ptrdiff_t nsegs = -1;
  bool pristine = (try_fast && current_buffer->base_buffer == NULL
		   && buffer_has_only_default_interval (current_buffer));
  /* The before-change hooks can signal, so free the temporaries on any
     non-local exit.  `unbind_to' below discards these when the function
     completes normally.  */
  specpdl_ref specpdl_count = SPECPDL_INDEX ();
  record_unwind_protect_ptr (xfree, entries);

  for (ptrdiff_t k = 0; k < n; k++)
    {
      Lisp_Object entry = AREF (properties, k);
      if (!VECTORP (entry) || ASIZE (entry) != 4
	  || !FIXNUMP (AREF (entry, 0)) || !FIXNUMP (AREF (entry, 1)))
	error ("Malformed syntax property entry");
      ptrdiff_t start = XFIXNUM (AREF (entry, 0));
      ptrdiff_t stop = XFIXNUM (AREF (entry, 1));
      if (start < beg || start > stop || stop > end)
	args_out_of_range (AREF (entry, 0), AREF (entry, 1));
      low = min (low, start);
      high = max (high, stop);
      if (start == stop)
	continue;
      int slot = snap_prop_slot (AREF (entry, 2));
      if (slot < 0)
	{
	  plain = false;
	  slot = 0;
	}
      entries[nentries].start = start;
      entries[nentries].end = stop;
      entries[nentries].index = k;
      entries[nentries].slot = slot;
      nentries++;
    }

  if (pristine && plain && nentries > 0)
    {
      /* Capture and table export both emit entries in (start, slot)
	 order (see `buffer-snapshot--syntax-properties'), so the sort
	 is only needed for a hand-built vector.  Checking is O(n) and
	 cheaper than sorting on the hot path.  */
      bool sorted = true;
      for (ptrdiff_t k = 1; k < nentries; k++)
	if (snap_prop_entry_cmp (&entries[k - 1], &entries[k]) > 0)
	  {
	    sorted = false;
	    break;
	  }
      if (!sorted)
	qsort (entries, nentries, sizeof *entries, snap_prop_entry_cmp);
      segs = xnmalloc (2 * nentries + 1, sizeof *segs);
      record_unwind_protect_ptr (xfree, segs);
      nsegs = snap_prop_build_segments (entries, nentries, beg, end, segs);
    }

  /* Record and announce the batch once, as add-text-properties would
     do for each range.  */
  modify_text_properties (Fcurrent_buffer (), make_fixnum (low),
			  make_fixnum (high));

  /* Fast path: the buffer still has no properties, so the carried
     entries describe the result exactly.  Recheck after the
     before-change hooks, which are allowed to change the buffer.  */
  if (nsegs > 0 && current_buffer->base_buffer == NULL
      && BUF_BEG (current_buffer) == beg
      && BUF_Z (current_buffer) == end
      && buffer_has_only_default_interval (current_buffer))
    {
      ptrdiff_t count = 0;
      Lisp_Object table = snap_prop_build_table (segs, nsegs, entries,
						 properties, every, &count);
      current_buffer->syntax_props_ = table;
      unbind_to (specpdl_count, Qnil);
      signal_after_change (low, high - low, high - low);
      return Qt;
    }

  unbind_to (specpdl_count, Qnil);

  /* A buffer that cannot use the parser-side table must not keep a
     stale one: the interval path below is what the parser will read.
     An indirect buffer shares its base's text, so clear both.  */
  snap_prop_drop_table (current_buffer);

  for (ptrdiff_t k = 0; k < n; k++)
    {
      Lisp_Object entry = AREF (properties, k);
      AUTO_LIST2 (plist, AREF (entry, 2), AREF (entry, 3));
      add_text_properties_1 (AREF (entry, 0), AREF (entry, 1),
			     plist, Qnil, TEXT_PROPERTY_REPLACE, true, false);
      if (every > 0 && (k + 1) % every == 0)
	Fthread_yield ();
    }

  signal_after_change (low, high - low, high - low);
  return Qt;
}

DEFUN ("buffer-snapshot--apply-syntax-table",
       Fbuffer_snapshot__apply_syntax_table,
       Sbuffer_snapshot__apply_syntax_table, 1, 2, 0,
       doc: /* Install TABLE, a parser-side syntax table, in the current buffer.
TABLE is a vector [START TABLE MULTILINE ...], as returned by
`buffer-snapshot--syntax-table'.  The current buffer must hold the
same text, at the same positions, and must not have been given any text
property yet; otherwise TABLE is expanded into entries and applied
range by range, exactly like `buffer-snapshot--apply-syntax-properties'.

On the fast path the vector itself is installed, with no per-entry
allocation, so a table produced by the main VM can be consumed without
being rebuilt.  Tables are immutable, so the producer and the consumer
may share one vector.

YIELD-EVERY is passed through to the fallback; it is not used when the
table is installed directly.  */)
  (Lisp_Object table, Lisp_Object yield_every)
{
  if (NILP (table))
    return Qnil;
  CHECK_VECTOR (table);
  ptrdiff_t size = ASIZE (table);
  if (size == 0 || size % 3 != 0)
    error ("Malformed syntax property table");
  ptrdiff_t nseg = size / 3;
  ptrdiff_t beg = BUF_BEG (current_buffer);
  ptrdiff_t end = BUF_Z (current_buffer);
  ptrdiff_t prev = -1;
  ptrdiff_t low = end, high = beg;

  for (ptrdiff_t i = 0; i < nseg; i++)
    {
      Lisp_Object start = AREF (table, 3 * i);
      if (!FIXNUMP (start))
	error ("Malformed syntax property table");
      ptrdiff_t pos = XFIXNUM (start);
      if (pos < beg || pos > end || (i > 0 && pos <= prev))
	error ("Malformed syntax property table");
      prev = pos;
      if (!NILP (AREF (table, 3 * i + 1))
	  || !NILP (AREF (table, 3 * i + 2)))
	{
	  ptrdiff_t stop = (i + 1 < nseg
			    ? XFIXNUM (AREF (table, 3 * (i + 1)))
			    : end);
	  low = min (low, pos);
	  high = max (high, stop);
	}
    }

  /* No carried value: nothing to install and nothing to announce,
     matching the entries path with an empty vector.  */
  if (low >= high)
    return Qnil;

  if (current_buffer->base_buffer != NULL
      || !buffer_has_only_default_interval (current_buffer))
    return Fbuffer_snapshot__apply_syntax_properties
      (snap_prop_table_to_vector (table, end), yield_every, Qnil);

  /* Record and announce the batch once, as the entries path does.  */
  modify_text_properties (Fcurrent_buffer (), make_fixnum (low),
			  make_fixnum (high));

  /* Recheck after the before-change hooks.  The table only describes
     the text it was captured from, and only while the interval tree is
     still the default one.  */
  if (current_buffer->base_buffer == NULL
      && BUF_BEG (current_buffer) == beg
      && BUF_Z (current_buffer) == end
      && buffer_has_only_default_interval (current_buffer))
    {
      current_buffer->syntax_props_ = table;
      signal_after_change (low, high - low, high - low);
      return Qt;
    }

  return Fbuffer_snapshot__apply_syntax_properties
    (snap_prop_table_to_vector (table, end), yield_every, Qnil);
}

/* Callers note, this can GC when OBJECT is a buffer (or nil).  */

DEFUN ("put-text-property", Fput_text_property,
       Sput_text_property, 4, 5, 0,
       doc: /* Set one property of the text from START to END.
The third and fourth arguments PROPERTY and VALUE
specify the property to add.
If the optional fifth argument OBJECT is a buffer (or nil, which means
the current buffer), START and END are buffer positions (integers or
markers).  If OBJECT is a string, START and END are 0-based indices into it.  */)
  (Lisp_Object start, Lisp_Object end, Lisp_Object property,
   Lisp_Object value, Lisp_Object object)
{
  AUTO_LIST2 (properties, property, value);
  Fadd_text_properties (start, end, properties, object);
  return Qnil;
}

DEFUN ("set-text-properties", Fset_text_properties,
       Sset_text_properties, 3, 4, 0,
       doc: /* Completely replace properties of text from START to END.
The third argument PROPERTIES is the new property list.
If the optional fourth argument OBJECT is a buffer (or nil, which means
the current buffer), START and END are buffer positions (integers or
markers).  If OBJECT is a string, START and END are 0-based indices into it.
If PROPERTIES is nil, the effect is to remove all properties from
the designated part of OBJECT.  */)
  (Lisp_Object start, Lisp_Object end, Lisp_Object properties, Lisp_Object object)
{
  return set_text_properties (start, end, properties, object, Qt);
}


DEFUN ("add-face-text-property", Fadd_face_text_property,
       Sadd_face_text_property, 3, 5, 0,
       doc: /* Add the face property to the text from START to END.
FACE specifies the face to add.  It should be a valid value of the
`face' property (typically a face name or a plist of face attributes
and values).

If any text in the region already has a non-nil `face' property, those
face(s) are retained.  This is done by setting the `face' property to
a list of faces, with FACE as the first element (by default) and the
pre-existing faces as the remaining elements.

If optional fourth argument APPEND is non-nil, append FACE to the end
of the face list instead.

If optional fifth argument OBJECT is a buffer (or nil, which means the
current buffer), START and END are buffer positions (integers or
markers).  If OBJECT is a string, START and END are 0-based indices
into it.  */)
  (Lisp_Object start, Lisp_Object end, Lisp_Object face,
   Lisp_Object append, Lisp_Object object)
{
  AUTO_LIST2 (properties, Qface, face);
  add_text_properties_1 (start, end, properties, object,
			 (NILP (append)
			  ? TEXT_PROPERTY_PREPEND
			  : TEXT_PROPERTY_APPEND),
			 false, true);
  return Qnil;
}

/* Replace properties of text from START to END with new list of
   properties PROPERTIES.  OBJECT is the buffer or string containing
   the text.  OBJECT nil means use the current buffer.
   COHERENT_CHANGE_P nil means this is being called as an internal
   subroutine, rather than as a change primitive with checking of
   read-only, invoking change hooks, etc..  Value is nil if the
   function _detected_ that it did not replace any properties, non-nil
   otherwise.  */

Lisp_Object
set_text_properties (Lisp_Object start, Lisp_Object end, Lisp_Object properties,
		     Lisp_Object object, Lisp_Object coherent_change_p)
{
  /* Ensure we run the modification hooks for the right buffer,
     without switching buffers twice (bug 36190).  FIXME: Switching
     buffers is slow and often unnecessary.  */
  if (BUFFERP (object) && XBUFFER (object) != current_buffer)
    {
      specpdl_ref count = SPECPDL_INDEX ();
      record_unwind_current_buffer ();
      set_buffer_internal (XBUFFER (object));
      return unbind_to (count,
			set_text_properties (start, end, properties,
					     object, coherent_change_p));
    }

  INTERVAL i;
  bool first_time = true;

  properties = validate_plist (properties);

  if (NILP (object))
    XSETBUFFER (object, current_buffer);

  /* A carried table is not in the interval tree, so the scans below
     would not see the values a `set-text-properties' is replacing or
     removing and could return without dropping the table.  Drop it
     first, as any property edit does.  */
  if (BUFFERP (object))
    snap_prop_drop_table (XBUFFER (object));

  /* If we want no properties for a whole string,
     get rid of its intervals.  */
  if (NILP (properties) && STRINGP (object)
      && BASE_EQ (start, make_fixnum (0))
      && BASE_EQ (end, make_fixnum (SCHARS (object))))
    {
      if (!string_intervals (object))
	return Qnil;

      set_string_intervals (object, NULL);
      return Qt;
    }

 retry:
  i = validate_interval_range (object, &start, &end, soft);

  if (!i)
    {
      /* If buffer has no properties, and we want none, return now.  */
      if (NILP (properties))
	return Qnil;

      i = validate_interval_range (object, &start, &end, hard);
      /* This can return if start == end.  */
      if (!i)
	return Qnil;
    }

  if (BUFFERP (object) && !NILP (coherent_change_p) && first_time)
    {
      ptrdiff_t prev_length = LENGTH (i);
      ptrdiff_t prev_pos = i->position;

      modify_text_properties (object, start, end);
      /* If someone called us recursively as a side effect of
	 modify_text_properties, and changed the intervals behind our
	 back, we cannot continue with I, because its data changed.
	 So we restart the interval analysis anew.  */
      if (LENGTH (i) != prev_length || i->position != prev_pos)
	{
	  first_time = false;
	  goto retry;
	}
    }

  set_text_properties_1 (start, end, properties, object, i);

  if (BUFFERP (object) && !NILP (coherent_change_p))
    signal_after_change (XFIXNUM (start), XFIXNUM (end) - XFIXNUM (start),
			 XFIXNUM (end) - XFIXNUM (start));
  return Qt;
}

/* Replace properties of text from START to END with new list of
   properties PROPERTIES.  OBJECT is the buffer or string containing
   the text.  This does not obey any hooks.
   I is the interval that START is located in.  */

void
set_text_properties_1 (Lisp_Object start, Lisp_Object end,
		       Lisp_Object properties, Lisp_Object object, INTERVAL i)
{
  /* Ensure we run the modification hooks for the right buffer,
     without switching buffers twice (bug 36190).  FIXME: Switching
     buffers is slow and often unnecessary.  */
  if (BUFFERP (object) && XBUFFER (object) != current_buffer)
    {
      specpdl_ref count = SPECPDL_INDEX ();
      record_unwind_current_buffer ();
      set_buffer_internal (XBUFFER (object));

      set_text_properties_1 (start, end, properties, object, i);
      unbind_to (count, Qnil);
      return;
    }

  INTERVAL prev_changed = NULL;
  ptrdiff_t s = XFIXNUM (start);
  ptrdiff_t len = XFIXNUM (end) - s;

  if (len == 0)
    return;
  eassert (0 < len);

  eassert (i);

  if (i->position != s)
    {
      INTERVAL unchanged = i;
      i = split_interval_right (unchanged, s - unchanged->position);

      if (LENGTH (i) > len)
	{
	  copy_properties (unchanged, i);
	  i = split_interval_left (i, len);
	  set_properties (properties, i, object);
	  return;
	}

      set_properties (properties, i, object);

      if (LENGTH (i) == len)
	return;

      prev_changed = i;
      len -= LENGTH (i);
      i = next_interval (i);
    }

  /* We are starting at the beginning of an interval I.  LEN is positive.  */
  do
    {
      eassert (i != 0);

      if (LENGTH (i) >= len)
	{
	  if (LENGTH (i) > len)
	    i = split_interval_left (i, len);

	  /* We have to call set_properties even if we are going to
	     merge the intervals, so as to make the undo records
	     and cause redisplay to happen.  */
	  set_properties (properties, i, object);
	  if (prev_changed)
	    merge_interval_left (i);
	  return;
	}

      len -= LENGTH (i);

      /* We have to call set_properties even if we are going to
	 merge the intervals, so as to make the undo records
	 and cause redisplay to happen.  */
      set_properties (properties, i, object);
      if (!prev_changed)
	prev_changed = i;
      else
	prev_changed = i = merge_interval_left (i);

      i = next_interval (i);
    }
  while (len > 0);
}

DEFUN ("remove-text-properties", Fremove_text_properties,
       Sremove_text_properties, 3, 4, 0,
       doc: /* Remove some properties from text from START to END.
The third argument PROPERTIES is a property list
whose property names specify the properties to remove.
\(The values stored in PROPERTIES are ignored.)
If the optional fourth argument OBJECT is a buffer (or nil, which means
the current buffer), START and END are buffer positions (integers or
markers).  If OBJECT is a string, START and END are 0-based indices into it.
Return t if any property was actually removed, nil otherwise.

Use `set-text-properties' if you want to remove all text properties.  */)
  (Lisp_Object start, Lisp_Object end, Lisp_Object properties, Lisp_Object object)
{
  /* Ensure we run the modification hooks for the right buffer,
     without switching buffers twice (bug 36190).  FIXME: Switching
     buffers is slow and often unnecessary.  */
  if (BUFFERP (object) && XBUFFER (object) != current_buffer)
    {
      specpdl_ref count = SPECPDL_INDEX ();
      record_unwind_current_buffer ();
      set_buffer_internal (XBUFFER (object));
      return unbind_to (count,
			Fremove_text_properties (start, end, properties,
						 object));
    }

  INTERVAL i, unchanged;
  ptrdiff_t s, len;
  bool modified = false;
  bool first_time = true;

  if (NILP (object))
    XSETBUFFER (object, current_buffer);

  /* The carried table is not in the interval tree: without dropping it
     first, the "no properties on this interval" scan below would not see
     the values being removed and would return without changing it.  */
  if (BUFFERP (object))
    snap_prop_drop_table (XBUFFER (object));

 retry:
  i = validate_interval_range (object, &start, &end, soft);
  if (!i)
    return Qnil;

  s = XFIXNUM (start);
  len = XFIXNUM (end) - s;

  /* If there are no properties on this entire interval, return.  */
  if (! interval_has_some_properties (properties, i))
    {
      ptrdiff_t got = LENGTH (i) - (s - i->position);

      do
	{
	  if (got >= len)
	    return Qnil;
	  len -= got;
	  i = next_interval (i);
	  got = LENGTH (i);
	}
      while (! interval_has_some_properties (properties, i));
    }
  /* Split away the beginning of this interval; what we don't
     want to modify.  */
  else if (i->position != s)
    {
      unchanged = i;
      i = split_interval_right (unchanged, s - unchanged->position);
      copy_properties (unchanged, i);
    }

  if (BUFFERP (object) && first_time)
    {
      ptrdiff_t prev_total_length = TOTAL_LENGTH (i);
      ptrdiff_t prev_pos = i->position;

      modify_text_properties (object, start, end);
      /* If someone called us recursively as a side effect of
	 modify_text_properties, and changed the intervals behind our back
	 (could happen if lock_file, called by prepare_to_modify_buffer,
	 triggers redisplay, and that calls add-text-properties again
	 in the same buffer), we cannot continue with I, because its
	 data changed.  So we restart the interval analysis anew.  */
      if (TOTAL_LENGTH (i) != prev_total_length
	  || i->position != prev_pos)
	{
	  first_time = false;
	  goto retry;
	}
    }

  /* We are at the beginning of an interval, with len to scan */
  for (;;)
    {
      eassert (i != 0);

      if (LENGTH (i) >= len)
	{
	  if (! interval_has_some_properties (properties, i))
	    {
	      eassert (modified);
	      if (BUFFERP (object))
		signal_after_change (XFIXNUM (start), XFIXNUM (end) - XFIXNUM (start),
				     XFIXNUM (end) - XFIXNUM (start));
	      return Qt;
	    }

	  if (LENGTH (i) == len)
	    {
	      remove_properties (properties, Qnil, i, object);
	      if (BUFFERP (object))
		signal_after_change (XFIXNUM (start), XFIXNUM (end) - XFIXNUM (start),
				     XFIXNUM (end) - XFIXNUM (start));
	      return Qt;
	    }

	  /* i has the properties, and goes past the change limit */
	  unchanged = i;
	  i = split_interval_left (i, len);
	  copy_properties (unchanged, i);
	  remove_properties (properties, Qnil, i, object);
	  if (BUFFERP (object))
	    signal_after_change (XFIXNUM (start), XFIXNUM (end) - XFIXNUM (start),
				 XFIXNUM (end) - XFIXNUM (start));
	  return Qt;
	}

      len -= LENGTH (i);
      modified |= remove_properties (properties, Qnil, i, object);
      i = next_interval (i);
    }
}

DEFUN ("remove-list-of-text-properties", Fremove_list_of_text_properties,
       Sremove_list_of_text_properties, 3, 4, 0,
       doc: /* Remove some properties from text from START to END.
The third argument LIST-OF-PROPERTIES is a list of property names to remove.
If the optional fourth argument OBJECT is a buffer (or nil, which means
the current buffer), START and END are buffer positions (integers or
markers).  If OBJECT is a string, START and END are 0-based indices into it.
Return t if any property was actually removed, nil otherwise.  */)
  (Lisp_Object start, Lisp_Object end, Lisp_Object list_of_properties, Lisp_Object object)
{
  /* Ensure we run the modification hooks for the right buffer,
     without switching buffers twice (bug 36190).  FIXME: Switching
     buffers is slow and often unnecessary.  */
  if (BUFFERP (object) && XBUFFER (object) != current_buffer)
    {
      specpdl_ref count = SPECPDL_INDEX ();
      record_unwind_current_buffer ();
      set_buffer_internal (XBUFFER (object));
      return unbind_to (count,
			Fremove_list_of_text_properties (start, end,
							 list_of_properties,
							 object));
    }

  INTERVAL i, unchanged;
  ptrdiff_t s, len;
  bool modified = false;
  Lisp_Object properties;
  properties = list_of_properties;

  if (NILP (object))
    XSETBUFFER (object, current_buffer);

  /* The carried table is not in the interval tree: without dropping it
     first, the "no properties on this interval" scan below would not see
     the values being removed and would return without changing it.  */
  if (BUFFERP (object))
    snap_prop_drop_table (XBUFFER (object));

  i = validate_interval_range (object, &start, &end, soft);
  if (!i)
    return Qnil;

  s = XFIXNUM (start);
  len = XFIXNUM (end) - s;

  /* If there are no properties on the interval, return.  */
  if (! interval_has_some_properties_list (properties, i))
    {
      ptrdiff_t got = LENGTH (i) - (s - i->position);

      do
	{
	  if (got >= len)
	    return Qnil;
	  len -= got;
	  i = next_interval (i);
	  got = LENGTH (i);
	}
      while (! interval_has_some_properties_list (properties, i));
    }
  /* Split away the beginning of this interval; what we don't
     want to modify.  */
  else if (i->position != s)
    {
      unchanged = i;
      i = split_interval_right (unchanged, s - unchanged->position);
      copy_properties (unchanged, i);
    }

  /* We are at the beginning of an interval, with len to scan.
     The flag MODIFIED records if changes have been made.
     When object is a buffer, we must call modify_text_properties
     before changes are made and signal_after_change when we are done.
     Call modify_text_properties before calling remove_properties if !MODIFIED,
     and call signal_after_change before returning if MODIFIED. */
  for (;;)
    {
      eassert (i != 0);

      if (LENGTH (i) >= len)
	{
	  if (! interval_has_some_properties_list (properties, i))
	    {
	      if (modified)
		{
		  if (BUFFERP (object))
		    signal_after_change (XFIXNUM (start),
					 XFIXNUM (end) - XFIXNUM (start),
					 XFIXNUM (end) - XFIXNUM (start));
		  return Qt;
		}
	      else
		return Qnil;
	    }
	  else if (LENGTH (i) == len)
	    {
	      if (!modified && BUFFERP (object))
		modify_text_properties (object, start, end);
	      remove_properties (Qnil, properties, i, object);
	      if (BUFFERP (object))
		signal_after_change (XFIXNUM (start), XFIXNUM (end) - XFIXNUM (start),
				     XFIXNUM (end) - XFIXNUM (start));
	      return Qt;
	    }
	  else
	    { /* i has the properties, and goes past the change limit.  */
	      unchanged = i;
	      i = split_interval_left (i, len);
	      copy_properties (unchanged, i);
	      if (!modified && BUFFERP (object))
		modify_text_properties (object, start, end);
	      remove_properties (Qnil, properties, i, object);
	      if (BUFFERP (object))
		signal_after_change (XFIXNUM (start), XFIXNUM (end) - XFIXNUM (start),
				     XFIXNUM (end) - XFIXNUM (start));
	      return Qt;
	    }
	}
      if (interval_has_some_properties_list (properties, i))
	{
	  if (!modified && BUFFERP (object))
	    modify_text_properties (object, start, end);
	  remove_properties (Qnil, properties, i, object);
	  modified = true;
	}
      len -= LENGTH (i);
      i = next_interval (i);
      if (!i)
        {
          if (modified)
            {
              if (BUFFERP (object))
                signal_after_change (XFIXNUM (start),
                                     XFIXNUM (end) - XFIXNUM (start),
                                     XFIXNUM (end) - XFIXNUM (start));
              return Qt;
            }
          else
            return Qnil;
        }
    }
}

DEFUN ("text-property-any", Ftext_property_any,
       Stext_property_any, 4, 5, 0,
       doc: /* Check text from START to END for property PROPERTY equaling VALUE.
If so, return the position of the first character whose property PROPERTY
is `eq' to VALUE.  Otherwise return nil.
If the optional fifth argument OBJECT is a buffer (or nil, which means
the current buffer), START and END are buffer positions (integers or
markers).  If OBJECT is a string, START and END are 0-based indices into it.  */)
  (Lisp_Object start, Lisp_Object end, Lisp_Object property, Lisp_Object value, Lisp_Object object)
{
  register INTERVAL i;
  register ptrdiff_t e, pos;

  if (NILP (object))
    XSETBUFFER (object, current_buffer);
  if (BUFFERP (object))
    {
      struct buffer *b = XBUFFER (object);
      Lisp_Object table = snap_prop_table_for_read (b);
      int slot = snap_prop_slot (property);
      if (!NILP (table) && slot >= 0)
	{
	  ptrdiff_t s, e;
	  if (!snap_prop_check_range (b, start, end, &s, &e))
	    return Qnil;
	  return snap_prop_text_property_any (b, table, s, e, slot, value);
	}
    }
  i = validate_interval_range (object, &start, &end, soft);
  if (!i)
    return (!NILP (value) || EQ (start, end) ? Qnil : start);
  e = XFIXNUM (end);

  while (i)
    {
      if (i->position >= e)
	break;
      if (EQ (textget (i->plist, property), value))
	{
	  pos = i->position;
	  if (pos < XFIXNUM (start))
	    pos = XFIXNUM (start);
	  return make_fixnum (pos);
	}
      i = next_interval (i);
    }
  return Qnil;
}

DEFUN ("text-property-not-all", Ftext_property_not_all,
       Stext_property_not_all, 4, 5, 0,
       doc: /* Check text from START to END for property PROPERTY not equaling VALUE.
If so, return the position of the first character whose property PROPERTY
is not `eq' to VALUE.  Otherwise, return nil.
If the optional fifth argument OBJECT is a buffer (or nil, which means
the current buffer), START and END are buffer positions (integers or
markers).  If OBJECT is a string, START and END are 0-based indices into it.  */)
  (Lisp_Object start, Lisp_Object end, Lisp_Object property, Lisp_Object value, Lisp_Object object)
{
  register INTERVAL i;
  register ptrdiff_t s, e;

  if (NILP (object))
    XSETBUFFER (object, current_buffer);
  if (BUFFERP (object))
    {
      struct buffer *b = XBUFFER (object);
      Lisp_Object table = snap_prop_table_for_read (b);
      int slot = snap_prop_slot (property);
      if (!NILP (table) && slot >= 0)
	{
	  ptrdiff_t s, e;
	  if (!snap_prop_check_range (b, start, end, &s, &e))
	    return Qnil;
	  return snap_prop_text_property_not_all (b, table, s, e, slot,
						  value);
	}
    }
  i = validate_interval_range (object, &start, &end, soft);
  if (!i)
    return (NILP (value) || EQ (start, end)) ? Qnil : start;
  s = XFIXNUM (start);
  e = XFIXNUM (end);

  while (i)
    {
      if (i->position >= e)
	break;
      if (! EQ (textget (i->plist, property), value))
	{
	  if (i->position > s)
	    s = i->position;
	  return make_fixnum (s);
	}
      i = next_interval (i);
    }
  return Qnil;
}


/* Return the direction from which the text-property PROP would be
   inherited by any new text inserted at POS: 1 if it would be
   inherited from the char after POS, -1 if it would be inherited from
   the char before POS, and 0 if from neither.
   BUFFER can be either a buffer or nil (meaning current buffer).  */

int
text_property_stickiness (Lisp_Object prop, Lisp_Object pos, Lisp_Object buffer)
{
  bool ignore_previous_character;
  Lisp_Object prev_pos = make_fixnum (XFIXNUM (pos) - 1);
  Lisp_Object front_sticky;
  bool is_rear_sticky = true, is_front_sticky = false; /* defaults */
  Lisp_Object defalt = Fassq (prop, Vtext_property_default_nonsticky);

  if (NILP (buffer))
    XSETBUFFER (buffer, current_buffer);

  ignore_previous_character = XFIXNUM (pos) <= BUF_BEGV (XBUFFER (buffer));

  if (ignore_previous_character || (CONSP (defalt) && !NILP (XCDR (defalt))))
    is_rear_sticky = false;
  else
    {
      Lisp_Object rear_non_sticky
	= Fget_text_property (prev_pos, Qrear_nonsticky, buffer);

      if (!NILP (CONSP (rear_non_sticky)
		 ? Fmemq (prop, rear_non_sticky)
		 : rear_non_sticky))
	/* PROP is rear-non-sticky.  */
	is_rear_sticky = false;
    }

  /* Consider following character.  */
  /* This signals an arg-out-of-range error if pos is outside the
     buffer's accessible range.  */
  front_sticky = Fget_text_property (pos, Qfront_sticky, buffer);

  if (EQ (front_sticky, Qt)
      || (CONSP (front_sticky)
	  && !NILP (Fmemq (prop, front_sticky))))
    /* PROP is inherited from after.  */
    is_front_sticky = true;

  /* Simple cases, where the properties are consistent.  */
  if (is_rear_sticky && !is_front_sticky)
    return -1;
  else if (!is_rear_sticky && is_front_sticky)
    return 1;
  else if (!is_rear_sticky && !is_front_sticky)
    return 0;

  /* The stickiness properties are inconsistent, so we have to
     disambiguate.  Basically, rear-sticky wins, _except_ if the
     property that would be inherited has a value of nil, in which case
     front-sticky wins.  */
  if (ignore_previous_character
      || NILP (Fget_text_property (prev_pos, prop, buffer)))
    return 1;
  else
    return -1;
}


/* Copying properties between objects. */

/* Add properties from START to END of SRC, starting at POS in DEST.
   SRC and DEST may each refer to strings or buffers.
   Optional sixth argument PROP causes only that property to be copied.
   Properties are copied to DEST as if by `add-text-properties'.
   Return t if any property value actually changed, nil otherwise.  */

/* Note this can GC when DEST is a buffer.  */

Lisp_Object
copy_text_properties (Lisp_Object start, Lisp_Object end, Lisp_Object src,
		      Lisp_Object pos, Lisp_Object dest, Lisp_Object prop)
{
  INTERVAL i = validate_interval_range (src, &start, &end, soft);
  if (!i)
    return Qnil;

  CHECK_FIXNUM_COERCE_MARKER (pos);

  EMACS_INT dest_e = XFIXNUM (pos) + (XFIXNUM (end) - XFIXNUM (start));
  if (MOST_POSITIVE_FIXNUM < dest_e)
    args_out_of_range (pos, end);
  Lisp_Object dest_end = make_fixnum (dest_e);
  validate_interval_range (dest, &pos, &dest_end, soft);

  ptrdiff_t s = XFIXNUM (start), e = XFIXNUM (end), p = XFIXNUM (pos);

  Lisp_Object stuff = Qnil;

  while (s < e)
    {
      ptrdiff_t e2 = i->position + LENGTH (i);
      if (e2 > e)
	e2 = e;
      ptrdiff_t len = e2 - s;

      Lisp_Object plist = i->plist;
      if (! NILP (prop))
	while (! NILP (plist))
	  {
	    if (EQ (Fcar (plist), prop))
	      {
		plist = list2 (prop, Fcar (Fcdr (plist)));
		break;
	      }
	    plist = Fcdr (Fcdr (plist));
	  }
      if (! NILP (plist))
	/* Must defer modifications to the interval tree in case
	   src and dest refer to the same string or buffer.  */
	stuff = Fcons (list3 (make_fixnum (p), make_fixnum (p + len), plist),
		       stuff);

      i = next_interval (i);
      if (!i)
	break;

      p += len;
      s = i->position;
    }

  bool modified = false;

  while (! NILP (stuff))
    {
      Lisp_Object res = Fcar (stuff);
      res = Fadd_text_properties (Fcar (res), Fcar (Fcdr (res)),
				  Fcar (Fcdr (Fcdr (res))), dest);
      if (! NILP (res))
	modified = true;
      stuff = Fcdr (stuff);
    }

  return modified ? Qt : Qnil;
}


/* Return a list representing the text properties of OBJECT between
   START and END.  if PROP is non-nil, report only on that property.
   Each result list element has the form (S E PLIST), where S and E
   are positions in OBJECT and PLIST is a property list containing the
   text properties of OBJECT between S and E.  Value is nil if OBJECT
   doesn't contain text properties between START and END.  */

Lisp_Object
text_property_list (Lisp_Object object, Lisp_Object start, Lisp_Object end, Lisp_Object prop)
{
  struct interval *i;
  Lisp_Object result;

  result = Qnil;

  i = validate_interval_range (object, &start, &end, soft);
  if (i)
    {
      ptrdiff_t s = XFIXNUM (start);
      ptrdiff_t e = XFIXNUM (end);

      while (s < e)
	{
	  ptrdiff_t interval_end, len;
	  Lisp_Object plist;

	  interval_end = i->position + LENGTH (i);
	  if (interval_end > e)
	    interval_end = e;
	  len = interval_end - s;

	  plist = i->plist;

	  if (!NILP (prop))
	    for (; CONSP (plist); plist = Fcdr (XCDR (plist)))
	      if (EQ (XCAR (plist), prop))
		{
		  plist = list2 (prop, Fcar (XCDR (plist)));
		  break;
		}

	  if (!NILP (plist))
	    result = Fcons (list3 (make_fixnum (s), make_fixnum (s + len),
				   plist),
			    result);

	  i = next_interval (i);
	  if (!i)
	    break;
	  s = i->position;
	}
    }

  return result;
}


/* Add text properties to OBJECT from LIST.  LIST is a list of triples
   (START END PLIST), where START and END are positions and PLIST is a
   property list containing the text properties to add.  Adjust START
   and END positions by DELTA before adding properties.  */

void
add_text_properties_from_list (Lisp_Object object, Lisp_Object list, Lisp_Object delta)
{
  for (; CONSP (list); list = XCDR (list))
    {
      Lisp_Object item, start, end, plist;

      item = XCAR (list);
      start = make_fixnum (XFIXNUM (XCAR (item)) + XFIXNUM (delta));
      end = make_fixnum (XFIXNUM (XCAR (XCDR (item))) + XFIXNUM (delta));
      plist = XCAR (XCDR (XCDR (item)));

      Fadd_text_properties (start, end, plist, object);
    }
}



/* Modify end-points of ranges in LIST destructively, and return the
   new list.  LIST is a list as returned from text_property_list.
   Discard properties that begin at or after NEW_END, and limit
   end-points to NEW_END.  */

Lisp_Object
extend_property_ranges (Lisp_Object list, Lisp_Object old_end, Lisp_Object new_end)
{
  Lisp_Object prev = Qnil, head = list;
  ptrdiff_t max = XFIXNUM (new_end);

  for (; CONSP (list); prev = list, list = XCDR (list))
    {
      Lisp_Object item, beg;
      ptrdiff_t end;

      item = XCAR (list);
      beg = XCAR (item);
      end = XFIXNUM (XCAR (XCDR (item)));

      if (XFIXNUM (beg) >= max)
	{
	  /* The start-point is past the end of the new string.
	     Discard this property.  */
	  if (EQ (head, list))
	    head = XCDR (list);
	  else
	    XSETCDR (prev, XCDR (list));
	}
      else if ((end == XFIXNUM (old_end) && end != max)
	       || end > max)
	{
	  /* Either the end-point is past the end of the new string,
	     and we need to discard the properties past the new end,
	     or the caller is extending the property range, and we
	     should update all end-points that are on the old end of
	     the range to reflect that.  */
	  XSETCAR (XCDR (item), new_end);
	}
    }

  return head;
}



/* Call the modification hook functions in LIST, each with START and END.  */

static void
call_mod_hooks (Lisp_Object list, Lisp_Object start, Lisp_Object end)
{
  while (!NILP (list))
    {
      calln (Fcar (list), start, end);
      list = Fcdr (list);
    }
}

/* Check for read-only intervals between character positions START ... END,
   in BUF, and signal an error if we find one.

   Then check for any modification hooks in the range.
   Create a list of all these hooks in lexicographic order,
   eliminating consecutive extra copies of the same hook.  Then call
   those hooks in order, with START and END - 1 as arguments.  */

void
verify_interval_modification (struct buffer *buf,
			      ptrdiff_t start, ptrdiff_t end)
{
  INTERVAL intervals = buffer_intervals (buf);
  INTERVAL i;
  ptrdiff_t p;
  Lisp_Object hooks;
  Lisp_Object prev_mod_hooks;
  Lisp_Object mod_hooks;

  hooks = Qnil;
  prev_mod_hooks = Qnil;
  mod_hooks = Qnil;

  interval_insert_behind_hooks = Qnil;
  interval_insert_in_front_hooks = Qnil;

  if (!intervals)
    return;

  if (start > end)
    {
      ptrdiff_t temp = start;
      start = end;
      end = temp;
    }

  /* For an insert operation, check the two chars around the position.  */
  if (start == end)
    {
      INTERVAL prev = NULL;
      Lisp_Object before, after;

      /* Set I to the interval containing the char after START,
	 and PREV to the interval containing the char before START.
	 Either one may be null.  They may be equal.  */
      i = find_interval (intervals, start);

      if (start == BUF_BEGV (buf))
	prev = 0;
      else if (i->position == start)
	prev = previous_interval (i);
      else if (i->position < start)
	prev = i;
      if (start == BUF_ZV (buf))
	i = 0;

      /* If Vinhibit_read_only is set and is not a list, we can
	 skip the read_only checks.  */
      if (NILP (Vinhibit_read_only) || CONSP (Vinhibit_read_only))
	{
	  /* If I and PREV differ we need to check for the read-only
	     property together with its stickiness.  If either I or
	     PREV are 0, this check is all we need.
	     We have to take special care, since read-only may be
	     indirectly defined via the category property.  */
	  if (i != prev)
	    {
	      if (i)
		{
		  after = textget (i->plist, Qread_only);

		  /* If interval I is read-only and read-only is
		     front-sticky, inhibit insertion.
		     Check for read-only as well as category.  */
		  if (! NILP (after)
		      && NILP (Fmemq (after, Vinhibit_read_only)))
		    {
		      Lisp_Object tem;

		      tem = textget (i->plist, Qfront_sticky);
		      if (TMEM (Qread_only, tem)
			  || (NILP (plist_get (i->plist, Qread_only))
			      && TMEM (Qcategory, tem)))
			text_read_only (after);
		    }
		}

	      if (prev)
		{
		  before = textget (prev->plist, Qread_only);

		  /* If interval PREV is read-only and read-only isn't
		     rear-nonsticky, inhibit insertion.
		     Check for read-only as well as category.  */
		  if (! NILP (before)
		      && NILP (Fmemq (before, Vinhibit_read_only)))
		    {
		      Lisp_Object tem;

		      tem = textget (prev->plist, Qrear_nonsticky);
		      if (! TMEM (Qread_only, tem)
			  && (! NILP (plist_get (prev->plist,Qread_only))
			      || ! TMEM (Qcategory, tem)))
			text_read_only (before);
		    }
		}
	    }
	  else if (i)
	    {
	      after = textget (i->plist, Qread_only);

	      /* If interval I is read-only and read-only is
		 front-sticky, inhibit insertion.
		 Check for read-only as well as category.  */
	      if (! NILP (after) && NILP (Fmemq (after, Vinhibit_read_only)))
		{
		  Lisp_Object tem;

		  tem = textget (i->plist, Qfront_sticky);
		  if (TMEM (Qread_only, tem)
		      || (NILP (plist_get (i->plist, Qread_only))
			  && TMEM (Qcategory, tem)))
		    text_read_only (after);

		  tem = textget (prev->plist, Qrear_nonsticky);
		  if (! TMEM (Qread_only, tem)
		      && (! NILP (plist_get (prev->plist, Qread_only))
			  || ! TMEM (Qcategory, tem)))
		    text_read_only (after);
		}
	    }
	}

      /* Run both insert hooks (just once if they're the same).  */
      if (prev)
	interval_insert_behind_hooks
	  = textget (prev->plist, Qinsert_behind_hooks);
      if (i)
	interval_insert_in_front_hooks
	  = textget (i->plist, Qinsert_in_front_hooks);
    }
  else
    {
      bool buffer_read_only;

      /* Loop over intervals on or next to START...END,
	 collecting their hooks.  */

      /* Extent of last writable interval.  */
      i = find_interval (intervals, start);
      p = 0;
      buffer_read_only = (!NILP (BVAR (current_buffer, read_only))
			  && NILP (Vinhibit_read_only));
      do
	{
	  bool implied, express;
	  Lisp_Object read_only;

	  read_only = textget ((i)->plist, Qread_only);
	  implied = INTERVAL_GENERALLY_WRITABLE_P (i, read_only);
	  express = INTERVAL_EXPRESSLY_WRITABLE_P (i, read_only);
	  if (!implied && !express)
	    text_read_only (read_only);
	  /* If this interval is only implicitly read only and the
	     buffer is read only as a whole, signal an error.  */
	  else if (!express && buffer_read_only)
	    xsignal1 (Qbuffer_read_only, Fcurrent_buffer ());

	  if (!inhibit_modification_hooks)
	    {
	      mod_hooks = textget (i->plist, Qmodification_hooks);
	      if (! NILP (mod_hooks) && ! EQ (mod_hooks, prev_mod_hooks))
		{
		  hooks = Fcons (mod_hooks, hooks);
		  prev_mod_hooks = mod_hooks;
		}
	    }

	  p = i->position + LENGTH (i);
	  i = next_interval (i);
	}
      /* Keep going thru the interval containing the char before END.  */
      while (i && i->position < end);

      /* Should the buffer be read only while the last interval with an
	 `inhibit-read-only' property does not enclose the entire change
	 under consideration, signal error.  */
      if (p < end && buffer_read_only)
	xsignal1 (Qbuffer_read_only, Fcurrent_buffer ());

      if (!inhibit_modification_hooks)
	{
	  hooks = Fnreverse (hooks);
	  while (! NILP (hooks))
	    {
	      call_mod_hooks (Fcar (hooks), make_fixnum (start),
			      make_fixnum (end));
	      hooks = Fcdr (hooks);
	    }
	}
    }
}

/* Run the interval hooks for an insertion on character range START ... END.
   verify_interval_modification chose which hooks to run;
   this function is called after the insertion happens
   so it can indicate the range of inserted text.  */

void
report_interval_modification (Lisp_Object start, Lisp_Object end)
{
  if (! NILP (interval_insert_behind_hooks))
    call_mod_hooks (interval_insert_behind_hooks, start, end);
  if (! NILP (interval_insert_in_front_hooks)
      && ! EQ (interval_insert_in_front_hooks,
	       interval_insert_behind_hooks))
    call_mod_hooks (interval_insert_in_front_hooks, start, end);
}

void
syms_of_textprop (void)
{
  DEFVAR_LISP ("default-text-properties", Vdefault_text_properties,
	       doc: /* Property-list used as default values.
The value of a property in this list is seen as the value for every
character that does not have its own value for that property.  */);
  Vdefault_text_properties = Qnil;

  DEFVAR_LISP ("char-property-alias-alist", Vchar_property_alias_alist,
	       doc: /* Alist of alternative properties for properties without a value.
Each element should look like (PROPERTY ALTERNATIVE1 ALTERNATIVE2...).
If a piece of text has no direct value for a particular property, then
this alist is consulted.  If that property appears in the alist, then
the first non-nil value from the associated alternative properties is
returned. */);
  Vchar_property_alias_alist = Qnil;

  DEFVAR_LISP ("inhibit-point-motion-hooks", Vinhibit_point_motion_hooks,
	       doc: /* If non-nil, don't run `point-left' and `point-entered' text properties.
This also inhibits the use of the `intangible' text property.  */);
  Vinhibit_point_motion_hooks = Qt;

  DEFVAR_LISP ("text-property-default-nonsticky",
	       Vtext_property_default_nonsticky,
	       doc: /* Alist of properties vs the corresponding non-stickiness.
Each element has the form (PROPERTY . NONSTICKINESS).

If a character in a buffer has PROPERTY, new text inserted adjacent to
the character doesn't inherit PROPERTY if NONSTICKINESS is non-nil,
inherits it if NONSTICKINESS is nil.  The `front-sticky' and
`rear-nonsticky' properties of the character override NONSTICKINESS.  */);
  /* Text properties `syntax-table'and `display' should be nonsticky
     by default.  */
  Vtext_property_default_nonsticky
    = list2 (Fcons (Qsyntax_table, Qt), Fcons (Qdisplay, Qt));
  Fmake_variable_buffer_local (Qtext_property_default_nonsticky);

  interval_insert_behind_hooks = Qnil;
  interval_insert_in_front_hooks = Qnil;
  staticpro (&interval_insert_behind_hooks);
  staticpro (&interval_insert_in_front_hooks);

  /* Common attributes one might give text.  */

  DEFSYM (Qfont, "font");
  DEFSYM (Qface, "face");
  DEFSYM (Qread_only, "read-only");
  DEFSYM (Qinvisible, "invisible");
  DEFSYM (Qintangible, "intangible");
  DEFSYM (Qcategory, "category");
  DEFSYM (Qlocal_map, "local-map");
  DEFSYM (Qfront_sticky, "front-sticky");
  DEFSYM (Qrear_nonsticky, "rear-nonsticky");
  DEFSYM (Qtext_property_default_nonsticky, "text-property-default-nonsticky");
  DEFSYM (Qmouse_face, "mouse-face");
  DEFSYM (Qminibuffer_prompt, "minibuffer-prompt");
  DEFSYM (Qsyntax_multiline, "syntax-multiline");

  /* Properties that text might use to specify certain actions.  */

  DEFSYM (Qpoint_left, "point-left");
  DEFSYM (Qpoint_entered, "point-entered");

  defsubr (&Stext_properties_at);
  defsubr (&Sget_text_property);
  defsubr (&Sget_char_property);
  defsubr (&Sget_char_property_and_overlay);
  defsubr (&Snext_char_property_change);
  defsubr (&Sprevious_char_property_change);
  defsubr (&Snext_single_char_property_change);
  defsubr (&Sprevious_single_char_property_change);
  defsubr (&Snext_property_change);
  defsubr (&Snext_single_property_change);
  defsubr (&Sprevious_property_change);
  defsubr (&Sprevious_single_property_change);
  defsubr (&Sadd_text_properties);
  defsubr (&Sbuffer_snapshot__syntax_properties);
  defsubr (&Sbuffer_snapshot__syntax_table);
  defsubr (&Sbuffer_snapshot__encode_syntax_table);
  defsubr (&Sbuffer_snapshot__decode_syntax_table);
  defsubr (&Sbuffer_snapshot__apply_syntax_properties);
  defsubr (&Sbuffer_snapshot__apply_syntax_table);
  defsubr (&Sput_text_property);
  defsubr (&Sset_text_properties);
  defsubr (&Sadd_face_text_property);
  defsubr (&Sremove_text_properties);
  defsubr (&Sremove_list_of_text_properties);
  defsubr (&Stext_property_any);
  defsubr (&Stext_property_not_all);
}
