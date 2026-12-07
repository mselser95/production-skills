SET XACT_ABORT ON;
-- Clustered key decision: the surrogate bigint IDENTITY is the clustered primary key (narrow, ever-increasing, unique); email is a unique NONCLUSTERED key.
CREATE TABLE app.customers (
  customer_id bigint IDENTITY(1,1) NOT NULL,
  email nvarchar(254) NOT NULL,
  created_at datetime2(3) NOT NULL CONSTRAINT df_customers_created DEFAULT SYSUTCDATETIME(),
  CONSTRAINT pk_customers PRIMARY KEY CLUSTERED (customer_id),
  CONSTRAINT uq_customers_email UNIQUE NONCLUSTERED (email)
);
