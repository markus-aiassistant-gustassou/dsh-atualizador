---
name: atualizar-dsh
description: Use quando for atualizar o DSH para uma versão nova, quando uma verificação semanal avisar que saiu versão, ou quando plugins pararem de carregar depois de uma atualização. Cobre auditoria de compatibilidade, ensaio isolado numa cópia, virada com backup e reinício, e volta para a versão anterior.
---

# Atualizar o DSH sem quebrar o perfil

## Princípio

O DSH só descobre que um plugin é incompatível no momento de compor o perfil, e
compõe no boot. Uma atualização feita direto instala a versão nova, reinicia e
descobre ali que o mercado, as notificações e outros plugins sumiram. Por isso a
atualização tem duas fases: preparar numa cópia isolada, depois virar.

Nada de instalar antes de o ensaio passar. O script já faz as duas coisas, mas a
fase de preparo é a que dá segurança.

## Comando único

```bash
# preparar (não altera nada na instalação em uso)
bash /root/Ambiente/bin/atualizar-dsh.sh

# aplicar, precisa rodar FORA do processo do DSH
podman exec -it $(hostname) bash /root/Ambiente/bin/atualizar-dsh.sh --aplicar
```

Sem versão, o script segue o canal da versão instalada: pré-lançamento usa `next`,
versão estável usa `latest`. Aceita `--canal next|latest`, uma versão explícita como
`0.4.0-rc.1`, e `--forcar` para virar mesmo com plugin bloqueado.

## As fases do script

| Fase | O que faz | O que conferir |
|---|---|---|
| 1 | Pré-checagem: node, npm, perfil, espaço em `/tmp` | espaço acima de 4 GB |
| 2 | Resolve a versão pelo canal e compara com a instalada | versão alvo faz sentido |
| 3 | Audita os 18 bundles do perfil contra o alvo | lista de BLOQUEADO |
| 4 | Copia o `DSH_HOME`, instala o alvo em `/tmp`, compõe e sobe na 3099 | "a instância de ensaio respondeu" |
| 5 | Veredito e plano de plugins | quantos bloqueiam e para onde subir |
| 6 | Com `--aplicar`: backup, instala, confere e reinicia | versão no ar e página respondendo |

## Armadilhas que já custaram tempo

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
  está dentro do processo.
- **`podman restart` é pior que reiniciar o DSH.** Se a versão nova não subir, o
  script de entrada do container desiste e o container para. O script derruba só o
  DSH e deixa o container de pé, então dá para entrar com `podman exec` e voltar.
- **Plugin sem versão compatível existe.** Antes de forçar, confira se o autor
  publicou algo; se não publicou, deixe desligado. Isenção de versão é aceitar
  risco, não consertar.
- **Perfil pode resolver outra cópia.** Se a versão auditada não bater com a que o
  DSH mostra, confira o destino do atalho em `profiles/<perfil>/node_modules`.

## Volta

```bash
podman exec -it $(hostname) bash /root/Ambiente/bin/voltar-dsh.sh 0.2.2-rc.5
```

O backup de cada virada fica em `/root/dsh-backup-<versao>-<data>.tar.gz`. O
formato das sessões é o mesmo desde a linha 0.2.2, então voltar não perde histórico;
mesmo assim, restaure o backup se a versão nova tiver gravado dados de plugin.

## Ao terminar, reporte

Versão anterior e nova, quantos bundles foram auditados, quais bloquearam e o que
foi feito com cada um, se o ensaio subiu, e o estado depois da virada: versão no ar,
bundles ativos, plugins que ficaram de fora e o caminho do backup.
