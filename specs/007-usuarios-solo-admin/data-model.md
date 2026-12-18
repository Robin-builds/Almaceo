# Data Model: Solo un ADMIN gestiona usuarios

Sin tablas ni columnas nuevas. Cambian los permisos sobre `public.usuarios` y se agrega un invariante.

## Entidad `usuarios` (existente)

| Columna | Tipo | Quién la escribe después del cambio |
|---|---|---|
| `id` | `uuid` PK (= `auth.users.id`) | Solo altas legítimas (R3) |
| `empresa_id` | `uuid` FK → `empresas` (`on delete cascade`) | Solo altas legítimas |
| `nombre` | `text` | Solo altas legítimas |
| `email` | `text` | Solo altas legítimas |
| `rol` | `text` (`'ADMIN'` \| `'OPERADOR'`, sin `CHECK`) | ADMIN de la misma empresa (FR-004) |
| `synced`, `synced_at`, `updated_at` | — | Solo altas legítimas |
| `created_at` | `timestamptz` | Trigger `fijar_created_at` |

## Matriz de permisos (rol `authenticated`)

| Operación | Miembro OPERADOR | Miembro ADMIN | Otra empresa | Sin empresa |
|---|---|---|---|---|
| `SELECT` | Su empresa | Su empresa | 0 filas | 0 filas |
| `INSERT` | Rechazado | Rechazado | Rechazado | Rechazado |
| `UPDATE (rol)` | 0 filas | Su empresa | 0 filas | 0 filas |
| `UPDATE` otra columna | Error 42501 | Error 42501 | Error 42501 | Error 42501 |
| `DELETE` | 0 filas | Su empresa | 0 filas | 0 filas |

"ADMIN" se evalúa con `usuarios.rol` en el momento de cada consulta (FR-008).

Vías que no pasan por esta matriz: `registrar_empresa` (`SECURITY DEFINER`) y la Edge Function
`registrar-usuario-empresa` (`service_role`).

## Invariante: toda empresa existente tiene al menos un ADMIN (FR-007)

Transiciones de una fila con `rol = 'ADMIN'`:

| Transición | Otros ADMIN en la empresa | Resultado |
|---|---|---|
| `ADMIN → OPERADOR` (o cualquier valor ≠ `'ADMIN'`) | ≥ 1 | Permitida |
| `ADMIN → OPERADOR` | 0 | Error `SFP07` |
| `DELETE` | ≥ 1 | Permitida |
| `DELETE` | 0 | Error `SFP07` |
| `DELETE` en cascada por eliminar la empresa | — | Permitida (`pg_trigger_depth() > 1`) |

Las transiciones concurrentes de una misma empresa se serializan bloqueando su fila de `empresas`.

## Objetos nuevos

| Objeto | Tipo | Notas |
|---|---|---|
| `public.es_admin()` | función `SECURITY DEFINER STABLE` | `EXECUTE` solo para `authenticated` |
| `private.proteger_ultimo_admin()` | función de trigger `SECURITY DEFINER` | Sin `EXECUTE` para roles de la API |
| `usuarios_proteger_ultimo_admin` | trigger `BEFORE UPDATE OF rol OR DELETE` | `FOR EACH ROW` |
| `usuarios_select`, `usuarios_update_admin`, `usuarios_delete_admin` | políticas RLS | Reemplazan a `usuarios_empresa` |
