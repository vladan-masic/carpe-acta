-- SYNTHETIC LOCAL DATABASE ONLY. No authenticated endpoint, wallet activation or scheduler.
\set ON_ERROR_STOP on
BEGIN;
CREATE ROLE realm_shadow_worker NOLOGIN NOSUPERUSER NOBYPASSRLS;
CREATE ROLE shadow_worker_login LOGIN NOINHERIT NOSUPERUSER NOBYPASSRLS;
GRANT realm_shadow_worker TO shadow_worker_login;
CREATE SCHEMA realm_shadow AUTHORIZATION realm8_engine;
-- Remove even the old isolated client's spending/activation surface in this disposable DB.
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA realm8_api FROM realm8_client,realm8_fixture;
GRANT USAGE ON SCHEMA realm_source TO realm8_engine;
GRANT SELECT ON realm_source.events,realm_source.outbox,realm_source.deliveries,realm_source.ingress TO realm8_engine;
CREATE POLICY shadow_read ON realm_source.events FOR SELECT TO realm8_engine USING(true);
CREATE POLICY shadow_read ON realm_source.outbox FOR SELECT TO realm8_engine USING(true);
CREATE POLICY shadow_read ON realm_source.deliveries FOR SELECT TO realm8_engine USING(true);
CREATE POLICY shadow_read ON realm_source.ingress FOR SELECT TO realm8_engine USING(true);
SET ROLE realm8_engine;
CREATE TABLE realm_shadow.projections(
 id uuid PRIMARY KEY REFERENCES realm8.state(owner), source_owner uuid NOT NULL,
 variant text NOT NULL CHECK(variant IN ('strict','reported')), policy text NOT NULL DEFAULT 'pilot-1' CHECK(policy='pilot-1'),
 cursor realm8.amount NOT NULL DEFAULT 0, failures int NOT NULL DEFAULT 0 CHECK(failures BETWEEN 0 AND 3),
 paused boolean NOT NULL DEFAULT false, UNIQUE(source_owner,variant)
);
CREATE TABLE realm_shadow.mapped(
 projection uuid REFERENCES realm_shadow.projections, kind text, key text, version bigint NOT NULL,
 PRIMARY KEY(projection,kind,key)
);
CREATE TABLE realm_shadow.receipts(
 projection uuid REFERENCES realm_shadow.projections, seq bigint, handler int NOT NULL CHECK(handler=1),
 source_digest text NOT NULL, evidence_digest text NOT NULL, actions jsonb NOT NULL CHECK(octet_length(actions::text)<=16384),
 PRIMARY KEY(projection,seq)
);
CREATE TABLE realm_shadow.failures(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, projection uuid REFERENCES realm_shadow.projections,
 seq bigint NOT NULL, attempt int NOT NULL CHECK(attempt BETWEEN 1 AND 3), code text NOT NULL CHECK(length(code)=5),
 occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE realm_shadow.maintenance(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, projection uuid REFERENCES realm_shadow.projections,
 seq bigint NOT NULL, action text NOT NULL CHECK(action='resume'), occurred_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
-- No browser-supplied balance, amount, policy or timezone is accepted by the worker.
CREATE FUNCTION realm_shadow.anchor(source_key text) RETURNS text LANGUAGE sql IMMUTABLE SET search_path='' AS $$
 SELECT 'focus-parent:'||(source_key::uuid)::text
$$;
CREATE FUNCTION realm_shadow.resume(p uuid) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE r realm_shadow.projections;
BEGIN
 SELECT * INTO STRICT r FROM realm_shadow.projections WHERE id=p FOR UPDATE;
 INSERT INTO realm_shadow.maintenance(projection,seq,action) VALUES(p,r.cursor+1,'resume');
 UPDATE realm_shadow.projections SET failures=0,paused=false WHERE id=p;
END $$;
DO $$ DECLARE t text; BEGIN
 FOR t IN SELECT tablename FROM pg_tables WHERE schemaname='realm_shadow' LOOP
  EXECUTE format('ALTER TABLE realm_shadow.%I ENABLE ROW LEVEL SECURITY',t);
  EXECUTE format('ALTER TABLE realm_shadow.%I FORCE ROW LEVEL SECURITY',t);
  EXECUTE format('CREATE POLICY engine ON realm_shadow.%I TO realm8_engine USING(true) WITH CHECK(true)',t);
  IF t IN ('receipts','failures','maintenance') THEN
   EXECUTE format('CREATE TRIGGER immutable BEFORE UPDATE OR DELETE ON realm_shadow.%I FOR EACH ROW EXECUTE FUNCTION realm8.immutable()',t);
  END IF;
 END LOOP;
END $$;
RESET ROLE;
-- Additional local evidence for the policy comparison. Reported interval is untrusted content;
-- acceptance time and live provenance still come exclusively from the source transaction.
SET ROLE realm_source_owner;
CREATE TABLE realm_source.shadow_focus_evidence(
 owner uuid, key text, seq bigint NOT NULL, started_at timestamptz, ended_at timestamptz,
 live boolean NOT NULL, owned_task boolean NOT NULL, PRIMARY KEY(owner,key),
 FOREIGN KEY(owner,seq) REFERENCES realm_source.events
);
ALTER TABLE realm_source.shadow_focus_evidence ENABLE ROW LEVEL SECURITY;
ALTER TABLE realm_source.shadow_focus_evidence FORCE ROW LEVEL SECURITY;
CREATE POLICY internal ON realm_source.shadow_focus_evidence TO realm_source_owner USING(true) WITH CHECK(true);
CREATE POLICY shadow_read ON realm_source.shadow_focus_evidence FOR SELECT TO realm8_engine USING(true);
GRANT SELECT ON realm_source.shadow_focus_evidence TO realm8_engine;
CREATE TRIGGER immutable BEFORE UPDATE OR DELETE ON realm_source.shadow_focus_evidence FOR EACH ROW EXECUTE FUNCTION realm_source.immutable();
CREATE FUNCTION realm_source.capture_shadow_evidence() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE e realm_source.events; live boolean;
BEGIN
 SELECT * INTO e FROM realm_source.events WHERE owner=NEW.user_id AND kind='focus' AND key=NEW.id::text ORDER BY seq LIMIT 1;
 IF NOT FOUND THEN RETURN NULL; END IF;
 SELECT mode='live' INTO live FROM realm_source.context WHERE owner=NEW.user_id AND xid=pg_current_xact_id();
 INSERT INTO realm_source.shadow_focus_evidence VALUES(NEW.user_id,NEW.id::text,e.seq,NEW.started_at,NEW.ended_at,
 coalesce(live,false),EXISTS(SELECT FROM public.user_tasks WHERE user_id=NEW.user_id AND id=NEW.task_id)) ON CONFLICT DO NOTHING;
 RETURN NULL;
END $$;
RESET ROLE;
CREATE TRIGGER zz_shadow_evidence AFTER INSERT ON public.focus_history FOR EACH ROW EXECUTE FUNCTION realm_source.capture_shadow_evidence();
COMMIT;
