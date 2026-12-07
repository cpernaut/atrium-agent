"""👥 Equipo (MT-1b, #58): invite people to the empresa and follow the invitations.

Only administradores (and the super administrador, for any empresa) see this
screen; the database refuses the same actions to anyone else (MT-CA-11). The
full panel of users (deactivate, change role) comes with MT-1c.
"""

from __future__ import annotations

from datetime import datetime
from zoneinfo import ZoneInfo

import streamlit as st

from atrium import empresas
from ui_utils import texto_seguro

_AVISOS = "equipo_avisos"
_A_CANCELAR = "equipo_a_cancelar"
_TZ = ZoneInfo("America/Argentina/Buenos_Aires")

ESTADOS = {
    "pendiente": "Invitación pendiente",
    "vencida": "Invitación vencida",
    "aceptada": "Aceptada",
    "cancelada": "Cancelada",
}


def _fecha(iso: str | None) -> str:
    if not iso:
        return ""
    return (
        datetime.fromisoformat(str(iso).replace("Z", "+00:00")).astimezone(_TZ).strftime("%d/%m/%Y")
    )


def _aviso(tipo: str, mensaje: str) -> None:
    st.session_state.setdefault(_AVISOS, []).append((tipo, mensaje))


def render_equipo_page(supabase) -> None:
    membresia: empresas.Membresia = st.session_state.membresia
    empresa_id, nombre = _empresa_elegida(supabase, membresia)
    st.header(f"Equipo de {texto_seguro(nombre)}")
    for tipo, mensaje in st.session_state.pop(_AVISOS, []):
        getattr(st, tipo)(mensaje, icon="✅" if tipo == "success" else None)

    try:
        limite, activos = empresas.cupo(supabase, empresa_id)
        invitaciones = empresas.list_invitaciones(supabase, empresa_id)
    except empresas.EmpresasError as exc:
        st.error(texto_seguro(exc))
        return

    st.caption(
        f"Lugares: {activos} de {limite} en uso. Ocupan lugar los usuarios activos, "
        "administradores incluidos; las invitaciones pendientes no."
    )
    _form_invitar(supabase, empresa_id, membresia, lleno=activos >= limite, cupo=(activos, limite))
    _lista_invitaciones(supabase, invitaciones)
    _dialogo_cancelar(supabase, invitaciones)


def _empresa_elegida(supabase, membresia: empresas.Membresia) -> tuple[int, str]:
    """The administrador manages their empresa; the super administrador picks one."""

    if not membresia.super_admin:
        return membresia.empresa_id, membresia.empresa
    try:
        lista = empresas.list_empresas(supabase)
    except empresas.EmpresasError as exc:
        st.warning(texto_seguro(exc))
        return membresia.empresa_id, membresia.empresa
    ids = [e["id"] for e in lista] or [membresia.empresa_id]
    nombres = {e["id"]: e["nombre"] for e in lista}
    elegida = st.selectbox(
        "Empresa",
        ids,
        index=ids.index(membresia.empresa_id) if membresia.empresa_id in ids else 0,
        format_func=lambda i: (
            nombres.get(i, membresia.empresa) + (" (la tuya)" if i == membresia.empresa_id else "")
        ),
        key="equipo_empresa",
        help="Como super administradora podés invitar gente a cualquier empresa "
        "(por ejemplo, a su administrador).",
    )
    return elegida, nombres.get(elegida, membresia.empresa)


def _form_invitar(supabase, empresa_id: int, membresia, lleno: bool, cupo: tuple[int, int]):
    st.subheader("Invitar")
    if lleno:
        st.info(
            f"Usaste {cupo[0]} de {cupo[1]} lugares: no se puede invitar a nadie más. "
            + (
                "Subí el cupo de la empresa o desactivá a alguien."
                if membresia.super_admin
                else "Pedí más lugares al super administrador o desactivá a alguien."
            ),
            icon="ℹ️",
        )
    with st.form("invitar"):
        email = st.text_input("Mail (obligatorio)", key="invitar_email", disabled=lleno)
        rol = st.radio(
            "Rol",
            list(empresas.ROLES),
            format_func=empresas.ROLES.get,
            horizontal=True,
            key="invitar_rol",
            disabled=lleno,
            help="El administrador además puede invitar gente y gestionar el equipo.",
        )
        enviar = st.form_submit_button("Mandar invitación", disabled=lleno)
    if enviar:
        try:
            hecha = empresas.invitar(
                supabase,
                email,
                rol,
                empresa_id if membresia.super_admin else None,
            )
        except empresas.EmpresasError as exc:
            st.error(f"No se mandó la invitación: {texto_seguro(exc)}")  # the form keeps it
            return
        st.session_state.pop("invitar_email", None)
        st.session_state.pop("invitar_rol", None)
        _aviso(
            "success",
            f"Invitación enviada a {texto_seguro(hecha.get('email', email))}. "
            f"Vale hasta el {_fecha(hecha.get('vence'))}.",
        )
        st.rerun()


