require("spec.support.koreader_mocks")

local screen_w, screen_h = 700, 900
local scrollbar_w = 18
local title_h = 48
local freed = {}
local last_scroll_child_width
local last_center_content
local last_button_tables = {}
local font_sizes_seen = {}

local function makeSize(w, h)
  return { w = w, h = h }
end

local function makeContainer(kind)
  local cls = {}
  cls.__index = cls
  function cls:new(o)
    o = setmetatable(o or {}, self)
    o._kind = kind
    return o
  end
  function cls:free()
    table.insert(freed, self)
    for _, child in ipairs(self) do
      if type(child) == "table" and child.free then
        child:free()
      end
    end
  end
  return cls
end

local VerticalGroup = makeContainer("VerticalGroup")
function VerticalGroup:getSize()
  local w, h = 0, 0
  for _, child in ipairs(self) do
    local s = child:getSize()
    if s.w > w then w = s.w end
    h = h + s.h
  end
  return makeSize(w, h)
end

local HorizontalGroup = makeContainer("HorizontalGroup")
function HorizontalGroup:getSize()
  local w, h = 0, 0
  for _, child in ipairs(self) do
    local s = child:getSize()
    w = w + s.w
    if s.h > h then h = s.h end
  end
  return makeSize(w, h)
end

local FrameContainer = makeContainer("FrameContainer")
function FrameContainer:getSize()
  local child = self[1]
  local pad = (self.padding or 0) * 2
  local border = (self.bordersize or 0) * 2
  if self.dimen then
    return makeSize(self.dimen.w, self.dimen.h)
  end
  local s = child and child:getSize() or makeSize(0, 0)
  return makeSize(self.width or (s.w + pad + border), s.h + pad + border)
end

local CenterContainer = makeContainer("CenterContainer")
function CenterContainer:getSize()
  return makeSize(self.dimen.w, self.dimen.h)
end

local LeftContainer = makeContainer("LeftContainer")
function LeftContainer:getSize()
  return makeSize(self.dimen.w, self.dimen.h)
end

local ScrollableContainer = makeContainer("ScrollableContainer")
function ScrollableContainer.getScrollbarWidth()
  return scrollbar_w
end
function ScrollableContainer:new(o)
  o = setmetatable(o or {}, self)
  o._kind = "ScrollableContainer"
  if o[1] and o[1].dimen then
    last_scroll_child_width = o[1].dimen.w
    last_center_content = o[1][1]
  end
  return o
end

local VerticalSpan = makeContainer("VerticalSpan")
function VerticalSpan:getSize()
  return makeSize(0, self.width or 0)
end

local HorizontalSpan = makeContainer("HorizontalSpan")
function HorizontalSpan:getSize()
  return makeSize(self.width or 0, 0)
end

local LineWidget = makeContainer("LineWidget")
function LineWidget:getSize()
  return makeSize(self.dimen.w, self.dimen.h)
end

local ProgressWidget = makeContainer("ProgressWidget")
function ProgressWidget:getSize()
  return makeSize(self.width, self.height)
end

local ImageWidget = makeContainer("ImageWidget")
function ImageWidget:getSize()
  return makeSize(self.width, self.height)
end
function ImageWidget:free()
  table.insert(freed, self)
  if self.image_disposable ~= false and self.image and self.image.free then
    self.image:free()
  end
end

