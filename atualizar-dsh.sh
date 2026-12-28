#!/usr/bin/env bash
# atualizar-dsh.sh — prepara e, com --aplicar, executa a atualização do DSH.
#
# Modo preparo (padrão): não muda nada na instalação real. Faz a auditoria de
# compatibilidade dos plugins do perfil e um ensaio completo numa cópia isolada
# do DSH_HOME, com a versão alvo instalada à parte. Termina com um veredito.
#
# Modo aplicar (--aplicar): exige que o script corra FORA do processo do DSH
# (via `podman exec`), porque ele precisa derrubar e subir o DSH. Faz backup,
# instala a versão, confere a composição e reinicia.
#
# Uso:
#   atualizar-dsh.sh [versão] [--aplicar] [--forcar] [--canal next|latest]
#
# Sem versão: descobre a versão nova no canal (next para pré-lançamento, latest
# para a linha estável).

set -uo pipefail

AQUI="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
LIB="$AQUI/lib/npm-info.mjs"

DSH_HOME="${DSH_HOME:-/root/.dsh}"
PERFIL="${DSH_PROFILE:-web}"
BIN="${DSH_BIN:-/usr/local/bin/dsh}"
NODE="${DSH_NODE:-/usr/local/bin/node}"
NPM="${DSH_NPM:-/usr/local/bin/npm}"
DIR_PERFIL="$DSH_HOME/profiles/$PERFIL"
PORTA_ENSAIO=3099
CONTAINER="${DSH_CONTAINER:-deepseek-harness}"

ALVO=""
CANAL=""
APLICAR=0
FORCAR=0
TMP=""
PID_ENSAIO=""

verde() { printf '\033[32m%s\033[0m\n' "$*"; }
amarelo() { printf '\033[33m%s\033[0m\n' "$*"; }
vermelho() { printf '\033[31m%s\033[0m\n' "$*"; }
titulo() { printf '\n== %s\n' "$*"; }

uso() {
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
  exit "${1:-0}"
}

limpar() {
  if [ -n "${PID_ENSAIO:-}" ] && [ -d "/proc/$PID_ENSAIO" ]; then
    kill "$PID_ENSAIO" 2>/dev/null || true
  fi
  if [ -n "${TMP:-}" ] && [ -d "$TMP" ] && [ "${TMP#/tmp/}" != "$TMP" ]; then
    rm -rf "$TMP"
  fi
}
trap limpar EXIT INT TERM

while [ $# -gt 0 ]; do
  case "$1" in
    --aplicar) APLICAR=1 ;;
    --forcar) FORCAR=1 ;;
    --canal) CANAL="${2:?--canal exige um valor}"; shift ;;
    -h|--help) uso 0 ;;
    -*) vermelho "opção desconhecida: $1"; uso 1 ;;
    *) ALVO="$1" ;;
  esac
  shift
done

# ---------------------------------------------------------------- pré-checagem
titulo "1/6 · Conferindo o ambiente"

[ -x "$NODE" ] || { vermelho "node não encontrado em $NODE"; exit 1; }
[ -x "$NPM" ] || { vermelho "npm não encontrado em $NPM"; exit 1; }
[ -d "$DIR_PERFIL" ] || { vermelho "perfil não encontrado: $DIR_PERFIL"; exit 1; }
[ -f "$LIB" ] || { vermelho "auditor não encontrado: $LIB"; exit 1; }

VERSAO_ATUAL="$("$BIN" --version 2>/dev/null || echo desconhecida)"
LIVRE_MB=$(df -Pm /tmp 2>/dev/null | awk 'NR==2{print $4}')
echo "versão instalada: $VERSAO_ATUAL"
echo "perfil: $PERFIL ($DIR_PERFIL)"
echo "node: $($NODE -v)"
echo "espaço livre em /tmp: ${LIVRE_MB:-?} MB"
if [ -n "${LIVRE_MB:-}" ] && [ "$LIVRE_MB" -lt 4000 ]; then
  vermelho "menos de 4 GB livres; o ensaio precisa de cerca de 1,5 GB"
  exit 1
fi

# ------------------------------------------------------------- versão de destino
titulo "2/6 · Resolvendo a versão de destino"

