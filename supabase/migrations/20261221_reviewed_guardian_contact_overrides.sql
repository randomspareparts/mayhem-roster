-- Mayhem Robotics: administrator-reviewed, atomic family reconciliation.
-- Apply in Supabase SQL Editor. Does not import or modify any records until
-- an administrator explicitly submits a reviewed plan from the roster app.
begin;
create or replace function public.reconcile_roster_family(
 p_organization_id uuid,
 p_student_id uuid,
 p_source jsonb,
 p_plan jsonb
) returns jsonb
language plpgsql
security invoker
set search_path = ''
as $$
declare
 v_student public.students%rowtype;
 v_home uuid;
 v_house jsonb;
 v_guard jsonb;
 v_slot int;
 v_mode text;
 v_name text;
 v_first text;
 v_last text;
 v_email text;
 v_phone text;
 v_guard_id uuid;
 v_source_name text;
 v_existing int;
 v_primary bool;
 v_guard_count int := 0;
 v_links int := 0;
 v_house_count int := 0;
 v_address text;
 v_house_name text;
 v_guard_names text[];
begin
 if not public.is_org_admin(p_organization_id) then
  raise exception 'Administrator access required';
 end if;
 if pg_catalog.jsonb_typeof(p_source)<>'object' or pg_catalog.jsonb_typeof(p_plan)<>'object' then
  raise exception 'Invalid review payload';
 end if;
 select * into v_student from public.students
 where id=p_student_id and organization_id=p_organization_id;
 if not found then raise exception 'Student does not belong to organization'; end if;
 v_source_name=pg_catalog.btrim(coalesce(p_source->>'name',''));
 if pg_catalog.lower(v_source_name)<>pg_catalog.lower(pg_catalog.btrim(v_student.first_name||' '||v_student.last_name)) then
  raise exception 'Source row name does not match the selected student';
 end if;
 if not exists(select 1 from public.roster_import_records
    where organization_id=p_organization_id and student_id=p_student_id) then
  raise exception 'Student has no reviewed roster import record';
 end if;
 perform pg_catalog.pg_advisory_xact_lock(
  pg_catalog.hashtextextended(p_organization_id::text,0)
 );
 v_house=coalesce(p_plan->'household','{}'::jsonb);
 v_mode=coalesce(v_house->>'mode','skip');
 if v_mode='existing' then
  v_home=nullif(v_house->>'id','')::uuid;
  if v_home is null or not exists(
   select 1 from public.family_households
   where id=v_home and organization_id=p_organization_id
  ) then raise exception 'Selected household is not available'; end if;
 elsif v_mode='create' then
  v_house_name=pg_catalog.btrim(coalesce(v_house->>'display_name',''));
  v_address=pg_catalog.btrim(coalesce(v_house->>'address_line1',''));
  if length(v_house_name)<3 or length(v_address)<5 then
   raise exception 'New household needs a name and reviewed address';
  end if;
  if exists(select 1 from public.family_households
    where organization_id=p_organization_id
      and pg_catalog.lower(pg_catalog.btrim(address_line1))=pg_catalog.lower(v_address))
  then raise exception 'Existing household with this address: choose that record instead'; end if;
  insert into public.family_households
   (organization_id,display_name,address_line1,country)
  values (p_organization_id,v_house_name,v_address,'US')
  returning id into v_home;
  v_house_count=1;
 elsif v_mode<>'skip' then raise exception 'Invalid household action'; end if;

 if v_home is not null then
  v_primary=coalesce((v_house->>'primary')::boolean,false);
  if not exists(select 1 from public.student_household_links
    where organization_id=p_organization_id and student_id=p_student_id and household_id=v_home) then
   if v_primary and exists(select 1 from public.student_household_links
     where organization_id=p_organization_id and student_id=p_student_id and is_primary)
   then raise exception 'Student already has a primary household'; end if;
   insert into public.student_household_links
    (organization_id,student_id,household_id,is_primary)
   values (p_organization_id,p_student_id,v_home,v_primary);
   v_links=v_links+1;
  end if;
 end if;

 if pg_catalog.jsonb_typeof(p_plan->'guardians')<>'array' then
  raise exception 'Guardian plan must be an array';
 end if;
 if pg_catalog.jsonb_array_length(p_plan->'guardians')>2 then
  raise exception 'At most two reviewed source guardian slots are permitted';
 end if;
 v_guard_names=array[]::text[];
 for v_guard in select value from pg_catalog.jsonb_array_elements(p_plan->'guardians')
 loop
  v_slot=(v_guard->>'slot')::integer;
  if v_slot not in (1,2) or v_slot::text=any(v_guard_names) then
   raise exception 'Invalid or duplicate guardian slot';
  end if;
  v_guard_names=pg_catalog.array_append(v_guard_names,v_slot::text);
  v_mode=coalesce(v_guard->>'mode','skip');
  if v_mode='skip' then continue; end if;
  -- An administrator supplies verified contact details per individual. Source
  -- fields remain unchanged for reference; never split combined names or
  -- assume which source email belongs to which person.
  v_name=pg_catalog.btrim(coalesce(v_guard->>'reviewed_name',''));
  v_email=pg_catalog.btrim(coalesce(v_guard->>'reviewed_email',''));
  v_phone=pg_catalog.btrim(coalesce(v_guard->>'reviewed_phone',''));
  if length(v_name)>150 or length(v_email)>254 or length(v_phone)>60 then
   raise exception 'Reviewed guardian details exceed length limits';
  end if;
  if v_mode='existing' then
   v_guard_id=nullif(v_guard->>'id','')::uuid;
   if v_guard_id is null or not exists(select 1 from public.family_guardians
    where id=v_guard_id and organization_id=p_organization_id)
   then raise exception 'Selected guardian does not belong to organization'; end if;
   -- Existing guardian selection must be a deliberate review; never overwrite
   -- the guardian's name or phone with potentially stale spreadsheet values.
  elsif v_mode='create' then
   if v_name='' or v_name like '%?%' or v_name ~* '(^|[[:space:]])(and|or)([[:space:]]|$)|[&/;,]' or v_name !~ '^[^ ]+ +[^ ]+' then
    raise exception 'New guardian needs an unambiguous full name';
   end if;
   v_first=pg_catalog.btrim(pg_catalog.regexp_replace(v_name,' +[^ ]+$',''));
   v_last=pg_catalog.regexp_replace(v_name,'^.* ','');
   if v_email<>'' and exists(select 1 from public.family_guardians
    where organization_id=p_organization_id
      and pg_catalog.lower(pg_catalog.btrim(email))=pg_catalog.lower(v_email))
   then raise exception 'Guardian email already exists; select existing guardian'; end if;
   if exists(select 1 from public.family_guardians
    where organization_id=p_organization_id
      and pg_catalog.lower(pg_catalog.btrim(first_name||' '||last_name))=pg_catalog.lower(v_name))
   then raise exception 'Guardian name already exists; choose existing guardian instead'; end if;
   if v_email<>'' and v_email !~* '^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+
   insert into public.family_guardians
    (organization_id,first_name,last_name,email,phone)
   values(p_organization_id,v_first,v_last,
     nullif(v_email,''),nullif(v_phone,''))
   returning id into v_guard_id;
   v_guard_count=v_guard_count+1;
  else raise exception 'Invalid guardian action'; end if;
  if not exists(select 1 from public.student_guardian_links
    where organization_id=p_organization_id and student_id=p_student_id and guardian_id=v_guard_id)
  then
   insert into public.student_guardian_links
    (organization_id,student_id,guardian_id,relationship,is_primary_contact,emergency_contact)
   values(p_organization_id,p_student_id,v_guard_id,
     nullif(pg_catalog.btrim(coalesce(v_guard->>'relationship','')),''),
     coalesce((v_guard->>'primary_contact')::boolean,false),
     coalesce((v_guard->>'emergency_contact')::boolean,false));
   v_links=v_links+1;
  end if;
  if v_home is not null and coalesce((v_guard->>'link_household')::boolean,false) then
   if not exists(select 1 from public.household_guardian_links
    where organization_id=p_organization_id and household_id=v_home and guardian_id=v_guard_id)
   then
    insert into public.household_guardian_links
     (organization_id,household_id,guardian_id)
    values(p_organization_id,v_home,v_guard_id);
    v_links=v_links+1;
   end if;
  end if;
 end loop;
 return pg_catalog.jsonb_build_object('student_id',p_student_id,
  'households_created',v_house_count,'guardians_created',v_guard_count,
  'relationships_created',v_links);
