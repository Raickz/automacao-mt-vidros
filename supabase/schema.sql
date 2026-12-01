-- Fila da mesa — Digitalizador de molde (Marabá Temper)
-- Cole no SQL Editor do Supabase e clique em Run. Pode rodar de novo sem estragar.
-- (2ª versão: SAG + código da forma, e acesso mais fechado.)

create table if not exists public.moldes (
  id            uuid primary key default gen_random_uuid(),
  criado_em     timestamptz not null default now(),
  criado_por    uuid not null default auth.uid() references auth.users(id),
  vendedor      text not null,
  pedido        text not null,
  cliente       text not null default '',
  referencia    text not null default '',
  material      text not null default '',
  espessura_mm  numeric,
  largura_mm    numeric not null,   -- medida da peça
  altura_mm     numeric not null,
  folga_mm      numeric not null default 100,
  ret_largura_mm integer not null,  -- retângulo do pedido (peça + folga)
  ret_altura_mm  integer not null,
  dxf           text not null,      -- conteúdo do arquivo DXF
  foto_path     text,               -- caminho da foto no bucket "fotos"
  status        text not null default 'aguardando'
                check (status in ('aguardando', 'cortado', 'cancelado')),
  cortado_em    timestamptz,
  cortado_por   uuid references auth.users(id)
);

-- Novo: o arquivo de forma da mesa (.sag) e o código de 8 caracteres.
alter table public.moldes add column if not exists sag text;
alter table public.moldes add column if not exists codigo_forma text;

-- Limites: texto do tamanho de um arquivo de molde, nada de lixo gigante, e o
-- código só no formato que o app faz (vira nome de arquivo no PC da mesa).
alter table public.moldes drop constraint if exists moldes_codigo_chk;
alter table public.moldes add constraint moldes_codigo_chk
  check (codigo_forma is null or codigo_forma ~ '^[0-9A-F]{8}$');
alter table public.moldes drop constraint if exists moldes_tamanhos_chk;
alter table public.moldes add constraint moldes_tamanhos_chk
  check (length(dxf) < 4000000 and (sag is null or length(sag) < 4000000)
         and length(pedido) < 60 and length(cliente) < 200
         and length(referencia) < 300 and length(vendedor) < 200
         and length(material) < 100);

create index if not exists moldes_pedido_idx on public.moldes (pedido);
create index if not exists moldes_status_idx on public.moldes (status, criado_em desc);

alter table public.moldes enable row level security;

-- Projetos novos do Supabase não liberam as tabelas sozinhos: só quem tem
-- login (authenticated) usa a tabela; o acesso anônimo continua fechado.
grant usage on schema public to authenticated;
revoke all on public.moldes from anon;
revoke update on public.moldes from authenticated;
grant select, insert on public.moldes to authenticated;
-- A única coisa que o app muda depois de criado é o andamento do corte.
grant update (status, cortado_em, cortado_por) on public.moldes to authenticated;

-- Só quem tem login (criado por você) enxerga e cria.
drop policy if exists moldes_ler on public.moldes;
create policy moldes_ler on public.moldes
  for select to authenticated using (true);

drop policy if exists moldes_criar on public.moldes;
create policy moldes_criar on public.moldes
  for insert to authenticated with check (criado_por = auth.uid());

-- Qualquer usuário logado pode marcar "cortado"; só essas 3 colunas mudam, e
-- "cortado_por" só pode ser quem está marcando (ou vazio).
drop policy if exists moldes_status on public.moldes;
create policy moldes_status on public.moldes
  for update to authenticated using (true)
  with check (cortado_por is null or cortado_por = auth.uid());

-- Sem DELETE para o app: nada some por engano.

-- Fotos: bucket privado; cada pessoa só grava na própria pasta (<id>/...).
insert into storage.buckets (id, name, public)
values ('fotos', 'fotos', false)
on conflict (id) do nothing;

drop policy if exists fotos_ler on storage.objects;
create policy fotos_ler on storage.objects
  for select to authenticated using (bucket_id = 'fotos');

drop policy if exists fotos_enviar on storage.objects;
create policy fotos_enviar on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'fotos'
    and (storage.foldername(name))[1] = auth.uid()::text
  );
