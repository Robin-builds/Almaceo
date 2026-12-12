-- ============================================================================
-- Cobro Fintoc (spec 014 del sitio oficial): carrera entre checkout_session.finished e
-- invoice.paid del MISMO intento.
--
-- Fintoc envía los dos avisos casi al mismo tiempo. Si se procesan en paralelo, los dos
-- llaman a billing.crear_suscripcion para el mismo intento: el segundo choca con
-- suscripciones_una_viva_por_correo y, antes de este cambio, se trataba como "segundo
-- checkout del mismo correo" (FR-019): el cobro quedaba 'duplicado', la suscripción en
-- 'pendiente' y se pedía cancelar la suscripción en Fintoc.
--
-- Ahora, ante el choque, se busca la suscripción del mismo intento (ya confirmada por la
-- otra transacción: el insert esperó su commit). Si existe, se usa. Solo un intento
-- distinto con el mismo correo sigue siendo duplicado.
-- ============================================================================

create or replace function billing.crear_suscripcion(p_intento billing.intentos, p_sub text, p_customer text)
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
        -- Mismo intento creado por el aviso concurrente: es la misma suscripción.
        select * into v_s from billing.suscripciones s
        where s.intento_id = p_intento.id
        for update;
        if not found then
            return null;   -- otro intento con el mismo correo (FR-019)
        end if;
        if v_s.fintoc_subscription_id is null and p_sub is not null then
            update billing.suscripciones s set fintoc_subscription_id = p_sub, updated_at = now()
            where s.id = v_s.id
            returning * into v_s;
        end if;
    end;
    return v_s;
end;
$$;
