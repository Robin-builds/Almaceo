---

description: "Task list for spec 007 — Solo un ADMIN gestiona usuarios"
---

# Tasks: Solo un ADMIN gestiona usuarios

**Input**: Design documents from `specs/007-usuarios-solo-admin/`

**Prerequisites**: plan.md, spec.md, research.md, data-model.md, contracts/usuarios-rest.md, quickstart.md

**Tests**: SÍ. La spec exige que los criterios *(auto)* queden como test permanente del repo. Cada historia
escribe su test primero y lo ve fallar en Sandbox antes de aplicar la migración.

**Organization**: Tasks are grouped by user story to enable independent implementation and testing of each story.

## Format: `[ID] [P?] [Story] Description`

- **[P]**: Can run in parallel (different files, no dependencies)
- **[Story]**: Which user story this task belongs to (US1, US2, US3)

## Path Conventions

- Migraciones: `supabase/migrations/` · Tests SQL: `supabase/tests/` · Scripts: `scripts/`
- Evidencia de validación: `specs/007-usuarios-solo-admin/validacion.md` (se crea en T001)
- Base de pruebas: **solo Sandbox** (`ihmseolpajzqnddldffc`), vía `STOREFLOW_SANDBOX_DB_URL` o MCP. Nada se
  aplica en Producción (`quvkxpjstzssivsaqimu`) hasta la Fase 6, y solo con confirmación explícita del dueño.
- La app (`app/`) y las Edge Functions (`supabase/functions/`) **no se modifican**.

## Convenciones de los tests SQL (aplican a T005, T006–T011, T015–T020, T024–T027)

- Mismo estilo que `supabase/tests/aislamiento_empresas.sql`: `begin;` → datos como `postgres` → bloques
  `do $$ … $$` que lanzan `raise exception` con el criterio violado (p. ej. `'SC-001 VIOLADO: …'`) → una fila
  final `select 'OK <nombre>';` → `rollback;`.
- Actuar como usuario: `set local role authenticated;` + `select set_config('request.jwt.claims',
  '{"sub":"<uuid>","role":"authenticated"}', true);`. Volver a `postgres` con `reset role;` para verificar.
- Las verificaciones se hacen **como `postgres`** (contando filas o leyendo `rol`), no confiando en lo que ve
  el usuario.
- UUIDs fijos con prefijo propio por archivo (p. ej. `70000000-…` para `usuarios_solo_admin`,
  `71000000-…` para `usuarios_ultimo_admin`) para no chocar con otros tests.
- Un intento que debe fallar por privilegio se envuelve en `begin … exception when insufficient_privilege
  then null; end;` y luego se verifica que no cambió nada.

---

## Phase 1: Setup (estado de partida)

**Purpose**: Confirmar que Sandbox está igual al repo y que la regresión parte en verde.

- [X] T001 Crear `specs/007-usuarios-solo-admin/validacion.md` con secciones "Línea base", "US1", "US2", "US3", "Regresión", "Manual", "Producción", y registrar en "Línea base" la comparación del historial de migraciones de Sandbox (`list_migrations`) contra `supabase/migrations/`. Si difieren, detenerse y avisar al dueño (constitución, "Deriva").
- [X] T002 [P] En Sandbox, listar políticas (`pg_policies`) y privilegios (`information_schema.role_table_grants` y `column_privileges`) de `public.usuarios` y triggers (`pg_trigger`) de `public.usuarios`; confirmar que coinciden con "Estado de partida" de `specs/007-usuarios-solo-admin/research.md` (política `usuarios_empresa` `FOR ALL`; triggers `usuarios_fijar_created_at` y `usuarios_limite_plan`). Registrar en `specs/007-usuarios-solo-admin/validacion.md`.
- [X] T003 [P] Correr en Sandbox los 10 tests existentes de `supabase/tests/*.sql` (sin `helpers/`) con `psql "$STOREFLOW_SANDBOX_DB_URL" -v ON_ERROR_STOP=1 -f <archivo>` y registrar en `specs/007-usuarios-solo-admin/validacion.md` que cada uno imprime su fila `OK …` (línea base de SC-015).

---

