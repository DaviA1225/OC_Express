import * as React from 'react'
import { useNavigate, useParams } from 'react-router-dom'
import { AlertCircle, ArrowLeft, Check, CheckCircle2, ChevronLeft, ChevronRight, Copy, CreditCard, Mail, MessageCircle, MoreHorizontal, Pencil, RotateCcw, Undo2, X } from 'lucide-react'
import { format } from 'date-fns'
import { ptBR } from 'date-fns/locale'
import { toast } from 'sonner'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Textarea } from '@/components/ui/textarea'
import { Skeleton } from '@/components/ui/skeleton'
import { Combobox, type ComboboxOption } from '@/components/shared/Combobox'
import {
  Select, SelectContent, SelectItem, SelectTrigger, SelectValue,
} from '@/components/ui/select'
import { RadioGroup, RadioGroupItem } from '@/components/ui/radio-group'
import {
  Dialog, DialogContent, DialogHeader, DialogBody, DialogFooter, DialogTitle, DialogDescription,
} from '@/components/ui/dialog'
import { ConfirmDialog } from '@/components/shared/ConfirmDialog'
import {
  DropdownMenu, DropdownMenuTrigger, DropdownMenuContent, DropdownMenuItem,
} from '@/components/ui/dropdown-menu'
import { SolicitacaoStatusBadge } from '@/components/shared/SolicitacaoStatusBadge'
import { Spinner } from '@/components/shared/Spinner'
import { PageHeader } from '@/components/layout/PageHeader'
import {
  useSolicitacao,
  useUpdateSolicitacao,
  useTransitStatus,
  useDuplicateSolicitacao,
} from '@/features/solicitacoes/useSolicitacoes'
import { canCancel, isEditable, STATUS_CLASSES } from '@/features/solicitacoes/status'
import { useAuth } from '@/hooks/useAuth'
import { canEditSolicitacoes } from '@/features/auth/permissions'
import { useCrudOptions } from '@/features/crud/useCrudOptions'
import { useQuery } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'
import { AnexosCard } from '@/features/anexos/AnexosCard'
import { HistoricoCard } from '@/features/solicitacoes/HistoricoCard'
import { fetchProximaDaFila } from '@/features/solicitacoes/useSolicitacoes'
import { useCabecalhoFixo } from '@/hooks/useCabecalhoFixo'
import { AgendamentoCard } from '@/features/agendamentos/AgendamentoCard'
import { usePendencias, useDevolverParceiro, useMarcarPendenciaVista, useMarcarPendencia, useResolverPendenciaInterna, type Pendencia } from '@/features/solicitacoes/usePendencias'
const GerarOCDialog = React.lazy(() =>
  import('@/features/pdf-generator/GerarOCDialog').then((m) => ({ default: m.GerarOCDialog })),
)
const WhatsAppEnvioDialog = React.lazy(() =>
  import('@/features/whatsapp/WhatsAppEnvioDialog').then((m) => ({ default: m.WhatsAppEnvioDialog })),
)
import { formatNumeroOC, formatTelefone, formatarPamcardParaExibicao, cn } from '@/lib/utils'
import { isValidTelefone } from '@/lib/validators'
import { normalizeWhatsAppPhone, buildWhatsAppLink, formatOCWhatsAppMessage } from '@/features/whatsapp/whatsapp'
import { getOcPdfSignedUrl } from '@/features/pdf-generator/ocPdf'
import type { MaterialSubtipo, SolicitacaoStatus, Tables } from '@/types/database.types'
import { isMineralMaterial } from '@/features/solicitacoes/material'

type MotoristaOpt = Pick<Tables<'motoristas'>, 'id' | 'nome_completo' | 'cpf'>
type VeiculoOpt = Pick<Tables<'veiculos'>, 'id' | 'placa' | 'subcontratada_id'>
type CarretaOpt = Pick<Tables<'carretas'>, 'id' | 'placa'>
type SubcontratadaOpt = Pick<Tables<'subcontratadas'>, 'id' | 'razao_social' | 'documento'>
type ClienteOpt = Pick<Tables<'clientes'>, 'id' | 'razao_social'>
type MaterialOpt = Pick<Tables<'materiais'>, 'id' | 'nome' | 'filial' | 'origem_padrao'>

const SUBTIPOS: MaterialSubtipo[] = ['SINTER', 'HEMATITA', 'LUMP']
const LOCAIS_CARREGAMENTO = ['TUPACERY', 'URUCUM'] as const

interface SolicitacaoDetailPageProps {
  /**
   * Modo ERP (fase 2): o detalhe abre num painel ao lado da grade. O id vem do
   * painel em vez da rota, e o layout vira uma coluna só — as 3 colunas da
   * página cheia dependem da largura da TELA e espremeriam o painel.
   */
  embutido?: { id: string }
}

