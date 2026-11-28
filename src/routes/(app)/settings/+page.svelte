<script lang="ts">
	// Settings: a page with its sections on the left (the switcher on top, as on Notes and Mail) and
	// the open one in `#<tab>`; changes save as they are made.
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { slot } from '#lib/slots.svelte.ts';
	import type { SettingsTab } from '#lib/modules.ts';
	import Switcher from '#lib/components/app/Switcher.svelte';
	import SlidersHorizontal from '@lucide/svelte/icons/sliders-horizontal';
	import Tag from '@lucide/svelte/icons/tag';
	import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
	import Categories from '#lib/components/settings/Categories.svelte';
	import General from '#lib/components/settings/General.svelte';

	const CORE: SettingsTab[] = [
		{
			id: 'general',
			label: 'General',
			icon: SlidersHorizontal,
			component: General,
			order: 0,
			description: 'How the app behaves everywhere, and which parts of it you use.'
		},
		{
			id: 'categories',
			label: 'Categories',
			icon: Tag,
			component: Categories,
			order: 10,
			description:
				'A category colours an item ahead of its project. Use them for kinds of things that cut across projects.'
		}
	];
	// the modules' tabs (only of those that are on); one tab per id (Calendars comes from two)
	const tabs = $derived(
		[...CORE, ...slot('settingsTabs')]
			.filter((t, i, all) => all.findIndex((x) => x.id === t.id) === i)
			.sort((a, b) => a.order - b.order)
			.map((t) => ({ ...t, warning: t.warn?.() }))
	);
	// an unknown tab shows the first one
	const shown = $derived(tabs.find((t) => t.id === page.url.hash.slice(1)) ?? tabs[0]);
	// keeps the focus on the tablist (arrow keys) and the scroll position
	const pick = (id: string) => goto(`#${id}`, { replace: true, reset: false });

	/** Arrow keys move between the tabs (vertical tablist). */
	function onkeydown(e: KeyboardEvent) {
		const step = { ArrowDown: 1, ArrowUp: -1 }[e.key];
		if (!step) return;
		e.preventDefault();
		const list = e.currentTarget as HTMLElement;
		const i = tabs.findIndex((t) => t.id === shown.id);
		void pick(tabs[(i + step + tabs.length) % tabs.length].id).then(() =>
			list.querySelector<HTMLElement>('[aria-selected=true]')?.focus()
		);
	}
</script>

<svelte:head><title>Settings · Commonplace</title></svelte:head>

<div class="flex min-h-0 flex-1 text-[13px] leading-[1.45]">
	<nav aria-label="Settings" class="flex w-62 shrink-0 flex-col border-r bg-panel">
		<div class="relative z-3 flex h-15 shrink-0 items-center border-b px-3">
			<Switcher project={false} />
		</div>
		<div class="flex flex-1 flex-col gap-3.5 px-2.5 pt-3.5 pb-4">
			<!-- svelte-ignore a11y_interactive_supports_focus -->
			<div
				role="tablist"
				aria-orientation="vertical"
				aria-label="Settings sections"
				class="flex flex-col gap-0.5"
				{onkeydown}
			>
				{#each tabs as t (t.id)}
					{@const on = shown.id === t.id}
					<button
						role="tab"
						id="tab-{t.id}"
						aria-selected={on}
						aria-controls="settings-panel"
						tabindex={on ? 0 : -1}
						class="flex h-9 items-center gap-2.5 rounded-lg px-2.5 text-left {on
							? 'bg-muted font-medium'
							: 'text-muted-foreground hover:bg-muted/60 hover:text-foreground'}"
						onclick={() => pick(t.id)}
					>
						<t.icon class="size-4 shrink-0" />
						<span class="flex-1 truncate">{t.label}</span>
						{#if t.warning}
							<TriangleAlert
								class="size-3.5 shrink-0 text-muted-foreground"
								role="img"
								aria-label={t.warning}
							/>
						{/if}
					</button>
				{/each}
			</div>
			<div class="flex-1"></div>
			<p class="m-0 px-2.5 text-[11.5px] text-muted-foreground">
				Changes are saved as you make them.
			</p>
		</div>
	</nav>

	<main class="min-w-0 flex-1 overflow-y-auto">
		<div
			id="settings-panel"
			role="tabpanel"
			aria-labelledby="tab-{shown.id}"
			class="flex max-w-195 flex-col gap-10 px-[clamp(16px,4vw,56px)] pt-11 pb-18"
		>
			<header class="flex flex-col gap-1.5">
				<h1 class="m-0 text-2xl font-semibold tracking-[-0.02em]">{shown.label}</h1>
				{#if shown.description}
					<p class="m-0 text-[13.5px] text-muted-foreground">{shown.description}</p>
				{/if}
			</header>
			{#key shown.id}<shown.component />{/key}
		</div>
	</main>
</div>
