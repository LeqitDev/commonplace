<script lang="ts">
	// The triage's inbox tabs as pills: the chosen one grows and shows its name and unread count in
	// its colour (All in the ink), the others are icons with a dot while something is unread.
	import { TABS, type Tab } from '#modules/mail/triage/triage.ts';
	import { unread, unreadIn } from '#modules/mail/mail.svelte.ts';
	import Inbox from '@lucide/svelte/icons/inbox';
	import User from '@lucide/svelte/icons/user';
	import Package from '@lucide/svelte/icons/package';
	import Newspaper from '@lucide/svelte/icons/newspaper';
	import Megaphone from '@lucide/svelte/icons/megaphone';
	import type { Component } from 'svelte';

	let {
		tab,
		account,
		onpick
	}: { tab: Tab | ''; account: string | null; onpick: (t: Tab | '') => void } = $props();

	/** Fill and dot of each tab (the categories are the one place mail shows colour). */
	const LOOK: Record<Tab | '', { icon: Component; fill: string; dot: string }> = {
		'': { icon: Inbox, fill: 'var(--foreground)', dot: 'var(--foreground)' },
		personal: { icon: User, fill: '#2563eb', dot: '#3b82f6' },
		orders: { icon: Package, fill: '#c2410c', dot: '#ea7a2f' },
		news: { icon: Newspaper, fill: '#7c3aed', dot: '#9b6cf0' },
		ads: { icon: Megaphone, fill: '#15803d', dot: '#3f9a6b' }
	};
	const pills = $derived(
		[{ id: '' as const, label: 'All' }, ...TABS].map((t) => ({
			...t,
			...LOOK[t.id],
			n: t.id ? unreadIn(t.id, account) : unread(account)
		}))
	);
</script>

<div role="tablist" aria-label="Category" class="flex gap-1 px-3 pt-1.5 pb-3">
	{#each pills as p (p.id)}
		{@const on = tab === p.id}
		<button
			role="tab"
			aria-selected={on}
			aria-label="{p.label}{p.n ? `, ${p.n} unread` : ''}"
			title={p.label}
			class="pill flex h-8 min-w-8 items-center overflow-hidden rounded-full px-2 {on
				? 'grow justify-start gap-2'
				: 'shrink-0 basis-8 justify-center gap-0 text-muted-foreground hover:bg-muted'}"
			style:background={on ? p.fill : undefined}
			style:color={on ? (p.id ? '#ffffff' : 'var(--background)') : undefined}
			onclick={() => onpick(p.id)}
		>
			<span class="relative flex">
				<p.icon class="size-4" />
				{#if p.n}<span
						aria-hidden="true"
						class="absolute -top-0.5 -right-0.75 box-content size-1.25 rounded-full border-[1.5px]"
						style:background={on ? (p.id ? '#ffffff' : 'var(--background)') : p.dot}
						style:border-color={on ? p.fill : 'var(--panel)'}
					></span>{/if}
			</span>
			<span
				class="label flex items-baseline gap-1.5 overflow-hidden whitespace-nowrap"
				style:max-width={on ? '140px' : '0'}
				style:opacity={on ? 1 : 0}
				><span class="text-[13px] font-semibold">{p.label}</span>{#if p.n}<span
						class="text-xs tabular-nums opacity-75">{p.n}</span
					>{/if}</span
			>
		</button>
	{/each}
</div>

<style>
	.pill {
		transition:
			flex-grow 0.32s cubic-bezier(0.2, 0.8, 0.2, 1),
			background 0.2s,
			color 0.2s,
			gap 0.32s;
	}
	.label {
		transition:
			max-width 0.32s cubic-bezier(0.2, 0.8, 0.2, 1),
			opacity 0.2s;
	}
	@media (prefers-reduced-motion: reduce) {
		.pill,
		.label {
			transition: none;
		}
	}
</style>
