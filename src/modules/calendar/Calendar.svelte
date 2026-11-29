<script lang="ts">
	import { Calendar, type EventDropInfo } from 'fullcalendar';
	import dayGrid from 'fullcalendar/daygrid';
	import timeGrid from 'fullcalendar/timegrid';
	import interaction, { Draggable } from 'fullcalendar/interaction';
	import forma from 'fullcalendar/themes/forma';
	import 'fullcalendar/skeleton.css';
	import 'fullcalendar/themes/forma/theme.css';
	import { api, batch, create, db, featureOn, settings, update } from '#lib/data.svelte.ts';
	import { columns, eventToFc, feedVisible, isOpen, localIso, taskToEvents } from '#lib/tasks.ts';
	import { inFocus, setCalPane, ui } from '#lib/ui.svelte.ts';
	import { choose } from '#lib/choice.svelte.ts';
	import { bindKeys } from '#lib/shortcuts.ts';
	import { service, slot } from '#lib/slots.svelte.ts';
	import type { CalEvent, FeedEvent } from '#lib/types.ts';
	import {
		addDays,
		addWeeks,
		format,
		getISOWeek,
		isSameDay,
		isSameMonth,
		isSameYear,
		isToday,
		startOfDay
	} from 'date-fns';
	import { untrack, type Snippet } from 'svelte';
	import { Button } from '#lib/components/ui/button/index.ts';
	import ChevronLeft from '@lucide/svelte/icons/chevron-left';
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import * as DropdownMenu from '#lib/components/ui/dropdown-menu/index.ts';
	import FileText from '@lucide/svelte/icons/file-text';
	import Ellipsis from '@lucide/svelte/icons/ellipsis';
	import PanelRight from '@lucide/svelte/icons/panel-right';
	import Search from '@lucide/svelte/icons/search';
	import Plus from '@lucide/svelte/icons/plus';
	import Switcher from '#lib/components/app/Switcher.svelte';

	let {
		dragSource,
		onFeedEvent,
		onTaskDrag,
		aside
	}: {
		dragSource?: HTMLElement;
		onFeedEvent?: (e: FeedEvent | null) => void;
		/** A scheduled task is being dragged in the grid (it can be dropped on `dragSource`). */
		onTaskDrag?: (dragging: boolean) => void;
		/** Shown right of the grid, below the header (the tasks pane). */
		aside?: Snippet;
	} = $props();

	// header: title, subtitle and the current view (FC's own toolbar is off)
	let title = $state('');
	let subtitle = $state('');
	let view = $state('');
	/** Yesterday, today and the next three days: room for the month in the tasks pane. Named
	 *  `timeGrid…` so it counts as a time grid wherever the type is checked. */
	const ROLLING = 'timeGridRolling';
	const views = [
		{ type: 'timeGridDay', label: 'Day', key: 'd' },
		{ type: ROLLING, label: '5 days', key: 'r' },
		{ type: 'timeGridWeek', label: 'Week', key: 'w' },
		{ type: 'month', label: 'Month', key: 'm' }
	];
	const yesterday = () => addDays(startOfDay(new Date()), -1);
	/** The rolling view starts the day before today. */
	function goToday() {
		if (cal?.view.type === ROLLING) cal.gotoDate(yesterday());
		else if (cal?.view.type === 'month') goMonth(new Date());
		else cal?.today();
	}
	function showView(type: string) {
		if (!cal) return;
		// what is shown now: the weeks on screen in the month view (its range is much longer)
		const { start, end } =
			cal.view.type === 'month'
				? shownWeeks()
				: {
						start: cal.view.activeStart,
						end: cal.view.activeEnd
					};
		const now = new Date();
		const inView = now >= start && now < end;
		const at = inView ? now : cal.view.type === 'month' ? start : cal.getDate();
		if (type === ROLLING && inView) cal.changeView(type, yesterday());
		else if (type === 'month') {
			cal.changeView(type, addWeeks(at, -BEFORE));
			openWeek(at);
		} else cal.changeView(type, at);
	}
	/** ‹ › and j/k: a month in the month view, else FC's step. */
	function step(dir: 1 | -1) {
		if (cal?.view.type !== 'month') return dir > 0 ? cal?.next() : cal?.prev();
		const top = topWeek();
		const m = top ? monthOf(top.key) : new Date();
		// the week of the 4th is the month's first (its Thursday falls in the month)
		goMonth(new Date(m.getFullYear(), m.getMonth() + dir, 4));
	}
	/** Today's column is lighter, the weekend's a touch lighter than the week. In the month view the
	 *  months alternate in ground instead. */
	const dayClass = ({
		isToday: today,
		dow,
		date,
		view: v
	}: {
		isToday: boolean;
		dow: number;
		date: Date;
		view: { type: string };
	}) =>
		v.type === 'month'
			? date.getMonth() % 2
				? 'cal-alt'
				: ''
			: today
				? 'cal-today'
				: dow === 0 || dow === 6
					? 'cal-wknd'
					: '';
	/** In the rolling view the first two days say what they are. */
	function dayTag(date: Date, type: string) {
		if (type !== ROLLING) return '';
		const tag = isToday(date) ? 'Today' : isSameDay(date, yesterday()) ? 'Yesterday' : '';
		return tag && `<span class="dh-tag">${tag}</span>`;
	}
	function setTitle() {
		if (!cal) return;
		const v = cal.view;
		view = v.type;
		const s = v.currentStart;
		if (v.type === 'timeGridDay') {
			title = format(s, 'EEEE, d MMMM yyyy');
			subtitle = isToday(s) ? 'Today' : '';
		} else if (v.type === 'timeGridWeek' || v.type === ROLLING) {
			const e = addDays(v.currentEnd, -1);
			const from = isSameMonth(s, e) ? 'd' : isSameYear(s, e) ? 'd MMMM' : 'd MMMM yyyy';
			title = `${format(s, from)} – ${format(e, 'd MMMM yyyy')}`;
			subtitle =
				v.type === ROLLING
					? isSameDay(s, yesterday())
						? 'Yesterday and the next 3 days'
						: ''
					: `Week ${getISOWeek(addDays(s, 3))}`;
		} else {
			subtitle = '';
			monthTitle();
		}
	}

	// --- how entries look (grey block + colour dot, see layout.css `.ev`)
	const esc = (s: string) =>
		s.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]!);
	const svg = (cls: string, d: string) =>
		`<svg class="${cls}" viewBox="0 0 24 24" aria-hidden="true">${d}</svg>`;
	const FLAG = '<path d="M5 21V4M5 4h13l-3 5 3 5H5"/>';
	const REPEAT =
		'<path d="m17 2 4 4-4 4"/><path d="M3 11V9a3 3 0 0 1 3-3h15M7 22l-4-4 4-4"/><path d="M21 13v2a3 3 0 0 1-3 3H3"/>';
	const hm = (d: Date | null) => (d ? format(d, 'HH:mm') : '');
	type Arg = {
		event: import('fullcalendar').EventApi;
		timeText: string;
		view: { type: string };
	};
	/** Inner markup of an entry: mark (dot / ring for feeds / square for tasks / flag for
	 *  deadlines), title and time; blocks in the time grid put the time on a line of its own. */
	function entryContent({ event: ev, timeText, view: v }: Arg) {
		const p = ev.extendedProps;
		const deadline = ev.id.startsWith('deadline:');
		const own = sourceOf(p.kind)?.mark;
		const mark = deadline
			? svg('ev-flag', FLAG)
			: own
				? svg('ev-flag', own)
				: ev.color || p.kind === 'task'
					? '<span class="ev-mark"></span>'
					: '';
		const t = `<span class="ev-tt">${esc(ev.title)}</span>`;
		const block = v.type.startsWith('timeGrid') && !ev.allDay;
		if (!block)
			return {
				html: `<div class="ev-line ev-row">${mark}${timeText ? `<span class="ev-time">${timeText}</span>` : ''}${t}</div>`
			};
		const mins = ev.end && ev.start ? (ev.end.getTime() - ev.start.getTime()) / 60_000 : 60;
		if (mins <= 30)
			return {
				html: `<div class="ev-line">${mark}${t}<span class="ev-time">${hm(ev.start)}</span></div>`
			};
		const time = timeText || `${hm(ev.start)} – ${hm(ev.end)}`;
		// a block of 80 minutes or more has room for a title of two lines
		return {
			html:
				`<div class="ev-line${mins >= 80 ? ' ev-2' : ''}">${mark}${t}</div>` +
				`<div class="ev-time">${time}${p.repeats ? svg('ev-rep', REPEAT) : ''}</div>` +
				(p.location ? `<div class="ev-time">${esc(p.location)}</div>` : '')
		};
	}
	function entryClass({ event: ev }: { event: import('fullcalendar').EventApi }) {
		const kind = ev.id.startsWith('deadline:') ? 'deadline' : ev.extendedProps.kind;
		return `ev ev-${kind}${ev.color ? '' : ' ev-nc'}`;
	}

	let el: HTMLDivElement;
	let cal: Calendar | undefined;

	const colorOf = (d: { categoryId?: string | null; projectId?: string | null }) =>
		(d.categoryId && db.categories.items[d.categoryId]?.color) ||
		(d.projectId && db.projects.items[d.projectId]?.color) ||
		undefined;

	const events = $derived(db.events.all.filter(inFocus));
	// what other modules add (mail put off until later)
	const sources = $derived(slot('calendarSources'));
	const sourceOf = (kind: string) => sources.find((x) => x.kind === kind);
	const sourceEntries = () => sources.flatMap((x) => x.entries());
	// done/cancelled tasks are left out; the "Tasks" toolbar button hides tasks altogether
	let showTasks = $state(localStorage.getItem('calTasks') !== 'hide');
	const tasks = $derived(
		showTasks && featureOn('tasks')
			? db.tasks.all
					.filter((t) => isOpen(t) && inFocus(t))
					.flatMap((t) => taskToEvents(t, colorOf(t)))
			: []
	);
	function toggleTasks() {
		showTasks = !showTasks;
		localStorage.setItem('calTasks', showTasks ? 'show' : 'hide');
	}

	const savedView = () => {
		const v = localStorage.getItem('calView');
		return v === 'dayGridMonth' ? 'month' : (v ?? 'timeGridWeek');
	};

	// --- Month view: one continuous list of weeks (the Month board), 26 at a time. Scrolling near
	// either end shifts the range by four weeks and keeps the week under the viewport top in place,
	// so it reads as one endless list.
	/** Weeks shown above the one that is opened. */
	const BEFORE = 8;
	const afterRender = (f: () => void) => requestAnimationFrame(() => requestAnimationFrame(f));
	/** The week rows (`dayRowClass`). */
	const weekRows = () => [...el.querySelectorAll<HTMLElement>('.cal-week')];
	const monthScroller = () => {
		for (let n = weekRows()[0]?.parentElement; n && n !== el; n = n.parentElement)
			if (/(auto|scroll)/.test(getComputedStyle(n).overflowY)) return n;
	};
	const weekKey = (r: HTMLElement) =>
		r.querySelector<HTMLElement>('[role=cell][data-date]')?.dataset.date;
	/** Topmost visible week and its offset from the scroller top. */
	function topWeek() {
		const s = monthScroller();
		if (!s) return;
		const top = s.getBoundingClientRect().top;
		for (const r of weekRows()) {
			const b = r.getBoundingClientRect();
			if (b.bottom > top + 40) return { key: weekKey(r)!, off: b.top - top };
		}
	}
	/** The days of the weeks on screen in the month view. */
	function shownWeeks() {
		const s = monthScroller();
		const top = topWeek();
		if (!s || !top) return { start: cal!.view.activeStart, end: cal!.view.activeEnd };
		const bottom = s.getBoundingClientRect().bottom;
		const last = weekRows()
			.filter((r) => r.getBoundingClientRect().top < bottom - 40)
			.pop();
		const start = new Date(`${top.key}T00:00`);
		return { start, end: addDays(last ? new Date(`${weekKey(last)}T00:00`) : start, 7) };
	}
	/** The month a week belongs to: that of its Thursday. */
	const monthOf = (key: string) => addDays(new Date(`${key}T00:00`), 3);
	function scrollToWeek(d: Date, off = 0) {
		const s = monthScroller();
		const key = format(d, 'yyyy-MM-dd');
		const row = weekRows().find((r) => r.querySelector(`[role=cell][data-date="${key}"]`));
		if (s && row)
			s.scrollTop += row.getBoundingClientRect().top - s.getBoundingClientRect().top - off;
		monthTitle();
	}
	/** Scroll a date's week to the top once FC has drawn the new range. The redraw scrolls back to
	 *  the top first, which must not shift the range (`onMonthScroll`). */
	function openWeek(d: Date) {
		shifting = true;
		afterRender(() => {
			scrollToWeek(d);
			afterRender(() => (shifting = false));
		});
	}
	/** Open the month view on a date's week (with room to scroll up). */
	function goMonth(d: Date) {
		cal?.gotoDate(addWeeks(d, -BEFORE));
		openWeek(d);
	}
	/** The header title follows the scrolled-to month (FC would show the whole range). */
	function monthTitle() {
		const t = cal?.view.type === 'month' && topWeek();
		if (t) title = format(monthOf(t.key), 'MMMM yyyy');
	}
	let shifting = false;
	async function onMonthScroll() {
		const s = cal?.view.type === 'month' && monthScroller();
		if (!s) return;
		monthTitle();
		const left = s.scrollHeight - s.scrollTop - s.clientHeight;
		const dir = s.scrollTop < 150 ? -1 : left < 150 ? 1 : 0;
		if (!dir || shifting) return;
		shifting = true;
		const anchor = topWeek();
		if (dir < 0) cal!.prev();
		else cal!.next();
		await new Promise((r) => afterRender(() => r(null)));
		if (anchor) scrollToWeek(new Date(`${anchor.key}T00:00`), anchor.off);
		shifting = false;
	}
	/** Day number in a month cell: "1 Dec" on the first of a month, today in an ink circle. */
	const monthDay = (date: Date, today: boolean) =>
		`<span class="md${today ? ' md-today' : ''}${date.getDate() === 1 ? ' md-first' : ''}">${format(date, date.getDate() === 1 ? 'd MMM' : 'd')}</span>`;

	// Clicks FC doesn't handle the way we want, caught on window (capture) so they run before FC's
	// document listeners and don't start a drag-select / draft:
	// - the whole top strip of a month-view day cell (not only the small day number) opens the day
	// - timed tasks in week/day view are background events (FC gives those no clicks): open the task
	function onCapture(ev: Event) {
		const t = ev.target as Element | null;
		if (!t?.closest || !el.contains(t)) return;
		const top =
			cal?.view.type === 'month' &&
			t.closest<HTMLElement>('[role=cell][data-date] > [role=presentation]:first-child');
		const task = !top && taskAt(ev as MouseEvent);
		if (!top && !task) return;
		ev.stopPropagation();
		if (ev.type !== 'click') return;
		ev.preventDefault();
		if (top) cal!.changeView('timeGridDay', top.parentElement!.dataset.date);
		else if (task) {
			ui.event = null;
			ui.task = task.dataset.taskId!;
		}
	}

	/** Background task under the pointer, unless a real event lies above it there. (FC's event
	 *  layer covers the whole column, so the task element itself never receives the click.) */
	function taskAt(e: MouseEvent) {
		if (!cal?.view.type.startsWith('timeGrid')) return null;
		for (const n of document.elementsFromPoint(e.clientX, e.clientY)) {
			if (n.closest('[data-task-id]')) return n.closest<HTMLElement>('[data-task-id]');
			if (n.closest('[role=button]')) return null; // an event (or the draft) is on top
		}
		return null;
	}

	/** Hover look + pointer cursor for a background task wherever no event covers it (CSS :hover
	 *  only reaches the column edges, the rest is under FC's event layer). */
	let hovered: HTMLElement | null = null;
	function onTaskHover(e: PointerEvent) {
		const t = e.type === 'pointerleave' || e.buttons ? null : taskAt(e);
		if (t === hovered) return;
		hovered?.classList.remove('task-hover');
		t?.classList.add('task-hover');
		el.classList.toggle('cal-task-hover', !!t);
		hovered = t;
	}

	/** Empty time under the mouse shows where a new event would start: a dashed hour snapped to a
	 *  quarter, drawn over the grid (`pointer-events: none`, so FC still gets the drag-select). */
	let wrap: HTMLElement;
	let ghost: { left: number; top: number; width: number; height: number; label: string } | null =
		$state(null);
	function onGhost(ev: Event) {
		const e = ev as PointerEvent;
		if (
			e.type !== 'pointermove' ||
			e.pointerType !== 'mouse' ||
			e.buttons ||
			!cal?.view.type.startsWith('timeGrid')
		)
			return void (ghost = null);
		let lane: HTMLElement | null = null;
		for (const n of document.elementsFromPoint(e.clientX, e.clientY)) {
			if (n.closest('[role=button], [data-task-id]')) return void (ghost = null); // an entry
			const d = n.closest<HTMLElement>('[data-date]');
			// the day's lane spans all 24 hours (the all-day cells and headers are short)
			if (d && d.getBoundingClientRect().height > 600) {
				lane = d;
				break;
			}
		}
		if (!lane) return void (ghost = null);
		const r = lane.getBoundingClientRect();
		const hour = r.height / 24;
		const box = wrap.getBoundingClientRect();
		const quarter = Math.min(95, Math.max(0, Math.floor(((e.clientY - r.top) / hour) * 4)));
		ghost = {
			left: r.left - box.left + 4,
			top: r.top - box.top + (quarter * hour) / 4 + 1,
			height: hour - 3,
			width: r.width - 12,
			label: `${String(Math.floor(quarter / 4)).padStart(2, '0')}:${String((quarter % 4) * 15).padStart(2, '0')}`
		};
	}

	/** The view the entries of tasks are made for. FC fetches for a new view while `cal.view` is
	 *  still the old one (and not at all if it has the range already), so `datesSet` keeps this
	 *  and refetches. */
	let viewType = savedView();
	/**
	 * Tasks per view. Month: only the deadline markers. Week/day: timed tasks become muted
	 * background events, so they never take width away from events lying on top of them; those
	 * that overlap stand side by side in columns of their own (`tc-n<columns> tc-i<column>`).
	 */
	function taskEntries() {
		if (viewType === 'month') return tasks.filter((e) => e.id.startsWith('deadline:'));
		if (!viewType.startsWith('timeGrid')) return tasks;
		const timed = tasks.filter((e) => !e.allDay);
		const cols = columns(timed.map((e) => [Date.parse(e.start), Date.parse(e.end!)]));
		return tasks.map((e) => {
			if (e.allDay) return e;
			const { i, n } = cols[timed.indexOf(e)];
			const col = n > 1 ? ` tc-n${Math.min(n, 8)} tc-i${i % 8}` : '';
			return { ...e, display: 'background', className: `${e.className} task-bg${col}` };
		});
	}

	const iso = (d: Date, allDay: boolean) => (allDay ? localIso(d, true) : d.toISOString());

	/** Event moved/resized; a recurring one asks whether to change this occurrence or the series.
	 *  `time`: the occurrence belongs to that one of the event's further times (`CalEvent.times`). */
	async function moveEvent(
		e: CalEvent,
		oldStart: Date,
		start: Date,
		end: Date | null,
		allDay: boolean,
		time?: number
	) {
		const endIso = end ? iso(end, allDay) : undefined;
		const t = time === undefined ? e : e.times?.[time];
		if (!t) return;
		// all times of an event are all-day or none is: one of them can't change sides alone
		if (e.times?.length && allDay !== !!e.allDay) return;
		const set = (p: { start: string; end?: string }) =>
			time === undefined
				? update('events', e.id, { ...p, allDay })
				: update('events', e.id, {
						times: e.times!.map((x, i) => (i === time ? { ...x, ...p } : x))
					});
		if (!t.rrule) return set({ start: iso(start, allDay), end: endIso });
		const to = allDay
			? format(start, 'EEE d MMM')
			: `${format(start, 'EEE d MMM, HH:mm')}${end ? ` – ${format(end, 'HH:mm')}` : ''}`;
		// the last option is the primary button
		const scope = await choose(
			'Change recurring event',
			[
				{ value: 'all', label: 'All events' },
				{ value: 'this', label: 'Only this one' }
			],
			`${e.title} moves to ${to}.`
		);
		if (scope === 'this')
			return batch(async () => {
				await update('events', e.id, {
					exdates: [...(e.exdates ?? []), localIso(oldStart, e.allDay)]
				});
				const {
					id: _i,
					rrule: _r,
					exdates: _x,
					times: _t,
					createdAt: _c,
					updatedAt: _u,
					...rest
				} = e;
				await create('events', { ...rest, start: iso(start, allDay), end: endIso, allDay });
			});
		if (scope === 'all') {
			const shift = start.getTime() - oldStart.getTime();
			const dur = end ? end.getTime() - start.getTime() : 0;
			const s = new Date(new Date(t.start).getTime() + shift);
			await set({
				start: iso(s, allDay),
				end: end ? iso(new Date(s.getTime() + dur), allDay) : undefined
			});
		}
	}

	async function onMove(info: Pick<EventDropInfo, 'event' | 'oldEvent' | 'revert'>) {
		const { kind, id, time } = info.event.extendedProps as {
			kind: string;
			id: string;
			time?: number;
		};
		const { start, end, allDay } = info.event;
		const oldStart = info.oldEvent.start!;
		info.revert(); // the store re-renders the calendar
		if (!start) return;
		if (kind === 'draft' && ui.draft) {
			Object.assign(ui.draft, {
				start: iso(start, allDay),
				end: end ? iso(end, allDay) : undefined,
				allDay
			});
			return;
		}
		if (kind === 'task') {
			if (info.event.id.startsWith('deadline:'))
				return update('tasks', id, { deadline: localIso(start, true) });
			return update('tasks', id, { start: iso(start, allDay), end: end ? iso(end, allDay) : null });
		}
		const own = sourceOf(kind);
		if (own) return own.move?.(id, start, end);
		if (kind === 'event') await moveEvent(db.events.items[id], oldStart, start, end, allDay, time);
	}

	// Rebuilt only when firstDay changes; everything else is read untracked: render() runs the
	// event-source functions synchronously, which made ui.draft/events/tasks dependencies, so
	// every new draft rebuilt the calendar on today's date.
	let lastDate: Date | undefined;
	$effect(() => {
		const firstDay = settings().firstDay;
		return untrack(() => setup(firstDay));
	});

	function setup(firstDay: number | undefined) {
		cal = new Calendar(el, {
			...(savedView() === 'month'
				? { initialDate: addWeeks(lastDate ?? new Date(), -BEFORE) }
				: lastDate
					? { initialDate: lastDate }
					: savedView() === ROLLING && { initialDate: yesterday() }),
			plugins: [dayGrid, timeGrid, interaction, forma],
			initialView: savedView(),
			headerToolbar: false,
			eventContent: entryContent,
			backgroundEventContent: entryContent,
			eventClass: entryClass,
			backgroundEventClass: entryClass,
			allDayText: 'all day',
			dayHeaderAlign: 'start',
			dayLaneClass: dayClass,
			dayCellClass: dayClass,
			nowIndicatorLineClass: 'cal-now',
			nowIndicatorDotClass: 'cal-now-dot',
			slotMinHeight: 28, // 56px per hour, as in the design
			// the grid after the ShellCalendar board (layout.css): no frame, hour lines only, the
			// labels centred on their line, events inset 4px/8px in the lane
			tableClass: 'cal-table',
			slotLaneClass: ({ isMinor }) => (isMinor ? 'cal-minor' : ''),
			slotHeaderClass: 'cal-slot',
			slotHeaderInnerClass: 'cal-slot-label',
			allDayHeaderClass: 'cal-allday-h',
			allDayHeaderInnerClass: 'cal-allday-label',
			allDayDividerClass: 'cal-allday-div',
			dayHeaderClass: 'cal-dh',
			dayHeaderDividerClass: 'cal-dh-div',
			dayLaneInnerClass: 'cal-lane',
			dayCellBottomClass: 'cal-cell-bottom',
			slotHeaderDividerClass: 'cal-gutter-div',
			dayHeaderContent: ({ date, isToday: today, view: v, text }) =>
				v.type.startsWith('timeGrid')
					? {
							html: `<span class="dh"><span class="dh-wd">${format(date, 'EEE')}</span><span class="dh-n${today ? ' dh-today' : ''}">${format(date, 'd')}</span>${dayTag(date, v.type)}</span>`
						}
					: { html: `<span class="dh-m">${text}</span>` },
			views: {
				timeGrid: { dayMaxEventRows: 2 },
				[ROLLING]: { type: 'timeGrid', duration: { days: 5 }, dateIncrement: { days: 1 } },
				// one continuous list of weeks, scrolled vertically (see onMonthScroll)
				month: {
					type: 'dayGrid',
					duration: { weeks: 26 },
					dateIncrement: { weeks: 4 },
					dateAlignment: 'week',
					expandRows: false,
					dayMaxEvents: 3,
					dayHeaderFormat: { weekday: 'short' },
					dayCellTopContent: ({ date, isToday: today }) => ({ html: monthDay(date, today) }),
					dayRowClass: 'cal-week'
				}
			},
			height: '100%',
			firstDay,
			nowIndicator: true,
			navLinks: true,
			selectable: true,
			selectMirror: true,
			editable: true,
			droppable: true,
			snapDuration: '00:15',
			slotDuration: '00:30',
			scrollTime: '07:00',
			slotHeaderFormat: { hour: '2-digit', minute: '2-digit', hour12: false },
			eventTimeFormat: { hour: '2-digit', minute: '2-digit', hour12: false },
			eventSources: [
				{
					id: 'local',
					events: async (info: { start: Date; end: Date }) =>
						$state.snapshot([
							...taskEntries(),
							...events.flatMap((e) => eventToFc(e, info.start, info.end, colorOf(e))),
							...sourceEntries(),
							...(ui.draft?.start
								? [
										{
											id: 'draft',
											title: ui.draft.title,
											start: ui.draft.start,
											end: ui.draft.end,
											allDay: !!ui.draft.allDay,
											extendedProps: { kind: 'draft' }
										}
									]
								: [])
						]) as never
				},
				{
					id: 'feeds',
					events: async (info: { startStr: string; endStr: string }) => {
						const list = await api<FeedEvent[]>(
							`/api/feed_event?start=${info.startStr}&end=${info.endStr}`
						);
						return list
							.filter((f) => {
								const feed = db.feeds.items[f.feedId];
								return feed && feedVisible(feed, ui.project);
							})
							.map((f) => ({
								id: `feed:${f.id}`,
								title: f.title,
								start: f.start,
								end: f.end,
								allDay: f.allDay,
								editable: false,
								...(db.feeds.items[f.feedId].color && { color: db.feeds.items[f.feedId].color }),
								className: f.tentative ? 'feed-event tentative' : 'feed-event',
								extendedProps: { kind: 'feed', doc: f }
							}));
					}
				}
			],
			// only a draft: the event is stored when the editor's "Create" is pressed
			select: ({ start, end, allDay }) => {
				cal!.unselect();
				if (sources.some((x) => x.select?.(start, end))) return;
				ui.event = null;
				ui.task = null;
				onFeedEvent?.(null);
				ui.draft = {
					title: 'New event',
					start: iso(start, allDay),
					end: iso(end, allDay),
					allDay,
					projectId: ui.project
				};
			},
			backgroundEventDidMount: ({ el, event }) => {
				if (event.extendedProps.kind === 'task') el.dataset.taskId = event.extendedProps.id;
			},
			eventClick: ({ event }) => {
				// one floating panel at a time
				const p = event.extendedProps;
				if (p.kind === 'draft') return;
				const own = sourceOf(p.kind);
				if (own) return void own.open?.(p.id);
				ui.task = null;
				ui.event = null;
				if (p.kind === 'task') ui.task = p.id;
				else if (p.kind === 'event')
					ui.event = { id: p.id, occurrence: event.start?.toISOString(), time: p.time };
				onFeedEvent?.(p.kind === 'feed' ? p.doc : null);
			},
			eventDragStart: ({ event }) => {
				if (event.extendedProps.kind === 'task' && event.id.startsWith('task:')) onTaskDrag?.(true);
			},
			eventDrop: onMove,
			eventResize: onMove,
			eventReceive: (info) => {
				const { start, end, allDay } = info.event;
				const id = info.event.extendedProps.taskId as string;
				info.event.remove();
				if (start)
					update('tasks', id, { start: iso(start, allDay), end: end ? iso(end, allDay) : null });
			},
			eventDragStop: ({ event, jsEvent }) => {
				// dropping a scheduled task back onto the task panel unschedules it
				onTaskDrag?.(false);
				const r = dragSource?.getBoundingClientRect();
				const p = event.extendedProps;
				if (
					r &&
					p.kind === 'task' &&
					event.id.startsWith('task:') &&
					jsEvent.clientX >= r.left &&
					jsEvent.clientX <= r.right &&
					jsEvent.clientY >= r.top &&
					jsEvent.clientY <= r.bottom
				)
					update('tasks', p.id, { start: null, end: null });
			},
			datesSet: ({ view }) => {
				localStorage.setItem('calView', view.type);
				if (view.type !== viewType) {
					viewType = view.type;
					cal?.getEventSourceById('local')?.refetch();
				}
				el.classList.toggle('cal-month', view.type === 'month');
				ui.calRange =
					view.type === 'month' ? null : { start: view.currentStart, end: view.currentEnd };
				setTitle();
				requestAnimationFrame(setTitle);
			}
		});
		cal.render();
		if (cal.view.type === 'month') openWeek(lastDate ?? new Date());
		el.addEventListener('scroll', onMonthScroll, true);
		el.addEventListener('pointermove', onTaskHover);
		el.addEventListener('pointerleave', onTaskHover);
		el.addEventListener('pointermove', onGhost);
		el.addEventListener('pointerleave', onGhost);
		el.addEventListener('pointerdown', onGhost);
		el.addEventListener('scroll', onGhost, true);
		for (const t of ['pointerdown', 'mousedown', 'click'])
			window.addEventListener(t, onCapture, true);
		const keys = bindKeys({
			t: goToday,
			...Object.fromEntries(views.map((v) => [v.key, () => showView(v.type)])),
			j: () => step(1),
			k: () => step(-1)
		});
		return () => {
			keys();
			el.removeEventListener('scroll', onMonthScroll, true);
			el.removeEventListener('pointermove', onTaskHover);
			el.removeEventListener('pointerleave', onTaskHover);
			el.removeEventListener('pointermove', onGhost);
			el.removeEventListener('pointerleave', onGhost);
			el.removeEventListener('pointerdown', onGhost);
			el.removeEventListener('scroll', onGhost, true);
			for (const t of ['pointerdown', 'mousedown', 'click'])
				window.removeEventListener(t, onCapture, true);
			// the month view keeps the week at its top (its range starts weeks earlier)
			const top = cal?.view.type === 'month' && topWeek();
			lastDate = top ? new Date(`${top.key}T00:00`) : cal?.getDate();
			cal?.destroy();
		};
	}

	// re-render local entries whenever the store (or the draft) changes
	$effect(() => {
		void [events, tasks, $state.snapshot(ui.draft), sourceEntries()];
		cal?.getEventSourceById('local')?.refetch();
	});

	// refetch external events after a feed sync / feed edit / focus change
	$effect(() => {
		void [
			ui.project,
			JSON.stringify(
				db.feeds.all.map((f) => [f.lastSync, f.color, f.show, f.projectIds, f.enabled])
			)
		];
		cal?.getEventSourceById('feeds')?.refetch();
	});

	$effect(() => {
		if (ui.calendarDate && cal) {
			if (cal.view.type === 'month') goMonth(new Date(ui.calendarDate));
			else cal.gotoDate(ui.calendarDate);
			ui.calendarDate = null;
		}
	});

	$effect(() => {
		if (!dragSource) return;
		const d = new Draggable(dragSource, {
			itemSelector: '[data-task]',
			eventData: (item) => {
				const t = db.tasks.items[item.dataset.task!];
				return {
					title: t?.title,
					duration: { minutes: t?.estimate || 60 },
					extendedProps: { taskId: t?.id }
				};
			}
		});
		return () => d.destroy();
	});
