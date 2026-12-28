---
name: atualizar-dsh
description: Use quando for atualizar o DSH para uma versão nova, quando uma verificação semanal avisar que saiu versão, quando plugins pararem de carregar depois de uma atualização, ou quando a virada precisar ser aplicada de dentro do container. Inclui os sintomas "auditor não encontrado", "Cannot connect to Podman" e página que não volta após o reinício.
---

# Atualizar o DSH sem quebrar o perfil

## Princípio

O DSH só descobre que um plugin é incompatível no momento de compor o perfil, e
compõe no boot. Uma atualização feita direto instala a versão nova, reinicia e
descobre ali que o mercado, as notificações e outros plugins sumiram. Por isso a
atualização tem duas fases: preparar numa cópia isolada, depois virar.

Nada de instalar antes de o ensaio passar. O script já faz as duas coisas, mas a
fase de preparo é a que dá segurança.

## Comandos

No terminal do host (Windows ou WSL), de fora do DSH:

```bash
# preparar (não altera nada na instalação em uso)
bash /root/Ambiente/bin/atualizar-dsh.sh

# aplicar, precisa rodar FORA do processo do DSH
podman exec -it deepseek-harness bash /root/Ambiente/bin/atualizar-dsh.sh --aplicar
```

O container se chama `deepseek-harness`. `$(hostname)` dentro do container é um
identificador que muda quando o container é recriado, então use o nome do
container nos comandos do host.

Sem versão, o script segue o canal da versão instalada: pré-lançamento usa `next`,
versão estável usa `latest`. Aceita `--canal next|latest`, uma versão explícita como
`0.4.0-rc.1`, e `--forcar` para virar mesmo com plugin bloqueado.

Antes de tratar um pedido como versão estável, confira os canais no npm
(`npm view @deepseek-ai/dsh dist-tags`). Na virada de 27/12/2026, o pedido
"saiu a 4.0" era a `0.4.0-rc.1`: não havia `4.0.0` publicada e `latest` e
`next` apontavam para esse rc. Versão alvo se confirma no registro, não no
nome falado.

### Pelo agente, dentro do container

O container não tem `podman`. O agente prepara normalmente, com o mesmo comando,
e aplica pelo vigia do Windows, que roda na máquina física. O passo a passo está
em "Aplicar pelo agente (dentro do container)".

## As fases do script

| Fase | O que faz | O que conferir |
|---|---|---|
| 1 | Pré-checagem: node, npm, perfil, espaço em `/tmp` | espaço acima de 4 GB |
| 2 | Resolve a versão pelo canal e compara com a instalada | versão alvo faz sentido |
| 3 | Audita os bundles do perfil contra o alvo | lista de BLOQUEADO |
| 4 | Copia o `DSH_HOME`, instala o alvo em `/tmp`, compõe e sobe na 3099 | "a instância de ensaio respondeu" |
| 5 | Veredito, plano de plugins e ramos próprios do fork | quantos bloqueiam, para onde subir e quais ramos precisam migrar |
| 6 | Com `--aplicar`: backup, instala, confere e reinicia | versão no ar e página respondendo |

`--aplicar` não pula as fases 1 a 5. Ele refaz a auditoria e o ensaio completo
antes de fazer o backup. Na atualização de 0.3.0-rc.1 para 0.3.0-rc.4 isso levou
cerca de 2 min 30 s, e a versão antiga ficou no ar quase todo o tempo. Se parecer
que travou, confira:

```bash
ps -eo pid,etime,cmd | grep -E 'atualizar-dsh|npm install'
ls -ld /tmp/dsh-atualizador-*
```

Só conclua que falhou quando o processo sumir sem a versão nova no ar.

## Antes da virada: resolver os bloqueados

A auditoria da fase 3 separa dois tipos de bloqueio. Tratar cada um no lugar
certo vale mais que forçar a virada.

- **Versão publicada que aceita o alvo:** edite a dependência em
  `profiles/<perfil>/package.json` e rode `pnpm install` nesse diretório.
  Faça backup de `package.json` e `pnpm-lock.yaml` antes. Não use
  `remove_bundle` nem instalação forçada pelo `plugin_manager` para trocar
  versão de bundle: os dois apagam a configuração do plugin em
  `cordis.patch.yml`. O `pnpm install` pode acrescentar entradas em
  `minimumReleaseAgeExclude` no `pnpm-workspace.yaml` e relatar avisos de
  peer; o que vale é o código de saída 0 e as versões conferidas em
  `node_modules/<pacote>/package.json`. Na virada para a 0.4.0-rc.1 foram
  cinco assim (rewind, config-manager, dshmarket, notify-me e
  archive-manager), e o ensaio seguinte mostrou zero bloqueados.
