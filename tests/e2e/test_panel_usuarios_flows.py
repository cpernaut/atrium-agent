"""MT-1c · Panel de usuarios (#58): la gente de la empresa en 👥 Equipo, con la app real."""

from __future__ import annotations

from datetime import UTC, datetime, timedelta

import pytest

from tests.e2e.conftest import click, texts
from tests.e2e.test_navegacion_flows import _menu


def _persona(uid, email, rol="usuario", activo=True, ingreso=None, **extra):
    return {
        "user_id": uid,
        "email": email,
        "rol": rol,
        "activo": activo,
        "ultimo_ingreso": ingreso,
        "super_admin": False,
        "soy_yo": False,
        **extra,
    }


@pytest.fixture
def equipo(e2e):
    db = e2e.db
    db.cupo, db.activos = 5, 3
    db.usuarios += [
        _persona("u-juan", "juan@atrium.test", ingreso="2026-12-01T15:00:00+00:00"),
        _persona("u-nuevo", "nuevo@atrium.test"),
        _persona("u-pedro", "pedro@atrium.test", activo=False),
    ]
    db.table("invitaciones").insert(
        {
            "empresa_id": 1,
            "email": "ana@estudio.test",
            "rol": "usuario",
            "estado": "pendiente",
            "vence": (datetime.now(UTC) + timedelta(days=5)).isoformat(),
            "enviada_en": "ayer",
        }
    ).execute()
    return db


def _abrir(e2e):
    return e2e.ir_a(e2e.login(), "equipo")


def _usuario(db, uid):
    return next(u for u in db.usuarios if u["user_id"] == uid)


def test_mt_h6_el_panel_muestra_a_toda_la_gente_con_su_estado(e2e, equipo):
    """MT-H6: el panel lista a la gente de la empresa con rol, estado en palabras y
    último ingreso, junto con las invitaciones pendientes."""

    at = _abrir(e2e)
    t = texts(at)

    assert "**caro@atrium.test** (vos)" in t
    assert "Administrador · Activo · último ingreso 06/12/2026" in t
    assert "Usuario · Activo · último ingreso 01/12/2026" in t
    assert "Usuario · Activo · todavía no entró" in t
    assert "**pedro@atrium.test**" in t and "Usuario · Desactivado" in t
    assert "**ana@estudio.test** · Usuario" in t and "Invitación pendiente · vence el" in t


@pytest.mark.parametrize(
    ("filtro", "se_ven", "no_se_ven"),
    [
        (
            "Activos",
            ["juan@atrium.test", "caro@atrium.test"],
            ["pedro@atrium.test", "ana@estudio.test"],
        ),
        ("Desactivados", ["pedro@atrium.test"], ["juan@atrium.test", "ana@estudio.test"]),
        ("Pendientes", ["ana@estudio.test"], ["juan@atrium.test", "pedro@atrium.test"]),
    ],
)
def test_mt_h6_filtros(e2e, equipo, filtro, se_ven, no_se_ven):
    """MT-H6: «Mostrar» filtra entre todos, activos, invitaciones pendientes y
    desactivados."""

    at = _abrir(e2e)
    at = at.radio(key="equipo_filtro").set_value(filtro).run()
    t = texts(at)

    for mail in se_ven:
        assert f"**{mail}**" in t, mail
    for mail in no_se_ven:
        assert f"**{mail}**" not in t, mail


def test_mt_h6_desactivar_pide_confirmacion(e2e, equipo):
    """MT-H6: «Desactivar» pide confirmación explicando qué pasa; con «Volver» no
    cambia nada, y al confirmar el usuario queda desactivado."""

    at = _abrir(e2e)
    at = at.button(key="usuario_desactivar_u-juan").click().run()
    assert "no va a poder entrar más y libera su lugar" in texts(at)
    at = at.button(key="usuario_confirmar_volver").click().run()
    assert _usuario(equipo, "u-juan")["activo"]
    assert ("desactivar_miembro", {"p_user": "u-juan"}) not in equipo.rpc_calls

    at = at.button(key="usuario_desactivar_u-juan").click().run()
    at = at.button(key="usuario_confirmar").click().run()

    assert ("desactivar_miembro", {"p_user": "u-juan"}) in equipo.rpc_calls
    assert "juan@atrium.test quedó desactivado." in texts(at)
    assert not _usuario(equipo, "u-juan")["activo"]


def test_mt_h6_nadie_se_desactiva_a_si_mismo(e2e, equipo):
    """MT-H6: en la fila propia no hay «Desactivar»; dice que se lo pida a otro
    administrador."""

    at = _abrir(e2e)

    assert not any(b.key == "usuario_desactivar_u-caro" for b in at.button)
    assert "Para desactivarte, pedíselo a otro administrador." in texts(at)


