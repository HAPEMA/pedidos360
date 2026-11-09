# Pendientes manuales (lo que no se pudo hacer ni verificar desde el repositorio)

Todo el trabajo se hizo en local: sin `git push`, sin comandos contra AWS, sin Docker en ejecución (el daemon estaba apagado) y sin
tokens reales de Cognito. Esta lista es lo que **tienes que hacer tú** y lo que **nadie ha comprobado todavía**.
Marca cada casilla cuando lo hagas.

## 0. Antes de nada: decisiones y cosas abiertas

- [ ] **Reconciliar `docs/ARQUITECTURA.md` con lo implementado.** Ese documento es una *propuesta pendiente de OK* con otro diseño y **no
  coincide con el código**:

  | | `ARQUITECTURA.md` (propuesta) | Implementado |
  |---|---|---|
  | Exchanges | `adopciones.direct`, `eventos.topic`, `adopciones.dlx` | `adopciones.pedidos` (topic), `adopciones.dlx` |
  | Routing keys | `pedido.creado`, `adopcion.animal.asignado`, `ticket.generar` | `pedido.creado`, `animal.asignado`, `adopcion.confirmada` |
  | Endpoints nuevos en ms-pedidos | `POST /api/pedidos/{id}/asignacion` y `/confirmar` | **No existen** |
  | Mensajes | sobre con `eventoId`, `tipo`, `version`, `datos` | JSON plano por evento, sin `eventoId` |
  | Reintentos | 3 con backoff y luego DLQ | 1 reintento (requeue una vez) y luego DLQ |
  | rabbit-admin | sobre la Management API | `AmqpAdmin` (solo el listado usa la Management API) |
  | `GET /api/tickets/{adopcionId}` | por id de adopción | `GET /api/tickets/{id}` por id del ticket |

  Decide cuál manda: actualizar el documento a la realidad, o pedir que el código se ajuste a la propuesta. No lo modifiqué (no es mío).
- [ ] **Colas sin consumidor:** `pedidos.notificaciones` (ms-pedidos) y `catalogo.stock` (ms-catalogo) reciben cada `pedido.creado` y
  crecen sin límite. Decidir si se quitan (recomendado). Si se quitan, sacarlas también de `app.rabbit.protegidos` en ms-rabbit-admin y borrarlas
  del broker.
- [ ] **Operaciones que no existen:** "asignar animal" y "confirmar adopción" no están implementadas en ningún servicio. Hoy los eventos
  `animal.asignado` y `adopcion.confirmada` solo se pueden **simular** (`http/pedidos360.http`). Para la demo real hay que implementarlas o aceptar la simulación.
- [ ] **Hacer `git push`** de los 7 repos (nada se subió). La raíz es un repo nuevo y no tiene remoto; decide si lo creas o si copias los archivos de infraestructura a otro repo.
- [ ] **Datos de infraestructura en el historial:** host de RDS, User Pool ID, Client ID, id del API Gateway y usuario `postgres` están en commits antiguos y en
  `deploy/*.env.example`, README y `environment*.ts`. No son secretos, pero contradicen "sin valores reales". Limpiar historial es destructivo: solo si lo pides.

## 1. Base de datos (RDS)

- [ ] Crear las bases `notificaciones_db` y `documentos_db` (Hibernate crea las tablas, no la base):
  `CREATE DATABASE notificaciones_db; CREATE DATABASE documentos_db;`
- [ ] Permitir en el Security Group de RDS el puerto 5432 desde el Security Group de la EC2.
- [ ] Confirmar que `ddl-auto=update` es aceptable en producción (no hay migraciones).

## 2. Cognito

- [ ] Confirmar el **issuer** (`https://cognito-idp.<region>.amazonaws.com/<userPoolId>`, sin barra final) y el **Client ID** de la app, y ponerlos en `COGNITO_ISSUER_URI` / `COGNITO_CLIENT_ID` de cada servicio.
- [ ] Verificar el Resource Server con los scopes `pedidos360-api/read` y `pedidos360-api/write`, y que el app client los tiene habilitados.
- [ ] Grupos: `ADMIN` (existente) y el grupo que administrará RabbitMQ (`RABBIT_ADMIN_GROUP`, por defecto `ADMIN`). Asignar al menos un usuario administrador y un usuario normal para las pruebas.
- [ ] Comprobar que el **access token** trae `cognito:groups`, `scope`, `client_id`, `token_use=access`, `username` y `sub` (decodifícalo en jwt.io o en la página "Mi sesión" del front).
- [ ] Si usas un dominio o puerto distinto, registrar callback y sign-out URLs del app client (el front ya usa `http://localhost:4200` en desarrollo y la URL de S3 en producción).

