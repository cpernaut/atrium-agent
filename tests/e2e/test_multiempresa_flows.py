"""MT-01 · Multiempresa (#58): login y empresa visible."""

from __future__ import annotations

import streamlit as st

from tests.e2e.conftest import texts


def test_mt_h7_se_ve_la_empresa(e2e):
    """MT-H7: después de entrar, el menú muestra el nombre de la empresa del usuario."""

    at = e2e.login()

    assert not at.exception
    assert "🏢 Atrium Studio" in [c.value for c in at.sidebar.caption]


def test_mt_ca_9_desactivado_no_entra(e2e):
    """MT-CA-9: un usuario desactivado no entra a la app: ve el motivo y se cierra la sesión."""

    e2e.db.membresia["activo"] = False
    at = e2e.login()

    assert "No podés entrar: Tu usuario está desactivado en «Atrium Studio»" in texts(at)
    assert e2e.db.auth.signed_out == 1
    assert "user" not in at.session_state


def test_mt_ca_9_la_sesion_se_revisa_sola_cada_minuto(e2e, monkeypatch):
    """MT-CA-9: con la app abierta y sin tocar nada, cada minuto se vuelve a revisar
    que el usuario siga activo (la pantalla se actualiza sola)."""

    intervalos = {}
    real = st.fragment

    def registrar(func=None, *, run_every=None, **kwargs):
        def decorar(f):
            intervalos[f.__name__] = run_every
            return real(f, run_every=run_every, **kwargs)

        return decorar if func is None else decorar(func)

    monkeypatch.setattr(st, "fragment", registrar)
    at = e2e.login()

    assert not at.exception
    assert intervalos.get("vigilar_membresia") == 60


def test_mt_ca_9_desactivado_con_la_sesion_abierta_sale(e2e):
    """MT-CA-9: si desactivan a un usuario mientras usa la app, en la revisión del
    minuto siguiente se cierra su sesión y ve el motivo en la pantalla de ingreso."""

    at = e2e.login()
    assert "user" in at.session_state
    e2e.db.membresia["activo"] = False
    at.session_state["membresia_validada"] = 0.0  # pasó más de un minuto
    at = at.run()

    assert "user" not in at.session_state
    assert "Se cerró tu sesión: Tu usuario está desactivado" in texts(at)


def test_mt_ca_9_empresa_suspendida_no_entra(e2e):
    """MT-CA-9: con la empresa suspendida nadie de ella entra, y se explica por qué."""

    e2e.db.membresia["suspendida"] = True
    at = e2e.login()

    assert "«Atrium Studio» está suspendida" in texts(at)
    assert "user" not in at.session_state


def test_mt_h1_sin_empresa_no_entra(e2e):
    """MT-H1: alguien con cuenta pero sin empresa no ve nada: se le pide una invitación."""

    e2e.db.membresia = None
    at = e2e.login()

    assert "no pertenece a ninguna empresa" in texts(at)
    assert "user" not in at.session_state


def test_mt_ca_12_super_admin_mira_otra_empresa_en_modo_lectura(e2e):
    """MT-CA-12 / D2: la super administradora elige otra empresa en «Ver empresa» y la
    app avisa que está en modo lectura; al volver a la suya, el aviso desaparece."""

    e2e.db.membresia["super_admin"] = True
    e2e.db.table("empresas").insert({"nombre": "Otra SA", "suspendida": False}).execute()
    at = e2e.login()
    selector = at.sidebar.selectbox(key="ver_empresa")
    assert selector.options == ["Atrium Studio (la tuya)", "Otra SA"]

    at = selector.set_value(2).run()
    assert "Modo lectura: estás viendo «Otra SA»" in texts(at)

    at = at.sidebar.selectbox(key="ver_empresa").set_value(1).run()
    assert "Modo lectura" not in texts(at)


def test_mt_h7_usuario_comun_no_ve_el_selector(e2e):
    """MT-H2: solo la super administradora tiene «Ver empresa»."""

    at = e2e.login()
    assert not [s for s in at.sidebar.selectbox if s.key == "ver_empresa"]
