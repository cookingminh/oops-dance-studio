import { useEffect, useState } from 'react';

// The Markdown renderer for the assistant's replies (ChatMarkdown) loads the first time a chat shows one.
// Returns the component once it's there, else null: until then (or if it can't load) the reply shows as plain text.
let loaded = null;
let loading = null;

function load() {
    if (!loading) {
        loading = import('./ChatMarkdown')
            .then((module) => {
                loaded = module.default;
                return loaded;
            })
            .catch((error) => {
                loading = null; // try again the next time it's needed
                throw error;
            });
    }
    return loading;
}

export function useChatMarkdown(needed) {
    const [component, setComponent] = useState(() => loaded);
    useEffect(() => {
        if (!needed || component) return undefined;
        let live = true;
        load()
            .then((Renderer) => live && setComponent(() => Renderer))
            .catch(() => {});
        return () => {
            live = false;
        };
    }, [needed, component]);
    return component;
}
