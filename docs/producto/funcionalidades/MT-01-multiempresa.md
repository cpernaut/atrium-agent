# MT-01 · Multiempresa: empresas, administradores e invitaciones

**Estado:** Hecha (decisiones de Carolina del 6/12/2026; las cuatro partes, 7/12/2026)
**Prioridad:** Alta (requisito para vender Atrium Studio como SaaS)
**Depende de:** todo lo existente (F-01 a F-06): cambia quién ve cada dato · Issue: #58

## Objetivo

Que varias empresas (estudios, constructoras) usen la misma app sin ver nunca
los datos de las otras. Cada empresa tiene un **administrador** que invita a su
gente hasta un **cupo de usuarios** que fija el **super administrador** de la
plataforma.

## Roles

| Rol | Quién | Qué puede hacer |
|---|---|---|
| **Super administrador** | Carolina (la plataforma) | Dar de alta, editar y suspender empresas; fijar el cupo de usuarios de cada una; invitar al administrador de cada empresa. Por ahora ve los datos de todas las empresas, en modo lectura (D2) |
| **Administrador de empresa** | Uno o más por empresa | Todo lo que hace un usuario, más: invitar usuarios, reenviar o cancelar invitaciones, desactivar y reactivar usuarios, ver el panel de usuarios |
| **Usuario** | La gente de la empresa | Usar la app con los datos de **su** empresa: obras, bitácora, presupuesto, gastos, proveedores, rubros, agente |

Glosario nuevo: **Empresa**, **Super administrador**, **Administrador**,
**Invitación**, **Cupo de usuarios**, **Usuario activo**.

## Historias

### MT-H1 · Aislamiento de datos por empresa
Como **usuario de una empresa**, quiero ver y cargar solo los datos de mi
empresa, para que ninguna otra empresa vea mis obras, presupuestos, gastos ni
proveedores (y yo no vea los suyos).

- Cada obra, rubro y proveedor pertenece a una empresa; la bitácora, los ítems,
  los gastos y las calificaciones heredan la empresa de su obra o proveedor.
- El aislamiento lo garantiza la base (RLS), no solo las pantallas: ni salteando
  la app un usuario puede leer o escribir datos de otra empresa.
- El agente solo ve y propone sobre datos de la empresa del usuario. La
  normativa municipal (códigos públicos) es compartida por todas.
- Cada empresa nueva arranca con su propia lista de rubros (los 18 de siempre).
- Los datos de hoy pasan a la empresa **Atrium Studio**, y Carolina y sus socios
  quedan como usuarios de esa empresa (Carolina, además, administradora).

### MT-H2 · Alta de empresas (super administrador)
Como **super administradora**, quiero dar de alta una empresa con su nombre y su
cupo de usuarios, para habilitar a un nuevo cliente.

- Pantalla **🏢 Empresas** (solo la ve el super administrador): lista de empresas
  con nombre, estado, cupo y usuarios activos («3 de 5»).
- Alta: nombre (obligatorio, único) y cupo de usuarios (obligatorio, de 1 a 100).
- Editar nombre y cupo. Si el cupo nuevo es menor que los usuarios activos, se
  acepta pero no se pueden sumar usuarios hasta bajar de ese número (D7).
- **Suspender** una empresa (con confirmación): sus usuarios no pueden entrar
  hasta que se reactive. No se borra nada.

### MT-H3 · Invitar al administrador de una empresa (super administrador)
Como **super administradora**, quiero invitar por mail al administrador de una
empresa, para que él cargue a su equipo sin depender de mí.

- Desde la empresa: «Invitar administrador» con el mail. Le llega un mail con un
  link para elegir su contraseña y entrar.
- El administrador ocupa un lugar del cupo (D4).
- Puede haber más de un administrador por empresa (D5).

### MT-H4 · Invitar usuarios de mi empresa (administrador)
Como **administrador de una empresa**, quiero invitar por mail a la gente de mi
equipo, para que usen la app con los datos de la empresa.

