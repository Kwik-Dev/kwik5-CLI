local M = {
  audios = {
    {
      name = "Thunder.wav",
      path = "audios/short",
      links = {
        { page = "audio" },
      },
    },
    {
      name = "Gentle-Rain.mp3",
      path = "audios/long",
      links = {
        { page = "audio" },
      },
    },
  },
  syncs = {
    {
      name = "alphabet.mp3",
      path = "audios/sync",
      links = {
        { page = "sync", layers = { "rect_0" } },
      },
    },
  },
  videos = {
    {
      name = "kwikplanet.mp4",
      path = "videos",
      links = {
        { page = "video", layers = { "rect_0", "ellipse_0" } },
      },
    },
    {
      name = "my_png_seq",
      path = "videos/my_png_seq",
      links = {
        { page = "video_png", layers = { "rect_0" } },
      },
    },
  },
  particles = {
    {
      name = "air_stars.json",
      path = "particles",
      links = {
        { page = "particles", layers = { "rect_0" } },
      },
    },
  },
  sprites = {
    {
      name = "uma.png",
      path = "sprites",
      sheetInfo = "sprites/uma.lua",
      links = {
        { page = "sprite", layers = { "rect_0" } },
      },
    },
  },
  www = {
    {
      name = "index.html",
      path = "www/pages/app",
      links = {
        { page = "web", layers = { "rect_0" } },
      },
    },
  },
  images = {
    {
      name = "bg.png",
      path = "images/image",
      links = {},
    },
  },
  thumbnails = {
    {
      name = "landscape.png",
      path = "thumbnails",
      links = {},
    },
    {
      name = "portrait.png",
      path = "thumbnails",
      links = {},
    },
  },
  fonts = {
    {
      name = "Roboto-Regular.ttf",
      path = "fonts",
      links = {},
    },
  },
}
return M