## Phase 2: Foundational (Blocking Prerequisites)

**Purpose**: La función `es_admin()` y el esqueleto del test, que usan US1 y US2.

**⚠️ CRITICAL**: No user story work can begin until this phase is complete

- [X] T004 Crear `supabase/migrations/20261217120000_usuarios_solo_admin.sql` con encabezado de comentario al estilo de `20261121182742_cerrar_insert_usuarios.sql` (spec 007, FR-001–FR-006, FR-008, principio III, constitución 1.3.0, verificación: `supabase/tests/usuarios_solo_admin.sql`) y la función `public.es_admin() returns boolean language sql stable security definer set search_path = ''` cuyo cuerpo es `select exists (select 1 from public.usuarios u where u.id = auth.uid() and u.rol = 'ADMIN')`; luego `revoke all on function public.es_admin() from public, anon;` y `grant execute on function public.es_admin() to authenticated;`. No aplicar todavía.
- [X] T005 [P] Crear `supabase/tests/usuarios_solo_admin.sql` con encabezado (qué prueba, cómo ejecutar, resultado esperado `OK usuarios_solo_admin`), `begin;`, y datos como `postgres`: empresa A con `a1` ADMIN, `a2` ADMIN, `o1` OPERADOR, `o2` OPERADOR; empresa B con `b1` ADMIN y `bo1` OPERADOR; y `rollback;` al final. Dos ADMIN en A para que SC-012 no dependa de la regla del último ADMIN (US3).

**Checkpoint**: Foundation ready

---

## Phase 3: User Story 1 — Un OPERADOR no puede darse ni quitar permisos (Priority: P1) 🎯 MVP

**Goal**: Por ninguna vía directa a la base, un OPERADOR (o una cuenta sin empresa) puede modificar, eliminar
o dar de alta usuarios.

**Independent Test**: con la sesión de `o1`, intentar cada operación directo contra la base; `supabase/tests/usuarios_solo_admin.sql` imprime `OK usuarios_solo_admin`.

### Tests for User Story 1 ⚠️ (escribir primero y verlos FALLAR)

- [X] T006 [US1] En `supabase/tests/usuarios_solo_admin.sql`, SC-001: como `o1`, `update public.usuarios set rol = 'ADMIN'` sobre `o1`, sobre `o2` y `rol = 'OPERADOR'` sobre `a1`; como `postgres`, verificar que los tres conservan su rol original (0 modificados).
- [X] T007 [US1] En `supabase/tests/usuarios_solo_admin.sql`, SC-002: como `o1`, intentar `update … set nombre = 'x'` y `update … set email = 'x@test.invalid'` sobre sí mismo (cada uno en su bloque con `exception when insufficient_privilege then null`); como `postgres`, verificar `nombre` y `email` sin cambios.
- [X] T008 [US1] En `supabase/tests/usuarios_solo_admin.sql`, SC-003: como `o1`, `delete from public.usuarios where id in (a1, o2, o1)`; como `postgres`, verificar que siguen existiendo los tres.
- [X] T009 [US1] En `supabase/tests/usuarios_solo_admin.sql`, SC-004: como `o1` y luego como `a1`, `insert into public.usuarios (id, empresa_id, nombre, email, rol)` en la empresa A con un UUID nuevo y `rol = 'OPERADOR'`; esperar `insufficient_privilege`; como `postgres`, verificar que la empresa A sigue con 4 usuarios.
- [X] T010 [US1] En `supabase/tests/usuarios_solo_admin.sql`, SC-009: como `o1`, `select count(*) from public.usuarios` debe ser exactamente 4 (N de la empresa A).
- [X] T011 [US1] En `supabase/tests/usuarios_solo_admin.sql`, SC-018: como una cuenta autenticada sin fila en `usuarios` (UUID nuevo), verificar `select` = 0 filas, `update … set rol = 'ADMIN' where id = a1` y `delete … where id = a1` no afectan filas (verificar como `postgres`).
- [X] T012 [US1] Correr `supabase/tests/usuarios_solo_admin.sql` en Sandbox **antes** de aplicar la migración y registrar en `specs/007-usuarios-solo-admin/validacion.md` ("US1") que falla con `SC-001 VIOLADO` (reproduce el hoyo).

