import {
	clear,
	needsSummary,
	ofThread,
	pending,
	save,
	saveSummary,
	status
} from '#modules/mail/server/triage.ts';
import type { RequestHandler } from './$types';

// Mail triage: the browser that has the model (on its own PC) takes mail from here and sends the
// answers back.
// GET ?limit=10 → { items (states to ask about), waiting, done, labels }; GET ?thread=<id> → the
// conversation's triage with its labels, sender rule and parcels (the reader); GET ?summaries=5 →
// triaged mail still without a sentence of the summary model (a pass of its own after the decisions).
// POST { msgid, model, version, answers } → the summary (tab, due …); POST { msgid, summary }: the
// sentence of the optional summary model. DELETE: "run again" on the window (the decision model's
// answers; DELETE ?what=summaries: the summary model's sentences).
export const GET: RequestHandler = async ({ url }) => {
	const thread = url.searchParams.get('thread');
	if (thread) return Response.json(ofThread(thread));
	const summaries = url.searchParams.get('summaries');
	if (summaries) {
		const n = Math.min(Math.max(Number(summaries) || 0, 0), 50);
		return Response.json({ items: needsSummary(n), ...status() });
	}
	const limit = Math.min(Math.max(Number(url.searchParams.get('limit')) || 0, 0), 50);
	const items = await pending(limit);
	return Response.json({ items, ...status() });
};

export const POST: RequestHandler = async ({ request }) => {
	const b = await request.json();
	return Response.json(
		b && typeof b === 'object' && 'answers' in b ? await save(b) : saveSummary(b ?? {})
	);
};

export const DELETE: RequestHandler = ({ url }) => {
	clear(url.searchParams.get('what') === 'summaries' ? 'summaries' : 'decisions');
	return Response.json(status());
};
