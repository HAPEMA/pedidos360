# Pedidos360 (DSY1107, DuocUC)

Plataforma de adopción de animales: Angular + Cognito (OAuth2/OIDC) + API Gateway con Cognito Authorizer + microservicios Spring Boot
en EC2, con tareas asíncronas sobre RabbitMQ y streaming de eventos sobre Kafka. Los datos de animales vienen de API Ninjas.

Esta carpeta agrupa **repositorios git independientes** (cada uno con su propio README y su `mvnw`/`npm`) más la infraestructura común:

| Carpeta | Qué es | Puerto |
|---|---|---|
| `pedidos360-front` | Angular 22: búsqueda, tienda, pedidos, notificaciones, administración | 4200 |
| `pedidos360-ms-catalogo` | Catálogo de especies + BFF de API Ninjas | 8081 |
| `pedidos360-ms-pedidos` | Pedidos; publica `pedido.creado` | 8082 |
| `pedidos360-ms-notificaciones` | Consume eventos y sirve las notificaciones del usuario | 8083 |
| `pedidos360-ms-documentos` | Consume `adopcion.confirmada` y genera tickets | 8084 |
| `pedidos360-ms-rabbit-admin` | Administra colas, exchanges y bindings por HTTP (solo ADMIN) | 8085 |
| `pedidos360-ms-analitica` | Consume Kafka: analítica en tiempo real (solo ADMIN) | 8086 |
| `pedidos360-ms-kafka-admin` | Administra tópicos, configuraciones y consumer groups (solo ADMIN) | 8087 |
| `docker-compose.kafka.yml`, `docker-compose.kafka-apps.yml` | 3 Zookeeper, 3 brokers, Kafka UI y overlay de apps | 9092-9094 / 8090 |
| `docs/KAFKA.md` | Tópicos, eventos, consumer groups, administración, despliegue y guion de demo | |
| `docker-compose.yml`, `docker-compose.apps.yml`, `cluster-join.sh` | Clúster RabbitMQ de 2 nodos y overlay de apps | 5672 / 15672 |
| `docs/RABBITMQ.md` | Topología, flujos, ACK/NACK/DLQ, alta disponibilidad y EC2 | |
| `http/pedidos360.http` | Colección de requests (válidos e inválidos) para VS Code / IntelliJ | |
| `CLAUDE.md` | Contexto y reglas del proyecto | |

## Requisitos
JDK 17+, Node 20+ con npm, y Docker (solo para RabbitMQ y los contenedores). Maven no se instala: cada servicio trae `mvnw`.

## Compilar y probar todo
```bash
for s in catalogo pedidos notificaciones documentos rabbit-admin analitica kafka-admin; do (cd pedidos360-ms-$s && ./mvnw test && ./mvnw -q -DskipTests package); done
(cd pedidos360-front && npm ci && npm run build && npm test -- --watch=false)
```

## Ejecutar en local
1. RabbitMQ: `cp .env.example .env` (completar), `docker compose up -d` y `./cluster-join.sh` (ver [`docs/RABBITMQ.md`](docs/RABBITMQ.md)).
   Para desarrollo basta un solo nodo en `localhost:5672`.
2. Cada microservicio: `./mvnw spring-boot:run -Dspring-boot.run.profiles=local` (H2 en memoria; variables en su README).
   Kafka: `docker compose -f docker-compose.kafka.yml up -d` (Kafka UI en http://localhost:8090) y `KAFKA_ENABLED=true` en ms-pedidos.
3. Front: `npm start` en `pedidos360-front`.
4. Prueba manual: abre `http/pedidos360.http` y pega un access token de Cognito.

## Seguridad y secretos
Todos los servicios validan el JWT de Cognito (`COGNITO_ISSUER_URI`, `COGNITO_CLIENT_ID`); solo `/actuator/health` es público.
Secretos y hosts van por variables de entorno; los `.env` y `.pem` están en `.gitignore` y los `*.env.example` solo traen placeholders.
