"""MT-01 · Multiempresa (#58): the signed-in user's empresa and role.

Which rows each user sees is decided by the database (RLS by empresa, see
supabase_schema.sql); this module only reads the membership after login and
lets the super administrador choose which empresa to look at (read-only, D2).
Errors are ``EmpresasError`` with messages ready to show.
"""

from __future__ import annotations

import re
from dataclasses import dataclass
from datetime import UTC, datetime
from typing import TYPE_CHECKING, Any

from atrium import sanidad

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


# --------------------------------------------------------------------------- #
# MT-1b · Invitaciones y contraseña
# --------------------------------------------------------------------------- #
# Who may invite, the cupo (D4) and «one empresa per user» (D1) are decided by the
# database; mailing the link and creating the account are done by the server
# functions in supabase/functions (invitar, aceptar, recuperar). This module only
# validates what the user typed and turns every failure into a message.

CLAVE_MINIMA = 8  # decided 6/12/2026
CLAVE_MAXIMA = 72  # bytes (bcrypt)
ROLES = {USUARIO: "Usuario", ADMIN: "Administrador"}
_MAIL = re.compile(r"^[a-z0-9._%+-]+@[a-z0-9-]+(\.[a-z0-9-]+)+$")


def _mensaje(exc: Exception) -> str:
    """The text of a database or server-function error (ours are in Spanish)."""

    mensaje = getattr(exc, "message", None) or str(exc)
    return str(mensaje).strip() or "Error desconocido."


def validar_mail(texto: Any) -> str:
    mail = str(texto or "").strip().lower()
    if not mail:
        raise EmpresasError("Escribí el mail.")
    if len(mail) > 254 or not _MAIL.match(mail):
        raise EmpresasError("Ese mail no es válido.")
    return mail


def validar_clave(clave: Any, repetida: Any) -> str:
    clave = str(clave or "")
    if len(clave) < CLAVE_MINIMA:
        raise EmpresasError(f"La contraseña tiene que tener al menos {CLAVE_MINIMA} caracteres.")
    if len(clave.encode()) > CLAVE_MAXIMA:
        raise EmpresasError(f"La contraseña puede tener como mucho {CLAVE_MAXIMA} caracteres.")
    if clave != str(repetida or ""):
        raise EmpresasError("Las dos contraseñas no coinciden.")
    return clave


def _funcion(client: Client, nombre: str, cuerpo: dict[str, Any]) -> dict[str, Any]:
    """Call a server function; its {"error": …} answers come back as EmpresasError."""

    try:
        res = client.functions.invoke(nombre, {"body": cuerpo, "responseType": "json"})
    except Exception as exc:  # noqa: BLE001 - FunctionsHttpError carries our message
        if getattr(exc, "name", "") == "FunctionsHttpError":
            raise EmpresasError(_mensaje(exc)) from exc
        raise EmpresasError(f"No se pudo conectar con el servidor: {_mensaje(exc)}") from exc
    return res if isinstance(res, dict) else {}


def invitar(client: Client, email: Any, rol: str, empresa_id: int | None = None) -> dict[str, Any]:
    """Invite ``email`` to the empresa (the caller's, or ``empresa_id`` for the super
    administrador) and mail them the link (MT-H3, MT-H4)."""

    if rol not in ROLES:
        raise EmpresasError("Elegí el rol: Usuario o Administrador.")
    cuerpo: dict[str, Any] = {"email": validar_mail(email), "rol": rol}
    if empresa_id is not None:
        cuerpo["empresa_id"] = int(empresa_id)
    return _funcion(client, "invitar", cuerpo)


def reenviar(client: Client, invitacion_id: int) -> dict[str, Any]:
    """A new link, valid 7 more days (D8); the previous one stops working."""

    return _funcion(client, "invitar", {"reenviar": int(invitacion_id)})


def cancelar_invitacion(client: Client, invitacion_id: int) -> None:
    try:
        client.rpc("cancelar_invitacion", {"p_id": int(invitacion_id)}).execute()
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(_mensaje(exc)) from exc


