# Research: Solo un ADMIN gestiona usuarios

**Feature**: `specs/007-usuarios-solo-admin/` | **Fecha**: 2026-12-17

Estado actual leído del repo (migraciones, Edge Functions y app). No hay `NEEDS CLARIFICATION` abiertos.

## Estado de partida

| Pieza | Hoy | Fuente |
|---|---|---|
| Política `usuarios_empresa` | `FOR ALL` con `empresa_id = get_empresa_id()`: cualquier miembro inserta, modifica y elimina dentro de su empresa | `20260808000000_…organizacion_nueva.sql:235` |
| Política `usuario_insert_propio` | Eliminada | `20261121161643`, `20261121182742` |
| Restricción sobre `rol` | Ninguna (`text not null default 'ADMIN'`, sin `CHECK`) | `20260808000000:33` |
| Triggers en `usuarios` | `usuarios_fijar_created_at` (BEFORE INSERT/UPDATE), `usuarios_limite_plan` (BEFORE INSERT) | `20261121193354`, `20261121212055` |
| FK `usuarios.empresa_id` | `on delete cascade` desde `empresas` | `20260808000000:30` |
| Alta de empresa | RPC `registrar_empresa` (`SECURITY DEFINER`); falla si la cuenta ya tiene fila en `usuarios` (PK) | `20260808000000:162` |
| Alta de operador | Edge Function `registrar-usuario-empresa`: exige ADMIN (403) y escribe con `service_role` | `supabase/functions/registrar-usuario-empresa` |
| Reseteo de contraseña | Edge Function `resetear-password-usuario`: exige ADMIN leyendo `usuarios.rol` | `supabase/functions/resetear-password-usuario` |
| App: cambiar rol | `PATCH /rest/v1/usuarios?id=eq.X` con cuerpo `{"rol": …}` únicamente | `UsuarioRepository.kt:103` |
| App: eliminar | `DELETE /rest/v1/usuarios?id=eq.X` | `UsuarioRepository.kt:75` |
| App: sync | Solo *pull* de `usuarios`; `obtenerNoSincronizados()` no se usa para *push* | `PullWorker.kt:82`, `UsuarioDao.kt` |

## R1 — Cómo se hace cumplir "solo ADMIN" en modificar y eliminar (FR-001, FR-002, FR-005, FR-008)

- **Decision:** reemplazar `usuarios_empresa` (`FOR ALL`) por tres políticas por operación:
  `SELECT` para miembros de la empresa; `UPDATE` y `DELETE` solo si además `public.es_admin()` es verdadero.
  `es_admin()` es una función nueva `SECURITY DEFINER`, `STABLE`, `search_path = ''`, que lee
  `usuarios.rol` de `auth.uid()` en el momento de la consulta.
- **Rationale:** RLS es el mecanismo de nivel 3 que la constitución ya usa para el principio III. La función
  tiene que ser `SECURITY DEFINER` porque una subconsulta a `usuarios` dentro de una política de `usuarios`
  provoca recursión. Leer la tabla en cada consulta, y no un claim del JWT, cumple FR-008: un ADMIN degradado
  pierde el permiso en su siguiente request (SC-012). Es el mismo criterio que `get_empresa_id()`.
- **Alternatives considered:**
  - Claim `rol` en `app_metadata` del JWT: rechazado, sigue vigente hasta que el token expira (viola FR-008).
  - RPC `cambiar_rol()` / `eliminar_usuario()` y quitar todos los permisos directos: rechazado, exige cambiar
    la app y publicar una versión (viola FR-009 y SC-016).
  - Validar el rol en un trigger en vez de RLS: rechazado, un `UPDATE` de OPERADOR fallaría con error en vez de
    afectar 0 filas; RLS da el mismo resultado que hoy da la empresa ajena.

## R2 — Cómo se limita al ADMIN a cambiar solo el rol (FR-004, SC-006)

- **Decision:** privilegios por columna: `REVOKE UPDATE ON public.usuarios FROM anon, authenticated` y
  `GRANT UPDATE (rol) ON public.usuarios TO authenticated`.
- **Rationale:** es el mecanismo nativo y más simple. Postgres rechaza (42501) cualquier `UPDATE` que nombre
  otra columna, sin importar el rol del usuario. Los triggers siguen pudiendo fijar `created_at`, porque el
  chequeo de privilegios aplica a las columnas del statement, no a lo que modifica un trigger. La app ya envía
  solo `rol`.
- **Alternatives considered:** trigger que compare `OLD` y `NEW` columna por columna: rechazado, más código y
  frágil ante columnas nuevas.
- **Nota:** `service_role` y `postgres` conservan sus privilegios; las Edge Functions no se ven afectadas.

## R3 — Cómo se impiden las altas directas (FR-003, SC-004)

- **Decision:** sin política `INSERT` para `authenticated` (desaparece con `usuarios_empresa`) y además
  `REVOKE INSERT ON public.usuarios FROM anon, authenticated`.
