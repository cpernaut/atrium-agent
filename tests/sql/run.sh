#!/usr/bin/env bash
# Run supabase_schema.sql on a fresh local Postgres database (twice, to prove it
# is idempotent) and then the security checks. Usage:
#   PGHOST=/path/to/socket PGPORT=5432 PGUSER=postgres tests/sql/run.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
DB="atrium_schema_test"
PSQL=(psql -X -q -v ON_ERROR_STOP=1)
# Every line «OK …» or «FALLÓ …» also goes to the run's Summary page in GitHub.
SALIDA=$(mktemp)
resumen() {
  [ -n "${GITHUB_STEP_SUMMARY:-}" ] || return 0
  {
    echo "## Esquema y seguridad en Postgres"
    echo
    if grep -q "FALL\|ERROR" "$SALIDA" || [ "$1" != 0 ]; then
      echo "**❌ Falló un chequeo**"
    else
      echo "**✅ Todos los chequeos pasaron** · $(grep -c '^OK' "$SALIDA") chequeos"
    fi
    echo
    echo "| | Qué se verifica |"
    echo "|---|---|"
    sed -n 's/^OK  */| ✅ | /p; s/^FALLÓ: */| ❌ | /p; s/^.*ERROR: */| ❌ | /p' "$SALIDA" \
      | sed 's/$/ |/'
    if [ "$1" != 0 ] && ! grep -q "FALL\|ERROR" "$SALIDA"; then
      echo "| ❌ | El script se cortó con código $1: ver el log del paso |"
    fi
  } >> "$GITHUB_STEP_SUMMARY"
}

principal() {
"${PSQL[@]}" -d postgres -c "drop database if exists $DB" -c "create database $DB encoding 'UTF8' lc_collate 'C.UTF-8' lc_ctype 'C.UTF-8' template template0" >/dev/null 2>&1
"${PSQL[@]}" -d "$DB" -f tests/sql/supabase_stub.sql >/dev/null
# Base como estaba antes de #35, con datos: obras, un ítem y gastos sin ítem.
"${PSQL[@]}" -d "$DB" -f tests/sql/esquema_antes_35.sql 2>/dev/null
"${PSQL[@]}" -d "$DB" -f tests/sql/datos_antes_35.sql >/dev/null
# Actualización: el esquema nuevo migra esos datos (y se puede correr varias veces).
"${PSQL[@]}" -d "$DB" -f supabase_schema.sql 2>/dev/null
"${PSQL[@]}" -d "$DB" -f supabase_schema.sql 2>/dev/null
echo "OK  actualización desde el esquema anterior a #35, con datos, dos veces sin errores"
# #37: renombrar un proveedor migrado y volver a correr el esquema no recrea el nombre viejo.
"${PSQL[@]}" -d "$DB" -c "update public.proveedores set nombre = 'Hierros del Sur' where nombre = 'Hierros Sur'" >/dev/null
"${PSQL[@]}" -d "$DB" -f supabase_schema.sql 2>/dev/null
# Instalación desde cero (proyecto nuevo), también dos veces.
"${PSQL[@]}" -d postgres -c "drop database if exists ${DB}_nuevo" -c "create database ${DB}_nuevo encoding 'UTF8' lc_collate 'C.UTF-8' lc_ctype 'C.UTF-8' template template0" >/dev/null 2>&1
"${PSQL[@]}" -d "${DB}_nuevo" -f tests/sql/supabase_stub.sql >/dev/null
# Proyecto nuevo de verdad: todavía sin usuarios.
"${PSQL[@]}" -d "${DB}_nuevo" -c "delete from auth.users" >/dev/null
"${PSQL[@]}" -d "${DB}_nuevo" -f supabase_schema.sql 2>/dev/null
# MT-01: un usuario creado después de instalar no queda en ninguna empresa al volver a correrlo.
"${PSQL[@]}" -d "${DB}_nuevo" -c "insert into auth.users values ('00000000-0000-0000-0000-0000000000f1', 'nuevo@atrium.test')" >/dev/null
"${PSQL[@]}" -d "${DB}_nuevo" -f supabase_schema.sql 2>/dev/null
echo "OK  instalación desde cero, dos veces sin errores"
if [ "$("${PSQL[@]}" -d "${DB}_nuevo" -At -c "select count(*) from public.miembros where user_id = '00000000-0000-0000-0000-0000000000f1'")" = 0 ]; then
  echo "OK  MT-01: volver a correr el esquema no suma a Atrium Studio a un usuario sin invitación"
else
  echo "FALLÓ: MT-01: volver a correr el esquema sumó a Atrium Studio a un usuario sin invitación"
  exit 1
fi
"${PSQL[@]}" -d postgres -c "drop database ${DB}_nuevo" >/dev/null
"${PSQL[@]}" -d "$DB" -At -f tests/sql/test_rls_f03.sql 2>&1 | grep -E "OK|FALL|ERROR" | sed 's/^.*NOTICE:  //'
tests/sql/test_concurrencia.sh "$DB"
# MT-01: después de todo lo anterior, porque suma una segunda empresa.
"${PSQL[@]}" -d "$DB" -At -f tests/sql/test_rls_mt01.sql 2>&1 | grep -E "OK|FALL|ERROR" | sed 's/^.*NOTICE:  //'
"${PSQL[@]}" -d "$DB" -At -f tests/sql/test_mt1b.sql 2>&1 | grep -E "OK|FALL|ERROR" | sed 's/^.*NOTICE:  //'
tests/sql/test_concurrencia_mt1b.sh "$DB"
"${PSQL[@]}" -d "$DB" -At -f tests/sql/test_mt1c.sql 2>&1 | grep -E "OK|FALL|ERROR" | sed 's/^.*NOTICE:  //'
tests/sql/test_concurrencia_mt1c.sh "$DB"
"${PSQL[@]}" -d "$DB" -At -f tests/sql/test_mt1d.sql 2>&1 | grep -E "OK|FALL|ERROR" | sed 's/^.*NOTICE:  //'
"${PSQL[@]}" -d "$DB" -At -f tests/sql/test_f05a.sql 2>&1 | grep -E "OK|FALL|ERROR" | sed 's/^.*NOTICE:  //'
"${PSQL[@]}" -d postgres -c "drop database $DB" >/dev/null
}

set +e
( set -e; principal ) 2>&1 | tee "$SALIDA"
ESTADO=${PIPESTATUS[0]}
resumen "$ESTADO"
rm -f "$SALIDA"
exit "$ESTADO"
