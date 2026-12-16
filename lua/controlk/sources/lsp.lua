-- Symbol sources. They work with any language server attached to the buffer
-- that was current when the locator opened.

local util = require("controlk.util")

local SymbolKind = vim.lsp.protocol.SymbolKind

local function kind_set(names)
  local set = {}
  for _, name in ipairs(names) do
    set[SymbolKind[name]] = true
  end
  return set
end

local M = {}

M.kinds = {
  -- Everything except String: clangd reports macros as String, which is noise here.
  symbols = (function()
    local set = {}
    for kind = 1, 26 do
      if kind ~= SymbolKind.String then
        set[kind] = true
      end
    end
    return set
  end)(),
  classes = kind_set({ "Class", "Struct", "Enum", "Interface" }),
  functions = kind_set({ "Method", "Function", "Constructor" }),
}

-- Progress percentages, by client id and progress token. Neovim keeps the titles of running
-- progress in client.progress.pending, but the percentages only reach LspProgress.
M.percent = {}
vim.api.nvim_create_autocmd("LspProgress", {
  group = vim.api.nvim_create_augroup("controlk_lsp_progress", { clear = true }),
  callback = function(ev)
    local data = ev.data or {}
    local params = data.params or {}
    local value = params.value or {}
    if not data.client_id or params.token == nil then
      return
    end
    local by_token = M.percent[data.client_id] or {}
    M.percent[data.client_id] = by_token
    if value.kind == "end" then
      by_token[params.token] = nil
    elseif value.percentage then
      by_token[params.token] = value.percentage
    end
  end,
})

local function same_project(client, root)
  local dir = client.root_dir or (client.config and client.config.root_dir)
  if type(dir) ~= "string" or type(root) ~= "string" then
    return false
  end
  -- On Windows one side may use backslashes and the other forward slashes.
  dir, root = vim.fs.normalize(dir), vim.fs.normalize(root)
  return dir == root or vim.startswith(root, dir .. "/") or vim.startswith(dir, root .. "/")
end

--- The clients to ask. Those attached to the origin buffer; for workspace/symbol, which needs
--- no buffer, the clients running for the same project when none is attached, so the locator
--- also finds symbols when opened from a README, a directory or an empty buffer.
---@return table[] clients
---@return boolean attached true when they are attached to the origin buffer
function M.clients_for(ctx, method)
  local attached = vim.lsp.get_clients({ bufnr = ctx.origin_buf, method = method })
  if #attached > 0 or method ~= "workspace/symbol" then
    return attached, true
  end
  local running = vim.tbl_filter(function(client)
    return same_project(client, ctx.root)
  end, vim.lsp.get_clients({ method = method }))
  return running, false
end

--- Hints about results that may be incomplete: a server still indexing the project (any
--- server whose running progress has "index" in its title), and a reply of exactly `limit`
--- symbols, which was probably cut at the server's cap.
---@param clients table[]
---@param counts table<integer, integer> symbols each client returned, by client id
---@param tag string
---@param limit integer|false|nil lsp.result_limit; nil or false never warns
---@return table[] hints
function M.status_hints(clients, counts, tag, limit)
  local hints = {}
  for _, client in ipairs(clients) do
    local pending = client.progress and client.progress.pending or {}
    for token, title in pairs(pending) do
      if type(title) == "string" and title:lower():find("index", 1, true) then
        local pct = M.percent[client.id] and M.percent[client.id][token]
        table.insert(
          hints,
          util.hint(
            ("%s is still indexing the project%s: results may be incomplete"):format(
              client.name,
              pct and (" (" .. pct .. "%)") or ""
            ),
            tag
          )
        )
        break
      end
    end
    if limit and counts[client.id] == limit then
      table.insert(
        hints,
        util.hint(
          ("%s returned %d results, which looks like its limit: type more to narrow them"):format(
            client.name,
            limit
          ),
          tag
        )
      )
    end
  end
  return hints
end

local function client_request(client, method, params, handler, bufnr)
  if vim.fn.has("nvim-0.11") == 1 then
    return client:request(method, params, handler, bufnr)
  end
  return client.request(method, params, handler, bufnr)
end

