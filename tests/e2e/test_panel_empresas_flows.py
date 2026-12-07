"""MT-1d · Panel de empresas (#58): 🗂️ Empresas de la super administradora, con la app real."""

from __future__ import annotations

import pytest

from tests.e2e.conftest import click, texts
from tests.e2e.test_navegacion_flows import _menu


@pytest.fixture
def plataforma(e2e):
    db = e2e.db
    db.membresia["super_admin"] = True
    db.resumen.append(
        {
            "id": 2,
            "nombre": "Constructora Sur",
            "cupo": 3,
            "suspendida": False,
            "activos": 1,
            "administradores": 1,
            "pendientes": 1,
            "es_la_mia": False,
        }
    )
    return db


def _abrir(e2e):
    at = e2e.login()
    assert "empresas" in _menu(at)
    return e2e.ir_a(at, "empresas")


def test_mt_h2_lista_de_empresas(e2e, plataforma):
    """MT-H2: la super administradora ve cada empresa con su estado, usuarios activos
    sobre el cupo e invitaciones pendientes; la suya está marcada."""

    at = _abrir(e2e)
    titulos = [x.label for x in at.expander]

    assert "Atrium Studio · Activa · 3 de 10 usuarios · la tuya" in titulos
    assert "Constructora Sur · Activa · 1 de 3 usuarios · 1 invitación pendiente" in titulos


def test_mt_ca_4_crear_una_empresa(e2e, plataforma):
    """MT-CA-4: la super administradora crea una empresa con cupo 3 y aparece con
    «0 de 3»; el formulario queda vacío."""

    at = _abrir(e2e)
    at.text_input(key="empresa_nueva_nombre").input("  Obras del Plata ")
    at.number_input(key="empresa_nueva_cupo").set_value(3)
    at = click(at, "Crear empresa")

    assert ("crear_empresa", {"p_nombre": "Obras del Plata", "p_cupo": 3}) in plataforma.rpc_calls
    assert "Empresa «Obras del Plata» creada, con 0 de 3 lugares en uso." in texts(at)
    assert "Obras del Plata · Activa · 0 de 3 usuarios" in [x.label for x in at.expander]
    assert "Todavía no tiene administrador: invitalo acá abajo." in texts(at)
    assert at.text_input(key="empresa_nueva_nombre").value == ""


def test_mt_h2_nombre_invalido_o_repetido(e2e, plataforma):
    """MT-H2: un nombre muy corto no se manda y uno repetido se rechaza con el motivo;
    lo escrito queda en el formulario."""

    at = _abrir(e2e)
    at.text_input(key="empresa_nueva_nombre").input("X")
    at = click(at, "Crear empresa")
    assert "No se creó la empresa: El nombre tiene que tener entre 2 y 120 caracteres." in texts(at)

    def repetida(_p):
        raise RuntimeError("Ya hay una empresa con ese nombre.")

    plataforma.rpcs["crear_empresa"] = repetida
    at.text_input(key="empresa_nueva_nombre").input("constructora sur")
    at = click(at, "Crear empresa")
    assert "No se creó la empresa: Ya hay una empresa con ese nombre." in texts(at)
    assert at.text_input(key="empresa_nueva_nombre").value == "constructora sur"


def test_mt_h2_editar_nombre_y_cupo(e2e, plataforma):
    """MT-H2 (D7): se cambian el nombre y el cupo; con menos cupo que activos se avisa
    que nadie queda afuera pero no se puede sumar gente."""

    at = _abrir(e2e)
    at.text_input(key="empresa_nombre_2").input("Constructora del Sur")
    at.number_input(key="empresa_cupo_2").set_value(1)
    at = at.button(key="FormSubmitter:empresa_editar_2-Guardar cambios").click().run()

    assert (
        "editar_empresa",
        {"p_id": 2, "p_nombre": "Constructora del Sur", "p_cupo": 1, "p_espacio_mb": 500},
    ) in plataforma.rpc_calls
    assert "«Constructora del Sur» quedó con cupo de 1 usuarios y 500 MB para archivos." in texts(
        at
    )

    plataforma.resumen[1]["activos"] = 2
    at = at.run()
    assert "Tiene 2 usuarios activos y un cupo de 1: nadie queda afuera" in texts(at)