export function SolicitacaoDetailPage({ embutido }: SolicitacaoDetailPageProps = {}) {
  const params = useParams<{ id: string }>()
  const id = embutido?.id ?? params.id
  const navigate = useNavigate()
  const { profile } = useAuth()
  const canEdit = canEditSolicitacoes(profile)
  const detail = useSolicitacao(id)
  const update = useUpdateSolicitacao()
  const transit = useTransitStatus()
  const duplicate = useDuplicateSolicitacao()

  const [confirmCancel, setConfirmCancel] = React.useState(false)
  const [confirmDuplicate, setConfirmDuplicate] = React.useState(false)
  const [confirmReabrir, setConfirmReabrir] = React.useState(false)
  const [confirmReativar, setConfirmReativar] = React.useState(false)
  const [instrInput, setInstrInput] = React.useState('')
  const [showInstrForm, setShowInstrForm] = React.useState(false)
  const [openGerarOC, setOpenGerarOC] = React.useState(false)
  const [openWhats, setOpenWhats] = React.useState(false)
  const [openDevolver, setOpenDevolver] = React.useState(false)
  const [openPendencia, setOpenPendencia] = React.useState(false)

  const pendencias = usePendencias(id)
  const devolver = useDevolverParceiro()
  const marcarPendencia = useMarcarPendencia()
  const resolverPendenciaInterna = useResolverPendenciaInterna()
  const pendenciaAberta = pendencias.data?.find((p) => p.status === 'aberta') ?? null

  const materialDetalhe = useQuery({
    enabled: !!detail.data?.material_id,
    queryKey: ['material-detalhe', detail.data?.material_id],
    queryFn: async () => {
      const { data, error } = await supabase
        .from('materiais')
        .select('cnpj_filial, filial, origem_padrao, observacoes_padrao')
        .eq('id', detail.data!.material_id!)
        .single()
      if (error) throw error
      return data as Pick<Tables<'materiais'>, 'cnpj_filial' | 'filial' | 'origem_padrao' | 'observacoes_padrao'>
    },
  })

  const [sentinelaCabecalho, cabecalhoFixo] = useCabecalhoFixo()
  const [buscandoProxima, setBuscandoProxima] = React.useState(false)
  const abrirProximaDaFila = async () => {
    if (!detail.data) return
    setBuscandoProxima(true)
    try {
      const prox = await fetchProximaDaFila(detail.data)
      if (prox) navigate(`/solicitacoes/${prox}`)
      else toast.info('Não há outra solicitação na fila de trabalho.')
    } catch {
      toast.error('Não foi possível buscar a próxima da fila.')
    } finally {
      setBuscandoProxima(false)
    }
  }

  if (detail.isLoading) {
    return (
      <div className="space-y-4">
        <Skeleton className="h-6 w-1/3" />
        <Skeleton className="h-32 w-full" />
        <Skeleton className="h-32 w-full" />
      </div>
    )
  }

  if (detail.isError) {
    return (
      <div className="rounded-lg border bg-card p-6 text-center text-body text-muted-foreground">
        <AlertCircle className="mx-auto mb-2 h-6 w-6 text-danger" />
        <p className="font-medium text-foreground">Não foi possível carregar a solicitação.</p>
        <p className="mt-1">Verifique a conexão e tente novamente.</p>
        <div className="mt-3 flex items-center justify-center gap-2">
          <Button variant="outline" onClick={() => { void detail.refetch() }}>
            <RotateCcw className="h-4 w-4" /> Tentar novamente
          </Button>
          {!embutido && (
            <Button variant="ghost" onClick={() => navigate('/solicitacoes')}>Voltar</Button>
          )}
        </div>
      </div>
    )
  }

  if (!detail.data) {
    return (
      <div className="rounded-lg border bg-card p-6 text-center text-body text-muted-foreground">
        Solicitação não encontrada.
        {/* No painel a lista já está ao lado: "voltar" só a recarregaria. */}
        {!embutido && (
          <div className="mt-3">
            <Button variant="outline" onClick={() => navigate('/solicitacoes')}>
              Voltar para Solicitações
            </Button>
          </div>
        )}
      </div>
    )
  }

  const s = detail.data
  const editable = isEditable(s.status) && canEdit
  // Solicitações vindas do portal trazem solicitante, motorista e veículo
  // definidos pelo parceiro — a equipe interna não edita esses dados aqui.
  const isParceiro = s.origem === 'parceiro'
  // Cópia feita pela equipe (Duplicar, 0081) é do parceiro mas não aparece no
  // portal: não há com quem fazer o loop de pendência — ela é tratada como
  // interna nesse ponto (o banco também grava a pendência sem parceiro).
  const visivelNoPortal = isParceiro && !s.oculta_no_portal
  // Solicitação de parceiro chega sem material definido; ele é obrigatório para
  // sair de "recebida" (constraint solicitacoes_material_obrigatorio_apos_cadastro).
  // Vale também para o retorno (0075): é o material que diz se a OC exige
  // instrução — Pedra, Milho e Areia dispensam. Sem material, o botão cairia em
  // "Informar instrução".
  const materialPendente = s.origem === 'parceiro' && !s.material_id
  // "Devolver ao parceiro" só faz sentido em solicitação de parceiro ainda em
  // andamento e sem outra pendência aberta.
  const podeDevolver =
    canEdit && visivelNoPortal && s.status !== 'finalizada' &&
    s.status !== 'cancelada' && !pendenciaAberta
  // "Marcar pendência" é o equivalente interno do "devolver": para solicitações
  // sem parceiro (origem interna/e-mail) ou fora do portal, a própria equipe
  // abre e resolve o alerta.
  const podeMarcarPendencia =
    canEdit && !visivelNoPortal && s.status !== 'finalizada' &&
    s.status !== 'cancelada' && !pendenciaAberta

  return (
    <div className="space-y-4">
      {s.status === 'cancelada' && (
        <div className="flex flex-wrap items-center justify-between gap-3 rounded-lg border border-danger-border bg-danger-subtle px-4 py-3">
          <div className="flex items-start gap-2 text-body text-danger">
            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0" />
            <div>
              <p className="font-medium">Solicitação cancelada.</p>
              <p className="text-body-sm">
                Os dados continuam editáveis, mas a solicitação fica fora do fluxo ativo. Reative para voltar ao status "Recebida".
              </p>
            </div>
          </div>
          {canEdit && (
            <Button
              size="sm"
              variant="outline"
              onClick={() => setConfirmReativar(true)}
              disabled={transit.isPending}
            >
              <RotateCcw className="h-4 w-4" />
              Reativar
            </Button>
          )}
        </div>
      )}

      {materialPendente && s.status === 'recebida' && (
        <div className="flex items-start gap-2 rounded-lg border border-warning-border bg-warning-subtle px-4 py-3">
          <AlertCircle className="mt-0.5 h-4 w-4 shrink-0 text-warning" />
          <div className="text-body text-warning">
            <p className="font-medium">Material não definido.</p>
            <p className="text-body-sm">
              Solicitação enviada pelo parceiro sem material. Defina o material no
              bloco "Destino e material" antes de avançar para emissão.
            </p>
          </div>
        </div>
      )}

      {pendenciaAberta && visivelNoPortal && (
        <div className="flex items-start gap-2 rounded-lg border border-warning-border bg-warning-subtle px-4 py-3">
          <Undo2 className="mt-0.5 h-4 w-4 shrink-0 text-warning" />
          <div className="text-body text-warning">
            <p className="font-medium">
              Devolvida ao parceiro, aguardando resolução
              <span className="font-normal">
                {' · desde '}
                {format(new Date(pendenciaAberta.created_at), "dd/MM 'às' HH:mm", { locale: ptBR })}
              </span>
            </p>
            <p className="mt-0.5 text-body-sm">
              Motivo: {pendenciaAberta.motivo}
            </p>
          </div>
        </div>
      )}

      {pendenciaAberta && !visivelNoPortal && (
        <div className="flex items-start justify-between gap-3 rounded-lg border border-danger-border bg-danger-subtle px-4 py-3">
          <div className="flex items-start gap-2">
            <AlertCircle className="mt-0.5 h-4 w-4 shrink-0 text-danger" />
            <div className="text-body text-danger">
              <p className="font-medium">
                Pendência aberta
                <span className="font-normal">
                  {' · desde '}
                  {format(new Date(pendenciaAberta.created_at), "dd/MM 'às' HH:mm", { locale: ptBR })}
                </span>
              </p>
              <p className="mt-0.5 text-body-sm">
                Motivo: {pendenciaAberta.motivo}
              </p>
            </div>
          </div>
          <Button
            variant="outline"
            size="sm"
            className="shrink-0"
            disabled={resolverPendenciaInterna.isPending}
            onClick={() => resolverPendenciaInterna.mutate(pendenciaAberta.id)}
          >
            {resolverPendenciaInterna.isPending ? (
              <Spinner />
            ) : (
              <CheckCircle2 className="h-4 w-4" />
            )}
            Resolver
          </Button>
        </div>
      )}

      {/* Cabeçalho fixo: número, status e a ação da etapa ficam à mão enquanto
          o atendente rola para preencher os blocos (antes era preciso voltar ao
          topo para avançar). Só na página inteira — o painel do modo ERP já
          tem o próprio cabeçalho. */}
      {!embutido && <div ref={sentinelaCabecalho} aria-hidden className="h-0" />}
      <div
        className={cn(
          // O sticky para no padding do <main>: topo negativo + margem/padding
          // iguais ao padding dele cobrem a faixa de cima sem deslocar nada (`!`
          // vence a margem do space-y-4 do pai).
          !embutido &&
            'sticky -top-3 z-20 -mx-3 !-mt-3 border-b border-transparent bg-canvas px-3 pb-2 pt-3 sm:-top-4 sm:-mx-4 sm:!-mt-4 sm:px-4 sm:pt-4 md:-top-5 md:-mx-6 md:!-mt-5 md:px-6 md:pt-5 print:static print:!m-0 print:border-0 print:p-0',
          // Só cor da borda e sombra mudam ao grudar: nada de salto de layout.
          !embutido && cabecalhoFixo && 'border-border shadow-sm',
        )}
      >
      <PageHeader
        className="mb-0"
        breadcrumb={embutido ? undefined : [
          { label: 'Solicitações', to: '/solicitacoes' },
          { label: formatNumeroOC(s.numero_interno) },
        ]}
        title={formatNumeroOC(s.numero_interno)}
        meta={
          <>
            <SolicitacaoStatusBadge status={s.status} />
            <span className="text-body-sm text-muted-foreground">{s.tipo === 'retorno' ? 'Retorno' : 'Carregamento'}</span>
          </>
        }
        description={`Criada em ${format(new Date(s.created_at), "dd/MM/yyyy 'às' HH:mm", { locale: ptBR })}${
          isParceiro && s.oculta_no_portal ? ' · cópia da equipe, fora do portal do parceiro' : ''
        }`}
        actions={
        <>
          {canEdit && (
            <StatusActions
              status={s.status}
              hasInstrucao={!!s.numero_instrucao}
              requerInstrucao={s.material?.requer_instrucao ?? true}
              onAdvanceInstrucao={() => {
                setInstrInput(s.numero_instrucao ?? '')
                setShowInstrForm(true)
              }}
              onAdvanceFinalizar={() => {
                if (id) transit.mutate({
                  id,
                  status: 'finalizada',
                  extra: { finalizada_em: new Date().toISOString() },
                })
              }}
              onMarcarEmCadastro={() => {
                if (id) transit.mutate({ id, status: 'em_cadastro' })
              }}
              onVoltarRecebida={() => {
                if (id) transit.mutate({ id, status: 'recebida' })
              }}
              onGerarOC={() => setOpenGerarOC(true)}
              onEnviarWhats={() => setOpenWhats(true)}
              onMarcarEnviada={() => {
                if (id) transit.mutate({
                  id,
                  status: 'oc_enviada',
                  extra: { enviada_em: new Date().toISOString() },
                })
              }}
              disabled={transit.isPending}
              bloquearAvanco={materialPendente}
            />
          )}
          {canEdit && canCancel(s.status) && (
            <Button variant="ghost" size="sm" onClick={() => setConfirmCancel(true)} className="text-destructive hover:text-destructive">
              <X className="h-4 w-4" />
              Cancelar solicitação
            </Button>
          )}
          {canEdit && (
            <DropdownMenu>
              <DropdownMenuTrigger asChild>
                <Button variant="outline" size="sm" title="Mais ações">
                  <MoreHorizontal className="h-4 w-4" />
                  <span className="hidden sm:inline">Mais</span>
                </Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align="end" className="w-56">
                {podeDevolver && (
                  <DropdownMenuItem onSelect={() => setOpenDevolver(true)} disabled={devolver.isPending}>
                    <Undo2 className="mr-2 h-4 w-4" />
                    Devolver ao parceiro
                  </DropdownMenuItem>
                )}
                {podeMarcarPendencia && (
                  <DropdownMenuItem onSelect={() => setOpenPendencia(true)} disabled={marcarPendencia.isPending}>
                    <AlertCircle className="mr-2 h-4 w-4" />
                    Marcar pendência
                  </DropdownMenuItem>
                )}
                {s.status === 'finalizada' && (
                  <DropdownMenuItem onSelect={() => setConfirmReabrir(true)} disabled={transit.isPending}>
                    <RotateCcw className="mr-2 h-4 w-4" />
                    Reabrir para correção
                  </DropdownMenuItem>
                )}
                {s.status === 'cancelada' && (
                  <DropdownMenuItem onSelect={() => setConfirmReativar(true)} disabled={transit.isPending}>
                    <RotateCcw className="mr-2 h-4 w-4" />
                    Reativar
                  </DropdownMenuItem>
                )}
                <DropdownMenuItem onSelect={() => setConfirmDuplicate(true)} disabled={duplicate.isPending}>
                  <Copy className="mr-2 h-4 w-4" />
                  Duplicar
                </DropdownMenuItem>
              </DropdownMenuContent>
            </DropdownMenu>
          )}
          {!embutido && (
            <Button variant="outline" size="sm" onClick={() => navigate('/solicitacoes')}>
              <ArrowLeft className="h-4 w-4" />
              Voltar
            </Button>
          )}
          {!embutido && (
            <Button
              variant="outline"
              size="sm"
              onClick={abrirProximaDaFila}
              disabled={buscandoProxima}
              title="Abrir a próxima solicitação da fila de trabalho, na ordem da lista (sem os filtros da lista)"
            >
              {buscandoProxima ? <Spinner /> : <ChevronRight className="h-4 w-4" />}
              Próxima da fila
            </Button>
          )}
        </>
        }
      />
      </div>

      <div className={cn('grid grid-cols-1 gap-4', !embutido && 'lg:grid-cols-3')}>
        <div className={cn('space-y-4', !embutido && 'lg:col-span-2')}>
          {/* Na cópia feita pela equipe (fora do portal) quem pede já não é o
              parceiro: o solicitante fica editável e começa vazio. */}
          <SolicitanteCard
            solicitacao={s}
            editable={editable && !visivelNoPortal}
            lockedHint={
              visivelNoPortal && editable
                ? 'Solicitante enviado pelo parceiro, não editável aqui.'
                : isParceiro && editable && !s.solicitante_nome
                  ? 'Cópia feita pela equipe: informe quem está pedindo.'
                  : null
            }
            onSave={(values) => update.mutateAsync({ id: s.id, values })}
          />
          <MotoristaVeiculoCard
            solicitacao={s}
            editable={editable && !isParceiro}
            lockedHint={isParceiro && editable ? 'Motorista e veículo enviados pelo parceiro, não editáveis aqui.' : null}
            onSave={(values) => update.mutateAsync({ id: s.id, values })}
          />
          <DestinoMaterialCard solicitacao={s} editable={editable} onSave={(values) => update.mutateAsync({ id: s.id, values })} />
          {/* Pamcard só aparece nas solicitações vindas do portal de parceiros —
              no fluxo interno o cartão é gerenciado fora da solicitação. */}
          {s.origem === 'parceiro' && (
            <PamcardCard solicitacao={s} editable={editable} onSave={(values) => update.mutateAsync({ id: s.id, values })} />
          )}
          {showInstrForm && (
            <InstrucaoForm
              initial={s.numero_instrucao ?? instrInput}
              onCancel={() => setShowInstrForm(false)}
              onSave={async (numero) => {
                await transit.mutateAsync({
                  id: s.id,
                  status: 'instrucao_emitida',
                  extra: { numero_instrucao: numero },
                })
                setShowInstrForm(false)
              }}
            />
          )}
          <InstrucaoPdfCard solicitacao={s} />
          <AnexosCard solicitacaoId={s.id} editable={editable} />
        </div>

        <div className="space-y-4">
          {s.origem === 'parceiro' && (s.status === 'oc_gerada' || s.status === 'oc_enviada') && (
            <AvisarParceiroCard solicitacao={s} />
          )}
          {(pendencias.data?.length ?? 0) > 0 && (
            <PendenciasCard pendencias={pendencias.data ?? []} isParceiro={visivelNoPortal} />
          )}
          <AgendamentoCard solicitacaoId={s.id} clienteId={s.cliente_id} status={s.status} />
          <HistoricoCard
            solicitacaoId={s.id}
            motoristaCpf={s.motorista?.cpf ?? null}
            idsProprios={{
              motoristaId: s.motorista_id,
              parceiroMotoristaId: s.parceiro_motorista_id,
              veiculoId: s.veiculo_id,
              parceiroVeiculoId: s.parceiro_veiculo_id,
            }}
            clienteId={s.cliente_id}
            motoristaNome={s.motorista?.nome_completo ?? null}
            veiculoPlaca={s.veiculo?.placa ?? null}
          />
          <ObservacoesCard solicitacao={s} editable={editable} onSave={(values) => update.mutateAsync({ id: s.id, values })} />
          <TimelineCard solicitacao={s} />
        </div>
      </div>

      <ConfirmDialog
        open={confirmCancel}
        onOpenChange={setConfirmCancel}
        title="Cancelar solicitação?"
        description={`A solicitação ${formatNumeroOC(s.numero_interno)} será marcada como cancelada. Para refazer, duplique a solicitação depois.`}
        confirmLabel="Cancelar solicitação"
        destructive
        onConfirm={async () => {
          await transit.mutateAsync({ id: s.id, status: 'cancelada' })
          setConfirmCancel(false)
        }}
      />

      <ConfirmDialog
        open={confirmReabrir}
        onOpenChange={setConfirmReabrir}
        title="Reabrir solicitação para correção?"
        description={`A solicitação ${formatNumeroOC(s.numero_interno)} volta para o status "Em emissão" para permitir ajustes. O PDF e o número da instrução ficam preservados. Após corrigir, finalize novamente.`}
        confirmLabel="Reabrir"
        onConfirm={async () => {
          await transit.mutateAsync({
            id: s.id,
            status: 'em_cadastro',
            extra: { finalizada_em: null },
          })
          setConfirmReabrir(false)
          toast.success('Solicitação reaberta. Faça as correções e finalize novamente.')
        }}
      />

      <ConfirmDialog
        open={confirmReativar}
        onOpenChange={setConfirmReativar}
        title="Reativar solicitação?"
        description={`A solicitação ${formatNumeroOC(s.numero_interno)} volta para o status "Recebida" e retorna ao fluxo normal.`}
        confirmLabel="Reativar"
        onConfirm={async () => {
          await transit.mutateAsync({ id: s.id, status: 'recebida' })
          setConfirmReativar(false)
          toast.success('Solicitação reativada.')
        }}
      />

      <ConfirmDialog
        open={confirmDuplicate}
        onOpenChange={setConfirmDuplicate}
        title="Duplicar solicitação?"
        description={`Será criada uma nova solicitação com os mesmos dados de ${formatNumeroOC(s.numero_interno)} (motorista, veículo, cliente, material e observações). O status volta para "Recebida" e o número da instrução, PDF e datas de envio são limpos.${
          isParceiro
            ? ` A cópia continua vinculada ao parceiro${s.parceiro ? ` ${s.parceiro.razao_social}` : ''}, mas não aparece no portal dele.`
            : ''
        }`}
        confirmLabel="Duplicar"
        onConfirm={async () => {
          const created = await duplicate.mutateAsync({ sourceId: s.id })
          setConfirmDuplicate(false)
          navigate(`/solicitacoes/${created.id}`)
        }}
      />

      <DevolverParceiroDialog
        open={openDevolver}
        onOpenChange={setOpenDevolver}
        numero={formatNumeroOC(s.numero_interno)}
        saving={devolver.isPending}
        onConfirm={async (motivo) => {
          await devolver.mutateAsync({ solicitacaoId: s.id, motivo })
          setOpenDevolver(false)
        }}
      />

      <MarcarPendenciaDialog
        open={openPendencia}
        onOpenChange={setOpenPendencia}
        numero={formatNumeroOC(s.numero_interno)}
        saving={marcarPendencia.isPending}
        onConfirm={async (motivo) => {
          await marcarPendencia.mutateAsync({ solicitacaoId: s.id, motivo })
          setOpenPendencia(false)
        }}
      />

      {openGerarOC && (
        <React.Suspense fallback={null}>
          <GerarOCDialog
            open={openGerarOC}
            onOpenChange={setOpenGerarOC}
            solicitacao={s}
            material={materialDetalhe.data ?? null}
            onSaved={() => {
              toast.success('OC gerada.', {
                action: {
                  label: 'Enviar WhatsApp',
                  onClick: () => setOpenWhats(true),
                },
              })
            }}
          />
        </React.Suspense>
      )}

      {openWhats && (
        <React.Suspense fallback={null}>
          <WhatsAppEnvioDialog
            open={openWhats}
            onOpenChange={setOpenWhats}
            solicitacao={s}
          />
        </React.Suspense>
      )}
    </div>
  )
}

