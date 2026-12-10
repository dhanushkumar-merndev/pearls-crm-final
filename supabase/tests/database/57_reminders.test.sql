-- Booking reminders (owner 10/12/2026): the reminder only to bookings still waiting for a YES; a second
-- one (default 12 h before) when there is still no answer; auto-cancel waits for that second one; a
-- YES gets a thank-you at once (Admin → WhatsApp text, can be switched off).
begin;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;
set local timezone = 'UTC';

select plan(22);

-- WhatsApp on, no quiet hours, templates on; reminder 24 h, second 12 h, auto-cancel 12 h before.
insert into public.app_settings (section, value) values
  ('whatsapp', '{"enabled": true, "templates_enabled": true, "quiet_start": "00:00", "quiet_end": "00:00", "send_booking_confirmation": false, "send_reminders": true}')
on conflict (section) do update set value = excluded.value;
insert into public.app_settings (section, value) values
  ('appointments', '{"reminder_hours_before": 24, "second_reminder_hours_before": 12, "auto_cancel_hours_before": 12}')
on conflict (section) do update set value = public.app_settings.value || excluded.value;
update public.wa_templates set active = false where purpose = 'appointment_reminder';
insert into public.wa_templates (id, name, language, category, status, body_text, param_count, purpose, variable_map) values
  ('57575757-1111-4000-a000-000000000001', 'r57_reminder', 'en', 'utility', 'APPROVED', 'Reminder for {{1}}', 1,
   'appointment_reminder', '["first_name"]');

insert into public.patients (id, uhid, full_name, phone_e164)
select ('57575757-2222-4000-a000-0000000000' || lpad(n::text, 2, '0'))::uuid, 'R57TEST-' || n, 'Kavya Test' || n,
       '+9198115700' || lpad(n::text, 2, '0')
from generate_series(1, 12) n;
insert into public.doctors (id, full_name) values ('57575757-3333-4000-a000-000000000001', 'Dr Fiftyseven');

create function pg_temp.a(p_id text) returns uuid language sql as $$ select ('57575757-4444-4000-a000-0000000000' || p_id)::uuid $$;
-- Booking p_id for patient p_id, p_hours from now, made p_booked ago.
create function pg_temp.book(p_id text, p_hours integer, p_status text default 'pending_confirmation', p_booked interval default '2 days')
returns void language sql as $$
  insert into public.appointments (id, patient_id, doctor_id, appt_date, slot_start, slot_end, status, created_at)
  values (pg_temp.a(p_id), ('57575757-2222-4000-a000-0000000000' || p_id)::uuid, '57575757-3333-4000-a000-000000000001',
          (private.ist(now() + make_interval(hours => p_hours)))::date, now() + make_interval(hours => p_hours),
          now() + make_interval(hours => p_hours) + interval '15 minutes', p_status::public.appt_status, now() - p_booked);
$$;
-- A reminder ('reminder:' or 'reminder2:') for booking p_id, p_ago ago.
create function pg_temp.sent(p_key text, p_id text, p_status text default 'delivered', p_ago interval default '5 hours')
returns void language sql as $$
  insert into public.wa_messages (phone_e164, direction, kind, status, status_rank, purpose, dedupe_key, appointment_id,
                                  created_at, scheduled_for)
  values ('+9198115700' || p_id, 'outbound', 'template', p_status::public.wa_status, 2, 'appointment_reminder',
          p_key || pg_temp.a(p_id), pg_temp.a(p_id), now() - p_ago, now() - p_ago);
$$;
create function pg_temp.has(p_key text, p_id text) returns boolean language sql as $$
  select exists (select 1 from public.wa_messages where dedupe_key = p_key || pg_temp.a(p_id))
$$;

------------------------------------------------------------------------------
-- First reminder: only while waiting for a YES
------------------------------------------------------------------------------
select pg_temp.book('01', 20);
select pg_temp.book('02', 20, 'confirmed');
-- Second-reminder cases (their first reminder already went out).
select pg_temp.book('03', 10);                      select pg_temp.sent('reminder:', '03');
select pg_temp.book('04', 10);                      select pg_temp.sent('reminder:', '04', p_ago => '1 hour');
select pg_temp.book('05', 10, p_booked => '1 hour'); select pg_temp.sent('reminder:', '05', p_ago => '3 hours');
select pg_temp.book('06', 10, 'confirmed');         select pg_temp.sent('reminder:', '06');
select pg_temp.book('07', 14);                      select pg_temp.sent('reminder:', '07');
select pg_temp.book('08', 10);                      select pg_temp.sent('reminder:', '08', 'failed');

