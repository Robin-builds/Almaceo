#!/bin/sh
# Spec 007 — una empresa nunca queda sin ADMIN, con operaciones simultáneas reales.
# Los tests de supabase/tests/ corren en una sola conexión y no pueden cubrirlo.
#
#   SC-011: 100 empresas con dos ADMIN que se degradan mutuamente a la vez → 0 sin ADMIN.
#   SC-020: 100 empresas con dos ADMIN que se eliminan mutuamente a la vez → 0 sin ADMIN.
#
# Uso:  STOREFLOW_SANDBOX_DB_URL=... sh scripts/test-usuarios-concurrencia.sh
# Solo se conecta a Sandbox. Limpia sus datos al terminar y sale con 1 si algo falla.

set -u

if [ -z "${STOREFLOW_SANDBOX_DB_URL:-}" ]; then
  echo "✖ concurrencia: falta STOREFLOW_SANDBOX_DB_URL" >&2
  exit 1
fi
if ! command -v psql >/dev/null 2>&1; then
  echo "✖ concurrencia: psql no está en el PATH" >&2
  exit 1
fi
case "$STOREFLOW_SANDBOX_DB_URL" in
  *quvkxpjstzssivsaqimu*)
    echo "✖ concurrencia: la URL apunta a Producción. Este script solo corre en Sandbox." >&2
    exit 1
    ;;
esac

ITERACIONES=${ITERACIONES:-100}
# Empresas por lote: 2 conexiones simultáneas por empresa. El pooler de Sandbox (modo sesión)
# acepta 15 clientes; 5 empresas = 10 conexiones deja margen.
LOTE=5

dir_tmp=$(mktemp -d) || exit 1
prefijo="TESTCONC007-$$-$(date +%s)"
fallos=0

sql() {
  psql "$STOREFLOW_SANDBOX_DB_URL" -v ON_ERROR_STOP=1 -X -q -t -A -c "$1" | tr -d '\r'
}

# Borra las empresas creadas por esta ejecución. La FK elimina sus usuarios en cascada,
# y la cascada no está sujeta a la regla del último ADMIN.
limpiar() {
  sql "delete from public.empresas where nombre like '${prefijo}%';" >/dev/null 2>&1 ||
    echo "⚠ concurrencia: no se pudieron limpiar los datos de $prefijo" >&2
  rm -rf "$dir_tmp"
}
trap limpiar EXIT
trap 'exit 1' HUP INT TERM

# Crea $ITERACIONES empresas con dos ADMIN cada una e imprime "empresa admin1 admin2" por línea.
sembrar() {
  escenario=$1
  sql "with e as (
         insert into public.empresas (nombre)
         select '${prefijo} ${escenario} ' || i from generate_series(1, ${ITERACIONES}) i
         returning id
       ), u as (
         insert into public.usuarios (id, empresa_id, nombre, email, rol)
         select gen_random_uuid(), e.id, 'admin ' || k, gen_random_uuid() || '@test.invalid', 'ADMIN'
         from e cross join generate_series(1, 2) k
         returning id, empresa_id
       )
       select empresa_id, min(id::text), max(id::text) from u group by empresa_id;" |
    tr '|' ' '
}

# Una conexión que, como el ADMIN $1, aplica $3 sobre el ADMIN $2 en el instante $4.
como_admin() {
  psql "$STOREFLOW_SANDBOX_DB_URL" -X -q -t -A -c "begin;
    set local role authenticated;
    select set_config('request.jwt.claims', '{\"sub\":\"$1\",\"role\":\"authenticated\"}', true);
    select pg_sleep_until('$4');
    $3 '$2';
    commit;" >/dev/null 2>&1
}

correr_escenario() {
  escenario=$1
  sentencia=$2
  sembrar "$escenario" >"$dir_tmp/pares.txt"
  total=$(wc -l <"$dir_tmp/pares.txt" | tr -d ' ')
  if [ "$total" != "$ITERACIONES" ]; then
    echo "✖ $escenario: se sembraron $total empresas, se esperaban $ITERACIONES" >&2
    fallos=$((fallos + 1))
    return
  fi

  split -l "$LOTE" "$dir_tmp/pares.txt" "$dir_tmp/lote_"
  for lote in "$dir_tmp"/lote_*; do
    instante=$(sql "select (clock_timestamp() + interval '1.5 seconds')::text;")
    while read -r _empresa a1 a2; do
      como_admin "$a1" "$a2" "$sentencia" "$instante" &
      como_admin "$a2" "$a1" "$sentencia" "$instante" &
    done <"$lote"
    wait
    rm -f "$lote"
  done

  sin_admin=$(sql "select count(*) from public.empresas e
                   where e.nombre like '${prefijo} ${escenario} %'
                     and not exists (select 1 from public.usuarios u
                                     where u.empresa_id = e.id and u.rol = 'ADMIN');")
  if [ "$sin_admin" = "0" ]; then
    echo "✔ $escenario: 0 empresas sin ADMIN de $ITERACIONES"
  else
    echo "✖ $escenario: $sin_admin empresas sin ADMIN de $ITERACIONES" >&2
    fallos=$((fallos + 1))
  fi

  # Prueba de que las conexiones sí corrieron: en cada empresa se aplicó exactamente uno de
  # los dos cambios. Si ninguna conexión hubiera llegado a la base, quedarían dos ADMIN.
  con_uno=$(sql "select count(*) from public.empresas e
                 where e.nombre like '${prefijo} ${escenario} %'
                   and (select count(*) from public.usuarios u
                        where u.empresa_id = e.id and u.rol = 'ADMIN') = 1;")
  if [ "$con_uno" = "$ITERACIONES" ]; then
    echo "✔ $escenario: un cambio aplicado y el otro rechazado en las $ITERACIONES empresas"
  else
    echo "✖ $escenario: solo $con_uno de $ITERACIONES empresas terminaron con exactamente 1 ADMIN" >&2
    fallos=$((fallos + 1))
  fi
}

# --- SC-011: degradación mutua simultánea ---------------------------------------
correr_escenario "SC-011" "update public.usuarios set rol = 'OPERADOR' where id ="

# --- SC-020: eliminación mutua simultánea ---------------------------------------
correr_escenario "SC-020" "delete from public.usuarios where id ="

[ "$fallos" -eq 0 ]
