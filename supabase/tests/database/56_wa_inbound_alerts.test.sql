-- WhatsApp alerts (owner 09/12/2026): a patient's message → reception + admin; a new number → admin +
-- sales manager; a lead with no salesperson → sales manager + admin; a lead's own salesperson as before;
-- the chat bot's conversation and booking answers alert nobody; a burst rings once.
begin;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(9);

-- Counts look only at this test's staff (usernames w56…).
insert into auth.users (id, email) values
  ('56565656-0000-4000-a000-0000000000a1', 'w56-admin@staff.invalid'),
  ('56565656-0000-4000-a000-0000000000b1', 'w56-rec@staff.invalid'),
  ('56565656-0000-4000-a000-0000000000c1', 'w56-mgr@staff.invalid'),
  ('56565656-0000-4000-a000-0000000000d1', 'w56-sales@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('56565656-0000-4000-a000-0000000000a1', 'admin', 'W56 Admin', 'w56admin'),
  ('56565656-0000-4000-a000-0000000000b1', 'receptionist', 'W56 Rec', 'w56rec'),
  ('56565656-0000-4000-a000-0000000000c1', 'sales_manager', 'W56 Mgr', 'w56mgr'),
  ('56565656-0000-4000-a000-0000000000d1', 'sales_executive', 'W56 Sales', 'w56sales');
insert into public.app_settings (section, value) values ('wa_bot', '{"enabled": false}')
on conflict (section) do update set value = public.app_settings.value || excluded.value;
insert into public.patients (id, uhid, full_name, phone_e164) values
  ('56565656-1111-4000-a000-000000000001', 'W56-1', 'W56 Patient', '+919811056001');
insert into public.leads (id, name, phone_e164, assigned_to) values
  ('56565656-2222-4000-a000-000000000001', 'W56 Own Lead', '+919811056002', '56565656-0000-4000-a000-0000000000d1'),
  ('56565656-2222-4000-a000-000000000002', 'W56 Pool Lead', '+919811056003', null);

create function pg_temp.got(p_phone text) returns text language sql as $$
  select coalesce(string_agg(s.username, ',' order by s.username), '')
  from public.notifications n join public.staff s on s.id = n.recipient_id
  where n.type = 'whatsapp_reply' and s.username like 'w56%' and n.link like '%' || replace(p_phone, '+', '%2B')
$$;
create function pg_temp.msg(p_id text, p_from text, p_text text, p_action text default null) returns void language sql as $$
  select null::void from (select public.wa_inbound(jsonb_strip_nulls(jsonb_build_object(
    'wa_message_id', p_id, 'from', p_from, 'kind', 'text', 'text', p_text, 'action', p_action)))) x
$$;

-- The alerts are made when the message is saved for good: SET CONSTRAINTS … IMMEDIATE does that here.
select pg_temp.msg('wamid.w56.1', '+919811056001', 'Is the clinic open?');
set constraints all immediate;
set constraints all deferred;
select is(pg_temp.got('+919811056001'), 'w56admin,w56rec', 'a patient''s message → reception + admin');
select is((select title || ' | ' || link from public.notifications where type = 'whatsapp_reply'
           and recipient_id = '56565656-0000-4000-a000-0000000000b1' limit 1),
          'WhatsApp: W56 Patient | /whatsapp?c=%2B919811056001', 'named, and opens the chat in the inbox');

select pg_temp.msg('wamid.w56.2', '+919811056001', 'Hello?');
set constraints all immediate;
set constraints all deferred;
select is((select count(*)::int from public.notifications n join public.staff s on s.id = n.recipient_id
           where n.type = 'whatsapp_reply' and s.username like 'w56%' and n.link like '%056001'), 2,
  'a second message within 5 minutes rings no one again');

select pg_temp.msg('wamid.w56.3', '+919811056009', 'Price of laser?');
set constraints all immediate;
set constraints all deferred;
select is(pg_temp.got('+919811056009'), 'w56admin,w56mgr', 'a number not in the CRM → admin + sales manager');

select pg_temp.msg('wamid.w56.4', '+919811056003', 'Call me');
set constraints all immediate;
set constraints all deferred;
select is(pg_temp.got('+919811056003'), 'w56admin,w56mgr', 'a lead with no salesperson → sales manager + admin');

select pg_temp.msg('wamid.w56.5', '+919811056002', 'Any offer?');
set constraints all immediate;
set constraints all deferred;
select is((select string_agg(s.username, ',') from public.notifications n join public.staff s on s.id = n.recipient_id
           where n.type = 'whatsapp_reply' and s.username like 'w56%' and n.link = '/leads/56565656-2222-4000-a000-000000000001'),
          'w56sales', 'a lead''s own salesperson only (as before)');
select is(pg_temp.got('+919811056002'), '', 'nobody else for an owned lead');

-- A YES to a booking: the booking's own alerts, not this one.
select pg_temp.msg('wamid.w56.6', '+919811056008', 'Yes', 'confirm');
update public.wa_messages set action = 'confirmed' where wa_message_id = 'wamid.w56.6';
set constraints all immediate;
set constraints all deferred;
select is(pg_temp.got('+919811056008'), '', 'a booking answer alerts nobody here');

-- The chat bot talking to a new number: no alert while it asks.
update public.app_settings set value = value || '{"enabled": true, "products": ["Acne care"], "daily_chat_limit": 50}'
 where section = 'wa_bot';
insert into public.app_settings (section, value) values ('whatsapp', '{"enabled": true}')
on conflict (section) do update set value = public.app_settings.value || excluded.value;
select pg_temp.msg('wamid.w56.7', '+919811056007', 'Hi');
set constraints all immediate;
set constraints all deferred;
select is(pg_temp.got('+919811056007') || '/' || (select count(*) from public.wa_bot_sessions where phone_e164 = '+919811056007')::text,
  '/1', 'the bot answers a new number: no alert yet');

select * from finish();
rollback;
