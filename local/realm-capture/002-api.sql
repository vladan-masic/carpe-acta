-- Local API version 1. Private wrappers provide provenance; direct writes remain unverified.
\set ON_ERROR_STOP on
BEGIN;
ALTER FUNCTION public.write_tasks(uuid,bigint,uuid,jsonb,uuid[]) SET SCHEMA realm_source;
ALTER FUNCTION realm_source.write_tasks(uuid,bigint,uuid,jsonb,uuid[]) RENAME TO tasks_legacy;
ALTER FUNCTION realm_source.tasks_legacy(uuid,bigint,uuid,jsonb,uuid[]) OWNER TO realm_source_owner;
ALTER FUNCTION public.record_focus_session(jsonb) SET SCHEMA realm_source;
ALTER FUNCTION realm_source.record_focus_session(jsonb) RENAME TO focus_legacy;
ALTER FUNCTION realm_source.focus_legacy(jsonb) OWNER TO realm_source_owner;
SET ROLE realm_source_owner;
REVOKE ALL ON FUNCTION realm_source.tasks_legacy(uuid,bigint,uuid,jsonb,uuid[]),realm_source.focus_legacy(jsonb) FROM PUBLIC,anon,authenticated;
CREATE FUNCTION realm_source.keys(j jsonb,ks text[]) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF jsonb_typeof(j) IS DISTINCT FROM 'object' OR NOT j ?& ks OR (SELECT count(*) FROM jsonb_object_keys(j))<>cardinality(ks) THEN
 RAISE EXCEPTION 'invalid operation keys' USING ERRCODE='22023'; END IF;
END $$;
CREATE FUNCTION realm_source.expect(o uuid,k text,id text,v bigint) RETURNS realm_source.identities LANGUAGE plpgsql SET search_path='' AS $$
DECLARE r realm_source.identities; BEGIN
 SELECT * INTO r FROM realm_source.identities WHERE owner=o AND kind=k AND key=id;
 IF NOT FOUND OR v IS DISTINCT FROM r.version THEN RAISE EXCEPTION 'stale source version' USING ERRCODE='PT409'; END IF;
 RETURN r;
