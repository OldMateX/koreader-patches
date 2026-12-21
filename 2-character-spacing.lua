--[[
2-character-spacing.lua -- KOReader user patch. Put it in  koreader/patches/  and restart KOReader.

Adds Typeset > Style tweaks > Text > Character spacing (above "Line heights"): choose -0.08 to 0.15 em of space
between letters, in steps of 0.005. If it fails to load, the reason goes to KOReader's log.
--]]

local logger = require("logger")
local util = require("util")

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
    letter_spacing = part_letter_spacing,
}) do
    local ok, err = pcall(fn)
    if not ok then logger.warn("character-spacing patch: " .. name .. " failed to load:", err) end
end
