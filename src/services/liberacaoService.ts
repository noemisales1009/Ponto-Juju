import { supabase } from '../../services/supabaseClient';
import { Shift } from '../../types';
import { matchesShift } from '../../constants';
import { getTodayLocal } from '../../utils/date';

/**
 * Turnos passados liberados pela administração (tabela ponto_turno_liberado,
 * sql/liberar_pendencias_uti_out_nov.sql). Até `liberado_ate`, qualquer médico bate o próprio
 * ponto neles direto; depois, só por "Esqueci de bater o ponto", sem o prazo de 2 dias.
 * Quem confere tudo (prazo, vaga, registro repetido) é o banco: aqui é só para mostrar.
 */
export interface TurnoLiberado {
  data_dia: string;
  turno: Shift;
  setor_id: number;
  vagas: number;
  liberado_ate: string;
}

export const buscarTurnosLiberados = async (): Promise<TurnoLiberado[]> => {
  const { data, error } = await supabase
    .from('ponto_turno_liberado')
    .select('data_dia, turno, setor_id, vagas, liberado_ate')
    .order('data_dia', { ascending: true });

  if (error) {
    // Tabela ainda não criada (SQL não rodado): nada liberado
    if (error.code !== '42P01' && error.code !== 'PGRST205') console.error('Erro ao buscar turnos liberados:', error);
    return [];
  }
  return (data || []) as TurnoLiberado[];
};

/** Ainda dá para bater direto (o prazo não passou) */
export const liberadoParaBater = (turno: TurnoLiberado, hoje = getTodayLocal()): boolean =>
  turno.liberado_ate >= hoje;

const ORDEM: Record<Shift, number> = { 'Manhã': 0, 'Tarde': 1, 'Noite': 2 };

/**
 * Turnos liberados ainda abertos para este médico: dentro do prazo, com vaga e sem registro
 * dele no mesmo dia e turno (em qualquer setor).
 */
export const buscarTurnosAbertos = async (userId: string | number): Promise<TurnoLiberado[]> => {
  const hoje = getTodayLocal();
  const liberados = (await buscarTurnosLiberados()).filter(t => liberadoParaBater(t, hoje));
  if (!liberados.length) return [];

  const dias = [...new Set(liberados.map(t => t.data_dia))];
  const { data, error } = await supabase
    .from('ponto_juju2')
    .select('data_dia, turno, setor_id, user_id')
    .in('data_dia', dias);

  if (error) {
    console.error('Erro ao conferir vagas dos turnos liberados:', error);
    return [];
  }

  const registros = (data || []) as { data_dia: string; turno: string; setor_id: number; user_id: string }[];
  return liberados
    .filter(t => {
      const doTurno = registros.filter(r => r.data_dia === t.data_dia && matchesShift(r.turno, t.turno));
      const ocupadas = doTurno.filter(r => r.setor_id === t.setor_id).length;
      const jaTem = doTurno.some(r => String(r.user_id) === String(userId));
      return ocupadas < t.vagas && !jaTem;
    })
    .sort((a, b) => a.data_dia.localeCompare(b.data_dia) || ORDEM[a.turno] - ORDEM[b.turno]);
};

/** "02/10 (sex)" */
export const diaCurto = (dataDia: string): string => {
  const semana = new Date(`${dataDia}T12:00:00Z`).toLocaleDateString('pt-BR', { weekday: 'short', timeZone: 'UTC' }).replace('.', '');
  return `${dataDia.slice(8, 10)}/${dataDia.slice(5, 7)} (${semana})`;
};
