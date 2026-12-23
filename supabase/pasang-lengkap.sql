-- =============================================================
--  PASANG LENGKAP — toko BARU, sekali tempel
--
--  DIBUAT OTOMATIS dari setup.sql + seed-demo.sql (npm run gen:sql).
--  Jangan diedit langsung.
--
--  1. Buat proyek Supabase.
--  2. Authentication → Users → Add user (email + password; centang
--     "Auto Confirm User"). Cukup SATU user.
--  3. SQL Editor → tempel seluruh file ini → Run.
--     User tadi otomatis menjadi admin.
--
--  Isinya: struktur database, data contoh (produk, harga, varian,
--  filter, pengaturan toko contoh), dan akun admin.
--
--  Toko yang sudah berjalan: JANGAN pakai file ini, cukup setup.sql.
-- =============================================================

-- Pengaman: toko yang sudah punya admin dan produk tidak boleh
-- kemasukan data contoh. Seluruh file dibatalkan.
do $$
begin
  if to_regclass('public.admins') is not null
     and to_regclass('public.products') is not null then
    if exists (select 1 from public.admins)
       and exists (select 1 from public.products) then
      raise exception 'Toko ini sudah dipakai. Untuk memperbarui database, jalankan setup.sql, bukan pasang-lengkap.sql.';
    end if;
  end if;
end $$;

-- =============================================================
--  SETUP SUPABASE — SATU FILE UNTUK SEMUANYA
--  CMS Toko Kacamata Online
--
--  Cara pakai (toko baru ATAU pembaruan toko lama):
--    Supabase Dashboard → SQL Editor → New query → tempel isi
--    file ini → Run. Selesai.
--
--  Aman dijalankan BERULANG KALI, kapan pun:
--    · Database kosong  → semuanya dibuat dari nol.
--    · Database lama    → hanya menambah yang kurang. Data
--                         (produk, kategori, pengaturan, halaman,
--                         foto) TIDAK disentuh.
--  Setiap pembaruan aplikasi yang butuh perubahan database akan
--  ditambahkan ke file ini; cukup jalankan lagi.
--
--  Isinya (menggabungkan v1–v5 yang dulu terpisah):
--    1  pencatat versi          7  varian produk
--    2  admin + is_admin()      8  halaman depan (terbit + draft)
--    3  kategori               8b  pengaturan SEO & bisnis lokal
--                              8c  SEO per halaman statis
--                              8d  pengalihan alamat (redirect 301)
--    4  produk                  9  trigger updated_at
--    5  atribut filter         10  Row Level Security (RLS)
--    6  pengaturan toko        11  penyimpanan foto
--                              12  pencatatan versi + ringkasan
--
--  TIDAK ada data toko siapa pun di file ini. Pengaturan toko
--  (nama, WhatsApp, alamat) diisi dari Admin → Pengaturan.
--  Data contoh ada di file terpisah: seed-demo.sql (opsional).
--
--  Langkah setelah file ini dijalankan, KHUSUS toko baru:
--    1. Authentication → Users → Add user (email + password;
--       centang "Auto Confirm User").
--    2. Daftarkan akun itu sebagai admin — lihat bagian 13 di
--       bawah. Tanpa ini login berhasil, tapi semua data ditolak.
--    3. Authentication → Sign In / Providers → matikan
--       "Allow new users to sign up".
-- =============================================================

create extension if not exists "pgcrypto";

-- -------------------------------------------------------------
-- 1. Pencatat versi skema
--    Menandai perubahan mana yang sudah ada di proyek ini.
-- -------------------------------------------------------------
create table if not exists public.schema_versions (
  version    text primary key,
  applied_at timestamptz not null default now(),
  note       text
);

-- -------------------------------------------------------------
-- 2. Daftar admin
--    Hanya user yang terdaftar di sini yang boleh menulis ke
--    produk / kategori / atribut / pengaturan / halaman.
-- -------------------------------------------------------------
create table if not exists public.admins (
  id         uuid primary key default gen_random_uuid(),
  user_id    uuid not null unique references auth.users (id) on delete cascade,
  email      text not null,
  full_name  text,
  created_at timestamptz not null default now()
);

-- Dipakai di semua policy RLS di bawah. `security definer` supaya
-- pengecekan tidak ikut terkena RLS tabel admins itu sendiri —
-- kalau tidak, policy-nya akan rekursif.
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.admins where user_id = auth.uid()
  );
$$;

