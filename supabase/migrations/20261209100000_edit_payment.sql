-- Edit a payment (owner 09/12/2026: "a bill paid ₹200 cash, I want to change it to ₹500 UPI, same bill").
-- Reception and admin change a payment's mode, amount and reference with a reason; it stays the same
-- payment (same bill, same receipt number, same date). The old values are kept in payment_versions.
--   * a bill payment that grows is put on the same bill (never more than the bill still owes);
--   * a payment that shrinks gives back from its last bill first;
--   * an advance or refund change may not leave the patient's advance below zero;
--   * EMI amounts (down / remaining part, finance company's money) keep their amount: the receipt
--     must still add up to the plan. Their mode / reference can change (not to the finance mode);
--   * the receipt's total follows its payments.

create table public.payment_versions (
  id uuid primary key default gen_random_uuid(),
  payment_id uuid not null references public.payments (id) on delete cascade,
  before jsonb not null,
  after jsonb not null,
  reason text not null check (length(btrim(reason)) between 3 and 300),
  changed_by uuid references public.staff (id),
  changed_at timestamptz not null default now()
);
create index payment_versions_payment on public.payment_versions (payment_id, changed_at desc);
create index payment_versions_changed_by on public.payment_versions (changed_by);
alter table public.payment_versions enable row level security;
grant select on public.payment_versions to authenticated;
create policy payment_versions_select on public.payment_versions for select to authenticated
  using ((select private.has_role('receptionist', 'admin')));

------------------------------------------------------------------------------
-- What the Edit payment dialog shows: the payment, its bills, its limit, its history.
------------------------------------------------------------------------------
create function private.payment_detail(p_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', p.id, 'patient_id', p.patient_id, 'kind', p.kind, 'received_at', p.received_at,
    'mode', jsonb_build_object('id', m.id, 'label', m.label), 'mode_code', m.code,
    'amount_paise', p.amount_paise, 'reference', p.reference, 'note', p.note,
    'receipt_id', p.receipt_id, 'receipt_no', r.receipt_no, 'emi_part', p.emi_part,
    'cancelled', p.cancelled_at is not null,
    -- EMI money keeps its amount (the receipt must still match the plan).
    'amount_locked', p.emi_part is not null or m.code = 'emi_finance',
    'mode_locked', m.code = 'emi_finance',
    'bills', coalesce((select jsonb_agg(jsonb_build_object('bill_id', x.bill_id, 'bill_no', b.bill_no, 'amount_paise', x.amount_paise)
                                        order by b.bill_at, b.id)
                       from (select a.bill_id, sum(a.amount_paise) as amount_paise from public.payment_allocations a
                             where a.payment_id = p.id group by a.bill_id) x
                       join public.bills b on b.id = x.bill_id), '[]'::jsonb),
    -- The most a bill payment can become: itself + what its bills (and the bills carried into them) still owe.
    'max_paise', case when p.kind = 'payment' and exists (select 1 from public.payment_allocations a where a.payment_id = p.id)
                      then p.amount_paise + coalesce((
                        select sum(private.bill_outstanding(x.id)) from (
                          select distinct b2.id from public.payment_allocations a
                          cross join lateral (select a.bill_id as id
                                              union select unnest(private.carried_bill_ids(a.bill_id))) b2
                          where a.payment_id = p.id) x), 0)
                 end,
    'history', coalesce((select jsonb_agg(jsonb_build_object('changed_at', v.changed_at, 'by', s.full_name, 'reason', v.reason,
                                                             'before', v.before, 'after', v.after) order by v.changed_at desc, v.id)
                         from public.payment_versions v left join public.staff s on s.id = v.changed_by
                         where v.payment_id = p.id), '[]'::jsonb))
  from public.payments p
  join public.lookup_values m on m.id = p.mode_id
  left join public.payment_receipts r on r.id = p.receipt_id
  where p.id = p_id;
$$;
revoke all on function private.payment_detail(uuid) from public;

create function public.payment_detail(p_payment_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_out jsonb;
begin
  perform private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_out := private.payment_detail(p_payment_id);
  if v_out is null then
    perform private.fail('not_found');
  end if;
  return v_out;
end;
$$;

------------------------------------------------------------------------------
-- The bill page's Payments card: each payment on this bill (and the bills carried into it), editable.
------------------------------------------------------------------------------
create function public.bill_payments(p_bill_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  return coalesce((
    select jsonb_agg(jsonb_build_object('payment_id', x.payment_id, 'received_at', p.received_at, 'mode', m.label,
                                        'reference', p.reference, 'amount_paise', x.amount_paise,
                                        'payment_paise', p.amount_paise, 'receipt_id', p.receipt_id, 'receipt_no', r.receipt_no,
                                        'edits', (select count(*) from public.payment_versions v where v.payment_id = p.id))
                     order by p.received_at, p.id)
    from (select a.payment_id, sum(a.amount_paise) as amount_paise from public.payment_allocations a
          where a.bill_id = p_bill_id or a.bill_id = any (private.carried_bill_ids(p_bill_id))
          group by a.payment_id) x
    join public.payments p on p.id = x.payment_id and p.cancelled_at is null
    join public.lookup_values m on m.id = p.mode_id
    left join public.payment_receipts r on r.id = p.receipt_id), '[]'::jsonb);
end;
$$;

------------------------------------------------------------------------------
-- Edit
------------------------------------------------------------------------------
create function public.edit_payment(p_payment_id uuid, p jsonb, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_pay public.payments;
  v_old_code text;
  v_mode uuid;
  v_amount bigint;
  v_ref text;
  v_alloc bigint;
  v_cut bigint;
  v_bill uuid;
  a record;
begin
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform private.fail('reason_required');
  end if;
  select * into v_pay from public.payments where id = p_payment_id for update;
  if not found or v_pay.cancelled_at is not null then
    perform private.fail('not_found');
  end if;
  select code into v_old_code from public.lookup_values where id = v_pay.mode_id;
  v_mode := coalesce((p ->> 'mode_id')::uuid, v_pay.mode_id);
  v_amount := coalesce((p ->> 'amount_paise')::bigint, v_pay.amount_paise);
  v_ref := case when p ? 'reference' then nullif(left(btrim(coalesce(p ->> 'reference', '')), 80), '') else v_pay.reference end;
  if v_amount <= 0 then
    perform private.fail('invalid_input', 'amount');
  end if;
  if not exists (select 1 from public.lookup_values where id = v_mode and kind = 'payment_mode') then
    perform private.fail('invalid_input', 'payment mode');
  end if;
  if v_amount <> v_pay.amount_paise and (v_pay.emi_part is not null or v_old_code = 'emi_finance') then
    perform private.fail('payment_locked');
  end if;
  if v_mode <> v_pay.mode_id then
    if v_old_code = 'emi_finance' then
      perform private.fail('payment_locked');
    end if;
    perform private.patient_paid_mode(v_mode);
  end if;
  if v_mode = v_pay.mode_id and v_amount = v_pay.amount_paise and v_ref is not distinct from v_pay.reference then
    return private.payment_detail(v_pay.id);
  end if;

  perform set_config('app.reason', btrim(p_reason), true);
  insert into public.payment_versions (payment_id, before, after, reason, changed_by)
  values (v_pay.id,
          jsonb_build_object('mode_id', v_pay.mode_id, 'mode', (select label from public.lookup_values where id = v_pay.mode_id),
                             'amount_paise', v_pay.amount_paise, 'reference', v_pay.reference),
          jsonb_build_object('mode_id', v_mode, 'mode', (select label from public.lookup_values where id = v_mode),
                             'amount_paise', v_amount, 'reference', v_ref),
          btrim(p_reason), v_staff);

  -- Smaller: give back from the last bill it paid first (an allocation can't exceed the payment).
  select coalesce(sum(amount_paise), 0) into v_alloc from public.payment_allocations where payment_id = v_pay.id;
  if v_amount < v_alloc then
    v_cut := v_alloc - v_amount;
    for a in select x.id, x.amount_paise from public.payment_allocations x
             where x.payment_id = v_pay.id order by x.created_at desc, x.id desc loop
      exit when v_cut <= 0;
      if a.amount_paise <= v_cut then
        delete from public.payment_allocations where id = a.id;
        v_cut := v_cut - a.amount_paise;
      else
        update public.payment_allocations set amount_paise = amount_paise - v_cut where id = a.id;
        v_cut := 0;
      end if;
    end loop;
  end if;

  update public.payments set mode_id = v_mode, amount_paise = v_amount, reference = v_ref where id = v_pay.id;

  -- Bigger bill payment that paid its bill(s) in full: the extra goes on the same bill. It must fit.
  if v_amount > v_pay.amount_paise and v_pay.kind = 'payment' and v_alloc > 0 and v_alloc = v_pay.amount_paise then
    select coalesce(r.bill_id, (select x.bill_id from public.payment_allocations x where x.payment_id = v_pay.id
                                order by x.created_at, x.id limit 1))
      into v_bill
      from (select 1) one left join public.payment_receipts r on r.id = v_pay.receipt_id;
    if private.allocate_payment(v_pay.id, v_bill, v_amount - v_pay.amount_paise) < v_amount - v_pay.amount_paise then
      perform private.fail('over_allocated', 'more than the bill');
    end if;
  end if;

  -- A smaller advance (or a bigger refund) can't leave less advance than was already refunded / used.
  if private.patient_credit(v_pay.patient_id) < 0 then
    perform private.fail('over_allocated', 'the advance is already used or refunded');
  end if;

  if v_pay.receipt_id is not null then
    update public.payment_receipts r
       set total_paise = (select coalesce(sum(x.amount_paise), 0) from public.payments x
                          where x.receipt_id = r.id and x.cancelled_at is null)
     where r.id = v_pay.receipt_id;
  end if;
  if v_mode <> v_pay.mode_id then
    perform private.library_used('lookup_values', v_mode);
  end if;
  return private.payment_detail(v_pay.id);
exception
  when invalid_text_representation or numeric_value_out_of_range then
    perform private.fail('invalid_input');
end;
$$;

select private.lock_down_public_functions();
