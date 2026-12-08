-- Owner 08/12/2026: the branch name (e.g. "Pearl Koramangala (PK)") is saved with the clinic profile.
begin;
create extension if not exists pgtap with schema extensions;
set search_path = public, extensions;

select plan(7);

create function pg_temp.login(p_id uuid)
returns void
language plpgsql
as $$
begin
  reset role;
  if p_id is not null then
    perform set_config('request.jwt.claims', json_build_object('sub', p_id, 'role', 'authenticated')::text, true);
    set local role authenticated;
  end if;
end;
$$;
grant execute on function pg_temp.login(uuid) to authenticated;

insert into auth.users (id, email) values ('54545454-0000-4000-a000-0000000000a1', 'b54-admin@staff.invalid');
insert into public.staff (id, role, full_name, username) values
  ('54545454-0000-4000-a000-0000000000a1', 'admin', 'B54 Admin', 'b54admin');

select has_column('public', 'clinic_settings', 'branch_name', 'clinic_settings has a branch name');

select pg_temp.login('54545454-0000-4000-a000-0000000000a1');
select is((public.save_clinic_profile('{"name":"B54 Clinic","branch_name":"  B54 Branch (BB) "}')).branch_name,
  'B54 Branch (BB)', 'the admin saves the branch name (trimmed)');
select is((public.save_clinic_profile('{"name":"B54 Clinic","branch_name":"B54 Branch (BB)"}')).name,
  'B54 Clinic', 'saving again keeps one row');
reset role;
select is(private.clinic_snapshot('procedure_receipt') ->> 'branch_name', 'B54 Branch (BB)',
  'the printed bill header carries the branch');
select is(private.clinic_snapshot('final_bill') ->> 'name', 'B54 Clinic', 'and the rest of the header as before');
select pg_temp.login('54545454-0000-4000-a000-0000000000a1');
select is((public.save_clinic_profile('{"name":"B54 Clinic","branch_name":"  "}')).branch_name,
  null, 'blank clears it');
select throws_ok($$ select public.save_clinic_profile(jsonb_build_object('name', 'B54', 'branch_name', repeat('x', 121))) $$,
  'P0001', 'invalid_input', 'too long is refused');

select * from finish();
rollback;
