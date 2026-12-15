import React, { useState, useEffect, useCallback, useRef } from 'react';
import { User, Sector, Shift, PontoRow } from '../types';
import { GPS_OBRIGATORIO, SECTOR_CONFIG, getSectorSlots, SECTOR_ID_MAP, SHIFT_START_HOUR, matchesShift } from '../constants';
import { PONTO_LIVRE, dataLiberadaSemPedido, podeBaterDataPassada, pontoLivreAtivo, registrarPonto, registrarPontoPassado } from '../src/services/pontoService';
import { buscarTrocaPendente, confirmarTroca } from '../src/services/trocaService';
import { TurnoLiberado, buscarTurnosLiberados, liberadoParaBater } from '../src/services/liberacaoService';
import { HorasPlantao, TURNO_INICIO, TURNOS_SEGUINTES, abrirJornada, horarioFim } from '../src/services/jornadaService';
import { supabase } from '../services/supabaseClient';
import { formatDateBR, formatMinutes, formatTimeBR, getTodayLocal, isValidDateISO, toDbTimestamp } from '../utils/date';
import { friendlyError } from '../utils/errors';
import { formatBRL } from '../utils/finance';
import AbsenceModal from './AbsenceModal';
import { avisarTrocaAtualizada } from './TrocaLembrete';
import EditPontoModal from './EditPontoModal';
import PlantaoLongoModal from './PlantaoLongoModal';

const RecordItem: React.FC<{
    rec: PontoRow;
    isAbsence: boolean;
    canEdit: boolean;
    onEdit: () => void;
    onDelete: () => void;
}> = ({ rec, isAbsence, canEdit, onEdit, onDelete }) => {
    const kind = isAbsence ? 'falta' : 'ponto';
    return (
        <li className={`flex items-center justify-between group px-2 py-1 rounded transition-colors ${
            isAbsence
                ? 'hover:bg-red-50 dark:hover:bg-red-500/10 text-red-500 dark:text-red-400'
                : 'hover:bg-slate-100 dark:hover:bg-slate-700/30'
        }`}>
            <div className="flex items-center">
                {isAbsence ? (
                    <svg xmlns="http://www.w3.org/2000/svg" className="h-4 w-4 mr-2" viewBox="0 0 20 20" fill="currentColor">
                        <path fillRule="evenodd" d="M10 18a8 8 0 100-16 8 8 0 000 16zM8.707 7.293a1 1 0 00-1.414 1.414L8.586 10l-1.293 1.293a1 1 0 101.414 1.414L10 11.414l1.293 1.293a1 1 0 001.414-1.414L11.414 10l1.293-1.293a1 1 0 00-1.414-1.414L10 8.586 8.707 7.293z" clipRule="evenodd" />
                    </svg>
                ) : (
                    <svg xmlns="http://www.w3.org/2000/svg" className="h-4 w-4 mr-2 text-pmp-primary dark:text-dark-pmp-primary" viewBox="0 0 20 20" fill="currentColor">
                        <path fillRule="evenodd" d="M10 18a8 8 0 100-16 8 8 0 000 16zm3.707-9.293a1 1 0 00-1.414-1.414L9 10.586 7.707 9.293a1 1 0 00-1.414 1.414l2 2a1 1 0 001.414 0l4-4z" clipRule="evenodd" />
                    </svg>
                )}
                <span className="font-medium">{rec.medico || 'Desconhecido'}</span>
                {isAbsence && <span className="ml-1 text-[10px] font-bold uppercase">(Falta)</span>}
            </div>
            {/* Botões de ação - Para o dono ou admin. Sempre visíveis no celular (sem hover) */}
            {canEdit && (
                <div className="flex gap-1 opacity-100 sm:opacity-0 sm:group-hover:opacity-100 focus-within:opacity-100 transition-opacity">
                    <button
                        onClick={onEdit}
                        className="p-1 text-blue-600 dark:text-blue-400 hover:bg-blue-100 dark:hover:bg-blue-500/20 rounded transition-colors"
                        title={`Editar ${kind}`}
                        aria-label="Editar"
                    >
                        <svg xmlns="http://www.w3.org/2000/svg" className="h-4 w-4" viewBox="0 0 20 20" fill="currentColor">
                            <path d="M13.586 3.586a2 2 0 112.828 2.828l-.793.793-2.828-2.828.793-.793zM11.379 5.793L3 14.172V17h2.828l8.38-8.379-2.83-2.828z" />
                        </svg>
                    </button>
                    <button
                        onClick={onDelete}
                        className="p-1 text-red-600 dark:text-red-400 hover:bg-red-100 dark:hover:bg-red-500/20 rounded transition-colors"
                        title={`Deletar ${kind}`}
                        aria-label="Deletar"
                    >
                        <svg xmlns="http://www.w3.org/2000/svg" className="h-4 w-4" viewBox="0 0 20 20" fill="currentColor">
                            <path fillRule="evenodd" d="M9 2a1 1 0 00-.894.553L7.382 4H4a1 1 0 000 2v10a2 2 0 002 2h8a2 2 0 002-2V6a1 1 0 100-2h-3.382l-.724-1.447A1 1 0 0011 2H9zM7 8a1 1 0 012 0v6a1 1 0 11-2 0V8zm5-1a1 1 0 00-1 1v6a1 1 0 102 0V8a1 1 0 00-1-1z" clipRule="evenodd" />
                        </svg>
                    </button>
                </div>
            )}
        </li>
    );
};