if [ -z "$ALVO" ]; then
  # Sem versão explícita: segue o canal da versão instalada.
  if [ -z "$CANAL" ]; then
    case "$VERSAO_ATUAL" in
      *-*) CANAL="next" ;;
      *) CANAL="latest" ;;
    esac
  fi
  ALVO="$("$NODE" "$LIB" versao "$CANAL" 2>/dev/null)" || {
    vermelho "não consegui consultar o npm (rede?)"
    exit 1
  }
  echo "canal $CANAL aponta para: $ALVO"
fi

if [ "$ALVO" = "$VERSAO_ATUAL" ]; then
  verde "já está na $ALVO, não há o que atualizar"
  exit 0
fi
echo "alvo: $ALVO (instalado: $VERSAO_ATUAL)"

# ---------------------------------------------------------------------- auditoria
titulo "3/6 · Auditoria de compatibilidade dos plugins"
"$NODE" "$LIB" auditar "$ALVO" "$DIR_PERFIL" > "$DSH_HOME/.auditoria-tmp" 2>&1
COD_AUDIT=$?
grep -v '^---JSON---' "$DSH_HOME/.auditoria-tmp" | grep -v '^{'
JSON="$(sed -n '/^---JSON---$/,$p' "$DSH_HOME/.auditoria-tmp" | tail -1)"
rm -f "$DSH_HOME/.auditoria-tmp"

BLOQUEADOS=$("$NODE" -e "const j=JSON.parse(process.argv[1]||'{}');console.log((j.bloqueados||[]).length)" "$JSON" 2>/dev/null || echo "?")
echo "bundles avaliados: $("$NODE" -e "const j=JSON.parse(process.argv[1]||'{}');console.log(j.total||0)" "$JSON" 2>/dev/null || echo "?")"

if [ "$COD_AUDIT" = "1" ]; then
  vermelho "a auditoria falhou (rede ou npm). Veja acima."
  exit 1
fi

# ------------------------------------------------------------------------ ensaio
titulo "4/6 · Ensaio isolado (cópia do DSH_HOME, nada é tocado no original)"
TMP="$(mktemp -d /tmp/dsh-atualizador-XXXXXXXX)" || exit 1
echo "diretório de ensaio: $TMP"
echo "copiando $DSH_HOME (pode levar alguns segundos)..."
cp -a "$DSH_HOME/." "$TMP/home/" 2>/dev/null || { mkdir -p "$TMP/home"; cp -a "$DSH_HOME/." "$TMP/home/"; }

# Atalhos de plugins locais são relativos e quebram ao mudar a pasta de casa.
NM_LIVE="$DIR_PERFIL/node_modules"
NM_COPIA="$TMP/home/profiles/$PERFIL/node_modules"
if [ -d "$NM_LIVE" ] && [ -d "$NM_COPIA" ]; then
  quebrados=0
  while IFS= read -r link; do
    [ -e "$link" ] && continue
    rel="${link#"$NM_COPIA"/}"
    real="$(readlink -f "$NM_LIVE/$rel" 2>/dev/null)"
    if [ -n "$real" ] && [ -e "$real" ]; then
      rm -f "$link" && ln -s "$real" "$link" && quebrados=$((quebrados + 1))
    fi
  done < <(find "$NM_COPIA" -maxdepth 2 -type l 2>/dev/null)
  [ "$quebrados" -gt 0 ] && echo "atalhos locais religados na cópia: $quebrados"
fi

echo "instalando a $ALVO numa pasta separada (não mexe na instalação em uso)..."
if ! "$NPM" install --prefix "$TMP/cli" "@deepseek-ai/dsh@$ALVO" --no-fund --no-audit > "$TMP/npm.log" 2>&1; then
  vermelho "a instalação de teste falhou; fim do log:"
  tail -15 "$TMP/npm.log"
  exit 1
fi
DSH_TESTE="$TMP/cli/node_modules/.bin/dsh"
[ -x "$DSH_TESTE" ] || { vermelho "o binário de teste não apareceu em $DSH_TESTE"; exit 1; }
echo "versão de teste: $("$DSH_TESTE" --version 2>/dev/null)"

