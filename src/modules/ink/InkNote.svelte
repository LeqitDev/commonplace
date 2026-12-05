<script lang="ts">
	// An ink note of the iPad app, shown read-only.
	import type { Note } from '#lib/types.ts';
	import InkViewer from './InkViewer.svelte';

	let { note }: { note: Note } = $props();
</script>

<InkViewer {note} />
