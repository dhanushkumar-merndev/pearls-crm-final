-- Phase 21d (owner 04/12/2026): "in the pharmacy bill I need SGST and CGST in the print and the HSN
-- code, professional; after a new purchase is added it can't be edited — make it editable".
--   * purchase_items.hsn: typed on the purchase line (else the medicine's); posting gives a
--     medicine without an HSN the purchase's one (and a medicine just added on the purchase its GST
--     rate), so pharmacy bills print them.
--   * amend_purchase (reception + admin, with a reason): a posted purchase is changed in place. The
--     old copy is kept (purchase_versions); each batch's stock moves by the difference
--     (kind 'purchase_edit', the ledger stays append-only). Lowering a quantity that has already
--     been sold is refused (stock_already_used).

alter table public.purchase_items add column hsn text check (hsn ~ '^[0-9]{4,8}$');

alter table public.stock_movements drop constraint stock_movements_check;
-- Compared as text: the new enum value can't be used in the transaction that adds it.
alter table public.stock_movements add constraint stock_movements_check check (
  kind::text in ('count_correction', 'purchase_edit')
  or kind::text in ('opening', 'purchase', 'sale_cancel', 'patient_return') and qty > 0
  or kind::text in ('sale', 'damaged', 'expired', 'supplier_return') and qty < 0);

create table public.purchase_versions (
  id uuid primary key default gen_random_uuid(),
  purchase_id uuid not null references public.purchases (id) on delete cascade,
  version integer not null,
  snapshot jsonb not null,
  reason text not null check (length(btrim(reason)) between 3 and 300),
  changed_by uuid references public.staff (id),
  changed_at timestamptz not null default now()
);
create index purchase_versions_purchase on public.purchase_versions (purchase_id, changed_at desc);
alter table public.purchase_versions enable row level security;
grant select on public.purchase_versions to authenticated;
create policy purchase_versions_select on public.purchase_versions for select to authenticated
  using ((select private.has_role('receptionist', 'admin')));

------------------------------------------------------------------------------
-- The purchase card carries each line's HSN (the line's, else the medicine's).
------------------------------------------------------------------------------
create or replace function private.purchase_card(p_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p.id, 'supplier_id', p.supplier_id, 'supplier', s.name, 'invoice_no', p.invoice_no,
    'invoice_date', p.invoice_date, 'status', p.status, 'total_paise', p.total_paise, 'notes', p.notes,
    'version', p.version, 'posted_at', p.posted_at, 'created_at', p.created_at,
    'edits', (select count(*) from public.purchase_versions v where v.purchase_id = p.id),
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', l.id, 'line_no', l.line_no, 'item_id', l.item_id, 'item', i.name, 'strength', i.strength,
        'sell_unit', i.sell_unit, 'batch_no', l.batch_no, 'expiry_date', l.expiry_date, 'qty', l.qty,
        'free_qty', l.free_qty, 'purchase_price_paise', l.purchase_price_paise, 'mrp_paise', l.mrp_paise,
        'selling_price_paise', l.selling_price_paise, 'gst_rate_bp', l.gst_rate_bp, 'hsn', coalesce(l.hsn, i.hsn),
        'line_total_paise', l.line_total_paise, 'batch_id', l.batch_id) order by l.line_no)
      from public.purchase_items l join public.pharmacy_items i on i.id = l.item_id
      where l.purchase_id = p.id), '[]'::jsonb))
  from public.purchases p join public.suppliers s on s.id = p.supplier_id
  where p.id = p_id;
$$;

