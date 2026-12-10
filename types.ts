
export interface User {
  id: number | string;
  name: string;
  email: string;
  photoUrl?: string;
  role?: string;
}

export type Sector = 'UTI Ped' | 'Semi 2' | 'Semi 1';
export type Shift = 'Manhã' | 'Tarde' | 'Noite';
export type View = 'dashboard' | 'reports' | 'earnings' | 'my-records' | 'profile' | 'management' | 'staffing' | 'admin' | 'absence-distribution' | 'late-report' | 'requests' | 'location';

export interface ClockRecord {
  id: number | string;
  userId: number | string;
  userName: string;
  sector: Sector;
  shift: Shift;
  date: string; // ISO string date
  // Campos vindos direto do banco (ponto_juju2)
  falta?: string | null;
  medico?: string;
  user_id?: number | string;
}

export interface AbsenceRecord {
  id: number | string;
  userId: number | string;
  userName: string;
  sector: Sector;
  shift: Shift;
  date: string; // ISO string date
}

/** Linha da tabela ponto_juju2, com o nome do médico já resolvido pelo app. */
export interface PontoRow {
  id: number;
  user_id: string;
  created_by?: string | null;
  data_dia: string;
  turno: string;
  setor_id: number;
  falta?: string | null;
  medico?: string;
  /** Turno de um plantão de 12h/24h (sql/adicionar_plantao_12_24h.sql) */
  jornada_id?: number | null;
  /** Plantão de 12h/24h ainda sem o fim batido: valor zero até lá */
  aguardando_fim?: boolean;
}

/** Linha da tabela ponto_jornada: plantão de 12h (7h às 19h), 18h (13h às 7h) ou 24h (7h às 7h) */
export interface PontoJornada {
  id: number;
  user_id: string;
  setor_id: number;
  data_dia: string;
  horas: 12 | 18 | 24;
  fim_previsto: string;
  fim_em: string | null;
  fim_origem: 'batido' | 'pedido' | null;
  minutos_antecipados: number | null;
  desconto_saida: number | string | null;
}

/** Linha da tabela ponto_pedido: justificativa de atraso, ponto esquecido ou fim de plantão esquecido. */
export interface PontoPedido {
  id: number;
  tipo: 'atraso' | 'esquecido' | 'fim';
  user_id: string;
  ponto_id: number | null;
  data_dia: string;
  turno: Shift;
  setor_id: number;
  horario: string | null; // "HH:MM:SS"
  motivo: string;
  status: 'pendente' | 'aprovado' | 'recusado';
  minutos_atraso: number | null;
  desconto_original: number | null;
  criado_em: string;
  decidido_por: string | null;
  decidido_em: string | null;
  observacao: string | null;
  /** Só no tipo 'fim': o plantão de 12h/24h e o horário de saída informado */
  jornada_id?: number | null;
  fim_em?: string | null;
}

/** Linha da tabela ponto_troca: plantão passado e já pago. O valor vai para o cedente. */
export interface PontoTroca {
  id: number;
  /** Quem passou o plantão e já pagou: recebe o valor */
  cedente_id: string;
  /** Quem faz o plantão e bate o ponto */
  substituto_id: string;
  data_dia: string;
  turno: Shift;
  setor_id: number;
  status: 'pendente' | 'confirmada' | 'cancelada';
  ponto_id: number | null;
  criado_em: string;
  confirmado_em: string | null;
}

export interface SectorConfig {
  shifts: Shift[];
  slots: number;
}

export interface BankingInfo {
  userId: number | string;
  bank: string;
  variation?: string;
  agency: string;
  account: string;
  cpf?: string;
}
