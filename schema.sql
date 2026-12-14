-- TABLE: access_codes
create table if not exists public.access_codes (
  id uuid not null default gen_random_uuid(),
  display_name text not null,
  role text not null default 'member'::text,
  code_hash text not null,
  active boolean not null default true,
  created_at timestamp with time zone not null default now()
);
alter table public.access_codes enable row level security;

-- TABLE: agenda_days
create table if not exists public.agenda_days (
  id uuid not null default gen_random_uuid(),
  week_start date not null,
  day_date date not null
);
alter table public.agenda_days enable row level security;

-- TABLE: assignments
create table if not exists public.assignments (
  id uuid not null default gen_random_uuid(),
  agenda_day_id uuid not null,
  subject text not null,
  chapter text not null,
  target_questions integer not null,
  group_questions integer not null default 0
);
alter table public.assignments enable row level security;

-- TABLE: profiles
create table if not exists public.profiles (
  id uuid not null,
  display_name text not null,
  role text not null,
  access_code_id uuid,
  created_at timestamp with time zone not null default now()
);
alter table public.profiles enable row level security;

-- TABLE: question_papers
create table if not exists public.question_papers (
  id uuid not null default gen_random_uuid(),
  category text not null,
  session text not null,
  title text not null,
  storage_path text not null,
  file_name text not null,
  mime_type text,
  uploaded_by uuid,
  created_at timestamp with time zone not null default now()
);
alter table public.question_papers enable row level security;

-- TABLE: study_documents
create table if not exists public.study_documents (
  id uuid not null default gen_random_uuid(),
  subject text not null,
  chapter text not null,
  title text not null,
  storage_path text not null,
  file_name text not null,
  mime_type text,
  uploaded_by uuid not null,
  created_at timestamp with time zone not null default now()
);
alter table public.study_documents enable row level security;

-- TABLE: submissions
create table if not exists public.submissions (
  id uuid not null default gen_random_uuid(),
  member_id uuid not null,
  assignment_id uuid not null,
  completed_questions integer not null default 0,
  updated_at timestamp with time zone not null default now()
);
alter table public.submissions enable row level security;

-- TABLE: weeks
create table if not exists public.weeks (
  week_start date not null,
  title text not null default 'Weekly JEE Agenda'::text,
  created_by uuid,
  created_at timestamp with time zone not null default now()
);
alter table public.weeks enable row level security;

alter table public.access_codes add constraint access_codes_code_hash_key UNIQUE (code_hash);

alter table public.access_codes add constraint access_codes_pkey PRIMARY KEY (id);

alter table public.agenda_days add constraint agenda_days_pkey PRIMARY KEY (id);

alter table public.agenda_days add constraint agenda_days_week_start_day_date_key UNIQUE (week_start, day_date);

alter table public.agenda_days add constraint agenda_days_week_start_fkey FOREIGN KEY (week_start) REFERENCES weeks(week_start) ON DELETE CASCADE;

alter table public.assignments add constraint assignments_agenda_day_id_fkey FOREIGN KEY (agenda_day_id) REFERENCES agenda_days(id) ON DELETE CASCADE;

alter table public.assignments add constraint assignments_agenda_day_id_subject_key UNIQUE (agenda_day_id, subject);

alter table public.assignments add constraint assignments_pkey PRIMARY KEY (id);

alter table public.profiles add constraint profiles_access_code_id_fkey FOREIGN KEY (access_code_id) REFERENCES access_codes(id);

alter table public.profiles add constraint profiles_id_fkey FOREIGN KEY (id) REFERENCES auth.users(id) ON DELETE CASCADE;

alter table public.profiles add constraint profiles_pkey PRIMARY KEY (id);

alter table public.question_papers add constraint question_papers_pkey PRIMARY KEY (id);

alter table public.question_papers add constraint question_papers_uploaded_by_fkey FOREIGN KEY (uploaded_by) REFERENCES auth.users(id);

alter table public.study_documents add constraint study_documents_pkey PRIMARY KEY (id);

alter table public.study_documents add constraint study_documents_storage_path_key UNIQUE (storage_path);

alter table public.study_documents add constraint study_documents_uploaded_by_fkey FOREIGN KEY (uploaded_by) REFERENCES auth.users(id);

