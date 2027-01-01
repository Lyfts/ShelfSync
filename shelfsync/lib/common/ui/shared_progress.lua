local _ = require("gettext")
local T = require("ffi/util").template
local Device = require("device")
local UIManager = require("ui/uimanager")
local ButtonDialog = require("ui/widget/buttondialog")
local InfoMessage = require("ui/widget/infomessage")
local SpinWidget = require("ui/widget/spinwidget")
local ICON = require("shelfsync/lib/common/constants/icons")

local function tryRequire(name)
  local ok, mod = pcall(require, name)
  if ok then return mod end
  return nil
end

local Blitbuffer = tryRequire("ffi/blitbuffer")
local Font = tryRequire("ui/font")
local TextBoxWidget = tryRequire("ui/widget/textboxwidget")

local Screen = Device.screen

local function scale(n)
  local screen = Device.screen or Screen
  return screen and screen:scaleBySize(n) or n
end

local Progress = {}
Progress.__index = Progress
function Progress:new(o) return setmetatable(o or {}, self) end

local function providerLabels(entries)
  local labels = {}
  for _entry_index, entry in ipairs(entries) do
    table.insert(labels, _(entry.provider.label))
  end
  return table.concat(labels, ", ")
end

local function progressProviders(self)
  local eligible, skipped = {}, {}
  for _provider_index, provider in ipairs(self.providers) do
    local engine = self.engines[provider.key]
    if engine and engine.provider.tracks_progress ~= false and engine:isActive() and engine.settings:bookLinked() then
      local entry = { provider = provider, engine = engine }
      local status_id = (engine.state.book_status or {}).status_id
      -- An unknown status means the lookup hasn't returned yet, not that the
      -- book stopped being read. Don't hide the editor behind a pending fetch.
      if status_id and status_id ~= provider.constants.STATUS.READING then
        local status_name = provider.constants.STATUS_NAME[status_id]
        entry.skip_reason = status_name
            and T(_("not currently reading (%1)"), _(status_name))
          or _("reading status is unknown; use Sync progress to refresh it")
        entry.short_reason = status_name and _(status_name) or _("Status unknown")
        table.insert(skipped, entry)
      elseif engine.provider.requires_remote_page_count
          and (not tonumber(engine.settings:pages()) or tonumber(engine.settings:pages()) <= 0) then
        entry.skip_reason = _("linked edition page count is unavailable")
        entry.short_reason = _("No page count")
        table.insert(skipped, entry)
      else
        table.insert(eligible, entry)
      end
    end
  end
  return eligible, skipped
end

local function progressTargetLabel(value, update_type, remote_pages)
  if update_type == "pages" then
    return T(_("Page %1 / %2"), value, remote_pages or "?")
  end
  return T(_("%1%"), value)
end

local function progressSkippedLabels(entries)
  local labels = {}
  for _entry_index, entry in ipairs(entries) do
    table.insert(labels, T(_("%1 (%2)"), _(entry.provider.label), entry.skip_reason))
  end
  return table.concat(labels, ", ")
end

