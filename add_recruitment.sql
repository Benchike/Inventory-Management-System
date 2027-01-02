-- ============================================================
-- RECRUITMENT: open roles, application forms, applicants and interviews
-- Run once in Supabase → SQL Editor → New query. Safe to re-run.
-- Run add_admin_dashboard.sql and add_cash_requests_payroll_expenses.sql BEFORE this one.
--
-- * Starts with Benedict Okpala and Abayomi Cole. Switch it on for others in the admin dashboard.
-- * Applicants have no account. They can only read open roles and send one application per role:
--   the tables and the CVs stay closed to anyone without the Recruitment tool.
-- * CVs are kept in a private Supabase Storage bucket (job-cvs), not in the database.
-- * Adds the Solar Engineer, Social Media Sales Executive and Sales Manager roles, open for applications.
-- ============================================================
do $$ begin
  if to_regprocedure('public.has_tool(text)') is null or to_regprocedure('public.my_display_name()') is null then
    raise exception 'Run add_admin_dashboard.sql and add_cash_requests_payroll_expenses.sql first, then run this file again.';
  end if;
  -- first run only: switch the tool on
  if to_regclass('public.job_roles') is null then
    update public.user_access a set tools = a.tools || '{recruitment}'::text[]
      from auth.users u where u.id = a.user_id and not a.tools @> '{recruitment}'
       and lower(u.email) in ('benokpala@ourkiru.com','cole@ourkiru.com');
  end if;
end $$;

-- Extra questions on a form: [{id, type, label, required, options}]
-- type: text | long | number | link | yesno | one (choose one) | many (choose any) | rating (rate yourself on each option)
create or replace function public.job_questions_ok(q jsonb)
returns boolean language sql immutable as $$
  select case when jsonb_typeof(q) is distinct from 'array' then false
    else jsonb_array_length(q) <= 25
     and (select count(distinct x ->> 'id') from jsonb_array_elements(q) x) = jsonb_array_length(q)
     and not exists (select 1 from jsonb_array_elements(q) x where
           coalesce(x ->> 'id', '') = '' or trim(coalesce(x ->> 'label', '')) = '' or length(x ->> 'label') > 300
        or coalesce(x ->> 'type', '') not in ('text','long','number','link','yesno','one','many','rating')
        or case when x ->> 'type' in ('one','many','rating')
             then jsonb_typeof(x -> 'options') is distinct from 'array' or jsonb_array_length(x -> 'options') not between 1 and 20 else false end) end;
$$;

-- ---------- 1) Tables ----------
create table if not exists public.job_roles (
  id               uuid primary key default gen_random_uuid(),
  slug             text not null unique check (slug ~ '^[a-z0-9]+(-[a-z0-9]+)*$'),   -- the end of the application link
  title            text not null check (trim(title) <> ''),
  status           text not null default 'Draft' check (status in ('Draft','Open','Closed')),
  engagement       text not null default '',
  compensation     text not null default '',
  pay_note         text not null default '',
  overview         text not null default '',
  responsibilities text[] not null default '{}',
  requirements     text[] not null default '{}',
  questions        jsonb not null default '[]'::jsonb check (public.job_questions_ok(questions)),
  cv_mode          text not null default 'required' check (cv_mode in ('required','optional','none')),
  closes_on        date,                                  -- last day to apply; empty = until closed by hand
  created_by       text not null default '',
  created_at       timestamptz not null default now(),
  updated_by       text not null default '',
  updated_at       timestamptz not null default now()
);

