// DHL parcels found in triaged order mail (`trackingOf()` in triage.ts), looked up with DHL's
// "Parcel DE Tracking (Post & Parcel Germany)" API: when found, then every hour until delivered (30
// days at most). Only with `DHL_API_KEY` + `DHL_API_SECRET` (an app on developer.dhl.com with that
// API; the gateway wants them as HTTP Basic auth). Without a DHL business contract only the "public"
// query `get-status-for-public-user` is open (`d-get-piece-detail` only finds the shipments of the
// business customer's own number range); `DHL_TRACKING_USER`/`DHL_TRACKING_PASSWORD` go into its
// `appname`/`password` if set. DHL's terms: ≤ 1000 calls a day (15 numbers each), ≤ 3 a second, no
// more queries once delivered. The server calls DHL, the browser never does. Rows live in `parcels`
// of mail.db (a cache: the mails have the numbers).
import { DomUtils, parseDocument } from 'htmlparser2';
import * as store from './mailstore.ts';
import { triaged } from './mail.ts';
import type { Parcel } from '#modules/mail/triage/triage.ts';

const API = 'https://api-eu.dhl.com/parcel/de/tracking/v0/shipments';
const key = () => process.env.DHL_API_KEY?.trim();
const secret = () => process.env.DHL_API_SECRET?.trim();
export const parcelsOn = () => !!(key() && secret());

const EVERY = 3_600_000;
const GIVE_UP = 30 * 86_400_000;
/** DHL's terms allow 1000 calls a day and 3 a second; we stay below. */
const PER_DAY = 900;
const GAP = 1_000;
/** Numbers per call (the public query takes 15). */
const BATCH = 15;

type Row = { number: string; thread: string; found: string; status: string | null };

/** Parcels of a conversation (the reader). */
export function parcelsOf(thread: string): Parcel[] {
	return store.mdb
		.query<Row, [string]>('SELECT * FROM parcels WHERE thread = ? ORDER BY found')
		.all(thread)
		.map((r) => (r.status ? JSON.parse(r.status) : { number: r.number }));
}

/** New numbers of a mail: kept and looked up soon. */
export function track(numbers: string[], thread: string, msgid: string) {
	if (!parcelsOn()) return;
	const add = store.mdb.query(
		'INSERT OR IGNORE INTO parcels (number, thread, msgid, found) VALUES (?, ?, ?, ?)'
	);
	for (const n of numbers) add.run(n, thread, msgid, new Date().toISOString());
	kick();
}

