// The assistant in the chat (agent/docs/chat-integration.md; services/assistant.js; migration
// 20261117003500_support_assistant.sql), on the 'assistant' project: the app on port 5175 with VITE_AGENT_API_URL
// pointing at a stand-in agent this spec runs on port 5199 (playwright.config.js), so no test reaches the real one.
// The stand-in does what agent/lambda_src/chat.py does: reads the conversation with the person's own token and
// answers through support_ai_reply as the bot account.
//   * each message the person writes (the first one too) goes to the agent with their token; "The assistant is
//     replying…" shows until the reply arrives; the reply is formatted
//   * busy (503): a line says staff will answer, the chat goes on
//   * a hand-over (or staff taking the conversation) stops the calls; staff carry on
//   * staff see in the Inbox what the assistant did (answered, handed over); the Activity page names the bot as
//     the AI assistant; the bot isn't a person on the People page
//   * at night, with the assistant, a person can still ask; without a bot the studio is offline as before
//   * a person ends their own chat (paused at night, staff helping) and asks something new, which the assistant answers
// The bot and the chat hours are set with psql in the database container (no service-role key) and put back after.
import http from 'node:http';
import { test, expect } from '@playwright/test';
import { DB_CONTAINER, canUseDb, dbSql, deleteAccount, login, rest, rpc, signUpStudent, staffJwt } from './support.js';

test.describe.configure({ mode: 'serial' });
test.skip(!canUseDb(), `needs the local database container (${DB_CONTAINER}) to set up the assistant's bot and the chat hours`);

const AGENT_PORT = 5199; // VITE_AGENT_API_URL of the 'assistant' project: http://127.0.0.1:5199/agent
const HOURS = { open: "('00:00', '24:00', '24:00')", closed: "('00:00', '00:00', '00:00')" };
const setHours = (phase) =>
    dbSql(`update public.site_settings set (support_opens, support_last_start, support_closes) = ${HOURS[phase]} where id = 1;`);

const QUESTION = 'Tối nay còn phòng trống không ạ?';
const RUN = Date.now() % 100000;

let agentServer;
let bot; // { id, jwt }: the assistant's account
let before; // the hours and the bot before the spec
const people = []; // accounts the spec made
const calls = []; // what the chat sent to the agent: { path, threadId, token }
let mode = 'reply'; // what the agent does next: 'reply' | 'handoff' | 'busy'
let gate = null; // { promise, open }: while set, the agent waits before answering

const panelOf = (page) => page.locator('.supportPanel');
const write = async (page, text, label = 'Write a message…') => {
    await panelOf(page).getByLabel(label).fill(text);
    await panelOf(page).getByRole('button', { name: 'Send' }).click();
    await expect(panelOf(page).locator('.supportMsg.is-customer').last()).toContainText(text);
};
const ask = async (page, topic, text) => {
    await panelOf(page).locator('.supportNew').getByRole('radio', { name: topic }).check();
    await write(page, text, 'Write your question…');
};
const signUp = async (label) => {
    const person = await signUpStudent(label, `Assistant ${label} ${RUN}`);
    people.push(person.id);
    return person;
};
const holdTheAgent = () => {
    let release;
    const promise = new Promise((resolve) => {
        release = resolve;
    });
    gate = {
        promise,
        open: () => {
            gate = null;
            release();
        },
    };
};

// The stand-in agent (agent/lambda_src/chat.py, shortened): POST /agent/chat {thread_id}, Bearer <person's token>.
async function answer(threadId, token) {
    const asked = await rest(token, `support_messages?thread_id=eq.${threadId}&sender_kind=eq.customer&select=id,body&order=id.desc&limit=1`);
    const last = asked.data?.[0];
    if (!last) return { status: 404, body: { error: 'thread not found' } };
    const handoff = mode === 'handoff';
    const result = await rpc(bot.jwt, 'support_ai_reply', {
        p_thread: threadId,
        p_reply_to: last.id,
        p_body: handoff ? 'Mình chuyển bạn cho **staff** nhé.' : 'Phòng **Studio A** còn trống tối nay, từ 19:00.',
        p_handoff: handoff,
    });
    return { status: 200, body: { action: 'replied', result: result.data } };
}
function startAgent() {
    const cors = {
        'Access-Control-Allow-Origin': '*',
        'Access-Control-Allow-Headers': 'authorization, content-type',
        'Access-Control-Allow-Methods': 'POST, OPTIONS',
    };
    agentServer = http.createServer((request, response) => {
        if (request.method === 'OPTIONS') {
            response.writeHead(204, cors).end();
            return;
        }
        let raw = '';
        request.on('data', (chunk) => (raw += chunk));
        request.on('end', async () => {
            const token = (request.headers.authorization ?? '').replace(/^Bearer /, '');
            const threadId = JSON.parse(raw || '{}').thread_id;
            calls.push({ path: request.url, threadId, token });
            if (gate) await gate.promise;
            const { status, body } = mode === 'busy' ? { status: 503, body: { error: 'busy' } } : await answer(threadId, token);
            response.writeHead(status, { ...cors, 'Content-Type': 'application/json' }).end(JSON.stringify(body));
        });
    });
    return new Promise((resolve) => agentServer.listen(AGENT_PORT, '127.0.0.1', resolve));
}

