FROM node:22-bookworm-slim@sha256:bb1bfa8eeb0ecbb463fc52f1b689d147b73f53cc57ab6cf0d22eb27504e27070
WORKDIR /opt/tizzyq
COPY package.json package-lock.json ./
# Optional build-only public CA bundle for environments with an HTTPS proxy.
RUN --mount=type=secret,id=build_ca \
    if [ -s /run/secrets/build_ca ]; then export NODE_EXTRA_CA_CERTS=/run/secrets/build_ca; fi; \
    npm ci --ignore-scripts --omit=dev --no-audit --no-fund && \
    ./node_modules/.bin/codex cloud exec --help >/dev/null && \
    ./node_modules/.bin/codex cloud list --help >/dev/null && \
    npm cache clean --force
RUN mkdir -p /home/node/dot/cli /home/node/dot/tasks /etc/ssl/certs && \
    chmod 700 /home/node/dot /home/node/dot/cli /home/node/dot/tasks && \
    chown -R node:node /home/node/dot && \
    node -e "process.stdout.write(require('node:tls').rootCertificates.join('\n') + '\n')" >/etc/ssl/certs/ca-certificates.crt
ENV PATH="/opt/tizzyq/node_modules/.bin:${PATH}" CODEX_HOME=/home/node/dot/cli \
    DOT_STATE_DIR=/home/node/dot/tasks DOT_TOKEN_FILE=/home/node/dot/pairing \
    HOST=0.0.0.0 PORT=8787 SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
COPY --chown=root:root --chmod=0444 server.mjs container.mjs ./
USER node
EXPOSE 8787
HEALTHCHECK --interval=15s --timeout=5s --start-period=5s --retries=3 \
    CMD ["node","-e","fetch('http://127.0.0.1:8787/healthz').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"]
CMD ["node","container.mjs"]
