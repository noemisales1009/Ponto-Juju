import React from 'react';
import { Shift } from '../types';
import { HorasPlantao } from '../src/services/jornadaService';

interface PlantaoLongoModalProps {
    isOpen: boolean;
    onClose: () => void;
    /** null = só o turno que está sendo batido (ponto comum) */
    onEscolher: (horas: HorasPlantao | null) => void;
    /** Turno que está sendo batido: Manhã (12h ou 24h) ou Tarde (18h) */
    turno: Shift;
    /** false quando o turno já foi batido: só sobram as opções de plantão longo */
    mostrarSoTurno?: boolean;
}

type Opcao = { horas: HorasPlantao | null; titulo: string; detalhe: string };

const OPCOES: Partial<Record<Shift, Opcao[]>> = {
    'Manhã': [
        { horas: null, titulo: 'Só a Manhã', detalhe: '7h às 13h · bate o ponto só agora' },
        { horas: 12, titulo: '12 horas', detalhe: '7h às 19h · Manhã e Tarde · bate o fim às 19h' },
        { horas: 24, titulo: '24 horas', detalhe: '7h às 7h de amanhã · Manhã, Tarde e Noite · bate o fim às 7h' },
    ],
    'Tarde': [
        { horas: null, titulo: 'Só a Tarde', detalhe: '13h às 19h · bate o ponto só agora' },
        { horas: 18, titulo: '18 horas', detalhe: '13h às 7h de amanhã · Tarde e Noite · bate o fim às 7h' },
    ],
};

/** Pergunta ao bater a Manhã ou a Tarde: quanto tempo o médico vai ficar no plantão */
const PlantaoLongoModal: React.FC<PlantaoLongoModalProps> = ({ isOpen, onClose, onEscolher, turno, mostrarSoTurno = true }) => {
    if (!isOpen) return null;

    const todas = OPCOES[turno] ?? [];
    const opcoes = mostrarSoTurno ? todas : todas.filter(o => o.horas !== null);
    const horasLongas = todas.filter(o => o.horas).map(o => o.horas).join(' ou ');

    return (
        <div className="fixed inset-0 bg-black bg-opacity-60 z-[60] flex justify-center items-end sm:items-center sm:p-4" aria-modal="true" role="dialog" aria-labelledby="plantao-longo-titulo">
            <div className="bg-pmp-surface dark:bg-dark-pmp-surface rounded-t-2xl sm:rounded-2xl shadow-xl w-full max-w-md max-h-[92vh] overflow-y-auto p-6 sm:p-8">
                <div className="flex justify-between items-start gap-4 mb-2">
                    <h2 id="plantao-longo-titulo" className="text-2xl font-bold text-pmp-text-primary dark:text-dark-pmp-text-primary">
                        Quanto tempo você vai ficar?
                    </h2>
                    <button type="button" onClick={onClose} className="text-pmp-text-secondary dark:text-dark-pmp-text-secondary hover:text-pmp-primary dark:hover:text-dark-pmp-primary p-1 rounded-full" aria-label="Fechar">
                        <svg xmlns="http://www.w3.org/2000/svg" className="h-6 w-6" fill="none" viewBox="0 0 24 24" stroke="currentColor"><path strokeLinecap="round" strokeLinejoin="round" strokeWidth="2" d="M6 18L18 6M6 6l12 12" /></svg>
                    </button>
                </div>
                <p className="mb-5 text-sm leading-relaxed text-pmp-text-secondary dark:text-dark-pmp-text-secondary">
                    No plantão de {horasLongas} horas, você bate só o início e o fim. Os turnos seguintes já ficam no seu nome.
                    Se sair antes da hora, o tempo que faltou é descontado.
                </p>

                <div className="space-y-3">
                    {opcoes.map(opcao => (
                        <button
                            key={opcao.titulo}
                            type="button"
                            onClick={() => onEscolher(opcao.horas)}
                            className="w-full min-h-[56px] p-4 text-left rounded-xl border border-slate-300 dark:border-slate-600 bg-white dark:bg-slate-800 hover:border-pmp-primary hover:bg-pmp-primary/5 dark:hover:bg-dark-pmp-primary/10 transition-colors"
                        >
                            <span className="block text-base font-bold text-pmp-text-primary dark:text-dark-pmp-text-primary">{opcao.titulo}</span>
                            <span className="block text-sm text-pmp-text-secondary dark:text-dark-pmp-text-secondary">{opcao.detalhe}</span>
                        </button>
                    ))}
                </div>

                <button
                    type="button"
                    onClick={onClose}
                    className="mt-5 w-full min-h-[44px] px-5 rounded-lg text-sm font-semibold text-pmp-text-secondary dark:text-dark-pmp-text-secondary bg-gray-100 dark:bg-gray-600 hover:bg-gray-200 dark:hover:bg-gray-500 transition-colors"
                >
                    Cancelar
                </button>
            </div>
        </div>
    );
};

export default PlantaoLongoModal;
