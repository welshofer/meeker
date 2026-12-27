# Multi-stage Cloud Run Dockerfile for Meeker backend
FROM node:22-slim AS builder
WORKDIR /app
COPY package*.json ./
RUN npm ci
COPY tsconfig.json ./
COPY src ./src
RUN npm run build

FROM node:22-slim AS runner
WORKDIR /app
ENV NODE_ENV=production
ENV PORT=8080
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
    ffmpeg \
    librsvg2-bin \
    fonts-dejavu-core \
    fonts-liberation \
    fonts-noto-core \
    fonts-texgyre \
    lmodern \
    texlive-xetex \
    texlive-latex-recommended \
    texlive-latex-extra \
    texlive-pictures \
    texlive-fonts-recommended \
 && rm -rf /var/lib/apt/lists/*
COPY package*.json ./
RUN npm ci --omit=dev
COPY --from=builder /app/dist ./dist
EXPOSE 8080
CMD ["node", "dist/server.cjs"]
