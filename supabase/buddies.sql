-- ClayTrack Buddies: apply to a dedicated Supabase project.
-- Private tables; only narrowly scoped RPCs available to public clients.
-- The unguessable room UUID is a bearer invite. Anyone holding it can join/read.
-- Each player has a separate secret, never returned by read/join.
create schema if not exists claytrack_private;
revoke all on schema claytrack_private from public, anon, authenticated;
create table claytrack_private.rooms (
 id uuid primary key, layout integer[] not null, discipline text not null,
 ground text not null default '', created_at timestamptz not null default now()
);
create table claytrack_private.players (
 room uuid not null references claytrack_private.rooms(id) on delete cascade,
 id uuid not null, name text not null, secret uuid not null,
 scores jsonb not null, primary key(room,id)
);
alter table claytrack_private.rooms enable row level security;
alter table claytrack_private.players enable row level security;
revoke all on all tables in schema claytrack_private from public, anon, authenticated;

create function public.ct_read(p_room uuid) returns jsonb
language sql stable security definer set search_path = '' as $$
 select jsonb_build_object('id',r.id,'layout',r.layout,'discipline',r.discipline,
 'ground',r.ground,'date',r.created_at,'players',
 coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'scores',p.scores) order by p.id)
 from claytrack_private.players p where p.room=r.id),'[]'::jsonb))
 from claytrack_private.rooms r where r.id=p_room
$$;
create function public.ct_join(p_room uuid,p_player uuid,p_name text,p_secret uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare l integer[]; n integer; s jsonb; begin
 if p_player is null or p_secret is null or p_name is null or length(trim(p_name)) not between 1 and 40 then
 raise exception 'Invalid player'; end if;
 select layout into l from claytrack_private.rooms where id=p_room for update;
 if not found then raise exception 'Round not found'; end if;
 if exists(select 1 from claytrack_private.players where room=p_room and id=p_player and secret=p_secret) then
 return public.ct_read(p_room); end if;
 if (select count(*) from claytrack_private.players where room=p_room)>=12 then raise exception 'Round full'; end if;
 select jsonb_agg((select jsonb_agg('null'::jsonb) from generate_series(1,a.n))) into s
 from unnest(l) with ordinality as a(n,ord);
 insert into claytrack_private.players(room,id,name,secret,scores) values(p_room,p_player,trim(p_name),p_secret,s);
 return public.ct_read(p_room);
end $$;
create function public.ct_create(p_room uuid,p_layout integer[],p_discipline text,p_ground text,p_player uuid,p_name text,p_secret uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
begin
 if p_room is null or p_layout is null or cardinality(p_layout) not between 1 and 30
 or exists(select 1 from unnest(p_layout) n where n is null or n not between 1 and 50)
 or (select sum(n) from unnest(p_layout) n)>500 or p_discipline is null
 or length(p_discipline) not between 1 and 40 or p_ground is null or length(p_ground)>100 then
 raise exception 'Invalid round'; end if;
 insert into claytrack_private.rooms(id,layout,discipline,ground) values(p_room,p_layout,p_discipline,p_ground);
 return public.ct_join(p_room,p_player,p_name,p_secret);
end $$;
create function public.ct_score(p_room uuid,p_player uuid,p_secret uuid,p_scores jsonb) returns boolean
language plpgsql security definer set search_path = '' as $$
declare l integer[]; i integer; begin
 select r.layout into l from claytrack_private.rooms r join claytrack_private.players p on p.room=r.id
 where r.id=p_room and p.id=p_player and p.secret=p_secret;
 if not found then raise exception 'Invalid player'; end if;
 if p_scores is null or jsonb_typeof(p_scores)<>'array' or jsonb_array_length(p_scores)<>cardinality(l) then raise exception 'Invalid scores'; end if;
 for i in 1..cardinality(l) loop
 if jsonb_typeof(p_scores->(i-1))<>'array' or jsonb_array_length(p_scores->(i-1))<>l[i] then raise exception 'Invalid stand'; end if;
 if exists(select 1 from jsonb_array_elements(p_scores->(i-1)) v where v not in ('0'::jsonb,'1'::jsonb,'null'::jsonb)) then raise exception 'Invalid target'; end if;
 end loop;
 update claytrack_private.players set scores=p_scores where room=p_room and id=p_player and secret=p_secret;
 return found;
end $$;
revoke all on function public.ct_read(uuid) from public;
revoke all on function public.ct_join(uuid,uuid,text,uuid) from public;
revoke all on function public.ct_create(uuid,integer[],text,text,uuid,text,uuid) from public;
revoke all on function public.ct_score(uuid,uuid,uuid,jsonb) from public;
grant execute on function public.ct_read(uuid),public.ct_join(uuid,uuid,text,uuid),public.ct_create(uuid,integer[],text,text,uuid,text,uuid),public.ct_score(uuid,uuid,uuid,jsonb) to anon, authenticated;
