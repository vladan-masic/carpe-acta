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
