#!/usr/bin/env bash
set -Eeuo pipefail
SERVICE=checkuser-ct40-77.service
TUNNEL=checkuser-ct40-77-tunnel.service
ENV_FILE=/etc/checkuser/checkuser.env
LINK_FILE="${CHECKUSER_PUBLIC_URL_FILE:-/etc/checkuser/checkuser.public-url}"
PORT=2053
[[ -f "$ENV_FILE" ]] && PORT="$(awk -F= '$1=="CHECKUSER_PORT"{print $2}' "$ENV_FILE" | tail -1)"
FRAME_WIDTH=56
TEXT_WIDTH=54
if [[ -t 1 ]] && command -v tput >/dev/null 2>&1; then
 terminal_cols="$(tput cols 2>/dev/null || true)"
 if [[ "$terminal_cols" =~ ^[0-9]+$ ]] && (( terminal_cols >= 12 && terminal_cols < FRAME_WIDTH + 2 )); then
  FRAME_WIDTH=$((terminal_cols - 2))
  (( FRAME_WIDTH < 4 )) && FRAME_WIDTH=4
  TEXT_WIDTH=$((FRAME_WIDTH - 2))
 fi
fi

need_root(){ [[ $EUID -eq 0 ]] || { echo 'Execute como root.'; exit 1; }; }
active(){ systemctl is-active --quiet "$1" 2>/dev/null; }
state(){ active "$1" && printf 'ativo' || printf 'inativo'; }
saved_link(){
 local value=''
 if [[ -s "$LINK_FILE" ]]; then IFS= read -r value < "$LINK_FILE" || true; fi
 if [[ "$value" =~ ^https://[a-z0-9-]+\.trycloudflare\.com$ ]]; then printf '%s\n' "$value"; fi
 return 0
}
latest_link(){
 local since="${1:-}"
 if [[ -n "$since" ]]; then
  journalctl -u "$TUNNEL" --since "$since" --no-pager 2>/dev/null | grep -Eo 'https://[a-z0-9-]+\.trycloudflare\.com' | tail -1 || true
 else
  journalctl -u "$TUNNEL" --no-pager -n 100 2>/dev/null | grep -Eo 'https://[a-z0-9-]+\.trycloudflare\.com' | tail -1 || true
 fi
}
save_link(){
 local value="$1" tmp
 [[ "$value" =~ ^https://[a-z0-9-]+\.trycloudflare\.com$ ]] || return 1
 mkdir -p "$(dirname "$LINK_FILE")" || return 1
 tmp="$(mktemp "${LINK_FILE}.XXXXXX")" || return 1
 printf '%s\n' "$value" > "$tmp"
 if ! chmod 0644 "$tmp" || ! mv -f -- "$tmp" "$LINK_FILE"; then rm -f "$tmp"; return 1; fi
}
link(){
 local saved current=''
 saved="$(saved_link)"
 if [[ -n "$saved" ]]; then printf '%s\n' "$saved"; return 0; fi
 if active "$TUNNEL"; then current="$(latest_link)"; fi
 if [[ -n "$current" ]] && save_link "$current"; then printf '%s\n' "$current"; fi
 return 0
}
plain_heading(){ printf '\033[94m%s\033[0m\n' "$1"; }
border(){ printf '\033[94m╭'; printf '─%.0s' $(seq 1 "$FRAME_WIDTH"); printf '╮\033[0m\n'; }
bottom_border(){ printf '\033[94m╰'; printf '─%.0s' $(seq 1 "$FRAME_WIDTH"); printf '╯\033[0m\n'; }
separator(){ printf '\033[94m├'; printf '─%.0s' $(seq 1 "$FRAME_WIDTH"); printf '┤\033[0m\n'; }
row(){
 local remaining="$1" part byte_width
 while (( ${#remaining} > TEXT_WIDTH )); do
  part="${remaining:0:TEXT_WIDTH}"
  if [[ "$part" == *' '* ]]; then part="${part% *}"; fi
  [[ -n "$part" ]] || part="${remaining:0:TEXT_WIDTH}"
  byte_width=$(LC_ALL=C printf '%s' "$part" | wc -c)
  byte_width=$((TEXT_WIDTH + byte_width - ${#part}))
  printf '\033[94m│\033[0m %-*s \033[94m│\033[0m\n' "$byte_width" "$part"
  remaining="${remaining:${#part}}"
  remaining="${remaining# }"
 done
 byte_width=$(LC_ALL=C printf '%s' "$remaining" | wc -c)
 byte_width=$((TEXT_WIDTH + byte_width - ${#remaining}))
 printf '\033[94m│\033[0m %-*s \033[94m│\033[0m\n' "$byte_width" "$remaining"
}

show(){
 clear
 border
 row 'CHECKUSER CT40-77'
 row 'Painel de controle'
 separator
 row "CheckUser:  $(state "$SERVICE")"
 row "Cloudflare: $(state "$TUNNEL")"
 row "Porta:      $PORT"
 separator
 local url; url="$(link)"
 plain_heading 'LINK PÚBLICO / DTUNNEL'
 if [[ -n "$url" ]]; then
  printf '%s\n' "$url"
 else
  printf '%s\n' 'Link ainda não gerado'
 fi
 plain_heading 'URL DO VOID'
 if [[ -n "$url" ]]; then
  printf '%s/check?user={user}\n' "$url"
 else
  printf '%s\n' 'A URL aparecerá quando o túnel gerar o link público.'
 fi
 printf 'Diagnóstico: journalctl -u %s\n\n' "$TUNNEL"
 border
 row '[1] Iniciar serviços'
 row '[2] Parar serviços'
 row '[3] Reiniciar CheckUser (preserva túnel)'
 row '[4] Status detalhado'
 row '[5] Ver logs do Cloudflare'
 row '[6] Atualizar link (única opção que renova)'
 row '[7] Remover somente CheckUser CT40-77'
 row '[8] Alterar porta'
 row '[0] Sair'
 bottom_border
}
wait_key(){ read -r -p 'ENTER para continuar...' _; }
wait_for_initial_link(){
 local candidate i
 for ((i=0; i<20; i++)); do
  candidate="$(latest_link)"
  if [[ -n "$candidate" ]] && save_link "$candidate"; then
   printf 'URL pública criada e salva: %s\n' "$candidate"
   return 0
  fi
  sleep 1
 done
 echo 'O túnel iniciou, mas ainda não encontrei a URL nos logs; a tela tentará capturá-la depois.'
}
refresh_link(){
 local previous since candidate i
 previous="$(latest_link)"
 since="$(date '+%Y-%m-%d %H:%M:%S')"
 if ! systemctl restart "$TUNNEL"; then
  echo 'Não consegui reiniciar o túnel; a URL salva não foi alterada.'
  return 1
 fi
 for ((i=0; i<20; i++)); do
  candidate="$(latest_link "$since")"
  if [[ -n "$candidate" && "$candidate" != "$previous" ]]; then
   if save_link "$candidate"; then
    printf 'URL pública atualizada: %s\n' "$candidate"
    return 0
   fi
   echo 'Encontrei uma URL nova, mas não consegui salvá-la; a URL anterior foi mantida.'
   return 1
  fi
  sleep 1
 done
 echo 'Não encontrei uma URL nova após reiniciar o túnel; mantive a URL salva anterior.'
 return 1
}
change_port(){
 local new_port tmp backup
 echo
 read -r -p "Nova porta TCP (atual: $PORT): " new_port
 if [[ ! "$new_port" =~ ^[0-9]{1,5}$ ]] || (( 10#$new_port < 1 || 10#$new_port > 65535 )); then
  echo 'Porta inválida. Informe um número de 1 a 65535.'; wait_key; return 1
 fi
 new_port=$((10#$new_port))
 if [[ "$new_port" == "$PORT" ]]; then echo "A porta já está configurada como $PORT."; wait_key; return 0; fi
 if ! command -v ss >/dev/null 2>&1; then echo 'Não encontrei o comando ss; não alterei a configuração.'; wait_key; return 1; fi
 if [[ -n "$(ss -Hln "sport = :$new_port" 2>/dev/null)" ]]; then
  echo "A porta $new_port já está em uso. Nada foi alterado; escolha outra porta."
  wait_key; return 1
 fi
 [[ -f "$ENV_FILE" ]] || { echo "Configuração não encontrada: $ENV_FILE"; wait_key; return 1; }
 tmp="$(mktemp "${ENV_FILE}.XXXXXX")"
 backup="$(mktemp)"
 cp -p "$ENV_FILE" "$backup"
 awk -F= -v port="$new_port" 'BEGIN{done=0} /^CHECKUSER_PORT=/ {if(!done) print "CHECKUSER_PORT=" port; done=1; next} {print} END{if(!done) print "CHECKUSER_PORT=" port}' "$ENV_FILE" > "$tmp"
 chmod --reference="$ENV_FILE" "$tmp"
 chown --reference="$ENV_FILE" "$tmp" 2>/dev/null || true
 mv "$tmp" "$ENV_FILE"
 if systemctl restart "$SERVICE" && systemctl stop "$TUNNEL"; then
  rm -f "$backup"
  PORT="$new_port"
  echo "Porta alterada para $PORT; túnel parado. Use [6] para reiniciá-lo e atualizar a URL salva."
  wait_key
  return 0
 fi
 cp -p "$backup" "$ENV_FILE"
 rm -f "$backup"
 systemctl restart "$SERVICE" >/dev/null 2>&1 || true
 echo 'Falha ao reiniciar ou parar os serviços. Restaurei a configuração anterior; se o túnel estiver parado, use [6].'
 wait_key
 return 1
}
remove(){
 echo; read -r -p 'Digite REMOVER para confirmar: ' answer
 [[ "$answer" == REMOVER ]] || { echo 'Cancelado.'; wait_key; return; }
 systemctl disable --now "$TUNNEL" "$SERVICE" 2>/dev/null || true
 rm -f "/etc/systemd/system/$TUNNEL" "/etc/systemd/system/$SERVICE" /usr/local/bin/ck
 rm -rf /usr/local/lib/checkuser /etc/checkuser
 systemctl daemon-reload
 echo 'Checkuser CT40-77 removido. /root/usuarios.db, cloudflared e o comando check foram preservados.'
 exit 0
}
start_all(){
 local saved tunnel_was_active=0
 saved="$(saved_link)"
 active "$TUNNEL" && tunnel_was_active=1
 systemctl start "$SERVICE" || return 1
 if [[ -n "$saved" ]] && (( tunnel_was_active == 0 )); then
  echo 'URL salva mantida; como o túnel estava parado, use [6] para iniciá-lo e atualizar o endereço.'
  return 0
 fi
 systemctl start "$TUNNEL" || return 1
 if [[ -z "$saved" ]]; then wait_for_initial_link; fi
}
need_root
while true; do
 show
 read -r -p 'Opção: ' op
 case "$op" in
  1) start_all || true; wait_key ;;
  2) systemctl stop "$TUNNEL" "$SERVICE"; wait_key ;;
  3) if systemctl restart "$SERVICE"; then echo 'Túnel e URL salva preservados.'; else echo 'Falha ao reiniciar o serviço CheckUser.'; fi; wait_key ;;
  4) systemctl --no-pager --full status "$SERVICE" "$TUNNEL"; wait_key ;;
  5) journalctl -u "$TUNNEL" -n 100 --no-pager; wait_key ;;
  6) refresh_link || true; wait_key ;;
  7) remove ;;
  8) change_port || true ;;
  0|q|Q) exit 0 ;;
  *) echo 'Opção inválida.'; sleep 1 ;;
 esac
done
