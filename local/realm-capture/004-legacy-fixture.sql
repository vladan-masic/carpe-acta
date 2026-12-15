-- Local V1 compatibility double only. Does NOT execute, alter or copy the hosted migration.
-- Demonstrates guards under the existing advisory namespace 714; no V2 activation is exposed.
\set ON_ERROR_STOP on
BEGIN;
SET ROLE realm_source_owner;
CREATE TABLE realm_source.legacy_fixture(owner uuid PRIMARY KEY, revision bigint NOT NULL, snapshot jsonb NOT NULL);
CREATE TABLE realm_source.legacy_activation(owner uuid PRIMARY KEY, revision bigint NOT NULL, digest text NOT NULL, recovery jsonb NOT NULL, cutover bigint NOT NULL);
CREATE TABLE realm_source.legacy_receipts(owner uuid,request uuid,payload jsonb NOT NULL,result jsonb NOT NULL,PRIMARY KEY(owner,request));
CREATE TRIGGER immutable BEFORE UPDATE OR DELETE ON realm_source.legacy_activation FOR EACH ROW EXECUTE FUNCTION realm_source.immutable();
CREATE TRIGGER immutable BEFORE UPDATE OR DELETE ON realm_source.legacy_receipts FOR EACH ROW EXECUTE FUNCTION realm_source.immutable();
CREATE FUNCTION realm_source_api.legacy_write_fixture(p_owner uuid,request uuid,expected bigint,snapshot jsonb) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE o uuid:=realm_source.owner(p_owner); r realm_source.legacy_receipts; result jsonb; fp jsonb:=jsonb_build_object('expected',expected,'snapshot',snapshot);
BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended(o::text,714));
 IF EXISTS(SELECT FROM realm_source.legacy_activation WHERE owner=o) THEN RAISE EXCEPTION 'upgrade required' USING ERRCODE='PT410'; END IF;
 SELECT * INTO r FROM realm_source.legacy_receipts WHERE owner=o AND legacy_receipts.request=legacy_write_fixture.request;
 IF FOUND THEN IF r.payload<>fp THEN RAISE EXCEPTION 'changed retry'; END IF; RETURN r.result; END IF;
 UPDATE realm_source.legacy_fixture SET revision=revision+1,snapshot=legacy_write_fixture.snapshot WHERE owner=o AND revision=expected RETURNING jsonb_build_object('revision',revision) INTO result;
 IF result IS NULL THEN RAISE EXCEPTION 'stale preview' USING ERRCODE='PT409'; END IF;
 INSERT INTO realm_source.legacy_receipts VALUES(o,request,fp,result); RETURN result;
END $$;
CREATE FUNCTION realm_source_api.legacy_preview_fixture(p_owner uuid) RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE o uuid:=realm_source.owner(p_owner); BEGIN
 IF EXISTS(SELECT FROM realm_source.legacy_activation WHERE owner=o) THEN RAISE EXCEPTION 'upgrade required' USING ERRCODE='PT410'; END IF;
 RETURN (SELECT jsonb_build_object('revision',revision,'digest',encode(sha256(convert_to(snapshot::text,'UTF8')),'hex')) FROM realm_source.legacy_fixture WHERE owner=o);
END $$;
-- Test administrator invokes this helper; authenticated cannot activate even a local village.
CREATE FUNCTION realm_source.activate_fixture(o uuid,expected bigint,digest text) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE l realm_source.legacy_fixture; BEGIN
 PERFORM pg_advisory_xact_lock(hashtextextended(o::text,714));
 SELECT * INTO STRICT l FROM realm_source.legacy_fixture WHERE owner=o;
 IF l.revision IS DISTINCT FROM expected OR digest IS DISTINCT FROM encode(sha256(convert_to(l.snapshot::text,'UTF8')),'hex') THEN RAISE EXCEPTION 'stale preview' USING ERRCODE='PT409'; END IF;
 -- Same order as future migration: legacy gate, then source gate; never reverse it.
 PERFORM pg_advisory_xact_lock(hashtextextended(o::text,812));
 INSERT INTO realm_source.legacy_activation VALUES(o,l.revision,digest,l.snapshot,coalesce((SELECT seq FROM realm_source.ingress WHERE owner=o),0));
END $$;
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['legacy_fixture','legacy_activation','legacy_receipts'] LOOP
 EXECUTE format('ALTER TABLE realm_source.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('ALTER TABLE realm_source.%I FORCE ROW LEVEL SECURITY',t);
 EXECUTE format('CREATE POLICY internal ON realm_source.%I TO realm_source_owner USING(true) WITH CHECK(true)',t);
 END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION realm_source_api.legacy_write_fixture(uuid,uuid,bigint,jsonb),realm_source_api.legacy_preview_fixture(uuid) TO authenticated;
RESET ROLE;
COMMIT;
