-- Mayhem FRC MVP: annually confirmed shirt size belongs to a team enrollment.
-- Previous seasons remain unchanged; returning-student enrollment starts unconfirmed.
begin;
alter table public.team_enrollments
  add column if not exists shirt_size text,
  add column if not exists shirt_size_confirmed_at timestamptz;
alter table public.team_enrollments
  drop constraint if exists team_enrollments_shirt_size_check;
alter table public.team_enrollments
  add constraint team_enrollments_shirt_size_check
  check (shirt_size is null or shirt_size in (
    'YS','YM','YL','YXL','AS','AM','AL','AXL','A2XL','A3XL'
  ));
alter table public.team_enrollments
  drop constraint if exists team_enrollments_shirt_confirmation_check;
alter table public.team_enrollments
  add constraint team_enrollments_shirt_confirmation_check
  check (shirt_size_confirmed_at is null or shirt_size is not null);
comment on column public.team_enrollments.shirt_size
  is 'Shirt size selected for this team enrollment and season, not a permanent student attribute.';
comment on column public.team_enrollments.shirt_size_confirmed_at
  is 'When this season''s shirt size was explicitly verified; null means pending.';
commit;
-- Verify these two columns exist on team_enrollments:
select column_name,data_type,is_nullable
from information_schema.columns
where table_schema='public' and table_name='team_enrollments'
and column_name in ('shirt_size','shirt_size_confirmed_at')
order by column_name;