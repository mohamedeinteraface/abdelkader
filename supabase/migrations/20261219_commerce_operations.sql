-- Makhzouni: additive operations module. Apply once after the 20261218 migrations.
-- Does not drop or recreate existing tables or modify existing stock/product rows.
create extension if not exists pgcrypto;

create table if not exists public.customers (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  phone text,
  notes text,
  created_at timestamptz not null default now()
);

create table if not exists public.customer_debts (
  id uuid primary key default gen_random_uuid(),
  customer_id uuid not null references public.customers(id) on delete restrict,
  description text not null,
  amount numeric(12,2) not null check (amount > 0),
  paid_amount numeric(12,2) not null default 0 check (paid_amount >= 0 and paid_amount <= amount),
  debt_date timestamptz not null default now(),
  due_date date,
  note text,
  created_at timestamptz not null default now()
);

create table if not exists public.customer_debt_payments (
  id uuid primary key default gen_random_uuid(),
  debt_id uuid not null references public.customer_debts(id) on delete restrict,
  amount numeric(12,2) not null check (amount > 0),
  payment_method text not null default 'cash' check (payment_method in ('cash','card','other')),
  paid_at timestamptz not null default now(),
  note text,
  created_at timestamptz not null default now()
);

create table if not exists public.supplier_payments (
  id uuid primary key default gen_random_uuid(),
  supplier_id uuid not null references public.suppliers(id) on delete restrict,
  amount numeric(12,2) not null check (amount > 0),
  payment_method text not null default 'cash' check (payment_method in ('cash','card','other')),
  paid_at timestamptz not null default now(),
  note text,
  created_at timestamptz not null default now()
);

