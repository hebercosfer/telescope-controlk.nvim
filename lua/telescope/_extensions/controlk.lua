local controlk = require("controlk")
local telescope = require("telescope")

-- Loaded before telescope.setup (lazy.nvim loads controlk when a config requires one of its
-- modules, such as controlk.builtin inside Telescope's own config), the extension is set up with
-- no options, and Telescope only stores what setup gives it later. Take that config, if it came.
local function take_stored_config()
  if controlk.awaiting_config() then
    local stored = require("telescope._extensions")._config.controlk
    if type(stored) == "table" and next(stored) ~= nil then
      controlk.setup(stored, { from_extension = true })
    end
  end
end

return telescope.register_extension({
  setup = function(ext_config)
    controlk.setup(ext_config, { from_extension = true })
    if controlk.awaiting_config() then
      -- Once startup is over, so the keymap and :checkhealth have the config before any open.
      if vim.v.vim_did_enter == 1 then
        vim.schedule(take_stored_config)
      else
        vim.api.nvim_create_autocmd("VimEnter", { once = true, callback = take_stored_config })
      end
    end
  end,
  exports = {
    controlk = function(opts)
      take_stored_config()
      controlk.open(opts)
    end,
  },
})
