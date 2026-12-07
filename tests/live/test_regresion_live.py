"""Regresión: the whole app against the REAL Supabase, every day and after each merge.

The other live files check one rule each; these walk through the app the way the
team uses it, so a change that breaks a whole flow (or leaks one empresa's data
to another) is caught even if no single rule test covers it. IDs match
docs/casos-e2e.md (REG-xx).
"""

import contextlib
import uuid
from decimal import Decimal

import pytest
from postgrest.exceptions import APIError

from atrium import finanzas, obras, persistence, proveedores
from tests.live.conftest import PREFIX, anon_client

pytestmark = pytest.mark.live

# Every table the app reads.
TABLAS = (
    "obras",
    "bitacora",
    "presupuesto_items",
    "gastos",
    "rubros",
    "proveedores",
    "proveedor_calificaciones",
    "mensajes",
    "empresas",
    "miembros",
)


@pytest.fixture
def obra_completa(users, obra_de_a, run_id):
    """A's obra with a bitácora note, a per-unit item, a proveedor, a gasto and a rating."""

    a = users.a.client
    estructura = finanzas.find_rubros(a, "Estructura")[0]["id"]
    nota = obras.add_nota(a, obra_de_a["id"], f"{PREFIX} Hormigonado de la platea")
    item, _ = finanzas.add_presupuesto_item(
        a,
        obra_de_a["id"],
        monto="15000",
        moneda="ARS",
        rubro_id=estructura,
        descripcion=f"{PREFIX} Platea",
        tipo_cambio="1200",
        unidad="m2",
        cantidad="10",
        precio_unitario="1500",
    )
    proveedor = proveedores.create_proveedor(
        a, {"nombre": f"{PREFIX} Corralón {run_id}-{uuid.uuid4().hex[:6]}"}
    )
    gasto, _ = finanzas.add_gasto(
        a,
        item["id"],
        monto="4000",
        moneda="ARS",
        descripcion=f"{PREFIX} Hierro del 8",
        tipo_cambio="1200",
        proveedor_id=proveedor["id"],
    )
    proveedores.calificar(a, proveedor["id"], users.a.id, 4, "Entrega a tiempo")
    return {"obra": obra_de_a, "nota": nota, "item": item, "proveedor": proveedor, "gasto": gasto}


def test_reg_01_recorrido_de_una_obra(users, obra_completa):
    """REG-01: una socia carga una obra completa (nota, ítem por m², proveedor, gasto y
    calificación) y su socio de la misma empresa ve todo, con las cuentas bien hechas."""

    b = users.b.client
    obra_id = obra_completa["obra"]["id"]

    assert obras.get_obra(b, obra_id)["nombre"] == obra_completa["obra"]["nombre"]
    notas = obras.list_bitacora(b, obra_id)
    assert [n["nota"] for n in notas] == [f"{PREFIX} Hormigonado de la platea"]
    assert notas[0]["autor"] == users.a.email  # la base firma la nota

    items = {i["id"]: i for i in finanzas.list_presupuesto(b, obra_id)}
    item = items[obra_completa["item"]["id"]]
    assert (item["unidad"], Decimal(item["cantidad"]), Decimal(item["monto"])) == (
        "m2",
        Decimal(10),
        Decimal(15000),
    )
    assert finanzas.detalle_unidad(item)

    res = finanzas.resumen(b, obra_id, "ARS")
    assert res.gastado == Decimal(4000)
    assert res.presupuestado >= Decimal(15000)

    compras = proveedores.compras(b, obra_completa["proveedor"]["id"])
    assert compras.cantidad == 1 and compras.totales == {"ARS": Decimal(4000)}
    promedio, cantidad = proveedores.promedio(
        proveedores.list_calificaciones(b, obra_completa["proveedor"]["id"])
    )
    assert (promedio, cantidad) == (Decimal(4), 1)

    # B also works on it: a second gasto moves the totals.
    finanzas.add_gasto(
        b,
        item["id"],
        monto="1000",
        moneda="ARS",
        descripcion=f"{PREFIX} Alambre",
        tipo_cambio="1200",
    )
    assert finanzas.resumen(users.a.client, obra_id, "ARS").gastado == Decimal(5000)


