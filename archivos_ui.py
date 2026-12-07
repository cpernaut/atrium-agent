"""📁 Archivos of the obra activa (F-05a, #22): upload, see, open and archive.

Photos are shown in the app, PDFs open in a new tab, Word, Excel and AutoCAD
download (D5, D7). Every link is a signed URL of a few minutes (R6). Nothing
is deleted: a file is archived and can be restored (R5).
"""

from __future__ import annotations

from datetime import date

import streamlit as st

from atrium import archivos, finanzas, obras
from ui_utils import texto_seguro

_AVISOS = "archivos_avisos"  # [(tipo, mensaje)] shown after the rerun
_A_ARCHIVAR = "archivos_a_archivar"  # (id, nombre) waiting for confirmation
_SUBIDA = "archivos_subida_n"  # bumping it empties the uploader
VINCULOS = ("La obra", "Nota de bitácora", "Gasto", "Ítem del presupuesto")
POR_FILA = 4


def _aviso(tipo: str, mensaje: str) -> None:
    st.session_state.setdefault(_AVISOS, []).append((tipo, mensaje))


def _fecha(valor) -> str:
    try:
        return date.fromisoformat(str(valor)[:10]).strftime("%d/%m/%Y")
    except ValueError:
        return ""


def render_archivos(supabase, obra: dict) -> None:
    for tipo, mensaje in st.session_state.pop(_AVISOS, []):
        getattr(st, tipo)(mensaje, icon={"success": "✅", "warning": "⚠️"}.get(tipo))
    try:
        usado, permitido = archivos.espacio(supabase)
    except archivos.ArchivosError as exc:
        st.error(texto_seguro(exc))
        return
    if permitido:
        st.caption(
            f"Usaste {archivos.formato_tamano(usado)} de {archivos.formato_tamano(permitido)} "
            "del espacio de la empresa."
        )
    vinculos = _vinculos(supabase, obra["id"])
    _subir(supabase, obra, vinculos)
    _lista(supabase, obra, vinculos)
    _dialogo_archivar(supabase)


# --------------------------------------------------------------------------- #
# What a file can be attached to (D8, D9)
# --------------------------------------------------------------------------- #
def _vinculos(supabase, obra_id: int) -> dict[str, dict[int, str]]:
    """Labels of the notes, gastos and items of the obra, by id."""

    try:
        notas = obras.list_bitacora(supabase, obra_id)
        gastos = [g for g in finanzas.list_gastos(supabase, obra_id) if not g.get("anulado")]
        items = [i for i in finanzas.list_presupuesto(supabase, obra_id) if not i.get("anulado")]
    except (obras.ObrasError, finanzas.FinanzasError):
        return {"bitacora_id": {}, "gasto_id": {}, "presupuesto_item_id": {}}

    def corto(texto, largo=50) -> str:
        texto = " ".join(str(texto or "").split())
        return texto if len(texto) <= largo else texto[: largo - 1] + "…"

    return {
        "bitacora_id": {
            n["id"]: f"Nota del {_fecha(n['fecha'])}: {corto(n['nota'])}" for n in notas
        },
        "gasto_id": {
            g["id"]: f"Gasto del {_fecha(g['fecha'])}: {corto(g['descripcion'])} "
            f"({finanzas.formato_monto(g['monto'], g['moneda'])})"
            for g in gastos
        },
        "presupuesto_item_id": {
            i["id"]: f"Ítem: {corto(i.get('descripcion') or 'sin descripción')} "
            f"({finanzas.formato_monto(i['monto'], i['moneda'])})"
            for i in items
        },
    }


_COLUMNA = {
    "Nota de bitácora": "bitacora_id",
    "Gasto": "gasto_id",
    "Ítem del presupuesto": "presupuesto_item_id",
}


def _vinculo_de(archivo: dict, vinculos: dict[str, dict[int, str]]) -> str:
    for columna, etiquetas in vinculos.items():
        if archivo.get(columna):
            return etiquetas.get(archivo[columna], "")
    return ""


