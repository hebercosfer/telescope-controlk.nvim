local controlk = require("controlk")
local telescope = require("telescope")

return telescope.register_extension({
  setup = function(ext_config)
    controlk.setup(ext_config, { from_extension = true })
  end,
  exports = {
    controlk = function(opts)
      -- Loaded before telescope.setup, the extension was set up with no options, and Telescope
      -- only stores what setup gives it later. Take that now.
      if controlk.awaiting_config() then
        local stored = require("telescope._extensions")._config.controlk
        if type(stored) == "table" and next(stored) ~= nil then
          controlk.setup(stored, { from_extension = true })
        end
      end
      controlk.open(opts)
    end,
  },
})
