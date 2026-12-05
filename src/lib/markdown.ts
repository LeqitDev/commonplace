// Markdown as HTML for `{@html}` (browser only): marked passes raw HTML through, so the result is
// sanitised, in case the text ever came from outside (a mail turned into a note, say).
import DOMPurify from 'dompurify';
import { marked } from 'marked';

export const mdHtml = (s: string) => DOMPurify.sanitize(marked.parse(s, { async: false }));
