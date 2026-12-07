Archivos de Office 97-2003 reales para `tests/test_archivos.py` (F-05 R1):

- `memoria.doc` y `planilla.xls`: generados con LibreOffice
  (`soffice --headless --convert-to doc|xls`), sin macros.
- `memoria-macros.doc` y `planilla-macros.xls`: los mismos, con una entrada del
  contenedor OLE renombrada a `Macros` (Word) y `_VBA_PROJECT_CUR` (Excel), que es
  donde Office guarda el proyecto VBA. La app los tiene que rechazar.
