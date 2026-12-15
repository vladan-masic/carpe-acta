-- Local audit v2 extension. Economic transitions/reducer remain the approved Stage 8B.1 code.
\set ON_ERROR_STOP on
BEGIN;
SET ROLE realm8_engine;
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
CREATE TABLE realm8.audit_pending(owner uuid, entity text, key text, value jsonb NOT NULL CHECK(octet_length(value::text)<=16384), PRIMARY KEY(owner,entity,key));
CREATE TABLE realm8.audit_headers(
 owner uuid, revision bigint, version int NOT NULL DEFAULT 2 CHECK(version=2), kind text NOT NULL,
 input jsonb NOT NULL CHECK(octet_length(input::text)<=32768), state jsonb NOT NULL CHECK(octet_length(state::text)<=32768),
 row_count int NOT NULL CHECK(row_count BETWEEN 0 AND 128), previous_hash text NOT NULL, hash text NOT NULL, PRIMARY KEY(owner,revision)
);
CREATE TABLE realm8.audit_rows(
 owner uuid, revision bigint, entity text, key text, value jsonb NOT NULL CHECK(octet_length(value::text)<=16384),
 PRIMARY KEY(owner,revision,entity,key), FOREIGN KEY(owner,revision) REFERENCES realm8.audit_headers DEFERRABLE INITIALLY DEFERRED
);
CREATE TABLE realm8.checkpoints(owner uuid,revision bigint,hash text NOT NULL,state jsonb NOT NULL CHECK(octet_length(state::text)<=32768),row_count int NOT NULL CHECK(row_count<=1000),content_hash text NOT NULL,PRIMARY KEY(owner,revision));
CREATE TABLE realm8.checkpoint_rows(owner uuid,revision bigint,entity text,key text,value jsonb NOT NULL CHECK(octet_length(value::text)<=16384),PRIMARY KEY(owner,revision,entity,key),FOREIGN KEY(owner,revision) REFERENCES realm8.checkpoints);
CREATE FUNCTION realm8.capture_delta() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
DECLARE j jsonb:=to_jsonb(NEW); k text;
BEGIN
 k:=CASE TG_TABLE_NAME WHEN 'facts' THEN jsonb_build_array(j->>'kind',j->>'key')::text
 WHEN 'periods' THEN jsonb_build_array(j->>'kind',j->>'day')::text
 WHEN 'entitlements' THEN jsonb_build_array(j->>'key')::text
 WHEN 'cycles' THEN jsonb_build_array(j->>'key',j->>'cycle')::text
 ELSE jsonb_build_array(j->>'donor',j->>'target',j->>'cycle')::text END;
 INSERT INTO realm8.audit_pending VALUES(NEW.owner,TG_TABLE_NAME,k,j-'owner')
 ON CONFLICT(owner,entity,key) DO UPDATE SET value=excluded.value; RETURN NULL;
END $$;
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['facts','periods','entitlements','cycles','allocations'] LOOP
 EXECUTE format('CREATE TRIGGER bounded_audit AFTER INSERT OR UPDATE ON realm8.%I FOR EACH ROW EXECUTE FUNCTION realm8.capture_delta()',t);
 END LOOP;
END $$;
CREATE OR REPLACE FUNCTION realm8.audit(o uuid,k text,p jsonb) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE rev bigint; s jsonb; previous text; digest text; effects jsonb; n int;
BEGIN
 PERFORM realm8.assert_state(o);
 SELECT revision INTO STRICT rev FROM realm8.state WHERE owner=o;
 s:=realm8.snapshot(o);
 SELECT count(*) INTO n FROM realm8.audit_pending WHERE owner=o;
 IF n>128 THEN RAISE EXCEPTION 'audit transaction exceeds bounded row limit' USING ERRCODE='54000'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('entity',entity,'key',key,'value',value) ORDER BY entity COLLATE "C",key COLLATE "C"),'[]')
 INTO effects FROM realm8.audit_pending WHERE owner=o;
 SELECT hash INTO previous FROM realm8.audit_headers WHERE owner=o AND revision=rev-1;
 IF rev>0 AND previous IS NULL THEN RAISE EXCEPTION 'audit gap'; END IF;
 previous:=coalesce(previous,'genesis');
 digest:=encode(sha256(convert_to(jsonb_build_object('owner',o,'revision',rev,'kind',k,'input',p,'state',s,'rows',effects,'previous',previous)::text,'UTF8')),'hex');
 INSERT INTO realm8.audit_headers VALUES(o,rev,2,k,p,s,n,previous,digest);
 INSERT INTO realm8.audit_rows SELECT owner,rev,entity,key,value FROM realm8.audit_pending WHERE owner=o;
 DELETE FROM realm8.audit_pending WHERE owner=o;
