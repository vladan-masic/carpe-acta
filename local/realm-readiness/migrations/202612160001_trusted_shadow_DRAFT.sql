-- REVIEW DRAFT ONLY. Not in supabase/migrations. No automatic installer.
BEGIN;
SET LOCAL lock_timeout='5s';
SET LOCAL statement_timeout='120s';

-- No personal content is returned. A failed preflight rolls the entire installation back.
DO $$ BEGIN
 IF to_regclass('public.realm_villages') IS NULL OR to_regprocedure('public.write_realm(uuid,bigint,uuid,integer,jsonb)') IS NULL
 OR to_regprocedure('public.write_tasks(uuid,bigint,uuid,jsonb,uuid[])') IS NULL
 OR to_regprocedure('public.record_focus_session(jsonb)') IS NULL THEN RAISE EXCEPTION 'Required V1 schema missing'; END IF;
 IF EXISTS(SELECT FROM pg_namespace WHERE nspname IN ('realm8','realm_source','realm_shadow','realm_ops','realm_checkpoint')) THEN
 RAISE EXCEPTION 'Draft already installed or namespace collision'; END IF;
 IF NOT EXISTS(SELECT FROM pg_roles WHERE rolname='service_role') THEN RAISE EXCEPTION 'Supabase service role missing'; END IF;
END $$;
-- Installation fences all legacy source writes and V1 saves while backfill/trigger changes commit.
-- Lock acquisition is bounded; retry the whole migration during a quiet window after lock timeout.
LOCK TABLE public.user_tasks,public.user_subtasks,public.task_collections,public.focus_history,
 public.focus_history_receipts,public.tip_completions,public.realm_villages,public.realm_operations IN ACCESS EXCLUSIVE MODE;
DO $$ BEGIN
 IF EXISTS(SELECT FROM public.tip_completions WHERE length(id)>160 OR length(tip_id)>160 OR octet_length(jsonb_build_object('tip',tip_id,'done',true)::text)>4096) THEN
 RAISE EXCEPTION 'Unsupported historical identifiers: preserve records and stop installation' USING ERRCODE='22023'; END IF;
END $$;

DO $$ BEGIN IF NOT EXISTS(SELECT FROM pg_proc WHERE oid='public.write_tasks(uuid,bigint,uuid,jsonb,uuid[])'::regprocedure AND encode(sha256(convert_to(prosrc,'UTF8')),'hex')='2b3eb6681b392e4b8a8400deb23b021905fb1ac1f12b21f4286ed596758ede8e' AND prosecdef=false) THEN RAISE EXCEPTION 'Existing RPC differs from reviewed baseline: write_tasks'; END IF; END $$;

DO $$ BEGIN IF NOT EXISTS(SELECT FROM pg_proc WHERE oid='public.record_focus_session(jsonb)'::regprocedure AND encode(sha256(convert_to(prosrc,'UTF8')),'hex')='a014e533abe2598c12244ddd6b05236f35ccbeecf835760a07643cdde74587b3' AND prosecdef=false) THEN RAISE EXCEPTION 'Existing RPC differs from reviewed baseline: record_focus_session'; END IF; END $$;

DO $$ BEGIN IF NOT EXISTS(SELECT FROM pg_proc WHERE oid='public.write_realm(uuid,bigint,uuid,integer,jsonb)'::regprocedure AND encode(sha256(convert_to(prosrc,'UTF8')),'hex')='71eba8c00a87f5de1f493407438af071d01377c1f525ddd407daf2bfe945a349' AND prosecdef=true) THEN RAISE EXCEPTION 'Existing RPC differs from reviewed baseline: write_realm'; END IF; END $$;

