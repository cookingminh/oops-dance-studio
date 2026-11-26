// An assistant's Markdown reply as one plain line, for the short previews (next to the chat bubble, "Past chats",
// the Inbox list): the marks go, the words stay. Close enough for a line that gets cut short; the reply itself is
// shown formatted (ChatMarkdown).

// Escaped marks (\*) are set aside first, so they aren't read as formatting, and come back as the plain mark.
const PUNCTUATION = /\\([!-/:-@[-`{-~])/g;
const hide = (mark) => String.fromCharCode(0xe000 + mark.charCodeAt(0));
const HIDDEN = /[\ue021-\ue07e]/g;
const unhide = (char) => String.fromCharCode(char.charCodeAt(0) - 0xe000);

const NOT_WORD = '[^\\p{L}\\p{N}_]';
const RULES = [
    [/^[ \t]*(?:```|~~~).*$/gm, ''], // code fences
    [/^[ \t]{0,3}(?:[-*_][ \t]*){3,}$/gm, ''], // lines across
    [/^[ \t]*\|?(?:[ \t]*:?-+:?[ \t]*\|)+[ \t]*(?::?-+:?[ \t]*)?$/gm, ''], // a table's line under its header
    [/^[ \t]*\|(.*)\|[ \t]*$/gm, (_, cells) => cells.split('|').map((cell) => cell.trim()).join(' · ')], // table rows
    [/!\[([^\]]*)\]\([^)]*\)/g, '$1'], // images: their alt text
    [/\[([^\]]+)\]\([^)]*\)/g, '$1'], // links: their text
    [/^[ \t]{0,3}#{1,6}[ \t]+/gm, ''], // heading marks
    [/^[ \t]{0,3}>[ \t]?/gm, ''], // quote marks
    [/^([ \t]*)(?:[-*+]|\d+[.)])[ \t]+\[[ xX]\][ \t]+/gm, '$1'], // task boxes
    [/^([ \t]*)[-*+][ \t]+/gm, '$1• '], // bullets
    [/\*\*(\S(?:.*?\S)?)\*\*/g, '$1'], // bold
    [new RegExp(`(^|${NOT_WORD})__(\\S(?:.*?\\S)?)__(?=${NOT_WORD}|$)`, 'gu'), '$1$2'],
    [/\*(\S(?:.*?\S)?)\*/g, '$1'], // italic
    [new RegExp(`(^|${NOT_WORD})_(\\S(?:.*?\\S)?)_(?=${NOT_WORD}|$)`, 'gu'), '$1$2'],
    [/~~(\S(?:.*?\S)?)~~/g, '$1'], // struck out
    [/`([^`\n]+)`/g, '$1'], // code
    [/<br\s*\/?>/gi, ' '],
];

export function markdownLine(text) {
    if (!text) return text;
    let line = text.replace(PUNCTUATION, (_, mark) => hide(mark));
    for (const [pattern, replacement] of RULES) line = line.replace(pattern, replacement);
    return line.replace(HIDDEN, unhide).replace(/\s+/g, ' ').trim();
}
