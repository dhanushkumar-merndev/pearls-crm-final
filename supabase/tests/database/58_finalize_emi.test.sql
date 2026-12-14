-- Finalize with EMI (owner 14/12/2026): the Finalize window starts the treatment's EMI plan and finalizes
-- the bill in one go. Owner's numbers: agreed 1,00,000 · approved 60,000 · down 10,000 → finance 50,000.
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

insert into auth.users (id, email) values
  ('58585858-0000-4000-a000-0000000000b1', 'f58-rec@staff.invalid'),
  ('58585858-0000-4000-a000-0000000000c1', 'f58-sales@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('58585858-0000-4000-a000-0000000000b1', 'receptionist', 'F58 Rec', 'f58rec'),
  ('58585858-0000-4000-a000-0000000000c1', 'sales_executive', 'F58 Sales', 'f58sales');
insert into public.patients (id, uhid, full_name, phone_e164) values
  ('58585858-1111-4000-a000-000000000001', 'F58-1', 'F58 Patient', '+919811058001');
update public.app_settings set value = value || '{"round_to_rupee": false}' where section = 'billing';
create temp table k on commit drop as
  select (select id from public.lookup_values where kind = 'payment_mode' and code = 'upi') as upi,
         (select id from public.lookup_values where kind = 'payment_mode' and code = 'cash') as cash,
         (select id from public.lookup_values where kind = 'payment_mode' and code = 'emi_finance') as fin,
         (select id from public.lookup_values where kind = 'bill_category' and code = 'procedure') as cat;
grant select on k to authenticated;
create function pg_temp.lines(p_rate bigint)
returns jsonb language sql as $$
  select jsonb_build_array(jsonb_build_object('description', 'F58 Rhinoplasty', 'category_id', (select cat from k), 'rate_paise', p_rate,
                                              'qty', 1, 'discount_type', 'amount', 'discount_value', 0, 'gst_rate_bp', 0));
$$;
create function pg_temp.v(p_id uuid) returns integer language sql as $$ select version from public.bills where id = p_id $$;
create function pg_temp.status(p_id uuid) returns text language sql as $$ select status::text from public.bills where id = p_id $$;
create function pg_temp.plans() returns integer language sql as $$
  select count(*)::int from public.payment_receipts where patient_id = '58585858-1111-4000-a000-000000000001' and kind = 'emi' and cancelled_at is null $$;
-- The EMI part of a call: down payment rows + the plan.
create function pg_temp.emi(p_approved bigint, p_down bigint, p_finance_paid boolean, p_splits jsonb)
returns jsonb language sql as $$
  select jsonb_build_object('splits', p_splits,
    'emi', jsonb_build_object('provider', 'Bajaj Finserv', 'approved_paise', p_approved, 'down_paise', p_down, 'finance_paid', p_finance_paid)) $$;
create function pg_temp.down(p_mode uuid, p_amount bigint) returns jsonb language sql as $$
  select jsonb_build_array(jsonb_build_object('mode_id', p_mode, 'amount_paise', p_amount, 'part', 'down')) $$;
grant execute on function pg_temp.lines(bigint), pg_temp.v(uuid), pg_temp.status(uuid), pg_temp.plans(),
  pg_temp.emi(bigint, bigint, boolean, jsonb), pg_temp.down(uuid, bigint) to authenticated;

select pg_temp.login('58585858-0000-4000-a000-0000000000b1');
select public.start_treatment('{"patient_id":"58585858-1111-4000-a000-000000000001","name":"F58 Rhinoplasty","sessions":1,
  "price_paise":10000000,"agreed_price_paise":10000000}', '58585858-4444-4000-a000-000000000001');
-- Bill 1: ₹1,00,000 for the treatment. Bill 2: another draft on the same treatment. Bill 3: no treatment.
select public.create_bill('procedure_receipt', '58585858-1111-4000-a000-000000000001',
  '{"treatment_id":"58585858-4444-4000-a000-000000000001"}', '58585858-3333-4000-a000-000000000001');
select public.save_bill('58585858-3333-4000-a000-000000000001', '{}', pg_temp.lines(10000000), pg_temp.v('58585858-3333-4000-a000-000000000001'));
select public.create_bill('procedure_receipt', '58585858-1111-4000-a000-000000000001',
  '{"treatment_id":"58585858-4444-4000-a000-000000000001"}', '58585858-3333-4000-a000-000000000002');
select public.save_bill('58585858-3333-4000-a000-000000000002', '{}', pg_temp.lines(100000), pg_temp.v('58585858-3333-4000-a000-000000000002'));
select public.create_bill('procedure_receipt', '58585858-1111-4000-a000-000000000001', '{}', '58585858-3333-4000-a000-000000000003');
select public.save_bill('58585858-3333-4000-a000-000000000003', '{}', pg_temp.lines(100000), pg_temp.v('58585858-3333-4000-a000-000000000003'));

------------------------------------------------------------------------------
-- Refused: nothing is saved — no plan, the bill stays a draft
------------------------------------------------------------------------------
select throws_ok($$ select public.finalize_bill_emi('58585858-3333-4000-a000-000000000001', pg_temp.v('58585858-3333-4000-a000-000000000001'),
  pg_temp.emi(15000000, 1000000, false, pg_temp.down((select upi from k), 1000000)), gen_random_uuid()) $$,
  'P0001', 'emi_over_agreed', 'approved more than agreed is refused');
select throws_ok($$ select public.finalize_bill_emi('58585858-3333-4000-a000-000000000001', pg_temp.v('58585858-3333-4000-a000-000000000001'),
  pg_temp.emi(6000000, 1000000, false, pg_temp.down((select upi from k), 500000)), gen_random_uuid()) $$,
  'P0001', 'emi_down_unpaid', 'the down payment must be paid in full');
select throws_ok($$ select public.finalize_bill_emi('58585858-3333-4000-a000-000000000001', pg_temp.v('58585858-3333-4000-a000-000000000001'),
  pg_temp.emi(6000000, 1000000, false, pg_temp.down((select fin from k), 1000000)), gen_random_uuid()) $$,
  'P0001', 'emi_finance_mode', 'the finance-company mode can''t be typed as a down payment');
-- The plan is fine but the bill part fails (uses more advance than there is): the plan is undone too.
select throws_ok($$ select public.finalize_bill_emi('58585858-3333-4000-a000-000000000001', pg_temp.v('58585858-3333-4000-a000-000000000001'),
  pg_temp.emi(6000000, 1000000, false, pg_temp.down((select upi from k), 1000000)), gen_random_uuid(), '[]', 2000000) $$,
  'P0001', 'over_allocated', 'more advance than the down payment brought: refused');
select is(pg_temp.plans(), 0, 'no EMI plan was left behind by the refused tries');
select is(pg_temp.status('58585858-3333-4000-a000-000000000001'), 'draft', 'the bill is still a draft');
select throws_ok($$ select public.finalize_bill_emi('58585858-3333-4000-a000-000000000003', pg_temp.v('58585858-3333-4000-a000-000000000003'),
  pg_temp.emi(60000, 0, true, '[]'), gen_random_uuid()) $$,
  'P0001', 'invalid_input', 'a bill without a treatment can''t take an EMI');
select throws_ok($$ select public.finalize_bill_emi('58585858-3333-4000-a000-000000000001', pg_temp.v('58585858-3333-4000-a000-000000000001') - 1,
  pg_temp.emi(6000000, 1000000, false, pg_temp.down((select upi from k), 1000000)), gen_random_uuid()) $$,
  'P0001', 'stale_version', 'a bill changed by someone else is refused');

------------------------------------------------------------------------------
-- Approved 60,000, down 10,000 by UPI, finance paid now → 60,000 advance used + 40,000 cash
------------------------------------------------------------------------------
create temp table b1 on commit drop as select public.finalize_bill_emi('58585858-3333-4000-a000-000000000001',
  pg_temp.v('58585858-3333-4000-a000-000000000001'),
  pg_temp.emi(6000000, 1000000, true, pg_temp.down((select upi from k), 1000000)), '58585858-5555-4000-a000-000000000001',
  jsonb_build_array(jsonb_build_object('client_id', gen_random_uuid(), 'mode_id', (select cash from k), 'amount_paise', 4000000)),
  6000000) as b;
grant select on b1 to authenticated;
select is((select b ->> 'status' from b1), 'finalized', 'the bill is finalized');
select isnt((select b ->> 'bill_no' from b1), null, 'with its number');
select pg_temp.login(null);
select is(private.bill_outstanding('58585858-3333-4000-a000-000000000001'), 0::bigint, 'fully paid: 60,000 EMI money + 40,000 cash');
select is(pg_temp.plans(), 1, 'one EMI plan');
select is((select (kind, treatment_id, total_paise, emi_down_paise)::text from public.payment_receipts where id = '58585858-5555-4000-a000-000000000001'),
  '(emi,58585858-4444-4000-a000-000000000001,6000000,1000000)', 'the plan''s receipt: for the treatment, down 10,000 + finance 50,000');
select is((select private.treatment_money(t) ->> 'emi_pending_paise' from public.patient_treatments t where t.id = '58585858-4444-4000-a000-000000000001'),
  '0', 'nothing still to come from the finance company');
select is((select private.treatment_money(t) ->> 'due_paise' from public.patient_treatments t where t.id = '58585858-4444-4000-a000-000000000001'),
  '0', 'the treatment owes nothing: the finance money counted once');
select is(private.patient_credit('58585858-1111-4000-a000-000000000001'), 0::bigint, 'no advance left over');
select pg_temp.login('58585858-0000-4000-a000-0000000000b1');

------------------------------------------------------------------------------
-- Once only
------------------------------------------------------------------------------
select throws_ok($$ select public.finalize_bill_emi('58585858-3333-4000-a000-000000000001', pg_temp.v('58585858-3333-4000-a000-000000000001'),
  pg_temp.emi(6000000, 1000000, false, pg_temp.down((select upi from k), 1000000)), gen_random_uuid()) $$,
  'P0001', 'bill_locked', 'a finalized bill can''t be finalized again');
select throws_ok($$ select public.finalize_bill_emi('58585858-3333-4000-a000-000000000002', pg_temp.v('58585858-3333-4000-a000-000000000002'),
  pg_temp.emi(6000000, 1000000, false, pg_temp.down((select upi from k), 1000000)), gen_random_uuid()) $$,
  'P0001', 'emi_exists', 'a second EMI plan for the same treatment is refused');
select is(pg_temp.status('58585858-3333-4000-a000-000000000002'), 'draft', 'that bill stays a draft');

select pg_temp.login('58585858-0000-4000-a000-0000000000c1');
select throws_ok($$ select public.finalize_bill_emi('58585858-3333-4000-a000-000000000002', 1, '{"emi":{}}', gen_random_uuid()) $$,
  'P0001', 'not_allowed', 'sales can''t finalize bills');

select * from finish();
rollback;
