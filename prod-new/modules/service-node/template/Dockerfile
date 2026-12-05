# Runtime image: the pinned Node image (image.lock NODE_IMAGE), production dependencies only, the
# non-root `node` user. Node runs the TypeScript sources directly (type stripping), no build stage.
# Build with: docker build --build-arg NODE_IMAGE="$(sed -n 's/^NODE_IMAGE=//p' image.lock)" .
ARG NODE_IMAGE
FROM ${NODE_IMAGE}
ENV NODE_ENV=production
WORKDIR /app
COPY --chown=node:node package.json pnpm-lock.yaml pnpm-workspace.yaml ./
# pnpm is a build-time tool only; it is installed at the version package.json pins.
RUN npm install --global --ignore-scripts --no-audit --no-fund pnpm@10.34.3 \
 && pnpm install --frozen-lockfile --prod --ignore-scripts --ignore-pnpmfile \
 && npm uninstall --global pnpm
COPY --chown=node:node src ./src
USER node
EXPOSE 8080
ENV SVC_HOST=0.0.0.0
STOPSIGNAL SIGTERM
HEALTHCHECK --interval=15s --timeout=3s --start-period=5s CMD ["node","-e","fetch('http://127.0.0.1:8080/healthz').then(r=>process.exit(r.ok?0:1),()=>process.exit(1))"]
CMD ["node","src/main.ts"]
