# Quickstart: validar "Solo un ADMIN gestiona usuarios"

Todo se valida en **Sandbox** (`ihmseolpajzqnddldffc`) antes de tocar Producción (constitución, "Ambientes").

## Requisitos

- `psql` en el PATH.
- `STOREFLOW_SANDBOX_DB_URL` con la connection string de Sandbox.
- Build `sandbox` de la app instalado en un dispositivo físico (`gradlew installSandbox`), **sin** recompilar
  para esta feature.

## 1. Antes de aplicar: confirmar los supuestos

Correr en Sandbox, y en Producción solo lectura antes de promover:

- Empresas sin ADMIN: esperar 0 filas.
- Lista de ADMIN por empresa: el dueño confirma que no hay operadores que se hayan puesto ADMIN.
- Políticas de `usuarios`: deben coincidir con las de las migraciones (`usuarios_empresa` `FOR ALL`).

## 2. Aplicar la migración en Sandbox

Aplicar en Sandbox, en orden, `20261217120000_usuarios_solo_admin.sql` y `20261217120100_usuarios_ultimo_admin.sql`, y confirmar que aparecen en `list_migrations`.

## 3. Tests automáticos

| Paso | Comando | Resultado esperado | Criterios |
|---|---|---|---|
| Permisos | `psql "$STOREFLOW_SANDBOX_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/usuarios_solo_admin.sql` | Una fila `OK usuarios_solo_admin` | SC-001–009, 012, 014, 018 |
| Último ADMIN | `psql "$STOREFLOW_SANDBOX_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/usuarios_ultimo_admin.sql` | Una fila `OK usuarios_ultimo_admin` | SC-010, 013, 019 |
| Concurrencia | `sh scripts/test-usuarios-concurrencia.sh` | Sale con 0; "0 empresas sin ADMIN" en los dos escenarios de 100 intentos | SC-011, SC-020 |
| Regresión | Los 10 archivos existentes de `supabase/tests/` | Cada uno imprime su fila `OK …` | SC-015 |

## 4. Validación manual en la app Sandbox (SC-016)

Con un ADMIN en la app ya instalada:

1. Registrar un operador → aparece en la lista con rol OPERADOR.
2. Cambiarle el rol a ADMIN y luego de vuelta a OPERADOR → el cambio persiste al refrescar.
3. Eliminarlo → desaparece de la lista y no vuelve al refrescar.

## 5. Consecuencia del problema original (SC-017)

Con el token de un OPERADOR:

1. `PATCH /rest/v1/usuarios?id=eq.<su id>` con `{"rol":"ADMIN"}` → 0 filas; su rol sigue OPERADOR.
2. `POST /functions/v1/resetear-password-usuario` contra el ADMIN → **403**.

## 6. Promoción a Producción

Solo con los pasos 1 a 5 en verde: `scripts/promover-migracion.sh <archivo>` para cada migración, en orden (o los mismos 6 pasos vía MCP,
con confirmación explícita del dueño antes del paso 5).
