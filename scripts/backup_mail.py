#!/usr/bin/env python3
"""Envoi SMTP pour backup.sh (bibliothèque standard uniquement).

Usage : backup_mail.py CONFIG SUJET FICHIER_CORPS [PIECE_JOINTE]
Codes : 0 envoyé, 1 erreur, 3 message trop volumineux pour le serveur.
Le mot de passe SMTP est lu dans CONFIG et n'est jamais affiché.
"""
import os
import smtplib
import ssl
import sys
from email.message import EmailMessage
from email.utils import formatdate, make_msgid


def read_conf(path):
    conf = {}
    with open(path, encoding="utf-8-sig") as handle:
        for line in handle:
            line = line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, value = line.split("=", 1)
            value = value.strip()
            if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
                value = value[1:-1]
            conf[key.strip()] = value
    return conf


def send(conf, subject, body, attachment):
    host = conf.get("SMTP_HOST")
    recipient = conf.get("MAIL_TO")
    sender = conf.get("MAIL_FROM") or conf.get("SMTP_USER")
    if not (host and recipient and sender):
        raise ValueError("SMTP_HOST, MAIL_TO et MAIL_FROM/SMTP_USER sont obligatoires")

    port = int(conf.get("SMTP_PORT") or 587)
    security = (conf.get("SMTP_SECURITY") or ("ssl" if port == 465 else "starttls")).lower()
    if security not in ("ssl", "starttls"):
        raise ValueError("SMTP_SECURITY doit valoir 'starttls' ou 'ssl'")

    message = EmailMessage()
    message["From"] = sender
    message["To"] = recipient
    message["Subject"] = subject
    message["Date"] = formatdate(localtime=True)
    message["Message-ID"] = make_msgid()
    message.set_content(body)
    if attachment:
        with open(attachment, "rb") as handle:
            message.add_attachment(handle.read(), maintype="application", subtype="gzip",
                                   filename=os.path.basename(attachment))

    context = ssl.create_default_context()
    if security == "ssl":
        server = smtplib.SMTP_SSL(host, port, timeout=120, context=context)
    else:
        server = smtplib.SMTP(host, port, timeout=120)
    with server:
        if security == "starttls":
            server.starttls(context=context)
        if conf.get("SMTP_USER"):
            server.login(conf["SMTP_USER"], conf.get("SMTP_PASS", ""))
        server.send_message(message)


def main():
    if len(sys.argv) < 4:
        print("usage : backup_mail.py CONFIG SUJET FICHIER_CORPS [PIECE_JOINTE]", file=sys.stderr)
        return 1
    attachment = sys.argv[4] if len(sys.argv) > 4 else ""
    try:
        with open(sys.argv[3], encoding="utf-8", errors="replace") as handle:
            body = handle.read()
        send(read_conf(sys.argv[1]), sys.argv[2], body, attachment)
    except smtplib.SMTPResponseException as error:
        print(f"e-mail : {type(error).__name__} (code SMTP {error.smtp_code})", file=sys.stderr)
        return 3 if error.smtp_code == 552 and attachment else 1
    except smtplib.SMTPException as error:
        print(f"e-mail : {type(error).__name__}", file=sys.stderr)
        return 1
    except (OSError, ValueError, UnicodeError) as error:
        print(f"e-mail : {type(error).__name__}: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
