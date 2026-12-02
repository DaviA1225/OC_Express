-- =====================================================================
-- OC Express / SisLog LHG — Schema cumulativo (migrations 0001 → 0081)
-- =====================================================================
--
-- Este arquivo agrega TODAS as migrations num único script IDEMPOTENTE.
-- Pode ser executado quantas vezes precisar no SQL Editor do Supabase
-- sem erro: cada CREATE usa IF NOT EXISTS, cada CREATE POLICY/TRIGGER e
-- precedido de DROP IF EXISTS, e renomes/migracoes ficam em DO blocks
-- com checagem em information_schema.
--
-- Quando criar uma migration nova em supabase/migrations/, refletir aqui.
-- ONDE colar depende do que a migration faz:
--
--   • Cria ou troca POLICY  -> ANTES da secao da 0051 (RLS/InitPlan). Ela e
--     uma varredura sobre o estado vivo: policy colada depois dela fica de
--     fora e volta a avaliar os helpers por linha. Foi o caso da 0059/0060.
--   • So DDL, sem policy    -> no fim, antes da secao "Operacional /
--     vinculos de usuario". Foi o caso da 0055.
--
-- As duas regras ja se contradisseram uma vez: o texto antigo mandava sempre
-- colar no fim, o que teria posto as policies da 0059/0060 depois da varredura.
-- Na duvida, ANTES da 0051 e sempre seguro — nada la embaixo depende de ordem.
--
-- ATENCAO — replay num remoto JA POPULADO: varios CHECK IN(...) sao re-adicionados
-- em blocos de migrations antigas. Se um bloco usar a lista ANTIGA de valores, o
-- ADD CONSTRAINT aborta (SQLSTATE 23514) contra linhas que ja usam valores novos,
-- e como o SQL Editor roda tudo em UMA transacao, da rollback de TUDO — inclusive a
-- migration nova colada no fim (sintoma: "rodou mas nada aplicou"). Por isso os
-- blocos antigos de solicitacoes.origem e eventos_portal.tipo_evento ja usam a
-- lista FINAL (superset). REGRA SEGURA: para aplicar UMA migration nova num remoto
-- vivo, rode SO o bloco isolado dela no SQL Editor do projeto REMOTO
-- (https://supabase.com/dashboard/project/pwufbvneqfyyqnmfxzyw/sql) — nao dependa
-- de replayar este arquivo inteiro.
--
-- Pelo mesmo motivo, o CHECK `solicitacoes_origem_integridade` aparece nos blocos
-- da 0018 e da 0034 ja na forma FINAL da 0054 (sem exigir `parceiro_usuario_id`):
-- a forma antiga proibia o ON DELETE SET NULL que a propria 0031 dispara, e um
-- replay a reinstalaria, quebrando de novo a exclusao de usuario do parceiro.
--
-- ATENCAO — a secao da 0051 (RLS/InitPlan) e uma VARREDURA sobre `pg_policies`,
-- ou seja, age sobre o estado vivo em vez de listar policies uma a uma. Ela tem
-- que ficar DEPOIS de toda criacao de policy deste arquivo, senao as policies
-- criadas adiante voltam avaliando os helpers por linha (regressao medida de
-- 142 ms -> 8,2 s num COUNT de log_auditoria). Policy nova daqui em diante entra
-- ANTES dessa secao.
--
-- Estrutura:
--   1. Helpers (funcoes auxiliares)
--   2. Tabelas internas (perfis, cadastros, solicitacoes, anexos, log)
--   3. Patches em colunas (frete, tipo de carga, hierarquia, pamcard, ...)
--   4. Realtime publication
--   5. Storage bucket ocs-pdf (PDFs das OCs)
--   6. Storage bucket solicitacoes-anexos (anexos)
--   7. Tabelas do Portal de Parceiros (parceiros, parceiro_*)
--   8. View clientes_publicos + portal_solicitacoes
--   9. RLS endurecida (is_interno, get_current_parceiro_id, ...)
--  10. Operacional / vinculos de usuario (opcional)
-- =====================================================================


-- =====================================================================
-- 1. Helpers genericos
-- =====================================================================

-- Limpa tabelas legadas do backend FastAPI antigo. CASCADE remove FKs.
DROP TABLE IF EXISTS ordens CASCADE;

CREATE OR REPLACE FUNCTION set_updated_at()
RETURNS TRIGGER AS $$
BEGIN
  NEW.updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql;


-- =====================================================================
-- 2. Tabelas internas
-- =====================================================================

-- ---------- perfis_usuarios ----------
CREATE TABLE IF NOT EXISTS perfis_usuarios (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL UNIQUE REFERENCES auth.users(id) ON DELETE CASCADE,
  nome_completo text NOT NULL,
  perfil text NOT NULL,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT NOW(),
  updated_at timestamptz NOT NULL DEFAULT NOW(),
  created_by uuid REFERENCES auth.users(id)
);
DROP TRIGGER IF EXISTS trg_perfis_usuarios_updated ON perfis_usuarios;
CREATE TRIGGER trg_perfis_usuarios_updated BEFORE UPDATE ON perfis_usuarios
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ---------- subcontratadas ----------
CREATE TABLE IF NOT EXISTS subcontratadas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  razao_social text NOT NULL,
  cnpj text UNIQUE,
  contato_nome text,
  contato_telefone text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT NOW(),
  updated_at timestamptz NOT NULL DEFAULT NOW(),
  created_by uuid REFERENCES auth.users(id)
);
DROP TRIGGER IF EXISTS trg_subcontratadas_updated ON subcontratadas;
CREATE TRIGGER trg_subcontratadas_updated BEFORE UPDATE ON subcontratadas
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ---------- motoristas ----------
CREATE TABLE IF NOT EXISTS motoristas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  nome_completo text NOT NULL,
  cpf text NOT NULL UNIQUE,
  rg text,
  antt text,
  telefone text,
  subcontratada_id uuid REFERENCES subcontratadas(id) ON DELETE SET NULL,
  observacoes text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT NOW(),
  updated_at timestamptz NOT NULL DEFAULT NOW(),
  created_by uuid REFERENCES auth.users(id)
);
CREATE INDEX IF NOT EXISTS idx_motoristas_cpf ON motoristas(cpf);
-- idx_motoristas_subcontratada removido: a coluna `motoristas.subcontratada_id`
-- foi dropada pela 0055 (minimizacao LGPD) e este CREATE INDEX passaria a
-- falhar num replay com "column does not exist", derrubando a transacao inteira.
-- Os indices equivalentes de veiculos/carretas/solicitacoes continuam validos.
DROP TRIGGER IF EXISTS trg_motoristas_updated ON motoristas;
CREATE TRIGGER trg_motoristas_updated BEFORE UPDATE ON motoristas
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ---------- veiculos ----------
CREATE TABLE IF NOT EXISTS veiculos (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  placa text NOT NULL UNIQUE,
  tipo text,
  subcontratada_id uuid REFERENCES subcontratadas(id) ON DELETE SET NULL,
  observacoes text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT NOW(),
  updated_at timestamptz NOT NULL DEFAULT NOW(),
  created_by uuid REFERENCES auth.users(id)
);
CREATE INDEX IF NOT EXISTS idx_veiculos_placa ON veiculos(placa);
DROP TRIGGER IF EXISTS trg_veiculos_updated ON veiculos;
CREATE TRIGGER trg_veiculos_updated BEFORE UPDATE ON veiculos
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ---------- carretas ----------
CREATE TABLE IF NOT EXISTS carretas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  placa text NOT NULL UNIQUE,
  tipo text,
  capacidade_ton numeric,
  observacoes text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT NOW(),
  updated_at timestamptz NOT NULL DEFAULT NOW(),
  created_by uuid REFERENCES auth.users(id)
);
CREATE INDEX IF NOT EXISTS idx_carretas_placa ON carretas(placa);
DROP TRIGGER IF EXISTS trg_carretas_updated ON carretas;
CREATE TRIGGER trg_carretas_updated BEFORE UPDATE ON carretas
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ---------- clientes ----------
CREATE TABLE IF NOT EXISTS clientes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  razao_social text NOT NULL,
  cnpj text,
  endereco text,
  cidade text,
  uf text,
  latitude numeric,
  longitude numeric,
  observacoes text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT NOW(),
  updated_at timestamptz NOT NULL DEFAULT NOW(),
  created_by uuid REFERENCES auth.users(id)
);
DROP TRIGGER IF EXISTS trg_clientes_updated ON clientes;
CREATE TRIGGER trg_clientes_updated BEFORE UPDATE ON clientes
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ---------- materiais ----------
CREATE TABLE IF NOT EXISTS materiais (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  nome text NOT NULL UNIQUE,
  cnpj_filial text NOT NULL,
  filial text NOT NULL,
  origem_padrao text,
  destino_padrao text,
  observacoes_padrao text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT NOW(),
  updated_at timestamptz NOT NULL DEFAULT NOW(),
  created_by uuid REFERENCES auth.users(id)
);
DROP TRIGGER IF EXISTS trg_materiais_updated ON materiais;
CREATE TRIGGER trg_materiais_updated BEFORE UPDATE ON materiais
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ---------- solicitacoes ----------
CREATE TABLE IF NOT EXISTS solicitacoes (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  numero_interno serial UNIQUE NOT NULL,
  tipo text NOT NULL CHECK (tipo IN ('carregamento', 'retorno')),
  status text NOT NULL CHECK (status IN (
    'recebida', 'em_cadastro', 'instrucao_emitida',
    'oc_gerada', 'oc_enviada', 'finalizada', 'cancelada'
  )) DEFAULT 'recebida',
  solicitante_nome text,
  solicitante_telefone text,
  motorista_id uuid REFERENCES motoristas(id) ON DELETE SET NULL,
  veiculo_id uuid REFERENCES veiculos(id) ON DELETE SET NULL,
  carreta_id uuid REFERENCES carretas(id) ON DELETE SET NULL,
  cliente_id uuid REFERENCES clientes(id) ON DELETE SET NULL,
  material_id uuid REFERENCES materiais(id) ON DELETE SET NULL,
  numero_instrucao text,
  observacoes text,
  atendente_id uuid REFERENCES auth.users(id),
  pdf_url text,
  enviada_em timestamptz,
  finalizada_em timestamptz,
  cte_emitido boolean NOT NULL DEFAULT false,
  mdfe_emitido boolean NOT NULL DEFAULT false,
  vale_pedagio boolean NOT NULL DEFAULT false,
  documentado_por uuid REFERENCES auth.users(id),
  documentado_em timestamptz,
  created_at timestamptz NOT NULL DEFAULT NOW(),
  updated_at timestamptz NOT NULL DEFAULT NOW(),
  created_by uuid REFERENCES auth.users(id)
);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_status ON solicitacoes(status);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_tipo ON solicitacoes(tipo);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_atendente ON solicitacoes(atendente_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_created_at ON solicitacoes(created_at DESC);
DROP TRIGGER IF EXISTS trg_solicitacoes_updated ON solicitacoes;
CREATE TRIGGER trg_solicitacoes_updated BEFORE UPDATE ON solicitacoes
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- ---------- log_auditoria + trigger ----------
CREATE TABLE IF NOT EXISTS log_auditoria (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  usuario_id uuid REFERENCES auth.users(id),
  acao text NOT NULL,
  tabela text NOT NULL,
  registro_id uuid,
  dados_antes jsonb,
  dados_depois jsonb,
  created_at timestamptz NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_log_auditoria_tabela ON log_auditoria(tabela);
CREATE INDEX IF NOT EXISTS idx_log_auditoria_usuario ON log_auditoria(usuario_id);
CREATE INDEX IF NOT EXISTS idx_log_auditoria_created_at ON log_auditoria(created_at DESC);

CREATE OR REPLACE FUNCTION audit_trigger()
RETURNS TRIGGER AS $$
DECLARE
  v_user uuid;
BEGIN
  BEGIN
    v_user := auth.uid();
  EXCEPTION WHEN OTHERS THEN
    v_user := NULL;
  END;

  IF (TG_OP = 'INSERT') THEN
    INSERT INTO log_auditoria (usuario_id, acao, tabela, registro_id, dados_depois)
    VALUES (v_user, 'INSERT', TG_TABLE_NAME, NEW.id, to_jsonb(NEW));
    RETURN NEW;
  ELSIF (TG_OP = 'UPDATE') THEN
    INSERT INTO log_auditoria (usuario_id, acao, tabela, registro_id, dados_antes, dados_depois)
    VALUES (v_user, 'UPDATE', TG_TABLE_NAME, NEW.id, to_jsonb(OLD), to_jsonb(NEW));
    RETURN NEW;
  ELSIF (TG_OP = 'DELETE') THEN
    INSERT INTO log_auditoria (usuario_id, acao, tabela, registro_id, dados_antes)
    VALUES (v_user, 'DELETE', TG_TABLE_NAME, OLD.id, to_jsonb(OLD));
    RETURN OLD;
  END IF;
  RETURN NULL;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp;

-- 7 audit triggers nas tabelas internas
DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT unnest(ARRAY[
    'solicitacoes','motoristas','veiculos','carretas','clientes','materiais','subcontratadas'
  ]) LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS %I ON %I', 'aud_' || t, t);
    EXECUTE format('CREATE TRIGGER %I AFTER INSERT OR UPDATE OR DELETE ON %I FOR EACH ROW EXECUTE FUNCTION audit_trigger()', 'aud_' || t, t);
  END LOOP;
END $$;


-- =====================================================================
-- 3. Patches em colunas (migrations 0003 - 0016)
-- =====================================================================

-- 0003 — carretas.subcontratada_id
ALTER TABLE carretas
  ADD COLUMN IF NOT EXISTS subcontratada_id uuid REFERENCES subcontratadas(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_carretas_subcontratada ON carretas(subcontratada_id);

-- 0004 — clientes.frete_ton + liberado
ALTER TABLE clientes
  ADD COLUMN IF NOT EXISTS frete_ton numeric,
  ADD COLUMN IF NOT EXISTS liberado boolean NOT NULL DEFAULT true;

-- 0005 — clientes.aceita_cacamba + aceita_graneleiro
ALTER TABLE clientes
  ADD COLUMN IF NOT EXISTS aceita_cacamba boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS aceita_graneleiro boolean NOT NULL DEFAULT true;

-- 0006 — clientes.frete_cacamba + frete_graneleiro (substitui frete_ton)
ALTER TABLE clientes
  ADD COLUMN IF NOT EXISTS frete_cacamba numeric,
  ADD COLUMN IF NOT EXISTS frete_graneleiro numeric;
UPDATE clientes
   SET frete_cacamba    = COALESCE(frete_cacamba,    frete_ton),
       frete_graneleiro = COALESCE(frete_graneleiro, frete_ton)
 WHERE frete_ton IS NOT NULL;

-- 0007 — subcontratadas: cnpj -> documento + tipo_pessoa (PF/PJ)
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public'
       AND table_name   = 'subcontratadas'
       AND column_name  = 'cnpj'
  ) THEN
    ALTER TABLE subcontratadas RENAME COLUMN cnpj TO documento;
  END IF;
END $$;
ALTER TABLE subcontratadas
  ADD COLUMN IF NOT EXISTS tipo_pessoa text;
ALTER TABLE subcontratadas
  DROP CONSTRAINT IF EXISTS subcontratadas_tipo_pessoa_check;
ALTER TABLE subcontratadas
  ADD CONSTRAINT subcontratadas_tipo_pessoa_check
  CHECK (tipo_pessoa IS NULL OR tipo_pessoa IN ('PF', 'PJ'));

-- 0008 — solicitacoes: material_subtipo + local_carregamento + validades
ALTER TABLE solicitacoes
  ADD COLUMN IF NOT EXISTS material_subtipo text,
  ADD COLUMN IF NOT EXISTS local_carregamento text,
  ADD COLUMN IF NOT EXISTS validade_inicio date,
  ADD COLUMN IF NOT EXISTS validade_fim date;
ALTER TABLE solicitacoes
  DROP CONSTRAINT IF EXISTS solicitacoes_material_subtipo_check;
ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_material_subtipo_check
  CHECK (material_subtipo IS NULL OR material_subtipo IN ('SINTER', 'HEMATITA', 'LUMP'));

-- 0009 — solicitacoes.subcontratada_id
ALTER TABLE solicitacoes
  ADD COLUMN IF NOT EXISTS subcontratada_id uuid REFERENCES subcontratadas(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_solicitacoes_subcontratada ON solicitacoes(subcontratada_id);

-- 0010 — cargas_retorno
CREATE TABLE IF NOT EXISTS cargas_retorno (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  cliente_id uuid NOT NULL REFERENCES clientes(id) ON DELETE CASCADE,
  local_carregamento text NOT NULL,
  observacoes text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT NOW(),
  updated_at timestamptz NOT NULL DEFAULT NOW(),
  created_by uuid REFERENCES auth.users(id)
);
CREATE INDEX IF NOT EXISTS idx_cargas_retorno_cliente ON cargas_retorno(cliente_id);
DROP TRIGGER IF EXISTS trg_cargas_retorno_updated ON cargas_retorno;
CREATE TRIGGER trg_cargas_retorno_updated BEFORE UPDATE ON cargas_retorno
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();
DROP TRIGGER IF EXISTS aud_cargas_retorno ON cargas_retorno;
CREATE TRIGGER aud_cargas_retorno AFTER INSERT OR UPDATE OR DELETE ON cargas_retorno
  FOR EACH ROW EXECUTE FUNCTION audit_trigger();

-- 0011 — clientes.cliente_minerio + cliente_retorno
ALTER TABLE clientes
  ADD COLUMN IF NOT EXISTS cliente_minerio boolean NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS cliente_retorno boolean NOT NULL DEFAULT false;
CREATE INDEX IF NOT EXISTS idx_clientes_cliente_minerio ON clientes(cliente_minerio) WHERE cliente_minerio = true;
CREATE INDEX IF NOT EXISTS idx_clientes_cliente_retorno ON clientes(cliente_retorno) WHERE cliente_retorno = true;

-- 0012 — perfis_usuarios: nova hierarquia (5 niveis)
ALTER TABLE perfis_usuarios
  DROP CONSTRAINT IF EXISTS perfis_usuarios_perfil_check;
UPDATE perfis_usuarios SET perfil = 'assistente' WHERE perfil = 'atendente';
UPDATE perfis_usuarios SET perfil = 'analista'   WHERE perfil = 'documentacao';
ALTER TABLE perfis_usuarios
  ADD CONSTRAINT perfis_usuarios_perfil_check
  CHECK (perfil IN ('admin', 'gerente', 'supervisor', 'analista', 'assistente', 'painel_tv'));  -- lista FINAL (0079)

-- 0015 — materiais.requer_instrucao
ALTER TABLE materiais
  ADD COLUMN IF NOT EXISTS requer_instrucao boolean NOT NULL DEFAULT true;

-- 0016 — solicitacoes: pamcard (status + numero + providenciado) + origem
ALTER TABLE solicitacoes DROP COLUMN IF EXISTS pamcard;
ALTER TABLE solicitacoes
  ADD COLUMN IF NOT EXISTS pamcard_status text NOT NULL DEFAULT 'nao_tem_cartao',
  ADD COLUMN IF NOT EXISTS pamcard_numero text,
  ADD COLUMN IF NOT EXISTS pamcard_providenciado_em timestamptz,
  ADD COLUMN IF NOT EXISTS pamcard_providenciado_por uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS origem text NOT NULL DEFAULT 'interno';
ALTER TABLE solicitacoes
  DROP CONSTRAINT IF EXISTS solicitacoes_pamcard_status_check;
ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_pamcard_status_check
  CHECK (pamcard_status IN ('tem_cartao', 'nao_tem_cartao', 'nao_necessario'));
ALTER TABLE solicitacoes
  DROP CONSTRAINT IF EXISTS solicitacoes_origem_check;
ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_origem_check
  -- Lista FINAL (inclui 'whatsapp', migration 0032) mesmo neste bloco antigo:
  -- num remoto ja populado, re-adicionar a lista curta abortaria (23514) se
  -- houvesse linhas 'whatsapp'/'email'. Superset mantem o replay seguro.
  CHECK (origem IN ('interno', 'parceiro', 'email', 'whatsapp'));
ALTER TABLE solicitacoes
  DROP CONSTRAINT IF EXISTS solicitacoes_pamcard_numero_quando_tem;
ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_pamcard_numero_quando_tem
  CHECK (
    (pamcard_status = 'tem_cartao'
      AND pamcard_numero IS NOT NULL
      AND pamcard_numero ~ '^[0-9]{10,16}$')
    OR
    (pamcard_status IN ('nao_tem_cartao', 'nao_necessario') AND pamcard_numero IS NULL)
  );
CREATE INDEX IF NOT EXISTS idx_solicitacoes_pamcard_pendente
  ON solicitacoes (pamcard_status, pamcard_providenciado_em)
  WHERE pamcard_status = 'nao_tem_cartao' AND pamcard_providenciado_em IS NULL;
CREATE INDEX IF NOT EXISTS idx_solicitacoes_origem ON solicitacoes (origem);


-- =====================================================================
-- 4. Realtime publication (0013)
-- =====================================================================

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'solicitacoes'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE solicitacoes;
  END IF;
END $$;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'cargas_retorno'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE cargas_retorno;
  END IF;
END $$;


-- =====================================================================
-- 5. Storage bucket ocs-pdf (PDFs das OCs)
-- =====================================================================

INSERT INTO storage.buckets (id, name, public)
VALUES ('ocs-pdf', 'ocs-pdf', true)
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS "ocs_pdf_select" ON storage.objects;
DROP POLICY IF EXISTS "ocs_pdf_insert" ON storage.objects;
DROP POLICY IF EXISTS "ocs_pdf_update" ON storage.objects;
DROP POLICY IF EXISTS "ocs_pdf_delete" ON storage.objects;
CREATE POLICY "ocs_pdf_select" ON storage.objects FOR SELECT TO authenticated USING (bucket_id = 'ocs-pdf');
CREATE POLICY "ocs_pdf_insert" ON storage.objects FOR INSERT TO authenticated WITH CHECK (bucket_id = 'ocs-pdf');
CREATE POLICY "ocs_pdf_update" ON storage.objects FOR UPDATE TO authenticated USING (bucket_id = 'ocs-pdf');
CREATE POLICY "ocs_pdf_delete" ON storage.objects FOR DELETE TO authenticated USING (bucket_id = 'ocs-pdf');


-- =====================================================================
-- 6. solicitacao_anexos + bucket solicitacoes-anexos (0014)
-- =====================================================================
-- Bucket privado, URLs assinadas. As policies finais (apertadas) sao
-- definidas na secao 9 (after-portal).

CREATE TABLE IF NOT EXISTS solicitacao_anexos (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  solicitacao_id uuid NOT NULL REFERENCES solicitacoes(id) ON DELETE CASCADE,
  filename text NOT NULL,
  storage_path text NOT NULL UNIQUE,
  mime_type text,
  size_bytes integer,
  uploaded_by uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT NOW(),
  updated_at timestamptz NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_solicitacao_anexos_solicitacao ON solicitacao_anexos(solicitacao_id);

DROP TRIGGER IF EXISTS trg_solicitacao_anexos_updated ON solicitacao_anexos;
CREATE TRIGGER trg_solicitacao_anexos_updated BEFORE UPDATE ON solicitacao_anexos
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();
DROP TRIGGER IF EXISTS aud_solicitacao_anexos ON solicitacao_anexos;
CREATE TRIGGER aud_solicitacao_anexos AFTER INSERT OR UPDATE OR DELETE ON solicitacao_anexos
  FOR EACH ROW EXECUTE FUNCTION audit_trigger();

INSERT INTO storage.buckets (id, name, public)
VALUES ('solicitacoes-anexos', 'solicitacoes-anexos', false)
ON CONFLICT (id) DO NOTHING;


-- =====================================================================
-- 7. View clientes_publicos (0017) — Portal de Parceiros / Bloco 1
-- =====================================================================
-- View SECURITY DEFINER: o portal le clientes ativos sem ver dados
-- comerciais (frete, liberado, observacoes).

CREATE OR REPLACE VIEW clientes_publicos
WITH (security_invoker = false) AS
SELECT id, razao_social, cidade, uf
FROM clientes
WHERE ativo = true;

-- 0072 — mesma revogacao do bloco da 0062, repetida aqui porque este CREATE
-- tambem faz a view nascer (e nascer legivel pelo anon) num banco novo.
REVOKE ALL ON clientes_publicos FROM anon;
REVOKE ALL ON clientes_publicos FROM public;
GRANT SELECT ON clientes_publicos TO authenticated;

COMMENT ON VIEW clientes_publicos IS
  'Clientes ativos com colunas seguras para o Portal de Parceiros. '
  'Nunca expor dados comerciais (frete, liberado, observacoes).';


-- =====================================================================
-- 8. Tabelas do Portal de Parceiros (0018 + 0019)
-- =====================================================================

CREATE TABLE IF NOT EXISTS parceiros (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  razao_social text NOT NULL,
  cnpj text UNIQUE NOT NULL,
  contato_principal_nome text,
  contato_principal_telefone text,
  contato_principal_email text,
  codigo_interno text UNIQUE,
  ativo boolean NOT NULL DEFAULT true,
  observacoes_internas text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id)
);

CREATE TABLE IF NOT EXISTS parceiro_usuarios (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid UNIQUE NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  parceiro_id uuid NOT NULL REFERENCES parceiros(id) ON DELETE CASCADE,
  nome_completo text NOT NULL,
  email text NOT NULL,
  perfil text NOT NULL CHECK (perfil IN ('admin_parceiro', 'operador_parceiro')),
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id)
);

-- Tabela criada com `cnpj` (0018); a 0019 renomeia para `documento`. O
-- IF NOT EXISTS pula a criacao na reexecucao apos a 0019.
CREATE TABLE IF NOT EXISTS parceiro_subcontratadas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parceiro_id uuid NOT NULL REFERENCES parceiros(id) ON DELETE CASCADE,
  razao_social text NOT NULL,
  cnpj text,
  contato_nome text,
  contato_telefone text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id)
);

CREATE TABLE IF NOT EXISTS parceiro_motoristas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parceiro_id uuid NOT NULL REFERENCES parceiros(id) ON DELETE CASCADE,
  nome_completo text NOT NULL,
  cpf text NOT NULL,
  rg text,
  antt text,
  telefone text,
  subcontratada_parceiro_id uuid REFERENCES parceiro_subcontratadas(id) ON DELETE SET NULL,
  observacoes text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id),
  UNIQUE (parceiro_id, cpf)
);

CREATE TABLE IF NOT EXISTS parceiro_veiculos (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parceiro_id uuid NOT NULL REFERENCES parceiros(id) ON DELETE CASCADE,
  placa text NOT NULL,
  tipo text,
  subcontratada_parceiro_id uuid REFERENCES parceiro_subcontratadas(id) ON DELETE SET NULL,
  observacoes text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id),
  UNIQUE (parceiro_id, placa)
);

CREATE TABLE IF NOT EXISTS parceiro_carretas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parceiro_id uuid NOT NULL REFERENCES parceiros(id) ON DELETE CASCADE,
  placa text NOT NULL,
  tipo text,
  capacidade_ton numeric,
  observacoes text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id),
  UNIQUE (parceiro_id, placa)
);

CREATE INDEX IF NOT EXISTS idx_parceiro_usuarios_parceiro ON parceiro_usuarios(parceiro_id);
CREATE INDEX IF NOT EXISTS idx_parceiro_subcontratadas_parceiro ON parceiro_subcontratadas(parceiro_id);
CREATE INDEX IF NOT EXISTS idx_parceiro_motoristas_parceiro ON parceiro_motoristas(parceiro_id);
CREATE INDEX IF NOT EXISTS idx_parceiro_veiculos_parceiro ON parceiro_veiculos(parceiro_id);
CREATE INDEX IF NOT EXISTS idx_parceiro_carretas_parceiro ON parceiro_carretas(parceiro_id);

-- 0019 — parceiro_subcontratadas: cnpj -> documento + tipo_pessoa
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public'
       AND table_name   = 'parceiro_subcontratadas'
       AND column_name  = 'cnpj'
  ) AND NOT EXISTS (
    SELECT 1 FROM information_schema.columns
     WHERE table_schema = 'public'
       AND table_name   = 'parceiro_subcontratadas'
       AND column_name  = 'documento'
  ) THEN
    ALTER TABLE public.parceiro_subcontratadas RENAME COLUMN cnpj TO documento;
  END IF;
END $$;

ALTER TABLE parceiro_subcontratadas
  ADD COLUMN IF NOT EXISTS tipo_pessoa text;
ALTER TABLE parceiro_subcontratadas
  DROP CONSTRAINT IF EXISTS parceiro_subcontratadas_tipo_pessoa_check;
ALTER TABLE parceiro_subcontratadas
  ADD CONSTRAINT parceiro_subcontratadas_tipo_pessoa_check
  CHECK (tipo_pessoa IS NULL OR tipo_pessoa IN ('PF','PJ'));

-- Backfill tipo_pessoa pelas linhas existentes (11 digitos = PF, 14 = PJ).
UPDATE parceiro_subcontratadas
   SET tipo_pessoa = CASE length(regexp_replace(coalesce(documento,''), '\D', '', 'g'))
                       WHEN 11 THEN 'PF'
                       WHEN 14 THEN 'PJ'
                       ELSE tipo_pessoa
                     END
 WHERE tipo_pessoa IS NULL AND documento IS NOT NULL;

-- Troca o unique index — de (parceiro_id, cnpj) para (parceiro_id, documento).
DROP INDEX IF EXISTS public.uq_parceiro_subcontratadas_cnpj;
CREATE UNIQUE INDEX IF NOT EXISTS uq_parceiro_subcontratadas_documento
  ON parceiro_subcontratadas (parceiro_id, documento)
  WHERE documento IS NOT NULL;

-- 0019 — parceiro_carretas.subcontratada_parceiro_id (FK + index)
ALTER TABLE parceiro_carretas
  ADD COLUMN IF NOT EXISTS subcontratada_parceiro_id uuid;
ALTER TABLE parceiro_carretas
  DROP CONSTRAINT IF EXISTS parceiro_carretas_subcontratada_parceiro_id_fkey;
ALTER TABLE parceiro_carretas
  ADD CONSTRAINT parceiro_carretas_subcontratada_parceiro_id_fkey
  FOREIGN KEY (subcontratada_parceiro_id)
  REFERENCES parceiro_subcontratadas(id) ON DELETE SET NULL;
CREATE INDEX IF NOT EXISTS idx_parceiro_carretas_subcontratada
  ON parceiro_carretas (subcontratada_parceiro_id);

-- 0018 — triggers (updated_at + auditoria) nas tabelas parceiro_*
DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT unnest(ARRAY[
    'parceiros','parceiro_usuarios','parceiro_subcontratadas',
    'parceiro_motoristas','parceiro_veiculos','parceiro_carretas'
  ]) LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS %I ON %I', 'trg_' || t || '_updated', t);
    EXECUTE format('CREATE TRIGGER %I BEFORE UPDATE ON %I FOR EACH ROW EXECUTE FUNCTION set_updated_at()', 'trg_' || t || '_updated', t);
    EXECUTE format('DROP TRIGGER IF EXISTS %I ON %I', 'aud_' || t, t);
    EXECUTE format('CREATE TRIGGER %I AFTER INSERT OR UPDATE OR DELETE ON %I FOR EACH ROW EXECUTE FUNCTION audit_trigger()', 'aud_' || t, t);
  END LOOP;
END $$;

-- 0018 — vinculo do parceiro em solicitacoes
ALTER TABLE solicitacoes
  ADD COLUMN IF NOT EXISTS parceiro_id uuid REFERENCES parceiros(id),
  ADD COLUMN IF NOT EXISTS parceiro_usuario_id uuid REFERENCES parceiro_usuarios(id),
  ADD COLUMN IF NOT EXISTS parceiro_motorista_id uuid REFERENCES parceiro_motoristas(id),
  ADD COLUMN IF NOT EXISTS parceiro_veiculo_id uuid REFERENCES parceiro_veiculos(id),
  ADD COLUMN IF NOT EXISTS parceiro_carreta_id uuid REFERENCES parceiro_carretas(id),
  ADD COLUMN IF NOT EXISTS parceiro_subcontratada_id uuid REFERENCES parceiro_subcontratadas(id),
  ADD COLUMN IF NOT EXISTS observacoes_internas text;
CREATE INDEX IF NOT EXISTS idx_solicitacoes_parceiro ON solicitacoes(parceiro_id);

ALTER TABLE solicitacoes
  DROP CONSTRAINT IF EXISTS solicitacoes_material_obrigatorio_apos_cadastro;
-- Forma FINAL da 0076: o retorno deixou de ser isento (o parceiro abre retorno
-- sem material desde a 0075). Replayar a forma antiga reabriria o furo.
ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_material_obrigatorio_apos_cadastro
  CHECK (
    status IN ('recebida', 'cancelada')
    OR material_id IS NOT NULL
  );

-- `parceiro_usuario_id IS NOT NULL` NAO entra aqui, embora a 0018 original
-- exigisse: ver a 0054 no fim do arquivo. A forma antiga proibia o ON DELETE
-- SET NULL da 0031 e travava a exclusao de usuario do parceiro; a presenca no
-- INSERT e garantida pelo trigger da 0047/0054.
ALTER TABLE solicitacoes
  DROP CONSTRAINT IF EXISTS solicitacoes_origem_integridade;
ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_origem_integridade
  CHECK (
    (origem = 'parceiro'
      AND parceiro_id IS NOT NULL
      AND parceiro_motorista_id IS NOT NULL
      AND parceiro_veiculo_id IS NOT NULL
      AND motorista_id IS NULL
      AND veiculo_id IS NULL
      AND carreta_id IS NULL
      AND subcontratada_id IS NULL)
    OR
    (origem <> 'parceiro'
      AND parceiro_id IS NULL
      AND parceiro_usuario_id IS NULL
      AND parceiro_motorista_id IS NULL
      AND parceiro_veiculo_id IS NULL
      AND parceiro_carreta_id IS NULL
      AND parceiro_subcontratada_id IS NULL)
  ) NOT VALID;


-- =====================================================================
-- 9. RLS — funcoes auxiliares + policies finais (0018 + 0020)
-- =====================================================================

-- ---------- Funcoes auxiliares (SECURITY DEFINER) ----------

CREATE OR REPLACE FUNCTION get_current_parceiro_id()
RETURNS uuid
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp
AS $$
  SELECT parceiro_id FROM parceiro_usuarios
  WHERE user_id = auth.uid() AND ativo = true
  LIMIT 1;
$$;

CREATE OR REPLACE FUNCTION is_interno()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM perfis_usuarios
    WHERE user_id = auth.uid() AND ativo = true
  );
$$;

CREATE OR REPLACE FUNCTION is_admin_parceiro()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM parceiro_usuarios
    WHERE user_id = auth.uid() AND perfil = 'admin_parceiro' AND ativo = true
  );
$$;

CREATE OR REPLACE FUNCTION solicitacao_pertence_ao_parceiro_logado(p_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM solicitacoes
     WHERE id = p_id
       AND origem = 'parceiro'
       AND parceiro_id = get_current_parceiro_id()
  );
$$;

CREATE OR REPLACE FUNCTION storage_anexo_pertence_ao_parceiro_logado(p_name text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM solicitacoes
     WHERE id::text = split_part(p_name, '/', 1)
       AND origem = 'parceiro'
       AND parceiro_id = get_current_parceiro_id()
  );
$$;

-- ---------- RLS: tabelas internas restritas a is_interno() ----------
-- Substitui as policies permissivas "USING (true)" do schema base.

DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT unnest(ARRAY[
    'perfis_usuarios','subcontratadas','motoristas','veiculos','carretas',
    'clientes','materiais','cargas_retorno','solicitacao_anexos'
  ]) LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_select', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_insert', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_update', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_delete', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR SELECT TO authenticated USING (is_interno())', t || '_select', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR INSERT TO authenticated WITH CHECK (is_interno())', t || '_insert', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR UPDATE TO authenticated USING (is_interno()) WITH CHECK (is_interno())', t || '_update', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR DELETE TO authenticated USING (is_interno())', t || '_delete', t);
  END LOOP;
END $$;

-- log_auditoria: leitura interna; INSERT aberto p/ trigger funcionar para parceiros.
ALTER TABLE log_auditoria ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS log_auditoria_select ON log_auditoria;
DROP POLICY IF EXISTS log_auditoria_insert ON log_auditoria;
DROP POLICY IF EXISTS log_auditoria_update ON log_auditoria;
DROP POLICY IF EXISTS log_auditoria_delete ON log_auditoria;
CREATE POLICY log_auditoria_select ON log_auditoria FOR SELECT TO authenticated USING (is_interno());
CREATE POLICY log_auditoria_insert ON log_auditoria FOR INSERT TO authenticated WITH CHECK (true);
CREATE POLICY log_auditoria_update ON log_auditoria FOR UPDATE TO authenticated USING (is_interno()) WITH CHECK (is_interno());
CREATE POLICY log_auditoria_delete ON log_auditoria FOR DELETE TO authenticated USING (is_interno());

-- ---------- RLS: solicitacoes (interno = tudo; parceiro = INSERT + cancela) ----------

ALTER TABLE solicitacoes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS solicitacoes_select ON solicitacoes;
DROP POLICY IF EXISTS solicitacoes_insert ON solicitacoes;
DROP POLICY IF EXISTS solicitacoes_update ON solicitacoes;
DROP POLICY IF EXISTS solicitacoes_delete ON solicitacoes;
DROP POLICY IF EXISTS solicitacoes_interno_select ON solicitacoes;
DROP POLICY IF EXISTS solicitacoes_interno_insert ON solicitacoes;
DROP POLICY IF EXISTS solicitacoes_interno_update ON solicitacoes;
DROP POLICY IF EXISTS solicitacoes_interno_delete ON solicitacoes;
DROP POLICY IF EXISTS solicitacoes_parceiro_insert ON solicitacoes;
DROP POLICY IF EXISTS solicitacoes_parceiro_cancel ON solicitacoes;

CREATE POLICY solicitacoes_interno_select ON solicitacoes FOR SELECT TO authenticated USING (is_interno());
CREATE POLICY solicitacoes_interno_insert ON solicitacoes FOR INSERT TO authenticated WITH CHECK (is_interno());
CREATE POLICY solicitacoes_interno_update ON solicitacoes FOR UPDATE TO authenticated USING (is_interno()) WITH CHECK (is_interno());
CREATE POLICY solicitacoes_interno_delete ON solicitacoes FOR DELETE TO authenticated USING (is_interno());
CREATE POLICY solicitacoes_parceiro_insert ON solicitacoes FOR INSERT TO authenticated
  WITH CHECK (origem = 'parceiro' AND parceiro_id = get_current_parceiro_id());
CREATE POLICY solicitacoes_parceiro_cancel ON solicitacoes FOR UPDATE TO authenticated
  USING (origem = 'parceiro' AND parceiro_id = get_current_parceiro_id() AND status = 'recebida')
  WITH CHECK (origem = 'parceiro' AND parceiro_id = get_current_parceiro_id());

-- ---------- RLS: parceiros e parceiro_usuarios ----------

ALTER TABLE parceiros ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS parceiros_select ON parceiros;
DROP POLICY IF EXISTS parceiros_interno_all ON parceiros;
CREATE POLICY parceiros_select ON parceiros FOR SELECT TO authenticated
  USING (id = get_current_parceiro_id() OR is_interno());
CREATE POLICY parceiros_interno_all ON parceiros FOR ALL TO authenticated
  USING (is_interno()) WITH CHECK (is_interno());

ALTER TABLE parceiro_usuarios ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS parceiro_usuarios_select ON parceiro_usuarios;
DROP POLICY IF EXISTS parceiro_usuarios_interno_all ON parceiro_usuarios;
DROP POLICY IF EXISTS parceiro_usuarios_admin_all ON parceiro_usuarios;
CREATE POLICY parceiro_usuarios_select ON parceiro_usuarios FOR SELECT TO authenticated
  USING (parceiro_id = get_current_parceiro_id() OR is_interno());
CREATE POLICY parceiro_usuarios_interno_all ON parceiro_usuarios FOR ALL TO authenticated
  USING (is_interno()) WITH CHECK (is_interno());
CREATE POLICY parceiro_usuarios_admin_all ON parceiro_usuarios FOR ALL TO authenticated
  USING (is_admin_parceiro() AND parceiro_id = get_current_parceiro_id())
  WITH CHECK (is_admin_parceiro() AND parceiro_id = get_current_parceiro_id());

-- ---------- RLS: cadastros do parceiro ----------

DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT unnest(ARRAY[
    'parceiro_motoristas','parceiro_veiculos','parceiro_carretas','parceiro_subcontratadas'
  ]) LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_parceiro_select', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_parceiro_insert', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_parceiro_update', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_interno_select', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR SELECT TO authenticated USING (parceiro_id = get_current_parceiro_id())', t || '_parceiro_select', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR INSERT TO authenticated WITH CHECK (parceiro_id = get_current_parceiro_id())', t || '_parceiro_insert', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR UPDATE TO authenticated USING (parceiro_id = get_current_parceiro_id()) WITH CHECK (parceiro_id = get_current_parceiro_id())', t || '_parceiro_update', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR SELECT TO authenticated USING (is_interno())', t || '_interno_select', t);
  END LOOP;
END $$;

-- ---------- RLS apertada de solicitacao_anexos (0020) ----------

DROP POLICY IF EXISTS solicitacao_anexos_select ON solicitacao_anexos;
DROP POLICY IF EXISTS solicitacao_anexos_insert ON solicitacao_anexos;
DROP POLICY IF EXISTS solicitacao_anexos_update ON solicitacao_anexos;
DROP POLICY IF EXISTS solicitacao_anexos_delete ON solicitacao_anexos;

CREATE POLICY solicitacao_anexos_select ON solicitacao_anexos
  FOR SELECT TO authenticated
  USING (is_interno() OR solicitacao_pertence_ao_parceiro_logado(solicitacao_id));

CREATE POLICY solicitacao_anexos_insert ON solicitacao_anexos
  FOR INSERT TO authenticated
  WITH CHECK (is_interno() OR solicitacao_pertence_ao_parceiro_logado(solicitacao_id));

CREATE POLICY solicitacao_anexos_update ON solicitacao_anexos
  FOR UPDATE TO authenticated
  USING (is_interno()) WITH CHECK (is_interno());

CREATE POLICY solicitacao_anexos_delete ON solicitacao_anexos
  FOR DELETE TO authenticated
  USING (is_interno() OR solicitacao_pertence_ao_parceiro_logado(solicitacao_id));

-- ---------- RLS apertada do bucket solicitacoes-anexos (0020) ----------

DROP POLICY IF EXISTS "solicitacoes_anexos_select" ON storage.objects;
DROP POLICY IF EXISTS "solicitacoes_anexos_insert" ON storage.objects;
DROP POLICY IF EXISTS "solicitacoes_anexos_update" ON storage.objects;
DROP POLICY IF EXISTS "solicitacoes_anexos_delete" ON storage.objects;

CREATE POLICY "solicitacoes_anexos_select" ON storage.objects
  FOR SELECT TO authenticated
  USING (
    bucket_id = 'solicitacoes-anexos' AND (
      is_interno() OR storage_anexo_pertence_ao_parceiro_logado(name)
    )
  );

CREATE POLICY "solicitacoes_anexos_insert" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'solicitacoes-anexos' AND (
      is_interno() OR storage_anexo_pertence_ao_parceiro_logado(name)
    )
  );

CREATE POLICY "solicitacoes_anexos_update" ON storage.objects
  FOR UPDATE TO authenticated
  USING (bucket_id = 'solicitacoes-anexos' AND is_interno())
  WITH CHECK (bucket_id = 'solicitacoes-anexos' AND is_interno());

CREATE POLICY "solicitacoes_anexos_delete" ON storage.objects
  FOR DELETE TO authenticated
  USING (
    bucket_id = 'solicitacoes-anexos' AND (
      is_interno() OR storage_anexo_pertence_ao_parceiro_logado(name)
    )
  );


-- =====================================================================
-- 10. View portal_solicitacoes (Bloco 1)
-- =====================================================================
-- A view e criada DEPOIS das funcoes auxiliares e dos joins parceiro_*
-- estarem disponiveis.
--
-- IMPORTANTE: usa DROP + CREATE (e nao CREATE OR REPLACE). A 0034 amplia esta
-- view com parceiro_primeira_carreta_id/parceiro_dolly_id; quando o banco ja
-- esta na 0034 e este script cumulativo roda de novo, um CREATE OR REPLACE com
-- a lista ANTIGA (menos colunas) falha com 42P16 "cannot drop columns from
-- view" e aborta a transacao inteira. O DROP IF EXISTS recria do zero a cada
-- execucao; a 0034 (no fim do arquivo) recria com a lista final.

DROP VIEW IF EXISTS portal_solicitacoes;
CREATE VIEW portal_solicitacoes
WITH (security_invoker = false) AS
SELECT id, numero_interno, tipo, status, origem,
       parceiro_id, parceiro_usuario_id, parceiro_motorista_id,
       parceiro_veiculo_id, parceiro_carreta_id, parceiro_subcontratada_id,
       cliente_id, pamcard_status, pamcard_numero,
       observacoes, created_at, enviada_em, finalizada_em
FROM solicitacoes
WHERE origem = 'parceiro' AND parceiro_id = get_current_parceiro_id();

GRANT SELECT ON portal_solicitacoes TO authenticated;

COMMENT ON VIEW portal_solicitacoes IS
  'Solicitacoes do parceiro logado, apenas com colunas seguras. O portal le '
  'por aqui; o parceiro nao tem policy de SELECT na tabela solicitacoes.';


-- =====================================================================
-- 11. eventos_portal + registrar_evento_portal (0021)
-- =====================================================================
-- Auditoria de eventos de aplicacao (login, login_falha, logout, criacao e
-- cancelamento de solicitacao no portal, troca de senha). Unico caminho de
-- escrita: funcao SECURITY DEFINER abaixo. RLS bloqueia INSERT/UPDATE/DELETE
-- direto; SELECT so para `is_interno()`.

CREATE TABLE IF NOT EXISTS eventos_portal (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tipo_evento text NOT NULL CHECK (tipo_evento IN (
    'portal_login',
    'portal_login_falha',
    'portal_logout',
    'portal_solicitacao_criada',
    'portal_solicitacao_cancelada',
    'portal_senha_alterada'
  )),
  user_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  parceiro_id uuid REFERENCES parceiros(id) ON DELETE SET NULL,
  parceiro_usuario_id uuid REFERENCES parceiro_usuarios(id) ON DELETE SET NULL,
  email_tentado text,
  solicitacao_id uuid REFERENCES solicitacoes(id) ON DELETE SET NULL,
  ip text,
  user_agent text,
  metadata jsonb,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_eventos_portal_created_at ON eventos_portal (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_eventos_portal_parceiro ON eventos_portal (parceiro_id);
CREATE INDEX IF NOT EXISTS idx_eventos_portal_tipo ON eventos_portal (tipo_evento);
CREATE INDEX IF NOT EXISTS idx_eventos_portal_user ON eventos_portal (user_id);

ALTER TABLE eventos_portal ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS eventos_portal_select ON eventos_portal;
CREATE POLICY eventos_portal_select ON eventos_portal
  FOR SELECT TO authenticated
  USING (is_interno());

CREATE OR REPLACE FUNCTION registrar_evento_portal(
  p_tipo_evento text,
  p_payload jsonb DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_pu parceiro_usuarios%ROWTYPE;
  v_parceiro_id uuid;
  v_parceiro_usuario_id uuid;
  v_email_tentado text;
  v_solicitacao_id uuid;
  v_ip text;
  v_user_agent text;
  v_metadata jsonb;
  v_id uuid;
BEGIN
  IF p_tipo_evento NOT IN (
    'portal_login', 'portal_login_falha', 'portal_logout',
    'portal_solicitacao_criada', 'portal_solicitacao_cancelada',
    'portal_senha_alterada'
  ) THEN
    RAISE EXCEPTION 'tipo_evento invalido: %', p_tipo_evento;
  END IF;

  IF p_tipo_evento = 'portal_login_falha' THEN
    v_email_tentado := p_payload->>'email_tentado';
  ELSE
    IF v_user_id IS NULL THEN
      RETURN NULL;
    END IF;
    SELECT * INTO v_pu FROM parceiro_usuarios
      WHERE user_id = v_user_id AND ativo = true
      LIMIT 1;
    IF NOT FOUND THEN
      RETURN NULL;
    END IF;
    v_parceiro_id := v_pu.parceiro_id;
    v_parceiro_usuario_id := v_pu.id;
  END IF;

  v_ip := p_payload->>'ip';
  v_user_agent := p_payload->>'user_agent';
  v_solicitacao_id := NULLIF(p_payload->>'solicitacao_id', '')::uuid;
  v_metadata := p_payload - ARRAY['email_tentado','ip','user_agent','solicitacao_id'];
  IF v_metadata = '{}'::jsonb THEN v_metadata := NULL; END IF;

  INSERT INTO eventos_portal (
    tipo_evento, user_id, parceiro_id, parceiro_usuario_id,
    email_tentado, solicitacao_id, ip, user_agent, metadata
  ) VALUES (
    p_tipo_evento, v_user_id, v_parceiro_id, v_parceiro_usuario_id,
    v_email_tentado, v_solicitacao_id, v_ip, v_user_agent, v_metadata
  )
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

GRANT EXECUTE ON FUNCTION registrar_evento_portal(text, jsonb) TO anon, authenticated;


-- 0022 — Bloco 6.4: rate limit diario por usuario do portal (50 solicitacoes/dia)
--
-- Trigger BEFORE INSERT em `solicitacoes` que conta as solicitacoes ja criadas
-- pelo `parceiro_usuario_id` no dia de calendario (America/Sao_Paulo) e
-- aborta com SQLSTATE custom 'PT429' quando ultrapassa 50. A contagem inclui
-- TODAS as solicitacoes do dia (ativas e canceladas) — criar e cancelar em
-- loop nao zera o contador.
--
-- Internos e e-mails (origem != 'parceiro') passam direto: para esses casos
-- parceiro_usuario_id vem null por constraint (0018).
--
-- A funcao usa SECURITY DEFINER para conseguir contar `solicitacoes` —
-- parceiros nao tem policy de SELECT na tabela, entao sem isso o count
-- voltaria sempre 0 e o limite nunca dispararia.
--
-- Idempotente.

CREATE OR REPLACE FUNCTION check_portal_rate_limit_diario()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_count integer;
  v_limite constant integer := 50;
BEGIN
  IF NEW.origem <> 'parceiro' OR NEW.parceiro_usuario_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT count(*)::int INTO v_count
  FROM solicitacoes
  WHERE parceiro_usuario_id = NEW.parceiro_usuario_id
    AND (created_at AT TIME ZONE 'America/Sao_Paulo')::date
        = (now()        AT TIME ZONE 'America/Sao_Paulo')::date;

  IF v_count >= v_limite THEN
    RAISE EXCEPTION
      'Limite diario de % solicitacoes por usuario atingido. Tente novamente amanha.',
      v_limite
      USING ERRCODE = 'PT429';
  END IF;

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION check_portal_rate_limit_diario() IS
  'Bloco 6.4: bloqueia INSERT em solicitacoes quando o parceiro_usuario_id ja '
  'criou 50 solicitacoes no dia (America/Sao_Paulo). SQLSTATE PT429.';

DROP TRIGGER IF EXISTS trg_solicitacoes_rate_limit_diario ON solicitacoes;
CREATE TRIGGER trg_solicitacoes_rate_limit_diario
  BEFORE INSERT ON solicitacoes
  FOR EACH ROW EXECUTE FUNCTION check_portal_rate_limit_diario();


-- 0023 — Adiciona tipo de evento `portal_usuario_convidado`
--
-- A Edge Function `convidar-parceiro-usuario` registra um evento nesse tipo
-- depois de criar o novo `parceiro_usuario`, para deixar trilha de auditoria
-- na tela /seguranca. Idempotente: o CHECK é dropado e recriado, e a função
-- é CREATE OR REPLACE.

-- ============================================================
-- 1. Ampliar o CHECK de tipo_evento
-- ============================================================

ALTER TABLE eventos_portal DROP CONSTRAINT IF EXISTS eventos_portal_tipo_evento_check;
-- Lista FINAL (inclui 'portal_solicitacao_editada' e 'portal_usuario_excluido',
-- migrations 0031/0043, e os tres de agendamento da 0061) mesmo neste bloco
-- antigo (0023): re-adicionar a lista curta num remoto ja populado aborta
-- (23514) porque ja existem linhas desses tipos, dando rollback de TODA a
-- transacao do SQL Editor. Superset = replay seguro.
ALTER TABLE eventos_portal ADD CONSTRAINT eventos_portal_tipo_evento_check
  CHECK (tipo_evento IN (
    'portal_login',
    'portal_login_falha',
    'portal_logout',
    'portal_solicitacao_criada',
    'portal_solicitacao_editada',
    'portal_solicitacao_cancelada',
    'portal_senha_alterada',
    'portal_usuario_convidado',
    'portal_usuario_excluido',
    'portal_agendamento_solicitado',
    'portal_agendamento_cancelado',
    'portal_agendamento_reagendado'
  ));

-- ============================================================
-- 2. Atualizar registrar_evento_portal — mesmo corpo, lista nova
-- ============================================================
-- Diferenças vs. 0021:
--   - Aceita 'portal_usuario_convidado' na lista de tipos válidos.
--   - O caller deste evento é interno OU admin_parceiro (ambos têm `auth.uid()`
--     válido e mapeam num parceiro_usuarios ativo OU num perfil interno).
--     Para suportar o caso "interno convida um parceiro", se o caller NÃO é
--     parceiro_usuario o evento vai sem `parceiro_*` populado por aqui —
--     a Edge Function passa `parceiro_id` no payload e quem chama a tela
--     /seguranca enxerga via metadata.
--   - Para evitar perder o `parceiro_id` no caso interno, lemos do payload
--     quando o caller não tem vínculo de parceiro_usuario.

CREATE OR REPLACE FUNCTION registrar_evento_portal(
  p_tipo_evento text,
  p_payload jsonb DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_pu parceiro_usuarios%ROWTYPE;
  v_parceiro_id uuid;
  v_parceiro_usuario_id uuid;
  v_email_tentado text;
  v_solicitacao_id uuid;
  v_ip text;
  v_user_agent text;
  v_metadata jsonb;
  v_id uuid;
BEGIN
  IF p_tipo_evento NOT IN (
    'portal_login', 'portal_login_falha', 'portal_logout',
    'portal_solicitacao_criada', 'portal_solicitacao_cancelada',
    'portal_senha_alterada', 'portal_usuario_convidado'
  ) THEN
    RAISE EXCEPTION 'tipo_evento invalido: %', p_tipo_evento;
  END IF;

  IF p_tipo_evento = 'portal_login_falha' THEN
    v_email_tentado := p_payload->>'email_tentado';
  ELSE
    IF v_user_id IS NULL THEN
      RETURN NULL;
    END IF;
    SELECT * INTO v_pu FROM parceiro_usuarios
      WHERE user_id = v_user_id AND ativo = true
      LIMIT 1;
    IF FOUND THEN
      v_parceiro_id := v_pu.parceiro_id;
      v_parceiro_usuario_id := v_pu.id;
    ELSIF p_tipo_evento = 'portal_usuario_convidado' THEN
      -- caller interno convidando: aceita parceiro_id explícito do payload
      v_parceiro_id := NULLIF(p_payload->>'parceiro_id', '')::uuid;
    ELSE
      -- demais tipos exigem vínculo de parceiro
      RETURN NULL;
    END IF;
  END IF;

  v_ip := p_payload->>'ip';
  v_user_agent := p_payload->>'user_agent';
  v_solicitacao_id := NULLIF(p_payload->>'solicitacao_id', '')::uuid;
  v_metadata := p_payload - ARRAY['email_tentado','ip','user_agent','solicitacao_id','parceiro_id'];
  IF v_metadata = '{}'::jsonb THEN v_metadata := NULL; END IF;

  INSERT INTO eventos_portal (
    tipo_evento, user_id, parceiro_id, parceiro_usuario_id,
    email_tentado, solicitacao_id, ip, user_agent, metadata
  ) VALUES (
    p_tipo_evento, v_user_id, v_parceiro_id, v_parceiro_usuario_id,
    v_email_tentado, v_solicitacao_id, v_ip, v_user_agent, v_metadata
  )
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;


-- 0024 — Busca global sem acento (unaccent)
--
-- A busca global (apps/interno/.../useGlobalSearch.ts) usava ilike direto nas
-- colunas de texto. No Postgres o ilike é case-insensitive mas SENSÍVEL a
-- acento: buscar "jose" não encontrava "josé", "graos" não achava "grãos".
--
-- Solução: um wrapper IMMUTABLE de unaccent + colunas geradas `*_unaccent`
-- nas tabelas pesquisáveis. O cliente desacentua o termo e filtra por essas
-- colunas, então a comparação fica sem acento dos dois lados.
--
-- Idempotente: extensão IF NOT EXISTS, função CREATE OR REPLACE, colunas via
-- ADD COLUMN IF NOT EXISTS. Reexecutável sem erro.

-- ============================================================
-- 1. Extensão unaccent (schema padrão de extensões no Supabase)
-- ============================================================
CREATE EXTENSION IF NOT EXISTS unaccent WITH SCHEMA extensions;

-- ============================================================
-- 2. Wrapper IMMUTABLE de unaccent
-- ============================================================
-- O unaccent() nativo é STABLE (o dicionário pode mudar), então não pode ser
-- usado em coluna gerada STORED. Fixar o dicionário explicitamente e qualificar
-- tudo pelo schema o torna determinístico o suficiente para ser IMMUTABLE.
CREATE OR REPLACE FUNCTION public.imm_unaccent(txt text)
RETURNS text
LANGUAGE sql
IMMUTABLE
PARALLEL SAFE
STRICT
AS $$
  SELECT extensions.unaccent('extensions.unaccent'::regdictionary, txt)
$$;

-- ============================================================
-- 3. Colunas geradas *_unaccent nas tabelas pesquisáveis
-- ============================================================
-- Colunas geradas STORED: herdam a RLS da própria tabela (sem policy nova) e
-- são mantidas pelo Postgres a cada INSERT/UPDATE. veiculos/carretas usam só
-- placa (sem acento) e seguem com ilike direto — não precisam de coluna nova.
ALTER TABLE clientes
  ADD COLUMN IF NOT EXISTS razao_social_unaccent text
  GENERATED ALWAYS AS (public.imm_unaccent(razao_social)) STORED;

ALTER TABLE subcontratadas
  ADD COLUMN IF NOT EXISTS razao_social_unaccent text
  GENERATED ALWAYS AS (public.imm_unaccent(razao_social)) STORED;

ALTER TABLE motoristas
  ADD COLUMN IF NOT EXISTS nome_completo_unaccent text
  GENERATED ALWAYS AS (public.imm_unaccent(nome_completo)) STORED;

ALTER TABLE materiais
  ADD COLUMN IF NOT EXISTS nome_unaccent text
  GENERATED ALWAYS AS (public.imm_unaccent(nome)) STORED;

ALTER TABLE solicitacoes
  ADD COLUMN IF NOT EXISTS solicitante_nome_unaccent text
  GENERATED ALWAYS AS (public.imm_unaccent(solicitante_nome)) STORED;


-- 0025 — RLS por perfil (endurecimento pós-testes / TODO.md)
--
-- Até aqui as tabelas internas usavam `is_interno()` para TODO o CRUD: qualquer
-- usuário interno ativo (admin, gerente, supervisor, analista, assistente) podia
-- inserir/alterar/excluir qualquer cadastro. Esta migration substitui o INSERT/
-- UPDATE/DELETE por checagem de perfil, espelhando EXATAMENTE a matriz já
-- implementada no front em `apps/interno/src/features/auth/permissions.ts`
-- (fonte de verdade). O SELECT continua liberado a todo o time interno.
--
-- Matriz (escrita):
--   operacionais (subcontratadas/motoristas/veiculos/carretas):
--                                       admin, analista, assistente
--   clientes:                           admin, gerente, supervisor, analista
--   materiais:                          admin, supervisor, analista
--   cargas_retorno:                     admin, supervisor, analista
--   perfis_usuarios:                    admin
--   log_auditoria (leitura):            admin, gerente, supervisor
--
-- Fora de escopo desta migration (mantidos como is_interno()/portal):
--   solicitacoes e solicitacao_anexos — o front já restringe a edição
--   (canEditSolicitacoes) e as policies do portal são sensíveis; tratar à parte.
--
-- Script idempotente: pode ser reexecutado sem erro.

-- ============================================================
-- 1. Helper: perfil interno do usuário logado
-- ============================================================
-- SECURITY DEFINER para ler perfis_usuarios sem disparar a própria RLS
-- (evita recursão quando usado nas policies de perfis_usuarios). Retorna NULL
-- para quem não é interno ativo — assim toda checagem de perfil reprova.

CREATE OR REPLACE FUNCTION meu_perfil_interno()
RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp
AS $$
  SELECT perfil FROM perfis_usuarios
  WHERE user_id = auth.uid() AND ativo = true
  LIMIT 1;
$$;

-- ============================================================
-- 2. Cadastros operacionais — admin, analista, assistente
-- ============================================================
-- Assistente/analista precisam criar motorista/veículo/carreta/subcontratada
-- no quick-create da Nova Solicitação, por isso seguem com escrita liberada
-- para esses perfis.

DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT unnest(ARRAY[
    'subcontratadas','motoristas','veiculos','carretas'
  ]) LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_select', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_insert', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_update', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_delete', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR SELECT TO authenticated USING (is_interno())', t || '_select', t);
    EXECUTE format($f$CREATE POLICY %I ON %I FOR INSERT TO authenticated WITH CHECK (meu_perfil_interno() IN ('admin','analista','assistente'))$f$, t || '_insert', t);
    EXECUTE format($f$CREATE POLICY %I ON %I FOR UPDATE TO authenticated USING (meu_perfil_interno() IN ('admin','analista','assistente')) WITH CHECK (meu_perfil_interno() IN ('admin','analista','assistente'))$f$, t || '_update', t);
    EXECUTE format($f$CREATE POLICY %I ON %I FOR DELETE TO authenticated USING (meu_perfil_interno() IN ('admin','analista','assistente'))$f$, t || '_delete', t);
  END LOOP;
END $$;

-- ============================================================
-- 3. clientes — admin, gerente, supervisor, analista
-- ============================================================
ALTER TABLE clientes ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS clientes_select ON clientes;
DROP POLICY IF EXISTS clientes_insert ON clientes;
DROP POLICY IF EXISTS clientes_update ON clientes;
DROP POLICY IF EXISTS clientes_delete ON clientes;
CREATE POLICY clientes_select ON clientes FOR SELECT TO authenticated USING (is_interno());
CREATE POLICY clientes_insert ON clientes FOR INSERT TO authenticated
  WITH CHECK (meu_perfil_interno() IN ('admin','gerente','supervisor','analista'));
CREATE POLICY clientes_update ON clientes FOR UPDATE TO authenticated
  USING (meu_perfil_interno() IN ('admin','gerente','supervisor','analista'))
  WITH CHECK (meu_perfil_interno() IN ('admin','gerente','supervisor','analista'));
CREATE POLICY clientes_delete ON clientes FOR DELETE TO authenticated
  USING (meu_perfil_interno() IN ('admin','gerente','supervisor','analista'));

-- ============================================================
-- 4. materiais — admin, supervisor, analista
-- ============================================================
ALTER TABLE materiais ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS materiais_select ON materiais;
DROP POLICY IF EXISTS materiais_insert ON materiais;
DROP POLICY IF EXISTS materiais_update ON materiais;
DROP POLICY IF EXISTS materiais_delete ON materiais;
CREATE POLICY materiais_select ON materiais FOR SELECT TO authenticated USING (is_interno());
CREATE POLICY materiais_insert ON materiais FOR INSERT TO authenticated
  WITH CHECK (meu_perfil_interno() IN ('admin','supervisor','analista'));
CREATE POLICY materiais_update ON materiais FOR UPDATE TO authenticated
  USING (meu_perfil_interno() IN ('admin','supervisor','analista'))
  WITH CHECK (meu_perfil_interno() IN ('admin','supervisor','analista'));
CREATE POLICY materiais_delete ON materiais FOR DELETE TO authenticated
  USING (meu_perfil_interno() IN ('admin','supervisor','analista'));

-- ============================================================
-- 5. cargas_retorno — admin, supervisor, analista
-- ============================================================
-- Nota: a 0010 deixou esta tabela em `USING (true)` e a 0018 não a endureceu,
-- então até aqui QUALQUER authenticated (inclusive parceiro externo) escrevia
-- nela. Aqui ela passa a exigir perfil interno, fechando essa brecha.
ALTER TABLE cargas_retorno ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS cargas_retorno_select ON cargas_retorno;
DROP POLICY IF EXISTS cargas_retorno_insert ON cargas_retorno;
DROP POLICY IF EXISTS cargas_retorno_update ON cargas_retorno;
DROP POLICY IF EXISTS cargas_retorno_delete ON cargas_retorno;
CREATE POLICY cargas_retorno_select ON cargas_retorno FOR SELECT TO authenticated USING (is_interno());
CREATE POLICY cargas_retorno_insert ON cargas_retorno FOR INSERT TO authenticated
  WITH CHECK (meu_perfil_interno() IN ('admin','supervisor','analista'));
CREATE POLICY cargas_retorno_update ON cargas_retorno FOR UPDATE TO authenticated
  USING (meu_perfil_interno() IN ('admin','supervisor','analista'))
  WITH CHECK (meu_perfil_interno() IN ('admin','supervisor','analista'));
CREATE POLICY cargas_retorno_delete ON cargas_retorno FOR DELETE TO authenticated
  USING (meu_perfil_interno() IN ('admin','supervisor','analista'));

-- ============================================================
-- 6. perfis_usuarios — somente admin escreve
-- ============================================================
-- SELECT segue liberado ao time interno (nomes são resolvidos em auditoria,
-- relatórios, detalhe de solicitação etc.). A edição do próprio nome pelo
-- usuário comum sai do UPDATE direto e passa pelo RPC `atualizar_meu_nome`
-- (seção 8) — assim ninguém consegue escalar o próprio `perfil` via API.
ALTER TABLE perfis_usuarios ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS perfis_usuarios_select ON perfis_usuarios;
DROP POLICY IF EXISTS perfis_usuarios_insert ON perfis_usuarios;
DROP POLICY IF EXISTS perfis_usuarios_update ON perfis_usuarios;
DROP POLICY IF EXISTS perfis_usuarios_delete ON perfis_usuarios;
CREATE POLICY perfis_usuarios_select ON perfis_usuarios FOR SELECT TO authenticated USING (is_interno());
CREATE POLICY perfis_usuarios_insert ON perfis_usuarios FOR INSERT TO authenticated
  WITH CHECK (meu_perfil_interno() = 'admin');
CREATE POLICY perfis_usuarios_update ON perfis_usuarios FOR UPDATE TO authenticated
  USING (meu_perfil_interno() = 'admin')
  WITH CHECK (meu_perfil_interno() = 'admin');
CREATE POLICY perfis_usuarios_delete ON perfis_usuarios FOR DELETE TO authenticated
  USING (meu_perfil_interno() = 'admin');

-- ============================================================
-- 7. log_auditoria — leitura só admin/gerente/supervisor
-- ============================================================
-- INSERT permanece aberto: a trigger de auditoria roda como o usuário que
-- disparou a ação (inclusive parceiros). UPDATE/DELETE travados em admin —
-- o log é, na prática, imutável.
ALTER TABLE log_auditoria ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS log_auditoria_select ON log_auditoria;
DROP POLICY IF EXISTS log_auditoria_insert ON log_auditoria;
DROP POLICY IF EXISTS log_auditoria_update ON log_auditoria;
DROP POLICY IF EXISTS log_auditoria_delete ON log_auditoria;
CREATE POLICY log_auditoria_select ON log_auditoria FOR SELECT TO authenticated
  USING (meu_perfil_interno() IN ('admin','gerente','supervisor'));
CREATE POLICY log_auditoria_insert ON log_auditoria FOR INSERT TO authenticated WITH CHECK (true);
CREATE POLICY log_auditoria_update ON log_auditoria FOR UPDATE TO authenticated
  USING (meu_perfil_interno() = 'admin') WITH CHECK (meu_perfil_interno() = 'admin');
CREATE POLICY log_auditoria_delete ON log_auditoria FOR DELETE TO authenticated
  USING (meu_perfil_interno() = 'admin');

-- ============================================================
-- 8. RPC: usuário comum altera só o próprio nome
-- ============================================================
-- Substitui o UPDATE direto que o PerfilPage fazia em perfis_usuarios. Como o
-- UPDATE agora é admin-only, sem isto o usuário comum não conseguiria editar o
-- próprio nome. A função toca SOMENTE nome_completo da própria linha — não há
-- como mexer em `perfil` ou `ativo` por aqui (sem risco de escalonamento).
CREATE OR REPLACE FUNCTION atualizar_meu_nome(novo_nome text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp
AS $$
DECLARE
  v_nome text := btrim(novo_nome);
BEGIN
  IF v_nome IS NULL OR char_length(v_nome) < 2 THEN
    RAISE EXCEPTION 'Nome inválido' USING ERRCODE = 'check_violation';
  END IF;
  UPDATE perfis_usuarios
     SET nome_completo = v_nome
   WHERE user_id = auth.uid() AND ativo = true;
END;
$$;

REVOKE ALL ON FUNCTION atualizar_meu_nome(text) FROM public;
GRANT EXECUTE ON FUNCTION atualizar_meu_nome(text) TO authenticated;


-- 0026 — Bucket ocs-pdf privado (endurecimento pós-testes / TODO.md)
--
-- O PDF da OC contém dado sensível (nome/CPF do motorista, placas, cliente).
-- Até aqui o bucket `ocs-pdf` era PÚBLICO (0001) e o front guardava a URL
-- pública permanente em `solicitacoes.pdf_url` — qualquer pessoa com o link
-- (ou adivinhando o nome do arquivo) abria o PDF sem login, para sempre.
--
-- Esta migration torna o bucket privado e restringe o acesso direto ao time
-- interno. O front passa a:
--   - guardar o PATH do arquivo em pdf_url (não mais a URL pública);
--   - gerar signed URL curto (1h) no "Abrir PDF" interno;
--   - gerar signed URL de 7 dias no momento de enviar pelo WhatsApp.
-- Signed URLs são pré-assinados: funcionam para o destinatário externo (sem
-- login) só durante a validade, e deixam de ser permanentes/adivinháveis.
--
-- Parceiros do portal NÃO acessam PDFs de OC (a view portal_solicitacoes não
-- expõe pdf_url), por isso as policies exigem apenas is_interno().
--
-- Script idempotente: pode ser reexecutado sem erro.

-- 1. Tornar o bucket privado ---------------------------------------------------
-- ATENÇÃO: em alguns projetos o role do editor SQL não é owner de
-- `storage.buckets` e este UPDATE levanta `insufficient_privilege`, o que
-- ABORTARIA a transação inteira (as policies abaixo nunca aplicariam). Por isso
-- envolvemos num bloco que tolera a falta de privilégio. Se cair no NOTICE,
-- ajuste o bucket para privado pelo Dashboard (Storage → ocs-pdf → Make private)
-- ou via Storage API: supabase.storage.updateBucket('ocs-pdf', { public: false }).
DO $$
BEGIN
  UPDATE storage.buckets SET public = false WHERE id = 'ocs-pdf';
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'Sem privilégio para alterar storage.buckets via SQL. Torne o bucket ocs-pdf privado pelo Dashboard ou Storage API.';
END $$;

-- 2. Policies do storage: somente time interno --------------------------------
-- (as policies da 0001 eram `bucket_id = 'ocs-pdf'` para qualquer authenticated)
DROP POLICY IF EXISTS "ocs_pdf_select" ON storage.objects;
DROP POLICY IF EXISTS "ocs_pdf_insert" ON storage.objects;
DROP POLICY IF EXISTS "ocs_pdf_update" ON storage.objects;
DROP POLICY IF EXISTS "ocs_pdf_delete" ON storage.objects;

CREATE POLICY "ocs_pdf_select" ON storage.objects
  FOR SELECT TO authenticated
  USING (bucket_id = 'ocs-pdf' AND is_interno());
CREATE POLICY "ocs_pdf_insert" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'ocs-pdf' AND is_interno());
CREATE POLICY "ocs_pdf_update" ON storage.objects
  FOR UPDATE TO authenticated
  USING (bucket_id = 'ocs-pdf' AND is_interno())
  WITH CHECK (bucket_id = 'ocs-pdf' AND is_interno());
CREATE POLICY "ocs_pdf_delete" ON storage.objects
  FOR DELETE TO authenticated
  USING (bucket_id = 'ocs-pdf' AND is_interno());


-- 0027 — Idempotência WhatsApp: solicitacoes.external_msg_id (TODO.md)
--
-- Pré-requisito para o futuro agente de IA do WhatsApp (docs/AGENT_CONTEXT.md):
-- ao reprocessar a mesma mensagem (retry, reenvio, replay do webhook), o agente
-- grava o ID externo da mensagem aqui e o índice único impede a 2ª inserção,
-- evitando solicitações duplicadas. Coluna nullable: solicitações criadas pela
-- equipe interna ou pelo portal seguem com external_msg_id = NULL.
--
-- Índice único PARCIAL (WHERE NOT NULL): unicidade só vale para valores
-- preenchidos; vários NULL convivem normalmente. Não exposto ao portal — a view
-- portal_solicitacoes não inclui esta coluna (metadado interno).
--
-- Script idempotente: pode ser reexecutado sem erro.

ALTER TABLE solicitacoes
  ADD COLUMN IF NOT EXISTS external_msg_id text;

CREATE UNIQUE INDEX IF NOT EXISTS uq_solicitacoes_external_msg_id
  ON solicitacoes (external_msg_id)
  WHERE external_msg_id IS NOT NULL;

COMMENT ON COLUMN solicitacoes.external_msg_id IS
  'ID da mensagem externa (ex.: WhatsApp) que originou a solicitação. Único '
  'quando preenchido — chave de idempotência para o agente de IA não duplicar '
  'mensagens reprocessadas. NULL para origem interna/portal.';


-- 0028 — Aperta o UPDATE do parceiro em solicitacoes: só cancelamento
--
-- A policy `solicitacoes_parceiro_cancel` (migration 0018) deixava o parceiro
-- dar UPDATE na própria solicitação enquanto `status='recebida'`, mas o
-- WITH CHECK só validava origem + parceiro_id — NÃO restringia o status novo
-- nem as colunas. Na prática, um parceiro com acesso direto à API podia:
--   - editar campos da própria solicitação ainda pendente (placa, cliente…);
--   - forçar o status para qualquer valor (ex.: 'oc_gerada', 'finalizada'),
--     fingindo progresso que a LHG não fez.
-- O portal nunca expôs isso (só oferece "Cancelar"), mas era uma brecha de
-- defense-in-depth.
--
-- Aqui o WITH CHECK passa a exigir `status = 'cancelada'`: combinado com o
-- USING (`status = 'recebida'`), a ÚNICA transição que o parceiro consegue é
-- recebida → cancelada. Qualquer outro UPDATE (editar campo mantendo recebida,
-- ou forçar outro status) é rejeitado (42501). O cancelamento do portal
-- (`update({ status: 'cancelada' })`) continua funcionando. O time interno usa
-- a policy `solicitacoes_interno_update` (is_interno()), intacta.
--
-- Script idempotente: pode ser reexecutado sem erro.

DROP POLICY IF EXISTS solicitacoes_parceiro_cancel ON solicitacoes;

CREATE POLICY solicitacoes_parceiro_cancel ON solicitacoes FOR UPDATE TO authenticated
  USING (
    origem = 'parceiro'
    AND parceiro_id = get_current_parceiro_id()
    AND status = 'recebida'
  )
  WITH CHECK (
    origem = 'parceiro'
    AND parceiro_id = get_current_parceiro_id()
    AND status = 'cancelada'
  );


-- 0029 — Marca quando o convite do parceiro_usuario foi aceito
--
-- Hoje o admin do parceiro convida um operador e não tem visibilidade de se
-- a pessoa já clicou no link e definiu a senha — `parceiro_usuarios.ativo` é
-- só "o admin desligou ou não", e `auth.users.last_sign_in_at` fica fora da
-- visão do parceiro (sem SELECT nas tabelas do schema auth).
--
-- Solução: coluna `convite_aceito_em timestamptz` nullable em
-- `parceiro_usuarios`, populada pelo próprio convidado via RPC quando ele
-- termina o fluxo de /aceitar-convite (depois do updateUser({password})
-- retornar OK). A UI então mostra "Aguardando" enquanto NULL e "Ativo" depois.
--
-- Backfill: para usuários que JÁ logaram pelo menos uma vez antes desta
-- migration, copia `auth.users.last_sign_in_at` (o melhor proxy disponível).
-- Para o cofundador/admin original do parceiro que foi seedado manualmente
-- sem passar pelo convite, isso garante que ele apareça como "Ativo" e não
-- "Aguardando" perpetuamente.
--
-- Idempotente: ADD COLUMN IF NOT EXISTS, UPDATE só onde NULL, CREATE OR REPLACE.

-- ============================================================
-- 1. Coluna nova
-- ============================================================

ALTER TABLE parceiro_usuarios
  ADD COLUMN IF NOT EXISTS convite_aceito_em timestamptz;

COMMENT ON COLUMN parceiro_usuarios.convite_aceito_em IS
  'Quando o convidado abriu o link e definiu a senha pela primeira vez. NULL = ainda pendente.';

-- ============================================================
-- 2. Backfill — para quem já logou alguma vez
-- ============================================================
-- Só roda em linhas onde a coluna ainda está NULL (idempotente).
-- Lê `auth.users.last_sign_in_at` — não precisa estar exatamente no momento
-- do aceite; é o melhor proxy para usuários pré-existentes.

UPDATE parceiro_usuarios pu
SET convite_aceito_em = au.last_sign_in_at
FROM auth.users au
WHERE pu.user_id = au.id
  AND pu.convite_aceito_em IS NULL
  AND au.last_sign_in_at IS NOT NULL;

-- ============================================================
-- 3. RPC marcar_meu_convite_aceito
-- ============================================================
-- SECURITY DEFINER porque o caller (parceiro_usuario recém-logado) tem
-- policy de UPDATE em parceiro_usuarios só para o próprio parceiro_id +
-- não-escalonamento de perfil — não dá pra autoaprovar via UPDATE direto
-- sem expandir a policy. Aqui o SECURITY DEFINER faz exatamente uma coisa
-- segura: marca a própria linha (filtra por auth.uid()) e só se ainda NULL.
--
-- Não recebe parâmetros: o caller é sempre "eu mesmo". Idempotente: chamar
-- duas vezes não muda nada (WHERE convite_aceito_em IS NULL).

CREATE OR REPLACE FUNCTION marcar_meu_convite_aceito()
RETURNS timestamptz
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_now timestamptz := now();
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RETURN NULL;
  END IF;

  UPDATE parceiro_usuarios
  SET convite_aceito_em = v_now
  WHERE user_id = v_uid
    AND convite_aceito_em IS NULL;

  -- Retorna o valor atual (após o UPDATE) — útil pro cliente confirmar.
  -- Se o UPDATE não pegou nada (já marcado, ou usuário não é parceiro),
  -- devolve o que já estava lá (ou NULL).
  RETURN (
    SELECT convite_aceito_em FROM parceiro_usuarios WHERE user_id = v_uid LIMIT 1
  );
END;
$$;

-- Permitir invocar via PostgREST.
GRANT EXECUTE ON FUNCTION marcar_meu_convite_aceito() TO authenticated;


-- 0030 — Filtra clientes_publicos para mostrar só clientes de minério
--
-- Regra de negócio: o parceiro externo só carrega minério. Clientes de retorno
-- (cliente_retorno=true / cliente_minerio=false) só são atendidos por motoristas
-- da própria LHG. Antes desta migration, a view clientes_publicos (0017)
-- filtrava apenas por `ativo = true`, então o select de "Cliente" no formulário
-- de Nova Solicitação do portal listava também os clientes-retorno —
-- desnecessário e confuso pro operador da transportadora.
--
-- Fix: adiciona `cliente_minerio = true` ao WHERE. Não importa se o cliente
-- também aceita retorno (cliente_retorno=true): se ele aceita minério, o
-- parceiro pode solicitar carregamento.
--
-- Colunas e GRANTs mantidos — só muda o filtro. CREATE OR REPLACE VIEW
-- funciona porque a lista de colunas é a mesma da 0017.

CREATE OR REPLACE VIEW clientes_publicos
WITH (security_invoker = false) AS
SELECT id, razao_social, cidade, uf
FROM clientes
WHERE ativo = true
  AND cliente_minerio = true;

COMMENT ON VIEW clientes_publicos IS
  'Clientes ativos de minerio com colunas seguras para o Portal de Parceiros. '
  'Clientes de retorno (cliente_minerio=false) sao filtrados — so a LHG carrega retorno.';


-- 0031 — Permite excluir definitivamente um parceiro_usuario
--
-- Cenário: usuário sai do parceiro A e vai pro parceiro B. Hoje "Desativar"
-- só seta `parceiro_usuarios.ativo=false`, mas o e-mail continua preso em
-- `auth.users` e a Edge Function `convidar-parceiro-usuario` rejeita reuso
-- (responde `email_inativo_existente`). Pra liberar o e-mail, é preciso
-- deletar a linha em `auth.users` — que cascateia em `parceiro_usuarios`
-- pelo `ON DELETE CASCADE` da FK `user_id` (migration 0018).
--
-- Bloqueio atual: `solicitacoes.parceiro_usuario_id REFERENCES
-- parceiro_usuarios(id)` foi criado SEM `ON DELETE` (default = NO ACTION),
-- então tentar apagar um usuário que já criou solicitações dispara erro de
-- FK e a transação aborta. Esta migration troca essa FK por `ON DELETE
-- SET NULL` — preserva a solicitação no histórico (rastreio interno fica
-- intacto) e só anula a referência ao usuário deletado. Mesmo padrão já
-- usado em `eventos_portal.parceiro_usuario_id` (migration 0021).
--
-- Também amplia o `tipo_evento` de `eventos_portal` com `portal_usuario_excluido`
-- (a Edge Function nova `excluir-parceiro-usuario` registra esse evento) e
-- atualiza `registrar_evento_portal` pra aceitá-lo. Mesmo modelo do interno-
-- convida-portal (`portal_usuario_convidado`): se o caller não tem vínculo
-- de parceiro, lê `parceiro_id` do payload.
--
-- Script idempotente.

-- ============================================================
-- 1. FK solicitacoes.parceiro_usuario_id → ON DELETE SET NULL
-- ============================================================
-- Reescrita: DROP CONSTRAINT + ADD CONSTRAINT. Idempotente porque o IF EXISTS
-- cobre o DROP, e o ADD usa um nome explícito (o IF NOT EXISTS na própria
-- linha não funciona para constraint; usamos DO block).

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM pg_constraint
    WHERE conname = 'solicitacoes_parceiro_usuario_id_fkey'
      AND conrelid = 'public.solicitacoes'::regclass
  ) THEN
    ALTER TABLE solicitacoes DROP CONSTRAINT solicitacoes_parceiro_usuario_id_fkey;
  END IF;
  -- Se a FK tem outro nome (raro, mas possível), o DROP acima é no-op e o ADD
  -- abaixo dá erro de duplicação. Para cobrir esse caso, dropamos qualquer FK
  -- que aponte pra parceiro_usuarios a partir dessa coluna.
  PERFORM 1 FROM pg_constraint c
    JOIN pg_attribute a ON a.attnum = ANY(c.conkey) AND a.attrelid = c.conrelid
    WHERE c.conrelid = 'public.solicitacoes'::regclass
      AND a.attname = 'parceiro_usuario_id'
      AND c.contype = 'f';
  -- (não é dropado em massa para não apagar algo inesperado; o caso normal
  -- já foi tratado acima)
END $$;

ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_parceiro_usuario_id_fkey
  FOREIGN KEY (parceiro_usuario_id)
  REFERENCES parceiro_usuarios(id)
  ON DELETE SET NULL;

-- ============================================================
-- 2. tipo_evento `portal_usuario_excluido`
-- ============================================================

ALTER TABLE eventos_portal DROP CONSTRAINT IF EXISTS eventos_portal_tipo_evento_check;
ALTER TABLE eventos_portal ADD CONSTRAINT eventos_portal_tipo_evento_check
  -- Lista FINAL (superset) tambem neste bloco intermediario: replay seguro.
  CHECK (tipo_evento IN (
    'portal_login',
    'portal_login_falha',
    'portal_logout',
    'portal_solicitacao_criada',
    'portal_solicitacao_editada',
    'portal_solicitacao_cancelada',
    'portal_senha_alterada',
    'portal_usuario_convidado',
    'portal_usuario_excluido',
    'portal_agendamento_solicitado',
    'portal_agendamento_cancelado',
    'portal_agendamento_reagendado'
  ));

-- ============================================================
-- 3. registrar_evento_portal aceitando o novo tipo
-- ============================================================
-- Mesmo corpo da 0023, só ampliando a lista de tipos válidos. Caller pode
-- ser interno OU admin_parceiro; para o caso interno (sem vínculo de parceiro)
-- lemos `parceiro_id` do payload — mesmo padrão de `portal_usuario_convidado`.

CREATE OR REPLACE FUNCTION registrar_evento_portal(
  p_tipo_evento text,
  p_payload jsonb DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_pu parceiro_usuarios%ROWTYPE;
  v_parceiro_id uuid;
  v_parceiro_usuario_id uuid;
  v_email_tentado text;
  v_solicitacao_id uuid;
  v_ip text;
  v_user_agent text;
  v_metadata jsonb;
  v_id uuid;
BEGIN
  IF p_tipo_evento NOT IN (
    'portal_login', 'portal_login_falha', 'portal_logout',
    'portal_solicitacao_criada', 'portal_solicitacao_cancelada',
    'portal_senha_alterada', 'portal_usuario_convidado',
    'portal_usuario_excluido'
  ) THEN
    RAISE EXCEPTION 'tipo_evento invalido: %', p_tipo_evento;
  END IF;

  IF p_tipo_evento = 'portal_login_falha' THEN
    v_email_tentado := p_payload->>'email_tentado';
  ELSE
    IF v_user_id IS NULL THEN
      RETURN NULL;
    END IF;
    SELECT * INTO v_pu FROM parceiro_usuarios
      WHERE user_id = v_user_id AND ativo = true
      LIMIT 1;
    IF FOUND THEN
      v_parceiro_id := v_pu.parceiro_id;
      v_parceiro_usuario_id := v_pu.id;
    ELSIF p_tipo_evento IN ('portal_usuario_convidado', 'portal_usuario_excluido') THEN
      -- caller interno: aceita parceiro_id explícito do payload
      v_parceiro_id := NULLIF(p_payload->>'parceiro_id', '')::uuid;
    ELSE
      RETURN NULL;
    END IF;
  END IF;

  v_ip := p_payload->>'ip';
  v_user_agent := p_payload->>'user_agent';
  v_solicitacao_id := NULLIF(p_payload->>'solicitacao_id', '')::uuid;
  v_metadata := p_payload - ARRAY['email_tentado','ip','user_agent','solicitacao_id','parceiro_id'];
  IF v_metadata = '{}'::jsonb THEN v_metadata := NULL; END IF;

  INSERT INTO eventos_portal (
    tipo_evento, user_id, parceiro_id, parceiro_usuario_id,
    email_tentado, solicitacao_id, ip, user_agent, metadata
  ) VALUES (
    p_tipo_evento, v_user_id, v_parceiro_id, v_parceiro_usuario_id,
    v_email_tentado, v_solicitacao_id, v_ip, v_user_agent, v_metadata
  )
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;


-- 0032 — Adiciona 'whatsapp' aos valores aceitos por solicitacoes.origem
--
-- A coluna `origem` foi criada na 0016 com CHECK IN ('interno','parceiro','email').
-- Com a entrada do agente de IA do WhatsApp (docs/AGENT_CONTEXT.md), precisamos
-- de uma 4ª categoria para distinguir o canal no filtro "Origem" da listagem e
-- na auditoria. Reaproveitar 'email' deixaria o filtro mentiroso (mensagens de
-- WhatsApp apareceriam ao filtrar e-mail).
--
-- O CHECK original foi criado inline na 0016, com nome auto-gerado pelo
-- Postgres (`solicitacoes_origem_check`). O DO block abaixo localiza e dropa
-- qualquer CHECK em `solicitacoes` cuja definição mencione `origem IN`,
-- independente do nome — isso mantém a migration reexecutável em ambientes
-- onde o nome possa variar. Depois recria com nome canônico e os 4 valores.
--
-- Script idempotente: pode ser reexecutado sem erro.

DO $$
DECLARE
  v_name text;
BEGIN
  FOR v_name IN
    SELECT conname
      FROM pg_constraint
     WHERE conrelid = 'solicitacoes'::regclass
       AND contype = 'c'
       AND pg_get_constraintdef(oid) ILIKE '%origem%IN%'
  LOOP
    EXECUTE format('ALTER TABLE solicitacoes DROP CONSTRAINT %I', v_name);
  END LOOP;
END $$;

ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_origem_check
  CHECK (origem IN ('interno', 'parceiro', 'email', 'whatsapp'));

COMMENT ON COLUMN solicitacoes.origem IS
  'Canal pelo qual a solicitação entrou no sistema: ''interno'' (equipe LHG '
  'cadastrando manualmente), ''parceiro'' (portal externo da Fase 8), ''email'' '
  '(triagem manual de e-mail) ou ''whatsapp'' (agente de IA via Meta Cloud API).';


-- 0033 — Bloqueio temporario de novas solicitacoes por parceiro
--
-- Adiciona um switch por parceiro que impede a criacao de novas solicitacoes
-- pelo portal, mantendo o login, a listagem e o download de arquivos das
-- solicitacoes ja existentes. Diferente de `parceiros.ativo=false`, que tranca
-- o portal inteiro (e tambem ja desativa os usuarios via UI), este flag e' uma
-- pausa "estou encerrando os testes" controlada pela equipe interna.
--
-- Mudancas:
--   1. Colunas `solicitacoes_bloqueadas` (bool, default false) e
--      `solicitacoes_bloqueadas_em` (timestamptz) em `parceiros`.
--   2. Trigger BEFORE INSERT em `solicitacoes` que aborta com SQLSTATE custom
--      `PT423` (Locked) quando a origem e' do parceiro e o flag esta ligado.
--      Internos/e-mail (`origem != 'parceiro'`) passam direto. Igual a
--      check_portal_rate_limit_diario, a funcao e' SECURITY DEFINER porque o
--      parceiro nao tem policy de SELECT em `solicitacoes`.
--
-- Idempotente.

-- ============================================================
-- 1. Colunas em parceiros
-- ============================================================

ALTER TABLE parceiros
  ADD COLUMN IF NOT EXISTS solicitacoes_bloqueadas boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS solicitacoes_bloqueadas_em timestamptz;

COMMENT ON COLUMN parceiros.solicitacoes_bloqueadas IS
  'Quando true, o parceiro nao consegue criar novas solicitacoes pelo portal '
  '(trigger check_parceiro_solicitacoes_bloqueadas, SQLSTATE PT423). A '
  'leitura/download de arquivos das solicitacoes existentes continua liberada.';

COMMENT ON COLUMN parceiros.solicitacoes_bloqueadas_em IS
  'Momento em que o bloqueio foi ativado (null quando solicitacoes_bloqueadas=false).';

-- ============================================================
-- 2. Trigger BEFORE INSERT em solicitacoes
-- ============================================================

CREATE OR REPLACE FUNCTION check_parceiro_solicitacoes_bloqueadas()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_bloqueado boolean;
BEGIN
  IF NEW.origem <> 'parceiro' OR NEW.parceiro_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT solicitacoes_bloqueadas INTO v_bloqueado
  FROM parceiros
  WHERE id = NEW.parceiro_id;

  IF v_bloqueado IS TRUE THEN
    RAISE EXCEPTION
      'Novas solicitacoes estao temporariamente indisponiveis para este parceiro.'
      USING ERRCODE = 'PT423';
  END IF;

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION check_parceiro_solicitacoes_bloqueadas() IS
  'Bloqueia INSERT em solicitacoes quando parceiros.solicitacoes_bloqueadas=true. '
  'SQLSTATE PT423.';

DROP TRIGGER IF EXISTS trg_solicitacoes_parceiro_bloqueado ON solicitacoes;
CREATE TRIGGER trg_solicitacoes_parceiro_bloqueado
  BEFORE INSERT ON solicitacoes
  FOR EACH ROW EXECUTE FUNCTION check_parceiro_solicitacoes_bloqueadas();


-- 0034 — Placas da composicao em ordem (ANTT): 1a carreta + dolly
--
-- A nova regulamentacao fiscal da ANTT exige que TODAS as placas da composicao
-- veicular apareçam na Ordem de Carregamento, na ordem fisica do conjunto:
--   Cavalo -> 1a Carreta -> Dolly -> Ultima Carreta
-- Hoje a solicitacao so registra Cavalo (veiculo_id) e Ultima Carreta
-- (carreta_id). Esta migration adiciona dois vinculos OPCIONAIS de carreta,
-- reaproveitando o cadastro existente de `carretas` (o dolly e' cadastrado como
-- uma carreta). Quando vazios, saem em branco na OC.
--
-- Espelha os campos no fluxo do portal (parceiro_carretas), atualiza a
-- constraint de integridade de origem e recria a view portal_solicitacoes.
--
-- Idempotente.

-- ============================================================
-- 1. Vinculos internos (cadastro de carretas)
-- ============================================================

ALTER TABLE solicitacoes
  ADD COLUMN IF NOT EXISTS primeira_carreta_id uuid REFERENCES carretas(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS dolly_id uuid REFERENCES carretas(id) ON DELETE SET NULL;

CREATE INDEX IF NOT EXISTS idx_solicitacoes_primeira_carreta ON solicitacoes(primeira_carreta_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_dolly ON solicitacoes(dolly_id);

-- ============================================================
-- 2. Vinculos do portal (cadastro do parceiro)
-- ============================================================

ALTER TABLE solicitacoes
  ADD COLUMN IF NOT EXISTS parceiro_primeira_carreta_id uuid REFERENCES parceiro_carretas(id),
  ADD COLUMN IF NOT EXISTS parceiro_dolly_id uuid REFERENCES parceiro_carretas(id);

COMMENT ON COLUMN solicitacoes.primeira_carreta_id IS
  'Placa da 1a carreta da composicao (ANTT). Opcional; FK carretas.';
COMMENT ON COLUMN solicitacoes.dolly_id IS
  'Placa do dolly da composicao (ANTT). Opcional; FK carretas (dolly cadastrado como carreta).';
COMMENT ON COLUMN solicitacoes.parceiro_primeira_carreta_id IS
  'Espelho de primeira_carreta_id no fluxo do portal (FK parceiro_carretas).';
COMMENT ON COLUMN solicitacoes.parceiro_dolly_id IS
  'Espelho de dolly_id no fluxo do portal (FK parceiro_carretas).';

-- ============================================================
-- 3. Constraint de integridade de origem (cobre os novos campos)
-- ============================================================
-- Mantem a regra da 0018: solicitacao de parceiro usa apenas referencias
-- parceiro_*; interna/e-mail nao usa nenhuma referencia parceiro_*. NOT VALID:
-- nao varre linhas legadas (todas tem os novos campos NULL).
--
-- Assim como no bloco da 0018 acima, `parceiro_usuario_id IS NOT NULL` foi
-- retirado do ramo do parceiro — forma final da 0054.

ALTER TABLE solicitacoes
  DROP CONSTRAINT IF EXISTS solicitacoes_origem_integridade;
ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_origem_integridade
  CHECK (
    (origem = 'parceiro'
      AND parceiro_id IS NOT NULL
      AND parceiro_motorista_id IS NOT NULL
      AND parceiro_veiculo_id IS NOT NULL
      AND motorista_id IS NULL
      AND veiculo_id IS NULL
      AND carreta_id IS NULL
      AND primeira_carreta_id IS NULL
      AND dolly_id IS NULL
      AND subcontratada_id IS NULL)
    OR
    (origem <> 'parceiro'
      AND parceiro_id IS NULL
      AND parceiro_usuario_id IS NULL
      AND parceiro_motorista_id IS NULL
      AND parceiro_veiculo_id IS NULL
      AND parceiro_carreta_id IS NULL
      AND parceiro_primeira_carreta_id IS NULL
      AND parceiro_dolly_id IS NULL
      AND parceiro_subcontratada_id IS NULL)
  ) NOT VALID;

-- ============================================================
-- 4. View portal_solicitacoes — expoe os novos IDs do parceiro
-- ============================================================
-- DROP + CREATE (em vez de CREATE OR REPLACE) porque o Postgres nao permite
-- inserir colunas no meio da lista via REPLACE. O portal resolve as colunas por
-- nome, entao a ordem nao importa para a aplicacao.

DROP VIEW IF EXISTS portal_solicitacoes;
CREATE VIEW portal_solicitacoes
WITH (security_invoker = false) AS
SELECT id, numero_interno, tipo, status, origem,
       parceiro_id, parceiro_usuario_id, parceiro_motorista_id,
       parceiro_veiculo_id, parceiro_carreta_id,
       parceiro_primeira_carreta_id, parceiro_dolly_id,
       parceiro_subcontratada_id,
       cliente_id, pamcard_status, pamcard_numero,
       observacoes, created_at, enviada_em, finalizada_em
FROM solicitacoes
WHERE origem = 'parceiro' AND parceiro_id = get_current_parceiro_id();

GRANT SELECT ON portal_solicitacoes TO authenticated;

COMMENT ON VIEW portal_solicitacoes IS
  'Solicitações do parceiro logado, apenas com colunas seguras. O portal lê '
  'por aqui; o parceiro não tem policy de SELECT na tabela solicitacoes.';


-- 0035 — Loop de pendência: devolver solicitação ao parceiro e receber a volta
--
-- Hoje a comunicação parceiro <-> equipe interna é de mão única: quando o
-- veículo tem uma pendência que trava a finalização, a equipe não tem como
-- "devolver" a solicitação ao parceiro, e quando o parceiro resolve nada
-- aparece no SisLog. Esta migration cria a tabela `solicitacao_pendencias`
-- como overlay sobre a solicitação (NÃO mexe no enum `solicitacoes.status`,
-- preservando a máquina de estados, SLA e timeline).
--
-- Fluxo:
--   1. Interno cria uma pendência (motivo) -> status 'aberta'.
--   2. Parceiro vê no portal (sino + banner), resolve (resposta) -> 'resolvida'.
--   3. Interno é notificado no sino e continua a finalização.
--
-- Segurança: o parceiro NÃO tem SELECT em `solicitacoes` (Bloco 1). Para o RLS
-- do parceiro funcionar sem recursão, denormalizamos `parceiro_id` na própria
-- pendência (mesmo padrão de parceiro_motoristas etc.). Um trigger BEFORE INSERT
-- preenche `parceiro_id`/`criada_por` a partir da solicitação — o cliente não
-- precisa (nem consegue forjar) esses campos.
--
-- Script idempotente: pode ser reexecutado sem erro.

-- ============================================================
-- 1. Tabela
-- ============================================================

CREATE TABLE IF NOT EXISTS solicitacao_pendencias (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  solicitacao_id uuid NOT NULL REFERENCES solicitacoes(id) ON DELETE CASCADE,
  -- Denormalizado a partir da solicitação (trigger). É a chave do RLS do parceiro.
  parceiro_id uuid NOT NULL REFERENCES parceiros(id) ON DELETE CASCADE,
  motivo text NOT NULL,
  status text NOT NULL DEFAULT 'aberta' CHECK (status IN ('aberta', 'resolvida')),
  resposta_parceiro text,
  criada_por uuid REFERENCES auth.users(id),
  resolvida_por uuid REFERENCES auth.users(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  resolvida_em timestamptz
);

CREATE INDEX IF NOT EXISTS idx_pendencias_solicitacao ON solicitacao_pendencias(solicitacao_id);
CREATE INDEX IF NOT EXISTS idx_pendencias_parceiro ON solicitacao_pendencias(parceiro_id);
CREATE INDEX IF NOT EXISTS idx_pendencias_status ON solicitacao_pendencias(status);
-- No máximo UMA pendência aberta por solicitação.
CREATE UNIQUE INDEX IF NOT EXISTS uq_pendencia_aberta_por_solicitacao
  ON solicitacao_pendencias(solicitacao_id) WHERE status = 'aberta';

-- ============================================================
-- 2. Triggers de preenchimento + updated_at + auditoria
-- ============================================================
-- BEFORE INSERT: deriva parceiro_id da solicitação (ignora o que o cliente
-- mandar) e marca criada_por = auth.uid(). Se a solicitação não for de parceiro
-- (parceiro_id NULL), o NOT NULL aborta — pendência só existe para origem
-- 'parceiro', que é o único caso onde o loop faz sentido.
CREATE OR REPLACE FUNCTION pendencia_preencher_insert()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp
AS $$
BEGIN
  SELECT parceiro_id INTO NEW.parceiro_id FROM solicitacoes WHERE id = NEW.solicitacao_id;
  NEW.criada_por := COALESCE(NEW.criada_por, auth.uid());
  NEW.status := 'aberta';
  NEW.resolvida_em := NULL;
  NEW.resolvida_por := NULL;
  RETURN NEW;
END;
$$;

-- BEFORE UPDATE: quando alguém move 'aberta' -> 'resolvida', carimba
-- resolvida_em/por no servidor (não confia no cliente).
CREATE OR REPLACE FUNCTION pendencia_carimbar_resolucao()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp
AS $$
BEGIN
  IF NEW.status = 'resolvida' AND OLD.status <> 'resolvida' THEN
    NEW.resolvida_em := now();
    NEW.resolvida_por := auth.uid();
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_pendencia_preencher ON solicitacao_pendencias;
CREATE TRIGGER trg_pendencia_preencher BEFORE INSERT ON solicitacao_pendencias
  FOR EACH ROW EXECUTE FUNCTION pendencia_preencher_insert();

DROP TRIGGER IF EXISTS trg_pendencia_resolucao ON solicitacao_pendencias;
CREATE TRIGGER trg_pendencia_resolucao BEFORE UPDATE ON solicitacao_pendencias
  FOR EACH ROW EXECUTE FUNCTION pendencia_carimbar_resolucao();

DROP TRIGGER IF EXISTS trg_pendencias_updated ON solicitacao_pendencias;
CREATE TRIGGER trg_pendencias_updated BEFORE UPDATE ON solicitacao_pendencias
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();

DROP TRIGGER IF EXISTS aud_solicitacao_pendencias ON solicitacao_pendencias;
CREATE TRIGGER aud_solicitacao_pendencias
  AFTER INSERT OR UPDATE OR DELETE ON solicitacao_pendencias
  FOR EACH ROW EXECUTE FUNCTION audit_trigger();

-- ============================================================
-- 3. RLS
-- ============================================================
-- Interno: tudo. Parceiro: lê as suas (parceiro_id) e só consegue a transição
-- 'aberta' -> 'resolvida' (resposta). Sem INSERT/DELETE pelo parceiro.

ALTER TABLE solicitacao_pendencias ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS pendencias_interno_all ON solicitacao_pendencias;
DROP POLICY IF EXISTS pendencias_parceiro_select ON solicitacao_pendencias;
DROP POLICY IF EXISTS pendencias_parceiro_resolve ON solicitacao_pendencias;

CREATE POLICY pendencias_interno_all ON solicitacao_pendencias FOR ALL TO authenticated
  USING (is_interno()) WITH CHECK (is_interno());

CREATE POLICY pendencias_parceiro_select ON solicitacao_pendencias FOR SELECT TO authenticated
  USING (parceiro_id = get_current_parceiro_id());

-- Só aberta -> resolvida. O WITH CHECK trava o status final em 'resolvida';
-- combinado com o USING (status='aberta'), a única transição possível é
-- resolver. Editar o motivo continua tecnicamente possível para o parceiro,
-- mas é inócuo (a equipe é a fonte da verdade e vê tudo); o portal só envia
-- status + resposta_parceiro.
CREATE POLICY pendencias_parceiro_resolve ON solicitacao_pendencias FOR UPDATE TO authenticated
  USING (parceiro_id = get_current_parceiro_id() AND status = 'aberta')
  WITH CHECK (parceiro_id = get_current_parceiro_id() AND status = 'resolvida');

-- ============================================================
-- 4. Realtime
-- ============================================================
-- Para que devolução/resolução apareçam ao vivo nos dois apps (igual 0013).

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_publication_tables
    WHERE pubname = 'supabase_realtime' AND tablename = 'solicitacao_pendencias'
  ) THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE solicitacao_pendencias;
  END IF;
END $$;

COMMENT ON TABLE solicitacao_pendencias IS
  'Overlay de pendências sobre a solicitação: a equipe devolve ao parceiro com '
  'um motivo (aberta) e o parceiro resolve (resolvida). Não altera '
  'solicitacoes.status. parceiro_id é denormalizado para o RLS do parceiro.';


-- 0036 — Pendência: marcar quando a equipe já viu a resposta do parceiro
--
-- Torna o aviso de "parceiro respondeu" um sinal COMPARTILHADO (pop no card da
-- solicitação) em vez de só o sino, que cada usuário apaga individualmente. O
-- pop some para todos quando alguem da equipe marca como visto. So interno
-- escreve (policy pendencias_interno_all, 0035). Idempotente.

ALTER TABLE solicitacao_pendencias
  ADD COLUMN IF NOT EXISTS vista_equipe_em timestamptz;

COMMENT ON COLUMN solicitacao_pendencias.vista_equipe_em IS
  'Quando alguem da equipe interna marcou a resposta do parceiro como vista. '
  'NULL = resolvida mas ainda nao tratada (mostra pop no card). So interno escreve.';


-- ============================================================
-- 0037 — Pamcard: opção "Não Necessário" (pagamento por outro meio)
-- ============================================================
ALTER TABLE solicitacoes
  DROP CONSTRAINT IF EXISTS solicitacoes_pamcard_status_check;
ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_pamcard_status_check
  CHECK (pamcard_status IN ('tem_cartao', 'nao_tem_cartao', 'nao_necessario'));

ALTER TABLE solicitacoes
  DROP CONSTRAINT IF EXISTS solicitacoes_pamcard_numero_quando_tem;
ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_pamcard_numero_quando_tem
  CHECK (
    (pamcard_status = 'tem_cartao'
      AND pamcard_numero IS NOT NULL
      AND pamcard_numero ~ '^[0-9]{10,16}$')
    OR
    (pamcard_status IN ('nao_tem_cartao', 'nao_necessario') AND pamcard_numero IS NULL)
  );


-- ============================================================
-- 0038 — Parceiro: documento unificado (aceita CPF ou CNPJ)
-- ============================================================
-- Renomeia parceiros.cnpj -> documento e adiciona tipo_pessoa (PF/PJ),
-- espelhando o que a 0019 fez em parceiro_subcontratadas.
do $$
begin
  if exists (
    select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'parceiros' and column_name = 'cnpj'
  ) and not exists (
    select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'parceiros' and column_name = 'documento'
  ) then
    alter table public.parceiros rename column cnpj to documento;
  end if;
end$$;

alter table public.parceiros add column if not exists tipo_pessoa text;
alter table public.parceiros drop constraint if exists parceiros_tipo_pessoa_check;
alter table public.parceiros
  add constraint parceiros_tipo_pessoa_check
  check (tipo_pessoa is null or tipo_pessoa in ('PF','PJ'));

update public.parceiros
   set tipo_pessoa = case length(regexp_replace(coalesce(documento,''), '\D', '', 'g'))
                       when 11 then 'PF'
                       when 14 then 'PJ'
                       else tipo_pessoa
                     end
 where tipo_pessoa is null and documento is not null;


-- ============================================================
-- 0039 — Portal: cadastro de cartões Pamcard (parceiro_pamcards)
-- ============================================================
CREATE TABLE IF NOT EXISTS parceiro_pamcards (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  parceiro_id uuid NOT NULL REFERENCES parceiros(id) ON DELETE CASCADE,
  numero text NOT NULL,
  apelido text,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id),
  UNIQUE (parceiro_id, numero)
);

ALTER TABLE parceiro_pamcards DROP CONSTRAINT IF EXISTS parceiro_pamcards_numero_formato;
ALTER TABLE parceiro_pamcards
  ADD CONSTRAINT parceiro_pamcards_numero_formato CHECK (numero ~ '^[0-9]{10,16}$');

CREATE INDEX IF NOT EXISTS idx_parceiro_pamcards_parceiro ON parceiro_pamcards(parceiro_id);

DROP TRIGGER IF EXISTS trg_parceiro_pamcards_updated ON parceiro_pamcards;
CREATE TRIGGER trg_parceiro_pamcards_updated
  BEFORE UPDATE ON parceiro_pamcards FOR EACH ROW EXECUTE FUNCTION set_updated_at();
DROP TRIGGER IF EXISTS aud_parceiro_pamcards ON parceiro_pamcards;
CREATE TRIGGER aud_parceiro_pamcards
  AFTER INSERT OR UPDATE OR DELETE ON parceiro_pamcards FOR EACH ROW EXECUTE FUNCTION audit_trigger();

ALTER TABLE parceiro_pamcards ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS parceiro_pamcards_parceiro_select ON parceiro_pamcards;
DROP POLICY IF EXISTS parceiro_pamcards_parceiro_insert ON parceiro_pamcards;
DROP POLICY IF EXISTS parceiro_pamcards_parceiro_update ON parceiro_pamcards;
DROP POLICY IF EXISTS parceiro_pamcards_parceiro_delete ON parceiro_pamcards;
DROP POLICY IF EXISTS parceiro_pamcards_interno_select ON parceiro_pamcards;
CREATE POLICY parceiro_pamcards_parceiro_select ON parceiro_pamcards FOR SELECT TO authenticated
  USING (parceiro_id = get_current_parceiro_id());
CREATE POLICY parceiro_pamcards_parceiro_insert ON parceiro_pamcards FOR INSERT TO authenticated
  WITH CHECK (parceiro_id = get_current_parceiro_id());
CREATE POLICY parceiro_pamcards_parceiro_update ON parceiro_pamcards FOR UPDATE TO authenticated
  USING (parceiro_id = get_current_parceiro_id()) WITH CHECK (parceiro_id = get_current_parceiro_id());
CREATE POLICY parceiro_pamcards_parceiro_delete ON parceiro_pamcards FOR DELETE TO authenticated
  USING (parceiro_id = get_current_parceiro_id());
CREATE POLICY parceiro_pamcards_interno_select ON parceiro_pamcards FOR SELECT TO authenticated
  USING (is_interno());


-- ============================================================
-- 0040 — Portal: policy de DELETE nos cadastros do parceiro
-- ============================================================
-- A 0018 (secao 8) criou so SELECT/INSERT/UPDATE; sem DELETE o botao Excluir
-- do portal era no-op. Registros em uso seguem protegidos pelas FKs de
-- solicitacoes (RESTRICT => 23503).
DO $$
DECLARE t text;
BEGIN
  FOR t IN SELECT unnest(ARRAY[
    'parceiro_motoristas','parceiro_veiculos','parceiro_carretas','parceiro_subcontratadas'
  ]) LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_parceiro_delete', t);
    EXECUTE format('CREATE POLICY %I ON %I FOR DELETE TO authenticated USING (parceiro_id = get_current_parceiro_id())', t || '_parceiro_delete', t);
  END LOOP;
END $$;


-- ============================================================
-- 0041 — Indices de performance (FKs sem indice + compostos)
-- ============================================================
-- O Postgres nao cria indice automatico em coluna de FK; estas fecham as
-- lacunas das telas quentes (joins, filtros, ordenacao) e protegem o DELETE
-- nos pais parceiro_*. Idempotente (IF NOT EXISTS / IF EXISTS).
CREATE INDEX IF NOT EXISTS idx_solicitacoes_cliente   ON solicitacoes(cliente_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_material  ON solicitacoes(material_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_motorista ON solicitacoes(motorista_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_veiculo   ON solicitacoes(veiculo_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_carreta   ON solicitacoes(carreta_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_parceiro_motorista        ON solicitacoes(parceiro_motorista_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_parceiro_veiculo          ON solicitacoes(parceiro_veiculo_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_parceiro_carreta          ON solicitacoes(parceiro_carreta_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_parceiro_primeira_carreta ON solicitacoes(parceiro_primeira_carreta_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_parceiro_dolly            ON solicitacoes(parceiro_dolly_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_parceiro_subcontratada    ON solicitacoes(parceiro_subcontratada_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_parceiro_usuario          ON solicitacoes(parceiro_usuario_id);
CREATE INDEX IF NOT EXISTS idx_solicitacoes_status_created ON solicitacoes(status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_log_auditoria_tabela_created ON log_auditoria(tabela, created_at DESC);
DROP INDEX IF EXISTS idx_log_auditoria_tabela;


-- ============================================================
-- 0042 — Seguranca: fixa search_path da audit_trigger (DEFINER)
-- ============================================================
-- audit_trigger() e SECURITY DEFINER e roda em ~20 tabelas. Sem search_path
-- fixo era vetor de hijacking (function_search_path_mutable no linter do
-- Supabase). A definicao acima ja inclui o SET; este ALTER garante a correcao
-- mesmo em bancos onde a funcao foi criada antes desta secao. Idempotente.
ALTER FUNCTION audit_trigger() SET search_path = public, pg_temp;


-- ============================================================
-- 0043 — Portal: parceiro pode EDITAR a solicitacao enquanto 'recebida'
-- ============================================================
-- A 0028 havia apertado o UPDATE do parceiro para so 'recebida -> cancelada'.
-- Aqui o WITH CHECK aceita status IN ('recebida','cancelada'): libera a edicao
-- (recebida -> recebida) mantendo o cancelamento e bloqueando forcar progresso
-- (oc_gerada/finalizada). USING segue exigindo 'recebida', entao so da pra
-- editar antes de a LHG processar — a fila e preservada. Idempotente.
DROP POLICY IF EXISTS solicitacoes_parceiro_cancel ON solicitacoes;
DROP POLICY IF EXISTS solicitacoes_parceiro_edit_cancel ON solicitacoes;
CREATE POLICY solicitacoes_parceiro_edit_cancel ON solicitacoes FOR UPDATE TO authenticated
  USING (
    origem = 'parceiro'
    AND parceiro_id = get_current_parceiro_id()
    AND status = 'recebida'
  )
  WITH CHECK (
    origem = 'parceiro'
    AND parceiro_id = get_current_parceiro_id()
    AND status IN ('recebida', 'cancelada')
  );

-- tipo_evento `portal_solicitacao_editada` (auditoria)
ALTER TABLE eventos_portal DROP CONSTRAINT IF EXISTS eventos_portal_tipo_evento_check;
ALTER TABLE eventos_portal ADD CONSTRAINT eventos_portal_tipo_evento_check
  CHECK (tipo_evento IN (
    'portal_login',
    'portal_login_falha',
    'portal_logout',
    'portal_solicitacao_criada',
    'portal_solicitacao_editada',
    'portal_solicitacao_cancelada',
    'portal_senha_alterada',
    'portal_usuario_convidado',
    'portal_usuario_excluido'
  ));

CREATE OR REPLACE FUNCTION registrar_evento_portal(
  p_tipo_evento text,
  p_payload jsonb DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_pu parceiro_usuarios%ROWTYPE;
  v_parceiro_id uuid;
  v_parceiro_usuario_id uuid;
  v_email_tentado text;
  v_solicitacao_id uuid;
  v_ip text;
  v_user_agent text;
  v_metadata jsonb;
  v_id uuid;
BEGIN
  IF p_tipo_evento NOT IN (
    'portal_login', 'portal_login_falha', 'portal_logout',
    'portal_solicitacao_criada', 'portal_solicitacao_editada',
    'portal_solicitacao_cancelada',
    'portal_senha_alterada', 'portal_usuario_convidado',
    'portal_usuario_excluido'
  ) THEN
    RAISE EXCEPTION 'tipo_evento invalido: %', p_tipo_evento;
  END IF;

  IF p_tipo_evento = 'portal_login_falha' THEN
    v_email_tentado := p_payload->>'email_tentado';
  ELSE
    IF v_user_id IS NULL THEN
      RETURN NULL;
    END IF;
    SELECT * INTO v_pu FROM parceiro_usuarios
      WHERE user_id = v_user_id AND ativo = true
      LIMIT 1;
    IF FOUND THEN
      v_parceiro_id := v_pu.parceiro_id;
      v_parceiro_usuario_id := v_pu.id;
    ELSIF p_tipo_evento IN ('portal_usuario_convidado', 'portal_usuario_excluido') THEN
      v_parceiro_id := NULLIF(p_payload->>'parceiro_id', '')::uuid;
    ELSE
      RETURN NULL;
    END IF;
  END IF;

  v_ip := p_payload->>'ip';
  v_user_agent := p_payload->>'user_agent';
  v_solicitacao_id := NULLIF(p_payload->>'solicitacao_id', '')::uuid;
  v_metadata := p_payload - ARRAY['email_tentado','ip','user_agent','solicitacao_id','parceiro_id'];
  IF v_metadata = '{}'::jsonb THEN v_metadata := NULL; END IF;

  INSERT INTO eventos_portal (
    tipo_evento, user_id, parceiro_id, parceiro_usuario_id,
    email_tentado, solicitacao_id, ip, user_agent, metadata
  ) VALUES (
    p_tipo_evento, v_user_id, v_parceiro_id, v_parceiro_usuario_id,
    v_email_tentado, v_solicitacao_id, v_ip, v_user_agent, v_metadata
  )
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;


-- ============================================================
-- 0044 — Portal: editar/cancelar solicitacao via RPC SECURITY DEFINER
-- ============================================================
-- O parceiro NAO tem policy de SELECT em solicitacoes (le so a view
-- portal_solicitacoes). No Postgres, UPDATE ... WHERE id=... so acha a linha se
-- ela for visivel via SELECT; sem isso, edicao e cancelamento do parceiro
-- afetavam 0 linhas SEM erro. Rotamos a escrita por funcoes SECURITY DEFINER
-- (rodam como dono, bypass de RLS) que validam posse + status no corpo, sem
-- expor colunas internas. Idempotente.
CREATE OR REPLACE FUNCTION portal_editar_solicitacao(
  p_id uuid, p_motorista uuid, p_veiculo uuid, p_carreta uuid,
  p_primeira_carreta uuid, p_dolly uuid, p_subcontratada uuid, p_cliente uuid,
  p_pamcard_status text, p_pamcard_numero text, p_observacoes text
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_parceiro uuid := get_current_parceiro_id();
BEGIN
  IF v_parceiro IS NULL THEN
    RAISE EXCEPTION 'Sessao de parceiro nao identificada.' USING ERRCODE = '42501';
  END IF;
  UPDATE solicitacoes SET
    parceiro_motorista_id        = p_motorista,
    parceiro_veiculo_id          = p_veiculo,
    parceiro_carreta_id          = p_carreta,
    parceiro_primeira_carreta_id = p_primeira_carreta,
    parceiro_dolly_id            = p_dolly,
    parceiro_subcontratada_id    = p_subcontratada,
    cliente_id                   = p_cliente,
    pamcard_status               = p_pamcard_status,
    pamcard_numero               = p_pamcard_numero,
    observacoes                  = p_observacoes
  WHERE id = p_id AND origem = 'parceiro'
    AND parceiro_id = v_parceiro AND status = 'recebida';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Solicitacao nao encontrada ou nao editavel (ja em processamento).'
      USING ERRCODE = 'PT409';
  END IF;
  RETURN p_id;
END;
$$;

CREATE OR REPLACE FUNCTION portal_cancelar_solicitacao(p_id uuid)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_parceiro uuid := get_current_parceiro_id();
BEGIN
  IF v_parceiro IS NULL THEN
    RAISE EXCEPTION 'Sessao de parceiro nao identificada.' USING ERRCODE = '42501';
  END IF;
  UPDATE solicitacoes SET status = 'cancelada'
  WHERE id = p_id AND origem = 'parceiro'
    AND parceiro_id = v_parceiro AND status = 'recebida';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Solicitacao nao encontrada ou nao cancelavel (ja em processamento).'
      USING ERRCODE = 'PT409';
  END IF;
  RETURN p_id;
END;
$$;

REVOKE ALL ON FUNCTION portal_editar_solicitacao(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid,text,text,text) FROM public;
REVOKE ALL ON FUNCTION portal_cancelar_solicitacao(uuid) FROM public;
GRANT EXECUTE ON FUNCTION portal_editar_solicitacao(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid,text,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION portal_cancelar_solicitacao(uuid) TO authenticated;


-- ============================================================
-- 0045 — Kill switch / modo manutencao compartilhado (interno + portal)
-- ============================================================
-- Tabela de linha unica lida pelos dois apps no boot para congelar o acesso
-- durante um deploy. SELECT liberado para anon+authenticated (precisa ser lido
-- pre-login); NENHUMA policy de escrita -> so service_role / SQL Editor liga a
-- flag. Toggle: UPDATE public.system_status SET maintenance = true|false WHERE id = 1;

CREATE TABLE IF NOT EXISTS public.system_status (
  id          integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  maintenance boolean NOT NULL DEFAULT false,
  message     text,
  updated_at  timestamptz NOT NULL DEFAULT now()
);

INSERT INTO public.system_status (id, maintenance, message)
VALUES (1, false, NULL)
ON CONFLICT (id) DO NOTHING;

ALTER TABLE public.system_status ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS system_status_select_todos ON public.system_status;
CREATE POLICY system_status_select_todos
  ON public.system_status
  FOR SELECT
  TO anon, authenticated
  USING (true);

GRANT SELECT ON public.system_status TO anon, authenticated;


-- ============================================================
-- 0046 — Pendencia interna: pendencia em solicitacao SEM parceiro
-- ============================================================
-- Torna solicitacao_pendencias.parceiro_id anulavel para permitir pendencia em
-- solicitacao de origem interna (a propria equipe abre e resolve; sem loop com o
-- portal). O trigger ja deriva NULL da solicitacao interna. RLS do parceiro
-- segue segura: parceiro_id = get_current_parceiro_id() nunca casa com NULL.
-- Idempotente: DROP NOT NULL e no-op se a coluna ja for anulavel.

ALTER TABLE solicitacao_pendencias
  ALTER COLUMN parceiro_id DROP NOT NULL;

COMMENT ON COLUMN solicitacao_pendencias.parceiro_id IS
  'Denormalizado da solicitacao (trigger). NULL quando a solicitacao e de origem '
  'interna (pendencia que a propria equipe abre e resolve). Chave do RLS do '
  'parceiro — NULL nunca casa, entao o parceiro nao ve pendencias internas.';

NOTIFY pgrst, 'reload schema';


-- ============================================================
-- 0047 — Endurece o INSERT do parceiro em solicitacoes
-- ============================================================
-- A policy solicitacoes_parceiro_insert (0018, re-criada na secao 9 acima) so
-- fixava origem e parceiro_id. Como INSERT nao depende de policy de SELECT, ele
-- e o unico caminho de escrita direta que funciona de verdade para o parceiro —
-- e aceitava qualquer valor nas colunas do dominio interno (status, atendente,
-- PDF, flags de CTe/MDFe). Achado da varredura de 2026-07-21; confirmado por
-- scripts/pentest-rls.mjs (retorno com status 'finalizada' gravava).
--
-- Este bloco vem DEPOIS da secao 9 de proposito: ele substitui as duas policies
-- do parceiro pela versao endurecida, entao o estado final vale mesmo com o
-- arquivo inteiro replayado.
--
-- ATENCAO ao editar a lista de NEW.<coluna> do trigger: PL/pgSQL NAO valida
-- essas referencias na criacao da funcao. Uma coluna inexistente cria a funcao
-- sem erro e derruba TODO insert de parceiro em runtime com 42703 (aconteceu com
-- NEW.pamcard, que virou pamcard_status/pamcard_numero). Confira contra o schema
-- real antes de aplicar.

DROP POLICY IF EXISTS solicitacoes_parceiro_insert ON solicitacoes;
CREATE POLICY solicitacoes_parceiro_insert ON solicitacoes FOR INSERT TO authenticated
  WITH CHECK (
    origem = 'parceiro'
    AND parceiro_id = get_current_parceiro_id()
    AND status = 'recebida'
  );

-- UPDATE: nada a endurecer aqui. A 0043 (bloco acima) ja substituiu
-- solicitacoes_parceiro_cancel por solicitacoes_parceiro_edit_cancel, cujo
-- WITH CHECK ja limita o estado final a ('recebida','cancelada'). O DROP abaixo
-- so remove o nome legado, caso ele exista no remoto.
DROP POLICY IF EXISTS solicitacoes_parceiro_cancel ON solicitacoes;

CREATE OR REPLACE FUNCTION solicitacao_sanitizar_insert_externo()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  IF is_interno() THEN
    RETURN NEW;
  END IF;

  NEW.status                    := 'recebida';
  NEW.atendente_id              := NULL;
  NEW.documentado_por           := NULL;
  NEW.documentado_em            := NULL;
  NEW.pdf_url                   := NULL;
  NEW.enviada_em                := NULL;
  NEW.finalizada_em             := NULL;
  NEW.numero_instrucao          := NULL;
  NEW.cte_emitido               := false;
  NEW.mdfe_emitido              := false;
  NEW.vale_pedagio              := false;
  NEW.created_by                := auth.uid();
  NEW.pamcard_providenciado_em  := NULL;
  NEW.pamcard_providenciado_por := NULL;
  NEW.observacoes_internas      := NULL;
  NEW.external_msg_id           := NULL;

  IF NEW.parceiro_usuario_id IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM parceiro_usuarios
      WHERE id = NEW.parceiro_usuario_id
        AND parceiro_id = NEW.parceiro_id
    ) THEN
      RAISE EXCEPTION 'Usuario informado nao pertence a este parceiro.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION solicitacao_sanitizar_insert_externo() IS
  'Zera as colunas de dominio interno (status, atendente, pdf, flags, datas) em '
  'INSERTs feitos por quem nao e interno, e valida a posse de parceiro_usuario_id. '
  'A policy de INSERT do parceiro so fixava origem/parceiro_id (migration 0047).';

DROP TRIGGER IF EXISTS trg_solicitacoes_sanitizar_externo ON solicitacoes;
CREATE TRIGGER trg_solicitacoes_sanitizar_externo
  BEFORE INSERT ON solicitacoes
  FOR EACH ROW EXECUTE FUNCTION solicitacao_sanitizar_insert_externo();

NOTIFY pgrst, 'reload schema';


-- =====================================================================
-- 0048 — Indice de log_auditoria por registro auditado
-- =====================================================================
-- `log_auditoria` era 80 MB em ~44 mil linhas contra ~10 MB de todo o resto do
-- banco. Nenhum indice cobria `registro_id`, entao a reconstrucao da linha do
-- tempo de status nos Relatorios varria a tabela inteira a cada bloco de ids.

CREATE INDEX IF NOT EXISTS idx_log_auditoria_registro_created
  ON log_auditoria(registro_id, created_at DESC);

COMMENT ON INDEX idx_log_auditoria_registro_created IS
  'Historico por registro auditado. Sustenta o registro_id IN (...) + ORDER BY '
  'created_at dos Relatorios (reconstrucao de transicoes de status) e a leitura '
  'de historico de um registro. Migration 0048.';


-- =====================================================================
-- 0049 + 0050 — UPDATE grava so os campos alterados
-- =====================================================================
-- O audit_trigger da secao 2 gravava `to_jsonb(OLD)` e `to_jsonb(NEW)` inteiros
-- a cada UPDATE — duas copias da linha por alteracao de um campo. Era o que
-- fazia log_auditoria responder sozinha por ~90% do banco.
--
-- A 0049 fez o delta inline no trigger; a 0050 extraiu para a funcao pura
-- `audit_jsonb_delta` (testavel por RPC, para falha aparecer na resposta em vez
-- de virar fallback silencioso). So a forma final da 0050 esta aqui: replayar a
-- versao intermediaria da 0049 nao mudaria o estado final.

CREATE OR REPLACE FUNCTION audit_jsonb_delta(p_old jsonb, p_new jsonb)
RETURNS TABLE (antes jsonb, depois jsonb)
LANGUAGE sql
IMMUTABLE
SET search_path = public, pg_temp
AS $$
  SELECT
    COALESCE(jsonb_object_agg(e.key, p_old -> e.key), '{}'::jsonb),
    COALESCE(jsonb_object_agg(e.key, e.value), '{}'::jsonb)
  FROM jsonb_each(p_new) AS e
  WHERE e.value IS DISTINCT FROM (p_old -> e.key);
$$;

COMMENT ON FUNCTION audit_jsonb_delta(jsonb, jsonb) IS
  'Reduz um par (antes, depois) as chaves que mudaram. Pura e testavel por RPC: '
  'existe separada do trigger justamente para que falhas aparecam na resposta em '
  'vez de virarem fallback silencioso (migration 0050).';

CREATE OR REPLACE FUNCTION audit_trigger()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user   uuid;
  v_old    jsonb;
  v_new    jsonb;
  v_antes  jsonb;
  v_depois jsonb;
BEGIN
  BEGIN
    v_user := auth.uid();
  EXCEPTION WHEN OTHERS THEN
    v_user := NULL;
  END;
  IF (TG_OP = 'INSERT') THEN
    INSERT INTO log_auditoria (usuario_id, acao, tabela, registro_id, dados_depois)
    VALUES (v_user, 'INSERT', TG_TABLE_NAME, NEW.id, to_jsonb(NEW));
    RETURN NEW;
  ELSIF (TG_OP = 'UPDATE') THEN
    v_old := to_jsonb(OLD);
    v_new := to_jsonb(NEW);
    BEGIN
      SELECT d.antes, d.depois INTO v_antes, v_depois
        FROM audit_jsonb_delta(v_old, v_new) AS d;
    EXCEPTION WHEN OTHERS THEN
      v_antes  := v_old;
      v_depois := v_new;
    END;
    INSERT INTO log_auditoria (usuario_id, acao, tabela, registro_id, dados_antes, dados_depois)
    VALUES (v_user, 'UPDATE', TG_TABLE_NAME, NEW.id, v_antes, v_depois);
    RETURN NEW;
  ELSIF (TG_OP = 'DELETE') THEN
    INSERT INTO log_auditoria (usuario_id, acao, tabela, registro_id, dados_antes)
    VALUES (v_user, 'DELETE', TG_TABLE_NAME, OLD.id, to_jsonb(OLD));
    RETURN OLD;
  END IF;
  RETURN NULL;
END;
$$;

COMMENT ON FUNCTION audit_trigger() IS
  'Trilha de auditoria. INSERT/DELETE guardam a linha completa; UPDATE guarda '
  'apenas as chaves alteradas, nos dois lados (migrations 0049/0050). '
  'SECURITY DEFINER com search_path fixo (0042).';


-- =====================================================================
-- 0054 — CHECK de origem aceita autor apagado
-- =====================================================================
-- Os blocos da 0018 e da 0034, la em cima, ja saem na forma final (sem exigir
-- `parceiro_usuario_id`). Este bloco repete o resultado para quem for aplicar so
-- a parte nova num remoto vivo, e traz o trigger da 0047 com a checagem de
-- PRESENCA que substituiu a garantia perdida no CHECK.
--
-- Motivo: a 0031 trocou solicitacoes.parceiro_usuario_id para ON DELETE SET NULL
-- (preservar o historico ao apagar o usuario) e o CHECK proibia exatamente esse
-- estado. Excluir usuario do parceiro so funcionava para quem nunca criou
-- solicitacao.

ALTER TABLE solicitacoes
  DROP CONSTRAINT IF EXISTS solicitacoes_origem_integridade;
ALTER TABLE solicitacoes
  ADD CONSTRAINT solicitacoes_origem_integridade
  CHECK (
    (origem = 'parceiro'
      AND parceiro_id IS NOT NULL
      AND parceiro_motorista_id IS NOT NULL
      AND parceiro_veiculo_id IS NOT NULL
      AND motorista_id IS NULL
      AND veiculo_id IS NULL
      AND carreta_id IS NULL
      AND primeira_carreta_id IS NULL
      AND dolly_id IS NULL
      AND subcontratada_id IS NULL)
    OR
    (origem <> 'parceiro'
      AND parceiro_id IS NULL
      AND parceiro_usuario_id IS NULL
      AND parceiro_motorista_id IS NULL
      AND parceiro_veiculo_id IS NULL
      AND parceiro_carreta_id IS NULL
      AND parceiro_primeira_carreta_id IS NULL
      AND parceiro_dolly_id IS NULL
      AND parceiro_subcontratada_id IS NULL)
  ) NOT VALID;

COMMENT ON CONSTRAINT solicitacoes_origem_integridade ON solicitacoes IS
  'Solicitacao de parceiro usa apenas referencias parceiro_*; interna/e-mail nao '
  'usa nenhuma. parceiro_usuario_id NULO em linha de parceiro significa AUTOR '
  'APAGADO (ON DELETE SET NULL da 0031); a presenca no INSERT e exigida pelo '
  'trigger solicitacao_sanitizar_insert_externo (0047/0054).';

CREATE OR REPLACE FUNCTION solicitacao_sanitizar_insert_externo()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  -- Presenca do autor: era garantida pelo CHECK de origem ate a 0054.
  IF NEW.origem = 'parceiro' AND NEW.parceiro_usuario_id IS NULL THEN
    RAISE EXCEPTION 'Solicitacao de parceiro exige parceiro_usuario_id.'
      USING ERRCODE = '23514';
  END IF;

  IF is_interno() THEN
    RETURN NEW;
  END IF;

  NEW.status                    := 'recebida';
  NEW.atendente_id              := NULL;
  NEW.documentado_por           := NULL;
  NEW.documentado_em            := NULL;
  NEW.pdf_url                   := NULL;
  NEW.enviada_em                := NULL;
  NEW.finalizada_em             := NULL;
  NEW.numero_instrucao          := NULL;
  NEW.cte_emitido               := false;
  NEW.mdfe_emitido              := false;
  NEW.vale_pedagio              := false;
  NEW.created_by                := auth.uid();
  NEW.pamcard_providenciado_em  := NULL;
  NEW.pamcard_providenciado_por := NULL;
  NEW.observacoes_internas      := NULL;
  NEW.external_msg_id           := NULL;

  IF NEW.parceiro_usuario_id IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM parceiro_usuarios
      WHERE id = NEW.parceiro_usuario_id
        AND parceiro_id = NEW.parceiro_id
    ) THEN
      RAISE EXCEPTION 'Usuario informado nao pertence a este parceiro.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION solicitacao_sanitizar_insert_externo() IS
  'Zera as colunas de dominio interno (status, atendente, pdf, flags, datas) em '
  'INSERTs feitos por quem nao e interno, e valida presenca e posse de '
  'parceiro_usuario_id (migrations 0047 e 0054).';

DROP TRIGGER IF EXISTS trg_solicitacoes_sanitizar_externo ON solicitacoes;
CREATE TRIGGER trg_solicitacoes_sanitizar_externo
  BEFORE INSERT ON solicitacoes
  FOR EACH ROW EXECUTE FUNCTION solicitacao_sanitizar_insert_externo();


-- =====================================================================
-- 0056-0060 — Conformidade LGPD (auditoria de 2026-08-09)
-- =====================================================================
-- Bloco colocado AQUI, e nao no fim do arquivo, de proposito: a 0059 e a 0060
-- criam policy, e toda policy precisa nascer ANTES da varredura da 0051 logo
-- abaixo — senao ela fica avaliando meu_perfil_interno() por linha.
--
-- O "porque" de cada decisao esta nos arquivos de migration; aqui fica so o
-- DDL necessario para reconstruir o banco.

-- ---------- 0059 — log_acesso (registro de LEITURA de dado pessoal) ----------
CREATE TABLE IF NOT EXISTS log_acesso (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  usuario_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  acao       text NOT NULL CHECK (acao IN ('export_csv', 'download_oc_pdf', 'abrir_anexo')),
  recurso    text,
  detalhe    jsonb,
  ip         text,
  user_agent text,
  origem     text NOT NULL DEFAULT 'interno' CHECK (origem IN ('interno', 'portal')),
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_log_acesso_created_at ON log_acesso (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_log_acesso_usuario    ON log_acesso (usuario_id);
CREATE INDEX IF NOT EXISTS idx_log_acesso_acao       ON log_acesso (acao);

ALTER TABLE log_acesso ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS log_acesso_select ON log_acesso;
CREATE POLICY log_acesso_select ON log_acesso
  FOR SELECT TO authenticated
  USING (meu_perfil_interno() IN ('admin', 'gerente', 'supervisor'));

CREATE OR REPLACE FUNCTION registrar_acesso(
  p_acao text, p_recurso text DEFAULT NULL, p_detalhe jsonb DEFAULT NULL
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_user uuid := auth.uid(); v_headers json; v_ip text; v_ua text;
  v_origem text; v_detalhe jsonb; v_id uuid;
BEGIN
  IF v_user IS NULL THEN RETURN NULL; END IF;
  IF p_acao NOT IN ('export_csv', 'download_oc_pdf', 'abrir_anexo') THEN RETURN NULL; END IF;
  BEGIN v_headers := current_setting('request.headers', true)::json;
  EXCEPTION WHEN OTHERS THEN v_headers := NULL; END;
  IF v_headers IS NOT NULL THEN
    v_ip := NULLIF(btrim(split_part(v_headers ->> 'x-forwarded-for', ',', 1)), '');
    v_ua := left(v_headers ->> 'user-agent', 500);
  END IF;
  v_origem := CASE WHEN is_interno() THEN 'interno' ELSE 'portal' END;
  v_detalhe := p_detalhe;
  IF v_detalhe IS NOT NULL AND length(v_detalhe::text) > 1024 THEN
    v_detalhe := jsonb_build_object('truncado', true);
  END IF;
  INSERT INTO log_acesso (usuario_id, acao, recurso, detalhe, ip, user_agent, origem)
  VALUES (v_user, p_acao, left(p_recurso, 120), v_detalhe, v_ip, v_ua, v_origem)
  RETURNING id INTO v_id;
  RETURN v_id;
END; $$;
REVOKE ALL ON FUNCTION registrar_acesso(text, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION registrar_acesso(text, text, jsonb) TO authenticated;

-- ---------- 0060 — fila de remocao no storage (anexos orfaos) ----------
CREATE TABLE IF NOT EXISTS storage_remocao_pendente (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  bucket         text NOT NULL,
  path           text NOT NULL,
  motivo         text NOT NULL,
  solicitacao_id uuid,
  created_at     timestamptz NOT NULL DEFAULT now(),
  removido_em    timestamptz,
  erro           text
);
CREATE UNIQUE INDEX IF NOT EXISTS uq_storage_remocao_pendente_aberta
  ON storage_remocao_pendente (bucket, path) WHERE removido_em IS NULL;
CREATE INDEX IF NOT EXISTS idx_storage_remocao_pendente_abertas
  ON storage_remocao_pendente (created_at) WHERE removido_em IS NULL;

CREATE OR REPLACE FUNCTION enfileirar_remocao_anexo()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  INSERT INTO storage_remocao_pendente (bucket, path, motivo, solicitacao_id)
  VALUES ('solicitacoes-anexos', OLD.storage_path, TG_OP, OLD.solicitacao_id)
  ON CONFLICT DO NOTHING;
  RETURN OLD;
EXCEPTION WHEN OTHERS THEN
  RETURN OLD;  -- limpeza nunca aborta a exclusao que o usuario pediu
END; $$;

DROP TRIGGER IF EXISTS trg_anexo_enfileira_remocao ON solicitacao_anexos;
CREATE TRIGGER trg_anexo_enfileira_remocao
  AFTER DELETE ON solicitacao_anexos
  FOR EACH ROW EXECUTE FUNCTION enfileirar_remocao_anexo();

ALTER TABLE storage_remocao_pendente ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS storage_remocao_pendente_select ON storage_remocao_pendente;
CREATE POLICY storage_remocao_pendente_select ON storage_remocao_pendente
  FOR SELECT TO authenticated
  USING (meu_perfil_interno() IN ('admin', 'gerente', 'supervisor'));

CREATE OR REPLACE FUNCTION marcar_storage_removido(p_path text, p_erro text DEFAULT NULL)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  IF auth.uid() IS NULL OR p_path IS NULL THEN RETURN; END IF;
  IF p_erro IS NULL THEN
    UPDATE storage_remocao_pendente SET removido_em = now(), erro = NULL
     WHERE path = p_path AND removido_em IS NULL;
  ELSE
    UPDATE storage_remocao_pendente SET erro = left(p_erro, 500)
     WHERE path = p_path AND removido_em IS NULL;
  END IF;
END; $$;
REVOKE ALL ON FUNCTION marcar_storage_removido(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION marcar_storage_removido(text, text) TO authenticated;

-- ---------- 0056 (+0059) — politica de retencao ----------
-- Prazos: log_auditoria 5 anos; eventos_portal e log_acesso 1 ano.
-- p_dry_run = true por padrao. Nao esta agendada: rodar pelo SQL Editor.
CREATE OR REPLACE FUNCTION purgar_dados_antigos(
  p_dry_run boolean DEFAULT true,
  p_dias_auditoria int DEFAULT 1826,
  p_dias_eventos int DEFAULT 365
)
RETURNS TABLE (tabela text, corte timestamptz, linhas_alvo bigint, apagadas boolean)
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_corte_aud timestamptz := now() - make_interval(days => p_dias_auditoria);
  v_corte_evt timestamptz := now() - make_interval(days => p_dias_eventos);
  v_n bigint;
BEGIN
  IF p_dias_auditoria < 180 OR p_dias_eventos < 180 THEN
    RAISE EXCEPTION 'retencao curta demais (auditoria=% dias, eventos=% dias). Minimo 180.',
      p_dias_auditoria, p_dias_eventos;
  END IF;

  SELECT count(*) INTO v_n FROM log_auditoria WHERE created_at < v_corte_aud;
  IF NOT p_dry_run AND v_n > 0 THEN DELETE FROM log_auditoria WHERE created_at < v_corte_aud; END IF;
  tabela := 'log_auditoria'; corte := v_corte_aud; linhas_alvo := v_n;
  apagadas := (NOT p_dry_run AND v_n > 0); RETURN NEXT;

  SELECT count(*) INTO v_n FROM eventos_portal WHERE created_at < v_corte_evt;
  IF NOT p_dry_run AND v_n > 0 THEN DELETE FROM eventos_portal WHERE created_at < v_corte_evt; END IF;
  tabela := 'eventos_portal'; corte := v_corte_evt; linhas_alvo := v_n;
  apagadas := (NOT p_dry_run AND v_n > 0); RETURN NEXT;

  SELECT count(*) INTO v_n FROM log_acesso WHERE created_at < v_corte_evt;
  IF NOT p_dry_run AND v_n > 0 THEN DELETE FROM log_acesso WHERE created_at < v_corte_evt; END IF;
  tabela := 'log_acesso'; corte := v_corte_evt; linhas_alvo := v_n;
  apagadas := (NOT p_dry_run AND v_n > 0); RETURN NEXT;
END; $$;
REVOKE ALL ON FUNCTION purgar_dados_antigos(boolean, int, int) FROM PUBLIC;
REVOKE ALL ON FUNCTION purgar_dados_antigos(boolean, int, int) FROM anon, authenticated;

-- ---------- 0057 — direitos do titular ----------
CREATE OR REPLACE FUNCTION audit_scrub_pii(p jsonb)
RETURNS jsonb LANGUAGE sql IMMUTABLE SET search_path = public, pg_temp AS $$
  SELECT CASE WHEN p IS NULL THEN NULL ELSE COALESCE(
    (SELECT jsonb_object_agg(e.key,
              CASE WHEN e.key IN ('nome_completo','nome_completo_unaccent','cpf',
                                  'telefone','observacoes','solicitante_nome',
                                  'solicitante_nome_unaccent','solicitante_telefone')
                   AND e.value <> 'null'::jsonb
                   THEN '"[ANONIMIZADO]"'::jsonb ELSE e.value END)
       FROM jsonb_each(p) AS e), p) END;
$$;

CREATE OR REPLACE FUNCTION exportar_dados_titular(p_cpf text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_digitos text := regexp_replace(COALESCE(p_cpf, ''), '\D', '', 'g');
  v_ids_int uuid[]; v_ids_par uuid[]; v_out jsonb;
BEGIN
  IF meu_perfil_interno() IS DISTINCT FROM 'admin'
     AND meu_perfil_interno() IS DISTINCT FROM 'gerente' THEN
    RAISE EXCEPTION 'forbidden: exportar_dados_titular exige perfil admin ou gerente';
  END IF;
  IF length(v_digitos) <> 11 THEN
    RAISE EXCEPTION 'cpf invalido: informe os 11 digitos (recebido: % digitos)', length(v_digitos);
  END IF;

  SELECT array_agg(id) INTO v_ids_int FROM motoristas
   WHERE regexp_replace(cpf, '\D', '', 'g') = v_digitos;
  SELECT array_agg(id) INTO v_ids_par FROM parceiro_motoristas
   WHERE regexp_replace(cpf, '\D', '', 'g') = v_digitos;
  v_ids_int := COALESCE(v_ids_int, ARRAY[]::uuid[]);
  v_ids_par := COALESCE(v_ids_par, ARRAY[]::uuid[]);

  SELECT jsonb_build_object(
    'gerado_em', now(), 'gerado_por', auth.uid(), 'cpf_consultado', p_cpf,
    'encontrado', (array_length(v_ids_int,1) IS NOT NULL OR array_length(v_ids_par,1) IS NOT NULL),
    'cadastro_frota_interna', COALESCE(
      (SELECT jsonb_agg(to_jsonb(m)) FROM motoristas m WHERE m.id = ANY(v_ids_int)), '[]'::jsonb),
    'cadastro_frota_parceiro', COALESCE(
      (SELECT jsonb_agg(to_jsonb(pm) || jsonb_build_object('parceiro', p.razao_social))
         FROM parceiro_motoristas pm JOIN parceiros p ON p.id = pm.parceiro_id
        WHERE pm.id = ANY(v_ids_par)), '[]'::jsonb),
    'solicitacoes', COALESCE(
      (SELECT jsonb_agg(jsonb_build_object('id', s.id, 'numero_interno', s.numero_interno,
                'tipo', s.tipo, 'status', s.status, 'origem', s.origem,
                'created_at', s.created_at, 'finalizada_em', s.finalizada_em))
         FROM solicitacoes s
        WHERE s.motorista_id = ANY(v_ids_int) OR s.parceiro_motorista_id = ANY(v_ids_par)), '[]'::jsonb),
    'anexos', COALESCE(
      (SELECT jsonb_agg(jsonb_build_object('filename', a.filename, 'storage_path', a.storage_path,
                'mime_type', a.mime_type, 'created_at', a.created_at))
         FROM solicitacao_anexos a JOIN solicitacoes s ON s.id = a.solicitacao_id
        WHERE s.motorista_id = ANY(v_ids_int) OR s.parceiro_motorista_id = ANY(v_ids_par)), '[]'::jsonb),
    'auditoria_do_cadastro', COALESCE(
      (SELECT jsonb_agg(jsonb_build_object('acao', l.acao, 'tabela', l.tabela,
                'registro_id', l.registro_id, 'quando', l.created_at,
                'por', COALESCE(pu.nome_completo, l.usuario_id::text)))
         FROM log_auditoria l LEFT JOIN perfis_usuarios pu ON pu.user_id = l.usuario_id
        WHERE (l.tabela = 'motoristas' AND l.registro_id = ANY(v_ids_int))
           OR (l.tabela = 'parceiro_motoristas' AND l.registro_id = ANY(v_ids_par))), '[]'::jsonb)
  ) INTO v_out;
  RETURN v_out;
END; $$;
REVOKE ALL ON FUNCTION exportar_dados_titular(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION exportar_dados_titular(text) TO authenticated;

CREATE OR REPLACE FUNCTION anonimizar_titular(p_cpf text, p_confirmar boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_digitos text := regexp_replace(COALESCE(p_cpf, ''), '\D', '', 'g');
  v_ids_int uuid[]; v_ids_par uuid[]; v_abertas bigint; v_scrub_aud bigint := 0;
  v_marcador constant text := '[ANONIMIZADO]';
BEGIN
  IF meu_perfil_interno() IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION 'forbidden: anonimizar_titular exige perfil admin';
  END IF;
  IF length(v_digitos) <> 11 THEN
    RAISE EXCEPTION 'cpf invalido: informe os 11 digitos (recebido: % digitos)', length(v_digitos);
  END IF;

  SELECT array_agg(id) INTO v_ids_int FROM motoristas
   WHERE regexp_replace(cpf, '\D', '', 'g') = v_digitos;
  SELECT array_agg(id) INTO v_ids_par FROM parceiro_motoristas
   WHERE regexp_replace(cpf, '\D', '', 'g') = v_digitos;
  v_ids_int := COALESCE(v_ids_int, ARRAY[]::uuid[]);
  v_ids_par := COALESCE(v_ids_par, ARRAY[]::uuid[]);

  IF array_length(v_ids_int,1) IS NULL AND array_length(v_ids_par,1) IS NULL THEN
    RETURN jsonb_build_object('encontrado', false, 'cpf_consultado', p_cpf);
  END IF;

  SELECT count(*) INTO v_abertas FROM solicitacoes s
   WHERE (s.motorista_id = ANY(v_ids_int) OR s.parceiro_motorista_id = ANY(v_ids_par))
     AND s.status NOT IN ('finalizada', 'cancelada');
  IF v_abertas > 0 THEN
    RAISE EXCEPTION 'titular tem % solicitacao(oes) em andamento — finalize ou cancele antes de anonimizar', v_abertas;
  END IF;

  IF NOT p_confirmar THEN
    RETURN jsonb_build_object('simulacao', true, 'encontrado', true, 'cpf_consultado', p_cpf,
      'cadastros_frota_interna', COALESCE(array_length(v_ids_int,1), 0),
      'cadastros_frota_parceiro', COALESCE(array_length(v_ids_par,1), 0),
      'solicitacoes_preservadas', (SELECT count(*) FROM solicitacoes s
         WHERE s.motorista_id = ANY(v_ids_int) OR s.parceiro_motorista_id = ANY(v_ids_par)),
      'linhas_de_auditoria_a_limpar', (SELECT count(*) FROM log_auditoria l
         WHERE (l.tabela = 'motoristas' AND l.registro_id = ANY(v_ids_int))
            OR (l.tabela = 'parceiro_motoristas' AND l.registro_id = ANY(v_ids_par))),
      'aviso', 'nada foi alterado. Repita com p_confirmar => true para aplicar.');
  END IF;

  UPDATE motoristas SET nome_completo = v_marcador,
         cpf = 'ANON-' || left(replace(id::text, '-', ''), 12),
         telefone = NULL, observacoes = NULL, ativo = false
   WHERE id = ANY(v_ids_int);
  UPDATE parceiro_motoristas SET nome_completo = v_marcador,
         cpf = 'ANON-' || left(replace(id::text, '-', ''), 12),
         telefone = NULL, observacoes = NULL, ativo = false
   WHERE id = ANY(v_ids_par);

  -- DEPOIS dos UPDATEs de proposito: eles disparam o audit_trigger, que grava
  -- o nome e o CPF antigos. Limpar antes reintroduziria o dado em silencio.
  WITH alvo AS (
    UPDATE log_auditoria l SET dados_antes = audit_scrub_pii(l.dados_antes),
                               dados_depois = audit_scrub_pii(l.dados_depois)
     WHERE (l.tabela = 'motoristas' AND l.registro_id = ANY(v_ids_int))
        OR (l.tabela = 'parceiro_motoristas' AND l.registro_id = ANY(v_ids_par))
    RETURNING 1)
  SELECT count(*) INTO v_scrub_aud FROM alvo;

  RETURN jsonb_build_object('simulacao', false, 'encontrado', true,
    'anonimizado_em', now(), 'anonimizado_por', auth.uid(),
    'cadastros_frota_interna', COALESCE(array_length(v_ids_int,1), 0),
    'cadastros_frota_parceiro', COALESCE(array_length(v_ids_par,1), 0),
    'linhas_de_auditoria_limpas', v_scrub_aud,
    'ids_preservados', to_jsonb(v_ids_int || v_ids_par));
END; $$;
REVOKE ALL ON FUNCTION anonimizar_titular(text, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION anonimizar_titular(text, boolean) TO authenticated;

-- ---------- 0058 — registrar_evento_portal: IP/UA do header + rate limit ----------
-- Substitui a versao da 0021/0023/0031/0043 acima. IP e user-agent passam a
-- vir dos headers (o cliente nao forja) e ha teto de metadata e rate limit.
CREATE INDEX IF NOT EXISTS idx_eventos_portal_ip_created
  ON eventos_portal (ip, created_at DESC) WHERE tipo_evento = 'portal_login_falha';

CREATE OR REPLACE FUNCTION registrar_evento_portal(p_tipo_evento text, p_payload jsonb DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_user_id uuid := auth.uid(); v_pu parceiro_usuarios%ROWTYPE;
  v_parceiro_id uuid; v_parceiro_usuario_id uuid; v_email_tentado text;
  v_solicitacao_id uuid; v_ip text; v_user_agent text; v_metadata jsonb;
  v_headers json; v_recentes int; v_id uuid;
BEGIN
  IF p_tipo_evento NOT IN ('portal_login','portal_login_falha','portal_logout',
    'portal_solicitacao_criada','portal_solicitacao_editada',
    'portal_solicitacao_cancelada','portal_senha_alterada',
    'portal_usuario_convidado','portal_usuario_excluido') THEN
    RAISE EXCEPTION 'tipo_evento invalido: %', p_tipo_evento;
  END IF;

  BEGIN v_headers := current_setting('request.headers', true)::json;
  EXCEPTION WHEN OTHERS THEN v_headers := NULL; END;
  IF v_headers IS NOT NULL THEN
    v_ip := NULLIF(btrim(split_part(v_headers ->> 'x-forwarded-for', ',', 1)), '');
    v_user_agent := v_headers ->> 'user-agent';
  END IF;
  v_user_agent := left(COALESCE(v_user_agent, p_payload ->> 'user_agent'), 500);

  IF p_tipo_evento = 'portal_login_falha' AND v_ip IS NOT NULL THEN
    SELECT count(*) INTO v_recentes FROM eventos_portal
     WHERE tipo_evento = 'portal_login_falha' AND ip = v_ip
       AND created_at > now() - interval '5 minutes';
    IF v_recentes >= 20 THEN RETURN NULL; END IF;  -- silencioso de proposito
  END IF;

  IF p_tipo_evento = 'portal_login_falha' THEN
    v_email_tentado := left(p_payload ->> 'email_tentado', 320);
  ELSE
    IF v_user_id IS NULL THEN RETURN NULL; END IF;
    SELECT * INTO v_pu FROM parceiro_usuarios
      WHERE user_id = v_user_id AND ativo = true LIMIT 1;
    IF NOT FOUND THEN RETURN NULL; END IF;
    v_parceiro_id := v_pu.parceiro_id; v_parceiro_usuario_id := v_pu.id;
  END IF;

  v_solicitacao_id := NULLIF(p_payload ->> 'solicitacao_id', '')::uuid;
  v_metadata := COALESCE(p_payload, '{}'::jsonb)
                - ARRAY['email_tentado','ip','user_agent','solicitacao_id'];
  IF v_metadata = '{}'::jsonb THEN v_metadata := NULL;
  ELSIF length(v_metadata::text) > 2048 THEN
    v_metadata := jsonb_build_object('truncado', true, 'motivo', 'metadata acima de 2KB',
                                     'bytes_originais', length(v_metadata::text));
  END IF;

  INSERT INTO eventos_portal (tipo_evento, user_id, parceiro_id, parceiro_usuario_id,
    email_tentado, solicitacao_id, ip, user_agent, metadata)
  VALUES (p_tipo_evento, v_user_id, v_parceiro_id, v_parceiro_usuario_id,
    v_email_tentado, v_solicitacao_id, v_ip, v_user_agent, v_metadata)
  RETURNING id INTO v_id;
  RETURN v_id;
END; $$;
GRANT EXECUTE ON FUNCTION registrar_evento_portal(text, jsonb) TO anon, authenticated;


-- =====================================================================
-- 0061 — Modulo de Agendamentos (docs/SPEC-AGENDAMENTOS.md)
-- =====================================================================
-- Digitaliza a solicitacao de agendamento de descarga em terminal. Fica ANTES
-- da varredura da 0051 porque cria policies (agendamentos, terminal_janelas e
-- storage.objects).
--
-- Decisoes que o schema materializa: agendamento e sempre filho de uma
-- solicitacao; a NF nasce no carregamento, logo o pedido so vale depois que a
-- carga sai; data desejada e preferencia, nao exigencia; reagendar cria linha
-- nova ('substituido' na anterior); o que exige agendamento e atributo do
-- CLIENTE, nao da rota.

-- ---------- clientes: quem exige agendamento ----------
ALTER TABLE clientes
  ADD COLUMN IF NOT EXISTS requer_agendamento boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS terminal_nome text,
  ADD COLUMN IF NOT EXISTS antecedencia_minima_horas integer,
  ADD COLUMN IF NOT EXISTS observacoes_agendamento text;

-- ---------- terminal_janelas: grade de slots ----------
-- Dois padroes de grade, nao um: 08..16 de 1 h com 4 vagas (TCI, Arcelor,
-- Metalsider) e 06/13/19 de 6 h com 10 vagas (A.B/CSN). Uma linha por slot —
-- janela_inicio/janela_fim nao representariam os dois.
CREATE TABLE IF NOT EXISTS terminal_janelas (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  cliente_id uuid NOT NULL REFERENCES clientes(id) ON DELETE CASCADE,
  hora time NOT NULL,
  tipo_veiculo text NOT NULL DEFAULT 'todos',   -- 0069
  duracao_minutos integer NOT NULL DEFAULT 60,
  capacidade integer,
  ativo boolean NOT NULL DEFAULT true,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id)
);
CREATE INDEX IF NOT EXISTS idx_terminal_janelas_cliente
  ON terminal_janelas(cliente_id) WHERE ativo = true;

-- 0069 — tipo de veiculo no slot. Precisa de ALTER e nao so do CREATE TABLE
-- acima (mesmo motivo do contrato de frete da 0064): num banco que parou na
-- 0061 o CREATE e no-op e a coluna nunca chegaria.
--
-- A UNIQUE mudou de (cliente_id, hora) para (cliente_id, hora, tipo_veiculo):
-- na A.B/CSN 13:00 existe duas vezes, uma por tipo de veiculo. O DROP usa o
-- nome que o Postgres gerou para a restricao inline da 0061 e converge de
-- qualquer estado.
ALTER TABLE terminal_janelas
  ADD COLUMN IF NOT EXISTS tipo_veiculo text NOT NULL DEFAULT 'todos';
ALTER TABLE terminal_janelas DROP CONSTRAINT IF EXISTS terminal_janelas_cliente_id_hora_key;
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'terminal_janelas_tipo_veiculo_check') THEN
    ALTER TABLE terminal_janelas ADD CONSTRAINT terminal_janelas_tipo_veiculo_check
      CHECK (tipo_veiculo IN ('todos','cacamba','graneleiro'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'terminal_janelas_cliente_hora_tipo_key') THEN
    ALTER TABLE terminal_janelas ADD CONSTRAINT terminal_janelas_cliente_hora_tipo_key
      UNIQUE (cliente_id, hora, tipo_veiculo);
  END IF;
END $$;

DROP TRIGGER IF EXISTS trg_terminal_janelas_updated ON terminal_janelas;
CREATE TRIGGER trg_terminal_janelas_updated BEFORE UPDATE ON terminal_janelas
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();
DROP TRIGGER IF EXISTS aud_terminal_janelas ON terminal_janelas;
CREATE TRIGGER aud_terminal_janelas AFTER INSERT OR UPDATE OR DELETE ON terminal_janelas
  FOR EACH ROW EXECUTE FUNCTION audit_trigger();

-- ---------- agendamentos ----------
CREATE TABLE IF NOT EXISTS agendamentos (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  numero_interno serial UNIQUE NOT NULL,
  solicitacao_id uuid NOT NULL REFERENCES solicitacoes(id) ON DELETE CASCADE,
  parceiro_id uuid REFERENCES parceiros(id) ON DELETE CASCADE,
  parceiro_usuario_id uuid REFERENCES parceiro_usuarios(id) ON DELETE SET NULL,
  status text NOT NULL DEFAULT 'solicitado',
  data_preferida date NOT NULL,
  hora_preferida time,
  observacoes text,
  observacoes_para_parceiro text,   -- 0073
  nota_fiscal text,
  nota_fiscal_origem text,
  tipo_veiculo text,          -- 0069
  data_agendada date,
  hora_agendada time,
  hora_fora_da_grade boolean NOT NULL DEFAULT false,
  comprovante_path text,
  nf_pdf_path text,
  contrato_frete_path text,   -- 0064
  substitui_agendamento_id uuid REFERENCES agendamentos(id) ON DELETE SET NULL,
  motivo_reagendamento text,
  assumido_por uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  assumido_em timestamptz,
  agendado_por uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  agendado_em timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid REFERENCES auth.users(id) ON DELETE SET NULL
);

-- 0064 — coluna do contrato de frete. Precisa de ALTER e nao so do CREATE TABLE
-- acima: num banco que ja tem `agendamentos` (parou na 0061), o CREATE TABLE IF
-- NOT EXISTS e no-op e a coluna nunca chegaria — e o CHECK abaixo, que a
-- referencia, quebraria com "column does not exist".
ALTER TABLE agendamentos
  ADD COLUMN IF NOT EXISTS contrato_frete_path text;

-- 0069 — tipo de veiculo do pedido, pelo mesmo motivo do ALTER acima. NULL e
-- legitimo: terminal de grade unica, ou pedido registrado pela equipe.
ALTER TABLE agendamentos
  ADD COLUMN IF NOT EXISTS tipo_veiculo text;

-- 0073 — recado da equipe ENDERECADO ao parceiro, escrito junto com os
-- documentos e lido por ele no portal. Mesmo motivo de ALTER dos dois acima.
-- Nao confundir com anotacao interna: a linha inteira e legivel pelo parceiro
-- dono (policy da 0061), e por isso o nome diz para quem o texto e.
ALTER TABLE agendamentos
  ADD COLUMN IF NOT EXISTS observacoes_para_parceiro text;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'agendamentos_status_check') THEN
    ALTER TABLE agendamentos ADD CONSTRAINT agendamentos_status_check
      CHECK (status IN ('solicitado','em_andamento','agendado','substituido','cancelado'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'agendamentos_nf_origem_check') THEN
    ALTER TABLE agendamentos ADD CONSTRAINT agendamentos_nf_origem_check
      CHECK (nota_fiscal_origem IS NULL OR nota_fiscal_origem IN ('automatica','manual'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'agendamentos_tipo_veiculo_check') THEN
    ALTER TABLE agendamentos ADD CONSTRAINT agendamentos_tipo_veiculo_check
      CHECK (tipo_veiculo IS NULL OR tipo_veiculo IN ('cacamba','graneleiro'));
  END IF;
  -- 0073 — teto do recado ao parceiro: e um bilhete ao lado do comprovante,
  -- nao um relatorio. O front trava no mesmo numero pelo `maxLength`.
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'agendamentos_obs_parceiro_tamanho') THEN
    ALTER TABLE agendamentos ADD CONSTRAINT agendamentos_obs_parceiro_tamanho
      CHECK (observacoes_para_parceiro IS NULL
             OR char_length(observacoes_para_parceiro) <= 1000);
  END IF;
END $$;

-- `agendado_completo` na forma FINAL da 0064 (com o contrato de frete), e SEM
-- guarda de "se nao existir": um banco parado na 0061 ja tem a constraint na
-- forma antiga, e a guarda faria o replay puxar para o lado errado — deixaria a
-- versao de tres campos no lugar, achando que estava tudo certo. DROP + ADD
-- converge de qualquer estado.
--
-- NOT VALID pelo mesmo motivo da migration: pode existir agendamento concluido
-- ANTES desta regra, e um replay nao pode abortar por causa dele. A regra vale
-- para toda linha inserida ou atualizada daqui em diante.
ALTER TABLE agendamentos DROP CONSTRAINT IF EXISTS agendamentos_agendado_completo;
ALTER TABLE agendamentos ADD CONSTRAINT agendamentos_agendado_completo
  CHECK (status <> 'agendado'
         OR (data_agendada IS NOT NULL AND hora_agendada IS NOT NULL
             AND comprovante_path IS NOT NULL
             AND contrato_frete_path IS NOT NULL)) NOT VALID;

-- 0071 — e, logo em seguida, valida o CHECK se a base permitir. O DROP + ADD
-- acima devolve a constraint ao estado NOT VALID a cada replay, entao a
-- validacao precisa vir depois dele, e nao numa secao la no fim.
--
-- AVISA e sai quando encontra linha violando, em vez de abortar: este arquivo
-- roda em UMA transacao, e derrubar o replay inteiro por causa de um dado
-- herdado e exatamente o que a 0064 evitou ao escolher NOT VALID.
DO $$
DECLARE
  v_violando integer;
BEGIN
  SELECT count(*) INTO v_violando
    FROM agendamentos
   WHERE status = 'agendado'
     AND (data_agendada IS NULL OR hora_agendada IS NULL
       OR comprovante_path IS NULL OR contrato_frete_path IS NULL);

  IF v_violando > 0 THEN
    RAISE WARNING
      'CHECK agendamentos_agendado_completo segue NOT VALID: % agendamento(s) concluido(s) sem documento. Anexe pelo botao Documentos e replaye.',
      v_violando;
  ELSE
    ALTER TABLE agendamentos VALIDATE CONSTRAINT agendamentos_agendado_completo;
  END IF;
END $$;

-- Um agendamento vivo por solicitacao: e este indice que obriga o
-- reagendamento a passar pela RPC (substitui + insere na mesma transacao).
CREATE UNIQUE INDEX IF NOT EXISTS uq_agendamento_ativo_por_solicitacao
  ON agendamentos(solicitacao_id)
  WHERE status IN ('solicitado','em_andamento','agendado');
CREATE INDEX IF NOT EXISTS idx_agendamentos_status ON agendamentos(status);
CREATE INDEX IF NOT EXISTS idx_agendamentos_parceiro ON agendamentos(parceiro_id);
CREATE INDEX IF NOT EXISTS idx_agendamentos_solicitacao ON agendamentos(solicitacao_id);
CREATE INDEX IF NOT EXISTS idx_agendamentos_fila
  ON agendamentos(created_at) WHERE status IN ('solicitado','em_andamento');
CREATE INDEX IF NOT EXISTS idx_agendamentos_data_agendada
  ON agendamentos(data_agendada, hora_agendada) WHERE status = 'agendado';

CREATE OR REPLACE FUNCTION agendamento_preencher_insert()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_cliente_requer boolean;
BEGIN
  SELECT s.parceiro_id, c.requer_agendamento
    INTO NEW.parceiro_id, v_cliente_requer
    FROM solicitacoes s
    LEFT JOIN clientes c ON c.id = s.cliente_id
   WHERE s.id = NEW.solicitacao_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Solicitacao nao encontrada.' USING ERRCODE = '23503';
  END IF;
  IF v_cliente_requer IS NOT TRUE THEN
    RAISE EXCEPTION 'Esta rota nao exige agendamento.' USING ERRCODE = '23514';
  END IF;
  IF NEW.parceiro_usuario_id IS NULL THEN
    SELECT pu.id INTO NEW.parceiro_usuario_id FROM parceiro_usuarios pu
     WHERE pu.user_id = auth.uid() AND pu.ativo = true LIMIT 1;
  END IF;
  NEW.created_by := auth.uid();
  NEW.status := 'solicitado';
  NEW.assumido_por := NULL; NEW.assumido_em := NULL;
  NEW.agendado_por := NULL; NEW.agendado_em := NULL;
  NEW.data_agendada := NULL; NEW.hora_agendada := NULL;
  NEW.hora_fora_da_grade := false; NEW.comprovante_path := NULL;
  RETURN NEW;
END; $$;

CREATE OR REPLACE FUNCTION agendamento_transicao()
RETURNS TRIGGER LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_ok boolean; v_slots integer;
BEGIN
  IF NEW.status IS DISTINCT FROM OLD.status THEN
    v_ok := CASE OLD.status
      WHEN 'solicitado'   THEN NEW.status IN ('em_andamento','cancelado')
      WHEN 'em_andamento' THEN NEW.status IN ('agendado','solicitado','cancelado')
      WHEN 'agendado'     THEN NEW.status IN ('substituido','cancelado')
      ELSE false
    END;
    IF NOT v_ok THEN
      RAISE EXCEPTION 'Transicao invalida de % para %.', OLD.status, NEW.status
        USING ERRCODE = '23514';
    END IF;
  END IF;
  IF NEW.status = 'em_andamento' AND OLD.status <> 'em_andamento' THEN
    NEW.assumido_por := COALESCE(auth.uid(), NEW.assumido_por);
    NEW.assumido_em := now();
  END IF;
  IF NEW.status = 'solicitado' AND OLD.status = 'em_andamento' THEN
    NEW.assumido_por := NULL; NEW.assumido_em := NULL;
  END IF;
  IF NEW.status = 'agendado' AND OLD.status <> 'agendado' THEN
    NEW.agendado_por := COALESCE(auth.uid(), NEW.agendado_por);
    NEW.agendado_em := now();
    SELECT count(*) INTO v_slots FROM terminal_janelas tj
      JOIN solicitacoes s ON s.cliente_id = tj.cliente_id
     WHERE s.id = NEW.solicitacao_id AND tj.ativo = true;
    IF v_slots = 0 THEN
      NEW.hora_fora_da_grade := false;
    ELSE
      -- 0069 — o tipo entra na comparacao: cacamba confirmada as 06:00 na A.B
      -- esta fora da grade DELA, ainda que 06:00 exista para graneleiro.
      NEW.hora_fora_da_grade := NOT EXISTS (
        SELECT 1 FROM terminal_janelas tj
          JOIN solicitacoes s ON s.cliente_id = tj.cliente_id
         WHERE s.id = NEW.solicitacao_id AND tj.ativo = true AND tj.hora = NEW.hora_agendada
           AND (tj.tipo_veiculo = 'todos' OR NEW.tipo_veiculo IS NULL
                OR tj.tipo_veiculo = NEW.tipo_veiculo));
    END IF;
  END IF;
  RETURN NEW;
END; $$;

DROP TRIGGER IF EXISTS trg_agendamento_preencher ON agendamentos;
CREATE TRIGGER trg_agendamento_preencher BEFORE INSERT ON agendamentos
  FOR EACH ROW EXECUTE FUNCTION agendamento_preencher_insert();
DROP TRIGGER IF EXISTS trg_agendamento_transicao ON agendamentos;
CREATE TRIGGER trg_agendamento_transicao BEFORE UPDATE ON agendamentos
  FOR EACH ROW EXECUTE FUNCTION agendamento_transicao();
DROP TRIGGER IF EXISTS trg_agendamentos_updated ON agendamentos;
CREATE TRIGGER trg_agendamentos_updated BEFORE UPDATE ON agendamentos
  FOR EACH ROW EXECUTE FUNCTION set_updated_at();
DROP TRIGGER IF EXISTS aud_agendamentos ON agendamentos;
CREATE TRIGGER aud_agendamentos AFTER INSERT OR UPDATE OR DELETE ON agendamentos
  FOR EACH ROW EXECUTE FUNCTION audit_trigger();

-- ---------- RLS ----------
-- Parceiro le (o SELECT tambem e o que habilita o Realtime dele) e escreve
-- so pelas RPCs, como na 0044.
ALTER TABLE agendamentos ENABLE ROW LEVEL SECURITY;
ALTER TABLE terminal_janelas ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS agendamentos_interno_all ON agendamentos;
DROP POLICY IF EXISTS agendamentos_parceiro_select ON agendamentos;
CREATE POLICY agendamentos_interno_all ON agendamentos FOR ALL TO authenticated
  USING ((SELECT is_interno())) WITH CHECK ((SELECT is_interno()));
CREATE POLICY agendamentos_parceiro_select ON agendamentos FOR SELECT TO authenticated
  USING (parceiro_id = (SELECT get_current_parceiro_id()));

DROP POLICY IF EXISTS terminal_janelas_interno_all ON terminal_janelas;
DROP POLICY IF EXISTS terminal_janelas_leitura ON terminal_janelas;
CREATE POLICY terminal_janelas_interno_all ON terminal_janelas FOR ALL TO authenticated
  USING ((SELECT is_interno())) WITH CHECK ((SELECT is_interno()));
CREATE POLICY terminal_janelas_leitura ON terminal_janelas FOR SELECT TO authenticated
  USING (ativo = true);

-- ---------- Storage: bucket privado agendamentos-docs ----------
-- Diferente de `ocs-pdf`, o parceiro LE os proprios comprovantes: e o que ele
-- precisa receber de volta. Escrita so da equipe.
DO $$
BEGIN
  INSERT INTO storage.buckets (id, name, public)
  VALUES ('agendamentos-docs', 'agendamentos-docs', false)
  ON CONFLICT (id) DO NOTHING;
EXCEPTION WHEN insufficient_privilege THEN
  RAISE NOTICE 'Sem privilegio para criar o bucket agendamentos-docs via SQL. Crie-o PRIVADO pelo Dashboard.';
END $$;

CREATE OR REPLACE FUNCTION storage_agendamento_pertence_ao_parceiro_logado(p_name text)
RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp AS $$
  SELECT EXISTS (
    SELECT 1 FROM agendamentos
     WHERE id::text = split_part(p_name, '/', 1)
       AND parceiro_id IS NOT NULL
       AND parceiro_id = get_current_parceiro_id());
$$;

DROP POLICY IF EXISTS "agendamentos_docs_select" ON storage.objects;
DROP POLICY IF EXISTS "agendamentos_docs_insert" ON storage.objects;
DROP POLICY IF EXISTS "agendamentos_docs_update" ON storage.objects;
DROP POLICY IF EXISTS "agendamentos_docs_delete" ON storage.objects;
CREATE POLICY "agendamentos_docs_select" ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'agendamentos-docs'
         AND ((SELECT is_interno()) OR storage_agendamento_pertence_ao_parceiro_logado(name)));
CREATE POLICY "agendamentos_docs_insert" ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'agendamentos-docs' AND (SELECT is_interno()));
CREATE POLICY "agendamentos_docs_update" ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'agendamentos-docs' AND (SELECT is_interno()));
CREATE POLICY "agendamentos_docs_delete" ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'agendamentos-docs' AND (SELECT is_interno()));

-- ---------- clientes_publicos ganha as colunas de agendamento (0061 + 0062) ----------
-- O portal precisa saber se o destino exige agendamento e qual a antecedencia;
-- o parceiro nao tem SELECT em `clientes` e esta view e a via para isso.
--
-- Forma FINAL ja com a 0062: entram os tres campos ESTRUTURADOS e fica de fora
-- `observacoes_agendamento`, que e texto livre da equipe. A view responde a
-- role `anon` (a anon key viaja no bundle do front), entao prosa da operacao
-- nao pode passar por aqui — mesma razao pela qual `agendamentos` guarda um
-- booleano em vez de "observacoes internas".
--
-- DROP + CREATE, e nao CREATE OR REPLACE: replace nao remove coluna, e um banco
-- parado na 0061 (com quatro colunas) faria o replay abortar. Nada depende
-- desta view, entao o DROP e seguro. O SELECT do `anon` volta pelos default
-- privileges do schema public, como antes.
DROP VIEW IF EXISTS clientes_publicos;
CREATE VIEW clientes_publicos
WITH (security_invoker = false) AS
SELECT id, razao_social, cidade, uf,
       requer_agendamento, terminal_nome, antecedencia_minima_horas
FROM clientes
WHERE ativo = true
  AND cliente_minerio = true;

-- 0072 — o REVOKE fica AQUI, colado no CREATE, e nao numa secao no fim: o anon
-- recebe SELECT dos default privileges do schema `public` toda vez que a view
-- nasce, entao recriar a view desfaz qualquer revogacao feita antes.
REVOKE ALL ON clientes_publicos FROM anon;
REVOKE ALL ON clientes_publicos FROM public;
GRANT SELECT ON clientes_publicos TO authenticated;

-- ---------- RPCs ----------
-- Ocupacao da propria LHG por slot: referencia parcial, nunca disponibilidade.
-- A vaga real vive no sistema do terminal e outras transportadoras tambem
-- ocupam slots. DEFINER porque o parceiro so enxerga os proprios agendamentos.
-- Forma FINAL da 0069 (com `tipo_veiculo` na saida). DROP obrigatorio: mudou a
-- tabela de retorno, e isso CREATE OR REPLACE nao faz.
--
-- Agendamento SEM tipo conta nas duas linhas daquela hora, e nao em nenhuma: um
-- veiculo nosso ocupa o terminal de qualquer jeito, e sumir da conta seria pior
-- do que aparecer duas vezes num numero declaradamente de referencia.
DROP FUNCTION IF EXISTS agendamentos_ocupacao_slot(uuid, date);
CREATE OR REPLACE FUNCTION agendamentos_ocupacao_slot(p_cliente_id uuid, p_data date)
RETURNS TABLE (hora time, tipo_veiculo text, duracao_minutos integer,
               capacidade integer, ocupados integer)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = public, pg_temp AS $$
  SELECT tj.hora, tj.tipo_veiculo, tj.duracao_minutos, tj.capacidade,
         (SELECT count(*)::integer FROM agendamentos a
            JOIN solicitacoes s ON s.id = a.solicitacao_id
           WHERE a.status = 'agendado' AND a.data_agendada = p_data
             AND a.hora_agendada = tj.hora AND s.cliente_id = p_cliente_id
             AND (tj.tipo_veiculo = 'todos' OR a.tipo_veiculo IS NULL
                  OR a.tipo_veiculo = tj.tipo_veiculo)) AS ocupados
    FROM terminal_janelas tj
   WHERE tj.cliente_id = p_cliente_id AND tj.ativo = true
   ORDER BY tj.hora, tj.tipo_veiculo;
$$;

-- Grade padrao por id do cliente — o casamento por razao_social e fragil (a
-- base tem 'A. B. OPERADORA DE TERMINAIS L' e ' Estoque-A. B. OPERADORA DE TE').
CREATE OR REPLACE FUNCTION terminal_aplicar_grade_padrao(p_cliente_id uuid, p_modelo text)
RETURNS integer LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp AS $$
DECLARE v_inseridos integer := 0;
BEGIN
  IF p_modelo = 'horaria' THEN
    INSERT INTO terminal_janelas (cliente_id, hora, duracao_minutos, capacidade, created_by)
    SELECT p_cliente_id, g.h::time, 60, 4, auth.uid()
      FROM generate_series(timestamp '2000-01-01 08:00', timestamp '2000-01-01 16:00',
                           interval '1 hour') AS g(h)
    ON CONFLICT (cliente_id, hora, tipo_veiculo) DO NOTHING;   -- 0069
  ELSIF p_modelo = 'janela_longa' THEN
    INSERT INTO terminal_janelas (cliente_id, hora, duracao_minutos, capacidade, created_by)
    SELECT p_cliente_id, g.h, 360, 10, auth.uid()
      FROM (VALUES ('06:00'::time), ('13:00'::time), ('19:00'::time)) AS g(h)
    ON CONFLICT (cliente_id, hora, tipo_veiculo) DO NOTHING;   -- 0069
  ELSE
    RAISE EXCEPTION 'Modelo de grade invalido: % (use horaria ou janela_longa).', p_modelo
      USING ERRCODE = '22023';
  END IF;
  GET DIAGNOSTICS v_inseridos = ROW_COUNT;
  RETURN v_inseridos;
END; $$;

-- Nucleo do reagendamento, sem GRANT: so as duas RPCs abaixo o chamam, depois
-- de autorizar. DEFINER sem checagem de permissao nao pode ir a authenticated.
CREATE OR REPLACE FUNCTION agendamento_reagendar_core(
  p_agendamento_id uuid, p_motivo text, p_nova_data date, p_nova_hora time)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_antigo agendamentos%ROWTYPE; v_novo uuid;
BEGIN
  SELECT * INTO v_antigo FROM agendamentos WHERE id = p_agendamento_id FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Agendamento nao encontrado.' USING ERRCODE = 'PT404';
  END IF;
  IF v_antigo.status <> 'agendado' THEN
    RAISE EXCEPTION 'So um agendamento ja confirmado pode ser reagendado.' USING ERRCODE = 'PT409';
  END IF;
  IF p_nova_data IS NULL THEN
    RAISE EXCEPTION 'Informe a nova data desejada.' USING ERRCODE = '22004';
  END IF;
  UPDATE agendamentos
     SET status = 'substituido',
         motivo_reagendamento = COALESCE(NULLIF(btrim(p_motivo), ''), motivo_reagendamento)
   WHERE id = p_agendamento_id;
  -- 0069 — o tipo vem junto: reagendar troca a janela, nao o veiculo.
  INSERT INTO agendamentos (solicitacao_id, data_preferida, hora_preferida, observacoes,
                            nota_fiscal, nota_fiscal_origem, tipo_veiculo,
                            substitui_agendamento_id, motivo_reagendamento)
  VALUES (v_antigo.solicitacao_id, p_nova_data, p_nova_hora, v_antigo.observacoes,
          v_antigo.nota_fiscal, v_antigo.nota_fiscal_origem, v_antigo.tipo_veiculo,
          p_agendamento_id, NULLIF(btrim(p_motivo), ''))
  RETURNING id INTO v_novo;
  RETURN v_novo;
END; $$;
REVOKE ALL ON FUNCTION agendamento_reagendar_core(uuid, text, date, time) FROM public, anon, authenticated;

-- Forma FINAL da 0069 (com `p_nota_fiscal` da 0068 e `p_tipo_veiculo`). Os DROPs
-- das assinaturas antigas sao obrigatorios: lista de argumentos diferente cria
-- SOBRECARGA, nao substitui, e sobrariam versoes para o PostgREST escolher.
DROP FUNCTION IF EXISTS portal_solicitar_agendamento(uuid, date, time, text);
DROP FUNCTION IF EXISTS portal_solicitar_agendamento(uuid, date, time, text, text);
CREATE OR REPLACE FUNCTION portal_solicitar_agendamento(
  p_solicitacao_id uuid, p_data_preferida date, p_hora_preferida time, p_observacoes text,
  p_nota_fiscal text DEFAULT NULL, p_tipo_veiculo text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_parceiro uuid := get_current_parceiro_id();
  v_status text; v_cliente uuid; v_requer boolean; v_antecedencia integer;
  v_min_data date; v_slots integer; v_separa boolean; v_tipo text;
  v_nota text; v_id uuid;
BEGIN
  IF v_parceiro IS NULL THEN
    RAISE EXCEPTION 'Sessao de parceiro nao identificada.' USING ERRCODE = '42501';
  END IF;
  SELECT s.status, s.cliente_id, c.requer_agendamento, c.antecedencia_minima_horas
    INTO v_status, v_cliente, v_requer, v_antecedencia
    FROM solicitacoes s LEFT JOIN clientes c ON c.id = s.cliente_id
   WHERE s.id = p_solicitacao_id AND s.origem = 'parceiro' AND s.parceiro_id = v_parceiro;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Solicitacao nao encontrada.' USING ERRCODE = 'PT404';
  END IF;
  IF v_requer IS NOT TRUE THEN
    RAISE EXCEPTION 'Esta rota nao exige agendamento.' USING ERRCODE = 'PT409';
  END IF;
  -- A NF nasce no carregamento: antes da OC enviada o pedido chega cedo demais.
  IF v_status NOT IN ('oc_enviada','finalizada') THEN
    RAISE EXCEPTION 'O agendamento so pode ser pedido depois que a carga sai (OC enviada).'
      USING ERRCODE = 'PT409';
  END IF;
  IF p_data_preferida IS NULL THEN
    RAISE EXCEPTION 'Informe a data desejada.' USING ERRCODE = '22004';
  END IF;
  -- Fuso explicito: o servidor roda em UTC e o front calcula a data minima no
  -- relogio local. Sem isto, das 21h em diante o SisLog recusaria uma data que
  -- a propria tela acabou de oferecer (mesmo motivo do dia-calendario da 0022).
  v_min_data := ((now() AT TIME ZONE 'America/Sao_Paulo')
                 + make_interval(hours => COALESCE(v_antecedencia, 0)))::date;
  IF p_data_preferida < v_min_data THEN
    RAISE EXCEPTION 'Este terminal exige % h de antecedencia.', COALESCE(v_antecedencia, 0)
      USING ERRCODE = 'PT422';
  END IF;
  -- 0069 — o tipo de veiculo decide QUAL grade vale. Terminal que separa exige
  -- o tipo mesmo sem hora escolhida: quem vai agendar precisa saber em qual
  -- fila entrar.
  v_tipo := NULLIF(btrim(lower(p_tipo_veiculo)), '');
  IF v_tipo IS NOT NULL AND v_tipo NOT IN ('cacamba','graneleiro') THEN
    RAISE EXCEPTION 'Tipo de veiculo invalido: % (use cacamba ou graneleiro).', v_tipo
      USING ERRCODE = '22023';
  END IF;
  SELECT EXISTS (SELECT 1 FROM terminal_janelas
                  WHERE cliente_id = v_cliente AND ativo = true
                    AND tipo_veiculo <> 'todos') INTO v_separa;
  IF v_separa AND v_tipo IS NULL THEN
    RAISE EXCEPTION 'Informe o tipo de veiculo: este terminal tem horarios diferentes por tipo.'
      USING ERRCODE = 'PT422';
  END IF;
  IF p_hora_preferida IS NOT NULL THEN
    SELECT count(*) INTO v_slots FROM terminal_janelas
     WHERE cliente_id = v_cliente AND ativo = true;
    IF v_slots > 0 AND NOT EXISTS (
      SELECT 1 FROM terminal_janelas
       WHERE cliente_id = v_cliente AND ativo = true AND hora = p_hora_preferida
         AND (tipo_veiculo = 'todos' OR v_tipo IS NULL OR tipo_veiculo = v_tipo)) THEN
      RAISE EXCEPTION 'Horario indisponivel na grade deste terminal para este tipo de veiculo.'
        USING ERRCODE = 'PT422';
    END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM agendamentos
              WHERE solicitacao_id = p_solicitacao_id
                AND status IN ('solicitado','em_andamento','agendado')) THEN
    RAISE EXCEPTION 'Ja existe um agendamento em aberto para esta solicitacao.'
      USING ERRCODE = 'PT409';
  END IF;
  -- Teto de tamanho: numero de nota nao passa disso, e o campo e livre.
  v_nota := NULLIF(left(btrim(p_nota_fiscal), 40), '');
  INSERT INTO agendamentos (solicitacao_id, data_preferida, hora_preferida, observacoes,
                            nota_fiscal, nota_fiscal_origem, tipo_veiculo)
  VALUES (p_solicitacao_id, p_data_preferida, p_hora_preferida, NULLIF(btrim(p_observacoes), ''),
          v_nota, CASE WHEN v_nota IS NULL THEN NULL ELSE 'manual' END, v_tipo)
  RETURNING id INTO v_id;
  RETURN v_id;
END; $$;

-- Forma FINAL da 0065: cancela em QUALQUER estado vivo (solicitado,
-- em_andamento, agendado). A 0061 travava em 'solicitado' com o argumento de
-- que depois disso a equipe ja podia ter agendado no terminal — argumento
-- invertido: manter de pe um pedido que o parceiro abandonou e que faz o
-- SisLog mentir, com a equipe tocando uma janela que ninguem vai usar.
-- Continua sem DELETE: a linha vira 'cancelado' e fica no historico (2.4).
CREATE OR REPLACE FUNCTION portal_cancelar_agendamento(p_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_parceiro uuid := get_current_parceiro_id();
BEGIN
  IF v_parceiro IS NULL THEN
    RAISE EXCEPTION 'Sessao de parceiro nao identificada.' USING ERRCODE = '42501';
  END IF;
  UPDATE agendamentos SET status = 'cancelado'
   WHERE id = p_id AND parceiro_id = v_parceiro
     AND status IN ('solicitado', 'em_andamento', 'agendado');
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Este agendamento ja foi cancelado ou substituido.'
      USING ERRCODE = 'PT409';
  END IF;
  RETURN p_id;
END; $$;

CREATE OR REPLACE FUNCTION portal_reagendar_agendamento(
  p_id uuid, p_motivo text, p_nova_data date, p_nova_hora time)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE v_parceiro uuid := get_current_parceiro_id();
BEGIN
  IF v_parceiro IS NULL THEN
    RAISE EXCEPTION 'Sessao de parceiro nao identificada.' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM agendamentos
                  WHERE id = p_id AND parceiro_id = v_parceiro AND status = 'agendado') THEN
    RAISE EXCEPTION 'Agendamento nao encontrado ou nao reagendavel.' USING ERRCODE = 'PT409';
  END IF;
  RETURN agendamento_reagendar_core(p_id, p_motivo, p_nova_data, p_nova_hora);
END; $$;

CREATE OR REPLACE FUNCTION agendamento_reagendar(
  p_agendamento_id uuid, p_motivo text, p_nova_data date, p_nova_hora time)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
BEGIN
  IF NOT is_interno() THEN
    RAISE EXCEPTION 'Apenas a equipe interna pode reagendar por aqui.' USING ERRCODE = '42501';
  END IF;
  RETURN agendamento_reagendar_core(p_agendamento_id, p_motivo, p_nova_data, p_nova_hora);
END; $$;

-- Trava de concorrencia: numa equipe de 15 pessoas, sem isto duas agendam a
-- mesma nota. Item parado ha mais de 2 h volta a ser assumivel.
CREATE OR REPLACE FUNCTION agendamento_assumir(p_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp AS $$
BEGIN
  UPDATE agendamentos
     SET status = 'em_andamento', assumido_por = auth.uid(), assumido_em = now()
   WHERE id = p_id
     AND (status = 'solicitado'
       OR (status = 'em_andamento' AND assumido_em < now() - interval '2 hours')
       OR (status = 'em_andamento' AND assumido_por = auth.uid()));
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Este agendamento ja esta com outra pessoa.' USING ERRCODE = 'PT409';
  END IF;
  RETURN p_id;
END; $$;

REVOKE ALL ON FUNCTION agendamentos_ocupacao_slot(uuid, date) FROM public, anon;
REVOKE ALL ON FUNCTION terminal_aplicar_grade_padrao(uuid, text) FROM public, anon;
REVOKE ALL ON FUNCTION portal_solicitar_agendamento(uuid, date, time, text, text, text) FROM public, anon;
REVOKE ALL ON FUNCTION portal_cancelar_agendamento(uuid) FROM public, anon;
REVOKE ALL ON FUNCTION portal_reagendar_agendamento(uuid, text, date, time) FROM public, anon;
REVOKE ALL ON FUNCTION agendamento_reagendar(uuid, text, date, time) FROM public, anon;
REVOKE ALL ON FUNCTION agendamento_assumir(uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION agendamentos_ocupacao_slot(uuid, date) TO authenticated;
GRANT EXECUTE ON FUNCTION terminal_aplicar_grade_padrao(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION portal_solicitar_agendamento(uuid, date, time, text, text, text) TO authenticated;
GRANT EXECUTE ON FUNCTION portal_cancelar_agendamento(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION portal_reagendar_agendamento(uuid, text, date, time) TO authenticated;
GRANT EXECUTE ON FUNCTION agendamento_reagendar(uuid, text, date, time) TO authenticated;
GRANT EXECUTE ON FUNCTION agendamento_assumir(uuid) TO authenticated;

-- ---------- Eventos do portal ----------
-- O CHECK ja esta na forma final (superset) nos blocos da 0023 e da 0031 mais
-- acima; aqui so a funcao, que precisa vir DEPOIS da versao da 0058 para que a
-- ultima definicao seja a que aceita os tres tipos novos. Mesmo corpo da 0058
-- (IP/UA dos headers, teto de metadata, rate limit no login falho).
CREATE OR REPLACE FUNCTION registrar_evento_portal(p_tipo_evento text, p_payload jsonb DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_user_id uuid := auth.uid(); v_pu parceiro_usuarios%ROWTYPE;
  v_parceiro_id uuid; v_parceiro_usuario_id uuid; v_email_tentado text;
  v_solicitacao_id uuid; v_ip text; v_user_agent text; v_metadata jsonb;
  v_headers json; v_recentes int; v_id uuid;
BEGIN
  IF p_tipo_evento NOT IN ('portal_login','portal_login_falha','portal_logout',
    'portal_solicitacao_criada','portal_solicitacao_editada',
    'portal_solicitacao_cancelada','portal_senha_alterada',
    'portal_usuario_convidado','portal_usuario_excluido',
    'portal_agendamento_solicitado','portal_agendamento_cancelado',
    'portal_agendamento_reagendado') THEN
    RAISE EXCEPTION 'tipo_evento invalido: %', p_tipo_evento;
  END IF;

  BEGIN v_headers := current_setting('request.headers', true)::json;
  EXCEPTION WHEN OTHERS THEN v_headers := NULL; END;
  IF v_headers IS NOT NULL THEN
    v_ip := NULLIF(btrim(split_part(v_headers ->> 'x-forwarded-for', ',', 1)), '');
    v_user_agent := v_headers ->> 'user-agent';
  END IF;
  v_user_agent := left(COALESCE(v_user_agent, p_payload ->> 'user_agent'), 500);

  IF p_tipo_evento = 'portal_login_falha' AND v_ip IS NOT NULL THEN
    SELECT count(*) INTO v_recentes FROM eventos_portal
     WHERE tipo_evento = 'portal_login_falha' AND ip = v_ip
       AND created_at > now() - interval '5 minutes';
    IF v_recentes >= 20 THEN RETURN NULL; END IF;  -- silencioso de proposito
  END IF;

  IF p_tipo_evento = 'portal_login_falha' THEN
    v_email_tentado := left(p_payload ->> 'email_tentado', 320);
  ELSE
    IF v_user_id IS NULL THEN RETURN NULL; END IF;
    SELECT * INTO v_pu FROM parceiro_usuarios
      WHERE user_id = v_user_id AND ativo = true LIMIT 1;
    IF NOT FOUND THEN RETURN NULL; END IF;
    v_parceiro_id := v_pu.parceiro_id; v_parceiro_usuario_id := v_pu.id;
  END IF;

  v_solicitacao_id := NULLIF(p_payload ->> 'solicitacao_id', '')::uuid;
  v_metadata := COALESCE(p_payload, '{}'::jsonb)
                - ARRAY['email_tentado','ip','user_agent','solicitacao_id'];
  IF v_metadata = '{}'::jsonb THEN v_metadata := NULL;
  ELSIF length(v_metadata::text) > 2048 THEN
    v_metadata := jsonb_build_object('truncado', true, 'motivo', 'metadata acima de 2KB',
                                     'bytes_originais', length(v_metadata::text));
  END IF;

  INSERT INTO eventos_portal (tipo_evento, user_id, parceiro_id, parceiro_usuario_id,
    email_tentado, solicitacao_id, ip, user_agent, metadata)
  VALUES (p_tipo_evento, v_user_id, v_parceiro_id, v_parceiro_usuario_id,
    v_email_tentado, v_solicitacao_id, v_ip, v_user_agent, v_metadata)
  RETURNING id INTO v_id;
  RETURN v_id;
END; $$;
GRANT EXECUTE ON FUNCTION registrar_evento_portal(text, jsonb) TO anon, authenticated;

-- ---------- Registro de acesso a dado pessoal (LGPD art. 37) ----------
-- Duas leituras novas deste modulo: o comprovante/PDF da NF (nome, CPF, placas)
-- e o CPF do painel de trabalho, que aparece mascarado e so e revelado ao
-- copiar. Vem DEPOIS da versao da 0059 para que a ultima definicao valha.
ALTER TABLE log_acesso DROP CONSTRAINT IF EXISTS log_acesso_acao_check;
ALTER TABLE log_acesso ADD CONSTRAINT log_acesso_acao_check
  CHECK (acao IN ('export_csv', 'download_oc_pdf', 'abrir_anexo',
                  'abrir_documento_agendamento', 'copiar_cpf'));

CREATE OR REPLACE FUNCTION registrar_acesso(
  p_acao text, p_recurso text DEFAULT NULL, p_detalhe jsonb DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $$
DECLARE
  v_user uuid := auth.uid(); v_headers json; v_ip text; v_ua text;
  v_origem text; v_detalhe jsonb; v_id uuid;
BEGIN
  IF v_user IS NULL THEN RETURN NULL; END IF;
  IF p_acao NOT IN ('export_csv', 'download_oc_pdf', 'abrir_anexo',
                    'abrir_documento_agendamento', 'copiar_cpf') THEN
    RETURN NULL;  -- entrada invalida nao derruba o fluxo do usuario
  END IF;
  BEGIN v_headers := current_setting('request.headers', true)::json;
  EXCEPTION WHEN OTHERS THEN v_headers := NULL; END;
  IF v_headers IS NOT NULL THEN
    v_ip := NULLIF(btrim(split_part(v_headers ->> 'x-forwarded-for', ',', 1)), '');
    v_ua := left(v_headers ->> 'user-agent', 500);
  END IF;
  v_origem := CASE WHEN is_interno() THEN 'interno' ELSE 'portal' END;
  v_detalhe := p_detalhe;
  IF v_detalhe IS NOT NULL AND length(v_detalhe::text) > 1024 THEN
    v_detalhe := jsonb_build_object('truncado', true);
  END IF;
  INSERT INTO log_acesso (usuario_id, acao, recurso, detalhe, ip, user_agent, origem)
  VALUES (v_user, p_acao, left(p_recurso, 120), v_detalhe, v_ip, v_ua, v_origem)
  RETURNING id INTO v_id;
  RETURN v_id;
END; $$;
REVOKE ALL ON FUNCTION registrar_acesso(text, text, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION registrar_acesso(text, text, jsonb) TO authenticated;

-- ---------- Realtime ----------
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_publication_tables
                  WHERE pubname = 'supabase_realtime' AND tablename = 'agendamentos') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE agendamentos;
  END IF;
END $$;

-- ---------- Seed da grade ----------
-- So para clientes JA marcados com requer_agendamento. Em base limpa nao faz
-- nada — marcar o cliente e decisao da equipe, na tela, onde se escolhe o
-- registro certo por id em vez de adivinhar por texto.
-- ATENCAO — o `NOT EXISTS` nao estava na 0061 e entrou com a 0069: depois que a
-- UNIQUE passou a incluir o tipo, (13:00,'todos') deixou de colidir com
-- (13:00,'cacamba'), e este seed voltaria a criar os slots SEM tipo por cima de
-- uma grade ja separada — desfazendo a grade da A.B a cada replay. Semear so
-- terminal que ainda nao tem grade nenhuma preserva a intencao original (seed
-- inicial) e torna o replay inofensivo.
INSERT INTO terminal_janelas (cliente_id, hora, duracao_minutos, capacidade)
SELECT c.id, g.h::time, 60, 4
  FROM clientes c
  CROSS JOIN generate_series(timestamp '2000-01-01 08:00', timestamp '2000-01-01 16:00',
                             interval '1 hour') AS g(h)
 WHERE c.requer_agendamento = true
   AND (upper(c.razao_social) LIKE '%TCI%'
     OR upper(c.razao_social) LIKE '%ARCELOR%'
     OR upper(c.razao_social) LIKE '%METALSIDER%')
   AND NOT EXISTS (SELECT 1 FROM terminal_janelas tj WHERE tj.cliente_id = c.id)
ON CONFLICT (cliente_id, hora, tipo_veiculo) DO NOTHING;

INSERT INTO terminal_janelas (cliente_id, hora, duracao_minutos, capacidade)
SELECT c.id, g.h, 360, 10
  FROM clientes c
  CROSS JOIN (VALUES ('06:00'::time), ('13:00'::time), ('19:00'::time)) AS g(h)
 WHERE c.requer_agendamento = true
   AND (upper(c.razao_social) LIKE '%A. B.%'
     OR upper(c.razao_social) LIKE '%OPERADORA DE TERMINAIS%')
   AND NOT EXISTS (SELECT 1 FROM terminal_janelas tj WHERE tj.cliente_id = c.id)
ON CONFLICT (cliente_id, hora, tipo_veiculo) DO NOTHING;

NOTIFY pgrst, 'reload schema';


-- =====================================================================
-- 0070 — Aceite do Termo de Uso e Confidencialidade (LGPD)
-- =====================================================================
-- Fica ANTES da varredura da 0051 porque cria policy.
--
-- NAO e consentimento do art. 8: o titular dos dados guardados aqui e o
-- MOTORISTA, e a base legal e a execucao do contrato de transporte (art. 7, V e
-- II). Esta tabela registra que quem MANEJA o dado foi instruido e assumiu o
-- dever de confidencialidade — art. 46/50. Texto e versao vivem em
-- `packages/shared/src/termos.ts`.
--
-- Uma linha por usuario POR VERSAO; sem UPDATE/DELETE (aceite e fato datado).
-- Sem ip/user_agent de proposito: a linha vive enquanto a conta viver, e para
-- provar aceite bastam quem, qual versao e quando (minimizacao, art. 6, III).

CREATE TABLE IF NOT EXISTS termos_aceite (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id    uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  versao     text NOT NULL,
  origem     text NOT NULL CHECK (origem IN ('interno', 'portal')),
  aceito_em  timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, versao)
);
CREATE INDEX IF NOT EXISTS idx_termos_aceite_user ON termos_aceite (user_id);

ALTER TABLE termos_aceite ENABLE ROW LEVEL SECURITY;

-- SELECT: a propria linha (o app precisa saber se ja aceitou) e os perfis que
-- ja enxergam a auditoria. Sem policy de escrita: so a RPC abaixo escreve.
DROP POLICY IF EXISTS termos_aceite_select ON termos_aceite;
CREATE POLICY termos_aceite_select ON termos_aceite
  FOR SELECT TO authenticated
  USING (
    user_id = (SELECT auth.uid())
    OR (SELECT meu_perfil_interno()) IN ('admin', 'gerente', 'supervisor')
  );

-- `origem` vem de is_interno() no servidor, nunca do payload (mesmo padrao de
-- registrar_acesso, 0059). Levanta excecao em vez de engolir erro: o app so
-- libera a tela depois de gravar, senao o modal voltaria a cada carregamento.
CREATE OR REPLACE FUNCTION registrar_aceite_termos(p_versao text)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user   uuid := auth.uid();
  v_versao text := NULLIF(btrim(left(p_versao, 40)), '');
  v_origem text;
  v_id     uuid;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Sessao nao identificada.' USING ERRCODE = '42501';
  END IF;
  IF v_versao IS NULL THEN
    RAISE EXCEPTION 'Versao do termo nao informada.' USING ERRCODE = '22004';
  END IF;

  v_origem := CASE WHEN is_interno() THEN 'interno' ELSE 'portal' END;

  INSERT INTO termos_aceite (user_id, versao, origem)
  VALUES (v_user, v_versao, v_origem)
  ON CONFLICT (user_id, versao) DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NULL THEN
    SELECT id INTO v_id FROM termos_aceite
     WHERE user_id = v_user AND versao = v_versao;
  END IF;

  RETURN v_id;
END;
$$;

REVOKE ALL ON FUNCTION registrar_aceite_termos(text) FROM public, anon;
GRANT EXECUTE ON FUNCTION registrar_aceite_termos(text) TO authenticated;

NOTIFY pgrst, 'reload schema';


-- =====================================================================
-- 0077 — Limite de inatividade no servidor (hook de Custom Access Token)
-- =====================================================================
-- Fica ANTES da varredura da 0051 porque cria policy. O hook so vale depois
-- de ligado no Dashboard (Auth -> Hooks); detalhes na propria migration.

CREATE TABLE IF NOT EXISTS public.sessao_atividade (
  session_id       uuid PRIMARY KEY,
  user_id          uuid NOT NULL,
  ultima_atividade timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS sessao_atividade_user_id_idx
  ON public.sessao_atividade (user_id);

COMMENT ON TABLE public.sessao_atividade IS
  'Ultima interacao real do usuario por sessao do Auth (0077). Lida pelo hook '
  'hook_limite_inatividade na renovacao do token; escrita pela RPC '
  'registrar_atividade_sessao e pelo proprio hook no login.';

ALTER TABLE public.sessao_atividade ENABLE ROW LEVEL SECURITY;

-- Ninguém do app lê ou escreve a tabela direto: a escrita é só pela RPC
-- (SECURITY DEFINER) e a leitura é só do hook, que roda como
-- `supabase_auth_admin` — role que NÃO ignora RLS, daí as policies abaixo.
REVOKE ALL ON public.sessao_atividade FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.sessao_atividade TO supabase_auth_admin;

DROP POLICY IF EXISTS sessao_atividade_auth_admin ON public.sessao_atividade;
CREATE POLICY sessao_atividade_auth_admin ON public.sessao_atividade
  AS PERMISSIVE FOR ALL TO supabase_auth_admin
  USING (true) WITH CHECK (true);

-- ============================================================
-- RPC: batimento de atividade
-- ============================================================
-- A sessão vem do próprio JWT, nunca de parâmetro: ninguém consegue manter
-- viva a sessão de outra pessoa.
--
-- O WHERE do upsert segura escrita repetida: com várias abas abertas, cada uma
-- manda o seu batimento, e menos de 1 minuto de diferença não muda nada num
-- limite de 60.

CREATE OR REPLACE FUNCTION public.registrar_atividade_sessao()
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp
AS $$
DECLARE
  v_sessao uuid := nullif(auth.jwt() ->> 'session_id', '')::uuid;
  v_user   uuid := auth.uid();
BEGIN
  IF v_sessao IS NULL OR v_user IS NULL THEN
    RETURN;
  END IF;

  INSERT INTO sessao_atividade (session_id, user_id, ultima_atividade)
  VALUES (v_sessao, v_user, now())
  ON CONFLICT (session_id) DO UPDATE
    SET ultima_atividade = now()
    WHERE sessao_atividade.ultima_atividade < now() - interval '1 minute';
END;
$$;

REVOKE ALL ON FUNCTION public.registrar_atividade_sessao() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.registrar_atividade_sessao() TO authenticated;

-- ============================================================
-- Hook: Custom Access Token
-- ============================================================
-- Regras:
--   * Qualquer emissão que NÃO seja renovação (senha, OTP do convite, TOTP do
--     2FA, magic link do pentest...) é login: carimba a sessão e libera.
--   * Renovação de sessão sem linha na tabela (sessão anterior a esta
--     migration): carimba agora e libera. O relógio dela começa a contar daqui.
--   * Renovação com última atividade há mais de 60 min: recusa.
--
-- FALHA ABERTA de propósito: qualquer erro inesperado devolve o token sem
-- mexer. Um bug aqui travaria o login da operação inteira, e o limite do
-- cliente continua valendo enquanto isso. A recusa por inatividade não é
-- exceção — é um retorno normal — então o EXCEPTION não a engole.
--
-- O agente de WhatsApp faz login a cada mensagem e nunca renova
-- (autoRefreshToken: false), então nunca cai na regra de renovação.

CREATE OR REPLACE FUNCTION public.hook_limite_inatividade(event jsonb)
RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = public, pg_temp
AS $$
DECLARE
  v_sessao  uuid;
  v_user    uuid;
  v_ultima  timestamptz;
BEGIN
  v_sessao := nullif(event -> 'claims' ->> 'session_id', '')::uuid;
  v_user   := nullif(event ->> 'user_id', '')::uuid;

  IF v_sessao IS NULL OR v_user IS NULL THEN
    RETURN event;
  END IF;

  IF event ->> 'authentication_method' IS DISTINCT FROM 'token_refresh' THEN
    INSERT INTO sessao_atividade (session_id, user_id, ultima_atividade)
    VALUES (v_sessao, v_user, now())
    ON CONFLICT (session_id) DO UPDATE SET ultima_atividade = now();

    -- Faxina barata, pelo índice de user_id: sessões antigas do mesmo usuário.
    DELETE FROM sessao_atividade
     WHERE user_id = v_user
       AND session_id <> v_sessao
       AND ultima_atividade < now() - interval '1 day';

    RETURN event;
  END IF;

  SELECT ultima_atividade INTO v_ultima
    FROM sessao_atividade
   WHERE session_id = v_sessao;

  IF NOT FOUND THEN
    INSERT INTO sessao_atividade (session_id, user_id, ultima_atividade)
    VALUES (v_sessao, v_user, now())
    ON CONFLICT (session_id) DO NOTHING;
    RETURN event;
  END IF;

  IF v_ultima < now() - interval '60 minutes' THEN
    RETURN jsonb_build_object(
      'error', jsonb_build_object(
        'http_code', 401,
        'message', 'Sessao encerrada por inatividade.'
      )
    );
  END IF;

  RETURN event;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'hook_limite_inatividade: % (%) — token liberado', SQLERRM, SQLSTATE;
  RETURN event;
END;
$$;

REVOKE ALL ON FUNCTION public.hook_limite_inatividade(jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.hook_limite_inatividade(jsonb) TO supabase_auth_admin;
GRANT USAGE ON SCHEMA public TO supabase_auth_admin;

NOTIFY pgrst, 'reload schema';


-- =====================================================================
-- 0078 — Agente de IA do WhatsApp: conversas, mensagens, historico, acoes
-- =====================================================================
-- Fica ANTES da varredura da 0051 porque cria policy.

CREATE TABLE IF NOT EXISTS public.agente_config (
  id          integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  modo        text NOT NULL DEFAULT 'desligado'
              CHECK (modo IN ('desligado', 'sombra', 'autonomo')),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  updated_by  uuid REFERENCES auth.users(id) ON DELETE SET NULL
);

INSERT INTO public.agente_config (id, modo) VALUES (1, 'desligado')
ON CONFLICT (id) DO NOTHING;

COMMENT ON TABLE public.agente_config IS
  'Modo do agente de WhatsApp (0078). desligado = ignora mensagens; sombra = '
  'le e monta rascunhos sem responder nem gravar; autonomo = atende sozinho.';

-- ============================================================
-- Conversas
-- ============================================================
CREATE TABLE IF NOT EXISTS public.agente_conversas (
  id                  uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  telefone            text NOT NULL UNIQUE CHECK (telefone ~ '^[0-9]{10,15}$'),
  nome_contato        text,
  estado              text NOT NULL DEFAULT 'agente' CHECK (estado IN ('agente', 'humano')),
  assumida_por        uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  assumida_em         timestamptz,
  sessao              integer NOT NULL DEFAULT 1,
  -- Última mensagem RECEBIDA: a Meta só deixa responder em texto livre até 24 h
  -- depois dela. Fora disso, só modelo de mensagem aprovado.
  ultima_entrada_em   timestamptz,
  ultima_atividade_em timestamptz NOT NULL DEFAULT now(),
  -- Cadeado de processamento: uma conversa é processada por uma execução de
  -- cada vez, e as mensagens saem na ordem em que chegaram.
  processando_ate     timestamptz,
  created_at          timestamptz NOT NULL DEFAULT now(),
  updated_at          timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS agente_conversas_atividade_idx
  ON public.agente_conversas (ultima_atividade_em DESC);

-- ============================================================
-- Mensagens
-- ============================================================
CREATE TABLE IF NOT EXISTS public.agente_mensagens (
  id                uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversa_id       uuid NOT NULL REFERENCES public.agente_conversas(id) ON DELETE CASCADE,
  sessao            integer NOT NULL,
  direcao           text NOT NULL CHECK (direcao IN ('entrada', 'saida')),
  autor             text NOT NULL CHECK (autor IN ('contato', 'agente', 'humano')),
  wamid             text UNIQUE,
  tipo              text NOT NULL CHECK (tipo IN ('texto', 'audio', 'documento', 'imagem', 'outro')),
  texto             text,
  -- Id da mídia na Meta. O download acontece no processamento, fora dos 5 s
  -- que a Meta dá para o webhook responder.
  meta_media_id     text,
  midia_path        text,
  midia_mime        text,
  midia_nome        text,
  transcricao       text,
  -- Arquivo na Files API da Anthropic (PDF/imagem), para o histórico citar o
  -- documento por id em vez de carregar o base64 a cada turno.
  anthropic_file_id text,
  -- Só para entrada: já foi entregue ao agente?
  processada        boolean NOT NULL DEFAULT false,
  -- Só para saída: o que aconteceu com o envio. 'sombra' = o agente escreveu,
  -- mas o modo sombra não deixa mandar.
  envio             text CHECK (envio IN ('enviada', 'sombra', 'falhou')),
  enviada_por       uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  erro              text,
  created_at        timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS agente_mensagens_conversa_idx
  ON public.agente_mensagens (conversa_id, created_at);
CREATE INDEX IF NOT EXISTS agente_mensagens_pendentes_idx
  ON public.agente_mensagens (conversa_id)
  WHERE direcao = 'entrada' AND processada = false;

-- ============================================================
-- Histórico no formato da API (append-only)
-- ============================================================
CREATE TABLE IF NOT EXISTS public.agente_historico (
  id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  conversa_id uuid NOT NULL REFERENCES public.agente_conversas(id) ON DELETE CASCADE,
  sessao      integer NOT NULL,
  seq         integer NOT NULL,
  role        text NOT NULL CHECK (role IN ('user', 'assistant')),
  content     jsonb NOT NULL,
  created_at  timestamptz NOT NULL DEFAULT now(),
  UNIQUE (conversa_id, sessao, seq)
);

-- ============================================================
-- Ações (auditoria das ferramentas + rascunhos do modo sombra)
-- ============================================================
CREATE TABLE IF NOT EXISTS public.agente_acoes (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversa_id  uuid NOT NULL REFERENCES public.agente_conversas(id) ON DELETE CASCADE,
  ferramenta   text NOT NULL,
  entrada      jsonb NOT NULL,
  resultado    jsonb,
  status       text NOT NULL
               CHECK (status IN ('executada', 'rascunho', 'aprovada', 'rejeitada', 'erro')),
  decidido_por uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  decidido_em  timestamptz,
  created_at   timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS agente_acoes_conversa_idx
  ON public.agente_acoes (conversa_id, created_at);
CREATE INDEX IF NOT EXISTS agente_acoes_rascunhos_idx
  ON public.agente_acoes (created_at) WHERE status = 'rascunho';

-- ============================================================
-- RLS: interno lê e escreve (o agente é um usuário interno); só admin muda
-- o modo do agente.
-- ============================================================
ALTER TABLE public.agente_config    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agente_conversas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agente_mensagens ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agente_historico ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.agente_acoes     ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.agente_config, public.agente_conversas, public.agente_mensagens,
              public.agente_historico, public.agente_acoes FROM anon;

DROP POLICY IF EXISTS agente_config_select ON public.agente_config;
CREATE POLICY agente_config_select ON public.agente_config FOR SELECT TO authenticated
  USING ((SELECT is_interno()));
DROP POLICY IF EXISTS agente_config_update ON public.agente_config;
CREATE POLICY agente_config_update ON public.agente_config FOR UPDATE TO authenticated
  USING ((SELECT meu_perfil_interno()) = 'admin')
  WITH CHECK ((SELECT meu_perfil_interno()) = 'admin');

DROP POLICY IF EXISTS agente_conversas_interno_all ON public.agente_conversas;
CREATE POLICY agente_conversas_interno_all ON public.agente_conversas FOR ALL TO authenticated
  USING ((SELECT is_interno())) WITH CHECK ((SELECT is_interno()));

DROP POLICY IF EXISTS agente_mensagens_interno_all ON public.agente_mensagens;
CREATE POLICY agente_mensagens_interno_all ON public.agente_mensagens FOR ALL TO authenticated
  USING ((SELECT is_interno())) WITH CHECK ((SELECT is_interno()));

-- Histórico: só leitura e inserção. Sem UPDATE/DELETE de propósito.
DROP POLICY IF EXISTS agente_historico_select ON public.agente_historico;
CREATE POLICY agente_historico_select ON public.agente_historico FOR SELECT TO authenticated
  USING ((SELECT is_interno()));
DROP POLICY IF EXISTS agente_historico_insert ON public.agente_historico;
CREATE POLICY agente_historico_insert ON public.agente_historico FOR INSERT TO authenticated
  WITH CHECK ((SELECT is_interno()));

DROP POLICY IF EXISTS agente_acoes_interno_all ON public.agente_acoes;
CREATE POLICY agente_acoes_interno_all ON public.agente_acoes FOR ALL TO authenticated
  USING ((SELECT is_interno())) WITH CHECK ((SELECT is_interno()));

-- ============================================================
-- Cadeado de processamento
-- ============================================================
-- Um UPDATE condicional só: duas execuções concorrentes não conseguem pegar a
-- mesma conversa. Devolve true para quem pegou.
CREATE OR REPLACE FUNCTION public.agente_reivindicar_conversa(p_conversa_id uuid, p_segundos integer)
RETURNS boolean
LANGUAGE plpgsql SECURITY INVOKER SET search_path = public, pg_temp
AS $$
DECLARE
  v_ok boolean;
BEGIN
  UPDATE agente_conversas
     SET processando_ate = now() + make_interval(secs => greatest(p_segundos, 10))
   WHERE id = p_conversa_id
     AND (processando_ate IS NULL OR processando_ate < now())
  RETURNING true INTO v_ok;
  RETURN coalesce(v_ok, false);
END;
$$;

REVOKE ALL ON FUNCTION public.agente_reivindicar_conversa(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.agente_reivindicar_conversa(uuid, integer) TO authenticated;

-- ============================================================
-- Storage: mídia recebida (áudio, PDF, foto) — privado, só interno
-- ============================================================
INSERT INTO storage.buckets (id, name, public)
VALUES ('agente-midia', 'agente-midia', false)
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS "agente_midia_select" ON storage.objects;
DROP POLICY IF EXISTS "agente_midia_insert" ON storage.objects;
CREATE POLICY "agente_midia_select" ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'agente-midia' AND (SELECT is_interno()));
CREATE POLICY "agente_midia_insert" ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'agente-midia' AND (SELECT is_interno()));

NOTIFY pgrst, 'reload schema';


-- =====================================================================
-- 0079 (parte A) — perfil painel_tv, metas/SLA, transições: estrutura e policies.
-- ANTES da 0051 porque cria policies. A parte B (backfill, triggers, hook e as
-- funções que sobrescrevem as antigas) está no fim do arquivo.
-- =====================================================================

-- ═════════════════════════════════════════════════════════════════════════════
-- PARTE A — estrutura e policies (no cumulative-schema: ANTES da seção 0051)
-- ═════════════════════════════════════════════════════════════════════════════

-- ─────────────────────────────────────────────────────────────────────────────
-- 1. Perfil painel_tv
-- ─────────────────────────────────────────────────────────────────────────────

ALTER TABLE public.perfis_usuarios DROP CONSTRAINT IF EXISTS perfis_usuarios_perfil_check;
ALTER TABLE public.perfis_usuarios ADD CONSTRAINT perfis_usuarios_perfil_check
  CHECK (perfil IN ('admin', 'gerente', 'supervisor', 'analista', 'assistente', 'painel_tv'));

-- is_interno(): qualquer perfil ativo, MENOS o da TV. As ~10 policies que
-- liberam dados pessoais por is_interno() passam a negar para a TV sem precisar
-- tocar em nenhuma delas.
CREATE OR REPLACE FUNCTION public.is_interno()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM perfis_usuarios
    WHERE user_id = auth.uid() AND ativo = true AND perfil <> 'painel_tv'
  );
$$;

CREATE OR REPLACE FUNCTION public.is_painel_tv()
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM perfis_usuarios
    WHERE user_id = auth.uid() AND ativo = true AND perfil = 'painel_tv'
  );
$$;
REVOKE ALL ON FUNCTION public.is_painel_tv() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_painel_tv() TO authenticated;

-- Para o hook de inatividade, que roda como supabase_auth_admin (sem auth.uid()).
CREATE OR REPLACE FUNCTION public.usuario_e_painel_tv(p_user uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM perfis_usuarios
    WHERE user_id = p_user AND ativo = true AND perfil = 'painel_tv'
  );
$$;
REVOKE ALL ON FUNCTION public.usuario_e_painel_tv(uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.usuario_e_painel_tv(uuid) TO supabase_auth_admin;

-- Cada usuário lê o PRÓPRIO perfil. A TV não é is_interno() e sem isto o app
-- não sabe que ela é a TV (ficaria em "Aguardando liberação"). Só a própria linha.
DROP POLICY IF EXISTS perfis_usuarios_select_proprio ON public.perfis_usuarios;
CREATE POLICY perfis_usuarios_select_proprio ON public.perfis_usuarios FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));

-- log_auditoria: ninguém insere direto pela API. Quem grava é o audit_trigger
-- (SECURITY DEFINER desde a 0049); a policy WITH CHECK (true) da 0025 deixava
-- qualquer autenticado — parceiro inclusive — forjar linhas, e o backfill
-- abaixo transforma esse log em histórico de etapas. Fechar ANTES do backfill.
DROP POLICY IF EXISTS log_auditoria_insert ON public.log_auditoria;
REVOKE INSERT ON public.log_auditoria FROM PUBLIC, anon, authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 2. Configuração: SLA por etapa e metas da operação
-- ─────────────────────────────────────────────────────────────────────────────

-- `id uuid` em ambas: o audit_trigger grava registro_id = NEW.id numa coluna uuid.
CREATE TABLE IF NOT EXISTS public.sla_etapas (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  status         text NOT NULL UNIQUE
                 CHECK (status IN ('recebida', 'em_cadastro', 'instrucao_emitida', 'oc_gerada', 'oc_enviada')),
  aviso_min      integer NOT NULL CHECK (aviso_min > 0),
  alerta_min     integer NOT NULL,
  ativo          boolean NOT NULL DEFAULT true,
  atualizado_em  timestamptz NOT NULL DEFAULT now(),
  atualizado_por uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  CONSTRAINT sla_etapas_alerta_maior CHECK (alerta_min > aviso_min)
);
COMMENT ON TABLE public.sla_etapas IS
  'Limites de SLA por etapa (0079), em minutos de horas corridas. aviso = começa a pedir atenção; '
  'alerta = fora do SLA. OC enviada fica com ativo=false (decisão D1).';

INSERT INTO public.sla_etapas (status, aviso_min, alerta_min, ativo) VALUES
  ('recebida', 120, 480, true),
  ('em_cadastro', 120, 480, true),
  ('instrucao_emitida', 120, 480, true),
  ('oc_gerada', 120, 480, true),
  ('oc_enviada', 120, 480, false)
ON CONFLICT (status) DO NOTHING;

CREATE TABLE IF NOT EXISTS public.metas_operacao (
  id                     uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  singleton              boolean NOT NULL UNIQUE DEFAULT true CHECK (singleton),
  meta_finalizadas_dia   integer CHECK (meta_finalizadas_dia >= 0),
  meta_lead_time_p90_min integer CHECK (meta_lead_time_p90_min > 0),
  alerta_validade_h      integer NOT NULL DEFAULT 24 CHECK (alerta_validade_h BETWEEN 1 AND 168),
  expediente_inicio      time NOT NULL DEFAULT '07:00',
  expediente_fim         time NOT NULL DEFAULT '18:00',
  atualizado_em          timestamptz NOT NULL DEFAULT now(),
  atualizado_por         uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  CONSTRAINT metas_operacao_expediente CHECK (expediente_fim > expediente_inicio)
);
COMMENT ON TABLE public.metas_operacao IS
  'Metas da operação (0079), linha única. meta_finalizadas_dia NULL = sem meta (D3): '
  'Painel e TV mostram só o realizado.';

INSERT INTO public.metas_operacao (singleton) VALUES (true)
ON CONFLICT (singleton) DO NOTHING;

-- Carimbo de quem alterou (o front não precisa mandar).
CREATE OR REPLACE FUNCTION public.carimbar_config_metas()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  NEW.atualizado_em := now();
  BEGIN
    NEW.atualizado_por := auth.uid();
  EXCEPTION WHEN OTHERS THEN
    NEW.atualizado_por := NULL;
  END;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.carimbar_config_metas() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_sla_etapas_carimbo ON public.sla_etapas;
CREATE TRIGGER trg_sla_etapas_carimbo BEFORE UPDATE ON public.sla_etapas
  FOR EACH ROW EXECUTE FUNCTION public.carimbar_config_metas();
DROP TRIGGER IF EXISTS trg_metas_operacao_carimbo ON public.metas_operacao;
CREATE TRIGGER trg_metas_operacao_carimbo BEFORE UPDATE ON public.metas_operacao
  FOR EACH ROW EXECUTE FUNCTION public.carimbar_config_metas();

DROP TRIGGER IF EXISTS aud_sla_etapas ON public.sla_etapas;
CREATE TRIGGER aud_sla_etapas AFTER INSERT OR UPDATE OR DELETE ON public.sla_etapas
  FOR EACH ROW EXECUTE FUNCTION public.audit_trigger();
DROP TRIGGER IF EXISTS aud_metas_operacao ON public.metas_operacao;
CREATE TRIGGER aud_metas_operacao AFTER INSERT OR UPDATE OR DELETE ON public.metas_operacao
  FOR EACH ROW EXECUTE FUNCTION public.audit_trigger();

ALTER TABLE public.sla_etapas ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.metas_operacao ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.sla_etapas, public.metas_operacao FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.sla_etapas, public.metas_operacao TO authenticated;
-- Só as colunas de valor: etapa, id e carimbos não se editam pela API.
GRANT UPDATE (aviso_min, alerta_min, ativo) ON public.sla_etapas TO authenticated;
GRANT UPDATE (meta_finalizadas_dia, meta_lead_time_p90_min, alerta_validade_h, expediente_inicio, expediente_fim)
  ON public.metas_operacao TO authenticated;

-- Leitura: equipe interna e a TV (sem dado pessoal). Escrita: só admin. Sem
-- INSERT/DELETE — as linhas são fixas (seed acima).
DROP POLICY IF EXISTS sla_etapas_select ON public.sla_etapas;
CREATE POLICY sla_etapas_select ON public.sla_etapas FOR SELECT TO authenticated
  USING ((SELECT public.is_interno()) OR (SELECT public.is_painel_tv()));
DROP POLICY IF EXISTS sla_etapas_update ON public.sla_etapas;
CREATE POLICY sla_etapas_update ON public.sla_etapas FOR UPDATE TO authenticated
  USING ((SELECT public.meu_perfil_interno()) = 'admin')
  WITH CHECK ((SELECT public.meu_perfil_interno()) = 'admin');

DROP POLICY IF EXISTS metas_operacao_select ON public.metas_operacao;
CREATE POLICY metas_operacao_select ON public.metas_operacao FOR SELECT TO authenticated
  USING ((SELECT public.is_interno()) OR (SELECT public.is_painel_tv()));
DROP POLICY IF EXISTS metas_operacao_update ON public.metas_operacao;
CREATE POLICY metas_operacao_update ON public.metas_operacao FOR UPDATE TO authenticated
  USING ((SELECT public.meu_perfil_interno()) = 'admin')
  WITH CHECK ((SELECT public.meu_perfil_interno()) = 'admin');


-- ─────────────────────────────────────────────────────────────────────────────
-- 3. Função pura do SLA (espelhada em apps/interno/src/features/metricas/sla.ts)
-- ─────────────────────────────────────────────────────────────────────────────

-- null = etapa sem SLA (inativa ou fora da fila); 'ok' | 'aviso' | 'fora'.
-- Minutos na etapa < aviso → 'ok'; aviso ≤ minutos ≤ alerta → 'aviso';
-- minutos > alerta → 'fora' (mesma regra e vetores de sla.ts).
CREATE OR REPLACE FUNCTION public.sla_classificar(
  p_status text, p_desde timestamptz, p_agora timestamptz,
  p_aviso integer, p_alerta integer, p_ativo boolean
)
RETURNS text
LANGUAGE sql IMMUTABLE PARALLEL SAFE
SET search_path = public, pg_temp
AS $$
  SELECT CASE
    WHEN p_ativo IS NOT TRUE OR p_desde IS NULL OR p_agora IS NULL
      OR p_aviso IS NULL OR p_alerta IS NULL
      OR p_status NOT IN ('recebida', 'em_cadastro', 'instrucao_emitida', 'oc_gerada', 'oc_enviada')
      THEN NULL
    WHEN extract(epoch FROM (p_agora - p_desde)) / 60 > p_alerta THEN 'fora'
    WHEN extract(epoch FROM (p_agora - p_desde)) / 60 >= p_aviso THEN 'aviso'
    ELSE 'ok'
  END;
$$;
REVOKE ALL ON FUNCTION public.sla_classificar(text, timestamptz, timestamptz, integer, integer, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.sla_classificar(text, timestamptz, timestamptz, integer, integer, boolean) TO authenticated;

-- ─────────────────────────────────────────────────────────────────────────────
-- 4. Histórico de etapas e status_desde
-- ─────────────────────────────────────────────────────────────────────────────

ALTER TABLE public.solicitacoes ADD COLUMN IF NOT EXISTS status_desde timestamptz;
COMMENT ON COLUMN public.solicitacoes.status_desde IS
  'Quando a solicitação entrou na etapa atual (0079). Carimbado pelo servidor; '
  'base do SLA por etapa.';

CREATE TABLE IF NOT EXISTS public.solicitacao_transicoes (
  id             bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  solicitacao_id uuid NOT NULL REFERENCES public.solicitacoes(id) ON DELETE CASCADE,
  de_status      text,
  para_status    text NOT NULL,
  em             timestamptz NOT NULL,
  usuario_id     uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  fonte          text NOT NULL DEFAULT 'trigger' CHECK (fonte IN ('trigger', 'backfill'))
);
COMMENT ON TABLE public.solicitacao_transicoes IS
  'Cada mudança de etapa de uma solicitação (0079). Antes da 0079: reconstruído do '
  'log_auditoria (fonte=backfill). usuario_id só é legível por funções SECURITY '
  'DEFINER (Produtividade, só gestão) — privilégio de coluna.';

CREATE UNIQUE INDEX IF NOT EXISTS uq_solicitacao_transicao
  ON public.solicitacao_transicoes (solicitacao_id, em, para_status);
CREATE INDEX IF NOT EXISTS idx_transicoes_para_em ON public.solicitacao_transicoes (para_status, em);
CREATE INDEX IF NOT EXISTS idx_transicoes_em ON public.solicitacao_transicoes (em);
CREATE INDEX IF NOT EXISTS idx_transicoes_usuario_em ON public.solicitacao_transicoes (usuario_id, em)
  WHERE usuario_id IS NOT NULL;

ALTER TABLE public.solicitacao_transicoes ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.solicitacao_transicoes FROM PUBLIC, anon, authenticated;
GRANT SELECT (id, solicitacao_id, de_status, para_status, em, fonte)
  ON public.solicitacao_transicoes TO authenticated;
DROP POLICY IF EXISTS solicitacao_transicoes_select ON public.solicitacao_transicoes;
CREATE POLICY solicitacao_transicoes_select ON public.solicitacao_transicoes FOR SELECT TO authenticated
  USING ((SELECT public.is_interno()));

RESET lock_timeout;

-- =====================================================================
-- 0051 (+0052/0053) — RLS: helpers avaliados UMA vez por query
-- =====================================================================
-- PRECISA SER O ULTIMO BLOCO QUE TOCA POLICY. Nao e uma lista de policies: e uma
-- varredura sobre `pg_policies`, o estado vivo. Toda policy criada ACIMA e
-- reescrita aqui; toda policy criada ABAIXO ficaria de fora.
--
-- Por que existe: `is_interno()`, `meu_perfil_interno()`, `is_admin_parceiro()`,
-- `get_current_parceiro_id()` e `auth.uid()` chamadas direto no USING/WITH CHECK
-- sao avaliadas POR LINHA candidata, mesmo sendo STABLE. Dentro de um subselect
-- viram InitPlan — uma avaliacao por query. Medido em 2026-07-27: COUNT em
-- log_auditoria (44 mil linhas) caiu de 8,2 s para 142 ms, e perfis_usuarios
-- tinha acumulado 305 milhoes de seq scans numa tabela de 28 linhas.
--
-- Nenhuma condicao de acesso e adicionada, removida ou alterada: `(SELECT f())`
-- devolve o mesmo que `f()`. So a forma de avaliar muda.
--
-- Diferencas em relacao a migration 0051 original, ja incorporando 0052 e 0053:
--   * a tabela `rls_initplan_report` nao entra (era conferencia pos-deploy e a
--     0053 a removeu);
--   * a lista de policies e materializada ANTES do laco. A 0051 varreu o
--     catalogo alterando dentro do mesmo laco, e o cursor preguicoso devolveu
--     cada policy duas vezes (sem dano — a reescrita e determinística — mas
--     inflou a contagem de 79 para 158).
--
-- Idempotente: o lookbehind `(?<!SELECT )` impede re-encapsular o que ja esta
-- encapsulado, entao reexecutar nao gera `(SELECT (SELECT f()))`.

DO $do$
DECLARE
  r            record;
  v_novo_qual  text;
  v_novo_check text;
  v_sql        text;
  -- `\m` = inicio de palavra: evita casar o sufixo de um nome maior.
  c_padrao     text := '(?<!SELECT )\m(is_interno|meu_perfil_interno|is_admin_parceiro|get_current_parceiro_id|auth\.uid)\(\)';
BEGIN
  FOR r IN
    SELECT * FROM (
      SELECT schemaname, tablename, policyname, qual, with_check
        FROM pg_policies
       WHERE schemaname = 'public'
       ORDER BY tablename, policyname
    ) s
  LOOP
    v_novo_qual  := regexp_replace(r.qual,       c_padrao, '(SELECT \1())', 'g');
    v_novo_check := regexp_replace(r.with_check, c_padrao, '(SELECT \1())', 'g');

    CONTINUE WHEN v_novo_qual IS NOT DISTINCT FROM r.qual
              AND v_novo_check IS NOT DISTINCT FROM r.with_check;

    v_sql := format('ALTER POLICY %I ON %I.%I', r.policyname, r.schemaname, r.tablename);
    IF v_novo_qual IS NOT NULL THEN
      v_sql := v_sql || format(' USING (%s)', v_novo_qual);
    END IF;
    IF v_novo_check IS NOT NULL THEN
      v_sql := v_sql || format(' WITH CHECK (%s)', v_novo_check);
    END IF;

    EXECUTE v_sql;
  END LOOP;
END
$do$;

NOTIFY pgrst, 'reload schema';


-- =====================================================================
-- 0055 — Minimizacao LGPD: colunas de dado pessoal sem uso
-- =====================================================================
-- Nove colunas com dado pessoal que nenhum formulario, tela, relatorio, PDF,
-- exportacao ou policy usava (auditoria LGPD de 09/08/2026). Contagem no
-- remoto antes do drop: so `motoristas.rg`/`.antt` tinham 1 linha preenchida,
-- e era o motorista ficticio do seed 0002 — nenhum dado real foi perdido.
--
-- Este bloco fica DEPOIS dos CREATE TABLE que ainda declaram essas colunas, e
-- os dois caminhos convergem: em banco novo o CREATE cria e este DROP remove;
-- em banco vivo o CREATE IF NOT EXISTS e no-op e o DROP IF EXISTS tambem, se
-- ja tiver rodado. Nao toca em policy, entao pode ficar depois da varredura da
-- 0051 sem reintroduzir a regressao de InitPlan.

ALTER TABLE motoristas
  DROP COLUMN IF EXISTS rg,
  DROP COLUMN IF EXISTS antt,
  DROP COLUMN IF EXISTS subcontratada_id;

ALTER TABLE parceiro_motoristas
  DROP COLUMN IF EXISTS rg,
  DROP COLUMN IF EXISTS antt;

ALTER TABLE subcontratadas
  DROP COLUMN IF EXISTS contato_nome,
  DROP COLUMN IF EXISTS contato_telefone;

ALTER TABLE parceiro_subcontratadas
  DROP COLUMN IF EXISTS contato_nome,
  DROP COLUMN IF EXISTS contato_telefone;

NOTIFY pgrst, 'reload schema';


-- =====================================================================
-- 0063 + 0066 + 0067 + 0069 — Terminais: TCI, A.B/CSN e MRS Sao Bento
-- =====================================================================
-- Configuracao operacional, nao schema: marca os dois primeiros clientes que
-- exigem agendamento e cria a grade de cada um. Por ID — a conferencia no
-- remoto mostrou que a A.B esta gravada como 'A.B OPERADORA DE TERMINAIS' (sem
-- espaco depois do 'A.'), que o LIKE '%A. B.%' da 0061 nao alcanca.
--
-- ArcelorMittal (cb4d3528-...) e Metalsider (fc9eba1a-...) seguem desligados;
-- ligar cada um e um toggle na tela de Clientes.
--
-- Nao destrutivo: `terminal_nome` so e preenchido se estiver vazio, e as
-- janelas usam ON CONFLICT DO NOTHING — replay nao desfaz ajuste da equipe.

UPDATE clientes
   SET requer_agendamento = true,
       terminal_nome = COALESCE(NULLIF(btrim(terminal_nome), ''), 'TCI Itutinga')
 WHERE id = '99dbb554-5340-4b78-9e36-6eb7228d0835';

UPDATE clientes
   SET requer_agendamento = true,
       terminal_nome = COALESCE(NULLIF(btrim(terminal_nome), ''), 'A.B / CSN Pindamonhangaba')
 WHERE id = '652eb27d-c040-470a-8a96-314ae7011b59';

INSERT INTO terminal_janelas (cliente_id, hora, duracao_minutos, capacidade)
SELECT '99dbb554-5340-4b78-9e36-6eb7228d0835', g.h::time, 60, 4
  FROM generate_series(timestamp '2000-01-01 08:00',
                       timestamp '2000-01-01 16:00',
                       interval '1 hour') AS g(h)
ON CONFLICT (cliente_id, hora, tipo_veiculo) DO NOTHING;

-- A.B/CSN na forma FINAL da 0069: a grade dela NAO e uma so. Cacamba descarrega
-- as 01, 07, 13, 19 e 22; graneleiro so as 06 e as 13 — por isso 13:00 aparece
-- duas vezes, uma por tipo, o que a UNIQUE antiga (cliente_id, hora) proibia.
-- A duracao e a distancia ate o proximo slot DO MESMO TIPO.
INSERT INTO terminal_janelas (cliente_id, hora, tipo_veiculo, duracao_minutos, capacidade)
SELECT '652eb27d-c040-470a-8a96-314ae7011b59', g.hora, g.tipo, g.duracao, 10
  FROM (VALUES
          ('01:00'::time, 'cacamba',    360),
          ('07:00'::time, 'cacamba',    360),
          ('13:00'::time, 'cacamba',    360),
          ('19:00'::time, 'cacamba',    180),
          ('22:00'::time, 'cacamba',    180),
          ('06:00'::time, 'graneleiro', 420),
          ('13:00'::time, 'graneleiro', 360)
       ) AS g(hora, tipo, duracao)
ON CONFLICT (cliente_id, hora, tipo_veiculo) DO NOTHING;

-- Banco que ja tinha a grade antiga da 0063 (06/13/19 sem tipo): as linhas
-- ganham o tipo a que pertencem em vez de serem apagadas, e o 13:00 do
-- graneleiro entra pelo INSERT acima. So reescreve a duracao onde ela ainda
-- esta no valor da 0063 — ajuste que a equipe tenha feito na tela vale.
UPDATE terminal_janelas
   SET tipo_veiculo = 'graneleiro',
       duracao_minutos = CASE WHEN duracao_minutos = 360 THEN 420 ELSE duracao_minutos END
 WHERE cliente_id = '652eb27d-c040-470a-8a96-314ae7011b59'
   AND hora = '06:00' AND tipo_veiculo = 'todos';
UPDATE terminal_janelas
   SET tipo_veiculo = 'cacamba'
 WHERE cliente_id = '652eb27d-c040-470a-8a96-314ae7011b59'
   AND hora = '13:00' AND tipo_veiculo = 'todos';
UPDATE terminal_janelas
   SET tipo_veiculo = 'cacamba',
       duracao_minutos = CASE WHEN duracao_minutos = 360 THEN 180 ELSE duracao_minutos END
 WHERE cliente_id = '652eb27d-c040-470a-8a96-314ae7011b59'
   AND hora = '19:00' AND tipo_veiculo = 'todos';

-- ---------- 0066 — MRS Estacao Sao Bento (Mogi das Cruzes) ----------
-- Primeiro terminal a mostrar que "segue o padrao do TCI" era o FORMATO (slots
-- discretos), nao os numeros: 07:00-17:30 em janelas de 30 min com 3 vagas, o
-- que da 66/dia contra 36 do TCI e 30 da A.B. Janela de meia hora rende o dobro
-- de slots — a diferenca e real, nao erro de cadastro.
--
-- Ultimo slot em 17:30 porque "das 7 as 18" foi lido como horario de
-- funcionamento: a ultima janela inteira termina 18:00.
UPDATE clientes
   SET requer_agendamento = true,
       terminal_nome = COALESCE(NULLIF(btrim(terminal_nome), ''),
                                'MRS São Bento — Mogi das Cruzes')
 WHERE id = '0281905e-646a-431f-abf1-80d7d7e757e1';

INSERT INTO terminal_janelas (cliente_id, hora, duracao_minutos, capacidade)
SELECT '0281905e-646a-431f-abf1-80d7d7e757e1', g.h::time, 30, 3
  FROM generate_series(timestamp '2000-01-01 07:00',
                       timestamp '2000-01-01 17:30',
                       interval '30 minutes') AS g(h)
ON CONFLICT (cliente_id, hora, tipo_veiculo) DO NOTHING;

-- ---------- 0067 — Regra do TCI: exige telefone do motorista ----------
-- `observacoes_agendamento` e o que o painel mostra como "Regra do terminal",
-- e e onde exigencia especifica de um terminal vive — em vez de virar coluna
-- nova a cada pedido. Acrescenta em linha nova se a equipe ja escreveu algo, e
-- nao mexe se telefone ja estiver mencionado (reexecutar nao duplica).
UPDATE clientes
   SET observacoes_agendamento = CASE
         WHEN observacoes_agendamento IS NULL OR btrim(observacoes_agendamento) = ''
           THEN 'Exige o telefone do motorista no agendamento.'
         WHEN observacoes_agendamento ILIKE '%telefone%'
           THEN observacoes_agendamento
         ELSE btrim(observacoes_agendamento) || E'\nExige o telefone do motorista no agendamento.'
       END
 WHERE id = '99dbb554-5340-4b78-9e36-6eb7228d0835';

-- Aviso, nao erro: a equipe vai ajustar capacidade quando confirmar os numeros
-- com cada terminal, e este arquivo roda em UMA transacao — abortar por
-- divergencia legitima derrubaria o replay inteiro.
DO $$
DECLARE
  v_tci integer;
  v_ab  integer;
BEGIN
  SELECT COALESCE(sum(capacidade), 0) INTO v_tci FROM terminal_janelas
   WHERE cliente_id = '99dbb554-5340-4b78-9e36-6eb7228d0835' AND ativo;
  SELECT COALESCE(sum(capacidade), 0) INTO v_ab  FROM terminal_janelas
   WHERE cliente_id = '652eb27d-c040-470a-8a96-314ae7011b59' AND ativo;
  -- A.B: 70 = 5 slots de cacamba + 2 de graneleiro, 10 vagas cada (0069). Eram
  -- 30 enquanto a grade era uma so. O numero e referencia da LHG; a vaga real
  -- vive no sistema do terminal.
  IF v_tci <> 36 OR v_ab <> 70 THEN
    RAISE WARNING 'Grade fora do padrao da SPEC: TCI=% (padrao 36), A.B=% (padrao 70).', v_tci, v_ab;
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';


-- =====================================================================
-- 0074 — Layout preferido por usuario (modo ERP, fase 1). So DDL + RPC,
-- sem policy: fica no fim, antes da secao 12.
-- =====================================================================
ALTER TABLE perfis_usuarios
  ADD COLUMN IF NOT EXISTS layout_preferido text NOT NULL DEFAULT 'classico';

ALTER TABLE perfis_usuarios DROP CONSTRAINT IF EXISTS perfis_usuarios_layout_preferido_check;
ALTER TABLE perfis_usuarios ADD CONSTRAINT perfis_usuarios_layout_preferido_check
  CHECK (layout_preferido IN ('classico', 'erp'));

-- ============================================================
-- RPC: o usuário troca só o PRÓPRIO layout
-- ============================================================
-- O UPDATE em perfis_usuarios é admin-only (0025), para ninguém escalar o
-- próprio `perfil` pela API. Mesmo desenho do `atualizar_meu_nome`: a função
-- toca uma coluna só, da própria linha.
--
-- Voltar ao clássico é sempre permitido, para qualquer perfil — se alguém for
-- rebaixado de analista com o ERP ligado, precisa conseguir sair dele.

CREATE OR REPLACE FUNCTION definir_meu_layout(p_layout text)
RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp
AS $$
BEGIN
  IF p_layout IS NULL OR p_layout NOT IN ('classico', 'erp') THEN
    RAISE EXCEPTION 'layout invalido: %', p_layout USING ERRCODE = 'check_violation';
  END IF;

  IF p_layout = 'erp' AND COALESCE(meu_perfil_interno(), '') NOT IN ('admin', 'analista') THEN
    RAISE EXCEPTION 'forbidden: o modo ERP esta em piloto (admin e analista)'
      USING ERRCODE = 'insufficient_privilege';
  END IF;

  UPDATE perfis_usuarios
     SET layout_preferido = p_layout
   WHERE user_id = auth.uid() AND ativo = true;
END;
$$;

REVOKE ALL ON FUNCTION definir_meu_layout(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION definir_meu_layout(text) TO authenticated;

NOTIFY pgrst, 'reload schema';


-- =====================================================================
-- 0075 — Parceiro carrega retorno pelo portal: clientes_publicos com
-- minerio E retorno, view cargas_retorno_publicas, local_carregamento em
-- portal_solicitacoes e portal_editar_solicitacao com p_tipo. So views +
-- RPC, sem policy: fica no fim, antes da secao 12.
-- =====================================================================
-- ============================================================
-- 1. clientes_publicos — minerio E retorno
-- ============================================================
-- CREATE OR REPLACE (e nao DROP + CREATE): as colunas novas entram no FIM, o
-- que o Postgres aceita, e a view mantem os GRANTs. Mesmo assim o REVOKE do
-- anon vem colado aqui (0072): se um dia isto virar DROP + CREATE, o anon
-- recuperaria o SELECT pelos default privileges.
CREATE OR REPLACE VIEW clientes_publicos
WITH (security_invoker = false) AS
SELECT id, razao_social, cidade, uf,
       requer_agendamento, terminal_nome, antecedencia_minima_horas,
       cliente_minerio, cliente_retorno
FROM clientes
WHERE ativo = true
  AND (cliente_minerio = true OR cliente_retorno = true);

REVOKE ALL ON clientes_publicos FROM anon;
REVOKE ALL ON clientes_publicos FROM public;
GRANT SELECT ON clientes_publicos TO authenticated;

COMMENT ON VIEW clientes_publicos IS
  'Clientes ativos (minerio ou retorno) com colunas seguras para o Portal de '
  'Parceiros. Desde a 0075 o parceiro tambem carrega retorno; as flags '
  'cliente_minerio/cliente_retorno separam as listas no portal. Inclui os campos '
  'ESTRUTURADOS de agendamento (0061); o texto livre `observacoes_agendamento` '
  'fica de fora de proposito (0062). Legivel apenas por `authenticated` (0072) '
  '— ao recriar a view, repetir o REVOKE do anon.';

-- ============================================================
-- 2. cargas_retorno_publicas — o seletor de retorno do portal
-- ============================================================
-- `cargas_retorno` tem SELECT so para o interno (0025). O parceiro le por aqui,
-- sem `observacoes` (texto livre da equipe) e sem autoria.
CREATE OR REPLACE VIEW cargas_retorno_publicas
WITH (security_invoker = false) AS
SELECT cr.id, cr.cliente_id, cr.local_carregamento,
       c.razao_social, c.cidade, c.uf
FROM cargas_retorno cr
JOIN clientes c ON c.id = cr.cliente_id
WHERE cr.ativo = true
  AND c.ativo = true;

-- View nova nasce legivel pelo anon (default privileges do schema — 0072).
REVOKE ALL ON cargas_retorno_publicas FROM anon;
REVOKE ALL ON cargas_retorno_publicas FROM public;
GRANT SELECT ON cargas_retorno_publicas TO authenticated;

COMMENT ON VIEW cargas_retorno_publicas IS
  'Cargas de retorno ativas (cliente + local de carregamento) para o Portal de '
  'Parceiros abrir solicitacao de retorno (0075). Sem `observacoes` (texto livre '
  'da equipe). Legivel apenas por `authenticated` — ao recriar, repetir o REVOKE.';

-- ============================================================
-- 3. portal_solicitacoes — expoe local_carregamento
-- ============================================================
-- Coluna nova no FIM: CREATE OR REPLACE aceita, e os GRANTs ficam.
CREATE OR REPLACE VIEW portal_solicitacoes
WITH (security_invoker = false) AS
SELECT id, numero_interno, tipo, status, origem,
       parceiro_id, parceiro_usuario_id, parceiro_motorista_id,
       parceiro_veiculo_id, parceiro_carreta_id,
       parceiro_primeira_carreta_id, parceiro_dolly_id,
       parceiro_subcontratada_id,
       cliente_id, pamcard_status, pamcard_numero,
       observacoes, created_at, enviada_em, finalizada_em,
       local_carregamento
FROM solicitacoes
WHERE origem = 'parceiro' AND parceiro_id = get_current_parceiro_id();

GRANT SELECT ON portal_solicitacoes TO authenticated;

COMMENT ON VIEW portal_solicitacoes IS
  'Solicitações do parceiro logado, apenas com colunas seguras. O portal lê '
  'por aqui; o parceiro não tem policy de SELECT na tabela solicitacoes. '
  '`local_carregamento` desde a 0075 (carga de retorno escolhida).';

-- ============================================================
-- 4. portal_editar_solicitacao — tipo e local de carregamento
-- ============================================================
-- Assinatura muda (2 parametros a mais), entao a antiga sai: duas sobrecargas
-- deixariam o PostgREST sem saber qual chamar.
DROP FUNCTION IF EXISTS portal_editar_solicitacao(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid,text,text,text);

CREATE OR REPLACE FUNCTION portal_editar_solicitacao(
  p_id uuid,
  p_motorista uuid,
  p_veiculo uuid,
  p_carreta uuid,
  p_primeira_carreta uuid,
  p_dolly uuid,
  p_subcontratada uuid,
  p_cliente uuid,
  p_pamcard_status text,
  p_pamcard_numero text,
  p_observacoes text,
  p_tipo text DEFAULT NULL,
  p_local_carregamento text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_parceiro uuid := get_current_parceiro_id();
BEGIN
  IF v_parceiro IS NULL THEN
    RAISE EXCEPTION 'Sessao de parceiro nao identificada.' USING ERRCODE = '42501';
  END IF;

  IF p_tipo IS NOT NULL AND p_tipo NOT IN ('carregamento', 'retorno') THEN
    RAISE EXCEPTION 'Tipo invalido: %', p_tipo USING ERRCODE = '22023';
  END IF;

  IF p_tipo = 'retorno' AND NULLIF(btrim(p_local_carregamento), '') IS NULL THEN
    RAISE EXCEPTION 'Retorno exige a carga de retorno (local de carregamento).'
      USING ERRCODE = '22023';
  END IF;

  UPDATE solicitacoes SET
    parceiro_motorista_id        = p_motorista,
    parceiro_veiculo_id          = p_veiculo,
    parceiro_carreta_id          = p_carreta,
    parceiro_primeira_carreta_id = p_primeira_carreta,
    parceiro_dolly_id            = p_dolly,
    parceiro_subcontratada_id    = p_subcontratada,
    cliente_id                   = p_cliente,
    pamcard_status               = p_pamcard_status,
    pamcard_numero               = p_pamcard_numero,
    observacoes                  = p_observacoes,
    -- p_tipo NULL = chamada antiga: tipo e local ficam como estao. No minerio o
    -- local e da equipe (define no processamento), entao sai em branco.
    tipo               = COALESCE(p_tipo, tipo),
    local_carregamento = CASE
                           WHEN p_tipo IS NULL       THEN local_carregamento
                           WHEN p_tipo = 'retorno'   THEN btrim(p_local_carregamento)
                           ELSE NULL
                         END
  WHERE id = p_id
    AND origem = 'parceiro'
    AND parceiro_id = v_parceiro
    AND status = 'recebida';

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Solicitacao nao encontrada ou nao editavel (ja em processamento).'
      USING ERRCODE = 'PT409';
  END IF;

  RETURN p_id;
END;
$$;

COMMENT ON FUNCTION portal_editar_solicitacao(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid,text,text,text,text,text) IS
  'Edita os campos do parceiro de uma solicitacao propria enquanto status=recebida. '
  'SECURITY DEFINER porque o parceiro nao tem SELECT em solicitacoes; valida posse '
  '(parceiro_id) e status no corpo. ERRCODE PT409 quando nada e editavel. '
  'Desde a 0075 aceita p_tipo/p_local_carregamento (retorno pelo portal).';

REVOKE ALL ON FUNCTION portal_editar_solicitacao(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid,text,text,text,text,text) FROM public, anon;
GRANT EXECUTE ON FUNCTION portal_editar_solicitacao(uuid,uuid,uuid,uuid,uuid,uuid,uuid,uuid,text,text,text,text,text) TO authenticated;

-- Conferencia: as duas views do seletor precisam responder a quem tem sessao e
-- a ninguem sem ela.
DO $$
BEGIN
  IF has_table_privilege('anon', 'clientes_publicos', 'SELECT')
     OR has_table_privilege('anon', 'cargas_retorno_publicas', 'SELECT') THEN
    RAISE EXCEPTION 'anon le clientes_publicos/cargas_retorno_publicas — o REVOKE nao pegou.';
  END IF;

  IF NOT has_table_privilege('authenticated', 'clientes_publicos', 'SELECT')
     OR NOT has_table_privilege('authenticated', 'cargas_retorno_publicas', 'SELECT') THEN
    RAISE EXCEPTION 'authenticated sem SELECT nas views do portal — o seletor quebraria.';
  END IF;
END $$;

NOTIFY pgrst, 'reload schema';


-- =====================================================================
-- 0079 (parte B) e 0080 — Dashboards: backfill, carimbos, hook com o painel_tv,
-- fuso America/Campo_Grande, origem LGPD da TV e RPCs. NO FIM: redefine funções
-- que blocos acima recriam (hook 0077, limite diário 0022, agendamento 0068/0069,
-- registrar_acesso 0059, registrar_aceite_termos 0070).
-- =====================================================================

SET lock_timeout = '5s';

-- ═════════════════════════════════════════════════════════════════════════════
-- PARTE B — dados, triggers e funções que sobrescrevem as antigas
-- (no cumulative-schema: no FIM, para vencer as versões antigas recriadas lá)
-- ═════════════════════════════════════════════════════════════════════════════

-- Qual login é o agente de WhatsApp (0078). Só existe se a 0078 já rodou.
DO $$
BEGIN
  IF to_regclass('public.agente_config') IS NOT NULL THEN
    ALTER TABLE public.agente_config
      ADD COLUMN IF NOT EXISTS usuario_id uuid REFERENCES auth.users(id) ON DELETE SET NULL;
    COMMENT ON COLUMN public.agente_config.usuario_id IS
      'Login (auth.users) que o agente usa (0079). A Produtividade mostra esse usuário '
      'numa linha separada, fora dos totais da equipe. Preencher uma vez (admin).';
  END IF;
END $$;

-- 4a. Backfill das transições a partir do log (antes dos triggers novos).
--     Recorte: só o log anterior à primeira transição gravada por trigger, para
--     uma reexecução não duplicar o que o trigger já escreveu.
WITH corte AS (
  SELECT coalesce(min(em), 'infinity'::timestamptz) AS t
  FROM public.solicitacao_transicoes WHERE fonte = 'trigger'
),
criacao AS (
  SELECT DISTINCT ON (s.id)
         s.id AS solicitacao_id,
         -- Sem NENHUM log (anonimizadas pela 0057, escritas com replica): a única
         -- transição é a criação já no status atual (lacuna declarada no plano).
         coalesce(l.dados_depois ->> 'status',
                  CASE WHEN NOT EXISTS (SELECT 1 FROM public.log_auditoria x
                                         WHERE x.tabela = 'solicitacoes' AND x.registro_id = s.id)
                       THEN s.status END,
                  'recebida') AS para_status,
         s.created_at AS em,
         coalesce(l.usuario_id, s.created_by) AS usuario_id
  FROM public.solicitacoes s
  LEFT JOIN public.log_auditoria l
    ON l.tabela = 'solicitacoes' AND l.acao = 'INSERT' AND l.registro_id = s.id
  ORDER BY s.id, l.created_at
)
INSERT INTO public.solicitacao_transicoes (solicitacao_id, de_status, para_status, em, usuario_id, fonte)
SELECT c.solicitacao_id, NULL, c.para_status, c.em,
       CASE WHEN EXISTS (SELECT 1 FROM auth.users u WHERE u.id = c.usuario_id) THEN c.usuario_id END,
       'backfill'
FROM criacao c, corte
WHERE c.em < corte.t
ON CONFLICT (solicitacao_id, em, para_status) DO NOTHING;

WITH corte AS (
  SELECT coalesce(min(em), 'infinity'::timestamptz) AS t
  FROM public.solicitacao_transicoes WHERE fonte = 'trigger'
)
INSERT INTO public.solicitacao_transicoes (solicitacao_id, de_status, para_status, em, usuario_id, fonte)
SELECT l.registro_id, l.dados_antes ->> 'status', l.dados_depois ->> 'status', l.created_at,
       CASE WHEN EXISTS (SELECT 1 FROM auth.users u WHERE u.id = l.usuario_id) THEN l.usuario_id END,
       'backfill'
FROM public.log_auditoria l
JOIN public.solicitacoes s ON s.id = l.registro_id
CROSS JOIN corte
WHERE l.tabela = 'solicitacoes'
  AND l.acao = 'UPDATE'
  AND l.dados_depois ? 'status'
  AND (l.dados_antes ->> 'status') IS DISTINCT FROM (l.dados_depois ->> 'status')
  AND l.created_at < corte.t
ON CONFLICT (solicitacao_id, em, para_status) DO NOTHING;

-- 4b. Backfill de status_desde: a última entrada no status atual; na falta,
--     updated_at; na falta, created_at. Sem mexer em updated_at nem gerar log.
ALTER TABLE public.solicitacoes DISABLE TRIGGER trg_solicitacoes_updated;
ALTER TABLE public.solicitacoes DISABLE TRIGGER aud_solicitacoes;

UPDATE public.solicitacoes s
SET status_desde = coalesce(
  (SELECT max(t.em) FROM public.solicitacao_transicoes t
    WHERE t.solicitacao_id = s.id AND t.para_status = s.status),
  s.updated_at, s.created_at)
WHERE s.status_desde IS NULL;

ALTER TABLE public.solicitacoes ENABLE TRIGGER trg_solicitacoes_updated;
ALTER TABLE public.solicitacoes ENABLE TRIGGER aud_solicitacoes;

ALTER TABLE public.solicitacoes ALTER COLUMN status_desde SET DEFAULT now();
ALTER TABLE public.solicitacoes ALTER COLUMN status_desde SET NOT NULL;

-- 4c. Carimbos no servidor. BEFORE INSERT OR UPDATE sem `OF status`: o valor que
--     o cliente mandar para status_desde/finalizada_em é sempre ignorado.
--     O nome "zz" faz este trigger rodar DEPOIS dos outros BEFORE INSERT
--     (sanitizador do parceiro, rate limit), que podem reescrever o status.
CREATE OR REPLACE FUNCTION public.solicitacao_carimbos()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    NEW.status_desde := now();
    NEW.finalizada_em := CASE WHEN NEW.status = 'finalizada' THEN now() END;
  ELSIF NEW.status IS DISTINCT FROM OLD.status THEN
    NEW.status_desde := now();
    NEW.finalizada_em := CASE WHEN NEW.status = 'finalizada' THEN now() END;
    -- Entrou em "OC enviada": o servidor carimba (reenvio sem mudar de etapa
    -- continua podendo atualizar enviada_em, como hoje).
    IF NEW.status = 'oc_enviada' THEN
      NEW.enviada_em := now();
    END IF;
  ELSE
    NEW.status_desde := OLD.status_desde;
    NEW.finalizada_em := OLD.finalizada_em;
  END IF;
  RETURN NEW;
END;
$$;
REVOKE ALL ON FUNCTION public.solicitacao_carimbos() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_solicitacoes_zz_carimbos ON public.solicitacoes;
CREATE TRIGGER trg_solicitacoes_zz_carimbos BEFORE INSERT OR UPDATE ON public.solicitacoes
  FOR EACH ROW EXECUTE FUNCTION public.solicitacao_carimbos();

-- 4d. Uma linha de transição por mudança de etapa (e na criação).
--     SECURITY DEFINER: authenticated não tem INSERT na tabela.
--     Emergência (bug em produção): ALTER TABLE solicitacoes DISABLE TRIGGER trg_registra_transicao;
CREATE OR REPLACE FUNCTION public.registra_transicao()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_user uuid;
BEGIN
  BEGIN
    v_user := auth.uid();
  EXCEPTION WHEN OTHERS THEN
    v_user := NULL;
  END;
  IF TG_OP = 'INSERT' OR NEW.status IS DISTINCT FROM OLD.status THEN
    INSERT INTO solicitacao_transicoes (solicitacao_id, de_status, para_status, em, usuario_id, fonte)
    VALUES (NEW.id, CASE WHEN TG_OP = 'UPDATE' THEN OLD.status END, NEW.status, now(), v_user, 'trigger')
    ON CONFLICT (solicitacao_id, em, para_status) DO NOTHING;
  END IF;
  RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION public.registra_transicao() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_registra_transicao ON public.solicitacoes;
CREATE TRIGGER trg_registra_transicao AFTER INSERT OR UPDATE OF status ON public.solicitacoes
  FOR EACH ROW EXECUTE FUNCTION public.registra_transicao();

-- 4e. Índices dos painéis.
CREATE INDEX IF NOT EXISTS idx_solicitacoes_finalizada_em ON public.solicitacoes (finalizada_em)
  WHERE finalizada_em IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_solicitacoes_fila ON public.solicitacoes (status, status_desde)
  WHERE status IN ('recebida', 'em_cadastro', 'instrucao_emitida', 'oc_gerada', 'oc_enviada');
CREATE INDEX IF NOT EXISTS idx_solicitacoes_validade_aberta ON public.solicitacoes (validade_fim)
  WHERE status IN ('oc_gerada', 'oc_enviada');

-- ─────────────────────────────────────────────────────────────────────────────
-- 5. Hook de inatividade (0077) com o ramo do painel_tv
-- ─────────────────────────────────────────────────────────────────────────────

-- Corpo idêntico ao da 0077, mais o ramo do painel_tv no início: a conta da TV
-- não sofre o limite de 50/60 min (decisão D4). Só ela — o acesso dela é mínimo.
CREATE OR REPLACE FUNCTION public.hook_limite_inatividade(event jsonb)
RETURNS jsonb
LANGUAGE plpgsql VOLATILE SET search_path = public, pg_temp
AS $$
DECLARE
  v_sessao  uuid;
  v_user    uuid;
  v_ultima  timestamptz;
BEGIN
  v_sessao := nullif(event -> 'claims' ->> 'session_id', '')::uuid;
  v_user   := nullif(event ->> 'user_id', '')::uuid;

  IF v_sessao IS NULL OR v_user IS NULL THEN
    RETURN event;
  END IF;

  -- 0079: a conta da TV renova sempre.
  IF public.usuario_e_painel_tv(v_user) THEN
    RETURN event;
  END IF;

  IF event ->> 'authentication_method' IS DISTINCT FROM 'token_refresh' THEN
    INSERT INTO sessao_atividade (session_id, user_id, ultima_atividade)
    VALUES (v_sessao, v_user, now())
    ON CONFLICT (session_id) DO UPDATE SET ultima_atividade = now();

    -- Faxina barata, pelo índice de user_id: sessões antigas do mesmo usuário.
    DELETE FROM sessao_atividade
     WHERE user_id = v_user
       AND session_id <> v_sessao
       AND ultima_atividade < now() - interval '1 day';

    RETURN event;
  END IF;

  SELECT ultima_atividade INTO v_ultima
    FROM sessao_atividade
   WHERE session_id = v_sessao;

  IF NOT FOUND THEN
    INSERT INTO sessao_atividade (session_id, user_id, ultima_atividade)
    VALUES (v_sessao, v_user, now())
    ON CONFLICT (session_id) DO NOTHING;
    RETURN event;
  END IF;

  IF v_ultima < now() - interval '60 minutes' THEN
    RETURN jsonb_build_object(
      'error', jsonb_build_object(
        'http_code', 401,
        'message', 'Sessao encerrada por inatividade.'
      )
    );
  END IF;

  RETURN event;
EXCEPTION WHEN OTHERS THEN
  RAISE WARNING 'hook_limite_inatividade: % (%) — token liberado', SQLERRM, SQLSTATE;
  RETURN event;
END;
$$;
REVOKE ALL ON FUNCTION public.hook_limite_inatividade(jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.hook_limite_inatividade(jsonb) TO supabase_auth_admin;

-- ─────────────────────────────────────────────────────────────────────────────
-- 6. Fuso da operação: America/Campo_Grande (corpos iguais aos vigentes, só o fuso muda)
-- ─────────────────────────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.check_portal_rate_limit_diario()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_count integer;
  v_limite constant integer := 50;
BEGIN
  IF NEW.origem <> 'parceiro' OR NEW.parceiro_usuario_id IS NULL THEN
    RETURN NEW;
  END IF;

  SELECT count(*)::int INTO v_count
  FROM solicitacoes
  WHERE parceiro_usuario_id = NEW.parceiro_usuario_id
    AND (created_at AT TIME ZONE 'America/Campo_Grande')::date
        = (now()        AT TIME ZONE 'America/Campo_Grande')::date;

  IF v_count >= v_limite THEN
    RAISE EXCEPTION
      'Limite diario de % solicitacoes por usuario atingido. Tente novamente amanha.',
      v_limite
      USING ERRCODE = 'PT429';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION public.portal_solicitar_agendamento(p_solicitacao_id uuid, p_data_preferida date, p_hora_preferida time without time zone, p_observacoes text, p_nota_fiscal text DEFAULT NULL::text, p_tipo_veiculo text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_parceiro uuid := get_current_parceiro_id();
  v_status text; v_cliente uuid; v_requer boolean; v_antecedencia integer;
  v_min_data date; v_slots integer; v_separa boolean; v_tipo text;
  v_nota text; v_id uuid;
BEGIN
  IF v_parceiro IS NULL THEN
    RAISE EXCEPTION 'Sessao de parceiro nao identificada.' USING ERRCODE = '42501';
  END IF;
  SELECT s.status, s.cliente_id, c.requer_agendamento, c.antecedencia_minima_horas
    INTO v_status, v_cliente, v_requer, v_antecedencia
    FROM solicitacoes s LEFT JOIN clientes c ON c.id = s.cliente_id
   WHERE s.id = p_solicitacao_id AND s.origem = 'parceiro' AND s.parceiro_id = v_parceiro;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Solicitacao nao encontrada.' USING ERRCODE = 'PT404';
  END IF;
  IF v_requer IS NOT TRUE THEN
    RAISE EXCEPTION 'Esta rota nao exige agendamento.' USING ERRCODE = 'PT409';
  END IF;
  -- A NF nasce no carregamento: antes da OC enviada o pedido chega cedo demais.
  IF v_status NOT IN ('oc_enviada','finalizada') THEN
    RAISE EXCEPTION 'O agendamento so pode ser pedido depois que a carga sai (OC enviada).'
      USING ERRCODE = 'PT409';
  END IF;
  IF p_data_preferida IS NULL THEN
    RAISE EXCEPTION 'Informe a data desejada.' USING ERRCODE = '22004';
  END IF;
  -- Fuso explicito: o servidor roda em UTC e o front calcula a data minima no
  -- relogio local. Sem isto, das 21h em diante o SisLog recusaria uma data que
  -- a propria tela acabou de oferecer (mesmo motivo do dia-calendario da 0022).
  v_min_data := ((now() AT TIME ZONE 'America/Campo_Grande')
                 + make_interval(hours => COALESCE(v_antecedencia, 0)))::date;
  IF p_data_preferida < v_min_data THEN
    RAISE EXCEPTION 'Este terminal exige % h de antecedencia.', COALESCE(v_antecedencia, 0)
      USING ERRCODE = 'PT422';
  END IF;
  -- 0069 — o tipo de veiculo decide QUAL grade vale. Terminal que separa exige
  -- o tipo mesmo sem hora escolhida: quem vai agendar precisa saber em qual
  -- fila entrar.
  v_tipo := NULLIF(btrim(lower(p_tipo_veiculo)), '');
  IF v_tipo IS NOT NULL AND v_tipo NOT IN ('cacamba','graneleiro') THEN
    RAISE EXCEPTION 'Tipo de veiculo invalido: % (use cacamba ou graneleiro).', v_tipo
      USING ERRCODE = '22023';
  END IF;
  SELECT EXISTS (SELECT 1 FROM terminal_janelas
                  WHERE cliente_id = v_cliente AND ativo = true
                    AND tipo_veiculo <> 'todos') INTO v_separa;
  IF v_separa AND v_tipo IS NULL THEN
    RAISE EXCEPTION 'Informe o tipo de veiculo: este terminal tem horarios diferentes por tipo.'
      USING ERRCODE = 'PT422';
  END IF;
  IF p_hora_preferida IS NOT NULL THEN
    SELECT count(*) INTO v_slots FROM terminal_janelas
     WHERE cliente_id = v_cliente AND ativo = true;
    IF v_slots > 0 AND NOT EXISTS (
      SELECT 1 FROM terminal_janelas
       WHERE cliente_id = v_cliente AND ativo = true AND hora = p_hora_preferida
         AND (tipo_veiculo = 'todos' OR v_tipo IS NULL OR tipo_veiculo = v_tipo)) THEN
      RAISE EXCEPTION 'Horario indisponivel na grade deste terminal para este tipo de veiculo.'
        USING ERRCODE = 'PT422';
    END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM agendamentos
              WHERE solicitacao_id = p_solicitacao_id
                AND status IN ('solicitado','em_andamento','agendado')) THEN
    RAISE EXCEPTION 'Ja existe um agendamento em aberto para esta solicitacao.'
      USING ERRCODE = 'PT409';
  END IF;
  -- Teto de tamanho: numero de nota nao passa disso, e o campo e livre.
  v_nota := NULLIF(left(btrim(p_nota_fiscal), 40), '');
  INSERT INTO agendamentos (solicitacao_id, data_preferida, hora_preferida, observacoes,
                            nota_fiscal, nota_fiscal_origem, tipo_veiculo)
  VALUES (p_solicitacao_id, p_data_preferida, p_hora_preferida, NULLIF(btrim(p_observacoes), ''),
          v_nota, CASE WHEN v_nota IS NULL THEN NULL ELSE 'manual' END, v_tipo)
  RETURNING id INTO v_id;
  RETURN v_id;
END; $function$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 6b. LGPD: aceite do termo e registro de acesso da conta da TV contam como
--     'interno' (corpos iguais aos vigentes, só a origem muda)
-- ─────────────────────────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.registrar_aceite_termos(p_versao text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_user   uuid := auth.uid();
  v_versao text := NULLIF(btrim(left(p_versao, 40)), '');
  v_origem text;
  v_id     uuid;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Sessao nao identificada.' USING ERRCODE = '42501';
  END IF;
  IF v_versao IS NULL THEN
    RAISE EXCEPTION 'Versao do termo nao informada.' USING ERRCODE = '22004';
  END IF;

  -- 0079: a conta da TV não é is_interno(), mas também não é do portal.
  v_origem := CASE WHEN is_interno() OR is_painel_tv() THEN 'interno' ELSE 'portal' END;

  INSERT INTO termos_aceite (user_id, versao, origem)
  VALUES (v_user, v_versao, v_origem)
  ON CONFLICT (user_id, versao) DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NULL THEN
    SELECT id INTO v_id FROM termos_aceite
     WHERE user_id = v_user AND versao = v_versao;
  END IF;

  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.registrar_acesso(p_acao text, p_recurso text DEFAULT NULL::text, p_detalhe jsonb DEFAULT NULL::jsonb)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_user uuid := auth.uid(); v_headers json; v_ip text; v_ua text;
  v_origem text; v_detalhe jsonb; v_id uuid;
BEGIN
  IF v_user IS NULL THEN RETURN NULL; END IF;
  IF p_acao NOT IN ('export_csv', 'download_oc_pdf', 'abrir_anexo',
                    'abrir_documento_agendamento', 'copiar_cpf') THEN
    RETURN NULL;  -- entrada invalida nao derruba o fluxo do usuario
  END IF;
  BEGIN v_headers := current_setting('request.headers', true)::json;
  EXCEPTION WHEN OTHERS THEN v_headers := NULL; END;
  IF v_headers IS NOT NULL THEN
    v_ip := NULLIF(btrim(split_part(v_headers ->> 'x-forwarded-for', ',', 1)), '');
    v_ua := left(v_headers ->> 'user-agent', 500);
  END IF;
  -- 0079: a conta da TV não é is_interno(), mas também não é do portal.
  v_origem := CASE WHEN is_interno() OR is_painel_tv() THEN 'interno' ELSE 'portal' END;
  v_detalhe := p_detalhe;
  IF v_detalhe IS NOT NULL AND length(v_detalhe::text) > 1024 THEN
    v_detalhe := jsonb_build_object('truncado', true);
  END IF;
  INSERT INTO log_acesso (usuario_id, acao, recurso, detalhe, ip, user_agent, origem)
  VALUES (v_user, p_acao, left(p_recurso, 120), v_detalhe, v_ip, v_ua, v_origem)
  RETURNING id INTO v_id;
  RETURN v_id;
END; $function$;

-- ─────────────────────────────────────────────────────────────────────────────
-- 7. Consulta de consistência (rodar depois de aplicar; tudo deve dar 0)
-- ─────────────────────────────────────────────────────────────────────────────
-- SELECT
--   (SELECT count(*) FROM solicitacoes WHERE status_desde IS NULL) AS sem_status_desde,
--   (SELECT count(*) FROM solicitacoes WHERE status = 'finalizada' AND finalizada_em IS NULL) AS finalizada_sem_carimbo,
--   (SELECT count(*) FROM solicitacoes s WHERE s.status IS DISTINCT FROM (
--      SELECT t.para_status FROM solicitacao_transicoes t WHERE t.solicitacao_id = s.id
--      ORDER BY t.em DESC, t.id DESC LIMIT 1)) AS ultima_transicao_diferente;

RESET lock_timeout;

NOTIFY pgrst, 'reload schema';

-- 0080 — Dashboards operacionais: funções de leitura (RPCs) do Painel, do Modo
-- TV, dos Relatórios e da Produtividade, e o salvamento atômico de Metas e SLA.
--
-- Plano: .omc/plans/dashboards-operacionais.md (v2), §1 e §2.5. Contrato dos
-- retornos: apps/interno/src/features/metricas/tipos.ts (mesmos nomes de campo).
--
-- Convenções:
--   * fuso da operação: America/Campo_Grande (dia e hora sempre cortados aqui);
--   * p_de/p_ate são DATAS inclusivas; o intervalo efetivo é
--     [p_de 00:00 MS, least(p_ate+1 00:00 MS, now())) e o período anterior é o
--     mesmo intervalo deslocado para trás pelo tamanho do período;
--   * durações em MINUTOS, percentis com o n junto, frações 0–1 em *_pct;
--   * filtros comuns F: p_origem ('todas' | 'interno' = tudo que não é parceiro
--     | 'parceiro'), p_cliente_id, p_local ('Sem local' = local vazio).
--   * painel_* e relatorio_produtividade são SECURITY DEFINER com checagem
--     explícita de perfil; as demais são INVOKER (a RLS de solicitacoes vale) e
--     também recusam quem não é da equipe interna.
--
-- Idempotente (CREATE OR REPLACE). Só funções: entra no fim do cumulative-schema.

-- ─────────────────────────────────────────────────────────────────────────────
-- Auxiliares
-- ─────────────────────────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.dash_filtro(
  s_origem text, s_cliente uuid, s_local text,
  p_origem text, p_cliente_id uuid, p_local text
)
RETURNS boolean
LANGUAGE sql IMMUTABLE PARALLEL SAFE
SET search_path = public, pg_temp
AS $$
  SELECT (coalesce(p_origem, 'todas') = 'todas'
          OR (p_origem = 'parceiro' AND s_origem = 'parceiro')
          OR (p_origem = 'interno'  AND s_origem IS DISTINCT FROM 'parceiro'))
     AND (p_cliente_id IS NULL OR s_cliente = p_cliente_id)
     AND (p_local IS NULL OR coalesce(nullif(btrim(s_local), ''), 'Sem local') = p_local);
$$;

-- Percentis em minutos de uma lista de durações (em minutos).
CREATE OR REPLACE FUNCTION public.dash_percentis(p_min double precision[])
RETURNS jsonb
LANGUAGE sql IMMUTABLE
SET search_path = public, pg_temp
AS $$
  SELECT jsonb_build_object(
    'p50', round((percentile_cont(0.5) WITHIN GROUP (ORDER BY x))::numeric, 1),
    'p90', round((percentile_cont(0.9) WITHIN GROUP (ORDER BY x))::numeric, 1),
    'n', count(x))
  FROM unnest(coalesce(p_min, '{}')) AS x;
$$;

-- Limites efetivos de um período (ver convenções).
CREATE OR REPLACE FUNCTION public.dash_limites(p_de date, p_ate date)
RETURNS TABLE (ini timestamptz, fim timestamptz, ini_ant timestamptz, fim_ant timestamptz)
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  v_len interval;
BEGIN
  IF p_de IS NULL OR p_ate IS NULL OR p_ate < p_de THEN
    RAISE EXCEPTION 'Período inválido.' USING ERRCODE = '22023';
  END IF;
  IF p_ate - p_de > 400 THEN
    RAISE EXCEPTION 'Período máximo: 400 dias.' USING ERRCODE = '22023';
  END IF;
  v_len := make_interval(days => p_ate - p_de + 1);
  ini := p_de::timestamp AT TIME ZONE 'America/Campo_Grande';
  fim := least((p_ate + 1)::timestamp AT TIME ZONE 'America/Campo_Grande', now());
  ini_ant := ini - v_len;
  fim_ant := fim - v_len;
  RETURN NEXT;
END;
$$;

CREATE OR REPLACE FUNCTION public.dash_exigir_interno()
RETURNS void
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
BEGIN
  IF NOT coalesce((SELECT public.is_interno()), false) THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;
END;
$$;

-- Passagens por etapa (entrou → saiu) de um conjunto de solicitações, a partir
-- das transições. A passagem aberta (etapa atual) sai com `saiu` = NULL.
CREATE OR REPLACE FUNCTION public.dash_passagens(p_ids uuid[])
RETURNS TABLE (solicitacao_id uuid, etapa text, entrou timestamptz, saiu timestamptz)
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$
  SELECT t.solicitacao_id, t.para_status, t.em,
         lead(t.em) OVER (PARTITION BY t.solicitacao_id ORDER BY t.em, t.id)
  FROM solicitacao_transicoes t
  WHERE t.solicitacao_id = ANY (p_ids);
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Painel e TV (SECURITY DEFINER: a TV não lê solicitacoes; payload sem PII)
-- ─────────────────────────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.painel_estado_atual(
  p_origem text DEFAULT 'todas', p_cliente_id uuid DEFAULT NULL, p_local text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_agora timestamptz := now();
  v_hoje  date := (now() AT TIME ZONE 'America/Campo_Grande')::date;
  v_lim_validade date;
  v_out   jsonb;
  v_interno boolean := coalesce(is_interno(), false);
BEGIN
  IF NOT (v_interno OR coalesce(is_painel_tv(), false)) THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  SELECT ((v_agora AT TIME ZONE 'America/Campo_Grande') + make_interval(hours => m.alerta_validade_h))::date
    INTO v_lim_validade FROM metas_operacao m WHERE m.singleton;
  v_lim_validade := coalesce(v_lim_validade, v_hoje + 1);

  WITH abertas AS (
    SELECT s.id, s.numero_interno, s.status, s.origem, s.created_at, s.status_desde,
           s.cliente_id, nullif(btrim(s.local_carregamento), '') AS local,
           extract(epoch FROM (v_agora - s.status_desde)) / 60 AS min_na_etapa,
           e.alerta_min,
           sla_classificar(s.status, s.status_desde, v_agora, e.aviso_min, e.alerta_min, e.ativo) AS cls
    FROM solicitacoes s
    LEFT JOIN sla_etapas e ON e.status = s.status
    WHERE s.status IN ('recebida', 'em_cadastro', 'instrucao_emitida', 'oc_gerada', 'oc_enviada')
      AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local)
  ),
  fila AS (SELECT * FROM abertas WHERE status <> 'oc_enviada'),
  etapas AS (
    SELECT st.status, st.ordem,
           count(a.id) AS qtd,
           count(a.id) FILTER (WHERE a.cls = 'fora') AS fora_sla,
           count(a.id) FILTER (WHERE a.cls = 'aviso') AS aviso,
           round(max(a.min_na_etapa)) AS mais_antiga_min
    FROM (VALUES ('recebida', 1), ('em_cadastro', 2), ('instrucao_emitida', 3), ('oc_gerada', 4), ('oc_enviada', 5))
         AS st(status, ordem)
    LEFT JOIN abertas a ON a.status = st.status
    GROUP BY st.status, st.ordem
  ),
  aging AS (
    SELECT f.faixa, f.ordem, count(q.id) AS qtd
    FROM (VALUES ('lt1h', 1, 0, 60), ('1a4h', 2, 60, 240), ('4a8h', 3, 240, 480),
                 ('8a24h', 4, 480, 1440), ('gt24h', 5, 1440, NULL)) AS f(faixa, ordem, de_min, ate_min)
    LEFT JOIN fila q
      ON extract(epoch FROM (v_agora - q.created_at)) / 60 >= f.de_min
     AND (f.ate_min IS NULL OR extract(epoch FROM (v_agora - q.created_at)) / 60 < f.ate_min)
    GROUP BY f.faixa, f.ordem
  ),
  locais AS (
    SELECT coalesce(local, 'Sem local') AS local, count(*) AS qtd,
           count(*) FILTER (WHERE cls = 'fora') AS fora_sla,
           row_number() OVER (ORDER BY count(*) DESC, coalesce(local, 'Sem local')) AS rk
    FROM fila GROUP BY coalesce(local, 'Sem local')
  ),
  por_local AS (
    SELECT local, qtd, fora_sla, rk FROM locais WHERE rk <= 6
    UNION ALL
    SELECT 'Outros', sum(qtd), sum(fora_sla), 7 FROM locais WHERE rk > 6 HAVING count(*) > 0
  ),
  atrasadas AS (
    SELECT a.id, a.numero_interno, a.status, c.razao_social AS cliente, a.local, a.origem,
           round(a.min_na_etapa) AS min_na_etapa, round(a.min_na_etapa - a.alerta_min) AS excesso_min
    FROM fila a LEFT JOIN clientes c ON c.id = a.cliente_id
    WHERE a.cls = 'fora'
    ORDER BY a.min_na_etapa - a.alerta_min DESC
    LIMIT 12
  )
  SELECT jsonb_build_object(
    'gerado_em', v_agora,
    'fila', jsonb_build_object(
      'total', (SELECT count(*) FROM fila),
      'aguardando_finalizacao', (SELECT count(*) FROM abertas WHERE status = 'oc_enviada'),
      'fora_sla', (SELECT count(*) FROM fila WHERE cls = 'fora'),
      'aviso', (SELECT count(*) FROM fila WHERE cls = 'aviso')),
    'etapas', (SELECT jsonb_agg(jsonb_build_object('status', status, 'qtd', qtd, 'fora_sla', fora_sla,
                                                   'aviso', aviso, 'mais_antiga_min', mais_antiga_min) ORDER BY ordem)
               FROM etapas),
    'aging', (SELECT jsonb_agg(jsonb_build_object('faixa', faixa, 'qtd', qtd) ORDER BY ordem) FROM aging),
    'validade', jsonb_build_object(
      'vencendo', (SELECT count(*) FROM abertas a JOIN solicitacoes s ON s.id = a.id
                    WHERE a.status IN ('oc_gerada', 'oc_enviada') AND s.validade_fim BETWEEN v_hoje AND v_lim_validade),
      'vencidas', (SELECT count(*) FROM abertas a JOIN solicitacoes s ON s.id = a.id
                    WHERE a.status IN ('oc_gerada', 'oc_enviada') AND s.validade_fim < v_hoje)),
    'pamcard_pendente', (SELECT count(*) FROM solicitacoes s
                          WHERE s.origem = 'parceiro' AND s.pamcard_status = 'nao_tem_cartao'
                            AND s.pamcard_providenciado_em IS NULL
                            AND s.status NOT IN ('finalizada', 'cancelada')
                            AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local)),
    -- Solicitações distintas (uma com 2 pendências conta 1, como na lista).
    'pendencias_parceiro', (SELECT count(DISTINCT p.solicitacao_id) FROM solicitacao_pendencias p JOIN solicitacoes s ON s.id = p.solicitacao_id
                             WHERE p.status = 'aberta' AND p.parceiro_id IS NOT NULL
                               AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local)),
    'por_local', coalesce((SELECT jsonb_agg(jsonb_build_object('local', local, 'qtd', qtd, 'fora_sla', fora_sla) ORDER BY rk)
                           FROM por_local), '[]'::jsonb),
    -- A TV não recebe o id (nada a abrir na parede, e o id abriria o PDF da OC
    -- por outras portas). A equipe interna recebe, para o link da linha.
    'atrasadas', coalesce((SELECT jsonb_agg(CASE WHEN v_interno THEN to_jsonb(x) ELSE to_jsonb(x) - 'id' END
                                            ORDER BY x.excesso_min DESC) FROM atrasadas x), '[]'::jsonb)
  ) INTO v_out;
  RETURN v_out;
END;
$$;

CREATE OR REPLACE FUNCTION public.painel_hoje(
  p_origem text DEFAULT 'todas', p_cliente_id uuid DEFAULT NULL, p_local text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_agora timestamptz := now();
  v_hoje  date := (now() AT TIME ZONE 'America/Campo_Grande')::date;
  v_ini   timestamptz := (now() AT TIME ZONE 'America/Campo_Grande')::date::timestamp AT TIME ZONE 'America/Campo_Grande';
  v_m     metas_operacao%ROWTYPE;
  v_out   jsonb;
BEGIN
  IF NOT (coalesce(is_interno(), false) OR coalesce(is_painel_tv(), false)) THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO v_m FROM metas_operacao WHERE singleton;

  WITH s AS (
    SELECT s.status, s.created_at, s.finalizada_em
    FROM solicitacoes s
    WHERE dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local)
      AND (s.created_at >= v_ini - interval '29 days' OR s.finalizada_em >= v_ini - interval '29 days')
  ),
  fin AS (SELECT finalizada_em FROM s WHERE status = 'finalizada' AND finalizada_em IS NOT NULL),
  horas AS (SELECT generate_series(0, 23) AS hora)
  SELECT jsonb_build_object(
    'finalizadas', (SELECT count(*) FROM fin WHERE finalizada_em >= v_ini),
    'finalizadas_ref', (SELECT count(*) FROM fin WHERE finalizada_em >= v_ini - interval '1 day'
                                                  AND finalizada_em < v_agora - interval '1 day'),
    'meta', v_m.meta_finalizadas_dia,
    'finalizadas_2h', (SELECT count(*) FROM fin WHERE finalizada_em >= v_agora - interval '2 hours'),
    'lead7d', dash_percentis((SELECT array_agg(extract(epoch FROM (finalizada_em - created_at)) / 60)
                               FROM s WHERE status = 'finalizada' AND finalizada_em >= v_agora - interval '7 days')),
    'lead7d_ant', (SELECT dash_percentis(array_agg(extract(epoch FROM (x.finalizada_em - x.created_at)) / 60))
                   FROM solicitacoes x
                   WHERE x.status = 'finalizada'
                     AND x.finalizada_em >= v_agora - interval '14 days' AND x.finalizada_em < v_agora - interval '7 days'
                     AND dash_filtro(x.origem, x.cliente_id, x.local_carregamento, p_origem, p_cliente_id, p_local)),
    'por_hora', (SELECT jsonb_agg(jsonb_build_object(
                    'hora', h.hora,
                    'finalizadas', (SELECT count(*) FROM fin
                                     WHERE finalizada_em >= v_ini
                                       AND extract(hour FROM finalizada_em AT TIME ZONE 'America/Campo_Grande') = h.hora),
                    'entradas', (SELECT count(*) FROM s
                                  WHERE created_at >= v_ini
                                    AND extract(hour FROM created_at AT TIME ZONE 'America/Campo_Grande') = h.hora),
                    'ref', (SELECT round(count(*) / 4.0, 2) FROM fin
                             WHERE (finalizada_em AT TIME ZONE 'America/Campo_Grande')::date
                                   IN (v_hoje - 7, v_hoje - 14, v_hoje - 21, v_hoje - 28)
                               AND extract(hour FROM finalizada_em AT TIME ZONE 'America/Campo_Grande') = h.hora))
                  ORDER BY h.hora) FROM horas h),
    'expediente_inicio', to_char(coalesce(v_m.expediente_inicio, '07:00'::time), 'HH24:MI'),
    'expediente_fim', to_char(coalesce(v_m.expediente_fim, '18:00'::time), 'HH24:MI')
  ) INTO v_out;
  RETURN v_out;
END;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Relatórios (INVOKER: a RLS de solicitacoes vale; só equipe interna)
-- ─────────────────────────────────────────────────────────────────────────────

-- Um bloco de indicadores para [ini, fim).
CREATE OR REPLACE FUNCTION public.dash_bloco_resumo(
  p_ini timestamptz, p_fim timestamptz, p_origem text, p_cliente_id uuid, p_local text
)
RETURNS jsonb
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  v_ent int; v_canc_coorte int; v_fin int; v_canc int;
  v_c48_num int; v_c48_den int;
  v_ids uuid[];
  v_dentro numeric;
BEGIN
  PERFORM dash_exigir_interno();
  IF p_fim - p_ini > interval '401 days' THEN
    RAISE EXCEPTION 'Período máximo: 400 dias.' USING ERRCODE = '22023';
  END IF;
  SELECT count(*), count(*) FILTER (WHERE s.status = 'cancelada')
    INTO v_ent, v_canc_coorte
  FROM solicitacoes s
  WHERE s.created_at >= p_ini AND s.created_at < p_fim
    AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local);

  SELECT count(*), array_agg(s.id) INTO v_fin, v_ids
  FROM solicitacoes s
  WHERE s.status = 'finalizada' AND s.finalizada_em >= p_ini AND s.finalizada_em < p_fim
    AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local);

  SELECT count(DISTINCT t.solicitacao_id) INTO v_canc
  FROM solicitacao_transicoes t JOIN solicitacoes s ON s.id = t.solicitacao_id
  WHERE t.para_status = 'cancelada' AND t.em >= p_ini AND t.em < p_fim
    AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local);

  -- R4: entradas com 48 h+ de idade; canceladas fora do denominador (D8).
  SELECT count(*) FILTER (WHERE s.status = 'finalizada' AND s.finalizada_em - s.created_at <= interval '48 hours'),
         count(*) FILTER (WHERE s.status <> 'cancelada')
    INTO v_c48_num, v_c48_den
  FROM solicitacoes s
  WHERE s.created_at >= p_ini AND s.created_at < least(p_fim, now() - interval '48 hours')
    AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local);

  -- R7: das finalizadas, quantas sem nenhuma passagem acima do alerta da etapa.
  SELECT CASE WHEN count(*) = 0 THEN NULL
              ELSE round(count(*) FILTER (WHERE NOT x.estourou)::numeric / count(*), 4) END
    INTO v_dentro
  FROM (
    SELECT p.solicitacao_id,
           bool_or(coalesce(sla_classificar(p.etapa, p.entrou, p.saiu, e.aviso_min, e.alerta_min, e.ativo) = 'fora', false))
             AS estourou
    FROM dash_passagens(v_ids) p
    LEFT JOIN sla_etapas e ON e.status = p.etapa
    WHERE p.saiu IS NOT NULL
    GROUP BY p.solicitacao_id
  ) x;

  RETURN jsonb_build_object(
    'entradas', v_ent,
    'finalizadas', v_fin,
    'canceladas', v_canc,
    'conclusao48_pct', CASE WHEN v_c48_den > 0 THEN round(v_c48_num::numeric / v_c48_den, 4) END,
    'conclusao48_n', v_c48_den,
    'cancelamento_pct', CASE WHEN v_ent > 0 THEN round(v_canc_coorte::numeric / v_ent, 4) END,
    'lead', (SELECT dash_percentis(array_agg(extract(epoch FROM (s.finalizada_em - s.created_at)) / 60))
             FROM solicitacoes s WHERE s.id = ANY (v_ids)),
    'dentro_sla_pct', v_dentro
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.relatorio_resumo(
  p_de date, p_ate date,
  p_origem text DEFAULT 'todas', p_cliente_id uuid DEFAULT NULL, p_local text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  l record;
BEGIN
  PERFORM dash_exigir_interno();
  SELECT * INTO l FROM dash_limites(p_de, p_ate);
  RETURN jsonb_build_object(
    'atual', dash_bloco_resumo(l.ini, l.fim, p_origem, p_cliente_id, p_local),
    'anterior', dash_bloco_resumo(l.ini_ant, l.fim_ant, p_origem, p_cliente_id, p_local),
    'limites', jsonb_build_object('ini', l.ini, 'fim', l.fim, 'ini_ant', l.ini_ant, 'fim_ant', l.fim_ant)
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.relatorio_serie(
  p_de date, p_ate date,
  p_origem text DEFAULT 'todas', p_cliente_id uuid DEFAULT NULL, p_local text DEFAULT NULL,
  p_granularidade text DEFAULT 'dia'
)
RETURNS TABLE (balde timestamptz, entradas int, finalizadas int, canceladas int, entradas_ant int, finalizadas_ant int)
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  l record;
  v_passo interval;
  v_unid text;
  v_len interval := make_interval(days => p_ate - p_de + 1);
  v_inicio timestamp;
BEGIN
  PERFORM dash_exigir_interno();
  SELECT * INTO l FROM dash_limites(p_de, p_ate);
  IF p_granularidade = 'hora' THEN v_passo := interval '1 hour'; v_unid := 'hour';
  ELSIF p_granularidade = 'semana' THEN v_passo := interval '7 days'; v_unid := 'week';
  ELSIF p_granularidade = 'dia' THEN v_passo := interval '1 day'; v_unid := 'day';
  ELSE RAISE EXCEPTION 'Granularidade inválida: %', p_granularidade USING ERRCODE = '22023';
  END IF;
  IF v_unid = 'hour' AND p_ate - p_de > 6 THEN
    RAISE EXCEPTION 'Série por hora: no máximo 7 dias.' USING ERRCODE = '22023';
  END IF;
  v_inicio := date_trunc(v_unid, p_de::timestamp);

  -- Agrega uma vez por balde (nada de subconsulta por balde: 400 dias × 12 mil linhas).
  RETURN QUERY
  WITH baldes AS (
    SELECT g AS b FROM generate_series(v_inicio, p_ate::timestamp + interval '23 hours', v_passo) g
  ),
  s AS (
    SELECT x.id, x.status, x.created_at, x.finalizada_em
    FROM solicitacoes x
    WHERE dash_filtro(x.origem, x.cliente_id, x.local_carregamento, p_origem, p_cliente_id, p_local)
      AND ((x.created_at >= l.ini_ant AND x.created_at < l.fim)
        OR (x.finalizada_em >= l.ini_ant AND x.finalizada_em < l.fim))
  ),
  ent AS (
    SELECT date_trunc(v_unid, s.created_at AT TIME ZONE 'America/Campo_Grande') AS b, count(*)::int AS n
    FROM s WHERE s.created_at >= l.ini AND s.created_at < l.fim GROUP BY 1
  ),
  fin AS (
    SELECT date_trunc(v_unid, s.finalizada_em AT TIME ZONE 'America/Campo_Grande') AS b, count(*)::int AS n
    FROM s WHERE s.status = 'finalizada' AND s.finalizada_em >= l.ini AND s.finalizada_em < l.fim GROUP BY 1
  ),
  canc AS (
    SELECT date_trunc(v_unid, t.em AT TIME ZONE 'America/Campo_Grande') AS b, count(DISTINCT t.solicitacao_id)::int AS n
    FROM solicitacao_transicoes t
    JOIN solicitacoes x ON x.id = t.solicitacao_id
    WHERE t.para_status = 'cancelada' AND t.em >= l.ini AND t.em < l.fim
      AND dash_filtro(x.origem, x.cliente_id, x.local_carregamento, p_origem, p_cliente_id, p_local)
    GROUP BY 1
  ),
  ent_ant AS (
    SELECT date_trunc(v_unid, (s.created_at + v_len) AT TIME ZONE 'America/Campo_Grande') AS b, count(*)::int AS n
    FROM s WHERE s.created_at >= l.ini_ant AND s.created_at < l.fim_ant GROUP BY 1
  ),
  fin_ant AS (
    SELECT date_trunc(v_unid, (s.finalizada_em + v_len) AT TIME ZONE 'America/Campo_Grande') AS b, count(*)::int AS n
    FROM s WHERE s.status = 'finalizada' AND s.finalizada_em >= l.ini_ant AND s.finalizada_em < l.fim_ant GROUP BY 1
  )
  SELECT (bb.b AT TIME ZONE 'America/Campo_Grande'),
         coalesce(ent.n, 0), coalesce(fin.n, 0), coalesce(canc.n, 0),
         coalesce(ent_ant.n, 0), coalesce(fin_ant.n, 0)
  FROM baldes bb
  LEFT JOIN ent ON ent.b = bb.b
  LEFT JOIN fin ON fin.b = bb.b
  LEFT JOIN canc ON canc.b = bb.b
  LEFT JOIN ent_ant ON ent_ant.b = bb.b
  LEFT JOIN fin_ant ON fin_ant.b = bb.b
  ORDER BY bb.b;
END;
$$;

CREATE OR REPLACE FUNCTION public.relatorio_tempo_etapas(
  p_de date, p_ate date,
  p_origem text DEFAULT 'todas', p_cliente_id uuid DEFAULT NULL, p_local text DEFAULT NULL
)
RETURNS TABLE (status text, n int, p50_min numeric, p90_min numeric, acima_alerta_pct numeric)
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  l record;
  v_ids uuid[];
BEGIN
  PERFORM dash_exigir_interno();
  SELECT * INTO l FROM dash_limites(p_de, p_ate);
  -- Solicitações com alguma SAÍDA de etapa no período (todas as transições delas entram no lead()).
  SELECT array_agg(DISTINCT t.solicitacao_id) INTO v_ids
  FROM solicitacao_transicoes t JOIN solicitacoes s ON s.id = t.solicitacao_id
  WHERE t.em >= l.ini AND t.em < l.fim AND t.de_status IS NOT NULL
    AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local);

  RETURN QUERY
  WITH pas AS (
    SELECT p.etapa, extract(epoch FROM (p.saiu - p.entrou)) / 60 AS dur,
           sla_classificar(p.etapa, p.entrou, p.saiu, e.aviso_min, e.alerta_min, e.ativo) AS cls
    FROM dash_passagens(v_ids) p
    LEFT JOIN sla_etapas e ON e.status = p.etapa
    WHERE p.saiu >= l.ini AND p.saiu < l.fim
  )
  SELECT st.s, count(pas.dur)::int,
         round((percentile_cont(0.5) WITHIN GROUP (ORDER BY pas.dur))::numeric, 1),
         round((percentile_cont(0.9) WITHIN GROUP (ORDER BY pas.dur))::numeric, 1),
         CASE WHEN count(pas.dur) = 0 OR bool_and(pas.cls IS NULL) THEN NULL
              ELSE round(avg((pas.cls = 'fora')::int)::numeric, 4) END
  FROM (VALUES ('recebida', 1), ('em_cadastro', 2), ('instrucao_emitida', 3), ('oc_gerada', 4), ('oc_enviada', 5)) st(s, o)
  LEFT JOIN pas ON pas.etapa = st.s
  GROUP BY st.s, st.o
  ORDER BY st.o;
END;
$$;

CREATE OR REPLACE FUNCTION public.relatorio_ranking(
  p_de date, p_ate date,
  p_origem text DEFAULT 'todas', p_cliente_id uuid DEFAULT NULL, p_local text DEFAULT NULL,
  p_dimensao text DEFAULT 'cliente', p_limite int DEFAULT 50
)
RETURNS TABLE (chave text, rotulo text, entradas int, finalizadas int,
               lead_p50_min numeric, emissao_p50_min numeric, emissao_p90_min numeric)
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  l record;
BEGIN
  PERFORM dash_exigir_interno();
  IF p_dimensao NOT IN ('cliente', 'material', 'local', 'motorista', 'veiculo', 'subcontratada', 'parceiro', 'origem') THEN
    RAISE EXCEPTION 'Dimensão inválida: %', p_dimensao USING ERRCODE = '22023';
  END IF;
  SELECT * INTO l FROM dash_limites(p_de, p_ate);

  RETURN QUERY
  WITH base AS (
    SELECT s.id, s.status, s.created_at, s.finalizada_em,
      CASE p_dimensao
        WHEN 'cliente' THEN s.cliente_id::text
        WHEN 'material' THEN s.material_id::text
        WHEN 'local' THEN coalesce(nullif(btrim(s.local_carregamento), ''), 'Sem local')
        WHEN 'motorista' THEN coalesce(s.motorista_id, s.parceiro_motorista_id)::text
        WHEN 'veiculo' THEN coalesce(s.veiculo_id, s.parceiro_veiculo_id)::text
        WHEN 'subcontratada' THEN coalesce(s.subcontratada_id, s.parceiro_subcontratada_id)::text
        WHEN 'parceiro' THEN s.parceiro_id::text
        WHEN 'origem' THEN CASE WHEN s.origem = 'parceiro' THEN 'parceiro' ELSE 'interno' END
      END AS k,
      CASE p_dimensao
        WHEN 'cliente' THEN (SELECT c.razao_social FROM clientes c WHERE c.id = s.cliente_id)
        WHEN 'material' THEN (SELECT m.nome FROM materiais m WHERE m.id = s.material_id)
        WHEN 'local' THEN coalesce(nullif(btrim(s.local_carregamento), ''), 'Sem local')
        WHEN 'motorista' THEN coalesce((SELECT m.nome_completo FROM motoristas m WHERE m.id = s.motorista_id),
                                       (SELECT m.nome_completo FROM parceiro_motoristas m WHERE m.id = s.parceiro_motorista_id))
        WHEN 'veiculo' THEN coalesce((SELECT v.placa FROM veiculos v WHERE v.id = s.veiculo_id),
                                     (SELECT v.placa FROM parceiro_veiculos v WHERE v.id = s.parceiro_veiculo_id))
        WHEN 'subcontratada' THEN coalesce((SELECT x.razao_social FROM subcontratadas x WHERE x.id = s.subcontratada_id),
                                           (SELECT x.razao_social FROM parceiro_subcontratadas x WHERE x.id = s.parceiro_subcontratada_id))
        WHEN 'parceiro' THEN (SELECT p.razao_social FROM parceiros p WHERE p.id = s.parceiro_id)
        WHEN 'origem' THEN CASE WHEN s.origem = 'parceiro' THEN 'Parceiros' ELSE 'Interno' END
      END AS r,
      (s.created_at >= l.ini AND s.created_at < l.fim) AS entrou,
      (s.status = 'finalizada' AND s.finalizada_em >= l.ini AND s.finalizada_em < l.fim) AS finalizou
    FROM solicitacoes s
    WHERE dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local)
      AND ((s.created_at >= l.ini AND s.created_at < l.fim) OR (s.finalizada_em >= l.ini AND s.finalizada_em < l.fim))
      AND (p_dimensao <> 'parceiro' OR s.origem = 'parceiro')
  ),
  emissao AS (
    SELECT b.id, extract(epoch FROM (b.finalizada_em - min(t.em))) / 60 AS min_emissao
    FROM base b JOIN solicitacao_transicoes t ON t.solicitacao_id = b.id AND t.para_status = 'em_cadastro'
    WHERE b.finalizou
    GROUP BY b.id, b.finalizada_em
  )
  SELECT coalesce(b.k, 'sem'), coalesce(max(b.r), 'Não informado'),
         count(*) FILTER (WHERE b.entrou)::int,
         count(*) FILTER (WHERE b.finalizou)::int,
         round((percentile_cont(0.5) WITHIN GROUP (ORDER BY extract(epoch FROM (b.finalizada_em - b.created_at)) / 60)
                FILTER (WHERE b.finalizou))::numeric, 1),
         round((percentile_cont(0.5) WITHIN GROUP (ORDER BY e.min_emissao))::numeric, 1),
         round((percentile_cont(0.9) WITHIN GROUP (ORDER BY e.min_emissao))::numeric, 1)
  FROM base b LEFT JOIN emissao e ON e.id = b.id
  GROUP BY coalesce(b.k, 'sem')
  ORDER BY count(*) FILTER (WHERE b.entrou) DESC, count(*) FILTER (WHERE b.finalizou) DESC
  LIMIT greatest(1, least(coalesce(p_limite, 50), 500));
END;
$$;

CREATE OR REPLACE FUNCTION public.relatorio_locais(p_de date, p_ate date)
RETURNS TABLE (local text, qtd int)
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  l record;
BEGIN
  PERFORM dash_exigir_interno();
  SELECT * INTO l FROM dash_limites(p_de, p_ate);
  RETURN QUERY
  SELECT coalesce(nullif(btrim(s.local_carregamento), ''), 'Sem local'), count(*)::int
  FROM solicitacoes s
  WHERE s.created_at >= l.ini AND s.created_at < l.fim
  GROUP BY 1 ORDER BY 2 DESC, 1;
END;
$$;

CREATE OR REPLACE FUNCTION public.relatorio_mapa_calor(
  p_de date, p_ate date,
  p_origem text DEFAULT 'todas', p_cliente_id uuid DEFAULT NULL, p_local text DEFAULT NULL
)
RETURNS TABLE (dow int, hora int, entradas int)
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  l record;
BEGIN
  PERFORM dash_exigir_interno();
  SELECT * INTO l FROM dash_limites(p_de, p_ate);
  RETURN QUERY
  SELECT extract(dow FROM s.created_at AT TIME ZONE 'America/Campo_Grande')::int,
         extract(hour FROM s.created_at AT TIME ZONE 'America/Campo_Grande')::int,
         count(*)::int
  FROM solicitacoes s
  WHERE s.created_at >= l.ini AND s.created_at < l.fim
    AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local)
  GROUP BY 1, 2 ORDER BY 1, 2;
END;
$$;

-- Ids por trás de um indicador (drill-down), no máximo 1000, mais antiga primeiro.
CREATE OR REPLACE FUNCTION public.ids_para_drill(
  p_tipo text, p_de date, p_ate date,
  p_origem text DEFAULT 'todas', p_cliente_id uuid DEFAULT NULL, p_local text DEFAULT NULL
)
RETURNS SETOF uuid
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  l record;
  v_ids uuid[];
BEGIN
  PERFORM dash_exigir_interno();
  SELECT * INTO l FROM dash_limites(p_de, p_ate);
  IF p_tipo = 'conclusao48' THEN
    RETURN QUERY
    SELECT s.id FROM solicitacoes s
    WHERE s.created_at >= l.ini AND s.created_at < least(l.fim, now() - interval '48 hours')
      AND s.status = 'finalizada' AND s.finalizada_em - s.created_at <= interval '48 hours'
      AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local)
    ORDER BY s.created_at LIMIT 1000;
  ELSIF p_tipo = 'cancelada' THEN
    RETURN QUERY
    SELECT s.id FROM solicitacoes s
    WHERE EXISTS (SELECT 1 FROM solicitacao_transicoes t WHERE t.solicitacao_id = s.id
                   AND t.para_status = 'cancelada' AND t.em >= l.ini AND t.em < l.fim)
      AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local)
    ORDER BY s.created_at LIMIT 1000;
  ELSIF p_tipo = 'sla_estourou' THEN
    SELECT array_agg(s.id) INTO v_ids FROM solicitacoes s
    WHERE s.status = 'finalizada' AND s.finalizada_em >= l.ini AND s.finalizada_em < l.fim
      AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local);
    RETURN QUERY
    SELECT p.solicitacao_id FROM dash_passagens(v_ids) p
    JOIN sla_etapas e ON e.status = p.etapa
    JOIN solicitacoes s ON s.id = p.solicitacao_id
    WHERE p.saiu IS NOT NULL
      AND sla_classificar(p.etapa, p.entrou, p.saiu, e.aviso_min, e.alerta_min, e.ativo) = 'fora'
    GROUP BY p.solicitacao_id, s.created_at
    ORDER BY s.created_at LIMIT 1000;
  ELSE
    RAISE EXCEPTION 'Tipo de drill inválido: %', p_tipo USING ERRCODE = '22023';
  END IF;
END;
$$;

-- As solicitações por trás de um drill-down, como linhas da própria tabela: a
-- lista chama via PostgREST com select/embed/count/range/order normais (nada de
-- mandar 1000 ids na URL). INVOKER: a RLS de solicitacoes vale.
CREATE OR REPLACE FUNCTION public.solicitacoes_drill(
  p_tipo text, p_de date, p_ate date,
  p_origem text DEFAULT 'todas', p_cliente_id uuid DEFAULT NULL, p_local text DEFAULT NULL
)
RETURNS SETOF public.solicitacoes
LANGUAGE sql STABLE
SET search_path = public, pg_temp
AS $$
  SELECT s.* FROM solicitacoes s
  WHERE s.id IN (SELECT ids_para_drill(p_tipo, p_de, p_ate, p_origem, p_cliente_id, p_local));
$$;

-- Linhas "tidy" para o CSV de dados (uma por solicitação criada no período).
CREATE OR REPLACE FUNCTION public.exportar_solicitacoes_periodo(
  p_de date, p_ate date,
  p_origem text DEFAULT 'todas', p_cliente_id uuid DEFAULT NULL, p_local text DEFAULT NULL,
  p_offset int DEFAULT 0, p_limite int DEFAULT 1000
)
RETURNS TABLE (numero_interno int, origem text, parceiro text, cliente text, material text, local text,
               status text, criada_em timestamptz, finalizada_em timestamptz, lead_min numeric,
               min_recebida numeric, min_em_cadastro numeric, min_instrucao_emitida numeric,
               min_oc_gerada numeric, min_oc_enviada numeric)
LANGUAGE plpgsql STABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  l record;
  v_ids uuid[];
BEGIN
  PERFORM dash_exigir_interno();
  SELECT * INTO l FROM dash_limites(p_de, p_ate);
  SELECT array_agg(x.id ORDER BY x.created_at, x.numero_interno) INTO v_ids FROM (
    SELECT s.id, s.created_at, s.numero_interno FROM solicitacoes s
    WHERE s.created_at >= l.ini AND s.created_at < l.fim
      AND dash_filtro(s.origem, s.cliente_id, s.local_carregamento, p_origem, p_cliente_id, p_local)
    ORDER BY s.created_at, s.numero_interno
    OFFSET greatest(coalesce(p_offset, 0), 0)
    LIMIT greatest(1, least(coalesce(p_limite, 1000), 1000))
  ) x;

  -- Minutos por etapa: um GROUP BY por solicitação (pivot), não uma subconsulta por célula.
  RETURN QUERY
  WITH pas AS (
    SELECT p.solicitacao_id,
           sum(d) FILTER (WHERE p.etapa = 'recebida') AS m_rec,
           sum(d) FILTER (WHERE p.etapa = 'em_cadastro') AS m_cad,
           sum(d) FILTER (WHERE p.etapa = 'instrucao_emitida') AS m_ins,
           sum(d) FILTER (WHERE p.etapa = 'oc_gerada') AS m_ger,
           sum(d) FILTER (WHERE p.etapa = 'oc_enviada') AS m_env
    FROM dash_passagens(v_ids) p,
         LATERAL (SELECT extract(epoch FROM (coalesce(p.saiu, now()) - p.entrou)) / 60 AS d) dd
    GROUP BY p.solicitacao_id
  )
  SELECT s.numero_interno::int, s.origem, pa.razao_social, c.razao_social, m.nome,
         nullif(btrim(s.local_carregamento), ''),
         s.status, s.created_at, s.finalizada_em,
         CASE WHEN s.status = 'finalizada' THEN round((extract(epoch FROM (s.finalizada_em - s.created_at)) / 60)::numeric, 1) END,
         round(pas.m_rec::numeric, 1), round(pas.m_cad::numeric, 1), round(pas.m_ins::numeric, 1),
         round(pas.m_ger::numeric, 1), round(pas.m_env::numeric, 1)
  FROM unnest(v_ids) WITH ORDINALITY u(id, ord)
  JOIN solicitacoes s ON s.id = u.id
  LEFT JOIN pas ON pas.solicitacao_id = s.id
  LEFT JOIN parceiros pa ON pa.id = s.parceiro_id
  LEFT JOIN clientes c ON c.id = s.cliente_id
  LEFT JOIN materiais m ON m.id = s.material_id
  ORDER BY u.ord;
END;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Produtividade da equipe (SECURITY DEFINER: lê usuario_id das transições; só gestão)
-- ─────────────────────────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.relatorio_produtividade(p_de date, p_ate date)
RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  l record;
  v_agente uuid;
  v_out jsonb;
BEGIN
  IF coalesce(meu_perfil_interno(), '') NOT IN ('admin', 'gerente', 'supervisor') THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;
  SELECT * INTO l FROM dash_limites(p_de, p_ate);
  -- agente_config vem da 0078 e usuario_id da 0079: só lê se os dois existirem.
  IF EXISTS (SELECT 1 FROM pg_attribute
              WHERE attrelid = to_regclass('public.agente_config')
                AND attname = 'usuario_id' AND NOT attisdropped) THEN
    EXECUTE 'SELECT usuario_id FROM public.agente_config WHERE id = 1' INTO v_agente;
  END IF;

  WITH tr AS (
    SELECT t.* FROM solicitacao_transicoes t WHERE t.em >= l.ini AND t.em < l.fim AND t.usuario_id IS NOT NULL
  ),
  -- responsável atual: quem fez a ÚLTIMA entrada em "Em emissão" das abertas
  resp AS (
    SELECT DISTINCT ON (t.solicitacao_id) t.solicitacao_id, t.usuario_id
    FROM solicitacao_transicoes t
    JOIN solicitacoes s ON s.id = t.solicitacao_id
    WHERE t.para_status = 'em_cadastro'
      AND s.status IN ('em_cadastro', 'instrucao_emitida', 'oc_gerada', 'oc_enviada')
    ORDER BY t.solicitacao_id, t.em DESC, t.id DESC
  ),
  conclusao AS (
    SELECT f.usuario_id,
           extract(epoch FROM (f.em - (SELECT min(t2.em) FROM solicitacao_transicoes t2
                                        WHERE t2.solicitacao_id = f.solicitacao_id AND t2.para_status = 'em_cadastro'
                                          AND t2.em <= f.em))) / 60 AS m
    FROM tr f WHERE f.para_status = 'finalizada'
  ),
  por_usuario AS (
    SELECT p.user_id AS usuario_id, p.nome_completo AS nome, p.perfil, p.ativo,
      (SELECT count(DISTINCT solicitacao_id) FROM tr WHERE tr.usuario_id = p.user_id AND tr.de_status IS NULL) AS criou,
      (SELECT count(DISTINCT solicitacao_id) FROM tr WHERE tr.usuario_id = p.user_id AND tr.para_status = 'em_cadastro') AS em_emissao,
      (SELECT count(DISTINCT solicitacao_id) FROM tr WHERE tr.usuario_id = p.user_id AND tr.para_status = 'oc_gerada') AS gerou_oc,
      (SELECT count(DISTINCT solicitacao_id) FROM tr WHERE tr.usuario_id = p.user_id AND tr.para_status = 'oc_enviada') AS enviou_oc,
      (SELECT count(DISTINCT solicitacao_id) FROM tr WHERE tr.usuario_id = p.user_id AND tr.para_status = 'finalizada') AS finalizou,
      (SELECT round((percentile_cont(0.5) WITHIN GROUP (ORDER BY c.m))::numeric, 1)
         FROM conclusao c WHERE c.usuario_id = p.user_id AND c.m IS NOT NULL) AS conclusao_p50_min,
      (SELECT count(*) FROM resp r WHERE r.usuario_id = p.user_id) AS em_aberto,
      (SELECT round(max(extract(epoch FROM (now() - s.status_desde)) / 60))
         FROM resp r JOIN solicitacoes s ON s.id = r.solicitacao_id WHERE r.usuario_id = p.user_id) AS parada_mais_longa_min
    FROM perfis_usuarios p
    WHERE p.perfil <> 'painel_tv'
  ),
  ativos AS (
    SELECT * FROM por_usuario
    WHERE ativo OR criou + em_emissao + gerou_oc + enviou_oc + finalizou + em_aberto > 0
  )
  SELECT jsonb_build_object(
    'usuarios', coalesce((SELECT jsonb_agg(to_jsonb(a) ORDER BY a.finalizou DESC, a.nome)
                          FROM ativos a WHERE a.usuario_id IS DISTINCT FROM v_agente), '[]'::jsonb),
    'agente', (SELECT to_jsonb(a) FROM ativos a WHERE a.usuario_id = v_agente),
    'abertas_paradas', coalesce((
      SELECT jsonb_agg(x ORDER BY (x ->> 'min_na_etapa')::numeric DESC) FROM (
        SELECT jsonb_build_object(
          'id', s.id, 'numero_interno', s.numero_interno, 'status', s.status,
          'parceiro', (SELECT pa.razao_social FROM parceiros pa WHERE pa.id = s.parceiro_id),
          'responsavel', coalesce((SELECT pu.nome_completo FROM resp r JOIN perfis_usuarios pu ON pu.user_id = r.usuario_id
                                    WHERE r.solicitacao_id = s.id), '—'),
          'min_na_etapa', round(extract(epoch FROM (now() - s.status_desde)) / 60)) AS x
        FROM solicitacoes s
        WHERE s.origem = 'parceiro' AND s.status IN ('em_cadastro', 'instrucao_emitida', 'oc_gerada', 'oc_enviada')
        ORDER BY s.status_desde
        LIMIT 20) q), '[]'::jsonb),
    'totais', jsonb_build_object(
      'entradas', (SELECT count(*) FROM solicitacoes s WHERE s.created_at >= l.ini AND s.created_at < l.fim),
      'de_parceiro', (SELECT count(*) FROM solicitacoes s WHERE s.created_at >= l.ini AND s.created_at < l.fim AND s.origem = 'parceiro'),
      'finalizadas', (SELECT count(*) FROM solicitacoes s WHERE s.status = 'finalizada' AND s.finalizada_em >= l.ini AND s.finalizada_em < l.fim),
      'abertas', (SELECT count(*) FROM solicitacoes s WHERE s.status IN ('recebida', 'em_cadastro', 'instrucao_emitida', 'oc_gerada')),
      'recebidas_sem_responsavel', (SELECT count(*) FROM solicitacoes s WHERE s.status = 'recebida' AND s.atendente_id IS NULL))
  ) INTO v_out;
  RETURN v_out;
END;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Metas e SLA: salvar tudo numa transação (só admin; a RLS também exige)
-- ─────────────────────────────────────────────────────────────────────────────

-- p: { "etapas": [{status, aviso_min, alerta_min, ativo}], "metas": {meta_finalizadas_dia,
--      meta_lead_time_p90_min, alerta_validade_h, expediente_inicio, expediente_fim} }
CREATE OR REPLACE FUNCTION public.salvar_metas_sla(p jsonb)
RETURNS void
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
DECLARE
  e jsonb;
  v_n int;
BEGIN
  IF coalesce(meu_perfil_interno(), '') <> 'admin' THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;
  FOR e IN SELECT * FROM jsonb_array_elements(coalesce(p -> 'etapas', '[]'::jsonb)) LOOP
    UPDATE sla_etapas SET
      aviso_min  = (e ->> 'aviso_min')::int,
      alerta_min = (e ->> 'alerta_min')::int,
      ativo      = coalesce((e ->> 'ativo')::boolean, ativo)
    WHERE status = e ->> 'status';
    GET DIAGNOSTICS v_n = ROW_COUNT;
    IF v_n = 0 THEN
      RAISE EXCEPTION 'Etapa inválida: %', e ->> 'status' USING ERRCODE = '22023';
    END IF;
  END LOOP;
  IF p ? 'metas' THEN
    UPDATE metas_operacao SET
      -- chave presente com null = "sem meta"; chave ausente = não mexe
      meta_finalizadas_dia   = CASE WHEN p -> 'metas' ? 'meta_finalizadas_dia'
                                    THEN (p -> 'metas' ->> 'meta_finalizadas_dia')::int ELSE meta_finalizadas_dia END,
      meta_lead_time_p90_min = CASE WHEN p -> 'metas' ? 'meta_lead_time_p90_min'
                                    THEN (p -> 'metas' ->> 'meta_lead_time_p90_min')::int ELSE meta_lead_time_p90_min END,
      alerta_validade_h      = coalesce((p -> 'metas' ->> 'alerta_validade_h')::int, alerta_validade_h),
      expediente_inicio      = coalesce((p -> 'metas' ->> 'expediente_inicio')::time, expediente_inicio),
      expediente_fim         = coalesce((p -> 'metas' ->> 'expediente_fim')::time, expediente_fim)
    WHERE singleton;
  END IF;
END;
$$;

-- ─────────────────────────────────────────────────────────────────────────────
-- Privilégios: nada para anon; authenticated executa (cada função checa o perfil)
-- ─────────────────────────────────────────────────────────────────────────────

DO $$
DECLARE
  f text;
BEGIN
  FOREACH f IN ARRAY ARRAY[
    'public.dash_filtro(text, uuid, text, text, uuid, text)',
    'public.dash_percentis(double precision[])',
    'public.dash_limites(date, date)',
    'public.dash_exigir_interno()',
    'public.dash_passagens(uuid[])',
    'public.dash_bloco_resumo(timestamptz, timestamptz, text, uuid, text)',
    'public.painel_estado_atual(text, uuid, text)',
    'public.painel_hoje(text, uuid, text)',
    'public.relatorio_resumo(date, date, text, uuid, text)',
    'public.relatorio_serie(date, date, text, uuid, text, text)',
    'public.relatorio_tempo_etapas(date, date, text, uuid, text)',
    'public.relatorio_ranking(date, date, text, uuid, text, text, int)',
    'public.relatorio_locais(date, date)',
    'public.relatorio_mapa_calor(date, date, text, uuid, text)',
    'public.ids_para_drill(text, date, date, text, uuid, text)',
    'public.solicitacoes_drill(text, date, date, text, uuid, text)',
    'public.exportar_solicitacoes_periodo(date, date, text, uuid, text, int, int)',
    'public.relatorio_produtividade(date, date)',
    'public.salvar_metas_sla(jsonb)'
  ] LOOP
    EXECUTE format('REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon', f);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', f);
  END LOOP;
END $$;

NOTIFY pgrst, 'reload schema';

-- =====================================================================
-- 0081 — Equipe interna duplica solicitação de parceiro, cópia fora do portal
-- (coluna, view, funções e um trigger; nenhuma policy)
-- =====================================================================
-- Sintoma (Davi, 2026-12-02): o parceiro Joacir PJ deixou de usar o portal, mas
-- vários veículos dele continuam rodando com a gente. A equipe interna passou a
-- duplicar as solicitações dele, e a cópia saía sem motorista, veículo, placas
-- e composição.
--
-- Causa (app): o "Duplicar" do app interno copiava só os campos internos
-- (motorista_id, veiculo_id, carreta_id, ...). Em solicitação de parceiro eles
-- são NULL por construção — o CHECK solicitacoes_origem_integridade manda os
-- dados para parceiro_* — então a cópia nascia origem='interno' e vazia. O app
-- passa a copiar a linha do parceiro como ela é: origem, parceiro_id, as
-- referências parceiro_* e o autor (parceiro_usuario_id) da original.
--
-- Decisão do Davi: a cópia feita pela equipe NÃO aparece no portal do
-- parceiro. Continua sendo do parceiro em todo o resto (CHECK de origem,
-- relatórios, Pamcard), só fica invisível para ele. Para isso:
--
--   A. Coluna `solicitacoes.oculta_no_portal` (default false — nada do que já
--      existe muda). O app interno marca true na cópia; quem não é interno
--      não muda a coluna nem no INSERT (item 1) nem no UPDATE (item 8).
--   B. Tudo por onde o parceiro enxerga uma solicitação passa a ignorar as
--      ocultas: a view `portal_solicitacoes` (lista, detalhe e o Duplicar do
--      portal), os helpers dos anexos (tabela + storage), e o parceiro_id
--      denormalizado em pendências e agendamentos — numa cópia oculta eles
--      nascem com parceiro_id NULL, ou seja, viram pendência/agendamento
--      interno, que o RLS do parceiro já não casa (0046).
--      Sobram as RPCs do portal que recebem o id (editar, cancelar, pedir
--      agendamento) e a function baixar-oc: elas validam a posse por
--      parceiro_id, mas o parceiro só chegaria nelas sabendo o UUID da cópia,
--      e nenhum caminho acima o entrega mais. Risco residual aceito.
--
-- Três travas BEFORE INSERT em `solicitacoes` foram escritas pensando no
-- PORTAL e valiam também para a equipe interna. Todas deixam o interno passar:
--
--   1. solicitacao_sanitizar_insert_externo (0047/0054) exigia autor em todo
--      INSERT de origem='parceiro', inclusive do interno. Duplicar uma
--      solicitação cujo autor já foi excluído (ON DELETE SET NULL, 0031) — o
--      que acontece quando o parceiro sai e os usuários dele são apagados —
--      abortava. Para o interno a exigência cai. O NULL continua com o
--      significado da 0054 (AUTOR APAGADO): a cópia herda o autor da original,
--      então só nasce sem autor quando a original já estava sem.
--   2. check_parceiro_solicitacoes_bloqueadas (0033): o bloqueio é a pausa do
--      PORTAL. Com ele ligado — natural para parceiro que saiu — a equipe
--      interna também não conseguia criar em nome do parceiro.
--   3. check_portal_rate_limit_diario (0022/0079): o limite de 50/dia por
--      usuário é anti-abuso do portal. A cópia interna herda o autor e
--      esbarraria no limite dele como se ele mesmo a tivesse criado.
--
-- Para o parceiro nada muda: as três continuam valendo integralmente para quem
-- não é is_interno(). A FORMA da linha (só parceiro_*, nenhum id interno)
-- continua garantida pelo CHECK de origem, para todo mundo.
--
-- Corpos copiados das versões vigentes (0020, 0033, 0035, 0054, 0061, 0075 e
-- 0079); a única mudança em cada um é a indicada no comentário do bloco.
-- CREATE OR REPLACE mantém GRANTs e os triggers apontando para as funções; o
-- único trigger novo é o do item 8. Nenhuma policy é criada ou trocada.
-- Idempotente.
--
-- Depois do push: o PL/pgSQL guarda o corpo por conexão do pool, então por
-- alguns minutos uma conexão antiga ainda pode recusar a cópia.

-- ============================================================
-- A. Coluna que tira a solicitação do portal
-- ============================================================
-- Constante como default: no Postgres 11+ o ADD COLUMN não reescreve a tabela.

ALTER TABLE solicitacoes
  ADD COLUMN IF NOT EXISTS oculta_no_portal boolean NOT NULL DEFAULT false;

COMMENT ON COLUMN solicitacoes.oculta_no_portal IS
  'true = solicitacao de parceiro criada pela equipe interna (Duplicar) que NAO '
  'aparece no portal: a view portal_solicitacoes, os helpers de anexos e o '
  'parceiro_id de pendencias/agendamentos ignoram a linha (0081). So o interno '
  'muda a coluna: a sanitizacao do INSERT externo zera e o trigger '
  'trg_solicitacoes_preservar_oculta desfaz UPDATE de quem nao e interno.';

-- ============================================================
-- 1. Sanitização do INSERT externo: interno sai antes da exigência de autor
-- ============================================================
-- Mesmo corpo da 0054, com duas mudanças: o bloco de presença do autor vem
-- DEPOIS do early return de is_interno() (a 0054 o pôs antes porque "o app
-- interno nunca cria origem='parceiro'" — deixou de ser verdade com o
-- Duplicar), e `oculta_no_portal` entra na lista de colunas zeradas.
--
-- ATENCAO (nota preservada da 0047): um `NEW.<coluna>` inexistente NAO falha ao
-- criar a funcao — so estoura em tempo de execucao, com 42703, em TODO insert de
-- parceiro. A unica coluna nova referenciada e `oculta_no_portal`, criada no
-- bloco A logo acima.

CREATE OR REPLACE FUNCTION solicitacao_sanitizar_insert_externo()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  -- Interno cria pelo app interno com atendente_id, status etc. legitimos —
  -- inclusive a copia de solicitacao de parceiro (0081), que herda o autor da
  -- original e herda NULL quando ele ja foi apagado (0054).
  IF is_interno() THEN
    RETURN NEW;
  END IF;

  -- Presenca do autor: era garantida pelo CHECK de origem ate a 0054, que
  -- afrouxou a coluna para permitir o SET NULL da 0031 (autor apagado). No
  -- INSERT do portal a exigencia continua de pe.
  IF NEW.origem = 'parceiro' AND NEW.parceiro_usuario_id IS NULL THEN
    RAISE EXCEPTION 'Solicitacao de parceiro exige parceiro_usuario_id.'
      USING ERRCODE = '23514';
  END IF;

  -- Estado e trilha operacional pertencem a equipe interna.
  NEW.status                    := 'recebida';
  NEW.atendente_id              := NULL;
  NEW.documentado_por           := NULL;
  NEW.documentado_em            := NULL;
  NEW.pdf_url                   := NULL;
  NEW.enviada_em                := NULL;
  NEW.finalizada_em             := NULL;
  NEW.numero_instrucao          := NULL;
  NEW.cte_emitido               := false;
  NEW.mdfe_emitido              := false;
  NEW.vale_pedagio              := false;
  NEW.created_by                := auth.uid();
  -- `pamcard_status`/`pamcard_numero` sao do parceiro (ele declara se tem cartao).
  -- Ja "providenciar" e a acao rastreada da equipe interna: nao vem do cliente.
  NEW.pamcard_providenciado_em  := NULL;
  NEW.pamcard_providenciado_por := NULL;
  -- Notas internas e o id de mensagem do WhatsApp sao de uso exclusivo da operacao.
  NEW.observacoes_internas      := NULL;
  NEW.external_msg_id           := NULL;
  -- 0081: esconder do portal e decisao da equipe (copia feita no interno).
  NEW.oculta_no_portal          := false;

  -- Posse do autor: o id informado precisa ser do parceiro da sessao. Roda como
  -- o usuario que insere (nao e SECURITY DEFINER), entao a RLS do parceiro so
  -- enxerga os usuarios da propria empresa.
  -- O IS NOT NULL continua aqui de proposito: o bloco de presenca la em cima so
  -- cobre `origem='parceiro'`, e nao ha por que transformar coluna nula em erro
  -- de posse em qualquer outro caminho.
  IF NEW.parceiro_usuario_id IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM parceiro_usuarios
      WHERE id = NEW.parceiro_usuario_id
        AND parceiro_id = NEW.parceiro_id
    ) THEN
      RAISE EXCEPTION 'Usuario informado nao pertence a este parceiro.'
        USING ERRCODE = '42501';
    END IF;
  END IF;

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION solicitacao_sanitizar_insert_externo() IS
  'Zera as colunas de dominio interno (status, atendente, pdf, flags, datas, '
  'oculta_no_portal) em INSERTs feitos por quem nao e interno, e valida presenca '
  'e posse de parceiro_usuario_id (migrations 0047 e 0054). O interno passa '
  'direto, inclusive na copia de solicitacao de parceiro sem autor (0081).';

-- ============================================================
-- 2. Bloqueio de novas solicitacoes do parceiro: so vale para o portal
-- ============================================================
-- Mesmo corpo da 0033, com o desvio do interno depois do filtro de origem (o
-- caso comum — solicitacao interna — continua saindo sem chamar is_interno()).

CREATE OR REPLACE FUNCTION check_parceiro_solicitacoes_bloqueadas()
RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_bloqueado boolean;
BEGIN
  IF NEW.origem <> 'parceiro' OR NEW.parceiro_id IS NULL THEN
    RETURN NEW;
  END IF;

  -- 0081: o bloqueio pausa o PORTAL. A equipe interna continua podendo criar
  -- em nome do parceiro (Duplicar de solicitacao de parceiro).
  IF is_interno() THEN
    RETURN NEW;
  END IF;

  SELECT solicitacoes_bloqueadas INTO v_bloqueado
  FROM parceiros
  WHERE id = NEW.parceiro_id;

  IF v_bloqueado IS TRUE THEN
    RAISE EXCEPTION
      'Novas solicitacoes estao temporariamente indisponiveis para este parceiro.'
      USING ERRCODE = 'PT423';
  END IF;

  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION check_parceiro_solicitacoes_bloqueadas() IS
  'Bloqueia INSERT do portal em solicitacoes quando '
  'parceiros.solicitacoes_bloqueadas=true. SQLSTATE PT423. O interno passa (0081).';

-- ============================================================
-- 3. Limite diario do portal: so vale para o portal
-- ============================================================
-- Mesmo corpo da 0079 (fuso America/Campo_Grande), com o desvio do interno.

CREATE OR REPLACE FUNCTION public.check_portal_rate_limit_diario()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_count integer;
  v_limite constant integer := 50;
BEGIN
  IF NEW.origem <> 'parceiro' OR NEW.parceiro_usuario_id IS NULL THEN
    RETURN NEW;
  END IF;

  -- 0081: a copia feita pela equipe interna herda o autor da original, mas nao
  -- foi ele quem criou — o limite do portal nao barra a equipe. (Ela ainda
  -- entra na contagem do dia desse autor; irrelevante perto de 50/dia.)
  IF is_interno() THEN
    RETURN NEW;
  END IF;

  SELECT count(*)::int INTO v_count
  FROM solicitacoes
  WHERE parceiro_usuario_id = NEW.parceiro_usuario_id
    AND (created_at AT TIME ZONE 'America/Campo_Grande')::date
        = (now()        AT TIME ZONE 'America/Campo_Grande')::date;

  IF v_count >= v_limite THEN
    RAISE EXCEPTION
      'Limite diario de % solicitacoes por usuario atingido. Tente novamente amanha.',
      v_limite
      USING ERRCODE = 'PT429';
  END IF;

  RETURN NEW;
END;
$function$;

COMMENT ON FUNCTION public.check_portal_rate_limit_diario() IS
  'Bloco 6.4: bloqueia INSERT do portal em solicitacoes quando o '
  'parceiro_usuario_id ja criou 50 solicitacoes no dia (America/Campo_Grande). '
  'SQLSTATE PT429. O interno passa (0081).';

-- ============================================================
-- 4. portal_solicitacoes — sem as copias ocultas
-- ============================================================
-- Mesma view da 0075 (mesmas colunas, mesma ordem), com `NOT oculta_no_portal`
-- no WHERE. CREATE OR REPLACE mantem os GRANTs; o GRANT abaixo e o mesmo da
-- 0075, repetido para o caso de a view nao existir no destino.

CREATE OR REPLACE VIEW portal_solicitacoes
WITH (security_invoker = false) AS
SELECT id, numero_interno, tipo, status, origem,
       parceiro_id, parceiro_usuario_id, parceiro_motorista_id,
       parceiro_veiculo_id, parceiro_carreta_id,
       parceiro_primeira_carreta_id, parceiro_dolly_id,
       parceiro_subcontratada_id,
       cliente_id, pamcard_status, pamcard_numero,
       observacoes, created_at, enviada_em, finalizada_em,
       local_carregamento
FROM solicitacoes
WHERE origem = 'parceiro' AND parceiro_id = get_current_parceiro_id()
  AND NOT oculta_no_portal;

GRANT SELECT ON portal_solicitacoes TO authenticated;

COMMENT ON VIEW portal_solicitacoes IS
  'Solicitações do parceiro logado, apenas com colunas seguras. O portal lê '
  'por aqui; o parceiro não tem policy de SELECT na tabela solicitacoes. '
  '`local_carregamento` desde a 0075 (carga de retorno escolhida). Sem as '
  'cópias feitas pela equipe interna (oculta_no_portal, 0081).';

-- ============================================================
-- 5. Anexos (tabela + storage) — sem as copias ocultas
-- ============================================================
-- Mesmos corpos da 0020, com `AND NOT oculta_no_portal`. As policies de
-- solicitacao_anexos e do bucket chamam estes helpers, entao nao mudam.

CREATE OR REPLACE FUNCTION solicitacao_pertence_ao_parceiro_logado(p_id uuid)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM solicitacoes
     WHERE id = p_id
       AND origem = 'parceiro'
       AND parceiro_id = get_current_parceiro_id()
       AND NOT oculta_no_portal
  );
$$;

CREATE OR REPLACE FUNCTION storage_anexo_pertence_ao_parceiro_logado(p_name text)
RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public AS $$
  SELECT EXISTS (
    SELECT 1 FROM solicitacoes
     WHERE id::text = split_part(p_name, '/', 1)
       AND origem = 'parceiro'
       AND parceiro_id = get_current_parceiro_id()
       AND NOT oculta_no_portal
  );
$$;

-- ============================================================
-- 6. Pendencia em copia oculta nasce interna
-- ============================================================
-- Mesmo corpo da 0035; o parceiro_id denormalizado vira NULL quando a
-- solicitacao esta oculta. NULL = pendencia interna (0046): o RLS do parceiro
-- nao casa, e o app interno ja a trata como "Pendências internas".

CREATE OR REPLACE FUNCTION pendencia_preencher_insert()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp
AS $$
BEGIN
  SELECT CASE WHEN oculta_no_portal THEN NULL ELSE parceiro_id END
    INTO NEW.parceiro_id
    FROM solicitacoes WHERE id = NEW.solicitacao_id;
  NEW.criada_por := COALESCE(NEW.criada_por, auth.uid());
  NEW.status := 'aberta';
  NEW.resolvida_em := NULL;
  NEW.resolvida_por := NULL;
  RETURN NEW;
END;
$$;

-- ============================================================
-- 7. Agendamento de copia oculta nasce sem parceiro
-- ============================================================
-- Mesmo corpo da 0061; o parceiro_id denormalizado (chave do RLS do parceiro
-- em `agendamentos`) vira NULL quando a solicitacao esta oculta — fica como o
-- agendamento que a equipe registra para motorista que mandou WhatsApp direto.

CREATE OR REPLACE FUNCTION agendamento_preencher_insert()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp
AS $$
DECLARE
  v_cliente_requer boolean;
BEGIN
  -- LEFT JOIN de proposito: solicitacao sem cliente tem que cair no "nao exige
  -- agendamento" abaixo, e nao sumir do resultado e virar "nao encontrada".
  -- 0081: copia oculta do portal nao leva o parceiro_id (o parceiro nao a ve).
  SELECT CASE WHEN s.oculta_no_portal THEN NULL ELSE s.parceiro_id END,
         c.requer_agendamento
    INTO NEW.parceiro_id, v_cliente_requer
    FROM solicitacoes s
    LEFT JOIN clientes c ON c.id = s.cliente_id
   WHERE s.id = NEW.solicitacao_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Solicitacao nao encontrada.' USING ERRCODE = '23503';
  END IF;

  IF v_cliente_requer IS NOT TRUE THEN
    RAISE EXCEPTION 'Esta rota nao exige agendamento.' USING ERRCODE = '23514';
  END IF;

  -- Quem pediu: o usuario de parceiro logado, quando houver. Agendamento
  -- criado pela equipe (motorista que mandou WhatsApp direto) fica NULL.
  IF NEW.parceiro_usuario_id IS NULL THEN
    SELECT pu.id INTO NEW.parceiro_usuario_id
      FROM parceiro_usuarios pu
     WHERE pu.user_id = auth.uid() AND pu.ativo = true
     LIMIT 1;
  END IF;

  NEW.created_by         := auth.uid();
  NEW.status             := 'solicitado';
  NEW.assumido_por       := NULL;
  NEW.assumido_em        := NULL;
  NEW.agendado_por       := NULL;
  NEW.agendado_em        := NULL;
  NEW.data_agendada      := NULL;
  NEW.hora_agendada      := NULL;
  NEW.hora_fora_da_grade := false;
  NEW.comprovante_path   := NULL;

  RETURN NEW;
END;
$$;

-- ============================================================
-- 8. So o interno muda oculta_no_portal depois de criada
-- ============================================================
-- A sanitizacao (item 1) cobre so o INSERT. A policy de UPDATE do parceiro
-- (`solicitacoes_parceiro_edit_cancel`, 0043) nao restringe coluna, e mesmo
-- sendo inocua na pratica (sem policy de SELECT o UPDATE nao acha linha — 0044),
-- a flag nao pode depender disso: o parceiro desocultaria a copia (ou ocultaria
-- as proprias) se um dia passar a enxergar a linha. Quem nao e interno tem a
-- mudanca desfeita em silencio, no mesmo espirito da sanitizacao.
-- `UPDATE OF oculta_no_portal`: so dispara quando a coluna esta no SET — as
-- RPCs do portal e o fluxo normal do interno nem passam por aqui.

CREATE OR REPLACE FUNCTION solicitacao_preservar_oculta_no_portal()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public, pg_temp
AS $$
BEGIN
  IF NEW.oculta_no_portal IS DISTINCT FROM OLD.oculta_no_portal
     AND NOT is_interno() THEN
    NEW.oculta_no_portal := OLD.oculta_no_portal;
  END IF;
  RETURN NEW;
END;
$$;

COMMENT ON FUNCTION solicitacao_preservar_oculta_no_portal() IS
  'Desfaz mudanca de solicitacoes.oculta_no_portal feita por quem nao e '
  'interno (0081). O INSERT e coberto por solicitacao_sanitizar_insert_externo.';

DROP TRIGGER IF EXISTS trg_solicitacoes_preservar_oculta ON solicitacoes;
CREATE TRIGGER trg_solicitacoes_preservar_oculta
  BEFORE UPDATE OF oculta_no_portal ON solicitacoes
  FOR EACH ROW EXECUTE FUNCTION solicitacao_preservar_oculta_no_portal();

NOTIFY pgrst, 'reload schema';

-- =====================================================================
-- 12. Operacional / vinculos de usuario (one-time setup)
-- =====================================================================
-- Esta secao depende de e-mails reais existirem em auth.users. Os blocos
-- abaixo silenciosamente nao fazem nada se o e-mail nao existir, entao
-- nao quebram a primeira execucao em ambientes novos.

-- ---------- Davi: perfil interno admin ----------
INSERT INTO perfis_usuarios (user_id, nome_completo, perfil, ativo)
SELECT id, 'Davi Silva', 'admin', true
  FROM auth.users
 WHERE lower(email) = 'daviads1206@gmail.com'
ON CONFLICT (user_id) DO UPDATE
  SET perfil = 'admin', ativo = true;

-- ---------- DC5 Transportes: vinculo admin_parceiro ----------
-- (Cria/atualiza apenas se o auth.users + parceiros ja existem.)
DO $$
DECLARE
  v_user_id  uuid;
  v_parceiro uuid;
  v_email    constant text := 'dc5transportes@gmail.com';
  v_razao    constant text := 'DC5 TRANSPORTES';
BEGIN
  SELECT id INTO v_user_id FROM auth.users WHERE lower(email) = lower(v_email);
  SELECT id INTO v_parceiro FROM parceiros  WHERE upper(razao_social) = upper(v_razao);
  IF v_user_id IS NULL OR v_parceiro IS NULL THEN
    RETURN;  -- silenciosamente nao faz nada (e-mail ou parceiro ainda nao criados)
  END IF;

  -- Tira o usuario de perfis_usuarios (era interno) — senao is_interno() = true
  -- e a RLS deixaria ele enxergar dados internos.
  DELETE FROM perfis_usuarios WHERE user_id = v_user_id;

  INSERT INTO parceiro_usuarios (user_id, parceiro_id, nome_completo, email, perfil, ativo)
  VALUES (v_user_id, v_parceiro, 'DC5 Transportes', v_email, 'admin_parceiro', true)
  ON CONFLICT (user_id) DO UPDATE
    SET parceiro_id   = excluded.parceiro_id,
        nome_completo = excluded.nome_completo,
        email         = excluded.email,
        perfil        = excluded.perfil,
        ativo         = true;
END $$;
