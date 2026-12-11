#!/usr/bin/env bash
# Sauvegarde StoreSuite, à lancer sur le serveur (hôte Docker).
#   backup.sh db         dump de la base, vérifié puis envoyé par e-mail
#   backup.sh files      archive du dossier uploads (reste sur le serveur)
#   backup.sh test-mail  e-mail d'essai
# Configuration : /etc/couture-backup.conf (voir backup.conf.example)
set -Eeuo pipefail
umask 077
export TZ=UTC    # noms de fichiers et journal en heure de Ouagadougou

CONF=${BACKUP_CONF:-/etc/couture-backup.conf}
MODE=${1:-}
SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

case $MODE in
    db|files|test-mail) ;;
    *) echo "Usage : $0 db|files|test-mail" >&2; exit 2 ;;
esac

# Lit une clé NON secrète du fichier de configuration, sans l'exécuter.
# Les identifiants SMTP ne sont lus que par backup_mail.py.
conf() {
    local v=""
    if [[ -r $CONF ]]; then v=$(sed -n "s/^$1=//p" "$CONF" | tail -n 1); fi
    v=${v%$'\r'}; v=${v#\"}; v=${v%\"}
    printf '%s' "${v:-$2}"
}

NAME=$(conf BACKUP_NAME StoreSuite)
if [[ ! $NAME =~ ^[A-Za-z0-9_-]+$ ]]; then
    echo "BACKUP_NAME : lettres, chiffres, _ et - seulement" >&2; exit 2
fi
APP_DIR=$(conf APP_DIR "$(dirname "$SCRIPT_DIR")")
BACKUP_DIR=$(conf BACKUP_DIR /root/backups/couture)
DB_CONTAINER=$(conf DB_CONTAINER couture_db)
MAX_MAIL_MB=$(conf MAX_MAIL_MB 20)
KEEP_DB_DAYS=$(conf KEEP_DB_DAYS 14)
KEEP_FILES_DAYS=$(conf KEEP_FILES_DAYS 28)

# Les archives ne doivent jamais se retrouver dans le dossier de l'application
case "$(realpath -m "$BACKUP_DIR")/" in
    "$(realpath -m "$APP_DIR")"/*) echo "BACKUP_DIR ne doit pas être dans $APP_DIR" >&2; exit 2 ;;
esac

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"
LOG=$BACKUP_DIR/backup.log
HOST=$(hostname)
TMP=()

log() { printf '%s [%s] %s\n' "$(date '+%F %T')" "$MODE" "$*" | tee -a "$LOG"; }
fail() { log "ÉCHEC : $*"; exit 1; }

# send_mail SUJET CORPS [PIECE_JOINTE] : 0 envoyé, 3 trop volumineux, autre = erreur
send_mail() {
    local body rc=0
    body=$(mktemp "$BACKUP_DIR/.mail.XXXXXX")
    printf '%s\n' "$2" > "$body"
    python3 "$SCRIPT_DIR/backup_mail.py" "$CONF" "$1" "$body" "${3:-}" 2>>"$LOG" || rc=$?
    rm -f -- "$body"
    return "$rc"
}

on_exit() {
    local rc=$?
    trap - EXIT
    if ((${#TMP[@]})); then rm -f -- "${TMP[@]}"; fi
    if ((rc != 0)); then
        log "sauvegarde en échec (code $rc)"
        send_mail "[ALERTE] Échec de la sauvegarde $NAME ($MODE) sur $HOST" \
            "La sauvegarde « $MODE » a échoué sur $HOST. Dernières lignes du journal $LOG :

$(tail -n 20 "$LOG")" || log "impossible d'envoyer l'e-mail d'alerte"
    fi
    exit "$rc"
}
trap on_exit EXIT

if [[ -f $CONF ]]; then
    chmod 600 "$CONF"
else
    fail "fichier de configuration absent : $CONF"
fi

if [[ $MODE == test-mail ]]; then
    send_mail "Essai de sauvegarde StoreSuite depuis $HOST" "La configuration e-mail fonctionne." \
        || fail "envoi de l'e-mail d'essai impossible"
    log "SUCCÈS : e-mail d'essai envoyé"
    exit 0
fi

exec 9>"$BACKUP_DIR/.lock-$MODE"
flock -n 9 || fail "une sauvegarde « $MODE » est déjà en cours"

STAMP=$(date +%F_%Hh%Mm%S)

# Supprime les archives plus vieilles que N jours (seulement après un succès)
purge() { find "$BACKUP_DIR" -maxdepth 1 -type f -name "$1" -mmin +$(($2 * 1440)) -delete; }

backup_db() {
    local out=$BACKUP_DIR/${NAME}_db_$STAMP.sql.gz part tables size
    part=$out.part
    TMP+=("$part")

    log "dump de la base (conteneur $DB_CONTAINER)"
    # Le mot de passe reste dans le conteneur : MYSQL_PWD, jamais en argument
    docker exec "$DB_CONTAINER" sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mariadb-dump -uroot --single-transaction --quick --routines --triggers --events "$MYSQL_DATABASE"' 2>>"$LOG" \
        | gzip -9 > "$part" || fail "le dump de la base a échoué"

    gzip -t "$part" 2>>"$LOG" || fail "archive corrompue"
    gzip -dc "$part" | tail -n 5 | grep '^-- Dump completed' >/dev/null || fail "dump incomplet (marqueur de fin absent)"
    tables=$(gzip -dc "$part" | grep -c '^CREATE TABLE' || true)
    ((tables > 0)) || fail "dump sans aucune table"
    size=$(stat -c %s "$part")

    mv "$part" "$out"
    log "dump vérifié : $out ($size octets, $tables tables)"
    purge "${NAME}_db_*.sql.gz" "$KEEP_DB_DAYS"
    purge 'db_*.sql.gz' "$KEEP_DB_DAYS"    # ancien nommage

    local subject="Sauvegarde $NAME du $(date +%d/%m/%Y) ($HOST)"
    local details="Base sauvegardée : $tables tables, $size octets compressés.
Fichier sur le serveur : $out"
    local rc=0
    # En pièce jointe, le fichier grossit d'environ 37 % (base64)
    if ((size * 137 / 100 <= MAX_MAIL_MB * 1048576)); then
        send_mail "$subject" "$details" "$out" || rc=$?
    else
        rc=3
    fi
    if ((rc == 3)); then
        log "pièce jointe trop volumineuse : envoi d'un avis sans le fichier"
        rc=0
        send_mail "$subject - fichier NON joint (trop volumineux)" "$details

Le fichier dépasse la limite du serveur mail ($MAX_MAIL_MB Mo) : récupérez-le sur le serveur." || rc=$?
    fi
    ((rc == 0)) || fail "dump conservé dans $out, mais l'e-mail n'a pas pu être envoyé"
    log "SUCCÈS : base sauvegardée et e-mail envoyé"
}

backup_files() {
    local out=$BACKUP_DIR/${NAME}_fichiers_$STAMP.tar.gz part rc=0
    part=$out.part
    TMP+=("$part")

    [[ -d $APP_DIR/uploads ]] || fail "dossier introuvable : $APP_DIR/uploads"
    log "archive de $APP_DIR/uploads"
    tar -czf "$part" -C "$APP_DIR" uploads 2>>"$LOG" || rc=$?
    # tar renvoie 1 si un fichier a changé pendant la lecture : l'archive reste valable
    ((rc <= 1)) || fail "tar a échoué (code $rc)"
    tar -tzf "$part" >/dev/null 2>>"$LOG" || fail "archive illisible"

    mv "$part" "$out"
    purge "${NAME}_fichiers_*.tar.gz" "$KEEP_FILES_DAYS"
    purge 'uploads_*.tar.gz' "$KEEP_FILES_DAYS"    # ancien nommage
    log "SUCCÈS : $out ($(stat -c %s "$out") octets)"
}

"backup_$MODE"