create sequence if not exists public.job_application_seq;
create table if not exists public.job_applications (
  id             uuid primary key default gen_random_uuid(),
  ref            text not null unique,
  role_id        uuid not null references public.job_roles(id) on delete restrict,   -- a role with applications can be closed, not deleted
  stage          text not null default 'New' check (stage in ('New','Shortlisted','Interview','Offer','Hired','Not selected')),
  score          integer check (score between 1 and 5),
  full_name      text not null,
  email          text not null,
  phone          text not null,
  location       text not null default '',
  qualification  text not null default '',
  course         text not null default '',
  school         text not null default '',
  years          integer not null default 0 check (years between 0 and 60),
  current_job    text not null default '',
  answers        jsonb not null default '[]'::jsonb,       -- [{type, label, a}] with the questions as they were when sent
  cv_path        text unique,
  cv_name        text not null default '',
  cv_at          timestamptz,                              -- when the CV file arrived
  created_at     timestamptz not null default now()
);
alter table public.job_applications add column if not exists date_of_birth date;   -- empty on applications sent before this was asked
create unique index if not exists job_applications_once_idx on public.job_applications (role_id, lower(email));
create index if not exists job_applications_date_idx on public.job_applications (created_at desc);

create table if not exists public.job_application_log (
  id             bigint generated always as identity primary key,
  application_id uuid not null references public.job_applications(id) on delete cascade,
  at             timestamptz not null default now(),
  by_name        text not null default '',
  kind           text not null check (kind in ('note','change')),
  body           text not null
);
create index if not exists job_application_log_idx on public.job_application_log (application_id, id);

create table if not exists public.job_interviews (
  id             uuid primary key default gen_random_uuid(),
  application_id uuid not null references public.job_applications(id) on delete cascade,
  starts_at      timestamptz not null,
  minutes        integer not null default 30 check (minutes between 5 and 480),
  mode           text not null check (mode in ('In person','Video call','Phone call')),
  place          text not null default '',                 -- address or meeting link
  interviewers   text not null default '',
  status         text not null default 'Booked' check (status in ('Booked','Done','Did not attend','Cancelled')),
  feedback       text not null default '',
  booked_by      text not null default '',
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index if not exists job_interviews_time_idx on public.job_interviews (starts_at);
create index if not exists job_interviews_app_idx  on public.job_interviews (application_id);

-- ---------- 2) Rules ----------
-- Applications, notes and interviews have no insert or update rules: they only change through the functions below.
alter table public.job_roles           enable row level security;
alter table public.job_applications    enable row level security;
alter table public.job_application_log enable row level security;
alter table public.job_interviews      enable row level security;
drop policy if exists job_roles_rw            on public.job_roles;
drop policy if exists job_applications_read   on public.job_applications;
drop policy if exists job_applications_delete on public.job_applications;
drop policy if exists job_application_log_read on public.job_application_log;
drop policy if exists job_interviews_read     on public.job_interviews;
create policy job_roles_rw on public.job_roles for all to authenticated
  using ((select public.has_tool('recruitment'))) with check ((select public.has_tool('recruitment')));
create policy job_applications_read     on public.job_applications    for select to authenticated using ((select public.has_tool('recruitment')));
create policy job_applications_delete   on public.job_applications    for delete to authenticated using ((select public.is_admin()));
create policy job_application_log_read  on public.job_application_log for select to authenticated using ((select public.has_tool('recruitment')));
create policy job_interviews_read       on public.job_interviews      for select to authenticated using ((select public.has_tool('recruitment')));

create or replace function public.job_role_stamp() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then new.created_by := public.my_display_name(); new.created_at := clock_timestamp();
  else new.created_by := old.created_by; new.created_at := old.created_at; end if;
  new.updated_by := public.my_display_name(); new.updated_at := now();
  return new;
end $$;
drop trigger if exists job_role_stamp on public.job_roles;
create trigger job_role_stamp before insert or update on public.job_roles for each row execute function public.job_role_stamp();

-- ---------- 3) What applicants can do (no account needed) ----------
create or replace function public.job_is_open(r public.job_roles)
returns boolean language sql stable as $$
  select r.status = 'Open' and (r.closes_on is null or r.closes_on >= (now() at time zone 'Africa/Lagos')::date);
$$;

create or replace function public.open_jobs()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('slug', r.slug, 'title', r.title, 'engagement', r.engagement, 'compensation', r.compensation,
                                               'overview', r.overview, 'closes_on', r.closes_on) order by r.created_at), '[]'::jsonb)
    from public.job_roles r where public.job_is_open(r);
$$;

