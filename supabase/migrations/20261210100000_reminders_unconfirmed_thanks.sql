-- Booking reminders (owner 10/12/2026: "the reminder only to those who haven't said YES; if they say YES,
-- send a thank-you; if no answer, one more after 12 hours, set in admin").
--   * The reminder (Settings → Appointments, "Send reminder", default 24 h before) now goes only to
--     bookings still waiting for a YES; a confirmed booking gets none.
--   * Second reminder ("Second reminder if no reply", default 12 h before, 0 = off): the same approved
--     reminder template, once, to a booking still not confirmed whose first reminder reached them at
--     least 2 hours ago. Not for a booking made inside that window (it only just got the first one).
--   * Auto-cancel now waits for the LAST reminder: with the second one on, it cancels 2 hours after the
--     second reminder reached them (not after the first).
--   * YES (a booking confirmed, or an auto-cancelled one put back) gets a thank-you at once (free: they
--     just wrote). Admin → WhatsApp: "Thank them when they say YES" + the text ({name} {date} {time}
--     {doctor} {clinic}; empty = the built-in one).

-- The thank-you for a YES. Returns 1 when one was queued, so wa-webhook sends it straight away.
create function private.wa_confirm_thanks(p_appt public.appointments)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_phone text;
  v_text text;
  v_vars jsonb;
  v_val text;
  v_i integer := 0;
  v_key text;
begin
  if not coalesce((private.wa_setting('enabled', 'false'))::boolean, false)
     or not coalesce((private.wa_setting('send_confirm_reply', 'true'))::boolean, true) then
    return 0;
  end if;
  select t.phone_e164 into v_phone from private.wa_target(p_appt.patient_id, p_appt.lead_id) t;
  if v_phone is null
     or exists (select 1 from public.wa_contacts c where c.phone_e164 = v_phone and c.opted_out_at is not null) then
    return 0;
  end if;
  v_text := coalesce(nullif(btrim(private.wa_setting('confirm_reply', 'null') #>> '{}'), ''),
                     'Thank you! Your appointment at {clinic} on {date} at {time} is confirmed. See you then.');
  v_vars := private.wa_resolve_vars('["first_name", "appt_date", "appt_time", "doctor", "clinic_name"]'::jsonb,
                                    p_appt.patient_id, p_appt.lead_id, p_appt.id);
  foreach v_key in array array['{name}', '{date}', '{time}', '{doctor}', '{clinic}'] loop
    v_val := v_vars ->> v_i;
    v_text := replace(v_text, v_key, case when v_val = '-' then '' else coalesce(v_val, '') end);
    v_i := v_i + 1;
  end loop;
  insert into public.wa_messages (patient_id, lead_id, phone_e164, direction, kind, body, status, status_rank)
  values (p_appt.patient_id, p_appt.lead_id, v_phone, 'outbound', 'text', left(btrim(v_text), 4096), 'queued', 0);
  return 1;
end;
$$;
revoke all on function private.wa_confirm_thanks(public.appointments) from public;

-- First reminder only while waiting for a YES; the second one when there is still no answer.
create or replace function public.wa_due_reminders()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_hours integer := coalesce((private.setting('appointments', 'reminder_hours_before', '24'))::int, 24);
  v_second integer := coalesce((private.setting('appointments', 'second_reminder_hours_before', '12'))::int, 12);
  v_n integer := 0;
  v_a record;
begin
  if not coalesce((private.wa_setting('enabled', 'false'))::boolean, false)
     or not coalesce((private.wa_setting('send_reminders', 'true'))::boolean, true) or v_hours <= 0 then
    return 0;
  end if;
  for v_a in
    select a.id, a.patient_id, a.lead_id from public.appointments a
    where a.status = 'pending_confirmation' and a.slot_start > now()
      and a.slot_start <= now() + make_interval(hours => v_hours) and not a.is_walk_in
      and not exists (select 1 from public.wa_messages m where m.dedupe_key = 'reminder:' || a.id)
    order by a.slot_start limit 500
  loop
    if (private.wa_enqueue(jsonb_build_object('patient_id', v_a.patient_id, 'lead_id', v_a.lead_id, 'appointment_id', v_a.id,
          'purpose', 'appointment_reminder', 'auto', true, 'dedupe_key', 'reminder:' || v_a.id))).id is not null then
      v_n := v_n + 1;
    end if;
  end loop;
  if v_second > 0 and v_second < v_hours then
    for v_a in
      select a.id, a.patient_id, a.lead_id from public.appointments a
      where a.status = 'pending_confirmation' and a.slot_start > now()
        and a.slot_start <= now() + make_interval(hours => v_second) and not a.is_walk_in
        and a.created_at <= a.slot_start - make_interval(hours => v_second)
        and exists (select 1 from public.wa_messages m
                    where m.dedupe_key = 'reminder:' || a.id and m.status in ('sent', 'delivered', 'read')
                      and coalesce(m.scheduled_for, m.created_at) <= now() - interval '2 hours')
        and not exists (select 1 from public.wa_messages m where m.dedupe_key = 'reminder2:' || a.id)
      order by a.slot_start limit 500
    loop
      if (private.wa_enqueue(jsonb_build_object('patient_id', v_a.patient_id, 'lead_id', v_a.lead_id, 'appointment_id', v_a.id,
            'purpose', 'appointment_reminder', 'auto', true, 'dedupe_key', 'reminder2:' || v_a.id))).id is not null then
        v_n := v_n + 1;
      end if;
    end loop;
  end if;
  return v_n;
end;
$$;

-- Auto-cancel waits for the last reminder.
create or replace function private.appointment_auto_cancel()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $$
declare
  v_hours integer := coalesce((private.setting('appointments', 'auto_cancel_hours_before', '12'))::int, 12);
  v_remind integer := coalesce((private.setting('appointments', 'reminder_hours_before', '24'))::int, 24);
  v_second integer := coalesce((private.setting('appointments', 'second_reminder_hours_before', '12'))::int, 12);
  v_reason constant text := 'Not confirmed (auto)';
  v_task constant text := 'Booking auto-cancelled (not confirmed): call to confirm again, or leave it cancelled';
  v_n integer := 0;
  v_id uuid;
  v_row public.appointments;
begin
  if v_hours <= 0 then
    return 0;
  end if;
  for v_id in
    select a.id from public.appointments a
    where a.status = 'pending_confirmation' and not a.is_walk_in
      and a.slot_start > now() and a.slot_start <= now() + make_interval(hours => v_hours)
      -- Booked inside the window (e.g. this morning for this evening): no time to answer; staff call instead.
      and a.created_at <= a.slot_start - make_interval(hours => v_hours)
      -- The last reminder reached them, at least 2 hours ago: the second one when it is due for this
      -- booking (on, and booked before its window), else the first.
      and exists (select 1 from public.wa_messages m
                  where m.dedupe_key = case when v_second > 0 and v_second < v_remind
                                                 and a.created_at <= a.slot_start - make_interval(hours => v_second)
                                            then 'reminder2:' else 'reminder:' end || a.id
                    and m.status in ('sent', 'delivered', 'read')
                    and coalesce(m.scheduled_for, m.created_at) <= now() - interval '2 hours')
    order by a.slot_start
    limit 200
  loop
    perform set_config('app.reason', v_reason, true);
    update public.appointments set status = 'cancelled', cancel_reason = v_reason, auto_cancelled_at = now(),
                                   version = version + 1
     where id = v_id and status = 'pending_confirmation'
    returning * into v_row;
    continue when not found;
    -- One open "call to confirm" task: the existing one gets the new reason, else a new one.
    update public.followups set reason = v_task, due_date = (private.ist(now()))::date, due_at = now()
     where kind = 'call_to_confirm' and ref_table = 'appointments' and ref_id = v_id and status = 'open';
    if not found then
      insert into public.followups (kind, patient_id, lead_id, due_date, due_at, reason, source, assigned_to, ref_table, ref_id)
      select 'call_to_confirm', v_row.patient_id, v_row.lead_id, (private.ist(now()))::date, now(), v_task, 'system',
             (select l.assigned_to from public.leads l where l.id = v_row.lead_id and v_row.patient_id is null and l.deleted_at is null),
             'appointments', v_id
      on conflict (kind, ref_table, ref_id) where ref_id is not null and status = 'open' do nothing;
    end if;
    perform private.notify_appt_people(v_row, 'cancelled');
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;

-- YES → the thank-you (both places a YES confirms a booking).
create or replace function public.wa_inbound(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $$
declare
  v_from text := p ->> 'from';
  v_at timestamptz := coalesce((p ->> 'at')::timestamptz, now());
  v_action text := nullif(p ->> 'action', '');
  v_patient uuid;
  v_lead uuid;
  v_msg public.wa_messages;
  v_appt public.appointments;
  v_done text;
  v_bot integer := 0;
begin
  if coalesce(v_from, '') !~ '^\+[1-9][0-9]{7,14}$' then
    perform private.fail('invalid_input', 'from');
  end if;
  select id into v_patient from public.patients
   where merged_into_id is null and right(v_from, 10) in (whatsapp_last10, phone_last10)
   order by updated_at desc limit 1;
  if v_patient is null then
    select id into v_lead from public.leads where deleted_at is null and right(v_from, 10) in (phone_last10, alt_phone_last10)
     order by created_at desc limit 1;
  end if;
  insert into public.wa_messages (patient_id, lead_id, phone_e164, direction, kind, body, wa_message_id, status, status_rank,
                                  status_at, context_wa_id, created_at)
  values (v_patient, v_lead, v_from, 'inbound',
          case when p ->> 'kind' in ('text', 'button_reply', 'media') then p ->> 'kind' else 'other' end,
          left(p ->> 'text', 4096), p ->> 'wa_message_id', 'received', 0, v_at, p ->> 'context_wa_id', v_at)
  on conflict (wa_message_id) do nothing
  returning * into v_msg;
  if v_msg.id is null then
    return jsonb_build_object('status', 'repeat');
  end if;
  insert into public.wa_contacts (phone_e164, last_inbound_at) values (v_from, v_at)
  on conflict (phone_e164) do update set last_inbound_at = greatest(public.wa_contacts.last_inbound_at, excluded.last_inbound_at),
                                          updated_at = now();
  -- Any reply stops drips that stop on reply.
  update public.drip_enrollments e set status = 'stopped', stopped_reason = 'replied', next_send_at = null
  from public.drip_campaigns c
  where c.id = e.campaign_id and c.stop_on_reply and e.status in ('active', 'paused')
    and ((v_patient is not null and e.patient_id = v_patient) or (v_lead is not null and e.lead_id = v_lead));
  if v_lead is not null then
    perform private.lead_log(v_lead, 'whatsapp_in', left(p ->> 'text', 2000), jsonb_build_object('message_id', v_msg.id));
    update public.leads set last_activity_at = now() where id = v_lead;
    perform private.notify_staff((select assigned_to from public.leads where id = v_lead), 'whatsapp_reply',
      'WhatsApp reply', left(p ->> 'text', 200), '/leads/' || v_lead, 'wa_in:' || v_msg.id);
  end if;

  if v_action = 'stop' then
    update public.wa_contacts set opted_out_at = v_at, opt_out_source = 'keyword', updated_at = now() where phone_e164 = v_from;
    perform private.drip_stop_for_phone(v_from, 'opted out');
    update public.wa_bot_sessions set status = 'stopped', ended_at = now() where phone_e164 = v_from and status = 'active';
    -- Tell them it worked (free text is allowed: they just wrote).
    insert into public.wa_messages (patient_id, lead_id, phone_e164, direction, kind, body, status, status_rank)
    values (v_patient, v_lead, v_from, 'outbound', 'text',
            coalesce(nullif(btrim(private.wa_setting('stop_reply', 'null') #>> '{}'), ''),
                     'You won''t get WhatsApp messages from us any more. Reply START to get them again.'), 'queued', 0);
    v_done := 'stop';
  elsif v_action = 'start' then
    update public.wa_contacts set opted_out_at = null, opt_out_source = null, updated_at = now() where phone_e164 = v_from;
    v_done := 'start';
  elsif v_action in ('confirm', 'reschedule') then
    -- The nearest upcoming booking of this person; a reply after its time does nothing.
    select a.* into v_appt from public.appointments a
    where ((v_patient is not null and a.patient_id = v_patient) or (v_lead is not null and a.lead_id = v_lead))
      and a.slot_start > v_at
      and (a.status in ('pending_confirmation', 'confirmed') or (a.status = 'cancelled' and a.auto_cancelled_at is not null))
    order by a.slot_start limit 1
    for update;
    if v_appt.id is not null and v_action = 'confirm' and v_appt.status = 'pending_confirmation' then
      update public.appointments set status = 'confirmed', confirmed_via = 'whatsapp', confirmed_at = now(), version = version + 1
      where id = v_appt.id;
      update public.followups set status = 'done', done_at = now(), outcome = 'confirmed on WhatsApp'
      where kind = 'call_to_confirm' and ref_table = 'appointments' and ref_id = v_appt.id and status = 'open';
      v_done := 'confirmed';
      v_bot := private.wa_confirm_thanks(v_appt);
    elsif v_appt.id is not null and v_action = 'confirm' and v_appt.status = 'cancelled' then
      -- Auto-cancelled, then YES: back on if the slot is still free; else staff offer another time.
      begin
        v_appt := private.appt_restore(v_appt.id, 'whatsapp', null);
        perform private.notify_appt_people(v_appt, 'restored');
        v_done := 'confirmed';
        v_bot := private.wa_confirm_thanks(v_appt);
      exception when sqlstate 'P0001' then
        update public.followups set reason = 'Said YES on WhatsApp, but the slot is taken: offer another time',
               due_date = (private.ist(now()))::date, due_at = now()
         where kind = 'call_to_confirm' and ref_table = 'appointments' and ref_id = v_appt.id and status = 'open';
        perform private.notify_appt_people(v_appt, 'taken');
        v_done := 'reschedule';
      end;
    elsif v_appt.id is not null and v_action = 'reschedule' then
      insert into public.followups (kind, patient_id, lead_id, due_date, reason, source, ref_table, ref_id)
      values ('reschedule_request', v_appt.patient_id, v_appt.lead_id, (private.ist(now()))::date,
              left('Asked on WhatsApp to change the booking: ' || coalesce(p ->> 'text', ''), 500), 'system', 'appointments', v_appt.id)
      on conflict do nothing;
      v_done := 'reschedule';
    end if;
  end if;
  if v_done is not null then
    update public.wa_messages set action = case v_done when 'confirmed' then 'confirmed' else v_done end where id = v_msg.id;
  elsif v_action is distinct from 'start' then
    v_bot := private.wa_bot_on_inbound(v_msg, p);
  end if;
  return jsonb_build_object('status', 'new', 'action', v_done, 'appointment_id', v_appt.id, 'patient_id', v_patient,
                            'lead_id', v_lead, 'bot', v_bot);
exception
  when invalid_text_representation or invalid_datetime_format then
    perform private.fail('invalid_input');
end;
$$;

select private.lock_down_public_functions();