alter table public.submissions add constraint submissions_assignment_id_fkey FOREIGN KEY (assignment_id) REFERENCES assignments(id) ON DELETE CASCADE;

alter table public.submissions add constraint submissions_member_id_assignment_id_key UNIQUE (member_id, assignment_id);

alter table public.submissions add constraint submissions_member_id_fkey FOREIGN KEY (member_id) REFERENCES profiles(id) ON DELETE CASCADE;

alter table public.submissions add constraint submissions_pkey PRIMARY KEY (id);

alter table public.weeks add constraint weeks_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id);

alter table public.weeks add constraint weeks_pkey PRIMARY KEY (week_start);

CREATE OR REPLACE FUNCTION public.admin_create_access_code(p_display_name text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions', 'auth'
AS $function$
DECLARE
    raw_code text;
    codeid uuid;
BEGIN
    IF NOT public.is_portal_admin() THEN
        RAISE EXCEPTION 'Admin access required.';
    END IF;

    -- Generate a unique random code
    raw_code := 'JEE-' ||
        upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 5))
        || '-' ||
        upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 5));

    INSERT INTO public.access_codes
        (display_name, role, code_hash)
    VALUES (
        trim(p_display_name),
        'member',
        encode(extensions.digest(upper(raw_code), 'sha256'), 'hex')
    )
    RETURNING id INTO codeid;

    RETURN jsonb_build_object(
        'id', codeid,
        'code', raw_code
    );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.admin_group_add_progress(p_date date, p_entries jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  dayid uuid;
  e jsonb;
  a public.assignments%rowtype;
  v_new integer;
  v_delta integer;
  m record;
  v_current integer;
begin
  if not exists (
    select 1 from public.profiles
    where id = auth.uid() and role = 'admin'
  ) then
    raise exception 'Admin access required.';
  end if;

  select id into dayid from public.agenda_days where day_date = p_date;
  if dayid is null then
    raise exception 'That date is not part of the published agenda.';
  end if;

  for e in select * from jsonb_array_elements(p_entries) loop
    select * into a
    from public.assignments
    where agenda_day_id = dayid and subject = e->>'subject';

    if a.id is null then
      raise exception 'Subject not found in agenda.';
    end if;

    v_new := greatest(0, coalesce((e->>'completed')::integer, 0));
    v_delta := v_new - coalesce(a.group_questions, 0);

    if v_delta <> 0 then
      update public.assignments
      set group_questions = v_new
      where id = a.id;

      for m in
        select distinct on (p.access_code_id)
          p.id as member_id,
          p.access_code_id
        from public.profiles p
        join public.access_codes ac on ac.id = p.access_code_id
        where ac.active = true and ac.role in ('admin', 'member')
        order by p.access_code_id, p.id desc
      loop
        select coalesce((
          select s.completed_questions
          from public.submissions s
          join public.profiles p2 on p2.id = s.member_id
          where p2.access_code_id = m.access_code_id
            and s.assignment_id = a.id
          order by s.updated_at desc, s.id desc
          limit 1
        ), 0) into v_current;

        insert into public.submissions(member_id, assignment_id, completed_questions)
        values (m.member_id, a.id, greatest(0, v_current + v_delta))
        on conflict (member_id, assignment_id)
        do update set
          completed_questions = excluded.completed_questions,
          updated_at = now();
      end loop;
    end if;
  end loop;

  return true;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.admin_list_access_codes()
 RETURNS SETOF jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
 if not public.is_portal_admin() then raise exception 'Admin access required.'; end if;
 return query select jsonb_build_object('id',id,'display_name',display_name,'role',role,'active',active) from access_codes order by created_at;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_remove_member(p_code_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_role text;
  v_member_id uuid;
begin
  select role into v_role
  from public.profiles
  where id = auth.uid();

  if v_role is distinct from 'admin' then
    raise exception 'Unauthorized: Admin access required.';
  end if;

  -- Find the profile linked to this access code (adjust column name if needed)
  select used_by into v_member_id
  from public.access_codes
  where id = p_code_id;

  if v_member_id = auth.uid() then
    raise exception 'You cannot remove your own admin account.';
  end if;

  if v_member_id is not null then
    delete from public.submissions where member_id = v_member_id;
    delete from public.profiles where id = v_member_id;
  end if;

  delete from public.access_codes where id = p_code_id;

  return true;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.admin_revoke_access_code(p_code_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
 if not public.is_portal_admin() then raise exception 'Admin access required.'; end if;
 update access_codes set active=false where id=p_code_id and role<>'admin';
 return true;
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_save_week_agenda(p_week_start date, p_title text, p_days jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare d jsonb; a jsonb; dayid uuid; dt date;
begin
 if not public.is_portal_admin() then raise exception 'Admin access required.'; end if;
 if extract(isodow from p_week_start)<>1 then raise exception 'Week must start on Monday.'; end if;
 insert into weeks(week_start,title,created_by) values(p_week_start,coalesce(p_title,'Weekly JEE Agenda'),auth.uid())
 on conflict(week_start) do update set title=excluded.title;
 -- Upsert existing days/assignments so editing an agenda does not erase submitted progress.
 for d in select * from jsonb_array_elements(p_days) loop
  dt=(d->>'date')::date;
  if dt<p_week_start or dt>p_week_start+6 then raise exception 'Agenda dates must fall Monday through Sunday.'; end if;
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
end $function$
;

CREATE OR REPLACE FUNCTION public.admin_week_submissions(p_week_start date)
 RETURNS TABLE(date date, display_name text, subject text, completed_questions integer)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
 if not public.is_portal_admin() then raise exception 'Admin access required.'; end if;
 return query select d.day_date,p.display_name,a.subject,s.completed_questions
 from submissions s join profiles p on p.id=s.member_id join assignments a on a.id=s.assignment_id
 join agenda_days d on d.id=a.agenda_day_id where d.week_start=p_week_start order by d.day_date,p.display_name,a.subject;
end $function$
;

CREATE OR REPLACE FUNCTION public.enforce_same_day_submission()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_agenda_date date;
  v_today date := (now() at time zone 'Asia/Kolkata')::date;
begin
  select d.day_date
    into v_agenda_date
  from public.assignments a
  join public.agenda_days d on d.id = a.agenda_day_id
  where a.id = new.assignment_id;

  if v_agenda_date is null then
    raise exception 'This assignment is not attached to an active agenda day.';
  end if;

  if v_agenda_date <> v_today then
    raise exception 'Submissions are allowed only on the scheduled date itself (%).', v_agenda_date;
  end if;

  return new;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.get_my_profile()
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
 select case when p.id is null then null else jsonb_build_object('id',p.id,'display_name',p.display_name,'role',p.role) end
 from (select auth.uid() as uid) u left join profiles p on p.id=u.uid;
$function$
;

CREATE OR REPLACE FUNCTION public.get_week_dashboard(p_week_start date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  result jsonb;
  v_access_code_id uuid;
begin
  select access_code_id into v_access_code_id
  from public.profiles
  where id = auth.uid();

  if v_access_code_id is null then
    raise exception 'Access code required.';
  end if;

  with latest as (
    select distinct on (p.access_code_id, s.assignment_id)
      p.access_code_id,
      p.display_name,
      s.assignment_id,
      s.completed_questions,
      s.updated_at,
      s.id
    from public.submissions s
    join public.profiles p on p.id = s.member_id
    join public.access_codes ac on ac.id = p.access_code_id
    where ac.active = true
    order by p.access_code_id, s.assignment_id, s.updated_at desc, s.id desc
  ),
  assignment_totals as (
    select
      a.id as assignment_id,
      a.agenda_day_id,
      a.subject,
      a.chapter,
      a.target_questions,
      a.group_questions,
      coalesce(sum(least(l.completed_questions, a.target_questions)), 0)::integer as team_questions,
      coalesce(sum(l.completed_questions), 0)::integer as individual_questions
    from public.assignments a
    left join latest l on l.assignment_id = a.id
    group by a.id, a.agenda_day_id, a.subject, a.chapter, a.target_questions, a.group_questions
  ),
  member_totals as (
    select
      ac.id as access_code_id,
      ac.display_name,
      coalesce(sum(l.completed_questions), 0)::integer as questions,
      coalesce(sum(
        l.completed_questions * case when extract(isodow from d.day_date) in (6, 7) then 3 else 2 end
      ), 0)::integer as points
    from public.access_codes ac
    left join latest l on l.access_code_id = ac.id
    left join public.assignments a on a.id = l.assignment_id
    left join public.agenda_days d on d.id = a.agenda_day_id
    where ac.active = true and ac.role in ('admin', 'member')
    group by ac.id, ac.display_name
  )
  select jsonb_build_object(
    'week', (
      select jsonb_build_object('title', w.title)
      from public.weeks w
      where w.week_start = p_week_start
    ),
    'days', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'date', d.day_date,
          'target_questions', (
            select coalesce(sum(a.target_questions), 0)
            from public.assignments a
            where a.agenda_day_id = d.id
          ),
          'assignments', (
            select coalesce(jsonb_agg(
              jsonb_build_object(
                'subject', at.subject,
                'chapter', at.chapter,
                'target_questions', at.target_questions,
                'group_questions', at.group_questions,
                'completed_questions', at.team_questions,
                'my_completed', coalesce((
                  select l.completed_questions
                  from latest l
                  where l.assignment_id = at.assignment_id
                    and l.access_code_id = v_access_code_id
                ), 0)
              ) order by at.subject
            ), '[]'::jsonb)
            from assignment_totals at
            where at.agenda_day_id = d.id
          )
        ) order by d.day_date
      )
      from public.agenda_days d
      where d.week_start = p_week_start
    ), '[]'::jsonb),
    'team_questions', coalesce((
      select sum(least(l.completed_questions, a.target_questions))
      from latest l
      join public.assignments a on a.id = l.assignment_id
      join public.agenda_days d on d.id = a.agenda_day_id
      where d.week_start = p_week_start
    ), 0),
    'team_points', coalesce((
      select sum(
        least(l.completed_questions, a.target_questions)
        * case when extract(isodow from d.day_date) in (6, 7) then 3 else 2 end
      )
      from latest l
      join public.assignments a on a.id = l.assignment_id
      join public.agenda_days d on d.id = a.agenda_day_id
      where d.week_start = p_week_start
    ), 0),
    'team_target', 4 * coalesce((
      select sum(
        a.target_questions
        * case when extract(isodow from d.day_date) in (6, 7) then 3 else 2 end
      )
      from public.assignments a
      join public.agenda_days d on d.id = a.agenda_day_id
      where d.week_start = p_week_start
    ), 0),
    'members', coalesce((
      select jsonb_agg(
        jsonb_build_object(
          'display_name', mt.display_name,
          'questions', mt.questions,
          'points', mt.points
        ) order by mt.display_name
      )
      from member_totals mt
    ), '[]'::jsonb)
  ) into result;

  return result;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.get_weekly_history()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_access_code_id uuid;
  result jsonb;
begin
  select access_code_id into v_access_code_id
  from public.profiles
  where id = auth.uid();

  if v_access_code_id is null then
    raise exception 'Access code required.';
  end if;

  with latest as (
    select distinct on (p.access_code_id, s.assignment_id)
      p.access_code_id,
      s.assignment_id,
      s.completed_questions
    from public.submissions s
    join public.profiles p on p.id = s.member_id
    join public.access_codes ac on ac.id = p.access_code_id
    where ac.active = true
    order by p.access_code_id, s.assignment_id, s.updated_at desc, s.id desc
  ),
  all_weeks as (
    select week_start from public.weeks
    union
    select week_start from public.agenda_days
  ),
  week_stats as (
    select
      w.week_start,
      coalesce((
        select sum(least(l.completed_questions, a.target_questions))
        from latest l
        join public.assignments a on a.id = l.assignment_id
        join public.agenda_days d on d.id = a.agenda_day_id
        where d.week_start = w.week_start
      ), 0)::integer as team_questions,
      coalesce((
        select sum(
          least(l.completed_questions, a.target_questions)
          * case when extract(isodow from d.day_date) in (6, 7) then 3 else 2 end
        )
        from latest l
        join public.assignments a on a.id = l.assignment_id
        join public.agenda_days d on d.id = a.agenda_day_id
        where d.week_start = w.week_start
      ), 0)::integer as team_points,
      (4 * coalesce((
        select sum(
          a.target_questions
          * case when extract(isodow from d.day_date) in (6, 7) then 3 else 2 end
        )
        from public.assignments a
        join public.agenda_days d on d.id = a.agenda_day_id
        where d.week_start = w.week_start
      ), 0))::integer as team_target
    from all_weeks w
    order by w.week_start asc
  )
  select coalesce(jsonb_agg(to_jsonb(week_stats)), '[]'::jsonb)
  into result
  from week_stats;

  return result;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.is_portal_admin()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((public.get_my_profile() ->> 'role') = 'admin', false);
$function$
;

CREATE OR REPLACE FUNCTION public.redeem_access_code(p_code text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth', 'extensions'
AS $function$
DECLARE
    c public.access_codes%rowtype;
BEGIN
    IF auth.uid() IS NULL THEN
        RAISE EXCEPTION 'Session missing. Refresh and try again.';
    END IF;

    SELECT * INTO c
    FROM public.access_codes
    WHERE code_hash = encode(
        digest(upper(trim(p_code)), 'sha256'),
        'hex'
    )
    AND active = true;

    IF c.id IS NULL THEN
        RAISE EXCEPTION 'Invalid or revoked access code.';
    END IF;

    INSERT INTO public.profiles
        (id, display_name, role, access_code_id)
    VALUES
        (auth.uid(), c.display_name, c.role, c.id)
    ON CONFLICT (id) DO UPDATE SET
        display_name = EXCLUDED.display_name,
        role = EXCLUDED.role,
        access_code_id = EXCLUDED.access_code_id;

    RETURN jsonb_build_object(
        'id', auth.uid(),
        'display_name', c.display_name,
        'role', c.role
    );
END;
$function$
;

CREATE OR REPLACE FUNCTION public.submit_daily_progress(p_date date, p_entries jsonb)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

insert into storage.buckets (id, name, public) values ('question-papers', 'question-papers', 'f') on conflict (id) do nothing;

insert into storage.buckets (id, name, public) values ('study-documents', 'study-documents', 'f') on conflict (id) do nothing;

create policy "Members can read question paper metadata" on public.question_papers for select to authenticated using (true);

create policy "Only admin can add question paper metadata" on public.question_papers for insert to authenticated with check ((is_portal_admin() AND (uploaded_by = auth.uid())));

create policy "Only admin can delete question paper metadata" on public.question_papers for delete to authenticated using (is_portal_admin());

create policy "Only admin can update question paper metadata" on public.question_papers for update to authenticated using (is_portal_admin()) with check (is_portal_admin());

create policy "Members can read study document metadata" on public.study_documents for select to authenticated using (true);

create policy "Only admin can add study document metadata" on public.study_documents for insert to authenticated with check ((is_portal_admin() AND (uploaded_by = auth.uid())));

create policy "Only admin can delete study document metadata" on public.study_documents for delete to authenticated using (is_portal_admin());

create policy "Only admin can update study document metadata" on public.study_documents for update to authenticated using (is_portal_admin()) with check (is_portal_admin());

create policy "Members can read question paper files" on storage.objects for select to authenticated using ((bucket_id = 'question-papers'::text));

create policy "Members can read study document files" on storage.objects for select to authenticated using ((bucket_id = 'study-documents'::text));

create policy "Only admin can delete question paper files" on storage.objects for delete to authenticated using (((bucket_id = 'question-papers'::text) AND is_portal_admin()));

create policy "Only admin can delete study document files" on storage.objects for delete to authenticated using (((bucket_id = 'study-documents'::text) AND is_portal_admin()));

create policy "Only admin can update question paper files" on storage.objects for update to authenticated using (((bucket_id = 'question-papers'::text) AND is_portal_admin()));

create policy "Only admin can upload question paper files" on storage.objects for insert to authenticated with check (((bucket_id = 'question-papers'::text) AND is_portal_admin()));

create policy "Only admin can upload study document files" on storage.objects for insert to authenticated with check (((bucket_id = 'study-documents'::text) AND is_portal_admin()));
