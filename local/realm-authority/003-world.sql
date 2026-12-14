\set ON_ERROR_STOP on
BEGIN;
SET ROLE realm8_engine;
INSERT INTO realm8.catalog VALUES
 ('research','foundations','{"tier":1,"cost":{"wood":8,"stone":8}}'),
 ('research','packing','{"tier":2,"cost":{"wood":8,"food":8}}'),
 ('research','trailcraft','{"tier":3,"cost":{"food":12,"iron":4}}'),
 ('research','masonry','{"tier":4,"requires":"foundations","cost":{"stone":16,"iron":6}}'),
 ('research','caravans','{"tier":5,"requires":"packing","cost":{"wood":16,"iron":8}}'),
 ('destination','meadow','{"level":1,"hero":2,"forest":0,"cost":{"food":8},"reward":{"wood":12,"food":4}}'),
 ('destination','river','{"level":2,"hero":2,"forest":1,"cost":{"food":10,"wood":4},"reward":{"stone":18}}'),
 ('destination','ridge','{"level":3,"hero":3,"forest":1,"cost":{"food":12,"iron":2},"reward":{"iron":14,"stone":8}}'),
 ('destination','orchard','{"level":4,"hero":3,"forest":2,"cost":{"food":14,"wood":6},"reward":{"food":30,"wood":8}}'),
 ('destination','pass','{"level":5,"hero":4,"forest":3,"cost":{"food":16,"iron":4},"reward":{"iron":18,"stone":16}}'),
 ('contract','potter','{"level":1,"cost":{"wood":8},"reward":{"stone":8}}'),
 ('contract','gardener','{"level":2,"cost":{"stone":8,"wood":4},"reward":{"food":18}}'),
 ('contract','cartographer','{"level":3,"destination":"river","cost":{"food":6},"reward":{"iron":8}}'),
 ('contract','storyteller','{"level":4,"cost":{"food":4},"reward":{}}'),
 ('contract','bridgewright','{"level":5,"destination":"pass","cost":{"wood":12,"stone":12},"reward":{"iron":16}}');
CREATE FUNCTION realm8.n(j jsonb) RETURNS bigint LANGUAGE plpgsql IMMUTABLE SET search_path='' AS $$
DECLARE n bigint;
BEGIN
 IF jsonb_typeof(j) IS DISTINCT FROM 'number' OR j::text !~ '^(0|[1-9][0-9]*)$' THEN RAISE EXCEPTION 'not a bounded integer' USING ERRCODE='22023'; END IF;
 n:=j::text::bigint;
 IF n>9007199254740991 THEN RAISE EXCEPTION 'unsafe integer' USING ERRCODE='22023'; END IF; RETURN n;
