# Contrato: `/rest/v1/usuarios` (PostgREST)

Interfaz que usan la app Android y el dashboard. Lo que la app ya envía no cambia (FR-009).

| Request | Quién | Antes | Después |
|---|---|---|---|
| `GET /rest/v1/usuarios` | Miembro | 200, usuarios de su empresa | Igual |
| `GET /rest/v1/usuarios` | Cuenta sin empresa | 200, `[]` | Igual |
| `POST /rest/v1/usuarios` | Cualquiera | 201 dentro de su empresa | 403 (`42501`), 0 filas |
| `PATCH …?id=eq.X` `{"rol":"…"}` | ADMIN, X de su empresa, no deja la empresa sin ADMIN | 204, 1 fila | Igual |
| `PATCH …?id=eq.X` `{"rol":"OPERADOR"}` | ADMIN, X es el único ADMIN | 204, 1 fila | 400, `code: SFP07`, 0 filas |
| `PATCH …?id=eq.X` `{"rol":"…"}` | OPERADOR | 204, 1 fila | 204, 0 filas (200 `[]` con `return=representation`) |
| `PATCH …?id=eq.X` `{"nombre"\|"email"\|"empresa_id":…}` | Cualquiera | 204, 1 fila | 403 (`42501`), 0 filas |
| `DELETE …?id=eq.X` | ADMIN, X de su empresa, no es el último ADMIN | 204, 1 fila | Igual |
| `DELETE …?id=eq.X` | ADMIN, X es el único ADMIN | 204, 1 fila | 400, `code: SFP07`, 0 filas |
| `DELETE …?id=eq.X` | OPERADOR | 204, 1 fila | 204, 0 filas |
| Cualquier escritura sobre X de otra empresa | Cualquiera | 204, 0 filas | Igual |

`SFP07`: código propio, mensaje "La empresa debe conservar al menos un ADMIN". Los códigos `SFP0x` ya los
usan las migraciones de planes y bodegas.

## Edge Functions (sin cambios de código)

| Función | Comportamiento esperado |
|---|---|
| `registrar-usuario-empresa` | ADMIN: crea el usuario con rol OPERADOR. OPERADOR: 403. |
| `resetear-password-usuario` | ADMIN de la misma empresa: OK. OPERADOR: 403 (SC-017), y ya no puede volverse ADMIN para saltarlo. |

## RPC (sin cambios)

| Función | Comportamiento esperado |
|---|---|
| `registrar_empresa(p_nombre, p_rubro, p_correo)` | Crea 1 empresa, 1 ADMIN y 1 bodega (SC-014). Falla si la cuenta ya pertenece a una empresa. |
