#!/bin/bash
set -e

# Le volume ./uploads (bind mount) appartient à root sur l'hôte : donner l'accès à Apache
mkdir -p /var/www/html/uploads/logos /var/www/html/uploads/produits /var/www/html/uploads/utilisateurs
chown -R www-data:www-data /var/www/html/uploads
chmod -R 775 /var/www/html/uploads

# Cron : journal accessible à www-data + variables de connexion à la base
touch /var/log/bilan_journalier.log
chown www-data:www-data /var/log/bilan_journalier.log
: > /etc/couture-cron.env
for v in DB_HOST DB_NAME DB_USER DB_PASS; do
    printf 'export %s=%q\n' "$v" "${!v-}" >> /etc/couture-cron.env
done
chown www-data:www-data /etc/couture-cron.env
chmod 600 /etc/couture-cron.env

# Démarrer le service cron
service cron start

# Lancer Apache en premier plan
exec apache2-foreground
