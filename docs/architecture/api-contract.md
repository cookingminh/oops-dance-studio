# Oops Dance Studio — API contract (v1.43)

The single source of truth for the API between the backend (`supabase/`) and the frontend (`frontend/`): schema, roles, row-level security, RPC functions, the Edge Function, Storage, scheduled jobs, auth and environment.
- Any change to the backend's behaviour is written back into this file and logged in the Changelog at the bottom.
- How each call of the legacy frontend maps onto this API is in [frontend-mapping.md](frontend-mapping.md).

---

## 0. Ground rules

- The legacy Django backend (`oops-dance_be`) was a read-only reference for the business rules. It is not part of this repository.
- The old GitHub repos (`cookingminh/oops-dance_be`, `cookingminh/oops-dance_fe`) have a leaked secret in their history and are abandoned. **Never push to them.** This monorepo starts with a fresh history.
- No secrets in git. `.env*` is gitignored and only `.env.example` gets committed. The service-role / secret key is **never** used in the frontend.
- Studio timezone is `Asia/Ho_Chi_Minh`. "Today" is always computed with `public.studio_today()`, never the client clock.
- Money is VND, stored as `numeric(12,0)`.
- **Weekday convention is ISO: 1 = Monday … 7 = Sunday** (`extract(isodow from d)`). Legacy Django used `'0'` = Monday, and its room-availability code had a bug that mixed `%w` (Sunday = 0) with Monday = 0. Do not reproduce it.
- This is a new app with a fresh database: **no data is imported** from the legacy MySQL database.
- Times are Postgres `time`. PostgREST returns them as `"HH:MM:SS"`; RPC arguments accept `"HH:MM"` or `"HH:MM:SS"`.
- Cloudinary is gone for good and no backup of it exists. No Cloudinary code, URL or env var anywhere. The only legacy images used are the instructor/class photos in `scripts/demo-assets/` (WebP, committed) and the room photos in `frontend/src/assets/images/`; `scripts/demo-images.mjs` uploads them for the demo (§11). Every image path may still be `null` / empty; the UI renders a fallback.

## 1. Folder layout

```
oops-dance-studio/
  supabase/                  backend (`supabase` CLI runs from the repo root)
    migrations/  functions/admin-users/  tests/  seed.sql  config.toml  README.md
  scripts/                   seed-demo.mjs (hosted demo), demo-images.mjs (photos → Storage), demo-assets/, package.json
  frontend/                  React app (+ e2e/ Playwright suite)
  docs/architecture/         api-contract.md (this), frontend-mapping.md
  docs/images/               README screenshots
  .github/workflows/         CI, secret scan, demo reset, manual deploy
```

## 2. Roles

`enum app_role: admin | staff | instructor | guest | bot` (guest = student/customer; bot = the chat assistant's own account, below)

- Each auth user has exactly one `public.profiles` row. A trigger on `auth.users` insert creates it.
  - The role is **always `guest`** at sign-up, whatever the client sends.
  - Only `username, full_name, contact_number, date_of_birth` are read from `raw_user_meta_data`. Empty strings become `null`; a malformed `date_of_birth` is ignored (stored as `null`) instead of failing sign-up.
  - A taken `username` makes sign-up fail with GoTrue's generic `Database error saving new user`. Check first with `is_username_available` (§5).
- `auth.users.email` changes are mirrored into `profiles.email` by a trigger.
- Only admins change roles, through `admin_set_role`. A trigger on `profiles` blocks changes to `role` and `email` (and `id`) unless `is_admin()` is true or the call comes from a **service context** (service-role key, migrations/seed, pg_cron, GoTrue itself). Violations raise `FORBIDDEN: …`.
- `bot` (migration `20261117003400_app_role_bot.sql`): the one account the support chat's assistant signs in as (§3 Support chat, assistant). It is set up by hand in the SQL editor with `private.ai_set_bot(<user id>)` (an account of its own, made as a guest); only a service context gives or takes away the role (`FORBIDDEN` for admins too), and the admin-users function never creates one. It has fewer rights than a guest: no RPC lets it in except `support_ai_reply`, and it has no page in the app (signing in leads to the home page).
- Invariants enforced by the same trigger on every write path (`INVALID_STATE: …`):
  - the last admin cannot be demoted;
  - an instructor who still teaches classes cannot change role (reassign the classes first).
- Helpers are `security definer`, `stable`, with `set search_path = ''`:
  - `public.current_app_role()`
  - `public.is_admin()`
  - `public.is_staff()`, which is true for admin **or** staff
  - Executable by `authenticated` (they back the RLS policies); `anon` gets permission denied.
- Admin vs staff:
  - Staff runs day-to-day operations: rooms, classes, bookings, attendance.
  - Admin can do everything staff can, plus user management, role changes, and hard deletes of users.
- Internal trigger functions and helpers live in schema `private`, which the Data API does not expose.

## 3. Tables (`public`)

All `id bigint` columns are `generated by default as identity`.

**profiles**
- `id uuid pk references auth.users on delete cascade`
- `email text not null` (synced from auth.users by trigger; read-only for everyone but admin/service)
- `username text unique`
- `full_name text not null default ''`
- `role app_role not null default 'guest'`
- `date_of_birth date`
- `contact_number text`
- `avatar_path text` (path in bucket `avatars`)
- `created_at`, `updated_at`

**rooms**
- `id bigint identity pk`
- `name text unique not null`
- `size text`
- `price numeric(12,0) not null check (price >= 0)` — VND **per hour** (used by `create_booking`)
- `image_paths text[] not null default '{}'` — room photos in bucket `site-assets` at `rooms/{room_id}/{file}`, in display order (first = cover); no `null` elements. Readable by anon like the rest of `rooms`; staff edit it.
- `created_at`, `updated_at`

**classes**
- `id bigint identity pk`
- `name text unique not null` (legacy name: `class_name`)
- `instructor_id uuid not null references profiles`. A trigger enforces that this profile has role instructor (`INVALID_INPUT: …` otherwise).
- `room_id bigint references rooms on delete set null`. Moving a class to a room re-checks all its schedules there (same rules as `class_schedules`, `SLOT_TAKEN: …`).
- `price numeric(12,0) not null check (price >= 0)`
- `lesson text` (legacy name: `class_lesson`): the title of the class's **latest** `class_lessons` row, kept in sync by a trigger. Clients do not write it.
- `image_path text` (bucket `class-images`)
- `max_students integer` (migration `20261117003200_class_capacity.sql`): the most students at once, 1–500, null = no limit. A place counts from the day it is given until the student leaves (`class_students` with `leaves_after` null or ≥ today), so someone joining from the next course already holds one. Any new place in a full class is refused (trigger `guard_class_full` on `class_students` insert, or a student who had left coming back): `INVALID_STATE: this class is full (20 of 20 places); raise its maximum to add more` — the class hub, an approved join request and a class switch alike. It can't go below the places held (`guard_class_max`): `INVALID_INPUT: 12 students hold a place in this class; the maximum can't be lower`. Written like the rest of a class (staff, the class's Setup).
- `level text` (migration `20261117001500_timetable_templates.sql`): `newbie | basic | advanced` (`check`), null = not set. The website's poster timetable colours each class by it (Newbie red, Basic brown, Advanced yellow, as on the studio's printed schedule) and keys the colours under the grid; a class without one is grey. Written like the rest of a class (staff, the class forms).
- How its pictures are framed on the website (migration `20261117001600_timetable_photos.sql`), set by staff with a live preview (the class page's Setup tab) and written like the rest of a class:
  - `image_pos_x`, `image_pos_y smallint not null default 50` (`check` 0–100): which part of `image_path` the website's class card shows — CSS `object-position` in % (the card is a 16 : 10 crop of a tall poster; a larger y shows more of its lower part). The app's other crops of the image follow it.
  - `timetable_photo_path text` (≤ 300; bucket `class-images`, `{class_id}/{uuid}.{ext}` like the image): the class's own round photo on the poster timetable, often a cut-out of the instructor (one instructor can look different per class); null = the instructor's avatar. Replacing or removing it deletes the old file; removing also resets the frame. Deleting the class deletes both files.
  - `timetable_photo_x`, `timetable_photo_y smallint not null default 50` (0–100), `timetable_photo_zoom smallint not null default 100` (50–300): its frame — the photo's point (x %, y %) sits in the middle of the circle and the photo is zoom % of the circle wide (its height follows its aspect). The avatar fallback ignores it (the app frames avatars on the head and shoulders).
- `created_at`, `updated_at`

**class_schedules** is one-to-many and replaces the legacy shared many-to-many `ClassSchedule`.
- `id bigint identity pk`
- `class_id bigint not null references classes on delete cascade`
- `day_of_week smallint not null check (day_of_week between 1 and 7)`
- `start_time time not null`, `end_time time not null`, `check (end_time > start_time)`
- `unique (class_id, day_of_week, start_time)`
- **Trigger** `check_class_schedule_slot` (insert/update), `SLOT_TAKEN: …` when the schedule, in its class's room on that weekday, overlaps
  - another schedule of any class (including the same class), or
  - a `pending`/`approved` booking dated today or later.
  - Back-to-back is fine (18:00–19:30 then 19:30–21:00). A class without a room blocks nothing.

**Rented studios (venues)** (migration `20261117001300_venues.sql`): while the studio's own rooms are closed, classes are taught in studios rented by the hour. The rooms and everything about them (bookings, clashes, prices) stay for when the studio reopens.
- `venues`: `name` (unique, 1–100), `address?` (≤ 200), `map_url?` (https, ≤ 500), `rent_per_hour` (≥ 0, what the studio pays), `note?` (≤ 300), `active`, timestamps. `public_name` (1–80, not null: what the website and students see instead of the studio's own name — another studio's brand; filled from the address's first part, else the name, when empty). Visitors (anon) may read `id, public_name, address, map_url, active`; signed-in users also `name, created_at, updated_at`; `rent_per_hour` and `note` are column-revoked (staff read them with `venues_list()`), so never `select=*` on it. Writes only through the RPCs (§5).
- `venue_rooms`: `venue_id` (→ venues, cascade), `name` (1–60, unique per venue, any case), `rent_per_hour` (≥ 0), `active`, `position`. Every venue has at least one (one without got "Phòng 1" at its old rent); the rent lives on the rooms — `venues.rent_per_hour` only mirrors the first active room's for older readers. Signed-in users read `id, venue_id, name, active, position`; the rent through `venue_rooms_list()` (staff). `classes.venue_room_id` and `instructor_attendance.venue_room_id` (→ venue_rooms, `set null`) put a class / a session in a room of its venue: a trigger keeps it inside the row's venue and always set (a room sets `venue_id`; a venue without a room picked, or a move to another venue, takes that venue's first room); a new session copies its class's room and sessions not started yet follow the class. A session's rent is its room's rent per hour; the expense's `vendor` is "Studio · Room".
- Where a class is taught: `classes.room_id` (one of the rooms) **or** `classes.venue_id` (→ venues, `set null`), never both (`classes_one_place`). Sessions carry their own place the same way (`instructor_attendance.room_id` / `venue_id`, `instructor_attendance_one_place`): a new session without one takes its class's venue (trigger `session_place`; the room is copied by whoever inserts it); changing a class's place moves its sessions not started yet (`class_place_changed`). Room clash rules only concern rooms.
- The rent is a cost: once a session at a venue has ended and wasn't called off, it becomes an expense (`category 'venue_rent'`, `rent_per_hour × the session's length` rounded to 1,000 ₫, `class_id`, `session_id` → instructor_attendance (unique, `set null`), `vendor` = the venue's name, `description` 'Studio rent: {class}, HH:MM–HH:MM', `created_by` null, not logged). Calling the session off afterwards deletes it. The daily job (§8) and `venue_rent_run()` charge the last 60 days.

**Class lifecycle** (migration `20261114000100_class_lifecycle.sql`): `classes.starts_on date` (default today; an upcoming class takes students now and bills from its first month, no sessions before it), `ended_on date` (null = running; the last day), `end_reason`, `final_schedule jsonb` (the weekly sessions, kept once ended). After the last day the daily job (§8) stores the schedule in `final_schedule`, deletes the schedule rows (the room is free, no more sessions or timetable entries) and removes the students; history stays. Ended classes are left out of `list_public_classes()`. A class with completed sessions, marked roll calls or money paid cannot be deleted (`IN_USE: … end it instead`).

