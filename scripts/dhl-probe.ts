// Asks DHL's "Parcel DE Tracking (Post & Parcel Germany)" API about tracking numbers in a few ways
// and prints the raw answers: to check the key/secret and see what DHL sends back.
//   bun scripts/dhl-probe.ts <number>[,<number>…] [--sandbox] [--only=a|b|c]
// Env (a gitignored .env is loaded by bun): DHL_API_KEY, DHL_API_SECRET, optional
// DHL_TRACKING_USER/DHL_TRACKING_PASSWORD (sandbox: zt12345/geheim). One call per variant:
//   a) Basic key:secret + DHL-API-Key, get-status-for-public-user (what parcels.ts sends)
//   b) the same without Basic
//   c) d-get-piece-detail with Basic (the business query)
import { requestXml } from '../src/modules/mail/server/parcels.ts';

const args = process.argv.slice(2);
const sandbox = args.includes('--sandbox');
const only = args.find((a) => a.startsWith('--only='))?.slice(7);
const numbers = (args.find((a) => !a.startsWith('--')) ?? (sandbox ? '00340434161094042557' : ''))
	.split(/[,;]/)
	.filter(Boolean);
const key = process.env.DHL_API_KEY?.trim();
const secret = process.env.DHL_API_SECRET?.trim();
if (!numbers.length || !key) {
	console.error('usage: bun scripts/dhl-probe.ts <number>[,…] [--sandbox]  (needs DHL_API_KEY)');
	process.exit(1);
}
const base = sandbox
	? 'https://api-sandbox.dhl.com/parcel/de/tracking/v0/shipments'
	: 'https://api-eu.dhl.com/parcel/de/tracking/v0/shipments';
const user = process.env.DHL_TRACKING_USER?.trim() || (sandbox ? 'zt12345' : undefined);
const password = process.env.DHL_TRACKING_PASSWORD || (sandbox ? 'geheim' : undefined);
const basic = secret && `Basic ${btoa(`${key}:${secret}`)}`;

const detail = (n: string) =>
	`<?xml version="1.0" encoding="UTF-8" standalone="no"?><data ${[
		user && `appname="${user}"`,
		password && `password="${password}"`
	]
		.filter(Boolean)
		.join(' ')} request="d-get-piece-detail" language-code="de" piece-code="${n}"/>`;

const variants: [string, string, Record<string, string>][] = [
	[
		'a',
		requestXml(numbers, { user, password }),
		{ 'DHL-API-Key': key, ...(basic && { authorization: basic }) }
	],
	['b', requestXml(numbers, { user, password }), { 'DHL-API-Key': key }],
	['c', detail(numbers.join(';')), { 'DHL-API-Key': key, ...(basic && { authorization: basic }) }]
];

for (const [id, xml, headers] of variants) {
	if (only && !only.includes(id)) continue;
	console.log(
		`\n=== ${id}) ${Object.keys(headers).join(' + ')}\n${xml.replace(/password="[^"]*"/, 'password="…"')}`
	);
	const res = await fetch(`${base}?xml=${encodeURIComponent(xml)}`, {
		headers: { ...headers, accept: 'application/xml' },
		signal: AbortSignal.timeout(20_000)
	});
	console.log(`--> ${res.status} ${res.statusText} (${res.headers.get('content-type')})`);
	console.log((await res.text()).slice(0, 6000));
	await new Promise((ok) => setTimeout(ok, 1000));
}
