import { exportFeed } from '#lib/server/dav.ts';
import { featureOn } from '#lib/server/db.ts';
import { defineServerModule } from '#lib/server/modules.ts';
import type { Feed } from '#lib/types.ts';
import { syncAll, syncFeed } from './server/feeds.ts';

export default defineServerModule({
	id: 'calendar',
	init() {
		syncAll(); // checks the switch itself
		setInterval(syncAll, 3_600_000);
	},
	// "Copy to CalDAV" (or the feed) switched on: copy now, not within the hour; off: the copies go
	onPatch(coll, id, patch, doc) {
		if (coll !== 'feeds' || !('reexport' in patch || 'enabled' in patch)) return;
		const f = doc as unknown as Feed;
		if (f.reexport && f.enabled !== false) {
			if (featureOn('calendar')) void syncFeed(id);
		} else exportFeed(id, null);
	},
	onDelete(coll, id) {
		if (coll === 'feeds') exportFeed(id, null);
	}
});
