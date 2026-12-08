-- The branch name (Admin → Clinic profile → Branch) also goes into the clinic header that bills,
-- receipts, quotations and discharge papers print (and that a bill keeps when it is finalized).
-- Before this, only the pages that read the clinic profile directly showed it.
create or replace function private.clinic_snapshot(p_bill_type public.bill_type)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'name', c.name, 'legal_name', c.legal_name, 'branch_name', c.branch_name, 'gstin', c.gstin, 'llpin', c.llpin,
    'address_lines', to_jsonb(c.address_lines),
    'city', c.city, 'state', c.state, 'state_code', c.state_code, 'pincode', c.pincode, 'phones', to_jsonb(c.phones),
    'email', c.email, 'website', c.website, 'logo_path', c.logo_path, 'letterhead_qr_url', c.letterhead_qr_url,
    'signatory_label', c.signatory_label, 'terms', coalesce(c.terms -> p_bill_type::text, '[]'::jsonb))
  from public.clinic_settings c where c.branch_code = 'main';
$$;
