"""MT-01 · Multiempresa (#58) in the REAL Supabase (see tests/live/conftest.py).

A and B are in one throwaway empresa; C is in another one.
"""

import pytest
from postgrest.exceptions import APIError

from atrium import empresas, obras
from atrium.obra_tools import build_obra_tools
from tests.live.conftest import PREFIX, anon_client

pytestmark = pytest.mark.live


def test_live_33_otra_empresa_no_ve_ni_toca_los_datos(users, obra_de_a):
    """LIVE-33 (MT-CA-1): un usuario de otra empresa no ve la obra, la bitácora ni los
    proveedores de A, y no puede escribir en ellos, ni siquiera salteando la app."""

    users.a.client.table("bitacora").insert(
        {"obra_id": obra_de_a["id"], "nota": f"{PREFIX} nota de A"}
    ).execute()
    users.a.client.table("proveedores").insert({"nombre": f"{PREFIX} Prov de A"}).execute()
    c = users.c.client

    assert c.table("obras").select("id").eq("id", obra_de_a["id"]).execute().data == []
    assert c.table("bitacora").select("id").eq("obra_id", obra_de_a["id"]).execute().data == []
    assert c.table("proveedores").select("id").ilike("nombre", f"{PREFIX}%").execute().data == []
    with pytest.raises(APIError):
        c.table("bitacora").insert({"obra_id": obra_de_a["id"], "nota": "intrusa"}).execute()
    c.table("obras").update({"nombre": "Hackeada"}).eq("id", obra_de_a["id"]).execute()
    assert obras.get_obra(users.a.client, obra_de_a["id"])["nombre"] == obra_de_a["nombre"]
    # B, de la misma empresa que A, sí la ve.
    assert users.b.client.table("obras").select("id").eq("id", obra_de_a["id"]).execute().data


def test_live_34_nadie_se_da_permisos(users):
    """LIVE-34 (MT-01): un usuario no puede sumarse a otra empresa, subir el cupo, hacerse
    super administrador ni mirar otra empresa; sin login no se puede consultar ninguna empresa."""

    c = users.c.client
    with pytest.raises(APIError):
        c.table("miembros").insert({"user_id": users.c.id, "empresa_id": users.empresa}).execute()
    with pytest.raises(APIError):  # empresas es de solo lectura para la app
        c.table("empresas").update({"cupo": 100}).eq("id", users.otra).execute()
    with pytest.raises(APIError):
        c.table("super_admins").insert({"user_id": users.c.id}).execute()
    with pytest.raises(empresas.EmpresasError):
        empresas.ver_empresa(c, users.empresa)

    propias = empresas.list_empresas(c)
    assert [e["id"] for e in propias] == [users.otra]
    assert c.table("empresas").select("cupo").eq("id", users.otra).execute().data[0]["cupo"] == 10
    with pytest.raises(APIError):  # sin login, ni siquiera se puede consultar
        anon_client().table("empresas").select("id").execute()
    m = empresas.entrar(c)
    assert (m.empresa_id, m.rol, m.super_admin) == (users.otra, "usuario", False)


def test_live_35_el_agente_de_otra_empresa_no_ve_la_obra(users, obra_de_a):
    """LIVE-35 (MT-CA-2): las herramientas del agente de un usuario de otra empresa no
    encuentran la obra de A."""

    tools = {t.name: t for t in build_obra_tools(users.c.client, lambda: obra_de_a["id"], [])}
    respuesta = tools["ver_obra"].invoke({})
    assert obra_de_a["nombre"] not in respuesta