### Implementation for User Story 1

- [X] T013 [US1] En `supabase/migrations/20261217120000_usuarios_solo_admin.sql`, después de `es_admin()`: `drop policy if exists usuarios_empresa on public.usuarios;` y crear: `usuarios_select` (`for select to authenticated using (empresa_id = (select public.get_empresa_id()))`), `usuarios_update_admin` (`for update to authenticated using (empresa_id = (select public.get_empresa_id()) and (select public.es_admin())) with check (empresa_id = (select public.get_empresa_id()))`) y `usuarios_delete_admin` (`for delete to authenticated using (empresa_id = (select public.get_empresa_id()) and (select public.es_admin()))`). No crear política `INSERT`.
- [X] T014 [US1] En `supabase/migrations/20261217120000_usuarios_solo_admin.sql`, al final: `revoke insert, update on public.usuarios from anon, authenticated;` y `grant update (rol) on public.usuarios to authenticated;` (research R2, R3).
- [X] T015 [US1] Aplicar `supabase/migrations/20261217120000_usuarios_solo_admin.sql` en Sandbox **sin editar**, con la versión `20261217120000` (MCP `apply_migration` o `psql`), y confirmar que aparece en `list_migrations` de Sandbox. Registrar en `specs/007-usuarios-solo-admin/validacion.md`.
- [X] T016 [US1] Correr `supabase/tests/usuarios_solo_admin.sql` en Sandbox y registrar en `specs/007-usuarios-solo-admin/validacion.md` que imprime `OK usuarios_solo_admin`.

**Checkpoint**: US1 cerrado en Sandbox. **No promover a Producción sin US2** (un arreglo que bloquea al ADMIN no se publica).

---

## Phase 4: User Story 2 — El ADMIN sigue gestionando su equipo (Priority: P1)

**Goal**: El ADMIN cambia roles, elimina y registra operadores igual que antes, solo en su empresa y solo el rol.

**Independent Test**: secciones US2 de `supabase/tests/usuarios_solo_admin.sql` en verde + recorrido manual en la app Sandbox (SC-016).

Sin implementación propia: la entrega la migración de US1. Esta fase prueba que no se rompió nada.

### Tests for User Story 2 ⚠️

- [X] T017 [US2] En `supabase/tests/usuarios_solo_admin.sql`, SC-005: como `a1`, `update … set rol = 'ADMIN' where id = o1` con `get diagnostics … row_count` = 1; como `postgres`, verificar `o1.rol = 'ADMIN'` y restaurarlo a `'OPERADOR'`.
- [X] T018 [US2] En `supabase/tests/usuarios_solo_admin.sql`, SC-006: como `a1`, intentar `update … set nombre`, `set email` y `set empresa_id = <B>` sobre `o1` (cada uno con `exception when insufficient_privilege then null`); como `postgres`, verificar que `o1` no cambió.
- [X] T019 [US2] En `supabase/tests/usuarios_solo_admin.sql`, SC-007: como `a1`, `delete … where id = o2` con `row_count` = 1; como `postgres`, verificar que `o2` ya no existe.
- [X] T020 [US2] En `supabase/tests/usuarios_solo_admin.sql`, SC-008: como `a1`, `select` sobre `b1` y `bo1` = 0 filas, `update … set rol = 'ADMIN' where id = bo1` = 0 filas y `delete … where id in (b1, bo1)` = 0 filas; como `postgres`, verificar B intacta.
- [X] T021 [US2] En `supabase/tests/usuarios_solo_admin.sql`, SC-012: como `postgres`, `update … set rol = 'OPERADOR' where id = a2`; sin cambiar los claims (misma "sesión" de `a2`), como `a2`, `update … set rol = 'ADMIN' where id = o1` debe afectar 0 filas; verificar como `postgres`.
- [X] T022 [US2] En `supabase/tests/usuarios_solo_admin.sql`, SC-014: como una cuenta autenticada nueva, `select public.registrar_empresa('TEST 007 SpA', 'retail', 'nuevo007@test.invalid')`; como `postgres`, verificar 1 empresa nueva, 1 usuario `ADMIN` en ella y 1 bodega.
- [X] T023 [US2] Correr `supabase/tests/usuarios_solo_admin.sql` en Sandbox (migración de T015 ya aplicada) y registrar `OK usuarios_solo_admin` en `specs/007-usuarios-solo-admin/validacion.md` ("US2").
- [X] T024 [US2] SC-016 manual: en el dispositivo con "Almaceo Sandbox" ya instalado (sin reinstalar), como ADMIN, registrar un operador, cambiarle el rol a ADMIN y de vuelta a OPERADOR, y eliminarlo, refrescando la lista después de cada paso (`specs/007-usuarios-solo-admin/quickstart.md` §4). El dueño confirma y se registra en `specs/007-usuarios-solo-admin/validacion.md` ("Manual").

