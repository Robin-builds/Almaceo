-- ============================================================================
-- Cobro de suscripción vía Fintoc (spec 014 del sitio oficial, specs/014-cobro-suscripcion).
--
-- El sitio (almaceo.cl) crea el checkout y recibe los avisos firmados de Fintoc; esta base guarda
-- el estado del cobro y lo aplica al modelo de planes que ya existe, SIN modificarlo:
--   invoice.paid          → private.registrar_pago(empresa, plan, period_end + margen, 'fintoc')
--   reintentos agotados   → private.registrar_baja(empresa, 'fintoc')
--
-- Reglas (constitución del sitio 7.0.0, Principio VIII):
--   · Idempotencia por constraint: billing.webhook_events.fintoc_event_id es PK.
--   · El cliente nunca escribe estado: esquema billing sin políticas ni grants; las RPC son
--     security definer y solo las ejecuta service_role (el servidor del sitio).
--   · 'activa' solo a partir de un pago real (check activa ⇒ periodo_fin).
--   · Un cobro fallido con reintento pasa a 'pago_pendiente' sin cortar el acceso.
-- No se guardan RUT, nombre ni datos de pago (FR-017). El correo de quien no pagó se borra al
-- expirar el intento (Principio IV).
-- ============================================================================

create schema billing;
revoke all on schema billing from public, anon, authenticated;

-- Margen entre el fin del período cobrado y el corte (research R7). Único lugar donde se define.
create function billing.margen_cobro()
returns interval
language sql
immutable
set search_path = ''
as $$ select interval '7 days' $$;

-- ---------------------------------------------------------------------------
-- Tablas
-- ---------------------------------------------------------------------------

