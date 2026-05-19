#!/bin/bash
#
# run_adcc_eval.sh
# =================
# 根据当前任务的 Dockerfile 构建 Docker 环境，
# 在容器中安装并运行 ad-cc (bun run dev) agent，
# 执行单测并输出结果。
#
# 用法:
#   ./run_adcc_eval.sh                    # 运行完整流程
#   ./run_adcc_eval.sh --skip-agent       # 跳过 agent 执行，只跑验证器
#   ./run_adcc_eval.sh --skip-verifier    # 跳过验证器，只跑 agent
#

set -euo pipefail

# ============================================================
# 配置区
# ============================================================

# 当前任务目录
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
TASK_DIR="${SCRIPT_DIR}"
ENV_DIR="${TASK_DIR}/environment"
TESTS_DIR="${TASK_DIR}/tests"

# Agent 工程路径
AGENT_SRC="/Users/mixinju/code/agent/ad-cc"

# Claude 配置目录（包含 API key、模型配置、credentials 等）
CLAUDE_HOME="${HOME}/.claude"

# Docker 平台（Zulu JDK 7 只有 amd64，arm64 Mac 必须模拟 x86_64）
DOCKER_PLATFORM="linux/amd64"

# Docker 镜像名（基于任务名）
IMAGE_TAG="legacy-bench-6fe1ab-mtom"
CONTAINER_NAME="lb-adcc-eval-$$"

# 超时设置
AGENT_TIMEOUT=600
VERIFIER_TIMEOUT=300

# 结果输出目录
RESULT_DIR="${SCRIPT_DIR}/.eval-result"
TIMESTAMP="$(date '+%Y-%m-%d__%H-%M-%S')"

# 参数解析
SKIP_AGENT=false
SKIP_VERIFIER=false

while [[ $# -gt 0 ]]; do
    case "$1" in
        --skip-agent) SKIP_AGENT=true; shift ;;
        --skip-verifier) SKIP_VERIFIER=true; shift ;;
        --help|-h)
            echo "Usage: $0 [OPTIONS]"
            echo "  --skip-agent      Skip agent execution, only run verifier"
            echo "  --skip-verifier   Skip verifier, only run agent"
            echo "  --help            Show this help"
            exit 0
            ;;
        *) echo "未知参数: $1"; exit 1 ;;
    esac
done

# ============================================================
# 工具函数
# ============================================================

log_info()  { echo "[$(date '+%H:%M:%S')] [INFO]  $*"; }
log_warn()  { echo "[$(date '+%H:%M:%S')] [WARN]  $*" >&2; }
log_error() { echo "[$(date '+%H:%M:%S')] [ERROR] $*" >&2; }

separator() { echo "============================================================"; }

# ============================================================
# 前置检查
# ============================================================

separator
log_info "Legacy Bench - ad-cc 单任务评测脚本"
log_info "任务: 6fe1ab-java7-mtom-attachment-corruption-fix"
separator

if ! command -v docker &>/dev/null; then
    log_error "docker 未找到，请先安装 Docker Desktop"
    exit 1
fi

if ! docker info &>/dev/null 2>&1; then
    log_error "Docker daemon 未运行，请启动 Docker Desktop"
    exit 1
fi

if [[ ! -d "$AGENT_SRC" ]]; then
    log_error "Agent 源码目录不存在: ${AGENT_SRC}"
    exit 1
fi

if [[ ! -f "${ENV_DIR}/Dockerfile" ]]; then
    log_error "Dockerfile 不存在: ${ENV_DIR}/Dockerfile"
    exit 1
fi

# 创建结果目录
mkdir -p "${RESULT_DIR}"

# ============================================================
# Step 1: 构建 Docker 镜像
# ============================================================

log_info "[Step 1/4] 构建 Docker 镜像: ${IMAGE_TAG}"
BUILD_START=$(date +%s)

# 在 environment 目录下创建 ad-cc-src 软链接，使 Dockerfile 能 COPY 到源码
# （Docker build context 只能引用构建目录内的文件）
ADCC_SYMLINK="${ENV_DIR}/ad-cc-src"
if [[ -L "${ADCC_SYMLINK}" ]] || [[ -e "${ADCC_SYMLINK}" ]]; then
    rm -f "${ADCC_SYMLINK}"
