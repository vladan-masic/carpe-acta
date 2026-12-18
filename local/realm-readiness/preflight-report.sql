-- REVIEW ONLY. Aggregate compatibility checks; no titles, notes, identifiers or user rows returned.
-- Run only against an explicitly authorized environment. This task ran local fixtures only.
SELECT current_setting('server_version') AS postgres_version;
SELECT n.nspname,p.proname,pg_get_function_identity_arguments(p.oid) AS signature,
 p.prosecdef AS security_definer,p.proconfig
FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
WHERE n.nspname='public' AND p.proname IN ('write_tasks','read_tasks','record_focus_session','write_realm','read_realm');
SELECT count(*) FILTER(WHERE length(id)>160 OR length(tip_id)>160) AS unsupported_tip_identifiers,
 max(length(id)) AS longest_occurrence_identifier,max(length(tip_id)) AS longest_catalog_identifier
FROM public.tip_completions;
SELECT count(*) FILTER(WHERE status='done') AS historical_done,
 count(*) FILTER(WHERE status<>'done') AS historical_open FROM public.user_tasks;
SELECT count(*) FILTER(WHERE started_at IS NULL) AS missing_focus_start,
 count(*) FILTER(WHERE focused_seconds>43200 OR NOT isfinite(ended_at)) AS unsupported_focus
FROM public.focus_history;
SELECT count(*) AS retained_focus_tombstones FROM public.focus_history_receipts r
WHERE NOT EXISTS(SELECT FROM public.focus_history h WHERE h.user_id=r.user_id AND h.session_id=r.session_id);
SELECT count(*) AS villages, max(revision) AS largest_revision FROM public.realm_villages;
SELECT count(*) AS retained_mutation_receipts FROM public.realm_operations;
SELECT count(*) FILTER(WHERE cardinality(imported_ids)>10000) AS large_import_lists FROM public.task_collections;
SELECT n.nspname,c.relname,c.relrowsecurity,c.relforcerowsecurity FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
WHERE n.nspname='public' AND c.relname IN ('user_tasks','user_subtasks','task_collections','tip_completions','focus_history','focus_history_receipts','realm_villages','realm_operations');
SELECT rolname,rolsuper,rolbypassrls,rolcanlogin FROM pg_roles
WHERE rolname IN ('anon','authenticated','service_role','authenticator','postgres','realm8_engine','realm_source_owner');
-- Nonzero unsupported identifiers: stop. Never truncate, delete, silently hash or reward them.
-- Large import lists/data volumes: benchmark installation/backfill under a restored synthetic copy.
-- Missing starts/retained receipts are supported historical data; they do not become eligible.
