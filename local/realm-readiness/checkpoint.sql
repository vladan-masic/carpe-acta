CREATE SCHEMA realm_checkpoint AUTHORIZATION realm8_engine;
SET ROLE realm8_engine;
CREATE INDEX audit_key_history ON realm8.audit_rows(owner,entity COLLATE "C",key COLLATE "C",revision DESC);
CREATE TABLE realm_checkpoint.builds(
 id uuid PRIMARY KEY, owner uuid NOT NULL REFERENCES realm8.state, target bigint NOT NULL, log_hash text NOT NULL,
 state jsonb NOT NULL CHECK(octet_length(state::text)<=32768), config jsonb NOT NULL CHECK(octet_length(config::text)<=4096),
 next_page int NOT NULL DEFAULT 0 CHECK(next_page>=0), row_count bigint NOT NULL DEFAULT 0,
 last_entity text NOT NULL DEFAULT '',last_key text NOT NULL DEFAULT '',previous text NOT NULL DEFAULT 'genesis',
 complete boolean NOT NULL DEFAULT false,created_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE realm_checkpoint.pages(
 build uuid REFERENCES realm_checkpoint.builds, number int, document jsonb NOT NULL CHECK(octet_length(document::text)<=600000),
 hash text NOT NULL, PRIMARY KEY(build,number)
);
CREATE TABLE realm_checkpoint.manifests(build uuid PRIMARY KEY REFERENCES realm_checkpoint.builds,document jsonb NOT NULL CHECK(octet_length(document::text)<=40000),hash text NOT NULL);
CREATE FUNCTION realm_checkpoint.hash(j jsonb) RETURNS text LANGUAGE sql IMMUTABLE SET search_path='' AS $$ SELECT encode(sha256(convert_to(j::text,'UTF8')),'hex') $$;
CREATE FUNCTION realm_checkpoint.begin_build(o uuid,request uuid) RETURNS uuid LANGUAGE plpgsql SET search_path='' AS $$
DECLARE b realm_checkpoint.builds; h realm8.audit_headers; cfg jsonb;
BEGIN
 -- Same owner lock order as commands; pinned evidence never changes after this short transaction.
 PERFORM 1 FROM realm8.state WHERE owner=o FOR UPDATE;
 SELECT * INTO b FROM realm_checkpoint.builds WHERE id=request;
 IF FOUND THEN IF b.owner<>o THEN RAISE EXCEPTION 'checkpoint owner mismatch' USING ERRCODE='42501'; END IF; RETURN request; END IF;
 SELECT * INTO STRICT h FROM realm8.audit_headers WHERE owner=o ORDER BY revision DESC LIMIT 1;
 IF h.state IS DISTINCT FROM realm8.snapshot(o) OR EXISTS(SELECT FROM realm8.audit_pending WHERE owner=o) THEN RAISE EXCEPTION 'uncommitted audit projection'; END IF;
 SELECT jsonb_build_object('zone',a.zone,'policy',s.policy,'cutover',a.cutover,'baselineDigest',s.baseline_digest) INTO cfg FROM realm8.accounts a JOIN realm8.state s USING(owner) WHERE owner=o;
 INSERT INTO realm_checkpoint.builds(id,owner,target,log_hash,state,config) VALUES(request,o,h.revision,h.hash,h.state,cfg);
 RETURN request;
END $$;
CREATE FUNCTION realm_checkpoint.next_page(request uuid,expected int) RETURNS jsonb LANGUAGE plpgsql SET search_path='' SET work_mem='4MB' AS $$
DECLARE b realm_checkpoint.builds; rows_json jsonb; doc jsonb; page_hash text; n int; last_row jsonb; manifest jsonb;
BEGIN
 SELECT * INTO STRICT b FROM realm_checkpoint.builds WHERE id=request FOR UPDATE;
 IF expected IS NULL OR expected<0 THEN RAISE EXCEPTION 'invalid page'; END IF;
 IF expected<b.next_page THEN RETURN (SELECT document||jsonb_build_object('hash',hash) FROM realm_checkpoint.pages WHERE build=request AND number=expected); END IF;
 IF expected<>b.next_page OR b.complete THEN RAISE EXCEPTION 'page sequence conflict' USING ERRCODE='PT409'; END IF;
 SELECT coalesce(jsonb_agg(jsonb_build_object('entity',entity,'key',key,'value',value) ORDER BY entity COLLATE "C",key COLLATE "C"),'[]') INTO rows_json
 FROM (SELECT DISTINCT ON(entity COLLATE "C",key COLLATE "C") entity,key,value FROM realm8.audit_rows
 WHERE owner=b.owner AND revision<=b.target AND (entity COLLATE "C",key COLLATE "C")>(b.last_entity COLLATE "C",b.last_key COLLATE "C")
 ORDER BY entity COLLATE "C",key COLLATE "C",revision DESC LIMIT 32) page;
 n:=jsonb_array_length(rows_json);
 doc:=jsonb_build_object('format',3,'build',request,'owner',b.owner,'target',b.target,'number',expected,'previous',b.previous,'rows',rows_json,'terminal',n<32);
 page_hash:=realm_checkpoint.hash(doc);
 INSERT INTO realm_checkpoint.pages VALUES(request,expected,doc,page_hash);
 last_row:=rows_json->(n-1);
 UPDATE realm_checkpoint.builds SET next_page=next_page+1,row_count=row_count+n,previous=page_hash,
 last_entity=coalesce(last_row->>'entity',last_entity),last_key=coalesce(last_row->>'key',last_key),complete=n<32 WHERE id=request;
 IF n<32 THEN
  manifest:=jsonb_build_object('format',3,'build',request,'owner',b.owner,'target',b.target,'logHash',b.log_hash,'state',b.state,'config',b.config,
   'pageCount',expected+1,'rowCount',b.row_count+n,'root',page_hash,'pageSize',32);
  INSERT INTO realm_checkpoint.manifests VALUES(request,manifest,realm_checkpoint.hash(manifest));
 END IF;
 RETURN doc||jsonb_build_object('hash',page_hash);
END $$;
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['builds','pages','manifests'] LOOP
 EXECUTE format('ALTER TABLE realm_checkpoint.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('ALTER TABLE realm_checkpoint.%I FORCE ROW LEVEL SECURITY',t);
 EXECUTE format('CREATE POLICY engine ON realm_checkpoint.%I TO realm8_engine USING(true) WITH CHECK(true)',t);
 IF t<>'builds' THEN EXECUTE format('CREATE TRIGGER immutable BEFORE UPDATE OR DELETE ON realm_checkpoint.%I FOR EACH ROW EXECUTE FUNCTION realm8.immutable()',t); END IF;
 END LOOP;
END $$;
RESET ROLE;
