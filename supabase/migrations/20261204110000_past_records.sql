-- Phase 21b (owner 04/12/2026): "create a surgery bill on a past date also, not only future; start
-- treatment also I can select past; an option 'surgery done' so I can select a past slot".
--   * record_past_appointment: reception / admin record a visit, procedure or surgery that already
--     happened (any time in the last 366 days, also outside the doctor's hours). Saved straight as
--     done, with the visit on that day; a linked treatment session becomes done on that day. No
--     WhatsApp goes out for it (no booking message, no "after the consultation" drip).
--   * start_treatment: done_until (a past day): sessions planned up to that day start as done.
--   * set_session_status: p_date, the day a session was done (default today; not in the future).

------------------------------------------------------------------------------
-- No drip for a visit recorded afterwards.
------------------------------------------------------------------------------
create or replace function private.wa_on_appointment()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    if new.status in ('pending_confirmation', 'confirmed') and not new.is_walk_in and new.slot_start > now()
       and coalesce((private.wa_setting('send_booking_confirmation', 'true'))::boolean, true) then
      perform private.wa_enqueue(jsonb_build_object('patient_id', new.patient_id, 'lead_id', new.lead_id,
        'appointment_id', new.id, 'purpose', 'appointment_booked', 'auto', true, 'dedupe_key', 'booked:' || new.id));
    end if;
    -- Drips that stop when the person books.
    update public.drip_enrollments e set status = 'stopped', stopped_reason = 'booked', next_send_at = null
    from public.drip_campaigns c
    where c.id = e.campaign_id and c.stop_on_booking and e.status in ('active', 'paused')
      and ((new.patient_id is not null and e.patient_id = new.patient_id) or (new.lead_id is not null and e.lead_id = new.lead_id));
  elsif new.status = 'done' and old.status is distinct from 'done' and new.type = 'consultation' and new.patient_id is not null
        and coalesce(current_setting('app.past_record', true), '') <> 'on' then
    perform private.drip_auto_enroll('consultation_done', new.patient_id, null, now());
  end if;
  return null;
end;
$$;

------------------------------------------------------------------------------
-- A visit / procedure / surgery that already happened.
-- p: {patient_id, doctor_id, slot_start (timestamptz), minutes?, type?, notes?, treatment_id?, session_id?}
------------------------------------------------------------------------------
create function public.record_past_appointment(p jsonb, p_client_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_patient uuid := (p ->> 'patient_id')::uuid;
  v_doctor uuid := (p ->> 'doctor_id')::uuid;
  v_start timestamptz := (p ->> 'slot_start')::timestamptz;
  v_minutes integer;
  v_end timestamptz;
  v_day date;
  v_session public.treatment_sessions;
  v_row public.appointments;
begin
  if p_client_id is null then
    perform private.fail('invalid_input', 'client id');
  end if;
  select * into v_row from public.appointments where id = p_client_id;
  if found then
    return to_jsonb(v_row) || jsonb_build_object('repeat', true);
  end if;
  if v_patient is null or not exists (select 1 from public.patients where id = v_patient and merged_into_id is null) then
    perform private.fail('not_found', 'patient');
  end if;
  if v_doctor is null or not exists (select 1 from public.doctors where id = v_doctor) then
    perform private.fail('invalid_input', 'doctor');
  end if;
  v_minutes := coalesce((p ->> 'minutes')::int,
                        (select d.slot_minutes from public.doctors d where d.id = v_doctor),
                        (private.setting('appointments', 'slot_minutes', '15'))::int);
  if v_start is null or v_minutes is null or v_minutes not between 5 and 720 then
    perform private.fail('invalid_input', 'time');
  end if;
  v_end := v_start + make_interval(mins => v_minutes);
  v_day := (private.ist(v_start))::date;
  -- Already over, and not older than a year.
  if v_start > now() then
    perform private.fail('not_in_past');
  end if;
  if v_day < (private.ist(now()))::date - 366 then
    perform private.fail('invalid_input', 'too old');
  end if;
  if p ->> 'session_id' is not null then
    select s.* into v_session from public.treatment_sessions s where s.id = (p ->> 'session_id')::uuid and s.patient_id = v_patient;
    if not found or v_session.status in ('done', 'skipped') then
      perform private.fail('invalid_input', 'session');
    end if;
  end if;
  if p ->> 'treatment_id' is not null and not exists (
       select 1 from public.patient_treatments where id = (p ->> 'treatment_id')::uuid and patient_id = v_patient) then
    perform private.fail('invalid_input', 'treatment');
  end if;

  perform set_config('app.past_record', 'on', true);
  insert into public.appointments (
    id, patient_id, doctor_id, appt_date, slot_start, slot_end, type, mode, status,
    confirmed_via, confirmed_at, confirmed_by, booked_by, booked_from, notes, treatment_id, session_id)
  values (
    p_client_id, v_patient, v_doctor, v_day, v_start, v_end,
    coalesce((p ->> 'type')::public.appt_type, 'consultation'), 'offline', 'confirmed',
    'reception', v_start, v_staff, v_staff, 'web', nullif(btrim(p ->> 'notes'), ''),
    coalesce((p ->> 'treatment_id')::uuid, v_session.treatment_id), v_session.id)
  returning * into v_row;
  -- Done at the time it happened (the session, the lead and the dashboards follow the status).
  update public.appointments
     set status = 'done', arrived_at = v_start, with_doctor_at = v_start, done_at = v_end, version = version + 1
   where id = v_row.id
  returning * into v_row;
  insert into public.visits (patient_id, appointment_id, doctor_id, visit_date, check_in_at, check_out_at)
  values (v_patient, v_row.id, v_doctor, v_day, v_start, v_end)
  on conflict (appointment_id) do nothing;
  perform set_config('app.past_record', '', true);
  return to_jsonb(v_row) || jsonb_build_object('repeat', false,
    'visit_id', (select id from public.visits where appointment_id = v_row.id));
exception
  when invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    perform private.fail('invalid_input');
end;
$$;

------------------------------------------------------------------------------
-- Start a treatment; done_until marks the sessions planned up to that (past) day as done.
------------------------------------------------------------------------------
create or replace function public.start_treatment(p_treatment jsonb, p_client_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_template public.treatment_templates;
  v_patient uuid := (p_treatment ->> 'patient_id')::uuid;
  v_sessions integer;
  v_gaps integer[];
  v_today date := (private.ist(now()))::date;
  v_start date := coalesce((p_treatment ->> 'start_date')::date, (private.ist(now()))::date);
  v_done_until date := (p_treatment ->> 'done_until')::date;
  v_agreed bigint := (p_treatment ->> 'agreed_price_paise')::bigint;
begin
  if p_client_id is null then
    perform private.fail('invalid_input', 'client id');
  end if;
  if exists (select 1 from public.patient_treatments where id = p_client_id) then
    return private.treatment_card(p_client_id);
  end if;
  if not exists (select 1 from public.patients where id = v_patient and merged_into_id is null) then
    perform private.fail('not_found', 'patient');
  end if;
  if v_done_until is not null and (v_done_until > v_today or v_done_until < v_start) then
    perform private.fail('invalid_input', 'done_until');
  end if;
  select * into v_template from public.treatment_templates where id = (p_treatment ->> 'template_id')::uuid;

  v_sessions := coalesce((p_treatment ->> 'sessions')::int, v_template.default_sessions, 1);
  v_gaps := coalesce(
    case when p_treatment ? 'gap_days' then array(select jsonb_array_elements_text(p_treatment -> 'gap_days'))::int[] end,
    v_template.gap_days, '{0}');
  if v_sessions < 1 or v_sessions > 100 then
    perform private.fail('invalid_input', 'sessions');
  end if;

  insert into public.patient_treatments (
    id, patient_id, template_id, name, category, doctor_id, start_date, planned_sessions, gap_days, pricing,
    package_price_paise, agreed_price_paise, agreed_by, agreed_at, lead_id, follow_up_days, notes, discharge_template_id)
  values (
    p_client_id, v_patient, v_template.id,
    coalesce(nullif(btrim(p_treatment ->> 'name'), ''), v_template.name),
    coalesce((p_treatment ->> 'category')::public.treatment_category, v_template.category, 'procedure'),
    (p_treatment ->> 'doctor_id')::uuid, v_start, v_sessions, v_gaps,
    coalesce(p_treatment ->> 'pricing', v_template.pricing, 'package'),
    coalesce((p_treatment ->> 'price_paise')::bigint, v_template.default_price_paise, 0),
    v_agreed, case when v_agreed is not null then v_staff end, case when v_agreed is not null then now() end,
    (p_treatment ->> 'lead_id')::uuid,
    coalesce((p_treatment ->> 'follow_up_days')::smallint, v_template.follow_up_days),
    nullif(btrim(p_treatment ->> 'notes'), ''), v_template.discharge_template_id);

  insert into public.treatment_sessions (treatment_id, patient_id, seq, planned_date, doctor_id, status, actual_date)
  select p_client_id, v_patient, n, v_start + private.session_offset(v_gaps, n), (p_treatment ->> 'doctor_id')::uuid,
         (case when v_start + private.session_offset(v_gaps, n) <= v_done_until then 'done' else 'planned' end)::public.session_status,
         case when v_start + private.session_offset(v_gaps, n) <= v_done_until then v_start + private.session_offset(v_gaps, n) end
  from generate_series(1, v_sessions) n;
  -- Every session already done: the plan is finished.
  if v_done_until is not null and not exists (
       select 1 from public.treatment_sessions where treatment_id = p_client_id and status <> 'done') then
    update public.patient_treatments set status = 'completed', version = version + 1 where id = p_client_id;
  end if;

  perform private.library_used('treatment_templates', v_template.id);
  return private.treatment_card(p_client_id);
exception
  when invalid_text_representation or check_violation or invalid_datetime_format or datetime_field_overflow then
    perform private.fail('invalid_input');
end;
$$;

------------------------------------------------------------------------------
-- Session done / missed / back to planned; "done" on the day it was done (default today).
------------------------------------------------------------------------------
drop function public.set_session_status(uuid, public.session_status, text);
create function public.set_session_status(p_session_id uuid, p_status public.session_status, p_notes text default null,
                                          p_date date default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_today date := (private.ist(now()))::date;
  v_s public.treatment_sessions;
  v_t public.patient_treatments;
  v_next public.treatment_sessions;
  v_open integer;
begin
  select * into v_s from public.treatment_sessions where id = p_session_id for update;
  if not found then
    perform private.fail('not_found');
  end if;
  if p_status not in ('done', 'missed', 'planned') then
    perform private.fail('invalid_status_change');
  end if;
  if v_s.status = 'skipped' or (v_s.status = 'done' and p_status <> 'done') then
    perform private.fail('invalid_status_change');
  end if;
  if p_date is not null and (p_date > v_today or p_date < v_today - 366) then
    perform private.fail('invalid_input', 'date');
  end if;
  update public.treatment_sessions
     set status = p_status,
         actual_date = case when p_status = 'done' then coalesce(p_date, actual_date, v_today) end,
         appointment_id = case when p_status = 'planned' then null else appointment_id end,
         notes = coalesce(nullif(btrim(p_notes), ''), notes)
   where id = p_session_id
  returning * into v_s;
  select * into v_t from public.patient_treatments where id = v_s.treatment_id for update;

  select * into v_next from public.treatment_sessions
   where treatment_id = v_s.treatment_id and status = 'planned' order by seq limit 1;
  select count(*) into v_open from public.treatment_sessions
   where treatment_id = v_s.treatment_id and status in ('planned', 'booked');

  if p_status = 'done' and v_open = 0 and v_t.status = 'active' then
    update public.patient_treatments set status = 'completed', version = version + 1 where id = v_t.id;
    if v_t.follow_up_days is not null then
      insert into public.followups (kind, patient_id, due_date, reason, source, ref_table, ref_id, created_by)
      values ('followup', v_t.patient_id, greatest(coalesce(p_date, v_today) + v_t.follow_up_days, v_today),
              format('Follow-up after %s', v_t.name), 'session', 'patient_treatments', v_t.id, v_staff)
      on conflict (kind, ref_table, ref_id) where ref_id is not null and status = 'open' do nothing;
    end if;
  end if;
  return jsonb_build_object(
    'treatment', private.treatment_card(v_t.id),
    'book_next', case when p_status = 'done' and v_next.id is not null then
      jsonb_build_object('session_id', v_next.id, 'seq', v_next.seq,
                         'suggested_date', greatest(v_next.planned_date, v_today + 1)) end);
end;
$$;

select private.lock_down_public_functions();
