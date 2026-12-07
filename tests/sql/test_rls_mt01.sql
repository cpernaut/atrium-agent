-- MT-01 · Multiempresa (#58): aislamiento por empresa en un Postgres real.
-- Corre después de test_rls_f03.sql, sobre los mismos datos (todo en Atrium Studio).
\set ON_ERROR_STOP 1

create function pg_temp.como(rol text, uid text) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claims',
    case when uid is null then '{"role":"anon"}'
         else json_build_object('sub', uid, 'role', rol,
                                'email', right(uid, 1) || '@atrium.test')::text end, false);
  execute format('set role %I', rol);
end $$;

create function pg_temp.falla(sql text, esperado text) returns void language plpgsql as $$
begin
  begin
    execute sql;
  exception when others then
    if sqlstate = esperado then return; end if;
    raise exception 'FALLÓ: «%» dio % (%), se esperaba %', sql, sqlstate, sqlerrm, esperado;
  end;
  raise exception 'FALLÓ: «%» se ejecutó y tenía que ser rechazado (%)', sql, esperado;
end $$;

create function pg_temp.ok(condicion boolean, que text) returns void language plpgsql as $$
begin
  if not condicion then raise exception 'FALLÓ: %', que; end if;
  raise notice 'OK  %', que;
end $$;

-- ----- preparación (sin login) -----
-- c: usuario de «Otra SA». d: usuario desactivado de Atrium. e: super administrador.
insert into auth.users values
  ('00000000-0000-0000-0000-00000000000c', 'c@atrium.test'),
  ('00000000-0000-0000-0000-00000000000d', 'd@atrium.test'),
  ('00000000-0000-0000-0000-00000000000e', 'e@atrium.test');
insert into public.empresas (nombre, cupo) values ('Otra SA', 3);
insert into public.miembros (user_id, empresa_id) values
  ('00000000-0000-0000-0000-00000000000c', (select id from public.empresas where nombre = 'Otra SA')),
  ('00000000-0000-0000-0000-00000000000d', (select id from public.empresas where nombre = 'Atrium Studio')),
  ('00000000-0000-0000-0000-00000000000e', (select id from public.empresas where nombre = 'Atrium Studio'));
update public.miembros set activo = false where user_id = '00000000-0000-0000-0000-00000000000d';
insert into public.super_admins (user_id) values ('00000000-0000-0000-0000-00000000000e');

select pg_temp.ok(
  (select count(*) from public.miembros m join public.empresas e on e.id = m.empresa_id
    where e.nombre = 'Atrium Studio'
      and m.user_id in ('00000000-0000-0000-0000-00000000000a', '00000000-0000-0000-0000-00000000000b')) = 2
  and not exists (select 1 from public.obras o join public.empresas e on e.id = o.empresa_id
                   where e.nombre <> 'Atrium Studio')
  and not exists (select 1 from public.proveedores p join public.empresas e on e.id = p.empresa_id
                   where e.nombre <> 'Atrium Studio'),
  'MT-CA-3: migración: los usuarios y datos que ya existían quedan en Atrium Studio');
select pg_temp.ok(
  (select count(*) from public.rubros r join public.empresas e on e.id = r.empresa_id
    where e.nombre = 'Otra SA') = 18,
  'MT-H1: una empresa nueva arranca con sus 18 rubros');

create temp table ids_atrium as
select (select id from public.obras o where o.empresa_id = (select id from public.empresas where nombre = 'Atrium Studio') order by id limit 1) as obra,
       (select id from public.rubros r where r.empresa_id = (select id from public.empresas where nombre = 'Atrium Studio') order by id limit 1) as rubro,
       (select id from public.proveedores p where p.empresa_id = (select id from public.empresas where nombre = 'Atrium Studio') order by id limit 1) as proveedor,
       (select id from public.empresas where nombre = 'Atrium Studio') as empresa;
grant select on ids_atrium to authenticated, anon;

-- ----- c, de otra empresa, no ve nada de Atrium -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000c');
select pg_temp.ok(
  (select count(*) from public.obras) = 0 and (select count(*) from public.bitacora) = 0
  and (select count(*) from public.presupuesto_items) = 0 and (select count(*) from public.gastos) = 0
  and (select count(*) from public.proveedores) = 0
  and (select count(*) from public.proveedor_calificaciones) = 0
  and (select count(*) from public.rubros) = 18
  and (select count(*) from public.empresas) = 1,
  'MT-CA-1: un usuario de otra empresa no ve obras, bitácora, presupuesto, gastos, proveedores ni calificaciones de Atrium; ve sus rubros');
