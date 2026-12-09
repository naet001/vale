// Module scheduler is a pure cron-expression engine: parse, match, and
// next-fire computation. It owns no state and no threads; the daemon's
// tick loop (in main) asks it when schedules are due. Missed-run policy:
// skip. next_after always returns a time strictly after the reference, so a
// schedule whose fire time passed while the host was off simply advances.
module scheduler

import time

pub struct Cron {
pub:
	minutes []int
	hours   []int
	dom     []int // day of month 1-31
	months  []int // 1-12
	dow     []int // day of week 0-6, 0 = Sunday
	// Vixie-cron semantics: dom/dow are ORed when both are restricted.
	dom_any bool
	dow_any bool
}

fn range_check(v int, lo int, hi int, field string) ! {
	if v < lo || v > hi {
		return error('invalid: ${field} value ${v} out of range ${lo}-${hi}')
	}
}

// parse_field parses one cron field: `*`, `*/n`, `a`, `a-b`, `a-b/n`, and
// comma lists of those. Names (JAN, MON) are not supported in v1.
fn parse_field(spec string, lo int, hi int, field string) ![]int {
	mut values := map[int]bool{}
	mut any := false
	for part in spec.split(',') {
		p := part.trim_space()
		if p == '' {
			return error('invalid: empty element in ${field} field `${spec}`')
		}
		mut base := p
		mut step := 1
		if slash := p.index('/') {
			base = p[..slash]
			step = p[slash + 1..].int()
			if step < 1 {
				return error('invalid: step must be >= 1 in ${field} field `${spec}`')
			}
		}
		mut lo_v := lo
		mut hi_v := hi
		if base == '*' {
			any = true
		} else if dash := base.index('-') {
			lo_v = base[..dash].int()
			hi_v = base[dash + 1..].int()
			range_check(lo_v, lo, hi, field)!
			range_check(hi_v, lo, hi, field)!
			if hi_v < lo_v {
				return error('invalid: reversed range `${base}` in ${field} field')
			}
		} else {
			lo_v = base.int()
			hi_v = lo_v
			range_check(lo_v, lo, hi, field)!
		}
		mut v := lo_v
		for v <= hi_v {
			values[v] = true
			v += step
		}
	}
	if values.len == 0 {
		return error('invalid: ${field} field `${spec}` selects nothing')
	}
	mut out := values.keys()
	out.sort()
	// '*'/step covering the whole span still counts executable; the caller
	// tracks "any" separately only for the unstepped '*' forms.
	_ = any
	return out
}

fn field_is_any(spec string) bool {
	return spec.trim_space() == '*'
}

pub fn parse_cron(expr string) !Cron {
	fields := expr.trim_space().split(' ')
	mut parts := []string{}
	for f in fields {
		if f.trim_space() != '' {
			parts << f.trim_space()
		}
	}
	if parts.len != 5 {
		return error('invalid: cron expression must have 5 fields (minute hour day-of-month month day-of-week), got ${parts.len}: `${expr}`')
	}
	return Cron{
		minutes: parse_field(parts[0], 0, 59, 'minute')!
		hours:   parse_field(parts[1], 0, 23, 'hour')!
		dom:     parse_field(parts[2], 1, 31, 'day-of-month')!
		months:  parse_field(parts[3], 1, 12, 'month')!
		dow:     parse_field(parts[4], 0, 6, 'day-of-week')!
		dom_any: field_is_any(parts[2])
		dow_any: field_is_any(parts[4])
	}
}

fn contains(xs []int, v int) bool {
	for x in xs {
		if x == v {
			return true
		}
	}
	return false
}

fn (c Cron) day_matches(t time.Time) bool {
	dom_ok := contains(c.dom, t.day)
	// time.weekday(): 0 = Sunday .. 6 = Saturday.
	dow_ok := contains(c.dow, int(t.weekday()))
	if c.dom_any && c.dow_any {
		return true
	}
	if c.dom_any {
		return dow_ok
	}
	if c.dow_any {
		return dom_ok
	}
	return dom_ok || dow_ok
}

pub fn (c Cron) matches(t time.Time) bool {
	return contains(c.minutes, t.minute)
		&& contains(c.hours, t.hour)
		&& contains(c.months, t.month)
		&& c.day_matches(t)
}

// next_after returns the first fire time strictly after `after`, at minute
// granularity. It searches minute by minute up to ~4 years (enough to cover
// Feb-29 schedules) — in practice fires are found within days, and daily
// schedules within 1440 iterations.
pub fn (c Cron) next_after(after time.Time) !time.Time {
	// Start at the next whole minute after `after`.
	mut t := time.Time{
		year:       after.year
		month:      after.month
		day:        after.day
		hour:       after.hour
		minute:     after.minute
		second:     0
		nanosecond: 0
	}.add_seconds(60)
	limit := after.add_days(366 * 4 + 2).unix()
	for t.unix() <= limit {
		if c.matches(t) {
			return t
		}
		t = t.add_seconds(60)
		// Fast-forward over non-matching months/days/hours to keep the
		// worst case cheap: jump to the next day at 00:00 when the day
		// or month cannot match, and to the next hour at :00 when the
		// hour cannot match.
		if !contains(c.months, t.month) || !c.day_matches(t) {
			t = time.Time{
				year:       t.year
				month:      t.month
				day:        t.day
				hour:       0
				minute:     0
				second:     0
				nanosecond: 0
			}.add_days(1)
		} else if !contains(c.hours, t.hour) {
			t = time.Time{
				year:       t.year
				month:      t.month
				day:        t.day
				hour:       t.hour
				minute:     0
				second:     0
				nanosecond: 0
			}.add_seconds(3600)
		} else if !contains(c.minutes, t.minute) {
			// jump to next allowed minute in this hour, else next hour
			mut next_min := -1
			for m in c.minutes {
				if m > t.minute {
					next_min = m
					break
				}
			}
			if next_min >= 0 {
				t = time.Time{
					year:       t.year
					month:      t.month
					day:        t.day
					hour:       t.hour
					minute:     next_min
					second:     0
					nanosecond: 0
				}
			} else {
				t = time.Time{
					year:       t.year
					month:      t.month
					day:        t.day
					hour:       t.hour
					minute:     0
					second:     0
					nanosecond: 0
				}.add_seconds(3600)
			}
		}
	}
	return error('invalid: cron expression has no fire time within 4 years')
}

// next_fire_ms parses expr and returns the next fire time after `after_ms`
// (unix milliseconds), in unix milliseconds.
pub fn next_fire_ms(expr string, after_ms i64) !i64 {
	cron := parse_cron(expr)!
	after := time.unix(after_ms / 1000)
	return cron.next_after(after)!.unix() * 1000
}
