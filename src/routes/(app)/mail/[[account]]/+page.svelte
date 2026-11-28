<script lang="ts">
	// Mail: list of conversations (one view of all inboxes or of one account) and the reading pane.
	import { untrack } from 'svelte';
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { bindKeys } from '#lib/shortcuts.ts';
	import { api, db, featureOn } from '#lib/data.svelte.ts';
	import { VIEWS, type MailView } from '#modules/mail/mail.ts';
	import {
		accounts,
		act,
		archive,
		mail,
		syncMail,
		unread,
		writeNew
	} from '#modules/mail/mail.svelte.ts';
	import PenLine from '@lucide/svelte/icons/pen-line';
	import { openSettings, ui } from '#lib/ui.svelte.ts';
	import MailList from '#modules/mail/components/MailList.svelte';
	import MailReader from '#modules/mail/components/MailReader.svelte';
	import { Button } from '#lib/components/ui/button/index.ts';
	import RefreshCw from '@lucide/svelte/icons/refresh-cw';
	import type { MailThreadRow } from '#lib/types.ts';
	import { device, triage } from '#modules/mail/triage/triage.svelte.ts';
	import { isTab, type Tab } from '#modules/mail/triage/triage.ts';
	import * as DropdownMenu from '#lib/components/ui/dropdown-menu/index.ts';
	import ChevronDown from '@lucide/svelte/icons/chevron-down';
	import Check from '@lucide/svelte/icons/check';
	import TriangleAlert from '@lucide/svelte/icons/triangle-alert';
	import Search from '@lucide/svelte/icons/search';
	import Switcher from '#lib/components/app/Switcher.svelte';
	import AccountMenu from '#modules/mail/components/AccountMenu.svelte';
	import TabPills from '#modules/mail/components/TabPills.svelte';

	const PAGE = 50;
	const account = $derived(page.params.account ?? null);
	const view = $derived((page.url.searchParams.get('view') ?? 'inbox') as MailView);
	const open = $derived(page.url.searchParams.get('m'));
	const syncing = $derived(
		account ? !!mail.syncing[account] : accounts().some((a) => mail.syncing[a.id])
	);

	// the inbox tabs of the triage: All, Personal, Orders, News, Ads (remembered per browser)
	const TAB_KEY = 'mail:tab';
	let tab = $state<Tab | ''>(
		(() => {
			try {
				const v = localStorage.getItem(TAB_KEY);
				return isTab(v) ? v : '';
			} catch {
				return '';
			}
		})()
	);
	function setTab(v: Tab | '') {
		tab = v;
		try {
			localStorage.setItem(TAB_KEY, v);
		} catch {
			/* storage unavailable */
		}
	}
	const tabOf = () => (view === 'inbox' && featureOn('triage') ? tab : '');

	let threads = $state<MailThreadRow[]>([]);
	let more = $state(false);
	let loading = $state(false);
	let loadedFor = $state('');

	const query = (o: Record<string, string | number | null>) =>
		new URLSearchParams(
			Object.entries({ view, account, project: ui.project, tab: tabOf() || null, ...o }).filter(
				([, v]) => v != null
			) as [string, string][]
		);

	/** First page (or as many as are shown, to keep the place after a change on the server). */
	async function load(keep = false) {
		const key = `${account}|${view}|${ui.project}|${tabOf()}`;
		const limit = keep ? Math.min(Math.max(threads.length, PAGE), 200) : PAGE;
		const rows = await api<MailThreadRow[]>(`/api/mail?${query({ limit })}`);
		if (key !== `${account}|${view}|${ui.project}|${tabOf()}`) return;
		threads = rows;
		more = rows.length === limit;
		loadedFor = key;
	}
	async function loadMore() {
		if (loading || !more || !threads.length) return;
		loading = true;
		try {
			const rows = await api<MailThreadRow[]>(
				`/api/mail?${query({ limit: PAGE, before: threads.at(-1)!.sort })}`
			);
			threads = [...threads, ...rows.filter((r) => !threads.some((t) => t.thread === r.thread))];
			more = rows.length === PAGE;
		} finally {
			loading = false;
		}
	}

	$effect(() => {
		const key = `${account}|${view}|${ui.project}|${tabOf()}`;
		if (key !== loadedFor) {
			threads = [];
			untrack(() => void load());
		}
	});
	// the server changed messages (sync, other device): reload in place
	$effect(() => {
		if (mail.version) untrack(() => void load(true));
	});
	// later, project or sender rules changed (also by undo)
	let stateKey = '';
	$effect(() => {
		const k = JSON.stringify([
			db.mail_threads.all.map((t) => [t.id, t.later, t.projectId]),
			db.projects.all.map((p) => p.senders)
		]);
		if (stateKey && k !== stateKey) untrack(() => void load(true));
		stateKey = k;
	});

	const row = $derived(open ? threads.find((t) => t.thread === open) : undefined);
	// opening an unread conversation marks it read
	$effect(() => {
		const r = row;
		if (r?.unread)
			untrack(() => {
				r.unread = 0;
				void act(r.thread, { seen: true });
			});
	});

	/** The conversation to show after this one leaves the list (archive, later). */
	function moveOn(thread: string) {
		const i = threads.findIndex((t) => t.thread === thread);
		const next = i < 0 ? null : (threads[i + 1] ?? threads[i - 1] ?? null);
		if (i >= 0) threads = threads.toSpliced(i, 1);
		if (open === thread) goto(href({ m: next?.thread ?? null }), { replaceState: true });
	}
	const doArchive = (t: MailThreadRow) => {
		if (view !== 'archive') moveOn(t.thread);
		void archive(t.thread);
	};
	const doLater = (t: MailThreadRow) => view !== 'later' && moveOn(t.thread);

	let laterOpen = $state(false);
	let reader = $state<{ focusReply(): void }>();
	function step(d: number) {
		const i = threads.findIndex((t) => t.thread === open);
		const t = threads[i < 0 ? 0 : i + d];
		if (!t) return;
		goto(href({ m: t.thread }));
		document.querySelector(`[data-thread="${t.thread}"]`)?.scrollIntoView({ block: 'nearest' });
	}
	$effect(() =>
		bindKeys({
			j: () => step(1),
			k: () => step(-1),
			ArrowDown: () => step(1),
			ArrowUp: () => step(-1),
			e: () => row && doArchive(row),
			l: () => open && (laterOpen = true),
			u: () => row && act(row.thread, { seen: !!row.unread }),
			r: () => reader?.focusReply(),
			c: () => writeNew(account),
			// not while a popover or menu takes the Escape (its focus may have gone back to the page)
			Escape: () =>
				open &&
				!document.querySelector('[data-slot=popover-content], [role=menu], [role=listbox]') &&
				goto(href({ m: null }))
		})
	);

	const href = (o: { view?: MailView; m?: string | null }) => {
		const q = new URLSearchParams();
		const v = o.view ?? view;
		if (v !== 'inbox') q.set('view', v);
		const m = 'm' in o ? o.m : open;
		if (m) q.set('m', m);
		const s = q.toString();
		return `/mail${account ? `/${account}` : ''}${s ? `?${s}` : ''}`;
	};
	/** The same view of another account (null = all inboxes). */
	const accountHref = (a: string | null) => {
		const q = view !== 'inbox' ? `?view=${view}` : '';
		return `/mail${a ? `/${a}` : ''}${q}`;
	};
	const toTriage = $derived(unread(account));
	const noAccounts = $derived(!db.mail_accounts.all.length);
	const viewLabel = $derived(VIEWS.find((v) => v.id === view)?.label ?? 'Inbox');
	// the tabs only where the triage has something to say
	const showTabs = $derived(
		view === 'inbox' && featureOn('triage') && (device.on || !!tab || threads.some((t) => t.triage))
	);
	const triaging = $derived(showTabs && device.on && triage.running);
