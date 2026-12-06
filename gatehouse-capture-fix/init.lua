return {
  enable = function(self, config)
    local on = config and config.living_gatehouse_occupants
    if self.applied or (on ~= nil and on ~= true) then return end
    local ok, install = pcall(require("capture").prepare)
    if not ok then
      log(ERROR, "The occupied gatehouse capture fix is off: " .. tostring(install))
      return
    end
    install()
    self.applied = true
  end,
  disable = function()
    return false, "gatehouse-capture-fix: restart the game to change native options"
  end,
}
