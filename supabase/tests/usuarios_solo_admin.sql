-- ============================================================================
-- Spec 007 — Solo un ADMIN gestiona usuarios (US1, US2)
--
-- Actuando con el rol `authenticated` (igual que un request REST real), prueba que:
--   US1: un OPERADOR, o una cuenta sin empresa, no modifica, no elimina ni da de alta
--        usuarios (SC-001, SC-002, SC-003, SC-004, SC-009, SC-018).
--   US2: un ADMIN cambia roles y elimina usuarios de su empresa, solo el rol, solo en su
--        empresa, y pierde el permiso apenas lo degradan (SC-004, SC-005, SC-006, SC-007,
--        SC-008, SC-012, SC-014).
-- Las verificaciones se hacen como postgres, no con lo que ve el usuario.
--
-- Todo corre dentro de una transacción que termina en ROLLBACK: no deja datos.
--
-- Ejecutar:  psql "$STOREFLOW_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/usuarios_solo_admin.sql
-- Resultado esperado: una fila 'OK usuarios_solo_admin'.
-- ============================================================================

begin;

-- ---------------------------------------------------------------- datos (como postgres)
-- Empresa A: a1, a2 ADMIN; o1, o2 OPERADOR. Dos ADMIN para que SC-012 no dependa de la
-- regla del último ADMIN (US3). Empresa B: b1 ADMIN, bo1 OPERADOR.
insert into public.empresas (id, nombre) values
    ('70000000-0000-4000-8000-00000000000a', 'TEST 007 A'),
    ('70000000-0000-4000-8000-00000000000b', 'TEST 007 B');

insert into public.usuarios (id, empresa_id, nombre, email, rol) values
    ('70000000-0000-4000-8000-0000000000a1', '70000000-0000-4000-8000-00000000000a', 'a1', 'a1-007@test.invalid', 'ADMIN'),
    ('70000000-0000-4000-8000-0000000000a2', '70000000-0000-4000-8000-00000000000a', 'a2', 'a2-007@test.invalid', 'ADMIN'),
    ('70000000-0000-4000-8000-0000000000c1', '70000000-0000-4000-8000-00000000000a', 'o1', 'o1-007@test.invalid', 'OPERADOR'),
    ('70000000-0000-4000-8000-0000000000c2', '70000000-0000-4000-8000-00000000000a', 'o2', 'o2-007@test.invalid', 'OPERADOR'),
    ('70000000-0000-4000-8000-0000000000b1', '70000000-0000-4000-8000-00000000000b', 'b1', 'b1-007@test.invalid', 'ADMIN'),
    ('70000000-0000-4000-8000-0000000000d1', '70000000-0000-4000-8000-00000000000b', 'bo1', 'bo1-007@test.invalid', 'OPERADOR');

-- Foto del estado inicial, para comparar después de cada intento.
create temp table foto as
select id, empresa_id, nombre, email, rol from public.usuarios
where empresa_id in ('70000000-0000-4000-8000-00000000000a', '70000000-0000-4000-8000-00000000000b');

-- Compara una fila con la foto; devuelve la lista de columnas que cambiaron o 'eliminado'.
create function pg_temp.cambios(p_id uuid) returns text
language sql
as $$
    select case
        when u.id is null then 'eliminado'
        else nullif(concat_ws(',',
            case when u.empresa_id <> f.empresa_id then 'empresa_id' end,
            case when u.nombre <> f.nombre then 'nombre' end,
            case when u.email <> f.email then 'email' end,
            case when u.rol <> f.rol then 'rol' end), '')
    end
    from pg_temp.foto f
    left join public.usuarios u on u.id = f.id
    where f.id = p_id;
$$;

-- =========================================================================== US1
-- ---------------------------------------------------------------- como OPERADOR o1
set local role authenticated;
select set_config('request.jwt.claims',
    '{"sub":"70000000-0000-4000-8000-0000000000c1","role":"authenticated"}', true);

do $$
declare
    a1 constant uuid := '70000000-0000-4000-8000-0000000000a1';
    o1 constant uuid := '70000000-0000-4000-8000-0000000000c1';
    o2 constant uuid := '70000000-0000-4000-8000-0000000000c2';
    fallas text[] := '{}';
    n bigint;
begin
    -- SC-009: ve exactamente los 4 usuarios de su empresa.
    select count(*) into n from public.usuarios;
    if n <> 4 then fallas := array_append(fallas, format('SC-009: ve %s usuarios, se esperaban 4', n)); end if;

    -- SC-001: cambiar un rol, propio o ajeno.
    update public.usuarios set rol = 'ADMIN' where id in (o1, o2);
    update public.usuarios set rol = 'OPERADOR' where id = a1;

    -- SC-002: cambiar su nombre o correo.
    begin
        update public.usuarios set nombre = 'hackeado' where id = o1;
    exception when insufficient_privilege then null; end;
    begin
        update public.usuarios set email = 'hackeado@test.invalid' where id = o1;
    exception when insufficient_privilege then null; end;

    -- SC-004: alta directa en su propia empresa.
    begin
        insert into public.usuarios (id, empresa_id, nombre, email, rol)
        values ('70000000-0000-4000-8000-0000000000e1', '70000000-0000-4000-8000-00000000000a',
                'intruso', 'intruso1-007@test.invalid', 'OPERADOR');
        fallas := array_append(fallas, 'SC-004: el OPERADOR dio de alta un usuario');
    exception when insufficient_privilege then null; end;

    -- SC-003: eliminar a un ADMIN, a otro OPERADOR o a sí mismo.
    delete from public.usuarios where id in (a1, o2, o1);

    if array_length(fallas, 1) > 0 then
        raise exception 'USUARIOS_SOLO_ADMIN VIOLADO: %', array_to_string(fallas, ' | ');
    end if;
