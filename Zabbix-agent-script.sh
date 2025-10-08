#!/usr/bin/env bash
set -euo pipefail

# ====== Paramètres ======
ZBX_SERVER=""
url_zabbix="https://{$ZBX_SERVER}"
AGENT_SVC="zabbix-agent2.service"
token_api=""
# ====== Helpers ======
require_root(){ if [ "${EUID:-$(id -u)}" -ne 0 ]; then echo "Ce script doit être exécuté en root." >&2; exit 1; fi; }
have(){ command -v "$1" >/dev/null 2>&1; }
log(){ printf "\n==> %s\n" "$*"; }


usage() {
echo "Usage: $0 -h '<nom-hote>' [-d "nom-dns.domaine.tld"]"
echo ""
echo "Options:"
echo " -h '<nom-hote>' Nom d'hote dans zabbix (OBLIGATOIRE)"
echo " -d "nom-dns.domaine.tld" Nom dns pour le check observabilite"
echo ""
exit 1
}

while getopts "h:d:" opt; do
  case ${opt} in
    h ) host=${OPTARG} ;;
    d ) DNSHOSTNAME=${OPTARG} ;;
    * )
      usage
      ;;
  esac
done

if [ -z "${host}" ] ; then
  echo "ERR: Option -h non spécifiée ou vide."
  usage
fi

CONF_DIR="/etc/zabbix"
AGENT_SVC="zabbix-agent2"
CONF_MAIN="${CONF_DIR}/zabbix_agent2.conf"
pskid="PSK_${host}"
psk_file="${CONF_DIR}/key.psk"



detect_os(){
  if [ -r /etc/os-release ]; then . /etc/os-release; OS_ID="${ID}"; OS_VERSION_ID="${VERSION_ID}"; OS_NAME="${NAME}";
  else echo "/etc/os-release introuvable." >&2; exit 1; fi
}
#Pour rajouter une version debian ou ubuntu rajouter juste la version en dessous
check_versions(){
  case "$OS_ID" in
    ubuntu) case "$OS_VERSION_ID" in 24.04|22.04|20.04) : ;; *) echo "Ubuntu ${OS_VERSION_ID} non supportée" >&2; exit 1;; esac ;;
    debian) case "$OS_VERSION_ID" in 13|12|11|10) : ;; *) echo "Debian ${OS_VERSION_ID} non supportée" >&2; exit 1;; esac ;;
    *) echo "OS non supporté: ${OS_NAME} (${OS_ID})" >&2; exit 1 ;;
  esac
}

build_repo_url(){
  local v="${OS_VERSION_ID}"
  case "$OS_ID" in
    ubuntu) REPO_URL="https://repo.zabbix.com/zabbix/7.4/release/ubuntu/pool/main/z/zabbix-release/zabbix-release_latest_7.4+ubuntu${v}_all.deb" ;;
    debian) REPO_URL="https://repo.zabbix.com/zabbix/7.4/release/debian/pool/main/z/zabbix-release/zabbix-release_latest_7.4+debian${v}_all.deb" ;;
  esac
}

install_repo(){
  log "Mise à jour APT et dépendances (curl/wget, openssl)"
  apt-get update -y
  if ! have curl && ! have wget && ! have jq; then apt-get install -y wget curl; fi
  if ! have curl; then apt-get install -y curl; fi
  if ! have openssl; then apt-get install -y openssl; fi
  if ! have jq; then apt-get install -y jq; fi
  local deb="/tmp/$(basename "$REPO_URL")"
  log "Téléchargement dépôt Zabbix: $REPO_URL"
  if have curl; then curl -fL -o "$deb" "$REPO_URL"; else wget -O "$deb" "$REPO_URL"; fi

  log "Installation du dépôt"
  dpkg -i "$deb" || apt-get -fy install
  apt-get update -y
}

install_agent(){
  log "Installation Zabbix Agent 2"
  apt-get install -y zabbix-agent2
}

