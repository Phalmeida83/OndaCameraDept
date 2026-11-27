-- =====================================================================
--  ONDA Camera Department · instalação do banco de dados (Supabase)
--  Como usar: Supabase → SQL Editor → New query → cole TUDO → Run.
--  Pode rodar de novo sem problema (não apaga dados).
-- =====================================================================

-- 1) Quem pode usar o sistema ------------------------------------------
create table if not exists public.equipe (
  email      text primary key,
  nome       text,
  criado_em  timestamptz not null default now()
);

-- 2) Onde ficam os dados (cotações, clientes, equipamentos, despesas) ---
create table if not exists public.registros (
  id              text primary key,             -- ex.: 'cot:abc123'
  tipo            text not null,                -- empresa | equip | cli | cot | desp
  dados           jsonb not null,
  excluido        boolean not null default false,
  atualizado_em   timestamptz not null default now(),
  atualizado_por  text
);
create index if not exists registros_atualizado_em_idx on public.registros (atualizado_em);
create index if not exists registros_tipo_idx on public.registros (tipo);

-- carimbo de data/hora do servidor e de quem alterou
create or replace function public.registros_carimbo() returns trigger
language plpgsql set search_path = public as $$
begin
  new.atualizado_em  := clock_timestamp();
  new.atualizado_por := coalesce(auth.jwt() ->> 'email', new.atualizado_por);
  return new;
end $$;
drop trigger if exists registros_carimbo on public.registros;
create trigger registros_carimbo before insert or update on public.registros
  for each row execute function public.registros_carimbo();

-- 3) Segurança: só a equipe lê e grava --------------------------------
create or replace function public.eh_da_equipe() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.equipe
    where lower(email) = lower(coalesce(auth.jwt() ->> 'email', ''))
  )
$$;

alter table public.registros enable row level security;
alter table public.equipe    enable row level security;

drop policy if exists "equipe le e grava" on public.registros;
create policy "equipe le e grava" on public.registros
  for all to authenticated
  using (public.eh_da_equipe()) with check (public.eh_da_equipe());

drop policy if exists "equipe ve equipe" on public.equipe;
create policy "equipe ve equipe" on public.equipe
  for select to authenticated using (public.eh_da_equipe());

-- 4) Número da cotação sem repetir (mesmo com várias pessoas) ---------
create sequence if not exists public.cotacao_numero_seq;

create or replace function public.proximo_numero_cotacao() returns bigint
language plpgsql security definer set search_path = public as $$
begin
  if not public.eh_da_equipe() then
    raise exception 'acesso negado' using errcode = '42501';
  end if;
  return nextval('public.cotacao_numero_seq');
end $$;

create or replace function public.ajustar_numero_cotacao(minimo bigint) returns void
language plpgsql security definer set search_path = public as $$
declare atual bigint;
begin
  if not public.eh_da_equipe() then
    raise exception 'acesso negado' using errcode = '42501';
  end if;
  select case when is_called then last_value else last_value - 1 end into atual from public.cotacao_numero_seq;
  if minimo > atual then perform setval('public.cotacao_numero_seq', minimo, true); end if;
end $$;

-- 5) Diagnóstico (usado pela tela Configurações → Diagnóstico) ---------
create or replace function public.diagnostico() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'ok', true,
    'versao_schema', 1,
    'servidor', now(),
    'equipe', public.eh_da_equipe(),
    'registros', case when public.eh_da_equipe()
                      then (select count(*) from public.registros where not excluido) end
  )
$$;

-- 6) Acesso pela API (projetos novos do Supabase exigem permissões explícitas)
revoke all on public.registros, public.equipe from anon;
grant usage on schema public to authenticated;
grant select, insert, update, delete on public.registros to authenticated;
grant select on public.equipe to authenticated;

revoke execute on function public.proximo_numero_cotacao(), public.ajustar_numero_cotacao(bigint),
  public.diagnostico(), public.eh_da_equipe(), public.registros_carimbo() from public, anon;
grant execute on function public.proximo_numero_cotacao(), public.ajustar_numero_cotacao(bigint),
  public.diagnostico(), public.eh_da_equipe() to authenticated;

-- 7) EQUIPE: troque pelos e-mails reais de quem vai usar o sistema ----
--    (cada pessoa também precisa ser criada em Authentication → Users → Add user)
insert into public.equipe (email, nome) values
  ('troque-pelo-seu-email@exemplo.com', 'Responsável')
on conflict (email) do nothing;

-- Para incluir mais gente depois:
--   insert into public.equipe (email, nome) values ('fulano@email.com', 'Fulano');
-- Para remover:
--   delete from public.equipe where email = 'fulano@email.com';
