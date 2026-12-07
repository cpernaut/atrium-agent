"""MT-1b · Invitaciones y contraseña (#58): 👥 Equipo, «Elegí tu contraseña» y
«¿Olvidaste tu contraseña?», con la app real y las funciones del servidor simuladas."""

from __future__ import annotations

from datetime import UTC, datetime, timedelta

import pytest
from streamlit.testing.v1 import AppTest
from supabase_functions.errors import FunctionsHttpError

from tests.e2e.conftest import APP, click, texts
from tests.e2e.test_navegacion_flows import _menu

VENCE = (datetime.now(UTC) + timedelta(days=7)).isoformat()


@pytest.fixture
def servidor(e2e):
    """The three server functions, doing what the real ones do (against the fakes)."""

    db = e2e.db

    def invitar(body):
        if body.get("email") == "ocupado@otra.test":
            raise FunctionsHttpError("Ese mail ya es usuario de otra empresa.", 400)
        if "reenviar" in body:
            fila = next(i for i in db.tables["invitaciones"] if i["id"] == body["reenviar"])
            fila.update(vence=VENCE, enviada_en="ahora")
            return {"id": fila["id"], "email": fila["email"], "vence": VENCE}
        fila = (
            db.table("invitaciones")
            .insert(
                {
                    "empresa_id": body.get("empresa_id", 1),
                    "email": body["email"],
                    "rol": body["rol"],
                    "estado": "pendiente",
                    "vence": VENCE,
                    "enviada_en": "ahora",
                }
            )
            .execute()
            .data[0]
        )
        return {"id": fila["id"], "email": fila["email"], "vence": VENCE}

    def aceptar(body):
        if body["token"] != "tok-ana":
            raise FunctionsHttpError(
                "Esta invitación venció. Pedile al administrador que te la reenvíe.", 400
            )
        db.auth.users["ana@estudio.test"] = body["password"]
        db.auth.metadata["ana@estudio.test"] = {}
        return {"email": "ana@estudio.test", "empresa": "Atrium Studio"}

    db.functions.handlers.update(
        invitar=invitar,
        aceptar=aceptar,
        recuperar=lambda _b: {
            "mensaje": "Si ese mail tiene una cuenta activa, te mandamos un link."
        },
    )
    db.rpcs["ver_invitacion"] = lambda p: (
        [{"email": "ana@estudio.test", "empresa": "Atrium Studio", "estado": db.estado_link}]
        if p["p_token"] == "tok-ana"
        else []
    )
    db.estado_link = "pendiente"

    def cancelar(p):
        next(i for i in db.tables["invitaciones"] if i["id"] == p["p_id"])["estado"] = "cancelada"
        return []

    db.rpcs["cancelar_invitacion"] = cancelar
    return db


def _equipo(e2e):
    return e2e.ir_a(e2e.login(), "equipo")


def _invitar(at, email, rol="usuario"):
    at.text_input(key="invitar_email").input(email)
    at.radio(key="invitar_rol").set_value(rol)
    return click(at, "Mandar invitación")


def _con_link(**params) -> AppTest:
    at = AppTest.from_file(APP, default_timeout=30)
    at.query_params.update(params)
    return at.run()


# --------------------------------------------------------------------------- #
# 👥 Equipo
# --------------------------------------------------------------------------- #
def test_mt_h4_el_administrador_invita(e2e, servidor):
    """MT-H4: el administrador abre 👥 Equipo, ve los lugares en uso e invita a alguien;
    la invitación aparece como pendiente y el formulario queda vacío."""

    at = e2e.login()
    assert "equipo" in _menu(at)
    at = e2e.ir_a(at, "equipo")
    assert not at.exception
    assert at.header[0].value == "Equipo de Atrium Studio"
    assert "Lugares: 1 de 5 en uso" in texts(at)

    at = _invitar(at, "Ana@Estudio.test", "admin")

    assert servidor.functions.calls == [("invitar", {"email": "ana@estudio.test", "rol": "admin"})]
    assert "Invitación enviada a ana@estudio.test" in texts(at)
    assert "ana@estudio.test" in texts(at) and "Invitación pendiente · vence el" in texts(at)
    assert at.text_input(key="invitar_email").value == ""


def test_mt_h4_si_no_se_puede_invitar_se_explica_y_se_conserva_el_mail(e2e, servidor):
    """MT-H4 (D1): si el mail ya es de otra empresa se explica por qué no se invitó y el
    mail escrito sigue en el formulario."""

    at = _invitar(_equipo(e2e), "ocupado@otra.test")

    assert "No se mandó la invitación: Ese mail ya es usuario de otra empresa." in texts(at)
    assert at.text_input(key="invitar_email").value == "ocupado@otra.test"


