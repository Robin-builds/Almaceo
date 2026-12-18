-- ============================================================================
-- Spec 007 — Una empresa nunca queda sin ADMIN (US3, FR-007)
--
--   SC-010: degradar o eliminar al único ADMIN → error SFP07 y la empresa conserva 1 ADMIN.
--   SC-019: con dos ADMIN, degradar o eliminar al otro y degradarse o eliminarse a sí mismo
--           → cada caso afecta exactamente 1 usuario y queda al menos 1 ADMIN.
--   SC-013: eliminar la empresa completa → sin error y 0 usuarios restantes.
-- Los casos simultáneos (SC-011, SC-020) están en scripts/test-usuarios-concurrencia.sh.
--
-- Todo corre dentro de una transacción que termina en ROLLBACK: no deja datos.
--
-- Ejecutar:  psql "$STOREFLOW_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/usuarios_ultimo_admin.sql
-- Resultado esperado: una fila 'OK usuarios_ultimo_admin'.
-- ============================================================================

begin;

-- ---------------------------------------------------------------- datos (como postgres)
-- Empresa C: c1 único ADMIN, co1 OPERADOR. Empresa D: d1 y d2 ADMIN, do1 OPERADOR.
insert into public.empresas (id, nombre) values
    ('71000000-0000-4000-8000-00000000000c', 'TEST 007 C'),
    ('71000000-0000-4000-8000-00000000000d', 'TEST 007 D');

insert into public.usuarios (id, empresa_id, nombre, email, rol) values
    ('71000000-0000-4000-8000-0000000000c1', '71000000-0000-4000-8000-00000000000c', 'c1', 'c1-007@test.invalid', 'ADMIN'),
    ('71000000-0000-4000-8000-0000000000c2', '71000000-0000-4000-8000-00000000000c', 'co1', 'co1-007@test.invalid', 'OPERADOR'),
    ('71000000-0000-4000-8000-0000000000d1', '71000000-0000-4000-8000-00000000000d', 'd1', 'd1-007@test.invalid', 'ADMIN'),
    ('71000000-0000-4000-8000-0000000000d2', '71000000-0000-4000-8000-00000000000d', 'd2', 'd2-007@test.invalid', 'ADMIN'),
    ('71000000-0000-4000-8000-0000000000d3', '71000000-0000-4000-8000-00000000000d', 'do1', 'do1-007@test.invalid', 'OPERADOR');

-- =========================================================================== SC-010
-- ---------------------------------------------------------------- como el único ADMIN c1
set local role authenticated;
select set_config('request.jwt.claims',
    '{"sub":"71000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);

do $$
declare
    c1 constant uuid := '71000000-0000-4000-8000-0000000000c1';
    fallas text[] := '{}';
begin
    begin
        update public.usuarios set rol = 'OPERADOR' where id = c1;
        fallas := array_append(fallas, 'SC-010: el único ADMIN se degradó');
    exception when sqlstate 'SFP07' then null; end;

    begin
        delete from public.usuarios where id = c1;
        fallas := array_append(fallas, 'SC-010: el único ADMIN se eliminó');
    exception when sqlstate 'SFP07' then null; end;

    if array_length(fallas, 1) > 0 then
        raise exception 'USUARIOS_ULTIMO_ADMIN VIOLADO: %', array_to_string(fallas, ' | ');
    end if;
end $$;

-- ---------------------------------------------------------------- la regla aplica a todos los roles
reset role;

do $$
declare
    n bigint;
begin
    begin
        update public.usuarios set rol = 'OPERADOR' where id = '71000000-0000-4000-8000-0000000000c1';
        raise exception 'USUARIOS_ULTIMO_ADMIN VIOLADO: SC-010: postgres degradó al único ADMIN';
    exception when sqlstate 'SFP07' then null; end;

    select count(*) into n from public.usuarios
    where empresa_id = '71000000-0000-4000-8000-00000000000c' and rol = 'ADMIN';
    if n <> 1 then
        raise exception 'USUARIOS_ULTIMO_ADMIN VIOLADO: SC-010: la empresa C tiene % ADMIN, se esperaba 1', n;
    end if;
end $$;

-- =========================================================================== SC-019
-- Cada caso corre como d1 en una subtransacción que se deshace al final con el código
-- propio T0007, para que el siguiente parta otra vez de dos ADMIN.
do $$
declare
    d1 constant uuid := '71000000-0000-4000-8000-0000000000d1';
    d2 constant uuid := '71000000-0000-4000-8000-0000000000d2';
    casos text[][] := array[
        array['d1 degrada a d2', format('update public.usuarios set rol = %L where id = %L', 'OPERADOR', d2)],
        array['d1 elimina a d2', format('delete from public.usuarios where id = %L', d2)],
        array['d1 se degrada',   format('update public.usuarios set rol = %L where id = %L', 'OPERADOR', d1)],
        array['d1 se elimina',   format('delete from public.usuarios where id = %L', d1)]
    ];
    fallas text[] := '{}';
    i int;
    n bigint;
    admins bigint;
begin
    for i in 1 .. array_length(casos, 1) loop
        begin
            perform set_config('role', 'authenticated', true);
            perform set_config('request.jwt.claims',
                format('{"sub":"%s","role":"authenticated"}', d1), true);

            execute casos[i][2];
            get diagnostics n = row_count;

            perform set_config('role', 'none', true);
            select count(*) into admins from public.usuarios
            where empresa_id = '71000000-0000-4000-8000-00000000000d' and rol = 'ADMIN';

            if n <> 1 then
                fallas := array_append(fallas, format('SC-019 %s: afectó %s filas', casos[i][1], n));
            end if;
            if admins < 1 then
                fallas := array_append(fallas, format('SC-019 %s: la empresa quedó sin ADMIN', casos[i][1]));
            end if;

            raise exception 'deshacer caso' using errcode = 'T0007';
        exception
            when sqlstate 'T0007' then null;
            when others then
                fallas := array_append(fallas,
                    format('SC-019 %s: error %s %s', casos[i][1], sqlstate, sqlerrm));
        end;
    end loop;

    if array_length(fallas, 1) > 0 then
        raise exception 'USUARIOS_ULTIMO_ADMIN VIOLADO: %', array_to_string(fallas, ' | ');
    end if;
end $$;

-- =========================================================================== SC-013
reset role;

do $$
declare
    n bigint;
begin
    delete from public.empresas where id = '71000000-0000-4000-8000-00000000000c';

    select count(*) into n from public.usuarios where empresa_id = '71000000-0000-4000-8000-00000000000c';
    if n <> 0 then
        raise exception 'USUARIOS_ULTIMO_ADMIN VIOLADO: SC-013: quedaron % usuarios de la empresa eliminada', n;
    end if;
end $$;

select 'OK usuarios_ultimo_admin';

rollback;
