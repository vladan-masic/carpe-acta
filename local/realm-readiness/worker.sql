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
