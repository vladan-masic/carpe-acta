\set ON_ERROR_STOP on
BEGIN;
SET ROLE realm8_engine;
-- Caller already holds the owner's state row lock. A semantic identity freezes even zero grants.
CREATE FUNCTION realm8.entitle(o uuid,k text,d date,w date,nominal int,bonus boolean DEFAULT false) RETURNS void
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE u int; repayment int; n int; r record; p realm8.policy;
BEGIN
 IF EXISTS(SELECT FROM realm8.entitlements WHERE owner=o AND key=k) THEN RETURN; END IF;
 SELECT * INTO STRICT p FROM realm8.policy WHERE realm8.policy.id='pilot-1';
 INSERT INTO realm8.periods(owner,kind,day) VALUES(o,'day',d),(o,'week',w) ON CONFLICT DO NOTHING;
 SELECT least(nominal,p.week_units-wk.units,CASE WHEN bonus THEN nominal ELSE p.day_units-dy.units END)
 INTO u FROM realm8.periods dy,realm8.periods wk WHERE dy.owner=o AND dy.kind='day' AND dy.day=d AND wk.owner=o AND wk.kind='week' AND wk.day=w;
 INSERT INTO realm8.entitlements(owner,key,day,week,coins,xp,active,policy) VALUES(o,k,d,w,u*2,u,true,p.id);
 UPDATE realm8.periods SET units=units+u WHERE owner=o AND ((kind='week' AND day=w) OR (kind='day' AND day=d AND NOT bonus));
 SELECT least(u,coalesce(sum(debt),0)) INTO repayment FROM realm8.cycles WHERE owner=o AND NOT closed;
 UPDATE realm8.state SET wallet=wallet+u*2-repayment,xp=xp+u WHERE owner=o;
 FOR r IN SELECT * FROM realm8.cycles WHERE owner=o AND NOT closed AND debt>0 ORDER BY ordinal,key LOOP
  n:=least(repayment,r.debt); EXIT WHEN n=0;
  UPDATE realm8.cycles SET debt=debt-n,recovered=recovered+n WHERE owner=o AND key=r.key AND cycle=r.cycle;
  INSERT INTO realm8.allocations VALUES(o,k,r.key,r.cycle,n);
  repayment:=repayment-n;
 END LOOP;
END $$;
CREATE FUNCTION realm8.toggle(o uuid,k text,desired boolean) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE e realm8.entitlements; n bigint; r realm8.cycles;
BEGIN
 SELECT * INTO e FROM realm8.entitlements WHERE owner=o AND key=k;
 IF NOT FOUND OR e.active=desired THEN RETURN; END IF;
 IF NOT desired THEN
  SELECT least(wallet,e.coins) INTO n FROM realm8.state WHERE owner=o;
  UPDATE realm8.state SET wallet=wallet-n,xp=xp-e.xp WHERE owner=o;
  UPDATE realm8.entitlements SET active=false,cycle=cycle+1 WHERE owner=o AND key=k;
  INSERT INTO realm8.cycles(owner,key,cycle,debt,recovered) VALUES(o,k,e.cycle+1,e.coins-n,n);
 ELSE
  SELECT * INTO STRICT r FROM realm8.cycles WHERE owner=o AND key=k AND NOT closed;
  UPDATE realm8.state SET wallet=wallet+r.recovered,xp=xp+e.xp WHERE owner=o;
  UPDATE realm8.cycles SET debt=0,closed=true WHERE owner=o AND key=k AND cycle=r.cycle;
  UPDATE realm8.entitlements SET active=true WHERE owner=o AND key=k;
 END IF;
END $$;
CREATE FUNCTION realm8.support(o uuid,d date,w date) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE valid boolean; k text:='support:'||w; p realm8.policy;
BEGIN
 SELECT * INTO STRICT p FROM realm8.policy WHERE realm8.policy.id='pilot-1';
 valid:=EXISTS(SELECT FROM realm8.facts WHERE owner=o AND week=w AND kind='task' AND eligible AND active)
 OR EXISTS(SELECT day FROM realm8.facts WHERE owner=o AND week=w AND kind='focus' AND eligible GROUP BY day HAVING sum(seconds)>=p.focus_seconds[1]);
 IF valid THEN PERFORM realm8.entitle(o,k,d,w,p.support_units,true); END IF;
 PERFORM realm8.toggle(o,k,valid);
