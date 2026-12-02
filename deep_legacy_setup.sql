-- Deep Legacy endgame systems for Shinen no Hasha
-- Apply once in Supabase SQL Editor. All currency/item mutations are server-side and transactional.

create table if not exists public.deep_legacy_state (
  owner_id uuid primary key references auth.users(id) on delete cascade,
  forge_levels jsonb not null default '{"weapon":0,"head":0,"body":0,"hands":0,"feet":0,"accessory":0}'::jsonb,
  relics jsonb not null default '{}'::jsonb,
  castle_level integer not null default 1 check (castle_level between 1 and 500),
  facilities jsonb not null default '{"training":0,"laboratory":0,"treasury":0,"abyss_gate":0,"arena":0}'::jsonb,
  abyss_best_floor integer not null default 0,
  abyss_shards bigint not null default 0,
  auction_earnings bigint not null default 0,
  auction_sales bigint not null default 0,
  auction_volume bigint not null default 0,
  updated_at timestamptz not null default now()
);

alter table public.deep_legacy_state add column if not exists auction_earnings bigint not null default 0;
alter table public.deep_legacy_state add column if not exists auction_sales bigint not null default 0;
alter table public.deep_legacy_state add column if not exists auction_volume bigint not null default 0;

create table if not exists public.deep_legacy_auctions (
  id bigint generated always as identity primary key,
  seller_id uuid not null references auth.users(id) on delete cascade,
  item jsonb not null,
  price bigint not null check (price > 0),
  status text not null default 'open' check (status in ('open','sold','cancelled','expired')),
  created_at timestamptz not null default now(),
  expires_at timestamptz not null default (now() + interval '7 days'),
  buyer_id uuid references auth.users(id)
);

create index if not exists deep_legacy_auctions_open_idx
  on public.deep_legacy_auctions(status, created_at desc) where status = 'open';

alter table public.deep_legacy_state enable row level security;
alter table public.deep_legacy_auctions enable row level security;

drop policy if exists deep_legacy_state_owner_read on public.deep_legacy_state;
create policy deep_legacy_state_owner_read on public.deep_legacy_state
  for select to authenticated using (owner_id = auth.uid());

drop policy if exists deep_legacy_auctions_public_read on public.deep_legacy_auctions;
create policy deep_legacy_auctions_public_read on public.deep_legacy_auctions
  for select to authenticated using (status = 'open');

create or replace function public.deep_legacy_get_state()
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare v_state public.deep_legacy_state;
begin
  if auth.uid() is null then raise exception 'ログインしてください'; end if;
  insert into public.deep_legacy_state(owner_id) values(auth.uid())
  on conflict(owner_id) do nothing;
  select * into v_state from public.deep_legacy_state where owner_id = auth.uid();
  return to_jsonb(v_state);
end $$;

