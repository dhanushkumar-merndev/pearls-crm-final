-- Pharmacy GST from the supplier invoice (owner 05/12/2026: "pantosec 40mg … why no GST" — the
-- purchase said 5% but the medicine's own record said 0%, and a bill line took the medicine's 0%).
--   * batches_for_sale returns each batch's GST and HSN from the posted purchase it came in on; the bill
--     line uses it (the medicine's own rate only when the purchase had none);
--   * posting a purchase gives any medicine still at GST 0 the invoice's rate (and an empty HSN its HSN);
--   * one-time: medicines at GST 0 take the rate (and HSN when empty) of their latest posted purchase
--     line that had a rate. Old bills are not touched.

create or replace function private.purchase_link_batches(p_purchase_id uuid, p_supplier_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.item_batches (item_id, batch_no, expiry_date, mrp_paise, purchase_price_paise, selling_price_paise, supplier_id)
  select distinct on (l.item_id, l.batch_no, l.expiry_date)
         l.item_id, l.batch_no, l.expiry_date, l.mrp_paise, l.purchase_price_paise,
         case when l.selling_price_paise > 0 then l.selling_price_paise when l.mrp_paise > 0 then l.mrp_paise
              else i.selling_price_paise end,
         p_supplier_id
  from public.purchase_items l join public.pharmacy_items i on i.id = l.item_id
  where l.purchase_id = p_purchase_id
  order by l.item_id, l.batch_no, l.expiry_date, l.line_no desc
  on conflict (item_id, batch_no, expiry_date) do update set
    mrp_paise = excluded.mrp_paise, purchase_price_paise = excluded.purchase_price_paise,
    selling_price_paise = excluded.selling_price_paise, supplier_id = excluded.supplier_id;
  update public.purchase_items l set batch_id = b.id
    from public.item_batches b
   where l.purchase_id = p_purchase_id and b.item_id = l.item_id and b.batch_no = l.batch_no and b.expiry_date = l.expiry_date;
  -- The item's last purchase price and MRP become its defaults; a medicine without an HSN takes this
  -- one, and (05/12/2026) any medicine still at GST 0 takes the supplier invoice's GST rate.
  update public.pharmacy_items i set purchase_price_paise = x.purchase_price_paise,
         mrp_paise = case when x.mrp_paise > 0 then x.mrp_paise else i.mrp_paise end,
         hsn = coalesce(i.hsn, x.hsn),
         gst_rate_bp = case when i.gst_rate_bp = 0 and x.gst_rate_bp > 0 then x.gst_rate_bp else i.gst_rate_bp end
    from (select distinct on (item_id) item_id, purchase_price_paise, mrp_paise, hsn, gst_rate_bp from public.purchase_items
           where purchase_id = p_purchase_id order by item_id, line_no desc) x
   where i.id = x.item_id;
end;
$$;

create or replace function public.batches_for_sale(p_item_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_today date := (private.ist(now()))::date;
begin
  perform private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'id', b.id, 'batch_no', b.batch_no, 'expiry_date', b.expiry_date, 'qty_on_hand', b.qty_on_hand,
      'mrp_paise', b.mrp_paise, 'selling_price_paise', b.selling_price_paise, 'expired', b.expiry_date < v_today,
      -- The GST and HSN on the supplier invoice this batch came in on (latest posted purchase).
      'gst_rate_bp', pl.gst_rate_bp, 'hsn', pl.hsn)
      order by b.expiry_date < v_today, b.expiry_date, b.created_at, b.id)
    from (select * from public.item_batches where item_id = p_item_id and qty_on_hand > 0
          order by expiry_date, created_at limit 50) b
    left join lateral (select l.gst_rate_bp, l.hsn from public.purchase_items l
                       join public.purchases pu on pu.id = l.purchase_id and pu.status = 'posted'
                       where l.batch_id = b.id order by pu.posted_at desc, l.line_no desc limit 1) pl on true), '[]'::jsonb);
end;
$$;

-- One-time fill.
update public.pharmacy_items i
   set gst_rate_bp = x.gst_rate_bp, hsn = coalesce(nullif(btrim(i.hsn), ''), x.hsn)
  from (select distinct on (l.item_id) l.item_id, l.gst_rate_bp, l.hsn
          from public.purchase_items l join public.purchases pu on pu.id = l.purchase_id and pu.status = 'posted'
         where l.gst_rate_bp > 0
         order by l.item_id, pu.posted_at desc, l.line_no desc) x
 where i.id = x.item_id and i.gst_rate_bp = 0;
