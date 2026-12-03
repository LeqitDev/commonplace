<script lang="ts">
	// Read-only view of an ink note: one layer moved by the view (pan with a drag or the wheel,
	// zoom with ctrl/⌘ + wheel or two fingers), the items as DOM below, the strokes above in one
	// SVG, in drawing order across tiles (`z`, as on the iPad: a later stroke lies on top). Tiles
	// load when they come near the view; the note is fetched again on tab focus, so writing on the
	// iPad shows up here. The layer is scaled by a CSS transform, which leaves the SVG rasterised at
	// the old scale (blurry after zooming in): once the zoom has rested for 150 ms the SVG is drawn
	// anew, with lines kept at least half a device pixel wide as the iPad does.
	import { untrack } from 'svelte';
	import { marked } from 'marked';
	import type { PDFDocumentProxy } from 'pdfjs-dist';
	import { db, fetchDoc } from '#lib/data.svelte.ts';
	import { touchMove, type View } from '#lib/canvas.ts';
	import {
		capsulePath,
		emptyInk,
		inkPoints,
		outline,
		pointsBox,
		strokeBox,
		TILE,
		type InkItem,
		type InkPoint,
		type InkTile
	} from '#lib/ink.ts';
	import type { Note } from '#lib/types.ts';
	import FileIcon from '#modules/notes/FileIcon.svelte';

	let { note }: { note: Note } = $props();
	// missing parts read as empty (as the iPad app's InkDoc), so a partial doc still shows
	const ink = $derived({ ...emptyInk(), ...note.ink });

	let el: HTMLDivElement | undefined = $state();
	let width = $state(0);
	let height = $state(0);
	let view: View = $state({ scrollX: 0, scrollY: 0, zoom: 1 });

	type Rect = { x: number; y: number; w: number; h: number };
	type Stroke = {
		/** Drawing order: `z` of the app's own strokes; PencilKit strokes (none) come first, in
		 * tile order. */
		order: number;
		d: string;
		/** Own strokes: the circles (for thin lines when zoomed out) and the smallest radius. */
		pts?: InkPoint[];
		rMin: number;
		fill: string;
		opacity: number;
		marker: boolean;
		/** What the pixel eraser left visible: SVG path + the stroke's transform, as a clip. */
		clip?: { id: string; d: string; transform: string };
	};
	type Drawn = Rect & { strokes: Stroke[] };

	// ---- tiles (by file id: blobs never change)
	let tiles: Record<string, Drawn | null> = $state.raw({});
	const requested = new Map<string, Promise<void>>();

	function draw(t: InkTile, fileId: string): Drawn {
		// strokes of the app's own engine: the same circles as on the iPad, drawn as its capsules
		const own = t.strokes.map((s) => (s.ink === 'cp' ? inkPoints(s) : null));
		const boxes = t.strokes.map((s, i) => (own[i] ? pointsBox(own[i]) : strokeBox(s)));
		const x = Math.min(...boxes.map((b) => b.x));
		const y = Math.min(...boxes.map((b) => b.y));
		return {
			x,
			y,
			w: Math.max(...boxes.map((b) => b.x + b.w)) - x,
			h: Math.max(...boxes.map((b) => b.y + b.h)) - y,
			strokes: t.strokes.map((s, i) => ({
				order: s.z ?? i - 1e12,
				d: own[i] ? capsulePath(own[i]) : outline(s),
				pts: own[i] ?? undefined,
				rMin: own[i] ? Math.min(...own[i].map((p) => p[2])) : Infinity,
				fill: s.color.slice(0, 7),
				// PencilKit draws the marker translucent even in an opaque colour
				opacity:
					(s.color.length === 9 ? parseInt(s.color.slice(7), 16) / 255 : 1) *
					(s.pts[4] ?? 1) *
					(s.ink === 'marker' ? 0.7 : 1),
				marker: s.ink === 'marker',
				...(s.mask && {
					clip: {
						id: `ink-clip-${fileId}-${s.id}`.replace(/[^\w-]/g, '-'),
						d: s.mask,
						transform: `matrix(${(s.t ?? [1, 0, 0, 1, 0, 0]).join(' ')})`
					}
				})
			}))
		};
	}

	function load(id: string): Promise<void> {
		if (!requested.has(id))
			requested.set(
				id,
				fetch(`/files/${id}`)
					.then((r) => (r.ok ? (r.json() as Promise<InkTile>) : null))
					.catch(() => null)
					.then((t) => void (tiles = { ...tiles, [id]: t?.strokes.length ? draw(t, id) : null }))
			);
		return requested.get(id)!;
	}

	/** The part of the note in view (note coordinates). */
	const shown = $derived({
		x: -view.scrollX,
		y: -view.scrollY,
		w: width / view.zoom,
		h: height / view.zoom
	});
	const meets = (a: Rect, b: Rect) =>
		a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h;
	const cell = (key: string): Rect => {
		const [tx, ty] = key.split(',').map(Number);
		// a stroke belongs to the tile of its top-left corner, so it may reach into the next ones
		return { x: tx * TILE, y: ty * TILE, w: 2 * TILE, h: 2 * TILE };
	};

	// tiles coming near the view
	$effect(() => {
		const near = { ...shown, x: shown.x - shown.w / 2, y: shown.y - shown.h / 2 };
		near.w *= 2;
		near.h *= 2;
		for (const [key, id] of Object.entries(ink.tiles)) if (meets(cell(key), near)) void load(id);
	});
	const drawn = $derived(
		Object.values(ink.tiles)
			.map((id) => tiles[id])
			.filter((t): t is Drawn => !!t)
	);
	/** All loaded strokes in drawing order (the sort is stable: tile order otherwise). */
	const strokes = $derived(drawn.flatMap((t) => t.strokes).sort((a, b) => a.order - b.order));

	// ---- sharp after zooming, thin lines as on the iPad
	let settled = $state(1);
	$effect(() => {
		const z = view.zoom;
		const t = setTimeout(() => (settled = z), 150);
		return () => clearTimeout(t);
	});
	/** Half a device pixel, in note units (the iPad's minimum radius). */
	const minR = $derived(0.5 / (settled * (globalThis.devicePixelRatio ?? 1)));
	const thin = new WeakMap<Stroke, { r: number; d: string }>();
	function pathOf(s: Stroke, r: number) {
		if (!s.pts || s.rMin >= r) return s.d;
		const c = thin.get(s);
		if (c?.r === r) return c.d;
		const d = capsulePath(s.pts, r);
		thin.set(s, { r, d });
		return d;
	}

	// ---- view
	const union = (rects: Rect[]): Rect | null => {
		if (!rects.length) return null;
		const x = Math.min(...rects.map((r) => r.x));
		const y = Math.min(...rects.map((r) => r.y));
		return {
			x,
			y,
			w: Math.max(...rects.map((r) => r.x + r.w)) - x,
			h: Math.max(...rects.map((r) => r.y + r.h)) - y
		};
	};
	/** Where the strokes are (the SVG's box). */
	const box = $derived(union(drawn));
	const zoomFor = (b: Rect) => Math.min(1, (width - 64) / b.w, (height - 64) / b.h);

	/** Everything, or, when that can't be shown legibly (things written far apart on the endless
	 * canvas), the group nearest the note's origin. */
	function bounds(): Rect | null {
		const rects: Rect[] = [
			...ink.items,
			...Object.entries(ink.tiles).map(([key, id]) => tiles[id] ?? cell(key))
		];
		const all = union(rects);
		if (!all || zoomFor(all) >= 0.25) return all;
		const d = (r: Rect) => Math.hypot(r.x + r.w / 2, r.y + r.h / 2);
		const first = rects.reduce((a, r) => (d(r) < d(a) ? r : a));
		const near = {
			x: first.x - TILE,
			y: first.y - TILE,
			w: first.w + 2 * TILE,
			h: first.h + 2 * TILE
		};
		return union(rects.filter((r) => meets(r, near)));
	}

	function fit() {
		const b = bounds();
		if (!width || !height) return;
		if (!b) return void (view = { zoom: 1, scrollX: width / 2, scrollY: height / 2 });
		const zoom = Math.max(0.1, zoomFor(b));
		view = {
			zoom,
			scrollX: width / 2 / zoom - b.x - b.w / 2,
			scrollY: height / 2 / zoom - b.y - b.h / 2
		};
	}

	// fit once the size is known and the first tiles are in (all of them, unless there are many)
	let fitted = false;
	$effect(() => {
		if (fitted || !width || !height) return;
		fitted = true;
		const ids = Object.values(untrack(() => ink.tiles));
		void Promise.all(ids.length <= 24 ? ids.map(load) : []).then(fit);
	});

	function zoomAt(p: { x: number; y: number }, k: number) {
		const zoom = Math.min(30, Math.max(0.1, view.zoom * k));
		view = {
			zoom,
			scrollX: view.scrollX + p.x / zoom - p.x / view.zoom,
			scrollY: view.scrollY + p.y / zoom - p.y / view.zoom
		};
	}

	const local = (e: { clientX: number; clientY: number }) => {
		const r = el!.getBoundingClientRect();
		return { x: e.clientX - r.left, y: e.clientY - r.top };
	};

	// the wheel listener can't be passive (Svelte's `onwheel` is)
	$effect(() => {
		const node = el;
		if (!node) return;
		const onWheel = (e: WheelEvent) => {
			e.preventDefault();
			// ctrl/⌘ (and trackpad pinches) zoom: a wheel notch (±100) is ×1.65, a pinch sends small steps
			if (e.ctrlKey || e.metaKey)
				zoomAt(local(e), Math.exp(-Math.max(-50, Math.min(50, e.deltaY)) / 100));
			else
				view = {
					...view,
					scrollX: view.scrollX - e.deltaX / view.zoom,
					scrollY: view.scrollY - e.deltaY / view.zoom
				};
		};
		node.addEventListener('wheel', onWheel, { passive: false });
		return () => node.removeEventListener('wheel', onWheel);
	});

	// drag with the mouse, one or two fingers, or the pencil: all of them pan, two fingers zoom
	const pointers = new Map<number, { x: number; y: number }>();
	function down(e: PointerEvent) {
		if (e.button !== 0 || (e.target as Element).closest('a, video, audio, iframe, button')) return;
		el!.setPointerCapture(e.pointerId);
		pointers.set(e.pointerId, local(e));
	}
	function move(e: PointerEvent) {
		if (!pointers.has(e.pointerId)) return;
		const prev = [...pointers.values()];
		pointers.set(e.pointerId, local(e));
		view = touchMove(view, prev, [...pointers.values()]);
	}
	const up = (e: PointerEvent) => pointers.delete(e.pointerId);

	// ---- the note again when coming back to the tab
	$effect(() => {
		const id = note.id;
		const refresh = () => {
			if (document.visibilityState === 'visible')
				fetchDoc('notes', id)
					.then((full) => (db.notes.items[id] = full))
					.catch(() => {});
		};
		addEventListener('focus', refresh);
		document.addEventListener('visibilitychange', refresh);
		return () => {
			removeEventListener('focus', refresh);
			document.removeEventListener('visibilitychange', refresh);
		};
	});

	// ---- PDF pages (the original file, drawn when in view, sharper when zoomed in)
	const pdfs = new Map<string, Promise<PDFDocumentProxy>>();
	async function pdf(fileId: string) {
		if (!pdfs.has(fileId))
			pdfs.set(
				fileId,
				(async () => {
					const pdfjs = await import('pdfjs-dist');
					pdfjs.GlobalWorkerOptions.workerSrc = (
						await import('pdfjs-dist/build/pdf.worker.min.mjs?url')
					).default;
					return pdfjs.getDocument({ url: `/files/${fileId}` }).promise;
				})()
			);
		return pdfs.get(fileId)!;
	}
	/** Pixels per point: 1, 2 or 4. */
	const res = $derived(
		2 **
			Math.ceil(Math.log2(Math.min(4, Math.max(1, view.zoom * (globalThis.devicePixelRatio ?? 1)))))
	);
	function pdfPage(item: Extract<InkItem, { kind: 'pdf' }>, scale: number) {
		return (canvas: HTMLCanvasElement) => {
			let task: { promise: Promise<void>; cancel(): void } | undefined;
			let gone = false;
			void (async () => {
				const page = await (await pdf(item.fileId)).getPage(item.pdf.page + 1);
				if (gone) return;
				const viewport = page.getViewport({ scale: (item.w / page.view[2]) * scale });
				const off = document.createElement('canvas');
				off.width = Math.round(viewport.width);
				off.height = Math.round(viewport.height);
				task = page.render({ canvas: off, viewport });
				await task.promise;
				// swap in one go, so the page doesn't flash white while it renders sharper
				canvas.width = off.width;
				canvas.height = off.height;
				canvas.getContext('2d')!.drawImage(off, 0, 0);
			})().catch(() => {});
			return () => {
				gone = true;
				task?.cancel();
			};
		};
	}
