import { timingSafeEqual } from 'node:crypto';
import type { Handle, ServerInit } from '@sveltejs/kit/hooks';
import modules from 'virtual:modules/server';
import { built } from '#modules/registry.ts';
import { backup } from '#lib/server/db.ts';
import { migrate, renameProps, sync } from '#lib/server/dav.ts';

const HOUR = 3_600_000;

export const init: ServerInit = () => {
	// events and tasks on the CalDAV server (core: the docs are there whichever module shows them)
	if (built('calendar') || built('tasks')) {
		migrate(); // events and tasks from before they were iCalendar resources
		const renamed = renameProps(); // X-PLANNER-* → X-COMMONPLACE-* (2026-11-24)
		if (renamed) console.log(`renamed X-PLANNER-* properties in ${renamed} calendar objects`);
		sync();
		setInterval(sync, HOUR / 12);
	}
	for (const m of modules) m.init?.();
	let lastBackup = '';
	setInterval(() => {
		const day = new Date().toISOString().slice(0, 10);
		if (day !== lastBackup && new Date().getHours() >= 3) {
			lastBackup = day;
			backup();
		}
	}, HOUR);
};

const SECRET = process.env.PROXY_SECRET ? Buffer.from(process.env.PROXY_SECRET) : null;
/** Does the request carry the proxy's `X-Proxy-Secret` (when one is configured)? */
function fromProxy(req: Request) {
	if (!SECRET) return true;
	const got = Buffer.from(req.headers.get('x-proxy-secret') ?? '');
	return got.length === SECRET.length && timingSafeEqual(got, SECRET);
}

// Authentication is done by Authelia in front of the app (forward auth via Nginx Proxy Manager).
// REQUIRE_AUTH_HEADER=true rejects requests without `Remote-User`; anything that reaches the port
// directly (another container on the network) could send one, so PROXY_SECRET makes the proxy
// prove itself with a header of its own.
export const handle: Handle = ({ event, resolve }) => {
	const user = event.request.headers.get('remote-user');
	if (!fromProxy(event.request) || (process.env.REQUIRE_AUTH_HEADER === 'true' && !user))
		return new Response('Unauthorized', { status: 401 });
	return resolve(event);
};
