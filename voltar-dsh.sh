#!/usr/bin/env bash
# voltar-dsh.sh — reinstala uma versão anterior do DSH e reinicia.
# Uso, de fora do DSH (no host):
#   podman exec -it deepseek-harness bash /root/Ambiente/bin/voltar-dsh.sh 0.2.2-rc.5
# Sem argumento, usa a versão estável publicada (canal latest).

set -uo pipefail

AQUI="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
. "$AQUI/lib/guarda.sh" 2>/dev/null || true

BIN="${DSH_BIN:-/usr/local/bin/dsh}"
NPM="${DSH_NPM:-/usr/local/bin/npm}"
NODE="${DSH_NODE:-/usr/local/bin/node}"
VERSAO="${1:-}"
CONTAINER="${DSH_CONTAINER:-deepseek-harness}"

if [ -z "$VERSAO" ]; then
  VERSAO="$("$NODE" "$AQUI/lib/npm-info.mjs" versao latest 2>/dev/null)" || {
    echo "não consegui consultar o npm; informe a versão: voltar-dsh.sh 0.2.2-rc.5"
    exit 1
  }
fi

echo "versão atual: $("$BIN" --version 2>/dev/null || echo desconhecida)"
read -r -p "voltar para $VERSAO? [s/N] " resposta
case "$resposta" in
  s|S|sim|SIM) ;;
  *) echo "cancelado"; exit 0 ;;
esac

if rodando_dentro_do_dsh 2>/dev/null; then
  echo "este script está rodando dentro do DSH; rode de fora:"
  echo "  podman exec -it $CONTAINER bash $0 $VERSAO"
  exit 1
fi

echo "instalando @deepseek-ai/dsh@$VERSAO..."
if ! "$NPM" install -g "@deepseek-ai/dsh@$VERSAO" --no-fund --no-audit 2>&1 | tail -5; then
  echo "a instalação falhou; nada foi reiniciado"
  exit 1
fi
echo "instalada: $("$BIN" --version)"

PID_DSH=$(pid_do_dsh || true)
if [ -n "${PID_DSH:-}" ]; then
  echo "parando o DSH (pid $PID_DSH)"
  kill "$PID_DSH" 2>/dev/null || true
  for i in $(seq 1 30); do
    "$NODE" -e "fetch('http://127.0.0.1:3079/').then(()=>process.exit(1)).catch(()=>process.exit(0))" 2>/dev/null && break
    sleep 1
  done
fi

cd /root || exit 1
setsid nohup "$BIN" web --port 3079 >> /app/.dsh-web.log 2>&1 &
NOVO=$!
for i in $(seq 1 120); do
  if "$NODE" -e "fetch('http://127.0.0.1:3079/').then(r=>process.exit(r.status<500?0:1)).catch(()=>process.exit(1))" 2>/dev/null; then
    echo "DSH $("$BIN" --version) no ar (pid $NOVO). Recarregue a página."
    exit 0
  fi
  [ -d "/proc/$NOVO" ] || break
  sleep 1
done

echo "o DSH não respondeu; fim do log:"
tail -20 /app/.dsh-web.log
exit 1
