local _ = require("gettext")
local PAGEBOUND = require("shelfsync/lib/pagebound/constants")

local BookActions = {}

function BookActions.items(self)
  return {
    {
      text = _("Add forum note"),
      enabled_func = function()
        return self:isActive() and self.settings:bookLinked()
          and self.state.book_status.status_id == PAGEBOUND.STATUS.READING
      end,
      callback = function()
        local remote_percent = self.provider:getRemotePercent(self.state.book_status) or 0
        self.dialog_manager:journalEntryForm(
          "",
          self.ui.document,
          self.ui:getCurrentPage(),
          self.settings:pages(),
          nil, remote_percent, "note"
        )
      end,
      keep_menu_open = true,
    },
  }
end

return BookActions
