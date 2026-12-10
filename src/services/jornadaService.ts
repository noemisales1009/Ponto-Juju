import { supabase } from '../../services/supabaseClient';
import { PontoJornada, PontoPedido, Shift } from '../../types';
import { formatDateBR, formatMinutes, formatTimeBR } from '../../utils/date';
import { formatBRL } from '../../utils/finance';
import { friendlyError } from '../../utils/errors';
import { obterPosicaoParaRegistro } from './pontoService';

/**
 * Plantão de 12h (7h às 19h), 18h (13h às 7h) ou 24h (7h às 7h): o médico bate só o início e o fim.
 * As regras (valor zero até o fim, desconto da saída antes da hora, prazo) ficam no banco:
 * sql/adicionar_plantao_12_24h.sql e sql/adicionar_plantao_18h.sql. Aqui só chamamos as funções
 * e montamos os textos.
 */

export type HorasPlantao = 12 | 18 | 24;

/** Turno em que cada plantão começa (é nele que o app pergunta) */
export const TURNO_INICIO: Record<HorasPlantao, Shift> = {
  12: 'Manhã',
  18: 'Tarde',
  24: 'Manhã',
};

/** Prazo para bater o fim pelo app, depois do fim previsto. Igual ao banco (encerrar_jornada). */
export const PRAZO_BATER_FIM_HORAS = 2;

/** Turnos que o plantão marca além da Manhã */
export const TURNOS_SEGUINTES: Record<HorasPlantao, Shift[]> = {
  12: ['Tarde'],
  18: ['Noite'],
  24: ['Tarde', 'Noite'],
};

/** Avisar o lembrete (em qualquer tela) de que um plantão foi aberto ou encerrado */
export const JORNADA_ATUALIZADA = 'jornada-atualizada';
export const avisarJornadaAtualizada = () => window.dispatchEvent(new Event(JORNADA_ATUALIZADA));

export type SituacaoJornada = 'andamento' | 'pendente' | 'encerrada';

export const situacaoJornada = (jornada: PontoJornada, agora = new Date()): SituacaoJornada => {
  if (jornada.fim_em) return 'encerrada';
  const limite = new Date(jornada.fim_previsto).getTime() + PRAZO_BATER_FIM_HORAS * 3600_000;
  return agora.getTime() > limite ? 'pendente' : 'andamento';
};

/** "Plantão de 24h de 09/12" */
export const nomeJornada = (jornada: Pick<PontoJornada, 'horas' | 'data_dia'>): string =>
  `Plantão de ${jornada.horas}h de ${formatDateBR(jornada.data_dia).slice(0, 5)}`;

/** "19:00" ou "07:00 de 10/12" quando o fim é no dia seguinte */
export const horarioFim = (jornada: Pick<PontoJornada, 'fim_previsto' | 'data_dia'>): string => {
  const fim = new Date(jornada.fim_previsto);
  const diaFim = fim.toLocaleDateString('pt-BR', { day: '2-digit', month: '2-digit', timeZone: 'America/Sao_Paulo' });
  const mesmoDia = diaFim === formatDateBR(jornada.data_dia).slice(0, 5);
  return mesmoDia ? formatTimeBR(jornada.fim_previsto) : `${formatTimeBR(jornada.fim_previsto)} de ${diaFim}`;
};

/** Início de cada turno no fuso do hospital (UTC-3, sem horário de verão) */
const inicioTurno = (dataDia: string, hora: number): number =>
  new Date(`${dataDia}T${String(hora).padStart(2, '0')}:00:00-03:00`).getTime();

/**
 * Texto da confirmação antes de bater o fim: o que acontece se sair agora.
 * Mesma conta do banco (fn_jornada_fechar), só para avisar; quem calcula o desconto é o banco.
 */
export const avisoSaida = (jornada: PontoJornada, agora = new Date()): string => {
  const fimPrevisto = new Date(jornada.fim_previsto).getTime();
  const faltam = Math.floor((fimPrevisto - agora.getTime()) / 60000);
  const hora = formatTimeBR(agora.toISOString());

  if (faltam <= 0) {
    return `Bater o fim do ${nomeJornada(jornada)} agora (${hora})?\n\nO plantão está completo: o valor entra inteiro no pagamento.`;
  }

  const turnos: { nome: Shift; inicio: number }[] = [
    { nome: 'Tarde', inicio: inicioTurno(jornada.data_dia, 13) },
    { nome: 'Noite', inicio: inicioTurno(jornada.data_dia, 19) },
  ];
  const saem = TURNOS_SEGUINTES[jornada.horas]
    .filter(turno => agora.getTime() <= (turnos.find(t => t.nome === turno)?.inicio ?? 0));

  return [
    `Ainda faltam ${formatMinutes(faltam)} para o fim do ${nomeJornada(jornada)} (${horarioFim(jornada)}).`,
    `Se bater o fim agora (${hora}), o valor terá desconto proporcional ao tempo que faltou.`,
    saem.length ? `${saem.join(' e ')} sai${saem.length > 1 ? 'em' : ''} do seu nome e a vaga fica livre para um colega.` : '',
    'Bater o fim agora mesmo assim?',
  ].filter(Boolean).join('\n\n');
};

