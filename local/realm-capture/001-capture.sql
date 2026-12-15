-- LOCAL ONLY: source schema version 1. Not installed or imported by the app.
\set ON_ERROR_STOP on
BEGIN;
CREATE ROLE realm_source_owner NOLOGIN NOSUPERUSER NOBYPASSRLS IN ROLE authenticated;
CREATE ROLE realm_source_worker NOLOGIN NOSUPERUSER NOBYPASSRLS;
CREATE ROLE capture_worker_login LOGIN NOINHERIT NOSUPERUSER NOBYPASSRLS;
GRANT realm_source_worker TO capture_worker_login;
CREATE SCHEMA realm_source AUTHORIZATION realm_source_owner;
CREATE SCHEMA realm_source_api AUTHORIZATION realm_source_owner;
GRANT USAGE ON SCHEMA public TO realm_source_owner;
GRANT UPDATE ON public.focus_history TO realm_source_owner;
CREATE POLICY "Local versioned focus corrections" ON public.focus_history FOR UPDATE TO realm_source_owner
 USING(auth.uid()=user_id) WITH CHECK(auth.uid()=user_id);
SET ROLE realm_source_owner;
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA realm_source REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA realm_source_api REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
CREATE TABLE realm_source.ingress(owner uuid PRIMARY KEY, seq bigint NOT NULL DEFAULT 0 CHECK(seq BETWEEN 0 AND 9007199254740991));
-- Private, transaction-bound capability. Claims/headers/GUCs cannot write this table.
CREATE TABLE realm_source.context(xid xid8, owner uuid, mode text NOT NULL, imports uuid[] NOT NULL DEFAULT '{}', PRIMARY KEY(xid,owner));
CREATE TABLE realm_source.identities(
 owner uuid, kind text CHECK(kind IN ('task','tip','focus','subtask')), key text CHECK(length(key) BETWEEN 1 AND 320),
 version bigint NOT NULL CHECK(version BETWEEN 1 AND 9007199254740991),
 ever_done boolean NOT NULL, eligible boolean NOT NULL, active boolean NOT NULL,
 deleted boolean NOT NULL DEFAULT false, original jsonb NOT NULL CHECK(octet_length(original::text)<=4096),
 current_fact jsonb NOT NULL CHECK(octet_length(current_fact::text)<=4096), PRIMARY KEY(owner,kind,key)
);
CREATE TABLE realm_source.events(
 owner uuid, seq bigint, schema_version int NOT NULL DEFAULT 1 CHECK(schema_version=1),
 kind text NOT NULL, key text NOT NULL, source_version bigint NOT NULL,
 transition text NOT NULL, provenance text NOT NULL CHECK(provenance IN ('api_v1','import','legacy_unverified')),
 accepted_at timestamptz NOT NULL, fact jsonb NOT NULL CHECK(octet_length(fact::text)<=8192),
 PRIMARY KEY(owner,seq), UNIQUE(owner,kind,key,source_version)
);
CREATE TABLE realm_source.outbox(owner uuid, seq bigint, PRIMARY KEY(owner,seq), FOREIGN KEY(owner,seq) REFERENCES realm_source.events);
CREATE TABLE realm_source.receipts(
 owner uuid, request uuid, fingerprint text NOT NULL, result jsonb NOT NULL CHECK(octet_length(result::text)<=8192),
 PRIMARY KEY(owner,request)
);
CREATE TABLE realm_source.starts(owner uuid, session_id uuid, task_id uuid NOT NULL, started_at timestamptz NOT NULL, PRIMARY KEY(owner,session_id));
CREATE TABLE realm_source.tip_catalog(id text PRIMARY KEY);
-- A local no-reward consumer demonstrates ordering and exactly-once durable delivery.
CREATE TABLE realm_source.consumer(owner uuid PRIMARY KEY, cursor bigint NOT NULL DEFAULT 0);
CREATE TABLE realm_source.deliveries(owner uuid, seq bigint, digest text NOT NULL, PRIMARY KEY(owner,seq), FOREIGN KEY(owner,seq) REFERENCES realm_source.outbox);
CREATE FUNCTION realm_source.immutable() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN RAISE EXCEPTION 'immutable source evidence' USING ERRCODE='23514'; END $$;
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['events','outbox','receipts','starts','tip_catalog','deliveries'] LOOP
 EXECUTE format('CREATE TRIGGER immutable BEFORE UPDATE OR DELETE ON realm_source.%I FOR EACH ROW EXECUTE FUNCTION realm_source.immutable()',t);
 END LOOP;
END $$;
CREATE TRIGGER no_identity_delete BEFORE DELETE ON realm_source.identities FOR EACH ROW EXECUTE FUNCTION realm_source.immutable();
CREATE FUNCTION realm_source.owner(expected uuid) RETURNS uuid LANGUAGE plpgsql STABLE SET search_path='' AS $$
DECLARE o uuid:=auth.uid(); BEGIN
 IF o IS NULL OR expected IS DISTINCT FROM o THEN RAISE EXCEPTION 'owner mismatch' USING ERRCODE='42501'; END IF; RETURN o;