def test_mt_ca_6_cupo_lleno_no_deja_invitar(e2e, servidor):
    """MT-CA-6: con el cupo lleno el formulario no deja invitar y dice por qué."""

    servidor.cupo, servidor.activos = 3, 3
    at = _equipo(e2e)

    assert "Usaste 3 de 3 lugares: no se puede invitar a nadie más" in texts(at)
    assert next(b for b in at.button if b.label == "Mandar invitación").disabled


def test_mt_ca_11_un_usuario_no_ve_equipo(e2e, servidor):
    """MT-CA-11: un usuario que no es administrador no tiene 👥 Equipo en el menú ni
    puede abrirlo con el link."""

    servidor.membresia["rol"] = "usuario"
    at = e2e.login()
    assert "equipo" not in _menu(at)
    at = e2e.ir_a(at, "equipo")

    assert not at.exception
    assert not any(h.value.startswith("Equipo") for h in at.header)
    assert "Lugares:" not in texts(at)


def test_mt_h4_reenviar_y_cancelar(e2e, servidor):
    """MT-H4 (D8): una invitación pendiente se puede reenviar (7 días más) o cancelar,
    con confirmación."""

    at = _invitar(_equipo(e2e), "ana@estudio.test")
    iid = servidor.tables["invitaciones"][0]["id"]

    at = at.button(key=f"invitacion_reenviar_{iid}").click().run()
    assert servidor.functions.calls[-1] == ("invitar", {"reenviar": iid})
    assert "Invitación reenviada a ana@estudio.test" in texts(at)

    at = at.button(key=f"invitacion_cancelar_{iid}").click().run()
    assert "El link que le llegó a **ana@estudio.test** deja de servir" in texts(at)
    at = at.button(key="invitacion_cancelar_confirmar").click().run()

    assert ("cancelar_invitacion", {"p_id": iid}) in servidor.rpc_calls
    assert "Invitación a ana@estudio.test cancelada." in texts(at)
    assert "**ana@estudio.test** ·" not in texts(at)  # ya no figura en la lista


def test_mt_h4_una_invitacion_vencida_se_ve_como_vencida(e2e, servidor):
    """MT-H4 (D8): una invitación sin aceptar después de 7 días figura como «Invitación
    vencida», con la opción de reenviarla."""

    servidor.table("invitaciones").insert(
        {
            "empresa_id": 1,
            "email": "tarde@estudio.test",
            "rol": "usuario",
            "estado": "pendiente",
            "vence": (datetime.now(UTC) - timedelta(days=1)).isoformat(),
            "enviada_en": "antes",
        }
    ).execute()
    at = _equipo(e2e)

    assert "Invitación vencida el" in texts(at)
    assert any(b.label == "Reenviar" for b in at.button)


def test_mt_h3_el_super_administrador_invita_en_otra_empresa(e2e, servidor):
    """MT-H3: la super administradora elige la empresa e invita a su administrador."""

    servidor.membresia["super_admin"] = True
    servidor.tables["empresas"].append({"id": 2, "nombre": "Constructora Sur", "suspendida": False})
    at = _equipo(e2e)
    at = at.selectbox(key="equipo_empresa").set_value(2).run()
    assert at.header[0].value == "Equipo de Constructora Sur"

    _invitar(at, "jefe@sur.test", "admin")

    assert servidor.functions.calls[-1] == (
        "invitar",
        {"email": "jefe@sur.test", "rol": "admin", "empresa_id": 2},
    )


# --------------------------------------------------------------------------- #
# Elegí tu contraseña (el link de la invitación)
# --------------------------------------------------------------------------- #
def test_mt_h5_aceptar_la_invitacion_y_entrar(e2e, servidor):
    """MT-H5: el link del mail abre «Elegí tu contraseña» con la empresa y el mail; al
    guardar, la persona entra directo a la app de su empresa."""

    at = _con_link(invitacion="tok-ana")
    assert at.title[0].value == "Elegí tu contraseña"
    assert "Te invitaron a **Atrium Studio**. Tu usuario es **ana@estudio.test**" in texts(at)

    at.text_input(key="invitacion_clave").input("una frase larga")
    at.text_input(key="invitacion_repetida").input("una frase larga")
    at = click(at, "Guardar contraseña y entrar")

    assert servidor.functions.calls == [
        ("aceptar", {"token": "tok-ana", "password": "una frase larga"})
    ]
    assert not at.exception
    assert at.session_state["user"].email == "ana@estudio.test"
    assert "invitacion" not in at.query_params
    assert "invitacion_clave" not in at.session_state


def test_mt_h5_el_link_con_otra_sesion_abierta(e2e, servidor):
    """MT-H5: si en ese navegador ya había alguien adentro, abrir el link de la
    invitación cierra esa sesión y muestra «Elegí tu contraseña»."""

    at = e2e.login()
    assert "user" in at.session_state
    at.query_params["invitacion"] = "tok-ana"
    at = at.run()

    assert at.title[0].value == "Elegí tu contraseña"
    assert "user" not in at.session_state
    assert servidor.auth.signed_out == 1


