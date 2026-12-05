<script lang="ts">
	// The switcher at the left of every page's top bar (it replaced the sidebar). The app opens on
	// hover with a mouse and on a tap: a pane swells out of the page corner with the other apps as
	// tiles, or the name becomes a wheel that rolls in place (Settings › General). Beside it the
	// project focus, a dropdown that only a click opens, then the modules' `status` (pomodoro time).
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { create, db, settings } from '#lib/data.svelte.ts';
	import { setProject, ui } from '#lib/ui.svelte.ts';
	import { slot } from '#lib/slots.svelte.ts';
	import { apps, appTitle, currentApp, type App } from '#lib/apps.svelte.ts';
	import { toggle, tree } from '#lib/tree-state.svelte.ts';
	import { ask } from '#lib/choice.svelte.ts';
	import { inApp } from '#lib/native.ts';
	import AppInset from './AppInset.svelte';
	import * as DropdownMenu from '#lib/components/ui/dropdown-menu/index.ts';
	import ProjectIcon from './ProjectIcon.svelte';
	import Ellipsis from '@lucide/svelte/icons/ellipsis';
	import ChevronDown from '@lucide/svelte/icons/chevron-down';
	import ChevronRight from '@lucide/svelte/icons/chevron-right';
	import Check from '@lucide/svelte/icons/check';
	import Plus from '@lucide/svelte/icons/plus';
	import ArrowUpRight from '@lucide/svelte/icons/arrow-up-right';

	/** `project`: show the project focus (not on the settings page). */
	let { project = true }: { project?: boolean } = $props();
	/** In the iPad app its sidebar switches apps: only the project focus is left. */
	const native = inApp();

	// The pane starts at the page corner: the trigger sits 10px below the top and 12px in.
	const TOP = 10;
	const LEFT = 12;

	const list = $derived(apps());
	const cur = $derived(currentApp(list));
	const roll = $derived(settings().switcher === 'roll');
	const tiles = $derived(list.filter((a) => a.tile && a !== cur).slice(0, 4));

	let open = $state(false);
	/** Roll in place: the app the wheel stands on (null = the current one). */
	let idx: number | null = $state(null);
	let trigW = $state(120);
	let enterAt = 0;
	let wheelAt = 0;

	const at = $derived(idx ?? Math.max(0, list.indexOf(cur)));
	const shown = $derived(roll && open ? list[at] : cur);
	const size = $derived.by(() => {
		const n = tiles.length + 1;
		const [w, h] = roll ? [LEFT + 44 + 180 + 10, TOP + 40 + 60 + 34] : [LEFT + n * 76 + 6, 130];
		return { w: Math.max(w, LEFT + trigW + 10), h };
	});
	const closedScale = $derived(
		`scale(${((LEFT + trigW) / size.w).toFixed(3)}, ${((TOP + 50) / size.h).toFixed(3)})`
	);

	function close() {
		open = false;
		idx = null;
	}
	// a new page closes it
	$effect(() => {
		void page.url.pathname;
		close();
	});

	function enter(e: PointerEvent) {
		if (e.pointerType !== 'mouse' || open) return;
		enterAt = Date.now();
		open = true;
	}
	function tap() {
		// the click that follows the hover that opened it
		if (Date.now() - enterAt < 600) return;
		if (open) close();
		else open = true;
	}
	function rollBy(dir: number) {
		idx = Math.max(0, Math.min(list.length - 1, at + dir));
	}
	function onkeydown(e: KeyboardEvent) {
		if (!open) return;
		if (e.key === 'Escape') {
			e.stopPropagation();
			close();
		} else if (roll && (e.key === 'ArrowDown' || e.key === 'ArrowUp')) {
			e.preventDefault();
			rollBy(e.key === 'ArrowDown' ? 1 : -1);
		}
	}
	function onwheel(e: WheelEvent) {
		if (!roll || !open) return;
		const now = Date.now();
		if (now - wheelAt < 140 || Math.abs(e.deltaY) < 4) return;
		wheelAt = now;
		rollBy(e.deltaY > 0 ? 1 : -1);
	}
	function launch(a: App, e?: MouseEvent) {
		if (a.href) return; // the link navigates
		e?.preventDefault();
		close();
		a.run?.();
	}
	function more() {
		close();
		ui.apps = true;
	}

	// Projects: ungrouped first, then the groups by name, then the archived ones (closed until
	// opened: their flag in `tree.collapsed` means "open").
	const sorted = $derived(db.projects.all.toSorted((a, b) => a.name.localeCompare(b.name)));
	const groups = $derived.by(() => {
		const live = sorted.filter((p) => !p.archived);
		const archived = sorted.filter((p) => p.archived);
		return [
			...[...Map.groupBy(live, (p) => p.group ?? '')]
				.sort(([a], [b]) => a.localeCompare(b))
				.map(([name, ps]) => {
					const key = `group:${name}`;
					return { key, name, list: ps, open: !name || !tree.collapsed[key] };
				}),
			...(archived.length
				? [{ key: 'archived', name: 'Archived', list: archived, open: !!tree.collapsed.archived }]
				: [])
		];
	});
	const focused = $derived(ui.project ? db.projects.items[ui.project] : undefined);

	async function addProject() {
		const name = await ask('New project', { placeholder: 'Project name', label: 'Create' });
		if (!name) return;
		const p = await create('projects', { name });
		goto(`/projects/${p.id}`);
	}
