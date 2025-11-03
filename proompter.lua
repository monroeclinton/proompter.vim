-- nvim plugin: proompter.lua
-- Requires: curl, git, neovim 0.7+
-- Set VIM_OPENAI_API_KEY environment variable

local M = {}
local context_files = {}
local config = {
  api_key = os.getenv("VIM_OPENAI_API_KEY") or os.getenv("OPENAI_API_KEY"),
  model = "gpt-4o-mini",
  base_url = "https://api.openai.com/v1",
}

-- === Utilities ===

local function notify(msg, level)
  vim.notify(msg, level or vim.log.levels.INFO, { title = "AI" })
end

local function read_file(path)
  local f = io.open(path, "r")
  if not f then return nil end
  local c = f:read("*a")
  f:close()
  return c
end

local function write_file(path, content)
  local f = io.open(path, "w")
  if not f then return false end
  f:write(content)
  f:close()
  return true
end

local function get_buffer_path()
  return vim.fn.expand("%:p")
end

-- === Indentation detection and application ===

local function detect_indentation(lines, line_num)
  -- Find the indentation of the given line
  if not lines[line_num] then return "" end
  local line = lines[line_num]
  local indent = line:match("^(%s*)")
  return indent or ""
end

local function get_indent_string(content_lines, context_line)
  -- Detect indent type and width from surrounding context
  for i, line in ipairs(content_lines) do
    if line:match("^%s") then
      local indent = line:match("^(%s+)")
      if indent then
        if indent:match("\t") then
          return "\t"
        else
          return indent
        end
      end
    end
  end
  return ""
end

local function apply_indentation(content, indent_str)
  -- Remove all leading whitespace and reapply consistent indentation
  local lines = vim.split(content, "\n")
  local result = {}

  for _, line in ipairs(lines) do
    -- Remove all leading whitespace
    local stripped = line:gsub("^%s+", "")

    -- If line is empty or only whitespace, keep it empty
    if stripped == "" then
      table.insert(result, "")
    else
      -- Apply the correct indentation
      table.insert(result, indent_str .. stripped)
    end
  end

  return table.concat(result, "\n")
end

-- === Context management ===

local function add_file_to_context()
  local filepath = get_buffer_path()
  if filepath == "" then
    notify("No file in current buffer", vim.log.levels.WARN)
    return
  end
  if vim.fn.filereadable(filepath) == 0 then
    notify("File does not exist: " .. filepath, vim.log.levels.ERROR)
    return
  end
  context_files[filepath] = true
  notify("Added to context: " .. vim.fn.fnamemodify(filepath, ":t"))
end

local function remove_file_from_context()
  if vim.tbl_isempty(context_files) then
    notify("No files in context", vim.log.levels.WARN)
    return
  end
  local files = vim.tbl_keys(context_files)
  vim.ui.select(files, { prompt = "Remove file:" }, function(choice)
    if choice then
      context_files[choice] = nil
      notify("Removed: " .. vim.fn.fnamemodify(choice, ":t"))
    end
  end)
end

local function list_context()
  if vim.tbl_isempty(context_files) then
    notify("No files in context", vim.log.levels.INFO)
    return
  end
  local files = {}
  for filepath, _ in pairs(context_files) do
    table.insert(files, vim.fn.fnamemodify(filepath, ":t"))
  end
  notify("Context: " .. table.concat(files, ", "))
end

