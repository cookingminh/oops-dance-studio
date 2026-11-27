-- The assistant in the chat with the studio (agent/docs/chat-integration.md; api-contract §3 / §5 Support chat).
--
-- The assistant answers first, at any hour. Staff take over when the person asks for someone, when the assistant
-- hands the conversation over, or when staff join it; from then on the assistant stays silent in it.
--   * The app sends the conversation to the agent (AWS) after each message the person writes; the agent reads it with
--     the person's own token (RLS) and answers through support_ai_reply, signed in as the bot: the one profile with
--     role 'bot' (migration 20261117003400) named in private.ai_config. Nobody else can write an 'ai' message, and no
--     secret (service-role) key is involved.
--   * support_threads.ai_enabled: whether the assistant answers this conversation (new ones: yes). Staff taking it in
--     any way (Take it, answering first, asking to close, handing it on) or writing in it switches it off, and so
--     does the assistant handing it over. Conversations from before the assistant start switched off.
--   * Hours: while a bot is set up, the assistant answers outside the studio's hours too, so a person may start a
--     conversation and write in it at any hour while the assistant is on for it. Conversations staff handle keep the
--     hours as they were (paused at night, the night note at closing time). No bot set up: everything as before.
--   * Handing over: a system note ('handed_over'; 'handed_over_later' when the studio is closed, worded "staff carry
--     on from <opening time>"), the conversation goes to the top of the Inbox's Waiting tab, and the Activity page
--     notes it (area 'support', action handed_to_staff, the bot as the actor).
--   * The Inbox tells which conversations the assistant answered and which it handed over.

-- -----------------------------------------------------------------------------
-- The bot
-- -----------------------------------------------------------------------------
create table private.ai_config (
  id          smallint primary key default 1 check (id = 1),
  bot_user_id uuid references public.profiles (id) on delete set null
);
insert into private.ai_config (id) values (1);
revoke all on private.ai_config from public, anon, authenticated;

-- The assistant's account while one is set up, else null (no assistant: the chat keeps the studio's hours).
create function private.ai_bot()
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  return (select c.bot_user_id
            from private.ai_config c
            join public.profiles p on p.id = c.bot_user_id and p.role = 'bot'
           where c.id = 1);
end;
$$;

