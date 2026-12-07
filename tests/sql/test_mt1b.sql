-- MT-1b · Invitaciones y contraseña (#58) en un Postgres real.
-- Corre después de test_rls_mt01.sql: Atrium Studio (cupo 10) con a, b (usuarios),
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

-- ----- preparación -----
update public.miembros set rol = 'admin' where user_id = '00000000-0000-0000-0000-00000000000a';
select id as otra from public.empresas where nombre = 'Otra SA' \gset

-- ----- quién puede invitar (MT-CA-11) -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000b');
select pg_temp.falla($$select * from public.crear_invitacion('x@atrium.test')$$, '42501');
select pg_temp.ok((select count(*) from public.invitaciones) = 0,
  'MT-CA-11: un usuario que no es administrador no puede invitar ni ver invitaciones');
reset role;

-- ----- invitar (MT-H4) -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select token as tok1, id as inv1 from public.crear_invitacion('  Nuevo@Atrium.test ', 'usuario') \gset
select pg_temp.ok(
  char_length(:'tok1') = 64
  and (select email = 'nuevo@atrium.test' and estado = 'pendiente'
              and vence > now() + interval '6 days 23 hours'
         from public.invitaciones where id = :inv1),
  'MT-H4: el administrador invita; el mail queda en minúsculas y la invitación vence a los 7 días');
select pg_temp.ok(not has_column_privilege('authenticated', 'public.invitaciones', 'token_hash', 'SELECT'),
  'MT-H4: la app nunca puede leer el token de una invitación');
select pg_temp.falla($$select * from public.crear_invitacion('nuevo@atrium.test')$$, '23505');
select pg_temp.falla($$select * from public.crear_invitacion('c@atrium.test')$$, '23505');
select pg_temp.falla($$select * from public.crear_invitacion('b@atrium.test')$$, '23505');
select pg_temp.falla($$select * from public.crear_invitacion('no es un mail')$$, '22023');
select pg_temp.falla($$select * from public.crear_invitacion('x@atrium.test', 'dueño')$$, '22023');
select pg_temp.falla(format('select * from public.crear_invitacion(%L, %L, %s)',
                            'x@atrium.test', 'usuario', :otra), '42501');
select pg_temp.ok(true,
  'MT-H4: no se repite una invitación pendiente, ni se invita a quien ya es usuario (de esta u otra empresa, D1), ni a otra empresa');
select pg_temp.falla($$insert into public.invitaciones (empresa_id, email, token_hash) values (1, 'z@atrium.test', 'x')$$, '42501');
select pg_temp.falla(format('update public.invitaciones set vence = now() + interval ''1 year'' where id = %s', :inv1), '42501');
select pg_temp.ok(true, 'MT-H4: las invitaciones no se crean ni se cambian salteando las funciones');
reset role;

-- ----- super administrador invita al administrador de otra empresa (MT-H3) -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select token as tok_admin, id as inv_admin
  from public.crear_invitacion('jefe@otra.test', 'admin', :otra) \gset
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000c');
select pg_temp.ok((select count(*) from public.invitaciones) = 0,
  'MT-H3: el super administrador invita al administrador de otra empresa; sus usuarios no la ven');
reset role;

-- ----- cupo (MT-CA-6, D4): solo cuentan los activos -----
update public.empresas set cupo = 2 where id = :otra;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select id as inv_otra2 from public.crear_invitacion('otro@otra.test', 'usuario', :otra) \gset
select pg_temp.ok(true, 'MT-CA-6: con 1 activo, 1 invitación pendiente y cupo 2 se puede invitar');
reset role;
update public.empresas set cupo = 1 where id = :otra;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select pg_temp.falla(format('select * from public.crear_invitacion(%L, %L, %s)',
                            'tercero@otra.test', 'usuario', :otra), '23514');
select pg_temp.falla(format('select * from public.renovar_invitacion(%s)', :inv_otra2), '23514');
select pg_temp.ok(true, 'MT-CA-6: con el cupo lleno no se puede invitar ni reenviar');
reset role;

-- ----- el link (MT-H5) -----
select pg_temp.como('anon', null);
select pg_temp.ok(
  (select email = 'nuevo@atrium.test' and empresa = 'Atrium Studio' and estado = 'pendiente'
     from public.ver_invitacion(:'tok1'))
  and not exists (select 1 from public.ver_invitacion('inventado')),
  'MT-H5: el link muestra el mail y la empresa; un link inventado no muestra nada');
select pg_temp.falla($$select * from public.invitaciones$$, '42501');
select pg_temp.falla(format('select * from public.revisar_invitacion(%L)', :'tok1'), '42501');
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.falla(format('select * from public.aceptar_invitacion(%L, %L)', :'tok1',
                            '00000000-0000-0000-0000-00000000000a'), '42501');
select pg_temp.ok(true, 'MT-H5: aceptar una invitación solo lo hace el servidor, nunca un usuario');
reset role;

-- MT-CA-7: si al aceptar el cupo está lleno, no se activa y la invitación sigue pendiente.
set role service_role;
select pg_temp.falla(format('select * from public.revisar_invitacion(%L)', :'tok_admin'), '23514');
reset role;
insert into auth.users values ('00000000-0000-0000-0000-0000000000f2', 'jefe@otra.test');
set role service_role;
select pg_temp.falla(format('select * from public.aceptar_invitacion(%L, %L)', :'tok_admin',
                            '00000000-0000-0000-0000-0000000000f2'), '23514');
reset role;
select pg_temp.ok(
  (select estado from public.invitaciones where id = :inv_admin) = 'pendiente'
  and not exists (select 1 from public.miembros where user_id = '00000000-0000-0000-0000-0000000000f2'),
  'MT-CA-7: con el cupo lleno al aceptar no se activa a nadie y la invitación sigue pendiente');
update public.empresas set cupo = 3 where id = :otra;

-- Aceptar.
insert into auth.users values ('00000000-0000-0000-0000-0000000000f1', 'nuevo@atrium.test');
set role service_role;
select pg_temp.falla(format('select * from public.aceptar_invitacion(%L, %L)', :'tok1',
                            '00000000-0000-0000-0000-0000000000f2'), '22023');
select pg_temp.ok(
  (select empresa = 'Atrium Studio' from public.aceptar_invitacion(:'tok1', '00000000-0000-0000-0000-0000000000f1')),
  'MT-H5: aceptar suma al usuario a su empresa (solo con la cuenta del mail invitado)');
reset role;
select pg_temp.ok(
  (select activo and rol = 'usuario' from public.miembros where user_id = '00000000-0000-0000-0000-0000000000f1')
  and (select estado = 'aceptada' and user_id = '00000000-0000-0000-0000-0000000000f1'
         from public.invitaciones where id = :inv1),
  'MT-H5: el invitado queda activo con su rol y la invitación, aceptada');
set role service_role;
select pg_temp.falla(format('select * from public.revisar_invitacion(%L)', :'tok1'), '22023');
select pg_temp.ok(true, 'MT-CA-8: un link ya usado no sirve de nuevo');
select * from public.aceptar_invitacion(:'tok_admin', '00000000-0000-0000-0000-0000000000f2') \g /dev/null
reset role;
select pg_temp.ok(
  (select rol = 'admin' from public.miembros where user_id = '00000000-0000-0000-0000-0000000000f2'),
  'MT-CA-5: el administrador invitado entra como administrador de su empresa');

-- ----- vencida, cancelada y reenviada (MT-CA-8, D8) -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select token as tok_v, id as inv_v from public.crear_invitacion('vence@atrium.test') \gset
select token as tok_c, id as inv_c from public.crear_invitacion('cancela@atrium.test') \gset
select public.cancelar_invitacion(:inv_c);
select pg_temp.falla(format('select public.cancelar_invitacion(%s)', :inv_c), '23514');
reset role;
update public.invitaciones set vence = now() - interval '1 minute' where id = :inv_v;
select pg_temp.como('anon', null);
select pg_temp.ok(
  (select estado from public.ver_invitacion(:'tok_v')) = 'vencida'
  and (select estado from public.ver_invitacion(:'tok_c')) = 'cancelada',
  'MT-CA-8: el link dice si la invitación venció o fue cancelada');
reset role;
set role service_role;
select pg_temp.falla(format('select * from public.revisar_invitacion(%L)', :'tok_v'), '22023');
select pg_temp.falla(format('select * from public.revisar_invitacion(%L)', :'tok_c'), '22023');
select pg_temp.ok(true, 'MT-CA-8: un link vencido o cancelado no crea ningún usuario');
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select token as tok_v2 from public.renovar_invitacion(:inv_v) \gset
reset role;
select pg_temp.como('anon', null);
select pg_temp.ok(
  (select estado from public.ver_invitacion(:'tok_v2')) = 'pendiente'
  and not exists (select 1 from public.ver_invitacion(:'tok_v')),
  'D8: «Reenviar» da 7 días más con un link nuevo; el anterior deja de andar');
reset role;
-- Invitar de nuevo un mail con la invitación vencida la reemplaza.
update public.invitaciones set vence = now() - interval '1 minute' where id = :inv_v;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select id as inv_v3 from public.crear_invitacion('vence@atrium.test') \gset
reset role;
select pg_temp.ok((select estado from public.invitaciones where id = :inv_v) = 'cancelada',
  'D8: invitar de nuevo un mail con la invitación vencida la reemplaza');

-- ----- el cupo también lo cuida la base (D4) -----
update public.empresas set cupo = 2 where id = :otra;
insert into auth.users values ('00000000-0000-0000-0000-0000000000f3', 'f3@otra.test');
select pg_temp.falla(format(
  'insert into public.miembros (user_id, empresa_id) values (%L, %s)',
  '00000000-0000-0000-0000-0000000000f3', :otra), '23514');
update public.empresas e set cupo = (select count(*) from public.miembros m where m.empresa_id = e.id and m.activo)
 where nombre = 'Atrium Studio';
select pg_temp.falla($$update public.miembros set activo = true
                       where user_id = '00000000-0000-0000-0000-00000000000d'$$, '23514');
update public.empresas set cupo = 10 where nombre = 'Atrium Studio';
select pg_temp.ok(true, 'D4: la base no deja pasar el cupo de usuarios activos, venga de donde venga el alta');
update public.empresas set cupo = 3 where id = :otra;

-- ----- olvidé mi contraseña (MT-H7) -----
set role service_role;
select pg_temp.ok(
  public.puede_recuperar(' A@atrium.test ')
  and not public.puede_recuperar('nadie@atrium.test')
  and not public.puede_recuperar('d@atrium.test'),
  'MT-H7: el link para elegir otra contraseña solo sale para usuarios activos');
select public.puede_recuperar('a@atrium.test') \g /dev/null
select public.puede_recuperar('a@atrium.test') \g /dev/null
select pg_temp.ok(not public.puede_recuperar('a@atrium.test'),
  'MT-H7: como mucho 3 mails de recuperación por hora para el mismo mail');
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.falla($$select public.puede_recuperar('a@atrium.test')$$, '42501');
select pg_temp.falla($$select * from public.envios_mail$$, '42501');
reset role;

-- ----- mientras se acepta, la invitación está reservada -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select token as tok_r, id as inv_r from public.crear_invitacion('reserva@atrium.test') \gset
reset role;
set role service_role;
select * from public.reservar_invitacion(:'tok_r') \g /dev/null
select pg_temp.falla(format('select * from public.reservar_invitacion(%L)', :'tok_r'), '55006');
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.falla(format('select public.cancelar_invitacion(%s)', :inv_r), '55006');
select pg_temp.falla(format('select * from public.renovar_invitacion(%s)', :inv_r), '55006');
reset role;
insert into auth.users values ('00000000-0000-0000-0000-0000000000f4', 'reserva@atrium.test');
set role service_role;
select * from public.aceptar_invitacion(:'tok_r', '00000000-0000-0000-0000-0000000000f4') \g /dev/null
reset role;
select pg_temp.ok(
  (select estado = 'aceptada' and reservada_hasta is null from public.invitaciones where id = :inv_r),
  'MT-H5: mientras se crea la cuenta la invitación queda reservada: no se cancela, no se reenvía ni se acepta dos veces');
update public.miembros set activo = false where user_id = '00000000-0000-0000-0000-0000000000f4';

-- ----- límite diario de mails (D9: Resend gratis manda 100 por día) -----
insert into public.envios_mail (tipo, destino) select 'invitacion', 'x' from generate_series(1, 90);
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.falla($$select * from public.crear_invitacion('limite@atrium.test')$$, '54000');
reset role;
select pg_temp.ok(not exists (select 1 from public.invitaciones where email = 'limite@atrium.test'),
  'D9: pasado el límite diario de mails no se invita (y no queda nada a medias)');
delete from public.envios_mail where destino = 'x';