END $$;
-- Explicit bounded checkpoint, private maintenance operation; no reward/source API calls it.
-- More than 1000 projection rows requires full ledger replay until a paged checkpoint protocol is approved.
CREATE FUNCTION realm8.checkpoint(o uuid) RETURNS bigint LANGUAGE plpgsql SET search_path='' AS $$
DECLARE h realm8.audit_headers; n int; rows_json jsonb; content_digest text;
BEGIN
 PERFORM 1 FROM realm8.state WHERE owner=o FOR UPDATE;
 SELECT * INTO STRICT h FROM realm8.audit_headers WHERE owner=o ORDER BY revision DESC LIMIT 1;
 IF EXISTS(SELECT FROM realm8.checkpoints WHERE owner=o AND revision=h.revision) THEN RETURN h.revision; END IF;
 SELECT count(*) INTO n FROM (SELECT DISTINCT entity,key FROM realm8.audit_rows WHERE owner=o) x;
 IF n>1000 THEN RAISE EXCEPTION 'checkpoint row limit; retain ledger for streaming recovery' USING ERRCODE='54000'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('entity',entity,'key',key,'value',value) ORDER BY entity COLLATE "C",key COLLATE "C"),'[]') INTO rows_json
 FROM (SELECT DISTINCT ON(entity,key) entity,key,value FROM realm8.audit_rows WHERE owner=o ORDER BY entity,key,revision DESC) latest;
 content_digest:=encode(sha256(convert_to(jsonb_build_object('owner',o,'revision',h.revision,'hash',h.hash,'state',h.state,'rows',rows_json)::text,'UTF8')),'hex');
 INSERT INTO realm8.checkpoints VALUES(o,h.revision,h.hash,h.state,n,content_digest);
 INSERT INTO realm8.checkpoint_rows
 SELECT DISTINCT ON(entity,key) a.owner,h.revision,entity,key,value FROM realm8.audit_rows a WHERE a.owner=o ORDER BY entity,key,a.revision DESC;
 RETURN h.revision;
END $$;
CREATE OR REPLACE FUNCTION realm8_api.recovery() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT jsonb_build_object('auditVersion',2,'original',s.baseline,'digest',s.baseline_digest,
 'config',jsonb_build_object('policy',s.policy,'zone',a.zone,'cutover',a.cutover),'current',realm8.snapshot(s.owner),
 'latestHash',(SELECT hash FROM realm8.audit_headers WHERE owner=s.owner ORDER BY revision DESC LIMIT 1))
 FROM realm8.state s JOIN realm8.accounts a USING(owner) WHERE s.owner=realm8.owner()
$$;
CREATE FUNCTION realm8_api.audit_page(after_revision bigint DEFAULT -1) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT coalesce(jsonb_agg(to_jsonb(h)||jsonb_build_object('rows',
 (SELECT coalesce(jsonb_agg(to_jsonb(r)-ARRAY['owner','revision'] ORDER BY entity COLLATE "C",key COLLATE "C"),'[]') FROM realm8.audit_rows r WHERE r.owner=h.owner AND r.revision=h.revision)) ORDER BY h.revision),'[]')
 FROM (SELECT * FROM realm8.audit_headers WHERE owner=realm8.owner() AND revision>after_revision ORDER BY revision LIMIT 16) h
$$;
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['audit_pending','audit_headers','audit_rows','checkpoints','checkpoint_rows'] LOOP
 EXECUTE format('ALTER TABLE realm8.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('ALTER TABLE realm8.%I FORCE ROW LEVEL SECURITY',t);
 EXECUTE format('CREATE POLICY engine ON realm8.%I TO realm8_engine USING(true) WITH CHECK(true)',t);
 IF t<>'audit_pending' THEN EXECUTE format('CREATE TRIGGER immutable BEFORE UPDATE OR DELETE ON realm8.%I FOR EACH ROW EXECUTE FUNCTION realm8.immutable()',t); END IF;
 END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION realm8_api.audit_page(bigint) TO realm8_client;
-- Future pending-event barrier on the isolated economic fixture stream only.
ALTER FUNCTION realm8_api.command(uuid,bigint,text,jsonb) SET SCHEMA realm8;
ALTER FUNCTION realm8.command(uuid,bigint,text,jsonb) RENAME TO command_unchecked;
REVOKE ALL ON FUNCTION realm8.command_unchecked(uuid,bigint,text,jsonb) FROM PUBLIC,realm8_client,realm8_fixture;
CREATE FUNCTION realm8_api.command(request_id uuid,expected bigint,action text,args jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE o uuid:=realm8.owner(); s realm8.state; h bigint;
BEGIN
 SELECT * INTO STRICT s FROM realm8.state WHERE owner=o FOR UPDATE;
 IF EXISTS(SELECT FROM realm8.receipts WHERE owner=o AND request=request_id) THEN
  RETURN realm8.command_unchecked(request_id,expected,action,args);
 END IF;
 SELECT ingress INTO h FROM realm8.accounts WHERE owner=o;
 IF s.cursor<h THEN RAISE EXCEPTION 'rewards_pending' USING ERRCODE='PT425'; END IF;
 RETURN realm8.command_unchecked(request_id,expected,action,args);
END $$;
GRANT EXECUTE ON FUNCTION realm8_api.command(uuid,bigint,text,jsonb) TO realm8_client;
RESET ROLE;
COMMIT;
