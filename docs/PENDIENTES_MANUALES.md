# Pendientes manuales (lo que no se pudo hacer ni verificar desde el repositorio)

> **Actualización 2026-12-01 (reemplaza lo que contradiga más abajo):** los 9 repos están en GitHub; RDS ya tiene las bases y la
> migración; el API Gateway tiene todas las rutas (incluida `/api/analitica/{proxy+}`); Kafka corre en una EC2 propia
> (`kafka-pedidos360`). Ver `docs/KAFKA.md`.

Todo el trabajo se hizo en local: sin `git push`, sin comandos contra AWS, sin Docker en ejecución (el daemon estaba apagado) y sin
tokens reales de Cognito. Esta lista es lo que **tienes que hacer tú** y lo que **nadie ha comprobado todavía**.
Marca cada casilla cuando lo hagas.

## 0. Antes de nada: decisiones y cosas abiertas

- [x] ~~Reconciliar `docs/ARQUITECTURA.md`~~ → resuelto: se fusionó en `docs/RABBITMQ.md` (que describe lo implementado) y se borró el duplicado.
- [x] ~~Colas sin consumidor~~ → eliminadas `pedidos.notificaciones` y `catalogo.stock`. **Pero** si el broker ya las tenía creadas, siguen existiendo
  (los servicios no borran colas): quitarlas a mano, ver §4 paso 9.
- [x] ~~Operaciones asignar/confirmar~~ → implementadas en ms-pedidos (`POST /api/pedidos/{id}/asignar` y `/confirmar`) y botones en el front.
- [ ] **Hacer `git push`** de los 7 repos (nada se subió). **Cuatro no tienen remoto** (raíz, ms-notificaciones, ms-documentos, ms-rabbit-admin): crea los repos
  vacíos en tu cuenta de GitHub y añade el `origin` (`git remote add origin <url>`). Sin esto la EC2 no puede clonarlos (§4).
- [ ] **Datos de infraestructura en el historial:** host de RDS, User Pool ID, Client ID, id del API Gateway están en commits antiguos. Los README y `*.env.example`
  ya usan placeholders; **quedan los valores reales en** `application-local.properties` (defaults de Cognito) y `environment*.ts` del front, porque son
  configuración que hace funcionar el sistema (cambiarlos sin que decidas los rompe). No son secretos. Limpiar el historial es destructivo: solo si lo pides.

## 1. Base de datos (RDS, PostgreSQL)

El motor es **PostgreSQL**. Los cuatro servicios con BD usan `spring.jpa.hibernate.ddl-auto=update` (sin Flyway/Liquibase): al arrancar, Hibernate **crea las tablas
que falten y agrega columnas nuevas**, pero **no crea las bases** ni modifica restricciones existentes. En el perfil `local` (H2) es `create-drop`.

- [ ] Crear las bases que faltan: `psql "host=<RDS_HOST> user=<DB_USER> dbname=postgres" -f deploy/sql/01-crear-bases.sql`
  (`notificaciones_db` y `documentos_db`; `catalogo_db` y `pedidos_db` ya existen).
- [ ] **OBLIGATORIO antes de desplegar el ms-pedidos nuevo:** `psql "host=<RDS_HOST> user=<DB_USER> dbname=pedidos_db" -f deploy/sql/03-pedidos-migracion.sql`.
  Agrega `pedido.creado_por_sub` y reemplaza el `CHECK` de `estado` (Hibernate lo creó solo con PENDIENTE/CONFIRMADO/CANCELADO y `ddl-auto=update` no lo actualiza;
  sin esto, `POST /api/pedidos/{id}/asignar` falla al guardar `ASIGNADO`). Es idempotente.
- [ ] Tablas de `notificaciones_db` (`notificacion`) y `documentos_db` (`ticket_adopcion`): las crea Hibernate al primer arranque. Si el usuario de la app no tiene
  permiso de DDL, ejecuta a mano `deploy/sql/02-tablas-referencia.sql` (DDL equivalente, solo como plan B).
- [ ] Permitir en el Security Group de RDS el puerto 5432 desde el Security Group de la EC2.
- [ ] Confirmar que `ddl-auto=update` es aceptable en producción (no hay migraciones).

## 2. Cognito

