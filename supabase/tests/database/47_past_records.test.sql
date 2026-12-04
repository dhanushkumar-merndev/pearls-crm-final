-- Phase 21b: a visit / surgery recorded afterwards ("Already done"), a treatment started on a past
-- day with its sessions so far done, a session done on a past day.
begin;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(20);

create function pg_temp.login(p_id uuid)
returns void
language plpgsql
as $$
begin
  reset role;
  if p_id is not null then
    perform set_config('request.jwt.claims', json_build_object('sub', p_id, 'role', 'authenticated')::text, true);
    set local role authenticated;
  end if;
end;
$$;
grant execute on function pg_temp.login(uuid) to authenticated;
-- An IST wall-clock time n days ago, as an instant.
create function pg_temp.ist_ago(p_days integer, p_time time)
returns timestamptz
language sql
as $$
  select (((now() at time zone 'Asia/Kolkata')::date - p_days) + p_time) at time zone 'Asia/Kolkata';
$$;
grant execute on function pg_temp.ist_ago(integer, time) to authenticated;
create function pg_temp.today()
returns date
language sql
as $$
  select (now() at time zone 'Asia/Kolkata')::date;
$$;
grant execute on function pg_temp.today() to authenticated;

insert into auth.users (id, email) values
  ('47474747-0000-4000-a000-0000000000b1', 'p47-rec@staff.invalid'),
  ('47474747-0000-4000-a000-0000000000c1', 'p47-sales@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('47474747-0000-4000-a000-0000000000b1', 'receptionist', 'P47 Rec', 'p47rec'),
  ('47474747-0000-4000-a000-0000000000c1', 'sales_executive', 'P47 Sales', 'p47sales');
insert into public.patients (id, uhid, full_name, phone_e164) values
  ('47474747-1111-4000-a000-000000000001', 'P47-1', 'P47 Patient', '+919811047001');
insert into public.doctors (id, full_name, slot_minutes) values ('47474747-2222-4000-a000-00000000000a', 'Dr P47', 20);

select pg_temp.login('47474747-0000-4000-a000-0000000000b1');

------------------------------------------------------------------------------
-- "Already done": a surgery yesterday at 7 PM (outside any hours)
------------------------------------------------------------------------------
create temp table a1 on commit drop as select public.record_past_appointment(jsonb_build_object(
  'patient_id', '47474747-1111-4000-a000-000000000001', 'doctor_id', '47474747-2222-4000-a000-00000000000a',
  'slot_start', pg_temp.ist_ago(1, '19:00'), 'minutes', 90, 'type', 'surgery', 'notes', 'Septoplasty'),
  '47474747-5555-4000-a000-000000000001') as r;
grant select on a1 to authenticated;
select is((select r ->> 'status' from a1), 'done', 'saved straight as done');
select is((select (r ->> 'appt_date')::date from a1), pg_temp.today() - 1, 'on the day it happened');
select is((select (r ->> 'slot_end')::timestamptz - (r ->> 'slot_start')::timestamptz from a1), interval '90 minutes', 'for as long as it took');
select is((select (visit_date, check_in_at = pg_temp.ist_ago(1, '19:00'))::text from public.visits
           where appointment_id = '47474747-5555-4000-a000-000000000001'),
          format('(%s,t)', pg_temp.today() - 1), 'the visit is on that day and time');
select is((select count(*)::int from public.wa_messages where appointment_id = '47474747-5555-4000-a000-000000000001'), 0,
  'no WhatsApp for a visit recorded afterwards');
select is((public.record_past_appointment('{}', '47474747-5555-4000-a000-000000000001')) ->> 'repeat', 'true',
  'retrying with the same id records nothing new');

select throws_ok($$ select public.record_past_appointment(jsonb_build_object(
  'patient_id', '47474747-1111-4000-a000-000000000001', 'doctor_id', '47474747-2222-4000-a000-00000000000a',
  'slot_start', now() + interval '2 hours'), gen_random_uuid()) $$, 'P0001', 'not_in_past', 'a time still to come is refused');
select throws_ok($$ select public.record_past_appointment(jsonb_build_object(
  'patient_id', '47474747-1111-4000-a000-000000000001', 'doctor_id', '47474747-2222-4000-a000-00000000000a',
  'slot_start', pg_temp.ist_ago(400, '10:00')), gen_random_uuid()) $$, 'P0001', 'invalid_input', 'more than a year back is refused');
select throws_ok($$ select public.record_past_appointment(jsonb_build_object(
  'patient_id', '47474747-1111-4000-a000-000000000001', 'doctor_id', '47474747-2222-4000-a000-00000000000a',
  'slot_start', pg_temp.ist_ago(1, '10:00'), 'minutes', 2), gen_random_uuid()) $$, 'P0001', 'invalid_input', 'a length under 5 minutes is refused');

select pg_temp.login('47474747-0000-4000-a000-0000000000c1');
select throws_ok($$ select public.record_past_appointment(jsonb_build_object(
  'patient_id', '47474747-1111-4000-a000-000000000001', 'doctor_id', '47474747-2222-4000-a000-00000000000a',
  'slot_start', pg_temp.ist_ago(1, '10:00')), gen_random_uuid()) $$, 'P0001', 'not_allowed', 'sales can''t record visits');
select pg_temp.login('47474747-0000-4000-a000-0000000000b1');

------------------------------------------------------------------------------
-- A treatment started 20 days ago: sessions on day 0 and 14 done, day 28 still planned
------------------------------------------------------------------------------
create temp table t1 on commit drop as select public.start_treatment(jsonb_build_object(
  'patient_id', '47474747-1111-4000-a000-000000000001', 'name', 'P47 Laser', 'sessions', 3, 'gap_days', jsonb_build_array(0, 14),
  'start_date', pg_temp.today() - 20, 'price_paise', 300000, 'done_until', pg_temp.today()),
  '47474747-4444-4000-a000-000000000001') as r;
grant select on t1 to authenticated;
select is((select jsonb_agg(s ->> 'status' order by (s ->> 'seq')::int) from t1, jsonb_array_elements(r -> 'sessions') s),
          '["done", "done", "planned"]'::jsonb, 'sessions up to today are done, the later one planned');
select is((select actual_date from public.treatment_sessions where treatment_id = '47474747-4444-4000-a000-000000000001' and seq = 2),
          pg_temp.today() - 6, 'each done on its planned day');
select is((select r ->> 'status' from t1), 'active', 'a session is still to come: the treatment stays active');

-- The last session recorded as an "already done" visit on its day.
create temp table a2 on commit drop as select public.record_past_appointment(jsonb_build_object(
  'patient_id', '47474747-1111-4000-a000-000000000001', 'doctor_id', '47474747-2222-4000-a000-00000000000a',
  'slot_start', pg_temp.ist_ago(2, '11:00'), 'type', 'session',
  'session_id', (select id from public.treatment_sessions where treatment_id = '47474747-4444-4000-a000-000000000001' and seq = 3)),
  '47474747-5555-4000-a000-000000000002') as r;
select is((select (status, actual_date)::text from public.treatment_sessions
           where treatment_id = '47474747-4444-4000-a000-000000000001' and seq = 3),
          format('(done,%s)', pg_temp.today() - 2), 'a linked session becomes done on the visit''s day');
select is((select (r ->> 'slot_end')::timestamptz - (r ->> 'slot_start')::timestamptz from a2), interval '20 minutes',
  'no length typed: the doctor''s slot length');

-- Every session in the past: completed at once.
select is((public.start_treatment(jsonb_build_object(
  'patient_id', '47474747-1111-4000-a000-000000000001', 'name', 'P47 One', 'sessions', 1,
  'start_date', pg_temp.today() - 3, 'done_until', pg_temp.today()), '47474747-4444-4000-a000-000000000002')) ->> 'status',
  'completed', 'all sessions done: the treatment is completed');
select throws_ok($$ select public.start_treatment(jsonb_build_object(
  'patient_id', '47474747-1111-4000-a000-000000000001', 'name', 'P47 Bad', 'start_date', pg_temp.today() - 3,
  'done_until', pg_temp.today() + 1), gen_random_uuid()) $$, 'P0001', 'invalid_input', '"done until" can''t be in the future');

------------------------------------------------------------------------------
-- A session done on a past day
------------------------------------------------------------------------------
create temp table t3 on commit drop as select public.start_treatment(jsonb_build_object(
  'patient_id', '47474747-1111-4000-a000-000000000001', 'name', 'P47 PRP', 'sessions', 2, 'gap_days', jsonb_build_array(0, 30),
  'start_date', pg_temp.today() - 10), '47474747-4444-4000-a000-000000000003') as r;
select public.set_session_status((select id from public.treatment_sessions where treatment_id = '47474747-4444-4000-a000-000000000003' and seq = 1),
                                 'done', null, pg_temp.today() - 9);
select is((select actual_date from public.treatment_sessions where treatment_id = '47474747-4444-4000-a000-000000000003' and seq = 1),
          pg_temp.today() - 9, 'done on the day typed');
select throws_ok($$ select public.set_session_status((select id from public.treatment_sessions
                      where treatment_id = '47474747-4444-4000-a000-000000000003' and seq = 2), 'done', null, (now() at time zone 'Asia/Kolkata')::date + 1) $$,
  'P0001', 'invalid_input', 'a day in the future is refused');
select public.set_session_status((select id from public.treatment_sessions where treatment_id = '47474747-4444-4000-a000-000000000003' and seq = 2), 'done');
select is((select actual_date from public.treatment_sessions where treatment_id = '47474747-4444-4000-a000-000000000003' and seq = 2),
          pg_temp.today(), 'no day typed: today');

select * from finish();
rollback;
