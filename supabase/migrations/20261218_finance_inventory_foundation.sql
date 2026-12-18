-- Makhzouni Pro: financial + sales foundation (safe additive migration)
-- Apply only after the existing schema and worker migration.
create extension if not exists pgcrypto;

-- Preserve the historical acquisition cost for every incoming stock batch.
alter table public.stock_batches
  add column if not exists unit_purchase_price numeric(12,2) not null default 0 check (unit_purchase_price >= 0),
  add column if not exists supplier_id uuid;

create table if not exists public.suppliers (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text,
  notes text,
  created_at timestamptz not null default now()
);
do $$ begin
  if not exists (select 1 from pg_constraint where conname='stock_batches_supplier_id_fkey') then
    alter table public.stock_batches add constraint stock_batches_supplier_id_fkey
      foreign key (supplier_id) references public.suppliers(id) on delete set null;
  end if;
end $$;

create table if not exists public.sales (
  id uuid primary key default gen_random_uuid(),
  sale_mode text not null check (sale_mode in ('itemized','daily_total')),
  sale_date timestamptz not null default now(),
  gross_total numeric(12,2) not null check (gross_total >= 0),
  cost_total numeric(12,2) not null default 0 check (cost_total >= 0),
  payment_method text not null default 'cash' check (payment_method in ('cash','card','other','mixed')),
  note text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.sale_items (
  id uuid primary key default gen_random_uuid(),
  sale_id uuid not null references public.sales(id) on delete restrict,
  product_id uuid not null references public.products(id) on delete restrict,
  quantity numeric(12,3) not null check (quantity > 0),
  unit_sale_price numeric(12,2) not null check (unit_sale_price >= 0),
  unit_cost_price numeric(12,2) not null default 0 check (unit_cost_price >= 0),
  line_total numeric(12,2) not null check (line_total >= 0),
  line_cost numeric(12,2) not null default 0 check (line_cost >= 0)
);

create table if not exists public.expenses (
  id uuid primary key default gen_random_uuid(),
  expense_date timestamptz not null default now(),
  category text not null,
  description text not null,
  amount numeric(12,2) not null check (amount > 0),
  payment_method text not null default 'cash' check (payment_method in ('cash','card','other')),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.cash_transactions (
  id uuid primary key default gen_random_uuid(),
  transaction_date timestamptz not null default now(),
  direction text not null check (direction in ('in','out')),
  category text not null,
  amount numeric(12,2) not null check (amount > 0),
  reference_id uuid,
  note text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.audit_logs (
  id bigint generated always as identity primary key,
  table_name text not null,
  record_id text,
  action text not null check (action in ('INSERT','UPDATE','DELETE')),
  old_data jsonb,
  new_data jsonb,
  actor_id uuid default auth.uid(),
  happened_at timestamptz not null default now()
);

-- Existing stock movements only allow in/waste. Add sale as a tracked movement.
alter table public.stock_movements drop constraint if exists stock_movements_movement_type_check;
alter table public.stock_movements add constraint stock_movements_movement_type_check
  check (movement_type in ('in','waste','sale','adjustment'));

create index if not exists sales_sale_date_idx on public.sales(sale_date);
create index if not exists expenses_expense_date_idx on public.expenses(expense_date);
create index if not exists sale_items_product_idx on public.sale_items(product_id);
create index if not exists cash_transactions_date_idx on public.cash_transactions(transaction_date);

-- Enable RLS and restrict all new financial data to authenticated administrators.
do $$ declare t text; begin
  foreach t in array array['suppliers','sales','sale_items','expenses','cash_transactions','audit_logs'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists %I on public.%I', t || '_admin_all', t);
    execute format('create policy %I on public.%I for all to authenticated using (public.is_admin()) with check (public.is_admin())', t || '_admin_all', t);
  end loop;
end $$;

grant select, insert, update, delete on public.suppliers, public.sales, public.sale_items,
  public.expenses, public.cash_transactions to authenticated;
grant select on public.audit_logs to authenticated;

-- Immutable audit trail for edits to core financial records.
create or replace function public.capture_audit_log()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    insert into public.audit_logs(table_name,record_id,action,new_data)
    values (tg_table_name, new.id::text, tg_op, to_jsonb(new)); return new;
  elsif tg_op = 'UPDATE' then
    insert into public.audit_logs(table_name,record_id,action,old_data,new_data)
    values (tg_table_name, new.id::text, tg_op, to_jsonb(old), to_jsonb(new)); return new;
  else
    insert into public.audit_logs(table_name,record_id,action,old_data)
    values (tg_table_name, old.id::text, tg_op, to_jsonb(old)); return old;
  end if;
end $$;

do $$ declare t text; begin
  foreach t in array array['products','stock_batches','sales','sale_items','expenses','suppliers'] loop
    execute format('drop trigger if exists audit_%I on public.%I', t, t);
    execute format('create trigger audit_%I after insert or update or delete on public.%I for each row execute function public.capture_audit_log()', t, t);
  end loop;
end $$;

-- Daily-total entry (mode B): records a revenue total without changing stock quantities.
create or replace function public.admin_record_daily_sales(
  p_amount numeric, p_sale_date date default current_date,
  p_payment_method text default 'cash', p_note text default null
) returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if not public.is_admin() then raise exception 'Not authorized'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'Amount must be positive'; end if;
  insert into public.sales(sale_mode,sale_date,gross_total,cost_total,payment_method,note,created_by)
  values ('daily_total', p_sale_date::timestamptz, p_amount, 0, p_payment_method, p_note, auth.uid())
  returning id into v_id;
  if p_payment_method = 'cash' then
    insert into public.cash_transactions(direction,category,amount,reference_id,note,created_by)
    values ('in','daily_sales',p_amount,v_id,p_note,auth.uid());
  end if;
  return v_id;
end $$;
grant execute on function public.admin_record_daily_sales(numeric,date,text,text) to authenticated;

-- Itemized sale (mode A): deducts stock FIFO and records actual batch cost atomically.
create or replace function public.admin_record_sale(
  p_items jsonb, p_payment_method text default 'cash', p_note text default null
) returns uuid language plpgsql security definer set search_path = public as $$
declare
  v_sale_id uuid; v_item jsonb; v_product_id uuid; v_qty numeric;
  v_price numeric; v_left numeric; v_take numeric; v_cost numeric;
  v_line_cost numeric; v_line_total numeric; v_total numeric := 0; v_total_cost numeric := 0;
  b record;
begin
  if not public.is_admin() then raise exception 'Not authorized'; end if;
  if jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then
    raise exception 'At least one sale item is required';
  end if;

  -- Validate and calculate all line totals before stock is changed.
  for v_item in select * from jsonb_array_elements(p_items) loop
    v_product_id := (v_item->>'product_id')::uuid;
    v_qty := (v_item->>'quantity')::numeric;
    v_price := (v_item->>'unit_sale_price')::numeric;
    if v_qty is null or v_qty <= 0 or v_price is null or v_price < 0 then
      raise exception 'Invalid item quantity or price';
    end if;
    if not exists(select 1 from public.products where id=v_product_id) then
      raise exception 'Product not found';
    end if;
    if (select coalesce(sum(quantity_remaining),0) from public.stock_batches where product_id=v_product_id) < v_qty then
      raise exception 'Insufficient stock for product %', v_product_id;
    end if;
    v_total := v_total + round(v_qty*v_price,2);
  end loop;

  insert into public.sales(sale_mode,gross_total,cost_total,payment_method,note,created_by)
  values ('itemized',v_total,0,p_payment_method,p_note,auth.uid()) returning id into v_sale_id;

  for v_item in select * from jsonb_array_elements(p_items) loop
    v_product_id := (v_item->>'product_id')::uuid;
    v_qty := (v_item->>'quantity')::numeric;
    v_price := (v_item->>'unit_sale_price')::numeric;
    v_left := v_qty; v_line_cost := 0;
    for b in select * from public.stock_batches
      where product_id=v_product_id and quantity_remaining>0
      order by created_at, id for update
    loop
      exit when v_left <= 0;
      v_take := least(v_left,b.quantity_remaining);
      v_cost := coalesce(b.unit_purchase_price,0);
      update public.stock_batches set quantity_remaining=quantity_remaining-v_take where id=b.id;
      insert into public.stock_movements(product_id,batch_id,movement_type,quantity,note,actor)
      values(v_product_id,b.id,'sale',v_take,'بيع رقم '||v_sale_id::text,'admin');
      v_line_cost := v_line_cost + v_take*v_cost;
      v_left := v_left-v_take;
    end loop;
    v_line_total := round(v_qty*v_price,2);
    insert into public.sale_items(sale_id,product_id,quantity,unit_sale_price,unit_cost_price,line_total,line_cost)
    values(v_sale_id,v_product_id,v_qty,v_price,case when v_qty=0 then 0 else v_line_cost/v_qty end,v_line_total,round(v_line_cost,2));
    v_total_cost := v_total_cost + v_line_cost;
  end loop;

  update public.sales set cost_total=round(v_total_cost,2) where id=v_sale_id;
  if p_payment_method = 'cash' then
    insert into public.cash_transactions(direction,category,amount,reference_id,note,created_by)
    values ('in','itemized_sale',v_total,v_sale_id,p_note,auth.uid());
  end if;
  return v_sale_id;
end $$;
grant execute on function public.admin_record_sale(jsonb,text,text) to authenticated;

-- Correct a purchase batch cost without losing the old value: UPDATE is audited.
create or replace function public.admin_update_batch_cost(p_batch_id uuid,p_new_cost numeric)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'Not authorized'; end if;
  if p_new_cost is null or p_new_cost < 0 then raise exception 'Invalid purchase price'; end if;
  update public.stock_batches set unit_purchase_price=p_new_cost where id=p_batch_id;
  if not found then raise exception 'Batch not found'; end if;
end $$;
grant execute on function public.admin_update_batch_cost(uuid,numeric) to authenticated;

-- Reporting view: current stock valuation at remaining batch acquisition costs.
create or replace view public.inventory_valuation as
select p.id as product_id, p.name,
       coalesce(sum(b.quantity_remaining),0)::numeric(12,3) as quantity_remaining,
       coalesce(sum(b.quantity_remaining*b.unit_purchase_price),0)::numeric(12,2) as cost_value,
       coalesce(sum(b.quantity_remaining*p.sale_price),0)::numeric(12,2) as potential_sale_value
from public.products p left join public.stock_batches b on b.product_id=p.id
group by p.id,p.name;
revoke all on public.inventory_valuation from anon;
grant select on public.inventory_valuation to authenticated;
