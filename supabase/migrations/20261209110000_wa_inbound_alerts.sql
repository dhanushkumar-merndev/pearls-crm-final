-- WhatsApp alerts for everyone who answers WhatsApp (owner 09/12/2026: "when I get a message in WhatsApp,
-- why no notification?"). Until now only a lead's own salesperson was alerted; a patient's or a new
-- number's message alerted nobody. Now, by who wrote:
--   * a lead with a salesperson → that salesperson (as before, in wa_inbound);
--   * a lead with no salesperson  → sales managers + admins;
--   * a patient                   → reception + admins;
--   * a number not in the CRM     → admins + sales managers.
-- Not alerted: what the chat bot is handling (its questions and answers; the lead it makes alerts its
-- owner), a YES / change-time answer to a booking (already alerts the booking's people), STOP.
-- One alert per person per chat per 5 minutes, so a burst of messages rings once. Opens the chat in
-- the WhatsApp inbox. Runs when the message is saved for good (after the bot has had its turn).

create function private.wa_inbound_alert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_roles public.staff_role[];
  v_name text;
  v_body text;
  v_bucket text := floor(extract(epoch from new.created_at) / 300)::bigint::text;
  v_msg public.wa_messages;
begin
  select * into v_msg from public.wa_messages where id = new.id;
  if v_msg.direction <> 'inbound' or v_msg.action is not null then
    return null;
  end if;
  -- The bot is still asking, or finished on this message (its lead alerts the lead's owner).
  if exists (select 1 from public.wa_bot_sessions b where b.phone_e164 = v_msg.phone_e164
             and (b.status = 'active' or b.ended_at >= now())) then
    return null;
  end if;
  if exists (select 1 from public.wa_contacts c where c.phone_e164 = v_msg.phone_e164 and c.opted_out_at >= now()) then
    return null;
  end if;

  if v_msg.patient_id is not null then
    v_roles := array['receptionist', 'admin']::public.staff_role[];
    select full_name into v_name from public.patients where id = v_msg.patient_id;
  elsif v_msg.lead_id is not null then
    -- A lead's own salesperson is alerted by wa_inbound.
    if exists (select 1 from public.leads where id = v_msg.lead_id and assigned_to is not null) then
      return null;
    end if;
    v_roles := array['sales_manager', 'admin']::public.staff_role[];
    select name into v_name from public.leads where id = v_msg.lead_id;
  else
    v_roles := array['admin', 'sales_manager']::public.staff_role[];
  end if;

  v_body := coalesce(nullif(left(btrim(v_msg.body), 200), ''),
                     case v_msg.kind when 'media' then 'Photo / file' else 'New message' end);
  insert into public.notifications (recipient_id, type, title, body, link, dedupe_key)
  select s.id, 'whatsapp_reply', 'WhatsApp: ' || coalesce(nullif(btrim(v_name), ''), v_msg.phone_e164), v_body,
         '/whatsapp?c=' || replace(v_msg.phone_e164, '+', '%2B'),
         'wa_in:' || v_msg.phone_e164 || ':' || s.id || ':' || v_bucket
  from public.staff s
  where s.active and s.role = any (v_roles)
  on conflict (dedupe_key) do nothing;
  return null;
end;
$$;
revoke all on function private.wa_inbound_alert() from public;

-- Deferred: checked when wa_inbound's work is saved, so the bot's session and a booking answer are known.
create constraint trigger wa_messages_inbound_alert
  after insert on public.wa_messages
  deferrable initially deferred
  for each row when (new.direction = 'inbound')
  execute function private.wa_inbound_alert();

select private.lock_down_public_functions();
