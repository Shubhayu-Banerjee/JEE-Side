-- JEE Squad portal schema for Supabase
-- Run the whole file in Supabase SQL Editor after enabling Anonymous Sign-ins.
create extension if not exists pgcrypto;

create table if not exists public.access_codes (
 id uuid primary key default gen_random_uuid(),
 display_name text not null,
 role text not null default 'member' check (role in ('admin','member')),
 code_hash text not null unique,
 active boolean not null default true,
 created_at timestamptz not null default now()
);
create table if not exists public.profiles (
 id uuid primary key references auth.users(id) on delete cascade,
 display_name text not null,
 role text not null check (role in ('admin','member')),
 access_code_id uuid references public.access_codes(id),
 created_at timestamptz not null default now()
);
create table if not exists public.weeks (
 week_start date primary key,
 title text not null default 'Weekly JEE Agenda',
 created_by uuid references public.profiles(id),
 created_at timestamptz not null default now()
);
create table if not exists public.agenda_days (
 id uuid primary key default gen_random_uuid(),
 week_start date not null references public.weeks(week_start) on delete cascade,
 day_date date not null,
 unique(week_start,day_date)
);
create table if not exists public.assignments (
 id uuid primary key default gen_random_uuid(),
 agenda_day_id uuid not null references public.agenda_days(id) on delete cascade,
 subject text not null check(subject in ('JEE Maths','JEE Physics','JEE Chemistry')),
 chapter text not null,
 target_questions integer not null check(target_questions between 0 and 100),
 unique(agenda_day_id,subject)
);
create table if not exists public.submissions (
 id uuid primary key default gen_random_uuid(),
 member_id uuid not null references public.profiles(id) on delete cascade,
 assignment_id uuid not null references public.assignments(id) on delete cascade,
 completed_questions integer not null default 0 check(completed_questions between 0 and 1000),
 updated_at timestamptz not null default now(),
 unique(member_id,assignment_id)
);

alter table public.access_codes enable row level security;
alter table public.profiles enable row level security;
alter table public.weeks enable row level security;
alter table public.agenda_days enable row level security;
alter table public.assignments enable row level security;
alter table public.submissions enable row level security;
-- No direct table policies: browser clients use the narrowly scoped RPC functions below.

create or replace function public.get_my_profile()
returns jsonb language sql security definer set search_path=public as $$
 select case when p.id is null then null else jsonb_build_object('id',p.id,'display_name',p.display_name,'role',p.role) end
 from (select auth.uid() as uid) u left join profiles p on p.id=u.uid;
$$;

create or replace function public.redeem_access_code(p_code text)
returns jsonb language plpgsql security definer set search_path=public,auth as $$
declare c access_codes%rowtype; result jsonb;
begin
 if auth.uid() is null then raise exception 'Session missing. Refresh and try again.'; end if;
 select * into c from access_codes
 where code_hash=encode(digest(upper(trim(p_code)),'sha256'),'hex') and active=true;
 if c.id is null then raise exception 'Invalid or revoked access code.'; end if;
 insert into profiles(id,display_name,role,access_code_id)
 values(auth.uid(),c.display_name,c.role,c.id)
 on conflict(id) do update set display_name=excluded.display_name,role=excluded.role,access_code_id=excluded.access_code_id;
 return jsonb_build_object('id',auth.uid(),'display_name',c.display_name,'role',c.role);
end $$;

create or replace function public.is_portal_admin()
returns boolean language sql security definer set search_path=public as $$
 select exists(select 1 from profiles where id=auth.uid() and role='admin');
$$;

create or replace function public.get_week_dashboard(p_week_start date)
returns jsonb language plpgsql security definer set search_path=public as $$
declare result jsonb;
begin
 if not exists(select 1 from profiles where id=auth.uid()) then raise exception 'Access code required.'; end if;
 select jsonb_build_object(
  'week',(select jsonb_build_object('title',title) from weeks where week_start=p_week_start),
  'days',coalesce((select jsonb_agg(jsonb_build_object(
    'date',d.day_date,
    'target_questions',(select coalesce(sum(a.target_questions),0) from assignments a where a.agenda_day_id=d.id),
    'assignments',(select coalesce(jsonb_agg(jsonb_build_object(
      'subject',a.subject,'chapter',a.chapter,'target_questions',a.target_questions,
      'completed_questions',coalesce((select sum(s.completed_questions) from submissions s where s.assignment_id=a.id),0),
      'my_completed',(select s.completed_questions from submissions s where s.assignment_id=a.id and s.member_id=auth.uid())
    ) order by a.subject),'[]'::jsonb) from assignments a where a.agenda_day_id=d.id)
  ) order by d.day_date) from agenda_days d where d.week_start=p_week_start),'[]'::jsonb),
  'team_questions',coalesce((select sum(s.completed_questions) from submissions s join assignments a on a.id=s.assignment_id join agenda_days d on d.id=a.agenda_day_id where d.week_start=p_week_start),0),
  'team_points',2*coalesce((select sum(s.completed_questions) from submissions s join assignments a on a.id=s.assignment_id join agenda_days d on d.id=a.agenda_day_id where d.week_start=p_week_start),0),
  'team_target',2*4*coalesce((select sum(a.target_questions) from assignments a join agenda_days d on d.id=a.agenda_day_id where d.week_start=p_week_start),0),
  'members',(select coalesce(jsonb_agg(jsonb_build_object('display_name',p.display_name,'questions',coalesce(x.q,0),'points',2*coalesce(x.q,0)) order by p.display_name),'[]'::jsonb)
    from profiles p left join (select s.member_id,sum(s.completed_questions) q from submissions s join assignments a on a.id=s.assignment_id join agenda_days d on d.id=a.agenda_day_id where d.week_start=p_week_start group by s.member_id) x on x.member_id=p.id)
 ) into result;
 return result;