- **Plugin que só aceita o DSH novo:** ele fica inativo até a virada, e isso
  é esperado. Se a operação for abortada antes de aplicar, volte a
  dependência anterior no `package.json` do perfil e rode `pnpm install` de
  novo, senão o perfil fica com um plugin recusado pela versão antiga.
- **Plugin local (`link:`) com faixa velha:** alargue `engines.dsh` para
  cobrir a versão antiga e a nova (na virada da 0.4.0-rc.1,
  `>=0.3.0-rc.4 <0.5.0-0`), rode os testes do plugin e só commite depois de
  conferir o plugin no ar na versão nova. Antes de alargar, leia os guias de
  atualização do tarball alvo (`docs/upgrade-guide/README.md` no pacote
  `@deepseek-ai/dsh@<alvo>`, pastas de `v<versao-atual>` até a véspera do
  alvo) e procure no código do plugin as superfícies removidas ou renomeadas
  que eles citam. Faixa declarada velha com código que não usa nada do que
  mudou é declaração atrasada; uso de superfície removida exige migração.

## Aplicar pelo agente (dentro do container)

### 1. Conferir o caminho até o Podman

O agente dispara scripts no Windows com `/root/Ambiente/bin/win-exec <arquivo.ps1> <timeout>`.
O vigia executa PowerShell no usuário do Windows e tem timeout de 600 s.

Antes de agendar a virada, confira que o Podman de lá responde e enxerga o
container:

```powershell
wsl.exe -d podman-machine-default -u root -- podman ps --format '{{.Names}} {{.Status}}'
```

O esperado é ver `deepseek-harness` e `dsh-ponte`. Use `-u root`: o usuário
`user` da distro avisa que `/` não é shared mount e não enxerga os containers
rootful.

O `podman.exe` do Windows pode falhar com `Cannot connect to Podman ... 127.0.0.1:49852 ... refused`
mesmo com `podman machine list` dizendo `Currently running`. Isso é o túnel que
caiu, não o container. Não insista nele; use o caminho `wsl.exe` acima.

### 2. Agendar um worker destacado

O `--aplicar` mata o DSH que está servindo a conversa. Um `win-exec` que espera
o resultado morre junto, e o turno fica sem resposta. Por isso:

1. Envie ao Windows um script que só inicia um worker destacado
   (`Start-Process powershell.exe -WindowStyle Hidden -PassThru`) e volta. Esse
   script retorna em poucos segundos.
2. O worker dorme 60 s (tempo para a resposta final chegar ao navegador), roda o
   `podman exec` pelo `wsl.exe` e grava a saída num arquivo novo na pasta `DSH`
   do perfil do Windows (`$env:USERPROFILE\DSH`), que espelha
   `/root/Ambiente/entregas/`.
3. Responda ao usuário na mesma hora: a página vai cair, aguarde cerca de 3
   minutos e recarregue.

Não grave a saída num arquivo de nome fixo que já existe na pasta compartilhada.
A `dsh-ponte` não sobrescreve arquivo com o mesmo nome e conteúdo diferente dos
dois lados. Foi o que aconteceu com `atualizacao-dsh.txt`: o Windows ficou com o
log completo de 3920 bytes e o container ficou só com o cabeçalho de 71 bytes.
Use um nome único, como `atualizacao-dsh-<AAAAMMDD-HHMMSS>.txt`.

Modelo do script para `/root/Ambiente/bin/win-exec ... 40` (troque `VERSAO`):

```powershell
$ErrorActionPreference = 'Stop'
$worker = @'
$ErrorActionPreference = 'Continue'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$log = Join-Path $env:USERPROFILE ("DSH\atualizacao-dsh-" + $stamp + ".txt")
Start-Sleep -Seconds 60
$saida = & wsl.exe -d podman-machine-default -u root -- podman exec deepseek-harness `
  bash /root/Ambiente/dsh-atualizador/atualizar-dsh.sh VERSAO --aplicar 2>&1 | Out-String