create table if not exists public.cash_closings (
  id uuid primary key default gen_random_uuid(),
  closing_date date not null unique,
  expected_cash numeric(12,2) not null default 0,
  actual_cash numeric(12,2) not null check (actual_cash >= 0),
  difference numeric(12,2) generated always as (actual_cash - expected_cash) stored,
  note text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.product_price_history (
  id uuid primary key default gen_random_uuid(),
  product_id uuid not null references public.products(id) on delete restrict,
  old_price numeric(12,2) not null,
  new_price numeric(12,2) not null,
  changed_by uuid default auth.uid(),
  changed_at timestamptz not null default now()
);

create table if not exists public.inventory_counts (
  id uuid primary key default gen_random_uuid(),
  count_date timestamptz not null default now(),
  note text,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists public.inventory_count_items (
  id uuid primary key default gen_random_uuid(),
  count_id uuid not null references public.inventory_counts(id) on delete cascade,
  product_id uuid not null references public.products(id) on delete restrict,
  expected_quantity numeric(12,3) not null default 0,
  counted_quantity numeric(12,3) not null check (counted_quantity >= 0),
  difference numeric(12,3) generated always as (counted_quantity - expected_quantity) stored,
  unique(count_id, product_id)
);

create table if not exists public.sales_returns (
  id uuid primary key default gen_random_uuid(),
  sale_id uuid not null references public.sales(id) on delete restrict,
  return_date timestamptz not null default now(),
  reason text,
  total_amount numeric(12,2) not null check (total_amount >= 0),
  total_cost numeric(12,2) not null default 0 check (total_cost >= 0),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.sales_returns add column if not exists total_cost numeric(12,2) not null default 0 check (total_cost >= 0);

create table if not exists public.sales_return_items (
  id uuid primary key default gen_random_uuid(),
  return_id uuid not null references public.sales_returns(id) on delete cascade,
  sale_item_id uuid not null references public.sale_items(id) on delete restrict,
  product_id uuid not null references public.products(id) on delete restrict,
  quantity numeric(12,3) not null check (quantity > 0),
  unit_sale_price numeric(12,2) not null default 0,
  unit_cost_price numeric(12,2) not null default 0
);
create index if not exists customer_debts_customer_idx on public.customer_debts(customer_id);
create index if not exists customer_debt_payments_debt_idx on public.customer_debt_payments(debt_id);
create index if not exists supplier_payments_supplier_idx on public.supplier_payments(supplier_id);
create index if not exists cash_closings_date_idx on public.cash_closings(closing_date);
create index if not exists product_price_history_product_idx on public.product_price_history(product_id,changed_at desc);
create index if not exists sales_returns_sale_idx on public.sales_returns(sale_id);


-- Record all price changes without overwriting history.
create or replace function public.capture_product_price_change()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.sale_price is distinct from old.sale_price then
    insert into public.product_price_history(product_id,old_price,new_price,changed_by)
    values(new.id,old.sale_price,new.sale_price,auth.uid());
  end if;
  return new;
end $$;
drop trigger if exists product_price_history_trigger on public.products;
create trigger product_price_history_trigger after update of sale_price on public.products
for each row execute function public.capture_product_price_change();

-- Admin-only RLS for new business records.
do $$ declare t text; begin
  foreach t in array array['customers','customer_debts','customer_debt_payments','supplier_payments','cash_closings','product_price_history','inventory_counts','inventory_count_items','sales_returns','sales_return_items'] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('drop policy if exists %I on public.%I',t||'_admin_all',t);
    execute format('create policy %I on public.%I for all to authenticated using (public.is_admin()) with check (public.is_admin())',t||'_admin_all',t);
  end loop;
end $$;
grant select,insert,update,delete on public.customers,public.customer_debts,public.customer_debt_payments,
  public.supplier_payments,public.cash_closings,public.inventory_counts,
  public.inventory_count_items,public.sales_returns,public.sales_return_items to authenticated;
grant select on public.product_price_history to authenticated;

-- Capture changes in the audit trail for the new tables that use UUID primary keys.
do $$ declare t text; begin
  foreach t in array array['customers','customer_debts','customer_debt_payments','supplier_payments','cash_transactions','cash_closings','product_price_history','inventory_counts','inventory_count_items','sales_returns','sales_return_items'] loop
    execute format('drop trigger if exists audit_%I on public.%I',t,t);
    execute format('create trigger audit_%I after insert or update or delete on public.%I for each row execute function public.capture_audit_log()',t,t);
  end loop;
end $$;

create or replace function public.admin_record_customer_debt_payment(p_debt_id uuid,p_amount numeric,p_payment_method text default 'cash',p_note text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare d public.customer_debts%rowtype; v_id uuid;
begin
  if not public.is_admin() then raise exception 'Not authorized'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'Amount must be positive'; end if;
  select * into d from public.customer_debts where id=p_debt_id for update;
  if not found or d.paid_amount + p_amount > d.amount then raise exception 'Payment exceeds remaining debt'; end if;
  insert into public.customer_debt_payments(debt_id,amount,payment_method,note) values(p_debt_id,p_amount,p_payment_method,p_note) returning id into v_id;
  update public.customer_debts set paid_amount=paid_amount+p_amount where id=p_debt_id;
  if p_payment_method='cash' then insert into public.cash_transactions(direction,category,amount,reference_id,note,created_by)
    values('in','customer_debt_payment',p_amount,v_id,p_note,auth.uid()); end if;
  return v_id;
end $$;
grant execute on function public.admin_record_customer_debt_payment(uuid,numeric,text,text) to authenticated;

create or replace function public.admin_adjust_inventory(p_product_id uuid,p_new_quantity numeric,p_unit_cost numeric default 0,p_note text default 'جرد وتصحيح المخزون')
returns void language plpgsql security definer set search_path = public as $$
declare v_current numeric; v_delta numeric; v_left numeric; v_take numeric; v_count_id uuid; b record;
begin
  if not public.is_admin() then raise exception 'Not authorized'; end if;
  if p_new_quantity is null or p_new_quantity < 0 or p_unit_cost is null or p_unit_cost < 0 then raise exception 'Invalid quantity or cost'; end if;
  perform 1 from public.products where id=p_product_id;
  if not found then raise exception 'Product not found'; end if;
  select coalesce(sum(quantity_remaining),0) into v_current from public.stock_batches where product_id=p_product_id;
  v_delta := p_new_quantity-v_current;
  insert into public.inventory_counts(count_date,note,created_by) values(now(),p_note,auth.uid()) returning id into v_count_id;
  insert into public.inventory_count_items(count_id,product_id,expected_quantity,counted_quantity) values(v_count_id,p_product_id,v_current,p_new_quantity);
  if v_delta > 0 then
    insert into public.stock_batches(product_id,quantity_initial,quantity_remaining,unit_purchase_price)
    values(p_product_id,v_delta,v_delta,p_unit_cost);
    insert into public.stock_movements(product_id,movement_type,quantity,note,actor)
    values(p_product_id,'adjustment',v_delta,p_note,'admin');
  elsif v_delta < 0 then
    v_left := abs(v_delta);
    for b in select * from public.stock_batches where product_id=p_product_id and quantity_remaining>0 order by created_at,id for update loop
      exit when v_left<=0;
      v_take := least(v_left,b.quantity_remaining);
      update public.stock_batches set quantity_remaining=quantity_remaining-v_take where id=b.id;
      insert into public.stock_movements(product_id,batch_id,movement_type,quantity,note,actor)
      values(p_product_id,b.id,'adjustment',v_take,p_note,'admin');
      v_left := v_left-v_take;
    end loop;
  end if;
end $$;
grant execute on function public.admin_adjust_inventory(uuid,numeric,numeric,text) to authenticated;

create or replace function public.admin_record_sales_return(p_sale_id uuid,p_items jsonb,p_reason text default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_return uuid; v_item jsonb; v_sale_item public.sale_items%rowtype; v_qty numeric; v_already numeric; v_total numeric:=0; v_total_cost numeric:=0; v_payment_method text;
begin
  if not public.is_admin() then raise exception 'Not authorized'; end if;
  if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 then raise exception 'Return items required'; end if;
  select payment_method into v_payment_method from public.sales where id=p_sale_id;
  if not found then raise exception 'Sale not found'; end if;
  for v_item in select * from jsonb_array_elements(p_items) loop
    select * into v_sale_item from public.sale_items where id=(v_item->>'sale_item_id')::uuid and sale_id=p_sale_id for update;
    if not found then raise exception 'Sale item not found'; end if;
    v_qty := (v_item->>'quantity')::numeric;
    if v_qty is null or v_qty<=0 then raise exception 'Invalid return quantity'; end if;
    select coalesce(sum(ri.quantity),0) into v_already from public.sales_return_items ri join public.sales_returns r on r.id=ri.return_id where ri.sale_item_id=v_sale_item.id;
    if v_already+v_qty>v_sale_item.quantity then raise exception 'Return quantity exceeds sold quantity'; end if;
    v_total := v_total + round(v_qty*v_sale_item.unit_sale_price,2);
    v_total_cost := v_total_cost + round(v_qty*v_sale_item.unit_cost_price,2);
  end loop;
  insert into public.sales_returns(sale_id,reason,total_amount,total_cost,created_by) values(p_sale_id,p_reason,v_total,v_total_cost,auth.uid()) returning id into v_return;
  for v_item in select * from jsonb_array_elements(p_items) loop
    select * into v_sale_item from public.sale_items where id=(v_item->>'sale_item_id')::uuid and sale_id=p_sale_id for update;
    v_qty := (v_item->>'quantity')::numeric;
    insert into public.sales_return_items(return_id,sale_item_id,product_id,quantity,unit_sale_price,unit_cost_price)
    values(v_return,v_sale_item.id,v_sale_item.product_id,v_qty,v_sale_item.unit_sale_price,v_sale_item.unit_cost_price);
    insert into public.stock_batches(product_id,quantity_initial,quantity_remaining,unit_purchase_price)
    values(v_sale_item.product_id,v_qty,v_qty,v_sale_item.unit_cost_price);
    insert into public.stock_movements(product_id,movement_type,quantity,note,actor)
    values(v_sale_item.product_id,'adjustment',v_qty,'إرجاع مبيعات رقم '||v_return::text,'admin');
  end loop;
  if v_payment_method='cash' then
    insert into public.cash_transactions(direction,category,amount,reference_id,note,created_by)
    values('out','sales_return',v_total,v_return,coalesce(p_reason,'إرجاع مبيعات'),auth.uid());
  end if;
  return v_return;
end $$;
grant execute on function public.admin_record_sales_return(uuid,jsonb,text) to authenticated;

create or replace view public.supplier_balances as
select s.id,s.name,s.phone,
  coalesce((select sum(b.quantity_initial*b.unit_purchase_price) from public.stock_batches b where b.supplier_id=s.id),0)::numeric(12,2) as purchases_total,
  coalesce((select sum(p.amount) from public.supplier_payments p where p.supplier_id=s.id),0)::numeric(12,2) as paid_total,
  (coalesce((select sum(b.quantity_initial*b.unit_purchase_price) from public.stock_batches b where b.supplier_id=s.id),0)-
   coalesce((select sum(p.amount) from public.supplier_payments p where p.supplier_id=s.id),0))::numeric(12,2) as balance
from public.suppliers s
where public.is_admin();
revoke all on public.supplier_balances from anon;
grant select on public.supplier_balances to authenticated;