const esc = (v: string) =>
	v.replace(/[&<>"]/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;' })[c]!);
const attrs = (o: Record<string, string | undefined>) =>
	Object.entries(o)
		.filter(([, v]) => v)
		.map(([k, v]) => `${k}="${esc(v!)}"`)
		.join(' ');

/** The request in the `xml` query parameter: the public query for up to 15 numbers. */
export function requestXml(numbers: string[], o: { user?: string; password?: string } = {}) {
	return `<?xml version="1.0" encoding="UTF-8" standalone="no"?><data ${attrs({
		request: 'get-status-for-public-user',
		appname: o.user,
		password: o.password,
		'language-code': 'de'
	})}><data ${attrs({ 'piece-code': numbers.join(';') })}/></data>`;
}

/** "18.03.2026 10:02", "18.03.2026", "2026-03-18 10:02" → ISO (German local time, like the server's). */
export function dhlTime(s = '', time = '') {
	const de = /^(\d{2})\.(\d{2})\.(\d{4})(?: (\d{2}):(\d{2}))?/.exec(s);
	const iso = /^(\d{4})-(\d{2})-(\d{2})(?:[ T](\d{2}):(\d{2}))?/.exec(s);
	const m = de ? [de[3], de[2], de[1], de[4], de[5]] : iso?.slice(1);
	if (!m) return undefined;
	const [y, mo, d, h = '0', mi = '0'] = m;
	const t = /(\d{1,2}):(\d{2})/.exec(time);
	return new Date(+y, +mo - 1, +d, +(t?.[1] ?? h), +(t?.[2] ?? mi)).toISOString();
}

/** The answer's code: login refused (stop asking) or nothing at all found. */
export class DhlLoginError extends Error {}

/** What we keep of DHL's XML answer, per number asked for. */
export function parseDhl(numbers: string[], xml: string): Map<string, Parcel> {
	const doc = parseDocument(xml, { xmlMode: true });
	const datas = DomUtils.getElementsByTagName('data', doc.children, true);
	const list = datas.find((d) => d.attribs.code !== undefined)?.attribs ?? {};
	if (list.code === '5' || list.code === '6' || list.code === '62')
		throw new DhlLoginError(`DHL refused the login (${list.code}: ${list.error ?? ''})`);
	const out = new Map<string, Parcel>();
	const strip = (n: string) => n.replace(/^0+/, '');
	for (const p of datas
		.filter((d) => d.attribs.name === 'piece-status-public')
		.map((d) => d.attribs)) {
		const asked = p['searched-piece-code'] || p['piece-code'] || '';
		const number = numbers.find((n) => strip(n) === strip(asked)) ?? asked;
		const failed = (p['error-status'] ?? '0') !== '0' || (p['piece-status'] ?? '0') !== '0';
		if (failed) {
			if (!out.has(number))
				out.set(number, { number, error: p['piece-status-desc'] || 'not found yet' });
			continue;
		}
		const status = p.status?.replace(/\s+/g, ' ').trim();
		const code =
			p['delivery-event-flag'] === '1' || p.ice === 'DLVRD'
				? 'delivered'
				: !p['last-event-timestamp'] || /elektronisch|übermittelt|angekündigt/i.test(status ?? '')
					? 'pre-transit'
					: 'transit';
		const at = dhlTime(p['last-event-timestamp']);
		const eta = dhlTime(p['delivery-date'], p['delivery-timeframe-from']);
		out.set(number, {
			number,
			code,
			...(status && { status }),
			...(p['event-location'] && { location: p['event-location'] }),
			...(at && { at }),
			...(eta && { eta })
		});
	}
	const missing =
		list.code && list.code !== '0' ? `not found yet (${list.error ?? list.code})` : 'not found yet';
	for (const n of numbers) if (!out.has(n)) out.set(n, { number: n, error: missing });
	return out;
}

const today = () => new Date().toISOString().slice(0, 10);
const calls = { day: today(), n: 0 };

/** Up to 15 numbers at DHL. Throws on a refused key/login or the rate limit (the queue stops). */
async function lookUp(numbers: string[]): Promise<Map<string, Parcel>> {
	const xml = requestXml(numbers, {
		user: process.env.DHL_TRACKING_USER?.trim(),
		password: process.env.DHL_TRACKING_PASSWORD
	});
	const res = await fetch(`${API}?xml=${encodeURIComponent(xml)}`, {
		headers: {
			authorization: `Basic ${btoa(`${key()}:${secret()}`)}`,
			'DHL-API-Key': key()!,
			accept: 'application/xml'
		},
		signal: AbortSignal.timeout(20_000)
	});
	if (res.status === 401 || res.status === 403)
		throw new Error(
			`DHL refused the request (${res.status}): check DHL_API_KEY and DHL_API_SECRET`
		);
	if (res.status === 429) throw new Error('DHL rate limit');
	const error = res.ok ? '' : `DHL: ${res.status} ${res.statusText}`;
	if (error) return new Map(numbers.map((number) => [number, { number, error }]));
	return parseDhl(numbers, await res.text());
}

let running = false;
/** Look up what is due, 15 numbers per call, one call a second; announce changes once at the end. */
export async function kick() {
	if (running || !parcelsOn()) return;
	running = true;
	let changed = false;
	try {
		const now = Date.now();
		const due = store.mdb
			.query<Row, [string, string]>(
				`SELECT * FROM parcels WHERE delivered = 0 AND found >= ?
				AND (checked IS NULL OR checked < ?) ORDER BY checked IS NOT NULL, checked LIMIT 150`
			)
			.all(new Date(now - GIVE_UP).toISOString(), new Date(now - EVERY).toISOString());
		const save = store.mdb.query(
			'UPDATE parcels SET status = ?, checked = ?, delivered = ? WHERE number = ?'
		);
		for (let i = 0; i < due.length; i += BATCH) {
			if (calls.day !== today()) Object.assign(calls, { day: today(), n: 0 });
			if (calls.n >= PER_DAY) break;
			calls.n++;
			const rows = due.slice(i, i + BATCH);
			const found = await lookUp(rows.map((r) => r.number));
			const checked = new Date().toISOString();
			for (const r of rows) {
				const p = found.get(r.number)!;
				const { checked: _, ...before } = r.status ? JSON.parse(r.status) : {};
				if (JSON.stringify(before) !== JSON.stringify(p)) changed = true;
				save.run(
					JSON.stringify({ ...p, checked }),
					checked,
					p.code === 'delivered' ? 1 : 0,
					r.number
				);
			}
			await new Promise((ok) => setTimeout(ok, GAP));
		}
	} catch (e) {
		console.warn('[parcels]', (e as Error).message);
	} finally {
		running = false;
		if (changed) triaged();
	}
}

/** Every half hour: what is due (each parcel at most every hour). */
export function startParcels() {
	if (!parcelsOn()) return;
	void kick();
	setInterval(() => void kick(), 30 * 60_000);
}
