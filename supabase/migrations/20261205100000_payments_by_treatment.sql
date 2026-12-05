-- Payments tab + payments linked to their treatment + EMI down payment on the same receipt
-- (owner 05/12/2026: "separate to new tab … link like that surgery those payment … under the care",
-- "EMI: approved 12,000, down payment 2,000 — it should create a payment automatically and I select
-- cash or UPI").
--
-- payments.emi_part: on an EMI receipt each amount is the down payment ('down') or part of the
-- remaining = agreed − approved ('remaining'). receive_payment now insists the down payment comes in
-- full on the plan's receipt (it was easy to save the plan without it and take it on a second receipt).
-- The timeline's payment entries and the new treatment_payments carry the treatment, IP stay and receipt.

alter table public.payments add column emi_part text check (emi_part in ('down', 'remaining'));

create or replace function public.receive_payment(p jsonb, p_client_id uuid)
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
  v_part text;
  v_down_paid bigint := 0;
  v_rest_paid bigint := 0;
  v_untagged boolean := false;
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
    v_part := nullif(v_split ->> 'part', '');
    if v_part is not null and v_part not in ('down', 'remaining') then
      perform private.fail('invalid_input', 'part');
    end if;
    if v_part = 'down' then
      v_down_paid := v_down_paid + (v_split ->> 'amount_paise')::bigint;
    elsif v_part = 'remaining' then
      v_rest_paid := v_rest_paid + (v_split ->> 'amount_paise')::bigint;
    else
      v_untagged := true;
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
  -- 05/12/2026: an EMI receipt says what each amount is. The down payment comes in full now, in one or
  -- more modes; anything else is part of the remaining (agreed − approved). Without EMI, no parts.
  if v_emi is not null then
    if v_untagged then
      perform private.fail('invalid_input', 'part');
    end if;
    if v_down_paid <> v_down then
      perform private.fail('emi_down_unpaid');
    end if;
    if v_agreed is not null and v_rest_paid > greatest(v_agreed - v_approved, 0) then
      perform private.fail('emi_remaining_over');
    end if;
  elsif v_down_paid + v_rest_paid > 0 then
    perform private.fail('invalid_input', 'part');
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
                                 admission_id, note, receipt_id, emi_part)
    values (v_patient, case when v_bill.id is not null then 'payment' else 'advance' end::public.payment_kind,
            (v_split ->> 'mode_id')::uuid, (v_split ->> 'amount_paise')::bigint, nullif(left(btrim(v_split ->> 'reference'), 80), ''),
            v_at, v_staff, v_row.treatment_id, v_row.admission_id, v_row.note, v_row.id, nullif(v_split ->> 'part', ''))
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

create or replace function private.receipt_card(p_id uuid)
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
                                                           'reference', p.reference, 'part', p.emi_part) order by p.created_at, p.id)
                       from public.payments p left join public.lookup_values m on m.id = p.mode_id
                       where p.receipt_id = r.id), '[]'::jsonb))
  from public.payment_receipts r
  left join public.patient_treatments t on t.id = r.treatment_id
  left join public.bills b on b.id = r.bill_id
  left join public.admissions a on a.id = r.admission_id
  left join public.staff s on s.id = r.received_by
  where r.id = p_id;
$$;

