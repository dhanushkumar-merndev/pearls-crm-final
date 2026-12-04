-- Phase 21a (owner 04/12/2026): "services are dynamic, take them from the Treatments page; when the
-- WhatsApp bot chat is completed that info is not showing in the CRM".
--   * The bot's treatment tick boxes come from the Treatments page: active treatments with
--     "Show in WhatsApp chat" ticked (new column, on by default), name order, max 20, each shown
--     with its short WhatsApp name (or the name cut to 30 letters, Meta's limit). The old list in
--     Admin → WhatsApp → Chat bot is used only when no treatment is ticked.
--   * A finished chat leaves a "WhatsApp chat" activity on the lead (name, treatments, area). A
--     lead made from one chosen treatment is linked to that treatment. A chat that ends on an open
--     lead fills its empty treatment / remarks.
--   * A conversation shows every message to the person's numbers, also the ones stamped with
--     another record of the same person (the bot chat stamped with the lead, after the lead
--     became a patient). A deleted lead no longer holds its number's thread.

alter table public.treatment_templates
  add column show_in_whatsapp boolean not null default true,
  add column whatsapp_label text check (whatsapp_label is null or length(btrim(whatsapp_label)) between 1 and 30);

comment on column public.treatment_templates.show_in_whatsapp is 'Offered as a tick box by the WhatsApp chat bot.';
comment on column public.treatment_templates.whatsapp_label is 'Short name for the WhatsApp tick box (max 30 letters); empty = the name.';

-- What the bot shows for a treatment.
create function private.wa_bot_label(p_name text, p_label text)
returns text
language sql
immutable
set search_path = ''
as $$
  select btrim(left(btrim(coalesce(nullif(btrim(p_label), ''), p_name)), 30));
$$;

create or replace function private.wa_bot_products()
returns text[]
language sql
stable
security definer
set search_path = ''
as $$
  with t as (
    select distinct on (lower(private.wa_bot_label(tt.name, tt.whatsapp_label)))
           private.wa_bot_label(tt.name, tt.whatsapp_label) as x, lower(tt.name) as o
    from public.treatment_templates tt
    where tt.active and tt.merged_into_id is null and tt.show_in_whatsapp
    order by lower(private.wa_bot_label(tt.name, tt.whatsapp_label)), lower(tt.name)
  )
  select case
    when exists (select 1 from t) then array(select x from t order by o, x limit 20)
    else coalesce(array(
      select left(btrim(e.x), 30)
      from jsonb_array_elements_text(case when jsonb_typeof(private.setting('wa_bot', 'products', '[]')) = 'array'
                                          then private.setting('wa_bot', 'products', '[]') else '[]'::jsonb end)
           with ordinality as e (x, n)
      where btrim(e.x) <> ''
      order by e.n
      limit 20), '{}')
  end;
$$;

-- Where the bot's list comes from (Admin → WhatsApp → Chat bot shows it).
create function public.wa_bot_product_source()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  perform private.require_staff(array['admin']::public.staff_role[]);
  return jsonb_build_object(
    'from_treatments', exists (select 1 from public.treatment_templates tt
                               where tt.active and tt.merged_into_id is null and tt.show_in_whatsapp),
    'products', to_jsonb(private.wa_bot_products()));
end;
$$;

alter table public.lead_activities drop constraint lead_activities_kind_check;
alter table public.lead_activities add constraint lead_activities_kind_check check (kind in (
  'created', 'note', 'stage', 'call', 'assigned', 'amount', 'edit', 'linked', 'duplicate', 'appointment', 'enquired_again',
  'deleted', 'whatsapp', 'whatsapp_in', 'quotation', 'whatsapp_bot'));

-- Confirmed: a lead (round-robin, source WhatsApp), or "enquired again" on an open one with
-- this number. The chat so far is linked to the lead so sales see it.
create or replace function private.wa_bot_make_lead(p_s public.wa_bot_sessions)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_open public.leads;
  v_dup uuid;
  v_row public.leads;
  v_detail jsonb := jsonb_build_object('via', 'whatsapp_bot', 'name', p_s.name, 'products', to_jsonb(p_s.products),
                                       'location', p_s.location);
  v_products text := nullif(left(array_to_string(p_s.products, ', '), 200), '');
  v_area text := case when p_s.location is not null then 'WhatsApp chat — area / city: ' || p_s.location end;
  v_template uuid;
begin
  -- One treatment chosen: link the lead to it (reports by treatment, the Start treatment form).
  if cardinality(p_s.products) = 1 then
    select tt.id into v_template from public.treatment_templates tt
    where tt.active and tt.merged_into_id is null
      and lower(private.wa_bot_label(tt.name, tt.whatsapp_label)) = lower(p_s.products[1])
    order by tt.show_in_whatsapp desc, lower(tt.name) limit 1;
  end if;

  select l.* into v_open from public.leads l
  where l.deleted_at is null and l.stage not in ('converted', 'lost', 'junk')
    and right(p_s.phone_e164, 10) in (l.phone_last10, l.alt_phone_last10)
  order by l.created_at desc limit 1;
  if v_open.id is not null then
    insert into public.lead_activities (lead_id, kind, data) values (v_open.id, 'enquired_again', v_detail);
    update public.leads
    set last_activity_at = now(),
        treatment_text = case when treatment_text is null then v_products else treatment_text end,
        treatment_template_id = case when treatment_template_id is null and treatment_text is null then v_template
                                     else treatment_template_id end,
        comments1 = case when comments1 is null then v_area else comments1 end,
        version = version + 1
    where id = v_open.id
    returning * into v_row;
    perform private.notify_staff(v_open.assigned_to, 'lead_enquired_again', 'Enquired again: ' || v_open.name,
                                 v_open.phone_e164, '/leads/' || v_open.id, 'lead_again:bot:' || p_s.id);
  else
    select l.id into v_dup from public.leads l
    where l.deleted_at is null and right(p_s.phone_e164, 10) in (l.phone_last10, l.alt_phone_last10)
    order by l.created_at desc limit 1;
    v_row := private.lead_insert(jsonb_strip_nulls(jsonb_build_object(
      'name', p_s.name, 'phone', p_s.phone_e164,
      'treatment_template_id', v_template,
      'treatment_text', v_products,
      'comments1', v_area,
      'source_code', 'whatsapp', 'source_detail', v_detail, 'duplicate_of_id', v_dup)),
      gen_random_uuid(), 'whatsapp');
    insert into public.lead_activities (lead_id, kind, data) values (v_row.id, 'whatsapp_bot', v_detail);
  end if;
  update public.wa_messages set lead_id = v_row.id
  where phone_last10 = right(p_s.phone_e164, 10) and phone_e164 = p_s.phone_e164 and patient_id is null
    and lead_id is distinct from v_row.id and created_at >= p_s.started_at;
  update public.wa_threads set lead_id = v_row.id where phone_e164 = p_s.phone_e164 and patient_id is null;
  return v_row.id;
end;
$$;

------------------------------------------------------------------------------
-- Conversations: every message to the person's numbers.
------------------------------------------------------------------------------
create or replace function public.wa_thread(p_patient_id uuid default null, p_lead_id uuid default null,
                                            p_cursor text default null, p_limit integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 30), 1), 100);
  v_c jsonb := case when p_cursor is null or p_cursor = '' then null else p_cursor::jsonb end;
  v_t record;
  v_contact public.wa_contacts;
  v_rows jsonb;
  v_nums text[] := '{}';
  v_lead_patient uuid;
