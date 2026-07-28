ARG ODOO_VERSION=19.0
FROM odoo:${ODOO_VERSION}

USER root
COPY addons-requirements.txt /tmp/addons-requirements.txt
RUN pip3 install --break-system-packages --no-cache-dir -r /tmp/addons-requirements.txt
USER odoo
