"""F-05a · Fotos y documentos (#22): la pestaña «Archivos» de la obra activa, con la
app real, Storage simulado y archivos de verdad (fotos con GPS, PDF, DWG)."""

from __future__ import annotations

import io

import pytest
from PIL import Image

from atrium import finanzas, obras
from tests.e2e.conftest import texts
from tests.test_archivos import DWG, PDF, foto, office
from ui_utils import texto_seguro

ARCHIVOS = 3  # «Archivos» tab in 🏗️ Obra activa


@pytest.fixture
def obra(e2e):
    creada = obras.create_obra(e2e.db, {"nombre": "Casa Lote 12", "municipio": "La Plata"})
    e2e.db.table("bitacora").insert(
        {"obra_id": creada["id"], "nota": "Hormigonado de la platea"}
    ).execute()
    rubro = finanzas.find_rubros(e2e.db, "Estructura")[0]["id"]
    item, _ = finanzas.add_presupuesto_item(
        e2e.db, creada["id"], monto=1_000_000, moneda="ARS", rubro_id=rubro, descripcion="Platea"
    )
    finanzas.add_gasto(e2e.db, item["id"], monto=150_000, moneda="ARS", descripcion="Seña hierro")
    return creada


def _abrir(e2e):
    at = e2e.login()
    return at


def _tab(at):
    return at.tabs[ARCHIVOS]


def _subir(at, archivos, tipo="Foto", vinculo="La obra", elegido=None):
    at.get("file_uploader")[0].set_value(archivos)
    at.selectbox(key="archivos_tipo").set_value(tipo)
    at.radio(key="archivos_vinculo").set_value(vinculo)
    at = at.run()
    if elegido is not None:
        clave = {
            "Nota de bitácora": "bitacora_id",
            "Gasto": "gasto_id",
            "Ítem del presupuesto": "presupuesto_item_id",
        }[vinculo]
        at.selectbox(key=f"archivos_vinculo_{clave}").set_value(elegido)
    return at.button(key="archivos_subir").click().run()


def _enlaces(at) -> dict[str, list[str]]:
    botones = _tab(at).get("link_button")
    resultado: dict[str, list[str]] = {}
    for boton in botones:
        resultado.setdefault(boton.proto.label, []).append(boton.proto.url)
    return resultado


def test_f05_ca_1_subir_una_foto(e2e, obra):
    """F-05-CA-1: una foto del celular se sube a la obra y aparece en la galería con
    fecha y autor, achicada a 1600 px y sin la ubicación GPS."""

    at = _subir(_abrir(e2e), ("IMG_0001.JPG", foto(), "image/jpeg"))

    assert "1 archivo subido." in texts(at)
    [ruta] = e2e.db.storage.objetos
    datos, tipo = e2e.db.storage.objetos[ruta]
    assert tipo == "image/jpeg"
    with Image.open(io.BytesIO(datos)) as imagen:
        assert max(imagen.size) == 1600 and not imagen.getexif().get_ifd(0x8825)
    assert [i.proto.imgs[0].url for i in _tab(at).get("image")][0].startswith(
        "https://storage.test/"
    )
    assert "20/11/2026 · caro@atrium.test" in texts(at)


