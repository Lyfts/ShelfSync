local _ = require("gettext")
local GOODREADS = require("shelfsync/lib/goodreads/constants")

local BookActions = {}

function BookActions.items(self)
  return {
    {
      text = _("Add a note"),
      enabled_func = function()
        local status = self.state.book_status and self.state.book_status.status_id
        return self:isActive() and self.settings:bookLinked()
          and (status == GOODREADS.STATUS.READING or status == GOODREADS.STATUS.PAUSED)
      end,
      callback = function()
        self.dialog_manager:journalEntryForm(
          "",
          self.ui.document,
          self.ui:getCurrentPage(),
          self.settings:pages(),
          nil, nil, "note"
        )
      end,
      keep_menu_open = true,
    },
  }
end

return BookActions
