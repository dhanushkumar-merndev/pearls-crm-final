-- Edit a payment (owner 09/12/2026): a bill paid ₹200 cash becomes ₹500 UPI on the same bill and the
-- same receipt; reason needed; old values kept; never more than the bill; advance can't go below
-- what was refunded; EMI amounts stay; sales can't.
begin;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(22);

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
  ('55555555-0000-4000-a000-0000000000b1', 'p55-rec@staff.invalid'),
  ('55555555-0000-4000-a000-0000000000c1', 'p55-sales@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('55555555-0000-4000-a000-0000000000b1', 'receptionist', 'P55 Rec', 'p55rec'),
  ('55555555-0000-4000-a000-0000000000c1', 'sales_executive', 'P55 Sales', 'p55sales');
insert into public.patients (id, uhid, full_name, phone_e164) values
  ('55555555-1111-4000-a000-000000000001', 'P55-1', 'P55 Patient', '+919811055001');
update public.app_settings set value = value || '{"round_to_rupee": false}' where section = 'billing';
create temp table k on commit drop as
  select (select id from public.lookup_values where kind = 'payment_mode' and code = 'upi') as upi,
         (select id from public.lookup_values where kind = 'payment_mode' and code = 'cash') as cash,
         (select id from public.lookup_values where kind = 'payment_mode' and code = 'emi_finance') as fin,
         (select id from public.lookup_values where kind = 'bill_category' and code = 'procedure') as cat;
grant select on k to authenticated;
create function pg_temp.v(p_id uuid) returns integer language sql as $$ select version from public.bills where id = p_id $$;
grant execute on function pg_temp.v(uuid) to authenticated;
create function pg_temp.due(p_id uuid) returns bigint language sql security definer set search_path = '' as $$
  select private.bill_outstanding(p_id) $$;
grant execute on function pg_temp.due(uuid) to authenticated;
create function pg_temp.credit() returns bigint language sql security definer set search_path = '' as $$
  select private.patient_credit('55555555-1111-4000-a000-000000000001') $$;
grant execute on function pg_temp.credit() to authenticated;

-- A ₹800 bill, ₹200 paid in cash (a receipt for the bill).
select pg_temp.login('55555555-0000-4000-a000-0000000000b1');
select public.create_bill('procedure_receipt', '55555555-1111-4000-a000-000000000001', '{}', '55555555-3333-4000-a000-000000000001');
select public.save_bill('55555555-3333-4000-a000-000000000001', '{}',
  jsonb_build_array(jsonb_build_object('description', 'Peel', 'category_id', (select cat from k), 'rate_paise', 80000,
                                       'qty', 1, 'discount_type', 'amount', 'discount_value', 0, 'gst_rate_bp', 0)),
  pg_temp.v('55555555-3333-4000-a000-000000000001'));
select public.finalize_bill('55555555-3333-4000-a000-000000000001', pg_temp.v('55555555-3333-4000-a000-000000000001'));
select public.receive_payment(jsonb_build_object('patient_id', '55555555-1111-4000-a000-000000000001',
  'bill_id', '55555555-3333-4000-a000-000000000001',
  'splits', jsonb_build_array(jsonb_build_object('mode_id', (select cash from k), 'amount_paise', 20000))),
  '55555555-5555-4000-a000-000000000001');
create temp table pay on commit drop as select id from public.payments where receipt_id = '55555555-5555-4000-a000-000000000001';
grant select on pay to authenticated;

select is((select jsonb_array_length(public.bill_payments('55555555-3333-4000-a000-000000000001'))), 1, 'the bill shows its payment');
select is(pg_temp.due('55555555-3333-4000-a000-000000000001'), 60000::bigint, '₹600 still due');

------------------------------------------------------------------------------
-- ₹200 cash → ₹500 UPI
------------------------------------------------------------------------------
select throws_ok($$ select public.edit_payment((select id from pay), jsonb_build_object('amount_paise', 50000), 'x') $$,
  'P0001', 'reason_required', 'a reason is needed');
select is((public.edit_payment((select id from pay),
            jsonb_build_object('mode_id', (select upi from k), 'amount_paise', 50000, 'reference', 'UPI-55'), 'typed the wrong mode'))
            ->> 'amount_paise', '50000', 'reception changes ₹200 cash to ₹500 UPI');
select is((select (m.code, p.reference)::text from public.payments p join public.lookup_values m on m.id = p.mode_id
           where p.id = (select id from pay)), '(upi,UPI-55)', 'mode and reference changed');
select is(pg_temp.due('55555555-3333-4000-a000-000000000001'), 30000::bigint, 'the same bill now owes ₹300');
select is((select sum(amount_paise) from public.payment_allocations where payment_id = (select id from pay)), 50000::numeric,
  'all ₹500 is on the bill');
select is((select total_paise from public.payment_receipts where id = '55555555-5555-4000-a000-000000000001'), 50000::bigint,
  'the receipt (same number) now says ₹500');
select is((public.payment_detail((select id from pay)) -> 'history' -> 0 -> 'before' ->> 'amount_paise'), '20000',
  'the old ₹200 is kept with the reason');
select is((public.payment_detail((select id from pay)) ->> 'max_paise'), '80000', 'it can become at most the bill''s ₹800');

select throws_ok($$ select public.edit_payment((select id from pay), jsonb_build_object('amount_paise', 90000), 'too much now') $$,
  'P0001', 'over_allocated', 'never more than the bill');
select is((public.edit_payment((select id from pay), jsonb_build_object('amount_paise', 80000), 'paid in full')) ->> 'amount_paise',
  '80000', 'up to the whole bill');
select is(pg_temp.due('55555555-3333-4000-a000-000000000001'), 0::bigint, 'nothing due');
select is((public.edit_payment((select id from pay), jsonb_build_object('amount_paise', 10000), 'only ₹100 came')) ->> 'amount_paise',
  '10000', 'smaller again');
select is(pg_temp.due('55555555-3333-4000-a000-000000000001'), 70000::bigint, 'the bill owes ₹700 again');
select throws_ok($$ select public.edit_payment((select id from pay), jsonb_build_object('mode_id', (select fin from k)), 'finance') $$,
  'P0001', 'emi_finance_mode', 'not to the finance company''s mode');

------------------------------------------------------------------------------
-- An advance of ₹1,000 with ₹600 refunded can't drop below ₹600
------------------------------------------------------------------------------
select public.add_payment(jsonb_build_object('patient_id', '55555555-1111-4000-a000-000000000001', 'kind', 'advance',
  'mode_id', (select cash from k), 'amount_paise', 100000), '55555555-6666-4000-a000-000000000001');
select public.add_payment(jsonb_build_object('patient_id', '55555555-1111-4000-a000-000000000001', 'kind', 'refund',
  'mode_id', (select cash from k), 'amount_paise', 60000), '55555555-6666-4000-a000-000000000002');
select throws_ok($$ select public.edit_payment('55555555-6666-4000-a000-000000000001', jsonb_build_object('amount_paise', 50000), 'less advance') $$,
  'P0001', 'over_allocated', 'an advance can''t go below what was refunded');
select is((public.edit_payment('55555555-6666-4000-a000-000000000001', jsonb_build_object('amount_paise', 70000), 'was ₹700')) ->> 'amount_paise',
  '70000', 'down to the refunded amount + a bit is fine');
select is(pg_temp.credit(), 10000::bigint, 'advance left: ₹100');

------------------------------------------------------------------------------
-- EMI amounts stay; others can't edit
------------------------------------------------------------------------------
select public.start_treatment('{"patient_id":"55555555-1111-4000-a000-000000000001","name":"P55 Surgery","sessions":1,
  "price_paise":10000000,"agreed_price_paise":10000000}', '55555555-4444-4000-a000-000000000001');
select public.receive_payment(jsonb_build_object('patient_id', '55555555-1111-4000-a000-000000000001',
  'treatment_id', '55555555-4444-4000-a000-000000000001',
  'splits', jsonb_build_array(jsonb_build_object('mode_id', (select upi from k), 'amount_paise', 1000000, 'part', 'down')),
  'emi', jsonb_build_object('provider', 'Finance Co', 'approved_paise', 6000000, 'down_paise', 1000000)),
  '55555555-5555-4000-a000-000000000002');
select throws_ok($$ select public.edit_payment((select id from public.payments where receipt_id = '55555555-5555-4000-a000-000000000002'),
  jsonb_build_object('amount_paise', 500000), 'less down') $$, 'P0001', 'payment_locked', 'an EMI down payment keeps its amount');
select is((public.edit_payment((select id from public.payments where receipt_id = '55555555-5555-4000-a000-000000000002'),
  jsonb_build_object('mode_id', (select cash from k)), 'was cash')) -> 'mode' ->> 'id', (select cash::text from k),
  'its mode can change');

select pg_temp.login('55555555-0000-4000-a000-0000000000c1');
select throws_ok($$ select public.edit_payment((select id from pay), jsonb_build_object('amount_paise', 20000), 'sales try') $$,
  'P0001', 'not_allowed', 'sales can''t edit payments');

select * from finish();
rollback;
