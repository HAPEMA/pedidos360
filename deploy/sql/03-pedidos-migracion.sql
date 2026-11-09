-- OBLIGATORIO una vez en pedidos_db (RDS) ANTES de desplegar el ms-pedidos nuevo, si la tabla "pedido" ya existe.
--   psql "host=<RDS_HOST> user=<DB_USER> dbname=pedidos_db" -f deploy/sql/03-pedidos-migracion.sql
-- Es idempotente. Motivo: ddl-auto=update agrega columnas nuevas pero NO modifica los CHECK existentes, y Hibernate
-- crea para el enum "estado" un CHECK que solo admite PENDIENTE/CONFIRMADO/CANCELADO; sin esto, POST .../asignar
-- fallaría con "violates check constraint" al guardar el estado ASIGNADO.

-- 1) Columna nueva: sub (UUID de Cognito) del dueño del pedido. Nullable: los pedidos viejos no la tienen.
ALTER TABLE pedido ADD COLUMN IF NOT EXISTS creado_por_sub VARCHAR(64);

-- 2) Quita cualquier CHECK existente sobre "estado" (sea cual sea su nombre) y crea el nuevo con ASIGNADO.
DO $$
DECLARE c record;
BEGIN
    FOR c IN
        SELECT conname FROM pg_constraint
        WHERE conrelid = 'pedido'::regclass AND contype = 'c' AND pg_get_constraintdef(oid) ILIKE '%estado%'
    LOOP
        EXECUTE format('ALTER TABLE pedido DROP CONSTRAINT %I', c.conname);
    END LOOP;
END $$;

ALTER TABLE pedido ADD CONSTRAINT pedido_estado_check
    CHECK (estado IN ('PENDIENTE', 'ASIGNADO', 'CONFIRMADO', 'CANCELADO'));
