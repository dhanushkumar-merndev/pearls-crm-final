-- Phase 21e: reception and admin change finalized bills (also their date), breakdown bills and
-- discharge summaries, with a reason; the number stays; the old copy is kept; sales can't.
begin;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(18);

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
  ('50505050-0000-4000-a000-0000000000b1', 'e50-rec@staff.invalid'),
  ('50505050-0000-4000-a000-0000000000c1', 'e50-sales@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('50505050-0000-4000-a000-0000000000b1', 'receptionist', 'E50 Rec', 'e50rec'),
  ('50505050-0000-4000-a000-0000000000c1', 'sales_executive', 'E50 Sales', 'e50sales');
insert into public.patients (id, uhid, full_name, gender, phone_e164) values
  ('50505050-1111-4000-a000-000000000001', 'E50-1', 'E50 Patient', 'male', '+919811050001');
insert into public.doctors (id, full_name, slot_minutes) values ('50505050-2222-4000-a000-000000000001', 'Dr E50', 30);
update public.app_settings set value = value || '{"round_to_rupee": false}' where section = 'billing';
create temp table k on commit drop as
  select (select id from public.lookup_values where kind = 'bill_category' and code = 'procedure') as cat,
         (now() at time zone 'Asia/Kolkata')::date as today;
grant select on k to authenticated;
create function pg_temp.lines(p_rate bigint)
returns jsonb language sql as $$
  select jsonb_build_array(jsonb_build_object('description', 'Peel', 'category_id', (select cat from k), 'rate_paise', p_rate,
                                              'qty', 1, 'discount_type', 'amount', 'discount_value', 0, 'gst_rate_bp', 0));
$$;
grant execute on function pg_temp.lines(bigint) to authenticated;
create function pg_temp.v(p_id uuid) returns integer language sql as $$ select version from public.bills where id = p_id $$;
grant execute on function pg_temp.v(uuid) to authenticated;

select pg_temp.login('50505050-0000-4000-a000-0000000000b1');
select public.create_bill('procedure_receipt', '50505050-1111-4000-a000-000000000001', '{}', '50505050-3333-4000-a000-000000000001');
select public.save_bill('50505050-3333-4000-a000-000000000001', '{}', pg_temp.lines(500000), pg_temp.v('50505050-3333-4000-a000-000000000001'));
select public.finalize_bill('50505050-3333-4000-a000-000000000001', pg_temp.v('50505050-3333-4000-a000-000000000001'));
create temp table b0 on commit drop as select bill_no from public.bills where id = '50505050-3333-4000-a000-000000000001';
grant select on b0 to authenticated;

------------------------------------------------------------------------------
-- A surgery bill: reception changes the lines and the date
------------------------------------------------------------------------------
select is((public.amend_bill('50505050-3333-4000-a000-000000000001', pg_temp.lines(450000), 'price agreed lower',
            jsonb_build_object('bill_date', (select today - 3 from k)))) ->> 'total_paise', '450000',
  'reception changes a finalized bill');
select is((select ((bill_at at time zone 'Asia/Kolkata')::date, status::text, bill_no)::text from public.bills
           where id = '50505050-3333-4000-a000-000000000001'),
          (select format('(%s,finalized,%s)', today - 3, (select bill_no from b0)) from k), 'its date changes; still finalized, same number');
select pg_temp.login(null);
select is((select count(*)::int from public.bill_versions where bill_id = '50505050-3333-4000-a000-000000000001'), 1, 'the old copy is kept');
select pg_temp.login('50505050-0000-4000-a000-0000000000b1');
select throws_ok($$ select public.amend_bill('50505050-3333-4000-a000-000000000001', pg_temp.lines(450000), 'x') $$,
  'P0001', 'reason_required', 'a reason is needed');
select throws_ok($$ select public.amend_bill('50505050-3333-4000-a000-000000000001', pg_temp.lines(450000), 'way off',
  jsonb_build_object('bill_date', (select today - 400 from k))) $$, 'P0001', 'invalid_input', 'a date more than a year away is refused');
select is((public.amend_bill('50505050-3333-4000-a000-000000000001', pg_temp.lines(450000), 'no header change')) ->> 'bill_at' is not null,
  true, 'the header is optional');
select is((select (bill_at at time zone 'Asia/Kolkata')::date from public.bills where id = '50505050-3333-4000-a000-000000000001'),
  (select today - 3 from k), 'no date sent: the date stays');
-- Review 08/12/2026: Edit keeps Finalize's rules.
select throws_ok($$ select public.amend_bill('50505050-3333-4000-a000-000000000001',
  jsonb_build_array(jsonb_build_object('description', 'Peel', 'category_id', (select cat from k), 'rate_paise', 450000,
    'qty', 1, 'discount_type', 'amount', 'discount_value', 405000, 'gst_rate_bp', 0)), 'big discount later') $$,
  'P0001', 'discount_limit', 'a receptionist can''t raise the discount past the limit by editing');
select throws_ok($$ select public.amend_bill('50505050-3333-4000-a000-000000000001', '[]'::jsonb, 'empty it') $$,
  'P0001', 'invalid_input', 'a finalized bill can''t be emptied to ₹0 by editing');

select pg_temp.login('50505050-0000-4000-a000-0000000000c1');
select throws_ok($$ select public.amend_bill('50505050-3333-4000-a000-000000000001', pg_temp.lines(1), 'sales try') $$,
  'P0001', 'not_allowed', 'sales can''t change bills');
select pg_temp.login('50505050-0000-4000-a000-0000000000b1');

------------------------------------------------------------------------------
-- A breakdown bill: numbered in its date's year; reception changes it after Finalize
------------------------------------------------------------------------------
select public.create_breakdown_bill('50505050-1111-4000-a000-000000000001',
  '{"bill_ids": ["50505050-3333-4000-a000-000000000001"]}', '50505050-4444-4000-a000-000000000001');
select throws_ok($$ select public.save_breakdown_bill('50505050-4444-4000-a000-000000000001', 1,
  jsonb_build_object('bill_date', (select today + 400 from k)), '[{"description": "Peel", "amount_paise": 450000}]') $$,
  'P0001', 'invalid_input', 'a breakdown date more than a year away is refused');
select public.save_breakdown_bill('50505050-4444-4000-a000-000000000001', 1,
  jsonb_build_object('bill_date', (select today - 3 from k)), '[{"description": "Peel", "amount_paise": 450000}]');
select public.finalize_breakdown_bill('50505050-4444-4000-a000-000000000001', 2);
select pg_temp.login(null);
select is((select fy from public.breakdown_bills where id = '50505050-4444-4000-a000-000000000001'),
  (select private.fy_label(private.ist_at(today - 3, '12:00')) from k), 'its number is in the year of its date');
select pg_temp.login('50505050-0000-4000-a000-0000000000b1');
select is((public.amend_breakdown_bill('50505050-4444-4000-a000-000000000001', '{"insurer": "Star Health"}',
  '[{"description": "Peel (package)", "amount_paise": 450000}]', 'insurer name added')) ->> 'insurer', 'Star Health',
  'reception changes a finalized breakdown');
select pg_temp.login(null);
select is((select count(*)::int from public.breakdown_bill_versions where breakdown_id = '50505050-4444-4000-a000-000000000001'), 1,
  'its old copy is kept');
select pg_temp.login('50505050-0000-4000-a000-0000000000b1');

------------------------------------------------------------------------------
-- A discharge summary (OP, for a visit recorded afterwards)
------------------------------------------------------------------------------
create temp table vis on commit drop as select (public.record_past_appointment(jsonb_build_object(
  'patient_id', '50505050-1111-4000-a000-000000000001', 'doctor_id', '50505050-2222-4000-a000-000000000001',
  'slot_start', (now() - interval '2 days'), 'type', 'procedure'), '50505050-5555-4000-a000-000000000001')) ->> 'visit_id' as id;
grant select on vis to authenticated;
create temp table c on commit drop as select '{"sections": [{"key": "p", "title": "Procedure", "body": "Peel done."}],
  "medications": [], "follow_up_days": null, "follow_up_note": "", "doctor_id": null}'::jsonb as content;
grant select on c to authenticated;
select public.save_discharge_summary('50505050-6666-4000-a000-000000000001', null, (select content from c), null, null,
                                     (select id::uuid from vis));
select is((public.finalize_discharge_summary('50505050-6666-4000-a000-000000000001', 1)) ->> 'status', 'finalized', 'summary finalized');
select is((public.amend_discharge_summary('50505050-6666-4000-a000-000000000001',
  jsonb_set((select content from c), '{sections,0,body}', '"Peel done, no redness."'), 'note added')) ->> 'status', 'finalized',
  'reception changes a finalized summary; it stays finalized');
select pg_temp.login(null);
select is((select count(*)::int from public.discharge_summary_versions where summary_id = '50505050-6666-4000-a000-000000000001'), 1,
  'its old copy is kept');
select pg_temp.login('50505050-0000-4000-a000-0000000000b1');
select throws_ok($$ select public.amend_discharge_summary('50505050-6666-4000-a000-000000000001', (select content from c), 'x') $$,
  'P0001', 'reason_required', 'a reason is needed');

select * from finish();
rollback;
