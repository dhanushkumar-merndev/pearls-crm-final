-- Phase 22 (owner 05/12/2026: "reception notification, follow-up and all"): four new bell
-- notifications. Each one also pops up on the computer and rings the phone through the existing
-- push trigger (push_on_notification), and each can be switched off in Admin → Notification rules.
--   * appointment_booked  — a booking not made at the desk (sales on the web or phone, the WhatsApp
--                           bot, the system) → every receptionist;
--   * booking_to_confirm  — a "call to confirm" task is raised for a booking still not confirmed a few
--                           hours before → every receptionist;
--   * patient_arrived     — a booking is checked in (or a walk-in added) → admins, and the salesperson
--                           who booked it or owns the lead (doctors have no login);
--   * followup_due        — a follow-up's time has come → the person it is assigned to (checked every
--                           5 minutes; a follow-up with only a day counts from 09:30 AM IST).
-- The person who did the action never gets the alert about it.

create function private.notify_reception(p_type text, p_title text, p_body text, p_link text, p_dedupe text)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.notifications (recipient_id, type, title, body, link, dedupe_key)
  select s.id, p_type, left(p_title, 200), left(p_body, 1000), p_link, p_dedupe || ':' || s.id
  from public.staff s
  where s.role = 'receptionist' and s.active and s.id is distinct from private.my_staff_id()
  on conflict (dedupe_key) do nothing;
$$;
revoke all on function private.notify_reception(text, text, text, text, text) from public;

-- The words for a booking: who, which doctor, when.
create function private.appt_words(a public.appointments)
returns table (who text, doctor text, at_text text, lead_owner uuid)
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(p.full_name, l.name, 'Patient'),
         coalesce(d.display_name, d.full_name),
         case when a.slot_start is not null then to_char(private.ist(a.slot_start), 'DD/MM/YYYY FMHH12:MI AM')
              else to_char(a.appt_date, 'DD/MM/YYYY') end,
         l.assigned_to
  from (select 1) one
  left join public.patients p on p.id = a.patient_id
  left join public.leads l on l.id = a.lead_id and l.deleted_at is null
  left join public.doctors d on d.id = a.doctor_id;
$$;
revoke all on function private.appt_words(public.appointments) from public;

create function private.appt_alerts()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  w record;
  v_by uuid := coalesce(new.booked_by, new.created_by);
  v_by_role public.staff_role;
  v_by_name text;
begin
  select * into w from private.appt_words(new);
  select role, full_name into v_by_role, v_by_name from public.staff where id = v_by;

  -- A booking not made at the desk: reception should know.
  if tg_op = 'INSERT' and not new.is_walk_in and new.status in ('pending_confirmation', 'confirmed')
     and (v_by_role is null or v_by_role not in ('receptionist', 'admin')) then
    perform private.notify_reception('appointment_booked',
      case when new.rescheduled_from_id is not null then 'Booking moved: ' else 'New booking: ' end || w.who,
      concat_ws(' · ', w.doctor, w.at_text,
                case new.booked_from when 'whatsapp' then 'on WhatsApp' when 'android' then 'from the phone app'
                                     when 'system' then 'by the system' end,
                case when v_by_name is not null then 'by ' || v_by_name end,
                case when new.status = 'pending_confirmation' then 'waiting for confirmation' end),
      '/appointments?date=' || new.appt_date::text,
      'appt_booked:' || new.id);
  end if;

  -- Checked in (or a walk-in): admins, and the salesperson who booked it or owns the lead.
  if new.status = 'arrived' and (tg_op = 'INSERT' or old.status is distinct from 'arrived') then
    insert into public.notifications (recipient_id, type, title, body, link, dedupe_key)
    select s.id, 'patient_arrived', left('Arrived: ' || w.who, 200),
           concat_ws(' · ', w.doctor, case when new.is_walk_in then 'walk-in' end,
                     to_char(private.ist(coalesce(new.arrived_at, now())), 'FMHH12:MI AM')),
           case when s.role = 'admin' then '/appointments?date=' || new.appt_date::text
                when new.lead_id is not null then '/leads/' || new.lead_id::text
                else '/bookings' end,
           'appt_arrived:' || new.id || ':' || s.id
    from public.staff s
    where s.active and s.id is distinct from private.my_staff_id()
      and (s.role = 'admin'
           or (s.role in ('sales_executive', 'sales_manager') and s.id in (w.lead_owner, new.booked_by)))
    on conflict (dedupe_key) do nothing;
  end if;
  return null;
end;
$$;
revoke all on function private.appt_alerts() from public;

create trigger appointments_alerts after insert or update of status on public.appointments
for each row execute function private.appt_alerts();

-- A "call to confirm" task raised for a booking still not confirmed.
create function private.confirm_task_alert()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  a public.appointments;
  w record;
begin
  if new.kind <> 'call_to_confirm' or new.ref_table is distinct from 'appointments' then
    return null;
  end if;
  select * into a from public.appointments where id = new.ref_id;
  if not found or a.status <> 'pending_confirmation' then
    return null;
  end if;
  select * into w from private.appt_words(a);
  perform private.notify_reception('booking_to_confirm', 'Call to confirm: ' || w.who,
    concat_ws(' · ', w.doctor, w.at_text, 'not confirmed yet'),
    '/appointments?date=' || a.appt_date::text,
    'appt_confirm:' || a.id);
  return null;
end;
$$;
revoke all on function private.confirm_task_alert() from public;

create trigger followups_confirm_alert after insert on public.followups
for each row execute function private.confirm_task_alert();

-- Follow-ups whose time came in the last 30 minutes (so a first run never floods old ones).
create function private.followups_due_alerts()
returns integer
language sql
security definer
set search_path = ''
as $$
  with ins as (
    insert into public.notifications (recipient_id, type, title, body, link, dedupe_key)
    select f.assigned_to, 'followup_due',
           left('Follow-up due: ' || coalesce(l.name, p.full_name, 'a contact'), 200),
           left(concat_ws(' · ', to_char(private.ist(x.due), 'FMHH12:MI AM'), nullif(btrim(f.reason), '')), 1000),
           case when f.lead_id is not null then '/leads/' || f.lead_id::text
                when f.patient_id is not null then '/patients/' || f.patient_id::text
                else '/followups' end,
           'followup_due:' || f.id || ':' || extract(epoch from x.due)::bigint
    from public.followups f
    cross join lateral (select coalesce(f.due_at, private.ist_at(f.due_date, '09:30')) as due) x
    join public.staff s on s.id = f.assigned_to and s.active
    left join public.leads l on l.id = f.lead_id
    left join public.patients p on p.id = f.patient_id
    where f.status = 'open' and f.kind = 'followup' and f.assigned_to is not null
      and x.due <= now() and x.due > now() - interval '30 minutes'
      and (f.lead_id is null or l.deleted_at is null)
    on conflict (dedupe_key) do nothing
    returning 1)
  select count(*)::int from ins;
$$;
revoke all on function private.followups_due_alerts() from public;

select cron.schedule('followup-due-alerts', '*/5 * * * *', $$select private.followups_due_alerts()$$);