--- Send a request to the clients for the origin buffer (see clients_for).
--- done(results, error_message, clients): results is { { client, symbols } ... }.
local function request(ctx, method, params, done)
  local bufnr = ctx.origin_buf
  local clients, attached = M.clients_for(ctx, method)
  if #clients == 0 then
    if method == "workspace/symbol" then
      return done(
        {},
        "no language server is running for this project: open one of its source files",
        {}
      )
    end
    return done({}, ("no LSP server attached to this buffer supports %s"):format(method), {})
  end

  local results, errors = {}, {}
  local function collect(client, err, result)
    if err then
      table.insert(errors, err.message)
    elseif client and type(result) == "table" then
      table.insert(results, { client = client, symbols = result })
    end
  end
  local function finish()
    done(results, #errors > 0 and table.concat(errors, "; ") or nil, clients)
  end

  if attached then
    vim.lsp.buf_request_all(bufnr, method, params, function(responses)
      for client_id, response in pairs(responses) do
        collect(vim.lsp.get_client_by_id(client_id), response.error, response.result)
      end
      finish()
    end)
    return
  end
  local waiting = #clients
  local function answered()
    waiting = waiting - 1
    if waiting == 0 then
      finish()
    end
  end
  for _, client in ipairs(clients) do
    local sent = client_request(client, method, params, function(err, result)
      collect(client, err, result)
      answered()
    end)
    -- A client that has shut down takes no request and never calls the handler: count it as
    -- answered, or the list would wait for it forever.
    if not sent then
      table.insert(errors, ("could not send %s to %s"):format(method, client.name))
      answered()
    end
  end
end

--- The locations `method` gives at the cursor of the window the locator was opened from
--- (definition, implementation, references…), as rows, from every attached client that supports
--- it. Position parameters are made per client, in its own position encoding. Rows are not
--- passthrough: what is typed narrows them. Hints when no client supports the method, or when
--- nothing is found. A request that cannot be sent (its client has shut down) counts as an
--- answer without rows; when that leaves nothing, the hint says so and `done` gets `true` as its
--- second argument: the list is a failure, not "nothing found", so the caller need not keep it.
---@param ctx table
---@param method string
---@param extra table|nil merged into the parameters (references' `context`)
---@param tag string
---@param done fun(items: table[], failed: boolean|nil)
function M.at_cursor(ctx, method, extra, tag, done)
  local clients = vim.lsp.get_clients({ bufnr = ctx.origin_buf, method = method })
  if #clients == 0 then
    return done({ util.hint(("no LSP server attached here supports %s"):format(method), tag) })
  end
  local items, seen, waiting, unsent = {}, {}, #clients, {}
  local function answered()
    waiting = waiting - 1
    if waiting > 0 then
      return
    end
    if #items > 0 then
      return done(items)
    end
    if #unsent > 0 then
      local why = ("could not send %s to %s"):format(method, table.concat(unsent, ", "))
      return done({ util.hint(why, tag) }, true)
    end
    done({ util.hint("nothing found under the cursor", tag) })
  end
  for _, client in ipairs(clients) do
    local params = vim.lsp.util.make_position_params(ctx.origin_win, client.offset_encoding)
    params = vim.tbl_extend("force", params, extra or {})
    local sent = client_request(client, method, params, function(err, result)
      if not err and type(result) == "table" then
        -- A Location, a list of them, or LocationLinks: locations_to_items takes them all.
        local list = result.uri and { result } or result
        for _, item in ipairs(vim.lsp.util.locations_to_items(list, client.offset_encoding)) do
          local key = ("%s:%d:%d"):format(item.filename, item.lnum, item.col)
          if not seen[key] then
            seen[key] = true
            local place = ("%s:%d:%d"):format(
              vim.fn.fnamemodify(item.filename, ":~:."),
              item.lnum,
              item.col
            )
            table.insert(items, {
              text = vim.trim(item.text or ""),
              -- With the column: two locations on one line would look the same.
              detail = place,
              -- What Tab writes: the place, which narrows the list to it.
              complete = place,
              path = item.filename,
              lnum = item.lnum,
              col = item.col,
              value = key,
            })
          end
        end
      end
      answered()
    end, ctx.origin_buf)
    if not sent then
      table.insert(unsent, client.name)
      answered()
    end
  end
end

--- A position's character offset as a byte column (0-based) in `line`.
---@param line string
---@param character integer offset in the server's position encoding
---@param encoding string "utf-8", "utf-16" or "utf-32"
---@return integer
function M.byte_col(line, character, encoding)
  if encoding == "utf-8" then
    return math.min(character, #line)
  end
  local ok, col
  if vim.fn.has("nvim-0.11") == 1 then
    ok, col = pcall(vim.str_byteindex, line, encoding, character, false)
  else
    ok, col = pcall(vim.str_byteindex, line, character, encoding == "utf-16")
  end
  return ok and col or #line
end

--- Line `lnum` (1-based) of a file: from its buffer when loaded, else from the disk.
local function file_line(path, lnum, cache)
  cache[path] = cache[path] or {}
  if cache[path][lnum] == nil then
    local bufnr = vim.fn.bufnr(path)
    local line
    if bufnr ~= -1 and vim.api.nvim_buf_is_loaded(bufnr) then
      line = vim.api.nvim_buf_get_lines(bufnr, lnum - 1, lnum, false)[1]
    else
      local ok, lines = pcall(vim.fn.readfile, path, "", lnum)
      line = ok and lines[lnum] or nil
    end
    cache[path][lnum] = line or ""
  end
  return cache[path][lnum]
end

--- Neovim converts every symbol's column with the lines of the buffer it is given (the origin
--- buffer), so a symbol in another file got a wrong byte column after a multibyte character.
--- Recompute it from the symbol's own file.
local function fix_column(item, symbol, encoding, cache)
  local range = symbol.location and symbol.location.range
  if not range or not item.filename then
    return
  end
  local line = file_line(item.filename, range.start.line + 1, cache)
  item.col = M.byte_col(line, range.start.character, encoding) + 1
end

-- The name in a symbol row's text, "[Kind] name", which Neovim 0.11+ may follow with
-- " in container" or " (deprecated)".
local function symbol_name(text)
  return (text:gsub("^%[.-%] ", ""):gsub(" %(deprecated%)$", ""):gsub(" in .*$", ""))
end

function M.to_items(results, kinds, tag, bufnr, passthrough)
  local items = {}
  for _, result in ipairs(results) do
    local symbols = result.symbols
    if kinds then
      symbols = vim.tbl_filter(function(symbol)
        return kinds[symbol.kind]
      end, symbols)
    end
    local encoding = result.client.offset_encoding
    local locations = {}
    if symbols[1] and symbols[1].location then
      -- Workspace symbols: one item per symbol, so each column can be fixed from its own file.
      local cache = {}
      for _, symbol in ipairs(symbols) do
        local item = vim.lsp.util.symbols_to_items({ symbol }, bufnr, encoding)[1]
        if item then
          fix_column(item, symbol, encoding, cache)
          item.name = symbol.name
          table.insert(locations, item)
        end
      end
    else
      -- Document symbols: all in the origin buffer, which Neovim converts right.
      locations = vim.lsp.util.symbols_to_items(symbols, bufnr, encoding)
    end
    for _, location in ipairs(locations) do
      table.insert(items, {
        text = location.text,
        -- What Tab writes: the name alone, which the server is asked for again.
        complete = location.name or symbol_name(location.text),
        path = location.filename,
        lnum = location.lnum,
        col = location.col,
        tag = tag,
        passthrough = passthrough,
      })
    end
  end
  return items
end

local function workspace_source(title, tag, kinds)
  return {
    title = title,
    tag = tag,
    items = function(query, ctx, done)
      local min = ctx.config.lsp.min_query
      if #query < min then
        return done({
          util.hint(("type at least %d character(s) to search symbols"):format(min), tag),
        })
      end

      request(ctx, "workspace/symbol", { query = query }, function(results, err, clients)
        local items = M.to_items(results, kinds, tag, ctx.origin_buf, true)
        local counts = {}
        for _, result in ipairs(results) do
          counts[result.client.id] = #result.symbols
        end
        local hints = M.status_hints(clients, counts, tag, ctx.config.lsp.result_limit)
        if err then
          table.insert(hints, 1, util.hint(err, tag))
        end
        done(vim.list_extend(hints, items))
      end)
    end,
  }
end

M.lsp_symbols = workspace_source("Workspace symbols", "sym", M.kinds.symbols)
M.lsp_classes = workspace_source("Workspace classes", "class", M.kinds.classes)
M.lsp_functions = workspace_source("Workspace functions", "func", M.kinds.functions)

--- The workspace symbols named `name`, one per place: { client = ..., location = ... }.
--- `name` is a symbol's own name (`Widget`), or qualified by its container (`ui::Widget`,
--- `ui.Widget`), as servers such as clangd report it.
local function named(results, name)
  local found, seen = {}, {}
  for _, result in ipairs(results) do
    for _, symbol in ipairs(result.symbols) do
      local location = symbol.location
      local container = symbol.containerName
      local matches = symbol.name == name
        or (container and container ~= "")
          and (container .. "::" .. symbol.name == name or container .. "." .. symbol.name == name)
      -- A WorkspaceSymbol may come without a range (LSP 3.17); there is no position to ask.
      if matches and location and location.uri and location.range then
        local start = location.range.start
        local key = ("%s:%d:%d"):format(location.uri, start.line, start.character)
        if not seen[key] then
          seen[key] = true
          table.insert(found, { client = result.client, location = location })
        end
      end
    end
  end
  return found
end

--- References to the symbol named by the text after the prefix: `r Widget`. The servers'
--- workspace symbols with exactly that name give the places to ask for references from; a class
--- and its constructor both count, and a reference to both is listed once. Nothing depends on
--- the cursor, so a selection put in the prompt (T16) works the same as typing the name.
M.lsp_references = {
  title = "References to a symbol, by name",
  tag = "ref",
  items = function(query, ctx, done)
    local name = vim.trim(query)
    if name == "" then
      return done({ util.hint("type a symbol name to list its references", "ref") })
    end
    util.memo(ctx, "references:" .. name, function(finish)
      request(ctx, "workspace/symbol", { query = name }, function(results, err, clients)
        local targets = named(results, name)
        if #targets == 0 then
          local hints = M.status_hints(clients, {}, "ref", nil)
          table.insert(hints, 1, util.hint(err or ("no symbol named %s"):format(name), "ref"))
          return finish(hints)
        end
        local items, seen, waiting, unsent = {}, {}, #targets, {}
        local function answered()
          waiting = waiting - 1
          if waiting == 0 then
            if #items == 0 then
              local why = #unsent > 0
                  and ("could not send textDocument/references to %s"):format(
                    table.concat(unsent, ", ")
                  )
                or ("no references to %s"):format(name)
              items = { util.hint(why, "ref") }
            end
            finish(items)
          end
        end
        for _, target in ipairs(targets) do
          local client = target.client
          local params = {
            textDocument = { uri = target.location.uri },
            position = target.location.range.start,
            context = { includeDeclaration = true },
          }
          local sent = client_request(client, "textDocument/references", params, function(e, result)
            if not e and type(result) == "table" then
              local found = vim.lsp.util.locations_to_items(result, client.offset_encoding)
              for _, item in ipairs(found) do
                local key = ("%s:%d:%d"):format(item.filename, item.lnum, item.col)
                if not seen[key] then
                  seen[key] = true
                  table.insert(items, {
                    text = vim.trim(item.text or ""),
                    -- With the column: two references on one line would look the same.
                    detail = ("%s:%d:%d"):format(
                      vim.fn.fnamemodify(item.filename, ":~:."),
                      item.lnum,
                      item.col
                    ),
                    path = item.filename,
                    lnum = item.lnum,
                    col = item.col,
                    -- The server found them by name; fuzzy matching must keep every row.
                    passthrough = true,
                  })
                end
              end
            end
            answered()
          end)
          -- As in request(): a client that has shut down never answers.
          if not sent then
            if not vim.tbl_contains(unsent, client.name) then
              table.insert(unsent, client.name)
            end
            answered()
          end
        end
      end)
    end, done)
  end,
}

M.lsp_document = {
  title = "Symbols in current document",
  tag = "doc",
  items = function(_, ctx, done)
    request(ctx, "textDocument/documentSymbol", {
      textDocument = vim.lsp.util.make_text_document_params(ctx.origin_buf),
    }, function(results, err)
      local items = M.to_items(results, nil, "doc", ctx.origin_buf, false)
      if err then
        table.insert(items, 1, util.hint(err, "doc"))
      end
      done(items)
    end)
  end,
}

return M