def _lista_invitaciones(supabase, invitaciones: list[dict]) -> None:
    st.subheader("Invitaciones")
    todas = st.toggle("Mostrar también las aceptadas y canceladas", key="equipo_todas")
    visibles = [
        i
        for i in invitaciones
        if todas or empresas.estado_invitacion(i) in ("pendiente", "vencida")
    ]
    if not visibles:
        st.caption("No hay invitaciones pendientes.")
        return
    for inv in visibles:
        _fila_invitacion(supabase, inv)


def _fila_invitacion(supabase, inv: dict) -> None:
    iid = inv["id"]
    estado = empresas.estado_invitacion(inv)
    detalle = ESTADOS[estado]
    if estado == "pendiente":
        detalle += f" · vence el {_fecha(inv.get('vence'))}"
        if not inv.get("enviada_en"):
            detalle += " · ⚠️ el mail no salió: reenviala"
    elif estado == "vencida":
        detalle += f" el {_fecha(inv.get('vence'))}"
    with st.container(border=True, key=f"invitacion_{iid}"):
        c1, c2, c3 = st.columns([6, 2, 2], vertical_alignment="center")
        c1.markdown(
            f"**{texto_seguro(inv['email'])}** · {empresas.ROLES.get(inv['rol'], inv['rol'])}"
        )
        c1.caption(detalle)
        if estado not in ("pendiente", "vencida"):
            return
        if c2.button("Reenviar", key=f"invitacion_reenviar_{iid}", width="stretch"):
            try:
                hecha = empresas.reenviar(supabase, iid)
            except empresas.EmpresasError as exc:
                st.error(f"No se reenvió: {texto_seguro(exc)}")
                return
            _aviso(
                "success",
                f"Invitación reenviada a {texto_seguro(inv['email'])}. "
                f"Vale hasta el {_fecha(hecha.get('vence'))}; el link anterior ya no sirve.",
            )
            st.rerun()
        if c3.button("Cancelar", key=f"invitacion_cancelar_{iid}", width="stretch"):
            st.session_state[_A_CANCELAR] = iid
            st.rerun()


def _no_cancelar() -> None:
    st.session_state.pop(_A_CANCELAR, None)


def _dialogo_cancelar(supabase, invitaciones: list[dict]) -> None:
    iid = st.session_state.get(_A_CANCELAR)
    inv = next((i for i in invitaciones if i["id"] == iid), None)
    if inv is None:
        _no_cancelar()
        return

    @st.dialog("¿Cancelar esta invitación?", on_dismiss=_no_cancelar)
    def dialogo() -> None:
        st.markdown(
            f"El link que le llegó a **{texto_seguro(inv['email'])}** deja de servir. "
            "Si después querés sumarla, la invitás de nuevo."
        )
        c1, c2 = st.columns(2)
        if c1.button("Volver", key="invitacion_cancelar_volver", width="stretch"):
            _no_cancelar()
            st.rerun()
        if c2.button(
            "Cancelar invitación",
            key="invitacion_cancelar_confirmar",
            type="primary",
            width="stretch",
        ):
            try:
                empresas.cancelar_invitacion(supabase, inv["id"])
            except empresas.EmpresasError as exc:
                st.error(f"No se canceló: {texto_seguro(exc)}")
                return
            _no_cancelar()
            _aviso("success", f"Invitación a {texto_seguro(inv['email'])} cancelada.")
            st.rerun()

    dialogo()