$code = $LASTEXITCODE
[System.IO.File]::WriteAllText($log, $saida + "`n=== fim exit=$code ===`n", (New-Object System.Text.UTF8Encoding($false)))
exit $code
'@
$tmp = Join-Path $env:TEMP ("dsh-aplicar-" + [guid]::NewGuid().ToString('N') + ".ps1")
[System.IO.File]::WriteAllText($tmp, $worker, (New-Object System.Text.UTF8Encoding($true)))
$proc = Start-Process powershell.exe -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',('"' + $tmp + '"')) -WindowStyle Hidden -PassThru
Write-Output ("worker pid=" + $proc.Id)
Start-Sleep -Milliseconds 800
if ($proc.HasExited) { Write-Output ("EXITED cedo exit=" + $proc.ExitCode) } else { Write-Output 'worker rodando' }
```

No PowerShell, não use `$pid` como nome de variável: é reservada e não pode
receber atribuição. Se o worker não voltar em 10 minutos, veja se ele ainda
existe e leia o log no próprio Windows com um `win-exec`
(`Get-Content <arquivo> -Tail 60`).

### 3. Conferir depois da virada

Assim que a página voltar e o usuário responder, confirme com as saídas cruas:

```bash
/usr/local/bin/dsh --version
ps -eo pid,ppid,etime,cmd | grep '/usr/local/bin/dsh web' | grep -v grep
ls -lt /root/dsh-backup-*.tar.gz | head -3
/usr/local/bin/dsh --profile web --dump-config > /tmp/dump-pos.txt 2>&1; echo $?
grep -c 'skipping profile bundle\|disabling profile plugin' /tmp/dump-pos.txt || true
```

O esperado: versão igual ao alvo, processo novo (tempo de execução pequeno),
backup novo em `/root/dsh-backup-<versao-antiga>-<data>.tar.gz`, dump com código 0
e zero linhas de bundle recusado. O log do worker também deve terminar com
`=== fim exit=0 ===`.

Logo depois da virada, um `--version` pode responder 127 com
`/usr/local/bin/dsh: No such file or directory` na primeira tentativa, com o
atalho ainda assentando. Não conclua falha por isso: leia o fim do log do
worker e o `npm list -g`, confira `ls -la /usr/local/bin/dsh` e repita a
checagem. Procure o processo novo pelo pid que o log anuncia, não por
`ps ... | head`, que corta a lista e pode mostrar só processo velho. O log
em `entregas/` pode voltar com acentos embaralhados; a estrutura e a linha
de saída continuam legíveis e são o que importa.

Para conferir um plugin local no ar, o caminho direto pela porta 3079 pode
devolver `401 unauthorized` na portaria do próprio DSH mesmo com o token
certo, e isso não é falha do plugin. Teste a rota via proxy 3080 com o
Basic Auth do ambiente (usuário e senha em `PROXY_USERNAME` e
`PROXY_PASSWORD` de `/proc/1/environ`, sem imprimir os valores). Uma rota
`/health` que devolve 200 com a versão do plugin prova o plugin montado na
versão nova.

## Ramos próprios do deepseek-harness

O DSH é um projeto de fora, mas o fork na conta Markus
(`markus-aiassistant-gustassou/deepseek-harness`) tem ramos com correções
nossas. Quando sai uma versão nova, esses ramos não vão sozinhos para ela.
Na fase 5 do preparo, depois do bloco de plugins bloqueados, o script roda
`node lib/ramos.mjs listar <versao-alvo>` e imprime um trecho "Ramos próprios
no fork", dizendo, para cada ramo fora de `master` e `main`, o sha curto, a
data, quantos commits próprios ele tem e se "já está no alvo" ou "precisa
migrar".

Os dois comandos, chamados à parte:

```bash
# lista os ramos próprios e diz quais precisam migrar
node /root/Ambiente/dsh-atualizador/lib/ramos.mjs listar 0.4.0-rc.1

