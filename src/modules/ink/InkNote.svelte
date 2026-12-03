<script lang="ts">
	// In the iPad app an ink note opens on its native canvas; elsewhere it is shown read-only.
	import { inApp, post } from '#lib/native.ts';
	import type { Note } from '#lib/types.ts';
	import InkViewer from './InkViewer.svelte';

	let { note }: { note: Note } = $props();
	const native = inApp();
	$effect(() => {
		if (native) post({ open: note.id });
	});
</script>

{#if native}
	<p class="p-6 text-sm text-muted-foreground">Opened on the canvas.</p>
{:else}
	<InkViewer {note} />
{/if}