- **Rationale:** las dos vías legítimas no dependen de esos permisos: `registrar_empresa` corre como su dueño
  (`SECURITY DEFINER`) y la Edge Function usa `service_role`. Quitar el privilegio además de la política
  deja dos capas, en línea con cómo se cerró `usuario_insert_propio`.
- **Alternatives considered:** solo quitar la política: válido, pero una política nueva mal escrita en el
  futuro reabriría el hoyo; el `REVOKE` lo evita.
- **Riesgo verificado:** ningún test existente inserta en `usuarios` como `authenticated` esperando éxito
  (`aislamiento_empresas.sql:153` espera fallo; los demás insertan como `postgres` o `service_role`).

## R4 — Cómo se garantiza que una empresa nunca quede sin ADMIN (FR-007, SC-010, SC-011, SC-019, SC-020)

- **Decision:** trigger `BEFORE UPDATE OF rol OR DELETE ON public.usuarios FOR EACH ROW`, función
  `private.proteger_ultimo_admin()`:
  1. Si `pg_trigger_depth() > 1`, retorna sin validar: es la cascada de eliminar la empresa (SC-013). Mismo
     patrón que `bodegas_sin_cascada`.
  2. Si la fila no era ADMIN, o sigue siéndolo, retorna.
  3. Bloquea la fila de la empresa con `SELECT … FROM empresas WHERE id = OLD.empresa_id FOR NO KEY UPDATE`.
  4. Cuenta los otros ADMIN de la empresa (`id <> OLD.id AND rol = 'ADMIN'`). Si son 0, lanza error con
     `errcode` propio (`SFP07`, siguiente libre tras `SFP06`).
- **Rationale:** el bloqueo de la fila de `empresas` serializa todas las degradaciones y eliminaciones de
  ADMIN de una misma empresa. En `READ COMMITTED` cada sentencia del trigger toma un *snapshot* nuevo, así que
  la segunda transacción, al obtener el bloqueo, ya ve el cambio de la primera y falla. `FOR NO KEY UPDATE` no
  choca con los `FOR KEY SHARE` que toman las FK al insertar filas hijas, así que no frena altas de productos
  o movimientos. Es el mismo patrón que `validar_limite_usuario` sobre `suscripciones`.
- **Alternatives considered:**
  - `SERIALIZABLE`: rechazado, no se controla desde la base para requests de PostgREST.
  - *Advisory lock* por empresa: equivalente, pero menos visible que bloquear la fila.
  - Restricción diferida o contador en `empresas`: rechazado, más esquema para el mismo efecto.
- **Alcance:** aplica a todos los roles, también `service_role` y `postgres`. Ninguna Edge Function degrada ni
  elimina usuarios hoy.

## R5 — Lectura (FR-006, SC-008, SC-009, SC-018)

- **Decision:** política `SELECT` con `empresa_id = (select public.get_empresa_id())`, igual que hoy.
- **Rationale:** no cambia el comportamiento; el `(select …)` evalúa la función una vez por consulta, como las
  políticas de las migraciones de planes. Una cuenta sin fila en `usuarios` obtiene `NULL` y no ve nada.

## R6 — Pruebas

- **Decision:**
  - `supabase/tests/usuarios_solo_admin.sql` (R1–R3, R5) y `supabase/tests/usuarios_ultimo_admin.sql` (R4):
    una transacción con `ROLLBACK` cada uno, en el estilo de los tests actuales (bloques `do $$` que lanzan
    excepción si algo falla y una fila `OK …` al final). El primero cubre SC-001 a SC-009, SC-012, SC-014 y
    SC-018; el segundo SC-010, SC-013 y SC-019. Los corre el `pre-push` con el resto.
  - Dos migraciones, `…_usuarios_solo_admin.sql` (R1–R3) y `…_usuarios_ultimo_admin.sql` (R4), para poder
    aplicar y validar P1 en Sandbox sin editar después una migración ya aplicada.
  - `scripts/test-usuarios-concurrencia.sh`: conexiones simultáneas reales contra Sandbox, en el estilo de
    `test-planes-concurrencia.sh` (rechaza URLs de Producción y limpia al terminar). Cubre SC-011 y SC-020.
  - SC-015: correr los 10 tests existentes después de aplicar la migración.
  - SC-016 y SC-017: manuales en Sandbox (ver `quickstart.md`).
- **Rationale:** una sola conexión no puede reproducir dos transacciones simultáneas; el repo ya separa esos
  casos en un script.

## R7 — Fuera del diseño a propósito

- **`CHECK (rol in ('ADMIN','OPERADOR'))`:** no se agrega. Con FR-004 un ADMIN podría escribir un valor
  inválido, pero el trigger de R4 trata todo lo que no es `'ADMIN'` como no-ADMIN, así que el invariante se
  sostiene. Agregarlo exige revisar los datos de Producción y no lo pide la spec. Se anota como posible spec
  futura.
- **Mensaje falso de éxito en la app:** fuera de alcance según la spec. Con R1, un `PATCH` o `DELETE` de un
  OPERADOR responde 2xx con 0 filas y la app muestra éxito.
