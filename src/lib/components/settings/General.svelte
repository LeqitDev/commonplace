<script lang="ts">
	import { saveSettings, settings } from '#lib/data.svelte.ts';
	import { askNotificationPermission } from '#lib/notify.ts';
	import Bell from '@lucide/svelte/icons/bell';
	import Check from '@lucide/svelte/icons/check';
	import Download from '@lucide/svelte/icons/download';
	import LoaderCircle from '@lucide/svelte/icons/loader-circle';
	import { toast } from 'svelte-sonner';
	import { Switch } from '#lib/components/ui/switch/index.ts';
	import { BUILT, MODULES, isOn, on as ready, requires } from '#modules/registry.ts';
	import CornerDownRight from '@lucide/svelte/icons/corner-down-right';
	import { card, h3 } from './styles.ts';

	const s = $derived(settings());
	const btn =
		'flex h-9 items-center gap-2 rounded-lg border border-line2 px-3.5 font-medium disabled:text-muted-foreground [&_svg]:size-4';
	const section = 'flex flex-col gap-3';
	const row = 'flex min-h-17 flex-wrap items-center gap-x-5 gap-y-2.5 px-4.5 py-3.5 [&+&]:border-t';
	const text = 'min-w-0 flex-[1_1_220px]';
	const label = 'text-[13.5px] font-medium';

	const perm = () =>
		typeof Notification === 'undefined' ? 'unsupported' : Notification.permission;
	let permission = $state(perm());
	async function allow() {
		await askNotificationPermission();
		permission = perm();
	}

	let backingUp = $state(false);
	async function downloadBackup() {
		backingUp = true;
		try {
			const res = await fetch('/api/backup');
			if (!res.ok) throw new Error((await res.text()) || res.statusText);
			const name =
				res.headers.get('content-disposition')?.match(/filename="(.+?)"/)?.[1] ?? 'commonplace.db';
			const a = Object.assign(document.createElement('a'), {
				href: URL.createObjectURL(await res.blob()),
				download: name
			});
			a.click();
			setTimeout(() => URL.revokeObjectURL(a.href), 1000);
		} catch (e) {
			toast.error('Backup download failed', { description: (e as Error).message });
		} finally {
			backingUp = false;
		}
	}
</script>

{#snippet segmented(
	id: string,
	value: string | number,
	options: [string | number, string][],
	set: (v: never) => void
)}
	<div role="group" aria-labelledby={id} class="flex rounded-[9px] bg-muted p-[3px]">
		{#each options as [v, text] (text)}
			{@const on = value === v}
			<button
				aria-pressed={on}
				class="h-7.5 rounded-md px-3.5 {on
					? 'bg-background font-medium shadow-[0_1px_2px_rgba(0,0,0,.12)]'
					: 'text-muted-foreground'}"
				onclick={() => set(v as never)}>{text}</button
			>
		{/each}
	</div>
{/snippet}

<section class={section} aria-labelledby="g-pref">
	<h2 id="g-pref" class={h3}>Preferences</h2>
	<div class={card}>
		<div class={row}>
			<div class={text}>
				<div id="g-week" class={label}>First day of week</div>
				<div class="text-muted-foreground">
					Used by the week and month views and every date picker.
				</div>
			</div>
			{@render segmented(
				'g-week',
				s.firstDay ?? 1,
				[
					[1, 'Monday'],
					[0, 'Sunday'],
					[6, 'Saturday']
				],
				(firstDay) => saveSettings({ firstDay })
			)}
		</div>
		<div class={row}>
			<div class={text}>
				<div id="g-switcher" class={label}>App switcher</div>
				<div class="text-muted-foreground">
					Tiles open below the app name; rolling turns the name into a wheel.
				</div>
			</div>
			{@render segmented(
				'g-switcher',
				s.switcher ?? 'tiles',
				[
					['tiles', 'Tiles'],
					['roll', 'Roll in place']
				],
				(switcher) => saveSettings({ switcher })
			)}
		</div>
		<div class={row}>
			<div class={text}>
				<div class={label}>Notifications</div>
				<div class="text-muted-foreground">
					Reminders and the pomodoro reach you while the tab is in the background.
				</div>
			</div>
			{#if permission === 'granted'}
				<span role="status" class="flex h-9 items-center gap-2 font-medium"
					><Check class="size-4" />Allowed in this browser</span
				>
			{:else if permission === 'denied'}
				<span role="status" class="flex h-9 items-center text-muted-foreground"
					>Blocked in this browser's site settings</span
				>
			{:else if permission === 'unsupported'}
				<span class="flex h-9 items-center text-muted-foreground">Not supported here</span>
			{:else}
				<button class={btn} onclick={allow}><Bell />Allow notifications</button>
			{/if}
		</div>
	</div>
</section>

<section class={section} aria-labelledby="g-feat">
	<div class="flex flex-col gap-0.5">
		<h2 id="g-feat" class={h3}>Features</h2>
		<p class="m-0 text-muted-foreground">
			Turn off what you don't use. It leaves the switcher and search and stops its syncing; nothing
			is deleted.
		</p>
	</div>
	<div class={card}>
		<!-- only the modules in this build (MODULES build arg) -->
		{#each BUILT as id (id)}
			{@const f = MODULES[id]}
			{@const sub = requires(id).length > 0}
			{@const needs = requires(id).filter((r) => !ready(s, r))}
			<div
				class="flex min-h-15 items-center gap-4 py-2.5 pr-4.5 [&+&]:border-t {sub
					? 'pl-12.5'
					: 'pl-4.5'} {needs.length ? 'opacity-45' : ''}"
			>
				{#if sub}<CornerDownRight class="-ml-6.5 size-4 shrink-0 text-line2" />{/if}
				<div class="min-w-0 flex-1">
					<label for="f-{id}" class={label}>{f.label}</label>
					<div class="text-muted-foreground">
						{f.hint}{#if needs.length}&nbsp;(needs {needs
								.map((r) => MODULES[r].label)
								.join(', ')}){/if}
					</div>
				</div>
				<Switch
					id="f-{id}"
					checked={isOn(s, id) && !needs.length}
					disabled={!!needs.length}
					onCheckedChange={(v) => saveSettings({ features: { ...s.features, [id]: v } })}
				/>
			</div>
		{/each}
	</div>
</section>

<section class={section} aria-labelledby="g-data">
	<h2 id="g-data" class={h3}>Data</h2>
	<div class={card}>
		<div class={row}>
			<div class={text}>
				<div class={label}>Backup</div>
				<div class="text-muted-foreground">Everything in Commonplace as one database file.</div>
			</div>
			<button class={btn} disabled={backingUp} aria-busy={backingUp} onclick={downloadBackup}>
				{#if backingUp}<LoaderCircle class="animate-spin" />Preparing snapshot…{:else}<Download
					/>Download database snapshot{/if}
			</button>
		</div>
	</div>
</section>
