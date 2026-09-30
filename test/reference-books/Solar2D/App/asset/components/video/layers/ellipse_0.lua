-- $weight=
--
local parent,root, M = newModule(...)
local util = require("lib.util")
local app = require "controller.Application"
local shape = require("components.kwik.layer_shape")
--
local layerProps = {
  name     = "ellipse_0",
  x        = 960,
  y        = 640,
  width    =  960,
  height    =  640,
  xScale = 1,
  yScale = 1,
  anchorX = 0.5,
  anchorY = 0.5,
  rotation = 0,
  
  color    = { 0.5019607843137255, 0.5019607843137255, 0.5019607843137255, 1 },
  
  shapedWith = "new_rectangle",
  imageFile = "",
  imageFolder = ""
}

M.layerProps = layerProps
--
function M:init(UI)
  --local sceneGroup = UI.sceneGroup
end
--
function M:create(UI)
  local layerProps = self.layerProps
  -- NOTE: layerProps.x/y are PAGE/DESIGN coords (scale-invariant).
  -- app.getPosition() is called inside shape.createRectangle to convert to
  -- sceneGroup-local coords. Do NOT call it here.
  -- local x, y = app.getCenter(layerProps.x, layerProps.y)
  local obj = shape.createRectangle(layerProps)
  --
  obj.layerIndex = #UI.layers+1
  UI.layers[obj.layerIndex] = obj
  UI.sceneGroup:insert(obj)
  UI.sceneGroup[obj.name] = obj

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
function M:new(props)
  return self:newInstance(props, layerProps)
end
--
return M