**class_lessons** holds the *routines*: the piece (song) a class learns over a number of sessions (migration `20261115000100_routines.sql`; originally one per month).
- `id bigint identity pk`
- `class_id bigint not null references classes on delete cascade`
- `month date not null`, the first day of the month (`check (month = date_trunc('month', month))`)
- `title text not null`, 1–120 characters after trimming (e.g. `Super Shy — NewJeans`)
- `starts_on date not null` (when the routine starts) and `session_count smallint` (1–60, default 8); `month` is kept and always set to the first day of `starts_on`'s month; `unique (class_id, starts_on)` replaces one-per-month. `classes.lesson` mirrors the *current* routine (latest started, else the next), refreshed daily.
- **One routine at a time** (trigger `routine_order`, migration `20261117000100_routine_order_and_waive.sql`): when a signed-in person inserts a routine or changes its `starts_on` / `session_count`, it must start after the projected last session of the routine before it, and end before the next one starts; otherwise `INVALID_STATE: routine order: …`. Seeds and jobs aren't checked. A session cancelled later can still push a routine past the next start; the Routines tab flags that overlap.
- `video_url text` (nullable): the class's end-of-month video of that piece. Only YouTube video links are accepted (`check class_lessons_video_url_youtube`: `https://` + `youtube.com/watch?v=`, `/shorts/`, `/embed/`, `/live/` or `youtu.be/`, then an 11-character id). Same RLS as the row (public read, staff write). The public /classes page shows the videos of the latest finished month that has any (normally last month); videos added to the running month wait until it ends.
- **Promo** (migration `20261117000700_routine_promos.sql`): before a routine starts, its class's instructor films a short clip of it so students know what they'd learn if they continue and visitors see what's coming. Either an uploaded clip — `promo_path text` (bucket `class-promos`, `{class_id}/{lesson_id}/{name}.{mp4|mov|webm}`, checked against the row's own class and id) with `promo_poster_path text?` (`….{jpg|webp}`, needs `promo_path`) and `promo_seconds smallint?` (1–180) — or `promo_url text` (a YouTube link, Shorts included; same rule as `video_url`), never both (`class_lessons_promo_one`). `promo_caption text?` (1–200, the line for students), `promo_by uuid?` (→ profiles, `set null`), `promo_at timestamptz?`; all null when there is no promo. Public read like the row; written through `lesson_set_promo` (§5), which lets the class's instructor in. Shown to the class's students (class page, renewal), on /classes ("Coming next": per class the next routine's promo, else the one started in the last 7 days) and in the staff to-do list (a routine starting within 14 days without one).
- `unique (class_id, month)`: save a month again with `upsert … on conflict (class_id, month)`
- `created_at`, `updated_at`
- **Trigger** `sync_class_lesson` (insert/update/delete) sets `classes.lesson` to the title of the latest month, or `null` when none is left.
- A class with no row for the current month keeps showing its latest lesson; the admin UI flags it as "needs this month's lesson" and lists it in the staff to-do list.

**Payroll** (admin only; migration `20261110000100_payroll.sql`)
- `payroll_settings`: one row (`id = 1`), `default_session_rate numeric(12,0)` (300,000 VND).
- `class_pay_rates (class_id pk → classes on delete cascade, session_rate)`: a class's own rate. Kept out of
  `classes` because classes are publicly readable.
- `staff_salaries (profile_id pk → profiles on delete cascade, monthly_salary)`: fixed monthly pay (office staff, or
  an admin who is paid).
- `payroll_adjustments (id, profile_id, month, amount, reason, attendance_id?, created_by, created_at)`: `month` is the
  first day of the month, `amount <> 0` (> 0 bonus, < 0 deduction), `reason` 1–200 characters; `attendance_id`
  optionally points at the session it is about (e.g. a late check-in).
- `payslips (profile_id, month) pk`: the frozen numbers of a finalized month — `sessions`, `session_pay`,
  `base_salary`, `bonuses`, `deductions` (≤ 0), `total`, `status` `finalized | paid`, `finalized_at/by`, `paid_at`.
  No row = the month is a live draft.
- **Pay rules**: an instructor earns one session for every `instructor_attendance` row of the month with status
  `completed` (checked in and out with proofs, or marked completed by staff), at the class rate or the default rate;
  `cancelled` and still-open sessions earn nothing. Total = session pay + monthly salary + bonuses + deductions.
- **Trigger** `guard_finalized_adjustments`: a month with a payslip can't get, change or lose adjustments
  (`INVALID_STATE: …`) until it is reopened.

**class_students**
- `class_id bigint references classes on delete cascade`
- `student_id uuid references profiles on delete cascade`
- `joined_at date not null default studio_today()`
- `primary key (class_id, student_id)`

**bookings**
- `id bigint identity pk`
- `room_id bigint not null references rooms` (no cascade: a room with bookings cannot be deleted → `23503`)
- `guest_id uuid references profiles` (no cascade: a user with bookings cannot be deleted); null for a walk-in
- `walk_in_name text` (1–80 characters), `walk_in_phone text` (6–20 of `0-9 + . ( ) -`): a walk-in with no account that staff booked for. `bookings_who`: a booking has exactly one of `guest_id` and `walk_in_name`; a phone needs a name. Staff reach a walk-in by phone; nobody is notified, and a refund is given back in person.
- `series_id bigint references booking_series on delete set null`: the regular rental this booking is one session of (`20261117003100_booking_series.sql`).
- `booking_series`: a regular rental — `guest_id` or `walk_in_name` / `walk_in_phone` (as bookings), `room_id`, `weekdays smallint[]` (ISO), `start_time`, `end_time`, `day_times jsonb` (null, or each weekday's own times `{ "<ISO weekday>": { start, end } }`, `20261117003110_series_weekday_times.sql`), `starts_on`, `ends_on` (up to a year), `discount_kind` ('percent' 1–99 | 'amount' VND off each session) with `discount_value` and `discount_note`, `details`, `created_by`. `booking_series_bills (series_id, month, payment_code)`: one code per month of a series, in the code space of invoices and bookings. RLS: staff read all; a guest reads their own. `bank_transfers.series_id`, `series_month`: a transfer that paid a month of a series.
- `date date not null`
- `start_time time not null`, `end_time time not null` (legacy names: `checkin_time` / `checkout_time`)
  - Must satisfy `end > start` (`bookings_time_order`), fall within 08:00–22:00 (`bookings_opening_hours`) and sit on the **30-minute grid**: `HH:00` or `HH:30` (`bookings_half_hour_grid`).
- `status booking_status not null default 'pending'`, where `booking_status` = `pending | approved | rejected | cancelled | completed` (replaces the legacy `BookingStatus` table)
- **Paid in full = completed** (migration `20261117001000_booking_auto_complete.sql`, trigger `booking_auto_complete`): an `approved` booking becomes `completed` by itself once `bank_transfer + cash ≥ full_payment`; money taken back before its day makes it `approved` again; staff can still mark a past booking completed by hand. A `completed` booking ahead holds its room like an approved one (free slots, booking rules, make-up and timetable clashes, reopening a session); the overlap constraint still covers pending / approved only, `check_booking_rules` checks completed ones ahead. It can still be cancelled (`cancel_booking`) before it starts.
- `deposit`, `full_payment`, `real_income`, `bank_transfer`, `cash`: all `numeric(12,0)` nullable, `check (>= 0)`
- `deposit_status deposit_status not null default 'waiting'`, where `deposit_status` = `waiting | completed | cancelled`
- **Cancellation and refund** (migration `20261117000800_booking_refunds.sql`): `cancelled_at`, `cancelled_by`, `cancel_kind` (`guest` | `studio`), `refund_due` (money still to give back, ≥ 0), `refund_paid` (given back), `refund_to` (where the guest wants it, ≤ 200), `refund_note` (≤ 300), `refunded_at`. On a cancellation `real_income` becomes what the studio keeps (paid − refund), so revenue (`v_revenue_monthly`, `dashboard_stats`, `finance_monthly`) now counts `cancelled` bookings too. Trigger `booking_status_money`: a plain status change to `rejected` / `cancelled` (the staff form) makes everything received due back (`cancel_kind` studio); changing it back clears the cancellation and the refund.
- `booking_settings` (one row, id 1; everyone reads, admins change through `booking_set_refund_policy`): `refund_full_hours` (null = no full-refund step; else more than the partial hours), `refund_partial_hours` (default 24), `refund_partial_percent` (default 50). Cancelling at least `refund_full_hours` before the start → everything back; at least `refund_partial_hours` → that percent; later → nothing. Not approved yet (`pending`) or cancelled / rejected by the studio → everything back.
- `payment_code text not null unique` (migration `20261117000500_booking_payments.sql`): 'OOPS' + 6 characters, one namespace with `tuition_invoices.payment_code`; set by the server on insert and never changed (trigger `booking_payment_code`). It goes into the booking's VietQR transfer content ("OOPS7K3M9Q dat phong 12/11"). A transfer carrying it is matched to the booking: the amount is added to `bank_transfer`, `real_income` follows while it equals `bank_transfer + cash`, and `deposit_status` becomes `completed` once the deposit is covered (back to `waiting` when a taken-back transfer uncovers it). Due now = the rest of the deposit while it is `waiting`, then `full_payment − bank_transfer − cash`.
- `list_price numeric(12,0)`: the room's price × hours, recomputed when the room or the times change (trigger `booking_price`, which also fills `full_payment` and `deposit` = half on insert when not given). `full_payment` is the agreed price: it follows `list_price` until staff change it with `booking_set_price` (then `price_note` says why), and an open half deposit follows it.
- **booking_payment_entries**: money staff took by hand — `booking_id` (cascade), `method` (`cash` | `transfer`), `amount` (≠ 0; negative = refunded), `note`, `created_by`, `created_at`. Staff read; written only by `booking_record_payment` / `booking_delete_payment`. Amounts entered before this history get one line noted 'Recorded before payment history'. Together with the matched bank transfers it is the booking's payment history; money fields are no longer edited by hand in the UI.
- `details text`
- `created_at`, `updated_at`
- **Exclusion constraint** `bookings_no_overlap` (btree_gist): the same room cannot have two bookings with overlapping `[start, end)` ranges on the same date while status is `pending` or `approved`. Back-to-back bookings (10:00–12:00 then 12:00–13:00) are fine. Violations by direct writes surface as Postgres `23P01`.
- **Trigger** `check_booking_rules`, for `create_booking` **and** for staff writing the table directly:
  - `INVALID_INPUT: …` when the times break the rules above (so callers get the contract code rather than `23514`);
  - `SLOT_TAKEN: …` when a `pending`/`approved` booking overlaps a class scheduled in that room on `isodow(date)` (only while the class runs, `starts_on`…`ended_on`, and not on a day its session was cancelled — `private.class_holds_room`, migration `20261117000300_booking_free_slots.sql`) or a make-up session.
  - Reopening a cancelled session (status `cancelled` → anything else) whose slot was booked meanwhile is refused with `SLOT_TAKEN` (trigger `guard_session_reopen`).

**instructor_attendance** (legacy name: `Attendance`)
- `id bigint identity pk`
- `class_id bigint not null references classes on delete cascade`
- `instructor_id uuid not null references profiles`
- `room_id bigint references rooms on delete set null`
- `date date not null`
- `checkin_at timestamptz`, `checkout_at timestamptz`: set by the server inside the RPC, never by the client
- `status instructor_attendance_status not null default 'pending'`, values `pending | waiting | in_progress | completed | cancelled`
- `checkin_proof_path text`, `checkout_proof_path text` (bucket `attendance-proofs`)
- `checkout_late boolean not null default false`: checked out more than 10 minutes after the session's end (or set by staff), migration `20261117001100_checkin_window.sql`
- `own_place boolean not null default false`: the session's place was set for that day alone (`class_place_sessions`); it stays when the class moves. `needs_place boolean not null default false`: no place yet (room and studio null) — staff must place it; on the staff to-do list until then. Migration `20261117003000_class_session_places.sql`.
- `cancel_reason text?` (≤ 200; why a cancelled session was called off — the class sees it; cleared when it is reopened) and `makes_up date?` (a make-up: the day it replaces), migration `20261117000900_session_changes.sql`. A cancelled weekly session gets no roll call; reopening today's brings it back.
- `details text`
- `unique (class_id, date)`

**student_attendance**
- `id bigint identity pk`
- `class_id bigint not null references classes on delete cascade`
- `student_id uuid not null references profiles on delete cascade`
- `date date not null`
- `status student_attendance_status not null default 'pending'`, values `pending | absent | attend`
- `details text`
- `unique (class_id, student_id, date)`
- A trigger lets non-staff (instructors) change only `status` and `details` (`FORBIDDEN: …` otherwise).

**Dropped** (no frontend usage):
- `BookingGuest`
- `FixedRental`
- `BookingStatus` table (replaced by an enum)
- `Revenue`: its room1/room2 columns were hardcoded. It is replaced by the view below.

**Views** use `security_invoker = true` so RLS still applies:
- `v_revenue_monthly`
  - Columns: `month date, room_id, room_name, bookings_count int, full_payment_sum, real_income_sum, cash_sum, bank_transfer_sum` (sums are `0`, never `null`)
  - Counts only bookings with status `approved` or `completed`, grouped by `date`'s calendar month.
  - Staff-only: rows are filtered by `is_staff()`, so a guest gets an empty result and anon gets permission denied.

**Tuition** (học phí; migrations `20261112000100_tuition.sql`, then **per course** since `20261116000100_course_tuition.sql` and `20261116000400_switch_after_course.sql`)
- **Per course (khoá):** a course is a routine (`class_lessons`, fee `price`, null = the class price). Invoices belong to a course: `lesson_id`, `lesson_title`, `sessions` (sessions covered), `month` = the month the course starts (reports count tuition there). One invoice per student and course (partial unique index `tuition_invoices_one_per_course`). Someone **new** joining after a course started pays the **whole course** by default; only with `tuition_settings.prorate_late_join` on (admin: Tuition → Payment settings; default **false** since `20261117002600_full_fee_joins.sql`, an interim rule until the studio sets its own for new students) they pay for the sessions left, rounded to 1,000 ₫, with the note `Joined after N of M sessions.`. Members carrying on pay the whole course.
- **Renewal:** when the running course has `renewal_open_sessions` (default 2) or fewer sessions left and the next course is planned — or when nothing is running — every member is billed for the next course (`tuition_open_course` opens it at once). Pay or answer by the course's `due_session`-th session (default 2nd; at least 3 days after billing). Unpaid + unanswered + past due → `void` / `not_renewed`; a student whose invoice for the course their class is running is cancelled leaves the class. Students leaving mid-course get no refund.
- **Members over time:** `class_students.joined_at` may be in the future (joining from an upcoming course: that course is billed on enrolment; nothing earlier is) and `leaves_after` (they stay until that date, then the daily job removes them; courses starting after it aren't billed to them).
- **Class switch = between courses** (`tuition_switch_class`): the student joins the new class's first course starting today or later (billed in full; `joined_at` = its start) and finishes the running course in the old class (`leaves_after` = its last session). Invoices for the old class's later courses become `void` / `switched` and their money moves to the new course; the new course's invoice has `switched_from`. Reports count switches by `switched_from`.
- The monthly fields `invoice_day` / `due_day` and the description below of monthly billing are superseded by the rules above.

**Tuition (original monthly design, superseded where the per-course rules above differ)**
- Enums: `tuition_status` (`unpaid`, `paid`, `waived`, `void`), `tuition_renewal` (`continue`, `stop`), `payment_method` (`transfer`, `cash`).
- `tuition_settings`: one row (`id = 1`): `bank_code` (VietQR bank id: BIN such as `970436`, or a short name such as `VCB`), `bank_name`, `account_no`, `account_name` (all nullable until an admin fills them in), `invoice_day` (15–28, default 25: next month's invoices open), `due_day` (1–28, default 10: pay or answer by then).
- `tuition_invoices`: one per student × class × month (`unique (student_id, class_id, month)`).
  - `student_id` / `class_id` (`on delete set null`), plus `student_name` / `class_name` snapshots so deleting either keeps paid history (invoices that never had money on them are deleted with the class or person).
  - `month` (first day), `amount` (the class price when billed), `paid_amount` (partial payments add up), `status`, `renewal` (the student's answer for that month; null = no answer), `method`, `payment_code` (`OOPS` + 6 of `2-9A-HJ-NP-Z`, unique: goes in the transfer content), `due_date` (the month's `due_day`, at least 7 days after it was created), `paid_at`, `void_reason` (`stopped` | `not_renewed` | `removed` | `switched`, set exactly when `status = 'void'`), `switched_from` (on the new class's invoice after a class switch: the old one), `note`, `updated_by`.
  - **Lifecycle:** adding a student to a class bills the current month (`renewal = 'continue'`), and next month too from `invoice_day`. The daily job (§8) bills enrolments without an invoice, opens next month from `invoice_day`, voids (`not_renewed`) invoices that are unpaid, unanswered and past due, and removes from the class everyone whose current-month invoice is void. Removing a student voids their unpaid invoices from this month on (`removed`). Paying a `stopped` / `not_renewed` invoice of the current or next month reinstates it and puts the student back in the class.
- `bank_transfers.booking_id` (→ bookings, `set null`): the room booking a transfer paid, instead of an invoice; the matched transfers of a booking are its payment history.
- `bank_transfers`: money received on the studio account: `provider` (`sepay`, `demo`, …) + `provider_ref` (unique: a webhook delivered twice is stored once), `amount`, `content`, `received_at`, `status` (`matched` | `unmatched` | `ignored`), `invoice_id`, `note`, `raw`. A transfer is matched when its content contains an invoice code (case and separators ignored) whose invoice is unpaid; otherwise it waits as `unmatched` with a note.

- `tuition_extra_moves` (migration `20261117001200_tuition_extra.sql`): extra tuition money, i.e. a `paid` invoice holding more than its price (`paid_amount > amount`: a transfer bigger than the course, one put on the wrong course, a class switch). One row per move: `invoice_id` (→ tuition_invoices, cascade) the invoice it left, `kind` `moved` (onto `to_invoice`, → tuition_invoices, set null) or `refunded` (given back to the student: `method` cash / transfer, optional `note` ≤ 300), `amount` > 0, `created_by`, `created_at`. The invoice's `paid_amount` drops by each move, so the finance report counts only what the studio keeps. Rows are written by the RPCs only; staff can read them.
- `tuition_invoices.note_before_waive`: the note an invoice had before it was waived (the waive reason replaces `note`); `tuition_reopen` puts it back, so a reopened invoice no longer shows the waive reason.

**Expenses** (migration `20261113000100_switch_and_expenses.sql`): every cost that isn't payroll.
- Categories (`private.is_expense_category`): `rent`, `utilities`, `video` (camera crew, editing), `costumes`, `shoot_location`, `equipment`, `marketing`, `events`, `maintenance`, `supplies`, `venue_rent` (a rented studio's rent, added per session — see Rented studios), `other`.
- `expenses`: `spent_on date`, `month` (generated: first day of `spent_on`'s month), `category`, `amount > 0`, `description` (1–200), `vendor?`, `class_id?` (→ classes, `set null`: a cost that belongs to one class, e.g. its shoot's camera crew or costumes), `method?` (`payment_method`), `receipt_path?` (bucket `receipts`, §7), `recurring_id?`, `session_id?` (→ instructor_attendance, `set null`, unique: a rented studio's rent for that session), `created_by` (default `auth.uid()`; null = added by the system), timestamps. `unique (recurring_id, month)`.
- `recurring_expenses`: `category, amount, description, vendor?, class_id?, method?, day_of_month` (1–28), `starts_on` / `ends_on?` (first days of months), `active`, `created_by`. The daily job (§8) adds each active one on its day of every month in range.

**site_settings** (migration `20261117001500_timetable_templates.sql`): the website's choices, one row (`id = 1`, `check`).
- `timetable_template text not null default 'poster'`: the look of the public Classes page's weekly timetable — `poster` (the printed schedule's grid: days across, a round instructor photo per class on its level's colour) or `brush` (the first design: a red card, one column per day, brush-stroke badges).
- `updated_at`, `updated_by uuid` (→ profiles, `set null`).
- Chat hours (migration `20261117001900_support_chat.sql`, studio time): `support_opens time` (default 08:00), `support_last_start` (21:45), `support_closes` (22:00), `check (opens ≤ last_start ≤ closes)`; `support_reply_minutes smallint` (default 5, 1–120; migration `20261117002000_support_chat_joined.sql`): the answer time the bubble counts down to while nobody has taken a conversation. No setter yet: changed in SQL.
- Everyone reads it (anon included, for the public page); nobody writes it directly: admins and staff change it with `site_set_timetable_template` (§5), from the Timetable view of the admin Classes page.

**Support chat** (migration `20261117001900_support_chat.sql`): signed-in students, room guests and instructors ask the studio from the chat bubble; staff and admins answer from the Inbox. One conversation is one request.
- Hours, from `site_settings`: `opens ≤ t < last_start` → phase `open` (new conversations and messages); `last_start ≤ t < closes` → `last_call` (only conversations already open go on); otherwise `closed` (nobody writes, staff included: `SUPPORT_CLOSED`). At closing time each conversation active since opening time gets a `paused` note and stays open (§8). While the assistant answers a conversation, its person may start and write in it at any hour (below).
- `support_threads`: `id`, `customer_id` (→ profiles, cascade), `category` (students and guests: `booking | classes | tuition | absence | account | other`; instructors: `checkin | payroll | cover | teaching | account | other`), `status` `open | closing | closed`, `assigned_to` (→ profiles, set null), `assigned_name` (the helper's first name, what the person sees), `opened_from` (the page, ≤ 200), `created_at`, `last_message_at`, `waiting_since` (the person has been waiting for the studio since; null = the studio spoke last), `close_asked_at`, `close_asked_by`, `closed_at`, `closed_by` (`customer` | `system`), `customer_read_at`, `staff_read_at`. One conversation not `closed` per person (unique partial index `support_threads_one_open`).
- Closing: staff ask (`closing`, a `close_asked` note); the person answers yes → `closed` for good (a new question is a new conversation) or no → `open` again and waiting (`kept_open`). Writing a message while asked counts as no. No answer within 24 hours → `closed` by the system (`auto_closed`).
- `support_messages`: `id`, `thread_id` (cascade), `sender_kind` `customer | staff | system | ai` (`ai`: the assistant's replies, written only by the bot through `support_ai_reply`, `sender_name` 'Trợ lý Oops'; its `body` is Markdown, GitHub flavour: the chat and the Inbox show it formatted, raw HTML as text, images as their alt text only, links other than http(s), mailto and tel as text; everyone else's `body` is shown as typed), `sender_id`, `sender_name` (as it was: the person's full name; **staff and admins by first name only**, the last word of the full name — "Lê Hoàng Nam" → "Nam", `private.first_name`), `body` (1–2000) and/or `image_path` (bucket `support-images`, §7), `event` for system messages instead of text (`joined | close_asked | kept_open | closed | auto_closed | paused | handed_over | handed_over_later`), `created_at`. Never edited or deleted.
- Who is helping (migration `20261117002000_support_chat_joined.sql`): taking a conversation — `support_claim` (yourself or a hand-over), answering it first, or asking to close one nobody had — sets `assigned_to` / `assigned_name` and adds a `joined` note by that staff member ("Nam has joined the chat"). The person never receives a staff member's full name.
- Unread: for the person, the studio's messages (`staff`, `ai`) and the `close_asked` / `auto_closed` notes after `customer_read_at` (not `joined`, not `paused`); for staff, the person's messages after `staff_read_at`.
- The assistant (migration `20261117003500_support_assistant.sql`; agent/docs/chat-integration.md): it answers first, at any hour. After each message its person writes, the app sends the conversation to the agent (§10 `VITE_AGENT_API_URL`), which reads it with the person's token and answers through `support_ai_reply` as the bot (§2).
  - `support_threads.ai_enabled boolean not null default true`: whether the assistant answers this conversation. Conversations from before the assistant were set to `false`. It goes `false` for good when staff take the conversation in any way (`support_claim`, answering it first, asking to close one nobody had), when staff write in it, and when the assistant hands it over.
  - The assistant answers when `ai_enabled`, nobody has it (`assigned_to` null), it isn't closed and a bot is set up (`private.ai_config`). Then the person may start a conversation and write in it outside the hours too, and it gets no `paused` note. Conversations staff handle keep the hours as before; without a bot everything is as before.
  - Its reply clears `waiting_since` (the person isn't waiting any more). A hand-over turns the assistant off, sets `waiting_since` to now (first in the Inbox's Waiting tab) and adds a `handed_over` note (`handed_over_later` while the chat is `closed`: "staff carry on from <opens>"); logged `support · handed_to_staff` by the bot.
- Both tables are in the `supabase_realtime` publication (RLS decides who receives a change).

**home_banners** (migration `20261117002200_home_banners.sql`): the homepage hero is a carousel — the studio's own slide (the video) first, then up to four banners staff post. A banner is a poster designed elsewhere (Canva…), in two versions, both required.
- `id`, `name` (1–60; the label under the homepage slide bar), `alt_text` (1–400: what the poster says, for screen readers and search), `desktop_path` / `desktop_width` / `desktop_height` (landscape 16:9, made at 1920 × 1080), `phone_path` / `phone_width` / `phone_height` (portrait 9:16, 1080 × 1920) — paths in `site-assets/banners/`, sizes as uploaded; `starts_on` / `ends_on` (studio dates, inclusive; null = no limit; `ends_on ≥ starts_on`), `enabled`, `sort_order`, `buttons`, `created_at/by`, `updated_at/by`.
- `buttons jsonb` (0–4): `[{ id, text_vi (1–30), text_en (≤ 30, null → the Vietnamese), link: timetable | classes | register | rooms | about | url, url (https://…, only for url), color: red | white | gold | dark | glass, arrow, desktop: { x, y, scale }, phone: { x, y, scale } }]` — `x`, `y` = the button's centre in % of that poster (0–100), `scale` 0.6–2 (1 = the standard button, whose size follows the poster's width).
- Display rule: the whole poster is always shown (never cropped), centred; the rest of the screen is filled with a blurred copy. So a button stays on the same spot of the design on every screen. The phone poster shows under 641 px. The editor keeps buttons out of the strips the navbar and the slide bar can cover (desktop: top / bottom 11 %, sides 4 %; phone: top / bottom 6 %, sides 5 %).
- RLS: staff and admins select; nobody writes directly (the RPCs, §5); visitors read only `home_banners_live()`.

**knowledge_articles** (migration `20261117003300_knowledge_articles.sql`): short articles staff write for the studio's future customer-support assistant. Published ones will later be synced to a knowledge base; that job isn't designed yet, so only staff and admins read the table (no public access, no RPC).
- `id`, `slug` (unique), `title` (1–120, trimmed), `category` `policy | faq | class | house_rules | other`, `body` (Markdown, ≤ 20,000), `status` `draft | published` (default `draft`), `updated_by` (→ profiles, set null), `created_at`, `updated_at`, `published_at`. A published article has a `body` and a `published_at`; a draft has no `published_at`.
- People write `title`, `category`, `body` and `status` only (column privileges: any other column in an insert or update is `42501`). The trigger `knowledge_article_stamp` sets the rest, whoever writes: `slug` from the title when the article is created (accents dropped; `-<id>` added when taken), then never changed — a stable key for the sync; `updated_at` / `updated_by` = the last change to one of those four columns (saving without a change isn't one, nor is the editor's account being deleted); `published_at` = when it went from draft to published, kept while it stays published, null on a draft.
- One body per article: saving a published article changes the published text at once.

**class_join_requests** (migration `20261117002500_class_join_requests.sql`): a student asking to join a class. They are not added until staff or an admin approve.
- Enum `join_request_status`: `pending` | `approved` | `declined` | `cancelled`.
- `id`, `class_id → classes (on delete cascade)`, `student_id → profiles (on delete cascade; FK class_join_requests_student_id_fkey)`, `status` (default `pending`), `start_pref` (`now` | `next`, default `now`: what the student asked for), `note` (≤ 500, the student's message), `decided_by → profiles (on delete set null; FK class_join_requests_decided_by_fkey)` (who approved or declined; the student when they cancelled; null when a job did it), `decided_at` (set exactly when the status isn't `pending`), `decline_reason` (≤ 300, only when `declined`; shown to the student), `joined_at date` (the start they got, set exactly when `approved`), `created_at`, `updated_at`.
- One `pending` request per (class, student) (partial unique index `class_join_requests_one_pending`); a student has at most 3 pending at once (checked by `class_join_request`).
- Answered on their own (triggers): a `class_students` insert approves that student's pending request for the class (`decided_by` = `auth.uid()`, `joined_at` = the row's `joined_at`; covers staff adding them from the class hub or the user manager, and a class switch); a class getting an `ended_on` (`class_end`) declines its pending requests with `decline_reason` `'The class has ended.'` (English: a UI key the frontends translate).
- Staff embed the people with `student:profiles!class_join_requests_student_id_fkey(...)` and `decider:profiles!class_join_requests_decided_by_fkey(full_name, username)`.
- RLS: a student selects their own; admins and staff select all; nobody writes directly (the RPCs, §5).

**activity_log** (migration `20261117000200_activity_log.sql`): who did what, for the admin's Activity page.
- `id`, `at timestamptz` (default now), `actor_id uuid` (null = the system: a job, the bank, a sign-up), `actor_name`, `actor_role` (as they were then), `area`, `action`, `entity` (table), `entity_id text`, `class_id`, `subject_id uuid` (the person the record is about), `label` (a guest, class, student or routine title, as it was), `meta jsonb` (facts for the sentence), `changes jsonb` (`{ column: { from, to } }` for edits). No foreign keys: it outlives what it mentions.
- Written by the trigger `zz_log_activity` (`private.log_activity()`) on bookings, classes, class_schedules, class_lessons, class_students, instructor_attendance, student_attendance, tuition_invoices, bank_transfers, expenses, recurring_expenses, payslips, payroll_adjustments, staff_salaries, class_pay_rates, payroll_settings, tuition_settings, rooms and profiles. The actor is `auth.uid()`. Generated rows (weekly sessions, roll calls, invoices) aren't logged, only what people change on them. Without a signed-in person only these are logged: a payment arriving (bank), an invoice cancelled (renewal cycle), a student leaving after their course, an unmatched transfer, an account created or deleted (`admin-users` then names the admin, §6). A failure inside the trigger only raises a warning. `set_config('oops.activity', 'off', true)` skips it for one transaction.
- Areas and actions: `bookings` (created, approved, rejected, cancelled, completed, reopened, payment_updated, updated, deleted) · `classes` (created, updated, ended, reopened, instructor_changed, deleted, schedule_added/changed/removed) · `routines` (planned, updated, deleted, video_added/changed/removed) · `students` (enrolled, removed, leaving, staying, updated; join_requested (meta `start`, `note`), join_cancelled, join_approved (`start` when approved with `class_join_approve`, `joined_at`), join_declined (`reason`) — entity `class_join_requests`, label the student, `subject_id` the student, `class_id` and meta `class` on all four, written by the join RPCs and triggers) · `sessions` (checked_in, checked_out, approved = staff completing it, cancelled, reopened, substituted, note, make_up_added/removed) · `roll_call` (attended, absent, unmarked, note) · `tuition` (paid, payment_undone, waived, reopened, cancelled, amount_changed, renewal, note, transfer_unmatched/assigned/ignored/reopened) · `expenses` (created, updated, deleted, receipt_added/removed, recurring_created/updated/paused/resumed/deleted) · `payroll` (payslip_finalized/paid/unpaid/reopened, bonus_added, deduction_added, adjustment_changed/removed, salary_set/removed, rate_set/removed) · `rooms` (created, updated, photos_changed, deleted) · `users` (account_created, account_deleted, role_changed, profile_edited = someone else changed their details) · `settings` (updated, timetable_template = the website timetable's look, from `site_set_timetable_template`; banner_created, banner_updated (meta `posters_changed`), banner_deleted, banner_shown, banner_hidden, banners_reordered (meta `order`: names) — entity `home_banners`, label the banner's name, meta `starts_on`, `ends_on`; knowledge_created, knowledge_updated, knowledge_published, knowledge_unpublished, knowledge_deleted — entity `knowledge_articles`, label the article's title, meta `category`, `status`, never its text) · `support` (claimed (meta `auto` when by answering first, `to`), handed_over (`to`, `from`), close_asked, closed (`by` `customer` | `system`), handed_to_staff (the assistant handed it over; actor the bot, role `bot`; meta `after_hours`); entity `support_threads`, `subject_id` the person, never the message text). The `meta` keys per action are listed in `frontend/src/services/activity.js`.
- RLS: admins select; nobody writes directly. Pruned after 400 days (§8).

## 4. RLS

RLS is enabled on every table and denies by default.

| table | anon | guest | instructor | staff | admin |
|---|---|---|---|---|---|
| profiles | — | select/update own (not role/email) | own + select students of own classes | select all, update non-role fields | all |
| rooms | select | select | select | CRUD | CRUD |
| venues | select (no rent, no note) | same | same | same; rent and writes via the venue RPCs | same as staff |
| classes, class_schedules, class_lessons | select | select | select | CRUD | CRUD |
| class_students | — | select own | select rows of own classes | CRUD | CRUD |
| payroll_settings, class_pay_rates, staff_salaries, payroll_adjustments | — | — | — | — | CRUD (settings: update) |
| payslips | — | — | — | — | select; writes via the payroll RPCs |
| tuition_settings | — | select | select | select | select, update |
| tuition_invoices | — | select own | — | select; writes via the tuition RPCs | same as staff |
| bank_transfers | — | — | — | select; writes via the tuition RPCs | same as staff |
| tuition_extra_moves | — | — | — | select; writes via `tuition_move_extra` / `tuition_refund_extra` | same as staff |
| expenses | — | — | — | CRUD on rows they created | CRUD |
| recurring_expenses | — | — | — | — | CRUD |
| bookings | — | select own; insert only via `create_booking`; cancel via `cancel_booking` | same as guest (for own bookings) | CRUD | CRUD |
| instructor_attendance | — | — | select own; writes only via RPC | CRUD | CRUD |
| student_attendance | — | select own | select + update `status`/`details` for own classes | CRUD | CRUD |
| site_settings | select | select | select | select; writes via `site_set_timetable_template` | same as staff |
| activity_log | — | — | — | — | select (written by the trigger) |
| support_threads, support_messages | — | select own; writes via the support RPCs | same as guest | select all; writes via the support RPCs | same as staff |
| knowledge_articles | — | — | — | CRUD (`title`, `category`, `body`, `status`) | same as staff |
| home_banners | — (`home_banners_live()`) | — (same) | — (same) | select; writes via the banner RPCs | same as staff |
| class_join_requests | — | select own; writes via `class_join_request` / `class_join_cancel` | — | select all; answers via `class_join_approve` / `class_join_decline` | same as staff |

- "—" for anon means the role has **no table privilege**: the request fails with `42501 permission denied` (HTTP 401), not an empty list.
- Writes blocked by RLS: `insert` fails with `42501 new row violates row-level security policy` (HTTP 403); `update`/`delete` silently affect 0 rows.
- Deleting a `profiles` row (admin) does not delete the auth user. Use the `admin-users` function to delete users.

The public homepage needs instructor names and avatars without exposing `profiles`, so it uses `list_public_classes()`.

## 5. RPC functions (`supabase.rpc(name, args)`)

Every function is `security definer` with `set search_path = ''` and performs its own role check.

**Public lookups**
- `get_available_slots(p_date date)`
  - Callers: anon and up.
  - Returns `table(room_id bigint, room_name text, start_time time, end_time time)`: merged free windows between 08:00 and 22:00 on a 30-minute grid, ordered by `room_id, start_time`.
  - Excludes `pending`/`approved` bookings, `class_schedules` (of classes in that room) where `day_of_week = isodow(p_date)` while the class runs and its session that day isn't cancelled, and make-up sessions. A class not on the grid (e.g. 19:45) blocks every half-hour slot it touches.
  - A past `p_date` returns no rows. For today, slots that have already started are dropped.
  - A room with no free time that day returns **no row** (list rooms separately if you need every room).
- `list_public_classes()` — `room_name` is the place's name (a room or a venue); `venue_address`, `venue_map_url` for a class at a venue.
  - Callers: anon and up.
  - Returns `table(id, name, price, lesson, image_path, room_name, instructor_name, instructor_avatar_path, schedules jsonb, venue_address, venue_map_url, place_kind, level, image_pos_x, image_pos_y, timetable_photo_path, timetable_photo_x, timetable_photo_y, timetable_photo_zoom)` ordered by `name`, where `schedules` = `[{day_of_week, start_time: "HH:MM:SS", end_time: "HH:MM:SS"}]` (`[]` when none), `place_kind` = `room` | `venue` (null when not set), `level` = the class's level (`newbie | basic | advanced`, null when not set; the poster timetable's colours) and the last six = how its pictures are framed (§3 classes: the card's crop of the image; the timetable photo, null = the instructor's avatar, and its frame).
- `is_username_available(p_username text)`
  - Callers: anon and up. Returns `boolean` (`false` for blank input). Use it on the sign-up form.

**Bookings**
- `create_booking(p_room_id bigint, p_date date, p_start time, p_end time, p_details text default null, p_guest_id uuid default null)`
  - Callers: authenticated users. `p_guest_id` (book on behalf of someone) is **staff only**; null means the caller.
  - `p_start` / `p_end` must be on the 30-minute grid (`HH:00` / `HH:30`).
  - Returns the new `bookings` row: status `pending` when a user books for themselves, **`approved`** when staff passes `p_guest_id`.
  - Amounts are computed on the server: `full_payment = rooms.price × hours`, `deposit = 50 % of full_payment` (rounded to whole VND). `real_income`, `cash`, `bank_transfer` stay `null` for staff to fill.
  - Errors:
    - `FORBIDDEN` not signed in, or a non-staff caller passes someone else's `p_guest_id`
    - `INVALID_INPUT` missing argument, `end <= start`, outside 08:00–22:00, or off the 30-minute grid
    - `PAST_DATE` date before today, or today with a start time already passed
    - `NOT_FOUND` unknown room or `p_guest_id`
    - `SLOT_TAKEN` overlaps a live booking or a class schedule
- `cancel_booking(p_booking_id bigint, p_by_studio boolean default false, p_refund numeric default null, p_note text default null, p_refund_to text default null)`
  - Callers: the owner while status is `pending` or `approved` and the booking hasn't started (`INVALID_STATE: the booking has already started`); staff while `pending` or `approved`.
  - The refund follows the policy (`booking_settings`); staff: `p_by_studio` = the studio cancels (everything back), `p_refund` overrides the amount (0 … paid) and then needs `p_note`. The guest's `p_refund_to` says where to send it. Guests' `p_refund` / `p_by_studio` are ignored.
  - Returns the `bookings` row (status `cancelled`, `refund_due`, `real_income` = what the studio keeps). Logged as `bookings · cancelled` with meta `refund, percent, tier, by_studio, note`.
  - Errors: `NOT_FOUND` (unknown id, or another user's booking — existence is not revealed), `INVALID_STATE` (wrong status, started), `INVALID_INPUT` (refund out of range / without a reason).

**Instructor attendance**

The proof photo must be uploaded **before** the RPC, to `attendance-proofs/{instructor_id}/{attendance_id}/{checkin|checkout}.{jpg|jpeg|png|webp}` (§7). `p_proof_path` is that object path (without the bucket name).
- `instructor_check_in(p_attendance_id bigint, p_proof_path text)`
  - Caller: the row's instructor, only on the row's date, from 15 minutes before the session starts until it ends (migration `20261117001100_checkin_window.sql`; the session's own times, else the class's weekly slot that day): `INVALID_STATE: check-in opens at HH:MM (15 minutes before the session)` / `INVALID_STATE: the session is over; ask the studio to record it`. The proof is checked first.
  - Status `pending`/`waiting` → `in_progress`. Sets `checkin_at = now()`.
  - Returns the `instructor_attendance` row.
  - Errors: `NOT_FOUND`, `FORBIDDEN` (another instructor's session), `INVALID_STATE` (wrong date or status), `INVALID_INPUT` (bad path or photo not uploaded).
- `instructor_check_out(p_attendance_id bigint, p_proof_path text)`
  - Caller: the same instructor (no date restriction, so a forgotten check-out can be done later).
  - Status `in_progress` → `completed`. Sets `checkout_at = now()`. Early is fine; more than 10 minutes after the session's end sets `checkout_late` (a badge for staff).
  - Returns the `instructor_attendance` row. Same error codes as check-in.
- `session_edit_check(p_attendance, p_checkin_at, p_checkout_at, p_checkout_late default null, p_reason)` (staff) → the row with corrected times: a reason is required; `p_checkout_at` null = not checked out (status `in_progress`), else `completed`; `p_checkout_late` null = worked out from the times, true / false = staff decide. Logged as `sessions · check_edited` with `changes` (each field from → to) and `meta.reason`.

**Attendance generation** (both idempotent; both returned counts are rows created, `0` = already generated)
- `generate_instructor_attendance(p_week_start date default null)`
  - Callers: staff, pg_cron and the service role.
  - `null` means the Monday of `studio_today()`; any other date is normalised to the Monday of its ISO week.
  - One row per (class, scheduled date): a class with two sessions on the same day gets one row.
  - Returns `int`.
- `generate_student_attendance(p_date date default null)`
  - Callers: staff, pg_cron and the service role.
  - `null` means `studio_today()`. One row per enrolled student of every class scheduled on `isodow(p_date)`; students whose `joined_at` is after `p_date` are skipped.
  - Returns `int`.

**Admin**
- `admin_set_role(p_user uuid, p_role app_role)`
  - Caller: admin.
  - Returns the `profiles` row.
  - Errors: `FORBIDDEN`, `NOT_FOUND`, `INVALID_STATE` (last admin / instructor who still teaches, see §2).

**Stats**
- `dashboard_stats()`
  - Caller: staff.
  - Returns `jsonb {monthly_booking_count, total_students, classes_today, revenue_this_month}`, month = current calendar month in studio time:
    - `monthly_booking_count`: bookings dated this month, excluding `cancelled`/`rejected`
    - `total_students`: distinct enrolled students (`class_students`)
    - `classes_today`: distinct classes with a schedule on today's ISO weekday
    - `revenue_this_month`: `sum(real_income)` of `approved`/`completed` bookings dated this month (same basis as `v_revenue_monthly.real_income_sum`)
- `my_stats()`
  - Caller: authenticated users.
  - Instructors get `{class_count, completed_sessions}`.
  - Everyone else (guest, staff, admin) gets `{class_count, attended_count, absent_count}`.

**Helper**
- `studio_today()`: callable by anyone, returns `date`.

**Errors**: functions `raise exception` with a stable code at the start of the message, e.g. `SLOT_TAKEN: …`. PostgREST returns them as HTTP 400 with body `{ "code": "P0001", "message": "SLOT_TAKEN: …" }`. The codes are:
- `FORBIDDEN`
- `NOT_FOUND`
- `INVALID_STATE`
- `INVALID_INPUT`
- `SLOT_TAKEN`
- `PAST_DATE`

**Payroll RPCs** (admin, or the service role for seed scripts; anyone else gets `FORBIDDEN`):
- `payroll_month(p_month date)` → one row per person to pay that month: `profile_id, full_name, username, email,
  avatar_path, updated_at, role, sessions, session_pay, base_salary, bonuses, deductions, total, status
  ('draft' | 'finalized' | 'paid'), finalized_at, paid_at`. Lists every instructor and staff member, plus anyone else
  with a salary, sessions, adjustments or a payslip that month. A finalized month returns its payslip's numbers.
- `payroll_finalize(p_profile uuid, p_month date)` → `payslips`: stores the live numbers; `INVALID_STATE` if already
  finalized. Any day of the month may be passed.
- `payroll_reopen(p_profile uuid, p_month date)`: deletes the payslip (back to draft); `INVALID_STATE` if not
  finalized or already paid.
- `payroll_set_paid(p_profile uuid, p_month date, p_paid boolean)` → `payslips`: `finalized → paid` (sets `paid_at`)
  or back; `INVALID_STATE` otherwise.

**Class lifecycle and routines RPCs** (staff; codes as above):
- `class_end(p_class, p_last_day date, p_reason)` → `{ class_id, ended_on, paid_after: [{invoice_id, student_id, student_name, month, paid_amount}] }`: the class runs until `p_last_day` (today or later); unpaid invoices for later months become `void` / `class_ended`, pending sessions and roll calls after it are deleted; `paid_after` lists students who already paid for a later month (switch or refund them). `class_reopen(p_class)` → `{ restored, skipped }` (schedule rows restored where the room is free). `classes_run_endings()` → classes wrapped up (the daily job).
- `lesson_progress(p_class_ids bigint[])` (any signed-in user) → per routine: `lesson_id, class_id, title, starts_on, session_count, sessions_held, sessions_cancelled, next_session, ends_on` (projected last session: weekly sessions + make-ups − cancelled), `status` (`planned` | `current` | `done` | `stopped`).
- `class_add_session(p_class, p_date, p_start time, p_end time, p_note)` → the new `instructor_attendance` row (`is_extra = true`, own `start_time` / `end_time`): a make-up session on a day the class doesn't meet (today or later, 08:00–22:00); `SLOT_TAKEN` against bookings, classes and other make-ups in the room; a roll call is created (now if today, else by the daily job); it blocks bookings and counts for payroll when completed. `lessons_refresh()` (the daily job).

**Tuition RPCs** (security definer; codes as above):
- Students (own invoices) and staff: `tuition_set_renewal(p_invoice bigint, p_decision tuition_renewal)` → the invoice. `stop` voids an unpaid month (`stopped`) and, for the running month, removes the student from the class now; next month's stop takes effect when it starts. `continue` records the answer, or reinstates a `stopped` / `not_renewed` month. `INVALID_STATE` for a past month or a paid one (stop).
- Staff (admin included): `tuition_mark_paid(p_invoice, p_method default 'cash', p_amount default <due>, p_note)` · `tuition_undo_payment(p_invoice)` (linked transfers go back to `unmatched`) · `tuition_waive(p_invoice, p_note)` · `tuition_reopen(p_invoice)` (waived → unpaid; void → reinstated) · `tuition_set_amount(p_invoice, p_amount, p_note)` (unpaid only) · `tuition_open_month(p_month)` (current or next month; returns how many invoices were created) · `tuition_assign_transfer(p_transfer, p_invoice)` · `tuition_ignore_transfer(p_transfer, p_ignore default true, p_note)` · `tuition_run_cycle()` (the daily job on demand → `{today, billed, opened, not_renewed, enrolments_ended}`).
- Staff, extra money: `tuition_extra_list()` → the invoices holding extra (newest payment first; RLS applies) · `tuition_move_extra(p_invoice, p_to_invoice, p_amount default <as much as fits>)` → the invoice paid: moves extra onto another **unpaid** invoice (any student's; the app offers the same student's courses) and pays it with the first invoice's method · `tuition_refund_extra(p_invoice, p_amount default <all of it>, p_method default 'cash', p_note)` → the invoice: records that the extra went back to the student. `INVALID_STATE` no extra / the other invoice isn't unpaid · `INVALID_INPUT` more than the extra, more than the other invoice still needs, ≤ 0, or the same invoice. Each logs one activity entry (`extra_moved`, `extra_refunded`). `tuition_undo_payment` now also takes moved extra back off the invoices it paid (`extra_move_undone`), returns extra moved in to where it came from, and is refused (`INVALID_STATE`) once part of the payment was given back.
- Staff: `tuition_switch_class(p_student uuid, p_from bigint, p_to bigint, p_note text)` → the invoice of the new class's upcoming course (see "Class switch" in §3: between courses, no refund). `INVALID_INPUT` same class · `INVALID_STATE` not in `p_from` / already in `p_to` / `p_to` has no upcoming course ("plan its next course first") · `NOT_FOUND` unknown class.
- Staff: `tuition_open_course(p_lesson bigint)` → invoices created: bills every member of the course's class for it now. `tuition_open_month(p_month)` opens every course starting in that month.
- Service role only: `tuition_record_transfer(p_provider, p_ref, p_amount, p_content, p_received_at, p_raw)` → `{transfer_id, status, invoice_id, note, duplicate}` (the bank webhook, §6).
- Sandbox: `tuition_sandbox()` → true on the hosted demo (`is_demo_instance()`) and the local stack (flag set by `seed.sql`). `tuition_simulate_transfer(p_invoice)` (the invoice's student or staff; sandbox only, else `FORBIDDEN`) records a fake `demo` transfer with the code and runs the same matching.
- `seed_demo_tuition()` (service role on a sandbox only): the demo data of §11. `tuition_waive` keeps the earlier note in `note_before_waive`; `tuition_reopen` of a waived invoice restores it.

**Booking payments** (security definer; migration `20261117000500_booking_payments.sql`):
- `booking_payments(p_booking)` (the booking's guest, staff; else `NOT_FOUND`) → its payments, oldest first: `kind` (`bank` = a matched bank transfer, `entry` = recorded by hand), `id, method, received_at, amount, content` (bank only), `note, recorded_by, recorded_by_name` (entries).
- Staff: `booking_record_payment(p_booking, p_amount, p_method default 'cash', p_note)` → the booking (money taken by hand; a negative amount is a refund and needs a note; not more than came in that way) · `booking_delete_payment(p_entry)` → the booking (the entry's money comes off) · `booking_set_price(p_booking, p_amount, p_note, p_deposit default null)` → the booking (a new agreed total; `INVALID_INPUT` without a note unless it is the list price; an open deposit becomes half, or `p_deposit`; a paid one stays, capped at the total). They log `paid` / `refunded` / `payment_removed` / `price_changed` in the activity log with the staff member as actor.
- Staff: `booking_staff_create(p_guest, p_room, p_date, p_start, p_end, p_details, p_status default 'approved', p_price, p_price_note, p_paid default 0, p_method default 'cash', p_payment_note, p_walk_in_name default null, p_walk_in_phone default null)` → the booking, in one transaction: `create_booking` for the account in `p_guest` (any role), or — `p_guest` null — a walk-in booking with `p_walk_in_name` and `p_walk_in_phone` (both required); status `approved`, or `pending` to hold it; then `booking_set_price` when `p_price` differs, then `booking_record_payment` when `p_paid > 0`. Same codes as those, plus `INVALID_INPUT` for both or neither of an account and a walk-in, or a walk-in without a phone; nothing is booked when any step fails. The activity log labels a walk-in's booking with their name.
- Staff: `booking_assign_transfer(p_transfer, p_booking)` → the transfer (an unmatched or ignored one; `INVALID_STATE` when already matched or the booking is rejected / cancelled) · `booking_unassign_transfer(p_transfer)` → the transfer back in the inbox (`note` 'Taken back by staff.'), the money off the booking.
- Sandbox (`tuition_sandbox()`): `booking_simulate_transfer(p_booking, p_amount default <due now>)` (the guest or staff) → `{ transfer_id, status, booking_id, note }`; it pays at most what is left: `INVALID_STATE` when nothing is due or nothing is left to pay (paid in full), `INVALID_INPUT` for an amount above what is left. A real transfer is still taken whatever it is (an overpayment is noted on it).
- The bank webhook (`tuition_record_transfer`) matches invoice codes first, then booking codes, and now also returns `booking_id`. A transfer for a rejected / cancelled booking stays `unmatched` with the note 'Booking #… is cancelled.'. A bank payment is logged as the system (`activity_log` area `bookings`, action `paid`).
- `tuition_set_note(p_invoice, p_note)` (staff; migration `20261117000600_invoice_notes.sql`) → the invoice with its note set ('' clears it), without changing anything else.
- `seed_demo_booking_payments()` (service role on a sandbox): approved bookings with a paid deposit received it by transfer, and every transferred amount gets its matched transfer.

**Session changes** (security definer; migration `20261117000900_session_changes.sql`):
- Staff, a session's own place (`20261117003000_class_session_places.sql`):
  - `class_booking_clashes(p_class, p_room)` → `[{ date, bookings: [{ id, start, end, who, status }], free_rooms: [{ id, name }] }]`: the bookings ahead in studio room `p_room` at the class's weekly times (while it runs; not a day its session is called off or already elsewhere), one entry per day, with the studio rooms still free for that day's session.
  - `class_move_room(p_class, p_room, p_places default '[]')` → the class: places the sessions in `p_places` (as below), then moves the class into `p_room` (studio and studio room cleared). A clash left over refuses it all (`SLOT_TAKEN`).
  - `class_place_sessions(p_class, p_places)` → how many: `p_places` = `[{ date, room_id }]`; each day (today or later, one the class meets, its session not started, called off or a make-up — `INVALID_INPUT` / `INVALID_STATE`) gets that studio room (free then, else `SLOT_TAKEN`) or, with `room_id` null, no place yet (`needs_place`). All or nothing.
  - `class_free_rooms(p_class, p_date)` → `[{ id, name }]`: the studio rooms free for that day's session.
  - Room checks follow: a class holds its weekly room except on a day its session is called off or has a place of its own, and holds the room a session was placed in that day (`class_holds_room`, `room_clash_on`); a weekly session's clash with a booking names it: `SLOT_TAKEN: overlaps a booking on … (…) [booking 123]`.
- Staff, regular rentals (`20261117003100_booking_series.sql`):
  - `booking_series_preview(p_room, p_weekdays, p_start, p_end, p_from, p_until, p_day_times default null)` → `[{ date, start, end, clash, free_rooms: [{ id, name }] }]`: every day ahead (ISO weekdays) at its weekday's times, what holds the room then (`room_clash_on` words, or null) and the rooms free on a clashing day. `p_day_times`: null when every weekday is at `p_start`–`p_end`, else `{ "<ISO weekday>": { start, end } }` for every weekday of the series (half hours, 08:00–22:00; `INVALID_INPUT` otherwise).
  - `booking_series_create(p_guest, p_room, p_weekdays, p_start, p_end, p_from, p_until, p_days, p_status default 'approved', p_discount_kind, p_discount_value, p_discount_note, p_details, p_walk_in_name, p_walk_in_phone, p_day_times default null)` → the series (`day_times` kept on it): one booking per day in `p_days` = `[{ date, room_id?, start?, end? }]` at its weekday's times (another room or other times for a clashing day; days left out are skipped), priced at the list price less the discount (percent rounded to 1 000 VND; the reason is required and becomes each price note), one bill per month. One activity line (`bookings · series_created`, entity `booking_series`). All or nothing (`SLOT_TAKEN`, `INVALID_INPUT`).
  - `booking_series_summary(p_series)` → `{ series, months: [{ month, code, sessions, total, paid, balance }], sessions, ahead }` (staff or its guest).
  - `booking_series_record_payment(p_series, p_month, p_amount, p_method default 'cash', p_note)` → the month's balance after: up to what it owes, spread over its sessions in date order (each a payment line).
  - `booking_series_simulate_transfer(p_series, p_month)` (sandbox) → a pretend transfer of the month's balance with its code.
  - `booking_series_cancel_rest(p_series, p_by_studio default false, p_note)` → how many: its sessions not started yet, each through `cancel_booking`.
  - `private.match_transfer`: a code of a series' month pays its live sessions in date order; anything over goes on the last one.
- Staff: `session_cancel(p_class, p_date, p_reason)` → the session row, `cancelled` with its reason (required). Today or later; also a day ahead whose row doesn't exist yet (created as cancelled; `INVALID_STATE` when the class doesn't meet that day); not one that started or happened (`INVALID_STATE`). Unmarked roll calls that day go. Logged as `sessions · cancelled` with `meta.reason`.
- Staff: `session_move(p_class, p_date, p_new_date, p_start, p_end, p_reason)` → `{ cancelled, make_up }`: `session_cancel` then `class_add_session` (same rules and codes) on another day, the make-up's `makes_up` = `p_date`. Works for a session already called off (its make-up later). One transaction.
- Staff: `studio_close_day(p_date, p_reason, p_cancel_bookings default true)` → `{ sessions, bookings, classes: [{ class_id, name }] }`: every class session that day is called off; with `p_cancel_bookings` every pending / approved booking that day is cancelled by the studio (`cancel_booking … p_by_studio`, everything paid due back). Logged as `sessions · day_closed` (entity `studio`, entity_id the date).
- `my_session_changes(p_days default 21)` (any signed-in person) → `id, class_id, class_name, date, kind ('cancelled' | 'make_up'), start_time, end_time, reason, makes_up, room_name` (the place: a room's or a venue's name): changes from today to `p_days` ahead in classes the caller is in that day (member) or teaches.
- **Venues** (staff, admin included): `venues_list()` → every venue with its rent (active first) · `venue_save(p_id bigint|null, p_name, p_address, p_map_url, p_rent numeric, p_note, p_active boolean, p_public_name text, p_rooms jsonb)` → the venue (null id adds one; `p_rooms` = the whole ordered list `[{ id?, name, rent, active? }]` with at least one active room, rooms left out are deleted or, once a class or a session used them, set inactive; without `p_rooms` a venue with no room yet gets "Phòng 1" at `p_rent`; `INVALID_INPUT` for an empty / duplicate name (any case), two rooms with one name, no active room, a non-https map link, a negative rent; `NOT_FOUND`) · `venue_rooms_list()` → every room with its rent · `session_set_venue_room(p_session, p_room bigint)` → the session, moved to another room of its venue; a rent already charged for it is worked out again at the new rate, not logged on its own (`INVALID_STATE` for a session not at a venue or called off; `INVALID_INPUT` without a room or for a room of another venue) · `venue_delete(p_id)` (`INVALID_STATE` once classes were taught there: set it inactive instead) · `venue_rent_run()` → how many sessions' rent was charged (also the daily job). Each save / removal is one activity entry (area `rooms`, entity `venues`: `venue_added`, `venue_changed` with `changes`, `venue_removed`). The public name: `list_public_classes()` returns it in `room_name` for a venue, and `my_session_changes()` gives it to students (staff, instructors and admins get "Studio · Room").

**Booking refunds** (security definer; migration `20261117000800_booking_refunds.sql`):
- `booking_cancel_quote(p_booking, p_by_studio default false)` (the guest's own booking, or staff) → `{ received, percent, refund, keep, hours_before, tier: 'full' | 'partial' | 'none' | 'pending' | 'studio', full_hours, partial_hours, partial_percent }` — what cancelling now gives back.
- Staff: `booking_refund(p_booking, p_method default 'transfer', p_note)` → the booking: the refund was paid back (`refund_due` → `refund_paid`, `refunded_at`; a negative payment entry 'Refund after cancellation'; the money leaves the chosen way first). `INVALID_STATE` when nothing is due. Logged as `refunded`.
- Staff: `booking_set_refund(p_booking, p_amount, p_note)` → the booking with a new `refund_due` (0 … paid; cancelled or rejected bookings; a reason is required). Logged as `refund_changed`.
- Admin: `booking_set_refund_policy(p_full_hours, p_partial_hours, p_partial_percent)` → `booking_settings`. Hours 1–720 (the full step more than the partial one), percent 0–100. Logged as `bookings · refund_policy`.

**Routine promos** (security definer):
- `lesson_set_promo(p_lesson bigint, p_path text default null, p_poster text default null, p_caption text default null, p_seconds integer default null, p_url text default null) → text[]`: staff or the class's instructor (else `FORBIDDEN`). Sets the routine's promo to the uploaded clip `p_path` (with poster and length; the files must already be in `class-promos` under `{class_id}/{lesson_id}/`, else `INVALID_INPUT: upload the clip before attaching it` / `…is stored under …`) or to the YouTube link `p_url` (else `INVALID_INPUT: a promo link is a YouTube video or Short`); both → `INVALID_INPUT: a promo is an uploaded clip or a YouTube link, not both`; neither takes the promo off. The same clip or link as now only changes the caption (a null poster / length keeps the current one). Also clears the promos of the class's finished routines (started before the running one). Returns the storage paths nothing points at any more (replaced clip and poster, finished routines' files): the app deletes them through the Storage API. Logs `routines` · `promo_added` / `promo_changed` / `promo_caption` / `promo_removed` (meta: class, starts_on, seconds, caption, youtube) instead of a routine edit.

**Website** (security definer; migration `20261117001500_timetable_templates.sql`):
- `site_set_timetable_template(p_template text)` (admins and staff, or the service role; else `FORBIDDEN`) → the `site_settings` row. `p_template` is `poster` or `brush` (else `INVALID_INPUT`); picking the look in use changes and logs nothing. Logged as `settings · timetable_template` (entity `site_settings`, label 'Website', meta `{ template, from }`).

**Homepage banners** (security definer; migration `20261117002200_home_banners.sql`; §3 home_banners). Staff RPCs: admins and staff, or the service role (else `FORBIDDEN`); each change is logged (area `settings`).
- `home_banners_live()` (anon and up) → `table(id, name, alt_text, desktop_path, desktop_width, desktop_height, phone_path, phone_width, phone_height, buttons)`: enabled, within their dates today, by `sort_order` then `id`, at most 4.
- `home_banner_save(p_id bigint, p_banner jsonb)` → `{ banner: the row, unused_paths: [posters it no longer uses] }` (the app deletes those). `p_id` null creates (put last). `p_banner`: `{ name, alt_text, desktop_path, desktop_width, desktop_height, phone_path, phone_width, phone_height, starts_on, ends_on, enabled, buttons }`. Checks (`INVALID_INPUT: …`): a name, the poster text, both posters with their size (`both posters are needed…`), each `banners/<name>.webp|jpg|jpeg|png` already uploaded to `site-assets`, dates in order, up to 4 buttons, each with words, a known `link` (an own link starts with `https://`), one of the five colours, a spot on each poster (0–100 %) and a scale of 0.6–2. Buttons are stored with only the keys above (an `id` is added when missing; `scale` defaults to 1).
- `home_banner_set_enabled(p_id bigint, p_enabled boolean)` → the row (`banner_shown` / `banner_hidden`).
- `home_banners_reorder(p_ids bigint[])`: those banners first, in that order; the others keep their order after them.
- `home_banner_delete(p_id bigint)` → `text[]` the two posters' paths (the app deletes them).
- Service role: `seed_demo_home_banners()` (sandbox only, §11).

**Join requests** (security definer; migration `20261117002500_class_join_requests.sql`; §3 class_join_requests). Signed-in callers only (anon has no execute). Each returns the `class_join_requests` row and logs `students · join_*`.
- `class_join_request(p_class_id bigint, p_start text default 'now', p_note text default null)`: the caller asks to join. Errors, checked in this order:
  - not a student (role `guest`): `FORBIDDEN: only students can ask to join a class`;
  - no such class: `NOT_FOUND: class`;
  - the class has an `ended_on` (ended or ending): `INVALID_STATE: this class is not taking new students`;
  - `p_start` not `now` / `next`: `INVALID_INPUT: start must be now or next`;
  - the note (trimmed; empty → null) over 500: `INVALID_INPUT: the note is up to 500 characters`;
  - in the class already (a `class_students` row with `leaves_after` null or ≥ today): `INVALID_STATE: already in this class`;
  - a pending request for this class already: `INVALID_STATE: already asked to join this class`;
  - 3 pending requests already: `INVALID_STATE: too many open requests`;
  - every place taken (`classes.max_students`): `INVALID_STATE: this class is full` (20261117003200).
- `class_seats()` → `table(class_id, max_students, taken, seats_left)`: every class still running (or not started) that has a maximum, with its places held and left. Anyone (anon too): counts only; a class without a maximum isn't listed. The class cards say "3 places left" or "Class is full"; staff see it on join requests (approving waits for a higher maximum). Migration `20261117003200_class_capacity.sql`.
- `class_join_cancel(p_request bigint)`: the caller's own pending request → `cancelled` (`decided_by` = the student). Not theirs or missing: `NOT_FOUND: request`; not pending: `INVALID_STATE: this request is no longer waiting`.
- Staff and admins, or the service role (else `FORBIDDEN: only staff can answer a join request`):
  - `class_join_approve(p_request bigint, p_from text default null)`: locks the request. Missing: `NOT_FOUND: request`; not pending: `INVALID_STATE: this request is no longer waiting`; class ended / ending: `INVALID_STATE: this class is not taking new students`; `p_from` (null = the request's `start_pref`) not `now` / `next`: `INVALID_INPUT: start must be now or next`.
    - `now`: inserts `class_students (class_id, student_id)` joined today (as "From the running course" in the class hub): billed for the sessions left of the running course, plus the next course if its renewal is already open, and put on today's roll call.
    - `next`: joined on the first day of the class's next planned course (the earliest routine `lesson_progress` reports `planned`): billed for that course in full, nothing earlier, no roll call before it. None planned: `INVALID_INPUT: this class has no next course planned`.
    - Already in the class (added meanwhile): nothing is inserted; approved with their own `joined_at` (no next course needed). Someone who had left (`leaves_after` before today, not yet removed by the nightly cycle) is taken out and added back from the new start.
    - Billing and the roll call come from the usual `class_students` triggers (the `enrolled` row is logged as usual). Sets `status = 'approved'`, `decided_by`, `decided_at`, `joined_at`.
  - `class_join_decline(p_request bigint, p_reason text default null)`: missing: `NOT_FOUND: request`; not pending: `INVALID_STATE: this request is no longer waiting`; the reason (trimmed; empty → null) over 300: `INVALID_INPUT: the reason is up to 300 characters`. → `declined` with `decline_reason`.
- Service role: `seed_demo_class_join_requests()` (sandbox only, §11).

**Support chat** (security definer; migrations `20261117001900_support_chat.sql`, `…002000_support_chat_joined.sql`, `…003500_support_assistant.sql`; §3 Support chat). Outside the hours a write raises `SUPPORT_CLOSED: …` (not the person's, while the assistant answers their conversation); a person sending more than 20 messages in 10 minutes gets `RATE_LIMITED: …`.
- `support_status()` (anon and up) → `{ phase: open | last_call | closed, opens, last_start, closes ('HH:MM'), reply_minutes, assistant (a bot is set up: the assistant answers at any hour), now, thread: { id, status, category, waiting_since, assigned_name, ai_enabled } | null (the caller's open conversation), unread (signed in; null for anon) }`. While `thread.assigned_name` is null and `waiting_since` is set, the bubble counts down from `waiting_since + reply_minutes`.
- Students, guests and instructors:
  - `support_start(p_category text, p_body text, p_image_path text default null, p_opened_from text default null)` → the `support_threads` row. Phase `open` only, or any time while a bot is set up; a topic of the caller's role (`INVALID_INPUT: pick a topic for the question`), words (`INVALID_INPUT: write your question`), ≤ 2000 characters, none open yet (`INVALID_STATE: you already have an open conversation`). Staff and admins: `FORBIDDEN`.
  - `support_answer_close(p_thread bigint, p_resolved boolean)` → the thread: only its person, only while `closing` (`INVALID_STATE` otherwise). Any time of day. `true` closes it (logged `support · closed`, by customer), `false` reopens it and the person waits again.
  - `support_close(p_thread bigint)` → the thread, closed (migration `20261117003700_support_close.sql`): its person ends it themselves, at any hour and whoever is helping (else `NOT_FOUND`); a `closed` note, `closed_by` `customer`, `waiting_since` cleared, logged `support · closed` (by customer). Already closed: returned unchanged. A new question is then a new conversation.
  - `support_my_threads()` → `table(id, category, status, created_at, last_message_at, closed_at, closed_by, unread, last_sender_kind, last_body, last_event, last_has_image)`, the open one first, then latest (≤ 50).
- Both sides:
  - `support_send(p_thread bigint, p_body text, p_image_path text default null)` → the `support_messages` row. Its person or staff (else `NOT_FOUND`); not `closed` (`INVALID_STATE`); phase `open` or `last_call`, or any time for the person while the assistant answers the conversation. Staff writing turns the assistant off for it. The person: a `closing` conversation goes back to `open` (with a `kept_open` note) and they wait. Staff: nobody waits any more; the first staff member to answer takes the conversation (logged `support · claimed`, meta `auto`).
  - `support_mark_read(p_thread bigint)`: sets `customer_read_at` (its person) or `staff_read_at` (staff).
  - Photos: `p_image_path` must be `{person_id}/{name}.{jpg|jpeg|png|webp}` in `support-images` (the conversation's person's folder, also when staff attach one) and already uploaded (`INVALID_INPUT: …chat photo…`).
- Staff and admins (else `FORBIDDEN`):
  - `support_inbox(p_tab text default 'waiting', p_category text default null)` → `table(id, customer_id, customer_name, customer_role, customer_avatar, category, status, assigned_to, assigned_name, waiting_since, last_message_at, created_at, closed_at, closed_by, opened_from, unread, last_sender_kind, last_body, last_event, last_has_image, ai_enabled, ai_replied (the assistant answered in it), handed_over (the assistant handed it over))`. Tabs: `waiting` (not closed, someone waiting; longest first), `answered` (not closed, nobody waiting; latest first), `closed` (latest 100). `paused` and `joined` notes are not the "last message". Names here are full names (staff side).
  - `support_counts()` → `{ waiting, oldest_waiting_since, mine (waiting and assigned to the caller), answered }`.
  - `support_claim(p_thread bigint, p_staff uuid default null)` → the thread: take it (null = yourself, logged `claimed`) or hand it to another admin / staff member (`handed_over`; anyone else → `INVALID_INPUT`). Not on a closed one. Any time of day.
  - `support_request_close(p_thread bigint)` → the thread (`closing`; already `closing` returns it unchanged). Phase `open` / `last_call`. Logged `close_asked`.
  - `support_customer_card(p_customer uuid)` → `{ id, name, email, phone, role, avatar_path, joined, classes: [{ id, name, teaches }], unpaid: { count, amount }, bookings: [{ id, date, start, end, room, status }] (next 5 pending / approved), conversations }`.
- The bot only (else `FORBIDDEN: only the assistant's account answers as the assistant`): `support_ai_reply(p_thread bigint, p_reply_to bigint, p_body text, p_handoff boolean default false)` → `'replied' | 'handed_over' | 'skipped'`. `p_reply_to` is the person's newest message; `skipped` (nothing written) when the conversation is closed, `ai_enabled` is false, staff have it, `p_reply_to` isn't the newest message of the person, or an `ai` message already follows it (stale or duplicate calls). Otherwise the `ai` message (≤ 2000; empty only with `p_handoff`, else `INVALID_INPUT: write a reply`), then as in §3: answered (`waiting_since` cleared) or handed over. Executable by `authenticated` (the check is inside), not `anon`.
- Service role: `support_run(p_at timestamptz default now())` (the job, §8) → `{ closed, paused }` · `seed_demo_support()` (sandbox only, §11).
- Typing (no table, no RPC): Realtime **broadcast** channel `support-typing-{thread_id}`, event `typing`, payload `{ side: 'customer' | 'staff' }` (never a name), sent at most every 2 s while someone types (`joinTyping` in `frontend/src/services/support.js`). The other side shows "… is typing" for 4 s after the last one, or until that side's message arrives. Read receipts need nothing new: the person's message is "Seen" once `staff_read_at` passes it, the studio's once `customer_read_at` does.

**Activity log** (security definer):
- `activity_summary(p_from timestamptz, p_to timestamptz)` (admin; else `FORBIDDEN`) → `{ total, people: [{actor_id, name, role, count}], areas: [{area, count}], actions: [{area, action, count}] }` for the period (`p_to` exclusive). The feed itself is read from the table (`order=at.desc,id.desc`, filters on `actor_id`, `area`, `action`, `class_id`, `subject_id`, `label`).
- Service role: `activity_prune()` (the nightly job) · `seed_demo_activity()` (sandbox only: replaces the log with ~10 days made from the demo data) · `seed_demo_fit_routines()` (sandbox only: past demo routines last as many sessions as their month held, so they don't overlap).

**Finance report** (admin, or the service role; anyone else gets `FORBIDDEN`):
- `finance_monthly(p_from date, p_to date)` → one row per month (≤ 36, oldest first): `month, tuition_billed` (unpaid + paid invoices), `tuition_collected` (money received on that month's invoices), `tuition_outstanding, tuition_waived, transfer_amount, cash_amount, bookings_revenue` (`real_income` of approved/completed bookings dated that month), `payroll_cost` (sum of `payroll_month(month).total`), `expenses_total` (expenses spent that month), `costs_total` (= payroll + expenses), `revenue` (= collected + bookings), `profit` (= revenue − costs), per person: `students_active, students_new` (first month ever), `students_continuing` (also active the month before), `students_returning` (back after a break), `students_left` (active the month before, not this one); per class membership: `enrolments_active, enrolments_new, enrolments_renewed, enrolments_ended` (switches excluded), `class_switches`, `invoices_overdue`.
- `finance_by_class(p_month date)` → `class_id, class_name, instructor_name, students, billed, collected, outstanding, sessions` (completed that month), `instructor_pay` (sessions × class rate or default), `direct_costs` (expenses tied to the class that month), `margin` (= collected − instructor_pay − direct_costs). Shared costs are not split per class.
- `finance_expenses(p_from date, p_to date)` → `month, category, amount, items`.
- Admin (or service role): `expenses_run_recurring()` → how many recurring expenses were added for this month (the daily job on demand).

Postgres codes the frontend may also see from direct table writes: `42501` (no privilege / RLS insert violation), `23505` (unique), `23P01` (booking overlap → treat as `SLOT_TAKEN`), `23503` (row still referenced, e.g. deleting a room that has bookings), `23514` (check constraint).

The frontend maps these codes to UI messages.

## 6. Edge Functions

- **`admin-users`** (POST, `supabase.functions.invoke('admin-users', { body })`)
  - Verifies the caller's JWT with GoTrue and checks `profiles.role = 'admin'` server-side (`verify_jwt = false` at the gateway; the function does the check itself).
  - Actions:
    - `{action:"create", email, password, full_name, role, contact_number?, date_of_birth?}` → creates a confirmed user (password ≥ 8 chars, `date_of_birth` as `YYYY-MM-DD`) and sets the role.
    - `{action:"update", user_id, email}` → changes another user's login email immediately (no confirmation mail); `profiles.email` follows via trigger.
    - `{action:"delete", user_id}` → deletes the auth user (profile cascades).
  - Success: `200 { ok: true, user: <profiles row> }` for create/update, `200 { ok: true, user_id }` for delete.
  - Failure: `{ error: "CODE: message", code: "CODE" }` with the RPC code prefixes plus `INTERNAL`:
    - `401 FORBIDDEN` missing/invalid token · `403 FORBIDDEN` not an admin
    - `400 INVALID_INPUT` bad body · `404 NOT_FOUND` unknown user
    - `409 INVALID_STATE` email already used; deleting yourself; deleting a user who still has classes, bookings, teaching sessions or payslips (the message lists the counts; payslips would otherwise cascade away)
    - `500 INTERNAL`
  - Uses the service role internally. This is only needed because auth users can only be created, re-emailed or deleted with the service role.
  - Activity log: after a create or delete it names the calling admin on the `account_created` / `account_deleted` row the trigger wrote as the system, and logs an email change as `profile_edited` (best effort: a failure here doesn't fail the request).
  - **Demo mode:** when the function secret `DEMO_MODE` is `true`, `update` and `delete` on an `@demo.oopsdance.test` account return `403 { error: "FORBIDDEN: demo account", code: "FORBIDDEN" }`. `create` and accounts on other domains are unaffected.
  - CORS: `*` unless the function secret `ALLOWED_ORIGINS` (comma-separated origins) is set; then only those origins plus `http://localhost:5173` and `http://127.0.0.1:5173` are allowed. The public demo sets it to its Vercel domain.
- **`bank-webhook`** (POST, called by the bank-sync service SePay — not by the frontend)
  - `verify_jwt = false`; authenticates with the API key in `Authorization: Apikey <key>` (or `Bearer` / `x-api-key`), compared with the function secret `BANK_WEBHOOK_KEY`. No secret → `503`; wrong key → `401`.
  - Body (SePay): `{ id, gateway, transactionDate: "YYYY-MM-DD HH:mm:ss" (Vietnam time), accountNumber, content, transferType: "in" | "out", transferAmount, referenceCode, description }`. Money out is acknowledged and ignored.
  - Calls `tuition_record_transfer('sepay', id, transferAmount, content + description, …)`; replies `200 { success: true, status, invoice_id, duplicate }` (SePay retries anything else); errors `{ success: false, error: "CODE: message" }`.
  - Set up: SePay → Webhooks → URL `https://<project>.supabase.co/functions/v1/bank-webhook`, authentication "API Key"; then `supabase secrets set BANK_WEBHOOK_KEY=<the same key>`.
- Any additional function must be documented here.

## 7. Storage buckets

| bucket | public | path | write | read |
|---|---|---|---|---|
| avatars | yes | `{user_id}/avatar.{ext}` | owner (anything under `{user_id}/`) | public |
| class-images | yes | `{class_id}/{uuid}.{ext}`: the class image (`classes.image_path`) and its timetable photo (`classes.timetable_photo_path`) | staff | public |
| attendance-proofs | **no** | `{instructor_id}/{attendance_id}/{checkin\|checkout}.{jpg\|jpeg\|png\|webp}` | owning instructor, only while the session is in that phase | owner + staff (signed URL) |
| receipts | **no** | `{expense_id}/{file}` | whoever can see the expense (admin; staff for their own) | same (signed URL) |
| class-promos | yes | `{class_id}/{lesson_id}/{name}.{mp4\|mov\|webm\|jpg\|webp}` (name: letters, digits, `-`) | staff, and the class's instructor (`private.can_write_class_promo`) | public |
| support-images | **no** | `{person_id}/{file}` (the conversation's person, also for photos staff attach) | that person, and staff | same (signed URL) |
| site-assets | yes | `rooms/{room_id}/{file}` for room photos (listed in `rooms.image_paths`); `banners/{uuid}-{desktop\|phone}.{webp\|jpg}` for homepage banner posters (`home_banners`); otherwise free-form (homepage images/video) | staff / dashboard | public |

- Image buckets: max 5 MB, MIME `image/jpeg, image/png, image/webp`. HEIC is converted to JPEG on the client.
- `site-assets`: max 50 MB, MIME `image/jpeg, image/png, image/webp, image/gif, video/mp4, video/webm` (no SVG).
- `class-promos`: max 50 MB, MIME `video/mp4, video/quicktime, video/webm, image/jpeg, image/webp`. The app uploads the clip (with progress: a plain `POST /storage/v1/object/class-promos/{path}`), its poster frame, then calls `lesson_set_promo`; it deletes what the RPC hands back. Select/delete use the same rule as write (the Storage API needs both to remove).
- Room photos: upload to `site-assets/rooms/{room_id}/…`, then save the ordered list of paths in `rooms.image_paths`. Removing a photo = delete the object and drop it from the array.
- `attendance-proofs` write rule: `checkin.*` only while the row is `pending`/`waiting`, `checkout.*` only while it is `in_progress`; upload with `upsert: true` is fine until then. After the RPC the proof can no longer be replaced. Only staff can delete proofs.
- Public files: the frontend uses `getPublicUrl(path)`.
- Private files: the frontend uses `createSignedUrl(path, 3600)`.

## 8. Scheduled jobs (pg_cron, schedules in UTC)

- `generate-instructor-attendance`: `0 17 * * 0`, which is Monday 00:00 ICT → `generate_instructor_attendance()`
- `generate-student-attendance`: `5 17 * * *`, which is 00:05 ICT daily → `generate_student_attendance()`
- `tuition-cycle`: `10 17 * * *`, which is 00:10 ICT daily → `tuition_run_cycle()` (§5 Tuition)
- `expenses-recurring`: `15 17 * * *`, which is 00:15 ICT daily → `expenses_run_recurring()`
- `class-endings`: `2 17 * * *`, which is 00:02 ICT daily → `classes_run_endings()`
- `lessons-refresh`: `3 17 * * *`, which is 00:03 ICT daily → `lessons_refresh()`
- `activity-prune`: `25 17 * * *`, which is 00:25 ICT daily → `activity_prune()` (log rows older than 400 days)
- `venue-rent`: `20 17 * * *`, which is 00:20 ICT daily → `venue_rent_run()` (rented studios' rent for the sessions taught)
- `support-run`: `*/5 * * * *` → `support_run()`: close requests unanswered for 24 hours close (`auto_closed`); while the chat is closed, each conversation active since opening time gets one `paused` note (so by 22:05 at the latest), except one the assistant answers.

**Catch-up between the jobs** (migration `20261117001700_session_catch_up.sql`, triggers, not logged on their own):
- `class_schedules` insert / update (class, day, times) / delete, and `classes` update of `starts_on` / `ended_on` →
  `private.class_catch_up(class)`: this week's missing sessions for that class are made from now on (not for a day already
  past, nor today's when its start time has passed), and this week's untouched ones from today on that no weekly session
  (or the class's run) asks for any more are deleted with their pending roll-call rows (`status = 'pending'`, not
  `is_extra`, no `checkin_at`, no student marked). Today's roll call is made for the class's session today while it is
  `pending` / `waiting` / `in_progress`.
- `class_students` insert (joined by today, not left) → a pending roll-call row today when the class's session today is
  `pending` / `waiting` / `in_progress`.
- `generate_instructor_attendance()` / `generate_student_attendance()` stay for data the triggers didn't cover; the admin
  Today card offers them only when something is missing.

## 9. Auth

- **Google / Facebook (OAuth)**: `supabase.auth.signInWithOAuth({ provider, options: { redirectTo: <origin>/login } })`. Disabled until the owner creates the OAuth apps: `[auth.external.google]` / `[auth.external.facebook]` in `supabase/config.toml` (local) or Dashboard → Authentication → Providers (hosted); redirect URI `https://<project>.supabase.co/auth/v1/callback`. The frontend shows a provider's button only when it is listed in `VITE_AUTH_PROVIDERS`. OAuth sign-ups become guests; their name comes from `full_name` or `name` (migration `20261116000300_oauth_profiles.sql`).


- Email + password. Minimum password length 8.
- Email confirmation is OFF locally and for the demo project, and ON in production.
- Sign-up `options.data`: `{ username, full_name, contact_number, date_of_birth }`. Never include a role.
- Change password: verify the old one with `signInWithPassword`, then `auth.updateUser({ password })`.
- Reset password: `resetPasswordForEmail` redirects to `/reset-password`.
- Local `site_url` is `http://localhost:5173`; the redirect allow-list has `http://localhost:5173`, `http://127.0.0.1:5173` and their `/reset-password`. Hosted projects set these in the dashboard (Authentication → URL Configuration).

## 10. Environment

- **Frontend `.env.local`**: `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` (anon / publishable key). `VITE_AGENT_API_URL`: the chat assistant's agent API (API Gateway, not a secret); after each message a person writes, the chat POSTs `{ thread_id }` to `<url>/chat` with their access token (`frontend/src/services/assistant.js`; 503 = busy). Unset = no assistant. Locally, `supabase status` prints both `ANON_KEY` (legacy JWT) and `PUBLISHABLE_KEY` (`sb_publishable_…`); either works. Public demo only: `VITE_DEMO_MODE=true` and `VITE_DEMO_PASSWORD` (§11).
- **Backend scripts `.env`** (repo root): `SUPABASE_URL`, `SUPABASE_SERVICE_ROLE_KEY` (service role / secret key), `DEMO_PASSWORD` (for `scripts/seed-demo.mjs`), and `DEMO_MODE=true` only where `seed-demo.mjs --reset` may run.
- **Edge Function secrets**: `DEMO_MODE`, `ALLOWED_ORIGINS` (§6).
- Local stack: `supabase start` serves the API at `http://127.0.0.1:54321`, with Studio at `:54323` and the mail catcher at `:54324`.

## 11. Demo data

The seed creates:
- 2 rooms
- 1 admin, 1 staff, 5 instructors, 15 guests
- The studio's November timetable (migration `20261117001400_demo_november.sql`, dates relative to today): six running classes, two sessions a week of 1 h 15, prices per 8-session course — Trending (Cơ bản, Đỗ Linh, Mon & Thu 18:30, 1,000,000), Choreo Cầu Giấy (Nâng cao, Đỗ Linh, Sat & Sun 18:30, 1,200,000), K-pop Dance (Cơ bản, Đức Anh, Tue & Sat 18:30), Girlstyle 2 (Cơ bản, Vân Anh, Tue & Thu 19:00), Choreo Bà Triệu (Nâng cao, Soleck, Mon & Thu 20:00, 1,200,000) and Girlstyle 1 (Cơ bản, An Trinh, Tue & Thu 18:15, opened on last month's second Tuesday with five students); plus enrolments. Each course starts ("KG") on the month's first day of the class's first weekly slot, except where the studio's October posts say otherwise (Choreo Cầu Giấy's October from the second Saturday, Girlstyle 1 from the second Tuesday).
- 7 rented studios (`seed_demo_venues()`), the ones on the timetable, at the addresses of the studio's October posts: Studio Baladi Vũ Thạnh, Studio Thỏ (204 Đê La Thành nhỏ), 300 Đê La Thành nhỏ, Quan Hoa, Hoàng Quốc Việt, Bà Triệu, Hoàng Ngân (example rents 200,000–250,000 ₫/h, a note says so). Each class is taught at its own (Trending and Newbie 2 at Studio Thỏ, Girlstyle 1 at no. 300); the sessions already taught are charged as `venue_rent` expenses, and the old premises' monthly rent stops from the month the classes moved. The two rooms stay, with their bookings.
- Routines: last month's are the studio's real October courses — Trending "Khắp Chốn Thiên Hà (ATVNCG 2026)", K-pop Dance "Sawadika — LISA" (both with their class video from the studio's YouTube channel, @oopsdancestudio), Girlstyle 2 "Beat It x Dracula", Girlstyle 1 "It’s ok I’m ok — Tate McRae", and "Choreo theo tuần" for the two Choreo classes (they take students week by week). They ran their month (as many sessions as the class met from its start); one that started mid-month runs on to the class's next course. This month's are 8 sessions; older months come from the tuition seed.
- Payroll: staff@ earns 8,000,000/month; Choreo Bà Triệu and Choreo Cầu Giấy pay 350,000 a session (the rest 300,000); last month has a few bonuses/deductions and is finalized and paid; this month is a draft with one deduction
- Bookings covering the last 3 months and the next 2 weeks
- Tuition (`seed_demo_tuition()`; the local stack and the demo are payment sandboxes with a fake bank account `0000000000`): every enrolment billed since the month it joined, past months paid (¾ transfer, ¼ cash); three students who left last month (stopped / not renewed); this month part paid, a few overdue who promised to pay ("Hẹn đóng tiền mặt cuối tuần."), the rest open; next month's renewal already open with some answers (continue, stop, paid early); two unmatched transfers and one ignored room deposit. `guest@` is in Trending and K-pop Dance (among others) with an open course, so the QR flow can be tried.
- Expenses (`seed_demo_finance()`): recurring rent (12M), internet and ads for the last three months and this one; monthly electricity, water, supplies and a 3M camera crew for each month-end shoot; a speaker, a mirror repair, costumes tied to Choreo Bà Triệu and Choreo Cầu Giấy and a shoot studio tied to Choreo Cầu Giấy. One student (the first demo guest who paid this month's course of another class) switched to the dearest class with its next course planned.
- Classes (`seed_demo_classes()`): "Newbie 1" (Đỗ Linh, Hoàng Ngân, Wed & Fri 18:45) and "Newbie 2" (Soleck, Studio Thỏ, Wed & Fri 18:30), 800,000, open on the first Wednesday of next month ("dự kiến KG"), three students signed up each, a planned routine. No ended class.
- Class levels (`seed_demo_levels()`, service role; only classes without one): Newbie 1 and Newbie 2 are `newbie`, Choreo Bà Triệu and Choreo Cầu Giấy `advanced`, the rest `basic`. The website shows the `poster` timetable (the `site_settings` default).
- Attendance history (8 weeks of sessions, 4 weeks of roll calls); today's sessions stay `pending`. Past routines are then fitted to the sessions their month held (`seed_demo_fit_routines()`).
- Homepage banners (`seed_demo_home_banners()`; posters `scripts/demo-assets/banner_*.webp`, uploaded by `demo-images.mjs` to `site-assets/banners/demo-*.webp`): "Tri ân 20/11" (the five teachers; showing from 3 days ago to 4 days ahead; a gold "Xem lịch tuần này" → timetable and a "Gặp các giáo viên" → about) and "Newbie khai giảng" (no dates; "Giữ chỗ ngay" → register).
- Chat (`seed_demo_support()`): `guest@` (Thảo Vy) waits about a transfer (25 minutes ago, nobody has it); `guest02@` (Gia Bảo) had a booking changed and was asked whether it's sorted; `guest03@` (Khánh Linh) asked about a make-up yesterday and closed it; `instructor3@` (An Trinh) got an answer about a missed check-out photo. Times are relative to now during the hours, else to a quarter of an hour before the last closing.
- Join requests (`seed_demo_class_join_requests()`, after the activity seed; it logs its own rows): waiting — Khánh Linh (`guest03@`) for K-pop Dance from now ("Em học Kpop được 6 tháng rồi ạ…", 3 hours ago), Phương Thảo (`guest09@`) for Newbie 2 from the next course (7 hours ago), Tuấn Kiệt (`guest08@`) for Trending from the next course (20 hours ago), Bảo Ngọc (`guest07@`) for Girlstyle 1 from now (yesterday); declined — Quốc Huy (`guest04@`) for Choreo Cầu Giấy by staff@ ("Lớp Choreo Cầu Giấy đang đủ người…", 2 days ago). Never from `guest@` / `guest02@` (the e2e specs ask from those); re-seeding replaces these five students' requests.
- Activity (`seed_demo_activity()`, last): instructors' check-ins/outs, roll calls, bookings asked and answered, tuition received, renewals, cancellations, a class switch, routines planned, costs and last month's payslips — about ten days of it.
- Instructors are the studio's teachers as named on the November posters — Đỗ Linh, Soleck, An Trinh, Vân Anh, Đức Anh — with their photos (`scripts/demo-assets/<name>.webp`) as avatars; every class has its timetable poster as its image (`class_*.webp`, the two Newbie classes share one) and a cut-out of its teacher as its photo on the poster timetable (`timetable_*.webp`; Đỗ Linh smiles for Trending), both framed at the defaults (centre, zoom 100). Guests have `null` avatars.
- Room photos: Phòng A gets the bundled `room1-*.webp` (3), Phòng B `room2-*.webp` (6), at `site-assets/rooms/{room_id}/…`.
- Promos: none (the teachers film their own); the demo instructor's overview asks for the next routine's.
- Photos are uploaded by `scripts/demo-images.mjs` (`seed.sql` cannot upload files): it runs at the end of `seed-demo.mjs`; locally run `node scripts/demo-images.mjs --local` after `supabase db reset`. A missing source folder is skipped, leaving `null` / empty paths.

**Public demo** (`VITE_DEMO_MODE=true` in the frontend, `DEMO_MODE=true` for the function and the reset):
- The login page has one-click buttons for Admin / Staff / Instructor / Guest that sign in with `VITE_DEMO_PASSWORD` (public on purpose: demo accounts, fake data), and every page shows "Demo data, resets every 6 hours".
- `@demo.oopsdance.test` accounts cannot change their password or email: the controls are hidden, admins cannot re-email or delete them (UI + `admin-users`, §6).
- `.github/workflows/reset-demo.yml` runs `scripts/seed-demo.mjs --reset --i-know-this-wipes` every 6 hours: it empties every bucket, deletes all app rows and every non-demo auth user, then re-seeds with dates relative to today and restores the demo passwords. The script refuses `--reset` without that flag, without `DEMO_MODE`, or when the database is not marked as the demo: `public.is_demo_instance()` must be true. The marker is set once on the demo project with `seed-demo.mjs --mark-demo-project` and cleared with `--unmark-demo-project` before the project becomes production. `is_demo_instance()` / `set_demo_instance(p_enabled boolean)` are executable by the service role only.

Demo logins (the local password lives in `supabase/README.md`):
- `admin@demo.oopsdance.test`
- `staff@demo.oopsdance.test`
- `instructor@demo.oopsdance.test` — Đỗ Linh (Trending, Choreo Cầu Giấy, Newbie 1): teaches on Mondays, Thursdays and weekends (Wednesdays and Fridays too once Newbie 1 opens)
- `guest@demo.oopsdance.test`
- also `instructor2@` (Soleck), `instructor3@` (An Trinh), `instructor4@` (Vân Anh), `instructor5@` (Đức Anh, "Bo"), `guest02@` … `guest15@demo.oopsdance.test`

---

## Changelog

- v1 (2026-11-08): initial contract drafted from the legacy Django models, views and frontend API calls.
- v1.1 (2026-11-08, backend): contract implemented in `supabase/`. Changes and clarifications:
  - §5 `create_booking`: new optional `p_guest_id` (staff books for a guest); `full_payment`/`deposit` computed on the server from `rooms.price` × hours and 50 %; `PAST_DATE` also for a start time already passed today; full error list.
  - §5 new `is_username_available(p_username)` for the sign-up form.
  - §5 `get_available_slots`: past dates return nothing, today drops started slots, fully booked rooms return no row, ordering stated.
  - §5 `cancel_booking`: staff may cancel `pending` or `approved`; another user's booking is `NOT_FOUND`.
  - §5 check-in/out: proof photo required and must be uploaded first (path format stated); check-out has no date restriction.
  - §5 generation: `p_week_start` normalised to its Monday; one session row per (class, date); students who joined later are skipped; service role may call.
  - §5 `dashboard_stats` field definitions; `my_stats` shape for staff/admin; HTTP shape of RPC errors; Postgres error codes listed.
  - §6 `admin-users`: response and error shape documented; new `update` action to change a user's email; delete refuses self-deletion and users who still have classes, bookings or teaching sessions.
  - §2 role guard also protects `id`; invariants "last admin" and "instructor with classes" added; helpers executable by `authenticated` only; internals in schema `private`.
  - §3 `instructor_attendance.room_id … on delete set null`; money `check (>= 0)`; named booking constraints; class-overlap trigger applies to staff writes too; `student_attendance` column guard; `v_revenue_monthly` is staff-only and never returns null sums.
  - §4 anon gets `42501` (not empty results) on tables it cannot read.
  - §7 exact `attendance-proofs` write window and allowed extensions; `site-assets` MIME list.
  - §9 minimum password length 8; local redirect URLs. §10 `DEMO_PASSWORD`, publishable key. §11 extra demo accounts, null image paths.
- v1.2 (2026-11-08, backend, product decisions):
  - §3/§5 bookings must start and end on the 30-minute grid (`HH:00`/`HH:30`): `INVALID_INPUT` from `create_booking` and from direct writes (trigger `check_booking_rules`, which replaces `check_booking_against_classes`; constraint `bookings_half_hour_grid` as backstop).
  - §5 `create_booking` with `p_guest_id` by staff now creates an **approved** booking; self-bookings stay `pending`.
  - §3 class timetable rules: no two classes overlap in the same room on the same weekday, and adding/editing a schedule — or moving a class to a room — may not overlap a future `pending`/`approved` booking (`SLOT_TAKEN`).
  - §0/§1/§3 no legacy data import (new app); import notes removed.
  - §7 Cloudinary backup mirror path `site-assets/legacy/…`. §6 CORS note.
  - §11 demo data: 5 instructors named after the legacy homepage teachers with their photos as avatars, 6 classes, Đỗ Linh's class photo; images uploaded by `scripts/demo-images.mjs`.
- v1.3 (2026-11-08, backend):
  - §3 new column `rooms.image_paths text[] not null default '{}'`; §7 room photos live at `site-assets/rooms/{room_id}/…`; §11 demo rooms get the bundled `room1-*` / `room2-*` photos.
  - §0/§1/§7 no Cloudinary backup will exist: the `site-assets/legacy/…` mirror and its docs are removed.
- v1.4 (2026-11-08, release):
  - §0/§1 everything moved into the `oops-dance-studio` monorepo with a fresh history: `frontend/` (was `oops-dance_fe/`), `supabase/`, `scripts/`, `docs/`. The legacy Django code is not in it.
  - §11 demo photos are committed as WebP in `scripts/demo-assets/` (cut-outs keep their transparency); avatars are now `avatars/{id}/avatar.webp`.
  - §6 `admin-users`: `DEMO_MODE` refuses `update`/`delete` on demo accounts (`403 FORBIDDEN: demo account`); CORS allow-list via `ALLOWED_ORIGINS`. The handler moved to `handler.ts` (unit-tested with `deno test`); `index.ts` only serves it.
  - §10/§11 public demo mode (frontend flags, locked demo accounts) and the 6-hourly `seed-demo.mjs --reset`.
- v1.5 (2026-11-08, release): §11 demo marker (`private.demo_instance`, service-role RPCs `is_demo_instance()` / `set_demo_instance(boolean)`); `--reset` only wipes a database that is marked as the demo.
- v1.6 (2026-11-09, backend): §3 new table `class_lessons` (one piece per class and month, public read, staff write); `classes.lesson` now mirrors the latest month through the `sync_class_lesson` trigger and is no longer written by clients. Existing lessons were moved to the month their class was created. §11 seeds use short song titles per month instead of long descriptions.
- v1.7 (2026-11-10, backend): payroll — §3 new admin-only tables `payroll_settings`, `class_pay_rates`, `staff_salaries`, `payroll_adjustments`, `payslips` and the `guard_finalized_adjustments` trigger; §4 RLS rows; §5 RPCs `payroll_month`, `payroll_finalize`, `payroll_reopen`, `payroll_set_paid`; §11 seeds a staff salary, two class rates, a few bonuses/deductions and last month finalized and paid.
- v1.8 (2026-11-11, backend): §3 `class_lessons.video_url` (end-of-month class video, YouTube links only) + partial index on months with a video; §11 last month's lessons carry real class videos; §6 `admin-users` delete also refuses users with payslips.
- v1.9 (2026-11-12, backend): tuition — §3 enums `tuition_status`, `tuition_renewal`, `payment_method`, tables `tuition_settings`, `tuition_invoices`, `bank_transfers` and the enrolment triggers; §4 RLS rows; §5 tuition RPCs and the admin finance report (`finance_monthly`, `finance_by_class`); §6 Edge Function `bank-webhook` (SePay); §8 job `tuition-cycle`; §11 tuition demo data. Existing enrolments are billed for the running month on deploy (a week to pay) and count as continuing, so the launch month never removes anyone; the automatic renewal starts with the next month.
- v1.10 (2026-11-13, backend): §3 `tuition_invoices.void_reason` gains `switched` + `switched_from`; tables `expenses`, `recurring_expenses`; §4 RLS rows; §5 `tuition_switch_class`, `expenses_run_recurring`, `finance_expenses`; `finance_monthly` adds expenses, costs and per-person movement (profit now subtracts expenses), `finance_by_class` adds `direct_costs`; §7 bucket `receipts`; §8 job `expenses-recurring`; §11 demo expenses and one class switch.
- v1.11 (2026-11-15, backend): class lifecycle (§3 `classes.starts_on/ended_on/end_reason/final_schedule`, §5 `class_end`, `class_reopen`, `classes_run_endings`, delete guard, generators and `list_public_classes` respect the run, tuition bills only months a class runs, `void_reason` `class_ended`); routines by sessions (§3 `class_lessons.starts_on/session_count`, unique per start day, §5 `lesson_progress`, `class_add_session` make-up sessions with `instructor_attendance.start_time/end_time/is_extra`, bookings and free slots respect them, `lessons_refresh`); §8 jobs `class-endings`, `lessons-refresh`; §11 demo classes.
- v1.19 (2026-11-17, backend): §3 `instructor_attendance.checkout_late`; §5 check-in window (15 minutes before → the end), late check-out (> end + 10 min), `session_edit_check`.
- v1.20 (2026-11-17, backend): extra tuition money — §3 table `tuition_extra_moves`; §4 RLS row; §5 `tuition_extra_list`, `tuition_move_extra`, `tuition_refund_extra`, and `tuition_undo_payment` reverses moves (refused after a refund).
- v1.21 (2026-11-17, backend): rented studios — §3 `venues`, `classes.venue_id`, `instructor_attendance.venue_id`, expense category `venue_rent` and `expenses.session_id`; §4 RLS row; §5 venue RPCs, `list_public_classes` / `my_session_changes` name the place; §8 job `venue-rent`; §11 `seed_demo_venues()` (the running demo classes are taught at Studio Baladi Vũ Thạnh and Studio Thỏ; the old premises' rent stops).
- v1.22 (2026-11-17, demo): §11 the demo is the studio's November timetable — five teachers (Đỗ Linh, Soleck, An Trinh, Vân Anh, Đức Anh), six running classes + two Newbie classes opening next month, six rented studios; `seed_demo_finance`, `seed_demo_tuition`, `seed_demo_classes`, `seed_demo_venues` replaced (migration `20261117001400_demo_november.sql`).
- v1.23 (2026-11-17, backend + frontend): website timetable looks and class levels — §3 `classes.level` (`newbie | basic | advanced`), table `site_settings` (`timetable_template` `poster` | `brush`, default `poster`), activity `settings · timetable_template`; §4 RLS row; §5 `site_set_timetable_template` (admins and staff), `list_public_classes` returns `level`; §11 `seed_demo_levels()`. Migration `20261117001500_timetable_templates.sql`. The admin Classes page's Timetable view picks the look; the class forms set the level.
- v1.43 (2026-11-29, backend + frontend): §5 `support_close` — the person ends their own conversation at any hour, whoever is helping (the chat's End chat); migration `20261117003700_support_close.sql`.
- v1.42 (2026-11-28, backend + frontend): the assistant in the support chat — §2 role `bot` (`private.ai_set_bot`); §3 `support_threads.ai_enabled`, events `handed_over`, `handed_over_later`, activity `support · handed_to_staff`; §5 `support_ai_reply` (the bot only), `support_status.assistant` / `thread.ai_enabled`, `support_inbox` gains `ai_enabled, ai_replied, handed_over`, the person may start and write at any hour while the assistant answers; §8 no `paused` note for those. Migrations `20261117003400_app_role_bot.sql`, `20261117003500_support_assistant.sql`. Frontend: §10 `VITE_AGENT_API_URL`; the chat asks the agent after each message while the assistant answers, shows "The assistant is replying…" and its hand-over notes; Inbox chips; the bot isn't on the People page.
- v1.41 (2026-11-26, frontend): §3 `support_messages.body` of an `ai` message is Markdown, shown formatted in the chat and the Inbox (`frontend/src/ui/chat-markdown`); previews show it as plain text. No migration.
- v1.40 (2026-11-25): §3 `knowledge_articles` (what staff write for the future assistant; slug, editor and times set by the server), activity `settings · knowledge_*`; §4 RLS row (staff and admins only). Migration `20261117003300_knowledge_articles.sql`. Staff write, preview and publish articles at `/admin/knowledge`. Example articles in `seed.sql` only (hosted projects get none); the public demo's reset leaves the table alone.
- v1.39 (2026-11-24): §3 `classes.max_students` (a full class takes nobody new: `guard_class_full`, `guard_class_max`); §5 `class_seats()` (public), `class_join_request` refuses a full class. Migration `20261117003200_class_capacity.sql`.
- v1.38 (2026-11-24): §3 `booking_series.day_times`; §5 a regular rental's weekdays can each have their own times (`p_day_times` on `booking_series_preview` / `booking_series_create`; the preview returns each day's `start` / `end`). Migration `20261117003110_series_weekday_times.sql`.
- v1.37 (2026-11-24): §3 `booking_series`, `booking_series_bills`, `bookings.series_id`, `bank_transfers.series_id` / `series_month`; §5 regular rentals — staff book a room every week for a while (per clashing day: another room, other times or skip), with a discount for the series, paid by month with one code per month (`booking_series_*`; `match_transfer` matches a month's code). Also `private.booking_for_caller` is null-safe for walk-ins (v1.35's migration). Migration `20261117003100_booking_series.sql`.
- v1.36 (2026-11-24): §3 `instructor_attendance.own_place`, `needs_place`; §5 `class_booking_clashes`, `class_move_room`, `class_place_sessions`, `class_free_rooms` — a class moves into a room booked on some of its days, those sessions go to another room that day or wait for one (a staff to-do); the room checks follow each session's own place; a weekly session's clash with a booking names it (`[booking 123]`). Migration `20261117003000_class_session_places.sql`.
- v1.35 (2026-11-24): §3 bookings for anyone — staff book for any account (the page offered students only) or for a walk-in with no account (`bookings.guest_id` nullable, `walk_in_name`, `walk_in_phone`, `bookings_who`); §5 `booking_staff_create(…, p_walk_in_name, p_walk_in_phone)`; `create_booking` unchanged for its callers (its checks and insert are `private.insert_booking`). Migration `20261117002900_walk_in_bookings.sql`.
- v1.34 (2026-11-23, demo): §11 the demo follows the studio's October posts — the advanced classes are "Choreo Cầu Giấy" and "Choreo Bà Triệu"; last month's courses are the real October ones with the right class videos (Trending, K-pop Dance); Girlstyle 1 opened on 13/10 and Choreo Cầu Giấy's October began on the 10th; the studios have their real addresses and Đê La Thành nhỏ is two buildings (Studio Thỏ at no. 204, Girlstyle 1 at no. 300). Migration `20261117002800_demo_october.sql` (`seed_demo_finance`, `seed_demo_venues`, `seed_demo_class_join_requests`).
- v1.33 (2026-11-21, backend + frontend): new students pay the full course — §3 `tuition_settings.prorate_late_join` defaults to `false` and is turned off (interim, until the studio sends its rules for new students; the admin toggle turns pro-rata back on). `bill_course` is unchanged: with it off a late joiner is billed the course price for all its sessions, with no note. The join dialog, "Add a student", approving a join request, the class's Tuition tab and the routine form read the setting and say which applies. Migration `20261117002600_full_fee_joins.sql`.
- v1.32 (2026-11-21, backend + frontend): asking to join a class — §3 enum `join_request_status`, table `class_join_requests` (one pending per class and student, at most 3 pending; approved when staff add the student directly, declined with 'The class has ended.' when the class ends), activity `students · join_requested / join_cancelled / join_approved / join_declined`; §4 RLS row; §5 `class_join_request`, `class_join_cancel`, `class_join_approve` (now / next course; billing and roll call from the `class_students` triggers), `class_join_decline`, with their errors; §11 `seed_demo_class_join_requests()`. Migration `20261117002500_class_join_requests.sql`.
- v1.31 (2026-11-21, backend + frontend): homepage banners — §3 `home_banners` (two posters, buttons with their spot and size per device, dates, order), activity `settings · banner_*`; §4 RLS row; §5 `home_banners_live` (anon), `home_banner_save`, `home_banner_set_enabled`, `home_banners_reorder`, `home_banner_delete`; §7 `site-assets/banners/`; §11 `seed_demo_home_banners()`. Migration `20261117002200_home_banners.sql`. The homepage hero becomes a carousel (studio slide + live banners); staff post banners at `/admin/banners` with a drag-and-drop preview (laptop, large screen, phone).
- v1.30 (2026-11-19, frontend): chat that feels live — §5 Support chat: the `support-typing-{thread_id}` broadcast ("… is typing" both ways) and read receipts from `staff_read_at` / `customer_read_at`. The bubble breathes while online, pops its badge and previews a reply next to it while closed; messages slide in, staff get an initial avatar, the countdown is a ring, closing celebrates; the invitation "Got a question? Chat with us live!" shows next to the bubble once per tab session (× hides it for a week). The Inbox shows the person typing and Sent / Seen.
- v1.29 (2026-11-17, backend + frontend): §5 `booking_simulate_transfer` pays at most what is left (a booking paid in full gets no second pretend transfer). Migration `20261117002100_booking_simulate_paid.sql`. The guest's pay dialogs (booking and tuition) read the booking / invoice again when they open; the bell reads what is owed again when opened and as soon as money comes in.
- v1.28 (2026-11-17, backend + frontend): chat — who is helping — §3 `support_threads.assigned_name`, event `joined` (taking, answering first, a hand-over), staff by first name only in what the person receives, `site_settings.support_reply_minutes` (default 5); §5 `support_status` returns `reply_minutes`, the thread's `waiting_since` and `assigned_name`; `seed_demo_support()` adds who joined. Migration `20261117002000_support_chat_joined.sql`. The bubble counts down to the usual answer time until someone joins ("Waiting for someone from the studio to join… 4:32", then "taking a little longer"), shows "Nam has joined the chat" and "Nam is helping you".
- v1.27 (2026-11-17, backend + frontend): chat with the studio — §3 `support_threads`, `support_messages`, chat hours on `site_settings` (08:00 / 21:45 / 22:00), activity area `support`; §4 RLS rows; §5 Support chat RPCs (`support_status` is open to anon), error codes `SUPPORT_CLOSED`, `RATE_LIMITED`; §7 bucket `support-images`; §8 job `support-run` (every 5 minutes); §11 `seed_demo_support()`. Migration `20261117001900_support_chat.sql`. The chat bubble (bottom right) for visitors, students, guests and instructors; the staff Inbox at `/admin/inbox`, its line in the to-do bell and its badge in the menu.
- v1.26 (2026-11-17, backend + frontend): rented studios' rooms and public names — §3 `venues.public_name` (visitors no longer read `venues.name`), `venue_rooms` (every venue has at least one; the rent lives on them), `classes.venue_room_id`, `instructor_attendance.venue_room_id`; §5 `venue_save` takes `p_public_name` and `p_rooms`, `venue_rooms_list()`, `session_set_venue_room()`, `list_public_classes` / `my_session_changes` give visitors and students the public name; a session's rent is its room's. Migration `20261117001800_venue_rooms.sql`, demo `seed_demo_venue_rooms()`. The class's money tab shows its money by day on a calendar; a day opens a dialog to change the session's room, edit or add that day's costs and see its tuition.
- v1.25 (2026-11-17, backend + frontend): sessions and roll calls follow changes made after the jobs ran — §8 "Catch-up between the jobs": a weekly session added / moved / removed, a class's first or last day changed, a student joining today. Migration `20261117001700_session_catch_up.sql`. The attendance Today card drops its "Create today's roll calls" / "Create this week's records" buttons and shows a "Create them" button only in the notice when something is missing.
- v1.24 (2026-11-17, backend + frontend): framing a class's pictures — §3 `classes.image_pos_x/_y` (which part of the image the website's class card shows), `classes.timetable_photo_path` and its frame `timetable_photo_x/_y/_zoom` (the class's own round photo on the poster timetable; null = the instructor's avatar); §5 `list_public_classes` returns all six; §7 `class-images` also holds the timetable photos; §11 the demo classes get their teachers' cut-outs. Migration `20261117001600_timetable_photos.sql`. The class page's Setup tab frames both with a live preview (the real Classes page card; the poster's round badge with its time).
- v1.18 (2026-11-17, backend): §3 an approved booking paid in full becomes `completed` (and holds its room ahead); `cancel_booking` / `studio_close_day` take completed bookings that haven't started.
- v1.17 (2026-11-17, backend): §3 `instructor_attendance.cancel_reason`, `makes_up`; §5 `session_cancel`, `session_move`, `studio_close_day`, `my_session_changes`; `generate_student_attendance` skips called-off weekly sessions.
- v1.16 (2026-11-17, backend): §3 booking cancellation / refund columns, `booking_settings` (the cancellation policy), revenue counts what is kept from cancelled bookings; §5 `cancel_booking` takes the refund (guests may cancel approved bookings ahead), `booking_cancel_quote`, `booking_refund`, `booking_set_refund`, `booking_set_refund_policy`.
- v1.15 (2026-11-17, backend): §3 `class_lessons.promo_*` (a routine's promo: uploaded clip or YouTube link); §5 `lesson_set_promo`; §7 bucket `class-promos`; §11 one demo promo.
- v1.14 (2026-11-17, backend): §3 `bookings.payment_code`, `bank_transfers.booking_id`; §5 booking payments (`booking_payments`, `booking_assign_transfer`, `booking_unassign_transfer`, `booking_simulate_transfer`, webhook matching of booking codes), `tuition_set_note`; §11 `seed_demo_booking_payments`. Migration `20261117000400` replaces `seed_demo_activity()` without a temporary table (db lint).
- v1.13 (2026-11-17, backend): §3 a cancelled class session frees its room (bookings, `get_available_slots`) and can't be reopened once booked; one routine at a time (trigger `routine_order`); `tuition_invoices.note_before_waive` (reopening a waived invoice drops the waive reason); new table `activity_log` + trigger on the studio tables, §4 admin-only read, §5 `activity_summary`, `activity_prune`, `seed_demo_activity`, `seed_demo_fit_routines`; §6 `admin-users` names the admin on account changes; §8 job `activity-prune`; §11 demo activity.
- v1.12 (2026-11-16, backend): tuition per course (§3, §5 `tuition_open_course`, renewal by sessions left, pro-rated late joins for new members, `tuition_settings.renewal_open_sessions/due_session/prorate_late_join`, `class_lessons.price`, invoices `lesson_id/lesson_title/sessions`); class switches between courses (`class_students.leaves_after`, future `joined_at`); recurring expense skips (`recurring_expense_skips`); OAuth sign-up names (§9).
