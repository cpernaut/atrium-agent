"""Access without a password yet (MT-1b, #58): the links of the mails.

- ``?invitacion=<token>``: «Elegí tu contraseña» to accept an invitation (MT-H5).
- ``?recuperar=<token>``: «Elegí una contraseña nueva» after «Olvidé mi
  contraseña» (MT-H7).
- «¿Olvidaste tu contraseña?» on the login screen.

On success the person is signed in and the link leaves the address bar.
"""

from __future__ import annotations

import streamlit as st

from atrium import auth, empresas
from ui_utils import texto_seguro

INVITACION, RECUPERAR = "invitacion", "recuperar"
_REGLA = (
    f"Al menos {empresas.CLAVE_MINIMA} caracteres. Mejor una frase que puedas recordar "
    "que una palabra con símbolos."
)


def hay_enlace() -> bool:
    return INVITACION in st.query_params or RECUPERAR in st.query_params


def render_enlace(supabase) -> None:
    """The screen for the link in the address bar (call only if ``hay_enlace()``)."""

    if INVITACION in st.query_params:
        _aceptar_invitacion(supabase, st.query_params[INVITACION])
    else:
        _nueva_clave(supabase, st.query_params[RECUPERAR])
    if st.button("Ir a la pantalla de ingreso", key="enlace_ir_al_ingreso"):
        st.query_params.clear()
        st.rerun()


def _entrar(supabase, user) -> None:
    """Signed in with the new password: read the empresa and open the app."""

    try:
        st.session_state.membresia = empresas.entrar(supabase)
    except empresas.EmpresasError as exc:
        auth.sign_out(supabase)
        st.warning(
            f"Tu contraseña quedó guardada, pero todavía no podés entrar: {texto_seguro(exc)}"
        )
        st.stop()
    st.session_state.user = user
    for clave in (INVITACION, RECUPERAR):  # never keep passwords in the session
        st.session_state.pop(f"{clave}_clave", None)
        st.session_state.pop(f"{clave}_repetida", None)
    st.query_params.clear()
    st.rerun()


def _form_clave(clave: str) -> tuple[bool, str, str]:
    with st.form(f"clave_{clave}"):
        nueva = st.text_input(
            "Contraseña (obligatorio)", type="password", key=f"{clave}_clave", help=_REGLA
        )
        repetida = st.text_input(
            "Repetí la contraseña (obligatorio)", type="password", key=f"{clave}_repetida"
        )
        st.caption(_REGLA)
        guardar = st.form_submit_button("Guardar contraseña y entrar")
    return guardar, nueva, repetida


def _aceptar_invitacion(supabase, token: str) -> None:
    st.title("Elegí tu contraseña")
    try:
        inv = empresas.ver_invitacion(supabase, token)
    except empresas.EmpresasError as exc:
        st.error(texto_seguro(exc))
        return
    if inv is None:
        st.error(
            "Este link de invitación no es válido. Pedile al administrador que te invite de nuevo."
        )
        return
    estado = inv.get("estado")
    if estado == "vencida":
        st.error("Esta invitación venció. Pedile al administrador que te la reenvíe.")
        return
    if estado == "cancelada":
        st.error("Esta invitación fue cancelada. Pedile al administrador que te invite de nuevo.")
        return
    if estado == "aceptada":
        st.info("Esta invitación ya se usó: entrá con tu mail y tu contraseña.", icon="ℹ️")
        return

    st.markdown(
        f"Te invitaron a **{texto_seguro(inv['empresa'])}**. Tu usuario es "
        f"**{texto_seguro(inv['email'])}**; elegí la contraseña con la que vas a entrar."
    )
    guardar, nueva, repetida = _form_clave(INVITACION)
    if not guardar:
        return
    try:
        hecho = empresas.aceptar_invitacion(supabase, token, nueva, repetida)
        user = auth.sign_in(supabase, hecho.get("email") or inv["email"], nueva)
    except empresas.EmpresasError as exc:
        st.error(texto_seguro(exc))
        return
    except Exception as exc:  # noqa: BLE001 - sign-in right after creating the account
        st.error(f"Tu cuenta quedó creada, pero no se pudo entrar: {texto_seguro(exc)}")
        return
    _entrar(supabase, user)


def _nueva_clave(supabase, token_hash: str) -> None:
    st.title("Elegí una contraseña nueva")
    st.caption("El link del mail vale por 1 hora y sirve una sola vez.")
    guardar, nueva, repetida = _form_clave(RECUPERAR)
    if not guardar:
        return
    try:
        user = empresas.cambiar_clave_con_enlace(supabase, token_hash, nueva, repetida)
    except empresas.EmpresasError as exc:
        st.error(texto_seguro(exc))
        return
    _entrar(supabase, user)


def render_olvide_clave(supabase) -> None:
    """«¿Olvidaste tu contraseña?» under the login form (MT-H7)."""

    with st.expander("¿Olvidaste tu contraseña?"):
        with st.form("recuperar"):
            email = st.text_input("Tu mail (obligatorio)", key="recuperar_email")
            pedir = st.form_submit_button("Mandarme el link")
        if pedir:
            try:
                mensaje = empresas.pedir_recuperacion(supabase, email)
            except empresas.EmpresasError as exc:
                st.error(texto_seguro(exc))
                return
            st.success(texto_seguro(mensaje) or "Listo: revisá tu correo.")
