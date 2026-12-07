# Glosario

Un término = un significado = un nombre en el código. Si aparece un término
nuevo, se agrega acá antes de usarlo en el código.

Convención: el código (funciones, módulos, docstrings) está en inglés, pero
**los nombres del dominio van en español** tal como figuran en la columna
«En el código» (tablas, columnas, valores y textos de la interfaz).

## Ya existen

| Término | Significado | En el código |
|---|---|---|
| **Obra** | Un trabajo de arquitectura o construcción con dirección, cliente y municipio. Es la unidad central. | tabla `obras` |
| **Municipio** | Partido donde está la obra. Define qué código de edificación aplica. | `obras.municipio` · `NORMATIVA_POR_MUNICIPIO` |
| **Estado de obra** | Planificación · En curso · Pausada · Terminada · Cancelada | `obras.estado` · `ESTADOS` |
| **Avance** | Porcentaje físico de la obra, de 0 a 100. | `obras.avance` |
| **Bitácora** | Registro cronológico de lo que pasa en la obra. Cada entrada es una **nota**. | tabla `bitacora` |
| **Obra activa** | La obra que se elige en el menú de la izquierda y se ve siempre arriba: la usan todas las pantallas y el agente. Se recuerda por usuario entre sesiones y dispositivos; si no hay, la En curso más nueva. Antes «obra elegida». | `obra_elegida` (selector) · `obra_activa` (metadatos del usuario) · `obras.obra_por_defecto` · `obra_id` (estado del grafo) |
| **Menú** | La barra de la izquierda: obra activa, pantallas (Obra activa, Obras, Nueva obra, Rubros, Proveedores) y cuenta. | `navegacion.py` · `MENU` |
| **Detalle (de la obra)** | Pestaña con todos los datos de la obra activa, editables. El autor y la fecha de creación no cambian. | `obras.CAMPOS_EDITABLES_OBRA` |
| **Normativa** | Códigos de edificación municipales cargados en `docs/` e indexados. | Chroma, colección `obra` |
| **Agente** | El asistente de chat. Responde normativa y lee o escribe obras con herramientas. | `atrium/rag.py` · `atrium/obra_tools.py` |
| **Propuesta (del agente)** | Lo que el agente quiere guardar (nota, avance/estado, gasto, proveedor), mostrado en palabras bajo su respuesta con «Confirmar» y «Cancelar». El agente nunca guarda sin ese clic. Estados: pendiente, confirmada, cancelada, fallida. | `atrium/propuestas.py` · `propuesta_confirmar_*` |
| **Empresa** | Un estudio o constructora que usa la app. Cada obra, rubro y proveedor es de una empresa, y cada usuario ve solo los de la suya (MT-01). | `empresas` · `empresa_id` · `mi_empresa()` |
| **Miembro** | Un usuario dentro de su empresa, con su rol (Administrador o Usuario) y su estado (activo o desactivado). Un usuario está en una sola empresa. | `miembros` · `rol` `admin`/`usuario` · `activo` |
| **Super administrador** | Quien administra la plataforma: da de alta empresas y fija su cupo. Ve los datos de cualquier empresa en modo lectura («Ver empresa»). | `super_admins` · `es_super_admin()` · `ver_empresa()` |
| **Cupo de usuarios** | Cuántos usuarios activos puede tener una empresa, administradores incluidos. Las invitaciones pendientes no ocupan lugar. | `empresas.cupo` |
| **Modo lectura** | Lo que ve el super administrador cuando mira otra empresa: puede leer todo, pero no cargar ni editar. | `empresa_visible()` · `puede_escribir()` |
| **Equipo** | Los usuarios de una misma empresa: ven y editan todas las obras de su empresa. La pantalla 👥 Equipo (solo administradores) es donde se invita. | rol `authenticated` + RLS por empresa · `equipo_ui.py` |
| **Invitación** | El mail con un link para sumarse a una empresa eligiendo una contraseña. Vence a los 7 días; se puede reenviar (link nuevo) o cancelar. La cuenta recién se crea al aceptarla. Estados: pendiente, vencida, aceptada, cancelada. | `invitaciones` · `crear_invitacion()` · función `invitar` |
| **Desactivar (un usuario)** | Quitarle el acceso sin borrarlo: no puede entrar, libera su lugar en el cupo y sus registros siguen firmados con su nombre. Se puede reactivar si hay lugar. | `desactivar_miembro()` · `reactivar_miembro()` |
| **Suspender (una empresa)** | Lo hace el super administrador: los usuarios de esa empresa no pueden entrar hasta que se reactive. No se borra nada. | `empresas.suspendida` · `suspender_empresa()` · 🗂️ Empresas |
| **Usuario activo** | Un miembro que puede entrar. Es lo único que ocupa lugar en el cupo. | `miembros.activo` |
| **Link de recuperación** | El mail de «¿Olvidaste tu contraseña?»: deja elegir una contraseña nueva, vale 1 hora y sirve una vez. Solo sale para usuarios activos. | función `recuperar` · `?recuperar=` |

## Presupuesto y gastos (F-03)

