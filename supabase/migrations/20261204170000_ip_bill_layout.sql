-- Phase 21f (owner 04/12/2026, with the clinic's "FORMAT OF IP BILL" sample): the breakdown bill and
-- the IP final bill print in that layout — a grid of patient / stay facts, a summary of charges by
-- group with bill amount / received / balance, then each group's lines with date, SAC / HSN,
-- charges, qty, CGST, SGST, discount and amount, bed details, and the payment receipts.
--   * breakdown_bill_lines.hsn_sac and discount_paise, copied from the source bill lines (and
--     editable like the rest of a breakdown line).
--   * ip_bill_extras(bill | breakdown): the stay (room type, bed, attender, procedures, surgeons),
--     referred by, and the payments with their receipt numbers (for a breakdown: what was paid on
--     its source bills).

alter table public.breakdown_bill_lines
  add column hsn_sac text check (hsn_sac ~ '^[0-9]{4,8}$'),
  add column discount_paise bigint not null default 0 check (discount_paise >= 0);

create or replace function private.bb_lines_from(p_bill_ids uuid[])
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'category_id', x.cat, 'description', i.description,
           'service_date', coalesce(i.service_date, (private.ist(b.bill_at))::date),
           'qty', i.qty,
           'unit_paise', private.round_div(i.total_paise::numeric * 1000, greatest(round(i.qty * 1000), 1)),
           'gst_rate_bp', i.gst_rate_bp, 'amount_paise', i.total_paise, 'source_bill_item_id', i.id,
           'hsn_sac', i.hsn_sac, 'discount_paise', i.discount_paise)
         order by coalesce(c.sort, 1000), c.label, b.bill_at, b.id, i.line_no), '[]'::jsonb)
  from public.bills b
  join public.bill_items i on i.bill_id = b.id
  left join public.bill_items si on si.id = i.carried_from_item_id
  cross join lateral (
    select coalesce(i.category_id,
                    case when b.bill_type = 'pharmacy_invoice' or i.kind = 'pharmacy'
                         then (select lv.id from public.lookup_values lv where lv.kind = 'bill_category' and lv.code = 'pharmacy') end) as cat
  ) x
  left join public.lookup_values c on c.id = x.cat
  where b.id = any (p_bill_ids) and b.status = 'finalized'
    and not (i.kind = 'carried_in' and si.bill_id is not null and si.bill_id = any (p_bill_ids));
$$;

