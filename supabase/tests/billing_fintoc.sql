-- ============================================================================
-- Cobro de suscripción vía Fintoc (spec 014 del sitio oficial): verificadores de
-- contracts/billing-db.md. Cubre FR-014..FR-019, FR-023..FR-030, SC-002..SC-004.
--
-- Los avisos se simulan con billing_procesar_evento, el mismo punto de entrada que usa el
-- webhook del sitio, con el evento ya normalizado.
-- Todo corre en una transacción que termina en ROLLBACK.
-- Resultado esperado: una fila 'OK billing_fintoc'.
-- ============================================================================

begin;

-- Aísla el cupo Fundador de otros datos de Sandbox: el ROLLBACK lo restaura.
delete from public.fundador_otorgamientos;

insert into public.empresas (id, nombre) values
    ('b1000000-0000-4000-8000-00000000000e', 'TEST billing normal'),
    ('b2000000-0000-4000-8000-00000000000e', 'TEST billing premium'),
    ('b3000000-0000-4000-8000-00000000000e', 'TEST billing falla'),
    ('b4000000-0000-4000-8000-00000000000e', 'TEST billing sin cupo'),
    ('b5000000-0000-4000-8000-00000000000e', 'TEST billing manual'),
    ('b6000000-0000-4000-8000-00000000000e', 'TEST billing sin cuenta');

insert into public.usuarios (id, empresa_id, nombre, email, rol) values
    ('b1000000-0000-4000-8000-0000000000a1', 'b1000000-0000-4000-8000-00000000000e', 'a', 'Normal@Billing.Test', 'ADMIN'),
    ('b2000000-0000-4000-8000-0000000000a1', 'b2000000-0000-4000-8000-00000000000e', 'a', 'premium@billing.test', 'ADMIN'),
    ('b3000000-0000-4000-8000-0000000000a1', 'b3000000-0000-4000-8000-00000000000e', 'a', 'falla@billing.test', 'ADMIN'),
    ('b4000000-0000-4000-8000-0000000000a1', 'b4000000-0000-4000-8000-00000000000e', 'a', 'sincupo@billing.test', 'ADMIN'),
    ('b5000000-0000-4000-8000-0000000000a1', 'b5000000-0000-4000-8000-00000000000e', 'a', 'manual@billing.test', 'ADMIN');

-- Trial vencido: el plan efectivo depende solo del pago.
update public.suscripciones
set trial_inicio = now() - interval '721 hours', trial_fin = now() - interval '1 hour'
where empresa_id::text like 'b_000000-0000-4000-8000-00000000000e';

create function pg_temp.plan(p_empresa uuid) returns text
language sql
as $$ select private.plan_efectivo(s, now()) from public.suscripciones s where s.empresa_id = p_empresa $$;

create function pg_temp.exige(p_obtenido text, p_esperado text, p_caso text) returns void
language plpgsql
as $$
begin
    if p_obtenido is distinct from p_esperado then
        raise exception '%: se esperaba %, se obtuvo %', p_caso, p_esperado, p_obtenido;
    end if;
end;
$$;

-- Crea un intento con su checkout y customer, como la ruta /api/checkout del sitio.
create function pg_temp.intento(p_email text, p_plan text, p_n text) returns uuid
language plpgsql
as $$
declare
    r jsonb;
begin
    r := public.billing_crear_intento(jsonb_build_object(
        'email', p_email, 'plan', p_plan, 'periodicidad', 'MENSUAL',
        'monto', case when p_plan = 'PREMIUM' then 21990 else 11990 end,
        'fundador_mostrado', p_plan = 'STANDARD', 'locale', 'es'));
    if not (r ->> 'ok')::boolean then
        raise exception 'crear_intento %: %', p_email, r;
    end if;
    perform public.billing_adjuntar_checkout((r ->> 'intento_id')::uuid, 'cs_' || p_n, 'cus_' || p_n);
    return (r ->> 'intento_id')::uuid;
end;
$$;

create function pg_temp.evento(p_id text, p_tipo text, p_datos jsonb) returns jsonb
language sql
as $$ select public.billing_procesar_evento(p_id, p_tipo, p_datos) $$;

create function pg_temp.finished(p_n text) returns jsonb
language sql
as $$ select pg_temp.evento('ev_fin_' || p_n, 'checkout_session.finished',
     jsonb_build_object('checkout_id', 'cs_' || p_n, 'subscription_id', 'sub_' || p_n, 'customer_id', 'cus_' || p_n)) $$;

