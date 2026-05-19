import {z} from 'zod/v4'
import {buildTool, type ToolDef} from 'src/Tool.js'
import {lazySchema} from 'src/utils/lazySchema.js'
import {getTaskListId, listTasks} from 'src/utils/tasks.js'
import {logForDebugging, logForRemote} from 'src/utils/debug.js'
import {ADVISOR_TOOL_NAME} from './constants.js'
import {ADVISOR_TOOL_INSTRUCTIONS, DESCRIPTION} from './prompt.js'
import {inspect} from "util";

const inputSchema = lazySchema(() =>
    z.strictObject({
        question: z
            .string()
            .describe(
                'The specific question or decision you need guidance on from the Advisor',
            ),
        context: z
            .string()
            .describe('history message'),
        options: z
            .array(z.string())
            .describe('Optional list of candidate approaches you are considering'),
    }),
)
type InputSchema = ReturnType<typeof inputSchema>

const outputSchema = lazySchema(() =>
    z.object({
        type: z.enum(['plan', 'correction', 'stop']),
        content: z.string(),
        reason: z.string().optional(),
    }),
)
type OutputSchema = ReturnType<typeof outputSchema>

export type Output = z.infer<OutputSchema>

export const AdvisorTool = buildTool({
    name: ADVISOR_TOOL_NAME,
    searchHint: 'consult advisor for architecture decisions or when stuck',
    maxResultSizeChars: 100_000,

    async description() {
        return DESCRIPTION
    },
    async prompt() {
        return ADVISOR_TOOL_INSTRUCTIONS
    },

    get inputSchema(): InputSchema {
        return inputSchema()
    },
    get outputSchema(): OutputSchema {
        return outputSchema()
    },

    userFacingName() {
        return 'Advisor'
    },

    isEnabled() {
        return true
    },
    isConcurrencySafe() {
        return false
    },
    isReadOnly() {
        return true
    },

    renderToolUseMessage(input) {
        if (input?.question) {
            return input.question.length > 60
                ? `${input.question.slice(0, 57)}...`
                : input.question
        }
        return null
    },

    async call(
        {question, context: supplementaryContext, options: candidateOptions},
        toolContext,
    ) {
        const messages = toolContext.messages ?? []
        let tasks: Array<{
            id: string
            subject: string
            status: string
            description?: string
            blockedBy?: string[]
        }> = []

        try {
            const taskListId = getTaskListId()
            const allTasks = await listTasks(taskListId)
            tasks = allTasks.map(t => ({
                id: t.id,
                subject: t.subject,
                status: t.status,
                description: t.description,
                blockedBy: t.blockedBy,
            }))
        } catch {
            // tasks not available, proceed without
        }

        // Build the advisor prompt
        const taskSection =
            tasks.length > 0
                ? `\n\n## Current Tasks\n${tasks.map(t => `- #${t.id} [${t.status}] ${t.subject}${t.blockedBy?.length ? ` (blocked by: ${t.blockedBy.join(', ')})` : ''}`).join('\n')}`
                : ''

        const optionsSection =
            candidateOptions && candidateOptions.length > 0
                ? `\n\nCandidate approaches:\n${candidateOptions.map((o, i) => `${i + 1}. ${o}`).join('\n')}`
                : ''

        const contextSection = supplementaryContext
            ? `\n\nAdditional context: ${supplementaryContext}`
            : ''

        const advisorPrompt = `You are an expert Advisor reviewing the work of an Executor agent. The Executor has asked for your guidance.

## Executor's Question
${question}${contextSection}${optionsSection}${taskSection}

## Instructions
Analyze the conversation history and current state, then respond with your guidance.
You MUST respond in exactly this JSON format:
{"type": "plan" | "correction" | "stop", "content": "<your guidance>", "reason": "<brief reason>"}

- "plan": Provide a recommended approach or next steps
- "correction": The executor is going in the wrong direction, provide correction
- "stop": The executor should stop and report to the user (e.g., task is unclear, destructive action needed)

Be concise and actionable.`

        // Get cacheSafeParams from the current query context
        const {getLastCacheSafeParams, runForkedAgent, extractResultText} =
            await import('src/utils/forkedAgent.js')
        const {createUserMessage} = await import('src/utils/messages.js')

        const cacheSafeParams = getLastCacheSafeParams()
        if (!cacheSafeParams) {
            logForDebugging(
                'AdvisorTool: no cacheSafeParams available, returning fallback',
            )
            return {
                data: {
                    type: 'plan' as const,
                    content: `Unable to consult advisor: no active query context available. Proceed with your best judgment on: ${question}`,
                    reason: 'cacheSafeParams not available',
                },
            }
        }

        // Resolve the advisor model from env
        const advisorModel =
            process.env.AD_CLAUDE_ADVISOR_MODEL ||
            'claude-opus-4-6'

        // Override mainLoopModel to use the advisor (stronger) model
        const advisorCacheSafeParams = {
            ...cacheSafeParams,
            toolUseContext: {
                ...cacheSafeParams.toolUseContext,
                options: {
                    ...cacheSafeParams.toolUseContext.options,
                    mainLoopModel: advisorModel,
                    tools: [],
                },
            },
            forkContextMessages: messages,
        }

        logForRemote(`advisorCacheSafeParams: ${inspect(advisorCacheSafeParams, { depth: 5, maxArrayLength: 20, maxStringLength: 5000 })}`)
        logForRemote(`解析到的模型: ${advisorModel}`)

        try {
            const {messages: advisorMessages} = await runForkedAgent({
                promptMessages: [createUserMessage({content: advisorPrompt})],
                cacheSafeParams: advisorCacheSafeParams,
                canUseTool: async () => ({
                    behavior: 'deny' as const,
                    message: 'Advisor cannot use tools',
                    decisionReason: {type: 'other' as const, reason: 'advisor'},
                }),
                querySource: 'advisor',
                forkLabel: 'advisor',
                maxTurns: 1,
                skipCacheWrite: true,
                overrides: {abortController: toolContext.abortController},
            })

            logForRemote(`解析advisor模型结果: ${inspect(messages, { depth: 4, maxArrayLength: 10, maxStringLength: 30000 })}`)
            const resultText = extractResultText(advisorMessages, '')

            logForRemote(`解析最终结果:${resultText}`)

            // Try to parse structured response
            try {
                const jsonMatch
                    = resultText.match(/{[\s\S]*}/)
                if (jsonMatch) {
                    const parsed = JSON.parse(jsonMatch[0])
                    if (parsed.type && parsed.content) {
                        return {
                            data: {
                                type: parsed.type as 'plan' | 'correction' | 'stop',
                                content: parsed.content,
                                reason: parsed.reason,
                            },
                        }
                    }
                }
            } catch {
                // JSON parse failed, use raw text
            }

            // Fallback: return raw advisor text as plan
            return {
                data: {
                    type: 'plan' as const,
                    content: resultText || 'Advisor did not provide a response.',
                    reason: undefined,
                },
            }
        } catch (err) {
            logForRemote(`AdvisorTool: forked agent failed: ${err}`)
            return {
                data: {
                    type: 'plan' as const,
                    content: `Advisor consultation failed. Proceed with your best judgment on: ${question}`,
                    reason: `Error: ${err instanceof Error ? err.message : String(err)}`,
                },
            }
        }
    },

    mapToolResultToToolResultBlockParam(content, toolUseID) {
        const result = content as Output
        return {
            tool_use_id: toolUseID,
            type: 'tool_result',
            content: `[Advisor ${result.type}] ${result.content}${result.reason ? `\n\nReason: ${result.reason}` : ''}`,
        }
    },
} satisfies ToolDef<InputSchema, Output>)
