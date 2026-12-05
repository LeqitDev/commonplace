<script lang="ts">
	// Inside the iPad app its sidebar button floats over the top-left corner of the page: the bar
	// that starts there leaves it this room (the app's switcher, the note and file pages).
	import { inApp } from '#lib/native.ts';
</script>

{#if inApp()}<span aria-hidden="true" class="w-11 shrink-0"></span>{/if}
