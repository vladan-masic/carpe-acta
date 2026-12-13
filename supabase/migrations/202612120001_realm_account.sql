begin;
-- Additive and isolated: no task/reward integrations, no backfill, no guest import.
create table public.realm_villages (
  user_id uuid primary key references auth.users(id) on delete cascade,
  version integer not null check (version = 1),
  revision bigint not null check (revision between 1 and 9007199254740991),
  mutation_id uuid not null,
  state jsonb not null check (jsonb_typeof(state) = 'object'),
  updated_at timestamptz not null default now()
);
-- Receipts survive subsequent saves and resets. Never prune while clients may retry.
-- Store a request fingerprint, not another village snapshot.
create table public.realm_operations (
  user_id uuid not null references auth.users(id) on delete cascade,
  mutation_id uuid not null,
  expected_revision bigint not null,
  version integer not null,
  fingerprint text not null,
  applied_revision bigint not null,
  primary key (user_id, mutation_id)
);
alter table public.realm_villages enable row level security;
alter table public.realm_operations enable row level security;
create policy realm_owner_read on public.realm_villages for select to authenticated using ((select auth.uid()) = user_id);
-- No client write policies or table write grants. Every write must use CAS.
revoke all on public.realm_villages, public.realm_operations from public, anon, authenticated;
grant select on public.realm_villages to authenticated;

create function public.read_realm(p_owner uuid) returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
begin
  if auth.uid() is null or auth.uid() is distinct from p_owner then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  return (select jsonb_build_object('version', version, 'revision', revision, 'mutationId', mutation_id, 'state', state)
    from public.realm_villages where user_id = p_owner);
end $$;

create function public.write_realm(p_owner uuid, p_expected bigint, p_mutation uuid, p_version integer, p_state jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  current_row public.realm_villages;
  receipt public.realm_operations;
  fingerprint text;
  next_revision bigint;
begin
  -- Fixed owner assertion is mandatory: this definer bypasses table RLS only to
  -- enforce CAS without granting clients direct INSERT/UPDATE/DELETE privileges.
  if auth.uid() is null or auth.uid() is distinct from p_owner then
    raise exception 'Not authorized' using errcode = '42501';
  end if;
  if p_expected is null or p_expected < 0 or p_expected >= 9007199254740991 or p_mutation is null
     or p_version is distinct from 1 or jsonb_typeof(p_state) is distinct from 'object'
     or octet_length(p_state::text) > 4194304
     or not (p_state ?& array['village','rewards','xp','sequence','journal']) then
    raise exception 'Invalid village envelope' using errcode = '22023';
  end if;
  fingerprint := encode(sha256(convert_to(p_state::text, 'UTF8')), 'hex');
  -- Includes first creation, where no row exists to lock. Collisions only serialize.
  perform pg_advisory_xact_lock(hashtextextended(p_owner::text, 714));
  select * into current_row from public.realm_villages where user_id = p_owner for update;
  select * into receipt from public.realm_operations where user_id = p_owner and mutation_id = p_mutation;
  if found then
    if receipt.expected_revision <> p_expected or receipt.version <> p_version or receipt.fingerprint <> fingerprint then
      raise exception 'Operation identity reused with different input' using errcode = '22023';
    end if;
    -- The operation succeeded earlier. Return the latest state, never roll it back.
    return public.read_realm(p_owner);
  end if;
  if coalesce(current_row.revision, 0) <> p_expected then
    raise exception 'Village conflict' using errcode = 'PT409';
  end if;
  next_revision := p_expected + 1;
  insert into public.realm_villages(user_id, version, revision, mutation_id, state)
    values (p_owner, p_version, next_revision, p_mutation, p_state)
    on conflict (user_id) do update set version = excluded.version, revision = excluded.revision,
      mutation_id = excluded.mutation_id, state = excluded.state, updated_at = now();
  insert into public.realm_operations values (p_owner, p_mutation, p_expected, p_version, fingerprint, next_revision);
  return public.read_realm(p_owner);
end $$;
revoke all on function public.read_realm(uuid) from public, anon, authenticated;
revoke all on function public.write_realm(uuid, bigint, uuid, integer, jsonb) from public, anon, authenticated;
grant execute on function public.read_realm(uuid) to authenticated;
grant execute on function public.write_realm(uuid, bigint, uuid, integer, jsonb) to authenticated;
commit;
