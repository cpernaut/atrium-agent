"""MT-01 · Multiempresa (#58): the signed-in user's empresa and role.

Which rows each user sees is decided by the database (RLS by empresa, see
supabase_schema.sql); this module only reads the membership after login and
lets the super administrador choose which empresa to look at (read-only, D2).
Errors are ``EmpresasError`` with messages ready to show.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    from supabase import Client


class EmpresasError(Exception):
    """A membership or empresa problem, with a message ready to show."""


ADMIN, USUARIO = "admin", "usuario"


@dataclass(frozen=True)
class Membresia:
    empresa_id: int
    empresa: str
    rol: str
    super_admin: bool = False
    vista_id: int | None = None
    vista: str | None = None

    @property
    def es_admin(self) -> bool:
        return self.rol == ADMIN

    @property
    def viendo_otra(self) -> bool:
        """The super administrador is looking at another empresa (read-only)."""

        return self.vista_id is not None and self.vista_id != self.empresa_id

    @property
    def empresa_visible(self) -> str:
        return self.vista or self.empresa


def entrar(client: Client, registrar: bool = True) -> Membresia:
    """Membership of the signed-in user; with ``registrar`` also records their last
    login (MT-H7). The app calls it again now and then without it, so a user who is
    deactivated (or whose empresa is suspended) is signed out.

    Raises ``EmpresasError`` when the user has no empresa, is deactivated or
    their empresa is suspended: they can't use the app (MT-CA-9).
    """

    try:
        filas = client.rpc("mi_membresia", {"registrar": registrar}).execute().data or []
    except Exception as exc:  # noqa: BLE001 - network or schema: shown as text
        raise EmpresasError(f"No se pudo leer tu empresa: {exc}") from exc
    if not filas:
        raise EmpresasError(
            "Tu usuario no pertenece a ninguna empresa. Pedile al administrador de tu "
            "empresa que te invite."
        )
    fila: dict[str, Any] = filas[0]
    nombre = fila.get("empresa") or "tu empresa"
    if not fila.get("activo"):
        raise EmpresasError(
            f"Tu usuario está desactivado en «{nombre}». Pedile al administrador que lo reactive."
        )
    if fila.get("suspendida"):
        raise EmpresasError(
            f"La empresa «{nombre}» está suspendida. Escribile al administrador de la "
            "plataforma para reactivarla."
        )
    return Membresia(
        empresa_id=int(fila["empresa_id"]),
        empresa=nombre,
        rol=fila.get("rol") or USUARIO,
        super_admin=bool(fila.get("super_admin")),
        vista_id=int(fila["vista_id"]) if fila.get("vista_id") is not None else None,
        vista=fila.get("vista"),
    )


def list_empresas(client: Client) -> list[dict[str, Any]]:
    """Every empresa the user can see: their own, or all for the super administrador."""

    try:
        res = client.table("empresas").select("id, nombre, suspendida").order("nombre").execute()
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(f"No se pudieron leer las empresas: {exc}") from exc
    return list(res.data or [])


def ver_empresa(client: Client, empresa_id: int) -> None:
    """Super administrador only: look at ``empresa_id``'s data (read-only, D2)."""

    try:
        client.rpc("ver_empresa", {"empresa": int(empresa_id)}).execute()
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(f"No se pudo cambiar de empresa: {exc}") from exc
