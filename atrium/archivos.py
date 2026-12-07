"""F-05 · Fotos y documentos (#22): files of an obra in Supabase Storage.

Every file belongs to an obra and, at most, to one bitácora note, gasto or
presupuesto item (D9). Uploading is two steps, so nothing is left half done
(R4): the row in ``archivos`` first (state «subiendo»; the database checks the
path, the link and the empresa's space), then the object in Storage (whose
policies only accept a path registered that way by the same user), and finally
the row is set to «listo» (the database checks the object arrived, with that
size) or «fallido».

Before uploading, every file is checked here: extension AND real content
(its first bytes, R1), size (R2), and photos are reduced to 1600 px, re-saved
as JPEG at 80 % without GPS or any other metadata, HEIC included (R3, D10, D12).
No Streamlit here.
"""

from __future__ import annotations

import contextlib
import io
import uuid
import zipfile
from dataclasses import dataclass
from datetime import date, datetime
from typing import TYPE_CHECKING, Any

import olefile
from PIL import Image, ImageOps, UnidentifiedImageError

from atrium import sanidad
from atrium.finanzas import formato_numero, hoy

try:  # HEIC from the iPhone (D12)
    from pillow_heif import register_heif_opener

    register_heif_opener()
except ImportError:  # pragma: no cover - listed in requirements.txt
    pass

if TYPE_CHECKING:
    from supabase import Client

BUCKET = "archivos-obra"
TIPOS = ("Foto", "Plano", "Permiso", "Contrato", "Comprobante", "Cotización", "Otro")
MAX_BYTES = 50 * 1024 * 1024  # D1
LADO_FOTO = 1600  # D2
CALIDAD_FOTO = 80  # D2
SEGUNDOS_URL = 300  # signed URLs last 5 minutes (R6)

# What is stored: extension -> MIME (photos are always stored as JPEG).
MIME = {
    "jpg": "image/jpeg",
    "png": "image/png",
    "webp": "image/webp",
    "pdf": "application/pdf",
    "doc": "application/msword",
    "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    "xls": "application/vnd.ms-excel",
    "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    "csv": "text/csv",
    "dwg": "image/vnd.dwg",
    "dxf": "image/vnd.dxf",
}
FOTOS = {"jpg", "jpeg", "png", "webp", "heic", "heif"}
# Every extension the upload accepts (R1). Not SVG, HTML, executables nor Office with macros.
ACEPTADAS = tuple(sorted(FOTOS | set(MIME)))
PDF_EN_PESTANA = {"pdf"}  # D5: PDF opens in a new tab; Word, Excel, AutoCAD download
FOTOS_GUARDADAS = {"jpg", "png", "webp"}


class ArchivosError(RuntimeError):
    """A file could not be checked, uploaded or read; the message is ready to show."""


def _mensaje(exc: Exception) -> str:
    texto = getattr(exc, "message", None) or str(exc)
    return str(texto).strip() or "Error desconocido."


def formato_tamano(bytes_: int | float) -> str:
    """«2,1 MB», «350 KB»: Argentine format."""

    if bytes_ >= 1024 * 1024:
        megas = round(bytes_ / 1024 / 1024, 1)
        return f"{formato_numero(megas, 0 if megas == int(megas) else 1)} MB"
    return f"{formato_numero(max(1, round(bytes_ / 1024)), 0)} KB"


# --------------------------------------------------------------------------- #
# Checking and preparing a file (R1, R2, R3)
# --------------------------------------------------------------------------- #
@dataclass(frozen=True)
class Preparado:
    """A file ready to upload."""

    nombre: str
    extension: str
    mime: str
    datos: bytes
    fecha: date | None = None  # when a photo was taken, if it says

    @property
    def tamano(self) -> int:
        return len(self.datos)


def _extension(nombre: str) -> str:
    return nombre.rsplit(".", 1)[-1].lower() if "." in nombre else ""