</script>

{#snippet option(id: string | null, label: string, indent = false)}
	{@const p = id ? db.projects.items[id] : undefined}
	<DropdownMenu.Item
		class="h-8.5 gap-2.5 rounded-lg px-2.5 text-[13px] {ui.project === id
			? 'font-medium'
			: ''} {indent ? 'pl-7' : ''}"
		onSelect={() => setProject(id)}
	>
		<span class="flex w-4 justify-center">
			{#if p}<ProjectIcon icon={p.icon} color={p.color} />{:else}<span
					class="size-2.25 rounded-full border-[1.5px] border-muted-foreground"
				></span>{/if}
		</span>
		<span class="flex-1 truncate">{label}</span>
		{#if ui.project === id}<Check class="size-3.5" />{/if}
	</DropdownMenu.Item>
{/snippet}

{#if !ui.focus}
	<div class="flex shrink-0 items-center gap-0.5 text-[13px]">
		<AppInset />
		{#if !native}<div
				class="relative {open ? 'z-30' : 'z-[1]'}"
				role="presentation"
				onpointerleave={(e) => e.pointerType === 'mouse' && close()}
				onfocusout={(e) => !e.currentTarget.contains(e.relatedTarget as Node) && close()}
				{onkeydown}
				{onwheel}
			>
				<div
					aria-hidden="true"
					class="sw-pane absolute rounded-br-2xl bg-panel"
					style:top="-{TOP}px"
					style:left="-{LEFT}px"
					style:width="{size.w}px"
					style:height="{size.h}px"
					style:transform={open ? 'none' : closedScale}
					style:opacity={open ? 1 : 0}
					style:pointer-events={open ? 'auto' : 'none'}
				></div>

				<button
					bind:offsetWidth={trigW}
					class="relative flex h-10 items-center gap-2.5 rounded-[10px] pr-2.5 pl-1.5 transition-colors {open
						? ''
						: 'hover:bg-muted'}"
					aria-haspopup="true"
					aria-expanded={open}
					title="Switch app"
					onpointerenter={enter}
					onclick={tap}
				>
					<span class="grid size-7 shrink-0 place-items-center rounded-lg bg-muted"
						><shown.icon class="size-4" /></span
					>
					<span
						class="text-sm font-semibold whitespace-nowrap"
						style:visibility={roll && open ? 'hidden' : 'visible'}>{cur.label}</span
					>
				</button>

				{#if roll}
					<!-- the name as a wheel: the next names peek below -->
					<div
						class="absolute top-0 left-11 h-25 w-45 overflow-hidden"
						style:pointer-events={open ? 'auto' : 'none'}
						style:opacity={open ? 1 : 0}
					>
						{#each list as a, i (a.label)}
							{@const d = i - at}
							{@const live = open && d >= 0 && d <= 2}
							<svelte:element
								this={a.href ? 'a' : 'button'}
								href={a.href}
								role={a.href ? undefined : 'button'}
								tabindex={open && d === 0 ? 0 : -1}
								aria-current={a === cur ? 'page' : undefined}
								title={appTitle(a)}
								class="sw-roll absolute top-0 left-0 flex h-10 items-center gap-2 text-sm font-semibold whitespace-nowrap"
								style:transform="translateY({d * 30}px)"
								style:opacity={!open ? 0 : d === 0 ? 1 : d === 1 ? 0.5 : d === 2 ? 0.22 : 0}
								style:pointer-events={live ? 'auto' : 'none'}
								onclick={(e: MouseEvent) => {
									if (i !== at) {
										e.preventDefault();
										idx = i;
									} else launch(a, e);
								}}
								>{a.label}{#if a.badge?.()}<span
										class="text-[11.5px] font-normal text-muted-foreground tabular-nums"
										>{a.badge?.()}</span
									>{/if}</svelte:element
							>
						{/each}
					</div>
					<div
						aria-hidden="true"
						class="sw-row absolute top-26 left-11 text-[11px] whitespace-nowrap text-muted-foreground"
						style:opacity={open ? 1 : 0}
					>
						Scroll or ↑ ↓ to roll, click to open
					</div>
				{:else}
					<div
						role="group"
						aria-label="Apps"
						class="sw-row absolute top-11.5 left-0 flex gap-1"
						style:opacity={open ? 1 : 0}
						style:transform={open ? 'none' : 'translateY(-8px) scale(.96)'}
						style:pointer-events={open ? 'auto' : 'none'}
					>
						{#each tiles as a (a.label)}
							{@const n = a.badge?.()}
							<a
								href={a.href}
								tabindex={open ? 0 : -1}
								title={appTitle(a)}
								class="relative flex h-16 w-18 flex-col items-center justify-center gap-1.5 rounded-[10px] text-xs text-muted-foreground transition-colors hover:bg-muted"
							>
								<a.icon class="size-5 text-foreground" />{a.label}
								{#if n}<span class="absolute top-1.5 right-2 text-[10.5px] tabular-nums">{n}</span
									>{/if}
							</a>
						{/each}
						<button
							tabindex={open ? 0 : -1}
							aria-haspopup="dialog"
							title="All apps"
							class="flex h-16 w-18 flex-col items-center justify-center gap-1.5 rounded-[10px] text-xs text-muted-foreground transition-colors hover:bg-muted"
							onclick={more}><Ellipsis class="size-5" />More</button
						>
					</div>
				{/if}
			</div>{/if}

		{#if project}
			{#if !native}<span aria-hidden="true" class="px-0.5 text-line2">/</span>{/if}
			<DropdownMenu.Root>
				<DropdownMenu.Trigger
					class="group flex h-8.5 items-center gap-1.75 rounded-lg px-2 whitespace-nowrap text-muted-foreground transition-colors hover:bg-muted data-[state=open]:bg-muted"
					title="Focus on a project (filters every view)"
				>
					{#if focused}
						<ProjectIcon icon={focused.icon} color={focused.color} class="size-3.5" />
						<span class="max-w-48 truncate text-foreground">{focused.name}</span>
					{:else}
						<span class="size-2 rounded-full border-[1.5px] border-muted-foreground"></span>
						<span>All projects</span>
					{/if}
					<ChevronDown class="size-3.5 transition-transform group-data-[state=open]:rotate-180" />
				</DropdownMenu.Trigger>
				<DropdownMenu.Content
					align="start"
					sideOffset={8}
					class="max-h-[70vh] w-65 rounded-xl p-1.5 text-[13px]"
				>
					{@render option(null, 'All projects')}
					{#each groups as g (g.key)}
						{#if g.name}
							<DropdownMenu.Item
								closeOnSelect={false}
								aria-expanded={g.open}
								class="h-8 gap-2.5 rounded-lg px-2.5 text-[13px] text-muted-foreground"
								onSelect={() => toggle(g.key)}
							>
								<span class="flex w-4 justify-center"
									><ChevronRight
										class="size-3.5 transition-transform {g.open ? 'rotate-90' : ''}"
									/></span
								>
								<span class="flex-1 truncate">{g.name}</span>
							</DropdownMenu.Item>
						{/if}
						{#if g.open}
							{#each g.list as p (p.id)}{@render option(p.id, p.name, !!g.name)}{/each}
						{/if}
					{/each}
					<DropdownMenu.Separator class="mx-1.5 my-1" />
					{#if focused}
						<DropdownMenu.Item
							class="h-8.5 gap-2.5 rounded-lg px-2.5 text-[13px] text-muted-foreground"
							onSelect={() => goto(`/projects/${focused.id}`)}
						>
							<ArrowUpRight />Open {focused.name}
						</DropdownMenu.Item>
					{/if}
					<DropdownMenu.Item
						class="h-8.5 gap-2.5 rounded-lg px-2.5 text-[13px] text-muted-foreground"
						onSelect={addProject}
					>
						<Plus />New project
					</DropdownMenu.Item>
				</DropdownMenu.Content>
			</DropdownMenu.Root>
		{/if}

		{#each slot('status') as Status, i (i)}<Status />{/each}
	</div>
{/if}

<style>
	.sw-pane {
		box-shadow: var(--swell);
		transform-origin: 0 0;
		transition:
			transform 0.26s cubic-bezier(0.2, 0.8, 0.2, 1),
			opacity 0.16s ease-out;
	}
	.sw-row {
		transition:
			opacity 0.18s ease-out,
			transform 0.26s cubic-bezier(0.2, 0.8, 0.2, 1);
	}
	[aria-expanded='true'] ~ .sw-row {
		transition-delay: 0.06s;
	}
	.sw-roll {
		transition:
			transform 0.28s cubic-bezier(0.2, 0.8, 0.2, 1),
			opacity 0.2s;
	}
	@media (prefers-reduced-motion: reduce) {
		.sw-pane,
		.sw-row,
		.sw-roll {
			transition: none;
		}
	}
</style>