end $$;

-- ---------------------------------------------------------------- como ADMIN a1: alta directa
select set_config('request.jwt.claims',
    '{"sub":"70000000-0000-4000-8000-0000000000a1","role":"authenticated"}', true);

do $$
begin
    -- SC-004: tampoco un ADMIN da de alta usuarios directo en la base.
    begin
        insert into public.usuarios (id, empresa_id, nombre, email, rol)
        values ('70000000-0000-4000-8000-0000000000e2', '70000000-0000-4000-8000-00000000000a',
                'intruso', 'intruso2-007@test.invalid', 'OPERADOR');
        raise exception 'USUARIOS_SOLO_ADMIN VIOLADO: SC-004: el ADMIN dio de alta un usuario directo';
    exception when insufficient_privilege then null; end;
end $$;

-- ---------------------------------------------------------------- cuenta sin empresa
select set_config('request.jwt.claims',
    '{"sub":"70000000-0000-4000-8000-0000000000f1","role":"authenticated"}', true);

do $$
declare
    a1 constant uuid := '70000000-0000-4000-8000-0000000000a1';
    fallas text[] := '{}';
    n bigint;
begin
    -- SC-018: no ve, no modifica, no elimina.
    select count(*) into n from public.usuarios;
    if n > 0 then fallas := array_append(fallas, format('SC-018: ve %s usuarios', n)); end if;

    update public.usuarios set rol = 'OPERADOR' where id = a1;
    get diagnostics n = row_count;
    if n > 0 then fallas := array_append(fallas, 'SC-018: modificó un usuario'); end if;

    delete from public.usuarios where id = a1;
    get diagnostics n = row_count;
    if n > 0 then fallas := array_append(fallas, 'SC-018: eliminó un usuario'); end if;

    if array_length(fallas, 1) > 0 then
        raise exception 'USUARIOS_SOLO_ADMIN VIOLADO: %', array_to_string(fallas, ' | ');
    end if;
end $$;

-- ---------------------------------------------------------------- verificación US1 (postgres)
reset role;

do $$
declare
    fallas text[] := '{}';
    r record;
    n bigint;
begin
    for r in select id, nombre from pg_temp.foto loop
        if pg_temp.cambios(r.id) is not null then
            fallas := array_append(fallas, format('%s: %s', r.nombre, pg_temp.cambios(r.id)));
        end if;
    end loop;

    select count(*) into n from public.usuarios where empresa_id = '70000000-0000-4000-8000-00000000000a';
    if n <> 4 then fallas := array_append(fallas, format('empresa A tiene %s usuarios, se esperaban 4', n)); end if;

    if array_length(fallas, 1) > 0 then
        raise exception 'USUARIOS_SOLO_ADMIN VIOLADO (SC-001/002/003/004/018, cambios no autorizados): %',
            array_to_string(fallas, ' | ');
    end if;
end $$;

-- =========================================================================== US2
-- ---------------------------------------------------------------- como ADMIN a1
set local role authenticated;
select set_config('request.jwt.claims',
    '{"sub":"70000000-0000-4000-8000-0000000000a1","role":"authenticated"}', true);

do $$
declare
    o1 constant uuid := '70000000-0000-4000-8000-0000000000c1';
    o2 constant uuid := '70000000-0000-4000-8000-0000000000c2';
    b1 constant uuid := '70000000-0000-4000-8000-0000000000b1';
    bo1 constant uuid := '70000000-0000-4000-8000-0000000000d1';
    fallas text[] := '{}';
    n bigint;
