#!/usr/bin/env bash
# guarda.sh — descobre o pid do DSH em execução e se este script está dentro dele.
# Carregado por atualizar-dsh.sh e por voltar-dsh.sh. Não executa nada sozinho.

pid_do_dsh() {
  local bin="${DSH_BIN:-/usr/local/bin/dsh}" d c
  for d in /proc/[0-9]*; do
    c=$( { tr '\0' ' ' < "$d/cmdline"; } 2>/dev/null ) || continue
    case "$c" in
      *"$bin web"*) echo "${d#/proc/}"; return 0 ;;
    esac
  done
  return 1
}

# Verdadeiro quando o processo atual descende do DSH (por exemplo, uma ferramenta
# do agente). Nesse caso derrubar o DSH mataria o próprio turno.
rodando_dentro_do_dsh() {
  local alvo p
  alvo=$(pid_do_dsh) || return 1
  p=$$
  while [ -n "$p" ] && [ "$p" -gt 1 ]; do
    if [ "$p" = "$alvo" ]; then
      return 0
    fi
    p=$(awk '/^PPid:/{print $2}' "/proc/$p/status" 2>/dev/null)
  done
  return 1
}