interface ActionsProps {
  status: Tables<'solicitacoes'>['status']
  hasInstrucao: boolean
  requerInstrucao: boolean
  onAdvanceInstrucao: () => void
  onAdvanceFinalizar: () => void
  onMarcarEmCadastro: () => void
  onVoltarRecebida: () => void
  onGerarOC: () => void
  onEnviarWhats: () => void
  onMarcarEnviada: () => void
  disabled: boolean
  bloquearAvanco: boolean
}

function StatusActions({ status, hasInstrucao, requerInstrucao, onAdvanceInstrucao, onAdvanceFinalizar, onMarcarEmCadastro, onVoltarRecebida, onGerarOC, onEnviarWhats, onMarcarEnviada, disabled, bloquearAvanco }: ActionsProps) {
  if (status === 'recebida') {
    return (
      <Button
        size="sm"
        variant="outline"
        onClick={onMarcarEmCadastro}
        disabled={disabled || bloquearAvanco}
        title={bloquearAvanco ? 'Defina o material antes de avançar para emissão' : undefined}
      >
        Marcar em emissão
      </Button>
    )
  }
  if (status === 'em_cadastro') {
    return (
      <div className="flex items-center gap-2">
        <Button size="sm" variant="ghost" onClick={onVoltarRecebida} disabled={disabled} title="Voltar status para 'Recebida'">
          <ChevronLeft className="h-4 w-4" />
          Voltar para Recebida
        </Button>
        {/* Sem material não se sabe se a OC exige instrução: nem instrução nem OC
            até o material ser definido (o banco já impede chegar aqui — 0076). */}
        {bloquearAvanco ? (
          <Button size="sm" disabled title={'Defina o material no bloco "Destino e material"'}>
            Defina o material
          </Button>
        ) : requerInstrucao ? (
          <Button size="sm" onClick={onAdvanceInstrucao} disabled={disabled}>
            Informar instrução
          </Button>
        ) : (
          <Button size="sm" onClick={onGerarOC} disabled={disabled} title="Material dispensa nº de instrução">
            Gerar OC
          </Button>
        )}
      </div>
    )
  }
  if (status === 'instrucao_emitida') {
    return (
      <div className="flex items-center gap-2">
        <Button size="sm" variant="outline" onClick={onAdvanceInstrucao} disabled={disabled}>
          Editar instrução
        </Button>
        <Button size="sm" onClick={onGerarOC} disabled={disabled}>
          Gerar OC
        </Button>
      </div>
    )
  }
  if (status === 'oc_gerada') {
    return (
      <div className="flex items-center gap-2">
        <Button size="sm" variant="outline" onClick={onGerarOC} disabled={disabled}>
          Regerar OC
        </Button>
        <Button
          size="sm"
          variant="outline"
          onClick={onMarcarEnviada}
          disabled={disabled}
          title="Marcar como enviada sem abrir o WhatsApp (ex.: enviou por outro meio)"
        >
          Marcar como enviada
        </Button>
        <Button size="sm" onClick={onEnviarWhats} disabled={disabled}>
          Enviar WhatsApp
        </Button>
      </div>
    )
  }
  if (status === 'oc_enviada') {
    return (
      <div className="flex items-center gap-2">
        <Button size="sm" variant="outline" onClick={onEnviarWhats} disabled={disabled}>
          Reenviar WhatsApp
        </Button>
        <Button size="sm" onClick={onAdvanceFinalizar} disabled={disabled}>
          Finalizar
        </Button>
      </div>
    )
  }
  if (!hasInstrucao && requerInstrucao && !bloquearAvanco && status !== 'cancelada' && status !== 'finalizada') {
    return (
      <Button size="sm" onClick={onAdvanceInstrucao} disabled={disabled}>
        Informar instrução
      </Button>
    )
  }
  return null
}