create table billing.intentos (
    id uuid primary key default gen_random_uuid(),
    email text check (email is null or email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
    plan text not null check (plan in ('STANDARD', 'PREMIUM')),
    periodicidad text not null check (periodicidad in ('MENSUAL', 'ANUAL')),
    monto integer not null check (monto > 0),
    fundador_mostrado boolean not null default false,
    locale text not null default 'es' check (locale in ('es', 'en')),
    fintoc_checkout_id text unique,
    fintoc_customer_id text,
    estado text not null default 'creado' check (estado in ('creado', 'terminado', 'expirado')),
    created_at timestamptz not null default now(),
    -- Principio IV: el correo de quien no llegó a pagar no se conserva.
    constraint intentos_expirado_sin_correo check (estado <> 'expirado' or email is null),
    constraint intentos_vivo_con_correo check (estado = 'expirado' or email is not null)
);
create index intentos_customer on billing.intentos (fintoc_customer_id);

create table billing.suscripciones (
    id uuid primary key default gen_random_uuid(),
    intento_id uuid not null references billing.intentos (id),
    email text not null,
    empresa_id uuid references public.empresas (id) on delete set null,
    fintoc_subscription_id text unique,
    fintoc_customer_id text,
    plan text not null check (plan in ('STANDARD', 'PREMIUM')),
    periodicidad text not null check (periodicidad in ('MENSUAL', 'ANUAL')),
    monto integer not null check (monto > 0),
    estado text not null default 'pendiente'
        check (estado in ('pendiente', 'activa', 'pago_pendiente', 'cancelada')),
    periodo_fin timestamptz,
    created_at timestamptz not null default now(),
    updated_at timestamptz not null default now(),
    -- Principio VIII: activa solo con un período pagado.
    constraint suscripciones_activa_pagada check (estado <> 'activa' or periodo_fin is not null)
);
-- FR-019 / R10: una sola suscripción viva por correo.
create unique index suscripciones_una_viva_por_correo
    on billing.suscripciones (email)
    where estado in ('pendiente', 'activa', 'pago_pendiente');
create index suscripciones_empresa on billing.suscripciones (empresa_id);
create index suscripciones_customer on billing.suscripciones (fintoc_customer_id);

create table billing.cobros (
    id uuid primary key default gen_random_uuid(),
    suscripcion_id uuid references billing.suscripciones (id),
    fintoc_invoice_id text not null,
    monto integer,
    resultado text not null check (resultado in ('pagado', 'fallido', 'duplicado')),
    periodo_inicio timestamptz,
    periodo_fin timestamptz,
    proximo_intento timestamptz,
    hosted_invoice_url text,
    created_at timestamptz not null default now()
);
-- Una factura se paga una sola vez.
create unique index cobros_factura_pagada on billing.cobros (fintoc_invoice_id) where resultado = 'pagado';
create index cobros_suscripcion on billing.cobros (suscripcion_id);

create table billing.webhook_events (
    fintoc_event_id text primary key,
    tipo text not null,
    recibido_at timestamptz not null default now(),
    resultado text not null default 'aplicado'
        check (resultado in ('aplicado', 'sin_efecto', 'pendiente_union')),
    payload jsonb not null default '{}'::jsonb
);
create index webhook_events_pendientes on billing.webhook_events ((payload ->> 'subscription_id'))
    where resultado = 'pendiente_union';

-- Nadie fuera de las funciones lee ni escribe (FR-016, SC-003).
alter table billing.intentos enable row level security;
alter table billing.suscripciones enable row level security;
alter table billing.cobros enable row level security;
alter table billing.webhook_events enable row level security;
revoke all on all tables in schema billing from public, anon, authenticated;
revoke all on all functions in schema billing from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Funciones internas (esquema billing, sin acceso externo)
-- ---------------------------------------------------------------------------

create function billing.normalizar_email(p text)
returns text
language sql
immutable
set search_path = ''
as $$ select nullif(lower(btrim(p)), '') $$;

-- Empresa del correo (research R8): usuarios.email normalizado; el usuario más antiguo si hubiera más de uno.
create function billing.empresa_de(p_email text)
returns uuid
language sql
stable
set search_path = ''
as $$
    select u.empresa_id
    from public.usuarios u
    where lower(btrim(u.email)) = p_email
    order by u.created_at
    limit 1
$$;

create function billing.email_oculto(p_email text)
returns text
language sql
immutable
set search_path = ''
as $$
    select case
        when p_email is null or position('@' in p_email) = 0 then null
        else left(split_part(p_email, '@', 1), 2) || '***@' || split_part(p_email, '@', 2)
    end
$$;

-- Datos que el sitio pone en los correos (EmailData en src/lib/billing-email.ts del sitio).
create function billing.datos_correo(p_s billing.suscripciones)
returns jsonb
language sql
stable
set search_path = ''
as $$
    select jsonb_build_object(
        'email', p_s.email,
        'plan', p_s.plan,
        'periodicidad', p_s.periodicidad,
        'monto', p_s.monto,
        'locale', coalesce((select i.locale from billing.intentos i where i.id = p_s.intento_id), 'es'),
        'proximo_cobro', p_s.periodo_fin
    )
$$;

create function billing.correo(p_para text, p_plantilla text, p_datos jsonb)
returns jsonb
language sql
immutable
set search_path = ''
as $$ select jsonb_build_object('para', p_para, 'plantilla', p_plantilla, 'datos', p_datos) $$;

-- Crea la suscripción de billing de un intento. Devuelve null si el correo ya tiene otra viva
-- (índice único, FR-019): el llamador la trata como duplicada.
create function billing.crear_suscripcion(p_intento billing.intentos, p_sub text, p_customer text)
returns billing.suscripciones
language plpgsql
set search_path = ''
as $$
declare
    v_s billing.suscripciones;
begin
    update billing.intentos i
    set estado = 'terminado',
        fintoc_customer_id = coalesce(i.fintoc_customer_id, p_customer)
    where i.id = p_intento.id and i.estado = 'creado';

    begin
        insert into billing.suscripciones
            (intento_id, email, fintoc_subscription_id, fintoc_customer_id, plan, periodicidad, monto)
        values
            (p_intento.id, p_intento.email, p_sub, coalesce(p_customer, p_intento.fintoc_customer_id),
             p_intento.plan, p_intento.periodicidad, p_intento.monto)
        returning * into v_s;
    exception when unique_violation then
        return null;
    end;
    return v_s;
end;
$$;

-- Suscripción de un aviso: por id de Fintoc o, si aún no llegó checkout_session.finished, por el
-- customer del intento (research R6, FR-018). p_crear = true la crea a partir del intento.
-- Sin suscripción: null. Duplicada (el intento existe pero su correo ya tiene otra viva): fila con
-- id null y los datos del intento (correo, plan…), para avisar al owner. Ver billing.es_duplicada.
create function billing.resolver_suscripcion(p_datos jsonb, p_crear boolean)
returns billing.suscripciones
language plpgsql
set search_path = ''
as $$
declare
    v_sub text := p_datos ->> 'subscription_id';
    v_customer text := p_datos ->> 'customer_id';
    v_i billing.intentos;
    r_s billing.suscripciones;
begin
    if v_sub is not null then
        select * into r_s from billing.suscripciones s where s.fintoc_subscription_id = v_sub for update;
        if found then return r_s; end if;
    end if;
    if not p_crear or v_customer is null then
        return null;
    end if;

    select * into v_i
    from billing.intentos i
    where i.fintoc_customer_id = v_customer and i.estado <> 'expirado'
    order by i.created_at desc
    limit 1;
    if not found then
        return null;
    end if;

    -- Intento que ya tiene suscripción sin id de Fintoc (no debería ocurrir): se completa.
    select * into r_s from billing.suscripciones s where s.intento_id = v_i.id for update;
    if found then
        if r_s.fintoc_subscription_id is null and v_sub is not null then
            update billing.suscripciones s set fintoc_subscription_id = v_sub, updated_at = now()
            where s.id = r_s.id returning * into r_s;
        end if;
        return r_s;
    end if;

    r_s := billing.crear_suscripcion(v_i, v_sub, v_customer);
    if r_s.id is null then
        r_s.intento_id := v_i.id;
        r_s.email := v_i.email;
        r_s.plan := v_i.plan;
        r_s.periodicidad := v_i.periodicidad;
        r_s.monto := v_i.monto;
    end if;
    return r_s;
end;
$$;

create function billing.es_duplicada(p_s billing.suscripciones)
returns boolean
language sql
immutable
set search_path = ''
as $$ select p_s.id is null and p_s.intento_id is not null $$;

-- Aplica el plan pagado en la app (registrar_pago). Devuelve {fundador, fundador_n} o null sin empresa.
create function billing.aplicar_pago(p_s billing.suscripciones)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
    r jsonb;
    v_n bigint;
begin
    if p_s.empresa_id is null or p_s.periodo_fin is null
       or p_s.periodo_fin + billing.margen_cobro() <= now() then
        return null;
    end if;

    r := private.registrar_pago(p_s.empresa_id, p_s.plan, p_s.periodo_fin + billing.margen_cobro(), 'fintoc');

    if (r ->> 'fundador')::boolean then
        -- "Fundador N de 100" (FR-030): posición del otorgamiento en la ola 1.
        select count(*) into v_n
        from public.fundador_otorgamientos o
        where o.ola = 1
          and o.otorgado_at <= (select x.otorgado_at from public.fundador_otorgamientos x
                                where x.empresa_id = p_s.empresa_id and x.ola = 1);
    end if;
    return jsonb_build_object('fundador', coalesce((r ->> 'fundador')::boolean, false), 'fundador_n', v_n);
end;
$$;

-- Baja en la app si la suscripción dejó un período pagado (registrar_baja exige plan_pagado).
create function billing.aplicar_baja(p_s billing.suscripciones)
returns void
language plpgsql
set search_path = ''
as $$
begin
    if p_s.empresa_id is not null and exists (
        select 1 from public.suscripciones s
        where s.empresa_id = p_s.empresa_id and s.plan_pagado is not null
    ) then
        perform private.registrar_baja(p_s.empresa_id, 'fintoc');
    end if;
end;
$$;

-- Aplica un aviso ya registrado. Devuelve {resultado, correos[], cancelar_en_fintoc}.
create function billing.aplicar_evento(p_tipo text, p_datos jsonb)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
    v_i billing.intentos;
    v_s billing.suscripciones;
    v_dup boolean;
    v_correos jsonb := '[]'::jsonb;
    v_cancelar text;
    v_resultado text := 'aplicado';
    v_primero boolean;
    v_fin timestamptz;
    v_pago jsonb;
    v_datos jsonb;
    v_id uuid;
    v_reintento timestamptz := (p_datos ->> 'next_payment_attempt_at')::timestamptz;
begin
    if p_tipo = 'checkout_session.expired' then
        update billing.intentos i set estado = 'expirado', email = null
        where i.fintoc_checkout_id = p_datos ->> 'checkout_id' and i.estado = 'creado';
        if not found then v_resultado := 'sin_efecto'; end if;

    elsif p_tipo = 'checkout_session.finished' then
        select * into v_i from billing.intentos i
        where i.fintoc_checkout_id = p_datos ->> 'checkout_id' for update;
        if not found or v_i.estado = 'expirado' then
            v_resultado := 'sin_efecto';
        else
            v_s := billing.resolver_suscripcion(p_datos, false);
            if v_s.id is null then
                select * into v_s from billing.suscripciones s where s.intento_id = v_i.id for update;
                if not found then
                    v_s := billing.crear_suscripcion(v_i, p_datos ->> 'subscription_id', p_datos ->> 'customer_id');
                    if v_s.id is null then
                        -- Segundo checkout del mismo correo (R10 punto 3): se cancela en Fintoc;
                        -- si llega su cobro, se registra como duplicado y se avisa al owner.
                        v_cancelar := p_datos ->> 'subscription_id';
                        v_resultado := 'sin_efecto';
                    end if;
                else
                    v_resultado := 'sin_efecto';
                end if;
            else
                v_resultado := 'sin_efecto';
            end if;
        end if;

    elsif p_tipo = 'invoice.paid' then
        v_s := billing.resolver_suscripcion(p_datos, true);
        v_dup := billing.es_duplicada(v_s);

        if v_dup or (v_s.id is not null and v_s.estado = 'cancelada') then
            -- Cobro que no corresponde a una suscripción viva (FR-019): devolver.
            insert into billing.cobros (suscripcion_id, fintoc_invoice_id, monto, resultado, periodo_inicio, periodo_fin)
            values (v_s.id, p_datos ->> 'invoice_id', (p_datos ->> 'total')::integer, 'duplicado',
                    (p_datos ->> 'period_start')::timestamptz, (p_datos ->> 'period_end')::timestamptz);
            v_cancelar := p_datos ->> 'subscription_id';
            v_datos := billing.datos_correo(v_s) || jsonb_build_object('monto', (p_datos ->> 'total')::integer);
            v_correos := jsonb_build_array(billing.correo('owner', 'DUPLICADO', v_datos));

        elsif v_s.id is null then
            v_resultado := 'pendiente_union';

        else
            insert into billing.cobros (suscripcion_id, fintoc_invoice_id, monto, resultado, periodo_inicio, periodo_fin)
            values (v_s.id, p_datos ->> 'invoice_id', (p_datos ->> 'total')::integer, 'pagado',
                    (p_datos ->> 'period_start')::timestamptz, (p_datos ->> 'period_end')::timestamptz)
            on conflict (fintoc_invoice_id) where resultado = 'pagado' do nothing
            returning id into v_id;

            if v_id is null then
                v_resultado := 'sin_efecto';   -- factura ya aplicada con otro aviso
            else
                v_primero := v_s.estado = 'pendiente';
                v_fin := coalesce(
                    (p_datos ->> 'period_end')::timestamptz,
                    now() + case when v_s.periodicidad = 'ANUAL' then interval '1 year' else interval '1 month' end
                );
                update billing.suscripciones s
                set estado = 'activa',
                    periodo_fin = greatest(coalesce(s.periodo_fin, v_fin), v_fin),
                    empresa_id = coalesce(s.empresa_id, billing.empresa_de(s.email)),
                    fintoc_subscription_id = coalesce(s.fintoc_subscription_id, p_datos ->> 'subscription_id'),
                    updated_at = now()
                where s.id = v_s.id
                returning * into v_s;

                v_pago := billing.aplicar_pago(v_s);

                if v_primero then
                    v_datos := billing.datos_correo(v_s)
                        || jsonb_build_object(
                            'fundador', coalesce((v_pago ->> 'fundador')::boolean, false),
                            'fundador_n', v_pago -> 'fundador_n');
                    v_correos := jsonb_build_array(
                        billing.correo('cliente', 'CONFIRMADO', v_datos),
                        billing.correo('owner', case when v_s.empresa_id is null then 'SIN_CUENTA'
                                                     else 'NUEVA_SUSCRIPCION' end, v_datos));
                end if;
            end if;
        end if;

    elsif p_tipo = 'invoice.payment_failed' then
        v_s := billing.resolver_suscripcion(p_datos, true);
        v_dup := billing.es_duplicada(v_s);

        if v_dup then
            v_cancelar := p_datos ->> 'subscription_id';
            v_resultado := 'sin_efecto';
        elsif v_s.id is null then
            v_resultado := 'pendiente_union';
        elsif v_s.estado = 'cancelada' then
            v_resultado := 'sin_efecto';
        else
            insert into billing.cobros (suscripcion_id, fintoc_invoice_id, monto, resultado,
                                        periodo_inicio, periodo_fin, proximo_intento, hosted_invoice_url)
            values (v_s.id, p_datos ->> 'invoice_id', (p_datos ->> 'total')::integer, 'fallido',
                    (p_datos ->> 'period_start')::timestamptz, (p_datos ->> 'period_end')::timestamptz,
                    v_reintento, p_datos ->> 'hosted_invoice_url');

            if v_reintento is not null then
                -- FR-025: hay reintento; el acceso sigue hasta pagado_hasta (período + margen).
                update billing.suscripciones s
                set estado = case when s.estado = 'activa' then 'pago_pendiente' else s.estado end,
                    updated_at = now()
                where s.id = v_s.id
                returning * into v_s;
                v_datos := billing.datos_correo(v_s) || jsonb_build_object(
                    'proximo_intento', v_reintento,
                    'hosted_invoice_url', p_datos ->> 'hosted_invoice_url');
                v_correos := jsonb_build_array(
                    billing.correo('cliente', 'COBRO_FALLIDO', v_datos),
                    billing.correo('owner', 'COBRO_FALLIDO', v_datos));
            else
                -- FR-026: reintentos agotados → cancelada, baja en la app y cancelación en Fintoc.
                update billing.suscripciones s set estado = 'cancelada', updated_at = now()
                where s.id = v_s.id returning * into v_s;
                perform billing.aplicar_baja(v_s);
                v_cancelar := v_s.fintoc_subscription_id;
                v_datos := billing.datos_correo(v_s);
                v_correos := jsonb_build_array(
                    billing.correo('cliente', 'CANCELADA', v_datos),
                    billing.correo('owner', 'CANCELADA', v_datos));
            end if;
        end if;

    elsif p_tipo in ('subscription.canceled', 'subscription.cancelled') then
        -- Cancelación hecha en el panel de Fintoc (FR-033): baja en la app, sin volver a cancelar.
        v_s := billing.resolver_suscripcion(p_datos, false);
        if v_s.id is null or v_s.estado = 'cancelada' then
            v_resultado := 'sin_efecto';
        else
            update billing.suscripciones s set estado = 'cancelada', updated_at = now()
            where s.id = v_s.id returning * into v_s;
            perform billing.aplicar_baja(v_s);
            v_datos := billing.datos_correo(v_s);
            v_correos := jsonb_build_array(
                billing.correo('cliente', 'CANCELADA', v_datos),
                billing.correo('owner', 'CANCELADA', v_datos));
        end if;

    else
        v_resultado := 'sin_efecto';
    end if;

    return jsonb_build_object('resultado', v_resultado, 'correos', v_correos, 'cancelar_en_fintoc', v_cancelar);
end;
$$;

-- Al crearse el usuario de un correo que ya pagó (FR-023, research R8).
create function billing.aplicar_pendientes(p_email text, p_empresa uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_s billing.suscripciones;
begin
    for v_s in
        update billing.suscripciones s
        set empresa_id = p_empresa, updated_at = now()
        where s.email = billing.normalizar_email(p_email)
          and s.empresa_id is null
          and s.estado in ('pendiente', 'activa', 'pago_pendiente')
        returning *
    loop
        if v_s.estado in ('activa', 'pago_pendiente') then
            perform billing.aplicar_pago(v_s);
        end if;
    end loop;
end;
$$;

create function billing.usuarios_aplicar_pendientes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
    -- Un fallo del cobro nunca impide crear el usuario: queda en el log y lo resuelve el owner.
    begin
        perform billing.aplicar_pendientes(new.email, new.empresa_id);
    exception when others then
        raise warning 'billing.aplicar_pendientes falló: %', sqlerrm;
    end;
    return new;
end;
$$;

create trigger usuarios_billing_pendientes
    after insert on public.usuarios
    for each row execute function billing.usuarios_aplicar_pendientes();

-- ---------------------------------------------------------------------------
-- RPC públicas: solo service_role (servidor del sitio)
-- ---------------------------------------------------------------------------

create function public.billing_crear_intento(p jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_email text := billing.normalizar_email(p ->> 'email');
    v_s billing.suscripciones;
    v_empresa uuid;
    v_id uuid;
begin
    -- Una suscripción pendiente cuyo checkout expiró no bloquea un intento nuevo.
    update billing.suscripciones s set estado = 'cancelada', updated_at = now()
    where s.email = v_email and s.estado = 'pendiente'
      and exists (select 1 from billing.intentos i where i.id = s.intento_id and i.estado = 'expirado');

    select * into v_s from billing.suscripciones s
    where s.email = v_email and s.estado in ('pendiente', 'activa', 'pago_pendiente');
    if found then
        return jsonb_build_object('ok', false, 'motivo', 'YA_SUSCRITO');
    end if;

    -- Pago manual vigente (R10 punto 1): una suscripción encima acortaría el período pagado.
    v_empresa := billing.empresa_de(v_email);
    if v_empresa is not null and exists (
        select 1 from public.suscripciones s
        where s.empresa_id = v_empresa and s.plan_pagado is not null and s.pagado_hasta > now()
    ) then
        return jsonb_build_object('ok', false, 'motivo', 'PAGO_MANUAL_VIGENTE');
    end if;

    insert into billing.intentos (email, plan, periodicidad, monto, fundador_mostrado, locale)
    values (
        v_email,
        p ->> 'plan',
        p ->> 'periodicidad',
        (p ->> 'monto')::integer,
        coalesce((p ->> 'fundador_mostrado')::boolean, false),
        coalesce(p ->> 'locale', 'es')
    )
    returning id into v_id;

    return jsonb_build_object('ok', true, 'intento_id', v_id);
end;
$$;

create function public.billing_adjuntar_checkout(p_intento uuid, p_checkout text, p_customer text)
returns void
language sql
security definer
set search_path = ''
as $$
    update billing.intentos i
    set fintoc_checkout_id = p_checkout, fintoc_customer_id = p_customer
    where i.id = p_intento and i.estado = 'creado';
$$;

create function public.billing_descartar_intento(p_intento uuid)
returns void
language sql
security definer
set search_path = ''
as $$
    delete from billing.intentos i
    where i.id = p_intento and i.fintoc_checkout_id is null
      and not exists (select 1 from billing.suscripciones s where s.intento_id = i.id);
$$;

create function public.billing_procesar_evento(p_evento_id text, p_tipo text, p_datos jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    r jsonb;
    rr jsonb;
    v_correos jsonb;
    v_cancelar text;
    v_ev record;
begin
    -- FR-014: el mismo aviso dos veces no cambia nada (PK).
    insert into billing.webhook_events (fintoc_event_id, tipo, payload)
    values (p_evento_id, p_tipo, coalesce(p_datos, '{}'::jsonb))
    on conflict (fintoc_event_id) do nothing;
    if not found then
        return jsonb_build_object('duplicado', true);
    end if;

    r := billing.aplicar_evento(p_tipo, coalesce(p_datos, '{}'::jsonb));
    update billing.webhook_events set resultado = r ->> 'resultado' where fintoc_event_id = p_evento_id;
    v_correos := r -> 'correos';
    v_cancelar := r ->> 'cancelar_en_fintoc';

    -- FR-018: facturas que llegaron antes de poder unirse se reaplican, en orden de llegada.
    if p_tipo = 'checkout_session.finished' and p_datos ->> 'subscription_id' is not null then
        for v_ev in
            select e.fintoc_event_id, e.tipo, e.payload
            from billing.webhook_events e
            where e.resultado = 'pendiente_union'
              and e.payload ->> 'subscription_id' = p_datos ->> 'subscription_id'
            order by e.recibido_at
        loop
            rr := billing.aplicar_evento(v_ev.tipo, v_ev.payload);
            update billing.webhook_events set resultado = rr ->> 'resultado'
            where fintoc_event_id = v_ev.fintoc_event_id;
            v_correos := v_correos || (rr -> 'correos');
            v_cancelar := coalesce(rr ->> 'cancelar_en_fintoc', v_cancelar);
        end loop;
    end if;

    return jsonb_build_object('correos', v_correos, 'cancelar_en_fintoc', v_cancelar);
end;
$$;

create function public.billing_estado_intento(p_intento uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
    v_i billing.intentos;
    v_s billing.suscripciones;
begin
    select * into v_i from billing.intentos i where i.id = p_intento;
    if not found or v_i.estado = 'expirado' then
        return jsonb_build_object('estado', 'SIN_COBRO');
    end if;

    select * into v_s from billing.suscripciones s where s.intento_id = v_i.id;

    if found and (v_s.estado in ('activa', 'pago_pendiente')
                  or exists (select 1 from billing.cobros c where c.suscripcion_id = v_s.id and c.resultado = 'pagado')) then
        return jsonb_build_object(
            'estado', 'CONFIRMADO',
            'plan', v_s.plan,
            'periodicidad', v_s.periodicidad,
            'proximo_cobro', case when v_s.estado = 'cancelada' then null else v_s.periodo_fin end,
            'email_oculto', billing.email_oculto(v_s.email));
    end if;

    if found and v_s.estado = 'cancelada' then
        return jsonb_build_object('estado', 'SIN_COBRO');
    end if;

    -- Sin montos (Principio I del sitio): la página de retorno no los muestra.
    return jsonb_build_object(
        'estado', 'EN_PROCESO',
        'plan', v_i.plan,
        'periodicidad', v_i.periodicidad,
        'email_oculto', billing.email_oculto(v_i.email));
end;
$$;

revoke all on function public.billing_crear_intento(jsonb) from public, anon, authenticated;
revoke all on function public.billing_adjuntar_checkout(uuid, text, text) from public, anon, authenticated;
revoke all on function public.billing_descartar_intento(uuid) from public, anon, authenticated;
revoke all on function public.billing_procesar_evento(text, text, jsonb) from public, anon, authenticated;
revoke all on function public.billing_estado_intento(uuid) from public, anon, authenticated;

grant execute on function public.billing_crear_intento(jsonb) to service_role;
grant execute on function public.billing_adjuntar_checkout(uuid, text, text) to service_role;
grant execute on function public.billing_descartar_intento(uuid) to service_role;
grant execute on function public.billing_procesar_evento(text, text, jsonb) to service_role;
grant execute on function public.billing_estado_intento(uuid) to service_role;

-- Las funciones internas creadas arriba tampoco se exponen.
revoke all on all functions in schema billing from public, anon, authenticated;