END $$;
CREATE FUNCTION realm_source.gate(o uuid) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 PERFORM realm_source.owner(o);
 -- BEFORE any source row/collection locks, including old RPC and direct statements.
 PERFORM pg_advisory_xact_lock(hashtextextended(o::text,812));
 INSERT INTO realm_source.ingress(owner) VALUES(o) ON CONFLICT DO NOTHING;
END $$;
CREATE FUNCTION realm_source.statement_gate() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN PERFORM realm_source.gate(auth.uid()); RETURN NULL; END $$;
CREATE FUNCTION realm_source.record_change(n jsonb,operation text,table_name text) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE
 o uuid:=(n->>'user_id')::uuid; k text; id text; c realm_source.context; r realm_source.identities;
 f jsonb; original_fact jsonb; done boolean; admitted boolean:=false; active_now boolean; seen boolean; gone boolean;
 mode text; provenance text; action text; v bigint; s bigint; accepted timestamptz; st realm_source.starts;
BEGIN
 PERFORM realm_source.owner(o);
 SELECT * INTO c FROM realm_source.context WHERE xid=pg_current_xact_id() AND owner=o;
 mode:=coalesce(c.mode,'legacy');
 provenance:=CASE WHEN mode='legacy' THEN 'legacy_unverified' WHEN mode='import' THEN 'import' ELSE 'api_v1' END;
 k:=CASE table_name WHEN 'user_tasks' THEN 'task' WHEN 'user_subtasks' THEN 'subtask' WHEN 'tip_completions' THEN 'tip' ELSE 'focus' END;
 id:=CASE WHEN k='subtask' THEN (n->>'task_id')||':'||(n->>'id') ELSE n->>'id' END;
 SELECT * INTO r FROM realm_source.identities WHERE owner=o AND kind=k AND key=id;
 seen:=FOUND;
 IF k='task' THEN
  done:=n->>'status'='done'; f:=jsonb_build_object('done',done);
  IF mode='live' AND id::uuid=ANY(c.imports) THEN mode:='import'; provenance:='import'; END IF;
 ELSIF k='subtask' THEN
  done:=n->>'completed_at' IS NOT NULL; f:=jsonb_build_object('done',done,'task',n->>'task_id');
 ELSIF k='tip' THEN done:=operation<>'DELETE'; f:=jsonb_build_object('tip',n->>'tip_id','done',done);
 ELSE
  done:=operation<>'DELETE'; f:=jsonb_build_object('task',n->>'task_id','seconds',(n->>'focused_seconds')::int,'done',done);
 END IF;
 -- Titles, ranks, timestamps, feedback, outcomes and repeated Done upserts are not accomplishments.
 IF seen AND operation<>'DELETE' AND NOT r.deleted AND f=r.current_fact THEN RETURN; END IF;
 IF operation='DELETE' AND NOT seen THEN RETURN; END IF;
 accepted:=clock_timestamp();
 original_fact:=CASE WHEN seen THEN r.original ELSE f END;
 admitted:=CASE WHEN seen THEN r.eligible ELSE false END;
 IF k='task' AND done AND NOT coalesce(r.ever_done,false) AND NOT coalesce(r.deleted,false) AND mode='live' THEN admitted:=true; END IF;
 IF k='tip' AND NOT seen THEN admitted:=mode='live' AND EXISTS(SELECT FROM realm_source.tip_catalog WHERE realm_source.tip_catalog.id=n->>'tip_id'); END IF;
 IF k='tip' AND seen AND r.original->>'tip' IS DISTINCT FROM n->>'tip_id' THEN RAISE EXCEPTION 'changed catalog identity' USING ERRCODE='22023'; END IF;
 IF k='focus' AND NOT seen THEN
  SELECT * INTO st FROM realm_source.starts WHERE owner=o AND session_id=id::uuid;
  admitted:=mode='live' AND st.task_id=(n->>'task_id')::uuid AND
   extract(epoch FROM accepted-st.started_at) BETWEEN (n->>'focused_seconds')::int AND 43200 AND
   NOT EXISTS(SELECT FROM realm_source.identities i WHERE i.owner=o AND i.kind='focus' AND i.eligible
    AND st.started_at<(i.original->>'end')::timestamptz AND accepted>(i.original->>'start')::timestamptz);
  admitted:=coalesce(admitted,false);
  original_fact:=f||jsonb_build_object('start',st.started_at,'end',accepted,'maximumSeconds',(n->>'focused_seconds')::int);
 END IF;
 IF k='focus' AND seen THEN
  IF (n->>'task_id') IS DISTINCT FROM r.original->>'task' OR
     (n->>'focused_seconds')::int>(r.original->>'maximumSeconds')::int THEN RAISE EXCEPTION 'changed focus identity or inflation' USING ERRCODE='22023'; END IF;
 END IF;
 gone:=operation='DELETE' OR coalesce(r.deleted,false);
 active_now:=done;
 action:=CASE WHEN NOT seen THEN 'created' ELSE 'changed' END;
 IF k='subtask' THEN admitted:=false; END IF;
 IF operation='DELETE' AND (k IN ('task','subtask') OR mode='archive') THEN
  active_now:=r.active; action:='archived'; f:=r.current_fact;
 ELSIF operation='DELETE' THEN active_now:=false; action:='corrected'; f:=f||jsonb_build_object('done',false);
 ELSIF admitted AND NOT coalesce(r.active,false) AND done THEN action:=CASE WHEN seen AND r.ever_done THEN 'restored' ELSE 'completed' END;
 ELSIF admitted AND r.active AND NOT done THEN action:='corrected';
 END IF;
 v:=coalesce(r.version,0)+1;
 INSERT INTO realm_source.identities VALUES(o,k,id,v,coalesce(r.ever_done,false) OR done,admitted,active_now,gone,original_fact,f)
 ON CONFLICT(owner,kind,key) DO UPDATE SET version=excluded.version,ever_done=excluded.ever_done,
 eligible=excluded.eligible,active=excluded.active,deleted=excluded.deleted,current_fact=excluded.current_fact;
 UPDATE realm_source.ingress SET seq=seq+1 WHERE owner=o RETURNING seq INTO s;
 IF s IS NULL THEN RAISE EXCEPTION 'missing source gate'; END IF;
 INSERT INTO realm_source.events(owner,seq,kind,key,source_version,transition,provenance,accepted_at,fact)
 VALUES(o,s,k,id,v,action,provenance,accepted,jsonb_build_object('eligible',admitted,'active',active_now,'deleted',gone,'original',original_fact,'current',f));
 INSERT INTO realm_source.outbox VALUES(o,s);
 RETURN;