- «+ Invitar usuario»: mail (obligatorio) y rol (Usuario o Administrador).
- Solo se puede invitar si hay lugar en el cupo: usuarios activos < cupo (D4;
  las invitaciones pendientes no ocupan lugar). Si no hay, el botón dice por qué
  («Usaste 5 de 5 lugares; pedí más al super administrador»).
- No se puede invitar un mail que ya es usuario de otra empresa (D1) ni repetir
  una invitación pendiente.
- La invitación vence a los 7 días (D8); se puede **reenviar** (renueva el
  vencimiento) o **cancelar**.

### MT-H5 · Aceptar una invitación (usuario invitado)
Como **persona invitada**, quiero abrir el link del mail, elegir mi contraseña y
entrar directo a la app de mi empresa.

- El link abre la app en «Elegí tu contraseña» (con la regla de largo mínimo).
- Al guardar, la invitación pasa a **aceptada** y el usuario queda **activo**.
- Si el link venció o la invitación se canceló, se ve un mensaje claro («Esta
  invitación venció; pedile al administrador que te la reenvíe»).
- Como las invitaciones no reservan lugar (D4), al aceptar se vuelve a
  controlar el cupo: si mientras tanto se llenó, no se activa y se explica
  («Tu empresa llegó a su cupo de usuarios; avisale al administrador»). La
  invitación queda pendiente y se activa cuando haya lugar.

### MT-H6 · Panel de usuarios (administrador)
Como **administrador**, quiero un panel con la gente de mi empresa, para saber
quién tiene acceso y gestionarlo.

```
👥 Usuarios de Atrium Studio                      Lugares: 4 de 5 en uso
[+ Invitar usuario]   Mostrar: (•) Todos ( ) Activos ( ) Pendientes ( ) Desactivados
┌─────────────────────────────────────────────────────────────────────┐
│ caro@…     Administradora · Activa · último ingreso 06/12/2026      │
│ juan@…     Usuario · Activo · último ingreso 01/12/2026  [Desactivar]│
│ ana@…      Usuario · Invitación pendiente · vence 12/12  [Reenviar] [Cancelar] │
│ pedro@…    Usuario · Desactivado                         [Reactivar] │
└─────────────────────────────────────────────────────────────────────┘
```

- Estados en palabras, no solo colores: Activo, Invitación pendiente,
  Invitación vencida, Desactivado.
- **Desactivar** (con confirmación): no puede entrar más y libera su lugar; sus
  notas y gastos siguen firmados con su nombre. Nunca se borra un usuario.
- **Reactivar**: solo si hay lugar en el cupo.
- **Cambiar rol** (Usuario ↔ Administrador) (D5).
- Un administrador no puede desactivarse a sí mismo ni quitarse el rol si es el
  único administrador activo de la empresa.

### MT-H7 · Entrar sabiendo en qué empresa estoy
Como **usuario**, quiero ver el nombre de mi empresa en la app y no poder entrar
si estoy desactivado o mi empresa está suspendida.

- El nombre de la empresa se ve arriba del menú.
- El super administrador tiene además un selector «Ver empresa» para mirar los
  datos de cualquier empresa en modo lectura (D2); por defecto ve la suya.
- Al entrar, si el usuario está desactivado o la empresa suspendida, se explica
  y no se muestra nada de la empresa.
- «Olvidé mi contraseña» manda un mail para elegir una nueva (reusa la pantalla
  de MT-H5).

## Datos (resumen)