def _contenido_coincide(ext: str, datos: bytes) -> bool:
    """R1: the first bytes match the extension (a renamed file is refused)."""

    cabeza = datos[:16]
    if ext in ("jpg", "jpeg"):
        return cabeza.startswith(b"\xff\xd8\xff")
    if ext == "png":
        return cabeza.startswith(b"\x89PNG\r\n\x1a\n")
    if ext == "webp":
        return cabeza[:4] == b"RIFF" and cabeza[8:12] == b"WEBP"
    if ext in ("heic", "heif"):
        return cabeza[4:8] == b"ftyp" and cabeza[8:12] in (
            b"heic", b"heix", b"hevc", b"hevx", b"mif1", b"msf1", b"heim", b"heis",
        )  # fmt: skip
    if ext == "pdf":
        return datos[:1024].lstrip().startswith(b"%PDF-")
    if ext in ("doc", "xls"):
        return _ole_sin_macros(ext, datos)
    if ext in ("docx", "xlsx"):
        return _office_sin_macros(ext, datos)
    if ext == "dwg":
        return cabeza.startswith(b"AC10")
    if ext == "dxf":
        inicio = datos[:4096]
        return inicio.startswith(b"AutoCAD Binary DXF") or (
            b"\x00" not in inicio and b"SECTION" in inicio.upper() and not _parece_markup(inicio)
        )
    if ext == "csv":
        inicio = datos[:65536]
        return b"\x00" not in inicio and not _parece_markup(inicio)
    return False


# Markup a browser would run or render (HTML, SVG, XML): never a CSV or a DXF (R1).
_MARCAS = (b"<!doctype", b"<html", b"<head", b"<body", b"<script", b"<svg", b"<?xml", b"<iframe")


def _parece_markup(inicio: bytes) -> bool:
    texto = inicio.lstrip(b"\xef\xbb\xbf \t\r\n").lower()
    return texto.startswith(b"<") or any(marca in texto for marca in _MARCAS)


# Where Office 97-2003 keeps a VBA project inside the OLE container (Word: «Macros»,
# Excel: «_VBA_PROJECT_CUR»; both hold «VBA» and «_VBA_PROJECT»).
_STORAGES_VBA = {"macros", "_vba_project_cur", "_vba_project", "vba"}
_STREAM_PRINCIPAL = {"doc": {"worddocument"}, "xls": {"workbook", "book"}}


def _ole_sin_macros(ext: str, datos: bytes) -> bool:
    """A real .doc/.xls (an OLE container with its main stream) and without macros (R1)."""

    if not datos.startswith(olefile.MAGIC):
        return False
    try:
        with olefile.OleFileIO(io.BytesIO(datos)) as ole:
            rutas = ole.listdir(streams=True, storages=True)
    except Exception:  # noqa: BLE001 — any parsing error means a broken or fake file
        return False
    nombres = {parte.lower() for ruta in rutas for parte in ruta}
    raices = {ruta[0].lower() for ruta in rutas}
    return not nombres & _STORAGES_VBA and bool(raices & _STREAM_PRINCIPAL[ext])


def _office_sin_macros(ext: str, datos: bytes) -> bool:
    """A real .docx/.xlsx (a ZIP with its parts) and without macros (R1)."""

    try:
        with zipfile.ZipFile(io.BytesIO(datos)) as z:
            nombres = set(z.namelist())
    except zipfile.BadZipFile:
        return False
    carpeta = "word/" if ext == "docx" else "xl/"
    if "[Content_Types].xml" not in nombres or not any(n.startswith(carpeta) for n in nombres):
        return False
    return not any(n.lower().endswith("vbaproject.bin") for n in nombres)


def _fecha_exif(imagen: Image.Image) -> date | None:
    try:
        crudo = imagen.getexif().get_ifd(0x8769).get(36867) or imagen.getexif().get(306)
        return datetime.strptime(str(crudo)[:10], "%Y:%m:%d").date() if crudo else None
    except (ValueError, KeyError, AttributeError, TypeError):
        return None


def _foto(datos: bytes) -> tuple[bytes, date | None]:
    """R3: rotated as taken, at most 1600 px, JPEG 80 %, with no metadata at all."""

    try:
        with Image.open(io.BytesIO(datos)) as imagen:
            fecha = _fecha_exif(imagen)
            imagen = ImageOps.exif_transpose(imagen)
            if imagen.mode in ("RGBA", "LA", "P"):
                imagen = imagen.convert("RGBA")
                fondo = Image.new("RGB", imagen.size, "white")
                fondo.paste(imagen, mask=imagen.getchannel("A"))
                imagen = fondo
            else:
                imagen = imagen.convert("RGB")
            imagen.thumbnail((LADO_FOTO, LADO_FOTO))
            salida = io.BytesIO()
            # A fresh image: no EXIF (GPS, camera, author), no ICC, no XMP (D10).
            limpia = Image.new("RGB", imagen.size)
            limpia.paste(imagen)
            limpia.save(salida, "JPEG", quality=CALIDAD_FOTO, optimize=True)
    except Image.DecompressionBombError as exc:
        raise ArchivosError("la foto es demasiado grande para procesarla") from exc
    except (UnidentifiedImageError, OSError, ValueError) as exc:
        raise ArchivosError("la foto está dañada o no se puede leer") from exc
    return salida.getvalue(), fecha