- [ ] Confirmar el **issuer** (`https://cognito-idp.<region>.amazonaws.com/<userPoolId>`, sin barra final) y el **Client ID** de la app, y ponerlos en `COGNITO_ISSUER_URI` / `COGNITO_CLIENT_ID` de cada servicio.
- [ ] Verificar el Resource Server con los scopes `pedidos360-api/read` y `pedidos360-api/write`, y que el app client los tiene habilitados.
- [ ] Grupos: `ADMIN` (existente) y el grupo que administrará RabbitMQ (`RABBIT_ADMIN_GROUP`, por defecto `ADMIN`). Asignar al menos un usuario administrador y un usuario normal para las pruebas.
- [ ] Comprobar que el **access token** trae `cognito:groups`, `scope`, `client_id`, `token_use=access`, `username` y `sub` (decodifícalo en jwt.io o en la página "Mi sesión" del front).
- [ ] Si usas un dominio o puerto distinto, registrar callback y sign-out URLs del app client (el front ya usa `http://localhost:4200` en desarrollo y la URL de S3 en producción).

## 3. API Gateway (rutas nuevas)

El front y los servicios nuevos asumen el prefijo `/api`. En el API Gateway `<API_ID>` (stage `prod`) faltan estas rutas; sin ellas la página de
notificaciones muestra un error de red/404:

- [ ] `ANY /api/notificaciones/{proxy+}` → `http://<EC2>:8083/api/notificaciones/{proxy+}` (métodos GET y PATCH).
- [ ] `ANY /api/tickets/{proxy+}` → `http://<EC2>:8084/api/tickets/{proxy+}`.
- [ ] Rutas de pedidos: confirmar que `/api/pedidos/{proxy+}` acepta **POST** (hace falta para `/asignar` y `/confirmar`); si la ruta solo tenía GET/DELETE o `POST /api/pedidos` exacto, añadir `POST /api/pedidos/{id}/asignar` y `/confirmar` (o `ANY /api/pedidos/{proxy+}`) y redesplegar el stage.
- [ ] Authorizer de Cognito en cada ruta (mismo que las existentes) y scopes de autorización por método si los usas.
- [ ] **CORS**: permitir el método `PATCH` y los headers `Authorization, Content-Type` hacia el origen del front (los servicios también devuelven CORS en la respuesta real).
- [ ] **No exponer rabbit-admin públicamente** (`/api/queues`, `/api/exchanges`, `/api/bindings`) salvo que sea necesario. Si se expone, solo con el authorizer y
  con el grupo admin; `DELETE /api/bindings` lleva cuerpo y algunos proxies lo descartan: probarlo.
- [ ] **Desplegar el stage** (`prod`) tras crear las rutas.
- [ ] Revisar timeouts de integración (por defecto 29 s) y que la integración apunte a la IP/DNS estable de la EC2.

## 4. EC2: los 5 servicios + RabbitMQ (la forma más simple: Docker Compose)

**Recomendación:** una sola EC2 con Docker Compose. Es lo más simple porque el compose ya levanta RabbitMQ (2 nodos) **y** los 5 servicios con una orden,
construye los jar dentro de la imagen (no hace falta Java ni Maven en la instancia) y reinicia todo tras un reboot (`restart: unless-stopped`). La alternativa
systemd (`deploy/*.service`) obliga a instalar Java/Maven, compilar 5 jar, y solo existen las unidades de catalogo y pedidos: no la recomiendo.

Requisitos: Amazon Linux 2023, **≥ 2 GB de RAM** (mejor 4 GB: 2 nodos RabbitMQ + 5 JVM) y ≥ 15 GB de disco (las imágenes Maven pesan). Nada de esto se ejecutó:
las imágenes **nunca se construyeron** y el clúster **nunca se levantó**, así que puede haber ajustes en la primera corrida.

**Security Group de la EC2**
- [ ] SSH (22) solo desde tu IP.
- [ ] 8081–8084 solo desde el origen que corresponda al API Gateway (el compose los publica en `APP_BIND_ADDR`, por defecto `0.0.0.0`). 8085 (rabbit-admin) queda en `127.0.0.1`.
- [ ] **RabbitMQ nunca público:** no abrir 5672, 5673, 15672, 15673, 4369 ni 25672. Mantener `RABBITMQ_BIND_ADDR=127.0.0.1`; la UI se ve con túnel SSH
  (`ssh -L 15672:localhost:15672 ec2-user@<IP>`).

**Pasos exactos (en la EC2, por SSH)**

1. Docker y git:
   ```bash
   sudo dnf install -y docker git
   sudo systemctl enable --now docker
   sudo usermod -aG docker $USER && exit        # vuelve a entrar por SSH
   # Compose v2 (si "docker compose version" falla):
   sudo mkdir -p /usr/local/lib/docker/cli-plugins
   sudo curl -SL https://github.com/docker/compose/releases/latest/download/docker-compose-linux-x86_64 -o /usr/local/lib/docker/cli-plugins/docker-compose
   sudo chmod +x /usr/local/lib/docker/cli-plugins/docker-compose
   ```