create or replace function public.deep_legacy_forge(p_stat text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_char public.characters;
  v_state public.deep_legacy_state;
  v_level integer;
  v_cost numeric;
  v_key text;
  v_bonus numeric;
  v_stats jsonb;
begin
  if v_uid is null then raise exception 'ログインしてください'; end if;
  if p_stat not in ('weapon','head','body','hands','feet','accessory') then raise exception '強化対象が不正です'; end if;
  insert into public.deep_legacy_state(owner_id) values(v_uid) on conflict(owner_id) do nothing;
  select * into v_state from public.deep_legacy_state where owner_id=v_uid for update;
  v_level := coalesce((v_state.forge_levels->>p_stat)::integer,0);
  if v_level >= 5000 then raise exception 'この部位は最大強化段階です'; end if;
  v_cost := ceil(50000 * power(1.42::numeric, least(v_level,250)));
  select * into v_char from public.characters where owner_id=v_uid for update;
  if not found then raise exception 'キャラクターが見つかりません'; end if;
  if coalesce(v_char.gold,0) < v_cost then raise exception '所持金が足りません。必要額：% G',v_cost; end if;
  v_stats := coalesce(v_char.stats,'{}'::jsonb);
  v_key := case p_stat when 'weapon' then 'str' when 'head' then 'def' when 'body' then 'maxHp' when 'hands' then 'spd' when 'feet' then 'spd' else 'luck' end;
  v_bonus := case p_stat when 'weapon' then 5 when 'head' then 4 when 'body' then 60 when 'hands' then 2 when 'feet' then 2 else 1 end;
  v_stats := jsonb_set(v_stats, array[v_key], to_jsonb(coalesce((v_stats->>v_key)::numeric,0)+v_bonus), true);
  update public.characters set gold=gold-v_cost, stats=v_stats, updated_at=now() where owner_id=v_uid;
  update public.deep_legacy_state set forge_levels=jsonb_set(forge_levels,array[p_stat],to_jsonb(v_level+1),true),updated_at=now() where owner_id=v_uid returning * into v_state;
  return jsonb_build_object('state',to_jsonb(v_state),'gold',v_char.gold-v_cost,'stat',v_key,'bonus',v_bonus,'cost',v_cost);
end $$;

create or replace function public.deep_legacy_relic_draw()
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_char public.characters;
  v_state public.deep_legacy_state;
  v_cost bigint := 500000;
  v_roll numeric := random();
  v_id text;
  v_name text;
  v_stat text;
  v_bonus numeric;
  v_count integer;
  v_relics jsonb;
  v_stats jsonb;
begin
  if v_uid is null then raise exception 'ログインしてください'; end if;
  insert into public.deep_legacy_state(owner_id) values(v_uid) on conflict(owner_id) do nothing;
  select * into v_state from public.deep_legacy_state where owner_id=v_uid for update;
  select * into v_char from public.characters where owner_id=v_uid for update;
  if not found then raise exception 'キャラクターが見つかりません'; end if;
  if coalesce(v_char.gold,0)<v_cost then raise exception '秘宝発掘には500,000 G必要です'; end if;
  if v_roll < 0.002 then
    v_id:='void_crown';v_name:='虚空王の心核';v_stat:='str';v_bonus:=500;
  elsif v_roll < 0.025 then
    v_id:='dragon_heart';v_name:='暗黒竜の心臓';v_stat:='maxHp';v_bonus:=250;
  elsif v_roll < 0.09 then
    v_id:='demon_eye';v_name:='魔神の瞳';v_stat:='luck';v_bonus:=25;
  elsif v_roll < 0.24 then
    v_id:='void_crystal';v_name:='虚空の結晶';v_stat:='str';v_bonus:=80;
  elsif v_roll < 0.48 then
    v_id:='immortal_charm';v_name:='不滅の護符';v_stat:='def';v_bonus:=65;
  elsif v_roll < 0.72 then
    v_id:='time_hourglass';v_name:='時空の砂時計';v_stat:='spd';v_bonus:=30;
  else
    v_id:='lucky_grail';v_name:='幸運の聖杯';v_stat:='luck';v_bonus:=12;
  end if;
  v_relics:=coalesce(v_state.relics,'{}'::jsonb);
  v_count:=coalesce((v_relics->>v_id)::integer,0)+1;
  v_relics:=jsonb_set(v_relics,array[v_id],to_jsonb(v_count),true);
  v_stats:=coalesce(v_char.stats,'{}'::jsonb);
  v_stats:=jsonb_set(v_stats,array[v_stat],to_jsonb(coalesce((v_stats->>v_stat)::numeric,0)+v_bonus),true);
  update public.characters set gold=gold-v_cost,stats=v_stats,updated_at=now() where owner_id=v_uid;
  update public.deep_legacy_state set relics=v_relics,updated_at=now() where owner_id=v_uid returning * into v_state;
  return jsonb_build_object('state',to_jsonb(v_state),'gold',v_char.gold-v_cost,'relic',v_name,'relic_id',v_id,'count',v_count,'stat',v_stat,'bonus',v_bonus,'roll',v_roll);
end $$;

create or replace function public.deep_legacy_castle_upgrade(p_facility text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_uid uuid := auth.uid();
  v_char public.characters;
  v_state public.deep_legacy_state;
  v_level integer;
  v_cost numeric;
  v_stats jsonb;
  v_key text;
  v_bonus numeric;
begin
  if v_uid is null then raise exception 'ログインしてください'; end if;
  if p_facility not in ('training','laboratory','treasury','abyss_gate','arena') then raise exception '施設が不正です'; end if;
  insert into public.deep_legacy_state(owner_id) values(v_uid) on conflict(owner_id) do nothing;
  select * into v_state from public.deep_legacy_state where owner_id=v_uid for update;
  v_level:=coalesce((v_state.facilities->>p_facility)::integer,0);
  if v_level>=100 then raise exception '施設は最大レベルです'; end if;
  v_cost:=ceil(1000000*power(1.58::numeric,least(v_level,100)));
  select * into v_char from public.characters where owner_id=v_uid for update;
  if not found then raise exception 'キャラクターが見つかりません'; end if;
  if coalesce(v_char.gold,0)<v_cost then raise exception '必要な建設費が足りません：% G',v_cost; end if;
  v_key:=case p_facility when 'training' then 'str' when 'laboratory' then 'def' when 'treasury' then 'maxHp' when 'abyss_gate' then 'spd' else 'luck' end;
  v_bonus:=case p_facility when 'training' then 15 when 'laboratory' then 12 when 'treasury' then 150 when 'abyss_gate' then 6 else 4 end;
  v_stats:=coalesce(v_char.stats,'{}'::jsonb);
  v_stats:=jsonb_set(v_stats,array[v_key],to_jsonb(coalesce((v_stats->>v_key)::numeric,0)+v_bonus),true);
  update public.characters set gold=gold-v_cost,stats=v_stats,updated_at=now() where owner_id=v_uid;
  update public.deep_legacy_state set facilities=jsonb_set(facilities,array[p_facility],to_jsonb(v_level+1),true),castle_level=least(500,castle_level+1),updated_at=now() where owner_id=v_uid returning * into v_state;
  return jsonb_build_object('state',to_jsonb(v_state),'gold',v_char.gold-v_cost,'facility',p_facility,'level',v_level+1,'bonus',v_bonus,'cost',v_cost);
end $$;

create or replace function public.deep_legacy_abyss_attempt()
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_uid uuid:=auth.uid();
  v_char public.characters;
  v_state public.deep_legacy_state;
  v_floor integer;
  v_fee numeric;
  v_power numeric;
  v_enemy numeric;
  v_win boolean;
  v_gold bigint;
  v_shards integer;
begin
  if v_uid is null then raise exception 'ログインしてください'; end if;
  insert into public.deep_legacy_state(owner_id) values(v_uid) on conflict(owner_id) do nothing;
  select * into v_state from public.deep_legacy_state where owner_id=v_uid for update;
  select * into v_char from public.characters where owner_id=v_uid for update;
  if not found then raise exception 'キャラクターが見つかりません'; end if;
  v_floor:=v_state.abyss_best_floor+1;
  if v_floor>100000 then raise exception '現在の到達上限です'; end if;
  v_fee:=ceil(100000*power(1.16::numeric,least(v_floor/10,100)));
  if coalesce(v_char.gold,0)<v_fee then raise exception '異界への入場料が足りません：% G',v_fee; end if;
  v_power:=coalesce((v_char.stats->>'str')::numeric,0)*3
    +coalesce((v_char.stats->>'def')::numeric,0)*2
    +coalesce((v_char.stats->>'maxHp')::numeric,0)/20
    +coalesce(v_char.level,1)*12
    +coalesce((v_char.stats->>'luck')::numeric,0)*2;
  v_enemy:=v_floor::numeric*v_floor::numeric*90;
  if v_floor%100=0 then v_enemy:=v_enemy*8; elsif v_floor%10=0 then v_enemy:=v_enemy*2; end if;
  v_win:=v_power * (0.88::numeric+random()::numeric*0.24::numeric) >= v_enemy;
  v_gold:=v_char.gold::bigint-v_fee::bigint;
  if v_win then
    v_shards:=case when v_floor%100=0 then 10 when v_floor%10=0 then 3 else 1 end;
    update public.deep_legacy_state set abyss_best_floor=v_floor,abyss_shards=abyss_shards+v_shards,updated_at=now() where owner_id=v_uid returning * into v_state;
  else
    v_shards:=0;
  end if;
  update public.characters set gold=v_gold,updated_at=now() where owner_id=v_uid;
  return jsonb_build_object('won',v_win,'floor',v_floor,'best_floor',v_state.abyss_best_floor,'fee',v_fee,'gold',v_gold,'shards',v_shards,'enemy_power',v_enemy,'player_power',v_power);
end $$;

create or replace function public.deep_legacy_abyss_exchange(p_reward text)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $exchange$
declare
  v_uid uuid:=auth.uid();
  v_state public.deep_legacy_state;
  v_char public.characters;
  v_cost integer;
  v_item jsonb;
begin
  if v_uid is null then raise exception 'ログインしてください'; end if;
  if p_reward='crown' then
    v_cost:=100;
    v_item:=jsonb_build_object('slot','頭','name','異界王の冠','stats',jsonb_build_object('str',2500,'def',1800,'maxHp',12000,'luck',350),'rarity','XR','weight',1,'shop',false,'nonSale',true,'source','深淵の遺産');
  elsif p_reward='armor' then
    v_cost:=500;
    v_item:=jsonb_build_object('slot','身体','name','深淵王の黒鎧','stats',jsonb_build_object('def',9000,'maxHp',65000,'mp',5000),'rarity','XR','weight',1,'shop',false,'nonSale',true,'source','深淵の遺産');
  elsif p_reward='blade' then
    v_cost:=1000;
    v_item:=jsonb_build_object('slot','武器','name','虚無を断つ終焉剣','stats',jsonb_build_object('str',18000,'spd',1800),'rarity','XR','weight',1,'shop',false,'nonSale',true,'source','深淵の遺産');
  else
    raise exception '交換報酬が不正です';
  end if;
  select * into v_state from public.deep_legacy_state where owner_id=v_uid for update;
  if not found then raise exception '異界の記録がありません'; end if;
  if v_state.abyss_shards<v_cost then raise exception '異界の欠片が足りません。必要数：%',v_cost; end if;
  select * into v_char from public.characters where owner_id=v_uid for update;
  if not found then raise exception 'キャラクターが見つかりません'; end if;
  update public.deep_legacy_state set abyss_shards=abyss_shards-v_cost,updated_at=now() where owner_id=v_uid returning * into v_state;
  update public.characters set equipment=jsonb_set(coalesce(equipment,'{}'::jsonb),'{bag}',coalesce(equipment->'bag','[]'::jsonb)||jsonb_build_array(v_item),true),updated_at=now() where owner_id=v_uid;
  return jsonb_build_object('state',to_jsonb(v_state),'item',v_item,'cost',v_cost);
end $exchange$;

create or replace function public.deep_legacy_auction_list(p_item jsonb,p_price bigint)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_uid uuid:=auth.uid();
  v_char public.characters;
  v_bag jsonb;
  v_new_bag jsonb;
  v_id bigint;
begin
  if v_uid is null then raise exception 'ログインしてください'; end if;
  if p_price<1000 or p_price>9000000000000000 then raise exception '出品価格は1,000 G以上にしてください'; end if;
  if coalesce((p_item->>'nonSale')::boolean,false) then raise exception 'この装備は出品できません'; end if;
  select * into v_char from public.characters where owner_id=v_uid for update;
  if not found then raise exception 'キャラクターが見つかりません'; end if;
  v_bag:=coalesce(v_char.equipment->'bag','[]'::jsonb);
  if not exists(select 1 from jsonb_array_elements(v_bag) e where e=p_item) then raise exception '出品する装備がバッグにありません'; end if;
  select coalesce(jsonb_agg(value order by ordinality),'[]'::jsonb) into v_new_bag
    from jsonb_array_elements(v_bag) with ordinality
    where ordinality <> (select min(ordinality) from jsonb_array_elements(v_bag) with ordinality where value=p_item);
  update public.characters set equipment=jsonb_set(coalesce(equipment,'{}'::jsonb),'{bag}',coalesce(v_new_bag,'[]'::jsonb),true),updated_at=now() where owner_id=v_uid;
  insert into public.deep_legacy_auctions(seller_id,item,price) values(v_uid,p_item,p_price) returning id into v_id;
  return jsonb_build_object('listing_id',v_id,'price',p_price);
end $$;

create or replace function public.deep_legacy_auction_buy(p_listing_id bigint)
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $$
declare
  v_uid uuid:=auth.uid();
  v_listing public.deep_legacy_auctions;
  v_buyer public.characters;
  v_net bigint;
begin
  if v_uid is null then raise exception 'ログインしてください'; end if;
  select * into v_listing from public.deep_legacy_auctions where id=p_listing_id and status='open' and expires_at>now() for update;
  if not found then raise exception 'この出品は終了しています'; end if;
  if v_listing.seller_id=v_uid then raise exception '自分の出品は購入できません'; end if;
  select * into v_buyer from public.characters where owner_id=v_uid for update;
  if not found then raise exception '購入者キャラクターが見つかりません'; end if;
  if coalesce(v_buyer.gold,0)<v_listing.price then raise exception '所持金が足りません'; end if;
  v_net:=floor(v_listing.price*0.95);
  update public.characters set gold=gold-v_listing.price,
    equipment=jsonb_set(coalesce(equipment,'{}'::jsonb),'{bag}',coalesce(equipment->'bag','[]'::jsonb)||jsonb_build_array(v_listing.item),true),
    updated_at=now() where owner_id=v_uid;
  insert into public.deep_legacy_state(owner_id) values(v_listing.seller_id) on conflict(owner_id) do nothing;
  update public.deep_legacy_state set auction_earnings=auction_earnings+v_net,auction_sales=auction_sales+1,auction_volume=auction_volume+v_listing.price,updated_at=now() where owner_id=v_listing.seller_id;
  update public.deep_legacy_auctions set status='sold',buyer_id=v_uid where id=p_listing_id;
  return jsonb_build_object('listing_id',p_listing_id,'price',v_listing.price,'seller_received',v_net,'fee',v_listing.price-v_net,'item',v_listing.item);
end $$;

create or replace function public.deep_legacy_claim_auction_earnings()
returns jsonb language plpgsql security definer set search_path = public, pg_temp as $claim$
declare
  v_uid uuid:=auth.uid();
  v_state public.deep_legacy_state;
  v_char public.characters;
  v_amount bigint;
begin
  if v_uid is null then raise exception 'ログインしてください'; end if;
  select * into v_state from public.deep_legacy_state where owner_id=v_uid for update;
  if not found then raise exception '売上金はありません'; end if;
  v_amount:=v_state.auction_earnings;
  if v_amount<=0 then raise exception '受け取れる売上金はありません'; end if;
  select * into v_char from public.characters where owner_id=v_uid for update;
  if not found then raise exception 'キャラクターが見つかりません'; end if;
  update public.characters set gold=gold+v_amount,updated_at=now() where owner_id=v_uid;
  update public.deep_legacy_state set auction_earnings=0,updated_at=now() where owner_id=v_uid returning * into v_state;
  return jsonb_build_object('state',to_jsonb(v_state),'gold',v_char.gold+v_amount,'claimed',v_amount);
end $claim$;

create or replace function public.deep_legacy_rankings()
returns table(player_name text,castle_level integer,abyss_best_floor integer,forge_total integer,relic_total integer)
language sql stable security definer set search_path = public, pg_temp as $$
  select coalesce(p.player_name,'冒険者'),
    s.castle_level,s.abyss_best_floor,
    coalesce((select sum(value::text::integer) from jsonb_each(s.forge_levels)),0)::integer,
    coalesce((select sum(value::text::integer) from jsonb_each(s.relics)),0)::integer
  from public.deep_legacy_state s
  left join public.profiles p on p.id=s.owner_id
  order by s.abyss_best_floor desc,s.castle_level desc
  limit 100
$$;

create or replace function public.deep_legacy_auction_rankings()
returns table(player_name text,auction_sales bigint,auction_volume bigint)
language sql stable security definer set search_path = public, pg_temp as $sales$
  select coalesce(p.player_name,'冒険者'),s.auction_sales,s.auction_volume
  from public.deep_legacy_state s
  left join public.profiles p on p.id=s.owner_id
  order by s.auction_volume desc,s.auction_sales desc
  limit 100
$sales$;

grant execute on function public.deep_legacy_get_state() to authenticated;
grant execute on function public.deep_legacy_forge(text) to authenticated;
grant execute on function public.deep_legacy_relic_draw() to authenticated;
grant execute on function public.deep_legacy_castle_upgrade(text) to authenticated;
grant execute on function public.deep_legacy_abyss_attempt() to authenticated;
grant execute on function public.deep_legacy_abyss_exchange(text) to authenticated;
grant execute on function public.deep_legacy_auction_list(jsonb,bigint) to authenticated;
grant execute on function public.deep_legacy_auction_buy(bigint) to authenticated;
grant execute on function public.deep_legacy_claim_auction_earnings() to authenticated;
grant execute on function public.deep_legacy_rankings() to authenticated;
grant execute on function public.deep_legacy_auction_rankings() to authenticated;
grant select on public.deep_legacy_state,public.deep_legacy_auctions to authenticated;

-- All gameplay mutations are transactional and scoped to auth.uid().
