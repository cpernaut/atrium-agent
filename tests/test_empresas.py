"""MT-01 · The signed-in user's empresa (atrium/empresas.py)."""

from __future__ import annotations

import pytest

from atrium import empresas
from tests.fake_supabase import FakeSupabase


def test_entrar_devuelve_la_membresia():
    db = FakeSupabase()
    m = empresas.entrar(db)
    assert (m.empresa_id, m.empresa, m.es_admin, m.super_admin) == (1, "Atrium Studio", True, False)
    assert not m.viendo_otra and m.empresa_visible == "Atrium Studio"


@pytest.mark.parametrize(
    ("cambio", "mensaje"),
    [
        (None, "no pertenece a ninguna empresa"),
        ({"activo": False}, "está desactivado en «Atrium Studio»"),
        ({"suspendida": True}, "«Atrium Studio» está suspendida"),
    ],
)
def test_sin_empresa_activa_no_se_entra(cambio, mensaje):
    db = FakeSupabase()
    if cambio is None:
        db.membresia = None
    else:
        db.membresia.update(cambio)
    with pytest.raises(empresas.EmpresasError, match=mensaje):
        empresas.entrar(db)


def test_super_admin_mira_otra_empresa():
    db = FakeSupabase()
    db.membresia["super_admin"] = True
    db.table("empresas").insert({"nombre": "Otra SA", "suspendida": False}).execute()
    otra = next(e for e in empresas.list_empresas(db) if e["nombre"] == "Otra SA")

    empresas.ver_empresa(db, otra["id"])
    m = empresas.entrar(db)

    assert m.viendo_otra and m.empresa_visible == "Otra SA"


def test_errores_de_red_se_explican():
    db = FakeSupabase()
    db.fail = "sin conexión"
    with pytest.raises(empresas.EmpresasError, match="No se pudo leer tu empresa"):
        empresas.entrar(db)