END $$;
CREATE FUNCTION realm8.focus_reconcile(o uuid,d date,w date) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE total bigint; threshold int; k text; p realm8.policy;
BEGIN
 SELECT * INTO STRICT p FROM realm8.policy WHERE realm8.policy.id='pilot-1';
 SELECT coalesce(sum(seconds),0) INTO total FROM realm8.facts WHERE owner=o AND kind='focus' AND day=d AND eligible;
 FOREACH threshold IN ARRAY p.focus_seconds LOOP
  k:='focus:'||d||':'||threshold;
  IF total>=threshold THEN PERFORM realm8.entitle(o,k,d,w,p.focus_units); END IF;
  PERFORM realm8.toggle(o,k,total>=threshold);
 END LOOP;
 PERFORM realm8.support(o,d,w);
END $$;
-- Trusted canonical events only. Browser credentials cannot invoke enqueue or choose acceptance time/origin.
CREATE FUNCTION realm8_api.enqueue_fixture(o uuid,request_id uuid,k text,p jsonb,t timestamptz) RETURNS bigint
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a realm8.accounts; old realm8.events; n bigint;
BEGIN
 IF pg_column_size(p)>16384 OR jsonb_typeof(p)<>'object' OR t IS NULL OR NOT isfinite(t) OR request_id IS NULL THEN RAISE EXCEPTION 'invalid event' USING ERRCODE='22023'; END IF;
 SELECT * INTO STRICT a FROM realm8.accounts WHERE owner=o FOR UPDATE;
 SELECT * INTO old FROM realm8.events WHERE owner=o AND request=request_id;
 IF FOUND THEN
  IF old.kind<>k OR old.payload<>p OR old.accepted_at<>t THEN RAISE EXCEPTION 'altered retry' USING ERRCODE='22023'; END IF;
  RETURN old.seq;
 END IF;
 IF t<a.cutover OR t<coalesce(a.accepted_at,a.cutover) THEN RAISE EXCEPTION 'noncanonical acceptance time' USING ERRCODE='22023'; END IF;
 IF k NOT IN ('task','task_correct','tip','tip_correct','focus','focus_correct','archive','historical_task') THEN
 RAISE EXCEPTION 'unknown event' USING ERRCODE='22023'; END IF;
 n:=a.ingress+1;
 INSERT INTO realm8.events VALUES(o,n,request_id,k,p,t);
 UPDATE realm8.accounts SET ingress=n,accepted_at=t WHERE owner=o;
 RETURN n;
END $$;
CREATE FUNCTION realm8.apply_event(o uuid,k text,p jsonb,t timestamptz) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE d date; w date; z text; id text; f realm8.facts; rank int; pol realm8.policy;
 v boolean; ok boolean; start_at timestamptz; end_at timestamptz; secs int; slot text; cat text;
