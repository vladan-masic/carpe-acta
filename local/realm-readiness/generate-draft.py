"""Build reviewable SQL from pinned, approved local primitives; never execute SQL."""
from pathlib import Path
import re, hashlib, json
root=Path(__file__).resolve().parents[2]
out=root/'local/realm-readiness/migrations/202612160001_trusted_shadow_DRAFT.sql'
sources={}
def read(p):
 s=(root/p).read_text();sources[p]=hashlib.sha256(s.encode()).hexdigest();return s

def clean(s):
 return re.sub(r'(?m)^(?:\\set .*|BEGIN;|COMMIT;|SET ROLE .*|RESET ROLE;)\n?', '', s)
def function(s,name):
 m=re.search(r'CREATE (?:OR REPLACE )?FUNCTION '+re.escape(name)+r'\(.*?\$\$;',s,re.S)
 if not m:raise ValueError(name)
 return m.group()+'\n'
def remove_table(s,name):
 s,n=re.subn(r'CREATE TABLE realm8\.'+name+r' \(.*?\n\);\n','',s,flags=re.S);assert n==1,name;return s
parts=['-- REVIEW DRAFT ONLY. Not in supabase/migrations. No automatic installer.\nBEGIN;\nSET LOCAL lock_timeout=\'5s\';\nSET LOCAL statement_timeout=\'120s\';\n',read('local/realm-readiness/preflight.sql')]
# Pin the existing source/RPC implementations before moving them behind wrappers.
for path,name,signature,definer in [
 ('supabase/migrations/202610190001_task_conflict_response.sql','write_tasks','uuid,bigint,uuid,jsonb,uuid[]',False),
 ('supabase/migrations/202611040001_focus_history.sql','record_focus_session','jsonb',False),
 ('supabase/migrations/202612120001_realm_account.sql','write_realm','uuid,bigint,uuid,integer,jsonb',True)]:
 original=read(path)
 match=re.search(r'create(?: or replace)? function public\.'+name+r'\(.*?as \$\$(.*?)\$\$',original,re.S|re.I)
 assert match,name
 expected=hashlib.sha256(match.group(1).encode()).hexdigest()
 parts.append("DO $$ BEGIN IF NOT EXISTS(SELECT FROM pg_proc WHERE oid='public.%s(%s)'::regprocedure AND encode(sha256(convert_to(prosrc,'UTF8')),'hex')='%s' AND prosecdef=%s) THEN RAISE EXCEPTION 'Existing RPC differs from reviewed baseline: %s'; END IF; END $$;\n"%(name,signature,expected,str(definer).lower(),name))