local TextWidget = makeContainer("TextWidget")
function TextWidget:getSize()
  local size = (self.face and self.face.size) or 18
  return makeSize(#(self.text or "") * 8, math.floor(size * 1.3))
end

local TextBoxWidget = makeContainer("TextBoxWidget")
function TextBoxWidget:getSize()
  local size = (self.face and self.face.size) or 20
  local lines = 1
  for _ in (self.text or ""):gmatch("\n") do
    lines = lines + 1
  end
  return makeSize(self.width or 100, math.floor(size * 1.35 * lines))
end

local ButtonTable = makeContainer("ButtonTable")
function ButtonTable:new(o)
  o = setmetatable(o or {}, self)
  o._kind = "ButtonTable"
  table.insert(last_button_tables, o)
  return o
end
function ButtonTable:getSize()
  local h = 0
  for _, row in ipairs(self.buttons or {}) do
    local row_h = 0
    for _, btn in ipairs(row) do
      if (btn.height or 0) > row_h then row_h = btn.height or 0 end
    end
    h = h + row_h
  end
  return makeSize(self.width or 100, h)
end

local TitleBar = makeContainer("TitleBar")
function TitleBar:getSize()
  return makeSize(self.width or screen_w, title_h)
end

local FocusManager = {}
FocusManager.__index = FocusManager
function FocusManager:extend(o)
  o = o or {}
  o.__index = o
  return setmetatable(o, self)
end
function FocusManager:new(o)
  o = setmetatable(o or {}, self)
  o.key_events = {}
  o:init()
  return o
end
function FocusManager:free()
  if self[1] and self[1].free then
    self[1]:free()
  end
end
function FocusManager:mergeLayoutInVertical(widget)
  table.insert(self.layout, widget)
end

local default_font_sizes = {
  smalltfont = 24,
  smallinfofont = 20,
  smallinfofontbold = 15,
}

local replacements = {
  ["ffi/blitbuffer"] = {
    COLOR_WHITE = "white",
    COLOR_GRAY = "gray",
    COLOR_LIGHT_GRAY = "lightgray",
    COLOR_DARK_GRAY = "darkgray",
  },
  ["ui/uimanager"] = {
    setDirty = function() end,
  },
  ["ui/widget/buttontable"] = ButtonTable,
  ["ui/widget/container/centercontainer"] = CenterContainer,
  ["device"] = {
    screen = {
      getWidth = function() return screen_w end,
      getHeight = function() return screen_h end,
      scaleBySize = function(_, v) return v end,
    },
  },
  ["ui/widget/focusmanager"] = FocusManager,
  ["ui/font"] = {
    getFace = function(_, name, size)
      local resolved = size or default_font_sizes[name] or 18
      table.insert(font_sizes_seen, { name = name, size = resolved })
      return { name = name, size = resolved }
    end,
  },
  ["ui/widget/container/framecontainer"] = FrameContainer,
  ["ui/geometry"] = { new = function(_, g) return g end },
  ["ui/widget/horizontalgroup"] = HorizontalGroup,
  ["ui/widget/horizontalspan"] = HorizontalSpan,
  ["ui/widget/imagewidget"] = ImageWidget,
  ["ui/widget/container/leftcontainer"] = LeftContainer,
  ["ui/widget/linewidget"] = LineWidget,
  ["ui/widget/progresswidget"] = ProgressWidget,
  ["ui/widget/container/scrollablecontainer"] = ScrollableContainer,
  ["ui/widget/textboxwidget"] = TextBoxWidget,
  ["ui/widget/textwidget"] = TextWidget,
  ["ui/widget/titlebar"] = TitleBar,
  ["ui/widget/verticalgroup"] = VerticalGroup,
  ["ui/widget/verticalspan"] = VerticalSpan,
}

local saved = {}
for name, value in pairs(replacements) do
  saved[name] = package.loaded[name]
  package.loaded[name] = value
end
local old_view = package.loaded["shelfsync/lib/common/ui/dashboard_view"]
package.loaded["shelfsync/lib/common/ui/dashboard_view"] = nil
local View = require("shelfsync/lib/common/ui/dashboard_view")
package.loaded["shelfsync/lib/common/ui/dashboard_view"] = old_view
for name in pairs(replacements) do
  package.loaded[name] = saved[name]
end

local function makeProps(cover_calls)
  local cover = {
    fake_image = true,
    free_count = 0,
    free = function(self) self.free_count = self.free_count + 1 end,
  }
  local doc = {
    getCoverPageImage = function()
      if cover_calls then cover_calls.count = cover_calls.count + 1 end
      return cover
    end,
  }
  return {
    document = doc,
    book_title = "Oathbringer",
    book_author = "Brandon Sanderson",
    progress_text = "Page 1 of 3001  ·  0%",
    progress = 0.25,
    sync_details = table.concat({
      "Linked: StoryGraph, Hardcover, Goodreads",
      "Last known: Currently Reading",
      "Active automatic tracking: 3/3",
    }, "\n"),
    primary_button = { text = "Sync progress", callback = function() end },
    reading_buttons = {
      { { text = "Edit progress" }, { text = "Reading status" } },
      { { text = "Link or relink" }, { text = "Write a review" } },
      { { text = "Automatic tracking" }, { text = "Book options" } },
    },
    management_buttons = {
      { { text = "Connections" }, { text = "Settings" } },
    },
  }, cover
end

local function findNode(node, predicate)
  if type(node) ~= "table" then return nil end
  if predicate(node) then return node end
  for _, child in ipairs(node) do
    local found = findNode(child, predicate)
    if found then return found end
  end
  return nil
end

describe("Dashboard View responsive layout", function()
  before_each(function()
    freed = {}
    last_scroll_child_width = nil
    last_center_content = nil
    last_button_tables = {}
    font_sizes_seen = {}
  end)

  it("fits tall portrait viewport in normal single-column style without scrollbar", function()
    screen_w, screen_h = 700, 900
    local view = View:new(makeProps())
    assert.equals(700, last_scroll_child_width)
    assert.equals(0, #freed)
    local columns = findNode(last_center_content, function(n)
      return n._kind == "HorizontalGroup" and n[1] and n[1]._kind == "VerticalGroup"
    end)
    assert.is_nil(columns)
    assert.equals(54, view.layout[1].buttons[1][1].height)
    assert.equals("white", view.layout[1].buttons[1][1].background)
    assert.equals(52, view.layout[2].buttons[1][1].height)
    assert.is_nil(view.layout[2].buttons[1][1].background)
  end)

  it("switches to compact single-column style on near-square viewport before scrolling", function()
    screen_w, screen_h = 645, 596
    local view = View:new(makeProps())
    assert.equals(645, last_scroll_child_width)
    assert.is_true(#freed > 0)
    assert.equals(42, view.layout[1].buttons[1][1].height)
    assert.equals(40, view.layout[2].buttons[1][1].height)
    local columns = findNode(last_center_content, function(n)
      return n._kind == "HorizontalGroup" and n[1] and n[1]._kind == "VerticalGroup"
    end)
    assert.is_nil(columns)
  end)

  it("uses two-column wide layout on short landscape viewport when single-column overflows", function()
    screen_w, screen_h = 800, 420
    local view = View:new(makeProps())
    assert.equals(800, last_scroll_child_width)
    assert.is_true(#freed > 0)
    local columns = findNode(last_center_content, function(n)
      return n._kind == "HorizontalGroup"
        and n[1] and n[1]._kind == "VerticalGroup"
        and n[3] and n[3]._kind == "VerticalGroup"
    end)
    assert.is_not_nil(columns)
    assert.equals(42, view.layout[1].buttons[1][1].height)
  end)

  it("falls back to scrollbar width on tiny viewport", function()
    screen_w, screen_h = 500, 260
    local view = View:new(makeProps())
    assert.equals(500 - scrollbar_w, last_scroll_child_width)
    assert.is_true(#freed > 0)
    assert.equals(42, view.layout[1].buttons[1][1].height)
  end)

  it("does not mutate caller button definitions and restores normal style on resize", function()
    screen_w, screen_h = 645, 596
    local props = makeProps()
    local view = View:new(props)
    assert.is_nil(props.primary_button.height)
    assert.is_nil(props.reading_buttons[1][1].height)
    assert.is_nil(props.management_buttons[1][1].height)
    assert.equals(42, view.layout[1].buttons[1][1].height)

    screen_w, screen_h = 700, 900
    view:onScreenResize()
    assert.equals(700, last_scroll_child_width)
    assert.equals(54, view.layout[1].buttons[1][1].height)
    assert.equals("white", view.layout[1].buttons[1][1].background)
    assert.equals(52, view.layout[2].buttons[1][1].height)
    assert.is_nil(view.layout[2].buttons[1][1].background)
    assert.is_nil(props.primary_button.height)
  end)

  it("renders cleanly when no book is open", function()
    screen_w, screen_h = 700, 900
    local view = View:new {
      document = nil,
      book_title = "No book open",
      sync_details = "Open a book to manage its reading and sync.",
      management_buttons = {
        { { text = "Connections" }, { text = "Settings" } },
      },
    }
    assert.equals(700, last_scroll_child_width)
    assert.equals(1, #view.layout)
    assert.equals(52, view.layout[1].buttons[1][1].height)
  end)

  it("fetches cover image at most once across layout passes", function()
    local cover_calls = { count = 0 }
    screen_w, screen_h = 500, 260
    View:new(makeProps(cover_calls))
    assert.equals(1, cover_calls.count)
  end)

  it("keeps cover image alive across discarded passes and frees it on view free", function()
    screen_w, screen_h = 800, 420
    local props, cover = makeProps()
    local view = View:new(props)
    assert.equals(0, cover.free_count)
    local cover_widget = findNode(last_center_content, function(n) return n._kind == "ImageWidget" end)
    assert.is_not_nil(cover_widget)
    assert.is_true(cover_widget.image_disposable)
    view:free()
    assert.equals(1, cover.free_count)
  end)

  it("does not use two-column wide layout below minimum width", function()
    screen_w, screen_h = 680, 420
    View:new(makeProps())
    local columns = findNode(last_center_content, function(n)
      return n._kind == "HorizontalGroup"
        and n[1] and n[1]._kind == "VerticalGroup"
        and n[3] and n[3]._kind == "VerticalGroup"
    end)
    assert.is_nil(columns)
  end)

  it("only registers button tables from the winning layout pass", function()
    local freed_set = {}
    screen_w, screen_h = 800, 420
    local view = View:new(makeProps())
    for _, node in ipairs(freed) do
      freed_set[node] = true
    end
    assert.equals(3, #view.layout)
    for _, table_widget in ipairs(view.layout) do
      assert.is_nil(freed_set[table_widget])
    end
    assert.is_true(#last_button_tables > #view.layout)
  end)
end)