-- Replaces a purchase's lines from the editor's items (shared by save and amend).
create function private.purchase_write_lines(p_purchase_id uuid, p_items jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  delete from public.purchase_items where purchase_id = p_purchase_id;
  insert into public.purchase_items (purchase_id, line_no, item_id, batch_no, expiry_date, qty, free_qty,
    purchase_price_paise, mrp_paise, selling_price_paise, gst_rate_bp, hsn, line_total_paise)
  select p_purchase_id, e.ordinality, (e.value ->> 'item_id')::uuid, upper(btrim(e.value ->> 'batch_no')),
         private.month_end((e.value ->> 'expiry_date')::date), (e.value ->> 'qty')::numeric,
         coalesce((e.value ->> 'free_qty')::numeric, 0), (e.value ->> 'purchase_price_paise')::bigint,
         coalesce((e.value ->> 'mrp_paise')::bigint, 0), coalesce((e.value ->> 'selling_price_paise')::bigint, 0),
         coalesce((e.value ->> 'gst_rate_bp')::int, 0),
         coalesce(nullif(btrim(e.value ->> 'hsn'), ''), (select i.hsn from public.pharmacy_items i where i.id = (e.value ->> 'item_id')::uuid)),
         -- Line total = qty × price, plus GST on that, each rounded to the paisa.
         private.round_div((e.value ->> 'qty')::numeric * (e.value ->> 'purchase_price_paise')::bigint, 1)
           + private.round_div((e.value ->> 'qty')::numeric * (e.value ->> 'purchase_price_paise')::bigint
                               * coalesce((e.value ->> 'gst_rate_bp')::int, 0), 10000)
  from jsonb_array_elements(p_items) with ordinality e;
  update public.purchases set total_paise = coalesce((select sum(line_total_paise) from public.purchase_items
                                                       where purchase_id = p_purchase_id), 0)
   where id = p_purchase_id;
end;
$$;

-- Batches for the lines (one per item + batch + expiry; later lines set the prices), linked back.
create function private.purchase_link_batches(p_purchase_id uuid, p_supplier_id uuid)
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
  -- one, and a medicine just added on the purchase (not yet reviewed, GST 0) takes its GST rate.
  update public.pharmacy_items i set purchase_price_paise = x.purchase_price_paise,
         mrp_paise = case when x.mrp_paise > 0 then x.mrp_paise else i.mrp_paise end,
         hsn = coalesce(i.hsn, x.hsn),
         gst_rate_bp = case when i.gst_rate_bp = 0 and i.created_on_the_fly and i.reviewed_at is null then x.gst_rate_bp
                            else i.gst_rate_bp end
    from (select distinct on (item_id) item_id, purchase_price_paise, mrp_paise, hsn, gst_rate_bp from public.purchase_items
           where purchase_id = p_purchase_id order by item_id, line_no desc) x
   where i.id = x.item_id;
end;
$$;

------------------------------------------------------------------------------
-- save_purchase / post_purchase as Phase 6, with the HSN.
------------------------------------------------------------------------------
create or replace function public.save_purchase(p_purchase jsonb, p_client_id uuid, p_version integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_p public.purchases;
  v_items jsonb := coalesce(p_purchase -> 'items', '[]'::jsonb);
begin
  if p_client_id is null then
    perform private.fail('invalid_input', 'client id is required');
  end if;
  if jsonb_typeof(v_items) <> 'array' or jsonb_array_length(v_items) > 200 then
    perform private.fail('invalid_input', 'items');
  end if;
  select * into v_p from public.purchases where id = p_client_id for update;
  if not found then
    if p_version is not null then
      perform private.fail('not_found');
    end if;
    insert into public.purchases (id, supplier_id, invoice_no, invoice_date, notes)
    values (p_client_id, (p_purchase ->> 'supplier_id')::uuid, btrim(p_purchase ->> 'invoice_no'),
            coalesce((p_purchase ->> 'invoice_date')::date, (private.ist(now()))::date),
            nullif(btrim(p_purchase ->> 'notes'), ''))
    returning * into v_p;
  else
    if p_version is null then
      return private.purchase_card(v_p.id); -- a retried create
    end if;
    if v_p.status <> 'draft' then
      perform private.fail('bill_locked', 'posted purchases are changed with amend_purchase');
    end if;
    if v_p.version <> p_version then
      perform private.fail('stale_version');
    end if;
    update public.purchases set
      supplier_id = coalesce((p_purchase ->> 'supplier_id')::uuid, supplier_id),
      invoice_no = coalesce(btrim(p_purchase ->> 'invoice_no'), invoice_no),
      invoice_date = coalesce((p_purchase ->> 'invoice_date')::date, invoice_date),
      notes = case when p_purchase ? 'notes' then nullif(btrim(p_purchase ->> 'notes'), '') else notes end,
      version = version + 1
    where id = v_p.id;
  end if;

  perform private.purchase_write_lines(v_p.id, v_items);
  if exists (select 1 from public.purchase_items where purchase_id = v_p.id and expiry_date < (private.ist(now()))::date) then
    perform private.fail('expired_batch', 'an expired batch cannot be bought in');
  end if;
  return private.purchase_card(v_p.id);
exception
  when unique_violation then
    perform private.fail('duplicate', 'this supplier invoice is already entered');
  when invalid_text_representation or not_null_violation or check_violation or foreign_key_violation then
    perform private.fail('invalid_input', sqlerrm);
end;
$$;

create or replace function public.post_purchase(p_purchase_id uuid, p_version integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_p public.purchases;
  v_items uuid[];
begin
  select * into v_p from public.purchases where id = p_purchase_id for update;
  if not found then
    perform private.fail('not_found');
  end if;
  if v_p.status <> 'draft' then
    perform private.fail('bill_locked', 'already posted');
  end if;
  if v_p.version <> p_version then
    perform private.fail('stale_version');
  end if;
  if not exists (select 1 from public.purchase_items where purchase_id = p_purchase_id) then
    perform private.fail('invalid_input', 'a purchase needs at least one line');
  end if;
  perform private.purchase_link_batches(p_purchase_id, v_p.supplier_id);
  insert into public.stock_movements (batch_id, kind, qty, ref_table, ref_id)
  select l.batch_id, 'purchase', l.qty + l.free_qty, 'purchases', p_purchase_id
  from public.purchase_items l where l.purchase_id = p_purchase_id order by l.line_no;
  update public.purchases set status = 'posted', posted_at = now(), posted_by = v_staff, version = version + 1
   where id = p_purchase_id;
  perform private.library_used('suppliers', v_p.supplier_id);
  v_items := array(select distinct item_id from public.purchase_items where purchase_id = p_purchase_id);
  perform private.refresh_stock_alerts(v_items);
  return private.purchase_card(p_purchase_id);
end;
$$;

------------------------------------------------------------------------------
-- Edit a posted purchase.
------------------------------------------------------------------------------
create function public.amend_purchase(p_purchase_id uuid, p_purchase jsonb, p_version integer, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_p public.purchases;
  v_items jsonb := coalesce(p_purchase -> 'items', '[]'::jsonb);
  v_old jsonb;
  v_oldq jsonb;
  v_bad text;
  v_item_ids uuid[];
begin
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform private.fail('reason_required');
  end if;
  if jsonb_typeof(v_items) <> 'array' or jsonb_array_length(v_items) = 0 or jsonb_array_length(v_items) > 200 then
    perform private.fail('invalid_input', 'items');
  end if;
  select * into v_p from public.purchases where id = p_purchase_id for update;
  if not found then
    perform private.fail('not_found');
  end if;
  if v_p.status <> 'posted' then
    perform private.fail('invalid_input', 'only a posted purchase is amended; a draft is saved');
  end if;
  if v_p.version <> p_version then
    perform private.fail('stale_version');
  end if;

  v_old := private.purchase_card(v_p.id);
  insert into public.purchase_versions (purchase_id, version, snapshot, reason, changed_by)
  values (v_p.id, v_p.version, v_old, btrim(p_reason), v_staff);
  -- What each batch got from this purchase before.
  select coalesce(jsonb_object_agg(x.batch_id, x.qty), '{}'::jsonb) into v_oldq
  from (select batch_id, sum(qty + free_qty) as qty from public.purchase_items
        where purchase_id = v_p.id and batch_id is not null group by batch_id) x;
  v_item_ids := array(select distinct item_id from public.purchase_items where purchase_id = v_p.id);

  update public.purchases set
    supplier_id = coalesce((p_purchase ->> 'supplier_id')::uuid, supplier_id),
    invoice_no = coalesce(btrim(p_purchase ->> 'invoice_no'), invoice_no),
    invoice_date = coalesce((p_purchase ->> 'invoice_date')::date, invoice_date),
    notes = case when p_purchase ? 'notes' then nullif(btrim(p_purchase ->> 'notes'), '') else notes end,
    version = version + 1
  where id = v_p.id
  returning * into v_p;
  perform private.purchase_write_lines(v_p.id, v_items);
  -- A batch new to this purchase can't be expired already (batches it had keep their dates).
  if exists (select 1 from public.purchase_items l where l.purchase_id = v_p.id and l.expiry_date < (private.ist(now()))::date
             and not exists (select 1 from jsonb_array_elements(v_old -> 'items') o
                             where (o.value ->> 'item_id')::uuid = l.item_id and o.value ->> 'batch_no' = l.batch_no
                               and (o.value ->> 'expiry_date')::date = l.expiry_date)) then
    perform private.fail('expired_batch', 'an expired batch cannot be bought in');
  end if;
  perform private.purchase_link_batches(v_p.id, v_p.supplier_id);

  -- Each batch moves by new − old; never below what is left in it.
  select format('%s %s', i.name, b.batch_no) into v_bad
  from (select coalesce(n.batch_id, o.batch_id) as batch_id, coalesce(n.qty, 0) - coalesce(o.qty, 0) as delta
        from (select batch_id, sum(qty + free_qty) as qty from public.purchase_items where purchase_id = v_p.id group by batch_id) n
        full join (select key::uuid as batch_id, value::numeric as qty from jsonb_each_text(v_oldq)) o on o.batch_id = n.batch_id) d
  join public.item_batches b on b.id = d.batch_id
  join public.pharmacy_items i on i.id = b.item_id
  where d.delta < 0 and b.qty_on_hand + d.delta < 0
  limit 1;
  if v_bad is not null then
    perform private.fail('stock_already_used', v_bad);
  end if;
  insert into public.stock_movements (batch_id, kind, qty, ref_table, ref_id, reason)
  select d.batch_id, 'purchase_edit', d.delta, 'purchases', v_p.id, left(btrim(p_reason), 300)
  from (select coalesce(n.batch_id, o.batch_id) as batch_id, coalesce(n.qty, 0) - coalesce(o.qty, 0) as delta
        from (select batch_id, sum(qty + free_qty) as qty from public.purchase_items where purchase_id = v_p.id group by batch_id) n
        full join (select key::uuid as batch_id, value::numeric as qty from jsonb_each_text(v_oldq)) o on o.batch_id = n.batch_id) d
  where d.delta <> 0
  order by d.batch_id;
  perform private.refresh_stock_alerts(v_item_ids || array(select distinct item_id from public.purchase_items where purchase_id = v_p.id));
  return private.purchase_card(v_p.id);
exception
  when unique_violation then
    perform private.fail('duplicate', 'this supplier invoice is already entered');
  when invalid_text_representation or not_null_violation or foreign_key_violation then
    perform private.fail('invalid_input', sqlerrm);
end;
$$;

-- The older copies of a purchase (what was changed, by whom, why).
create function public.purchase_versions_list(p_purchase_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  return coalesce((select jsonb_agg(jsonb_build_object('version', v.version, 'reason', v.reason, 'changed_at', v.changed_at,
                                                       'changed_by', s.full_name, 'total_paise', (v.snapshot ->> 'total_paise')::bigint)
                                    order by v.changed_at desc)
                   from public.purchase_versions v left join public.staff s on s.id = v.changed_by
                   where v.purchase_id = p_purchase_id), '[]'::jsonb);
end;
$$;

select private.lock_down_public_functions();