const ShiftCard: React.FC<{
    sector: Sector;
    shift: Shift;
    slots: number;
    currentUser: User;
    records: PontoRow[];
    onUpdate: () => void;
    onRegisterAbsence: () => void;
    selectedDate: string;
    onDeletePonto: (pontoId: number) => Promise<void>;
    onEditPonto: (ponto: PontoRow) => void;
    isAdmin?: boolean;
    /** Médico autorizado a bater o próprio ponto em data que já passou */
    dataPassadaLiberada?: boolean;
    /** Turno passado liberado pela administração para todos, dentro do prazo */
    turnoLiberado?: boolean;
}> = ({ sector, shift, slots, currentUser, records, onUpdate, onRegisterAbsence, selectedDate, onDeletePonto, onEditPonto, isAdmin = false, dataPassadaLiberada = false, turnoLiberado = false }) => {
    const [isSaving, setIsSaving] = useState(false);

    // Filtrar registros por turno - aceita qualquer variação do nome do turno
    const shiftRecords = records.filter(r => matchesShift(r.turno, shift));

    // Separar presentes e faltas
    const shiftPresences = shiftRecords.filter(r => r.falta !== 'Sim');
    const shiftAbsences = shiftRecords.filter(r => r.falta === 'Sim');

    const totalFilled = shiftRecords.length;
    const isFull = totalFilled >= slots;
    const hasClockedIn = shiftPresences.some(r => String(r.user_id) === String(currentUser.id));
    const hasAbsence = shiftAbsences.some(r => String(r.user_id) === String(currentUser.id));
    const isToday = selectedDate === getTodayLocal();
    // O banco só aceita o ponto a partir do início do turno (sql/adicionar_atraso_ponto.sql)
    const startHour = SHIFT_START_HOUR[shift];
    const hasStarted = new Date().getHours() >= startHour;
    // Plantões de set/out de 2026: liberados sem pedido, por prazo (pontoService.PONTO_LIVRE)
    const isFreeDate = dataLiberadaSemPedido(selectedDate);
    const isPastAllowed = (dataPassadaLiberada || turnoLiberado) && isValidDateISO(selectedDate) && selectedDate < getTodayLocal();
    const canClockNow = (isToday && hasStarted) || isFreeDate || isPastAllowed;

    // Turno de plantão de 12h/24h: só o admin edita ou apaga (o banco também recusa)
    const canEditRecord = (rec: PontoRow) => isAdmin || (String(rec.created_by) === String(currentUser.id) && !rec.jornada_id);

    // Plantão longo, em setor que tem os turnos seguintes, antes de o próximo turno começar:
    // 12h ou 24h começam na Manhã (até 13h); 18h começa na Tarde (até 19h)
    const [duracaoModo, setDuracaoModo] = useState<'bater' | 'converter' | null>(null);
    const turnosDoSetor = SECTOR_CONFIG[sector].shifts;
    const proximoTurno: Shift | null = shift === 'Manhã' ? 'Tarde' : shift === 'Tarde' ? 'Noite' : null;
    const minhaEntrada = proximoTurno ? shiftPresences.find(r => String(r.user_id) === String(currentUser.id)) : undefined;
    const podePlantaoLongo = proximoTurno !== null
        && isToday
        && !isFreeDate
        && turnosDoSetor.includes('Noite')
        && (shift === 'Tarde' || turnosDoSetor.includes('Tarde'))
        && new Date().getHours() < SHIFT_START_HOUR[proximoTurno];

    // Vaga cheia ou registro do próprio médico em algum turno seguinte: não deixa marcar
    const bloqueioPlantaoLongo = (horas: HorasPlantao): string | null => {
        for (const turno of TURNOS_SEGUINTES[horas]) {
            const doTurno = records.filter(r => matchesShift(r.turno, turno));
            if (doTurno.some(r => String(r.user_id) === String(currentUser.id))) {
                return `Você já tem um registro na ${turno} de hoje. Não dá para marcar o plantão de ${horas}h.`;
            }
            if (doTurno.length >= getSectorSlots(sector, turno, selectedDate)) {
                return `A ${turno} já está com todas as vagas preenchidas. Não dá para marcar o plantão de ${horas}h.`;
            }
        }
        return null;
    };

    const mensagemPlantaoLongo = (horas: HorasPlantao, fim: string) =>
        `Plantão de ${horas}h marcado: ${[TURNO_INICIO[horas], ...TURNOS_SEGUINTES[horas]].join(', ').replace(/, ([^,]*)$/, ' e $1')} estão no seu nome. ` +
        `O plantão termina sozinho às ${fim}: não precisa bater a saída.`;

    // Um colega avisou que passou este plantão e já pagou: quem bateu o ponto confirma
    const confirmarTrocaPendente = async () => {
        const troca = await buscarTrocaPendente(currentUser.id, selectedDate, shift, SECTOR_ID_MAP[sector]);
        if (!troca) return;

        const { data: cedente } = await supabase
            .from('usuarios')
            .select('nome')
            .eq('user_id', troca.cedente_id)
            .maybeSingle();
        const nome = cedente?.nome || 'Um colega';

        const confirmou = window.confirm(
            `${nome} avisou que passou este plantão para você e JÁ PAGOU.\n\n` +
            `Confirma? O valor deste plantão vai inteiro para ${nome}.\n\n` +
            'Se você não recebeu, toque em Cancelar: o valor continua seu.'
        );
        if (!confirmou) return;

        const resultado = await confirmarTroca(troca.id);
        avisarTrocaAtualizada();
        alert(resultado.sucesso === false
            ? `❌ ${resultado.erro} Você pode confirmar depois em Meus Pontos.`
            : `✅ Troca confirmada. O valor deste plantão vai inteiro para ${nome}, sem desconto por atraso.`);
    };

    const handleClockIn = async () => {
        if(isFull) {
            const doctors = shiftRecords.map(r => r.medico || 'Desconhecido').join(', ');
            alert(`Turno completo. Plantonistas/Faltas: ${doctors}`);
            return;
        }
        if(hasClockedIn) {
            alert('Você já bateu ponto neste turno.');
            return;
        }
        if(hasAbsence) {
            alert('Você já registrou uma falta neste turno.');
            return;
        }
        if (!isValidDateISO(selectedDate)) {
            alert('Selecione uma data válida.');
            return;
        }

        if (podePlantaoLongo) {
            setDuracaoModo('bater');
            return;
        }
        // Confere a data antes: o ponto entra direto no pagamento
        if (isPastAllowed && !window.confirm(`Bater o seu ponto da ${shift} de ${formatDateBR(selectedDate)}, ${sector}?\n\nEssa data já passou. O ponto fica marcado como lançado depois.`)) {
            return;
        }
        await baterPonto(null);
    };

    const baterPonto = async (horas: HorasPlantao | null) => {
        if (horas) {
            const bloqueio = bloqueioPlantaoLongo(horas);
            if (bloqueio) {
                alert(`⚠️ ${bloqueio}`);
                return;
            }
        }

        setIsSaving(true);
        try {
            // Registrar ponto no Supabase
            const resultado = isPastAllowed
                ? await registrarPontoPassado(selectedDate, shift, SECTOR_ID_MAP[sector])
                : await registrarPonto(
                    currentUser.id,
                    selectedDate,
                    shift,
                    SECTOR_ID_MAP[sector]
                );

            if (resultado.sucesso) {
                const { batido_em, minutos_atraso, desconto_atraso, recebedor_id } = resultado.dados ?? {};
                const desconto = Number(desconto_atraso);
                // Troca já confirmada: o banco gravou quem recebe e não descontou o atraso
                const mensagemPonto = (recebedor_id
                    ? `✅ Ponto batido${batido_em ? ` às ${formatTimeBR(batido_em)}` : ''}${Number(minutos_atraso) > 0 ? `, com ${formatMinutes(minutos_atraso)} de atraso` : ''}. Plantão de troca: o valor vai inteiro para o colega que passou o plantão.`
                    : desconto > 0
                        ? `⚠️ Ponto batido às ${formatTimeBR(batido_em)}, com ${formatMinutes(minutos_atraso)} de atraso. Desconto de ${formatBRL(desconto)} no plantão.`
                        : batido_em
                            ? `✅ Ponto batido às ${formatTimeBR(batido_em)}, dentro do prazo de tolerância.`
                            : `✅ Ponto batido com sucesso!`);

                // Plantão de 12h/24h: os turnos seguintes entram no nome do médico
                let mensagemPlantao = '';
                if (horas) {
                    const jornada = await abrirJornada(Number(resultado.dados?.id), horas);
                    mensagemPlantao = jornada.sucesso
                        ? mensagemPlantaoLongo(horas, horarioFim(jornada.dados))
                        : `❌ O ponto da ${shift} foi batido, mas não deu para marcar o plantão de ${horas}h: ${jornada.erro} Bata o ponto de cada turno normalmente.`;
                }
                alert(mensagemPlantao ? `${mensagemPonto}\n\n${mensagemPlantao}` : mensagemPonto);
                if (resultado.semGps && GPS_OBRIGATORIO) {
                    alert('Atenção: este ponto foi registrado SEM localização, porque o aparelho não liberou o GPS. A administração vê essa informação.');
                }
                await confirmarTrocaPendente();
                onUpdate();
            } else {
                alert(`❌ ${resultado.erro}`);
            }
        } finally {
            setIsSaving(false);
        }
    };

    // Já bateu só o turno e resolveu ficar mais (Manhã: 12h ou 24h; Tarde: 18h)
    const converterEntrada = async (horas: HorasPlantao) => {
        if (!minhaEntrada) return;
        const bloqueio = bloqueioPlantaoLongo(horas);
        if (bloqueio) {
            alert(`⚠️ ${bloqueio}`);
            return;
        }

        setIsSaving(true);
        try {
            const jornada = await abrirJornada(minhaEntrada.id, horas);
            if (jornada.sucesso === false) {
                alert(`❌ ${jornada.erro}`);
                return;
            }
            alert(`✅ ${mensagemPlantaoLongo(horas, horarioFim(jornada.dados))}`);
            onUpdate();
        } finally {
            setIsSaving(false);
        }
    };

    const escolherDuracao = (horas: HorasPlantao | null) => {
        const modo = duracaoModo;
        setDuracaoModo(null);
        if (modo === 'converter') {
            if (horas) converterEntrada(horas);
            return;
        }
        baterPonto(horas);
    };

    return (
        <div className="bg-pmp-surface dark:bg-dark-pmp-surface p-5 rounded-2xl shadow-sm border border-slate-200 dark:border-slate-700/50">
            <div className="flex justify-between items-center">
                <div className="flex flex-col">
                    <h4 className="font-semibold text-pmp-text-primary dark:text-dark-pmp-text-primary">{shift}</h4>
                    <span className="text-[10px] text-pmp-text-secondary uppercase tracking-wider font-bold">Capacidade: {slots} med.</span>
                </div>
                <span className={`text-xs font-bold px-2.5 py-1 rounded-full ${isFull ? 'bg-red-100 text-red-800 dark:bg-red-500/20 dark:text-red-300' : 'bg-green-100 text-green-800 dark:bg-green-500/20 dark:text-green-300'}`}>
                    {totalFilled}/{slots} Vagas
                </span>
            </div>
            <div className="mt-3 min-h-[60px]">
                {(shiftPresences.length > 0 || shiftAbsences.length > 0) ? (
                    <ul className="text-sm text-pmp-text-secondary dark:text-dark-pmp-text-secondary space-y-1.5">
                        {shiftPresences.map(rec => (
                            <RecordItem
                                key={`pres-${rec.id}`}
                                rec={rec}
                                isAbsence={false}
                                canEdit={canEditRecord(rec)}
                                onEdit={() => onEditPonto(rec)}
                                onDelete={() => onDeletePonto(rec.id)}
                            />
                        ))}
                        {shiftAbsences.map(rec => (
                            <RecordItem
                                key={`abs-${rec.id}`}
                                rec={rec}
                                isAbsence={true}
                                canEdit={canEditRecord(rec)}
                                onEdit={() => onEditPonto(rec)}
                                onDelete={() => onDeletePonto(rec.id)}
                            />
                        ))}
                    </ul>
                ) : (
                    <p className="text-sm text-gray-400 dark:text-gray-500 pt-2">Nenhum plantonista.</p>
                )}
            </div>
            <div className="mt-4 flex items-center gap-2">
                <button
                    onClick={handleClockIn}
                    disabled={isFull || hasClockedIn || hasAbsence || isSaving || !canClockNow}
                    className="flex-1 py-2 px-4 border border-transparent text-sm font-medium rounded-md text-white bg-pmp-primary dark:bg-dark-pmp-primary hover:bg-pmp-primary-dark dark:hover:bg-dark-pmp-primary-dark focus:outline-none focus:ring-2 focus:ring-offset-2 focus:ring-pmp-primary-light disabled:bg-gray-300 dark:disabled:bg-gray-600 disabled:text-gray-500 dark:disabled:text-gray-400 disabled:cursor-not-allowed transition-colors shadow-sm"
                    title={hasClockedIn ? `Ponto batido por ${currentUser.name}` : ''}
                >
                    {isSaving ? 'Registrando...' : hasClockedIn ? `✓ ${currentUser.name}` : hasAbsence ? 'Falta Registrada' : isFreeDate || isPastAllowed ? 'Bater Ponto' : !isToday ? 'Só na data de hoje' : !hasStarted ? `A partir das ${String(startHour).padStart(2, '0')}:00` : 'Bater Ponto'}
                </button>
                <button
                    onClick={onRegisterAbsence}
                    disabled={isFull}
                    className="p-2 border border-red-300 dark:border-red-500/50 text-sm font-medium rounded-md text-red-600 dark:text-red-400 bg-red-50 dark:bg-red-500/10 hover:bg-red-100 dark:hover:bg-red-500/20 focus:outline-none focus:ring-2 focus:ring-offset-2 focus:ring-red-500 transition-colors disabled:opacity-40 disabled:cursor-not-allowed disabled:hover:bg-red-50 dark:disabled:hover:bg-red-500/10"
                    title={isFull ? 'Turno completo' : 'Registrar Falta'}
                    aria-label="Registrar Falta"
                >
                    <svg xmlns="http://www.w3.org/2000/svg" className="h-5 w-5" viewBox="0 0 20 20" fill="currentColor">
                        <path fillRule="evenodd" d="M10 18a8 8 0 100-16 8 8 0 000 16zM8.707 7.293a1 1 0 00-1.414 1.414L8.586 10l-1.293 1.293a1 1 0 101.414 1.414L10 11.414l1.293 1.293a1 1 0 001.414-1.414L11.414 10l1.293-1.293a1 1 0 00-1.414-1.414L10 8.586 8.707 7.293z" clipRule="evenodd" />
                    </svg>
                </button>
            </div>
            {minhaEntrada && !minhaEntrada.jornada_id && podePlantaoLongo && (
                <button
                    type="button"
                    onClick={() => setDuracaoModo('converter')}
                    disabled={isSaving}
                    className="mt-3 w-full min-h-[40px] px-4 rounded-lg border border-pmp-primary/40 dark:border-dark-pmp-primary/40 text-sm font-semibold text-pmp-primary dark:text-dark-pmp-primary hover:bg-pmp-primary/10 dark:hover:bg-dark-pmp-primary/20 disabled:opacity-50 transition-colors"
                >
                    {shift === 'Manhã' ? 'Vou ficar 12h ou 24h' : 'Vou ficar 18h'}
                </button>
            )}
            <PlantaoLongoModal
                isOpen={duracaoModo !== null}
                onClose={() => setDuracaoModo(null)}
                onEscolher={escolherDuracao}
                turno={shift}
                mostrarSoTurno={duracaoModo === 'bater'}
            />
        </div>
    );
};


