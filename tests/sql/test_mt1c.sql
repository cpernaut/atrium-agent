-- MT-1c · Panel de usuarios (#58) en un Postgres real.
-- Corre después de test_mt1b.sql: Atrium Studio con a (admin), b, f1 (usuarios),
-- d y f4 (desactivados) y e (super administrador); «Otra SA» con c (usuario) y f2 (admin).
-- d (desactivado) y e (super administrador); «Otra SA» (cupo 3) con c.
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

grant execute on all functions in schema pg_temp to public;

select id as otra from public.empresas where nombre = 'Otra SA' \gset
select id as atrium from public.empresas where nombre = 'Atrium Studio' \gset

-- ----- quién ve el panel (MT-CA-11) -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000b');
select pg_temp.ok(not exists (select 1 from public.usuarios_empresa(:atrium)),
  'MT-CA-11: un usuario que no es administrador no ve la lista de usuarios');
select pg_temp.falla($$select public.desactivar_miembro('00000000-0000-0000-0000-0000000000f1')$$, '42501');
select pg_temp.falla($$select public.cambiar_rol_miembro('00000000-0000-0000-0000-00000000000b', 'admin')$$, '42501');
select pg_temp.ok(true, 'MT-CA-11: ni desactivar ni cambiarse el rol salteando la app');
reset role;

select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.ok(
  (select count(*) from public.usuarios_empresa(:atrium)) = 6
  and (select email = 'nuevo@atrium.test' from public.usuarios_empresa(:atrium)
        where user_id = '00000000-0000-0000-0000-0000000000f1')
  and (select soy_yo from public.usuarios_empresa(:atrium) where user_id = '00000000-0000-0000-0000-00000000000a')
  and (select super_admin from public.usuarios_empresa(:atrium) where user_id = '00000000-0000-0000-0000-00000000000e')
  and not exists (select 1 from public.usuarios_empresa(:otra)),
  'MT-H6: el administrador ve a toda la gente de su empresa (con su mail), y de ninguna otra');

-- ----- desactivar y reactivar (MT-H6) -----
select public.desactivar_miembro('00000000-0000-0000-0000-0000000000f1');
select pg_temp.ok(
  not (select activo from public.usuarios_empresa(:atrium) where user_id = '00000000-0000-0000-0000-0000000000f1'),
  'MT-H6: el administrador desactiva a un usuario');
select pg_temp.falla($$select public.desactivar_miembro('00000000-0000-0000-0000-0000000000f1')$$, '23514');
select public.reactivar_miembro('00000000-0000-0000-0000-0000000000f1');
select pg_temp.ok(
  (select activo from public.usuarios_empresa(:atrium) where user_id = '00000000-0000-0000-0000-0000000000f1'),
  'MT-H6: y lo reactiva');
select pg_temp.falla($$select public.desactivar_miembro('00000000-0000-0000-0000-00000000000e')$$, '42501');
select pg_temp.falla($$select public.cambiar_rol_miembro('00000000-0000-0000-0000-00000000000e', 'usuario')$$, '42501');
select pg_temp.ok(true, 'MT-H6: al super administrador no se lo desactiva ni se le quita el rol desde el panel');
select pg_temp.falla($$select public.desactivar_miembro('00000000-0000-0000-0000-00000000000c')$$, '42501');
select pg_temp.ok(true, 'MT-H6: un administrador no toca a la gente de otra empresa');
reset role;

-- D7, MT-CA-13: con el cupo lleno no se reactiva a nadie (y bajar el cupo no desactiva a nadie).
update public.empresas e set cupo = 1 where id = :atrium;
select pg_temp.ok(
  (select count(*) from public.miembros where empresa_id = :atrium and activo) > 1,
  'MT-CA-13: bajar el cupo por debajo de los activos no desactiva a nadie');
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.falla($$select public.reactivar_miembro('00000000-0000-0000-0000-00000000000d')$$, '23514');
select pg_temp.ok(true, 'MT-CA-13: pero con el cupo lleno no se puede reactivar');
reset role;
update public.empresas set cupo = 10 where id = :atrium;

-- ----- el último administrador (MT-CA-10) -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-0000000000f2');
select pg_temp.falla($$select public.desactivar_miembro('00000000-0000-0000-0000-0000000000f2')$$, '23514');
select pg_temp.falla($$select public.cambiar_rol_miembro('00000000-0000-0000-0000-0000000000f2', 'usuario')$$, '23514');
select pg_temp.ok(true, 'MT-CA-10: el único administrador activo no puede desactivarse ni quitarse el rol');
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.falla($$select public.desactivar_miembro('00000000-0000-0000-0000-00000000000a')$$, '23514');
reset role;
select pg_temp.ok((select activo from public.miembros where user_id = '00000000-0000-0000-0000-00000000000a'),
  'MT-H6: nadie se desactiva a sí mismo, aunque haya otro administrador');
select pg_temp.como('authenticated', '00000000-0000-0000-0000-0000000000f2');
select public.cambiar_rol_miembro('00000000-0000-0000-0000-00000000000c', 'admin');
select public.cambiar_rol_miembro('00000000-0000-0000-0000-0000000000f2', 'usuario');
reset role;
select pg_temp.ok(
  (select rol from public.miembros where user_id = '00000000-0000-0000-0000-00000000000c') = 'admin'
  and (select rol from public.miembros where user_id = '00000000-0000-0000-0000-0000000000f2') = 'usuario',
  'MT-H6 (D5): un administrador nombra a otro y después puede dejar de serlo');
select pg_temp.como('authenticated', '00000000-0000-0000-0000-0000000000f2');
select pg_temp.ok(not exists (select 1 from public.usuarios_empresa(:otra)),
  'MT-H6: quien deja de ser administrador deja de ver el panel');
reset role;

-- El super administrador gestiona cualquier empresa.
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select public.cambiar_rol_miembro('00000000-0000-0000-0000-0000000000f2', 'admin');
reset role;
select pg_temp.ok((select rol from public.miembros where user_id = '00000000-0000-0000-0000-0000000000f2') = 'admin',
  'MT-H6: el super administrador gestiona los usuarios de cualquier empresa');
select pg_temp.falla($$select public.cambiar_rol_miembro('00000000-0000-0000-0000-0000000000f2', 'dueño')$$, '22023');
