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

## Producción
