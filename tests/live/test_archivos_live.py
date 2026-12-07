"""F-05a · Archivos de obra in the REAL Supabase: table, triggers and Storage policies.

A and B are in one throwaway empresa; C is in another one (see tests/live/conftest.py).
"""

import io
import uuid

import httpx
import pytest
from PIL import Image
from postgrest.exceptions import APIError

from atrium import archivos
from tests.live.conftest import anon_client

pytestmark = pytest.mark.live


def _jpeg() -> bytes:
    salida = io.BytesIO()
    Image.new("RGB", (40, 30), "white").save(salida, "JPEG")
    return salida.getvalue()


def test_live_40_archivos_solo_para_el_equipo(users, obra_de_a):
    """LIVE-40 (F-05a): en la base real, A sube una foto a su obra y B la abre con un
    enlace firmado; otra empresa y alguien sin login no la ven ni la bajan, y nadie
    puede subir a Storage un archivo que no registró antes; lo que no se confirmó no
    lo abre nadie."""

    a, b, c = users.a.client, users.b.client, users.c.client
    fila = archivos.subir(a, obra_de_a, archivos.preparar("frente.jpg", _jpeg()), "Foto")
    assert fila["estado"] == "listo" and fila["autor"] == users.a.email

    # B, de la misma empresa, la lista y la baja.
    assert [x["id"] for x in archivos.list_archivos(b, obra_de_a["id"])] == [fila["id"]]
    enlace = archivos.url(b, fila)
    respuesta = httpx.get(enlace, timeout=30)
    assert respuesta.status_code == 200 and respuesta.content[:3] == b"\xff\xd8\xff"
    usado, total = archivos.espacio(a)
    assert usado >= fila["tamano_bytes"] and total == 500 * 1024 * 1024

    # Otra empresa y alguien sin login: no ven la fila ni el archivo.
    assert c.table("archivos").select("id").eq("id", fila["id"]).execute().data == []
    anon = anon_client()
    with pytest.raises(APIError, match="permission denied"):  # sin login: ni la tabla
        anon.table("archivos").select("id").eq("id", fila["id"]).execute()
    for intruso in (c, anon):
        with pytest.raises(Exception):  # noqa: B017 — storage3 raises its own error types
            intruso.storage.from_(archivos.BUCKET).create_signed_url(fila["ruta"], 60)

    # Nadie sube a Storage algo que no registró, ni pisa uno que existe.
    suelta = f"{obra_de_a['empresa_id']}/{obra_de_a['id']}/{uuid.uuid4()}.jpg"
    for cliente, ruta in ((a, suelta), (b, fila["ruta"]), (c, suelta)):
        with pytest.raises(Exception):  # noqa: B017
            cliente.storage.from_(archivos.BUCKET).upload(
                ruta, _jpeg(), {"content-type": "image/jpeg", "upsert": "false"}
            )
    # Ni marca «listo» un registro sin archivo, ni lo registra en otra empresa.
    hueca = (
        a.table("archivos")
        .insert(
            {
                "obra_id": obra_de_a["id"],
                "tipo": "Foto",
                "nombre": "hueca.jpg",
                "ruta": suelta,
                "extension": "jpg",
                "mime": "image/jpeg",
                "tamano_bytes": 10,
            }
        )
        .execute()
        .data[0]
    )
    with pytest.raises(APIError):
        a.table("archivos").update({"estado": "listo"}).eq("id", hueca["id"]).execute()
    with pytest.raises(APIError):
        c.table("archivos").insert(
            {
                "obra_id": obra_de_a["id"],
                "tipo": "Foto",
                "nombre": "x.jpg",
                "ruta": f"{obra_de_a['empresa_id']}/{obra_de_a['id']}/{uuid.uuid4()}.jpg",
                "extension": "jpg",
                "mime": "image/jpeg",
                "tamano_bytes": 10,
            }
        ).execute()

    # Lo que no se confirmó (aunque haya llegado a Storage) lo ve solo quien lo sube.
    pendiente = (
        a.table("archivos")
        .insert(
            {
                "obra_id": obra_de_a["id"],
                "tipo": "Foto",
                "nombre": "pendiente.jpg",
                "ruta": f"{obra_de_a['empresa_id']}/{obra_de_a['id']}/{uuid.uuid4()}.jpg",
                "extension": "jpg",
                "mime": "image/jpeg",
                "tamano_bytes": len(_jpeg()),
            }
        )
        .execute()
        .data[0]
    )
    a.storage.from_(archivos.BUCKET).upload(
        pendiente["ruta"], _jpeg(), {"content-type": "image/jpeg", "upsert": "false"}
    )
    assert b.table("archivos").select("id").eq("id", pendiente["id"]).execute().data == []
    for cliente in (a, b):
        with pytest.raises(Exception):  # noqa: B017
            cliente.storage.from_(archivos.BUCKET).create_signed_url(pendiente["ruta"], 60)

    # Archivar la oculta de la lista sin borrarla.
    archivos.archivar(b, fila["id"])
    assert archivos.list_archivos(a, obra_de_a["id"]) == []
    assert [x["id"] for x in archivos.list_archivos(a, obra_de_a["id"], archivados=True)] == [
        fila["id"]
    ]
