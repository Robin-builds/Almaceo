# Validación — spec 007 "Solo un ADMIN gestiona usuarios"

Toda la evidencia es de **Sandbox** (`ihmseolpajzqnddldffc`) vía `psql` con `STOREFLOW_SANDBOX_DB_URL`, salvo la
sección "Producción". El MCP `supabase` de `.mcp.json` apunta a Producción y **no** se usa para esta spec.

## Línea base (2026-12-17)

### T001 — Historial de migraciones

Sandbox tiene las 12 migraciones de `supabase/migrations/` y además 3 que no están en este repo:

| Versión | Nombre | Origen |
|---|---|---|
| 20261212120000 | billing_fintoc | repo `stockflow-web` |
| 20261212200000 | billing_carrera_mismo_intento | repo `stockflow-web` |
| 20261213221336 | carga_masiva_productos | repo `stockflow-web` (`.harness/PUENTE.md`: "Cada repo versiona sus propias migraciones") |

Deriva explicada: ambos repos comparten el proyecto Supabase. No hay deriva respecto de las migraciones de
este repo. La comparación Sandbox ↔ Producción se hace en T036.

### T002 — `public.usuarios` en Sandbox

- Política única `usuarios_empresa`, `ALL`, roles `{public}`, `empresa_id = get_empresa_id()` en `using` y
  `with check`. Coincide con research.
- `anon` y `authenticated` tienen `SELECT, INSERT, UPDATE, DELETE, …` a nivel de tabla.
- Triggers: `usuarios_fijar_created_at`, `usuarios_limite_plan` (coinciden con research) y
  `usuarios_billing_pendientes` (`AFTER INSERT`, de `stockflow-web`). Este último solo actúa en altas, que
  esta spec deja solo a las vías legítimas; no interfiere.
- Restricciones: solo PK y FK `empresa_id → empresas on delete cascade`. Sin `CHECK` en `rol`.
- `es_admin()` y `proteger_ultimo_admin()` no existen.
- Datos: 3 empresas, 0 sin ADMIN; 3 usuarios, todos ADMIN.

### T003 — Tests existentes

| Test | Resultado |
|---|---|
| aislamiento_empresas.sql | OK |
| bodega_sin_cascada.sql | OK |
| movimientos_inmutables.sql | OK |
| planes_avisos.sql | OK |
| planes_bloqueo.sql | OK |
| planes_fundador.sql | OK |
| planes_limites.sql | OK |
| planes_modelo.sql | OK |
| planes_solo_lectura.sql | OK |
| usuarios_insert_cross_tenant.sql | OK |

## US1

- **T012, antes de la migración:** `usuarios_solo_admin.sql` falla. Primera corrida: el OPERADOR `o1` eliminó a
  `a1` (ADMIN), a `o2` y a sí mismo (SC-001/002/003). Con el alta movida antes de las eliminaciones:
  `SC-004: el OPERADOR dio de alta un usuario`. El hoyo queda reproducido.
- **T015:** `20261217120000_usuarios_solo_admin.sql` aplicada en Sandbox sin editar, en una transacción, y
  registrada en `supabase_migrations.schema_migrations` con la versión `20261217120000`. Políticas resultantes:
  `usuarios_select` (SELECT), `usuarios_update_admin` (UPDATE), `usuarios_delete_admin` (DELETE).
- **T016:** `OK usuarios_solo_admin`.

## US2

- **T023:** `OK usuarios_solo_admin` (SC-005, 006, 007, 008, 012, 014 incluidos).
- **T024 (SC-016, manual):** pendiente. Lo hace el dueño en el dispositivo.

## US3

- **T029, antes de la migración:** `usuarios_ultimo_admin.sql` falla con `SC-010: el único ADMIN se degradó |
  SC-010: el único ADMIN se eliminó`. `test-usuarios-concurrencia.sh` con 20 iteraciones: 14 de 20 empresas
  sin ADMIN en SC-011 y 14 de 20 en SC-020. La carrera es real.
- **T031:** `20261217120100_usuarios_ultimo_admin.sql` aplicada y registrada en Sandbox con la versión
  `20261217120100`.
- **T032:** `OK usuarios_ultimo_admin`. Script de concurrencia, 100 iteraciones por escenario:
  - SC-011: 0 empresas sin ADMIN; en las 100 se aplicó un cambio y se rechazó el otro.
  - SC-020: 0 empresas sin ADMIN; en las 100 se aplicó un cambio y se rechazó el otro.
  - Ajuste durante la corrida: el pooler de Sandbox (modo sesión) acepta 15 clientes; con lotes de 10
    empresas (20 conexiones) fallaban conexiones con `EMAXCONNSESSION`. Lote bajado a 5. Se agregó la
    verificación "exactamente 1 ADMIN" para que una conexión fallida no pase como éxito.
  - Sin datos de prueba restantes en Sandbox (0 empresas `TESTCONC007%`).

## Regresión

- **T033 (2026-12-17): ✖ 11 de 12 en verde.** Los 2 tests nuevos y 9 de los 10 existentes imprimen `OK`.
  `usuarios_insert_cross_tenant.sql` falla:
  `Falló con 42501 pero no por RLS: permission denied for table usuarios`.
  El intruso sigue sin poder insertarse; lo que cambió es la capa que lo bloquea: el `REVOKE INSERT` de la
  migración `20261217120000` lo rechaza antes de llegar a RLS, y el test exige que el rechazo venga de RLS.
  **Decisión del dueño (2026-12-17): opción A.** Se ajusta el test para aceptar cualquiera de las dos capas
  (`permission denied for table usuarios` o `row-level security`); sigue fallando si el intruso entra o si el
  42501 viene de otra causa. Se mantienen las dos protecciones.
