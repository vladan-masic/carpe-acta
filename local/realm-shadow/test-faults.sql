-- Test instrumentation only, installed by the disposable harness; never a deployable API.
CREATE SCHEMA shadow_test;
CREATE TABLE shadow_test.faults(owner uuid PRIMARY KEY,mode text NOT NULL);
CREATE FUNCTION shadow_test.fail_capture() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF EXISTS(SELECT FROM shadow_test.faults WHERE owner=NEW.owner AND mode='capture') THEN
 RAISE EXCEPTION 'synthetic outbox failure' USING ERRCODE='P0001'; END IF; RETURN NEW;
END $$;
CREATE TRIGGER shadow_test_capture BEFORE INSERT ON realm_source.outbox FOR EACH ROW EXECUTE FUNCTION shadow_test.fail_capture();
CREATE FUNCTION shadow_test.fail_worker() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE mode text;
BEGIN
 SELECT f.mode INTO mode FROM shadow_test.faults f WHERE owner=NEW.projection;
 IF mode='worker' THEN RAISE EXCEPTION 'synthetic worker failure' USING ERRCODE='P0001'; END IF;
 IF mode='sleep' THEN PERFORM pg_sleep(30); END IF; RETURN NEW;
END $$;
CREATE TRIGGER shadow_test_worker BEFORE INSERT ON realm_shadow.receipts FOR EACH ROW EXECUTE FUNCTION shadow_test.fail_worker();
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA shadow_test FROM PUBLIC;
REVOKE ALL ON SCHEMA shadow_test FROM PUBLIC;
