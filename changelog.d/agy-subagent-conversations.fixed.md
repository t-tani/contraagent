An agy launch no longer leaves its subagents' conversations in agy's own directory
(`~/.gemini/antigravity-cli`): a launch that keeps no session removes them with its own, and a
kept session notes them, so that `discard_session` removes them with it.
