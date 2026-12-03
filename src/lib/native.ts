// The iPad app (ios/, docs/native_swift.md) shows these pages in a WKWebView with a script message
// handler named `commonplace`. Inside it the app's own sidebar switches apps and holds the notes
// tree, and ink notes open on its native canvas.

type Handler = { postMessage(msg: unknown): void };
const handler = () =>
	(globalThis as { webkit?: { messageHandlers?: { commonplace?: Handler } } }).webkit
		?.messageHandlers?.commonplace;

/** Running inside the iPad app. */
export const inApp = () => !!handler();

/** Messages to the app: `{ open: noteId }` (an ink note), `{ apps: { label, href }[] }`. */
export const post = (msg: Record<string, unknown>) => handler()?.postMessage(msg);