def test_f05_ca_6_lo_que_no_se_acepta_no_se_sube(e2e, obra):
    """F-05-CA-6: un SVG o un DOCM no se pueden ni elegir, y un archivo de más de 50 MB
    o uno cuyo contenido no coincide con su extensión se rechazan con su motivo; no se
    sube nada."""

    at = _abrir(e2e)
    uploader = at.get("file_uploader")[0]
    permitidas = set(uploader.proto.type)
    assert ".svg" not in permitidas and ".docm" not in permitidas and ".html" not in permitidas
    # Even if someone forces them past the browser, Streamlit refuses them.
    uploader.set_value(
        [
            ("fachada.svg", b"<svg xmlns='http://www.w3.org/2000/svg'/>", "image/svg+xml"),
            ("contrato.docm", office("docx", macros=True), "application/octet-stream"),
        ]
    )
    forzado = at.run()
    assert forzado.exception and "Invalid file extension" in forzado.exception[0].message
    assert e2e.db.storage.objetos == {}

    at = _subir(
        _abrir(e2e),
        [
            ("plano enorme.pdf", PDF + b"\x00" * (50 * 1024 * 1024), "application/pdf"),
            ("planilla.csv", b"<!DOCTYPE html><html><body>hola</body></html>", "text/csv"),
        ],
        tipo="Otro",
    )

    t = texts(at)
    assert "No se subió «plano enorme.pdf»: pesa 50" in t and "el máximo es 50 MB." in t
    assert "No se subió «planilla.csv»: su contenido no es un .csv de verdad." in t
    assert "archivo subido" not in t and "archivos subidos" not in t
    assert e2e.db.storage.objetos == {} and e2e.db.tables.get("archivos", []) == []


def test_f05_ca_7_varios_a_la_vez_y_cuales_no(e2e, obra):
    """F-05-CA-7: se eligen varios archivos; se suben los que se puede y se dice
    cuáles no y por qué."""

    at = _subir(
        _abrir(e2e),
        [
            ("plano.pdf", PDF, "application/pdf"),
            ("falso.pdf", b"MZ\x90\x00 un ejecutable", "application/pdf"),
            ("platea.jpg", foto(gps=False), "image/jpeg"),
        ],
        tipo="Otro",
    )

    assert "2 archivos subidos." in texts(at)
    assert "No se subió «falso.pdf»: su contenido no es un .pdf de verdad." in texts(at)
    assert len(e2e.db.storage.objetos) == 2


def test_f05_ca_3_comprobante_vinculado_a_un_gasto(e2e, obra):
    """F-05-CA-3: un PDF subido como Comprobante y vinculado a un gasto figura en
    Documentos › Comprobante con el gasto al que pertenece, y se abre."""

    gasto_id = e2e.db.tables["gastos"][0]["id"]
    at = _subir(
        _abrir(e2e), ("Factura hierro.pdf", PDF, "application/pdf"), tipo="Comprobante",
        vinculo="Gasto", elegido=gasto_id,
    )  # fmt: skip

    fila = e2e.db.tables["archivos"][0]
    assert fila["gasto_id"] == gasto_id and fila["tipo"] == "Comprobante"
    t = texts(at)
    assert "**Comprobante**" in t and "Factura hierro.pdf" in t
    assert "→ Gasto del" in t and "Seña hierro (ARS 150.000)" in t
    assert "Abrir" in _enlaces(at)


def test_f05_ca_2_foto_vinculada_a_una_nota(e2e, obra):
    """F-05-CA-2: una foto se vincula a una nota de la bitácora y se ve a qué nota
    pertenece."""

    nota_id = e2e.db.tables["bitacora"][0]["id"]
    at = _subir(
        _abrir(e2e), ("platea.jpg", foto(gps=False), "image/jpeg"), vinculo="Nota de bitácora",
        elegido=nota_id,
    )  # fmt: skip

    assert e2e.db.tables["archivos"][0]["bitacora_id"] == nota_id
    assert "Hormigonado de la platea" in texts(at)


def test_f05_ca_4_cotizacion_vinculada_a_un_item(e2e, obra):
    """F-05-CA-4: una cotización en Excel se vincula a un ítem del presupuesto, se
    guarda con ese ítem y se descarga."""

    item_id = e2e.db.tables["presupuesto_items"][0]["id"]
    excel = ("Cotización platea.xlsx", office("xlsx"), "application/vnd.ms-excel")
    at = _subir(
        _abrir(e2e), excel, tipo="Cotización", vinculo="Ítem del presupuesto", elegido=item_id
    )

    fila = e2e.db.tables["archivos"][0]
    assert fila["presupuesto_item_id"] == item_id and fila["tipo"] == "Cotización"
    assert fila["gasto_id"] is None and fila["bitacora_id"] is None
    t = texts(at)
    assert "**Cotización**" in t and "→ Ítem: Platea" in t
    assert "Descargar" in _enlaces(at)


