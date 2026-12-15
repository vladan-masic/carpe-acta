-- Disposable pre-capture history; installed only by run-local.sh in its private cluster.
INSERT INTO auth.users VALUES('00000000-0000-4000-8000-000000000008');
INSERT INTO public.user_tasks(user_id,id,title,difficulty,urgency,importance,status,previous_status,rank,completed_at)
 VALUES('00000000-0000-4000-8000-000000000008','00000000-0000-4000-8000-000000000009','Historical done',1,0,0,'done','next',0,now()),
 ('00000000-0000-4000-8000-000000000008','00000000-0000-4000-8000-000000000010','Historical open',1,0,0,'next','next',1,NULL);
UPDATE public.task_collections SET imported_ids=ARRAY['00000000-0000-4000-8000-000000000011'::uuid];
INSERT INTO public.focus_history_receipts VALUES('00000000-0000-4000-8000-000000000008','00000000-0000-4000-8000-000000000012');
INSERT INTO public.tip_completions VALUES('00000000-0000-4000-8000-000000000008','old-tip','old-catalog',now());