def estado_invitacion(fila: dict[str, Any], ahora: datetime | None = None) -> str:
    """pendiente, vencida, aceptada or cancelada (vencida is computed, D8)."""

    estado = fila.get("estado") or "pendiente"
    if estado == "pendiente":
        vence = datetime.fromisoformat(str(fila["vence"]).replace("Z", "+00:00"))
        if vence < (ahora or datetime.now(UTC)):
            return "vencida"
    return estado


def list_invitaciones(client: Client, empresa_id: int) -> list[dict[str, Any]]:
    """The empresa's invitations, newest first (only administradores see them)."""

    try:
        res = (
            client.table("invitaciones")
            .select("id, email, rol, estado, vence, enviada_en, created_at")
            .eq("empresa_id", int(empresa_id))
            .order("created_at", desc=True)
            .execute()
        )
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(f"No se pudieron leer las invitaciones: {_mensaje(exc)}") from exc
    return list(res.data or [])


def cupo(client: Client, empresa_id: int) -> tuple[int, int]:
    """(cupo, usuarios activos) of the empresa (D4)."""

    try:
        filas = client.rpc("cupo_empresa", {"empresa": int(empresa_id)}).execute().data or []
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(f"No se pudo leer el cupo: {_mensaje(exc)}") from exc
    if not filas:
        raise EmpresasError("Solo un administrador de la empresa ve su equipo.")
    return int(filas[0]["cupo"]), int(filas[0]["activos"])


def ver_invitacion(client: Client, token: str) -> dict[str, Any] | None:
    """Mail, empresa and state of the invitation a link belongs to (None: unknown link)."""

    try:
        filas = client.rpc("ver_invitacion", {"p_token": str(token)}).execute().data or []
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(f"No se pudo leer la invitación: {_mensaje(exc)}") from exc
    return filas[0] if filas else None


def aceptar_invitacion(client: Client, token: str, clave: Any, repetida: Any) -> dict[str, Any]:
    """Choose a password and join the empresa (MT-H5). Returns {email, empresa}."""

    clave = validar_clave(clave, repetida)
    return _funcion(client, "aceptar", {"token": str(token), "password": clave})


def pedir_recuperacion(client: Client, email: Any) -> str:
    """«Olvidé mi contraseña»: the same answer whether the mail has an account or not."""

    return str(_funcion(client, "recuperar", {"email": validar_mail(email)}).get("mensaje") or "")


def cambiar_clave_con_enlace(client: Client, token_hash: str, clave: Any, repetida: Any) -> Any:
    """Set a new password with the link of the recovery mail; leaves the user signed in."""

    clave = validar_clave(clave, repetida)
    try:
        sesion = client.auth.verify_otp({"token_hash": str(token_hash), "type": "recovery"})
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(
            "El link venció o ya se usó. Pedí uno nuevo con «¿Olvidaste tu contraseña?»."
        ) from exc
    try:
        client.auth.update_user({"password": clave})
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(f"No se pudo guardar la contraseña: {_mensaje(exc)}") from exc
    return getattr(sesion, "user", None)


# --------------------------------------------------------------------------- #
# MT-1c · Panel de usuarios
# --------------------------------------------------------------------------- #
# The database decides who may change whom: only administradores of the empresa
# (or the super administrador), never the super administrador himself, and the
# empresa always keeps one active administrador (MT-CA-10).


def list_usuarios(client: Client, empresa_id: int) -> list[dict[str, Any]]:
    """The empresa's people: user_id, email, rol, activo, ultimo_ingreso,
    super_admin, soy_yo (only administradores get rows)."""

    try:
        filas = client.rpc("usuarios_empresa", {"empresa": int(empresa_id)}).execute().data
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(f"No se pudo leer el equipo: {_mensaje(exc)}") from exc
    return list(filas or [])


def _cambio(client: Client, funcion: str, params: dict[str, Any]) -> None:
    try:
        client.rpc(funcion, params).execute()
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(_mensaje(exc)) from exc