fi
ln -s "${AGENT_SRC}" "${ADCC_SYMLINK}"

docker build --platform "${DOCKER_PLATFORM}" \
    -t "${IMAGE_TAG}" \
    "${ENV_DIR}" \
    > "${RESULT_DIR}/build.log" 2>&1

# 清理软链接
rm -f "${ADCC_SYMLINK}"

if [[ $? -ne 0 ]]; then
    log_error "Docker 镜像构建失败！查看日志: ${RESULT_DIR}/build.log"
    cat "${RESULT_DIR}/build.log"
    exit 1
fi

BUILD_END=$(date +%s)
BUILD_DURATION=$((BUILD_END - BUILD_START))
log_info "Docker 镜像构建成功 (耗时 ${BUILD_DURATION}s)"

# ============================================================
# Step 2: 启动容器 & 安装 ad-cc
# ============================================================

log_info "[Step 2/4] 启动容器..."

# 启动容器（挂载 agent 源码、~/.claude 配置目录、~/.claude.json）
docker run -d \
    --platform "${DOCKER_PLATFORM}" \
    --name "${CONTAINER_NAME}" \
    --rm \
    --privileged \
    -e HOME="/root" \
    -e IS_SANDBOX=1 \
    -v "${AGENT_SRC}:/app/ad-cc-src" \
    -v "${CLAUDE_HOME}:/root/.claude" \
    -v "${HOME}/.claude.json:/root/.claude.json" \
    -w "/workspace" \
    "${IMAGE_TAG}" \
    sleep infinity > /dev/null 2>&1

if [[ $? -ne 0 ]]; then
    log_error "容器启动失败！"
    exit 1
fi

# 等待容器就绪
sleep 2

# 确保 /workspace 存在
docker exec "${CONTAINER_NAME}" mkdir -p /workspace /logs/verifier

log_info "容器已启动: ${CONTAINER_NAME}"

# ---- 安装 bun 运行时 ----
log_info "安装 bun 运行时..."
if ! docker exec "${CONTAINER_NAME}" which bun >/dev/null 2>&1; then
    docker exec "${CONTAINER_NAME}" bash -c "
        curl -fsSL https://bun.sh/install | bash
    " >> "${RESULT_DIR}/setup.log" 2>&1 || {
        log_warn "bun 安装可能有问题，继续尝试..."
    }
else
    log_info "bun 已存在，跳过安装"
fi

# ---- 全局注册 adcc 命令 (bun link) ----
log_info "全局注册 adcc 命令 (bun link)..."
docker exec \
    -e BUN_INSTALL="/root/.bun" \
    -e PATH="/root/.bun/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
    -e HOME="/root" \
    "${CONTAINER_NAME}" \
    bash -c "
        export BUN_INSTALL=\"/root/.bun\"
        export PATH=\"\${BUN_INSTALL}/bin:\${PATH}\"
            cd /app/ad-cc-src && bun install --no-save 2>/dev/null && bun link
    " >> "${RESULT_DIR}/setup.log" 2>&1

# 验证 adcc 是否全局可用
if docker exec \
    -e BUN_INSTALL="/root/.bun" \
    -e PATH="/root/.bun/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
    "${CONTAINER_NAME}" \
    which adcc >/dev/null 2>&1; then
    log_info "adcc 已全局注册: $(docker exec ${CONTAINER_NAME} which adcc)"
else
    log_warn "adcc 全局注册失败，将回退到 bun run dev 方式运行"
fi

# ============================================================
# Step 3: 在容器中运行 ad-cc Agent
# ============================================================

if [[ "$SKIP_AGENT" == "true" ]]; then
    log_info "[Step 3/4] **跳过 Agent 执行** (--skip-agent)"
