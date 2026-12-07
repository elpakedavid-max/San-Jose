-- =====================================================================
-- San José · Estrellitas — base de datos (Supabase)
-- Pega este archivo entero en Supabase → SQL Editor → Run.
-- Se puede ejecutar más de una vez sin romper nada.
-- =====================================================================

-- ---------- Tablas ----------
create table if not exists public.profiles (
  id          uuid primary key references auth.users on delete cascade,
  nombre      text not null,
  apellidos   text not null,
  nac         date,
  tel         text,
  email       text,
  role        text not null check (role in ('entrenador','jugador','familiar','otro')),
  cargo       text,
  cat         text,
  pid         bigint,
  rel         text,
  dt          text,                    -- (sin uso: ya no se pide documento)
  img         boolean not null default false,  -- permiso de imagen
  avisos      boolean not null default true,
  hijo        text,                    -- nombre del hijo/a que indica la familia al registrarse
  approved    boolean not null default false,
  admin       boolean not null default false,  -- administrador del programa (valida altas)
  created_at  timestamptz not null default now()
);

create table if not exists public.players (
  id    bigint primary key,
  n     text not null,
  p     text not null check (p in ('POR','DEF','MED','DEL')),
  d     int check (d between 1 and 99),
  dem   text,
  pie   text,
  cual  text
);

create table if not exists public.matches (
  id      bigint primary key,
  rival   text not null,
  fecha   date not null,
  local   boolean not null default true,
  dur     int not null default 50,
  estado  text not null default 'prox' check (estado in ('prox','live','fin')),
  tit     bigint[] not null default '{}',
  ev      jsonb not null default '[]',
  acc     double precision not null default 0,
  run     bigint,
  video   text
);

create table if not exists public.ratings (   -- valoraciones: solo las ve el entrenador
  match_id  bigint references public.matches on delete cascade,
  player_id bigint references public.players on delete cascade,
  nota      int not null check (nota between 1 and 10),
  primary key (match_id, player_id)
);

create table if not exists public.trainings (
  id     bigint primary key,
  fecha  date not null,
  pr     bigint[] not null default '{}'
);

create table if not exists public.settings (
  key    text primary key,
  value  text
);

-- La tabla debe existir antes de crear sus triggers y activar Realtime.
create table if not exists public.media (
  id            bigint primary key,
  path          text not null,
  thumb         text,
  kind          text not null check (kind in ('foto','video')),
  match_id      bigint references public.matches on delete set null,
  caption       text,
  uploader      uuid default auth.uid() references auth.users on delete set null,
  uploader_name text,
  approved      boolean not null default false,   -- lo de las familias espera a que lo apruebe un administrador
  created_at    timestamptz not null default now()
);

-- ---------- Quién es quién ----------
create or replace function public.is_member() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and approved);
$$;

create or replace function public.is_staff() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and approved and (role = 'entrenador' or admin));
$$;

-- Todas las altas públicas esperan aprobación, también los entrenadores.
-- El primer administrador se configura desde el panel de Supabase, identificando
-- su perfil por el UUID de Authentication → Users (no por el email editable del perfil).
create or replace function public.profiles_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then          -- cambios hechos desde el panel de Supabase
    return new;
  end if;
  if tg_op = 'INSERT' then
    new.admin := false;
    -- La vinculación la establece el cuerpo técnico al aprobar el alta.
    new.pid := null;
    new.approved := false;
  elsif not public.is_staff() then
    new.approved := old.approved;
    new.role := old.role;
    new.admin := old.admin;
    new.pid := old.pid;
  end if;
  return new;
end $$;

drop trigger if exists profiles_guard on public.profiles;
create trigger profiles_guard before insert or update on public.profiles
  for each row execute function public.profiles_guard();

-- ---------- Seguridad (RLS) ----------
alter table public.profiles  enable row level security;
alter table public.players   enable row level security;
alter table public.matches   enable row level security;
alter table public.ratings   enable row level security;
alter table public.trainings enable row level security;
alter table public.settings  enable row level security;

