"""A tiny in-memory stand-in for the Supabase query builder used by the domain."""

from __future__ import annotations

import copy
import itertools
from collections import defaultdict
from datetime import date
from decimal import Decimal
from types import SimpleNamespace

# Column defaults from supabase_schema.sql, applied on insert like Postgres does.
_DEFAULTS = {
    "obras": {"estado": "Planificación", "moneda": "ARS", "avance": 0},
    "bitacora": {"fecha": date.today().isoformat()},
    "rubros": {"orden": 1000, "activo": True},
    "presupuesto_items": {"anulado": False, "es_imprevistos": False, "unidad": "global"},
    "gastos": {"anulado": False},
    "proveedores": {"archivado": False, "rubro_ids": []},
    "archivos": {
        "estado": "subiendo",
        "archivado": False,
        "fecha": date.today().isoformat(),
        "autor": "caro@atrium.test",
        "bitacora_id": None,
        "gasto_id": None,
        "presupuesto_item_id": None,
        "descripcion": None,
    },
}


class FakeStorage:
    """Supabase Storage (F-05): ``objetos[ruta] = (bytes, content-type)``."""

    def __init__(self):
        self.objetos: dict[str, tuple[bytes, str]] = {}
        self.falla_subida: str | None = None  # message to raise on upload

    def from_(self, bucket):
        storage = self

        class _Bucket:
            def upload(self, path, file, file_options=None):
                if storage.falla_subida:
                    raise RuntimeError(storage.falla_subida)
                storage.objetos[path] = (bytes(file), (file_options or {}).get("content-type", ""))
                return SimpleNamespace(path=path)

            def create_signed_url(self, path, expires_in, options=None):
                descarga = (options or {}).get("download")
                url = f"https://storage.test/{bucket}/{path}?token=t&exp={expires_in}"
                if descarga:
                    url += f"&download={descarga}"
                return {"signedURL": url, "signedUrl": url}

        return _Bucket()


def _sort_key(value):
    """Numbers sort as numbers (like Postgres), everything else as text."""

    if isinstance(value, (int, float, Decimal)) and not isinstance(value, bool):
        return (0, value, "")
    return (1, 0, str(value or ""))


class _Query:
    def __init__(self, db: FakeSupabase, table: str):
        self.db, self.table_name = db, table
        self.filters: list = []
        self.orders: list = []
        self.max_rows: int | None = None
        self.offset = 0
        self.op, self.payload = "select", None

    # builders -------------------------------------------------------------
    def select(self, *_):
        return self

    def eq(self, col, value):
        self.filters.append(lambda r: r.get(col) == value)
        return self

    def is_(self, col, value):
        assert value == "null", "the fake only supports is_(col, 'null')"
        self.filters.append(lambda r: r.get(col) is None)
        return self

    def ilike(self, col, pattern):
        needle = pattern.strip("%").lower()
        self.filters.append(lambda r: needle in str(r.get(col) or "").lower())
        return self

    def order(self, col, desc=False):
        self.orders.append((col, desc))
        return self

    def limit(self, n):
        self.max_rows = n
        return self

    def range(self, start, end):
        self.offset, self.max_rows = start, end - start + 1
        return self

    def insert(self, payload):
        self.op, self.payload = "insert", payload
        return self

    def update(self, payload):
        self.op, self.payload = "update", payload
        return self

    # execution ------------------------------------------------------------
    def execute(self):
        if self.db.fail:
            raise RuntimeError(self.db.fail)
        rows = self.db.tables.setdefault(self.table_name, [])
        if self.op == "insert":
            new = []
            for item in self.payload if isinstance(self.payload, list) else [self.payload]:
                row = {"id": next(self.db.ids[self.table_name]), "created_at": f"t{len(rows):04d}"}
                row.update(_DEFAULTS.get(self.table_name, {}))
                row.update(item)
                rows.append(row)
                new.append(copy.deepcopy(row))
            return SimpleNamespace(data=new)
        matched = [r for r in rows if all(f(r) for f in self.filters)]
        if self.op == "update":
            for row in matched:
                row.update(self.payload)
            return SimpleNamespace(data=copy.deepcopy(matched))
        for col, desc in reversed(self.orders):
            matched.sort(key=lambda r, c=col: _sort_key(r.get(c)), reverse=desc)
        limite = self.max_rows
        if self.db.max_rows_por_respuesta is not None:  # like PostgREST's max-rows
            limite = min(limite or 10**9, self.db.max_rows_por_respuesta)
        fin = None if limite is None else self.offset + limite
        return SimpleNamespace(data=copy.deepcopy(matched[self.offset : fin]))


class FakeFunctions:
    """The server functions (supabase/functions): ``handlers[name](body)`` answers.

    A handler raises ``FunctionsHttpError`` to answer {"error": ...} like the real ones.
    """

    def __init__(self):
        self.handlers: dict = {}
        self.calls: list[tuple[str, dict]] = []

    def invoke(self, name, invoke_options=None):
        body = (invoke_options or {}).get("body") or {}
        self.calls.append((name, body))
        return self.handlers[name](body)


