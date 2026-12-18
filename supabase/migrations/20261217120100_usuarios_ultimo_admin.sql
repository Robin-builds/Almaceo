-- ============================================================================
-- Spec 007 — Una empresa nunca queda sin ADMIN (US3, FR-007)
--
-- Rechaza con SFP07 toda degradación o eliminación que deje a una empresa existente sin
-- ADMIN, para cualquier rol (también service_role y postgres).
--
-- Concurrencia: antes de contar, bloquea la fila de la empresa (FOR NO KEY UPDATE). Dos
-- degradaciones o eliminaciones simultáneas de ADMIN de la misma empresa se hacen una
-- después de la otra, y la segunda cuenta con lo que dejó la primera. FOR NO KEY UPDATE no
-- choca con los FOR KEY SHARE que toman las FK al insertar filas hijas.
--
-- Eliminar la empresa completa sigue funcionando: la cascada de la FK corre con
-- pg_trigger_depth() > 1 y queda exenta, igual que bodegas_sin_cascada.
--
-- Verificación: supabase/tests/usuarios_ultimo_admin.sql (SC-010, SC-013, SC-019) y
--               scripts/test-usuarios-concurrencia.sh (SC-011, SC-020).
-- ============================================================================

create function private.proteger_ultimo_admin()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    -- Cascada al eliminar la empresa.
    if pg_trigger_depth() > 1 then
        return case when tg_op = 'DELETE' then old else new end;
    end if;

    -- Solo importa si deja de haber un ADMIN.
    if old.rol <> 'ADMIN' or (tg_op = 'UPDATE' and new.rol = 'ADMIN') then
        return case when tg_op = 'DELETE' then old else new end;
    end if;

    perform 1 from public.empresas e where e.id = old.empresa_id for no key update;
    if not found then
        return case when tg_op = 'DELETE' then old else new end;
    end if;

    if not exists (
        select 1 from public.usuarios u
        where u.empresa_id = old.empresa_id
          and u.id <> old.id
          and u.rol = 'ADMIN'
    ) then
        raise exception 'La empresa debe conservar al menos un ADMIN'
            using errcode = 'SFP07';
    end if;

    return case when tg_op = 'DELETE' then old else new end;
end;
$$;

revoke all on function private.proteger_ultimo_admin() from public, anon, authenticated;

create trigger usuarios_proteger_ultimo_admin
    before update of rol or delete on public.usuarios
    for each row execute function private.proteger_ultimo_admin();
