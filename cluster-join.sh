#!/usr/bin/env bash
# Une rabbit2 al clúster de rabbit1, muestra el estado y aplica la política de alta disponibilidad.
# Uso (con los contenedores ya levantados):  ./cluster-join.sh
# Es idempotente: si rabbit2 ya está en el clúster no vuelve a unirlo.
set -euo pipefail
cd "$(dirname "$0")"

COMPOSE="${COMPOSE:-docker compose}"
export COMPOSE

echo ">> Esperando a que rabbit1 y rabbit2 respondan..."
for nodo in rabbit1 rabbit2; do
  for intento in $(seq 1 30); do
    if $COMPOSE exec -T "$nodo" rabbitmq-diagnostics -q ping >/dev/null 2>&1; then
      echo "   $nodo listo"
      break
    fi
    if [ "$intento" -eq 30 ]; then
      echo "ERROR: $nodo no respondió a tiempo. Revisa: docker compose logs $nodo" >&2
      exit 1
    fi
    sleep 4
  done
done

if $COMPOSE exec -T rabbit2 rabbitmqctl cluster_status 2>/dev/null | grep -q "rabbit@rabbit1"; then
  echo ">> rabbit2 ya pertenece al clúster; no se vuelve a unir."
else
  echo ">> Uniendo rabbit2 a rabbit@rabbit1..."
  $COMPOSE exec -T rabbit2 rabbitmqctl stop_app
  $COMPOSE exec -T rabbit2 rabbitmqctl join_cluster rabbit@rabbit1
  $COMPOSE exec -T rabbit2 rabbitmqctl start_app
fi

echo ">> Estado del clúster:"
$COMPOSE exec -T rabbit2 rabbitmqctl cluster_status

echo ">> Aplicando política de alta disponibilidad:"
bash rabbitmq/ha-policy.sh
