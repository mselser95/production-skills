CREATE TABLE IF NOT EXISTS invoices (
    id      text   PRIMARY KEY,
    amount  text   NOT NULL,
    status  text   NOT NULL,
    version bigint NOT NULL DEFAULT 0
);
