# README — Installation & Enregistrement automatique d’un hôte Zabbix (Agent 2 + TLS-PSK)

Ce script Bash installe **Zabbix Agent 2**, le configure en **TLS-PSK**, démarre le service et **enregistre automatiquement l’hôte** dans votre serveur Zabbix via l’API. Il peut également créer la **macro `{$DNS_NAME}`** si vous fournissez un FQDN.

---

## Pré-requis

- **Un groupe d’hôtes Zabbix nommé exactement** `à trier`.
- **Un token API Zabbix** (type *Bearer*) avec droits suffisants pour `hostgroup.get`, `host.create` et `usermacro.create`.
- **Accès réseau** au serveur Zabbix :
  - **Actif** : l’agent contacte le serveur (**port 10051/TCP sortant** vers le serveur).
  - **Passif** (optionnel selon vos templates) : le serveur contacte l’agent (**port 10050/TCP entrant** sur l’hôte).
- **Exécution en root** (ou via `sudo`).
- **OS supportés automatiquement** :
  - **Ubuntu** 20.04 / 22.04 / 24.04
  - **Debian** 10 / 11 / 12 / 13

> Le script installe lui-même `curl`, `wget`, `openssl`, `jq` et ajoute le **dépôt Zabbix 7.4** adapté à l’OS.

---

## Ce que fait le script

1. Détecte l’OS et **ajoute le dépôt Zabbix 7.4** (Debian/Ubuntu).
2. Installe **zabbix-agent2**.
3. Génère une **clé PSK** (64 hex) si absente : `/etc/zabbix/key.psk`.
4. Configure `/etc/zabbix/zabbix_agent2.conf` :
   - `Server` et `ServerActive` = votre serveur Zabbix.
   - `Hostname` = valeur fournie en `-h`.
   - **TLS uniquement PSK** : `TLSConnect=psk`, `TLSAccept=psk`, `TLSPSKIdentity=PSK_<hostname>`, `TLSPSKFile=/etc/zabbix/key.psk`.
5. Démarre et active le service **zabbix-agent2**.
6. **Crée l’hôte** côté Zabbix via l’API :
   - rattache au **groupe** `à trier`,
   - configure **TLS/PSK** (identity + clé).
7. (Optionnel) **Crée la macro** `{$DNS_NAME}` si `-d` (FQDN) est fourni.
8. Génère un **récapitulatif JSON** sécurisé : `/root/zabbix_tls.json` (voir plus bas).

---

## Variables à ajuster dans le script

Dans l’en-tête :

```bash
ZBX_SERVER="zabbix.novacloud.bzh"   # FQDN de votre serveur Zabbix
token_api=""                        # Votre token API Zabbix (Bearer)
```

> **Important** : assurez-vous que l’URL API est correcte :
>
> ```bash
> url_zabbix="https://${ZBX_SERVER}"
> ```
>
> (Évitez la syntaxe `{$ZBX_SERVER}` qui n’est pas valide en Bash.)

---

## Utilisation

1. **Copiez** le script sur la machine cible (ex. `/root/install_and_register_zabbix.sh`).
2. **Renseignez** `ZBX_SERVER`, `token_api` (et vérifiez `url_zabbix` comme ci-dessus).
3. **Rendez-le exécutable** :
   ```bash
   chmod +x /root/install_and_register_zabbix.sh
   ```
4. **Exécutez** (en root) :
   ```bash
   ./install_and_register_zabbix.sh -h "NOM_HOTE_DANS_ZABBIX" [-d "nom-dns.domaine.tld"]
   ```

### Aide intégrée

```text
Usage: ./install_and_register_zabbix.sh -h '<nom-hote>' [-d "nom-dns.domaine.tld"]

Options :
  -h  Nom d’hôte tel qu’il apparaîtra dans Zabbix (OBLIGATOIRE)
  -d  FQDN à stocker dans la macro {$DNS_NAME} (facultatif)
```

---

## Exemples

Installer et enregistrer un hôte **simple** :
```bash
./install_and_register_zabbix.sh -h "srv-app-01"
```

Installer, enregistrer et **ajouter la macro** `{$DNS_NAME}` :
```bash
./install_and_register_zabbix.sh -h "srv-app-01" -d "srv-app-01.exemple.tld"
```

---

## Fichiers créés / modifiés

- **Configuration agent** : `/etc/zabbix/zabbix_agent2.conf`  
  (sauvegarde automatique : `/etc/zabbix/zabbix_agent2.conf.bak.<timestamp>`)
- **Clé PSK** : `/etc/zabbix/key.psk` (600, propriétaire `zabbix:zabbix`)
- **Récapitulatif JSON** : `/root/zabbix_tls.json`

### Contenu du récapitulatif JSON

Le fichier `/root/zabbix_tls.json` contient :

```json
{
  "hostname": "<valeur -h>",
  "psk_id": "PSK_<hostname>",
  "psk": "<clé hexadécimale 64 octets>",
  "server": "<ZBX_SERVER>"
}
```

> 💡 Utile pour **enregistrer manuellement** l’hôte côté Zabbix si nécessaire, ou pour des opérations d’audit/backup (à **protéger** strictement).

---

## Vérifications & journalisation

- **Test local de l’agent** :
  ```bash
  zabbix_agent2 -t system.hostname
  ```
- **Service** :
  ```bash
  systemctl status zabbix-agent2
  journalctl -u zabbix-agent2 -e
  ```
- **Logs** (si activés) :
  ```
  /var/log/zabbix/zabbix_agent2.log
  ```

---

## Dépannage (FAQ)

- **`ERR: Option -h non spécifiée...`**  
  → Ajoutez `-h "<nom_hote>"`.

- **`Ubuntu/Debian non supportée`** au lancement  
  → Éditez la fonction `check_versions()` pour ajouter votre version.

- **Échec lors de la création d’hôte via l’API**  
  - Vérifiez `token_api` (non vide, droits suffisants).
  - Vérifiez `url_zabbix` (`https://${ZBX_SERVER}`).
  - Assurez-vous que le **groupe `à trier` existe** côté Zabbix.
  - Si l’hôte **existe déjà**, l’API renverra une erreur : supprimez/renommez l’hôte ou adaptez le script.

- **Connectivité réseau**  
  - **Actif** : 10051/TCP sortant vers le serveur Zabbix.
  - **Passif** (si utilisé par vos templates) : 10050/TCP entrant depuis le serveur Zabbix.

- **TLS/PSK**  
  - `TLSPSKIdentity` = `PSK_<hostname>`.
  - La clé PSK se trouve dans `/etc/zabbix/key.psk`. **Ne la divulguez pas.**

---

## Désinstallation (agent uniquement)

```bash
systemctl disable --now zabbix-agent2
apt-get remove --purge -y zabbix-agent2
rm -f /etc/zabbix/key.psk /root/zabbix_tls.json
```

> La suppression de l’hôte et des macros côté Zabbix se fait via l’interface ou l’API.

---

## Licence & recommandations

Ce script est fourni **tel quel**. Testez-le en préproduction avant déploiement en masse.  
Pour automatiser davantage (lien à des templates, proxy Zabbix, balises/étiquettes, etc.), ouvrez une demande et précisez votre besoin.
