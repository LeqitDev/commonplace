import { error } from '@sveltejs/kit';
import { filePath, get } from '#lib/server/db.ts';
import type { RequestHandler } from './$types';

// ?download = save as attachment instead of showing inline
export const GET: RequestHandler = ({ params, url }) => {
	const path = filePath(params.id);
	const meta = get('files', params.id) ?? error(404, 'Not found');
	const mime: string = meta.mime || 'application/octet-stream';
	const disposition = url.searchParams.has('download') ? 'attachment' : 'inline';
	return new Response(Bun.file(path), {
		headers: {
			'content-type': mime,
			'content-disposition': `${disposition}; filename*=UTF-8''${encodeURIComponent(meta.name)}`,
			// an HTML/SVG file (a saved mail attachment) must not run as the app: own origin, no
			// scripts. Not for PDFs: Chrome's viewer refuses sandboxed documents.
			...(mime !== 'application/pdf' && { 'content-security-policy': 'sandbox' }),
			'x-content-type-options': 'nosniff',
			// blobs never change; tree files can be renamed (filename above), so those revalidate
			'cache-control': meta.tree ? 'private, no-cache' : 'private, max-age=31536000, immutable'
		}
	});
};
