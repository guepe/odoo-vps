ARG ODOO_VERSION=19.0
FROM odoo:${ODOO_VERSION}

USER root
COPY addons-requirements.txt /tmp/addons-requirements.txt
# Certaines dépendances (pydantic, via openai/anthropic) exigent des versions
# plus récentes de paquets fournis par Debian. pip ne peut pas désinstaller un
# paquet Debian ("RECORD file not found") : on installe donc d'abord ces
# paquets avec --ignore-installed, dans /usr/local, prioritaire sur
# /usr/lib/python3/dist-packages. Les paquets Debian restent intacts.
# Ajouter ici tout nouveau paquet qui échouerait de la même façon.
RUN pip3 install --break-system-packages --no-cache-dir --ignore-installed \
        typing_extensions idna \
    && pip3 install --break-system-packages --no-cache-dir -r /tmp/addons-requirements.txt
USER odoo
