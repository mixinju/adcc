import type {ToolResultBlockParam} from '@anthropic-ai/sdk/resources/index.mjs'
import * as React from 'react'
import {FallbackToolUseErrorMessage} from '../../components/FallbackToolUseErrorMessage.js'
import {MessageResponse} from '../../components/MessageResponse.js'
import {Text} from '../../ink.js'
import type {Input, Output} from './AdvisorTool.js'

/** Color & label config per advisor response type */
const TYPE_STYLES: Record<
    Output['type'],
    { color: string; label: string; icon: string }
> = {
    plan:       { color: 'cyan',   label: 'Plan',       icon: '✓' },
    correction: { color: 'yellow', label: 'Correction', icon: '⚠' },
    stop:      { color: 'red',    label: 'Stop',       icon: '⊘' },
}

/**
 * Renders a small tag next to the tool name in compact views.
 */
export function renderToolUseTag(): React.ReactNode {
    return <Text dimColor></Text>
}

/**
 * Returns a short summary string for compact sidebar/list views.
 */
export function getToolUseSummary(
    input: Partial<Input> | undefined,
): string | null {
    if (!input?.question) return null
    return input.question.length > 50
        ? `${input.question.slice(0, 47)}...`
        : input.question
}

/**
 * Renders the advisor's result in the TUI with type-specific coloring.
 *
 * - `plan` → cyan, advisory tone
 * - `correction` → yellow, warning tone
 * - `stop` → red, blocking tone
 *
 * The reason field is always rendered dimmed below the content.
 */
export function renderToolResultMessage(output: Output): React.ReactNode {
    const style = TYPE_STYLES[output.type]
    const lines = output.content.split('\n').length
    // Cap height at ~15 terminal lines for very long responses
    const height = Math.max(1, Math.min(lines, 15))

    return (
        <MessageResponse height={height}>
            <Text color={style.color}>
                [{style.icon} {style.label}] {output.content}
            </Text>
            {output.reason && (
                <Text dimColor>
                    {'\n'}Reason: {output.reason}
                </Text>
            )}
        </MessageResponse>
    )
}

/**
 * Renders error messages from the advisor tool.
 * Handles common error patterns with friendly messages,
 * falls back to the generic error component for unknown errors.
 */
export function renderToolUseErrorMessage(
    result: ToolResultBlockParam['content'],
    _options?: { verbose: boolean },
): React.ReactNode {
    if (typeof result === 'string') {
        if (result.includes('no active query context')) {
            return <MessageResponse>
                <Text color="dim">Advisor unavailable</Text>
            </MessageResponse>
        }
        if (result.includes('cacheSafeParams not available')) {
            return <MessageResponse>
                <Text color="dim">Advisor unavailable</Text>
            </MessageResponse>
        }
        if (result.includes('Advisor consultation failed')) {
            return <MessageResponse>
                <Text color="yellow">Advisor consultation failed</Text>
            </MessageResponse>
        }
    }

    return <FallbackToolUseErrorMessage result={result} />
}

