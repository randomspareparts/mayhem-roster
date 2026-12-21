-- FRC 2027 MVP: long- or short-sleeve option per annual team enrollment.
-- Apply 20261221_annual_shirt_size.sql first.
begin;
alter table public.team_enrollments
  add column if not exists shirt_sleeve text;
alter table public.team_enrollments
  drop constraint if exists team_enrollments_shirt_sleeve_check;
alter table public.team_enrollments
  add constraint team_enrollments_shirt_sleeve_check
  check (shirt_sleeve is null or shirt_sleeve in ('short','long'));
-- A shirt is not ready to order until both size and sleeve are confirmed.
-- If a size was previously confirmed without sleeve selection, request a
-- new explicit confirmation; preserve the chosen size.
update public.team_enrollments
 set shirt_size_confirmed_at=null
 where shirt_size_confirmed_at is not null and shirt_sleeve is null;
alter table public.team_enrollments
  drop constraint if exists team_enrollments_shirt_confirmation_check;
alter table public.team_enrollments
  add constraint team_enrollments_shirt_confirmation_check
  check (shirt_size_confirmed_at is null or
         (shirt_size is not null and shirt_sleeve is not null));
comment on column public.team_enrollments.shirt_sleeve
  is 'Short or long sleeve choice for this annual team enrollment.';
comment on column public.team_enrollments.shirt_size_confirmed_at
  is 'Timestamp when both shirt size and sleeve length were explicitly confirmed this season.';
commit;
select column_name,data_type,is_nullable
from information_schema.columns
where table_schema='public' and table_name='team_enrollments'
  and column_name in ('shirt_size','shirt_sleeve','shirt_size_confirmed_at')
order by column_name;