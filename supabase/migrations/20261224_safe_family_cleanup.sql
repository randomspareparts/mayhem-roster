-- Mayhem Robotics: controlled cleanup of orphaned test guardians/households.
-- Apply after verifying an encrypted backup. NO rows are deleted by this migration.
-- Admin-only, transactionally guarded against removing connected family records.
begin;

create or replace function public.delete_unlinked_family_record(
 p_organization_id uuid,
 p_kind text,
 p_record_id uuid,
 p_confirm_name text
) returns jsonb
language plpgsql
security invoker
set search_path=''
as $$
declare
 v_label text;
 v_count integer;
begin
 if not public.is_org_admin(p_organization_id) then
  raise exception 'Administrator access required';
 end if;
 if p_kind='guardian' then
  select pg_catalog.btrim(first_name||' '||last_name) into v_label
  from public.family_guardians
  where id=p_record_id and organization_id=p_organization_id for update;
  if not found then raise exception 'Guardian not found'; end if;
  select count(*) into v_count from public.student_guardian_links
  where organization_id=p_organization_id and guardian_id=p_record_id;
  if v_count>0 then raise exception 'Guardian is still linked to % student(s); unlink only if the relationship is erroneous',v_count; end if;
  select count(*) into v_count from public.household_guardian_links
  where organization_id=p_organization_id and guardian_id=p_record_id;
  if v_count>0 then raise exception 'Guardian is still linked to % household(s); review and unlink those relationships first',v_count; end if;
 elsif p_kind='household' then
  select pg_catalog.btrim(display_name) into v_label
  from public.family_households
  where id=p_record_id and organization_id=p_organization_id for update;
  if not found then raise exception 'Household not found'; end if;
  select count(*) into v_count from public.student_household_links
  where organization_id=p_organization_id and household_id=p_record_id;
  if v_count>0 then raise exception 'Household is still linked to % student(s); unlink only if the relationship is erroneous',v_count; end if;
  select count(*) into v_count from public.household_guardian_links
  where organization_id=p_organization_id and household_id=p_record_id;
  if v_count>0 then raise exception 'Household is still linked to % guardian(s); review and unlink those relationships first',v_count; end if;
 else
  raise exception 'Invalid family record type';
 end if;
 if pg_catalog.btrim(coalesce(p_confirm_name,''))<>v_label then
  raise exception 'Confirmation name does not match';
 end if;
 if p_kind='guardian' then
  delete from public.family_guardians
  where id=p_record_id and organization_id=p_organization_id;
 else
  delete from public.family_households
  where id=p_record_id and organization_id=p_organization_id;
 end if;
 if not found then raise exception 'Family record deletion failed'; end if;
 return pg_catalog.jsonb_build_object('deleted',true,'kind',p_kind,'id',p_record_id);
end;
$$;

revoke all on function public.delete_unlinked_family_record(uuid,text,uuid,text) from public,anon;
grant execute on function public.delete_unlinked_family_record(uuid,text,uuid,text) to authenticated;
commit;
select proname,prosecdef from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname='delete_unlinked_family_record';