DSH_HOME="$TMP/home" "$DSH_TESTE" --profile "$PERFIL" --dump-config > "$TMP/dump.txt" 2>&1
echo "composição do perfil: $(wc -l < "$TMP/dump.txt") linhas"
PULADOS="$(grep -c 'skipping profile bundle\|disabling profile plugin' "$TMP/dump.txt" 2>/dev/null || true)"
echo "bundles recusados na composição: ${PULADOS:-0}"

# Sobe a instância de ensaio e confirma que ela serve a página.
PORTA_LIVRE=0
for p in $(seq $PORTA_ENSAIO $((PORTA_ENSAIO + 5))); do
  # Conexão recusada = porta livre; o node sai 0 nesse caso.
  if "$NODE" -e "fetch('http://127.0.0.1:$p/').then(()=>process.exit(1)).catch(()=>process.exit(0))" 2>/dev/null; then
    PORTA_LIVRE=$p
    break
  fi
done
if [ "$PORTA_LIVRE" = "0" ]; then
  amarelo "nenhuma porta livre entre $PORTA_ENSAIO e $((PORTA_ENSAIO + 5)); pulando o teste de página"
else
  DSH_HOME="$TMP/home" setsid nohup "$DSH_TESTE" web --port "$PORTA_LIVRE" --no-open > "$TMP/boot.log" 2>&1 &
  PID_ENSAIO=$!
  ok=0
  for i in $(seq 1 60); do
    if "$NODE" -e "fetch('http://127.0.0.1:$PORTA_LIVRE/').then(r=>process.exit(r.status<500?0:1)).catch(()=>process.exit(1))" 2>/dev/null; then
      ok=1
      break
    fi
    [ -d "/proc/$PID_ENSAIO" ] || break
    sleep 1
  done
  if [ "$ok" = "1" ]; then
    verde "a instância de ensaio respondeu na porta $PORTA_LIVRE"
  else
    vermelho "a instância de ensaio não respondeu; fim do log:"
    tail -20 "$TMP/boot.log"
  fi
  kill "$PID_ENSAIO" 2>/dev/null || true
  PID_ENSAIO=""
fi

# ---------------------------------------------------------------------- veredito
titulo "5/6 · Veredito"

if [ "$BLOQUEADOS" = "0" ]; then
  verde "nenhum plugin bloqueado pela $ALVO. Pode aplicar."
  PLANO=""
else
  amarelo "$BLOQUEADOS plugin(s) declarariam incompatibilidade com a $ALVO."
  PLANO="$("$NODE" -e '
    const j = JSON.parse(process.argv[1] || "{}");
    for (const b of j.bloqueados || []) {
      const acao = b.melhor ? `subir para ${b.melhor}` : "sem versão compatível publicada; deixe desligado";
      console.log(`- ${b.nome} ${b.instalada}: ${acao}`);
    }
  ' "$JSON")"
  printf '%s\n' "$PLANO"
fi

# Ramos próprios no fork do deepseek-harness: avisar o que precisa ser migrado.
if [ -f "$AQUI/lib/ramos.mjs" ]; then
  echo
  "$NODE" "$AQUI/lib/ramos.mjs" listar "$ALVO" 2>&1 || true
fi

if [ "$APLICAR" = "0" ]; then
  titulo "6/6 · Nada foi alterado"
  echo "Para aplicar depois de conferir, rode de fora do DSH:"
  echo "  podman exec -it $CONTAINER bash /root/Ambiente/bin/atualizar-dsh.sh $ALVO --aplicar"
  [ "$BLOQUEADOS" != "0" ] && echo "  (acrescente --forcar para aplicar mesmo com plugins bloqueados)"
  exit 0
fi

# ----------------------------------------------------------------------- aplicar
titulo "6/6 · Aplicando a $ALVO"

# O script não pode derrubar o DSH que está executando a própria conversa.
. "$AQUI/lib/guarda.sh"
PID_DSH="$(pid_do_dsh || true)"
if rodando_dentro_do_dsh; then
  vermelho "este script está rodando DENTRO do DSH (pid ${PID_DSH:-?})."
  echo "Rode de fora, pelo host:"
  echo "  podman exec -it $CONTAINER bash $0 $ALVO --aplicar"
  exit 1
