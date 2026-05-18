# Advisor Mode 设计方案

## 概述

Advisor 模式是一种双模型协作架构：Sonnet/Haiku 作为 Executor 端到端执行任务，Opus 作为 Advisor 在关键决策点提供指导。

### 角色定义

| 角色 | 模型 | 职责 | 约束 |
|------|------|------|------|
| Executor | Sonnet/Haiku | 调用工具、读取结果、迭代推进 | 主循环执行者 |
| Advisor | Opus | 提供方案/纠正/停止信号 | 不调用工具、不产生用户可见输出 |

### 设计目标

- 用 token 成本换取决策质量——常规操作走便宜模型，关键决策点消耗 Opus
- 客户端实现，不依赖服务端注入

---

## 核心架构：自愿 + 强制双机制

纯工具方案（模型自主决定何时咨询）有两个失败模式：

1. **过度咨询**：Executor 不自信 → 每步都问 → 成本接近直接用 Opus
2. **咨询不足**：Executor 过于自信 → 从不问 → Advisor 形同虚设

因此采用 **自愿 + 强制** 的组合方案。

### 架构图

```
query loop (Sonnet/Haiku)
  │
  ├── 每轮 after response ──→ checkAdvisorTriggers()
  │     ├── error_count > threshold?        → 强制咨询
  │     ├── turns_without_progress > N?     → 强制咨询
  │     ├── destructive_action_detected?    → 强制咨询
  │     └── turns_since_last_consult > M?   → 强制咨询（兜底）
  │
  ├── 模型主动调 ConsultAdvisor tool ──→ 自愿咨询（受 rate limit）
  │
  └── Advisor 返回 stop signal ──→ 暂停执行，报告用户
```

---

## 机制一：自愿调用（ConsultAdvisor Tool）

### 工具定义

- 路径：`packages/builtin-tools/src/tools/AdvisorTool/`
- Executor 在不确定时主动调用
- Tool prompt 中明确给出调用标准（仅在架构选择、方案不确定、遇到无法自行解决的问题时）

### Rate Limit 控制

- 冷却期：连续 N 轮内最多调用一次，防止滥用
- 每个 session 可配置最大咨询次数

### 输入

```typescript
{
  question: string       // Executor 的具体问题
  context?: string       // 可选的补充上下文
  options?: string[]     // 可选的候选方案列表
}
```

### 输出（Advisor 响应格式）

```typescript
{
  type: 'plan' | 'correction' | 'stop'
  content: string        // 指导内容
  reason?: string        // 决策理由
}
```

- `plan`：提供执行方案，Executor 按方案继续
- `correction`：纠正当前方向，Executor 调整后继续
- `stop`：要求停止，Executor 暂停并报告用户

---

## 机制二：强制触发（Turn Loop 拦截）

在 query loop 中加入检查点，满足以下条件时系统自动咨询 Advisor：

### 触发条件

| 条件 | 阈值 | 说明 |
|------|------|------|
| 连续 tool error | 3 次 | Executor 卡住了 |
| 累计 token 无进展 | 可配置 | 空转消耗 |
| 破坏性操作 | 即时 | git push --force、rm -rf、大规模文件删除 |
| 轮次兜底 | 每 M 轮 | 防止完全不咨询 |

### 实现位置

在 `src/query.ts` 的 turn loop 中，每轮 response 处理完后调用 `checkAdvisorTriggers()`：

```typescript
// query.ts turn loop 伪代码
while (shouldContinue) {
  const response = await callModel(executor_model, messages, tools)
  
  // 处理 response...
  
  // 强制触发检查
  const trigger = checkAdvisorTriggers({
    errorCount,
    turnsSinceLastConsult,
    turnsWithoutProgress,
    pendingActions,
  })
  
  if (trigger) {
    const guidance = await consultAdvisor(messages, trigger.reason)
    // 将 guidance 注入到 messages 中作为 system/user message
    applyAdvisorGuidance(guidance, messages)
  }
}
```

---

## Advisor API 调用方式

参考 `compactConversation` 中 `streamCompactSummary` 的模式：

- Fork 一个单轮对话给 Opus
- `thinkingConfig: { type: 'disabled' }` 或按需启用
- `tools: []`（Advisor 不调用任何工具）
- System prompt 定义 Advisor 角色和输出格式
- 传入共享上下文（当前对话历史或摘要）

### 上下文裁剪

Advisor 不需要看完整对话的每个 tool result，可以：

- 只传最近 N 轮对话
- 或传 compact summary + 最近几轮
- 传当前 task list 状态
- 传 Executor 的具体问题

---

## 模型配置

### 双模型路由

```typescript
// 主循环模型（Executor）
getMainLoopModel()  // → Sonnet/Haiku

// Advisor 模型
getAdvisorModel()   // → Opus
```

### 配置方式

- 环境变量：`ADVISOR_MODEL=claude-opus-4-7`
- settings.json：`{ "advisorModel": "claude-opus-4-7" }`
- CLI flag：`--advisor-model`

---

## Feature Gate

```typescript
import { feature } from 'bun:bundle'

if (feature('ADVISOR_MODE')) {
  // 启用 Advisor 相关逻辑
}
```

- 环境变量：`FEATURE_ADVISOR_MODE=1`
- 在 `build.ts` 的 `DEFAULT_BUILD_FEATURES` 中默认关闭，dev mode 可开启

---

## 成本追踪

在 `src/cost-tracker.ts` 中区分：

- Executor token 消耗（Sonnet/Haiku 费率）
- Advisor token 消耗（Opus 费率）
- 咨询次数统计
- 平均每次咨询的 token 消耗

---

## 与现有系统的集成点

| 模块 | 集成方式 |
|------|----------|
| `src/query.ts` | Turn loop 中加入强制触发检查 |
| `src/QueryEngine.ts` | 管理 advisor 相关状态（咨询次数、上次咨询轮次） |
| `packages/builtin-tools/` | 新增 AdvisorTool |
| `src/utils/model/` | 新增 `getAdvisorModel()` |
| `src/cost-tracker.ts` | 区分 executor/advisor 成本 |
| `src/services/api/claude.ts` | 复用现有 API 调用，指定 Opus 模型 |

---

## 防递归

- Advisor 的工具列表为空（`tools: []`），不可能调用 ConsultAdvisor
- Advisor 调用本身不计入 Executor 的 turn count
- 强制触发有 debounce，同一触发原因不会连续触发

---

## 后续考虑

- Advisor 响应的缓存：相似问题不重复咨询
- Advisor 上下文窗口管理：长会话中如何高效传递上下文
- 多 Advisor 策略：不同领域（安全、架构、测试）用不同 prompt
- 与 Plan Mode 的配合：Plan Mode 下是否跳过 Advisor（已有 Opus 直接规划）