END $$;
CREATE FUNCTION realm_source_api.write_v1(p_owner uuid,p_request uuid,p_kind text,p_action text,p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE o uuid:=realm_source.owner(p_owner); fp text; receipt realm_source.receipts; result jsonb;
 r realm_source.identities; entry jsonb; v_imports uuid[]; sid uuid; n int; revision bigint; x jsonb;
BEGIN
 IF p_request IS NULL OR p_kind IS NULL OR p_action IS NULL OR p_payload IS NULL OR octet_length(p_payload::text)>4194304 THEN
 RAISE EXCEPTION 'invalid source request' USING ERRCODE='22023'; END IF;
 PERFORM realm_source.gate(o);
 fp:=encode(sha256(convert_to(jsonb_build_object('version',1,'kind',p_kind,'action',p_action,'payload',p_payload)::text,'UTF8')),'hex');
 SELECT * INTO receipt FROM realm_source.receipts WHERE owner=o AND request=p_request;
 IF FOUND THEN
  IF receipt.fingerprint<>fp THEN RAISE EXCEPTION 'changed retry payload' USING ERRCODE='22023'; END IF;
  RETURN receipt.result;
 END IF;
 INSERT INTO realm_source.context(xid,owner,mode) VALUES(pg_current_xact_id(),o,
 CASE WHEN p_action='import' THEN 'import' WHEN p_action='archive' THEN 'archive' ELSE 'live' END);
 IF p_kind='task' AND p_action='save' THEN
  PERFORM realm_source.keys(p_payload,ARRAY['expected','tasks','imports']);
  SELECT coalesce(array_agg(value::uuid),'{}') INTO v_imports FROM jsonb_array_elements_text(p_payload->'imports');
  UPDATE realm_source.context SET imports=v_imports WHERE xid=pg_current_xact_id() AND owner=o;
  -- Stable UUID order, not the caller's rank/order, determines transitions in a bulk save.
  SELECT coalesce(jsonb_agg(value ORDER BY value->>'id'),'[]') INTO x FROM jsonb_array_elements(p_payload->'tasks');
  result:=realm_source.tasks_legacy(o,(p_payload->>'expected')::bigint,p_request,x,v_imports);
  revision:=(result->>'revision')::bigint;
 ELSIF p_kind='focus' AND p_action='start' THEN
  PERFORM realm_source.keys(p_payload,ARRAY['id','task']); sid:=(p_payload->>'id')::uuid;
  IF NOT EXISTS(SELECT FROM public.user_tasks WHERE user_id=o AND id=(p_payload->>'task')::uuid) OR
   EXISTS(SELECT FROM realm_source.identities WHERE owner=o AND kind='focus' AND key=sid::text) THEN
   RAISE EXCEPTION 'unknown task or reused session' USING ERRCODE='22023'; END IF;
  INSERT INTO realm_source.starts VALUES(o,sid,(p_payload->>'task')::uuid,clock_timestamp());
 ELSIF p_kind='focus' AND p_action IN ('confirm','import') THEN
  PERFORM realm_source.keys(p_payload,ARRAY['entry']); entry:=p_payload->'entry';
  PERFORM realm_source.keys(entry,ARRAY['user_id','id','session_id','task_id','subtask_id','started_at','ended_at','focused_seconds','chosen_minutes','outcome','created_at']);
  PERFORM realm_source.owner((entry->>'user_id')::uuid);
  sid:=(entry->>'session_id')::uuid;
  -- Semantic identity survives new transport UUIDs and deletion. Never silently accept inflation.
  SELECT * INTO r FROM realm_source.identities WHERE owner=o AND kind='focus' AND key=sid::text;
  IF FOUND THEN
   IF r.original->>'task' IS DISTINCT FROM entry->>'task_id' OR
      (r.original->>'maximumSeconds')::int IS DISTINCT FROM (entry->>'focused_seconds')::int THEN
    RAISE EXCEPTION 'changed session identity' USING ERRCODE='22023'; END IF;
  ELSE PERFORM realm_source.focus_legacy(entry); END IF;
 ELSIF p_kind='focus' AND p_action IN ('correct','archive') THEN
  PERFORM realm_source.keys(p_payload,CASE WHEN p_action='correct' THEN ARRAY['id','version','seconds'] ELSE ARRAY['id','version'] END);
  sid:=(p_payload->>'id')::uuid;
  r:=realm_source.expect(o,'focus',sid::text,(p_payload->>'version')::bigint);
  IF p_action='archive' THEN DELETE FROM public.focus_history WHERE user_id=o AND id=sid;
  ELSE
   n:=(p_payload->>'seconds')::int;
   IF n IS NULL OR n<0 OR n>(r.original->>'maximumSeconds')::int THEN RAISE EXCEPTION 'invalid correction' USING ERRCODE='22023'; END IF;
   IF n=0 THEN
    IF EXISTS(SELECT FROM public.focus_history WHERE user_id=o AND id=sid) THEN
     DELETE FROM public.focus_history WHERE user_id=o AND id=sid;
    ELSIF r.active THEN
     PERFORM realm_source.record_change(jsonb_build_object('user_id',o,'id',sid,'task_id',r.original->>'task','focused_seconds',r.current_fact->'seconds'),'DELETE','focus_history');
    END IF;
   ELSIF EXISTS(SELECT FROM public.focus_history WHERE user_id=o AND id=sid) THEN
    UPDATE public.focus_history SET focused_seconds=n WHERE user_id=o AND id=sid;
   ELSE
    -- Minimal history restoration; private title/notes were never copied to the ledger.
    INSERT INTO public.focus_history(user_id,id,session_id,task_id,ended_at,focused_seconds,chosen_minutes)
    VALUES(o,sid,sid,(r.original->>'task')::uuid,coalesce((r.original->>'end')::timestamptz,clock_timestamp()),n,0);
   END IF;
  END IF;
 ELSIF p_kind='tip' AND p_action IN ('practice','import') THEN
  PERFORM realm_source.keys(p_payload,ARRAY['entries']);
  IF jsonb_typeof(p_payload->'entries') IS DISTINCT FROM 'array' OR jsonb_array_length(p_payload->'entries')>200 THEN RAISE EXCEPTION 'invalid tip batch' USING ERRCODE='22023'; END IF;
  FOR entry IN SELECT value FROM jsonb_array_elements(p_payload->'entries') ORDER BY value->>'id' LOOP
   PERFORM realm_source.keys(entry,ARRAY['id','tip','completedAt']);
   IF length(entry->>'id') NOT BETWEEN 1 AND 160 OR length(entry->>'tip') NOT BETWEEN 1 AND 160 THEN RAISE EXCEPTION 'invalid tip identity' USING ERRCODE='22023'; END IF;
   SELECT * INTO r FROM realm_source.identities WHERE owner=o AND kind='tip' AND key=entry->>'id';
   IF FOUND AND r.original->>'tip' IS DISTINCT FROM entry->>'tip' THEN RAISE EXCEPTION 'changed occurrence' USING ERRCODE='22023'; END IF;
   -- Deleted occurrences require an explicit versioned restoration, not an import/upsert.
   IF NOT FOUND OR NOT r.deleted THEN
    INSERT INTO public.tip_completions VALUES(o,entry->>'id',entry->>'tip',(entry->>'completedAt')::timestamptz) ON CONFLICT DO NOTHING;
   END IF;
  END LOOP;
 ELSIF p_kind='tip' AND p_action IN ('undo','restore') THEN
  PERFORM realm_source.keys(p_payload,ARRAY['id','version']);
  r:=realm_source.expect(o,'tip',p_payload->>'id',(p_payload->>'version')::bigint);
  IF p_action='undo' THEN DELETE FROM public.tip_completions WHERE user_id=o AND id=r.key;
  ELSE INSERT INTO public.tip_completions VALUES(o,r.key,r.original->>'tip',clock_timestamp()) ON CONFLICT DO NOTHING;
  END IF;
 ELSE RAISE EXCEPTION 'unapproved source operation' USING ERRCODE='22023'; END IF;
 DELETE FROM realm_source.context WHERE xid=pg_current_xact_id() AND owner=o;
 SELECT jsonb_build_object('apiVersion',1,'request',p_request,'throughSequence',seq,'taskRevision',revision)
 INTO result FROM realm_source.ingress WHERE owner=o;
 INSERT INTO realm_source.receipts VALUES(o,p_request,fp,result);
 RETURN result;
END $$;
CREATE FUNCTION realm_source_api.read_v1(p_owner uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE o uuid:=realm_source.owner(p_owner); BEGIN
 RETURN jsonb_build_object('throughSequence',coalesce((SELECT seq FROM realm_source.ingress WHERE owner=o),0),
 'tasks',public.read_tasks(o));
END $$;
CREATE FUNCTION realm_source_api.identity_v1(p_owner uuid,p_kind text,p_key text) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE o uuid:=realm_source.owner(p_owner); BEGIN
 RETURN (SELECT to_jsonb(i)-'owner' FROM realm_source.identities i WHERE owner=o AND kind=p_kind AND key=p_key);
END $$;
-- Delivery demonstration only: no reward or wallet calls, and no source transaction waits on it.
CREATE FUNCTION realm_source.drain(o uuid,limit_count int DEFAULT 100) RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE c bigint; e realm_source.events;
BEGIN
 IF limit_count NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'invalid batch'; END IF;
 INSERT INTO realm_source.consumer(owner) VALUES(o) ON CONFLICT DO NOTHING;
 SELECT cursor INTO c FROM realm_source.consumer WHERE owner=o FOR UPDATE;
 FOR e IN SELECT * FROM realm_source.events WHERE owner=o AND seq>c ORDER BY seq LIMIT limit_count LOOP
  IF e.seq<>c+1 THEN RAISE EXCEPTION 'event gap'; END IF;
  INSERT INTO realm_source.deliveries VALUES(o,e.seq,encode(sha256(convert_to(to_jsonb(e)::text,'UTF8')),'hex'));
  c:=e.seq;
 END LOOP;
 UPDATE realm_source.consumer SET cursor=c WHERE owner=o;
 RETURN c;
END $$;
GRANT USAGE ON SCHEMA realm_source_api TO authenticated;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA realm_source_api TO authenticated;
GRANT USAGE ON SCHEMA realm_source TO realm_source_worker;
GRANT EXECUTE ON FUNCTION realm_source.drain(uuid,int) TO realm_source_worker;
RESET ROLE;
-- Old RPCs participate in the same gate before they acquire collection/receipt row locks.
CREATE FUNCTION public.write_tasks(p_owner uuid,p_expected bigint,p_mutation uuid,p_tasks jsonb,p_import_ids uuid[] DEFAULT '{}') RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN PERFORM realm_source.gate(realm_source.owner(p_owner));
 RETURN realm_source.tasks_legacy(p_owner,p_expected,p_mutation,p_tasks,p_import_ids); END $$;
ALTER FUNCTION public.write_tasks(uuid,bigint,uuid,jsonb,uuid[]) OWNER TO realm_source_owner;
CREATE FUNCTION public.record_focus_session(p_entry jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN PERFORM realm_source.gate(realm_source.owner((p_entry->>'user_id')::uuid)); RETURN realm_source.focus_legacy(p_entry); END $$;
ALTER FUNCTION public.record_focus_session(jsonb) OWNER TO realm_source_owner;
REVOKE ALL ON FUNCTION public.write_tasks(uuid,bigint,uuid,jsonb,uuid[]),public.record_focus_session(jsonb) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.write_tasks(uuid,bigint,uuid,jsonb,uuid[]),public.record_focus_session(jsonb) TO authenticated;
-- Identity changes cannot strand a prior entitlement or move it to a different account.
CREATE FUNCTION realm_source.fixed_identity() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF (to_jsonb(NEW)->'user_id',to_jsonb(NEW)->'id',to_jsonb(NEW)->'session_id',
 CASE WHEN TG_TABLE_NAME='user_subtasks' THEN to_jsonb(NEW)->'task_id' END)
 IS DISTINCT FROM (to_jsonb(OLD)->'user_id',to_jsonb(OLD)->'id',to_jsonb(OLD)->'session_id',
 CASE WHEN TG_TABLE_NAME='user_subtasks' THEN to_jsonb(OLD)->'task_id' END) THEN
 RAISE EXCEPTION 'source identity is permanent' USING ERRCODE='22023'; END IF; RETURN NEW;
END $$;
ALTER FUNCTION realm_source.fixed_identity() OWNER TO realm_source_owner;
REVOKE ALL ON FUNCTION realm_source.fixed_identity() FROM PUBLIC,anon,authenticated;
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['user_tasks','user_subtasks','tip_completions','focus_history'] LOOP
 EXECUTE format('CREATE TRIGGER fixed_source_identity BEFORE UPDATE ON public.%I FOR EACH ROW EXECUTE FUNCTION realm_source.fixed_identity()',t);
 END LOOP;
END $$;
COMMIT;
