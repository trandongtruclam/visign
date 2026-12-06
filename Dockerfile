# syntax=docker/dockerfile:1.7
# ViSign web (Next.js standalone). Secrets are runtime env (K8s Secret), never baked in;
# only NEXT_PUBLIC_* values are needed at build time because Next inlines them.
FROM node:20-alpine AS deps
WORKDIR /app
COPY package.json package-lock.json .npmrc ./
RUN npm ci

FROM node:20-alpine AS build
WORKDIR /app
COPY --from=deps /app/node_modules ./node_modules
COPY . .
ARG NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY
ARG NEXT_PUBLIC_APP_URL=http://localhost:3000
# Build-stage only. Runtime receives the real values from the Kubernetes Secret.
# The database URL is a placeholder so importing db/drizzle.ts does not throw
# while Next collects pages. It is not copied into the runtime image.
ARG DATABASE_URL=postgresql://build:build@127.0.0.1:5432/build
ARG CLERK_SECRET_KEY=sk_test_build_placeholder
ENV NEXT_TELEMETRY_DISABLED=1 \
    NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY=$NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY \
    NEXT_PUBLIC_APP_URL=$NEXT_PUBLIC_APP_URL \
    DATABASE_URL=$DATABASE_URL \
    CLERK_SECRET_KEY=$CLERK_SECRET_KEY
RUN npm run build

FROM node:20-alpine AS runtime
WORKDIR /app
ENV NODE_ENV=production NEXT_TELEMETRY_DISABLED=1 PORT=3000 HOSTNAME=0.0.0.0
RUN addgroup -g 1001 -S nodejs && adduser -S nextjs -u 1001 -G nodejs
COPY --from=build --chown=nextjs:nodejs /app/.next/standalone ./
COPY --from=build --chown=nextjs:nodejs /app/.next/static ./.next/static
COPY --from=build --chown=nextjs:nodejs /app/public ./public
USER 1001
EXPOSE 3000
CMD ["node", "server.js"]