</script>

{#snippet folderMenu(big: boolean)}
	<DropdownMenu.Root>
		<DropdownMenu.Trigger
			class="flex shrink-0 items-center gap-1 rounded-md outline-hidden hover:bg-muted focus-visible:ring-2 focus-visible:ring-ring/50 {big
				? '-ml-1.5 h-8.5 gap-1.5 px-1.5'
				: 'h-6.5 px-1.5'}"
			title="Folder"
		>
			{#if big}
				<h1 class="m-0 text-[17px] font-semibold tracking-tight">{viewLabel}</h1>
				<ChevronDown class="size-3.5 shrink-0 text-muted-foreground" />
			{:else}
				{viewLabel}<ChevronDown class="size-3 shrink-0" />
			{/if}
		</DropdownMenu.Trigger>
		<DropdownMenu.Content align="start" class="w-52">
			{#each VIEWS as v (v.id)}
				<DropdownMenu.Item onSelect={() => goto(href({ view: v.id, m: null }))}>
					<span class="flex-1">{v.label}</span>
					{#if view === v.id}<Check class="size-3.5" />{/if}
				</DropdownMenu.Item>
			{/each}
		</DropdownMenu.Content>
	</DropdownMenu.Root>
{/snippet}

{#snippet status()}
	{#if showTabs && device.on && triage.error && !triage.running}
		<Button
			size="icon-xs"
			variant="ghost"
			class="text-muted-foreground"
			title="Triage stopped: {triage.error}"
			aria-label="Triage stopped"
			onclick={() => openSettings('mail')}><TriangleAlert /></Button
		>
	{/if}
	<Button
		size="icon-xs"
		variant="ghost"
		class="text-muted-foreground"
		title={triaging
			? `Triaging${triage.waiting ? ` · ${triage.waiting} waiting` : ''}`
			: `Check for new mail${toTriage ? ` · ${toTriage} unread` : ''}`}
		aria-label="Check for new mail"
		disabled={noAccounts}
		onclick={() => syncMail(account ?? undefined)}
		><RefreshCw class="size-3! {syncing || triaging ? 'animate-spin' : ''}" /></Button
	>
{/snippet}

<div class="flex h-full min-h-0">
	<section
		class="flex w-95 shrink-0 flex-col border-r bg-panel {ui.focus && open ? 'hidden' : ''}"
		aria-label="Messages"
	>
		<!-- the switcher sits on top of the list -->
		<div class="relative z-3 flex h-15 shrink-0 items-center gap-0.5 border-b px-3">
			<Switcher />
			<span class="grow"></span>
			<Button
				size="icon"
				variant="ghost"
				class="size-9 text-muted-foreground"
				aria-label="Search"
				title="Search (Ctrl K)"
				onclick={() => (ui.palette = true)}><Search /></Button
			>
		</div>
		{#if showTabs}
			<!-- with triage the categories lead; folder and account are muted context -->
			<div class="flex items-center gap-0.5 pt-3 pr-3 pl-2 text-xs text-muted-foreground">
				{@render folderMenu(false)}
				<span aria-hidden="true" class="text-line2">·</span>
				<AccountMenu {account} href={accountHref} class="h-6.5" />
				<span class="grow"></span>
				{@render status()}
			</div>
			<div class="border-b">
				<TabPills {tab} {account} onpick={setTab} />
			</div>
		{:else}
			<div class="flex items-center gap-1.5 border-b pt-3.5 pr-3 pb-3 pl-4 text-[13px]">
				{@render folderMenu(true)}
				<AccountMenu {account} href={accountHref} class="h-7.5 text-muted-foreground" />
				<span class="grow"></span>
				{@render status()}
			</div>
		{/if}
		{#if noAccounts}
			<p class="p-4 text-sm text-muted-foreground">
				No mail account yet. <button
					class="text-foreground underline"
					onclick={() => openSettings('mail')}>Add one in Settings</button
				>.
			</p>
		{:else if !threads.length}
			<p class="p-4 text-sm text-muted-foreground">
				{syncing ? 'Fetching mail…' : loadedFor ? 'Nothing here.' : 'Loading…'}
			</p>
		{/if}
		<MailList
			{threads}
			selected={open}
			href={(m) => href({ m })}
			showAccount={!account && accounts().length > 1}
			{more}
			onmore={loadMore}
		/>
	</section>
	<main class="relative flex min-w-0 flex-1 flex-col">
		{#if open}
			{#key open}<MailReader
					bind:this={reader}
					thread={open}
					{row}
					bind:laterOpen
					onarchive={doArchive}
					onlater={doLater}
				/>{/key}
		{:else}
			<div class="grid flex-1 place-items-center text-sm text-muted-foreground">
				{noAccounts ? '' : 'No conversation selected'}
			</div>
		{/if}
		{#if !noAccounts}
			<!-- Write: only the icon, floating over the reading pane -->
			<button
				class="absolute right-6 bottom-6 z-2 grid size-14 place-items-center rounded-full bg-foreground text-background shadow-[0_8px_24px_rgb(0_0_0/.3),0_2px_6px_rgb(0_0_0/.2)] transition-transform hover:scale-105"
				aria-label="Write a new mail"
				title="Write (c)"
				onclick={() => writeNew(account)}><PenLine class="size-5" /></button
			>
		{/if}
	</main>
</div>