class FakeSupabase:
    def __init__(self):
        self.tables: dict[str, list[dict]] = {}
        self.ids = defaultdict(lambda: itertools.count(1))  # one sequence per table
        self.fail: str | None = None
        self.max_rows_por_respuesta: int | None = None
        # MT-01: the signed-in user's membership, as mi_membresia() returns it.
        self.membresia = {
            "empresa_id": 1,
            "empresa": "Atrium Studio",
            "rol": "admin",
            "activo": True,
            "suspendida": False,
            "super_admin": False,
            "vista_id": 1,
            "vista": "Atrium Studio",
        }
        self.tables["empresas"] = [{"id": 1, "nombre": "Atrium Studio", "suspendida": False}]
        next(self.ids["empresas"])  # id 1 is taken
        # MT-1b: cupo of the signed-in user's empresa and its active users.
        self.cupo, self.activos = 5, 1
        self.functions = FakeFunctions()
        self.storage = FakeStorage()
        self.espacio_mb, self.usado_bytes = 500, 0
        self.rpc_calls: list[tuple[str, dict]] = []
        self.rpcs = {
            "mi_membresia": lambda _p: [dict(self.membresia)] if self.membresia else [],
            "ver_empresa": self._ver_empresa,
            "cupo_empresa": lambda _p: [{"cupo": self.cupo, "activos": self.activos}],
            "usuarios_empresa": lambda _p: [dict(u) for u in self.usuarios],
            "espacio_archivos": lambda _p: [
                {"usado_bytes": self.usado_bytes, "espacio_mb": self.espacio_mb}
            ],
            "desactivar_miembro": lambda p: self._miembro(p, activo=False),
            "reactivar_miembro": lambda p: self._miembro(p, activo=True),
            "cambiar_rol_miembro": lambda p: self._miembro(p, rol=p["p_rol"]),
            "empresas_resumen": lambda _p: [dict(e) for e in self.resumen],
            "crear_empresa": self._crear_empresa,
            "editar_empresa": lambda p: self._empresa(
                p["p_id"],
                nombre=p["p_nombre"],
                cupo=p["p_cupo"],
                **({"espacio_mb": p["p_espacio_mb"]} if "p_espacio_mb" in p else {}),
            ),
            "suspender_empresa": lambda p: self._empresa(p["p_id"], suspendida=p["p_suspendida"]),
        }
        # MT-1d: what empresas_resumen() returns to the super administrador.
        self.resumen: list[dict] = [
            {
                "id": 1,
                "nombre": "Atrium Studio",
                "cupo": 10,
                "suspendida": False,
                "activos": 3,
                "administradores": 1,
                "pendientes": 0,
                "es_la_mia": True,
            }
        ]
        # MT-1c: the people of the empresa, as usuarios_empresa() returns them.
        self.usuarios: list[dict] = [
            {
                "user_id": "u-caro",
                "email": "caro@atrium.test",
                "rol": "admin",
                "activo": True,
                "ultimo_ingreso": "2026-12-06T12:00:00+00:00",
                "super_admin": False,
                "soy_yo": True,
            }
        ]

    def _miembro(self, params, **cambios):
        """desactivar/reactivar/cambiar_rol: applies the change to self.usuarios."""

        usuario = next(u for u in self.usuarios if u["user_id"] == params["p_user"])
        usuario.update(cambios)
        return None

    def _crear_empresa(self, params):
        nuevo = max(e["id"] for e in self.resumen) + 1
        self.resumen.append(
            {
                "id": nuevo,
                "nombre": params["p_nombre"],
                "cupo": params["p_cupo"],
                "suspendida": False,
                "activos": 0,
                "administradores": 0,
                "pendientes": 0,
                "es_la_mia": False,
            }
        )
        return nuevo

    def _empresa(self, empresa_id, **cambios):
        next(e for e in self.resumen if e["id"] == empresa_id).update(cambios)
        return None

    def _ver_empresa(self, params):
        empresa = next(e for e in self.tables["empresas"] if e["id"] == params["empresa"])
        self.membresia.update(vista_id=empresa["id"], vista=empresa["nombre"])
        return []

    def table(self, name):
        return _Query(self, name)

    def rpc(self, name, params=None):
        """A database function: ``self.rpcs[name](params)`` gives its rows."""

        db = self

        class _Rpc:
            def execute(self):
                if db.fail:
                    raise RuntimeError(db.fail)
                db.rpc_calls.append((name, dict(params or {})))
                return SimpleNamespace(data=db.rpcs[name](params or {}))

        return _Rpc()


def seed_rubros(db: FakeSupabase) -> None:
    """The rubros precargados by supabase_schema.sql."""

    from atrium.finanzas import RUBROS_INICIALES

    for nombre, orden in RUBROS_INICIALES:
        db.table("rubros").insert({"nombre": nombre, "orden": orden}).execute()