drop policy if exists "perfil propio o entrenador ve" on public.profiles;
create policy "perfil propio o entrenador ve" on public.profiles
  for select using (id = auth.uid() or public.is_staff());
drop policy if exists "crear mi perfil" on public.profiles;
create policy "crear mi perfil" on public.profiles
  for insert with check (id = auth.uid());
drop policy if exists "editar perfil" on public.profiles;
create policy "editar perfil" on public.profiles
  for update using (id = auth.uid() or public.is_staff());
drop policy if exists "borrar perfil" on public.profiles;
create policy "borrar perfil" on public.profiles
  for delete using (id = auth.uid() or public.is_staff());

do $$
declare t text;
begin
  foreach t in array array['players','matches','trainings','settings'] loop
    execute format('drop policy if exists "miembros leen" on public.%I', t);
    execute format('create policy "miembros leen" on public.%I for select using (public.is_member())', t);
    execute format('drop policy if exists "entrenador escribe" on public.%I', t);
    execute format('create policy "entrenador escribe" on public.%I for all using (public.is_staff()) with check (public.is_staff())', t);
  end loop;
end $$;

drop policy if exists "solo entrenador" on public.ratings;
create policy "solo entrenador" on public.ratings
  for all using (public.is_staff()) with check (public.is_staff());

revoke all on all tables in schema public from anon;
grant select, insert, update, delete on all tables in schema public to authenticated;
revoke execute on function public.is_member(), public.is_staff(), public.profiles_guard() from public, anon;
revoke execute on function public.profiles_guard() from authenticated;
grant execute on function public.is_member(), public.is_staff() to authenticated;


-- ---------- Chat ----------
create table if not exists public.messages (
  id          bigint generated always as identity primary key,
  channel     text not null check (channel = 'grupo' or channel like 'dm:%'),  -- 'grupo' o 'dm:<uid>:<uid>' (privado entre dos usuarios)
  author      uuid default auth.uid() references auth.users on delete set null,
  author_name text,
  author_info text,
  body        text not null check (char_length(body) between 1 and 2000),
  created_at  timestamptz not null default now()
);
alter table public.messages add column if not exists audio text;
alter table public.messages add column if not exists dur int;
create index if not exists messages_channel_created on public.messages (channel, created_at desc);
alter table public.messages enable row level security;
create or replace function public.messages_guard() returns trigger
language plpgsql security definer set search_path = public as $$
declare p record;
begin
  select pr.nombre, pr.apellidos, pr.role, pr.cargo, pr.admin, pl.n as hijo
    into p from profiles pr left join players pl on pl.id = pr.pid where pr.id = auth.uid();
  new.author := auth.uid();
  new.created_at := now();
  new.author_name := coalesce(p.nombre,'') || coalesce(' ' || left(p.apellidos,1) || '.', '');
  new.author_info := case
    when p.role = 'entrenador' then coalesce(nullif(p.cargo,''), 'Entrenador')
    when p.role = 'familiar' and p.hijo is not null then 'Familia de ' || p.hijo
    when p.role = 'jugador' then 'Jugador'
    when p.admin then 'Administración'
    else coalesce(nullif(p.cargo,''), 'Club') end;
  return new;