END $$;
CREATE FUNCTION realm8.validate_world(world jsonb) RETURNS void LANGUAGE plpgsql SET search_path='' AS $$
DECLARE v jsonb:=world->'village'; k text; category text; field text; e jsonb; prev bigint:=9007199254740991; lev bigint;
BEGIN
 PERFORM realm8.keys(world,ARRAY['village','sequence','journal']);
 PERFORM realm8.keys(v,ARRAY['stock','levels','explored','research','destinations','contracts']);
 PERFORM realm8.keys(v->'stock',ARRAY['wood','stone','food','iron']);
 PERFORM realm8.keys(v->'levels',ARRAY['hall','sawmill','quarry','farm','mine','workshop','marketplace','academy','guild','tavern']);
 FOR k IN SELECT jsonb_object_keys(v->'stock') LOOP PERFORM realm8.n(v->'stock'->k); END LOOP;
 FOR k IN SELECT jsonb_object_keys(v->'levels') LOOP
  lev:=realm8.n(v->'levels'->k); IF lev>5 OR (k='hall' AND lev<1) THEN RAISE EXCEPTION 'invalid level' USING ERRCODE='22023'; END IF;
 END LOOP;
 IF realm8.n(v->'explored')>3 THEN RAISE EXCEPTION 'invalid forest' USING ERRCODE='22023'; END IF;
 FOREACH category IN ARRAY ARRAY['research','destination','contract'] LOOP
  field:=CASE category WHEN 'research' THEN 'research' ELSE category||'s' END;
  IF jsonb_typeof(v->field) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'invalid array' USING ERRCODE='22023'; END IF;
  IF EXISTS(SELECT FROM jsonb_array_elements_text(v->field) x WHERE NOT EXISTS(SELECT FROM realm8.catalog WHERE kind=category AND id=x)) OR
   (SELECT count(*)<>count(DISTINCT x) FROM jsonb_array_elements_text(v->field) x) THEN RAISE EXCEPTION 'invalid activities' USING ERRCODE='22023'; END IF;
 END LOOP;
 PERFORM realm8.n(world->'sequence');
 IF jsonb_typeof(world->'journal') IS DISTINCT FROM 'array' OR jsonb_array_length(world->'journal')>8 THEN RAISE EXCEPTION 'invalid journal' USING ERRCODE='22023'; END IF;
 FOR e IN SELECT value FROM jsonb_array_elements(world->'journal') LOOP
  PERFORM realm8.keys(e,CASE WHEN e->>'kind'='built' THEN ARRAY['id','kind','building'] ELSE ARRAY['id','kind','stage'] END);
  lev:=realm8.n(e->'id'); IF lev=0 OR lev>realm8.n(world->'sequence') OR lev>=prev THEN RAISE EXCEPTION 'invalid journal order' USING ERRCODE='22023'; END IF; prev:=lev;
  IF e->>'kind'='built' THEN
   IF NOT (v->'levels') ? (e->>'building') THEN RAISE EXCEPTION 'invalid building' USING ERRCODE='22023'; END IF;
  ELSIF e->>'kind'='returned' THEN
   IF realm8.n(e->'stage') NOT BETWEEN 1 AND realm8.n(v->'explored') THEN RAISE EXCEPTION 'invalid stage' USING ERRCODE='22023'; END IF;
  ELSE RAISE EXCEPTION 'invalid journal kind' USING ERRCODE='22023'; END IF;
 END LOOP;
END $$;
CREATE FUNCTION realm8.world_constraint() RETURNS trigger LANGUAGE plpgsql SET search_path='' AS $$
BEGIN PERFORM realm8.validate_world(NEW.world); RETURN NEW; END $$;
CREATE TRIGGER valid_world BEFORE INSERT OR UPDATE OF world ON realm8.state FOR EACH ROW EXECUTE FUNCTION realm8.world_constraint();
CREATE FUNCTION realm8.reduce(world jsonb,wallet bigint,xp bigint,action text,args jsonb) RETURNS jsonb
LANGUAGE plpgsql SET search_path='' AS $$
DECLARE v jsonb:=world->'village'; levels jsonb:=v->'levels'; inv jsonb:=v->'stock';
 price jsonb:='{}'; outcome jsonb:='{}'; item jsonb; id text; target int; hall int:=(levels->>'hall')::int;
 workshop int:=(levels->>'workshop')::int; discount int:=0; unlock int; stage int:=(v->>'explored')::int;
 seq bigint:=(world->>'sequence')::bigint; journal jsonb:=world->'journal'; entry jsonb;
 k text; n realm8.amount; paid bigint; amount bigint; from_id text; to_id text; level int; field text; route text;