test.beforeAll(async () => {
    before = dbSql(`select concat_ws('|', s.support_opens, s.support_last_start, s.support_closes, coalesce(c.bot_user_id::text, ''))
                      from public.site_settings s, private.ai_config c where s.id = 1 and c.id = 1;`).split('|');
    bot = await signUp('bot');
    dbSql(`select private.ai_set_bot('${bot.id}');`);
    setHours('open');
    await startAgent();
});

let page;
let threadId;

test.afterAll(async () => {
    await page?.close();
    const [opens, lastStart, closes, botId] = before ?? [];
    if (opens) {
        dbSql(`update public.site_settings set (support_opens, support_last_start, support_closes) = ('${opens}', '${lastStart}', '${closes}') where id = 1;
               update private.ai_config set bot_user_id = ${botId ? `'${botId}'` : 'null'} where id = 1;`);
    }
    await new Promise((resolve) => (agentServer ? agentServer.close(resolve) : resolve()));
    for (const id of people) await deleteAccount(id); // their chats go with them
});

test('a new question goes to the assistant, which answers while "replying" shows', async ({ browser }) => {
    const student = await signUp('chat');
    page = await browser.newPage();
    await login(page, student.email);
    await page.locator('.supportBubble').click();
    const panel = panelOf(page);
    await expect(panel.locator('.supportHint')).toContainText('The assistant answers right away');

    holdTheAgent();
    await ask(page, 'Room booking', QUESTION);
    await expect(panel.locator('.supportTyping.isAssistant')).toContainText('The assistant is replying…');
    await expect.poll(() => calls.length).toBe(1);
    const [call] = calls;
    expect(call.path).toBe('/agent/chat');
    // The person's own token, for their own conversation.
    const theirs = await rest(call.token, `support_threads?id=eq.${call.threadId}&select=customer_id,ai_enabled`);
    expect(theirs.data).toEqual([{ customer_id: student.id, ai_enabled: true }]);
    threadId = call.threadId;

    gate.open();
    const reply = panel.locator('.supportMsg.is-ai');
    await expect(reply.locator('strong')).toHaveText('Studio A');
    await expect(panel.locator('.supportTyping.isAssistant')).toHaveCount(0);
    await expect(panel.locator('.supportState')).toHaveText('The assistant is helping you');
    await expect(panel.locator('.supportWaiting')).toHaveCount(0);
});

test('each message the person writes goes to it', async () => {
    await write(page, 'Còn tối thứ Bảy thì sao ạ?');
    await expect.poll(() => calls.length).toBe(2);
    expect(calls[1].threadId).toBe(threadId);
    await expect(panelOf(page).locator('.supportMsg.is-ai')).toHaveCount(2);
});

test('busy: a line says staff will answer, and the chat goes on', async () => {
    mode = 'busy';
    await write(page, 'Giá phòng bao nhiêu ạ?');
    await expect(panelOf(page).locator('.supportAssistantNote')).toHaveText('The assistant can’t answer right now. Staff will reply soon.');
    await expect(panelOf(page).locator('.supportTyping.isAssistant')).toHaveCount(0);
    await expect(panelOf(page).getByLabel('Write a message…')).toBeEnabled();
    mode = 'reply';
});

test('a hand-over: staff carry on, and the chat stops asking the assistant', async () => {
    const panel = panelOf(page);
    mode = 'handoff';
    await write(page, 'Cho mình nói chuyện với nhân viên.');
    await expect(panel.locator('.supportMsg.event-handed_over')).toHaveText(/The assistant passed your chat to the studio\. Someone will join soon\./);
    await expect(panel.locator('.supportAssistantNote')).toHaveCount(0);
    await expect(panel.locator('.supportState')).toHaveText('Waiting for staff');
    await expect(panel.locator('.supportWaiting')).toBeVisible();
    mode = 'reply';

    const asked = calls.length;
    await write(page, 'Mình chờ nhé.');
    await page.waitForTimeout(1500);
    expect(calls.length, 'no call after the hand-over').toBe(asked);
    await expect(panel.locator('.supportTyping.isAssistant')).toHaveCount(0);
});