select is(public.wa_due_reminders(), 2, 'two sent: a first reminder and a second one');
select ok(pg_temp.has('reminder:', '01'), 'waiting for a YES: gets the reminder');
select ok(not pg_temp.has('reminder:', '02'), 'already said YES: no reminder');

------------------------------------------------------------------------------
-- Second reminder: still no answer, within 12 h, first one reached them 2+ hours ago
------------------------------------------------------------------------------
select ok(pg_temp.has('reminder2:', '03'), 'no answer: the second reminder');
select is((select purpose from public.wa_messages where dedupe_key = 'reminder2:' || pg_temp.a('03')), 'appointment_reminder',
  'with the same approved reminder template');
select ok(not pg_temp.has('reminder2:', '04'), 'not when the first one went out under 2 hours ago');
select ok(not pg_temp.has('reminder2:', '05'), 'not for a booking made inside the 12 hours');
select ok(not pg_temp.has('reminder2:', '06'), 'not when they said YES');
select ok(not pg_temp.has('reminder2:', '07'), 'not before the 12 hours');
select ok(not pg_temp.has('reminder2:', '08'), 'not when the first one failed');
select is(public.wa_due_reminders(), 0, 'once only');

------------------------------------------------------------------------------
-- Auto-cancel waits for the second reminder
------------------------------------------------------------------------------
select is(private.appointment_auto_cancel(), 0, 'second reminder not delivered yet: nothing auto-cancelled');
update public.wa_messages set status = 'delivered', created_at = now() - interval '3 hours', scheduled_for = now() - interval '3 hours'
 where dedupe_key = 'reminder2:' || pg_temp.a('03');
select is(private.appointment_auto_cancel(), 1, '2 hours after the second reminder: auto-cancelled');
select is((select status::text from public.appointments where id = pg_temp.a('03')), 'cancelled', 'that is the one');

-- Second reminder off: as before, the first reminder is the last one.
update public.app_settings set value = value || '{"second_reminder_hours_before": 0}' where section = 'appointments';
select pg_temp.book('09', 10);  select pg_temp.sent('reminder:', '09');
select is(public.wa_due_reminders(), 0, 'second reminder off: none sent');
select is(private.appointment_auto_cancel(), 1, 'and auto-cancel goes by the first reminder');
update public.app_settings set value = value || '{"second_reminder_hours_before": 12}' where section = 'appointments';

------------------------------------------------------------------------------
-- YES → thank-you
------------------------------------------------------------------------------
select pg_temp.book('10', 30);
create temp table r10 as
select public.wa_inbound('{"wa_message_id": "wamid.R57-10", "from": "+919811570010", "kind": "text", "text": "Yes", "action": "confirm"}') r;
select is((select r ->> 'action' from r10), 'confirmed', 'YES confirms the booking');
select is((select r ->> 'bot' from r10), '1', 'and the reply goes out at once');
select is((select body from public.wa_messages where phone_e164 = '+919811570010' and direction = 'outbound' and kind = 'text'),
  format('Thank you! Your appointment at %s on %s at %s is confirmed. See you then.',
         coalesce((select name from public.clinic_settings where branch_code = 'main'), ''),
         to_char(private.ist(now() + interval '30 hours'), 'DD/MM/YYYY'),
         ltrim(to_char(private.ist(now() + interval '30 hours'), 'HH12:MI AM'), '0')),
  'the built-in thank-you, with the date and time');

-- The admin's own text.
update public.app_settings set value = value || '{"confirm_reply": "Hi {name}, see you on {date} with {doctor}."}' where section = 'whatsapp';
select pg_temp.book('11', 30);
select public.wa_inbound('{"wa_message_id": "wamid.R57-11", "from": "+919811570011", "kind": "text", "text": "ok", "action": "confirm"}');
select is((select body from public.wa_messages where phone_e164 = '+919811570011' and direction = 'outbound' and kind = 'text'),
  format('Hi Kavya, see you on %s with Dr Fiftyseven.', to_char(private.ist(now() + interval '30 hours'), 'DD/MM/YYYY')),
  'the admin''s text, filled in');

-- Switched off.
update public.app_settings set value = value || '{"send_confirm_reply": false}' where section = 'whatsapp';
select pg_temp.book('12', 30);
select is((public.wa_inbound('{"wa_message_id": "wamid.R57-12", "from": "+919811570012", "kind": "text", "text": "yes", "action": "confirm"}')) ->> 'action',
  'confirmed', 'switched off: YES still confirms');
select is((select count(*)::int from public.wa_messages where phone_e164 = '+919811570012' and direction = 'outbound' and kind = 'text'), 0,
  'but no thank-you');

select * from finish();
rollback;
