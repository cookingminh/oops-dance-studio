-- The person ends their own conversation (api-contract §5 Support chat).
--
-- Until now only staff could start closing a conversation (support_request_close → "Is it sorted?"), and a person
-- has one open conversation at a time: someone whose conversation sat paused overnight, or waited on staff, could
-- neither end it nor ask anything new (the assistant only answers new conversations). support_close lets them end it
-- themselves, at any hour and whoever is helping, the same way as answering "yes, it's sorted": a 'closed' note, closed
-- by the customer, nobody waiting any more, logged on the Activity page (support · closed, by customer). Staff still
-- read it under Closed. Calling it on a conversation already closed changes nothing.
create function public.support_close(p_thread bigint)
returns public.support_threads
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  t public.support_threads;
begin
  select * into t from public.support_threads where id = p_thread for update;
  if not found or t.customer_id is distinct from auth.uid() then
    raise exception 'NOT_FOUND: no such conversation';
  end if;
  if t.status = 'closed' then
    return t;
  end if;

  perform private.support_note(t.id, 'closed', auth.uid());
  update public.support_threads
     set status = 'closed', closed_at = now(), closed_by = 'customer', waiting_since = null, customer_read_at = now()
   where id = t.id
  returning * into t;
  perform private.support_log(t, 'closed', jsonb_build_object('by', 'customer'));
  return t;
end;
$$;

revoke execute on function public.support_close(bigint) from public, anon;
grant execute on function public.support_close(bigint) to authenticated, service_role;