def test_mt_h6_reactivar(e2e, equipo):
    """MT-H6: un usuario desactivado se reactiva (con confirmación) si hay lugar."""

    at = _abrir(e2e)
    at = at.button(key="usuario_reactivar_u-pedro").click().run()
    at = at.button(key="usuario_confirmar").click().run()

    assert ("reactivar_miembro", {"p_user": "u-pedro"}) in equipo.rpc_calls
    assert "pedro@atrium.test está activo de nuevo." in texts(at)


def test_mt_ca_13_con_el_cupo_lleno_no_se_reactiva(e2e, equipo):
    """MT-CA-13 (D7): con el cupo lleno, «Reactivar» está deshabilitado."""

    equipo.cupo, equipo.activos = 3, 3
    at = _abrir(e2e)

    assert at.button(key="usuario_reactivar_u-pedro").disabled


def test_mt_h6_cambiar_rol(e2e, equipo):
    """MT-H6 (D5): el administrador hace administrador a otro, y se lo puede quitar."""

    at = _abrir(e2e)
    at = at.button(key="usuario_hacer_admin_u-juan").click().run()
    assert "va a poder invitar gente y gestionar el equipo" in texts(at)
    at = at.button(key="usuario_confirmar").click().run()

    assert ("cambiar_rol_miembro", {"p_user": "u-juan", "p_rol": "admin"}) in equipo.rpc_calls
    assert "juan@atrium.test ahora es administrador." in texts(at)

    at = at.button(key="usuario_quitar_admin_u-juan").click().run()
    at = at.button(key="usuario_confirmar").click().run()
    assert ("cambiar_rol_miembro", {"p_user": "u-juan", "p_rol": "usuario"}) in equipo.rpc_calls


def test_mt_ca_10_el_unico_administrador_no_se_quita_el_rol(e2e, equipo):
    """MT-CA-10: si la base rechaza el cambio (era el único administrador activo), se
    explica el motivo y no cambia nada."""

    def rechaza(_p):
        raise RuntimeError(
            "Es el único administrador activo: nombrá a otro antes de quitarle el rol."
        )

    equipo.rpcs["cambiar_rol_miembro"] = rechaza
    at = _abrir(e2e)
    at = at.button(key="usuario_quitar_admin_u-caro").click().run()
    assert "Vas a dejar de ver 👥 Equipo" in texts(at)
    at = at.button(key="usuario_confirmar").click().run()

    assert "No se pudo: Es el único administrador activo" in texts(at)
    assert _usuario(equipo, "u-caro")["rol"] == "admin"


def test_mt_h6_quitarse_el_rol_saca_equipo_del_menu(e2e, equipo):
    """MT-H6: si una administradora se quita el rol (habiendo otra), 👥 Equipo
    desaparece de su menú enseguida."""

    def cambiar(p):
        _usuario(equipo, p["p_user"])["rol"] = p["p_rol"]
        equipo.membresia["rol"] = p["p_rol"]  # it was her own membership

    equipo.rpcs["cambiar_rol_miembro"] = cambiar
    at = _abrir(e2e)
    at = at.button(key="usuario_quitar_admin_u-caro").click().run()
    at = at.button(key="usuario_confirmar").click().run()

    assert not at.exception
    assert "equipo" not in _menu(at)
    assert "Lugares:" not in texts(at)


def test_mt_h6_al_super_administrador_no_se_lo_toca(e2e, equipo):
    """MT-H6: la fila del super administrador no tiene botones (solo se cambia por
    SQL), así nadie la deja afuera."""

    equipo.usuarios.append(_persona("u-super", "super@atrium.test", rol="admin", super_admin=True))
    at = _abrir(e2e)

    assert "Administrador · super administrador · Activo" in texts(at)
    claves = {b.key for b in at.button}
    assert not any(k and k.endswith("_u-super") for k in claves)


def test_mt_ca_11_un_usuario_no_ve_el_panel(e2e, equipo):
    """MT-CA-11: un usuario que no es administrador no ve el panel de usuarios."""

    equipo.membresia["rol"] = "usuario"
    at = e2e.ir_a(e2e.login(), "equipo")

    assert "equipo" not in _menu(at)
    assert "**juan@atrium.test**" not in texts(at)


def test_mt_h6_invitar_sigue_en_el_panel(e2e, equipo):
    """MT-H6: desde el panel se sigue invitando («➕ Invitar usuario»)."""

    equipo.functions.handlers["invitar"] = lambda body: {
        "id": 9,
        "email": body["email"],
        "vence": None,
    }
    at = _abrir(e2e)
    at.text_input(key="invitar_email").input("luz@estudio.test")
    at = click(at, "Mandar invitación")

    assert equipo.functions.calls == [("invitar", {"email": "luz@estudio.test", "rol": "usuario"})]
    assert "Invitación enviada a luz@estudio.test" in texts(at)