def preparar(nombre: Any, datos: bytes) -> Preparado:
    """Check a file and leave it ready to upload; ArchivosError says why not."""

    nombre_limpio = sanidad.revisar(
        str(nombre or "").replace("\\", "/").rsplit("/", 1)[-1],
        "el nombre del archivo",
        ArchivosError,
    )
    nombre_limpio = (nombre_limpio or "").strip()
    if not nombre_limpio:
        raise ArchivosError("el archivo no tiene nombre")
    ext = _extension(nombre_limpio)
    if ext not in ACEPTADAS:
        permitidos = "fotos (JPG, PNG, WEBP, HEIC), PDF, Word, Excel, CSV y AutoCAD (DWG, DXF)"
        raise ArchivosError(f"ese tipo de archivo no se acepta; se suben {permitidos}")
    if not datos:
        raise ArchivosError("el archivo está vacío")
    if len(datos) > MAX_BYTES:
        raise ArchivosError(f"pesa {formato_tamano(len(datos))} y el máximo es 50 MB")
    if not _contenido_coincide(ext, datos):
        raise ArchivosError(f"su contenido no es un .{ext} de verdad")

    fecha = None
    if ext in FOTOS:
        datos, fecha = _foto(datos)
        ext = "jpg"
        base = nombre_limpio.rsplit(".", 1)[0]
        nombre_limpio = f"{base}.jpg"
    if len(nombre_limpio) > 200:
        base, _, extension = nombre_limpio.rpartition(".")
        nombre_limpio = f"{base[: 199 - len(extension)]}.{extension}"
    return Preparado(nombre_limpio, ext, MIME[ext], datos, fecha)


# --------------------------------------------------------------------------- #
# Uploading (R4)
# --------------------------------------------------------------------------- #
@dataclass(frozen=True)
class Vinculo:
    """What a file is attached to besides its obra (D9): at most one."""

    bitacora_id: int | None = None
    gasto_id: int | None = None
    presupuesto_item_id: int | None = None

    def columnas(self) -> dict[str, int]:
        return {k: int(v) for k, v in vars(self).items() if v is not None}


def subir(
    client: Client,
    obra: dict[str, Any],
    preparado: Preparado,
    tipo: str,
    descripcion: Any = None,
    vinculo: Vinculo | None = None,
) -> dict[str, Any]:
    """Register, upload and confirm one file. Returns its row."""

    if tipo not in TIPOS:
        raise ArchivosError("elegí el tipo de archivo")
    texto = sanidad.revisar(descripcion, "la descripción", ArchivosError, multilinea=True)
    if texto and len(texto) > 500:
        raise ArchivosError("la descripción puede tener hasta 500 caracteres")
    ruta = f"{obra['empresa_id']}/{obra['id']}/{uuid.uuid4()}.{preparado.extension}"
    fila = {
        "obra_id": obra["id"],
        "tipo": tipo,
        "nombre": preparado.nombre,
        "ruta": ruta,
        "extension": preparado.extension,
        "mime": preparado.mime,
        "tamano_bytes": preparado.tamano,
        "descripcion": texto or None,
        **(vinculo.columnas() if vinculo else {}),
    }
    if preparado.fecha and preparado.fecha <= hoy():
        fila["fecha"] = preparado.fecha.isoformat()
    try:
        registrada = client.table("archivos").insert(fila).execute().data[0]
    except Exception as exc:  # noqa: BLE001
        raise ArchivosError(_mensaje(exc)) from exc

    try:
        client.storage.from_(BUCKET).upload(
            ruta, preparado.datos, {"content-type": preparado.mime, "upsert": "false"}
        )
    except Exception as exc:  # noqa: BLE001
        _marcar(client, registrada["id"], "fallido")
        raise ArchivosError(f"no se pudo subir ({_mensaje(exc)})") from exc
    try:
        return (
            client.table("archivos")
            .update({"estado": "listo"})
            .eq("id", registrada["id"])
            .execute()
            .data[0]
        )
    except Exception as exc:  # noqa: BLE001
        _marcar(client, registrada["id"], "fallido")
        raise ArchivosError(f"se subió pero no se pudo confirmar ({_mensaje(exc)})") from exc


