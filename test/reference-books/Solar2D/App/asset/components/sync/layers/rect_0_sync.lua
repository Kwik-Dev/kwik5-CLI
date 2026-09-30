local parent,root, M = newModule(...)

local M = {
  name = "rect_0", -- rect_0
  layer = "rect_0",
  class = "sync",
  folder = "sync",
  properties = {

    target       = "rect_0",
    autoPlay     = true,

    backgroundRectColor = { 1, 1, 1, 0.4 },

    delay        = 0,
    fadeDuration = 1000,
    langClassDelegate = false,
    speakerIcon = true,

    speakerIconColor =  { 0, 0, 1, 1 },

    wordTouch   = false,

  },
  audioProps = {

    filename    = "sync/alphabet.mp3",
    channel      = 2,
    volume      = 10,

  },
  textProps = {

    filename    = "",
    folder       = nil,
    font         = "",

    fontColor   = { 0, 0, 1 },


    fontColorHi = { 1, 1, 0 },

    fontSize    = 24,
    language    = "",
    padding     = 10,
    readDir     = "leftToRight",
    sentenceDir = "sync/alphabet", -- wordTouch

  },
  actions = {onComplete = ""},

}

M.line = {

  {
    name = "A",
    out = 1000,
    start = 0,
    file = "a.mp3",
    action = "onTouch",
    dur = 0,
    newline = false
  },

  {
    name = "B",
    out = 2000,
    start = 1000,
    file = "b.mp3",
    action = "onTouch",
    dur = 0,
    newline = false
  },

  {
    name = "C",
    out = 3000,
    start = 2000,
    file = "c.mp3",
    action = "onTouch",
    dur = 0,
    newline = false
  },

}
--
return require("components.kwik.layer_sync").set(M)

--[[
local M = {
  name = "alphabet",
  filename = "alphabet.mp3",
  type = "sync",
  autoPlay = true,
  channel = 2
}

M.line = {
  { start =  0, out = 1000, dur = 0, name = "A", file = "a.mp3", action = "onComplete"},
  { start =  1000, out = 2000, dur = 0, name = "B", file = "b.mp3", action = "onComplete"},
  { start =  2000, out = 3000, dur = 0, name = "C", file = "c.mp3", action = "onComplete"},
}

M.x            = 39
M.y            = 300
M.padding      = 10
-- M.font         = nil
M.fontSize     = 36
M.fontColor    = {1,1,1}
M.fontColorHi  = {1,1,0}
M.fadeDuration = 0
M.wordTouch    = true
M.sentenceDir  = "alphabet" -- wordTouch
M.readDir      = "leftToRight"
M.channel      = 1
M.layer        = "alphabet"
--
-- M.volume = 10
-- M.delay  = nil
--]]