create or replace function private.bb_write_lines(p_id uuid, p_lines jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_line jsonb;
  v_no integer;
  v_desc text;
  v_qty numeric;
  v_unit bigint;
  v_amount bigint;
  v_gst integer;
  v_cat uuid;
  v_src uuid;
  v_code text;
  v_disc bigint;
begin
  if jsonb_typeof(coalesce(p_lines, '[]')) <> 'array' or jsonb_array_length(coalesce(p_lines, '[]')) > 300 then
    perform private.fail('invalid_input', 'lines (at most 300)');
  end if;
  delete from public.breakdown_bill_lines where breakdown_id = p_id;
  for v_line, v_no in select e.value, e.ordinality from jsonb_array_elements(coalesce(p_lines, '[]')) with ordinality e loop
    if jsonb_typeof(v_line) <> 'object' then
      perform private.fail('invalid_input', 'line');
    end if;
    v_desc := btrim(coalesce(v_line ->> 'description', ''));
    if length(v_desc) not between 1 and 300 then
      perform private.fail('invalid_input', format('line %s: description', v_no));
    end if;
    v_qty := coalesce((v_line ->> 'qty')::numeric, 1);
    if v_qty <= 0 or v_qty > 9999999 then
      perform private.fail('invalid_quantity', format('line %s', v_no));
    end if;
    v_unit := coalesce((v_line ->> 'unit_paise')::bigint, 0);
    v_amount := coalesce((v_line ->> 'amount_paise')::bigint, private.round_div(v_unit::numeric * round(v_qty * 1000), 1000));
    if v_unit < 0 or v_amount < 0 or v_amount > 1000000000000 then
      perform private.fail('invalid_input', format('line %s: amount', v_no));
    end if;
    v_gst := coalesce((v_line ->> 'gst_rate_bp')::integer, 0);
    if v_gst not between 0 and 4000 then
      perform private.fail('invalid_input', format('line %s: GST rate', v_no));
    end if;
    v_cat := (v_line ->> 'category_id')::uuid;
    if v_cat is not null and not exists (select 1 from public.lookup_values where id = v_cat and kind = 'bill_category') then
      perform private.fail('invalid_input', format('line %s: category', v_no));
    end if;
    v_src := (v_line ->> 'source_bill_item_id')::uuid;
    if v_src is not null and not exists (select 1 from public.bill_items where id = v_src) then
      v_src := null;
    end if;
    v_code := nullif(regexp_replace(coalesce(v_line ->> 'hsn_sac', ''), '\s', '', 'g'), '');
    if v_code is not null and v_code !~ '^[0-9]{4,8}$' then
      perform private.fail('invalid_input', format('line %s: HSN / SAC', v_no));
    end if;
    v_disc := coalesce((v_line ->> 'discount_paise')::bigint, 0);
    if v_disc < 0 then
      perform private.fail('invalid_input', format('line %s: discount', v_no));
    end if;
    insert into public.breakdown_bill_lines (breakdown_id, line_no, category_id, description, service_date, qty, unit_paise,
                                             gst_rate_bp, amount_paise, source_bill_item_id, hsn_sac, discount_paise)
    values (p_id, v_no, v_cat, v_desc, (v_line ->> 'service_date')::date, v_qty, v_unit, v_gst, v_amount, v_src, v_code, v_disc);
  end loop;
  update public.breakdown_bills
     set total_paise = coalesce((select sum(amount_paise) from public.breakdown_bill_lines where breakdown_id = p_id), 0)
   where id = p_id;
end;
$$;

-- What the IP-bill layout prints besides the lines.
create function public.ip_bill_extras(p_bill_id uuid default null, p_breakdown_id uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_admission uuid;
  v_bills uuid[];
  v_referred text;
begin
  perform private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  if p_bill_id is not null then
    select b.admission_id, b.referred_by_text into v_admission, v_referred from public.bills b where b.id = p_bill_id;
    if not found then
      perform private.fail('not_found');
    end if;
    v_bills := array[p_bill_id] || private.carried_bill_ids(p_bill_id);
  elsif p_breakdown_id is not null then
    select bb.admission_id into v_admission from public.breakdown_bills bb where bb.id = p_breakdown_id;
    if not found then
      perform private.fail('not_found');
    end if;
    v_bills := array(select distinct i.bill_id from public.breakdown_bill_lines l join public.bill_items i on i.id = l.source_bill_item_id
                     where l.breakdown_id = p_breakdown_id);
    v_bills := v_bills || array(select x from unnest(v_bills) b, unnest(private.carried_bill_ids(b)) x);
    select string_agg(distinct b.referred_by_text, ', ') into v_referred from public.bills b where b.id = any (v_bills);
  else
    perform private.fail('invalid_input');
  end if;
  return jsonb_build_object(
    'referred_by', v_referred,
    'stay', (select jsonb_build_object(
               'ip_number', a.ip_number, 'admitted_at', a.admitted_at, 'discharged_at', a.discharged_at,
               'room_type', r.name, 'room_label', a.room_label,
               'attender', nullif(concat_ws(' / ', nullif(a.attender_name, ''), nullif(a.attender_phone, '')), ''),
               'procedures', to_jsonb(a.procedures), 'diagnosis', a.diagnosis,
               'surgeons', (select string_agg(coalesce(d.display_name, d.full_name), ' / ' order by s.role = 'primary' desc, d.full_name)
                              from public.admission_surgeons s join public.doctors d on d.id = s.doctor_id where s.admission_id = a.id))
             from public.admissions a left join public.room_types r on r.id = a.room_type_id where a.id = v_admission),
    'payments', coalesce((
      select jsonb_agg(jsonb_build_object('receipt_no', rc.receipt_no, 'received_at', p.received_at, 'mode', m.label,
                                          'reference', p.reference, 'amount_paise', x.amount_paise) order by p.received_at, p.id)
      from (select a.payment_id, sum(a.amount_paise) as amount_paise from public.payment_allocations a
            where a.bill_id = any (v_bills) group by a.payment_id) x
      join public.payments p on p.id = x.payment_id and p.cancelled_at is null
      join public.lookup_values m on m.id = p.mode_id
      left join public.payment_receipts rc on rc.id = p.receipt_id), '[]'::jsonb));
end;
$$;

select private.lock_down_public_functions();
