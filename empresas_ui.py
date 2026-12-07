"""🗂️ Empresas (MT-1d, #58): the super administrador's panel of empresas.

Create an empresa with its cupo, change its name and cupo, invite its
administrador, and suspend or reactivate it. Only the super administrador sees
this screen; the database refuses the same actions to anyone else.
"""

from __future__ import annotations

import streamlit as st

from atrium import archivos, empresas
from ui_utils import texto_seguro

_AVISOS = "empresas_avisos"
_A_SUSPENDER = "empresas_a_suspender"  # (empresa_id, nombre, suspender: bool)


def _aviso(mensaje: str) -> None:
    st.session_state.setdefault(_AVISOS, []).append(mensaje)


def render_empresas_page(supabase) -> None:
    st.header("Empresas")
    for mensaje in st.session_state.pop(_AVISOS, []):
        st.success(mensaje, icon="✅")
    try:
        lista = empresas.resumen_empresas(supabase)
    except empresas.EmpresasError as exc:
        st.error(texto_seguro(exc))
        return
    st.caption(
        "Cada empresa ve solo sus datos. Ocupan lugar del cupo los usuarios activos, "
        "administradores incluidos."
    )
    _form_alta(supabase)
    if not lista:
        st.caption("Todavía no hay empresas.")
    for empresa in lista:
        _empresa(supabase, empresa)
    _dialogo_suspender(supabase)


def _form_alta(supabase) -> None:
    with st.expander("➕ Nueva empresa", expanded=False):
        with st.form("empresa_nueva"):
            nombre = st.text_input(
                "Nombre (obligatorio)", key="empresa_nueva_nombre", max_chars=120
            )
            cupo = st.number_input(
                "Cupo de usuarios (obligatorio)",
                min_value=empresas.CUPO_MINIMO,
                max_value=empresas.CUPO_MAXIMO,
                value=5,
                step=1,
                key="empresa_nueva_cupo",
                help="Cuántos usuarios activos puede tener, administradores incluidos.",
            )
            crear = st.form_submit_button("Crear empresa")
        if crear:
            try:
                empresas.crear_empresa(supabase, nombre, cupo)
            except empresas.EmpresasError as exc:
                st.error(f"No se creó la empresa: {texto_seguro(exc)}")  # the form keeps it
                return
            st.session_state.pop("empresa_nueva_nombre", None)
            st.session_state.pop("empresa_nueva_cupo", None)
            _aviso(
                f"Empresa «{texto_seguro(nombre.strip())}» creada, con 0 de {int(cupo)} "
                "lugares en uso. Abrila para invitar a su administrador."
            )
            st.rerun()


def _titulo(e: dict) -> str:
    estado = "Suspendida" if e["suspendida"] else "Activa"
    partes = [e["nombre"], estado, f"{e['activos']} de {e['cupo']} usuarios"]
    if e.get("espacio_mb"):
        usado = archivos.formato_tamano(e.get("usado_bytes") or 0)
        partes.append(f"{usado} de {archivos.formato_tamano(e['espacio_mb'] * 1024 * 1024)}")
    if e.get("pendientes"):
        partes.append(
            f"{e['pendientes']} invitación pendiente" + ("s" if e["pendientes"] > 1 else "")
        )
    if e.get("es_la_mia"):
        partes.append("la tuya")
    return " · ".join(partes)


def _empresa(supabase, e: dict) -> None:
    eid = e["id"]
    with st.expander(texto_seguro(_titulo(e)), key=f"empresa_{eid}"):
        if e["activos"] > e["cupo"]:
            st.warning(
                f"Tiene {e['activos']} usuarios activos y un cupo de {e['cupo']}: nadie queda "
                "afuera, pero no se puede sumar gente hasta bajar de ese número.",
                icon="⚠️",
            )
        if not e.get("administradores"):
            st.info("Todavía no tiene administrador: invitalo acá abajo.", icon="ℹ️")
        _form_editar(supabase, e)
        _form_invitar_admin(supabase, e)
        _boton_suspender(e)


