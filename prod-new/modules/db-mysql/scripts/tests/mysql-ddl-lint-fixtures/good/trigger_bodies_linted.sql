DELIMITER //
-- ddl-lint: allow DEFINER-OBJECT the touch trigger only stamps the row it fires on
CREATE TRIGGER trg_touch BEFORE UPDATE ON items FOR EACH ROW SET NEW.updated_at = NOW()//
-- ddl-lint: allow DEFINER-OBJECT the audit trigger writes one row per insert
CREATE TRIGGER trg_audit AFTER INSERT ON items FOR EACH ROW FOLLOWS trg_touch BEGIN INSERT INTO items_audit (item_id) VALUES (NEW.id); END//
DELIMITER ;
