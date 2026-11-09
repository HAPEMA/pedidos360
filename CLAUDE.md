# Pedidos360 (DSY1107, DuocUC)

Plataforma de adopción de animales (nació como tienda de pedidos). Encargo actual: incorporar **RabbitMQ**
(colas, exchanges, DLQ) para tareas asíncronas **sin romper la lógica existente**.

## Estructura

La carpeta raíz **no es un repositorio git**: contiene 3 repos independientes (rama `master`, remoto `origin`).

| Carpeta | Qué es | Stack |
|---|---|---|
| `pedidos360-ms-catalogo/` | Catálogo de especies + BFF de API Ninjas (puerto 8081) | Spring Boot 4.1.1, Java 17 |
| `pedidos360-ms-pedidos/` | Pedidos; llama a catalogo con token relay (puerto 8082) | Spring Boot 4.1.1, Java 17 |
| `pedidos360-front/` | SPA | Angular 22, aws-amplify 6, vitest |

- Java objetivo 17 (`java.version`); JDK local 22. `mvn` **no** está en el PATH: usar `./mvnw`.
- Paquetes: `cl.duoc.catalogo`, `cl.duoc.pedidos`. Config en `application.properties` + `application-local.properties` (H2).
- Datos: PostgreSQL (RDS) en prod, H2 en memoria con perfil `local`. `ddl-auto=update` (sin Flyway/Liquibase).

### Entidades / tablas
- `Especie` → `especie` (+ `especie_ubicacion` por `@ElementCollection`): nombreApi (único), nombreEs, nombreCientifico, habitat, dieta, velocidadMaxima, esperanzaVida, precio, stock.
- `Pedido` → `pedido`: especieId, especieNombre, cantidad, precioUnitario, total, estado (`PENDIENTE|ASIGNADO|CONFIRMADO|CANCELADO`, STRING), creadoPor (claim `username`), creadoPorSub (claim `sub`, nullable en pedidos viejos), creadoEn.
- Los dos servicios tienen BD separada (`catalogo_db`, `pedidos_db`); no hay FK entre ellas.

### Endpoints actuales (no tocar)
- catalogo: `GET /api/animales/buscar?nombre=`, `GET /api/especies`, `GET /api/especies/{id}`, `POST /api/especies` (scope write + rol ADMIN).
- pedidos: `GET /api/pedidos`, `GET /api/pedidos/{id}`, `POST /api/pedidos`, `DELETE /api/pedidos/{id}` (scope write + ADMIN).
- pedidos (añadidos): `POST /api/pedidos/{id}/asignar` (PENDIENTE→ASIGNADO) y `/confirmar` (ASIGNADO→CONFIRMADO); scope write + dueño (`sub`) o ADMIN; 409 si el estado no corresponde; publican `animal.asignado` / `adopcion.confirmada` tras guardar.
- Ambos: `/actuator/health` público; todo lo demás `denyAll`.

### Seguridad / JWT (defense in depth)
API Gateway valida con Cognito Authorizer **y** cada Spring Boot revalida como OAuth2 Resource Server
(`SecurityConfig` en pedidos, `SeguridadConfig` en catalogo): `NimbusJwtDecoder.withJwkSetUri(issuer + /.well-known/jwks.json)`,
validadores = firma/exp/iss + `token_use == access` + `client_id == app client`. Authorities: `scope` → `SCOPE_*`
(`pedidos360-api/read|write`), `cognito:groups` → `ROLE_*`. Principal = claim `username`. CORS de origen exacto, CSRF off (stateless).

### Front
Rutas lazy con `authGuard`/`adminGuard`; `authInterceptor` agrega el Bearer solo a `environment.apiUrl`.
Cognito vía Amplify (Managed Login).

## Reglas fijas (no negociables)

1. **Solo agregar.** No cambiar endpoints, contratos ni lógica existentes.
2. **Nada de credenciales, tokens, `.pem` ni llaves de AWS en el repo.** Secretos y hosts por variables de entorno;
   `.env.example` sin valores reales (usar placeholders).
