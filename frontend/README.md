# Oops! Dance Studio — frontend

Web app for a dance studio: visitors browse classes and book rehearsal rooms; instructors check in to their sessions with a photo; staff run rooms, bookings, classes and attendance; admins also manage accounts.

React 18 + Vite, Tailwind CSS + NextUI + SCSS, talking directly to **Supabase** (Auth, Postgres with row-level security, RPC functions, Storage and one Edge Function). The backend lives in [`../supabase`](../supabase) and its API is specified in [`../docs/architecture/api-contract.md`](../docs/architecture/api-contract.md).

## What each role can do

| Role | Area | Highlights |
|---|---|---|
| Visitor | `/home`, `/classes`, `/rooms`, `/about` | Home (perks, class teaser, next class), classes (weekly timetable, all classes, last month's class videos from YouTube, instructors), rooms (availability search and booking), About us (Oops! Crew story), sign up / log in, password reset |
| Guest | `/profile` | Overview of the week, one page per class (current routine: sessions held, shoot day), tuition **per course** (pay by VietQR — marked paid automatically by the bank webhook — renew or stop the next course, history), attendance calendar, book a room, cancel pending bookings |
| Instructor | `/profile` | Today's sessions (make-ups with their own times), check in / out with a proof photo (check-in opens 15 minutes before a session and closes at its end; a check-out more than 10 minutes after the end is marked late), one page per class (routine progress, roster with recent attendance, joining/leaving dates) |
| Staff | `/admin` | Dashboard, AI knowledge (articles for the future assistant, drafts and published), **class hub** `/admin/classes` (today / this month / upcoming / past; one page per class: students, sessions & roll calls, substitutes, make-up sessions, tuition by course, routines, setup, end / reopen), bookings (calendar, list, and rooms & prices with the cancellation policy), students, instructor attendance (correct check-in / check-out times with a reason), tuition (by course, renewals, bank-transfer inbox, switches between courses), their own expenses, charts |
| Admin | `/admin` | Everything staff can do, plus users, payroll, tuition payment settings (bank account, renewal rules, SePay webhook), all expenses (recurring, receipts, class-tied) and the finance report (revenue − payroll − expenses, per-class margin, per-person student movement) |

Every screen is available in English and Vietnamese (EN | VI switch in the navbar, the auth pages and the workspace top bar).

Access is enforced twice: route guards in the app, and RLS / role checks in the database. The role always comes from the user's `profiles` row, never from the client.

## Run it locally

Prerequisites: Node 20.12+, and the local Supabase stack from [`../supabase/README.md`](../supabase/README.md) (`supabase start` in the repository root).

```bash
npm install
cp .env.example .env.local     # then paste the values printed by `supabase status`
npm run dev                    # http://localhost:5173
```

The dev server is pinned to port **5173** because the Auth redirect URLs (password reset, email confirmation) in `supabase/config.toml` point there. Password-reset emails sent by the local stack can be read in Mailpit at http://127.0.0.1:54324.

Demo accounts (admin, staff, instructor, guest) and their password are listed in [`../supabase/README.md`](../supabase/README.md#demo-logins-local-seed).

### Environment variables

| Variable | Example | Notes |
|---|---|---|
| `VITE_SUPABASE_URL` | `http://127.0.0.1:54321` | API URL of the Supabase project |
| `VITE_SUPABASE_ANON_KEY` | `eyJ…` / `sb_publishable_…` | Anon (publishable) key. **Never** put the service-role / secret key in the frontend. |
| `VITE_DEMO_MODE` | `true` | Public demo only: one-click demo logins, a "Demo data, resets every 6 hours" banner, and `@demo.oopsdance.test` accounts can't change their password or email. Unset = normal app. |
| `VITE_DEMO_PASSWORD` | | Public demo only: the shared demo password the one-click logins use (public on purpose: demo accounts, fake data). |
| `VITE_AUTH_PROVIDERS` | `google,facebook` | "Continue with Google / Facebook" buttons on the login and sign-up pages, in this order. Only list a provider once it is switched on in Supabase Auth ([Enable Google / Facebook sign-in](../supabase/README.md#enable-google--facebook-sign-in)). Unset = email and password only, no buttons. |
| `VITE_AGENT_API_URL` | `https://…execute-api.ap-southeast-2.amazonaws.com` | The chat assistant's agent API (API Gateway; not a secret). After each message a person writes, the chat sends the conversation to `<url>/chat` with their token ([Set up the chat assistant](../supabase/README.md#set-up-the-chat-assistant)). Unset = no assistant: staff answer, within the studio's hours. |

`.env.local` is git-ignored; only `.env.example` is committed.

### Scripts

| Command | What it does |
|---|---|
| `npm run dev` | Vite dev server on :5173 |
| `npm run build` | Production build into `dist/` |
| `npm run preview` | Serve the production build |
| `npm run lint` | ESLint, zero warnings allowed |
| `npm run test:e2e` | Playwright end-to-end tests against the local stack (below) |

### End-to-end tests

`e2e/` drives the real app in Chromium against the local Supabase stack, one spec per role plus
auth and timetable clashes, and checks RLS with each role's own JWT:

| Spec | Covers |
|---|---|
| `anon.spec.js` | public pages and navbar, classes, rooms, photos, timetable, About page, visitor booking prompt, route guards |
| `about.spec.js` | the About page as a visitor: navbar and footer links, every section (counts read from `src/content/about.js`): the story in paragraphs, every crew member with a portrait, the timeline's eras; no YouTube iframe until a video is played (then one privacy-enhanced player), the videos from the channel's feed (a stand-in feed: the newest one big, the next ones under it, no Shorts; the stand-in videos when the feed can't be read), the social links, EN / VI, reduced motion (numbers shown without counting) |
| `guest.spec.js` | book from /rooms and cancel (the cancel dialog), profile settings, RLS on bookings / profiles / attendance |
| `instructor.spec.js` | check-in / check-out with a proof photo, signed proof URLs, no access to others' sessions |
| `staff.spec.js` | dashboard, rooms (`/admin/rooms` → Bookings → Rooms & prices), bookings (overlap → `SLOT_TAKEN`; a booking ahead offers Cancel, not Mark completed), classes with images, schedules, enrolments, the Attendance page, charts |
| `admin.spec.js` | user management through the `admin-users` Edge Function and `admin_set_role` |
| `auth.spec.js` | sign-up (always guest), taken username, wrong password, password reset through Mailpit, change password |
| `clash.spec.js` | schedule and room-move forms explain clashes with bookings |
| `demo-mode.spec.js` | the `VITE_DEMO_MODE` build on port 5174: banner, one-click logins, locked demo accounts |
| `i18n.spec.js` | the EN / VI switch on the public site and in the workspace |
| `payroll.spec.js` | payroll is admin only; a deduction, finalize and reopen; the payslip's month calendar and legend |
| `tuition-student.spec.js` | a student's tuition: VietQR dialog, sandbox transfer marks it paid, renewal stop / continue |
| `past-classes.spec.js` | My classes → "Classes you've taken" (students only): every started course with its class, teacher, song, month and invoice status; the course receipt (payment code, amount); Pay opens the QR; a class chip narrows the list |
| `class-join.spec.js` | asking to join a class (students): "Ask to join" on a /classes card → the dialog (start choice, note) → the pending pill; asking twice is refused; My classes lists the request and cancels it; a visitor goes through log in and comes back to the open dialog; instructors get no button |
| `class-join-staff.spec.js` | join requests (staff): the sidebar badge, the Join requests page with the note, approve (the student is in the class with an invoice) and decline with a reason the student reads; the class page's "Waiting to join" block adds them to the list |
| `tuition-staff.spec.js` | the lean Tuition page (to do, by class, search by name / code), cash and undo, transfers, notes, payment settings are admin only |
| `finance.spec.js` | the admin finance report matches `finance_monthly` / `finance_by_class`; staff are refused; CSV exports |
| `expenses.spec.js` | expenses with class + receipt, staff see only their own, recurring costs |
| `class-switch.spec.js` | joining another class's upcoming course: finish the paid course, leave after it |
| `routines.spec.js` | routines by sessions, renewal opening, make-up session with roll call |
| `class-hub.spec.js` | the class hub: views, new-class wizard, students, make-up, end / reopen, delete guard |
| `routine-order.spec.js` | the next routine starts after the current one's shoot day (form + server); a routine to-do opens the class's Routines tab |
| `bookings-calendar.spec.js` | the bookings calendar: class sessions behind, a free-slot click prefills a booking, pending style and chip, dialog actions, month / list |
| `attendance.spec.js` | the one Attendance page: today, review queue and badge, roll call and session actions in the modal (call off with a reason, reopen), calendar / list, deep link |
| `activity.spec.js` | the admin's Activity log: day groups, collapsed bursts, filters in the URL, a staff action shows up, staff have no access |
| `dues.spec.js` | reminders to pay: an approved booking waiting for its deposit shows in the guest's bell (QR one tap away), as a menu badge and once a day as a reminder ("Later" = not again today); nothing new says so |
| `promos.spec.js` | routine promos: staff reminder, the instructor uploads a clip from the overview nudge, students watch it in their class and on the renewal question, /classes "Coming next", staff swap it for a YouTube Short (old files deleted) and remove it, other instructors can't |
| `my-bookings-calendar.spec.js` | My bookings → Calendar: a booking on its day (time, room, owed dot), the day dialog with Pay / Receipt / Cancel, the status filter, back to List and the choice kept after a reload; phone: dots and the day's cards under the grid |
| `booking-payments.spec.js` | booking QR / transfer content with its code, sandbox payment, still-to-pay vs deposit, cash and refunds (paid in full → completed, money taken back → approved again), price change with a reason, receipt, the "still unpaid" prompt when marking a booking that happened completed, the new add-booking form, inbox assign to a booking |
| `session-changes.spec.js` | session changes: staff call a session off with a reason and move it to a free day in one step (the calendar shows the day off with its reason and the make-up tagged with the day it replaces); a member student sees "Called off" and the make-up in My Classes and in the bell (counted until seen); call a session off first and schedule its make-up later (also for a day already past); close the studio for a day (preview of classes and bookings with the money back, summary with a make-up per class) |
| `booking-refunds.spec.js` | cancellation policy and refunds: the policy on the booking form, a guest cancels an approved booking ahead (50 % quoted, "the studio will refund …"), the refund to-do and "Refunded by transfer", staff cancel a booking paid in full (completed) as the studio (everything back; another amount needs a reason; change the refund), the "To refund" list, the admin's policy editor on its card beside the room prices (staff read only) |
| `booking-rooms.spec.js` | rooms inside Bookings: `/admin/rooms` → Rooms & prices (no Rooms item in the menu), each room's price and booking facts, the cancellation policy card, change a room's price and put it back, "See this room's calendar"; a booking ahead paid in full is completed by itself (solid, "Paid up", no Mark completed) and still cancellable by the guest and the studio |
| `checkin-window.spec.js` | the instructor check-in window and late check-out: a session in 30 minutes says "Check-in opens at …" (and the server refuses), one that is over says to ask the studio, a check-out more than 10 minutes after the end warns and is marked late; staff correct a forgotten check-out with a reason in the session dialog (late mark from the times, then excused), today's board badge, the activity log entries with before → after |
| `timetable-templates.spec.js` | the website timetable's look: staff pick the Red card above the directory's weekly timetable and /classes shows it, the arrow keys go back to the Poster, the switch on the Activity page; a class's level set in its details form (shown on its card) and cleared (the look ends on Poster, the level is put back) |
| `knowledge.spec.js` | AI knowledge (staff): write an article as it looks (or in Markdown, with a live preview: raw HTML shown as text, images not loaded), save it as a draft, publish, change it while published, unpublish, delete (asked first); text not saved yet is kept in the browser (menu, Back, reload, while saving), shown in the list as an unsaved draft and offered again, gone once saved, discarded or signed out, and another account never gets it; category / status filters and the title search in the URL; last edited by; "Ask the assistant" disabled; visitors, guests and instructors get neither the page nor the rows; nobody can send slug, editor or times; the Activity page's lines; Vietnamese |
| `knowledge-editor.spec.js` | the AI knowledge editor (writing as it looks, stored as Markdown): toolbar and shortcuts, the "/" menu (Vietnamese words, with or without accents), tables (Enter = next cell, rows and columns, the first row stays the header), links (web and email only), characters that mean something in Markdown stored as typed, pasting from Google Docs, Word (its lists), spreadsheets (merged cells) and Markdown (also copied from VS Code; its "# …" becomes the title when there is none), templates to fill in (highlighted blanks, no publishing while one is left), Vietnamese input (IME and Unikey-style), undoing a change isn't an edit; a text with images, HTML or checklists opens as Markdown untouched and says why; the editor not loading falls back to Markdown; a thousand made-up texts read back the same |
| `chat-markdown.spec.js` | the assistant's replies in Markdown (messages put in the local database with psql): formatted in the student's chat and in the staff Inbox (lists, tables, code, quotes, a single line break kept); nothing runs or loads (raw HTML and `javascript:` links are text, images are never fetched); a link to a page of the site opens in place (on a phone it also closes the chat), others in a new tab (in the Inbox, every link); the previews next to the bubble and in the Inbox list are plain text; people's own messages stay as typed |
| `support-assistant.spec.js` | the chat's assistant, on the `assistant` project (port 5175, `VITE_AGENT_API_URL` → a stand-in agent the spec runs on port 5199, so no test reaches the real one; the bot and the chat hours set with psql): each message the person writes goes to the agent with their token, "The assistant is replying…" until the reply (formatted); busy → a line that staff will answer; a hand-over or staff taking the chat stop the calls; the Inbox chips (answered / handed over by AI), the Activity line, the bot not on the People page; at night the assistant answers and a hand-over waits for the morning; a person ends their own chat (paused at night, staff helping) and asks something new, which the assistant answers; without a bot the studio is offline as before |
| `class-photos.spec.js` | framing a class's pictures in its Setup tab: the image dialog previews the real Classes card, the up–down slider moves the picture and Save shows it on /classes; the timetable photo dialog zooms the round photo and the poster follows (the frames are put back) |

```bash
# from the repository root, once per stack reset
supabase db reset && node scripts/demo-images.mjs --local
cd frontend
npx playwright install chromium   # first time only
npm run test:e2e                  # starts Vite on :5173, :5174 (demo) and :5175 (assistant) if they aren't running
```

The specs share one database, so they run serially and clean up after themselves (bookings go on
dates after the seeded ones; created users and classes are deleted). They can be re-run without a
reset. CI runs them on every push.

## Project layout

```
src/
  App.jsx                 routes + guards (lazy-loaded areas)
  lib/                    supabase client, image preparation (HEIC → JPEG, resize, WebP), formatting,
                          place.js (a class's or session's place: room or rented studio), classLevel.js (a
                          class's level — Newbie / Basic / Advanced — and its colour on the website timetable),
                          classImage.js (the part of a class image every crop shows, as staff framed it),
                          unsavedArticles.js (AI knowledge text not saved yet, kept in the browser per account)
  services/               the only code that talks to Supabase: auth, users, rooms, classes,
                          schedules, bookings, attendance, stats, storage, studio, errors, site (the
                          website's choices: which look the public timetable uses, `site_settings`), knowledge
                          (the articles staff write for the future assistant);
                          youtubeFeed.js reads a YouTube channel's newest videos from its public feed
                          (the About page's videos) through `/youtube-feed/…`
  auth/                   AuthProvider (session + profile), RequireRole, PublicOnly, roles
  hooks/useAsync.js       loading / error / reload state for service calls
  content/about.js        everything on the About page (/about): hero, numbers, story, crew, timeline, highlights,
                          videos, socials, headings; text in both languages ({ en, vi }), one block per future
                          database row. Its photos are in assets/images/about/ (crew/ = one portrait per member)
  i18n/                   English / Vietnamese: provider, t()/tn(), date formatting, vi/*.js dictionaries
  ui/                     shared UI: toasts, loading/empty/error states, pickers, avatars, demo banner;
                          ui/guide/ the (?) page guide (one dialog with worked examples), ui/place/ where a
                          class is taught (room or rented studio), ui/timetable/ the poster timetable's round
                          class badge (TimetableDisc: level circle, the photo placed by its frame, the name on
                          an arc), shared by the website and the staff's preview; ui/chat-markdown/ the
                          assistant's Markdown replies in the chat and the Inbox (loaded on demand)
  guides/                 the page guides' content, one file per page (registered in guides/index.js)
  assets/                 compressed images (WebP) and videos (720p MP4); room*.webp are not
                          bundled — ../scripts/demo-images.mjs uploads them to site-assets for the seed
  Components/
    HomePage/             public site: PublicLayout (navbar, footer, page transitions), pages/ (one per
                          route), Components/ (sections; About/ = the About page's sections, its copy is src/content/about.js;
                          Classes/Components/timetable/ = the two looks of the weekly timetable — the
                          printed-poster grid and the red card — picked from site_settings; ClassCard.jsx
                          brings its own classCard.scss, so the staff can preview the real card)
    Login, Register, ResetPassword, Logout
    Table                 table template
    users/admin-staff/    /admin area; components/common/ holds the shared pieces (PlaceField = where a
                          class is taught, LevelField = its level, used by the class forms and the wizard);
                          body/class-hub/page/setup/ the class page's Setup parts, among them the framing
                          dialogs (ClassImageDialog: the class image and its position, previewed on the real
                          Classes card; TimetablePhotoDialog: the round timetable photo, zoom and position,
                          previewed on the poster's badge; both drag-to-move, FramingParts.jsx / framing.js)
    users/instructor-guest/  /profile area
e2e/                      Playwright specs + fixtures (see above)
```

Conventions:
- Components never import the Supabase client; they call `src/services/*`.
- Service errors are `AppError`s with a stable `code` (`SLOT_TAKEN`, `FORBIDDEN`, `PAST_DATE`, …) and a message that is safe to show. RPC error prefixes and Postgres codes are mapped in `src/services/errors.js`.
- Dates that mean "today" come from the `studio_today()` RPC (Asia/Ho_Chi_Minh), not the browser clock. Weekdays are ISO (1 = Monday … 7 = Sunday).
- UI text is written in English and passed through `t()` from `useI18n()` (`src/i18n/i18nContext.js`); the English
  text is the key into the Vietnamese dictionaries in `src/i18n/vi/` (one file per area, glossary in `common.js`).
  Use `{placeholders}` for values (`t('Booking #{id} is now {status}.', { id, status })`), `tn()` for plurals and
  `formatDate()` / `dayName()` / `monthName()` for dates. Data (class, room and people names, songs) is not translated.
  In development, `window.__i18nMissing` lists Vietnamese lookups that have no translation yet. The EN | VI switch
  is stored in `localStorage` (`oops-lang`); first-time visitors get Vietnamese if their browser language is Vietnamese.
- Images are stored as Storage paths. Public buckets use `getPublicUrl`; attendance proofs are private and shown through signed URLs. Room photos come from `rooms.image_paths` (bucket `site-assets`); a room without photos shows the studio photo. A class's image is cropped where staff framed it (`classes.image_pos_x` / `_y`, `lib/classImage.js`); its round photo on the poster timetable is `classes.timetable_photo_path` with its frame (`_x`, `_y`, `_zoom`), else the instructor's avatar.

## Deploy

Any static host works; `vercel.json` already rewrites every route to `index.html`. It also passes
`/youtube-feed/<playlist>` on to YouTube's public video feed, because YouTube sends no CORS headers: the
About page's videos are the crew's newest uploads, read through it (`vite.config.js` does the same in
`npm run dev` and `npm run preview`). On another host, add the same rewrite; without it the page shows
the few stand-in videos listed in `src/content/about.js` (`fallbackVideos`) instead.

1. Set `VITE_SUPABASE_URL` and `VITE_SUPABASE_ANON_KEY` for the hosted project in the host's environment settings (plus `VITE_DEMO_MODE=true` and `VITE_DEMO_PASSWORD` for the public demo).
2. In Supabase → Authentication → URL configuration, set the site URL to the deployed origin and add `<origin>/reset-password` (and `<origin>/login` if Google / Facebook sign-in is on) to the redirect URLs.
3. `npm run build` and publish `dist/`.

Bundle (gzip): the homepage loads about 400 KB of JS (React, NextUI, supabase-js and the app). The admin and profile areas, the charts, the HEIC converter and the AI knowledge editor (Tiptap + remark, about 170 KB) are separate chunks loaded on demand. The chat loads its Markdown renderer (about 50 KB) only when a conversation has a reply from the assistant. Bundled media is about 11 MB, mostly the three background videos; they can move to the public `site-assets` bucket if the build should be smaller.

## Known follow-ups

- Upgrade NextUI 2.4 → HeroUI; then drop the Avatar workaround in `src/ui/PlainImg.jsx`.
- Upload / reorder room photos from Bookings → Rooms & prices (staff upload to `site-assets/rooms/{room_id}/` and update `rooms.image_paths`; no backend change needed).
- UI redesign (dashboards still have decorative search boxes and message/notification icons; footer links are placeholders).
