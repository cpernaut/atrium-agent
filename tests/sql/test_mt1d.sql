-- MT-1d · Panel de empresas (#58) en un Postgres real.
-- Corre después de test_mt1c.sql: e es super administrador (Atrium Studio), a es
-- administrador de Atrium Studio y c, f2 y f3 están activos en «Otra SA».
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

-- ----- solo el super administrador (MT-H2) -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.ok(not exists (select 1 from public.empresas_resumen()),
  'MT-H2: un administrador de empresa no ve el panel de empresas');
select pg_temp.falla($$select public.crear_empresa('Intrusa SA', 5)$$, '42501');
select pg_temp.falla(format('select public.editar_empresa(%s, %L, 50)', :atrium, 'Atrium Studio'), '42501');
select pg_temp.falla(format('select public.suspender_empresa(%s, true)', :otra), '42501');
select pg_temp.falla(format('update public.empresas set cupo = 99 where id = %s', :atrium), '42501');
select pg_temp.ok(true, 'MT-H2: ni crear, ni editar, ni suspender empresas salteando la app');
reset role;

-- ----- alta (MT-CA-4) -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select public.crear_empresa('  Constructora   Sur ', 3) as nueva \gset
select pg_temp.ok(
  (select nombre = 'Constructora Sur' and cupo = 3 and activos = 0 and not suspendida
     from public.empresas_resumen() where id = :nueva),
  'MT-CA-4: el super administrador crea una empresa con cupo 3 y aparece con 0 de 3');
reset role;
select pg_temp.ok((select count(*) from public.rubros where empresa_id = :nueva) = 18,
  'MT-CA-5: la empresa nueva arranca con los 18 rubros');
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select pg_temp.falla($$select public.crear_empresa('constructora sur', 3)$$, '23505');
select pg_temp.falla($$select public.crear_empresa('X', 3)$$, '22023');
select pg_temp.falla($$select public.crear_empresa('Otra Más', 0)$$, '22023');
select pg_temp.falla($$select public.crear_empresa('Otra Más', 101)$$, '22023');
select pg_temp.ok(true, 'MT-H2: nombre obligatorio y único (sin importar mayúsculas), cupo de 1 a 100');

-- ----- editar: nombre y cupo (D7, MT-CA-13) -----
select public.editar_empresa(:nueva, 'Constructora del Sur', 5);
select pg_temp.ok((select nombre = 'Constructora del Sur' and cupo = 5 from public.empresas_resumen() where id = :nueva),
  'MT-H2: se cambian el nombre y el cupo');
select pg_temp.falla(format('select public.editar_empresa(%s, %L, 5)', :nueva, 'Otra SA'), '23505');
select public.editar_empresa(:otra, 'Otra SA', 2);
select pg_temp.ok((select activos = 3 and cupo = 2 from public.empresas_resumen() where id = :otra),
  'D7: un cupo menor que los activos se acepta y no desactiva a nadie');
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000c');
select pg_temp.falla($$select * from public.crear_invitacion('alguien@otra.test')$$, '23514');
select pg_temp.ok(true, 'D7: pero no se puede sumar a nadie hasta bajar de ese número');
reset role;

-- ----- suspender (MT-H2, MT-CA-9) -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select pg_temp.falla(format('select public.suspender_empresa(%s, true)', :atrium), '23514');
select pg_temp.ok(true, 'MT-H2: el super administrador no puede suspender su propia empresa');
select public.suspender_empresa(:otra, true);
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000c');
select pg_temp.ok(
  (select count(*) from public.obras) = 0 and not exists (select 1 from public.mi_membresia() where not suspendida),
  'MT-CA-9: con la empresa suspendida sus usuarios no ven nada');
reset role;
select pg_temp.ok((select count(*) from public.obras where empresa_id = :otra) > 0,
  'MT-H2: suspender no borra nada');
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select public.suspender_empresa(:otra, false);
select public.editar_empresa(:otra, 'Otra SA', 3);
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000c');
select pg_temp.ok((select count(*) from public.obras) > 0,
  'MT-H2: al reactivarla, sus usuarios vuelven a ver sus datos');
reset role;
select pg_temp.falla($$update public.empresas set nombre = E'Ojo​SA' where nombre = 'Otra SA'$$, '23514');
select pg_temp.ok(true, '#53: el nombre de una empresa se guarda limpio (sin caracteres invisibles)');
