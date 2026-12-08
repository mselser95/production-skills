CREATE TABLE fresh (id BIGINT PRIMARY KEY, a INT) ENGINE=InnoDB;
ALTER TABLE fresh ADD COLUMN b INT NOT NULL;
CREATE INDEX idx_fresh_a ON fresh (a);
INSERT INTO fresh (id, a, b) VALUES (1, 1, 1);
UPDATE fresh SET a = 2;
