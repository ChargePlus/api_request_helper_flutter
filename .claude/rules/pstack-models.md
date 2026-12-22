# pstack model configuration for api_request_helper_flutter. One line per role. Delete a line to fall back to the skill default.
# This project file is the pstack model rule for this repo and its worktrees. Where a user-level ~/.claude/rules/pstack-models.md also loads, these lines win.
# `inherit-parent` or `auto` as a value: the role runs on the parent chat model (omit Agent `model` and spawn `general-purpose`). Alias entries in a panel list still count toward its fan-out.
# Claude Code: a value `<model> <effort>` maps to Agent `model` and `effort`. `codex` = spawn subagent_type "codex" (no model); CODEX UNAVAILABLE falls back to opus at the role's effort (medium for code roles, low for swarm workers); a panel seat drops with a note instead. See .claude/extensions/pstack.md "Codex is a subagent".
# Swarm pacing: before every swarm, check the Claude quota pace (pace = weekly % used / % of the week elapsed; above 1.0 means it will not last to the reset): `mcp__ccd_session_mgmt__get_usage`, the "Weekly · all models" window (week = 7 days before resetsAt).
#   Codex route: if `.claude/scripts/codex.sh available` exits 0, swarm workers and code-writing delegates run as Codex builds (`codex.sh start`, one worktree each, via the `codex` subagent's brief, review and resume loop) and read-only sweeps as `codex.sh ask`, instead of Claude subagents. Claude keeps the runner, the judgment and prose roles, interrogate reviewers and every review of Codex's diff (cross-provider rule). Exit 3, or a failed run (exit 4): fall back to the Claude worker value below.
#   Swarm size (token saving, Claude and Codex alike): at most 2 workers at once, Claude or Codex. Run small or sequential pieces in the runner instead of spawning, and don't swarm a task that one worker finishes. A third worker only when the user asks.
#   Codex route and pace: the worker count is not halved for Codex workers. If the Claude pace is above 1.0 and Codex is not available, drop to 1 worker and say so. State the pace, the route and the choice in one line before spawning.
# No Fable: Fable is excluded from every role and every path, including poteto-mode's Fable fallback after two failed Opus runs (stay on opus xhigh and say so). Its old panel seat goes to Sonnet. If a role line is deleted, do not fall back to a skill default that names Fable.
# defaults: 2
# budget: small (medium)
feature, refactoring: codex
bug-fix: codex
perf-issue: codex
hillclimb: codex
judgment and prose: opus medium
arena runners: sonnet low, opus low
arena cross-judge pool: codex, opus low
swarm workers: opus low
interrogate reviewers: sonnet low, opus low
