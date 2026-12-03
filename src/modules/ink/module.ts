import type { ClientModule } from '#lib/modules.ts';
import Signature from '@lucide/svelte/icons/signature';
import InkNote from './InkNote.svelte';

// Ink notes are written in the iPad app (PencilKit, docs/native_swift.md); the web shows them.
export default {
	id: 'ink',
	noteTypes: [{ type: 'ink', label: 'Ink note', icon: Signature, editor: InkNote }]
} satisfies ClientModule;
