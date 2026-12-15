import React, { useEffect, useState } from 'react';
import { User } from '../types';
import { getSectorName } from '../constants';
import { formatDateBR } from '../utils/date';
import { TurnoLiberado, buscarTurnosAbertos } from '../src/services/liberacaoService';

interface LiberacaoAvisoProps {
    currentUser: User;
}

const MESES = ['janeiro', 'fevereiro', 'março', 'abril', 'maio', 'junho', 'julho', 'agosto', 'setembro', 'outubro', 'novembro', 'dezembro'];

/** ["a", "b", "c"] -> "a, b e c" */
const juntar = (itens: string[]): string =>
    itens.length > 1 ? `${itens.slice(0, -1).join(', ')} e ${itens[itens.length - 1]}` : itens[0] ?? '';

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
 * Aviso ao abrir o app: há plantões passados liberados para lançar direto, até o prazo.
 * Só o recado, sem a lista de datas (pedido da Noemi). Só aparece se ainda houver turno com vaga
 * em que o médico não está.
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
    // Meses dos turnos liberados, em ordem: "outubro e novembro"
    const meses = juntar([...new Set([...turnos].sort((a, b) => a.data_dia.localeCompare(b.data_dia))
        .map(t => MESES[Number(t.data_dia.slice(5, 7)) - 1]))]);

    return (
        <div className="fixed inset-0 bg-black bg-opacity-60 z-50 flex justify-center items-center p-4" aria-modal="true" role="dialog" aria-labelledby="liberacao-titulo">
            <div className="bg-pmp-surface dark:bg-dark-pmp-surface rounded-2xl shadow-xl w-full max-w-md max-h-[90vh] overflow-y-auto p-6 sm:p-8">
                <h2 id="liberacao-titulo" className="text-2xl font-bold text-pmp-text-primary dark:text-dark-pmp-text-primary mb-2">
                    Ficou algum plantão sem ponto?
                </h2>
                <p className="text-sm leading-relaxed text-pmp-text-secondary dark:text-dark-pmp-text-secondary">
                    Os plantões de {meses} da {setores} estão liberados. Para lançar, entre na {setores},
                    escolha a data do plantão e toque em <strong>Bater Ponto</strong>.
                </p>

                <p className="mt-4 p-3 rounded-xl border-2 border-amber-400 dark:border-amber-500/60 bg-amber-50 dark:bg-amber-500/10 text-sm text-amber-900 dark:text-amber-100">
                    <strong>Lance até {formatDateBR(prazo).slice(0, 5)}.</strong> Depois disso, só pelo
                    "Esqueci de bater o ponto", em Meus Pontos, com justificativa e aprovação da administração.
                </p>

                <p className="mt-4 text-xs text-pmp-text-secondary dark:text-dark-pmp-text-secondary">
                    Lance só os plantões que você fez. Eles entram no pagamento, marcados como lançados depois.
                    Se o turno já estiver com todas as vagas preenchidas, não dá para lançar.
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
