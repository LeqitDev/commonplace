<script lang="ts">
	// Beside the switcher: while a session is on, its time stays in sight (quietly) with the panel closed.
	import { ui } from '#lib/ui.svelte.ts';
	import { PHASES, active, clock, pomo, remaining, running } from './pomodoro.svelte.ts';
	import Timer from '@lucide/svelte/icons/timer';
</script>

{#if active()}
	<button
		class="ml-1 flex h-8 items-center gap-1.5 rounded-lg px-2 text-xs text-muted-foreground tabular-nums hover:bg-muted"
		title="{PHASES[pomo.phase]}{running() ? '' : ' (paused)'}: open pomodoro (p starts/pauses)"
		onclick={() => (ui.pomodoro = true)}
	>
		<Timer class="size-3.5 shrink-0" />
		<span class={running() ? 'text-foreground' : ''}>{clock(remaining())}</span>
	</button>
{/if}
