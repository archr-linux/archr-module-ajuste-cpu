# Ajuste automático de CPU

> **Requires archr-launcher with module API 3, from the next ArchR release.**
> Precisa do archr-launcher com a API 3 de módulos, da próxima versão do
> ArchR; launchers com a API 2 recusam o módulo.

Módulo oficial do archr-launcher (API 3, bash + jq, daemon). Aprende, jogo a
jogo, o menor teto de frequência da CPU em que o emulador não chega ao limite
da CPU, e economiza bateria com ele. É uma heurística de ocupação da CPU, não
uma contagem de quadros. Só a CPU e só naquela abertura: nunca a GPU, a
memória ou o seu ajuste de governador.

Como aprende:

- antes de cada jogo responde ao `launch.before` com o teto que está testando
  (`cpu_max_khz`, um dos `cpu.opps` do `initialize`);
- na volta, o `game.ended` traz a medida do `archr-perf-probe` (ocupação da
  thread mais ocupada do emulador, segundos no limite, corrente da bateria);
- folga clara (p95 abaixo de 75 % e menos de 1 % do tempo no limite): desce um
  degrau; no limite (p95 de 92 % ou 2 s ou mais no limite): sobe um e marca
  o piso; três sessões estáveis no mesmo teto: "aprendido". Um jogo
  aprendido que chegar ao limite volta um degrau;
- sessões com menos de 90 s ativos (os segundos abaixo de 20 % de ocupação,
  pausa ou menu, não contam), ou mais de três quartos ociosas, não contam;
  N64, PSP, Dreamcast e Saturn, e jogos que chegam ao limite no máximo em
  duas sessões, ficam fora;
- avanço rápido: uma sessão com `perf.fastforward: true` não muda nada (nem
  histórico, nem teto, nem piso); com `perf.fastforward_seconds` (a sonda já
  tirou esses segundos da medida) ela conta, menos se chegou ao limite. Hoje
  a imagem ainda não manda nenhum dos dois: depende da sonda e do launcher;
- o que não é jogo emulado (sem `core`: Ferramentas, como o File Manager;
  `mplayer`, `music`, `moonlight`) não é limitado nem listado;
- toda sessão, contada ou não, soma ao tempo de jogo; os detalhes mostram
  "sessões contadas: N de M", o tempo de jogo e por que a última não contou;
- a economia compara a corrente média da bateria no teto aprendido com a do
  teto mais alto (RK817).

Arquivos: `module.toml`, `main.sh` (o laço JSON-RPC), `tune.jq` (a lógica),
`locales/` (en, pt_BR, es, ru), `icons/` (Lucide 0.468.0), `preview.png` e
`tests/ajuste-cpu.test.sh` (teste no PC: `bash tests/ajuste-cpu.test.sh`).
O aprendizado fica em `games.json`, na pasta de dados do módulo; a abertura
em curso, em `launch` (escrito no `launch.before` sem rodar o jq: o launcher
desliga o módulo 500 ms depois da resposta).

## Mudanças

- **1.1.0**: sessões que se perdiam passam a contar (a 1.0.0 gravava a
  abertura com o jq depois de responder e, num R36S a 600 MHz, levava
  ~450 ms: o launcher a matava antes e o `game.ended` era descartado);
  Ferramentas e players fora da lista; jogo leve com muitos segundos abaixo
  de 20 % conta; duas sessões no limite no teto máximo para ficar "Fora";
  avanço rápido (`fastforward`/`fastforward_seconds`) não estraga o
  aprendizado; tempo de jogo, sessões contadas de todas e o motivo da
  última nos detalhes.
- **1.0.0**: primeira versão.

Guia completo: `docs/modulos.md`, seção 9, no repositório do
[archr-launcher](https://github.com/archr-linux/archr-launcher).

*Learns, game by game, the lowest CPU ceiling at which the emulator stays
clear of the CPU's limit, and saves battery with it. Daemon, bash + jq,
API 3; asks only for `hooks = ["launch"]` and `system = ["cpu-tune"]`.*

## Publicar uma versão

Suba `version` no `module.toml`, faça o commit e crie a tag `v<versão>`; o
pacote sai da própria tag:

```
git archive --format=tar.gz --prefix=ajuste-cpu/ -o ../ajuste-cpu-<versão>.tar.gz v<versão>
```

Release `v<versão>` com três assets: o `.tar.gz`, `module.toml` e
`preview.png` (640×480).
