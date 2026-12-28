# dsh-atualizador

Atualiza o DeepSeek Harness (DSH) sem derrubar o perfil. Prepara numa cópia
isolada, mostra o que vai quebrar e só aplica com o seu ok, de fora do DSH.

## Por que existe

O DSH só descobre que um plugin é incompatível quando compõe o perfil, e compõe
no boot. Atualizar direto instala a versão nova, reinicia e só então mostra que o
mercado, as notificações e outros plugins sumiram. Na atualização de 0.2.2-rc.5
para 0.3.0-rc.1 isso teria desligado quatro plugins de uma vez.

Este projeto separa a atualização em duas fases: **preparar** e **aplicar**.

## Uso

```bash
# preparar: não altera nada na instalação em uso
bash /root/Ambiente/bin/atualizar-dsh.sh

# aplicar: precisa rodar de fora do DSH
podman exec -it deepseek-harness bash /root/Ambiente/bin/atualizar-dsh.sh --aplicar
```

Sem versão, segue o canal da versão instalada: pré-lançamento usa `next`, versão
estável usa `latest`.

O container se chama `deepseek-harness`. Quando o agente está dentro do container,
ele aplica pelo vigia do Windows e pela WSL, como a skill explica.

| Opção | Efeito |
|---|---|
| `0.4.0-rc.1` | versão explícita |
| `--canal next\|latest` | força o canal |
| `--aplicar` | instala, confere e reinicia |
| `--forcar` | aplica mesmo com plugin bloqueado |
| `-h` | ajuda |

## O que a fase de preparo faz

1. Confere node, npm, perfil e espaço em `/tmp`.
2. Resolve a versão pelo canal e compara com a instalada.
3. Audita cada bundle do perfil contra a versão alvo, usando as faixas que o
   plugin declara (`engines.dsh` ou dependências de par do DSH), com
   pré-lançamentos liberados, igual ao DSH.
4. Copia o `DSH_HOME`, religa os atalhos de plugins locais que quebram na cópia,
   instala a versão alvo em `/tmp`, compõe o perfil e sobe a instância de ensaio
   numa porta alternativa.
5. Emite o veredito: quantos plugins bloqueiam e para que versão subir cada um,
   e lista os ramos próprios do fork do deepseek-harness (os que já estão no
   alvo e os que precisam migrar).

Nada disso toca na instalação real. O temporário é apagado ao sair.

## O que a fase de aplicar faz

Recusa rodar de dentro do DSH, porque derrubar o processo fecharia o turno da
conversa. Quando roda de fora, ele repete antes as fases 1 a 5 (auditoria e
ensaio), o que leva alguns minutos; a versão antiga segue no ar até o backup:

1. Faz backup do `DSH_HOME` em `/root/dsh-backup-<versao>-<data>.tar.gz`.
2. Instala a versão fixa com `npm install -g`.
3. Confere a composição real antes de reiniciar e aborta se aparecerem mais
   bloqueios do que a auditoria previu.
4. Derruba só o DSH e sobe de novo, deixando o container de pé, para que ainda dê
   para entrar com `podman exec` e voltar.

## Migrar ramos próprios do deepseek-harness

O fork `markus-aiassistant-gustassou/deepseek-harness` tem ramos com correções
nossas. Para reaplicá-los numa versão nova, à parte do preparo:

```bash
# lista os ramos próprios e diz quais precisam migrar
node /root/Ambiente/dsh-atualizador/lib/ramos.mjs listar 0.4.0-rc.1

# reaplica os commits próprios sobre a versão alvo (um ramo ou todos)
node /root/Ambiente/dsh-atualizador/lib/ramos.mjs migrar 0.4.0-rc.1 fix/commentary-as-reasoning
```

`listar` só consulta e sai com código 0. `migrar` trabalha num clone
descartável em `/tmp`, cria a branch `migracao/<ramo>-<alvo>` e imprime o
comando de push, mas **não publica nada**: não faz push e não abre pull request.
Um conflito para o ramo e deixa o clone em `/tmp` para inspeção.

## Volta

```bash
podman exec -it deepseek-harness bash /root/Ambiente/bin/voltar-dsh.sh 0.2.2-rc.5
```

O formato das sessões é o mesmo desde a linha 0.2.2, então voltar não perde
histórico. O backup existe para o caso de a versão nova gravar dados de plugin.

## A skill

O diretório `skill/` é a skill `atualizar-dsh`, instalada em `~/.dsh/skills` por
atalho. Ela ensina o agente a conduzir o processo, com as armadilhas que já
custaram tempo: atalhos relativos quebrados na cópia, faixa semver com
pré-lançamento, `set_bundle` contra `set_plugin`, e o reinício que não pode vir de
dentro.

Há também uma tarefa agendada semanal que confere o npm e, se houver versão nova,
roda a fase de preparo e reporta, sem aplicar.

## Estrutura

| Caminho | Papel |
|---|---|
| `atualizar-dsh.sh` | script principal |
| `voltar-dsh.sh` | reinstala uma versão e reinicia |
| `lib/npm-info.mjs` | consulta de versão e auditoria de compatibilidade |
| `lib/guarda.sh` | descobre o pid do DSH e se o script está dentro dele |
| `lib/ramos.mjs` | lista os ramos próprios do fork e migra para a versão alvo |
| `skill/SKILL.md` | a skill |
