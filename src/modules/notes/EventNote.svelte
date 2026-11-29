<script lang="ts">
	// "Attach note" in the event panel: a note for the opened occurrence, in the event's project
	// (Unfiled without one), titled with its date and start time; "Open note" once there is one.
	import { goto } from '$app/navigation';
	import { Button } from '#lib/components/ui/button/index.ts';
	import { create, db } from '#lib/data.svelte.ts';
	import { tree } from '#lib/tree-state.svelte.ts';
	import { ui } from '#lib/ui.svelte.ts';
	import type { CalEvent } from '#lib/types.ts';
	import { format } from 'date-fns';
	import NotebookPen from '@lucide/svelte/icons/notebook-pen';

	let { event, start, at }: { event: CalEvent; start: Date; at?: string } = $props();

	const note = $derived(
		db.notes.all.find((n) => n.event?.id === event.id && (n.event.at ?? undefined) === at)
	);

	async function open() {
		if (note) {
			ui.event = null;
			return goto(`/notes/${note.id}`);
		}
		const n = await create('notes', {
			title: format(start, event.allDay ? 'yyyy-MM-dd' : 'yyyy-MM-dd HH:mm'),
			type: 'md',
			content: `# ${event.title}\n\n`,
			projectId: event.projectId ?? null,
			folderId: null,
			event: { id: event.id, ...(at && { at }) }
		});
		ui.event = null;
		await goto(`/notes/${n.id}`);
		tree.renaming = n.id;
	}
</script>

<Button variant="ghost" class="text-muted-foreground" onclick={open}
	><NotebookPen />{note ? 'Open note' : 'Attach note'}</Button
>
