-- Account erasure is a privileged auth.users lifecycle operation, never an ordinary source undo.
CREATE FUNCTION realm_ops.erasure_allowed(o uuid) RETURNS boolean LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT FROM realm_ops.erasing WHERE xid=pg_current_xact_id() AND owner=o)
$$;
REVOKE ALL ON FUNCTION realm_ops.erasure_allowed(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION realm_ops.erasure_allowed(uuid) TO realm8_engine,realm_source_owner;
CREATE OR REPLACE FUNCTION realm8.immutable() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
DECLARE o uuid; row_json jsonb:=to_jsonb(OLD);
BEGIN
 IF TG_OP='DELETE' THEN
  o:=(row_json->>'owner')::uuid;
  IF o IS NULL THEN o:=(row_json->>'projection')::uuid; END IF;
  IF o IS NULL AND row_json?'build' THEN SELECT owner INTO o FROM realm_checkpoint.builds WHERE id=(row_json->>'build')::uuid; END IF;
  IF realm_ops.erasure_allowed(o) THEN RETURN OLD; END IF;
 END IF;
 RAISE EXCEPTION 'immutable record' USING ERRCODE='23514';
END $$;
ALTER FUNCTION realm8.immutable() OWNER TO realm8_engine;
CREATE OR REPLACE FUNCTION realm_source.immutable() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF TG_OP='DELETE' AND realm_ops.erasure_allowed((to_jsonb(OLD)->>'owner')::uuid) THEN RETURN OLD; END IF;
 RAISE EXCEPTION 'immutable source evidence' USING ERRCODE='23514';
END $$;
ALTER FUNCTION realm_source.immutable() OWNER TO realm_source_owner;
CREATE OR REPLACE FUNCTION realm_source.statement_gate() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 -- Context can only be created by the private auth.users DELETE trigger, never via claims/headers.
 IF realm_ops.erasure_in_progress() THEN RETURN NULL; END IF;
 PERFORM realm_source.gate(auth.uid()); RETURN NULL;
END $$;
CREATE FUNCTION realm_ops.erasure_in_progress() RETURNS boolean LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT FROM realm_ops.erasing WHERE xid=pg_current_xact_id())
$$;
REVOKE ALL ON FUNCTION realm_ops.erasure_in_progress() FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION realm_ops.erasure_in_progress() TO realm_source_owner;
CREATE OR REPLACE FUNCTION realm_source.capture() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE n jsonb:=CASE WHEN TG_OP='DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END;
BEGIN
 IF TG_OP='DELETE' AND realm_ops.erasure_allowed((n->>'user_id')::uuid) THEN RETURN NULL; END IF;
 PERFORM realm_source.record_change(n,TG_OP,TG_TABLE_NAME);RETURN NULL;
END $$;
CREATE FUNCTION realm_ops.erase_account() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE p uuid; t text;
BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended(OLD.id::text,714));
 PERFORM pg_advisory_xact_lock(hashtextextended(OLD.id::text,812));
 INSERT INTO realm_ops.erasing VALUES(pg_current_xact_id(),OLD.id);
 FOR p IN SELECT id FROM realm_shadow.projections WHERE source_owner=OLD.id ORDER BY id LOOP
  -- Match lease -> projection -> state lock order. No source worker takes the source gate.
  PERFORM 1 FROM realm_shadow.jobs WHERE projection=p FOR UPDATE;
  PERFORM 1 FROM realm_shadow.projections WHERE id=p FOR UPDATE;
  PERFORM 1 FROM realm8.state WHERE owner=p FOR UPDATE;
  INSERT INTO realm_ops.erasing VALUES(pg_current_xact_id(),p) ON CONFLICT DO NOTHING;
  DELETE FROM realm_checkpoint.pages WHERE build IN (SELECT id FROM realm_checkpoint.builds WHERE owner=p);
  DELETE FROM realm_checkpoint.manifests WHERE build IN (SELECT id FROM realm_checkpoint.builds WHERE owner=p);
  DELETE FROM realm_checkpoint.builds WHERE owner=p;
  FOREACH t IN ARRAY ARRAY['worker_log','jobs','mapped','receipts','failures','maintenance'] LOOP
   EXECUTE format('DELETE FROM realm_shadow.%I WHERE projection=$1',t) USING p;
  END LOOP;
  DELETE FROM realm_shadow.projections WHERE id=p;
  FOREACH t IN ARRAY ARRAY['audit_rows','audit_headers','audit_pending','allocations','cycles','entitlements','facts','periods','state','accounts'] LOOP
   EXECUTE format('DELETE FROM realm8.%I WHERE owner=$1',t) USING p;
  END LOOP;
 END LOOP;
 FOREACH t IN ARRAY ARRAY['shadow_focus_evidence','deliveries','outbox','events','receipts','starts','identities','consumer','context','ingress'] LOOP
  EXECUTE format('DELETE FROM realm_source.%I WHERE owner=$1',t) USING OLD.id;
 END LOOP;
 RETURN OLD;
END $$;
CREATE FUNCTION realm_ops.finish_erasure() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN DELETE FROM realm_ops.erasing WHERE xid=pg_current_xact_id(); RETURN NULL; END $$;
REVOKE ALL ON FUNCTION realm_ops.erase_account(),realm_ops.finish_erasure() FROM PUBLIC,anon,authenticated,service_role;
CREATE TRIGGER realm_before_account_erasure BEFORE DELETE ON auth.users FOR EACH ROW EXECUTE FUNCTION realm_ops.erase_account();
CREATE CONSTRAINT TRIGGER realm_after_account_erasure AFTER DELETE ON auth.users DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION realm_ops.finish_erasure();
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['flags','erasing','v2_registry','enrollment'] LOOP
 EXECUTE format('ALTER TABLE realm_ops.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('ALTER TABLE realm_ops.%I FORCE ROW LEVEL SECURITY',t);
 EXECUTE format('CREATE POLICY migration_owner ON realm_ops.%I TO %I USING(true) WITH CHECK(true)',t,current_user);
 END LOOP;
END $$;