core=clean(read('local/realm-authority/001-core.sql'))
core=core.replace('CREATE ROLE realm8_client NOLOGIN NOSUPERUSER NOBYPASSRLS;\n','').replace('CREATE ROLE realm8_fixture NOLOGIN NOSUPERUSER NOBYPASSRLS;\n','')
core=core.replace('CREATE SCHEMA realm8_api AUTHORIZATION realm8_engine;','SET ROLE realm8_engine;').replace('ALTER DEFAULT PRIVILEGES IN SCHEMA realm8_api REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;','ALTER DEFAULT PRIVILEGES REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;')
core=core.replace('login_name name UNIQUE NOT NULL, ','')
for t in ['legacy','events','receipts','transactions']:core=remove_table(core,t)
core=core.replace("'policy','legacy','events','allocations','receipts','transactions','catalog','tip_catalog'","'policy','allocations','catalog','tip_catalog'")
for f in ['realm8.owner','realm8.audit']:core=core.replace(function(core,f).rstrip()+'\n','')
parts += [core,'RESET ROLE;\n']
a=read('local/realm-authority/002-accounting.sql');w=clean(read('local/realm-authority/003-world.sql'))
parts += ['SET ROLE realm8_engine;\n',''.join(function(a,'realm8.'+f) for f in ['entitle','toggle','support','focus_reconcile','apply_event']),w[:w.index('CREATE FUNCTION realm8_api.command')],'RESET ROLE;\n']
c=clean(read('local/realm-capture/001-capture.sql'))
c=re.sub(r'CREATE ROLE realm_source_worker.*?GRANT realm_source_worker TO capture_worker_login;\n','',c,flags=re.S)
c=c.replace("SET ROLE realm_source_owner;",'')
c=c.replace('CREATE SCHEMA realm_source AUTHORIZATION realm_source_owner;', 'GRANT USAGE ON SCHEMA realm_ops TO realm_source_owner;\nGRANT EXECUTE ON FUNCTION realm_ops.enabled(text),realm_ops.eligible(uuid),realm_ops.after_cutover(uuid,timestamptz),realm_ops.lock_account(uuid) TO realm_source_owner;\nCREATE SCHEMA realm_source AUTHORIZATION realm_source_owner;')
c=c.replace('ALTER DEFAULT PRIVILEGES REVOKE','SET ROLE realm_source_owner;\nALTER DEFAULT PRIVILEGES REVOKE',1)
c=c.replace("DO $$ DECLARE t text; BEGIN\n FOREACH t IN ARRAY ARRAY['user_tasks'", "RESET ROLE;\nDO $$ DECLARE t text; BEGIN\n FOREACH t IN ARRAY ARRAY['user_tasks'")
c=c.replace('-- Capture pre-existing records','RESET ROLE;\n-- Capture pre-existing records')
# Operators gate eligibility; old/direct source writes still capture unverified transitions.
c=c.replace(' PERFORM realm_source.owner(o);\n -- BEFORE', ' PERFORM realm_source.owner(o);\n PERFORM realm_ops.lock_account(o);\n -- BEFORE')
c=c.replace("mode:=coalesce(c.mode,'legacy');","mode:=coalesce(c.mode,'legacy');\n IF mode='live' AND NOT realm_ops.eligible(o) THEN mode:='legacy'; END IF;")
# Bounded self-report is a candidate admission policy, never a proof of attention.
start=c.index('  SELECT * INTO st FROM realm_source.starts')
end=c.index('\n END IF;',start)
c=c[:start]+'''  admitted:=mode='live' AND realm_ops.after_cutover(o,(n->>'ended_at')::timestamptz) AND (n->>'started_at') IS NOT NULL AND
   isfinite((n->>'started_at')::timestamptz) AND isfinite((n->>'ended_at')::timestamptz) AND
   (n->>'ended_at')::timestamptz<=accepted AND (n->>'ended_at')::timestamptz>=accepted-interval '7 days' AND
   extract(epoch FROM (n->>'ended_at')::timestamptz-(n->>'started_at')::timestamptz) BETWEEN (n->>'focused_seconds')::int AND 43200 AND
   EXISTS(SELECT FROM public.user_tasks owned_task WHERE owned_task.user_id=o AND owned_task.id=(n->>'task_id')::uuid) AND
   NOT EXISTS(SELECT FROM realm_source.identities i WHERE i.owner=o AND i.kind='focus' AND i.eligible
    AND (n->>'started_at')::timestamptz<(i.original->>'end')::timestamptz AND (n->>'ended_at')::timestamptz>(i.original->>'start')::timestamptz);
  admitted:=coalesce(admitted,false);
  original_fact:=f||jsonb_build_object('start',n->'started_at','end',n->'ended_at','maximumSeconds',(n->>'focused_seconds')::int);'''+c[end:]