**Checkpoint**: P1 completo (US1 + US2). Es entregable por sí solo.

---

## Phase 5: User Story 3 — Una empresa nunca queda sin ADMIN (Priority: P2)

**Goal**: Ninguna modificación o eliminación, ni simultánea, deja a una empresa existente sin ADMIN; eliminar la empresa completa sigue funcionando.

**Independent Test**: `supabase/tests/usuarios_ultimo_admin.sql` imprime `OK usuarios_ultimo_admin` y `scripts/test-usuarios-concurrencia.sh` sale con 0.

### Tests for User Story 3 ⚠️ (escribir primero y verlos FALLAR)

- [X] T025 [P] [US3] Crear `supabase/tests/usuarios_ultimo_admin.sql` con las convenciones de arriba y datos como `postgres`: empresa C con `c1` único ADMIN y `co1` OPERADOR; empresa D con `d1` y `d2` ADMIN y `do1` OPERADOR; y SC-010: como `c1`, `update … set rol = 'OPERADOR' where id = c1` y, en otro bloque, `delete … where id = c1`; cada intento debe fallar con `sqlstate 'SFP07'` (capturar con `exception when sqlstate 'SFP07' then null`; cualquier otro resultado lanza `SC-010 VIOLADO`); como `postgres`, verificar que C tiene exactamente 1 ADMIN. Repetir el `update` como `postgres` (la regla aplica a todos los roles).
- [X] T026 [US3] En `supabase/tests/usuarios_ultimo_admin.sql`, SC-019: cuatro casos sobre D, cada uno en un bloque `begin … raise exception 'deshacer' … exception when raise_exception then …` que, tras verificar, revierte el caso (subtransacción) para que el siguiente parta de 2 ADMIN: (a) `d1` degrada a `d2`, (b) `d1` elimina a `d2`, (c) `d1` se degrada a sí mismo, (d) `d1` se elimina a sí mismo. En cada uno: `row_count` = 1 y, como `postgres`, D conserva ≥ 1 ADMIN. Distinguir el `'deshacer'` propio de un error real comparando `sqlerrm`.
- [X] T027 [US3] En `supabase/tests/usuarios_ultimo_admin.sql`, SC-013: como `postgres`, `delete from public.empresas where id = <C>` sin error; verificar 0 filas de `public.usuarios` con `empresa_id = <C>`.
- [X] T028 [P] [US3] Crear `scripts/test-usuarios-concurrencia.sh` copiando de `scripts/test-planes-concurrencia.sh` las protecciones (exige `STOREFLOW_SANDBOX_DB_URL` y `psql`, rechaza URLs con `quvkxpjstzssivsaqimu`, prefijo `TESTCONC007-$$-<epoch>`, `limpiar` borrando las empresas del prefijo en un `trap`). Escenario SC-011: 100 iteraciones, cada una crea (como `postgres`) una empresa con dos ADMIN y lanza en paralelo (`&` + `wait`) dos `psql` que, como `authenticated` con los claims de cada ADMIN, hacen `begin; select pg_sleep(0.05); update public.usuarios set rol = 'OPERADOR' where id = <el otro>; commit;`. Escenario SC-020: igual pero con `delete … where id = <el otro>`. Al final de cada escenario, contar empresas del prefijo con 0 ADMIN: debe ser 0; imprimir `"<escenario>: 0 empresas sin ADMIN"` y salir con 1 si alguno falla. Un `psql` que falle con `SFP07` es un resultado esperado, no un fallo del script.
- [X] T029 [US3] Correr `supabase/tests/usuarios_ultimo_admin.sql` y `scripts/test-usuarios-concurrencia.sh` en Sandbox **antes** de la migración de US3 y registrar en `specs/007-usuarios-solo-admin/validacion.md` ("US3") que fallan (SC-010 y al menos un escenario con empresas sin ADMIN).

