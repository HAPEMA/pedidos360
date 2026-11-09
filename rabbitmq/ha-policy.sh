#!/usr/bin/env bash
# Aplica la política de alta disponibilidad en el clúster (se ejecuta desde cluster-join.sh).
#
# rabbitmq:3-management resuelve a RabbitMQ 3.13, donde las colas clásicas espejadas (mirroring) siguen
# soportadas aunque están en desuso y desaparecen en 4.0. Con SOLO 2 nodos el mirroring es lo único que
# sobrevive a la caída de un nodo: una quorum queue necesita mayoría (2 de 2) y se detiene si cae uno.
# Ver docs/RABBITMQ.md para pasar a quorum queues (3 nodos o más / RabbitMQ 4).
set -euo pipefail

COMPOSE="${COMPOSE:-docker compose}"

# ha-mode=all: cada cola clásica tiene una réplica en todos los nodos; ha-sync-mode=automatic sincroniza
# la réplica que se une. El patrón cubre todas las colas del vhost salvo las internas amq.*.
$COMPOSE exec -T rabbit1 rabbitmqctl set_policy ha-all "^(?!amq\.).*" \
  '{"ha-mode":"all","ha-sync-mode":"automatic"}' \
  --priority 0 --apply-to queues

$COMPOSE exec -T rabbit1 rabbitmqctl list_policies
