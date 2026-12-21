--[[
2-tale-tally.lua -- KOReader user patch (companion to Tale Tally). Put it in  koreader/patches/  and restart
KOReader. It replaces the two older patches (2-eink-covers.lua and 2-send-to-taletally.lua): delete those.
Save to EPUB is now in 2-save-to-epub.lua and character spacing in 2-character-spacing.lua.

1. E-ink covers. On an e-ink (greyscale) screen, a book's cover is shown as cover-eink.<png|jpg|jpeg|webp> when
   that file sits next to the book's cover (in the book's .sdr folder), instead of cover.<ext>. Colour screens,
   and colour rendering turned on, keep using cover.<ext> untouched. If cover.<ext> is newer than
   cover-eink.<ext>, the e-ink file is ignored (it is out of date).

   It changes only what is SHOWN (file browser, Cover Browser, Bookshelf, book cover screensaver, book status).
   "Book information" still shows the original cover, and Reset / move / rename still act on cover.<ext>.

   Covers that Cover Browser has already stored are refreshed once per book, the first time the book is looked
   at after a cover-eink file appears, changes or goes away (the last-seen time is kept in
   settings/eink_covers_seen.lua).

2. To Tale Tally. Adds a "To Tale Tally" button to the image viewer (the screen that opens when you long-press
   an image in a book; tap the middle of the screen to show its buttons). It asks for a name, already filled in
   as "Title -- Author (image 1)": press Save to keep it, or edit it first. The picture is saved as a PNG named
   that into the folder  TTinbox  inside your KOReader home (Books) folder. Tale Tally then turns whatever is in
   TTinbox into screensavers (same size, e-ink and border settings as the book screensavers).

Each part is loaded on its own, so if one fails (a KOReader update, say) the other still works; the reason goes
to KOReader's log.
--]]

local DataStorage = require("datastorage")
local UIManager = require("ui/uimanager")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local util = require("util")

local INBOX = "TTinbox"

-- Tale Tally's inbox folder: inside the KOReader home (Books) folder.
local function inboxDir()
    local home = G_reader_settings:readSetting("home_dir")
    if not home or home == "" then
        local ReaderUI = require("apps/reader/readerui")
        local ui = ReaderUI.instance
        local file = ui and ui.document and ui.document.file
        home = file and util.splitFilePathName(file):gsub("/$", "") or DataStorage:getDataDir()
    end
    return (home:gsub("/$", "")) .. "/" .. INBOX
end

-- ===== part_eink_covers
local function part_eink_covers()
    local Device = require("device")
    local DocSettings = require("docsettings")
    local DocumentRegistry = require("document/documentregistry")
    local FileManagerBookInfo = require("apps/filemanager/filemanagerbookinfo")
    local LuaSettings = require("luasettings")
    local userpatch = require("userpatch")
    local EXTENSIONS = { "png", "jpg", "jpeg", "webp" }

    -- true on a greyscale screen (and on a colour e-ink screen with colour rendering turned off)
    local function useEinkCovers()
        return not Device.screen:isColorEnabled()
    end

    -- Path and modification time of this book's cover-eink file, or nil.
    local function findEinkCover(file)
        if not file then return nil end
        local custom = DocSettings:findCustomCoverFile(file)
        local dir
        if custom then
            dir = custom:match("^(.*)/[^/]*$")
        else
            dir = DocSettings:getSidecarDir(file)
        end
        if not dir or dir == "" then return nil end
        local custom_mtime = custom and lfs.attributes(custom, "modification")
        for _, ext in ipairs(EXTENSIONS) do
            local path = dir .. "/cover-eink." .. ext
            local attr = lfs.attributes(path)
            if attr and attr.mode == "file" then
                if custom_mtime and custom_mtime > attr.modification then
                    return nil -- the cover is newer: this e-ink picture is out of date
                end
                return path, attr.modification
            end
        end
        return nil
    end

    -- 1. What gets shown: ask for the e-ink picture first.
    local orig_getCoverImage = FileManagerBookInfo.getCoverImage
    function FileManagerBookInfo:getCoverImage(document, file, force_orig)
        if not force_orig and useEinkCovers() then
            local eink = findEinkCover(file or (document and document.file))
            if eink then
                local cover_doc = DocumentRegistry:openDocument(eink)
                if cover_doc then
                    local cover_bb = cover_doc:getCoverPageImage()
                    cover_doc:close()
                    if cover_bb then
                        return cover_bb, eink
                    end
                end
            end
        end
        return orig_getCoverImage(self, document, file, force_orig)
    end

    -- 2. Cover Browser keeps the covers it has already read. When a book's cover-eink file is new, changed or gone
    --    (compared with what we saw last time), forget that book's stored cover once so it is read again.
    local seen
    local checked = {}
    local flush_scheduled = false

    local function seenSettings()
        if not seen then
            seen = LuaSettings:open(DataStorage:getSettingsDir() .. "/eink_covers_seen.lua")
        end
        return seen
    end

    local function scheduleFlush()
        if flush_scheduled then return end
        flush_scheduled = true
        UIManager:scheduleIn(2, function()
            flush_scheduled = false
            seenSettings():flush()
        end)
    end

    local function syncStoredCover(BookInfoManager, filepath)
        if checked[filepath] then return end
        checked[filepath] = true
        if lfs.attributes(filepath, "mode") ~= "file" then return end
        local mtime
        if useEinkCovers() then
            local _, m = findEinkCover(filepath)
            mtime = m
        end
        local s = seenSettings()
        local known = s:readSetting(filepath)
        if mtime ~= known then
            logger.dbg("eink-covers: refreshing stored cover of", filepath)
            BookInfoManager:deleteBookInfo(filepath)
            if mtime then
                s:saveSetting(filepath, mtime)
            else
                s:delSetting(filepath)
            end
            scheduleFlush()
        end
    end

    local patched_bim = false
    local function patchCoverBrowser()
        if patched_bim then return end
        local ok, BookInfoManager = pcall(require, "bookinfomanager")
        if not ok or type(BookInfoManager) ~= "table" or not BookInfoManager.getBookInfo then
            logger.warn("eink-covers: Cover Browser's BookInfoManager not found; stored covers will not be refreshed")
            return
        end
        patched_bim = true
        local orig_getBookInfo = BookInfoManager.getBookInfo
        BookInfoManager.getBookInfo = function(self, filepath, get_cover)
            if filepath then
                local pok, err = pcall(syncStoredCover, self, filepath)
                if not pok then logger.warn("eink-covers:", err) end
            end
            return orig_getBookInfo(self, filepath, get_cover)
        end
    end

    userpatch.registerPatchPluginFunc("coverbrowser", patchCoverBrowser)
