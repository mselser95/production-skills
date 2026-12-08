-- Oracle 23ai+: CREATE TABLE IF NOT EXISTS makes the one statement idempotent. VARCHAR2(n CHAR) is length in CHARACTERS (the default is BYTE).
-- The email is stored lower-case by the application; the CHECK enforces it. BOOLEAN is a real SQL type from 23ai.
CREATE TABLE IF NOT EXISTS customers (
  id          NUMBER(19)          GENERATED ALWAYS AS IDENTITY NOT NULL,
  email       VARCHAR2(254 CHAR)  NOT NULL,
  name        VARCHAR2(200 CHAR)  NOT NULL,
  active      BOOLEAN             DEFAULT TRUE NOT NULL,
  created_at  TIMESTAMP(6) WITH TIME ZONE DEFAULT SYSTIMESTAMP NOT NULL,
  CONSTRAINT customers_pk PRIMARY KEY (id),
  CONSTRAINT customers_email_uq UNIQUE (email),
  CONSTRAINT customers_email_lower_chk CHECK (email = LOWER(email))
);