# Existing role-compatible APIs retain eligibility context but are only reachable through public wrappers.
api=clean(read('local/realm-capture/002-api.sql'))
api=api.replace('IF limit_count NOT BETWEEN 1 AND 100', 'IF limit_count IS NULL OR limit_count NOT BETWEEN 1 AND 100')
api=re.sub(r'(?m)^GRANT .*realm_source_worker;\n','',api)
api=re.sub(r'(?m)^GRANT .*TO authenticated;\n','',api) # public old grants restored explicitly below
api=api.replace('REVOKE ALL ON FUNCTION realm_source.tasks_legacy','SET ROLE realm_source_owner;\nREVOKE ALL ON FUNCTION realm_source.tasks_legacy',1)
api=api.replace('-- Old RPCs participate','RESET ROLE;\n-- Old RPCs participate')
parts += [read('local/realm-readiness/ops-bootstrap.sql'),c,'RESET ROLE;\n',api,'RESET ROLE;\nGRANT EXECUTE ON FUNCTION public.write_tasks(uuid,bigint,uuid,jsonb,uuid[]),public.record_focus_session(jsonb) TO authenticated;\n']
audit=clean(read('local/realm-capture/003-audit.sql'))
audit=audit[:audit.index('-- Explicit bounded checkpoint')]
audit=re.sub(r'(?m)^CREATE TABLE realm8.checkpoint.*\n','',audit)
parts += ['SET ROLE realm8_engine;\n',audit,'''DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['audit_pending','audit_headers','audit_rows'] LOOP
 EXECUTE format('ALTER TABLE realm8.%I ENABLE ROW LEVEL SECURITY',t);
 EXECUTE format('ALTER TABLE realm8.%I FORCE ROW LEVEL SECURITY',t);
 EXECUTE format('CREATE POLICY engine ON realm8.%I TO realm8_engine USING(true) WITH CHECK(true)',t);
 IF t<>'audit_pending' THEN EXECUTE format('CREATE TRIGGER immutable BEFORE UPDATE OR DELETE ON realm8.%I FOR EACH ROW EXECUTE FUNCTION realm8.immutable()',t); END IF;
 END LOOP;
END $$;
RESET ROLE;
''']
shadow=clean(read('local/realm-shadow/001-shadow.sql'))
shadow=shadow[shadow.index('CREATE SCHEMA realm_shadow'):]
shadow=re.sub(r'REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA realm8_api.*\n','',shadow)
shadow=shadow.replace('CREATE TABLE realm_shadow.projections','SET ROLE realm8_engine;\nCREATE TABLE realm_shadow.projections',1)
shadow=shadow.replace('-- Additional local evidence','RESET ROLE;\nSET ROLE realm_source_owner;\n-- Additional local evidence',1)
shadow=shadow.replace('CREATE TRIGGER zz_shadow_evidence','RESET ROLE;\nCREATE TRIGGER zz_shadow_evidence',1)
shadow=shadow.replace("coalesce(live,false),EXISTS", "coalesce((e.fact->>'eligible')::boolean,false),EXISTS")
processor=clean(read('local/realm-shadow/002-processor.sql'))
processor=re.sub(r'(?m)^GRANT .*\n','',processor)
parts += [shadow,'SET ROLE realm8_engine;\n',processor,'RESET ROLE;\n']
for p in ['checkpoint.sql','boundary.sql','worker.sql','erasure.sql']:
 parts.append(read('local/realm-readiness/'+p))
catalog=re.findall(r'    id: \"([a-z0-9-]+)\"',read('src/data/tips.ts'))
assert len(catalog)>10 and len(catalog)==len(set(catalog))
parts += ['INSERT INTO realm_source.tip_catalog VALUES '+','.join("('"+x+"')" for x in catalog)+';\n','INSERT INTO realm8.tip_catalog SELECT id FROM realm_source.tip_catalog;\n']
# Canonical timestamps/hashes and the seven-day elapsed window must not depend on
# a caller's PostgREST timezone preference or a worker connection's session GUC.
parts.append("""DO $$ DECLARE f record; BEGIN
 FOR f IN SELECT p.oid FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname IN ('realm8','realm_source','realm_source_api','realm_shadow','realm_checkpoint','realm_ops')
 OR (n.nspname='public' AND p.proname IN ('realm_source_write_v2','realm_source_read_v2','realm_source_deliver_v1','realm_shadow_lease_v1','realm_shadow_run_v1','realm_shadow_diagnostics_v1')) LOOP
 EXECUTE format('ALTER FUNCTION %s SET timezone = %L',f.oid::regprocedure,'UTC');
 END LOOP;
END $$;
""")
parts.append("NOTIFY pgrst, 'reload schema';\nCOMMIT;\n")
result='\n'.join(parts)
for banned in ['realm8_client','realm8_fixture','capture_worker_login','shadow_worker_login','realm_source_worker','realm_shadow_worker','enqueue_fixture','CREATE ROLE anon','CREATE ROLE authenticated','CREATE TABLE auth.users','\\set']:
 assert banned not in result,banned
out.write_text(result)
(root/'docs/design/realm-stage8b4/draft-sources.json').write_text(json.dumps({'sources':sources,'draftSha256':hashlib.sha256(result.encode()).hexdigest()},indent=2)+'\n')
print('Generated review draft only:',out.relative_to(root))