BEGIN
 IF action='trade' THEN PERFORM realm8.keys(args,ARRAY['from','to']);
 ELSE PERFORM realm8.keys(args,ARRAY['id']); END IF;
 id:=args->>'id';
 IF action='build' THEN
  IF id IS NULL OR NOT levels ? id THEN RAISE EXCEPTION 'invalid' USING ERRCODE='22023'; END IF;
  target:=(levels->>id)::int+1;
  unlock:=CASE WHEN id IN ('mine','workshop','marketplace') THEN 2 WHEN id IN ('academy','guild') THEN 3 WHEN id='tavern' THEN 4 ELSE 1 END;
  IF target>5 THEN RAISE EXCEPTION 'maximum'; END IF;
  IF hall<unlock OR (id<>'hall' AND target>hall+1) THEN RAISE EXCEPTION 'hallRequired'; END IF;
  IF target>=3 AND id<>'workshop' AND workshop<target-2 THEN RAISE EXCEPTION 'workshopRequired'; END IF;
  IF v->'research' ? 'foundations' THEN discount:=discount+5; END IF;
  IF v->'research' ? 'masonry' THEN discount:=discount+5; END IF;
  price:=jsonb_build_object('coins',target*3,'wood',ceil((CASE WHEN id='hall' THEN 8 ELSE 5 END)*target*(100-discount)/100.0),
   'stone',ceil((CASE WHEN id='hall' THEN 6 ELSE 3 END)*target*(100-discount)/100.0),'food',ceil(2*target*(100-discount)/100.0),'iron',ceil(greatest(0,target-2)*4*(100-discount)/100.0));
  levels:=jsonb_set(levels,ARRAY[id],to_jsonb(target)); seq:=seq+1;
  entry:=jsonb_build_object('id',seq,'kind','built','building',id);
 ELSIF action='supply' THEN
  IF id IS NULL OR id NOT IN ('wood','stone','food','iron') THEN RAISE EXCEPTION 'invalid' USING ERRCODE='22023'; END IF;
  IF id='iron' AND (levels->>'mine')::int=0 THEN RAISE EXCEPTION 'mineRequired'; END IF;
  k:=CASE id WHEN 'wood' THEN 'sawmill' WHEN 'stone' THEN 'quarry' WHEN 'food' THEN 'farm' ELSE 'mine' END;
  amount:=8+(levels->>k)::int*4+workshop*2+hall-1+
   CASE WHEN v->'research' ? 'packing' THEN 2 ELSE 0 END+CASE WHEN v->'research' ? 'caravans' THEN 2 ELSE 0 END;
  price:='{"coins":5}'; outcome:=jsonb_build_object(id,amount);
 ELSIF action='trade' THEN
  from_id:=args->>'from'; to_id:=args->>'to'; level:=(levels->>'marketplace')::int;
  IF from_id IS NULL OR to_id IS NULL OR from_id NOT IN ('wood','stone','food','iron') OR to_id NOT IN ('wood','stone','food','iron') THEN RAISE EXCEPTION 'invalid' USING ERRCODE='22023'; END IF;
  IF from_id=to_id OR level<1 OR ((from_id='food' OR to_id='food') AND level<2) OR ((from_id='iron' OR to_id='iron') AND level<3) THEN RAISE EXCEPTION 'buildingRequired'; END IF;
  price:=jsonb_build_object(from_id,6); outcome:=jsonb_build_object(to_id,CASE WHEN level>=5 THEN 5 WHEN level>=4 THEN 4 ELSE 3 END);
 ELSIF action='forest' THEN
  route:=id;
  IF route IS NULL OR route NOT IN ('gather','survey') THEN RAISE EXCEPTION 'invalid' USING ERRCODE='22023'; END IF;
  IF stage>=3 THEN RAISE EXCEPTION 'explored'; END IF;
  IF hall<2 THEN RAISE EXCEPTION 'hallRequired'; END IF;
  IF xp/50+1<stage+2 THEN RAISE EXCEPTION 'heroRequired'; END IF;
  price:=jsonb_build_object('coins',4,'food',8+stage*4,'iron',CASE WHEN stage=2 THEN 4 ELSE 0 END);
  outcome:=CASE WHEN route='gather' THEN jsonb_build_object('wood',12+stage*4,'stone',8+stage*3) ELSE jsonb_build_object('food',10,'iron',4+stage*2) END;
  stage:=stage+1; seq:=seq+1; entry:=jsonb_build_object('id',seq,'kind','returned','stage',stage);
 ELSIF action IN ('research','destination','contract') THEN
  SELECT c.value INTO item FROM realm8.catalog c WHERE c.kind=action AND c.id=args->>'id';
  IF item IS NULL THEN RAISE EXCEPTION 'invalid' USING ERRCODE='22023'; END IF;
  field:=CASE action WHEN 'research' THEN 'research' ELSE action||'s' END;
  IF v->field ? id THEN RAISE EXCEPTION 'completed'; END IF;
  IF action='research' THEN
   IF (levels->>'academy')::int<(item->>'tier')::int THEN RAISE EXCEPTION 'buildingRequired'; END IF;
   IF item ? 'requires' AND NOT (v->'research' ? (item->>'requires')) THEN RAISE EXCEPTION 'prerequisite'; END IF;
  ELSIF action='destination' THEN
   IF (levels->>'guild')::int<(item->>'level')::int THEN RAISE EXCEPTION 'buildingRequired'; END IF;
   IF xp/50+1<(item->>'hero')::int THEN RAISE EXCEPTION 'heroRequired'; END IF;
   IF stage<(item->>'forest')::int THEN RAISE EXCEPTION 'prerequisite'; END IF;
  ELSE
   IF (levels->>'tavern')::int<(item->>'level')::int THEN RAISE EXCEPTION 'buildingRequired'; END IF;
   IF item ? 'destination' AND NOT (v->'destinations' ? (item->>'destination')) THEN RAISE EXCEPTION 'prerequisite'; END IF;
  END IF;
  price:=item->'cost'; outcome:=coalesce(item->'reward','{}');
  IF action='destination' AND v->'research' ? 'trailcraft' THEN price:=jsonb_set(price,'{food}',to_jsonb(greatest(0,(price->>'food')::int-4))); END IF;
  v:=jsonb_set(v,ARRAY[field],(v->field)||jsonb_build_array(id));
 ELSE RAISE EXCEPTION 'unapproved action' USING ERRCODE='22023'; END IF;
 paid:=coalesce((price->>'coins')::bigint,0);
 IF wallet<paid THEN RAISE EXCEPTION 'resources'; END IF;
 FOR k IN SELECT jsonb_object_keys(inv) LOOP
  amount:=coalesce((price->>k)::bigint,0);
  IF (inv->>k)::bigint<amount THEN RAISE EXCEPTION 'resources'; END IF;
  n:=(inv->>k)::bigint-amount+coalesce((outcome->>k)::bigint,0);
  inv:=jsonb_set(inv,ARRAY[k],to_jsonb(n));
 END LOOP;
 IF entry IS NOT NULL THEN SELECT jsonb_agg(value ORDER BY ord) INTO journal FROM jsonb_array_elements(jsonb_build_array(entry)||journal) WITH ORDINALITY a(value,ord) WHERE ord<=8; END IF;
 v:=v||jsonb_build_object('stock',inv,'levels',levels,'explored',stage);
 world:=jsonb_build_object('village',v,'sequence',seq,'journal',journal);
 PERFORM realm8.validate_world(world);
 RETURN jsonb_build_object('world',world,'wallet',wallet-paid,'spent',paid);
