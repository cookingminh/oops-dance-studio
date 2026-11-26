// The assistant's replies in Markdown (ui/chat-markdown): formatted in the student's chat and in the staff Inbox;
// nothing in a reply runs or loads (raw HTML is text, a javascript: link is text, images are never fetched);
// a link to a page of the site opens in place (on a phone it also closes the chat), other links open in a new tab;
// the previews (next to the bubble, the Inbox list) show the reply as plain text; people's own messages stay as typed.
// Nothing writes assistant messages yet, so the spec puts its conversation in the local database with psql in the
// database container (as activity.spec.js does); the chat hours don't matter, the conversation is already open.
import { test, expect } from '@playwright/test';
import { execFileSync } from 'node:child_process';
import { deleteAccount, login, signUpStudent } from './support.js';

test.describe.configure({ mode: 'serial' });

const DB_CONTAINER = process.env.SUPABASE_DB_CONTAINER ?? 'supabase_db_oops-dance-studio';
function canUseDb() {
    try {
        execFileSync('docker', ['exec', DB_CONTAINER, 'true'], { stdio: 'ignore' });
        return true;
    } catch {
        return false;
    }
}
test.skip(!canUseDb(), `needs the local database container (${DB_CONTAINER}) to add the assistant's messages`);

const sql = (statement) =>
    execFileSync('docker', ['exec', '-i', DB_CONTAINER, 'psql', '-U', 'postgres', '-qAt', '-v', 'ON_ERROR_STOP=1'], {
        input: statement,
        encoding: 'utf8',
    }).trim();

const TRACKER = '127.0.0.1:9'; // nothing listens there; any request to it is a failure
const QUESTION = 'Tối nay còn phòng **trống** không? Nhóm mình 2 * 3 = 6 người.';
const REPLY = `Chào bạn! Phòng **Studio A** còn trống tối nay:

- 18:00 – 19:00
- 20:00 – 21:00

Để đặt phòng:
1. Vào trang [Đặt phòng](/rooms)
2. Chọn giờ rồi bấm *Đặt*

| Phòng | Giá mỗi giờ |
|---|---:|
| Studio A | 200.000đ |
| Studio B | 150.000đ |

Giờ mở cửa:
08:00 – 22:00

Mã ưu đãi: \`OOPS10\`

> Lưu ý: đặt cọc 50% để giữ phòng.

![sơ đồ phòng](http://${TRACKER}/pixel.png?leak=booking)
[bấm vào đây](javascript:alert(1)) · <img src="http://${TRACKER}/raw.png"> <b>không in đậm</b>
Xem thêm trên [Facebook của Oops](https://www.facebook.com/oopsdance).`;
const LATER = '**Tin mới:** phòng _Studio B_ còn `2` slot lúc 20:00.';

let page;
let student; // { email, id, jwt, name }
let threadId;
const fetched = []; // requests to the tracker, from any page of the spec
const frames = []; // Realtime frames the student's page received

const panel = () => page.locator('.supportPanel');
const reply = () => panel().locator('.supportMsg.is-ai').first().locator('.chatMd');
const watch = (target) => target.on('request', (request) => request.url().includes(TRACKER) && fetched.push(request.url()));

test.beforeAll(async ({ browser }) => {
    student = await signUpStudent('chat-markdown', `Chat Markdown ${Date.now() % 100000}`);
    // The question, then the assistant's reply (one statement each: the chat orders messages by id).
    threadId = Number(
        sql(`
            insert into public.support_threads (customer_id, category, opened_from, waiting_since)
            values ('${student.id}', 'booking', '/rooms', now() - interval '1 minute')
            returning id \\gset
            insert into public.support_messages (thread_id, sender_kind, sender_id, sender_name, body, created_at)
            values (:id, 'customer', '${student.id}', '${student.name}', $q$${QUESTION}$q$, now() - interval '1 minute');
            insert into public.support_messages (thread_id, sender_kind, body) values (:id, 'ai', $r$${REPLY}$r$);
            select :id;`)
    );
    expect(threadId).toBeGreaterThan(0);
    page = await browser.newPage();
    watch(page);
    page.on('websocket', (socket) => socket.on('framereceived', ({ payload }) => frames.push(String(payload))));
});

test.afterAll(async () => {
    await page?.close();
    await deleteAccount(student?.id); // the conversation goes with the account
});

test("the assistant's reply is formatted in the student's chat", async () => {
    await login(page, student.email);
    await page.locator('.supportBubble').click();
    await expect(reply()).toBeVisible();

    await expect(reply().locator('strong').first()).toHaveText('Studio A');
    await expect(reply().locator('ul > li')).toHaveText(['18:00 – 19:00', '20:00 – 21:00']);
    await expect(reply().locator('ol > li')).toHaveCount(2);
    await expect(reply().locator('ol > li').last().locator('em')).toHaveText('Đặt');
    await expect(reply().locator('table tr')).toHaveCount(3);
    await expect(reply().locator('td').filter({ hasText: '200.000đ' })).toBeVisible();
    await expect(reply().locator('code')).toHaveText('OOPS10');
    await expect(reply().locator('blockquote')).toContainText('đặt cọc 50%');
    // A single line break stays a line break.
    await expect(reply().locator('p').filter({ hasText: 'Giờ mở cửa:' }).locator('br')).toHaveCount(1);
    // Headings and lists keep the chat's size: no page headings inside a message.
    await expect(reply().locator('h1, h2, h3, h4, h5, h6')).toHaveCount(0);
});