END $$;
CREATE FUNCTION realm_source.capture() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 PERFORM realm_source.record_change(CASE WHEN TG_OP='DELETE' THEN to_jsonb(OLD) ELSE to_jsonb(NEW) END,TG_OP,TG_TABLE_NAME);
 RETURN NULL;
END $$;
-- No source-capture role has privileges in realm8 or realm8_api.
DO $$ DECLARE t text; BEGIN
 FOR t IN SELECT tablename FROM pg_tables WHERE schemaname='realm_source' LOOP
 EXECUTE format('ALTER TABLE realm_source.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('ALTER TABLE realm_source.%I FORCE ROW LEVEL SECURITY',t);
 EXECUTE format('CREATE POLICY internal ON realm_source.%I TO realm_source_owner USING(true) WITH CHECK(true)',t);
 END LOOP;
END $$;
RESET ROLE;
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['user_tasks','user_subtasks','task_collections','focus_history','focus_history_receipts','tip_completions'] LOOP
 EXECUTE format('CREATE TRIGGER source_gate BEFORE INSERT OR UPDATE OR DELETE ON public.%I FOR EACH STATEMENT EXECUTE FUNCTION realm_source.statement_gate()',t);
 END LOOP;
 FOREACH t IN ARRAY ARRAY['user_tasks','user_subtasks','focus_history','tip_completions'] LOOP
 EXECUTE format('CREATE TRIGGER source_capture AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION realm_source.capture()',t);
 END LOOP;
END $$;
-- Capture pre-existing records as historical identities, without reward events.
INSERT INTO realm_source.identities
 SELECT user_id,'task',id::text,1,status='done',false,status='done',false,jsonb_build_object('done',status='done'),jsonb_build_object('done',status='done') FROM public.user_tasks;
INSERT INTO realm_source.identities
 SELECT user_id,'tip',id,1,true,false,true,false,jsonb_build_object('tip',tip_id,'done',true),jsonb_build_object('tip',tip_id,'done',true) FROM public.tip_completions;
INSERT INTO realm_source.identities
 SELECT user_id,'focus',id::text,1,true,false,true,false,
 jsonb_build_object('task',task_id,'seconds',focused_seconds,'maximumSeconds',focused_seconds,'done',true),
 jsonb_build_object('task',task_id,'seconds',focused_seconds,'done',true) FROM public.focus_history;
-- Retained focus receipt without history is already a permanent deletion tombstone.
INSERT INTO realm_source.identities
 SELECT r.user_id,'focus',r.session_id::text,1,true,false,false,true,'{}','{}' FROM public.focus_history_receipts r
 WHERE NOT EXISTS(SELECT FROM public.focus_history h WHERE h.user_id=r.user_id AND h.session_id=r.session_id);
INSERT INTO realm_source.identities
 SELECT c.user_id,'task',id::text,1,true,false,false,true,'{}','{}' FROM public.task_collections c CROSS JOIN LATERAL unnest(c.imported_ids) id
 WHERE NOT EXISTS(SELECT FROM realm_source.identities i WHERE i.owner=c.user_id AND i.kind='task' AND i.key=id::text)
 ON CONFLICT DO NOTHING;
INSERT INTO realm_source.identities
 SELECT user_id,'subtask',task_id::text||':'||id::text,1,completed_at IS NOT NULL,false,completed_at IS NOT NULL,false,
 jsonb_build_object('task',task_id,'done',completed_at IS NOT NULL),jsonb_build_object('task',task_id,'done',completed_at IS NOT NULL) FROM public.user_subtasks;
COMMIT;