begin
  perform private.require_staff(array['receptionist', 'sales_executive', 'sales_manager', 'admin']::public.staff_role[]);
  perform private.wa_can_message(p_patient_id, p_lead_id);
  select * into v_t from private.wa_target(p_patient_id, p_lead_id);
  select * into v_contact from public.wa_contacts where phone_e164 = v_t.phone_e164;
  -- The person's numbers: messages to them stamped with another record of the same person (the
  -- bot chat stamped with the lead, after the lead became a patient) belong here too.
  if p_patient_id is not null then
    select array_remove(array[p.phone_last10, p.whatsapp_last10, p.alt_phone_last10], null) into v_nums
    from public.patients p where p.id = p_patient_id;
  elsif p_lead_id is not null then
    select array_remove(array[l.phone_last10, l.alt_phone_last10], null), l.patient_id into v_nums, v_lead_patient
    from public.leads l where l.id = p_lead_id;
  end if;
  v_nums := coalesce(v_nums, '{}');
  if v_t.phone_e164 is not null then
    v_nums := array_append(v_nums, right(v_t.phone_e164, 10));
  end if;
  select coalesce(jsonb_agg(x.card order by x.created_at desc, x.id desc), '[]'::jsonb) into v_rows
  from (
    select jsonb_build_object('id', m.id, 'direction', m.direction, 'kind', m.kind, 'body', m.body, 'vars', m.vars,
             'status', m.status, 'status_at', m.status_at, 'error_text', m.error_text, 'created_at', m.created_at,
             'template', tp.name, 'sent_by_name', s.full_name, 'action', m.action) as card, m.created_at, m.id
    from public.wa_messages m
    left join public.wa_templates tp on tp.id = m.template_id
    left join public.staff s on s.id = m.sent_by
    where ((p_patient_id is not null and m.patient_id = p_patient_id)
           or (p_lead_id is not null and m.lead_id = p_lead_id)
           or (v_lead_patient is not null and m.patient_id = v_lead_patient)
           -- Another patient on a shared (family) number stays out.
           or (m.phone_last10 = any (v_nums) and m.patient_id is null))
      and (v_c is null or (m.created_at, m.id) < ((v_c ->> 0)::timestamptz, (v_c ->> 1)::uuid))
    order by m.created_at desc, m.id desc
    limit v_limit + 1) x;
  return jsonb_build_object(
    'phone_e164', v_t.phone_e164,
    'wa_mode', v_t.wa_mode,
    'enabled', coalesce((private.wa_setting('enabled', 'false'))::boolean, false),
    'opted_out', v_contact.opted_out_at is not null,
    'window_open_until', case when v_contact.last_inbound_at > now() - interval '24 hours'
                              then v_contact.last_inbound_at + interval '24 hours' end,
    'items', (select coalesce(jsonb_agg(e.value order by e.ordinality), '[]'::jsonb)
                from jsonb_array_elements(v_rows) with ordinality e where e.ordinality <= v_limit),
    'next_cursor', case when jsonb_array_length(v_rows) > v_limit then
      jsonb_build_array(v_rows -> (v_limit - 1) ->> 'created_at', v_rows -> (v_limit - 1) ->> 'id')::text end);
