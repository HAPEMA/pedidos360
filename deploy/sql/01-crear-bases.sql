-- PostgreSQL (RDS). Ejecutar UNA vez como el usuario administrador, conectado a la base "postgres":
--   psql "host=<RDS_HOST> user=<DB_USER> dbname=postgres" -f deploy/sql/01-crear-bases.sql
-- Hibernate (ddl-auto=update) crea las TABLAS al arrancar cada servicio, pero NO crea las bases.
-- catalogo_db y pedidos_db ya existen; se omiten.
-- (CREATE DATABASE no admite IF NOT EXISTS: si ya existe, el error es inofensivo.)
CREATE DATABASE notificaciones_db;
CREATE DATABASE documentos_db;