begin
    -- SC-005: cambia un rol en su empresa → exactamente 1 modificado.
    update public.usuarios set rol = 'ADMIN' where id = o1;
    get diagnostics n = row_count;
    if n <> 1 then fallas := array_append(fallas, format('SC-005: cambiar rol afectó %s filas', n)); end if;

    -- SC-006: nombre, correo o empresa → 0 modificados.
    begin
        update public.usuarios set nombre = 'hackeado' where id = o1;
    exception when insufficient_privilege then null; end;
    begin
        update public.usuarios set email = 'hackeado@test.invalid' where id = o1;
    exception when insufficient_privilege then null; end;
    begin
        update public.usuarios set empresa_id = '70000000-0000-4000-8000-00000000000b' where id = o1;
    exception when insufficient_privilege then null; end;

    -- SC-007: elimina a un OPERADOR de su empresa → exactamente 1 eliminado.
    delete from public.usuarios where id = o2;
    get diagnostics n = row_count;
    if n <> 1 then fallas := array_append(fallas, format('SC-007: eliminar afectó %s filas', n)); end if;

    -- SC-008: contra usuarios de B → 0 visibles, 0 modificados, 0 eliminados.
    select count(*) into n from public.usuarios where id in (b1, bo1);
    if n > 0 then fallas := array_append(fallas, format('SC-008: ve %s usuarios de B', n)); end if;

    update public.usuarios set rol = 'ADMIN' where id = bo1;
    get diagnostics n = row_count;
    if n > 0 then fallas := array_append(fallas, 'SC-008: modificó un usuario de B'); end if;

    delete from public.usuarios where id in (b1, bo1);
    get diagnostics n = row_count;
    if n > 0 then fallas := array_append(fallas, 'SC-008: eliminó usuarios de B'); end if;

    if array_length(fallas, 1) > 0 then
        raise exception 'USUARIOS_SOLO_ADMIN VIOLADO: %', array_to_string(fallas, ' | ');
    end if;
end $$;

-- ---------------------------------------------------------------- verificación US2 (postgres)
reset role;

do $$
declare
    fallas text[] := '{}';
begin
    if pg_temp.cambios('70000000-0000-4000-8000-0000000000c1') is distinct from 'rol' then
        fallas := array_append(fallas, format('SC-005/006: o1 cambió en [%s], se esperaba solo rol',
            pg_temp.cambios('70000000-0000-4000-8000-0000000000c1')));
    end if;
    if pg_temp.cambios('70000000-0000-4000-8000-0000000000c2') is distinct from 'eliminado' then
        fallas := array_append(fallas, 'SC-007: o2 sigue existiendo');
    end if;
    if pg_temp.cambios('70000000-0000-4000-8000-0000000000b1') is not null
       or pg_temp.cambios('70000000-0000-4000-8000-0000000000d1') is not null then
        fallas := array_append(fallas, 'SC-008: la empresa B cambió');
    end if;

    if array_length(fallas, 1) > 0 then
        raise exception 'USUARIOS_SOLO_ADMIN VIOLADO: %', array_to_string(fallas, ' | ');
    end if;
end $$;

-- o1 vuelve a OPERADOR; a2 queda degradado para SC-012 (a1 sigue siendo ADMIN).
update public.usuarios set rol = 'OPERADOR'
where id in ('70000000-0000-4000-8000-0000000000c1', '70000000-0000-4000-8000-0000000000a2');

-- ---------------------------------------------------------------- SC-012: ADMIN degradado, misma sesión
set local role authenticated;
select set_config('request.jwt.claims',
    '{"sub":"70000000-0000-4000-8000-0000000000a2","role":"authenticated"}', true);

do $$
declare
    n bigint;
begin
    update public.usuarios set rol = 'ADMIN' where id = '70000000-0000-4000-8000-0000000000c1';
    get diagnostics n = row_count;
    if n > 0 then
        raise exception 'USUARIOS_SOLO_ADMIN VIOLADO: SC-012: un ADMIN degradado modificó % usuarios', n;
    end if;

    delete from public.usuarios where id = '70000000-0000-4000-8000-0000000000c1';
    get diagnostics n = row_count;
    if n > 0 then
        raise exception 'USUARIOS_SOLO_ADMIN VIOLADO: SC-012: un ADMIN degradado eliminó % usuarios', n;
    end if;
end $$;

-- ---------------------------------------------------------------- SC-014: registrar empresa nueva
select set_config('request.jwt.claims',
    '{"sub":"70000000-0000-4000-8000-0000000000f2","role":"authenticated"}', true);

select set_config('test007.empresa',
    public.registrar_empresa('TEST 007 SpA', 'retail', 'nuevo-007@test.invalid') ->> 'empresa_id', true);

reset role;

do $$
declare
    v_empresa uuid;
    n_empresas bigint;
    n_admin bigint;
    n_usuarios bigint;
    n_bodegas bigint;
begin
    v_empresa := current_setting('test007.empresa')::uuid;
    select count(*) into n_empresas from public.empresas where id = v_empresa;
    select count(*), count(*) filter (where rol = 'ADMIN' and id = '70000000-0000-4000-8000-0000000000f2')
        into n_usuarios, n_admin
        from public.usuarios where empresa_id = v_empresa;
    select count(*) into n_bodegas from public.bodegas where empresa_id = v_empresa;

    if n_empresas <> 1 or n_usuarios <> 1 or n_admin <> 1 or n_bodegas <> 1 then
        raise exception 'USUARIOS_SOLO_ADMIN VIOLADO: SC-014: empresas=%, usuarios=%, admin=%, bodegas=%',
            n_empresas, n_usuarios, n_admin, n_bodegas;
    end if;
end $$;

select 'OK usuarios_solo_admin';

rollback;
