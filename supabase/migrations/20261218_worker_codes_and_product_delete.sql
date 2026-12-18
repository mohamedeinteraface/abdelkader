-- Makhzouni Pro: individual worker codes + safe permanent product deletion
create table if not exists public.worker_access_codes (
  id uuid primary key default gen_random_uuid(),
  label text not null,
  code_hash text not null,
  active boolean not null default true,
  created_at timestamptz not null default now()
);

alter table public.worker_access_codes enable row level security;
revoke all on public.worker_access_codes from anon, authenticated;

create or replace function public.admin_create_worker(p_label text, p_code text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare new_id uuid;
begin
  if not public.is_admin() then raise exception 'Not authorized'; end if;
  if length(trim(coalesce(p_label,''))) < 2 then raise exception 'Worker name is required'; end if;
  if length(coalesce(p_code,'')) < 4 or length(p_code) > 32 then raise exception 'Worker code must be 4 to 32 characters'; end if;
  if exists (select 1 from public.worker_access_codes where code_hash = crypt(p_code, code_hash)) then
    raise exception 'Worker code already exists';
  end if;
  insert into public.worker_access_codes(label, code_hash)
  values (trim(p_label), crypt(p_code, gen_salt('bf')))
  returning id into new_id;
  return new_id;
end;
$$;

create or replace function public.admin_list_workers()
returns table(id uuid, label text, active boolean, created_at timestamptz)
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then raise exception 'Not authorized'; end if;
  return query select w.id, w.label, w.active, w.created_at
  from public.worker_access_codes w order by w.created_at desc;
end;
$$;

create or replace function public.admin_set_worker_active(p_worker_id uuid, p_active boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then raise exception 'Not authorized'; end if;
  update public.worker_access_codes set active = p_active where id = p_worker_id;
  if not found then raise exception 'Worker not found'; end if;
end;
$$;

create or replace function public.admin_delete_worker(p_worker_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then raise exception 'Not authorized'; end if;
  delete from public.worker_access_codes where id = p_worker_id;
  if not found then raise exception 'Worker not found'; end if;
end;
$$;

create or replace function public.worker_products_by_code(p_code text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare r jsonb;
begin
  if not exists (
    select 1 from public.worker_access_codes
    where active = true and code_hash = crypt(p_code, code_hash)
  ) then raise exception 'Invalid worker code'; end if;

  select coalesce(jsonb_agg(jsonb_build_object(
    'id', p.id, 'name', p.name, 'barcode', p.barcode, 'category', p.category,
    'sale_price', p.sale_price, 'purchase_price', p.purchase_price,
    'min_stock', p.min_stock, 'stock_total', coalesce(s.total, 0),
    'nearest_expiry', s.nearest_expiry
  ) order by p.name), '[]'::jsonb)
  into r
  from public.products p
  left join lateral (
    select sum(quantity_remaining) total,
      min(expiry_date) filter (where quantity_remaining > 0) nearest_expiry
    from public.stock_batches where product_id = p.id
  ) s on true;
  return r;
end;
$$;

create or replace function public.worker_record_waste_by_code(
  p_code text, p_product_id uuid, p_quantity numeric, p_reason text default 'تالف'
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare b record; take_qty numeric; left_qty numeric := p_quantity; total_qty numeric;
begin
  if not exists (
    select 1 from public.worker_access_codes
    where active = true and code_hash = crypt(p_code, code_hash)
  ) then raise exception 'Invalid worker code'; end if;
  if p_quantity is null or p_quantity <= 0 then raise exception 'Quantity must be positive'; end if;
  select coalesce(sum(quantity_remaining), 0) into total_qty
  from public.stock_batches where product_id = p_product_id;
  if total_qty < p_quantity then raise exception 'Not enough stock'; end if;

  for b in
    select * from public.stock_batches
    where product_id = p_product_id and quantity_remaining > 0
    order by expiry_date nulls last, created_at
    for update
  loop
    exit when left_qty <= 0;
    take_qty := least(left_qty, b.quantity_remaining);
    update public.stock_batches set quantity_remaining = quantity_remaining - take_qty where id = b.id;
    insert into public.stock_movements(product_id, batch_id, movement_type, quantity, note, actor)
    values (p_product_id, b.id, 'waste', take_qty, coalesce(p_reason, 'تالف'), 'worker');
    left_qty := left_qty - take_qty;
  end loop;
end;
$$;

-- Ensure movements are deleted with their batch during permanent product deletion.
do $$
declare c_name text;
begin
  select con.conname into c_name
  from pg_constraint con
  join pg_class rel on rel.oid = con.conrelid
  join pg_namespace n on n.oid = rel.relnamespace
  where n.nspname = 'public' and rel.relname = 'stock_movements'
    and con.contype = 'f'
    and pg_get_constraintdef(con.oid) like 'FOREIGN KEY (batch_id)%';
  if c_name is not null then
    execute format('alter table public.stock_movements drop constraint %I', c_name);
  end if;
end $$;

alter table public.stock_movements
  add constraint stock_movements_batch_id_fkey
  foreign key (batch_id) references public.stock_batches(id) on delete cascade;

create or replace function public.admin_delete_product(p_product_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.is_admin() then raise exception 'Not authorized'; end if;
  delete from public.products where id = p_product_id;
  if not found then raise exception 'Product not found'; end if;
end;
$$;

grant execute on function public.admin_create_worker(text, text) to authenticated;
grant execute on function public.admin_list_workers() to authenticated;
grant execute on function public.admin_set_worker_active(uuid, boolean) to authenticated;
grant execute on function public.admin_delete_worker(uuid) to authenticated;
grant execute on function public.admin_delete_product(uuid) to authenticated;
grant execute on function public.worker_products_by_code(text) to anon, authenticated;
grant execute on function public.worker_record_waste_by_code(text, uuid, numeric, text) to anon, authenticated;
