-- The person ends their own conversation (api-contract §5 Support chat; migration 20261117003700_support_close.sql):
--   * only its person, at any hour, whoever is helping; a 'closed' note, closed by the customer, logged
--   * a second call changes nothing; then a new question is a new conversation
-- Independent of the time of day: the hours are set inside the test.
begin;
create extension if not exists pgtap with schema extensions;
select plan(16);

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
create function tests.login_anon() returns void language plpgsql as $$
begin
  perform set_config('role', 'anon', true);
  perform set_config('request.jwt.claims', json_build_object('role', 'anon')::text, true);
end $$;
create function tests.hours(p_phase text) returns void language sql security definer as $$
  update public.site_settings
     set support_opens = '00:00', support_last_start = case p_phase when 'open' then '24:00'::time else '00:00'::time end,
         support_closes = case p_phase when 'open' then '24:00'::time else '00:00'::time end
   where id = 1;
$$;
create function tests.thread(p_id bigint) returns public.support_threads language sql stable security definer as $$
  select * from public.support_threads where id = p_id;
$$;
create function tests.latest(p_customer uuid) returns bigint language sql stable security definer as $$
  select max(id) from public.support_threads where customer_id = p_customer;
$$;
create function tests.events(p_thread bigint) returns text[] language sql stable security definer as $$
  select coalesce(array_agg(event order by id), '{}') from public.support_messages where thread_id = p_thread and event is not null;
$$;
create function tests.logs(p_thread bigint) returns text[] language sql stable security definer as $$
  select coalesce(array_agg(action || ':' || coalesce(meta ->> 'by', '') order by id), '{}') from public.activity_log
   where area = 'support' and entity = 'support_threads' and entity_id = p_thread::text;
$$;
grant usage on schema tests to anon, authenticated;
grant execute on all functions in schema tests to anon, authenticated;

select tests.create_user('00000000-0000-4000-b000-000000000371', 'close-staff@test.local', 'staff', 'Close Staff');
select tests.create_user('00000000-0000-4000-b000-000000000372', 'close-a@test.local', 'guest', 'Close Student A');
select tests.create_user('00000000-0000-4000-b000-000000000373', 'close-b@test.local', 'guest', 'Close Student B');

update private.ai_config set bot_user_id = null where id = 1;  -- the hours as without the assistant
select tests.hours('open');

-- A asks; staff take it and answer.
select tests.login_as('00000000-0000-4000-b000-000000000372');
select lives_ok($$ select public.support_start('tuition', 'My transfer is missing') $$, 'A asks');
select tests.login_as('00000000-0000-4000-b000-000000000371');
select lives_ok(format($$ select public.support_send(%s, 'Checking') $$, tests.latest('00000000-0000-4000-b000-000000000372')),
  'staff take it and answer');

-- Only its person ends it.
select throws_ok(format($$ select public.support_close(%s) $$, tests.latest('00000000-0000-4000-b000-000000000372')), 'P0001',
  'NOT_FOUND: no such conversation', 'staff do not end it this way (they ask whether it is sorted)');
select tests.login_as('00000000-0000-4000-b000-000000000373');
select throws_ok(format($$ select public.support_close(%s) $$, tests.latest('00000000-0000-4000-b000-000000000372')), 'P0001',
  'NOT_FOUND: no such conversation', 'nor does someone else');
select tests.login_anon();
select throws_ok(format($$ select public.support_close(%s) $$, tests.latest('00000000-0000-4000-b000-000000000372')), '42501', null,
  'nor a visitor');

-- At night, paused, while staff help: A ends it.
select tests.hours('closed');
select tests.login_as('00000000-0000-4000-b000-000000000372');
select throws_like(format($$ select public.support_send(%s, 'Hello?') $$, tests.latest('00000000-0000-4000-b000-000000000372')),
  'SUPPORT_CLOSED: %', 'at night the conversation is paused');
select is((public.support_close(tests.latest('00000000-0000-4000-b000-000000000372'))).status, 'closed', 'A ends it anyway');
select is((select closed_by || ' · ' || (waiting_since is null)::text || ' · ' || (closed_at is not null)::text
             from tests.thread(tests.latest('00000000-0000-4000-b000-000000000372'))),
  'customer · true · true', 'closed by the customer, nobody waiting');
select is(tests.events(tests.latest('00000000-0000-4000-b000-000000000372')), array['joined', 'closed'],
  'a note says they closed it');
select is(tests.logs(tests.latest('00000000-0000-4000-b000-000000000372')), array['claimed:', 'closed:customer'],
  'logged as closed by the customer');
select is((public.support_close(tests.latest('00000000-0000-4000-b000-000000000372'))).status, 'closed', 'ending it again');
select is(tests.events(tests.latest('00000000-0000-4000-b000-000000000372')), array['joined', 'closed'], 'changes nothing');
select is((public.support_status() -> 'thread'), 'null'::jsonb, 'A has no open conversation any more');

-- A new question is a new conversation (during the hours, as before).
select tests.hours('open');
select is((public.support_start('booking', 'A new question')).status, 'open', 'A asks something new');
select is((select count(*) from public.support_threads where customer_id = '00000000-0000-4000-b000-000000000372'), 2::bigint,
  'as a second conversation');

select tests.login_as('00000000-0000-4000-b000-000000000371');
select ok((select bool_or(i.closed_by = 'customer') from public.support_inbox('closed') i
            where i.customer_id = '00000000-0000-4000-b000-000000000372'), 'staff read it under Closed');

select * from finish();
rollback;
