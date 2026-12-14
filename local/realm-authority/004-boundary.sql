\set ON_ERROR_STOP on
BEGIN;
SET ROLE realm8_engine;
-- Only the fixture gateway may install an envelope already accepted by parseRealm().
-- Stage 8B.1 has no V1 production connection and no user-upload activation endpoint.
CREATE FUNCTION realm8_api.install_fixture(o uuid,login_name name,envelope jsonb,zone text,cutover timestamptz) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE world jsonb; coins bigint; xp bigint;
BEGIN
 PERFORM realm8.keys(envelope,ARRAY['version','revision','mutationId','state']);
 IF envelope->>'version'<>'1' OR pg_column_size(envelope)>4194304 OR cutover IS NULL THEN RAISE EXCEPTION 'invalid legacy' USING ERRCODE='22023'; END IF;
 PERFORM realm8.n(envelope->'revision'); PERFORM realm8.ident(envelope->>'mutationId');
 coins:=realm8.n(envelope#>'{state,village,stock,coins}'); xp:=realm8.n(envelope#>'{state,xp}');
 world:=(envelope->'state')-ARRAY['rewards','xp']; world:=world#-'{village,stock,coins}';
 PERFORM realm8.validate_world(world);
 IF coins>900 OR xp>200 OR (SELECT sum(value::text::bigint) FROM jsonb_each(world#>'{village,stock}'))>10000 THEN
 RAISE EXCEPTION 'legacy admission requires review' USING ERRCODE='22023'; END IF;
 IF NOT EXISTS(SELECT FROM pg_timezone_names WHERE name=zone) THEN RAISE EXCEPTION 'invalid timezone' USING ERRCODE='22023'; END IF;
 INSERT INTO realm8.accounts(owner,login_name,zone,cutover) VALUES(o,login_name,zone,cutover);
 INSERT INTO realm8.legacy VALUES(o,envelope,(envelope->>'revision')::bigint,encode(sha256(convert_to(envelope::text,'UTF8')),'hex'),1);
END $$;
CREATE FUNCTION realm8_api.preview() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT jsonb_build_object('revision',l.revision,'digest',l.digest,'converter',1,'policy','pilot-1',
 'legacyCoins',l.envelope#>'{state,village,stock,coins}','legacyXP',l.envelope#>'{state,xp}',
 'closedFictionalAdjustment',l.envelope#>'{state,rewards,adjustment}') FROM realm8.legacy l WHERE owner=realm8.owner()
$$;
CREATE FUNCTION realm8_api.activate(request_id uuid,expected bigint,digest text) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE o uuid:=realm8.owner(); l realm8.legacy; fp jsonb; r realm8.receipts; w jsonb; c bigint; x bigint;
BEGIN
 IF request_id IS NULL OR expected IS NULL OR digest IS NULL THEN RAISE EXCEPTION 'invalid activation' USING ERRCODE='22023'; END IF;
 PERFORM 1 FROM realm8.accounts WHERE owner=o FOR UPDATE;
 SELECT * INTO STRICT l FROM realm8.legacy WHERE owner=o;
 fp:=jsonb_build_object('api',1,'action','activate','expected',expected,'digest',digest);
 SELECT * INTO r FROM realm8.receipts WHERE owner=o AND request=request_id;
 IF FOUND THEN
  IF r.fingerprint<>fp THEN RAISE EXCEPTION 'altered retry' USING ERRCODE='22023'; END IF;
  RETURN jsonb_build_object('appliedRevision',r.applied_revision,'state',realm8.snapshot(o));
 END IF;
 IF EXISTS(SELECT FROM realm8.state WHERE owner=o) THEN RAISE EXCEPTION 'already activated' USING ERRCODE='23505'; END IF;
 IF l.revision<>expected OR l.digest<>digest THEN RAISE EXCEPTION 'stale preview' USING ERRCODE='PT409'; END IF;
 w:=(l.envelope->'state')-ARRAY['rewards','xp']; w:=w#-'{village,stock,coins}';
 c:=(l.envelope#>>'{state,village,stock,coins}')::bigint; x:=(l.envelope#>>'{state,xp}')::bigint;
 INSERT INTO realm8.state(owner,opening,opening_xp,wallet,xp,world,policy,baseline,baseline_digest)
 VALUES(o,c,x,c,x,w,'pilot-1',l.envelope,l.digest);
 INSERT INTO realm8.receipts VALUES(o,request_id,fp,0);
 PERFORM realm8.audit(o,'legacy-opening',jsonb_build_object('digest',l.digest,'converter',1,'closedAdjustment',l.envelope#>'{state,rewards,adjustment}'));
 RETURN jsonb_build_object('appliedRevision',0,'state',realm8.snapshot(o));
END $$;
CREATE FUNCTION realm8_api.recovery() RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT jsonb_build_object('original',s.baseline,'digest',s.baseline_digest,
 'config',jsonb_build_object('policy',s.policy,'zone',a.zone,'cutover',a.cutover),'current',realm8.snapshot(s.owner),
 'transactions',(SELECT coalesce(jsonb_agg(to_jsonb(t) ORDER BY revision),'[]') FROM realm8.transactions t WHERE t.owner=s.owner))
 FROM realm8.state s JOIN realm8.accounts a ON a.owner=s.owner WHERE s.owner=realm8.owner()
$$;
CREATE FUNCTION realm8.frozen_baseline() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN
 IF ROW(NEW.owner,NEW.opening,NEW.opening_xp,NEW.baseline,NEW.baseline_digest,NEW.policy,NEW.activated_at)
 IS DISTINCT FROM ROW(OLD.owner,OLD.opening,OLD.opening_xp,OLD.baseline,OLD.baseline_digest,OLD.policy,OLD.activated_at) THEN
 RAISE EXCEPTION 'immutable opening' USING ERRCODE='23514'; END IF; RETURN NEW;
END $$;
CREATE TRIGGER frozen_baseline BEFORE UPDATE ON realm8.state FOR EACH ROW EXECUTE FUNCTION realm8.frozen_baseline();
CREATE TRIGGER no_reset BEFORE DELETE ON realm8.state FOR EACH ROW EXECUTE FUNCTION realm8.immutable();
REVOKE ALL ON ALL TABLES IN SCHEMA realm8 FROM PUBLIC,realm8_client,realm8_fixture;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA realm8 FROM PUBLIC,realm8_client,realm8_fixture;
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA realm8_api FROM PUBLIC,realm8_client,realm8_fixture;
GRANT USAGE ON SCHEMA realm8_api TO realm8_client,realm8_fixture;
GRANT EXECUTE ON FUNCTION realm8_api.read(),realm8_api.preview(),realm8_api.activate(uuid,bigint,text),
 realm8_api.command(uuid,bigint,text,jsonb),realm8_api.refresh(),realm8_api.recovery() TO realm8_client;
GRANT EXECUTE ON FUNCTION realm8_api.install_fixture(uuid,name,jsonb,text,timestamptz),
 realm8_api.enqueue_fixture(uuid,uuid,text,jsonb,timestamptz) TO realm8_fixture;
RESET ROLE;
COMMIT;