def _marcar(client: Client, archivo_id: int, estado: str) -> None:
    # Best effort: if even this fails, the row stays «subiendo» (never shown) and
    # stops counting toward the space after an hour.
    with contextlib.suppress(Exception):
        client.table("archivos").update({"estado": estado}).eq("id", archivo_id).execute()


@dataclass
class Resultado:
    subidos: list[dict[str, Any]]
    errores: list[tuple[str, str]]  # (file name, why)


def subir_varios(
    client: Client,
    obra: dict[str, Any],
    archivos: list[tuple[str, bytes]],
    tipo: str,
    descripcion: Any = None,
    vinculo: Vinculo | None = None,
) -> Resultado:
    """D11: several files with the same tipo and link; each one succeeds or says why not."""

    resultado = Resultado([], [])
    for nombre, datos in archivos:
        try:
            resultado.subidos.append(
                subir(client, obra, preparar(nombre, datos), tipo, descripcion, vinculo)
            )
        except ArchivosError as exc:
            resultado.errores.append((str(nombre), str(exc)))
    return resultado


# --------------------------------------------------------------------------- #
# Reading
# --------------------------------------------------------------------------- #
def list_archivos(
    client: Client, obra_id: int, archivados: bool = False, tipo: str | None = None
) -> list[dict[str, Any]]:
    """The obra's uploaded files, newest first (archived only if asked, R5)."""

    query = (
        client.table("archivos")
        .select("*")
        .eq("obra_id", int(obra_id))
        .eq("estado", "listo")
        .order("fecha", desc=True)
        .order("created_at", desc=True)
    )
    if not archivados:
        query = query.eq("archivado", False)
    if tipo:
        query = query.eq("tipo", tipo)
    try:
        return list(query.execute().data or [])
    except Exception as exc:  # noqa: BLE001
        raise ArchivosError(f"No se pudieron leer los archivos: {_mensaje(exc)}") from exc


def archivar(client: Client, archivo_id: int, archivado: bool = True) -> None:
    """R5: it stops showing (or comes back); nothing is deleted."""

    try:
        client.table("archivos").update({"archivado": bool(archivado)}).eq(
            "id", int(archivo_id)
        ).execute()
    except Exception as exc:  # noqa: BLE001
        raise ArchivosError(_mensaje(exc)) from exc


def url(client: Client, archivo: dict[str, Any], descargar: bool = False) -> str:
    """R6: a signed URL of a few minutes. ``descargar`` makes the browser save it."""

    opciones = {"download": archivo["nombre"]} if descargar else None
    try:
        res = client.storage.from_(BUCKET).create_signed_url(
            archivo["ruta"], SEGUNDOS_URL, opciones
        )
    except Exception as exc:  # noqa: BLE001
        raise ArchivosError(f"No se pudo abrir «{archivo['nombre']}»: {_mensaje(exc)}") from exc
    enlace = res.get("signedURL") or res.get("signedUrl")
    if not enlace:
        raise ArchivosError(f"No se pudo abrir «{archivo['nombre']}».")
    return str(enlace)


def se_descarga(archivo: dict[str, Any]) -> bool:
    """D5, D7: photos show in the app, PDF opens in a tab, the rest downloads."""

    return archivo["extension"] not in PDF_EN_PESTANA | FOTOS_GUARDADAS


def espacio(client: Client) -> tuple[int, int]:
    """(bytes used, bytes allowed) of the empresa being viewed (D13)."""

    try:
        filas = client.rpc("espacio_archivos", {}).execute().data or []
    except Exception as exc:  # noqa: BLE001
        raise ArchivosError(f"No se pudo leer el espacio: {_mensaje(exc)}") from exc
    if not filas:
        return 0, 0
    return int(filas[0]["usado_bytes"]), int(filas[0]["espacio_mb"]) * 1024 * 1024
