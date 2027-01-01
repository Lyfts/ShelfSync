-- The "Update status" submenu shared by all providers' menus. `menu` is the
-- provider's menu (cache, state, settings, ui, dialog_manager, isActive and
-- getStatusSubMenuItems), `status_name` its constants' STATUS_NAME.
local STATUS = require("shelfsync/lib/common/constants/status").STATUS

local StatusMenu = {}

-- KOReader's open reader menu, to show a status set after the submenu
-- opened, as sub_item_table_func isn't given it.
local function openTouchMenu(ui)
  local container = ui and ui.menu and ui.menu.menu_container
  local touch_menu = type(container) == "table" and container[1]
  if type(touch_menu) == "table" and touch_menu.updateItems then
    return touch_menu
  end
end

-- Whether opening the submenu should mark the book Currently Reading: it
-- has no known status, the user didn't just remove it, and KOReader hasn't
-- marked it finished (which may still be waiting to be sent).
function StatusMenu.wantsReading(menu, filename)
  local status = menu.state.book_status
  if status.status_id or status.shelved or status.shelf then return false end
  local book_id = menu.settings:readBookSetting(filename, "book_id")
  if not book_id or menu.state.removed_book_id == tostring(book_id) then return false end
  local summary = menu.settings:getDocSettings(filename):readSetting("summary")
  return not (summary and summary.status == "complete")
end

-- The submenu's items, checking the open book's status as it opens. Marking a
-- book with no status Currently Reading changes it like choosing one does, so
-- it's confirmed first with "Confirm changes to book read status" on. That's
-- asked before the status is checked, so Wi-Fi is only turned on once.
function StatusMenu.subItems(menu, status_name)
  menu.cache:refreshUserBook()

  local filename = menu.ui.document and menu.ui.document.file
  local items
  local function markReading()
    menu.cache:queueReadingIfNoStatus(filename, function(outcome, err)
      if outcome == "marked" then
        menu.dialog_manager:showStatusResult(true, ("Marked as %s"):format(status_name[STATUS.READING]))
      elseif outcome == "found" then
        local status_id = menu.state.book_status.status_id
        menu.dialog_manager:showStatusResult(true, status_id
          and ("Already marked as %s"):format(status_name[status_id] or tostring(status_id))
          or "Book is already on your shelves")
      else
        menu.dialog_manager:showStatusResult(false, nil, "Book status could not be updated", err)
      end
      -- Unless another menu was opened in the meantime. Rebuilt, as some
      -- items depend on the status.
      local touch_menu = openTouchMenu(menu.ui)
      if outcome and touch_menu and items and touch_menu.item_table == items then
        touch_menu.item_table = menu:getStatusSubMenuItems()
        touch_menu:updateItems()
      end
    end)
  end
  if filename and menu:isActive() and StatusMenu.wantsReading(menu, filename) then
    menu.dialog_manager:maybeConfirm({
      text = ("This book has no known status. Check it, and mark the book as %s if it has none?")
        :format(status_name[STATUS.READING]),
      ok_callback = markReading,
    })
  end

  items = menu:getStatusSubMenuItems()
  return items
end

return StatusMenu