</script>

{#snippet place(i: InkItem)}
	{@const style = `left:${i.x}px;top:${i.y}px;width:${i.w}px;height:${i.h}px`}
	<!-- max-w-none: the layer has no width, and preflight caps images at 100% of it -->
	{#if i.kind === 'image'}
		<img src={`/files/${i.fileId}`} alt="" draggable="false" class="absolute max-w-none" {style} />
	{:else if i.kind === 'pdf'}
		<div class="absolute bg-white shadow-sm" {style}>
			{#if meets(i, shown)}<canvas class="size-full" {@attach pdfPage(i, res)}></canvas>{/if}
		</div>
	{:else if i.kind === 'note'}
		<iframe
			src={`/embed/note/${i.noteId}`}
			title={db.notes.items[i.noteId]?.title ?? 'Note'}
			class="absolute rounded-lg border bg-card"
			{style}
		></iframe>
	{:else if i.kind === 'file'}
		{@const f = db.files.items[i.fileId]}
		{@const mime = f?.mime ?? ''}
		{#if mime.startsWith('image/')}
			<img
				src={`/files/${i.fileId}`}
				alt={f?.name}
				draggable="false"
				class="absolute max-w-none"
				{style}
			/>
		{:else if mime.startsWith('video/')}
			<!-- svelte-ignore a11y_media_has_caption -->
			<video src={`/files/${i.fileId}`} controls class="absolute max-w-none bg-black" {style}
			></video>
		{:else if mime.startsWith('audio/')}
			<audio src={`/files/${i.fileId}`} controls class="absolute" {style}></audio>
		{:else}
			<a
				href={`/files/${i.fileId}`}
				target="_blank"
				class="absolute flex items-center gap-2 overflow-hidden rounded-lg border bg-card px-3 text-sm hover:bg-muted"
				{style}
				><FileIcon {mime} class="size-4 shrink-0 text-muted-foreground" /><span class="truncate"
					>{f?.name ?? 'File'}</span
				></a
			>
		{/if}
	{:else if i.kind === 'text'}
		<div
			class="absolute prose prose-sm max-w-none overflow-hidden prose-neutral dark:prose-invert"
			{style}
		>
			<!-- eslint-disable-next-line svelte/no-at-html-tags -- the user's own text -->
			{@html marked.parse(i.text)}
		</div>
	{/if}
{/snippet}

<div
	bind:this={el}
	bind:clientWidth={width}
	bind:clientHeight={height}
	role="presentation"
	class="relative h-full touch-none overflow-hidden bg-background select-none"
	onpointerdown={down}
	onpointermove={move}
	onpointerup={up}
	onpointercancel={up}
>
	<div
		class="absolute top-0 left-0 origin-top-left"
		style:transform="scale({view.zoom}) translate({view.scrollX}px, {view.scrollY}px)"
	>
		{#each ink.items as i (i.id)}{@render place(i)}{/each}
		<!-- Excalidraw's dark-mode colours, so ink looks as it does on canvases; drawn anew when
		     the zoom has settled (`settled`), so it is rasterised at the current scale -->
		{#if box}
			{#key settled}
				<svg
					class="pointer-events-none absolute overflow-visible dark:[filter:invert(93%)_hue-rotate(180deg)]"
					style:left="{box.x}px"
					style:top="{box.y}px"
					width={box.w}
					height={box.h}
					viewBox="{box.x} {box.y} {box.w} {box.h}"
					aria-hidden="true"
				>
					{#each strokes as p, k (k)}
						{#if p.clip}
							<clipPath id={p.clip.id}><path d={p.clip.d} transform={p.clip.transform} /></clipPath>
						{/if}
						<path
							d={pathOf(p, minR)}
							fill={p.fill}
							fill-opacity={p.opacity}
							clip-path={p.clip && `url(#${p.clip.id})`}
							class={p.marker ? 'mix-blend-multiply dark:mix-blend-normal' : ''}
						/>
					{/each}
				</svg>
			{/key}
		{/if}
	</div>
	{#if !ink.items.length && !Object.keys(ink.tiles).length}
		<p class="absolute inset-0 grid place-items-center text-sm text-muted-foreground">
			Nothing here yet. Ink notes are written in the iPad app.
		</p>
	{/if}
	<button
		class="absolute right-3 bottom-3 rounded-md border bg-panel px-2 py-1 text-xs text-muted-foreground tabular-nums hover:text-foreground"
		title="Fit to the window"
		onclick={fit}>{Math.round(view.zoom * 100)}%</button
	>
</div>
