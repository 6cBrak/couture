# Sauvegarde automatique

| Quoi | Quand | Où | Conservation |
|---|---|---|---|
| Base de données | chaque nuit, 1 h | serveur + e-mail | 14 jours |
| Fichiers téléversés (`uploads/`) | dimanche, 1 h 15 | serveur seulement | 4 semaines |

Archives et journal : `/root/backups/couture/`. Configuration : `/etc/couture-backup.conf`.
Les anciennes archives ne sont supprimées qu'après une sauvegarde réussie.

## Installation (sur le serveur)

```bash
cd /opt/couture
git pull
docker compose up -d --build
python3 --version

# configuration (n'écrase pas un fichier existant)
[ -f /etc/couture-backup.conf ] || install -m 600 scripts/backup.conf.example /etc/couture-backup.conf
nano /etc/couture-backup.conf
```

### Variables à remplir

| Variable | Contenu |
|---|---|
| `SMTP_HOST` | serveur d'envoi |
| `SMTP_PORT` / `SMTP_SECURITY` | `587` / `starttls`, ou `465` / `ssl` |
| `SMTP_USER` / `SMTP_PASS` | identifiants de la boîte d'envoi |
| `MAIL_FROM` | adresse d'expédition (souvent `SMTP_USER`) |
| `MAIL_TO` | adresse qui reçoit les sauvegardes et les alertes |
| `BACKUP_NAME` | début du nom des archives, ex. `StoreSuite_Maydan` (date et heure UTC ajoutées) |

Le mot de passe de la base n'est pas à saisir : il est lu dans le conteneur.

## Premier essai

```bash
bash scripts/backup.sh test-mail    # vous devez recevoir un e-mail
bash scripts/backup.sh db           # e-mail avec la base en pièce jointe
bash scripts/backup.sh files
ls -lh /root/backups/couture/
```

Essai d'échec (vous devez recevoir une alerte) :

```bash
(cat /etc/couture-backup.conf; echo; echo DB_CONTAINER=inexistant) > /root/test-echec.conf
chmod 600 /root/test-echec.conf
BACKUP_CONF=/root/test-echec.conf bash scripts/backup.sh db
rm /root/test-echec.conf
```

## Tâche planifiée

```bash
# retirer l'ancien script provisoire, s'il avait été installé
if crontab -l 2>/dev/null | grep -q backup_couture; then crontab -l | grep -v backup_couture | crontab -; fi
rm -f /root/backup_couture.sh

install -m 644 scripts/couture-backup.cron /etc/cron.d/couture-backup
date    # les heures de la tâche sont celles du serveur
```

Le lendemain : `tail /root/backups/couture/backup.log`. Si aucun e-mail n'arrive un matin,
considérez que la sauvegarde n'a pas tourné et consultez ce journal.

## Restaurer la base

Cette opération remplace les données actuelles.

```bash
cd /opt/couture
set -o pipefail
ls -lh /root/backups/couture/*_db_*
F=/root/backups/couture/StoreSuite_Maydan_db_AAAA-MM-JJ_HHhMMmSS.sql.gz   # choisir le fichier
gzip -t "$F" && echo archive OK

bash scripts/backup.sh db          # garder l'état actuel avant d'écraser
docker compose stop app
gunzip -c "$F" | docker exec -i couture_db sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mariadb -uroot "$MYSQL_DATABASE"'
docker compose start app
```

Depuis une pièce jointe reçue par e-mail, copiez d'abord le fichier sur le serveur :
`scp StoreSuite_Maydan_db_....sql.gz root@IP_DU_VPS:/root/backups/couture/`

## Restaurer les fichiers téléversés

```bash
mkdir -p /root/restauration
tar -xzf /root/backups/couture/StoreSuite_Maydan_fichiers_AAAA-MM-JJ_HHhMMmSS.tar.gz -C /root/restauration
cp -a /root/restauration/uploads/. /opt/couture/uploads/
cd /opt/couture && docker compose restart app    # rétablit les droits
```

## Limites

- Les archives de fichiers restent sur le serveur : elles sont perdues avec lui.
- Le fichier `.env` n'est pas sauvegardé. Gardez-en une copie dans un gestionnaire de mots de passe.
- L'e-mail contient toute la base, non chiffrée. Utilisez une boîte dédiée et bien protégée.