## 3. API Gateway (rutas nuevas)

El front y los servicios nuevos asumen el prefijo `/api`. En el API Gateway `psyypn7f53` (stage `prod`) faltan estas rutas; sin ellas la página de
notificaciones muestra un error de red/404:

- [ ] `ANY /api/notificaciones/{proxy+}` → `http://<EC2>:8083/api/notificaciones/{proxy+}` (métodos GET y PATCH).
- [ ] `ANY /api/tickets/{proxy+}` → `http://<EC2>:8084/api/tickets/{proxy+}`.
- [ ] Authorizer de Cognito en cada ruta (mismo que las existentes) y scopes de autorización por método si los usas.
- [ ] **CORS**: permitir el método `PATCH` y los headers `Authorization, Content-Type` hacia el origen del front (los servicios también devuelven CORS en la respuesta real).
- [ ] **No exponer rabbit-admin públicamente** (`/api/queues`, `/api/exchanges`, `/api/bindings`) salvo que sea necesario. Si se expone, solo con el authorizer y
  con el grupo admin; `DELETE /api/bindings` lleva cuerpo y algunos proxies lo descartan: probarlo.
- [ ] **Desplegar el stage** (`prod`) tras crear las rutas.
- [ ] Revisar timeouts de integración (por defecto 29 s) y que la integración apunte a la IP/DNS estable de la EC2.

## 4. EC2 y Security Groups

- [ ] Instancia con ≥ 2 GB de RAM (3 microservicios nuevos + 2 existentes + RabbitMQ); Java 17 o Docker según la vía elegida.
- [ ] **Security Group de la EC2:** SSH (22) solo desde tu IP; puertos 8081–8085 solo desde el API Gateway / lo que corresponda (no `0.0.0.0/0` si no hace falta).
- [ ] **RabbitMQ nunca público:** no abrir 5672, 5673, 15672, 15673, 4369 ni 25672 a internet. Mantener `RABBITMQ_BIND_ADDR=127.0.0.1`; ver la UI con túnel SSH.
- [ ] **Vía A, Docker** (recomendada): seguir `docs/RABBITMQ.md` → `docker compose -f docker-compose.yml -f docker-compose.apps.yml up -d --build`.
  Las imágenes **nunca se construyeron** en esta máquina: puede haber ajustes (p. ej. descarga de dependencias, memoria).
- [ ] **Vía B, systemd:** solo existen `deploy/ms-catalogo.service` y `deploy/ms-pedidos.service`. **Faltan las unidades de ms-notificaciones,
  ms-documentos y ms-rabbit-admin**: copiar la de ms-pedidos cambiando nombre, jar y `EnvironmentFile`. Después `daemon-reload`, `enable --now`.
- [ ] Reiniciar ms-catalogo y ms-pedidos en la EC2 con el código nuevo (RabbitMQ, `COGNITO_ISSUER_URI`). **Ojo:** ms-pedidos publica en cada pedido; sin broker
  accesible solo registra errores, pero conviene tener RabbitMQ arriba antes.
- [ ] Levantar el clúster: `docker compose up -d` y `./cluster-join.sh`; verificar `cluster_status` (2 nodos) y la política `ha-all`.

## 5. Variables de entorno reales

Crear en la EC2 `/etc/pedidos360/<servicio>.env` con `chmod 600` (o un `.env` en la raíz para Docker). **Nunca** al repositorio. Plantillas: `.env.example` (raíz) y `deploy/*.env.example`.

