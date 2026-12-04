-- Phase 21a: the bot's treatment list comes from the Treatments page; a finished chat shows on the
-- lead (activity, treatment link, empty fields of an open lead filled); conversations show every
-- message to the person's numbers; a deleted lead lets go of its thread.
begin;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(19);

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

create function pg_temp.wa_in(p_from text, p_text text, p_kind text default 'text', p_action text default null,
                              p_reply text default null)
returns jsonb
language sql
as $$
  select public.wa_inbound(jsonb_build_object('wa_message_id', 'wamid.bot46.' || gen_random_uuid(), 'from', p_from, 'kind', p_kind,
                                              'text', p_text, 'action', p_action, 'reply_id', p_reply));
$$;
create function pg_temp.session(p_phone text)
returns public.wa_bot_sessions
language sql
as $$
  select * from public.wa_bot_sessions where phone_e164 = p_phone order by started_at desc, id limit 1;
$$;
grant execute on function pg_temp.session(text) to authenticated;
grant select on public.wa_bot_sessions to authenticated;

insert into auth.users (id, email) values ('46464646-0000-4000-a000-00000000000a', 'bot46-admin@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('46464646-0000-4000-a000-00000000000a', 'admin', 'Bot46 Admin', 'bot46admin');

insert into public.app_settings (section, value) values ('whatsapp', '{"enabled": true, "templates_enabled": true}')
on conflict (section) do update set value = public.app_settings.value || excluded.value;
insert into public.app_settings (section, value) values
  ('wa_bot', '{"enabled": true, "daily_chat_limit": 5, "products": ["Old list A", "Old list B"]}')
on conflict (section) do update set value = excluded.value;

------------------------------------------------------------------------------
-- Where the list comes from
------------------------------------------------------------------------------
update public.treatment_templates set show_in_whatsapp = false;
select is(private.wa_bot_products(), array['Old list A', 'Old list B'], 'no treatment ticked: the old settings list');

insert into public.treatment_templates (id, name, category, show_in_whatsapp, whatsapp_label, active) values
  ('46464646-1111-4000-a000-000000000001', 'Zb46 Rhinoplasty', 'procedure', true, null, true),
  ('46464646-1111-4000-a000-000000000002', 'Zb46 Hair PRP therapy with groth factor concentrate', 'procedure', true, null, true),
  ('46464646-1111-4000-a000-000000000003', 'Zb46 Botox face and forehead', 'procedure', true, 'Zb46 Botox', true),
  ('46464646-1111-4000-a000-000000000004', 'Zb46 Hidden one', 'procedure', false, null, true),
  ('46464646-1111-4000-a000-000000000005', 'Zb46 Old one', 'procedure', true, null, false);

select is(private.wa_bot_products(),
          array['Zb46 Botox', 'Zb46 Hair PRP therapy with gro', 'Zb46 Rhinoplasty'],
          'ticked active treatments, name order, short name or the name cut to 30 letters');

select pg_temp.login('46464646-0000-4000-a000-00000000000a');
select is(public.wa_bot_product_source() -> 'from_treatments', 'true'::jsonb, 'admin sees the list comes from Treatments');
select pg_temp.login(null);

------------------------------------------------------------------------------
-- A finished chat on a new number
------------------------------------------------------------------------------
select pg_temp.wa_in('+919811046001', 'Hi');
select pg_temp.wa_in('+919811046001', 'Meera Iyer');
select pg_temp.wa_in('+919811046001', '3');
select is((pg_temp.session('+919811046001')).products, array['Zb46 Rhinoplasty'], 'number 3 = the third treatment on the list');
select pg_temp.wa_in('+919811046001', 'Indiranagar');
select pg_temp.wa_in('+919811046001', 'Confirm', 'button_reply', 'confirm', 'bot_confirm');
select is((pg_temp.session('+919811046001')).status, 'confirmed', 'chat confirmed');

select is((select treatment_template_id from public.leads where id = (pg_temp.session('+919811046001')).lead_id),
          '46464646-1111-4000-a000-000000000001'::uuid, 'one treatment chosen: the lead is linked to it');
select is((select treatment_text from public.leads where id = (pg_temp.session('+919811046001')).lead_id),
          'Zb46 Rhinoplasty', 'and keeps the text');
select ok(exists (select 1 from public.lead_activities a where a.lead_id = (pg_temp.session('+919811046001')).lead_id
                    and a.kind = 'whatsapp_bot' and a.data ->> 'location' = 'Indiranagar'
                    and a.data -> 'products' = '["Zb46 Rhinoplasty"]' and a.data ->> 'name' = 'Meera Iyer'),
  'a "WhatsApp chat" activity with name, treatments and area');

select pg_temp.login('46464646-0000-4000-a000-00000000000a');
select is(public.lead_sheet_row((pg_temp.session('+919811046001')).lead_id) ->> 'treatment', 'Zb46 Rhinoplasty',
  'the sheet row carries the treatment');
select pg_temp.login(null);

------------------------------------------------------------------------------
-- Two treatments: no single link, both in the text
------------------------------------------------------------------------------
select pg_temp.wa_in('+919811046002', 'Hello');
select pg_temp.wa_in('+919811046002', 'Ravi Kumar');
select pg_temp.wa_in('+919811046002', '1, 3');
select pg_temp.wa_in('+919811046002', 'Whitefield');
select pg_temp.wa_in('+919811046002', 'Confirm', 'button_reply', 'confirm', 'bot_confirm');
select is((select (treatment_template_id, treatment_text)::text from public.leads where id = (pg_temp.session('+919811046002')).lead_id),
          '(,"Zb46 Botox, Zb46 Rhinoplasty")', 'two treatments: text only');

------------------------------------------------------------------------------
-- A lead made while the chat was on: its empty fields are filled
------------------------------------------------------------------------------
select pg_temp.wa_in('+919811046003', 'Hi');
select pg_temp.wa_in('+919811046003', 'Divya');
select pg_temp.wa_in('+919811046003', '2');
select pg_temp.wa_in('+919811046003', 'Jayanagar');
select private.lead_insert('{"name": "Divya S", "phone": "+919811046003"}'::jsonb, '46464646-3333-4000-a000-000000000003', 'web');
select pg_temp.wa_in('+919811046003', 'Confirm', 'button_reply', 'confirm', 'bot_confirm');
select is((pg_temp.session('+919811046003')).lead_id, '46464646-3333-4000-a000-000000000003'::uuid, 'the open lead is used');
select is((select (treatment_text, comments1)::text from public.leads where id = '46464646-3333-4000-a000-000000000003'),
          '("Zb46 Hair PRP therapy with gro","WhatsApp chat — area / city: Jayanagar")', 'its empty treatment and remarks are filled');
select ok(exists (select 1 from public.lead_activities where lead_id = '46464646-3333-4000-a000-000000000003'
                    and kind = 'enquired_again' and data ->> 'via' = 'whatsapp_bot' and data ->> 'location' = 'Jayanagar'),
  '"Enquired again" carries the chat''s answers');

------------------------------------------------------------------------------
-- Conversations: the bot chat stays visible after the lead becomes a patient
------------------------------------------------------------------------------
insert into public.patients (id, uhid, full_name, phone_e164) values
  ('46464646-2222-4000-a000-000000000001', 'BOT46-1', 'Meera Iyer', '+919811046001');
select pg_temp.login('46464646-0000-4000-a000-00000000000a');
select ok(jsonb_array_length(public.wa_thread('46464646-2222-4000-a000-000000000001', null, null, 100) -> 'items')
          >= (select count(*) from public.wa_messages where phone_last10 = '9811046001'),
  'the patient''s conversation shows the bot chat stamped with the lead');
select ok(exists (select 1 from jsonb_array_elements(public.wa_thread('46464646-2222-4000-a000-000000000001', null, null, 100) -> 'items') e
                  where e.value ->> 'body' like 'Thank you, Meera Iyer%'),
  'including the bot''s thank-you');
select pg_temp.login(null);

-- Another patient on a shared number stays out.
insert into public.patients (id, uhid, full_name, phone_e164) values
  ('46464646-2222-4000-a000-000000000002', 'BOT46-2', 'Sister', '+919811046009'),
  ('46464646-2222-4000-a000-000000000003', 'BOT46-3', 'Brother', '+919811046009');
insert into public.wa_messages (patient_id, phone_e164, direction, kind, body, purpose, status)
values ('46464646-2222-4000-a000-000000000002', '+919811046009', 'outbound', 'text', 'For the sister only', 'manual', 'sent');
select pg_temp.login('46464646-0000-4000-a000-00000000000a');
select is(jsonb_array_length(public.wa_thread('46464646-2222-4000-a000-000000000003', null, null, 100) -> 'items'), 0,
  'a message to another patient on the same number is not shown');
select pg_temp.login(null);

------------------------------------------------------------------------------
-- A deleted lead lets go of its thread
------------------------------------------------------------------------------
select is((select lead_id from public.wa_threads where phone_e164 = '+919811046002'),
          (pg_temp.session('+919811046002')).lead_id, 'the thread belongs to the bot''s lead');
update public.leads set deleted_at = now(), deleted_reason = 'test' where id = (pg_temp.session('+919811046002')).lead_id;
select is((select lead_id from public.wa_threads where phone_e164 = '+919811046002'), null, 'deleted: the thread is free');
select pg_temp.login('46464646-0000-4000-a000-00000000000a');
select ok(jsonb_array_length(public.wa_number_thread('+919811046002') -> 'items') > 0,
  'the number''s conversation still shows the deleted lead''s chat');
select pg_temp.login(null);

select * from finish();
rollback;
