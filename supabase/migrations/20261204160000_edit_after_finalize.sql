-- Phase 21e (owner 04/12/2026): "editable bill — all 4 — even after finalized".
--   * Surgery / pharmacy / final bills, breakdown bills and discharge summaries: reception and admin
--     can change a finalized one, with a reason. The number stays; the old copy is kept
--     (bill_versions / breakdown_bill_versions / discharge_summary_versions). Cancelling stays admin.
--   * amend_bill also changes the header: the bill's date (within a year either way), doctor,
--     referred by, notes.
--   * Breakdown bills: the date is checked like a bill's (within a year), and Finalize numbers it in
--     the financial year of its date (was: of the day it was finalized).

drop function public.amend_bill(uuid, jsonb, text);
create function public.amend_bill(p_bill_id uuid, p_items jsonb, p_reason text, p_header jsonb default '{}'::jsonb)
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

------------------------------------------------------------------------------
-- Breakdown bills
------------------------------------------------------------------------------
create or replace function private.bb_write_header(p_id uuid, p jsonb)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_h jsonb := coalesce(p, '{}'::jsonb);
  v_doctor uuid := (v_h ->> 'doctor_id')::uuid;
  v_today date := (private.ist(now()))::date;
begin
  if jsonb_typeof(v_h) <> 'object' then
    perform private.fail('invalid_input', 'header');
  end if;
  if v_doctor is not null and not exists (select 1 from public.doctors where id = v_doctor) then
    perform private.fail('invalid_input', 'doctor');
  end if;
  if length(v_h ->> 'insurer') > 120 or length(v_h ->> 'tpa') > 120 or length(v_h ->> 'policy_no') > 60
     or length(v_h ->> 'claim_no') > 60 or length(v_h ->> 'notes') > 1000 then
    perform private.fail('invalid_input', 'a header field is too long');
  end if;
  if v_h ->> 'bill_date' is not null and ((v_h ->> 'bill_date')::date < v_today - 366 or (v_h ->> 'bill_date')::date > v_today + 366) then
    perform private.fail('invalid_input', 'bill_date');
  end if;
  update public.breakdown_bills set
    bill_date = case when v_h ? 'bill_date' and v_h ->> 'bill_date' is not null then (v_h ->> 'bill_date')::date else bill_date end,
    doctor_id = case when v_h ? 'doctor_id' then v_doctor else doctor_id end,
    insurer = case when v_h ? 'insurer' then nullif(btrim(v_h ->> 'insurer'), '') else insurer end,
    tpa = case when v_h ? 'tpa' then nullif(btrim(v_h ->> 'tpa'), '') else tpa end,
    policy_no = case when v_h ? 'policy_no' then nullif(btrim(v_h ->> 'policy_no'), '') else policy_no end,
    claim_no = case when v_h ? 'claim_no' then nullif(btrim(v_h ->> 'claim_no'), '') else claim_no end,
    notes = case when v_h ? 'notes' then nullif(btrim(v_h ->> 'notes'), '') else notes end
  where id = p_id;
end;
$$;

create or replace function public.finalize_breakdown_bill(p_id uuid, p_version integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_b public.breakdown_bills;
  v_at timestamptz;
begin
  select * into v_b from public.breakdown_bills where id = p_id for update;
  if not found then
    perform private.fail('not_found');
  end if;
  if v_b.status <> 'draft' then
    perform private.fail('bill_locked');
  end if;
  if v_b.version is distinct from p_version then
    perform private.fail('stale_version');
  end if;
  if not exists (select 1 from public.breakdown_bill_lines where breakdown_id = p_id) then
    perform private.fail('invalid_input', 'add at least one line');
  end if;
  -- Numbered in the financial year of its date, like a bill.
  v_at := case when v_b.bill_date is null or v_b.bill_date = (private.ist(now()))::date then now()
               else private.ist_at(v_b.bill_date, '12:00') end;
  update public.breakdown_bills set
    status = 'finalized',
    bb_no = private.take_number('breakdown_bill', v_at),
    fy = private.fy_label(v_at),
    finalized_at = now(), finalized_by = v_staff,
    header_snapshot = private.clinic_snapshot('final_bill') - 'terms',
    patient_snapshot = private.bb_facts(v_b),
    version = version + 1
  where id = p_id;
  return private.breakdown_card(p_id);
end;
$$;

create or replace function public.amend_breakdown_bill(p_id uuid, p_header jsonb, p_lines jsonb, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_b public.breakdown_bills;
begin
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform private.fail('reason_required');
  end if;
  select * into v_b from public.breakdown_bills where id = p_id for update;
  if not found or v_b.status <> 'finalized' then
    perform private.fail('not_found', 'only finalized breakdown bills are amended');
  end if;
  insert into public.breakdown_bill_versions (breakdown_id, version, snapshot, edited_by, reason)
  values (p_id, v_b.version, private.breakdown_card(p_id) || jsonb_build_object('patient_snapshot', v_b.patient_snapshot),
          v_staff, btrim(p_reason));
  perform set_config('app.reason', btrim(p_reason), true);
  perform private.bb_write_header(p_id, p_header);
  perform private.bb_write_lines(p_id, p_lines);
  select * into v_b from public.breakdown_bills where id = p_id;
  update public.breakdown_bills set patient_snapshot = private.bb_facts(v_b), version = version + 1 where id = p_id;
  return private.breakdown_card(p_id);
exception
  when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
    perform private.fail('invalid_input', 'a value is not valid');
end;
$$;

------------------------------------------------------------------------------
-- Discharge summaries: reception too. The frozen patient / stay facts are taken again, so a
-- corrected admission or discharge time shows.
------------------------------------------------------------------------------
create or replace function public.amend_discharge_summary(p_id uuid, p_content jsonb, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_s public.discharge_summaries;
begin
  if length(btrim(coalesce(p_reason, ''))) < 3 then
    perform private.fail('reason_required');
  end if;
  if jsonb_typeof(p_content) <> 'object' or length(p_content::text) > 100000 then
    perform private.fail('invalid_input');
  end if;
  select * into v_s from public.discharge_summaries where id = p_id for update;
  if not found or v_s.status <> 'finalized' then
    perform private.fail('not_found', 'only finalized summaries are amended');
  end if;
  insert into public.discharge_summary_versions (summary_id, version, content, rendered, edited_by, reason)
  values (p_id, v_s.version, v_s.content, v_s.rendered, v_staff, btrim(p_reason));
  perform set_config('app.reason', btrim(p_reason), true);
  update public.discharge_summaries set content = p_content, status = 'draft' where id = p_id;
  perform private.freeze_summary(p_id, v_staff);
  return private.summary_card(p_id);
end;
$$;

select private.lock_down_public_functions();
