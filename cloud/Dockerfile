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
 && fc-cache -f \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /tmp/xelatex-smoke \
 && printf '%s\n' \
    '\documentclass[11pt,letterpaper]{article}' \
    '\usepackage[margin=0.75in]{geometry}' \
    '\usepackage{fontspec,amsmath,amssymb,mathtools,xcolor,booktabs,tabularx,longtable,array,enumitem,titlesec,fancyhdr,lastpage,needspace}' \
    '\usepackage{tcolorbox}' \
    '\tcbuselibrary{breakable,skins}' \
    '\usepackage{pgfplots}' \
    '\pgfplotsset{compat=1.18}' \
    '\usepackage{hyperref,bookmark}' \
    '\IfFontExistsTF{TeX Gyre Pagella}{\setmainfont{TeX Gyre Pagella}}{\setmainfont{DejaVu Serif}}' \
    '\begin{document}' \
    '\begin{tcolorbox}[breakable,enhanced,title=Smoke]OK: $x^2+1 \implies x=\pm i$.\end{tcolorbox}' \
    '\begin{tikzpicture}\begin{axis}[width=5cm,height=3cm]\addplot coordinates {(0,0) (1,1)};\end{axis}\end{tikzpicture}' \
    '\end{document}' > /tmp/xelatex-smoke/tutorial.tex \
 && cd /tmp/xelatex-smoke \
 && openout_any=p openin_any=r xelatex -no-shell-escape -interaction=nonstopmode -halt-on-error tutorial.tex \
 && test -s /tmp/xelatex-smoke/tutorial.pdf \
 && rm -rf /tmp/xelatex-smoke \
 && cd /app
COPY package*.json ./
RUN npm ci --omit=dev
COPY --from=builder /app/dist ./dist
EXPOSE 8080
CMD ["node", "dist/server.cjs"]