def desactivar(client: Client, user_id: str) -> None:
    """They can't sign in anymore and free their place; their records stay signed."""

    _cambio(client, "desactivar_miembro", {"p_user": str(user_id)})


def reactivar(client: Client, user_id: str) -> None:
    """Only if there is room in the cupo (D7)."""

    _cambio(client, "reactivar_miembro", {"p_user": str(user_id)})


def cambiar_rol(client: Client, user_id: str, rol: str) -> None:
    if rol not in ROLES:
        raise EmpresasError("Elegí el rol: Usuario o Administrador.")
    _cambio(client, "cambiar_rol_miembro", {"p_user": str(user_id), "p_rol": rol})


# --------------------------------------------------------------------------- #
# MT-1d · Panel de empresas (super administrador)
# --------------------------------------------------------------------------- #
CUPO_MINIMO, CUPO_MAXIMO = 1, 100
ESPACIO_MINIMO, ESPACIO_MAXIMO = 50, 50_000  # MB for files (F-05, D13)


def validar_empresa(nombre: Any, cupo: Any) -> tuple[str, int]:
    """Clean name (#53) of 2 to 120 characters and a cupo of 1 to 100 users."""

    limpio = sanidad.revisar(nombre, "el nombre", EmpresasError) or ""
    if not 2 <= len(limpio) <= 120:
        raise EmpresasError("El nombre tiene que tener entre 2 y 120 caracteres.")
    try:
        numero = int(cupo)
    except (TypeError, ValueError):
        raise EmpresasError("El cupo tiene que ser un número de usuarios.") from None
    if not CUPO_MINIMO <= numero <= CUPO_MAXIMO:
        raise EmpresasError(f"El cupo tiene que ser de {CUPO_MINIMO} a {CUPO_MAXIMO} usuarios.")
    return limpio, numero


def resumen_empresas(client: Client) -> list[dict[str, Any]]:
    """Every empresa with cupo, active users, administradores and pending invitations
    (only the super administrador gets rows)."""

    try:
        return list(client.rpc("empresas_resumen", {}).execute().data or [])
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(f"No se pudieron leer las empresas: {_mensaje(exc)}") from exc


def crear_empresa(client: Client, nombre: Any, cupo: Any) -> int:
    """MT-H2: a new empresa (with its 18 rubros and nobody in it yet)."""

    limpio, numero = validar_empresa(nombre, cupo)
    try:
        return int(
            client.rpc("crear_empresa", {"p_nombre": limpio, "p_cupo": numero}).execute().data
        )
    except Exception as exc:  # noqa: BLE001
        raise EmpresasError(_mensaje(exc)) from exc


def editar_empresa(
    client: Client, empresa_id: int, nombre: Any, cupo: Any, espacio_mb: Any = None
) -> None:
    """A cupo below the active users is accepted: nobody is deactivated (D7). The same
    with the space for files (F-05, D13): nothing is deleted, but no more uploads."""

    limpio, numero = validar_empresa(nombre, cupo)
    params: dict[str, Any] = {"p_id": int(empresa_id), "p_nombre": limpio, "p_cupo": numero}
    if espacio_mb is not None:
        try:
            espacio = int(espacio_mb)
        except (TypeError, ValueError):
            raise EmpresasError("El espacio tiene que ser un número de MB.") from None
        if not ESPACIO_MINIMO <= espacio <= ESPACIO_MAXIMO:
            raise EmpresasError("El espacio tiene que ser de 50 a 50.000 MB.")
        params["p_espacio_mb"] = espacio
    _cambio(client, "editar_empresa", params)


def suspender_empresa(client: Client, empresa_id: int, suspendida: bool) -> None:
    """Suspended: its users can't sign in until it is reactivated. Nothing is deleted."""

    _cambio(
        client, "suspender_empresa", {"p_id": int(empresa_id), "p_suspendida": bool(suspendida)}
    )
