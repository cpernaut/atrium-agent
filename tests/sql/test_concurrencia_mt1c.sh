#!/usr/bin/env bash
# MT-1c (#58) with two connections: the two administrators of «Otra SA» (c and f2)
# remove each other's role at the same time. The empresa must keep one (MT-CA-10).
set -euo pipefail
DB="$1"
q() { psql -X -q -At -v ON_ERROR_STOP=1 -d "$DB" "$@"; }
como() {
  echo "select set_config('request.jwt.claims',
          '{\"sub\":\"00000000-0000-0000-0000-0000000000$1\",\"role\":\"authenticated\"}', true);
        set local role authenticated;"
}
OTRA=$(q -c "select id from public.empresas where nombre = 'Otra SA'")
q -c "begin; $(como 0c) select public.cambiar_rol_miembro('00000000-0000-0000-0000-0000000000f2', 'usuario');
      select pg_sleep(1.5); commit;" >/dev/null 2>&1 &
sleep 0.5
q -c "begin; $(como f2) select public.cambiar_rol_miembro('00000000-0000-0000-0000-00000000000c', 'usuario');
      commit;" >/dev/null 2>&1 || true
wait
ADMINS=$(q -c "select count(*) from public.miembros where empresa_id = $OTRA and rol = 'admin' and activo")
[ "$ADMINS" -ge 1 ] || { echo "FALLÓ: dos cambios simultáneos dejaron a la empresa sin administradores"; exit 1; }
echo "OK  concurrencia: dos administradores que se quitan el rol a la vez no dejan a la empresa sin ninguno"
