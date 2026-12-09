module scheduler

import time

fn at(year int, month int, day int, hour int, minute int) time.Time {
	return time.Time{
		year:       year
		month:      month
		day:        day
		hour:       hour
		minute:     minute
		second:     0
		nanosecond: 0
	}
}

fn test_every_minute() {
	c := parse_cron('* * * * *') or {
		assert false, err.msg()
		return
	}
	assert c.matches(at(2026, 1, 1, 0, 0))
	next := c.next_after(at(2026, 1, 1, 0, 0)) or {
		assert false, err.msg()
		return
	}
	assert next == at(2026, 1, 1, 0, 1)
}

fn test_weekday_morning() {
	// 2026-01-01 is a Thursday.
	c := parse_cron('0 9 * * 1-5') or {
		assert false, err.msg()
		return
	}
	assert c.matches(at(2026, 1, 1, 9, 0))
	assert !c.matches(at(2026, 1, 1, 9, 1))
	// Saturday 2026-01-03 09:00 -> Monday 2026-01-05 09:00
	next := c.next_after(at(2026, 1, 3, 9, 0)) or {
		assert false, err.msg()
		return
	}
	assert next == at(2026, 1, 5, 9, 0)
}

fn test_step_and_range() {
	c := parse_cron('*/15 9-17 * * *') or {
		assert false, err.msg()
		return
	}
	next := c.next_after(at(2026, 6, 15, 9, 7)) or {
		assert false, err.msg()
		return
	}
	assert next == at(2026, 6, 15, 9, 15)
	next2 := c.next_after(at(2026, 6, 15, 17, 45)) or {
		assert false, err.msg()
		return
	}
	assert next2 == at(2026, 6, 16, 9, 0)
}

fn test_dom_dow_or_semantics() {
	// Both restricted: fire when EITHER matches (Vixie cron).
	// dom=15 OR dow=Monday(1). 2026-01-15 is Thursday; 2026-01-19 Monday.
	c := parse_cron('0 12 15 * 1') or {
		assert false, err.msg()
		return
	}
	assert c.matches(at(2026, 1, 15, 12, 0))
	assert c.matches(at(2026, 1, 19, 12, 0))
	assert !c.matches(at(2026, 1, 16, 12, 0))
}

fn test_leap_day() {
	c := parse_cron('0 0 29 2 *') or {
		assert false, err.msg()
		return
	}
	next := c.next_after(at(2026, 3, 1, 0, 0)) or {
		assert false, err.msg()
		return
	}
	assert next == at(2028, 2, 29, 0, 0)
}

fn test_lists() {
	c := parse_cron('0 8,12,18 * * *') or {
		assert false, err.msg()
		return
	}
	next := c.next_after(at(2026, 1, 1, 12, 0)) or {
		assert false, err.msg()
		return
	}
	assert next == at(2026, 1, 1, 18, 0)
}

fn test_invalid_expressions() {
	for expr in ['', '* * * *', '61 * * * *', '* 24 * * *', '0 0 32 * *', '0 0 * 13 *', '0 0 * * 7',
		'*/0 * * * *', '5-1 * * * *'] {
		if _ := parse_cron(expr) {
			assert false, 'expected error for `${expr}`'
		}
	}
}

fn test_next_is_strictly_after() {
	c := parse_cron('30 10 * * *') or {
		assert false, err.msg()
		return
	}
	next := c.next_after(at(2026, 1, 1, 10, 30)) or {
		assert false, err.msg()
		return
	}
	assert next == at(2026, 1, 2, 10, 30)
}
