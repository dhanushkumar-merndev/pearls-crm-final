-- Phase 21c: receipts for a treatment / bill, split over modes, on a past day; EMI with the owner's
-- numbers (agreed 1,00,000 · approved 60,000 · down 10,000 → finance 50,000, remaining 40,000).
begin;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(37);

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
  ('48484848-0000-4000-a000-0000000000b1', 'r48-rec@staff.invalid'),
  ('48484848-0000-4000-a000-0000000000a1', 'r48-admin@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('48484848-0000-4000-a000-0000000000b1', 'receptionist', 'R48 Rec', 'r48rec'),
  ('48484848-0000-4000-a000-0000000000a1', 'admin', 'R48 Admin', 'r48admin');
insert into public.patients (id, uhid, full_name, phone_e164) values
  ('48484848-1111-4000-a000-000000000001', 'R48-1', 'R48 Patient', '+919811048001');
update public.app_settings set value = value || '{"round_to_rupee": false}' where section = 'billing';
create temp table k on commit drop as
  select (select id from public.lookup_values where kind = 'payment_mode' and code = 'upi') as upi,
         (select id from public.lookup_values where kind = 'payment_mode' and code = 'cash') as cash,
         (select id from public.lookup_values where kind = 'payment_mode' and code = 'card') as card,
         (select id from public.lookup_values where kind = 'payment_mode' and code = 'emi_finance') as fin,
         (select id from public.lookup_values where kind = 'bill_category' and code = 'procedure') as cat,
         (now() at time zone 'Asia/Kolkata')::date as today;
grant select on k to authenticated;
create function pg_temp.money(p_t uuid) returns jsonb language sql as $$
  select private.treatment_money(t) from public.patient_treatments t where t.id = p_t $$;

select pg_temp.login('48484848-0000-4000-a000-0000000000b1');
-- Rhinoplasty, agreed ₹1,00,000.
select public.start_treatment('{"patient_id":"48484848-1111-4000-a000-000000000001","name":"R48 Rhinoplasty","sessions":1,
  "price_paise":12000000,"agreed_price_paise":10000000}', '48484848-4444-4000-a000-000000000001');

------------------------------------------------------------------------------
-- EMI: approved 60,000, down payment 10,000 by UPI
------------------------------------------------------------------------------
create temp table r1 on commit drop as select public.receive_payment(jsonb_build_object(
  'patient_id', '48484848-1111-4000-a000-000000000001', 'treatment_id', '48484848-4444-4000-a000-000000000001',
  'splits', jsonb_build_array(jsonb_build_object('mode_id', (select upi from k), 'amount_paise', 1000000, 'reference', 'UPI-123', 'part', 'down')),
  'emi', jsonb_build_object('provider', 'Bajaj Finserv', 'approved_paise', 6000000, 'down_paise', 1000000)),
  '48484848-5555-4000-a000-000000000001') as r;
grant select on r1 to authenticated;
select is((select r ->> 'kind' from r1), 'emi', 'an EMI receipt');
select matches((select r ->> 'receipt_no' from r1), '^RCPT/[0-9]{2}-[0-9]{2}/[0-9]+$', 'numbered RCPT/26-27/n');
select is((select (r ->> 'total_paise')::bigint from r1), 1000000::bigint, 'the down payment is what came in');
select is((select r -> 'lines' -> 0 ->> 'reference' from r1), 'UPI-123', 'with its mode and reference');
select is((select r -> 'lines' -> 0 ->> 'part' from r1), 'down', 'the line says it is the down payment');
select is((select public.treatment_payments('48484848-4444-4000-a000-000000000001') -> 0 ->> 'receipt_no' from r1),
  (select r ->> 'receipt_no' from r1), 'the treatment lists the payment with its receipt');
select pg_temp.login(null);
select is((select e.ref ->> 'treatment' || ' / ' || (e.ref ->> 'emi_part') from private.patient_events('48484848-1111-4000-a000-000000000001') e
           where e.kind = 'payment' limit 1), 'R48 Rhinoplasty / down', 'the payments list knows the treatment and the part');
select pg_temp.login('48484848-0000-4000-a000-0000000000b1');
select pg_temp.login(null);
select is(pg_temp.money('48484848-4444-4000-a000-000000000001') -> 'emi' ->> 'finance_paise', '5000000',
  'the finance company pays approved − down = 50,000');
select is(pg_temp.money('48484848-4444-4000-a000-000000000001') -> 'emi' ->> 'remaining_paise', '4000000',
  'remaining = agreed − approved = 40,000');
select is(pg_temp.money('48484848-4444-4000-a000-000000000001') ->> 'emi_pending_paise', '5000000', '50,000 still to come from finance');
select is(pg_temp.money('48484848-4444-4000-a000-000000000001') ->> 'due_paise', '9000000', 'due 90,000 (finance 50,000 + patient 40,000)');
select pg_temp.login('48484848-0000-4000-a000-0000000000b1');

select is((public.receive_payment('{}', '48484848-5555-4000-a000-000000000001')) ->> 'repeat', 'true', 'a retry records nothing new');
select throws_ok($$ select public.receive_payment(jsonb_build_object(
  'patient_id', '48484848-1111-4000-a000-000000000001', 'treatment_id', '48484848-4444-4000-a000-000000000001',
  'splits', jsonb_build_array(jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 100)),
  'emi', jsonb_build_object('provider', 'X', 'approved_paise', 100, 'down_paise', 0)), gen_random_uuid()) $$,
  'P0001', 'emi_exists', 'one EMI plan per treatment');

