import Markdown from 'react-markdown';
import remarkBreaks from 'remark-breaks';
import remarkGfm from 'remark-gfm';
import { Link } from 'react-router-dom';
import './chatMarkdown.scss';

// An assistant's reply in a chat, written in Markdown (GitHub flavour: lists, tables, ~~struck out~~), shown
// formatted. Loaded on demand (useChatMarkdown): the renderer is its own chunk.
//   * A single line break stays a line break, as in the plain-text messages.
//   * Nothing in a reply runs: raw HTML shows as text, and links other than http(s), mailto and tel are plain text.
//   * Nothing in a reply loads: images are never fetched (a reply could point one at a tracker); their alt text shows.
//   * Headings are bold lines, and wide tables and code scroll sideways inside the bubble.
// A link to a page of this site opens in place (the chat stays open); others open in a new tab. `newTab` opens
// every link in a new tab (staff reading a conversation in the Inbox stay where they are).
const PLUGINS = [remarkGfm, remarkBreaks];
const OUTSIDE = /^(https?:|mailto:|tel:)/i;

// The path of a link to this site ("/rooms", or a full address on this origin), else null.
function sitePath(href) {
    if (href.startsWith('/') && !href.startsWith('//')) return href;
    try {
        const url = new URL(href);
        return url.origin === window.location.origin ? `${url.pathname}${url.search}${url.hash}` : null;
    } catch {
        return null;
    }
}

const linkOpening = (everyInNewTab) =>
    function ChatLink({ href = '', children }) {
        const path = sitePath(href);
        if (path && !everyInNewTab) return <Link to={path}>{children}</Link>;
        if (path || OUTSIDE.test(href)) {
            return (
                <a href={href} target="_blank" rel="noopener noreferrer">
                    {children}
                </a>
            );
        }
        return <span>{children}</span>;
    };

const Heading = ({ children }) => <p className="chatMdHeading">{children}</p>;
const Picture = ({ alt }) => (alt ? <span className="chatMdImage">{alt}</span> : null);
const Table = ({ children }) => (
    <div className="chatMdScroll" tabIndex={0}>
        <table>{children}</table>
    </div>
);
const Code = ({ children }) => (
    <pre className="chatMdScroll" tabIndex={0}>
        {children}
    </pre>
);

const BLOCKS = { h1: Heading, h2: Heading, h3: Heading, h4: Heading, h5: Heading, h6: Heading, img: Picture, table: Table, pre: Code };
const IN_PLACE = { ...BLOCKS, a: linkOpening(false) };
const NEW_TAB = { ...BLOCKS, a: linkOpening(true) };

const ChatMarkdown = ({ text, newTab = false }) => (
    <div className="chatMd">
        <Markdown remarkPlugins={PLUGINS} components={newTab ? NEW_TAB : IN_PLACE}>
            {text}
        </Markdown>
    </div>
);

export default ChatMarkdown;
