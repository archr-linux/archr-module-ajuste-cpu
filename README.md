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

A lista mostra em que fase cada jogo está: "Aprendendo" enquanto o módulo
ainda procura o teto (desce ou sobe um degrau); "1 de 3" e "2 de 3" para as
sessões estáveis no teto achado; depois o selo "Aprendido" com o teto
embaixo (e a economia, quando há medida). Quem chega ao limite e sobe um
degrau volta a "Aprendendo".

### Exportar e importar

Em **Exportar e importar** (fim da página), o que foi aprendido vai para
um arquivo e volta depois de reinstalar o sistema. As duas ações pedem
confirmação.

- **Exportar** grava `ajuste-cpu.json` (o conteúdo do `games.json`, com
  `module`, `format: 1`, a versão, a data, o aparelho e os `cpu.opps`) em
  `/storage/roms/ajuste-cpu/` quando o módulo pode escrever ali; se não,
  na pasta de dados dele (`/storage/.config/archr-launcher/module-data/ajuste-cpu/`,
  no compartilhamento de rede `config`). Hoje o launcher não dá a nenhum
  módulo escrita fora da própria pasta (`write` é reservada), então o arquivo
  vai para a pasta de dados; o aviso diz qual dos dois. Sem nada aprendido,
  nada é gravado (uma exportação logo depois de reinstalar não apaga a boa).
- **Importar** lê o mais novo de `/storage/roms/ajuste-cpu/ajuste-cpu.json`
  (compartilhamento `games-roms`; por isso o módulo pede `read = ["roms"]`,
  só leitura) e `ajuste-cpu.json` na pasta de dados. Arquivo com mais de
  1 MiB ou mais de 2000 jogos, que não é JSON, de outro módulo ou de outro
  `format` é recusado sem mexer em nada. Cada jogo é conferido campo a
  campo e refeito só com os campos que o módulo conhece; o que falha, o que
  não é jogo emulado e o que tem um teto que esta CPU não tem (exportação de
  outro aparelho) é ignorado, um por um. O id de cada jogo é refeito a partir
  da chave, como no `launch.before`.
- **Regra da junção**, por sistema + caminho do jogo (`system` e
  `game_key`): o jogo exportado entra se o jogo não existe aqui; se existe,
  só o substitui quando foi mais longe (aprendido, fora ou sempre no máximo
  vêm antes de aprendendo com sessões contadas, que vem antes de nada
  contado) ou, no mesmo ponto,
  quando mudou depois (`updated`, gravado a cada sessão, Reaprender e
  Sempre no máximo desde a 1.2.0; sem ele conta como o mais antigo). Fora
  isso o jogo daqui fica como está. O tempo de jogo fica o maior dos dois.
  Importar o mesmo arquivo duas vezes não muda nada. O aviso conta novos,
  atualizados, mantidos e ignorados.

A resposta à ação sai antes do trabalho com o arquivo (o launcher espera
1 s); no .22 (R36S clone, 1416 MHz) importar 300 jogos leva ~1,1 s e
exportar ~0,2 s depois da resposta.

Arquivos: `module.toml`, `main.sh` (o laço JSON-RPC), `tune.jq` (a lógica),
`locales/` (en, pt_BR, es, ru), `icons/` (Lucide 0.468.0), `preview.png` e
`tests/ajuste-cpu.test.sh` (teste no PC: `bash tests/ajuste-cpu.test.sh`).
O aprendizado fica em `games.json`, na pasta de dados do módulo; a abertura
em curso, em `launch` (escrito no `launch.before` sem rodar o jq: o launcher
desliga o módulo 500 ms depois da resposta).

## Mudanças

- **1.2.0**: fases claras na lista ("Aprendendo", "1 de 3", "2 de 3",
  "Aprendido" com o teto embaixo, no lugar de "sessão 1 de 3" em todos);
  exportar e importar o aprendizado (`ajuste-cpu.json`), com a junção por
  sistema + caminho do jogo; nova permissão `read = ["roms"]` (só leitura,
  para importar do cartão); `updated` em cada jogo.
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
API 3; asks only for `hooks = ["launch"]`, `system = ["cpu-tune"]` and
`read = ["roms"]` (read only, to import an export from the card).*

## Publicar uma versão

Suba `version` no `module.toml`, faça o commit e crie a tag `v<versão>`; o
pacote sai da própria tag:

```
git archive --format=tar.gz --prefix=ajuste-cpu/ -o ../ajuste-cpu-<versão>.tar.gz v<versão>
```

Release `v<versão>` com três assets: o `.tar.gz`, `module.toml` e
`preview.png` (640×480).