-- Finance company pays.
select public.emi_finance_received('48484848-5555-4000-a000-000000000001', (select today from k), 5000000, 'NEFT-9',
                                   '48484848-5555-4000-a000-000000000002');
select is((select (kind, total_paise, emi_plan_id)::text from public.payment_receipts where id = '48484848-5555-4000-a000-000000000002'),
          '(emi_finance,5000000,48484848-5555-4000-a000-000000000001)', 'finance money is its own receipt, tied to the plan');
select throws_ok($$ select public.emi_finance_received('48484848-5555-4000-a000-000000000001', null, 1, null, gen_random_uuid()) $$,
  'P0001', 'over_allocated', 'nothing more is due from finance');

-- The remaining 40,000: 20,000 cash + 20,000 card, five days ago.
create temp table r3 on commit drop as select public.receive_payment(jsonb_build_object(
  'patient_id', '48484848-1111-4000-a000-000000000001', 'treatment_id', '48484848-4444-4000-a000-000000000001',
  'received_on', (select today - 5 from k),
  'splits', jsonb_build_array(jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 2000000),
                              jsonb_build_object('mode_id', (select card from k), 'amount_paise', 2000000))),
  '48484848-5555-4000-a000-000000000003') as r;
grant select on r3 to authenticated;
select is((select jsonb_array_length(r -> 'lines') from r3), 2, 'one receipt, two modes');
select is((select ((r ->> 'received_at')::timestamptz at time zone 'Asia/Kolkata')::date from r3), (select today - 5 from k),
  'dated the day it was paid');
select pg_temp.login(null);
select is(pg_temp.money('48484848-4444-4000-a000-000000000001') ->> 'due_paise', '0', 'nothing due now');
select pg_temp.login('48484848-0000-4000-a000-0000000000b1');

select throws_ok($$ select public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'received_on', (select today + 1 from k), 'splits', jsonb_build_array(jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 100))),
  gen_random_uuid()) $$, 'P0001', 'invalid_input', 'a day in the future is refused');
select throws_ok($$ select public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'splits', '[]'::jsonb), gen_random_uuid()) $$, 'P0001', 'invalid_input', 'no amount, no receipt');