test('staff taking a conversation switch the assistant off', async ({ browser }) => {
    const other = await signUp('taken');
    const second = await browser.newPage();
    try {
        await login(second, other.email);
        await second.locator('.supportBubble').click();
        await ask(second, 'Classes & schedule', 'Người mới nên học lớp nào ạ?');
        await expect(panelOf(second).locator('.supportMsg.is-ai')).toHaveCount(1);
        const theirs = calls[calls.length - 1].threadId;

        const claimed = await rpc(await staffJwt(), 'support_claim', { p_thread: theirs });
        expect(claimed.status, JSON.stringify(claimed.data)).toBe(200);
        await expect(panelOf(second).locator('.supportState')).toHaveText('Nam is helping you');

        const asked = calls.length;
        await write(second, 'Lớp đó học mấy giờ ạ?');
        await second.waitForTimeout(1500);
        expect(calls.length, 'no call once staff have it').toBe(asked);
    } finally {
        await second.close();
    }
});

test('staff see in the Inbox what the assistant did; the Activity page names it', async ({ browser }) => {
    const staff = await browser.newPage();
    try {
        await login(staff, 'staff@demo.oopsdance.test');
        await staff.goto('/admin/inbox');
        // Both wait for staff: the hand-over, and the one Nam took after the assistant answered.
        const handed = staff.locator('.inboxRow').filter({ hasText: `Assistant chat ${RUN}` });
        const taken = staff.locator('.inboxRow').filter({ hasText: `Assistant taken ${RUN}` });
        await expect(handed.locator('.inboxChip.isHandedOver')).toHaveText('Handed over by AI');
        await expect(taken.locator('.inboxChip.isAssistant')).toHaveText('Answered by AI');
        await expect(handed.locator('.inboxRowPreview')).toContainText('Mình chờ nhé.');

        await handed.click();
        const thread = staff.locator('.inboxThread');
        await expect(thread.locator('.inboxNote.is-handed_over')).toContainText('The assistant handed the chat to staff');
        await expect(thread.locator('.inboxMsg.is-studio .chatMd strong').first()).toHaveText('Studio A');
    } finally {
        await staff.close();
    }

    const admin = await browser.newPage();
    try {
        await login(admin, 'admin@demo.oopsdance.test');
        await admin.goto(`/admin/activity?q=${RUN}`);
        const line = admin.locator('.alogItem').filter({ hasText: `Assistant bot ${RUN} handed Assistant chat ${RUN}’s chat to staff` });
        await expect(line).toHaveCount(1);
        await expect(line.locator('.roleChip')).toHaveText('AI assistant');
    } finally {
        await admin.close();
    }
});

test('the bot is not a person on the People page', async ({ browser }) => {
    await signUp('people');
    const admin = await browser.newPage();
    try {
        await login(admin, 'admin@demo.oopsdance.test');
        await admin.goto('/admin/users');
        await admin.getByLabel('Search people').fill(`Assistant ${RUN}`); // (digits alone search phone numbers)
        const everyone = admin.getByRole('list', { name: 'Everyone at the studio' });
        await expect(everyone.getByRole('button').filter({ hasText: `Assistant people ${RUN}` })).toBeVisible();
        await expect(everyone.getByText(`Assistant bot ${RUN}`)).toHaveCount(0);
    } finally {
        await admin.close();
    }
});

test('at night the assistant answers; a hand-over waits for the morning', async ({ browser }) => {
    setHours('closed');
    const owl = await signUp('night');
    const night = await browser.newPage();
    try {
        await login(night, owl.email);
        await night.locator('.supportBubble').click();
        const panel = panelOf(night);
        await expect(panel.locator('.supportStatusLine')).toHaveText('The assistant answers now · staff from 00:00');
        await ask(night, 'Account', 'Mình quên mật khẩu thì làm sao?');
        await expect(panel.locator('.supportMsg.is-ai')).toHaveCount(1);
        await expect(panel.getByLabel('Write a message…')).toBeEnabled();

        mode = 'handoff';
        await write(night, 'Mình cần nhân viên giúp.');
        await expect(panel.locator('.supportMsg.event-handed_over_later')).toHaveText(
            /The assistant passed your chat to the studio\. Staff will carry on from 00:00\./
        );
        await expect(panel.locator('.supportComposer.isDisabled')).toContainText('Chat is paused until 00:00');
    } finally {
        mode = 'reply';
        await night.close();
    }
});