BEGIN
 SELECT zone INTO z FROM realm8.accounts WHERE owner=o;
 d:=(t AT TIME ZONE z)::date; w:=date_trunc('week',d::timestamp)::date;
 SELECT * INTO STRICT pol FROM realm8.policy WHERE realm8.policy.id='pilot-1';
 id:=realm8.ident(p->>'id');
 IF k IN ('task','historical_task') THEN
  PERFORM realm8.keys(p,ARRAY['id']); IF id<>(id::uuid)::text THEN RAISE EXCEPTION 'noncanonical UUID' USING ERRCODE='22023'; END IF;
  SELECT * INTO f FROM realm8.facts WHERE owner=o AND kind='task' AND key=id;
  IF FOUND THEN
   IF k='historical_task' THEN RETURN; END IF;
   -- A repeat "complete" cannot silently override a newer correction. Restore is versioned.
   RETURN;
  END IF;
  ok:=k='task';
  INSERT INTO realm8.facts(owner,kind,key,day,week,active,eligible,original) VALUES(o,'task',id,d,w,true,ok,p);
  IF ok THEN
   INSERT INTO realm8.periods(owner,kind,day) VALUES(o,'day',d),(o,'week',w) ON CONFLICT DO NOTHING;
   UPDATE realm8.periods SET tasks=tasks+1 WHERE owner=o AND kind='day' AND day=d RETURNING tasks INTO rank;
   PERFORM realm8.entitle(o,'task:'||id,d,w,coalesce(pol.task_units[rank],0));
   PERFORM realm8.support(o,d,w);
  END IF;
 ELSIF k IN ('task_correct','tip_correct') THEN
  PERFORM realm8.keys(p,ARRAY['id','active','version']);
  IF jsonb_typeof(p->'active')<>'boolean' THEN RAISE EXCEPTION 'invalid active' USING ERRCODE='22023'; END IF;
  SELECT * INTO STRICT f FROM realm8.facts WHERE owner=o AND kind=split_part(k,'_',1) AND key=id;
  IF f.version<>realm8.n(p->'version') THEN RAISE EXCEPTION 'source conflict' USING ERRCODE='PT409'; END IF;
  v:=(p->>'active')::boolean;
  UPDATE realm8.facts SET active=v,version=version+1 WHERE owner=o AND kind=f.kind AND key=id;
  IF f.eligible THEN
   slot:=CASE WHEN f.kind='task' THEN 'task:'||id ELSE 'tip:'||f.week||':'||(f.original->>'tip') END;
   PERFORM realm8.toggle(o,slot,v);
   IF f.kind='task' THEN PERFORM realm8.support(o,f.day,f.week); END IF;
  END IF;
 ELSIF k='tip' THEN
  PERFORM realm8.keys(p,ARRAY['id','tip']); cat:=p->>'tip';
  IF NOT EXISTS(SELECT FROM realm8.tip_catalog WHERE realm8.tip_catalog.id=cat) THEN RAISE EXCEPTION 'unknown tip' USING ERRCODE='22023'; END IF;
  SELECT * INTO f FROM realm8.facts WHERE owner=o AND kind='tip' AND key=id;
  IF FOUND THEN
   IF f.original<>p THEN RAISE EXCEPTION 'changed occurrence' USING ERRCODE='22023'; END IF; RETURN;
  END IF;
  INSERT INTO realm8.periods(owner,kind,day) VALUES(o,'day',d),(o,'week',w) ON CONFLICT DO NOTHING;
  slot:='tip:'||w||':'||cat;
  SELECT dy.tips<pol.tip_days AND wk.tips<pol.tip_weeks AND NOT EXISTS(SELECT FROM realm8.entitlements WHERE owner=o AND key=slot)
   INTO ok FROM realm8.periods dy,realm8.periods wk WHERE dy.owner=o AND dy.kind='day' AND dy.day=d AND wk.owner=o AND wk.kind='week' AND wk.day=w;
  INSERT INTO realm8.facts(owner,kind,key,day,week,active,eligible,original) VALUES(o,'tip',id,d,w,true,ok,p);
  IF ok THEN
   UPDATE realm8.periods SET tips=tips+1 WHERE owner=o AND ((kind='day' AND day=d) OR (kind='week' AND day=w));
   PERFORM realm8.entitle(o,slot,d,w,pol.tip_units);
  END IF;
 ELSIF k='focus' THEN
  PERFORM realm8.keys(p,ARRAY['id','task','start','end','seconds']); IF id<>(id::uuid)::text THEN RAISE EXCEPTION 'noncanonical UUID' USING ERRCODE='22023'; END IF;
  SELECT * INTO f FROM realm8.facts WHERE owner=o AND kind='focus' AND key=id;
  IF FOUND THEN IF f.original<>p THEN RAISE EXCEPTION 'changed session' USING ERRCODE='22023'; END IF; RETURN; END IF;
  start_at:=(p->>'start')::timestamptz; end_at:=(p->>'end')::timestamptz; secs:=realm8.n(p->'seconds')::int;
  IF secs IS NULL OR secs NOT BETWEEN 1 AND 43200 THEN RAISE EXCEPTION 'invalid duration' USING ERRCODE='22023'; END IF;
  -- A task can be registered as historical/open fixture; focus never completes it.
  ok:=start_at IS NOT NULL AND end_at IS NOT NULL AND start_at<end_at AND end_at<=t AND end_at>=t-interval '7 days'
   AND extract(epoch FROM end_at-start_at) BETWEEN secs AND 43200
   AND EXISTS(SELECT FROM realm8.facts WHERE owner=o AND kind='task' AND key=p->>'task')
   AND NOT EXISTS(SELECT FROM realm8.facts WHERE owner=o AND kind='focus' AND eligible
     AND start_at<(original->>'end')::timestamptz AND end_at>(original->>'start')::timestamptz);
  INSERT INTO realm8.facts(owner,kind,key,day,week,active,eligible,original,seconds)
   VALUES(o,'focus',id,d,w,true,coalesce(ok,false),p,CASE WHEN ok THEN secs ELSE 0 END);
  PERFORM realm8.focus_reconcile(o,d,w);
 ELSIF k='focus_correct' THEN
  PERFORM realm8.keys(p,ARRAY['id','seconds','version']); secs:=realm8.n(p->'seconds')::int;
  SELECT * INTO STRICT f FROM realm8.facts WHERE owner=o AND kind='focus' AND key=id;
  IF f.version<>realm8.n(p->'version') THEN RAISE EXCEPTION 'source conflict' USING ERRCODE='PT409'; END IF;
  IF secs IS NULL OR secs<0 OR secs>(f.original->>'seconds')::int THEN RAISE EXCEPTION 'invalid correction' USING ERRCODE='22023'; END IF;
  UPDATE realm8.facts SET seconds=CASE WHEN eligible THEN secs ELSE 0 END,active=secs>0,version=version+1 WHERE owner=o AND kind='focus' AND key=id;
  PERFORM realm8.focus_reconcile(o,f.day,f.week);
 ELSIF k='archive' THEN
  PERFORM realm8.keys(p,ARRAY['id','kind','version']);
  SELECT * INTO STRICT f FROM realm8.facts WHERE owner=o AND kind=p->>'kind' AND key=id;
  IF f.version<>realm8.n(p->'version') THEN RAISE EXCEPTION 'source conflict' USING ERRCODE='PT409'; END IF;
  UPDATE realm8.facts SET archived=true,version=version+1 WHERE owner=o AND kind=f.kind AND key=id;
 ELSE RAISE EXCEPTION 'invalid event' USING ERRCODE='22023'; END IF;
END $$;
CREATE FUNCTION realm8.process(o uuid) RETURNS jsonb LANGUAGE plpgsql SET search_path='' AS $$
DECLARE s realm8.state; e realm8.events;
BEGIN
 SELECT * INTO STRICT s FROM realm8.state WHERE owner=o FOR UPDATE;
 FOR e IN SELECT * FROM realm8.events WHERE owner=o AND seq>s.cursor ORDER BY seq LIMIT 100 LOOP
  PERFORM realm8.apply_event(o,e.kind,e.payload,e.accepted_at);
  UPDATE realm8.state SET revision=revision+1,cursor=e.seq WHERE owner=o;
  PERFORM realm8.audit(o,'event',jsonb_build_object('seq',e.seq,'kind',e.kind,'payload',e.payload,'acceptedAt',e.accepted_at));
 END LOOP;
 RETURN realm8.snapshot(o);
END $$;
CREATE FUNCTION realm8_api.refresh() RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN RETURN realm8.process(realm8.owner()); END $$;
CREATE FUNCTION realm8_api.read() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$ SELECT realm8.snapshot(realm8.owner()) $$;
RESET ROLE;
COMMIT;
