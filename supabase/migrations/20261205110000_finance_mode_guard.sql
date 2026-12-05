-- "EMI – finance company" is not a way the patient pays (owner 05/12/2026, Mrs Syeda Shaziya's receipt
-- RCPT/26-27/3 counted the finance money twice: once as a "Paid by" row in that mode, once by "the
-- finance company has already paid"). The finance company's money comes only through that tick or
-- "Finance received" (emi_finance_received). So:
--   * the payment-mode picker (library_search) no longer lists it;
--   * receive_payment, add_payment (advance / refund) and finalize payments refuse it: emi_finance_mode.

create function private.patient_paid_mode(p_mode uuid)
returns void
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.lookup_values where id = p_mode and kind = 'payment_mode' and code = 'emi_finance') then
    perform private.fail('emi_finance_mode');
  end if;
end;
$$;
revoke all on function private.patient_paid_mode(uuid) from public;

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

create or replace function public.add_payment(p_payment jsonb, p_client_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_kind public.payment_kind := coalesce((p_payment ->> 'kind')::public.payment_kind, 'payment');
  v_patient uuid := (p_payment ->> 'patient_id')::uuid;
  v_amount bigint := (p_payment ->> 'amount_paise')::bigint;
  v_alloc jsonb;
  v_row public.payments;
begin
  if p_client_id is null then
    perform private.fail('invalid_input', 'client id');
  end if;
  select * into v_row from public.payments where id = p_client_id;
  if found then
    return to_jsonb(v_row);
  end if;
  if v_amount is null or v_amount <= 0 then
    perform private.fail('invalid_input', 'amount');
  end if;
  if p_payment ->> 'treatment_id' is not null and not exists (
       select 1 from public.patient_treatments where id = (p_payment ->> 'treatment_id')::uuid and patient_id = v_patient) then
    perform private.fail('invalid_input', 'treatment_id');
  end if;
  if p_payment ->> 'admission_id' is not null and not exists (
       select 1 from public.admissions where id = (p_payment ->> 'admission_id')::uuid and patient_id = v_patient) then
    perform private.fail('invalid_input', 'admission_id');
  end if;
  perform private.patient_paid_mode((p_payment ->> 'mode_id')::uuid);
  if v_kind = 'refund' and v_amount > private.patient_credit(v_patient) then
    perform private.fail('over_allocated', 'a refund can''t be more than the patient''s advance');
  end if;
  insert into public.payments (id, patient_id, kind, mode_id, amount_paise, reference, received_by, treatment_id, admission_id, note)
  values (p_client_id, v_patient, v_kind, (p_payment ->> 'mode_id')::uuid, v_amount,
          nullif(btrim(p_payment ->> 'reference'), ''), v_staff, (p_payment ->> 'treatment_id')::uuid,
          (p_payment ->> 'admission_id')::uuid, nullif(btrim(p_payment ->> 'note'), ''))
  returning * into v_row;
  if v_kind <> 'refund' then
    for v_alloc in select value from jsonb_array_elements(coalesce(p_payment -> 'allocations', '[]'::jsonb)) loop
      if private.allocate_payment(v_row.id, (v_alloc ->> 'bill_id')::uuid, (v_alloc ->> 'amount_paise')::bigint)
         < (v_alloc ->> 'amount_paise')::bigint then
        perform private.fail('over_allocated', 'more than the bill');
      end if;
    end loop;
  end if;
  perform private.library_used('lookup_values', v_row.mode_id);
  return to_jsonb(v_row);
exception
  when foreign_key_violation or invalid_text_representation or not_null_violation then
    perform private.fail('invalid_input', sqlerrm);
end;
$$;

create or replace function private.record_payments(p_patient_id uuid, p_bill_id uuid, p_payments jsonb, p_staff uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_p jsonb;
  v_id uuid;
begin
  for v_p in select value from jsonb_array_elements(coalesce(p_payments, '[]'::jsonb)) loop
    v_id := coalesce((v_p ->> 'client_id')::uuid, gen_random_uuid());
    continue when exists (select 1 from public.payments where id = v_id);
    if not exists (select 1 from public.lookup_values where id = (v_p ->> 'mode_id')::uuid and kind = 'payment_mode') then
      perform private.fail('invalid_input', 'payment mode');
    end if;
    perform private.patient_paid_mode((v_p ->> 'mode_id')::uuid);
    insert into public.payments (id, patient_id, kind, mode_id, amount_paise, reference, received_by, note,
                                 treatment_id, admission_id)
    select v_id, p_patient_id, 'payment', (v_p ->> 'mode_id')::uuid, (v_p ->> 'amount_paise')::bigint,
           nullif(btrim(v_p ->> 'reference'), ''), p_staff, nullif(btrim(v_p ->> 'note'), ''), b.treatment_id, b.admission_id
    from public.bills b where b.id = p_bill_id;
    if private.allocate_payment(v_id, p_bill_id, (v_p ->> 'amount_paise')::bigint) < (v_p ->> 'amount_paise')::bigint then
      perform private.fail('over_allocated', 'more than the bill');
    end if;
    perform private.library_used('lookup_values', (v_p ->> 'mode_id')::uuid);
  end loop;
end;
$$;

create or replace function public.library_search(p_kind text, p_q text default '', p_cursor text default null, p_limit integer default 10)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_spec record;
  v_q text := lower(btrim(coalesce(p_q, '')));
  v_limit integer := least(greatest(coalesce(p_limit, 10), 1), 50);
  v_c jsonb := case when p_cursor is null or p_cursor = '' then null else p_cursor::jsonb end;
  v_rows jsonb;
  v_count integer;
  v_sql text;
  v_usage text;
begin
  select * into v_spec from private.library_spec(p_kind);
  if v_spec.tbl is null then
    perform private.fail('invalid_input', 'unknown library kind');
  end if;
  perform private.require_staff(v_spec.search_roles);

  -- Doctors have no usage counter: their admin-set sort order ranks them instead (lower first).
  v_usage := case when v_spec.tbl = 'doctors' then '-t.sort' else 't.usage_count' end;
  v_sql := format($q$
    with ranked as (
      select t.id,
             case when $1 <> '' and lower(t.%1$I) like private.like_escape($1) || '%%' then 0 else 1 end as k1,
             (%2$s)::bigint as k2,
             lower(t.%1$I) as k3
      from public.%3$I t
      where t.active
        and ($2::text is null or t.kind = $2)
        and ($2::text is distinct from 'payment_mode' or t.code is distinct from 'emi_finance')
        and ($1 = '' or t.%1$I ilike '%%' || private.like_escape($1) || '%%')
    ), page as (
      select * from ranked r
      where $3::jsonb is null
         or r.k1 > ($3 ->> 0)::int
         or (r.k1 = ($3 ->> 0)::int and (r.k2 < ($3 ->> 1)::bigint
             or (r.k2 = ($3 ->> 1)::bigint and (r.k3, r.id) > ($3 ->> 2, ($3 ->> 3)::uuid))))
      order by r.k1, r.k2 desc, r.k3, r.id
      limit $4 + 1
    )
    select coalesce(jsonb_agg(jsonb_build_array(p.id, p.k1, p.k2, p.k3) order by p.k1, p.k2 desc, p.k3, p.id), '[]'::jsonb)
    from page p
  $q$, v_spec.label_col, v_usage, v_spec.tbl);

  -- lookup_values has a kind column; other tables are filtered by the null kind.
  if v_spec.tbl <> 'lookup_values' then
    v_sql := replace(v_sql, 'and ($2::text is null or t.kind = $2)', 'and $2::text is null');
    v_sql := replace(v_sql, 'and ($2::text is distinct from ''payment_mode'' or t.code is distinct from ''emi_finance'')', '');
  end if;
  execute v_sql into v_rows using v_q, v_spec.lookup_kind, v_c, v_limit;

  v_count := jsonb_array_length(v_rows);
  return jsonb_build_object(
    'items', coalesce((
      select jsonb_agg(private.library_item(p_kind, (r.value ->> 0)::uuid) order by r.ordinality)
      from jsonb_array_elements(v_rows) with ordinality r
      where r.ordinality <= v_limit), '[]'::jsonb),
    'next_cursor', case when v_count > v_limit then
      (select jsonb_build_array((x -> 1)::int, (x -> 2)::bigint, x ->> 3, x ->> 0)::text
         from (select v_rows -> (v_limit - 1) as x) last)
      end
  );
end;
$$;