------------------------------------------------------------------------------
-- EMI checks on a second treatment
------------------------------------------------------------------------------
select public.start_treatment('{"patient_id":"48484848-1111-4000-a000-000000000001","name":"R48 Hair","sessions":1,
  "price_paise":5000000,"agreed_price_paise":5000000}', '48484848-4444-4000-a000-000000000002');
select throws_ok($$ select public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'treatment_id', '48484848-4444-4000-a000-000000000002', 'splits', jsonb_build_array(jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 100)),
  'emi', jsonb_build_object('provider', 'X', 'approved_paise', 6000000, 'down_paise', 0)), gen_random_uuid()) $$,
  'P0001', 'emi_over_agreed', 'EMI can''t be more than the agreed amount');
select throws_ok($$ select public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'treatment_id', '48484848-4444-4000-a000-000000000002', 'splits', jsonb_build_array(jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 100)),
  'emi', jsonb_build_object('provider', 'X', 'approved_paise', 3000000, 'down_paise', 3500000)), gen_random_uuid()) $$,
  'P0001', 'emi_down_over_approved', 'the down payment can''t be more than the approved amount');
-- 05/12: every EMI amount says down payment or remaining; the down payment comes in full.
select throws_ok($$ select public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'treatment_id', '48484848-4444-4000-a000-000000000002', 'splits', jsonb_build_array(jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 200000, 'part', 'down')),
  'emi', jsonb_build_object('provider', 'X', 'approved_paise', 3000000, 'down_paise', 500000)), gen_random_uuid()) $$,
  'P0001', 'emi_down_unpaid', 'the whole down payment must come in on the EMI receipt');
select throws_ok($$ select public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'treatment_id', '48484848-4444-4000-a000-000000000002', 'splits', jsonb_build_array(jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 500000)),
  'emi', jsonb_build_object('provider', 'X', 'approved_paise', 3000000, 'down_paise', 500000)), gen_random_uuid()) $$,
  'P0001', 'invalid_input', 'an EMI amount without its part is refused');
select throws_ok($$ select public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'treatment_id', '48484848-4444-4000-a000-000000000002', 'splits', jsonb_build_array(
    jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 500000, 'part', 'down'),
    jsonb_build_object('mode_id', (select upi from k), 'amount_paise', 2000001, 'part', 'remaining')),
  'emi', jsonb_build_object('provider', 'X', 'approved_paise', 3000000, 'down_paise', 500000)), gen_random_uuid()) $$,
  'P0001', 'emi_remaining_over', 'remaining paid now can''t be more than agreed − approved');
select throws_ok($$ select public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'splits', jsonb_build_array(jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 100, 'part', 'down'))), gen_random_uuid()) $$,
  'P0001', 'invalid_input', 'no parts without EMI');
-- 05/12: a cancelled treatment owes nothing (only what its finalized bills still owe).
select public.start_treatment('{"patient_id":"48484848-1111-4000-a000-000000000001","name":"R48 Duplicate","sessions":1,
  "price_paise":2700000,"agreed_price_paise":2700000}', '48484848-4444-4000-a000-000000000009');
select public.update_treatment('48484848-4444-4000-a000-000000000009', '{"status":"cancelled"}',
  (select version from public.patient_treatments where id = '48484848-4444-4000-a000-000000000009'), 'started twice by mistake');
select pg_temp.login(null);
select is(pg_temp.money('48484848-4444-4000-a000-000000000009') ->> 'due_paise', '0', 'a cancelled treatment shows nothing due');
select pg_temp.login('48484848-0000-4000-a000-0000000000b1');
-- 05/12: "EMI – finance company" is never a way the patient pays (it double-counted the finance money).
select throws_ok($$ select public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'treatment_id', '48484848-4444-4000-a000-000000000002', 'splits', jsonb_build_array(jsonb_build_object('mode_id', (select fin from k), 'amount_paise', 500000, 'part', 'down')),
  'emi', jsonb_build_object('provider', 'X', 'approved_paise', 3000000, 'down_paise', 500000, 'finance_paid', true)), gen_random_uuid()) $$,
  'P0001', 'emi_finance_mode', 'the finance company''s mode can''t be chosen in Paid by');
