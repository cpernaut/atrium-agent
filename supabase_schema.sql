-- Run in the Supabase SQL Editor (SQL Editor → New query → Run).
-- Tables + row-level security used by app.py (chat history, obras tracker and
-- presupuesto y gastos).
-- Safe to re-run: every statement is idempotent.

create table if not exists public.mensajes (
    id         bigint generated always as identity primary key,
    user_id    uuid not null references auth.users (id) default auth.uid(),
    thread_id  text not null,
    rol        text not null check (rol in ('user', 'assistant')),
    contenido  text not null,
    created_at timestamptz not null default now()
);

create index if not exists mensajes_user_created_idx
    on public.mensajes (user_id, created_at);

alter table public.mensajes enable row level security;

drop policy if exists "mensajes: select own" on public.mensajes;
create policy "mensajes: select own" on public.mensajes
    for select using (auth.uid() = user_id);

drop policy if exists "mensajes: insert own" on public.mensajes;
create policy "mensajes: insert own" on public.mensajes
    for insert with check (auth.uid() = user_id);



-- --------------------------------------------------------------------------- --
-- MT-01 · Multiempresa (#58), base. Va antes que todo lo demás porque obras,
-- rubros y proveedores pertenecen a una empresa, y cada usuario ve solo la suya.
-- --------------------------------------------------------------------------- --

create table if not exists public.empresas (
    id          bigint generated always as identity primary key,
    nombre      text not null check (char_length(btrim(nombre)) between 2 and 120),
    cupo        int  not null default 5 check (cupo between 1 and 100),
    suspendida  boolean not null default false,
    creado_por  uuid references auth.users (id) default auth.uid(),
    created_at  timestamptz not null default now()
);
create unique index if not exists empresas_nombre_unico
    on public.empresas (pg_catalog.lower(pg_catalog.btrim(nombre)));

-- Super administradores de la plataforma: se cargan solo por SQL (D3); la app
-- nunca escribe esta tabla y nadie la lee desde afuera.
create table if not exists public.super_admins (
    user_id    uuid primary key references auth.users (id) on delete cascade,
    created_at timestamptz not null default now()
);

-- Un usuario pertenece a una sola empresa (D1).
create table if not exists public.miembros (
    user_id        uuid primary key references auth.users (id) on delete cascade,
    empresa_id     bigint not null references public.empresas (id),
    rol            text not null default 'usuario' check (rol in ('admin', 'usuario')),
    activo         boolean not null default true,
    ultimo_ingreso timestamptz,
    creado_por     uuid references auth.users (id) default auth.uid(),
    created_at     timestamptz not null default now()
);
create index if not exists miembros_empresa_idx on public.miembros (empresa_id);

-- Qué empresa está mirando cada super administrador (D2: lee todas).
create table if not exists public.super_admin_vista (
    user_id    uuid primary key references auth.users (id) on delete cascade,
    empresa_id bigint not null references public.empresas (id) on delete cascade
);

alter table public.empresas          enable row level security;
alter table public.super_admins      enable row level security;
alter table public.miembros          enable row level security;
alter table public.super_admin_vista enable row level security;

create or replace function public.es_super_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    -- Solo mientras siga activo en una empresa no suspendida (MT-CA-9).
    select exists (select 1 from public.super_admins s
                     join public.miembros m on m.user_id = s.user_id
                     join public.empresas e on e.id = m.empresa_id
                    where s.user_id = (select auth.uid()) and m.activo and not e.suspendida)
$$;

-- La empresa del usuario logueado: solo si está activo y su empresa no está
-- suspendida. Sin empresa no se ve ni se escribe nada.
create or replace function public.mi_empresa()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
    select m.empresa_id
      from public.miembros m join public.empresas e on e.id = m.empresa_id
     where m.user_id = (select auth.uid()) and m.activo and not e.suspendida
$$;

-- La empresa cuyos datos se muestran: la propia, o la que eligió el super
-- administrador para mirar (en modo lectura).
create or replace function public.empresa_visible()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
    -- La vista elegida vale solo mientras el super administrador siga activo en
    -- una empresa no suspendida: desactivado, no ve nada (como cualquiera).
    select case when public.mi_empresa() is null then null else coalesce(
        (select v.empresa_id from public.super_admin_vista v
          where v.user_id = (select auth.uid()) and public.es_super_admin()),
        public.mi_empresa()) end
$$;

-- Se puede escribir solo en la propia empresa y mientras se la está mirando.
create or replace function public.puede_escribir(empresa bigint)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select empresa is not null and empresa = public.mi_empresa()
       and public.empresa_visible() = public.mi_empresa()
$$;

-- Valor por defecto de empresa_id: la del usuario. Sin login (este archivo, una
-- migración) va a la primera empresa, Atrium Studio, dueña de los datos previos.
create or replace function public.empresa_por_defecto()
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce(public.mi_empresa(),
                    case when (select auth.uid()) is null
                         then (select min(id) from public.empresas) end)
$$;

revoke execute on function public.es_super_admin(), public.mi_empresa(), public.empresa_visible(),
    public.puede_escribir(bigint), public.empresa_por_defecto() from public, anon;
grant execute on function public.es_super_admin(), public.mi_empresa(), public.empresa_visible(),
    public.puede_escribir(bigint), public.empresa_por_defecto() to authenticated, service_role;

-- Los datos que ya existían son de Atrium Studio (MT-H1).
insert into public.empresas (nombre, cupo)
select 'Atrium Studio', 10 where not exists (select 1 from public.empresas);

drop policy if exists "empresas: la propia o todas (super admin)" on public.empresas;
create policy "empresas: la propia o todas (super admin)" on public.empresas
    for select to authenticated using (id = public.mi_empresa() or public.es_super_admin());
drop policy if exists "miembros: el propio o todos (super admin)" on public.miembros;
create policy "miembros: el propio o todos (super admin)" on public.miembros
    for select to authenticated using (user_id = (select auth.uid()) or public.es_super_admin());
revoke all on public.super_admins, public.super_admin_vista from anon, authenticated;
-- Solo lectura (RLS); TRUNCATE no pasa por RLS, así que se revoca todo.
revoke all on public.empresas, public.miembros from anon, authenticated;
grant select on public.empresas, public.miembros to authenticated;

-- Los rubros con los que arranca cada empresa (los 18 de siempre).
create or replace function public.rubros_iniciales()
returns table (nombre text, orden int)
language sql
immutable
set search_path = ''
as $$
    values ('Trabajos preliminares', 10), ('Movimiento de suelo', 20), ('Fundaciones', 30),
           ('Estructura', 40), ('Steel frame', 50), ('Mampostería', 60), ('Cubierta', 70),
           ('Instalación sanitaria', 80), ('Instalación eléctrica', 90),
           ('Instalación de gas', 100), ('Revoques', 110), ('Contrapisos y carpetas', 120),
           ('Pisos y revestimientos', 130), ('Carpinterías', 140), ('Pintura', 150),
           ('Honorarios y trámites', 160), ('Limpieza final', 170), ('Otros', 999)
$$;

-- --------------------------------------------------------------------------- --
-- Tracker de obras (tablas `obras` + `bitacora`).
-- Cada obra es de una empresa (MT-01); la bitácora, de la empresa de su obra.
-- Importante: en Authentication → Sign In / Providers, desactivar
-- "Allow new users to sign up": solo se entra por invitación.
-- --------------------------------------------------------------------------- --

create table if not exists public.obras (
    id                 bigint generated always as identity primary key,
    nombre             text not null,
    cliente            text,
    direccion          text,
    municipio          text,
    tipo               text,
    estado             text not null default 'Planificación',
    responsable        text,
    fecha_inicio       date,
    fecha_fin_estimada date,
    presupuesto        numeric(14, 2),
    moneda             text not null default 'ARS' check (moneda in ('ARS', 'USD')),
    avance             int  not null default 0 check (avance between 0 and 100),
    creado_por         uuid references auth.users (id) default auth.uid(),
    created_at         timestamptz not null default now()
);

alter table public.obras add column if not exists empresa_id bigint
    references public.empresas (id) default public.empresa_por_defecto();
update public.obras set empresa_id = (select min(id) from public.empresas) where empresa_id is null;
alter table public.obras alter column empresa_id set default public.empresa_por_defecto();
alter table public.obras alter column empresa_id set not null;
create index if not exists obras_empresa_idx on public.obras (empresa_id);

-- Si la obra es visible / editable para el usuario (para las tablas hijas).
create or replace function public.obra_visible(obra bigint)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (select 1 from public.obras o
                    where o.id = obra and o.empresa_id = public.empresa_visible())
$$;
create or replace function public.obra_editable(obra bigint)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select public.puede_escribir((select o.empresa_id from public.obras o where o.id = obra))
$$;
revoke execute on function public.obra_visible(bigint), public.obra_editable(bigint)
    from public, anon;
grant execute on function public.obra_visible(bigint), public.obra_editable(bigint)
    to authenticated, service_role;

create table if not exists public.bitacora (
    id         bigint generated always as identity primary key,
    obra_id    bigint not null references public.obras (id) on delete cascade,
    fecha      date not null default current_date,
    autor      text,
    nota       text not null,
    creado_por uuid references auth.users (id) default auth.uid(),
    created_at timestamptz not null default now()
);

create index if not exists bitacora_obra_fecha_idx
    on public.bitacora (obra_id, fecha desc);

alter table public.obras    enable row level security;
alter table public.bitacora enable row level security;

drop policy if exists "obras: equipo lee" on public.obras;
create policy "obras: equipo lee" on public.obras
    for select to authenticated using (empresa_id = public.empresa_visible());

drop policy if exists "obras: equipo crea" on public.obras;
create policy "obras: equipo crea" on public.obras
    for insert to authenticated with check (public.puede_escribir(empresa_id));

drop policy if exists "obras: equipo edita" on public.obras;
create policy "obras: equipo edita" on public.obras
    for update to authenticated
    using (public.puede_escribir(empresa_id)) with check (public.puede_escribir(empresa_id));

drop policy if exists "bitacora: equipo lee" on public.bitacora;
create policy "bitacora: equipo lee" on public.bitacora
    for select to authenticated using (public.obra_visible(obra_id));

drop policy if exists "bitacora: equipo crea" on public.bitacora;
create policy "bitacora: equipo crea" on public.bitacora
    for insert to authenticated with check (public.obra_editable(obra_id));


-- --------------------------------------------------------------------------- --
-- F-03 · Presupuesto y gastos (tablas `rubros`, `presupuesto_items`, `gastos`).
-- Compartidas por el equipo. Sin DELETE: los gastos e ítems se anulan y los
-- rubros se desactivan. Las reglas de datos se validan también acá, no solo en
-- la app.
-- --------------------------------------------------------------------------- --

create table if not exists public.rubros (
    id         bigint generated always as identity primary key,
    nombre     text not null check (char_length(btrim(nombre)) between 2 and 60),
    orden      int  not null default 1000 check (orden >= 0),
    activo     boolean not null default true,
    creado_por uuid references auth.users (id) default auth.uid(),
    created_at timestamptz not null default now()
);

-- Un rubro por nombre, sin importar mayúsculas, tildes ni espacios de más
-- («Mampostería» = «mamposteria» = «MAMPOSTERÍA  »). Misma regla que
-- finanzas.normalizar en la app, pero acá vale también ante cargas simultáneas.
create or replace function public.rubro_clave(nombre text)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
    select pg_catalog.translate(
        pg_catalog.regexp_replace(pg_catalog.lower(pg_catalog.btrim(nombre)), '\s+', ' ', 'g'),
        'áàäâãåéèëêíìïîóòöôõúùüûýÿçñ',
        'aaaaaaeeeeiiiiooooouuuuyycn'
    )
$$;
revoke execute on function public.rubro_clave(text) from public, anon;
grant execute on function public.rubro_clave(text) to authenticated, service_role;

-- Cada empresa tiene su lista de rubros (MT-01 D6).
alter table public.rubros add column if not exists empresa_id bigint
    references public.empresas (id) default public.empresa_por_defecto();
update public.rubros set empresa_id = (select min(id) from public.empresas) where empresa_id is null;
alter table public.rubros alter column empresa_id set default public.empresa_por_defecto();
alter table public.rubros alter column empresa_id set not null;

drop index if exists public.rubros_nombre_unico;
drop index if exists public.rubros_nombre_clave_unico;
create unique index if not exists rubros_empresa_nombre_unico
    on public.rubros (empresa_id, public.rubro_clave(nombre));

-- Precarga de Atrium Studio. Si un rubro ya existe (con cualquier mayúscula) no
-- se duplica. Las empresas nuevas reciben la suya al darlas de alta.
insert into public.rubros (nombre, orden)
select nombre, orden from public.rubros_iniciales()
on conflict do nothing;

create or replace function public.empresa_sembrar_rubros()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into public.rubros (empresa_id, nombre, orden)
    select new.id, r.nombre, r.orden from public.rubros_iniciales() r
    on conflict do nothing;
    return new;
end;
$$;
revoke execute on function public.empresa_sembrar_rubros() from public, anon, authenticated;
drop trigger if exists empresas_sembrar_rubros on public.empresas;
create trigger empresas_sembrar_rubros
    after insert on public.empresas
    for each row execute function public.empresa_sembrar_rubros();

create table if not exists public.presupuesto_items (
    id                 bigint generated always as identity primary key,
    obra_id            bigint not null references public.obras (id) on delete cascade,
    rubro_id           bigint not null references public.rubros (id),
    descripcion        text check (descripcion is null or char_length(descripcion) <= 200),
    monto              numeric(14, 2) not null check (monto >= 0),
    moneda             text not null check (moneda in ('ARS', 'USD')),
    fecha              date not null default current_date,
    tipo_cambio        numeric(12, 4) check (tipo_cambio is null or tipo_cambio > 0),
    tipo_cambio_origen text check (tipo_cambio_origen in ('auto', 'manual')),
    anulado            boolean not null default false,
    creado_por         uuid references auth.users (id) default auth.uid(),
    created_at         timestamptz not null default now(),
    constraint presupuesto_tc_con_origen
        check ((tipo_cambio is null) = (tipo_cambio_origen is null))
);

create table if not exists public.gastos (
    id                 bigint generated always as identity primary key,
    obra_id            bigint not null references public.obras (id) on delete cascade,
    fecha              date not null,
    rubro_id           bigint not null references public.rubros (id),
    descripcion        text not null
                       check (char_length(btrim(descripcion)) between 1 and 200),
    proveedor          text check (proveedor is null or char_length(proveedor) <= 120),
    monto              numeric(14, 2) not null check (monto > 0),
    moneda             text not null check (moneda in ('ARS', 'USD')),
    tipo_cambio        numeric(12, 4) check (tipo_cambio is null or tipo_cambio > 0),
    tipo_cambio_origen text check (tipo_cambio_origen in ('auto', 'manual')),
    anulado            boolean not null default false,
    creado_por         uuid references auth.users (id) default auth.uid(),
    created_at         timestamptz not null default now(),
    constraint gastos_tc_con_origen
        check ((tipo_cambio is null) = (tipo_cambio_origen is null))
);

-- Fechas en hora argentina: la base corre en UTC y, entre las 21:00 y las 24:00,
-- current_date ya sería «mañana». Como alter, para que valga también en tablas
-- que ya existían cuando se vuelve a correr este archivo.
alter table public.gastos
    alter column fecha set default (now() at time zone 'America/Argentina/Buenos_Aires')::date;
alter table public.gastos drop constraint if exists gastos_fecha_check;
alter table public.gastos drop constraint if exists gastos_fecha_no_futura;
alter table public.gastos add constraint gastos_fecha_no_futura
    check (fecha <= (now() at time zone 'America/Argentina/Buenos_Aires')::date);
alter table public.presupuesto_items
    alter column fecha set default (now() at time zone 'America/Argentina/Buenos_Aires')::date;
alter table public.bitacora
    alter column fecha set default (now() at time zone 'America/Argentina/Buenos_Aires')::date;

create index if not exists presupuesto_items_obra_idx on public.presupuesto_items (obra_id);

-- --------------------------------------------------------------------------- --
-- #35 · Gastos por ítem del presupuesto (F-03 R11 a R16)
-- --------------------------------------------------------------------------- --

-- Un ítem puede valer 0: se listan los ítems y los montos se cargan después (D9).
-- Los gastos siguen exigiendo monto > 0.
alter table public.presupuesto_items drop constraint if exists presupuesto_items_monto_check;
alter table public.presupuesto_items add constraint presupuesto_items_monto_check
    check (monto >= 0);

-- «Imprevistos»: el ítem al que van los gastos que no tienen otro (R12).
-- Como mucho uno vigente por obra.
alter table public.presupuesto_items
    add column if not exists es_imprevistos boolean not null default false;
create unique index if not exists presupuesto_items_un_imprevistos
    on public.presupuesto_items (obra_id) where es_imprevistos and not anulado;

-- Todo gasto pertenece a un ítem (R11). La obra y el rubro del gasto los pone la
-- base a partir del ítem, así nunca quedan inconsistentes.
alter table public.gastos
    add column if not exists presupuesto_item_id bigint references public.presupuesto_items (id);
-- Gastos cargados antes de #35 (sin ítem): van a un ítem vigente de su misma obra
-- y rubro; si no hay, a un ítem nuevo «Gastos anteriores» en 0, así conservan el
-- rubro. Solo toca gastos sin ítem: correrlo de nuevo no cambia nada.
insert into public.presupuesto_items (obra_id, rubro_id, descripcion, monto, moneda)
select distinct g.obra_id, g.rubro_id, 'Gastos anteriores', 0, o.moneda
  from public.gastos g join public.obras o on o.id = g.obra_id
 where g.presupuesto_item_id is null
   and not exists (
        select 1 from public.presupuesto_items i
         where i.obra_id = g.obra_id and i.rubro_id = g.rubro_id and not i.anulado);
update public.gastos g
   set presupuesto_item_id = (
        select min(i.id) from public.presupuesto_items i
         where i.obra_id = g.obra_id and i.rubro_id = g.rubro_id and not i.anulado)
 where g.presupuesto_item_id is null;
alter table public.gastos alter column presupuesto_item_id set not null;
create index if not exists gastos_item_idx on public.gastos (presupuesto_item_id);

create or replace function public.gasto_desde_item()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
    item public.presupuesto_items%rowtype;
begin
    -- FOR SHARE: mientras se inserta el gasto, nadie puede cambiar el rubro del
    -- ítem ni borrarlo; si otro ya lo estaba cambiando, se espera y se lee el
    -- valor confirmado (así el gasto nunca queda con un rubro viejo o bajo un
    -- ítem borrado).
    select * into item from public.presupuesto_items
     where id = new.presupuesto_item_id
       for share;
    if not found then
        raise exception 'El ítem del presupuesto no existe.' using errcode = '23503';
    end if;
    if item.anulado then
        raise exception 'El ítem del presupuesto fue borrado.' using errcode = '23514';
    end if;
    if new.obra_id is not null and new.obra_id <> item.obra_id then
        raise exception 'El ítem es de otra obra.' using errcode = '23514';
    end if;
    -- R7: un rubro desactivado no recibe gastos nuevos ni gastos movidos desde
    -- otro ítem. Los gastos que ya estaban se siguen pudiendo editar sin moverlos.
    if (tg_op = 'INSERT' or new.presupuesto_item_id is distinct from old.presupuesto_item_id)
       and exists (select 1 from public.rubros r where r.id = item.rubro_id and not r.activo) then
        raise exception 'El rubro del ítem está desactivado.' using errcode = '23514';
    end if;
    new.obra_id := item.obra_id;
    new.rubro_id := item.rubro_id;
    return new;
end;
$$;

drop trigger if exists gastos_desde_item on public.gastos;
create trigger gastos_desde_item
    before insert or update of presupuesto_item_id on public.gastos
    for each row execute function public.gasto_desde_item();

-- #25 · Editar un gasto: todos sus datos menos la obra y el autor; también se
-- puede mover a otro ítem vigente de la misma obra (lo valida gasto_desde_item).
-- Queda registro de quién lo editó y cuándo. Un gasto anulado ya no se edita.
alter table public.gastos add column if not exists editado_en timestamptz;
alter table public.gastos add column if not exists editado_por uuid references auth.users (id);

create or replace function public.gasto_editado()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if old.anulado then
        raise exception 'Un gasto anulado no se puede editar.' using errcode = '23514';
    end if;
    new.editado_en := now();
    new.editado_por := auth.uid();
    return new;
end;
$$;

drop trigger if exists gastos_editado on public.gastos;
create trigger gastos_editado
    before update of presupuesto_item_id, fecha, descripcion, proveedor, monto, moneda,
                     tipo_cambio, tipo_cambio_origen
    on public.gastos
    for each row execute function public.gasto_editado();

-- Si cambia el rubro de un ítem, sus gastos lo siguen (CA-35). Si se borra
-- (anula) un ítem, se anulan sus gastos (R12b). Corre como dueño de la tabla
-- porque el equipo no puede editar gastos.rubro_id directamente.
create or replace function public.item_propaga_a_gastos()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    if new.rubro_id is distinct from old.rubro_id then
        update public.gastos set rubro_id = new.rubro_id
         where presupuesto_item_id = new.id;
    end if;
    if new.anulado and not old.anulado then
        update public.gastos set anulado = true
         where presupuesto_item_id = new.id and not anulado;
    end if;
    return new;
end;
$$;
revoke execute on function public.item_propaga_a_gastos() from public, anon, authenticated;

drop trigger if exists presupuesto_items_propaga on public.presupuesto_items;
create trigger presupuesto_items_propaga
    after update of rubro_id, anulado on public.presupuesto_items
    for each row execute function public.item_propaga_a_gastos();

-- Anular es definitivo: un gasto o ítem anulado no vuelve a quedar vigente (así
-- no reaparecen gastos bajo un ítem borrado). No hay función de «restaurar».
create or replace function public.anulado_es_definitivo()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
    if old.anulado and not new.anulado then
        raise exception 'Un registro anulado no se puede volver a activar.' using errcode = '23514';
    end if;
    return new;
end;
$$;

drop trigger if exists gastos_anulado_definitivo on public.gastos;
create trigger gastos_anulado_definitivo
    before update of anulado on public.gastos
    for each row execute function public.anulado_es_definitivo();
drop trigger if exists presupuesto_items_anulado_definitivo on public.presupuesto_items;
create trigger presupuesto_items_anulado_definitivo
    before update of anulado on public.presupuesto_items
    for each row execute function public.anulado_es_definitivo();

-- Las obras que todavía no tienen «Imprevistos» (ni vigente ni borrado) lo
-- reciben: 10 % del presupuesto de la obra (0 si no tiene), en su moneda y en el
-- rubro Otros. Las obras nuevas lo crea la app al darlas de alta.
insert into public.presupuesto_items (obra_id, rubro_id, descripcion, monto, moneda, es_imprevistos)
select o.id,
       (select r.id from public.rubros r
         where public.rubro_clave(r.nombre) = 'otros' and r.empresa_id = o.empresa_id limit 1),
       'Imprevistos',
       round(coalesce(o.presupuesto, 0) * 0.10, 2),
       o.moneda,
       true
  from public.obras o
 where not exists (
        select 1 from public.presupuesto_items i
         where i.obra_id = o.id and i.es_imprevistos);
create index if not exists gastos_obra_fecha_idx on public.gastos (obra_id, fecha desc);

alter table public.rubros            enable row level security;
alter table public.presupuesto_items enable row level security;
alter table public.gastos            enable row level security;

drop policy if exists "rubros: equipo lee" on public.rubros;
create policy "rubros: equipo lee" on public.rubros
    for select to authenticated using (empresa_id = public.empresa_visible());

drop policy if exists "rubros: equipo crea" on public.rubros;
create policy "rubros: equipo crea" on public.rubros
    for insert to authenticated with check (public.puede_escribir(empresa_id));

drop policy if exists "rubros: equipo edita" on public.rubros;
create policy "rubros: equipo edita" on public.rubros
    for update to authenticated
    using (public.puede_escribir(empresa_id)) with check (public.puede_escribir(empresa_id));

drop policy if exists "presupuesto: equipo lee" on public.presupuesto_items;
create policy "presupuesto: equipo lee" on public.presupuesto_items
    for select to authenticated using (public.obra_visible(obra_id));

drop policy if exists "presupuesto: equipo crea" on public.presupuesto_items;
create policy "presupuesto: equipo crea" on public.presupuesto_items
    for insert to authenticated with check (public.obra_editable(obra_id));

drop policy if exists "presupuesto: equipo edita" on public.presupuesto_items;
create policy "presupuesto: equipo edita" on public.presupuesto_items
    for update to authenticated
    using (public.obra_editable(obra_id)) with check (public.obra_editable(obra_id));

drop policy if exists "gastos: equipo lee" on public.gastos;
create policy "gastos: equipo lee" on public.gastos
    for select to authenticated using (public.obra_visible(obra_id));

drop policy if exists "gastos: equipo crea" on public.gastos;
create policy "gastos: equipo crea" on public.gastos
    for insert to authenticated with check (public.obra_editable(obra_id));

drop policy if exists "gastos: equipo edita" on public.gastos;
create policy "gastos: equipo edita" on public.gastos
    for update to authenticated
    using (public.obra_editable(obra_id)) with check (public.obra_editable(obra_id));

-- Qué columnas se pueden modificar después de crear un registro (F-03 R9).
-- La obra, la fecha, el autor y el id nunca cambian, aunque se saltee la app.
revoke update on public.presupuesto_items from authenticated, anon;
grant update (rubro_id, descripcion, monto, moneda, tipo_cambio, tipo_cambio_origen, anulado)
    on public.presupuesto_items to authenticated;
revoke update on public.gastos from authenticated, anon;
grant update (presupuesto_item_id, fecha, descripcion, proveedor, monto, moneda,
              tipo_cambio, tipo_cambio_origen, anulado)
    on public.gastos to authenticated;
-- Sin login no se crean gastos (además de RLS): así ni siquiera corre el trigger.
revoke insert on public.gastos from anon;

-- #49 · Datos de la obra editables desde su Detalle (D4): todos los del alta.
-- El autor, la fecha de creación y el id nunca cambian, aunque se saltee la app.
revoke update on public.obras from authenticated, anon;
grant update (nombre, cliente, direccion, municipio, tipo, estado, avance, responsable,
              fecha_inicio, fecha_fin_estimada, presupuesto, moneda)
    on public.obras to authenticated;
-- El nombre de una obra no puede quedar vacío, ni el presupuesto ser negativo.
alter table public.obras drop constraint if exists obras_nombre_no_vacio;
alter table public.obras add constraint obras_nombre_no_vacio
    check (char_length(btrim(nombre)) > 0) not valid;
alter table public.obras drop constraint if exists obras_presupuesto_no_negativo;
alter table public.obras add constraint obras_presupuesto_no_negativo
    check (presupuesto is null or presupuesto >= 0) not valid;

-- #49 · Pantalla de Rubros: se ordenan y se desactivan; el nombre no se edita.
revoke update on public.rubros from authenticated, anon;
grant update (orden, activo) on public.rubros to authenticated;

-- «Otros» siempre activo: ahí va el ítem «Imprevistos» de cada obra nueva.
create or replace function public.rubro_otros_activo()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if not new.activo and public.rubro_clave(new.nombre) = 'otros' then
    raise exception 'El rubro «Otros» no se puede desactivar: ahí va «Imprevistos».'
      using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.rubro_otros_activo() from public, anon, authenticated;

drop trigger if exists rubros_otros_activo on public.rubros;
create trigger rubros_otros_activo
    before update of activo on public.rubros
    for each row execute function public.rubro_otros_activo();


-- --------------------------------------------------------------------------- --
-- F-06 · Proveedores (#37): lista compartida por el equipo, calificaciones y
-- proveedor de cada gasto. Sin DELETE: «Eliminar» archiva.
-- --------------------------------------------------------------------------- --

create table if not exists public.proveedores (
    id         bigint generated always as identity primary key,
    nombre     text not null check (char_length(btrim(nombre)) between 2 and 120),
    contacto   text check (contacto is null or char_length(contacto) <= 120),
    telefono   text check (telefono is null or telefono ~ '^[0-9+() -]{6,30}$'),
    email      text,
    web        text check (web is null or (char_length(web) <= 300 and web ~ '^https://[^[:space:]]+$')),
    cuit       text check (cuit is null or cuit ~ '^[0-9]{2}-[0-9]{8}-[0-9]$'),
    zona       text check (zona is null or char_length(zona) <= 120),
    notas      text check (notas is null or char_length(notas) <= 1000),
    rubro_ids  bigint[] not null default '{}',
    archivado  boolean not null default false,
    creado_por uuid references auth.users (id) default auth.uid(),
    created_at timestamptz not null default now()
);

-- Mail estricto (como atrium/proveedores.py): sin «?», «&», «#» ni «%», que en el
-- botón Mail (mailto:) podrían sumar destinatarios ocultos.
-- Teléfono con al menos seis dígitos (como atrium/proveedores.py): «++++++» no es
-- un teléfono aunque cumpla el largo.
alter table public.proveedores drop constraint if exists proveedores_telefono_digitos;
alter table public.proveedores add constraint proveedores_telefono_digitos check (
    telefono is null or char_length(regexp_replace(telefono, '[^0-9]', '', 'g')) >= 6);

alter table public.proveedores drop constraint if exists proveedores_email_check;
alter table public.proveedores drop constraint if exists proveedores_email_valido;
alter table public.proveedores add constraint proveedores_email_valido check (
    email is null or (char_length(email) <= 120
                      and email ~ '^[A-Za-z0-9._+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$'));

-- Cada empresa tiene su lista de proveedores (MT-01 D6).
alter table public.proveedores add column if not exists empresa_id bigint
    references public.empresas (id) default public.empresa_por_defecto();
update public.proveedores set empresa_id = (select min(id) from public.empresas)
 where empresa_id is null;
alter table public.proveedores alter column empresa_id set default public.empresa_por_defecto();
alter table public.proveedores alter column empresa_id set not null;

-- Un proveedor por nombre en cada empresa, sin importar mayúsculas, tildes ni
-- espacios (misma normalización que los rubros).
drop index if exists public.proveedores_nombre_clave_unico;
create unique index if not exists proveedores_empresa_nombre_unico
    on public.proveedores (empresa_id, public.rubro_clave(nombre));

-- Los rubros que atiende tienen que existir (es un arreglo: la FK no alcanza).
create or replace function public.proveedor_rubros_validos()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from unnest(new.rubro_ids) as r(id)
              where not exists (select 1 from public.rubros x
                                 where x.id = r.id and x.empresa_id = new.empresa_id)) then
    raise exception 'Un rubro del proveedor no existe.' using errcode = '23503';
  end if;
  return new;
end;
$$;
revoke execute on function public.proveedor_rubros_validos() from public, anon, authenticated;

drop trigger if exists proveedores_rubros_validos on public.proveedores;
create trigger proveedores_rubros_validos
    before insert or update of rubro_ids on public.proveedores
    for each row execute function public.proveedor_rubros_validos();

-- Quién lo creó y cuándo los pone la base: nadie puede atribuirle un proveedor a
-- otra persona ni elegir la fecha. (Sin login, como al correr este archivo, se
-- conserva el autor que se mande: lo usa la migración de abajo.)
create or replace function public.proveedor_firmado()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.creado_por := coalesce((select auth.uid()), new.creado_por);
  new.created_at := now();
  return new;
end;
$$;
revoke execute on function public.proveedor_firmado() from public, anon, authenticated;

drop trigger if exists proveedores_firmado on public.proveedores;
create trigger proveedores_firmado
    before insert on public.proveedores
    for each row execute function public.proveedor_firmado();

alter table public.proveedores enable row level security;

drop policy if exists "proveedores: equipo lee" on public.proveedores;
create policy "proveedores: equipo lee" on public.proveedores
    for select to authenticated using (empresa_id = public.empresa_visible());
drop policy if exists "proveedores: equipo crea" on public.proveedores;
create policy "proveedores: equipo crea" on public.proveedores
    for insert to authenticated
    with check (creado_por = (select auth.uid()) and public.puede_escribir(empresa_id));
drop policy if exists "proveedores: equipo edita" on public.proveedores;
create policy "proveedores: equipo edita" on public.proveedores
    for update to authenticated
    using (public.puede_escribir(empresa_id)) with check (public.puede_escribir(empresa_id));

revoke update on public.proveedores from authenticated, anon;
grant update (nombre, contacto, telefono, email, web, cuit, zona, notas, rubro_ids, archivado)
    on public.proveedores to authenticated;
revoke insert on public.proveedores from anon;

-- Calificaciones: una por socio y proveedor; cada uno edita solo la suya.
create table if not exists public.proveedor_calificaciones (
    id           bigint generated always as identity primary key,
    proveedor_id bigint not null references public.proveedores (id),
    estrellas    smallint not null check (estrellas between 1 and 5),
    comentario   text check (comentario is null or char_length(comentario) <= 500),
    autor        text check (autor is null or char_length(autor) <= 200),
    creado_por   uuid not null references auth.users (id) default auth.uid(),
    created_at   timestamptz not null default now(),
    editado_en   timestamptz
);

create unique index if not exists proveedor_calificaciones_una_por_socio
    on public.proveedor_calificaciones (proveedor_id, creado_por);

-- El autor visible sale del login (el mail del JWT), nunca de lo que mande el
-- cliente: nadie puede atribuirle una calificación a otra persona.
create or replace function public.calificacion_firmada()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  mail text := nullif(current_setting('request.jwt.claims', true), '')::json ->> 'email';
begin
  if tg_op = 'UPDATE' then
    new.editado_en := now();
    new.autor := old.autor;
    new.created_at := old.created_at;
  else
    new.autor := null;
    new.created_at := now();
    new.editado_en := null;
  end if;
  if mail is not null then
    new.autor := mail;
  end if;
  return new;
end;
$$;
revoke execute on function public.calificacion_firmada() from public, anon, authenticated;

drop trigger if exists proveedor_calificaciones_editada on public.proveedor_calificaciones;
drop function if exists public.calificacion_editada();
drop trigger if exists proveedor_calificaciones_firmada on public.proveedor_calificaciones;
create trigger proveedor_calificaciones_firmada
    before insert or update on public.proveedor_calificaciones
    for each row execute function public.calificacion_firmada();

alter table public.proveedor_calificaciones enable row level security;

drop policy if exists "calificaciones: equipo lee" on public.proveedor_calificaciones;
create policy "calificaciones: equipo lee" on public.proveedor_calificaciones
    for select to authenticated using (exists (
        select 1 from public.proveedores p
         where p.id = proveedor_id and p.empresa_id = public.empresa_visible()));
drop policy if exists "calificaciones: cada uno crea la suya" on public.proveedor_calificaciones;
create policy "calificaciones: cada uno crea la suya" on public.proveedor_calificaciones
    for insert to authenticated with check (
        creado_por = (select auth.uid())
        and public.puede_escribir((select p.empresa_id from public.proveedores p
                                    where p.id = proveedor_id)));
drop policy if exists "calificaciones: cada uno edita la suya" on public.proveedor_calificaciones;
create policy "calificaciones: cada uno edita la suya" on public.proveedor_calificaciones
    for update to authenticated
    using (creado_por = (select auth.uid()))
    with check (creado_por = (select auth.uid())
                and public.puede_escribir((select p.empresa_id from public.proveedores p
                                            where p.id = proveedor_id)));

-- Un proveedor eliminado (archivado) no recibe calificaciones nuevas (R1b);
-- quien ya lo había calificado puede seguir editando la suya.
create or replace function public.calificacion_proveedor_vigente()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if exists (select 1 from public.proveedores p where p.id = new.proveedor_id and p.archivado) then
    raise exception 'Ese proveedor fue eliminado: no se puede calificar.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.calificacion_proveedor_vigente() from public, anon, authenticated;

drop trigger if exists proveedor_calificaciones_vigente on public.proveedor_calificaciones;
create trigger proveedor_calificaciones_vigente
    before insert on public.proveedor_calificaciones
    for each row execute function public.calificacion_proveedor_vigente();

revoke update on public.proveedor_calificaciones from authenticated, anon;
grant update (estrellas, comentario) on public.proveedor_calificaciones to authenticated;
revoke insert on public.proveedor_calificaciones from anon;

-- El proveedor de cada gasto sale de la lista. La columna de texto `proveedor`
-- queda como historial de lo que se escribía antes.
alter table public.gastos add column if not exists proveedor_id bigint
    references public.proveedores (id);
create index if not exists gastos_proveedor_idx on public.gastos (proveedor_id);
grant update (proveedor_id) on public.gastos to authenticated;

-- Cambiar el proveedor es editar el gasto (#25): queda registrado quién y cuándo,
-- y un gasto anulado no se toca. Se recrea acá porque la columna es de F-06.
drop trigger if exists gastos_editado on public.gastos;
create trigger gastos_editado
    before update of presupuesto_item_id, fecha, descripcion, proveedor, proveedor_id, monto,
                     moneda, tipo_cambio, tipo_cambio_origen
    on public.gastos
    for each row execute function public.gasto_editado();

-- Un proveedor eliminado (archivado) no se elige en gastos nuevos ni editados;
-- los gastos que ya lo tenían lo conservan.
create or replace function public.gasto_proveedor_vigente()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.proveedor_id is not null
     and (tg_op = 'INSERT' or new.proveedor_id is distinct from old.proveedor_id)
     and exists (select 1 from public.proveedores p where p.id = new.proveedor_id and p.archivado) then
    raise exception 'Ese proveedor fue eliminado.' using errcode = '23514';
  end if;
  -- MT-01: el proveedor tiene que ser de la empresa de la obra del gasto.
  if new.proveedor_id is not null
     and (tg_op = 'INSERT' or new.proveedor_id is distinct from old.proveedor_id)
     and not exists (select 1 from public.proveedores p join public.obras o on o.id = new.obra_id
                      where p.id = new.proveedor_id and p.empresa_id = o.empresa_id) then
    raise exception 'Ese proveedor no es de tu empresa.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.gasto_proveedor_vigente() from public, anon, authenticated;

drop trigger if exists gastos_proveedor_vigente on public.gastos;
create trigger gastos_proveedor_vigente
    before insert or update of proveedor_id on public.gastos
    for each row execute function public.gasto_proveedor_vigente();

-- Migración (#37 D4): un proveedor por cada nombre escrito en los gastos.
-- Vincular no es editar: durante la migración no corre gastos_editado (así no
-- marca los gastos como editados ni frena en los anulados).
alter table public.gastos disable trigger gastos_editado;
-- Migración (#37 D4): un proveedor por cada nombre escrito en los gastos
-- (sin importar mayúsculas, tildes ni espacios) y sus gastos vinculados.
-- Solo mira gastos que todavía no tienen proveedor de la lista: así, volver a
-- correr este archivo después de renombrar un proveedor no recrea el nombre
-- viejo. Un nombre de una sola letra no puede ser proveedor (mínimo 2): queda
-- como texto en el gasto, que lo conserva hasta que se elija uno de la lista.
insert into public.proveedores (empresa_id, nombre, creado_por)
select distinct on (o.empresa_id, public.rubro_clave(g.proveedor))
       o.empresa_id, btrim(g.proveedor), g.creado_por
  from public.gastos g join public.obras o on o.id = g.obra_id
 where g.proveedor_id is null
   and g.proveedor is not null and char_length(btrim(g.proveedor)) between 2 and 120
   and not exists (select 1 from public.proveedores p
                    where p.empresa_id = o.empresa_id
                      and public.rubro_clave(p.nombre) = public.rubro_clave(g.proveedor))
 order by o.empresa_id, public.rubro_clave(g.proveedor), g.created_at;

update public.gastos g
   set proveedor_id = p.id
  from public.proveedores p, public.obras o
 where g.proveedor_id is null
   and g.proveedor is not null
   and o.id = g.obra_id and p.empresa_id = o.empresa_id
   and not p.archivado
   and public.rubro_clave(p.nombre) = public.rubro_clave(g.proveedor);
alter table public.gastos enable trigger gastos_editado;


-- --------------------------------------------------------------------------- --
-- #53 · Texto limpio: lo que se guarda no lleva caracteres de control ni
-- invisibles (ancho cero, cambio de dirección, BOM), ni controles C0, DEL y C1
-- (U+0080–U+009F) como atrium/sanidad.py, ni los marcadores [[ ]] con
-- los que la app le entrega datos al agente. La app además rechaza textos que
-- parecen órdenes para el agente (atrium/sanidad.py).
-- --------------------------------------------------------------------------- --

-- Igual que sanidad.limpiar(): tabulación -> espacio, CR -> salto de línea, ancho
-- completo -> ASCII, y fuera
-- los controles (C0 salvo el salto de línea, DEL, C1) y los caracteres de formato,
-- uso privado y separadores de línea/párrafo (categorías Unicode Cf, Co, Zl, Zp;
-- rangos generados con unicodedata de Python).
create or replace function public.limpiar_texto(t text)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
    -- Primero CR/tab, ancho completo y caracteres prohibidos; después los espacios
    -- como sanidad.limpiar: cada tramo (también los Unicode) es uno solo, sin
    -- espacios al borde de las líneas, a lo sumo una línea en blanco seguida y nada
    -- al principio o al final; por último los marcadores.
    select replace(replace(
        pg_catalog.btrim(
            pg_catalog.regexp_replace(
                pg_catalog.regexp_replace(
                    pg_catalog.regexp_replace(
                        pg_catalog.regexp_replace(
                            pg_catalog.translate(
                                replace(replace(replace(t, E'\r\n', E'\n'), E'\r', E'\n'), E'\t', ' '),
                                -- Ancho completo («ｉｇｎｏｒá», «［［») -> ASCII, como sanidad.limpiar.
                                U&'\FF01\FF02\FF03\FF04\FF05\FF06\FF07\FF08\FF09\FF0A\FF0B\FF0C\FF0D\FF0E\FF0F\FF10\FF11\FF12\FF13\FF14\FF15\FF16\FF17\FF18\FF19\FF1A\FF1B\FF1C\FF1D\FF1E\FF1F\FF20\FF21\FF22\FF23\FF24\FF25\FF26\FF27\FF28\FF29\FF2A\FF2B\FF2C\FF2D\FF2E\FF2F\FF30\FF31\FF32\FF33\FF34\FF35\FF36\FF37\FF38\FF39\FF3A\FF3B\FF3C\FF3D\FF3E\FF3F\FF40\FF41\FF42\FF43\FF44\FF45\FF46\FF47\FF48\FF49\FF4A\FF4B\FF4C\FF4D\FF4E\FF4F\FF50\FF51\FF52\FF53\FF54\FF55\FF56\FF57\FF58\FF59\FF5A\FF5B\FF5C\FF5D\FF5E\3000',
                                U&'\0021\0022\0023\0024\0025\0026\0027\0028\0029\002A\002B\002C\002D\002E\002F\0030\0031\0032\0033\0034\0035\0036\0037\0038\0039\003A\003B\003C\003D\003E\003F\0040\0041\0042\0043\0044\0045\0046\0047\0048\0049\004A\004B\004C\004D\004E\004F\0050\0051\0052\0053\0054\0055\0056\0057\0058\0059\005A\005B\005C\005D\005E\005F\0060\0061\0062\0063\0064\0065\0066\0067\0068\0069\006A\006B\006C\006D\006E\006F\0070\0071\0072\0073\0074\0075\0076\0077\0078\0079\007A\007B\007C\007D\007E\0020'),
                            '[\x01-\x08\x0B\x0C\x0E-\x1F\x7F-\x9F\u00AD\u0600-\u0605\u061C\u06DD\u070F\u0890-\u0891\u08E2\u180E\u200B-\u200F\u2028-\u202E\u2060-\u2064\u2066-\u206F\uE000-\uF8FF\uFEFF\uFFF9-\uFFFB\U000110BD\U000110CD\U00013430-\U0001343F\U0001BCA0-\U0001BCA3\U0001D173-\U0001D17A\U000E0001\U000E0020-\U000E007F\U000F0000-\U000FFFFD\U00100000-\U0010FFFD]',
                            '', 'g'),
                        '[ \u00A0\u1680\u2000-\u200A\u202F\u205F]+', ' ', 'g'),
                    ' ?\n ?', E'\n', 'g'),
                '\n{3,}', E'\n\n', 'g'),
            E' \n'),
        '[[', '[ ['), ']]', '] ]')
$$;
revoke execute on function public.limpiar_texto(text) from public, anon;
grant execute on function public.limpiar_texto(text) to authenticated, service_role;

create or replace function public.texto_limpio(t text)
returns boolean
language sql
immutable
parallel safe
set search_path = ''
as $$
    select t is null or t = public.limpiar_texto(t)
$$;
revoke execute on function public.texto_limpio(text) from public, anon;
grant execute on function public.texto_limpio(text) to authenticated, service_role;

-- Campos de una línea (nombres, descripciones, contacto…): como sanidad.limpiar sin
-- multilinea, los saltos de línea también pasan a ser un espacio. Los textos largos
-- (nota, notas, comentario) usan limpiar_texto / texto_limpio y conservan sus líneas.
create or replace function public.limpiar_linea(t text)
returns text
language sql
immutable
parallel safe
set search_path = ''
as $$
    select pg_catalog.btrim(
        pg_catalog.regexp_replace(public.limpiar_texto(t), '[ \n]+', ' ', 'g'))
$$;
revoke execute on function public.limpiar_linea(text) from public, anon;
grant execute on function public.limpiar_linea(text) to authenticated, service_role;

create or replace function public.linea_limpia(t text)
returns boolean
language sql
immutable
parallel safe
set search_path = ''
as $$
    select t is null or t = public.limpiar_linea(t)
$$;
revoke execute on function public.linea_limpia(text) from public, anon;
grant execute on function public.linea_limpia(text) to authenticated, service_role;

-- Datos ya guardados (#53 D2): se limpian solos. No es una edición de nadie: los
-- triggers que registran ediciones no corren mientras tanto.
alter table public.gastos disable trigger gastos_editado;
alter table public.proveedor_calificaciones disable trigger proveedor_calificaciones_firmada;
-- Un texto obligatorio que queda vacío al limpiarse (solo tenía invisibles) toma un
-- reemplazo («Sin nombre», «Sin descripción», «(sin texto)»); uno opcional, null.
update public.obras
   set nombre = coalesce(nullif(btrim(public.limpiar_linea(nombre)), ''), 'Sin nombre')
 where not public.linea_limpia(nombre);
update public.obras set cliente = nullif(btrim(public.limpiar_linea(cliente)), '')
 where not public.linea_limpia(cliente);
update public.obras set direccion = nullif(btrim(public.limpiar_linea(direccion)), '')
 where not public.linea_limpia(direccion);
update public.obras set responsable = nullif(btrim(public.limpiar_linea(responsable)), '')
 where not public.linea_limpia(responsable);
update public.bitacora set autor = nullif(public.limpiar_linea(autor), '')
 where not public.linea_limpia(autor);
update public.bitacora
   set nota = coalesce(nullif(btrim(public.limpiar_texto(nota)), ''), '(sin texto)')
 where not public.texto_limpio(nota);
update public.presupuesto_items
   set descripcion = nullif(btrim(public.limpiar_linea(descripcion)), '')
 where not public.linea_limpia(descripcion);
update public.gastos
   set descripcion = coalesce(nullif(btrim(public.limpiar_linea(descripcion)), ''), 'Sin descripción')
 where not public.linea_limpia(descripcion);
update public.gastos set proveedor = nullif(btrim(public.limpiar_linea(proveedor)), '')
 where not public.linea_limpia(proveedor);
-- Rubros y proveedores tienen nombre único (rubro_clave) y un largo mínimo. Fila
-- por fila, cada nombre sucio toma su versión limpia; si queda vacío o corto pasa a
-- «Sin nombre», y si coincide con otro (por ejemplo «Acme» y «Acme» con un
-- invisible) se le suma un número libre: «Acme (2)», «Acme (3)»… Nada se fusiona
-- ni se pierde: cada uno conserva sus gastos, ítems y calificaciones.
do $$
declare
    t record;
    fila record;
    base text;
    candidato text;
    n int;
    ocupado boolean;
begin
    for t in select * from (values ('rubros', 60), ('proveedores', 120)) as x(tabla, largo) loop
        for fila in execute format(
            'select id, nombre, empresa_id from public.%I where not public.linea_limpia(nombre) order by id',
            t.tabla)
        loop
            base := btrim(public.limpiar_linea(fila.nombre));
            if char_length(base) < 2 then
                base := 'Sin nombre';
            end if;
            candidato := left(base, t.largo);
            n := 1;
            loop
                execute format(
                    'select exists (select 1 from public.%I where id <> $1 and empresa_id = $3 '
                    'and public.rubro_clave(nombre) = public.rubro_clave($2))', t.tabla)
                    into ocupado using fila.id, candidato, fila.empresa_id;
                exit when not ocupado;
                n := n + 1;
                candidato := left(base, t.largo - char_length(' (' || n || ')')) || ' (' || n || ')';
            end loop;
            execute format('update public.%I set nombre = $1 where id = $2', t.tabla)
                using candidato, fila.id;
        end loop;
    end loop;
end
$$;
update public.proveedores set contacto = nullif(btrim(public.limpiar_linea(contacto)), '')
 where not public.linea_limpia(contacto);
update public.proveedores set zona = nullif(btrim(public.limpiar_linea(zona)), '')
 where not public.linea_limpia(zona);
update public.proveedores set web = nullif(btrim(public.limpiar_linea(web)), '')
 where not public.linea_limpia(web);
update public.proveedores set notas = nullif(btrim(public.limpiar_texto(notas)), '')
 where not public.texto_limpio(notas);
update public.proveedor_calificaciones
   set comentario = nullif(btrim(public.limpiar_texto(comentario)), '')
 where not public.texto_limpio(comentario);
alter table public.gastos enable trigger gastos_editado;
alter table public.proveedor_calificaciones enable trigger proveedor_calificaciones_firmada;

-- El autor de una nota de bitácora sale del login (el mail del JWT), como en las
-- calificaciones: nadie firma una nota con otro nombre ni con texto propio.
create or replace function public.bitacora_firmada()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  claims json := nullif(current_setting('request.jwt.claims', true), '')::json;
begin
  -- Sin JWT (el propio esquema, una migración) se respeta lo que viene. Con login,
  -- el autor es siempre su mail; un login sin mail no puede anotar.
  if claims is not null and claims ->> 'role' is distinct from 'service_role' then
    if nullif(claims ->> 'email', '') is null then
      raise exception 'Para anotar en la bitácora hace falta un usuario con mail.'
        using errcode = '42501';
    end if;
    new.autor := claims ->> 'email';
  end if;
  return new;
end;
$$;
revoke execute on function public.bitacora_firmada() from public, anon, authenticated;
drop trigger if exists bitacora_firmada on public.bitacora;
create trigger bitacora_firmada
    before insert on public.bitacora
    for each row execute function public.bitacora_firmada();

-- Y de acá en más la base no acepta texto sucio, aunque se saltee la app.
alter table public.obras drop constraint if exists obras_textos_limpios;
alter table public.obras add constraint obras_textos_limpios check (
    public.linea_limpia(nombre) and public.linea_limpia(cliente)
    and public.linea_limpia(direccion) and public.linea_limpia(responsable));
alter table public.bitacora drop constraint if exists bitacora_texto_limpio;
alter table public.bitacora add constraint bitacora_texto_limpio
    check (public.texto_limpio(nota) and public.linea_limpia(autor));
alter table public.presupuesto_items drop constraint if exists presupuesto_texto_limpio;
alter table public.presupuesto_items add constraint presupuesto_texto_limpio
    check (public.linea_limpia(descripcion));
alter table public.gastos drop constraint if exists gastos_textos_limpios;
alter table public.gastos add constraint gastos_textos_limpios
    check (public.linea_limpia(descripcion) and public.linea_limpia(proveedor));
alter table public.rubros drop constraint if exists rubros_texto_limpio;
alter table public.rubros add constraint rubros_texto_limpio check (public.linea_limpia(nombre));
alter table public.proveedores drop constraint if exists proveedores_textos_limpios;
alter table public.proveedores add constraint proveedores_textos_limpios check (
    public.linea_limpia(nombre) and public.linea_limpia(contacto)
    and public.linea_limpia(zona) and public.texto_limpio(notas) and public.linea_limpia(web));
alter table public.proveedor_calificaciones drop constraint if exists calificaciones_texto_limpio;
alter table public.proveedor_calificaciones add constraint calificaciones_texto_limpio
    check (public.texto_limpio(comentario));

-- --------------------------------------------------------------------------- --
-- #55 · Ítems por unidad de medida. Un ítem es «Global» (un monto total, como
-- siempre) o por unidad: cantidad × precio unitario = monto. Los ítems que ya
-- existían quedan «Global» con su monto (D22). Todo lo que suma por monto
-- (semáforo, desvíos, resumen) no cambia.
-- --------------------------------------------------------------------------- --
alter table public.presupuesto_items
    add column if not exists unidad text not null default 'global';
alter table public.presupuesto_items
    add column if not exists cantidad numeric(12, 2);
alter table public.presupuesto_items
    add column if not exists precio_unitario numeric(14, 2);

alter table public.presupuesto_items drop constraint if exists presupuesto_items_unidad;
alter table public.presupuesto_items add constraint presupuesto_items_unidad check (
    unidad in ('global', 'm2', 'm3', 'ml', 'kg', 'unidad', 'caja', 'jornal'));
-- «Global»: sin cantidad ni precio. Por unidad: los dos (pueden valer 0, D23) y el
-- monto es exactamente cantidad × precio, redondeado a centavos.
alter table public.presupuesto_items drop constraint if exists presupuesto_items_por_unidad;
alter table public.presupuesto_items add constraint presupuesto_items_por_unidad check (
    (unidad = 'global' and cantidad is null and precio_unitario is null)
    or (unidad <> 'global' and cantidad is not null and precio_unitario is not null
        and cantidad >= 0 and precio_unitario >= 0
        and monto = round(cantidad * precio_unitario, 2)));
-- «Imprevistos» es siempre global (D25).
alter table public.presupuesto_items drop constraint if exists presupuesto_items_imprevistos_global;
alter table public.presupuesto_items add constraint presupuesto_items_imprevistos_global
    check (not es_imprevistos or unidad = 'global');

grant update (unidad, cantidad, precio_unitario) on public.presupuesto_items to authenticated;


-- --------------------------------------------------------------------------- --
-- MT-01 · Multiempresa (#58): reglas que necesitan todas las tablas.
-- --------------------------------------------------------------------------- --

-- Un ítem usa un rubro de la empresa de su obra (las FK no miran la empresa).
-- Corre como dueño para ver también los rubros de otras empresas (un rubro que no
-- existe lo rechaza la FK, con su propio error).
create or replace function public.item_rubro_misma_empresa()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from public.rubros r where r.id = new.rubro_id)
     and not exists (select 1 from public.rubros r join public.obras o on o.id = new.obra_id
                      where r.id = new.rubro_id and r.empresa_id = o.empresa_id) then
    raise exception 'Ese rubro no es de tu empresa.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.item_rubro_misma_empresa() from public, anon, authenticated;
drop trigger if exists presupuesto_items_rubro_empresa on public.presupuesto_items;
create trigger presupuesto_items_rubro_empresa
    before insert or update of rubro_id on public.presupuesto_items
    for each row execute function public.item_rubro_misma_empresa();

-- La empresa de un registro no cambia nunca (fuera de los permisos por columna
-- de cada tabla; esto lo deja explícito ante un grant futuro).
revoke update (empresa_id) on public.obras, public.rubros, public.proveedores
    from authenticated, anon;

-- Al entrar: la empresa, el rol y si es super administrador, y queda registrado
-- el último ingreso (MT-H7). Sin empresa activa no devuelve nada.
-- Con registrar = false solo consulta (la app la vuelve a llamar cada tanto
-- para cerrar la sesión de quien fue desactivado).
drop function if exists public.mi_membresia();
create or replace function public.mi_membresia(registrar boolean default false)
returns table (empresa_id bigint, empresa text, rol text, activo boolean, suspendida boolean,
               super_admin boolean, vista_id bigint, vista text)
language plpgsql
security definer
set search_path = ''
as $$
begin
  if registrar then
    update public.miembros set ultimo_ingreso = now() where user_id = (select auth.uid());
  end if;
  return query
  select m.empresa_id, e.nombre, m.rol, m.activo, e.suspendida, public.es_super_admin(),
         public.empresa_visible(), (select v.nombre from public.empresas v
                                     where v.id = public.empresa_visible())
    from public.miembros m join public.empresas e on e.id = m.empresa_id
   where m.user_id = (select auth.uid());
end;
$$;
revoke execute on function public.mi_membresia(boolean) from public, anon;
grant execute on function public.mi_membresia(boolean) to authenticated;

-- El super administrador elige qué empresa mirar (D2); la suya, para volver.
create or replace function public.ver_empresa(empresa bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.es_super_admin() then
    raise exception 'Solo el super administrador puede ver otras empresas.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.empresas where id = empresa) then
    raise exception 'Esa empresa no existe.' using errcode = '23503';
  end if;
  insert into public.super_admin_vista (user_id, empresa_id)
  values ((select auth.uid()), empresa)
  on conflict (user_id) do update set empresa_id = excluded.empresa_id;
end;
$$;
revoke execute on function public.ver_empresa(bigint) from public, anon;
grant execute on function public.ver_empresa(bigint) to authenticated;

-- Migraciones que corren una sola vez: quedan anotadas acá (sin acceso para la app).
create table if not exists public.migraciones (
    nombre     text primary key,
    aplicada   timestamptz not null default now()
);
alter table public.migraciones enable row level security;
revoke all on public.migraciones from anon, authenticated;

-- Migración (una sola vez): los usuarios que ya existían pasan a Atrium Studio.
-- Queda anotada, así volver a correr este archivo nunca suma a nadie después
-- (ni en una instalación nueva, que la anota sin usuarios: solo se entra por
-- invitación).
insert into public.miembros (user_id, empresa_id, rol)
select u.id, (select min(id) from public.empresas), 'usuario'
  from auth.users u
 where not exists (select 1 from public.migraciones where nombre = 'mt01_miembros')
   and not exists (select 1 from public.miembros m where m.user_id = u.id);
insert into public.migraciones (nombre) values ('mt01_miembros') on conflict do nothing;

-- El super administrador es siempre administrador de su propia empresa: al darlo
-- de alta en super_admins (o al volver a correr este archivo) pasa a «admin».
create or replace function public.super_admin_es_admin()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.miembros set rol = 'admin' where user_id = new.user_id and rol <> 'admin';
  return new;
end;
$$;
revoke execute on function public.super_admin_es_admin() from public, anon, authenticated;
drop trigger if exists super_admins_es_admin on public.super_admins;
create trigger super_admins_es_admin
    after insert on public.super_admins
    for each row execute function public.super_admin_es_admin();
update public.miembros m set rol = 'admin'
 where m.rol <> 'admin' and exists (select 1 from public.super_admins s where s.user_id = m.user_id);

-- TRUNCATE, REFERENCES y TRIGGER no pasan por RLS: ningún cliente los necesita
-- (Supabase los otorga por defecto a anon y authenticated en cada tabla nueva).
revoke truncate, references, trigger on all tables in schema public from anon, authenticated;

-- --------------------------------------------------------------------------- --
-- MT-1b · Invitaciones y contraseña (#58)
-- --------------------------------------------------------------------------- --
-- El administrador de una empresa (o el super administrador, en cualquiera)
-- invita por mail. El mail lleva un link propio que vence a los 7 días (D8): la
-- cuenta recién se crea al aceptar, así un link vencido o cancelado no crea a
-- nadie (MT-CA-8). Mandar el mail y crear la cuenta lo hacen funciones del
-- servidor (supabase/functions/), que llaman a las funciones de acá: todas las
-- reglas (quién invita, cupo, una empresa por usuario) se controlan en la base.

create table if not exists public.invitaciones (
    id          bigint generated always as identity primary key,
    empresa_id  bigint not null references public.empresas (id),
    email       text not null check (
                    char_length(email) <= 254
                    and email ~ '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)+$'),
    rol         text not null default 'usuario' check (rol in ('admin', 'usuario')),
    estado      text not null default 'pendiente'
                    check (estado in ('pendiente', 'aceptada', 'cancelada')),
    token_hash  text not null unique,
    vence       timestamptz not null default now() + interval '7 days',
    enviada_en  timestamptz,
    user_id     uuid references auth.users (id) on delete set null,
    creado_por  uuid references auth.users (id) default auth.uid(),
    created_at  timestamptz not null default now(),
    resuelta_en timestamptz
);
-- Mientras la función del servidor acepta (crea la cuenta), la invitación queda
-- reservada unos minutos: no se puede cancelar ni reenviar en el medio.
alter table public.invitaciones add column if not exists reservada_hasta timestamptz;
create unique index if not exists invitaciones_una_pendiente
    on public.invitaciones (email) where estado = 'pendiente';
create index if not exists invitaciones_empresa_idx
    on public.invitaciones (empresa_id, created_at desc);
alter table public.invitaciones enable row level security;

-- Mails mandados (invitaciones y recuperación de contraseña): para no pasarse
-- del límite diario de Resend (D9) ni dejar que alguien llene la casilla de otro.
create table if not exists public.envios_mail (
    id         bigint generated always as identity primary key,
    tipo       text not null check (tipo in ('invitacion', 'recuperacion')),
    destino    text not null,  -- sha256 del mail: no guardamos mails de más
    created_at timestamptz not null default now()
);
create index if not exists envios_mail_destino_idx on public.envios_mail (destino, created_at);
create index if not exists envios_mail_fecha_idx on public.envios_mail (created_at);
alter table public.envios_mail enable row level security;
revoke all on public.envios_mail from anon, authenticated;

create or replace function public.es_admin_de(empresa bigint)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    -- Administrador activo de esa empresa (no suspendida), o super administrador.
    select public.es_super_admin() or exists (
        select 1 from public.miembros m join public.empresas e on e.id = m.empresa_id
         where m.user_id = (select auth.uid()) and m.empresa_id = empresa
           and m.rol = 'admin' and m.activo and not e.suspendida)
$$;
revoke execute on function public.es_admin_de(bigint) from public, anon;
grant execute on function public.es_admin_de(bigint) to authenticated, service_role;

-- Los administradores ven las invitaciones de su empresa (nunca el token).
revoke all on public.invitaciones from anon, authenticated;
grant select (id, empresa_id, email, rol, estado, vence, enviada_en, creado_por,
              created_at, resuelta_en)
    on public.invitaciones to authenticated;
drop policy if exists "invitaciones: administradores de la empresa" on public.invitaciones;
create policy "invitaciones: administradores de la empresa" on public.invitaciones
    for select to authenticated using (public.es_admin_de(empresa_id));

-- Cupo (D4): solo los usuarios activos ocupan lugar, administradores incluidos.
-- Se controla en la base para cualquier alta o reactivación, venga de donde venga.
create or replace function public.miembro_respeta_cupo()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  limite int;
  activos int;
begin
  if not new.activo
     or (tg_op = 'UPDATE' and old.activo and old.empresa_id = new.empresa_id) then
    return new;
  end if;
  -- Bloquea la empresa: dos altas simultáneas no pasan juntas el cupo.
  select cupo into limite from public.empresas where id = new.empresa_id for update;
  select count(*) into activos from public.miembros
   where empresa_id = new.empresa_id and activo and user_id <> new.user_id;
  if activos >= limite then
    raise exception 'La empresa llegó a su cupo de usuarios (% de %).', activos, limite
      using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.miembro_respeta_cupo() from public, anon, authenticated;
drop trigger if exists miembros_respeta_cupo on public.miembros;
create trigger miembros_respeta_cupo
    before insert or update of activo, empresa_id on public.miembros
    for each row execute function public.miembro_respeta_cupo();

create or replace function public.cupo_empresa(empresa bigint)
returns table (cupo int, activos int)
language sql
stable
security definer
set search_path = ''
as $$
    select e.cupo,
           (select count(*)::int from public.miembros m where m.empresa_id = e.id and m.activo)
      from public.empresas e
     where e.id = empresa and public.es_admin_de(empresa)
$$;
revoke execute on function public.cupo_empresa(bigint) from public, anon;
grant execute on function public.cupo_empresa(bigint) to authenticated;

-- Un token nuevo: 256 bits al azar (gen_random_uuid usa el generador seguro);
-- en la base queda solo su sha256.
create or replace function public.token_nuevo()
returns text
language sql
volatile
set search_path = ''
as $$
    select replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '')
$$;
create or replace function public.hash_token(token text)
returns text
language sql
immutable
set search_path = ''
as $$
    select encode(sha256(convert_to(coalesce(token, ''), 'UTF8')), 'hex')
$$;
revoke execute on function public.token_nuevo(), public.hash_token(text)
    from public, anon, authenticated;

create or replace function public.contar_envio(p_tipo text, p_email text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  -- Un envío por vez: dos pedidos simultáneos no pasan juntos el límite.
  perform pg_advisory_xact_lock(hashtext('public.envios_mail'));
  if (select count(*) from public.envios_mail where created_at > now() - interval '1 day') >= 90 then
    raise exception 'Se llegó al límite de mails por hoy. Probá de nuevo mañana.'
      using errcode = '54000';
  end if;
  insert into public.envios_mail (tipo, destino) values (p_tipo, public.hash_token(lower(p_email)));
end;
$$;
revoke execute on function public.contar_envio(text, text) from public, anon, authenticated;

-- Invitar (MT-H3, MT-H4). Devuelve el token una sola vez, para el mail.
create or replace function public.crear_invitacion(p_email text, p_rol text default 'usuario',
                                                   p_empresa bigint default null)
returns table (id bigint, token text, email text, rol text, empresa text, vence timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_empresa bigint := coalesce(p_empresa, public.mi_empresa());
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_nombre text;
  v_cupo int;
  v_activos int;
  v_otra bigint;
  v_token text := public.token_nuevo();
  v_id bigint;
begin
  if (select auth.uid()) is null or v_empresa is null or not public.es_admin_de(v_empresa) then
    raise exception 'Solo un administrador de la empresa puede invitar.' using errcode = '42501';
  end if;
  select e.nombre, e.cupo into v_nombre, v_cupo from public.empresas e
   where e.id = v_empresa and not e.suspendida;
  if v_nombre is null then
    raise exception 'La empresa está suspendida: no se puede invitar.' using errcode = '23514';
  end if;
  if char_length(v_email) > 254 or v_email !~ '^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)+$' then
    raise exception 'Ese mail no es válido.' using errcode = '22023';
  end if;
  if p_rol not in ('admin', 'usuario') then
    raise exception 'El rol tiene que ser Usuario o Administrador.' using errcode = '22023';
  end if;
  -- D1: una sola empresa por usuario.
  select m.empresa_id into v_otra
    from public.miembros m join auth.users u on u.id = m.user_id
   where lower(u.email) = v_email;
  if v_otra is not null and v_otra <> v_empresa then
    raise exception 'Ese mail ya es usuario de otra empresa.' using errcode = '23505';
  elsif v_otra is not null then
    raise exception 'Ese mail ya es usuario de la empresa.' using errcode = '23505';
  end if;
  -- Una invitación pendiente por mail: la vencida se cancela sola.
  update public.invitaciones i set estado = 'cancelada', resuelta_en = now()
   where i.email = v_email and i.estado = 'pendiente' and i.vence < now();
  if exists (select 1 from public.invitaciones i
              where i.email = v_email and i.estado = 'pendiente' and i.empresa_id <> v_empresa) then
    raise exception 'Ese mail ya tiene una invitación pendiente de otra empresa.' using errcode = '23505';
  end if;
  if exists (select 1 from public.invitaciones i
              where i.email = v_email and i.estado = 'pendiente') then
    raise exception 'Ya hay una invitación pendiente para ese mail: usá «Reenviar».'
      using errcode = '23505';
  end if;
  -- D4: hay que tener lugar (las invitaciones pendientes no ocupan).
  select count(*) into v_activos from public.miembros m where m.empresa_id = v_empresa and m.activo;
  if v_activos >= v_cupo then
    raise exception 'Usaste % de % lugares: pedí más al super administrador o desactivá a alguien.',
      v_activos, v_cupo using errcode = '23514';
  end if;
  perform public.contar_envio('invitacion', v_email);
  insert into public.invitaciones (empresa_id, email, rol, token_hash)
  values (v_empresa, v_email, p_rol, public.hash_token(v_token))
  returning invitaciones.id into v_id;
  return query select v_id, v_token, v_email, p_rol, v_nombre, i.vence
                 from public.invitaciones i where i.id = v_id;
end;
$$;
revoke execute on function public.crear_invitacion(text, text, bigint) from public, anon;
grant execute on function public.crear_invitacion(text, text, bigint) to authenticated;

-- Reenviar: token nuevo y 7 días más (el link anterior deja de andar).
create or replace function public.renovar_invitacion(p_id bigint)
returns table (id bigint, token text, email text, rol text, empresa text, vence timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  inv public.invitaciones%rowtype;
  v_token text := public.token_nuevo();
  v_cupo int;
  v_activos int;
begin
  select * into inv from public.invitaciones i where i.id = p_id for update;
  if not found or not public.es_admin_de(inv.empresa_id) then
    raise exception 'No encontré esa invitación.' using errcode = '42501';
  end if;
  if inv.estado <> 'pendiente' then
    raise exception 'Esa invitación ya fue %.', inv.estado using errcode = '23514';
  end if;
  if inv.reservada_hasta > now() then
    raise exception 'La persona está aceptando esta invitación justo ahora. Probá de nuevo en unos minutos.'
      using errcode = '55006';
  end if;
  select e.cupo into v_cupo from public.empresas e where e.id = inv.empresa_id and not e.suspendida;
  if v_cupo is null then
    raise exception 'La empresa está suspendida: no se puede invitar.' using errcode = '23514';
  end if;
  select count(*) into v_activos from public.miembros m
   where m.empresa_id = inv.empresa_id and m.activo;
  if v_activos >= v_cupo then
    raise exception 'Usaste % de % lugares: pedí más al super administrador o desactivá a alguien.',
      v_activos, v_cupo using errcode = '23514';
  end if;
  perform public.contar_envio('invitacion', inv.email);
  update public.invitaciones i
     set token_hash = public.hash_token(v_token), vence = now() + interval '7 days',
         enviada_en = null
   where i.id = p_id;
  return query select i.id, v_token, i.email, i.rol, e.nombre, i.vence
                 from public.invitaciones i join public.empresas e on e.id = i.empresa_id
                where i.id = p_id;
end;
$$;
revoke execute on function public.renovar_invitacion(bigint) from public, anon;
grant execute on function public.renovar_invitacion(bigint) to authenticated;

create or replace function public.cancelar_invitacion(p_id bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  inv public.invitaciones%rowtype;
begin
  select * into inv from public.invitaciones i where i.id = p_id for update;
  if not found or not public.es_admin_de(inv.empresa_id) then
    raise exception 'No encontré esa invitación.' using errcode = '42501';
  end if;
  if inv.estado <> 'pendiente' then
    raise exception 'Esa invitación ya fue %.', inv.estado using errcode = '23514';
  end if;
  if inv.reservada_hasta > now() then
    raise exception 'La persona está aceptando esta invitación justo ahora. Probá de nuevo en unos minutos.'
      using errcode = '55006';
  end if;
  update public.invitaciones i set estado = 'cancelada', resuelta_en = now() where i.id = p_id;
end;
$$;
revoke execute on function public.cancelar_invitacion(bigint) from public, anon;
grant execute on function public.cancelar_invitacion(bigint) to authenticated;

-- La función que manda el mail anota que salió (solo el servidor).
create or replace function public.invitacion_enviada(p_id bigint)
returns void
language sql
security definer
set search_path = ''
as $$
    update public.invitaciones set enviada_en = now() where id = p_id
$$;
revoke execute on function public.invitacion_enviada(bigint) from public, anon, authenticated;
grant execute on function public.invitacion_enviada(bigint) to service_role;

-- Qué invitación es un link (para la pantalla «Elegí tu contraseña»): quien tiene
-- el link ve su mail, la empresa y si sigue vigente; nada más.
create or replace function public.ver_invitacion(p_token text)
returns table (email text, empresa text, estado text)
language sql
stable
security definer
set search_path = ''
as $$
    select i.email, e.nombre,
           case when i.estado = 'pendiente' and i.vence < now() then 'vencida' else i.estado end
      from public.invitaciones i join public.empresas e on e.id = i.empresa_id
     where i.token_hash = public.hash_token(p_token)
$$;
revoke execute on function public.ver_invitacion(text) from public;
grant execute on function public.ver_invitacion(text) to anon, authenticated;

-- Aceptar (MT-H5), en dos pasos que corre la función del servidor: revisar
-- (antes de crear la cuenta) y aceptar (con la cuenta ya creada, bajo bloqueo).
create or replace function public.revisar_invitacion(p_token text)
returns table (id bigint, email text, empresa_id bigint, rol text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  inv public.invitaciones%rowtype;
  v_otra bigint;
  v_activo boolean;
  v_cupo int;
  v_activos int;
  v_suspendida boolean;
begin
  select * into inv from public.invitaciones i where i.token_hash = public.hash_token(p_token);
  if not found then
    raise exception 'Este link de invitación no es válido. Pedile al administrador que te invite de nuevo.'
      using errcode = '22023';
  elsif inv.estado = 'cancelada' then
    raise exception 'Esta invitación fue cancelada. Pedile al administrador que te invite de nuevo.'
      using errcode = '22023';
  elsif inv.estado = 'aceptada' then
    raise exception 'Esta invitación ya se usó: entrá con tu mail y tu contraseña.'
      using errcode = '22023';
  elsif inv.vence < now() then
    raise exception 'Esta invitación venció. Pedile al administrador que te la reenvíe.'
      using errcode = '22023';
  end if;
  select e.cupo, e.suspendida into v_cupo, v_suspendida from public.empresas e where e.id = inv.empresa_id;
  if v_suspendida then
    raise exception 'La empresa está suspendida. Escribile al administrador de la plataforma.'
      using errcode = '23514';
  end if;
  select m.empresa_id, m.activo into v_otra, v_activo
    from public.miembros m join auth.users u on u.id = m.user_id
   where lower(u.email) = inv.email;
  if v_otra is not null and v_otra <> inv.empresa_id then
    raise exception 'Tu mail ya es usuario de otra empresa: un usuario pertenece a una sola.'
      using errcode = '23505';
  elsif v_otra is not null and v_activo then
    raise exception 'Ya sos usuario de la empresa: entrá con tu mail y tu contraseña.'
      using errcode = '23505';
  end if;
  select count(*) into v_activos from public.miembros m where m.empresa_id = inv.empresa_id and m.activo;
  if v_activos >= v_cupo then
    raise exception 'Tu empresa llegó a su cupo de usuarios: avisale al administrador. La invitación sigue pendiente.'
      using errcode = '23514';
  end if;
  return query select inv.id, inv.email, inv.empresa_id, inv.rol;
end;
$$;
revoke execute on function public.revisar_invitacion(text) from public, anon, authenticated;
grant execute on function public.revisar_invitacion(text) to service_role;

create or replace function public.aceptar_invitacion(p_token text, p_user uuid)
returns table (email text, empresa text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  inv record;
  v_mail text;
begin
  -- Bajo bloqueo de la invitación y de la empresa: vuelve a revisar todo.
  perform 1 from public.invitaciones i where i.token_hash = public.hash_token(p_token) for update;
  select * into inv from public.revisar_invitacion(p_token);
  perform 1 from public.empresas e where e.id = inv.empresa_id for update;
  select lower(u.email) into v_mail from auth.users u where u.id = p_user;
  if v_mail is distinct from inv.email then
    raise exception 'La cuenta no coincide con el mail de la invitación.' using errcode = '22023';
  end if;
  insert into public.miembros (user_id, empresa_id, rol, activo)
  values (p_user, inv.empresa_id, inv.rol, true)
  on conflict (user_id) do update set activo = true, rol = excluded.rol
   where public.miembros.empresa_id = excluded.empresa_id;
  update public.invitaciones i
     set estado = 'aceptada', user_id = p_user, resuelta_en = now(), reservada_hasta = null
   where i.id = inv.id;
  return query select inv.email, e.nombre from public.empresas e where e.id = inv.empresa_id;
end;
$$;
revoke execute on function public.aceptar_invitacion(text, uuid) from public, anon, authenticated;
grant execute on function public.aceptar_invitacion(text, uuid) to service_role;

-- Primer paso de aceptar: revisa el link y lo reserva 5 minutos, antes de que la
-- función del servidor cree la cuenta o le cambie la contraseña.
create or replace function public.reservar_invitacion(p_token text)
returns table (id bigint, email text, empresa_id bigint, rol text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  inv record;
  v_reservada timestamptz;
begin
  select i.reservada_hasta into v_reservada from public.invitaciones i
   where i.token_hash = public.hash_token(p_token) for update;
  select * into inv from public.revisar_invitacion(p_token);
  if v_reservada > now() then
    raise exception 'Ya se está aceptando esta invitación: esperá unos segundos y entrá con tu mail.'
      using errcode = '55006';
  end if;
  update public.invitaciones i set reservada_hasta = now() + interval '5 minutes' where i.id = inv.id;
  return query select inv.id, inv.email, inv.empresa_id, inv.rol;
end;
$$;
revoke execute on function public.reservar_invitacion(text) from public, anon, authenticated;
grant execute on function public.reservar_invitacion(text) to service_role;

create or replace function public.usuario_por_mail(p_email text)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
    select u.id from auth.users u where lower(u.email) = lower(btrim(p_email)) limit 1
$$;
revoke execute on function public.usuario_por_mail(text) from public, anon, authenticated;
grant execute on function public.usuario_por_mail(text) to service_role;

-- «Olvidé mi contraseña» (MT-H7): solo para usuarios activos, como mucho 3 por
-- hora para el mismo mail. Devuelve si corresponde mandar el mail; quien pide
-- nunca se entera de la respuesta (no revela qué mails tienen cuenta).
create or replace function public.puede_recuperar(p_email text)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_email text := lower(btrim(coalesce(p_email, '')));
begin
  -- El mismo bloqueo que contar_envio: el límite por hora tampoco se pasa con
  -- pedidos simultáneos.
  perform pg_advisory_xact_lock(hashtext('public.envios_mail'));
  if not exists (select 1 from public.miembros m
                   join auth.users u on u.id = m.user_id
                   join public.empresas e on e.id = m.empresa_id
                  where lower(u.email) = v_email and m.activo and not e.suspendida) then
    return false;
  end if;
  if (select count(*) from public.envios_mail
       where tipo = 'recuperacion' and destino = public.hash_token(v_email)
         and created_at > now() - interval '1 hour') >= 3 then
    return false;
  end if;
  perform public.contar_envio('recuperacion', v_email);
  return true;
exception when sqlstate '54000' then
  return false;
end;
$$;
revoke execute on function public.puede_recuperar(text) from public, anon, authenticated;
grant execute on function public.puede_recuperar(text) to service_role;

-- --------------------------------------------------------------------------- --
-- MT-1c · Panel de usuarios (#58)
-- --------------------------------------------------------------------------- --
-- El administrador ve a la gente de su empresa (con su mail, que vive en
-- auth.users) y la desactiva, reactiva o le cambia el rol. Reglas:
-- - la empresa conserva siempre al menos un administrador activo (MT-CA-10), y
--   nadie se desactiva a sí mismo (MT-H6);
-- - al super administrador no se lo toca desde el panel (solo por SQL);
-- - reactivar respeta el cupo (D4, D7; además lo cuida miembros_respeta_cupo).
-- Cada cambio bloquea la fila de la empresa: dos cambios simultáneos no dejan
-- a la empresa sin administradores.

create or replace function public.usuarios_empresa(empresa bigint)
returns table (user_id uuid, email text, rol text, activo boolean,
               ultimo_ingreso timestamptz, super_admin boolean, soy_yo boolean)
language sql
stable
security definer
set search_path = ''
as $$
    select m.user_id, lower(u.email), m.rol, m.activo, m.ultimo_ingreso,
           exists (select 1 from public.super_admins s where s.user_id = m.user_id),
           m.user_id = (select auth.uid())
      from public.miembros m join auth.users u on u.id = m.user_id
     where m.empresa_id = empresa and public.es_admin_de(empresa)
     order by m.activo desc, lower(u.email)
$$;
revoke execute on function public.usuarios_empresa(bigint) from public, anon;
grant execute on function public.usuarios_empresa(bigint) to authenticated;

-- Común a los tres cambios: valida quién pide y a quién, bajo bloqueo.
create or replace function public.miembro_a_gestionar(p_user uuid)
returns public.miembros
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.miembros%rowtype;
begin
  select * into m from public.miembros where user_id = p_user;
  if not found or not public.es_admin_de(m.empresa_id) then
    raise exception 'No encontré a ese usuario en tu empresa.' using errcode = '42501';
  end if;
  -- Bloquea la empresa (y después la fila): los cambios de una empresa van de a uno.
  perform 1 from public.empresas e where e.id = m.empresa_id for update;
  select * into m from public.miembros where user_id = p_user for update;
  -- Otra vez, ya con el bloqueo: mientras esperaba le pudieron quitar el rol.
  if not public.es_admin_de(m.empresa_id) then
    raise exception 'Ya no sos administrador de esta empresa.' using errcode = '42501';
  end if;
  if exists (select 1 from public.super_admins s where s.user_id = p_user) then
    raise exception 'Al super administrador no se lo cambia desde el panel.' using errcode = '42501';
  end if;
  return m;
end;
$$;
revoke execute on function public.miembro_a_gestionar(uuid) from public, anon, authenticated;

create or replace function public.queda_otro_admin(p_empresa bigint, p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (select 1 from public.miembros m
                    where m.empresa_id = p_empresa and m.user_id <> p_user
                      and m.rol = 'admin' and m.activo)
$$;
revoke execute on function public.queda_otro_admin(bigint, uuid) from public, anon, authenticated;

create or replace function public.desactivar_miembro(p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.miembros%rowtype := public.miembro_a_gestionar(p_user);
begin
  if p_user = (select auth.uid()) then
    raise exception 'No podés desactivarte a vos mismo: pedíselo a otro administrador.'
      using errcode = '23514';
  end if;
  if not m.activo then
    raise exception 'Ese usuario ya está desactivado.' using errcode = '23514';
  end if;
  if m.rol = 'admin' and not public.queda_otro_admin(m.empresa_id, p_user) then
    raise exception 'Es el único administrador activo: nombrá a otro antes de desactivarlo.'
      using errcode = '23514';
  end if;
  update public.miembros set activo = false where user_id = p_user;
end;
$$;
revoke execute on function public.desactivar_miembro(uuid) from public, anon;
grant execute on function public.desactivar_miembro(uuid) to authenticated;

create or replace function public.reactivar_miembro(p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.miembros%rowtype := public.miembro_a_gestionar(p_user);
  v_cupo int;
  v_activos int;
begin
  if m.activo then
    raise exception 'Ese usuario ya está activo.' using errcode = '23514';
  end if;
  select e.cupo into v_cupo from public.empresas e where e.id = m.empresa_id;
  select count(*) into v_activos from public.miembros x where x.empresa_id = m.empresa_id and x.activo;
  if v_activos >= v_cupo then
    raise exception 'Usaste % de % lugares: pedí más al super administrador o desactivá a alguien.',
      v_activos, v_cupo using errcode = '23514';
  end if;
  update public.miembros set activo = true where user_id = p_user;
end;
$$;
revoke execute on function public.reactivar_miembro(uuid) from public, anon;
grant execute on function public.reactivar_miembro(uuid) to authenticated;

create or replace function public.cambiar_rol_miembro(p_user uuid, p_rol text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  m public.miembros%rowtype := public.miembro_a_gestionar(p_user);
begin
  if p_rol not in ('admin', 'usuario') then
    raise exception 'El rol tiene que ser Usuario o Administrador.' using errcode = '22023';
  end if;
  if m.rol = p_rol then
    return;
  end if;
  if m.rol = 'admin' and m.activo and not public.queda_otro_admin(m.empresa_id, p_user) then
    raise exception 'Es el único administrador activo: nombrá a otro antes de quitarle el rol.'
      using errcode = '23514';
  end if;
  update public.miembros set rol = p_rol where user_id = p_user;
end;
$$;
revoke execute on function public.cambiar_rol_miembro(uuid, text) from public, anon;
grant execute on function public.cambiar_rol_miembro(uuid, text) to authenticated;

-- --------------------------------------------------------------------------- --
-- MT-1d · Panel de empresas (#58)
-- --------------------------------------------------------------------------- --
-- Solo el super administrador da de alta empresas, les cambia el nombre y el
-- cupo, y las suspende o reactiva. Nunca se borra una empresa. Su propia
-- empresa no se puede suspender (se quedaría afuera de la plataforma).

alter table public.empresas drop constraint if exists empresas_nombre_limpio;
alter table public.empresas add constraint empresas_nombre_limpio
    check (public.linea_limpia(nombre));

-- empresas_resumen(): al final, en F-05a (suma el espacio usado por los archivos).

create or replace function public.validar_empresa(p_nombre text, p_cupo int, p_id bigint default null)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_nombre text := public.limpiar_linea(coalesce(p_nombre, ''));
begin
  if not public.es_super_admin() then
    raise exception 'Solo el super administrador gestiona empresas.' using errcode = '42501';
  end if;
  if char_length(v_nombre) not between 2 and 120 then
    raise exception 'El nombre tiene que tener entre 2 y 120 caracteres.' using errcode = '22023';
  end if;
  if p_cupo is null or p_cupo not between 1 and 100 then
    raise exception 'El cupo tiene que ser de 1 a 100 usuarios.' using errcode = '22023';
  end if;
  if exists (select 1 from public.empresas e
              where lower(btrim(e.nombre)) = lower(v_nombre) and e.id is distinct from p_id) then
    raise exception 'Ya hay una empresa con ese nombre.' using errcode = '23505';
  end if;
  return v_nombre;
end;
$$;
revoke execute on function public.validar_empresa(text, int, bigint) from public, anon, authenticated;

-- MT-H2: alta. Arranca con los 18 rubros (empresas_sembrar_rubros) y sin usuarios.
create or replace function public.crear_empresa(p_nombre text, p_cupo int)
returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id bigint;
begin
  insert into public.empresas (nombre, cupo)
  values (public.validar_empresa(p_nombre, p_cupo), p_cupo)
  returning id into v_id;
  return v_id;
end;
$$;
revoke execute on function public.crear_empresa(text, int) from public, anon;
grant execute on function public.crear_empresa(text, int) to authenticated;

-- editar_empresa(): al final, en F-05a (también cambia el espacio).

-- Suspender (sus usuarios no entran; no se borra nada) o reactivar.
create or replace function public.suspender_empresa(p_id bigint, p_suspendida boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.es_super_admin() then
    raise exception 'Solo el super administrador gestiona empresas.' using errcode = '42501';
  end if;
  if p_id = public.mi_empresa() and p_suspendida then
    raise exception 'No podés suspender tu propia empresa: te quedarías afuera.' using errcode = '23514';
  end if;
  update public.empresas set suspendida = coalesce(p_suspendida, false) where id = p_id;
  if not found then
    raise exception 'No encontré esa empresa.' using errcode = '23503';
  end if;
end;
$$;
revoke execute on function public.suspender_empresa(bigint, boolean) from public, anon;
grant execute on function public.suspender_empresa(bigint, boolean) to authenticated;

-- --------------------------------------------------------------------------- --
-- F-05a · Fotos y documentos (#22)
-- --------------------------------------------------------------------------- --
-- Los archivos viven en Supabase Storage (bucket privado «archivos-obra», D6) y
-- cada uno tiene su fila en «archivos». Subir es en dos pasos: primero la fila
-- (estado «subiendo»: valida ruta, vínculo y espacio), después el objeto (las
-- políticas de Storage solo dejan subir a una ruta registrada así por quien
-- sube), y al final la fila pasa a «listo» (solo si el objeto existe) o a
-- «fallido». Nada se borra: se archiva (R5).

-- D4, D13: espacio por empresa, que fija el super administrador.
alter table public.empresas add column if not exists espacio_mb int not null default 500;
alter table public.empresas drop constraint if exists empresas_espacio_mb;
alter table public.empresas add constraint empresas_espacio_mb check (espacio_mb between 50 and 50000);

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('archivos-obra', 'archivos-obra', false, 52428800, array[
    'image/jpeg', 'image/png', 'image/webp', 'application/pdf',
    'application/msword', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    'application/vnd.ms-excel', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    'text/csv', 'image/vnd.dwg', 'image/vnd.dxf'])
on conflict (id) do update
    set public = false, file_size_limit = excluded.file_size_limit,
        allowed_mime_types = excluded.allowed_mime_types;

-- Extensión -> tipo MIME de lo que se guarda (las HEIC llegan ya convertidas a JPEG, D12).
create or replace function public.archivo_mime(ext text)
returns text
language sql
immutable
set search_path = ''
as $$
    select case ext
        when 'jpg' then 'image/jpeg' when 'png' then 'image/png' when 'webp' then 'image/webp'
        when 'pdf' then 'application/pdf' when 'doc' then 'application/msword'
        when 'docx' then 'application/vnd.openxmlformats-officedocument.wordprocessingml.document'
        when 'xls' then 'application/vnd.ms-excel'
        when 'xlsx' then 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
        when 'csv' then 'text/csv' when 'dwg' then 'image/vnd.dwg' when 'dxf' then 'image/vnd.dxf'
    end
$$;

create table if not exists public.archivos (
    id                  bigint generated always as identity primary key,
    obra_id             bigint not null references public.obras (id) on delete cascade,
    tipo                text not null check (tipo in
                            ('Foto', 'Plano', 'Permiso', 'Contrato', 'Comprobante', 'Cotización', 'Otro')),
    nombre              text not null check (char_length(nombre) between 1 and 200),
    ruta                text not null unique,
    extension           text not null check (public.archivo_mime(extension) is not null),
    mime                text not null,
    tamano_bytes        bigint not null check (tamano_bytes between 1 and 52428800),
    descripcion         text check (descripcion is null or char_length(descripcion) <= 500),
    fecha               date not null default (now() at time zone 'America/Argentina/Buenos_Aires')::date,
    bitacora_id         bigint references public.bitacora (id) on delete cascade,
    gasto_id            bigint references public.gastos (id) on delete cascade,
    presupuesto_item_id bigint references public.presupuesto_items (id) on delete cascade,
    estado              text not null default 'subiendo' check (estado in ('subiendo', 'listo', 'fallido')),
    archivado           boolean not null default false,
    autor               text,
    creado_por          uuid not null references auth.users (id) default auth.uid(),
    created_at          timestamptz not null default now(),
    -- D9: a la obra y, como mucho, a una nota, un gasto o un ítem.
    constraint archivos_un_vinculo check (num_nonnulls(bitacora_id, gasto_id, presupuesto_item_id) <= 1),
    constraint archivos_mime check (mime = public.archivo_mime(extension)),
    constraint archivos_textos_limpios check (public.linea_limpia(nombre) and public.texto_limpio(descripcion))
);
create index if not exists archivos_obra_idx on public.archivos (obra_id, fecha desc);
create index if not exists archivos_bitacora_idx on public.archivos (bitacora_id) where bitacora_id is not null;
create index if not exists archivos_gasto_idx on public.archivos (gasto_id) where gasto_id is not null;
create index if not exists archivos_item_idx on public.archivos (presupuesto_item_id) where presupuesto_item_id is not null;
alter table public.archivos enable row level security;

-- Lo que ocupa una empresa: todo menos lo que falló (los archivados también:
-- no se borra nada). Lo que quedó «subiendo» más de una hora no cuenta.
create or replace function public.espacio_usado_empresa(empresa bigint)
returns bigint
language sql
stable
security definer
set search_path = ''
as $$
    -- Todo objeto que está en Storage cuenta, en cualquier estado (también uno que se
    -- subió y nunca se confirmó): así abandonar subidas no libera espacio. Una subida
    -- en curso reserva su tamaño mientras su ventana (una hora) sigue abierta.
    select coalesce(sum(case
             when s.tamano is not null then greatest(s.tamano, a.tamano_bytes)
             when a.estado = 'subiendo' and a.created_at > now() - interval '1 hour' then a.tamano_bytes
             else 0 end), 0)::bigint
      from public.archivos a
      join public.obras o on o.id = a.obra_id
      left join lateral (select coalesce((so.metadata ->> 'size')::bigint, 0) as tamano
                           from storage.objects so
                          where so.bucket_id = 'archivos-obra' and so.name = a.ruta) s on true
     where o.empresa_id = empresa
$$;
revoke execute on function public.espacio_usado_empresa(bigint) from public, anon, authenticated;

-- «Usaste X MB de Y MB» de la empresa que se está viendo.
create or replace function public.espacio_archivos()
returns table (usado_bytes bigint, espacio_mb int)
language sql
stable
security definer
set search_path = ''
as $$
    select public.espacio_usado_empresa(e.id), e.espacio_mb
      from public.empresas e where e.id = public.empresa_visible()
$$;
revoke execute on function public.espacio_archivos() from public, anon;
grant execute on function public.espacio_archivos() to authenticated;

-- Alta (paso 1): ruta, vínculo de la misma obra y espacio, bajo bloqueo de la empresa.
create or replace function public.archivo_nuevo()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_empresa bigint;
  v_espacio int;
  v_usado bigint;
  v_obra bigint;
  v_anulado boolean;
  claims json := nullif(current_setting('request.jwt.claims', true), '')::json;
begin
  select o.empresa_id into v_empresa from public.obras o where o.id = new.obra_id;
  if v_empresa is null then
    raise exception 'La obra no existe.' using errcode = '23503';
  end if;
  if new.ruta !~ ('^' || v_empresa || '/' || new.obra_id
                  || '/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.' || new.extension || '$') then
    raise exception 'La ruta del archivo no es válida.' using errcode = '22023';
  end if;
  if new.bitacora_id is not null then
    select b.obra_id into v_obra from public.bitacora b where b.id = new.bitacora_id;
    if v_obra is distinct from new.obra_id then
      raise exception 'Esa nota es de otra obra.' using errcode = '23514';
    end if;
  elsif new.gasto_id is not null then
    select g.obra_id, g.anulado into v_obra, v_anulado from public.gastos g where g.id = new.gasto_id;
    if v_obra is distinct from new.obra_id then
      raise exception 'Ese gasto es de otra obra.' using errcode = '23514';
    elsif v_anulado then
      raise exception 'Ese gasto fue anulado.' using errcode = '23514';
    end if;
  elsif new.presupuesto_item_id is not null then
    select i.obra_id, i.anulado into v_obra, v_anulado
      from public.presupuesto_items i where i.id = new.presupuesto_item_id;
    if v_obra is distinct from new.obra_id then
      raise exception 'Ese ítem es de otra obra.' using errcode = '23514';
    elsif v_anulado then
      raise exception 'Ese ítem fue borrado.' using errcode = '23514';
    end if;
  end if;
  select e.espacio_mb into v_espacio from public.empresas e where e.id = v_empresa for update;
  v_usado := public.espacio_usado_empresa(v_empresa);
  if v_usado + new.tamano_bytes > v_espacio::bigint * 1048576 then
    raise exception 'No hay espacio: la empresa usó % MB de % MB. Archivá o pedí más espacio al super administrador.',
      round(v_usado / 1048576.0, 1), v_espacio using errcode = '54000';
  end if;
  new.estado := 'subiendo';
  new.archivado := false;
  new.created_at := now();
  if claims is not null and claims ->> 'role' is distinct from 'service_role' then
    new.creado_por := (select auth.uid());
    new.autor := nullif(claims ->> 'email', '');
  end if;
  return new;
end;
$$;
revoke execute on function public.archivo_nuevo() from public, anon, authenticated;
drop trigger if exists archivos_nuevo on public.archivos;
create trigger archivos_nuevo
    before insert on public.archivos
    for each row execute function public.archivo_nuevo();

-- Cambios: «subiendo» -> «listo» (solo si el objeto está en Storage, con ese
-- tamaño) o «fallido», y solo quien lo subió; archivar solo lo que está listo.
create or replace function public.archivo_cambio()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tamano bigint;
begin
  if new.estado is distinct from old.estado then
    if old.estado <> 'subiendo' or new.estado not in ('listo', 'fallido') then
      raise exception 'Ese archivo ya está %.', old.estado using errcode = '23514';
    end if;
    if old.creado_por is distinct from (select auth.uid()) then
      raise exception 'Solo quien sube el archivo lo confirma.' using errcode = '42501';
    end if;
    if new.estado = 'listo' and old.created_at <= now() - interval '1 hour' then
      raise exception 'La subida venció: volvé a subir el archivo.' using errcode = '23514';
    end if;
    if new.estado = 'listo' then
      select coalesce((o.metadata ->> 'size')::bigint, old.tamano_bytes) into v_tamano
        from storage.objects o where o.bucket_id = 'archivos-obra' and o.name = old.ruta;
      if v_tamano is null then
        raise exception 'El archivo no llegó a Storage.' using errcode = '23514';
      elsif v_tamano <> old.tamano_bytes then
        raise exception 'El archivo que llegó no es el que se registró.' using errcode = '23514';
      end if;
    end if;
  end if;
  if new.archivado is distinct from old.archivado and new.estado <> 'listo' then
    raise exception 'Solo se archiva un archivo ya subido.' using errcode = '23514';
  end if;
  return new;
end;
$$;
revoke execute on function public.archivo_cambio() from public, anon, authenticated;
drop trigger if exists archivos_cambio on public.archivos;
create trigger archivos_cambio
    before update on public.archivos
    for each row execute function public.archivo_cambio();

drop policy if exists "archivos: equipo lee" on public.archivos;
create policy "archivos: equipo lee" on public.archivos
    -- Lo que no terminó de subirse (subiendo, fallido) lo ve solo quien lo sube.
    for select to authenticated
    using (public.obra_visible(obra_id) and (estado = 'listo' or creado_por = (select auth.uid())));
drop policy if exists "archivos: equipo sube" on public.archivos;
create policy "archivos: equipo sube" on public.archivos
    for insert to authenticated
    with check (public.obra_editable(obra_id) and creado_por = (select auth.uid()));
drop policy if exists "archivos: equipo edita" on public.archivos;
create policy "archivos: equipo edita" on public.archivos
    for update to authenticated
    using (public.obra_editable(obra_id)) with check (public.obra_editable(obra_id));
revoke all on public.archivos from anon;
revoke update, delete, truncate, references, trigger on public.archivos from authenticated;
grant update (tipo, descripcion, archivado, estado) on public.archivos to authenticated;

-- Storage: se lee lo de la empresa visible; se sube solo a una ruta registrada
-- en «archivos» (estado «subiendo») por quien sube. Sin UPDATE ni DELETE.
create or replace function public.archivo_legible(ruta text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (select 1 from public.archivos a
                    where a.ruta = archivo_legible.ruta and a.estado = 'listo'
                      and public.obra_visible(a.obra_id))
$$;
create or replace function public.archivo_subible(ruta text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (select 1 from public.archivos a
                    where a.ruta = archivo_subible.ruta and a.estado = 'subiendo'
                      and a.created_at > now() - interval '1 hour'
                      and a.creado_por = (select auth.uid()) and public.obra_editable(a.obra_id))
$$;
revoke execute on function public.archivo_legible(text), public.archivo_subible(text) from public, anon;
grant execute on function public.archivo_legible(text), public.archivo_subible(text) to authenticated;

drop policy if exists "archivos-obra: el equipo lee" on storage.objects;
create policy "archivos-obra: el equipo lee" on storage.objects
    for select to authenticated
    using (bucket_id = 'archivos-obra' and public.archivo_legible(name));
drop policy if exists "archivos-obra: se sube lo registrado" on storage.objects;
create policy "archivos-obra: se sube lo registrado" on storage.objects
    for insert to authenticated
    with check (bucket_id = 'archivos-obra' and public.archivo_subible(name));

-- 🗂️ Empresas con el espacio (antes en MT-1d).
drop function if exists public.empresas_resumen();
create or replace function public.empresas_resumen()
returns table (id bigint, nombre text, cupo int, suspendida boolean, activos int,
               administradores int, pendientes int, es_la_mia boolean, created_at timestamptz,
               espacio_mb int, usado_bytes bigint)
language sql
stable
security definer
set search_path = ''
as $$
    select e.id, e.nombre, e.cupo, e.suspendida,
           (select count(*)::int from public.miembros m where m.empresa_id = e.id and m.activo),
           (select count(*)::int from public.miembros m
             where m.empresa_id = e.id and m.activo and m.rol = 'admin'),
           (select count(*)::int from public.invitaciones i
             where i.empresa_id = e.id and i.estado = 'pendiente' and i.vence >= now()),
           e.id = public.mi_empresa(),
           e.created_at,
           e.espacio_mb,
           public.espacio_usado_empresa(e.id)
      from public.empresas e
     where public.es_super_admin()
     order by lower(e.nombre)
$$;
revoke execute on function public.empresas_resumen() from public, anon;
grant execute on function public.empresas_resumen() to authenticated;

-- Nombre, cupo y espacio. Un cupo menor que los activos se acepta: no se
-- desactiva a nadie, pero no se puede sumar gente hasta bajar (D7). Un espacio
-- menor que lo usado también: no se borra nada, pero no se sube más.
drop function if exists public.editar_empresa(bigint, text, int);
create or replace function public.editar_empresa(p_id bigint, p_nombre text, p_cupo int,
                                                 p_espacio_mb int default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_nombre text;
begin
  perform 1 from public.empresas where id = p_id for update;
  if not found then
    raise exception 'No encontré esa empresa.' using errcode = '23503';
  end if;
  v_nombre := public.validar_empresa(p_nombre, p_cupo, p_id);
  if p_espacio_mb is not null and p_espacio_mb not between 50 and 50000 then
    raise exception 'El espacio tiene que ser de 50 a 50.000 MB.' using errcode = '22023';
  end if;
  update public.empresas
     set nombre = v_nombre, cupo = p_cupo, espacio_mb = coalesce(p_espacio_mb, espacio_mb)
   where id = p_id;
end;
$$;
revoke execute on function public.editar_empresa(bigint, text, int, int) from public, anon;
grant execute on function public.editar_empresa(bigint, text, int, int) to authenticated;

revoke truncate, references, trigger on all tables in schema public from anon, authenticated;