-- One role with its form. A closed role gives only its title; a draft is shown only to people with the Recruitment tool (preview).
create or replace function public.open_job(p_slug text)
returns jsonb language sql stable security definer set search_path = public as $$
  select case
    when public.job_is_open(r) or public.has_tool('recruitment') then
      jsonb_build_object('open', public.job_is_open(r), 'slug', r.slug, 'title', r.title, 'engagement', r.engagement, 'compensation', r.compensation,
        'pay_note', r.pay_note, 'overview', r.overview, 'responsibilities', r.responsibilities, 'requirements', r.requirements,
        'questions', r.questions, 'cv_mode', r.cv_mode, 'closes_on', r.closes_on, 'dob', true)
    when r.status <> 'Draft' then jsonb_build_object('open', false, 'title', r.title) end
  from public.job_roles r where r.slug = lower(trim(p_slug));
$$;

-- Send an application. Gives back its number and the one place its CV may be uploaded to.
create or replace function public.submit_job_application(p_slug text, p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r public.job_roles; q jsonb; a jsonb; v text; opts jsonb; given jsonb; res jsonb := '[]'::jsonb; n bigint; v_path text; v_ref text; v_years text; v_dob date;
  ext text := lower(coalesce(p ->> 'cv_ext', ''));
  f_name text := trim(coalesce(p ->> 'full_name', '')); f_mail text := lower(trim(coalesce(p ->> 'email', ''))); f_phone text := trim(coalesce(p ->> 'phone', ''));
begin
  if p is null or length(p::text) > 60000 then raise exception 'The application is too long'; end if;
  select * into r from public.job_roles where slug = lower(trim(p_slug));
  if not found or not public.job_is_open(r) then raise exception 'This role is no longer taking applications'; end if;

  if length(f_name) not between 3 and 120 then raise exception 'Enter your full name'; end if;
  if f_mail !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(f_mail) > 200 then raise exception 'Enter a valid email address'; end if;
  if length(regexp_replace(f_phone, '\D', '', 'g')) not between 7 and 15 or length(f_phone) > 30 then raise exception 'Enter a valid phone number'; end if;
  begin v_dob := (p ->> 'date_of_birth')::date; exception when others then v_dob := null; end;
  if v_dob is null or v_dob < current_date - interval '91 years' or v_dob > current_date - interval '15 years' + interval '1 day' then raise exception 'Enter your date of birth'; end if;
  if trim(coalesce(p ->> 'location', '')) = '' then raise exception 'Enter where you live'; end if;
  if trim(coalesce(p ->> 'qualification', '')) = '' then raise exception 'Choose your highest qualification'; end if;
  if trim(coalesce(p ->> 'course', '')) = '' then raise exception 'Enter your course of study, or None'; end if;
  if trim(coalesce(p ->> 'school', '')) = '' then raise exception 'Enter the school you attended'; end if;
  if trim(coalesce(p ->> 'current_job', '')) = '' then raise exception 'Enter your current or last job, or None'; end if;
  v_years := trim(coalesce(p ->> 'years', ''));
  if v_years !~ '^\d{1,2}$' or v_years::int > 60 then raise exception 'Enter your years of experience'; end if;

  if exists (select 1 from public.job_applications where role_id = r.id and lower(email) = f_mail) then
    raise exception 'An application with this email address has already been sent for this role'; end if;
  if (select count(*) from public.job_applications where role_id = r.id and created_at > now() - interval '1 hour') >= 300 then
    raise exception 'Too many applications are coming in right now. Please try again in an hour.'; end if;

  given := case when jsonb_typeof(p -> 'answers') = 'object' then p -> 'answers' else '{}'::jsonb end;
  for q in select x from jsonb_array_elements(r.questions) x loop
    a := given -> (q ->> 'id'); opts := coalesce(q -> 'options', '[]'::jsonb);
    if q ->> 'type' = 'many' then
      if a is null or jsonb_typeof(a) <> 'array' then a := '[]'::jsonb; end if;
      if not opts @> a then raise exception 'This form was updated. Reload the page and check your answers.'; end if;
      if jsonb_array_length(a) = 0 then a := null; end if;
    elsif q ->> 'type' = 'rating' then
      if a is null or jsonb_typeof(a) <> 'object' then a := '{}'::jsonb; end if;
      select jsonb_agg(jsonb_build_object('item', o, 'level', a -> (o #>> '{}')) order by i) filter (where a ->> (o #>> '{}') in ('None','Basic','Good','Expert'))
        into a from jsonb_array_elements(opts) with ordinality z(o, i);
      if coalesce((q ->> 'required')::boolean, false) and coalesce(jsonb_array_length(a), 0) < jsonb_array_length(opts) then a := null; end if;
    else
      v := trim(coalesce(a #>> '{}', ''));
      if length(v) > (case q ->> 'type' when 'long' then 3000 when 'link' then 500 else 300 end) then raise exception 'This answer is too long: %', q ->> 'label'; end if;
      if v <> '' and q ->> 'type' = 'number' and v !~ '^\d{1,12}(\.\d{1,2})?$' then raise exception 'Enter a number for: %', q ->> 'label'; end if;
      if v <> '' and q ->> 'type' = 'link' and v !~* '^https?://[^\s/]+\.[^\s]+$' then raise exception 'Paste a full link for: %', q ->> 'label'; end if;
      if v <> '' and ((q ->> 'type' = 'yesno' and v not in ('Yes','No')) or (q ->> 'type' = 'one' and not opts ? v)) then
        raise exception 'This form was updated. Reload the page and check your answers.'; end if;
      a := case when v = '' then null else to_jsonb(v) end;
    end if;
    if a is null and coalesce((q ->> 'required')::boolean, false) then raise exception 'Please answer: %', q ->> 'label'; end if;
    res := res || jsonb_build_array(jsonb_build_object('type', q ->> 'type', 'label', q ->> 'label', 'a', a));
  end loop;

  if r.cv_mode = 'none' then ext := ''; end if;
  if ext = '' and r.cv_mode = 'required' then raise exception 'Attach your CV'; end if;
  if ext <> '' then
    if ext not in ('pdf','doc','docx','jpg','png') then raise exception 'The CV must be a PDF, Word document or photo'; end if;
    v_path := r.slug || '/' || gen_random_uuid() || '.' || ext;
  end if;

  n := nextval('public.job_application_seq');
  v_ref := 'APP-' || lpad(n::text, greatest(4, length(n::text)), '0');
  begin
    insert into public.job_applications (ref, role_id, full_name, email, phone, date_of_birth, location, qualification, course, school, years, current_job, answers, cv_path, cv_name)
    values (v_ref, r.id, f_name, f_mail, f_phone, v_dob, left(trim(p ->> 'location'), 150), left(trim(p ->> 'qualification'), 100), left(trim(coalesce(p ->> 'course', '')), 150),
            left(trim(coalesce(p ->> 'school', '')), 150), v_years::int, left(trim(coalesce(p ->> 'current_job', '')), 200), res, v_path, left(coalesce(p ->> 'cv_name', ''), 150));
  exception when unique_violation then raise exception 'An application with this email address has already been sent for this role';
  end;
  return jsonb_build_object('ref', v_ref, 'cv_path', v_path);
end $$;

-- A file is accepted only at the path given to an application whose CV has not arrived yet
create or replace function public.job_cv_expected(p_path text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.job_applications where cv_path = p_path and cv_at is null and created_at > now() - interval '7 days');
$$;
create or replace function public.job_cv_received(p_path text)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if exists (select 1 from storage.objects where bucket_id = 'job-cvs' and name = p_path) then
    update public.job_applications set cv_at = now() where cv_path = p_path and cv_at is null;
    return true;
  end if;
  return false;
end $$;

-- ---------- 4) What the recruiting team can do ----------
create or replace function public.review_job_application(p_id uuid, p_stage text default null, p_score integer default null, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare r public.job_applications; me text := public.my_display_name();
begin
  if not public.has_tool('recruitment') then raise exception 'You do not have access to this tool'; end if;
  select * into r from public.job_applications where id = p_id for update;
  if not found then raise exception 'This application no longer exists'; end if;
  if p_stage is not null and p_stage <> r.stage then
    update public.job_applications set stage = p_stage where id = p_id;
    insert into public.job_application_log (application_id, by_name, kind, body) values (p_id, me, 'change', 'Moved from ' || r.stage || ' to ' || p_stage);
  end if;
  if p_score is not null then update public.job_applications set score = nullif(p_score, 0) where id = p_id; end if;
  if trim(coalesce(p_note, '')) <> '' then
    insert into public.job_application_log (application_id, by_name, kind, body) values (p_id, me, 'note', left(trim(p_note), 3000));
  end if;
end $$;

-- Book an interview, or change one (id given). Booking moves a New or Shortlisted applicant to Interview.
create or replace function public.save_job_interview(p jsonb)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid := nullif(p ->> 'id', '')::uuid; i public.job_interviews; app public.job_applications; me text := public.my_display_name();
  t timestamptz := (p ->> 'starts_at')::timestamptz; w text;
begin
  if not public.has_tool('recruitment') then raise exception 'You do not have access to this tool'; end if;
  w := to_char(t at time zone 'Africa/Lagos', 'FMDD Mon YYYY, HH24:MI');
  if v_id is null then
    select * into app from public.job_applications where id = (p ->> 'application_id')::uuid for update;
    if not found then raise exception 'This application no longer exists'; end if;
    insert into public.job_interviews (application_id, starts_at, minutes, mode, place, interviewers, booked_by)
    values (app.id, t, (p ->> 'minutes')::int, p ->> 'mode', trim(coalesce(p ->> 'place', '')), trim(coalesce(p ->> 'interviewers', '')), me) returning id into v_id;
    insert into public.job_application_log (application_id, by_name, kind, body) values (app.id, me, 'change', 'Interview booked for ' || w);
    if app.stage in ('New','Shortlisted') then update public.job_applications set stage = 'Interview' where id = app.id; end if;
    return v_id;
  end if;
  select * into i from public.job_interviews where id = v_id for update;
  if not found then raise exception 'This interview no longer exists'; end if;
  update public.job_interviews set starts_at = t, minutes = (p ->> 'minutes')::int, mode = p ->> 'mode', place = trim(coalesce(p ->> 'place', '')),
    interviewers = trim(coalesce(p ->> 'interviewers', '')), status = p ->> 'status', feedback = trim(coalesce(p ->> 'feedback', '')), updated_at = now() where id = v_id;
  if t <> i.starts_at then
    insert into public.job_application_log (application_id, by_name, kind, body) values (i.application_id, me, 'change', 'Interview moved to ' || w); end if;
  if p ->> 'status' <> i.status then
    insert into public.job_application_log (application_id, by_name, kind, body) values (i.application_id, me, 'change', 'Interview of ' || w || ': ' || lower(p ->> 'status')); end if;
  return v_id;
end $$;

do $$ declare f text; begin
  foreach f in array array['open_jobs()','open_job(text)','submit_job_application(text,jsonb)','job_cv_expected(text)','job_cv_received(text)'] loop
    execute 'revoke all on function public.' || f || ' from public';
    execute 'grant execute on function public.' || f || ' to anon, authenticated';
  end loop;
  foreach f in array array['review_job_application(uuid,text,integer,text)','save_job_interview(jsonb)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

-- ---------- 5) CV storage: private, 2 MB a file ----------
do $$ begin
  if to_regclass('storage.buckets') is null then raise notice 'No storage here, CVs skipped'; return; end if;
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('job-cvs', 'job-cvs', false, 2097152, array['application/pdf','application/msword',
          'application/vnd.openxmlformats-officedocument.wordprocessingml.document','image/jpeg','image/png'])
  on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;
  drop policy if exists job_cvs_upload on storage.objects;
  drop policy if exists job_cvs_read   on storage.objects;
  drop policy if exists job_cvs_delete on storage.objects;
  create policy job_cvs_upload on storage.objects for insert to anon, authenticated with check (bucket_id = 'job-cvs' and public.job_cv_expected(name));
  create policy job_cvs_read   on storage.objects for select to authenticated using (bucket_id = 'job-cvs' and (select public.has_tool('recruitment')));
  create policy job_cvs_delete on storage.objects for delete to authenticated using (bucket_id = 'job-cvs' and (select public.is_admin()));
end $$;

-- ---------- 6) Live updates ----------
do $$ declare t text; begin
  foreach t in array array['job_roles','job_applications','job_interviews'] loop
    if not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- ---------- 7) The first roles ----------
insert into public.job_roles (slug, title, status, engagement, compensation, pay_note, overview, responsibilities, requirements, questions)
select 'solar-engineer', 'Solar Engineer', 'Open', 'Full-time, on-site', '₦400,000–₦500,000', 'Based on experience and skill level',
  'Lead solar installations and coordinate the engineering installers and logistics teams to deliver safe, high-quality projects on schedule.',
  array['Lead site assessments, installation planning, work schedules and resource allocation.',
        'Manage and supervise field engineers and installers throughout project execution.',
        'Coordinate equipment movement, site logistics and material readiness for each job.',
        'Oversee system installation, testing, commissioning and customer handover.',
        'Resolve site-level technical issues and enforce electrical safety and quality standards.',
        'Track project progress, manage site documentation and report delivery issues promptly.'],
  array['Degree/HND in Electrical/Electronics Engineering or a related discipline.',
        'Proven hands-on experience installing solar PV, inverters and lithium batteries.',
        'Experience leading installation teams and coordinating equipment logistics.',
        'Strong system-sizing, troubleshooting, electrical protection and safety knowledge.'],
  $q$[
    {"id":"installed","type":"many","required":true,"label":"Which of these have you installed yourself?","options":["Solar panels","Inverters","Lithium batteries","None of these yet"]},
    {"id":"largest","type":"one","required":true,"label":"What is the largest solar system you have worked on?","options":["None yet","Below 5 kVA","5 to 10 kVA","11 to 30 kVA","Above 30 kVA"]},
    {"id":"team","type":"one","required":true,"label":"What is the largest installation team you have led?","options":["I have not led a team","1 to 3 people","4 to 8 people","More than 8 people"]},
    {"id":"skills","type":"rating","required":true,"label":"Rate your skill level","options":["System sizing","Troubleshooting","Electrical protection","Site safety","Planning site logistics"]},
    {"id":"project","type":"long","required":true,"label":"Tell us about one solar installation you worked on: its size, what you did, and a problem you solved."},
    {"id":"start","type":"one","required":true,"label":"How soon can you start?","options":["Immediately","Within 2 weeks","Within 1 month","More than 1 month"]}
  ]$q$::jsonb
where not exists (select 1 from public.job_roles);

-- Second role: added once, and only if it is not there yet
insert into public.job_roles (slug, title, status, engagement, compensation, overview, responsibilities, requirements, cv_mode, questions)
select 'social-media-sales-executive', 'Social Media Sales Executive', 'Open', 'Part-time, hybrid', '₦200,000 + commission',
  'Generate and convert sales leads through engaging content, digital campaigns and direct interaction with prospective customers.',
  array['Create engaging social media content, including short videos, visuals and captions.',
        'Manage company pages, content calendars and digital marketing campaigns.',
        'Generate and follow up leads through social media, WhatsApp and online enquiries.',
        'Explain products clearly, qualify prospects and support conversion to sales.',
        'Work with the sales team on offers, customer stories and campaign messaging.',
        'Report on content performance, leads, enquiries and sales conversions.'],
  array['Proven experience in digital marketing and content creation is required.',
        'Ability to shoot/edit short-form video, write copy and create visual content.',
        'Experience with lead generation, social media ads and online selling.',
        'Good communication, follow-up and customer engagement skills.',
        'Experience in solar sales is a plus.'],
  'none', $q$[
    {"id":"video1","type":"link","required":true,"label":"Link to the best video you have made for social media"},
    {"id":"video2","type":"link","required":true,"label":"Link to a second video you made"},
    {"id":"video3","type":"link","required":true,"label":"Link to a third video you made"},
    {"id":"part","type":"long","required":true,"label":"For your best video, what did you do yourself, and what result did it bring (views, enquiries or sales)?"},
    {"id":"platforms","type":"many","required":true,"label":"Which of these have you managed for a business?","options":["Instagram","TikTok","Facebook","YouTube","LinkedIn","X","WhatsApp Business","None yet"]},
    {"id":"solar","type":"one","required":true,"label":"Have you sold solar products before?","options":["Yes, for 1 year or more","Yes, for less than 1 year","No, but I have sold other products","No, I am new to sales"]},
    {"id":"skills","type":"rating","required":true,"label":"Rate your skill level","options":["Shooting and editing short videos","Writing captions and sales messages","Designing graphics","Running paid ads","Following up leads"]},
    {"id":"reply","type":"long","required":true,"label":"A customer writes on WhatsApp: \"Your solar price is too high. I have seen a cheaper one.\" Write the reply you would send."},
    {"id":"hours","type":"one","required":true,"label":"This is a part-time role. How many hours a week can you give it?","options":["Below 10","10 to 20","21 to 30","More than 30"]},
    {"id":"start","type":"one","required":true,"label":"How soon can you start?","options":["Immediately","Within 2 weeks","Within 1 month","More than 1 month"]}
  ]$q$::jsonb
where not exists (select 1 from public.job_roles where slug = 'social-media-sales-executive');

-- Third role: added once, and only if it is not there yet
insert into public.job_roles (slug, title, status, engagement, compensation, overview, responsibilities, requirements, questions)
select 'sales-manager', 'Sales Manager', 'Open', 'Full-time, on-site in Lagos', '₦500,000 a month',
  'Kiru Energy is seeking an experienced, results-driven Sales Manager to lead field sales operations, grow customer acquisition, and expand our solar energy business across commercial markets in Lagos.',
  array['Recruit, train, supervise, and manage field sales executives.',
        'Develop and execute sales plans to achieve revenue and acquisition targets.',
        'Expand customer reach across commercial markets and new locations.',
        'Build relationships with market associations and business partners.',
        'Monitor team KPIs, sales pipelines, collections, and CRM reporting.'],
  array['Proven sales management experience with a strong record of meeting targets.',
        'Experience recruiting and leading field sales teams.',
        'Strong communication, negotiation, coaching, and leadership skills.',
        'Solar/renewable energy industry experience and technical knowledge are added advantages.'],
  $q$[
    {"id":"team","type":"one","required":true,"label":"What is the largest field sales team you have managed?","options":["I have not managed a team","1 to 5 people","6 to 15 people","More than 15 people"]},
    {"id":"hired","type":"one","required":true,"label":"How many salespeople have you recruited and trained yourself?","options":["None yet","1 to 5","6 to 15","More than 15"]},
    {"id":"result","type":"long","required":true,"label":"Tell us about your best sales result as a manager: the target, what your team achieved, and how you did it."},
    {"id":"markets","type":"many","required":true,"label":"Which of these have you sold to?","options":["Market traders and shop owners","Market associations","Offices and companies","Homes and estates","None of these yet"]},
    {"id":"solar","type":"one","required":true,"label":"Have you worked in solar or renewable energy before?","options":["Yes, for 1 year or more","Yes, for less than 1 year","No"]},
    {"id":"skills","type":"rating","required":true,"label":"Rate your skill level","options":["Recruiting and training salespeople","Planning sales and setting targets","Negotiating and closing sales","Collecting payments","CRM and sales reports","Solar product knowledge"]},
    {"id":"plan","type":"long","required":true,"label":"Halfway through the month, your team has reached only 30% of its target. What would you do in the next two weeks?"},
    {"id":"start","type":"one","required":true,"label":"How soon can you start?","options":["Immediately","Within 2 weeks","Within 1 month","More than 1 month"]}
  ]$q$::jsonb
where not exists (select 1 from public.job_roles where slug = 'sales-manager');

-- Check: the open roles and who can see applications
select 'Role: ' || title as item, status as detail from public.job_roles
union all
select 'Access: ' || u.email, 'Recruitment' from public.user_access a join auth.users u on u.id = a.user_id
 where a.tools @> '{recruitment}' or lower(u.email) = 'benokpala@ourkiru.com';