| Término | Significado | En el código |
|---|---|---|
| **Rubro** | Categoría de trabajo o costo: Fundaciones, Estructura, Steel frame… Lista compartida, precargada y ampliable; se desactiva en vez de borrarse. Se comparte entre presupuesto y etapas. | tabla `rubros` · `RUBROS_INICIALES` |
| **Presupuesto** | Lo que se prevé gastar en una obra, desglosado en **ítems** por rubro, cada uno con su moneda. También es el nombre de la pestaña con presupuesto y gastos (antes «💰 Plata», #49). | tabla `presupuesto_items` · `plata_ui.py` |
| **Ítem (del presupuesto)** | Una línea del presupuesto: rubro, descripción, monto (puede ser 0) y moneda. Los gastos se cargan dentro de su ítem. | `presupuesto_items` · `FilaItem` |
| **Gasto** | Un pago real de un **ítem** del presupuesto: fecha, descripción, monto, moneda y proveedor opcional. El rubro y la obra son los del ítem. | tabla `gastos` · `presupuesto_item_id` |
| **Proveedor** | Empresa o persona a la que se le compra. Lista compartida por el equipo, con contacto, rubros y calificaciones. «Eliminar» lo archiva. | tabla `proveedores` · `gastos.proveedor_id` · `atrium/proveedores.py` |
| **Calificación (de proveedor)** | Estrellas de 1 a 5 con comentario que pone cada socio a un proveedor; se muestra el promedio. | tabla `proveedor_calificaciones` |
| **Compras (de un proveedor)** | Sus gastos no anulados en todas las obras, por obra y por moneda. | `proveedores.compras` |
| **Unidad (de un ítem)** | Cómo se presupuesta un ítem: «Global» (un monto total) o por unidad de medida (m², m³, ml, kg, unidad, caja, jornal), con cantidad × precio unitario = total (#55). | `presupuesto_items.unidad` · `cantidad` · `precio_unitario` |
| **Imprevistos** | El ítem por defecto de cada obra (rubro Otros, 10 % del presupuesto de la obra) para los gastos que no tienen otro ítem. | `es_imprevistos` · `crear_imprevistos` |
| **Editar (gasto)** | Cambiar cualquier dato de un gasto, incluso pasarlo a otro ítem de la obra. Queda registro de quién y cuándo. Un anulado no se edita. | `update_gasto` · `editado_por` · `editado_en` |
| **Saldo** | Total del ítem − gastado. | `FilaItem.saldo` |
| **Semáforo** | Estado de un ítem, rubro u obra según el % consumido: Dentro del presupuesto (< 90 %) · Cerca del límite (90–100 %) · Excedido (> 100 %) · Sin presupuesto asignado. | `finanzas.estado` · `estado_con_icono` |
| **Anular** | Marcar un gasto o ítem como mal cargado: deja de sumar pero no se borra. | columna `anulado` |
| **Borrar (ítem de presupuesto)** | Lo que el usuario ve como «Borrar ítem»: el ítem y sus gastos salen de la lista y de los totales, y quedan anulados en la base (F-03 R10, R12b). | `borrar_presupuesto_item` |
| **Desvío** | Gastado − presupuestado, por rubro y total, en una misma moneda. Positivo = **Excedido**. | `FilaResumen.desvio` · `estado_desvio` |
| **Ejecutado** | Gastado ÷ presupuestado. | `FilaResumen.ejecutado` |
| **Tipo de cambio** | Pesos por dólar usados para convertir: el **MEP promedio** (compra + venta ÷ 2) de la fecha del gasto o ítem. Se trae solo y se puede corregir. | `tipo_cambio` · `tipo_cambio_origen` (`auto`/`manual`) |
| **Cotización** | El valor del MEP de una fecha (o del día hábil anterior), de una fuente pública. | `atrium/cotizaciones.py` |
| **Total incompleto** | Resumen al que le faltan registros que no se pudieron convertir por no tener cotización. | `Resumen.incompleto` |

## Nuevos (propuestos en F-04 y F-05)

| Término | Significado | En el código (propuesto) |
|---|---|---|
| **Etapa** | Tramo planificado de la obra (por ejemplo «Estructura»), con fechas previstas y reales, y avance propio. | tabla `etapas` |
| **Cronograma** | El conjunto ordenado de etapas de una obra. | vista en `obras_ui.py` |
| **Atraso** | Una etapa cuya fecha de fin prevista ya pasó sin estar terminada, o que va más lenta de lo previsto. | calculado en `atrium/cronograma.py` |
| **Archivo de obra** | Foto o documento subido a una obra; como mucho ligado a una nota de bitácora, un gasto o un ítem del presupuesto (D9). | tabla `archivos` + bucket `archivos-obra` (`atrium/archivos.py`) |
| **Tipo de documento** | Foto · Plano · Permiso · Contrato · Comprobante · Cotización · Otro | `archivos.tipo` |
| **Archivar** (un archivo) | Sacarlo de la vista sin borrarlo de la base ni de Storage; se puede restaurar. | columna `archivos.archivado` |
| **Espacio** | Lo que ocupan los archivos de todas las obras de una empresa, con un tope que fija el super administrador (500 MB por defecto). | `empresas.espacio_mb`, `espacio_archivos()` |