def test_f05_ca_5_pdf_se_abre_y_dwg_se_descarga(e2e, obra):
    """F-05-CA-5: un plano en PDF se abre en una pestaña nueva y uno en DWG se descarga
    (link firmado de pocos minutos)."""

    at = _subir(
        _abrir(e2e),
        [("planta.pdf", PDF, "application/pdf"), ("planta.dwg", DWG, "application/acad")],
        tipo="Plano",
    )
    enlaces = _enlaces(at)

    assert len(enlaces["Abrir"]) == 1 and "download" not in enlaces["Abrir"][0]
    assert len(enlaces["Descargar"]) == 1 and enlaces["Descargar"][0].endswith(
        "&download=planta.dwg"
    )
    assert all("exp=300" in u for urls in enlaces.values() for u in urls)


def test_f05_ca_8_archivar_y_restaurar(e2e, obra):
    """F-05-CA-8: archivar pide confirmación; el archivo deja de verse, sigue guardado
    y con «Mostrar archivados» se puede restaurar."""

    at = _subir(_abrir(e2e), ("plano.pdf", PDF, "application/pdf"), tipo="Plano")
    aid = e2e.db.tables["archivos"][0]["id"]
    at = at.button(key=f"archivo_archivar_{aid}").click().run()
    assert "deja de verse en la obra. No se borra" in texts(at)
    at = at.button(key="archivo_archivar_confirmar").click().run()

    assert "«plano.pdf» quedó archivado." in texts(at)
    assert "No hay archivos todavía." in texts(at)
    assert len(e2e.db.storage.objetos) == 1  # sigue en Storage

    at = at.checkbox(key="archivos_archivados").check().run()
    assert "Archivado" in texts(at)
    at = at.button(key=f"archivo_restaurar_{aid}").click().run()
    assert not e2e.db.tables["archivos"][0]["archivado"]


def test_f05_ca_9_si_falla_storage(e2e, obra):
    """F-05-CA-9: si la subida a Storage falla se avisa y no aparece ningún archivo."""

    e2e.db.storage.falla_subida = "sin conexión"
    at = _subir(_abrir(e2e), ("plano.pdf", PDF, "application/pdf"), tipo="Plano")

    assert "No se subió «plano.pdf»: no se pudo subir (sin conexión)." in texts(at)
    assert "No hay archivos todavía." in texts(at)
    assert [f["estado"] for f in e2e.db.tables["archivos"]] == ["fallido"]


def test_f05_ca_10_un_nombre_con_markdown_no_se_interpreta(e2e, obra):
    """F-05-CA-10: un nombre con Markdown se muestra como texto (no arma links)."""

    nombre = "**urgente** [clic acá](mailto:malo@x.test) plano.pdf"
    at = _subir(_abrir(e2e), (nombre, PDF, "application/pdf"), tipo="Plano")

    crudos = [m.value for m in _tab(at).markdown]
    assert any(texto_seguro(nombre) in m for m in crudos)
    assert not any("[clic acá](mailto:" in m or "**urgente**" in m for m in crudos)


def test_d13_espacio_usado(e2e, obra):
    """D13: la pestaña dice cuánto espacio usó la empresa."""

    e2e.db.usado_bytes, e2e.db.espacio_mb = int(3.5 * 1024 * 1024), 500
    at = _abrir(e2e)

    assert "Usaste 3,5 MB de 500 MB del espacio de la empresa." in texts(at)


def test_sin_archivo_elegido(e2e, obra):
    """Sin elegir archivos, «Subir» explica qué falta."""

    at = _abrir(e2e)
    at = at.button(key="archivos_subir").click().run()

    assert "Elegí al menos un archivo." in texts(at)
