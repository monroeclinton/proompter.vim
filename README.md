# proompter.vim

A Neovim plugin for creating diffs from LLMs you can apply/reject. No bloat or animations, and
few dependencies.

## LLM Support

- OpenAI

## Dependencies

- curl
- git
- neovim

## Installing

1. Place proompter.lua in `~/.config/nvim/plugin/`.
2. Set `VIM_OPENAI_API_KEY` variable to your OpenAI key.

## Commands

- _AIAdd_: Add file to context
- _AIRemove_: Remove file to context
- _AIContext_: View files in context
- _AIPrompt_: Create diff file based on prompt
- _AIAccept_: Apply diff file
- _AIReject_: Discard diff file
- _AISetModel_: Set model (default of `gpt-4o-mini`)
