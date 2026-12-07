-- F-05a · Fotos y documentos (#22) en un Postgres real.
-- Corre después de test_mt1d.sql: a es administrador de Atrium Studio, b usuario de
-- Atrium Studio, c de «Otra SA» y e super administrador.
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

-- ----- preparación: una obra de Atrium con nota, ítem y gasto, y otra obra -----
select id as atrium from public.empresas where nombre = 'Atrium Studio' \gset
insert into public.obras (nombre, empresa_id) values ('[F05] Casa', :atrium) returning id as obra \gset
insert into public.obras (nombre, empresa_id) values ('[F05] Otra obra', :atrium) returning id as obra2 \gset
insert into public.bitacora (obra_id, nota) values (:obra2, 'Nota de la otra obra') returning id as nota2 \gset
insert into public.bitacora (obra_id, nota) values (:obra, 'Hormigonado') returning id as nota \gset
insert into public.presupuesto_items (obra_id, rubro_id, monto, moneda)
  values (:obra, (select id from public.rubros where empresa_id = :atrium and nombre = 'Otros'), 1000, 'ARS')
  returning id as item \gset
insert into public.gastos (presupuesto_item_id, fecha, descripcion, monto, moneda)
  values (:item, current_date, 'Hierro', 100, 'ARS') returning id as gasto \gset
select gen_random_uuid() as u1, gen_random_uuid() as u2, gen_random_uuid() as u3 \gset

create function pg_temp.alta(obra bigint, ruta text, ext text, tamano bigint, extra text default '')
returns bigint language plpgsql as $$
declare v_id bigint;
begin
  execute format('insert into public.archivos (obra_id, tipo, nombre, ruta, extension, mime, tamano_bytes%s)
                  values (%s, %L, %L, %L, %L, public.archivo_mime(%L), %s%s) returning id',
                 case when extra = '' then '' else ', ' || split_part(extra, '=', 1) end,
                 obra, 'Foto', 'foto.' || ext, ruta, ext, ext, tamano,
                 case when extra = '' then '' else ', ' || split_part(extra, '=', 2) end)
    into v_id;
  return v_id;
end $$;
grant execute on all functions in schema pg_temp to public;

-- ----- alta en dos pasos (R4) -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.alta(:obra, :atrium || '/' || :obra || '/' || :'u1' || '.jpg', 'jpg', 1000) as a1 \gset
select pg_temp.ok(
  (select estado = 'subiendo' and autor = 'a@atrium.test' and not archivado from public.archivos where id = :a1),
  'F-05-CA-1: el alta queda «subiendo», firmada por quien sube');
insert into storage.objects (bucket_id, name, metadata)
  values ('archivos-obra', :atrium || '/' || :obra || '/' || :'u1' || '.jpg', '{"size": 1000}');
update public.archivos set estado = 'listo' where id = :a1;
select pg_temp.ok((select estado from public.archivos where id = :a1) = 'listo',
  'F-05-CA-1: con el objeto en Storage pasa a «listo»');

-- La ruta la arma la app, pero la base la controla.
select pg_temp.falla(format('select pg_temp.alta(%s, %L, ''jpg'', 10)', :obra, :atrium || '/' || :obra || '/x.jpg'), '22023');
select pg_temp.falla(format('select pg_temp.alta(%s, %L, ''jpg'', 10)', :obra,
                            :atrium || '/' || :obra2 || '/' || gen_random_uuid() || '.jpg'), '22023');
select pg_temp.falla(format('select pg_temp.alta(%s, %L, ''pdf'', 10)', :obra,
                            :atrium || '/' || :obra || '/' || gen_random_uuid() || '.jpg'), '22023');
select pg_temp.ok(true, 'R4: la ruta tiene que ser empresa/obra/uuid.extensión, de esa misma obra');

-- R1, R2: formatos y tamaño también en la base.
select pg_temp.falla(format('select pg_temp.alta(%s, %L, ''svg'', 10)', :obra,
                            :atrium || '/' || :obra || '/' || gen_random_uuid() || '.svg'), '23502');
select pg_temp.falla(format('select pg_temp.alta(%s, %L, ''pdf'', 52428801)', :obra,
                            :atrium || '/' || :obra || '/' || gen_random_uuid() || '.pdf'), '23514');
select pg_temp.falla(format($q$insert into public.archivos (obra_id, tipo, nombre, ruta, extension, mime, tamano_bytes)
                              values (%s, 'Foto', 'x.pdf', %L, 'pdf', 'image/jpeg', 10)$q$,
                            :obra, :atrium || '/' || :obra || '/' || gen_random_uuid() || '.pdf'), '23514');
select pg_temp.ok(true, 'F-05-CA-6: la base rechaza SVG, más de 50 MB y un tipo que no coincide con la extensión');

-- D9: vínculo de la misma obra y uno solo.
select pg_temp.falla(format('select pg_temp.alta(%s, %L, ''jpg'', 10, %L)', :obra,
  :atrium || '/' || :obra || '/' || gen_random_uuid() || '.jpg', 'bitacora_id=' || :nota2), '23514');
select pg_temp.falla(format($q$insert into public.archivos (obra_id, tipo, nombre, ruta, extension, mime, tamano_bytes, bitacora_id, gasto_id)
                              values (%s, 'Foto', 'x.jpg', %L, 'jpg', 'image/jpeg', 10, %s, %s)$q$,
                            :obra, :atrium || '/' || :obra || '/' || gen_random_uuid() || '.jpg', :nota, :gasto), '23514');
select pg_temp.alta(:obra, :atrium || '/' || :obra || '/' || gen_random_uuid() || '.pdf', 'pdf', 10, 'gasto_id=' || :gasto) \g /dev/null
select pg_temp.ok(true, 'D9: un archivo se vincula a una sola cosa, y de su misma obra');

-- R7 (SEG-01): nombre limpio.
select pg_temp.falla(format($q$insert into public.archivos (obra_id, tipo, nombre, ruta, extension, mime, tamano_bytes)
                              values (%s, 'Foto', E'foto​.jpg', %L, 'jpg', 'image/jpeg', 10)$q$,
                            :obra, :atrium || '/' || :obra || '/' || gen_random_uuid() || '.jpg'), '23514');
select pg_temp.ok(true, 'R7: el nombre se guarda limpio (sin caracteres invisibles)');

-- ----- Storage: solo se sube a una ruta registrada por quien sube -----
select pg_temp.falla(format($q$insert into storage.objects (bucket_id, name) values ('archivos-obra', %L)$q$,
                            :atrium || '/' || :obra || '/' || gen_random_uuid() || '.jpg'), '42501');
select pg_temp.alta(:obra, :atrium || '/' || :obra || '/' || :'u2' || '.pdf', 'pdf', 2000) as a2 \gset
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000b');
select pg_temp.falla(format($q$insert into storage.objects (bucket_id, name) values ('archivos-obra', %L)$q$,
                            :atrium || '/' || :obra || '/' || :'u2' || '.pdf'), '42501');
-- B ni siquiera ve la fila (no está lista): su cambio no toca nada.
update public.archivos set estado = 'listo' where id = :a2;
reset role;
select pg_temp.ok((select estado from public.archivos where id = :a2) = 'subiendo',
  'R4: en Storage solo se sube a una ruta registrada, y solo quien la registró la confirma');
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.falla(format($q$update public.archivos set estado = 'listo' where id = %s$q$, :a2), '23514');
insert into storage.objects (bucket_id, name, metadata)
  values ('archivos-obra', :atrium || '/' || :obra || '/' || :'u2' || '.pdf', '{"size": 999}');
select pg_temp.falla(format($q$update public.archivos set estado = 'listo' where id = %s$q$, :a2), '23514');
update public.archivos set estado = 'fallido' where id = :a2;
select pg_temp.falla(format($q$update public.archivos set estado = 'listo' where id = %s$q$, :a2), '23514');
select pg_temp.ok(true, 'F-05-CA-9: no queda «listo» un archivo que no llegó (o llegó otro); el fallido queda fallido');

-- ----- leer: el equipo sí, otra empresa y sin login no -----
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000b');
select pg_temp.ok(
  (select count(*) from public.archivos where id = :a1) = 1
  and (select count(*) from storage.objects where name = :atrium || '/' || :obra || '/' || :'u1' || '.jpg') = 1,
  'F-05-CA-1: el equipo de la empresa ve el archivo y lo puede descargar');
select pg_temp.ok(
  (select count(*) from public.archivos where id = :a2) = 0
  and (select count(*) from storage.objects where name = :atrium || '/' || :obra || '/' || :'u2' || '.pdf') = 0,
  'Revisión #67: un compañero no ve ni descarga un archivo fallido aunque haya llegado a Storage');
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.ok((select count(*) from public.archivos where id = :a2) = 1
  and (select count(*) from storage.objects where name = :atrium || '/' || :obra || '/' || :'u2' || '.pdf') = 0,
  'Revisión #67: quien lo subió ve su fila fallida, pero tampoco la descarga');
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000c');
select pg_temp.ok(
  (select count(*) from public.archivos) = 0 and (select count(*) from storage.objects) = 0,
  'MT-CA-1: otra empresa no ve ni descarga archivos');
select pg_temp.falla(format('select pg_temp.alta(%s, %L, ''jpg'', 10)', :obra,
                            :atrium || '/' || :obra || '/' || gen_random_uuid() || '.jpg'), '42501');
reset role;
select pg_temp.como('anon', null);
select pg_temp.falla('select count(*) from public.archivos', '42501');
select pg_temp.ok((select count(*) from storage.objects) = 0, 'LIVE: sin login no se ve nada del bucket');
reset role;

-- ----- archivar (R5) y lo que no se puede cambiar -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000b');
update public.archivos set archivado = true where id = :a1;
select pg_temp.ok((select archivado from public.archivos where id = :a1), 'F-05-CA-8: el equipo archiva un archivo');
update public.archivos set archivado = false where id = :a1;
select pg_temp.falla(format('delete from public.archivos where id = %s', :a1), '42501');
select pg_temp.falla(format($q$update public.archivos set ruta = 'x' where id = %s$q$, :a1), '42501');
update storage.objects set name = 'x' where name = :atrium || '/' || :obra || '/' || :'u1' || '.jpg';
delete from storage.objects where name = :atrium || '/' || :obra || '/' || :'u1' || '.jpg';
select pg_temp.ok(true, 'R5: ni la fila ni el objeto se borran o reemplazan (sin UPDATE ni DELETE en Storage)');
reset role;
select pg_temp.ok((select count(*) from storage.objects where name = :atrium || '/' || :obra || '/' || :'u1' || '.jpg') = 1,
  'R5: el objeto sigue en Storage');

-- ----- espacio por empresa (D4, D13) -----
update public.empresas set espacio_mb = 50 where id = :atrium;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.alta(:obra, :atrium || '/' || :obra || '/' || :'u3' || '.pdf', 'pdf', 40 * 1048576) as a3 \gset
select pg_temp.falla(format('select pg_temp.alta(%s, %L, ''pdf'', %s)', :obra,
                            :atrium || '/' || :obra || '/' || gen_random_uuid() || '.pdf', 20 * 1048576), '54000');
select pg_temp.ok(
  (select usado_bytes > 40 * 1048576 and espacio_mb = 50 from public.espacio_archivos()),
  'D13: no se sube más de lo que tiene la empresa, y se ve cuánto usó');
update public.archivos set estado = 'fallido' where id = :a3;
select pg_temp.alta(:obra, :atrium || '/' || :obra || '/' || gen_random_uuid() || '.pdf', 'pdf', 20 * 1048576) \g /dev/null
select pg_temp.ok(true, 'D13: lo que falló no ocupa espacio');
reset role;
update public.empresas set espacio_mb = 500 where id = :atrium;

-- Revisión PR #67: una subida vencida no se sube ni se confirma, y lo que llegó a
-- Storage sigue ocupando espacio aunque nunca se haya confirmado.
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select gen_random_uuid() as u4, gen_random_uuid() as u5 \gset
select pg_temp.alta(:obra, :atrium || '/' || :obra || '/' || :'u4' || '.pdf', 'pdf', 1048576) as a4 \gset
select pg_temp.alta(:obra, :atrium || '/' || :obra || '/' || :'u5' || '.pdf', 'pdf', 1048576) as a5 \gset
insert into storage.objects (bucket_id, name, metadata)
  values ('archivos-obra', :atrium || '/' || :obra || '/' || :'u4' || '.pdf', '{"size": 1048576}');
select usado_bytes as antes from public.espacio_archivos() \gset
reset role;
update public.archivos set created_at = now() - interval '2 hours' where id in (:a4, :a5);
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.falla(format($q$insert into storage.objects (bucket_id, name) values ('archivos-obra', %L)$q$,
                            :atrium || '/' || :obra || '/' || :'u5' || '.pdf'), '42501');
select pg_temp.falla(format('update public.archivos set estado = ''listo'' where id = %s', :a4), '23514');
select pg_temp.ok(
  (select usado_bytes from public.espacio_archivos()) = :antes - 1048576,
  'Revisión #67: vencida la hora no se sube ni se confirma; lo que llegó a Storage sigue contando y solo se libera lo que nunca llegó');
reset role;

-- ----- 🗂️ Empresas: el espacio lo fija el super administrador -----
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000e');
select public.editar_empresa(:atrium, 'Atrium Studio', 10, 2000);
select pg_temp.ok(
  (select espacio_mb = 2000 and usado_bytes > 0 from public.empresas_resumen() where id = :atrium),
  'D13: el super administrador fija el espacio y ve cuánto usa cada empresa');
select pg_temp.falla(format('select public.editar_empresa(%s, %L, 10, 10)', :atrium, 'Atrium Studio'), '22023');
reset role;
select pg_temp.como('authenticated', '00000000-0000-0000-0000-00000000000a');
select pg_temp.falla(format('select public.editar_empresa(%s, %L, 10, 50000)', :atrium, 'Atrium Studio'), '42501');
reset role;
update public.empresas set espacio_mb = 500 where id = :atrium;
