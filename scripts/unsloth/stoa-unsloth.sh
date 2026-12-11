#!/bin/bash
# stoa-unsloth: Unsloth Studio (chat, treino e export de modelos) como serviço de usuário,
# no mesmo molde do stoa-localai.
#
#   stoa-unsloth [open]  sobe o servidor, espera ficar pronto e abre a UI no navegador
#   stoa-unsloth start   sobe sem abrir o navegador
#   stoa-unsloth stop    para o servidor (libera a VRAM, inclusive o llama-server filho)
#   stoa-unsloth restart | status | logs
#   stoa-unsloth run     em primeiro plano (é o que o serviço executa)
#
# Só escuta em 127.0.0.1 e com o túnel Cloudflare desligado (--no-cloudflare força
# off também a opção "Start automatically" do Remote access na UI).
# Modelos: os GGUFs de ~/Models/texto (os mesmos do LocalAI) entram como Custom Folder.
# GPU pequena (6 GB): com um modelo carregado no LocalAI e outro aqui, falta VRAM;
# `stoa-localai stop` libera o lado do LocalAI.
ADDR="${STOA_UNSLOTH_ADDR:-127.0.0.1:8888}"
HOST="${ADDR%:*}"
PORT="${ADDR##*:}"
MODELS="${STOA_UNSLOTH_MODELS:-$HOME/Models/texto}"
UNIT=stoa-unsloth

_exe() {
  # O instalador do Unsloth grava o caminho do executável em studio.conf.
  local conf="$HOME/.local/share/unsloth/studio.conf" UNSLOTH_EXE=""
  [ -f "$conf" ] && . "$conf"
  [ -x "$UNSLOTH_EXE" ] || UNSLOTH_EXE="$(command -v unsloth)"
  [ -x "$UNSLOTH_EXE" ] || { echo "stoa-unsloth: unsloth não instalado" >&2; return 1; }
  echo "$UNSLOTH_EXE"
}

_healthy() {
  curl -sf -m 1 "http://$ADDR/api/health" | grep -q '"Unsloth UI Backend"'
}

case "${1:-open}" in
  run)
    exe="$(_exe)" || exit 1
    args=(studio --host "$HOST" --port "$PORT" --no-cloudflare)
    [ -d "$MODELS" ] && args+=(--models-dir "$MODELS")
    exec "$exe" "${args[@]}"
    ;;
  start)   systemctl --user start "$UNIT" ;;
  stop)    systemctl --user stop "$UNIT" ;;
  restart) systemctl --user restart "$UNIT" ;;
  status)  systemctl --user status "$UNIT" --no-pager ;;
  logs)    exec journalctl --user -u "$UNIT" -f ;;
  open)
    systemctl --user start "$UNIT" || exit 1
    for _ in $(seq 120); do
      _healthy && break
      sleep 1
    done
    exec xdg-open "http://$ADDR"
    ;;
  *) echo "uso: stoa-unsloth [open|start|stop|restart|status|logs|run]" >&2; exit 2 ;;
esac
