#!/usr/bin/env bash
# MT-1b (#58) with two connections at once (review of PR #62): cancelling an
# invitation while it is being accepted, and the mail limits under simultaneous
# requests. Usage: tests/sql/test_concurrencia_mt1b.sh <database>
set -euo pipefail
DB="$1"
q() { psql -X -q -At -v ON_ERROR_STOP=1 -d "$DB" "$@"; }
falla() { echo "FALLÓ: $1"; exit 1; }
COMO_A="select set_config('request.jwt.claims',
          '{\"sub\":\"00000000-0000-0000-0000-00000000000a\",\"role\":\"authenticated\"}', false);
        set role authenticated;"

# 1) Se está aceptando (reserva sin confirmar): cancelar espera y después se rechaza,
#    así nunca queda una cuenta creada para una invitación cancelada.
TOKEN=$(q -c "$COMO_A select token from public.crear_invitacion('carrera@atrium.test')" | tail -1)
ID=$(q -c "select id from public.invitaciones where email = 'carrera@atrium.test' and estado = 'pendiente'")
q -c "begin; set role service_role; select * from public.reservar_invitacion('$TOKEN');
      select pg_sleep(2); commit;" >/dev/null &
sleep 0.7
if q -c "$COMO_A select public.cancelar_invitacion($ID)" >/dev/null 2>&1; then
  falla "se canceló una invitación que se estaba aceptando"
fi
wait
[ "$(q -c "select estado from public.invitaciones where id = $ID")" = "pendiente" ] \
  || falla "la invitación cambió de estado"
echo "OK  concurrencia: cancelar una invitación mientras se acepta espera y se rechaza"

# 2) Límite diario: con 89 mails mandados, dos envíos simultáneos -> sale uno solo.
ANTES=$(q -c "select count(*) from public.envios_mail where created_at > now() - interval '1 day'")
q -c "insert into public.envios_mail (tipo, destino)
      select 'invitacion', 'carrera' from generate_series(1, 89 - $ANTES)" >/dev/null
envio() {
  q -c "begin; select public.contar_envio('invitacion', '$1'); select pg_sleep(1); commit;" >/dev/null 2>&1 \
    && echo ok || echo rechazado
}
envio uno@atrium.test > /tmp/mt1b_e1 & envio dos@atrium.test > /tmp/mt1b_e2
wait
[ "$(sort /tmp/mt1b_e1 /tmp/mt1b_e2 | tr '\n' ' ')" = "ok rechazado " ] \
  || falla "dos envíos simultáneos con un solo lugar: $(cat /tmp/mt1b_e1 /tmp/mt1b_e2 | tr '\n' ' ')"
rm -f /tmp/mt1b_e1 /tmp/mt1b_e2
TOTAL=$(q -c "select count(*) from public.envios_mail where created_at > now() - interval '1 day'")
[ "$TOTAL" = "90" ] || falla "con dos envíos simultáneos quedaron $TOTAL mails en el día (máximo 90)"
q -c "delete from public.envios_mail where destino = 'carrera'
      or destino in (public.hash_token('uno@atrium.test'), public.hash_token('dos@atrium.test'))" >/dev/null
echo "OK  concurrencia: dos mails simultáneos no pasan el límite diario"

# 3) «Olvidé mi contraseña»: con 2 pedidos en la última hora, dos simultáneos -> sale uno.
q -c "insert into public.envios_mail (tipo, destino)
      select 'recuperacion', public.hash_token('b@atrium.test') from generate_series(1, 2)" >/dev/null
pedir() { q -c "begin; select public.puede_recuperar('b@atrium.test'); select pg_sleep(1); commit;" | head -1; }
pedir > /tmp/mt1b_r1 & pedir > /tmp/mt1b_r2
wait
SI=$(cat /tmp/mt1b_r1 /tmp/mt1b_r2 | grep -c '^t$' || true)
[ "$SI" = "1" ] || falla "con dos pedidos simultáneos salieron $SI mails de recuperación (máximo 3 por hora)"
q -c "delete from public.envios_mail where destino = public.hash_token('b@atrium.test')" >/dev/null
rm -f /tmp/mt1b_r1 /tmp/mt1b_r2
echo "OK  concurrencia: dos pedidos de recuperación simultáneos no pasan el límite por hora"