3. **Prohibido `git push` y ejecutar comandos contra AWS.** Solo cambios locales.
4. **Commits locales pequeños**, uno por bloque, con mensaje claro. Se hacen dentro de cada repo (`pedidos360-ms-*`, `pedidos360-front`), no en la raíz.
5. **Nombres de colas, exchanges y routing keys** viven solo en la configuración bajo `app.rabbit.*`. Cero strings sueltos en el código (usar `@ConfigurationProperties`).
6. **Compilar y probar cada bloque** antes de pasar al siguiente (`./mvnw -q -DskipTests package` y `./mvnw test`; front: `npm run build`).
7. **Si falta un dato del usuario** (esquema de BD, issuer de Cognito, etc.): dejar un `TODO` claro y seguir.

## Comandos
- Backend (en cada ms): `./mvnw -q -DskipTests package` · `./mvnw test` · `./mvnw spring-boot:run -Dspring-boot.run.profiles=local`
- Front: `npm run build` · `npm test` · `npm start`

## Estado base verificado (antes de cualquier cambio)
- `./mvnw -q -DskipTests package` en catalogo y pedidos: **OK, sin errores**.
- `npm run build` en front: **OK, sin errores ni warnings**.
- Los tres repos git estaban limpios.

## Pendientes / TODO conocidos
- TODO: la regla pide `application.yml`, pero hoy la config es `application.properties`. Decidir: agregar `application.yml`
  solo con el bloque `app.rabbit.*` (Spring carga ambos) o migrar. Hasta que el usuario decida, usar `application.yml` solo para `app.rabbit.*`.
- TODO: `application-local.properties` (defaults de Cognito) y `environment*.ts` del front aún contienen el User Pool ID / Client ID / id de API Gateway reales
  (son configuración funcional, no solo ejemplo). README y `*.env.example` ya usan placeholders. Pedir permiso antes de tocar lo funcional.
- TODO: ejecutar `deploy/sql/03-pedidos-migracion.sql` en RDS antes de desplegar el ms-pedidos nuevo (CHECK de `estado` + columna `creado_por_sub`).

## Seguridad JWT en todos los servicios (añadido)
- 5 servicios Spring Boot: `ms-catalogo`, `ms-pedidos`, `ms-notificaciones` (8083), `ms-documentos` (8084), `ms-rabbit-admin` (8085).
- Todos validan el JWT como resource server (firma, exp, iss, `token_use=access`, `client_id`). Issuer: `COGNITO_ISSUER_URI`
  (o `COGNITO_POOL_ID` como alternativa). Solo `/actuator/health` es público (más el preflight CORS `OPTIONS`); todo lo demás `denyAll`/autenticado.
- `UsuarioActual.sub()` (paquete `security` de notificaciones y documentos) lee el claim `sub`; es la única fuente de identidad por usuario.
- `ms-rabbit-admin`: scope + grupo de Cognito `app.security.admin-group` (`RABBIT_ADMIN_GROUP`, por defecto `ADMIN`).
- TODO: probar con un token real de Cognito (hoy los tests usan JWT simulado de Spring Security Test). No ejecutar contra AWS sin permiso.

## Calidad y documentación (añadido)
- `docs/RABBITMQ.md`: diagramas Mermaid de la topología, tabla de routing keys, flujos y manejo de ACK/NACK/DLQ.
- `http/pedidos360.http`: requests de todos los endpoints (válidos e inválidos) y eventos simulados vía la API de RabbitMQ.
- Cada repo tiene README con cómo compilar y ejecutar. Tests: `./mvnw test` en cada servicio y `npm test -- --watch=false` en el front.
- Topología final: exchanges `adopciones.pedidos` (topic) y `adopciones.dlx` (direct); 3 colas de negocio (`q.notif.pedido`, `q.notif.asignacion`, `q.ticket.adopcion`) cada una con su DLQ `{cola}.dlq`. Detalle en `docs/RABBITMQ.md` (único documento de arquitectura).
- Despliegue en EC2: `docker-compose.apps.yml`, `deploy/ec2-clonar.sh`, `deploy/sql/*.sql` y los pasos en `docs/PENDIENTES_MANUALES.md`.