# --------------------------------------------------------------------------- #
# Uploading (D11: several at once, same tipo and link)
# --------------------------------------------------------------------------- #
def _subir(supabase, obra: dict, vinculos: dict[str, dict[int, str]]) -> None:
    n = st.session_state.setdefault(_SUBIDA, 0)
    with st.expander("➕ Subir archivos"):
        elegidos = st.file_uploader(
            "Archivos (obligatorio)",
            type=list(archivos.ACEPTADAS),
            accept_multiple_files=True,
            key=f"archivos_elegidos_{n}",
            help="Desde el celular podés sacar una foto, elegir de la galería o de tus archivos. "
            "Hasta 50 MB cada uno; las fotos se achican y pierden la ubicación GPS.",
        )
        tipo = st.selectbox("Tipo (obligatorio)", archivos.TIPOS, key="archivos_tipo")
        descripcion = st.text_area("Descripción", max_chars=500, key=f"archivos_descripcion_{n}")
        donde = st.radio("Vincular a", VINCULOS, horizontal=True, key="archivos_vinculo")
        vinculo = archivos.Vinculo()
        if donde != "La obra":
            columna = _COLUMNA[donde]
            opciones = vinculos[columna]
            if not opciones:
                st.caption(f"Esta obra todavía no tiene {donde.lower()}s para vincular.")
            else:
                elegido = st.selectbox(
                    f"{donde} (obligatorio)",
                    list(opciones),
                    format_func=lambda i, o=opciones: texto_seguro(o[i]),
                    key=f"archivos_vinculo_{columna}",
                )
                vinculo = archivos.Vinculo(**{columna: elegido})
        if not st.button("Subir", key="archivos_subir", type="primary"):
            return
        if not elegidos:
            st.error("Elegí al menos un archivo.")
            return
        if donde != "La obra" and not vinculo.columnas():
            st.error(f"Elegí {donde.lower()} o vinculalo a la obra.")
            return
        empresa_id = obra.get("empresa_id") or st.session_state.membresia.empresa_id
        with st.spinner("Subiendo…"):
            resultado = archivos.subir_varios(
                supabase,
                {**obra, "empresa_id": empresa_id},
                [(f.name, f.getvalue()) for f in elegidos],
                tipo,
                descripcion,
                vinculo,
            )
    _informar(resultado)


def _informar(resultado: archivos.Resultado) -> None:
    if resultado.subidos:
        cantidad = len(resultado.subidos)
        _aviso("success", "1 archivo subido." if cantidad == 1 else f"{cantidad} archivos subidos.")
    for nombre, motivo in resultado.errores:
        _aviso("warning", f"No se subió «{texto_seguro(nombre)}»: {texto_seguro(motivo)}.")
    if resultado.subidos:
        # Empty the form only if something went up; with only errors, it keeps the choice.
        st.session_state[_SUBIDA] += 1
    st.rerun()


# --------------------------------------------------------------------------- #
# The list: photos as a gallery, documents by tipo
# --------------------------------------------------------------------------- #
def _lista(supabase, obra: dict, vinculos: dict[str, dict[int, str]]) -> None:
    c1, c2 = st.columns([2, 1], vertical_alignment="bottom")
    filtro = c1.selectbox("Tipo", ("Todos", *archivos.TIPOS), key="archivos_filtro_tipo")
    archivados = c2.checkbox("Mostrar archivados", key="archivos_archivados")
    try:
        lista = archivos.list_archivos(
            supabase, obra["id"], archivados=archivados, tipo=None if filtro == "Todos" else filtro
        )
    except archivos.ArchivosError as exc:
        st.error(texto_seguro(exc))
        return
    if not lista:
        st.caption(
            "No hay archivos todavía."
            if filtro == "Todos"
            else f"No hay archivos de tipo {filtro}."
        )
        return
    fotos = [a for a in lista if a["extension"] in archivos.FOTOS_GUARDADAS]
    documentos = [a for a in lista if a["extension"] not in archivos.FOTOS_GUARDADAS]
    if fotos:
        st.subheader("Fotos")
        for inicio in range(0, len(fotos), POR_FILA):
            columnas = st.columns(POR_FILA)
            for columna, foto in zip(columnas, fotos[inicio : inicio + POR_FILA], strict=False):
                with columna:
                    _foto(supabase, foto, vinculos)
    if documentos:
        st.subheader("Documentos")
        for tipo in archivos.TIPOS:
            del_tipo = [d for d in documentos if d["tipo"] == tipo]
            if del_tipo:
                st.markdown(f"**{tipo}**")
                for documento in del_tipo:
                    _documento(supabase, documento, vinculos)