2. Clave de despliegue para clonar (repos privados): `ssh-keygen -t ed25519`, y añade `~/.ssh/id_ed25519.pub` como *deploy key* de solo lectura en cada repo
   (o usa HTTPS con un token de solo lectura). **Esa clave vive solo en la EC2, nunca en un repo.**
3. Clonar los **7 repos** (el raíz `pedidos360` + `pedidos360-ms-catalogo`, `-ms-pedidos`, `-ms-notificaciones`, `-ms-documentos`, `-ms-rabbit-admin`, `pedidos360-front`).
   El script clona el raíz en `~/pedidos360` y los otros 6 **dentro** de él (así los ve el `build:` del compose):
   ```bash
   git clone git@github.com:<TU_USUARIO>/pedidos360.git ~/pedidos360        # solo para traer deploy/ec2-clonar.sh
   cd ~/pedidos360 && GIT_BASE=git@github.com:<TU_USUARIO> ./deploy/ec2-clonar.sh
   ```
   Para actualizar después: vuelve a ejecutar el mismo script (hace `git pull --ff-only` en cada repo). El front **no** se ejecuta en la EC2 (va a S3); se clona solo por completitud.
4. Variables de entorno: **un único `.env`** en `~/pedidos360` (el compose lo lee solo; no se escribe nada en los repos):
   ```bash
   cd ~/pedidos360 && cp .env.example .env && chmod 600 .env
   nano .env      # reemplaza cada REEMPLAZAR: ver la tabla de la §5
   ```
   `*_DB_URL` = `jdbc:postgresql://<RDS_HOST>:5432/<base>`. `RABBITMQ_ERLANG_COOKIE`: `openssl rand -hex 32`. Dentro de la red de compose los servicios ya apuntan
   a `rabbit1` y `ms-catalogo` (están fijados en `docker-compose.apps.yml`), no hace falta tocarlos.
5. Bases de datos: aplica `deploy/sql/01-crear-bases.sql` y `03-pedidos-migracion.sql` (§1) con `psql` (`sudo dnf install -y postgresql15`).
6. Clúster RabbitMQ:
   ```bash
   docker compose up -d && docker compose ps       # espera "healthy" en rabbit1 y rabbit2 (~1 min)
   ./cluster-join.sh                                # une rabbit2 y aplica la política ha-all
   ```
7. Los servicios (la primera vez compila: varios minutos):
   ```bash
   docker compose -f docker-compose.yml -f docker-compose.apps.yml up -d --build
   docker compose -f docker-compose.yml -f docker-compose.apps.yml ps
   docker compose -f docker-compose.yml -f docker-compose.apps.yml logs -f ms-pedidos ms-notificaciones ms-documentos
   curl -s localhost:8082/actuator/health && curl -s localhost:8083/actuator/health && curl -s localhost:8084/actuator/health
   ```
   Cada servicio declara sus colas al arrancar. Si `ms-notificaciones`/`ms-documentos` no consumen, revisa que `RABBITMQ_DEFAULT_USER/PASS` coincidan con el broker.
8. Redeploy tras cambiar código: `git pull` con el script del paso 3 y repetir el paso 7 (solo reconstruye lo que cambió).
9. Limpiar las colas viejas (solo si el broker ya las tenía de una versión anterior): en la UI (túnel SSH) → *Queues* → borrar
   `pedidos.notificaciones`, `pedidos.notificaciones.dlq`, `catalogo.stock`, `catalogo.stock.dlq`. Luego, en *Queues*, deben quedar exactamente
   `q.notif.pedido`, `q.notif.asignacion`, `q.ticket.adopcion` y sus tres `.dlq`.
10. Prueba rápida: `http/pedidos360.http` secciones 1–4 con un access token real (crear → asignar → confirmar → ver notificaciones y tickets).

- [ ] Si ms-catalogo/ms-pedidos ya corren en la EC2 con systemd, detenerlos (`sudo systemctl disable --now ms-catalogo ms-pedidos`) antes del paso 7: usan los mismos puertos.

## 5. Variables de entorno reales

Con Docker (recomendado): un solo `.env` en la raíz del repo clonado en la EC2, `chmod 600`. Con systemd: `/etc/pedidos360/<servicio>.env`. **Nunca** al repositorio. Plantillas: `.env.example` (raíz) y `deploy/*.env.example`.