select pg_temp.falla($$insert into public.obras (nombre, empresa_id) select 'Intrusa', empresa from ids_atrium$$, '42501');
select pg_temp.falla($$insert into public.bitacora (obra_id, nota) select obra, 'x' from ids_atrium$$, '42501');
select pg_temp.falla($$insert into public.presupuesto_items (obra_id, rubro_id, monto, moneda)
  select obra, rubro, 1, 'ARS' from ids_atrium$$, '42501');
update public.obras set nombre = 'Hackeada' where id = (select obra from ids_atrium);
update public.proveedores set nombre = 'Hackeado' where id = (select proveedor from ids_atrium);
insert into public.obras (nombre) values ('Obra de Otra');
select pg_temp.ok(
  (select count(*) from public.obras where nombre = 'Obra de Otra') = 1,
  'MT-H1: un usuario crea obras en su empresa sin indicarla');
select pg_temp.falla($$insert into public.presupuesto_items (obra_id, rubro_id, monto, moneda)
  select (select id from public.obras where nombre = 'Obra de Otra'), rubro, 1, 'ARS' from ids_atrium$$, '23514');
insert into public.presupuesto_items (obra_id, rubro_id, descripcion, monto, moneda)
select (select id from public.obras where nombre = 'Obra de Otra'),
       (select id from public.rubros order by id limit 1), 'Ítem de Otra', 100, 'ARS';
select pg_temp.falla($$insert into public.gastos (presupuesto_item_id, descripcion, monto, moneda, proveedor_id)
  select (select id from public.presupuesto_items where descripcion = 'Ítem de Otra'), 'x', 10, 'ARS', proveedor
    from ids_atrium$$, '23514');
select pg_temp.falla($$insert into public.proveedores (nombre, rubro_ids) select 'Prov de Otra', array[rubro] from ids_atrium$$, '23503');
select pg_temp.falla($$insert into public.proveedor_calificaciones (proveedor_id, estrellas)
  select proveedor, 5 from ids_atrium$$, '42501');
select pg_temp.falla($$update public.obras set empresa_id = (select empresa from ids_atrium)
  where nombre = 'Obra de Otra'$$, '42501');
select pg_temp.falla($$insert into public.miembros (user_id, empresa_id)
  select '00000000-0000-0000-0000-00000000000c', empresa from ids_atrium$$, '42501');
select pg_temp.falla($$update public.empresas set cupo = 100$$, '42501');
select pg_temp.falla($$insert into public.super_admins values ('00000000-0000-0000-0000-00000000000c')$$, '42501');
select pg_temp.falla($$select public.ver_empresa((select empresa from ids_atrium))$$, '42501');
select pg_temp.ok(
  (select empresa = 'Otra SA' and rol = 'usuario' and not super_admin from public.mi_membresia(true)),
  'MT-H7: mi_membresia devuelve la empresa y el rol');
reset role;
select pg_temp.ok(
  (select nombre from public.obras where id = (select obra from ids_atrium)) <> 'Hackeada'
  and (select nombre from public.proveedores where id = (select proveedor from ids_atrium)) <> 'Hackeado'
  and (select empresa_id from public.obras where nombre = 'Obra de Otra')
      = (select id from public.empresas where nombre = 'Otra SA')
  and (select ultimo_ingreso is not null from public.miembros
        where user_id = '00000000-0000-0000-0000-00000000000c'),
  'MT-CA-1: no puede crear, editar ni calificar en Atrium, ni usar sus rubros o proveedores, ni cambiar la empresa, su rol, el cupo o hacerse super administrador');

-- ----- a, de Atrium, no ve lo de Otra -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.ok(
  not exists (select 1 from public.obras where nombre = 'Obra de Otra')
  and not exists (select 1 from public.presupuesto_items where descripcion = 'Ítem de Otra')
  and (select count(*) from public.empresas) = 1,
  'MT-CA-1: y al revés: Atrium no ve los datos de Otra SA');
reset role;

-- ----- d, desactivado, y empresa suspendida -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000d');
select pg_temp.ok(
  (select count(*) from public.obras) = 0 and (select count(*) from public.rubros) = 0
  and (select not activo from public.mi_membresia()),
  'MT-CA-9: un usuario desactivado no ve nada y mi_membresia lo dice');
