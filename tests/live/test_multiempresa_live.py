"""MT-01 · Multiempresa (#58) in the REAL Supabase (see tests/live/conftest.py).

A and B are in one throwaway empresa; C is in another one.
"""

import secrets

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


def test_live_36_invitar_respeta_rol_cupo_y_empresa(users, admin, run_id):
    """LIVE-36 (MT-1b): en la base real, el administrador invita; un usuario común no puede;
    nadie lee el token; sin login el link muestra solo su empresa; y aceptar lo hace
    únicamente el servidor."""

    mail = f"e2e-invitado-{run_id}@atrium.test"
    fila = (
        users.a.client.rpc("crear_invitacion", {"p_email": mail, "p_rol": "usuario"})
        .execute()
        .data[0]
    )
    assert len(fila["token"]) == 64 and fila["email"] == mail

    with pytest.raises(APIError):
        users.b.client.rpc("crear_invitacion", {"p_email": f"x-{mail}"}).execute()
    with pytest.raises(APIError):
        users.a.client.table("invitaciones").select("token_hash").execute()
    assert (
        users.c.client.table("invitaciones").select("id").eq("id", fila["id"]).execute().data == []
    )
    assert (
        users.b.client.table("invitaciones").select("id").eq("id", fila["id"]).execute().data == []
    )

    link = anon_client().rpc("ver_invitacion", {"p_token": fila["token"]}).execute().data
    assert link == [{"email": mail, "empresa": f"{PREFIX} Empresa {run_id}", "estado": "pendiente"}]
    with pytest.raises(APIError):
        users.a.client.rpc(
            "aceptar_invitacion", {"p_token": fila["token"], "p_user": users.a.id}
        ).execute()

    users.a.client.rpc("cancelar_invitacion", {"p_id": fila["id"]}).execute()
    estado = anon_client().rpc("ver_invitacion", {"p_token": fila["token"]}).execute().data
    assert estado[0]["estado"] == "cancelada"


def test_live_37_cupo_lleno_no_se_invita(users, admin, run_id):
    """LIVE-37 (MT-CA-6, D4): con todos los lugares ocupados la base no deja invitar, y
    tampoco sumar un miembro por fuera de las invitaciones."""

    admin.table("empresas").update({"cupo": 2}).eq("id", users.empresa).execute()  # A y B
    try:
        with pytest.raises(APIError, match="lugares"):
            users.a.client.rpc(
                "crear_invitacion", {"p_email": f"e2e-lleno-{run_id}@atrium.test"}
            ).execute()
        extra = admin.auth.admin.create_user(
            {
                "email": f"e2e-extra-{run_id}@atrium.test",
                "password": secrets.token_urlsafe(18),
                "email_confirm": True,
            }
        ).user
        try:
            with pytest.raises(APIError, match="cupo"):
                admin.table("miembros").insert(
                    {"user_id": extra.id, "empresa_id": users.empresa}
                ).execute()
        finally:
            admin.auth.admin.delete_user(extra.id)
    finally:
        admin.table("empresas").update({"cupo": 10}).eq("id", users.empresa).execute()


def test_live_38_panel_de_usuarios(users, admin, run_id):
    """LIVE-38 (MT-1c): en la base real, el administrador ve a la gente de su empresa,
    desactiva y reactiva a un usuario; un usuario común, otra empresa y alguien sin login
    no ven ni tocan nada; y el único administrador no puede quitarse el rol."""

    a, b = users.a.client, users.b.client
    lista = {
        u["email"]: u for u in a.rpc("usuarios_empresa", {"empresa": users.empresa}).execute().data
    }
    assert users.b.email in lista and lista[users.a.email]["soy_yo"]
    assert b.rpc("usuarios_empresa", {"empresa": users.empresa}).execute().data == []
    assert a.rpc("usuarios_empresa", {"empresa": users.otra}).execute().data == []
    with pytest.raises(APIError):  # sin login, ni los mails del equipo ni nada
        anon_client().rpc("usuarios_empresa", {"empresa": users.empresa}).execute()

    with pytest.raises(APIError):
        b.rpc("desactivar_miembro", {"p_user": users.a.id}).execute()
    with pytest.raises(APIError):
        a.rpc("desactivar_miembro", {"p_user": users.c.id}).execute()  # otra empresa

    a.rpc("desactivar_miembro", {"p_user": users.b.id}).execute()
    estado = admin.table("miembros").select("activo").eq("user_id", users.b.id).execute().data
    assert estado == [{"activo": False}]
    a.rpc("reactivar_miembro", {"p_user": users.b.id}).execute()
    estado = admin.table("miembros").select("activo").eq("user_id", users.b.id).execute().data
    assert estado == [{"activo": True}]

    with pytest.raises(APIError, match="único administrador"):
        a.rpc("cambiar_rol_miembro", {"p_user": users.a.id, "p_rol": "usuario"}).execute()


def test_live_39_solo_el_super_administrador_gestiona_empresas(users, admin, run_id):
    """LIVE-39 (MT-1d): en la base real, ni un administrador de empresa ni alguien sin
    login pueden ver, crear, editar ni suspender empresas."""

    a = users.a.client
    assert a.rpc("empresas_resumen", {}).execute().data == []
    for funcion, params in (
        ("crear_empresa", {"p_nombre": f"{PREFIX} Intrusa {run_id}", "p_cupo": 5}),
        ("editar_empresa", {"p_id": users.empresa, "p_nombre": f"{PREFIX} Tomada", "p_cupo": 99}),
        ("suspender_empresa", {"p_id": users.otra, "p_suspendida": True}),
    ):
        with pytest.raises(APIError):
            a.rpc(funcion, params).execute()
        with pytest.raises(APIError):
            anon_client().rpc(funcion, params).execute()
    with pytest.raises(APIError):
        anon_client().rpc("empresas_resumen", {}).execute()

    otra = (
        admin.table("empresas")
        .select("nombre, cupo, suspendida")
        .eq("id", users.otra)
        .execute()
        .data[0]
    )
    assert not otra["suspendida"]
    assert (
        admin.table("empresas")
        .select("id")
        .eq("nombre", f"{PREFIX} Intrusa {run_id}")
        .execute()
        .data
        == []
    )