| Variable | Servicios | Valor |
|---|---|---|
| `COGNITO_ISSUER_URI` (o `COGNITO_POOL_ID`) | todos | issuer del User Pool, sin barra final |
| `COGNITO_CLIENT_ID` | todos | App client ID |
| `FRONT_ORIGIN` | todos | URL exacta del front (S3/CloudFront), sin barra final |
| `DB_URL`, `DB_USER`, `DB_PASS` | catalogo, pedidos, notificaciones, documentos | RDS (una base por servicio) |
| `NINJA_API_KEY` | catalogo | tu clave de API Ninjas |
| `RABBITMQ_HOST`, `RABBITMQ_PORT`, `RABBITMQ_USER`, `RABBITMQ_PASS` | pedidos, catalogo, notificaciones, documentos, rabbit-admin | broker; en Docker `rabbit1` / usuario del `.env` |
| `RABBITMQ_MGMT_URL` | rabbit-admin | `http://<host>:15672` |
| `RABBIT_ADMIN_GROUP` | rabbit-admin | grupo de Cognito (default `ADMIN`) |
| `RABBITMQ_ERLANG_COOKIE`, `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS` | clúster | generar: `openssl rand -hex 32` (cookie) |
| `CATALOGO_URL` | pedidos | `http://localhost:8081` (o `http://ms-catalogo:8081` en Docker) |

## 6. Front

- [ ] El front apunta **siempre al API Gateway real** (`environment*.ts`, `apiUrl`). No hay proxy local, así que para probarlo con servicios locales hace falta añadir un
  `proxy.conf.json` (no se hizo) o desplegar los servicios nuevos y las rutas del punto 3.
- [ ] Construir y publicar: `npm run build` y subir a S3 según el README del front (no se hizo; no se ejecutó nada contra AWS).
- [ ] Revisar a ojo en el navegador la página `/notificaciones` y el contador: **no se abrió nunca en un navegador**; solo hay build y tests con componentes simulados.

## 7. Evidencias para la entrega

Capturas o grabaciones que solo se pueden hacer con el sistema desplegado:

- [ ] RabbitMQ Management: pestaña *Overview* con los 2 nodos del clúster y *Queues* mostrando las colas con su DLQ y la política `ha-all` aplicada.
- [ ] *Exchanges* → `adopciones.pedidos` → *Bindings* (diagrama de `docs/RABBITMQ.md` contrastado con la realidad).
- [ ] Crear un pedido desde el front → la notificación aparece (y el contador del navbar sube) → marcarla como leída → el contador baja.
- [ ] Un mensaje inválido llegando a `q.ticket.adopcion.dlq` y el log ERROR correspondiente (`journalctl -u ms-documentos` o `docker compose logs`).
- [ ] Ticket generado visible en `GET /api/tickets` (tras publicar `adopcion.confirmada`).
- [ ] 401 sin token, 401 con token inválido y 403 sin grupo admin (rabbit-admin), con el cuerpo JSON (`http/pedidos360.http`).
- [ ] Failover del clúster: `docker compose stop rabbit1` y las colas siguen visibles en rabbit2.
- [ ] Salida de `./mvnw test` de los 5 servicios y de `npm test`; `git log --oneline` de cada repo.
- [ ] Pestaña *Network* de DevTools mostrando el `Authorization: Bearer` hacia el API Gateway y las respuestas de `/api/notificaciones`.

## 8. Lo que NO se pudo verificar (todo el código lo cubren tests con simulaciones)

| Qué | Por qué no se verificó | Cómo comprobarlo |
|---|---|---|
| Clúster de 2 nodos, `cluster-join.sh`, política HA | Docker no estaba corriendo; solo se validó la sintaxis (`docker compose config`, `bash -n`) | `docker compose up -d && ./cluster-join.sh` |
| Imágenes Docker de los 5 servicios | Nunca se hizo `docker build` | `docker compose -f docker-compose.yml -f docker-compose.apps.yml build` |
| Mensajería real de punta a punta | Los tests usan `Channel`/`RabbitTemplate` simulados; ningún test habló con un broker | Seguir los pasos de prueba local del README raíz |
| `RabbitAdminService` contra RabbitMQ real | Tests con `RabbitAdmin` simulado; la detección de exchange existente (declaración pasiva) y el listado vía Management API no se probaron en vivo | Ejecutar los requests de la sección 5/6 de `http/pedidos360.http` |
| Validación con tokens reales de Cognito | Los tests usan JWT simulados; el `JwtDecoder` real nunca descargó claves de Cognito | Usar un access token real contra un servicio local |
| Diagramas Mermaid | No se renderizaron | Abrir `docs/RABBITMQ.md` en GitHub o en un visor de Mermaid |
| Front en el navegador | Solo build + tests | `ng serve` con el API disponible |
| Rutas, CORS y authorizer en API Gateway | No se tocó AWS | Sección 3 |