function CardShell({
  title, editable, isEditing, onEdit, onCancel, saving, children,
}: {
  title: string
  editable: boolean
  isEditing: boolean
  onEdit: () => void
  onCancel: () => void
  saving?: boolean
  children: React.ReactNode
}) {
  return (
    <section className="rounded-lg border bg-card">
      <header className="flex items-center justify-between border-b px-4 py-2">
        <div className="flex items-center gap-2">
          <h2 className="text-body-lg font-medium text-foreground">{title}</h2>
          {saving && (
            <span className="inline-flex items-center gap-1 text-meta text-muted-foreground">
              <Spinner className="h-3 w-3" />
              Salvando…
            </span>
          )}
        </div>
        {editable && !isEditing && (
          <Button variant="ghost" size="sm" onClick={onEdit} aria-label={`Editar ${title}`}>
            <Pencil className="h-4 w-4" />
          </Button>
        )}
        {isEditing && (
          <Button variant="ghost" size="sm" onClick={onCancel}>
            Descartar
          </Button>
        )}
      </header>
      <div className="p-4">{children}</div>
    </section>
  )
}

interface CardProps {
  solicitacao: ReturnType<typeof useSolicitacao>['data'] extends infer T ? NonNullable<T> : never
  editable: boolean
  onSave: (values: Partial<Tables<'solicitacoes'>>) => Promise<unknown>
  /** Aviso sob os dados: edição bloqueada (dado veio do parceiro) ou campo a preencher. */
  lockedHint?: string | null
}

function SolicitanteCard({ solicitacao, editable, onSave, lockedHint }: CardProps) {
  const [editing, setEditing] = React.useState(false)
  const [nome, setNome] = React.useState(solicitacao.solicitante_nome ?? '')
  const [tel, setTel] = React.useState(solicitacao.solicitante_telefone ?? '')
  const [saving, setSaving] = React.useState(false)
  const [erroTel, setErroTel] = React.useState<string | null>(null)

  const [lastSync, setLastSync] = React.useState({ solicitacao, editing })
  if (lastSync.solicitacao !== solicitacao || lastSync.editing !== editing) {
    setLastSync({ solicitacao, editing })
    if (!editing) {
      setNome(solicitacao.solicitante_nome ?? '')
      setTel(solicitacao.solicitante_telefone ?? '')
      if (erroTel !== null) setErroTel(null)
    }
  }

  const submit = async () => {
    if (tel && !isValidTelefone(tel)) { setErroTel('Telefone inválido'); return }
    setErroTel(null)
    setSaving(true)
    try {
      await onSave({
        solicitante_nome: nome || null,
        solicitante_telefone: tel ? formatTelefone(tel) : null,
      })
      setEditing(false)
    } finally { setSaving(false) }
  }

  return (
    <CardShell title="Solicitante" editable={editable} isEditing={editing} onEdit={() => setEditing(true)} onCancel={() => setEditing(false)} saving={saving}>
      {!editing ? (
        <>
          <dl className="grid grid-cols-2 gap-x-4 gap-y-3 text-body">
            <Field label="Nome" value={solicitacao.solicitante_nome} />
            <Field label="Telefone" value={solicitacao.solicitante_telefone} />
          </dl>
          {lockedHint && <p className="mt-3 text-meta text-muted-foreground">{lockedHint}</p>}
        </>
      ) : (
        <div className="space-y-3">
          <div className="grid grid-cols-[1.4fr_1fr] gap-3">
            <div className="space-y-1.5">
              <Label htmlFor="d-sol-nome">Nome</Label>
              <Input id="d-sol-nome" value={nome} onChange={(e) => setNome(e.target.value)} />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="d-sol-tel">Telefone</Label>
              <Input
                id="d-sol-tel"
                value={tel}
                onChange={(e) => setTel(formatTelefone(e.target.value))}
                placeholder="(00) 00000-0000"
              />
              {erroTel && <p className="text-meta text-destructive">{erroTel}</p>}
            </div>
          </div>
          <div className="flex justify-end gap-2">
            <Button variant="outline" size="sm" onClick={() => setEditing(false)} disabled={saving}>Descartar</Button>
            <Button size="sm" onClick={submit} disabled={saving}>
              {saving && <Spinner className="h-3.5 w-3.5" />}
              Salvar
            </Button>
          </div>
        </div>
      )}
    </CardShell>
  )
}

function MotoristaVeiculoCard({ solicitacao, editable, onSave, lockedHint }: CardProps) {
  const [editing, setEditing] = React.useState(false)
  const [motorista, setMotorista] = React.useState<string | null>(solicitacao.motorista_id)
  const [veiculo, setVeiculo] = React.useState<string | null>(solicitacao.veiculo_id)
  const [carreta, setCarreta] = React.useState<string | null>(solicitacao.carreta_id)
  const [primeiraCarreta, setPrimeiraCarreta] = React.useState<string | null>(solicitacao.primeira_carreta_id)
  const [dolly, setDolly] = React.useState<string | null>(solicitacao.dolly_id)
  const [subcontratada, setSubcontratada] = React.useState<string | null>(solicitacao.subcontratada_id)
  const [saving, setSaving] = React.useState(false)

  // `enabled: editing` — em modo leitura o card mostra os dados vindos do JOIN
  // da própria solicitação, não das listas. Sem a guarda, abrir uma OC só para
  // conferir baixava motoristas, veículos, carretas e subcontratadas inteiros.
  const motoristas = useCrudOptions<MotoristaOpt>({ table: 'motoristas', selectColumns: 'id, nome_completo, cpf', orderBy: 'nome_completo', enabled: editing })
  const veiculos = useCrudOptions<VeiculoOpt>({ table: 'veiculos', selectColumns: 'id, placa, subcontratada_id', orderBy: 'placa', enabled: editing })
  const carretas = useCrudOptions<CarretaOpt>({ table: 'carretas', selectColumns: 'id, placa', orderBy: 'placa', enabled: editing })
  const subcontratadas = useCrudOptions<SubcontratadaOpt>({ table: 'subcontratadas', selectColumns: 'id, razao_social, documento', orderBy: 'razao_social', enabled: editing })

  const [lastTransporteSync, setLastTransporteSync] = React.useState({ solicitacao, editing })
  if (lastTransporteSync.solicitacao !== solicitacao || lastTransporteSync.editing !== editing) {
    setLastTransporteSync({ solicitacao, editing })
    if (!editing) {
      setMotorista(solicitacao.motorista_id)
      setVeiculo(solicitacao.veiculo_id)
      setCarreta(solicitacao.carreta_id)
      setPrimeiraCarreta(solicitacao.primeira_carreta_id)
      setDolly(solicitacao.dolly_id)
      setSubcontratada(solicitacao.subcontratada_id)
    }
  }

  const veiculoSubAuto = React.useRef<string | null>(null)
  React.useEffect(() => {
    if (!editing) return
    const veic = (veiculos.data ?? []).find((v) => v.id === veiculo)
    const auto = veic?.subcontratada_id ?? null
    if (!auto) return
    if (!subcontratada || subcontratada === veiculoSubAuto.current) {
      setSubcontratada(auto)
      veiculoSubAuto.current = auto
    }
  }, [editing, veiculo, veiculos.data, subcontratada])

  const motOpts: ComboboxOption[] = (motoristas.data ?? []).map((m) => ({ value: m.id, label: m.nome_completo, hint: m.cpf }))
  const veicOpts: ComboboxOption[] = (veiculos.data ?? []).map((v) => ({ value: v.id, label: v.placa }))
  const carOpts: ComboboxOption[] = (carretas.data ?? []).map((c) => ({ value: c.id, label: c.placa }))
  const subOpts: ComboboxOption[] = (subcontratadas.data ?? []).map((s) => ({ value: s.id, label: s.razao_social, hint: s.documento ?? undefined }))

  const submit = async () => {
    // Última carreta e subcontratada são obrigatórias na composição da OC.
    if (!carreta) {
      toast.error('Última carreta é obrigatória.')
      return
    }
    if (!subcontratada) {
      toast.error('Subcontratada é obrigatória.')
      return
    }
    setSaving(true)
    try {
      await onSave({
        motorista_id: motorista,
        veiculo_id: veiculo,
        carreta_id: carreta,
        primeira_carreta_id: primeiraCarreta,
        dolly_id: dolly,
        subcontratada_id: subcontratada,
      })
      setEditing(false)
    } finally { setSaving(false) }
  }

  return (
    <CardShell title="Motorista e veículo" editable={editable} isEditing={editing} onEdit={() => setEditing(true)} onCancel={() => setEditing(false)} saving={saving}>
      {!editing ? (
        <>
          <dl className="grid grid-cols-2 gap-x-4 gap-y-3 text-body">
            <Field
              label="Motorista"
              value={solicitacao.motorista?.nome_completo}
              extra={solicitacao.motorista?.cpf}
            />
            <Field
              label="Subcontratada"
              value={solicitacao.subcontratada?.razao_social}
              extra={solicitacao.subcontratada?.documento}
            />
            <Field label="Cavalo" value={solicitacao.veiculo?.placa} />
            <Field label="1ª Carreta" value={solicitacao.primeira_carreta?.placa} />
            <Field label="Dolly" value={solicitacao.dolly?.placa} />
            <Field label="Última Carreta" value={solicitacao.carreta?.placa} />
          </dl>
          {lockedHint && <p className="mt-3 text-meta text-muted-foreground">{lockedHint}</p>}
        </>
      ) : (
        <div className="space-y-3">
          <div className="space-y-1.5">
            <Label>Motorista</Label>
            <Combobox options={motOpts} value={motorista} onChange={setMotorista}
              placeholder="Selecionar" loading={motoristas.isLoading} />
          </div>
          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1.5">
              <Label>Cavalo</Label>
              <Combobox options={veicOpts} value={veiculo} onChange={setVeiculo}
                placeholder="Selecionar" loading={veiculos.isLoading} />
            </div>
            <div className="space-y-1.5">
              <Label>Última Carreta *</Label>
              <Combobox options={carOpts} value={carreta} onChange={setCarreta}
                placeholder="Buscar pela placa" loading={carretas.isLoading} />
            </div>
          </div>
          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1.5">
              <Label>1ª Carreta</Label>
              <Combobox options={carOpts} value={primeiraCarreta} onChange={setPrimeiraCarreta}
                placeholder="Opcional" loading={carretas.isLoading} />
            </div>
            <div className="space-y-1.5">
              <Label>Dolly</Label>
              <Combobox options={carOpts} value={dolly} onChange={setDolly}
                placeholder="Opcional" loading={carretas.isLoading} />
            </div>
          </div>
          <p className="text-meta text-muted-foreground">
            1ª Carreta e Dolly são opcionais, preencha conforme a composição (ANTT).
          </p>
          <div className="space-y-1.5">
            <Label>Subcontratada *</Label>
            <Combobox options={subOpts} value={subcontratada} onChange={setSubcontratada}
              placeholder="Pré-preenchida pelo cavalo" loading={subcontratadas.isLoading} />
            <p className="text-meta text-muted-foreground">Por padrão usa a subcontratada do cavalo.</p>
          </div>
          <div className="flex justify-end gap-2">
            <Button variant="outline" size="sm" onClick={() => setEditing(false)} disabled={saving}>Descartar</Button>
            <Button size="sm" onClick={submit} disabled={saving}>
              {saving && <Spinner className="h-3.5 w-3.5" />}
              Salvar
            </Button>
          </div>
        </div>
      )}
    </CardShell>
  )
}

