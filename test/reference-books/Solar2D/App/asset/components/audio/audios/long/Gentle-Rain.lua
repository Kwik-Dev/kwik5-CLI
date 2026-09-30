local M = {
  name     = "Gentle-Rain",
  type     = "", -- "global", "recorded"
  properties = {
    autoPlay = false,
    channel  = 0,
    delay    = 0,
    fadein   = 0,
    filename = "Gentle-Rain.mp3",
    folder   = "long",
    loops    = 0, -- 1 + 3 = 4 times
    volume   = 8
  }
}

M.actions = { onComplete = "" }

-- you can play it with UI.audios[self.name]:play()

return require("components.kwik.page_audio").set(M)