configure_agent(){
  log "Génération PSK (64 hex) et sauvegarde conf"
  install -d -m 0755 "$CONF_DIR"
  if [ ! -s "$psk_file" ]; then openssl rand -hex 64 > "$psk_file"; fi
  chown zabbix:zabbix "$psk_file" || true
  chmod 600 "$psk_file"
  cp -a "$CONF_MAIN" "${CONF_MAIN}.bak.$(date +%s)" || true

  # Server / ServerActive
  grep -q '^#\?Server=' "$CONF_MAIN" && sed -i "s|^#\?Server=.*|Server=${ZBX_SERVER}|" "$CONF_MAIN" || echo "Server=${ZBX_SERVER}" >> "$CONF_MAIN"
  grep -q '^#\?ServerActive=' "$CONF_MAIN" && sed -i "s|^#\?ServerActive=.*|ServerActive=${ZBX_SERVER}|" "$CONF_MAIN" || echo "ServerActive=${ZBX_SERVER}" >> "$CONF_MAIN"

  # Hostname automatique
  sed -i 's/^#\?Hostname=Zabbix server/# Hostname=Zabbix server/' "$CONF_MAIN" || true
  grep -q '^#\?Hostname=' "$CONF_MAIN" && sed -i "s|^#\?Hostname=.*|Hostname=${host}|" "$CONF_MAIN" || echo "Hostname=${host}" >> "$CONF_MAIN"

  # TLS PSK only
  grep -q '^#\?TLSConnect=' "$CONF_MAIN" && sed -i 's|^#\?TLSConnect=.*|TLSConnect=psk|' "$CONF_MAIN" || echo "TLSConnect=psk" >> "$CONF_MAIN"
  grep -q '^#\?TLSAccept=' "$CONF_MAIN" && sed -i 's|^#\?TLSAccept=.*|TLSAccept=psk|' "$CONF_MAIN" || echo "TLSAccept=psk" >> "$CONF_MAIN"
  grep -q '^#\?TLSPSKIdentity=' "$CONF_MAIN" && sed -i "s|^#\?TLSPSKIdentity=.*|TLSPSKIdentity=${pskid}|" "$CONF_MAIN" || echo "TLSPSKIdentity=${pskid}" >> "$CONF_MAIN"
  grep -q '^#\?TLSPSKFile=' "$CONF_MAIN" && sed -i "s|^#\?TLSPSKFile=.*|TLSPSKFile=${psk_file}|" "$CONF_MAIN" || echo "TLSPSKFile=${psk_file}" >> "$CONF_MAIN"

  # Récap utile
  install -d -m 0700 /root
  cat > /root/zabbix_tls.json <<JSON
{"hostname":"${host}","psk_id":"${pskid}","psk":"$(cat "$psk_file")","server":"${ZBX_SERVER}"}
JSON
  chmod 600 /root/zabbix_tls.json

  log "Validation simple : test item system.hostname"
  zabbix_agent2 -t system.hostname || true
}

enable_and_start(){
  log "Activation et démarrage du service ${AGENT_SVC}"
  systemctl enable "${AGENT_SVC}"
  systemctl restart "${AGENT_SVC}"
}

create_host(){
    local psk_key=$(cat ${psk_file})  
    local group_id=$(curl -k -sS -H 'Content-Type: application/json' -H "Authorization: Bearer ${token_api}" -d '
      {
           "jsonrpc": "2.0",
           "method": "hostgroup.get",
           "params": {
               "output": "extend",
               "filter": { "name": ["à trier"] }
           },
           "id": 1
       }' "${url_zabbix}/zabbix/api_jsonrpc.php" | jq -r '.result[].groupid')


    curl -k -sS -H 'Content-Type: application/json' -H "Authorization: Bearer ${token_api}" -d '{ "jsonrpc": "2.0", "method": "host.create",
      "params": {
        "host": "'"${host}"'",
        "groups": [ { "groupid": "'"${group_id}"'" } ],
        "tls_connect": 2,
        "tls_accept": 2,
        "tls_psk_identity": "'"${pskid}"'",
        "tls_psk": "'"${psk_key}"'"
      },
      "id": 1
    }'      "${url_zabbix}/zabbix/api_jsonrpc.php"
}



create_macro_dns(){
  local gethost_id=$(curl -k -sS -H 'Content-Type: application/json' -H "Authorization: Bearer ${token_api}" -d '{ "jsonrpc": "2.0", "method": "host.get",
  "params": {
    "filter":{
      "host": [
        "'"${host}"'"
      ]
    }
  },
  "id": 1
}' "${url_zabbix}/zabbix/api_jsonrpc.php" | jq -r '.result[].hostid')
  echo ${gethost_id}
  #Création de la macro
  curl -k -sS -H 'Content-Type: application/json' -H "Authorization: Bearer ${token_api}" -d '
  {
           "jsonrpc": "2.0",
           "method": "usermacro.create",
           "params": {
               "hostid": "'"${gethost_id}"'",
               "macro": "{$DNS_NAME}",
               "value": "'"${DNSHOSTNAME}"'"
           },
           "id": 1
       }' "${url_zabbix}/zabbix/api_jsonrpc.php"
}
# ====== Main ======
require_root
detect_os
check_versions
build_repo_url
install_repo
install_agent
configure_agent
enable_and_start
create_host
if [[ -n "${DNSHOSTNAME:-}" ]]; then
  create_macro_dns
fi

log "Terminé. Détails :"
echo " - ServerZabbix     : ${ZBX_SERVER}"
echo " - PSK file         : /etc/zabbix/key.psk"
echo " - Récap            : /root/zabbix_tls.json"
rm install_and_register_zabbix.sh