test('a person ends their own chat, paused at night and taken by staff, then asks the assistant anew', async ({ browser }) => {
    setHours('open');
    const person = await signUp('ends');
    const tab = await browser.newPage();
    try {
        await login(tab, person.email);
        await tab.locator('.supportBubble').click();
        await ask(tab, 'Tuition & payment', 'Mình chuyển khoản rồi mà chưa thấy cập nhật.');
        await expect(panelOf(tab).locator('.supportMsg.is-ai')).toHaveCount(1);
        const theirs = calls[calls.length - 1].threadId;
        const answered = await rpc(await staffJwt(), 'support_send', { p_thread: theirs, p_body: 'Để mình kiểm tra nhé.' });
        expect(answered.status, JSON.stringify(answered.data)).toBe(200);
        await expect(panelOf(tab).locator('.supportState')).toHaveText('Nam is helping you');

        // Night: the chat is paused for them, and they can still end it.
        setHours('closed');
        await tab.reload();
        await tab.locator('.supportBubble').click();
        const panel = panelOf(tab);
        await expect(panel.locator('.supportComposer.isDisabled')).toContainText('Chat is paused until 00:00');
        await panel.getByRole('button', { name: 'End chat' }).click();
        await expect(panel.getByRole('group', { name: 'End this chat?' })).toBeVisible();
        await panel.getByRole('button', { name: 'Yes, end it' }).click();
        await expect(panel.locator('.supportMsg.event-closed')).toContainText('You closed this chat.');
        await expect(panel.locator('.supportState')).toHaveText('Chat closed');
        const closed = await rest(person.jwt, `support_threads?id=eq.${theirs}&select=status,closed_by`);
        expect(closed.data).toEqual([{ status: 'closed', closed_by: 'customer' }]);

        // Something new, at night: the assistant answers it.
        await panel.getByRole('button', { name: 'Ask a new question' }).click();
        await ask(tab, 'Room booking', 'Tối mai còn phòng không?');
        await expect(panel.locator('.supportMsg.is-ai')).toHaveCount(1);
        expect(calls[calls.length - 1].threadId).not.toBe(theirs);
    } finally {
        await tab.close();
        setHours('open');
    }
});

test('a long chat keeps its newest line in view while ending it: above the question, then above "Ask a new question"', async ({ browser }) => {
    setHours('open');
    const person = await signUp('long');
    const tab = await browser.newPage();
    try {
        await login(tab, person.email);
        await tab.locator('.supportBubble').click();
        await ask(tab, 'Classes & schedule', 'Lớp Newbie học thử được không ạ?');
        await expect(panelOf(tab).locator('.supportMsg.is-ai')).toHaveCount(1);
        const theirs = calls[calls.length - 1].threadId;
        // Enough messages to scroll.
        for (const line of ['Được bạn nhé.', 'Bạn muốn đi tối thứ Tư hay thứ Sáu?', 'Bạn mang giày đế mềm nhé.', 'Hẹn gặp bạn ở lớp!']) {
            const sent = await rpc(await staffJwt(), 'support_send', { p_thread: theirs, p_body: line });
            expect(sent.status, JSON.stringify(sent.data)).toBe(200);
        }
        const panel = panelOf(tab);
        await expect(panel.locator('.supportMsg.is-staff:not(.is-ai)')).toHaveCount(4);
        // The question takes more room than the text box did: the newest message stays in view above it.
        await expect(panel.getByText('Hẹn gặp bạn ở lớp!')).toBeInViewport({ ratio: 1 });
        await panel.getByRole('button', { name: 'End chat' }).click();
        await expect(panel.getByRole('group', { name: 'End this chat?' })).toBeVisible();
        await expect(panel.getByText('Hẹn gặp bạn ở lớp!')).toBeInViewport({ ratio: 1 });
        await panel.getByRole('group', { name: 'End this chat?' }).getByRole('button', { name: 'Yes, end it' }).click();
        // So do the closed note and its button.
        await expect(panel.getByRole('button', { name: 'Ask a new question' })).toBeVisible();
        await expect(panel.locator('.supportMsg.event-closed')).toBeInViewport({ ratio: 1 });
    } finally {
        await tab.close();
    }
});

test('without a bot, the studio is offline at night as before', async ({ browser }) => {
    setHours('closed');
    dbSql('select private.ai_set_bot(null);');
    const late = await signUp('late');
    const offline = await browser.newPage();
    try {
        await login(offline, late.email);
        await offline.locator('.supportBubble').click();
        await expect(panelOf(offline).locator('.supportOffline')).toContainText('The studio is offline');
        await expect(panelOf(offline).locator('.supportStatusLine')).toHaveText('Offline · back at 00:00');
    } finally {
        await offline.close();
        dbSql(`select private.ai_set_bot('${bot.id}');`);
        setHours('open');
    }
});
