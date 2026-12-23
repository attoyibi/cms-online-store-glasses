/**
 * Menyusun `supabase/pasang-lengkap.sql` — satu file untuk toko BARU — dari
 * `setup.sql` + `seed-demo.sql` + pendaftaran admin otomatis.
 *
 * Jangan edit hasilnya langsung: ubah sumbernya, lalu `npm run gen:sql`.
 * CI menggagalkan build bila hasilnya tertinggal.
 */
import { readFileSync, writeFileSync } from "node:fs";

const read = (name) =>
  readFileSync(new URL(`../supabase/${name}`, import.meta.url), "utf8").replace(
    /\r\n/g,
    "\n",
  );

const header = `-- =============================================================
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
`;

const footer = `-- =============================================================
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
`;

writeFileSync(
  new URL("../supabase/pasang-lengkap.sql", import.meta.url),
  [header, read("setup.sql"), read("seed-demo.sql"), footer].join("\n"),
);