| Variable | Servicios | Valor |
|---|---|---|
| `COGNITO_ISSUER_URI` (o `COGNITO_POOL_ID`) | todos | issuer del User Pool, sin barra final |
| `COGNITO_CLIENT_ID` | todos | App client ID |
| `FRONT_ORIGIN` | todos | URL exacta del front (S3/CloudFront), sin barra final |
| `CATALOGO_DB_URL`, `PEDIDOS_DB_URL`, `NOTIFICACIONES_DB_URL`, `DOCUMENTOS_DB_URL`, `DB_USER`, `DB_PASS` | catalogo, pedidos, notificaciones, documentos | RDS (una base por servicio; el compose las mapea a `DB_URL` de cada app) |
| `NINJA_API_KEY` | catalogo | tu clave de API Ninjas |
| `RABBITMQ_HOST`, `RABBITMQ_PORT`, `RABBITMQ_USER`, `RABBITMQ_PASS` | pedidos, catalogo, notificaciones, documentos, rabbit-admin | broker; en Docker `rabbit1` / usuario del `.env` |
| `RABBITMQ_MGMT_URL` | rabbit-admin | `http://<host>:15672` |
| `RABBIT_ADMIN_GROUP` | rabbit-admin | grupo de Cognito (default `ADMIN`) |
| `RABBITMQ_ERLANG_COOKIE`, `RABBITMQ_DEFAULT_USER`, `RABBITMQ_DEFAULT_PASS` | clúster | generar: `openssl rand -hex 32` (cookie) |
| `CATALOGO_URL` | pedidos | `http://localhost:8081` (en Docker el compose ya fija `http://ms-catalogo:8081`) |
| `APP_BIND_ADDR` | compose | `0.0.0.0` (default) para que el API Gateway llegue a 8081–8084; `127.0.0.1` en local |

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
- [ ] Flujo real: crear pedido → **Asignar** → **Confirmar adopción** desde "Mis pedidos"; notificaciones `PEDIDO_CREADO` y `ANIMAL_ASIGNADO` y el ticket en `GET /api/tickets`.
- [ ] 401 sin token, 401 con token inválido y 403 sin grupo admin (rabbit-admin), con el cuerpo JSON (`http/pedidos360.http`).
- [ ] Failover del clúster: `docker compose stop rabbit1` y las colas siguen visibles en rabbit2.
- [ ] Salida de `./mvnw test` de los 5 servicios y de `npm test`; `git log --oneline` de cada repo.
- [ ] Pestaña *Network* de DevTools mostrando el `Authorization: Bearer` hacia el API Gateway y las respuestas de `/api/notificaciones`.

## 8. Lo que NO se pudo verificar (todo el código lo cubren tests con simulaciones)

| Qué | Por qué no se verificó | Cómo comprobarlo |
|---|---|---|
| Clúster de 2 nodos, `cluster-join.sh`, política HA | Docker no estaba corriendo; solo se validó la sintaxis (`docker compose config`, `bash -n`) | `docker compose up -d && ./cluster-join.sh` |
| Imágenes Docker de los 5 servicios | Nunca se hizo `docker build` | `docker compose -f docker-compose.yml -f docker-compose.apps.yml build` |
| Mensajería real de punta a punta | Los tests usan `Channel`/`RabbitTemplate` simulados; ningún test habló con un broker. Lo más cercano: `ContratoEventosTest` (JSON de pedidos) + `TicketEndToEndTest`/`AsignacionEndToEndTest` (ese JSON genera ticket/notificación) | Seguir los pasos de prueba local del README raíz o la §4 paso 10 |
| `deploy/sql/*.sql` y el CHECK de `estado` | No hay PostgreSQL local; los tests usan H2 (donde el enum es nativo). Que RDS tenga ese CHECK es una inferencia del comportamiento de Hibernate | Ejecutar `03-pedidos-migracion.sql` en una copia de `pedidos_db` y luego `POST .../asignar` |
| `deploy/ec2-clonar.sh` | Solo `bash -n`; no se ejecutó (no hay remotos para 4 de los 7 repos) | §4 paso 3 |
| `RabbitAdminService` contra RabbitMQ real | Tests con `RabbitAdmin` simulado; la detección de exchange existente (declaración pasiva) y el listado vía Management API no se probaron en vivo | Ejecutar los requests de la sección 5/6 de `http/pedidos360.http` |
| Validación con tokens reales de Cognito | Los tests usan JWT simulados; el `JwtDecoder` real nunca descargó claves de Cognito | Usar un access token real contra un servicio local |
| Diagramas Mermaid | No se renderizaron | Abrir `docs/RABBITMQ.md` en GitHub o en un visor de Mermaid |
| Front en el navegador | Solo build + tests | `ng serve` con el API disponible |
| Rutas, CORS y authorizer en API Gateway | No se tocó AWS | Sección 3 |