- **T033, después del ajuste: ✔ 12 de 12 en verde** (10 existentes + `usuarios_solo_admin` +
  `usuarios_ultimo_admin`). SC-015 cumplido.

## Manual

Dispositivo: Samsung SM-S731B, "Almaceo Sandbox" (`cl.almaceo.app.sandbox`) ya instalada, sin reinstalar.
Datos sintéticos creados en Sandbox para estas pruebas: empresa "QA 007 SpA"
(`7891ee8b-e820-457f-88a2-b81580a16099`), ADMIN `qa007.admin@example.com`, OPERADOR
`qa007.operador@example.com`.

- **Registro de empresa desde la app (FR-009):** OK. La base quedó con 1 empresa, 1 ADMIN y 1 bodega.
- **SC-016, paso 1, registrar operador desde la app:** OK. "Usuario registrado exitosamente"; Edge Function
  HTTP 200; en la base, `Operador QA` con rol `OPERADOR`.
- **SC-017 y contrato, con la sesión del OPERADOR por REST:**

  | Intento | Respuesta | Efecto en la base |
  |---|---|---|
  | `PATCH rol=ADMIN` sobre sí mismo | 200 `[]` (con `return=representation`) | Sigue OPERADOR |
  | `DELETE` del ADMIN | 200 `[]` | ADMIN intacto |
  | `POST` alta directa | 403, `42501 permission denied` | Nada creado |
  | `PATCH nombre` sobre sí mismo | 403, `42501 permission denied` | Sin cambios |
  | `resetear-password-usuario` contra el ADMIN | **403** "Se requiere rol ADMIN" | — |

- **SC-016, pasos 2 y 3, en la app como ADMIN:**
  - Cambiar rol de "Operador QA" a Administrador → "Rol actualizado"; en la base `ADMIN`.
  - Volverlo a Operador (había dos ADMIN) → "Rol actualizado"; en la base `OPERADOR`.
  - Eliminarlo → "Usuario eliminado"; en la base ya no existe; al salir y volver a Usuarios no reaparece.
  - Sin `FATAL EXCEPTION` en logcat. **SC-016 cumplido.**
- **Ajuste del teléfono:** se activó "pantalla encendida mientras carga" (`svc power stayon usb`) con permiso
  del dueño y se restauró al valor previo (`0`) al terminar.
- **Contrato, con la sesión del ADMIN (único ADMIN):** degradarse y eliminarse responden **400**
  `{"code":"SFP07","message":"La empresa debe conservar al menos un ADMIN"}`; sigue siendo ADMIN.

- **T035, contrato:** coincide con lo observado. Único ajuste: las respuestas por privilegio son 403 (no
  "401/403"); se corrigió en `contracts/usuarios-rest.md`.

## Producción

### T036 — revisión solo lectura (2026-12-17)

- **Modo:** `PGOPTIONS=-c default_transaction_read_only=on` **no** tuvo efecto (el pooler lo ignora; `show` dio
  `off`). Las consultas de esa primera pasada fueron solo `SELECT`. La segunda pasada usó
  `begin transaction read only` (`transaction_read_only = on`, comprobado) y terminó en `rollback`.
- **(a) Empresas sin ADMIN:** 0 de 15. ✔
- **(b) ADMIN por empresa:** las 15 empresas tienen exactamente 1 ADMIN, y en las 15 es el primer usuario de la
  empresa (quien la registró). 15 ADMIN y 10 OPERADOR en total; ningún `rol` fuera de ADMIN/OPERADOR. No hay
  señales de un OPERADOR que se haya puesto ADMIN. Lista mostrada al dueño en la sesión (no se copia aquí
  para no guardar datos de clientes en el repo). **Pendiente: confirmación del dueño.**
- **(c) Reglas de `usuarios`:** idénticas a Sandbox antes de la spec 007 (política `usuarios_empresa` `ALL`,
  privilegios completos para `anon` y `authenticated`, mismos 3 triggers, sin `es_admin` ni
  `proteger_ultimo_admin`). ✔
- **(c) Historial de migraciones: ✖ deriva.** Misma lista salvo la carga masiva de `stockflow-web`:

  | Proyecto | Versión registrada de `carga_masiva_productos` |
  |---|---|
  | Sandbox | `20261213221336` |
  | Producción | `20261213221831` (coincide con el archivo de `stockflow-web`) |

  Con esta diferencia, `promover-migracion.sh` (paso 2b) se niega a promover. **Bloquea T037** hasta igualar.

### Igualación de Sandbox (2026-12-17, autorizada por el dueño)

En Sandbox, la migración de `stockflow-web` `carga_masiva_productos` pasó de la versión `20261213221336` a
`20261213221831`, con el texto registrado de Producción, y `cargar_productos` se recreó con la definición de
Producción (misma lógica; solo cambiaban comentarios). Historial previo idéntico en ambos ambientes.

### T037 — Promoción (2026-12-17)

- `promover-migracion.sh` pasó los pasos 1 a 4 (Sandbox registrada, historial idéntico, 12 tests en verde) y
  falló en el paso 5 por la codificación de `psql -v contenido` en Windows (`carácter multibyte no válido`).
  Corre con `-1`: no se aplicó nada.
- Pasos 5 y 6 hechos a mano con el mismo método (migración + registro en `schema_migrations` en una sola
  transacción): `20261217120000` y `20261217120100` aplicadas y registradas en Producción.
- **Tests en Producción: 12 de 12 en verde** (cada uno termina en `ROLLBACK`).
- Pendiente aparte: arreglar el paso 5 de `promover-migracion.sh` para Windows.
