# Kafka en Pedidos360

Kafka **complementa** a RabbitMQ, no lo reemplaza. RabbitMQ sigue ejecutando *tareas* (crear una notificación, emitir un
ticket): cada mensaje se consume una vez y desaparece. Kafka guarda el *registro de lo que pasó*: varios consumidores lo
leen a su ritmo, se puede releer y se analiza en tiempo real.

## 1. Arquitectura

```mermaid
flowchart LR
  F[Angular] -->|JWT| GW[API Gateway]
  GW --> P[ms-pedidos]
  GW --> A[ms-analitica]
  P -->|tareas| R[(RabbitMQ)]
  P -->|eventos y estado| K
  subgraph K[Clúster Kafka]
    E[[adopciones.eventos]]
    S[[adopciones.estado]]
    D[[adopciones.eventos.errores]]
  end
  E -->|analitica-metricas| A
  S -->|analitica-estado| A
  A -->|mensajes fallidos| D
  D -->|analitica-errores| A
  AD[ms-kafka-admin] --> K
  UI[Kafka UI] --> K
```

| Pieza | Cantidad | Rol |
|---|---|---|
| Zookeeper | 3 | Guarda los metadatos del clúster (brokers vivos, líderes, configuración) y participa en la elección del controlador. Con 3 nodos hay mayoría aunque caiga 1. |
| Broker | 3 | Almacena las particiones y atiende productores y consumidores. Cada partición tiene 1 líder y 2 seguidores. |
| Kafka UI | 1 | Vista y administración web (puerto 8090). |

Versión: Confluent 7.8 (Kafka 3.8). Kafka 4 eliminó Zookeeper, por eso no se usa `latest`.

### Tolerancia a fallos

`replication.factor=3` + `min.insync.replicas=2` + `acks=all`: una escritura se confirma cuando al menos 2 réplicas la
tienen. Si cae **1 broker**, se elige otro líder y se sigue produciendo y consumiendo (probado en local). Si caen 2, el
productor recibe error en vez de aceptar datos que podrían perderse: se prioriza consistencia.

Límite real del despliegue en la nube: los 6 nodos corren en **una sola EC2**, así que se tolera la caída de un
contenedor, no la de la máquina. En producción irían en 3 zonas de disponibilidad.

## 2. Tópicos

| Tópico | Particiones / réplicas | Limpieza | Por qué |
|---|---|---|---|
| `adopciones.eventos` | 3 / 3 | `delete`, 7 días | Historial: importa cada hecho y su orden. Pasados 7 días deja de ser útil para la analítica en vivo. |
| `adopciones.estado` | 3 / 3 | `compact` | Estado actual: solo importa el último valor de cada pedido. La compactación conserva ese valor sin límite de tiempo. |
| `adopciones.eventos.errores` | 3 / 3 | `delete`, 14 días | Mensajes no procesables, con la causa en las cabeceras, para revisarlos. |

- **Clave = `pedidoId`**: todos los mensajes de un pedido van a la misma partición, así que conservan el orden
  (creado → asignado → confirmado).
- **3 particiones**: hasta 3 consumidores de un grupo trabajan en paralelo. Un cuarto quedaría ocioso.
- Las particiones se pueden aumentar, nunca reducir; al aumentarlas cambia el reparto de claves.

## 3. Eventos, campo por campo

`adopciones.eventos` (`AdopcionEvento`):

| Campo | Para qué |
|---|---|
| `eventoId` | UUID único. El consumidor descarta duplicados (Kafka entrega *al menos una vez*). |
| `version` | Versión del esquema, para evolucionarlo sin romper consumidores. |
| `tipo` | `PEDIDO_CREADO`, `ANIMAL_ASIGNADO`, `ADOPCION_CONFIRMADA`, `PEDIDO_ELIMINADO`. |
| `pedidoId` | Entidad afectada y clave de partición. |
| `especieId`, `especieNombre` | Qué animal; el nombre evita consultar ms-catalogo. |
| `cantidad`, `total` | Métricas de demanda y montos. |
| `usuarioSub` | Quién; identificador estable de Cognito, sin datos personales legibles. |
| `ocurridoEn` | Momento del hecho; permite medir la latencia hasta su procesamiento. |

`adopciones.estado` (`EstadoPedidoEvento`): `pedidoId`, `estado`, `especieId`, `especieNombre`, `cantidad`, `total`,
`actualizadoEn`. Al eliminar un pedido se envía valor `null` (*tombstone*) y la compactación borra la clave.

Ejemplo:

```json
{"eventoId":"6f1c…","version":1,"tipo":"PEDIDO_CREADO","pedidoId":12,"especieId":1,"especieNombre":"Perro",
 "cantidad":2,"total":2000,"usuarioSub":"b4a8…","ocurridoEn":"2026-12-01T18:25:57Z"}
```

## 4. Productor (ms-pedidos)

Tras guardar en la base de datos, `PedidoController` llama a `AdopcionStreamPublisher`. Configuración: `acks=all`,
`enable.idempotence=true` (los reintentos no duplican ni desordenan), `retries=5`, `compression.type=lz4`,
`linger.ms=10`, clave `String`, valor JSON (`JacksonJsonSerializer`). El envío va en un hilo aparte: si Kafka está caído,
la petición HTTP responde igual y queda un log. Se activa con `KAFKA_ENABLED=true`.

Limitación conocida: es entrega de *mejor esfuerzo*. Si Kafka no está disponible más de 30 s, ese evento se pierde; la
solución sería un patrón *outbox*.

## 5. Consumidores (ms-analitica)

