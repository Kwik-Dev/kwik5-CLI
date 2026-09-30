local parent,root, M = newModule(...)
-- the class name has an underscore, and the plugin's layerMod derivation strips only
-- the last `_word`; pin it explicitly (ISSUES #29)
M.layerMod = "App.asset.components.video_png.layers.rect_0"
local layerProps = require(M.layerMod).layerProps or {}

local M = {
  properties = {

    target    = "rect_0",
    startIndex = "0001",
    url =  "videos/my_png_seq",
    prefix = "img",
    suffix = "",
    numOfImages= 3

  },
  action = {

    onCompelete = ""

  },
  layerProps = layerProps
}
--
return require("components.kwik.layer_video").set(M)
