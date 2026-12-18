-- ============================================================================
-- Spec 007 — Solo un ADMIN gestiona usuarios (US1, US2)
--
-- Antes: la política usuarios_empresa (FOR ALL) dejaba a cualquier miembro de una empresa
-- insertar, modificar y eliminar usuarios de esa empresa por REST. Un OPERADOR podía darse
-- rol ADMIN o eliminar al ADMIN.
--
-- Después (FR-001–FR-006, FR-008; principio III; constitución 1.3.0, excepción `usuarios`):
--   - Todo miembro ve los usuarios de su empresa, y solo esos.
--   - Solo un ADMIN de la empresa modifica o elimina usuarios de ella. Si es ADMIN se evalúa
--     con public.es_admin() en cada consulta, no con el JWT.
--   - authenticated solo puede modificar la columna rol y no puede insertar. Las altas van
--     por registrar_empresa() (SECURITY DEFINER) y la Edge Function registrar-usuario-empresa
--     (service_role), que no dependen de estos permisos.
--
-- Verificación: supabase/tests/usuarios_solo_admin.sql
-- ============================================================================

-- ---------------------------------------------------------------- es_admin()
-- SECURITY DEFINER: una subconsulta a usuarios dentro de una política de usuarios recursaría.
create function public.es_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1 from public.usuarios u
        where u.id = auth.uid() and u.rol = 'ADMIN'
    );
$$;

revoke all on function public.es_admin() from public, anon;
grant execute on function public.es_admin() to authenticated;

-- ---------------------------------------------------------------- políticas
drop policy if exists usuarios_empresa on public.usuarios;

create policy usuarios_select on public.usuarios
    for select to authenticated
    using (empresa_id = (select public.get_empresa_id()));

create policy usuarios_update_admin on public.usuarios
    for update to authenticated
    using (empresa_id = (select public.get_empresa_id()) and (select public.es_admin()))
    with check (empresa_id = (select public.get_empresa_id()));

create policy usuarios_delete_admin on public.usuarios
    for delete to authenticated
    using (empresa_id = (select public.get_empresa_id()) and (select public.es_admin()));

-- Sin política INSERT: nadie da de alta usuarios directo en la base (FR-003).

-- ---------------------------------------------------------------- privilegios
revoke insert, update on public.usuarios from anon, authenticated;
grant update (rol) on public.usuarios to authenticated;