| Grupo | Lee | Comportamiento | Caso de uso |
|---|---|---|---|
| `analitica-metricas` | eventos | 3 hilos, uno por partición; retoma desde su offset | Actividad en vivo: demanda por tipo, latencia |
| `analitica-estado` | estado | Al arrancar relee desde el inicio | Foto actual: pedidos por estado, especies, montos |
| `analitica-errores` | errores | Lee como texto | Supervisión de fallos |

Cada grupo tiene sus propios offsets: los tres leen de forma independiente. Dentro de un grupo, las particiones se
reparten (`CooperativeStickyAssignor`); si un consumidor cae, las suyas pasan a otro. `enable.auto.commit=false` y
`ack-mode=record`: el offset se confirma después de procesar.

### Manejo de errores

| Situación | Qué pasa |
|---|---|
| JSON ilegible | `ErrorHandlingDeserializer` lo convierte en error; sin reintentos, va a `adopciones.eventos.errores` |
| Faltan campos o son inválidos | `PayloadInvalidoException`; sin reintentos, va al tópico de errores |
| Fallo transitorio | 3 reintentos (1 s, 2 s, 4 s) y luego al tópico de errores |

En todos los casos se registra el log y la partición sigue avanzando.

## 6. Administración (ms-kafka-admin, puerto 8087)

Tópicos (listar, describir, crear, modificar particiones y configuración, eliminar) y consumer groups (listar, describir
con lag, reiniciar offsets, eliminar). Ver `http/pedidos360.http` y el README del servicio. Solo grupo `ADMIN`; no se
publica en el API Gateway.

## 7. Supervisión: offsets y lag

- **Offset**: posición de un mensaje dentro de una partición.
- **Offset confirmado**: hasta dónde procesó un grupo.
- **Lag** = último offset del tópico − offset confirmado. Lag 0: al día. Lag que crece: el consumidor no da abasto o está
  caído.

Se ve en Kafka UI → *Consumers*, en `GET /api/kafka/groups/{grupo}` o por CLI:

```bash
docker compose -f docker-compose.kafka.yml exec kafka1 \
  kafka-consumer-groups --bootstrap-server kafka1:29092 --describe --all-groups
```

## 8. Ejecutar

```bash
cp .env.example .env    # completar
docker compose -f docker-compose.kafka.yml up -d                                    # solo la plataforma
docker compose -f docker-compose.kafka.yml -f docker-compose.kafka-apps.yml up -d --build   # con los servicios
```

Memoria aproximada: 3 GB para Kafka y 0,8 GB para los dos servicios. En la nube se usa una EC2 `t3.large`.

Despliegue actual: EC2 `kafka-pedidos360` (`t3.large`) con el repo raíz en `/opt/pedidos360`; acceso por AWS Systems Manager (Session Manager). Actualizar:
`cd /opt/pedidos360 && sudo git pull && sudo docker compose -f docker-compose.kafka.yml -f docker-compose.kafka-apps.yml up -d --build`.

En la EC2 de Kafka: `KAFKA_EXTERNAL_HOST` = IP privada, `KAFKA_BIND_ADDR=0.0.0.0`, y el Security Group abre 9092-9094
**solo** desde el Security Group de la EC2 de las apps. Kafka no tiene TLS ni autenticación en este proyecto: nunca se
expone a internet.

## 9. Guion de demostración (5 a 10 minutos)

1. **Contexto** (30 s): RabbitMQ hace tareas; Kafka registra lo que pasó y alimenta la analítica.
2. **Arquitectura** (1 min): diagrama de la sección 1; `docker compose ... ps` en la EC2: 3 Zookeeper, 3 brokers, Kafka UI.
3. **Tópicos** (1 min): en Kafka UI → *Topics*: 3 particiones, 3 réplicas; comparar `delete` con `compact`.
4. **Flujo en vivo** (2 min): abrir la página *Analítica* y, en otra pestaña, crear → asignar → confirmar un pedido.
   Mostrar el evento llegando con su partición y offset. En Kafka UI → *Messages*, ver la clave `pedidoId`.
5. **Lag** (2 min): `docker compose ... stop ms-analitica`; crear 3 pedidos; Kafka UI → *Consumers* →
   `analitica-metricas` muestra lag; `start ms-analitica` y el lag vuelve a 0.
6. **Errores** (1 min): Kafka UI → `adopciones.eventos` → *Produce message* con el texto `esto no es json`. Aparece en
   *Mensajes con error* y el consumo continúa.
7. **Tolerancia a fallos** (1 min): `docker compose ... stop kafka2`; el ISR queda en 2, crear un pedido sigue
   funcionando; `start kafka2`.

### Preguntas probables

| Pregunta | Respuesta corta |
|---|---|
| ¿Por qué Kafka si ya hay RabbitMQ? | Rabbit reparte tareas y borra el mensaje al confirmarlo. Kafka conserva el historial: varios grupos lo leen y se puede releer. |
| ¿Por qué 3 particiones? | Paralelismo de hasta 3 consumidores por grupo, suficiente para el volumen. |
| ¿Por qué 3 réplicas y `min.insync.replicas=2`? | Tolera 1 broker caído sin perder datos ni dejar de escribir. |
| ¿Qué pasa si caen 2 brokers? | Las escrituras con `acks=all` fallan (no hay 2 réplicas en sincronía). La app sigue respondiendo y registra el error. |
| ¿Qué pasa si hay más consumidores que particiones? | Los sobrantes quedan ociosos, como reserva. |
| ¿Qué garantiza el orden? | Solo dentro de una partición; por eso la clave es `pedidoId`. |
| ¿`delete` o `compact`? | `delete` borra por antigüedad; `compact` conserva el último valor por clave. |
| ¿Puede procesarse dos veces un mensaje? | Sí (al menos una vez). Se descartan duplicados por `eventoId` y el estado es idempotente. |
| ¿Para qué sirve reiniciar offsets? | Reprocesar el historial, por ejemplo tras corregir un error del consumidor. |
