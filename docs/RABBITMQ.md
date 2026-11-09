# RabbitMQ en Pedidos360: arquitectura de mensajería, clúster de 2 nodos y contenedores

Este documento es la referencia única de la arquitectura asíncrona (servicios, topología, eventos, flujos, ACK/DLQ) y del clúster de **demo** (rabbit1 + rabbit2 en el mismo host con Docker Compose) con los contenedores de los microservicios.

> Estado de verificación: los archivos de compose se validaron con `docker compose config`, y los scripts con `bash -n`.
> **No se levantó el clúster** al escribir esto (el daemon de Docker no estaba corriendo). La primera ejecución real es tuya;
> si algo falla, los síntomas más probables están en [Problemas frecuentes](#problemas-frecuentes).

## Archivos

| Archivo | Para qué |
|---|---|
| `docker-compose.yml` | Solo el clúster RabbitMQ (`rabbit1`, `rabbit2`) |
| `cluster-join.sh` | Une rabbit2 a rabbit1, muestra `cluster_status` y aplica la política HA |
| `rabbitmq/ha-policy.sh` | La política de alta disponibilidad (la llama `cluster-join.sh`) |
| `docker-compose.apps.yml` | Overlay opcional con los 5 microservicios |
| `pedidos360-ms-*/Dockerfile` | Imagen multi-stage de cada microservicio (JDK 17 para compilar, JRE 17 para ejecutar) |
| `.env.example` | Todas las variables, con placeholders. Copiar a `.env` (ignorado por git) |

| Nodo | AMQP | Management UI |
|---|---|---|
| rabbit1 | 5672 | 15672 |
| rabbit2 | 5673 | 15673 |

Los puertos se publican en `127.0.0.1` (`RABBITMQ_BIND_ADDR`). Para exponerlos en otra interfaz, cámbialo en `.env` a propósito.

## Servicios y endpoints

| Servicio | Puerto | Rol en la mensajería | Endpoints |
|---|---|---|---|
| `ms-catalogo` | 8081 | No participa (solo declara los exchanges compartidos) | `GET /api/animales/buscar`, `GET/POST /api/especies` |
| `ms-pedidos` | 8082 | **Productor** de los 3 eventos | `GET /api/pedidos`, `GET /api/pedidos/{id}`, `POST /api/pedidos`, `POST /api/pedidos/{id}/asignar`, `POST /api/pedidos/{id}/confirmar`, `DELETE /api/pedidos/{id}` |
| `ms-notificaciones` | 8083 | Consume `q.notif.pedido` y `q.notif.asignacion` | `GET /api/notificaciones`, `GET /api/notificaciones/no-leidas/count`, `PATCH /api/notificaciones/{id}/leida` |
| `ms-documentos` | 8084 | Consume `q.ticket.adopcion` | `GET /api/tickets`, `GET /api/tickets/{id}` |
| `ms-rabbit-admin` | 8085 | Administra la topología (Management API) | `/api/queues`, `/api/exchanges`, `/api/bindings` |

Seguridad: todos validan el JWT de Cognito (firma, exp, iss, `token_use=access`, `client_id`); solo `/actuator/health` es público.
Las operaciones de lectura piden scope `read`, las de escritura scope `write`; `ms-rabbit-admin` exige además el grupo admin.

## Topología: exchanges, colas, DLQ y bindings

Los nombres viven solo en `application.yml` (bloque `app.rabbit.*`) de cada servicio. Las declaraciones son idempotentes
(varios servicios declaran los mismos exchanges con los mismos argumentos): el **productor y cada consumidor declaran los exchanges**,
y **cada consumidor declara su cola, su DLQ y los bindings**. `ms-pedidos` solo publica y `ms-catalogo` no tiene colas.

```mermaid
flowchart LR
    subgraph PED["ms-pedidos"]
        PUB["EventoPublisher"]
    end

    EX{{"adopciones.pedidos<br/>(topic, durable)"}}
    DLX{{"adopciones.dlx<br/>(direct, durable)"}}

    PUB -->|"pedido.creado"| EX
    PUB -->|"animal.asignado"| EX
    PUB -->|"adopcion.confirmada"| EX

    EX -->|"pedido.creado"| QN["q.notif.pedido"]
    EX -->|"animal.asignado"| QA["q.notif.asignacion"]
    EX -->|"adopcion.confirmada"| QT["q.ticket.adopcion"]

    QN --> NOT["ms-notificaciones<br/>NotificacionesListener"]
    QA --> NOT
    QT --> DOC["ms-documentos<br/>TicketListener"]

    QN -.->|"nack requeue=false"| DLX
    QA -.->|"nack requeue=false"| DLX
    QT -.->|"nack requeue=false"| DLX

    DLX -->|"q.notif.pedido.dlq"| DQN["q.notif.pedido.dlq"]
    DLX -->|"q.notif.asignacion.dlq"| DQA["q.notif.asignacion.dlq"]
    DLX -->|"q.ticket.adopcion.dlq"| DQT["q.ticket.adopcion.dlq"]
```

Línea continua = camino normal; punteada = dead-letter.

### Listado final: exchanges, colas, DLQ y bindings

| Tipo | Nombre | Declarado por | Detalle |
|---|---|---|---|
| Exchange | `adopciones.pedidos` | pedidos, catalogo, notificaciones, documentos | topic, durable |
| Exchange | `adopciones.dlx` | los mismos 4 | direct, durable |
| Cola | `q.notif.pedido` | ms-notificaciones | durable; `x-dead-letter-exchange=adopciones.dlx`, `x-dead-letter-routing-key=q.notif.pedido.dlq` |
| Cola | `q.notif.asignacion` | ms-notificaciones | ídem, key `q.notif.asignacion.dlq` |
| Cola | `q.ticket.adopcion` | ms-documentos | ídem, key `q.ticket.adopcion.dlq` |
| DLQ | `q.notif.pedido.dlq` | ms-notificaciones | durable |
| DLQ | `q.notif.asignacion.dlq` | ms-notificaciones | durable |
| DLQ | `q.ticket.adopcion.dlq` | ms-documentos | durable |

| Binding | Exchange | Routing key | Destino |
|---|---|---|---|
| 1 | `adopciones.pedidos` | `pedido.creado` | `q.notif.pedido` |
| 2 | `adopciones.pedidos` | `animal.asignado` | `q.notif.asignacion` |
| 3 | `adopciones.pedidos` | `adopcion.confirmada` | `q.ticket.adopcion` |
| 4 | `adopciones.dlx` | `q.notif.pedido.dlq` | `q.notif.pedido.dlq` |
| 5 | `adopciones.dlx` | `q.notif.asignacion.dlq` | `q.notif.asignacion.dlq` |
| 6 | `adopciones.dlx` | `q.ticket.adopcion.dlq` | `q.ticket.adopcion.dlq` |

Son exactamente **3 colas de negocio con su DLQ**. El nombre de la DLQ y su routing key es siempre `{cola}` + `app.rabbit.dlq-suffix` (`.dlq`).
`ms-rabbit-admin` marca todo lo anterior como protegido (`app.rabbit.protegidos`): no se puede borrar desde su API.

### Routing keys y eventos

| Routing key | Evento | Lo publica | Cola destino (consumidor) |
|---|---|---|---|
| `pedido.creado` | `PedidoCreadoEvent` | `POST /api/pedidos` | `q.notif.pedido` (ms-notificaciones) |
| `animal.asignado` | `AnimalAsignadoEvent` | `POST /api/pedidos/{id}/asignar` | `q.notif.asignacion` (ms-notificaciones) |
| `adopcion.confirmada` | `AdopcionConfirmadaEvent` | `POST /api/pedidos/{id}/confirmar` | `q.ticket.adopcion` (ms-documentos) |
| `{cola}.dlq` | mensaje rechazado | RabbitMQ (por `x-dead-letter-routing-key`) | `{cola}.dlq` |

### Sobre del evento

No hay un envoltorio genérico: el cuerpo del mensaje es el propio evento en **JSON plano** (`content_type: application/json`, conversor
`JacksonJsonMessageConverter`), publicado al exchange `adopciones.pedidos` con la routing key de la tabla. `ocurridoEn` es ISO-8601 UTC.
`usuarioSub` es siempre el claim `sub` del **dueño del pedido**, nunca un dato del body de la request (si un ADMIN opera el pedido de otro,
el evento lleva el `sub` del dueño). Los tres eventos están fijados por `ContratoEventosTest` (ms-pedidos), y los consumidores tienen copia local del contrato.

```jsonc
// pedido.creado
{ "pedidoId": 1, "especieId": 2, "especieNombre": "Perro", "cantidad": 1, "total": 1000,
  "usuarioSub": "<sub>", "ocurridoEn": "2026-11-09T10:00:00Z" }
// animal.asignado
{ "pedidoId": 1, "especieId": 2, "usuarioSub": "<sub>", "ocurridoEn": "2026-11-09T10:00:00Z" }
// adopcion.confirmada
{ "pedidoId": 1, "especieId": 2, "animalNombre": "Perro", "usuarioSub": "<sub>", "ocurridoEn": "2026-11-09T10:00:00Z" }
```

## Flujo de cada caso de uso

Estados del pedido: `PENDIENTE` → (`/asignar`) → `ASIGNADO` → (`/confirmar`) → `CONFIRMADO`. `CANCELADO` existe pero ninguna operación lo alcanza todavía.
`/asignar` y `/confirmar` exigen scope `write` y que quien llama sea el **dueño del pedido (claim `sub`) o un ADMIN**; si no, 403.
Si el estado no corresponde, 409 con el mensaje en `error` (p. ej. *"No se puede confirmar la adopción del pedido 3: está en estado PENDIENTE (primero hay que asignar el animal)"*).
El evento se publica **después** de guardar en la BD; si RabbitMQ falla se registra en ERROR y la respuesta HTTP no cambia.

1. **Crear adopción (pedido)**
   `POST /api/pedidos` → guarda el `Pedido` (con `creado_por_sub`) → publica `pedido.creado` → `q.notif.pedido` → `ms-notificaciones` guarda una
   `Notificacion` `PEDIDO_CREADO` no leída → el usuario la ve con `GET /api/notificaciones` y el contador del navbar (`/no-leidas/count`).
2. **Asignar animal**
   `POST /api/pedidos/{id}/asignar` (PENDIENTE → ASIGNADO) → publica `animal.asignado` → `q.notif.asignacion` → `ms-notificaciones` guarda `ANIMAL_ASIGNADO`.
3. **Confirmar adopción**
   `POST /api/pedidos/{id}/confirmar` (ASIGNADO → CONFIRMADO) → publica `adopcion.confirmada` (con `animalNombre`) → `q.ticket.adopcion` →
   `ms-documentos` genera el ticket (código único `TCK-AAAAMMDD-XXXXXXXX`, usuario, animal, fecha) en `ticket_adopcion` →
   el usuario lo ve con `GET /api/tickets`. Es idempotente por `adopcion_id`: un mensaje duplicado no crea un segundo ticket.
4. **Administrar la topología** — `ms-rabbit-admin` (`/api/queues`, `/api/exchanges`, `/api/bindings`), solo scope + grupo de Cognito admin.

Compatibilidad: los pedidos creados antes de la columna `creado_por_sub` no la tienen. Su dueño (reconocido por `username`) puede operarlos y la
columna se completa en ese momento; si un ADMIN opera uno de esos pedidos antes, el cambio se guarda pero **no se publica el evento** (no hay `sub` al que dirigirlo) y queda un WARN en el log.

## Manejo de ACK / NACK / DLQ

Los listeners usan `acknowledge-mode: manual`, `prefetch: 10` y leen el JSON a mano (un JSON inválido pasa por esta lógica
en lugar de provocar reintentos infinitos del contenedor). Con el `Channel` y el delivery tag:

```mermaid
flowchart TD
    M["Llega el mensaje"] --> J{"¿JSON válido y completo?<br/>(usuarioSub, ids)"}
    J -- "no" --> D["basicNack requeue=false<br/>→ DLQ + log ERROR (payload y causa)"]
    J -- "sí" --> S["Servicio de dominio"]
    S -- "OK" --> A["basicAck"]
    S -- "PayloadInvalidoException" --> D
    S -- "otro error (p. ej. BD caída)" --> R{"¿ya reentregado?"}
    R -- "no (primera entrega)" --> Q["basicNack requeue=true<br/>(un único reintento)"]
    R -- "sí" --> D
```

| Situación | Acción | Resultado |
|---|---|---|
| Procesado correctamente | `basicAck` | El mensaje sale de la cola |
| Payload inválido (JSON ilegible, `usuarioSub` nulo, id faltante) | `basicNack(requeue=false)` | Va a `{cola}.dlq`; log **ERROR** con cola, payload y causa |
| Error recuperable, primera entrega (`redelivered=false`) | `basicNack(requeue=true)` | Se reintenta una vez |
| Error recuperable, ya reentregado (`redelivered=true`) | `basicNack(requeue=false)` | Va a `{cola}.dlq`; log ERROR |

Notas de operación:

- La entrega es **al menos una vez**. `ms-documentos` es idempotente; `ms-notificaciones` podría duplicar una notificación si el broker
  no recibe el `ack` después de guardar.
- Los mensajes en una DLQ no se reprocesan solos. Se inspeccionan en la Management UI (*Get messages*) y se reenvían a mano
  una vez corregida la causa.
- La publicación en `ms-pedidos` es "mejor esfuerzo": no usa *publisher confirms* ni *outbox*. Si el broker está caído en ese instante, el evento
  se pierde (queda el ERROR en el log) aunque el pedido sí se guardó.
- Los tests que lo verifican: `NotificacionesListenerTest`, `TicketListenerTest` (ack, nack, DLQ y log ERROR), `PedidoEventosTest` y `PedidoAdopcionTest` (publicación), `ContratoEventosTest` + `TicketEndToEndTest` + `AsignacionEndToEndTest` (el JSON de pedidos genera el ticket y la notificación).

## Levantarlo en local

Requisitos: Docker Desktop (o Docker Engine) con Compose v2.

```bash
cp .env.example .env
# Editar .env: RABBITMQ_ERLANG_COOKIE (openssl rand -hex 32), RABBITMQ_DEFAULT_USER y RABBITMQ_DEFAULT_PASS
docker compose up -d
docker compose ps                 # esperar a que ambos digan "healthy" (~1 min)
./cluster-join.sh                 # en Windows: ejecutar desde Git Bash o WSL
```

`cluster-join.sh` espera a que los nodos respondan, ejecuta en rabbit2 `stop_app`, `join_cluster rabbit@rabbit1` y `start_app`,
muestra `cluster_status` y aplica la política HA. Es idempotente: si rabbit2 ya está en el clúster no lo vuelve a unir.
Debes ver `rabbit@rabbit1` y `rabbit@rabbit2` en "Running Nodes".

Management UI: <http://localhost:15672> (usuario y clave de tu `.env`).

### Microservicios (opcional)

```bash
docker compose -f docker-compose.yml -f docker-compose.apps.yml up -d --build
```

Dentro de la red de compose las apps usan `RABBITMQ_HOST=rabbit1`. Cada una necesita una base PostgreSQL alcanzable
(`*_DB_URL` en `.env`; este compose **no** incluye base de datos) y las variables de Cognito.
Ejecutar un microservicio fuera de Docker (`./mvnw spring-boot:run -Dspring-boot.run.profiles=local`) también funciona:
apunta a `localhost:5672` por defecto.

## Alta disponibilidad: qué se aplicó y por qué

La imagen `rabbitmq:3-management` es RabbitMQ **3.13**. Se aplica la política `ha-all` (**mirroring de colas clásicas**,
`ha-mode: all`, `ha-sync-mode: automatic`) sobre todas las colas salvo `amq.*`:

```bash
rabbitmqctl set_policy ha-all "^(?!amq\.).*" '{"ha-mode":"all","ha-sync-mode":"automatic"}' --priority 0 --apply-to queues
```

**Por qué mirroring y no quorum queues:** una quorum queue exige mayoría de réplicas (Raft). Con 2 nodos la mayoría es 2 de 2,
así que si cae un nodo la cola **deja de estar disponible**: no hay alta disponibilidad real. El mirroring sí sobrevive a la
caída de un nodo, que es lo que se muestra en la demo. Contrapartidas:

- El mirroring está **en desuso** en 3.13 y se **elimina en RabbitMQ 4.0**.
- Con 2 nodos una partición de red puede dejar dos "cerebros"; para una demo es aceptable, para producción no.

**Para producción:** 3 nodos o más con **quorum queues**. Pasos:

```bash
rabbitmqctl delete_policy ha-all
rabbitmqctl update_vhost_metadata / --default-queue-type quorum     # 3.13+: toda cola nueva sin x-queue-type es quorum
```

Las colas existentes siguen siendo clásicas: hay que borrarlas (por ejemplo con `ms-rabbit-admin`) y dejar que las apps las
vuelvan a declarar. Las quorum queues no admiten `autoDelete` ni `exclusive`: la opción `autoDelete` de `ms-rabbit-admin` fallaría.
Ninguna cola de los servicios actuales usa esas opciones.

### Probar el failover (demo)

```bash
docker compose stop rabbit1        # las colas pasan a la réplica de rabbit2
# La UI de rabbit2 (http://localhost:15673) sigue mostrando las colas. Las apps deben apuntar a rabbit2 (RABBITMQ_PORT=5673)
docker compose start rabbit1
docker compose exec rabbit2 rabbitmqctl cluster_status
```

Las apps se conectan a un solo host (`RABBITMQ_HOST`); no hay balanceador delante. Para que sigan funcionando tras una caída
hay que cambiar `RABBITMQ_HOST`/`RABBITMQ_PORT` o poner un balanceador/DNS delante. Es una limitación conocida de la demo.

## Levantarlo en una EC2

> Pasos exactos y completos (bases de datos, clonado de los 7 repos, `.env`, arranque): `docs/PENDIENTES_MANUALES.md` §1 y §4. Lo de abajo es el resumen.

Todo es manual y desde la propia instancia; nada de esto lo ejecuta el repositorio contra AWS.

1. **Instancia:** Amazon Linux 2023 (o Ubuntu), al menos 2 GB de RAM (los dos nodos + las apps con ~384 MB cada una).
2. **Security group:** abre solo SSH (22) desde tu IP y, si publicas una app, solo su puerto. **No abras 5672, 5673, 15672, 15673, 4369 ni 25672 a internet**:
   RabbitMQ no debe ser público. Los nodos del demo conviven en el mismo host, así que no necesitan puertos entre instancias.
   Para ver la Management UI usa un túnel SSH: `ssh -L 15672:localhost:15672 ec2-user@<ip>`.
3. **Docker:**
   ```bash
   sudo dnf install -y docker git            # Ubuntu: sudo apt install -y docker.io docker-compose-v2 git
   sudo systemctl enable --now docker
   sudo usermod -aG docker $USER             # cerrar y abrir sesión
   # Compose v2 (si no viene con el paquete): https://docs.docker.com/compose/install/linux/
   ```
4. **Código y secretos:** clona el repo, copia `.env.example` a `.env` y completa los valores **en la instancia**. `chmod 600 .env`.
   No copies `.env` ni claves `.pem` al repositorio. Mantén `RABBITMQ_BIND_ADDR=127.0.0.1`.
5. **Arranque:** igual que en local (`docker compose up -d`, `./cluster-join.sh`, y opcionalmente el overlay de apps).
   `restart: unless-stopped` reinicia los contenedores tras un reinicio de la EC2.
6. **Base de datos:** las apps necesitan PostgreSQL alcanzable (por ejemplo RDS, permitiendo en su security group el acceso desde la EC2).
   Los `deploy/*.service` y `deploy/*.env.example` de cada microservicio son la alternativa sin Docker (systemd).

## Problemas frecuentes

- **`required variable ... is missing a value`:** falta una variable en `.env` (el compose exige cookie, usuario y clave).
- **rabbit2 no se une / `incompatible Erlang cookie`:** la cookie cambió después del primer arranque. Los volúmenes guardan la
  cookie anterior: `docker compose down -v` (borra los datos del demo) y vuelve a empezar.
- **`unable to connect to epmd`/nombre de nodo:** los hostnames deben ser exactamente `rabbit1` y `rabbit2`.
- **Healthcheck tarda:** RabbitMQ necesita ~30-60 s en arrancar; `start_period` ya lo contempla.
- **Las apps no consumen:** revisa `docker compose logs ms-notificaciones` y que `RABBITMQ_DEFAULT_USER/PASS` sean los del broker.
- **Tras `docker compose down -v` se pierden colas y mensajes:** es lo esperado; las apps vuelven a declarar su topología al arrancar,
  y `cluster-join.sh` debe ejecutarse de nuevo.
