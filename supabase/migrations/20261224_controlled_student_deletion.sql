-- Mayhem Robotics: controlled permanent student deletion (2027 MVP cleanup).
-- Deliberately does not delete guardian or household identities.
-- Apply only AFTER confirming a recent encrypted backup exists in Google Drive.
begin;

create table if not exists public.student_deletion_audit (
 id uuid primary key default gen_random_uuid(),
 organization_id uuid not null references public.organizations(id),
 student_id uuid not null,
 performed_by uuid not null,
 deleted_at timestamptz not null default now(),
 removed_enrollments integer not null default 0,
 removed_import_records integer not null default 0
);
alter table public.student_deletion_audit enable row level security;
revoke all on public.student_deletion_audit from public,anon;
grant select,insert on public.student_deletion_audit to authenticated;
drop policy if exists "Admins view deletion audit" on public.student_deletion_audit;
create policy "Admins view deletion audit" on public.student_deletion_audit
 for select to authenticated using (public.is_org_admin(organization_id));
drop policy if exists "Admins create deletion audit" on public.student_deletion_audit;
create policy "Admins create deletion audit" on public.student_deletion_audit
 for insert to authenticated with check (
   public.is_org_admin(organization_id) and performed_by=(select auth.uid())
 );

create or replace function public.preview_student_deletion(
 p_organization_id uuid,
 p_student_id uuid
) returns jsonb
language plpgsql
security invoker
set search_path=''
as $$
declare
 v_st public.students%rowtype;
 v_result jsonb;
begin
 if not public.is_org_admin(p_organization_id) then
  raise exception 'Administrator access required';
 end if;
 select * into v_st from public.students
 where id=p_student_id and organization_id=p_organization_id;
 if not found then raise exception 'Student not found in this organization'; end if;
 select pg_catalog.jsonb_build_object(
  'student_id',v_st.id,
  'canonical_name',pg_catalog.btrim(v_st.first_name||' '||v_st.last_name),
  'enrollments',(select count(*) from public.team_enrollments where organization_id=p_organization_id and student_id=p_student_id),
  'registrations',(select count(*) from public.first_registrations f join public.team_enrollments e on e.id=f.enrollment_id
    where e.organization_id=p_organization_id and e.student_id=p_student_id),
  'dues',(select count(*) from public.student_dues d join public.team_enrollments e on e.id=d.enrollment_id
    where e.organization_id=p_organization_id and e.student_id=p_student_id),
  'form_records',(select count(*) from public.student_requirements r join public.team_enrollments e on e.id=r.enrollment_id
    where e.organization_id=p_organization_id and e.student_id=p_student_id),
  'import_records',(select count(*) from public.roster_import_records where organization_id=p_organization_id and student_id=p_student_id),
  'guardian_links',(select count(*) from public.student_guardian_links where organization_id=p_organization_id and student_id=p_student_id),
  'household_links',(select count(*) from public.student_household_links where organization_id=p_organization_id and student_id=p_student_id)
 ) into v_result;
 return v_result;
end;
$$;

create or replace function public.delete_student_record(
 p_organization_id uuid,
 p_student_id uuid,
 p_confirm_name text,
 p_expected_enrollments integer
) returns jsonb
language plpgsql
security invoker
set search_path=''
as $$
declare
 v_st public.students%rowtype;
 v_count integer;
 v_removed_enrollments integer;
 v_removed_imports integer;
 v_name text;
begin
 if not public.is_org_admin(p_organization_id) then
  raise exception 'Administrator access required';
 end if;
 if p_expected_enrollments is null or p_expected_enrollments<0 then
  raise exception 'A valid preview enrollment count is required';
 end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_organization_id::text,0));
 select * into v_st from public.students
 where id=p_student_id and organization_id=p_organization_id for update;
 if not found then raise exception 'Student not found in this organization'; end if;
 v_name=pg_catalog.btrim(v_st.first_name||' '||v_st.last_name);
 if pg_catalog.btrim(coalesce(p_confirm_name,''))<>v_name then
  raise exception 'Confirmation name does not match the selected student';
 end if;
 select count(*) into v_count from public.team_enrollments
 where organization_id=p_organization_id and student_id=p_student_id;
 if v_count<>p_expected_enrollments then
  raise exception 'Enrollment count changed since preview; refresh and review again';
 end if;

 -- Delete only this student's enrollment-dependent records. A missing or
 -- unexpected FK will stop and roll back the entire transaction.
 delete from public.student_requirements r
 where r.organization_id=p_organization_id and r.enrollment_id in
  (select id from public.team_enrollments where organization_id=p_organization_id and student_id=p_student_id);
 delete from public.student_dues d
 where d.organization_id=p_organization_id and d.enrollment_id in
  (select id from public.team_enrollments where organization_id=p_organization_id and student_id=p_student_id);
 delete from public.first_registrations f
 where f.organization_id=p_organization_id and f.enrollment_id in
  (select id from public.team_enrollments where organization_id=p_organization_id and student_id=p_student_id);
 delete from public.roster_import_records
 where organization_id=p_organization_id and student_id=p_student_id;
 get diagnostics v_removed_imports=row_count;
 delete from public.team_enrollments
 where organization_id=p_organization_id and student_id=p_student_id;
 get diagnostics v_removed_enrollments=row_count;
 delete from public.student_household_links
 where organization_id=p_organization_id and student_id=p_student_id;
 delete from public.student_guardian_links
 where organization_id=p_organization_id and student_id=p_student_id;
 delete from public.student_contact_profiles
 where organization_id=p_organization_id and student_id=p_student_id;
 delete from public.students
 where organization_id=p_organization_id and id=p_student_id;
 if not found then raise exception 'Student deletion did not succeed'; end if;

 -- Guardian and household records and their other relationships are preserved.
 insert into public.student_deletion_audit
  (organization_id,student_id,performed_by,removed_enrollments,removed_import_records)
 values (p_organization_id,p_student_id,(select auth.uid()),v_removed_enrollments,v_removed_imports);
 return pg_catalog.jsonb_build_object(
  'student_id',p_student_id,'enrollments_deleted',v_removed_enrollments,
  'import_records_deleted',v_removed_imports,'guardians_preserved',true,'households_preserved',true);
end;
$$;

revoke all on function public.preview_student_deletion(uuid,uuid) from public,anon;
grant execute on function public.preview_student_deletion(uuid,uuid) to authenticated;
revoke all on function public.delete_student_record(uuid,uuid,text,integer) from public,anon;
grant execute on function public.delete_student_record(uuid,uuid,text,integer) to authenticated;
commit;

select proname,prosecdef from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname in ('preview_student_deletion','delete_student_record')
order by proname;