end;
$$;

-- A number that is neither a patient nor a live lead: also the messages of a deleted lead.
create or replace function public.wa_number_thread(p_phone text, p_cursor text default null, p_limit integer default 30)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 30), 1), 100);
  v_c jsonb := case when p_cursor is null or p_cursor = '' then null else p_cursor::jsonb end;
  v_rows jsonb;
  v_contact public.wa_contacts;
begin
  perform private.require_staff(array['receptionist', 'admin']::public.staff_role[]);
  if p_phone is null or p_phone !~ '^\+[1-9][0-9]{7,14}$' then
    perform private.fail('invalid_input');
  end if;
  select * into v_contact from public.wa_contacts where phone_e164 = p_phone;
  select coalesce(jsonb_agg(x.card order by x.created_at desc, x.id desc), '[]'::jsonb) into v_rows
  from (
    select jsonb_build_object('id', m.id, 'direction', m.direction, 'kind', m.kind, 'body', m.body, 'vars', m.vars,
             'status', m.status, 'status_at', m.status_at, 'error_text', m.error_text, 'created_at', m.created_at,
             'template', tp.name, 'sent_by_name', s.full_name, 'action', m.action) as card, m.created_at, m.id
    from public.wa_messages m
    left join public.wa_templates tp on tp.id = m.template_id
    left join public.staff s on s.id = m.sent_by
    where m.phone_last10 = right(p_phone, 10) and m.patient_id is null
      and (m.lead_id is null or exists (select 1 from public.leads l where l.id = m.lead_id and l.deleted_at is not null))
      and (v_c is null or (m.created_at, m.id) < ((v_c ->> 0)::timestamptz, (v_c ->> 1)::uuid))
    order by m.created_at desc, m.id desc
    limit v_limit + 1) x;
  return jsonb_build_object(
    'phone_e164', p_phone,
    'enabled', coalesce((private.wa_setting('enabled', 'false'))::boolean, false),
    'opted_out', v_contact.opted_out_at is not null,
    'window_open_until', case when v_contact.last_inbound_at > now() - interval '24 hours'
                              then v_contact.last_inbound_at + interval '24 hours' end,
    'items', (select coalesce(jsonb_agg(e.value order by e.ordinality), '[]'::jsonb)
                from jsonb_array_elements(v_rows) with ordinality e where e.ordinality <= v_limit),
    'next_cursor', case when jsonb_array_length(v_rows) > v_limit then
      jsonb_build_array(v_rows -> (v_limit - 1) ->> 'created_at', v_rows -> (v_limit - 1) ->> 'id')::text end);
