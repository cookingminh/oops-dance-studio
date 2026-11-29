-- The assistant in the chat (api-contract §3 / §5 Support chat; migrations 20261117003400_app_role_bot.sql and
-- 20261117003500_support_assistant.sql):
--   * the bot: role 'bot', set up in the SQL editor only; it has no other rights (it can't even start a chat)
--   * only the bot writes 'ai' messages, through support_ai_reply; stale and duplicate replies are skipped
--   * a hand-over switches the assistant off, puts the conversation first in the Inbox, notes it and logs it
--   * staff taking it or writing in it switch the assistant off
--   * while the assistant answers, a person may start and write at any hour; staff-handled chats keep the hours
--   * without a bot, the hours are as before
-- Independent of the time of day: the hours are set inside the test, and the job gets the transaction's time.
begin;
create extension if not exists pgtap with schema extensions;
select plan(72);

create schema tests;
create function tests.create_user(p_id uuid, p_email text, p_role public.app_role, p_name text)
returns uuid language plpgsql as $$
begin
  insert into auth.users (id, instance_id, aud, role, email, raw_user_meta_data, raw_app_meta_data, created_at, updated_at)
  values (p_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', p_email,
          jsonb_build_object('full_name', p_name), '{}'::jsonb, now(), now());
  if p_role <> 'guest' then
    update public.profiles set role = p_role where id = p_id;
  end if;
  return p_id;
end $$;
create function tests.login_as(p_uid uuid) returns void language plpgsql as $$
begin
  perform set_config('role', 'authenticated', true);
  perform set_config('request.jwt.claims', json_build_object('sub', p_uid, 'role', 'authenticated')::text, true);
end $$;
create function tests.logout() returns void language plpgsql as $$
begin
  perform set_config('role', 'postgres', true);
  perform set_config('request.jwt.claims', '', true);
end $$;
-- 'open' or 'closed' all day long.
create function tests.hours(p_phase text) returns void language sql security definer as $$
  update public.site_settings
     set support_opens = '00:00', support_last_start = case p_phase when 'open' then '24:00'::time else '00:00'::time end,
         support_closes = case p_phase when 'open' then '24:00'::time else '00:00'::time end
   where id = 1;
$$;
create function tests.thread(p_id bigint) returns public.support_threads language sql stable security definer as $$
  select * from public.support_threads where id = p_id;
$$;
create function tests.open_thread(p_customer uuid) returns bigint language sql stable security definer as $$
  select id from public.support_threads where customer_id = p_customer and status <> 'closed';
$$;
-- The person's newest message: what the assistant answers.
create function tests.asked(p_customer uuid) returns bigint language sql stable security definer as $$
  select max(m.id) from public.support_messages m
   where m.thread_id = (select id from public.support_threads where customer_id = p_customer and status <> 'closed')
     and m.sender_kind = 'customer';
$$;
-- The one before it (the person wrote again since).
create function tests.asked_before(p_customer uuid) returns bigint language sql stable security definer as $$
  select m.id from public.support_messages m
   where m.thread_id = (select id from public.support_threads where customer_id = p_customer and status <> 'closed')
     and m.sender_kind = 'customer'
   order by m.id desc offset 1 limit 1;
$$;
-- Their latest conversation, closed or not, and its newest message from them.
create function tests.latest_thread(p_customer uuid) returns bigint language sql stable security definer as $$
  select max(id) from public.support_threads where customer_id = p_customer;
$$;
create function tests.last_asked(p_thread bigint) returns bigint language sql stable security definer as $$
  select max(id) from public.support_messages where thread_id = p_thread and sender_kind = 'customer';
$$;
-- Everything happens in one transaction (now() doesn't move): age what the person has read.
create function tests.read_a_minute_ago(p_thread bigint) returns void language sql security definer as $$
  update public.support_threads set customer_read_at = now() - interval '1 minute' where id = p_thread;
$$;
-- What the tests read past RLS (the bot itself reads neither messages nor the Activity page).
create function tests.ai_message(p_thread bigint) returns text language sql stable security definer as $$
  select sender_name || ' · ' || body from public.support_messages where thread_id = p_thread and sender_kind = 'ai' order by id limit 1;
$$;
create function tests.log_of(p_action text, p_thread bigint) returns jsonb language sql stable security definer as $$
  select jsonb_build_object('actor', actor_role::text || ' · ' || actor_name, 'meta', meta) from public.activity_log
   where area = 'support' and action = p_action and entity_id = p_thread::text;
$$;
create function tests.ai_count(p_thread bigint) returns bigint language sql stable security definer as $$
  select count(*) from public.support_messages where thread_id = p_thread and sender_kind = 'ai';
$$;
create function tests.events(p_thread bigint) returns text[] language sql stable security definer as $$
  select coalesce(array_agg(event order by id), '{}') from public.support_messages where thread_id = p_thread and event is not null;
$$;
create function tests.logs(p_thread bigint) returns text[] language sql stable security definer as $$
  select coalesce(array_agg(action order by id), '{}') from public.activity_log
   where area = 'support' and entity = 'support_threads' and entity_id = p_thread::text;
$$;
create function tests.inbox_row(p_tab text, p_thread bigint) returns jsonb language sql stable as $$
  select to_jsonb(i) from public.support_inbox(p_tab) i where i.id = p_thread;
$$;
grant usage on schema tests to anon, authenticated;
grant execute on all functions in schema tests to anon, authenticated;

-- staff, admin, the bot, and five people asking: A (hand-over), B (staff take it), T (instructor, staff write),
-- N (at night), E (the assistant at night).
select tests.create_user('00000000-0000-4000-b000-000000000361', 'ai-staff@test.local', 'staff', 'Ai Staff');
select tests.create_user('00000000-0000-4000-b000-000000000362', 'ai-admin@test.local', 'admin', 'Ai Admin');
select tests.create_user('00000000-0000-4000-b000-000000000365', 'ai-bot@test.local', 'guest', 'Trợ lý Oops');
select tests.create_user('00000000-0000-4000-b000-000000000363', 'ai-a@test.local', 'guest', 'Ai Student A');
select tests.create_user('00000000-0000-4000-b000-000000000364', 'ai-b@test.local', 'guest', 'Ai Student B');
select tests.create_user('00000000-0000-4000-b000-000000000366', 'ai-teacher@test.local', 'instructor', 'Ai Teacher');
select tests.create_user('00000000-0000-4000-b000-000000000367', 'ai-night@test.local', 'guest', 'Ai Night');
select tests.create_user('00000000-0000-4000-b000-000000000368', 'ai-evening@test.local', 'guest', 'Ai Evening');

update private.ai_config set bot_user_id = null where id = 1;  -- (a used database may have one)
select tests.hours('open');

-- ---------------------------------------------------------------------------
-- The bot
-- ---------------------------------------------------------------------------
select ok('bot' = any (enum_range(null::public.app_role)::text[]), 'the assistant has a role of its own');
select is((public.support_status() ->> 'assistant'), 'false', 'no bot set up: no assistant');
select throws_ok($$ select private.ai_set_bot('00000000-0000-4000-b000-000000000361') $$, 'P0001',
  'INVALID_INPUT: the assistant needs an account of its own, not an instructor''s or staff''s', 'a staff account is not the bot');
select lives_ok($$ select private.ai_set_bot('00000000-0000-4000-b000-000000000365') $$, 'the bot is set up in the SQL editor');
select is((select role::text from public.profiles where id = '00000000-0000-4000-b000-000000000365'), 'bot', 'and gets the role bot');
select is((public.support_status() ->> 'assistant'), 'true', 'the chat knows the assistant answers');

select tests.login_as('00000000-0000-4000-b000-000000000362');
select throws_ok($$ select private.ai_set_bot('00000000-0000-4000-b000-000000000364') $$, '42501', null,
  'an admin cannot set the bot up from the app');
select throws_ok($$ update public.profiles set role = 'guest' where id = '00000000-0000-4000-b000-000000000365' $$, 'P0001',
  'FORBIDDEN: the assistant''s account is set up in the SQL editor', 'nor take its role away');
select throws_ok($$ update public.profiles set role = 'bot' where id = '00000000-0000-4000-b000-000000000364' $$, 'P0001',
  'FORBIDDEN: the assistant''s account is set up in the SQL editor', 'nor make someone a bot');

select tests.login_as('00000000-0000-4000-b000-000000000365');
select throws_ok($$ select public.support_start('booking', 'hi') $$, 'P0001',
  'FORBIDDEN: students, guests and instructors start a conversation; staff answer from the Inbox', 'the bot cannot start a chat');
select throws_ok($$ select public.support_inbox('waiting') $$, 'P0001', 'FORBIDDEN: only admins and staff read the Inbox',
  'nor read the Inbox');

-- ---------------------------------------------------------------------------
-- Only the bot replies as the assistant
-- ---------------------------------------------------------------------------
select tests.login_as('00000000-0000-4000-b000-000000000363');
select is((public.support_start('booking', 'Is room A free tonight?')).ai_enabled, true, 'a new chat: the assistant answers it');
select is((public.support_status() -> 'thread' ->> 'ai_enabled'), 'true', 'the bubble knows');
select throws_ok(format($$ select public.support_ai_reply(%s, %s, 'I am the assistant') $$,
  tests.open_thread('00000000-0000-4000-b000-000000000363'), tests.asked('00000000-0000-4000-b000-000000000363')), 'P0001',
  'FORBIDDEN: only the assistant''s account answers as the assistant', 'the person cannot reply as the assistant');
select throws_ok(format($$ insert into public.support_messages (thread_id, sender_kind, body) values (%s, 'ai', 'fake') $$,
  tests.open_thread('00000000-0000-4000-b000-000000000363')), '42501', null, 'nor write an ai message directly');

select tests.login_as('00000000-0000-4000-b000-000000000361');
select throws_ok(format($$ select public.support_ai_reply(%s, %s, 'Staff pretending') $$,
  tests.open_thread('00000000-0000-4000-b000-000000000363'), tests.asked('00000000-0000-4000-b000-000000000363')), 'P0001',
  'FORBIDDEN: only the assistant''s account answers as the assistant', 'nor can staff');

select tests.login_as('00000000-0000-4000-b000-000000000365');
select is((select count(*) from public.support_threads), 0::bigint, 'the bot reads no conversation directly');
select throws_ok(format($$ select public.support_ai_reply(%s, %s, '   ') $$,
  tests.open_thread('00000000-0000-4000-b000-000000000363'), tests.asked('00000000-0000-4000-b000-000000000363')), 'P0001',
  'INVALID_INPUT: write a reply', 'a reply has words');
select is(public.support_ai_reply(tests.open_thread('00000000-0000-4000-b000-000000000363'),
  tests.asked('00000000-0000-4000-b000-000000000363'), 'Room A is free from **19:00**.'), 'replied', 'the bot answers');
select is(tests.ai_message(tests.open_thread('00000000-0000-4000-b000-000000000363')),
  'Trợ lý Oops · Room A is free from **19:00**.', 'as Trợ lý Oops, the text as given');
select ok((tests.thread(tests.open_thread('00000000-0000-4000-b000-000000000363'))).waiting_since is null,
  'the person is not waiting any more');
select is(public.support_ai_reply(tests.open_thread('00000000-0000-4000-b000-000000000363'),
  tests.asked('00000000-0000-4000-b000-000000000363'), 'Room A is free from 19:00.'), 'skipped', 'the same reply twice: skipped');
select is(tests.ai_count(tests.open_thread('00000000-0000-4000-b000-000000000363')), 1::bigint, 'one reply only');
select is(public.support_ai_reply(tests.open_thread('00000000-0000-4000-b000-000000000363'), null, 'Hello?'), 'skipped',
  'a reply to nothing: skipped');

select tests.login_as('00000000-0000-4000-b000-000000000363');
select tests.read_a_minute_ago(tests.open_thread('00000000-0000-4000-b000-000000000363'));
select is((public.support_status() ->> 'unread')::int, 1, 'the person has the reply to read');
select lives_ok(format($$ select public.support_send(%s, 'And Saturday?') $$, tests.open_thread('00000000-0000-4000-b000-000000000363')),
  'the person writes again');
select ok((tests.thread(tests.open_thread('00000000-0000-4000-b000-000000000363'))).waiting_since is not null, 'and waits again');

select tests.login_as('00000000-0000-4000-b000-000000000365');
select is(public.support_ai_reply(tests.open_thread('00000000-0000-4000-b000-000000000363'), tests.asked_before('00000000-0000-4000-b000-000000000363'),
  'Room A is free from 19:00.'), 'skipped', 'a reply to an older message (the person wrote since): skipped');
select is(public.support_ai_reply(tests.open_thread('00000000-0000-4000-b000-000000000363'),
  tests.asked('00000000-0000-4000-b000-000000000363'), 'Saturday is free all day.'), 'replied', 'the reply to the newest one is written');

-- ---------------------------------------------------------------------------
-- Handing over
-- ---------------------------------------------------------------------------
select tests.login_as('00000000-0000-4000-b000-000000000363');
select lives_ok(format($$ select public.support_send(%s, 'Can a person change my booking?') $$,
  tests.open_thread('00000000-0000-4000-b000-000000000363')), 'the person asks for someone');

select tests.login_as('00000000-0000-4000-b000-000000000365');
select is(public.support_ai_reply(tests.open_thread('00000000-0000-4000-b000-000000000363'),
  tests.asked('00000000-0000-4000-b000-000000000363'), 'I''ll pass you to the team.', true), 'handed_over', 'the bot hands it over');
select is((tests.thread(tests.open_thread('00000000-0000-4000-b000-000000000363'))).ai_enabled, false, 'the assistant is off for it');
select ok((tests.thread(tests.open_thread('00000000-0000-4000-b000-000000000363'))).waiting_since is not null,
  'the person waits for staff');
select is(tests.events(tests.open_thread('00000000-0000-4000-b000-000000000363')), array['handed_over'],
  'a note says staff take it from here');
select is(tests.logs(tests.open_thread('00000000-0000-4000-b000-000000000363')), array['handed_to_staff'], 'on the Activity page');
select is(tests.log_of('handed_to_staff', tests.open_thread('00000000-0000-4000-b000-000000000363')) ->> 'actor',
  'bot · Trợ lý Oops', 'by the assistant');

select tests.login_as('00000000-0000-4000-b000-000000000363');
select lives_ok(format($$ select public.support_send(%s, 'Thanks, waiting') $$, tests.open_thread('00000000-0000-4000-b000-000000000363')),
  'the person writes on');
select tests.login_as('00000000-0000-4000-b000-000000000365');
select is(public.support_ai_reply(tests.open_thread('00000000-0000-4000-b000-000000000363'),
  tests.asked('00000000-0000-4000-b000-000000000363'), 'More from me'), 'skipped', 'the assistant stays silent after a hand-over');

select tests.login_as('00000000-0000-4000-b000-000000000361');
select is(tests.inbox_row('waiting', tests.open_thread('00000000-0000-4000-b000-000000000363'))
            - array['id', 'customer_id', 'customer_name', 'customer_role', 'customer_avatar', 'category', 'status', 'assigned_to',
                    'assigned_name', 'waiting_since', 'last_message_at', 'created_at', 'closed_at', 'closed_by', 'opened_from',
                    'unread', 'last_sender_kind', 'last_has_image'],
  jsonb_build_object('last_body', 'Thanks, waiting', 'last_event', null, 'ai_enabled', false, 'ai_replied', true, 'handed_over', true),
  'the Inbox has it under Waiting: answered by the assistant, handed over');

-- ---------------------------------------------------------------------------
-- Staff take over
-- ---------------------------------------------------------------------------
select tests.login_as('00000000-0000-4000-b000-000000000364');
select lives_ok($$ select public.support_start('classes', 'Which class for a beginner?') $$, 'B asks');
select tests.login_as('00000000-0000-4000-b000-000000000365');
select is(public.support_ai_reply(tests.open_thread('00000000-0000-4000-b000-000000000364'),
  tests.asked('00000000-0000-4000-b000-000000000364'), 'K-pop Dance Basic.'), 'replied', 'the assistant answers B');
select tests.login_as('00000000-0000-4000-b000-000000000361');
select is(tests.inbox_row('answered', tests.open_thread('00000000-0000-4000-b000-000000000364')) -> 'ai_replied', 'true'::jsonb,
  'the Inbox shows the assistant answered');
select is((public.support_claim(tests.open_thread('00000000-0000-4000-b000-000000000364'))).ai_enabled, false,
  'staff take it: the assistant is off');
select tests.login_as('00000000-0000-4000-b000-000000000364');
select lives_ok(format($$ select public.support_send(%s, 'When does it start?') $$, tests.open_thread('00000000-0000-4000-b000-000000000364')),
  'B writes on');
select tests.login_as('00000000-0000-4000-b000-000000000365');
select is(public.support_ai_reply(tests.open_thread('00000000-0000-4000-b000-000000000364'),
  tests.asked('00000000-0000-4000-b000-000000000364'), 'Monday.'), 'skipped', 'and stays silent');

select tests.login_as('00000000-0000-4000-b000-000000000366');
select lives_ok($$ select public.support_start('payroll', 'A session is missing on my payslip') $$, 'an instructor asks');
select tests.login_as('00000000-0000-4000-b000-000000000361');
select lives_ok(format($$ select public.support_send(%s, 'Let me look') $$, tests.open_thread('00000000-0000-4000-b000-000000000366')),
  'staff answer');
select is((tests.thread(tests.open_thread('00000000-0000-4000-b000-000000000366'))).ai_enabled, false,
  'a staff message switches the assistant off');

-- ---------------------------------------------------------------------------
-- Hours: the assistant answers at night; staff-handled chats keep the hours
-- ---------------------------------------------------------------------------
select tests.hours('closed');
select tests.login_as('00000000-0000-4000-b000-000000000367');
select is((public.support_status() ->> 'phase') || ' · ' || (public.support_status() ->> 'assistant'), 'closed · true',
  'at night, with the assistant');
select lives_ok($$ select public.support_start('booking', 'Late question') $$, 'a person starts a chat at night');
select lives_ok(format($$ select public.support_send(%s, 'And one more') $$, tests.open_thread('00000000-0000-4000-b000-000000000367')),
  'and writes in it');

select tests.login_as('00000000-0000-4000-b000-000000000363');
select throws_like(format($$ select public.support_send(%s, 'Anyone?') $$, tests.open_thread('00000000-0000-4000-b000-000000000363')),
  'SUPPORT_CLOSED: the studio answers from%', 'a chat handed to staff waits for the morning');
select tests.login_as('00000000-0000-4000-b000-000000000361');
select throws_like(format($$ select public.support_send(%s, 'Night shift') $$, tests.open_thread('00000000-0000-4000-b000-000000000367')),
  'SUPPORT_CLOSED: the studio answers from%', 'staff keep the hours');

select tests.login_as('00000000-0000-4000-b000-000000000365');
select is(public.support_ai_reply(tests.open_thread('00000000-0000-4000-b000-000000000367'),
  tests.asked('00000000-0000-4000-b000-000000000367'), 'Staff will help you in the morning.', true), 'handed_over',
  'the assistant hands it over at night');
select is(tests.events(tests.open_thread('00000000-0000-4000-b000-000000000367')), array['handed_over_later'],
  'the note says staff carry on when the studio opens');
select is(tests.log_of('handed_to_staff', tests.open_thread('00000000-0000-4000-b000-000000000367')) -> 'meta' ->> 'after_hours',
  'true', 'logged as after hours');

select tests.login_as('00000000-0000-4000-b000-000000000368');
select lives_ok($$ select public.support_start('classes', 'What should I wear?') $$, 'another person asks at night');
select tests.login_as('00000000-0000-4000-b000-000000000365');
select is(public.support_ai_reply(tests.open_thread('00000000-0000-4000-b000-000000000368'),
  tests.asked('00000000-0000-4000-b000-000000000368'), 'Comfortable clothes and clean shoes.'), 'replied', 'the assistant answers');

-- The night job: notes for the chats staff handle, none for the one the assistant answers.
select tests.logout();
select ok((public.support_run(now()) ->> 'paused')::int >= 2, 'the night job runs');
select ok('paused' = any (tests.events(tests.open_thread('00000000-0000-4000-b000-000000000363'))), 'a staff chat gets its night note');
select ok(not ('paused' = any (tests.events(tests.open_thread('00000000-0000-4000-b000-000000000368')))),
  'the assistant''s chat does not');

-- ---------------------------------------------------------------------------
-- No bot: the hours as before
-- ---------------------------------------------------------------------------
select tests.logout();
select private.ai_set_bot(null);
select tests.login_as('00000000-0000-4000-b000-000000000368');
select is((public.support_status() ->> 'assistant'), 'false', 'the assistant switched off');
select throws_like(format($$ select public.support_send(%s, 'Still there?') $$, tests.open_thread('00000000-0000-4000-b000-000000000368')),
  'SUPPORT_CLOSED: the studio answers from%', 'at night nobody writes again');

-- A conversation closed meanwhile: nothing more from the assistant.
select tests.logout();
select private.ai_set_bot('00000000-0000-4000-b000-000000000365');
update public.support_threads set status = 'closed', closed_at = now(), closed_by = 'system'
 where id = tests.latest_thread('00000000-0000-4000-b000-000000000368');
select tests.login_as('00000000-0000-4000-b000-000000000365');
select is(public.support_ai_reply(tests.latest_thread('00000000-0000-4000-b000-000000000368'),
  tests.last_asked(tests.latest_thread('00000000-0000-4000-b000-000000000368')), 'Hello?'), 'skipped', 'a closed chat: skipped');

-- ---------------------------------------------------------------------------
-- The account in one step (migration 20261117003600): private.ai_create_bot in the SQL editor
-- ---------------------------------------------------------------------------
select tests.login_as('00000000-0000-4000-b000-000000000362');
select throws_ok($$ select private.ai_create_bot('ai-new-bot@test.local', 'a long enough password') $$, '42501', null,
  'an admin cannot make the bot from the app');
select tests.logout();
select throws_ok($$ select private.ai_create_bot('ai-new-bot@test.local', 'short') $$, 'P0001',
  'INVALID_INPUT: a password of at least 12 characters', 'the bot needs a real password');
select throws_ok($$ select private.ai_create_bot('not an email', 'a long enough password') $$, 'P0001',
  'INVALID_INPUT: an email for the assistant''s account', 'and an email');
select throws_like($$ select private.ai_create_bot('AI-A@test.local', 'a long enough password') $$,
  'INVALID_STATE: ai-a@test.local already has an account%', 'someone''s account is never taken over');
create temp table new_bot as select private.ai_create_bot(' AI-New-Bot@test.local ', 'a long enough password') as id;
select is((select role::text || ' · ' || full_name || ' · ' || email from public.profiles where id = (select id from new_bot)),
  'bot · Trợ lý Oops · ai-new-bot@test.local', 'one call makes the account, as the bot');
select is(private.ai_bot(), (select id from new_bot), 'and switches the assistant on with it');
select ok((select u.email_confirmed_at is not null and u.encrypted_password = extensions.crypt('a long enough password', u.encrypted_password)
             from auth.users u where u.id = (select id from new_bot)), 'it signs in with that password (confirmed)');
select is((select provider || ' · ' || (identity_data ->> 'email') from auth.identities where user_id = (select id from new_bot)),
  'email · ai-new-bot@test.local', 'by email');

select * from finish();
rollback;