else
    log_info "[Step 3/4] 运行 ad-cc Agent..."

    # 读取 instruction
    INSTRUCTION=$(cat "${TASK_DIR}/instruction.md")

    # 转义单引号
    ESCAPED_INSTRUCTION=$(echo "$INSTRUCTION" | sed "s/'/'\\\\''/g")

    AGENT_START=$(date +%s)

    # 执行 adcc (优先使用全局 adcc 命令，回退到 bun run dev)
    log_info "执行命令: adcc  --dangerously-skip-permissions --print --output-format json --max-turns 50 '<instruction>'"
    log_info "(timeout=${AGENT_TIMEOUT}s)"

    set +e
    docker exec \
        -e BUN_INSTALL="/root/.bun" \
        -e PATH="/root/.bun/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin" \
        -e HOME="/root" \
        -i "${CONTAINER_NAME}" \
        bash -c "
            export BUN_INSTALL=\"/root/.bun\"
            export PATH=\"\${BUN_INSTALL}/bin:\${PATH}\"
            if command -v adcc >/dev/null 2>&1; then
                adcc  --dangerously-skip-permissions --print --output-format json --max-turns 50 '${ESCAPED_INSTRUCTION}'
            else
                cd /app/ad-cc-src && bun run dev --print --output-format json --max-turns 50 '${ESCAPED_INSTRUCTION}'
            fi
        " \
        > "${RESULT_DIR}/agent_stdout.raw" \
        2>"${RESULT_DIR}/agent_stderr.log"
    AGENT_EXIT_CODE=$?
    set -e

    AGENT_END=$(date +%s)
    AGENT_DURATION=$((AGENT_END - AGENT_START))

    log_info "Agent 执行完成: exit_code=${AGENT_EXIT_CODE}, 耗时=${AGENT_DURATION}s"

    # 解析 agent 输出
    log_info "解析 Agent 输出..."
    python3 << PYEOF
import json, sys, os, re

result_dir = "${RESULT_DIR}"
stdout_file = os.path.join(result_dir, "agent_stdout.raw")
stderr_file = os.path.join(result_dir, "agent_stderr.log")

stdout = ""
try:
    with open(stdout_file, "r") as f:
        stdout = f.read()
except:
    pass

stderr = ""
try:
    with open(stderr_file, "r") as f:
        stderr = f.read()
except:
    pass

result = {
    "exit_code": os.environ.get("AGENT_EXIT_CODE", "?"),
    "duration_sec": int(os.environ.get("AGENT_DURATION", 0)),
    "stdout_len": len(stdout),
    "stderr_len": len(stderr),
    "n_input_tokens": None,
    "n_output_tokens": None,
    "n_cache_tokens": None,
    "cost_usd": None,
    "num_turns": None,
    "stop_reason": None,
}

if not stdout.strip():
    result["parse_error"] = "empty_stdout"
    with open(f"{result_dir}/agent_result.json", "w") as f:
        json.dump(result, f, indent=2, ensure_ascii=False)
    print(json.dumps(result, indent=2, ensure_ascii=False))
    sys.exit(0)

# 尝试提取 JSON
json_str = None
text = stdout.strip()

try:
    data = json.loads(text)
    json_str = text
except:
    pass

if not json_str:
    brace_start = text.rfind("{")
    if brace_start >= 0:
        depth = 0
        for i in range(brace_start, len(text)):
            if text[i] == "{":
                depth += 1
            elif text[i] == "}":
                depth -= 1
                if depth == 0:
                    candidate = text[brace_start:i+1]
                    try:
                        json.loads(candidate)
                        json_str = candidate
                    except:
                        pass
                    break

if json_str:
    try:
        data = json.loads(json_str)

        for key in ("total_cost_usd", "cost_usd", "totalCostUSD", "cost"):
            val = data.get(key)
            if isinstance(val, (int, float)) and val >= 0:
                result["cost_usd"] = float(val)
                break

        usage = data.get("usage", {})
        if isinstance(usage, dict):
            def to_int(v):
                return int(v) if isinstance(v, (int, float)) and v >= 0 else None
            result["n_input_tokens"] = to_int(usage.get("input_tokens"))
            result["n_output_tokens"] = to_int(usage.get("output_tokens"))
            cache_t = to_int(usage.get("cache_creation_input_tokens")) or to_int(usage.get("cache_read_input_tokens"))
            result["n_cache_tokens"] = cache_t

        result["num_turns"] = data.get("num_turns")
        result["stop_reason"] = data.get("stop_reason")
        result["parsed"] = True
    except Exception as e:
        result["parse_error"] = str(e)
        result["stdout_tail"] = stdout[-500:] if len(stdout) > 500 else stdout
