<script lang="ts">
	// Beside the calendar: open tasks by when they are due; drag them onto the grid to schedule,
	// drop a scheduled one back here to unschedule (the calendar's Draggable uses `onpanel`'s element).
	import TaskItem from './TaskItem.svelte';
	import MonthOverview from './MonthOverview.svelte';
	import { Button } from '#lib/components/ui/button/index.ts';
	import { db } from '#lib/data.svelte.ts';
	import { due, isOpen, localIso } from '#lib/tasks.ts';
	import { inFocus, setCalPane, ui } from '#lib/ui.svelte.ts';
	import type { Task } from '#lib/types.ts';
	import ChevronsRight from '@lucide/svelte/icons/chevrons-right';
	import CalendarX from '@lucide/svelte/icons/calendar-x';

	let {
		unscheduling,
		onpanel
	}: { unscheduling: boolean; onpanel: (el: HTMLElement | undefined) => void } = $props();

	let panel: HTMLElement | undefined = $state();
	$effect(() => onpanel(panel));

	// open tasks by when they are due (deadline, else start), then the ones without a start
	const open = $derived(db.tasks.all.filter((t) => isOpen(t) && !t.parentId && inFocus(t)));
	const sections = $derived.by(() => {
		const today = localIso(new Date(), true);
		const day = (t: Task) => localIso(due(t)!, true);
		const dated = open.filter(due).sort((a, b) => due(a)!.getTime() - due(b)!.getTime());
		return [
			{ title: 'Overdue', tasks: dated.filter((t) => day(t) < today) },
			{ title: 'Today', tasks: dated.filter((t) => day(t) === today) },
			{ title: 'Upcoming', tasks: dated.filter((t) => day(t) > today) },
			{
				title: 'Unscheduled',
				tasks: open.filter((t) => !due(t)).sort((a, b) => (a.priority ?? 9) - (b.priority ?? 9))
			}
		].filter((s) => s.tasks.length);
	});
</script>

{#if ui.calPane && !ui.focus}
	<aside
		bind:this={panel}
		aria-label="Month and tasks"
		class="relative flex w-70 shrink-0 flex-col gap-3.5 overflow-y-auto border-l px-2.5 pt-3 pb-3.5 text-[13px]"
	>
		<MonthOverview />
		<div class="mx-1.5 h-px shrink-0 bg-border"></div>
		<div class="flex items-center pr-1.5 pl-2">
			<h2 class="grow text-[13px] font-semibold">Tasks</h2>
			<Button
				size="icon-xs"
				variant="ghost"
				class="text-muted-foreground"
				aria-label="Hide tasks pane"
				onclick={() => setCalPane(false)}><ChevronsRight /></Button
			>
		</div>
		<div class="flex flex-col gap-3">
			{#each sections as s (s.title)}
				<div class="flex flex-col gap-px">
					<h3 class="px-1.5 pb-1 text-[11.5px] font-medium text-muted-foreground">{s.title}</h3>
					{#each s.tasks as t (t.id)}<TaskItem task={t} nested={false} brief />{/each}
				</div>
			{:else}
				<p class="px-1.5 text-[13px] text-muted-foreground">No open tasks.</p>
			{/each}
		</div>
		<div class="grow"></div>
		<p class="m-0 px-2 text-[11.5px] text-muted-foreground">
			Drag onto the calendar to schedule. Drop back here to unschedule.
		</p>
		{#if unscheduling}
			<!-- a scheduled task is dragged in the grid: the whole pane is the target -->
			<div
				class="pointer-events-none absolute inset-2 flex flex-col items-center justify-center gap-2 rounded-lg border-[1.5px] border-dashed border-foreground bg-muted p-3 text-center"
			>
				<CalendarX class="size-5" />
				<div class="font-semibold">Drop to unschedule</div>
				<div class="text-[11.5px] text-muted-foreground">
					Start and end are cleared. The deadline stays.
				</div>
			</div>
		{/if}
	</aside>
{/if}