end;
$$;

-- A deleted lead lets go of its number's thread (another live lead with the number takes it).
create function private.wa_threads_unlink_lead()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.deleted_at is not null and old.deleted_at is null then
    update public.wa_threads t
    set lead_id = (select l2.id from public.leads l2
                   where l2.deleted_at is null and l2.id <> new.id
                     and right(t.phone_e164, 10) in (l2.phone_last10, l2.alt_phone_last10)
                   order by l2.created_at desc limit 1),
        updated_at = now()
    where t.lead_id = new.id;
  end if;
  return null;
end;
$$;

create trigger leads_wa_threads_unlink after update of deleted_at on public.leads
  for each row execute function private.wa_threads_unlink_lead();

update public.wa_threads t
set lead_id = (select l2.id from public.leads l2
               where l2.deleted_at is null and right(t.phone_e164, 10) in (l2.phone_last10, l2.alt_phone_last10)
               order by l2.created_at desc limit 1),
    updated_at = now()
where t.lead_id in (select l.id from public.leads l where l.deleted_at is not null);

------------------------------------------------------------------------------
-- The sales sheet row (the phone's lead page) also carries the treatment.
------------------------------------------------------------------------------
create or replace function public.lead_sheet_row(p_lead_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_me uuid := private.require_staff(array['sales_executive', 'sales_manager', 'admin']::public.staff_role[]);
  v_l public.leads;
begin
  select * into v_l from public.leads where id = p_lead_id and deleted_at is null;
  if not found or (private.has_role('sales_executive') and v_l.assigned_to is distinct from v_me) then
    perform private.fail('not_found');
  end if;
  return jsonb_build_object(
    'id', v_l.id, 'sl_no', v_l.sl_no, 'name', v_l.name, 'phone_e164', v_l.phone_e164, 'version', v_l.version,
    'source_label', (select label from public.lookup_values where id = v_l.source_id),
    'assigned_name', (select full_name from public.staff where id = v_l.assigned_to),
    'doctor_name', (select coalesce(display_name, full_name) from public.doctors where id = v_l.doctor_id),
    'treatment', coalesce((select name from public.treatment_templates where id = v_l.treatment_template_id), v_l.treatment_text),
    'amount_quoted_paise', v_l.amount_quoted_paise, 'amount_finalised_paise', v_l.amount_finalised_paise,
    'amount_locked', exists (select 1 from public.patient_treatments t where t.lead_id = v_l.id and t.status <> 'cancelled'),
    'surgery_date', v_l.surgery_date, 'comments1', v_l.comments1, 'next_followup_at', v_l.next_followup_at,
    'stage', v_l.stage) || private.lead_sheet_extra(v_l.id);
end;
$$;

select private.lock_down_public_functions();
