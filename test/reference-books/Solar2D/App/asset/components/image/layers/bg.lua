-- $weight=
--
local app = require "controller.Application"
local M = require("components.kwik.layer_image").new()

local layerProps = {
  blendMode = "normal",
  height    =  640,
  width     = 960 ,
  kind      = "pixel",
  name      = "bg",
  type      = "png",
  x         = 0,
  y         = 0,
  alpha     = 1,
  xScale = 1,
  yScale = 1,
  anchorX = 0.5,
  anchorY = 0.5,
  rotation = 0,
  shapedWith = "",
  randXStart  = nil,
  randXEnd    = nil,
  randYStart  = nil,
  randYEnd    = nil,
}

M.attachToEdge       = ""
--
M.xScale     = 1
M.yScale     = 1
M.rotation   = 0
--
M.layerAsBg     = false
M.isSharedAsset = false
--
-- See the layerProps are retrived from obj, so use setPropsFromDisplayObject
--
M:setProps(layerProps)
--
function M:init(UI)
  --local sceneGroup = UI.sceneGroup
	if not self.isSharedAsset then
    self.imagePath = UI.page ..self.imageName
  end
end
--
function M:create(UI)
  local sceneGroup = UI.sceneGroup
	if not self.isSharedAsset then
    self.imagePath = UI.page ..self.imageName
  end
  local obj = self:createImage(UI)

  obj.xScale = layerProps.xScale
  obj.yScale = layerProps.yScale
  obj.anchorX = layerProps.anchorX or 0.5
  obj.anchorY = layerProps.anchorY or 0.5
  obj.rotation = layerProps.rotation or 0

  obj.shapedWith = layerProps.shapedWith

  obj.layerIndex = #UI.layers+1
  UI.layers[obj.layerIndex] = obj
  sceneGroup[obj.name] = obj
end
--
function M:didShow(UI)
end
--
function M:didHide(UI)
end
--
function  M:destroy(UI)
end
--
function M.getProps ()
  return layerProps
end
--
return M