| Tabla | Para qué | Reglas clave |
|---|---|---|
| `empresas` | Nombre, cupo de usuarios, suspendida | Solo el super administrador crea y edita; cada usuario lee la suya |
| `miembros` | Usuario ↔ empresa, rol (`admin`/`usuario`), estado (`activo`/`desactivado`), último ingreso | Un usuario en una sola empresa (D1); el administrador edita rol y estado en la suya |
| `invitaciones` | Mail, empresa, rol, estado (`pendiente`/`aceptada`/`cancelada`/`vencida`), vence, quién invitó | El cupo se controla en la base (usuarios activos ≤ cupo, al invitar y al activar) |
| `super_admins` | Quién es super administrador | Solo se carga por SQL; la app nunca la escribe |
| `obras`, `rubros`, `proveedores` | + `empresa_id` | RLS: solo filas de `mi_empresa()`; `empresa_id` lo pone la base, no la app |

- Invitar y cambiar contraseñas necesita una función del lado servidor (Supabase
  Edge Function) con permisos especiales, que **verifica** que quien llama es
  administrador de esa empresa y que hay lugar en el cupo. La app nunca usa la
  clave `service_role` (CLAUDE.md).
- Los mails salen por un servicio de correo propio (D9): el de Supabase sin
  configurar manda solo unos pocos por hora.

## Criterios de aceptación

- **MT-CA-1** — Un usuario de la empresa A no ve ni puede modificar obras,
  bitácora, presupuesto, gastos, rubros, proveedores ni calificaciones de la
  empresa B, ni desde la app ni con la API directa (test `live`).
- **MT-CA-2** — El agente de un usuario de A no puede leer ni proponer nada sobre
  datos de B.
- **MT-CA-3** — Tras la migración, todo lo existente queda en Atrium Studio y sus
  usuarios lo siguen viendo igual que antes.
- **MT-CA-4** — El super administrador crea una empresa con cupo 3; aparece en la
  lista con «0 de 3».
- **MT-CA-5** — El super administrador invita al administrador; le llega un mail,
  elige su contraseña, entra y ve su empresa vacía (con los 18 rubros).
- **MT-CA-6** — Con cupo 3 y 3 usuarios activos, el administrador no puede invitar
  a nadie más, y la pantalla dice por qué. Con 2 activos y 1 pendiente, sí puede.
- **MT-CA-7** — Desactivar un usuario libera su lugar. Si al aceptar una
  invitación el cupo ya está lleno, no se activa y se explica por qué.
- **MT-CA-8** — Un link vencido o cancelado muestra un mensaje claro y no crea
  el usuario.
- **MT-CA-9** — Un usuario desactivado, o de una empresa suspendida, no puede
  entrar y ve el motivo.
- **MT-CA-10** — Un administrador no puede desactivarse a sí mismo si es el único
  administrador activo.
- **MT-CA-11** — Un usuario (no administrador) no ve el panel de usuarios ni puede
  invitar, tampoco salteando la app.
- **MT-CA-12** — El super administrador ve los datos de todas las empresas en modo
  lectura (D2), y no puede modificarlos salvo en su propia empresa.
- **MT-CA-13** — Bajar el cupo por debajo de los activos no desactiva a nadie,
  pero impide invitar o reactivar.
- **LIVE** — sin login no se ve nada; ningún usuario puede hacerse administrador
  ni super administrador, ni cambiar su `empresa_id`, ni subir el cupo.

## Cómo lo dividiría (un PR por parte)

1. **MT-1a · Empresas y aislamiento** (MT-H1, MT-H7 sin «olvidé contraseña»):
   tablas, `empresa_id`, RLS por empresa, migración a Atrium Studio, y lectura
   de todas las empresas para el super administrador. Es la parte de más riesgo:
   se prueba sola primero.
2. **MT-1b · Invitaciones y contraseña** (MT-H3, MT-H4, MT-H5, «olvidé mi
   contraseña»): Edge Function, mails, pantalla «Elegí tu contraseña».
3. **MT-1c · Panel de usuarios** (MT-H6).
4. **MT-1d · Panel de empresas** (MT-H2).

## Implementación