select pg_temp.falla($$insert into public.obras (nombre) values ('De desactivado')$$, '42501');
reset role;
update public.empresas set suspendida = true where nombre = 'Otra SA';
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000c');
select pg_temp.ok(
  (select count(*) from public.obras) = 0 and (select suspendida from public.mi_membresia()),
  'MT-CA-9: con la empresa suspendida, sus usuarios no ven nada');
reset role;
update public.empresas set suspendida = false where nombre = 'Otra SA';

-- ----- e, super administrador: lee todas, escribe solo en la suya -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select pg_temp.ok((select count(*) from public.empresas) = 2 and (select super_admin from public.mi_membresia()),
  'MT-H2: el super administrador ve todas las empresas');
select public.ver_empresa((select id from public.empresas where nombre = 'Otra SA'));
select pg_temp.ok(
  exists (select 1 from public.obras where nombre = 'Obra de Otra')
  and not exists (select 1 from public.obras o where o.id = (select obra from ids_atrium))
  and (select vista = 'Otra SA' from public.mi_membresia()),
  'MT-CA-12 / D2: el super administrador mira los datos de otra empresa');
select pg_temp.falla($$insert into public.obras (nombre) values ('Del super admin')$$, '42501');
update public.obras set nombre = 'Editada por super' where nombre = 'Obra de Otra';
select public.ver_empresa((select empresa from ids_atrium));
insert into public.obras (nombre) values ('Del super admin en Atrium');
reset role;
select pg_temp.ok(
  exists (select 1 from public.obras where nombre = 'Obra de Otra')
  and (select empresa_id from public.obras where nombre = 'Del super admin en Atrium')
      = (select empresa from ids_atrium),
  'MT-CA-12 / D2: mirando otra empresa no puede escribir; de vuelta en la suya, sí');

-- Un super administrador desactivado, con una vista elegida, no ve nada.
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select public.ver_empresa((select id from public.empresas where nombre = 'Otra SA'));
reset role;
update public.miembros set activo = false where user_id = '00000000-0000-0000-0000-00000000000e';
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select pg_temp.ok(
  (select count(*) from public.obras) = 0 and (select count(*) from public.rubros) = 0,
  'MT-CA-9: un super administrador desactivado tampoco ve nada, aunque tuviera otra empresa elegida');
reset role;
update public.empresas set suspendida = true where id = (select empresa from ids_atrium);
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select pg_temp.ok((select count(*) from public.obras) = 0,
  'MT-CA-9: ni con su empresa suspendida');
reset role;
update public.empresas set suspendida = false where id = (select empresa from ids_atrium);
update public.miembros set activo = true where user_id = '00000000-0000-0000-0000-00000000000e';

-- El super administrador es administrador de su empresa.
select pg_temp.ok(
  (select rol from public.miembros where user_id = '00000000-0000-0000-0000-00000000000e') = 'admin',
  'MT-01: el super administrador queda como administrador de su empresa');

-- Desactivado, tampoco lee empresas ni miembros ajenos.
update public.miembros set activo = false where user_id = '00000000-0000-0000-0000-00000000000e';
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select pg_temp.ok(
  (select count(*) from public.empresas) = 0
  and (select count(*) from public.miembros
        where user_id <> '00000000-0000-0000-0000-00000000000e') = 0
  and not public.es_super_admin(),
  'MT-CA-9: un super administrador desactivado no lee empresas ni miembros');
select pg_temp.falla($$select public.ver_empresa(1)$$, '42501');
reset role;
update public.miembros set activo = true where user_id = '00000000-0000-0000-0000-00000000000e';

-- ----- sin login -----
select pg_temp.como('anon', null);
select pg_temp.falla($$select * from public.empresas$$, '42501');
select pg_temp.falla($$select * from public.miembros$$, '42501');
select pg_temp.falla($$select * from public.mi_membresia()$$, '42501');
reset role;
select pg_temp.ok(
  not exists (select 1 from pg_tables t, (values ('anon'), ('authenticated')) r(rol)
               where t.schemaname = 'public'
                 and (has_table_privilege(r.rol, format('public.%I', t.tablename), 'TRUNCATE')
                      or has_table_privilege(r.rol, format('public.%I', t.tablename), 'TRIGGER'))),
  'MT-01: ningún cliente (con o sin login) puede vaciar una tabla con TRUNCATE');
select pg_temp.ok(
  not has_table_privilege('authenticated', 'public.miembros', 'INSERT')
  and not has_table_privilege('authenticated', 'public.empresas', 'UPDATE')
  and has_table_privilege('authenticated', 'public.miembros', 'SELECT'),
  'MT-01: empresas y miembros son de solo lectura para la app');
