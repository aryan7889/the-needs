-- =============================================================================
-- 0003 Row Level Security: every table is private to its owner (PRD N1)
-- Pattern: (select auth.uid()) is evaluated once per statement, not per row.
-- The service-role key bypasses RLS; server code using it must filter user_id.
-- =============================================================================

-- profiles (keyed by id, not user_id)
alter table public.profiles enable row level security;

create policy "profiles: owner can read"
  on public.profiles for select to authenticated
  using (id = (select auth.uid()));

create policy "profiles: owner can update"
  on public.profiles for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

-- All other user-owned tables share the same four policies.
do $$
declare
  t text;
begin
  foreach t in array array[
    'categories', 'tags', 'items', 'item_tags', 'collections', 'collection_items',
    'notes', 'chunks', 'search_history', 'search_feedback'
  ]
  loop
    execute format('alter table public.%I enable row level security', t);

    execute format(
      'create policy "%1$s: owner can read" on public.%1$I for select to authenticated
         using (user_id = (select auth.uid()))', t);

    execute format(
      'create policy "%1$s: owner can insert" on public.%1$I for insert to authenticated
         with check (user_id = (select auth.uid()))', t);

    execute format(
      'create policy "%1$s: owner can update" on public.%1$I for update to authenticated
         using (user_id = (select auth.uid()))
         with check (user_id = (select auth.uid()))', t);

    execute format(
      'create policy "%1$s: owner can delete" on public.%1$I for delete to authenticated
         using (user_id = (select auth.uid()))', t);
  end loop;
end;
$$;

-- external_api_calls: written only by the server (service role); users may read their own.
alter table public.external_api_calls enable row level security;

create policy "external_api_calls: owner can read"
  on public.external_api_calls for select to authenticated
  using (user_id = (select auth.uid()));
