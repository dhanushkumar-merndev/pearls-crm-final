-- Phase 22: new booking / booking to confirm / patient arrived / follow-up due notifications.
begin;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(13);

insert into auth.users (id, email) values
  ('53535353-0000-4000-a000-0000000000b1', 'a53-rec1@staff.invalid'),
  ('53535353-0000-4000-a000-0000000000b2', 'a53-rec2@staff.invalid'),
  ('53535353-0000-4000-a000-0000000000a1', 'a53-admin@staff.invalid'),
  ('53535353-0000-4000-a000-0000000000c1', 'a53-sales@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('53535353-0000-4000-a000-0000000000b1', 'receptionist', 'A53 Rec One', 'a53rec1'),
  ('53535353-0000-4000-a000-0000000000b2', 'receptionist', 'A53 Rec Two', 'a53rec2'),
  ('53535353-0000-4000-a000-0000000000a1', 'admin', 'A53 Admin', 'a53admin'),
  ('53535353-0000-4000-a000-0000000000c1', 'sales_executive', 'A53 Sales', 'a53sales');
insert into public.patients (id, uhid, full_name, phone_e164) values
  ('53535353-1111-4000-a000-000000000001', 'A53-1', 'A53 Patient', '+919811053001');
insert into public.doctors (id, full_name) values ('53535353-2222-4000-a000-000000000001', 'Dr A53');

create function pg_temp.n(p_staff text, p_type text) returns int language sql as $$
  select count(*)::int from public.notifications where recipient_id = ('53535353-0000-4000-a000-0000000000' || p_staff)::uuid and type = p_type $$;

------------------------------------------------------------------------------
-- New booking by sales → both receptionists; by reception → nobody
------------------------------------------------------------------------------
insert into public.appointments (id, patient_id, doctor_id, appt_date, slot_start, slot_end, booked_by, booked_from)
values ('53535353-3333-4000-a000-000000000001', '53535353-1111-4000-a000-000000000001', '53535353-2222-4000-a000-000000000001',
        current_date + 1, now() + interval '1 day', now() + interval '1 day 15 minutes', '53535353-0000-4000-a000-0000000000c1', 'android');
select is(pg_temp.n('b1', 'appointment_booked') + pg_temp.n('b2', 'appointment_booked'), 2, 'a booking by sales tells every receptionist');
select is(pg_temp.n('c1', 'appointment_booked'), 0, 'not the salesperson who booked it');
select matches((select body from public.notifications where dedupe_key like 'appt_booked:53535353-3333-4000-a000-000000000001%' limit 1),
  'Dr A53 · .* · from the phone app · by A53 Sales · waiting for confirmation', 'who, when, where from and by whom');
insert into public.appointments (id, patient_id, doctor_id, appt_date, slot_start, slot_end, booked_by)
values ('53535353-3333-4000-a000-000000000002', '53535353-1111-4000-a000-000000000001', '53535353-2222-4000-a000-000000000001',
        current_date + 2, now() + interval '2 days', now() + interval '2 days 15 minutes', '53535353-0000-4000-a000-0000000000b1');
select is((select count(*)::int from public.notifications where dedupe_key like 'appt_booked:53535353-3333-4000-a000-000000000002%'), 0,
  'a booking made at the desk tells nobody');

------------------------------------------------------------------------------
-- Call to confirm → reception
------------------------------------------------------------------------------
insert into public.followups (kind, patient_id, due_date, due_at, reason, source, ref_table, ref_id)
values ('call_to_confirm', '53535353-1111-4000-a000-000000000001', current_date + 1, now() + interval '1 day', 'Confirm', 'system',
        'appointments', '53535353-3333-4000-a000-000000000001');
select is(pg_temp.n('b1', 'booking_to_confirm'), 1, 'a call-to-confirm task tells reception');

------------------------------------------------------------------------------
-- Arrived → admins + the salesperson who booked; a walk-in too
------------------------------------------------------------------------------
update public.appointments set status = 'arrived', arrived_at = now() where id = '53535353-3333-4000-a000-000000000001';
select is(pg_temp.n('a1', 'patient_arrived'), 1, 'checked in: the admin is told');
select is(pg_temp.n('c1', 'patient_arrived'), 1, 'and the salesperson who booked it');
select is(pg_temp.n('b1', 'patient_arrived'), 0, 'not reception (they did it)');
update public.appointments set status = 'arrived' where id = '53535353-3333-4000-a000-000000000001';
select is(pg_temp.n('a1', 'patient_arrived'), 1, 'no second alert for the same check-in');
insert into public.appointments (patient_id, doctor_id, appt_date, status, is_walk_in, queue_no, arrived_at, booked_by)
select '53535353-1111-4000-a000-000000000001', '53535353-2222-4000-a000-000000000001', current_date, 'arrived', true,
       coalesce(max(queue_no), 0) + 1, now(), '53535353-0000-4000-a000-0000000000b1'
from public.appointments where appt_date = current_date;
select is(pg_temp.n('a1', 'patient_arrived'), 2, 'a walk-in counts as arrived');

------------------------------------------------------------------------------
-- Follow-up due → its owner, once; old ones are not dug up
------------------------------------------------------------------------------
insert into public.followups (kind, patient_id, due_date, due_at, reason, source, assigned_to)
values ('followup', '53535353-1111-4000-a000-000000000001', current_date, now() - interval '3 minutes', 'Ask about the quote', 'manual',
        '53535353-0000-4000-a000-0000000000c1'),
       ('followup', '53535353-1111-4000-a000-000000000001', current_date, now() - interval '3 hours', 'Old one', 'manual',
        '53535353-0000-4000-a000-0000000000c1');
select is(private.followups_due_alerts() >= 1, true, 'a follow-up whose time came is sent');
select is(pg_temp.n('c1', 'followup_due'), 1, 'to the person it is assigned to — only the recent one');
select is(private.followups_due_alerts(), 0, 'never twice');

select * from finish();
rollback;
