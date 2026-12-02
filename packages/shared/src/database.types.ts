// Tipos do banco SisLog, mantidos À MÃO (espelham supabase/migrations até a
// 0080). Não substituir pela saída do `supabase gen types`: os apps importam
// daqui os aliases (PerfilUsuario, SolicitacaoStatus, …), que o gerador não cria.
//
// Toda tabela/view precisa de `Relationships` (mesmo vazio): sem ele o
// supabase-js 2.x não reconhece o schema e tipa tudo como `undefined`/`null`.

export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[]

/** `painel_tv` (0079): conta da TV da sala, que só lê o Painel. */
export type PerfilUsuario = 'admin' | 'gerente' | 'supervisor' | 'analista' | 'assistente' | 'painel_tv'

/** 0079 — etapas com SLA configurável (oc_enviada existe, mas fica inativa). */
export type SlaEtapaStatus = 'recebida' | 'em_cadastro' | 'instrucao_emitida' | 'oc_gerada' | 'oc_enviada'

/** 0080 — filtros comuns das RPCs dos dashboards. */
type DashFiltros = {
  p_origem?: 'todas' | 'interno' | 'parceiro'
  p_cliente_id?: string | null
  p_local?: string | null
}
type DashPeriodo = { p_de: string; p_ate: string }

/** 0074 — layout do sistema interno escolhido pelo usuário (modo ERP opt-in). */
export type LayoutPreferido = 'classico' | 'erp'

/** 0078 — agente de IA do WhatsApp. */
export type AgenteModo = 'desligado' | 'sombra' | 'autonomo'
export type AgenteTipoMensagem = 'texto' | 'audio' | 'documento' | 'imagem' | 'outro'
export type AgenteStatusAcao = 'executada' | 'rascunho' | 'aprovada' | 'rejeitada' | 'erro'

export type SolicitacaoStatus =
  | 'recebida'
  | 'em_cadastro'
  | 'instrucao_emitida'
  | 'oc_gerada'
  | 'oc_enviada'
  | 'finalizada'
  | 'cancelada'

export type SolicitacaoTipo = 'carregamento' | 'retorno'

export type MaterialSubtipo = 'SINTER' | 'HEMATITA' | 'LUMP'

// 'nao_necessario' (migration 0037): pagamento por outro meio (regra nova ANTT),
// não exige cartão e não entra na fila de "cartão pendente" da equipe interna.
export type PamcardStatus = 'tem_cartao' | 'nao_tem_cartao' | 'nao_necessario'

export type SolicitacaoOrigem = 'interno' | 'parceiro' | 'email'

export type ParceiroPerfil = 'admin_parceiro' | 'operador_parceiro'

export type SolicitacaoPendenciaStatus = 'aberta' | 'resolvida'

// 0061 — agendamento de descarga em terminal.
// 'substituido' e 'cancelado' sao terminais; reagendar nunca sobrescreve, cria
// uma linha nova apontando para a anterior.
export type AgendamentoStatus =
  | 'solicitado'
  | 'em_andamento'
  | 'agendado'
  | 'substituido'
  | 'cancelado'

export type NotaFiscalOrigem = 'automatica' | 'manual'

// 0069 — o horário de descarga depende do tipo do veículo em terminal que
// separa a grade (A.B/CSN). Mesmo vocabulário de `clientes.aceita_cacamba` /
// `aceita_graneleiro` (0005).
export type TipoVeiculo = 'cacamba' | 'graneleiro'

// Na grade do terminal existe um terceiro valor: 'todos', o slot que atende
// qualquer veículo. É o que os terminais de grade única (TCI, MRS) usam, e é
// 'todos' em vez de NULL porque duas linhas NULL não colidiriam na UNIQUE
// (cliente_id, hora, tipo_veiculo) — a grade aceitaria o mesmo horário duas
// vezes.
export type TipoVeiculoSlot = TipoVeiculo | 'todos'

export type TipoEventoPortal =
  | 'portal_login'
  | 'portal_login_falha'
  | 'portal_logout'
  | 'portal_solicitacao_criada'
  | 'portal_solicitacao_editada'
  | 'portal_solicitacao_cancelada'
  | 'portal_senha_alterada'
  | 'portal_usuario_convidado'
  | 'portal_usuario_excluido'
  | 'portal_agendamento_solicitado'
  | 'portal_agendamento_cancelado'
  | 'portal_agendamento_reagendado'