end $$;

create or replace function public.submit_daily_progress(p_date date,p_entries jsonb)
returns boolean language plpgsql security definer set search_path=public as $$
declare a assignments%rowtype; e jsonb; dayid uuid;
begin
 if not exists(select 1 from profiles where id=auth.uid()) then raise exception 'Access code required.'; end if;
 select id into dayid from agenda_days where day_date=p_date;
 if dayid is null then raise exception 'That date is not part of the published agenda.'; end if;
 for e in select * from jsonb_array_elements(p_entries) loop
  select * into a from assignments where agenda_day_id=dayid and subject=e->>'subject';
  if a.id is null then raise exception 'Subject not found in agenda.'; end if;
  insert into submissions(member_id,assignment_id,completed_questions)
  values(auth.uid(),a.id,(e->>'completed')::integer)
  on conflict(member_id,assignment_id) do update set completed_questions=excluded.completed_questions,updated_at=now();
 end loop;
 return true;
end $$;

create or replace function public.admin_save_week_agenda(p_week_start date,p_title text,p_days jsonb)
returns boolean language plpgsql security definer set search_path=public as $$
declare d jsonb; a jsonb; dayid uuid; dt date;
begin
 if not public.is_portal_admin() then raise exception 'Admin access required.'; end if;
 if extract(isodow from p_week_start)<>1 then raise exception 'Week must start on Monday.'; end if;
 insert into weeks(week_start,title,created_by) values(p_week_start,coalesce(p_title,'Weekly JEE Agenda'),auth.uid())
 on conflict(week_start) do update set title=excluded.title;
 -- Upsert existing days/assignments so editing an agenda does not erase submitted progress.
 for d in select * from jsonb_array_elements(p_days) loop
  dt=(d->>'date')::date;
  if dt<p_week_start or dt>p_week_start+4 then raise exception 'Agenda dates must fall Monday through Friday.'; end if;
  insert into agenda_days(week_start,day_date) values(p_week_start,dt)
  on conflict(week_start,day_date) do nothing;
  select id into dayid from agenda_days where week_start=p_week_start and day_date=dt;
  for a in select * from jsonb_array_elements(d->'assignments') loop
   if (a->>'subject') not in ('JEE Maths','JEE Physics','JEE Chemistry') then raise exception 'Invalid subject.'; end if;
   if length(trim(a->>'chapter'))=0 then raise exception 'Please enter a chapter for every subject.'; end if;
   insert into assignments(agenda_day_id,subject,chapter,target_questions)
   values(dayid,a->>'subject',trim(a->>'chapter'),(a->>'target_questions')::integer)
   on conflict(agenda_day_id,subject) do update
   set chapter=excluded.chapter,target_questions=excluded.target_questions;
  end loop;
 end loop;
 -- Remove omitted days only when they have no submissions; never silently destroy history.
 if exists(
   select 1 from agenda_days d join assignments a on a.agenda_day_id=d.id
   join submissions s on s.assignment_id=a.id
   where d.week_start=p_week_start
     and not exists(select 1 from jsonb_array_elements(p_days) x where (x->>'date')::date=d.day_date)
 ) then raise exception 'Cannot remove a day that already has submissions. Keep it in the agenda to preserve history.'; end if;
 delete from agenda_days d where d.week_start=p_week_start
 and not exists(select 1 from jsonb_array_elements(p_days) x where (x->>'date')::date=d.day_date);
 return true;
end $$;

create or replace function public.admin_create_access_code(p_display_name text)
returns jsonb language plpgsql security definer set search_path=public as $$
declare raw_code text; codeid uuid;
begin
 if not public.is_portal_admin() then raise exception 'Admin access required.'; end if;
 raw_code='JEE-'||upper(substr(encode(gen_random_bytes(5),'hex'),1,5))||'-'||upper(substr(encode(gen_random_bytes(5),'hex'),1,5));
 insert into access_codes(display_name,role,code_hash) values(trim(p_display_name),'member',encode(digest(raw_code,'sha256'),'hex')) returning id into codeid;
 return jsonb_build_object('id',codeid,'code',raw_code);
end $$;

create or replace function public.admin_list_access_codes()
returns setof jsonb language plpgsql security definer set search_path=public as $$
begin
 if not public.is_portal_admin() then raise exception 'Admin access required.'; end if;
 return query select jsonb_build_object('id',id,'display_name',display_name,'role',role,'active',active) from access_codes order by created_at;
end $$;

create or replace function public.admin_revoke_access_code(p_code_id uuid)
returns boolean language plpgsql security definer set search_path=public as $$
begin
 if not public.is_portal_admin() then raise exception 'Admin access required.'; end if;
 update access_codes set active=false where id=p_code_id and role<>'admin';
 return true;
end $$;

create or replace function public.admin_week_submissions(p_week_start date)
returns table(date date,display_name text,subject text,completed_questions integer)
language plpgsql security definer set search_path=public as $$
begin
 if not public.is_portal_admin() then raise exception 'Admin access required.'; end if;
 return query select d.day_date,p.display_name,a.subject,s.completed_questions
 from submissions s join profiles p on p.id=s.member_id join assignments a on a.id=s.assignment_id
 join agenda_days d on d.id=a.agenda_day_id where d.week_start=p_week_start order by d.day_date,p.display_name,a.subject;
end $$;

-- Initial admin code. Change this before sharing the site.
-- After first login, this code can be revoked only by manually updating access_codes.
insert into access_codes(display_name,role,code_hash)
values ('Shubhayu','admin',encode(digest('JEE-ADMIN-CHANGE-ME','sha256'),'hex'))
on conflict(code_hash) do nothing;

grant execute on all functions in schema public to anon, authenticated;