def test_d13_espacio_de_archivos_por_empresa(e2e, plataforma):
    """F-05 D13: la super administradora ve cuánto espacio usa cada empresa y se lo
    cambia como el cupo."""

    plataforma.resumen[1].update(espacio_mb=500, usado_bytes=120 * 1024 * 1024)
    at = _abrir(e2e)
    assert any("120 MB de 500 MB" in x.label for x in at.expander)

    at.number_input(key="empresa_espacio_2").set_value(2000)
    at = at.button(key="FormSubmitter:empresa_editar_2-Guardar cambios").click().run()

    esperado = {"p_id": 2, "p_nombre": "Constructora Sur", "p_cupo": 3, "p_espacio_mb": 2000}
    assert ("editar_empresa", esperado) in plataforma.rpc_calls
    assert "y 2.000 MB para archivos." in texts(at)


def test_mt_h3_invitar_al_administrador_de_una_empresa(e2e, plataforma):
    """MT-H3: desde la empresa se invita a su administrador (rol administrador, en esa
    empresa)."""

    plataforma.functions.handlers["invitar"] = lambda body: {
        "id": 5,
        "email": body["email"],
        "vence": None,
    }
    at = _abrir(e2e)
    at.text_input(key="empresa_invitar_mail_2").input("Jefe@Sur.test")
    at = at.button(key="FormSubmitter:empresa_invitar_2-Mandar invitación").click().run()

    assert plataforma.functions.calls == [
        ("invitar", {"email": "jefe@sur.test", "rol": "admin", "empresa_id": 2})
    ]
    assert "Invitación enviada a jefe@sur.test." in texts(at)


def test_mt_h2_suspender_y_reactivar_con_confirmacion(e2e, plataforma):
    """MT-H2: suspender pide confirmación explicando que sus usuarios no entran y que no
    se borra nada; después se puede reactivar."""

    at = _abrir(e2e)
    at = at.button(key="empresa_suspender_2").click().run()
    assert "no van a poder entrar hasta que la reactives" in texts(at)
    at = at.button(key="empresa_suspender_confirmar").click().run()

    assert ("suspender_empresa", {"p_id": 2, "p_suspendida": True}) in plataforma.rpc_calls
    assert "«Constructora Sur» quedó suspendida." in texts(at)
    assert "Constructora Sur · Suspendida · 1 de 3 usuarios · 1 invitación pendiente" in [
        x.label for x in at.expander
    ]

    at = at.button(key="empresa_reactivar_2").click().run()
    at = at.button(key="empresa_suspender_confirmar").click().run()
    assert ("suspender_empresa", {"p_id": 2, "p_suspendida": False}) in plataforma.rpc_calls


def test_mt_h2_la_propia_empresa_no_se_suspende(e2e, plataforma):
    """MT-H2: la empresa de la super administradora no tiene «Suspender» (se quedaría
    afuera)."""

    at = _abrir(e2e)

    assert not any(b.key == "empresa_suspender_1" for b in at.button)
    assert "Tu propia empresa no se puede suspender." in texts(at)


def test_mt_h2_solo_la_super_administradora_ve_empresas(e2e, plataforma):
    """MT-H2: un administrador de empresa no tiene 🗂️ Empresas en el menú ni la abre
    con el link."""

    plataforma.membresia["super_admin"] = False
    at = e2e.login()
    assert "empresas" not in _menu(at)
    at = e2e.ir_a(at, "empresas")

    assert not any(h.value == "Empresas" for h in at.header)