</script>

<div class="flex h-full min-h-0 flex-col">
	<header
		class="relative z-3 flex min-h-15 flex-wrap items-center gap-x-1.5 gap-y-2 border-b py-2.5 pr-4 pl-3"
	>
		<Switcher />
		{#if !ui.focus}<span aria-hidden="true" class="mx-2.5 h-6 w-px bg-border"></span>{/if}
		<!-- the navigation sits with the date it moves -->
		<div class="flex items-center gap-0.5">
			<Button
				size="icon-sm"
				variant="ghost"
				aria-label="Previous"
				title="Previous (k)"
				onclick={() => step(-1)}><ChevronLeft /></Button
			>
			<Button variant="ghost" size="sm" class="px-2.5" title="Today (t)" onclick={goToday}
				>Today</Button
			>
			<Button
				size="icon-sm"
				variant="ghost"
				aria-label="Next"
				title="Next (j)"
				onclick={() => step(1)}><ChevronRight /></Button
			>
		</div>
		<h1 class="ml-1.5 text-[17px] font-semibold tracking-tight">{title}</h1>
		{#if subtitle}<span class="ml-1 text-[13px] text-muted-foreground">{subtitle}</span>{/if}
		<div class="grow"></div>
		<div role="group" aria-label="View" class="flex rounded-[9px] bg-muted p-[3px]">
			{#each views as v (v.type)}
				<button
					aria-pressed={view === v.type}
					title="{v.label} ({v.key})"
					class="h-7 rounded-md px-3 text-[13px] whitespace-nowrap text-muted-foreground transition-colors aria-pressed:bg-background aria-pressed:font-medium aria-pressed:text-foreground aria-pressed:shadow-xs"
					onclick={() => showView(v.type)}>{v.label}</button
				>
			{/each}
		</div>
		<DropdownMenu.Root>
			<DropdownMenu.Trigger
				class="grid size-8.5 place-items-center rounded-lg text-muted-foreground outline-hidden hover:bg-muted hover:text-foreground focus-visible:ring-2 focus-visible:ring-ring/50"
				title="More: search, tasks, daily note"
				aria-label="More"><Ellipsis class="size-4" /></DropdownMenu.Trigger
			>
			<DropdownMenu.Content align="end" class="w-56">
				<DropdownMenu.Item onSelect={() => (ui.palette = true)}
					><Search />Search<DropdownMenu.Shortcut>Ctrl K</DropdownMenu.Shortcut></DropdownMenu.Item
				>
				{#if featureOn('tasks')}
					<DropdownMenu.Separator />
					<DropdownMenu.CheckboxItem checked={showTasks} onCheckedChange={toggleTasks}
						>Tasks in the calendar</DropdownMenu.CheckboxItem
					>
				{/if}
				{#if service('openDailyNote')}
					<DropdownMenu.Separator />
					<DropdownMenu.Item onSelect={() => cal && service('openDailyNote')?.(cal.getDate())}
						><FileText />Daily note of this day</DropdownMenu.Item
					>
				{/if}
			</DropdownMenu.Content>
		</DropdownMenu.Root>
		{#if aside && slot('calendarAside').length && !ui.focus}
			<Button
				size="icon-sm"
				variant="ghost"
				class="size-8.5 rounded-lg text-muted-foreground aria-pressed:bg-muted aria-pressed:text-foreground"
				aria-pressed={ui.calPane}
				aria-label="Tasks pane"
				title={ui.calPane ? 'Hide the tasks pane' : 'Show the tasks pane'}
				onclick={() => setCalPane(!ui.calPane)}><PanelRight /></Button
			>
		{/if}
	</header>
	{#each sources as x (x.kind)}{#if x.banner}<x.banner />{/if}{/each}
	<div class="flex min-h-0 flex-1">
		<div bind:this={wrap} class="relative min-h-0 min-w-0 flex-1 overflow-hidden">
			<div bind:this={el} class="cal h-full"></div>
			{#if ghost}
				<div
					aria-hidden="true"
					class="pointer-events-none absolute z-10 flex items-start gap-1.5 rounded-lg border border-dashed border-line2 px-2.5 py-1.5 text-[11.5px] text-muted-foreground tabular-nums"
					style:left="{ghost.left}px"
					style:top="{ghost.top}px"
					style:width="{ghost.width}px"
					style:height="{ghost.height}px"
				>
					<Plus class="mt-px size-3.25" />{ghost.label}
				</div>
			{/if}
		</div>
		{@render aside?.()}
	</div>
</div>
