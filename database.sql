-- ============================================================
-- TOPUP ROBUX STORE — SUPABASE / POSTGRESQL
-- Jalankan sekali melalui Supabase SQL Editor.
-- Sebelum dipakai: buat akun admin di Authentication > Users,
-- lalu set app_metadata.role = "admin" melalui server/admin API
-- (JANGAN pernah menaruh service_role key di HTML).
-- ============================================================

create extension if not exists pgcrypto;

-- Timestamp helper
create or replace function public.set_updated_at()
returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

-- Role admin diambil dari JWT app_metadata (tidak bisa diubah user biasa).
create or replace function public.is_store_admin()
returns boolean
language sql stable security definer
set search_path = public
as $$
  select coalesce((auth.jwt() -> 'app_metadata' ->> 'role') = 'admin', false);
$$;

-- Pengaturan global toko (satu baris dengan id=1).
create table if not exists public.store_settings (
  id integer primary key default 1 check (id = 1),
  store_name text not null default 'topuprobuxclarandini',
  logo_url text,
  whatsapp_number text,
  template text not null default 'lavender'
    check (template in ('lavender','pink','midnight','cream','custom')),
  primary_color text not null default '#65457f',
  secondary_color text not null default '#80609a',
  accent_color text not null default '#ed9bd0',
  background_color text not null default '#f5efff',
  hero_badge text not null default 'TOP UP ROBLOX',
  hero_title text not null default 'Top up Robux mulai Rp35.000',
  hero_description text not null default 'Cek username Roblox kamu, pilih paket, lalu selesaikan pembayaran lewat admin. Status pesanan bisa dilacak kapan saja.',
  fake_notifications_enabled boolean not null default false,
  fake_notification_text text not null default 'SIMULASI: Pengunjung sedang melihat paket Robux',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

insert into public.store_settings (id) values (1)
on conflict (id) do nothing;

-- Produk yang tampil di katalog.
create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  description text,
  category text not null default 'paket',
  price bigint not null check (price > 0),
  image_url text,
  active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Metode pembayaran: QRIS, e-wallet, transfer bank.
create table if not exists public.payment_methods (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  type text not null check (type in ('qris','e_wallet','bank')),
  account_number text,
  account_name text,
  instructions text,
  image_url text,
  active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

-- Pesanan: pelanggan boleh membuat order, tetapi tidak boleh membaca
-- semua order. Admin mengelola status dan melihat data pemesan.
create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  order_code text not null unique,
  product_id uuid references public.products(id) on delete set null,
  product_name text not null,
  roblox_username text not null check (char_length(roblox_username) between 3 and 40),
  whatsapp text not null check (char_length(whatsapp) between 8 and 20),
  payment_method_id uuid references public.payment_methods(id) on delete set null,
  payment_method_name text not null,
  total_amount bigint not null check (total_amount > 0),
  status text not null default 'pending'
    check (status in ('pending','waiting_payment','paid','processing','completed','cancelled','rejected')),
  payment_proof_url text,
  admin_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.order_events (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  status text not null,
  note text,
  created_at timestamptz not null default now()
);

create index if not exists products_active_sort_idx on public.products(active, sort_order);
create index if not exists payment_methods_active_sort_idx on public.payment_methods(active, sort_order);
create index if not exists orders_created_idx on public.orders(created_at desc);
create index if not exists orders_code_idx on public.orders(order_code);
create index if not exists order_events_order_idx on public.order_events(order_id, created_at);

drop trigger if exists store_settings_updated_at on public.store_settings;
create trigger store_settings_updated_at before update on public.store_settings
for each row execute function public.set_updated_at();

drop trigger if exists products_updated_at on public.products;
create trigger products_updated_at before update on public.products
for each row execute function public.set_updated_at();

drop trigger if exists payment_methods_updated_at on public.payment_methods;
create trigger payment_methods_updated_at before update on public.payment_methods
for each row execute function public.set_updated_at();

drop trigger if exists orders_updated_at on public.orders;
create trigger orders_updated_at before update on public.orders
for each row execute function public.set_updated_at();

-- Validasi harga dan status produk/metode saat pembeli membuat pesanan.
-- Mencegah browser mengirim nominal yang dimanipulasi.
create or replace function public.validate_new_store_order()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_product public.products%rowtype;
  v_payment public.payment_methods%rowtype;
begin
  select * into v_product from public.products where id = new.product_id and active = true;
  if not found then
    raise exception 'Produk tidak tersedia';
  end if;
  select * into v_payment from public.payment_methods where id = new.payment_method_id and active = true;
  if not found then
    raise exception 'Metode pembayaran tidak tersedia';
  end if;
  new.product_name := v_product.name;
  new.total_amount := v_product.price;
  new.payment_method_name := v_payment.name;
  new.status := 'pending';
  return new;
end;
$$;

drop trigger if exists validate_store_order_before_insert on public.orders;
create trigger validate_store_order_before_insert
before insert on public.orders
for each row execute function public.validate_new_store_order();

-- RLS
alter table public.store_settings enable row level security;
alter table public.products enable row level security;
alter table public.payment_methods enable row level security;
alter table public.orders enable row level security;
alter table public.order_events enable row level security;

-- Hapus policy bernama sama agar skrip aman dijalankan ulang.
drop policy if exists "public can read store settings" on public.store_settings;
drop policy if exists "admin manages store settings" on public.store_settings;
drop policy if exists "public can read active products" on public.products;
drop policy if exists "admin manages products" on public.products;
drop policy if exists "public can read active payment methods" on public.payment_methods;
drop policy if exists "admin manages payment methods" on public.payment_methods;
drop policy if exists "public can create orders" on public.orders;
drop policy if exists "admin manages orders" on public.orders;
drop policy if exists "admin manages order events" on public.order_events;

create policy "public can read store settings"
on public.store_settings for select to anon, authenticated
using (id = 1);

create policy "admin manages store settings"
on public.store_settings for all to authenticated
using (public.is_store_admin())
with check (public.is_store_admin());

create policy "public can read active products"
on public.products for select to anon, authenticated
using (active = true or public.is_store_admin());

create policy "admin manages products"
on public.products for all to authenticated
using (public.is_store_admin())
with check (public.is_store_admin());

create policy "public can read active payment methods"
on public.payment_methods for select to anon, authenticated
using (active = true or public.is_store_admin());

create policy "admin manages payment methods"
on public.payment_methods for all to authenticated
using (public.is_store_admin())
with check (public.is_store_admin());

-- Hanya insert untuk pembeli publik. Tidak ada policy publik untuk SELECT,
-- UPDATE, atau DELETE pesanan.
create policy "public can create orders"
on public.orders for insert to anon, authenticated
with check (
  status = 'pending'
  and total_amount > 0
  and char_length(roblox_username) between 3 and 40
  and char_length(whatsapp) between 8 and 20
);

create policy "admin manages orders"
on public.orders for all to authenticated
using (public.is_store_admin())
with check (public.is_store_admin());

create policy "admin manages order events"
on public.order_events for all to authenticated
using (public.is_store_admin())
with check (public.is_store_admin());

-- Storage: satu bucket untuk logo, gambar produk, dan gambar QRIS.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('store-media','store-media',true,5242880,array['image/png','image/jpeg','image/webp','image/gif'])
on conflict (id) do update set
  public = excluded.public,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

drop policy if exists "public can view store media" on storage.objects;
drop policy if exists "admin can upload store media" on storage.objects;
drop policy if exists "admin can update store media" on storage.objects;
drop policy if exists "admin can delete store media" on storage.objects;

create policy "public can view store media"
on storage.objects for select to anon, authenticated
using (bucket_id = 'store-media');

create policy "admin can upload store media"
on storage.objects for insert to authenticated
with check (bucket_id = 'store-media' and public.is_store_admin());

create policy "admin can update store media"
on storage.objects for update to authenticated
using (bucket_id = 'store-media' and public.is_store_admin())
with check (bucket_id = 'store-media' and public.is_store_admin());

create policy "admin can delete store media"
on storage.objects for delete to authenticated
using (bucket_id = 'store-media' and public.is_store_admin());

-- Hak dasar untuk role Supabase.
grant usage on schema public to anon, authenticated;
grant select on public.store_settings, public.products, public.payment_methods to anon, authenticated;
grant insert on public.orders to anon, authenticated;
grant select, insert, update, delete on public.store_settings, public.products, public.payment_methods, public.orders, public.order_events to authenticated;
grant usage, select on all sequences in schema public to anon, authenticated;

-- ============================================================
-- PENTING SETELAH SQL:
-- 1. Authentication > Users > Add user, buat email/password admin.
-- 2. Tetapkan custom app_metadata role=admin untuk user tersebut
--    menggunakan Supabase server-side Admin API / Edge Function:
--    updateUserById(USER_ID, { app_metadata: { role: 'admin' } })
--    Jangan gunakan user_metadata untuk role admin.
-- 3. Isi SUPABASE_URL dan SUPABASE_ANON_KEY di index.html dan admin.html.
-- 4. Jalankan di HTTPS saat live.
-- ============================================================
