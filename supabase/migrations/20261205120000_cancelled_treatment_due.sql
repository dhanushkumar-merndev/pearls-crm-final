-- A cancelled treatment no longer shows its agreed price as "due" (owner 05/12/2026: duplicate
-- treatments cancelled on Mrs Syeda Shaziya's file still said ₹2,70,000 due). It owes only what its
-- finalized bills still owe.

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
    -- A cancelled treatment owes only what its finalized bills still owe, not its agreed price.
    'due_paise', greatest(case when t.status = 'cancelled' then billed.paise
                               else greatest(coalesce(t.agreed_price_paise,
                                                      case when t.pricing = 'package' then t.package_price_paise else 0 end),
                                             billed.paise) end
                          - allocated.paise - unused.paise, 0),
    'emi', plan.j,
    'emi_pending_paise', case when plan.j is null then 0
                              else greatest((plan.j ->> 'finance_paise')::bigint - (plan.j ->> 'finance_received_paise')::bigint, 0) end)
  from billed, allocated, unused, plan;
$$;
