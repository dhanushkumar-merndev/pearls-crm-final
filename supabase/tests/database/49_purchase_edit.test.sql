-- Phase 21d: HSN on purchase lines; a posted purchase is edited with a reason, stock moves by the
-- difference, never below what was already sold.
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
  ('49494949-0000-4000-a000-0000000000b1', 'p49-rec@staff.invalid'),
  ('49494949-0000-4000-a000-0000000000c1', 'p49-sales@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('49494949-0000-4000-a000-0000000000b1', 'receptionist', 'P49 Rec', 'p49rec'),
  ('49494949-0000-4000-a000-0000000000c1', 'sales_executive', 'P49 Sales', 'p49sales');
insert into public.patients (id, uhid, full_name) values ('49494949-1111-4000-a000-000000000001', 'P49-1', 'P49 Patient');
insert into public.suppliers (id, name) values ('49494949-5555-4000-a000-000000000001', 'P49 Distributors');
insert into public.pharmacy_items (id, name, form, hsn, gst_rate_bp, mrp_paise, selling_price_paise)
values ('49494949-6666-4000-a000-000000000001', 'P49 Saline', 'Bottle', null, 1200, 5000, 5000),
       ('49494949-6666-4000-a000-000000000002', 'P49 Gown', 'Piece', '90183990', 1200, 20000, 20000);
update public.app_settings set value = value || '{"negative_stock": "block"}' where section = 'pharmacy';
create temp table d on commit drop as select private.month_end((private.ist(now()))::date + 300) as exp;
grant select on d to authenticated;
create function pg_temp.items(p_qty integer, p_price integer, p_hsn text default '30049099')
returns jsonb language sql as $$
  select jsonb_build_array(
    jsonb_build_object('item_id', '49494949-6666-4000-a000-000000000001', 'batch_no', 'S1', 'expiry_date', (select exp from d),
                       'qty', p_qty, 'purchase_price_paise', p_price, 'mrp_paise', 5000, 'gst_rate_bp', 1200, 'hsn', p_hsn),
    jsonb_build_object('item_id', '49494949-6666-4000-a000-000000000002', 'batch_no', 'G1', 'expiry_date', (select exp from d),
                       'qty', 5, 'purchase_price_paise', 10000, 'mrp_paise', 20000, 'gst_rate_bp', 1200));
$$;
grant execute on function pg_temp.items(integer, integer, text) to authenticated;
create function pg_temp.on_hand(p_batch text) returns numeric language sql as $$
  select qty_on_hand from public.item_batches where batch_no = p_batch and item_id::text like '49494949-6666%' $$;
grant execute on function pg_temp.on_hand(text) to authenticated;
create function pg_temp.v() returns integer language sql as $$ select version from public.purchases where id = '49494949-7777-4000-a000-000000000001' $$;
grant execute on function pg_temp.v() to authenticated;

select pg_temp.login('49494949-0000-4000-a000-0000000000b1');
select public.save_purchase(jsonb_build_object('supplier_id', '49494949-5555-4000-a000-000000000001', 'invoice_no', 'P49-1',
  'items', pg_temp.items(10, 3000)), '49494949-7777-4000-a000-000000000001');
select is((public.get_purchase('49494949-7777-4000-a000-000000000001')) -> 'items' -> 0 ->> 'hsn', '30049099', 'the line keeps its HSN');
select is((public.get_purchase('49494949-7777-4000-a000-000000000001')) -> 'items' -> 1 ->> 'hsn', '90183990', 'no HSN typed: the medicine''s');
select public.post_purchase('49494949-7777-4000-a000-000000000001', pg_temp.v());
select is((select hsn from public.pharmacy_items where id = '49494949-6666-4000-a000-000000000001'), '30049099',
  'a medicine without an HSN takes the purchase''s');
select is(pg_temp.on_hand('S1'), 10.000, '10 in stock');

-- More bought than typed: 10 → 14, price corrected.
select public.amend_purchase('49494949-7777-4000-a000-000000000001',
  jsonb_build_object('items', pg_temp.items(14, 3200)), pg_temp.v(), 'invoice said 14');
select is(pg_temp.on_hand('S1'), 14.000, 'stock moves by the difference');
select is((select count(*)::int from public.stock_movements m join public.item_batches b on b.id = m.batch_id
           where b.batch_no = 'S1' and b.item_id = '49494949-6666-4000-a000-000000000001' and m.kind = 'purchase_edit' and m.qty = 4), 1,
  'one purchase_edit movement of +4');
select is(pg_temp.on_hand('G1'), 5.000, 'an unchanged line moves nothing');
select is((select purchase_price_paise from public.item_batches where batch_no = 'S1' and item_id = '49494949-6666-4000-a000-000000000001'), 3200::bigint,
  'the batch takes the corrected price');
select is((select count(*)::int from public.purchase_versions where purchase_id = '49494949-7777-4000-a000-000000000001'), 1, 'the old copy is kept');
select is((public.get_purchase('49494949-7777-4000-a000-000000000001')) ->> 'status', 'posted', 'still posted');

-- 12 are sold; lowering the purchase below what is left is refused.
select pg_temp.login(null);
insert into public.stock_movements (batch_id, kind, qty, ref_table)
select id, 'sale', -12, 'bills' from public.item_batches where batch_no = 'S1' and item_id = '49494949-6666-4000-a000-000000000001';
select pg_temp.login('49494949-0000-4000-a000-0000000000b1');
select throws_ok($$ select public.amend_purchase('49494949-7777-4000-a000-000000000001',
  jsonb_build_object('items', pg_temp.items(10, 3200)), pg_temp.v(), 'typed wrong') $$,
  'P0001', 'stock_already_used', 'can''t take back 4 when only 2 are left');
select lives_ok($$ select public.amend_purchase('49494949-7777-4000-a000-000000000001',
  jsonb_build_object('items', pg_temp.items(13, 3200)), pg_temp.v(), 'one was damaged in transit') $$, 'taking back 1 of the 2 left is fine');
select is(pg_temp.on_hand('S1'), 1.000, '1 left');

select throws_ok($$ select public.amend_purchase('49494949-7777-4000-a000-000000000001',
  jsonb_build_object('items', pg_temp.items(13, 3200)), pg_temp.v(), 'x') $$, 'P0001', 'reason_required', 'a reason is needed');
select throws_ok($$ select public.amend_purchase('49494949-7777-4000-a000-000000000001',
  jsonb_build_object('items', pg_temp.items(13, 3200)), 1, 'old screen') $$, 'P0001', 'stale_version', 'an old copy of the screen is refused');
select pg_temp.login('49494949-0000-4000-a000-0000000000c1');
select throws_ok($$ select public.amend_purchase('49494949-7777-4000-a000-000000000001',
  jsonb_build_object('items', pg_temp.items(13, 3200)), 3, 'sales try') $$, 'P0001', 'not_allowed', 'sales can''t edit purchases');

-- 05/12: a medicine whose own record says GST 0 takes the supplier invoice's rate when the purchase is
-- posted, and each batch on sale carries the invoice's GST and HSN for the bill line.
select pg_temp.login(null);
insert into public.pharmacy_items (id, name, form, gst_rate_bp, mrp_paise, selling_price_paise)
values ('49494949-6666-4000-a000-000000000009', 'P49 Pantosec', 'Tab', 0, 1480, 1480);
select pg_temp.login('49494949-0000-4000-a000-0000000000b1');
select public.save_purchase(jsonb_build_object('supplier_id', '49494949-5555-4000-a000-000000000001', 'invoice_no', 'P49-9',
  'items', jsonb_build_array(jsonb_build_object('item_id', '49494949-6666-4000-a000-000000000009', 'batch_no', 'PT1',
    'expiry_date', (select exp from d), 'qty', 20, 'purchase_price_paise', 1000, 'mrp_paise', 1480, 'gst_rate_bp', 500, 'hsn', '30049039'))),
  '49494949-7777-4000-a000-000000000009');
select public.post_purchase('49494949-7777-4000-a000-000000000009',
  (select version from public.purchases where id = '49494949-7777-4000-a000-000000000009'));
select is((select gst_rate_bp from public.pharmacy_items where id = '49494949-6666-4000-a000-000000000009'), 500,
  'a medicine at GST 0 takes the invoice''s 5%');
select is((public.batches_for_sale('49494949-6666-4000-a000-000000000009') -> 0 ->> 'gst_rate_bp')
          || ' ' || (public.batches_for_sale('49494949-6666-4000-a000-000000000009') -> 0 ->> 'hsn'), '500 30049039',
  'the batch on sale carries the invoice''s GST and HSN');

select * from finish();
rollback;