def _detalle(archivo: dict, vinculos: dict[str, dict[int, str]]) -> str:
    partes = [_fecha(archivo["fecha"])]
    if archivo.get("autor"):
        partes.append(archivo["autor"])
    vinculo = _vinculo_de(archivo, vinculos)
    if vinculo:
        partes.append(f"→ {vinculo}")
    if archivo.get("archivado"):
        partes.append("Archivado")
    return " · ".join(texto_seguro(p) for p in partes)


def _foto(supabase, foto: dict, vinculos: dict[str, dict[int, str]]) -> None:
    try:
        enlace = archivos.url(supabase, foto)
    except archivos.ArchivosError as exc:
        st.caption(texto_seguro(exc))
        return
    st.image(enlace, width="stretch")
    st.caption(_detalle(foto, vinculos))
    if foto.get("descripcion"):
        st.caption(texto_seguro(foto["descripcion"]))
    st.link_button("Ver grande", enlace, width="stretch")
    _boton_archivar(supabase, foto)


def _documento(supabase, documento: dict, vinculos: dict[str, dict[int, str]]) -> None:
    did = documento["id"]
    with st.container(border=True, key=f"archivo_{did}"):
        c1, c2, c3 = st.columns([6, 2, 2], vertical_alignment="center")
        tamano = archivos.formato_tamano(documento["tamano_bytes"])
        c1.markdown(f"{texto_seguro(documento['nombre'])} ({tamano})")
        c1.caption(_detalle(documento, vinculos))
        if documento.get("descripcion"):
            c1.caption(texto_seguro(documento["descripcion"]))
        descarga = archivos.se_descarga(documento)
        try:
            enlace = archivos.url(supabase, documento, descargar=descarga)
        except archivos.ArchivosError as exc:
            c2.caption(texto_seguro(exc))
        else:
            c2.link_button("Descargar" if descarga else "Abrir", enlace, width="stretch")
        with c3:
            _boton_archivar(supabase, documento)


def _boton_archivar(supabase, archivo: dict) -> None:
    aid = archivo["id"]
    if archivo.get("archivado"):
        if st.button("Restaurar", key=f"archivo_restaurar_{aid}", width="stretch"):
            try:
                archivos.archivar(supabase, aid, False)
            except archivos.ArchivosError as exc:
                st.error(texto_seguro(exc))
                return
            _aviso("success", f"«{texto_seguro(archivo['nombre'])}» volvió a la lista.")
            st.rerun()
    elif st.button("Archivar", key=f"archivo_archivar_{aid}", width="stretch"):
        st.session_state[_A_ARCHIVAR] = (aid, archivo["nombre"])
        st.rerun()


def _no_archivar() -> None:
    st.session_state.pop(_A_ARCHIVAR, None)


def _dialogo_archivar(supabase) -> None:
    pedido = st.session_state.get(_A_ARCHIVAR)
    if not pedido:
        return
    aid, nombre = pedido

    @st.dialog("¿Archivar este archivo?", on_dismiss=_no_archivar)
    def dialogo() -> None:
        st.markdown(
            f"**{texto_seguro(nombre)}** deja de verse en la obra. No se borra: lo ves con "
            "«Mostrar archivados» y lo podés restaurar."
        )
        c1, c2 = st.columns(2)
        if c1.button("Volver", key="archivo_archivar_volver", width="stretch"):
            _no_archivar()
            st.rerun()
        if c2.button("Archivar", key="archivo_archivar_confirmar", type="primary", width="stretch"):
            try:
                archivos.archivar(supabase, aid)
            except archivos.ArchivosError as exc:
                st.error(texto_seguro(exc))
                return
            _no_archivar()
            _aviso("success", f"«{texto_seguro(nombre)}» quedó archivado.")
            st.rerun()

    dialogo()
