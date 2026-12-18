create extension if not exists pgcrypto;
create table if not exists public.profiles(id uuid primary key references auth.users(id) on delete cascade,role text not null check(role='admin'));
create table if not exists public.app_settings(id boolean primary key default true check(id),worker_pin_hash text not null);
insert into public.app_settings(id,worker_pin_hash) values(true,crypt('2468',gen_salt('bf'))) on conflict(id) do nothing;
-- Change worker PIN immediately:
-- update public.app_settings set worker_pin_hash=crypt('NEW_PIN',gen_salt('bf')) where id=true;
create table if not exists public.products(id uuid primary key default gen_random_uuid(),name text not null,barcode text unique,category text,sale_price numeric(12,2) not null default 0 check(sale_price>=0),purchase_price numeric(12,2) not null default 0 check(purchase_price>=0),min_stock numeric(12,3) not null default 0,created_at timestamptz default now());
create table if not exists public.stock_batches(id uuid primary key default gen_random_uuid(),product_id uuid not null references public.products(id) on delete cascade,quantity_initial numeric(12,3) not null check(quantity_initial>0),quantity_remaining numeric(12,3) not null check(quantity_remaining>=0 and quantity_remaining<=quantity_initial),expiry_date date,created_at timestamptz default now());
create table if not exists public.stock_movements(id uuid primary key default gen_random_uuid(),product_id uuid not null references public.products(id) on delete cascade,batch_id uuid references public.stock_batches(id),movement_type text not null check(movement_type in('in','waste')),quantity numeric(12,3) not null check(quantity>0),note text,actor text default 'admin',created_at timestamptz default now());
create or replace function public.is_admin() returns boolean language sql stable security definer set search_path=public as $$select exists(select 1 from profiles where id=auth.uid() and role='admin')$$;
alter table profiles enable row level security;alter table app_settings enable row level security;alter table products enable row level security;alter table stock_batches enable row level security;alter table stock_movements enable row level security;
create policy "profile self read" on profiles for select to authenticated using(id=auth.uid());
create policy "admin products" on products for all to authenticated using(is_admin()) with check(is_admin());
create policy "admin batches" on stock_batches for all to authenticated using(is_admin()) with check(is_admin());
create policy "admin movement read" on stock_movements for select to authenticated using(is_admin());
create policy "admin movement insert" on stock_movements for insert to authenticated with check(is_admin());
revoke all on app_settings from anon,authenticated;grant select,insert,update,delete on products,stock_batches to authenticated;grant select,insert on stock_movements to authenticated;grant select on profiles to authenticated;
create or replace function public.worker_products(p_pin text) returns jsonb language plpgsql security definer set search_path=public as $$
declare r jsonb;begin
if not exists(select 1 from app_settings where id=true and worker_pin_hash=crypt(p_pin,worker_pin_hash)) then raise exception 'Invalid worker code';end if;
select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'name',p.name,'barcode',p.barcode,'category',p.category,'sale_price',p.sale_price,'purchase_price',p.purchase_price,'min_stock',p.min_stock,'stock_total',coalesce(s.total,0),'nearest_expiry',s.nearest_expiry) order by p.name),'[]'::jsonb) into r from products p left join lateral(select sum(quantity_remaining) total,min(expiry_date) filter(where quantity_remaining>0) nearest_expiry from stock_batches where product_id=p.id)s on true;return r;end$$;
create or replace function public.worker_record_waste(p_pin text,p_product_id uuid,p_quantity numeric,p_reason text default 'تالف') returns void language plpgsql security definer set search_path=public as $$
declare b record;take numeric;leftq numeric:=p_quantity;total numeric;begin
if not exists(select 1 from app_settings where id=true and worker_pin_hash=crypt(p_pin,worker_pin_hash)) then raise exception 'Invalid worker code';end if;
if p_quantity<=0 then raise exception 'Quantity must be positive';end if;
select coalesce(sum(quantity_remaining),0) into total from stock_batches where product_id=p_product_id;if total<p_quantity then raise exception 'Not enough stock';end if;
for b in select * from stock_batches where product_id=p_product_id and quantity_remaining>0 order by expiry_date nulls last,created_at for update loop exit when leftq<=0;take:=least(leftq,b.quantity_remaining);update stock_batches set quantity_remaining=quantity_remaining-take where id=b.id;insert into stock_movements(product_id,batch_id,movement_type,quantity,note,actor) values(p_product_id,b.id,'waste',take,coalesce(p_reason,'تالف'),'worker');leftq:=leftq-take;end loop;end$$;
create or replace function public.admin_record_waste(p_batch_id uuid,p_quantity numeric,p_reason text default 'تالف') returns void language plpgsql security definer set search_path=public as $$
declare b stock_batches%rowtype;begin if not is_admin() then raise exception 'Not authorized';end if;select * into b from stock_batches where id=p_batch_id for update;if not found or p_quantity<=0 or b.quantity_remaining<p_quantity then raise exception 'Invalid quantity';end if;update stock_batches set quantity_remaining=quantity_remaining-p_quantity where id=p_batch_id;insert into stock_movements(product_id,batch_id,movement_type,quantity,note,actor) values(b.product_id,b.id,'waste',p_quantity,coalesce(p_reason,'تالف'),'admin');end$$;
grant execute on function worker_products(text) to anon,authenticated;grant execute on function worker_record_waste(text,uuid,numeric,text) to anon,authenticated;grant execute on function admin_record_waste(uuid,numeric,text) to authenticated;
-- After creating an Auth user, authorize it:
-- insert into profiles(id,role) values('AUTH-USER-UUID','admin');
