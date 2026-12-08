-- Care → "Make bill" (owner 05/12/2026): one Surgery bill already filled with the treatment.
begin;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(16);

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

insert into auth.users (id, email) values
  ('52525252-0000-4000-a000-0000000000b1', 'b52-rec@staff.invalid'),
  ('52525252-0000-4000-a000-0000000000c1', 'b52-sales@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('52525252-0000-4000-a000-0000000000b1', 'receptionist', 'B52 Rec', 'b52rec'),
  ('52525252-0000-4000-a000-0000000000c1', 'sales_executive', 'B52 Sales', 'b52sales');
insert into public.patients (id, uhid, full_name, phone_e164) values
  ('52525252-1111-4000-a000-000000000001', 'B52-1', 'B52 Patient', '+919811052001');
-- A Service with the treatment's name gives the line its GST and SAC.
insert into public.services (id, name, category_id, default_price_paise, sac, gst_rate_bp)
values ('52525252-3333-4000-a000-000000000001', 'B52 Laser', (select id from public.lookup_values where kind = 'bill_category' and code = 'procedure'),
        3000000, '999722', 1800);

create function pg_temp.line(p_bill uuid) returns text language sql as $$
  select concat_ws(' | ', i.kind, i.description, i.rate_paise, i.qty::int, i.gst_rate_bp, coalesce(i.hsn_sac, '-'))
  from public.bill_items i where i.bill_id = p_bill order by i.line_no limit 1 $$;
create function pg_temp.sessions(p_t uuid) returns setof uuid language sql as $$
  select id from public.treatment_sessions where treatment_id = p_t order by seq $$;
grant execute on function pg_temp.line(uuid), pg_temp.sessions(uuid) to authenticated;

select pg_temp.login('52525252-0000-4000-a000-0000000000b1');

------------------------------------------------------------------------------
-- Package: agreed ₹25,000 → one line at ₹25,000 with the Service's GST and SAC
------------------------------------------------------------------------------
select public.start_treatment('{"patient_id":"52525252-1111-4000-a000-000000000001","name":"B52 Laser","sessions":3,
  "price_paise":3000000,"agreed_price_paise":2500000}', '52525252-4444-4000-a000-000000000001');
select is((public.bill_treatment('52525252-4444-4000-a000-000000000001', '52525252-2222-4000-a000-000000000001')) ->> 'id',
  '52525252-2222-4000-a000-000000000001', 'Make bill makes a Surgery bill');
select pg_temp.login(null);
select is(pg_temp.line('52525252-2222-4000-a000-000000000001'), 'service | B52 Laser | 2500000 | 1 | 1800 | 999722',
  'filled: the treatment name at the agreed price, with the Service''s GST and SAC');
select is((select (bill_type, status, treatment_id)::text from public.bills where id = '52525252-2222-4000-a000-000000000001'),
  '(procedure_receipt,draft,52525252-4444-4000-a000-000000000001)', 'a draft Surgery bill linked to the treatment');
select pg_temp.login('52525252-0000-4000-a000-0000000000b1');
select is((public.bill_treatment('52525252-4444-4000-a000-000000000001', '52525252-2222-4000-a000-000000000001')) ->> 'id',
  '52525252-2222-4000-a000-000000000001', 'a retry gives the same bill');
select is((public.bill_treatment('52525252-4444-4000-a000-000000000001', gen_random_uuid())) ->> 'id',
  '52525252-2222-4000-a000-000000000001', 'a second press opens the draft instead of making another');
select is((select count(*)::int from public.bills where treatment_id = '52525252-4444-4000-a000-000000000001'), 1, 'still one bill');
select pg_temp.login(null);
select is((select private.treatment_money(t) -> 'to_bill' ->> 'draft_bill_id' from public.patient_treatments t
           where t.id = '52525252-4444-4000-a000-000000000001'), '52525252-2222-4000-a000-000000000001',
  'the card knows the draft to open');
select pg_temp.login('52525252-0000-4000-a000-0000000000b1');

select public.finalize_bill('52525252-2222-4000-a000-000000000001',
  (select version from public.bills where id = '52525252-2222-4000-a000-000000000001'));
select throws_ok($$ select public.bill_treatment('52525252-4444-4000-a000-000000000001', gen_random_uuid()) $$,
  'P0001', 'treatment_fully_billed', 'after the bill is finalized there is nothing left to bill');

------------------------------------------------------------------------------
-- Per session: ₹2,000 a session, 2 done → qty 2; the third done later → qty 1
------------------------------------------------------------------------------
select public.start_treatment('{"patient_id":"52525252-1111-4000-a000-000000000001","name":"B52 Peel","sessions":3,
  "pricing":"per_session","price_paise":200000}', '52525252-4444-4000-a000-000000000002');
select throws_ok($$ select public.bill_treatment('52525252-4444-4000-a000-000000000002', gen_random_uuid()) $$,
  'P0001', 'treatment_fully_billed', 'no session done yet: nothing to bill');
select public.set_session_status(s, 'done') from (select s from pg_temp.sessions('52525252-4444-4000-a000-000000000002') s limit 2) x;
select public.bill_treatment('52525252-4444-4000-a000-000000000002', '52525252-2222-4000-a000-000000000002');
select pg_temp.login(null);
select is(pg_temp.line('52525252-2222-4000-a000-000000000002'), 'custom | B52 Peel | 200000 | 2 | 0 | -',
  'two done sessions on one line; no Service → Procedure at GST 0');
select is((select sessions_billed from public.bills where id = '52525252-2222-4000-a000-000000000002'), 2, 'the bill counts its 2 sessions');
select pg_temp.login('52525252-0000-4000-a000-0000000000b1');
select public.finalize_bill('52525252-2222-4000-a000-000000000002',
  (select version from public.bills where id = '52525252-2222-4000-a000-000000000002'));
select public.set_session_status(s, 'done') from (select s from pg_temp.sessions('52525252-4444-4000-a000-000000000002') s offset 2) x;
select public.bill_treatment('52525252-4444-4000-a000-000000000002', '52525252-2222-4000-a000-000000000003');
select pg_temp.login(null);
select is(pg_temp.line('52525252-2222-4000-a000-000000000003'), 'custom | B52 Peel | 200000 | 1 | 0 | -',
  'the next bill has only the session not billed yet');
select pg_temp.login('52525252-0000-4000-a000-0000000000b1');

------------------------------------------------------------------------------
-- Refused
------------------------------------------------------------------------------
select public.start_treatment('{"patient_id":"52525252-1111-4000-a000-000000000001","name":"B52 Dup","sessions":1,
  "price_paise":100000}', '52525252-4444-4000-a000-000000000003');
select public.update_treatment('52525252-4444-4000-a000-000000000003', '{"status":"cancelled"}',
  (select version from public.patient_treatments where id = '52525252-4444-4000-a000-000000000003'), 'started by mistake');
select throws_ok($$ select public.bill_treatment('52525252-4444-4000-a000-000000000003', gen_random_uuid()) $$,
  'P0001', 'invalid_input', 'a cancelled treatment is not billed');
select throws_ok($$ select public.receive_payment(jsonb_build_object('patient_id', '52525252-1111-4000-a000-000000000001',
  'treatment_id', '52525252-4444-4000-a000-000000000003', 'splits', jsonb_build_array(jsonb_build_object(
    'mode_id', (select id from public.lookup_values where kind = 'payment_mode' and code = 'cash'), 'amount_paise', 100))),
  gen_random_uuid()) $$, 'P0001', 'invalid_input', 'no payment for a cancelled treatment');
select throws_ok($$ select public.bill_treatment('52525252-4444-4000-a000-000000000001', null) $$,
  'P0001', 'invalid_input', 'needs a client id');
select pg_temp.login('52525252-0000-4000-a000-0000000000c1');
select throws_ok($$ select public.bill_treatment('52525252-4444-4000-a000-000000000001', gen_random_uuid()) $$,
  'P0001', 'not_allowed', 'sales can''t make bills');

select * from finish();
rollback;