def _form_editar(supabase, e: dict) -> None:
    eid = e["id"]
    with st.form(f"empresa_editar_{eid}"):
        st.markdown("**Datos**")
        nombre = st.text_input(
            "Nombre (obligatorio)", value=e["nombre"], key=f"empresa_nombre_{eid}", max_chars=120
        )
        cupo = st.number_input(
            "Cupo de usuarios (obligatorio)",
            min_value=empresas.CUPO_MINIMO,
            max_value=empresas.CUPO_MAXIMO,
            value=int(e["cupo"]),
            step=1,
            key=f"empresa_cupo_{eid}",
        )
        espacio = st.number_input(
            "Espacio para archivos, en MB (obligatorio)",
            min_value=empresas.ESPACIO_MINIMO,
            max_value=empresas.ESPACIO_MAXIMO,
            value=int(e.get("espacio_mb") or 500),
            step=50,
            key=f"empresa_espacio_{eid}",
            help="Fotos y documentos de todas sus obras. Si se llena no se borra nada, "
            "pero no se puede subir más.",
        )
        guardar = st.form_submit_button("Guardar cambios")
    if guardar:
        try:
            empresas.editar_empresa(supabase, eid, nombre, cupo, espacio)
        except empresas.EmpresasError as exc:
            st.error(f"No se guardó: {texto_seguro(exc)}")
            return
        _aviso(
            f"«{texto_seguro(nombre.strip())}» quedó con cupo de {int(cupo)} usuarios y "
            f"{archivos.formato_tamano(int(espacio) * 1024 * 1024)} para archivos."
        )
        st.rerun()


def _form_invitar_admin(supabase, e: dict) -> None:
    eid = e["id"]
    with st.form(f"empresa_invitar_{eid}"):
        st.markdown("**Invitar administrador**")
        mail = st.text_input("Mail (obligatorio)", key=f"empresa_invitar_mail_{eid}")
        st.caption("Le llega un mail para elegir su contraseña; después él invita a su equipo.")
        invitar = st.form_submit_button(
            "Mandar invitación", disabled=e["suspendida"] or e["activos"] >= e["cupo"]
        )
    if invitar:
        try:
            hecha = empresas.invitar(supabase, mail, empresas.ADMIN, eid)
        except empresas.EmpresasError as exc:
            st.error(f"No se mandó la invitación: {texto_seguro(exc)}")
            return
        st.session_state.pop(f"empresa_invitar_mail_{eid}", None)
        _aviso(f"Invitación enviada a {texto_seguro(hecha.get('email', mail))}.")
        st.rerun()


def _boton_suspender(e: dict) -> None:
    eid = e["id"]
    if e["suspendida"]:
        if st.button("Reactivar empresa", key=f"empresa_reactivar_{eid}"):
            st.session_state[_A_SUSPENDER] = (eid, e["nombre"], False)
            st.rerun()
    elif e.get("es_la_mia"):
        st.caption("Tu propia empresa no se puede suspender.")
    elif st.button("Suspender empresa", key=f"empresa_suspender_{eid}"):
        st.session_state[_A_SUSPENDER] = (eid, e["nombre"], True)
        st.rerun()


def _no_suspender() -> None:
    st.session_state.pop(_A_SUSPENDER, None)


def _dialogo_suspender(supabase) -> None:
    pedido = st.session_state.get(_A_SUSPENDER)
    if not pedido:
        return
    eid, nombre, suspender = pedido
    titulo = "¿Suspender esta empresa?" if suspender else "¿Reactivar esta empresa?"

    @st.dialog(titulo, on_dismiss=_no_suspender)
    def dialogo() -> None:
        if suspender:
            st.markdown(
                f"Los usuarios de **{texto_seguro(nombre)}** no van a poder entrar hasta que la "
                "reactives (si están adentro, salen en el minuto siguiente). No se borra nada."
            )
        else:
            st.markdown(
                f"Los usuarios activos de **{texto_seguro(nombre)}** van a poder entrar de nuevo."
            )
        c1, c2 = st.columns(2)
        if c1.button("Volver", key="empresa_suspender_volver", width="stretch"):
            _no_suspender()
            st.rerun()
        boton = "Suspender" if suspender else "Reactivar"
        if c2.button(boton, key="empresa_suspender_confirmar", type="primary", width="stretch"):
            try:
                empresas.suspender_empresa(supabase, eid, suspender)
            except empresas.EmpresasError as exc:
                st.error(f"No se pudo: {texto_seguro(exc)}")
                return
            _no_suspender()
            _aviso(f"«{texto_seguro(nombre)}» quedó {'suspendida' if suspender else 'activa'}.")
            st.rerun()

    dialogo()