# reaplica os commits próprios do ramo sobre a versão alvo (um ramo ou todos)
node /root/Ambiente/dsh-atualizador/lib/ramos.mjs migrar 0.4.0-rc.1 fix/commentary-as-reasoning
```

- `listar` só consulta: pergunta ao GitHub quais ramos existem no fork e
  compara cada um com a tag `dsh-v<alvo>` e com o master do upstream. Sem token
  em `/root/Ambiente/.gh-token.json` ou sem rede, imprime um aviso e sai com
  código 0, sem interromper o preparo.
- `migrar` faz um clone descartável em `/tmp`, baixa a tag `dsh-v<alvo>` do
  upstream e, para cada ramo (ou só o ramo informado), aplica os commits
  próprios sobre a tag, um por um, numa branch local
  `migracao/<ramo>-<alvo>`. Com sucesso, imprime o comando exato de push.
  Num conflito, lista os arquivos em conflito e para aquele ramo (código 2); o
  clone fica em `/tmp` para inspeção.

`migrar` **não publica nada**: não faz push e não abre pull request. Ele só
monta o ramo migrado num clone temporário. Para publicar, rode o comando que o
script imprime, com o cabeçalho de git da skill `github-markus` (o mesmo que o
script usa, com a chave SSH e as opções de `GIT_SSH_COMMAND`). O comando tem a
forma `git -C <clone> push origin HEAD:refs/heads/migracao/<ramo>-<alvo>`.
Se o ramo for publicado com outro nome, como o
`fix/commentary-as-reasoning-0.4.0`, troque o destino do push.

Depois do push, confira os hashes, como antes de declarar qualquer envio:

```bash
git -C <clone> rev-parse HEAD
git -C <clone> ls-remote origin refs/heads/<ramo-publicado>
```

Os dois valores precisam ser iguais. Com o mesmo hash, o ramo está no fork e
pode abrir o pull request para o upstream.

Exemplo real: o ramo `fix/commentary-as-reasoning` (correção do modo de
pensamento do Muse Ember) foi migrado para a 0.4.0-rc.1 pelo `migrar` e o ramo
publicado no fork ficou `fix/commentary-as-reasoning-0.4.0`.

## Armadilhas que já custaram tempo

- **Atalho em `bin` é symlink.** `/root/Ambiente/bin/atualizar-dsh.sh` aponta para
  `/root/Ambiente/dsh-atualizador/atualizar-dsh.sh`. As versões antigas calculavam
  `AQUI` sem `readlink -f` e falhavam com
  `auditor não encontrado: /root/Ambiente/bin/lib/npm-info.mjs`. Já corrigido nos
  dois scripts; se o erro reaparecer, chame pelo caminho real ou corrija o `AQUI`.
- **`podman.exe` do Windows pode ficar sem túnel.** `podman machine list` mostra
  `Currently running`, mas a conexão em `127.0.0.1:49852` recusa. Pela WSL, com
  `-u root`, o `podman ps` funciona. Confira antes de disparar.
- **Atalhos de plugin local quebram na cópia.** `link:` vira atalho relativo e sai
  apontando para a pasta errada quando o `DSH_HOME` muda de lugar. O script religa
  os atalhos; se fizer na mão, reconte os quebrados antes de compor.
- **Faixa semver precisa de `includePrerelease`.** O DSH aceita rc; sem a opção,
  `semver.satisfies` reprova toda versão pré-lançada e o diagnóstico mente.
- **`plugin_manager` tem duas ações.** `set_plugin` aponta para uma entrada montada
  (`include:<rowId>`); `set_bundle` aponta para o nome do pacote do bundle. Bundle
  recusado por versão não monta row, então só `set_bundle` funciona, ligando e
  desligando para remontar.
- **O reinício não pode vir de dentro.** Derrubar o DSH de dentro de uma conversa
  fecha o turno como interrompido. Por isso `--aplicar` recusa quando detecta que
  está dentro do processo, e o agente usa o worker destacado.
- **`podman restart` é pior que reiniciar o DSH.** Se a versão nova não subir, o
  script de entrada do container desiste e o container para. O script derruba só o
  DSH e deixa o container de pé, então dá para entrar com `podman exec` e voltar.
- **Plugin sem versão compatível existe.** Antes de forçar, confira se o autor
  publicou algo; se não publicou, deixe desligado. Isenção de versão é aceitar
  risco, não consertar.
- **Perfil pode resolver outra cópia.** Se a versão auditada não bater com a que o
  DSH mostra, confira o destino do atalho em `profiles/<perfil>/node_modules`.
- **Aviso "ponte sem sinal" no `win-exec` não é falha.** O ajudante avisa
  quando o resultado mais recente na pasta passa de 6 horas, mas o comando
  ainda executa e volta pelo vigia. Julgue pelo resultado que volta (código
  de saída e saída esperada), não pelo aviso.
- **Aviso de scripts de instalação no `npm install -g` não manda reinstalar.**
  Na 0.4.0-rc.1 o npm avisou que quatro pacotes têm scripts ainda não
  cobertos por `allowScripts` e a virada concluiu bem mesmo assim. Rode de
  novo com permissão de scripts só se houver evidência de que algo não subiu
  por causa disso.

## Volta

```bash
podman exec -it deepseek-harness bash /root/Ambiente/bin/voltar-dsh.sh 0.3.0-rc.1
```

O `voltar-dsh.sh` pergunta confirmação no terminal (`s`/`S`/`sim`), então precisa
de um terminal interativo (`-it`). O backup de cada virada fica em
`/root/dsh-backup-<versao>-<data>.tar.gz`. O formato das sessões é o mesmo
desde a linha 0.2.2, então voltar não perde histórico de sessões. Mas a
0.4.0 migrou os domínios `workspace` e `schedule` para a versão 3 de
armazenamento, e uma versão anterior recusa o arquivo já reescrito. Se a
versão nova chegou a rodar e gravar esses dados, voltar só o binário não
basta: restaure o backup do `DSH_HOME` da virada.

## Ao terminar, reporte

Versão anterior e nova, quantos bundles foram auditados, quais bloquearam e o que
foi feito com cada um, se o ensaio subiu, e o estado depois da virada: versão no ar,
bundles ativos, plugins que ficaram de fora, o caminho do backup e o log da virada.