test('nothing in a reply runs or loads', async () => {
    // Images: the alt text only; raw HTML: shown as text.
    await expect(reply().locator('img')).toHaveCount(0);
    await expect(reply().locator('.chatMdImage')).toHaveText('sơ đồ phòng');
    await expect(reply().locator('b')).toHaveCount(0);
    await expect(reply()).toContainText('<b>không in đậm</b>');
    await expect(reply()).toContainText(`<img src="http://${TRACKER}/raw.png">`);
    // A javascript: link is plain text.
    await expect(reply().getByText('bấm vào đây')).toBeVisible();
    await expect(reply().locator('a', { hasText: 'bấm vào đây' })).toHaveCount(0);
    await expect(reply().locator('a[href^="javascript"]')).toHaveCount(0);
    expect(fetched).toEqual([]);
});

test('a link to a page of the site opens in place; others in a new tab', async () => {
    const outside = reply().getByRole('link', { name: 'Facebook của Oops' });
    await expect(outside).toHaveAttribute('href', 'https://www.facebook.com/oopsdance');
    await expect(outside).toHaveAttribute('target', '_blank');
    await expect(outside).toHaveAttribute('rel', 'noopener noreferrer');

    const inside = reply().getByRole('link', { name: 'Đặt phòng' });
    await expect(inside).toHaveAttribute('href', '/rooms');
    await expect(inside).not.toHaveAttribute('target', /.+/);
    await page.evaluate(() => {
        window.sameDocument = true;
    });
    await inside.click();
    await expect(page).toHaveURL(/\/rooms$/);
    expect(await page.evaluate(() => window.sameDocument), 'no full page load').toBe(true);
    await expect(panel(), 'the chat stays open on a wide screen').toBeVisible();
});

test("the student's own message stays as typed", async () => {
    const mine = panel().locator('.supportMsg.is-customer');
    await expect(mine).toContainText(QUESTION);
    await expect(mine.locator('strong, em')).toHaveCount(0);
});

test('a reply while the chat is closed: the preview is plain text', async () => {
    const from = frames.length;
    await panel().getByRole('button', { name: 'Close the chat' }).first().click();
    await expect(panel()).toBeHidden();
    // The bubble listens for replies while the chat is closed: add the reply once Realtime says it's listening.
    await expect
        .poll(() => frames.slice(from).some((frame) => frame.includes(`support-thread-${threadId}-`) && frame.includes('Subscribed to PostgreSQL')), {
            timeout: 15_000,
        })
        .toBe(true);
    sql(`insert into public.support_messages (thread_id, sender_kind, body) values (${threadId}, 'ai', $r$${LATER}$r$);`);

    const preview = page.locator('.supportPreview');
    await expect(preview.locator('.supportTeaserFrom')).toHaveText('Assistant');
    await expect(preview.locator('.supportPreviewLine')).toHaveText('Tin mới: phòng Studio B còn 2 slot lúc 20:00.');
});

test('staff see it formatted in the Inbox, links in a new tab; the list shows plain text', async ({ browser }) => {
    const staff = await browser.newPage();
    watch(staff);
    try {
        await login(staff, 'staff@demo.oopsdance.test');
        await staff.goto('/admin/inbox');
        const row = staff.locator('.inboxRow').filter({ hasText: student.name });
        await expect(row.locator('.inboxRowPreview')).toContainText('Tin mới: phòng Studio B còn 2 slot');
        await expect(row.locator('.inboxRowPreview')).not.toContainText('**');

        await row.click();
        const first = staff.locator('.inboxThread .inboxMsg.is-studio .chatMd').first();
        await expect(first.locator('strong').first()).toHaveText('Studio A');
        await expect(first.locator('ul > li')).toHaveCount(2);
        await expect(first.locator('img')).toHaveCount(0);
        // Staff stay in the Inbox: every link opens in a new tab, the site's own too.
        await expect(first.getByRole('link', { name: 'Đặt phòng' })).toHaveAttribute('target', '_blank');
        await expect(first.getByRole('link', { name: 'Facebook của Oops' })).toHaveAttribute('target', '_blank');
        // The student's question stays as typed.
        await expect(staff.locator('.inboxThread .inboxMsg.is-customer')).toContainText(QUESTION);
        expect(fetched).toEqual([]);
    } finally {
        await staff.close();
    }
});

test('on a phone, a link to a page of the site closes the chat', async ({ browser }) => {
    const phone = await browser.newPage({ viewport: { width: 390, height: 844 } });
    try {
        await login(phone, student.email);
        await phone.goto('/classes');
        await phone.locator('.supportBubble').click();
        const chat = phone.locator('.supportPanel');
        const link = chat.locator('.supportMsg.is-ai .chatMd').first().getByRole('link', { name: 'Đặt phòng' });
        await link.click();
        await expect(phone).toHaveURL(/\/rooms$/);
        await expect(chat).toBeHidden();
    } finally {
        await phone.close();
    }
});
