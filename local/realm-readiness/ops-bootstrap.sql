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
