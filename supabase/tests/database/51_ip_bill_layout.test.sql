-- Phase 21f: breakdown lines keep the source line's SAC / HSN and discount; ip_bill_extras gives the
-- IP-bill print its stay facts and the payments with receipt numbers.
begin;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(9);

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
  ('51515151-0000-4000-a000-0000000000b1', 'i51-rec@staff.invalid'),
  ('51515151-0000-4000-a000-0000000000c1', 'i51-sales@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('51515151-0000-4000-a000-0000000000b1', 'receptionist', 'I51 Rec', 'i51rec'),
  ('51515151-0000-4000-a000-0000000000c1', 'sales_executive', 'I51 Sales', 'i51sales');
insert into public.patients (id, uhid, full_name) values ('51515151-1111-4000-a000-000000000001', 'I51-1', 'I51 Patient');
insert into public.room_types (id, name, daily_rate_paise) values ('51515151-2222-4000-a000-000000000001', 'I51 Semi Deluxe', 500000);
insert into public.doctors (id, full_name) values ('51515151-3333-4000-a000-000000000001', 'Dr I51');
insert into public.admissions (id, patient_id, ip_number, admitted_at, discharged_at, status, room_type_id, room_label,
                               attender_name, attender_phone, procedures)
values ('51515151-4444-4000-a000-000000000001', '51515151-1111-4000-a000-000000000001', 'IP-I51-1',
        now() - interval '1 day', now() - interval '2 hours', 'discharged', '51515151-2222-4000-a000-000000000001', 'Bed 1',
        'Wife', '+919811051001', '{Septoplasty}');
insert into public.admission_surgeons (admission_id, doctor_id) values ('51515151-4444-4000-a000-000000000001', '51515151-3333-4000-a000-000000000001');
update public.app_settings set value = value || '{"round_to_rupee": false}' where section = 'billing';
create temp table k on commit drop as
  select (select id from public.lookup_values where kind = 'bill_category' and code = 'procedure') as cat,
         (select id from public.lookup_values where kind = 'payment_mode' and code = 'upi') as upi;
grant select on k to authenticated;

select pg_temp.login('51515151-0000-4000-a000-0000000000b1');
select public.create_bill('procedure_receipt', '51515151-1111-4000-a000-000000000001',
  '{"admission_id": "51515151-4444-4000-a000-000000000001"}', '51515151-5555-4000-a000-000000000001');
select public.save_bill('51515151-5555-4000-a000-000000000001', '{}', jsonb_build_array(jsonb_build_object(
  'description', 'OT charges', 'category_id', (select cat from k), 'rate_paise', 300000, 'qty', 1, 'hsn_sac', '999311',
  'discount_type', 'amount', 'discount_value', 20000, 'gst_rate_bp', 0)),
  (select version from public.bills where id = '51515151-5555-4000-a000-000000000001'));
select public.finalize_bill('51515151-5555-4000-a000-000000000001', (select version from public.bills where id = '51515151-5555-4000-a000-000000000001'));
select public.receive_payment(jsonb_build_object('patient_id', '51515151-1111-4000-a000-000000000001',
  'bill_id', '51515151-5555-4000-a000-000000000001',
  'splits', jsonb_build_array(jsonb_build_object('mode_id', (select upi from k), 'amount_paise', 100000, 'reference', 'UPI-51'))),
  '51515151-6666-4000-a000-000000000001');

create temp table x on commit drop as select public.ip_bill_extras('51515151-5555-4000-a000-000000000001') as r;
grant select on x to authenticated;
select is((select r #>> '{stay,ip_number}' from x), 'IP-I51-1', 'the stay of the bill');
select is((select (r #>> '{stay,room_type}') || ' / ' || (r #>> '{stay,room_label}') from x), 'I51 Semi Deluxe / Bed 1', 'room type and bed');
select is((select r #>> '{stay,surgeons}' from x), 'Dr I51', 'the surgeons');
select is((select r #>> '{stay,attender}' from x), 'Wife / +919811051001', 'the attender and contact');
select matches((select r -> 'payments' -> 0 ->> 'receipt_no' from x), '^RCPT/', 'payments carry their receipt number');

select public.create_breakdown_bill('51515151-1111-4000-a000-000000000001',
  '{"bill_ids": ["51515151-5555-4000-a000-000000000001"]}', '51515151-7777-4000-a000-000000000001');
select is((select (hsn_sac, discount_paise)::text from public.breakdown_bill_lines where breakdown_id = '51515151-7777-4000-a000-000000000001'),
  '(999311,20000)', 'a breakdown line keeps the SAC and discount of its bill line');
select is((public.ip_bill_extras(null, '51515151-7777-4000-a000-000000000001')) -> 'payments' -> 0 ->> 'amount_paise', '100000',
  'a breakdown shows what was paid on its bills');
select throws_ok($$ select public.save_breakdown_bill('51515151-7777-4000-a000-000000000001', 1, '{}',
  '[{"description": "OT", "amount_paise": 100, "hsn_sac": "12"}]') $$, 'P0001', 'invalid_input', 'a SAC / HSN must be 4–8 digits');

select pg_temp.login('51515151-0000-4000-a000-0000000000c1');
select throws_ok($$ select public.ip_bill_extras('51515151-5555-4000-a000-000000000001') $$, 'P0001', 'not_allowed', 'sales can''t read bills');

select * from finish();
rollback;
