import { enabledAccounts, laterState, mailCtx } from '#modules/mail/server/mail.ts';
import { unreadInbox } from '#modules/mail/server/mailstore.ts';
import { mailVisible } from '#modules/mail/mail.ts';
import type { RequestHandler } from './$types';

// Unread conversations in the inbox per account (the account menu, "N to triage") and per account
// and triage tab (the tab pills), without the ones put off until later and, with ?project=, only
// those that show with that project.
export const GET: RequestHandler = ({ url }) => {
	const project = url.searchParams.get('project');
	const ctx = mailCtx();
	const accounts: Record<string, number> = {};
	const tabs: Record<string, Record<string, number>> = {};
	for (const t of unreadInbox(enabledAccounts(), laterState().off)) {
		if (!mailVisible(t, ctx, project)) continue;
		accounts[t.account] = (accounts[t.account] ?? 0) + 1;
		if (!t.tab) continue;
		const per = (tabs[t.account] ??= {});
		per[t.tab] = (per[t.tab] ?? 0) + 1;
	}
	return Response.json({ accounts, tabs });
};
