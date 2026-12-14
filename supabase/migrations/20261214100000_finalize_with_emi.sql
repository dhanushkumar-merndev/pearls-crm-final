-- Finalize with EMI (owner 14/12/2026: "finalise bill no emi why … make it, they can add but show a
-- warning"). The Finalize window can now start the treatment's EMI plan. One transaction:
--   1. receive_payment for the bill's treatment with the EMI plan (finance company, approved, down payment
--      in one or more modes tagged 'down', finance paid now or later). Its money is an advance on the
--      treatment, exactly as from Receive payment, with the same rules (one plan per treatment, approved
--      ≤ agreed, down ≤ approved, down paid in full, the finance-company mode never typed by hand).
--   2. finalize_bill, which may use that advance ("Use advance") and take counter payments as before.
-- If either refuses, nothing is saved: no plan without its bill, no bill half-paid by a plan that failed.
-- The finance company's money is never a bill payment mode (05/12 guard stays), so it can't be counted twice.
create function public.finalize_bill_emi(p_bill_id uuid, p_version integer, p_emi jsonb, p_emi_client_id uuid,
                                         p_payments jsonb default '[]', p_use_advance_paise bigint default 0,
                                         p_below_agreed_reason text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_bill public.bills;
begin
  select * into v_bill from public.bills where id = p_bill_id for update;
  if not found then
    perform private.fail('not_found');
  end if;
  if v_bill.status <> 'draft' then
    perform private.fail('bill_locked');
  end if;
  if v_bill.version <> p_version then
    perform private.fail('stale_version');
  end if;
  if v_bill.treatment_id is null then
    perform private.fail('invalid_input', 'emi needs a treatment');
  end if;
  if jsonb_typeof(p_emi) is distinct from 'object' or jsonb_typeof(p_emi -> 'emi') is distinct from 'object' then
    perform private.fail('invalid_input', 'emi');
  end if;

  perform public.receive_payment(
    jsonb_build_object(
      'patient_id', v_bill.patient_id,
      'treatment_id', v_bill.treatment_id,
      'admission_id', v_bill.admission_id,
      'note', p_emi -> 'note',
      'splits', coalesce(p_emi -> 'splits', '[]'::jsonb),
      'emi', p_emi -> 'emi'),
    p_emi_client_id);

  return public.finalize_bill(p_bill_id, p_version, p_payments, p_use_advance_paise, p_below_agreed_reason);
end;
$$;

select private.lock_down_public_functions();