def test_reg_02_otra_empresa_no_ve_ni_toca_nada(users, obra_completa):
    """REG-02: un usuario de otra empresa no ve ningún dato de la obra (en ninguna tabla)
    y no puede agregarle ni cambiarle nada."""

    c = users.c.client
    ids = {
        "obras": obra_completa["obra"]["id"],
        "bitacora": obra_completa["nota"]["id"],
        "presupuesto_items": obra_completa["item"]["id"],
        "gastos": obra_completa["gasto"]["id"],
        "proveedores": obra_completa["proveedor"]["id"],
    }
    for tabla, fila_id in ids.items():
        assert c.table(tabla).select("id").eq("id", fila_id).execute().data == [], tabla
    assert (
        c.table("proveedor_calificaciones")
        .select("id")
        .eq("proveedor_id", ids["proveedores"])
        .execute()
        .data
        == []
    )
    assert {r["empresa_id"] for r in finanzas.list_rubros(c, incluir_inactivos=True)} == {
        users.otra
    }
    assert {m["user_id"] for m in c.table("miembros").select("user_id").execute().data} == {
        users.c.id
    }
    assert [e["id"] for e in c.table("empresas").select("id").execute().data] == [users.otra]
    assert obras.find_obras(c, obra_completa["obra"]["nombre"]) == []

    intentos = (
        lambda: c.table("bitacora").insert({"obra_id": ids["obras"], "nota": "x"}).execute(),
        lambda: (
            c.table("presupuesto_items")
            .insert(
                {
                    "obra_id": ids["obras"],
                    "rubro_id": obra_completa["item"]["rubro_id"],
                    "monto": 1,
                    "moneda": "ARS",
                }
            )
            .execute()
        ),
        lambda: (
            c.table("gastos")
            .insert(
                {
                    "presupuesto_item_id": ids["presupuesto_items"],
                    "descripcion": "x",
                    "monto": 1,
                    "moneda": "ARS",
                }
            )
            .execute()
        ),
        lambda: (
            c.table("proveedor_calificaciones")
            .insert({"proveedor_id": ids["proveedores"], "estrellas": 1})
            .execute()
        ),
    )
    for intento in intentos:
        with pytest.raises(APIError):
            intento()
    for tabla, cambio in (
        ("obras", {"nombre": "Tomada"}),
        ("gastos", {"descripcion": "Tomado"}),
        ("proveedores", {"notas": "Tomado"}),
    ):
        filas = c.table(tabla).update(cambio).eq("id", ids[tabla]).execute().data
        assert filas == [], tabla

    a = users.a.client
    assert obras.get_obra(a, ids["obras"])["nombre"] == obra_completa["obra"]["nombre"]
    assert len(obras.list_bitacora(a, ids["obras"])) == 1
    assert finanzas.resumen(a, ids["obras"], "ARS").gastado == Decimal(4000)


def test_reg_03_sin_login_no_hay_nada(users, obra_completa):
    """REG-03: sin login no se lee ni se escribe ninguna tabla de la app."""

    anon = anon_client()
    for tabla in TABLAS:
        with contextlib.suppress(APIError):  # ni siquiera puede consultarla: también vale
            assert anon.table(tabla).select("*").limit(1).execute().data == [], tabla
    with pytest.raises(APIError):
        anon.table("bitacora").insert(
            {"obra_id": obra_completa["obra"]["id"], "nota": "x"}
        ).execute()
    with pytest.raises(APIError):
        anon.table("obras").insert({"nombre": f"{PREFIX} Anónima"}).execute()


def test_reg_04_el_historial_del_chat_es_de_cada_uno(users, run_id):
    """REG-04: lo que una persona le pregunta al agente queda en su historial y nadie
    más lo ve, ni siquiera su socio."""

    hilo = f"{PREFIX}-{run_id}"
    persistence.save_exchange(
        users.a.client, users.a.id, hilo, f"{PREFIX} ¿Retiro de frente?", "Tres metros."
    )
    propio = persistence.load_history(users.a.client, users.a.id)
    assert [m.content for m in propio[-2:]] == [f"{PREFIX} ¿Retiro de frente?", "Tres metros."]
    for otro in (users.b, users.c):
        assert persistence.load_history(otro.client, users.a.id) == []