end;
$$;
revoke all on function public.reconcile_roster_family(uuid,uuid,jsonb,jsonb) from public,anon;
grant execute on function public.reconcile_roster_family(uuid,uuid,jsonb,jsonb) to authenticated;
commit;
-- Verification: function must remain security_invoker (prosecdef = false).
select proname,prosecdef from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname='reconcile_roster_family';
 then
    raise exception 'Guardian email has invalid format';
   end if;
   insert into public.family_guardians
    (organization_id,first_name,last_name,email,phone)
   values(p_organization_id,v_first,v_last,
     nullif(v_email,''),nullif(v_phone,''))
   returning id into v_guard_id;
   v_guard_count=v_guard_count+1;
  else raise exception 'Invalid guardian action'; end if;
  if not exists(select 1 from public.student_guardian_links
    where organization_id=p_organization_id and student_id=p_student_id and guardian_id=v_guard_id)
  then
   insert into public.student_guardian_links
    (organization_id,student_id,guardian_id,relationship,is_primary_contact,emergency_contact)
   values(p_organization_id,p_student_id,v_guard_id,
     nullif(pg_catalog.btrim(coalesce(v_guard->>'relationship','')),''),
     coalesce((v_guard->>'primary_contact')::boolean,false),
     coalesce((v_guard->>'emergency_contact')::boolean,false));
   v_links=v_links+1;
  end if;
  if v_home is not null and coalesce((v_guard->>'link_household')::boolean,false) then
   if not exists(select 1 from public.household_guardian_links
    where organization_id=p_organization_id and household_id=v_home and guardian_id=v_guard_id)
   then
    insert into public.household_guardian_links
     (organization_id,household_id,guardian_id)
    values(p_organization_id,v_home,v_guard_id);
    v_links=v_links+1;
   end if;
  end if;
 end loop;
 return pg_catalog.jsonb_build_object('student_id',p_student_id,
  'households_created',v_house_count,'guardians_created',v_guard_count,
  'relationships_created',v_links);
end;
$$;
revoke all on function public.reconcile_roster_family(uuid,uuid,jsonb,jsonb) from public,anon;
grant execute on function public.reconcile_roster_family(uuid,uuid,jsonb,jsonb) to authenticated;
commit;
-- Verification: function must remain security_invoker (prosecdef = false).
select proname,prosecdef from pg_proc p join pg_namespace n on n.oid=p.pronamespace
where n.nspname='public' and p.proname='reconcile_roster_family';
