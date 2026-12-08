-- Owner 08/12/2026: the clinic's branch on every paper ("current one is PK – Pearl Koramangala").
-- One branch for now (branch_code 'main'); its name prints under the clinic name. A second branch
-- later gets its own row, number prefixes and name.
alter table public.clinic_settings
  add column branch_name text check (branch_name is null or length(btrim(branch_name)) between 1 and 120);

create or replace function public.save_clinic_profile(p_profile jsonb)
returns public.clinic_settings
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_row public.clinic_settings;
begin
  perform private.require_staff(array['admin']::public.staff_role[]);
  insert into public.clinic_settings (
    branch_code, name, legal_name, gstin, llpin, address_lines, city, state, state_code, pincode,
    phones, email, website, logo_path, letterhead_qr_url, signatory_label, terms, branch_name)
  values (
    'main', btrim(p_profile ->> 'name'), nullif(btrim(p_profile ->> 'legal_name'), ''),
    nullif(upper(btrim(p_profile ->> 'gstin')), ''), nullif(btrim(p_profile ->> 'llpin'), ''),
    coalesce(array(select btrim(x) from jsonb_array_elements_text(p_profile -> 'address_lines') x where btrim(x) <> ''), '{}'),
    nullif(btrim(p_profile ->> 'city'), ''), nullif(btrim(p_profile ->> 'state'), ''),
    nullif(btrim(p_profile ->> 'state_code'), ''), nullif(btrim(p_profile ->> 'pincode'), ''),
    coalesce(array(select btrim(x) from jsonb_array_elements_text(p_profile -> 'phones') x where btrim(x) <> ''), '{}'),
    nullif(btrim(p_profile ->> 'email'), ''), nullif(btrim(p_profile ->> 'website'), ''),
    nullif(p_profile ->> 'logo_path', ''), nullif(btrim(p_profile ->> 'letterhead_qr_url'), ''),
    coalesce(nullif(btrim(p_profile ->> 'signatory_label'), ''), 'Authorized Signatory'),
    coalesce(p_profile -> 'terms', '{}'::jsonb),
    nullif(btrim(p_profile ->> 'branch_name'), ''))
  on conflict (branch_code) do update set
    name = excluded.name, legal_name = excluded.legal_name, gstin = excluded.gstin, llpin = excluded.llpin,
    address_lines = excluded.address_lines, city = excluded.city, state = excluded.state,
    state_code = excluded.state_code, pincode = excluded.pincode, phones = excluded.phones,
    email = excluded.email, website = excluded.website, logo_path = excluded.logo_path,
    letterhead_qr_url = excluded.letterhead_qr_url, signatory_label = excluded.signatory_label,
    terms = excluded.terms, branch_name = excluded.branch_name
  returning * into v_row;
  return v_row;
exception
  when check_violation or not_null_violation then
    perform private.fail('invalid_input', sqlerrm);
end;
$$;
