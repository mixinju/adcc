# --platform linux/amd64 是必须的：Zulu JDK 7 没有 arm64 包，只能用 x86_64
FROM --platform=linux/amd64 python:3.13-slim-bookworm

WORKDIR /app

# ============================================================
# 1) 安装 JDK 7 (Zulu)
# ============================================================
RUN apt-get update && apt-get install -y wget gnupg junit4 ca-certificates unzip curl && \
    wget -qO - https://repos.azul.com/azul-repo.key | gpg --dearmor -o /usr/share/keyrings/azul.gpg && \
    echo "deb [signed-by=/usr/share/keyrings/azul.gpg] https://repos.azul.com/zulu/deb stable main" > /etc/apt/sources.list.d/zulu.list && \
    apt-get update && apt-get install -y zulu7-jdk && \
    rm -rf /var/lib/apt/lists/*

ENV JAVA_HOME=/usr/lib/jvm/zulu7
ENV PATH=$JAVA_HOME/bin:$PATH

# ============================================================
# 2) 安装 pytest
# ============================================================
RUN pip install pytest==8.4.2

# ============================================================
# 3) 安装 Bun 运行时
# ============================================================
RUN wget -qO- https://bun.sh/install | bash
ENV BUN_INSTALL="/root/.bun"
ENV PATH="${BUN_INSTALL}/bin:${PATH}"

# ============================================================
# 4) ad-cc (Claude Code CLI) 运行时准备
# ============================================================
# ad-cc 源码通过 volume 挂载到 /ad-cc-src，容器启动后由 run_eval.sh 执行：
#   bun install --no-save && 创建 /usr/local/bin/claude wrapper
WORKDIR /app

# ============================================================
# 5) 复制任务源码 & 数据
# ============================================================
COPY src/ /app/src/
COPY data/ /app/data/

RUN mkdir -p /app/bin /app/output