create function pg_temp.pagada(p_ev text, p_n text, p_factura text, p_total integer default 11990) returns jsonb
language sql
as $$ select pg_temp.evento(p_ev, 'invoice.paid', jsonb_build_object(
     'invoice_id', p_factura, 'subscription_id', 'sub_' || p_n, 'customer_id', 'cus_' || p_n,
     'total', p_total, 'period_start', now(), 'period_end', now() + interval '1 month')) $$;

create function pg_temp.estado_sub(p_n text) returns text
language sql
as $$ select s.estado from billing.suscripciones s where s.fintoc_subscription_id = 'sub_' || p_n $$;

create function pg_temp.plantillas(p_acciones jsonb) returns text
language sql
as $$ select string_agg((c ->> 'para') || ':' || (c ->> 'plantilla'), ',' order by ord)
     from jsonb_array_elements(p_acciones -> 'correos') with ordinality as t(c, ord) $$;

do $$
declare
    e1 constant uuid := 'b1000000-0000-4000-8000-00000000000e';
    e2 constant uuid := 'b2000000-0000-4000-8000-00000000000e';
    e3 constant uuid := 'b3000000-0000-4000-8000-00000000000e';
    e4 constant uuid := 'b4000000-0000-4000-8000-00000000000e';
    e5 constant uuid := 'b5000000-0000-4000-8000-00000000000e';
    e6 constant uuid := 'b6000000-0000-4000-8000-00000000000e';
    i1 uuid;
    i uuid;
    r jsonb;
    v_hasta timestamptz;
    v_int billing.intentos;
    v_s billing.suscripciones;