export interface Database {
  public: {
    Tables: {
      perfis_usuarios: {
        Row: {
          id: string
          user_id: string
          nome_completo: string
          perfil: PerfilUsuario
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
          // 0074 — modo ERP opt-in. Troca só pela RPC `definir_meu_layout`.
          layout_preferido: LayoutPreferido
        }
        Insert: {
          id?: string
          user_id: string
          nome_completo: string
          perfil: PerfilUsuario
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
          layout_preferido?: LayoutPreferido
        }
        Update: Partial<Database['public']['Tables']['perfis_usuarios']['Insert']>
        Relationships: []
      }
      subcontratadas: {
        Row: {
          id: string
          razao_social: string
          razao_social_unaccent: string
          documento: string | null
          tipo_pessoa: 'PF' | 'PJ' | null
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          razao_social: string
          documento?: string | null
          tipo_pessoa?: 'PF' | 'PJ' | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['subcontratadas']['Insert']>
        Relationships: []
      }
      motoristas: {
        Row: {
          id: string
          nome_completo: string
          nome_completo_unaccent: string
          cpf: string
          telefone: string | null
          observacoes: string | null
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          nome_completo: string
          cpf: string
          telefone?: string | null
          observacoes?: string | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['motoristas']['Insert']>
        Relationships: []
      }
      veiculos: {
        Row: {
          id: string
          placa: string
          tipo: string | null
          subcontratada_id: string | null
          observacoes: string | null
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          placa: string
          tipo?: string | null
          subcontratada_id?: string | null
          observacoes?: string | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['veiculos']['Insert']>
        Relationships: []
      }
      carretas: {
        Row: {
          id: string
          placa: string
          tipo: string | null
          capacidade_ton: number | null
          subcontratada_id: string | null
          observacoes: string | null
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          placa: string
          tipo?: string | null
          capacidade_ton?: number | null
          subcontratada_id?: string | null
          observacoes?: string | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['carretas']['Insert']>
        Relationships: []
      }
      clientes: {
        Row: {
          id: string
          razao_social: string
          razao_social_unaccent: string
          cnpj: string | null
          endereco: string | null
          cidade: string | null
          uf: string | null
          latitude: number | null
          longitude: number | null
          frete_ton: number | null
          frete_cacamba: number | null
          frete_graneleiro: number | null
          liberado: boolean
          aceita_cacamba: boolean
          aceita_graneleiro: boolean
          cliente_minerio: boolean
          cliente_retorno: boolean
          // 0061 — agendamento de descarga (SPEC-AGENDAMENTOS 2.5: e atributo
          // do cliente, nao da rota).
          requer_agendamento: boolean
          terminal_nome: string | null
          antecedencia_minima_horas: number | null
          observacoes_agendamento: string | null
          observacoes: string | null
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          razao_social: string
          cnpj?: string | null
          endereco?: string | null
          cidade?: string | null
          uf?: string | null
          latitude?: number | null
          longitude?: number | null
          frete_ton?: number | null
          frete_cacamba?: number | null
          frete_graneleiro?: number | null
          liberado?: boolean
          aceita_cacamba?: boolean
          aceita_graneleiro?: boolean
          cliente_minerio?: boolean
          cliente_retorno?: boolean
          requer_agendamento?: boolean
          terminal_nome?: string | null
          antecedencia_minima_horas?: number | null
          observacoes_agendamento?: string | null
          observacoes?: string | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['clientes']['Insert']>
        Relationships: []
      }
      materiais: {
        Row: {
          id: string
          nome: string
          nome_unaccent: string
          cnpj_filial: string
          filial: string
          origem_padrao: string | null
          destino_padrao: string | null
          observacoes_padrao: string | null
          requer_instrucao: boolean
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          nome: string
          cnpj_filial: string
          filial: string
          origem_padrao?: string | null
          destino_padrao?: string | null
          observacoes_padrao?: string | null
          requer_instrucao?: boolean
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['materiais']['Insert']>
        Relationships: []
      }
      solicitacoes: {
        Row: {
          id: string
          numero_interno: number
          tipo: SolicitacaoTipo
          status: SolicitacaoStatus
          solicitante_nome: string | null
          solicitante_nome_unaccent: string | null
          solicitante_telefone: string | null
          motorista_id: string | null
          veiculo_id: string | null
          carreta_id: string | null
          primeira_carreta_id: string | null
          dolly_id: string | null
          subcontratada_id: string | null
          cliente_id: string | null
          material_id: string | null
          material_subtipo: MaterialSubtipo | null
          local_carregamento: string | null
          validade_inicio: string | null
          validade_fim: string | null
          numero_instrucao: string | null
          observacoes: string | null
          atendente_id: string | null
          pdf_url: string | null
          enviada_em: string | null
          finalizada_em: string | null
          /** 0079: quando entrou na etapa atual (carimbo do servidor). */
          status_desde: string
          cte_emitido: boolean
          mdfe_emitido: boolean
          vale_pedagio: boolean
          pamcard_status: PamcardStatus
          pamcard_numero: string | null
          pamcard_providenciado_em: string | null
          pamcard_providenciado_por: string | null
          origem: SolicitacaoOrigem
          parceiro_id: string | null
          parceiro_usuario_id: string | null
          parceiro_motorista_id: string | null
          parceiro_veiculo_id: string | null
          parceiro_carreta_id: string | null
          parceiro_primeira_carreta_id: string | null
          parceiro_dolly_id: string | null
          parceiro_subcontratada_id: string | null
          /** 0081: cópia de solicitação de parceiro feita pela equipe — fora do portal. */
          oculta_no_portal: boolean
          observacoes_internas: string | null
          external_msg_id: string | null
          documentado_por: string | null
          documentado_em: string | null
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          numero_interno?: number
          tipo: SolicitacaoTipo
          status?: SolicitacaoStatus
          solicitante_nome?: string | null
          solicitante_telefone?: string | null
          motorista_id?: string | null
          veiculo_id?: string | null
          carreta_id?: string | null
          primeira_carreta_id?: string | null
          dolly_id?: string | null
          subcontratada_id?: string | null
          cliente_id?: string | null
          material_id?: string | null
          material_subtipo?: MaterialSubtipo | null
          local_carregamento?: string | null
          validade_inicio?: string | null
          validade_fim?: string | null
          numero_instrucao?: string | null
          observacoes?: string | null
          atendente_id?: string | null
          pdf_url?: string | null
          enviada_em?: string | null
          finalizada_em?: string | null
          status_desde?: string
          cte_emitido?: boolean
          mdfe_emitido?: boolean
          vale_pedagio?: boolean
          pamcard_status?: PamcardStatus
          pamcard_numero?: string | null
          pamcard_providenciado_em?: string | null
          pamcard_providenciado_por?: string | null
          origem?: SolicitacaoOrigem
          parceiro_id?: string | null
          parceiro_usuario_id?: string | null
          parceiro_motorista_id?: string | null
          parceiro_veiculo_id?: string | null
          parceiro_carreta_id?: string | null
          parceiro_primeira_carreta_id?: string | null
          parceiro_dolly_id?: string | null
          parceiro_subcontratada_id?: string | null
          oculta_no_portal?: boolean
          observacoes_internas?: string | null
          external_msg_id?: string | null
          documentado_por?: string | null
          documentado_em?: string | null
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['solicitacoes']['Insert']>
        Relationships: []
      }
      cargas_retorno: {
        Row: {
          id: string
          cliente_id: string
          local_carregamento: string
          observacoes: string | null
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          cliente_id: string
          local_carregamento: string
          observacoes?: string | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['cargas_retorno']['Insert']>
        Relationships: []
      }
      solicitacao_anexos: {
        Row: {
          id: string
          solicitacao_id: string
          filename: string
          storage_path: string
          mime_type: string | null
          size_bytes: number | null
          uploaded_by: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          solicitacao_id: string
          filename: string
          storage_path: string
          mime_type?: string | null
          size_bytes?: number | null
          uploaded_by?: string | null
          created_at?: string
          updated_at?: string
        }
        Update: Partial<Database['public']['Tables']['solicitacao_anexos']['Insert']>
        Relationships: []
      }
      solicitacao_pendencias: {
        Row: {
          id: string
          solicitacao_id: string
          // Nullable (migration 0046): NULL em pendência de origem interna (sem parceiro).
          parceiro_id: string | null
          motivo: string
          status: SolicitacaoPendenciaStatus
          resposta_parceiro: string | null
          criada_por: string | null
          resolvida_por: string | null
          created_at: string
          updated_at: string
          resolvida_em: string | null
          vista_equipe_em: string | null
        }
        // parceiro_id, criada_por, status e resolvida_* são preenchidos por
        // triggers (migration 0035) — o cliente só envia solicitacao_id e motivo.
        Insert: {
          id?: string
          solicitacao_id: string
          parceiro_id?: string | null
          motivo: string
          status?: SolicitacaoPendenciaStatus
          resposta_parceiro?: string | null
          criada_por?: string | null
          resolvida_por?: string | null
          created_at?: string
          updated_at?: string
          resolvida_em?: string | null
          vista_equipe_em?: string | null
        }
        Update: Partial<Database['public']['Tables']['solicitacao_pendencias']['Insert']>
        Relationships: []
      }
      // 0061 — grade de slots de cada terminal. Uma linha por horário: os dois
      // padrões (9 slots de 1h × 3 janelas de 6h) não cabem em janela_inicio/fim.
      terminal_janelas: {
        Row: {
          id: string
          cliente_id: string
          hora: string
          // 0069 — 'todos' no terminal de grade única. A UNIQUE é
          // (cliente_id, hora, tipo_veiculo): 13:00 existe duas vezes na A.B,
          // uma por tipo.
          tipo_veiculo: TipoVeiculoSlot
          duracao_minutos: number
          capacidade: number | null
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          cliente_id: string
          hora: string
          tipo_veiculo?: TipoVeiculoSlot
          duracao_minutos?: number
          capacidade?: number | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['terminal_janelas']['Insert']>
        Relationships: []
      }
      agendamentos: {
        Row: {
          id: string
          numero_interno: number
          solicitacao_id: string
          // Denormalizado pelo trigger a partir da solicitação — é a chave do
          // RLS do parceiro. NULL em agendamento de solicitação interna.
          parceiro_id: string | null
          parceiro_usuario_id: string | null
          status: AgendamentoStatus
          data_preferida: string
          hora_preferida: string | null
          observacoes: string | null
          // 0073 — recado da equipe ENDERECADO ao parceiro, escrito no painel
          // junto com os documentos. Não é anotação interna: o parceiro dono lê
          // a linha inteira pelo RLS, e o portal exibe este texto ao lado do
          // comprovante quando o agendamento é concluído.
          observacoes_para_parceiro: string | null
          nota_fiscal: string | null
          nota_fiscal_origem: NotaFiscalOrigem | null
          // 0069 — informado no pedido quando o terminal separa a grade por
          // tipo. NULL = terminal de grade única, ou pedido registrado pela
          // equipe a partir de um WhatsApp.
          tipo_veiculo: TipoVeiculo | null
          data_agendada: string | null
          hora_agendada: string | null
          // Calculado no servidor ao concluir: a hora confirmada não existe na
          // grade ativa do terminal. Aviso, não bloqueio.
          hora_fora_da_grade: boolean
          comprovante_path: string | null
          nf_pdf_path: string | null
          // 0064 — sai antes do comprovante e volta ao parceiro junto com ele.
          contrato_frete_path: string | null
          substitui_agendamento_id: string | null
          motivo_reagendamento: string | null
          assumido_por: string | null
          assumido_em: string | null
          agendado_por: string | null
          agendado_em: string | null
          created_at: string
          updated_at: string
          created_by: string | null
        }
        // status, parceiro_id, created_by e os carimbos são preenchidos por
        // trigger (0061) — o cliente só envia o pedido.
        Insert: {
          id?: string
          solicitacao_id: string
          data_preferida: string
          hora_preferida?: string | null
          observacoes?: string | null
          nota_fiscal?: string | null
          nota_fiscal_origem?: NotaFiscalOrigem | null
          tipo_veiculo?: TipoVeiculo | null
          parceiro_usuario_id?: string | null
          substitui_agendamento_id?: string | null
          motivo_reagendamento?: string | null
        }
        Update: {
          status?: AgendamentoStatus
          data_preferida?: string
          hora_preferida?: string | null
          observacoes?: string | null
          nota_fiscal?: string | null
          nota_fiscal_origem?: NotaFiscalOrigem | null
          tipo_veiculo?: TipoVeiculo | null
          data_agendada?: string | null
          hora_agendada?: string | null
          observacoes_para_parceiro?: string | null
          comprovante_path?: string | null
          nf_pdf_path?: string | null
          contrato_frete_path?: string | null
          motivo_reagendamento?: string | null
        }
        Relationships: []
      }
      // 0078 — agente de IA do WhatsApp (docs/SPEC-AGENTE-IA.md).
      agente_config: {
        Row: {
          id: number
          modo: AgenteModo
          updated_at: string
          updated_by: string | null
        }
        Insert: { id?: number; modo?: AgenteModo; updated_by?: string | null }
        Update: { modo?: AgenteModo; updated_at?: string; updated_by?: string | null }
        Relationships: []
      }
      agente_conversas: {
        Row: {
          id: string
          telefone: string
          nome_contato: string | null
          estado: 'agente' | 'humano'
          assumida_por: string | null
          assumida_em: string | null
          sessao: number
          ultima_entrada_em: string | null
          ultima_atividade_em: string
          processando_ate: string | null
          created_at: string
          updated_at: string
        }
        Insert: {
          id?: string
          telefone: string
          nome_contato?: string | null
          estado?: 'agente' | 'humano'
          sessao?: number
          ultima_entrada_em?: string | null
          ultima_atividade_em?: string
        }
        Update: {
          nome_contato?: string | null
          estado?: 'agente' | 'humano'
          assumida_por?: string | null
          assumida_em?: string | null
          sessao?: number
          ultima_entrada_em?: string | null
          ultima_atividade_em?: string
          processando_ate?: string | null
          updated_at?: string
        }
        Relationships: []
      }
      agente_mensagens: {
        Row: {
          id: string
          conversa_id: string
          sessao: number
          direcao: 'entrada' | 'saida'
          autor: 'contato' | 'agente' | 'humano'
          wamid: string | null
          tipo: AgenteTipoMensagem
          texto: string | null
          meta_media_id: string | null
          midia_path: string | null
          midia_mime: string | null
          midia_nome: string | null
          transcricao: string | null
          anthropic_file_id: string | null
          processada: boolean
          envio: 'enviada' | 'sombra' | 'falhou' | null
          enviada_por: string | null
          erro: string | null
          created_at: string
        }
        Insert: {
          id?: string
          conversa_id: string
          sessao: number
          direcao: 'entrada' | 'saida'
          autor: 'contato' | 'agente' | 'humano'
          wamid?: string | null
          tipo: AgenteTipoMensagem
          texto?: string | null
          meta_media_id?: string | null
          midia_path?: string | null
          midia_mime?: string | null
          midia_nome?: string | null
          transcricao?: string | null
          anthropic_file_id?: string | null
          processada?: boolean
          envio?: 'enviada' | 'sombra' | 'falhou' | null
          enviada_por?: string | null
          erro?: string | null
        }
        Update: {
          wamid?: string | null
          midia_path?: string | null
          midia_mime?: string | null
          transcricao?: string | null
          anthropic_file_id?: string | null
          processada?: boolean
          envio?: 'enviada' | 'sombra' | 'falhou' | null
          erro?: string | null
        }
        Relationships: []
      }
      agente_historico: {
        Row: {
          id: number
          conversa_id: string
          sessao: number
          seq: number
          role: 'user' | 'assistant'
          content: Json
          created_at: string
        }
        Insert: {
          conversa_id: string
          sessao: number
          seq: number
          role: 'user' | 'assistant'
          content: Json
        }
        // Append-only: sem UPDATE pela RLS.
        Update: Record<string, never>
        Relationships: []
      }
      agente_acoes: {
        Row: {
          id: string
          conversa_id: string
          ferramenta: string
          entrada: Json
          resultado: Json | null
          status: AgenteStatusAcao
          decidido_por: string | null
          decidido_em: string | null
          created_at: string
        }
        Insert: {
          id?: string
          conversa_id: string
          ferramenta: string
          entrada: Json
          resultado?: Json | null
          status: AgenteStatusAcao
        }
        Update: {
          resultado?: Json | null
          status?: AgenteStatusAcao
          decidido_por?: string | null
          decidido_em?: string | null
        }
        Relationships: []
      }
      // 0070 — aceite do Termo de Uso e Confidencialidade. Escrita só pela RPC
      // `registrar_aceite_termos`; o app lê a própria linha para saber se ainda
      // precisa mostrar o modal.
      termos_aceite: {
        Row: {
          id: string
          user_id: string
          versao: string
          origem: 'interno' | 'portal'
          aceito_em: string
        }
        Insert: Record<string, never>
        Update: Record<string, never>
        Relationships: []
      }
      eventos_portal: {
        Row: {
          id: string
          tipo_evento: TipoEventoPortal
          user_id: string | null
          parceiro_id: string | null
          parceiro_usuario_id: string | null
          email_tentado: string | null
          solicitacao_id: string | null
          ip: string | null
          user_agent: string | null
          metadata: Json | null
          created_at: string
        }
        // Apenas a função registrar_evento_portal escreve. Mantemos um tipo
        // valido (vs. `never`) para nao quebrar a inferencia do supabase-js.
        Insert: Record<string, never>
        Update: Record<string, never>
        Relationships: []
      }
      log_auditoria: {
        Row: {
          id: string
          usuario_id: string | null
          acao: string
          tabela: string
          registro_id: string | null
          dados_antes: Json | null
          dados_depois: Json | null
          created_at: string
        }
        Insert: {
          id?: string
          usuario_id?: string | null
          acao: string
          tabela: string
          registro_id?: string | null
          dados_antes?: Json | null
          dados_depois?: Json | null
          created_at?: string
        }
        Update: Partial<Database['public']['Tables']['log_auditoria']['Insert']>
        Relationships: []
      }
      // 0059 — acesso a dado pessoal. Só `registrar_acesso` escreve.
      log_acesso: {
        Row: {
          id: string
          usuario_id: string | null
          acao: string
          recurso: string | null
          detalhe: Json | null
          ip: string | null
          user_agent: string | null
          origem: 'interno' | 'portal'
          created_at: string
        }
        Insert: Record<string, never>
        Update: Record<string, never>
        Relationships: []
      }
      // 0060 — fila de arquivos cujo anexo foi apagado. Baixa só por
      // `marcar_storage_removido`.
      storage_remocao_pendente: {
        Row: {
          id: string
          bucket: string
          path: string
          motivo: string
          solicitacao_id: string | null
          created_at: string
          removido_em: string | null
          erro: string | null
        }
        Insert: Record<string, never>
        Update: Record<string, never>
        Relationships: []
      }
      parceiros: {
        Row: {
          id: string
          razao_social: string
          documento: string
          tipo_pessoa: 'PF' | 'PJ' | null
          contato_principal_nome: string | null
          contato_principal_telefone: string | null
          contato_principal_email: string | null
          codigo_interno: string | null
          ativo: boolean
          solicitacoes_bloqueadas: boolean
          solicitacoes_bloqueadas_em: string | null
          observacoes_internas: string | null
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          razao_social: string
          documento: string
          tipo_pessoa?: 'PF' | 'PJ' | null
          contato_principal_nome?: string | null
          contato_principal_telefone?: string | null
          contato_principal_email?: string | null
          codigo_interno?: string | null
          ativo?: boolean
          solicitacoes_bloqueadas?: boolean
          solicitacoes_bloqueadas_em?: string | null
          observacoes_internas?: string | null
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['parceiros']['Insert']>
        Relationships: []
      }
      parceiro_usuarios: {
        Row: {
          id: string
          user_id: string
          parceiro_id: string
          nome_completo: string
          email: string
          perfil: ParceiroPerfil
          ativo: boolean
          convite_aceito_em: string | null
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          user_id: string
          parceiro_id: string
          nome_completo: string
          email: string
          perfil: ParceiroPerfil
          ativo?: boolean
          convite_aceito_em?: string | null
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['parceiro_usuarios']['Insert']>
        Relationships: []
      }
      parceiro_subcontratadas: {
        Row: {
          id: string
          parceiro_id: string
          razao_social: string
          documento: string | null
          tipo_pessoa: 'PF' | 'PJ' | null
          // contato_nome/contato_telefone foram dropadas pela 0055: eram
          // "colunas dormentes" desde a Fase 8.4 e as 427 linhas estavam todas
          // nulas — dado pessoal guardado sem finalidade (LGPD art. 6, III).
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          parceiro_id: string
          razao_social: string
          documento?: string | null
          tipo_pessoa?: 'PF' | 'PJ' | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['parceiro_subcontratadas']['Insert']>
        Relationships: []
      }
      parceiro_motoristas: {
        Row: {
          id: string
          parceiro_id: string
          nome_completo: string
          cpf: string
          telefone: string | null
          subcontratada_parceiro_id: string | null
          observacoes: string | null
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          parceiro_id: string
          nome_completo: string
          cpf: string
          telefone?: string | null
          subcontratada_parceiro_id?: string | null
          observacoes?: string | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['parceiro_motoristas']['Insert']>
        Relationships: []
      }
      parceiro_veiculos: {
        Row: {
          id: string
          parceiro_id: string
          placa: string
          tipo: string | null
          subcontratada_parceiro_id: string | null
          observacoes: string | null
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          parceiro_id: string
          placa: string
          tipo?: string | null
          subcontratada_parceiro_id?: string | null
          observacoes?: string | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['parceiro_veiculos']['Insert']>
        Relationships: []
      }
      parceiro_carretas: {
        Row: {
          id: string
          parceiro_id: string
          placa: string
          tipo: string | null
          subcontratada_parceiro_id: string | null
          // Coluna dormente (Fase 8.4): mantida no banco; sem UI no portal.
          capacidade_ton: number | null
          observacoes: string | null
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          parceiro_id: string
          placa: string
          tipo?: string | null
          subcontratada_parceiro_id?: string | null
          capacidade_ton?: number | null
          observacoes?: string | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['parceiro_carretas']['Insert']>
        Relationships: []
      }
      parceiro_pamcards: {
        Row: {
          id: string
          parceiro_id: string
          numero: string
          apelido: string | null
          ativo: boolean
          created_at: string
          updated_at: string
          created_by: string | null
        }
        Insert: {
          id?: string
          parceiro_id: string
          numero: string
          apelido?: string | null
          ativo?: boolean
          created_at?: string
          updated_at?: string
          created_by?: string | null
        }
        Update: Partial<Database['public']['Tables']['parceiro_pamcards']['Insert']>
        Relationships: []
      }
      // 0045 — linha única do kill switch / modo manutenção compartilhado.
      system_status: {
        Row: {
          id: number
          maintenance: boolean
          message: string | null
          updated_at: string
        }
        Insert: {
          id?: number
          maintenance?: boolean
          message?: string | null
          updated_at?: string
        }
        Update: Partial<Database['public']['Tables']['system_status']['Insert']>
        Relationships: []
      }
      // 0079 — limites de SLA por etapa (Metas e SLA). Escrita só pela RPC
      // salvar_metas_sla; o trigger carimba atualizado_em/por.
      sla_etapas: {
        Row: {
          id: string
          status: SlaEtapaStatus
          aviso_min: number
          alerta_min: number
          ativo: boolean
          atualizado_em: string
          atualizado_por: string | null
        }
        // Sem GRANT de INSERT; UPDATE só nestas colunas (e só pela RPC).
        Insert: never
        Update: { aviso_min?: number; alerta_min?: number; ativo?: boolean }
        Relationships: []
      }
      // 0079 — linha única com as metas do dia e o expediente.
      metas_operacao: {
        Row: {
          id: string
          singleton: boolean
          meta_finalizadas_dia: number | null
          meta_lead_time_p90_min: number | null
          alerta_validade_h: number
          /** `time` do Postgres: chega como `HH:MM:SS`. */
          expediente_inicio: string
          expediente_fim: string
          atualizado_em: string
          atualizado_por: string | null
        }
        // Sem GRANT de INSERT; UPDATE só nestas colunas (e só pela RPC).
        Insert: never
        Update: {
          meta_finalizadas_dia?: number | null
          meta_lead_time_p90_min?: number | null
          alerta_validade_h?: number
          expediente_inicio?: string
          expediente_fim?: string
        }
        Relationships: []
      }
      // 0079 — uma linha por mudança de status (trigger), mais o backfill do
      // log_auditoria. Só leitura para a equipe interna.
      solicitacao_transicoes: {
        Row: {
          id: number
          solicitacao_id: string
          de_status: SolicitacaoStatus | null
          para_status: SolicitacaoStatus
          em: string
          // usuario_id existe, mas o GRANT de SELECT da 0079 não o inclui:
          // só as RPCs SECURITY DEFINER (produtividade) leem quem mudou.
          fonte: 'trigger' | 'backfill'
        }
        Insert: never
        Update: never
        Relationships: []
      }
    }
    Views: {
      // Views SECURITY DEFINER do Portal de Parceiros (migrations 0017/0018).
      // Colunas anuláveis: views não carregam as garantias NOT NULL das tabelas.
      clientes_publicos: {
        Row: {
          id: string | null
          razao_social: string | null
          cidade: string | null
          uf: string | null
          // 0061 — o portal decide por estas colunas se oferece o pedido de
          // agendamento e qual antecedência exigir no seletor de data.
          // `observacoes_agendamento` NÃO entra (0062): é texto livre da equipe
          // e a view responde ao `anon`.
          requer_agendamento: boolean | null
          terminal_nome: string | null
          antecedencia_minima_horas: number | null
          // 0075 — a view lista minério E retorno; as flags separam as listas
          // no portal como o interno separa.
          cliente_minerio: boolean | null
          cliente_retorno: boolean | null
        }
        Relationships: []
      }
      // 0075 — cargas de retorno ativas para o seletor de retorno do portal.
      // `observacoes` NÃO entra: texto livre da equipe (mesma regra da 0062).
      cargas_retorno_publicas: {
        Row: {
          id: string | null
          cliente_id: string | null
          local_carregamento: string | null
          razao_social: string | null
          cidade: string | null
          uf: string | null
        }
        Relationships: []
      }
      portal_solicitacoes: {
        Row: {
          id: string | null
          numero_interno: number | null
          tipo: SolicitacaoTipo | null
          status: SolicitacaoStatus | null
          origem: SolicitacaoOrigem | null
          parceiro_id: string | null
          parceiro_usuario_id: string | null
          parceiro_motorista_id: string | null
          parceiro_veiculo_id: string | null
          parceiro_carreta_id: string | null
          parceiro_primeira_carreta_id: string | null
          parceiro_dolly_id: string | null
          parceiro_subcontratada_id: string | null
          cliente_id: string | null
          pamcard_status: PamcardStatus | null
          pamcard_numero: string | null
          observacoes: string | null
          created_at: string | null
          enviada_em: string | null
          finalizada_em: string | null
          // 0075 — carga de retorno escolhida (cliente + local).
          local_carregamento: string | null
        }
        Relationships: []
      }
    }
    Functions: {
      registrar_evento_portal: {
        Args: { p_tipo_evento: TipoEventoPortal; p_payload: Record<string, unknown> | null }
        Returns: string | null
      }
      atualizar_meu_nome: {
        Args: { novo_nome: string }
        Returns: undefined
      }
      // 0074 — o usuário troca só o próprio layout; 'erp' exige admin/analista.
      definir_meu_layout: {
        Args: { p_layout: LayoutPreferido }
        Returns: undefined
      }
      // 0078 — cadeado de processamento de uma conversa do agente.
      agente_reivindicar_conversa: {
        Args: { p_conversa_id: string; p_segundos: number }
        Returns: boolean
      }
      // 0077 — batimento de atividade; a sessão vem do JWT.
      registrar_atividade_sessao: {
        Args: Record<string, never>
        Returns: undefined
      }
      marcar_meu_convite_aceito: {
        Args: Record<string, never>
        Returns: string | null
      }
      portal_editar_solicitacao: {
        Args: {
          p_id: string
          p_motorista: string
          p_veiculo: string
          p_carreta: string | null
          p_primeira_carreta: string | null
          p_dolly: string | null
          p_subcontratada: string | null
          p_cliente: string
          p_pamcard_status: string
          p_pamcard_numero: string | null
          p_observacoes: string | null
          // 0075 — opcionais: sem eles o tipo e o local ficam como estão.
          p_tipo?: SolicitacaoTipo | null
          p_local_carregamento?: string | null
        }
        Returns: string
      }
      portal_cancelar_solicitacao: {
        Args: { p_id: string }
        Returns: string
      }
      // 0059 — registro de acesso a dado pessoal (LGPD art. 37). Chamada
      // fire-and-forget por `lib/acesso.ts` nos dois apps.
      registrar_acesso: {
        Args: { p_acao: string; p_recurso?: string | null; p_detalhe?: Json | null }
        Returns: string | null
      }
      // 0060 — baixa na fila de remoção do storage, após o app apagar (ou
      // falhar ao apagar) o arquivo do anexo.
      marcar_storage_removido: {
        Args: { p_path: string; p_erro?: string | null }
        Returns: undefined
      }
      // 0061 — agendamentos. O parceiro escreve só por RPC (não tem SELECT em
      // `solicitacoes`, então UPDATE direto afetaria zero linhas em silêncio).
      portal_solicitar_agendamento: {
        Args: {
          p_solicitacao_id: string
          p_data_preferida: string
          p_hora_preferida: string | null
          p_observacoes: string | null
          // 0068 — opcional: o parceiro informa o número da nota para encurtar a
          // busca da equipe no Corporate.
          p_nota_fiscal?: string | null
          // 0069 — obrigatório quando o terminal separa a grade por tipo de
          // veículo (o banco recusa o pedido sem ele). Opcional nos demais.
          p_tipo_veiculo?: TipoVeiculo | null
        }
        Returns: string
      }
      // 0070 — registra o aceite do termo pelo usuário logado. `origem` é
      // derivada no servidor, não vem do payload.
      registrar_aceite_termos: {
        Args: { p_versao: string }
        Returns: string
      }
      portal_cancelar_agendamento: {
        Args: { p_id: string }
        Returns: string
      }
      portal_reagendar_agendamento: {
        Args: {
          p_id: string
          p_motivo: string | null
          p_nova_data: string
          p_nova_hora: string | null
        }
        Returns: string
      }
      agendamento_reagendar: {
        Args: {
          p_agendamento_id: string
          p_motivo: string | null
          p_nova_data: string
          p_nova_hora: string | null
        }
        Returns: string
      }
      // Trava de concorrência: resolve a corrida numa única instrução. Quem
      // chegar depois recebe PT409.
      agendamento_assumir: {
        Args: { p_id: string }
        Returns: string
      }
      // Referência PARCIAL: conta só os veículos da própria LHG no slot. A vaga
      // real vive no sistema do terminal (SPEC-AGENDAMENTOS 3.1.2).
      agendamentos_ocupacao_slot: {
        Args: { p_cliente_id: string; p_data: string }
        // Devolve a grade INTEIRA, com o tipo de cada slot (0069): é assim que
        // a tela descobre, numa consulta só, se o terminal separa por tipo e
        // quais tipos ele atende. O filtro por tipo é feito na tela.
        Returns: {
          hora: string
          tipo_veiculo: TipoVeiculoSlot
          duracao_minutos: number
          capacidade: number | null
          ocupados: number
        }[]
      }
      // Não é mais chamada pela tela: o cadastro passou a gerar a grade a partir
      // da faixa informada pelo terminal (início/fim/duração/vagas), porque cada
      // terminal novo trouxe números próprios — a MRS foi descrita como "padrão
      // do TCI" e veio com 30 min e 3 vagas. Fica no banco por documentar os
      // dois presets que os seeds das 0061/0063 usam.
      terminal_aplicar_grade_padrao: {
        Args: { p_cliente_id: string; p_modelo: 'horaria' | 'janela_longa' }
        Returns: number
      }
      // 0057 — direitos do titular. Chamadas pela aba "Pedidos do titular"
      // de /privacidade.
      exportar_dados_titular: {
        Args: { p_cpf: string }
        Returns: Json
      }
      anonimizar_titular: {
        Args: { p_cpf: string; p_confirmar?: boolean }
        Returns: Json
      }
      // 0080 — dashboards (Painel, TV, Relatórios, Metas e SLA). Datas `p_de`/
      // `p_ate` em `YYYY-MM-DD`, dias de America/Campo_Grande. O formato dos
      // jsonb está em apps/interno/src/features/metricas/tipos.ts.
      painel_estado_atual: {
        Args: DashFiltros
        Returns: Json
      }
      painel_hoje: {
        Args: DashFiltros
        Returns: Json
      }
      relatorio_resumo: {
        Args: DashPeriodo & DashFiltros
        Returns: Json
      }
      relatorio_serie: {
        Args: DashPeriodo & DashFiltros & { p_granularidade?: 'hora' | 'dia' | 'semana' }
        Returns: {
          balde: string
          entradas: number
          finalizadas: number
          canceladas: number
          entradas_ant: number
          finalizadas_ant: number
        }[]
      }
      relatorio_tempo_etapas: {
        Args: DashPeriodo & DashFiltros
        Returns: {
          status: SlaEtapaStatus
          n: number
          p50_min: number | null
          p90_min: number | null
          acima_alerta_pct: number | null
        }[]
      }
      relatorio_ranking: {
        Args: DashPeriodo & DashFiltros & { p_dimensao?: string; p_limite?: number }
        Returns: {
          /** 'sem' quando a dimensão está vazia. */
          chave: string
          rotulo: string
          entradas: number
          finalizadas: number
          lead_p50_min: number | null
          emissao_p50_min: number | null
          emissao_p90_min: number | null
        }[]
      }
      relatorio_locais: {
        Args: DashPeriodo
        /** Local vazio vem como 'Sem local'. */
        Returns: { local: string; qtd: number }[]
      }
      relatorio_mapa_calor: {
        Args: DashPeriodo & DashFiltros
        Returns: { dow: number; hora: number; entradas: number }[]
      }
      relatorio_produtividade: {
        Args: DashPeriodo
        Returns: Json
      }
      ids_para_drill: {
        Args: DashPeriodo & DashFiltros & { p_tipo: string }
        Returns: string[]
      }
      // Devolve linhas de solicitacoes: aceita select/embed/count/range.
      solicitacoes_drill: {
        Args: DashPeriodo & DashFiltros & { p_tipo: string }
        Returns: Database['public']['Tables']['solicitacoes']['Row'][]
        SetofOptions: {
          from: '*'
          to: 'solicitacoes'
          isOneToOne: false
          isSetofReturn: true
        }
      }
      exportar_solicitacoes_periodo: {
        Args: DashPeriodo & DashFiltros & { p_offset?: number; p_limite?: number }
        Returns: {
          numero_interno: number
          origem: string
          parceiro: string | null
          cliente: string | null
          material: string | null
          local: string | null
          status: SolicitacaoStatus
          criada_em: string
          finalizada_em: string | null
          lead_min: number | null
          min_recebida: number | null
          min_em_cadastro: number | null
          min_instrucao_emitida: number | null
          min_oc_gerada: number | null
          min_oc_enviada: number | null
        }[]
      }
      // Só admin (42501 'forbidden' para os demais); grava tudo numa transação.
      salvar_metas_sla: {
        Args: { p: Json }
        Returns: undefined
      }
    }
    Enums: Record<string, never>
  }
}

export type Tables<T extends keyof Database['public']['Tables']> =
  Database['public']['Tables'][T]['Row']

export type TablesInsert<T extends keyof Database['public']['Tables']> =
  Database['public']['Tables'][T]['Insert']

export type TablesUpdate<T extends keyof Database['public']['Tables']> =
  Database['public']['Tables'][T]['Update']

export type Views<T extends keyof Database['public']['Views']> =
  Database['public']['Views'][T]['Row']
