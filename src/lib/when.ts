// A date written in a title ("Dentist fri 14:00-15:00", "Lunch mit Jonas morgen 12 Uhr", "Team
// meeting next monday 10am for 2 hours"): what the palette and the new-event title schedule with.
// chrono-node, English and German.
import * as chrono from 'chrono-node';
import { addDays, format, isSameDay, isSameYear } from 'date-fns';

export interface When {
	/** The text without the date words. */
	title: string;
	start: Date;
	/** Timed: the end (an hour after the start unless one is written). All-day: the day after the
	 *  last one (exclusive), only when several days are written. */
	end?: Date;
	allDay: boolean;
}

/** "for 2 hours", "for 90 min", "für 2 Stunden", "für 30 Minuten" */
const DURATION =
	/\s*\b(?:for|für)\s+(\d+(?:[.,]\d+)?)\s*(h|hrs?|hours?|std\.?|stunden?|m|mins?|minutes?|minuten?)(?=\s|$)/i;
/** A word that leads a date in: "am Freitag", "on Friday", "at 3pm", "um 9". */
const LEAD = /\s*\b(?:am|an|on|at|um|by|bis|zum|ab|until|from)\s*$/i;

/** The date in a text (the longest one chrono finds), or null. Bare numbers don't count. */
export function parseWhen(text: string, ref = new Date()): When | null {
	const opts = { forwardDate: true };
	const r = [...chrono.en.parse(text, ref, opts), ...chrono.de.parse(text, ref, opts)]
		.filter(
			(r) =>
				!/^\d+$/.test(r.text.trim()) &&
				(r.start.isCertain('day') || r.start.isCertain('weekday') || r.start.isCertain('hour'))
		)
		.sort((a, b) => b.text.length - a.text.length || a.index - b.index)[0];
	if (!r) return null;
	let rest = `${text.slice(0, r.index).replace(LEAD, '')} ${text.slice(r.index + r.text.length)}`;
	const allDay = !r.start.isCertain('hour');
	const start = r.start.date();
	let end = r.end?.date();
	if (allDay) {
		start.setHours(0, 0, 0, 0);
		if (end) end = addDays(new Date(end.getFullYear(), end.getMonth(), end.getDate()), 1);
		if (end && end <= start) end = undefined;
	} else {
		const d = DURATION.exec(rest);
		if (d) {
			const n = Number(d[1].replace(',', '.'));
			end = new Date(start.getTime() + n * (/^m/i.test(d[2]) ? 60_000 : 3_600_000));
			rest = rest.replace(d[0], ' ');
		}
		if (!end || end <= start) end = new Date(start.getTime() + 3_600_000);
	}
	return { title: rest.replace(/\s+/g, ' ').trim(), start, ...(end && { end }), allDay };
}

/** "Fri 4 Dec · 14:00 – 15:00", "Today · 12:00 – 13:00", "Sat 5 Dec – Mon 7 Dec" */
export function describeWhen(w: When, ref = new Date()): string {
	const day = (d: Date) =>
		isSameDay(d, ref)
			? 'Today'
			: isSameDay(d, addDays(ref, 1))
				? 'Tomorrow'
				: format(d, isSameYear(d, ref) ? 'EEE d MMM' : 'EEE d MMM yyyy');
	if (w.allDay) {
		const last = w.end && addDays(w.end, -1);
		return last && !isSameDay(last, w.start) ? `${day(w.start)} – ${day(last)}` : day(w.start);
	}
	const t = (d: Date) => format(d, 'HH:mm');
	if (!w.end) return `${day(w.start)} · ${t(w.start)}`;
	return isSameDay(w.start, w.end)
		? `${day(w.start)} · ${t(w.start)} – ${t(w.end)}`
		: `${day(w.start)} ${t(w.start)} – ${day(w.end)} ${t(w.end)}`;
}