end $$;
drop trigger if exists messages_guard on public.messages;
create trigger messages_guard before insert on public.messages for each row execute function public.messages_guard();
revoke execute on function public.messages_guard() from public, anon, authenticated;
-- Privados uno a uno: canal 'dm:<uid menor>:<uid mayor>' (orden de texto "C").
-- Los canales antiguos 'dm:<uid de la familia>' (buzón compartido del cuerpo técnico) quedan de solo lectura.
-- Las cuentas de jugador solo pueden hablar en privado con el cuerpo técnico, y los administradores
-- pueden leer esas conversaciones (son menores).
create or replace function public.dm_allowed(other uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select other is not null and other <> auth.uid() and public.is_member()
    and exists (select 1 from profiles o where o.id = other and o.approved)
    and (
      public.is_staff()
      or exists (select 1 from profiles o where o.id = other and (o.role = 'entrenador' or o.admin))
      or (coalesce((select role from profiles where id = auth.uid()), '') <> 'jugador'
          and coalesce((select role from profiles where id = other), '') <> 'jugador')
    );
$$;
revoke execute on function public.dm_allowed(uuid) from public, anon;
grant execute on function public.dm_allowed(uuid) to authenticated;

create or replace function public.dm_targets()
returns table (id uuid, staff boolean)
language sql stable security definer set search_path = public as $$
  select pr.id, (pr.role = 'entrenador' or pr.admin)
  from profiles pr where pr.approved and public.dm_allowed(pr.id);
$$;
revoke execute on function public.dm_targets() from public, anon;
grant execute on function public.dm_targets() to authenticated;

create or replace function public.dm_party(ch text) returns boolean
language sql stable security definer set search_path = public as $$
  select ch ~ '^dm:[0-9a-f-]{36}:[0-9a-f-]{36}$'
    and (split_part(ch, ':', 2) = auth.uid()::text or split_part(ch, ':', 3) = auth.uid()::text);
$$;
create or replace function public.dm_minor_oversight(ch text) returns boolean
language sql stable security definer set search_path = public as $$
  select ch ~ '^dm:[0-9a-f-]{36}:[0-9a-f-]{36}$'
    and exists (select 1 from profiles where id = auth.uid() and admin and approved)
    and exists (select 1 from profiles j where j.role = 'jugador'
                and j.id::text in (split_part(ch, ':', 2), split_part(ch, ':', 3)));
$$;
revoke execute on function public.dm_party(text), public.dm_minor_oversight(text) from public, anon;
grant execute on function public.dm_party(text), public.dm_minor_oversight(text) to authenticated;

drop policy if exists "leer chat" on public.messages;
create policy "leer chat" on public.messages for select using (
  public.is_member() and (
    channel = 'grupo'
    or channel = 'dm:' || auth.uid()::text                              -- buzón antiguo propio
    or (public.is_staff() and channel ~ '^dm:[0-9a-f-]{36}$')           -- buzones antiguos
    or public.dm_party(channel)
    or public.dm_minor_oversight(channel)));
drop policy if exists "escribir chat" on public.messages;
create policy "escribir chat" on public.messages for insert with check (
  public.is_member() and (
    channel = 'grupo'
    or (public.dm_party(channel)
        and split_part(channel, ':', 2) < split_part(channel, ':', 3) collate "C"
        and public.dm_allowed((case when split_part(channel, ':', 2) = auth.uid()::text
                                    then split_part(channel, ':', 3) else split_part(channel, ':', 2) end)::uuid))));
drop policy if exists "borrar chat" on public.messages;
create policy "borrar chat" on public.messages for delete using (author = auth.uid() or public.is_staff());
grant select, insert, delete on public.messages to authenticated;
revoke all on public.messages from anon;

-- ---------- Fotos de perfil ----------
alter table public.players add column if not exists photo text;
alter table public.profiles add column if not exists avatar text;
create or replace function public.member_cards()
returns table (id uuid, name text, info text, avatar text)
language sql stable security definer set search_path = public as $$
  select pr.id, pr.nombre || coalesce(' ' || left(pr.apellidos,1) || '.', ''),
         case when pr.role = 'entrenador' then coalesce(nullif(pr.cargo,''),'Entrenador')
              when pr.role = 'familiar' and pl.n is not null then 'Familia de ' || pl.n
              when pr.role = 'jugador' then 'Jugador'
              else coalesce(nullif(pr.cargo,''),'Club') end,
         pr.avatar
  from profiles pr left join players pl on pl.id = pr.pid
  where pr.approved and public.is_member();
$$;
revoke execute on function public.member_cards() from public, anon;
grant execute on function public.member_cards() to authenticated;

-- ---------- Registro de actividad (solo administradores) ----------
create table if not exists public.audit_log (
  id bigint generated always as identity primary key, at timestamptz not null default now(),
  actor uuid, actor_name text, tbl text not null, action text not null, rec text, old jsonb, new jsonb);
create index if not exists audit_log_at on public.audit_log (at desc);
alter table public.audit_log enable row level security;
drop policy if exists "solo administradores leen el registro" on public.audit_log;
create policy "solo administradores leen el registro" on public.audit_log for select using (public.is_staff());
revoke all on public.audit_log from anon, authenticated;
grant select on public.audit_log to authenticated;
create or replace function public.audit_trg() returns trigger
language plpgsql security definer set search_path = public as $$
declare who text; o jsonb; n jsonb; r text;
begin
  if tg_op <> 'INSERT' then o := to_jsonb(old); end if;
  if tg_op <> 'DELETE' then n := to_jsonb(new); end if;
  if tg_op = 'UPDATE' and o = n then return new; end if;
  if tg_table_name = 'matches' and tg_op = 'UPDATE' and (o - 'acc' - 'run') = (n - 'acc' - 'run') then return new; end if;
  select nombre || ' ' || coalesce(apellidos,'') into who from profiles where id = auth.uid();
  r := coalesce(n->>'id', o->>'id', n->>'key', o->>'key', (n->>'match_id') || ':' || (n->>'player_id'), (o->>'match_id') || ':' || (o->>'player_id'));
  insert into audit_log (actor, actor_name, tbl, action, rec, old, new)
  values (auth.uid(), coalesce(who, case when auth.uid() is null then 'Panel de Supabase' else 'Usuario' end), tg_table_name, tg_op, r, o, n);
  return coalesce(new, old);
end $$;
revoke execute on function public.audit_trg() from public, anon, authenticated;
do $$ declare t text; begin
  foreach t in array array['players','matches','trainings','settings','media','profiles','ratings'] loop
    execute format('drop trigger if exists audit on public.%I', t);
    execute format('create trigger audit after insert or update or delete on public.%I for each row execute function public.audit_trg()', t);
  end loop; end $$;
drop trigger if exists audit on public.messages;
create trigger audit after delete on public.messages for each row execute function public.audit_trg();
create or replace function public.last_access()
returns table (id uuid, last_sign_in_at timestamptz, created_at timestamptz)
language sql stable security definer set search_path = public, auth as $$
  select u.id, u.last_sign_in_at, u.created_at from auth.users u where public.is_staff();
$$;
revoke execute on function public.last_access() from public, anon;
grant execute on function public.last_access() to authenticated;

-- ---------- Tiempo real (marcador en directo) ----------
do $$
declare t text;
begin
  foreach t in array array['profiles','players','matches','ratings','trainings','settings','media','messages'] loop
    if not exists (select 1 from pg_publication_tables
                   where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = t) then
      execute format('alter publication supabase_realtime add table public.%I', t);
    end if;
  end loop;
end $$;

-- ---------- Fotos y vídeos ----------
alter table public.media enable row level security;

create or replace function public.media_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.uploader := auth.uid();
    new.approved := public.is_staff();
    new.created_at := now();
  elsif not public.is_staff() then
    new.approved := old.approved;
    new.uploader := old.uploader;
    -- Sustituir contenido publicado exige otra revisión del cuerpo técnico.
    if row(new.path, new.thumb, new.kind, new.caption, new.match_id, new.season)
       is distinct from row(old.path, old.thumb, old.kind, old.caption, old.match_id, old.season) then
      new.approved := false;
    end if;
  end if;
  return new;
end $$;
drop trigger if exists media_guard on public.media;
create trigger media_guard before insert or update on public.media
  for each row execute function public.media_guard();

drop policy if exists "ver media" on public.media;
create policy "ver media" on public.media for select
  using (public.is_staff() or (public.is_member() and (approved or uploader = auth.uid())));
drop policy if exists "subir media" on public.media;
create policy "subir media" on public.media for insert with check (public.is_member());
drop policy if exists "editar media" on public.media;
create policy "editar media" on public.media for update using (public.is_staff() or uploader = auth.uid());
drop policy if exists "borrar media" on public.media;
create policy "borrar media" on public.media for delete using (public.is_staff() or uploader = auth.uid());
grant select, insert, update, delete on public.media to authenticated;
revoke all on public.media from anon;
revoke execute on function public.media_guard() from public, anon, authenticated;

-- Almacenamiento privado (máx. 50 MB por archivo: límite del plan gratis)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('media', 'media', false, 52428800, array['image/*','video/*','audio/*'])
on conflict (id) do update set public = false, file_size_limit = 52428800, allowed_mime_types = array['image/*','video/*','audio/*'];
drop policy if exists "sj media leer" on storage.objects;
create policy "sj media leer" on storage.objects for select to authenticated
  using (bucket_id = 'media' and public.is_member() and (
    public.is_staff()
    or owner_id = auth.uid()::text
    -- Estas consultas respetan el RLS de media y messages: aprobación y canal.
    -- La carpeta debe coincidir con quien subió el archivo para que una referencia
    -- inventada no permita publicar o escuchar archivos privados de otra persona.
    or exists (select 1 from public.media m
      where (m.path = objects.name or m.thumb = objects.name)
        and starts_with(objects.name, m.uploader::text || '/'))
    or exists (select 1 from public.messages m
      where m.audio = objects.name and starts_with(objects.name, m.author::text || '/'))
    -- Fotos visibles en las fichas del equipo, sin exponer otros archivos.
    or exists (select 1 from public.players p where p.photo = objects.name)
    or exists (select 1 from public.member_cards() c
      where c.avatar = objects.name and starts_with(objects.name, c.id::text || '/'))
    or exists (select 1 from public.settings s
      where s.key = 'staff'
        and s.value::jsonb @> jsonb_build_array(jsonb_build_object('f', objects.name)))
  ));
drop policy if exists "sj media subir" on storage.objects;
create policy "sj media subir" on storage.objects for insert to authenticated
  with check (bucket_id = 'media' and public.is_member() and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "sj media borrar" on storage.objects;
create policy "sj media borrar" on storage.objects for delete to authenticated
  using (bucket_id = 'media' and (public.is_staff() or owner_id = auth.uid()::text));

-- ---------- Temporadas ----------
alter table public.matches   add column if not exists season text;
alter table public.matches   add column if not exists stream text;  -- enlace a la retransmisión (YouTube, etc.)
alter table public.trainings add column if not exists season text;
alter table public.media     add column if not exists season text;
alter table public.players   add column if not exists seasons text[] not null default '{}';
insert into public.settings (key, value) values ('seasons', '["2026/27"]'), ('season', '2026/27')
on conflict (key) do nothing;

-- ---------- Plantilla inicial · Estrellitas ----------
insert into public.players (id, n, p, dem, pie, cual, seasons) values
  (1,  'Raúl',           'POR', 'Portero',                                'Diestro', null, array['2026/27']),
  (2,  'Gonzalo',        'DEF', 'Lateral izquierdo',                      'Zurdo',   'Rápido y con buena pegada.', array['2026/27']),
  (3,  'Lucas',          'DEF', 'Central',                                'Diestro', 'Muy regular y con buena pegada de balón.', array['2026/27']),
  (4,  'Adri',           'MED', 'Banda derecha',                          'Diestro', 'Rápido y muy escurridizo.', array['2026/27']),
  (5,  'Tadeuz',         'MED', 'Mediocentro',                            'Diestro', 'Muy técnico, buena pegada al balón, goleador y luchador.', array['2026/27']),
  (6,  'Nico',           'DEL', 'Delantero',                              'Diestro', 'Aguanta muy bien el balón, buen pase y buena pegada. Goleador.', array['2026/27']),
  (7,  'Guille',         'DEL', 'Banda y delantero',                      'Diestro', 'Rápido y con buena conducción del balón.', array['2026/27']),
  (8,  'Gonzalo Sancho', 'DEL', 'Delantero',                              'Diestro', 'Rápido y luchador.', array['2026/27']),
  (9,  'Vitorio',        'MED', 'Centro del campo y delantero',           'Diestro', 'Luchador y con buena conducción del balón.', array['2026/27']),
  (10, 'Elías',          'DEL', 'Delantero',                              'Diestro', 'Alto y rápido.', array['2026/27']),
  (11, 'Blake',          'DEF', 'Defensa',                                'Diestro', 'Muy luchador y rápido.', array['2026/27']),
  (12, 'Ale',            'DEF', 'Defensa',                                'Diestro', 'Muy rápido, mete mucho la pierna y va bien al choque.', array['2026/27']),
  (13, 'Christofer',     'MED', 'Interior por banda izquierda o derecha', 'Diestro', 'Muy rápido conduciendo la pelota.', array['2026/27']),
  (14, 'Enrico',         'DEL', 'Delantero',                              'Diestro', 'Muy habilidoso y rápido.', array['2026/27'])
on conflict (id) do nothing;

-- ---------- Las familias ponen la foto de su hijo/a ----------
-- Solo puede cambiar la foto del jugador al que está vinculada (profiles.pid),
-- con un archivo subido a su propia carpeta. El resto de datos del jugador sigue
-- siendo solo del cuerpo técnico. Devuelve la foto anterior.
create or replace function public.set_child_photo(p_player bigint, p_path text)
returns text language plpgsql security definer set search_path = public as $$
declare old text;
begin
  if not exists (select 1 from profiles where id = auth.uid() and approved and pid = p_player) then
    raise exception 'Solo puedes cambiar la foto de tu hijo/a';
  end if;
  if p_path is not null and p_path not like auth.uid()::text || '/%' then
    raise exception 'Archivo no válido';
  end if;
  select photo into old from players where id = p_player;
  update players set photo = p_path where id = p_player;
  return old;
end $$;
revoke execute on function public.set_child_photo(bigint, text) from public, anon;
grant execute on function public.set_child_photo(bigint, text) to authenticated;



-- ---------- Registro de uso (qué ven y hacen los usuarios) ----------
-- Cada usuario aprobado solo puede añadir filas suyas; solo los administradores las leen.
-- Se guardan 180 días: el panel de administración borra lo más antiguo al abrirse.
create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from profiles where id = auth.uid() and approved and admin);
$$;
revoke execute on function public.is_admin() from public, anon;
grant execute on function public.is_admin() to authenticated;

create table if not exists public.activity (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  uid uuid not null default auth.uid(),
  kind text not null check (kind in ('sesion','pantalla','partido','jugador','foto','video','video_partido','descarga','subida','mensaje','directo')),
  ref text check (char_length(ref) <= 80),
  info text check (char_length(info) <= 120));
create index if not exists activity_at on public.activity (at desc);
create index if not exists activity_uid_at on public.activity (uid, at desc);
alter table public.activity enable row level security;
revoke all on public.activity from anon, authenticated;
grant insert, select on public.activity to authenticated;
drop policy if exists "cada uno anota lo suyo" on public.activity;
create policy "cada uno anota lo suyo" on public.activity for insert to authenticated
  with check (uid = auth.uid() and public.is_member());
drop policy if exists "solo administradores leen el uso" on public.activity;
create policy "solo administradores leen el uso" on public.activity for select to authenticated
  using (public.is_admin());
create or replace function public.activity_guard() returns trigger
language plpgsql security definer set search_path = public as $$
begin new.at := now(); new.uid := auth.uid(); return new; end $$;
revoke execute on function public.activity_guard() from public, anon, authenticated;
drop trigger if exists activity_guard on public.activity;
create trigger activity_guard before insert on public.activity for each row execute function public.activity_guard();
create or replace function public.activity_purge() returns integer
language plpgsql security definer set search_path = public as $$
declare n integer;
begin
  if not public.is_admin() then return 0; end if;
  delete from activity where at < now() - interval '180 days';
  get diagnostics n = row_count; return n;
end $$;
revoke execute on function public.activity_purge() from public, anon;
grant execute on function public.activity_purge() to authenticated;
