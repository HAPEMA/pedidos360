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
