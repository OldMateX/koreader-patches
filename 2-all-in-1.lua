--[[
2-tale-tally.lua -- KOReader user patch (companion to Tale Tally). Put it in  koreader/patches/  and restart
KOReader. It replaces the two older patches (2-eink-covers.lua and 2-send-to-taletally.lua): delete those.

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

3. Save to EPUB. In Book information (long-press a book in the file browser, "Book information"), long-press the
   title, author(s), series, series index, keywords or description to customise it, as KOReader always allowed. If the book is an EPUB, a
   "Save to EPUB" row now appears: tap it to write those edits into the EPUB file itself. The original is kept next
   to it as <name>.epub.bak. Saving changes the file, so KOReader's checksum for the book changes too: the patch
   updates the checksum in the book's saved progress/notes, in the reading statistics database, and leaves a note
   (TTinbox/checksum-changes.txt) for Tale Tally to move its own records. Works from the file browser with the book
   closed, and with book metadata stored in the book's folder (the default) or in the docsettings folder.

4. Character spacing. Adds Typeset > Style tweaks > Text > Character spacing (above "Line heights"): choose
   -0.08 to 0.15 em of space between letters, in steps of 0.005.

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

-- ===== part_save_metadata
-- Adds a "Save to EPUB" row to Book information. KOReader lets you customise a book's title, author(s), series,
-- series index, keywords and description (long-press the field); those edits live in a side file. The new row writes them into the EPUB itself,
-- then keeps everything that is keyed by the book's checksum in step (see the notes in the header of this file).
local function part_save_metadata()
    local BookInfo = require("apps/filemanager/filemanagerbookinfo")
    local ConfirmBox = require("ui/widget/confirmbox")
    local DocSettings = require("docsettings")
    local Event = require("ui/event")
    local InfoMessage = require("ui/widget/infomessage")
    local KeyValuePage = require("ui/widget/keyvaluepage")

    local function fail(msg) error(msg, 0) end

    local KEYS = { "title", "authors", "series", "series_index", "keywords", "description" }
    -- Already-compressed files are stored as they are; everything else is deflated.
    local STORED = {
        jpg = true, jpeg = true, png = true, gif = true, webp = true, mp3 = true, mp4 = true, m4a = true,
        m4v = true, ogg = true, woff = true, woff2 = true, zip = true,
    }

    -- ---- small XML helpers (the OPF is edited as text so that everything else in it stays exactly as it was)

    local function escapeText(s)
        return (tostring(s):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"))
    end

    local function escapeAttr(s)
        return (escapeText(s):gsub('"', "&quot;"))
    end

    local function patternEscape(s)
        return (s:gsub("%p", "%%%0"))
    end

    -- The first <name ...>...</name>: start and end of the whole element, end of its opening tag, start of its
    -- closing tag. Self-closing elements are skipped.
    local function findElement(xml, name, init)
        local from = init or 1
        while true do
            local a, b = xml:find("<" .. name, from, true)
            if not a then return nil end
            local c = xml:sub(b + 1, b + 1)
            if c == ">" or c:match("%s") then
                local open_end = xml:find(">", b + 1, true)
                if not open_end then return nil end
                if xml:sub(open_end - 1, open_end - 1) ~= "/" then
                    local close_a, close_b = xml:find("</" .. name .. ">", open_end, true)
                    if close_a then return a, close_b, open_end, close_a end
                end
            end
            from = b + 1
        end
    end

    -- The first <tagname ...> (or self-closing) whose text satisfies test(tag): start, end, text.
    local function findTag(xml, tagname, test, init)
        local from = init or 1
        while true do
            local a, b = xml:find("<" .. tagname .. "%s[^>]*>", from)
            if not a then return nil end
            local tag = xml:sub(a, b)
            if test(tag) then return a, b, tag end
            from = b + 1
        end
    end

    local function getAttr(tag, name)
        local n = patternEscape(name)
        return tag:match("%s" .. n .. '%s*=%s*"([^"]*)"') or tag:match("%s" .. n .. "%s*=%s*'([^']*)'")
    end

    local function setAttr(tag, name, value)
        local n = patternEscape(name)
        local v = escapeAttr(value)
        local out, count = tag:gsub("(%s" .. n .. '%s*=%s*)"[^"]*"', function(pre) return pre .. '"' .. v .. '"' end)
        if count == 0 then
            out, count = tag:gsub("(%s" .. n .. "%s*=%s*)'[^']*'", function(pre) return pre .. '"' .. v .. '"' end)
        end
        if count == 0 then
            out = tag:gsub("%s*(/?>)$", function(close) return " " .. name .. '="' .. v .. '"' .. (close == "/>" and "/>" or ">") end)
        end
        return out
    end

    local function replaceRange(xml, a, b, text)
        return xml:sub(1, a - 1) .. text .. xml:sub(b + 1)
    end

    -- Where new elements go: just before </metadata>, on a line of their own.
    local function metadataEnd(opf)
        local a = opf:find("</[%w_]*:?metadata>")
        if not a then fail("this EPUB's metadata could not be found") end
        return a
    end

    local function insertBeforeMetadataEnd(opf, text)
        local a = metadataEnd(opf)
        local line_start = opf:sub(1, a - 1):match(".*()\n") or 1
        local indent = opf:sub(line_start + 1, a - 1):match("^(%s*)$") or ""
        if indent ~= "" then
            return opf:sub(1, a - 1) .. "  " .. text .. "\n" .. indent .. opf:sub(a)
        end
        return opf:sub(1, a - 1) .. text .. "\n" .. opf:sub(a)
    end

    -- A <meta name="X" content="..."/>: set it, add it, or (value == nil) leave it alone.
    local function setCalibreMeta(opf, name, value)
        local a, b, tag = findTag(opf, "meta", function(t) return getAttr(t, "name") == name end)
        if a then
            return replaceRange(opf, a, b, setAttr(tag, "content", value))
        end
        return insertBeforeMetadataEnd(opf, '<meta name="' .. name .. '" content="' .. escapeAttr(value) .. '"/>')
    end

    -- The EPUB 3 "belongs-to-collection" element that describes a series, if there is one: its id and where its text is.
    local function findCollection(opf)
        local from = 1
        while true do
            local a, b, tag = findTag(opf, "meta", function(t) return getAttr(t, "property") == "belongs-to-collection" end, from)
            if not a then return nil end
            local id = getAttr(tag, "id")
            local close_a = opf:find("</meta>", b, true)
            if id and close_a and opf:sub(b - 1, b - 1) ~= "/" then
                -- Is it a series (and not some other kind of collection)?
                local ra, rb = findTag(opf, "meta", function(t)
                    return getAttr(t, "refines") == "#" .. id and getAttr(t, "property") == "collection-type"
                end)
                if ra and opf:sub(rb - 1, rb - 1) ~= "/" then
                    local rclose = opf:find("</meta>", rb, true)
                    if rclose and opf:sub(rb + 1, rclose - 1):match("^%s*series%s*$") then
                        return { id = id, open_end = b, close_a = close_a }
                    end
                end
            end
            from = b + 1
        end
    end

    local function editTitle(opf, title)
        local a, b, open_end, close_a = findElement(opf, "dc:title")
        if a then
            return opf:sub(1, open_end) .. escapeText(title) .. opf:sub(close_a)
        end
        return insertBeforeMetadataEnd(opf, "<dc:title>" .. escapeText(title) .. "</dc:title>")
    end

    local function removeRefinements(opf, id)
        local n = patternEscape("#" .. id)
        opf = opf:gsub("[ \t]*<meta%s[^>]-refines=\"" .. n .. "\"[^>]-/>[ \t]*\n?", "")
        opf = opf:gsub("[ \t]*<meta%s[^>]-refines=\"" .. n .. "\"[^>]->.-</meta>[ \t]*\n?", "")
        return opf
    end

    local function splitLines(text)
        local out = {}
        for line in tostring(text):gmatch("[^\r\n]+") do
            local value = line:gsub("^%s+", ""):gsub("%s+$", "")
            if value ~= "" then table.insert(out, value) end
        end
        return out
    end

    -- Replaces every <element>…</element> (dc:creator, dc:subject) by one per value, where the first one was.
    local function replaceElements(opf, element, values, keep_role)
        -- All current ones, in order.
        local found, pos = {}, 1
        while true do
            local a, b, open_end = findElement(opf, element, pos)
            if not a then break end
            table.insert(found, { a = a, b = b, open_end = open_end })
            pos = b + 1
        end
        local role
        if keep_role and found[1] then
            role = getAttr(opf:sub(found[1].a, found[1].open_end), "opf:role")
        end
        local parts = {}
        for _, value in ipairs(values) do
            parts[#parts + 1] = "<" .. element .. (role and (' opf:role="' .. escapeAttr(role) .. '"') or "") .. ">"
                .. escapeText(value) .. "</" .. element .. ">"
        end
        if #found == 0 then
            return insertBeforeMetadataEnd(opf, table.concat(parts, "\n  "))
        end
        local removed_ids = {}
        for i = #found, 1, -1 do
            local f = found[i]
            local id = getAttr(opf:sub(f.a, f.open_end), "id")
            if id then table.insert(removed_ids, id) end
            if i == 1 then
                local line_start = opf:sub(1, f.a - 1):match(".*()\n") or 0
                local indent = opf:sub(line_start + 1, f.a - 1):match("^(%s*)$") or ""
                opf = replaceRange(opf, f.a, f.b, table.concat(parts, "\n" .. indent))
            else
                -- Remove the element and the blank space it leaves behind.
                local before = opf:sub(1, f.a - 1):match("()[ \t]*$")
                local after = opf:match("^[ \t]*\r?\n?()", f.b + 1)
                opf = opf:sub(1, before - 1) .. opf:sub(after)
            end
        end
        for _, id in ipairs(removed_ids) do opf = removeRefinements(opf, id) end
        return opf
    end

    local function editAuthors(opf, authors)
        local names = splitLines(authors)
        if #names == 0 then fail("there is no author to write") end
        return replaceElements(opf, "dc:creator", names, true)
    end

    -- Keywords (tags) are the book's dc:subject elements, one per line.
    local function editKeywords(opf, keywords)
        local words = splitLines(keywords)
        if #words == 0 then fail("there is no keyword to write") end
        return replaceElements(opf, "dc:subject", words, false)
    end

    local function editDescription(opf, description)
        local text = escapeText(description)
        -- An empty <dc:description/> would be left beside the new one: drop it.
        opf = opf:gsub("[ \t]*<dc:description%s*/>[ \t]*\n?", "")
        local a, b, open_end, close_a = findElement(opf, "dc:description")
        if a then
            return opf:sub(1, open_end) .. text .. opf:sub(close_a)
        end
        return insertBeforeMetadataEnd(opf, "<dc:description>" .. text .. "</dc:description>")
    end

    local function formatIndex(index)
        local n = tonumber(index)
        if n then return string.format("%g", n) end
        return tostring(index)
    end

    local function editSeries(opf, series)
        series = tostring(series)
        opf = setCalibreMeta(opf, "calibre:series", series)
        local c = findCollection(opf)
        if c then
            opf = opf:sub(1, c.open_end) .. escapeText(series) .. opf:sub(c.close_a)
        end
        return opf
    end

    local function editSeriesIndex(opf, index)
        local text = formatIndex(index)
        opf = setCalibreMeta(opf, "calibre:series_index", text)
        local c = findCollection(opf)
        if c then
            local ra, rb, rtag = findTag(opf, "meta", function(t)
                return getAttr(t, "refines") == "#" .. c.id and getAttr(t, "property") == "group-position"
            end)
            if ra then
                local close_a = opf:find("</meta>", rb, true)
                if close_a and opf:sub(rb - 1, rb - 1) ~= "/" then
                    opf = opf:sub(1, rb) .. escapeText(text) .. opf:sub(close_a)
                end
            end
        end
        return opf
    end

    -- Applies the changed fields to the OPF text.
    local function editOpf(opf, changed)
        if changed.title ~= nil then opf = editTitle(opf, changed.title) end
        if changed.authors ~= nil then opf = editAuthors(opf, changed.authors) end
        if changed.series ~= nil then opf = editSeries(opf, changed.series) end
        if changed.series_index ~= nil then opf = editSeriesIndex(opf, changed.series_index) end
        if changed.keywords ~= nil then opf = editKeywords(opf, changed.keywords) end
        if changed.description ~= nil then opf = editDescription(opf, changed.description) end
        return opf
    end

    -- ---- the EPUB (a zip) is rewritten into a temporary file: everything is copied unchanged except the OPF

    local function listEntries(Archiver, path)
        local reader = Archiver.Reader:new()
        if not reader:open(path) then return nil, "could not open the EPUB (" .. tostring(reader.err) .. ")" end
        local list = {}
        for entry in reader:iterate() do
            if entry.mode == "file" then table.insert(list, entry.path) end
        end
        return list, reader
    end

    local function rewriteEpub(file, changed, tmp)
        local Archiver = require("ffi/archiver")
        local list, reader = listEntries(Archiver, file)
        if not list then fail(reader) end
        local container = reader:extractToMemory("META-INF/container.xml")
        if not container then fail("this EPUB has no META-INF/container.xml") end
        local opf_path = container:match("<rootfile[^>]-full%-path%s*=%s*\"([^\"]+)\"")
            or container:match("<rootfile[^>]-full%-path%s*=%s*'([^']+)'")
        if not opf_path then fail("could not find the package file (OPF) of this EPUB") end
        local opf_old = reader:extractToMemory(opf_path)
        if not opf_old then fail("could not read " .. opf_path) end
        local opf_new = editOpf(opf_old, changed)
        if opf_new:find("</[%w_]*:?metadata>") == nil or opf_new:find("</[%w_]*:?package>") == nil then
            fail("the edited metadata looks wrong, nothing was written")
        end

        local writer = Archiver.Writer:new()
        if not writer:open(tmp, "epub") then fail("could not create the new EPUB (" .. tostring(writer.err) .. ")") end
        local mtime = os.time()
        local function add(path, data)
            local ext = path:match("%.(%w+)$")
            local store = path == "mimetype" or (ext and STORED[ext:lower()])
            writer:setZipCompression(store and "store" or "deflate")
            if not writer:addFileFromMemory(path, data, mtime) then
                local err = writer.err
                writer:close()
                os.remove(tmp)
                fail("could not write " .. path .. " (" .. tostring(err) .. ")")
            end
        end
        -- The mimetype entry has to come first, stored.
        local mimetype = reader:extractToMemory("mimetype")
        if mimetype then add("mimetype", mimetype) end
        for _, path in ipairs(list) do
            if path ~= "mimetype" then
                if path == opf_path then
                    add(path, opf_new)
                else
                    local data = reader:extractToMemory(path)
                    if data == nil then
                        writer:close()
                        os.remove(tmp)
                        fail("could not read " .. path .. " from the EPUB")
                    end
                    add(path, data)
                end
            end
        end
        writer:close()
        reader:close()

        -- Check what was written: same entries, and the new OPF is what we meant.
        local list2, reader2 = listEntries(Archiver, tmp)
        local ok = list2 and #list2 == #list and reader2:extractToMemory(opf_path) == opf_new
        if reader2 and type(reader2) == "table" then reader2:close() end
        if not ok then
            os.remove(tmp)
            fail("the new EPUB did not check out, nothing was changed")
        end
        return opf_path
    end

    -- ---- everything else that is keyed by the checksum

    local function updateStatsDb(old_md5, new_md5)
        local db = DataStorage:getSettingsDir() .. "/statistics.sqlite3"
        if lfs.attributes(db, "mode") ~= "file" then return true end
        local SQ3 = require("lua-ljsqlite3/init")
        local conn = SQ3.open(db)
        local ok, err = pcall(function()
            local stmt = conn:prepare("UPDATE book SET md5 = ? WHERE md5 = ?;")
            stmt:reset():bind(new_md5, old_md5):step()
            stmt:close()
        end)
        conn:close()
        if not ok then error(err, 0) end
    end

    local function updateSidecar(file, new_md5, changed)
        if not DocSettings:hasSidecarFile(file) then return end
        local ds = DocSettings:open(file)
        ds:saveSetting("partial_md5_checksum", new_md5)
        local props = ds:readSetting("doc_props")
        if props then
            for k, v in pairs(changed) do props[k] = v end
        end
        ds:flush(nil, true)
    end

    -- The edits no longer need to be "custom": they are the book's own metadata now.
    local function updateCustomFile(custom, custom_file, file, changed)
        local custom_props = custom:readSetting("custom_props") or {}
        local doc_props = custom:readSetting("doc_props")
        for k, v in pairs(changed) do
            custom_props[k] = nil
            if doc_props then doc_props[k] = v end
        end
        if next(custom_props) == nil then
            os.remove(custom_file)
            DocSettings.removeSidecarDir((util.splitFilePathName(custom_file)))
        else
            custom:flushCustomMetadata(file)
        end
    end

    local function tellTaleTally(old_md5, new_md5, file)
        local dir = inboxDir()
        util.makePath(dir)
        local f = io.open(dir .. "/checksum-changes.txt", "a")
        if not f then return end
        f:write(old_md5, "\t", new_md5, "\t", (file:gsub("[\r\n\t]", " ")), "\n")
        f:close()
    end

    local function readCustom(file)
        local custom_file = DocSettings:findCustomMetadataFile(file)
        if not custom_file then return end
        local custom = DocSettings.openSettingsFile(custom_file)
        local custom_props = custom:readSetting("custom_props") or {}
        local changed, any = {}, false
        for _, k in ipairs(KEYS) do
            local v = custom_props[k]
            if v ~= nil and v ~= "" then
                changed[k] = v
                any = true
            end
        end
        if not any then return end
        return custom, changed, custom_file
    end

    local function backupName(file)
        local name = file .. ".bak"
        local n = 1
        while lfs.attributes(name, "mode") do
            n = n + 1
            name = file .. ".bak" .. n
        end
        return name
    end

    local function show(text)
        UIManager:show(InfoMessage:new{ text = text })
    end

    local function save(bookinfo, file)
        local custom, changed, custom_file = readCustom(file)
        if not custom then
            show("There is nothing to save: no custom title, author(s) or series on this book.")
            return
        end
        if bookinfo.document and bookinfo.document.file == file then
            show("Close this book first, then open Book information from the file browser.")
            return
        end
        local _, location = DocSettings:findSidecarFile(file)
        if location == "hash" or G_reader_settings:readSetting("document_metadata_folder", "doc") == "hash" then
            show("Saving to the EPUB is not supported while book metadata is stored by checksum (hash).")
            return
        end

        local tmp = file .. ".tmp"
        local ok, err = pcall(rewriteEpub, file, changed, tmp)
        if not ok then
            logger.warn("tale-tally: save to EPUB failed:", err)
            show("Could not save to the EPUB:\n" .. tostring(err):gsub("^.-:%d+: ", "") .. "\n\nThe book was not changed.")
            return
        end

        -- Swap the new file in, keeping the original as a backup.
        local old_md5 = DocSettings:hasSidecarFile(file) and DocSettings:open(file):readSetting("partial_md5_checksum") or nil
        local backup = backupName(file)
        if not os.rename(file, backup) then
            os.remove(tmp)
            show("Could not make the backup, so the book was not changed.")
            return
        end
        if not os.rename(tmp, file) then
            os.rename(backup, file)
            os.remove(tmp)
            show("Could not put the new EPUB in place, so the book was not changed.")
            return
        end
        old_md5 = old_md5 or util.partialMD5(backup)
        local new_md5 = util.partialMD5(file)

        local problems = {}
        if old_md5 and new_md5 and old_md5 ~= new_md5 then
            local steps = {
                { "reading statistics", function() updateStatsDb(old_md5, new_md5) end },
                { "reading progress and notes", function() updateSidecar(file, new_md5, changed) end },
                { "Tale Tally", function() tellTaleTally(old_md5, new_md5, file) end },
            }
            for _, step in ipairs(steps) do
                local sok, serr = pcall(step[2])
                if not sok then
                    logger.warn("tale-tally: updating", step[1], "failed:", serr)
                    table.insert(problems, step[1])
                end
            end
        end
        local cok, cerr = pcall(updateCustomFile, custom, custom_file, file, changed)
        if not cok then
            logger.warn("tale-tally: custom metadata cleanup failed:", cerr)
        end

        UIManager:broadcastEvent(Event:new("InvalidateMetadataCache", file))
        UIManager:broadcastEvent(Event:new("BookMetadataChanged"))
        if bookinfo.kvp_widget then
            bookinfo.prop_updated = nil
            pcall(function() bookinfo.kvp_widget:onClose() end)
            pcall(function() bookinfo:show(file) end)
        end

        local text = "Saved to the EPUB.\nThe original is kept as:\n" .. (backup:gsub("^.*/", ""))
        if #problems > 0 then
            text = text .. "\n\nBut these could not be updated: " .. table.concat(problems, ", ")
                .. ".\nThe book itself is fine."
        end
        show(text)
    end

    local function describe(changed)
        local lines = {}
        if changed.title then table.insert(lines, "Title: " .. tostring(changed.title)) end
        if changed.authors then table.insert(lines, "Author(s): " .. tostring(changed.authors):gsub("[\r\n]+", ", ")) end
        if changed.series then table.insert(lines, "Series: " .. tostring(changed.series)) end
        if changed.series_index then table.insert(lines, "Series index: " .. tostring(changed.series_index)) end
        if changed.keywords then table.insert(lines, "Keywords: " .. tostring(changed.keywords):gsub("[\r\n]+", ", ")) end
        if changed.description then
            local d = tostring(changed.description):gsub("%s+", " ")
            table.insert(lines, "Description: " .. (#d > 60 and (d:sub(1, 57) .. "...") or d))
        end
        return table.concat(lines, "\n")
    end

    -- The row is always there for an EPUB; tapping it saves whatever has been customised (or says what to do).
    local function addRow(current, kvp)
        local arg = current.arg
        local file = type(arg) == "table" and arg:readSetting("doc_path") or arg
        if type(file) ~= "string" or not file:lower():match("%.epub$") then return end
        if lfs.attributes(file, "mode") ~= "file" then return end
        table.insert(kvp.kv_pairs, {
            "Save to EPUB:",
            "Tap to write your edits into the file",
            callback = function()
                local custom, changed = readCustom(file)
                if not custom then
                    show("Nothing to save yet.\n\nLong-press the title, author(s), series, series index, keywords or description on this screen,"
                        .. " choose \"Set custom\", then tap Save to EPUB.")
                    return
                end
                UIManager:show(ConfirmBox:new{
                    text = "Write these into the EPUB?\n\n" .. describe(changed)
                        .. "\n\nThe original file is kept as a .bak copy. Your place, notes and reading statistics are kept.",
                    ok_text = "Save to EPUB",
                    ok_callback = function() save(current.bookinfo, file) end,
                })
            end,
        })
    end

    -- Book information builds its page inside show(); add the row to it while it does.
    local current
    local orig_show = BookInfo.show
    BookInfo.show = function(self, doc_settings_or_file, ...)
        current = { bookinfo = self, arg = doc_settings_or_file }
        local ok, err = pcall(orig_show, self, doc_settings_or_file, ...)
        current = nil
        if not ok then error(err, 0) end
    end

    local orig_kv_init = KeyValuePage.init
    KeyValuePage.init = function(self, ...)
        local c = current
        if c and self.kv_pairs and self.title == c.bookinfo.title then
            local ok, err = pcall(addRow, c, self)
            if not ok then logger.warn("tale-tally: could not add the Save to EPUB row:", err) end
        end
        return orig_kv_init(self, ...)
    end
end

-- ===== part_letter_spacing
local function part_letter_spacing()
    local CssTweaks = require("ui/data/css_tweaks")
    local _ = require("gettext")
    local T = require("ffi/util").template
    local DESCRIPTION = _([[Increasing the character spacing is the single change that makes the biggest difference in a font's legibility for everyone, but especially those with reading and vision difficulties and aging eyesight.]])

    local sub_table = { title = _("Override font-based normal character spacing") }
    -- -0.08 to 0.15 em in steps of 0.005 (counted in thousandths so there is no rounding drift)
    for thousandths = -80, 150, 5 do
        local label = string.format("%.3f", thousandths / 1000):gsub("0$", "")
        local em = string.format("%.3f", thousandths / 1000)
        table.insert(sub_table, {
            id = (thousandths < 0) and T("letter_spacing_minus_%1", -thousandths) or T("letter_spacing_%1", thousandths),
            conflicts_with = function(id) return util.stringStartsWith(id, "letter_spacing_") end,
            title = T(_("Character spacing: %1"), label),
            description = DESCRIPTION,
            css = T([[body, p, div, li, blockquote { letter-spacing: %1em !important; }]], em),
        })
    end
    local group = { title = _("Character spacing"), sub_table }

    for _j, category in ipairs(CssTweaks) do
        if category.title == _("Text") then
            for index, sub in ipairs(category) do
                if sub.title == _("Line heights") then
                    table.insert(category, index, group)
                    return
                end
            end
            table.insert(category, group) -- no "Line heights" found: put it last in "Text"
            return
        end
    end
    error("no Text category in style tweaks")
end

for name, fn in pairs({
    eink_covers = part_eink_covers,
    send_to_taletally = part_send_to_taletally,
    save_metadata = part_save_metadata,
    letter_spacing = part_letter_spacing,
}) do
    local ok, err = pcall(fn)
    if not ok then logger.warn("tale-tally patch: " .. name .. " failed to load:", err) end
end