create or replace function private.patient_events(p_patient_id uuid)
returns table (at timestamptz, id uuid, kind text, title text, ref jsonb)
language sql
stable
security definer
set search_path = ''
as $$
  select p.created_at, p.id, 'registered', 'Registered — UHID ' || p.uhid, jsonb_build_object('uhid', p.uhid)
  from public.patients p where p.id = p_patient_id
  union all
  select d.created_at, d.id, 'document', d.title,
         jsonb_build_object('document_id', d.id, 'file_id', d.file_id, 'kind', l.label)
  from public.documents d left join public.lookup_values l on l.id = d.kind_id
  where d.patient_id = p_patient_id and not d.archived
  union all
  select m.merged_at, m.id, 'merged', 'Merged another record into this one',
         jsonb_build_object('from_id', m.from_id, 'moved', m.moved)
  from public.patient_merges m where m.into_id = p_patient_id
  union all
  select coalesce(a.slot_start, a.arrived_at, a.created_at), a.id, 'appointment',
         coalesce(dr.display_name, dr.full_name, 'Walk-in') || ' — ' || a.status::text,
         jsonb_build_object('status', a.status, 'type', a.type, 'doctor_id', a.doctor_id,
                            'doctor', coalesce(dr.display_name, dr.full_name))
  from public.appointments a left join public.doctors dr on dr.id = a.doctor_id
  where a.patient_id = p_patient_id and a.status <> 'rescheduled'
  union all
  select t.created_at, t.id, 'treatment', 'Started ' || t.name, jsonb_build_object('treatment_id', t.id, 'status', t.status)
  from public.patient_treatments t where t.patient_id = p_patient_id
  union all
  select private.ist_at(s.actual_date, '12:00'), s.id, 'session',
         format('%s — session %s done', t.name, s.seq), jsonb_build_object('treatment_id', t.id, 'seq', s.seq)
  from public.treatment_sessions s join public.patient_treatments t on t.id = s.treatment_id
  where s.patient_id = p_patient_id and s.status = 'done' and s.actual_date is not null
  union all
  -- IP stay: admitted, and discharged once that happens (a cancelled admission shows as cancelled).
  select a.admitted_at, a.id, 'admission', 'Admitted — IP ' || a.ip_number,
         jsonb_build_object('admission_id', a.id, 'event', case when a.status = 'cancelled' then 'cancelled' else 'admitted' end,
                            'ip_number', a.ip_number, 'room', r.name)
  from public.admissions a left join public.room_types r on r.id = a.room_type_id
  where a.patient_id = p_patient_id
  union all
  select a.discharged_at, a.id, 'discharge', 'Discharged — IP ' || a.ip_number,
         jsonb_build_object('admission_id', a.id, 'ip_number', a.ip_number,
                            'nights', private.room_days(a.admitted_at, a.discharged_at))
  from public.admissions a
  where a.patient_id = p_patient_id and a.discharged_at is not null and a.status <> 'cancelled'
  union all
  select coalesce(b.bill_at, b.created_at), b.id, 'bill', format('%s %s — %s', b.bill_type, b.bill_no, b.status),
         jsonb_build_object('bill_id', b.id, 'bill_type', b.bill_type, 'bill_no', b.bill_no, 'status', b.status,
                            'total_paise', b.total_paise + b.carried_in_paise,
                            'ip_number', (select ip_number from public.admissions where id = b.admission_id))
  from public.bills b where b.patient_id = p_patient_id and b.status <> 'draft'
  union all
  -- Payment / advance / refund: amount, mode, reference, the bills it paid, and (05/12) the treatment / IP
  -- stay it is for, its receipt and its EMI part.
  select p.received_at, p.id, 'payment', format('%s received', p.kind),
         jsonb_build_object('payment_id', p.id, 'kind', p.kind, 'amount_paise', p.amount_paise, 'mode', mo.label,
                            'reference', p.reference, 'note', p.note, 'cancelled', p.cancelled_at is not null,
                            'treatment_id', p.treatment_id, 'treatment', (select t.name from public.patient_treatments t where t.id = p.treatment_id),
                            'admission_id', p.admission_id, 'ip_number', (select a.ip_number from public.admissions a where a.id = p.admission_id),
                            'receipt_id', p.receipt_id, 'receipt_no', (select r.receipt_no from public.payment_receipts r where r.id = p.receipt_id),
                            'emi_part', p.emi_part,
                            'bills', coalesce((
                              select jsonb_agg(jsonb_build_object('bill_id', b.id, 'bill_no', b.bill_no, 'amount_paise', al.amount_paise)
                                               order by b.bill_at)
                              from public.payment_allocations al join public.bills b on b.id = al.bill_id
                              where al.payment_id = p.id), '[]'::jsonb))
  from public.payments p left join public.lookup_values mo on mo.id = p.mode_id
  where p.patient_id = p_patient_id;
$$;

-- A treatment's money, for its card on the Care tab: every payment, advance (EMI included) and refund
-- linked to it, newest first, with mode, receipt and the bills it paid. Reception and admin, like receipts.
create function public.treatment_payments(p_treatment_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'payment_id', p.id, 'kind', p.kind, 'amount_paise', p.amount_paise, 'mode', mo.label, 'mode_code', mo.code,
             'reference', p.reference, 'note', p.note, 'received_at', p.received_at, 'cancelled', p.cancelled_at is not null,
             'receipt_id', p.receipt_id, 'receipt_no', r.receipt_no, 'emi_part', p.emi_part,
             'bills', coalesce((select jsonb_agg(jsonb_build_object('bill_id', b.id, 'bill_no', b.bill_no, 'amount_paise', al.amount_paise)
                                                 order by b.bill_at)
                                from public.payment_allocations al join public.bills b on b.id = al.bill_id
                                where al.payment_id = p.id), '[]'::jsonb))
           order by p.received_at desc, p.id desc)
    from public.payments p
    left join public.lookup_values mo on mo.id = p.mode_id
    left join public.payment_receipts r on r.id = p.receipt_id
    where p.treatment_id = p_treatment_id), '[]'::jsonb);
end;
$$;
