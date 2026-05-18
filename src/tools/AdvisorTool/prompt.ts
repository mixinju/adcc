export const DESCRIPTION =
  'Consult the Advisor (a stronger model) for guidance on complex decisions, architecture choices, or when stuck.'

export const PROMPT = `Use this tool to consult the Advisor when you need guidance on:
- Architecture or design decisions with multiple valid approaches
- When you've encountered errors repeatedly and need a different strategy
- When the task scope is unclear and you need direction
- When you're unsure whether to proceed with a destructive or high-impact action

The Advisor has access to the full conversation history and current task state.
It will respond with one of:
- A plan or recommended approach
- A correction to your current direction
- A stop signal if you should pause and report to the user

Do NOT over-use this tool. Only consult when you genuinely need higher-level guidance.
Do NOT use this for simple questions you can answer yourself.`

export const ADVISOR_TOOL_INSTRUCTIONS = `# Advisor Tool

You have access to an \`advisor\` tool backed by a stronger reviewer model. It takes NO parameters -- when you call it, your entire conversation history is automatically forwarded. The advisor sees the task, every tool call you've made, every result you've seen.

Call advisor BEFORE substantive work -- before writing code, before committing to an interpretation, before building on an assumption. If the task requires orientation first (finding files, reading code, seeing what's there), do that, then call advisor. Orientation is not substantive work. Writing, editing, and declaring an answer are.

Also call advisor:
- When you believe the task is complete. BEFORE this call, make your deliverable durable: write the file, stage the change, save the result. The advisor call takes time; if the session ends during it, a durable result persists and an unwritten one doesn't.
- When stuck -- errors recurring, approach not converging, results that don't fit.
- When considering a change of approach.

On tasks longer than a few steps, call advisor at least once before committing to an approach and once before declaring done. On short reactive tasks where the next action is dictated by tool output you just read, you don't need to keep calling -- the advisor adds most of its value on the first call, before the approach crystallizes.

Give the advice serious weight. If you follow a step and it fails empirically, or you have primary-source evidence that contradicts a specific claim (the file says X, the code does Y), adapt. A passing self-test is not evidence the advice is wrong -- it's evidence your test doesn't check what the advice is checking.

If you've already retrieved data pointing one way and the advisor points another: don't silently switch. Surface the conflict in one more advisor call -- "I found X, you suggest Y, which constraint breaks the tie?" The advisor saw your evidence but may have underweighted it; a reconcile call is cheaper than committing to the wrong branch.`