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