def test_mt_h7_el_link_de_recuperacion_con_otra_sesion_abierta(e2e, servidor):
    """MT-H7: el link de recuperación también funciona con una sesión abierta en ese
    navegador: la cierra y deja elegir la contraseña nueva."""

    at = e2e.login()
    servidor.auth.recuperaciones["h4sh"] = "caro@atrium.test"
    at.query_params["recuperar"] = "h4sh"
    at = at.run()
    assert at.title[0].value == "Elegí una contraseña nueva"
    at.text_input(key="recuperar_clave").input("mi clave nueva")
    at.text_input(key="recuperar_repetida").input("mi clave nueva")
    at = click(at, "Guardar contraseña y entrar")

    assert at.session_state["user"].email == "caro@atrium.test"
    assert servidor.auth.users["caro@atrium.test"] == "mi clave nueva"


def test_mt_h5_contrasena_corta_o_distinta(e2e, servidor):
    """MT-H5: una contraseña de menos de 8 caracteres o que no coincide con la repetida
    no se manda, y se explica por qué."""

    at = _con_link(invitacion="tok-ana")
    at.text_input(key="invitacion_clave").input("corta")
    at.text_input(key="invitacion_repetida").input("corta")
    at = click(at, "Guardar contraseña y entrar")
    assert "al menos 8 caracteres" in texts(at)

    at.text_input(key="invitacion_clave").input("una frase larga")
    at.text_input(key="invitacion_repetida").input("otra frase larga")
    at = click(at, "Guardar contraseña y entrar")
    assert "Las dos contraseñas no coinciden." in texts(at)
    assert servidor.functions.calls == []


@pytest.mark.parametrize(
    ("estado", "mensaje"),
    [
        ("vencida", "Esta invitación venció. Pedile al administrador que te la reenvíe."),
        ("cancelada", "Esta invitación fue cancelada."),
        ("aceptada", "Esta invitación ya se usó: entrá con tu mail y tu contraseña."),
    ],
)
def test_mt_ca_8_link_vencido_o_cancelado(e2e, servidor, estado, mensaje):
    """MT-CA-8: un link vencido, cancelado o ya usado muestra un mensaje claro y no
    ofrece elegir contraseña."""

    servidor.estado_link = estado
    at = _con_link(invitacion="tok-ana")

    assert mensaje in texts(at)
    assert not any(b.label == "Guardar contraseña y entrar" for b in at.button)


def test_mt_ca_8_link_inventado(e2e, servidor):
    """MT-CA-8: un link que no corresponde a ninguna invitación lo dice, y se puede ir
    a la pantalla de ingreso."""

    at = _con_link(invitacion="cualquiera")
    assert "Este link de invitación no es válido." in texts(at)

    at = at.button(key="enlace_ir_al_ingreso").click().run()
    assert any(b.label == "Ingresar" for b in at.button)


# --------------------------------------------------------------------------- #
# Olvidé mi contraseña
# --------------------------------------------------------------------------- #
def test_mt_h7_pedir_el_link_de_recuperacion(e2e, servidor):
    """MT-H7: en la pantalla de ingreso, «¿Olvidaste tu contraseña?» pide el mail y
    responde lo mismo tenga cuenta o no."""

    at = e2e.open()
    at.text_input(key="recuperar_email").input("Caro@Atrium.test")
    at = click(at, "Mandarme el link")

    assert servidor.functions.calls == [("recuperar", {"email": "caro@atrium.test"})]
    assert "Si ese mail tiene una cuenta activa, te mandamos un link." in texts(at)


def test_mt_h7_elegir_una_contrasena_nueva_con_el_link(e2e, servidor):
    """MT-H7: el link del mail de recuperación deja elegir una contraseña nueva y entra;
    después se entra con la nueva."""

    servidor.auth.recuperaciones["h4sh"] = "caro@atrium.test"
    at = _con_link(recuperar="h4sh")
    assert at.title[0].value == "Elegí una contraseña nueva"
    at.text_input(key="recuperar_clave").input("mi clave nueva")
    at.text_input(key="recuperar_repetida").input("mi clave nueva")
    at = click(at, "Guardar contraseña y entrar")

    assert not at.exception
    assert at.session_state["user"].email == "caro@atrium.test"
    assert servidor.auth.users["caro@atrium.test"] == "mi clave nueva"


def test_mt_h7_link_de_recuperacion_vencido(e2e, servidor):
    """MT-H7: un link de recuperación vencido o ya usado lo dice y no cambia nada."""

    at = _con_link(recuperar="viejo")
    at.text_input(key="recuperar_clave").input("mi clave nueva")
    at.text_input(key="recuperar_repetida").input("mi clave nueva")
    at = click(at, "Guardar contraseña y entrar")

    assert "El link venció o ya se usó." in texts(at)
    assert "user" not in at.session_state
