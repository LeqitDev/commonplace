<script lang="ts">
	// "All apps" (the switcher's More): every app with its shortcut and count, the current one marked.
	import * as Dialog from '#lib/components/ui/dialog/index.ts';
	import { ui } from '#lib/ui.svelte.ts';
	import { apps, currentApp, type App } from '#lib/apps.svelte.ts';

	const list = $derived(apps());
	const cur = $derived(currentApp(list));

	function launch(a: App, e: MouseEvent) {
		ui.apps = false;
		if (a.href) return;
		e.preventDefault();
		a.run?.();
	}
</script>

<Dialog.Root bind:open={ui.apps}>
	<Dialog.Content
		class="flex w-130 flex-col gap-3.5 rounded-2xl border border-line2 p-4 pb-4.5 text-[13px] shadow-panel ring-0 sm:max-w-130"
	>
		<Dialog.Title class="pl-1.5 text-[15px] leading-8 font-semibold">All apps</Dialog.Title>
		<div class="grid grid-cols-[repeat(auto-fill,minmax(112px,1fr))] gap-1.5">
			{#each list as a (a.label)}
				{@const n = a.badge?.()}
				<svelte:element
					this={a.href ? 'a' : 'button'}
					href={a.href}
					role={a.href ? undefined : 'button'}
					aria-current={a === cur ? 'page' : undefined}
					class="relative flex h-23 flex-col items-center justify-center gap-2 rounded-xl hover:bg-muted {a ===
					cur
						? 'bg-muted'
						: ''}"
					onclick={(e: MouseEvent) => launch(a, e)}
				>
					<span class="grid size-9 place-items-center rounded-[10px] bg-muted"
						><a.icon class="size-4.5" /></span
					>
					<span class="flex flex-col items-center gap-px">
						<span class="font-medium">{a.label}</span>
						{#if a.key}<kbd class="text-[11px] text-muted-foreground">{a.key}</kbd>{/if}
					</span>
					{#if n}<span
							class="absolute top-2.25 right-2.75 text-[11px] text-muted-foreground tabular-nums"
							>{n}</span
						>{/if}
				</svelte:element>
			{/each}
		</div>
	</Dialog.Content>
</Dialog.Root>
