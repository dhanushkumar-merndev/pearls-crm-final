-- Phase 21c (owner 04/12/2026): "while receiving payment I need EMI options; in that surgery I select
-- the treatment, so I have a track of why money came; EMI: enter the approved amount and the down
-- payment, the remaining worked out from the agreed amount, paid by UPI / card / cash; in payment
-- receipts I should be able to print one, or all of that treatment".
-- Owner's example: agreed 1,00,000 · EMI approved 60,000 · down payment 10,000 (inside the 60,000,
-- so the finance company pays 50,000) · remaining = agreed − approved = 40,000.
--
--   * payment_receipts: one per "Receive payment" (number RCPT/26-27/n), for a treatment / bill /
--     IP stay, on its day (a past day allowed, up to a year), split over several modes (one
--     payments row each, linked by receipt_id). kind 'emi' carries the EMI plan of a treatment
--     (finance company, approved, down payment, agreed); kind 'emi_finance' is the finance
--     company's money arriving later ("Finance received"); 'normal' everything else.
--   * receive_payment(p, client_id) · emi_finance_received(receipt, …) · cancel_receipt (admin) ·
--     patient_receipts · receipt_print_data · treatment_receipts_print.
--   * treatment_money also returns the EMI plan: approved, down, finance pending, remaining.

insert into public.lookup_values (kind, code, label, sort)
values ('payment_mode', 'emi_finance', 'EMI – finance company', 60)
on conflict do nothing;

-- A receipt's number: RCPT/26-27/1 from the first receipt on (admin can change it under Settings →
-- Number series; a new financial year copies the latest prefix). The series row is made when first
-- needed, so this file never uses the new enum value while it is being added.
create function private.receipt_number(p_at timestamptz)
returns text
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (select 1 from public.number_series where series_key::text = 'payment_receipt') then
    insert into public.number_series (series_key, fy, prefix, format, padding)
    values ('payment_receipt', private.fy_label(p_at), 'RCPT', '{prefix}/{fy}/{n}', 0)
    on conflict (series_key, fy) do nothing;
  end if;
  return private.take_number('payment_receipt', p_at);
end;
$$;

create table public.payment_receipts (
  id uuid primary key,
  receipt_no text not null unique,
  patient_id uuid not null references public.patients (id),
  treatment_id uuid references public.patient_treatments (id),
  bill_id uuid references public.bills (id),
  admission_id uuid references public.admissions (id),
  kind text not null default 'normal' check (kind in ('normal', 'emi', 'emi_finance')),
  received_at timestamptz not null default now(),
  total_paise bigint not null check (total_paise >= 0),
  note text check (length(note) <= 300),
  -- EMI plan (kind 'emi'); emi_finance receipts point at their plan.
  emi_provider text check (length(btrim(emi_provider)) between 1 and 120),
  emi_approved_paise bigint check (emi_approved_paise > 0),
  emi_down_paise bigint check (emi_down_paise >= 0),
  agreed_paise bigint check (agreed_paise >= 0),
  emi_plan_id uuid references public.payment_receipts (id),
  received_by uuid references public.staff (id),
  cancelled_at timestamptz,
  cancelled_by uuid references public.staff (id),
  cancel_reason text check (length(cancel_reason) <= 300),
  created_at timestamptz not null default now(),
  check (kind <> 'emi' or (treatment_id is not null and emi_approved_paise is not null and emi_down_paise is not null
                           and emi_down_paise <= emi_approved_paise)),
  check (kind <> 'emi_finance' or emi_plan_id is not null)
);
create index payment_receipts_patient on public.payment_receipts (patient_id, received_at desc, id);
create index payment_receipts_treatment on public.payment_receipts (treatment_id, received_at) where treatment_id is not null;
create index payment_receipts_plan on public.payment_receipts (emi_plan_id) where emi_plan_id is not null;
create index payment_receipts_bill on public.payment_receipts (bill_id) where bill_id is not null;
create index payment_receipts_admission on public.payment_receipts (admission_id) where admission_id is not null;
-- One live EMI plan per treatment.
create unique index payment_receipts_one_plan on public.payment_receipts (treatment_id) where kind = 'emi' and cancelled_at is null;
create trigger payment_receipts_audit after insert or update or delete on public.payment_receipts
  for each row execute function private.audit_row();