local function updateProgressAcrossProviders(self, document, chosen_value, targets, skipped, mode)
  local confirmation_lines = {
    mode == "percentage" and T(_("Set progress to %1%?"), chosen_value)
      or mode == "edition" and T(_("Set progress to edition page %1?"), chosen_value)
      or T(_("Set progress to local page %1 / %2?"), chosen_value, document:getPageCount()),
  }
  local moves_backwards, unknown = {}, {}
  for _target_index, target in ipairs(targets) do
    table.insert(confirmation_lines, T(_("%1: %2"),
      _(target.provider.label), target.preview_label))
    local status = target.engine.state.book_status
    local status_known = status and status.status_id ~= nil
    local progress_unknown = not status_known
      or (target.engine.provider.isRemoteProgressUnknown
        and target.engine.provider:isRemoteProgressUnknown(status, target.update_type, document.file))
    if progress_unknown then
      table.insert(unknown, target)
    end
    local remote_progress = tonumber(target.engine.provider:getRemoteProgress(
      status, target.update_type, document.file
    ))
    if not progress_unknown then target.confirmed_remote = remote_progress end
    if not progress_unknown and remote_progress and target.value < remote_progress then
      table.insert(moves_backwards, target)
    end
  end
  if #moves_backwards > 0 then
    table.insert(confirmation_lines, "\n" .. T(_("This moves progress backward on: %1"), providerLabels(moves_backwards)))
  end
  if #unknown > 0 then
    table.insert(confirmation_lines, "\n" .. T(_("Current progress is unknown and may be overwritten on: %1"), providerLabels(unknown)))
  end
  if #skipped > 0 then
    table.insert(confirmation_lines, "\n" .. T(_("Will be left unchanged: %1"), progressSkippedLabels(skipped)))
  end

  local confirmation_dialog = targets[1].engine.dialog_manager
  local confirm_options = {
    text = table.concat(confirmation_lines, "\n"),
    ok_callback = function()
      local progress_message = InfoMessage:new {
        text = T(_("Updating progress on %1..."), providerLabels(targets)),
      }
      UIManager:show(progress_message)

      local succeeded, failed = {}, {}
      local stopped = {}
      local target_index = 1
      local function finish()
        UIManager:close(progress_message)
        if self.on_update then self.on_update() end

        local messages = {}
        if #succeeded > 0 then
          table.insert(messages, T(_("Updated progress on: %1"), providerLabels(succeeded)))
        end
        if #failed > 0 then
          local labels = {}
          for _index, target in ipairs(failed) do
            table.insert(labels, _(target.provider.label) .. (target.failure_reason and (": " .. target.failure_reason) or ""))
          end
          table.insert(messages, T(_("Could not update progress on: %1"), table.concat(labels, "; ")))
        end
        if #stopped > 0 then
          table.insert(messages, T(_("Stopped before updating: %1"), providerLabels(stopped)))
        end
        if #skipped > 0 then
          table.insert(messages, T(_("Left unchanged: %1"), progressSkippedLabels(skipped)))
        end
        UIManager:show(InfoMessage:new {
          text = table.concat(messages, "\n"),
          icon = (#failed > 0 or #stopped > 0) and "notice-warning" or nil,
        })
      end

      local function updateNextProvider()
        if target_index > #targets then
          finish()
          return
        end
        if self.ui.document ~= document then
          while target_index <= #targets do
            table.insert(stopped, targets[target_index])
            target_index = target_index + 1
          end
          finish()
          return
        end

        local target = targets[target_index]
        target_index = target_index + 1
        local function send(confirmed_remote)
          local book = target.engine.settings:readBookSettings(document.file)
          if self.ui.document ~= document or not book
              or tostring(book.book_id) ~= tostring(target.book_id)
              or tostring(book.edition_id) ~= tostring(target.edition_id) then
            table.insert(stopped, target)
            return updateNextProvider()
          end
          local call_ok = xpcall(function()
            target.engine:updateProgressValue(function(result, reason, remote)
              if reason == "progress_advanced" then
                UIManager:close(progress_message)
                target.engine.dialog_manager:confirm {
                  text = T(_("Progress on %1 has advanced to %2. Update it backward to %3?"),
                    _(target.provider.label), remote, target.value),
                  ok_callback = function() UIManager:show(progress_message); send(remote) end,
                  cancel_callback = function()
                    table.insert(stopped, target)
                    UIManager:show(progress_message)
                    updateNextProvider()
                  end,
                }
                return
              end
              if result then
                table.insert(succeeded, target)
              else
                if reason then
                  target.engine.settings:debugWarn(target.engine.label .. ": manual progress update failed")
                  if type(reason) == "string" and reason ~= "" then target.failure_reason = reason end
                end
                table.insert(failed, target)
              end
              updateNextProvider()
            end, target.value, target.update_type, confirmed_remote, target)
          end, debug.traceback)
          if not call_ok then
            target.engine.settings:debugWarn(target.engine.label .. ": manual progress update raised an error")
            target.failure_reason = _("An unexpected error occurred")
            table.insert(failed, target)
            updateNextProvider()
          end
        end
        send(target.confirmed_remote)
      end

      updateNextProvider()
    end,
  }
  if #moves_backwards > 0 or #unknown > 0 then
    confirmation_dialog:confirm(confirm_options)
  else
    confirmation_dialog:maybeConfirm(confirm_options)
  end
end

local function pickProgress(self, entries, unchanged, mode)
  local document = self.ui.document
  local total_pages = tonumber(document:getPageCount())
  local by_percentage, by_edition = mode == "percentage", mode == "edition"
  if not by_percentage and not by_edition and (not total_pages or total_pages <= 0) then
    UIManager:show(InfoMessage:new { text = _("Local page count is unavailable") })
    return
  end

  local current_page = self.ui:getCurrentPage()
  local initial = by_percentage and total_pages and total_pages > 0
    and math.floor(current_page * 100 / total_pages + 0.5) or current_page
  local edition_pages = by_edition and tonumber(entries[1].engine.settings:pages())
  if by_edition then
    initial = entries[1].engine.provider:getRemoteProgress(entries[1].engine.state.book_status, "pages", document.file) or 0
  end
  local spinner = SpinWidget:new {
    value = initial,
    value_min = 0,
    value_max = by_percentage and 100 or edition_pages or total_pages,
    value_step = 1,
    value_hold_step = by_percentage and 10 or 20,
    ok_text = _("Preview updates"),
    title_text = by_percentage and _("Set progress percentage")
      or by_edition and _("Set edition page") or _("Set current local page"),
    callback = function(spin)
      if self.ui.document ~= document then return end
      local chosen = tonumber(spin.value)
      local targets, skipped = {}, unchanged or {}
      for _entry_index, entry in ipairs(entries) do
        local value, update_type, preview_label, reason
        if by_edition then
          value, update_type = chosen, "pages"
          preview_label = progressTargetLabel(value, update_type, edition_pages)
        elseif by_percentage then
          if entry.engine.provider.canPushProgress
              and not entry.engine.provider:canPushProgress("percentage", document.file) then
            reason = _("needs a known edition page count")
          else
            value, update_type = chosen, "percentage"
            preview_label = T(_("%1%"), value)
          end
        else
          local remote_pages
          value, update_type, remote_pages = entry.engine:getProgressTarget(chosen, total_pages)
          if value ~= nil then
            preview_label = progressTargetLabel(value, update_type, remote_pages)
          else
            reason = remote_pages or update_type or _("page mapping is unavailable")
          end
        end
        if reason then
          entry.skip_reason = reason
          table.insert(skipped, entry)
        else
          local book = entry.engine.settings:readBookSettings(document.file) or {}
          table.insert(targets, {
            provider = entry.provider,
            engine = entry.engine,
            value = value,
            update_type = update_type,
            preview_label = preview_label,
            book_id = book.book_id,
            edition_id = book.edition_id,
          })
        end
      end

      if #targets == 0 then
        UIManager:show(InfoMessage:new {
          text = #skipped > 0
            and T(_("No providers can be updated. %1"), progressSkippedLabels(skipped))
            or _("No linked providers are currently marked as reading"),
          icon = "notice-warning",
        })
        return
      end
      updateProgressAcrossProviders(self, document, chosen, targets, skipped, mode)
    end,
  }
  UIManager:show(spinner)
end

local function providerProgressDetail(engine)
  local percent = engine.provider.getRemotePercent
    and engine.provider:getRemotePercent(engine.state.book_status)
  if type(percent) == "number" then
    return T(_("%1%"), math.floor(percent + 0.5))
  end
  return _("Progress unknown")
end

local function applyMultilineButtons(dialog, buttons)
  if not dialog.getButtonById then return end
  local bb = Blitbuffer or tryRequire("ffi/blitbuffer")
  local font = Font or tryRequire("ui/font")
  local tbw = TextBoxWidget or tryRequire("ui/widget/textboxwidget")
  if not (bb and font and tbw) then return end

  for _, button_row in ipairs(buttons) do
    for _, item in ipairs(button_row) do
      if item.multiline and item.id then
        local button = dialog:getButtonById(item.id)
        if button and button.label_container and button.label_container.dimen then
          if button.label_widget and button.label_widget.free then
            button.label_widget:free()
          end
          button.text = item.text
          button.label_widget = tbw:new {
            text = button.text,
            face = font:getFace("cfont", item.font_size),
            bold = item.font_bold == true,
            alignment = item.align or "center",
            width = button.label_container.dimen.w,
            height = button.label_container.dimen.h,
            height_adjust = false,
            height_overflow_show_ellipsis = true,
            fgcolor = button.enabled ~= false and bb.COLOR_BLACK or bb.COLOR_DARK_GRAY,
          }
          button.label_container[1] = button.label_widget
        end
      end
    end
  end
end

function Progress:show(mode)
  if not self.ui.document then return end
  local document = self.ui.document
  local by_percentage = mode == "percentage"
  local current_mode = by_percentage and "percentage" or "pages"
  local eligible, skipped = progressProviders(self)
  if #eligible == 0 then
    UIManager:show(InfoMessage:new {
      text = #skipped > 0 and T(_("No services can be updated. %1"), progressSkippedLabels(skipped))
        or _("Link this book to an active service marked as reading first."),
      icon = "notice-warning",
    })
    return
  end

  local by_key = {}
  for _entry_index, entry in ipairs(eligible) do by_key[entry.provider.key] = entry end
  for _entry_index, entry in ipairs(skipped) do
    if not by_key[entry.provider.key] then by_key[entry.provider.key] = entry end
  end

  local linked_count = 0
  for _index, provider in ipairs(self.providers) do
    local engine = self.engines[provider.key]
    if engine and engine.settings:bookLinked() then linked_count = linked_count + 1 end
  end
  local function showMethods(entry, show_back)
    local engine, provider = entry.engine, entry.provider
    local methods, method_dialog = {}, nil
    local function addMethod(label, entry_mode)
      table.insert(methods, { { text = label, callback = function()
        method_dialog:onClose()
        if self.ui.document == document then pickProgress(self, { entry }, nil, entry_mode) end
      end } })
    end
    addMethod(_("Local page"), "pages")
    if not engine.provider.canPushProgress or engine.provider:canPushProgress("percentage", document.file) then
      addMethod(_("Percentage"), "percentage")
    end
    local pages = tonumber(engine.settings:pages())
    if pages and pages > 0 then addMethod(_("Edition page"), "edition") end
    if show_back then
      table.insert(methods, { { text = _("Back"), callback = function()
        method_dialog:onClose()
        if self.ui.document == document then self:show(current_mode) end
      end } })
    end
    method_dialog = ButtonDialog:new { title = _(provider.label) .. ": " .. _("Edit progress"), buttons = methods }
    UIManager:show(method_dialog)
  end
  if linked_count == 1 then
    showMethods(eligible[1], false)
    return
  end

  local dialog
  local mode_pages_item, mode_percentage_item
  local function modeText(label, selected)
    return (selected and ICON.CHECKBOX_CHECKED .. "  " or ICON.CHECKBOX_UNCHECKED .. "  ") .. label
  end
  local function dialogTitle(active_mode)
    return _("Edit progress") .. (active_mode == "percentage" and _(" — Percentage") or _(" — Pages"))
  end
  local function updateModeUI(next_mode)
    current_mode = next_mode
    local title = dialogTitle(current_mode)
    mode_pages_item.text = modeText(_("All: pages"), current_mode == "pages")
    mode_percentage_item.text = modeText(_("All: percentage"), current_mode == "percentage")
    if dialog.setTitle then
      dialog:setTitle(title)
      applyMultilineButtons(dialog, dialog.buttons)
    else
      dialog.title = title
      if dialog.getButtonById then
        local pages_btn = dialog:getButtonById("mode_pages")
        if pages_btn and pages_btn.setText then
          pages_btn:setText(mode_pages_item.text, pages_btn.width)
        end
        local pct_btn = dialog:getButtonById("mode_percentage")
        if pct_btn and pct_btn.setText then
          pct_btn:setText(mode_percentage_item.text, pct_btn.width)
        end
      end
    end
    if UIManager.setDirty then UIManager:setDirty(dialog, "ui") end
  end
  local function modeButton(id, label, selected, next_mode)
    return {
      id = id,
      text = modeText(label, selected),
      callback = function()
        if self.ui.document ~= document then
          dialog:onClose()
          return
        end
        updateModeUI(next_mode)
      end,
    }
  end
  mode_pages_item = modeButton("mode_pages", _("All: pages"), current_mode == "pages", "pages")
  mode_percentage_item = modeButton("mode_percentage", _("All: percentage"), current_mode == "percentage", "percentage")
  local buttons = {
    {
      mode_pages_item,
      mode_percentage_item,
    },
    {
      {
        text = _("Set all linked services at once"),
        callback = function()
          dialog:onClose()
          if self.ui.document == document then
            pickProgress(self, eligible, skipped, current_mode)
          end
        end,
      },
    },
  }
  local row = {}
  for _provider_index, provider in ipairs(self.providers) do
    local engine = self.engines[provider.key]
    if engine and engine.settings:bookLinked() then
      local entry = by_key[provider.key]
      local detail
      if not entry then
        detail = _("Sync unavailable")
      elseif entry.short_reason or entry.skip_reason then
        detail = entry.short_reason or entry.skip_reason
      else
        detail = providerProgressDetail(engine)
      end
      table.insert(row, {
        id = "provider_" .. provider.key,
        text = _(provider.label) .. "\n" .. detail,
        multiline = true,
        font_size = 17,
        font_bold = false,
        height = scale(58),
        enabled = entry ~= nil and entry.skip_reason == nil,
        callback = function()
          dialog:onClose()
          if self.ui.document ~= document then return end
          showMethods(entry, true)
        end,
      })
      if #row == 2 then
        table.insert(buttons, row)
        row = {}
      end
    end
  end
  if #row > 0 then table.insert(buttons, row) end

  dialog = ButtonDialog:new {
    title = dialogTitle(current_mode),
    title_align = "left",
    use_info_style = false,
    width_factor = 0.9,
    rows_per_page = 5,
    buttons = buttons,
  }
  applyMultilineButtons(dialog, buttons)
  UIManager:show(dialog)
end

return Progress
