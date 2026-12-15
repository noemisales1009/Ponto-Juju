# Ponto Kids

Aplicativo de ponto dos médicos do hospital: bater o ponto por turno (com GPS), plantões de 12h/18h/24h,
faltas, trocas, pedidos de correção ("Esqueci de bater", justificativa de atraso), ganhos do mês e
relatórios para a administração.

Feito em React + Vite, com os dados no Supabase. As regras que valem dinheiro (horário, GPS, prazos,
quem pode o quê) ficam no banco; os scripts estão na pasta [sql/](sql/).

## Rodar no computador

1. Instale as dependências: `npm install`
2. Copie `.env.example` para `.env.local` e preencha a URL e a chave pública do Supabase
3. Rode: `npm run dev`

Para conferir antes de publicar: `npm run typecheck` e `npm run build`.

## Publicar

O site está em dois endereços, na **Vercel** (ponto-juju.vercel.app, o que os médicos usam) e na **Hostinger**.
Os dois atualizam sozinhos alguns minutos depois de um push para `main` no GitHub.

O aplicativo Android (APK) é montado no PC; veja [apk/LEIA-ME.md](apk/LEIA-ME.md).