alter table public.payments add column receipt_id uuid references public.payment_receipts (id);
create index payments_receipt on public.payments (receipt_id) where receipt_id is not null;

alter table public.payment_receipts enable row level security;
grant select on public.payment_receipts to authenticated;
create policy payment_receipts_select on public.payment_receipts for select to authenticated
  using ((select private.has_role('receptionist', 'admin')));

------------------------------------------------------------------------------
-- A treatment's EMI plan and money
------------------------------------------------------------------------------
create function private.emi_plan(p_treatment_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'receipt_id', r.id, 'receipt_no', r.receipt_no, 'provider', r.emi_provider,
    'approved_paise', r.emi_approved_paise, 'down_paise', r.emi_down_paise, 'agreed_paise', r.agreed_paise,
    'finance_paise', r.emi_approved_paise - r.emi_down_paise,
    -- Finance money: its own receipts later, or paid at once inside the plan's receipt.
    'finance_received_paise', coalesce((select sum(f.total_paise) from public.payment_receipts f
                                        where f.emi_plan_id = r.id and f.kind = 'emi_finance' and f.cancelled_at is null), 0)
                              + coalesce((select sum(p.amount_paise) from public.payments p
                                          join public.lookup_values m on m.id = p.mode_id and m.code = 'emi_finance'
                                          where p.receipt_id = r.id and p.cancelled_at is null), 0),
    'remaining_paise', greatest(coalesce(r.agreed_paise, 0) - r.emi_approved_paise, 0))
  from public.payment_receipts r
  where r.treatment_id = p_treatment_id and r.kind = 'emi' and r.cancelled_at is null
  limit 1;
$$;

-- As care_links, plus the EMI plan: finance still to come is part of what is due.
create or replace function private.treatment_money(t public.patient_treatments)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with billed as (
    select coalesce(sum(b.total_paise), 0) as paise from public.bills b
    where b.treatment_id = t.id and b.status = 'finalized'
  ), allocated as (
    select coalesce(sum(a.amount_paise), 0) as paise from public.payment_allocations a
    join public.payments pay on pay.id = a.payment_id and pay.cancelled_at is null
    join public.bills b on b.id = a.bill_id and b.treatment_id = t.id
  ), unused as (
    select coalesce(sum(pay.amount_paise - coalesce((select sum(a.amount_paise) from public.payment_allocations a
                                                      where a.payment_id = pay.id), 0)), 0) as paise
    from public.payments pay
    where pay.treatment_id = t.id and pay.cancelled_at is null and pay.kind in ('payment', 'advance')
  ), plan as (select private.emi_plan(t.id) as j)
  select jsonb_build_object(
    'billed_paise', billed.paise,
    'paid_paise', allocated.paise + unused.paise,
    'advance_paise', unused.paise,
    'due_paise', greatest(greatest(coalesce(t.agreed_price_paise,
                                            case when t.pricing = 'package' then t.package_price_paise else 0 end),
                                   billed.paise) - allocated.paise - unused.paise, 0),
    'emi', plan.j,
    'emi_pending_paise', case when plan.j is null then 0
                              else greatest((plan.j ->> 'finance_paise')::bigint - (plan.j ->> 'finance_received_paise')::bigint, 0) end)
  from billed, allocated, unused, plan;
$$;

