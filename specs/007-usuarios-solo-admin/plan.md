# Implementation Plan: Solo un ADMIN gestiona usuarios

**Branch**: `feat/usuarios-solo-admin` | **Date**: 2026-12-17 | **Spec**: [spec.md](./spec.md)

**Input**: Feature specification from `specs/007-usuarios-solo-admin/spec.md`

## Summary

Hoy cualquier miembro de una empresa puede insertar, modificar o eliminar usuarios de esa empresa por REST. Un
OPERADOR puede darse rol ADMIN o eliminar al dueño. El cambio es solo de base de datos, en dos migraciones (una por prioridad, para poder entregar P1 sin P2):

1. Reemplazar la política `usuarios_empresa` (`FOR ALL`) por políticas por operación. Todos leen su empresa;
   solo un ADMIN, evaluado en cada consulta con `public.es_admin()`, modifica o elimina.
2. Privilegios por columna: `authenticated` solo puede hacer `UPDATE (rol)` y pierde `INSERT`.
3. Trigger `usuarios_proteger_ultimo_admin`: bloquea la fila de la empresa y rechaza (`SFP07`) la degradación
   o eliminación del último ADMIN, salvo en la cascada al eliminar la empresa.

La app y las Edge Functions no cambian. Detalle y alternativas en [research.md](./research.md).

## Technical Context

**Language/Version**: SQL / PL/pgSQL sobre PostgreSQL de Supabase. La app (Kotlin) no cambia.

**Primary Dependencies**: Supabase (PostgREST, Auth, Edge Functions en Deno; estas últimas sin cambios).

**Storage**: PostgreSQL, tabla `public.usuarios`, con un bloqueo de fila en `public.empresas`.

**Testing**: scripts SQL en `supabase/tests/` (transacción con `ROLLBACK`, fila `OK …`), corridos por
`.githooks/pre-push` contra Sandbox; script de concurrencia en `scripts/`, como `test-planes-concurrencia.sh`.

**Target Platform**: proyecto Supabase Sandbox (`ihmseolpajzqnddldffc`), luego Producción (`quvkxpjstzssivsaqimu`).

**Project Type**: app móvil Android + backend Supabase. Esta feature solo toca el backend.

**Performance Goals**: sin impacto perceptible. `es_admin()` es una búsqueda por PK; el bloqueo de empresa solo
lo toman las degradaciones y eliminaciones de ADMIN.

**Constraints**: sin publicar versión nueva de la app (FR-009); el permiso se evalúa en cada operación (FR-008);
correcto con transacciones simultáneas (FR-007).

**Scale/Scope**: 2 migraciones, 2 tests SQL nuevos, 1 script de concurrencia nuevo, 0 cambios en app y Edge Functions.

## Constitution Check

*GATE: Must pass before Phase 0 research. Re-check after Phase 1 design.*

| Regla (constitución 1.3.0) | Evaluación | Estado |
|---|---|---|
| I. Stock siempre derivado | No toca stock ni movimientos | ✅ N/A |
| II. Historial inmutable | No toca `movimientos`. `movimientos.usuario_id` es `on delete set null`: eliminar un usuario no borra historial, como hoy | ✅ |
| III. Aislamiento entre empresas (NO NEGOCIABLE) | Todas las políticas nuevas conservan `empresa_id = get_empresa_id()`; se agrega `es_admin()` como condición extra, nunca como alternativa. SC-008 y SC-018 lo verifican, y `aislamiento_empresas.sql` sigue corriendo | ✅ |
| IV. Montos en CLP / V. Identidad UUID | No aplica | ✅ N/A |
| Roles solo en la app, salvo `usuarios` (enmienda 1.3.0) | Esta feature implementa la excepción. No agrega roles en RLS de otras tablas | ✅ |
| Ambientes: Sandbox → Producción (NO NEGOCIABLE) | Migración primero en Sandbox; promoción con `promover-migracion.sh` sin editar. Ver [quickstart.md](./quickstart.md) | ✅ |
| Alcance: solo lo solicitado (NO NEGOCIABLE) | Sin `CHECK` sobre `rol` ni corrección del mensaje de la app; ambos quedan anotados como fuera de alcance (research R7) | ✅ |
| Puertas 0, 2 y 3 | Sandbox primero; tests SQL en verde; validación manual en dispositivo (SC-016) | ✅ planificadas |
| Puertas 1 y 4 | Sin cambios en Kotlin ni en Room | ✅ N/A |
| Propiedad de specs: citar principio si toca RLS o `SECURITY DEFINER` | La spec cita el principio III en FR-005 y FR-006 | ✅ |

**Re-check post-design**: sin cambios. El diseño de Phase 1 no agrega tablas, no afloja ninguna política y no
toca otras tablas. Sin violaciones, así que no aplica Complexity Tracking.

## Project Structure

### Documentation (this feature)

```text
specs/007-usuarios-solo-admin/
├── spec.md
├── plan.md                  # Este archivo
├── research.md              # Phase 0
├── data-model.md            # Phase 1
├── quickstart.md            # Phase 1
├── contracts/
│   └── usuarios-rest.md     # Phase 1
├── checklists/
│   └── requirements.md
└── tasks.md                 # Phase 2 (/speckit-tasks), no lo crea este comando
```

### Source Code (repository root)

```text
supabase/
├── migrations/
│   ├── 20261217120000_usuarios_solo_admin.sql   # NUEVO (US1/US2): es_admin(), políticas, privilegios
│   └── 20261217120100_usuarios_ultimo_admin.sql # NUEVO (US3): trigger último ADMIN
└── tests/
    ├── usuarios_solo_admin.sql             # NUEVO: SC-001–009, 012, 014, 018
    └── usuarios_ultimo_admin.sql           # NUEVO: SC-010, 013, 019

scripts/
└── test-usuarios-concurrencia.sh           # NUEVO: SC-011, SC-020 (solo Sandbox)

app/                                        # SIN CAMBIOS
supabase/functions/                         # SIN CAMBIOS
```

**Structure Decision**: se sigue la estructura existente del repo: migraciones con marca de tiempo en
`supabase/migrations/`, un test SQL por invariante en `supabase/tests/` y los escenarios de concurrencia real
en un script aparte en `scripts/`, igual que la spec 002.

## Riesgos y mitigaciones

| Riesgo | Mitigación |
|---|---|
| Producción difiere de las migraciones del repo | Supuesto "Por confirmar": comparar políticas de `usuarios` y `list_migrations` antes de promover (quickstart paso 1) |
| Ya hay una empresa sin ADMIN en Producción | La migración no la valida retroactivamente; el trigger solo actúa en cambios. Consulta previa en quickstart paso 1 |
| Un OPERADOR ya se puso ADMIN | El dueño revisa la lista de ADMIN antes de promover |
| La app muestra "Rol actualizado" cuando el servidor afectó 0 filas | Aceptado; va en spec aparte (fuera de alcance) |
| Interbloqueo entre el bloqueo de `empresas` y otras escrituras | `FOR NO KEY UPDATE` no choca con los `KEY SHARE` de las FK; el script de concurrencia lo ejercita |

## Complexity Tracking

Sin violaciones de la constitución que justificar.