-- -------------------------------------------------------------
-- 3. Kategori
-- -------------------------------------------------------------
create table if not exists public.categories (
  id          uuid primary key default gen_random_uuid(),
  slug        text not null unique,
  name        text not null,
  description text,
  image_url   text,
  sort_order  integer not null default 0,
  is_active   boolean not null default true,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

create index if not exists categories_active_sort_idx
  on public.categories (is_active, sort_order);

-- -------------------------------------------------------------
-- 4. Produk
-- -------------------------------------------------------------
create table if not exists public.products (
  id               uuid primary key default gen_random_uuid(),
  slug             text not null unique,
  name             text not null,
  brand            text,
  description      text,
  -- Harga disimpan sebagai rupiah penuh (bukan sen). Untuk produk
  -- BERVARIAN diisi harga termurah oleh aplikasi (lihat bagian 7).
  price            integer not null check (price >= 0),
  compare_at_price integer check (compare_at_price >= 0),
  stock            integer not null default 0 check (stock >= 0),
  images           text[] not null default '{}',
  category_id      uuid references public.categories (id) on delete set null,
  is_active        boolean not null default true,
  is_featured      boolean not null default false,
  -- Lebar satu lensa dalam mm, untuk filter ukuran; null untuk non-frame
  lens_width_mm    integer check (lens_width_mm is null or (lens_width_mm between 30 and 80)),
  specs            jsonb not null default '{}'::jsonb,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  -- Harga coret harus lebih besar dari harga jual bila diisi
  constraint products_compare_price_check
    check (compare_at_price is null or compare_at_price > price)
);

-- Untuk database yang dulu dibuat dari v1 (kolom ini belum ada)
alter table public.products
  add column if not exists lens_width_mm integer
    check (lens_width_mm is null or (lens_width_mm between 30 and 80));

-- SEO per produk dan per kategori (v8). Kosong = judul dan deskripsi
-- dibuat otomatis dari nama dan deskripsi produk/kategori.
alter table public.products
  add column if not exists seo_title text
    check (seo_title is null or char_length(seo_title) <= 70);
alter table public.products
  add column if not exists seo_description text
    check (seo_description is null or char_length(seo_description) <= 200);
alter table public.categories
  add column if not exists seo_title text
    check (seo_title is null or char_length(seo_title) <= 70);
alter table public.categories
  add column if not exists seo_description text
    check (seo_description is null or char_length(seo_description) <= 200);

-- Teks alternatif foto (v9): peta { "url foto": "teks" }. Foto tanpa teks
-- memakai nama produk. Peta, bukan daftar paralel, supaya mengurutkan ulang
-- foto tidak menggeser teksnya.
alter table public.products
  add column if not exists image_alts jsonb not null default '{}'::jsonb
    check (
      jsonb_typeof(image_alts) = 'object'
      and octet_length(image_alts::text) <= 20000
    );

create index if not exists products_active_created_idx
  on public.products (is_active, created_at desc);

create index if not exists products_category_idx
  on public.products (category_id);

create index if not exists products_featured_idx
  on public.products (is_featured) where is_featured;

create index if not exists products_lens_width_idx
  on public.products (lens_width_mm);

-- Merek tetap teks biasa; form admin memberi saran dari merek yang
-- sudah ada supaya ejaannya konsisten.
create index if not exists products_brand_idx
  on public.products (brand);

-- -------------------------------------------------------------
-- 5. Atribut produk (untuk filter katalog)
--    Admin MEMILIH dari daftar, bukan mengetik bebas, supaya
--    "Asetat", "asetat", dan "Acetate" tidak jadi tiga filter.
-- -------------------------------------------------------------
create table if not exists public.product_attributes (
  id         uuid primary key default gen_random_uuid(),
  type       text not null check (type in ('bentuk', 'material', 'warna')),
  slug       text not null,
  name       text not null,
  -- Untuk warna: kode hex agar tampil sebagai bulatan warna
  swatch_hex text,
  sort_order integer not null default 0,
  is_active  boolean not null default true,
  created_at timestamptz not null default now(),
  unique (type, slug)
);

-- Gambar/ikon unggahan admin (opsional); menggantikan ikon bentuk bawaan
alter table public.product_attributes
  add column if not exists image_url text;

create index if not exists product_attributes_type_idx
  on public.product_attributes (type, sort_order);

-- Many-to-many: satu frame boleh punya beberapa material dan warna
create table if not exists public.product_attribute_links (
  product_id   uuid not null references public.products (id) on delete cascade,
  attribute_id uuid not null references public.product_attributes (id) on delete cascade,
  primary key (product_id, attribute_id)
);

create index if not exists product_attribute_links_attr_idx
  on public.product_attribute_links (attribute_id);

-- -------------------------------------------------------------
-- 6. Pengaturan toko (baris tunggal)
--    Baris pertama dibuat dari Admin → Pengaturan. Selama belum
--    ada, aplikasi memakai nilai bawaan dari konfigurasinya.
-- -------------------------------------------------------------
create table if not exists public.store_settings (
  id              uuid primary key default gen_random_uuid(),
  store_name      text not null default 'Toko Saya',
  whatsapp_number text not null default '',
  address         text,
  email           text,
  instagram_url   text,
  open_hours      text,
  announcement    text,
  updated_at      timestamptz not null default now()
);

-- Tema warna (v10): id tema + penyesuaian per slot, mis.
-- {"primary": "#1e4f9c"}. Daftar tema ada di aplikasi (src/lib/themes.ts),
-- jadi menambah tema tidak perlu SQL. Kosong = tema bawaan (jade).
alter table public.store_settings
  add column if not exists theme text
    check (theme is null or char_length(theme) <= 30);
alter table public.store_settings
  add column if not exists theme_colors jsonb not null default '{}'::jsonb
    check (
      jsonb_typeof(theme_colors) = 'object'
      and octet_length(theme_colors::text) <= 2000
    );

-- Tata letak (v11): id tata letak halaman depan, mis. "klasik". Daftarnya ada
-- di aplikasi (src/lib/layouts.ts). Kosong = tata letak bawaan (klasik).
alter table public.store_settings
  add column if not exists layout text
    check (layout is null or char_length(layout) <= 30);

-- Index unik pada ekspresi konstan → tabel ini tak pernah punya
-- lebih dari satu baris.
create unique index if not exists store_settings_singleton_idx
  on public.store_settings ((true));

-- -------------------------------------------------------------
-- 7. Varian produk
--    Satu produk bisa punya beberapa pilihan dengan harga dan
--    stok sendiri, mis. ukuran lensa. Produk tanpa varian memakai
--    harga dan stoknya sendiri.
-- -------------------------------------------------------------
create table if not exists public.product_variants (
  id               uuid primary key default gen_random_uuid(),
  product_id       uuid not null references public.products (id) on delete cascade,
  label            text not null,
  price            integer not null check (price >= 0),
  compare_at_price integer check (compare_at_price >= 0),
  stock            integer not null default 0 check (stock >= 0),
  sort_order       integer not null default 0,
  created_at       timestamptz not null default now(),

  constraint product_variants_compare_price_check
    check (compare_at_price is null or compare_at_price > price),
  -- Dua varian berlabel sama pada satu produk tidak diperbolehkan
  constraint product_variants_label_unique unique (product_id, label)
);

create index if not exists product_variants_product_idx
  on public.product_variants (product_id, sort_order);

-- -------------------------------------------------------------
-- 8. Halaman depan (editor blok di Admin → Halaman Depan)
--    Dua tabel sengaja dipisah: RLS bekerja per baris, bukan per
--    kolom, jadi draft tidak boleh ditaruh di tabel yang dibaca
--    publik.
--      site_pages        → yang TERBIT. Dibaca publik.
--      site_page_drafts  → draft yang sedang diedit. Hanya admin.
--    Selama belum ada baris terbit, halaman depan memakai susunan
--    bawaan dari kode.
-- -------------------------------------------------------------
create table if not exists public.site_pages (
  slug         text primary key,
  blocks       jsonb not null default '[]'::jsonb,
  published_at timestamptz not null default now(),
  updated_at   timestamptz not null default now(),

  constraint site_pages_slug_check   check (slug ~ '^[a-z0-9-]{1,40}$'),
  constraint site_pages_blocks_array check (jsonb_typeof(blocks) = 'array'),
  -- Batas ukuran agar satu baris tidak membengkak
  constraint site_pages_blocks_size  check (octet_length(blocks::text) <= 300000)
);

create table if not exists public.site_page_drafts (
  slug       text primary key,
  blocks     jsonb not null default '[]'::jsonb,
  updated_at timestamptz not null default now(),

  constraint site_page_drafts_slug_check   check (slug ~ '^[a-z0-9-]{1,40}$'),
  constraint site_page_drafts_blocks_array check (jsonb_typeof(blocks) = 'array'),
  constraint site_page_drafts_blocks_size  check (octet_length(blocks::text) <= 300000)
);

-- -------------------------------------------------------------
-- 8b. Pengaturan SEO dan bisnis lokal (baris tunggal)
--     Diisi dari Admin → SEO & Toko. Semua kolom boleh kosong; selama
--     kosong, aplikasi memakai nilai bawaannya. Isinya memang tampil
--     publik di halaman (judul, data terstruktur, kode pelacakan),
--     sehingga boleh dibaca siapa saja.
--       · Identitas: alamat situs, kota, provinsi, tagline, deskripsi,
--         gambar sosial, logo. Kota dan nama toko dipakai mengganti
--         penanda {kota} dan {toko} di seluruh teks halaman.
--       · Bisnis lokal: telepon, alamat, koordinat, jam buka — untuk
--         data terstruktur Google (LocalBusiness).
--       · Verifikasi dan pelacakan: Search Console, Bing, GA4, Meta Pixel.
--       · noindex_site: mematikan pengindeksan seluruh situs (untuk
--         situs yang belum siap tayang).
-- -------------------------------------------------------------
create table if not exists public.seo_settings (
  id                  uuid primary key default gen_random_uuid(),
  site_url            text,
  city                text,
  region              text,
  tagline             text,
  default_description text,
  default_og_image    text,
  logo_url            text,
  phone               text,
  street_address      text,
  postal_code         text,
  latitude            double precision,
  longitude           double precision,
  open_days           text[] not null default '{}',
  opens               text,
  closes              text,
  price_range         text,
  same_as             text[] not null default '{}',
  google_verification text,
  bing_verification   text,
  ga4_id              text,
  meta_pixel_id       text,
  noindex_site        boolean not null default false,
  updated_at          timestamptz not null default now(),

  -- Hanya asal (origin) situs, tanpa path: https://toko.com
  constraint seo_settings_site_url_check
    check (site_url is null or site_url ~ '^https?://[^\s/]+$'),
  constraint seo_settings_latitude_check
    check (latitude is null or latitude between -90 and 90),
  constraint seo_settings_longitude_check
    check (longitude is null or longitude between -180 and 180),
  -- Koordinat harus berpasangan
  constraint seo_settings_geo_pair_check
    check ((latitude is null) = (longitude is null)),
  constraint seo_settings_price_range_check
    check (price_range is null or price_range in ('$', '$$', '$$$')),
  constraint seo_settings_open_days_check
    check (open_days <@ array['Mo','Tu','We','Th','Fr','Sa','Su']::text[])
);

-- Tabel ini tidak pernah punya lebih dari satu baris
create unique index if not exists seo_settings_singleton_idx
  on public.seo_settings ((true));

-- -------------------------------------------------------------
-- 8c. SEO halaman statis (beranda, semua produk, tentang, cara pesan)
--     Satu baris per halaman, dibuat dari Admin → SEO & Toko → Halaman.
--     Tanpa baris = judul dan deskripsi bawaan aplikasi. Isinya tampil
--     publik di <head> halaman, jadi boleh dibaca siapa saja.
-- -------------------------------------------------------------
create table if not exists public.seo_pages (
  slug            text primary key
    check (slug in ('beranda', 'produk', 'tentang', 'cara-pesan')),
  seo_title       text check (seo_title is null or char_length(seo_title) <= 70),
  seo_description text check (seo_description is null or char_length(seo_description) <= 200),
  og_image        text,
  noindex         boolean not null default false,
  updated_at      timestamptz not null default now()
);

-- -------------------------------------------------------------
-- 8d. Pengalihan alamat (redirect permanen)
--     Alamat lama → alamat baru. Dipakai saat slug produk/kategori
--     diganti (dibuat otomatis oleh aplikasi) atau diisi manual dari
--     Admin → SEO & Toko → Redirect. Hanya dibaca saat sebuah alamat
--     tidak ditemukan. Isinya hanya pemetaan alamat, jadi boleh dibaca
--     siapa saja.
-- -------------------------------------------------------------
create table if not exists public.seo_redirects (
  id         uuid primary key default gen_random_uuid(),
  from_path  text not null unique,
  to_path    text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  -- Alamat situs sendiri: diawali satu "/", tanpa query/fragmen/spasi
  constraint seo_redirects_from_check
    check (from_path ~ '^/[^/?#[:space:]][^?#[:space:]]{0,198}$'),
  constraint seo_redirects_to_check
    check (
      to_path ~ '^/([^/[:space:]#][^[:space:]#]*)?$'
      and char_length(to_path) <= 300
    ),
  constraint seo_redirects_not_self check (from_path <> to_path)
);

-- -------------------------------------------------------------
-- 9. Trigger updated_at
-- -------------------------------------------------------------
create or replace function public.touch_updated_at()
returns trigger
language plpgsql
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

drop trigger if exists categories_touch on public.categories;
create trigger categories_touch before update on public.categories
  for each row execute function public.touch_updated_at();

drop trigger if exists products_touch on public.products;
create trigger products_touch before update on public.products
  for each row execute function public.touch_updated_at();

drop trigger if exists store_settings_touch on public.store_settings;
create trigger store_settings_touch before update on public.store_settings
  for each row execute function public.touch_updated_at();

drop trigger if exists site_pages_touch on public.site_pages;
create trigger site_pages_touch before update on public.site_pages
  for each row execute function public.touch_updated_at();

drop trigger if exists site_page_drafts_touch on public.site_page_drafts;
create trigger site_page_drafts_touch before update on public.site_page_drafts
  for each row execute function public.touch_updated_at();

drop trigger if exists seo_redirects_touch on public.seo_redirects;
create trigger seo_redirects_touch before update on public.seo_redirects
  for each row execute function public.touch_updated_at();

drop trigger if exists seo_pages_touch on public.seo_pages;
create trigger seo_pages_touch before update on public.seo_pages
  for each row execute function public.touch_updated_at();

drop trigger if exists seo_settings_touch on public.seo_settings;
create trigger seo_settings_touch before update on public.seo_settings
  for each row execute function public.touch_updated_at();

-- -------------------------------------------------------------
-- 10. Row Level Security
--     Aturan dasar:
--       · Publik → hanya MEMBACA baris yang aktif/terbit
--       · Admin  → baca dan tulis semuanya
--     "Admin" ditentukan oleh public.is_admin().
-- -------------------------------------------------------------
alter table public.schema_versions         enable row level security;
alter table public.admins                  enable row level security;
alter table public.categories              enable row level security;
alter table public.products                enable row level security;
alter table public.product_attributes      enable row level security;
alter table public.product_attribute_links enable row level security;
alter table public.store_settings          enable row level security;
alter table public.product_variants        enable row level security;
alter table public.site_pages              enable row level security;
alter table public.site_page_drafts        enable row level security;
alter table public.seo_settings            enable row level security;
alter table public.seo_pages               enable row level security;
alter table public.seo_redirects           enable row level security;

-- schema_versions — hanya admin yang perlu tahu isinya
drop policy if exists "versions admin read" on public.schema_versions;
create policy "versions admin read" on public.schema_versions
  for select using (public.is_admin());

-- admins — tiap admin hanya melihat barisnya sendiri. Tidak ada
-- policy INSERT/UPDATE: admin baru ditambah manual lewat SQL Editor.
drop policy if exists "admins read own row" on public.admins;
create policy "admins read own row" on public.admins
  for select using (user_id = auth.uid());

-- categories
drop policy if exists "categories public read" on public.categories;
create policy "categories public read" on public.categories
  for select using (is_active or public.is_admin());

drop policy if exists "categories admin write" on public.categories;
create policy "categories admin write" on public.categories
  for all using (public.is_admin()) with check (public.is_admin());

-- products
drop policy if exists "products public read" on public.products;
create policy "products public read" on public.products
  for select using (is_active or public.is_admin());

drop policy if exists "products admin write" on public.products;
create policy "products admin write" on public.products
  for all using (public.is_admin()) with check (public.is_admin());

-- product_attributes
drop policy if exists "attributes public read" on public.product_attributes;
create policy "attributes public read" on public.product_attributes
  for select using (is_active or public.is_admin());

drop policy if exists "attributes admin write" on public.product_attributes;
create policy "attributes admin write" on public.product_attributes
  for all using (public.is_admin()) with check (public.is_admin());

-- product_attribute_links
drop policy if exists "attribute links public read" on public.product_attribute_links;
create policy "attribute links public read" on public.product_attribute_links
  for select using (true);

drop policy if exists "attribute links admin write" on public.product_attribute_links;
create policy "attribute links admin write" on public.product_attribute_links
  for all using (public.is_admin()) with check (public.is_admin());

-- store_settings — nomor WhatsApp dan alamat memang tampil di
-- footer situs, jadi boleh dibaca siapa saja.
drop policy if exists "settings public read" on public.store_settings;
create policy "settings public read" on public.store_settings
  for select using (true);

drop policy if exists "settings admin write" on public.store_settings;
create policy "settings admin write" on public.store_settings
  for all using (public.is_admin()) with check (public.is_admin());

-- product_variants — mengikuti produk induknya. Subquery ke products
-- ikut terkena RLS-nya (is_active atau admin), jadi varian dari
-- produk yang disembunyikan tidak ikut bocor ke publik.
drop policy if exists "variants public read" on public.product_variants;
create policy "variants public read" on public.product_variants
  for select using (
    exists (
      select 1 from public.products p where p.id = product_variants.product_id
    )
  );

drop policy if exists "variants admin write" on public.product_variants;
create policy "variants admin write" on public.product_variants
  for all using (public.is_admin()) with check (public.is_admin());

-- site_pages — yang terbit: publik membaca, admin menulis
drop policy if exists "pages public read" on public.site_pages;
create policy "pages public read" on public.site_pages
  for select using (true);

drop policy if exists "pages admin write" on public.site_pages;
create policy "pages admin write" on public.site_pages
  for all using (public.is_admin()) with check (public.is_admin());

-- seo_settings — isinya tampil publik di halaman, jadi boleh dibaca siapa
-- saja; hanya admin yang menulis.
drop policy if exists "seo public read" on public.seo_settings;
create policy "seo public read" on public.seo_settings
  for select using (true);

drop policy if exists "seo admin write" on public.seo_settings;
create policy "seo admin write" on public.seo_settings
  for all using (public.is_admin()) with check (public.is_admin());

-- seo_pages — sama seperti seo_settings: baca publik, tulis admin.
drop policy if exists "seo pages public read" on public.seo_pages;
create policy "seo pages public read" on public.seo_pages
  for select using (true);

drop policy if exists "seo pages admin write" on public.seo_pages;
create policy "seo pages admin write" on public.seo_pages
  for all using (public.is_admin()) with check (public.is_admin());

-- seo_redirects — baca publik (dipakai halaman yang tidak ditemukan), tulis admin.
drop policy if exists "seo redirects public read" on public.seo_redirects;
create policy "seo redirects public read" on public.seo_redirects
  for select using (true);

drop policy if exists "seo redirects admin write" on public.seo_redirects;
create policy "seo redirects admin write" on public.seo_redirects
  for all using (public.is_admin()) with check (public.is_admin());

-- site_page_drafts — hanya admin, baca maupun tulis
drop policy if exists "drafts admin all" on public.site_page_drafts;
create policy "drafts admin all" on public.site_page_drafts
  for all using (public.is_admin()) with check (public.is_admin());

-- -------------------------------------------------------------
-- 11. Penyimpanan foto produk
--     Bucket publik agar URL-nya langsung bisa dipakai <Image>
--     tanpa signed URL. Unggah dari halaman admin.
-- -------------------------------------------------------------
insert into storage.buckets (id, name, public)
values ('product-images', 'product-images', true)
on conflict (id) do nothing;

-- Siapa pun boleh melihat gambarnya (memang tampil di katalog)
drop policy if exists "product images public read" on storage.objects;
create policy "product images public read" on storage.objects
  for select using (bucket_id = 'product-images');

-- Hanya admin yang boleh unggah, ganti, dan hapus
drop policy if exists "product images admin write" on storage.objects;
create policy "product images admin write" on storage.objects
  for all
  using (bucket_id = 'product-images' and public.is_admin())
  with check (bucket_id = 'product-images' and public.is_admin());

-- -------------------------------------------------------------
-- 12. Pencatatan versi
--     v1–v5 adalah riwayat file lama yang kini digabung di sini.
--     Saat menambah perubahan baru ke file ini, tambahkan satu
--     baris di sini dengan nomor berikutnya (v7, v8, ...).
-- -------------------------------------------------------------
insert into public.schema_versions (version, note)
values
  ('v1', 'Skema awal: admins, categories, products, store_settings'),
  ('v2', 'Atribut produk terstruktur (bentuk/material/warna) + lebar lensa untuk filter'),
  ('v3', 'Bundel konsolidasi v1+v2'),
  ('v4', 'Varian produk (harga & stok per pilihan), mis. ukuran lensa'),
  ('v5', 'Editor blok halaman depan: site_pages (terbit) + site_page_drafts (draft)'),
  ('v6', 'Semua digabung menjadi satu file setup.sql yang aman dijalankan berulang'),
  ('v7', 'Pengaturan SEO dan bisnis lokal (seo_settings): kota, alamat situs, data terstruktur, verifikasi, pelacakan'),
  ('v8', 'SEO per produk, kategori, dan halaman statis (seo_title, seo_description, seo_pages)'),
  ('v9', 'Pengalihan alamat (seo_redirects) dan teks alternatif foto produk (image_alts)'),
  ('v10', 'Tema warna toko (store_settings.theme dan theme_colors)'),
  ('v11', 'Tata letak halaman depan (store_settings.layout)')
on conflict (version) do nothing;

-- -------------------------------------------------------------
-- 13. Daftarkan admin (KHUSUS toko baru — lakukan SEKALI)
--     Buat dulu user di Authentication → Users, lalu ganti email
--     di bawah dengan email user itu, hapus tanda "--" di awal
--     tiga baris, dan jalankan. Aman diulang (on conflict).
-- -------------------------------------------------------------
-- insert into public.admins (user_id, email)
-- select id, email from auth.users where email = 'email-anda@contoh.com'
-- on conflict (user_id) do nothing;

-- -------------------------------------------------------------
-- Ringkasan — hasil yang muncul setelah file ini dijalankan
-- -------------------------------------------------------------
-- Dua penanda versi, supaya jelas apa yang sebenarnya terpasang:
--   versi_file      versi file INI (tertulis di bawah). Bila yang tampil lebih
--                   kecil dari yang diharapkan, yang dijalankan adalah salinan
--                   lama file ini — ambil ulang dari GitHub lalu jalankan lagi.
--   versi_database  versi tertinggi yang tercatat di tabel schema_versions.
-- Saat menambah perubahan baru: naikkan versi_file DAN tambah barisnya di
-- bagian 12.
select
  'v11'                                           as versi_file,
  (select 'v' || max(substring(version from 2)::int)
     from public.schema_versions
    where version ~ '^v[0-9]+$')                  as versi_database,
  (select count(*) from information_schema.tables
    where table_schema = 'public'
      and table_name in (
        'schema_versions', 'admins', 'categories', 'products',
        'product_attributes', 'product_attribute_links', 'store_settings',
        'product_variants', 'site_pages', 'site_page_drafts', 'seo_settings', 'seo_pages', 'seo_redirects'
      ))                                          as tabel_terpasang_dari_13,
  (select count(*) from public.admins)            as jumlah_admin,
  (select string_agg(
            version, ', '
            order by case when version ~ '^v[0-9]+$'
                          then substring(version from 2)::int end)
     from public.schema_versions)                 as versi_tercatat,
  case
    when (select count(*) from public.admins) = 0
      then 'LANGKAH BERIKUTNYA: daftarkan akun admin (bagian 13 di file ini)'
    else 'Siap dipakai'
  end                                             as status;

-- =============================================================
--  DATA CONTOH / DEMO (opsional)
--  CMS Toko Kacamata Online
--
--  Isi: 7 kategori, 20 produk contoh (termasuk Lap Kacamata dan tiga
--  lensa bervarian), 20 opsi filter, dan satu baris pengaturan toko
--  demo. Isinya sama dengan src/lib/data/sample-data.ts, jadi tampilan
--  situs tidak berubah saat Supabase mulai dipakai.
--
--  Jalankan SETELAH setup.sql.
--
--  Lewati file ini untuk toko sungguhan — isi produk sendiri lewat
--  /admin. Filter tetap berfungsi, hanya kosong sampai ada produk.
--
--  Aman dijalankan berulang: semua memakai "do nothing", jadi yang
--  sudah ada TIDAK ditimpa. Edit Anda di CMS (harga, nama, stok)
--  tetap aman walau file ini dijalankan lagi. Untuk menghapus data
--  demo, hapus produk dan kategorinya dari Admin.
-- =============================================================

-- =============================================================
--  BAGIAN A — Kategori
-- =============================================================

insert into public.categories (slug, name, description, image_url, sort_order)
values
  ('kacamata-pria',    'Kacamata Pria',    'Frame tegas dan ringan untuk keseharian maupun kerja.',      '/products/arka-square-matte-black-1.webp',    1),
  ('kacamata-wanita',  'Kacamata Wanita',  'Siluet lembut, cat-eye, dan pilihan warna hangat.',           '/products/nadira-cateye-rose-1.webp',   2),
  ('kacamata-anak',    'Kacamata Anak',    'Bahan lentur anti patah, nyaman dipakai seharian.',           '/products/pixel-kids-flex-round-1.webp',    3),
  ('sunglasses',       'Sunglasses',       'Proteksi UV400 dengan gaya yang tidak berlebihan.',           '/products/solano-aviator-gold-1.webp',   4),
  ('kacamata-premium', 'Kacamata Premium', 'Titanium dan asetat Jepang untuk pemakaian jangka panjang.',  '/products/atlas-titanium-browline-1.webp', 5),
  ('lensa',            'Lensa Kacamata',   'Single vision, progresif, blue light, hingga photochromic.',  '/products/lensa-progresif-premium-1.webp',     6)
on conflict (slug) do nothing;

-- =============================================================
--  BAGIAN B — Produk
--  lens_width_mm disertakan langsung di sini — di v1+v2 lama
--  nilai ini diisi belakangan lewat UPDATE terpisah.
-- =============================================================

with seed(slug, name, brand, description, price, compare_at_price, stock,
          images, category_slug, is_featured, lens_width_mm, specs, created_at) as (
  values
    ('arka-square-matte-black', 'Arka Square Matte Black', 'Lensara Studio',
     'Frame persegi dengan sudut membulat, dibuat dari asetat matte yang tidak licin saat berkeringat. Pilihan aman untuk wajah oval dan bulat karena garis horizontalnya menyeimbangkan proporsi.',
     385000, 520000, 24, array['/products/arka-square-matte-black-1.webp','/products/arka-square-matte-black-2.webp'], 'kacamata-pria', true, 52,
     '{"Material":"Asetat premium","Bentuk":"Persegi","Lebar Lensa":"52 mm","Lebar Bridge":"18 mm","Panjang Gagang":"145 mm","Berat":"24 gram"}'::jsonb,
     '2026-07-28T04:00:00Z'::timestamptz),

    ('nadira-cateye-rose', 'Nadira Cat-Eye Rose', 'Lensara Studio',
     'Cat-eye dengan sudut naik yang halus, tidak terlalu dramatis sehingga tetap pantas dipakai ke kantor. Warna rose muted memberi kesan hangat tanpa mencolok.',
     429000, null, 18, array['/products/nadira-cateye-rose-1.webp','/products/nadira-cateye-rose-2.webp'], 'kacamata-wanita', true, 50,
     '{"Material":"Asetat Italia","Bentuk":"Cat-eye","Lebar Lensa":"50 mm","Lebar Bridge":"19 mm","Panjang Gagang":"142 mm","Berat":"21 gram"}'::jsonb,
     '2026-07-30T04:00:00Z'::timestamptz),

    ('kavi-round-titanium', 'Kavi Round Titanium', 'Kavi',
     'Frame bundar dari titanium murni, hanya 12 gram. Hampir tidak terasa dipakai seharian dan tidak meninggalkan bekas di hidung.',
     1250000, 1490000, 7, array['/products/kavi-round-titanium-1.webp','/products/kavi-round-titanium-2.webp'], 'kacamata-premium', true, 47,
     '{"Material":"Titanium beta","Bentuk":"Bundar","Lebar Lensa":"47 mm","Lebar Bridge":"21 mm","Panjang Gagang":"145 mm","Berat":"12 gram"}'::jsonb,
     '2026-08-01T04:00:00Z'::timestamptz),

    ('solano-aviator-gold', 'Solano Aviator Gold', 'Solano',
     'Aviator klasik dengan lensa polarized UV400. Mengurangi silau dari aspal dan permukaan air, cocok untuk berkendara siang hari.',
     675000, 850000, 15, array['/products/solano-aviator-gold-1.webp','/products/solano-aviator-gold-2.webp'], 'sunglasses', true, 58,
     '{"Material":"Stainless steel","Bentuk":"Aviator","Lensa":"Polarized UV400","Lebar Lensa":"58 mm","Panjang Gagang":"140 mm","Berat":"27 gram"}'::jsonb,
     '2026-07-22T04:00:00Z'::timestamptz),

    ('brio-browline-jade', 'Brio Browline Jade', 'Lensara Studio',
     'Browline dengan alis tebal di bagian atas dan rim bawah tipis. Memberi struktur pada wajah tanpa membuat frame terasa berat.',
     465000, null, 11, array['/products/brio-browline-jade-1.webp','/products/brio-browline-jade-2.webp'], 'kacamata-pria', true, 51,
     '{"Material":"Asetat + metal","Bentuk":"Browline","Lebar Lensa":"51 mm","Lebar Bridge":"20 mm","Panjang Gagang":"145 mm","Berat":"26 gram"}'::jsonb,
     '2026-07-19T04:00:00Z'::timestamptz),

    ('mira-rectangle-slate', 'Mira Rectangle Slate', 'Lensara Studio',
     'Persegi panjang tipis dengan warna abu kebiruan. Netral, mudah dipadukan, dan tidak mendominasi wajah.',
     299000, 375000, 32, array['/products/mira-rectangle-slate-1.webp','/products/mira-rectangle-slate-2.webp'], 'kacamata-wanita', false, 53,
     '{"Material":"TR90","Bentuk":"Persegi panjang","Lebar Lensa":"53 mm","Lebar Bridge":"17 mm","Panjang Gagang":"140 mm","Berat":"18 gram"}'::jsonb,
     '2026-08-04T04:00:00Z'::timestamptz),

    ('pixel-kids-flex-round', 'Pixel Kids Flex Round', 'Pixel',
     'Dibuat dari TR90 yang bisa dipuntir tanpa patah. Gagangnya memakai engsel per sehingga tetap presisi meski sering dilepas-pasang anak.',
     235000, 289000, 20, array['/products/pixel-kids-flex-round-1.webp','/products/pixel-kids-flex-round-2.webp'], 'kacamata-anak', false, 44,
     '{"Material":"TR90 fleksibel","Bentuk":"Bundar","Usia":"6 - 12 tahun","Lebar Lensa":"44 mm","Panjang Gagang":"125 mm","Berat":"14 gram"}'::jsonb,
     '2026-08-05T04:00:00Z'::timestamptz),

    ('vesta-square-amber', 'Vesta Square Amber', 'Vesta',
     'Asetat amber transparan yang memperlihatkan gradasi warna saat terkena cahaya. Bentuk persegi tebal untuk tampilan yang lebih berkarakter.',
     512000, null, 9, array['/products/vesta-square-amber-1.webp','/products/vesta-square-amber-2.webp'], 'kacamata-wanita', false, 54,
     '{"Material":"Asetat transparan","Bentuk":"Persegi","Lebar Lensa":"54 mm","Lebar Bridge":"18 mm","Panjang Gagang":"145 mm","Berat":"29 gram"}'::jsonb,
     '2026-08-06T04:00:00Z'::timestamptz),

    ('noir-cateye-sunglasses', 'Noir Cat-Eye Sunglasses', 'Noir',
     'Sunglasses cat-eye dengan lensa gradasi cokelat. Bagian atas lebih gelap untuk menahan matahari dari atas, bagian bawah lebih terang agar pandangan tetap jelas.',
     549000, 699000, 13, array['/products/noir-cateye-sunglasses-1.webp','/products/noir-cateye-sunglasses-2.webp'], 'sunglasses', false, 56,
     '{"Material":"Asetat","Bentuk":"Cat-eye","Lensa":"Gradient UV400","Lebar Lensa":"56 mm","Panjang Gagang":"142 mm","Berat":"25 gram"}'::jsonb,
     '2026-07-25T04:00:00Z'::timestamptz),

    ('atlas-titanium-browline', 'Atlas Titanium Browline', 'Atlas',
     'Browline titanium dengan finishing sikat halus. Engsel tanpa sekrup sehingga tidak perlu dikencangkan berkala.',
     1680000, null, 4, array['/products/atlas-titanium-browline-1.webp','/products/atlas-titanium-browline-2.webp'], 'kacamata-premium', false, 52,
     '{"Material":"Titanium","Bentuk":"Browline","Lebar Lensa":"52 mm","Lebar Bridge":"19 mm","Panjang Gagang":"147 mm","Berat":"15 gram"}'::jsonb,
     '2026-07-15T04:00:00Z'::timestamptz),

    ('lensa-blue-light-single-vision', 'Lensa Blue Light Single Vision', 'Essilor',
     'Lensa minus atau plus dengan lapisan penahan cahaya biru dari layar. Direkomendasikan untuk yang bekerja di depan komputer lebih dari 6 jam sehari.',
     385000, 450000, 60, array['/products/lensa-blue-light-single-vision-1.webp','/products/lensa-blue-light-single-vision-2.webp'], 'lensa', true, null,
     '{"Tipe":"Single vision","Indeks":"1.56","Lapisan":"Blue light + anti gores","Rentang Power":"-6.00 s/d +4.00","Garansi":"1 tahun"}'::jsonb,
     '2026-08-02T04:00:00Z'::timestamptz),

    ('lensa-progresif-premium', 'Lensa Progresif Premium', 'Essilor',
     'Tiga jarak pandang dalam satu lensa tanpa garis pemisah: jauh, menengah, dan baca. Perlu masa adaptasi sekitar satu minggu.',
     1850000, 2250000, 25, array['/products/lensa-progresif-premium-1.webp','/products/lensa-progresif-premium-2.webp'], 'lensa', false, null,
     '{"Tipe":"Progresif","Indeks":"1.60","Lapisan":"Anti radiasi + anti gores","Rentang Power":"-8.00 s/d +5.00","Garansi":"1 tahun"}'::jsonb,
     '2026-07-11T04:00:00Z'::timestamptz),

    ('lensa-photochromic-transitions', 'Lensa Photochromic Transitions', 'Transitions',
     'Otomatis menggelap saat kena sinar matahari dan bening kembali di dalam ruangan. Satu kacamata untuk dua kebutuhan.',
     975000, null, 30, array['/products/lensa-photochromic-transitions-1.webp','/products/lensa-photochromic-transitions-2.webp'], 'lensa', false, null,
     '{"Tipe":"Photochromic","Indeks":"1.56","Lapisan":"UV400 + anti gores","Waktu Transisi":"± 30 detik","Garansi":"1 tahun"}'::jsonb,
     '2026-07-08T04:00:00Z'::timestamptz),

    ('orion-rectangle-jade', 'Orion Rectangle Jade', 'Lensara Studio',
     'Hijau jade gelap yang terlihat hitam dari kejauhan, tapi menampakkan warnanya saat kena cahaya. Untuk yang ingin tampil netral dengan sedikit kejutan.',
     349000, null, 27, array['/products/orion-rectangle-jade-1.webp','/products/orion-rectangle-jade-2.webp'], 'kacamata-pria', false, 54,
     '{"Material":"Asetat","Bentuk":"Persegi panjang","Lebar Lensa":"54 mm","Lebar Bridge":"18 mm","Panjang Gagang":"145 mm","Berat":"23 gram"}'::jsonb,
     '2026-08-07T02:00:00Z'::timestamptz),

    ('juno-kids-square', 'Juno Kids Square', 'Pixel',
     'Frame persegi ukuran anak dengan nose pad silikon yang tidak melorot saat berlari. Tersedia tali pengaman di dalam paket.',
     259000, null, 16, array['/products/juno-kids-square-1.webp','/products/juno-kids-square-2.webp'], 'kacamata-anak', false, 46,
     '{"Material":"TR90 fleksibel","Bentuk":"Persegi","Usia":"8 - 14 tahun","Lebar Lensa":"46 mm","Panjang Gagang":"130 mm","Berat":"15 gram"}'::jsonb,
     '2026-08-03T04:00:00Z'::timestamptz),

    ('dune-aviator-ink', 'Dune Aviator Ink', 'Solano',
     'Aviator dengan finishing hitam doff dan lensa abu pekat. Pilihan yang lebih kalem dibanding versi gold.',
     589000, 720000, 10, array['/products/dune-aviator-ink-1.webp','/products/dune-aviator-ink-2.webp'], 'sunglasses', false, 59,
     '{"Material":"Stainless steel","Bentuk":"Aviator","Lensa":"Polarized UV400","Lebar Lensa":"59 mm","Panjang Gagang":"141 mm","Berat":"28 gram"}'::jsonb,
     '2026-08-06T09:00:00Z'::timestamptz),

    ('sena-round-sand', 'Sena Round Sand', 'Lensara Studio',
     'Bundar tipis warna pasir dengan gagang metal. Ringan, hangat, dan cocok untuk wajah dengan garis rahang tegas.',
     325000, 399000, 21, array['/products/sena-round-sand-1.webp','/products/sena-round-sand-2.webp'], 'kacamata-wanita', false, 48,
     '{"Material":"Asetat + metal","Bentuk":"Bundar","Lebar Lensa":"48 mm","Lebar Bridge":"20 mm","Panjang Gagang":"143 mm","Berat":"19 gram"}'::jsonb,
     '2026-08-07T01:00:00Z'::timestamptz),

    ('helio-premium-acetate', 'Helio Premium Acetate', 'Vesta',
     'Asetat Jepang yang dipoles tangan selama tiga minggu. Permukaannya tetap mengkilap setelah pemakaian bertahun-tahun.',
     1425000, 1690000, 5, array['/products/helio-premium-acetate-1.webp','/products/helio-premium-acetate-2.webp'], 'kacamata-premium', false, 53,
     '{"Material":"Asetat Jepang","Bentuk":"Persegi","Lebar Lensa":"53 mm","Lebar Bridge":"19 mm","Panjang Gagang":"146 mm","Berat":"28 gram"}'::jsonb,
     '2026-07-05T04:00:00Z'::timestamptz)
)
insert into public.products
  (slug, name, brand, description, price, compare_at_price, stock,
   images, category_id, is_featured, lens_width_mm, specs, created_at)
select s.slug, s.name, s.brand, s.description, s.price, s.compare_at_price, s.stock,
       s.images, c.id, s.is_featured, s.lens_width_mm, s.specs, s.created_at
from seed s
join public.categories c on c.slug = s.category_slug
on conflict (slug) do nothing;

-- =============================================================
--  BAGIAN C — Daftar pilihan atribut
-- =============================================================

insert into public.product_attributes (type, slug, name, swatch_hex, sort_order)
values
  -- Bentuk frame. Urutan mengikuti seberapa umum dipakai.
  ('bentuk', 'bundar',          'Bundar',          null, 1),
  ('bentuk', 'kotak',           'Kotak',           null, 2),
  ('bentuk', 'persegi-panjang', 'Persegi Panjang', null, 3),
  ('bentuk', 'cat-eye',         'Cat-Eye',         null, 4),
  ('bentuk', 'aviator',         'Aviator',         null, 5),
  ('bentuk', 'browline',        'Browline',        null, 6),

  -- Material frame
  ('material', 'asetat',          'Asetat',          null, 1),
  ('material', 'titanium',        'Titanium',        null, 2),
  ('material', 'metal',           'Metal',           null, 3),
  ('material', 'stainless-steel', 'Stainless Steel', null, 4),
  ('material', 'tr90',            'TR90',            null, 5),

  -- Warna frame. swatch_hex dipakai untuk bulatan warna di filter.
  ('warna', 'hitam',   'Hitam',   '#1F2421', 1),
  ('warna', 'cokelat', 'Cokelat', '#6B4F3A', 2),
  ('warna', 'abu',     'Abu-abu', '#6E7780', 3),
  ('warna', 'hijau',   'Hijau',   '#2F5D4A', 4),
  ('warna', 'rose',    'Rose',    '#C89A94', 5),
  ('warna', 'amber',   'Amber',   '#C99B4F', 6),
  ('warna', 'bening',  'Bening',  '#DCE3E0', 7),
  ('warna', 'gold',    'Gold',    '#C9A24B', 8),
  ('warna', 'silver',  'Silver',  '#B9BEC2', 9)
on conflict (type, slug) do nothing;

-- =============================================================
--  BAGIAN D — Pasang atribut ke produk contoh
-- =============================================================

with mapping(product_slug, attr_type, attr_slug) as (
  values
    ('arka-square-matte-black', 'bentuk',   'kotak'),
    ('arka-square-matte-black', 'material', 'asetat'),
    ('arka-square-matte-black', 'warna',    'hitam'),

    ('nadira-cateye-rose',      'bentuk',   'cat-eye'),
    ('nadira-cateye-rose',      'material', 'asetat'),
    ('nadira-cateye-rose',      'warna',    'rose'),

    ('kavi-round-titanium',     'bentuk',   'bundar'),
    ('kavi-round-titanium',     'material', 'titanium'),
    ('kavi-round-titanium',     'warna',    'hitam'),

    ('solano-aviator-gold',     'bentuk',   'aviator'),
    ('solano-aviator-gold',     'material', 'stainless-steel'),
    ('solano-aviator-gold',     'warna',    'gold'),

    ('brio-browline-jade',      'bentuk',   'browline'),
    ('brio-browline-jade',      'material', 'asetat'),
    ('brio-browline-jade',      'material', 'metal'),
    ('brio-browline-jade',      'warna',    'hijau'),

    ('mira-rectangle-slate',    'bentuk',   'persegi-panjang'),
    ('mira-rectangle-slate',    'material', 'tr90'),
    ('mira-rectangle-slate',    'warna',    'abu'),

    ('pixel-kids-flex-round',   'bentuk',   'bundar'),
    ('pixel-kids-flex-round',   'material', 'tr90'),
    ('pixel-kids-flex-round',   'warna',    'cokelat'),

    ('vesta-square-amber',      'bentuk',   'kotak'),
    ('vesta-square-amber',      'material', 'asetat'),
    ('vesta-square-amber',      'warna',    'amber'),

    ('noir-cateye-sunglasses',  'bentuk',   'cat-eye'),
    ('noir-cateye-sunglasses',  'material', 'asetat'),
    ('noir-cateye-sunglasses',  'warna',    'cokelat'),

    ('atlas-titanium-browline', 'bentuk',   'browline'),
    ('atlas-titanium-browline', 'material', 'titanium'),
    ('atlas-titanium-browline', 'warna',    'abu'),

    ('orion-rectangle-jade',    'bentuk',   'persegi-panjang'),
    ('orion-rectangle-jade',    'material', 'asetat'),
    ('orion-rectangle-jade',    'warna',    'hijau'),

    ('juno-kids-square',        'bentuk',   'kotak'),
    ('juno-kids-square',        'material', 'tr90'),
    ('juno-kids-square',        'warna',    'amber'),

    ('dune-aviator-ink',        'bentuk',   'aviator'),
    ('dune-aviator-ink',        'material', 'stainless-steel'),
    ('dune-aviator-ink',        'warna',    'hitam'),

    ('sena-round-sand',         'bentuk',   'bundar'),
    ('sena-round-sand',         'material', 'asetat'),
    ('sena-round-sand',         'material', 'metal'),
    ('sena-round-sand',         'warna',    'cokelat'),

    ('helio-premium-acetate',   'bentuk',   'kotak'),
    ('helio-premium-acetate',   'material', 'asetat'),
    ('helio-premium-acetate',   'warna',    'hitam')
)
insert into public.product_attribute_links (product_id, attribute_id)
select p.id, a.id
from mapping m
join public.products p
  on p.slug = m.product_slug
join public.product_attributes a
  on a.type = m.attr_type and a.slug = m.attr_slug
on conflict do nothing;

-- =============================================================
--  BAGIAN E — Kategori dan produk Lap Kacamata
-- =============================================================

insert into public.categories (slug, name, description, image_url, sort_order)
values
  ('lap-kacamata', 'Lap Kacamata',
   'Microfiber serat halus untuk membersihkan lensa tanpa menggores.',
   '/products/lap-microfiber-serat-halus-1.webp', 7)
on conflict (slug) do nothing;


insert into public.products
  (slug, name, brand, description, price, compare_at_price, stock,
   images, category_id, is_featured, specs)
select s.slug, s.name, s.brand, s.description, s.price, s.compare_at_price, s.stock,
       s.images, c.id, false, s.specs
from (
  values
    ('lap-microfiber-serat-halus', 'Lap Microfiber Serat Halus', 'Lensara Studio',
     'Serat super halus yang mengangkat debu, sidik jari, dan minyak tanpa meninggalkan goresan. Cuci dan pakai berulang kali.',
     15000, null::integer, 200, array['/products/lap-microfiber-serat-halus-1.webp','/products/lap-microfiber-serat-halus-2.webp'],
     '{"Bahan":"Microfiber","Ukuran":"15 x 15 cm","Bisa dicuci":"Ya"}'::jsonb),
    ('lap-microfiber-set-3', 'Lap Microfiber Set Isi 3', 'Lensara Studio',
     'Tiga lembar sekaligus: satu untuk tas, satu untuk meja kerja, satu cadangan di kotak kacamata.',
     35000, 45000, 120, array['/products/lap-microfiber-set-3-1.webp','/products/lap-microfiber-set-3-2.webp'],
     '{"Bahan":"Microfiber","Isi":"3 lembar","Ukuran":"15 x 15 cm"}'::jsonb)
) as s(slug, name, brand, description, price, compare_at_price, stock, images, specs)
join public.categories c on c.slug = 'lap-kacamata'
on conflict (slug) do nothing;

-- =============================================================
--  BAGIAN F — Varian untuk tiga lensa contoh
-- =============================================================

with seed(product_slug, label, price, compare_at_price, stock, sort_order) as (
  values
    ('lensa-blue-light-single-vision', 'Netral (tanpa minus)',  250000, null::integer, 40, 1),
    ('lensa-blue-light-single-vision', 'Minus 0,25 – 4,00',     385000, 450000,        60, 2),
    ('lensa-blue-light-single-vision', 'Minus 4,25 – 6,00',     485000, null,          40, 3),
    ('lensa-blue-light-single-vision', 'Minus 6,25 – 8,00',     625000, null,          20, 4),
    ('lensa-blue-light-single-vision', 'Plus 0,25 – 4,00',      450000, null,          30, 5),

    ('lensa-progresif-premium', 'Indeks 1.56', 1250000, null::integer, 25, 1),
    ('lensa-progresif-premium', 'Indeks 1.60', 1850000, 2250000,       25, 2),
    ('lensa-progresif-premium', 'Indeks 1.67', 2400000, null,          10, 3),

    ('lensa-photochromic-transitions', 'Netral (tanpa minus)', 650000,  null::integer, 25, 1),
    ('lensa-photochromic-transitions', 'Minus 0,25 – 4,00',    975000,  null,          30, 2),
    ('lensa-photochromic-transitions', 'Minus 4,25 – 6,00',    1250000, null,          15, 3)
)
insert into public.product_variants
  (product_id, label, price, compare_at_price, stock, sort_order)
select p.id, s.label, s.price, s.compare_at_price, s.stock, s.sort_order
from seed s
join public.products p on p.slug = s.product_slug
on conflict (product_id, label) do nothing;

-- Samakan ringkasan di tabel products: harga = termurah, stok = total,
-- harga coret dikosongkan (tiap varian punya sendiri). Hanya untuk tiga
-- lensa demo di atas.
update public.products p
set price            = v.min_price,
    stock            = v.total_stock,
    compare_at_price = null
from (
  select product_id, min(price) as min_price, sum(stock)::integer as total_stock
  from public.product_variants
  group by product_id
) v
where p.id = v.product_id
  and p.slug in (
    'lensa-blue-light-single-vision',
    'lensa-progresif-premium',
    'lensa-photochromic-transitions'
  );
-- =============================================================
--  BAGIAN G — Pengaturan toko demo
--  Hanya dibuat bila belum ada. Ganti semuanya di Admin → Pengaturan.
--  Nomor WhatsApp di bawah hanya contoh — ganti sebelum dipakai,
--  supaya pesanan pelanggan tidak terkirim ke nomor yang salah.
-- =============================================================

insert into public.store_settings
  (store_name, whatsapp_number, address, email, open_hours)
select 'Lensara Demo',
       '6281234567890',
       'Jl. Contoh No. 1, Kota Anda',
       'halo@contoh.id',
       'Setiap hari, 09.00 - 21.00 WIB'
where not exists (select 1 from public.store_settings);

-- =============================================================
--  Ringkasan hasil
-- =============================================================
select
  (select count(*) from public.categories)               as total_kategori,
  (select count(*) from public.products)                 as total_produk,
  (select count(*) from public.product_variants)         as total_varian,
  (select count(*) from public.product_attributes)       as opsi_filter,
  (select count(*) from public.product_attribute_links)  as pemasangan_atribut;

-- =============================================================
--  ADMIN OTOMATIS
--  Hanya bila belum ada admin DAN proyek ini punya tepat satu user,
--  supaya tidak pernah mengangkat orang yang salah.
-- =============================================================
insert into public.admins (user_id, email)
select id, email from auth.users
where email is not null
  and not exists (select 1 from public.admins)
  and (select count(*) from auth.users) = 1
on conflict (user_id) do nothing;

-- Ringkasan
select
  (select 'v' || max(substring(version from 2)::int)
     from public.schema_versions
    where version ~ '^v[0-9]+$')            as versi_database,
  (select count(*) from public.products)    as total_produk,
  (select count(*) from public.admins)      as jumlah_admin,
  case
    when exists (select 1 from public.admins)
      then 'Siap dipakai. Ganti nomor WhatsApp contoh di Admin → Pengaturan.'
    when not exists (select 1 from auth.users)
      then 'BELUM ADA ADMIN: buat user di Authentication → Users, lalu jalankan file ini lagi.'
    else 'BELUM ADA ADMIN: user lebih dari satu, daftarkan manual (setup.sql bagian 13).'
  end                                       as status;
