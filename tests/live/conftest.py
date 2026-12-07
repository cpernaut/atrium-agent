"""Fixtures for the live suite: runs against the REAL Supabase project.

Skipped unless these env vars are set (GitHub Actions secrets in the
"E2E contra Supabase" workflow):

    E2E_SUPABASE_URL, E2E_SUPABASE_ANON_KEY, E2E_SUPABASE_SERVICE_ROLE_KEY

The service key is used only to create two throwaway users and to clean up
afterwards; every check runs with the anon key, as the app does. Everything
the suite creates is named ``[E2E] …`` and deleted at the end, even on failure.
"""

from __future__ import annotations

import os
import secrets
import uuid
from types import SimpleNamespace

import pytest
from supabase import Client, create_client

REQUIRED = ("E2E_SUPABASE_URL", "E2E_SUPABASE_ANON_KEY", "E2E_SUPABASE_SERVICE_ROLE_KEY")
PREFIX = "[E2E]"


def pytest_collection_modifyitems(config, items):
    missing = [name for name in REQUIRED if not os.getenv(name)]
    if not missing:
        return
    skip = pytest.mark.skip(reason=f"suite contra Supabase real: faltan {', '.join(missing)}")
    for item in items:
        if "tests/live" in str(item.fspath):
            item.add_marker(skip)


def _env(name: str) -> str:
    return os.environ[name]


def anon_client() -> Client:
    return create_client(_env("E2E_SUPABASE_URL"), _env("E2E_SUPABASE_ANON_KEY"))


@pytest.fixture(scope="session")
def admin() -> Client:
    return create_client(_env("E2E_SUPABASE_URL"), _env("E2E_SUPABASE_SERVICE_ROLE_KEY"))


@pytest.fixture(scope="session")
def run_id() -> str:
    return uuid.uuid4().hex[:8]


def _make_user(admin: Client, run_id: str, label: str):
    email = f"e2e-{label}-{run_id}@atrium.test"
    password = secrets.token_urlsafe(18)
    created = admin.auth.admin.create_user(
        {"email": email, "password": password, "email_confirm": True}
    ).user
    client = anon_client()
    client.auth.sign_in_with_password({"email": email, "password": password})
    return SimpleNamespace(id=created.id, email=email, client=client)


def _make_empresa(admin: Client, nombre: str) -> int:
    """MT-01: a throwaway empresa (it gets its 18 rubros from the database)."""

    return admin.table("empresas").insert({"nombre": nombre, "cupo": 10}).execute().data[0]["id"]


def _sumar(admin: Client, empresa_id: int, user, rol: str = "usuario") -> None:
    admin.table("miembros").insert(
        {"user_id": user.id, "empresa_id": empresa_id, "rol": rol}
    ).execute()


@pytest.fixture(scope="session")
def users(admin, run_id):
    """Two signed-in team members, A and B, of one throwaway empresa, and C, of
    another one (MT-01). Removed with all their data at the end."""

    made, empresas_ids = [], []
    try:
        empresas_ids.append(_make_empresa(admin, f"{PREFIX} Empresa {run_id}"))
        empresas_ids.append(_make_empresa(admin, f"{PREFIX} Otra {run_id}"))
        made.append(_make_user(admin, run_id, "a"))
        made.append(_make_user(admin, run_id, "b"))
        made.append(_make_user(admin, run_id, "c"))
        _sumar(admin, empresas_ids[0], made[0], "admin")
        _sumar(admin, empresas_ids[0], made[1])
        _sumar(admin, empresas_ids[1], made[2])
        yield SimpleNamespace(
            a=made[0], b=made[1], c=made[2], empresa=empresas_ids[0], otra=empresas_ids[1]
        )
    finally:
        cleanup(admin, [u.id for u in made], empresas_ids)


def cleanup(admin: Client, user_ids: list[str], empresas_ids: list[int] = ()) -> None:
    """Delete ONLY what this run's throwaway users created, then the users.

    Never by name: an obra called «[E2E] …» by someone else (or by another
    run) must survive. Child rows first, then obras (their cascade takes any
    rows other users added to them), proveedores, rubros, history and the users.
    """

    # Rows that point at other users' rows first (B's rating of A's proveedor).
    # Table by table (all users' gastos before any item: B may log a gasto on A's item).
    for tabla in ("gastos", "presupuesto_items", "bitacora", "proveedor_calificaciones"):
        for user_id in user_ids:
            admin.table(tabla).delete().eq("creado_por", user_id).execute()
    # MT-1b: invitations point at their author and at the empresa.
    for empresa_id in empresas_ids:
        admin.table("invitaciones").delete().eq("empresa_id", empresa_id).execute()
    for user_id in user_ids:
        admin.table("invitaciones").delete().eq("creado_por", user_id).execute()
    # F-05a: Storage objects are not removed by the obra's cascade (only the rows).
    for user_id in user_ids:
        filas = admin.table("archivos").select("ruta").eq("creado_por", user_id).execute().data
        rutas = [f["ruta"] for f in filas or []]
        if rutas:
            admin.storage.from_("archivos-obra").remove(rutas)
    for user_id in user_ids:
        admin.table("obras").delete().eq("creado_por", user_id).execute()
        admin.table("proveedores").delete().eq("creado_por", user_id).execute()
        admin.table("rubros").delete().eq("creado_por", user_id).execute()
        admin.table("mensajes").delete().eq("user_id", user_id).execute()
        admin.auth.admin.delete_user(user_id)
    # MT-01: the throwaway empresas, with their seeded rubros (only this run's ids).
    for empresa_id in empresas_ids:
        for tabla in ("obras", "proveedores", "rubros"):
            admin.table(tabla).delete().eq("empresa_id", empresa_id).execute()
        admin.table("miembros").delete().eq("empresa_id", empresa_id).execute()
        admin.table("empresas").delete().eq("id", empresa_id).execute()


@pytest.fixture
def obra_de_a(users, run_id):
    """A fresh obra created by user A through RLS."""

    nombre = f"{PREFIX} Casa {run_id}-{uuid.uuid4().hex[:4]}"
    fila = (
        users.a.client.table("obras")
        .insert({"nombre": nombre, "municipio": "La Plata"})
        .execute()
        .data[0]
    )
    return fila
