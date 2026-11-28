-- S6 (30 Nov - 06 Dec): pre-deployment audit. READ-ONLY.
-- Run in the Supabase SQL Editor on the project you are about to deploy.
-- Every row returned is something to REVIEW before going live (not always a bug).
-- An empty result is ideal.

select 'table without RLS' as finding,
       format('%I.%I', n.nspname, c.relname) as object,
       'alter table ... enable row level security; and add policies' as advice
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public'
   and c.relkind = 'r'
   and not c.relrowsecurity

union all

select 'RLS enabled but no policy',
       format('%I.%I', n.nspname, c.relname),
       'app users cannot read or write it; add the policies the app needs'
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace
 where n.nspname = 'public'
   and c.relkind = 'r'
   and c.relrowsecurity
   and not exists (select 1 from pg_policy p where p.polrelid = c.oid)

union all

select 'policy that allows everything (using true)',
       format('%s: %s', p.polrelid::regclass, p.polname),
       'check that public access to these rows is really intended'
  from pg_policy p
 where pg_get_expr(p.polqual, p.polrelid) = 'true'

union all

select 'security definer function without fixed search_path',
       format('%I.%I(%s)', n.nspname, p.proname, pg_get_function_identity_arguments(p.oid)),
       'add: set search_path = public, pg_temp'
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.prosecdef
   and not exists (
         select 1
           from unnest(coalesce(p.proconfig, '{}'::text[])) cfg
          where cfg like 'search_path=%')

union all

select 'function callable by anonymous users',
       format('%I.%I(%s)', n.nspname, p.proname, pg_get_function_identity_arguments(p.oid)),
       'revoke execute on function ... from anon; (unless it must work before login)'
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public'
   and p.prokind = 'f'
   and p.prorettype <> 'trigger'::regtype
   and has_function_privilege('anon', p.oid, 'EXECUTE')

union all

select 'anonymous users can change table data',
       format('public.%I', table_name),
       'revoke ' || string_agg(lower(privilege_type), ', ' order by privilege_type)
         || ' on table ... from anon;'
  from information_schema.role_table_grants
 where table_schema = 'public'
   and grantee = 'anon'
   and privilege_type in ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')
 group by table_name

union all

select 'public storage bucket',
       name,
       'files in this bucket can be read by anyone with the link'
  from storage.buckets
 where public

order by 1, 2;
