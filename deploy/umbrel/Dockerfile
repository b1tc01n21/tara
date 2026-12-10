FROM node:24.23.0-alpine3.24@sha256:da569d43a16b0fb87cfd57abdbf55e8bf7175a19683ebca4328bbddb68061a4c
LABEL org.opencontainers.image.title="TARA Wallet" \
      org.opencontainers.image.source="https://github.com/b1tc01n21/tara"

WORKDIR /app
COPY hooks/runtime/backend ./backend
COPY hooks/runtime/web ./web
COPY LICENSE ./
RUN mkdir -p settings vault && chown node:node settings vault && chmod 0750 settings && chmod 0700 vault
USER node
EXPOSE 8080 8081
CMD ["node", "/app/backend/server.mjs"]