-- Set up by hand, in the SQL editor (a service context):  select private.ai_set_bot('<the bot''s auth user id>');
-- The bot is an account of its own, made for this (a guest with nothing else), and gets role 'bot'. null switches
-- the assistant off; the former bot keeps its role (it can't do anything with it).
create function private.ai_set_bot(p_user uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if not private.is_service_context() then
    raise exception 'FORBIDDEN: the assistant''s account is set up in the SQL editor';
  end if;
  if p_user is not null then
    if not exists (select 1 from public.profiles p where p.id = p_user and p.role in ('guest', 'bot')) then
      raise exception 'INVALID_INPUT: the assistant needs an account of its own, not an instructor''s or staff''s';
    end if;
    update public.profiles set role = 'bot' where id = p_user and role <> 'bot';
  end if;
  update private.ai_config set bot_user_id = p_user where id = 1;
end;
$$;

-- Only the SQL editor gives or takes away the role 'bot' (an admin can't, from the app).
create or replace function private.guard_profile_changes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.id is distinct from old.id then
    raise exception 'FORBIDDEN: profile id cannot change';
  end if;

  if (new.role is distinct from old.role or new.email is distinct from old.email)
     and not (private.is_service_context() or public.is_admin())
  then
    raise exception 'FORBIDDEN: only an admin can change role or email';
  end if;

  if new.role is distinct from old.role then
    if (old.role = 'bot' or new.role = 'bot') and not private.is_service_context() then
      raise exception 'FORBIDDEN: the assistant''s account is set up in the SQL editor';
    end if;

    if old.role = 'admin' and not exists (
      select 1 from public.profiles p where p.role = 'admin' and p.id <> old.id
    ) then
      raise exception 'INVALID_STATE: cannot demote the last admin';
    end if;

    if old.role = 'instructor' and exists (
      select 1 from public.classes c where c.instructor_id = old.id
    ) then
      raise exception 'INVALID_STATE: instructor still teaches classes; reassign them first';
    end if;
  end if;

  return new;
end;
$$;

-- -----------------------------------------------------------------------------
-- Conversations
-- -----------------------------------------------------------------------------
alter table public.support_threads add column ai_enabled boolean not null default true;
update public.support_threads set ai_enabled = false where true;  -- from before the assistant

alter table public.support_messages
  drop constraint support_messages_event_check,
  add constraint support_messages_event_check
    check (event in ('close_asked', 'kept_open', 'closed', 'auto_closed', 'paused', 'joined',
                     'handed_over', 'handed_over_later'));

-- Whether the assistant answers this conversation now: on for it, nobody from the studio has it, a bot is set up.
create function private.ai_answers(p_thread public.support_threads)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_thread.ai_enabled and p_thread.assigned_to is null and p_thread.status <> 'closed'
         and private.ai_bot() is not null;
$$;

-- Staff take it: the assistant stops answering.
create or replace function private.support_assign(p_thread bigint, p_staff uuid)
returns public.support_threads
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  t public.support_threads;
begin
  perform private.support_note(p_thread, 'joined', p_staff);
  update public.support_threads
     set assigned_to = p_staff, assigned_name = private.first_name(p_staff), ai_enabled = false
   where id = p_thread
  returning * into t;
  return t;
end;
$$;

-- Everyone: as before, plus whether the assistant answers (`assistant`) and, for the open conversation,
-- whether it is on for it (`ai_enabled`).
create or replace function public.support_status()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
           'phase',         private.support_phase(now()),
           'opens',         to_char(s.support_opens, 'HH24:MI'),
           'last_start',    to_char(s.support_last_start, 'HH24:MI'),
           'closes',        to_char(s.support_closes, 'HH24:MI'),
           'reply_minutes', s.support_reply_minutes,
           'assistant',     private.ai_bot() is not null,
           'now',           now(),
           'thread',        (select jsonb_build_object('id', t.id, 'status', t.status, 'category', t.category,
                                                       'waiting_since', t.waiting_since, 'assigned_name', t.assigned_name,
                                                       'ai_enabled', t.ai_enabled)
                               from public.support_threads t
                              where t.customer_id = auth.uid() and t.status <> 'closed'),
           'unread',        case when auth.uid() is not null then
                              (select coalesce(sum(private.support_unread_for_customer(t.id, t.customer_read_at)), 0)::integer
                                 from public.support_threads t where t.customer_id = auth.uid())
                            end)
    from public.site_settings s where s.id = 1;
$$;

-- Ask a question: as before, at any hour while the assistant answers (else only during 'open' hours).
create or replace function public.support_start(p_category text, p_body text, p_image_path text default null, p_opened_from text default null)
returns public.support_threads
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_role public.app_role := public.current_app_role();
  v_body text := private.support_body(p_body);
  t public.support_threads;
begin
  if v_uid is null or v_role is null or v_role not in ('guest', 'instructor') then
    raise exception 'FORBIDDEN: students, guests and instructors start a conversation; staff answer from the Inbox';
  end if;
  if private.support_phase(now()) <> 'open' and private.ai_bot() is null then
    raise exception 'SUPPORT_CLOSED: %', private.support_hours_text('start');
  end if;
  if p_category is null or not (p_category = any (private.support_categories(v_role))) then
    raise exception 'INVALID_INPUT: pick a topic for the question';
  end if;
  if v_body is null then
    raise exception 'INVALID_INPUT: write your question';
  end if;
  perform private.support_rate_check(v_uid);
  if exists (select 1 from public.support_threads x where x.customer_id = v_uid and x.status <> 'closed') then
    raise exception 'INVALID_STATE: you already have an open conversation';
  end if;

  insert into public.support_threads (customer_id, category, opened_from, waiting_since)
  values (v_uid, p_category, left(nullif(btrim(p_opened_from), ''), 200), now())
  returning * into t;
  insert into public.support_messages (thread_id, sender_kind, sender_id, sender_name, body, image_path)
  values (t.id, 'customer', v_uid, private.person_name(v_uid), v_body, private.support_image(v_uid, p_image_path));
  return t;
end;
$$;

-- Write in a conversation: as before; the person also at night while the assistant answers it; staff writing
-- switches the assistant off.
create or replace function public.support_send(p_thread bigint, p_body text, p_image_path text default null)
returns public.support_messages
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_body text := private.support_body(p_body);
  t public.support_threads;
  m public.support_messages;
  v_customer boolean;
begin
  select * into t from public.support_threads where id = p_thread for update;
  if not found or v_uid is null or not (t.customer_id = v_uid or public.is_staff()) then
    raise exception 'NOT_FOUND: no such conversation';
  end if;
  v_customer := t.customer_id = v_uid;
  if t.status = 'closed' then
    raise exception 'INVALID_STATE: this conversation is closed; ask a new question';
  end if;
  if private.support_phase(now()) = 'closed' and not (v_customer and private.ai_answers(t)) then
    raise exception 'SUPPORT_CLOSED: %', private.support_hours_text('answer');
  end if;
  if v_body is null and p_image_path is null then
    raise exception 'INVALID_INPUT: write a message';
  end if;

  if v_customer then
    perform private.support_rate_check(v_uid);
    if t.status = 'closing' then
      perform private.support_note(t.id, 'kept_open', v_uid);
    end if;
  elsif t.assigned_to is null then
    -- The first staff member to answer takes it ("… has joined the chat" comes before the reply).
    t := private.support_assign(t.id, v_uid);
    perform private.support_log(t, 'claimed', jsonb_build_object('auto', true, 'to', private.person_name(v_uid)));
  end if;

  insert into public.support_messages (thread_id, sender_kind, sender_id, sender_name, body, image_path)
  values (t.id, case when v_customer then 'customer' else 'staff' end, v_uid, private.support_sender_name(v_uid), v_body,
          private.support_image(t.customer_id, p_image_path))
  returning * into m;

  if v_customer then
    update public.support_threads
       set status = 'open', close_asked_at = null, close_asked_by = null,
           waiting_since = coalesce(waiting_since, now()), last_message_at = now(), customer_read_at = now()
     where id = t.id;
  else
    update public.support_threads
       set waiting_since = null, last_message_at = now(), staff_read_at = now(), ai_enabled = false
     where id = t.id;
  end if;
  return m;
end;
$$;

-- -----------------------------------------------------------------------------
-- The assistant's reply (the bot only). p_reply_to: the person's message it answers (their newest). → 'replied' |
-- 'handed_over' | 'skipped' (nothing written: the conversation is closed, the assistant is off for it, staff have
-- it, the person wrote again since, or it was answered already). p_handoff: staff carry on from here; the reply may
-- then be empty (just the note).
-- -----------------------------------------------------------------------------
create function public.support_ai_reply(p_thread bigint, p_reply_to bigint, p_body text, p_handoff boolean default false)
returns text
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_bot uuid := private.ai_bot();
  v_body text := private.support_body(p_body);
  v_handoff boolean := coalesce(p_handoff, false);
  v_later boolean;
  t public.support_threads;
begin
  if auth.uid() is null or v_bot is null or auth.uid() <> v_bot then
    raise exception 'FORBIDDEN: only the assistant''s account answers as the assistant';
  end if;
  if v_body is null and not v_handoff then
    raise exception 'INVALID_INPUT: write a reply';
  end if;
  select * into t from public.support_threads where id = p_thread for update;  -- two replies at once: one waits
  if not found then
    raise exception 'NOT_FOUND: no such conversation';
  end if;
  if t.status = 'closed' or not t.ai_enabled or t.assigned_to is not null
     or p_reply_to is distinct from (select max(m.id) from public.support_messages m
                                      where m.thread_id = t.id and m.sender_kind = 'customer')
     or exists (select 1 from public.support_messages m where m.thread_id = t.id and m.sender_kind = 'ai' and m.id > p_reply_to)
  then
    return 'skipped';
  end if;

  if v_body is not null then
    insert into public.support_messages (thread_id, sender_kind, sender_id, sender_name, body)
    values (t.id, 'ai', v_bot, 'Trợ lý Oops', v_body);
  end if;

  if not v_handoff then
    -- Answered: the person isn't waiting for the studio any more.
    update public.support_threads set waiting_since = null, last_message_at = now() where id = t.id;
    return 'replied';
  end if;

  v_later := private.support_phase(now()) = 'closed';
  perform private.support_note(t.id, case when v_later then 'handed_over_later' else 'handed_over' end);
  update public.support_threads
     set ai_enabled = false, waiting_since = now(), last_message_at = now()
   where id = t.id
  returning * into t;
  perform private.support_log(t, 'handed_to_staff', jsonb_build_object('after_hours', v_later));
  return 'handed_over';
end;
$$;

-- -----------------------------------------------------------------------------
-- The Inbox: as before, plus ai_enabled, whether the assistant answered (ai_replied) and whether it handed the
-- conversation over (handed_over). Its "last message" skips the hand-over note (the row's badge says it).
-- -----------------------------------------------------------------------------
drop function public.support_inbox(text, text);
create function public.support_inbox(p_tab text default 'waiting', p_category text default null)
returns table (id bigint, customer_id uuid, customer_name text, customer_role public.app_role, customer_avatar text,
               category text, status text, assigned_to uuid, assigned_name text, waiting_since timestamptz,
               last_message_at timestamptz, created_at timestamptz, closed_at timestamptz, closed_by text,
               opened_from text, unread integer, last_sender_kind text, last_body text, last_event text,
               last_has_image boolean, ai_enabled boolean, ai_replied boolean, handed_over boolean)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_staff() then
    raise exception 'FORBIDDEN: only admins and staff read the Inbox';
  end if;
  if p_tab is null or p_tab not in ('waiting', 'answered', 'closed') then
    raise exception 'INVALID_INPUT: the Inbox tab is waiting, answered or closed';
  end if;
  return query
  select t.id, t.customer_id, private.person_name(t.customer_id), p.role, p.avatar_path,
         t.category, t.status, t.assigned_to, private.person_name(t.assigned_to), t.waiting_since,
         t.last_message_at, t.created_at, t.closed_at, t.closed_by, t.opened_from,
         private.support_unread_for_staff(t.id, t.staff_read_at),
         l.sender_kind, l.body, l.event, l.image_path is not null,
         t.ai_enabled,
         exists (select 1 from public.support_messages a where a.thread_id = t.id and a.sender_kind = 'ai'),
         exists (select 1 from public.support_messages h where h.thread_id = t.id
                  and h.event in ('handed_over', 'handed_over_later'))
    from public.support_threads t
    join public.profiles p on p.id = t.customer_id
    left join lateral (select m.sender_kind, m.body, m.event, m.image_path from public.support_messages m
                        where m.thread_id = t.id
                          and coalesce(m.event, '') not in ('paused', 'joined', 'handed_over', 'handed_over_later')
                        order by m.id desc limit 1) l on true
   where (p_category is null or t.category = p_category)
     and case p_tab
           when 'waiting'  then t.status <> 'closed' and t.waiting_since is not null
           when 'answered' then t.status <> 'closed' and t.waiting_since is null
           else t.status = 'closed'
         end
   order by case when p_tab = 'waiting' then t.waiting_since end asc,
            case when p_tab = 'answered' then t.last_message_at end desc,
            case when p_tab = 'closed' then t.closed_at end desc
   limit case when p_tab = 'closed' then 100 else 500 end;
end;
$$;

-- -----------------------------------------------------------------------------
-- The job: as before, but a conversation the assistant answers gets no night note (it carries on at night).
-- -----------------------------------------------------------------------------
create or replace function public.support_run(p_at timestamptz default now())
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  t public.support_threads;
  v_closed integer := 0;
  v_paused integer := 0;
  v_opens time;
  v_local timestamp := p_at at time zone 'Asia/Ho_Chi_Minh';
  v_since timestamptz;
begin
  if not private.is_service_context() then
    raise exception 'FORBIDDEN: the chat job runs on the server';
  end if;

  for t in select * from public.support_threads
            where status = 'closing' and close_asked_at <= p_at - interval '24 hours'
            order by id for update
  loop
    perform private.support_note(t.id, 'auto_closed');
    update public.support_threads
       set status = 'closed', closed_at = p_at, closed_by = 'system', waiting_since = null
     where id = t.id
    returning * into t;
    perform private.support_log(t, 'closed', jsonb_build_object('by', 'system'));
    v_closed := v_closed + 1;
  end loop;

  if private.support_phase(p_at) = 'closed' then
    select s.support_opens into v_opens from public.site_settings s where s.id = 1;
    -- The latest opening time at or before p_at.
    v_since := ((v_local::date - case when v_local::time >= v_opens then 0 else 1 end) + v_opens) at time zone 'Asia/Ho_Chi_Minh';
    insert into public.support_messages (thread_id, sender_kind, event)
    select t2.id, 'system', 'paused'
      from public.support_threads t2
     where t2.status <> 'closed' and t2.last_message_at >= v_since and t2.last_message_at <= p_at
       and not private.ai_answers(t2)
       and (select m.event from public.support_messages m where m.thread_id = t2.id order by m.id desc limit 1)
           is distinct from 'paused';
    get diagnostics v_paused = row_count;
  end if;

  return jsonb_build_object('closed', v_closed, 'paused', v_paused);
end;
$$;

-- -----------------------------------------------------------------------------
-- Privileges
-- -----------------------------------------------------------------------------
revoke execute on function private.ai_bot(), private.ai_set_bot(uuid), private.ai_answers(public.support_threads)
  from public, anon, authenticated;
revoke execute on function public.support_ai_reply(bigint, bigint, text, boolean), public.support_inbox(text, text)
  from public, anon;
grant execute on function public.support_ai_reply(bigint, bigint, text, boolean), public.support_inbox(text, text)
  to authenticated, service_role;