else:
    result["parse_error"] = "no_json_found"
    result["stdout_tail"] = stdout[-500:] if len(stdout) > 500 else stdout

with open(f"{result_dir}/agent_result.json", "w") as f:
    json.dump(result, f, indent=2, ensure_ascii=False)

print(json.dumps(result, indent=2, ensure_ascii=False))
PYEOF

fi

# ============================================================
# Step 4: 运行验证器（单测）
# ============================================================

if [[ "$SKIP_VERIFIER" == "true" ]]; then
    log_info "[Step 4/4] **跳过验证器** (--skip-verifier)"
else
    log_info "[Step 3/4 或 4/4] 运行验证器（单测）..."

    VERIFIER_START=$(date +%s)

    # 复制测试文件到容器
    docker cp "${TESTS_DIR}/." "${CONTAINER_NAME}:/tests/"

    # 确保 verifier 目录存在
    docker exec "${CONTAINER_NAME}" mkdir -p /logs/verifier

    # 执行 test.sh
    log_info "执行 pytest 单测..."
    set +e
    docker exec \
        -e PYTHONDONTWRITEBYTECODE=1 \
        "${CONTAINER_NAME}" \
        bash /tests/test.sh \
        > "${RESULT_DIR}/verifier_stdout.log" \
        2>"${RESULT_DIR}/verifier_stderr.log"
    VERIFIER_EXIT_CODE=$?
    set -e

    VERIFIER_END=$(date +%s)
    VERIFIER_DURATION=$((VERIFIER_END - VERIFIER_START))

    # 从容器读取 reward
    REWARD=$(docker exec "${CONTAINER_NAME}" cat /logs/verifier/reward.txt 2>/dev/null || echo "0")
    REWARD=$(echo "$REWARD" | tr -d '[:space:]')

    # 复制完整 verifier 日志
    docker cp "${CONTAINER_NAME}:/logs/verifier/." "${RESULT_DIR}/verifier/" 2>/dev/null || true

    log_info "=========================================="
    log_info "验证器（单测）结果:"
    log_info "  exit_code : ${VERIFIER_EXIT_CODE}"
    log_info "  reward    : ${REWARD}  (1=通过, 0=失败)"
    log_info "  耗时      : ${VERIFIER_DURATION}s"
    log_info "=========================================="

    # 输出单测详细结果
    if [[ -f "${RESULT_DIR}/verifier_stdout.log" ]]; then
        log_info "--- 单测详细输出 ---"
        cat "${RESULT_DIR}/verifier_stdout.log"
        log_info "--- 输出结束 ---"
    fi

    if [[ -f "${RESULT_DIR}/verifier_stderr.log" ]] && [[ -s "${RESULT_DIR}/verifier_stderr.log" ]]; then
        log_warn "--- 单测错误输出 ---"
        cat "${RESULT_DIR}/verifier_stderr.log"
        log_warn "--- 错误结束 ---"
    fi
fi

# ============================================================
# 清理容器
# ============================================================

log_info "清理容器: ${CONTAINER_NAME}"
docker stop "${CONTAINER_NAME}" >/dev/null 2>&1 || true

# ============================================================
# 最终汇总
# ============================================================

separator
log_info "评测完成!"
log_info "结果目录: ${RESULT_DIR}"
log_info "文件列表:"
ls -la "${RESULT_DIR}/" 2>/dev/null || true
separator

# 输出最终结论
if [[ "$SKIP_VERIFIER" != "true" ]]; then
    if [[ "${REWARD}" == "1" ]]; then
        log_info "🎉 结论: 所有单测通过! (reward=1)"
        exit 0
    else
        log_error "❌ 结论: 单测未全部通过 (reward=${REWARD})"
        exit 1
    fi
fi
