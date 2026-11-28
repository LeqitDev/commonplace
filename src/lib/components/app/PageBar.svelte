<script lang="ts">
	// The top bar of a page with no bar of its own (tasks, stats, review, a project): the switcher,
	// then whatever the page puts there.
	import type { Snippet } from 'svelte';
	import Switcher from './Switcher.svelte';

	let { children }: { children?: Snippet } = $props();
</script>

<header class="relative z-3 flex h-15 shrink-0 items-center gap-1.5 border-b pr-4 pl-3">
	<Switcher />
	{@render children?.()}
</header>
