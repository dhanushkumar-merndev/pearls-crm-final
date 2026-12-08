-- Reception review (owner 08/12/2026: "review all reception, find loopholes or bugs and fix"):
--   * amend_bill (Edit a finalized bill) now applies Finalize's rules: at least one line, and the
--     receptionist's discount limit — Edit could raise a discount past the limit, or empty the bill;
--   * receive_payment refuses a cancelled treatment (the screen hides it; the server didn't).

create or replace function public.amend_bill(p_bill_id uuid, p_items jsonb, p_reason text, p_header jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_bill public.bills;
  v_paid bigint;
  -- Only these header fields can change after Finalize (not tax-inclusive: the totals' basis).
  v_header jsonb := coalesce(p_header, '{}'::jsonb) - 'tax_inclusive';
begin
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform private.fail('reason_required');
  end if;
  if jsonb_typeof(v_header) <> 'object' then
    perform private.fail('invalid_input', 'header');
  end if;
  select * into v_bill from public.bills where id = p_bill_id for update;
  if not found or v_bill.status <> 'finalized' then
    perform private.fail('not_found', 'only finalized bills are amended');
  end if;
  if v_bill.consolidated_into_id is not null then
    perform private.fail('bill_locked', 'this bill is included in a final bill; amend the final bill');
  end if;
  insert into public.bill_versions (bill_id, version, snapshot, edited_by, reason)
  values (p_bill_id, v_bill.version, private.bill_card(p_bill_id), v_staff, btrim(p_reason));
  perform set_config('app.bill_amend', 'on', true);
  perform set_config('app.reason', btrim(p_reason), true);
  -- Re-use the draft path for the header and lines, then restore the finalized state.
  update public.bills set status = 'draft' where id = p_bill_id;
  perform public.save_bill(p_bill_id, v_header, p_items, v_bill.version);
  update public.bills set status = 'finalized', patient_snapshot = private.patient_snapshot(patient_id, doctor_id)
   where id = p_bill_id returning * into v_bill;
  if exists (select 1 from public.bill_items where bill_id = p_bill_id and kind = 'pharmacy' and batch_id is null) then
    perform private.fail('batch_required');
  end if;
  -- Same rules as Finalize: at least one line, and a receptionist's discount within the limit
  -- (review 05/12/2026: Edit could raise the discount past the limit, or empty the bill to ₹0).
  if not exists (select 1 from public.bill_items where bill_id = p_bill_id) then
    perform private.fail('invalid_input', 'a bill needs at least one line');
  end if;
  perform private.check_discount_limit(p_bill_id);
  perform private.sync_bill_stock(p_bill_id);
  select coalesce(sum(a.amount_paise), 0) into v_paid from public.payment_allocations a
    join public.payments p on p.id = a.payment_id and p.cancelled_at is null where a.bill_id = p_bill_id;
  if v_paid > v_bill.total_paise + v_bill.carried_in_paise then
    perform private.fail('over_allocated', 'the new total is less than what was paid; cancel or move a payment first');
  end if;
  perform set_config('app.bill_amend', '', true);
  return private.bill_card(p_bill_id);
end;
$$;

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
    if not found or v_treatment.status = 'cancelled' then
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
    perform private.patient_paid_mode((v_split ->> 'mode_id')::uuid);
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
