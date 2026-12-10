import React, { useCallback, useEffect, useState } from 'react';
import { PontoJornada, PontoPedido, User } from '../types';
import { getSectorName } from '../constants';
import {
    JORNADA_ATUALIZADA,
    avisarJornadaAtualizada,
    avisoSaida,
    buscarJornadasAbertas,
    encerrarJornada,
    horarioFim,
    mensagemFimBatido,
    nomeJornada,
    situacaoJornada,
} from '../src/services/jornadaService';
import { buscarMeusPedidos } from '../src/services/pedidoService';
import PedidoModal from './PedidoModal';

interface JornadaAvisoProps {
    currentUser: User;
}

/**
 * Faixa no topo de todas as telas enquanto o médico tem plantão de 12h/24h sem o fim batido.
 *  - em andamento (até 2h depois do fim previsto): botão "Bater o fim do plantão"
 *  - pendente (passou o prazo): botão "Esqueci de bater o fim", que vira pedido para o admin
 */
const JornadaAviso: React.FC<JornadaAvisoProps> = ({ currentUser }) => {
    const [jornadas, setJornadas] = useState<PontoJornada[]>([]);
    const [pedidosFim, setPedidosFim] = useState<PontoPedido[]>([]);
    const [ocupada, setOcupada] = useState<number | null>(null);
    const [pedidoPara, setPedidoPara] = useState<PontoJornada | null>(null);
    // Muda a cada minuto, para o aviso passar de "em andamento" para "pendente" sozinho
    const [agora, setAgora] = useState(() => new Date());

    const carregar = useCallback(async () => {
        const abertas = await buscarJornadasAbertas(currentUser.id);
        setJornadas(abertas);
        setPedidosFim(abertas.length
            ? (await buscarMeusPedidos(currentUser.id)).filter(p => p.tipo === 'fim' && p.status === 'pendente')
            : []);
        setAgora(new Date());
    }, [currentUser.id]);

    useEffect(() => {
        carregar();
        const relogio = window.setInterval(() => setAgora(new Date()), 60_000);
        const aoVoltar = () => {
            if (document.visibilityState === 'visible') carregar();
        };
        document.addEventListener('visibilitychange', aoVoltar);
        window.addEventListener(JORNADA_ATUALIZADA, carregar);
        return () => {
            window.clearInterval(relogio);
            document.removeEventListener('visibilitychange', aoVoltar);
            window.removeEventListener(JORNADA_ATUALIZADA, carregar);
        };
    }, [carregar]);

    const baterFim = async (jornada: PontoJornada) => {
        if (!window.confirm(avisoSaida(jornada, new Date()))) return;

        setOcupada(jornada.id);
        const resultado = await encerrarJornada(jornada.id);
        setOcupada(null);

        if (resultado.sucesso === false) {
            alert(`❌ ${resultado.erro}`);
            carregar();
            return;
        }
        alert(mensagemFimBatido(resultado.dados));
        avisarJornadaAtualizada();
    };

    if (!jornadas.length) return null;

    return (
        <div className="relative mb-4 space-y-3 no-print">
            {jornadas.map(jornada => {
                const situacao = situacaoJornada(jornada, agora);
                const setor = getSectorName(jornada.setor_id) ?? 'Sem setor';
                const aguardandoAdmin = pedidosFim.some(p => p.jornada_id === jornada.id);
                const pendente = situacao === 'pendente';

                return (
                    <section
                        key={jornada.id}
                        aria-label={nomeJornada(jornada)}
                        className={`p-4 rounded-2xl border-2 shadow-sm ${
                            pendente
                                ? 'border-amber-400 dark:border-amber-500/60 bg-amber-50 dark:bg-amber-500/10'
                                : 'border-pmp-primary/50 dark:border-dark-pmp-primary/50 bg-pmp-surface dark:bg-dark-pmp-surface'
                        }`}
                    >
                        <p className="text-base font-bold text-pmp-text-primary dark:text-dark-pmp-text-primary">
                            {nomeJornada(jornada)} · {setor}
                        </p>
                        <p className="mt-1 text-sm text-pmp-text-secondary dark:text-dark-pmp-text-secondary">
                            {pendente
                                ? aguardandoAdmin
                                    ? 'Você pediu o fim deste plantão. O valor entra no pagamento quando a administração aprovar.'
                                    : 'O fim deste plantão não foi batido. O valor fica pendente até você pedir o fim e a administração aprovar.'
                                : `Em andamento. O fim é às ${horarioFim(jornada)}: bata o fim antes de ir embora.`}
                        </p>

                        {pendente ? (
                            !aguardandoAdmin && (
                                <button
                                    type="button"
                                    onClick={() => setPedidoPara(jornada)}
                                    className="mt-3 w-full sm:w-auto min-h-[44px] px-5 rounded-lg text-sm font-bold text-amber-900 dark:text-amber-200 border border-amber-400 dark:border-amber-500/50 hover:bg-amber-100 dark:hover:bg-amber-500/20 transition-colors"
                                >
                                    Esqueci de bater o fim
                                </button>
                            )
                        ) : (
                            <button
                                type="button"
                                disabled={ocupada !== null}
                                onClick={() => baterFim(jornada)}
                                className="mt-3 w-full sm:w-auto min-h-[44px] px-5 rounded-lg text-sm font-bold text-white bg-pmp-primary hover:bg-pmp-primary-dark disabled:opacity-50 disabled:cursor-not-allowed transition-colors"
                            >
                                {ocupada === jornada.id ? 'Registrando...' : 'Bater o fim do plantão'}
                            </button>
                        )}
                    </section>
                );
            })}

            <PedidoModal
                isOpen={pedidoPara !== null}
                onClose={() => setPedidoPara(null)}
                onSent={() => {
                    alert('✅ Pedido enviado. O valor do plantão entra no pagamento quando a administração aprovar.');
                    carregar();
                }}
                jornadaFim={pedidoPara}
            />
        </div>
    );
};

export default JornadaAviso;
