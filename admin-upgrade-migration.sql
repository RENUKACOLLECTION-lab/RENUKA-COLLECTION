-- Renuka Collection admin upgrade migration
-- Non-destructive: creates new tables and corrects only the delivery_charges constraint.
-- Run in Supabase SQL Editor after reviewing. Do not rerun the entire starter schema to apply this upgrade.

create extension if not exists pgcrypto;

-- Fix older product schema variants that accidentally tied delivery_charges to weight_grams.
do $$
declare c record;
begin
  if to_regclass('public.products') is not null then
    for c in
      select conname
      from pg_constraint
      where conrelid = 'public.products'::regclass
        and contype = 'c'
        and pg_get_constraintdef(oid) ilike '%weight_grams%'
    loop
      execute format('alter table public.products drop constraint %I', c.conname);
    end loop;
    if not exists (
      select 1 from pg_constraint
      where conrelid = 'public.products'::regclass
        and conname = 'products_delivery_charges_nonnegative_check'
    ) then
      alter table public.products
        add constraint products_delivery_charges_nonnegative_check check (delivery_charges >= 0) not valid;
    end if;
  end if;
end $$;

-- Persistent order requests created before WhatsApp checkout opens.
create table if not exists public.store_orders (
  id text primary key,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  customer_name text not null check (char_length(customer_name) between 2 and 80),
  phone text not null check (char_length(phone) between 7 and 18),
  address text not null check (char_length(address) between 8 and 400),
  pincode text not null check (pincode ~ '^[0-9]{6}$'),
  note text not null default '',
  items jsonb not null check (jsonb_typeof(items) = 'array'),
  subtotal numeric(10,2) not null check (subtotal >= 0),
  coupon_code text,
  coupon_discount numeric(10,2) not null default 0 check (coupon_discount >= 0),
  discounted_subtotal numeric(10,2) not null check (discounted_subtotal >= 0),
  delivery_charges_total numeric(10,2) not null default 0 check (delivery_charges_total >= 0),
  grand_total numeric(10,2) not null check (grand_total >= 0),
  status text not null default 'Awaiting order confirmation'
    check (status in ('Awaiting order confirmation','Payment Pending','Paid','Dispatched','Delivered','Cancelled')),
  tracking_number text,
  carrier text,
  dispatch_date date
);
create index if not exists store_orders_created_at_idx on public.store_orders (created_at desc);
create index if not exists store_orders_phone_idx on public.store_orders (phone);
alter table public.store_orders enable row level security;
revoke all on public.store_orders from anon, authenticated;
grant all on public.store_orders to service_role;

-- Admin-managed quiz question bank. The correct answer is server-only and is never sent to customers.
create table if not exists public.quiz_questions (
  id uuid primary key default gen_random_uuid(),
  question text not null check (char_length(question) between 8 and 300),
  options jsonb not null check (jsonb_typeof(options) = 'array' and jsonb_array_length(options) = 4),
  correct_index smallint not null check (correct_index between 0 and 3),
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists quiz_questions_active_idx on public.quiz_questions (is_active, created_at);
alter table public.quiz_questions enable row level security;
revoke all on public.quiz_questions from anon, authenticated;
grant all on public.quiz_questions to service_role;

-- One stable question per India-calendar day, so the answer does not change mid-quiz.
create table if not exists public.quiz_daily_questions (
  quiz_date date primary key,
  question text not null,
  options jsonb not null check (jsonb_typeof(options) = 'array' and jsonb_array_length(options) = 4),
  correct_index smallint not null check (correct_index between 0 and 3),
  source_question_id uuid references public.quiz_questions(id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.quiz_daily_questions enable row level security;
revoke all on public.quiz_daily_questions from anon, authenticated;
grant all on public.quiz_daily_questions to service_role;

-- No public policies are intentionally added to private order or quiz tables.
-- Vercel endpoints authenticate admin users and use server-only service-role credentials.