begin
    -- ---- US1/US2: contratación normal (Standard, primer pago, con cupo) ----
    i1 := pg_temp.intento(' normal@billing.test ', 'STANDARD', '1');
    perform pg_temp.exige(public.billing_estado_intento(i1) ->> 'estado', 'EN_PROCESO', 'estado sin aviso');
    perform pg_temp.exige(public.billing_estado_intento(i1) ->> 'email_oculto', 'no***@billing.test', 'correo oculto');
    perform pg_temp.exige((public.billing_estado_intento(i1) ? 'monto')::text, 'false', 'Principio I: sin monto');

    -- FR-015: solo finished → pendiente, sin acceso
    r := pg_temp.finished('1');
    perform pg_temp.exige(pg_temp.estado_sub('1'), 'pendiente', 'FR-015 finished');
    perform pg_temp.exige(pg_temp.plan(e1), 'FREE', 'FR-015 plan sin pago');

    -- FR-024 / FR-028 / FR-030: invoice.paid → activa, registrar_pago, Fundador 1
    r := pg_temp.pagada('ev_pay_1', '1', 'inv_1');
    perform pg_temp.exige(pg_temp.estado_sub('1'), 'activa', 'FR-024 activa');
    perform pg_temp.exige(pg_temp.plan(e1), 'PREMIUM', 'FR-028 Fundador da Premium');
    select s.pagado_hasta into v_hasta from public.suscripciones s where s.empresa_id = e1;
    perform pg_temp.exige(v_hasta::text, (now() + interval '1 month' + interval '7 days')::text, 'FR-024 period_end + 7 d');
    perform pg_temp.exige(
        (select c.operador from public.plan_cambios c where c.empresa_id = e1 and c.accion = 'PAGO' order by c.created_at desc limit 1),
        'fintoc', 'FR-024 operador');
    perform pg_temp.exige(pg_temp.plantillas(r), 'cliente:CONFIRMADO,owner:NUEVA_SUSCRIPCION', 'FR-031 correos');
    perform pg_temp.exige(r -> 'correos' -> 1 -> 'datos' ->> 'fundador', 'true', 'FR-030 fundador');
    perform pg_temp.exige(r -> 'correos' -> 1 -> 'datos' ->> 'fundador_n', '1', 'FR-030 fundador_n');
    perform pg_temp.exige(public.billing_estado_intento(i1) ->> 'estado', 'CONFIRMADO', 'estado confirmado');

    -- FR-014 / SC-002: el mismo aviso dos veces no cambia nada
    r := pg_temp.pagada('ev_pay_1', '1', 'inv_1');
    perform pg_temp.exige(r ->> 'duplicado', 'true', 'FR-014 duplicado');
    perform pg_temp.exige((select count(*) from billing.cobros c where c.fintoc_invoice_id = 'inv_1')::text, '1', 'FR-014 un cobro');
    -- Misma factura con otro id de aviso: sin efecto
    r := pg_temp.pagada('ev_pay_1b', '1', 'inv_1');
    perform pg_temp.exige(pg_temp.plantillas(r), null, 'factura repetida sin correos');

    -- R10: correo ya suscrito no puede crear otro intento
    r := public.billing_crear_intento(jsonb_build_object('email', 'NORMAL@billing.test', 'plan', 'PREMIUM',
        'periodicidad', 'MENSUAL', 'monto', 21990, 'locale', 'es'));
    perform pg_temp.exige(r ->> 'motivo', 'YA_SUSCRITO', 'R10 ya suscrito');

    -- ---- FR-018: invoice.paid antes que finished (Premium) ----
    i := pg_temp.intento('premium@billing.test', 'PREMIUM', '2');
    r := pg_temp.pagada('ev_pay_2', '2', 'inv_2', 21990);
    perform pg_temp.exige(pg_temp.estado_sub('2'), 'activa', 'FR-018 pago antes de finished');
    r := pg_temp.finished('2');
    perform pg_temp.exige(pg_temp.estado_sub('2'), 'activa', 'FR-018 finished después');
    perform pg_temp.exige(pg_temp.plan(e2), 'PREMIUM', 'FR-018 plan');
    perform pg_temp.exige((select count(*) from billing.suscripciones s where s.intento_id = i)::text, '1', 'FR-018 una suscripción');

    -- Factura de una suscripción que aún no se puede unir → pendiente_union, se reaplica con finished
    perform public.billing_adjuntar_checkout(
        (public.billing_crear_intento(jsonb_build_object('email', 'tarde@billing.test', 'plan', 'STANDARD',
            'periodicidad', 'ANUAL', 'monto', 119900, 'locale', 'en')) ->> 'intento_id')::uuid, 'cs_7', null);
    r := pg_temp.pagada('ev_pay_7', '7', 'inv_7', 119900);
    perform pg_temp.exige((select e.resultado from billing.webhook_events e where e.fintoc_event_id = 'ev_pay_7'),
        'pendiente_union', 'FR-018 pendiente_union');
    r := pg_temp.finished('7');
    perform pg_temp.exige(pg_temp.estado_sub('7'), 'activa', 'FR-018 reaplicado');
    perform pg_temp.exige(pg_temp.plantillas(r), 'cliente:CONFIRMADO,owner:SIN_CUENTA', 'FR-023 sin cuenta');
    perform pg_temp.exige(r -> 'correos' -> 0 -> 'datos' ->> 'locale', 'en', 'idioma del cliente');

    -- ---- FR-023: correo sin cuenta → al crear el usuario se aplica el pago ----
    insert into public.usuarios (id, empresa_id, nombre, email, rol)
    values ('b6000000-0000-4000-8000-0000000000a1', e6, 'a', 'Tarde@Billing.Test', 'ADMIN');
    update public.suscripciones set trial_inicio = now() - interval '721 hours', trial_fin = now() - interval '1 hour'
    where empresa_id = e6;
    perform pg_temp.exige((select s.empresa_id::text from billing.suscripciones s where s.fintoc_subscription_id = 'sub_7'),
        e6::text, 'FR-023 empresa asignada');
    perform pg_temp.exige((select s.plan_pagado from public.suscripciones s where s.empresa_id = e6), 'STANDARD', 'FR-023 plan pagado');

    -- ---- FR-025 / FR-026: cobro fallido con y sin reintento ----
    i := pg_temp.intento('falla@billing.test', 'STANDARD', '3');
    r := pg_temp.finished('3');
    r := pg_temp.pagada('ev_pay_3', '3', 'inv_3a');
    r := pg_temp.evento('ev_fail_3a', 'invoice.payment_failed', jsonb_build_object(
        'invoice_id', 'inv_3b', 'subscription_id', 'sub_3', 'customer_id', 'cus_3', 'total', 11990,
        'next_payment_attempt_at', now() + interval '3 days', 'hosted_invoice_url', 'https://pay.example/inv_3b'));
    perform pg_temp.exige(pg_temp.estado_sub('3'), 'pago_pendiente', 'FR-025 pago_pendiente');
    perform pg_temp.exige(pg_temp.plan(e3), 'PREMIUM', 'FR-025 acceso sigue');
    perform pg_temp.exige(pg_temp.plantillas(r), 'cliente:COBRO_FALLIDO,owner:COBRO_FALLIDO', 'FR-031 cobro fallido');
    perform pg_temp.exige(r -> 'correos' -> 0 -> 'datos' ->> 'hosted_invoice_url', 'https://pay.example/inv_3b', 'enlace de pago');

    r := pg_temp.evento('ev_fail_3b', 'invoice.payment_failed', jsonb_build_object(
        'invoice_id', 'inv_3b', 'subscription_id', 'sub_3', 'customer_id', 'cus_3', 'total', 11990,
        'next_payment_attempt_at', null, 'attempt_count', 5));
    perform pg_temp.exige(pg_temp.estado_sub('3'), 'cancelada', 'FR-026 cancelada');
    perform pg_temp.exige(pg_temp.plan(e3), 'FREE', 'FR-026 corte');
    perform pg_temp.exige(r ->> 'cancelar_en_fintoc', 'sub_3', 'FR-026 cancelar en Fintoc');
    perform pg_temp.exige(pg_temp.plantillas(r), 'cliente:CANCELADA,owner:CANCELADA', 'FR-032 cancelada');

    -- FR-029: re-suscripción tras cancelada → no repite Fundador
    i := pg_temp.intento('falla@billing.test', 'STANDARD', '3r');
    r := pg_temp.finished('3r');
    r := pg_temp.pagada('ev_pay_3r', '3r', 'inv_3r');
    perform pg_temp.exige(pg_temp.plan(e3), 'STANDARD', 'FR-029 sin Fundador');
    perform pg_temp.exige(r -> 'correos' -> 1 -> 'datos' ->> 'fundador', 'false', 'FR-029 correo');

    -- ---- R11: cupo lleno → no Fundador ----
    update public.fundador_olas set cupo = (select count(*) from public.fundador_otorgamientos where ola = 1) where ola = 1;
    i := pg_temp.intento('sincupo@billing.test', 'STANDARD', '4');
    r := pg_temp.finished('4');
    r := pg_temp.pagada('ev_pay_4', '4', 'inv_4');
    perform pg_temp.exige(pg_temp.plan(e4), 'STANDARD', 'R11 cupo lleno');

    -- ---- R10: pago manual vigente bloquea el checkout ----
    perform private.registrar_pago(e5, 'STANDARD', now() + interval '30 days', 'test');
    r := public.billing_crear_intento(jsonb_build_object('email', 'manual@billing.test', 'plan', 'STANDARD',
        'periodicidad', 'MENSUAL', 'monto', 11990, 'locale', 'es'));
    perform pg_temp.exige(r ->> 'motivo', 'PAGO_MANUAL_VIGENTE', 'R10 pago manual');

    -- ---- FR-019: dos checkouts del mismo correo ----
    i := pg_temp.intento('doble@billing.test', 'STANDARD', '8');
    r := pg_temp.finished('8');
    -- El segundo intento se cuela por la carrera (se inserta directo, como si ambos hubieran pasado la ruta).
    insert into billing.intentos (email, plan, periodicidad, monto, fintoc_checkout_id, fintoc_customer_id)
    values ('doble@billing.test', 'STANDARD', 'MENSUAL', 11990, 'cs_9', 'cus_9');
    r := pg_temp.finished('9');
    perform pg_temp.exige(r ->> 'cancelar_en_fintoc', 'sub_9', 'FR-019 cancelar segunda');
    r := pg_temp.pagada('ev_pay_8', '8', 'inv_8');
    r := pg_temp.pagada('ev_pay_9', '9', 'inv_9');
    perform pg_temp.exige(pg_temp.plantillas(r), 'owner:DUPLICADO', 'FR-019 aviso duplicado');
    perform pg_temp.exige(r ->> 'cancelar_en_fintoc', 'sub_9', 'FR-019 cancelar duplicada');
    perform pg_temp.exige((select c.resultado from billing.cobros c where c.fintoc_invoice_id = 'inv_9'), 'duplicado', 'FR-019 cobro duplicado');
    perform pg_temp.exige((select count(*) from billing.suscripciones s where s.email = 'doble@billing.test')::text, '1', 'FR-019 una suscripción');

    -- ---- Carrera finished/invoice.paid del MISMO intento (avisos en paralelo) ----
    -- El aviso que pierde la carrera llama a crear_suscripcion sin ver la fila del otro y choca
    -- con el índice por correo. Se simula llamándola de nuevo para un intento que ya la tiene:
    -- debe devolver esa suscripción, no tratarla como duplicada.
    i := pg_temp.intento('carrera@billing.test', 'STANDARD', '10');
    r := pg_temp.finished('10');
    select * into v_int from billing.intentos x where x.id = i;
    v_s := billing.crear_suscripcion(v_int, 'sub_10', 'cus_10');
    perform pg_temp.exige((v_s.id is not null)::text, 'true', 'carrera: devuelve la suscripción del intento');
    perform pg_temp.exige(billing.es_duplicada(v_s)::text, 'false', 'carrera: no es duplicada');
    r := pg_temp.pagada('ev_pay_10', '10', 'inv_10');
    perform pg_temp.exige(pg_temp.estado_sub('10'), 'activa', 'carrera: suscripción activa');
    perform pg_temp.exige((select c.resultado from billing.cobros c where c.fintoc_invoice_id = 'inv_10'), 'pagado', 'carrera: cobro pagado');
    perform pg_temp.exige(r ->> 'cancelar_en_fintoc', null, 'carrera: no cancela en Fintoc');

    -- ---- Principio IV: checkout expirado borra el correo; intento expirado → SIN_COBRO ----
    i := pg_temp.intento('expira@billing.test', 'PREMIUM', '5');
    r := pg_temp.evento('ev_exp_5', 'checkout_session.expired', jsonb_build_object('checkout_id', 'cs_5'));
    perform pg_temp.exige((select coalesce(x.email, 'null') from billing.intentos x where x.id = i), 'null', 'Principio IV correo borrado');
    perform pg_temp.exige(public.billing_estado_intento(i) ->> 'estado', 'SIN_COBRO', 'expirado → SIN_COBRO');
    perform pg_temp.exige(public.billing_estado_intento(gen_random_uuid()) ->> 'estado', 'SIN_COBRO', 'intento inexistente');
    begin
        update billing.intentos set email = 'x@billing.test' where id = i;
        raise exception 'Principio IV: expirado con correo' using errcode = 'XX000';
    exception when check_violation then null;
    end;

    -- Intento sin checkout se puede descartar (Fintoc no creó la sesión)
    r := public.billing_crear_intento(jsonb_build_object('email', 'descarta@billing.test', 'plan', 'STANDARD',
        'periodicidad', 'MENSUAL', 'monto', 11990, 'locale', 'es'));
    perform public.billing_descartar_intento((r ->> 'intento_id')::uuid);
    perform pg_temp.exige((select count(*) from billing.intentos x where x.id = (r ->> 'intento_id')::uuid)::text, '0', 'descartar intento');

    -- ---- Principio VIII: activa sin período pagado viola el check ----
    begin
        update billing.suscripciones set periodo_fin = null where fintoc_subscription_id = 'sub_1';
        raise exception 'Principio VIII: activa sin periodo_fin' using errcode = 'XX000';
    exception when check_violation then null;
    end;
