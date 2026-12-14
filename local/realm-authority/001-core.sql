-- LOCAL ONLY. Intentionally outside supabase/migrations; never run against a hosted database.
\set ON_ERROR_STOP on
BEGIN;
CREATE ROLE realm8_engine NOLOGIN NOSUPERUSER NOBYPASSRLS;
CREATE ROLE realm8_client NOLOGIN NOSUPERUSER NOBYPASSRLS;
CREATE ROLE realm8_fixture NOLOGIN NOSUPERUSER NOBYPASSRLS;
CREATE SCHEMA realm8 AUTHORIZATION realm8_engine;
CREATE SCHEMA realm8_api AUTHORIZATION realm8_engine;
SET ROLE realm8_engine;
ALTER DEFAULT PRIVILEGES IN SCHEMA realm8 REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA realm8_api REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
CREATE DOMAIN realm8.amount AS bigint CHECK (VALUE BETWEEN 0 AND 9007199254740991);
CREATE TABLE realm8.policy (
 id text PRIMARY KEY CHECK(id='pilot-1'), version int NOT NULL CHECK(version=1),
 task_units int[] NOT NULL, focus_seconds int[] NOT NULL, focus_units int NOT NULL,
 tip_units int NOT NULL, support_units int NOT NULL, day_units int NOT NULL, week_units int NOT NULL,
 tip_days int NOT NULL, tip_weeks int NOT NULL, start_days int CHECK(start_days IS NULL)
);
INSERT INTO realm8.policy VALUES ('pilot-1',1,ARRAY[4,2,1],ARRAY[120,600,1500],2,1,6,12,40,1,3,NULL);
CREATE TABLE realm8.accounts (
 owner uuid PRIMARY KEY, login_name name UNIQUE NOT NULL, zone text NOT NULL DEFAULT 'UTC',
 ingress bigint NOT NULL DEFAULT 0 CHECK(ingress>=0), accepted_at timestamptz,
 cutover timestamptz NOT NULL
);
-- Trusted, validated local source snapshot. No browser insert or replacement endpoint.
CREATE TABLE realm8.legacy (
 owner uuid PRIMARY KEY REFERENCES realm8.accounts, envelope jsonb NOT NULL,
 revision realm8.amount NOT NULL, digest text NOT NULL, validated_version int NOT NULL CHECK(validated_version=1)
);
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
CREATE TABLE realm8.events (
 owner uuid REFERENCES realm8.accounts, seq bigint, request uuid NOT NULL,
 kind text NOT NULL, payload jsonb NOT NULL, accepted_at timestamptz NOT NULL,
 PRIMARY KEY(owner,seq), UNIQUE(owner,request)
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
CREATE TABLE realm8.receipts (
 owner uuid REFERENCES realm8.state, request uuid, fingerprint jsonb NOT NULL,
 applied_revision realm8.amount NOT NULL, PRIMARY KEY(owner,request)
);
CREATE TABLE realm8.transactions (
 owner uuid REFERENCES realm8.state, revision bigint, kind text NOT NULL, input jsonb NOT NULL,
 effects jsonb NOT NULL, after_state jsonb NOT NULL, PRIMARY KEY(owner,revision)
);
CREATE TABLE realm8.catalog (kind text, id text, value jsonb NOT NULL, PRIMARY KEY(kind,id));
CREATE TABLE realm8.tip_catalog (id text PRIMARY KEY);

CREATE FUNCTION realm8.immutable() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN RAISE EXCEPTION 'immutable record' USING ERRCODE='23514'; END $$;
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['policy','legacy','events','allocations','receipts','transactions','catalog','tip_catalog'] LOOP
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
CREATE FUNCTION realm8.owner() RETURNS uuid LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE o uuid; BEGIN SELECT owner INTO o FROM realm8.accounts WHERE login_name=session_user;
 IF o IS NULL THEN RAISE EXCEPTION 'unauthorized' USING ERRCODE='42501'; END IF; RETURN o; END $$;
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
CREATE FUNCTION realm8.audit(o uuid,k text,p jsonb) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 PERFORM realm8.assert_state(o);
 INSERT INTO realm8.transactions SELECT o,s.revision,k,p,
 jsonb_build_object('entitlements',(SELECT coalesce(jsonb_agg(to_jsonb(e) ORDER BY key),'[]') FROM realm8.entitlements e WHERE owner=o),
 'cycles',(SELECT coalesce(jsonb_agg(to_jsonb(c) ORDER BY ordinal),'[]') FROM realm8.cycles c WHERE owner=o)),
 realm8.snapshot(o) FROM realm8.state s WHERE s.owner=o;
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
COMMIT;