end

-- ===== part_send_to_taletally
local function part_send_to_taletally()
    local ImageViewer = require("ui/widget/imageviewer")
    local ButtonTable = require("ui/widget/buttontable")
    local InfoMessage = require("ui/widget/infomessage")
    local InputDialog = require("ui/widget/inputdialog")
    local function cleanName(s)
        s = s:gsub("[\\/:*?\"<>|%c]", ""):gsub("%s+", " ")
        s = s:gsub("^%s+", ""):gsub("[%s%.]+$", "")
        return s
    end

    -- "Title -- Author (image N)" for the book being read, with the first N that is not taken yet.
    local function suggestedName(dir)
        local base = "Image"
        local ReaderUI = require("apps/reader/readerui")
        local ui = ReaderUI.instance
        local props = ui and ui.doc_props
        if props then
            local title = props.display_title or props.title
            local author = props.authors and props.authors:gsub("\n", ", ")
            if title and title ~= "" then
                base = (author and author ~= "") and (title .. " -- " .. author) or title
            end
        end
        base = cleanName(base)
        local n = 1
        while lfs.attributes(dir .. "/" .. base .. " (image " .. n .. ").png", "mode") do n = n + 1 end
        return base .. " (image " .. n .. ")"
    end

    local function save(viewer, name)
        name = cleanName(name)
        if name == "" then name = "Image" end
        local dir = inboxDir()
        util.makePath(dir)
        local path = dir .. "/" .. name .. ".png"
        local bb = viewer.image
        if viewer._scaled_image_func then -- a scalable (SVG) image: ask for it at its native size
            local ok, native = pcall(viewer._scaled_image_func, 1)
            if ok and native then bb = native end
        end
        local ok, err
        if bb and type(bb.writeToFile) == "function" then
            ok, err = pcall(bb.writeToFile, bb, path, "png")
        elseif bb and type(bb.writePNG) == "function" then
            ok, err = pcall(bb.writePNG, bb, path)
        else
            ok, err = false, "this KOReader cannot save this picture"
        end
        local size = lfs.attributes(path, "size")
        if ok and size and size > 0 then
            UIManager:show(InfoMessage:new{ text = "Saved for Tale Tally:\n" .. name .. ".png", timeout = 3 })
        else
            logger.warn("send to Tale Tally failed", err)
            UIManager:show(InfoMessage:new{ text = "Could not save the picture:\n" .. tostring(err or "unknown error") })
        end
    end

    local function ask(viewer)
        local dialog
        dialog = InputDialog:new{
            title = "Name for the screensaver",
            input = suggestedName(inboxDir()),
            buttons = {{
                { text = "Cancel", id = "close", callback = function() UIManager:close(dialog) end },
                { text = "Save", is_enter_default = true, callback = function()
                    local name = dialog:getInputText()
                    UIManager:close(dialog)
                    save(viewer, name)
                end },
            }},
        }
        UIManager:show(dialog)
        dialog:onShowKeyboard()
    end

    -- The image viewer builds its buttons inside init(); add ours to its row while it does.
    local building
    local orig_iv_init = ImageViewer.init
    ImageViewer.init = function(self, ...)
        building = self
        local ok, err = pcall(orig_iv_init, self, ...)
        building = nil
        if not ok then error(err, 0) end
    end

    local orig_bt_init = ButtonTable.init
    ButtonTable.init = function(self, ...)
        local viewer = building
        if viewer and self.buttons and self.buttons[1] then
            local row = self.buttons[1]
            local has_close = false
            for _, b in ipairs(row) do if b.id == "close" then has_close = true end end
            if has_close then
                table.insert(row, #row, {
                    id = "to_taletally",
                    text = "To Tale Tally",
                    callback = function() ask(viewer) end,
                })
            end
        end
        return orig_bt_init(self, ...)
    end
end

for name, fn in pairs({
    eink_covers = part_eink_covers,
    send_to_taletally = part_send_to_taletally,
}) do
    local ok, err = pcall(fn)
    if not ok then logger.warn("tale-tally patch: " .. name .. " failed to load:", err) end
end