end $$;

-- ---- FR-017: ninguna columna guarda RUT, nombre ni datos de pago ----
do $$
begin
    if exists (
        select 1 from information_schema.columns c
        where c.table_schema = 'billing'
          and c.column_name ~* '(rut|nombre|name|tarjeta|card|cuenta_banc|account)'
    ) then
        raise exception 'FR-017: billing guarda datos personales o de pago';
    end if;
end $$;

-- ---- FR-016 / SC-003: anon y authenticated no leen, no escriben ni ejecutan ----
do $$
declare
    v_rol text;
    v_tabla text;
    v_fn text;
begin
    foreach v_rol in array array['anon', 'authenticated'] loop
        foreach v_tabla in array array['intentos', 'suscripciones', 'cobros', 'webhook_events'] loop
            if has_table_privilege(v_rol, 'billing.' || v_tabla, 'select,insert,update,delete') then
                raise exception 'SC-003: % tiene acceso a billing.%', v_rol, v_tabla;
            end if;
        end loop;
        if has_schema_privilege(v_rol, 'billing', 'usage') then
            raise exception 'SC-003: % usa el esquema billing', v_rol;
        end if;
        foreach v_fn in array array[
            'public.billing_crear_intento(jsonb)',
            'public.billing_adjuntar_checkout(uuid, text, text)',
            'public.billing_descartar_intento(uuid)',
            'public.billing_procesar_evento(text, text, jsonb)',
            'public.billing_estado_intento(uuid)'] loop
            if has_function_privilege(v_rol, v_fn, 'execute') then
                raise exception 'SC-003: % ejecuta %', v_rol, v_fn;
            end if;
        end loop;
    end loop;
    if not has_function_privilege('service_role', 'public.billing_procesar_evento(text, text, jsonb)', 'execute') then
        raise exception 'service_role no puede ejecutar billing_procesar_evento';
    end if;
end $$;

-- Mismo chequeo con el rol real, como un request REST.
set local role anon;
do $$
begin
    begin
        perform public.billing_estado_intento(gen_random_uuid());
        raise exception 'SC-003: anon ejecutó billing_estado_intento' using errcode = 'XX000';
    exception when insufficient_privilege then null;
    end;
    begin
        perform 1 from billing.suscripciones;
        raise exception 'SC-003: anon leyó billing.suscripciones' using errcode = 'XX000';
    exception when insufficient_privilege then null;
    end;
end $$;
reset role;

select 'OK billing_fintoc' as resultado;
rollback;
