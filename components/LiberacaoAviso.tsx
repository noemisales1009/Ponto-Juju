import React, { useEffect, useState } from 'react';
import { User } from '../types';
import { getSectorName } from '../constants';
import { formatDateBR } from '../utils/date';
import { TurnoLiberado, buscarTurnosAbertos, diaCurto } from '../src/services/liberacaoService';

interface LiberacaoAvisoProps {
    currentUser: User;
}

/** Já apareceu desde que o app foi aberto (some ao fechar o app ou a aba) */
const chave = (userId: string | number) => `pontokids:liberacao-vista:${userId}`;

const jaViuAgora = (userId: string | number): boolean => {
    try {
        return window.sessionStorage.getItem(chave(userId)) === '1';
    } catch {
        return false;
    }
};

/**
 * Aviso ao abrir o app: plantões passados liberados para lançar direto, com o prazo.
 * Só mostra os turnos que ainda têm vaga e em que o médico ainda não está.
 */
const LiberacaoAviso: React.FC<LiberacaoAvisoProps> = ({ currentUser }) => {
    const [turnos, setTurnos] = useState<TurnoLiberado[]>([]);
    const [fechado, setFechado] = useState(() => jaViuAgora(currentUser.id));

    useEffect(() => {
        if (fechado) return;
        let cancelado = false;
        buscarTurnosAbertos(currentUser.id).then(lista => { if (!cancelado) setTurnos(lista); });
        return () => { cancelado = true; };
    }, [currentUser.id, fechado]);

    if (fechado || !turnos.length) return null;

    const fechar = () => {
        try {
            window.sessionStorage.setItem(chave(currentUser.id), '1');
        } catch {
            // Sem armazenamento: volta a aparecer na próxima vez, sem prejuízo
        }
        setFechado(true);
    };

    const prazo = turnos.reduce((menor, t) => (t.liberado_ate < menor ? t.liberado_ate : menor), turnos[0].liberado_ate);
    const setores = [...new Set(turnos.map(t => getSectorName(t.setor_id) ?? 'Sem setor'))].join(' e ');

    // Agrupa por dia: "02/10 (sex) · Manhã e Tarde"
    const porDia = new Map<string, string[]>();
    turnos.forEach(t => porDia.set(t.data_dia, [...(porDia.get(t.data_dia) ?? []), t.turno]));

    return (
        <div className="fixed inset-0 bg-black bg-opacity-60 z-50 flex justify-center items-center p-4" aria-modal="true" role="dialog" aria-labelledby="liberacao-titulo">
            <div className="bg-pmp-surface dark:bg-dark-pmp-surface rounded-2xl shadow-xl w-full max-w-md max-h-[90vh] overflow-y-auto p-6 sm:p-8">
                <h2 id="liberacao-titulo" className="text-2xl font-bold text-pmp-text-primary dark:text-dark-pmp-text-primary mb-2">
                    Plantões pendentes da {setores}
                </h2>
                <p className="text-sm leading-relaxed text-pmp-text-secondary dark:text-dark-pmp-text-secondary">
                    Se você fez algum destes plantões e não bateu o ponto, lance agora: entre no setor,
                    escolha a data do plantão e toque em <strong>Bater Ponto</strong>.
                </p>

                <p className="mt-4 p-3 rounded-xl border-2 border-amber-400 dark:border-amber-500/60 bg-amber-50 dark:bg-amber-500/10 text-sm text-amber-900 dark:text-amber-100">
                    <strong>Prazo: até {formatDateBR(prazo)}.</strong> Depois disso, só com justificativa, pelo
                    "Esqueci de bater o ponto" em Meus Pontos, e a administração aprova ou recusa.
                </p>

                <p className="mt-4 mb-2 text-sm font-semibold text-pmp-text-primary dark:text-dark-pmp-text-primary">
                    Ainda com vaga ({turnos.length} {turnos.length === 1 ? 'turno' : 'turnos'}):
                </p>
                <ul className="space-y-1.5 text-sm text-pmp-text-primary dark:text-dark-pmp-text-primary">
                    {[...porDia.entries()].map(([dia, lista]) => (
                        <li key={dia} className="flex justify-between gap-3 px-3 py-2 rounded-lg bg-slate-100 dark:bg-slate-700/40">
                            <span className="font-semibold">{diaCurto(dia)}</span>
                            <span className="text-pmp-text-secondary dark:text-dark-pmp-text-secondary">{lista.join(' e ')}</span>
                        </li>
                    ))}
                </ul>

                <p className="mt-4 text-xs text-pmp-text-secondary dark:text-dark-pmp-text-secondary">
                    Lance só os plantões que você realmente fez: o ponto entra no pagamento e fica marcado como lançado depois.
                    Quando um turno completa as vagas, ele sai da lista.
                </p>

                <button
                    type="button"
                    onClick={fechar}
                    className="mt-5 w-full min-h-[44px] px-5 rounded-lg text-sm font-bold text-white bg-pmp-primary hover:bg-pmp-primary-dark transition-colors"
                >
                    Entendi
                </button>
            </div>
        </div>
    );
};

export default LiberacaoAviso;
