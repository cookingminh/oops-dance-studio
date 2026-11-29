-- The chat assistant's account in one step (supabase/README.md, "Set up the chat assistant"; api-contract §2):
--   select private.ai_create_bot('<email>', '<password>');
-- in the SQL editor makes the sign-in account (email confirmed, as the seed makes the demo accounts), gives it the
-- role 'bot' and switches the assistant on (private.ai_set_bot, migration 20261117003500). The password is typed there
-- and kept in AWS for the agent (/oops/ai-bot-password), never in git. An email that already has an account is
-- refused, never taken over. Returns the account's id.
create function private.ai_create_bot(p_email text, p_password text, p_name text default 'Trợ lý Oops')
returns uuid
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_email text := lower(btrim(p_email));
  v_id uuid := gen_random_uuid();
begin
  if not private.is_service_context() then
    raise exception 'FORBIDDEN: the assistant''s account is set up in the SQL editor';
  end if;
  if v_email is null or v_email !~ '^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$' then
    raise exception 'INVALID_INPUT: an email for the assistant''s account';
  end if;
  if char_length(coalesce(p_password, '')) < 12 then
    raise exception 'INVALID_INPUT: a password of at least 12 characters';
  end if;
  if exists (select 1 from auth.users u where lower(u.email) = v_email) then
    raise exception 'INVALID_STATE: % already has an account (an existing one of its own: private.ai_set_bot(<its id>))', v_email;
  end if;

  -- The profile trigger makes it a guest; ai_set_bot makes it the bot.
  insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
                          raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                          confirmation_token, recovery_token, email_change_token_new, email_change)
  values (v_id, '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', v_email,
          extensions.crypt(p_password, extensions.gen_salt('bf')), now(),
          '{"provider":"email","providers":["email"]}'::jsonb,
          jsonb_build_object('full_name', coalesce(nullif(btrim(p_name), ''), 'Trợ lý Oops')),
          now(), now(), '', '', '', '');
  insert into auth.identities (id, user_id, provider_id, provider, identity_data, created_at, updated_at, last_sign_in_at)
  values (gen_random_uuid(), v_id, v_id::text, 'email',
          jsonb_build_object('sub', v_id::text, 'email', v_email, 'email_verified', true), now(), now(), now());

  perform private.ai_set_bot(v_id);
  return v_id;
end;
$$;

revoke execute on function private.ai_create_bot(text, text, text) from public, anon, authenticated;
