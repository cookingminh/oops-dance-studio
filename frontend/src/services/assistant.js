import { supabase } from '@/lib/supabase';

// The assistant in the chat with the studio (agent/docs/chat-integration.md; api-contract §3 / §5 Support chat).
// After each message a person writes, the chat asks the agent (AWS, VITE_AGENT_API_URL) to answer the conversation:
// POST {thread_id} to /chat with the person's own access token. The agent reads the conversation with that token
// and writes its reply as the assistant's account; the reply arrives by Realtime like any other message.
//   * Only while the assistant answers the conversation: a bot is set up (support_status().assistant), it is on for
//     the conversation (ai_enabled) and nobody from the studio has it (assigned_to). See assistantAnswers().
//   * Unset VITE_AGENT_API_URL = no assistant here: the chat keeps the studio's hours.
const AGENT_URL = (import.meta.env.VITE_AGENT_API_URL ?? '').trim().replace(/\/+$/, '');

export const assistantConfigured = Boolean(AGENT_URL);

// How long the chat shows "The assistant is replying…" before it gives up waiting.
export const ASSISTANT_WAIT_MS = 30_000;

// The assistant answers at all (a bot is set up and this app knows where the agent is).
export const assistantOn = (status) => assistantConfigured && Boolean(status?.assistant);

// The assistant answers this conversation now.
export const assistantAnswers = (status, thread) =>
    assistantOn(status) && Boolean(thread) && thread.ai_enabled !== false && !thread.assigned_to && thread.status !== 'closed';

// Ask the agent to answer the conversation. Never throws and never holds up the chat: → 'asked' | 'busy' (503: the
// assistant is busy) | 'failed' (anything else; staff answer instead).
export async function askAssistant(threadId) {
    if (!AGENT_URL) return 'failed';
    try {
        const { data } = await supabase.auth.getSession();
        const token = data?.session?.access_token;
        if (!token) return 'failed';
        const response = await fetch(`${AGENT_URL}/chat`, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${token}` },
            body: JSON.stringify({ thread_id: threadId }),
        });
        if (response.status === 503) return 'busy';
        return response.ok ? 'asked' : 'failed';
    } catch {
        return 'failed';
    }
}
