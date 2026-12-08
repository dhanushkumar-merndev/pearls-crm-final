-- Care: "Make bill" on a treatment (owner 05/12/2026: "from the treatment itself create the bill in one
-- click, it auto-selects all the treatment details"). One Surgery bill already filled with the treatment:
--   * package: one line, the agreed price (else the package price) less what finalized bills already
--     charged for it;
--   * per session: one line, the session price × done sessions not yet on a bill (sessions billed on
--     their own bill, or counted on earlier "Make bill" bills in bills.sessions_billed);
--   * category / SAC / GST from a Service with the same name, else category Procedure at GST 0;
--     doctor = the treatment's doctor; dated today.
-- A draft Surgery bill of the treatment already open is returned instead of making a second one.
-- treatment_money gains 'to_bill' so the card can say "Fully billed".

alter table public.bills add column sessions_billed integer check (sessions_billed > 0);

create function private.treatment_to_bill(t public.patient_treatments)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with svc as (
    select s.id, s.category_id, s.sac, s.gst_rate_bp from public.services s
    where s.active and s.merged_into_id is null and lower(btrim(s.name)) = lower(btrim(t.name))
    order by s.usage_count desc, s.created_at limit 1
  ), draft as (
    select b.id from public.bills b
    where b.treatment_id = t.id and b.bill_type = 'procedure_receipt' and b.status = 'draft'
    order by b.created_at desc limit 1
  ), billed as (
    select coalesce(sum(b.total_paise), 0) as paise from public.bills b
    where b.treatment_id = t.id and b.status = 'finalized'
  ), sess as (
    select count(*) filter (where s.status = 'done') as done,
           count(*) filter (where s.status = 'done' and exists (
             select 1 from public.bills b where b.session_id = s.id and b.status <> 'cancelled')) as on_own_bill
    from public.treatment_sessions s where s.treatment_id = t.id
  ), counted as (
    select coalesce(sum(b.sessions_billed), 0) as n from public.bills b
    where b.treatment_id = t.id and b.status <> 'cancelled'
  )
  select jsonb_build_object(
    'draft_bill_id', (select id from draft),
    'rate_paise', case when t.pricing = 'package'
                       then greatest(coalesce(t.agreed_price_paise, t.package_price_paise) - billed.paise, 0)
                       else t.package_price_paise end,
    'qty', case when t.pricing = 'package' then 1 else greatest(sess.done - sess.on_own_bill - counted.n, 0) end,
    'service_id', (select id from svc),
    'category_id', coalesce((select category_id from svc),
                            (select id from public.lookup_values where kind = 'bill_category' and code = 'procedure'
                                                                 and merged_into_id is null limit 1)),
    'sac', (select sac from svc),
    'gst_rate_bp', coalesce((select gst_rate_bp from svc), 0))
  from billed, sess, counted;
$$;
revoke all on function private.treatment_to_bill(public.patient_treatments) from public;

create function public.bill_treatment(p_treatment_id uuid, p_client_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_staff uuid := private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  v_t public.patient_treatments;
  v_plan jsonb;
  v_id uuid;
begin
  if p_client_id is null then
    perform private.fail('invalid_input', 'client id');
  end if;
  if exists (select 1 from public.bills where id = p_client_id) then
    return private.bill_card(p_client_id);
  end if;
  -- Two presses at the same moment make one bill: the second waits, then finds the draft.
  perform pg_advisory_xact_lock(hashtextextended('bill_treatment:' || p_treatment_id::text, 0));
  select * into v_t from public.patient_treatments where id = p_treatment_id;
  if not found then
    perform private.fail('not_found', 'treatment');
  end if;
  if v_t.status = 'cancelled' then
    perform private.fail('invalid_input', 'cancelled treatment');
  end if;
  v_plan := private.treatment_to_bill(v_t);
  if v_plan ->> 'draft_bill_id' is not null then
    return private.bill_card((v_plan ->> 'draft_bill_id')::uuid);
  end if;
  if (v_plan ->> 'rate_paise')::bigint <= 0 or (v_plan ->> 'qty')::numeric <= 0 then
    perform private.fail('treatment_fully_billed');
  end if;
  v_id := (public.create_bill('procedure_receipt', v_t.patient_id, jsonb_build_object('treatment_id', v_t.id), p_client_id) ->> 'id')::uuid;
  insert into public.bill_items (bill_id, line_no, category_id, kind, service_id, doctor_id, description, hsn_sac,
                                 service_date, rate_paise, qty, gst_rate_bp)
  values (v_id, 1, (v_plan ->> 'category_id')::uuid,
          case when v_plan ->> 'service_id' is not null then 'service' else 'custom' end,
          (v_plan ->> 'service_id')::uuid, v_t.doctor_id, left(btrim(v_t.name), 300), left(nullif(btrim(v_plan ->> 'sac'), ''), 8),
          (private.ist(now()))::date, (v_plan ->> 'rate_paise')::bigint, (v_plan ->> 'qty')::numeric,
          (v_plan ->> 'gst_rate_bp')::integer);
  if v_t.pricing <> 'package' then
    update public.bills set sessions_billed = (v_plan ->> 'qty')::integer where id = v_id;
  end if;
  if v_plan ->> 'service_id' is not null then
    perform private.library_used('services', (v_plan ->> 'service_id')::uuid);
  end if;
  perform private.recompute_bill(v_id);
  return private.bill_card(v_id);
end;
$$;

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
    -- What "Make bill" would put on a new Surgery bill (or the draft it would open).
    'to_bill', private.treatment_to_bill(t),
    'emi_pending_paise', case when plan.j is null then 0
                              else greatest((plan.j ->> 'finance_paise')::bigint - (plan.j ->> 'finance_received_paise')::bigint, 0) end)
  from billed, allocated, unused, plan;
$$;
