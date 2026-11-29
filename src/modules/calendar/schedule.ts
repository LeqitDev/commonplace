// Natural-language scheduling: "Dentist fri 14:00-15:00" typed in the palette or a new event's title
// (`parseWhen` in core, chrono-node).
import { goto } from '$app/navigation';
import { addDays, addHours, startOfHour } from 'date-fns';
import { localIso } from '#lib/tasks.ts';
import { ui } from '#lib/ui.svelte.ts';
import { describeWhen, parseWhen, type When } from '#lib/when.ts';
import type { CalEvent } from '#lib/types.ts';

/** An event's times from a parsed date (all-day ends are exclusive, like FC's). */
export const timesOf = (w: When): Pick<CalEvent, 'start' | 'end' | 'allDay'> =>
	w.allDay
		? {
				start: localIso(w.start, true),
				end: localIso(w.end ?? addDays(w.start, 1), true),
				allDay: true
			}
		: {
				start: w.start.toISOString(),
				end: (w.end ?? addHours(w.start, 1)).toISOString(),
				allDay: false
			};

/** The palette's "Schedule" line for a text that names a date. */
export function scheduleLine(text: string) {
	const w = parseWhen(text);
	return w && { title: w.title || 'New event', when: describeWhen(w) };
}

/** A new event from the palette: a draft in the calendar on its day (Enter in the editor creates
 *  it). Without a date it starts at the next full hour. */
export function newEvent(text: string) {
	const w: When = parseWhen(text) ?? {
		title: text,
		start: addHours(startOfHour(new Date()), 1),
		allDay: false
	};
	ui.event = null;
	ui.task = null;
	ui.draft = { title: w.title || 'New event', ...timesOf(w), projectId: ui.project };
	ui.calendarDate = localIso(w.start);
	return goto('/calendar');
}
