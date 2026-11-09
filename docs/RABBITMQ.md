# RabbitMQ en Pedidos360: clúster de 2 nodos y contenedores

Clúster de **demo** (rabbit1 + rabbit2 en el mismo host con Docker Compose) y contenedores de los microservicios.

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

## Topología: exchanges, colas, DLQ y bindings

Todos los nombres viven en `application.yml` (bloque `app.rabbit.*`) de cada servicio; ningún controlador ni servicio declara colas,
solo el `RabbitConfig` de cada uno. Las declaraciones son idempotentes (varios servicios declaran los mismos exchanges con los mismos argumentos).

```mermaid
flowchart LR
    subgraph PED["ms-pedidos"]
        PUB["EventoPublisher"]
    end

    EX{{"adopciones.pedidos<br/>(topic, durable)"}}
    DLX{{"adopciones.dlx<br/>(direct, durable)"}}

    PUB -->|"pedido.creado<br/>(activo)"| EX
    PUB -.->|"animal.asignado<br/>(sin productor aún)"| EX
    PUB -.->|"adopcion.confirmada<br/>(sin productor aún)"| EX

    EX -->|"pedido.creado"| QN["q.notif.pedido"]
    EX -->|"animal.asignado"| QA["q.notif.asignacion"]
    EX -->|"adopcion.confirmada"| QT["q.ticket.adopcion"]
    EX -->|"pedido.creado"| QX1["pedidos.notificaciones<br/>⚠ sin consumidor"]
    EX -->|"pedido.creado"| QX2["catalogo.stock<br/>⚠ sin consumidor"]

    QN --> NOT["ms-notificaciones<br/>NotificacionesListener"]
    QA --> NOT
    QT --> DOC["ms-documentos<br/>TicketListener"]

    QN -.->|"nack requeue=false"| DLX
    QA -.->|"nack requeue=false"| DLX
    QT -.->|"nack requeue=false"| DLX
    QX1 -.-> DLX
    QX2 -.-> DLX

    DLX -->|"q.notif.pedido.dlq"| DQN["q.notif.pedido.dlq"]
    DLX -->|"q.notif.asignacion.dlq"| DQA["q.notif.asignacion.dlq"]
    DLX -->|"q.ticket.adopcion.dlq"| DQT["q.ticket.adopcion.dlq"]
    DLX -->|"pedidos.notificaciones.dlq"| DQX1["pedidos.notificaciones.dlq"]
    DLX -->|"catalogo.stock.dlq"| DQX2["catalogo.stock.dlq"]
```

Línea continua = implementado y activo. Línea punteada = existe la topología pero aún no hay productor (el evento está definido en
`ms-pedidos`, falta la operación que lo dispare) o es el camino de dead-letter.

### Colas y exchanges

| Elemento | Tipo | Declarado por | Binding | Dead-letter |
|---|---|---|---|---|
| `adopciones.pedidos` | exchange topic, durable | ms-pedidos, ms-catalogo, ms-notificaciones, ms-documentos | — | — |
| `adopciones.dlx` | exchange direct, durable | los mismos 4 | — | — |
| `q.notif.pedido` | cola durable | ms-notificaciones | `pedido.creado` | DLX `adopciones.dlx`, key `q.notif.pedido.dlq` |
| `q.notif.asignacion` | cola durable | ms-notificaciones | `animal.asignado` | key `q.notif.asignacion.dlq` |
| `q.ticket.adopcion` | cola durable | ms-documentos | `adopcion.confirmada` | key `q.ticket.adopcion.dlq` |
| `pedidos.notificaciones` ⚠ | cola durable | ms-pedidos | `pedido.creado` | key `pedidos.notificaciones.dlq` |
| `catalogo.stock` ⚠ | cola durable | ms-catalogo | `pedido.creado` | key `catalogo.stock.dlq` |
| `{cola}.dlq` | cola durable | el mismo servicio de la cola | `{cola}.dlq` en `adopciones.dlx` | — |

> ⚠ **`pedidos.notificaciones` y `catalogo.stock` no tienen consumidor.** Se declararon al configurar RabbitMQ con casos de uso
> supuestos que nunca se implementaron y fueron reemplazados por `q.notif.pedido`. Mientras existan, cada `pedido.creado` deja un
> mensaje en ambas y **crecen sin límite**. Recomendación: quitarlas de `RabbitConfig`/`application.yml` de `ms-pedidos` y `ms-catalogo`
> y borrar las colas con `ms-rabbit-admin` (están marcadas como protegidas en `app.rabbit.protegidos`; hay que quitarlas de esa lista primero).

### Routing keys

| Routing key | Evento | Publica | Cola destino (consumidor) | Estado |
|---|---|---|---|---|
| `pedido.creado` | `PedidoCreadoEvent` | `PedidoController.crear` (tras guardar el pedido) | `q.notif.pedido` (ms-notificaciones) | **Activo** |
| `animal.asignado` | `AnimalAsignadoEvent` | *(sin punto de publicación: no existe la operación de asignar)* | `q.notif.asignacion` (ms-notificaciones) | Pendiente de productor |
| `adopcion.confirmada` | `AdopcionConfirmadaEvent` | *(sin punto de publicación: no existe la operación de confirmar)* | `q.ticket.adopcion` (ms-documentos) | Pendiente de productor |
| `{cola}.dlq` | mensaje rechazado | RabbitMQ (por `x-dead-letter-routing-key`) | `{cola}.dlq` | Activo |

El nombre de la DLQ y su routing key es siempre `{cola}` + `app.rabbit.dlq-suffix` (`.dlq`).

## Flujo de cada caso de uso

Todos los eventos llevan `usuarioSub`: el claim `sub` del JWT del usuario que origina la acción, nunca un dato del body.

1. **Crear adopción (pedido)** — *implementado de punta a punta.*
   `POST /api/pedidos` → `ms-pedidos` guarda el `Pedido` (transacción confirmada) → `EventoPublisher` publica `pedido.creado`
   (si Rabbit falla se registra en ERROR y la respuesta 201 no cambia) → `q.notif.pedido` → `ms-notificaciones` guarda una
   `Notificacion` `PEDIDO_CREADO` no leída → el usuario la ve con `GET /api/notificaciones` y el contador del navbar (`/no-leidas/count`).
2. **Asignar animal** — *consumidor listo, falta productor.*
   Cuando exista la operación, `ms-pedidos` publicará `animal.asignado` → `q.notif.asignacion` → `ms-notificaciones` guarda
   `ANIMAL_ASIGNADO`. Mientras tanto se puede probar publicando el evento a mano (ver `http/pedidos360.http`).
3. **Confirmar adopción** — *consumidor listo, falta productor.*
   Cuando exista la operación, `ms-pedidos` publicará `adopcion.confirmada` (con `animalNombre`) → `q.ticket.adopcion` →
   `ms-documentos` genera el ticket (código único `TCK-AAAAMMDD-XXXXXXXX`, usuario, animal, fecha) en `ticket_adopcion` →
   el usuario lo ve con `GET /api/tickets`. Es idempotente por `adopcion_id`: un mensaje duplicado no crea un segundo ticket.
4. **Administrar la topología** — `ms-rabbit-admin` (`/api/queues`, `/api/exchanges`, `/api/bindings`), solo scope + grupo de Cognito admin.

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
- Los tests que lo verifican: `NotificacionesListenerTest`, `TicketListenerTest` (ack, nack, DLQ y log ERROR) y `PedidoEventosTest` (publicación).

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
