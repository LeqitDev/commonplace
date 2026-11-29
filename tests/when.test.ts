import { describe, expect, test } from 'bun:test';
import { describeWhen, parseWhen } from '../src/lib/when.ts';

// Saturday, 28 November 2026, 13:00 (local time)
const ref = new Date(2026, 10, 28, 13, 0);
const hm = (d?: Date) => (d ? `${d.getHours()}:${String(d.getMinutes()).padStart(2, '0')}` : '');

describe('parseWhen', () => {
	test('weekday with a time range', () => {
		const w = parseWhen('Dentist fri 14:00-15:00', ref)!;
		expect(w.title).toBe('Dentist');
		expect(w.allDay).toBe(false);
		expect(w.start.getDate()).toBe(4);
		expect(hm(w.start)).toBe('14:00');
		expect(hm(w.end)).toBe('15:00');
		expect(describeWhen(w, ref)).toBe('Fri 4 Dec · 14:00 – 15:00');
	});

	test('German, an hour long by default', () => {
		const w = parseWhen('Lunch mit Jonas morgen 12 Uhr', ref)!;
		expect(w.title).toBe('Lunch mit Jonas');
		expect(w.start.getDate()).toBe(29);
		expect(hm(w.start)).toBe('12:00');
		expect(hm(w.end)).toBe('13:00');
		expect(describeWhen(w, ref)).toBe('Tomorrow · 12:00 – 13:00');
	});

	test('a leading word goes with the date', () => {
		const w = parseWhen('Arzt am Freitag um 9', ref)!;
		expect(w.title).toBe('Arzt');
		expect(hm(w.start)).toBe('9:00');
	});

	test('a written duration', () => {
		const w = parseWhen('Team meeting next monday 10am for 2 hours', ref)!;
		expect(w.title).toBe('Team meeting');
		expect(w.start.getDate()).toBe(30);
		expect(hm(w.end)).toBe('12:00');
		expect(parseWhen('Call 15:00 für 30 Minuten', ref)!.end!.getMinutes()).toBe(30);
	});

	test('a day without a time is all-day', () => {
		const w = parseWhen('Rent due 1 Dec', ref)!;
		expect(w).toMatchObject({ title: 'Rent due', allDay: true });
		expect(w.start.getDate()).toBe(1);
		expect(hm(w.start)).toBe('0:00');
		expect(w.end).toBeUndefined();
		expect(describeWhen(w, ref)).toBe('Tue 1 Dec');
	});

	test('several days: the end is the day after the last', () => {
		const w = parseWhen('Trip to Cologne 5-7 Dec', ref)!;
		expect(w.title).toBe('Trip to Cologne');
		expect(w.end!.getDate()).toBe(8);
		expect(describeWhen(w, ref)).toBe('Sat 5 Dec – Mon 7 Dec');
	});

	test('no date, or only a number', () => {
		expect(parseWhen('Weekly planning', ref)).toBeNull();
		expect(parseWhen('Read chapter 5', ref)).toBeNull();
	});
});