| Parte | Estado | Dónde |
| --- | --- | --- |
| MT-1a · Empresas y aislamiento | Hecha (#58) | Esquema: sección «MT-01 · Multiempresa» al principio de `supabase_schema.sql` (tablas `empresas`, `miembros`, `super_admins`, `super_admin_vista`; funciones `mi_empresa()`, `empresa_visible()`, `puede_escribir()`, `mi_membresia()`, `ver_empresa()`) y `empresa_id` en obras, rubros y proveedores. App: `atrium/empresas.py`, login y «Ver empresa» en `app.py`. Tests: `tests/sql/test_rls_mt01.sql`, `tests/e2e/test_multiempresa_flows.py`, `tests/test_empresas.py`, LIVE-33 a 35 |
| MT-1b · Invitaciones y contraseña | Hecha (#58) | Esquema: sección «MT-1b» al final de `supabase_schema.sql` (tabla `invitaciones` con el token solo como hash, `envios_mail`; funciones `crear_invitacion()`, `renovar_invitacion()`, `cancelar_invitacion()`, `ver_invitacion()`, `revisar_invitacion()`, `aceptar_invitacion()`, `puede_recuperar()`, `cupo_empresa()`; el cupo lo controla un trigger en `miembros`). Servidor: `supabase/functions/` (`invitar`, `aceptar`, `recuperar`, mails por Resend). App: `atrium/empresas.py`, `equipo_ui.py` (👥 Equipo), `cuenta_ui.py` (links y «¿Olvidaste tu contraseña?»). Tests: `tests/sql/test_mt1b.sql`, `supabase/functions/tests/`, `tests/e2e/test_invitaciones_flows.py`, LIVE-36 y 37 |
| MT-1c · Panel de usuarios | Hecha (#58) | Esquema: sección «MT-1c» al final de `supabase_schema.sql` (`usuarios_empresa()`, `desactivar_miembro()`, `reactivar_miembro()`, `cambiar_rol_miembro()`; cada cambio bloquea la fila de la empresa). App: `equipo_ui.py` (lista con filtros y acciones con confirmación) y `atrium/empresas.py`. Tests: `tests/sql/test_mt1c.sql`, `tests/sql/test_concurrencia_mt1c.sh`, `tests/e2e/test_panel_usuarios_flows.py`, LIVE-38 |
| MT-1d · Panel de empresas | Hecha (#58) | Esquema: sección «MT-1d» al final de `supabase_schema.sql` (`empresas_resumen()`, `crear_empresa()`, `editar_empresa()`, `suspender_empresa()`; nombre limpio por `check`). App: `empresas_ui.py` (🗂️ Empresas, solo super administrador) y `atrium/empresas.py`. Tests: `tests/sql/test_mt1d.sql`, `tests/e2e/test_panel_empresas_flows.py`, LIVE-39 |

Las empresas se gestionan en 🗂️ Empresas (super administrador) y la gente, por
invitación, en 👥 Equipo. Por SQL queda solo dar de alta al super administrador
(README). En MT-1d, además de lo que dice MT-H2: el super administrador no puede
suspender su propia empresa (se quedaría afuera).

En MT-1c, además de lo que dice MT-H6: al super administrador no se lo desactiva
ni se le quita el rol desde el panel (solo por SQL), así nadie lo deja afuera; y
la regla del último administrador vale para cualquier cambio, no solo el propio.

### Cómo funciona MT-1b

- **Invitar** (👥 Equipo): la app llama a la función `invitar` con el login de
  quien invita; esa función llama a `crear_invitacion()` **con ese mismo login**,
  así quién puede invitar, el cupo y «una empresa por usuario» los decide la
  base. Si todo está bien, manda el mail por Resend con un link propio
  (`?invitacion=…`) que vence a los 7 días. En la base queda solo el hash del token.
- **Aceptar**: el link abre «Elegí tu contraseña». La función `aceptar` revisa el
  link en la base y lo **reserva** 5 minutos (en ese tiempo no se puede cancelar ni
  reenviar), y **recién entonces** crea la cuenta (MT-CA-8); después
  `aceptar_invitacion()` vuelve a controlar todo bajo bloqueo y suma al usuario.
- **Olvidé mi contraseña**: la función `recuperar` responde siempre lo mismo; si
  el mail es de un usuario activo (y no pidió más de 3 en la última hora), le
  manda el link de recuperación de Supabase (1 hora, un solo uso).
- **Límite de mails**: 90 por día entre invitaciones y recuperaciones (Resend
  gratis manda 100), contados de a uno por vez para que dos pedidos simultáneos
  no lo pasen.

## Decisiones

| # | Pregunta | Recomendación | Decisión |
|---|---|---|---|
| D1 | ¿Un usuario puede pertenecer a más de una empresa? | No, a una sola (más simple y seguro). Si hiciera falta, se agrega un selector de empresa más adelante | ✅ No, a una sola (6/12/2026) |
| D2 | ¿El super administrador ve los datos de las empresas? | No: solo gestiona empresas y cupos. Para dar soporte, el administrador de la empresa lo invita como usuario | ✅ Por ahora el super administrador ve los datos de todas las empresas (6/12/2026); en modo lectura |
| D3 | ¿Carolina es a la vez super administradora y usuaria de Atrium Studio? | Sí: super administradora de la plataforma y administradora de su empresa | ✅ Sí (6/12/2026) |
| D4 | ¿Qué cuenta para el cupo? | Usuarios activos + invitaciones pendientes, administradores incluidos | ✅ Solo los usuarios activos, administradores incluidos; las invitaciones pendientes no ocupan lugar (6/12/2026) |
| D5 | ¿Más de un administrador por empresa, y el admin puede nombrar a otros? | Sí a ambas | ✅ Sí a ambas (6/12/2026) |
| D6 | ¿Los proveedores y rubros son de cada empresa? | Sí, cada empresa tiene los suyos (los de Atrium quedan en Atrium) | ✅ Sí, por ahora; una base compartida además de la propia queda como mejora #59 (6/12/2026) |
| D7 | ¿Qué pasa si se baja el cupo por debajo de los activos? | No se desactiva a nadie; no se puede invitar ni reactivar hasta estar por debajo | ✅ Así (6/12/2026) |
| D8 | ¿Cuánto dura una invitación? | 7 días, con «Reenviar» | ✅ 7 días (6/12/2026) |
| D9 | ¿Con qué se mandan los mails? | Resend (gratis hasta 3.000 mails por mes y 100 por día), desde un mail del dominio atriumstudio.com.ar | ✅ Resend (6/12/2026) |
| D10 | ¿Rol de solo lectura (clientes, inversores)? | Más adelante (#29); ahora solo Usuario y Administrador | ✅ Más adelante (6/12/2026) |
| D11 | ¿El administrador ve qué hizo cada usuario (actividad)? | Por ahora solo último ingreso; un registro de actividad más adelante | ✅ Solo último ingreso (6/12/2026) |
| D12 | ¿Las empresas se dan de alta solas (registro abierto con prueba gratis)? | No por ahora: solo el super administrador. El autoregistro va con el cobro de suscripciones | ✅ No por ahora (6/12/2026) |
| D13 | ¿Dónde se invita hasta que esté el panel de usuarios (MT-1c)? | Una pantalla 👥 Equipo simple: invitar y seguir las invitaciones | ✅ 👥 Equipo simple ya en MT-1b (6/12/2026) |
| D14 | ¿Largo mínimo de la contraseña? | 10 caracteres | ✅ 8 caracteres (6/12/2026) |
| D15 | ¿Dónde se verifica el dominio de los mails? | En el DNS de atriumstudio.com.ar | ✅ En Cloudflare, adonde pasa el DNS del dominio (antes en DonWeb / Ferozo). `invitaciones@` no tiene casilla: las respuestas van a `info@atriumstudio.com.ar` (7/12/2026) |
