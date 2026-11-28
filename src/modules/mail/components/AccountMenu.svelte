<script lang="ts">
	// Which inbox the list shows: all of them or one account, with their unread counts.
	import * as DropdownMenu from '#lib/components/ui/dropdown-menu/index.ts';
	import { accounts, unread } from '#modules/mail/mail.svelte.ts';
	import AccountMark from './AccountMark.svelte';
	import Inbox from '@lucide/svelte/icons/inbox';
	import Check from '@lucide/svelte/icons/check';
	import ChevronDown from '@lucide/svelte/icons/chevron-down';

	let {
		account,
		href,
		class: className = ''
	}: {
		account: string | null;
		/** The list of an account (null = all inboxes), keeping the view. */
		href: (account: string | null) => string;
		class?: string;
	} = $props();

	const list = $derived(accounts());
	const label = $derived(list.find((a) => a.id === account)?.name ?? 'All inboxes');
	const items = $derived([
		{ id: null, name: 'All inboxes' },
		...list.map((a) => ({ id: a.id as string | null, name: a.name }))
	]);
</script>

<DropdownMenu.Root>
	<DropdownMenu.Trigger
		class="flex min-w-0 items-center gap-1 rounded-md px-1.5 outline-hidden hover:bg-muted focus-visible:ring-2 focus-visible:ring-ring/50 {className}"
		title="Account"
	>
		<span class="truncate">{label}</span><ChevronDown class="size-3 shrink-0" />
	</DropdownMenu.Trigger>
	<DropdownMenu.Content align="start" class="w-60">
		{#each items as it, i (it.id)}
			{@const n = unread(it.id)}
			{#if i === 1}<DropdownMenu.Separator />{/if}
			<DropdownMenu.Item>
				{#snippet child({ props })}
					<a href={href(it.id)} {...props}>
						{#if it.id}<AccountMark account={list.find((a) => a.id === it.id)} />{:else}<Inbox
							/>{/if}
						<span class="flex-1 truncate">{it.name}</span>
						{#if n}<span class="text-[11px] text-muted-foreground tabular-nums">{n}</span>{/if}
						{#if it.id === account}<Check class="size-3.5" />{/if}
					</a>
				{/snippet}
			</DropdownMenu.Item>
		{/each}
	</DropdownMenu.Content>
</DropdownMenu.Root>
