import { supabase } from '../../services/supabaseClient';
import { PontoJornada, Shift } from '../../types';
import { formatDateBR, formatTimeBR } from '../../utils/date';
import { friendlyError } from '../../utils/errors';

/**
 * Plantão de 12h (7h às 19h), 18h (13h às 7h) ou 24h (7h às 7h): o médico só escolhe na entrada
 * e não bate a saída. O plantão fecha sozinho no horário previsto, com o valor inteiro
 * (regra de 10/12/2026, sql/plantao_sem_bater_fim.sql). As regras ficam no banco;
 * aqui só chamamos a função e montamos os textos.
 */

export type HorasPlantao = 12 | 18 | 24;

/** Turno em que cada plantão começa (é nele que o app pergunta) */
export const TURNO_INICIO: Record<HorasPlantao, Shift> = {
  12: 'Manhã',
  18: 'Tarde',
  24: 'Manhã',
};

/** Turnos que o plantão marca além do turno em que começa */
export const TURNOS_SEGUINTES: Record<HorasPlantao, Shift[]> = {
  12: ['Tarde'],
  18: ['Noite'],
  24: ['Tarde', 'Noite'],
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

/** Transforma o ponto da Manhã (12h/24h) ou da Tarde (18h) de hoje em plantão longo */
export const abrirJornada = async (pontoId: number, horas: HorasPlantao): Promise<Resultado<PontoJornada>> => {
  const { data, error } = await supabase.rpc('abrir_jornada', { p_ponto_id: pontoId, p_horas: horas });
  return tratar<PontoJornada>(data, error, 'abrir plantão longo', 'Não foi possível marcar o plantão. Tente novamente.');
};

/** Plantões de 12h/18h/24h por id (o médico vê os dele; o admin vê todos) */
export const buscarJornadas = async (ids: number[]): Promise<PontoJornada[]> => {
  if (!ids.length) return [];
  const { data, error } = await supabase.from('ponto_jornada').select('*').in('id', ids);
  if (error) {
    console.error('Erro ao buscar plantões longos:', error);
    return [];
  }
  return data || [];
};