function todayISO(): string {
  const d = new Date()
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`
}
function addDaysISO(iso: string, days: number): string {
  const [y, m, d] = iso.split('-').map(Number)
  const dt = new Date(y, m - 1, d)
  dt.setDate(dt.getDate() + days)
  return `${dt.getFullYear()}-${String(dt.getMonth() + 1).padStart(2, '0')}-${String(dt.getDate()).padStart(2, '0')}`
}
function formatDateBR(iso: string): string {
  const [y, m, d] = iso.split('-')
  return `${d}/${m}/${y}`
}

function DestinoMaterialCard({ solicitacao, editable, onSave }: CardProps) {
  const [editing, setEditing] = React.useState(false)
  const [cliente, setCliente] = React.useState<string | null>(solicitacao.cliente_id)
  const [material, setMaterial] = React.useState<string>(solicitacao.material_id ?? '')
  const [subtipo, setSubtipo] = React.useState<MaterialSubtipo | null>(solicitacao.material_subtipo)
  const [localCarreg, setLocalCarreg] = React.useState<string>(solicitacao.local_carregamento ?? '')
  const [valIni, setValIni] = React.useState<string>(solicitacao.validade_inicio ?? todayISO())
  const [valFim, setValFim] = React.useState<string>(
    solicitacao.validade_fim ?? addDaysISO(solicitacao.validade_inicio ?? todayISO(), 1),
  )
  const [saving, setSaving] = React.useState(false)

  // Idem: em leitura o card usa o JOIN da solicitação; as listas só servem aos
  // seletores do modo de edição.
  const clientes = useCrudOptions<ClienteOpt>({ table: 'clientes', selectColumns: 'id, razao_social', orderBy: 'razao_social', enabled: editing })
  const materiais = useCrudOptions<MaterialOpt>({ table: 'materiais', selectColumns: 'id, nome, filial, origem_padrao', orderBy: 'nome', enabled: editing })

  const [lastDestinoSync, setLastDestinoSync] = React.useState({ solicitacao, editing })
  if (lastDestinoSync.solicitacao !== solicitacao || lastDestinoSync.editing !== editing) {
    setLastDestinoSync({ solicitacao, editing })
    if (!editing) {
      setCliente(solicitacao.cliente_id)
      setMaterial(solicitacao.material_id ?? '')
      setSubtipo(solicitacao.material_subtipo)
      setLocalCarreg(solicitacao.local_carregamento ?? '')
      setValIni(solicitacao.validade_inicio ?? todayISO())
      setValFim(
        solicitacao.validade_fim ?? addDaysISO(solicitacao.validade_inicio ?? todayISO(), 1),
      )
    }
  }

  const cliOpts: ComboboxOption[] = (clientes.data ?? []).map((c) => ({ value: c.id, label: c.razao_social }))
  const isRetorno = solicitacao.tipo === 'retorno'
  // Parceiros (e o fluxo interno) só carregam minério — não faz sentido escolher
  // o material. Ele é sempre "MINÉRIO" e o atendente só define o tipo (subtipo).
  const materialMinerio = React.useMemo(
    () => (materiais.data ?? []).find((m) => isMineralMaterial(m.nome)) ?? null,
    [materiais.data],
  )
  const exigeSubtipo = !isRetorno

  if (editing && !exigeSubtipo && subtipo) {
    setSubtipo(null)
  }

  const datasInvalidas = !valIni || !valFim || valFim < valIni

  const submit = async () => {
    if (datasInvalidas) return
    if (!isRetorno && !subtipo) {
      toast.error('Selecione o tipo de minério.')
      return
    }
    // Retorno: material é escolhido manualmente na lista. Minério: preserva o
    // material já definido e, quando vazio (solicitações de parceiro), resolve
    // para "MINÉRIO" automaticamente.
    const materialId = isRetorno
      ? (material || null)
      : (solicitacao.material_id ?? materialMinerio?.id ?? null)
    if (isRetorno && !materialId) {
      toast.error('Selecione o material da carga de retorno.')
      return
    }
    if (!isRetorno && !materialId) {
      toast.error('Material "MINÉRIO" não encontrado no cadastro. Cadastre o material antes de continuar.')
      return
    }
    setSaving(true)
    try {
      await onSave({
        cliente_id: cliente,
        material_id: materialId,
        material_subtipo: exigeSubtipo ? subtipo : null,
        local_carregamento: localCarreg || null,
        validade_inicio: valIni,
        validade_fim: valFim,
      })
      setEditing(false)
    } finally { setSaving(false) }
  }

  const materialDisplay = solicitacao.material?.nome
    ? solicitacao.material_subtipo
      ? `${solicitacao.material.nome} - ${solicitacao.material_subtipo}`
      : solicitacao.material.nome
    : null

  const validadeDisplay =
    solicitacao.validade_inicio && solicitacao.validade_fim
      ? `${formatDateBR(solicitacao.validade_inicio)} a ${formatDateBR(solicitacao.validade_fim)}`
      : null

  return (
    <CardShell title="Destino e material" editable={editable} isEditing={editing} onEdit={() => setEditing(true)} onCancel={() => setEditing(false)} saving={saving}>
      {!editing ? (
        <dl className="grid grid-cols-2 gap-x-4 gap-y-3 text-body">
          <Field label="Cliente" value={solicitacao.cliente?.razao_social} />
          {solicitacao.origem === 'parceiro' && !solicitacao.material_id ? (
            <div>
              <dt className="text-meta text-muted-foreground">Material</dt>
              <dd className="font-medium text-warning">Material a definir</dd>
            </div>
          ) : (
            <Field label="Material" value={materialDisplay} />
          )}
          <Field label="Local de carregamento" value={solicitacao.local_carregamento ?? solicitacao.material?.origem_padrao ?? null} />
          <Field label="Validade da OC" value={validadeDisplay} />
        </dl>
      ) : (
        <div className="space-y-3">
          <div className="space-y-1.5">
            <Label>Cliente</Label>
            <Combobox options={cliOpts} value={cliente} onChange={setCliente}
              placeholder="Selecionar cliente" loading={clientes.isLoading}
              disabled={isRetorno} />
            {isRetorno && (
              <p className="text-meta text-muted-foreground">
                Definido pela carga de retorno, não pode ser alterado aqui.
              </p>
            )}
          </div>
          {isRetorno ? (
            <div className="space-y-1.5">
              <Label>Material *</Label>
              <Select value={material || undefined} onValueChange={setMaterial}>
                <SelectTrigger><SelectValue placeholder="Selecionar material" /></SelectTrigger>
                <SelectContent>
                  {(materiais.data ?? []).map((m) => (
                    <SelectItem key={m.id} value={m.id}>{m.nome} <span className="text-muted-foreground">· {m.filial}</span></SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
          ) : exigeSubtipo && (
            <div className="space-y-1.5">
              <Label>Tipo de minério *</Label>
              <Select value={subtipo ?? undefined} onValueChange={(v) => setSubtipo(v as MaterialSubtipo)}>
                <SelectTrigger><SelectValue placeholder="SINTER · HEMATITA · LUMP" /></SelectTrigger>
                <SelectContent>
                  {SUBTIPOS.map((s) => <SelectItem key={s} value={s}>{s}</SelectItem>)}
                </SelectContent>
              </Select>
              {!materialMinerio && !solicitacao.material_id && (
                <p className="text-meta text-warning">
                  Nenhum material "MINÉRIO" cadastrado. Verifique o cadastro de materiais.
                </p>
              )}
            </div>
          )}
          <div className="space-y-1.5">
            <Label>Local de carregamento</Label>
            <Select
              value={localCarreg || undefined}
              onValueChange={setLocalCarreg}
              disabled={isRetorno}
            >
              <SelectTrigger>
                <SelectValue placeholder={isRetorno ? '—' : 'Selecionar local'} />
              </SelectTrigger>
              <SelectContent>
                {LOCAIS_CARREGAMENTO.map((l) => <SelectItem key={l} value={l}>{l}</SelectItem>)}
              </SelectContent>
            </Select>
            {isRetorno && (
              <p className="text-meta text-muted-foreground">
                Definido pela carga de retorno, não pode ser alterado aqui.
              </p>
            )}
          </div>
          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1.5">
              <Label htmlFor="d-val-ini">Validade início</Label>
              <Input
                id="d-val-ini"
                type="date"
                value={valIni}
                onChange={(e) => {
                  const v = e.target.value
                  setValIni(v)
                  if (v && valFim && valFim < v) setValFim(addDaysISO(v, 1))
                }}
              />
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="d-val-fim">Validade fim</Label>
              <Input
                id="d-val-fim"
                type="date"
                value={valFim}
                min={valIni}
                onChange={(e) => setValFim(e.target.value)}
              />
            </div>
          </div>
          {datasInvalidas && (
            <p className="text-meta text-destructive">Validade fim deve ser igual ou posterior ao início.</p>
          )}
          <div className="flex justify-end gap-2">
            <Button variant="outline" size="sm" onClick={() => setEditing(false)} disabled={saving}>Descartar</Button>
            {/* Espera a lista de materiais: numa solicitação de parceiro sem
                material, o submit resolve "MINÉRIO" a partir dela. Como a busca
                só começa ao entrar em edição, salvar antes de carregar cairia no
                erro "Material MINÉRIO não encontrado" sem ser verdade. */}
            <Button size="sm" onClick={submit} disabled={saving || datasInvalidas || materiais.isLoading}>
              {saving && <Spinner className="h-3.5 w-3.5" />}
              Salvar
            </Button>
          </div>
        </div>
      )}
    </CardShell>
  )
}

function InstrucaoPdfCard({ solicitacao }: { solicitacao: CardProps['solicitacao'] }) {
  const dispensa = solicitacao.material?.requer_instrucao === false
  const instrucaoValor = solicitacao.numero_instrucao ?? (dispensa ? 'Não exigido' : null)
  return (
    <CardShell title="Instrução e PDF" editable={false} isEditing={false} onEdit={() => {}} onCancel={() => {}}>
      <dl className="grid grid-cols-2 gap-x-4 gap-y-3 text-body">
        <Field label="Nº Instrução" value={instrucaoValor} />
        <div>
          <dt className="text-meta text-muted-foreground">PDF</dt>
          <dd>
            {solicitacao.pdf_url ? (
              <AbrirPdfLink stored={solicitacao.pdf_url} />
            ) : (
              <span className="text-muted-foreground">—</span>
            )}
          </dd>
        </div>
      </dl>
    </CardShell>
  )
}

/** Abre o PDF da OC gerando uma signed URL na hora (bucket privado, 0026). */
function AbrirPdfLink({ stored }: { stored: string }) {
  const [loading, setLoading] = React.useState(false)
  const abrir = async () => {
    setLoading(true)
    try {
      const url = await getOcPdfSignedUrl(stored)
      window.open(url, '_blank', 'noopener,noreferrer')
    } catch {
      toast.error('Não foi possível abrir o PDF')
    } finally {
      setLoading(false)
    }
  }
  return (
    <button
      type="button"
      onClick={abrir}
      disabled={loading}
      className="text-primary-strong hover:underline disabled:text-tertiary"
    >
      {loading ? 'Abrindo…' : 'Abrir PDF'}
    </button>
  )
}

function InstrucaoForm({ initial, onCancel, onSave }: { initial: string; onCancel: () => void; onSave: (numero: string) => Promise<void> }) {
  const [valor, setValor] = React.useState(initial)
  const [saving, setSaving] = React.useState(false)
  return (
    <section className="rounded-lg border border-warning-border bg-warning-subtle p-4">
      <h2 className="mb-2 text-body-lg font-medium text-foreground">Informar número de instrução</h2>
      <p className="mb-3 text-body-sm text-muted-foreground">
        Informe o número da instrução emitida no ERP. Ao salvar, o status muda para "Instrução emitida".
      </p>
      <div className="flex flex-wrap items-end gap-3">
        <div className="flex-1 min-w-[200px] space-y-1.5">
          <Label htmlFor="instr">Nº Instrução</Label>
          <Input id="instr" autoFocus value={valor} onChange={(e) => setValor(e.target.value)} />
        </div>
        <div className="flex items-center gap-2">
          <Button variant="outline" size="sm" onClick={onCancel} disabled={saving}>Descartar</Button>
          <Button
            size="sm"
            disabled={saving || valor.trim().length === 0}
            onClick={async () => { setSaving(true); try { await onSave(valor.trim()) } finally { setSaving(false) } }}
          >
            {saving && <Spinner className="h-3.5 w-3.5" />}
            Salvar instrução
          </Button>
        </div>
      </div>
    </section>
  )
}

function PamcardNumeroDialog({
  open,
  onOpenChange,
  title,
  description,
  initialNumero,
  onConfirm,
}: {
  open: boolean
  onOpenChange: (o: boolean) => void
  title: string
  description: string
  initialNumero: string
  onConfirm: (numero: string) => Promise<void>
}) {
  // `key={initialNumero}` quando aberto remonta o form e o useState abaixo
  // captura o novo valor inicial — evita useEffect+setState (regra do
  // React Compiler) e preserva animação de fechamento.
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent>
        {open && (
          <PamcardNumeroForm
            key={initialNumero}
            title={title}
            description={description}
            initialNumero={initialNumero}
            onCancel={() => onOpenChange(false)}
            onConfirm={async (n) => {
              await onConfirm(n)
              onOpenChange(false)
            }}
          />
        )}
      </DialogContent>
    </Dialog>
  )
}

function PamcardNumeroForm({
  title,
  description,
  initialNumero,
  onCancel,
  onConfirm,
}: {
  title: string
  description: string
  initialNumero: string
  onCancel: () => void
  onConfirm: (numero: string) => Promise<void>
}) {
  const [numero, setNumero] = React.useState(initialNumero)
  const [erro, setErro] = React.useState<string | null>(null)
  const [saving, setSaving] = React.useState(false)

  const validar = (v: string): string | null => {
    if (!/^[0-9]+$/.test(v)) return 'O Pamcard deve conter apenas números'
    if (v.length < 10) return 'O Pamcard deve ter no mínimo 10 dígitos'
    if (v.length > 16) return 'O Pamcard deve ter no máximo 16 dígitos'
    return null
  }

  const submit = async () => {
    const e = validar(numero)
    if (e) {
      setErro(e)
      return
    }
    setSaving(true)
    try {
      await onConfirm(numero)
    } finally {
      setSaving(false)
    }
  }

  return (
    <>
      <DialogHeader>
        <DialogTitle>{title}</DialogTitle>
        <DialogDescription>{description}</DialogDescription>
      </DialogHeader>
      <DialogBody className="space-y-1.5">
        <Label htmlFor="pamcard-dlg">Número do cartão *</Label>
        <Input
          id="pamcard-dlg"
          autoFocus
          value={numero}
          onChange={(e) => {
            setNumero(e.target.value.replace(/\D/g, '').slice(0, 16))
            setErro(null)
          }}
          onBlur={() => setErro(validar(numero))}
          inputMode="numeric"
          pattern="[0-9]*"
          maxLength={16}
          placeholder="Ex: 441781209999"
        />
        {erro && <p className="text-meta text-destructive">{erro}</p>}
      </DialogBody>
      <DialogFooter>
        <div className="flex items-center gap-2">
          <Button variant="outline" onClick={onCancel} disabled={saving}>
            Cancelar
          </Button>
          <Button onClick={submit} disabled={saving}>
            {saving && <Spinner />}
            Confirmar
          </Button>
        </div>
      </DialogFooter>
    </>
  )
}

type PamcardStatus = 'tem_cartao' | 'nao_tem_cartao' | 'nao_necessario'

// Edição completa do Pamcard: permite corrigir a OPÇÃO escolhida na criação
// (tem cartão / não tem / não necessário) e o número. É uma ferramenta de
// correção do dado original — diferente do botão "Cartão providenciado", que
// registra a ação da equipe com rastreabilidade (providenciado_por/em).
function PamcardEditarDialog({
  open,
  onOpenChange,
  solicitacao,
  onConfirm,
}: {
  open: boolean
  onOpenChange: (o: boolean) => void
  solicitacao: CardProps['solicitacao']
  onConfirm: (values: Partial<Tables<'solicitacoes'>>) => Promise<void>
}) {
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent>
        {open && (
          <PamcardEditarForm
            key={`${solicitacao.pamcard_status}:${solicitacao.pamcard_numero ?? ''}`}
            initialStatus={solicitacao.pamcard_status as PamcardStatus}
            initialNumero={solicitacao.pamcard_numero ?? ''}
            onCancel={() => onOpenChange(false)}
            onConfirm={async (values) => {
              await onConfirm(values)
              onOpenChange(false)
            }}
          />
        )}
      </DialogContent>
    </Dialog>
  )
}

function PamcardEditarForm({
  initialStatus,
  initialNumero,
  onCancel,
  onConfirm,
}: {
  initialStatus: PamcardStatus
  initialNumero: string
  onCancel: () => void
  onConfirm: (values: Partial<Tables<'solicitacoes'>>) => Promise<void>
}) {
  const [status, setStatus] = React.useState<PamcardStatus>(initialStatus)
  const [numero, setNumero] = React.useState(initialNumero)
  const [erro, setErro] = React.useState<string | null>(null)
  const [saving, setSaving] = React.useState(false)

  const validar = (v: string): string | null => {
    if (!/^[0-9]+$/.test(v)) return 'O Pamcard deve conter apenas números'
    if (v.length < 10) return 'O Pamcard deve ter no mínimo 10 dígitos'
    if (v.length > 16) return 'O Pamcard deve ter no máximo 16 dígitos'
    return null
  }

  const submit = async () => {
    if (status === 'tem_cartao') {
      const e = validar(numero)
      if (e) {
        setErro(e)
        return
      }
    }
    setSaving(true)
    try {
      // Coerência com a constraint do banco: número só com 'tem_cartao';
      // nos outros casos o número deve ser NULL. Ao deixar de ser 'tem_cartao'
      // também limpamos a rastreabilidade de providência — senão sobraria um
      // carimbo providenciado_por/em sem cartão, e o índice de pendência
      // (que exige providenciado_em IS NULL) não voltaria a contar a solicitação.
      await onConfirm(
        status === 'tem_cartao'
          ? { pamcard_status: 'tem_cartao', pamcard_numero: numero }
          : {
              pamcard_status: status,
              pamcard_numero: null,
              pamcard_providenciado_por: null,
              pamcard_providenciado_em: null,
            },
      )
    } finally {
      setSaving(false)
    }
  }

  return (
    <>
      <DialogHeader>
        <DialogTitle>Editar Pamcard</DialogTitle>
        <DialogDescription>
          Corrija a opção de pagamento ou o número do cartão desta solicitação.
        </DialogDescription>
      </DialogHeader>
      <DialogBody className="space-y-4">
        <div className="space-y-1.5">
          <Label>Cartão *</Label>
          <RadioGroup
            value={status}
            onValueChange={(v) => {
              setStatus(v as PamcardStatus)
              setErro(null)
            }}
            className="flex flex-col gap-2 pt-1"
          >
            <label className="flex items-center gap-2 text-body">
              <RadioGroupItem value="tem_cartao" />
              Tem cartão
            </label>
            <label className="flex items-center gap-2 text-body">
              <RadioGroupItem value="nao_tem_cartao" />
              Não tem cartão (solicitar)
            </label>
            <label className="flex items-center gap-2 text-body">
              <RadioGroupItem value="nao_necessario" />
              Não necessário (pagamento por outro meio)
            </label>
          </RadioGroup>
        </div>
        {status === 'tem_cartao' && (
          <div className="space-y-1.5">
            <Label htmlFor="pamcard-editar">Número do cartão *</Label>
            <Input
              id="pamcard-editar"
              autoFocus
              value={numero}
              onChange={(e) => {
                setNumero(e.target.value.replace(/\D/g, '').slice(0, 16))
                setErro(null)
              }}
              onBlur={() => setErro(validar(numero))}
              inputMode="numeric"
              pattern="[0-9]*"
              maxLength={16}
              placeholder="Ex: 441781209999"
            />
            {erro && <p className="text-meta text-destructive">{erro}</p>}
          </div>
        )}
      </DialogBody>
      <DialogFooter>
        <div className="flex items-center gap-2">
          <Button variant="outline" onClick={onCancel} disabled={saving}>
            Cancelar
          </Button>
          <Button onClick={submit} disabled={saving}>
            {saving && <Spinner />}
            Salvar
          </Button>
        </div>
      </DialogFooter>
    </>
  )
}

function PamcardCard({ solicitacao, editable, onSave }: CardProps) {
  const { profile } = useAuth()
  const temCartao = solicitacao.pamcard_status === 'tem_cartao'
  const naoNecessario = solicitacao.pamcard_status === 'nao_necessario'
  const providenciado = !!solicitacao.pamcard_providenciado_em
  const podeAlterar = editable && solicitacao.status !== 'cancelada'
  const [editarOpen, setEditarOpen] = React.useState(false)
  const [providenciarOpen, setProvidenciarOpen] = React.useState(false)

  const providenciadoPor = useQuery({
    enabled: !!solicitacao.pamcard_providenciado_por,
    queryKey: ['perfil-nome', solicitacao.pamcard_providenciado_por],
    queryFn: async () => {
      const { data, error } = await supabase
        .from('perfis_usuarios')
        .select('nome_completo')
        .eq('user_id', solicitacao.pamcard_providenciado_por!)
        .maybeSingle()
      if (error) throw error
      return (data as Pick<Tables<'perfis_usuarios'>, 'nome_completo'> | null)?.nome_completo ?? null
    },
  })

  return (
    <section className="rounded-lg border bg-card">
      <header className="flex items-center justify-between border-b px-4 py-2">
        <div className="flex items-center gap-2">
          <CreditCard className="h-4 w-4 text-muted-foreground" />
          <h2 className="text-body-lg font-medium text-foreground">Pamcard</h2>
        </div>
        {podeAlterar && (
          <Button variant="ghost" size="sm" onClick={() => setEditarOpen(true)} aria-label="Editar Pamcard">
            <Pencil className="h-4 w-4" />
          </Button>
        )}
      </header>
      <div className="p-4">
        {temCartao && !providenciado && (
          <dl className="grid grid-cols-2 gap-x-4 gap-y-3 text-body">
            <div>
              <dt className="text-meta text-muted-foreground">Status</dt>
              <dd className="font-medium text-success">Informado pelo solicitante</dd>
            </div>
            <div>
              <dt className="text-meta text-muted-foreground">Número</dt>
              <dd className="text-foreground">{formatarPamcardParaExibicao(solicitacao.pamcard_numero) || '—'}</dd>
            </div>
          </dl>
        )}

        {naoNecessario && (
          <div>
            <dt className="text-meta text-muted-foreground">Status</dt>
            <dd className="font-medium text-muted-foreground">
              Não necessário, pagamento por outro meio
            </dd>
          </div>
        )}

        {!temCartao && !naoNecessario && !providenciado && (
          <div className="space-y-3">
            <div className="rounded-md border border-warning-border bg-warning-subtle px-3 py-2 text-body-sm text-warning">
              Aguardando providência da equipe interna.
            </div>
            {podeAlterar && (
              <Button className="w-full" onClick={() => setProvidenciarOpen(true)}>
                Cartão providenciado
              </Button>
            )}
          </div>
        )}

        {temCartao && providenciado && (
          <dl className="grid grid-cols-2 gap-x-4 gap-y-3 text-body">
            <div>
              <dt className="text-meta text-muted-foreground">Status</dt>
              <dd className="font-medium text-info">Providenciado pela equipe</dd>
            </div>
            <div>
              <dt className="text-meta text-muted-foreground">Número</dt>
              <dd className="text-foreground">{formatarPamcardParaExibicao(solicitacao.pamcard_numero) || '—'}</dd>
            </div>
            <div className="col-span-2">
              <dt className="text-meta text-muted-foreground">Providenciado por</dt>
              <dd className="text-foreground">
                {providenciadoPor.data ?? '—'}
                {solicitacao.pamcard_providenciado_em && (
                  <span className="text-muted-foreground">
                    {' · '}
                    {format(new Date(solicitacao.pamcard_providenciado_em), "dd/MM/yyyy 'às' HH:mm", { locale: ptBR })}
                  </span>
                )}
              </dd>
            </div>
          </dl>
        )}
      </div>

      <PamcardEditarDialog
        open={editarOpen}
        onOpenChange={setEditarOpen}
        solicitacao={solicitacao}
        onConfirm={async (values) => {
          await onSave(values)
          toast.success('Pamcard atualizado')
        }}
      />
      <PamcardNumeroDialog
        open={providenciarOpen}
        onOpenChange={setProvidenciarOpen}
        title="Registrar cartão providenciado"
        description="Informe o número do cartão Pamcard providenciado para esta solicitação."
        initialNumero=""
        onConfirm={async (numero) => {
          await onSave({
            pamcard_status: 'tem_cartao',
            pamcard_numero: numero,
            pamcard_providenciado_por: profile?.user_id ?? null,
            pamcard_providenciado_em: new Date().toISOString(),
          })
          toast.success('Cartão registrado.')
        }}
      />
    </section>
  )
}

function ObservacoesCard({ solicitacao, editable, onSave }: CardProps) {
  const [editing, setEditing] = React.useState(false)
  const [valor, setValor] = React.useState(solicitacao.observacoes ?? '')
  const [saving, setSaving] = React.useState(false)

  const [lastObsSync, setLastObsSync] = React.useState({ solicitacao, editing })
  if (lastObsSync.solicitacao !== solicitacao || lastObsSync.editing !== editing) {
    setLastObsSync({ solicitacao, editing })
    if (!editing) setValor(solicitacao.observacoes ?? '')
  }

  return (
    <CardShell title="Observações" editable={editable} isEditing={editing} onEdit={() => setEditing(true)} onCancel={() => setEditing(false)} saving={saving}>
      {!editing ? (
        <p className="whitespace-pre-wrap text-body text-foreground">
          {solicitacao.observacoes ?? <span className="text-muted-foreground">Sem observações.</span>}
        </p>
      ) : (
        <div className="space-y-3">
          <Textarea rows={4} value={valor} onChange={(e) => setValor(e.target.value)} />
          <div className="flex justify-end gap-2">
            <Button variant="outline" size="sm" onClick={() => setEditing(false)} disabled={saving}>Descartar</Button>
            <Button
              size="sm"
              disabled={saving}
              onClick={async () => {
                setSaving(true)
                try {
                  await onSave({ observacoes: valor || null })
                  setEditing(false)
                } finally { setSaving(false) }
              }}
            >
              {saving && <Spinner className="h-3.5 w-3.5" />}
              Salvar
            </Button>
          </div>
        </div>
      )}
    </CardShell>
  )
}

function TimelineCard({ solicitacao }: { solicitacao: CardProps['solicitacao'] }) {
  // Cada marco concluído vira um nó do stepper, colorido pela cor de status do
  // evento (progressão cinza→laranja→verde de DESIGN.md, mesma fonte dos badges).
  const items: { when: string | null; label: string; status: SolicitacaoStatus }[] = [
    { when: solicitacao.created_at, label: 'Solicitação recebida', status: 'recebida' },
  ]
  if (solicitacao.numero_instrucao) items.push({ when: solicitacao.updated_at, label: `Instrução ${solicitacao.numero_instrucao}`, status: 'instrucao_emitida' })
  if (solicitacao.pdf_url) items.push({ when: solicitacao.updated_at, label: 'OC gerada (PDF)', status: 'oc_gerada' })
  if (solicitacao.enviada_em) items.push({ when: solicitacao.enviada_em, label: 'OC enviada', status: 'oc_enviada' })
  if (solicitacao.finalizada_em) items.push({ when: solicitacao.finalizada_em, label: 'Finalizada', status: 'finalizada' })
  if (solicitacao.status === 'cancelada') items.push({ when: solicitacao.updated_at, label: 'Cancelada', status: 'cancelada' })

  return (
    <section className="rounded-lg border bg-card">
      <header className="flex items-center justify-between border-b px-4 py-2">
        <h2 className="text-body-lg font-medium text-foreground">Linha do tempo</h2>
      </header>
      <ol className="space-y-0 p-4">
        {items.map((it, i) => {
          const last = i === items.length - 1
          return (
            <li key={i} className="flex gap-3">
              <div className="flex flex-col items-center">
                <span
                  className={cn(
                    'flex h-6 w-6 shrink-0 items-center justify-center rounded-full',
                    STATUS_CLASSES[it.status],
                  )}
                >
                  {it.status === 'cancelada' ? <X className="h-3.5 w-3.5" aria-hidden /> : <Check className="h-3.5 w-3.5" aria-hidden />}
                </span>
                {!last && <span className="w-px flex-1 bg-border" />}
              </div>
              <div className={cn('pb-4', last && 'pb-0')}>
                {/* O nó atual se destaca pelo peso do rótulo, sem brilho (DESIGN.md §7 emendado). */}
                <p className={cn('text-body text-foreground', last ? 'font-semibold' : 'font-medium')}>{it.label}</p>
                <p className="text-body-sm text-muted-foreground">
                  {it.when ? format(new Date(it.when), "dd/MM/yyyy 'às' HH:mm", { locale: ptBR }) : '—'}
                </p>
              </div>
            </li>
          )
        })}
      </ol>
    </section>
  )
}

// Diálogo para devolver a solicitação ao parceiro com um motivo. Cria uma
// pendência aberta (migration 0035) que o parceiro vê e resolve no portal.
function DevolverParceiroDialog({
  open, onOpenChange, numero, saving, onConfirm,
}: {
  open: boolean
  onOpenChange: (o: boolean) => void
  numero: string
  saving: boolean
  onConfirm: (motivo: string) => Promise<void>
}) {
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent>
        {open && (
          <DevolverParceiroForm
            numero={numero}
            saving={saving}
            onCancel={() => onOpenChange(false)}
            onConfirm={onConfirm}
          />
        )}
      </DialogContent>
    </Dialog>
  )
}

function DevolverParceiroForm({
  numero, saving, onCancel, onConfirm,
}: {
  numero: string
  saving: boolean
  onCancel: () => void
  onConfirm: (motivo: string) => Promise<void>
}) {
  const [motivo, setMotivo] = React.useState('')
  return (
    <>
      <DialogHeader>
        <DialogTitle>Devolver {numero} ao parceiro</DialogTitle>
        <DialogDescription>
          Descreva a pendência que impede a finalização. O parceiro recebe um
          aviso no portal e responde quando resolver; a equipe recebe o retorno.
        </DialogDescription>
      </DialogHeader>
      <DialogBody className="space-y-1.5">
        <Label htmlFor="devolver-motivo">Motivo da pendência *</Label>
        <Textarea
          id="devolver-motivo"
          autoFocus
          rows={4}
          value={motivo}
          onChange={(e) => setMotivo(e.target.value)}
          placeholder="Ex.: CRLV do cavalo está vencido. Envie o documento atualizado nos anexos."
        />
      </DialogBody>
      <DialogFooter>
        <div className="flex items-center gap-2">
          <Button variant="outline" onClick={onCancel} disabled={saving}>Cancelar</Button>
          <Button
            onClick={() => onConfirm(motivo.trim())}
            disabled={saving || motivo.trim().length === 0}
          >
            {saving && <Spinner />}
            <Undo2 className="h-4 w-4" />
            Devolver ao parceiro
          </Button>
        </div>
      </DialogFooter>
    </>
  )
}

// Diálogo para marcar uma pendência interna (solicitação sem parceiro). Cria uma
// pendência aberta (migration 0035/0046, parceiro_id NULL) que a própria equipe
// resolve — sinaliza o card em vermelho até ser resolvida.
function MarcarPendenciaDialog({
  open, onOpenChange, numero, saving, onConfirm,
}: {
  open: boolean
  onOpenChange: (v: boolean) => void
  numero: string
  saving: boolean
  onConfirm: (motivo: string) => Promise<void>
}) {
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent>
        {open && (
          <MarcarPendenciaForm
            numero={numero}
            saving={saving}
            onCancel={() => onOpenChange(false)}
            onConfirm={onConfirm}
          />
        )}
      </DialogContent>
    </Dialog>
  )
}

function MarcarPendenciaForm({
  numero, saving, onCancel, onConfirm,
}: {
  numero: string
  saving: boolean
  onCancel: () => void
  onConfirm: (motivo: string) => Promise<void>
}) {
  const [motivo, setMotivo] = React.useState('')
  return (
    <>
      <DialogHeader>
        <DialogTitle>Marcar pendência em {numero}</DialogTitle>
        <DialogDescription>
          Descreva o que está pendente nesta solicitação. Ela fica sinalizada em
          vermelho na lista até alguém da equipe resolver.
        </DialogDescription>
      </DialogHeader>
      <DialogBody className="space-y-1.5">
        <Label htmlFor="pendencia-motivo">Motivo da pendência *</Label>
        <Textarea
          id="pendencia-motivo"
          autoFocus
          rows={4}
          value={motivo}
          onChange={(e) => setMotivo(e.target.value)}
          placeholder="Ex.: aguardando confirmação do cliente sobre o local de carregamento."
        />
      </DialogBody>
      <DialogFooter>
        <div className="flex items-center gap-2">
          <Button variant="outline" onClick={onCancel} disabled={saving}>Cancelar</Button>
          <Button
            onClick={() => onConfirm(motivo.trim())}
            disabled={saving || motivo.trim().length === 0}
            variant="destructive"
          >
            {saving && <Spinner />}
            <AlertCircle className="h-4 w-4" />
            Marcar pendência
          </Button>
        </div>
      </DialogFooter>
    </>
  )
}

// Histórico de pendências da solicitação: o que foi devolvido, o status e a
// resposta do parceiro quando resolvida.
function PendenciasCard({ pendencias, isParceiro }: { pendencias: Pendencia[]; isParceiro: boolean }) {
  const marcarVista = useMarcarPendenciaVista()
  return (
    <section className="rounded-lg border bg-card">
      <header className="flex items-center justify-between border-b px-4 py-2">
        <h2 className="text-body-lg font-medium text-foreground">
          {isParceiro ? 'Pendências com o parceiro' : 'Pendências internas'}
        </h2>
      </header>
      <ul className="divide-y">
        {pendencias.map((p) => {
          const aberta = p.status === 'aberta'
          // parceiro_id nulo = pendência interna (a própria equipe abre/resolve).
          const dePendenciaParceiro = p.parceiro_id != null
          const respondidaNaoVista = !aberta && !p.vista_equipe_em
          return (
            <li
              key={p.id}
              className={cn(
                'space-y-1.5 px-4 py-3',
                respondidaNaoVista && 'bg-success-subtle',
              )}
            >
              <div className="flex items-center gap-2">
                <span
                  className={cn(
                    'inline-flex items-center gap-1 rounded-[2px] px-1.5 py-0.5 text-meta font-medium',
                    aberta
                      ? 'bg-warning-subtle text-warning'
                      : 'bg-success-subtle text-success',
                  )}
                >
                  {aberta ? <Undo2 className="h-3 w-3" /> : <CheckCircle2 className="h-3 w-3" />}
                  {aberta ? (dePendenciaParceiro ? 'Aguardando parceiro' : 'Pendência aberta') : 'Resolvida'}
                </span>
                <span className="text-meta text-muted-foreground">
                  {format(new Date(p.created_at), "dd/MM 'às' HH:mm", { locale: ptBR })}
                </span>
              </div>
              <p className="text-body-sm text-foreground">
                <span className="text-muted-foreground">Motivo: </span>{p.motivo}
              </p>
              {p.resposta_parceiro && (
                <p className="rounded-md bg-muted px-2.5 py-1.5 text-body-sm text-foreground">
                  <span className="text-muted-foreground">Resposta do parceiro: </span>
                  {p.resposta_parceiro}
                </p>
              )}
              {!aberta && p.resolvida_em && (
                <p className="text-meta text-success">
                  Resolvida em {format(new Date(p.resolvida_em), "dd/MM 'às' HH:mm", { locale: ptBR })}
                </p>
              )}
              {respondidaNaoVista && (
                <Button
                  size="sm"
                  variant="outline"
                  className="mt-1 h-7 border-success-border text-success"
                  disabled={marcarVista.isPending}
                  onClick={() => marcarVista.mutate(p.id)}
                  title="Marca a resposta como vista, remove o aviso do card para toda a equipe"
                >
                  {marcarVista.isPending ? <Spinner className="h-3.5 w-3.5" /> : <CheckCircle2 className="h-3.5 w-3.5" />}
                  Marcar como visto
                </Button>
              )}
              {!aberta && p.vista_equipe_em && (
                <p className="text-meta text-muted-foreground">
                  Visto pela equipe em {format(new Date(p.vista_equipe_em), "dd/MM 'às' HH:mm", { locale: ptBR })}
                </p>
              )}
            </li>
          )
        })}
      </ul>
    </section>
  )
}

// Card de comunicação com o parceiro. Aparece no detalhe de solicitações de
// origem parceiro quando a OC já foi gerada — atalhos para avisar a
// transportadora parceira pelos contatos cadastrados em /cadastros/parceiros.
function AvisarParceiroCard({ solicitacao }: { solicitacao: CardProps['solicitacao'] }) {
  const parceiro = solicitacao.parceiro
  const fone = normalizeWhatsAppPhone(parceiro?.contato_principal_telefone)
  const email = parceiro?.contato_principal_email ?? null
  const mensagem = formatOCWhatsAppMessage(solicitacao)

  const abrirWhatsApp = () => {
    // Mesma aba do WhatsApp a cada envio (ver WhatsAppEnvioDialog.handleAbrir).
    window.open(buildWhatsAppLink(fone, mensagem), 'sislog_whatsapp')
  }
  const abrirEmail = () => {
    if (!email) return
    const assunto = `Ordem de Carregamento ${formatNumeroOC(solicitacao.numero_interno)}`
    window.location.href =
      `mailto:${email}?subject=${encodeURIComponent(assunto)}&body=${encodeURIComponent(mensagem)}`
  }

  return (
    <section className="rounded-lg border bg-card">
      <header className="border-b px-4 py-2">
        <h2 className="text-body-lg font-medium text-foreground">Avisar o parceiro</h2>
      </header>
      <div className="space-y-3 p-4">
        <p className="text-body-sm text-muted-foreground">
          A OC já foi gerada. Avise {parceiro?.razao_social ?? 'o parceiro'} de que a
          ordem está disponível.
        </p>
        <div className="flex flex-col gap-2">
          <Button
            variant="outline"
            size="sm"
            onClick={abrirWhatsApp}
            disabled={!fone}
            title={fone ? undefined : 'Parceiro sem telefone de contato cadastrado'}
          >
            <MessageCircle className="h-4 w-4" />
            Enviar WhatsApp ao parceiro
          </Button>
          <Button
            variant="outline"
            size="sm"
            onClick={abrirEmail}
            disabled={!email}
            title={email ? undefined : 'Parceiro sem e-mail de contato cadastrado'}
          >
            <Mail className="h-4 w-4" />
            Enviar e-mail ao parceiro
          </Button>
        </div>
      </div>
    </section>
  )
}

function Field({
  label,
  value,
  extra,
}: {
  label: string
  value: string | null | undefined
  extra?: string | null | undefined
}) {
  return (
    <div>
      <dt className="text-meta text-muted-foreground">{label}</dt>
      <dd className="text-foreground">
        {value ?? '—'}
        {value && extra ? (
          <span className="text-muted-foreground"> · {extra}</span>
        ) : null}
      </dd>
    </div>
  )
}