fi

if [ "$BLOQUEADOS" != "0" ] && [ "$FORCAR" = "0" ]; then
  vermelho "recusando aplicar: $BLOQUEADOS plugin(s) ficariam desligados."
  printf '%s\n' "$PLANO"
  echo "Atualize esses plugins antes, ou repita com --forcar assumindo a perda."
  exit 1
fi

# Backup só no momento da mudança.
TAR="/root/dsh-backup-${VERSAO_ATUAL}-$(date +%Y%m%d-%H%M%S).tar.gz"
echo "backup: $TAR"
if ! tar -czf "$TAR" -C "$(dirname "$DSH_HOME")" "$(basename "$DSH_HOME")"; then
  vermelho "o backup falhou; nada foi alterado"
  exit 1
fi
echo "backup: $(du -h "$TAR" | cut -f1)"

echo "instalando @deepseek-ai/dsh@$ALVO..."
if ! "$NPM" install -g "@deepseek-ai/dsh@$ALVO" --no-fund --no-audit > /tmp/dsh-install.log 2>&1; then
  vermelho "a instalação falhou; nada foi reiniciado. Fim do log:"
  tail -15 /tmp/dsh-install.log
  exit 1
fi
NOVA="$("$BIN" --version 2>/dev/null)"
echo "versão instalada agora: $NOVA"
if [ "$NOVA" != "$ALVO" ]; then
  vermelho "a versão instalada ($NOVA) não é a esperada ($ALVO). Nada foi reiniciado."
  exit 1
fi

# Confere a composição real antes de reiniciar.
"$BIN" --profile "$PERFIL" --dump-config > /tmp/dsh-dump-pos.txt 2>&1
COD_DUMP=$?
PULADOS_REAL="$(grep -c 'skipping profile bundle\|disabling profile plugin' /tmp/dsh-dump-pos.txt 2>/dev/null || true)"
echo "composição do perfil real: $PULADOS_REAL bundle(s) recusado(s)"
if [ "$COD_DUMP" != "0" ]; then
  vermelho "a composição falhou com a versão nova. Reinício abortado; o DSH antigo segue no ar."
  tail -10 /tmp/dsh-dump-pos.txt
  exit 1
fi
if [ "${PULADOS_REAL:-0}" -gt "${BLOQUEADOS:-0}" ] && [ "$FORCAR" = "0" ]; then
  vermelho "apareceram mais bloqueios do que a auditoria previu. Reinício abortado."
  grep 'skipping profile bundle\|disabling profile plugin' /tmp/dsh-dump-pos.txt | head -10
  exit 1
fi

# Reinício: derruba o DSH e sobe de novo, sem parar o container.
echo "reiniciando o DSH..."
if [ -n "$PID_DSH" ]; then
  kill "$PID_DSH" 2>/dev/null || true
  for i in $(seq 1 30); do
    "$NODE" -e "fetch('http://127.0.0.1:3079/').then(()=>process.exit(1)).catch(()=>process.exit(0))" 2>/dev/null && break
    sleep 1
  done
fi
cd /root || exit 1
setsid nohup "$BIN" web --port 3079 >> /app/.dsh-web.log 2>&1 &
NOVO_PID=$!
ok=0
for i in $(seq 1 120); do
  if "$NODE" -e "fetch('http://127.0.0.1:3079/').then(r=>process.exit(r.status<500?0:1)).catch(()=>process.exit(1))" 2>/dev/null; then
    ok=1
    break
  fi
  [ -d "/proc/$NOVO_PID" ] || break
  sleep 1
done

if [ "$ok" = "1" ]; then
  verde "DSH $("$BIN" --version) no ar (pid $NOVO_PID). Recarregue a página."
  echo "backup guardado em: $TAR"
  echo "para voltar: bash /root/Ambiente/bin/voltar-dsh.sh $VERSAO_ATUAL"
else
  vermelho "o DSH não respondeu depois do reinício. Fim do log:"
  tail -25 /app/.dsh-web.log
  echo "para voltar: bash /root/Ambiente/bin/voltar-dsh.sh $VERSAO_ATUAL"
  exit 1
fi