select throws_ok($$ select public.add_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001', 'kind', 'advance',
  'mode_id', (select fin from k), 'amount_paise', 100), gen_random_uuid()) $$,
  'P0001', 'emi_finance_mode', 'nor for an advance or refund');
select is((select count(*)::int from jsonb_array_elements(public.library_search('payment_mode', 'EMI') -> 'items') i
           where i.value ->> 'label' = 'EMI – finance company'), 0, 'the mode picker doesn''t list it');
-- Finance paid at once: one receipt with the down payment and the finance money.
select is((public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'treatment_id', '48484848-4444-4000-a000-000000000002', 'splits', jsonb_build_array(jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 500000, 'part', 'down')),
  'emi', jsonb_build_object('provider', 'HDFC', 'approved_paise', 3000000, 'down_paise', 500000, 'finance_paid', true)),
  '48484848-5555-4000-a000-000000000004')) ->> 'total_paise', '3000000', 'finance paid at once: one receipt of 30,000');
select pg_temp.login(null);
select is(pg_temp.money('48484848-4444-4000-a000-000000000002') ->> 'emi_pending_paise', '0', 'nothing pending from finance');
select pg_temp.login('48484848-0000-4000-a000-0000000000b1');

------------------------------------------------------------------------------
-- A bill: allocated, never more than it owes
------------------------------------------------------------------------------
select public.create_bill('procedure_receipt', '48484848-1111-4000-a000-000000000001', '{}', '48484848-2222-4000-a000-000000000001');
select public.save_bill('48484848-2222-4000-a000-000000000001', '{}', jsonb_build_array(jsonb_build_object('description', 'Peel',
  'category_id', (select cat from k), 'rate_paise', 300000, 'qty', 1, 'discount_type', 'amount', 'discount_value', 0, 'gst_rate_bp', 0)),
  (select version from public.bills where id = '48484848-2222-4000-a000-000000000001'));
select public.finalize_bill('48484848-2222-4000-a000-000000000001', (select version from public.bills where id = '48484848-2222-4000-a000-000000000001'));
select throws_ok($$ select public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'bill_id', '48484848-2222-4000-a000-000000000001', 'splits', jsonb_build_array(jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 300001))),
  gen_random_uuid()) $$, 'P0001', 'over_allocated', 'not more than the bill owes');
select public.receive_payment(jsonb_build_object('patient_id', '48484848-1111-4000-a000-000000000001',
  'bill_id', '48484848-2222-4000-a000-000000000001', 'splits', jsonb_build_array(jsonb_build_object('mode_id', (select upi from k), 'amount_paise', 100000),
                                                                                   jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 200000))),
  '48484848-5555-4000-a000-000000000005');
select is((select sum(amount_paise)::bigint from public.payment_allocations where bill_id = '48484848-2222-4000-a000-000000000001'), 300000::bigint,
  'both modes are allocated to the bill');

------------------------------------------------------------------------------
-- Lists, prints, cancel
------------------------------------------------------------------------------
select is(jsonb_array_length(public.patient_receipts('48484848-1111-4000-a000-000000000001', '48484848-4444-4000-a000-000000000001')), 3,
  'the treatment''s three receipts');
select is(jsonb_array_length(public.treatment_receipts_print('48484848-4444-4000-a000-000000000001') -> 'receipts'), 3,
  'the treatment print has every receipt');
select pg_temp.login('48484848-0000-4000-a000-0000000000a1');
select throws_ok($$ select public.cancel_receipt('48484848-5555-4000-a000-000000000001', 'typed wrong') $$,
  'P0001', 'cancel_finance_first', 'an EMI plan with finance money: cancel that first');

select * from finish();
rollback;