-- LOCAL ONLY. Intentionally outside supabase/migrations; never run against a hosted database.
CREATE ROLE realm8_engine NOLOGIN NOSUPERUSER NOBYPASSRLS;
CREATE SCHEMA realm8 AUTHORIZATION realm8_engine;
SET ROLE realm8_engine;
ALTER DEFAULT PRIVILEGES IN SCHEMA realm8 REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
CREATE DOMAIN realm8.amount AS bigint CHECK (VALUE BETWEEN 0 AND 9007199254740991);
CREATE TABLE realm8.policy (
 id text PRIMARY KEY CHECK(id='pilot-1'), version int NOT NULL CHECK(version=1),
 task_units int[] NOT NULL, focus_seconds int[] NOT NULL, focus_units int NOT NULL,
 tip_units int NOT NULL, support_units int NOT NULL, day_units int NOT NULL, week_units int NOT NULL,
 tip_days int NOT NULL, tip_weeks int NOT NULL, start_days int CHECK(start_days IS NULL)
);
INSERT INTO realm8.policy VALUES ('pilot-1',1,ARRAY[4,2,1],ARRAY[120,600,1500],2,1,6,12,40,1,3,NULL);
CREATE TABLE realm8.accounts (
 owner uuid PRIMARY KEY, zone text NOT NULL DEFAULT 'UTC',
 ingress bigint NOT NULL DEFAULT 0 CHECK(ingress>=0), accepted_at timestamptz,
 cutover timestamptz NOT NULL
);
-- Trusted, validated local source snapshot. No browser insert or replacement endpoint.
CREATE TABLE realm8.state (
 owner uuid PRIMARY KEY REFERENCES realm8.accounts, revision realm8.amount NOT NULL DEFAULT 0,
 cursor realm8.amount NOT NULL DEFAULT 0, opening realm8.amount NOT NULL, opening_xp realm8.amount NOT NULL,
 wallet realm8.amount NOT NULL, xp realm8.amount NOT NULL, spent realm8.amount NOT NULL DEFAULT 0,
 world jsonb NOT NULL, policy text NOT NULL REFERENCES realm8.policy, baseline jsonb NOT NULL,
 baseline_digest text NOT NULL, activated_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE TABLE realm8.periods (
 owner uuid REFERENCES realm8.state, kind text CHECK(kind IN ('day','week')), day date,
 units int NOT NULL DEFAULT 0 CHECK(units>=0 AND units<=40),
 tasks int NOT NULL DEFAULT 0 CHECK(tasks>=0), tips int NOT NULL DEFAULT 0 CHECK(tips BETWEEN 0 AND 3),
 PRIMARY KEY(owner,kind,day), CHECK(kind<>'day' OR units<=12)
);
CREATE TABLE realm8.facts (
 owner uuid REFERENCES realm8.state, kind text, key text, day date NOT NULL, week date NOT NULL,
 active boolean NOT NULL, eligible boolean NOT NULL, archived boolean NOT NULL DEFAULT false,
 original jsonb NOT NULL, seconds int NOT NULL DEFAULT 0 CHECK(seconds>=0),
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 PRIMARY KEY(owner,kind,key)
);
CREATE TABLE realm8.entitlements (
 owner uuid REFERENCES realm8.state, key text, day date NOT NULL, week date NOT NULL,
 coins int NOT NULL CHECK(coins BETWEEN 0 AND 24 AND coins%2=0), xp int NOT NULL CHECK(xp=coins/2),
 active boolean NOT NULL, cycle int NOT NULL DEFAULT 0 CHECK(cycle>=0),
 policy text NOT NULL REFERENCES realm8.policy, PRIMARY KEY(owner,key)
);
CREATE TABLE realm8.cycles (
 owner uuid, key text, cycle int, ordinal bigint GENERATED ALWAYS AS IDENTITY,
 debt int NOT NULL CHECK(debt>=0), recovered int NOT NULL CHECK(recovered>=0), closed boolean NOT NULL DEFAULT false,
 PRIMARY KEY(owner,key,cycle), FOREIGN KEY(owner,key) REFERENCES realm8.entitlements,
 CHECK(NOT closed OR debt=0)
);
CREATE UNIQUE INDEX one_open_cycle ON realm8.cycles(owner,key) WHERE NOT closed;
CREATE TABLE realm8.allocations (
 owner uuid, donor text, target text, cycle int, amount int NOT NULL CHECK(amount>0),
 PRIMARY KEY(owner,donor,target,cycle), FOREIGN KEY(owner,donor) REFERENCES realm8.entitlements,
 FOREIGN KEY(owner,target,cycle) REFERENCES realm8.cycles
);
CREATE TABLE realm8.catalog (kind text, id text, value jsonb NOT NULL, PRIMARY KEY(kind,id));
CREATE TABLE realm8.tip_catalog (id text PRIMARY KEY);

CREATE FUNCTION realm8.immutable() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN RAISE EXCEPTION 'immutable record' USING ERRCODE='23514'; END $$;
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['policy','allocations','catalog','tip_catalog'] LOOP
 EXECUTE format('CREATE TRIGGER immutable BEFORE UPDATE OR DELETE ON realm8.%I FOR EACH ROW EXECUTE FUNCTION realm8.immutable()',t);
 END LOOP;
END $$;
CREATE FUNCTION realm8.frozen_entitlement() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF (to_jsonb(NEW)-ARRAY['active','cycle']) IS DISTINCT FROM (to_jsonb(OLD)-ARRAY['active','cycle']) THEN
 RAISE EXCEPTION 'original entitlement is immutable' USING ERRCODE='23514'; END IF; RETURN NEW;
END $$;
CREATE TRIGGER frozen BEFORE UPDATE ON realm8.entitlements FOR EACH ROW EXECUTE FUNCTION realm8.frozen_entitlement();
CREATE TRIGGER no_delete BEFORE DELETE ON realm8.entitlements FOR EACH ROW EXECUTE FUNCTION realm8.immutable();
CREATE FUNCTION realm8.frozen_fact() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF (to_jsonb(NEW)-ARRAY['active','archived','seconds','version']) IS DISTINCT FROM
    (to_jsonb(OLD)-ARRAY['active','archived','seconds','version']) OR NEW.version<>OLD.version+1 THEN
 RAISE EXCEPTION 'immutable source identity or stale version' USING ERRCODE='23514'; END IF;
 IF NEW.kind='focus' AND (NEW.seconds>(NEW.original->>'seconds')::int OR (NOT NEW.eligible AND NEW.seconds<>0)) THEN
 RAISE EXCEPTION 'invalid focus projection' USING ERRCODE='23514'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER frozen_fact BEFORE UPDATE ON realm8.facts FOR EACH ROW EXECUTE FUNCTION realm8.frozen_fact();
CREATE TRIGGER no_delete BEFORE DELETE ON realm8.facts FOR EACH ROW EXECUTE FUNCTION realm8.immutable();
CREATE TRIGGER no_delete BEFORE DELETE ON realm8.cycles FOR EACH ROW EXECUTE FUNCTION realm8.immutable();
CREATE TRIGGER no_delete BEFORE DELETE ON realm8.periods FOR EACH ROW EXECUTE FUNCTION realm8.immutable();
CREATE FUNCTION realm8.keys(j jsonb, required text[]) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF jsonb_typeof(j) IS DISTINCT FROM 'object' OR NOT j ?& required OR
 (SELECT count(*) FROM jsonb_object_keys(j))<>cardinality(required) THEN
 RAISE EXCEPTION 'invalid object keys' USING ERRCODE='22023'; END IF;
END $$;
CREATE FUNCTION realm8.ident(s text) RETURNS text LANGUAGE plpgsql SET search_path='' AS $$
BEGIN IF s IS NULL OR length(s) NOT BETWEEN 1 AND 160 THEN RAISE EXCEPTION 'invalid identity' USING ERRCODE='22023'; END IF; RETURN s; END $$;
CREATE FUNCTION realm8.snapshot(o uuid) RETURNS jsonb LANGUAGE sql STABLE SET search_path='' AS $$
 SELECT jsonb_build_object('version',2,'revision',s.revision,'cursor',s.cursor,'wallet',s.wallet,'xp',s.xp,'spent',s.spent,
 'adjustment',(SELECT coalesce(sum(debt),0) FROM realm8.cycles WHERE owner=o AND NOT closed),
 'world',s.world,'legacy',jsonb_build_object('coins',s.opening,'xp',s.opening_xp,'digest',s.baseline_digest)) FROM realm8.state s WHERE owner=o
$$;
CREATE FUNCTION realm8.assert_state(o uuid) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE s realm8.state; d bigint; c bigint; x bigint; gross bigint;
BEGIN
 SELECT * INTO STRICT s FROM realm8.state WHERE owner=o;
 SELECT coalesce(sum(debt),0) INTO d FROM realm8.cycles WHERE owner=o AND NOT closed;
 SELECT coalesce(sum(coins) FILTER(WHERE active),0),coalesce(sum(xp) FILTER(WHERE active),0),coalesce(sum(coins),0)
 INTO c,x,gross FROM realm8.entitlements WHERE owner=o;
 IF d>9007199254740991 OR s.wallet-d<>s.opening+c-s.spent OR s.xp<>s.opening_xp+x OR s.wallet+s.spent>s.opening+gross THEN
 RAISE EXCEPTION 'conservation failed' USING ERRCODE='23514'; END IF;
 IF EXISTS(SELECT FROM realm8.periods p WHERE p.owner=o AND p.units<>(
  SELECT coalesce(sum(e.xp),0) FROM realm8.entitlements e WHERE e.owner=o AND
   ((p.kind='week' AND e.week=p.day) OR (p.kind='day' AND e.day=p.day AND e.key NOT LIKE 'support:%')))) THEN
 RAISE EXCEPTION 'gross issuance invariant failed' USING ERRCODE='23514'; END IF;
 IF EXISTS(SELECT 1 FROM realm8.entitlements e LEFT JOIN realm8.cycles r ON (r.owner=e.owner AND r.key=e.key AND NOT r.closed)
 WHERE e.owner=o AND ((e.active AND r.key IS NOT NULL) OR (NOT e.active AND (r.key IS NULL OR r.debt+r.recovered<>e.coins)))) THEN
 RAISE EXCEPTION 'reversal invariant failed' USING ERRCODE='23514'; END IF;
END $$;
CREATE FUNCTION realm8.constraint_check() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN PERFORM realm8.assert_state(NEW.owner); RETURN NULL; END $$;
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['state','entitlements','cycles','periods'] LOOP
 EXECUTE format('CREATE CONSTRAINT TRIGGER conservation AFTER INSERT OR UPDATE ON realm8.%I DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION realm8.constraint_check()',t);
 END LOOP;
END $$;
-- All tables are private AND RLS protected. Definer role has explicit internal policy.
DO $$ DECLARE t text; BEGIN
 FOR t IN SELECT tablename FROM pg_tables WHERE schemaname='realm8' LOOP
 EXECUTE format('ALTER TABLE realm8.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('ALTER TABLE realm8.%I FORCE ROW LEVEL SECURITY',t);
 EXECUTE format('CREATE POLICY engine ON realm8.%I TO realm8_engine USING (true) WITH CHECK (true)',t);
 END LOOP;
END $$;

RESET ROLE;

SET ROLE realm8_engine;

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

INSERT INTO realm8.catalog VALUES
 ('research','foundations','{"tier":1,"cost":{"wood":8,"stone":8}}'),
 ('research','packing','{"tier":2,"cost":{"wood":8,"food":8}}'),
 ('research','trailcraft','{"tier":3,"cost":{"food":12,"iron":4}}'),
 ('research','masonry','{"tier":4,"requires":"foundations","cost":{"stone":16,"iron":6}}'),
 ('research','caravans','{"tier":5,"requires":"packing","cost":{"wood":16,"iron":8}}'),
 ('destination','meadow','{"level":1,"hero":2,"forest":0,"cost":{"food":8},"reward":{"wood":12,"food":4}}'),
 ('destination','river','{"level":2,"hero":2,"forest":1,"cost":{"food":10,"wood":4},"reward":{"stone":18}}'),
 ('destination','ridge','{"level":3,"hero":3,"forest":1,"cost":{"food":12,"iron":2},"reward":{"iron":14,"stone":8}}'),
 ('destination','orchard','{"level":4,"hero":3,"forest":2,"cost":{"food":14,"wood":6},"reward":{"food":30,"wood":8}}'),
 ('destination','pass','{"level":5,"hero":4,"forest":3,"cost":{"food":16,"iron":4},"reward":{"iron":18,"stone":16}}'),
 ('contract','potter','{"level":1,"cost":{"wood":8},"reward":{"stone":8}}'),
 ('contract','gardener','{"level":2,"cost":{"stone":8,"wood":4},"reward":{"food":18}}'),
 ('contract','cartographer','{"level":3,"destination":"river","cost":{"food":6},"reward":{"iron":8}}'),
 ('contract','storyteller','{"level":4,"cost":{"food":4},"reward":{}}'),
 ('contract','bridgewright','{"level":5,"destination":"pass","cost":{"wood":12,"stone":12},"reward":{"iron":16}}');
CREATE FUNCTION realm8.n(j jsonb) RETURNS bigint LANGUAGE plpgsql IMMUTABLE SET search_path='' AS $$
DECLARE n bigint;
BEGIN
 IF jsonb_typeof(j) IS DISTINCT FROM 'number' OR j::text !~ '^(0|[1-9][0-9]*)$' THEN RAISE EXCEPTION 'not a bounded integer' USING ERRCODE='22023'; END IF;
 n:=j::text::bigint;
 IF n>9007199254740991 THEN RAISE EXCEPTION 'unsafe integer' USING ERRCODE='22023'; END IF; RETURN n;
END $$;
CREATE FUNCTION realm8.validate_world(world jsonb) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE v jsonb:=world->'village'; k text; category text; field text; e jsonb; prev bigint:=9007199254740991; lev bigint;
BEGIN
 PERFORM realm8.keys(world,ARRAY['village','sequence','journal']);
 PERFORM realm8.keys(v,ARRAY['stock','levels','explored','research','destinations','contracts']);
 PERFORM realm8.keys(v->'stock',ARRAY['wood','stone','food','iron']);
 PERFORM realm8.keys(v->'levels',ARRAY['hall','sawmill','quarry','farm','mine','workshop','marketplace','academy','guild','tavern']);
 FOR k IN SELECT jsonb_object_keys(v->'stock') LOOP PERFORM realm8.n(v->'stock'->k); END LOOP;
 FOR k IN SELECT jsonb_object_keys(v->'levels') LOOP
  lev:=realm8.n(v->'levels'->k); IF lev>5 OR (k='hall' AND lev<1) THEN RAISE EXCEPTION 'invalid level' USING ERRCODE='22023'; END IF;
 END LOOP;
 IF realm8.n(v->'explored')>3 THEN RAISE EXCEPTION 'invalid forest' USING ERRCODE='22023'; END IF;
 FOREACH category IN ARRAY ARRAY['research','destination','contract'] LOOP
  field:=CASE category WHEN 'research' THEN 'research' ELSE category||'s' END;
  IF jsonb_typeof(v->field) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'invalid array' USING ERRCODE='22023'; END IF;
  IF EXISTS(SELECT FROM jsonb_array_elements_text(v->field) x WHERE NOT EXISTS(SELECT FROM realm8.catalog WHERE kind=category AND id=x)) OR
   (SELECT count(*)<>count(DISTINCT x) FROM jsonb_array_elements_text(v->field) x) THEN RAISE EXCEPTION 'invalid activities' USING ERRCODE='22023'; END IF;
 END LOOP;
 PERFORM realm8.n(world->'sequence');
 IF jsonb_typeof(world->'journal') IS DISTINCT FROM 'array' OR jsonb_array_length(world->'journal')>8 THEN RAISE EXCEPTION 'invalid journal' USING ERRCODE='22023'; END IF;
 FOR e IN SELECT value FROM jsonb_array_elements(world->'journal') LOOP
  PERFORM realm8.keys(e,CASE WHEN e->>'kind'='built' THEN ARRAY['id','kind','building'] ELSE ARRAY['id','kind','stage'] END);
  lev:=realm8.n(e->'id'); IF lev=0 OR lev>realm8.n(world->'sequence') OR lev>=prev THEN RAISE EXCEPTION 'invalid journal order' USING ERRCODE='22023'; END IF; prev:=lev;
  IF e->>'kind'='built' THEN
   IF NOT (v->'levels') ? (e->>'building') THEN RAISE EXCEPTION 'invalid building' USING ERRCODE='22023'; END IF;
  ELSIF e->>'kind'='returned' THEN
   IF realm8.n(e->'stage') NOT BETWEEN 1 AND realm8.n(v->'explored') THEN RAISE EXCEPTION 'invalid stage' USING ERRCODE='22023'; END IF;
  ELSE RAISE EXCEPTION 'invalid journal kind' USING ERRCODE='22023'; END IF;
 END LOOP;
END $$;
CREATE FUNCTION realm8.world_constraint() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN PERFORM realm8.validate_world(NEW.world); RETURN NEW; END $$;
CREATE TRIGGER valid_world BEFORE INSERT OR UPDATE OF world ON realm8.state FOR EACH ROW EXECUTE FUNCTION realm8.world_constraint();
CREATE FUNCTION realm8.reduce(world jsonb,wallet bigint,xp bigint,action text,args jsonb) RETURNS jsonb
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE v jsonb:=world->'village'; levels jsonb:=v->'levels'; inv jsonb:=v->'stock';
 price jsonb:='{}'; outcome jsonb:='{}'; item jsonb; id text; target int; hall int:=(levels->>'hall')::int;
 workshop int:=(levels->>'workshop')::int; discount int:=0; unlock int; stage int:=(v->>'explored')::int;
 seq bigint:=(world->>'sequence')::bigint; journal jsonb:=world->'journal'; entry jsonb;
 k text; n realm8.amount; paid bigint; amount bigint; from_id text; to_id text; level int; field text; route text;
BEGIN
 IF action='trade' THEN PERFORM realm8.keys(args,ARRAY['from','to']);
 ELSE PERFORM realm8.keys(args,ARRAY['id']); END IF;
 id:=args->>'id';
 IF action='build' THEN
  IF id IS NULL OR NOT levels ? id THEN RAISE EXCEPTION 'invalid' USING ERRCODE='22023'; END IF;
  target:=(levels->>id)::int+1;
  unlock:=CASE WHEN id IN ('mine','workshop','marketplace') THEN 2 WHEN id IN ('academy','guild') THEN 3 WHEN id='tavern' THEN 4 ELSE 1 END;
  IF target>5 THEN RAISE EXCEPTION 'maximum'; END IF;
  IF hall<unlock OR (id<>'hall' AND target>hall+1) THEN RAISE EXCEPTION 'hallRequired'; END IF;
  IF target>=3 AND id<>'workshop' AND workshop<target-2 THEN RAISE EXCEPTION 'workshopRequired'; END IF;
  IF v->'research' ? 'foundations' THEN discount:=discount+5; END IF;
  IF v->'research' ? 'masonry' THEN discount:=discount+5; END IF;
  price:=jsonb_build_object('coins',target*3,'wood',ceil((CASE WHEN id='hall' THEN 8 ELSE 5 END)*target*(100-discount)/100.0),
   'stone',ceil((CASE WHEN id='hall' THEN 6 ELSE 3 END)*target*(100-discount)/100.0),'food',ceil(2*target*(100-discount)/100.0),'iron',ceil(greatest(0,target-2)*4*(100-discount)/100.0));
  levels:=jsonb_set(levels,ARRAY[id],to_jsonb(target)); seq:=seq+1;
  entry:=jsonb_build_object('id',seq,'kind','built','building',id);
 ELSIF action='supply' THEN
  IF id IS NULL OR id NOT IN ('wood','stone','food','iron') THEN RAISE EXCEPTION 'invalid' USING ERRCODE='22023'; END IF;
  IF id='iron' AND (levels->>'mine')::int=0 THEN RAISE EXCEPTION 'mineRequired'; END IF;
  k:=CASE id WHEN 'wood' THEN 'sawmill' WHEN 'stone' THEN 'quarry' WHEN 'food' THEN 'farm' ELSE 'mine' END;
  amount:=8+(levels->>k)::int*4+workshop*2+hall-1+
   CASE WHEN v->'research' ? 'packing' THEN 2 ELSE 0 END+CASE WHEN v->'research' ? 'caravans' THEN 2 ELSE 0 END;
  price:='{"coins":5}'; outcome:=jsonb_build_object(id,amount);
 ELSIF action='trade' THEN
  from_id:=args->>'from'; to_id:=args->>'to'; level:=(levels->>'marketplace')::int;
  IF from_id IS NULL OR to_id IS NULL OR from_id NOT IN ('wood','stone','food','iron') OR to_id NOT IN ('wood','stone','food','iron') THEN RAISE EXCEPTION 'invalid' USING ERRCODE='22023'; END IF;
  IF from_id=to_id OR level<1 OR ((from_id='food' OR to_id='food') AND level<2) OR ((from_id='iron' OR to_id='iron') AND level<3) THEN RAISE EXCEPTION 'buildingRequired'; END IF;
  price:=jsonb_build_object(from_id,6); outcome:=jsonb_build_object(to_id,CASE WHEN level>=5 THEN 5 WHEN level>=4 THEN 4 ELSE 3 END);
 ELSIF action='forest' THEN
  route:=id;
  IF route IS NULL OR route NOT IN ('gather','survey') THEN RAISE EXCEPTION 'invalid' USING ERRCODE='22023'; END IF;
  IF stage>=3 THEN RAISE EXCEPTION 'explored'; END IF;
  IF hall<2 THEN RAISE EXCEPTION 'hallRequired'; END IF;
  IF xp/50+1<stage+2 THEN RAISE EXCEPTION 'heroRequired'; END IF;
  price:=jsonb_build_object('coins',4,'food',8+stage*4,'iron',CASE WHEN stage=2 THEN 4 ELSE 0 END);
  outcome:=CASE WHEN route='gather' THEN jsonb_build_object('wood',12+stage*4,'stone',8+stage*3) ELSE jsonb_build_object('food',10,'iron',4+stage*2) END;
  stage:=stage+1; seq:=seq+1; entry:=jsonb_build_object('id',seq,'kind','returned','stage',stage);
 ELSIF action IN ('research','destination','contract') THEN
  SELECT c.value INTO item FROM realm8.catalog c WHERE c.kind=action AND c.id=args->>'id';
  IF item IS NULL THEN RAISE EXCEPTION 'invalid' USING ERRCODE='22023'; END IF;
  field:=CASE action WHEN 'research' THEN 'research' ELSE action||'s' END;
  IF v->field ? id THEN RAISE EXCEPTION 'completed'; END IF;
  IF action='research' THEN
   IF (levels->>'academy')::int<(item->>'tier')::int THEN RAISE EXCEPTION 'buildingRequired'; END IF;
   IF item ? 'requires' AND NOT (v->'research' ? (item->>'requires')) THEN RAISE EXCEPTION 'prerequisite'; END IF;
  ELSIF action='destination' THEN
   IF (levels->>'guild')::int<(item->>'level')::int THEN RAISE EXCEPTION 'buildingRequired'; END IF;
   IF xp/50+1<(item->>'hero')::int THEN RAISE EXCEPTION 'heroRequired'; END IF;
   IF stage<(item->>'forest')::int THEN RAISE EXCEPTION 'prerequisite'; END IF;
  ELSE
   IF (levels->>'tavern')::int<(item->>'level')::int THEN RAISE EXCEPTION 'buildingRequired'; END IF;
   IF item ? 'destination' AND NOT (v->'destinations' ? (item->>'destination')) THEN RAISE EXCEPTION 'prerequisite'; END IF;
  END IF;
  price:=item->'cost'; outcome:=coalesce(item->'reward','{}');
  IF action='destination' AND v->'research' ? 'trailcraft' THEN price:=jsonb_set(price,'{food}',to_jsonb(greatest(0,(price->>'food')::int-4))); END IF;
  v:=jsonb_set(v,ARRAY[field],(v->field)||jsonb_build_array(id));
 ELSE RAISE EXCEPTION 'unapproved action' USING ERRCODE='22023'; END IF;
 paid:=coalesce((price->>'coins')::bigint,0);
 IF wallet<paid THEN RAISE EXCEPTION 'resources'; END IF;
 FOR k IN SELECT jsonb_object_keys(inv) LOOP
  amount:=coalesce((price->>k)::bigint,0);
  IF (inv->>k)::bigint<amount THEN RAISE EXCEPTION 'resources'; END IF;
  n:=(inv->>k)::bigint-amount+coalesce((outcome->>k)::bigint,0);
  inv:=jsonb_set(inv,ARRAY[k],to_jsonb(n));
 END LOOP;
 IF entry IS NOT NULL THEN SELECT jsonb_agg(value ORDER BY ord) INTO journal FROM jsonb_array_elements(jsonb_build_array(entry)||journal) WITH ORDINALITY a(value,ord) WHERE ord<=8; END IF;
 v:=v||jsonb_build_object('stock',inv,'levels',levels,'explored',stage);
 world:=jsonb_build_object('village',v,'sequence',seq,'journal',journal);
 PERFORM realm8.validate_world(world);
 RETURN jsonb_build_object('world',world,'wallet',wallet-paid,'spent',paid);
END $$;

RESET ROLE;

CREATE SCHEMA realm_ops;
REVOKE ALL ON SCHEMA realm_ops FROM PUBLIC,anon,authenticated,service_role;
CREATE TABLE realm_ops.flags(singleton boolean PRIMARY KEY DEFAULT true CHECK(singleton), eligibility boolean NOT NULL DEFAULT false, shadow boolean NOT NULL DEFAULT false, activation boolean NOT NULL DEFAULT false CHECK(NOT activation));
INSERT INTO realm_ops.flags DEFAULT VALUES;
CREATE TABLE realm_ops.erasing(xid xid8,owner uuid,PRIMARY KEY(xid,owner));
CREATE TABLE realm_ops.v2_registry(owner uuid PRIMARY KEY REFERENCES auth.users ON DELETE CASCADE, activated_at timestamptz NOT NULL DEFAULT clock_timestamp());
CREATE FUNCTION realm_ops.enabled(feature text) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT CASE feature WHEN 'eligibility' THEN eligibility WHEN 'shadow' THEN shadow ELSE false END FROM realm_ops.flags WHERE singleton
$$;
REVOKE ALL ON FUNCTION realm_ops.enabled(text) FROM PUBLIC,anon,authenticated,service_role;
GRANT USAGE ON SCHEMA realm_ops TO realm8_engine;
GRANT EXECUTE ON FUNCTION realm_ops.enabled(text) TO realm8_engine;

CREATE TABLE realm_ops.enrollment(owner uuid PRIMARY KEY REFERENCES auth.users ON DELETE CASCADE,
 enabled boolean NOT NULL DEFAULT false,cutover timestamptz NOT NULL DEFAULT clock_timestamp(),
 focus_policy text NOT NULL DEFAULT 'bounded-report-1' CHECK(focus_policy='bounded-report-1'));
CREATE FUNCTION realm_ops.eligible(o uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT realm_ops.enabled('eligibility') AND EXISTS(SELECT FROM realm_ops.enrollment WHERE owner=o AND enabled)
$$;
REVOKE ALL ON FUNCTION realm_ops.eligible(uuid) FROM PUBLIC,anon,authenticated,service_role;

-- Enrollment is a server-owned lower bound: historical pre-pilot reports still save, unverified.
CREATE FUNCTION realm_ops.after_cutover(o uuid,ended timestamptz) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT FROM realm_ops.enrollment WHERE owner=o AND enabled AND ended>=cutover)
$$;
REVOKE ALL ON FUNCTION realm_ops.after_cutover(uuid,timestamptz) FROM PUBLIC,anon,authenticated,service_role;

-- Parent account row first, then account advisory gates. This matches auth DELETE locking
-- and avoids FK-key-share versus source-gate inversion during concurrent account erasure.
CREATE FUNCTION realm_ops.lock_account(o uuid) RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF o IS NULL OR auth.uid() IS DISTINCT FROM o THEN RAISE EXCEPTION 'owner mismatch' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM auth.users WHERE id=o FOR KEY SHARE;
 IF NOT FOUND THEN RAISE EXCEPTION 'account no longer exists' USING ERRCODE='42501'; END IF;
END $$;
REVOKE ALL ON FUNCTION realm_ops.lock_account(uuid) FROM PUBLIC,anon,authenticated,service_role;

-- LOCAL ONLY: source schema version 1. Not installed or imported by the app.
CREATE ROLE realm_source_owner NOLOGIN NOSUPERUSER NOBYPASSRLS IN ROLE authenticated;
GRANT USAGE ON SCHEMA realm_ops TO realm_source_owner;
GRANT EXECUTE ON FUNCTION realm_ops.enabled(text),realm_ops.eligible(uuid),realm_ops.after_cutover(uuid,timestamptz),realm_ops.lock_account(uuid) TO realm_source_owner;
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
 PERFORM realm_ops.lock_account(o);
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
 IF mode='live' AND NOT realm_ops.eligible(o) THEN mode:='legacy'; END IF;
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
  admitted:=mode='live' AND realm_ops.after_cutover(o,(n->>'ended_at')::timestamptz) AND (n->>'started_at') IS NOT NULL AND
   isfinite((n->>'started_at')::timestamptz) AND isfinite((n->>'ended_at')::timestamptz) AND
   (n->>'ended_at')::timestamptz<=accepted AND (n->>'ended_at')::timestamptz>=accepted-interval '7 days' AND
   extract(epoch FROM (n->>'ended_at')::timestamptz-(n->>'started_at')::timestamptz) BETWEEN (n->>'focused_seconds')::int AND 43200 AND
   EXISTS(SELECT FROM public.user_tasks owned_task WHERE owned_task.user_id=o AND owned_task.id=(n->>'task_id')::uuid) AND
   NOT EXISTS(SELECT FROM realm_source.identities i WHERE i.owner=o AND i.kind='focus' AND i.eligible
    AND (n->>'started_at')::timestamptz<(i.original->>'end')::timestamptz AND (n->>'ended_at')::timestamptz>(i.original->>'start')::timestamptz);
  admitted:=coalesce(admitted,false);
  original_fact:=f||jsonb_build_object('start',n->'started_at','end',n->'ended_at','maximumSeconds',(n->>'focused_seconds')::int);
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
RESET ROLE;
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

RESET ROLE;

-- Local API version 1. Private wrappers provide provenance; direct writes remain unverified.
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
 IF limit_count IS NULL OR limit_count NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'invalid batch'; END IF;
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

RESET ROLE;
GRANT EXECUTE ON FUNCTION public.write_tasks(uuid,bigint,uuid,jsonb,uuid[]),public.record_focus_session(jsonb) TO authenticated;

SET ROLE realm8_engine;

-- Local audit v2 extension. Economic transitions/reducer remain the approved Stage 8B.1 code.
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

DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['audit_pending','audit_headers','audit_rows'] LOOP
 EXECUTE format('ALTER TABLE realm8.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('ALTER TABLE realm8.%I FORCE ROW LEVEL SECURITY',t);
 EXECUTE format('CREATE POLICY engine ON realm8.%I TO realm8_engine USING(true) WITH CHECK(true)',t);
 IF t<>'audit_pending' THEN EXECUTE format('CREATE TRIGGER immutable BEFORE UPDATE OR DELETE ON realm8.%I FOR EACH ROW EXECUTE FUNCTION realm8.immutable()',t); END IF;
 END LOOP;
END $$;
RESET ROLE;

CREATE SCHEMA realm_shadow AUTHORIZATION realm8_engine;
-- Remove even the old isolated client's spending/activation surface in this disposable DB.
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
SET ROLE realm_source_owner;
-- Additional local evidence for the policy comparison. Reported interval is untrusted content;
-- acceptance time and live provenance still come exclusively from the source transaction.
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
 coalesce((e.fact->>'eligible')::boolean,false),EXISTS(SELECT FROM public.user_tasks WHERE user_id=NEW.user_id AND id=NEW.task_id)) ON CONFLICT DO NOTHING;
 RETURN NULL;
END $$;
RESET ROLE;
CREATE TRIGGER zz_shadow_evidence AFTER INSERT ON public.focus_history FOR EACH ROW EXECUTE FUNCTION realm_source.capture_shadow_evidence();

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

RESET ROLE;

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

-- PostgREST authenticates the JWT cryptographically. auth.uid() only derives the verified identity.
-- These checks deliberately do not pretend that a SET request.jwt.claims SQL session is verified.
GRANT USAGE ON SCHEMA realm_ops TO realm_source_owner;
GRANT EXECUTE ON FUNCTION realm_ops.enabled(text) TO realm_source_owner;
CREATE FUNCTION realm_ops.account_exists(o uuid) RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT FROM auth.users WHERE id=o)
$$;
REVOKE ALL ON FUNCTION realm_ops.account_exists(uuid) FROM PUBLIC,anon,authenticated,service_role;
GRANT EXECUTE ON FUNCTION realm_ops.account_exists(uuid) TO realm_source_owner;
SET ROLE realm_source_owner;
CREATE FUNCTION realm_source.request_owner() RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE claims jsonb:=nullif(current_setting('request.jwt.claims',true),'')::jsonb; o uuid:=auth.uid();
BEGIN
 IF o IS NULL OR claims->>'role' IS DISTINCT FROM 'authenticated' OR (claims->>'exp')::numeric IS NULL OR
 (claims->>'exp')::numeric<=extract(epoch FROM now()) OR NOT realm_ops.account_exists(o) THEN
 RAISE EXCEPTION 'authenticated live account required' USING ERRCODE='42501'; END IF;
 RETURN o;
END $$;
RESET ROLE;
CREATE FUNCTION public.realm_source_write_v2(p_request uuid,p_kind text,p_action text,p_payload jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE o uuid:=realm_source.request_owner(); ack jsonb; existing realm_source.identities; entry jsonb;
BEGIN
 IF NOT realm_ops.eligible(o) THEN RAISE EXCEPTION 'source API pilot disabled; use existing source API' USING ERRCODE='PT503'; END IF;
 IF p_kind='focus' AND p_action='start' THEN RAISE EXCEPTION 'server start is not required by policy v2' USING ERRCODE='22023'; END IF;
 PERFORM realm_source.gate(o);
 IF p_kind='focus' AND p_action IN ('confirm','import') THEN
  entry:=p_payload->'entry';
  IF (entry->>'id')::uuid IS DISTINCT FROM (entry->>'session_id')::uuid THEN RAISE EXCEPTION 'session identity mismatch' USING ERRCODE='22023'; END IF;
  SELECT * INTO existing FROM realm_source.identities WHERE owner=o AND kind='focus' AND key=((entry->>'session_id')::uuid)::text;
  IF FOUND AND existing.original?'start' AND (
   (existing.original->>'start')::timestamptz IS DISTINCT FROM (entry->>'started_at')::timestamptz OR
   (existing.original->>'end')::timestamptz IS DISTINCT FROM (entry->>'ended_at')::timestamptz) THEN
   RAISE EXCEPTION 'original focus interval is immutable' USING ERRCODE='22023';
  END IF;
 END IF;
 ack:=realm_source_api.write_v1(o,p_request,p_kind,p_action,p_payload);
 RETURN ack||jsonb_build_object('apiVersion',2,'sourceSaved',true,'rewardStatus','shadow-pending');
END $$;
ALTER FUNCTION public.realm_source_write_v2(uuid,text,text,jsonb) OWNER TO realm_source_owner;
CREATE FUNCTION public.realm_source_read_v2() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT realm_source_api.read_v1(realm_source.request_owner())
$$;
ALTER FUNCTION public.realm_source_read_v2() OWNER TO realm_source_owner;
REVOKE ALL ON FUNCTION public.realm_source_write_v2(uuid,text,text,jsonb),public.realm_source_read_v2() FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.realm_source_write_v2(uuid,text,text,jsonb),public.realm_source_read_v2() TO authenticated;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA realm_source_api FROM PUBLIC,anon,authenticated,service_role;
-- The V1 function body and its permissions remain isolated behind an additive guard.
ALTER FUNCTION public.write_realm(uuid,bigint,uuid,integer,jsonb) SET SCHEMA realm_ops;
ALTER FUNCTION realm_ops.write_realm(uuid,bigint,uuid,integer,jsonb) RENAME TO write_realm_v1;
REVOKE ALL ON FUNCTION realm_ops.write_realm_v1(uuid,bigint,uuid,integer,jsonb) FROM PUBLIC,anon,authenticated,service_role;
CREATE FUNCTION public.write_realm(p_owner uuid,p_expected bigint,p_mutation uuid,p_version integer,p_state jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF auth.uid() IS NULL OR auth.uid() IS DISTINCT FROM p_owner THEN RAISE EXCEPTION 'owner mismatch' USING ERRCODE='42501'; END IF;
 PERFORM realm_ops.lock_account(p_owner);
 PERFORM pg_advisory_xact_lock(hashtextextended(p_owner::text,714));
 IF EXISTS(SELECT FROM realm_ops.v2_registry WHERE owner=p_owner) THEN RAISE EXCEPTION 'upgrade required' USING ERRCODE='PT410'; END IF;
 RETURN realm_ops.write_realm_v1(p_owner,p_expected,p_mutation,p_version,p_state);
END $$;
REVOKE ALL ON FUNCTION public.write_realm(uuid,bigint,uuid,integer,jsonb) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.write_realm(uuid,bigint,uuid,integer,jsonb) TO authenticated;
-- No activation endpoint, shadow wallet read endpoint or economic spending endpoint is exposed.

SET ROLE realm8_engine;
CREATE TABLE realm_shadow.jobs(
 projection uuid PRIMARY KEY REFERENCES realm_shadow.projections, token uuid, lease_until timestamptz,
 next_attempt timestamptz NOT NULL DEFAULT '-infinity', crashes int NOT NULL DEFAULT 0 CHECK(crashes>=0), paused boolean NOT NULL DEFAULT false
);
CREATE TABLE realm_shadow.worker_log(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, projection uuid NOT NULL REFERENCES realm_shadow.projections,
 token uuid, event text NOT NULL CHECK(event IN ('leased','finished','failed','lease-expired','resumed')),
 at timestamptz NOT NULL DEFAULT clock_timestamp(), detail jsonb NOT NULL DEFAULT '{}' CHECK(octet_length(detail::text)<=1024)
);
CREATE TRIGGER immutable BEFORE UPDATE OR DELETE ON realm_shadow.worker_log FOR EACH ROW EXECUTE FUNCTION realm8.immutable();
ALTER TABLE realm_shadow.jobs ENABLE ROW LEVEL SECURITY;
ALTER TABLE realm_shadow.jobs FORCE ROW LEVEL SECURITY;
CREATE POLICY engine ON realm_shadow.jobs TO realm8_engine USING(true) WITH CHECK(true);
ALTER TABLE realm_shadow.worker_log ENABLE ROW LEVEL SECURITY;
ALTER TABLE realm_shadow.worker_log FORCE ROW LEVEL SECURITY;
CREATE POLICY engine ON realm_shadow.worker_log TO realm8_engine USING(true) WITH CHECK(true);
CREATE FUNCTION realm_shadow.lease() RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE j realm_shadow.jobs;
BEGIN
 IF NOT realm_ops.enabled('shadow') THEN RETURN NULL; END IF;
 SELECT x.* INTO j FROM realm_shadow.jobs x JOIN realm_shadow.projections p ON p.id=x.projection
 JOIN realm_source.ingress i ON i.owner=p.source_owner
 WHERE NOT x.paused AND NOT p.paused AND p.cursor<i.seq AND x.next_attempt<=clock_timestamp()
 AND (x.token IS NULL OR x.lease_until<clock_timestamp()) ORDER BY x.next_attempt,x.projection FOR UPDATE OF x SKIP LOCKED LIMIT 1;
 IF NOT FOUND THEN RETURN NULL; END IF;
 IF j.token IS NOT NULL THEN
  INSERT INTO realm_shadow.worker_log(projection,token,event) VALUES(j.projection,j.token,'lease-expired');
  j.crashes:=j.crashes+1;
  IF j.crashes>=5 THEN UPDATE realm_shadow.jobs SET paused=true,crashes=j.crashes,token=NULL WHERE projection=j.projection; RETURN NULL; END IF;
 END IF;
 j.token:=gen_random_uuid();j.lease_until:=clock_timestamp()+interval '30 seconds';
 UPDATE realm_shadow.jobs SET token=j.token,lease_until=j.lease_until,crashes=j.crashes WHERE projection=j.projection;
 INSERT INTO realm_shadow.worker_log(projection,token,event) VALUES(j.projection,j.token,'leased');
 RETURN jsonb_build_object('projection',j.projection,'token',j.token,'leaseUntil',j.lease_until);
END $$;
CREATE FUNCTION realm_shadow.execute_lease(p uuid,t uuid,batch int) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE j realm_shadow.jobs; result jsonb; attempts int;
BEGIN
 IF NOT realm_ops.enabled('shadow') THEN RAISE EXCEPTION 'worker disabled' USING ERRCODE='PT503'; END IF;
 SELECT * INTO STRICT j FROM realm_shadow.jobs WHERE projection=p FOR UPDATE;
 IF t IS NULL OR j.token IS DISTINCT FROM t OR j.lease_until<=clock_timestamp() OR j.paused THEN RAISE EXCEPTION 'stale lease' USING ERRCODE='PT409'; END IF;
 result:=realm_shadow.run(p,batch);
 SELECT failures INTO attempts FROM realm_shadow.projections WHERE id=p;
 INSERT INTO realm_shadow.worker_log(projection,token,event,detail) VALUES(p,t,CASE WHEN result?'failedSequence' THEN 'failed' ELSE 'finished' END,result);
 UPDATE realm_shadow.jobs SET token=NULL,lease_until=NULL,crashes=0,next_attempt=clock_timestamp()+make_interval(secs=>CASE WHEN attempts=0 THEN 0 ELSE power(2,attempts)::int END) WHERE projection=p;
 RETURN result;
END $$;
CREATE FUNCTION realm_shadow.resume_job(p uuid,expected bigint,reason text) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF reason NOT IN ('dependency-repaired','projection-reconstructed','worker-restored') THEN RAISE EXCEPTION 'bounded reason code required'; END IF;
 PERFORM 1 FROM realm_shadow.jobs WHERE projection=p FOR UPDATE;
 IF NOT EXISTS(SELECT FROM realm_shadow.projections WHERE id=p AND cursor+1=expected) THEN RAISE EXCEPTION 'resume cursor changed' USING ERRCODE='PT409'; END IF;
 PERFORM realm_shadow.resume(p);
 UPDATE realm_shadow.jobs SET paused=false,token=NULL,lease_until=NULL,crashes=0,next_attempt='-infinity' WHERE projection=p;
 INSERT INTO realm_shadow.worker_log(projection,event,detail) VALUES(p,'resumed',jsonb_build_object('reason',reason,'sequence',expected));
END $$;
RESET ROLE;
-- Only service credentials can invoke these narrow gateway functions. Helpers remain private.
CREATE FUNCTION public.realm_shadow_lease_v1() RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$ SELECT realm_shadow.lease() $$;
CREATE FUNCTION public.realm_shadow_run_v1(p_projection uuid,p_token uuid,p_batch int) RETURNS jsonb LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$ SELECT realm_shadow.execute_lease(p_projection,p_token,p_batch) $$;
CREATE FUNCTION public.realm_shadow_diagnostics_v1(p_projection uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT realm_shadow.diagnostics(p_projection)||jsonb_build_object('crashes',j.crashes,'leaseUntil',j.lease_until,'workerPaused',j.paused,'nextAttempt',j.next_attempt) FROM realm_shadow.jobs j WHERE projection=p_projection
$$;
ALTER FUNCTION public.realm_shadow_lease_v1() OWNER TO realm8_engine;
ALTER FUNCTION public.realm_shadow_run_v1(uuid,uuid,int) OWNER TO realm8_engine;
ALTER FUNCTION public.realm_shadow_diagnostics_v1(uuid) OWNER TO realm8_engine;
CREATE FUNCTION public.realm_source_deliver_v1(p_owner uuid,p_limit int) RETURNS bigint LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$ SELECT realm_source.drain(p_owner,p_limit) $$;
ALTER FUNCTION public.realm_source_deliver_v1(uuid,int) OWNER TO realm_source_owner;
REVOKE ALL ON FUNCTION public.realm_shadow_lease_v1(),public.realm_shadow_run_v1(uuid,uuid,int),public.realm_shadow_diagnostics_v1(uuid),public.realm_source_deliver_v1(uuid,int) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.realm_shadow_lease_v1(),public.realm_shadow_run_v1(uuid,uuid,int),public.realm_shadow_diagnostics_v1(uuid),public.realm_source_deliver_v1(uuid,int) TO service_role;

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

INSERT INTO realm_source.tip_catalog VALUES ('two-minute-start'),('phone-distance'),('next-visible-step'),('messy-first-pass'),('single-tab-sprint'),('study-recall'),('reset-desk'),('commitment-line'),('just-open-it'),('five-minute-contract'),('one-tiny-step'),('start-badly'),('begin-in-the-middle'),('next-physical-action'),('count-down-and-move'),('touch-the-task'),('start-before-you-feel-ready'),('make-the-task-smaller'),('define-done'),('three-step-version'),('smallest-useful-result'),('one-problem-at-a-time'),('brain-dump-first'),('pick-todays-win'),('separate-must-from-could'),('work-one-layer-deep'),('what-can-wait'),('sixty-percent-version'),('make-something-editable'),('limit-the-research'),('one-improvement-pass'),('good-enough-for-its-purpose'),('ship-the-practice-version'),('find-the-reversible-decision'),('stop-at-useful'),('let-future-you-improve-it'),('one-tab-only'),('capture-dont-chase'),('create-before-you-consume'),('ten-minutes-without-switching'),('full-screen-the-work'),('disable-one-notification'),('name-the-distraction'),('keep-a-distraction-sheet'),('make-distraction-harder-than-work'),('connect-to-a-reason'),('name-the-beneficiary'),('picture-the-relief'),('turn-work-into-a-question'),('choose-a-small-reward'),('change-one-working-condition'),('review-a-stale-goal'),('collect-proof-of-progress'),('add-a-personal-angle'),('plan-a-work-along'),('match-the-task-to-your-energy'),('take-an-actual-pause'),('use-a-lighter-capture-method'),('make-the-setup-comfortable'),('borrow-a-template'),('notice-your-better-hour'),('set-a-gentle-stopping-point'),('choose-todays-essential'),('leave-yourself-instructions'),('reschedule-with-a-real-slot'),('separate-fear-from-fact'),('rehearse-in-private'),('draft-a-request-for-support'),('ask-for-narrow-feedback'),('identify-your-part'),('choose-a-safe-first-reader'),('describe-work-not-worth'),('write-a-small-fallback'),('remember-a-handled-setback'),('turn-a-worry-into-a-check'),('cap-the-shortlist'),('choose-the-criterion-first'),('name-the-missing-information'),('compare-two-tiny-samples'),('set-a-recurring-default'),('record-a-closed-decision'),('define-a-decision-deadline'),('count-the-cost-of-waiting'),('notice-your-preference'),('answer-one-question-at-a-time'),('attach-to-an-existing-cue'),('lay-out-tomorrows-tools'),('write-a-missed-day-rule'),('mark-showing-up'),('make-a-repeatable-checklist'),('book-a-short-review'),('put-the-cue-in-view'),('repair-the-cue'),('finish-with-a-reset'),('resume-without-catching-up'),('work-back-from-the-deadline'),('reserve-a-buffer'),('put-work-in-a-time-slot'),('verify-the-actual-deadline'),('set-an-internal-checkpoint'),('calibrate-one-estimate'),('spot-a-waiting-dependency'),('renegotiate-before-the-last-minute'),('protect-the-last-ten-minutes'),('name-a-timebox-output'),('make-one-question-card'),('schedule-a-return-to-the-material'),('repair-one-mistake'),('explain-one-concept-aloud'),('complete-a-missing-step'),('compare-two-problem-types'),('read-with-one-question'),('find-one-confusing-word'),('turn-an-example-into-your-own'),('write-the-question-for-class'),('draft-the-email-subject'),('prepare-a-meeting-outcome'),('make-a-handoff-note'),('clarify-a-vague-request'),('write-a-concrete-cv-bullet'),('match-one-job-requirement'),('prepare-a-status-update'),('create-an-accomplishment-note'),('prepare-a-delegation-brief'),('write-a-boundary-response'),('reproduce-one-bug'),('trace-one-value'),('write-a-behavior-example'),('make-a-scratch-experiment'),('sketch-three-layouts'),('name-the-creative-constraint'),('use-an-honest-placeholder'),('inspect-one-small-diff'),('separate-reference-from-imitation'),('write-a-restart-readme'),('choose-comfortable-movement'),('prepare-your-movement-space'),('choose-a-short-route'),('try-a-gentle-movement-break'),('make-a-weather-backup'),('check-the-practical-details'),('pair-movement-with-an-errand'),('define-a-recovery-friendly-return'),('note-what-felt-manageable'),('choose-enjoyment-over-comparison'),('sort-one-paper-pile'),('gather-for-one-form'),('prepare-one-appointment-call'),('reset-one-small-zone'),('start-a-laundry-stage'),('write-a-repair-description'),('make-a-missing-items-list'),('give-one-item-a-home'),('check-one-admin-due-date'),('close-one-household-loop'),('name-the-purpose-before-unlocking'),('move-one-tempting-shortcut'),('open-the-destination-directly'),('set-a-message-check-window'),('turn-off-autoplay-once'),('write-a-search-stopping-rule'),('review-one-feed-subscription'),('download-the-work-for-offline-use'),('park-the-phone-at-a-transition'),('end-a-browsing-session-deliberately'),('mark-your-resume-line'),('transfer-one-known-detail'),('hide-the-rest-of-the-list'),('split-one-combined-checkbox'),('draft-without-a-recipient'),('name-the-feeling-read-one-line'),('underline-the-requested-verb'),('locate-the-first-unfinished-field'),('write-without-formatting'),('mark-one-part-to-keep'),('read-one-task-line-aloud'),('finish-one-sentence-fragment'),('acknowledge-a-small-finish'),('practice-one-quality'),('add-enjoyment-to-the-task');

INSERT INTO realm8.tip_catalog SELECT id FROM realm_source.tip_catalog;

DO $$ DECLARE f record; BEGIN
 FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname IN ('realm8','realm_source','realm_source_api','realm_shadow','realm_checkpoint','realm_ops')
 OR (n.nspname='public' AND p.proname IN ('realm_source_write_v2','realm_source_read_v2','realm_source_deliver_v1','realm_shadow_lease_v1','realm_shadow_run_v1','realm_shadow_diagnostics_v1')) LOOP
 EXECUTE format('ALTER FUNCTION %s SET timezone = %L',f.oid::regprocedure,'UTC');
 END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';
COMMIT;