### Implementation for User Story 3

- [X] T030 [US3] Crear `supabase/migrations/20261217120100_usuarios_ultimo_admin.sql` (encabezado: spec 007, FR-007, SC-010/011/013/019/020, verificación con `supabase/tests/usuarios_ultimo_admin.sql` y `scripts/test-usuarios-concurrencia.sh`) con `private.proteger_ultimo_admin() returns trigger language plpgsql security definer set search_path = ''` (research R4): (1) si `pg_trigger_depth() > 1` retornar `old` en `DELETE` / `new` en `UPDATE` (cascada de eliminar empresa); (2) si `old.rol <> 'ADMIN'`, o si es `UPDATE` y `new.rol = 'ADMIN'`, retornar sin validar; (3) `perform 1 from public.empresas e where e.id = old.empresa_id for no key update;` y si no existe, retornar; (4) si no existe otro `public.usuarios` con `empresa_id = old.empresa_id and id <> old.id and rol = 'ADMIN'`, `raise exception 'La empresa debe conservar al menos un ADMIN' using errcode = 'SFP07';` (5) retornar `old`/`new` según `tg_op`. Luego `revoke all on function private.proteger_ultimo_admin() from public, anon, authenticated;` y `create trigger usuarios_proteger_ultimo_admin before update of rol or delete on public.usuarios for each row execute function private.proteger_ultimo_admin();`.
- [X] T031 [US3] Aplicar `supabase/migrations/20261217120100_usuarios_ultimo_admin.sql` en Sandbox **sin editar**, con la versión `20261217120100`, y confirmar `list_migrations`. Registrar en `specs/007-usuarios-solo-admin/validacion.md`.
- [X] T032 [US3] Correr en Sandbox `supabase/tests/usuarios_ultimo_admin.sql` (`OK usuarios_ultimo_admin`) y `scripts/test-usuarios-concurrencia.sh` (sale con 0, "0 empresas sin ADMIN" en SC-011 y SC-020). Registrar en `specs/007-usuarios-solo-admin/validacion.md` ("US3").

**Checkpoint**: las tres historias funcionan en Sandbox.

---

## Phase 6: Polish, regresión y promoción

**Purpose**: Red de regresión, consecuencia del problema original y paso a Producción.

- [X] T033 Correr en Sandbox los 12 archivos de `supabase/tests/*.sql` (10 existentes + 2 nuevos, sin `helpers/`) y registrar en `specs/007-usuarios-solo-admin/validacion.md` ("Regresión") que todos imprimen su fila `OK …` (SC-015). Si alguno de los 10 existentes falla, detenerse: el diseño rompió algo.
- [X] T034 SC-017 manual en Sandbox (`specs/007-usuarios-solo-admin/quickstart.md` §5): con el token de un OPERADOR, `PATCH /rest/v1/usuarios?id=eq.<su id>` con `{"rol":"ADMIN"}` deja su rol en OPERADOR, y `POST /functions/v1/resetear-password-usuario` contra el ADMIN responde 403. Registrar en `specs/007-usuarios-solo-admin/validacion.md` ("Manual").
- [X] T035 [P] Revisar `specs/007-usuarios-solo-admin/contracts/usuarios-rest.md` contra lo observado en T016, T023, T032 y T034 (códigos HTTP y `SFP07`) y corregir el contrato si PostgREST responde distinto.
- [ ] T036 Producción, **solo lectura**, con el dueño: (a) empresas sin ADMIN = 0; (b) el dueño revisa la lista de ADMIN por empresa; (c) políticas de `public.usuarios` = `usuarios_empresa` `FOR ALL` y `list_migrations` igual a Sandbox antes de las dos migraciones nuevas. Registrar en `specs/007-usuarios-solo-admin/validacion.md` ("Producción") y marcar los tres supuestos "Por confirmar" de `specs/007-usuarios-solo-admin/spec.md`. Si algo no cuadra, detenerse.
- [ ] T037 Promover a Producción, en orden, `supabase/migrations/20261217120000_usuarios_solo_admin.sql` y `supabase/migrations/20261217120100_usuarios_ultimo_admin.sql` con `scripts/promover-migracion.sh <archivo>` (o los mismos 6 pasos vía MCP), **con confirmación explícita del dueño antes del paso 5** de cada una. Registrar versiones aplicadas en `specs/007-usuarios-solo-admin/validacion.md`.
- [ ] T038 Actualizar `**Status**` de `specs/007-usuarios-solo-admin/spec.md` a "Implementada" con la fecha y el enlace a `validacion.md`.

