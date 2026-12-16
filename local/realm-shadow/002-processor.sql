\set ON_ERROR_STOP on
BEGIN;
SET ROLE realm8_engine;
-- Map a trusted canonical event to the unchanged Stage 8B.1 policy. The parent anchor is an
-- ineligible task reference, distinct from an actual completion entitlement for that task.
CREATE FUNCTION realm_shadow.apply(p uuid,e realm_source.events) RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $$
DECLARE r realm_shadow.projections; f realm8.facts; old_version bigint; a jsonb:='[]'; payload jsonb;
 k text; eligible boolean; active boolean; secs int; evidence realm_source.shadow_focus_evidence; parent text;
BEGIN
 SELECT * INTO STRICT r FROM realm_shadow.projections WHERE id=p;
 IF e.schema_version<>1 OR e.kind NOT IN ('task','tip','focus','subtask') OR e.source_version<1
 OR e.transition NOT IN ('created','changed','completed','restored','corrected','archived')
 OR NOT isfinite(e.accepted_at) OR NOT e.fact ?& ARRAY['eligible','active','deleted','original','current'] THEN
  RAISE EXCEPTION 'unsupported canonical event' USING ERRCODE='22023'; END IF;
 SELECT version INTO old_version FROM realm_shadow.mapped WHERE projection=p AND kind=e.kind AND key=e.key;
 IF old_version IS NOT NULL AND e.source_version<>old_version+1 THEN RAISE EXCEPTION 'source version gap' USING ERRCODE='PT409'; END IF;
 eligible:=(e.fact->>'eligible')::boolean; active:=(e.fact->>'active')::boolean;
 SELECT * INTO f FROM realm8.facts WHERE owner=p AND kind=e.kind AND key=e.key;
 IF e.kind IN ('task','tip') THEN
  IF f.key IS NULL AND eligible THEN
   IF NOT active OR e.provenance<>'api_v1' OR e.transition NOT IN ('completed','created') THEN
    RAISE EXCEPTION 'missing eligible origin' USING ERRCODE='22023'; END IF;
   k:=e.kind; payload:=jsonb_build_object('id',e.key);
   IF k='tip' THEN payload:=payload||jsonb_build_object('tip',e.fact#>>'{original,tip}'); END IF;
  ELSIF f.key IS NOT NULL AND f.active<>active THEN
   k:=e.kind||'_correct'; payload:=jsonb_build_object('id',e.key,'active',active,'version',f.version);
  END IF;
 ELSIF e.kind='focus' THEN
  IF f.key IS NULL AND old_version IS NULL THEN
   SELECT * INTO evidence FROM realm_source.shadow_focus_evidence WHERE owner=e.owner AND key=e.key AND seq=e.seq;
   eligible:=CASE WHEN r.variant='strict' THEN eligible ELSE
    coalesce(evidence.live AND evidence.owned_task AND e.provenance='api_v1',false) END;
   IF eligible AND active THEN
    parent:=realm_shadow.anchor(e.fact#>>'{original,task}');
    -- A reserved text reference cannot collide with a client-chosen completion UUID.
    -- This bridge-owned ineligible fact cannot issue a grant or satisfy weekly support.
    INSERT INTO realm8.facts(owner,kind,key,day,week,active,eligible,original)
    SELECT p,'task',parent,(e.accepted_at AT TIME ZONE zone)::date,
      date_trunc('week',e.accepted_at AT TIME ZONE zone)::date,false,false,
      jsonb_build_object('sourceTask',e.fact#>>'{original,task}') FROM realm8.accounts WHERE owner=p
    ON CONFLICT DO NOTHING;
    a:=a||jsonb_build_array(jsonb_build_object('kind','task_reference','id',parent));
    k:='focus'; payload:=jsonb_build_object('id',e.key,'task',parent,'seconds',(e.fact#>>'{original,maximumSeconds}')::int,
     'start',CASE WHEN r.variant='strict' THEN (e.fact#>>'{original,start}')::timestamptz ELSE evidence.started_at END,
     'end',CASE WHEN r.variant='strict' THEN (e.fact#>>'{original,end}')::timestamptz ELSE evidence.ended_at END);
   END IF;
  ELSIF f.key IS NOT NULL THEN
   secs:=CASE WHEN active THEN (e.fact#>>'{current,seconds}')::int ELSE 0 END;
   IF secs<>f.seconds AND f.eligible THEN
    k:='focus_correct'; payload:=jsonb_build_object('id',e.key,'seconds',secs,'version',f.version);
   END IF;
  END IF;
 END IF;
 IF k IS NOT NULL THEN
  PERFORM realm8.apply_event(p,k,payload,e.accepted_at);
  a:=a||jsonb_build_array(jsonb_build_object('kind',k,'payload',payload));
 END IF;
 IF e.transition='archived' AND f.key IS NOT NULL AND NOT f.archived THEN
  -- An archive changes visibility, never the already admitted reward.
  SELECT * INTO f FROM realm8.facts WHERE owner=p AND kind=e.kind AND key=e.key;
  PERFORM realm8.apply_event(p,'archive',jsonb_build_object('id',e.key,'kind',e.kind,'version',f.version),e.accepted_at);
  a:=a||jsonb_build_array(jsonb_build_object('kind','archive','id',e.key));
 END IF;
 INSERT INTO realm_shadow.mapped VALUES(p,e.kind,e.key,e.source_version)
 ON CONFLICT(projection,kind,key) DO UPDATE SET version=excluded.version;
 RETURN a;
END $$;
CREATE FUNCTION realm_shadow.run(p uuid,batch int DEFAULT 16) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE r realm_shadow.projections; e realm_source.events; delivered text; actual text; evidence jsonb;
 actions jsonb; code text; n int:=0; previous_time timestamptz; latest jsonb;
BEGIN
 IF batch IS NULL OR batch NOT BETWEEN 1 AND 32 THEN RAISE EXCEPTION 'bounded batch required' USING ERRCODE='22023'; END IF;
 SELECT * INTO STRICT r FROM realm_shadow.projections WHERE id=p FOR UPDATE;
 PERFORM 1 FROM realm8.state WHERE owner=p FOR UPDATE;
 IF r.paused THEN RETURN jsonb_build_object('cursor',r.cursor,'paused',true,'processed',0); END IF;
 LOOP
  EXIT WHEN n=batch;
  SELECT * INTO e FROM realm_source.events WHERE owner=r.source_owner AND seq=r.cursor+1;
  EXIT WHEN NOT FOUND;
  SELECT digest INTO delivered FROM realm_source.deliveries WHERE owner=e.owner AND seq=e.seq;
  EXIT WHEN NOT FOUND;
  BEGIN
   actual:=encode(sha256(convert_to(to_jsonb(e)::text,'UTF8')),'hex');
   IF delivered<>actual THEN RAISE EXCEPTION 'delivery digest mismatch' USING ERRCODE='23514'; END IF;
   PERFORM realm8.assert_state(p);
   SELECT state INTO STRICT latest FROM realm8.audit_headers WHERE owner=p ORDER BY revision DESC LIMIT 1;
   IF latest<>realm8.snapshot(p) OR (latest->>'cursor')::bigint<>r.cursor
    OR EXISTS(SELECT FROM realm8.audit_pending WHERE owner=p) THEN
    RAISE EXCEPTION 'projection drift' USING ERRCODE='23514'; END IF;
   SELECT accepted_at INTO previous_time FROM realm_source.events WHERE owner=e.owner AND seq=e.seq-1;
   IF e.accepted_at<previous_time THEN RAISE EXCEPTION 'nonmonotonic event time' USING ERRCODE='22023'; END IF;
   SELECT to_jsonb(x) INTO evidence FROM realm_source.shadow_focus_evidence x WHERE owner=e.owner AND key=e.key AND seq=e.seq;
   actions:=realm_shadow.apply(p,e);
   UPDATE realm8.state SET revision=revision+1,cursor=e.seq WHERE owner=p;
   PERFORM realm8.audit(p,'shadow-event',jsonb_build_object('event',to_jsonb(e),'evidence',evidence,'variant',r.variant,'handler',1));
   INSERT INTO realm_shadow.receipts VALUES(p,e.seq,1,actual,encode(sha256(convert_to(coalesce(evidence,'null')::text,'UTF8')),'hex'),actions);
   UPDATE realm_shadow.projections SET cursor=e.seq,failures=0 WHERE id=p;
  EXCEPTION WHEN OTHERS THEN
   GET STACKED DIAGNOSTICS code=RETURNED_SQLSTATE;
   UPDATE realm_shadow.projections SET failures=failures+1,paused=failures+1>=3 WHERE id=p RETURNING * INTO r;
   INSERT INTO realm_shadow.failures(projection,seq,attempt,code) VALUES(p,e.seq,r.failures,code);
   RETURN jsonb_build_object('cursor',r.cursor,'paused',r.paused,'processed',n,'failedSequence',e.seq,'code',code);
  END;
  r.cursor:=e.seq; n:=n+1;
 END LOOP;
 RETURN jsonb_build_object('cursor',r.cursor,'paused',false,'processed',n);
END $$;
CREATE FUNCTION realm_shadow.diagnostics(p uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT jsonb_build_object('cursor',r.cursor,'pending',coalesce(i.seq,0)-r.cursor,
 'deliveredPending',(SELECT count(*) FROM realm_source.deliveries WHERE owner=r.source_owner AND seq>r.cursor),
 'lagSeconds',greatest(0,extract(epoch FROM now()-(SELECT accepted_at FROM realm_source.events WHERE owner=r.source_owner AND seq=r.cursor+1)))::bigint,
 'attempts',r.failures,'paused',r.paused,
 'lastFailure',(SELECT jsonb_build_object('sequence',seq,'code',code) FROM realm_shadow.failures WHERE projection=p ORDER BY id DESC LIMIT 1),
 'drift',((SELECT state FROM realm8.audit_headers WHERE owner=p ORDER BY revision DESC LIMIT 1) IS DISTINCT FROM realm8.snapshot(p))
  OR EXISTS(SELECT FROM realm8.audit_pending WHERE owner=p))
 FROM realm_shadow.projections r LEFT JOIN realm_source.ingress i ON i.owner=r.source_owner WHERE r.id=p
$$;
GRANT USAGE ON SCHEMA realm_shadow TO realm_shadow_worker;
GRANT EXECUTE ON FUNCTION realm_shadow.run(uuid,int),realm_shadow.diagnostics(uuid) TO realm_shadow_worker;
RESET ROLE;
COMMIT;