END $$;
CREATE FUNCTION realm8_api.command(request_id uuid,expected bigint,action text,args jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE o uuid:=realm8.owner(); s realm8.state; r realm8.receipts; fp jsonb; result jsonb;
BEGIN
 IF request_id IS NULL OR expected IS NULL OR action IS NULL OR args IS NULL OR pg_column_size(args)>1024 THEN RAISE EXCEPTION 'invalid command' USING ERRCODE='22023'; END IF;
 SELECT * INTO STRICT s FROM realm8.state WHERE owner=o FOR UPDATE;
 fp:=jsonb_build_object('api',1,'expected',expected,'action',action,'args',args);
 SELECT * INTO r FROM realm8.receipts WHERE owner=o AND request=request_id;
 IF FOUND THEN
  IF r.fingerprint<>fp THEN RAISE EXCEPTION 'altered retry' USING ERRCODE='22023'; END IF;
  RETURN jsonb_build_object('appliedRevision',r.applied_revision,'state',realm8.snapshot(o));
 END IF;
 IF s.revision<>expected THEN RAISE EXCEPTION 'stale revision' USING ERRCODE='PT409'; END IF;
 result:=realm8.reduce(s.world,s.wallet,s.xp,action,args);
 UPDATE realm8.state SET world=result->'world',wallet=(result->>'wallet')::bigint,spent=spent+(result->>'spent')::bigint,revision=revision+1 WHERE owner=o;
 INSERT INTO realm8.receipts VALUES(o,request_id,fp,s.revision+1);
 PERFORM realm8.audit(o,'command',fp);
 RETURN jsonb_build_object('appliedRevision',s.revision+1,'state',realm8.snapshot(o));
END $$;
RESET ROLE;
COMMIT;
