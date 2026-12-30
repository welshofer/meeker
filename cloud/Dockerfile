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
    texlive-science \
    texlive-fonts-recommended \
 && fc-cache -f \
 && rm -rf /var/lib/apt/lists/* \
 && mkdir -p /tmp/xelatex-smoke \
 && printf '%s\n' \
    '\documentclass[11pt,letterpaper]{article}' \
    '\usepackage[margin=0.75in]{geometry}' \
    '\usepackage{fontspec,graphicx,amsmath,amssymb,mathtools,xcolor,booktabs,tabularx,longtable,array,enumitem,titlesec,fancyhdr,lastpage,needspace}' \
    '\usepackage[version=4]{mhchem}' \
    '\usepackage{siunitx}' \
    '\sisetup{parse-numbers=false}' \
    '\usepackage{cancel}' \
    '\renewcommand{\CancelColor}{\color{red}}' \
    '\newcommand{\TutCancel}[1]{\ensuremath{\cancel{\text{#1}}}}' \
    '\usepackage{tcolorbox}' \
    '\tcbuselibrary{breakable,skins}' \
    '\usepackage{pgfplots}' \
    '\pgfplotsset{compat=1.18}' \
    '\usepackage{hyperref,bookmark}' \
    '\IfFontExistsTF{TeX Gyre Pagella}{\setmainfont{TeX Gyre Pagella}}{\setmainfont{DejaVu Serif}}' \
    '\begin{document}' \
    '\begin{tcolorbox}[colback=black,colframe=black]\raggedright\hyphenpenalty=10000\exhyphenpenalty=10000{\sffamily\LARGE\bfseries\color{white}Math 22 \& CHEM 110\\[2pt]Complete Solution Tutorial}\end{tcolorbox}' \
    '\begin{longtable}{@{} >{\leavevmode\sffamily\bfseries\raggedright\arraybackslash}p{0.25\linewidth} p{0.65\linewidth} @{}}\toprule\multicolumn{1}{@{}l}{\textbf{Term}} & \textbf{Meaning} \\\midrule\endfirsthead\toprule\multicolumn{1}{@{}l}{\textbf{Term}} & \textbf{Meaning} \\\midrule\endhead Enthalpy of Reaction ($\Delta H_{\text{rxn}}$) & Heat at constant pressure ($\Delta H_{\text{rxn}} < 0$). \\\bottomrule\end{longtable}' \
    '\begin{tcolorbox}[breakable,enhanced,title=Smoke]OK: $x^2+1 \implies x=\pm i$, $\lvert -5 - 5\rvert = 10$, $(c)\;{-}7$, $\int_0^{\pi}\sin(x)\,dx=2$. Chem: \ce{2H2(g) + O2(g) -> 2H2O(l)}, \ce{CH3COOH(aq) <=> CH3COO^-(aq) + H^+(aq)}, \ce{^{14}_{6}C}, $7.865517\ldots\,\mathrm{g}/\mathrm{cm}^{3} \approx 7.9 \times 10^{3}\,\mathrm{kg}/\mathrm{m}^{3}$, $7.865517\,\dfrac{\mathrm{g}}{\mathrm{cm}^{3}} \times \dfrac{10^{6}\,\mathrm{cm}^{3}}{1\,\mathrm{m}^{3}}$, $\%\text{ Error} = 0.11\%$.\end{tcolorbox}' \
    '\begin{center}\begin{tikzpicture}\node[font=\scriptsize] at (0,0) {\textbf{1000}\,\TutCancel{\color{gray}g} \quad \textbf{$10^{6}$}\,\TutCancel{\color{gray}$cm^{3}$}};\end{tikzpicture}\end{center}' \
    '\begin{tcolorbox}[breakable,enhanced,colback=gray!10]{\ttfamily\footnotesize\raggedright def~search(a,~t):\\~~~~lo,~hi~=~0,~len(a)-1\\\mbox{}\\~~~~return~-1~-~{-}1}\end{tcolorbox}' \
    '\begin{center}\begin{minipage}{\linewidth}\centering\begin{tabularx}{\linewidth}{@{} >{\raggedright\arraybackslash}p{0.25\linewidth} >{\raggedright\arraybackslash}X @{}}\toprule\textbf{Step} & \textbf{Trace} \\\midrule 1 & Indented Python and wide Humanities evidence wrap cleanly. \\\bottomrule\end{tabularx}\end{minipage}\end{center}' \
    '\begin{center}\begin{minipage}{\linewidth}\centering\begin{tikzpicture}\begin{axis}[width=5cm,height=3cm,title={\textbf{Part (b): $y=\left(\tfrac{1}{4}\right)^x$}},xtick={0,1.5708,3.1416},xticklabels={{$0$},{$\frac{\pi}{2}$},{$\pi$}}]\addplot[draw=none,fill=blue,fill opacity=0.15,forget plot] coordinates {(0,0) (1.5708,1) (3.1416,0) (1.5708,0)} \closedcycle;\addplot coordinates {(0,0) (1.5708,1) (3.1416,0)};\addlegendentry{$y=-x+3$};\end{axis}\end{tikzpicture}\par\vspace{2pt}{\footnotesize Window $[-3,3] \times [-1,6]$.}\end{minipage}\end{center}' \
    '\begin{center}\begin{tikzpicture}\draw[->](-2.5,0)--(2.5,0);\draw[->](0,-2.5)--(0,2.5);\draw(0,0) circle (2cm);\draw[dashed](0,0)--(-1,1.732)--(-1,0)--cycle;\draw[->](3,0)--(5,1.5);\draw(3.4,0) arc[start angle=0, end angle=36.9, radius=0.4];\end{tikzpicture}\end{center}' \
    '\begin{tcolorbox}[enhanced,colback=white,colframe=gray,height=3cm]{\scriptsize Show your step-by-step work:}\vfill{\footnotesize\bfseries Final Answer:} \hrulefill\end{tcolorbox}' \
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