---

## Dependencies & Execution Order

### Phase Dependencies

- **Setup (Phase 1)**: sin dependencias. T001 primero (crea `validacion.md`); T002 y T003 en paralelo.
- **Foundational (Phase 2)**: depende de Phase 1. T004 y T005 en paralelo.
- **US1 (Phase 3)**: depende de Phase 2.
- **US2 (Phase 4)**: depende de T015 (migración de US1 aplicada). Sus tests (T017–T022) se pueden escribir en
  cuanto exista T005, pero comparten archivo con US1: escribirlos después de T011.
- **US3 (Phase 5)**: depende de Phase 2 para el entorno, no de US1/US2 en lógica. Usa archivos propios. Puede
  avanzar en paralelo a US1/US2, pero su migración (T031) se aplica **después** de T015 para respetar el orden
  de versiones.
- **Polish (Phase 6)**: depende de todas las historias que se quieran entregar. T036 antes de T037; T037 solo
  con confirmación del dueño.

### User Story Dependencies

- **US1 (P1)**: independiente.
- **US2 (P1)**: verifica la migración de US1; no tiene implementación propia.
- **US3 (P2)**: independiente en lógica (trigger aparte, test aparte).

### Within Each User Story

- Tests escritos y vistos **fallar** en Sandbox (T012, T029) antes de aplicar la migración.
- La migración se aplica en Sandbox sin editar después de aplicada; si hay que corregir, se crea otra migración.

### Parallel Opportunities

- T002 ∥ T003 (Setup).
- T004 ∥ T005 (Foundational, archivos distintos).
- T025 ∥ T028 (US3: test SQL y script de concurrencia, archivos distintos).
- Toda la Fase 5 (hasta T030) ∥ Fases 3–4, por estar en archivos distintos.
- T006–T011 y T017–T022 **no** son paralelas entre sí: editan el mismo archivo.

---

## Parallel Example: User Story 3

```bash
# Archivos distintos, sin dependencias entre sí:
Task: "T025 Crear supabase/tests/usuarios_ultimo_admin.sql con datos y SC-010"
Task: "T028 Crear scripts/test-usuarios-concurrencia.sh (SC-011, SC-020)"
```

---

## Implementation Strategy

### MVP (P1 = US1 + US2)

1. Phase 1 + Phase 2.
2. US1: tests → ver fallar → migración `…120000` → Sandbox verde.
3. US2: tests del ADMIN + SC-016 manual en dispositivo.
4. **STOP y validar**. P1 se puede promover solo (T033 parcial, T034, T036, T037 con una migración) si el
   dueño decide no esperar a US3.

### Incremental Delivery

1. P1 (US1 + US2) → Sandbox → (opcional) Producción.
2. US3 → Sandbox → Producción.
3. Cada migración se promueve en orden y sin editar.

---

## Notes

- [P] = archivos distintos, sin dependencias pendientes.
- Commits en inglés con Conventional Commits (hook `commit-msg`), p. ej. `feat(db): restrict usuarios writes to ADMIN`.
- El `pre-push` corre todos los `supabase/tests/*.sql` contra Sandbox cuando el push toca `supabase/`.
- Fuera de alcance (no crear tareas): `CHECK` sobre `rol`, mensaje falso de éxito en la app, cambios en
  dashboard, Edge Functions o la app.