------------------------------------------------------------------------------
-- Receive payment
-- p: {patient_id, treatment_id?, bill_id?, admission_id?, received_on? ("YYYY-MM-DD", default today),
--     note?, splits: [{mode_id, amount_paise, reference?}],
--     emi?: {provider, approved_paise, down_paise, finance_paid?: bool, finance_reference?}}
-- A payment for a bill is allocated to it; otherwise it is an advance for the treatment / stay (the
-- treatment's final bill uses it).
------------------------------------------------------------------------------
create function private.receipt_paid_at(p_day date)
returns timestamptz
language sql
stable
set search_path = ''
as $$
  -- Today: now. An earlier day: that day at the same IST clock time (keeps the day's order).
  select case when p_day is null or p_day = (private.ist(now()))::date then now()
              else private.ist_at(p_day, (private.ist(now()))::time) end;
$$;

create function public.receive_payment(p jsonb, p_client_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_today date := (private.ist(now()))::date;
  v_patient uuid := (p ->> 'patient_id')::uuid;
  v_treatment public.patient_treatments;
  v_bill public.bills;
  v_admission uuid := (p ->> 'admission_id')::uuid;
  v_day date := coalesce((p ->> 'received_on')::date, v_today);
  v_at timestamptz;
  v_emi jsonb := case when jsonb_typeof(p -> 'emi') = 'object' then p -> 'emi' end;
  v_agreed bigint;
  v_approved bigint;
  v_down bigint;
  v_split jsonb;
  v_total bigint := 0;
  v_outstanding bigint;
  v_finance_mode uuid;
  v_pay uuid;
  v_n integer := 0;
  v_row public.payment_receipts;
begin
  if p_client_id is null then
    perform private.fail('invalid_input', 'client id');
  end if;
  select * into v_row from public.payment_receipts where id = p_client_id;
  if found then
    return private.receipt_card(v_row.id) || jsonb_build_object('repeat', true);
  end if;
  if v_patient is null or not exists (select 1 from public.patients where id = v_patient and merged_into_id is null) then
    perform private.fail('not_found', 'patient');
  end if;
  if v_day > v_today or v_day < v_today - 366 then
    perform private.fail('invalid_input', 'received_on');
  end if;
  v_at := private.receipt_paid_at(v_day);
  if p ->> 'treatment_id' is not null then
    select * into v_treatment from public.patient_treatments where id = (p ->> 'treatment_id')::uuid and patient_id = v_patient;
    if not found then
      perform private.fail('invalid_input', 'treatment_id');
    end if;
  end if;
  if p ->> 'bill_id' is not null then
    select * into v_bill from public.bills where id = (p ->> 'bill_id')::uuid and patient_id = v_patient;
    if not found or v_bill.status <> 'finalized' then
      perform private.fail('invalid_input', 'bill_id');
    end if;
    v_outstanding := private.bill_outstanding(v_bill.id);
  end if;
  if v_admission is not null and not exists (select 1 from public.admissions where id = v_admission and patient_id = v_patient) then
    perform private.fail('invalid_input', 'admission_id');
  end if;

  -- The modes: at least one amount, unless the finance company's whole amount is all that came.
  if jsonb_typeof(coalesce(p -> 'splits', '[]'::jsonb)) <> 'array' or jsonb_array_length(coalesce(p -> 'splits', '[]'::jsonb)) > 10 then
    perform private.fail('invalid_input', 'splits');
  end if;
  for v_split in select value from jsonb_array_elements(coalesce(p -> 'splits', '[]'::jsonb)) loop
    if (v_split ->> 'amount_paise')::bigint is null or (v_split ->> 'amount_paise')::bigint <= 0 then
      perform private.fail('invalid_input', 'amount');
    end if;
    if not exists (select 1 from public.lookup_values where id = (v_split ->> 'mode_id')::uuid and kind = 'payment_mode') then
      perform private.fail('invalid_input', 'payment mode');
    end if;
    v_total := v_total + (v_split ->> 'amount_paise')::bigint;
  end loop;

  if v_emi is not null then
    if v_treatment.id is null then
      perform private.fail('invalid_input', 'emi needs a treatment');
    end if;
    if exists (select 1 from public.payment_receipts where treatment_id = v_treatment.id and kind = 'emi' and cancelled_at is null) then
      perform private.fail('emi_exists');
    end if;
    v_agreed := coalesce(v_treatment.agreed_price_paise,
                         case when v_treatment.pricing = 'package' then v_treatment.package_price_paise end);
    v_approved := (v_emi ->> 'approved_paise')::bigint;
    v_down := coalesce((v_emi ->> 'down_paise')::bigint, 0);
    if nullif(btrim(v_emi ->> 'provider'), '') is null then
      perform private.fail('invalid_input', 'provider');
    end if;
    if v_approved is null or v_approved <= 0 or (v_agreed is not null and v_agreed > 0 and v_approved > v_agreed) then
      perform private.fail('emi_over_agreed');
    end if;
    if v_down < 0 or v_down > v_approved then
      perform private.fail('emi_down_over_approved');
    end if;
    if coalesce((v_emi ->> 'finance_paid')::boolean, false) then
      select id into v_finance_mode from public.lookup_values where kind = 'payment_mode' and code = 'emi_finance';
      v_total := v_total + (v_approved - v_down);
    end if;
  end if;
  if v_total <= 0 then
    perform private.fail('invalid_input', 'amount');
  end if;
  if v_bill.id is not null and v_total > v_outstanding then
    perform private.fail('over_allocated', 'more than the bill');
  end if;

  insert into public.payment_receipts (id, receipt_no, patient_id, treatment_id, bill_id, admission_id, kind, received_at,
                                       total_paise, note, emi_provider, emi_approved_paise, emi_down_paise, agreed_paise, received_by)
  values (p_client_id, private.receipt_number(v_at), v_patient,
          coalesce(v_treatment.id, v_bill.treatment_id), v_bill.id, coalesce(v_admission, v_bill.admission_id),
          case when v_emi is not null then 'emi' else 'normal' end, v_at, v_total, nullif(btrim(p ->> 'note'), ''),
          nullif(btrim(v_emi ->> 'provider'), ''), v_approved, case when v_emi is not null then v_down end,
          case when v_emi is not null then v_agreed end, v_staff)
  returning * into v_row;

  for v_split in
    select value from jsonb_array_elements(coalesce(p -> 'splits', '[]'::jsonb))
    union all
    select jsonb_build_object('mode_id', v_finance_mode, 'amount_paise', v_approved - v_down,
                              'reference', v_emi ->> 'finance_reference') where v_finance_mode is not null
  loop
    v_n := v_n + 1;
    insert into public.payments (patient_id, kind, mode_id, amount_paise, reference, received_at, received_by, treatment_id,
                                 admission_id, note, receipt_id)
    values (v_patient, case when v_bill.id is not null then 'payment' else 'advance' end::public.payment_kind,
            (v_split ->> 'mode_id')::uuid, (v_split ->> 'amount_paise')::bigint, nullif(left(btrim(v_split ->> 'reference'), 80), ''),
            v_at, v_staff, v_row.treatment_id, v_row.admission_id, v_row.note, v_row.id)
    returning id into v_pay;
    if v_bill.id is not null then
      if private.allocate_payment(v_pay, v_bill.id, (v_split ->> 'amount_paise')::bigint) < (v_split ->> 'amount_paise')::bigint then
        perform private.fail('over_allocated', 'more than the bill');
      end if;
    end if;
    perform private.library_used('lookup_values', (v_split ->> 'mode_id')::uuid);
  end loop;
  return private.receipt_card(v_row.id) || jsonb_build_object('repeat', false);
exception
  when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
    perform private.fail('invalid_input');
end;
$$;

-- What is still unpaid on a finalized bill (its own total plus carried bills, less allocations).
create function private.bill_outstanding(p_bill_id uuid)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
  select greatest(b.total_paise + coalesce(b.carried_in_paise, 0)
                  - coalesce((select sum(a.amount_paise) from public.payment_allocations a
                              join public.payments p on p.id = a.payment_id and p.cancelled_at is null
                              where a.bill_id = b.id), 0), 0)
  from public.bills b where b.id = p_bill_id;
$$;

-- The finance company's money arrived (the EMI plan's finance amount, or part of it).
create function public.emi_finance_received(p_plan_id uuid, p_received_on date, p_amount_paise bigint, p_reference text,
                                            p_client_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_today date := (private.ist(now()))::date;
  v_plan public.payment_receipts;
  v_left bigint;
  v_at timestamptz;
  v_row public.payment_receipts;
begin
  if p_client_id is null then
    perform private.fail('invalid_input', 'client id');
  end if;
  select * into v_row from public.payment_receipts where id = p_client_id;
  if found then
    return private.receipt_card(v_row.id) || jsonb_build_object('repeat', true);
  end if;
  select * into v_plan from public.payment_receipts where id = p_plan_id and kind = 'emi' and cancelled_at is null for update;
  if not found then
    perform private.fail('not_found');
  end if;
  v_left := v_plan.emi_approved_paise - v_plan.emi_down_paise
            - coalesce((select sum(total_paise) from public.payment_receipts
                        where emi_plan_id = v_plan.id and kind = 'emi_finance' and cancelled_at is null), 0)
            - coalesce((select sum(p.amount_paise) from public.payments p join public.lookup_values m on m.id = p.mode_id
                        where p.receipt_id = v_plan.id and m.code = 'emi_finance' and p.cancelled_at is null), 0);
  if p_amount_paise is null or p_amount_paise <= 0 or p_amount_paise > v_left then
    perform private.fail('over_allocated', 'more than the finance amount still to come');
  end if;
  if coalesce(p_received_on, v_today) > v_today or coalesce(p_received_on, v_today) < v_today - 366 then
    perform private.fail('invalid_input', 'received_on');
  end if;
  v_at := private.receipt_paid_at(p_received_on);
  insert into public.payment_receipts (id, receipt_no, patient_id, treatment_id, kind, received_at, total_paise, emi_plan_id,
                                       emi_provider, received_by)
  values (p_client_id, private.receipt_number(v_at), v_plan.patient_id, v_plan.treatment_id, 'emi_finance',
          v_at, p_amount_paise, v_plan.id, v_plan.emi_provider, v_staff)
  returning * into v_row;
  insert into public.payments (patient_id, kind, mode_id, amount_paise, reference, received_at, received_by, treatment_id, receipt_id)
  values (v_plan.patient_id, 'advance', (select id from public.lookup_values where kind = 'payment_mode' and code = 'emi_finance'),
          p_amount_paise, nullif(left(btrim(p_reference), 80), ''), v_at, v_staff, v_plan.treatment_id, v_row.id);
  return private.receipt_card(v_row.id) || jsonb_build_object('repeat', false);
end;
$$;

-- Admin: a receipt typed by mistake. Its payments are cancelled (bills owe again); the number stays.
create function public.cancel_receipt(p_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_admin uuid := private.require_staff(array['admin']::public.staff_role[]);
  v_row public.payment_receipts;
  v_pay uuid;
begin
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform private.fail('reason_required');
  end if;
  select * into v_row from public.payment_receipts where id = p_id and cancelled_at is null for update;
  if not found then
    perform private.fail('not_found');
  end if;
  if v_row.kind = 'emi' and exists (select 1 from public.payment_receipts where emi_plan_id = v_row.id and cancelled_at is null) then
    perform private.fail('cancel_finance_first');
  end if;
  for v_pay in select id from public.payments where receipt_id = p_id and cancelled_at is null loop
    perform public.cancel_payment(v_pay, p_reason);
  end loop;
  update public.payment_receipts set cancelled_at = now(), cancelled_by = v_admin, cancel_reason = btrim(p_reason) where id = p_id;
end;
$$;

------------------------------------------------------------------------------
-- Reading receipts
------------------------------------------------------------------------------
create function private.receipt_card(p_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'id', r.id, 'receipt_no', r.receipt_no, 'patient_id', r.patient_id, 'kind', r.kind, 'received_at', r.received_at,
    'total_paise', r.total_paise, 'note', r.note, 'treatment_id', r.treatment_id, 'treatment', t.name,
    'bill_id', r.bill_id, 'bill_no', b.bill_no, 'admission_id', r.admission_id, 'ip_number', a.ip_number,
    'emi_provider', r.emi_provider, 'emi_approved_paise', r.emi_approved_paise, 'emi_down_paise', r.emi_down_paise,
    'agreed_paise', r.agreed_paise, 'emi_plan_id', r.emi_plan_id,
    'received_by_name', s.full_name, 'cancelled_at', r.cancelled_at, 'cancel_reason', r.cancel_reason,
    'lines', coalesce((select jsonb_agg(jsonb_build_object('mode', m.label, 'mode_code', m.code, 'amount_paise', p.amount_paise,
                                                           'reference', p.reference) order by p.created_at, p.id)
                       from public.payments p left join public.lookup_values m on m.id = p.mode_id
                       where p.receipt_id = r.id), '[]'::jsonb))
  from public.payment_receipts r
  left join public.patient_treatments t on t.id = r.treatment_id
  left join public.bills b on b.id = r.bill_id
  left join public.admissions a on a.id = r.admission_id
  left join public.staff s on s.id = r.received_by
  where r.id = p_id;
$$;

create function public.patient_receipts(p_patient_id uuid, p_treatment_id uuid default null, p_limit integer default 50)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  return coalesce((
    select jsonb_agg(private.receipt_card(x.id) order by x.received_at desc, x.id desc)
    from (select r.id, r.received_at from public.payment_receipts r
          where r.patient_id = p_patient_id and (p_treatment_id is null or r.treatment_id = p_treatment_id)
          order by r.received_at desc, r.id desc
          limit least(greatest(coalesce(p_limit, 50), 1), 100)) x), '[]'::jsonb);
end;
$$;

create function public.receipt_print_data(p_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_r public.payment_receipts;
  v_t public.patient_treatments;
begin
  perform private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  select * into v_r from public.payment_receipts where id = p_id;
  if not found then
    perform private.fail('not_found');
  end if;
  select * into v_t from public.patient_treatments where id = v_r.treatment_id;
  return private.receipt_card(v_r.id) || jsonb_build_object(
    'header', private.clinic_snapshot('procedure_receipt'),
    'patient_strip', private.patient_snapshot(v_r.patient_id, v_t.doctor_id),
    'money', case when v_t.id is not null then private.treatment_money(v_t) end,
    'plan', case when v_r.kind = 'emi_finance' then private.receipt_card(v_r.emi_plan_id) end);
end;
$$;

-- Every receipt of one treatment, with its money (agreed, paid, EMI, balance).
create function public.treatment_receipts_print(p_treatment_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_t public.patient_treatments;
begin
  perform private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  select * into v_t from public.patient_treatments where id = p_treatment_id;
  if not found then
    perform private.fail('not_found');
  end if;
  return jsonb_build_object(
    'treatment', jsonb_build_object('id', v_t.id, 'name', v_t.name, 'start_date', v_t.start_date, 'status', v_t.status,
                                    'agreed_price_paise', v_t.agreed_price_paise, 'package_price_paise', v_t.package_price_paise,
                                    'pricing', v_t.pricing),
    'money', private.treatment_money(v_t),
    'header', private.clinic_snapshot('procedure_receipt'),
    'patient_strip', private.patient_snapshot(v_t.patient_id, v_t.doctor_id),
    'receipts', coalesce((select jsonb_agg(private.receipt_card(r.id) order by r.received_at, r.id)
                          from public.payment_receipts r where r.treatment_id = v_t.id), '[]'::jsonb),
    -- Payments made before receipts existed (or at Finalize of a bill) for this treatment.
    'other_payments', coalesce((select jsonb_agg(jsonb_build_object('received_at', p.received_at, 'mode', m.label,
                                                                    'amount_paise', p.amount_paise, 'reference', p.reference)
                                                 order by p.received_at)
                                from public.payments p left join public.lookup_values m on m.id = p.mode_id
                                where p.receipt_id is null and p.cancelled_at is null and p.kind in ('payment', 'advance')
                                  and (p.treatment_id = v_t.id
                                       or exists (select 1 from public.payment_allocations a join public.bills b on b.id = a.bill_id
                                                  where a.payment_id = p.id and b.treatment_id = v_t.id))), '[]'::jsonb));
end;
$$;

revoke all on function private.receipt_paid_at(date) from public;

select private.lock_down_public_functions();
