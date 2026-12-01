#!/usr/bin/env bash
# Deja en la EC2 los 9 repos con la disposición que espera docker-compose.apps.yml:
#   ~/pedidos360/                       <- repo raíz (compose, docs, scripts)
#   ~/pedidos360/pedidos360-ms-*/ y pedidos360-front/   <- repos de código (el .gitignore de la raíz los ignora)
#
# Uso:  GIT_BASE=git@github.com:<TU_USUARIO> ./deploy/ec2-clonar.sh        (o https://github.com/<TU_USUARIO>)
# Es idempotente: si el repo ya existe hace `git pull --ff-only`.
# Los 8 repos de código y el repo raíz deben existir en tu cuenta (ver docs/PENDIENTES_MANUALES.md §4).
# Solo lee del remoto: nunca hace push ni toca AWS.
set -euo pipefail

: "${GIT_BASE:?Define GIT_BASE, p. ej. GIT_BASE=git@github.com:<TU_USUARIO>}"
RAIZ_REPO="${RAIZ_REPO:-pedidos360}"           # nombre del repo raíz en tu cuenta
DESTINO="${DESTINO:-$HOME/pedidos360}"

sincronizar() {  # sincronizar <url> <carpeta>
  if [ -d "$2/.git" ]; then git -C "$2" pull --ff-only; else git clone "$1" "$2"; fi
}

sincronizar "$GIT_BASE/$RAIZ_REPO.git" "$DESTINO"
for r in pedidos360-ms-catalogo pedidos360-ms-pedidos pedidos360-ms-notificaciones \
         pedidos360-ms-documentos pedidos360-ms-rabbit-admin \n         pedidos360-ms-analitica pedidos360-ms-kafka-admin pedidos360-front; do
  sincronizar "$GIT_BASE/$r.git" "$DESTINO/$r"
done
echo "Listo en $DESTINO. Siguiente: cd $DESTINO && cp .env.example .env && chmod 600 .env && editar .env"
