-- TEST ONLY, NOT INCLUDED IN MIGRATION DRAFT. Synthetic long-history audit exercise.
CREATE FUNCTION public.readiness_history_page(p uuid,first_id int,n int) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE i int; id uuid;
BEGIN
 IF n NOT BETWEEN 1 AND 64 THEN RAISE EXCEPTION 'fixture page bound'; END IF;
 PERFORM 1 FROM realm8.state WHERE owner=p FOR UPDATE;
 FOR i IN first_id..first_id+n-1 LOOP
  id:=md5('readiness-historical-'||i)::uuid;
  PERFORM realm8.apply_event(p,'historical_task',jsonb_build_object('id',id),'2020-01-01');
  UPDATE realm8.state SET revision=revision+1 WHERE owner=p;
  PERFORM realm8.audit(p,'synthetic-historical',jsonb_build_object('kind','historical_task','id',id));
 END LOOP;
END $$;
REVOKE ALL ON FUNCTION public.readiness_history_page(uuid,int,int) FROM PUBLIC,anon,authenticated,service_role;