type Resultado<T> = { sucesso: true; dados: T } | { sucesso: false; erro: string };

const tratar = <T>(data: unknown, error: { code?: string; message?: string } | null, contexto: string, padrao: string): Resultado<T> => {
  if (error) {
    console.error(`Erro ao ${contexto}:`, error);
    // Função ainda não criada no banco (SQL não rodado)
    if (error.code === 'PGRST202' || error.code === '42883') {
      return { sucesso: false, erro: 'Esta opção de plantão ainda não está liberada. Fale com a administração.' };
    }
    return { sucesso: false, erro: friendlyError(error, padrao) };
  }
  return { sucesso: true, dados: data as T };
};

/** Transforma o ponto da Manhã de hoje em plantão de 12h ou 24h */
export const abrirJornada = async (pontoId: number, horas: HorasPlantao): Promise<Resultado<PontoJornada>> => {
  const { data, error } = await supabase.rpc('abrir_jornada', { p_ponto_id: pontoId, p_horas: horas });
  return tratar<PontoJornada>(data, error, 'abrir plantão de 12h/24h', 'Não foi possível marcar o plantão. Tente novamente.');
};

/** Bate o fim do plantão agora. A posição só fica registrada (o GPS não é obrigatório). */
export const encerrarJornada = async (jornadaId: number): Promise<Resultado<PontoJornada>> => {
  const posicao = await obterPosicaoParaRegistro();
  const { data, error } = await supabase.rpc('encerrar_jornada', {
    p_jornada_id: jornadaId,
    p_latitude: posicao.localizacao?.latitude ?? null,
    p_longitude: posicao.localizacao?.longitude ?? null,
    p_precisao_metros: posicao.localizacao?.precisao_metros ?? null,
    p_sem_gps: posicao.motivoSemGps ?? null,
  });
  return tratar<PontoJornada>(data, error, 'bater o fim do plantão', 'Não foi possível bater o fim. Tente novamente.');
};

/** Plantão pendente: pede à administração o fim no horário em que saiu */
export const pedirFimEsquecido = async (jornadaId: number, horario: string, motivo: string): Promise<Resultado<PontoPedido>> => {
  const { data, error } = await supabase.rpc('pedir_fim_esquecido', {
    p_jornada_id: jornadaId,
    p_horario: horario,
    p_motivo: motivo,
  });
  return tratar<PontoPedido>(data, error, 'pedir fim esquecido', 'Não foi possível enviar. Tente novamente.');
};

/** Plantões de 12h/24h do médico ainda sem fim (a RLS já limita aos dele) */
export const buscarJornadasAbertas = async (userId: string | number): Promise<PontoJornada[]> => {
  const { data, error } = await supabase
    .from('ponto_jornada')
    .select('*')
    .eq('user_id', userId)
    .is('fim_em', null)
    .order('data_dia', { ascending: true });

  if (error) {
    // Tabela ainda não criada (SQL não rodado): sem aviso, o app segue normal
    if (error.code !== '42P01' && error.code !== 'PGRST205') console.error('Erro ao buscar plantões de 12h/24h:', error);
    return [];
  }
  return data || [];
};

/** Plantões de 12h/24h por id (o médico vê os dele; o admin vê todos) */
export const buscarJornadas = async (ids: number[]): Promise<PontoJornada[]> => {
  if (!ids.length) return [];
  const { data, error } = await supabase.from('ponto_jornada').select('*').in('id', ids);
  if (error) {
    console.error('Erro ao buscar plantões de 12h/24h:', error);
    return [];
  }
  return data || [];
};

/** Mensagem depois de bater o fim, com o desconto calculado pelo banco */
export const mensagemFimBatido = (jornada: PontoJornada): string => {
  const hora = jornada.fim_em ? formatTimeBR(jornada.fim_em) : '';
  const desconto = Number(jornada.desconto_saida) || 0;
  const minutos = jornada.minutos_antecipados ?? 0;
  if (minutos > 0) {
    return `⚠️ Fim batido às ${hora}, ${formatMinutes(minutos)} antes do fim do plantão.` +
      (desconto > 0 ? ` Desconto de ${formatBRL(desconto)}.` : '');
  }
  return `✅ Fim batido às ${hora}. ${nomeJornada(jornada)} encerrado: o valor entra no pagamento.`;
};