local function build_context_string()
  local context = ""
  local cwd = vim.fn.getcwd()
  for filepath, _ in pairs(context_files) do
    -- Skip if file doesn't exist
    if vim.fn.filereadable(filepath) == 1 then
      local content_lines

      -- Use buffer content if loaded
      local buf = vim.fn.bufloaded(filepath) > 0 and vim.fn.bufnr(filepath) or nil
      if buf then
        content_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      else
        local content = read_file(filepath) or ""
        content_lines = vim.split(content, "\n")
      end

      -- Add line numbers
      for i, line in ipairs(content_lines) do
        content_lines[i] = string.format("%d|%s", i, line)
      end

      -- Relative path for context
      local relative_path = filepath:sub(#cwd + 2)
      context = context .. "File: " .. relative_path .. "\n```\n"
                .. table.concat(content_lines, "\n") .. "\n```\n\n"
    else
      notify("Skipping missing file: " .. filepath, vim.log.levels.WARN)
    end
  end

  return context
end

-- === API Call ===

local function make_api_request(user_message, callback)
  if not config.api_key then
    notify("OPENAI_API_KEY not set", vim.log.levels.ERROR)
    return
  end

  local context = build_context_string()

  local system_prompt = [[
You are an assistant that edits source code in existing projects.
Your output must describe precise code modifications in JSON format.

# Guidelines
- In order to help you, line numbers have been added in the format of "LINE NUMBER|CODE".
- Do not include line numbers in your output.
- Every time you modify code, recount the line numbers. Include all lines, even empty lines AND
  the last line of the file.
- IMPORTANT: Do NOT include any indentation in the code you return. Return code with no leading whitespace.
  The user's system will automatically apply the correct indentation based on context.
- Only generate changes needed to fix or implement the user request.
- Ensure you only implement what the user asks, do not make any other changes.
- Ensure you properly use escape characters and do not include escape characters outside of strings.

Given the following files and user request, respond with the JSON format specified.
]]

  local user_prompt = context .. "\n\n# User request\n\n" .. user_message

  -- JSON schema for changes
  local functions = {
      {
          name = "modification",
          description = "List of code changes",
          parameters = {
              type = "object",
              description = "The top-level object containing all code modifications",
              properties = {
                  changes = {
                      type = "array",
                      description = "An array of code change objects, each describing a single modification",
                      items = {
                          type = "object",
                          description = "A single code modification",
                          properties = {
                              file = {
                                type = "string",
                                description = "Path to the file to be modified, relative to the project root",
                              },
                              explanation = {
                                type = "string",
                                description = "A human-readable explanation of why this change is being made",
                              },
                              action = {
                                type = "string",
                                enum = { "replace_lines", "insert_lines", "delete_lines", "create_file" }
                              },
                              range = {
                                  type = "array",
                                  items = { type = "integer" },
                                  minItems = 2,
                                  maxItems = 2,
                                  description = "The start and end line numbers (1-based, inclusive) that the action applies to",
                              },
                              content = {
                                type = "string",
                                description = "The code that will be inserted (if needed). Return with NO indentation - indentation will be applied automatically.",
                              }
                          },
                          required = { "file", "explanation", "action", "range", }
                      }
                  }
              },
              required = { "changes" }
          }
      }
  }

  local payload = {
    model = config.model,
    messages = {
        { role = "system", content = system_prompt },
        { role = "user", content = user_prompt },
    },
    functions = functions,
    function_call = { name = "modification" }
  }

  local json_payload = vim.fn.json_encode(payload)
  local temp_file = vim.fn.tempname()
  write_file(temp_file, json_payload)

  local cmd = string.format(
    'curl -s -X POST "%s/chat/completions" -H "Authorization: Bearer %s" -H "Content-Type: application/json" -d @%s',
    config.base_url,
    config.api_key,
    temp_file
  )

  notify("Sending request to OpenAI")

  vim.fn.jobstart(cmd, {
    stdout_buffered = true,
    on_stdout = function(_, data)
      if not data or next(data) == nil then
        notify("No LLM response returned")
        return
      end

      local output = table.concat(data, "\n")

      if not (output and output:match("%S")) then
        notify("Empty or unexpected response", vim.log.levels.ERROR)
        return
      end

      local ok, result = pcall(vim.fn.json_decode, output)
      if not ok then
        notify("Error decoding LLM response: " .. tostring(output), vim.log.levels.ERROR)
        return
      end

      local choice = result.choices and result.choices[1]
      if not choice then
        notify("No choices in LLM response", vim.log.levels.ERROR)
        return
      end

      local message = choice.message
      if not message then
        notify("No message in LLM response", vim.log.levels.ERROR)
        return
      end

      if message.function_call then
        local fn_args_json = message.function_call.arguments

        local ok, modification = pcall(vim.fn.json_decode, fn_args_json)

        if not ok then
          notify("Error decoding function call arguments: " .. tostring(fn_args_json), vim.log.levels.ERROR)
          return
        end

        callback(modification.changes)
        return
      end

      notify("No changes in LLM response", vim.log.levels.ERROR)
    end,
    on_stderr = function(_, data)
      local err = table.concat(data, "\n")
      if err and err ~= "" then
        notify("API Error: " .. err, vim.log.levels.ERROR)
      end
    end,
    on_exit = function() os.remove(temp_file) end,
  })
end

-- === JSON Diff handling ===

local function generate_git_diff(changes)
  local diffs = {}

  for _, change in ipairs(changes) do
    local file = change.file
    local old_content = read_file(file)
    if not old_content then
      notify("Cannot read file: " .. file, vim.log.levels.ERROR)
      goto continue
    end

    local old_lines = vim.split(old_content, "\n")
    local new_lines = vim.deepcopy(old_lines)

    if change.action == "replace_lines" and change.range then
      local start_line = change.range[1]
      local end_line = change.range[2]
      local indent_str = detect_indentation(old_lines, start_line)
      local content = apply_indentation(change.content or "", indent_str)
      local replacement = vim.split(content, "\n")
      -- Replace in table
      for i = start_line, end_line do
        new_lines[i] = nil
      end
      table.move(replacement, 1, #replacement, start_line, new_lines)

    elseif change.action == "insert_lines" and change.range then
      local insert_at = change.range[1]
      local indent_str = detect_indentation(old_lines, insert_at)
      local content = apply_indentation(change.content or "", indent_str)
      local insertion = vim.split(content, "\n")
      local head = vim.list_slice(new_lines, 1, insert_at)
      local tail = vim.list_slice(new_lines, insert_at + 1)
      new_lines = vim.list_extend(head, insertion)
      vim.list_extend(new_lines, tail)

    elseif change.action == "delete_lines" and change.range then
      local start_line = change.range[1]
      local end_line = change.range[2]
      for i = start_line, end_line do
        new_lines[i] = nil
      end

    elseif change.action == "create_file" then
      local content = apply_indentation(change.content or "", "")
      new_lines = vim.split(content, "\n")
    end

    -- Write temp versions
    local tmp_old = vim.fn.tempname()
    local tmp_new = vim.fn.tempname()
    write_file(tmp_old, table.concat(old_lines, "\n"))
    write_file(tmp_new, table.concat(new_lines, "\n"))

    -- Use diff -u to generate a git-style diff
    local diff_cmd = string.format("diff -u -L a/%s -L b/%s %s %s",
      vim.fn.shellescape(file), vim.fn.shellescape(file),
      vim.fn.shellescape(tmp_old), vim.fn.shellescape(tmp_new))
    local diff_output = vim.fn.system(diff_cmd)

    if diff_output == "" then
      notify("No diff for file: " .. file)
    else
      table.insert(diffs, diff_output)
    end

    ::continue::
  end

  if #diffs == 0 then
    notify("No diffs generated", vim.log.levels.WARN)
    return
  end

  -- Show all diffs in a buffer
  local buf_name = "AI_Changes_Diff.patch"
  local existing_buf = vim.fn.bufnr(buf_name)

  if existing_buf ~= -1 then
    -- wipe out the existing buffer
    vim.api.nvim_buf_delete(existing_buf, { force = true })
  end

  -- create new buffer
  local buf = vim.api.nvim_create_buf(true, true)
  vim.api.nvim_buf_set_name(buf, buf_name)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, vim.split(table.concat(diffs, "\n"), "\n"))
  vim.bo[buf].filetype = "diff"
  vim.api.nvim_set_current_buf(buf)

  vim.b.ai_changes = changes
  vim.b.ai_diff_buf = buf
end

local function apply_changes(changes)
  if not changes or #changes == 0 then
    notify("No changes to apply")
    return
  end

  local failed = false

  for _, change in ipairs(changes) do
    if change.action == "create_file" then
      local content = apply_indentation(change.content or "", "")
      local ok, result = pcall(write_file, change.file, content)
      if ok then
        notify("Created file: " .. change.file)
      else
        notify("Failed to create file: " .. change.file, vim.log.levels.ERROR)
        failed = true
      end

    elseif change.action == "replace_lines" then
      local buf = vim.fn.bufloaded(change.file) > 0 and vim.fn.bufnr(change.file) or nil
      if not buf then
        -- File not open, read it
        local file_content = read_file(change.file)
        if not file_content then
          notify("Cannot read file: " .. change.file, vim.log.levels.ERROR)
          failed = true
          goto continue
        end
        buf = vim.fn.bufnr(change.file, true)
      end

      local file_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      local indent_str = detect_indentation(file_lines, change.range[1])
      local content = apply_indentation(change.content, indent_str)
      local content_lines = vim.split(content, "\n")
      local start_line = change.range[1] - 1
      local end_line = change.range[2]

      vim.api.nvim_buf_set_lines(buf, start_line, end_line, false, content_lines)
      notify("Modified file: " .. change.file)

    elseif change.action == "insert_lines" then
      local buf = vim.fn.bufloaded(change.file) > 0 and vim.fn.bufnr(change.file) or nil
      if not buf then
        local file_content = read_file(change.file)
        if not file_content then
          notify("Cannot read file: " .. change.file, vim.log.levels.ERROR)
          failed = true
          goto continue
        end
        buf = vim.fn.bufnr(change.file, true)
      end

      local file_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
      local indent_str = detect_indentation(file_lines, change.range[1])
      local content = apply_indentation(change.content, indent_str)
      local content_lines = vim.split(content, "\n")
      local insert_at = change.range[1] - 1
      vim.api.nvim_buf_set_lines(buf, insert_at, insert_at, false, content_lines)
      notify("Modified file: " .. change.file)

    elseif change.action == "delete_lines" then
      local buf = vim.fn.bufloaded(change.file) > 0 and vim.fn.bufnr(change.file) or nil
      if not buf then
        local file_content = read_file(change.file)
        if not file_content then
          notify("Cannot read file: " .. change.file, vim.log.levels.ERROR)
          failed = true
          goto continue
        end
        buf = vim.fn.bufnr(change.file, true)
      end

      local start_line = change.range[1] - 1
      local end_line = change.range[2]
      vim.api.nvim_buf_set_lines(buf, start_line, end_line, false, {})
      notify("Modified file: " .. change.file)
    end

    ::continue::
  end

  if not failed then
    notify("All changes applied successfully")
  else
    notify("Some changes failed — see above for details", vim.log.levels.WARN)
  end
end

local function prompt_user()
  vim.ui.input({ prompt = "AI Prompt: " }, function(input)
    if not input or input == "" then return end
    if vim.tbl_isempty(context_files) then
      notify("No files in context. Use :AIAdd first", vim.log.levels.WARN)
      return
    end

    make_api_request(input, generate_git_diff)
  end)
end

-- === Commands ===

local function setup()
  vim.api.nvim_create_user_command("AIAdd", add_file_to_context, {})
  vim.api.nvim_create_user_command("AIRemove", remove_file_from_context, {})
  vim.api.nvim_create_user_command("AIContext", list_context, {})
  vim.api.nvim_create_user_command("AIPrompt", prompt_user, {})
  vim.api.nvim_create_user_command("AIAccept", function()
    local changes = vim.b.ai_changes
    if not changes then
      notify("No changes to accept", vim.log.levels.WARN)
      return
    end

    -- Close preview buffer
    local preview_buf = vim.b.ai_preview_buf
    if preview_buf and vim.api.nvim_buf_is_valid(preview_buf) then
      vim.api.nvim_buf_delete(preview_buf, { force = true })
    end

    apply_changes(changes)
  end, {})

  vim.api.nvim_create_user_command("AIReject", function()
    local preview_buf = vim.b.ai_preview_buf
    if preview_buf and vim.api.nvim_buf_is_valid(preview_buf) then
      vim.api.nvim_buf_delete(preview_buf, { force = true })
    end
    notify("Changes rejected")
  end, {})
  vim.api.nvim_create_user_command("AISetModel", function(opts)
    config.model = opts.args
    notify("Model set to: " .. config.model)
  end, { nargs = 1 })
end

setup()

return M
