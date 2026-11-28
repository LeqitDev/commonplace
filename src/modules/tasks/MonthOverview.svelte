<script lang="ts">
	// The month on top of the tasks pane: the days the calendar shows are a band, days with events or
	// tasks have a dot, a click opens that day in the calendar (`ui.calendarDate`). It follows the
	// calendar's range (`ui.calRange`) and folds away (`localStorage.calMonth`).
	import { db, settings } from '#lib/data.svelte.ts';
	import { due, isOpen, localIso, occurrences, parseDate } from '#lib/tasks.ts';
	import { inFocus, ui } from '#lib/ui.svelte.ts';
	import {
		addDays,
		addMonths,
		format,
		isSameMonth,
		isToday,
		startOfMonth,
		startOfWeek
	} from 'date-fns';
	import ChevronLeft from '@lucide/svelte/icons/chevron-left';
	import ChevronRight from '@lucide/svelte/icons/chevron-right';

	let open = $state(localStorage.getItem('calMonth') !== 'hide');
	function fold() {
		open = !open;
		localStorage.setItem('calMonth', open ? 'show' : 'hide');
	}

	let month = $state(startOfMonth(new Date()));
	$effect(() => {
		const r = ui.calRange;
		if (r) month = startOfMonth(r.start);
	});

	const days = $derived.by(() => {
		const first = startOfWeek(month, { weekStartsOn: (settings().firstDay ?? 1) as 0 | 1 | 6 });
		return Array.from({ length: 42 }, (_, i) => addDays(first, i));
	});

	/** Days (local yyyy-MM-dd) with an event or a task in the six weeks shown. */
	const busy = $derived.by(() => {
		const from = days[0];
		const to = addDays(days[41], 1);
		const set = new Set<string>();
		const add = (d: Date) => d >= from && d < to && set.add(localIso(d, true));
		for (const e of db.events.all) {
			if (!inFocus(e)) continue;
			for (const t of [e, ...(e.times ?? [])]) {
				if (t.rrule)
					occurrences({ ...t, allDay: e.allDay, exdates: e.exdates }, from, to).forEach(add);
				else add(parseDate(t.start));
			}
		}
		for (const t of db.tasks.all) if (isOpen(t) && inFocus(t) && due(t)) add(due(t)!);
		return set;
	});

	const inRange = (d: Date) => !!ui.calRange && d >= ui.calRange.start && d < ui.calRange.end;
	const weekdays = $derived(days.slice(0, 7).map((d) => format(d, 'EEEEE')));
</script>

<section aria-label="Month overview" class="flex flex-col">
	<div class="flex items-center gap-0.5 pl-0.5">
		<button
			aria-expanded={open}
			class="flex h-8 grow items-center gap-1.5 rounded-lg px-1.5 hover:bg-muted"
			onclick={fold}
		>
			<ChevronRight
				class="size-3.25 text-muted-foreground transition-transform {open ? 'rotate-90' : ''}"
			/>
			<span class="font-semibold">{format(month, 'MMMM yyyy')}</span>
		</button>
		<button
			aria-label="Previous month"
			class="grid size-7.5 place-items-center rounded-md text-muted-foreground hover:bg-muted"
			onclick={() => (month = addMonths(month, -1))}><ChevronLeft class="size-3.5" /></button
		>
		<button
			aria-label="Next month"
			class="grid size-7.5 place-items-center rounded-md text-muted-foreground hover:bg-muted"
			onclick={() => (month = addMonths(month, 1))}><ChevronRight class="size-3.5" /></button
		>
	</div>
	<div class="month-fold grid {open ? 'grid-rows-[1fr]' : 'grid-rows-[0fr]'}">
		<div class="min-h-0 overflow-hidden">
			<div
				role="grid"
				aria-label={format(month, 'MMMM yyyy')}
				class="grid grid-cols-7 gap-y-0.5 px-0.5 pt-1.5 pb-0.5"
			>
				{#each weekdays as w, i (i)}
					<div class="grid h-6 place-items-center text-[11px] text-muted-foreground">{w}</div>
				{/each}
				{#each days as d, i (d.getTime())}
					{@const band = inRange(d)}
					{@const first = band && (i % 7 === 0 || !inRange(addDays(d, -1)))}
					{@const last = band && (i % 7 === 6 || !inRange(addDays(d, 1)))}
					{@const today = isToday(d)}
					<div
						class="flex justify-center {band ? 'bg-muted' : ''} {first
							? 'rounded-l-full'
							: ''} {last ? 'rounded-r-full' : ''}"
					>
						<button
							aria-label={format(d, 'EEEE, d MMMM yyyy')}
							aria-current={today ? 'date' : undefined}
							class="relative grid size-8 place-items-center rounded-full text-xs tabular-nums {today
								? 'bg-primary font-semibold text-primary-foreground'
								: isSameMonth(d, month)
									? 'hover:bg-muted'
									: 'text-muted-foreground opacity-60 hover:bg-muted'}"
							onclick={() => (ui.calendarDate = localIso(d, true))}
							>{format(
								d,
								'd'
							)}{#if busy.has(localIso(d, true)) && !today && isSameMonth(d, month)}<span
									aria-hidden="true"
									class="absolute bottom-1 left-1/2 size-0.75 -translate-x-1/2 rounded-full bg-current opacity-70"
								></span>{/if}</button
						>
					</div>
				{/each}
			</div>
		</div>
	</div>
</section>

<style>
	.month-fold {
		transition: grid-template-rows 0.26s cubic-bezier(0.2, 0.8, 0.2, 1);
	}
</style>