interface SectorDashboardProps {
    sector: Sector;
    currentUser: User;
    onBack: () => void;
    isAdmin?: boolean;
}

const SectorDashboard: React.FC<SectorDashboardProps> = ({ sector, currentUser, onBack, isAdmin = false }) => {
    const [selectedDate, setSelectedDate] = useState(getTodayLocal);
    const [recordsForDate, setRecordsForDate] = useState<PontoRow[]>([]);
    const [loading, setLoading] = useState(false);
    const [isAbsenceModalOpen, setAbsenceModalOpen] = useState(false);
    const [modalData, setModalData] = useState<{ shift: Shift } | null>(null);
    const [allUsers, setAllUsers] = useState<User[]>([]);
    const [isEditModalOpen, setEditModalOpen] = useState(false);
    const [editingPonto, setEditingPonto] = useState<PontoRow | null>(null);

    const [dataPassadaLiberada, setDataPassadaLiberada] = useState(false);
    const [turnosLiberados, setTurnosLiberados] = useState<TurnoLiberado[]>([]);

    useEffect(() => {
        let cancelado = false;
        buscarTurnosLiberados().then(lista => { if (!cancelado) setTurnosLiberados(lista.filter(t => liberadoParaBater(t))); });
        return () => { cancelado = true; };
    }, []);

    useEffect(() => {
        let cancelado = false;
        setDataPassadaLiberada(false);
        podeBaterDataPassada(currentUser.id).then(pode => { if (!cancelado) setDataPassadaLiberada(pode); });
        return () => { cancelado = true; };
    }, [currentUser.id]);

    // Garante que só a resposta da busca mais recente atualiza a tela
    const latestRequest = useRef(0);

    const fetchDataForDate = useCallback(async (date: string) => {
        const requestId = ++latestRequest.current;
        const isStale = () => requestId !== latestRequest.current;

        if (!isValidDateISO(date)) {
            setRecordsForDate([]);
            setLoading(false);
            return;
        }

        setLoading(true);

        try {
            const buscar = (colunas: string) => supabase
                .from('ponto_juju2')
                .select(colunas)
                .eq('data_dia', date)
                .eq('setor_id', SECTOR_ID_MAP[sector])
                .returns<PontoRow[]>();

            let { data: pontos, error: errorPontos } = await buscar('id, user_id, created_by, data_dia, turno, setor_id, falta, jornada_id, aguardando_fim');
            // Colunas do plantão de 12h/24h ainda não criadas (sql/adicionar_plantao_12_24h.sql não rodado)
            if (errorPontos?.code === '42703') {
                ({ data: pontos, error: errorPontos } = await buscar('id, user_id, created_by, data_dia, turno, setor_id, falta'));
            }

            if (isStale()) return;

            if (errorPontos) {
                console.error('Erro ao buscar pontos:', errorPontos);
                setRecordsForDate([]);
                return;
            }

            if (!pontos || pontos.length === 0) {
                setRecordsForDate([]);
                return;
            }

            // Buscar nomes só dos médicos que aparecem nos pontos (primeiro medicos_juju, depois usuarios)
            const userIds = [...new Set(pontos.map(p => p.user_id))];
            const [{ data: medicos }, { data: usuarios }] = await Promise.all([
                supabase.from('medicos_juju').select('user_id, medico').in('user_id', userIds),
                supabase.from('usuarios').select('user_id, nome').in('user_id', userIds),
            ]);

            if (isStale()) return;

            const medicoMap = new Map<string, string>();
            (medicos || []).forEach(m => {
                if (m.medico && m.user_id) medicoMap.set(m.user_id, m.medico);
            });
            (usuarios || []).forEach(u => {
                if (u.nome && u.user_id && !medicoMap.has(u.user_id)) medicoMap.set(u.user_id, u.nome);
            });

            setRecordsForDate(pontos.map(ponto => ({
                ...ponto,
                medico: medicoMap.get(ponto.user_id),
            })));
        } catch (err) {
            if (isStale()) return;
            console.error('Erro ao carregar plantões:', err);
            setRecordsForDate([]);
        } finally {
            if (!isStale()) setLoading(false);
        }
    }, [sector]);

    useEffect(() => {
        fetchDataForDate(selectedDate);
    }, [selectedDate, fetchDataForDate]);

    // Lista de médicos para o modal de falta
    useEffect(() => {
        const fetchAllUsers = async () => {
            try {
                const { data: usuarios, error } = await supabase
                    .from('usuarios')
                    .select('user_id, nome');

                if (error) {
                    console.error('Erro ao buscar usuários:', error);
                    return;
                }

                const users: User[] = (usuarios || []).map(u => ({
                    id: u.user_id,
                    name: u.nome,
                    email: '',
                }));

                setAllUsers(users);
            } catch (err) {
                console.error('Erro geral ao buscar usuários:', err);
            }
        };

        fetchAllUsers();
    }, []);

    const handleOpenAbsenceModal = (shift: Shift) => {
        setModalData({ shift });
        setAbsenceModalOpen(true);
    };

    const handleCloseAbsenceModal = () => {
        setAbsenceModalOpen(false);
        setModalData(null);
    };

    const handleEditPonto = async (pontoId: number, updates: { data_dia?: string; turno?: string; falta?: string | null }) => {
        const updateData: Record<string, unknown> = { ...updates };

        // Se a data foi alterada, também atualizar o timestamp usado pelo trigger
        if (updates.data_dia) {
            updateData.data = toDbTimestamp(updates.data_dia);
        }
        if (updates.falta !== undefined) {
            updateData.turno_preenchido = updates.falta !== 'Sim';
        }

        // .select() é necessário: se a RLS bloquear, o Supabase não retorna erro, apenas 0 linhas
        const { data, error } = await supabase
            .from('ponto_juju2')
            .update(updateData)
            .eq('id', pontoId)
            .select('id');

        if (error) {
            console.error('Erro ao editar ponto:', error);
            throw new Error(friendlyError(error, 'Não foi possível atualizar o registro.'));
        }
        if (!data || data.length === 0) {
            throw new Error('Você não tem permissão para editar este registro.');
        }

        alert('✅ Registro atualizado com sucesso!');
        setEditModalOpen(false);
        setEditingPonto(null);
        fetchDataForDate(selectedDate);
    };

    const handleDeletePonto = async (pontoId: number) => {
        // Encontra o registro que será deletado para mostrar mais contexto
        const recordToDelete = recordsForDate.find(r => r.id === pontoId);
        const medico = recordToDelete?.medico || 'Desconhecido';
        const turno = recordToDelete?.turno || 'Turno desconhecido';
        const isFalta = recordToDelete?.falta === 'Sim';

        const confirmMessage = isFalta
            ? `⚠️ Deletar FALTA de ${medico} em "${turno}"?`
            : `⚠️ Deletar ponto de ${medico} em "${turno}"?`;

        if (!confirm(confirmMessage)) return;

        try {
            // .select() é necessário: se a RLS bloquear, o Supabase não retorna erro, apenas 0 linhas
            const { data, error } = await supabase
                .from('ponto_juju2')
                .delete()
                .eq('id', pontoId)
                .select('id');

            if (error) {
                console.error('Erro ao deletar:', error);
                alert(`❌ ${friendlyError(error, 'Não foi possível deletar o registro.')}`);
                return;
            }
            if (!data || data.length === 0) {
                alert('❌ Você não tem permissão para deletar este registro.');
                return;
            }

            alert(`✅ ${isFalta ? 'Falta' : 'Ponto'} de ${medico} deletado com sucesso!`);
            fetchDataForDate(selectedDate);
        } catch (err) {
            console.error('Erro geral ao deletar:', err);
            alert('❌ Erro ao deletar ponto');
        }
    };

    const handleAbsenceSubmit = async (userId: string | number) => {
        if (!modalData) return;

        if (!isValidDateISO(selectedDate)) {
            alert('Selecione uma data válida.');
            return;
        }

        try {
            // Obter usuário autenticado atual (quem está registrando)
            const { data: { user: authenticatedUser } } = await supabase.auth.getUser();

            if (!authenticatedUser) {
                alert('❌ Sessão expirada. Faça login novamente.');
                return;
            }

            const { error } = await supabase
                .from('ponto_juju2')
                .insert([{
                    user_id: userId,
                    created_by: authenticatedUser.id,  // QUEM está registrando
                    setor_id: SECTOR_ID_MAP[sector],
                    turno: modalData.shift, // turno será normalizado pelo trigger
                    data: toDbTimestamp(selectedDate),
                    data_dia: selectedDate,
                    falta: 'Sim',
                    turno_preenchido: false
                }]);

            if (error) {
                console.error('Erro ao registrar falta:', error);
                alert(`❌ ${friendlyError(error, 'Não foi possível registrar a falta.')}`);
            } else {
                alert(`✅ Falta registrada com sucesso para o turno da ${modalData.shift}.`);
                handleCloseAbsenceModal();
                fetchDataForDate(selectedDate);
            }
        } catch (err) {
            console.error('Erro geral ao registrar falta:', err);
            alert('❌ Erro ao registrar falta');
        }
    };

    const sectorConfig = SECTOR_CONFIG[sector];

    const weekdayLabel = (() => {
        if (!isValidDateISO(selectedDate)) return '';
        const weekday = new Date(`${selectedDate}T12:00:00Z`).toLocaleDateString('pt-BR', {
            weekday: 'long',
            timeZone: 'UTC'
        });
        return weekday.charAt(0).toUpperCase() + weekday.slice(1);
    })();

    return (
        <div className="space-y-6">
            <div className="flex flex-col sm:flex-row sm:items-center sm:justify-between gap-4">
                <div className="flex items-center gap-4">
                    <button onClick={onBack} className="text-pmp-primary dark:text-dark-pmp-primary hover:text-pmp-primary-dark dark:hover:text-dark-pmp-primary-light p-2 rounded-full hover:bg-pmp-primary/10 dark:hover:bg-dark-pmp-primary/10 transition-colors" aria-label="Voltar para seleção de setor">
                        <svg xmlns="http://www.w3.org/2000/svg" className="h-6 w-6" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2}>
                            <path strokeLinecap="round" strokeLinejoin="round" d="M10 19l-7-7m0 0l7-7m-7 7h18" />
                        </svg>
                    </button>
                    <h1 className="text-3xl font-extrabold text-pmp-text-primary dark:text-dark-pmp-text-primary tracking-tight">{sector}</h1>
                </div>
                 <div>
                    <label htmlFor="shift-date" className="block text-sm font-medium text-pmp-text-secondary dark:text-dark-pmp-text-secondary mb-1">
                        Data do plantão
                    </label>
                    <div className="flex items-center gap-3">
                        <input
                            type="date"
                            id="shift-date"
                            value={selectedDate}
                            onChange={(e) => setSelectedDate(e.target.value)}
                            className="block rounded-lg border border-slate-300 dark:border-slate-600 bg-white dark:bg-slate-800 text-slate-900 dark:text-white shadow-sm focus:border-pmp-primary focus:ring-pmp-primary sm:text-sm p-2.5 outline-none transition-colors [color-scheme:light] dark:[color-scheme:dark]"
                        />
                        {/* Dia da semana */}
                        {weekdayLabel && (
                            <div className="px-3 py-2 bg-pmp-primary/10 dark:bg-dark-pmp-primary/20 rounded-lg border border-pmp-primary/30 dark:border-dark-pmp-primary/30">
                                <p className="text-sm font-semibold text-pmp-primary dark:text-dark-pmp-primary">
                                    {weekdayLabel}
                                </p>
                            </div>
                        )}
                    </div>
                </div>
            </div>

            {pontoLivreAtivo() && (
                <div className="flex items-start gap-3 p-4 rounded-xl border border-pmp-primary/30 dark:border-dark-pmp-primary/30 bg-pmp-primary/10 dark:bg-dark-pmp-primary/20" role="note">
                    <svg xmlns="http://www.w3.org/2000/svg" className="h-6 w-6 shrink-0 text-pmp-primary dark:text-dark-pmp-primary" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2} aria-hidden="true">
                        <path strokeLinecap="round" strokeLinejoin="round" d="M8 7V3m8 4V3m-9 8h10M5 21h14a2 2 0 002-2V7a2 2 0 00-2-2H5a2 2 0 00-2 2v12a2 2 0 002 2z" />
                    </svg>
                    <div>
                        <p className="font-bold text-pmp-text-primary dark:text-dark-pmp-text-primary">
                            Plantões de setembro e outubro: pode bater o ponto direto, sem justificativa.
                        </p>
                        <p className="text-sm text-pmp-text-secondary dark:text-dark-pmp-text-secondary mt-1">
                            Escolha a data do plantão acima e toque em Bater Ponto. Vale até {formatDateBR(PONTO_LIVRE.prazo)}.
                            Plantões de novembro em dias passados continuam por "Esqueci de bater o ponto", em Meus Pontos.
                        </p>
                    </div>
                </div>
            )}

            {!GPS_OBRIGATORIO && (
                <div className="flex items-start gap-3 p-4 rounded-xl border border-pmp-primary/30 dark:border-dark-pmp-primary/30 bg-pmp-primary/10 dark:bg-dark-pmp-primary/20" role="note">
                    <svg xmlns="http://www.w3.org/2000/svg" className="h-6 w-6 shrink-0 text-pmp-primary dark:text-dark-pmp-primary" fill="none" viewBox="0 0 24 24" stroke="currentColor" strokeWidth={2} aria-hidden="true">
                        <path strokeLinecap="round" strokeLinejoin="round" d="M13 16h-1v-4h-1m1-4h.01M21 12a9 9 0 11-18 0 9 9 0 0118 0z" />
                    </svg>
                    <div>
                        <p className="font-bold text-pmp-text-primary dark:text-dark-pmp-text-primary">
                            Você pode bater o ponto mesmo sem a localização.
                        </p>
                        <p className="text-sm text-pmp-text-secondary dark:text-dark-pmp-text-secondary mt-1">
                            Se o celular não liberar o GPS, o ponto é registrado do mesmo jeito. Só aguarde alguns segundos depois de tocar em bater o ponto.
                        </p>
                    </div>
                </div>
            )}

            <div>
                {loading ? (
                    <div className="flex items-center justify-center py-8">
                        <p className="text-pmp-text-secondary dark:text-dark-pmp-text-secondary">Carregando dados...</p>
                    </div>
                ) : (
                    <div className="mx-auto max-w-md space-y-4">
                        {sectorConfig.shifts.map(shift => (
                            <ShiftCard
                                key={`${sector}-${shift}`}
                                sector={sector}
                                shift={shift}
                                slots={getSectorSlots(sector, shift, selectedDate)}
                                currentUser={currentUser}
                                records={recordsForDate}
                                onUpdate={() => fetchDataForDate(selectedDate)}
                                onRegisterAbsence={() => handleOpenAbsenceModal(shift)}
                                selectedDate={selectedDate}
                                onDeletePonto={handleDeletePonto}
                                onEditPonto={(ponto) => {
                                    setEditingPonto(ponto);
                                    setEditModalOpen(true);
                                }}
                                isAdmin={isAdmin}
                                dataPassadaLiberada={dataPassadaLiberada}
                                turnoLiberado={turnosLiberados.some(t =>
                                    t.data_dia === selectedDate && t.turno === shift && t.setor_id === SECTOR_ID_MAP[sector])}
                            />
                        ))}
                    </div>
                )}
            </div>
            {isAbsenceModalOpen && modalData && (
                <AbsenceModal
                    isOpen={isAbsenceModalOpen}
                    onClose={handleCloseAbsenceModal}
                    onSubmit={handleAbsenceSubmit}
                    sector={sector}
                    shift={modalData.shift}
                    date={selectedDate}
                    users={allUsers}
                    existingRecords={recordsForDate.filter(r => matchesShift(r.turno, modalData.shift))}
                />
            )}
            {/* Modal para editar ponto */}
            <EditPontoModal
                isOpen={isEditModalOpen}
                ponto={editingPonto}
                onClose={() => {
                    setEditModalOpen(false);
                    setEditingPonto(null);
                }}
                onSave={handleEditPonto}
            />
        </div>
    );
};

export default SectorDashboard;
