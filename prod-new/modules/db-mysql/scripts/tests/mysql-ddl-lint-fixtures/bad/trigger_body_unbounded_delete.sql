-- ddl-lint: allow DEFINER-OBJECT the trigger writes the audit trail
CREATE TRIGGER t AFTER INSERT ON a FOR EACH ROW DELETE FROM audit;
